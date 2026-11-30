import CoreML
import Foundation
import os

/// `<数据目录>/models/audio-align/<id>/metadata.json`(schema v1,docs/research/lyrics-rewrite/audio-align/coreml-models.md §2)。
/// 只解码这边用得到的字段;别的字段(source、conversion、parity…)留在文件里,不认识的键忽略。
public struct AudioAlignModelMetadata: Decodable, Sendable {
    public struct Variant: Decodable, Sendable {
        public var name: String
        public var file: String
        public var weights: String?
        public var sizeBytes: Int?
        public var sha256Tree: String?
        public var isDefault: Bool

        enum CodingKeys: String, CodingKey {
            case name, file, weights
            case sizeBytes = "size_bytes"
            case sha256Tree = "sha256_tree"
            case isDefault = "default"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            file = try c.decode(String.self, forKey: .file)
            weights = try c.decodeIfPresent(String.self, forKey: .weights)
            sizeBytes = try c.decodeIfPresent(Int.self, forKey: .sizeBytes)
            sha256Tree = try c.decodeIfPresent(String.self, forKey: .sha256Tree)
            isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        }
    }

    public struct Feature: Decodable, Sendable {
        public var name: String
        public var dtype: String?
        /// 形状;符号维度(输出的 `"T"`)记成 −1。
        public var shape: [Int]?
        public var shapePolicy: String?
        public var enumeratedShapes: [[Int]]?

        enum CodingKeys: String, CodingKey {
            case name, dtype, shape
            case shapePolicy = "shape_policy"
            case enumeratedShapes = "enumerated_shapes"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            dtype = try c.decodeIfPresent(String.self, forKey: .dtype)
            shapePolicy = try c.decodeIfPresent(String.self, forKey: .shapePolicy)
            func dims(_ values: [JSONValue]) -> [Int] { values.map { $0.number.map { Int($0) } ?? -1 } }
            shape = (try? c.decodeIfPresent([JSONValue].self, forKey: .shape)).flatMap { $0.map(dims) }
            enumeratedShapes = (try? c.decodeIfPresent([[JSONValue]].self, forKey: .enumeratedShapes)).flatMap { $0?.map(dims) }
        }
    }

    public struct ComputeUnits: Decodable, Sendable {
        public var preferred: String?
        /// 实测会出错或很慢的组合(wav2vec2 在 ANE 上 FP16 溢出),一律不用。文件里可以是名字数组,也可以是 {名字: 原因}。
        public var avoid: [String]?

        enum CodingKeys: String, CodingKey { case preferred, avoid }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            preferred = try? c.decodeIfPresent(String.self, forKey: .preferred)
            if let list = try? c.decodeIfPresent([String].self, forKey: .avoid) {
                avoid = list
            } else if let map = try? c.decodeIfPresent([String: JSONValue].self, forKey: .avoid) {
                avoid = map.keys.sorted()
            } else {
                avoid = nil
            }
        }
    }

    public struct Framing: Decodable, Sendable {
        public var strideMs: Double?
        public var strideSamples: Int?
        public var bucketSamples: Int?
        public var maxSamples: Int?

        enum CodingKeys: String, CodingKey {
            case strideMs = "stride_ms"
            case strideSamples = "stride_samples"
            case bucketSamples = "bucket_samples"
            case maxSamples = "max_samples"
        }
    }

    public struct CTC: Decodable, Sendable {
        public var vocab: [String]
        public var blankID: Int
        public var wordDelimiter: String?
        public var wordDelimiterID: Int?
        public var unit: String?
        public var tokenizerFile: String?
        /// `ctc.calibration` 里第一个看起来像「起点偏差(毫秒)」的数(各键的名字以文件为准,见 `onsetBiasMs`)。
        public var calibration: [String: JSONValue]?

        enum CodingKeys: String, CodingKey {
            case vocab, unit, calibration
            case blankID = "blank_id"
            case wordDelimiter = "word_delimiter"
            case wordDelimiterID = "word_delimiter_id"
            case tokenizerFile = "tokenizer_file"
        }
    }

    public var schemaVersion: Int
    public var id: String
    public var kind: String
    public var name: String?
    public var languages: [String]
    public var languagesEvaluated: [String]?
    public var sampleRate: Int?
    public var channels: Int?
    public var variants: [Variant]
    public var computeUnits: ComputeUnits?
    public var inputs: [Feature]
    public var outputs: [Feature]
    public var frontend: [String: JSONValue]?
    public var framing: Framing?
    public var ctc: CTC?

    enum CodingKeys: String, CodingKey {
        case id, kind, name, languages, variants, inputs, outputs, frontend, framing, ctc, channels
        case schemaVersion = "schema_version"
        case languagesEvaluated = "languages_evaluated"
        case sampleRate = "sample_rate"
        case computeUnits = "compute_units"
    }

    public var defaultVariant: Variant? { variants.first(where: \.isDefault) ?? variants.first }

    /// 已知的起点偏差(毫秒,正数 = 模型偏晚):`ctc.calibration` 里带 bias / median 字样的那一项,是按数据集分开的几个数时取平均
    /// (Dolphin:MIR-1K 分离后 +20、GTSinger 干声 +50 → +35;两套标注对「字起点」的定义不同,商业歌两头都不像);没有就按评测结果给
    /// (eval-results.md §4.4:wav2vec2-large +41、wav2vec2-base +31)。
    public var onsetBiasMs: Double {
        if let cal = ctc?.calibration {
            for key in cal.keys.sorted() where key.lowercased().contains("bias") || key.lowercased().contains("median") {
                if let v = cal[key]?.number { return v }
                if let o = cal[key]?.object {
                    let nums = o.values.compactMap(\.number)
                    if !nums.isEmpty { return nums.reduce(0, +) / Double(nums.count) }
                }
                if let v = cal[key]?.firstNumber { return v }
            }
        }
        if id.contains("wav2vec2-large") { return 41 }
        if id.contains("wav2vec2-base") { return 31 }
        if id.contains("dolphin") { return 30 }
        return 0
    }
}

