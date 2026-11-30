import Accelerate
import Foundation

/// 一次强制对齐用到的对数后验,只留目标序列用得到的列:第 0 列 blank,之后是目标里出现的各个 token(`columnTokens` 给出
/// 每列对应的词表 id),最后可能还有一列通配(每帧非 blank 列的最大值,WhisperX 做法)。Dolphin 的词表有 4 万列,
/// 整张矩阵留在内存里一个 10 s 窗口就是 40 MB;按列收集之后只有几百 KB。
public struct CTCEmissions: Equatable, Sendable {
    public var frames: Int
    public var columns: Int
    /// [frames, columns] 行优先,自然对数。
    public var logProbs: [Float]
    /// 每一帧的时长(秒):wav2vec2 0.02,Dolphin 0.04。
    public var frameSeconds: Double
    /// 每一列对应的词表 id;blank 列是 blank id,通配列是 −1。
    public var columnTokens: [Int]

    public init(frames: Int, columns: Int, logProbs: [Float], frameSeconds: Double, columnTokens: [Int]) {
        self.frames = frames
        self.columns = columns
        self.logProbs = logProbs
        self.frameSeconds = frameSeconds
        self.columnTokens = columnTokens
    }

    public var wildcardColumn: Int? { columnTokens.lastIndex(of: -1) }

    /// 词表 id → 列号。通配(−1)对应通配列。
    public func column(forToken id: Int) -> Int? {
        columnTokens.firstIndex(of: id)
    }

    /// 从完整的 [frames, vocab] 对数后验里按列收集(测试和不分块的路径用)。`tokens` 是要的词表 id(不含 blank),
    /// `wildcard` 为真时追加通配列。
    public static func gather(full: UnsafePointer<Float>, frames: Int, vocabSize: Int, blank: Int, tokens: [Int],
                              wildcard: Bool, frameSeconds: Double) -> CTCEmissions {
        let keep = [blank] + tokens
        let columns = keep.count + (wildcard ? 1 : 0)
        var out = [Float](repeating: 0, count: frames * columns)
        for t in 0..<frames {
            let row = full + t * vocabSize
            for (c, id) in keep.enumerated() { out[t * columns + c] = row[id] }
            if wildcard { out[t * columns + keep.count] = nonBlankMax(row, count: vocabSize, blank: blank) }
        }
        return CTCEmissions(frames: frames, columns: columns, logProbs: out, frameSeconds: frameSeconds,
                            columnTokens: keep + (wildcard ? [-1] : []))
    }

    /// 一帧里除 blank 以外的最大值。
    public static func nonBlankMax(_ row: UnsafePointer<Float>, count: Int, blank: Int) -> Float {
        var best = -Float.infinity
        if blank > 0 {
            var m: Float = 0
            vDSP_maxv(row, 1, &m, vDSP_Length(blank))
            best = max(best, m)
        }
        if blank + 1 < count {
            var m: Float = 0
            vDSP_maxv(row + blank + 1, 1, &m, vDSP_Length(count - blank - 1))
            best = max(best, m)
        }
        return best
    }
}

/// 一个 token 占的帧:`[start, end)`,`score` 是这些帧上它的平均概率(`torchaudio.functional.merge_tokens` 口径)。
public struct CTCTokenSpan: Equatable, Sendable {
    /// 列号(`CTCEmissions` 的列)。
    public var column: Int
    public var start: Int
    public var end: Int
    public var score: Float

    public init(column: Int, start: Int, end: Int, score: Float) {
        self.column = column
        self.start = start
        self.end = end
        self.score = score
    }
}

/// CTC Viterbi 强制对齐,语义逐行照 `torchaudio.functional.forced_align`(CPU 实现,含它的平局规则):
/// 状态是 blank 交错的 2L+1 个;转移只能留在原地、前进 1,或者在「当前不是 blank 且跟前两个状态的 token 不同」时前进 2;
/// 起点是第一个 blank 或第一个 token,终点是最后一个 token 或最后的 blank。平局时依次偏好:留在原地 > 前进 1 > 前进 2
/// (只有严格更大才换);终点只有最后的 blank 严格更大时才选它。
public enum CTCForcedAligner {
    public enum Failure: Error, Equatable {
        case emptyTargets
        /// 帧数不够放下目标序列(T < L + 相邻重复数),评测里算这一窗失败。
        case tooShort(frames: Int, needed: Int)
        /// 回溯表会超过内存上限。
        case tooLarge(cells: Int)
    }

