import Foundation

/// 一个 CTC 声学模型(Core ML 实现见 `CoreMLCTCModel`;selftest 和离线工具可以换成假的)。
public protocol CTCAcousticModel: AnyObject {
    var modelID: String { get }
    var vocabulary: CTCVocabulary { get }
    var frameSeconds: Double { get }
    /// 已知的系统偏差:CTC 起点普遍偏晚(中位有符号误差,毫秒),对齐结果可以减掉它。
    var onsetBiasMs: Double { get }
    /// 16 kHz 单声道音频的对数后验,只留 `tokens`(词表 id,不含 blank)这几列,外加 blank 列,`wildcard` 时再加通配列。
    func emissions(audio: [Float], tokens: [Int], wildcard: Bool) throws -> CTCEmissions
}

/// 一个音节的文字和它后面有没有空格(`StageSyllable` 的子集,Core 的纯逻辑不依赖舞台类型)。
public struct AlignSyllableText: Equatable, Sendable {
    public var text: String
    public var spaceAfter: Bool

    public init(text: String, spaceAfter: Bool = false) {
        self.text = text
        self.spaceAfter = spaceAfter
    }
}

/// 要对齐的一行:TTML 的行 key、主唱音节,以及按当前歌词偏移换算到歌曲时间上的先验起止(毫秒)。
public struct AlignLineInput: Equatable, Sendable {
    public var key: String
    public var syllables: [AlignSyllableText]
    public var priorStartMs: Double
    public var priorEndMs: Double

    public init(key: String, syllables: [AlignSyllableText], priorStartMs: Double, priorEndMs: Double) {
        self.key = key
        self.syllables = syllables
        self.priorStartMs = priorStartMs
        self.priorEndMs = max(priorStartMs, priorEndMs)
    }

    public var atoms: [AlignAtom] {
        AlignTextSplitter.atoms(syllables: syllables.map { ($0.text, $0.spaceAfter) })
    }
}

public struct AlignedAtom: Equatable, Sendable {
    public var text: String
    public var startMs: Double
    public var endMs: Double
    /// 这个单元 token 的平均后验(通配 token 不算;全是通配时 0)。
    public var conf: Double
    /// 没有 token、起点是按邻居插出来的。
    public var interpolated: Bool

    public init(text: String, startMs: Double, endMs: Double, conf: Double, interpolated: Bool) {
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
        self.conf = conf
        self.interpolated = interpolated
    }
}

public struct AlignedLine: Equatable, Sendable {
    public var key: String
    public var atoms: [AlignedAtom]
    public var conf: Double
    public var voiced: Double
    /// 这一行非通配 token 的平均后验(置信度的原料,调试和标定用)。
    public var meanPosterior: Double

    public init(key: String, atoms: [AlignedAtom], conf: Double, voiced: Double, meanPosterior: Double) {
        self.key = key
        self.atoms = atoms
        self.conf = conf
        self.voiced = voiced
        self.meanPosterior = meanPosterior
    }

    public var startMs: Double { atoms.first?.startMs ?? 0 }
    public var endMs: Double { atoms.last?.endMs ?? 0 }

    /// 交给引擎的那一行。
    public func contractLine() -> AudioAlignmentFile.Line {
        AudioAlignmentFile.Line(key: key, start: Int(startMs.rounded()), end: Int(endMs.rounded()),
                                syl: atoms.map { AudioAlignmentFile.Syllable(start: Int($0.startMs.rounded()), end: Int($0.endMs.rounded()),
                                                                             text: $0.text, conf: $0.conf) },
                                conf: conf, voiced: voiced)
    }
}

