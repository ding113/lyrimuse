import Foundation

/// 引擎聚合管线写在条目上的出处记录(`lyrics_aggregation`,见 docs/research/lyrics-rewrite/06-engine-integration.md)。
///
/// 聚合之后一首歌的歌词不再"选用某一个源":正文、逐句时间、逐字时间、译文、读音各自按固定名次从对得上的来源里取,
/// 对齐到同一条时间轴后合成(lyrimuse-engine/lyricsagg)。这份记录说的就是「各部分取自谁、每个候选的结局」,
/// 歌词管理的「聚合来源」弹窗按它展示。只读,不含正文。
///
/// 字段名跟引擎的 JSON 逐字对应;引擎版本更新加的字段这里不认识就忽略,缺的字段都是可选的。
public struct LyricsAggregationRecord: Codable, Equatable, Sendable {
    /// 某一部分取自谁(`lyricsagg.FeatureProv`)。
    public struct Feature: Codable, Equatable, Sendable {
        public var name: String
        public var source: String?
        public var lang: String?
        /// 这一部分覆盖了多少行(0–1)。
        public var coverage: Double?
        public var confidence: Double?
        public var note: String?
        /// 这一部分按行混用了几家时,`source`(行数最多的那家)之外各家各取了几行(引擎 `FeatureProv.Others`,目前只有
        /// 背景人声会有)。老记录没有这个键时为 nil。
        public var others: [Part]?

        /// `others` 的一项:某个来源在这一部分里取了几行。
        public struct Part: Codable, Equatable, Sendable {
            public var source: String
            public var lines: Int?

            public init(source: String, lines: Int? = nil) {
                self.source = source
                self.lines = lines
            }
        }

        public init(name: String, source: String? = nil, lang: String? = nil, coverage: Double? = nil,
                    confidence: Double? = nil, note: String? = nil, others: [Part]? = nil) {
            self.name = name
            self.source = source
            self.lang = lang
            self.coverage = coverage
            self.confidence = confidence
            self.note = note
            self.others = others
        }

        /// 引擎早期契约里的写法(snake_case)和 lyricsagg 的写法(camelCase)都认,归到同一个种类上。
        public var kind: Kind? { Kind(engineName: name) }
    }

    /// 弹窗里「各部分取自」那几行,按展示顺序排。原始值只用来排序、不落盘,中间插一项不影响旧数据。
    public enum Kind: Int, CaseIterable, Sendable {
        case text, lineTiming, syllableTiming, subwordTiming, translation, transliteration, agents, backgroundVocals

        public init?(engineName: String) {
            switch engineName {
            case "text": self = .text
            case "lineTiming", "line_timing": self = .lineTiming
            // 引擎的 syllableTiming 名字是历史原因,实际是词级(中日韩按字),这里叫「逐字时间」。
            case "syllableTiming", "syllable_timing", "syllables": self = .syllableTiming
            // 逐音节:词内再切开的那一级(docs/research/lyrics-rewrite/21-syllable-layer.md)。引擎故意不用 syllable… 起名,
            // 免得老版本把它当成逐字层。
            case "subwordTiming", "subword_timing": self = .subwordTiming
            case "translation": self = .translation
            case "transliteration", "romanization": self = .transliteration
            case "agents", "speakers": self = .agents
            case "backgroundVocals", "background_vocals", "background": self = .backgroundVocals
            default: return nil
            }
        }
    }

    /// 一个候选这一轮的结局(`lyricsagg.CandidateProv`,外加引擎身份闸在聚合之前就拒掉的那些)。
    public struct Candidate: Codable, Equatable, Sendable {
        public var source: String
        /// text-base(正文基准)/ aligned(对上了)/ rejected(剔除,见 reason)。
        public var status: String
        public var reason: String?
        public var offsetMs: Int?
        public var lineMatch: Double?
        public var lines: Int?
        public var syllables: Bool?
        /// 这份候选整首判成逐音节来源(词被切成音节);老记录没有这个键时为 nil。
        public var subword: Bool?

        enum CodingKeys: String, CodingKey {
            case source, status, reason, lines, syllables, subword
            case offsetMs = "offset_ms"
            case lineMatch = "line_match"
        }

