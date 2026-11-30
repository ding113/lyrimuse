import AppKit
import Combine
import LyrimuseCore
import os

private let logger = Logger(subsystem: "io.github.ding113.cantilena", category: "lyrics-window")

/// 歌词窗口跨重启要接着的一件事:退出时开着没有。位置尺寸由 `StageLyricsWindowController` 自己存。
enum LyricsWindowSession {
    /// 窗口此刻开着没有:打开写 true,用户关窗写 false,退出 App 途中的关窗不算(那是「开着退出」)。
    /// 启动时据它把窗口重新开出来(见 SceneActionRegistrar、`LyricsWindowLaunchRestorer`)。
    static let openKey = "np:lyricsWindowOpen"

    static var shouldReopenAtLaunch: Bool { UserDefaults.standard.bool(forKey: openKey) }

    /// 记「窗口开着」;从没开变成开着时给遥测记一次打开(重复上屏不算)。
    static func markOpen() {
        guard !UserDefaults.standard.bool(forKey: openKey) else { return }
        UserDefaults.standard.set(true, forKey: openKey)
        TelemetryActivity.shared.noteAction(.lyricsWindow)
    }

    /// 静默启动这次没重开窗口:把「开着」记成没开,下次启动才按实情判断(`LaunchWindowPlan`)。
    static func forgetOpen() { UserDefaults.standard.set(false, forKey: openKey) }

    /// 此刻那扇歌词窗口。启动重开靠它核对窗口真的上了屏(`LyricsWindowLaunchRestorer`)。
    @MainActor static var window: NSWindow? { StageLyricsWindowController.shared.window }
}

/// 歌词窗口:新歌词引擎(歌词舞台)的窗口表面 —— Metal 动态背景垫底,Core Animation 文字在上,整首歌一列、居左。
/// 菜单栏、快捷键、深链、Dock、「设置 › 打开」都经 `AppActions.openLyricsWindow` 到 `open()`;启动时照上次退出的样子
/// 重开(`openAtLaunch`,不激活 App)。
///
/// 管窗口本身的事:位置尺寸按屏幕记(`np:lyricsWindowFrame` + `np:lyricsWindowScreenID`,沿用旧歌词窗口的两个键,
/// 用户拖好的位置换引擎后照旧);那块屏不在时借别的屏显示、不写盘,屏回来送回去;原生全屏(Esc 退出);置顶(只在
/// 这次打开期间有效,菜单栏面板和右键菜单都能切);空格 / ← / →(`LyricsWindowTransportKeys`);点一句跳过去;
/// 右键菜单(译文、读音、置顶、全屏、搜索歌词)。设置里的几项(`LyricsWindowStyle`、`LyricsWindowBackdropStyle`)
/// 改了当场生效。
///
/// 关窗即放掉整扇窗(显示链接、Metal 背景、跟随播放的数据源一起停),下次打开重建。
/// 右键菜单一行要跑的那段(挂在 `NSMenuItem.representedObject` 上)。
private final class MenuItemAction: NSObject {
    let run: @MainActor () -> Void
    init(_ run: @escaping @MainActor () -> Void) { self.run = run }
}

@MainActor
final class StageLyricsWindowController: NSObject, NSWindowDelegate, NSMenuDelegate {
    static let shared = StageLyricsWindowController()

    /// 窗口标识:`WindowActivation` 按它认这扇窗(后台 / 隐身开窗),`debug/snapshot?window=lyrics-window` 截它。
    static let identifier = "lyrics-window"
    /// 第一次打开、没存过位置时的大小(跟 Music 的歌词页差不多宽)。
    static let defaultSize = CGSize(width: 1020, height: 680)
    static let minimumSize = CGSize(width: 360, height: 280)

    private static let frameKey = "np:lyricsWindowFrame"
    private static let screenKey = "np:lyricsWindowScreenID"

    private(set) var window: LyricsStageWindow?
    private var liveSource: StageLiveSource?
    /// 右键菜单里平台页、「在 XX 中显示」那几行的状态和动作(同网页歌词副屏的「⋯」菜单),开菜单时按正在放的那首刷新。
    private let moreMenu = LyricsMoreMenuModel()
    private var transportKeys: LyricsWindowTransportKeys?
    private var subscriptions: [AnyCancellable] = []
    private var windowObservers: [NSObjectProtocol] = []
    private var screenObserver: NSObjectProtocol?
    /// 记过「辅助窗口开着」(`AuxiliaryWindowActivation`)还没还。
    private var countedAsAuxiliary = false

