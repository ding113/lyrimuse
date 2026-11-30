import Accelerate
import CoreML
import Foundation

// Core ML 的两个运行器:CTC 声学模型(wav2vec2 / Dolphin)和 MDX 分离器。接口、档位、前端口径都照
// docs/research/lyrics-rewrite/audio-align/coreml-models.md(schema v1)。都不是线程安全的,一个工作队列一份。

public enum AudioAlignRuntimeError: Error, CustomStringConvertible {
    case missingFeature(String)
    case badShape(String)
    case frontend(String)

    public var description: String {
        switch self {
        case .missingFeature(let s): return "missing feature: \(s)"
        case .badShape(let s): return "bad shape: \(s)"
        case .frontend(let s): return "frontend: \(s)"
        }
    }
}

/// 按行读 MLMultiArray(最后一维必须连续)成 float32;行的起点按真实步长算(ANE 的输出可能在维度之间留空)。
/// float16 输出(Dolphin)用 vImage 转。
enum MultiArrayRows {
    /// 最后一维是行;前面各维按 C 顺序摊平成行号。
    static func rowOffsets(_ array: MLMultiArray) -> [Int] {
        let shape = array.shape.map(\.intValue)
        let strides = array.strides.map(\.intValue)
        guard shape.count >= 2 else { return [0] }
        var offsets = [0]
        for d in 0..<(shape.count - 1) {
            var next: [Int] = []
            next.reserveCapacity(offsets.count * shape[d])
            for o in offsets {
                for i in 0..<shape[d] { next.append(o + i * strides[d]) }
            }
            offsets = next
        }
        return offsets
    }

    static func withRows(_ array: MLMultiArray, rows: Int, width: Int, _ body: (Int, UnsafePointer<Float>) -> Void) throws {
        let strides = array.strides.map(\.intValue)
        guard strides.last == 1 else { throw AudioAlignRuntimeError.badShape("non-contiguous last dim \(strides)") }
        let offsets = rowOffsets(array)
        guard offsets.count >= rows else { throw AudioAlignRuntimeError.badShape("rows \(offsets.count) < \(rows)") }
        switch array.dataType {
        case .float32:
            array.withUnsafeBufferPointer(ofType: Float.self) { p in
                for t in 0..<rows { body(t, p.baseAddress! + offsets[t]) }
            }
        case .float16:
            // Float16 在 x86_64 上没有,按原始字节读(每个元素 2 字节)。
            var row = [Float](repeating: 0, count: width)
            array.withUnsafeBytes { raw in
                row.withUnsafeMutableBufferPointer { rp in
                    for t in 0..<rows {
                        var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: raw.baseAddress! + offsets[t] * 2), height: 1,
                                                width: vImagePixelCount(width), rowBytes: width * 2)
                        var dst = vImage_Buffer(data: rp.baseAddress!, height: 1, width: vImagePixelCount(width), rowBytes: width * 4)
                        vImageConvert_Planar16FtoPlanarF(&src, &dst, 0)
                        body(t, rp.baseAddress!)
                    }
                }
            }
        case .double:
            var row = [Float](repeating: 0, count: width)
            array.withUnsafeBufferPointer(ofType: Double.self) { p in
                for t in 0..<rows {
                    vDSP_vdpsp(p.baseAddress! + offsets[t], 1, &row, 1, vDSP_Length(width))
                    row.withUnsafeBufferPointer { body(t, $0.baseAddress!) }
                }
            }
        default:
            throw AudioAlignRuntimeError.badShape("unsupported dtype \(array.dataType.rawValue)")
        }
    }
}

