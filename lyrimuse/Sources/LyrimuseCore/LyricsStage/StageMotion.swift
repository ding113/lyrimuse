import CoreGraphics
import Foundation

/// 一个字形(或整词)此刻的姿态:位移(点,dy 负数向上)、放大、辉光不透明度。
public struct StageGlyphPose: Equatable, Sendable {
    public var dx: CGFloat
    public var dy: CGFloat
    public var scale: CGFloat
    public var glow: Double

    public init(dx: CGFloat = 0, dy: CGFloat = 0, scale: CGFloat = 1, glow: Double = 0) {
        self.dx = dx
        self.dy = dy
        self.scale = scale
        self.glow = glow
    }

    public static let rest = StageGlyphPose()
}

/// 抬升、逐字上浮、长音强调、辉光的参数(Apple 的 `syllableLift`、`emphasizingScaleRange`、`glowRadius` / `glowRange`)。
public struct StageMotionParameters: Codable, Equatable, Sendable {
    /// 抬升幅度(em)。
    public var syllableLift: Double = 0.06
    /// 抬升弹簧(整词和 CJK 逐字都用)。
    public var liftSpring: StageSpringParameters = .lift
    /// 长音强调:最大放大比例(1 + 这个 × 强度 × 包络)。
    public var emphasizingScaleRange: Double = 0.1
    /// 长音强调额外上浮(em)。
    public var emphasisExtraLiftEm: Double = 0.04
    /// 长音强调横向散开(em/字)。
    public var emphasisSpreadEm: Double = 0.05
    /// 长音强调时字的慢抬升占普通抬升的比例。
    public var emphasisRiseFraction: Double = 0.92
    /// 辉光最大强度(g = glowRange × clamp((d − 1) / 0.5, 0, 1))。
    public var glowRange: Double = 0.45
    /// 辉光的模糊半径(em,CSS text-shadow 的半径;高斯 σ 取一半)。
    public var glowRadius: Double = 0.3
    /// 辉光关键帧(进度, 相对强度)。
    public var glowKeyframes: [[Double]] = [[0, 0], [0.15, 0.8], [0.3, 1], [0.6, 0.3], [1, 0]]

    public init() {}
}

public enum StageMotion {
    /// 整词抬升:开唱起按抬升弹簧从 0 弹到满,唱完保持。返回 dy(点,负数向上)。
    public static func wordLift(at t: Double, startMs: Double, fontSize: CGFloat, _ p: StageMotionParameters) -> CGFloat {
        let progress = StageSpringMath.stepProgress((t - startMs) / 1000, p.liftSpring)
        return -CGFloat(p.syllableLift) * fontSize * CGFloat(progress)
    }

    /// 长音强调的强度 e = clamp(d − 1, 0, 1)(d 是词时长,秒)。
    public static func emphasisStrength(durationSeconds d: Double) -> Double {
        min(1, max(0, d - 1))
    }

    /// 辉光强度 g = glowRange × clamp((d − 1) / 0.5, 0, 1)。
    public static func glowStrength(durationSeconds d: Double, _ p: StageMotionParameters) -> Double {
        p.glowRange * min(1, max(0, (d - 1) / 0.5))
    }

    /// 长音强调里第 `ordinal` 个字此刻的姿态(am-lyrics / YouLy+ 的公式):
    /// hold = 2d/n,response = min(3, d);rise(τ) = 临界阻尼进度;包络 = rise(τ) × (1 − rise(τ − hold));
    /// 放大 1 + range·e·包络,额外上浮 −extra·e·包络,横向散开 (i − (n−1)/2)·spread·e·包络,
    /// 字本身慢慢抬到普通抬升的 92%;辉光按关键帧走 hold + 2·response 那么久。
    public static func emphasisGlyph(at t: Double, glyphStartMs: Double, ordinal: Int, word: StageWordMotion,
                                     fontSize: CGFloat, _ p: StageMotionParameters) -> StageGlyphPose {
        let d = word.durationSeconds
        let n = max(1, word.glyphCount)
        let tau = (t - glyphStartMs) / 1000
        guard tau > 0 else { return .rest }
        let hold = 2 * d / Double(n)
        let response = min(3, d)
        let rise = StageSpringMath.criticalProgress(tau, response: response)
        let envelope = rise * (1 - StageSpringMath.criticalProgress(tau - hold, response: response))
        let e = emphasisStrength(durationSeconds: d)
        let em = Double(fontSize)
        let spread = (Double(ordinal) - Double(n - 1) / 2) * p.emphasisSpreadEm * e * envelope * em
        let baseLift = p.emphasisRiseFraction * p.syllableLift * rise * em
        let extraLift = p.emphasisExtraLiftEm * e * envelope * em
        let spanDuration = hold + 2 * response
        let frames = p.glowKeyframes.compactMap { $0.count >= 2 ? ($0[0], $0[1]) : nil }
        let glow = glowStrength(durationSeconds: d, p) * StageEasing.keyframes(frames, at: tau / max(0.001, spanDuration))
        return StageGlyphPose(dx: CGFloat(spread), dy: CGFloat(-(baseLift + extraLift)),
                              scale: CGFloat(1 + p.emphasizingScaleRange * e * envelope), glow: glow)
    }

