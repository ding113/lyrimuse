import CoreGraphics
import CoreText
import Foundation

// 歌词舞台的排版(02-implementation-plan.md §3.3):Core Text 排一行,按字素拆开,得到每个字素的位置和时间、每个词在各折行里的
// 那一段(填色用)、每个词的运动方式(抬升 / 逐字上浮 / 长音强调)。窗口和悬浮窗共用,纯计算,不画任何东西。
//
// 坐标:点,原点在块的左上,y 向下。每个折行自己一条 CTLine(`StageRow.line`),画字时就用它画,量和画同一条线、同一个基线。

/// 一种文字(主唱、背景人声、译文……)的排字样式。
public struct StageTypesetStyle: @unchecked Sendable {
    public var font: CTFont
    /// 额外字距(em),小字号加一点正字距比加粗描边更好认。
    public var trackingEm: CGFloat
    /// 排字语言(`ja`、`zh-Hant`);nil = 按系统语言挑补字字体。
    public var language: String?
    /// 折行之间的额外间距(em)。
    public var rowGapEm: CGFloat

    public init(font: CTFont, trackingEm: CGFloat = 0, language: String? = nil, rowGapEm: CGFloat = 0.08) {
        self.font = font
        self.trackingEm = trackingEm
        self.language = language
        self.rowGapEm = rowGapEm
    }

    public var fontSize: CGFloat { CTFontGetSize(font) }

    public func attributedString(_ text: String) -> NSAttributedString {
        var attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        if trackingEm != 0 { attrs[NSAttributedString.Key(kCTKernAttributeName as String)] = trackingEm * fontSize }
        if let language { attrs[NSAttributedString.Key(kCTLanguageAttributeName as String)] = language }
        return NSAttributedString(string: text, attributes: attrs)
    }
}

/// 一个字素(用户眼里的一个字)。
public struct StageGrapheme: Sendable {
    public var text: String
    /// 在所在折行字符串里的 UTF-16 范围(画单个字形时用)。
    public var utf16Range: Range<Int>
    /// 折行坐标里的左右边。
    public var x0: CGFloat
    public var x1: CGFloat
    public var isSpace: Bool
    /// 属于第几个音节;音节之间补的空格是 −1。
    public var syllable: Int
    /// 这个字的填色时间:音节时间按字宽(或 `lm:charTimes`)分给每个字。
    public var beginMs: Double
    public var endMs: Double
    /// 属于第几个词(按空白分);空白是 −1。
    public var word: Int
}

/// 一个折行。
public struct StageRow: @unchecked Sendable {
    public var text: String
    public var line: CTLine
    /// 排版宽(不含首尾空白)。
    public var width: CGFloat
    public var ascent: CGFloat
    public var descent: CGFloat
    public var height: CGFloat
    /// 在块里的位置:左上角。x 由对齐决定。
    public var x: CGFloat
    public var y: CGFloat
    public var graphemes: [StageGrapheme]
}

/// 填色的一段:一个音节(或它落在这一折行里的那部分)。
public struct StageSweepSegment: Equatable, Sendable {
    public var x0: CGFloat
    public var x1: CGFloat
    public var beginMs: Double
    public var endMs: Double
}

/// 一个词落在某一折行里的那一段:填色按它算。
public struct StageWordPiece: Sendable {
    public var row: Int
    public var word: Int
    /// 在 `StageRow.graphemes` 里的下标范围(不含空白)。
    public var graphemes: Range<Int>
    public var x0: CGFloat
    public var x1: CGFloat
    /// 串行化过的音节段:后一段不早于前一段结束,都在 [startMs, endMs] 里。
    public var segments: [StageSweepSegment]
    public var startMs: Double
    public var endMs: Double
    /// 软边开始进场的时刻:有预填时早于 `startMs`。
    public var epochMs: Double
    /// 没有预填:软边从词外整段滑入。
    public var enterFromOutside: Bool
    /// 软边宽(em)。
    public var featherEm: CGFloat
    /// 从右往左的文字:几何镜像、时间不镜像,填色从右往左走。
    public var rightToLeft: Bool = false
}

/// 词的运动方式。分流照 AM:含汉字或假名且 ≥2 字 → 逐字上浮(am-lyrics 引原生判断,韩文不算在内);其他文字(含韩文)
/// 非背景人声、时长 ≥1s、2–7 个字母 → 长音强调(原版拟合的门槛,按字母数,标点不算);其余整词抬升;RTL 连写文字不拆字,
/// 整词抬升。
public enum StageMotionMode: String, Sendable {
    case none, lift, rise, emphasis
}

