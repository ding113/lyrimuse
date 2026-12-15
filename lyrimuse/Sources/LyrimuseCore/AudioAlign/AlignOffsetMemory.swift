import Foundation

/// 方案一(开头几句)测出的整体偏移,按曲目记下来,下一次播放开播就用上,不等 15–20 s。只存时间数据。
///
/// - **存什么**:文本 − 音频(毫秒,正 = 歌词比声音晚),跟用户自己的偏移无关。实时估计的先验是「文本 − 此刻的歌词偏移」
///   (10-audio-alignment.md §5「一处真源」),估出来的会话修正 C = 先验 − 音频,所以文本 − 音频 = C + 那一刻的歌词偏移;
///   下次用的时候 C' = 存的值 − 下次那一刻的歌词偏移。用户之后改了全局 / 播放器 / 单曲偏移,算出来的 C' 跟重新测一遍一样。
/// - **认什么**:曲目(聚合过的用 enrich key,没聚合的用播放器报的身份)+ 歌词版本(聚合 TTML 的 sha256;没有 TTML、只有
///   LRC / YRC 行时用行时间签名,见 `timingVersion`)。歌词换了就不直接套用,重新测;引擎换上对过音频的 TTML 时这条作废。
/// - **按播放器分开**:同一首歌在不同播放器里母版可能不同(前奏长度不一样),播放器报的位置口径也不一样。有这个播放器自己测的
///   就用它,没有才退回别的播放器测的(之后这个播放器自己测出来,按一致 / 不一致照常处理)。
public struct AlignOffsetRecord: Codable, Equatable, Sendable {
    public struct Measurement: Codable, Equatable, Sendable {
        /// 文本 − 音频(毫秒):最近几次测得值的中位数。
        public var offsetMs: Double
        /// 最近几次测得的值(新的在后)。
        public var history: [Double]
        /// 测得之后又有几次播放测出了一致的值。
        public var confirmations: Int
        /// 最近一次测得的时刻(Unix 秒)。
        public var measuredAt: Double
        public var lines: Int
        public var spreadMs: Double

        enum CodingKeys: String, CodingKey {
            case history, confirmations, lines
            case offsetMs = "offset_ms", measuredAt = "measured_at", spreadMs = "spread_ms"
        }
    }

    /// 歌词版本(`AlignOffsetMemory.lyricsVersion`)。
    public var lyrics: String
    /// 播放器 bundle id → 那个播放器里测得的。
    public var players: [String: Measurement]
    public var updatedAt: Double

    enum CodingKeys: String, CodingKey {
        case lyrics, players
        case updatedAt = "updated_at"
    }
}

/// 存取规则(纯函数,selftest 覆盖)。
public enum AlignOffsetMemory {
    /// 这次测出的跟存的差不超过它算一致(三行一致那套判据下,估计误差在几十毫秒)。
    public static let agreeMs = 100.0
    public static let historyLimit = 5
    /// 跟实时校正同一个门槛:|修正| 小于它不施加。
    public static let minApplyMs = 30.0

    public struct Lookup: Equatable, Sendable {
        /// 文本 − 音频(毫秒)。
        public var offsetMs: Double
        public var player: String
        /// 是这个播放器自己测的(不是退回别的播放器测的)。
        public var ownPlayer: Bool
        public var confirmations: Int
        public var measuredAt: Double
    }

    public enum Decision: Equatable, Sendable {
        /// 这次跟存的一致:显示不动,记录多一次确认。
        case confirm
        /// 没存过,或者不一致:按这次的(重新)校正、记下。
        case replace
    }

    /// 歌词版本。聚合过的条目用聚合 TTML 的 sha256(引擎改写了 TTML 就重新测);只有 LRC / YRC 行、没有 TTML 的条目
    /// 用行时间签名(`timingVersion`)。
    public static func lyricsVersion(ttmlSHA256: String?, lineStartsMs: [Int]) -> String {
        if let sha = ttmlSHA256, !sha.isEmpty { return "ttml:" + sha.lowercased() }
        return timingVersion(lineStartsMs)
    }

