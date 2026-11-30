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

    public init(fontSize: Double = Self.defaultFontSize, lineSpacing: Double = 1, maxWidth: Double = Self.defaultMaxWidth,
                maxRows: Int = 2, alignment: StageAlignment = .center, showTranslation: Bool = true,
                showTransliteration: Bool = true, nextLine: FloatingLyricsNextLine = .auto,
                duetLayout: FloatingLyricsDuetLayout = .split, shadow: FloatingLyricsShadow = .standard,
                unsungOpacity: Double = Self.defaultUnsungOpacity, adaptiveShadow: Bool = Self.defaultAdaptiveShadow) {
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
        p.selectedUpcomingTextAlpha = clamp(unsungOpacity, Self.unsungOpacityRange, Self.defaultUnsungOpacity)
        // 下一句预览的字不比当前句未唱的部分亮(调低了「未唱部分不透明度」时预览跟着降)。
        p.deselectedTextAlpha = min(p.deselectedTextAlpha, p.selectedUpcomingTextAlpha)
        return p
    }
}
