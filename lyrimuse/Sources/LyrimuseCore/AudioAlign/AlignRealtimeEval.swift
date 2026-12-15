import Accelerate
import Foundation

/// 离线评测「开头几句校正」的逐行样本:一首歌(音频 + 真值行时间)、几种整体偏移、几种分离器、两种实时窗口
/// (不带 / 带上一行上下文),每行一个样本(先验行首 − 音频行首、置信度……)。估计规则在样本上离线回放比较。
/// 只输出时间和分数,不输出歌词。
extension AudioAlignHarness {
    public struct RealtimeEvalOptions {
        public var audio: URL
        /// 真值行时间:LRC / TTML,或 `start_time,end_time,lyrics_line` 的 CSV(秒)。
        public var lyrics: URL
        public var shiftsMs: [Double] = [-1500, 0, 1500]
        /// 每行先验再加的噪声(正态,毫秒),截在 ±2 σ。
        public var noiseMs: Double = 200
        public var seed: UInt64 = 1
        /// `mdx`、`mix`(不分离)、`iso:<湿度>:<hq|voice>`。
        public var separators: [String] = ["mdx"]
        /// plain(原来的窗口)、ctx(带上一行)、short / tight(带上一行、终点收紧,见 `AlignSegmentPlanner.trimmedTail`)。
        public var variants: [String] = ["plain", "ctx"]
        public var modelID: String?
        public var store = AudioAlignModelStore()

        public init(audio: URL, lyrics: URL) {
            self.audio = audio
            self.lyrics = lyrics
        }
    }

    /// CSV 真值(JamendoLyrics 的 `annotations/lines`):`start_time,end_time,lyrics_line`,秒。
    public static func loadCSVLines(_ url: URL) throws -> [AlignLineInput] {
        guard let text = FileIO.readString(url) else { throw HarnessError.lyrics("unreadable") }
        var rows: [[String]] = []
        var field = "", row: [String] = [], quoted = false
        var it = text.makeIterator()
        while let c = it.next() {
            if quoted {
                if c == "\"" { quoted = false } else { field.append(c) }
                continue
            }
            switch c {
            case "\"": quoted = true
            case ",": row.append(field); field = ""
            case "\n", "\r\n":
                row.append(field); field = ""
                if row.count >= 3 { rows.append(row) }
                row = []
            default: field.append(c)
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); if row.count >= 3 { rows.append(row) } }
        var lines: [AlignLineInput] = []
        for r in rows {
            guard let s = Double(r[0].trimmingCharacters(in: .whitespaces)), let e = Double(r[1].trimmingCharacters(in: .whitespaces)) else { continue }
            let t = r[2...].joined(separator: ",").trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { continue }
            lines.append(AlignLineInput(key: "L\(lines.count + 1)", syllables: [AlignSyllableText(text: t)],
                                        priorStartMs: s * 1000, priorEndMs: e * 1000))
        }
        return lines
    }

