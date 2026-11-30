import Foundation

// 新歌词引擎(歌词舞台)的文档模型:一首歌一份,解析完就不再变。窗口和悬浮窗两个表面共用。
// 契约见 docs/research/lyrics-rewrite/02-implementation-plan.md §1(Lyrimuse TTML Profile v1)。
//
// 时间一律是整曲绝对毫秒。行按 begin 稳定排序过,`index` 是排序后的位置,`key` 是 TTML 里的 itunes:key(没有就补 L<n>)。

/// 一位演唱者。`group` 是合唱:换边时不算换人。
public struct StageAgent: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case person, group, other
    }

    public var id: String
    public var kind: Kind

    public init(id: String, kind: Kind) {
        self.id = id
        self.kind = kind
    }
}

/// 一个计时单元:可能是一个字、一个音节或一个词,粒度跟来源走。文字不带首尾空白,空白记成 `spaceAfter`。
public struct StageSyllable: Equatable, Sendable {
    public var text: String
    public var beginMs: Int
    public var endMs: Int
    /// 后面跟着空白,也就是词界。
    public var spaceAfter: Bool
    /// `lm:charTimes`:按字(字素)给的起点,相对 `beginMs` 的毫秒偏移;个数对不上字数时渲染侧不用。
    public var charOffsetsMs: [Int]?

    public init(text: String, beginMs: Int, endMs: Int, spaceAfter: Bool = false, charOffsetsMs: [Int]? = nil) {
        self.text = text
        self.beginMs = beginMs
        self.endMs = max(beginMs, endMs)
        self.spaceAfter = spaceAfter
        self.charOffsetsMs = charOffsetsMs
    }

    public var durationMs: Int { endMs - beginMs }
}

/// 音译:纯文本,或者逐音节带时间。
public struct StageTransliteration: Equatable, Sendable {
    public var text: String
    public var syllables: [StageSyllable]?

    public init(text: String, syllables: [StageSyllable]? = nil) {
        self.text = text
        self.syllables = syllables
    }
}

/// 一行歌词。主唱和背景人声各是一串音节;只有逐行时间的行(`lineSynced`)主唱是覆盖整行的一个音节。
public struct StageLine: Equatable, Sendable {
    public var index: Int
    public var key: String
    public var beginMs: Int
    /// 行尾 = max(行声明的结束, 行首, 本行全部主唱和背景人声音节的结束)。
    public var endMs: Int
    public var agentID: String?
    public var lineSynced: Bool
    public var main: [StageSyllable]
    /// 背景人声,原文照存(括号也在),去首尾括号由渲染侧做。没有就是空。
    public var background: [StageSyllable]
    public var translation: String?
    public var transliteration: StageTransliteration?
    /// 背景人声自己的译文、读音(Apple TTML 里 `<text for>` 内的 x-bg 段;AMLL 背景人声 span 里嵌的 x-translation / x-roman)。
    /// 原文照存(括号也在),显示时去括号由渲染侧做(`StageDuet.backgroundDisplayText`)。没有就是 nil。
    public var backgroundTranslation: String?
    public var backgroundTransliteration: StageTransliteration?
    /// 这一行前面原文有空行(新的一段)。只有没有时间轴的整页(`StageDocument.Timing.none`)按它多空一段;跟唱时不看。
    public var startsStanza: Bool

    public init(index: Int, key: String, beginMs: Int, endMs: Int, agentID: String? = nil, lineSynced: Bool = false,
                main: [StageSyllable], background: [StageSyllable] = [], translation: String? = nil,
                transliteration: StageTransliteration? = nil, startsStanza: Bool = false,
                backgroundTranslation: String? = nil, backgroundTransliteration: StageTransliteration? = nil) {
        self.index = index
        self.key = key
        self.beginMs = beginMs
        self.agentID = agentID
        self.lineSynced = lineSynced
        self.main = main
        self.background = background
        self.translation = translation
        self.transliteration = transliteration
        self.startsStanza = startsStanza
        self.backgroundTranslation = backgroundTranslation
        self.backgroundTransliteration = backgroundTransliteration
        let syllableEnd = (main + background).map(\.endMs).max() ?? beginMs
        self.endMs = max(endMs, beginMs, syllableEnd)
    }

    /// 主唱最后一个音节的结束;没有音节时是行尾。
    public var mainEndMs: Int { main.map(\.endMs).max() ?? endMs }
    /// 主唱第一个音节的开始(滚动按它算「这一行开始了」,提前唱的背景人声不算);没有主唱时是行首。
    public var mainBeginMs: Int { main.map(\.beginMs).min() ?? beginMs }
    /// 背景人声最后一个音节的结束;没有背景人声是 nil。
    public var backgroundEndMs: Int? { background.map(\.endMs).max() }
    /// 主唱和背景人声里最晚的那个结束。
    public var vocalEndMs: Int { max(mainEndMs, backgroundEndMs ?? 0) }

    /// 主唱整行文字(词界补一个空格)。
    public var text: String { Self.joined(main) }
    public var backgroundText: String { Self.joined(background) }

