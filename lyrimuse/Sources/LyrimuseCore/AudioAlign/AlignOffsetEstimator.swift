import Foundation

/// 决策 ①:开播(或跳转)后逐行开实时窗口,每行得到一个样本「先验行首 − 音频行首」。
///
/// App 的会话现在按 `AlignOffsetPosterior` 渐进校正(27-realtime-offset-consensus.md §12),这里的「一簇」只给日志和记录提供
/// 行数、跨度、竞争簇;`decision` 留给离线工具(`--audio-align run`)和下面这套规则的 selftest。一首歌的整体偏移应当处处一致,
/// 所以把各行的样本放在一起找最一致的那一簇,带置信区间给结论;把握不够就接着等后面更清楚的行,不再看满 5 行就放弃。
///
/// - **有效样本**:置信度 ≥ `minConf`、|偏移| ≤ `limitMs`(窗口能测的范围)。权重 = 置信度。
/// - **一簇**:跨度 < `agreeMs` 的样本里权重和最大的那一组;中心取加权中位数,95% 置信区间半宽 = t(n−1) · σ / √n,
///   σ = max(1.4826 · MAD, `sigmaFloorMs`)(MAD 是簇内样本离中心的中位绝对偏差;σ 有下限:行首本身就有几十毫秒的误差)。
/// - **竞争的簇**:离中心 ≥ `agreeMs` 的样本里再找一簇。实时窗口的错几乎都是同一个方向(对早了,对到上一行的尾音上),
///   几行错得一样时会自成一簇 —— 只看「≥ 3 行一致」挡不住(真机上出过 +1.6–2.3 s 的错修正)。
/// - **施加**:簇 ≥ `minLines` 行、占有效权重 ≥ `minShare`、权重 ≥ 竞争簇的 `rivalRatio` 倍、置信区间半宽 ≤ `maxCIMs`。
/// - **人声包络印证**(`envelope`,见 `AlignEnvelopeFit`):包络拟合够尖锐时,跟这一簇一致就少要一行、置信区间按多一个
///   独立测量算,不一致就多要两行(两种完全不同的证据互相核对)。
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

    public struct Estimate: Equatable, Sendable {
        public var offsetMs: Double
        /// 这一簇的行数。
        public var lines: Int
        public var spreadMs: Double
        /// 95% 置信区间半宽(毫秒)。
        public var ciMs: Double
        /// 这一簇在有效样本里的权重占比。
        public var share: Double
        /// 竞争簇的行数(0 = 没有)。
        public var rivalLines: Int
        /// 人声包络拟合的结论:nil = 没有够尖锐的拟合,true / false = 跟这一簇一致 / 不一致。
        public var envelopeAgrees: Bool?
        /// 渐进校正:后验落在这个值 ±300 ms 里的概率。
        public var confidence: Double = 0
        /// 只凭第一行先出的结果(后面的行会接着改)。
        public var provisional = false
    }

    public enum Decision: Equatable, Sendable {
        /// 还不够把握(可能已经有一簇,只是不够格)。
        case wait(Estimate?)
        case apply(Estimate)
        case giveUp(String)
    }

    // 数值在 JamendoLyrics 20 首 × 3 种整体偏移 × (准 / 逐行 ±200 ms 噪声) × (从头 / 30 s / 60 s 起)上选的
    // (27-realtime-offset-consensus.md §3):各组里取最严、仍然全部给出结论的那一组。
    public var minLines = 3
    public var agreeMs = 400.0
    public var minConf = 0.5
    public var limitMs = 2500.0
    public var minShare = 0.6
    public var rivalRatio = 2.0
    public var maxCIMs = 250.0
    public var sigmaFloorMs = 60.0
    /// 看了这么多行还没有够格的一簇就放弃;nil = 不限(按行一直看到歌词用完)。
    public var maxLines: Int?
    /// 人声包络拟合:(偏移, 尖锐度)。尖锐度 ≥ `envelopeSharpness` 才算数,跟簇中心相差 ≤ `envelopeAgreeMs` 算一致。
    public var envelope: (offsetMs: Double, sharpness: Double)?
    public var envelopeSharpness = 0.1
    public var envelopeAgreeMs = 200.0
    public private(set) var samples: [Sample] = []

    public init() {}

    public static func == (a: Self, b: Self) -> Bool {
        a.samples == b.samples && a.envelope?.offsetMs == b.envelope?.offsetMs && a.envelope?.sharpness == b.envelope?.sharpness
    }

    public mutating func add(_ s: Sample) {
        guard !samples.contains(where: { $0.line == s.line }) else { return }
        samples.append(s)
    }

    /// 试过的行数(含被拒的)。
    public var attempted: Int { samples.count }

    /// 有效样本(偏移, 权重)。
    var valid: [(offset: Double, weight: Double)] {
        samples.filter { $0.offsetMs.isFinite && $0.conf >= minConf && abs($0.offsetMs) <= limitMs }
            .map { ($0.offsetMs, max(0.05, $0.conf)) }
    }

    /// 目前最一致的一簇(够不够格不管)。
    public var estimate: Estimate? {
        let v = valid.sorted { $0.offset < $1.offset }
        guard let best = Self.bestCluster(v, agreeMs: agreeMs) else { return nil }
        let cluster = Array(v[best])
        let center = Self.weightedMedian(cluster)
        let n = cluster.count
        let mad = AlignCaptureTimeline.median(cluster.map { abs($0.offset - center) })
        let sigma = max(1.4826 * mad, sigmaFloorMs)
        // 包络拟合印证时它就是又一个独立的测量:置信区间按 n + 1 算。
        var envelopeAgrees: Bool?
        if let env = envelope, env.sharpness >= envelopeSharpness {
            envelopeAgrees = abs(env.offsetMs - center) <= envelopeAgreeMs
        }
        let m = n + (envelopeAgrees == true ? 1 : 0)
        let ci = Self.t95(m) * sigma / Double(m).squareRoot()
        let total = v.reduce(0) { $0 + $1.weight }
        let w = cluster.reduce(0) { $0 + $1.weight }
        let rest = v.filter { abs($0.offset - center) >= agreeMs }
        let rival = Self.bestCluster(rest, agreeMs: agreeMs).map { Array(rest[$0]) } ?? []
        return Estimate(offsetMs: center, lines: n, spreadMs: (cluster.last?.offset ?? 0) - (cluster.first?.offset ?? 0), ciMs: ci,
                        share: total > 0 ? w / total : 0, rivalLines: rival.count, envelopeAgrees: envelopeAgrees)
    }

    /// 这一簇够不够格施加。
    public func qualifies(_ e: Estimate) -> Bool {
        var need = minLines
        switch e.envelopeAgrees {
        case true?: need = max(2, need - 1)
        case false?: need += 2
        case nil: break
        }
        let v = valid
        let center = e.offsetMs
        let rivalWeight: Double = {
            let rest = v.filter { abs($0.offset - center) >= agreeMs }.sorted { $0.offset < $1.offset }
            return Self.bestCluster(rest, agreeMs: agreeMs).map { rest[$0].reduce(0) { $0 + $1.weight } } ?? 0
        }()
        let total = v.reduce(0) { $0 + $1.weight }
        let w = e.share * total
        return e.lines >= need && e.share >= minShare && w >= rivalRatio * rivalWeight && e.ciMs <= maxCIMs
    }

    public var decision: Decision {
        let e = estimate
        if let e, qualifies(e) { return .apply(e) }
        if let maxLines, attempted >= maxLines {
            return .giveUp(valid.count < minLines ? "low-confidence" : "disagree")
        }
        return .wait(e)
    }

    // MARK: - 工具

    /// 已排好序的样本里,跨度 < `agreeMs` 的连续一段中权重和最大的那段(同权重时行多的、再同时跨度小的)。
    static func bestCluster(_ v: [(offset: Double, weight: Double)], agreeMs: Double) -> Range<Int>? {
        guard !v.isEmpty else { return nil }
        var best: (w: Double, n: Int, span: Double, r: Range<Int>)?
        var lo = 0
        var w = 0.0
        for hi in v.indices {
            w += v[hi].weight
            while v[hi].offset - v[lo].offset >= agreeMs {
                w -= v[lo].weight
                lo += 1
            }
            let n = hi - lo + 1, span = v[hi].offset - v[lo].offset
            if let b = best {
                if w > b.w + 1e-9 || (abs(w - b.w) <= 1e-9 && (n > b.n || (n == b.n && span < b.span))) { best = (w, n, span, lo..<(hi + 1)) }
            } else {
                best = (w, n, span, lo..<(hi + 1))
            }
        }
        return best?.r
    }

    static func weightedMedian(_ v: [(offset: Double, weight: Double)]) -> Double {
        let s = v.sorted { $0.offset < $1.offset }
        let total = s.reduce(0) { $0 + $1.weight }
        var acc = 0.0
        for x in s {
            acc += x.weight
            if acc >= total / 2 - 1e-9 { return x.offset }
        }
        return s.last?.offset ?? 0
    }

    /// 双侧 95% 的 t 分位(自由度 n − 1)。
    static func t95(_ n: Int) -> Double {
        let table: [Double] = [12.71, 4.30, 3.18, 2.78, 2.57, 2.45, 2.36, 2.31, 2.26, 2.23]
        guard n >= 2 else { return 12.71 }
        return n - 1 <= table.count ? table[n - 2] : 1.96 + 2.4 / Double(n)
    }
}

