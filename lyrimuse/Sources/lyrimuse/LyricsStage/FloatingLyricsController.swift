import AppKit
import Combine
import LyrimuseCore
import os

/// 悬浮歌词(新歌词引擎的悬浮窗):打开 / 关闭的唯一入口,外加自动隐藏、锁定与点穿、拖动与吸附、按屏幕记住的位置、多屏对账。
///
/// - 真值:开没开在 `AppSettings.classicOverlayEnabled`(键名沿用旧悬浮歌词那一个,开着的人升级后照样开着),锁定在
///   `AppSettings.lockPosition`,位置在 `np:floatingLyricsPlacements`(屏幕 UUID → `StageOverlayPlacement`)。
/// - 面板按需建:没开过就不建窗口;藏起来(关掉、暂停时隐藏……)时整扇拆掉,显示链接、图层树一起释放。所以随时碰 `.shared`
///   都不会凭空冒出一扇窗(旧悬浮歌词那个「读一下 `.shared` 就建出窗口」的坑在这里没有)。
/// - 锁定时整扇点穿;解锁时只有指针压在字上那一块收回点穿,按住拖动,水平中点靠近屏幕竖直中线时吸过去(带一条细参考线和
///   触控板的对齐反馈),靠近默认高度时同样吸附。松手存进这块屏的位置,吸附状态一起存(换分辨率、换屏回来还是居中)。
@MainActor
final class FloatingLyricsController: ObservableObject {
    static let shared = FloatingLyricsController()
    private static let logger = Logger(subsystem: "io.github.ding113.cantilena", category: "floating-lyrics")
    nonisolated static let placementsKey = "np:floatingLyricsPlacements"
    nonisolated static let homeScreenKey = "np:floatingLyricsHomeScreen"
    nonisolated static let migratedKey = "np:floatingLyricsMigrated"
    nonisolated static let dragHintShownKey = "np:floatingLyricsDragHintShown"

    /// 用户开没开(`AppSettings.classicOverlayEnabled` 的镜像)。
    @Published private(set) var isVisible: Bool
    /// 锁定位置(`AppSettings.lockPosition` 的镜像)。
    @Published private(set) var isPositionLocked: Bool
    /// 此刻在不在屏上(开着、没被自动隐藏)。
    @Published private(set) var isOnScreen = false

    private(set) var panel: LyricsStageOverlayPanel?
    private var liveSource: FloatingLyricsSource?
    /// 「随背景自动调整」阴影的取样器(ScreenCaptureKit,只读悬浮歌词背后那一块)。
    let backdrop = FloatingLyricsBackdropSampler()
    /// 上一扇悬浮窗拆掉时的阴影倍数(只是两个数,不含像素):同一块屏、同一个位置马上又显示时新场景接着用,不从固定强度
    /// 再缓一遍(暂停时隐藏 → 继续播放最常见)。
    private var lastAdaptive: (shadow: StageReadability.AdaptiveShadow, frame: CGRect, at: Date)?
    /// 面板上一帧看到的文档(哪个源、第几版),变了就重判「在显示歌词」。
    private var lastDocument: (source: ObjectIdentifier, version: Int)?
    private var documentHasLyrics = false
    /// 调试入口(`debug/stage-overlay?ttml=…`)给的文件源:有它就不跟随播放;`forced` 时不管开关和自动隐藏都显示。
    private var debugSource: StageSource?
    private var debugForced = false
    private var debugInvisible = false
    private var started = false
    private var cancellables: Set<AnyCancellable> = []
    private var screenObserver: NSObjectProtocol?

    // 自动隐藏的几个输入(都从订阅的参数拿,别回读 @Published 的存储值:willSet 时还是旧值)。
    private var isPlaying = false
    private var hiddenForNoLyrics = false
    private var hiddenForAd = false
    private var hideWhenNotPlaying = false
    private var fullScreenHideEnabled = false
    private var fullScreenDisplays: Set<String> = []
    private var coveredByFullScreen = false
    private var hidesDuringCapture = false

    // 位置。
    private var placements: [String: StageOverlayPlacement] = [:]
    private var homeScreenID: String?
    /// 用户摆的那块屏现在不在(拔了、睡了):临时借主屏显示,这期间不改写盘上的位置,那块屏回来自己回去。
    private(set) var isBorrowingScreen = false
    private var followsActiveScreen = false
    private let activeScreen = ActiveScreenFollower()
    /// 面板此刻摆在哪块屏上(屏幕 UUID)。
    private var displayedScreenID: String?

    // 解锁时的指针捕获和拖动。
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var capturePoll: Timer?
    private var captured = false
    private var drag: Drag?
    private let guides = FloatingLyricsSnapGuides()

