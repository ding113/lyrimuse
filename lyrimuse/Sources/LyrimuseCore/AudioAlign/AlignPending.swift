import CryptoKit
import Foundation

/// 音频对齐自己落盘的东西(只有时间数据:毫秒、置信度;不含音频、不含歌词正文):`<数据目录>/lyrimuse-audio-align-state/`。
/// - `pending/<key 哈希>-<模型哈希>.json`:方案二的待交区(`AlignPendingStore`);
/// - `offsets.json`:方案一测出的整体偏移(`AlignOffsetStore`)。
/// 都能重新测出来,丢了不要紧;只有几百 KB,跟着数据目录一起备份(换机器恢复之后,沿用上次的偏移照样能用)。
public enum AlignStateDirectory {
    public static let name = "lyrimuse-audio-align-state"
    public static func root(in dataDir: URL = LyrimusePaths.configDir) -> URL { dataDir.appendingPathComponent(name, isDirectory: true) }

    /// SHA-256 十六进制的前 `n` 位(文件名、记录键用:不把歌名写进文件名)。
    static func hash(_ s: String, _ n: Int) -> String {
        String(SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined().prefix(n))
    }

    /// 原子写:先写同目录的 `.名字.part` 再改名。
    static func atomicWrite(_ data: Data, to url: URL) -> Bool {
        let dir = url.deletingLastPathComponent()
        guard FileIO.createDirectory(dir) else { return false }
        let part = dir.appendingPathComponent(".\(url.lastPathComponent).part")
        guard FileIO.write(data, to: part, options: []) else { return false }
        _ = FileIO.remove(url)
        guard FileIO.move(part, to: url) else {
            _ = FileIO.remove(part)
            return false
        }
        return true
    }
}

/// 方案二的待交区:一首歌分几次播放采到的逐字结果。凑够了(行数覆盖 ≥ 85%)才一次交给引擎——引擎「对过音频的不再收」,
/// 交早了剩下的就永远补不上。认 enrich key + TTML sha256 + 模型 id:TTML 变了、换了模型就作废;30 天没更新也作废。
///
/// 每个对齐单元只存起止和置信度,字不存:交给引擎时按同一份 TTML(sha256 对得上)现拆出来,单元个数对不上的行不交。
public struct AlignPendingRecord: Codable, Equatable, Sendable {
    public struct Line: Codable, Equatable, Sendable {
        public var start: Int
        public var end: Int
        public var conf: Double
        public var voiced: Double
        /// 文本行首 − 音频行首(毫秒):整体偏移的样本,跟用户自己的偏移无关。
        public var off: Int
        /// 每个对齐单元的 [起, 止, 置信度 × 1000]。
        public var syl: [[Int]]
        /// 第几次播放采到的(从 1 数)。
        public var pass: Int

        public init(start: Int, end: Int, conf: Double, voiced: Double, off: Int, syl: [[Int]], pass: Int) {
            self.start = start
            self.end = end
            self.conf = conf
            self.voiced = voiced
            self.off = off
            self.syl = syl
            self.pass = pass
        }
    }

    public var version: Int
    /// enrich key 的哈希(`keyHash`):文件里不写歌名。
    public var key: String
    public var ttmlSHA256: String
    public var model: String
    /// 秒(Unix 时间)。
    public var createdAt: Double
    public var updatedAt: Double
    public var passes: Int
    /// 各次播放估出的整体偏移(文本 − 音频,毫秒),那一次可信的行不到 3 行时为 nil。
    public var passOffsets: [Double?]
    public var players: [String]
    /// 这份 TTML 里要对齐的行数(覆盖率的分母)。
    public var total: Int
    public var lines: [String: Line]

    enum CodingKeys: String, CodingKey {
        case version = "v", key, model, passes, players, total, lines
        case ttmlSHA256 = "ttml_sha256", createdAt = "created_at", updatedAt = "updated_at", passOffsets = "pass_offsets"
    }

    /// `key` 是 enrich key(存的是它的哈希)。
    public init(key: String, ttmlSHA256: String, model: String, createdAt: Double, total: Int) {
        version = 1
        self.key = Self.keyHash(key)
        self.ttmlSHA256 = ttmlSHA256
        self.model = model
        self.createdAt = createdAt
        updatedAt = createdAt
        passes = 0
        passOffsets = []
        players = []
        self.total = total
        lines = [:]
    }

