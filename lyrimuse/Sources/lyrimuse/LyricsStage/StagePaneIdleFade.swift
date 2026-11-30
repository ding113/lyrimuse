import AppKit
import LyrimuseCore

/// 歌词窗口「闲置时隐藏」:左栏的进度条、播放控制、音量和红绿灯,指针在窗里静止 3 秒或者离开窗口就淡出,一动鼠标、滚一下、
/// 按一下就回来。判据是 Core 里旧窗口留下的那条规则(`LyricsWindowChromeIdle`):刚打开先露 3 秒,停在控件上、按着鼠标、
/// 开着「旁白」时不收。
///
/// 只在设置打开、左栏的播放控制露着时挂上(`setEnabled`);关掉时全部露出来、监听撤掉。指针移动靠挂在整扇窗最外层框架上的
/// 跟踪区(标题栏那一条也算,红绿灯在里面),点按、滚动靠本地事件监听。`visible` 只在露 / 收翻转时报。
@MainActor
final class StagePaneIdleFade {
    /// 露 / 收翻转时叫(`animated` = 不是刚挂上 / 撤掉那一下)。
    var onChange: ((Bool, Bool) -> Void)?
    private(set) var visible = true
    private(set) var enabled = false
    private weak var window: NSWindow?
    private var state = LyricsWindowChromeIdle.State()
    private var held = false
    private var menuOpen = false
    private var checkWork: DispatchWorkItem?
    private var eventMonitor: Any?
    private var pointerArea: NSTrackingArea?
    private weak var pointerAreaView: NSView?
    private lazy var pointerOwner = IdlePointerOwner(fade: self)

    deinit {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
    }

    func setEnabled(_ on: Bool, window: NSWindow?) {
        guard on != enabled || window !== self.window else { return }
        enabled = on
        if on, let window {
            attach(window)
            reveal()
        } else {
            detach()
            set(visible: true, animated: false)
        }
    }

    private func attach(_ window: NSWindow) {
        self.window = window
        if eventMonitor == nil {
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [
                .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp,
                .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel,
            ]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, event.window === self.window else { return }
                    self.activity()
                }
                return event
            }
        }
        if let pointerArea { pointerAreaView?.removeTrackingArea(pointerArea) }
        guard let frameView = window.contentView?.superview ?? window.contentView else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: pointerOwner)
        frameView.addTrackingArea(area)
        pointerArea = area
        pointerAreaView = frameView
        state.pointerInside = window.frame.contains(NSEvent.mouseLocation)
    }

    private func detach() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        if let pointerArea { pointerAreaView?.removeTrackingArea(pointerArea) }
        pointerArea = nil
        pointerAreaView = nil
        checkWork?.cancel()
        checkWork = nil
        state = LyricsWindowChromeIdle.State()
        held = false
    }

    /// 窗口上屏、设置刚打开:先露 `idleSeconds`,让人看见有哪些按钮。
    func reveal() {
        guard enabled else { return }
        state.revealUntil = Date().addingTimeInterval(LyricsWindowChromeIdle.idleSeconds)
        evaluate()
    }

    func pointer(inside: Bool) {
        guard enabled else { return }
        // 报「离开」时指针其实还在这扇窗的范围里(窗口边缘的阴影区、跟踪区所在的视图换了),不算离开。
        if !inside, let window, window.isVisible, window.frame.contains(NSEvent.mouseLocation) { return }
        state.pointerInside = inside
        if inside { state.lastActivity = Date() }
        evaluate()
    }

    /// 指针在窗里动了、滚了、按了。
    func activity() {
        guard enabled else { return }
        state.pointerInside = true
        state.lastActivity = Date()
        guard !visible || checkWork == nil else { return }
        evaluate()
    }

    /// 指针停在某颗控件上(停着不收)。
    func setHeld(_ on: Bool) {
        guard held != on else { return }
        held = on
        if !on { state.lastActivity = Date() }
        evaluate()
    }

    /// 「⋯」菜单 / 右键菜单开着(开着不收)。
    func setMenuOpen(_ open: Bool) {
        guard menuOpen != open else { return }
        menuOpen = open
        if !open { state.lastActivity = Date() }
        evaluate()
    }

    private func evaluate() {
        guard enabled else { return }
        let now = Date()
        state.held = held || menuOpen
        state.mouseDown = NSEvent.pressedMouseButtons != 0
        state.voiceOver = NSWorkspace.shared.isVoiceOverEnabled
        set(visible: LyricsWindowChromeIdle.isVisible(state, now: now), animated: true)
        checkWork?.cancel()
        checkWork = nil
        guard let deadline = LyricsWindowChromeIdle.nextCheck(state, now: now) else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.checkWork = nil
                self?.evaluate()
            }
        }
        checkWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, deadline.timeIntervalSince(now)), execute: work)
    }

    private func set(visible show: Bool, animated: Bool) {
        guard show != visible else { return }
        visible = show
        onChange?(show, animated)
    }

    var debugState: [String: Any] {
        ["enabled": enabled, "visible": visible, "pointerInside": state.pointerInside, "held": held || menuOpen,
         "checkScheduled": checkWork != nil]
    }
}

/// 跟踪区的接收者:把进出、移动转给 `StagePaneIdleFade`。
private final class IdlePointerOwner: NSResponder {
    weak var fade: StagePaneIdleFade?

    init(fade: StagePaneIdleFade) {
        self.fade = fade
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func mouseEntered(with event: NSEvent) { MainActor.assumeIsolated { fade?.pointer(inside: true) } }
    override func mouseExited(with event: NSEvent) { MainActor.assumeIsolated { fade?.pointer(inside: false) } }
    override func mouseMoved(with event: NSEvent) { MainActor.assumeIsolated { fade?.activity() } }
}
