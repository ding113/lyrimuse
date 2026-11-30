import AppKit
import LyrimuseCore
import QuartzCore

/// 歌词舞台的宿主视图:承载场景的图层(layer-hosting),用 `NSView.displayLink(target:selector:)`(macOS 14)每帧
/// 取一次播放位置、走一步时钟,把 (歌曲时间, dt) 交给场景求值。
///
/// 播放中每帧都画,不停帧;停着并且场景停稳(弹簧、过渡都走完)时把显示链接降到 10fps,只用来发现「又开始放了」、
/// 位置变了这类变化。
@MainActor
final class StageHostView: NSView {
    enum Kind {
        /// notch:灵动岛那一行(`StageNotchScene`);灵动岛展开后的多行歌词用 window。
        case window, overlay, notch
    }

    let kind: Kind
    let listScene: StageListScene?
    let overlayScene: StageOverlayScene?
    let notchScene: StageNotchScene?
    var source: StageSource? {
        didSet {
            documentVersion = -1
            artworkVersion = -1
            clock.invalidate()
            wake()
        }
    }
    /// 每帧画完叫一次(悬浮窗跟着内容改面板高度、窗口同步背景的动画开关)。
    var onFrame: ((StageSourceSample) -> Void)?
    /// 封面换了(窗口交给背景)。
    var onArtwork: ((CGImage?) -> Void)?
    /// 窗口:点了一句(没拖动)。参数是文档里的行号。
    var onLineClick: ((Int) -> Void)?
    /// 窗口:歌词栏让到哪一段(按视口尺寸算;nil = 整窗)。左栏「播放器」出来时由窗口给(`LyricsWindowPlayerLayout`)。
    var columnRegionProvider: ((CGSize) -> StageColumnRegion?)?
    /// 窗口:按下的那一下(还没判是点还是拖)、拖窗开始没有。
    private var pressEvent: NSEvent?
    private var pressDragged = false
    private var hoverArea: NSTrackingArea?
    private(set) var clock = StageClock()
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var documentVersion = -1
    private var artworkVersion = -1
    private var idle = false
    private(set) var lastSample = StageSourceSample(timeMs: 0, rate: 1, playing: false)
    private(set) var framesDrawn = 0
    /// 上一次交给时钟的音频对齐会话修正(毫秒),只在它变了时再交。
    private var appliedAudioCorrectionMs: Double = 0