/// 人声包络 × 歌词行的拟合:分离后的人声 20 ms 一帧的电平(哪里在唱、哪里是句间的空隙),跟歌词各行的先验时间
/// (行首该起音、行与行之间的空隙该没声)比,在 ±`lagMaxMs` 里找最吻合的整体平移。跟 CTC 是完全不同的证据
/// (不看字,只看「什么时候在唱」),一次看很多行,不会被某一行对到上一行尾音上带偏;用来跟逐行的结论互相印证。
///
/// 得分是两项之和:
/// - 起音:每行先验行首(平移后)之后 `edgeMs` 的平均电平减之前 `edgeMs` 的,截在 ±15 dB,按行平均(除以 15);
/// - 空隙:行与行之间 ≥ `gapMinMs` 的空隙里应当没声、行里应当有声(电平相对门限 ±8 dB 映射到 ±1,按帧平均)。
///   只有 LRC 行(行尾 = 下一行起点)时没有空隙信息,只剩起音那一项。
/// 尖锐度 = 最高分 − 离最高分 > `exclusionMs` 的那些平移里的最高分。
public enum AlignEnvelopeFit {
    public static let frameMs = AAVoiceActivity.frameSeconds * 1000

    public struct Result: Equatable, Sendable {
        /// 先验 − 音频(毫秒)。
        public var offsetMs: Double
        public var score: Double
        public var sharpness: Double
        public var lines: Int
    }

