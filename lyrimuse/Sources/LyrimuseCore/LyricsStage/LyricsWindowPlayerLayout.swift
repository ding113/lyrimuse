import CoreGraphics
import Foundation

/// 歌词栏的横向范围(视口坐标,点):左栏「播放器」出来时歌词让到右边这一段。
public struct StageColumnRegion: Equatable, Sendable {
    public var minX: CGFloat
    public var maxX: CGFloat

    public init(minX: CGFloat, maxX: CGFloat) {
        self.minX = minX
        self.maxX = maxX
    }

    public var width: CGFloat { max(0, maxX - minX) }
}

/// 歌词栏摆在哪、多宽:窗口场景(`StageListScene`)、状态那一句(`StageStatusView`)、离屏截图都按这一份算。
public enum StageColumnLayout {
    /// 不给范围时按参数表的左右留白排整窗(留白 = max(下限, 宽 × 比例),栏宽不超过上限);给了范围就排满这一段。
    /// 居中时在范围里居中,居左时贴范围左缘。栏宽至少 120。
    public static func column(viewportWidth w: CGFloat, params p: StageSurfaceParameters,
                              region: StageColumnRegion?) -> (x: CGFloat, width: CGFloat) {
        let center = p.lineTextAlignment == .center
        if let region {
            let available = region.width
            let width = max(120, min(CGFloat(p.maxColumnWidth), available))
            return (center ? region.minX + (available - width) / 2 : region.minX, width)
        }
        let margin = max(CGFloat(p.minHorizontalMargin), w * CGFloat(p.horizontalMarginFraction))
        let width = max(120, min(CGFloat(p.maxColumnWidth), w - 2 * margin))
        return (center ? (w - width) / 2 : margin, width)
    }
}

/// 歌词窗口左栏「播放器」:专辑封面、歌名、进度条、播放控制、音量。设置里两项可以分别关(「显示封面」「显示播放控制」),
/// 两项都关就是只有歌词的整窗;「闲置时隐藏」让进度条、播放键、音量在指针静止时淡出。默认都开着(同 Apple Music)。
public struct LyricsWindowPaneOptions: Equatable, Sendable {
    public var showsArtwork: Bool
    public var showsControls: Bool
    public var autoHidesControls: Bool

    public init(showsArtwork: Bool = true, showsControls: Bool = true, autoHidesControls: Bool = false) {
        self.showsArtwork = showsArtwork
        self.showsControls = showsControls
        self.autoHidesControls = autoHidesControls
    }

    /// 左栏要不要出:窗口够宽(`LyricsWindowPlayerLayout.breakpointWidth`),而且封面、播放控制至少开着一样。
    public func paneVisible(windowWidth: CGFloat) -> Bool {
        windowWidth >= LyricsWindowPlayerLayout.breakpointWidth && (showsArtwork || showsControls)
    }

    /// 闲置淡出只管播放控制那几排(封面、歌名一直在):播放控制关着时没有可淡的。
    public var fadesControlsWhenIdle: Bool { showsControls && autoHidesControls }
}

/// 歌词窗口左栏的几何,按 Apple Music 歌词页一比一(旧歌词窗口 `fullBody` / `playerPane` 对着 AM 1999px 宽的整窗截图逐项量出,
/// 数值和来由见 11-window-player-pane.md §2):
///
/// - 左栏左缘 0.111W,宽 = 封面边长 0.279W(上限 460pt,超宽窗口不再放大);歌词左缘 0.515W,右缘留 max(32, 0.06W)。
/// - 自上而下:封面 → 19 → 歌名两行(各 22 高、叠 −3,共 41)→ 19 → 进度条 6 → 5 → 时间行 13 → 17 → 播放控制一排
///   (播放字形字号 × 1.21)→ 20 → 音量一排 22(播放器能调音量时才有)。
/// - 整组按整窗高度竖直居中再上移 2pt(实拍残差);上下至少各留 20,顶上让开 28 的标题栏。高度不够时封面缩小
///   (贴左缘),缩到 96pt 以下就不画封面,只留歌名和播放控制。
/// - 窗口窄于 640pt 时左栏整个不出,歌词回到整窗排法(同 AM 把窗口拖窄)。
///
/// 坐标:窗口内容区,左上为原点、y 向下,单位点。
public struct LyricsWindowPlayerLayout: Equatable, Sendable {
    public static let breakpointWidth: CGFloat = 640
    public static let paneLeadingFraction: CGFloat = 0.111
    public static let paneWidthFraction: CGFloat = 0.279
    public static let paneMaxWidth: CGFloat = 460
    public static let lyricsLeadingFraction: CGFloat = 0.515
    public static let lyricsTrailingFraction: CGFloat = 0.06
    public static let lyricsMinTrailing: CGFloat = 32
    /// 透明标题栏那一条:整组竖直居中按整窗算,但顶上至少让开它。
    public static let titlebarInset: CGFloat = 28
    public static let verticalSlack: CGFloat = 20
    public static let centerLift: CGFloat = 2
    public static let coverGap: CGFloat = 19
    public static let titleRowHeight: CGFloat = 41
    public static let progressGap: CGFloat = 19
    public static let barHeight: CGFloat = 6
    public static let timeGap: CGFloat = 5
    public static let timeRowHeight: CGFloat = 13
    public static let controlsGap: CGFloat = 17
    public static let volumeGap: CGFloat = 20
    public static let volumeRowHeight: CGFloat = 22
    public static let minimumCoverSide: CGFloat = 96

