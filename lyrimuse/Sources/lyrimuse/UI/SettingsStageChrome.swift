import AppKit
import SwiftUI

// 设置页几处编辑台共用的小件(原来写在旧悬浮歌词的编辑台 / 抽屉文件里,旧悬浮歌词退役时挪出来):浮层封顶用的测量点、
// 「全部设置」抽屉头上那串组名。

/// 量"舞台上沿到屏幕可用区顶"还剩多高,给浮层封顶用。点开时现量(窗口可能被拖到任何位置)。
@MainActor
final class StageTopProbe {
    weak var view: NSView?

    /// 浮层外框(箭头 + 边距)与菜单栏之间再留的余量。别往小调:浮层最终顶边一贴到系统允许的上边界,NSPopover 就改成
    /// 顶边钉住往下展开(看起来从上面落下来),还会在顶上露出一截底色(14 章决策 82)。
    private static let chromeAllowance: CGFloat = 72
    /// 太矮的浮层没法用;真到这一步说明窗口顶到了屏幕最上面,只能让系统翻下来。
    private static let minimumHeight: CGFloat = 160

    /// `rowOffset`:浮层挂的那一行比舞台上沿高多少,上方可用空间相应少这么多。
    func popoverHeightLimit(rowOffset: CGFloat = 0) -> CGFloat {
        let fallback = SettingsPopoverMetrics.defaultMaxHeight
        guard let view, let window = view.window, let screen = window.screen ?? NSScreen.main else { return fallback }
        let rectInScreen = window.convertToScreen(view.convert(view.bounds, to: nil))
        let space = screen.visibleFrame.maxY - rectInScreen.maxY - rowOffset - Self.chromeAllowance
        return max(Self.minimumHeight, min(fallback, space))
    }
}

/// 挂在舞台上沿的测量点(悬浮歌词、灵动岛两个编辑台共用)。
struct StageTopProbeView: NSViewRepresentable {
    let probe: StageTopProbe

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        probe.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        probe.view = nsView
    }
}

/// 「全部设置」抽屉折起来时标题右边那一串组名(各抽屉的组名跟它展开后的卡片顺序一致),不点开也知道里面有什么。
struct AllSettingsGroupNames: View {
    let text: String

    init(text: String) { self.text = text }
    init(_ names: [String]) { text = names.joined(separator: " · ") }

    var body: some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
    }
}