/// 行置信度:token 平均后验和「后验 ≥ 0.25 的 token 占比」各占一半。CTC 对得上时 token 帧的后验很高(峰值型输出),
/// 对不上(文本和声音不是一回事、窗口里没有这一行)时 Viterbi 只能把 token 硬塞到后验很低的帧上。
/// 系数由离线工具在评测集上标定(10-audio-alignment.md §5)。
public enum AlignConfidence {
    /// 一行的特征:单元平均后验的均值、≥ 0.25 的单元占比、最低的四分之一的均值。
    public static func features(_ unitScores: [Double]) -> (mean: Double, strong: Double, low: Double)? {
        guard !unitScores.isEmpty else { return nil }
        let mean = unitScores.reduce(0, +) / Double(unitScores.count)
        let strong = Double(unitScores.filter { $0 >= 0.25 }.count) / Double(unitScores.count)
        let sorted = unitScores.sorted()
        let q = max(1, sorted.count / 4)
        let low = sorted.prefix(q).reduce(0, +) / Double(q)
        return (mean, strong, low)
    }

    /// 逻辑回归的系数(截距、均值、强单元占比、低四分位均值),按词表类型分开标定,标签是「行首误差 ≤ 0.3 s」,
    /// 数据是评测集上 Swift 管线的分段 + 实时窗口(10-audio-alignment.md §4):
    /// - wav2vec2(逐字母):JamendoLyrics 968 行,用「强单元占比 + 低四分位均值」两项,AUC 0.76;conf ≥ 0.9 时留下 71% 的行、
    ///   其中 95% 落在 0.3 s 内(全体 90%)。
    /// - Dolphin(逐字):MIR-1K 337 行里只有 10 行出错,后验几乎区分不开(AUC 0.58),只用单调的「强单元占比」一项,输出基本就是
    ///   这个集的命中率。MIR-1K 比商业歌容易,这组数偏乐观,要拿 Apple 逐音节 TTML 重新标定。
    public static let coefficients: [CTCVocabulary.Style: [Double]] = [
        .characters: [0.661, 0, 2.090, 1.003],
        .pieces: [3.148, 0, 1.433, 0],
    ]

    /// 0…1:这一行行首落在真实起音 0.3 s 以内的概率估计。
    public static func line(unitScores: [Double], style: CTCVocabulary.Style) -> Double {
        guard let f = features(unitScores), let w = coefficients[style] else { return 0 }
        let z = w[0] + w[1] * f.mean + w[2] * f.strong + w[3] * f.low
        return 1 / (1 + exp(-z))
    }
}

/// 把一个窗口的音频和若干行文本做一次 CTC 强制对齐,得到每行每个单元的起止。
public final class AlignEngine {
    public let model: CTCAcousticModel
    public var tokenizer: AlignTokenizer
    /// 从结果里减掉的系统偏差(毫秒);评测对照时设 0。
    public var biasMs: Double

    public init(model: CTCAcousticModel, spellsDigits: Bool = true, appliesBias: Bool = true) {
        self.model = model
        tokenizer = AlignTokenizer(vocabulary: model.vocabulary, spellsDigits: spellsDigits)
        biasMs = appliesBias ? model.onsetBiasMs : 0
    }

    public struct Timing: Equatable, Sendable {
        public var emissionsSeconds: Double = 0
        public var viterbiSeconds: Double = 0
    }

    public private(set) var lastTiming = Timing()

