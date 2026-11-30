import Foundation
import LyrimuseCore

/// 「今天 / 昨天 / 8月16日」这套日期分隔行文案,和 HH:mm 时间戳格式化(播放次数明细浮层用;原先也给旧歌词窗口的
/// 「播放记录」面板用,共用一份,不各写一份让列表的日期分组标准跑偏)。
///
/// 分隔行**刻意不带条数** —— 一页可能只有一部分数据,写「今天 · 12 首」容易被读成
/// 全天真值。
enum RelativeDayFormat {
    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    /// 跟 App 界面语言走:系统语言跟界面语言不一样时,日期写法也跟着界面。
    private static var dayFormatterCache: (id: String, formatter: DateFormatter)?
    private static var dayFormatter: DateFormatter {
        let locale = L10n.locale
        if let cached = dayFormatterCache, cached.id == locale.identifier { return cached.formatter }
        let f = DateFormatter()
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate("Md")
        dayFormatterCache = (locale.identifier, f)
        return f
    }

    static func dayLabel(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return L10n.t("今天") }
        if cal.isDateInYesterday(date) { return L10n.t("昨天") }
        return dayFormatter.string(from: date)
    }
}