    private struct Drag {
        var startMouse: NSPoint
        var startFrame: CGRect
        var screen: CGRect
        var snappedX = false
        var snappedY = false
        var moved = false
    }

    private init() {
        isVisible = AppSettings.shared.classicOverlayEnabled
        isPositionLocked = AppSettings.shared.lockPosition
    }

    // MARK: - 启动

    /// App 启动时调一次:订阅设置和播放状态,开着就显示。
    func start() {
        guard !started else { return }
        started = true
        loadPlacements()
        migrateLegacyPositionIfNeeded()
        let settings = AppSettings.shared
        let playback = PlaybackCoordinator.shared
        settings.$classicOverlayEnabled.removeDuplicates().sink { [weak self] on in
            guard let self, on != self.isVisible else { return }
            self.isVisible = on
            self.refreshVisibility()
        }.store(in: &cancellables)
        settings.$lockPosition.removeDuplicates().sink { [weak self] locked in
            self?.applyLock(locked)
        }.store(in: &cancellables)
        settings.$hideWhenNotPlaying.removeDuplicates().sink { [weak self] hide in
            self?.hideWhenNotPlaying = hide
            self?.refreshVisibility()
        }.store(in: &cancellables)
        playback.$isPlayingSmoothed.removeDuplicates().sink { [weak self] playing in
            self?.isPlaying = playing
            self?.refreshVisibility()
        }.store(in: &cancellables)
        settings.$hideWhenNoLyrics.combineLatest(playback.$currentTrackLacksLyrics)
            .map { NoLyricsAutoHide.hides(enabled: $0, lacksLyrics: $1) }
            .removeDuplicates()
            .sink { [weak self] hide in
                self?.hiddenForNoLyrics = hide
                self?.refreshVisibility()
            }.store(in: &cancellables)
        settings.$hideDuringAds.combineLatest(playback.$isCurrentTrackAdBreak)
            .map { $0 && $1 }
            .removeDuplicates()
            .sink { [weak self] hide in
                self?.hiddenForAd = hide
                self?.refreshVisibility()
            }.store(in: &cancellables)
        settings.$overlayHideInFullScreen.combineLatest(FullScreenSpaceMonitor.shared.$fullScreenDisplays)
            .sink { [weak self] enabled, displays in
                self?.fullScreenHideEnabled = enabled
                self?.fullScreenDisplays = displays
                self?.refreshFullScreenCover()
            }.store(in: &cancellables)
        settings.$hideDuringScreenCapture.removeDuplicates().sink { [weak self] hide in
            guard let self else { return }
            self.hidesDuringCapture = hide
            self.panel?.sharingType = self.sharingType
            // 悬浮歌词进不进可分享内容变了:取样的过滤器要重建。
            self.backdrop.restart()
        }.store(in: &cancellables)
        settings.$floatingLyricsAdaptiveShadow.removeDuplicates().dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.syncBackdrop()
        }.store(in: &cancellables)
        settings.$overlayFollowsActiveScreen.removeDuplicates().sink { [weak self] on in
            self?.setFollowsActiveScreen(on)
        }.store(in: &cancellables)
        // 样式:任何一项变了都在下一拍重算参数(下一拍读到的才是新值)。
        let styleChanges: [AnyPublisher<Void, Never>] = [
            settings.$floatingLyricsFontSize.map { _ in () }.eraseToAnyPublisher(),
            settings.$floatingLyricsLineSpacing.map { _ in () }.eraseToAnyPublisher(),
            settings.$floatingLyricsMaxWidth.map { _ in () }.eraseToAnyPublisher(),
            settings.$floatingLyricsMaxRows.map { _ in () }.eraseToAnyPublisher(),
            settings.$floatingLyricsAlignment.map { _ in () }.eraseToAnyPublisher(),
            settings.$floatingLyricsNextLine.map { _ in () }.eraseToAnyPublisher(),
            settings.$floatingLyricsDuetLayout.map { _ in () }.eraseToAnyPublisher(),
            settings.$floatingLyricsShadow.map { _ in () }.eraseToAnyPublisher(),
            settings.$floatingLyricsUnsungOpacity.map { _ in () }.eraseToAnyPublisher(),
            settings.$floatingLyricsAdaptiveShadow.map { _ in () }.eraseToAnyPublisher(),
            settings.$floatingLyricsTranslationScale.map { _ in () }.eraseToAnyPublisher(),
            settings.$floatingLyricsTransliterationScale.map { _ in () }.eraseToAnyPublisher(),
            settings.$floatingLyricsNextLineScale.map { _ in () }.eraseToAnyPublisher(),
            settings.$overlayShowTranslation.map { _ in () }.eraseToAnyPublisher(),
            settings.$overlayShowRomanization.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(styleChanges).dropFirst(styleChanges.count)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.applyParameters() }
            .store(in: &cancellables)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reconcileScreens()
                self?.syncActiveScreenTracking()
            }
        }
        activeScreen.canMove = { [weak self] in self?.drag == nil }
        activeScreen.onFollow = { [weak self] screen, _ in self?.place(on: screen, save: false) }
        backdrop.start()
        LyricsStageController.shared.reloadParameters()
        refreshVisibility()
    }

    // MARK: - 参数

    /// 调参文件(LyricsStageController 读的 overlay 节)叠上设置里的几项。
    var parameters: StageSurfaceParameters {
        var style = Self.style(from: AppSettings.shared)
        if let debugAdaptiveOverride { style.adaptiveShadow = debugAdaptiveOverride }
        return style.applied(to: LyricsStageController.shared.parameters.overlay)
    }

    static func style(from s: AppSettings) -> FloatingLyricsStyle {
        FloatingLyricsStyle(fontSize: s.floatingLyricsFontSize, lineSpacing: s.floatingLyricsLineSpacing,
                            maxWidth: s.floatingLyricsMaxWidth, maxRows: s.floatingLyricsMaxRows,
                            alignment: s.floatingLyricsAlignment, showTranslation: s.overlayShowTranslation,
                            showTransliteration: s.overlayShowRomanization, nextLine: s.floatingLyricsNextLine,
                            duetLayout: s.floatingLyricsDuetLayout, shadow: s.floatingLyricsShadow,
                            unsungOpacity: s.floatingLyricsUnsungOpacity, adaptiveShadow: s.floatingLyricsAdaptiveShadow,
                            translationScale: s.floatingLyricsTranslationScale,
                            transliterationScale: s.floatingLyricsTransliterationScale,
                            nextLineScale: s.floatingLyricsNextLineScale)
    }

    /// 调参文件重读完(`LyricsStageController.reloadParameters`)。
    func fileParametersChanged() {
        applyParameters()
    }

    private func applyParameters() {
        guard let panel else { return }
        let p = parameters
        guard p != panel.params else { return }
        panel.setParameters(p)
        placeOnTargetScreen()
    }

    // MARK: - 显示 / 隐藏

    /// 打开 / 关闭悬浮歌词的唯一入口(设置页开关、菜单栏、快捷键、`action/toggle-overlay` 都走这里)。
    func setVisible(_ visible: Bool) {
        if AppSettings.shared.classicOverlayEnabled != visible { AppSettings.shared.classicOverlayEnabled = visible }
        isVisible = visible
        refreshVisibility()
    }

    /// 锁定位置:锁着时整扇点穿,拖不动。
    func setLocked(_ locked: Bool) {
        if AppSettings.shared.lockPosition != locked { AppSettings.shared.lockPosition = locked }
        applyLock(locked)
    }

    private func applyLock(_ locked: Bool) {
        let unlocking = isPositionLocked && !locked
        isPositionLocked = locked
        if locked { endCapture() }
        syncMonitors()
        if unlocking, isOnScreen, !UserDefaults.standard.bool(forKey: Self.dragHintShownKey) {
            UserDefaults.standard.set(true, forKey: Self.dragHintShownKey)
            flashTransientHint(L10n.t("按住歌词即可拖动，靠近屏幕中线会自动居中"))
        }
    }

    /// 「截屏时隐藏」:截图、录屏、屏幕共享都拿不到这扇窗。调试入口摆出来的那扇(`debug/stage-overlay`)例外,
    /// 要能被 `debug/stage-capture` 截到。
    private var sharingType: NSWindow.SharingType { hidesDuringCapture && !debugForced ? .none : .readWrite }

    /// 实际显示 = 开着(或调试强制)且没被自动隐藏。
    private var shouldShow: Bool {
        if debugForced { return true }
        return OverlayVisibility.shouldShow(isVisible: isVisible, hiddenForNoLyrics: hiddenForNoLyrics,
                                            coveredByFullScreen: coveredByFullScreen, hideWhenNotPlaying: hideWhenNotPlaying,
                                            isPlaying: isPlaying, hiddenForAd: hiddenForAd)
    }

    private func refreshVisibility() {
        guard started else { return }
        let show = shouldShow
        if show {
            let panel = ensurePanel()
            placeOnTargetScreen()
            if !panel.isVisible { panel.orderFrontRegardless() }
        } else if let panel {
            endCapture()
            endDrag(commit: false)
            if let scene = panel.host.overlayScene, scene.params.overlay.adaptiveShadow {
                lastAdaptive = (scene.adaptiveCurrent, panel.frame, Date())
            }
            backdrop.attach(nil)
            panel.orderOut(nil)
            panel.host.source = nil
            panel.close()
            self.panel = nil
        }
        if isOnScreen != show { isOnScreen = show }
        syncMonitors()
        syncActiveScreenTracking()
        syncBackdrop()
    }

    @discardableResult
    private func ensurePanel() -> LyricsStageOverlayPanel {
        if let panel { return panel }
        let panel = LyricsStageOverlayPanel(params: parameters)
        panel.sharingType = sharingType
        if debugInvisible { panel.level = WindowActivation.invisibleLevel }
        panel.onMouse = { [weak self] event in self?.handlePanelMouse(event) ?? false }
        panel.host.source = debugSource ?? liveSourceInstance()
        panel.host.onFrame = { [weak self] _ in self?.frameDrawn() }
        self.panel = panel
        lastDocument = nil
        return panel
    }

    // MARK: - 随背景自动调整

    /// 每帧:面板上的文档换了(换歌、歌词到了、变成状态句)就重判「在显示歌词」。
    private func frameDrawn() {
        guard let source = panel?.host.source else { return }
        let id = ObjectIdentifier(source)
        guard lastDocument?.source != id || lastDocument?.version != source.documentVersion else { return }
        lastDocument = (id, source.documentVersion)
        let doc = source.document
        let hasLyrics = doc.timing != .none && !doc.lines.isEmpty
        guard hasLyrics != documentHasLyrics else { return }
        documentHasLyrics = hasLyrics
        syncBackdrop()
    }

    /// 取样器看的几件事都从这里交过去;面板新建时接上它,同一个位置刚拆掉又出来时接着用上一扇的强度。
    private func syncBackdrop() {
        guard started else { return }
        if let panel, backdropPanel !== panel {
            backdropPanel = panel
            if let last = lastAdaptive, Date().timeIntervalSince(last.at) < 600, last.frame == panel.frame {
                panel.host.overlayScene?.seedAdaptive(last.shadow)
            }
            backdrop.attach(panel)
        } else if panel == nil {
            backdropPanel = nil
        }
        backdrop.update(enabled: adaptiveShadowEnabled, overlayOnScreen: isOnScreen && panel != nil, hasLyrics: documentHasLyrics)
    }

    /// 「随背景自动调整」此刻算不算开着:设置为准,调试入口(`debug/overlay-backdrop?adaptive=0|1`)可以临时盖掉,
    /// 截开 / 关两组对照图时不用动用户的设置。
    private var adaptiveShadowEnabled: Bool { debugAdaptiveOverride ?? AppSettings.shared.floatingLyricsAdaptiveShadow }
    private var debugAdaptiveOverride: Bool?

    /// `debug/overlay-backdrop?adaptive=0|1`;nil = 交还给设置。
    func debugSetAdaptive(_ on: Bool?) {
        guard on != debugAdaptiveOverride else { return }
        debugAdaptiveOverride = on
        applyParameters()
        syncBackdrop()
    }

    private weak var backdropPanel: LyricsStageOverlayPanel?

    private func liveSourceInstance() -> FloatingLyricsSource {
        if let liveSource { return liveSource }
        let source = FloatingLyricsSource(live: StageLiveSource(compensatesOutputLatency: parameters.compensatesOutputLatency))
        liveSource = source
        return source
    }

    // MARK: - 全屏时隐藏

    private func refreshFullScreenCover() {
        var covered = false
        if fullScreenHideEnabled {
            let screen = currentScreen ?? NSScreen.screens.first
            covered = FullScreenSpaces.covers(screenID: screen.flatMap(ScreenIdentity.id(of:)),
                                              isMainScreen: screen != nil && screen == NSScreen.screens.first,
                                              fullScreenDisplays: fullScreenDisplays)
        }
        let hide = OverlayVisibility.fullScreenHides(enabled: fullScreenHideEnabled, coveredByFullScreenApp: covered)
        guard hide != coveredByFullScreen else { return }
        coveredByFullScreen = hide
        refreshVisibility()
    }

    // MARK: - 位置

    private var defaultBottomFraction: Double { parameters.overlay.bottomOffsetFraction }

    private var currentScreen: NSScreen? {
        if let id = displayedScreenID, let s = ScreenIdentity.screen(withID: id) { return s }
        if let id = homeScreenID, let s = ScreenIdentity.screen(withID: id) { return s }
        return NSScreen.screens.first
    }

    private func loadPlacements() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.placementsKey) ?? defaults.string(forKey: Self.placementsKey)?.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String: StageOverlayPlacement].self, from: data) {
            placements = decoded
        }
        homeScreenID = defaults.string(forKey: Self.homeScreenKey)
    }

    private func savePlacements() {
        guard let data = try? JSONEncoder().encode(placements), let text = String(data: data, encoding: .utf8) else { return }
        let defaults = UserDefaults.standard
        if defaults.string(forKey: Self.placementsKey) != text { defaults.set(text, forKey: Self.placementsKey) }
        if let homeScreenID, defaults.string(forKey: Self.homeScreenKey) != homeScreenID {
            defaults.set(homeScreenID, forKey: Self.homeScreenKey)
        }
    }

    /// 旧悬浮歌词拖过的位置(`np:overlayPositionTop`「x,顶边」,宽 `np:overlayWidth`)迁一次:中点、底边换成所在屏幕里的比例。
    private func migrateLegacyPositionIfNeeded() {
        let defaults = UserDefaults.standard
        // 旧宽度 `np:overlayWidth` 只在这一次迁移里有用:读完就删,迁过了还留着的也删(它在 `ConfigPortability` 的机器本地
        // 名单里,不随备份走;不能登记成死键 —— 死键在启动时就删,会抢在这次迁移之前。07 章 §8.1)。
        guard !defaults.bool(forKey: Self.migratedKey) else {
            defaults.removeObject(forKey: "np:overlayWidth")
            return
        }
        defaults.set(true, forKey: Self.migratedKey)
        let legacyWidth = defaults.object(forKey: "np:overlayWidth") as? Double
        defaults.removeObject(forKey: "np:overlayWidth")
        guard placements.isEmpty, let legacy = defaults.string(forKey: "np:overlayPositionTop") else { return }
        // 旧位置读一次就删(它在 `ConfigPortability` 的机器专属名单里,不随备份走;旧控制器的其余几个键已登记为废弃)。
        defaults.removeObject(forKey: "np:overlayPositionTop")
        let width = legacyWidth ?? 488
        let screens = NSScreen.screens
        guard let migrated = StageOverlayGeometry.migratedPlacement(
            legacyAnchor: legacy, legacyWidth: width, screens: screens.map(\.visibleFrame),
            snapThreshold: CGFloat(StageOverlayStyle().snapThreshold) * 2),
              let id = ScreenIdentity.id(of: screens[migrated.screen]) else { return }
        placements[id] = migrated.placement
        homeScreenID = id
        savePlacements()
        Self.logger.notice("floating-lyrics: migrated legacy position screen=\(migrated.screen, privacy: .public)")
    }

    /// 该显示在哪块屏:跟随当前窗口时由跟随器摆;否则用户摆的那块屏(不在就借主屏)。
    private func placeOnTargetScreen() {
        if followsActiveScreen, let screen = ActiveScreenFollower.focusedScreen() ?? currentScreen {
            place(on: screen, save: false)
            return
        }
        if let id = homeScreenID, let screen = ScreenIdentity.screen(withID: id) {
            isBorrowingScreen = false
            place(on: screen, save: false)
        } else if let primary = NSScreen.screens.first {
            isBorrowingScreen = homeScreenID != nil
            place(on: primary, save: false)
        }
    }

    private func placement(for screenID: String?) -> StageOverlayPlacement {
        screenID.flatMap { placements[$0] } ?? .defaultPlacement(bottomFraction: defaultBottomFraction)
    }

    private func place(on screen: NSScreen, save: Bool) {
        guard let panel, drag == nil else { return }
        let id = ScreenIdentity.id(of: screen)
        displayedScreenID = id
        let before = panel.frame
        panel.place(placement(for: id), visible: screen.visibleFrame)
        if save { savePlacements() }
        if panel.frame != before { backdrop.geometryChanged() }
        refreshFullScreenCover()
    }

    /// 显示器配置变了(拔插、改分辨率、Dock 换边):按存的位置重新摆。存的那块屏回来了就回去,没了就借主屏(不写盘)。
    private func reconcileScreens() {
        endDrag(commit: false)
        placeOnTargetScreen()
    }

    private func setFollowsActiveScreen(_ on: Bool) {
        followsActiveScreen = on
        activeScreen.reset()
        if !on { placeOnTargetScreen() }
        syncActiveScreenTracking()
    }

    private func syncActiveScreenTracking() {
        activeScreen.update(wanted: followsActiveScreen && isOnScreen)
    }

    /// 把这块屏(nil = 全部屏幕)的位置恢复成默认:水平居中、默认高度。
    func resetPosition(allScreens: Bool) {
        if allScreens {
            placements.removeAll()
        } else if let id = displayedScreenID ?? homeScreenID {
            placements.removeValue(forKey: id)
        }
        savePlacements()
        if allScreens { UserDefaults.standard.removeObject(forKey: Self.placementsKey) }
        placeOnTargetScreen()
        Self.logger.notice("floating-lyrics: reset position all=\(allScreens, privacy: .public)")
    }

    /// 这块屏上存过位置没有(设置页「恢复默认位置」可不可点)。
    var hasCustomPlacement: Bool { !placements.isEmpty }

    // MARK: - 解锁时的指针捕获

    /// 指针压在字上、可以按住拖的那一块(屏幕坐标)。字很短时也至少给 8 个字宽、1.6 个字高,别让人瞄一个小点。
    private var hitRect: CGRect? {
        guard let panel, let content = panel.contentFrameOnScreen else { return nil }
        let font = panel.host.overlayScene?.currentFontSize ?? 30
        let minW = font * 8, minH = font * 1.6
        var r = content.insetBy(dx: -font * 0.3, dy: -font * 0.2)
        if r.width < minW { r = r.insetBy(dx: -(minW - r.width) / 2, dy: 0) }
        if r.height < minH { r = r.insetBy(dx: 0, dy: -(minH - r.height) / 2) }
        return r.intersection(panel.frame)
    }

    /// 解锁且在屏上时盯着指针(全局 + 本进程两个监听器,只看移动);锁着、藏着时卸掉,不为每一次移动付唤醒钱。
    private func syncMonitors() {
        let wanted = isOnScreen && !isPositionLocked && panel != nil
        if wanted, globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
                MainActor.assumeIsolated { self?.pointerMoved() }
            }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
                MainActor.assumeIsolated { self?.pointerMoved() }
                return event
            }
        } else if !wanted, globalMonitor != nil {
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
            if let localMonitor { NSEvent.removeMonitor(localMonitor) }
            globalMonitor = nil
            localMonitor = nil
            endCapture()
        }
    }

    private func pointerMoved() {
        guard drag == nil, let panel, !isPositionLocked else { return }
        let inside = hitRect?.contains(NSEvent.mouseLocation) ?? false
        if inside, !captured {
            captured = true
            panel.ignoresMouseEvents = false
            NSCursor.openHand.set()
            // 收回点穿以后指针的移动不一定再报给监听器(落在自己的窗口上):轮询着看什么时候离开。
            let timer = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pointerMoved() }
            }
            RunLoop.main.add(timer, forMode: .common)
            capturePoll = timer
        } else if !inside, captured {
            endCapture()
        } else if inside {
            NSCursor.openHand.set()
        }
    }

    private func endCapture() {
        capturePoll?.invalidate()
        capturePoll = nil
        guard captured else { return }
        captured = false
        panel?.ignoresMouseEvents = true
        NSCursor.arrow.set()
    }

    // MARK: - 拖动与吸附

    private func handlePanelMouse(_ event: NSEvent) -> Bool {
        guard let panel, !isPositionLocked else { return false }
        let mouse = NSEvent.mouseLocation
        switch event.type {
        case .leftMouseDown:
            guard hitRect?.contains(mouse) ?? false else { return false }
            let screen = (panel.screen ?? currentScreen)?.visibleFrame ?? panel.frame
            let placement = placement(for: displayedScreenID)
            drag = Drag(startMouse: mouse, startFrame: panel.frame, screen: screen,
                        snappedX: placement.snappedX, snappedY: placement.snappedY && !placement.anchorsTop)
            NSCursor.closedHand.set()
            return true
        case .leftMouseDragged:
            guard var d = drag else { return false }
            let dx = mouse.x - d.startMouse.x, dy = mouse.y - d.startMouse.y
            if !d.moved, hypot(dx, dy) < 3 { return true }
            d.moved = true
            var frame = d.startFrame.offsetBy(dx: dx, dy: dy)
            // 跨屏拖的时候吸附按指针所在那块屏算。
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) { d.screen = screen.visibleFrame }
            let visible = d.screen
            let font = panel.host.overlayScene?.currentFontSize ?? 30
            let insets = panel.insets(fontSize: font)
            let threshold = CGFloat(panel.params.overlay.snapThreshold)
            let enabled = AppSettings.shared.floatingLyricsSnapsToCenter
            let sx: (x: CGFloat, snapped: Bool) = enabled
                ? StageOverlayGeometry.snapX(frame.midX, visible: visible, threshold: threshold) : (frame.midX, false)
            frame.origin.x = (sx.x - frame.width / 2).rounded()
            let anchorsTop = panel.host.overlayScene?.anchor == .top
            let edge = anchorsTop ? frame.maxY - insets.top : frame.minY + insets.bottom
            let sy: (y: CGFloat, snapped: Bool) = enabled
                ? StageOverlayGeometry.snapY(edge, visible: visible, defaultBottomFraction: defaultBottomFraction,
                                             threshold: threshold, anchorsTop: anchorsTop)
                : (edge, false)
            if sy.snapped { frame.origin.y = (sy.y - insets.bottom).rounded() }
            if (sx.snapped && !d.snappedX) || (sy.snapped && !d.snappedY) {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            d.snappedX = sx.snapped
            d.snappedY = sy.snapped
            drag = d
            panel.setFrameOrigin(frame.origin)
            guides.show(vertical: sx.snapped ? visible.midX : nil, horizontal: sy.snapped ? sy.y : nil, visible: visible,
                        span: frame, level: panel.level)
            return true
        case .leftMouseUp:
            guard drag != nil else { return false }
            endDrag(commit: true)
            return true
        default:
            return false
        }
    }

    /// 松手:存这块屏的位置(吸附状态一起存),屏幕上半 / 下半换了就换贴边方向(内容那条边不动)。
    private func endDrag(commit: Bool) {
        guard let d = drag else { return }
        drag = nil
        guides.hide()
        guard commit, let panel else { return }
        NSCursor.openHand.set()
        guard d.moved else { return }
        let font = panel.host.overlayScene?.currentFontSize ?? 30
        let insets = panel.insets(fontSize: font)
        let screens = NSScreen.screens
        let content = panel.contentFrameOnScreen ?? panel.frame
        guard let result = StageOverlayGeometry.placementAfterDrag(
            panelFrame: panel.frame, contentFrame: content, bottomInset: insets.bottom, topInset: insets.top,
            anchorsTopNow: panel.host.overlayScene?.anchor == .top, snappedX: d.snappedX, snappedY: d.snappedY,
            screens: screens.map(\.visibleFrame)),
              let id = ScreenIdentity.id(of: screens[result.screen]) else { return }
        placements[id] = result.placement
        homeScreenID = id
        isBorrowingScreen = false
        displayedScreenID = id
        savePlacements()
        // 换贴边方向、改面板尺寸(跨到另一块宽度不同的屏)和内容一起上屏,中间不露出跳一下的那一帧。
        panel.disableScreenUpdatesUntilFlush()
        panel.place(result.placement, visible: screens[result.screen].visibleFrame)
        panel.host.renderFrame(now: CACurrentMediaTime(), dtMs: 0)
        backdrop.geometryChanged()
        refreshFullScreenCover()
        Self.logger.notice("floating-lyrics: placed screen=\(result.screen, privacy: .public) snappedX=\(result.placement.snappedX, privacy: .public) top=\(result.placement.anchorsTop, privacy: .public)")
    }

    // MARK: - 回声、调试

    /// 在悬浮歌词旁边闪一句提示(全局快捷键的回声)。没在屏上时不显示(交给别的展示面)。
    func flashTransientHint(_ text: String) {
        guard let panel, isOnScreen else { return }
        panel.host.overlayScene?.showHint(text)
        panel.host.wake()
    }

    /// `debug/stage-overlay`:用这份文件源(nil = 跟随播放)把真正的悬浮歌词摆出来,不看开关和自动隐藏;`debug/stage-close` 收回。
    func openDebug(source: StageSource?, invisible: Bool) {
        debugSource = source
        debugForced = true
        debugInvisible = invisible
        if let panel {
            panel.level = invisible ? WindowActivation.invisibleLevel : .floating
            panel.host.source = source ?? liveSourceInstance()
            panel.sharingType = sharingType
        }
        start()
        refreshVisibility()
        applyParameters()
        syncBackdrop()
    }

    /// `debug/overlay-backdrop`:给悬浮歌词喂一个假读数(没有屏幕录制权限时也能看动画和策略);nil = 撤掉,回到真取样。
    func debugBackdropReading(_ reading: StageReadability.BackdropReading?) {
        backdrop.setFakeReading(reading)
    }

    func closeDebug() {
        guard debugForced || debugSource != nil else { return }
        debugForced = false
        debugInvisible = false
        debugSource = nil
        if let panel {
            panel.level = .floating
            panel.host.source = liveSourceInstance()
            panel.sharingType = sharingType
        }
        // 调试时喂的假读数、只读哪几扇窗、临时开关一并撤掉。
        debugAdaptiveOverride = nil
        backdrop.setFakeReading(nil)
        backdrop.setDebugWindows(nil)
        applyParameters()
        refreshVisibility()
        syncBackdrop()
    }

    /// `debug/stage-overlay-move`:把悬浮歌词锚定的那条边的中点挪到这一点(屏幕坐标,y 向上;在屏幕上半就贴顶、下半就贴底),
    /// 跟拖过去一样存进这块屏的位置。`snap` 时离中线不到吸附距离的照样吸过去。
    func debugMove(to point: CGPoint, snap: Bool) {
        guard let panel, let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? currentScreen else { return }
        let visible = screen.visibleFrame
        let anchorsTop = StageOverlayGeometry.anchorsTop(contentMidY: point.y, visible: visible)
        var placement = StageOverlayPlacement(
            centerX: Double((point.x - visible.minX) / visible.width), edgeY: Double((point.y - visible.minY) / visible.height),
            anchorsTop: anchorsTop, snappedX: false, snappedY: false)
        if snap {
            placement.snappedX = StageOverlayGeometry.snapX(point.x, visible: visible,
                                                            threshold: CGFloat(panel.params.overlay.snapThreshold)).snapped
        }
        guard let id = ScreenIdentity.id(of: screen) else { return }
        placements[id] = placement
        homeScreenID = id
        displayedScreenID = id
        savePlacements()
        panel.disableScreenUpdatesUntilFlush()
        panel.place(placement, visible: visible)
        panel.host.renderFrame(now: CACurrentMediaTime(), dtMs: 0)
        backdrop.geometryChanged()
    }

    var debugState: [String: Any] {
        var out: [String: Any] = [
            "enabled": isVisible, "onScreen": isOnScreen, "locked": isPositionLocked, "captured": captured,
            "borrowingScreen": isBorrowingScreen, "followsActiveScreen": followsActiveScreen,
            "debugForced": debugForced, "debugSource": debugSource != nil, "homeScreen": homeScreenID ?? NSNull(),
            "displayedScreen": displayedScreenID ?? NSNull(), "placements": placements.count,
        ]
        if let id = displayedScreenID, let p = placements[id] {
            out["placement"] = ["centerX": p.centerX, "edgeY": p.edgeY, "anchorsTop": p.anchorsTop, "snappedX": p.snappedX,
                                "snappedY": p.snappedY]
        }
        if let panel {
            out["windowNumber"] = panel.windowNumber
            out["visible"] = panel.isVisible
            out["frame"] = [panel.frame.origin.x, panel.frame.origin.y, panel.frame.width, panel.frame.height].map { Double($0) }
            if let c = panel.contentFrameOnScreen {
                out["contentFrame"] = [c.origin.x, c.origin.y, c.width, c.height].map { Double($0) }
            }
            out["host"] = panel.host.debugState
        }
        // 随背景自动调整:取样器(在不在跑、为什么停、帧间隔、收了几帧)+ 场景(最近的读数、目标和此刻的倍数)。
        var adaptive = backdrop.debugState
        adaptive["setting"] = AppSettings.shared.floatingLyricsAdaptiveShadow
        if let scene = panel?.host.overlayScene { adaptive["scene"] = scene.adaptiveDebugState }
        out["adaptiveShadow"] = adaptive
        return out
    }
}