/// 一个词怎么动。字形(逐字上浮、长音强调)按 (折行, 字素下标) 引用。
public struct StageWordMotion: Sendable {
    public struct Glyph: Equatable, Sendable {
        public var row: Int
        public var index: Int
        /// 这个字的运动起点(毫秒)。长音强调时是这个字形窗口的起点。
        public var startMs: Double
        /// 在词里是第几个字。
        public var ordinal: Int
        /// 长音强调时这个字形窗口的长度(毫秒);别的方式不用。
        public var lengthMs: Double = 0
    }

    public var word: Int
    public var mode: StageMotionMode
    public var startMs: Double
    public var endMs: Double
    public var glyphs: [Glyph]
    /// 长音强调要用的词时长(秒)和字数。
    public var durationSeconds: Double
    public var glyphCount: Int
}

/// 一段人声(主唱或背景人声)的排版结果。
public struct StageVocalLayout: @unchecked Sendable {
    public var rows: [StageRow]
    public var pieces: [StageWordPiece]
    public var words: [StageWordMotion]
    /// 块的宽(= 排版时给的可用宽)和高。
    public var width: CGFloat
    public var height: CGFloat
    public var fontSize: CGFloat
    /// 整段按从右往左排(首个强方向字符是希伯来、阿拉伯这类文字)。
    public var rightToLeft: Bool = false
    /// 所有折行里最宽的那一行。
    public var contentWidth: CGFloat { rows.map(\.width).max() ?? 0 }

    public static let empty = StageVocalLayout(rows: [], pieces: [], words: [], width: 0, height: 0, fontSize: 0)
}

/// 一段纯文字(译文、整行音译)的排版结果。
public struct StageParagraphLayout: @unchecked Sendable {
    public var rows: [StageRow]
    public var width: CGFloat
    public var height: CGFloat
    public var fontSize: CGFloat

    public init(rows: [StageRow], width: CGFloat, height: CGFloat, fontSize: CGFloat) {
        self.rows = rows
        self.width = width
        self.height = height
        self.fontSize = fontSize
    }
}

public enum StageAlignment: String, Codable, Sendable {
    case start, center, end
}

/// 排版选项。
public struct StageLayoutOptions: Sendable {
    public var alignment: StageAlignment
    /// 软边宽(em):拉丁 0.75,长词最宽加 0.45,CJK 0.3(am-lyrics)。
    public var featherEm: CGFloat = 0.75
    public var longWordExtraFeatherEm: CGFloat = 0.45
    public var cjkFeatherEm: CGFloat = 0.3
    /// 预填:两词之间的空隙 ≤ 这么多毫秒时下一个词提前开始填。
    public var preWipeMaxGapMs: Double = 180
    public var preWipeMinMs: Double = 80
    public var preWipeMaxMs: Double = 240
    /// 预填不早于上一个词结束前这么多毫秒。
    public var preWipeHandoffLeadMs: Double = 100
    /// 长音强调门槛(原版拟合):从开唱到唱完 ≥ 这么多毫秒,字母数(`CharacterSet.letters`,标点、数字不算)在范围里。
    /// 原版另有的 lyra「最长单音节」门槛去掉了(它削弱了原版行为,16 审计第 19 条)。
    public var emphasisMinDurationMs: Double = 1000
    public var emphasisMinLetters: Int = 2
    public var emphasisMaxLetters: Int = 7
    /// 长音强调的逐字形错开:一步 = 词长 × min(这个, `emphasisGlyphStaggerSpan` ÷ (字形数 − 1))。
    public var emphasisGlyphStaggerMax: Double = 0.125
    public var emphasisGlyphStaggerSpan: Double = 0.5
    /// CJK 逐字上浮的错开:每个字在自己的填色起点之后再晚 min(字时长 × `riseDelayFraction`, `riseMaxDelayMs`) 起浮。
    public var riseDelayFraction: Double = 0.4
    public var riseMaxDelayMs: Double = 50
    public var isBackground: Bool = false
    /// 逐行歌词:不做逐词运动。
    public var lineSynced: Bool = false
    /// 不做任何逐词运动(读音、译文这类跟唱的副行)。
    public var noMotion: Bool = false
    /// 句末补满(原版 `KaraokeFill.tailClamped`,AM `lineFinishProgressAnimationDuration` 那一类):最后一个词的填色最晚在
    /// 这一刻走完(= 下一句起点 − 140ms);压完不足 `lineFinishMinFillMs` 时按下限留够看得见的扫动。nil = 不压。
    public var lineFinishByMs: Double?
    public var lineFinishMinFillMs: Double = 120

