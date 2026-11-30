import AppKit
import LyrimuseCore

/// 新悬浮歌词的面板:透明、置顶、跨桌面(含全屏 App 那一页),没有卡片。标识 `lyrics-stage-overlay`。
///
/// 尺寸只跟屏幕、字号、最大宽度走(`StageOverlayGeometry.panelSize`),**不跟内容走**:换句、长句、译文开合都在面板里面
/// 排,窗口不改大小,内容不会因为窗口变高而跳一下。位置由 `FloatingLyricsController` 定;调试入口(`debug/stage-overlay`)
/// 自己开出来的那扇用 `placeAtDefault()` 摆在主屏下方正中。
///
/// 平时整扇点穿(`ignoresMouseEvents`)。解锁时控制器看指针压在字上才临时收回点穿,按下、拖动、松开从 `sendEvent` 截下来交给
/// 控制器(拖动、吸附)。
@MainActor
final class LyricsStageOverlayPanel: NSPanel {
    static let identifierName = "lyrics-stage-overlay"
    let host: StageHostView
    private(set) var params: StageSurfaceParameters
    /// 鼠标按下 / 拖动 / 松开(只在收回点穿时会来)。返回 true = 已处理。
    var onMouse: ((NSEvent) -> Bool)?

    init(params: StageSurfaceParameters) {
        self.params = params
        host = StageHostView(kind: .overlay, params: params)
        super.init(contentRect: CGRect(x: 0, y: 0, width: 900, height: 300),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        identifier = NSUserInterfaceItemIdentifier(Self.identifierName)
        title = "Lyrics Stage Overlay"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 900, height: 300))
        container.wantsLayer = true
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        contentView = container
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp, .mouseMoved:
            if onMouse?(event) == true { return }
        default:
            break
        }
        super.sendEvent(event)
    }

    func setParameters(_ p: StageSurfaceParameters) {
        params = p
        host.setParameters(p)
    }

    /// 字号(点):参数里固定字号优先。
    var fontSize: CGFloat { CGFloat(params.fontSize(columnWidth: Double(frame.width))) }

    /// 在这块屏的可见区里该多大。
    func panelSize(visible: CGRect) -> CGSize {
        let style = params.overlay
        return StageOverlayGeometry.panelSize(visible: visible, fontSize: CGFloat(params.fontSize(columnWidth: Double(visible.width))),
                                              maxWidthFraction: style.maxWidthFraction, paddingEm: style.padding,
                                              capacityEm: style.capacityEm, maxHeightFraction: style.maxHeightFraction)
    }

    /// 内容边到面板边的距离:底边是阴影留白,顶边贴顶排时再加上一句退场的余量。
    func insets(fontSize: CGFloat) -> (bottom: CGFloat, top: CGFloat) {
        let padding = CGFloat(params.overlay.padding) * fontSize
        return (padding, padding + fontSize * 1.1)
    }

    /// 按位置摆到这块屏上(内容锚定的边落在存的位置)。
    func place(_ placement: StageOverlayPlacement, visible: CGRect) {
        let size = panelSize(visible: visible)
        let font = CGFloat(params.fontSize(columnWidth: Double(visible.width)))
        let inset = insets(fontSize: font)
        let target = StageOverlayGeometry.panelFrame(for: placement, visible: visible, size: size, bottomInset: inset.bottom,
                                                     topInset: inset.top,
                                                     defaultBottomFraction: params.overlay.bottomOffsetFraction)
        host.overlayScene?.anchor = placement.anchorsTop ? .top : .bottom
        if target != frame { setFrame(target, display: false) }
    }

    /// 调试入口用:主屏(或这扇窗所在的屏)下方正中、默认高度。
    func placeAtDefault() {
        guard let screen = screen ?? NSScreen.main else { return }
        place(.defaultPlacement(bottomFraction: params.overlay.bottomOffsetFraction), visible: screen.visibleFrame)
    }

    /// 内容此刻占的框(屏幕坐标);没有内容时 nil。
    var contentFrameOnScreen: CGRect? {
        guard let b = host.overlayScene?.contentBounds, !b.isNull, b.width > 0 else { return nil }
        let f = frame
        return CGRect(x: f.minX + b.minX, y: f.maxY - b.maxY, width: b.width, height: b.height)
    }

    /// 「随背景自动调整」:取样器(`FloatingLyricsBackdropSampler`)把背后那一块的亮度网格交给这里,场景按字占的地方算读数、
    /// 定阴影倍数,缓过去。
    func applyBackdropGrid(_ grid: StageBackdropGrid?) {
        host.overlayScene?.setBackdropGrid(grid)
        host.wake()
    }

    /// 直接给一个读数(调试入口的假读数);nil = 撤掉,缓回固定强度。
    func applyBackdropReading(_ reading: StageReadability.BackdropReading?) {
        host.overlayScene?.applyBackdropReading(reading)
        host.wake()
    }

    /// 停止取样:丢掉网格;`neutral` 时缓回固定强度,不然留着最后的强度。
    func releaseBackdrop(neutral: Bool) {
        host.overlayScene?.releaseBackdrop(neutral: neutral)
        host.wake()
    }

    func stageSnapshot() -> CGImage? {
        guard let source = host.source else { return nil }
        return StageOffscreen.renderOverlay(document: source.document, timeMs: host.clock.smoothedMs + host.currentCorrectionMs,
                                            width: host.bounds.width, scale: backingScaleFactor,
                                            params: host.overlayScene?.params ?? .overlaySurface, background: nil,
                                            height: host.bounds.height,
                                            anchor: host.overlayScene?.anchor ?? .bottom).image
    }
}