    /// 回溯表(T × (2L+1) 个 Int8)的上限,约 48 MB。
    public static let maxCells = 48 << 20

    /// `targets` 是列号(blank 列不能出现在里面)。返回每帧选中的列号和那一帧那一列的对数后验。
    public static func align(_ e: CTCEmissions, targets: [Int], blank: Int = 0) throws -> (labels: [Int32], scores: [Float]) {
        let T = e.frames
        let L = targets.count
        guard L > 0 else { throw Failure.emptyTargets }
        let S = 2 * L + 1
        var R = 0
        for i in 1..<L where targets[i] == targets[i - 1] { R += 1 }
        guard T >= L + R else { throw Failure.tooShort(frames: T, needed: L + R) }
        guard T * S <= maxCells else { throw Failure.tooLarge(cells: T * S) }
        let C = e.columns
        let negInf = -Float.infinity
        var alphas = [Float](repeating: negInf, count: 2 * S)
        var back = [Int8](repeating: -1, count: T * S)
        var labels = [Int32](repeating: Int32(blank), count: T)
        var scores = [Float](repeating: 0, count: T)
        e.logProbs.withUnsafeBufferPointer { lpb in
            let lp = lpb.baseAddress!
            alphas.withUnsafeMutableBufferPointer { a in
                back.withUnsafeMutableBufferPointer { bp in
                    var start = T - (L + R) > 0 ? 0 : 1
                    var end = S == 1 ? 1 : 2
                    for i in start..<end {
                        let label = i % 2 == 0 ? blank : targets[i / 2]
                        a[i] = lp[label]
                    }
                    for t in 1..<max(1, T) {
                        if T - t <= L + R {
                            if start % 2 == 1, start / 2 + 1 < L, targets[start / 2] != targets[start / 2 + 1] {
                                start += 1
                            }
                            start += 1
                        }
                        if t <= L + R {
                            if end % 2 == 0, end < 2 * L, targets[end / 2 - 1] != targets[end / 2] {
                                end += 1
                            }
                            end += 1
                        }
                        let cur = (t % 2) * S
                        let prev = ((t - 1) % 2) * S
                        let row = lp + t * C
                        for j in 0..<S { a[cur + j] = negInf }
                        var startLoop = start
                        if start == 0 {
                            a[cur] = a[prev] + row[blank]
                            bp[t * S] = 0
                            startLoop += 1
                        }
                        if startLoop < end {
                            for i in startLoop..<end {
                                let x0 = a[prev + i]
                                let x1 = a[prev + i - 1]
                                var x2 = negInf
                                let label: Int
                                if i % 2 == 0 {
                                    label = blank
                                } else {
                                    label = targets[i / 2]
                                    if i != 1, targets[i / 2] != targets[i / 2 - 1] { x2 = a[prev + i - 2] }
                                }
                                let result: Float
                                if x2 > x1 && x2 > x0 {
                                    result = x2
                                    bp[t * S + i] = 2
                                } else if x1 > x0 && x1 > x2 {
                                    result = x1
                                    bp[t * S + i] = 1
                                } else {
                                    result = x0
                                    bp[t * S + i] = 0
                                }
                                a[cur + i] = result + row[label]
                            }
                        }
                    }
                    let last = ((T - 1) % 2) * S
                    var state = S >= 2 && a[last + S - 1] > a[last + S - 2] ? S - 1 : S - 2
                    for t in stride(from: T - 1, through: 0, by: -1) {
                        let label = state % 2 == 0 ? blank : targets[state / 2]
                        labels[t] = Int32(label)
                        scores[t] = lp[t * C + label]
                        let step = Int(bp[t * S + state])
                        state -= max(0, step)
                    }
                }
            }
        }
        return (labels, scores)
    }

    /// `torchaudio.functional.merge_tokens(labels, exp(scores))`:连续相同、不是 blank 的帧合成一个 token 区间,
    /// 分数是区间内概率的平均值。
    public static func mergeTokens(labels: [Int32], scores: [Float], blank: Int = 0) -> [CTCTokenSpan] {
        var spans: [CTCTokenSpan] = []
        var i = 0
        let n = labels.count
        while i < n {
            var j = i + 1
            while j < n && labels[j] == labels[i] { j += 1 }
            let token = Int(labels[i])
            if token != blank {
                var sum: Float = 0
                for k in i..<j { sum += exp(scores[k]) }
                spans.append(CTCTokenSpan(column: token, start: i, end: j, score: sum / Float(j - i)))
            }
            i = j
        }
        return spans
    }
}