    /// `audio` 是 16 kHz 单声道人声,起点在歌曲时间 `windowStartMs`;`lines` 按顺序。返回每行的结果(没有可对齐单元的行为 nil)。
    /// `vad` 不给时按 `audio` 现算。
    public func align(audio: [Float], windowStartMs: Double, lines: [AlignLineInput], vad: AAVoiceActivity? = nil) throws -> [AlignedLine?] {
        var flat: [AlignAtom] = []
        var lineOf: [Int] = []
        var wordBase = 0
        for (li, line) in lines.enumerated() {
            let atoms = line.atoms
            for var a in atoms {
                a.word += wordBase
                flat.append(a)
                lineOf.append(li)
            }
            wordBase += (atoms.map(\.word).max() ?? -1) + 1
        }
        guard !flat.isEmpty else { return Array(repeating: nil, count: lines.count) }
        let spans = try run(audio: audio, atoms: flat)
        let activity = vad ?? AAVoiceActivity(samples: audio, sampleRate: Double(AlignVocalStore.sampleRate))
        let frameMs = model.frameSeconds * 1000
        func ms(_ frame: Int) -> Double { windowStartMs + Double(frame) * frameMs - biasMs }

        // 每个 atom 的 token 起止与后验。
        var tokenStart = [Double?](repeating: nil, count: flat.count)
        var tokenEnd = [Double?](repeating: nil, count: flat.count)
        var posterior = [[Double]](repeating: [], count: flat.count)
        for (ai, range) in spans.ranges.enumerated() {
            guard let range else { continue }
            tokenStart[ai] = ms(spans.spans[range.lowerBound].start)
            tokenEnd[ai] = ms(spans.spans[range.upperBound - 1].end)
            for k in range where spans.targetIDs[k] >= 0 { posterior[ai].append(Double(spans.spans[k].score)) }
        }

        var out: [AlignedLine?] = Array(repeating: nil, count: lines.count)
        let lineStarts = lines.indices.map { li in flat.indices.first { lineOf[$0] == li && tokenStart[$0] != nil }.flatMap { tokenStart[$0] } }
        for li in lines.indices {
            let idx = flat.indices.filter { lineOf[$0] == li }
            guard !idx.isEmpty, idx.contains(where: { tokenStart[$0] != nil }) else { continue }
            // 没有 token 的 atom:在前后有时间的邻居之间按序号插值,行首行尾贴邻居。
            var starts = idx.map { tokenStart[$0] }
            var ends = idx.map { tokenEnd[$0] }
            let timed = starts.indices.filter { starts[$0] != nil }
            for k in starts.indices where starts[k] == nil {
                let prev = timed.last { $0 < k }, next = timed.first { $0 > k }
                switch (prev, next) {
                case let (p?, n?):
                    let a = ends[p]!, b = starts[n]!
                    starts[k] = a + (b - a) * Double(k - p) / Double(n - p)
                case let (p?, nil): starts[k] = ends[p]!
                case let (nil, n?): starts[k] = starts[n]!
                default: break
                }
                ends[k] = starts[k]
            }
            // 终点:下一个单元的起点为界;中间有停顿时按人声能量截在这口气结束处。最后一个单元延到这口气结束,
            // 不超过下一行的起点、不超过起点后 3 s。
            let nextLineStart = lineStarts[(li + 1)...].compactMap { $0 }.first
            var atoms: [AlignedAtom] = []
            for (k, ai) in idx.enumerated() {
                let s = starts[k]!
                let tokEnd = max(s, ends[k]!)
                let rel = (s - windowStartMs + biasMs) / 1000
                // 能量轨是物理时间,不减 CTC 的起点偏差。
                let vadEnd = activity.voicedRunEnd(fromSeconds: rel).map { windowStartMs + $0 * 1000 }
                var e = max(tokEnd, vadEnd ?? tokEnd + 200)
                if k + 1 < idx.count {
                    e = min(e, starts[k + 1]!)
                } else {
                    e = min(e, s + 3000)
                    if let n = nextLineStart { e = min(e, n) }
                }
                e = max(e, s)
                let p = posterior[ai]
                atoms.append(AlignedAtom(text: flat[ai].text, startMs: s, endMs: e,
                                         conf: p.isEmpty ? 0 : p.reduce(0, +) / Double(p.count),
                                         interpolated: tokenStart[ai] == nil))
            }
            // 置信度按单元算:每个单元取它非通配 token 的平均后验(长词不会因为字母多而压过短词)。
            let unitScores = idx.compactMap { ai -> Double? in
                posterior[ai].isEmpty ? nil : posterior[ai].reduce(0, +) / Double(posterior[ai].count)
            }
            let scores = idx.flatMap { posterior[$0] }
            let lineStart = atoms.first!.startMs, lineEnd = atoms.last!.endMs
            let voiced = activity.voicedRatio(fromSeconds: (lineStart - windowStartMs + biasMs) / 1000,
                                              toSeconds: (max(lineEnd, lineStart + 1) - windowStartMs + biasMs) / 1000)
            out[li] = AlignedLine(key: lines[li].key, atoms: atoms,
                                  conf: AlignConfidence.line(unitScores: unitScores, style: model.vocabulary.style), voiced: voiced,
                                  meanPosterior: scores.isEmpty ? 0 : scores.reduce(0, +) / Double(scores.count))
        }
        return out
    }