    public init(alignment: StageAlignment = .start) {
        self.alignment = alignment
    }
}

public enum StageLayoutEngine {
    // MARK: - 人声块

    /// 排一段人声。`maxWidth` 是可用宽,超过就折行(均衡折行,CJK 遵守避头尾)。
    public static func layoutVocal(_ syllables: [StageSyllable], style: StageTypesetStyle, maxWidth: CGFloat,
                                   options: StageLayoutOptions) -> StageVocalLayout {
        guard !syllables.isEmpty else { return .empty }
        // 1. 拼整行字符串,记下每个音节的 UTF-16 范围。
        var text = ""
        var syllableRanges: [Range<Int>] = []
        var cursor = 0
        for (i, s) in syllables.enumerated() {
            let length = (s.text as NSString).length
            syllableRanges.append(cursor..<(cursor + length))
            text += s.text
            cursor += length
            if s.spaceAfter, i < syllables.count - 1 {
                text += " "
                cursor += 1
            }
        }
        // 2. 拆字素,量整行里的位置(决定折行用)。
        let full = CTLineCreateWithAttributedString(style.attributedString(text))
        var units: [(text: String, range: Range<Int>, syllable: Int, isSpace: Bool, width: CGFloat)] = []
        var offset = 0
        for ch in text {
            let length = String(ch).utf16.count
            let range = offset..<(offset + length)
            let syllable = syllableRanges.firstIndex { $0.contains(range.lowerBound) } ?? -1
            let x0 = CTLineGetOffsetForStringIndex(full, range.lowerBound, nil)
            let x1 = CTLineGetOffsetForStringIndex(full, range.upperBound, nil)
            units.append((String(ch), range, syllable, ch.isWhitespace, abs(x1 - x0)))
            offset += length
        }
        // 3. 断点与均衡折行。
        let breaks = breakOpportunities(units.map { ($0.text, $0.isSpace) })
        let rowsOfUnits = balancedRows(widths: units.map(\.width), isSpace: units.map(\.isSpace), breaks: breaks,
                                       maxWidth: maxWidth)
        // 4. 每个折行自己排一次,量精确位置。
        var rows: [StageRow] = []
        var y: CGFloat = 0
        let fontAscent = CTFontGetAscent(style.font), fontDescent = CTFontGetDescent(style.font)
        let fontLeading = CTFontGetLeading(style.font)
        for (r, unitRange) in rowsOfUnits.enumerated() {
            var lo = unitRange.lowerBound, hi = unitRange.upperBound
            while lo < hi, units[lo].isSpace { lo += 1 }
            while hi > lo, units[hi - 1].isSpace { hi -= 1 }
            guard lo < hi else { continue }
            let base = units[lo].range.lowerBound
            let rowText = (text as NSString).substring(with: NSRange(location: base, length: units[hi - 1].range.upperBound - base))
            let line = CTLineCreateWithAttributedString(style.attributedString(rowText))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            ascent = max(ascent, fontAscent)
            descent = max(descent, fontDescent)
            var graphemes: [StageGrapheme] = []
            for u in units[lo..<hi] {
                let local = (u.range.lowerBound - base)..<(u.range.upperBound - base)
                let x0 = CTLineGetOffsetForStringIndex(line, local.lowerBound, nil)
                let x1 = CTLineGetOffsetForStringIndex(line, local.upperBound, nil)
                graphemes.append(StageGrapheme(text: u.text, utf16Range: local, x0: min(x0, x1), x1: max(x0, x1),
                                               isSpace: u.isSpace, syllable: u.isSpace && u.syllable < 0 ? -1 : u.syllable,
                                               beginMs: 0, endMs: 0, word: -1))
            }
            let height = ceil(ascent + descent + max(0, fontLeading))
            if r > 0, !rows.isEmpty { y += style.rowGapEm * style.fontSize }
            rows.append(StageRow(text: rowText, line: line, width: width, ascent: ascent, descent: descent, height: height,
                                 x: 0, y: y, graphemes: graphemes))
            y += height
        }
        // 5. 字素时间:音节时间按字宽(或 charTimes)分给它的字。
        assignTimes(&rows, syllables: syllables)
        // 6. 词:按空白分;记下每个字属于哪个词。
        var wordIndex = -1
        var previousWasSpace = true
        for r in rows.indices {
            previousWasSpace = true
            for g in rows[r].graphemes.indices {
                if rows[r].graphemes[g].isSpace {
                    previousWasSpace = true
                    continue
                }
                if previousWasSpace && !(r > 0 && g == 0 && continuesWord(rows, row: r)) { wordIndex += 1 }
                if wordIndex < 0 { wordIndex = 0 }
                rows[r].graphemes[g].word = wordIndex
                previousWasSpace = false
            }
        }
        // 7. 对齐(从右往左的文字起始侧在右)。
        let rightToLeft = StageScript.isRightToLeftParagraph(text)
        var alignment = options.alignment
        if rightToLeft {
            alignment = alignment == .start ? .end : alignment == .end ? .start : .center
        }
        for r in rows.indices {
            switch alignment {
            case .start: rows[r].x = 0
            case .center: rows[r].x = max(0, (maxWidth - rows[r].width) / 2)
            case .end: rows[r].x = max(0, maxWidth - rows[r].width)
            }
        }
        var pieces = wordPieces(rows, syllables: syllables, options: options)
        for i in pieces.indices { pieces[i].rightToLeft = rightToLeft }
        let words = motionPlans(rows, options: options)
        return StageVocalLayout(rows: rows, pieces: pieces, words: words, width: maxWidth, height: y, fontSize: style.fontSize,
                                rightToLeft: rightToLeft)
    }