    /// 行时间签名:各行起点(文本时间,毫秒,用户偏移之前)的哈希。存的「文本 − 音频」只跟各行时间有关:引擎只改了字
    /// (繁简、标点、译文)时照样能用;行时间变了(换了更好的一版、并过音频)就不认,重新测。
    public static func timingVersion(_ lineStartsMs: [Int]) -> String {
        "lines:" + AlignStateDirectory.hash(lineStartsMs.map { String($0) }.joined(separator: ","), 32)
    }

    /// 这个播放器自己的,没有就退回别的播放器最近测的那一份;歌词版本对不上为 nil。
    public static func lookup(_ r: AlignOffsetRecord?, lyrics: String, player: String) -> Lookup? {
        guard let r, r.lyrics == lyrics else { return nil }
        if let m = r.players[player] {
            return Lookup(offsetMs: m.offsetMs, player: player, ownPlayer: true, confirmations: m.confirmations, measuredAt: m.measuredAt)
        }
        guard let best = r.players.max(by: { ($0.value.measuredAt, $0.key) < ($1.value.measuredAt, $1.key) }) else { return nil }
        let m = best.value
        return Lookup(offsetMs: m.offsetMs, player: best.key, ownPlayer: false, confirmations: m.confirmations, measuredAt: m.measuredAt)
    }

    /// 要施加的会话修正(毫秒,加到歌词时间轴上,歌词比人声晚时为正)= 文本 − 音频 − 此刻的歌词偏移(不含音频对齐自己的修正)。
    public static func correction(textOffsetMs: Double, priorOffsetMs: Double) -> Double { textOffsetMs - priorOffsetMs }

    /// 实时估出的会话修正(先验 − 音频)→ 跟用户偏移无关的文本 − 音频。
    public static func textOffset(correctionMs: Double, priorOffsetMs: Double) -> Double { correctionMs + priorOffsetMs }

    /// 这次实时估计给出了结论(三行一致那套判据):跟存的比。
    public static func decide(stored: Lookup?, measuredTextOffsetMs: Double) -> Decision {
        guard let stored else { return .replace }
        return abs(measuredTextOffsetMs - stored.offsetMs) <= agreeMs ? .confirm : .replace
    }

    /// 记下这次测得的。一致:这个播放器的那份多一个样本(取最近几次的中位数)、确认次数加一;不一致或没有:这个播放器的那份换成这次的。
    /// 歌词版本变了时整条重来(别的播放器测的也是对着旧歌词的)。
    public static func recording(_ r: AlignOffsetRecord?, lyrics: String, player: String, measuredTextOffsetMs x: Double, lines: Int,
                                 spreadMs: Double, decision: Decision, now: Date) -> AlignOffsetRecord {
        let ts = now.timeIntervalSince1970
        var record = r.flatMap { $0.lyrics == lyrics ? $0 : nil } ?? AlignOffsetRecord(lyrics: lyrics, players: [:], updatedAt: ts)
        var m: AlignOffsetRecord.Measurement
        if decision == .confirm, var own = record.players[player] {
            own.history = Array((own.history + [x]).suffix(historyLimit))
            own.offsetMs = AlignCaptureTimeline.median(own.history)
            own.confirmations += 1
            m = own
        } else {
            m = AlignOffsetRecord.Measurement(offsetMs: x, history: [x], confirmations: decision == .confirm ? 1 : 0, measuredAt: ts,
                                              lines: lines, spreadMs: spreadMs)
        }
        m.measuredAt = ts
        m.lines = lines
        m.spreadMs = spreadMs
        m.offsetMs = m.offsetMs.rounded()
        record.players[player] = m
        record.updatedAt = ts
        return record
    }

