import AppKit
import Combine
import CoreMedia
import CoreVideo
import LyrimuseCore
import Metal
import OSLog
import QuartzCore
import VideoToolbox

// OBS 输出(浏览器源)改用歌词舞台出帧(docs/research/lyrics-rewrite/15-obs-stage.md)。
//
// 同一个 OBS 服务两种样式:悬浮歌词(`/`,透明底)、歌词窗口(`/window`)。舞台还是屏上那一套场景、参数、动效
// (`StageOverlayScene` / `StageListScene` + Metal 背景 + 左栏),在主线程按固定节拍逐帧求值、提交;出帧线程用
// `CARenderer` 画已提交的渲染树,透明时把颜色和 alpha 上下拼进一帧,再交给副屏那两个编码器(H.264 / 逐帧 JPEG),
// 经 WebSocket 推给网页。几何、拼帧、时间轴扣偏移这些纯逻辑在 Core `ObsStageOutput.swift`。

private let obsLogger = Logger(subsystem: "io.github.ding113.cantilena", category: "obs-stage")

// MARK: - 分发

/// OBS 浏览器源的分发:同一种样式、同一种推法(视频流 / 逐帧 JPEG)的网页共用一个渲染器,最后一个断开就停掉它。
/// 码率控制、在途上限、等关键帧、提前画都照副屏(`WebLyricsScreenHub`)。没有网页连着时不订阅任何东西。
@MainActor
final class ObsStageHub {
    struct Key: Hashable {
        let style: ObsStageStyle
        let video: Bool
    }

    /// 一个网页。`needsKeyFrame`:视频流里要等下一个关键帧才解得开;`rate`:视频流按它的回报控码率、在途上限、提前量。
    private struct Viewer {
        let connection: WebLyricsConnection
        let key: Key
        var visible = true
        var needsKeyFrame = true
        var rate: WebLyricsRateControl?
    }

    private var renderers: [Key: ObsStageRenderer] = [:]
    private var viewers: [ObjectIdentifier: Viewer] = [:]
    private var subs: [AnyCancellable] = []
    static let noVideoMessage = #"{"type":"no-video"}"#

    /// 这一种样式此刻按什么画:尺寸、帧率、透明(设置里那几项)。
    static func plan(for style: ObsStageStyle) -> ObsStagePlan {
        let s = AppSettings.shared
        switch style {
        case .overlay:
            return ObsStagePlan(style: .overlay, size: ObsStageSize.stored(s.obsOverlaySize, style: .overlay),
                                frameRate: s.obsOverlayFrameRate, transparent: true)
        case .window:
            return ObsStagePlan(style: .window, size: ObsStageSize.stored(s.obsWindowSize, style: .window),
                                frameRate: s.obsWindowFrameRate, transparent: s.obsWindowTransparent)
        }
    }

    func add(_ connection: WebLyricsConnection, style: ObsStageStyle, video: Bool) {
        if subs.isEmpty { subscribe() }
        let key = Key(style: style, video: video)
        viewers[ObjectIdentifier(connection)] = Viewer(connection: connection, key: key, rate: video ? WebLyricsRateControl() : nil)
        let renderer = renderers[key] ?? makeRenderer(key)
        if let renderer { connection.sendText(ObsStageMessage.layout(renderer.plan)) }
        // 视频流建不起来(这个尺寸硬件编码器不收):叫网页改回逐帧 JPEG 重连。
        if video, renderer?.isReady != true { connection.sendText(Self.noVideoMessage) }
        obsLogger.notice("obs viewer joined style=\(style.rawValue, privacy: .public) video=\(video, privacy: .public)")
        refresh(key)
        renderer?.requestKeyFrame()
        renderer?.requestFrame()
    }

    func remove(_ connection: WebLyricsConnection) {
        guard let entry = viewers.removeValue(forKey: ObjectIdentifier(connection)) else { return }
        if viewers.values.contains(where: { $0.key == entry.key }) {
            refresh(entry.key)
        } else {
            renderers.removeValue(forKey: entry.key)?.stop()
        }
        if viewers.isEmpty { subs = [] }
    }

    /// 网页发回来的文本消息:可见性(`{"vis":0|1}`,标签页藏起来、OBS 里这个源不可见)、视频流收帧回报。
    func message(_ connection: WebLyricsConnection, payload: Data) {
        let id = ObjectIdentifier(connection)
        guard let entry = viewers[id] else { return }
        if let visible = WebLyricsVisibility.parse(payload) {
            guard visible != entry.visible else { return }
            viewers[id]?.visible = visible
            obsLogger.notice("obs viewer \(visible ? "visible" : "hidden", privacy: .public) style=\(entry.key.style.rawValue, privacy: .public)")
            refreshVisibility(entry.key)
            if visible { renderers[entry.key]?.requestFrame() }
            return
        }
        if let feedback = WebLyricsFeedback.parse(payload) {
            guard var rate = entry.rate else { return }
            let changed = rate.noteFeedback(feedback, at: CACurrentMediaTime())
            viewers[id]?.rate = rate
            refreshLead(entry.key)
            refreshBacklog(entry.key)
            if changed { refreshBitRate(entry.key) }
        }
    }

    /// 某条连接上一帧发完了。
    func frameSent(_ connection: WebLyricsConnection) {
        guard let entry = viewers[ObjectIdentifier(connection)] else { return }
        refreshBacklog(entry.key)
    }

    private func makeRenderer(_ key: Key) -> ObsStageRenderer? {
        guard let renderer = ObsStageRenderer(plan: Self.plan(for: key.style), video: key.video) else {
            obsLogger.error("obs renderer unavailable style=\(key.style.rawValue, privacy: .public)")
            return nil
        }
        renderer.onFrame = { [weak self] frame in self?.broadcast(frame, for: key) }
        renderer.onText = { [weak self] text in self?.broadcastText(text, for: key) }
        renderers[key] = renderer
        renderer.start()
        return renderer
    }

    /// 尺寸、帧率、透明变了:这一种样式的渲染器整个重建(换尺寸要重开编码器),连着的网页收到新的 `layout`,从关键帧接上。
    private func rebuild(_ style: ObsStageStyle) {
        let keys = Set(viewers.values.map(\.key)).filter { $0.style == style }
        for key in keys {
            renderers.removeValue(forKey: key)?.stop()
            let renderer = makeRenderer(key)
            for (id, entry) in viewers where entry.key == key {
                viewers[id]?.needsKeyFrame = true
                if let renderer { entry.connection.sendText(ObsStageMessage.layout(renderer.plan)) }
                if key.video, renderer?.isReady != true { entry.connection.sendText(Self.noVideoMessage) }
            }
            refresh(key)
            renderer?.requestKeyFrame()
            renderer?.requestFrame()
        }
    }

