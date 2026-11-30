import Foundation

/// 悬浮歌词的下一句预览:一直显示 / 当前句没有译文时显示(默认,免得一叠四行)/ 不显示。
public enum FloatingLyricsNextLine: String, CaseIterable, Codable, Sendable {
    case always, auto, off
}

/// 对唱怎么排:两人分左右(默认)/ 都按对齐方式排,第二位演唱者换一种颜色。
public enum FloatingLyricsDuetLayout: String, CaseIterable, Codable, Sendable {
    case split, color
}

/// 弥散阴影的强度。标准一档由可读性台(纯黑 / 纯白 / 灰 / 渐变 / 高频纹理 / 墙纸 / 真实 App 窗口)定,另两档按倍数。
/// 开着「随背景自动调整」时这一档是基准:自适应算出的倍数再乘它。
public enum FloatingLyricsShadow: String, CaseIterable, Codable, Sendable {
    case soft, standard, strong

    public var multiplier: Double {
        switch self {
        case .soft: return 0.72
        case .standard: return 1
        case .strong: return 1.35
        }
    }
}

/// 设置页里那几项悬浮歌词设置(AppSettings 存值,这里只管怎么叠到参数表上)。顺序:默认参数 → 调参文件
/// (`lyrimuse-stage-params.json` 的 overlay 节)→ 这里。用户能调的这几项以设置为准;阴影强度、行距是乘在调参值上的倍数。
/// 译文、读音、下一句的大小也以设置为准(相对主句字号的比例),面板高度跟着它们只增不减。别处要跟悬浮歌词一样大(OBS 输出的
/// 悬浮歌词样式)也读这一层,不另存一份。
public struct FloatingLyricsStyle: Equatable, Sendable {
    public var fontSize: Double
    public var lineSpacing: Double
    public var maxWidth: Double
    public var maxRows: Int
    public var alignment: StageAlignment
    public var showTranslation: Bool
    public var showTransliteration: Bool
    public var nextLine: FloatingLyricsNextLine
    public var duetLayout: FloatingLyricsDuetLayout
    public var shadow: FloatingLyricsShadow
    public var unsungOpacity: Double
    /// 「随背景自动调整」:阴影按悬浮歌词背后的画面实时调(要屏幕录制权限;没授权时就是固定强度)。「阴影」那一档照样乘在上面。
    public var adaptiveShadow: Bool
    /// 译文、读音、下一句预览的大小:相对主句字号的比例(设置页按百分比调,旁边显示折算出的点数),改主句字号时比例不变。
    public var translationScale: Double
    public var transliterationScale: Double
    public var nextLineScale: Double

    public init(fontSize: Double = Self.defaultFontSize, lineSpacing: Double = 1, maxWidth: Double = Self.defaultMaxWidth,
                maxRows: Int = 2, alignment: StageAlignment = .center, showTranslation: Bool = true,
                showTransliteration: Bool = true, nextLine: FloatingLyricsNextLine = .auto,
                duetLayout: FloatingLyricsDuetLayout = .split, shadow: FloatingLyricsShadow = .standard,
                unsungOpacity: Double = Self.defaultUnsungOpacity, adaptiveShadow: Bool = Self.defaultAdaptiveShadow,
                translationScale: Double = Self.defaultTranslationScale,
                transliterationScale: Double = Self.defaultTransliterationScale,
                nextLineScale: Double = Self.defaultNextLineScale) {
        self.fontSize = fontSize
        self.lineSpacing = lineSpacing
        self.maxWidth = maxWidth
        self.maxRows = maxRows
        self.alignment = alignment
        self.showTranslation = showTranslation
        self.showTransliteration = showTransliteration
        self.nextLine = nextLine
        self.duetLayout = duetLayout
        self.shadow = shadow
        self.unsungOpacity = unsungOpacity
        self.adaptiveShadow = adaptiveShadow
        self.translationScale = translationScale
        self.transliterationScale = transliterationScale
        self.nextLineScale = nextLineScale
    }

    public static let defaultFontSize = 30.0
    public static let fontSizeRange: ClosedRange<Double> = 16...64
    public static let lineSpacingRange: ClosedRange<Double> = 0.5...2
    public static let defaultMaxWidth = 0.62
    public static let maxWidthRange: ClosedRange<Double> = 0.35...0.9
    public static let maxRowsRange: ClosedRange<Int> = 1...3
    public static let defaultUnsungOpacity = 0.65
    public static let unsungOpacityRange: ClosedRange<Double> = 0.3...1
    /// 「随背景自动调整」默认开:没授权屏幕录制时安静地用固定强度,不弹框(拨开关、点按钮时才请求)。
    public static let defaultAdaptiveShadow = true
    /// 译文、读音、下一句的默认比例 = 参数表(`StageSurfaceParameters.overlaySurface`)原来写死的值,老用户看到的不变。
    /// 范围同 OBS 那三项(`OverlayRowFontScale`,40%…100%):主句最小 16pt 时副行不小于 6.4pt,默认 30pt 时不小于 12pt;
    /// 上限 100%,副行不比主句大(预览行是按整句大小栅格化再缩小的,放到 100% 也不糊)。
    public static let defaultTranslationScale = 0.62
    public static let defaultTransliterationScale = 0.58
    public static let defaultNextLineScale = 0.7
    public static let secondaryScaleRange: ClosedRange<Double> = 0.4...1
    /// 设置页滑杆按百分比走,一格 2%:三个默认值(62、58、70)都落在格子上。
    public static let secondaryScalePercentStep = 2.0

