import CoreGraphics
import CoreText
import Foundation
import LyrimuseCore

// 歌词舞台(新歌词引擎)的纯逻辑:TTML 解析、文档模型、时钟、弹簧、时间线规则、填色、运动、排版、参数、可读性。
// 规格见 docs/research/lyrics-rewrite/02-implementation-plan.md §1、§3 与 edge-cases/。用例里的歌词都是合成的。

private func stageFixture(_ name: String) -> String {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/lyrics-stage/\(name)")
    return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
}

private func stageParse(_ text: String) -> StageDocument? {
    try? StageTTMLParser.parse(text)
}

private func approx(_ a: Double, _ b: Double, _ tolerance: Double = 1e-6) -> Bool { abs(a - b) <= tolerance }

func runLyricsStageTests() {
    // ---- 时间 ----
    expectEqual(StageTTMLParser.parseTime("0:12.345"), 12345, "舞台 TTML 时间: m:ss.mmm")
    expectEqual(StageTTMLParser.parseTime("1:02:03.5"), 3_723_500, "舞台 TTML 时间: h:mm:ss.f")
    expectEqual(StageTTMLParser.parseTime("12.345s"), 12345, "舞台 TTML 时间: offset-time 秒")
    expectEqual(StageTTMLParser.parseTime("500ms"), 500, "舞台 TTML 时间: 毫秒")
    expectEqual(StageTTMLParser.parseTime("1.5m"), 90000, "舞台 TTML 时间: 分")
    expectEqual(StageTTMLParser.parseTime("3"), 3000, "舞台 TTML 时间: 裸数字按秒")
    expectEqual(StageTTMLParser.parseTime("-1s"), 0, "舞台 TTML 时间: 负数夹到 0")
    expectEqual([StageTTMLParser.parseTime("12f"), StageTTMLParser.parseTime("1:2:3:4"), StageTTMLParser.parseTime("")],
                [nil, nil, nil], "舞台 TTML 时间: 帧、四段 SMPTE、空串认不出")

    // ---- 契约样例(02 方案 §1.1) ----
    let contract = """
    <?xml version="1.0" encoding="UTF-8"?>
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" xmlns:lm="https://github.com/Yudaotor/lyrimuse/ns/ttml/1" itunes:timing="Word" xml:lang="ja">
      <head><metadata>
        <ttm:agent type="person" xml:id="v1"/><ttm:agent type="person" xml:id="v2"/><ttm:agent type="group" xml:id="v1000"/>
        <iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
          <translations><translation type="subtitle" xml:lang="zh-Hans" lm:source="netease" lm:auto="false"><text for="L1">译文</text></translation></translations>
          <transliterations><transliteration xml:lang="ja-Latn" lm:source="applemusic" lm:auto="false"><text for="L1"><span begin="0:12.345" end="0:12.800">ko</span><span begin="0:12.800" end="0:13.100">re</span></text></transliteration></transliterations>
          <songwriters><songwriter>作者</songwriter></songwriters>
        </iTunesMetadata>
      </metadata></head>
      <body dur="3:45.000">
        <div begin="0:12.345" end="3:40.000">
          <p begin="0:12.345" end="0:15.000" itunes:key="L1" ttm:agent="v1"><span begin="0:12.345" end="0:12.800">Hel</span><span begin="0:12.800" end="0:13.100">lo</span> <span begin="0:13.200" end="0:13.900">world</span>
            <span ttm:role="x-bg"><span begin="0:14.000" end="0:14.400">(oh</span> <span begin="0:14.400" end="0:14.900">yeah)</span></span></p>
          <p begin="0:16.000" end="0:19.000" itunes:key="L2" ttm:agent="v2" lm:sync="line">只有逐行时间的一句</p>
        </div>
      </body>
    </tt>
    """
    if let doc = stageParse(contract) {
        expectEqual(doc.lines.count, 2, "舞台解析: 契约样例两行")
        expectEqual(doc.durationMs, 225_000, "舞台解析: body dur 是曲长")
        expectEqual(doc.agents.map(\.id), ["v1", "v2", "v1000"], "舞台解析: head 里的演唱者")
        expectEqual(doc.agents.last?.kind, .group, "舞台解析: v1000 是合唱")
        let l1 = doc.lines[0]
        expectEqual(l1.main.map(\.text), ["Hel", "lo", "world"], "舞台解析: 音节文字不带空白")
        expectEqual(l1.main.map(\.spaceAfter), [false, true, false], "舞台解析: span 之间的空格是词界,相邻 span 是同一个词")
        expectEqual(l1.text, "Hello world", "舞台解析: 整行文字")
        expectEqual(l1.background.map(\.text), ["(oh", "yeah)"], "舞台解析: 背景人声原样存(括号也在)")
        expectEqual(StageDuet.backgroundDisplaySyllables(l1.background).map(\.text), ["oh", "yeah"],
                    "舞台解析: 显示时去掉成对包住整段的括号")
        expectEqual(l1.endMs, 15_000, "舞台解析: 行尾取声明和音节的最大值")
        expectEqual(l1.translation, "译文", "舞台解析: 译文按 key 挂到行")
        expectEqual(l1.transliteration?.syllables?.map(\.text), ["ko", "re"], "舞台解析: 逐音节音译")
        expectEqual(l1.agentID, "v1", "舞台解析: 演唱者")
        let l2 = doc.lines[1]
        expectEqual(l2.lineSynced, true, "舞台解析: lm:sync=line 是逐行歌词")
        expectEqual(l2.main.map(\.text), ["只有逐行时间的一句"], "舞台解析: 逐行歌词整行一个音节")
        expectEqual([l2.main.first?.beginMs, l2.main.first?.endMs], [16_000, 19_000], "舞台解析: 逐行音节覆盖整行")
        expectEqual(doc.songwriters, ["作者"], "舞台解析: 作者")
        expectEqual(doc.isJapanese, true, "舞台解析: xml:lang=ja 是日文歌")
    } else {
        expectEqual(false, true, "舞台解析: 契约样例解析失败")
    }

    // ---- 空白语义 ----
    let pretty = """
    <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
      <p begin="1s" end="3s">
        <span begin="1s" end="1.5s">sun</span>
        <span begin="1.5s" end="2s">rise</span>
      </p>
      <p begin="4s" end="6s">
        <span begin="4s" end="5s">夜</span>
        <span begin="5s" end="6s">色</span>
      </p></div></body></tt>
    """
    expectEqual(stageParse(pretty)?.lines.first?.main.map(\.spaceAfter), [true, false],
                "舞台解析: 整份文档没有普通空格时,换行缩进才算词界")
    expectEqual(stageParse(pretty)?.lines.last?.text, "夜色", "舞台解析: 换行缩进带来的词界在两个汉字之间不补空格")
    let prettyWithSpaces = """
    <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
      <p begin="1s" end="3s"><span begin="1s" end="1.5s">Hel</span><span begin="1.5s" end="2s">lo</span> <span begin="2s" end="3s">you</span></p>
      <p begin="4s" end="6s">
        <span begin="4s" end="5s">sun</span>
        <span begin="5s" end="6s">shine</span>
      </p></div></body></tt>
    """
    if let doc = stageParse(prettyWithSpaces) {
        expectEqual(doc.lines[1].main.map(\.spaceAfter), [false, false], "舞台解析: 文档里有普通空格时,换行缩进不算词界")
    }
    let trailing = """
    <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1s" end="3s"><span begin="1s" end="1.5s">Hel </span><span begin="1.5s" end="2s">lo</span></p></div></body></tt>
    """
    expectEqual(stageParse(trailing)?.lines.first?.main.map(\.spaceAfter), [true, false], "舞台解析: span 里带尾随空格也是词界")

    // ---- 无时间的单元插值、行首无时间文字 ----
    let untimed = """
    <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="10s" end="14s">Oh <span begin="11s" end="12s">yes</span> and <span begin="13s" end="14s">no</span></p></div></body></tt>
    """
    if let line = stageParse(untimed)?.lines.first {
        expectEqual(line.main.map(\.text), ["Oh", "yes", "and", "no"], "舞台解析: span 之间的裸文字也是音节")
        expectEqual(line.main.first?.beginMs, 10_000, "舞台解析: 行首没有时间的文字从行首开始,不从 0 开始")
        expectEqual(line.main[2].beginMs >= 12_000 && line.main[2].endMs <= 13_000, true, "舞台解析: 中间没有时间的文字插在前后邻居之间")
    }

    // ---- 修复与容错 ----
    let ampersand = """
    <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1s" end="2s"><span begin="1s" end="2s">Rock & roll</span></p></div></body></tt>
    """
    expectEqual(stageParse(ampersand)?.lines.first?.text, "Rock & roll", "舞台解析: 裸 & 先转义再解析")
    expectEqual(stageParse("<html><body/></html>") == nil, true, "舞台解析: 不是 tt 根元素认不出")
    expectEqual(stageParse("<tt") == nil, true, "舞台解析: 坏 XML 不崩、返回失败")

    // ---- 夹具 ----
    for name in ["duet-overlap.ttml", "background-carry.ttml", "long-notes-latin.ttml", "cjk-mixed.ttml", "line-only.ttml",
                 "amll-inline.ttml", "background-tail.ttml"] {
        let text = stageFixture(name)
        expectEqual(text.isEmpty, false, "舞台夹具: 读得到 \(name)")
        expectEqual((stageParse(text)?.lines.count ?? 0) > 0, true, "舞台夹具: \(name) 解析出行")
    }
    if let amll = stageParse(stageFixture("amll-inline.ttml")) {
        expectEqual(amll.lines.map(\.text), ["月光落下", "夜色温柔"],
                    "舞台夹具 AMLL: 按行首排序,前缀去掉;美化排版的换行在两个汉字之间不补空格")
        expectEqual(amll.lines.map(\.agentID), ["v1", "v2"], "舞台夹具 AMLL: 旧的 v1:/v2: 前缀变成演唱者")
        expectEqual(amll.lines.map(\.translation), ["Moonlight falls", "The night is gentle"], "舞台夹具 AMLL: 内联 x-translation")
        expectEqual(amll.lines[1].transliteration?.text, "ye se wen rou", "舞台夹具 AMLL: 内联 x-roman")
        expectEqual(Set(amll.lines.map(\.key)).count, 2, "舞台夹具 AMLL: 补出来的 key 不跟已有的撞")
    }
    if let cjk = stageParse(stageFixture("cjk-mixed.ttml")) {
        expectEqual(cjk.lines[1].main.first?.charOffsetsMs, [0, 500, 1000], "舞台夹具 CJK: lm:charTimes 读进来")
        expectEqual(cjk.lines[0].translation, "The night breeze carries the lamplight home", "舞台夹具 CJK: 只有一种译文时取它")
        expectEqual(cjk.lines[0].transliteration?.syllables?.count, 8, "舞台夹具 CJK: 逐音节音译")
        expectEqual(cjk.lines[1].transliteration?.syllables, nil, "舞台夹具 CJK: 纯文本音译没有音节")
    }

    // ---- 对唱分边 ----
    func duetDoc(_ agents: [String?], kinds: [String: StageAgent.Kind] = [:]) -> StageDocument {
        let lines = agents.enumerated().map { i, a in
            StageLine(index: i, key: "L\(i + 1)", beginMs: i * 1000, endMs: i * 1000 + 900, agentID: a,
                      main: [StageSyllable(text: "x", beginMs: i * 1000, endMs: i * 1000 + 900)])
        }
        let declared = Set(agents.compactMap { $0 }).map { StageAgent(id: $0, kind: kinds[$0] ?? StageDuet.kind(forUndeclared: $0)) }
        return StageDocument(agents: declared, lines: lines)
    }
    let duet = StageDuet.sides(for: duetDoc(["v1", "v2", "v1", "v1000", "v2", nil]))
    expectEqual(duet.sides, [.start, .end, .start, .start, .end, .end],
                "舞台对唱: 换人就换边,合唱不换边、跟当前侧,没有演唱者的行保持当前侧")
    expectEqual(duet.isDuet, true, "舞台对唱: 两侧都有才算对唱")
    expectEqual(StageDuet.sides(for: duetDoc(["v1", "v1", nil])).isDuet, false, "舞台对唱: 一个人唱不按对唱排")
    expectEqual(StageDuet.sides(for: duetDoc(["v2000", "v1"], kinds: ["v2000": .other])).sides, [.end, .start],
                "舞台对唱: 第一个人是 other 时从结束侧起")
    let mostlyEnd = StageDuet.sides(for: duetDoc(["v1"] + Array(repeating: "v2", count: 0) + ["v2", "v3", "v2", "v3", "v2"]))
    expectEqual(mostlyEnd.sides.count, 6, "舞台对唱: 85% 翻转不改变行数")

    // ---- 背景人声括号 ----
    func syl(_ t: String) -> StageSyllable { StageSyllable(text: t, beginMs: 0, endMs: 1) }
    expectEqual(StageDuet.backgroundDisplaySyllables([syl("(ooh)"), syl("yeah"), syl("(ooh)")]).map(\.text), ["(ooh)", "yeah", "(ooh)"],
                "舞台背景人声: (ooh) yeah (ooh) 不是整段包住,不去括号")
    expectEqual(StageDuet.backgroundDisplaySyllables([syl("（嘿"), syl("嘿）")]).map(\.text), ["嘿", "嘿"], "舞台背景人声: 全角括号成对去掉")
    expectEqual(StageDuet.backgroundDisplaySyllables([syl("(oh"), syl("yeah")]).map(\.text), ["(oh", "yeah"],
                "舞台背景人声: 只有开括号不去")

    // ---- 时间线:选中区间(17-am-parity-timing.md §1) ----
    func line(_ i: Int, _ b: Int, _ e: Int, words: [(String, Int, Int)]? = nil, bg: [(String, Int, Int)] = [],
              agent: String? = nil) -> StageLine {
        let main = (words ?? [("w\(i)", b, e)]).enumerated().map { k, w in
            StageSyllable(text: w.0, beginMs: w.1, endMs: w.2, spaceAfter: k < (words?.count ?? 1) - 1)
        }
        let background = bg.enumerated().map { k, w in StageSyllable(text: w.0, beginMs: w.1, endMs: w.2, spaceAfter: k < bg.count - 1) }
        return StageLine(index: i, key: "L\(i + 1)", beginMs: b, endMs: e, agentID: agent, main: main, background: background)
    }
    let seq = StageTimeline(document: StageDocument(lines: [line(0, 1000, 3000), line(1, 4000, 6000), line(2, 14000, 16000)]))
    expectEqual(seq.selectStartMs, [1000, 3000, 13200],
                "舞台时间线: 唱完即滚(上一句唱完和下一句行首取早);间奏后下一句行首前 0.8s 进选中")
    expectEqual(seq.selectEndMs, [3000, 7200, Int.max], "舞台时间线: 唱完就退;后面是间奏时等点出现(唱完后 1.2s);最后一行一直选中")
    expectEqual(seq.frame(at: 2999).focus == .line(0) && seq.frame(at: 3000).focus == .line(1), true,
                "舞台时间线: 上一句唱完那一刻锚换到下一句(不再等 350–500ms 的提前量)")
    expectEqual(seq.frame(at: 3500).state(1), StageLineState(role: .selectedUpcoming, distance: 0, isFocus: true),
                "舞台时间线: 滚到锚位、还没开唱的是已选中未开唱")
    expectEqual(seq.frame(at: 3500).state(0), StageLineState(role: .deselected, distance: -1),
                "舞台时间线: 唱完的上一句立刻退成上方第 1 行")
    expectEqual(seq.frame(at: 4000).state(1).role, .selected, "舞台时间线: 行首到了才算正在唱")
    expectEqual(seq.frame(at: 3500).state(2).distance, 1, "舞台时间线: 下方还没唱到的行距离为正")
    let opening = seq.frame(at: 0)
    expectEqual(opening.focus == .line(0) && opening.isOpening && opening.selected.isEmpty && opening.state(0).distance == 1, true,
                "舞台时间线: 第一句还没被选中时是开场(第一句放在 firstLineStartingPosition,算下方第 1 行)")
    let sameStart = StageTimeline(document: StageDocument(lines: [line(0, 1000, 3000), line(1, 1000, 3500), line(2, 5000, 6000)]))
    expectEqual(sameStart.selectEndMs[0], 3000, "舞台时间线: 同时开始的两行各自唱完各自退")
    expectEqual(sameStart.activeLines(at: 2000), [0, 1], "舞台时间线: 同时开始的两行同时在唱")
    expectEqual(sameStart.frame(at: 2000).focus, .line(1), "舞台时间线: 同时开始的几行一起进,锚在后一行(不先滚到前一行再滚)")
    let overlap = StageTimeline(document: StageDocument(lines: [line(0, 1000, 5000), line(1, 4000, 7000)]))
    expectEqual([overlap.selectStartMs[1], overlap.selectEndMs[0]], [4000, 5000], "舞台时间线: 跟下一行重叠时,下一行行首进、本行唱完退")
    let bgTail = StageTimeline(document: StageDocument(lines: [
        line(0, 1000, 3000, bg: [("(la", 2500, 3000), ("la)", 3000, 6000)]), line(1, 4000, 7000),
    ]))
    expectEqual(bgTail.selectEndMs[0], 6000, "舞台时间线: 背景人声没唱完这一行就不算唱完(默认不挪到下一行)")
    expectEqual(bgTail.frame(at: 5000).focus, .line(0), "舞台时间线: 背景人声越过下一句开头时锚留在这一行,唱完才滚")
    let nested = StageTimeline(document: StageDocument(lines: [line(0, 10000, 30000), line(1, 12000, 13000), line(2, 19000, 21000)]))
    expectEqual(nested.selectEndMs[1], 13000, "舞台时间线: 被长行包住的短行唱完就退,不陪着亮到下一行")
    expectEqual(nested.activeLines(at: 15000), [0], "舞台时间线: 短行退了,长行还在唱")
    expectEqual(nested.frame(at: 15000).state(2).role, .selectedUpcoming, "舞台时间线: 短行唱完下一句就进选中")
    var capped = StageTimelineConfig()
    capped.maxSelectedLines = 1
    expectEqual(StageTimeline(document: sameStart.document, config: capped).activeLines(at: 2000), [1],
                "舞台时间线: maxSelectedLines 设了上限时只留最晚开始的")
    expectEqual(StageTimelineConfig().maxSelectedLines, 4, "舞台时间线: 同时选中最多 4 行(原版当前行 + 往前三行)")

    // ---- 时间线:锚、真重叠、不合并 ----
    let callResponse = StageTimeline(document: StageDocument(lines: [
        line(0, 1000, 6000, words: [("a", 1000, 2000), ("b", 2000, 3000), ("c", 4500, 5000), ("d", 5000, 6000)]),
        line(1, 3000, 4000), line(2, 7000, 9000),
    ]))
    expectEqual(callResponse.substantialOverlap[0], true, "舞台时间线: 下一行开始后本行还有 2 个词,是真重叠")
    expectEqual(callResponse.frame(at: 3500).focus, .line(0), "舞台时间线: 呼应时锚留在还在唱、真重叠的前一行")
    expectEqual(callResponse.frame(at: 5900).focus, .line(0), "舞台时间线: 后面那句已经选中,前一行没唱完锚也不走")
    expectEqual(callResponse.frame(at: 6000).focus, .line(2), "舞台时间线: 前一行唱完,锚直接给已经选中的下一句")
    expectEqual(callResponse.frame(at: 6400).state(2).role, .selectedUpcoming, "舞台时间线: 下一句已选中、还没开唱")
    let tailNoise = StageTimeline(document: StageDocument(lines: [
        line(0, 1000, 3100, words: [("a", 1000, 2000), ("b", 2000, 3100)]), line(1, 3000, 5000),
    ]))
    expectEqual(tailNoise.substantialOverlap[0], false, "舞台时间线: 只拖一个尾音不算真重叠")
    expectEqual(tailNoise.frame(at: 3050).focus, .line(1), "舞台时间线: 尾音噪声不留锚")
    let nearStarts = StageTimeline(document: StageDocument(lines: [line(0, 1000, 3000), line(1, 1300, 3000), line(2, 5000, 6000)]))
    expectEqual([nearStarts.frame(at: 1200).focus, nearStarts.frame(at: 1500).focus], [.line(0), .line(1)],
                "舞台时间线: 起点相差 0.3s 的两句各自滚(不合并成一次,审计第 6 条)")
    expectEqual(nearStarts.frame(at: 1500).lines.map(\.distance), [0, 0, 1], "舞台时间线: 同时选中的两行距离都是 0")
    let bgEarly = StageTimeline(document: StageDocument(lines: [
        line(0, 1000, 3000), line(1, 3500, 6000, words: [("x", 4500, 6000)], bg: [("(pre)", 3500, 4300)]),
    ]))
    expectEqual(bgEarly.frame(at: 3200).focus, .line(1), "舞台时间线: 上一句唱完就滚到下一句")
    expectEqual(bgEarly.frame(at: 3700).state(1).role, .selected, "舞台时间线: 背景人声开唱时这一行已经在唱(行窗口含背景人声)")
    expectEqual(bgEarly.backgroundExpanded(line: 1, in: bgEarly.frame(at: 3200)), true, "舞台时间线: 已选中未开唱时背景人声已展开")
    let back = seq.frame(at: 3000)
    expectEqual(seq.frame(at: 2950, previous: back).focus == .line(1) && seq.frame(at: 2950, previous: back).timeMs == 3000, true,
                "舞台时间线: 连续播放时时钟小幅回调,状态不往回走")
    expectEqual(seq.frame(at: 2950, previous: back, jumped: true).focus, .line(0), "舞台时间线: 跳转时照实回去")
    expectEqual(seq.lookAheadMs(at: 1500), 0, "舞台时间线: 旧的滚动提前量接口恒为 0(换行时机在选中区间里)")
    let lineDoc = StageTimeline(document: StageDocument(timing: .line, lines: [line(0, 1000, 2500), line(1, 4000, 5000)]))
    expectEqual([lineDoc.selectStartMs[1], lineDoc.selectEndMs[0]], [4000, 4000],
                "舞台时间线: 整首逐行时下一句行首才滚、才亮,上一句亮到那时(审计第 5 条)")

    // ---- 时间线:间奏 ----
    let gaps = StageTimeline(document: StageDocument(lines: [
        line(0, 8000, 10000, bg: [("(o)", 9000, 11000)]), line(1, 18000, 19000), line(2, 24900, 26000),
    ]))
    expectEqual(gaps.interludes.map(\.afterLine), [-1, 0], "舞台时间线: 前奏 ≥5s 出点;5.9s 的间隔不出点(≥6s 才出)")
    expectEqual(gaps.interludes.first.map { [$0.visibleStartMs, $0.handoffMs] }, [0, 7200], "舞台时间线: 前奏不等,第一句前 0.8s 交出锚")
    expectEqual(gaps.interludes.last.map { [$0.startMs, $0.visibleStartMs, $0.handoffMs, $0.endMs] }, [11000, 12200, 17200, 18000],
                "舞台时间线: 间奏从含背景人声尾巴的最晚结束算,唱完 1.2s 后出点,下一句前 0.8s 收起")
    expectEqual(gaps.frame(at: 3000).focus == .interlude(0) && gaps.frame(at: 3000).isOpening, true, "舞台时间线: 前奏点占锚,还是开场")
    expectEqual(gaps.frame(at: 7200).state(0), StageLineState(role: .selectedUpcoming, distance: 0, isFocus: true),
                "舞台时间线: 前奏点收起时第一句进选中(已选中未开唱)")
    expectEqual(gaps.frame(at: 12000).state(0).role, .selected, "舞台时间线: 唱完后点出现前,上一句还是选中的")
    expectEqual(gaps.frame(at: 14000).focus, .interlude(1), "舞台时间线: 间奏点占锚")
    expectEqual(gaps.frame(at: 14000).lines.map(\.distance), [-1, 1, 2], "舞台时间线: 间奏点那一格算 0,前一行 −1、后一行 +1")
    expectEqual([gaps.frame(at: 17199).focus, gaps.frame(at: 17200).focus], [.interlude(1), .line(1)],
                "舞台时间线: 下一句前 0.8s 锚交给下一句")
    expectEqual(gaps.frame(at: 17500).state(1).role, .selectedUpcoming, "舞台时间线: 开唱时只染色、不再滚动")
    expectEqual([gaps.interludeHoldsRow(1, at: 14000), gaps.interludeHoldsRow(1, at: 17200)], [true, false],
                "舞台时间线: 间奏点那一排从出现到交出锚占位")
    let chain = StageTimeline(document: StageDocument(lines: [line(0, 1000, 20000), line(1, 2000, 3000), line(2, 22000, 23000)]))
    expectEqual(chain.interludes.isEmpty, true, "舞台时间线: 长行包住短行时不提前出间奏(按全部已开始行的最晚结束算)")
    let plain = StageTimeline(document: StageDocument(timing: .line, lines: [
        StageLine(index: 0, key: "L1", beginMs: 1000, endMs: 20000, lineSynced: true, main: [StageSyllable(text: "a", beginMs: 1000, endMs: 20000)]),
        StageLine(index: 1, key: "L2", beginMs: 20000, endMs: 22000, lineSynced: true, main: [StageSyllable(text: "b", beginMs: 20000, endMs: 22000)]),
    ]))
    expectEqual(plain.interludes.last.map { [$0.afterLine, $0.visibleStartMs, $0.handoffMs] }, [0, 7333, 19200],
                "舞台时间线: 逐行不知道唱到几点时,行首隔 ≥15s 才出点,假定唱了三分之一(最多 8s)")

    // ---- 背景人声延续 ----
    if let carryDoc = stageParse(stageFixture("background-carry.ttml")) {
        let keeps = StageTimeline(document: carryDoc)
        expectEqual(keeps.carries.allSatisfy { $0 == nil }, true, "舞台背景人声: 默认不挪到下一行(原行留到背景人声唱完,17 文档第四轮)")
        expectEqual(keeps.frame(at: 11_000).focus == .line(2) && keeps.backgroundExpanded(line: 2, in: keeps.frame(at: 11_000)), true,
                    "舞台背景人声: 下一句开始后背景人声还在唱,锚留在原行、背景人声照样展开")
        var carryConfig = StageTimelineConfig()
        carryConfig.carriesBackgroundToNextLine = true
        let t = StageTimeline(document: carryDoc, config: carryConfig)
        expectEqual(t.carries[2] != nil, true, "舞台背景人声: 打开延续时,比主唱多唱 ≥800ms 的延续到下一行")
        expectEqual(t.carries[0] == nil, true, "舞台背景人声: 尾巴不够长不延续")
        if let carry = t.carries[2] {
            expectEqual(t.isCarryActive(carry, t: 11_000, scrollTime: 11_400), true, "舞台背景人声: 下一行开始后延续中")
            expectEqual(t.backgroundExpanded(line: 2, t: 11_000, scrollTime: 11_400, focus: .line(3)), false,
                        "舞台背景人声: 延续开始后原行收起")
            expectEqual(t.isCarryActive(carry, t: 13_500, scrollTime: 13_900), false, "舞台背景人声: 唱完就不延续")
        }
        expectEqual(StageDuet.backgroundPlacement(carryDoc.lines[1]), .before, "舞台背景人声: 背景人声先开唱放主唱上面")
        expectEqual(StageDuet.backgroundDisplaySyllables(carryDoc.lines[4].background).map(\.text), ["(ooh)", "yeah", "(ooh)"],
                    "舞台背景人声: 夹具里的 (ooh) yeah (ooh) 不去括号")
    }

    // ---- 背景人声没唱完,这一行就不算唱完(17 文档第四轮) ----
    // 每 10ms 走一帧(带上一帧,同真正播放):背景人声唱完之前这一行一直是「正在唱」、背景人声一直展开;唱完那一刻退成上方第 1 行、
    // 背景人声收起。锚:不重叠时背景人声唱完才滚;背景人声越过下一句开头 ≥100ms(真重叠)时锚留在这一行、唱完才滚;只越过 50ms
    // (时间噪声)时下一句开唱就滚,这一行照样亮到背景人声唱完。
    if let tailDoc = stageParse(stageFixture("background-tail.ttml")) {
        let tails = StageTimeline(document: tailDoc)
        expectEqual(tailDoc.lines.count == 14 && tails.interludes.isEmpty && tails.carries.allSatisfy { $0 == nil }, true,
                    "舞台背景人声尾巴: 夹具 14 行,没有间奏、默认不挪背景人声")
        struct TailCase {
            let line: Int
            let next: Int
            let label: String
            /// 下一句一开唱锚就给它(背景人声只越过一点点)。
            let anchorLeavesAtNextBegin: Bool
        }
        let cases = [
            TailCase(line: 0, next: 1, label: "晚 200ms、不重叠", anchorLeavesAtNextBegin: false),
            TailCase(line: 2, next: 3, label: "晚 600ms、不重叠", anchorLeavesAtNextBegin: false),
            TailCase(line: 4, next: 5, label: "晚 1.5s、不重叠", anchorLeavesAtNextBegin: false),
            TailCase(line: 6, next: 7, label: "晚 200ms、越过下一句开头 150ms", anchorLeavesAtNextBegin: false),
            TailCase(line: 8, next: 9, label: "晚 600ms、越过下一句开头 400ms", anchorLeavesAtNextBegin: false),
            TailCase(line: 10, next: 11, label: "晚 1.5s、越过下一句开头 1.2s(原来挪到下一行的那种)", anchorLeavesAtNextBegin: false),
            TailCase(line: 12, next: 13, label: "晚 200ms、只越过下一句开头 50ms", anchorLeavesAtNextBegin: true),
        ]
        expectEqual(cases.map { (tailDoc.lines[$0.line].backgroundEndMs ?? 0) - tailDoc.lines[$0.line].mainEndMs },
                    [200, 600, 1500, 200, 600, 1500, 200], "舞台背景人声尾巴: 背景人声比主唱晚结束 200ms / 600ms / 1.5s")
        for c in cases {
            let mainEnd = Double(tailDoc.lines[c.line].mainEndMs)
            let bgEnd = Double(tailDoc.lines[c.line].backgroundEndMs ?? tailDoc.lines[c.line].mainEndMs)
            let nextBegin = Double(tailDoc.lines[c.next].beginMs)
            var previous: StageFrame?
            var stateOK = true, expandOK = true, anchorOK = true, bothSelectedOK = true
            var t = mainEnd - 200
            while t <= bgEnd + 300 {
                let f = tails.frame(at: t, previous: previous)
                previous = f
                let singing = t < bgEnd
                let st = f.state(c.line)
                let stateRight = singing ? (st.role == .selected && st.distance == 0) : (st.role == .deselected && st.distance == -1)
                if !stateRight { stateOK = false }
                if tails.backgroundExpanded(line: c.line, in: f) != singing { expandOK = false }
                let anchorOnLine = c.anchorLeavesAtNextBegin ? t < nextBegin : singing
                let expected: StageFocus = anchorOnLine ? .line(c.line) : .line(c.next)
                if f.focus != expected { anchorOK = false }
                // 下一句在背景人声唱完前开唱:两行同时选中(背景人声那一行不被提前退掉)。
                if singing, t >= nextBegin, !(f.selected.contains(c.line) && f.selected.contains(c.next)) { bothSelectedOK = false }
                t += 10
            }
            expectEqual([stateOK, expandOK, anchorOK, bothSelectedOK], [true, true, true, true],
                        "舞台背景人声尾巴(\(c.label)): 每一帧这一行唱到背景人声唱完、背景人声一直展开、锚对、重叠时两行都选中")
            expectEqual(tails.isSinging(line: c.line, at: bgEnd - 1) && !tails.isSinging(line: c.line, at: bgEnd), true,
                        "舞台背景人声尾巴(\(c.label)): 「还在唱」算到背景人声唱完(悬浮歌词的主位按它留)")
        }
        expectEqual(tails.protectedLine(at: 31_500), 10,
                    "舞台背景人声尾巴: 主唱唱完、背景人声还要唱很久的那一行,顶部不许滚出视口(lyra 那条算背景人声)")
    }

    // ---- 整首逐行的叠唱:来源给的行尾比下一句行首还晚,两句一起亮 ----
    func plainDoc(_ spans: [(Int, Int)]) -> StageDocument {
        var doc = StageDocument(lines: spans.enumerated().map { i, s in
            var made = line(i, s.0, s.1)
            made.lineSynced = true
            return made
        })
        doc.timing = .line
        return doc
    }
    let plainOverlap = StageTimeline(document: plainDoc([(1000, 5000), (4000, 7000), (7000, 9000), (10_000, 12_000)]))
    expectEqual(plainOverlap.selectEndMs, [5000, 7000, 10_000, Int.max],
                "舞台时间线: 整首逐行时叠唱的前一句唱完才退(行尾 5000 > 下一句 4000);不叠的照旧下一句进来时退")
    expectEqual(plainOverlap.frame(at: 4500).selected, [0, 1], "舞台时间线: 整首逐行的叠唱两句一起亮")

    // ---- 悬浮歌词提前换句:新的一句开唱前到主位,上一句唱完才收(用户定,08 文档 §11) ----
    // 每 10ms 走一帧(带上一帧,同真正播放),记下每一句第一次进主位的时刻;正在唱的句子每一帧都必须放着(主位或让到上方),
    // 而且一直是「正在唱」(填色按原来的速度走完,不提前补满)。
    struct LeadRun {
        var enteredAt: [Int: Double] = [:]
        var lingeredAt: [Int: Double] = [:]
        var lingeredUntil: [Int: Double] = [:]
        var singingAlwaysShown = true
    }
    func leadRun(_ doc: StageDocument, lead: Int) -> LeadRun {
        var config = StageTimelineConfig()
        config.lineChangeLeadMs = lead
        let tl = StageTimeline(document: doc, config: config)
        var run = LeadRun()
        var previous: StageFrame?
        var t = 0.0
        while t <= Double(doc.lines.map(\.vocalEndMs).max() ?? 0) + 500 {
            let f = tl.frame(at: t, previous: previous)
            previous = f
            let shown: (primary: [Int], lingering: Int?) = f.focusLine.map { tl.overlayLines(at: t, focus: $0) } ?? ([], nil)
            for i in shown.primary where run.enteredAt[i] == nil { run.enteredAt[i] = t }
            if let l = shown.lingering {
                if run.lingeredAt[l] == nil { run.lingeredAt[l] = t }
                run.lingeredUntil[l] = t
            }
            let singing = doc.lines.indices.filter { tl.isSinging(line: $0, at: t) }
            // 同时在唱三句以上时本来就只放两句,不算。
            if singing.count <= 2, !singing.allSatisfy({ (shown.primary.contains($0) || shown.lingering == $0) && f.state($0).role == .selected }) {
                run.singingAlwaysShown = false
            }
            t += 10
        }
        return run
    }
    func leadDoc(_ spans: [(Int, Int)], lineSynced: Bool = false) -> StageDocument {
        var doc = StageDocument.empty
        doc.timing = lineSynced ? .line : .word
        doc.lines = spans.enumerated().map { i, span in
            // 一句三个词,平分这一句的时间。
            let step = (span.1 - span.0) / 3
            var made = line(i, span.0, span.1, words: lineSynced ? nil : (0..<3).map { ("w\($0)", span.0 + $0 * step, $0 == 2 ? span.1 : span.0 + ($0 + 1) * step) })
            made.lineSynced = lineSynced
            return made
        }
        return doc
    }
    // 0、1 背靠背;1 到 2 隔 1 秒;3、4、5 是 600ms 一句的短句。
    let leadSpans = [(1000, 4000), (4000, 7000), (8000, 10_000), (10_000, 10_600), (10_600, 11_200), (11_200, 14_000)]
    let early = leadRun(leadDoc(leadSpans), lead: 450)
    let late = leadRun(leadDoc(leadSpans), lead: 0)
    expectEqual([early.enteredAt[1], late.enteredAt[1]], [3550, 4000], "悬浮歌词提前换句: 背靠背的下一句在行首前 450ms 进主位(关着时到行首才换)")
    expectEqual([early.lingeredAt[0], late.lingeredAt[0]], [3550, nil], "悬浮歌词提前换句: 没唱完的上一句同一刻让到上方,不收")
    expectEqual(early.lingeredUntil[0], 4140, "悬浮歌词提前换句: 让位的上一句 4000 唱完,再留 150ms 才淡出(高亮时钟比声音早,到点就淡等于没唱完)")
    expectEqual([early.enteredAt[2], early.lingeredAt[1]], [7000, nil], "悬浮歌词提前换句: 隔得开的照旧上一句唱完就换,不用让位")
    expectEqual([4, 5].allSatisfy { i in
        let entered = early.enteredAt[i] ?? .infinity
        return entered >= Double(leadSpans[i - 1].0) && entered < Double(leadSpans[i].0)
    }, true, "悬浮歌词提前换句: 短句连着来时,上一句开唱、在主位放够一会儿之后才换")
    expectEqual([early.singingAlwaysShown, late.singingAlwaysShown], [true, true], "悬浮歌词提前换句: 每一句从开唱到唱完一直放着、一直按正在唱画")
    let earlyPlain = leadRun(leadDoc([(1000, 4000), (4000, 7000), (7000, 9000)], lineSynced: true), lead: 450)
    expectEqual(earlyPlain.enteredAt[1] == 3550 && earlyPlain.lingeredAt[0] == 3550 && earlyPlain.singingAlwaysShown, true,
                "悬浮歌词提前换句: 整首逐行也提前换,上一句放到下一句行首")
    // 真重叠(上一句还有两个词以上没唱):两句一起放,后一句提前出现。同时开始的两句一起进。
    let overlapped = leadRun(leadDoc([(1000, 5000), (3000, 6000), (6500, 8000), (6500, 8200)]), lead: 450)
    expectEqual(overlapped.enteredAt[1] == 2550 && overlapped.lingeredAt[0] == nil && overlapped.singingAlwaysShown, true,
                "悬浮歌词提前换句: 叠唱的两句一起放在主位,后一句提前 450ms 出现")
    expectEqual(overlapped.enteredAt[2] == overlapped.enteredAt[3], true, "悬浮歌词提前换句: 同时开始的两句一起进主位")
    for name in ["background-tail.ttml", "duet-overlap.ttml", "background-carry.ttml", "cjk-mixed.ttml", "line-only.ttml", "long-notes-latin.ttml"] {
        guard let doc = stageParse(stageFixture(name)) else { continue }
        expectEqual(leadRun(doc, lead: 450).singingAlwaysShown, true, "悬浮歌词提前换句(\(name)): 正在唱的句子(连背景人声)一帧都不提前收")
    }
    var withTranslation = leadDoc(leadSpans)
    withTranslation.lines[0].translation = "译"
    let overlayStyle = StageSurfaceParameters.overlaySurface.overlay
    var alwaysStyle = overlayStyle, offStyle = overlayStyle
    alwaysStyle.nextLinePreview = "always"
    offStyle.nextLinePreview = "off"
    expectEqual([overlayStyle.previewsNextLine(in: withTranslation, showTranslation: true),
                 overlayStyle.previewsNextLine(in: withTranslation, showTranslation: false),
                 overlayStyle.previewsNextLine(in: leadDoc(leadSpans), showTranslation: true),
                 alwaysStyle.previewsNextLine(in: withTranslation, showTranslation: true),
                 offStyle.previewsNextLine(in: leadDoc(leadSpans), showTranslation: true)], [false, true, true, true, false],
                "悬浮歌词提前换句: 看不看得到下一句(无译文时才预览、没开译文、这首没译文、一直、关)")
    expectEqual([StageSurfaceParameters.overlaySurface.timeline.lineChangeLeadMs, StageSurfaceParameters.window.timeline.lineChangeLeadMs], [450, 0],
                "悬浮歌词提前换句: 只有悬浮歌词提前,窗口照 AM 唱完即滚")

    // ---- 弹簧 ----
    // 闭式解对着小步长数值积分核对三种阻尼。
    for (label, p) in [("欠阻尼", StageSpringParameters(mass: 1, stiffness: 100, damping: 12)),
                       ("临界", StageSpringParameters(mass: 1, stiffness: 100, damping: 20)),
                       ("过阻尼", StageSpringParameters(mass: 1, stiffness: 100, damping: 30))] {
        var x = 1.0, v = 0.5
        let h = 1e-5
        for _ in 0..<Int(0.3 / h) {
            let a = (-p.stiffness * x - p.damping * v) / p.mass
            v += a * h
            x += v * h
        }
        let r = StageSpringMath.evolve(x0: 1, v0: 0.5, t: 0.3, p)
        expectEqual(approx(r.x, x, 2e-3) && approx(r.v, v, 2e-2), true, "舞台弹簧: \(label)闭式解与数值积分一致")
    }
    expectEqual(approx(StageSpringParameters.lift.omega0, 14.0.squareRoot()) && approx(StageSpringParameters.lift.dampingRatio, 0.935, 1e-3),
                true, "舞台弹簧: 抬升 m1 k14 c7 → ω0 3.742、ζ 0.935")
    expectEqual(approx(StageSpringParameters.line.omega0, 10) && approx(StageSpringParameters.line.dampingRatio, 0.9), true,
                "舞台弹簧: 换行 m1 k100 c18 → ω0 10、ζ 0.9")
    let half = StageSpringMath.stepProgress(0.44, .lift)
    expectEqual(half > 0.4 && half < 0.6, true, "舞台弹簧: 抬升约 0.44s 到一半(实际 \(half))")
    expectEqual(StageSpringMath.stepProgress(3, .lift) > 0.99, true, "舞台弹簧: 抬升 3s 内到顶")
    var follower = StageSpringValue(0)
    follower.setTarget(100)
    for _ in 0..<10 { follower.step(dt: 0.016, .line) }
    let before = follower.value
    follower.setTarget(-50)
    follower.step(dt: 0.0001, .line)
    expectEqual(abs(follower.value - before) < 0.5, true, "舞台弹簧: 中途换目标位置连续(从当前位置和速度重新起弹)")
    var delayed = StageSpringValue(0)
    delayed.setTarget(10, delay: 0.1)
    delayed.step(dt: 0.05, .line)
    expectEqual(delayed.value, 0, "舞台弹簧: 延迟期间不动")
    delayed.setTarget(20)
    delayed.step(dt: 0.06, .line)
    expectEqual(delayed.target, 20, "舞台弹簧: 延迟期间换目标保留剩余延迟,到点生效")
    expectEqual(approx(StageEasing.cubicBezier(0.42, 0, 0.58, 1, 0.5), 0.5, 1e-3), true, "舞台缓动: 对称贝塞尔中点")

    // ---- 时钟 ----
    var clock = StageClock()
    var tick = clock.advance(sampleMs: 10_000, rate: 1, playing: true, dtMs: 16)
    expectEqual(tick.jumped, true, "舞台时钟: 首帧直接用样本")
    tick = clock.advance(sampleMs: 10_036, rate: 1, playing: true, dtMs: 16)
    expectEqual(tick.jumped, false, "舞台时钟: 20ms 的偏差走平滑")
    expectEqual(tick.timeMs > 10_016 && tick.timeMs < 10_036, true, "舞台时钟: 低通慢慢追上(\(tick.timeMs))")
    tick = clock.advance(sampleMs: 10_400, rate: 1, playing: true, dtMs: 16)
    expectEqual(tick.jumped, false, "舞台时钟: 0.5s 以内的偏差只平滑、不硬跳(AM 忽略 0.5s 以内的修正)")
    tick = clock.advance(sampleMs: 10_700, rate: 1, playing: true, dtMs: 16)
    expectEqual(tick.jumped, true, "舞台时钟: 差到 0.5s 就跳")
    tick = clock.advance(sampleMs: 10_716, rate: 2, playing: true, dtMs: 16)
    expectEqual(tick.jumped, true, "舞台时钟: 换速率重新起锚")
    var frozen = StageClock()
    _ = frozen.advance(sampleMs: 50_000, rate: 1, playing: true, dtMs: 16)
    frozen.tap(toMs: 20_000)
    var ft = frozen.advance(sampleMs: 50_016, rate: 1, playing: true, dtMs: 16)
    expectEqual(ft.jumped && ft.timeMs == 20_000, true, "舞台时钟: 点了一句当场落到那一句行首,报一次硬跳")
    ft = frozen.advance(sampleMs: 50_032, rate: 1, playing: true, dtMs: 16)
    expectEqual(!ft.jumped && ft.timeMs == 20_016, true, "舞台时钟: 点按后不采纳播放器给的时间,自己往前走")
    var jumpedAt: Int?
    for i in 3...80 {
        ft = frozen.advance(sampleMs: 50_000 + Double(i) * 16, rate: 1, playing: true, dtMs: 16)
        if ft.jumped, jumpedAt == nil { jumpedAt = i }
    }
    expectEqual(jumpedAt.map { $0 * 16 >= 1000 && $0 * 16 <= 1100 }, true,
                "舞台时钟: 冻结 lineTapProgressFreezeDuration(1s)过后还差得远就跳过去(AM「Forcing an update」)")

    // ---- 滚动(加法弹簧)与参数默认值 ----
    var scroll = StageScrollSpring(0)
    scroll.move(to: 100, delay: 0.1, spring: .lineChange)
    expectEqual(scroll.value, 0, "舞台滚动: 换目标那一刻画的位置不变")
    scroll.step(dt: 0.05)
    expectEqual(scroll.value, 0, "舞台滚动: 起步延迟期间停在原处(逐行错开)")
    scroll.move(to: 200, delay: 0, spring: .lineChange)
    scroll.step(dt: 0.06)
    expectEqual(scroll.value > 0 && scroll.value < 200 && scroll.kicks.count == 2, true, "舞台滚动: 连续换目标时几笔叠着各自走")
    for _ in 0..<200 { scroll.step(dt: 0.016) }
    expectEqual(scroll.isSettled && scroll.value == 200, true, "舞台滚动: 最后落到目标、几笔都收掉")
    expectEqual(approx(StageSpringParameters.lineChange.omega0, 2 * Double.pi / 0.465, 1e-9)
                && approx(StageSpringParameters.lineChange.dampingRatio, 0.84, 1e-9), true,
                "舞台弹簧: 换行是原版拟合的曲线(response 0.62s、阻尼比 0.84)按 4/3 倍速,response 0.465s")
    // 曲线形状不变,只是快:新曲线在 t 处 = 原版拟合那条在 4t/3 处;走到九成从约 311ms 变成约 233ms。
    let fitted = StageSpringParameters.response(0.62, dampingRatio: 0.84)
    expectEqual([0.05, 0.12, 0.2, 0.3].allSatisfy {
        approx(StageSpringMath.stepProgress($0, .lineChange), StageSpringMath.stepProgress($0 * 4 / 3, fitted), 1e-9)
    }, true, "舞台弹簧: 换行曲线就是原版拟合那条整体加快,形状不变")
    expectEqual(StageSpringMath.stepProgress(0.225, .lineChange) < 0.9 && StageSpringMath.stepProgress(0.24, .lineChange) > 0.9, true,
                "舞台弹簧: 换行约 233ms 走到九成")
    let timingDefaults = StageSurfaceParameters.window
    expectEqual(timingDefaults.lineChangeSpringTimingParametersValues, .lineChange, "舞台参数: 换行弹簧默认取加快后的原版拟合值")
    expectEqual(approx(timingDefaults.depthResponse, 0.3375, 1e-9) && approx(timingDefaults.scaleResponse, 0.375, 1e-9), true,
                "舞台参数: 景深、缩放跟换行弹簧同一个倍速")
    expectEqual([timingDefaults.selectedLinePosition, timingDefaults.firstLineStartingPosition, timingDefaults.userScrollResumeMs,
                 timingDefaults.lineSyncedFadeMs, timingDefaults.lineStaggerMs, timingDefaults.lineStaggerMaxMs], [0.37, 0.52, 5000, 0, 37.5, 300],
                "舞台参数: 锚 0.37、开场 0.52、手动滚动停 5s 回、逐行歌词行首当场亮、错开每 3 个字号 37.5ms 最多 300ms")
    expectEqual(timingDefaults.showsVerticalScrollIndicator && !StageSurfaceParameters.overlaySurface.showsVerticalScrollIndicator, true,
                "舞台参数: 窗口画滚动条,悬浮歌词不画")
    var corrected = StageClock()
    _ = corrected.advance(sampleMs: 0, rate: 1, playing: true, dtMs: 16)
    corrected.applyExternalCorrection(offsetMs: -400, confidence: 1)
    var previous = 0.0, maxStep = 0.0, position = 0.0
    for i in 1...600 {
        position = Double(i) * 16
        let t = corrected.advance(sampleMs: position, rate: 1, playing: true, dtMs: 16)
        maxStep = max(maxStep, abs((t.timeMs - position) - previous))
        previous = t.timeMs - position
    }
    expectEqual(approx(corrected.currentCorrectionMs, -400, 0.5), true, "舞台时钟: 外部修正最终到位(\(corrected.currentCorrectionMs))")
    expectEqual(maxStep <= 0.35 * 16 + 0.01, true, "舞台时钟: 外部修正每帧最多改 35% 帧长,看不出跳变(\(maxStep))")
    var halfConfident = StageClock()
    halfConfident.applyExternalCorrection(offsetMs: 200, confidence: 0.5)
    expectEqual(halfConfident.correctionTargetMs, 100, "舞台时钟: 置信度 0.5 只朝新值靠一半")
    halfConfident.applyExternalCorrection(offsetMs: 999, confidence: 0)
    expectEqual(halfConfident.correctionTargetMs, 100, "舞台时钟: 置信度 0 不理")

    // ---- 排版 ----
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 40, nil)
    let style = StageTypesetStyle(font: font)
    let longLine = "This is a very long line that should wrap onto two rows in a window".split(separator: " ")
    var cursor = 0
    let longSyllables = longLine.enumerated().map { i, w -> StageSyllable in
        defer { cursor += 400 }
        return StageSyllable(text: String(w), beginMs: cursor, endMs: cursor + 400, spaceAfter: i < longLine.count - 1)
    }
    let wrapped = StageLayoutEngine.layoutVocal(longSyllables, style: style, maxWidth: 900, options: StageLayoutOptions())
    expectEqual(wrapped.rows.count, 2, "舞台排版: 放不下时折成两行")
    if wrapped.rows.count == 2 {
        let ratio = wrapped.rows[1].width / wrapped.rows[0].width
        expectEqual(ratio > 0.7 && ratio < 1.4, true, "舞台排版: 均衡折行两行差不多宽(\(ratio))")
        expectEqual(wrapped.rows.allSatisfy { $0.width <= 900 }, true, "舞台排版: 每行都不超宽")
    }
    let cjkText = "这是一句很长很长，长到要折行的歌词。"
    let cjkSyllables = cjkText.enumerated().map { i, ch in StageSyllable(text: String(ch), beginMs: i * 300, endMs: i * 300 + 300) }
    let cjkLayout = StageLayoutEngine.layoutVocal(cjkSyllables, style: style, maxWidth: 420, options: StageLayoutOptions())
    expectEqual(cjkLayout.rows.count >= 2, true, "舞台排版: CJK 长句折行")
    expectEqual(cjkLayout.rows.dropFirst().allSatisfy { !StageScript.noLineStart.contains($0.text.first ?? " ") }, true,
                "舞台排版: CJK 折行避头(标点不放行首)")
    let wordTimed = StageLayoutEngine.layoutVocal([StageSyllable(text: "把明天", beginMs: 0, endMs: 1500)], style: style,
                                                  maxWidth: 2000, options: StageLayoutOptions())
    let times = wordTimed.rows[0].graphemes.map(\.beginMs)
    expectEqual(times.count == 3 && times[0] == 0 && times[1] > 300 && times[2] > times[1], true,
                "舞台排版: 一个 span 管多个字时按字宽分时间(\(times))")
    let charTimed = StageLayoutEngine.layoutVocal([StageSyllable(text: "把明天", beginMs: 0, endMs: 1500, charOffsetsMs: [0, 200, 1400])],
                                                  style: style, maxWidth: 2000, options: StageLayoutOptions())
    expectEqual(charTimed.rows[0].graphemes.map(\.beginMs), [0, 200, 1400], "舞台排版: 有 lm:charTimes 时按它")
    expectEqual(wordTimed.words.first?.mode, .rise, "舞台排版: 汉字 ≥2 字逐字上浮")
    let held = StageLayoutEngine.layoutVocal([StageSyllable(text: "night", beginMs: 0, endMs: 3800)], style: style, maxWidth: 2000,
                                             options: StageLayoutOptions())
    expectEqual(held.words.first?.mode, .emphasis, "舞台排版: 拉丁长音(≥1s、2–7 字)走长音强调")
    var bgOptions = StageLayoutOptions()
    bgOptions.isBackground = true
    expectEqual(StageLayoutEngine.layoutVocal([StageSyllable(text: "night", beginMs: 0, endMs: 3800)], style: style, maxWidth: 2000,
                                              options: bgOptions).words.first?.mode, .lift, "舞台排版: 背景人声不做长音强调")
    let constellation = StageLayoutEngine.layoutVocal(["con", "stel", "la", "tion"].enumerated().map { i, s in
        StageSyllable(text: s, beginMs: i * 400, endMs: i * 400 + 400)
    }, style: style, maxWidth: 2000, options: StageLayoutOptions())
    expectEqual(constellation.words.first?.mode, .lift, "舞台排版: 超过 7 个字母的词不做长音强调(原版门槛)")
    let baby = StageLayoutEngine.layoutVocal([StageSyllable(text: "ba", beginMs: 0, endMs: 600),
                                              StageSyllable(text: "by", beginMs: 600, endMs: 1200)],
                                             style: style, maxWidth: 2000, options: StageLayoutOptions())
    expectEqual(baby.words.first?.mode, .emphasis, "舞台排版: 几个短音节拼成的 ≥1s 词照样强调(去掉了 lyra 的最长单音节门槛)")
    let shout = StageLayoutEngine.layoutVocal([StageSyllable(text: "yeah!!!!", beginMs: 0, endMs: 1500)], style: style,
                                              maxWidth: 2000, options: StageLayoutOptions())
    expectEqual(shout.words.first?.mode, .emphasis, "舞台排版: 强调门槛按字母数,标点不算(yeah!!!! 是 4 个字母)")
    let hangul = StageLayoutEngine.layoutVocal([StageSyllable(text: "영원히", beginMs: 0, endMs: 2800)], style: style, maxWidth: 2000,
                                               options: StageLayoutOptions())
    expectEqual(hangul.words.first?.mode, .emphasis, "舞台排版: 韩文按拉丁走长音强调,不逐字上浮")
    var lineOptions = StageLayoutOptions()
    lineOptions.lineSynced = true
    expectEqual(StageLayoutEngine.layoutVocal([StageSyllable(text: "line only", beginMs: 0, endMs: 3000)], style: style,
                                              maxWidth: 2000, options: lineOptions).words.allSatisfy { $0.mode == .none }, true,
                "舞台排版: 逐行歌词不做逐词运动、不触发强调")
    let rtl = StageLayoutEngine.layoutVocal([StageSyllable(text: "שלום", beginMs: 0, endMs: 1000)], style: style, maxWidth: 2000,
                                            options: StageLayoutOptions())
    expectEqual(rtl.rightToLeft && rtl.rows[0].x > 0, true, "舞台排版: 从右往左的文字起始侧在右")

    // ---- 填色 ----
    let twoWords = StageLayoutEngine.layoutVocal([
        StageSyllable(text: "one", beginMs: 1000, endMs: 2000, spaceAfter: true),
        StageSyllable(text: "two", beginMs: 3000, endMs: 4000),
    ], style: style, maxWidth: 2000, options: StageLayoutOptions())
    let p0 = twoWords.pieces[0], p1 = twoWords.pieces[1]
    let size: CGFloat = 40
    expectEqual(StageSweep.edge(p0, at: 900, fontSize: size), -0.75 * size, "舞台填色: 开唱前软边整段在词外")
    expectEqual(StageSweep.edge(p0, at: 2000, fontSize: size), p0.x1 - p0.x0, "舞台填色: 唱完时边到词尾")
    var lastEdge = -CGFloat.infinity, monotone = true
    for t in stride(from: 1000.0, through: 2000, by: 50) {
        let e = StageSweep.edge(p0, at: t, fontSize: size)
        if e < lastEdge - 0.001 { monotone = false }
        lastEdge = e
    }
    expectEqual(monotone, true, "舞台填色: 边只往前走")
    let mid = StageSweep.rowStops(twoWords.pieces, at: 2500, fontSize: size)
    let secondWordLit = mid.filter { $0.x >= p1.x0 - 0.01 }.map(\.lit).max() ?? 1
    expectEqual(secondWordLit, 0, "舞台填色: 前一个词唱完、后一个词没开始时,后一个词全暗,不被软边带亮")
    let firstWordLit = mid.filter { $0.x <= p0.x1 + 0.01 }.map(\.lit).min() ?? 0
    expectEqual(firstWordLit, 1, "舞台填色: 唱完的词全亮")
    let preWipe = StageLayoutEngine.layoutVocal([
        StageSyllable(text: "close", beginMs: 1000, endMs: 2000, spaceAfter: true),
        StageSyllable(text: "gap", beginMs: 2100, endMs: 3000),
    ], style: style, maxWidth: 2000, options: StageLayoutOptions())
    expectEqual(preWipe.pieces[1].enterFromOutside, false, "舞台填色: 词间空隙 ≤180ms 时预填")
    expectEqual(preWipe.pieces[1].epochMs < 2100 && preWipe.pieces[1].epochMs >= 1900, true,
                "舞台填色: 预填不早于上一个词结束前 100ms(\(preWipe.pieces[1].epochMs))")
    let disorder = StageLayoutEngine.layoutVocal([
        StageSyllable(text: "Out", beginMs: 1000, endMs: 1500), StageSyllable(text: "of", beginMs: 1300, endMs: 1800),
    ], style: style, maxWidth: 2000, options: StageLayoutOptions())
    let segs = disorder.pieces[0].segments
    expectEqual(segs.count == 2 && segs[1].beginMs >= segs[0].endMs, true, "舞台填色: 词内音节重叠时串行化,扫线不回退")
    let rtlPiece = rtl.pieces[0]
    let rtlStops = StageSweep.stops(rtlPiece, at: 500, fontSize: size)
    expectEqual((rtlStops.last?.lit ?? 0) >= (rtlStops.first?.lit ?? 1), true, "舞台填色: 从右往左的词从右边先亮")

    // ---- 运动 ----
    let motion = StageMotionParameters()
    if let word = held.words.first, word.mode == .emphasis {
        var peakScale: CGFloat = 1, peakGlow = 0.0
        for t in stride(from: 0.0, through: 12_000, by: 20) {
            let pose = StageMotion.emphasisGlyph(at: t, windowStartMs: word.glyphs[0].startMs,
                                                 windowLengthMs: word.glyphs[0].lengthMs, word: word,
                                                 fontSize: 40, motion)
            peakScale = max(peakScale, pose.scale)
            peakGlow = max(peakGlow, pose.glow)
        }
        // 3.8s 的词:峰值 = min(7%, 2% + 1.1% × 3.8) = 6.18%(原版拟合);辉光峰值 0.55。
        expectEqual(peakScale > 1.055 && peakScale <= 1.0618 + 1e-6, true, "舞台运动: 长音放大峰值照原版 min(7%, 2% + 1.1%×秒)(\(peakScale))")
        expectEqual(peakGlow > 0.5 && peakGlow <= 0.55 + 1e-9, true, "舞台运动: 辉光峰值 ≤ glowRange 0.55(\(peakGlow))")
        let after = StageMotion.emphasisGlyph(at: 40_000, windowStartMs: word.glyphs[0].startMs,
                                              windowLengthMs: word.glyphs[0].lengthMs, word: word,
                                              fontSize: 40, motion)
        expectEqual(abs(after.scale - 1) < 0.002 && after.glow < 0.001, true, "舞台运动: 强调结束后回到原大小、辉光归零")
        expectEqual(word.glyphs.map(\.startMs) == word.glyphs.map(\.startMs).sorted(), true, "舞台运动: 字形依次错开")
    }
    expectEqual(StageMotion.wordLift(at: 500, startMs: 1000, fontSize: 40, motion), 0, "舞台运动: 开唱前不抬")
    expectEqual(abs(StageMotion.wordLift(at: 10_000, startMs: 1000, fontSize: 40, motion) + 0.06 * 40) < 0.01, true,
                "舞台运动: 唱完保持抬起 0.06em")
    let dots = StageInterlude(afterLine: 0, startMs: 10_000, visibleStartMs: 10_500, endMs: 20_000)
    let interludeParams = StageInterludeParameters()
    expectEqual(dots.pose(at: 10_400, interludeParams), StageInterludePose.hidden, "舞台间奏点: 出现前不显示")
    let lit = dots.pose(at: 15_000, interludeParams)
    expectEqual(lit.opacity == 1 && lit.dots.count == 3 && lit.dots[0] > lit.dots[2], true, "舞台间奏点: 逐颗点亮")
    expectEqual(dots.pose(at: 19_990, interludeParams).heightFraction < 0.05, true, "舞台间奏点: 结束前收起行高")

    // ---- 参数文件 ----
    let override = #"{"window": {"selectedLinePosition": 0.4, "motion": {"syllableLift": 0.08}}, "overlay": {"overlay": {"shadowWideAlpha": 0.2}}}"#
    let merged = StageParameterSet.merged(overrideJSON: Data(override.utf8))
    expectEqual(merged.problems, [], "舞台参数: 覆盖文件没有问题")
    expectEqual(merged.set.window.selectedLinePosition, 0.4, "舞台参数: 覆盖顶层的键")
    expectEqual(merged.set.window.motion.syllableLift, 0.08, "舞台参数: 覆盖嵌套的键")
    expectEqual(merged.set.window.motion.liftSpring, .lift, "舞台参数: 嵌套里没写的键保持默认")
    expectEqual(merged.set.overlay.overlay.shadowWideAlpha, 0.2, "舞台参数: 悬浮窗样式也能覆盖")
    expectEqual(merged.set.overlay.lineTextAlignment, .center, "舞台参数: 悬浮窗默认居中")
    expectEqual(StageParameterSet.merged(overrideJSON: Data("nope".utf8)).problems.isEmpty, false, "舞台参数: 坏文件报问题、用默认值")
    expectEqual(StageParameterSet.defaultsJSON().contains("lineChangeSpringTimingParametersValues"), true,
                "舞台参数: 默认值能整份写出来当模板")

    // ---- 旧数据源桥接 ----
    let windowLines: [(timeMs: Int, line: SyncedLyricLine)] = [
        (timeMs: 1000, line: SyncedLyricLine(
            romanization: nil, translation: "译", mainText: nil,
            words: [SyncedLyricWord(text: "Hello ", startMs: 1000, durationMs: 400), SyncedLyricWord(text: "there", startMs: 1400, durationMs: 600)],
            wordGroups: nil, side: .trailing,
            backgroundWords: [SyncedLyricWord(text: "(oh)", startMs: 1800, durationMs: 500)])),
        (timeMs: 3000, line: SyncedLyricLine(
            romanization: "roma", translation: nil, mainText: "整行", words: nil, wordGroups: nil, side: nil)),
    ]
    let bridged = StageLegacyBridge.document(from: windowLines)
    expectEqual(bridged.lines.map(\.text), ["Hello there", "整行"], "舞台桥接: 逐字词的尾随空格变成词界")
    expectEqual(bridged.lines[0].agentID, "v2", "舞台桥接: 居右的行换成 v2")
    expectEqual(bridged.lines[0].endMs, 2300, "舞台桥接: 行尾含背景人声")
    expectEqual(bridged.lines[1].lineSynced && bridged.lines[1].endMs == 8000, true, "舞台桥接: 整行歌词最后一行 +5s")
    expectEqual(bridged.lines[1].transliteration?.text, "roma", "舞台桥接: 罗马音变成音译")

    // ---- 可读性 ----
    func syntheticReport(background: UInt8, text: UInt8, ring: UInt8? = nil) -> StageReadability.Report {
        let w = 40, h = 40
        var mask = [UInt8](repeating: 0, count: w * h)
        var image = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let inside = x >= 15 && x < 25 && y >= 10 && y < 30
                let near = !inside && x >= 12 && x < 28 && y >= 7 && y < 33
                mask[y * w + x] = inside ? 255 : 0
                let v = inside ? text : (near ? (ring ?? background) : background)
                image[(y * w + x) * 4] = v
                image[(y * w + x) * 4 + 1] = v
                image[(y * w + x) * 4 + 2] = v
            }
        }
        return StageReadability.evaluate(composite: image, mask: mask, width: w, height: h)
    }
    expectEqual(syntheticReport(background: 0, text: 255).passes, true, "舞台可读性: 黑底白字通过")
    expectEqual(syntheticReport(background: 255, text: 255).passes, false, "舞台可读性: 白底白字不过")
    expectEqual(syntheticReport(background: 255, text: 255, ring: 40).passes, true, "舞台可读性: 白底白字垫了暗晕就过")
    let calm = StageReadability.adaptiveShadow(for: .init(meanLuminance: 0.02, luminanceStdDev: 0.01))
    let busy = StageReadability.adaptiveShadow(for: .init(meanLuminance: 0.5, luminanceStdDev: 0.3))
    expectEqual(calm.tightAlphaScale < busy.tightAlphaScale && !calm.prefersDarkText, true, "舞台可读性: 暗平背景少垫阴影,亮花背景多垫")
    expectEqual(StageReadability.adaptiveShadow(for: .init(meanLuminance: 0.95, luminanceStdDev: 0.01)).prefersDarkText, true,
                "舞台可读性: 很亮很平的背景建议换深色字")
}