    private func subscribe() {
        let s = AppSettings.shared
        // @Published 是 willSet 语义:下一拍再读设置。
        subs = [
            Publishers.CombineLatest(s.$obsOverlaySize, s.$obsOverlayFrameRate)
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.rebuild(.overlay) },
            Publishers.CombineLatest3(s.$obsWindowSize, s.$obsWindowFrameRate, s.$obsWindowTransparent)
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.rebuild(.window) },
            s.$obsWindowShowsArtwork
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    for (key, renderer) in self.renderers where key.style == .window { renderer.refreshPane() }
                },
        ]
    }

    private func refresh(_ key: Key) {
        refreshVisibility(key)
        refreshBacklog(key)
        refreshBitRate(key)
        refreshLead(key)
    }

    /// 这一种样式的网页只要有一个看得见就照常画,全看不见时停画(OBS 里这个源没在任何画面里、标签页藏起来)。
    private func refreshVisibility(_ key: Key) {
        renderers[key]?.setViewersVisible(viewers.values.contains { $0.key == key && $0.visible })
    }

    private func broadcastText(_ text: String, for key: Key) {
        for entry in viewers.values where entry.key == key { entry.connection.sendText(text) }
    }

    /// 出帧线程上包好的一帧,几个网页共用同一份。排满了的网页这一帧丢掉;视频流里丢了帧的、刚连上的等下一个关键帧,同时要一个
    /// (`WebLyricsVideo.deliver`,同副屏)。
    private func broadcast(_ frame: WebLyricsScreenFrame, for key: Key) {
        var wantsKeyFrame = false
        let now = CACurrentMediaTime()
        let anyAdmitted = viewers.values.contains { $0.key == key && ($0.rate?.admits(at: now) ?? true) }
        for (id, entry) in viewers where entry.key == key {
            let admitted = !anyAdmitted || (entry.rate?.admits(at: now) ?? true)
            let delivery = WebLyricsVideo.deliver(isKeyFrame: frame.isKeyFrame, needsKeyFrame: entry.needsKeyFrame,
                                                  previousStillSending: !admitted || entry.connection.frameBacklogged(video: key.video))
            if delivery.send {
                entry.connection.sendEncodedFrame(frame.data)
                viewers[id]?.rate?.noteSent(stamp: frame.stamp, bytes: frame.payloadBytes, at: now)
            }
            viewers[id]?.needsKeyFrame = delivery.needsKeyFrame
            wantsKeyFrame = wantsKeyFrame || delivery.wantsKeyFrame
        }
        if wantsKeyFrame, key.video { renderers[key]?.requestKeyFrame() }
        refreshBacklog(key)
    }

    /// 视频流一种样式共用一个编码器:码率取这些网页里最低的。
    private func refreshBitRate(_ key: Key) {
        guard key.video,
              let lowest = viewers.values.filter({ $0.key == key }).compactMap({ $0.rate?.encoderBitRate }).min() else { return }
        renderers[key]?.setVideoBitRate(lowest)
    }

    /// 提前量取这些网页里「从画到上屏」最久的那个(共用一份画面,宁可稍早、不拖后)。
    private func refreshLead(_ key: Key) {
        let longest = viewers.values.filter { $0.key == key }.compactMap { $0.rate?.displayLatency }.max()
        renderers[key]?.setLeadTarget(longest.map { Int($0 * 1000) } ?? 0)
    }

    /// 这些网页全都排满了(或超了在途上限)时出帧线程先不画,同副屏。
    private func refreshBacklog(_ key: Key) {
        let now = CACurrentMediaTime()
        let entries = viewers.values.filter { $0.key == key }
        renderers[key]?.setSendBacklogged(!entries.isEmpty && entries.allSatisfy {
            $0.connection.frameBacklogged(video: key.video) || !($0.rate?.admits(at: now) ?? true)
        })
    }

    /// `debug/state` 的 `obsStage`:几个网页、几个渲染器(样式、推法、尺寸、拼帧尺寸、帧率、出了几帧、提前量)。
    var debugState: [String: Any] {
        var list: [[String: Any]] = []
        for (key, renderer) in renderers {
            let plan = renderer.plan
            var entry: [String: Any] = ["style": key.style.rawValue, "video": key.video, "size": plan.size.id,
                                        "render": "\(plan.canvas.pixelWidth)x\(plan.canvas.pixelHeight)", "fps": plan.frameRate,
                                        "frames": renderer.framesRendered, "leadMs": Int(renderer.leadMs)]
            if let packing = plan.packing { entry["packed"] = "\(packing.packedWidth)x\(packing.packedHeight)" }
            list.append(entry)
        }
        return ["viewers": viewers.count, "renderers": list]
    }
}

// MARK: - 数据源

/// OBS 那条的数据源:歌词跟屏上同一份(`StageLiveSource`,广告 / 口白期间交空文档),时间轴有三处不同:
/// - **不减输出设备延迟**:OBS 收的是系统混音那一路,在进蓝牙耳机之前;
/// - **扣掉「全部播放器」那档偏移**(`ObsStageTimeline.deviceOffsetMs`,原 OBS 那条的规则);
/// - **在播时加提前量**:网页晚放多久就提前画多久,屏上歌词跟 OBS 收到的声音对得上。
@MainActor
final class ObsStageSource: StageSource {
    let live: StageLiveSource
    /// 提前量(毫秒,墙钟)。
    var leadMs: Double = 0

    init(includesPageExtras: Bool) {
        live = StageLiveSource(compensatesOutputLatency: false, blanksDuringBreaks: true, includesPageExtras: includesPageExtras)
    }

    var document: StageDocument { live.document }
    var documentVersion: Int { live.documentVersion }
    var artwork: CGImage? { live.artwork }
    var artworkVersion: Int { live.artworkVersion }

    func sample(now: CFTimeInterval) -> StageSourceSample {
        var s = live.sample(now: now)
        let offsets = LyricsOffsetStore.shared
        let device = ObsStageTimeline.deviceOffsetMs(bundleID: LocalPlaybackSource.shared.lastResolvedBundleID,
                                                     playerOffsets: offsets.playerOffsets, globalOffsetMs: offsets.globalOffsetMs)
        s.timeMs -= Double(device)
        if s.playing, leadMs > 0 { s.timeMs += leadMs * max(0, s.rate) }
        return s
    }
}

// MARK: - 渲染器

