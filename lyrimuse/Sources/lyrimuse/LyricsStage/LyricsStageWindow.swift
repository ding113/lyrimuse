import AppKit
import LyrimuseCore
import os

/// 打开歌词舞台的选项(调试入口给)。`ttmlPath` 为空时跟随真实播放和当前歌词。
struct LyricsStageOpenOptions: Equatable {
    var ttmlPath: String?
    var timeSeconds: Double?
    var paused = false
    var width: Double?
    var height: Double?
    var artworkPath: String?
    /// 压到墙纸后面:用户看不见,`screencapture -l` 照样截得到。
    var invisible = false
}

/// 歌词窗口的那扇窗:最底层是 Metal 动态背景(`StageBackdropView`,关掉时露出底下近黑的纯色),上面是歌词舞台,
/// 没有歌词时歌词的位置写一句状态。真正的歌词窗口由 `StageLyricsWindowController` 建(标识 `lyrics-window`);
/// `debug/stage-window` 另开一扇载入 TTML 的调试窗(标识 `lyrics-stage-window`)。两扇都能
/// `debug/snapshot?window=<标识>` 截,`debug/state` 里有窗口号。
@MainActor
final class LyricsStageWindow: NSWindow {
    static let identifierName = "lyrics-stage-window"
    let host: StageHostView
    let backdrop: StageBackdropView
    private let status = StageStatusView()
    /// 左栏「播放器」(封面、歌名、进度条、播放控制、音量,`StagePlayerPaneView`)。没接播放状态(`attachPlayerFeed`)时不出。
    let pane = StagePlayerPaneView(frame: .zero)
    /// 「闲置时隐藏」:左栏的进度条、播放控制、音量和红绿灯在指针静止时淡出。
    let idleFade = StagePaneIdleFade()
    private(set) var paneOptions = LyricsWindowPaneOptions()
    private var playerFeed: StagePlayerFeed?

