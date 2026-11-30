import AppKit
import LyrimuseCore
import Metal
import OSLog
import QuartzCore

// 歌词舞台的动态背景(Apple Music 全屏 / 歌词页那种):封面三份慢转、低频扭曲、先叠后大半径模糊、再调色。
// 公开 API(歌词窗口把它垫在最底层,下面这几个保持稳定):
//
//     let backdrop = StageBackdropView(frame: bounds)
//     backdrop.autoresizingMask = [.width, .height]
//     backdrop.setArtwork(cgImage)       // nil = 中性深色渐变;同一张图(或像素一样的图)重设不重来
//     backdrop.isAnimating = isPlaying   // false = 时间冻结、停在最后一帧;换封面 / 换配色的过渡照样播完
//     backdrop.reduceMotion = flag       // true = 不转不扭(过渡照样淡入);初值取系统「减弱动态效果」,之后由嵌入方同步
//     backdrop.colorScheme = .dark       // .dark / .light:亮色压黑少一点(factorForLightMode),切换时过渡
//     backdrop.allowsHDR = false         // 默认关:8 位 sRGB、不进 EDR;开了改浮点 extended sRGB
//     backdrop.parameters = …            // 可选:整套参数(默认 macOS Music 那一套);调参文件里写了的键再盖在上面
//     backdrop.animationTime = 37        // 可选:动画时钟(秒),固定画面做对比截图时用
//     backdrop.pulseMode = .liveAudio    // 可选:随音乐律动(.off / .liveAudio / .synthetic(bpm:strength:)),见下
//     backdrop.snapshot()                // 可选:按当前状态离屏画一帧(窗口截图拿不到 Metal 图层的内容时用)
//
// 不接鼠标(点击照常落到下面、可以拖窗口),不进可访问性树。数学、着色器、GPU 编码都在 Core 的 `StageBackdrop*`
// (参数见 `StageBackdropParameters`,调参文件 `<数据目录>/lyrimuse-stage-backdrop.json`)。
//
// 节奏:背景最多 30fps(`framesPerSecond`),display link 跟着所在屏幕走;不动画、窗口看不见(被挡住 / 最小化 /
// 锁屏 / 几乎整扇被盖住)、减弱动态效果时停表,只在封面、参数、尺寸、配色变了时补画一帧。换屏、缩放、GPU 被拔掉
// 都会重建对应的部分。
//
// 随音乐律动(`pulseMode`,docs/research/lyrics-rewrite/12-backdrop-audio-pulse.md):三份副本整体以视图中心为原点
// 跟着低频脉冲放大(`StageBackdropPulseFollower` → `StageBackdropGeometry.pulse`,乘进模型矩阵,着色器不动)。
// - `.liveAudio`:看得见、在播、没开减弱动态效果时才去 `RealAudioMeter` 登记(跟灵动岛音浪共用一条 tap),每帧取
//   「显示时刻 − 输出延迟 + bassPulseLeadSeconds」之前的结果;
// - `.synthetic`:合成节拍(设置页预览、调试深链),不碰音频;
// - 有脉冲时帧率提到 `bassPulseFramesPerSecond`(60),没有时照旧;暂停、减弱动态效果、看不见、没有新结果时不再进新值,
//   照平滑器的衰减回到 1(停表之前把这段画完),不跳。

private let logger = Logger(subsystem: "io.github.ding113.cantilena", category: "stage-backdrop")

@MainActor
final class StageBackdropView: NSView {
    typealias ColorScheme = StageBackdropColorScheme

    // MARK: - 公开 API

    /// 播放中为 true。false 时转动和扭曲的时钟停住。
    var isAnimating = true {
        didSet { if isAnimating != oldValue { stateChanged() } }
    }