    /// 分离一整首:返回 16 kHz 单声道人声和分离耗时;`iso` 时另外报 AU 延迟和互相关核对出来的剩余偏差。
    static func separateForEval(_ spec: String, decoded: (channels: [[Float]], sampleRate: Int), store: AudioAlignModelStore,
                                log: (String) -> Void) throws -> (vocals: [Float], seconds: Double, info: [String: Any]) {
        let t0 = Date()
        let parts = spec.split(separator: ":").map(String.init)
        switch parts[0] {
        case "mix":
            return (toMono16k(decoded.channels, sampleRate: decoded.sampleRate), 0, [:])
        case "iso":
            let wet = Float(parts.count > 1 ? parts[1] : "100") ?? 100
            let mode: SoundIsolationSeparator.Mode? = parts.count > 2 ? (parts[2] == "voice" ? .voice : .highQualityVoice) : nil
            let sr = decoded.sampleRate
            var mono = decoded.channels[0]
            if decoded.channels.count > 1 {
                for i in 0..<min(mono.count, decoded.channels[1].count) { mono[i] = 0.5 * (decoded.channels[0][i] + decoded.channels[1][i]) }
            }
            let iso = try SoundIsolationSeparator(sampleRate: Double(sr), wetPercent: wet, mode: mode)
            let out = try iso.isolate(mono)
            let secs = Date().timeIntervalSince(t0)
            // 互相关核对剩下的偏差(人声在混音里是同一段波形):取能量最大的 20 s,±400 ms。
            let lag = residualLag(reference: mono, signal: out, sampleRate: sr)
            log(String(format: "iso wet=%.0f mode=%@: %.2fs for %.0fs audio, AU latency %d frames, residual lag %+.1f ms",
                       wet, mode.map { "\($0)" } ?? "default", secs, Double(mono.count) / Double(sr), iso.latencyFrames,
                       Double(lag) * 1000 / Double(sr)))
            return (toMono16k([out], sampleRate: sr), secs, ["latencyFrames": iso.latencyFrames, "residualLagMs": Double(lag) * 1000 / Double(sr)])
        default:
            let mdx = try CoreMLMDXModel(store: store)
            guard let separator = MDXSeparator(model: mdx, config: mdx.config, stftWindow: mdx.stftWindow) else {
                throw HarnessError.noModel("separator dsp")
            }
            let v = try separate(decoded.channels, sampleRate: decoded.sampleRate, separator: separator)
            return (v, Date().timeIntervalSince(t0), [:])
        }
    }

