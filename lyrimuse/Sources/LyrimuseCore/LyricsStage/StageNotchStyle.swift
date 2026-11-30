import CoreGraphics
import Foundation

// 灵动岛歌词(歌词舞台的第三个表面)的纯逻辑:参数表里灵动岛那一节、设置怎么叠上去、数据源对文档做的两件事、一行式的
// 缩放与跟唱横滚、多行歌词的锚。场景在 App 侧(`StageNotchScene`、`StageListScene`),见 14-notch-stage.md。

/// 灵动岛那一节参数里灵动岛专有的几项(`StageSurfaceParameters.notch`)。收起那一行、展开那一行(`StageNotchScene`)
/// 和展开后的多行歌词(`StageListScene`)都从 `StageParameterSet.notch` 出。
public struct StageNotchStyle: Codable, Equatable, Sendable {
    /// 副行:off / nextLine / translation / romanization(`LyricSecondaryLine` 的 rawValue)。
    public var secondary: String = "nextLine"
    /// 选了译文 / 读音、这首一句都没有时:nextLine / mainOnly(`LyricSecondaryFallback` 的 rawValue)。
    public var secondaryFallback: String = "nextLine"
    /// 副行下面再放一行下一句(只有展开那一块开,设置「展开时预览下一句」)。
    public var expandedPreview: Bool = false
    /// 副行(译文、读音、下一句)的字号(点),不跟主行字号走。
    public var secondaryFontSize: Double = 11
    /// 下一句整行的不透明度(字本身再乘 `deselectedTextAlpha`)。
    public var previewAlpha: Double = 0.82
    /// 主句(连译文)和下一句之间的距离(em)。
    public var rowSpacing: Double = 0.23
    /// 长句先整句缩小,不小于这个比例;缩到底还放不下就跟唱横滚。
    public var minFitScale: Double = 0.8
    /// 跟唱横滚时,唱到的位置停在可见宽的这个比例处(旧灵动岛跟唱滚动同一个数,`MenuBarMarquee.followAnchorFraction`)。
    public var scrollAnchor: Double = 0.45
    /// 横滚时两端渐隐的宽(点);滚到头的那一端不淡。
    public var edgeFadeWidth: Double = 10
    /// 状态句(广告中、暂无歌词…)整行的不透明度,同悬浮歌词。
    public var statusAlpha: Double = 0.72
    /// 流动彩虹:字当遮罩,底下一层流动的彩虹(设置「歌词颜色 · 彩虹」)。这时不画文字阴影。
    public var rainbow: Bool = false
    /// 多行歌词:字号(点)、行距(em)、几行(设置「行数」)。
    public var listFontSize: Double = 13
    public var listParagraphSpacing: Double = 0.54
    public var listLines: Int = 5

    public init() {}

    public var secondaryLine: LyricSecondaryLine { LyricSecondaryLine(rawValue: secondary) ?? .nextLine }

    /// 这首实际用哪一档副行:选了译文 / 读音、这首有词却一句都没有(跟原文一样的不算)时按 `secondaryFallback` 换成下一句或
    /// 不显示;别的情况原样(同 `LyricSecondaryLine.resolved(in:fallback:)` 的口径,那边按旧的行模型判)。
    public func resolvedSecondary(for document: StageDocument) -> LyricSecondaryLine {
        let line = secondaryLine
        let has: Bool
        switch line {
        case .translation: has = document.lines.contains { Self.hasText($0.translation, besides: $0.text) }
        case .romanization: has = document.lines.contains { Self.hasText($0.transliteration?.text, besides: $0.text) }
        case .off, .nextLine: return line
        }
        guard !has, document.timing != .none, !document.lines.isEmpty else { return line }
        return LyricSecondaryFallback(rawValue: secondaryFallback) == .mainOnly ? .off : .nextLine
    }

    /// 这段副行文字算不算有(去掉首尾空白不空,也不是原文照抄;同排版那边的判据)。
    public static func hasText(_ text: String?, besides main: String) -> Bool {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return false }
        return t != main
    }
}

/// 灵动岛里的三块舞台。
public enum StageNotchRole: String, Sendable {
    /// 收起时(卡片没展开)那一行。
    case row
    /// 展开、没开「多行歌词」时那一行(副行下面可以再放下一句)。
    case expandedRow
    /// 展开、开着「多行歌词」时那一段列表。
    case list
}

