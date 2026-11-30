import AppKit
import LyrimuseCore
import QuartzCore

/// 旧歌词窗口的封面背景(`AMBackdrop` 烘好的三份位图,交给 Core Animation 慢转),现在给网页歌词副屏
/// (`WebLyricsScreenRenderer`)用。几何同 `AMBackdrop.placement` / `drawFrame`:底色铺满,三份封面副本各是一个
/// 「自转层」,第三份外面再套一层跟第一份同步转的「公转层」(绕视图中心)。图层用 AppKit 默认的 y 轴向上坐标。
/// 歌词窗口本身的背景换成了 Metal(`StageBackdropView`)。
@MainActor
final class BackdropNSView: NSView {
    private static let spinKey = "lyrimuse.backdrop-spin"

    private let baseLayer = CALayer()
    /// 每份副本:公转层(没有父层的那几份不挂动画)⊃ 自转层。
    private var orbiters: [CALayer] = []
    private var spinners: [CALayer] = []
    private weak var appliedLayers: WindowBackgroundLayers?
    private var isAnimating = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        baseLayer.actions = Self.noActions
        layer?.addSublayer(baseLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private static let noActions: [String: CAAction] = [
        "position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "transform": NSNull(),
        "anchorPoint": NSNull(), "backgroundColor": NSNull(),
    ]

    func apply(layers: WindowBackgroundLayers, animating: Bool) {
        if appliedLayers !== layers {
            rebuild(layers)
        }
        setAnimating(animating)
    }

    private func rebuild(_ layers: WindowBackgroundLayers) {
        appliedLayers = layers
        orbiters.forEach { $0.removeFromSuperlayer() }
        orbiters = []
        spinners = []
        let m = layers.baked.meanColor
        baseLayer.backgroundColor = CGColor(srgbRed: m.r, green: m.g, blue: m.b, alpha: 1)
        let scale = window?.backingScaleFactor ?? 2
        for i in AMBackdrop.layers.indices {
            let orbiter = CALayer()
            orbiter.actions = Self.noActions
            let spinner = CALayer()
            spinner.actions = Self.noActions
            spinner.contents = i == 0 ? layers.baked.base : layers.baked.overlay
            spinner.contentsScale = scale
            spinner.contentsGravity = .resize
            orbiter.addSublayer(spinner)
            layer?.addSublayer(orbiter)
            orbiters.append(orbiter)
            spinners.append(spinner)
        }
        isAnimating = false
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func layout() {
        super.layout()
        guard let layers = appliedLayers else { return }
        let b = bounds
        let unit = max(b.width, b.height) / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        baseLayer.frame = b
        for (i, spinner) in spinners.enumerated() {
            let l = AMBackdrop.layers[i]
            let orbiter = orbiters[i]
            orbiter.bounds = CGRect(origin: .zero, size: b.size)
            orbiter.position = CGPoint(x: b.midX, y: b.midY)
            let half = (i == 0 ? layers.baked.baseHalfExtent : layers.baked.overlayHalfExtent) * unit
            spinner.bounds = CGRect(x: 0, y: 0, width: 2 * half, height: 2 * half)
            spinner.position = CGPoint(x: b.width / 2 + l.dx * unit, y: b.height / 2 + l.dy * unit)
            // 模型值 = 动画起点那一刻的姿态;定格时停在这里或暂停那一刻。
            if spinner.animation(forKey: Self.spinKey) == nil {
                spinner.transform = CATransform3DMakeRotation(AMBackdrop.spinAngle(layer: i, time: layers.startTime), 0, 0, 1)
                orbiter.transform = l.parent.map {
                    CATransform3DMakeRotation(AMBackdrop.spinAngle(layer: $0, time: layers.startTime), 0, 0, 1)
                } ?? CATransform3DIdentity
            }
        }
        CATransaction.commit()
    }

    /// 走 / 停。停 = 冻结在当下那一帧(speed 0 + timeOffset),再走时从那一帧接着转,不跳。
    private func setAnimating(_ on: Bool) {
        guard on != isAnimating || (on && spinners.first?.animation(forKey: Self.spinKey) == nil) else { return }
        isAnimating = on
        guard let layers = appliedLayers else { return }
        for (i, spinner) in spinners.enumerated() {
            let orbiter = orbiters[i]
            let parent = AMBackdrop.layers[i].parent
            if on {
                if spinner.animation(forKey: Self.spinKey) == nil {
                    spinner.add(Self.turn(period: AMBackdrop.layers[i].period, start: layers.startTime), forKey: Self.spinKey)
                    if let p = parent {
                        orbiter.add(Self.turn(period: AMBackdrop.layers[p].period, start: layers.startTime), forKey: Self.spinKey)
                    }
                }
                resume(spinner)
                if parent != nil { resume(orbiter) }
            } else {
                pause(spinner)
                if parent != nil { pause(orbiter) }
            }
        }
    }

    /// 整圈慢转。离散关键帧、别改回连续插值或靠 preferredFrameRateRange 降帧:见 07 章决策 172。
    private static func turn(period: Double, start: Double) -> CAKeyframeAnimation {
        let spin = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        spin.values = AMBackdrop.turnAngles(period: period, start: start)
        spin.calculationMode = .discrete
        spin.duration = period
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        return spin
    }

    private func pause(_ l: CALayer) {
        guard l.speed != 0 else { return }
        let t = l.convertTime(CACurrentMediaTime(), from: nil)
        l.speed = 0
        l.timeOffset = t
    }

    private func resume(_ l: CALayer) {
        guard l.speed == 0 else { return }
        let paused = l.timeOffset
        l.speed = 1
        l.timeOffset = 0
        l.beginTime = 0
        l.beginTime = l.convertTime(CACurrentMediaTime(), from: nil) - paused
    }
}