    public let size: CGSize
    public let options: LyricsWindowPaneOptions
    public let paneVisible: Bool
    public let paneX: CGFloat
    public let paneWidth: CGFloat
    /// 整组(封面到最后一排)的上缘和高。
    public let stackTop: CGFloat
    public let stackHeight: CGFloat
    public let cover: CGRect?
    public let titleRow: CGRect
    public let progressBar: CGRect?
    public let timeRow: CGRect?
    public let controlsRow: CGRect?
    public let volumeRow: CGRect?
    /// 播放控制一排的各档尺寸(按左栏宽度算,同旧窗口 `transportMetrics`)。
    public let transport: LyricsTransportMetrics
    /// 歌词栏让到的那一段;左栏不出时 nil(整窗排法)。
    public let lyricsRegion: StageColumnRegion?

    /// - Parameters:
    ///   - showsVolume: 这个播放器能调音量(或者说得出怎么才能调),音量那一排才占位。
    ///   - hasTrack: 有一首在放(含广告、电台口白)。什么都没在放时左栏不出,窗口中间只写「未在播放」。
    public init(size: CGSize, options: LyricsWindowPaneOptions, showsVolume: Bool, hasTrack: Bool = true) {
        let w = max(0, size.width), h = max(0, size.height)
        self.size = CGSize(width: w, height: h)
        self.options = options
        let visible = hasTrack && options.paneVisible(windowWidth: w)
        paneVisible = visible
        paneX = (w * Self.paneLeadingFraction).rounded()
        let paneWidth = min((w * Self.paneWidthFraction).rounded(), Self.paneMaxWidth)
        self.paneWidth = paneWidth
        let metrics = LyricsTransportMetrics(width: paneWidth)
        transport = metrics
        let controlsHeight = Self.controlsRowHeight(metrics)
        lyricsRegion = visible
            ? StageColumnRegion(minX: (w * Self.lyricsLeadingFraction).rounded(),
                                maxX: (w - max(Self.lyricsMinTrailing, w * Self.lyricsTrailingFraction)).rounded())
            : nil
        var rows = Self.titleRowHeight
        if options.showsControls {
            rows += Self.progressGap + Self.barHeight + Self.timeGap + Self.timeRowHeight + Self.controlsGap + controlsHeight
            if showsVolume { rows += Self.volumeGap + Self.volumeRowHeight }
        }
        var coverSide: CGFloat = 0
        if options.showsArtwork {
            let room = h - Self.titlebarInset - 2 * Self.verticalSlack - rows - Self.coverGap
            coverSide = min(paneWidth, max(0, room)).rounded(.down)
            if coverSide < Self.minimumCoverSide { coverSide = 0 }
        }
        let height = rows + (coverSide > 0 ? coverSide + Self.coverGap : 0)
        stackHeight = height
        let top = ((h - height) / 2 - Self.centerLift).rounded()
        stackTop = top
        var y = top
        if coverSide > 0 {
            cover = CGRect(x: paneX, y: y, width: coverSide, height: coverSide)
            y += coverSide + Self.coverGap
        } else {
            cover = nil
        }
        titleRow = CGRect(x: paneX, y: y, width: paneWidth, height: Self.titleRowHeight)
        y += Self.titleRowHeight
        if options.showsControls {
            y += Self.progressGap
            progressBar = CGRect(x: paneX, y: y, width: paneWidth, height: Self.barHeight)
            y += Self.barHeight + Self.timeGap
            timeRow = CGRect(x: paneX, y: y, width: paneWidth, height: Self.timeRowHeight)
            y += Self.timeRowHeight + Self.controlsGap
            controlsRow = CGRect(x: paneX, y: y, width: paneWidth, height: controlsHeight)
            y += controlsHeight
            if showsVolume {
                y += Self.volumeGap
                volumeRow = CGRect(x: paneX, y: y, width: paneWidth, height: Self.volumeRowHeight)
            } else {
                volumeRow = nil
            }
        } else {
            progressBar = nil
            timeRow = nil
            controlsRow = nil
            volumeRow = nil
        }
    }

    /// 播放控制那一排的高:播放字形字号 × 1.21(同网页歌词副屏左栏 `WebLyricsPlayerPane.controlsHeight`)。
    public static func controlsRowHeight(_ metrics: LyricsTransportMetrics) -> CGFloat {
        (metrics.playFontSize * 1.21).rounded()
    }

    /// 整组占的框(命中、调试用)。
    public var paneFrame: CGRect { CGRect(x: paneX, y: stackTop, width: paneWidth, height: stackHeight) }

