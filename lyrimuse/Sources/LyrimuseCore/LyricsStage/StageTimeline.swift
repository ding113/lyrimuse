import Foundation

/// 时间线规则的可调参数(窗口和悬浮窗共用一份,放在各自的参数表里)。规则来源见 docs/research/lyrics-rewrite/edge-cases/。
public struct StageTimelineConfig: Codable, Equatable, Sendable {
    /// 间隔 ≥ 这么多毫秒才出间奏点;两行之间短于它时上一行保持高亮到下一行开始(am-lyrics、AMLL 都是 7s)。
    public var instrumentalBreakMinGapMs: Int = 7000
    /// 前奏点:第一行开始得晚于这么多毫秒才出。
    public var introMinMs: Int = 7000
    /// 尾奏点:知道曲长、最后一句唱完后还有这么多毫秒才出(lyra 的规则);0 = 不出。
    public var outroMinMs: Int = 0
    /// 下一行同时开始、或者是最后一行时,唱完再多亮这么久。
    public var lastLineHoldMs: Int = 200
    /// 真重叠:下一行开始后本行还有 ≥ 这么多个词没唱完(am-lyrics 的「拖过去 >1 个词」),滚动才留在本行。
    public var overlapMinTrailingWords: Int = 2
    /// 另加一条:拖过去的部分 ≥ 这么多毫秒(0 = 只看词数)。
    public var overlapMinTrailingMs: Int = 0
    /// 背景人声比主唱多唱 ≥ 这么多毫秒时延续到下一行上方。
    public var backgroundCarryMinMs: Int = 800
    /// 滚动预测提前量 = clamp(下一行起点 − 本行终点, min, max)。
    public var lookAheadMinMs: Int = 350
    public var lookAheadMaxMs: Int = 500
    /// 同时处于「选中」的行数上限(Apple 的 maxSelectedLines);0 = 不设上限。超了只保留最晚开始的这么多行。
    public var maxSelectedLines: Int = 0
    /// 间奏点在间隔开始后多久才出现(前奏不等)。
    public var interludeEnterDelayMs: Int = 500
    /// 能显示的时长不足这么多毫秒就不出点,焦点直接给下一行。
    public var interludeMinVisibleMs: Int = 910
    /// 间奏点开始收起时(结束前这么多毫秒)就把锚交给下一行。
    public var interludeHandoffMs: Int = 500
    /// 滚动分组(better-lyrics):一行触发滚动时,这么多毫秒内要开始的行并进同一次滚动,组内景深都是 0、不错开,
    /// 被并进的行到点不再单独触发滚动。
    public var scrollGroupWindowMs: Int = 540
    /// 被更早开始的长行包住的短行唱完就熄(+lastLineHoldMs),不陪着亮到下一行。
    public var dimsNestedShortLines: Bool = true
    /// 还在唱、离唱完还有超过这么多毫秒的行,顶部不许滚出可视区(lyra)。
    public var partnerProtectMs: Int = 500

    public init() {}
}

/// 一段间奏(含前奏、尾奏):`afterLine` 是它前面那一行(前奏为 −1)。显示区间是 [visibleStartMs, endMs)。
public struct StageInterlude: Equatable, Sendable {
    public var afterLine: Int
    public var startMs: Int
    public var visibleStartMs: Int
    public var endMs: Int

    public init(afterLine: Int, startMs: Int, visibleStartMs: Int, endMs: Int) {
        self.afterLine = afterLine
        self.startMs = startMs
        self.visibleStartMs = visibleStartMs
        self.endMs = endMs
    }
}

/// 滚动锚:对准哪一行,或者哪一段间奏点。
public enum StageFocus: Equatable, Sendable {
    case line(Int)
    case interlude(Int)

    /// 排序用的位置:行 i → i,第 k 段间奏(在 afterLine 之后)→ afterLine + 0.5。
    public func position(in timeline: StageTimeline) -> Double {
        switch self {
        case let .line(i): return Double(i)
        case let .interlude(k): return Double(timeline.interludes[k].afterLine) + 0.5
        }
    }
}