    public static func joined(_ syllables: [StageSyllable]) -> String {
        var out = ""
        for (i, s) in syllables.enumerated() {
            out += s.text
            if s.spaceAfter, i < syllables.count - 1 { out += " " }
        }
        return out
    }
}

/// 一首歌。
public struct StageDocument: Equatable, Sendable {
    public enum Timing: String, Equatable, Sendable {
        case word, line, none
    }

    public var timing: Timing
    /// 文档语言(`xml:lang`),判日文歌排字用。
    public var language: String?
    public var durationMs: Int?
    public var agents: [StageAgent]
    public var lines: [StageLine]
    public var songwriters: [String]
    public var translationLanguage: String?
    public var transliterationLanguage: String?
    /// 译文 / 读音是机器自动生成的:Apple TTML 的 `automaticallyCreated="true"`,聚合 TTML 的 `lm:auto="true"`(06 文档 TTML Profile)。
    /// 歌词窗口末尾据此写一句「自动生成」(AM `automaticallyCreatedDisclaimerFont`)。
    public var translationAutomaticallyCreated: Bool
    public var transliterationAutomaticallyCreated: Bool

    public init(timing: Timing = .word, language: String? = nil, durationMs: Int? = nil, agents: [StageAgent] = [],
                lines: [StageLine], songwriters: [String] = [], translationLanguage: String? = nil,
                transliterationLanguage: String? = nil, translationAutomaticallyCreated: Bool = false,
                transliterationAutomaticallyCreated: Bool = false) {
        self.timing = timing
        self.language = language
        self.durationMs = durationMs
        self.agents = agents
        self.lines = lines
        self.songwriters = songwriters
        self.translationLanguage = translationLanguage
        self.transliterationLanguage = transliterationLanguage
        self.translationAutomaticallyCreated = translationAutomaticallyCreated
        self.transliterationAutomaticallyCreated = transliterationAutomaticallyCreated
    }

    public static let empty = StageDocument(timing: .none, lines: [])

    public var isEmpty: Bool { lines.isEmpty }
    public var hasTranslation: Bool { lines.contains { $0.translation != nil } }
    public var hasTransliteration: Bool { lines.contains { $0.transliteration != nil } }

    public func agent(_ id: String?) -> StageAgent? {
        guard let id else { return nil }
        return agents.first { $0.id == id }
    }

    /// 文档是不是日文歌:声明的语言是日文,或者正文里出现了假名(排字语言、运动分流都看它)。
    public var isJapanese: Bool {
        if let language, language.lowercased().hasPrefix("ja") { return true }
        return lines.contains { line in line.main.contains { StageScript.containsKana($0.text) } }
    }
}

/// 对唱分边。只有两侧:起始侧(窗口里居左)和结束侧(居右)。
public enum StageSide: String, Equatable, Sendable {
    case start, end
}

/// 背景人声放在主唱上面还是下面。
public enum StageBackgroundPlacement: String, Equatable, Sendable {
    case before, after
}

/// 合唱行放哪一侧:跟着当前这一侧(默认,合唱不换边)/ 固定起始侧 / 固定结束侧。
public enum StageGroupSide: String, Codable, Equatable, Sendable {
    case current, start, end
}

public enum StageDuet {
    /// 每行在哪一侧,以及这首歌到底有没有两侧(都在同一侧就不按对唱排)。
    ///
    /// 规则照 Apple Music 的轮唱观感(am-lyrics 的写法):第一位 person 放起始侧,它的类型是 other 时放结束侧;之后演唱者跟
    /// 「上一位 person」不同就换边;合唱(group)不换边、也不算上一位;没有演唱者的行保持当前这一侧。这两类都不计入统计。
    /// 结束侧的行占 ≥85% 时整首翻转。
    public static func sides(for document: StageDocument, groupSide: StageGroupSide = .current) -> (sides: [StageSide], isDuet: Bool) {
        var sides: [StageSide] = []
        var counted: [Bool] = []
        var lastPerson: String?
        var lastSide: StageSide = .start
        for line in document.lines {
            guard let id = line.agentID else {
                sides.append(lastSide)
                counted.append(false)
                continue
            }
            let kind = document.agent(id)?.kind ?? Self.kind(forUndeclared: id)
            if kind == .group {
                switch groupSide {
                case .current: sides.append(lastSide)
                case .start: sides.append(.start)
                case .end: sides.append(.end)
                }
                counted.append(false)
                continue
            }
            if let last = lastPerson {
                if last != id { lastSide = lastSide == .start ? .end : .start }
            } else {
                lastSide = kind == .other ? .end : .start
            }
            lastPerson = id
            sides.append(lastSide)
            counted.append(true)
        }
        let countedSides = zip(sides, counted).filter(\.1).map(\.0)
        let endCount = countedSides.filter { $0 == .end }.count
        if !countedSides.isEmpty, Double(endCount) / Double(countedSides.count) >= 0.85 {
            sides = zip(sides, counted).map { side, isCounted in
                isCounted ? (side == .start ? .end : .start) : side
            }
        }
        let finalCounted = zip(sides, counted).filter(\.1).map(\.0)
        let isDuet = finalCounted.contains(.start) && finalCounted.contains(.end)
        return (isDuet ? sides : sides.map { _ in .start }, isDuet)
    }