    public static func keyHash(_ key: String) -> String { AlignStateDirectory.hash(key, 32) }
}

/// 待交区的规则(纯函数,selftest 覆盖)。
public enum AlignPending {
    /// 行数覆盖到这么多才交给引擎(原来「第一次完整播放」的覆盖门槛)。
    public static let submitCoverage = 0.85
    public static let maxAge: TimeInterval = 30 * 86400
    /// 两次都对上的同一行,音频行首差的中位数不超过它算同一份录音。
    public static let overlapAgreeMs = 150.0
    /// 没有重叠的行时,两边的整体偏移(文本 − 音频)差不超过它算一致(各自的中位数里还带着文本时间本身的逐行误差)。
    public static let offsetAgreeMs = 300.0
    public static let confident = 0.5
    public static let minConfident = 3

    public enum Verdict: String, Equatable, Sendable {
        /// 没有旧的。
        case first
        /// 跟旧的是同一份录音:并上。
        case consistent
        /// 跟旧的整体偏移对不上(换了版本、换了播放器):丢掉旧的,只留这一遍。
        case inconsistent
        /// 这一遍可信的行太少,判不了:不并,旧的留着。
        case unconfirmed
    }

    /// 一遍的结果,换成跟用户偏移无关的口径。
    public struct Pass: Equatable, Sendable {
        public var lines: [AlignedLine]
        public var checks: [AlignedLine]
        /// 行 key → 文本行首(毫秒,TTML 里写的时间)。
        public var textStarts: [String: Double]
        public var player: String

        public init(lines: [AlignedLine], checks: [AlignedLine] = [], textStarts: [String: Double], player: String) {
            self.lines = lines
            self.checks = checks
            self.textStarts = textStarts
            self.player = player
        }

        private var confidentOffsets: [Double] {
            (lines + checks).compactMap { l in
                guard l.conf >= AlignPending.confident, let t = textStarts[l.key] else { return nil }
                return t - l.startMs
            }
        }

        public var confident: Int { confidentOffsets.count }

        /// 这一遍的整体偏移(文本 − 音频,毫秒):可信的行不到 3 行时为 nil。
        public var offsetMs: Double? {
            let xs = confidentOffsets
            return xs.count >= AlignPending.minConfident ? AlignCaptureTimeline.median(xs) : nil
        }
    }

    public static func line(_ l: AlignedLine, textStartMs: Double, pass: Int) -> AlignPendingRecord.Line {
        AlignPendingRecord.Line(start: Int(l.startMs.rounded()), end: Int(l.endMs.rounded()), conf: round3(l.conf), voiced: round3(l.voiced),
                                off: Int((textStartMs - l.startMs).rounded()),
                                syl: l.atoms.map { [Int($0.startMs.rounded()), Int($0.endMs.rounded()), Int((min(1, max(0, $0.conf)) * 1000).rounded())] },
                                pass: pass)
    }

    private static func round3(_ x: Double) -> Double { (min(1, max(0, x.isFinite ? x : 0)) * 1000).rounded() / 1000 }

    /// 全部可信行的整体偏移(文本 − 音频,毫秒);不到 3 行为 nil。
    public static func consensus(_ r: AlignPendingRecord) -> Double? {
        let xs = r.lines.values.filter { $0.conf >= confident }.map { Double($0.off) }
        return xs.count >= minConfident ? AlignCaptureTimeline.median(xs) : nil
    }

    public static func coverage(_ r: AlignPendingRecord) -> Double {
        r.total > 0 ? min(1, Double(r.lines.count) / Double(r.total)) : 0
    }

    /// TTML、模型对得上,也没过期。
    public static func isValid(_ r: AlignPendingRecord, key: String, ttmlSHA256: String, model: String, now: Date) -> Bool {
        r.version == 1 && r.key == AlignPendingRecord.keyHash(key) && r.model == model && r.ttmlSHA256.lowercased() == ttmlSHA256.lowercased()
            && now.timeIntervalSince1970 - r.updatedAt <= maxAge
    }