    /// CJK 逐字上浮:每个字一条抬升弹簧,从它自己的起点开始。
    public static func riseGlyph(at t: Double, glyphStartMs: Double, fontSize: CGFloat, _ p: StageMotionParameters) -> CGFloat {
        wordLift(at: t, startMs: glyphStartMs, fontSize: fontSize, p)
    }
}

/// 间奏点(Apple 的 `instrumentalBreak*`):三颗点逐颗点亮、整组呼吸,退场先胀后缩。纯函数。
public struct StageInterludeParameters: Codable, Equatable, Sendable {
    public var instrumentalBreakCountdownDotCount: Int = 3
    /// 点径(em)。
    public var instrumentalBreakDotLength: Double = 0.32
    /// 点距(em)。
    public var instrumentalBreakDotMargin: Double = 0.24
    /// 整个间奏点行的高度(em)。
    public var instrumentalBreakViewHeight: Double = 1.1
    /// 入场:淡入、放大的时长(毫秒),放大从这个比例开始(easeOutExpo)。
    public var enterFadeMs: Double = 160
    public var enterScaleMs: Double = 400
    public var enterScaleFrom: Double = 0.6
    /// 呼吸:最小、最大缩放和半周期(毫秒)。
    public var breathMin: Double = 0.85
    public var breathMax: Double = 1.12
    public var breathHalfPeriodMs: Double = 4000
    /// 点亮:从这个不透明度亮到 1。
    public var dimAlpha: Double = 0.25
    /// 退场:先胀到 `exitPeak`(毫秒 `exitGrowMs`),再缩到 `exitEnd`(`exitShrinkMs`),同时淡出。
    public var exitGrowMs: Double = 750
    public var exitShrinkMs: Double = 250
    public var exitPeak: Double = 1.25
    public var exitEnd: Double = 0.4
    /// 行高:出现后这么久展开到满,结束前这么久开始收起。
    public var expandMs: Double = 400
    public var collapseMs: Double = 500

    public init() {}
}

public struct StageInterludePose: Equatable, Sendable {
    /// 整组的不透明度、缩放。
    public var opacity: Double
    public var scale: Double
    /// 每颗点的亮度(0…1)。
    public var dots: [Double]
    /// 行高占满高的比例(0…1),下面的行跟着让位。
    public var heightFraction: Double

    public static let hidden = StageInterludePose(opacity: 0, scale: 1, dots: [], heightFraction: 0)
}

extension StageInterlude {
    /// t 时刻的样子。显示区间外是 `hidden`。
    public func pose(at t: Double, _ p: StageInterludeParameters) -> StageInterludePose {
        let start = Double(visibleStartMs), end = Double(endMs)
        guard t >= start, t < end else { return .hidden }
        let exitTotal = p.exitGrowMs + p.exitShrinkMs
        let exitStart = max(start, end - exitTotal)
        let local = t - start
        var opacity = StageEasing.clamp01(local / max(1, p.enterFadeMs))
        let enter = p.enterScaleFrom + (1 - p.enterScaleFrom) * StageEasing.easeOutExpo(local / max(1, p.enterScaleMs))
        let mid = (p.breathMin + p.breathMax) / 2
        let amp = (p.breathMax - p.breathMin) / 2
        // 相位对齐到退场时刻:退场开始时正好呼到最大,接着胀开不跳。
        let breath = mid + amp * cos(Double.pi * (exitStart - t) / max(1, p.breathHalfPeriodMs))
        var scale = enter * breath
        let count = max(1, p.instrumentalBreakCountdownDotCount)
        let lightSpan = max(1, exitStart - start)
        var dots: [Double] = []
        for k in 0..<count {
            let a = start + lightSpan * Double(k) / Double(count)
            let b = start + lightSpan * Double(k + 1) / Double(count)
            let f = StageEasing.smoothstep((t - a) / max(1, b - a))
            dots.append(p.dimAlpha + (1 - p.dimAlpha) * f)
        }
        if t >= exitStart {
            let e = t - exitStart
            if e < p.exitGrowMs {
                let u = StageEasing.cubicBezier(0.14, 0.06, 0.25, 1, e / max(1, p.exitGrowMs))
                scale = breath + (p.exitPeak - breath) * u
            } else {
                let u = StageEasing.cubicBezier(0.29, 0.03, 1, 0.38, (e - p.exitGrowMs) / max(1, p.exitShrinkMs))
                scale = p.exitPeak + (p.exitEnd - p.exitPeak) * u
                opacity *= 1 - u
            }
            dots = dots.map { _ in 1 }
        }
        var height = StageEasing.easeOutExpo(local / max(1, p.expandMs))
        let collapseStart = end - p.collapseMs
        if t > collapseStart {
            height *= 1 - StageEasing.smoothstep((t - collapseStart) / max(1, p.collapseMs))
        }
        return StageInterludePose(opacity: opacity, scale: scale, dots: dots, heightFraction: height)
    }
}