    /// 上一折行最后一个字和这一折行第一个字之间没有空白:一个词被折开了(CJK 长段、超宽的词)。
    private static func continuesWord(_ rows: [StageRow], row r: Int) -> Bool {
        guard r > 0, let last = rows[r - 1].graphemes.last, let first = rows[r].graphemes.first else { return false }
        guard let ch = first.text.first else { return false }
        return !last.isSpace && !first.isSpace && last.syllable == first.syllable && last.syllable >= 0
            && !StageScript.isCJKGrapheme(ch)
    }

    // MARK: - 时间

    private static func assignTimes(_ rows: inout [StageRow], syllables: [StageSyllable]) {
        // 每个音节的字(跨折行也算在一起)。
        var members: [[(row: Int, index: Int)]] = Array(repeating: [], count: syllables.count)
        for r in rows.indices {
            for g in rows[r].graphemes.indices {
                let s = rows[r].graphemes[g].syllable
                guard s >= 0, !rows[r].graphemes[g].isSpace else { continue }
                members[s].append((r, g))
            }
        }
        for (s, list) in members.enumerated() where !list.isEmpty {
            let syllable = syllables[s]
            let begin = Double(syllable.beginMs), end = Double(max(syllable.endMs, syllable.beginMs))
            if let offsets = syllable.charOffsetsMs, offsets.count == list.count {
                for (k, m) in list.enumerated() {
                    let b = begin + Double(offsets[k])
                    let e = k + 1 < list.count ? begin + Double(offsets[k + 1]) : end
                    rows[m.row].graphemes[m.index].beginMs = min(max(b, begin), end)
                    rows[m.row].graphemes[m.index].endMs = min(max(e, b), end)
                }
                continue
            }
            let widths = list.map { max(0.5, rows[$0.row].graphemes[$0.index].x1 - rows[$0.row].graphemes[$0.index].x0) }
            let total = widths.reduce(0, +)
            var acc: CGFloat = 0
            for (k, m) in list.enumerated() {
                let b = begin + (end - begin) * Double(acc / total)
                acc += widths[k]
                let e = begin + (end - begin) * Double(acc / total)
                rows[m.row].graphemes[m.index].beginMs = b
                rows[m.row].graphemes[m.index].endMs = e
            }
        }
        // 空白:取前一个字的结束,不参与填色。
        for r in rows.indices {
            var last = 0.0
            for g in rows[r].graphemes.indices {
                if rows[r].graphemes[g].isSpace {
                    rows[r].graphemes[g].beginMs = last
                    rows[r].graphemes[g].endMs = last
                } else {
                    last = rows[r].graphemes[g].endMs
                }
            }
        }
    }

    // MARK: - 填色段