    /// 评测口径:给定单元(英语每个是词,中文每个是字),返回每个单元相对窗口起点的 (起, 止) 秒;对不上的单元为 nil。
    /// 不减系统偏差(由 `biasMs` 决定,评测对照时设 0)。
    public func alignUnits(audio: [Float], units: [String], script: AlignAtom.Script) throws -> [(Double, Double)?] {
        try alignUnitsScored(audio: audio, units: units, script: script).map { $0.map { ($0.start, $0.end) } }
    }

    /// 同 `alignUnits`,外加每个单元的平均后验(通配 token 不算;全是通配时 −1)。标定置信度用。
    public func alignUnitsScored(audio: [Float], units: [String], script: AlignAtom.Script) throws
        -> [(start: Double, end: Double, score: Double)?] {
        let atoms = AlignTextSplitter.atoms(units: units, script: script)
        let spans = try run(audio: audio, atoms: atoms)
        let f = model.frameSeconds
        return spans.ranges.map { range in
            guard let range else { return nil }
            let scores = range.filter { spans.targetIDs[$0] >= 0 }.map { Double(spans.spans[$0].score) }
            return (Double(spans.spans[range.lowerBound].start) * f - biasMs / 1000,
                    Double(spans.spans[range.upperBound - 1].end) * f - biasMs / 1000,
                    scores.isEmpty ? -1 : scores.reduce(0, +) / Double(scores.count))
        }
    }

    struct SpanResult {
        var spans: [CTCTokenSpan]
        var ranges: [Range<Int>?]
        var targetIDs: [Int]
    }

    private func run(audio: [Float], atoms: [AlignAtom]) throws -> SpanResult {
        let targets = AlignTargets.build(atoms, tokenizer: tokenizer)
        guard !targets.ids.isEmpty else { throw CTCForcedAligner.Failure.emptyTargets }
        let t0 = Date()
        let e = try model.emissions(audio: audio, tokens: targets.distinctTokens, wildcard: targets.needsWildcard)
        let t1 = Date()
        let columns = targets.ids.map { id -> Int in e.column(forToken: id) ?? e.wildcardColumn ?? 0 }
        let (labels, scores) = try CTCForcedAligner.align(e, targets: columns, blank: 0)
        let spans = CTCForcedAligner.mergeTokens(labels: labels, scores: scores, blank: 0)
        lastTiming = Timing(emissionsSeconds: t1.timeIntervalSince(t0), viterbiSeconds: Date().timeIntervalSince(t1))
        guard spans.count == targets.ids.count else {
            throw CTCForcedAligner.Failure.tooShort(frames: e.frames, needed: targets.ids.count)
        }
        return SpanResult(spans: spans, ranges: targets.ranges, targetIDs: targets.ids)
    }
}

/// 整首的分段(评测 SEG 协议):相邻行按先验时间分组,每组跨度 ≤ 25 s,遇到 > 3 s 的间隙就断开;
/// 窗口 = [组首先验 − 1 s, 组尾先验 + 1 s],夹在 [0, 曲长] 里。
public enum AlignSegmentPlanner {
    public struct Segment: Equatable, Sendable {
        public var lines: [Int]
        public var startMs: Double
        public var endMs: Double
    }

