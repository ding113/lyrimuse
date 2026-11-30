import Foundation

/// 用模型目录里的测试向量(`<id>/testvectors/index.json` + `*.npy`,coreml-models.md §6)核对 Swift 这边的前端和 Core ML 运行器:
/// MDX 的 STFT / iSTFT / 分块交叉淡化 / 模型输出,CTC 的前端(波形归一化、log-mel)和对数后验。每一项给出最大 / 平均绝对误差
/// (或信噪比)和容差,`passed` 是全部通过。只读模型目录,不写任何东西。
public enum AudioAlignTestVectors {
    public struct Check: Codable, Sendable {
        public var model: String
        public var name: String
        public var maxAbs: Double?
        public var meanAbs: Double?
        public var snrDB: Double?
        public var tolerance: String
        public var passed: Bool
    }

    static func stats(_ a: [Float], _ b: [Float]) -> (max: Double, mean: Double, snr: Double) {
        let n = min(a.count, b.count)
        guard n > 0 else { return (.infinity, .infinity, -.infinity) }
        var m = 0.0, s = 0.0, sig = 0.0, noise = 0.0
        for i in 0..<n {
            let d = Double(a[i]) - Double(b[i])
            m = max(m, abs(d))
            s += abs(d)
            sig += Double(b[i]) * Double(b[i])
            noise += d * d
        }
        let snr = noise > 0 ? 10 * log10(sig / noise) : 200
        return (a.count == b.count ? m : .infinity, s / Double(n), snr)
    }

    static func entries(_ dir: URL) -> [[String: Any]] {
        guard let data = FileIO.read(dir.appendingPathComponent("testvectors/index.json")),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["entries"] as? [[String: Any]] else { return [] }
        return list
    }

    static func load(_ dir: URL, _ file: String) -> NpyArray? {
        try? NpyArray.read(dir.appendingPathComponent("testvectors").appendingPathComponent(file))
    }

    static func tolerance(_ entry: [String: Any]?, _ key: String, default d: Double) -> Double {
        ((entry?["tolerance"] as? [String: Any])?[key] as? NSNumber)?.doubleValue ?? d
    }

    /// 全部已装模型的核对结果。
    public static func checkAll(store: AudioAlignModelStore = AudioAlignModelStore(), log: (String) -> Void) -> [Check] {
        var out: [Check] = []
        if store.isInstalled(AudioAlignModelStore.separatorID) {
            out += checkMDX(store: store, log: log)
        }
        for id in [AudioAlignModelStore.dolphinID] + AudioAlignModelStore.englishIDs where store.isInstalled(id) {
            out += checkCTC(store: store, id: id, log: log)
        }
        for c in out {
            let nums = [c.maxAbs.map { String(format: "max %.3g", $0) }, c.meanAbs.map { String(format: "mean %.3g", $0) },
                        c.snrDB.map { String(format: "snr %.1f dB", $0) }].compactMap { $0 }.joined(separator: ", ")
            log("\(c.passed ? "ok  " : "FAIL") \(c.model) \(c.name): \(nums) (tol \(c.tolerance))")
        }
        return out
    }

    // MARK: - MDX

    final class IdentityMDX: MDXSpectrogramModel {
        func predict(_ spec: [Float]) throws -> [Float] { spec }
    }

