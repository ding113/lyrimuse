import Foundation

/// 设置页里歌词窗口预览放的那首「歌」:几句自我说明的示例(随界面语言,由 App 传进来;不是任何真实歌曲的歌词),逐字计时,
/// 两位演唱者轮唱、一句带背景人声、一句带读音,每句带译文,放完从头再来。窗口的几项设置(字号、行距、对齐、译文、读音、景深)
/// 在它上面都看得出来。
public enum LyricsWindowPreviewSample {
    public struct Line: Equatable, Sendable {
        public var agent: String
        public var text: String
        public var translation: String?
        public var transliteration: String?
        /// 背景人声(括号由这里加上,渲染侧去掉一对外层括号)。
        public var background: String?

        public init(agent: String, text: String, translation: String? = nil, transliteration: String? = nil,
                    background: String? = nil) {
            self.agent = agent
            self.text = text
            self.translation = translation
            self.transliteration = transliteration
            self.background = background
        }
    }

    /// 一句唱多久、句与句之间空多久、第一句之前空多久、最后一句之后停多久(毫秒)。
    public static let lineMs = 3_400
    public static let gapMs = 450
    public static let leadInMs = 900
    public static let tailMs = 1_800

    /// 一遍多长(`StageDocument.durationMs` 也是它)。
    public static func loopMs(lineCount: Int) -> Int {
        leadInMs + lineCount * (lineMs + gapMs) - gapMs + tailMs
    }

    public static func document(_ script: [Line]) -> StageDocument {
        var lines: [StageLine] = []
        var agentsSeen: [String] = []
        for (i, entry) in script.enumerated() {
            let begin = leadInMs + i * (lineMs + gapMs)
            let main = syllables(entry.text, beginMs: begin, durationMs: lineMs - 300)
            guard !main.isEmpty else { continue }
            var background: [StageSyllable] = []
            if let bg = entry.background?.trimmingCharacters(in: .whitespacesAndNewlines), !bg.isEmpty {
                // 背景人声跟在主唱后半截,唱到主唱结束之后一点(看得出「只在当前行展开」)。
                background = syllables("(" + bg + ")", beginMs: begin + lineMs / 2, durationMs: lineMs / 2 + 500)
            }
            let end = max(main.last?.endMs ?? begin, background.last?.endMs ?? begin)
            if !agentsSeen.contains(entry.agent) { agentsSeen.append(entry.agent) }
            lines.append(StageLine(index: lines.count, key: "L\(lines.count + 1)", beginMs: begin, endMs: end,
                                   agentID: entry.agent, main: main, background: background,
                                   translation: entry.translation,
                                   transliteration: entry.transliteration.map { StageTransliteration(text: $0) }))
        }
        let agents = agentsSeen.map { StageAgent(id: $0, kind: $0 == "v1000" ? .group : .person) }
        return StageDocument(timing: .word, durationMs: loopMs(lineCount: script.count), agents: agents, lines: lines)
    }

    /// 一句的音节:有空格的文字按词分,没有空格的(中日韩、泰文)按字分;时间按字数加权分,长词唱得长一点。
    public static func syllables(_ text: String, beginMs: Int, durationMs: Int) -> [StageSyllable] {
        let words = text.split(separator: " ").map(String.init).filter { !$0.isEmpty }
        let spaced = words.count > 1
        let units = spaced ? words : text.map { String($0) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !units.isEmpty else { return [] }
        let weights = units.map { Double(max(1, min(8, $0.count))) + 1 }
        let total = weights.reduce(0, +)
        var cursor = Double(beginMs)
        var out: [StageSyllable] = []
        for (k, unit) in units.enumerated() {
            let length = Double(durationMs) * weights[k] / total
            let start = Int(cursor.rounded())
            let end = max(start + 60, Int((cursor + length).rounded()) - 20)
            out.append(StageSyllable(text: unit, beginMs: start, endMs: end, spaceAfter: spaced && k < units.count - 1))
            cursor += length
        }
        return out
    }
}