/// 一种样式、一种推法的画面。图层树:
///
///     root(像素,出帧线程画它;不透明时垫歌词窗口那一色)
///     └ wrapper(点,上下翻一次:CARenderer 画进 Metal 纹理是第 0 行在底,视频要第 0 行在顶)
///       ├ [窗口] 背景(Metal 画进 IOSurface,设成 contents)→ 歌词舞台 → 左栏(封面和歌名)
///       └ [悬浮歌词] 淡入淡出那一层 → 面板(画布底部居中)→ 悬浮歌词舞台
///
/// 主线程按帧率走:取样 → 时钟 → 背景 → 场景 → 提交,再叫出帧线程画。没人看得见、没在播且全都停稳时不画(网页留着最后一帧)。
@MainActor
final class ObsStageRenderer {
    let plan: ObsStagePlan
    let video: Bool
    var onFrame: ((WebLyricsScreenFrame) -> Void)?
    var onText: ((String) -> Void)?
    private(set) var framesRendered = 0

    /// 没在出帧时主线程看状态的节拍。
    private static let idleInterval: TimeInterval = 1.0 / 4
    /// 状态刚变(换歌、换参数、左栏出没)的这一段照在播的节拍出帧,过渡动画(CA 动画)才画得全。
    private static let transitionHold: CFTimeInterval = 1.2
    /// 提前量每秒最多挪这么多、按这么大一格取整(同副屏)。
    private static let leadSlewPerSecond = 0.2
    private static let leadStepMs = 25.0
    /// 参数(设置、调参文件)每隔这么久核一次;设置一变另外当场核。
    private static let parameterCheckInterval: CFTimeInterval = 2

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let root = CALayer()
    private let wrapper = CALayer()
    private let fade = CALayer()
    private let panelHost = CALayer()
    private let source: ObsStageSource
    private var clock: StageClock
    private var params: StageSurfaceParameters
    private var overlayScene: StageOverlayScene?
    private var listScene: StageListScene?
    private var pane: StagePlayerPaneLayer?
    private var paneFeed: StagePlayerFeed?
    private var paneState = StagePlayerPaneState()
    private var backdrop: ObsStageBackdrop?
    private var backdropStyle: LyricsWindowBackdropStyle?
    private var frames: ObsStageFrameSource?
    private var timer: DispatchSourceTimer?
    private var timerInterval: TimeInterval = 0
    private var subs: [AnyCancellable] = []
    private var running = false

    private var documentVersion = -1
    private var artworkVersion = -1
    private var appliedAudioCorrectionMs = 0.0
    private var lastTick: CFTimeInterval?
    private var activeUntil: CFTimeInterval = 0
    /// 停稳之后还欠一帧(把停稳的样子画出去)。
    private var idleFramePending = true
    private var viewersVisible = true
    private var fadeOpacity = 0.0
    private var parametersCheckedAt: CFTimeInterval = 0
    private var parametersDirty = false
    private var panel: CGRect = .zero

    private var leadTargetMs = 0
    private var leadExact = 0.0
    private(set) var leadMs = 0.0
    private var leadUpdatedAt: CFTimeInterval?
    private var lastTimeline: (positionMs: Int, at: TimeInterval, playing: Bool)?
    private var pendingCutFrom: Double?