    /// 减弱动态效果:时钟停住,换封面仍是淡入。
    var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        didSet { if reduceMotion != oldValue { stateChanged() } }
    }

    var colorScheme: ColorScheme = .dark {
        didSet { if colorScheme != oldValue { colorSchemeChanged() } }
    }

    /// 允许 HDR(浮点 drawable + EDR)。默认关。
    var allowsHDR = false {
        didSet {
            guard allowsHDR != oldValue, let metalLayer else { return }
            applyPixelFormat(metalLayer)
            requestFrame()
        }
    }

    /// 参数底稿;调参文件里写了的键盖在它上面才是生效的那一套。
    var parameters = StageBackdropParameters.macOS {
        didSet { if parameters != oldValue { recomputeEffectiveParameters() } }
    }

    /// 转动、扭曲用的动画时钟(秒):只在动画时前进,暂停时停在原处、恢复后接着走;换封面不归零(过渡在纹理上做,
    /// 转动相位连续)。调试截图要固定画面时可以直接设,设完补画一帧。
    var animationTime: Double {
        get { clock }
        set {
            clock = newValue
            lastTickTarget = nil
            requestFrame()
        }
    }

    /// 换封面。缩图在后台做;连着换几张时只有最后一张生效。
    func setArtwork(_ image: CGImage?) {
        if let image, let lastImage, image === lastImage { return }
        if image == nil, lastImage == nil, artworkRequests > 0 { return }
        lastImage = image
        artworkRequests += 1
        let ticket = artworkRequests
        guard let image else {
            applyArtwork(nil, ticket: ticket)
            return
        }
        let side = effective.artworkSide
        let box = ImageBox(image: image)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let prepared = StageBackdropArtwork.prepare(box.image, side: side)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.applyArtwork(prepared, ticket: ticket) }
            }
        }
    }

    /// 低频脉冲从哪来。
    enum PulseMode: Equatable {
        /// 不跳。
        case off
        /// 跟播放器此刻放出的声音(`RealAudioMeter`)。
        case liveAudio
        /// 合成节拍(`StageBackdropSyntheticBeat`):设置页预览、调试深链,不碰音频。
        case synthetic(bpm: Double, strength: Double)

        var debugName: String {
            switch self {
            case .off: return "off"
            case .liveAudio: return "live-audio"
            case let .synthetic(bpm, strength): return "synthetic bpm=\(bpm) strength=\(strength)"
            }
        }
    }

    /// 嵌入方给的来源(歌词窗口:开关开着时 `.liveAudio`;设置页预览:`.synthetic`)。
    var pulseMode: PulseMode = .off {
        didSet { if pulseMode != oldValue { pulseModeChanged() } }
    }

    /// 调试深链 `debug/backdrop-pulse` 盖在 `pulseMode` 上面的来源;nil = 照 `pulseMode`。
    var pulseOverride: PulseMode? {
        didSet { if pulseOverride != oldValue { pulseModeChanged() } }
    }

    /// 按当前状态(同一时刻、同一张封面、同一个过渡进度、同一个脉冲)离屏画一帧;管线还没好时 nil。
    func snapshot() -> CGImage? {
        guard let scene, bounds.width >= 1, bounds.height >= 1 else { return nil }
        let now = CACurrentMediaTime()
        // 窗口压在墙纸后面时不走表,脉冲只在这里推到此刻(连着截几张就是一拍里的不同时刻)。
        updatePulse(at: now)
        do {
            return try StageBackdropSnapshot.render(scene: scene, viewSize: bounds.size, backingScale: backingScale,
                                                    time: animationTime, now: now, schemeMix: schemeRamp.value(at: now),
                                                    pulseScale: pulseScale, pulseLevel: pulseLevel).cgImage()
        } catch {
            logger.error("stage-backdrop: snapshot failed error=\(String(describing: error), privacy: .public)")
            return nil
        }
    }

    // MARK: - 状态

    private var scene: StageBackdropScene?
    /// 正在编哪块 GPU 的管线(registryID)。
    private var loadingDeviceID: UInt64?
    /// 生效的参数:`parameters` 加调参文件的覆盖,夹过范围。
    private var effective = StageBackdropParameters.macOS
    private var overrides: StageBackdropOverrides?
    private let tuningRead = SingleFlightBackgroundRead<StageBackdropOverrides?>()
    private var tuningTimer: Timer?
    private var clock: Double = 0
    /// 上一次推进动画时钟时那一帧的目标时刻;停表后清掉,恢复时第一帧不补跳。
    private var lastTickTarget: CFTimeInterval?
    private var lastRendered: CFTimeInterval?
    nonisolated(unsafe) private var link: CADisplayLink?
    nonisolated(unsafe) private var deviceObserver: NSObjectProtocol?
    private var occlusionObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var coverageMonitor: WindowCoverageMonitor?
    private var windowVisible = false
    private var coveredByOthers = false
    private var lastImage: CGImage?
    private var artworkRequests = 0
    /// 最近一次生效的封面(nil = 中性渐变)。管线重建时照它直接摆上。
    private var currentArtwork: StageBackdropArtwork?
    private var schemeRamp = StageBackdropRamp(value: StageBackdropColorScheme.dark.mixValue)
    private var renderScheduled = false
    private var hasPresentedFrame = false
    /// 上屏了多少帧(调试状态、selftest 之外的真机核对用)。
    private(set) var presentedFrames = 0
    /// 低频脉冲:平滑器、合成节拍、这一帧的缩放和脉冲值、有没有在 `RealAudioMeter` 登记、display link 此刻按几帧走。
    private var pulseFollower = StageBackdropPulseFollower(parameters: .macOS)
    private var syntheticBeat: StageBackdropSyntheticBeat?
    private(set) var pulseScale = 1.0
    private var pulseLevel = 0.0
    private var pulseLookup: Double?
    private var pulseRegistered = false
    private var linkFramesPerSecond: Double = 0

    private var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }
    private var backingScale: Double { Double(window?.backingScaleFactor ?? layer?.contentsScale ?? 2) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        recomputeEffectiveParameters()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        link?.invalidate()
        if let deviceObserver { MTLRemoveDeviceObserver(deviceObserver) }
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.isOpaque = true
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 3
        layer.needsDisplayOnBoundsChange = false
        layer.backgroundColor = CGColor(srgbRed: 0.16, green: 0.16, blue: 0.18, alpha: 1)
        applyPixelFormat(layer)
        return layer
    }

    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    private func applyPixelFormat(_ layer: CAMetalLayer) {
        if allowsHDR {
            layer.pixelFormat = .rgba16Float
            layer.colorspace = CGColorSpace(name: CGColorSpace.extendedSRGB)
            layer.wantsExtendedDynamicRangeContent = true
        } else {
            layer.pixelFormat = .bgra8Unorm
            layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            layer.wantsExtendedDynamicRangeContent = false
        }
    }

    // MARK: - 窗口、尺寸、屏幕

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopObservingWindow()
        if window != nil {
            observeWindow()
            startTuningPoll()
            updateDrawableSize()
            ensurePipelines()
            stateChanged()
        } else {
            tuningTimer?.invalidate()
            tuningTimer = nil
            link?.invalidate()
            link = nil
            lastTickTarget = nil
            updatePulseDemand()
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        guard changed else { return }
        updateDrawableSize()
        // 拖着缩放时当场画、跟窗口同一个事务上屏(presentsWithTransaction),不留一帧拉伸的旧图。
        if inLiveResize, scene != nil, canAnimate { render(at: CACurrentMediaTime()) } else { requestFrame() }
    }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        metalLayer?.presentsWithTransaction = true
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        metalLayer?.presentsWithTransaction = false
        requestFrame()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
        ensurePipelines()
        requestFrame()
    }

    override func viewDidHide() {
        super.viewDidHide()
        stateChanged()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        stateChanged()
    }

    private func updateDrawableSize() {
        guard let metalLayer else { return }
        let scale = CGFloat(backingScale)
        if metalLayer.contentsScale != scale { metalLayer.contentsScale = scale }
        guard bounds.width >= 1, bounds.height >= 1 else { return }
        let layout = StageBackdropLayout.make(viewSize: bounds.size, backingScale: backingScale, parameters: effective)
        let size = CGSize(width: layout.drawableWidth, height: layout.drawableHeight)
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
    }

    private func observeWindow() {
        guard let window else { return }
        // 按当下的遮挡状态起步:上屏之前它也不含 .visible,这时先不走表(第一帧照画,见 `requestFrame`),上屏后系统补一次
        // 遮挡变化通知,覆盖检测每次重算也会回调,都会按当下重读。别先按看得见算:窗口一直被挡着(在别的桌面、
        // 全屏 App 后面)时不会再有变化通知,表就一直空转下去。
        windowVisible = WindowSurfaceState.occlusionVisible(window)
        coveredByOthers = false
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshVisibility() }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeScreenNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateDrawableSize()
                self?.ensurePipelines()
                self?.requestFrame()
            }
        }
        coverageMonitor = WindowCoverageMonitor(window: window) { [weak self] covered in
            self?.refreshVisibility(coveredByOthers: covered)
        }
    }

    private func stopObservingWindow() {
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        occlusionObserver = nil
        screenObserver = nil
        coverageMonitor?.stop()
        coverageMonitor = nil
    }

    /// 每次都按当下重读(遮挡变化通知、覆盖检测的回调都走这里);看不看得见真的变了才动表,露出来时补一帧。
    /// 覆盖检测每 2 秒回调一次,别每次都 `stateChanged`:停着表时那样会每 2 秒白画一帧。
    private func refreshVisibility(coveredByOthers covered: Bool? = nil) {
        let before = canAnimate
        if let covered { coveredByOthers = covered }
        windowVisible = window.map(WindowSurfaceState.occlusionVisible) ?? false
        if canAnimate != before { stateChanged() }
    }

    /// 看得见:在窗口里、窗口露着、没被几乎整扇盖住、自己没藏起来、有尺寸。
    private var canAnimate: Bool {
        window != nil && windowVisible && !coveredByOthers && !isHiddenOrHasHiddenAncestor
            && bounds.width >= 1 && bounds.height >= 1
    }

    // MARK: - 管线

    private func ensurePipelines() {
        guard window != nil else { return }
        guard let device = metalLayer?.preferredDevice ?? MTLCreateSystemDefaultDevice() else {
            logger.error("stage-backdrop: no Metal device")
            return
        }
        let id = device.registryID
        if scene?.encoder.device.registryID == id || loadingDeviceID == id { return }
        loadingDeviceID = id
        StageBackdropEncoder.load(device: device) { [weak self] result in
            MainActor.assumeIsolated { self?.pipelinesLoaded(result, deviceID: id) }
        }
    }

    private func pipelinesLoaded(_ result: Result<StageBackdropEncoder, Error>, deviceID: UInt64) {
        guard loadingDeviceID == deviceID else { return }
        loadingDeviceID = nil
        guard case .success(let encoder) = result else { return }
        do {
            let scene = try StageBackdropScene(encoder: encoder, parameters: effective)
            scene.setArtwork(currentArtwork, at: CACurrentMediaTime(), animated: false)
            self.scene = scene
            hasPresentedFrame = false
            metalLayer?.device = encoder.device
            observeRemoval(of: encoder.device)
            stateChanged()
        } catch {
            logger.error("stage-backdrop: scene setup failed error=\(String(describing: error), privacy: .public)")
        }
    }

    private func observeRemoval(of device: MTLDevice) {
        if let deviceObserver { MTLRemoveDeviceObserver(deviceObserver) }
        let id = device.registryID
        let (_, observer) = MTLCopyAllDevicesWithObserver { [weak self] changed, name in
            guard changed.registryID == id, name == .wasRemoved || name == .removalRequested else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.deviceLost(id) }
            }
        }
        deviceObserver = observer
    }

    /// GPU 被拔掉(外接显卡)或命令缓冲报设备没了:丢掉这块 GPU 上的一切,换一块重建,封面照最近那张直接摆上。
    private func deviceLost(_ id: UInt64) {
        guard let scene, scene.encoder.device.registryID == id else { return }
        logger.notice("stage-backdrop: device removed, rebuilding device=\(scene.encoder.device.name, privacy: .public)")
        StageBackdropEncoder.forget(device: scene.encoder.device)
        self.scene = nil
        hasPresentedFrame = false
        if let deviceObserver { MTLRemoveDeviceObserver(deviceObserver) }
        deviceObserver = nil
        ensurePipelines()
    }

    // MARK: - 参数与调参文件

    private func startTuningPoll() {
        guard tuningTimer == nil else { return }
        pollTuning()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollTuning() }
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        tuningTimer = timer
    }

    private func pollTuning() {
        tuningRead.start(read: { StageBackdropTuning.file.read() }, apply: { [weak self] overrides in
            self?.applyOverrides(overrides)
        })
    }

    private func applyOverrides(_ next: StageBackdropOverrides?) {
        guard next != overrides else { return }
        overrides = next
        if let next, !next.unknownKeys.isEmpty {
            logger.notice("stage-backdrop: tuning file has unknown keys keys=\(next.unknownKeys.joined(separator: ","), privacy: .public)")
        }
        recomputeEffectiveParameters()
    }

    private func recomputeEffectiveParameters() {
        var next = parameters.sanitized()
        if let overrides {
            if let applied = overrides.applied(to: next) {
                next = applied
            } else {
                logger.error("stage-backdrop: tuning file ignored reason=type-mismatch")
            }
        }
        guard next != effective else { return }
        if next.bassPulseReleaseSeconds != effective.bassPulseReleaseSeconds
            || next.bassPulseAttackSeconds != effective.bassPulseAttackSeconds {
            pulseFollower = StageBackdropPulseFollower(parameters: next)
        }
        effective = next
        scene?.parameters = next
        updateDrawableSize()
        retuneLink()
        stateChanged()
    }

    // MARK: - 封面与配色

    private func applyArtwork(_ artwork: StageBackdropArtwork?, ticket: Int) {
        guard ticket == artworkRequests else { return }
        currentArtwork = artwork
        guard let scene else { return }
        if scene.setArtwork(artwork, at: CACurrentMediaTime(), animated: hasPresentedFrame && canAnimate) {
            stateChanged()
        }
    }

    private func colorSchemeChanged() {
        schemeRamp.retarget(colorScheme.mixValue, at: CACurrentMediaTime(), duration: effective.colorSchemeTransitionDuration,
                            animated: hasPresentedFrame && canAnimate)
        stateChanged()
    }

    // MARK: - 逐帧

    /// 要不要连续出帧:看得见,并且在动画、在换封面、在换配色,或者脉冲还没落稳(暂停后把回落画完)。
    private var needsContinuousFrames: Bool {
        guard let scene, canAnimate else { return false }
        return (isAnimating && !reduceMotion) || scene.isTransitioning || schemeRamp.isRunning(at: CACurrentMediaTime())
            || !pulseSettled
    }

    private func stateChanged() {
        updatePulseDemand()
        updateLink()
        requestFrame()
    }

    // MARK: - 低频脉冲

    private var effectivePulseMode: PulseMode { pulseOverride ?? pulseMode }

    /// 这一刻该不该让脉冲进来:在播、没开减弱动态效果、背景没藏起来(动态背景开着);读真实音频时还要窗口看得见
    /// (调试深链 `debug/backdrop-pulse?live=1` 例外:窗口压在墙纸后面也读,被动观察用)。关着时平滑器只衰减。
    private var pulseGateOpen: Bool {
        guard effective.bassPulseScale > 0, isAnimating, !reduceMotion, window != nil, !isHiddenOrHasHiddenAncestor else { return false }
        switch effectivePulseMode {
        case .off: return false
        case .liveAudio: return canAnimate || pulseOverride == .liveAudio
        case .synthetic: return true
        }
    }

    private var pulseSettled: Bool {
        pulseFollower.isSettled(intensity: effective.bassPulseIntensity, strength: effective.bassPulseScale)
    }

    /// 有脉冲(还没落稳,或开着、最近一秒里有声)时按 `bassPulseFramesPerSecond` 出帧,否则照旧 `framesPerSecond`。
    private var currentFramesPerSecond: Double {
        let pulsing = !pulseSettled || (pulseGateOpen && pulseFollower.hasRecentInput(at: pulseLookup ?? -.infinity))
        return pulsing ? max(effective.framesPerSecond, effective.bassPulseFramesPerSecond) : effective.framesPerSecond
    }

    /// 真实音频:只在看得见、在播、动态背景开着、没开减弱动态效果时向 `RealAudioMeter` 要(跟灵动岛音浪共用一条 tap)。
    private func updatePulseDemand() {
        let wants = effectivePulseMode == .liveAudio && pulseGateOpen
        guard wants != pulseRegistered else { return }
        pulseRegistered = wants
        RealAudioMeter.shared.setPulseListening(self, wants)
    }

    private func pulseModeChanged() {
        if case let .synthetic(bpm, strength) = effectivePulseMode {
            let beat = StageBackdropSyntheticBeat(bpm: bpm, strength: strength, origin: CACurrentMediaTime())
            if syntheticBeat?.bpm != beat.bpm || syntheticBeat?.strength != beat.strength { syntheticBeat = beat }
        } else {
            syntheticBeat = nil
        }
        // 换来源时两边的时间基准不同(真实音频按采样时刻、合成节拍按显示时刻);落稳了就从头来,没落稳就让它接着落。
        if pulseSettled { pulseFollower = StageBackdropPulseFollower(parameters: effective) }
        stateChanged()
    }

    /// 推一步:按当前来源取 (上次读到的, 这一刻] 的结果交给平滑器,算出这一帧的缩放。真实音频的「这一刻」=
    /// 显示时刻 − 输出延迟 + 提前量(结果还没到时取最新的,晚到的下一帧补进来)。
    private func updatePulse(at displayTime: CFTimeInterval) {
        var lookup = displayTime
        var entries: [BassPulseTimeline.Entry] = []
        switch effectivePulseMode {
        case .off:
            break
        case .liveAudio:
            let meter = RealAudioMeter.shared
            lookup = displayTime - meter.pulseOutputLatency + effective.bassPulseLeadSeconds
            entries = meter.pulseTimeline.entries(after: pulseFollower.cursor, through: lookup)
        case .synthetic:
            entries = syntheticBeat?.entries(after: pulseFollower.cursor, through: lookup) ?? []
        }
        pulseFollower.advance(to: lookup, entries: entries, gate: pulseGateOpen)
        pulseLookup = lookup
        pulseLevel = pulseFollower.value
        pulseScale = pulseFollower.scale(intensity: effective.bassPulseIntensity, strength: effective.bassPulseScale)
    }

    /// `debug/state` 里背景的脉冲那一段。读真实音频时另附最近 4 秒的概况(只有从响应里数出来的数:几个脉冲、间隔中位数、
    /// 折合的拍速、响应的均值和最大值),被动观察「脉冲跟不跟拍子」用;不含任何采样。
    var pulseDebugState: [String: Any] {
        let meter = RealAudioMeter.shared
        let latest = effectivePulseMode == .liveAudio ? meter.pulseTimeline.latest : nil
        var recent: [String: Any] = [:]
        if let latest {
            let window = meter.pulseTimeline.entries(after: latest.time - 4, through: latest.time)
            var peaks: [Double] = []
            var armed = true
            for entry in window {
                if armed, entry.response >= 0.5 {
                    peaks.append(entry.time)
                    armed = false
                } else if !armed, entry.response < 0.25 {
                    armed = true
                }
            }
            let intervals = zip(peaks.dropFirst(), peaks).map { $0 - $1 }.sorted()
            let median = intervals.isEmpty ? nil : intervals[intervals.count / 2]
            let responses = window.map(\.response)
            recent = ["entries": window.count, "peaks": peaks.count,
                      "medianIntervalMs": median.map { Int(($0 * 1000).rounded()) } ?? NSNull(),
                      "bpm": median.map { (60 / $0 * 10).rounded() / 10 } ?? NSNull(),
                      "mean": responses.isEmpty ? 0 : (responses.reduce(0, +) / Double(responses.count) * 1000).rounded() / 1000,
                      "max": ((responses.max() ?? 0) * 1000).rounded() / 1000]
        }
        return [
            "mode": effectivePulseMode.debugName, "setting": pulseMode.debugName, "override": pulseOverride?.debugName ?? NSNull(),
            "gate": pulseGateOpen, "readingAudio": pulseRegistered, "audioLive": meter.isLive,
            "scale": (pulseScale * 10000).rounded() / 10000, "value": (pulseLevel * 10000).rounded() / 10000,
            "settled": pulseSettled, "framesPerSecond": currentFramesPerSecond,
            "latencyMs": Int((meter.pulseOutputLatency * 1000).rounded()), "leadMs": Int((effective.bassPulseLeadSeconds * 1000).rounded()),
            "lastResponse": latest.map { ($0.response * 1000).rounded() / 1000 } ?? NSNull(),
            "lastResponseAgeMs": latest.map { Int(((CACurrentMediaTime() - $0.time) * 1000).rounded()) } ?? NSNull(),
            "presentedFrames": presentedFrames, "recent": recent,
        ]
    }

    private func updateLink() {
        guard needsContinuousFrames else {
            link?.isPaused = true
            lastTickTarget = nil
            return
        }
        if link == nil {
            let made = displayLink(target: StageBackdropLinkProxy(owner: self), selector: #selector(StageBackdropLinkProxy.tick(_:)))
            made.add(to: .main, forMode: .common)
            link = made
            retuneLink()
        }
        if link?.isPaused == true {
            lastTickTarget = nil
            link?.isPaused = false
        }
    }

    private func retuneLink() {
        let rate = currentFramesPerSecond
        linkFramesPerSecond = rate
        let fps = Float(rate)
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: min(8, fps), maximum: fps, preferred: fps)
    }

    fileprivate func tick(_ link: CADisplayLink) {
        guard needsContinuousFrames else {
            updateLink()
            return
        }
        let target = link.targetTimestamp
        if let last = lastRendered,
           !FrameCadence.isDue(sinceLast: target - last, minimumInterval: 1 / currentFramesPerSecond) { return }
        if isAnimating, !reduceMotion, let previous = lastTickTarget {
            // 主线程卡住、睡眠回来:一步最多走 0.25 秒,不一下转过去一大截。
            clock += min(max(0, target - previous), 0.25)
        }
        lastTickTarget = target
        render(at: target)
        if currentFramesPerSecond != linkFramesPerSecond { retuneLink() }
        updateLink()
    }

    /// 停着表时补画一帧(同一个 run loop 回合里的多次请求合成一次)。
    private func requestFrame() {
        guard !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.renderScheduled = false
                guard self.scene != nil, self.window != nil else { return }
                if let link = self.link, !link.isPaused { return }
                // 看不见时不画(露出来时 `refreshVisibility` 会再要一帧);第一帧不等遮挡状态,上屏就有东西。
                guard self.canAnimate || !self.hasPresentedFrame else { return }
                self.render(at: CACurrentMediaTime())
            }
        }
    }

    private func render(at now: CFTimeInterval) {
        guard let scene, let metalLayer, window != nil, bounds.width >= 1, bounds.height >= 1 else { return }
        updateDrawableSize()
        guard let drawable = metalLayer.nextDrawable(),
              let commandBuffer = scene.encoder.commandQueue.makeCommandBuffer() else { return }
        commandBuffer.label = "StageBackdrop.frame"
        updatePulse(at: now)
        do {
            try scene.encodeFrame(commandBuffer, target: drawable.texture, viewSize: bounds.size, backingScale: backingScale,
                                  time: animationTime, now: now, schemeMix: schemeRamp.value(at: now),
                                  pulseScale: pulseScale, pulseLevel: pulseLevel)
        } catch {
            logger.error("stage-backdrop: encode failed error=\(String(describing: error), privacy: .public)")
            return
        }
        let id = scene.encoder.device.registryID
        commandBuffer.addCompletedHandler { [weak self] buffer in
            guard buffer.status == .error, let error = buffer.error else { return }
            let removed = (error as? MTLCommandBufferError)?.code == .deviceRemoved
            let text = String(describing: error)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    logger.error("stage-backdrop: command buffer failed error=\(text, privacy: .public)")
                    if removed { self?.deviceLost(id) }
                }
            }
        }
        if metalLayer.presentsWithTransaction {
            commandBuffer.commit()
            commandBuffer.waitUntilScheduled()
            drawable.present()
        } else {
            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
        lastRendered = now
        hasPresentedFrame = true
        presentedFrames += 1
    }
}

/// display link 强引用它的 target,中间隔一层弱引用,视图才能正常释放。
private final class StageBackdropLinkProxy: NSObject {
    weak var owner: StageBackdropView?

    init(owner: StageBackdropView) {
        self.owner = owner
    }

    @objc func tick(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            guard let owner else {
                link.invalidate()
                return
            }
            owner.tick(link)
        }
    }
}

/// CGImage 交给后台缩图:只读,不并发改。
private struct ImageBox: @unchecked Sendable {
    let image: CGImage
}