/// wav2vec2 / Dolphin 的 Core ML 版。
///
/// - 一次前向:在末尾补零到最小的、≥ n 的档位(2 s 一档,metadata `inputs[].enumerated_shapes`),输出截到
///   `min(T, ceil(n / stride))` 帧;wav2vec2-large 先对补零前的样本做零均值单位方差,Dolphin 先补零再算 log-mel(全局 MVN 在图里)。
/// - 超过最大档位(34 s)的音频:30 s 一窗、两侧各带 2 s 上下文,各自前向后只留中间 30 s 的帧再拼起来(同 aligners.py)。
/// - 只收集目标序列要的列,外加 blank 和通配列(非 blank 列的最大值)。
public final class CoreMLCTCModel: CTCAcousticModel {
    public let modelID: String
    public let vocabulary: CTCVocabulary
    public let frameSeconds: Double
    public let onsetBiasMs: Double
    public let metadata: AudioAlignModelMetadata
    private let model: MLModel
    private let inputName: String
    private let outputName: String
    private let strideSamples: Int
    /// 可用的补零长度(样本数),升序。
    public let buckets: [Int]
    private let usesLogMel: Bool
    private let normalizesWaveform: Bool
    private let logMel: AALogMelFrontend?
    public private(set) var forwardSeconds: Double = 0
    public private(set) var forwardCalls = 0

