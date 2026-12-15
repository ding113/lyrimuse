import Foundation

/// 时间线规则的可调参数(窗口和悬浮窗共用一份,放在各自的参数表里)。数值照 Apple Music:原版 Lyrimuse 对着 macOS「音乐」
/// 录屏拟合的优先(docs/research/lyrics-rewrite/16-am-parity-audit.md、17-am-parity-timing.md),我们自己的边界处理在那之上补。
public struct StageTimelineConfig: Codable, Equatable, Sendable {
    /// 间奏:此前所有已开始的行(含背景人声尾巴)唱完,到下一句行首 ≥ 这么多毫秒才出点(原版 `GapRule.minGapMs`)。
    public var instrumentalBreakMinGapMs: Int = 6000
    /// 前奏:第一句行首 ≥ 这么多毫秒才出点(原版 `GapRule.minIntroMs`)。
    public var introMinMs: Int = 5000
    /// 逐行歌词不知道上一行唱到几点(行尾就是下一行行首)时:两行行首相隔 ≥ 这么多毫秒才算间奏,并假定上一行唱了间隔的
    /// 三分之一、最多 `plainAssumedSingingCapMs`(原版 `GapRule.minPlainIntervalMs` / `plainAssumedSingingCapMs`)。
    public var plainIntervalMinMs: Int = 15000
    public var plainAssumedSingingCapMs: Int = 8000
    /// 尾奏点:知道曲长、最后一句唱完后还有这么多毫秒才出(lyra 的规则);0 = 不出(原版没有尾奏点)。
    public var outroMinMs: Int = 0
    /// 真重叠:下一行开始后本行还有 ≥ 这么多个词没唱完(am-lyrics 的「拖过去 >1 个词」),锚才留在本行(审计第 7 条,先维持)。
    public var overlapMinTrailingWords: Int = 2
    /// 另加一条:拖过去的部分 ≥ 这么多毫秒(0 = 只看词数)。
    public var overlapMinTrailingMs: Int = 0
    /// 背景人声比主唱多唱、拖进下一行 ≥ 这么多毫秒时延续到下一行上方(只在 `carriesBackgroundToNextLine` 开着时)。
    public var backgroundCarryMinMs: Int = 800
    /// 把拖进下一行的背景人声挪到下一行上方接着显示(am-lyrics 的做法),原行在主唱唱完、下一行开始时就退场。默认关:AM 的背景
    /// 人声没唱完,这一行就不算唱完,原行留着、背景人声唱完才退(原版拟合:一行的结束 = max(主唱最晚的字, 背景人声最晚的字),
    /// 17-am-parity-timing.md 第四轮)。
    public var carriesBackgroundToNextLine: Bool = false
    /// 背景人声越过下一句主唱开头 ≥ 这么多毫秒算真重叠:锚留在这一行,背景人声唱完才滚(原版 `overlapBackgroundMinMs`;
    /// 背景人声是人工逐字对过的,越界就是真在唱)。不到这么多的越界当时间噪声,锚照常给下一句,这一行照样亮到背景人声唱完。
    public var overlapBackgroundMinMs: Int = 100
    /// 同时处于「选中」(含已选中未开唱)的行数上限(AM `maxSelectedLines`);0 = 不设上限。超了只留最晚开始的那么多行。
    /// AM 的值不知道:原版同时亮的是当前行加往前最多三行重叠的行,先取 4。
    public var maxSelectedLines: Int = 4
    /// 间奏点在上一句唱完后多久才出现(原版 `GapRule.tailMarginMs`);这段时间里上一句还是选中的。前奏不等。
    public var interludeEnterDelayMs: Int = 1200
    /// 能显示的时长(出现到交出锚)不足这么多毫秒就不出点。
    public var interludeMinVisibleMs: Int = 910
    /// 下一句行首前这么多毫秒点开始收起、锚交给下一句(原版 `GapRule.leadMs`):下一句先滚到锚位(已选中未开唱),
    /// 开唱时只染色、不再滚动。
    public var interludeHandoffMs: Int = 800
    /// 还在唱、离唱完还有超过这么多毫秒的行,顶部不许滚出可视区(lyra);0 = 关。会挪锚,录屏看 AM 不这样就关(审计第 7 条)。
    public var partnerProtectMs: Int = 500
    /// 提前换句(毫秒):下一句行首前这么久就选中它、锚交给它;0 = 关(「唱完即滚」,AM 的做法)。只给平时看不到下一句的悬浮歌词用
    /// (用户定):一次只放一句,到行首才换就来不及读。只提前下一句的进,不提前上一句的出:上一句照样亮到唱完、填色按
    /// 原来的速度走完,让到新的一句上方(`overlayLines` 的 `lingering`)。
    public var lineChangeLeadMs: Int = 0
    /// 提前换句时,上一句至少先在主位放到它那一段(换进来到下一句行首)的这个比例:短句连着来时不至于刚到主位就让开。
    public var lineChangeLeadMinShown: Double = 0.55
    /// 让位的上一句唱完后再留这么久(毫秒)才开始淡出:这条时间线走的是高亮时钟,比声音早 `animationHeadstart`,到点就淡的话耳朵里
    /// 它还没唱完。
    public var lineChangeLingerTailMs: Int = 150