/// 拖动吸附时的参考线:屏幕竖直中线(整块可见区高)、默认高度那条横线(面板宽),细、半透明、带一圈暗晕,黑白底上都看得见。
/// 两扇点穿的小窗,跟悬浮歌词同一层。
@MainActor
final class FloatingLyricsSnapGuides {
    private var vertical: NSPanel?
    private var horizontal: NSPanel?

    func show(vertical x: CGFloat?, horizontal y: CGFloat?, visible: CGRect, span: CGRect, level: NSWindow.Level) {
        update(&vertical, rect: x.map { CGRect(x: $0 - 1.5, y: visible.minY, width: 3, height: visible.height) }, level: level)
        update(&horizontal, rect: y.map { CGRect(x: span.minX, y: $0 - 1.5, width: span.width, height: 3) }, level: level)
    }

    func hide() {
        update(&vertical, rect: nil, level: .floating)
        update(&horizontal, rect: nil, level: .floating)
    }

    private func update(_ panel: inout NSPanel?, rect: CGRect?, level: NSWindow.Level) {
        guard let rect else {
            if let p = panel {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.12
                    p.animator().alphaValue = 0
                }, completionHandler: { MainActor.assumeIsolated { p.orderOut(nil) } })
            }
            panel = nil
            return
        }
        let p = panel ?? Self.makeGuide()
        p.level = level
        if p.frame != rect { p.setFrame(rect, display: false) }
        if panel == nil {
            p.alphaValue = 0
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.1
                p.animator().alphaValue = 1
            }
        }
        panel = p
    }

    private static func makeGuide() -> NSPanel {
        let p = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 3, height: 3), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isReleasedWhenClosed = false
        p.identifier = NSUserInterfaceItemIdentifier("floating-lyrics-snap-guide")
        let view = NSView(frame: p.contentLayoutRect)
        view.wantsLayer = true
        view.autoresizingMask = [.width, .height]
        let line = CALayer()
        line.frame = view.bounds.insetBy(dx: 1, dy: 1)
        line.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        line.backgroundColor = CGColor(gray: 1, alpha: 0.55)
        line.shadowColor = CGColor(gray: 0, alpha: 1)
        line.shadowOpacity = 0.5
        line.shadowRadius = 1
        line.shadowOffset = .zero
        view.layer?.addSublayer(line)
        p.contentView = view
        return p
    }
}
