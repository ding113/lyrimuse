import AppKit
import SwiftUI

/// 能点开简介的一段文字(菜单栏面板的歌名 / 歌手 / 专辑)。有简介时:指针移上去换成手形光标、
/// 字色提到 `hoverColor`、加下划线,点了执行 `action`;没有简介时就是一段普通文字,不给任何「能点」的暗示。
/// 悬停变色、下划线都是瞬时的,不加补间。
struct EditorialLinkText: View {
    let text: String
    let available: Bool
    let restColor: Color
    let hoverColor: Color
    let hint: String
    let action: () -> Void
    @State private var hovered = false
    /// 手形光标是 push 上去的,离开 / 失效 / 消失时必须 pop 回去,成对。
    @State private var cursorPushed = false

    var body: some View {
        let lit = available && hovered
        Text(verbatim: text)
            .underline(lit)
            .foregroundStyle(lit ? hoverColor : restColor)
            .contentShape(Rectangle())
            .onTapGesture { if available { action() } }
            .onHover { inside in
                hovered = inside
                syncCursor()
            }
            .onChange(of: available) { _, _ in syncCursor() }
            .onDisappear {
                if cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
            .accessibilityAddTraits(available ? .isButton : [])
            .accessibilityHint(available ? hint : "")
            // onTapGesture 不接辅助功能的「按下」:报了按钮特征就得同时给这个动作,否则 VoiceOver 按下去没反应。
            .accessibilityAction { if available { action() } }
    }

    private func syncCursor() {
        let wants = available && hovered
        if wants, !cursorPushed {
            NSCursor.pointingHand.push()
            cursorPushed = true
        } else if !wants, cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
}