    init?(plan: ObsStagePlan, video: Bool) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        queue.label = "ObsStage"
        self.device = device
        commandQueue = queue
        self.plan = plan
        self.video = video
        source = ObsStageSource(includesPageExtras: plan.style == .window)
        params = Self.currentParameters(for: plan.style)
        clock = StageClock(parameters: params.clock)
        buildTree()
    }

    var isReady: Bool { frames != nil }

    private var points: CGSize { plan.canvas.pointSize }
    private var scale: CGFloat { CGFloat(plan.canvas.scale) }
    private var activeInterval: TimeInterval { 1.0 / Double(plan.frameRate) }

    /// 跟屏上同一份参数:悬浮歌词照「悬浮歌词」那几组(「随背景自动调整」关掉:直播画面背后是什么不知道,用固定强度),
    /// 歌词窗口照「歌词窗口」那几组。调参文件(`lyrimuse-stage-params.json`)在底下。
    static func currentParameters(for style: ObsStageStyle) -> StageSurfaceParameters {
        switch style {
        case .overlay:
            var floating = FloatingLyricsController.style(from: AppSettings.shared)
            floating.adaptiveShadow = false
            return floating.applied(to: LyricsStageController.shared.parameters.overlay)
        case .window:
            return StageLyricsWindowController.parameters(on: LyricsStageController.shared.parameters.window)
        }
    }

    private func buildTree() {
        let canvas = plan.canvas
        let quiet: [String: any CAAction] = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "hidden": NSNull(),
                                             "opacity": NSNull(), "contents": NSNull(), "backgroundColor": NSNull(),
                                             "sublayers": NSNull(), "transform": NSNull()]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [root, wrapper, fade, panelHost] { layer.actions = quiet }
        root.anchorPoint = .zero
        root.bounds = CGRect(x: 0, y: 0, width: canvas.pixelWidth, height: canvas.pixelHeight)
        root.position = .zero
        if !plan.transparent {
            let plain = LyricsWindowBackdropStyle.plainColor
            root.backgroundColor = CGColor(srgbRed: plain[0], green: plain[1], blue: plain[2], alpha: 1)
        }
        wrapper.anchorPoint = .zero
        wrapper.bounds = CGRect(origin: .zero, size: points)
        wrapper.position = CGPoint(x: 0, y: canvas.pixelHeight)
        wrapper.transform = CATransform3DMakeScale(scale, -scale, 1)
        root.addSublayer(wrapper)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        switch plan.style {
        case .overlay:
            fade.frame = CGRect(origin: .zero, size: points)
            fade.opacity = 0
            wrapper.addSublayer(fade)
            fade.addSublayer(panelHost)
            let scene = StageOverlayScene(params: params)
            scene.reduceMotion = reduceMotion
            scene.anchor = .bottom
            scene.needsDisplay = { [weak self] in self?.wake() }
            panelHost.addSublayer(scene.root)
            overlayScene = scene
            placePanel()
        case .window:
            if !plan.transparent {
                let made = ObsStageBackdrop(device: device, commandQueue: commandQueue, pointSize: points, scale: Double(canvas.scale))
                made.layer.frame = CGRect(origin: .zero, size: points)
                made.onChange = { [weak self] in self?.wake() }
                wrapper.addSublayer(made.layer)
                backdrop = made
            }
            let scene = StageListScene(params: params)
            scene.reduceMotion = reduceMotion
            scene.needsDisplay = { [weak self] in self?.wake() }
            wrapper.addSublayer(scene.root)
            listScene = scene
            let paneLayer = StagePlayerPaneLayer()
            paneLayer.showsTitleButtons = false
            paneLayer.reduceMotion = reduceMotion
            paneLayer.frame = CGRect(origin: .zero, size: points)
            paneLayer.isHidden = true
            wrapper.addSublayer(paneLayer)
            pane = paneLayer
            scene.setViewport(points, scale: scale, region: nil, animated: false)
            applyBackdropStyle()
        }
        CATransaction.commit()
    }

    // MARK: 起停

    func start() {
        guard !running else { return }
        running = true
        frames = ObsStageFrameSource(root: root, plan: plan, video: video, device: device, commandQueue: commandQueue) {
            [weak self] frame in
            guard let self else { return }
            self.framesRendered += 1
            self.onFrame?(frame)
        }
        if plan.style == .window {
            let feed = StagePlayerFeed()
            feed.onChange = { [weak self] state in self?.applyPane(state) }
            paneFeed = feed
            applyPane(feed.state)
        }
        // 设置一变(样式、背景、左栏)下一拍重算参数;播放状态一变立刻醒过来,不等闲着时那 4Hz。
        let p = PlaybackCoordinator.shared
        subs = [
            AppSettings.shared.objectWillChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.parametersDirty = true
                    self?.wake()
                },
            Publishers.Merge4(p.$isPlayingNow.map { _ in () }, p.$isPlayingSmoothed.map { _ in () },
                              p.$title.map { _ in () }, p.$anchor.map { _ in () })
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.wake() },
        ]
        obsLogger.notice("obs renderer start style=\(self.plan.style.rawValue, privacy: .public) size=\(self.plan.size.id, privacy: .public) render=\(self.plan.canvas.pixelWidth, privacy: .public)x\(self.plan.canvas.pixelHeight, privacy: .public) fps=\(self.plan.frameRate, privacy: .public) transparent=\(self.plan.transparent, privacy: .public) video=\(self.video, privacy: .public)")
        wake()
    }

    func stop() {
        running = false
        timer?.cancel()
        timer = nil
        timerInterval = 0
        subs = []
        paneFeed = nil
        frames?.stop()
        frames = nil
        backdrop?.stop()
        obsLogger.notice("obs renderer stop style=\(self.plan.style.rawValue, privacy: .public) frames=\(self.framesRendered, privacy: .public)")
    }

    // MARK: 分发那边来的

    func setViewersVisible(_ visible: Bool) {
        guard visible != viewersVisible else { return }
        viewersVisible = visible
        if visible { requestFrame() }
    }

    func setSendBacklogged(_ backlogged: Bool) { frames?.setSendBacklogged(backlogged) }
    func requestKeyFrame() { frames?.requestKeyFrame() }
    func setVideoBitRate(_ bitRate: Int) { frames?.setVideoBitRate(bitRate) }

    func setLeadTarget(_ ms: Int) {
        leadTargetMs = max(0, ms)
    }

    /// 新网页连上、重新看得见:就算停稳了也补一帧(视频流从关键帧开始)。
    func requestFrame() {
        idleFramePending = true
        activeUntil = max(activeUntil, CACurrentMediaTime() + 0.2)
        wake()
    }

    /// 有变化:回到出帧的节拍。
    private func wake() {
        guard running else { return }
        idleFramePending = true
        setTimer(activeInterval)
    }

    private func setTimer(_ interval: TimeInterval) {
        guard running, interval != timerInterval else { return }
        timerInterval = interval
        let ms = max(1, Int((interval * 1000).rounded()))
        if let timer {
            timer.schedule(deadline: .now() + .milliseconds(ms), repeating: .milliseconds(ms), leeway: .milliseconds(2))
            return
        }
        let made = DispatchSource.makeTimerSource(queue: .main)
        made.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.tick() }
        }
        made.schedule(deadline: .now(), repeating: .milliseconds(ms), leeway: .milliseconds(2))
        made.resume()
        timer = made
    }

    // MARK: 参数、左栏、背景

    /// 设置或调参文件变了:重算参数,变了才交给场景(只改每帧现读的项时场景不重建)。
    private func refreshParameters(now: CFTimeInterval) {
        parametersCheckedAt = now
        parametersDirty = false
        let next = Self.currentParameters(for: plan.style)
        if next != params {
            params = next
            clock.parameters = next.clock
            overlayScene?.setParameters(next)
            listScene?.setParameters(next)
            if plan.style == .overlay { placePanel() }
            activeUntil = now + Self.transitionHold
        }
        applyBackdropStyle()
        if plan.style == .window { refreshPane() }
    }

    /// 悬浮歌词的面板:画布底部居中(`ObsStageOverlayLayout`),换了大小才重排。
    private func placePanel() {
        guard let scene = overlayScene else { return }
        let font = CGFloat(params.fontSize(columnWidth: Double(points.width)))
        let next = ObsStageOverlayLayout.panelFrame(canvas: points, fontSize: font, style: params.overlay)
        guard next != panel else { return }
        panel = next
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // wrapper 里是 y 向上的点坐标,面板框是 y 向下的:换一下。
        panelHost.frame = CGRect(x: next.minX, y: points.height - next.maxY, width: next.width, height: next.height)
        scene.setViewport(next.size, scale: scale)
        CATransaction.commit()
    }

    /// 歌词窗口的背景:动态背景开着时画 Metal 背景,关着时露出 root 那一层近黑纯色;背景亮度叠到参数上。透明时两样都没有。
    private func applyBackdropStyle() {
        guard let backdrop else { return }
        let style = StageLyricsWindowController.backdropStyle(from: AppSettings.shared)
        guard style != backdropStyle else { return }
        backdropStyle = style
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.layer.isHidden = !style.enabled
        CATransaction.commit()
        backdrop.setParameters(style.applied(to: .macOS))
        activeUntil = CACurrentMediaTime() + Self.transitionHold
    }

    /// 左栏选项变了(「显示封面和歌名」):按此刻的状态重排一次。
    func refreshPane() {
        applyPane(paneState)
    }

    /// 左栏:只画封面和歌名(`ObsStageWindowOptions`),歌词栏让到右边那一段;什么都没在放时左栏不出。
    private func applyPane(_ state: StagePlayerPaneState) {
        guard let pane, let scene = listScene else { return }
        paneState = state
        let options = ObsStageWindowOptions(showsArtwork: AppSettings.shared.obsWindowShowsArtwork, transparent: plan.transparent)
        let layout = LyricsWindowPlayerLayout(size: points, options: options.paneOptions, showsVolume: false, hasTrack: state.hasTrack)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pane.isHidden = !layout.paneVisible
        if layout.paneVisible { pane.apply(state, layout: layout, scale: scale) }
        scene.setViewport(points, scale: scale, region: layout.lyricsRegion, animated: true)
        CATransaction.commit()
        activeUntil = CACurrentMediaTime() + Self.transitionHold
        wake()
    }

    // MARK: 每一拍

    /// 提前量往目标挪一步(每秒最多 0.2 秒、25ms 一格);在播时发现暂停、跳转,押错的那段帧叫网页丢掉(同副屏)。
    private func updateLead(_ now: CFTimeInterval) {
        let elapsed = leadUpdatedAt.map { now - $0 } ?? 0
        leadUpdatedAt = now
        let reach = Self.leadSlewPerSecond * elapsed * 1000
        leadExact += max(-reach, min(reach, Double(leadTargetMs) - leadExact))
        let previousLead = leadMs
        leadMs = (leadExact / Self.leadStepMs).rounded() * Self.leadStepMs
        source.leadMs = leadMs
        let p = PlaybackCoordinator.shared
        let position = p.lyricsTimelineMs()
        let playing = p.lyricsClockRunning
        let rate = p.anchor.map { $0.rate > 0 ? $0.rate : 1 } ?? 1
        if let window = WebLyricsPredictionCut.window(leadMs: Int(previousLead), previous: lastTimeline, positionMs: position,
                                                      now: now, playing: playing, rate: rate) {
            pendingCutFrom = window.from
        }
        lastTimeline = (position, now, playing)
    }

    /// 悬浮歌词露不露出来:有一首在放、不在广告 / 口白里、没开「暂停时隐藏」或正在播。
    private var overlayShows: Bool {
        let p = PlaybackCoordinator.shared
        return ObsStageVisibility.overlayShows(hasTrack: !p.title.isEmpty, onBreak: p.isCurrentTrackAdBreak || p.isRadioTalkBreak,
                                               playing: p.isPlayingSmoothed, hideWhenNotPlaying: AppSettings.shared.hideWhenNotPlaying)
    }

    private func tick() {
        guard running else { return }
        let now = CACurrentMediaTime()
        let dtMs = lastTick.map { min(250, max(0, (now - $0) * 1000)) } ?? 16
        lastTick = now
        if parametersDirty || now - parametersCheckedAt >= Self.parameterCheckInterval { refreshParameters(now: now) }
        guard viewersVisible else {
            setTimer(Self.idleInterval)
            return
        }
        updateLead(now)
        var changed = false
        var documentChanged = false
        if source.documentVersion != documentVersion {
            documentVersion = source.documentVersion
            overlayScene?.setDocument(source.document)
            listScene?.setDocument(source.document)
            clock.invalidate()
            clock.resetExternalCorrection(immediately: true)
            documentChanged = true
            changed = true
            activeUntil = now + Self.transitionHold
        }
        if source.artworkVersion != artworkVersion {
            artworkVersion = source.artworkVersion
            backdrop?.setArtwork(source.artwork, seedKey: ObsStageBackdrop.currentTrackSeedKey())
            changed = true
        }
        let sample = source.sample(now: now)
        // 实时音频对齐的会话修正,接法同屏上(`StageHostView.renderFrame`):换了文档时直接就位,否则渐进靠过去。
        if documentChanged || sample.audioCorrectionMs != appliedAudioCorrectionMs {
            if documentChanged {
                clock.snapExternalCorrection(offsetMs: sample.audioCorrectionMs)
            } else {
                clock.applyExternalCorrection(offsetMs: sample.audioCorrectionMs, confidence: 1)
            }
            appliedAudioCorrectionMs = sample.audioCorrectionMs
        }
        let step = clock.advance(sampleMs: sample.timeMs, rate: sample.rate, playing: sample.playing, dtMs: dtMs)
        var shows = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlayScene?.update(timeMs: step.timeMs, dtMs: step.dtMs, jumped: step.jumped, now: now)
        listScene?.update(timeMs: step.timeMs, dtMs: step.dtMs, jumped: step.jumped, now: now)
        if plan.style == .overlay {
            shows = overlayShows
            let next = ObsStageVisibility.stepOpacity(fadeOpacity, toward: shows ? 1 : 0, dt: dtMs / 1000)
            if next != fadeOpacity {
                fadeOpacity = next
                fade.opacity = Float(next)
                changed = true
            }
        }
        if let backdrop, !backdrop.layer.isHidden,
           backdrop.step(now: now, animating: sample.playing && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
            changed = true
        }
        CATransaction.commit()
        CATransaction.flush()
        if let from = pendingCutFrom {
            pendingCutFrom = nil
            onText?(WebLyricsPredictionCut.message((from, CACurrentMediaTime() * 1000 + WebLyricsPredictionCut.settleMs)))
        }

        let settled = (overlayScene?.isSettled(now: now) ?? true) && (listScene?.isSettled(now: now) ?? true)
            && !(backdrop?.isBusy ?? false)
        let fadeSettled = plan.style != .overlay || fadeOpacity == (shows ? 1 : 0)
        // 悬浮歌词藏起来(淡完)时在播也不用画;歌词窗口在播时背景一直在转。
        let contentLive = sample.playing && (plan.style == .window || fadeOpacity > 0)
        let busy = contentLive || !settled || !fadeSettled || now < activeUntil || changed
        if busy || idleFramePending {
            idleFramePending = busy
            frames?.render(at: now)
        }
        setTimer(busy ? activeInterval : Self.idleInterval)
    }
}

