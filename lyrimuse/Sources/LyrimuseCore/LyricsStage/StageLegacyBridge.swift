import Foundation

/// 过渡数据源:把现有同步引擎给歌词窗口的整首歌(`LyricsWindowLine` / `SyncedLyricLine`)转成歌词舞台的文档模型。
/// 聚合 TTML 接进 App 之前,新表面靠它跟随真实播放。
///
/// 现有模型没有行尾:逐字行取最后一个词的结束;整行歌词取下一行行首(最后一行 +5s)。左右分栏(`side`)换成演唱者:
/// 居左 v1、居右 v2、居中 v1000(合唱),只为让舞台按同一套换边规则排。
public enum StageLegacyBridge {
    public static func document(from windowLines: [LyricsWindowLine], durationMs: Int? = nil, language: String? = nil) -> StageDocument {
        document(from: windowLines.map { (timeMs: $0.timeMs, line: $0.line) }, durationMs: durationMs, language: language)
    }

    /// 同上,按 (行首, 行) 给。
    public static func document(from entries: [(timeMs: Int, line: SyncedLyricLine)], durationMs: Int? = nil,
                                language: String? = nil) -> StageDocument {
        var lines: [StageLine] = []
        var agentsSeen: [String] = []
        let sorted = entries.enumerated().sorted { a, b in
            a.element.timeMs != b.element.timeMs ? a.element.timeMs < b.element.timeMs : a.offset < b.offset
        }.map(\.element)
        for (i, window) in sorted.enumerated() {
            let line = window.line
            let begin = window.timeMs
            let nextBegin = i + 1 < sorted.count ? sorted[i + 1].timeMs : nil
            let main: [StageSyllable]
            var lineSynced = false
            var end: Int
            if let words = line.words, !words.isEmpty {
                main = syllables(from: words)
                end = main.map(\.endMs).max() ?? begin
            } else {
                let text = (line.mainText ?? line.plainText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                end = max(begin, nextBegin ?? begin + 5000)
                main = [StageSyllable(text: text, beginMs: begin, endMs: end)]
                lineSynced = true
            }
            let background = line.backgroundWords.map(syllables(from:)) ?? []
            if let bgEnd = background.map(\.endMs).max() { end = max(end, bgEnd) }
            let agent: String?
            switch line.side {
            case .leading?: agent = "v1"
            case .trailing?: agent = "v2"
            case .center?: agent = "v1000"
            case nil: agent = nil
            }
            if let agent, !agentsSeen.contains(agent) { agentsSeen.append(agent) }
            let translation = line.translation?.trimmingCharacters(in: .whitespacesAndNewlines)
            let roman = line.romanization?.trimmingCharacters(in: .whitespacesAndNewlines)
            let backgroundRoman = line.backgroundRomanization?.trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append(StageLine(
                index: lines.count, key: "L\(lines.count + 1)", beginMs: begin, endMs: end, agentID: agent,
                lineSynced: lineSynced, main: main, background: background,
                translation: translation?.isEmpty == false ? translation : nil,
                transliteration: timedTransliteration(line) ?? (roman?.isEmpty == false ? StageTransliteration(text: roman!) : nil),
                backgroundTransliteration: backgroundRoman?.isEmpty == false ? StageTransliteration(text: backgroundRoman!) : nil))
        }
        let agents = agentsSeen.map { StageAgent(id: $0, kind: $0 == "v1000" ? .group : .person) }
        let wordTimed = lines.contains { !$0.lineSynced }
        return StageDocument(timing: wordTimed ? .word : .line, language: language, durationMs: durationMs, agents: agents,
                             lines: lines)
    }

    /// 没有时间戳的纯文本歌词(`LocalPlaybackSource.currentTrackPlainLyrics`)→ 没有时间轴的整页(`timing = .none`)。
    /// 一行原文一行,去掉首尾空白;空行不成行,记成下一行「新的一段」。全是空白时没有这份文档(nil)。
    /// 行的时间都是 0:整页不跟播放走,舞台认出 `.none` 后静态排版(见 `StageStaticPage`)。
    public static func plainDocument(_ text: String, language: String? = nil, songwriters: [String] = []) -> StageDocument? {
        var lines: [StageLine] = []
        var pendingStanza = false
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                if !lines.isEmpty { pendingStanza = true }
                continue
            }
            lines.append(StageLine(index: lines.count, key: "P\(lines.count + 1)", beginMs: 0, endMs: 0, lineSynced: true,
                                   main: [StageSyllable(text: trimmed, beginMs: 0, endMs: 0)], startsStanza: pendingStanza))
            pendingStanza = false
        }
        guard !lines.isEmpty else { return nil }
        return StageDocument(timing: .none, language: language, lines: lines, songwriters: songwriters)
    }

    /// 逐词读音(旧引擎按读音分好的组,`SyncedLyricLine.wordGroups`,Apple 那种逐词标注)→ 逐音节读音:每组一个带时间的音节
    /// (组的起止),组与组之间是词界。舞台按词对齐到原文下面、跟着唱填色(18-am-parity-visuals.md 第 29 条)。没有分组、
    /// 不是逐字行、一组读音都没有时 nil(退回整行读音)。
    static func timedTransliteration(_ line: SyncedLyricLine) -> StageTransliteration? {
        guard line.words?.isEmpty == false, let groups = line.wordGroups, !groups.isEmpty else { return nil }
        var syllables: [StageSyllable] = groups.compactMap { group in
            guard let text = group.romanization?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return StageSyllable(text: text, beginMs: group.startMs, endMs: max(group.startMs, group.endMs), spaceAfter: true)
        }
        guard !syllables.isEmpty else { return nil }
        syllables[syllables.count - 1].spaceAfter = false
        return StageTransliteration(text: StageLine.joined(syllables), syllables: syllables)
    }

    /// 逐字词 → 音节:词首尾的空白换成词界标记,纯空白的词并进前一个词的词界。
    public static func syllables(from words: [SyncedLyricWord]) -> [StageSyllable] {
        var out: [StageSyllable] = []
        for word in words {
            let text = word.text
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let leadingSpace = text.first?.isWhitespace == true
            let trailingSpace = text.last?.isWhitespace == true
            if leadingSpace, !out.isEmpty { out[out.count - 1].spaceAfter = true }
            guard !trimmed.isEmpty else { continue }
            out.append(StageSyllable(text: trimmed, beginMs: word.startMs, endMs: word.startMs + max(0, word.durationMs),
                                     spaceAfter: trailingSpace))
        }
        if !out.isEmpty { out[out.count - 1].spaceAfter = false }
        return out
    }
}