/// 背景人声延续:第 `fromLine` 行的背景人声在主唱唱完、下一行开始后还要唱一阵,挪到下一行主唱上方接着显示。
public struct StageBackgroundCarry: Equatable, Sendable {
    public var fromLine: Int
    /// 延续开始的时刻 = max(本行主唱结束, 下一行开始)。
    public var startMs: Int
    public var endMs: Int
}

/// 整首歌的时间规则,建一次、之后每帧按时间查。都是纯函数,不存播放状态。
public struct StageTimeline: Sendable {
    public let document: StageDocument
    public let config: StageTimelineConfig
    /// 每行亮到什么时候(不含)。
    public let highlightEndMs: [Int]
    /// 每行跟下一行是不是真重叠。
    public let substantialOverlap: [Bool]
    public let interludes: [StageInterlude]
    /// 第 i 行的背景人声能不能延续到第 i+1 行(nil = 不能)。
    public let carries: [StageBackgroundCarry?]
    /// 主唱的起止(滚动、真重叠按它算)。
    public let mainBeginMs: [Int]
    public let mainEndMs: [Int]
    /// 每行所在滚动组的组首。
    public let scrollGroupLeader: [Int]
    /// 每行在哪一侧。
    public let sides: [StageSide]
    public let isDuet: Bool
    private let prefixMaxHighlightEnd: [Int]
    private let begins: [Int]

    public init(document: StageDocument, config: StageTimelineConfig = StageTimelineConfig(),
                groupSide: StageGroupSide = .current) {
        self.document = document
        self.config = config
        let lines = document.lines
        begins = lines.map(\.beginMs)
        mainBeginMs = lines.map(\.mainBeginMs)
        mainEndMs = lines.map(\.mainEndMs)
        let duet = StageDuet.sides(for: document, groupSide: groupSide)
        sides = duet.sides
        isDuet = duet.isDuet

        var overlaps: [Bool] = []
        for (i, line) in lines.enumerated() {
            guard i + 1 < lines.count else {
                overlaps.append(false)
                continue
            }
            overlaps.append(Self.isSubstantialOverlap(line, nextBegin: lines[i + 1].mainBeginMs, config: config))
        }
        substantialOverlap = overlaps

        var ends: [Int] = []
        for i in lines.indices {
            ends.append(Self.highlightEnd(index: i, lines: lines, config: config))
        }
        highlightEndMs = ends
        var prefix: [Int] = []
        var running = Int.min
        for e in ends {
            running = max(running, e)
            prefix.append(running)
        }
        prefixMaxHighlightEnd = prefix

        var leaders: [Int] = []
        var leader = 0
        for i in lines.indices {
            if i == 0 || lines[i].mainBeginMs - lines[leader].mainBeginMs > config.scrollGroupWindowMs { leader = i }
            leaders.append(leader)
        }
        scrollGroupLeader = leaders

        interludes = Self.findInterludes(document, config: config)

        var carryList: [StageBackgroundCarry?] = []
        for (i, line) in lines.enumerated() {
            guard i + 1 < lines.count, let bgEnd = line.backgroundEndMs else {
                carryList.append(nil)
                continue
            }
            let next = lines[i + 1]
            let start = max(line.mainEndMs, next.beginMs)
            let sameSide = duet.sides.indices.contains(i + 1) ? duet.sides[i] == duet.sides[i + 1] : true
            let sameAgent = line.agentID == nil || next.agentID == nil || line.agentID == next.agentID
            if bgEnd - start >= config.backgroundCarryMinMs, sameSide, sameAgent,
               StageDuet.backgroundPlacement(line) == .after {
                carryList.append(StageBackgroundCarry(fromLine: i, startMs: start, endMs: bgEnd))
            } else {
                carryList.append(nil)
            }
        }
        carries = carryList
    }

    // MARK: - 建表规则

