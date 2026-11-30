import CoreGraphics
import Foundation

// 每一行「画成什么样」的纯逻辑(18-am-parity-visuals.md):按时间线给的状态(17-am-parity-timing.md §0 的 `StageLineState`)
// 取文字的四档不透明度、整行的景深(不透明度、模糊、缩放),以及几样带历史的过渡(选中、已选中未开唱、句末补满)。
// 场景只负责把这些值写到图层上。窗口、悬浮窗、灵动岛共用;各表面的取值在各自的参数表里。

/// 一种文字(主唱或背景人声)按状态取的四档不透明度。名字对 AM 的颜色参数(推理见 18 文档「状态和颜色」):
/// - `sung`:进度渐变扫过的部分(已唱),AM `lineProgressionGradientColor` / `lineProgressionBackgroundVocalsGradientColor`;
/// - `unsung`:选中的行里还没扫到的部分(当前行未唱),AM `selectedTextColor` / `selectedBackgroundVocalsTextColor`;
/// - `upcoming`:已选中、还没开唱的行,AM `selectedUpcomingTextColor` / `selectedUpcomingBackgroundVocalsTextColor`;
/// - `deselected`:非当前行的字本身(整行再乘景深那一档),AM `deselectedTextColor`。
public struct StageTextPalette: Equatable, Sendable {
    public var sung: Double
    public var unsung: Double
    public var upcoming: Double
    public var deselected: Double

    public init(sung: Double, unsung: Double, upcoming: Double, deselected: Double) {
        self.sung = sung
        self.unsung = unsung
        self.upcoming = upcoming
        self.deselected = deselected
    }

    /// 扫线上一点的不透明度。`lit` 是这一点唱过的程度(0…1),`selection` 是这一行的选中程度(0 非当前行 … 1 选中),
    /// `upcoming` 是「已选中未开唱」的程度(1 = 那一档,0 = 正在唱)。选中时未唱的部分从 `upcoming` 过渡到 `unsung`,
    /// 再按 `lit` 扫到 `sung`;非当前行整行 `deselected`;选中程度在两者之间插值。
    public func alpha(lit: Double, selection: Double, upcoming u: Double) -> Double {
        let base = unsung + (upcoming - unsung) * StageEasing.clamp01(u)
        let selected = base + (sung - base) * StageEasing.clamp01(lit)
        return deselected + StageEasing.clamp01(selection) * (selected - deselected)
    }
}

/// 一行此刻整行的样子(写在行图层上):不透明度、景深模糊(em)、缩放。
public struct StageLineLook: Equatable, Sendable {
    public var opacity: Double
    public var blurEm: Double
    public var scale: Double
    /// 不透明度直接落到目标,不走景深弹簧:选中的行(AM 原版:景深走 0.45s 弹簧,但当前行的透明度瞬时到位,
    /// 不然跟填色相乘会先暗一拍,16 审计第 23 条)。
    public var snapsOpacity: Bool

    public init(opacity: Double, blurEm: Double, scale: Double, snapsOpacity: Bool = false) {
        self.opacity = opacity
        self.blurEm = blurEm
        self.scale = scale
        self.snapsOpacity = snapsOpacity
    }
}

extension StageSurfaceParameters {
    /// 主唱的四档。
    public var mainPalette: StageTextPalette {
        StageTextPalette(sung: lineProgressionGradientAlpha, unsung: selectedTextAlpha, upcoming: selectedUpcomingTextAlpha,
                         deselected: deselectedTextAlpha)
    }

    /// 背景人声的四档(AM 有三种专用颜色;非当前行的背景人声收着,`deselectedBackgroundVocalsTextAlpha` 只在收起途中看得到)。
    public var backgroundPalette: StageTextPalette {
        StageTextPalette(sung: lineProgressionBackgroundVocalsGradientAlpha, unsung: selectedBackgroundVocalsTextAlpha,
                         upcoming: selectedUpcomingBackgroundVocalsTextAlpha, deselected: deselectedBackgroundVocalsTextAlpha)
    }

    /// 一行整行的样子。`state` 是时间线给的状态(nil = 没有锚:开场前、空文档,按原版 0.45、0.03em 画);
    /// `userScrolling`:手动滚动时非当前行一律 `deselectedScrollTextAlpha`、不糊;`highlighted`:指针悬停的那一行整行
    /// `highlightLabelAlpha`、不糊(AM `highlightLabelAlpha`,原版悬停那一行不透明度 1)。按下的缩放另算(`touchDownTransform`)。
    public func look(for state: StageLineState?, userScrolling: Bool = false, highlighted: Bool = false) -> StageLineLook {
        var look: StageLineLook
        if let state {
            if state.isSelected {
                look = StageLineLook(opacity: 1, blurEm: 0, scale: 1, snapsOpacity: true)
            } else {
                let d = depth(distance: state.distance)
                look = StageLineLook(opacity: d.opacity, blurEm: d.blurEm, scale: deselectedScale)
                if userScrolling {
                    look.opacity = deselectedScrollTextAlpha
                    look.blurEm = 0
                }
            }
        } else {
            look = StageLineLook(opacity: depthUnanchoredOpacity, blurEm: lineBlurEnabled ? depthUnanchoredBlurEm : 0,
                                 scale: deselectedScale)
        }
        if highlighted {
            look.opacity = highlightLabelAlpha
            look.blurEm = 0
        }
        return look
    }