        public init(source: String, status: String, reason: String? = nil, offsetMs: Int? = nil,
                    lineMatch: Double? = nil, lines: Int? = nil, syllables: Bool? = nil, subword: Bool? = nil) {
            self.source = source
            self.status = status
            self.reason = reason
            self.offsetMs = offsetMs
            self.lineMatch = lineMatch
            self.lines = lines
            self.syllables = syllables
            self.subword = subword
        }

        public var isRejected: Bool { status == "rejected" }
        public var isTextBase: Bool { status == "text-base" }
    }

    /// 音频对齐的仲裁摘要(引擎 lyricsaudioalign.go 写的 `lyrics_aggregation.audio`);还没做过时整个是 nil。
    /// `verdicts` 是逐行结论的计数(`audio` = 这一行用了音频时间,`text` = 保留文本时间,别的码原样计)。
    public struct Audio: Codable, Equatable, Sendable {
        public var model: String?
        public var capturedAt: String?
        public var applied: Bool?
        public var reason: String?
        public var offsetMs: Int?
        public var blocks: Int?
        public var verdicts: [String: Int]?
        /// 这份对齐结果拼了几次播放(App 分几次采齐时才有,缺省按 1 算)。
        public var passes: Int?

        enum CodingKeys: String, CodingKey {
            case model, applied, reason, blocks, verdicts, passes
            case capturedAt = "captured_at"
            case offsetMs = "offset_ms"
        }

        public init(model: String? = nil, capturedAt: String? = nil, applied: Bool? = nil, reason: String? = nil,
                    offsetMs: Int? = nil, blocks: Int? = nil, verdicts: [String: Int]? = nil, passes: Int? = nil) {
            self.model = model
            self.capturedAt = capturedAt
            self.applied = applied
            self.reason = reason
            self.offsetMs = offsetMs
            self.blocks = blocks
            self.verdicts = verdicts
            self.passes = passes
        }

        /// 用了音频时间的行数 / 保留文本时间的行数。
        public var audioLines: Int { verdicts?["audio"] ?? 0 }
        public var textLines: Int { verdicts?["text"] ?? 0 }
    }

    public var pipeline: Int?
    /// 合成时刻,RFC 3339。
    public var at: String?
    public var textSource: String?
    public var timeBase: String?
    public var features: [Feature]?
    public var candidates: [Candidate]?
    public var audio: Audio?
    /// 合成出来的 TTML(相对数据目录)。
    public var ttml: String?

    enum CodingKeys: String, CodingKey {
        case pipeline, at, features, candidates, audio, ttml
        case textSource = "text_source"
        case timeBase = "time_base"
    }

    public init(pipeline: Int? = nil, at: String? = nil, textSource: String? = nil, timeBase: String? = nil,
                features: [Feature]? = nil, candidates: [Candidate]? = nil, audio: Audio? = nil, ttml: String? = nil) {
        self.pipeline = pipeline
        self.at = at
        self.textSource = textSource
        self.timeBase = timeBase
        self.features = features
        self.candidates = candidates
        self.audio = audio
        self.ttml = ttml
    }

    /// 某一部分取自谁;同一种出现多次时取第一条(引擎按名次写)。
    public func feature(_ kind: Kind) -> Feature? {
        (features ?? []).first { $0.kind == kind }
    }

    /// 弹窗里列的候选:对上的(正文基准在前)排前面,剔除的在后,同组内保持引擎给的次序(就是固定名次)。
    public var orderedCandidates: [Candidate] {
        let all = candidates ?? []
        return all.filter(\.isTextBase) + all.filter { !$0.isTextBase && !$0.isRejected } + all.filter(\.isRejected)
    }

    public var generatedAt: Date? {
        guard let at, !at.isEmpty else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: at) ?? ISO8601DateFormatter().date(from: at)
    }

    /// 从条目里那个字段(JSONSerialization 解出来的字典)解。解不出来返回 nil。
    public static func decode(_ value: Any?) -> LyricsAggregationRecord? {
        guard let dict = value as? [String: Any], let data = SafeSerialization.jsonData(dict) else { return nil }
        return try? JSONDecoder().decode(LyricsAggregationRecord.self, from: data)
    }
}
