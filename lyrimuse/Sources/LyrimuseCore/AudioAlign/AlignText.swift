import Foundation

// 文本侧:TTML 一行的主唱音节 → 对齐单元(atom)→ 模型词表里的 token 序列。
//
// atom 是「对齐出一个起点」的最小单位,也是交给引擎的 `syl` 的粒度:CJK(汉字、假名、韩文音节)一字一个;拉丁文字按词,
// 词被 TTML 音节切开时(Hel|lo)在音节边界上再切开,同一个词的几段共用一个词号(wav2vec2 只在不同词之间插 `|`)。
// 标点、空白、符号不单独成 atom,粘到前一个 atom 的文字上(行首的粘到第一个上),所以全部 atom 的文字拼起来逐字等于
// 这一行的正文(`StageLine.joined`)—— 引擎按「归一后正文相同」认这一行(lyricsagg/audio.go 的 text-changed 判据)。
// 规则对应 coreml-models.md §5 和评测 aligners.py / common.py(clean_word)。

/// 一个对齐单元。
public struct AlignAtom: Equatable, Sendable {
    public enum Script: String, Equatable, Sendable {
        /// 一个汉字 / 假名 / 韩文音节。
        case cjk
        /// 拉丁等有空格的文字里一个词(或词被音节切开的一段)。
        case word
    }

    /// 原样文字(含粘上来的标点、空白)。
    public var text: String
    /// 要念出来的部分:CJK 是那个字;词是去掉标点后的字母、数字、撇号(评测 clean_word 口径,’ 换成 ')。
    public var spoken: String
    public var script: Script
    /// 词号:同一个词的几段相同;CJK 每字一个。
    public var word: Int
    /// 起于第几个音节(调试用)。
    public var syllable: Int

    public init(text: String, spoken: String, script: Script, word: Int, syllable: Int) {
        self.text = text
        self.spoken = spoken
        self.script = script
        self.word = word
        self.syllable = syllable
    }
}

public enum AlignScript {
    /// 一字一个单元的文字:汉字(含扩展 A、兼容区、扩展 B 起的补充平面)、平假名、片假名(含半角、注音扩展)、韩文音节。
    public static func isCJKUnit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF, 0x20000...0x323AF: return true
        case 0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: return true
        case 0xAC00...0xD7A3: return true
        default: return false
        }
    }

    /// 评测只对齐 CJK 统一表意文字(U+4E00–U+9FFF、U+3400–U+4DBF)。
    public static func isEvaluatedHan(_ scalar: Unicode.Scalar) -> Bool {
        (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
    }

    /// 词里留下的字符:Unicode 字母(L*)、数字(N*)、ASCII 撇号(评测 clean_word)。
    public static func isWordScalar(_ s: Unicode.Scalar) -> Bool {
        if s == "'" { return true }
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    static func isCJK(_ ch: Character) -> Bool { ch.unicodeScalars.first.map(isCJKUnit) ?? false }

    static func isWordChar(_ ch: Character) -> Bool {
        guard let s = ch.unicodeScalars.first else { return false }
        return s == "\u{2019}" || (!isCJKUnit(s) && isWordScalar(s))
    }

    /// 一行的文字主要是哪类:CJK 字数、拉丁字母数。选模型用。
    public static func census(_ text: String) -> (cjk: Int, kana: Int, hangul: Int, latin: Int, other: Int) {
        var cjk = 0, kana = 0, hangul = 0, latin = 0, other = 0
        for s in text.unicodeScalars {
            switch s.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: kana += 1
            case 0xAC00...0xD7A3, 0x1100...0x11FF, 0x3130...0x318F: hangul += 1
            default:
                if isCJKUnit(s) {
                    cjk += 1
                } else if (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value) || (0xC0...0x24F).contains(s.value) {
                    latin += 1
                } else if s.properties.isAlphabetic {
                    other += 1
                }
            }
        }
        return (cjk, kana, hangul, latin, other)
    }
}