// MARK: - 歌词窗口的背景

/// 歌词窗口样式的 Metal 背景:同窗口那一套(`StageBackdropScene`,四个 pass),主线程每拍编进三块轮换的 IOSurface 之一,
/// 设成最底下那层图层的 contents。用的是出帧那条命令队列:GPU 按提交顺序执行,背景总在 CARenderer 画字之前画完;三块轮换,
/// 正在被画的那块不会是图层此刻挂着的那块。背景本身最多 `framesPerSecond`(30)帧,只在播放时转(暂停时停在原处)。
/// 换歌时按「歌手|歌名」定起转角度(第 46 条)、暗 / 亮两套系数跟 App 的外观(第 47 条),同窗口(`StageBackdropView`)。
/// 「随音乐律动」不跟(见 15 章 §8)。
@MainActor
final class ObsStageBackdrop {
    let layer = CALayer()
    /// 封面换好、管线编好(需要再画一帧)。
    var onChange: (() -> Void)?

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pointSize: CGSize
    private let scale: Double
    private var scene: StageBackdropScene?
    private var textureCache: CVMetalTextureCache?
    private var surfaces: [(buffer: CVPixelBuffer, cv: CVMetalTexture, texture: MTLTexture)] = []
    private var nextSurface = 0
    private var hasFrame = false
    private var dirty = true
    private var stopped = false
    private var clock = 0.0
    private var lastStep: CFTimeInterval?
    private var lastRender: CFTimeInterval = -.infinity
    private var base = StageBackdropParameters.macOS
    private var overrides: StageBackdropOverrides?
    private var effective = StageBackdropParameters.macOS
    private var lastImage: CGImage?
    private var lastSeedKey: String?
    private var artworkTicket = 0
    private var currentArtwork: StageBackdropArtwork?
    /// 目标封面的转角偏移(秒,三份副本按 `clock + phaseOffset` 转)和它是按哪首歌定的。
    private var phaseOffset = 0.0
    private var seededKey: String?
    private var schemeRamp = StageBackdropRamp(value: StageBackdropColorScheme.dark.mixValue)