    private static func wordPieces(_ rows: [StageRow], syllables: [StageSyllable], options: StageLayoutOptions) -> [StageWordPiece] {
        var pieces: [StageWordPiece] = []
        for (r, row) in rows.enumerated() {
            var g = 0
            while g < row.graphemes.count {
                guard !row.graphemes[g].isSpace else {
                    g += 1
                    continue
                }
                let word = row.graphemes[g].word
                var end = g
                while end < row.graphemes.count, !row.graphemes[end].isSpace, row.graphemes[end].word == word { end += 1 }
                let glyphs = row.graphemes[g..<end]
                // 同一音节连着的字并成一段。
                var segments: [StageSweepSegment] = []
                var lastSyllable = Int.min
                for glyph in glyphs {
                    if !segments.isEmpty, glyph.syllable == lastSyllable {
                        segments[segments.count - 1].x0 = min(segments[segments.count - 1].x0, glyph.x0)
                        segments[segments.count - 1].x1 = max(segments[segments.count - 1].x1, glyph.x1)
                        segments[segments.count - 1].endMs = max(segments[segments.count - 1].endMs, glyph.endMs)
                    } else {
                        segments.append(StageSweepSegment(x0: glyph.x0, x1: glyph.x1, beginMs: glyph.beginMs, endMs: glyph.endMs))
                        lastSyllable = glyph.syllable
                    }
                }
                let text = glyphs.map(\.text).joined()
                let cjk = StageScript.isCJKForFeather(text)
                let count = glyphs.count
                let extra = options.longWordExtraFeatherEm * min(1, max(0, CGFloat(count - 6) / 10))
                let feather = cjk ? options.cjkFeatherEm : options.featherEm + extra
                pieces.append(StageWordPiece(row: r, word: word, graphemes: g..<end,
                                             x0: glyphs.map(\.x0).min() ?? 0, x1: glyphs.map(\.x1).max() ?? 0,
                                             segments: segments, startMs: segments.map(\.beginMs).min() ?? 0,
                                             endMs: segments.map(\.endMs).max() ?? 0, epochMs: 0, enterFromOutside: true,
                                             featherEm: feather))
                g = end
            }
        }
        // 串行化、词重叠收尾、预填(按词序,跨折行也接着算)。
        for i in pieces.indices {
            let start = pieces[i].startMs
            var end = max(start + 1, pieces[i].endMs)
            if i + 1 < pieces.count, pieces[i + 1].word != pieces[i].word {
                // 前一个词的边缘在下一个词开始时走完。
                let nextStart = pieces[i + 1].startMs
                if nextStart > start { end = min(end, nextStart) }
            }
            var previousEnd = start
            var serial: [StageSweepSegment] = []
            for seg in pieces[i].segments {
                let b = min(max(seg.beginMs, previousEnd), end)
                let e = min(max(seg.endMs, b), end)
                serial.append(StageSweepSegment(x0: seg.x0, x1: seg.x1, beginMs: b, endMs: e))
                previousEnd = e
            }
            pieces[i].segments = serial
            pieces[i].endMs = end
            pieces[i].epochMs = start
            pieces[i].enterFromOutside = true
            guard i > 0 else { continue }
            let prev = pieces[i - 1]
            if prev.word != pieces[i].word, prev.row == pieces[i].row {
                let prevEnd = min(prev.endMs, start)
                if prev.startMs < start, prevEnd > prev.startMs, start - prevEnd <= options.preWipeMaxGapMs {
                    let count = Double(pieces[i].graphemes.count)
                    let duration = min(options.preWipeMaxMs, max(options.preWipeMinMs, 64 + 9 * count))
                    pieces[i].epochMs = max(start - duration, prevEnd - options.preWipeHandoffLeadMs)
                    pieces[i].enterFromOutside = false
                }
            }
        }
        if let finishBy = options.lineFinishByMs { clampLineTail(&pieces, finishByMs: finishBy, minFillMs: options.lineFinishMinFillMs) }
        return pieces
    }

    /// 句末补满(原版 `KaraokeFill.tailClamped`):最后一个词的填色最晚在 `finishByMs` 走完。只按比例压这个词的音节段
    /// (起点不动、别的词不动、换行时刻不动);压完不足 `minFillMs` 时按下限留够一段看得见的扫动,宁可不填满也不跳。
    static func clampLineTail(_ pieces: inout [StageWordPiece], finishByMs: Double, minFillMs: Double) {
        guard let lastWord = pieces.last?.word else { return }
        let members = pieces.indices.filter { pieces[$0].word == lastWord }
        guard let start = members.map({ pieces[$0].startMs }).min(), let end = members.map({ pieces[$0].endMs }).max() else { return }
        let raw = end - start
        let clamped = max(min(raw, finishByMs - start), max(1, minFillMs))
        guard raw > 0, clamped < raw else { return }
        let k = clamped / raw
        func squeeze(_ t: Double) -> Double { t <= start ? t : start + (t - start) * k }
        for i in members {
            pieces[i].segments = pieces[i].segments.map {
                StageSweepSegment(x0: $0.x0, x1: $0.x1, beginMs: squeeze($0.beginMs), endMs: squeeze($0.endMs))
            }
            pieces[i].startMs = squeeze(pieces[i].startMs)
            pieces[i].epochMs = squeeze(pieces[i].epochMs)
            pieces[i].endMs = squeeze(pieces[i].endMs)
        }
    }

