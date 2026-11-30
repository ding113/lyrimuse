import AppKit
import Combine
import LyrimuseCore
import SwiftUI

/// 把单行展示面(菜单栏 / 触控栏)的宽度预算报给 LocalPlaybackSource(按宽度重新断句,见 08 章决策 25):每个面上会出现的
/// 每一行(主行、译文、罗马音、下一句)各多宽、用什么字体量。菜单栏的宽度、字体都在设置里,这里订阅了报;触控栏歌词那一格的宽
/// 由系统按功能栏此刻占多宽来分,由 TouchBarLyricsController 量了报(`setTouchBarWidth`)。灵动岛不报:它的歌词画在歌词舞台里,
/// 一句就是一句,放不下先缩小、再跟唱横滚(14-notch-stage.md)。悬浮歌词也不报:新悬浮歌词(歌词舞台)自己折行、缩小;原来那份
/// 预算只剩旧 OBS 页按它断句,随旧 OBS 样式退役(15 章)。
///
/// 这里的宽度和量法必须跟各面判「装不装得下」的那一处一致:触控栏的图层行按词相加(OverlayRowLayout),菜单栏按整串量
/// (MenuBarMarqueeRenderer.presentation)。那边改了,这里同步改。
@MainActor
final class LineLayoutBudgets {
    static let shared = LineLayoutBudgets()
    private var subs: [AnyCancellable] = []
    private let touchBarWidth = CurrentValueSubject<CGFloat, Never>(0)

    /// 量出来的宽度再让出这么多,吸收 SwiftUI 排版取整。
    private static let safety: CGFloat = 1

    private init() {}

    func start() {
        guard subs.isEmpty else { return }
        let s = AppSettings.shared
        let p = PlaybackCoordinator.shared
        // 闭包里只用参数,别回头读 AppSettings:@Published 在 willSet 时发布,那一刻存储属性还是旧值。
        // 菜单栏、触控栏的副行都按这首实际用的那一档报(`PlaybackCoordinator.shownSecondaryLine`,各面本体同一条规则):
        // 整首没有译文 / 读音时换成下一句或只排主行,断句宽度跟画出来的字号、行数对得上。
        // 两种译文排法(只显示译文 / 同一行)都按单行字号断句,同 `AppSettings.menuBarLayoutSecondaryLine`。
        let menuBarLayout: AnyPublisher<LyricSecondaryLine, Never> =
            Publishers.CombineLatest3(s.$menuBarSecondaryLine, s.$menuBarLyricsContent, s.$menuBarTranslationInline)
                .map { secondary, content, inline in
                    let mode = MenuBarLyricText.mode(translationOnly: content == .translation,
                                                     secondary: secondary, inline: inline)
                    return MenuBarLyricText.layoutSecondary(mode: mode, secondary: secondary)
                }
                .eraseToAnyPublisher()
        let menuBarKind = p.shownSecondaryLinePublisher(setting: menuBarLayout, fallback: s.$menuBarSecondaryFallback)
        let touchBarKind = p.shownSecondaryLinePublisher(setting: s.$touchBarSecondaryLine, fallback: s.$touchBarSecondaryFallback)
        subs = [
            Publishers.CombineLatest4(s.$menuBarLyricsWidth, s.$menuBarLyricsFontFamily,
                                      s.$menuBarLyricsFontWeight, s.$menuBarLyricsFontSize)
                .combineLatest(menuBarKind)
                .sink { values, kind in
                    let (width, family, weight, size) = values
                    Self.reportMenuBar(width: width, family: family, weight: weight, size: size, secondary: kind)
                },
            // 整首没有译文 / 读音、选了「只显示歌词」时主行按单行的字号断句。
            Publishers.CombineLatest3(touchBarWidth.removeDuplicates(), s.$touchBarLyricsFontSize, touchBarKind)
                .removeDuplicates { $0 == $1 }
                .sink { width, size, kind in
                    Self.reportTouchBar(width: width, fontSize: size, kind: kind)
                },
        ]
    }

    /// 触控栏歌词那一格此刻的宽(TouchBarLyricsController 报上来);0 = 没启用,不按这一格断句。
    func setTouchBarWidth(_ width: CGFloat) {
        touchBarWidth.send((width * 2).rounded() / 2)
    }

