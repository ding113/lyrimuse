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
///
/// 长音强调照原版 Lyrimuse 对着 macOS「音乐」正在播放界面实测拟合的四条曲线(`LyricsWordEmphasis`,16 审计第 18 条):
/// - 放大:峰值 = min(`emphasizingScaleRange`, `emphasisScaleBase` + `emphasisScalePerSecond` × 词长秒数),
///   按字形自己的窗口进度 x:前 55% 升到峰值(smoothstep),70% 之后回落,窗口末归 1;
/// - 额外上浮:sin(π·x) × `emphasisExtraLiftScale` × `syllableLift`;
/// - 辉光:`glowRange` × smoothstep(5%→80%) × (1 − smoothstep(85%→100%)),到窗口末归零,不拖到词后;
/// - 逐字形错开:第 i 个字形晚 i 步起动,一步 = 词长 × min(12.5%, 50% ÷ (字形数 − 1)),每个字形窗口一样长,最后一个
///   在词尾收完(步长和窗口在排版时算好,见 `StageLayoutEngine`)。
/// 放大绕整词的中心(横向)和折行框的竖直中线放大,不另加横向散开:散开就是「绕词中心放大」时字形该有的外移
/// (repos/binimum__am-lyrics.md 的手算核对)。
public struct StageMotionParameters: Codable, Equatable, Sendable {
    /// 抬升幅度(em)。原版拟合 0.06em。
    public var syllableLift: Double = 0.06
    /// 抬升弹簧(整词和 CJK 逐字都用;长音强调的字形也按它从自己的窗口起点浮起)。m1 k14 c7 与原版拟合的 ω3.65 / ζ0.9
    /// 差不到 3%。
    public var liftSpring: StageSpringParameters = .lift
    /// 长音强调放大峰值的上限(原版 7%)。峰值 = min(这个, `emphasisScaleBase` + `emphasisScalePerSecond` × 秒)。
    public var emphasizingScaleRange: Double = 0.07
    public var emphasisScaleBase: Double = 0.02
    public var emphasisScalePerSecond: Double = 0.011
    /// 放大升到峰值的窗口进度、开始回落的窗口进度(原版 0.55、0.7)。
    public var emphasisScaleRiseEnd: Double = 0.55
    public var emphasisScaleFallStart: Double = 0.7
    /// 额外上浮 = sin(π·进度) × 这个 × `syllableLift`(原版 1:再抬一个普通抬升的高度)。
    public var emphasisExtraLiftScale: Double = 1
    /// 辉光最大强度(原版 0.55)和曲线:从 `glowRiseStart` 起亮,`glowPeakAt` 最亮,`glowFadeStart` 起淡掉,窗口末归零。
    public var glowRange: Double = 0.55
    public var glowRiseStart: Double = 0.05
    public var glowPeakAt: Double = 0.8
    public var glowFadeStart: Double = 0.85
    /// 辉光的模糊半径(em;高斯 σ 取一半)。原版 0.12em(`LyricsLayerListText.glow`,σ = 字号 × 0.06)。
    public var glowRadius: Double = 0.12
    /// 逐字形错开:一步 = 词长 × min(`emphasisGlyphStaggerMax`, `emphasisGlyphStaggerSpan` ÷ (字形数 − 1))。
    public var emphasisGlyphStaggerMax: Double = 0.125
    public var emphasisGlyphStaggerSpan: Double = 0.5
    /// 放大的竖直支点:折行框高度的这个比例处(原版 0.5:字形元素框的竖直中心)。横向支点是整词中心。
    public var emphasisScaleAnchorY: Double = 0.5

    public init() {}

    /// 一个时长 `seconds` 的词的放大峰值(比例,0.031 = +3.1%)。
    public func emphasisPeak(durationSeconds seconds: Double) -> Double {
        max(0, min(emphasizingScaleRange, emphasisScaleBase + emphasisScalePerSecond * max(0, seconds)))
    }
}

public enum StageMotion {
    /// 整词抬升:开唱起按抬升弹簧从 0 弹到满,唱完保持。返回 dy(点,负数向上)。
    public static func wordLift(at t: Double, startMs: Double, fontSize: CGFloat, _ p: StageMotionParameters) -> CGFloat {
        let progress = StageSpringMath.stepProgress((t - startMs) / 1000, p.liftSpring)
        return -CGFloat(p.syllableLift) * fontSize * CGFloat(progress)
    }

