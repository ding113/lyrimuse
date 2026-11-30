import CryptoKit
import Foundation

/// App → 引擎的音频对齐结果(一首歌一次播放一个文件):`<数据目录>/lyrimuse-audio-alignment/<uuid>.json`。
///
///     {"version":1, "key":"<enrich key>", "ttml":"<对齐用的那份 TTML 的相对路径>", "ttml_sha256":"<hex>",
///      "alignment": {"model":"<模型 id>", "captured_at":"RFC3339", "passes":<拼了几次播放,可选>,
///                    "lines":[{"key":"L1","start":ms,"end":ms,"conf":0..1,"voiced":0..1,
///                              "syl":[{"start":ms,"end":ms,"text":"…","conf":0..1}]}]}}
///
/// `alignment` 逐字段就是引擎的 `lyricsagg.AudioAlignment`。引擎核对 `ttml_sha256`(TTML 变了就不认)、按
/// 02-implementation-plan.md §0 仲裁、改写缓存和 TTML,结论写进 `lyrics_aggregation.audio`。时间都是歌曲时间轴上的毫秒
/// (采集时刻经锚点换算成播放位置,见 `AlignCaptureTimeline`)。
///
/// 写法:先写同目录的 `.<uuid>.json.part`,写完改名(rename 是原子的)—— 引擎只认不以点开头、以 `.json` 结尾的文件。
public struct AudioAlignmentFile: Codable, Equatable, Sendable {
    public struct Syllable: Codable, Equatable, Sendable {
        public var start: Int
        public var end: Int
        public var text: String
        public var conf: Double

        public init(start: Int, end: Int, text: String, conf: Double) {
            self.start = start
            self.end = end
            self.text = text
            self.conf = conf
        }
    }

    public struct Line: Codable, Equatable, Sendable {
        public var key: String
        public var start: Int
        public var end: Int
        public var syl: [Syllable]
        public var conf: Double
        public var voiced: Double

        public init(key: String, start: Int, end: Int, syl: [Syllable], conf: Double, voiced: Double) {
            self.key = key
            self.start = start
            self.end = end
            self.syl = syl
            self.conf = conf
            self.voiced = voiced
        }
    }

    public struct Alignment: Codable, Equatable, Sendable {
        public var model: String
        public var capturedAt: String
        public var lines: [Line]
        /// 这份结果拼了几次播放(可选字段,缺省按 1 算;引擎记进日志和 `lyrics_aggregation.audio.passes`)。
        public var passes: Int?

        enum CodingKeys: String, CodingKey {
            case model, lines, passes
            case capturedAt = "captured_at"
        }

        public init(model: String, capturedAt: String, lines: [Line], passes: Int? = nil) {
            self.model = model
            self.capturedAt = capturedAt
            self.lines = lines
            self.passes = passes
        }
    }

    public var version: Int
    public var key: String
    public var ttml: String
    public var ttmlSHA256: String
    public var alignment: Alignment

    enum CodingKeys: String, CodingKey {
        case version, key, ttml, alignment
        case ttmlSHA256 = "ttml_sha256"
    }

    public init(key: String, ttml: String, ttmlSHA256: String, alignment: Alignment, version: Int = 1) {
        self.version = version
        self.key = key
        self.ttml = ttml
        self.ttmlSHA256 = ttmlSHA256
        self.alignment = alignment
    }

    public static let directoryName = "lyrimuse-audio-alignment"

    public static func directory(in dataDir: URL) -> URL { dataDir.appendingPathComponent(directoryName, isDirectory: true) }

    /// SHA-256 的小写十六进制。
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// RFC 3339(秒精度,UTC)。
    public static func timestamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f.string(from: date)
    }

    /// 置信度、人声占比留 3 位小数,时间取整毫秒,够用且文件小。
    public func rounded() -> AudioAlignmentFile {
        func r(_ x: Double) -> Double { (min(1, max(0, x.isFinite ? x : 0)) * 1000).rounded() / 1000 }
        var copy = self
        copy.alignment.lines = alignment.lines.map { line in
            var l = line
            l.conf = r(line.conf)
            l.voiced = r(line.voiced)
            l.syl = line.syl.map { s in
                var t = s
                t.conf = r(s.conf)
                return t
            }
            return l
        }
        return copy
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(rounded())
    }

    /// 写进 `<dataDir>/lyrimuse-audio-alignment/<uuid>.json`(先写 `.part` 再改名)。返回最终文件;失败返回 nil。
    @discardableResult
    public func write(toDataDir dataDir: URL, id: UUID = UUID()) -> URL? {
        let dir = Self.directory(in: dataDir)
        guard FileIO.createDirectory(dir), let data = try? encoded() else { return nil }
        let name = id.uuidString.lowercased()
        let part = dir.appendingPathComponent(".\(name).json.part")
        let final = dir.appendingPathComponent("\(name).json")
        guard FileIO.write(data, to: part, options: []) else { return nil }
        guard FileIO.move(part, to: final) else {
            _ = FileIO.remove(part)
            return nil
        }
        return final
    }
}
