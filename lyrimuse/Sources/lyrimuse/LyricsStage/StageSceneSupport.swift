import AppKit
import LyrimuseCore
import os
import QuartzCore

/// 按时长和曲线走的过渡(背景人声展开 650ms、收起 450ms 这类有固定时长的)。目标中途改了从当前值重新起。
struct StageTween: Equatable {
    private(set) var from: Double
    private(set) var to: Double
    private var start: CFTimeInterval = 0
    private var duration: Double = 0

    init(_ value: Double) {
        from = value
        to = value
    }

    mutating func set(_ target: Double, now: CFTimeInterval, duration: Double) {
        guard target != to else { return }
        from = value(now)
        to = target
        start = now
        self.duration = max(0.001, duration)
    }

    mutating func snap(_ v: Double) {
        from = v
        to = v
        duration = 0
    }

    /// cubic-bezier(0.22, 1, 0.36, 1),am-lyrics 背景人声展开收起用的曲线。
    func value(_ now: CFTimeInterval) -> Double {
        guard duration > 0 else { return to }
        let p = (now - start) / duration
        if p >= 1 { return to }
        return from + (to - from) * StageEasing.cubicBezier(0.22, 1, 0.36, 1, p)
    }

    func isSettled(_ now: CFTimeInterval) -> Bool { duration == 0 || now - start >= duration }
}

/// 一行的高度(随背景人声展开、延续、译文显示变化):跟 `StageLineNode.layoutBlocks` 同一个算法,没有建图层的行也能算。
enum StageLineMetrics {
    static func height(_ layouts: StageLineLayouts, backgroundExpansion: Double, carryHeight: CGFloat?, carryExpansion: Double,
                       secondaryVisibility: Double, params: StageSurfaceParameters) -> CGFloat {
        let font = layouts.fontSize
        let gap = CGFloat(params.backgroundVocalsTopSpacing) * font
        var h = layouts.main.height
        if let bg = layouts.background {
            let e = CGFloat(min(1, max(0, backgroundExpansion)))
            h += (bg.height + gap) * e
        }
        if let carryHeight {
            let e = CGFloat(min(1, max(0, carryExpansion)))
            h += (carryHeight + gap) * e
        }
        let v = CGFloat(min(1, max(0, secondaryVisibility)))
        for p in [layouts.transliteration, layouts.translation].compactMap({ $0 }) {
            h += (CGFloat(params.translationSpacing) * font + p.height) * v
        }
        return max(1, h)
    }
}

/// 行素材的仓库:后台建、主线程取。换文档、换宽度、换比例时整体作废(代数加一,迟到的结果丢掉)。
@MainActor
final class StageAssetStore {
    private static let queue = DispatchQueue(label: "me.yudaotor.lyrimuse.stage-assets", qos: .userInitiated, attributes: .concurrent)
    private static let logger = Logger(subsystem: "io.github.ding113.cantilena", category: "lyrics-stage")
    private(set) var context: StageAssetBuilder.Context?
    private var generation = 0
    private var ready: [Int: StageLineAssets] = [:]
    private var pending: Set<Int> = []
    /// 离屏渲染用:当场建,不走后台。
    var synchronous = false
    /// 后台建好一行时叫一声(主线程)。
    var onReady: (() -> Void)?

    func reset(_ context: StageAssetBuilder.Context?) {
        self.context = context
        generation += 1
        ready.removeAll()
        pending.removeAll()
    }

    func assets(_ i: Int) -> StageLineAssets? { ready[i] }