    /// 渐进校正收工时的结论比刚记下时更准:把这个播放器最近那一次的值换成它(不多算一次确认)。没有这一次的记录时为 nil。
    public static func refining(_ r: AlignOffsetRecord?, lyrics: String, player: String, measuredTextOffsetMs x: Double, lines: Int,
                                spreadMs: Double, now: Date) -> AlignOffsetRecord? {
        guard var record = r, record.lyrics == lyrics, var m = record.players[player], !m.history.isEmpty else { return nil }
        let ts = now.timeIntervalSince1970
        m.history[m.history.count - 1] = x
        m.offsetMs = AlignCaptureTimeline.median(m.history).rounded()
        m.lines = lines
        m.spreadMs = spreadMs
        m.measuredAt = ts
        record.players[player] = m
        record.updatedAt = ts
        return record
    }
}

/// `<数据目录>/lyrimuse-audio-align-state/offsets.json`:`{"v":1,"tracks":{"<sha256(曲目) 前 32 位>": AlignOffsetRecord}}`。
/// 整份读进内存(最多几千条、几百 KB),改了在后台整份原子写。线程安全。
public final class AlignOffsetStore: @unchecked Sendable {
    public let url: URL
    public static let maxTracks = 3000
    private let lock = NSLock()
    private var cache: [String: AlignOffsetRecord]?
    private let synchronous: Bool
    private let queue = DispatchQueue(label: "audio-align.offsets", qos: .utility)
    private var writeScheduled = false

    private struct File: Codable {
        var v = 1
        var tracks: [String: AlignOffsetRecord]
    }

    /// `synchronous` 为真时改了立刻写(selftest 用)。
    public init(url: URL = AlignStateDirectory.root().appendingPathComponent("offsets.json"), synchronous: Bool = false) {
        self.url = url
        self.synchronous = synchronous
    }

    /// 曲目:聚合过的用 enrich key(歌词管理按它找),没有就用播放器报的身份。
    public static func trackID(entryKey: String?, identityKey: String) -> String {
        if let entryKey, !entryKey.isEmpty { return "e:" + entryKey }
        return "i:" + identityKey
    }

    static func hashKey(_ track: String) -> String { AlignStateDirectory.hash(track, 32) }

    private func loadLocked() -> [String: AlignOffsetRecord] {
        if let cache { return cache }
        let loaded = FileIO.read(url).flatMap { try? JSONDecoder().decode(File.self, from: $0) }?.tracks ?? [:]
        cache = loaded
        return loaded
    }

    /// 在后台先读进来(启动时调,之后在主线程查不碰盘)。
    public func preload() {
        queue.async { [self] in
            lock.lock()
            _ = loadLocked()
            lock.unlock()
        }
    }

    public func record(track: String) -> AlignOffsetRecord? {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()[Self.hashKey(track)]
    }

    /// 换掉(nil = 删掉)这一首的记录。
    public func set(_ r: AlignOffsetRecord?, track: String) {
        lock.lock()
        var all = loadLocked()
        all[Self.hashKey(track)] = r
        if all.count > Self.maxTracks {
            for k in all.sorted(by: { $0.value.updatedAt < $1.value.updatedAt }).prefix(all.count - Self.maxTracks).map(\.key) {
                all[k] = nil
            }
        }
        cache = all
        lock.unlock()
        scheduleWrite()
    }

    private func scheduleWrite() {
        if synchronous {
            writeNow()
            return
        }
        lock.lock()
        let already = writeScheduled
        writeScheduled = true
        lock.unlock()
        guard !already else { return }
        queue.asyncAfter(deadline: .now() + 1) { [self] in
            lock.lock()
            writeScheduled = false
            lock.unlock()
            writeNow()
        }
    }

    private func writeNow() {
        lock.lock()
        let snapshot = cache ?? [:]
        lock.unlock()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(File(tracks: snapshot)) else { return }
        _ = AlignStateDirectory.atomicWrite(data, to: url)
    }
}