extension StageSurfaceParameters {
    /// 灵动岛那一节的默认值(`StageParameterSet.notch`)。在窗口那一份上改:小字号、不景深、不加亮、贴字一层文字阴影
    /// (旧灵动岛 `notchTextShadow`:黑 0.45、半径 2、下移 1),副行字号和透明度照旧灵动岛。理由逐项见 14 章 §3.1。
    public static let notchSurface: StageSurfaceParameters = {
        var p = StageSurfaceParameters()
        p.fixedFontSize = 13
        p.fontWeight = "semibold"
        p.lineTextAlignment = .start
        // 灵动岛全是小字号:用户选的粗细就是画出来的粗细,不自动加粗、加字距。
        p.smallFontSizeThreshold = 0
        p.trackingEm = 0
        p.textCompositing = "normal"
        p.glowCompositing = "plusLighter"
        p.selectedUpcomingTextAlpha = 0.35
        // 未唱 0.35 同时是当前句没唱到的部分(`selectedTextAlpha`,18 文档改名)。下面几项窗口照 AM 改了,灵动岛保留原样:
        // 进选中 90ms 淡进、多行歌词的景深表(对称的旧表)、间奏点那一排 1.1em 和暗点 0.25、译文不分大小两档。
        p.selectedTextAlpha = 0.35
        p.selectionInTauMs = 90
        p.depthOpacityBelow = [0.8, 0.8, 0.7, 0.58, 0.46]
        p.depthOpacityAbove = [0.8, 0.8, 0.7, 0.58, 0.46]
        p.interlude.instrumentalBreakViewHeight = 1.1
        p.interlude.dimAlpha = 0.25
        p.translationSmallFontScale = 0
        // 下一句的字 0.55 × 整行 `notch.previewAlpha` 0.82 ≈ 0.45(旧副行「下一句」)。
        p.deselectedTextAlpha = 0.55
        p.translationAlpha = 0.75
        p.transliterationAlpha = 0.6
        p.translationFontScale = 11.0 / 13
        p.transliterationFontScale = 11.0 / 13
        // 主句与译文之间 3pt(13pt 时),旧 `NotchLyricRowMetrics.lineSpacing`。
        p.translationSpacing = 0.23
        // 下面几项只有多行歌词(`StageListScene`)读:行距 7pt、左右各留 16pt、小字不糊。
        p.paragraphSpacing = 0.54
        p.horizontalMarginFraction = 0
        p.minHorizontalMargin = 16
        p.lineBlurEnabled = false
        p.interlude.instrumentalBreakDotLength = 0.4
        p.interlude.instrumentalBreakDotMargin = 0.36
        // 文字阴影借悬浮歌词那两层的参数:只留贴字那一层(大范围那层黑底上看不见)。
        p.overlay.shadowColor = "#000000"
        p.overlay.shadowTightRadius = 0.15
        p.overlay.shadowTightAlpha = 0.45
        p.overlay.shadowTightGain = 1
        p.overlay.shadowWideRadius = 0.2
        p.overlay.shadowWideAlpha = 0
        p.overlay.shadowOffsetY = 0.08
        return p
    }()
}

/// 设置页灵动岛那几项(AppSettings 存值,这里只管怎么叠到参数表上)。顺序:默认参数 → 调参文件的 notch 节 → 这里。
/// 稳态、展开两块的文字颜色各取各的强调色,所以颜色由调用方传(`ink`,#RRGGBB;空 = 参数表的)。
public struct NotchLyricsStyle: Equatable, Sendable {
    public var fontFamily: String
    /// `OverlayFontWeight` 的 rawValue(light…heavy),跟舞台的字重表同名。
    public var fontWeight: String
    public var fontSize: Double
    /// 「对齐方式」:自动按居左排、对唱分左右(数据源保留演唱者);左 / 中 / 右按选的排(数据源去掉演唱者)。
    public var alignment: StageAlignment
    public var secondary: LyricSecondaryLine
    public var fallback: LyricSecondaryFallback
    /// 用户「展开时预览下一句」开关。副行本来就是下一句时不画(`LyricSecondaryLine.hidesExpandedNextLinePreview`)。
    public var expandedPreview: Bool
    public var listLines: Int

    public init(fontFamily: String = "", fontWeight: String = "semibold", fontSize: Double = 13, alignment: StageAlignment = .start,
                secondary: LyricSecondaryLine = .nextLine, fallback: LyricSecondaryFallback = .nextLine, expandedPreview: Bool = true,
                listLines: Int = NotchExpandedMetrics.defaultLyricListLineCount) {
        self.fontFamily = fontFamily
        self.fontWeight = fontWeight
        self.fontSize = fontSize
        self.alignment = alignment
        self.secondary = secondary
        self.fallback = fallback
        self.expandedPreview = expandedPreview
        self.listLines = listLines
    }