public enum AlignTextSplitter {
    /// 一行的主唱音节(文字 + 后面有没有空格)→ atom。没有可念文字的行返回空。
    /// 不变式:`atoms.map(\.text).joined()` == 音节文字按 `StageLine.joined` 的规则拼起来(最后一个音节后不补空格)。
    public static func atoms(syllables: [(text: String, spaceAfter: Bool)]) -> [AlignAtom] {
        var atoms: [AlignAtom] = []
        var prefix = ""
        var word = -1
        // 上一个 atom 是词、而且到目前为止没遇到空白:下一个音节开头的字母接着这个词。
        var wordOpen = false
        func attach(_ s: String) {
            if atoms.isEmpty { prefix += s } else { atoms[atoms.count - 1].text += s }
        }
        for (si, syllable) in syllables.enumerated() {
            let chars = Array(syllable.text)
            var i = 0
            while i < chars.count {
                let ch = chars[i]
                if AlignScript.isCJK(ch) {
                    word += 1
                    wordOpen = false
                    atoms.append(AlignAtom(text: prefix + String(ch), spoken: String(ch), script: .cjk, word: word, syllable: si))
                    prefix = ""
                    i += 1
                } else if AlignScript.isWordChar(ch) {
                    var text = ""
                    var spoken = ""
                    var j = i
                    while j < chars.count, !AlignScript.isCJK(chars[j]), !chars[j].isWhitespace {
                        text.append(chars[j])
                        if AlignScript.isWordChar(chars[j]) {
                            spoken.append(chars[j] == "\u{2019}" ? "'" : chars[j])
                        }
                        j += 1
                    }
                    let continues = wordOpen && i == 0 && atoms.last?.script == .word
                    if !continues { word += 1 }
                    atoms.append(AlignAtom(text: prefix + text, spoken: spoken, script: .word, word: word, syllable: si))
                    prefix = ""
                    wordOpen = true
                    i = j
                } else {
                    if ch.isWhitespace { wordOpen = false }
                    attach(String(ch))
                    i += 1
                }
            }
            if syllable.spaceAfter && si < syllables.count - 1 {
                attach(" ")
                wordOpen = false
            }
        }
        // 只剩不念的标点(prefix 没粘上任何 atom):这一行没有可对齐的单元。
        return atoms
    }

    /// 评测口径(给定单元,不经过 TTML):英语每个单元是一个词,中文每个单元是一个字。
    public static func atoms(units: [String], script: AlignAtom.Script) -> [AlignAtom] {
        units.enumerated().map { i, u in
            AlignAtom(text: u, spoken: u, script: script, word: i, syllable: i)
        }
    }
}

// MARK: - 词表与 token 化

/// CTC 模型的词表与文本规则(来自 metadata.json 的 `ctc`)。
public struct CTCVocabulary: Sendable {
    public enum Style: String, Sendable {
        /// wav2vec2:单字符 token(大写字母、撇号),词之间插分隔符。
        case characters
        /// Dolphin:units.txt 的 BPE 片段,CJK 一字一个,拉丁词按 unigram 切分。
        case pieces
    }

    public var tokens: [String]
    public var index: [String: Int]
    public var blank: Int
    public var wordDelimiter: Int?
    public var style: Style
    /// Dolphin `tokenizer.json`:单字回退(SentencePiece / NFKC 对这个字的结果)。
    public var charFallback: [String: [Int]]
    /// Dolphin `tokenizer.json` 的 unigram 片段:片段 → (分数, 词表 id)。
    public var pieceScores: [String: (score: Double, id: Int)]
    public var maxPieceLength: Int
    /// 不能当目标的 id(特殊符号:<unk>、语言标签、时间戳……)。
    public var reserved: Set<Int>

    public init(tokens: [String], blank: Int, wordDelimiter: Int?, style: Style,
                charFallback: [String: [Int]] = [:], pieceScores: [String: (score: Double, id: Int)] = [:]) {
        self.tokens = tokens
        var idx: [String: Int] = [:]
        for (i, t) in tokens.enumerated() where idx[t] == nil { idx[t] = i }
        index = idx
        self.blank = blank
        self.wordDelimiter = wordDelimiter
        self.style = style
        self.charFallback = charFallback
        self.pieceScores = pieceScores
        maxPieceLength = pieceScores.keys.map(\.count).max() ?? 0
        var reserved = Set<Int>()
        for (i, t) in tokens.enumerated() where t.count > 2 && t.hasPrefix("<") && t.hasSuffix(">") { reserved.insert(i) }
        reserved.insert(blank)
        self.reserved = reserved
    }

    public var count: Int { tokens.count }

    func id(_ piece: String) -> Int? {
        guard let i = index[piece], !reserved.contains(i) else { return nil }
        return i
    }
}