    /// 要这些行;没建的排进后台(或当场建)。
    func request(_ indices: [Int], layouts: [StageLineLayouts]) {
        guard let context else { return }
        let missing = indices.filter { ready[$0] == nil && !pending.contains($0) && context.document.lines.indices.contains($0) }
        guard !missing.isEmpty else { return }
        if synchronous {
            for i in missing { ready[i] = StageAssetBuilder.build(line: i, context, layouts: layouts.indices.contains(i) ? layouts[i] : nil) }
            return
        }
        let gen = generation
        for i in missing {
            pending.insert(i)
            let given = layouts.indices.contains(i) ? layouts[i] : nil
            Self.queue.async { [weak self] in
                let started = CACurrentMediaTime()
                let assets = StageAssetBuilder.build(line: i, context, layouts: given)
                let took = CACurrentMediaTime() - started
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.generation == gen else { return }
                        self.pending.remove(i)
                        self.ready[i] = assets
                        if took > 0.05 {
                            Self.logger.notice("lyrics-stage: built line \(i, privacy: .public) in \(Int(took * 1000), privacy: .public)ms")
                        }
                        self.onReady?()
                    }
                }
            }
        }
    }

    /// 只留这些行的素材,其余释放(省内存)。
    func retain(only keep: Set<Int>) {
        for key in ready.keys where !keep.contains(key) { ready.removeValue(forKey: key) }
    }

    var isIdle: Bool { pending.isEmpty }
}

/// 间奏点:三颗圆点,整组缩放、透明度,每颗点自己的亮度。
@MainActor
final class StageInterludeNode {
    let layer = stageLayer()
    private var dots: [CALayer] = []
    private let diameter: CGFloat
    private let margin: CGFloat

    init(fontSize: CGFloat, params: StageInterludeParameters, color: CGColor) {
        diameter = CGFloat(params.instrumentalBreakDotLength) * fontSize
        margin = CGFloat(params.instrumentalBreakDotMargin) * fontSize
        let count = max(1, params.instrumentalBreakCountdownDotCount)
        let width = CGFloat(count) * diameter + CGFloat(count - 1) * margin
        layer.bounds = CGRect(x: 0, y: 0, width: width, height: diameter)
        for i in 0..<count {
            let dot = stageLayer()
            dot.frame = CGRect(x: CGFloat(i) * (diameter + margin), y: 0, width: diameter, height: diameter)
            dot.cornerRadius = diameter / 2
            dot.backgroundColor = color
            layer.addSublayer(dot)
            dots.append(dot)
        }
    }

    var width: CGFloat { layer.bounds.width }

    /// 摆到行框 (x, y, 行高) 里竖直居中,按姿态写缩放、透明度、各点亮度。
    func apply(_ pose: StageInterludePose, rowX x: CGFloat, rowY y: CGFloat, rowHeight: CGFloat, anchorRight: Bool) {
        layer.anchorPoint = CGPoint(x: anchorRight ? 1 : 0, y: 0.5)
        layer.position = CGPoint(x: x, y: y + rowHeight / 2)
        let s = CGFloat(pose.scale)
        layer.transform = CATransform3DMakeScale(s, s, 1)
        layer.opacity = Float(pose.opacity)
        layer.isHidden = pose.opacity < 0.001
        for (i, dot) in dots.enumerated() {
            dot.opacity = Float(i < pose.dots.count ? pose.dots[i] : 0)
        }
    }
}

/// 颜色:"#RRGGBB" → CGColor。认不出时用白色。
enum StageColor {
    /// 阴影颜色:"auto" = 跟文字反着来(浅色字垫深色阴影,深色字垫浅色光晕)。
    static func shadow(_ spec: String, textColor: String) -> CGColor {
        guard spec.lowercased() == "auto" else { return parse(spec) }
        let text = parse(textColor)
        let c = text.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components ?? [1, 1, 1]
        let luma = c.count >= 3 ? 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] : c[0]
        return luma > 0.5 ? CGColor(gray: 0, alpha: 1) : CGColor(gray: 1, alpha: 1)
    }

    static func parse(_ hex: String, alpha: CGFloat = 1) -> CGColor {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return CGColor(gray: 1, alpha: alpha) }
        return CGColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: alpha)
    }
}