    /// 主行字号的合法区间,同 `NotchLyricRowMetrics.mainFontSizeRange`(行高不变量在那边钉着)。
    public static let fontSizeRange: ClosedRange<Double> = 11...17
    static let weights: Set<String> = ["ultralight", "thin", "light", "regular", "medium", "semibold", "bold", "heavy", "black"]

    /// 叠到参数表上。`ink`:这一块的文字颜色;`rainbow`:彩虹(只有一行式画,多行歌词不画彩虹,调用方传 false)。
    public func applied(to base: StageSurfaceParameters, role: StageNotchRole, ink: String, rainbow: Bool) -> StageSurfaceParameters {
        var p = base
        p.fontFamily = fontFamily
        if Self.weights.contains(fontWeight.lowercased()) { p.fontWeight = fontWeight.lowercased() }
        if !ink.isEmpty { p.textColor = ink }
        p.lineTextAlignment = alignment
        p.notch.secondary = secondary.rawValue
        p.notch.secondaryFallback = fallback.rawValue
        let secondarySize = max(6, base.notch.secondaryFontSize)
        switch role {
        case .row, .expandedRow:
            let size = fontSize.isFinite ? min(max(fontSize, Self.fontSizeRange.lowerBound), Self.fontSizeRange.upperBound) : 13
            p.fixedFontSize = size
            p.translationFontScale = secondarySize / size
            p.transliterationFontScale = secondarySize / size
            p.notch.expandedPreview = role == .expandedRow && expandedPreview && !secondary.hidesExpandedNextLinePreview
            p.notch.rainbow = rainbow
            if rainbow {
                p.textColor = "#FFFFFF"
                p.selectedUpcomingTextAlpha = RainbowLyrics.unsungOpacity
                p.selectedTextAlpha = RainbowLyrics.unsungOpacity
            } else {
                p.selectedUpcomingTextAlpha = Self.unsungAlpha(ink: p.textColor, base: base.selectedUpcomingTextAlpha)
                p.selectedTextAlpha = Self.unsungAlpha(ink: p.textColor, base: base.selectedTextAlpha)
            }
        case .list:
            let lines = NotchExpandedMetrics.clampedLyricListLineCount(listLines)
            let size = max(6, base.notch.listFontSize)
            p.notch.listLines = lines
            p.notch.expandedPreview = false
            p.notch.rainbow = false
            p.fixedFontSize = size
            p.paragraphSpacing = base.notch.listParagraphSpacing
            p.translationFontScale = secondarySize / size
            p.transliterationFontScale = secondarySize / size
            p.selectedLinePosition = StageNotchFit.listAnchor(lines: lines)
            p.firstLineStartingPosition = p.selectedLinePosition
            // 列表每句下面跟不跟一行小字:选译文 / 读音时跟,「下一句」在列表里本来就看得到(同旧多行歌词)。
            p.showTranslation = secondary == .translation
            p.showTransliteration = secondary == .romanization
            p.selectedUpcomingTextAlpha = Self.unsungAlpha(ink: p.textColor, base: base.selectedUpcomingTextAlpha)
            p.selectedTextAlpha = Self.unsungAlpha(ink: p.textColor, base: base.selectedTextAlpha)
        }
        return p
    }

    /// 未唱部分的不透明度:文字颜色越暗给得越高,黑底上看上去不暗于白字打 `base` 这个折(亮度 × 不透明度 ≥ base),深色的
    /// 自定义色、封面取色未唱的部分不沉进卡片(旧灵动岛自定义色那条规则,05 章决策 153)。封顶 0.85,已唱、未唱仍分得开;
    /// 白字就是 `base`。认不出的颜色原样给 `base`。
    public static func unsungAlpha(ink: String, base: Double) -> Double {
        guard let c = LyricsWindowBackgroundLuma.parse(hex: ink) else { return base }
        let luma = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
        let ceiling = max(base, 0.85)
        guard luma > 0.001 else { return ceiling }
        return min(ceiling, max(base, base / luma))
    }
}

/// 灵动岛数据源在 `FloatingLyricsSource` 那份文档上再做的两件事。状态句(`timing == .none`)原样。
public enum StageNotchDocument {
    /// - `karaoke` 关:每行压成整行(主唱、背景人声各一个音节),整首逐行,舞台按「一起亮」画。
    /// - `duet` 关(对齐方式不是「自动」):去掉演唱者,不分对唱,所有行按选的对齐排。
    public static func prepared(_ document: StageDocument, karaoke: Bool, duet: Bool) -> StageDocument {
        guard document.timing != .none, !karaoke || !duet else { return document }
        var out = document
        out.lines = document.lines.map { line in
            var l = line
            if !karaoke {
                if !l.lineSynced, let flat = flattened(l.main) {
                    l.main = [flat]
                    l.lineSynced = true
                }
                if let flat = flattened(l.background) { l.background = [flat] }
            }
            if !duet { l.agentID = nil }
            return l
        }
        if !duet { out.agents = [] }
        return out
    }