    /// 滑杆给的百分比吸到最近的一格再换成比例:62 → 0.62,跟默认值逐位相等(滑杆一碰不会把默认值吸走,也不会平白写一次)。
    public static func secondaryScale(percent: Double) -> Double {
        (percent / secondaryScalePercentStep).rounded() * secondaryScalePercentStep / 100
    }
    /// 「颜色区分」时第二位演唱者的颜色:偏暖的浅色,配暗晕在白底、黑底上都读得清,跟白字一眼分得开。
    public static let defaultDuetTint = "#FFD9A0"

    /// 字号往大(1)或往小(-1)走一档(2pt),夹在范围里。放大 / 缩小字号快捷键用。
    public static func steppedFontSize(from size: Double, direction: Int) -> Double {
        min(max(size.rounded() + Double(direction * 2), fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }

    /// 叠到参数表上。
    public func applied(to base: StageSurfaceParameters) -> StageSurfaceParameters {
        func clamp(_ v: Double, _ r: ClosedRange<Double>, _ fallback: Double) -> Double {
            v.isFinite ? min(max(v, r.lowerBound), r.upperBound) : fallback
        }
        var p = base
        p.fixedFontSize = clamp(fontSize, Self.fontSizeRange, Self.defaultFontSize)
        let spacing = clamp(lineSpacing, Self.lineSpacingRange, 1)
        p.overlay.rowSpacing = base.overlay.rowSpacing * spacing
        p.translationSpacing = base.translationSpacing * spacing
        p.overlay.maxWidthFraction = clamp(maxWidth, Self.maxWidthRange, Self.defaultMaxWidth)
        p.overlay.maxRowsPerLine = min(max(maxRows, Self.maxRowsRange.lowerBound), Self.maxRowsRange.upperBound)
        p.lineTextAlignment = alignment
        p.showTranslation = showTranslation
        p.showTransliteration = showTransliteration
        p.overlay.nextLinePreview = nextLine.rawValue
        p.overlay.duetSplit = duetLayout == .split
        p.overlay.duetTintColor = duetLayout == .color
            ? (base.overlay.duetTintColor.isEmpty ? Self.defaultDuetTint : base.overlay.duetTintColor) : ""
        p.overlay.shadowStrength = base.overlay.shadowStrength * shadow.multiplier
        p.overlay.adaptiveShadow = adaptiveShadow
        p.translationFontScale = clamp(translationScale, Self.secondaryScaleRange, Self.defaultTranslationScale)
        p.transliterationFontScale = clamp(transliterationScale, Self.secondaryScaleRange, Self.defaultTransliterationScale)
        p.overlay.nextLineScale = clamp(nextLineScale, Self.secondaryScaleRange, Self.defaultNextLineScale)
        // 面板高度只增不减:参数表那 11 em 是按默认比例留的。三项调大了,按「主句 + 译文 + 读音 + 下一句」的总高照比例多留,
        // 两句同时唱、长句折行照样放得下;再放不下时场景整叠缩小(`StageOverlayScene` 的 fit),跟以前一样。
        let defaultStack = 1 + Self.defaultTranslationScale + Self.defaultTransliterationScale + Self.defaultNextLineScale
        let stack = 1 + p.translationFontScale + p.transliterationFontScale + p.overlay.nextLineScale
        p.overlay.capacityEm = base.overlay.capacityEm * max(1, stack / defaultStack)
        p.selectedUpcomingTextAlpha = clamp(unsungOpacity, Self.unsungOpacityRange, Self.defaultUnsungOpacity)
        // 「未唱部分」同时是当前句没唱到的部分(`selectedTextAlpha`)和还没开唱的当前句(`selectedUpcomingTextAlpha`,18 文档)。
        p.selectedTextAlpha = p.selectedUpcomingTextAlpha
        // 下一句预览的字不比当前句未唱的部分亮(调低了「未唱部分不透明度」时预览跟着降)。
        p.deselectedTextAlpha = min(p.deselectedTextAlpha, p.selectedUpcomingTextAlpha)
        return p
    }
}