/// 只读的通用 JSON 值(metadata 里各模型不同的 `frontend` 等字段)。
public enum JSONValue: Decodable, Sendable, Equatable {
    case number(Double), string(String), bool(Bool), array([JSONValue]), object([String: JSONValue]), null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let d = try? c.decode(Double.self) { self = .number(d); return }
        if let s = try? c.decode(String.self) { self = .string(s); return }
        if let a = try? c.decode([JSONValue].self) { self = .array(a); return }
        self = .object(try c.decode([String: JSONValue].self))
    }

    public var number: Double? { if case .number(let d) = self { return d }; return nil }
    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var object: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }

    /// 自己或嵌套里第一个数(按键名排序深搜)。
    public var firstNumber: Double? {
        switch self {
        case .number(let d): return d
        case .object(let o): return o.keys.sorted().lazy.compactMap { o[$0]?.firstNumber }.first
        case .array(let a): return a.lazy.compactMap(\.firstNumber).first
        default: return nil
        }
    }

    /// 路径取值:`value["stft", "n_fft"]`。
    public subscript(_ path: String...) -> JSONValue? {
        var cur: JSONValue? = self
        for p in path { cur = cur?.object?[p] }
        return cur
    }
}

/// 模型角色。
public enum AudioAlignModelRole: String, CaseIterable, Sendable {
    case separator
    case chinese
    case english
}

/// 已安装模型的目录和状态。不加载模型,只读 metadata(便宜,设置页可以随时查)。
public struct AudioAlignModelStore: Sendable {
    public static let separatorID = "mdx-voc-ft"
    public static let dolphinID = "dolphin-base-ctc"
    public static let englishIDs = ["wav2vec2-large-960h-lv60-self", "wav2vec2-base-960h"]

    public var root: URL
    public var cacheRoot: URL

    public init(root: URL = LyrimusePaths.configDir.appendingPathComponent(StorageMigration.audioAlignModelsPath, isDirectory: true),
                cacheRoot: URL = LyrimusePaths.cachesDir.appendingPathComponent("audio-align", isDirectory: true)) {
        self.root = root
        self.cacheRoot = cacheRoot
    }