    /// head 里没声明的 agent 按 id 兜底:v1000 是合唱,v2000 是 other,其余按 person。
    public static func kind(forUndeclared id: String) -> StageAgent.Kind {
        switch id.lowercased() {
        case "v1000": return .group
        case "v2000": return .other
        default: return .person
        }
    }

    /// 背景人声放主唱前还是后:背景人声第一个音节先开唱就放前面。
    public static func backgroundPlacement(_ line: StageLine) -> StageBackgroundPlacement {
        guard let bg = line.background.first, let main = line.main.first else { return .after }
        return bg.beginMs < main.beginMs ? .before : .after
    }

    /// 背景人声显示用的文字:只去掉成对包住整段的那一对半角 / 全角括号。`(ooh) yeah (ooh)` 不去(开头那个括号的配对
    /// 不是最后一个字),只有一边有括号的也不去。
    public static func backgroundDisplaySyllables(_ raw: [StageSyllable]) -> [StageSyllable] {
        var syllables = raw.filter { !$0.text.isEmpty }
        guard !syllables.isEmpty, enclosingPairCloses(StageLine.joined(syllables)) else { return syllables }
        syllables[0].text.removeFirst()
        syllables[syllables.count - 1].text.removeLast()
        return syllables.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// 背景人声的译文、读音显示用的文字:同 `backgroundDisplaySyllables`,只去掉成对包住整段的那一对括号。
    public static func backgroundDisplayText(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enclosingPairCloses(text) else { return text }
        return String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 文字是不是被一对括号整段包住:开头的开括号,它的配对正好是最后一个字。
    static func enclosingPairCloses(_ text: String) -> Bool {
        let chars = Array(text)
        guard chars.count >= 2, let open = chars.first, let close = chars.last else { return false }
        let pairs: [Character: Character] = ["(": ")", "（": "）"]
        guard let expected = pairs[open], close == expected || (open == "(" && close == "）") || (open == "（" && close == ")") else {
            return false
        }
        var depth = 0
        for (i, c) in chars.enumerated() {
            if c == "(" || c == "（" { depth += 1 }
            if c == ")" || c == "）" {
                depth -= 1
                if depth == 0 { return i == chars.count - 1 }
            }
        }
        return false
    }
}

/// 文字系统判定(运动分流、软边宽、断行都要用)。
public enum StageScript {
    /// 汉字(含扩展 A、兼容表意)。
    public static func isHan(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3134F: return true
        default: return false
        }
    }

    /// 假名(片假名中点 U+30FB 不算)。
    public static func isKana(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x30FB: return false
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: return true
        default: return false
        }
    }

    public static func isHangul(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F: return true
        default: return false
        }
    }

    /// 希伯来到阿拉伯扩展这一段(U+0590–U+08FF):连写文字,不拆字。
    public static func isRightToLeftJoining(_ s: Unicode.Scalar) -> Bool {
        (0x0590...0x08FF).contains(s.value)
    }

    public static func containsHanOrKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { isHan($0) || isKana($0) }
    }

    public static func containsKana(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isKana)
    }

    public static func containsRightToLeft(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isRightToLeftJoining)
    }

    /// 从右往左的强方向字符(希伯来、阿拉伯、叙利亚、它拿、西非书面、撒玛利亚、曼达及其表现形式)。
    public static func isStrongRightToLeft(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: return true
        default: return false
        }
    }

    /// 段落方向按第一个强方向字符定(数字、标点、空白不算)。
    public static func isRightToLeftParagraph(_ text: String) -> Bool {
        for s in text.unicodeScalars {
            if isStrongRightToLeft(s) { return true }
            if s.properties.isAlphabetic { return false }
        }
        return false
    }

    /// 软边宽按 CJK 算的文字:汉字、假名、韩文(填色那条判定含韩文,跟运动分流不同,照 am-lyrics)。
    public static func isCJKForFeather(_ text: String) -> Bool {
        text.unicodeScalars.contains { isHan($0) || isKana($0) || isHangul($0) }
    }

    /// 一个字素是不是「CJK 字」:可以在它前后断行。
    public static func isCJKGrapheme(_ ch: Character) -> Bool {
        guard let s = ch.unicodeScalars.first else { return false }
        return isHan(s) || isKana(s) || isHangul(s) || (0x3000...0x303F).contains(s.value) || (0xFF00...0xFFEF).contains(s.value)
    }

    /// 避头:不能放在一行开头的字(收尾标点、小假名、长音符)。
    public static let noLineStart: Set<Character> = Set("、。，．,.!！?？:：;；)）」』】〉》〕］}｝\"”’ーぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ々…‥〜～・")
    /// 避尾:不能放在一行末尾的字(开头括号)。
    public static let noLineEnd: Set<Character> = Set("(（「『【〈《〔［{｛“‘")

    /// 标点(断行时「标点之后」优先)。
    public static func isPunctuation(_ ch: Character) -> Bool {
        ch.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) }
    }
}