    static func checkMDX(store: AudioAlignModelStore, log: (String) -> Void) -> [Check] {
        let id = AudioAlignModelStore.separatorID
        let dir = store.directory(id)
        let index = entries(dir)
        func entry(_ file: String) -> [String: Any]? { index.first { ($0["file"] as? String) == file } }
        var checks: [Check] = []
        guard let chunkIn = load(dir, "chunk_in.npy"), chunkIn.shape.count == 2 else {
            return [Check(model: id, name: "testvectors", tolerance: "present", passed: false)]
        }
        let window = (try? NpyArray.read(dir.appendingPathComponent("frontend/stft_window.npy")))?.values
        let m = chunkIn.shape[1]
        let channels = [Array(chunkIn.values[0..<m]), Array(chunkIn.values[m..<(2 * m)])]
        guard let identity = MDXSeparator(model: IdentityMDX(), stftWindow: window) else { return checks }
        let config = identity.config
        let spec = identity.spectrogram(channels)
        func frames(_ full: [Float], _ list: [Int]) -> [Float] {
            var out = [Float](repeating: 0, count: 4 * config.dimF * list.count)
            for c in 0..<4 {
                for f in 0..<config.dimF {
                    for (k, t) in list.enumerated() {
                        out[(c * config.dimF + f) * list.count + k] = full[(c * config.dimF + f) * config.dimT + t]
                    }
                }
            }
            return out
        }
        if let ref = load(dir, "stft_frames.npy"), let list = entry("stft_frames.npy")?["frames"] as? [Int] {
            let s = stats(frames(spec, list), ref.values)
            let tol = tolerance(entry("stft_frames.npy"), "max_abs", default: 2e-3)
            checks.append(Check(model: id, name: "stft", maxAbs: s.max, meanAbs: s.mean, tolerance: "max_abs \(tol)", passed: s.max <= tol))
        }
        if let ref = load(dir, "roundtrip_out.npy") {
            let y = identity.inverse(spec)
            let s = stats(y[0] + y[1], ref.values)
            let tol = tolerance(entry("roundtrip_out.npy"), "max_abs", default: 1e-4)
            checks.append(Check(model: id, name: "istft roundtrip", maxAbs: s.max, meanAbs: s.mean, tolerance: "max_abs \(tol)",
                                passed: s.max <= tol))
        }
        if let demixIn = load(dir, "demix_in.npy"), let ref = load(dir, "demix_identity_out.npy") {
            let n = demixIn.shape[1]
            let input = [Array(demixIn.values[0..<n]), Array(demixIn.values[n..<(2 * n)])]
            if let out = try? identity.demix(input) {
                let s = stats(out[0] + out[1], ref.values)
                let tol = tolerance(entry("demix_identity_out.npy"), "max_abs", default: 1e-4)
                checks.append(Check(model: id, name: "demix (identity model)", maxAbs: s.max, meanAbs: s.mean,
                                    tolerance: "max_abs \(tol)", passed: s.max <= tol))
            }
            // 流式喂(不规则的块)跟一次处理整段一致。
            if let streaming = MDXSeparator(model: IdentityMDX(), stftWindow: window) {
                var got: [[Float]] = [[], []]
                var i = 0
                let step = 44100 / 3
                while i < n {
                    let j = min(n, i + step)
                    if let part = try? streaming.append([Array(input[0][i..<j]), Array(input[1][i..<j])]) {
                        got[0] += part[0]
                        got[1] += part[1]
                    }
                    i = j
                }
                if let tail = try? streaming.finish() {
                    got[0] += tail[0]
                    got[1] += tail[1]
                }
                let s = stats(got[0] + got[1], ref.values)
                checks.append(Check(model: id, name: "demix streaming (identity model)", maxAbs: s.max, meanAbs: s.mean,
                                    tolerance: "max_abs 1e-4", passed: s.max <= 1e-4))
            }
        }
        do {
            let mdx = try CoreMLMDXModel(store: store)
            guard let sep = MDXSeparator(model: mdx, config: mdx.config, stftWindow: window) else { return checks }
            let t0 = Date()
            let out = try mdx.predict(spec)
            let secs = Date().timeIntervalSince(t0)
            if let ref = load(dir, "model_out_frames.npy"), let list = entry("model_out_frames.npy")?["frames"] as? [Int] {
                let s = stats(frames(out, list), ref.values)
                // 抽样的 8 帧里有块边上能量很小的帧,信噪比按整块(下一项)判;这里只防明显不对。
                checks.append(Check(model: id, name: String(format: "model output frames (%.0f ms/chunk, first call)", secs * 1000),
                                    maxAbs: s.max, meanAbs: s.mean, snrDB: s.snr, tolerance: "snr >= 45 dB", passed: s.snr >= 45))
            }
            if let ref = load(dir, "chunk_out.npy") {
                let y = sep.inverse(out)
                let s = stats(y[0] + y[1], ref.values)
                checks.append(Check(model: id, name: "separated chunk", maxAbs: s.max, meanAbs: s.mean, snrDB: s.snr,
                                    tolerance: "snr >= 55 dB", passed: s.snr >= 55))
            }
            if let demixIn = load(dir, "demix_in.npy"), let ref = load(dir, "demix_ref_out.npy") {
                let n = demixIn.shape[1]
                let out = try sep.demix([Array(demixIn.values[0..<n]), Array(demixIn.values[n..<(2 * n)])])
                let s = stats(out[0] + out[1], ref.values)
                checks.append(Check(model: id, name: "demix (model)", maxAbs: s.max, meanAbs: s.mean, snrDB: s.snr,
                                    tolerance: "snr >= 55 dB", passed: s.snr >= 55))
            }
        } catch {
            log("mdx model: \(error)")
            checks.append(Check(model: id, name: "core ml load/predict", tolerance: "no error", passed: false))
        }
        return checks
    }