    /// `signal` 相对 `reference` 晚了多少个样本(正 = 晚)。在能量最大的一段上做 ±400 ms 的互相关。
    static func residualLag(reference: [Float], signal: [Float], sampleRate: Int) -> Int {
        let seg = min(reference.count, signal.count, sampleRate * 20)
        let maxLag = sampleRate * 4 / 10
        guard seg > 2 * maxLag + sampleRate else { return 0 }
        // 找能量最大的一段(按 1 s 步进)。
        var best = 0, bestE: Float = -1
        var a = maxLag
        while a + seg + maxLag <= min(reference.count, signal.count) {
            var e: Float = 0
            signal.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress! + a, 1, &e, vDSP_Length(seg)) }
            if e > bestE { bestE = e; best = a }
            a += sampleRate
        }
        let x = Array(signal[best..<(best + seg)])
        let ref = Array(reference[(best - maxLag)..<(best + seg + maxLag)])
        var corr = [Float](repeating: 0, count: 2 * maxLag + 1)
        // corr[k] = Σ ref[k + n] · x[n]:k = maxLag 时零延迟;signal 晚了 d 时峰在 k = maxLag − d。
        ref.withUnsafeBufferPointer { r in
            x.withUnsafeBufferPointer { s in
                vDSP_conv(r.baseAddress!, 1, s.baseAddress!, 1, &corr, 1, vDSP_Length(corr.count), vDSP_Length(seg))
            }
        }
        var m: Float = 0
        var idx: vDSP_Length = 0
        vDSP_maxvi(corr, 1, &m, &idx, vDSP_Length(corr.count))
        return maxLag - Int(idx)
    }

    /// 逐行样本(JSON 对象,一行一个)。
    public static func realtimeEval(_ o: RealtimeEvalOptions, log: (String) -> Void) throws -> [[String: Any]] {
        let ext = o.lyrics.pathExtension.lowercased()
        let truth: [AlignLineInput]
        var language: String?
        if ext == "csv" {
            truth = try loadCSVLines(o.lyrics)
        } else {
            let l = try loadLines(o.lyrics)
            truth = l.lines
            language = l.language
        }
        guard truth.count >= 3 else { throw HarnessError.lyrics("too few lines") }
        let role = AudioAlignLanguage.role(language: language, lines: truth.map { $0.syllables.map(\.text).joined() })
        guard let modelID = o.modelID ?? role.flatMap({ o.store.installedID(for: $0) }) else {
            throw HarnessError.noModel("no installed model for this language")
        }
        let decoded = try decode(o.audio)
        let durationMs = Double(decoded.channels[0].count) / Double(decoded.sampleRate) * 1000
        let ctc = try CoreMLCTCModel(store: o.store, id: modelID)
        let engine = AlignEngine(model: ctc)
        var rng = SplitMix64(seed: o.seed)
        let noise = truth.map { _ in max(-2 * o.noiseMs, min(2 * o.noiseMs, rng.gaussian() * o.noiseMs)) }
        var out: [[String: Any]] = []
        for spec in o.separators {
            let (vocals, sepSecs, info) = try separateForEval(spec, decoded: decoded, store: o.store, log: log)
            let store = AlignVocalStore(capBytes: Int.max)
            store.append(songStartMs: 0, samples: vocals)
            var alignSecs = 0.0
            for shift in o.shiftsMs {
                let lines = truth.enumerated().map { i, l -> AlignLineInput in
                    var x = l
                    x.priorStartMs += shift + noise[i]
                    x.priorEndMs += shift + noise[i]
                    return x
                }
                let priors = lines.map { (start: $0.priorStartMs, end: $0.priorEndMs) }
                for i in lines.indices where priors[i].start >= 300 && priors[i].start + 7500 <= durationMs {
                    for variant in o.variants {
                        var (seg, target): (AlignSegmentPlanner.Segment, Int) = variant == "plain"
                            ? (AlignSegmentPlanner.realtimeWindow(line: i, priors: priors, durationMs: durationMs), 0)
                            : AlignSegmentPlanner.realtimeContextWindow(line: i, priors: priors, durationMs: durationMs)
                        if variant == "ctx", target == 0 { continue }   // 跟 plain 一样,不重复算
                        // short:终点收到这一行先验行尾 + 2.5 s;tight:收到「这一行真正唱完 + 1.2 s」(整体偏移已经估准时)。
                        if variant == "short" { seg = AlignSegmentPlanner.trimmedTail(seg, target: target, priors: priors, tailMs: 2500) }
                        if variant == "tight" { seg = AlignSegmentPlanner.trimmedTail(seg, target: target, priors: priors, tailMs: 1200 - shift) }
                        let audio = store.audio(fromMs: seg.startMs, toMs: seg.endMs).samples
                        let s0 = Date()
                        let res = try? engine.align(audio: audio, windowStartMs: seg.startMs, lines: seg.lines.map { lines[$0] })
                        alignSecs += Date().timeIntervalSince(s0)
                        guard let res, target < res.count, let a = res[target] else { continue }
                        out.append([
                            "sep": spec, "shift": shift, "line": i, "variant": variant,
                            "prior": priors[i].start.rounded(), "gt": truth[i].priorStartMs.rounded(), "est": a.startMs.rounded(),
                            "conf": (a.conf * 1000).rounded() / 1000, "mp": (a.meanPosterior * 1000).rounded() / 1000,
                            "voiced": (a.voiced * 1000).rounded() / 1000, "rel": (a.startMs - seg.startMs).rounded(),
                            "wlen": (seg.endMs - seg.startMs).rounded(), "nlines": seg.lines.count,
                            "gap": i > 0 ? (priors[i].start - priors[i - 1].end).rounded() : -1,
                        ])
                    }
                }
            }
            var summary: [String: Any] = ["sep": spec, "summary": true, "sepSeconds": sepSecs, "alignSeconds": alignSecs,
                                          "noise": noise.map { $0.rounded() }]
            // 20 ms 一帧的人声电平(dB,平滑后),给「人声包络 × 歌词行」的拟合离线调参用。
            let vad = AAVoiceActivity(samples: vocals, sampleRate: Double(AlignVocalStore.sampleRate))
            summary["envDB"] = vad.levels.map { ($0 * 10).rounded() / 10 }
            summary["envThresholdDB"] = vad.thresholdDB
            for (k, v) in info { summary[k] = v }
            out.append(summary)
            log(String(format: "%@: separation %.1fs, align %.1fs", spec, sepSecs, alignSecs))
        }
        return out
    }
}

/// 可复现的随机数(评测的逐行噪声)。
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func gaussian() -> Double {
        let u1 = max(Double.ulpOfOne, Double.random(in: 0..<1, using: &self))
        let u2 = Double.random(in: 0..<1, using: &self)
        return sqrt(-2 * log(u1)) * cos(2 * .pi * u2)
    }
}