    /// 「真重叠」:下一行开始以后,本行还有 ≥ N 个词没唱完(词按空白分,没有空白的 CJK 按音节算),且(可选)主唱拖过去
    /// ≥ M 毫秒。只拖一个尾音不算(时间噪声)。
    static func isSubstantialOverlap(_ line: StageLine, nextBegin: Int, config: StageTimelineConfig) -> Bool {
        guard line.mainEndMs > nextBegin else { return false }
        guard line.mainEndMs - nextBegin >= config.overlapMinTrailingMs else { return false }
        var wordEnds: [Int] = []
        var current: Int?
        for s in line.main {
            current = max(current ?? s.endMs, s.endMs)
            if s.spaceAfter || StageScript.containsHanOrKana(s.text) {
                wordEnds.append(current!)
                current = nil
            }
        }
        if let current { wordEnds.append(current) }
        return wordEnds.filter { $0 > nextBegin }.count >= config.overlapMinTrailingWords
    }

    /// 一行亮到什么时候(am-lyrics 的五条规则,行尾 = 行窗口的结束,含背景人声):
    /// 1. 没有下一行,或下一行起点不晚于本行起点:行尾(+200ms,行尾晚于行首时)。
    /// 2. 背景人声的尾巴晚于 max(主唱尾, 下一行起点):截在 max(主唱尾, 下一行起点),剩下的交给背景人声延续。
    /// 3. 下一行起点早于行尾(重叠):行尾。
    /// 4. 到下一行的间隔 ≥ 7s:行尾。
    /// 5. 其余:保持到下一行起点。
    /// 另加一条(edge-cases/web.md §3):被更早开始的行包住的短行(那一行在本行唱完后还在唱)唱完就熄,不陪着亮到下一行。
    static func highlightEnd(index i: Int, lines: [StageLine], config: StageTimelineConfig) -> Int {
        let line = lines[i]
        let rawEnd = max(line.endMs, line.beginMs)
        guard i + 1 < lines.count, lines[i + 1].beginMs > line.beginMs else {
            return rawEnd > line.beginMs ? rawEnd + config.lastLineHoldMs : rawEnd
        }
        let nextBegin = lines[i + 1].beginMs
        let leadEnd = line.mainEndMs
        if let bgEnd = line.backgroundEndMs, bgEnd > max(leadEnd, nextBegin) {
            return max(leadEnd, nextBegin)
        }
        if rawEnd > line.beginMs {
            if nextBegin < rawEnd { return rawEnd }
            if nextBegin - rawEnd >= config.instrumentalBreakMinGapMs { return rawEnd }
        }
        if config.dimsNestedShortLines {
            var j = i - 1
            while j >= 0, i - j <= 16 {
                if lines[j].mainEndMs > rawEnd { return rawEnd + config.lastLineHoldMs }
                j -= 1
            }
        }
        return max(rawEnd, nextBegin)
    }

    /// 间奏:从「此前所有已开始的行(含背景人声尾巴)的最晚结束」到下一行起点 ≥ 7s。前奏从 0 起,不等;能显示的时长不足
    /// 910ms 的不出。
    static func findInterludes(_ document: StageDocument, config: StageTimelineConfig) -> [StageInterlude] {
        let lines = document.lines
        var out: [StageInterlude] = []
        guard let first = lines.first else { return out }
        func make(after: Int, start: Int, end: Int, delay: Int) -> StageInterlude? {
            let visible = start + delay
            guard end - visible >= config.interludeMinVisibleMs else { return nil }
            return StageInterlude(afterLine: after, startMs: start, visibleStartMs: visible, endMs: end)
        }
        if first.beginMs >= config.introMinMs, let intro = make(after: -1, start: 0, end: first.beginMs, delay: 0) {
            out.append(intro)
        }
        var tail = first.vocalEndMs
        if lines.count > 1 {
            for k in 1..<lines.count {
                let next = lines[k]
                if next.beginMs - tail >= config.instrumentalBreakMinGapMs,
                   let gap = make(after: k - 1, start: tail, end: next.beginMs, delay: config.interludeEnterDelayMs) {
                    out.append(gap)
                }
                tail = max(tail, next.vocalEndMs)
            }
        }
        if config.outroMinMs > 0, let duration = document.durationMs, duration - tail >= config.outroMinMs,
           let outro = make(after: lines.count - 1, start: tail + 300, end: duration - 400, delay: 0) {
            out.append(outro)
        }
        return out
    }