    /// 译文这一行用哪一档字号(AM `translationSmallFont` / `translationLargeFont`):同一行还显示读音时用小档(读音、译文
    /// 两行副字挤在一起时让译文退一步),否则大档。`translationSmallFontScale` ≤ 0 = 不分档(悬浮歌词以它自己的设置为准)。
    /// AM 什么时候切换不知道,按这条推断先做,录屏定(18 文档第 28 条)。
    public func translationScale(withTransliteration: Bool) -> Double {
        withTransliteration && translationSmallFontScale > 0 ? translationSmallFontScale : translationFontScale
    }
}

/// 一行画法上带历史的几样,场景每帧走一步:
/// - 选中程度:进选中按 `selectionInTauMs`(窗口 0 = 瞬时,同 AM),退选中按 `selectionOutTauMs` 淡回非当前行的颜色;
/// - 已选中未开唱的程度:刚进选中时直接是那一档(还没开唱就 1、已经在唱就 0),开唱后按 `selectedUpcomingTransitionMs`
///   从「已选中未开唱」的颜色过渡到「当前行未唱」的颜色(两档一样时看不出);
/// - 退选中的时刻:填色还没走完就被取消选中(跳走、点了别的句、比下一句晚收尾)时,句末补满动画从这一刻起把剩下的扫完。
public struct StageLineStyleState: Equatable, Sendable {
    public var selection: Double = 0
    public var upcoming: Double = 0
    /// 最近一次退出选中时的歌曲时间(毫秒);在选中里时为 nil。
    public var releasedAtMs: Double?
    /// 上一帧是不是选中的。
    public var selected = false

    public init() {}

    /// 走一帧。`snap`:第一帧、跳转、换文档,直接落到目标,不补满。
    public mutating func step(isSelected: Bool, isUpcoming: Bool, timeMs: Double, dt: Double, snap: Bool,
                              _ p: StageSurfaceParameters) {
        if snap {
            selection = isSelected ? 1 : 0
            upcoming = isSelected && isUpcoming ? 1 : 0
            releasedAtMs = nil
            selected = isSelected
            return
        }
        if isSelected {
            if selected {
                upcoming = StageEasing.approach(upcoming, isUpcoming ? 1 : 0, dt: dt, tau: max(0, p.selectedUpcomingTransitionMs) / 1000)
            } else {
                upcoming = isUpcoming ? 1 : 0
            }
            selection = StageEasing.approach(selection, 1, dt: dt, tau: max(0, p.selectionInTauMs) / 1000)
            releasedAtMs = nil
        } else {
            if selected { releasedAtMs = timeMs }
            selection = StageEasing.approach(selection, 0, dt: dt, tau: max(0, p.selectionOutTauMs) / 1000)
        }
        selected = isSelected
    }

    /// 两样都停在端点上(没在过渡)。
    public var isSettled: Bool { (selection == 0 || selection == 1) && (upcoming == 0 || upcoming == 1) }

    /// 画填色(和逐词运动)要用的时间:退选中之后按句末补满动画往前赶(`StageSweep.finishingTime`)。
    public func sweepTime(_ t: Double, fillEndMs: Double, _ p: StageSurfaceParameters) -> Double {
        guard let released = releasedAtMs else { return t }
        return StageSweep.finishingTime(at: t, releasedAtMs: released, fillEndMs: fillEndMs,
                                        durationMs: p.lineFinishProgressAnimationDuration)
    }
}

/// 字号规则(原版对 AM 歌词页整窗截图量出,`LyricsWindowTypography.listFontSize`,16 审计第 39 条):
/// 字号 = max(下限, min(高度系数 × 视口高, 宽度系数 × 栏宽)),上限 0 = 不封顶。
public enum StageFontSizeRule {
    public static func size(columnWidth: Double, viewportHeight: Double, widthFactor: Double, heightFactor: Double,
                            minimum: Double, maximum: Double) -> Double {
        var size = columnWidth * widthFactor
        if viewportHeight > 0, heightFactor > 0 { size = min(size, viewportHeight * heightFactor) }
        size = max(minimum, size)
        if maximum > 0 { size = min(maximum, size) }
        return size
    }
}