    /// 进度条、时间、播放控制、音量那几排合起来的框(闲置淡出的那一块);播放控制关着时 nil。
    public var controlsBlock: CGRect? {
        guard let bar = progressBar else { return nil }
        let bottom = (volumeRow ?? controlsRow ?? bar).maxY
        return CGRect(x: paneX, y: bar.minY, width: paneWidth, height: bottom - bar.minY)
    }

    /// 歌名一行此刻的排法(`LyricsWindowTitleLayout`)。
    /// - Parameters:
    ///   - controlsShown: 播放控制此刻露着:设置开着,也没被闲置隐藏。
    ///   - showsButtons: 这一处画不画星和「⋯」两颗圆钮(OBS 样式不画)。
    ///   - hasStar: 播放器有「喜欢」。
    public func title(controlsShown: Bool, showsButtons: Bool = true, hasStar: Bool) -> LyricsWindowTitleLayout {
        let row = titleRow
        let d = LyricsWindowControlScale.titleButtonSide
        let spacing = LyricsWindowControlScale.titleButtonSpacing
        let buttonsWidth = hasStar ? d + spacing + d : d
        let leadingWidth = showsButtons ? max(40, row.width - buttonsWidth - LyricsWindowControlScale.titleRowGaps) : row.width
        var more: CGRect?
        var star: CGRect?
        if showsButtons {
            let m = CGRect(x: row.maxX - d, y: (row.midY - d / 2).rounded(), width: d, height: d)
            more = m
            if hasStar { star = CGRect(x: m.minX - spacing - d, y: m.minY, width: d, height: d) }
        }
        let centeredSpan = cover.map { CGRect(x: $0.minX, y: row.minY, width: $0.width, height: row.height) } ?? row
        return LyricsWindowTitleLayout(centered: !controlsShown,
                                       leadingSpan: CGRect(x: row.minX, y: row.minY, width: leadingWidth, height: row.height),
                                       centeredSpan: centeredSpan, more: more, star: star)
    }
}

/// 歌名那一行(歌名、「歌手 — 专辑」两行字,右边星和「⋯」两颗圆钮)的排法,跟播放控制同进退(用户 2026-11-30:
/// 隐藏控件时封面下面的两个按钮也隐藏,文字在封面下居中):
/// - 播放控制露着:字靠左,右边留给两颗圆钮;
/// - 播放控制关着,或者被「闲置时隐藏」临时淡出:两颗圆钮跟着藏,字在封面下居中(中线对齐封面,最宽跟封面一样宽;
///   没有封面时对齐整个歌名行)。
/// 两种排法之间字的位置由 App 侧缓动过去、圆钮淡出淡入;装得下的字两种排法用同一个框宽,只挪位置、不重画。
/// 坐标同 `LyricsWindowPlayerLayout`(窗口内容区,y 向下)。
public struct LyricsWindowTitleLayout: Equatable, Sendable {
    /// 每行字的高;第二行(歌手 — 专辑)比第一行往下挪这么多(两行各 22 高、叠 −3)。
    public static let lineHeight: CGFloat = 22
    public static let secondLineOffset: CGFloat = 19

    /// 字居中(圆钮藏着)还是靠左(圆钮露着)。
    public let centered: Bool
    /// 靠左时字那一段:歌名行去掉圆钮和间隔(这一处不画圆钮时是整行)。
    public let leadingSpan: CGRect
    /// 居中时字那一段:跟封面同宽、中线对齐封面;没有封面时是整个歌名行。
    public let centeredSpan: CGRect
    /// 「⋯」、星的圆钮框。居中时照样给(藏的时候停在原处淡出);这一处不画圆钮时都是 nil,播放器没有「喜欢」时星是 nil。
    public let more: CGRect?
    public let star: CGRect?

    /// 两颗圆钮此刻露不露(能不能点、读屏里有没有):居中时藏。
    public var buttonsShown: Bool { !centered && more != nil }

    /// 第 `line` 行(0 = 歌名,1 = 歌手 — 专辑)、字宽 `textWidth` 时这一行的框。字从框的左缘起画:
    /// - 靠左:框就是靠左那一段,装不下在里面滚(跑马灯);
    /// - 居中、装得下靠左那一段:框宽仍取那一段的宽(两种排法之间只挪位置、不重画),左缘挪到字的中线对齐居中那一段的中线;
    /// - 居中、比靠左那一段宽:框宽 = min(字宽, 居中那一段的宽),以居中那一段的中线居中;还装不下就占满它,在里面滚。
    public func lineFrame(textWidth: CGFloat, line: Int) -> CGRect {
        let y = leadingSpan.minY + (line == 0 ? 0 : Self.secondLineOffset)
        guard centered else {
            return CGRect(x: leadingSpan.minX, y: y, width: leadingSpan.width, height: Self.lineHeight)
        }
        let w = max(0, textWidth)
        if w <= leadingSpan.width {
            return CGRect(x: (centeredSpan.midX - w / 2).rounded(), y: y, width: leadingSpan.width, height: Self.lineHeight)
        }
        let shown = min(w, centeredSpan.width)
        return CGRect(x: (centeredSpan.midX - shown / 2).rounded(), y: y, width: shown, height: Self.lineHeight)
    }
}