    /// 字母数(`CharacterSet.letters`):长音强调的门槛按它数,标点、数字、符号不算(原版 `LyricsWordEmphasis.isEligible`)。
    static func letterCount(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { CharacterSet.letters.contains($1) ? $0 + 1 : $0 }
    }

    // MARK: - 运动

    private static func motionPlans(_ rows: [StageRow], options: StageLayoutOptions) -> [StageWordMotion] {
        var byWord: [Int: [(row: Int, index: Int)]] = [:]
        var order: [Int] = []
        for (r, row) in rows.enumerated() {
            for (g, glyph) in row.graphemes.enumerated() where !glyph.isSpace && glyph.word >= 0 {
                if byWord[glyph.word] == nil { order.append(glyph.word) }
                byWord[glyph.word, default: []].append((r, g))
            }
        }
        var plans: [StageWordMotion] = []
        for word in order {
            guard let members = byWord[word], !members.isEmpty else { continue }
            let glyphs = members.map { rows[$0.row].graphemes[$0.index] }
            let text = glyphs.map(\.text).joined()
            let start = glyphs.map(\.beginMs).min() ?? 0
            let end = glyphs.map(\.endMs).max() ?? start
            let duration = max(0.001, (end - start) / 1000)
            let n = glyphs.count
            let letters = letterCount(text)
            var mode: StageMotionMode = .lift
            if options.lineSynced || options.noMotion {
                mode = .none
            } else if StageScript.containsRightToLeft(text) {
                mode = .lift
            } else if StageScript.containsHanOrKana(text) {
                mode = n > 1 ? .rise : .lift
            } else if !options.isBackground, end - start >= options.emphasisMinDurationMs,
                      letters >= options.emphasisMinLetters, letters <= options.emphasisMaxLetters {
                mode = .emphasis
            }
            var motionGlyphs: [StageWordMotion.Glyph] = []
            switch mode {
            case .rise:
                for (k, m) in members.enumerated() {
                    let glyph = rows[m.row].graphemes[m.index]
                    let delay = min((glyph.endMs - glyph.beginMs) * options.riseDelayFraction, options.riseMaxDelayMs)
                    motionGlyphs.append(.init(row: m.row, index: m.index, startMs: glyph.beginMs + max(0, delay), ordinal: k))
                }
            case .emphasis:
                for (k, m) in members.enumerated() {
                    let window = StageMotion.emphasisGlyphWindow(index: k, count: n, durationMs: end - start,
                                                                 staggerMax: options.emphasisGlyphStaggerMax,
                                                                 staggerSpan: options.emphasisGlyphStaggerSpan)
                    motionGlyphs.append(.init(row: m.row, index: m.index, startMs: start + window.offsetMs, ordinal: k,
                                              lengthMs: window.lengthMs))
                }
            case .lift, .none:
                break
            }
            plans.append(StageWordMotion(word: word, mode: mode, startMs: start, endMs: end, glyphs: motionGlyphs,
                                         durationSeconds: duration, glyphCount: n))
        }
        return plans
    }

    // MARK: - 断行

    /// 第 i 个字素之后能不能断、断的代价。nil = 不能断。空白后面断有奖励,标点后面更多,CJK 字之间小惩罚,避头尾不能断。
    static func breakOpportunities(_ units: [(text: String, isSpace: Bool)]) -> [Double?] {
        var out: [Double?] = Array(repeating: nil, count: units.count)
        for i in 0..<max(0, units.count - 1) {
            let a = units[i], b = units[i + 1]
            if b.isSpace {
                out[i] = nil  // 在空白之后断(空白归上一行、被修剪)
                continue
            }
            if a.isSpace {
                out[i] = -0.16
                continue
            }
            guard let ca = a.text.first, let cb = b.text.first else { continue }
            if StageScript.noLineStart.contains(cb) || StageScript.noLineEnd.contains(ca) { continue }
            if StageScript.isCJKGrapheme(ca) || StageScript.isCJKGrapheme(cb) {
                out[i] = StageScript.isPunctuation(ca) ? -0.36 : 0.0225
            }
        }
        return out
    }