    public static func plan(priors: [(start: Double, end: Double)], maxSpanMs: Double = 25000, maxGapMs: Double = 3000,
                            padMs: Double = 1000, durationMs: Double? = nil) -> [Segment] {
        var groups: [[Int]] = []
        var cur: [Int] = []
        for i in priors.indices {
            if let first = cur.first, let last = cur.last,
               priors[i].end - priors[first].start > maxSpanMs || priors[i].start - priors[last].end > maxGapMs {
                groups.append(cur)
                cur = []
            }
            cur.append(i)
        }
        if !cur.isEmpty { groups.append(cur) }
        return groups.map { g in
            var lo = max(0, priors[g[0]].start - padMs)
            var hi = priors[g[g.count - 1]].end + padMs
            if let d = durationMs, d > 0 { hi = min(hi, d) }
            if hi < lo { swap(&lo, &hi) }
            return Segment(lines: g, startMs: lo, endMs: hi)
        }
    }

    /// 实时窗口(评测 RT 协议):[行首先验 − 2.5 s, +10 s],文本 = 这一行 + 先验完全落在窗口里的后续行。
    public static func realtimeWindow(line i: Int, priors: [(start: Double, end: Double)], preMs: Double = 2500,
                                      lengthMs: Double = 10000, durationMs: Double? = nil) -> Segment {
        let t0 = max(0, priors[i].start - preMs)
        var t1 = t0 + lengthMs
        if let d = durationMs, d > 0 { t1 = min(t1, d) }
        var lines = [i]
        var j = i + 1
        while j < priors.count, priors[j].end <= t1 {
            lines.append(j)
            j += 1
        }
        return Segment(lines: lines, startMs: t0, endMs: t1)
    }
}

/// 决策 ①:开头几行(或跳转之后的几行)各开一个 10 s 窗,每行得到「先验行首 − 音频行首」,一致时取中位数作为整首的偏移。
///
/// 规则(eval-results.md §6):置信度够的行里,找跨度 < `agreeMs` 的最大一簇;簇里至少 `minLines` 行、且占有效行的多数,
/// 才给结果。看满 `maxLines` 行还没有这样的簇就放弃。超出窗口能测的范围(±2.5 s)的不算。
public struct AlignOffsetEstimator: Equatable, Sendable {
    public struct Sample: Equatable, Sendable {
        public var line: Int
        /// 先验行首 − 音频行首(毫秒):正数 = 文本比声音晚,歌词时钟要往前拨。
        public var offsetMs: Double
        public var conf: Double

        public init(line: Int, offsetMs: Double, conf: Double) {
            self.line = line
            self.offsetMs = offsetMs
            self.conf = conf
        }
    }

    public enum Decision: Equatable, Sendable {
        case wait
        case apply(offsetMs: Double, lines: Int, spreadMs: Double)
        case giveUp(String)
    }

    public var minLines = 3
    public var maxLines = 5
    public var agreeMs = 300.0
    public var minConf = 0.5
    public var limitMs = 2500.0
    public private(set) var samples: [Sample] = []

    public init() {}

    public mutating func add(_ s: Sample) {
        guard !samples.contains(where: { $0.line == s.line }) else { return }
        samples.append(s)
    }

    /// 试过的行数(含被拒的)。
    public var attempted: Int { samples.count }

    public var decision: Decision {
        let good = samples.filter { $0.conf >= minConf && abs($0.offsetMs) <= limitMs && $0.offsetMs.isFinite }
        let offsets = good.map(\.offsetMs).sorted()
        var best: ArraySlice<Double> = []
        var lo = 0
        for hi in offsets.indices {
            while offsets[hi] - offsets[lo] >= agreeMs { lo += 1 }
            if hi - lo + 1 > best.count { best = offsets[lo...hi] }
        }
        if best.count >= minLines, Double(best.count) > Double(good.count) / 2 {
            let cluster = Array(best)
            return .apply(offsetMs: AlignCaptureTimeline.median(cluster), lines: cluster.count,
                          spreadMs: (cluster.last ?? 0) - (cluster.first ?? 0))
        }
        if attempted >= maxLines {
            return .giveUp(good.count < minLines ? "low-confidence" : "disagree")
        }
        return .wait
    }
}