    public init() {}
}

/// 一段间奏(含前奏、尾奏):`afterLine` 是它前面那一行(前奏为 −1)。
///
/// - `[visibleStartMs, handoffMs)`:点出现、占着锚和一排的区间;
/// - `handoffMs`:点开始收起(原版 0.45 s 缩到 0.4 并淡出),同一刻锚交给下一句;
/// - `endMs`:下一句行首(尾奏是曲末前一点)。
public struct StageInterlude: Equatable, Sendable {
    public var afterLine: Int
    /// 间奏从这里算起:此前所有已开始的行唱完(前奏为 0)。
    public var startMs: Int
    public var visibleStartMs: Int
    public var handoffMs: Int
    public var endMs: Int

    /// `handoffMs` 不给时等于 `endMs`。
    public init(afterLine: Int, startMs: Int, visibleStartMs: Int, endMs: Int, handoffMs: Int? = nil) {
        self.afterLine = afterLine
        self.startMs = startMs
        self.visibleStartMs = visibleStartMs
        self.endMs = endMs
        self.handoffMs = min(endMs, handoffMs ?? endMs)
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

/// 一行此刻处于什么状态(Apple 的 selected / selectedUpcoming / deselected)。
public enum StageLineRole: String, Codable, Equatable, Sendable {
    /// 正在唱(selected):已选中,行首 ≤ t。
    case selected
    /// 已选中、还没开唱(selectedUpcoming):已经滚到锚位(或跟正在唱的行一起被选中),行首还没到。
    case selectedUpcoming
    /// 非当前行(deselected)。
    case deselected
}

/// 一行此刻的状态。样子怎么画由样式那边定(17-am-parity-timing.md §0)。
public struct StageLineState: Equatable, Sendable {
    public var role: StageLineRole
    /// 带符号的距离(行):选中的两种都是 0;上方已唱过的为负(−1 = 紧挨着的上一行),下方还没唱到的为正。间奏点占锚时它那一格
    /// 算 0,前一行 −1、后一行 +1;开场(第一句还没被选中)时第一句 +1。不封顶,用的一方自己封顶。
    public var distance: Int
    /// 这一行是不是滚动锚(对准 selectedLinePosition 的那一行)。
    public var isFocus: Bool

    public init(role: StageLineRole, distance: Int, isFocus: Bool = false) {
        self.role = role
        self.distance = distance
        self.isFocus = isFocus
    }

    public var isSelected: Bool { role != .deselected }
    /// 上方已唱过的非当前行。
    public var isAbove: Bool { role == .deselected && distance < 0 }
    /// 下方还没唱到的非当前行。
    public var isBelow: Bool { role == .deselected && distance > 0 }

    /// 下方紧挨着的非当前行(没有更多信息时的默认)。
    public static let below = StageLineState(role: .deselected, distance: 1)
}

/// 一帧的时间线状态:锚、选中的行、每行的状态、占锚的间奏点。纯值,场景每帧求一次(`StageTimeline.frame`)。
public struct StageFrame: Equatable, Sendable {
    /// 求值用的时刻(高亮时钟,已加 animationHeadstart);连续播放时不往回走。
    public var timeMs: Double
    /// 滚动锚。
    public var focus: StageFocus?
    /// 开场:第一句还没被选中。第一句放在 firstLineStartingPosition(有前奏点时点在它上面)。
    public var isOpening: Bool
    /// 选中的行(含已选中未开唱),升序。
    public var selected: [Int]
    /// 每行的状态,下标同 document.lines。
    public var lines: [StageLineState]
    /// 占着锚的间奏点(第几段)。
    public var focusedInterlude: Int?

    public init(timeMs: Double, focus: StageFocus?, isOpening: Bool, selected: [Int], lines: [StageLineState],
                focusedInterlude: Int?) {
        self.timeMs = timeMs
        self.focus = focus
        self.isOpening = isOpening
        self.selected = selected
        self.lines = lines
        self.focusedInterlude = focusedInterlude
    }

    /// 第 i 行的状态(越界时按下方非当前行)。
    public func state(_ i: Int) -> StageLineState {
        lines.indices.contains(i) ? lines[i] : .below
    }

    /// 锚在哪一行(锚是间奏点、或者没有锚时 nil)。
    public var focusLine: Int? {
        if case let .line(i)? = focus { return i }
        return nil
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
///
/// 每行的「选中」区间 `[selectStartMs, selectEndMs)`(17-am-parity-timing.md §1):
/// - 进:逐字歌词「唱完即滚」——上一句唱完、下一句行首两者取早(原版拟合 AM),这时下一句滚到锚位、处于已选中未开唱;
///   同时开始的几行一起进;前面有间奏点时在点收起那一刻(下一句行首前 0.8 s)进;整首逐行时到行首才进(审计第 5 条)。
/// - 出:唱完就退成上方那一行(审计第 3 条);后面跟着间奏时等点出现(唱完后 1.2 s)才退;整首逐行时下一句进的时候退(行尾比下一句
///   行首还晚的叠唱,唱完才退);
///   最后一行一直选中(原版)。
/// 「唱完」= 主唱和背景人声都唱完(原版拟合:一行的结束 = max(主唱最晚的字, 背景人声最晚的字)):背景人声还在唱,这一行就还是
/// 正在唱的样子、背景人声不收;下一句没开始就不滚,下一句先开始了就两行一起选中,背景人声越过下一句开头 ≥100ms 时锚留在这一行、
/// 背景人声唱完才滚。
public struct StageTimeline: Sendable {
    public let document: StageDocument
    public let config: StageTimelineConfig
    /// 每行进入「选中」的时刻(单调不减)。
    public let selectStartMs: [Int]
    /// 每行退出「选中」、退成上方那一行的时刻;一直选中是 `Int.max`。
    public let selectEndMs: [Int]
    /// 每行唱完的时刻:主唱和背景人声里最晚的结束;打开背景人声延续(`carriesBackgroundToNextLine`)、挪到下一行的截在
    /// max(主唱尾, 下一行行首)。
    public let lineEndMs: [Int]
    /// 每行跟下一行是不是真重叠。
    public let substantialOverlap: [Bool]
    public let interludes: [StageInterlude]
    /// 第 i 行的背景人声能不能延续到第 i+1 行(nil = 不能)。
    public let carries: [StageBackgroundCarry?]
    /// 主唱的起止(真重叠、守住还在唱的行按它算)。
    public let mainBeginMs: [Int]
    public let mainEndMs: [Int]
    /// 每行在哪一侧。
    public let sides: [StageSide]
    public let isDuet: Bool
    /// 逐字文档「唱完即滚」;整首逐行时下一句行首才滚。
    public let preScrolls: Bool
    private let prefixMaxSelectEnd: [Int]
    private let begins: [Int]

    public init(document: StageDocument, config: StageTimelineConfig = StageTimelineConfig(),
                groupSide: StageGroupSide = .current) {
        self.document = document
        self.config = config
        let lines = document.lines
        let n = lines.count
        begins = lines.map(\.beginMs)
        mainBeginMs = lines.map(\.mainBeginMs)
        mainEndMs = lines.map(\.mainEndMs)
        let duet = StageDuet.sides(for: document, groupSide: groupSide)
        sides = duet.sides
        isDuet = duet.isDuet
        let preScrolls = document.timing == .word
        self.preScrolls = preScrolls

        var carryList: [StageBackgroundCarry?] = []
        for (i, line) in lines.enumerated() {
            guard i + 1 < n, let bgEnd = line.backgroundEndMs else {
                carryList.append(nil)
                continue
            }
            let next = lines[i + 1]
            let start = max(line.mainEndMs, next.beginMs)
            let sameSide = duet.sides.indices.contains(i + 1) ? duet.sides[i] == duet.sides[i + 1] : true
            let sameAgent = line.agentID == nil || next.agentID == nil || line.agentID == next.agentID
            if config.carriesBackgroundToNextLine, bgEnd - start >= config.backgroundCarryMinMs, sameSide, sameAgent,
               StageDuet.backgroundPlacement(line) == .after {
                carryList.append(StageBackgroundCarry(fromLine: i, startMs: start, endMs: bgEnd))
            } else {
                carryList.append(nil)
            }
        }
        carries = carryList

        // 真重叠:主唱拖过去 ≥2 个词,或者背景人声越过下一句开头 ≥ overlapBackgroundMinMs(挪到下一行的背景人声不算,它跟着下一行走)。
        var overlaps: [Bool] = []
        for (i, line) in lines.enumerated() {
            guard i + 1 < n else {
                overlaps.append(false)
                continue
            }
            let nextBegin = lines[i + 1].mainBeginMs
            let mainOverlap = Self.isSubstantialOverlap(line, nextBegin: nextBegin, config: config)
            let backgroundOverlap = carryList[i] == nil
                && (line.backgroundEndMs.map { $0 - nextBegin >= config.overlapBackgroundMinMs } ?? false)
            overlaps.append(mainOverlap || backgroundOverlap)
        }
        substantialOverlap = overlaps

        let gaps = Self.findInterludes(document, config: config)
        interludes = gaps

        var ends: [Int] = []
        for (i, line) in lines.enumerated() {
            if carryList[i] != nil, i + 1 < n {
                ends.append(max(line.mainEndMs, lines[i + 1].beginMs))
            } else {
                ends.append(max(line.vocalEndMs, line.beginMs))
            }
        }
        lineEndMs = ends

        var gapAfter: [Int: Int] = [:]
        for (k, gap) in gaps.enumerated() where gapAfter[gap.afterLine] == nil { gapAfter[gap.afterLine] = k }

        var starts = [Int](repeating: 0, count: n)
        // 不提前时各行该进来的时刻:整首逐行时上一句按它退场,提前换句不让上一句早退。
        var naturalStarts = starts
        let changeLead = max(0, config.lineChangeLeadMs)
        for i in 0..<n {
            let begin = lines[i].beginMs
            var s: Int
            if let k = gapAfter[i - 1] {
                s = gaps[k].handoffMs
            } else if i == 0 || !preScrolls {
                s = begin
            } else if begin <= lines[i - 1].beginMs {
                s = starts[i - 1]
            } else {
                s = min(ends[i - 1], begin)
            }
            s = min(s, begin)
            naturalStarts[i] = i > 0 ? max(s, naturalStarts[i - 1]) : s
            if changeLead > 0, i > 0 {
                let prev = lines[i - 1].beginMs
                if begin <= prev {
                    s = min(s, starts[i - 1])
                } else if gapAfter[i - 1] == nil {
                    // 上一句开唱之前、在主位放够之前不换。
                    let shown = starts[i - 1] + Int(Double(begin - starts[i - 1]) * config.lineChangeLeadMinShown)
                    s = min(s, max(begin - changeLead, shown, prev))
                }
            }
            if i > 0 { s = max(s, starts[i - 1]) }
            starts[i] = s
        }
        selectStartMs = starts

        var finishes = [Int](repeating: Int.max, count: n)
        var i = n - 1
        while i >= 0 {
            if let k = gapAfter[i] {
                finishes[i] = gaps[k].visibleStartMs
            } else if i == n - 1 {
                finishes[i] = Int.max
            } else if preScrolls {
                finishes[i] = ends[i]
            } else {
                // 整首逐行:下一句进来时退(背景人声还没唱完就等它唱完);同时开始的几行一起退。来源给了行尾、比下一句行首还晚的,
                // 是两个人叠着唱:两句一起亮,各自唱完各自退。
                finishes[i] = lines[i + 1].beginMs <= lines[i].beginMs
                    ? finishes[i + 1] : max(naturalStarts[i + 1], lines[i].backgroundEndMs ?? Int.min, ends[i])
            }
            i -= 1
        }
        selectEndMs = finishes
        var prefix: [Int] = []
        var running = Int.min
        for e in finishes {
            running = max(running, e)
            prefix.append(running)
        }
        prefixMaxSelectEnd = prefix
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
            let end = max(current ?? s.endMs, s.endMs)
            current = end
            if s.spaceAfter || StageScript.containsHanOrKana(s.text) {
                wordEnds.append(end)
                current = nil
            }
        }
        if let current { wordEnds.append(current) }
        return wordEnds.filter { $0 > nextBegin }.count >= config.overlapMinTrailingWords
    }

    /// 间奏(原版 `GapRule`,窗口两端留余量):
    /// - 前奏:第一句行首 ≥ 5 s,从 0 起就出点,第一句行首前 0.8 s 交出锚;
    /// - 间奏:此前所有已开始的行(含背景人声尾巴)的最晚结束到下一句行首 ≥ 6 s,唱完后 1.2 s 出点,下一句行首前 0.8 s 交出锚;
    /// - 逐行、不知道上一行唱到几点(行尾就是下一行行首):两行行首相隔 ≥ 15 s,假定上一行唱了间隔的三分之一(最多 8 s),
    ///   从那里出点;
    /// - 尾奏(默认关):最后一句唱完后还有 `outroMinMs`。
    /// 能显示的时长(出现到交出锚)不足 910ms 的不出。
    static func findInterludes(_ document: StageDocument, config: StageTimelineConfig) -> [StageInterlude] {
        let lines = document.lines
        var out: [StageInterlude] = []
        guard let first = lines.first, document.timing != .none else { return out }
        func make(after: Int, start: Int, visible: Int, end: Int, handoff: Int) -> StageInterlude? {
            guard handoff - visible >= config.interludeMinVisibleMs else { return nil }
            return StageInterlude(afterLine: after, startMs: start, visibleStartMs: visible, endMs: end, handoffMs: handoff)
        }
        let lead = config.interludeHandoffMs
        if first.beginMs >= config.introMinMs,
           let intro = make(after: -1, start: 0, visible: 0, end: first.beginMs, handoff: first.beginMs - lead) {
            out.append(intro)
        }
        var tail = first.vocalEndMs
        if lines.count > 1 {
            for k in 1..<lines.count {
                let prev = lines[k - 1]
                let next = lines[k]
                if prev.lineSynced, prev.endMs >= next.beginMs {
                    // 逐行、不知道上一行唱到几点。
                    let interval = next.beginMs - prev.beginMs
                    if interval >= config.plainIntervalMinMs {
                        let assumedEnd = prev.beginMs + min(interval / 3, config.plainAssumedSingingCapMs)
                        if let gap = make(after: k - 1, start: assumedEnd, visible: assumedEnd, end: next.beginMs,
                                          handoff: next.beginMs - lead) {
                            out.append(gap)
                        }
                    }
                } else if next.beginMs - tail >= config.instrumentalBreakMinGapMs,
                          let gap = make(after: k - 1, start: tail, visible: tail + config.interludeEnterDelayMs, end: next.beginMs,
                                         handoff: next.beginMs - lead) {
                    out.append(gap)
                }
                tail = max(tail, next.vocalEndMs)
            }
        }
        if config.outroMinMs > 0, let duration = document.durationMs, duration - tail >= config.outroMinMs,
           let outro = make(after: lines.count - 1, start: tail + 300, visible: tail + 300, end: duration - 400, handoff: duration - 400) {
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

    /// 最后一个进过「选中」(selectStart ≤ t)的行;还没有时 −1。
    public func lastSelectStart(atOrBefore t: Double) -> Int {
        var lo = 0, hi = selectStartMs.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if Double(selectStartMs[mid]) <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo - 1
    }

    /// 此刻选中的行(含已选中未开唱),升序:selectStart ≤ t < selectEnd。`maxSelectedLines` > 0 时只留最晚开始的那么多行。
    public func selectedLines(at t: Double) -> [Int] {
        var i = lastSelectStart(atOrBefore: t)
        var out: [Int] = []
        while i >= 0 {
            if Double(prefixMaxSelectEnd[i]) <= t { break }
            if Double(selectEndMs[i]) > t { out.append(i) }
            i -= 1
        }
        out.reverse()
        let limit = config.maxSelectedLines
        return limit > 0 && out.count > limit ? Array(out.suffix(limit)) : out
    }

    /// 此刻正在唱的行(选中、行首 ≤ t),升序。
    public func activeLines(at t: Double) -> [Int] {
        selectedLines(at: t).filter { Double(begins[$0]) <= t }
    }

    /// t 落在哪一段间奏点的显示区间里:出现到下一句行首(点在交出锚之后还要收起一会儿)。
    public func interlude(at t: Double) -> Int? {
        interludes.firstIndex { Double($0.visibleStartMs) <= t && t < Double($0.endMs) }
    }

    /// 间奏点占着锚(也占着一排)的区间:出现到交出锚。
    public func interludeFocus(at t: Double) -> Int? {
        interludes.firstIndex { Double($0.visibleStartMs) <= t && t < Double($0.handoffMs) }
    }

    /// 第 k 段间奏点此刻在不在排版里占一排(出现到交出锚)。
    public func interludeHoldsRow(_ k: Int, at t: Double) -> Bool {
        guard interludes.indices.contains(k) else { return false }
        return Double(interludes[k].visibleStartMs) <= t && t < Double(interludes[k].handoffMs)
    }

    /// 锚的排序位置;锚不属于这条时间线(换了文档)时 nil。
    public func position(of focus: StageFocus) -> Double? {
        switch focus {
        case let .line(i): return document.lines.indices.contains(i) ? Double(i) : nil
        case let .interlude(k): return interludes.indices.contains(k) ? Double(interludes[k].afterLine) + 0.5 : nil
        }
    }

    /// 这一刻的整份状态。`previous` 是上一帧(同一条时间线);`jumped` 是这一帧时钟硬跳了(跳转、换歌、点按)。
    ///
    /// 连续播放时状态不往回走:求值时刻取 max(t, 上一帧的时刻),时钟的小幅回调只让扫线退一点,不会让锚、选中的行倒回去。
    public func frame(at rawT: Double, previous: StageFrame? = nil, jumped: Bool = false) -> StageFrame {
        let lines = document.lines
        let n = lines.count
        let continuous = !jumped && previous.map { $0.lines.count == n } == true
        var t = rawT.isFinite ? rawT : (previous?.timeMs ?? 0)
        if continuous, let previous, previous.timeMs > t { t = previous.timeMs }
        guard n > 0 else {
            return StageFrame(timeMs: t, focus: nil, isOpening: false, selected: [], lines: [], focusedInterlude: nil)
        }
        let selected = selectedLines(at: t)
        let opening = Double(selectStartMs[0]) > t
        var focus: StageFocus
        if let k = interludeFocus(at: t) {
            focus = .interlude(k)
        } else if opening {
            focus = .line(0)
        } else if let latest = selected.last {
            // 锚跟最晚选中的那一行;更早的一行还在唱(主唱或背景人声)、并且跟它的下一行真重叠时留在更早那行(am-lyrics,审计第 7 条
            // 先维持;背景人声越界也算,背景人声唱完才滚)。
            var anchor = latest
            for i in selected where i < latest {
                if Double(begins[i]) <= t, Double(lineEndMs[i]) > t, substantialOverlap[i] {
                    anchor = i
                    break
                }
            }
            focus = .line(anchor)
        } else {
            // 兜底(规则上不会出现):留在最后一个进过选中的行。
            focus = .line(max(0, lastSelectStart(atOrBefore: t)))
        }
        if continuous, let old = previous?.focus, let oldPosition = position(of: old), let newPosition = position(of: focus),
           newPosition < oldPosition {
            focus = old
        }
        var focusedInterlude: Int?
        if case let .interlude(k) = focus { focusedInterlude = k }

        var states = [StageLineState](repeating: .below, count: n)
        let selectedSet = Set(selected)
        switch focus {
        case let .interlude(k):
            // 间奏点那一格是 0:它前面的行在上方,后面的在下方。
            let after = interludes[k].afterLine
            for i in 0..<n { states[i].distance = i <= after ? i - after - 1 : i - after }
        case let .line(a):
            if selected.isEmpty, opening {
                for i in 0..<n { states[i].distance = i + 1 }
            } else {
                let lo = min(selected.first ?? a, a)
                let hi = max(selected.last ?? a, a)
                for i in 0..<n {
                    if i < lo {
                        states[i].distance = i - lo
                    } else if i > hi {
                        states[i].distance = i - hi
                    } else if !selectedSet.contains(i) {
                        // 夹在选中的行中间:唱过的算上方第 1 行,还没进选中的算下方第 1 行。
                        states[i].distance = Double(selectEndMs[i]) <= t ? -1 : 1
                    }
                }
            }
        }
        for i in selected {
            states[i].role = Double(begins[i]) <= t ? .selected : .selectedUpcoming
            states[i].distance = 0
        }
        if case let .line(a) = focus, states.indices.contains(a) { states[a].isFocus = true }
        return StageFrame(timeMs: t, focus: focus, isOpening: opening, selected: selected, lines: states,
                          focusedInterlude: focusedInterlude)
    }

    /// 还在唱(主唱或背景人声)、离唱完还有超过 `partnerProtectMs` 的行里最早的一行:它的顶部不许滚出可视区(lyra)。
    /// `partnerProtectMs` ≤ 0 时关。
    public func protectedLine(at t: Double) -> Int? {
        guard config.partnerProtectMs > 0 else { return nil }
        return activeLines(at: t).first {
            Double(lineEndMs[$0]) - t > Double(config.partnerProtectMs) && Double(mainBeginMs[$0]) <= t
        }
    }

    /// 第 i 行此刻还在唱:行首到了、主唱或背景人声还没唱完(背景人声挪到下一行时截在挪走那一刻)。
    public func isSinging(line i: Int, at t: Double) -> Bool {
        guard lineEndMs.indices.contains(i) else { return false }
        return Double(begins[i]) <= t && t < Double(lineEndMs[i])
    }

    /// 悬浮歌词在时刻 t 放哪几句(锚在第 `a` 行):
    /// - `primary`:主位。当前句,加上一起唱的另一句(真重叠的;没有别的在唱时,同时开始、还没开唱的也算),最多两句,按先后排;
    /// - `lingering`:提前换句(`lineChangeLeadMs`)时已经让出主位、还没唱完的上一句,放在主位上方接着唱完再收。
    /// 还在唱的优先:两句还在唱时,没开唱的这一句先等着,不挤掉它们。
    public func overlayLines(at t: Double, focus a: Int) -> (primary: [Int], lingering: Int?) {
        let selected = selectedLines(at: t).filter { $0 != a }
        let singing = selected.filter { isSinging(line: $0, at: t) }
        if Double(begins[a]) > t, singing.count >= 2 { return (Array(singing.suffix(2)), nil) }
        guard let other = singing.last ?? selected.last(where: { Double(begins[$0]) > t }) else {
            let x = a - 1
            let justFinished = config.lineChangeLeadMs > 0 && x >= 0 && !substantialOverlap[x] && selectStartMs[a] < lineEndMs[x]
                && Double(lineEndMs[x]) <= t && t < Double(lineEndMs[x] + config.lineChangeLingerTailMs)
            return ([a], justFinished ? x : nil)
        }
        if config.lineChangeLeadMs > 0, other < a, begins[other] < begins[a], !substantialOverlap[other] { return ([a], other) }
        return ([min(a, other), max(a, other)], nil)
    }

    /// 背景人声展开与否:行是选中的(正在唱、已选中未开唱都算)就展开,退成非当前行就收起;延续到下一行之后原行也收起。
    public func backgroundExpanded(line i: Int, in frame: StageFrame) -> Bool {
        guard document.lines.indices.contains(i), !document.lines[i].background.isEmpty else { return false }
        if let carry = carries[i], isCarryActive(carry, t: frame.timeMs) { return false }
        return frame.state(i).isSelected
    }

    /// 延续中的背景人声:原行主唱唱完、下一行已经选中(滚到锚位或者在唱)、背景人声还没唱完、下一行还没退场。
    public func isCarryActive(_ carry: StageBackgroundCarry, t: Double) -> Bool {
        let next = carry.fromLine + 1
        guard selectStartMs.indices.contains(next) else { return false }
        return Double(carry.startMs) <= t && t < Double(carry.endMs)
            && Double(selectStartMs[next]) <= t && t < Double(selectEndMs[next])
    }

    /// 挂在第 `line` 行上方的延续背景人声(来自上一行),此刻显不显示。
    public func incomingCarry(line: Int, t: Double) -> StageBackgroundCarry? {
        guard line > 0, carries.indices.contains(line - 1), let carry = carries[line - 1], isCarryActive(carry, t: t) else { return nil }
        return carry
    }

    /// 间奏点跟哪一侧对齐:跟它后面那一行同侧。
    public func interludeSide(_ k: Int) -> StageSide {
        let next = interludes[k].afterLine + 1
        return sides.indices.contains(next) ? sides[next] : .start
    }

    // MARK: - 旧接口(灵动岛的场景还在用;新代码用 `frame`)

    /// 旧的「滚动预测提前量」。换行时机已经在选中区间里(唱完即滚),这里恒为 0。
    public func lookAheadMs(at t: Double) -> Double { 0 }

    /// 旧的锚查询:就是 `frame(at: t).focus`,`scrollTime` 不再用。
    public func focus(at t: Double, scrollTime: Double) -> StageFocus? {
        frame(at: t).focus
    }

    /// 旧的背景人声展开查询:选中的行展开(同 `backgroundExpanded(line:in:)`),`scrollTime`、`focus` 不再用。
    public func backgroundExpanded(line i: Int, t: Double, scrollTime: Double, focus: StageFocus?) -> Bool {
        guard document.lines.indices.contains(i), !document.lines[i].background.isEmpty else { return false }
        if let carry = carries[i], isCarryActive(carry, t: t) { return false }
        return selectedLines(at: t).contains(i)
    }

    /// 旧的延续查询,`scrollTime` 不再用。
    public func isCarryActive(_ carry: StageBackgroundCarry, t: Double, scrollTime: Double) -> Bool {
        isCarryActive(carry, t: t)
    }

    /// 旧的延续查询,`scrollTime` 不再用。
    public func incomingCarry(line: Int, t: Double, scrollTime: Double) -> StageBackgroundCarry? {
        incomingCarry(line: line, t: t)
    }
}