    /// 均衡折行:先按贪心算出要几行,再在这么多行里用动态规划最小化 Σ(可用宽 − 行宽)²(末行也算,效果同 CSS
    /// `text-wrap: balance`)。代价单位是可用宽的平方。一个放不下的整词单独成行,超出部分重罚。返回每行的字素范围。
    static func balancedRows(widths: [CGFloat], isSpace: [Bool], breaks: [Double?], maxWidth: CGFloat) -> [Range<Int>] {
        let n = widths.count
        guard n > 0 else { return [] }
        let total = widths.reduce(0, +)
        guard maxWidth > 0, total > maxWidth else { return [0..<n] }
        // 候选断点:在第 i 个字素之后断(i 之后为空白时把空白算在下一行开头,排版时修剪)。
        var candidates: [Int] = []
        var bonus: [Int: Double] = [:]
        for i in 0..<n - 1 {
            if let b = breaks[i] {
                candidates.append(i + 1)
                bonus[i + 1] = b
            }
        }
        var prefix = [CGFloat](repeating: 0, count: n + 1)
        for i in 0..<n { prefix[i + 1] = prefix[i] + widths[i] }
        func rowWidth(_ a: Int, _ b: Int) -> CGFloat {
            var lo = a, hi = b
            while lo < hi, isSpace[lo] { lo += 1 }
            while hi > lo, isSpace[hi - 1] { hi -= 1 }
            return prefix[hi] - prefix[lo]
        }
        let points = [0] + candidates + [n]
        // 贪心:要几行。`points` 的下标:rowStart 是本行起点,lastGood 是本行里最后一个放得下的断点。
        var rows = 1
        var rowStart = 0
        var lastGood = 0
        var k = 1
        while k < points.count {
            if rowWidth(points[rowStart], points[k]) <= maxWidth {
                lastGood = k
                k += 1
            } else if lastGood > rowStart {
                rows += 1
                rowStart = lastGood
            } else {
                // 一个片段自己就放不下:它单独一行(超出)。
                if k == points.count - 1 { break }
                rows += 1
                rowStart = k
                lastGood = k
                k += 1
            }
        }
        rows = max(1, min(rows, points.count - 1))
        guard rows > 1 else { return [0..<n] }
        // 动态规划:dp[r][j] = 前 points[j] 个字素排成 r 行的最小代价。
        let m = points.count
        let w2 = Double(maxWidth * maxWidth)
        var dp = Array(repeating: Array(repeating: Double.infinity, count: m), count: rows + 1)
        var back = Array(repeating: Array(repeating: -1, count: m), count: rows + 1)
        dp[0][0] = 0
        for r in 1...rows {
            for j in 1..<m {
                for i in 0..<j where dp[r - 1][i] < .infinity {
                    let w = rowWidth(points[i], points[j])
                    var cost: Double
                    if w <= maxWidth {
                        cost = Double((maxWidth - w) * (maxWidth - w)) / w2
                    } else {
                        let over = Double(w - maxWidth) / Double(maxWidth)
                        cost = 1 + over * over * 1000
                    }
                    if j < m - 1 { cost += bonus[points[j]] ?? 0 }
                    let total = dp[r - 1][i] + cost
                    if total < dp[r][j] {
                        dp[r][j] = total
                        back[r][j] = i
                    }
                }
            }
        }
        guard dp[rows][m - 1] < .infinity else { return [0..<n] }
        var out: [Range<Int>] = []
        var j = m - 1
        var r = rows
        while r > 0 {
            let i = back[r][j]
            guard i >= 0 else { return [0..<n] }
            out.append(points[i]..<points[j])
            j = i
            r -= 1
        }
        return out.reversed()
    }

    // MARK: - 纯文字