    public init(store: AudioAlignModelStore, id: String, computeUnits: MLComputeUnits? = nil) throws {
        guard let meta = store.metadata(id), meta.kind == "ctc", let ctc = meta.ctc else {
            throw AudioAlignModelStore.StoreError.badMetadata("\(id): not a ctc model")
        }
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits ?? AudioAlignModelStore.computeUnits(meta)
        model = try MLModel(contentsOf: try store.compiledModelURL(id), configuration: config)
        metadata = meta
        modelID = id
        inputName = meta.inputs.first?.name ?? "audio"
        outputName = meta.outputs.first?.name ?? "log_probs"
        let logMelInput = inputName == "fbank"
        usesLogMel = logMelInput
        strideSamples = meta.framing?.strideSamples ?? (logMelInput ? 640 : 320)
        frameSeconds = Double(strideSamples) / 16000
        onsetBiasMs = meta.onsetBiasMs
        let bucket = meta.framing?.bucketSamples ?? 32000
        let maxSamples = meta.framing?.maxSamples ?? 544000
        let shapes = meta.inputs.first?.enumeratedShapes ?? []
        var sizes: [Int] = shapes.compactMap { shape in
            guard shape.count >= 2 else { return nil }
            return logMelInput ? (shape[1] - 1) * 160 : shape[shape.count - 1]
        }
        if sizes.isEmpty { sizes = Array(stride(from: bucket, through: maxSamples, by: bucket)) }
        buckets = sizes.sorted()
        // wav2vec2-large 要归一化,base 不要(coreml-models.md §4.1–4.2);metadata 写明了就以它为准。
        let fe = meta.frontend.map { JSONValue.object($0) }
        let normalizeFlag = fe?["type"]?.string.map { $0 == "zero_mean_unit_variance" }
            ?? fe?["normalize"]?.bool ?? fe?["zero_mean_unit_variance"]?.bool ?? fe?["do_normalize"]?.bool
        normalizesWaveform = !logMelInput && (normalizeFlag ?? id.contains("large"))
        if logMelInput {
            let dir = store.directory(id)
            let window = (try? NpyArray.read(dir.appendingPathComponent("frontend/stft_window.npy")))?.values
            let mel = (try? NpyArray.read(dir.appendingPathComponent("frontend/mel_filterbank.npy")))?.values
            guard let fe = AALogMelFrontend(window: window, filterbank: mel) else {
                throw AudioAlignRuntimeError.frontend("dolphin log-mel tables")
            }
            logMel = fe
        } else {
            logMel = nil
        }
        var fallback: [String: [Int]] = [:]
        var pieces: [String: (score: Double, id: Int)] = [:]
        if let file = ctc.tokenizerFile, let data = FileIO.read(store.directory(id).appendingPathComponent(file)),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let fb = obj["char_fallback"] as? [String: [Int]] { fallback = fb }
            if let list = obj["pieces"] as? [[Any]] {
                for p in list where p.count >= 3 {
                    if let s = p[0] as? String, let score = (p[1] as? NSNumber)?.doubleValue, let pid = (p[2] as? NSNumber)?.intValue {
                        pieces[s] = (score, pid)
                    }
                }
            }
        }
        let delimiter = ctc.wordDelimiterID ?? ctc.wordDelimiter.flatMap { d in ctc.vocab.firstIndex(of: d) }
        vocabulary = CTCVocabulary(tokens: ctc.vocab, blank: ctc.blankID, wordDelimiter: delimiter,
                                   style: (ctc.unit == "character" || logMelInput) ? .pieces : .characters,
                                   charFallback: fallback, pieceScores: pieces)
    }

    public var maxSamples: Int { buckets.last ?? 544000 }

    public func emissions(audio: [Float], tokens: [Int], wildcard: Bool) throws -> CTCEmissions {
        let keep = [vocabulary.blank] + tokens
        let columns = keep.count + (wildcard ? 1 : 0)
        let n = audio.count
        var rows: [Float] = []
        var frames = 0
        if n <= maxSamples {
            frames = try forward(audio[...], keep: keep, wildcard: wildcard, into: &rows)
        } else {
            // 30 s 窗、两侧各 2 s 上下文(aligners.py CTCBase.emissions)。
            let rate = 16000.0
            let win = 30.0, ctx = 2.0
            let dur = Double(n) / rate
            var a = 0.0
            while a < dur {
                let b = min(dur, a + win)
                let s0 = max(0, a - ctx), s1 = min(dur, b + ctx)
                let lo = Int(s0 * rate), hi = min(n, Int(s1 * rate))
                var part: [Float] = []
                let got = try forward(audio[lo..<hi], keep: keep, wildcard: wildcard, into: &part)
                let k0 = Int(((a - s0) / frameSeconds).rounded())
                let k1 = min(got, Int(((b - s0) / frameSeconds).rounded()))
                if k1 > k0 {
                    rows.append(contentsOf: part[(k0 * columns)..<(k1 * columns)])
                    frames += k1 - k0
                }
                a = b
            }
        }
        return CTCEmissions(frames: frames, columns: columns, logProbs: rows, frameSeconds: frameSeconds,
                            columnTokens: keep + (wildcard ? [-1] : []))
    }

    /// 一次前向,收集的列追加到 `out`;返回有效帧数。
    private func forward(_ x: ArraySlice<Float>, keep: [Int], wildcard: Bool, into out: inout [Float]) throws -> Int {
        let n = x.count
        guard n > 0 else { return 0 }
        guard let size = buckets.first(where: { $0 >= n }) else { throw AudioAlignRuntimeError.badShape("\(n) samples > max bucket") }
        var wave = normalizesWaveform ? AAWaveformNorm.normalize(Array(x)) : Array(x)
        wave.append(contentsOf: [Float](repeating: 0, count: size - n))
        let input: MLMultiArray
        if let logMel {
            let feats = logMel.features(wave)
            let tIn = logMel.frameCount(samples: wave.count)
            input = try MLMultiArray(shape: [1, NSNumber(value: tIn), NSNumber(value: logMel.mels)], dataType: .float32)
            copy(feats, into: input)
        } else {
            input = try MLMultiArray(shape: [1, NSNumber(value: size)], dataType: .float32)
            copy(wave, into: input)
        }
        let t0 = Date()
        let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: input)])
        let result = try model.prediction(from: provider)
        forwardSeconds += Date().timeIntervalSince(t0)
        forwardCalls += 1
        guard let output = result.featureValue(for: outputName)?.multiArrayValue else {
            throw AudioAlignRuntimeError.missingFeature(outputName)
        }
        let shape = output.shape.map(\.intValue)
        guard shape.count == 3 else { throw AudioAlignRuntimeError.badShape("\(shape)") }
        let T = shape[1], V = shape[2]
        let valid = min(T, (n + strideSamples - 1) / strideSamples)
        let columns = keep.count + (wildcard ? 1 : 0)
        let blank = vocabulary.blank
        let base = out.count
        out.append(contentsOf: [Float](repeating: 0, count: valid * columns))
        try out.withUnsafeMutableBufferPointer { op in
            try MultiArrayRows.withRows(output, rows: valid, width: V) { t, row in
                let dst = op.baseAddress! + base + t * columns
                for (c, id) in keep.enumerated() { dst[c] = row[id] }
                if wildcard { dst[keep.count] = CTCEmissions.nonBlankMax(row, count: V, blank: blank) }
            }
        }
        return valid
    }

    private func copy(_ values: [Float], into array: MLMultiArray) {
        array.withUnsafeMutableBufferPointer(ofType: Float.self) { p, strides in
            // 新建的 MLMultiArray 是连续的;保险起见按最后一维的步长写。
            if strides.last == 1 && p.count >= values.count {
                values.withUnsafeBufferPointer { src in p.baseAddress!.update(from: src.baseAddress!, count: values.count) }
            } else {
                for (i, v) in values.enumerated() where i < p.count { p[i] = v }
            }
        }
    }
}