    /// `translation`:量的是译文行(排字语言按译文判,见 `LyricTypesetting`)。
    private static func measurer(_ font: NSFont, translation: Bool = false) -> (String) -> CGFloat {
        { OverlayNaturalWidth.width($0, font: font, translation: translation) }
    }

    private static func fontKey(_ font: NSFont) -> [AnyHashable] { [font.fontName, font.pointSize] }

    /// 菜单栏:一行的宽就是「最大宽度」(进度图标另占,不在里面);单排 / 双排主行字号不同,双排的副行用副行字号。
    /// 判据同 MenuBarMarqueeRenderer.presentation:整串宽超过窗宽半个点才滚。
    private static func reportMenuBar(width: CGFloat, family: String, weight: OverlayFontWeight, size: CGFloat,
                                      secondary: LyricSecondaryLine) {
        let twoRows = secondary.showsSecondaryRow
        let mainFont = twoRows
            ? MenuBarMarqueeRenderer.font(family: family, weight: weight, pointSize: MenuBarLyricRows.mainPointSize)
            : MenuBarMarqueeRenderer.font(family: family, weight: weight, size: size)
        let secondaryFont = MenuBarMarqueeRenderer.font(family: family, weight: weight,
                                                        pointSize: MenuBarLyricRows.secondaryPointSize)
        let main: (String) -> CGFloat = { MenuBarMarqueeRenderer.width(of: $0, font: mainFont) }
        let second = LineLayoutBudget.Row(
            maxWidth: width, measure: { MenuBarMarqueeRenderer.width(of: $0, font: secondaryFont) })
        let secondTranslation = LineLayoutBudget.Row(
            maxWidth: width, measure: { MenuBarMarqueeRenderer.width(of: $0, font: secondaryFont, translation: true) })
        let key: [AnyHashable] = [LyricsSurface.menuBar, (width * 2).rounded(), fontKey(mainFont),
                                  fontKey(secondaryFont), secondary.rawValue]
        report(.menuBar, LineLayoutBudget(
            key: key,
            main: .init(maxWidth: width, measure: main),
            preview: secondary == .nextLine ? second : nil,
            translation: secondary == .translation ? secondTranslation : nil,
            romanization: secondary == .romanization ? second : nil))
    }

    /// 触控栏:主行和副行都占歌词那一格的整宽。那一格是悬浮歌词的图层行、没有描边,量法同悬浮歌词;字体听「字号」,
    /// 副行开着时是两行那两种(`TouchBarLyricsCell.mainFont` / `secondaryFont`)。「短句合并」按放得下就并(那一格很宽,
    /// 见 `LineLayoutBudget.MergeRule.whenFits`)。宽是 0 时撤掉预算,回到一句一行。
    private static func reportTouchBar(width: CGFloat, fontSize: Double, kind: LyricSecondaryLine) {
        guard width > 0 else {
            LocalPlaybackSource.shared.setLineLayoutBudget(nil, for: .touchBar)
            return
        }
        let rowWidth = width - safety
        let main = TouchBarLyricsCell.mainFont(fontSize: fontSize, secondary: kind)
        let secondary = TouchBarLyricsCell.secondaryFont
        let second = LineLayoutBudget.Row(maxWidth: rowWidth, measure: measurer(secondary))
        let secondTranslation = LineLayoutBudget.Row(maxWidth: rowWidth, measure: measurer(secondary, translation: true))
        let key: [AnyHashable] = [LineBreakSurface.touchBar, (rowWidth * 2).rounded(), fontKey(main),
                                  fontKey(secondary), kind.rawValue, LineLayoutBudget.MergeRule.whenFits]
        report(.touchBar, LineLayoutBudget(
            key: key,
            main: .init(maxWidth: rowWidth, measure: measurer(main)),
            preview: kind == .nextLine ? second : nil,
            translation: kind == .translation ? secondTranslation : nil,
            romanization: kind == .romanization ? second : nil,
            mergeRule: .whenFits))
    }

    private static func report(_ surface: LineBreakSurface, _ budget: LineLayoutBudget) {
        guard budget.main.maxWidth > 0 else { return }
        LocalPlaybackSource.shared.setLineLayoutBudget(budget, for: surface)
    }
}