    /// 一串音节压成一个:文字照拼(词界一个空格),时间从最早开始到最晚结束。空的给 nil。
    static func flattened(_ syllables: [StageSyllable]) -> StageSyllable? {
        guard let begin = syllables.map(\.beginMs).min(), let end = syllables.map(\.endMs).max() else { return nil }
        return StageSyllable(text: StageLine.joined(syllables), beginMs: begin, endMs: end)
    }
}

/// 一行式(`StageNotchScene`)的长句:先缩,再跟唱横滚;多行歌词的锚。纯函数。
public enum StageNotchFit {
    /// 一句放进 `available` 宽要缩多少:放得下是 1;放不下按比例缩(留 0.5% 余量,缩完重排不至于还多出零点几个点),
    /// 不小于 `minScale`。
    public static func scale(contentWidth: CGFloat, available: CGFloat, minScale: Double) -> CGFloat {
        guard contentWidth > available, contentWidth > 0, available > 0 else { return 1 }
        let floor = CGFloat(min(1, max(0.3, minScale)))
        return max(floor, available / contentWidth * 0.995)
    }

    /// 宽出多少才算放不下(排版取整、亚像素的误差不算)。
    public static let overflowTolerance: CGFloat = 0.5

    /// 唱到哪儿(折行坐标):已经开唱的词里最靠后的那一个的边(唱完的词就是词尾);一个词都没开唱时 nil。
    /// 逐行的句子只有一个覆盖整行的词,边按行时长线性走。
    public static func readingX(_ pieces: [StageWordPiece], at t: Double, fontSize: CGFloat) -> CGFloat? {
        var x: CGFloat?
        for piece in pieces where t >= piece.startMs {
            let width = max(0, piece.x1 - piece.x0)
            let edge = min(width, max(0, StageSweep.edge(piece, at: t, fontSize: fontSize)))
            let px = piece.rightToLeft ? piece.x1 - edge : piece.x0 + edge
            x = piece.rightToLeft ? min(x ?? px, px) : max(x ?? px, px)
        }
        return x
    }

    /// 超宽的一行此刻往左挪多少(≥ 0,不超过 `contentWidth − visibleWidth`):唱到的位置停在可见宽的 `anchor` 处,
    /// 唱到之前停在开头、快唱完时停在结尾。从右往左的文字开头在右边,反过来。放得下是 0。
    public static func scrollOffset(contentWidth: CGFloat, visibleWidth: CGFloat, readingX: CGFloat?, anchor: Double,
                                    rightToLeft: Bool) -> CGFloat {
        let maxOffset = contentWidth - visibleWidth
        guard maxOffset > overflowTolerance, visibleWidth > 0 else { return 0 }
        let lead = visibleWidth * CGFloat(min(1, max(0, anchor)))
        guard let x = readingX else { return rightToLeft ? maxOffset : 0 }
        if rightToLeft {
            let fromRight = min(maxOffset, max(0, contentWidth - x - lead))
            return maxOffset - fromRight
        }
        return min(maxOffset, max(0, x - lead))
    }

    /// 唱到这一行的几成(0…1,给跟着主句按比例滚的译文 / 读音用)。还没开唱 0。
    public static func progress(readingX: CGFloat?, contentWidth: CGFloat, rightToLeft: Bool) -> CGFloat {
        guard let x = readingX, contentWidth > 0 else { return 0 }
        let p = min(1, max(0, x / contentWidth))
        return rightToLeft ? 1 - p : p
    }

    /// 横滚时两端渐隐的宽(点):滚出去了的那一端淡、还有字在外面的那一端淡,到头的那一端不淡。
    public static func edgeFades(offset: CGFloat, maxOffset: CGFloat, width: CGFloat) -> (leading: CGFloat, trailing: CGFloat) {
        guard maxOffset > overflowTolerance, width > 0 else { return (0, 0) }
        return (offset > overflowTolerance ? width : 0, offset < maxOffset - overflowTolerance ? width : 0)
    }

    /// 多行歌词当前句的行顶放在视口高度的哪个比例处:上面正好放下 (行数 − 1) / 2 整行(3 行 1/3、5 行 0.4、7 行 3/7)。
    public static func listAnchor(lines: Int) -> Double {
        let n = max(1, lines)
        return Double((n - 1) / 2) / Double(n)
    }
}