    init(params: StageSurfaceParameters, size: CGSize, identifier name: String = identifierName,
         title windowTitle: String = "Lyrics Stage") {
        host = StageHostView(kind: .window, params: params)
        backdrop = StageBackdropView(frame: CGRect(origin: .zero, size: size))
        super.init(contentRect: CGRect(origin: .zero, size: size),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        identifier = NSUserInterfaceItemIdentifier(name)
        title = windowTitle
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        backgroundColor = .black
        // 舞台始终是深色的(动态背景或深色纯色底上的白字,同 Apple Music 的歌词页):红绿灯、右键菜单、确认框固定深色,
        // 不跟「设置 › 通用 › 外观」。
        appearance = NSAppearance(named: .darkAqua)
        minSize = CGSize(width: 360, height: 280)
        let container = NSView(frame: CGRect(origin: .zero, size: size))
        container.wantsLayer = true
        let plain = LyricsWindowBackdropStyle.plainColor
        container.layer?.backgroundColor = CGColor(srgbRed: plain[0], green: plain[1], blue: plain[2], alpha: 1)
        backdrop.frame = container.bounds
        backdrop.autoresizingMask = [.width, .height]
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        status.frame = container.bounds
        status.autoresizingMask = [.width, .height]
        status.isHidden = true
        pane.frame = container.bounds
        pane.autoresizingMask = [.width, .height]
        container.addSubview(backdrop)
        container.addSubview(host)
        container.addSubview(pane)
        container.addSubview(status)
        contentView = container
        // 歌词栏、状态那一句让到左栏右边,按左栏同一份几何算(`LyricsWindowPlayerLayout.lyricsRegion`)。
        host.columnRegionProvider = { [weak self] size in self?.pane.layout(for: size).lyricsRegion }
        status.columnRegionProvider = host.columnRegionProvider
        // 左栏次级元素的颜色档跟歌词舞台同一份参数表(调参文件 `window.playerPane`)。
        pane.colorsProvider = { [weak self] in self?.host.listScene?.params.playerPane }
        pane.options = paneOptions
        pane.onVisibilityChange = { [weak self] _ in self?.paneVisibilityChanged() }
        pane.onScroll = { [weak self] event in self?.host.scrollWheel(with: event) }
        pane.onActivity = { [weak self] in self?.idleFade.activity() }
        pane.onHoldChange = { [weak self] held in self?.idleFade.setHeld(held) }
        idleFade.onChange = { [weak self] visible, animated in self?.applyIdle(visible: visible, animated: animated) }
        status.alignment = params.lineTextAlignment
        host.onArtwork = { [weak self] image in self?.backdrop.setArtwork(image) }
        host.onFrame = { [weak self] sample in
            guard let self, self.backdrop.isAnimating != sample.playing else { return }
            self.backdrop.isAnimating = sample.playing
        }
    }

    // MARK: - 左栏「播放器」

    /// 设置里那三项(显示封面、显示播放控制、闲置时隐藏)。左栏出没时歌词栏滑过去(`StageListScene.beginRegionTransition`)。
    func setPaneOptions(_ options: LyricsWindowPaneOptions) {
        guard options != paneOptions else { return }
        paneOptions = options
        pane.options = options
        host.refreshColumnRegion(animated: true)
        status.needsLayout = true
        updateIdleFade()
    }

    /// 接上真实的播放状态(歌词窗口、调试舞台窗);不接时左栏不出。
    func attachPlayerFeed() {
        guard playerFeed == nil else { return }
        let feed = StagePlayerFeed()
        feed.onChange = { [weak self] state in self?.pane.apply(state) }
        playerFeed = feed
        pane.apply(feed.state)
    }

    func detachPlayerFeed() {
        playerFeed = nil
        pane.apply(StagePlayerPaneState())
    }

    /// 调试舞台窗放夹具时左栏用的一份示例(跟设置页预览同一份:字段名当歌名、能调音量),进度跟着夹具的模拟时钟走。
    /// 不接真实播放状态:截图里不会出现正在放的那首歌。
    func showSamplePane(for source: StageFileSource) {
        playerFeed = nil
        var state = LyricsWindowPreviewNSView.sampleState(artwork: source.artwork ?? LyricsWindowPreviewNSView.sampleArtwork)
        let now = CACurrentMediaTime()
        let duration = source.document.durationMs ?? ((source.document.lines.last?.endMs ?? 0) + 8_000)
        state.isPlaying = !source.paused
        state.progress = .init(positionMs: source.sample(now: now).timeMs, sampledAt: now, durationMs: Int(duration), rate: 1,
                               running: !source.paused)
        pane.apply(state)
    }

    /// 窗口上屏(打开、从最小化回来、露出来):左栏的状态和进度条对齐到此刻,闲置隐藏从「刚打开」那一段算起。
    func paneDidShow() {
        playerFeed?.refresh()
        pane.resync()
        updateIdleFade()
        idleFade.reveal()
    }

    /// 窗口要关了:闲置隐藏撤掉,红绿灯露回来。
    func paneWillClose() {
        idleFade.setEnabled(false, window: self)
    }

    /// 「⋯」菜单、右键菜单开着时控件不收。
    func setMenuOpen(_ open: Bool) {
        idleFade.setMenuOpen(open)
    }

    private func paneVisibilityChanged() {
        host.refreshColumnRegion(animated: true)
        status.needsLayout = true
        updateIdleFade()
    }

    private func updateIdleFade() {
        let on = paneOptions.fadesControlsWhenIdle && pane.isPaneVisible && isVisible
        idleFade.setEnabled(on, window: self)
    }

    /// 全屏进出:全屏里红绿灯在系统自己收起的那一条里,闲置隐藏只管左栏的控件;退出全屏时红绿灯按此刻露没露着对齐。
    func fullScreenChanged() {
        updateIdleFade()
        applyIdle(visible: idleFade.visible, animated: false)
    }

    private func applyIdle(visible: Bool, animated: Bool) {
        pane.setControlsHidden(!visible, animated: animated)
        // 歌词栏右边的滚动条跟着控件一起淡入淡出(原版指示条在控件的淡出组里);没开「闲置时隐藏」时一直露着。
        host.listScene?.setChromeVisible(visible, animated: animated)
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { standardWindowButton($0) }
        let target: CGFloat = visible || styleMask.contains(.fullScreen) ? 1 : 0
        guard animated else {
            for b in buttons { b.alphaValue = target }
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = visible ? LyricsWindowChromeIdle.fadeInSeconds : LyricsWindowChromeIdle.fadeOutSeconds
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for b in buttons { b.animator().alphaValue = target }
        }
    }

    var paneDebugState: [String: Any] {
        let l = pane.layout(for: pane.bounds.size)
        func rect(_ r: CGRect?) -> Any { r.map { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] } ?? NSNull() }
        return [
            "visible": l.paneVisible, "attached": playerFeed != nil, "showsArtwork": paneOptions.showsArtwork,
            "showsControls": paneOptions.showsControls, "autoHide": paneOptions.autoHidesControls,
            "controlsHidden": pane.controlsHidden, "hasTrack": pane.state.hasTrack, "showsVolumeRow": pane.state.showsVolumeRow,
            "pane": rect(l.paneVisible ? l.paneFrame : nil), "cover": rect(l.paneVisible ? l.cover : nil),
            "titleRow": rect(l.paneVisible ? l.titleRow : nil), "progressBar": rect(l.paneVisible ? l.progressBar : nil),
            "controlsRow": rect(l.paneVisible ? l.controlsRow : nil), "volumeRow": rect(l.paneVisible ? l.volumeRow : nil),
            "lyricsRegion": l.lyricsRegion.map { [Double($0.minX), Double($0.maxX)] } ?? NSNull(),
            "idle": idleFade.debugState,
        ]
    }