    init(device: MTLDevice, commandQueue: MTLCommandQueue, pointSize: CGSize, scale: Double) {
        self.device = device
        self.commandQueue = commandQueue
        self.pointSize = pointSize
        self.scale = scale
        layer.actions = ["contents": NSNull(), "hidden": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer.contentsGravity = .resize
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        textureCache = cache
        recomputeEffective()
        StageBackdropEncoder.load(device: device) { [weak self] result in
            MainActor.assumeIsolated { self?.encoderLoaded(result) }
        }
        // 调参文件(`lyrimuse-stage-backdrop.json`)读一次,同窗口那份生效参数。
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let read = StageBackdropTuning.file.read()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.applyOverrides(read) }
            }
        }
    }

    func stop() {
        stopped = true
        surfaces = []
        layer.contents = nil
    }

    /// 还在换封面 / 换配色(过渡没走完),或者有一帧欠着没画。
    var isBusy: Bool {
        dirty || (scene?.isTransitioning ?? false) || schemeRamp.isRunning(at: CACurrentMediaTime())
    }

    /// 这一刻正在放的那首的「歌手|歌名」(第 46 条起转角度的种子);两样都空时不给。
    static func currentTrackSeedKey() -> String? {
        let playback = PlaybackCoordinator.shared
        guard !(playback.artist.isEmpty && playback.title.isEmpty) else { return nil }
        return StageBackdropPhase.seedKey(artist: playback.artist, title: playback.title)
    }

    func setParameters(_ p: StageBackdropParameters) {
        guard p != base else { return }
        base = p
        recomputeEffective()
    }

    private func applyOverrides(_ next: StageBackdropOverrides?) {
        guard next != overrides else { return }
        overrides = next
        recomputeEffective()
    }

    private func recomputeEffective() {
        var next = base.sanitized()
        if let overrides, let applied = overrides.applied(to: next) { next = applied }
        guard next != effective else { return }
        effective = next
        scene?.parameters = next
        dirty = true
        onChange?()
    }

    private func encoderLoaded(_ result: Result<StageBackdropEncoder, Error>) {
        guard !stopped, case .success(let encoder) = result else { return }
        do {
            let made = try StageBackdropScene(encoder: encoder, parameters: effective)
            made.setArtwork(currentArtwork, at: CACurrentMediaTime(), animated: false, phaseOffset: phaseOffset)
            scene = made
            dirty = true
            onChange?()
        } catch {
            obsLogger.error("obs backdrop scene failed error=\(String(describing: error), privacy: .public)")
        }
    }

    /// 换封面。缩图在后台做;连着换几张时只有最后一张生效。`seedKey` 是这一刻正在放的那首(`currentTrackSeedKey`),
    /// 当场记下:同一张专辑封面换了一首歌也要按新歌重定起转角度。
    func setArtwork(_ image: CGImage?, seedKey: String?) {
        let seed = effective.phasePerTrack ? seedKey : nil
        if let image, let lastImage, image === lastImage, seed == lastSeedKey { return }
        lastImage = image
        lastSeedKey = seed
        artworkTicket += 1
        let ticket = artworkTicket
        guard let image else {
            applyArtwork(nil, ticket: ticket, seedKey: seed)
            return
        }
        let side = effective.artworkSide
        let box = ObsStageImageBox(image: image)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let prepared = StageBackdropArtwork.prepare(box.image, side: side)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.applyArtwork(prepared, ticket: ticket, seedKey: seed) }
            }
        }
    }

    private func applyArtwork(_ artwork: StageBackdropArtwork?, ticket: Int, seedKey: String?) {
        guard ticket == artworkTicket, !stopped else { return }
        currentArtwork = artwork
        // 换了一首:新封面此刻的转角 = 这首歌的起转时刻(动画时钟 + 偏移),之后跟着时钟走,暂停时一起停。
        if let seedKey, seedKey != seededKey {
            seededKey = seedKey
            phaseOffset = StageBackdropPhase.startTime(seedKey: seedKey, parameters: effective) - clock
        }
        guard let scene else { return }
        if scene.setArtwork(artwork, at: CACurrentMediaTime(), animated: hasFrame, phaseOffset: phaseOffset) {
            dirty = true
            onChange?()
        }
    }

    /// 到点就画一帧(在播时按 `framesPerSecond`;停着时只在换封面、换参数时画)。画了返回 true(图层的 contents 换了)。
    func step(now: CFTimeInterval, animating: Bool) -> Bool {
        if animating, let last = lastStep { clock += min(max(0, now - last), 0.25) }
        lastStep = now
        guard !stopped, let scene else { return false }
        // 暗 / 亮两套系数跟 App 的外观(设置 › 通用 › 外观),切换时过渡,同窗口的 `resolvedColorScheme`。
        var appIsDark: Bool?
        if let app = NSApp { appIsDark = app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
        let scheme = StageBackdropColorScheme.resolved(explicit: .dark, appIsDark: appIsDark,
                                                       followsAppAppearance: effective.followsAppAppearance)
        let schemeTarget = schemeRamp.to
        schemeRamp.retarget(scheme.mixValue, at: now, duration: effective.colorSchemeTransitionDuration, animated: hasFrame)
        if schemeRamp.to != schemeTarget { dirty = true }
        let wants = dirty || animating || scene.isTransitioning || schemeRamp.isRunning(at: now)
        guard wants, now - lastRender >= 1 / max(1, effective.framesPerSecond) - 0.002 else { return false }
        let layout = StageBackdropLayout.make(viewSize: pointSize, backingScale: scale, parameters: effective)
        guard ensureSurfaces(width: layout.drawableWidth, height: layout.drawableHeight),
              let commandBuffer = commandQueue.makeCommandBuffer() else { return false }
        commandBuffer.label = "ObsStage.backdrop"
        let slot = surfaces[nextSurface]
        nextSurface = (nextSurface + 1) % surfaces.count
        do {
            try scene.encodeFrame(commandBuffer, target: slot.texture, viewSize: pointSize, backingScale: scale, time: clock,
                                  now: now, schemeMix: schemeRamp.value(at: now))
        } catch {
            obsLogger.error("obs backdrop encode failed error=\(String(describing: error), privacy: .public)")
            return false
        }
        commandBuffer.commit()
        layer.contents = CVPixelBufferGetIOSurface(slot.buffer)?.takeUnretainedValue()
        lastRender = now
        hasFrame = true
        dirty = false
        return true
    }

    /// 三块 IOSurface(BGRA,Metal 可写)。尺寸跟着背景的绘制尺寸(调参文件可以把它压小)。
    private func ensureSurfaces(width: Int, height: Int) -> Bool {
        if let first = surfaces.first, CVPixelBufferGetWidth(first.buffer) == width, CVPixelBufferGetHeight(first.buffer) == height {
            return true
        }
        surfaces = []
        guard let cache = textureCache, width > 0, height > 0 else { return false }
        var made: [(buffer: CVPixelBuffer, cv: CVMetalTexture, texture: MTLTexture)] = []
        for _ in 0..<3 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary,
                                &buffer)
            var cvTexture: CVMetalTexture?
            if let buffer { CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, .bgra8Unorm, width, height, 0, &cvTexture) }
            guard let buffer, let cvTexture, let texture = CVMetalTextureGetTexture(cvTexture) else { return false }
            made.append((buffer, cvTexture, texture))
        }
        surfaces = made
        nextSurface = 0
        return true
    }
}