    /// 置顶(只在这次打开期间有效,关窗清掉)。
    @Published private(set) var isPinned = false
    /// 在原生全屏里。
    @Published private(set) var isFullScreen = false
    private var isFullScreenTransition = false
    private var persistTask: Task<Void, Never>?
    /// 盘上记的那块屏不在,窗口在别的屏上借住:这期间的位置不写盘(规则同悬浮歌词)。
    private var isBorrowingScreen = false
    /// 用户亲手挪过、拉过窗口:下一次落盘照写,借屏作罢。
    private var userRepositioned = false

    private override init() {
        super.init()
        observeSettings()
    }

    // MARK: - 打开 / 关闭

    /// 打开(已开着就摆到最前)。后台开窗(深链 `background=1`)不激活 App、不当 key;隐身开窗压到墙纸后面。
    func open() {
        WindowActivation.prepareOpen(Self.identifier)
        if WindowActivation.surfaceIfOnScreen(Self.identifier) { return }
        let window = makeWindowIfNeeded()
        if window.isMiniaturized {
            window.deminiaturize(nil)
            return
        }
        WindowActivation.activateApp()
        if WindowActivation.isBackground {
            window.orderFrontRegardless()
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        WindowActivation.hideNewWindows()
        didShow(window)
    }

    /// 启动时照上次退出的样子重开:不激活 App,摆到最前不当 key(键盘焦点不从用户正在用的 App 抢过来)。
    func openAtLaunch() {
        let window = makeWindowIfNeeded()
        window.orderFrontRegardless()
        didShow(window)
    }

    func close() {
        window?.performClose(nil)
    }

    var isOpen: Bool { window?.isVisible == true }

    private func makeWindowIfNeeded() -> LyricsStageWindow {
        if let window { return window }
        let params = parameters
        let window = LyricsStageWindow(params: params, size: Self.defaultSize, identifier: Self.identifier,
                                       title: L10n.t("歌词窗口"))
        window.minSize = Self.minimumSize
        window.delegate = self
        window.collectionBehavior = [.fullScreenPrimary]
        if let frame = Self.restoredFrame() {
            window.setFrame(frame, display: false)
        } else {
            window.center()
        }
        let source = liveSource ?? StageLiveSource(compensatesOutputLatency: params.compensatesOutputLatency, blanksDuringBreaks: true,
                                                   includesPageExtras: true)
        liveSource = source
        window.host.source = source
        window.host.onLineClick = { [weak self] index in self?.seek(toLine: index) }
        window.keyEquivalentHandler = { [weak self] event in self?.handleKeyEquivalent(event) ?? false }
        let menu = NSMenu()
        menu.delegate = self
        window.host.menu = menu
        // 左栏「播放器」:右键同一份菜单,「⋯」在按钮下面弹同一份(`menuNeedsUpdate`)。
        window.pane.menu = menu
        window.pane.onMore = { [weak self, weak window] rect in
            guard let self, let window else { return }
            self.popUpMoreMenu(in: window, below: rect)
        }
        window.attachPlayerFeed()
        window.setPaneOptions(Self.paneOptions(from: AppSettings.shared))
        applyBackdrop(to: window)
        self.window = window
        observe(window)
        refreshStatus()
        logger.notice("lyrics window: created frame=\(NSStringFromRect(window.frame), privacy: .public)")
        return window
    }

    private func didShow(_ window: LyricsStageWindow) {
        guard window.isVisible else { return }
        LyricsWindowSession.markOpen()
        if !countedAsAuxiliary {
            countedAsAuxiliary = true
            AuxiliaryWindowActivation.windowDidAppear(Self.identifier)
        }
        if transportKeys == nil {
            let keys = LyricsWindowTransportKeys()
            keys.install(on: window)
            transportKeys = keys
        }
        window.paneDidShow()
        // 喜欢、播放模式、音量不跟轮询走,只在换歌、窗口出现、App 回到前台时回读:左栏露着播放控制时这里读一次。
        if window.paneOptions.showsControls || window.paneOptions.showsArtwork { PlaybackCoordinator.shared.refreshExtendedControls() }
        LyricsWindowRemote.shared.refresh()
    }

    private func observe(_ window: LyricsStageWindow) {
        let nc = NotificationCenter.default
        windowObservers = [
            nc.addObserver(forName: NSWindow.willMoveNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.userRepositioned = true }
            },
            nc.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowMovedOrResized() }
            },
            nc.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowMovedOrResized() }
            },
            // 从被整扇盖住、别的桌面回来:左栏的时间和进度条对齐到此刻(看不见时不改字)。
            nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated {
                    guard let window, window.occlusionState.contains(.visible) else { return }
                    window.pane.resync()
                }
            },
        ]
        if screenObserver == nil {
            screenObserver = nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                            queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window else { return }
                    self.reconcileScreens(window)
                }
            }
        }
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? LyricsStageWindow, window === self.window else { return }
        flushPersistFrame()
        // 退出 App 途中的关窗不算用户关的:下次启动照样重开。
        if !AppExit.isTerminating { UserDefaults.standard.set(false, forKey: LyricsWindowSession.openKey) }
        if countedAsAuxiliary {
            countedAsAuxiliary = false
            AuxiliaryWindowActivation.windowDidDisappear(Self.identifier)
        }
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        window.paneWillClose()
        transportKeys = nil
        isPinned = false
        isFullScreen = false
        isFullScreenTransition = false
        isBorrowingScreen = false
        // 关完这一下再放:显示链接、Metal 背景、数据源跟着窗口一起走。
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.window === window, !window.isVisible else { return }
                window.detachPlayerFeed()
                window.host.source = nil
                window.contentView = nil
                self.window = nil
                self.liveSource = nil
                LyricsWindowRemote.shared.refresh()
            }
        }
        LyricsWindowRemote.shared.refresh()
        logger.notice("lyrics window: closed terminating=\(AppExit.isTerminating, privacy: .public)")
    }

    func windowWillEnterFullScreen(_ notification: Notification) { isFullScreenTransition = true }
    func windowDidEnterFullScreen(_ notification: Notification) {
        isFullScreenTransition = false
        isFullScreen = true
        window?.fullScreenChanged()
        LyricsWindowRemote.shared.refresh()
    }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { isFullScreenTransition = false }
    func windowWillExitFullScreen(_ notification: Notification) { isFullScreenTransition = true }
    func windowDidExitFullScreen(_ notification: Notification) {
        isFullScreenTransition = false
        isFullScreen = false
        window?.fullScreenChanged()
        LyricsWindowRemote.shared.refresh()
        schedulePersistFrame()
    }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { isFullScreenTransition = false }

    // MARK: - 置顶、全屏

    func setPinned(_ pinned: Bool) {
        guard let window else { return }
        isPinned = pinned
        WindowActivation.setLevel(pinned ? .floating : .normal, of: window)
        LyricsWindowRemote.shared.refresh()
    }

    func togglePinned() { setPinned(!isPinned) }

    /// 全屏作用在 key 窗口上:先激活 App、把这扇窗带到前台。
    func toggleFullScreen() {
        guard let window else { return }
        WindowActivation.activateApp()
        window.makeKeyAndOrderFront(nil)
        window.toggleFullScreen(nil)
    }

    // MARK: - 位置尺寸(按屏幕记)

    /// 存的 frame 摆回去该在哪。认屏幕:存过的那块屏不在,旧坐标没有意义,返回 nil(居中开)。夹进那块屏的可见区。
    static func restoredFrame() -> NSRect? {
        let defaults = UserDefaults.standard
        guard let raw = defaults.string(forKey: frameKey) else { return nil }
        let saved = NSRectFromString(raw)
        guard saved.width >= minimumSize.width / 2, saved.height >= minimumSize.height / 2,
              let id = defaults.string(forKey: screenKey), let screen = ScreenIdentity.screen(withID: id) else { return nil }
        return WindowFrameFit.clamp(saved, into: screen.visibleFrame)
    }

    private func windowMovedOrResized() {
        if NSEvent.pressedMouseButtons & 1 != 0 { userRepositioned = true }
        schedulePersistFrame()
    }

    /// 拖动 / 缩放停下来 400ms 之后再落盘(拖动时每帧都有 didMove)。
    private func schedulePersistFrame() {
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.persistTask = nil
            self?.persistFrame()
        }
    }

    private func flushPersistFrame() {
        guard let task = persistTask else { return }
        task.cancel()
        persistTask = nil
        persistFrame()
    }

    /// 全屏(含进出的过渡)期间不存:那时的 frame 不是用户要的窗口大小。
    private func persistFrame() {
        guard let window, window.isVisible, !isFullScreen, !isFullScreenTransition,
              !window.styleMask.contains(.fullScreen) else { return }
        if userRepositioned {
            userRepositioned = false
            isBorrowingScreen = false
        } else {
            reconcileScreens(window)
            guard !isBorrowingScreen else { return }
        }
        let defaults = UserDefaults.standard
        defaults.set(NSStringFromRect(window.frame), forKey: Self.frameKey)
        if let screen = window.screen, let id = ScreenIdentity.id(of: screen) {
            defaults.set(id, forKey: Self.screenKey)
        } else {
            defaults.removeObject(forKey: Self.screenKey)
        }
    }

    /// 屏幕变了(插拔、改分辨率)或落盘之前:窗口跟盘上记的那块屏对一次账。
    private func reconcileScreens(_ window: NSWindow) {
        guard !isFullScreen, !isFullScreenTransition else { return }
        let saved = UserDefaults.standard.string(forKey: Self.screenKey)
        let connected = Set(NSScreen.screens.compactMap { ScreenIdentity.id(of: $0) })
        switch WindowScreenAffinity.onScreensChanged(savedScreenID: saved, connected: connected, borrowing: isBorrowingScreen) {
        case .keep:
            break
        case .startBorrowing:
            isBorrowingScreen = true
            persistTask?.cancel()
            persistTask = nil
        case .returnHome:
            isBorrowingScreen = false
            if let home = Self.restoredFrame(), home != window.frame { window.setFrame(home, display: true) }
        }
    }

    // MARK: - 点一句跳过去

    /// 跳到这一句开始的地方。行首是歌词时间轴上的时刻,播放位置要减掉当前的歌词偏移(同旧窗口)。
    private func seek(toLine index: Int) {
        guard let source = window?.host.source as? StageLiveSource, source.document.lines.indices.contains(index),
              PlaybackCoordinator.shared.acceptsSeek else { return }
        let line = source.document.lines[index]
        let target = max(0, line.beginMs - PlaybackCoordinator.shared.currentLyricsOffsetMs)
        logger.notice("lyrics window: seek line=\(index, privacy: .public) targetMs=\(target, privacy: .public)")
        PlaybackCoordinator.shared.seek(toMs: target)
    }

    // MARK: - 设置 → 参数

    /// 调参文件(LyricsStageController 读的 window 节)叠上设置里的几项。真窗口、调试窗口、设置页预览用同一份。
    var parameters: StageSurfaceParameters { Self.parameters(on: LyricsStageController.shared.parameters.window) }

    /// 给定的底稿叠上设置里的几项。
    static func parameters(on base: StageSurfaceParameters) -> StageSurfaceParameters {
        style(from: AppSettings.shared).applied(to: base)
    }

    static func style(from s: AppSettings) -> LyricsWindowStyle {
        LyricsWindowStyle(fontScalePercent: s.lyricsWindowFontScalePercent, lineSpacing: s.lyricsWindowLineSpacing,
                          alignment: s.lyricsWindowLyricsAlignment == .center ? .center : .start,
                          fontFamily: s.lyricsWindowFontFamily, fontWeight: s.lyricsWindowFontWeight,
                          showTranslation: s.showTranslation, showTransliteration: s.showRomanization,
                          depthBlur: s.lyricsWindowDepthBlur, prefersTransliteration: s.lyricsWindowPrefersTransliteration)
    }

    /// 左栏「播放器」那三项设置(`LyricsWindowPaneOptions`)。
    static func paneOptions(from s: AppSettings) -> LyricsWindowPaneOptions {
        LyricsWindowPaneOptions(showsArtwork: s.lyricsWindowShowsArtwork, showsControls: s.lyricsWindowShowsControls,
                                autoHidesControls: s.lyricsWindowControlsAutoHide)
    }

    static func backdropStyle(from s: AppSettings) -> LyricsWindowBackdropStyle {
        LyricsWindowBackdropStyle(enabled: s.lyricsWindowDynamicBackground,
                                  brightnessPercent: s.lyricsWindowBackgroundBrightness,
                                  followsMusic: s.lyricsWindowBackgroundFollowsMusic)
    }

    /// 设置一变(下一拍再读:@Published 在写入之前就通知)就把参数重新叠一遍、套到开着的窗口上。
    private func observeSettings() {
        let s = AppSettings.shared
        let changes: [AnyPublisher<Void, Never>] = [
            s.$lyricsWindowFontScalePercent.map { _ in () }.eraseToAnyPublisher(),
            s.$lyricsWindowLineSpacing.map { _ in () }.eraseToAnyPublisher(),
            s.$lyricsWindowLyricsAlignment.map { _ in () }.eraseToAnyPublisher(),
            s.$lyricsWindowFontFamily.map { _ in () }.eraseToAnyPublisher(),
            s.$lyricsWindowFontWeight.map { _ in () }.eraseToAnyPublisher(),
            s.$showTranslation.map { _ in () }.eraseToAnyPublisher(),
            s.$showRomanization.map { _ in () }.eraseToAnyPublisher(),
            s.$lyricsWindowDepthBlur.map { _ in () }.eraseToAnyPublisher(),
            s.$lyricsWindowPrefersTransliteration.map { _ in () }.eraseToAnyPublisher(),
            s.$lyricsWindowDynamicBackground.map { _ in () }.eraseToAnyPublisher(),
            s.$lyricsWindowBackgroundBrightness.map { _ in () }.eraseToAnyPublisher(),
            s.$lyricsWindowBackgroundFollowsMusic.map { _ in () }.eraseToAnyPublisher(),
            s.$lyricsWindowShowsArtwork.map { _ in () }.eraseToAnyPublisher(),
            s.$lyricsWindowShowsControls.map { _ in () }.eraseToAnyPublisher(),
            s.$lyricsWindowControlsAutoHide.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.applyParameters() } }
            .store(in: &subscriptions)
        let c = PlaybackCoordinator.shared
        let status: [AnyPublisher<Void, Never>] = [
            c.$title.map { _ in () }.eraseToAnyPublisher(),
            c.$isPlayingNow.map { _ in () }.eraseToAnyPublisher(),
            c.$hasLyricsContent.map { _ in () }.eraseToAnyPublisher(),
            c.$isCurrentTrackInstrumental.map { _ in () }.eraseToAnyPublisher(),
            c.$currentTrackHasNoLyrics.map { _ in () }.eraseToAnyPublisher(),
            c.$isCurrentTrackAdBreak.map { _ in () }.eraseToAnyPublisher(),
            c.$isRadioTalkBreak.map { _ in () }.eraseToAnyPublisher(),
            c.$engineNotRunning.map { _ in () }.eraseToAnyPublisher(),
            c.$engineNetworkDown.map { _ in () }.eraseToAnyPublisher(),
            c.$allLines.map { _ in () }.eraseToAnyPublisher(),
            c.$currentTrackPlainLyrics.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.refreshStatus() } }
            .store(in: &subscriptions)
    }

    /// 调参文件重读完(`LyricsStageController.reloadParameters`),或设置改了。
    func applyParameters() {
        let p = parameters
        // `debug/stage-window` 开的那扇调试窗跟着一起变(它载入的是 TTML,样子要跟真窗口一致)。
        let pane = Self.paneOptions(from: AppSettings.shared)
        for window in [self.window, LyricsStageController.shared.window].compactMap({ $0 }) {
            if window.host.listScene?.params != p { window.host.setParameters(p) }
            applyBackdrop(to: window)
            window.setStatusAlignment(p.lineTextAlignment)
            // 调试舞台窗被 `debug/lyrics-window-pane` 单独改过时照那一份。
            window.setPaneOptions(window === LyricsStageController.shared.window
                                  ? LyricsStageController.shared.debugPaneOverride ?? pane : pane)
        }
    }

    func applyBackdrop(to window: LyricsStageWindow) {
        let style = Self.backdropStyle(from: AppSettings.shared)
        window.setDynamicBackground(style.enabled)
        let p = style.applied(to: .macOS)
        if window.backdrop.parameters != p { window.backdrop.parameters = p }
        // 随音乐律动:只有真窗口读真实音频(调试舞台窗放的是 TTML,不跟着放的歌跳;建窗时 self.window 还没赋值,按标识认);
        // 背景自己再看看不看得见、在不在播。
        let isLyricsWindow = window.identifier?.rawValue == Self.identifier
        window.backdrop.pulseMode = style.pulses && isLyricsWindow && RealAudioMeter.isSupported ? .liveAudio : .off
        window.backdrop.pulseOverride = Self.acceptsDebugPulse(window, isLyricsWindow: isLyricsWindow) ? debugPulseOverride : nil
        // 换歌时的起始转角(审计第 46 条):照原版,封面到货时按正在放的「歌手|歌名」定;放 TTML 夹具的调试舞台窗不跟真歌。
        window.backdrop.trackSeedKeyProvider = { [weak window] in
            guard window?.host.source is StageLiveSource else { return nil }
            let s = LocalPlaybackSource.shared
            return StageBackdropPhase.seedKey(artist: s.artist, title: s.title)
        }
    }

    /// `debug/backdrop-pulse`:往测试窗的背景注入合成节拍(或当作开关开着读真实音频),nil = 交还给设置。窗口后开的也套上。
    var debugPulseOverride: StageBackdropView.PulseMode? {
        didSet {
            for window in [self.window, LyricsStageController.shared.window].compactMap({ $0 }) {
                let isLyricsWindow = window.identifier?.rawValue == Self.identifier
                window.backdrop.pulseOverride = Self.acceptsDebugPulse(window, isLyricsWindow: isLyricsWindow) ? debugPulseOverride : nil
            }
        }
    }

    /// `debug/state` 的 `backdropPulse`:真窗口和调试舞台窗的背景各自的脉冲状态。
    var debugPulseState: [String: Any] {
        ["override": debugPulseOverride?.debugName ?? NSNull(),
         "lyricsWindow": window?.backdrop.pulseDebugState ?? NSNull(),
         "stageWindow": LyricsStageController.shared.window?.backdrop.pulseDebugState ?? NSNull()]
    }

    /// 调试注入只进测试窗:调试舞台窗,或隐身开(压在墙纸后面)的歌词窗口。用户自己开着的歌词窗口不碰。
    private static func acceptsDebugPulse(_ window: NSWindow, isLyricsWindow: Bool) -> Bool {
        !isLyricsWindow || WindowActivation.isHidden(window)
    }

    // MARK: - 没有歌词时那一句

    /// 没有可显示的歌词时(没在放、广告、口白、纯音乐、没找到、引擎没起来、断网、还在找)在歌词的位置写一句,
    /// 判据与优先级同网页歌词(`LyricsWindowEmptyState`)。
    private func refreshStatus() {
        guard let window else { return }
        let c = PlaybackCoordinator.shared
        // 只有纯文本(没有时间轴)时也算有歌词:舞台把它排成静态整页(`StageStaticPage`),不写「暂无歌词」。
        let hasLines = !c.allLines.isEmpty || !c.currentTrackPlainLyrics.isEmpty
        let state = LyricsWindowEmptyState.resolve(.init(
            hasTitle: !c.title.isEmpty, isAdBreak: c.isCurrentTrackAdBreak, isRadioTalkBreak: c.isRadioTalkBreak,
            isInstrumental: c.isCurrentTrackInstrumental, hasNoLyrics: c.currentTrackHasNoLyrics,
            engineNotRunning: c.engineNotRunning, engineNetworkDown: c.engineNetworkDown,
            hasLyricsContent: c.hasLyricsContent, isPlaying: c.isPlayingNow))
        let showsLyrics = hasLines && !c.title.isEmpty && !c.isCurrentTrackAdBreak && !c.isRadioTalkBreak
        window.setStatus(showsLyrics ? nil : WebLyricsScreenRenderer.emptyText(state))
    }

    // MARK: - 右键菜单

    /// 右键菜单:旧窗口「⋯」菜单和右下那排图标里跟这首歌有关的动作(前往专辑 / 歌手、平台页、在播放器中显示、搜索歌词、
    /// 重新自动匹配、外部编辑器、分享歌词),加上窗口自己的(译文、读音、置顶、全屏)。广告、电台串场时不是一首歌,
    /// 跟歌有关的都不给。`autoenablesItems` 关掉:每一行能不能点由这里按状态定,不让 AppKit 按「有没有 action」一律点亮。
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let s = AppSettings.shared
        let p = PlaybackCoordinator.shared
        let document = window?.host.source?.document ?? .empty
        let onSong = Self.currentSongActionable
        if onSong {
            // 「喜欢」:左栏的星在播放控制隐藏时跟着藏(用户 2026-11-30),右键和「⋯」里留一份;播放器没有「喜欢」时不给。
            if let favorited = p.isFavorited {
                menu.addItem(item(L10n.t(favorited ? "取消喜欢" : "喜欢")) { PlaybackCoordinator.shared.toggleFavorited() })
            }
            if LyricsMoreMenuModel.isAppleMusicPlayer {
                let (title, artist, album) = (p.title, p.artist, p.album)
                menu.addItem(item(L10n.t("前往专辑")) {
                    LyricsMoreMenuModel.openCatalogPage(title: title, artist: artist, album: album, target: .album)
                })
                menu.addItem(item(L10n.t("前往歌手")) {
                    LyricsMoreMenuModel.openCatalogPage(title: title, artist: artist, target: .artist)
                })
            }
            moreMenu.refresh(title: p.title, artist: p.artist, album: p.album)
            for row in moreMenu.platformRows {
                let url = row.url
                menu.addItem(item(LyricsMoreMenuModel.title(of: row)) { NSWorkspace.shared.open(url) })
            }
            menu.addItem(item(String(format: L10n.t("在 %@ 中显示"), p.resolvedPlayerDisplayName ?? L10n.t("播放器"))) { [weak self] in
                self?.moreMenu.revealInPlayer()
            })
            menu.addItem(.separator())
        }
        menu.addItem(item(L10n.t(s.showTranslation ? "隐藏译文" : "显示译文"), enabled: document.hasTranslation) {
            AppSettings.shared.showTranslation.toggle()
        })
        menu.addItem(item(L10n.t(s.showRomanization ? "隐藏读音" : "显示读音"), enabled: document.hasTransliteration) {
            AppSettings.shared.showRomanization.toggle()
        })
        // 左栏「播放器」的两项(同设置页「布局」组);都关掉就只剩歌词。窗口窄于 640pt 时左栏本来就不出,这两项照样能切。
        menu.addItem(item(L10n.t(s.lyricsWindowShowsArtwork ? "隐藏封面" : "显示封面")) {
            AppSettings.shared.lyricsWindowShowsArtwork.toggle()
        })
        menu.addItem(item(L10n.t(s.lyricsWindowShowsControls ? "隐藏播放控制" : "显示播放控制")) {
            AppSettings.shared.lyricsWindowShowsControls.toggle()
        })
        menu.addItem(.separator())
        let pin = item(L10n.t("置于最顶层"), enabled: !isFullScreen) { [weak self] in self?.togglePinned() }
        pin.state = isPinned ? .on : .off
        menu.addItem(pin)
        menu.addItem(item(L10n.t(isFullScreen ? "退出全屏" : "进入全屏")) { [weak self] in self?.toggleFullScreen() })
        menu.addItem(.separator())
        // 重新匹配在飞时不开搜索面板:在面板里采纳的那份会让这一轮作废。
        let rematching = LyricsWindowRematch.shared.round != nil
        menu.addItem(item(L10n.t("搜索歌词…"), key: "f", enabled: onSong && !rematching) { [weak self] in self?.searchLyrics() })
        menu.addItem(item(L10n.t(rematching ? "停止重新匹配" : "重新自动匹配"), enabled: onSong || rematching) { [weak self] in
            self?.toggleRematch()
        })
        menu.addItem(item(L10n.t("在外部编辑器中编辑歌词"), key: "e", enabled: onSong) { [weak self] in self?.openExternalEditor() })
        // 口白、广告期间 allLines 还是上一首的,不给分享(onSong 已经排除)。
        menu.addItem(item(L10n.t("分享歌词…"), enabled: onSong && !p.allLines.isEmpty) {
            AppActions.shared.presentLyricShareWindow?()
        })
        menu.addItem(.separator())
        // 设置页「歌词显示 › 歌词窗口」那一段(左栏、字体、背景都在那里)。
        menu.addItem(item(L10n.t("设置…")) { Self.openWindowSettings() })
    }

    func menuWillOpen(_ menu: NSMenu) {
        window?.setMenuOpen(true)
    }

    func menuDidClose(_ menu: NSMenu) {
        window?.setMenuOpen(false)
    }

    /// 左栏「⋯」:在按钮下面弹窗口菜单(内容同右键菜单)。
    private func popUpMoreMenu(in window: LyricsStageWindow, below rect: CGRect) {
        let menu = NSMenu()
        menuNeedsUpdate(menu)
        window.setMenuOpen(true)
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.minY - 4), in: window.pane)
        window.setMenuOpen(false)
    }

    /// 翻到 设置 › 歌词显示 › 歌词窗口:先写分段键(设置页那边是 @AppStorage,开着也当场跟着翻),再请求停在「歌词显示」,
    /// 最后打开设置(同菜单栏面板长按快捷设置的「更多设置」)。
    private static func openWindowSettings() {
        UserDefaults.standard.set(SettingsSearchCatalog.lyricsWindowSectionValue, forKey: LyricsSurface.appearanceSectionStorageKey)
        AppActions.shared.requestSettings(.tab(.appearance))
        AppActions.shared.openSettings?()
    }

    /// 一行菜单:点了跑 `run`。`key` 是 ⌘ 加这个键(菜单没开时由 `handleKeyEquivalent` 接)。
    private func item(_ title: String, key: String = "", enabled: Bool = true, run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: #selector(runMenuItem(_:)), keyEquivalent: key)
        if !key.isEmpty { it.keyEquivalentModifierMask = .command }
        it.target = self
        it.isEnabled = enabled
        it.representedObject = MenuItemAction(run)
        return it
    }

    @objc private func runMenuItem(_ sender: NSMenuItem) {
        (sender.representedObject as? MenuItemAction)?.run()
    }

    /// 正在放的是一首歌(广告、电台串场不算)。
    private static var currentSongActionable: Bool {
        let p = PlaybackCoordinator.shared
        return !p.title.isEmpty && !p.isCurrentTrackAdBreak && !p.isRadioTalkBreak
    }

    /// ⌘F / ⌘E 不用先打开右键菜单(同旧窗口那两颗按钮的快捷键)。
    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function]) == .command,
              let key = event.charactersIgnoringModifiers?.lowercased(), Self.currentSongActionable else { return false }
        switch key {
        case "f":
            guard LyricsWindowRematch.shared.round == nil else { return false }
            searchLyrics()
            return true
        case "e":
            openExternalEditor()
            return true
        default:
            return false
        }
    }

    private func searchLyrics() { AppActions.shared.presentLyricsSearchWindow?() }

    private func openExternalEditor() {
        let p = PlaybackCoordinator.shared
        LyricsExternalEditor.shared.open(artist: p.artist, title: p.title, album: p.album)
    }

    /// 在跑就叫停;手动改过、标了纯音乐、调过单曲时间轴的先在窗口上问一句(结论发到 `LyricsWindowActionNotes`,
    /// 菜单栏面板歌词管理那一格显示,带「撤销」)。
    private func toggleRematch() {
        let rematch = LyricsWindowRematch.shared
        if rematch.round != nil {
            rematch.toggle()
            return
        }
        guard let target = rematch.prepare() else { return }
        guard !target.reasons.isEmpty else {
            rematch.start(key: target.key, title: target.title)
            return
        }
        let alert = NSAlert()
        alert.messageText = String(format: L10n.t("重新匹配《%@》的歌词？"), target.title)
        alert.informativeText = target.reasons.joined(separator: "\n")
        alert.addButton(withTitle: L10n.t("重新自动匹配"))
        alert.addButton(withTitle: L10n.t("取消"))
        let run: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            LyricsWindowRematch.shared.start(key: target.key, title: target.title)
        }
        if let window, window.isVisible {
            alert.beginSheetModal(for: window, completionHandler: run)
        } else {
            run(alert.runModal())
        }
    }

    // MARK: - 调试

    var debugState: [String: Any] {
        guard let window else { return ["open": false] }
        return [
            "open": window.isVisible, "windowNumber": window.windowNumber, "pinned": isPinned, "fullScreen": isFullScreen,
            "frame": [window.frame.origin.x, window.frame.origin.y, window.frame.width, window.frame.height],
            "dynamicBackground": !window.backdrop.isHidden, "backdropFrames": window.backdrop.presentedFrames,
            "status": window.statusText ?? NSNull(), "host": window.host.debugState, "pane": window.paneDebugState,
            "backdropPulse": window.backdrop.pulseDebugState,
        ]
    }
}