    /// `smoothstep(a, b, x)`:x 从 a 到 b 平滑地从 0 走到 1(a ≥ b 时按阶跃)。
    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        guard b > a else { return x >= b ? 1 : 0 }
        return StageEasing.smoothstep((x - a) / (b - a))
    }

    /// 长音强调里一个字形此刻的姿态(原版拟合的四条曲线,见 `StageMotionParameters`)。`windowStartMs` / `windowLengthMs`
    /// 是这个字形的窗口(排版时按逐字形错开算好)。字形从窗口起点按抬升弹簧浮起、唱完保持;放大、额外上浮、辉光只在窗口里有,
    /// 窗口末全部归位。dx 恒为 0:横向的外移由「绕整词中心放大」给(场景把字形图层的支点放在词中心)。
    public static func emphasisGlyph(at t: Double, windowStartMs: Double, windowLengthMs: Double, word: StageWordMotion,
                                     fontSize: CGFloat, _ p: StageMotionParameters) -> StageGlyphPose {
        let elapsed = t - windowStartMs
        guard elapsed > 0 else { return .rest }
        let em = Double(fontSize)
        let baseLift = p.syllableLift * em * StageSpringMath.stepProgress(elapsed / 1000, p.liftSpring)
        let length = max(1, windowLengthMs)
        let x = elapsed / length
        guard x < 1 else { return StageGlyphPose(dy: CGFloat(-baseLift)) }
        let peak = p.emphasisPeak(durationSeconds: word.durationSeconds)
        let scale = 1 + peak * smoothstep(0, p.emphasisScaleRiseEnd, x) * (1 - smoothstep(p.emphasisScaleFallStart, 1, x))
        let glow = p.glowRange * smoothstep(p.glowRiseStart, p.glowPeakAt, x) * (1 - smoothstep(p.glowFadeStart, 1, x))
        let extraLift = sin(Double.pi * x) * p.emphasisExtraLiftScale * p.syllableLift * em
        return StageGlyphPose(dx: 0, dy: CGFloat(-(baseLift + extraLift)), scale: CGFloat(scale), glow: max(0, glow))
    }

    /// 逐字形错开:一个 `durationMs` 长、`count` 个字形的词,第 `index` 个字形的窗口(起点相对词首的毫秒、窗口长)。
    /// 一步 = 词长 × min(staggerMax, staggerSpan ÷ (count − 1)),每个字形窗口一样长,最后一个字形正好在词尾收完
    /// (原版 `LyricsWordEmphasis.glyphWindow`)。
    public static func emphasisGlyphWindow(index: Int, count: Int, durationMs: Double, staggerMax: Double, staggerSpan: Double)
        -> (offsetMs: Double, lengthMs: Double) {
        let steps = Double(max(0, count - 1))
        let step = steps > 0 ? max(0, durationMs) * max(0, min(staggerMax, staggerSpan / steps)) : 0
        let position = Double(min(max(0, index), max(0, count - 1)))
        return (position * step, max(1, durationMs - step * steps))
    }

    /// CJK 逐字上浮:每个字一条抬升弹簧,从它自己的起点开始。
    public static func riseGlyph(at t: Double, glyphStartMs: Double, fontSize: CGFloat, _ p: StageMotionParameters) -> CGFloat {
        wordLift(at: t, startMs: glyphStartMs, fontSize: fontSize, p)
    }
}

/// 间奏点(Apple 的 `instrumentalBreak*`):三颗点按间奏进度逐颗点亮、整组呼吸。纯函数。
///
/// 样子照原版对着「音乐」歌词页同窗口录屏拟合的那一套(`GapDotsCurve` 的 `window*`,16 审计第 32 条):那一排高 0.5em;
/// 还没轮到的点约 12% 的白;出现时只淡入(0.45s easeOut,Apple 出现时没有放大那一下),大小从 1.19 用 1.5s 长到 1.35;
/// 之后在 1 到 1.35 之间呼吸,周期 8s(从顶上缓缓缩到 1 再涨回);离收起 1s 起涨回 1.35 停在顶上;收起时 0.45s 缩到 0.4
/// 并淡出。什么时候出现、什么时候收起归时间线(`StageInterlude` 的区间),这里只管每个时刻画成什么样。
public struct StageInterludeParameters: Codable, Equatable, Sendable {
    public var instrumentalBreakCountdownDotCount: Int = 3
    /// 点径(em)。原版拟合 0.32。
    public var instrumentalBreakDotLength: Double = 0.32
    /// 点距(em)。原版拟合 0.23。
    public var instrumentalBreakDotMargin: Double = 0.23
    /// 整个间奏点行的高度(em)。原版 0.5。
    public var instrumentalBreakViewHeight: Double = 0.5
    /// 入场淡入的时长(毫秒,easeOut)。原版 450。
    public var enterFadeMs: Double = 450
    /// 出现时的大小和长到 `breathMax` 用的时长(毫秒,先快后慢)。原版 1.19、1500。
    public var enterScaleFrom: Double = 1.19
    public var enterScaleMs: Double = 1500
    /// 呼吸:最小、最大倍率和半周期(毫秒)。原版 1…1.35、周期 8s(从顶上起,半周期时到 1)。
    public var breathMin: Double = 1
    public var breathMax: Double = 1.35
    public var breathHalfPeriodMs: Double = 4000
    /// 收起前这么久起涨回 `breathMax`,在这一段的 `swellReach` 处到位(原版 1000ms、0.85)。
    public var swellMs: Double = 1000
    public var swellReach: Double = 0.85
    /// 还没轮到的点的亮度,点亮后亮到 1(原版 0.12,按进度线性逐颗点亮)。
    public var dimAlpha: Double = 0.12
    /// 收起:最后这么久缩到 `exitEnd` 并淡出(easeOut)。原版 450ms、0.4。
    public var exitShrinkMs: Double = 450
    public var exitEnd: Double = 0.4
    /// 行高:出现后这么久展开到满;收起(交出锚)起这么久收拢(下面的行跟着让位)。
    public var expandMs: Double = 400
    public var collapseMs: Double = 500