    init(kind: Kind, params: StageSurfaceParameters) {
        self.kind = kind
        switch kind {
        case .window:
            listScene = StageListScene(params: params)
            overlayScene = nil
            notchScene = nil
        case .overlay:
            listScene = nil
            overlayScene = StageOverlayScene(params: params)
            notchScene = nil
        case .notch:
            listScene = nil
            overlayScene = nil
            notchScene = StageNotchScene(params: params)
        }
        clock = StageClock(parameters: params.clock)
        super.init(frame: .zero)
        let host = CALayer()
        host.actions = ["sublayers": NSNull(), "bounds": NSNull(), "position": NSNull()]
        host.isGeometryFlipped = false
        layer = host
        wantsLayer = true
        if let listScene { host.addSublayer(listScene.root) }
        if let overlayScene { host.addSublayer(overlayScene.root) }
        if let notchScene { host.addSublayer(notchScene.root) }
        listScene?.needsDisplay = { [weak self] in self?.wake() }
        overlayScene?.needsDisplay = { [weak self] in self?.wake() }
        notchScene?.needsDisplay = { [weak self] in self?.wake() }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        listScene?.reduceMotion = reduce
        overlayScene?.reduceMotion = reduce
        notchScene?.reduceMotion = reduce
        if kind == .window {
            // 读屏:整块是一张「歌词」列表,每一行一个元素(见下面「读屏」)。
            setAccessibilityElement(true)
            setAccessibilityRole(.list)
            setAccessibilityLabel(L10n.t("歌词"))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // 不翻转视图:宿主图层保持 y 向上,场景根图层自己 geometryFlipped(两层都翻会互相抵消,字倒过来)。
    override var acceptsFirstResponder: Bool { kind == .window }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// 窗口自己判点还是拖(点一句跳过去,拖着挪窗口,见下面的 mouseDown / mouseDragged);悬浮窗照旧交给系统。
    override var mouseDownCanMoveWindow: Bool { kind != .window }

    func setParameters(_ p: StageSurfaceParameters) {
        clock.parameters = p.clock
        listScene?.setParameters(p)
        overlayScene?.setParameters(p)
        notchScene?.setParameters(p)
        wake()
    }

    // MARK: - 外部修正(实时音频对齐)

    /// 给实时音频对齐组件的接口:整首歌词早了 / 晚了多少(`offsetMs` 加到歌词时钟上,早了传负数),按置信度渐进生效,
    /// 不会跳。
    func applyExternalCorrection(offsetMs: Double, confidence: Double) {
        clock.applyExternalCorrection(offsetMs: offsetMs, confidence: confidence)
        wake()
    }

    /// 当前生效的外部修正(毫秒),调试用。
    var currentCorrectionMs: Double { clock.currentCorrectionMs }

    // MARK: - 显示链接

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        lastTimestamp = nil
        guard window != nil else { return }
        let l = displayLink(target: self, selector: #selector(step(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
        l.isPaused = isSuspended
        l.add(to: .main, forMode: .common)
        link = l
        idle = false
        updateViewport()
    }

    /// 停表:显示链接整个暂停,画面停在最后一帧(淡出途中停住的那一份照样是对的);放开时从下一帧接着走。灵动岛用:藏着的
    /// 那一块、窗口看不见、停着且场景停稳了一会儿(见 `NotchStageNSView`)。别的表面不用。
    var isSuspended = false {
        didSet {
            guard isSuspended != oldValue else { return }
            link?.isPaused = isSuspended
            if !isSuspended {
                lastTimestamp = nil
                wake()
            }
        }
    }

    /// 停着、场景停稳(显示链接已经降到 10fps)。
    var isIdle: Bool { idle }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateViewport()
    }

    override func layout() {
        super.layout()
        updateViewport()
    }

    private func updateViewport(animated: Bool = true) {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        if let listScene {
            let region = columnRegionProvider.flatMap { $0(bounds.size) }
            listScene.setViewport(bounds.size, scale: scale, region: region, animated: animated && window != nil)
        }
        overlayScene?.setViewport(bounds.size, scale: scale)
        notchScene?.setViewport(bounds.size, scale: scale)
        wake()
    }

    /// 歌词栏的范围可能变了(左栏开关、播放器能不能调音量):按此刻的视口重算一次。左栏出现 / 收起时歌词滑过去(见
    /// `StageListScene.beginRegionTransition`)。
    func refreshColumnRegion(animated: Bool = true) {
        updateViewport(animated: animated)
    }

    /// 有变化:恢复满帧率。
    func wake() {
        guard idle, let link else { return }
        idle = false
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        let dtMs = lastTimestamp.map { (now - $0) * 1000 } ?? 16
        lastTimestamp = now
        renderFrame(now: now, dtMs: dtMs)
    }

    /// 走一帧。显示链接每帧叫;离屏截图也可以直接叫。
    func renderFrame(now: CFTimeInterval, dtMs: Double) {
        guard let source else { return }
        var documentChanged = false
        if source.documentVersion != documentVersion {
            documentVersion = source.documentVersion
            listScene?.setDocument(source.document)
            overlayScene?.setDocument(source.document)
            notchScene?.setDocument(source.document)
            clock.invalidate()
            clock.resetExternalCorrection(immediately: true)
            documentChanged = true
        }
        if source.artworkVersion != artworkVersion {
            artworkVersion = source.artworkVersion
            onArtwork?(source.artwork)
        }
        let sample = source.sample(now: now)
        lastSample = sample
        // 实时音频对齐的会话修正:变了就交给时钟渐进靠过去;换了文档(这一帧本来就硬跳)时直接就位。
        if documentChanged || sample.audioCorrectionMs != appliedAudioCorrectionMs {
            if documentChanged {
                clock.snapExternalCorrection(offsetMs: sample.audioCorrectionMs)
            } else {
                clock.applyExternalCorrection(offsetMs: sample.audioCorrectionMs, confidence: 1)
            }
            appliedAudioCorrectionMs = sample.audioCorrectionMs
        }
        let tick = clock.advance(sampleMs: sample.timeMs, rate: sample.rate, playing: sample.playing, dtMs: dtMs)
        listScene?.update(timeMs: tick.timeMs, dtMs: tick.dtMs, jumped: tick.jumped, now: now)
        overlayScene?.update(timeMs: tick.timeMs, dtMs: tick.dtMs, jumped: tick.jumped, now: now)
        notchScene?.update(timeMs: tick.timeMs, dtMs: tick.dtMs, jumped: tick.jumped, now: now)
        if listScene != nil { noteAccessibilityChanges(documentChanged: documentChanged) }
        framesDrawn += 1
        onFrame?(sample)
        let settled = listScene?.isSettled(now: now) ?? overlayScene?.isSettled(now: now) ?? notchScene?.isSettled(now: now) ?? true
        let shouldIdle = !sample.playing && settled && clock.currentCorrectionMs == clock.correctionTargetMs
        if shouldIdle != idle, let link {
            idle = shouldIdle
            link.preferredFrameRateRange = shouldIdle
                ? CAFrameRateRange(minimum: 8, maximum: 15, preferred: 10)
                : CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
        }
    }

    // MARK: - 窗口:悬停、点一句、拖窗

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard kind == .window else { return }
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    /// 视图坐标(y 向上)→ 场景坐标(y 向下)。
    private func scenePoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: bounds.height - p.y)
    }

    override func mouseMoved(with event: NSEvent) {
        guard let listScene else { return super.mouseMoved(with: event) }
        listScene.setHover(scenePoint(event))
        wake()
    }

    override func mouseEntered(with event: NSEvent) {
        guard let listScene else { return super.mouseEntered(with: event) }
        listScene.setHover(scenePoint(event))
        wake()
    }

    override func mouseExited(with event: NSEvent) {
        guard let listScene else { return super.mouseExited(with: event) }
        listScene.setHover(nil)
        wake()
    }

    override func mouseDown(with event: NSEvent) {
        guard kind == .window else { return super.mouseDown(with: event) }
        pressEvent = event
        pressDragged = false
        // 按下的那一行缩一点(AM `touchDownTransform`),松手、拖走时弹回。
        listScene?.setPressed(scenePoint(event))
        wake()
    }

    /// 按下后挪过 3pt 就当拖窗:交给系统按按下那一下挪窗口(它自己跟到松手)。
    override func mouseDragged(with event: NSEvent) {
        guard kind == .window, let press = pressEvent else { return super.mouseDragged(with: event) }
        guard !pressDragged else { return }
        let dx = event.locationInWindow.x - press.locationInWindow.x
        let dy = event.locationInWindow.y - press.locationInWindow.y
        guard dx * dx + dy * dy > 9 else { return }
        pressDragged = true
        pressEvent = nil
        listScene?.setPressed(nil)
        window?.performDrag(with: press)
    }

    override func mouseUp(with event: NSEvent) {
        guard kind == .window else { return super.mouseUp(with: event) }
        defer {
            pressEvent = nil
            pressDragged = false
            listScene?.setPressed(nil)
            wake()
        }
        guard pressEvent != nil, !pressDragged, let listScene, let index = listScene.lineIndex(at: scenePoint(event)) else {
            return
        }
        tapLine(index)
    }

    /// 点了一句(鼠标点、读屏按下):交给窗口跳转(`onLineClick`);舞台当场落到那一句行首,之后
    /// `lineTapProgressFreezeDuration` 内不采纳播放器给的时间(AM 日志「less than 1 second since last tap, ignoring」),
    /// 手动滚动的那一段作废、滚回去。播放器不让跳时不冻结,照常跟播放器;调试数据源直接跳。
    func tapLine(_ index: Int) {
        if let listScene, listScene.document.timing != .none, listScene.document.lines.indices.contains(index) {
            let beginMs = Double(listScene.document.lines[index].beginMs)
            var seeks = false
            if let file = source as? StageFileSource {
                file.seek(toMs: beginMs)
                seeks = true
            } else if source is StageLiveSource {
                seeks = PlaybackCoordinator.shared.acceptsSeek
            }
            if seeks {
                clock.tap(toMs: beginMs)
                listScene.noteLineTap()
                wake()
            }
        }
        onLineClick?(index)
    }

    // MARK: - 手动滚动

    override func scrollWheel(with event: NSEvent) {
        guard let listScene else { return super.scrollWheel(with: event) }
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
        listScene.scroll(by: dy, now: CACurrentMediaTime())
        wake()
    }

    // MARK: - 读屏(窗口)

    /// 每一行一个读屏元素(AM `SyncedLyricsLineAccessibilityElement`,README §6.2):读原文,屏上画着读音、译文时接着读;
    /// 正在唱的行标成选中(列表的 `accessibilitySelectedChildren`),读屏开着时换行发一次「选中的子项变了」;按一下跳到
    /// 那一句(整页没有时间轴,不能按)。元素按行复用(读屏焦点不丢),框每次被问时按此刻的位置现算(行一直在滚)。
    private var lineElements: [StageLineAccessibilityElement] = []
    private var lineElementsVersion = -1
    private var announcedActiveLines: [Int] = []

    override func accessibilityChildren() -> [Any]? {
        guard kind == .window, let listScene else { return super.accessibilityChildren() }
        let lines = listScene.accessibilityLines()
        if lineElementsVersion != documentVersion || lineElements.count != lines.count {
            lineElementsVersion = documentVersion
            lineElements = lines.map { _ in
                let e = StageLineAccessibilityElement()
                e.setAccessibilityParent(self)
                e.setAccessibilityRole(.staticText)
                e.frameProvider = { [weak self] i in self?.accessibilityScreenFrame(line: i) }
                return e
            }
        }
        for (e, line) in zip(lineElements, lines) {
            e.index = line.index
            e.setAccessibilityIndex(line.index)
            e.setAccessibilityLabel(line.secondary.map { line.text + "\n" + $0 } ?? line.text)
            e.setAccessibilitySelected(line.current)
            if line.pressable {
                e.press = { [weak self] i in self?.tapLine(i) }
            } else {
                e.press = nil
            }
        }
        return lineElements
    }

    override func accessibilitySelectedChildren() -> [Any]? {
        guard kind == .window else { return super.accessibilitySelectedChildren() }
        return lineElements.filter { $0.isAccessibilitySelected() }
    }

    /// 第 `line` 行此刻的屏幕框(场景 y 向下 → 视图 y 向上 → 屏幕);不在窗口里给 nil。
    private func accessibilityScreenFrame(line: Int) -> NSRect? {
        guard let listScene, let window, let r = listScene.accessibilityFrame(line: line) else { return nil }
        let inView = NSRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
        return window.convertToScreen(convert(inView, to: nil))
    }

    /// 每帧画完:正在唱的行变了、换了文档时告诉读屏。平时只比一下数组;读屏开着、而且它问过这些行时才发通知。
    private func noteAccessibilityChanges(documentChanged: Bool) {
        guard let listScene else { return }
        let active = listScene.activeLines
        guard documentChanged || active != announcedActiveLines else { return }
        announcedActiveLines = active
        guard !lineElements.isEmpty, NSWorkspace.shared.isVoiceOverEnabled else { return }
        if documentChanged || lineElementsVersion != documentVersion {
            // 换了歌:行全换了,让读屏重新取一遍。
            NSAccessibility.post(element: self, notification: .layoutChanged)
            return
        }
        for e in lineElements { e.setAccessibilitySelected(active.contains(e.index)) }
        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
    }

    var debugState: [String: Any] {
        var out: [String: Any] = [
            "timeMs": Int(lastSample.timeMs), "playing": lastSample.playing, "frames": framesDrawn, "idle": idle,
            "correctionMs": clock.currentCorrectionMs, "correctionTargetMs": clock.correctionTargetMs,
        ]
        if let listScene { out["scene"] = listScene.debugState }
        if let overlayScene { out["scene"] = overlayScene.debugState }
        if let notchScene { out["scene"] = notchScene.debugState }
        out["suspended"] = isSuspended
        return out
    }
}

/// 歌词窗口读屏的一行:框按此刻的位置现算,按下跳到这一句(同左栏 `StagePaneAccessibilityElement` 的写法)。
private final class StageLineAccessibilityElement: NSAccessibilityElement {
    var index = 0
    var frameProvider: (@MainActor (Int) -> NSRect?)?
    var press: (@MainActor (Int) -> Void)?

    override func accessibilityFrame() -> NSRect {
        guard let frameProvider else { return super.accessibilityFrame() }
        let line = index
        if let rect = MainActor.assumeIsolated({ frameProvider(line) }) { return rect }
        return super.accessibilityFrame()
    }

    override func accessibilityPerformPress() -> Bool {
        guard let press else { return false }
        let line = index
        MainActor.assumeIsolated { press(line) }
        return true
    }
}