/// UVR MDX-Net Voc_FT 的 Core ML 版:`mix_spec` float32 [1,4,3072,256] → `vocals_spec`。
public final class CoreMLMDXModel: MDXSpectrogramModel {
    public let metadata: AudioAlignModelMetadata
    private let model: MLModel
    private let inputName: String
    private let outputName: String
    public let config: MDXConfig
    public let stftWindow: [Float]?

    public init(store: AudioAlignModelStore, id: String = AudioAlignModelStore.separatorID, computeUnits: MLComputeUnits? = nil) throws {
        guard let meta = store.metadata(id), meta.kind == "separator" else {
            throw AudioAlignModelStore.StoreError.badMetadata("\(id): not a separator")
        }
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits ?? AudioAlignModelStore.computeUnits(meta)
        model = try MLModel(contentsOf: try store.compiledModelURL(id), configuration: config)
        metadata = meta
        inputName = meta.inputs.first?.name ?? "mix_spec"
        outputName = meta.outputs.first?.name ?? "vocals_spec"
        var c = MDXConfig.vocFT
        if let shape = meta.inputs.first?.shape, shape.count == 4 {
            c.dimF = shape[2]
            c.dimT = shape[3]
        }
        let fe = meta.frontend.map { JSONValue.object($0) }
        if let v = fe?["stft", "n_fft"]?.number { c.nFFT = Int(v) }
        if let v = fe?["stft", "hop"]?.number ?? fe?["stft", "hop_length"]?.number { c.hop = Int(v) }
        if let v = fe?["chunking", "overlap"]?.number { c.overlap = v }
        if let v = fe?["chunking", "trim"]?.number { c.trim = Int(v) }
        self.config = c
        stftWindow = (try? NpyArray.read(store.directory(id).appendingPathComponent("frontend/stft_window.npy")))?.values
    }

    public func predict(_ spec: [Float]) throws -> [Float] {
        let c = config
        let input = try MLMultiArray(shape: [1, 4, NSNumber(value: c.dimF), NSNumber(value: c.dimT)], dataType: .float32)
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { p, _ in
            spec.withUnsafeBufferPointer { src in p.baseAddress!.update(from: src.baseAddress!, count: min(p.count, src.count)) }
        }
        let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: input)])
        let result = try model.prediction(from: provider)
        guard let output = result.featureValue(for: outputName)?.multiArrayValue else {
            throw AudioAlignRuntimeError.missingFeature(outputName)
        }
        var out = [Float](repeating: 0, count: c.specCount)
        // [1,4,F,T]:把前三维摊成行,一行 dimT 个。
        try out.withUnsafeMutableBufferPointer { op in
            try MultiArrayRows.withRows(output, rows: 4 * c.dimF, width: c.dimT) { r, row in
                (op.baseAddress! + r * c.dimT).update(from: row, count: c.dimT)
            }
        }
        return out
    }
}