    // MARK: - 按时间查

    /// 最后一个行首 ≤ t 的行;一行都没开始时 −1。
    public func audioIndex(at t: Double) -> Int {
        var lo = 0, hi = begins.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if Double(begins[mid]) <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo - 1
    }

    /// 此刻处于高亮期的行(升序):行首 ≤ t < 高亮结束。不设「锚前 N 行」的窗口;`maxSelectedLines` > 0 时只留最晚开始的那么多行。
    public func activeLines(at t: Double) -> [Int] {
        var i = audioIndex(at: t)
        var out: [Int] = []
        while i >= 0 {
            if Double(prefixMaxHighlightEnd[i]) <= t { break }
            if Double(highlightEndMs[i]) > t { out.append(i) }
            i -= 1
        }
        out.reverse()
        let limit = config.maxSelectedLines
        return limit > 0 && out.count > limit ? Array(out.suffix(limit)) : out
    }

    /// 按主唱起点算的高亮行(滚动用):主唱起点 ≤ t < 高亮结束。提前唱的背景人声不让一行抢先「开始」。
    public func scrollActiveLines(at t: Double) -> [Int] {
        activeLines(at: t).filter { Double(mainBeginMs[$0]) <= t }
    }

    /// 滚动预测提前量:clamp(下一行起点 − 本行行尾, 350, 500)ms。重叠时差值为负,取下限。
    public func lookAheadMs(at t: Double) -> Double {
        let cur = audioIndex(at: t)
        let lines = document.lines
        guard cur >= 0, cur + 1 < lines.count else { return Double(config.lookAheadMinMs) }
        let spacing = Double(lines[cur + 1].beginMs - lines[cur].endMs)
        return min(Double(config.lookAheadMaxMs), max(Double(config.lookAheadMinMs), spacing))
    }

    /// t 落在哪一段间奏的显示区间里(画点用)。
    public func interlude(at t: Double) -> Int? {
        interludes.firstIndex { Double($0.visibleStartMs) <= t && t < Double($0.endMs) }
    }

    /// 间奏点占着锚的区间:出现到开始收起(结束前 `interludeHandoffMs`)。
    public func interludeFocus(at t: Double) -> Int? {
        interludes.firstIndex {
            Double($0.visibleStartMs) <= t && t < Double($0.endMs - config.interludeHandoffMs)
        }
    }

    /// 滚动锚。`t` 是此刻(高亮时钟),`scrollTime` 是带预测提前量的滚动时钟。
    ///
    /// 在预测时刻按主唱起点算的高亮行里取最晚的一行;但更早的一行还在唱、并且跟它的下一行真重叠时留在更早那行。最后换成那一行
    /// 所在滚动组的组首(0.54s 内开始的行并成一次滚动)。没有高亮行时取预测时刻最后开始的那行;间奏点占锚时取间奏点;
    /// 一行都没开始时取第一行。
    public func focus(at t: Double, scrollTime: Double) -> StageFocus? {
        guard !document.lines.isEmpty else { return nil }
        if let k = interludeFocus(at: t) { return .interlude(k) }
        // 间奏点开始收起(结束前 `interludeHandoffMs`)时锚已经交给下一行。
        for gap in interludes where Double(gap.endMs - config.interludeHandoffMs) <= t && t < Double(gap.endMs) {
            let next = gap.afterLine + 1
            if next < document.lines.count { return .line(scrollGroupLeader[next]) }
        }
        let predictive = scrollActiveLines(at: scrollTime)
        guard let latest = predictive.last else {
            // 没有高亮行(重叠、嵌套的行都唱完了,下一行还没到):留在最后熄灭的那一行,不退回早就唱完的短行。
            var idx = audioIndex(at: scrollTime)
            while idx > 0, Double(mainBeginMs[idx]) > scrollTime { idx -= 1 }
            guard idx >= 0 else { return .line(0) }
            var best = idx
            var j = idx - 1
            while j >= 0, idx - j <= 16 {
                if highlightEndMs[j] > highlightEndMs[best] { best = j }
                j -= 1
            }
            return .line(scrollGroupLeader[best])
        }
        var anchor = latest
        for i in predictive where i < latest {
            if Double(mainEndMs[i]) > t, substantialOverlap[i] {
                anchor = i
                break
            }
        }
        return .line(scrollGroupLeader[anchor])
    }