/// 把 atom 变成词表 id(−1 = 通配列)。
public struct AlignTokenizer: Sendable {
    public var vocabulary: CTCVocabulary
    /// App 里把英语里的阿拉伯数字读成英文单词(1999 → nineteen ninety nine);评测口径(对照 Python 基准)关掉,数字走通配。
    public var spellsDigits: Bool

    public init(vocabulary: CTCVocabulary, spellsDigits: Bool = true) {
        self.vocabulary = vocabulary
        self.spellsDigits = spellsDigits
    }

    /// 一个 atom 的 token(不含词分隔符)。空数组 = 这个 atom 不出声(由调用方插值)。
    public func tokens(for atom: AlignAtom) -> [Int] {
        switch vocabulary.style {
        case .characters: return characterTokens(atom.spoken)
        case .pieces: return pieceTokens(atom)
        }
    }

    // wav2vec2:lowercased → NFKD → 去掉组合类不为 0 的标量 → 大写形式是单字符 token 就用它,否则通配。
    private func characterTokens(_ spoken: String) -> [Int] {
        guard !spoken.isEmpty else { return [] }
        var out: [Int] = []
        let words = spellsDigits ? EnglishNumberWords.expand(spoken) : [spoken]
        for (w, piece) in words.enumerated() {
            if w > 0, let d = vocabulary.wordDelimiter { out.append(d) }
            let decomposed = piece.lowercased().decomposedStringWithCompatibilityMapping
            for scalar in decomposed.unicodeScalars where scalar.properties.canonicalCombiningClass == .notReordered {
                let upper = String(scalar).uppercased()
                if let id = vocabulary.id(upper) ?? vocabulary.id(String(scalar)) {
                    out.append(id)
                } else {
                    out.append(-1)
                }
            }
        }
        if out.isEmpty { out = [-1] }
        return out
    }

    // Dolphin:CJK 字 vocab[ch] → vocab["▁"+ch] → char_fallback[ch] → 通配;拉丁词按 unigram 分数切 "▁"+NFKC(小写词)。
    private func pieceTokens(_ atom: AlignAtom) -> [Int] {
        switch atom.script {
        case .cjk:
            let ch = atom.spoken
            if let id = vocabulary.id(ch) { return [id] }
            if let id = vocabulary.id("▁" + ch) { return [id] }
            if let ids = vocabulary.charFallback[ch], !ids.isEmpty {
                return ids.map { vocabulary.reserved.contains($0) ? -1 : $0 }
            }
            return [-1]
        case .word:
            guard !atom.spoken.isEmpty else { return [] }
            return unigram("▁" + atom.spoken.lowercased().precomposedStringWithCompatibilityMapping)
        }
    }

    /// SentencePiece unigram 的 Viterbi:取分数和最大的切分。切不动的字给一个很低分的单字通配,保证总能切完。
    func unigram(_ s: String) -> [Int] {
        let chars = Array(s)
        let n = chars.count
        guard n > 0 else { return [] }
        let unknownPenalty = -30.0
        var best = [Double](repeating: -.infinity, count: n + 1)
        var from = [Int](repeating: -1, count: n + 1)
        var pieceAt = [Int](repeating: -1, count: n + 1)
        best[0] = 0
        let maxLen = max(1, vocabulary.maxPieceLength)
        for end in 1...n {
            for start in max(0, end - maxLen)..<end where best[start] > -.infinity {
                let piece = String(chars[start..<end])
                if let hit = vocabulary.pieceScores[piece], !vocabulary.reserved.contains(hit.id) {
                    let score = best[start] + hit.score
                    if score > best[end] {
                        best[end] = score
                        from[end] = start
                        pieceAt[end] = hit.id
                    }
                } else if vocabulary.pieceScores.isEmpty, let id = vocabulary.id(piece) {
                    // 没有分数表时退回「越长越好」的最长匹配。
                    let score = best[start] - 1 + Double(end - start) * 0.01
                    if score > best[end] {
                        best[end] = score
                        from[end] = start
                        pieceAt[end] = id
                    }
                }
            }
            if best[end - 1] > -.infinity {
                let score = best[end - 1] + unknownPenalty
                if score > best[end] {
                    best[end] = score
                    from[end] = end - 1
                    // "▁" 自己切不出来时不出 token(词首标记本身不念)。
                    pieceAt[end] = chars[end - 1] == "▁" ? -2 : -1
                }
            }
        }
        var ids: [Int] = []
        var i = n
        while i > 0 {
            if pieceAt[i] != -2 { ids.append(pieceAt[i]) }
            i = from[i]
        }
        return ids.reversed()
    }
}