    /// 这一遍跟旧的是不是同一份录音。先比两次都对上的行(同一份录音、同一个播放器,音频行首应该在对齐误差之内);
    /// 没有这样的行时比两边的整体偏移。
    public static func verdict(existing: AlignPendingRecord, pass: Pass) -> (verdict: Verdict, deltaMs: Double?) {
        var deltas: [Double] = []
        for l in pass.lines + pass.checks where l.conf >= confident {
            if let old = existing.lines[l.key], old.conf >= confident { deltas.append(l.startMs - Double(old.start)) }
        }
        if deltas.count >= 2 {
            let d = AlignCaptureTimeline.median(deltas)
            return (abs(d) <= overlapAgreeMs ? .consistent : .inconsistent, d)
        }
        guard let mine = pass.offsetMs else { return (.unconfirmed, nil) }
        guard let theirs = consensus(existing) else { return (.inconsistent, nil) }
        let d = mine - theirs
        return (abs(d) <= offsetAgreeMs ? .consistent : .inconsistent, d)
    }

    /// 把一遍并进待交区。一致就并(同一行两次都有时留置信度高的);不一致就丢掉旧的、只留这一遍;判不了就不并。
    public static func merge(existing: AlignPendingRecord?, pass: Pass, key: String, ttmlSHA256: String, model: String, total: Int,
                             now: Date) -> (record: AlignPendingRecord?, verdict: Verdict, deltaMs: Double?) {
        var verdict = Verdict.first
        var delta: Double?
        if let existing {
            (verdict, delta) = self.verdict(existing: existing, pass: pass)
            if verdict == .unconfirmed { return (existing, verdict, delta) }
        }
        let ts = now.timeIntervalSince1970
        var record: AlignPendingRecord
        if verdict == .consistent, let existing {
            // 一致、但这一遍没有新的行(只核对了):旧的原样留着,不算一次。
            guard !pass.lines.isEmpty else { return (existing, verdict, delta) }
            record = existing
        } else {
            guard !pass.lines.isEmpty else { return (nil, verdict, delta) }
            record = AlignPendingRecord(key: key, ttmlSHA256: ttmlSHA256, model: model, createdAt: ts, total: total)
        }
        record.passes += 1
        record.updatedAt = ts
        record.total = total
        record.passOffsets.append(pass.offsetMs.map { $0.rounded() })
        if !pass.player.isEmpty, !record.players.contains(pass.player) { record.players.append(pass.player) }
        for l in pass.lines {
            guard let t = pass.textStarts[l.key] else { continue }
            let new = line(l, textStartMs: t, pass: record.passes)
            if let old = record.lines[l.key], old.conf >= new.conf { continue }
            record.lines[l.key] = new
        }
        return (record, verdict, delta)
    }

    /// 交给引擎的行(按 `inputs` 的次序):单元的字按这份 TTML 现拆,单元个数对不上的行不交。
    public static func contractLines(_ r: AlignPendingRecord, inputs: [AlignLineInput]) -> [AudioAlignmentFile.Line] {
        inputs.compactMap { input in
            guard let l = r.lines[input.key] else { return nil }
            let atoms = input.atoms
            guard !atoms.isEmpty, atoms.count == l.syl.count, l.syl.allSatisfy({ $0.count == 3 }) else { return nil }
            let syl = zip(atoms, l.syl).map { AudioAlignmentFile.Syllable(start: $1[0], end: $1[1], text: $0.text, conf: Double($1[2]) / 1000) }
            return AudioAlignmentFile.Line(key: input.key, start: l.start, end: l.end, syl: syl, conf: l.conf, voiced: l.voiced)
        }
    }
}

/// 待交区的文件:`<数据目录>/lyrimuse-audio-align-state/pending/<sha256(key) 前 24 位>-<sha256(模型) 前 8 位>.json`,原子写。
public final class AlignPendingStore: @unchecked Sendable {
    public let directory: URL
    public static let maxFiles = 400

    public init(directory: URL = AlignStateDirectory.root().appendingPathComponent("pending", isDirectory: true)) {
        self.directory = directory
    }

    public static func fileName(key: String, model: String) -> String { fileName(keyHash: AlignPendingRecord.keyHash(key), model: model) }

    static func fileName(keyHash: String, model: String) -> String {
        "\(keyHash.prefix(24))-\(AlignStateDirectory.hash(model, 8)).json"
    }

    private func url(key: String, model: String) -> URL { directory.appendingPathComponent(Self.fileName(key: key, model: model)) }

    private func decode(_ url: URL) -> AlignPendingRecord? {
        guard let data = FileIO.read(url) else { return nil }
        return try? JSONDecoder().decode(AlignPendingRecord.self, from: data)
    }

