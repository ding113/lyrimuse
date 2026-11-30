import Foundation
import LyrimuseCore

/// 字体那一截摘要:「较粗 31pt」/「PingFang SC 较粗 31pt」。用的是系统字体(默认)时不报字体名,只报粗细和字号:
/// 「系统字体」四个字占掉胶囊上大半截摘要宽度,却是绝大多数人的恒定值。灵动岛编辑台「字体」按钮的摘要读它
/// (`NotchEditorStage`)。原来跟旧悬浮歌词「OBS 输出样式」那一大套设置行同住 `OverlayStyleSettingsRows.swift`,
/// 那一套随旧 OBS 样式退役(15 章),只留这一个还有人用的。
@MainActor
enum OverlayStyleSummary {
    /// 换了字体时字体名在前(复用 `FontFamilyPicker.displayName`,含「未安装」标记),中间是粗细的显示名,末尾字号。
    /// 空串就是系统字体,判据跟 `FontFamilyPicker.displayName` 同一个。
    static func fontText(family: String, weight: OverlayFontWeight, size: Int) -> String {
        let sizeText = String(format: L10n.t("%@pt"), "\(size)")
        guard !family.isEmpty else { return "\(weight.displayName) \(sizeText)" }
        return "\(FontFamilyPicker.displayName(for: family)) \(weight.displayName) \(sizeText)"
    }
}