/// 整段的目标序列:每个 token 的词表 id(−1 = 通配)和属于哪个 atom(词分隔符是 −1)。
public struct AlignTargets: Equatable, Sendable {
    public var ids: [Int]
    public var owners: [Int]
    /// 每个 atom 的 token 区间(没有 token 的 atom 为 nil)。
    public var ranges: [Range<Int>?]

    public static func build(_ atoms: [AlignAtom], tokenizer: AlignTokenizer) -> AlignTargets {
        var ids: [Int] = []
        var owners: [Int] = []
        var ranges: [Range<Int>?] = []
        var lastWord: Int?
        for (ai, atom) in atoms.enumerated() {
            let toks = tokenizer.tokens(for: atom)
            guard !toks.isEmpty else {
                ranges.append(nil)
                continue
            }
            if let d = tokenizer.vocabulary.wordDelimiter, let lw = lastWord, lw != atom.word {
                ids.append(d)
                owners.append(-1)
            }
            let start = ids.count
            ids.append(contentsOf: toks)
            owners.append(contentsOf: Array(repeating: ai, count: toks.count))
            ranges.append(start..<ids.count)
            lastWord = atom.word
        }
        return AlignTargets(ids: ids, owners: owners, ranges: ranges)
    }

    /// 要从模型输出里收集的词表 id(去重、保持首次出现的顺序,不含通配)。
    public var distinctTokens: [Int] {
        var seen = Set<Int>()
        return ids.filter { $0 >= 0 && seen.insert($0).inserted }
    }

    public var needsWildcard: Bool { ids.contains(-1) }
}

/// 英语数字读法:年份按两位一读(1999 → nineteen ninety nine,2008 → two thousand eight),≤ 9999 的整数按常规读法,
/// 更长的逐位读。词里字母和数字混写(24/7 已去掉斜杠成 247、mp3)时只把数字段换掉。
public enum EnglishNumberWords {
    private static let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
                               "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

    /// 一个清洗过的词 → 若干个词(没有数字时原样一个)。
    public static func expand(_ word: String) -> [String] {
        guard word.unicodeScalars.contains(where: { ("0"..."9").contains($0) }) else { return [word] }
        var out: [String] = []
        var letters = ""
        var digits = ""
        func flushLetters() { if !letters.isEmpty { out.append(letters); letters = "" } }
        func flushDigits() { if !digits.isEmpty { out += spell(digits); digits = "" } }
        for ch in word {
            if let s = ch.unicodeScalars.first, ("0"..."9").contains(s), ch.unicodeScalars.count == 1 {
                flushLetters()
                digits.append(ch)
            } else {
                flushDigits()
                letters.append(ch)
            }
        }
        flushDigits()
        flushLetters()
        return out
    }

    static func spell(_ digits: String) -> [String] {
        guard let n = Int(digits), digits.count <= 4, !(digits.count > 1 && digits.hasPrefix("0")) else {
            return digits.compactMap { Int(String($0)) }.map { ones[$0] }
        }
        if digits.count == 4, n >= 1100, n <= 2099, n % 1000 >= 10 || n < 2000 {
            let hi = n / 100, lo = n % 100
            if lo == 0 { return under100(hi) + ["hundred"] }
            if lo < 10 { return under100(hi) + ["oh", ones[lo]] }
            return under100(hi) + under100(lo)
        }
        return cardinal(n)
    }

    private static func under100(_ n: Int) -> [String] {
        if n < 20 { return [ones[n]] }
        return n % 10 == 0 ? [tens[n / 10]] : [tens[n / 10], ones[n % 10]]
    }

    private static func cardinal(_ n: Int) -> [String] {
        if n < 100 { return under100(n) }
        if n < 1000 {
            let rest = n % 100
            return [ones[n / 100], "hundred"] + (rest == 0 ? [] : under100(rest))
        }
        let rest = n % 1000
        return under100(n / 1000) + ["thousand"] + (rest == 0 ? [] : cardinal(rest))
    }
}