    /// `levels`:从 `originMs` 起每 20 ms 一帧的电平(dB,没采到的帧是 NaN);`threshold`:有声门限(dB)。
    /// `priors`:各行先验(歌曲时间)。只用起止都落在 [`fromMs`, `toMs`) 里的行。
    public static func fit(levels: [Float], originMs: Double, threshold: Float, priors: [(start: Double, end: Double)],
                           fromMs: Double, toMs: Double, lagMaxMs: Double = 2500, stepMs: Double = 20, edgeMs: Double = 300,
                           gapMinMs: Double = 250, exclusionMs: Double = 300) -> Result? {
        let n = levels.count
        guard n > 0 else { return nil }
        // 前缀和:电平(dB,NaN 当 0)、有声度(±1)、有效帧数。
        var sumL = [Double](repeating: 0, count: n + 1)
        var sumV = [Double](repeating: 0, count: n + 1)
        var cnt = [Double](repeating: 0, count: n + 1)
        for i in 0..<n {
            let x = levels[i]
            let ok = x.isFinite
            sumL[i + 1] = sumL[i] + (ok ? Double(x) : 0)
            sumV[i + 1] = sumV[i] + (ok ? Double(max(-1, min(1, (x - threshold) / 8))) : 0)
            cnt[i + 1] = cnt[i] + (ok ? 1 : 0)
        }
        func frame(_ ms: Double) -> Int { Int(((ms - originMs) / frameMs).rounded()) }
        func range(_ a: Int, _ b: Int) -> (l: Double, v: Double, c: Double)? {
            let a = max(0, a), b = min(n, b)
            guard b > a else { return nil }
            return (sumL[b] - sumL[a], sumV[b] - sumV[a], cnt[b] - cnt[a])
        }
        let lines = priors.indices.filter { priors[$0].start - lagMaxMs - edgeMs >= fromMs && priors[$0].end + lagMaxMs <= toMs }
        guard lines.count >= 2 else { return nil }
        let lineSet = Set(lines)
        let edge = max(1, Int((edgeMs / frameMs).rounded()))
        var lags: [Double] = []
        var scores: [Double] = []
        var lag = -lagMaxMs
        while lag <= lagMaxMs + 1e-6 {
            var rise = 0.0, rises = 0
            var act = 0.0, actFrames = 0.0
            for i in lines {
                let s = frame(priors[i].start - lag), e = frame(priors[i].end - lag)
                if let before = range(s - edge, s), let after = range(s, s + edge), before.c >= Double(edge) * 0.8, after.c >= Double(edge) * 0.8 {
                    let d = after.l / after.c - before.l / before.c
                    rise += max(-15, min(15, d)) / 15
                    rises += 1
                }
                if let inside = range(s, e) {
                    act += inside.v
                    actFrames += inside.c
                }
                if i + 1 < priors.count, priors[i + 1].start - priors[i].end >= gapMinMs, lineSet.contains(i + 1) {
                    if let gap = range(e, frame(priors[i + 1].start - lag)) {
                        act -= gap.v
                        actFrames += gap.c
                    }
                }
            }
            var score = rises > 0 ? rise / Double(rises) : 0
            if actFrames > 0 { score += act / actFrames }
            lags.append(lag)
            scores.append(score)
            lag += stepMs
        }
        guard let bi = scores.indices.max(by: { scores[$0] < scores[$1] }) else { return nil }
        let far = scores.indices.filter { abs(lags[$0] - lags[bi]) > exclusionMs }.map { scores[$0] }.max() ?? 0
        return Result(offsetMs: lags[bi], score: scores[bi], sharpness: scores[bi] - far, lines: lines.count)
    }