    /// 景深为 0 的行区间:锚所在的滚动组、此刻所有高亮行,以及它们之间的行(唱完了还夹在中间的行不缩小、不模糊)。
    public func focusRange(focus: StageFocus?, active: [Int]) -> ClosedRange<Int>? {
        var lo = Int.max, hi = Int.min
        if case let .line(a)? = focus {
            lo = a
            hi = a
            var j = a + 1
            while j < scrollGroupLeader.count, scrollGroupLeader[j] == a {
                hi = j
                j += 1
            }
        }
        if let first = active.first { lo = min(lo, first) }
        if let last = active.last { hi = max(hi, last) }
        return lo <= hi ? lo...hi : nil
    }

    /// 还在唱、离唱完还有超过 `partnerProtectMs` 的高亮行里最早的一行:它的顶部不许滚出可视区。
    public func protectedLine(at t: Double) -> Int? {
        activeLines(at: t).first { Double(mainEndMs[$0]) - t > Double(config.partnerProtectMs) && Double(mainBeginMs[$0]) <= t }
    }

    /// 背景人声展开与否:锚行,加上预测时刻还有没唱完的背景人声的高亮行。被延续到下一行的那一刻起收起。
    public func backgroundExpanded(line i: Int, t: Double, scrollTime: Double, focus: StageFocus?) -> Bool {
        let line = document.lines[i]
        guard !line.background.isEmpty else { return false }
        if let carry = carries[i], isCarryActive(carry, t: t, scrollTime: scrollTime) { return false }
        let active = activeLines(at: t)
        if case .line(i)? = focus, active.contains(i) || Double(line.beginMs) <= scrollTime { return true }
        guard let bgEnd = line.backgroundEndMs, Double(bgEnd) > t else { return false }
        return active.contains(i) || activeLines(at: scrollTime).contains(i)
    }

    /// 延续中的背景人声:主唱唱完、下一行开始(按预测时刻)、背景人声还没唱完、下一行还没结束。
    public func isCarryActive(_ carry: StageBackgroundCarry, t: Double, scrollTime: Double) -> Bool {
        let lines = document.lines
        let next = carry.fromLine + 1
        guard next < lines.count else { return false }
        return Double(lines[next].beginMs) <= scrollTime
            && Double(lines[carry.fromLine].mainEndMs) <= max(t, Double(lines[next].beginMs))
            && Double(carry.endMs) > t
            && t < Double(highlightEndMs[next])
    }

    /// 挂在第 `line` 行上方的延续背景人声(来自上一行),此刻显不显示。
    public func incomingCarry(line: Int, t: Double, scrollTime: Double) -> StageBackgroundCarry? {
        guard line > 0, let carry = carries[line - 1], isCarryActive(carry, t: t, scrollTime: scrollTime) else { return nil }
        return carry
    }

    /// 间奏点跟哪一侧对齐:跟它后面那一行同侧。
    public func interludeSide(_ k: Int) -> StageSide {
        let next = interludes[k].afterLine + 1
        return sides.indices.contains(next) ? sides[next] : .start
    }
}