    public init() {}
}

public struct StageInterludePose: Equatable, Sendable {
    /// 整组的不透明度、缩放(窗口的点各自绕中心按这个倍率放大、点距不变;悬浮窗整组缩放)。
    public var opacity: Double
    public var scale: Double
    /// 每颗点的亮度(0…1)。
    public var dots: [Double]
    /// 行高占满高的比例(0…1),下面的行跟着让位。
    public var heightFraction: Double

    public static let hidden = StageInterludePose(opacity: 0, scale: 1, dots: [], heightFraction: 0)
}

extension StageInterlude {
    /// t 时刻的样子。显示区间 [visibleStartMs, endMs) 外是 `hidden`。时间点归时间线(17-am-parity-timing.md):点在
    /// [visibleStartMs, handoffMs) 占着锚和一排,`handoffMs` 起收起(缩到 `exitEnd` 并淡出,`exitShrinkMs`),行高同时收拢;
    /// 没有单独的交锚时刻(handoffMs == endMs)时,收起放在显示区间的最后 `exitShrinkMs`。点亮进度按 [出现, 收起) 算,
    /// 收起前 `swellMs` 起涨回 `breathMax`。
    public func pose(at t: Double, _ p: StageInterludeParameters) -> StageInterludePose {
        let start = Double(visibleStartMs), end = Double(endMs)
        guard t >= start, t < end else { return .hidden }
        let local = t - start
        let exitStart = Double(handoffMs) < end ? max(start, Double(handoffMs)) : max(start, end - p.exitShrinkMs)
        let span = max(1, exitStart - start)
        // 入场:只淡入(easeOut,同 CA 的 easeOut 曲线)。
        var opacity = StageEasing.cubicBezier(0, 0, 0.58, 1, local / max(1, p.enterFadeMs))
        // 大小:先从出现时的大小长到顶,再呼吸;收起前涨回顶。
        let peak = p.breathMax
        var scale: Double
        if local < p.enterScaleMs {
            let k = local / max(1, p.enterScaleMs)
            scale = p.enterScaleFrom + (peak - p.enterScaleFrom) * (1 - (1 - k) * (1 - k))
        } else {
            let phase = (local - p.enterScaleMs) / max(1, 2 * p.breathHalfPeriodMs)
            scale = p.breathMin + (peak - p.breathMin) * (0.5 + 0.5 * cos(2 * Double.pi * phase))
        }
        let remaining = exitStart - t
        if remaining < p.swellMs {
            let k = min(1, max(0, (1 - remaining / max(1, p.swellMs)) / max(0.01, p.swellReach)))
            scale += (peak - scale) * k * k * (3 - 2 * k)
        }
        // 点亮:第 i 颗在进度 i/n 之后开始、(i+1)/n 时满,线性。
        let count = max(1, p.instrumentalBreakCountdownDotCount)
        let progress = min(1, max(0, local / span))
        var dots: [Double] = []
        for k in 0..<count {
            let lit = min(1, max(0, progress * Double(count) - Double(k)))
            dots.append(p.dimAlpha + (1 - p.dimAlpha) * lit)
        }
        // 收起:缩到 exitEnd 并淡出,行高同时收拢。
        var height = StageEasing.easeOutExpo(local / max(1, p.expandMs))
        if t >= exitStart {
            let u = StageEasing.cubicBezier(0, 0, 0.58, 1, (t - exitStart) / max(1, p.exitShrinkMs))
            scale += (p.exitEnd - scale) * u
            opacity *= 1 - u
            height *= 1 - StageEasing.smoothstep((t - exitStart) / max(1, p.collapseMs))
        }
        return StageInterludePose(opacity: opacity, scale: scale, dots: dots, heightFraction: height)
    }
}