/// 把 CGImage 交给后台线程缩图:只在两头各碰一次。
private struct ObsStageImageBox: @unchecked Sendable {
    let image: CGImage
}

// MARK: - 出帧线程

/// OBS 的出帧线程:主线程每拍提交完叫一次 `render`,这里在自己的串行队列上用 `CARenderer` 画渲染树。
///
/// - 不透明:直接画进交给编码器的像素缓冲(IOSurface),同副屏。
/// - 透明:先清空一块画布大小的中间纹理(CARenderer 只往上画,不保证清底),画进去,再用一个 pass 把颜色(预乘后的 RGB)
///   和 alpha 按 `ObsAlphaPacking` 拼进像素缓冲。清空、CARenderer、拼帧都在同一条命令队列上,按提交顺序执行。
///
/// 在途最多 2 帧,满了跳过这一拍;网页全都排满(主线程报)时也跳过。像素缓冲轮着用三块。编码在编码队列上按画的顺序一次一帧。
final class ObsStageFrameSource: @unchecked Sendable {
    private static let maxFramesInFlight = 2
    private static let jpegQuality = 0.82

    private let queue = DispatchQueue(label: "io.github.ding113.cantilena.obs-stage.frames", qos: .userInteractive)
    private let encodeQueue = DispatchQueue(label: "io.github.ding113.cantilena.obs-stage.encode", qos: .userInteractive)
    private let onFrame: @MainActor (WebLyricsScreenFrame) -> Void
    private let commandQueue: MTLCommandQueue

    private struct Slot {
        /// 交给编码器的那块(透明时是拼好的尺寸)。
        let buffer: CVPixelBuffer
        let target: CVMetalTexture
        /// 透明时 CARenderer 先画进这块(画布尺寸,私有存储);不透明时 nil。
        let scratch: MTLTexture?
    }

    // 以下只在 `queue` 上读写。
    private let renderer: CARenderer
    private let slots: [Slot]
    private let textureCache: CVMetalTextureCache
    private let packer: ObsStagePacker?
    private let packing: ObsAlphaPacking?
    private let videoEncoder: WebLyricsVideoEncoder?
    private let jpegEncoder: WebLyricsFrameEncoder?
    private var nextSlot = 0
    private var framesInFlight = 0
    private var sendBacklogged = false
    private var stopped = false

