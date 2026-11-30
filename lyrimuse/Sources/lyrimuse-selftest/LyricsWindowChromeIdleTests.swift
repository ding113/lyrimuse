import Foundation
import LyrimuseCore

/// 「闲置隐藏」的判据(`LyricsWindowChromeIdle`):网页歌词副屏的按钮组、滚动指示条跟它收(原先也管旧歌词窗口的完整布局)。
@MainActor
func checkLyricsWindowChromeIdle() {
    print("\n== 歌词窗口闲置隐藏 ==")
    typealias C = LyricsWindowChromeIdle
    let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    var s = C.State()
    expectEqual(C.isVisible(s, now: t0), false, "闲置隐藏: 指针不在窗里、没刚打开,收着")
    s.revealUntil = t0.addingTimeInterval(C.idleSeconds)
    expectEqual(C.isVisible(s, now: t0.addingTimeInterval(2.9)), true, "闲置隐藏: 刚打开先露 3 秒,指针不在窗里也露")
    expectEqual(C.isVisible(s, now: t0.addingTimeInterval(3)), false, "闲置隐藏: 刚打开那 3 秒过了就收")
    expectEqual(C.nextCheck(s, now: t0), t0.addingTimeInterval(3), "闲置隐藏: 刚打开那段的到期时刻")
    s.pointerInside = true
    s.lastActivity = t0.addingTimeInterval(2)
    expectEqual(C.nextCheck(s, now: t0), t0.addingTimeInterval(5), "闲置隐藏: 两段都在时取晚到期的那个")
    expectEqual(C.isVisible(s, now: t0.addingTimeInterval(4.9)), true, "闲置隐藏: 指针动过后 3 秒内露着")
    expectEqual(C.isVisible(s, now: t0.addingTimeInterval(5)), false, "闲置隐藏: 指针在窗里静止 3 秒收")
    s.held = true
    expectEqual(C.isVisible(s, now: t0.addingTimeInterval(100)), true, "闲置隐藏: 指针停在按钮上 / 面板开着不收")
    expectEqual(C.nextCheck(s, now: t0.addingTimeInterval(100)), nil, "闲置隐藏: 按住不收时不排下一次检查")
    s.held = false
    s.pointerInside = false
    expectEqual(C.isVisible(s, now: t0.addingTimeInterval(4)), false, "闲置隐藏: 指针离开窗口立刻收")
    s.mouseDown = true
    expectEqual(C.isVisible(s, now: t0.addingTimeInterval(100)), true, "闲置隐藏: 按着鼠标(拖音量拖出窗外)不收")
    s.mouseDown = false
    s.voiceOver = true
    expectEqual(C.isVisible(s, now: t0.addingTimeInterval(100)), true, "闲置隐藏: 开着旁白不收")
    s.voiceOver = false
    expectEqual(C.nextCheck(s, now: t0.addingTimeInterval(100)), nil, "闲置隐藏: 收着时不排检查")

    var reopened = C.State()
    reopened.pointerInside = true
    reopened.lastActivity = t0
    reopened.closed()
    expectEqual(reopened.pointerInside || reopened.lastActivity != nil, false, "闲置隐藏: 关窗把指针状态一起复位")
    let shownAt = t0.addingTimeInterval(60)
    expectEqual(reopened.shown(now: shownAt), true, "闲置隐藏: 关了再开,上屏那一刻给刚打开那一段")
    expectEqual(C.isVisible(reopened, now: shownAt.addingTimeInterval(2.9)), true, "闲置隐藏: 关了再开先露 3 秒")
    expectEqual(C.nextCheck(reopened, now: shownAt), shownAt.addingTimeInterval(C.idleSeconds),
                "闲置隐藏: 关了再开排上到期检查(否则指针不进窗就一直露着)")
    expectEqual(C.isVisible(reopened, now: shownAt.addingTimeInterval(3)), false, "闲置隐藏: 关了再开 3 秒后收起")
    expectEqual(reopened.shown(now: shownAt.addingTimeInterval(10)), false, "闲置隐藏: 同一次打开里再报上屏(遮挡变化、视图刷新)不再给那一段")
    expectEqual(C.isVisible(reopened, now: shownAt.addingTimeInterval(10)), false, "闲置隐藏: 再报上屏不把收起的按钮叫回来")
    var fresh = C.State()
    expectEqual(fresh.shown(now: t0), false, "闲置隐藏: 没关过窗的报上屏不算(第一次打开由 attach 给)")
}