    /// 排一段纯文字(译文、整行音译):均衡折行,按对齐摆。
    public static func layoutParagraph(_ text: String, style: StageTypesetStyle, maxWidth: CGFloat,
                                       alignment: StageAlignment) -> StageParagraphLayout? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let syllable = StageSyllable(text: trimmed, beginMs: 0, endMs: 0)
        var options = StageLayoutOptions(alignment: alignment)
        options.lineSynced = true
        let vocal = layoutVocal([syllable], style: style, maxWidth: maxWidth, options: options)
        return StageParagraphLayout(rows: vocal.rows, width: maxWidth, height: vocal.height, fontSize: style.fontSize)
    }

    // MARK: - 逐音节读音

    /// 逐音节、按词对齐、跟唱的读音(16 审计第 29 条)。AM 取证有 `transliterationMinWordSpacing`、
    /// `transliterationLineHeightAdjustment`:读音是按词排在原文下面的。
    ///
    /// 做法:读音按词界(`spaceAfter`)分成词,每个词找它开唱那一刻原文唱到的字(时间上包住读音词起点的那个字;没有就取起点
    /// 最近的),左边对齐到那个字的左边、放在那个字所在折行对应的读音行里;同一行里后一个词至少离前一个词 `minWordSpacingEm`
    /// (读音字号的 em),往右推。每个读音词自成一条折行(`StageRow`),填色、计时照常按音节走,不做逐词运动。
    /// 对不齐的情况退回普通排法(均衡折行,照样逐音节填色):`wordAligned` 关着、原文或读音从右往左、某个词推到栏外放不下。
    public static func layoutTransliteration(_ syllables: [StageSyllable], style: StageTypesetStyle, under main: StageVocalLayout,
                                             maxWidth: CGFloat, alignment: StageAlignment, wordAligned: Bool,
                                             minWordSpacingEm: CGFloat, lineHeightAdjustmentEm: CGFloat) -> StageVocalLayout {
        var options = StageLayoutOptions(alignment: alignment)
        options.noMotion = true
        let plain = layoutVocal(syllables, style: style, maxWidth: maxWidth, options: options)
        guard wordAligned, !main.rightToLeft, !plain.rightToLeft, !main.rows.isEmpty, !plain.rows.isEmpty else { return plain }
        // 原文每个字(不含空白):在哪一折行、在块里的左边、填色时间。
        var anchors: [(row: Int, x: CGFloat, begin: Double, end: Double)] = []
        for (r, row) in main.rows.enumerated() {
            for g in row.graphemes where !g.isSpace { anchors.append((r, row.x + g.x0, g.beginMs, g.endMs)) }
        }
        guard !anchors.isEmpty else { return plain }
        var words: [[StageSyllable]] = []
        var current: [StageSyllable] = []
        for s in syllables where !s.text.isEmpty {
            current.append(s)
            if s.spaceAfter {
                words.append(current)
                current = []
            }
        }
        if !current.isEmpty { words.append(current) }
        var wordOptions = StageLayoutOptions(alignment: .start)
        wordOptions.noMotion = true
        let spacing = max(0, minWordSpacingEm) * style.fontSize
        var placed: [(layout: StageVocalLayout, row: Int, x: CGFloat)] = []
        var lastRow = -1
        var rowRight: CGFloat = 0
        for word in words {
            var single = word
            single[single.count - 1].spaceAfter = false
            let layout = layoutVocal(single, style: style, maxWidth: .greatestFiniteMagnitude, options: wordOptions)
            guard layout.rows.count == 1, let first = layout.rows.first else { return plain }
            let begin = Double(word.map(\.beginMs).min() ?? 0)
            guard let anchor = anchors.first(where: { $0.begin <= begin && begin < $0.end })
                ?? anchors.min(by: { abs($0.begin - begin) < abs($1.begin - begin) }) else { return plain }
            var row = anchor.row
            var x = anchor.x
            if row < lastRow { row = lastRow }
            if row == lastRow { x = max(x, rowRight + spacing) }
            let width = first.width
            if x + width > maxWidth + 0.5 {
                x = maxWidth - width
                if x < -0.5 || (row == lastRow && x < rowRight + spacing - 0.5) { return plain }
                x = max(0, x)
            }
            placed.append((layout, row, x))
            lastRow = row
            rowRight = x + width
        }
        guard !placed.isEmpty else { return plain }
        let usedRows = Array(Set(placed.map(\.row))).sorted()
        let rowHeight = placed.map { $0.layout.rows[0].height }.max() ?? 0
        let gap = max(0, style.rowGapEm + lineHeightAdjustmentEm) * style.fontSize
        var rows: [StageRow] = []
        var pieces: [StageWordPiece] = []
        var motion: [StageWordMotion] = []
        var wordBase = 0
        for item in placed {
            let slot = usedRows.firstIndex(of: item.row) ?? 0
            var row = item.layout.rows[0]
            let localCount = (row.graphemes.map(\.word).max() ?? -1) + 1
            row.x = item.x
            row.y = CGFloat(slot) * (rowHeight + gap)
            for g in row.graphemes.indices where row.graphemes[g].word >= 0 { row.graphemes[g].word += wordBase }
            let rowIndex = rows.count
            rows.append(row)
            for var piece in item.layout.pieces {
                piece.row = rowIndex
                piece.word += wordBase
                pieces.append(piece)
            }
            for var plan in item.layout.words {
                plan.word += wordBase
                plan.glyphs = []
                motion.append(plan)
            }
            wordBase += max(1, localCount)
        }
        let height = CGFloat(usedRows.count - 1) * (rowHeight + gap) + rowHeight
        return StageVocalLayout(rows: rows, pieces: pieces, words: motion, width: maxWidth, height: height, fontSize: style.fontSize)
    }
}
