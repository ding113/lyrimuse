import Foundation

/// 没有时间轴的整页(纯文本歌词、TTML `timing="None"`)怎么排、怎么滚。
///
/// 静态:从视口上方一点开始一行一行往下排,原文的空行(`StageLine.startsStanza`)多空一段,末尾接那几行小字(创作者名单、
/// 「没有时间轴」的说明)。不跟播放走、不高亮哪一行、没有逐字填色,也不自动滚回什么地方:手动滚到哪儿就停在哪儿,
/// 只是不许把整页滚出视口。歌词窗口的舞台(`StageListScene`)认出 `.none` 后按它排。
public enum StageStaticPage {
    public struct Layout: Equatable, Sendable {
        /// 每行行顶的内容坐标(没有手动滚动时,y 向下)。
        public var lineY: [Double]
        /// 末尾小字那一块的行顶。
        public var footerY: Double
        /// 整页内容的底边(有小字时是小字的底边)。
        public var bottom: Double
    }

    /// - Parameters:
    ///   - heights: 每行的高度。
    ///   - startsStanza: 每行前面是不是空行(长度跟 `heights` 不一样时缺的按 false)。第一行前面的空行不算。
    ///   - spacing: 行与行之间的间距。
    ///   - stanzaGap: 空行多空出来的距离。
    ///   - top: 第一行行顶。
    ///   - footerHeight: 末尾小字的高度,0 = 没有。小字跟最后一行之间同样隔一个行距。
    public static func layout(heights: [Double], startsStanza: [Bool], spacing: Double, stanzaGap: Double, top: Double,
                              footerHeight: Double) -> Layout {
        var y = top
        var lineY: [Double] = []
        lineY.reserveCapacity(heights.count)
        for (i, h) in heights.enumerated() {
            if i > 0, i < startsStanza.count, startsStanza[i] { y += stanzaGap }
            lineY.append(y)
            y += max(0, h)
            if i < heights.count - 1 { y += spacing }
        }
        guard footerHeight > 0 else { return Layout(lineY: lineY, footerY: y, bottom: y) }
        let footerY = heights.isEmpty ? top : y + spacing
        return Layout(lineY: lineY, footerY: footerY, bottom: footerY + footerHeight)
    }

    /// 手动滚动的偏移(负 = 内容往上走)夹在 [下限, 0]:往上最多滚到内容底边停在视口高度的 `keepFraction` 处,
    /// 内容不够一屏时只能是 0(第一行永远从同一个地方开始)。非有限数当 0。
    public static func clampedOffset(_ offset: Double, bottom: Double, viewportHeight: Double, keepFraction: Double = 0.75) -> Double {
        guard offset.isFinite else { return 0 }
        let lower = min(0, viewportHeight * keepFraction - bottom)
        return min(0, max(lower, offset))
    }
}