    /// 动态背景开 / 关。关着时背景视图藏起来(它自己停表、不再画),露出容器的纯色。
    func setDynamicBackground(_ on: Bool) {
        if backdrop.isHidden == on { backdrop.isHidden = !on }
        // 左栏次级元素只在封面做的背景上按背景色调染色;纯色底时退回半透明白。
        pane.tintsWithBackground = on
    }

    /// 没有歌词时写在歌词位置的那一句;nil = 有歌词,不写。
    func setStatus(_ text: String?) {
        status.text = text
        status.isHidden = text == nil
    }

    var statusText: String? { status.isHidden ? nil : status.text }

    func setStatusAlignment(_ alignment: StageAlignment) {
        status.alignment = alignment
    }

    /// Esc:在全屏里就退出全屏。
    override func cancelOperation(_ sender: Any?) {
        if styleMask.contains(.fullScreen) {
            toggleFullScreen(nil)
        } else {
            super.cancelOperation(sender)
        }
    }

    /// 窗口自己的 ⌘ 快捷键(歌词窗口:⌘F 搜索歌词、⌘E 外部编辑器)。右键菜单里标着同样的键,菜单没开时也能按。
    var keyEquivalentHandler: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let keyEquivalentHandler, keyEquivalentHandler(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// 截图(`debug/snapshot`):背景离屏画一帧,歌词树离屏按同一时刻再画一份,叠成一张。窗口服务器合成的东西
    /// (模糊滤镜、加亮合成)都在里面;不需要屏幕录制权限。
    func stageSnapshot() -> CGImage? {
        guard let source = host.source else { return nil }
        let size = host.bounds.size
        let scale = backingScaleFactor
        // 关了动态背景(背景视图藏着)时截的是那一层深色纯色底,跟窗口上一样。
        let dynamic = !backdrop.isHidden
        let plain = LyricsWindowBackdropStyle.plainColor
        // 左栏另建一份图层树按同一刻画上去(真窗口那份挂着动画、接着鼠标,不能借来离屏画)。
        let paneLayout = pane.layout(for: size)
        let paneCopy = paneLayout.paneVisible ? pane.snapshotLayer(size: size, scale: scale) : nil
        guard let base = StageOffscreen.renderWindow(document: source.document, timeMs: host.clock.smoothedMs + host.currentCorrectionMs,
                                                     size: size, scale: scale, params: host.listScene?.params ?? .window,
                                                     backdrop: dynamic ? backdrop.snapshot() : nil,
                                                     artwork: dynamic ? source.artwork : nil,
                                                     plain: CGColor(srgbRed: plain[0], green: plain[1], blue: plain[2], alpha: 1),
                                                     region: paneLayout.lyricsRegion, overlays: paneCopy.map { [$0] } ?? [],
                                                     scrollIndicatorVisible: host.listScene?.isScrollIndicatorShown ?? true)
        else { return nil }
        return withStatus(over: base)
    }

    /// 没有歌词时那一句(`StageStatusView`,AppKit 文字,不在歌词树里)叠到截图上:截图跟窗口上看到的一致。
    private func withStatus(over base: CGImage) -> CGImage {
        guard !status.isHidden, status.bounds.width > 0, status.bounds.height > 0,
              let rep = status.bitmapImageRepForCachingDisplay(in: status.bounds) else { return base }
        status.cacheDisplay(in: status.bounds, to: rep)
        guard let overlay = rep.cgImage, let space = base.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return base }
        let full = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        ctx.draw(base, in: full)
        ctx.draw(overlay, in: full)
        return ctx.makeImage() ?? base
    }
}

