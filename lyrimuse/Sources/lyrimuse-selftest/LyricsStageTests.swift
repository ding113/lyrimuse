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
                 "amll-inline.ttml"] {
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

    // ---- 时间线:高亮结束 ----
    func line(_ i: Int, _ b: Int, _ e: Int, words: [(String, Int, Int)]? = nil, bg: [(String, Int, Int)] = [],
              agent: String? = nil) -> StageLine {
        let main = (words ?? [("w\(i)", b, e)]).enumerated().map { k, w in
            StageSyllable(text: w.0, beginMs: w.1, endMs: w.2, spaceAfter: k < (words?.count ?? 1) - 1)
        }
        let background = bg.enumerated().map { k, w in StageSyllable(text: w.0, beginMs: w.1, endMs: w.2, spaceAfter: k < bg.count - 1) }
        return StageLine(index: i, key: "L\(i + 1)", beginMs: b, endMs: e, agentID: agent, main: main, background: background)
    }
    let seq = StageTimeline(document: StageDocument(lines: [line(0, 1000, 3000), line(1, 4000, 6000), line(2, 14000, 16000)]))
    expectEqual(seq.highlightEndMs, [4000, 6000, 16200], "舞台时间线: 间隔 <7s 保持到下一行;≥7s 到行尾;最后一行 +200ms")
    let sameStart = StageTimeline(document: StageDocument(lines: [line(0, 1000, 3000), line(1, 1000, 3500), line(2, 5000, 6000)]))
    expectEqual(sameStart.highlightEndMs[0], 3200, "舞台时间线: 下一行同时开始,本行到行尾 +200ms,不延长")
    expectEqual(sameStart.activeLines(at: 2000), [0, 1], "舞台时间线: 同时开始的两行同时高亮")
    let overlap = StageTimeline(document: StageDocument(lines: [line(0, 1000, 5000), line(1, 4000, 7000)]))
    expectEqual(overlap.highlightEndMs[0], 5000, "舞台时间线: 跟下一行重叠时到行尾")
    let bgTail = StageTimeline(document: StageDocument(lines: [
        line(0, 1000, 3000, bg: [("(la", 2500, 3000), ("la)", 3000, 6000)]), line(1, 4000, 7000),
    ]))
    expectEqual(bgTail.highlightEndMs[0], 4000, "舞台时间线: 背景人声尾巴晚于下一行起点时,截在 max(主唱尾, 下一行起点)")
    let nested = StageTimeline(document: StageDocument(lines: [line(0, 10000, 30000), line(1, 12000, 13000), line(2, 19000, 21000)]))
    expectEqual(nested.highlightEndMs[1], 13200, "舞台时间线: 被长行包住的短行唱完就熄,不陪着亮到下一行")
    expectEqual(nested.activeLines(at: 15000), [0], "舞台时间线: 短行熄了,长行还亮")
    var capped = StageTimelineConfig()
    capped.maxSelectedLines = 1
    expectEqual(StageTimeline(document: sameStart.document, config: capped).activeLines(at: 2000), [1],
                "舞台时间线: maxSelectedLines 设了上限时只留最晚开始的")

    // ---- 时间线:锚、滚动组、真重叠 ----
    let callResponse = StageTimeline(document: StageDocument(lines: [
        line(0, 1000, 6000, words: [("a", 1000, 2000), ("b", 2000, 3000), ("c", 4500, 5000), ("d", 5000, 6000)]),
        line(1, 3000, 4000), line(2, 7000, 9000),
    ]))
    expectEqual(callResponse.substantialOverlap[0], true, "舞台时间线: 下一行开始后本行还有 2 个词,是真重叠")
    expectEqual(callResponse.focus(at: 3500, scrollTime: 3900), .line(0), "舞台时间线: 呼应时锚留在还在唱的前一行")
    expectEqual(callResponse.focus(at: 6400, scrollTime: 6900), .line(0), "舞台时间线: 都唱完了、下一行还没到时留在最后熄灭的行,不退回唱完的短行")
    expectEqual(callResponse.focus(at: 6600, scrollTime: 7100), .line(2), "舞台时间线: 下一行到了(按预测时刻)锚往后走")
    let tailNoise = StageTimeline(document: StageDocument(lines: [
        line(0, 1000, 3100, words: [("a", 1000, 2000), ("b", 2000, 3100)]), line(1, 3000, 5000),
    ]))
    expectEqual(tailNoise.substantialOverlap[0], false, "舞台时间线: 只拖一个尾音不算真重叠")
    expectEqual(tailNoise.focus(at: 3050, scrollTime: 3400), .line(1), "舞台时间线: 尾音噪声不留锚")
    let grouped = StageTimeline(document: StageDocument(lines: [line(0, 1000, 3000), line(1, 1300, 3000), line(2, 5000, 6000)]))
    expectEqual(grouped.scrollGroupLeader, [0, 0, 2], "舞台时间线: 0.54s 内开始的行并进同一次滚动")
    expectEqual(grouped.focus(at: 1500, scrollTime: 1900), .line(0), "舞台时间线: 被并进的行到点不再单独触发滚动")
    expectEqual(grouped.focusRange(focus: .line(0), active: [0, 1]), 0...1, "舞台时间线: 滚动组和高亮行都在景深 0 的区间里")
    expectEqual(seq.focus(at: 0, scrollTime: 350), .line(0), "舞台时间线: 一行都没开始时锚在第一行")
    expectEqual(seq.lookAheadMs(at: 1500), 500, "舞台时间线: 提前量 clamp(下一行起点 − 本行终点, 350, 500)")
    expectEqual(overlap.lookAheadMs(at: 4500), 350, "舞台时间线: 重叠时提前量取下限")
    let bgEarly = StageTimeline(document: StageDocument(lines: [
        line(0, 1000, 3000), line(1, 3500, 6000, words: [("x", 4500, 6000)], bg: [("(pre)", 3500, 4300)]),
    ]))
    expectEqual(bgEarly.focus(at: 3700, scrollTime: 4000), .line(0), "舞台时间线: 提前唱的背景人声不让下一行抢先拿锚")
    expectEqual(bgEarly.activeLines(at: 3700), [1], "舞台时间线: 背景人声开唱时这一行已经高亮(行窗口含背景人声)")

    // ---- 时间线:间奏 ----
    let gaps = StageTimeline(document: StageDocument(lines: [
        line(0, 8000, 10000, bg: [("(o)", 9000, 11000)]), line(1, 18000, 19000), line(2, 25900, 27000),
    ]))
    expectEqual(gaps.interludes.map(\.afterLine), [-1, 0], "舞台时间线: 前奏 ≥7s 出点;6.9s 的间隔不出点")
    expectEqual(gaps.interludes.first?.visibleStartMs, 0, "舞台时间线: 前奏不等")
    expectEqual(gaps.interludes.last.map { [$0.startMs, $0.visibleStartMs, $0.endMs] }, [11000, 11500, 18000],
                "舞台时间线: 间奏从含背景人声尾巴的最晚结束算,出现前等 500ms")
    expectEqual(gaps.focus(at: 14000, scrollTime: 14400), .interlude(1), "舞台时间线: 间奏点占锚")
    expectEqual(gaps.focus(at: 17600, scrollTime: 17950), .line(1), "舞台时间线: 间奏点开始收起时锚交给下一行")
    let chain = StageTimeline(document: StageDocument(lines: [line(0, 1000, 20000), line(1, 2000, 3000), line(2, 22000, 23000)]))
    expectEqual(chain.interludes.isEmpty, true, "舞台时间线: 长行包住短行时不提前出间奏(按全部已开始行的最晚结束算)")

    // ---- 背景人声延续 ----
    if let carryDoc = stageParse(stageFixture("background-carry.ttml")) {
        let t = StageTimeline(document: carryDoc)
        expectEqual(t.carries[2] != nil, true, "舞台背景人声: 比主唱多唱 ≥800ms 的延续到下一行")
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
    expectEqual(tick.jumped, true, "舞台时钟: 往前多走超过 150ms 算跳转")
    tick = clock.advance(sampleMs: 10_300, rate: 1, playing: true, dtMs: 16)
    expectEqual(tick.jumped, true, "舞台时钟: 往回退超过容差算跳转")
    tick = clock.advance(sampleMs: 10_316, rate: 2, playing: true, dtMs: 16)
    expectEqual(tick.jumped, true, "舞台时钟: 换速率重新起锚")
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
    var gated = StageLayoutOptions()
    gated.songMedianSyllableMs = 400
    let constellation = StageLayoutEngine.layoutVocal(["con", "stel", "la", "tion"].enumerated().map { i, s in
        StageSyllable(text: s, beginMs: i * 400, endMs: i * 400 + 400)
    }, style: style, maxWidth: 2000, options: gated)
    expectEqual(constellation.words.first?.mode, .lift, "舞台排版: 几个短音节拼成的长词不算长音(最长单音节门槛)")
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
            let pose = StageMotion.emphasisGlyph(at: t, glyphStartMs: word.glyphs[0].startMs, ordinal: 0, word: word,
                                                 fontSize: 40, motion)
            peakScale = max(peakScale, pose.scale)
            peakGlow = max(peakGlow, pose.glow)
        }
        expectEqual(peakScale > 1.05 && peakScale <= 1.1 + 1e-9, true, "舞台运动: 长音放大峰值不超过 1 + emphasizingScaleRange(\(peakScale))")
        expectEqual(peakGlow > 0.3 && peakGlow <= 0.45 + 1e-9, true, "舞台运动: 辉光峰值 ≤ glowRange(\(peakGlow))")
        let after = StageMotion.emphasisGlyph(at: 40_000, glyphStartMs: word.glyphs[0].startMs, ordinal: 0, word: word,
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