    /// 这首、这个模型的待交结果;TTML 变了、过期了、读不出来的当场删掉,返回 nil。
    public func load(key: String, model: String, ttmlSHA256: String, now: Date = Date()) -> AlignPendingRecord? {
        let u = url(key: key, model: model)
        guard FileManager.default.fileExists(atPath: u.path) else { return nil }
        guard let r = decode(u), AlignPending.isValid(r, key: key, ttmlSHA256: ttmlSHA256, model: model, now: now) else {
            _ = FileIO.remove(u)
            return nil
        }
        return r
    }

    /// 这首的待交结果(不管哪个模型、不核 TTML;界面上显示进度用),过期的不算。
    public func records(key: String, now: Date = Date()) -> [AlignPendingRecord] {
        let prefix = String(AlignPendingRecord.keyHash(key).prefix(24)) + "-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }
            .compactMap { decode(directory.appendingPathComponent($0)) }
            .filter { $0.key == AlignPendingRecord.keyHash(key) && now.timeIntervalSince1970 - $0.updatedAt <= AlignPending.maxAge }
    }

    @discardableResult
    public func save(_ r: AlignPendingRecord) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(r) else { return false }
        let ok = AlignStateDirectory.atomicWrite(data, to: directory.appendingPathComponent(Self.fileName(keyHash: r.key, model: r.model)))
        prune()
        return ok
    }

    public func remove(key: String, model: String) {
        _ = FileIO.remove(url(key: key, model: model))
    }

    /// 这首的全部待交结果(各个模型)。
    public func removeAll(key: String) {
        let prefix = String(AlignPendingRecord.keyHash(key).prefix(24)) + "-"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix(prefix) {
            _ = FileIO.remove(directory.appendingPathComponent(name))
        }
    }

    /// 过期的删掉;超过 `maxFiles` 份时按修改时间删最老的。写到一半的 `.part` 也删。
    public func prune(now: Date = Date()) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        var kept: [(URL, Date)] = []
        for name in names {
            let u = directory.appendingPathComponent(name)
            let mtime = (try? fm.attributesOfItem(atPath: u.path)[.modificationDate] as? Date) ?? .distantPast
            if name.hasPrefix(".") {
                if now.timeIntervalSince(mtime) > 3600 { _ = FileIO.remove(u) }
                continue
            }
            guard name.hasSuffix(".json") else { continue }
            if now.timeIntervalSince(mtime) > AlignPending.maxAge {
                _ = FileIO.remove(u)
                continue
            }
            kept.append((u, mtime))
        }
        guard kept.count > Self.maxFiles else { return }
        for (u, _) in kept.sorted(by: { $0.1 < $1.1 }).prefix(kept.count - Self.maxFiles) { _ = FileIO.remove(u) }
    }
}

/// 一遍播放收尾:对齐这一遍采到的(待交区里已经有的行跳过),跟待交区里的比对、并上,凑够了就交,不够就存回待交区。
/// 纯逻辑(不写盘),selftest 用合成的块序列覆盖;App 的工作队列按结局写结果文件或待交区。
public enum AlignFinalizer {
    public enum Outcome: Equatable, Sendable {
        /// 凑够了:交给引擎的行(TTML 次序)、拼了几次播放。
        case submit(lines: [AudioAlignmentFile.Line], passes: Int, coverage: Double)
        /// 还不够:存回待交区。
        case pending(AlignPendingRecord, coverage: Double)
        case skipped(String)
    }

    public struct Report: Equatable, Sendable {
        public var outcome: Outcome
        public var verdict: AlignPending.Verdict
        public var deltaMs: Double?
        /// 这一遍新对上的行数、核对的行数。
        public var aligned: Int
        public var checked: Int
        public var shiftMs: Double
        /// 这一遍采到的覆盖(歌词范围,同一处听两遍只算一次)。
        public var captured: Double
        /// 跟旧的不一致,旧的丢了。
        public var droppedOld: Bool
        /// 凑够之后按全部结果的整体偏移把这一遍重对了一次。
        public var realigned: Bool
    }