// 新悬浮歌词的面板 `LyricsStageOverlayPanel` 在 StageOverlayPanel.swift;真正的悬浮歌词由 `FloatingLyricsController` 管。

/// 打开、关掉歌词舞台的两个表面;参数文件在这里读。给实时音频对齐组件的修正入口也在这里(两个表面一起生效)。
@MainActor
final class LyricsStageController {
    static let shared = LyricsStageController()
    private static let logger = Logger(subsystem: "io.github.ding113.cantilena", category: "lyrics-stage")
    private(set) var window: LyricsStageWindow?
    /// 悬浮窗面板归 `FloatingLyricsController` 管(真正的悬浮歌词;调试入口也开它)。
    var overlay: LyricsStageOverlayPanel? { FloatingLyricsController.shared.panel }
    private(set) var parameters = StageParameterSet()
    private(set) var parameterProblems: [String] = []
    private var liveSource: StageLiveSource?
    /// `debug/lyrics-window-pane` 给调试舞台窗的左栏开关(只管这一扇,不动设置);关窗作废。
    private(set) var debugPaneOverride: LyricsWindowPaneOptions?

    /// 调试舞台窗的左栏开关:没给的那几项照设置。返回生效的那一份。
    @discardableResult
    func setDebugPaneOverride(artwork: Bool?, controls: Bool?, autoHide: Bool?) -> LyricsWindowPaneOptions {
        var o = debugPaneOverride ?? StageLyricsWindowController.paneOptions(from: AppSettings.shared)
        if let artwork { o.showsArtwork = artwork }
        if let controls { o.showsControls = controls }
        if let autoHide { o.autoHidesControls = autoHide }
        debugPaneOverride = o
        window?.setPaneOptions(o)
        return o
    }

    private init() {}

    var parametersURL: URL { LyrimusePaths.configFile(StageParameterSet.fileName) }