    /// 门限:有效帧电平的第 99 百分位 − 35 dB,不低于 −50 dB(跟 `AAVoiceActivity` 同一口径)。
    public static func threshold(_ levels: [Float]) -> Float {
        let v = levels.filter(\.isFinite).sorted()
        guard !v.isEmpty else { return -50 }
        return max(-50, v[min(v.count - 1, Int(Double(v.count - 1) * 0.99))] - 35)
    }
}

/// 逐行更新的整体偏移后验(渐进校正用):在 ±`rangeMs` 里每 `stepMs` 一格算「整体偏移落在这一格」的概率。
///
/// 每行一个样本「先验行首 − 音频行首」,当成「多半准、少数离群」的证据:
/// 似然 = r · N(样本 − θ; 0, σ) + (1 − r) · 均匀,r 是这一类行实测的可信度(`reliability`),σ 包括对齐本身的误差(约 65 ms)
/// 和歌词逐行时间的误差。人声包络拟合够尖锐时也乘进来(只用最新的一次拟合,它本身就是累计的);记下来的偏移当先验。
/// 两个样本一致时后验很集中,互相矛盾时是双峰、哪个峰的概率都不高 —— 这就是「置信度」:
/// `p300` = 后验落在峰值 ±300 ms 里的概率(体感上 300 ms 以内算准),`p100` 同理。
public struct AlignOffsetPosterior: Sendable {
    public struct Sample: Equatable, Sendable {
        public var line: Int
        public var offsetMs: Double
        public var reliability: Double

        public init(line: Int, offsetMs: Double, reliability: Double) {
            self.line = line
            self.offsetMs = offsetMs
            self.reliability = reliability
        }
    }

    public struct Summary: Equatable, Sendable {
        /// 峰值 ±300 ms 里的后验均值(先验 − 音频,毫秒)。
        public var offsetMs: Double
        public var p300: Double
        public var p100: Double
        /// 有效样本数。
        public var lines: Int
        /// 以 `offsetMs` 为中心、装下 95% 后验的最小半宽(毫秒)。
        public var ci95Ms: Double
    }