    public func directory(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    /// 模型目录不进 Time Machine(能重新生成,1 GB 多)。App 运行时装上的模型,重读目录时补标;标过的不再写。
    @discardableResult
    public func excludeFromBackup() -> Bool {
        var url = root
        guard StorageLayout.isDirectory(url),
              (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup != true else { return false }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        return FileIO.attempt("exclude from backup", url) { try url.setResourceValues(values) }
    }

    public func metadata(_ id: String) -> AudioAlignModelMetadata? {
        FileIO.decodeJSON(AudioAlignModelMetadata.self, from: directory(id).appendingPathComponent("metadata.json"))
    }

    /// metadata 在、默认变体的 .mlpackage 也在,才算装好了。
    public func isInstalled(_ id: String) -> Bool {
        guard let meta = metadata(id), let v = meta.defaultVariant else { return false }
        return FileManager.default.fileExists(atPath: directory(id).appendingPathComponent(v.file).path)
    }

    /// 某个角色装好的模型 id(英语优先 large)。
    public func installedID(for role: AudioAlignModelRole) -> String? {
        switch role {
        case .separator: return isInstalled(Self.separatorID) ? Self.separatorID : nil
        case .chinese: return isInstalled(Self.dolphinID) ? Self.dolphinID : nil
        case .english: return Self.englishIDs.first(where: isInstalled)
        }
    }

    /// 分离器 + 至少一个 CTC 模型。
    public var hasUsableSet: Bool {
        installedID(for: .separator) != nil && (installedID(for: .chinese) != nil || installedID(for: .english) != nil)
    }

    /// 编译好的 .mlmodelc:缓存在 `Caches/<bundle id>/audio-align/<id>-<sha256_tree 前 16 位>.mlmodelc`,没有就现编(几秒到几十秒)。
    /// 编译只在调用方的队列上做,不碰主线程。
    public func compiledModelURL(_ id: String) throws -> URL {
        guard let meta = metadata(id), let variant = meta.defaultVariant else { throw StoreError.notInstalled(id) }
        let package = directory(id).appendingPathComponent(variant.file)
        guard FileManager.default.fileExists(atPath: package.path) else { throw StoreError.notInstalled(id) }
        let tag = variant.sha256Tree.map { String($0.prefix(16)) } ?? Self.fallbackTag(package)
        let target = cacheRoot.appendingPathComponent("\(id)-\(tag).mlmodelc", isDirectory: true)
        if FileManager.default.fileExists(atPath: target.appendingPathComponent("coremldata.bin").path)
            || FileManager.default.fileExists(atPath: target.appendingPathComponent("model.mil").path) {
            return target
        }
        _ = FileIO.createDirectory(cacheRoot)
        let started = Date()
        let compiled = try MLModel.compileModel(at: package)
        // 同一模型的旧缓存(换了版本)一起清掉。
        if let old = try? FileManager.default.contentsOfDirectory(at: cacheRoot, includingPropertiesForKeys: nil) {
            for url in old where url.lastPathComponent.hasPrefix(id + "-") && url != target { _ = FileIO.remove(url) }
        }
        _ = FileIO.remove(target)
        guard FileIO.move(compiled, to: target) else { throw StoreError.cacheWrite(target.path) }
        Self.logger.notice("audio-align: compiled \(id, privacy: .public) in \(Date().timeIntervalSince(started), format: .fixed(precision: 1))s")
        return target
    }

    private static func fallbackTag(_ url: URL) -> String {
        let attrs = (try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent("Manifest.json").path)) ?? [:]
        let m = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return String(format: "m%.0f", m)
    }

    public enum StoreError: Error, CustomStringConvertible {
        case notInstalled(String)
        case cacheWrite(String)
        case badMetadata(String)

        public var description: String {
            switch self {
            case .notInstalled(let id): return "model not installed: \(id)"
            case .cacheWrite(let p): return "cannot write compiled model cache: \(p)"
            case .badMetadata(let why): return "bad metadata: \(why)"
            }
        }
    }

    static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "audio-align")

    /// metadata 的 `compute_units` → MLComputeUnits。规则(coreml-models.md 与转换侧的实测):
    /// - `avoid` 里列的组合一律不用(wav2vec2 在 ANE 上 LayerNorm / GroupNorm 的 FP16 平方和会溢出);
    /// - CTC 模型没测过(`preferred` 缺省或是 `all`)时用 CPU + GPU:17 档枚举形状在 ANE 上第一次编译要几分钟到十几分钟,
    ///   wav2vec2 还会算错;
    /// - 只用 CPU 的精度明显差(FP16 在 CPU 上累加),不主动选;
    /// - 分离器(固定形状的卷积网络)缺省用全部,让 Core ML 放到 ANE。
    public static func computeUnits(_ meta: AudioAlignModelMetadata) -> MLComputeUnits {
        var choice = meta.computeUnits?.preferred
        if meta.kind == "ctc", choice == nil || choice == "all" { choice = "cpuAndGPU" }
        if meta.id.contains("wav2vec2"), choice == "all" || choice == "cpuAndNeuralEngine" { choice = "cpuAndGPU" }
        if let c = choice, (meta.computeUnits?.avoid ?? []).contains(c) { choice = "cpuAndGPU" }
        switch choice {
        case "cpuOnly": return .cpuOnly
        case "cpuAndGPU": return .cpuAndGPU
        case "cpuAndNeuralEngine": return .cpuAndNeuralEngine
        default: return .all
        }
    }
}