/// 窗口外面(菜单栏面板的「置顶」「全屏」两格、调试深链)看歌词窗口的状态、切置顶和全屏。窗口没开时先开出来。
@MainActor
final class LyricsWindowRemote: ObservableObject {
    static let shared = LyricsWindowRemote()

    /// 窗口开着、置顶着。
    @Published private(set) var isPinned = false
    /// 窗口开着、在全屏里。
    @Published private(set) var isFullScreen = false

    private init() {}

    private var controller: StageLyricsWindowController { .shared }

    /// 窗口此刻开着(没关、没最小化)。
    var isOpen: Bool { controller.isOpen }

    func refresh() {
        let pinned = controller.isOpen && controller.isPinned
        let full = controller.isOpen && controller.isFullScreen
        if pinned != isPinned { isPinned = pinned }
        if full != isFullScreen { isFullScreen = full }
    }

    /// 置顶 / 取消置顶;窗口没开时开出来再置顶。
    func togglePinned() {
        if controller.isOpen {
            controller.togglePinned()
            return
        }
        controller.open()
        controller.setPinned(true)
    }

    /// 进 / 出全屏;窗口没开时开出来再进全屏(等它上屏)。
    func toggleFullScreen() {
        if controller.isOpen {
            controller.toggleFullScreen()
            return
        }
        controller.open()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.controller.isOpen, !self.controller.isFullScreen else { return }
                self.controller.toggleFullScreen()
            }
        }
    }

    /// `debug/lyrics-window-fullscreen`:进 / 出全屏,已经在要的状态就不动。
    func setFullScreen(_ on: Bool) {
        if controller.isOpen, controller.isFullScreen == on { return }
        if !on, !controller.isOpen { return }
        toggleFullScreen()
    }
}