    // MARK: - CTC

    static func checkCTC(store: AudioAlignModelStore, id: String, log: (String) -> Void) -> [Check] {
        let dir = store.directory(id)
        let index = entries(dir)
        func entry(_ file: String) -> [String: Any]? { index.first { ($0["file"] as? String) == file } }
        var checks: [Check] = []
        guard let audioIn = load(dir, "audio_in.npy") else {
            return [Check(model: id, name: "testvectors", tolerance: "present", passed: false)]
        }
        guard let meta = store.metadata(id) else { return checks }
        let isLogMel = meta.inputs.first?.name == "fbank"
        let n = audioIn.values.count
        let bucket = meta.framing?.bucketSamples ?? 32000
        let size = max(bucket, (n + bucket - 1) / bucket * bucket)
        if let ref = load(dir, "frontend_out.npy") {
            var mine: [Float]
            if isLogMel {
                let window = (try? NpyArray.read(dir.appendingPathComponent("frontend/stft_window.npy")))?.values
                let mel = (try? NpyArray.read(dir.appendingPathComponent("frontend/mel_filterbank.npy")))?.values
                let fe = AALogMelFrontend(window: window, filterbank: mel)
                mine = fe?.features(audioIn.values + [Float](repeating: 0, count: size - n)) ?? []
            } else {
                let fe = meta.frontend.map { JSONValue.object($0) }
                let normalize = fe?["type"]?.string.map { $0 == "zero_mean_unit_variance" }
                    ?? fe?["normalize"]?.bool ?? fe?["zero_mean_unit_variance"]?.bool ?? fe?["do_normalize"]?.bool
                    ?? id.contains("large")
                mine = (normalize ? AAWaveformNorm.normalize(audioIn.values) : audioIn.values) + [Float](repeating: 0, count: size - n)
            }
            let s = stats(mine, ref.values)
            let tol = tolerance(entry("frontend_out.npy"), "max_abs", default: isLogMel ? 1e-3 : 1e-5)
            checks.append(Check(model: id, name: isLogMel ? "log-mel frontend" : "waveform frontend", maxAbs: s.max, meanAbs: s.mean,
                                tolerance: "max_abs \(tol)", passed: s.max <= tol))
        }
        do {
            let model = try CoreMLCTCModel(store: store, id: id)
            let V = model.vocabulary.count
            // 两种参照:整张 [T, V](`log_probs_ref.npy`),或只给一部分列(`log_probs_ref_cols.npy` + index 里的 `columns`)。
            let colsEntry = entry("log_probs_ref_cols.npy")
            let fullRef = load(dir, "log_probs_ref.npy")
            let colsRef = load(dir, "log_probs_ref_cols.npy")
            let columns: [Int] = (colsEntry?["columns"] as? [Int]) ?? Array(0..<V)
            if let ref = colsRef ?? fullRef, ref.shape.count >= 2 {
                let width = ref.shape.last!
                let T = ref.values.count / width
                let t0 = Date()
                let e = try model.emissions(audio: audioIn.values, tokens: Array(1..<V), wildcard: true)
                let secs = Date().timeIntervalSince(t0)
                // e 的列 = [blank(0)] + 1..<V + [通配]:列号就是词表 id(blank 是 0)。
                let C = e.columns
                var mine = [Float](repeating: 0, count: min(T, e.frames) * width)
                for t in 0..<min(T, e.frames) {
                    for (k, id) in columns.prefix(width).enumerated() { mine[t * width + k] = e.logProbs[t * C + id] }
                }
                let s = stats(mine, Array(ref.values.prefix(mine.count)))
                checks.append(Check(model: id, name: String(format: "log_probs (frames %d/%d, %.0f ms)", e.frames, T, secs * 1000),
                                    maxAbs: s.max, meanAbs: s.mean, tolerance: "frames equal, max_abs <= 0.5",
                                    passed: e.frames == T && s.max <= 0.5))
                if let wild = load(dir, "log_probs_ref_nonblank_max.npy") {
                    let w = (0..<min(T, e.frames)).map { e.logProbs[$0 * C + C - 1] }
                    let ws = stats(w, Array(wild.values.prefix(w.count)))
                    checks.append(Check(model: id, name: "wildcard column (non-blank max)", maxAbs: ws.max, meanAbs: ws.mean,
                                        tolerance: "max_abs <= 0.5", passed: ws.max <= 0.5))
                }
                if let am = load(dir, "log_probs_ref_argmax.npy") {
                    var agree = 0
                    for t in 0..<min(T, e.frames, am.values.count) {
                        let row = t * C
                        var best = 0
                        for v in 1..<V where e.logProbs[row + v] > e.logProbs[row + best] { best = v }
                        if best == Int(am.values[t]) { agree += 1 }
                    }
                    let rate = Double(agree) / Double(max(1, min(T, am.values.count)))
                    checks.append(Check(model: id, name: String(format: "argmax agreement %.3f", rate), tolerance: ">= 0.97",
                                        passed: rate >= 0.97))
                }
            }
            // 文本 → token 的样例,和一个 Viterbi 样例(在参照的对数后验上跑,不经过模型)。
            if let data = FileIO.read(dir.appendingPathComponent("testvectors/text_cases.json")),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let tokenizer = AlignTokenizer(vocabulary: model.vocabulary, spellsDigits: false)
                var total = 0, bad = 0
                for c in (obj["cases"] as? [[String: Any]]) ?? [] {
                    // wav2vec2:{"raw", "cleaned", "tokens"},评测口径(clean_word 之后的词、数字走通配)。
                    if let cleaned = c["cleaned"] as? String, let want = c["tokens"] as? [Int] {
                        total += 1
                        let atom = AlignAtom(text: cleaned, spoken: cleaned, script: .word, word: 0, syllable: 0)
                        if tokenizer.tokens(for: atom) != want { bad += 1 }
                    }
                    for ch in (c["chars"] as? [[String: Any]]) ?? [] {
                        guard let text = ch["ch"] as? String, let want = ch["tokens"] as? [Int] else { continue }
                        total += 1
                        let atom = AlignAtom(text: text, spoken: text, script: .cjk, word: 0, syllable: 0)
                        if tokenizer.tokens(for: atom) != want { bad += 1 }
                    }
                    for w in (c["words"] as? [[String: Any]]) ?? [] {
                        guard let text = w["word"] as? String, let want = w["tokens"] as? [Int] else { continue }
                        total += 1
                        let atom = AlignAtom(text: text, spoken: text, script: .word, word: 0, syllable: 0)
                        if tokenizer.tokens(for: atom) != want { bad += 1 }
                    }
                }
                if total > 0 {
                    checks.append(Check(model: id, name: "text -> token cases (\(total))", maxAbs: Double(bad), tolerance: "0 mismatches",
                                        passed: bad == 0))
                }
                if let vc = obj["viterbi_case"] as? [String: Any], let ref = colsRef ?? fullRef, let targets = vc["targets"] as? [Int],
                   let spans = vc["token_spans_frames"] as? [[Int]] {
                    let width = ref.shape.last!
                    let T = ref.values.count / width
                    let e = CTCEmissions(frames: T, columns: width, logProbs: ref.values, frameSeconds: model.frameSeconds,
                                         columnTokens: colsRef != nil ? Array(columns.prefix(width)) : Array(0..<width))
                    let cols = targets.compactMap { e.column(forToken: $0) }
                    if cols.count == targets.count, let (labels, scores) = try? CTCForcedAligner.align(e, targets: cols) {
                        let got = CTCForcedAligner.mergeTokens(labels: labels, scores: scores).map { [$0.start, $0.end] }
                        checks.append(Check(model: id, name: "viterbi case on reference log-probs", tolerance: "spans equal",
                                            passed: got == spans))
                    }
                }
            }
        } catch {
            log("\(id): \(error)")
            checks.append(Check(model: id, name: "core ml load/predict", tolerance: "no error", passed: false))
        }
        return checks
    }
}