    /// `pending` 是已经核过(TTML、模型、没过期)的那份;`player` 是这一遍的播放器 bundle id(只记着,不参与判断)。
    public static func finish(session: AlignSession, pending: AlignPendingRecord?, key: String, ttmlSHA256: String, model: String,
                              player: String, tailFromMs: Double? = nil, now: Date = Date()) -> Report {
        let prior = session.config.priorOffsetMs
        let inputs = session.config.lines
        let total = inputs.filter { !$0.atoms.isEmpty }.count
        let textStarts = Dictionary(inputs.map { ($0.key, $0.priorStartMs + prior) }, uniquingKeysWith: { a, _ in a })
        func report(_ outcome: Outcome, _ verdict: AlignPending.Verdict = .first, delta: Double? = nil, pass: AlignSession.PassResult = .init(),
                    droppedOld: Bool = false, realigned: Bool = false) -> Report {
            Report(outcome: outcome, verdict: verdict, deltaMs: delta, aligned: pass.lines.count, checked: pass.checks.count,
                   shiftMs: pass.shiftMs, captured: session.capturedCoverage(), droppedOld: droppedOld, realigned: realigned)
        }
        guard total > 0 else {
            session.finishCapture()
            return report(.skipped("no-lines"))
        }
        // 先验先按待交区的整体偏移(多次播放估出来的,比这一遍开头几行稳)挪,没有就用这一遍实时估出的。
        let skip = Set(pending?.lines.keys.map { $0 } ?? [])
        let initial = pending.flatMap(AlignPending.consensus).map { $0 - prior } ?? session.realtimeOffsetMs
        var pass = session.alignPass(initialShiftMs: initial, skip: skip, tailFromMs: tailFromMs)
        var p = AlignPending.Pass(lines: pass.lines, checks: pass.checks, textStarts: textStarts, player: player)
        var (record, verdict, delta) = AlignPending.merge(existing: pending, pass: p, key: key, ttmlSHA256: ttmlSHA256, model: model,
                                                           total: total, now: now)
        var droppedOld = false
        if verdict == .inconsistent, pending != nil {
            droppedOld = true
            if !skip.isEmpty {
                // 旧的作废了:这一遍跳过的行也要对(声音还在内存里)。
                pass = session.alignPass(initialShiftMs: session.realtimeOffsetMs, skip: [], tailFromMs: tailFromMs)
                p = AlignPending.Pass(lines: pass.lines, checks: [], textStarts: textStarts, player: player)
                record = AlignPending.merge(existing: nil, pass: p, key: key, ttmlSHA256: ttmlSHA256, model: model, total: total, now: now).record
            }
        }
        guard var r = record, !r.lines.isEmpty else {
            return report(.skipped(pass.coverable.isEmpty ? "nothing-covered" : "nothing-aligned"), verdict, delta: delta, pass: pass,
                          droppedOld: droppedOld)
        }
        var realigned = false
        if AlignPending.coverage(r) >= AlignPending.submitCoverage {
            // 交之前用全部结果再估一次整体偏移;这一遍用的偏移跟它差得多(这一遍只有几行、自己估不准),按它把这一遍重对一次。
            if r.passes > 1, !pass.lines.isEmpty, let all = AlignPending.consensus(r), abs(pass.shiftMs + prior - all) > 150 {
                let others = Set(r.lines.filter { $0.value.pass != r.passes }.map(\.key))
                let again = session.alignPass(initialShiftMs: all - prior, skip: others, spotChecks: 0, tailFromMs: tailFromMs, residual: false)
                if !again.lines.isEmpty {
                    let mine = r.lines.filter { $0.value.pass == r.passes }.map(\.key)
                    for k in mine { r.lines[k] = nil }
                    for l in again.lines {
                        if let t = textStarts[l.key] { r.lines[l.key] = AlignPending.line(l, textStartMs: t, pass: r.passes) }
                    }
                    pass = again
                    realigned = true
                }
            }
            let lines = AlignPending.contractLines(r, inputs: inputs)
            if Double(lines.count) / Double(total) >= AlignPending.submitCoverage {
                return report(.submit(lines: lines, passes: r.passes, coverage: AlignPending.coverage(r)), verdict, delta: delta, pass: pass,
                              droppedOld: droppedOld, realigned: realigned)
            }
        }
        // 还不够。只有这一遍、而且它自己可信的行不到 3 行时不存(判不了下一次是不是同一份录音,存了也并不上)。
        if verdict == .first, p.confident < AlignPending.minConfident {
            return report(.skipped("too-few-confident"), verdict, delta: delta, pass: pass)
        }
        return report(.pending(r, coverage: AlignPending.coverage(r)), verdict, delta: delta, pass: pass, droppedOld: droppedOld,
                      realigned: realigned)
    }
}