    @MainActor
    init?(root: CALayer, plan: ObsStagePlan, video: Bool, device: MTLDevice, commandQueue: MTLCommandQueue,
          onFrame: @escaping @MainActor (WebLyricsScreenFrame) -> Void) {
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard let cache else { return nil }
        let w = plan.encodedWidth, h = plan.encodedHeight
        let packing = plan.packing
        var packer: ObsStagePacker?
        if packing != nil {
            guard let built = ObsStagePacker.make(device: device) else { return nil }
            packer = built
        }
        var made: [Slot] = []
        for _ in 0...Self.maxFramesInFlight {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary,
                                &buffer)
            var cvTexture: CVMetalTexture?
            if let buffer { CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, .bgra8Unorm, w, h, 0, &cvTexture) }
            guard let buffer, let cvTexture, CVMetalTextureGetTexture(cvTexture) != nil else { return nil }
            var scratch: MTLTexture?
            if packing != nil {
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: plan.canvas.pixelWidth,
                                                                    height: plan.canvas.pixelHeight, mipmapped: false)
                desc.usage = [.renderTarget, .shaderRead]
                desc.storageMode = .private
                guard let texture = device.makeTexture(descriptor: desc) else { return nil }
                texture.label = "ObsStage.scratch"
                scratch = texture
            }
            made.append(Slot(buffer: buffer, target: cvTexture, scratch: scratch))
        }
        guard let first = made.first, let firstTarget = first.scratch ?? CVMetalTextureGetTexture(first.target) else { return nil }
        var videoEncoder: WebLyricsVideoEncoder?
        var jpegEncoder: WebLyricsFrameEncoder?
        if video {
            guard let encoder = WebLyricsVideoEncoder(width: w, height: h) else { return nil }
            videoEncoder = encoder
        } else {
            guard let encoder = WebLyricsFrameEncoder(width: w, height: h, scaled: false, quality: Self.jpegQuality) else { return nil }
            jpegEncoder = encoder
        }
        let r = CARenderer(mtlTexture: firstTarget, options: [kCARendererColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                              kCARendererMetalCommandQueue: commandQueue])
        r.layer = root
        r.bounds = root.bounds
        renderer = r
        slots = made
        textureCache = cache
        self.packer = packer
        self.packing = packing
        self.videoEncoder = videoEncoder
        self.jpegEncoder = jpegEncoder
        self.commandQueue = commandQueue
        self.onFrame = onFrame
    }

    /// 主线程刚提交了这一拍:画一帧。`time` 是这一拍的时刻(画帧时刻,网页按它匀速放)。
    func render(at time: CFTimeInterval) {
        queue.async { self.draw(at: time) }
    }

    func setSendBacklogged(_ backlogged: Bool) {
        queue.async { self.sendBacklogged = backlogged }
    }

    func requestKeyFrame() {
        videoEncoder?.requestKeyFrame()
    }

    func setVideoBitRate(_ bitRate: Int) {
        videoEncoder?.setBitRate(bitRate)
    }

    func stop() {
        queue.async {
            self.stopped = true
            // 编码跑在 encodeQueue 上:作废排在已经派过去的那几帧后面。
            let video = self.videoEncoder, jpeg = self.jpegEncoder
            self.encodeQueue.async {
                video?.invalidate()
                jpeg?.invalidate()
            }
        }
    }

    private func draw(at time: CFTimeInterval) {
        guard !stopped, !sendBacklogged, framesInFlight < Self.maxFramesInFlight else { return }
        let slot = slots[nextSlot]
        guard let target = CVMetalTextureGetTexture(slot.target) else { return }
        nextSlot = (nextSlot + 1) % slots.count
        if let scratch = slot.scratch {
            guard let clear = commandQueue.makeCommandBuffer() else { return }
            clear.label = "ObsStage.clear"
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = scratch
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            clear.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
            clear.commit()
        }
        renderer.setDestination(slot.scratch ?? target)
        renderer.beginFrame(atTime: time, timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return }
        commandBuffer.label = "ObsStage.frame"
        if let scratch = slot.scratch, let packer, let packing {
            packer.encode(commandBuffer, source: scratch, target: target, packing: packing)
        }
        framesInFlight += 1
        let pixelBuffer = slot.buffer
        let presentation = CMTime(value: CMTimeValue(time * 1000), timescale: 1000)
        let video = videoEncoder, jpeg = jpegEncoder
        let encodeQueue = encodeQueue
        // 同一条命令队列按提交顺序执行:这条跑完时,CARenderer 那一帧(和拼帧)已经在像素缓冲里。
        commandBuffer.addCompletedHandler { [weak self] _ in encodeQueue.async {
            if let video {
                video.encode(pixelBuffer, at: presentation, stamp: time * 1000) { frame in self?.finish(frame) }
            } else if let jpeg {
                jpeg.encode(pixelBuffer, at: presentation) { data in
                    self?.finish(data.map { Self.jpegFrame($0, renderedAt: time) })
                }
            } else {
                self?.finish(nil)
            }
        } }
        commandBuffer.commit()
    }

    /// 逐帧 JPEG 的一帧 = 画帧时刻(毫秒,大端 Float64)+ JPEG,同副屏。
    private static func jpegFrame(_ jpeg: Data, renderedAt: CFTimeInterval) -> WebLyricsScreenFrame {
        var stamp = (renderedAt * 1000).bitPattern.bigEndian
        var payload = Data(capacity: 8 + jpeg.count)
        payload.append(Data(bytes: &stamp, count: 8))
        payload.append(jpeg)
        return WebLyricsScreenFrame(data: WebSocketFrame.encode(payload, opcode: .binary), isKeyFrame: true,
                                    stamp: renderedAt * 1000, payloadBytes: payload.count)
    }

    private func finish(_ frame: WebLyricsScreenFrame?) {
        queue.async { self.framesInFlight -= 1 }
        guard let frame else { return }
        let onFrame = onFrame
        DispatchQueue.main.async {
            MainActor.assumeIsolated { onFrame(frame) }
        }
    }
}

// MARK: - 拼帧

/// 透明拼帧的那一个 pass:目标(像素缓冲)上每个像素看自己落在颜色区还是 alpha 区,从中间纹理读对应的那一点,
/// 颜色区写预乘后的 RGB,alpha 区把 A 写进三个通道,其余(隔离带)写黑。几何见 Core `ObsAlphaPacking`。
/// 着色器运行时编(这台机器只有命令行工具,没有离线 `metal` 编译器,同舞台背景),每块 GPU 编一次。
final class ObsStagePacker: @unchecked Sendable {
    private let pipeline: MTLRenderPipelineState

    private init(pipeline: MTLRenderPipelineState) {
        self.pipeline = pipeline
    }

    @MainActor private static var cache: [UInt64: ObsStagePacker] = [:]

    @MainActor
    static func make(device: MTLDevice) -> ObsStagePacker? {
        if let ready = cache[device.registryID] { return ready }
        do {
            let library = try device.makeLibrary(source: source, options: MTLCompileOptions())
            guard let vertex = library.makeFunction(name: "obs_pack_vertex"),
                  let fragment = library.makeFunction(name: "obs_pack_fragment") else { return nil }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = "ObsStage.pack"
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            let made = ObsStagePacker(pipeline: try device.makeRenderPipelineState(descriptor: descriptor))
            cache[device.registryID] = made
            return made
        } catch {
            obsLogger.error("obs pack pipeline failed error=\(String(describing: error), privacy: .public)")
            return nil
        }
    }

    func encode(_ commandBuffer: MTLCommandBuffer, source texture: MTLTexture, target: MTLTexture, packing: ObsAlphaPacking) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "ObsStage.pack"
        encoder.setRenderPipelineState(pipeline)
        let uniforms: [UInt32] = [UInt32(packing.alphaX), UInt32(packing.alphaY), UInt32(packing.width), UInt32(packing.height)]
        uniforms.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct ObsPackVertexOut {
        float4 position [[position]];
    };

    vertex ObsPackVertexOut obs_pack_vertex(uint vid [[vertex_id]]) {
        float2 p = float2(float((vid << 1) & 2u), float(vid & 2u));
        ObsPackVertexOut out;
        out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        return out;
    }

    struct ObsPackUniforms {
        uint2 alphaOrigin;
        uint2 size;
    };

    fragment float4 obs_pack_fragment(ObsPackVertexOut in [[stage_in]],
                                      texture2d<float, access::read> source [[texture(0)]],
                                      constant ObsPackUniforms& u [[buffer(0)]]) {
        uint2 p = uint2(in.position.xy);
        if (p.x < u.size.x && p.y < u.size.y) {
            float4 c = source.read(p);
            return float4(c.rgb, 1.0);
        }
        if (p.x >= u.alphaOrigin.x && p.y >= u.alphaOrigin.y) {
            uint2 q = p - u.alphaOrigin;
            if (q.x < u.size.x && q.y < u.size.y) {
                float a = source.read(q).a;
                return float4(a, a, a, 1.0);
            }
        }
        return float4(0.0, 0.0, 0.0, 1.0);
    }
    """
}
