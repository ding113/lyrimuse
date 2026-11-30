import Foundation

/// 设置 › 歌词显示 › 歌词窗口 里那几项文字设置(AppSettings 存值,这里只管怎么叠到参数表上)。顺序:默认参数 →
/// 调参文件(`lyrimuse-stage-params.json` 的 window 节)→ 这里。用户能调的这几项以设置为准;字号、行距是乘在调参值上的
/// 倍数(窗口的字号本来就跟着栏宽走,倍数照样跟着走),其余直接替换。设置页预览和真窗口用同一份结果。
public struct LyricsWindowStyle: Equatable, Sendable {
    /// 字号倍数(百分比):乘在字号规则(宽、高两支的系数,下限;上限 > 0 时也乘)上。
    public var fontScalePercent: Double
    /// 行距倍数:乘在行与行的间距(`paragraphSpacing`)和译文间距上。
    public var lineSpacing: Double
    /// 只给居左 / 居中两档:居左时对唱照旧按演唱者分左右。
    public var alignment: StageAlignment
    /// 字体族,空 = 系统字体。
    public var fontFamily: String
    public var fontWeight: OverlayFontWeight
    public var showTranslation: Bool
    public var showTransliteration: Bool
    /// 景深模糊:非当前行按离焦点的距离虚化。关掉只去模糊,远近的透明度照旧。
    public var depthBlur: Bool
    /// 放大读音(AM `prefersTransliteration`):原文和读音都显示时读音当主句、原文缩到读音那一行。
    public var prefersTransliteration: Bool

    public init(fontScalePercent: Double = Self.defaultFontScale, lineSpacing: Double = 1, alignment: StageAlignment = .start,
                fontFamily: String = "", fontWeight: OverlayFontWeight = .bold, showTranslation: Bool = true,
                showTransliteration: Bool = true, depthBlur: Bool = true, prefersTransliteration: Bool = false) {
        self.fontScalePercent = fontScalePercent
        self.lineSpacing = lineSpacing
        self.alignment = alignment
        self.fontFamily = fontFamily
        self.fontWeight = fontWeight
        self.showTranslation = showTranslation
        self.showTransliteration = showTransliteration
        self.depthBlur = depthBlur
        self.prefersTransliteration = prefersTransliteration
    }

    public static let defaultFontScale = 100.0
    public static let fontScaleRange: ClosedRange<Double> = 70...150
    public static let fontScaleStep = 5.0
    public static let lineSpacingRange: ClosedRange<Double> = 0.6...1.8
    public static let lineSpacingStep = 0.1
    /// 设置页给的两档对齐。
    public static let alignmentOptions: [StageAlignment] = [.start, .center]

    /// 叠到参数表上。
    public func applied(to base: StageSurfaceParameters) -> StageSurfaceParameters {
        func clamp(_ v: Double, _ r: ClosedRange<Double>, _ fallback: Double) -> Double {
            v.isFinite ? min(max(v, r.lowerBound), r.upperBound) : fallback
        }
        var p = base
        let scale = clamp(fontScalePercent, Self.fontScaleRange, Self.defaultFontScale) / 100
        p.fontSizeWidthFactor = base.fontSizeWidthFactor * scale
        p.fontSizeHeightFactor = base.fontSizeHeightFactor * scale
        p.regionFontSizeWidthFactor = base.regionFontSizeWidthFactor * scale
        p.minFontSize = base.minFontSize * scale
        p.maxFontSize = base.maxFontSize * scale
        if base.fixedFontSize > 0 { p.fixedFontSize = base.fixedFontSize * scale }
        let spacing = clamp(lineSpacing, Self.lineSpacingRange, 1)
        p.paragraphSpacing = base.paragraphSpacing * spacing
        p.translationSpacing = base.translationSpacing * spacing
        p.lineTextAlignment = Self.alignmentOptions.contains(alignment) ? alignment : .start
        let family = fontFamily.trimmingCharacters(in: .whitespacesAndNewlines)
        if !family.isEmpty { p.fontFamily = family }
        p.fontWeight = fontWeight.rawValue
        p.showTranslation = showTranslation
        p.showTransliteration = showTransliteration
        p.lineBlurEnabled = base.lineBlurEnabled && depthBlur
        p.prefersTransliteration = base.prefersTransliteration || prefersTransliteration
        return p
    }
}

/// 歌词窗口的背景:动态背景(Metal,封面三份慢转、先叠后糊)开不开、亮度多少。关掉时窗口垫一块近黑的纯色。
public struct LyricsWindowBackdropStyle: Equatable, Sendable {
    public var enabled: Bool
    /// 亮度(百分比):按「压黑之后剩下多少」缩放,100 = 参数表原样。
    public var brightnessPercent: Double
    /// 随音乐律动(低频脉冲,`StageBackdropPulseFollower`)。只在动态背景开着时有意义;参数表不跟着改,由背景视图的
    /// 脉冲来源决定跳不跳(真窗口读真实音频,设置页预览放合成节拍)。
    public var followsMusic: Bool

    public init(enabled: Bool = true, brightnessPercent: Double = Self.defaultBrightness, followsMusic: Bool = false) {
        self.enabled = enabled
        self.brightnessPercent = brightnessPercent
        self.followsMusic = followsMusic
    }

    /// 动态背景开着、开关也开着,才跳。
    public var pulses: Bool { enabled && followsMusic }

    public static let defaultBrightness = 100.0
    public static let brightnessRange: ClosedRange<Double> = 60...140
    public static let brightnessStep = 5.0
    /// 关掉动态背景时垫的颜色(sRGB,近黑,跟 Music 没有封面时的底色一个深浅)。
    public static let plainColor: [Double] = [0.07, 0.07, 0.08]

    /// 叠到背景参数上:压黑系数按亮度改,其余不动。颜色乘 1 − 压黑,亮度 b 时让「乘下来剩多少」变成原来的 b 倍。
    public func applied(to base: StageBackdropParameters) -> StageBackdropParameters {
        let b = (brightnessPercent.isFinite ? min(max(brightnessPercent, Self.brightnessRange.lowerBound),
                                                  Self.brightnessRange.upperBound) : Self.defaultBrightness) / 100
        var p = base
        let keep = (1 - base.blackScrimAlpha) * b
        p.blackScrimAlpha = min(0.9, max(0, 1 - keep))
        return p
    }
}