    public var sigmaMs = 150.0
    public var rangeMs = 2500.0
    public var stepMs = 10.0
    /// 人声包络拟合:(偏移, 尖锐度)。尖锐度 ≥ `envelopeSharpness` 才算证据。
    public var envelope: (offsetMs: Double, sharpness: Double)?
    public var envelopeSharpness = 0.1
    public var envelopeReliability = 0.85
    public var envelopeSigmaMs = 100.0
    /// 记下来的偏移(换算成这一次的修正)当先验:`weight` 的概率在它 ±100 ms(σ)附近,其余均匀。
    public var prior: (offsetMs: Double, weight: Double)?
    public private(set) var samples: [Sample] = []

    public init() {}

    public mutating func add(_ s: Sample) {
        guard !samples.contains(where: { $0.line == s.line }), s.offsetMs.isFinite, abs(s.offsetMs) <= rangeMs else { return }
        samples.append(s)
    }

    /// 这一类行的样本有多可信(JamendoLyrics 20 首实测,行首误差 ≤ 0.3 s 的比例):
    /// - 窗口里没有别的歌声(第一行、或者上一行隔了 ≥ 5 s,`clean`):98.6%;
    /// - 带上一行做上下文:模型置信度 ≥ 0.9 时 94.9%,否则 71.9%;
    /// - 没法带上下文、上一行的声音落在窗口里:间隔 2–5 s 时 87%,< 2 s 时 49%。
    /// 平均后验很低(< 0.3)或者行首贴在窗口起点上(< 300 ms,多半是被窗口截了)时最多算 0.5。
    public static func reliability(clean: Bool, context: Bool, gapMs: Double, conf: Double, meanPosterior: Double,
                                   startInWindowMs: Double) -> Double {
        var r: Double
        if clean { r = 0.985 } else if context { r = conf >= 0.9 ? 0.95 : 0.72 } else { r = gapMs >= 2000 ? 0.87 : 0.49 }
        if meanPosterior < 0.3 || startInWindowMs < 300 { r = min(r, 0.5) }
        return r
    }

    public var summary: Summary? {
        guard !samples.isEmpty || prior != nil else { return nil }
        let n = Int((2 * rangeMs / stepMs).rounded()) + 1
        let grid = (0..<n).map { -rangeMs + Double($0) * stepMs }
        let uniform = 1 / (2 * rangeMs)
        var logp = [Double](repeating: 0, count: n)
        func addTerm(center: Double, sigma: Double, weight: Double) {
            let norm = 1 / (sigma * (2 * Double.pi).squareRoot())
            for k in 0..<n {
                let z = (grid[k] - center) / sigma
                logp[k] += log(weight * norm * exp(-0.5 * z * z) + (1 - weight) * uniform)
            }
        }
        if let p = prior { addTerm(center: p.offsetMs, sigma: 100, weight: p.weight) }
        for s in samples { addTerm(center: s.offsetMs, sigma: sigmaMs, weight: s.reliability) }
        if let e = envelope, e.sharpness >= envelopeSharpness { addTerm(center: e.offsetMs, sigma: envelopeSigmaMs, weight: envelopeReliability) }
        let top = logp.max() ?? 0
        var post = logp.map { exp($0 - top) }
        let total = post.reduce(0, +)
        post = post.map { $0 / total }
        guard let peak = post.indices.max(by: { post[$0] < post[$1] }) else { return nil }
        let theta = grid[peak]
        var m300 = 0.0, m100 = 0.0, w = 0.0
        for k in 0..<n {
            let d = abs(grid[k] - theta)
            if d <= 300 { m300 += post[k]; w += post[k] * grid[k] }
            if d <= 100 { m100 += post[k] }
        }
        let center = m300 > 0 ? w / m300 : theta
        // 95% 区间:按离中心的距离从近到远累加。
        let order = grid.indices.sorted { abs(grid[$0] - center) < abs(grid[$1] - center) }
        var acc = 0.0, ci = 2 * rangeMs
        for k in order {
            acc += post[k]
            if acc >= 0.95 { ci = abs(grid[k] - center); break }
        }
        return Summary(offsetMs: center, p300: m300, p100: m100, lines: samples.count, ci95Ms: ci)
    }
}