    /// 读参数文件(后台读盘,读完回主线程套上)。
    func reloadParameters(then done: (@MainActor () -> Void)? = nil) {
        let url = parametersURL
        DispatchQueue.global(qos: .userInitiated).async {
            let data = FileIO.read(url)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let merged = StageParameterSet.merged(overrideJSON: data)
                    self.parameters = merged.set
                    self.parameterProblems = merged.problems
                    for problem in merged.problems {
                        Self.logger.error("lyrics-stage: params problem=\(problem, privacy: .public)")
                    }
                    self.window?.host.setParameters(StageLyricsWindowController.parameters(on: merged.set.window))
                    StageLyricsWindowController.shared.applyParameters()
                    FloatingLyricsController.shared.fileParametersChanged()
                    NotchStageLyrics.shared.fileParametersChanged()
                    done?()
                }
            }
        }
    }

    /// 给实时音频对齐组件:整首歌词早了 / 晚了多少(加到歌词时钟上,早了传负数),按置信度渐进生效。
    func applyExternalCorrection(offsetMs: Double, confidence: Double) {
        StageLyricsWindowController.shared.window?.host.applyExternalCorrection(offsetMs: offsetMs, confidence: confidence)
        window?.host.applyExternalCorrection(offsetMs: offsetMs, confidence: confidence)
        overlay?.host.applyExternalCorrection(offsetMs: offsetMs, confidence: confidence)
    }

    /// 当前生效的外部修正(毫秒),调试用;几个表面都关着时为 0。
    var currentCorrectionMs: Double {
        StageLyricsWindowController.shared.window?.host.currentCorrectionMs ?? window?.host.currentCorrectionMs
            ?? overlay?.host.currentCorrectionMs ?? 0
    }

    func openWindow(_ options: LyricsStageOpenOptions) {
        reloadParameters { [weak self] in
            guard let self else { return }
            // 调试窗也叠上设置里的几项:载入 TTML 截出来的样子跟真歌词窗口一致。
            let params = StageLyricsWindowController.parameters(on: self.parameters.window)
            self.makeSource(options, params: params) { source in
                let size = CGSize(width: options.width ?? 1100, height: options.height ?? 720)
                let window = self.window ?? LyricsStageWindow(params: params, size: size)
                if self.window == nil {
                    window.center()
                    self.window = window
                } else {
                    window.setContentSize(size)
                }
                window.host.setParameters(params)
                StageLyricsWindowController.shared.applyBackdrop(to: window)
                // 左栏也跟真歌词窗口一样排(设置那三项);放夹具时左栏是一份示例、进度跟夹具的时钟,跟随播放时接真实的播放状态。
                if let file = source as? StageFileSource {
                    window.showSamplePane(for: file)
                } else {
                    window.attachPlayerFeed()
                }
                window.setPaneOptions(self.debugPaneOverride ?? StageLyricsWindowController.paneOptions(from: AppSettings.shared))
                window.host.source = source
                self.show(window, invisible: options.invisible)
                window.paneDidShow()
                Self.logger.notice("lyrics-stage: window open lines=\(source.document.lines.count, privacy: .public)")
            }
        }
    }

    /// `debug/stage-overlay`:把真正的悬浮歌词摆出来(不看开关和自动隐藏),给了 TTML 就放那一份、停在给的时刻,否则跟随播放。
    func openOverlay(_ options: LyricsStageOpenOptions) {
        reloadParameters { [weak self] in
            guard let self else { return }
            guard options.ttmlPath != nil else {
                FloatingLyricsController.shared.openDebug(source: nil, invisible: options.invisible)
                Self.logger.notice("lyrics-stage: overlay open live")
                return
            }
            self.makeSource(options, params: self.parameters.overlay) { source in
                FloatingLyricsController.shared.openDebug(source: source, invisible: options.invisible)
                Self.logger.notice("lyrics-stage: overlay open lines=\(source.document.lines.count, privacy: .public)")
            }
        }
    }

    func close() {
        debugPaneOverride = nil
        window?.paneWillClose()
        window?.detachPlayerFeed()
        window?.close()
        window = nil
        FloatingLyricsController.shared.closeDebug()
        liveSource = nil
        Self.logger.notice("lyrics-stage: closed")
    }

    private func show(_ window: NSWindow, invisible: Bool) {
        if invisible {
            window.level = WindowActivation.invisibleLevel
            window.orderFrontRegardless()
        } else {
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// 数据源:给了 TTML 就读文件(后台读、解析),否则跟随真实播放。
    private func makeSource(_ options: LyricsStageOpenOptions, params: StageSurfaceParameters,
                            then done: @escaping @MainActor (StageSource) -> Void) {
        guard let path = options.ttmlPath else {
            let live = liveSource ?? StageLiveSource(compensatesOutputLatency: params.compensatesOutputLatency)
            liveSource = live
            done(live)
            return
        }
        let artworkPath = options.artworkPath
        DispatchQueue.global(qos: .userInitiated).async {
            let data = FileIO.read(URL(fileURLWithPath: path))
            var document = StageDocument.empty
            var problem: String?
            if let data {
                do { document = try StageTTMLParser.parse(data: data) } catch { problem = "\(error)" }
            } else {
                problem = "unreadable"
            }
            let artwork = artworkPath.flatMap { StageOffscreen.loadImage(path: $0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let problem { Self.logger.error("lyrics-stage: ttml load failed path=\(path, privacy: .public) error=\(problem, privacy: .public)") }
                    let source = StageFileSource(document: document, startMs: (options.timeSeconds ?? 0) * 1000,
                                                 paused: options.paused, artwork: artwork)
                    done(source)
                }
            }
        }
    }

    var debugState: [String: Any] {
        var out: [String: Any] = ["parametersFile": parametersURL.path, "parameterProblems": parameterProblems,
                                  "correctionMs": currentCorrectionMs]
        if let window {
            out["window"] = ["windowNumber": window.windowNumber, "visible": window.isVisible, "host": window.host.debugState,
                             "backdropFrames": window.backdrop.presentedFrames, "pane": window.paneDebugState] as [String: Any]
        }
        out["overlay"] = FloatingLyricsController.shared.debugState
        return out
    }
}
