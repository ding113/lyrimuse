import Foundation
import LyrimuseCore

// 音频对齐方案二在真实播放习惯下的行为:中途暂停(播放器照送全 0 / 回调停掉)、长暂停放掉模型、往前跳、往回跳、连续拖动、
// 暂停中跳转、两次各听一半拼起来交、TTML 变了作废、整体偏移对不上丢掉旧的;方案一测出的偏移按曲目记下来、下次沿用。
// 全部是合成数据:24 个「字」各是一个频率的短音,假 CTC 模型按频率认字(没有歌词正文、不放任何音频)。
// 播放器模型照着 App 的口径:锚点晚到(跳转 300 ms、暂停 / 继续 150 ms),工作队列每 0.25 s 取一次块、按取的那一刻的锚点外推。

/// 12 行、每行两个字的「歌」:文本时间 3000 + 4000·i ms,真实起音早 600 ms(另一个母版再整体挪 `audioShiftMs`)。
private struct SyntheticSong {
    static let chars = Array("一二三四五六七八九十甲乙丙丁戊己庚辛壬癸子丑寅卯").map(String.init)
    static let frequencies = (0..<chars.count).map { 500.0 + 150.0 * Double($0) }
    static let textLateMs = 600.0
    static let lineCount = 12
    let audioShiftMs: Double
    let durationMs = 51000.0
    let audio: [Float]

    init(audioShiftMs: Double = 0) {
        self.audioShiftMs = audioShiftMs
        let rate = 48000.0
        let total = Int(durationMs / 1000 * rate)
        // 底下一直有一层很轻的伴奏(60 Hz,−54 dBFS):真的歌里行与行之间不会是数字静音,全 0 只出现在暂停时的空缓冲里。
        var song = (0..<total).map { Float(0.002 * sin(2 * Double.pi * 60 * Double($0) / rate)) }
        for i in 0..<Self.lineCount {
            for k in 0..<2 {
                let onset = Self.onsetMs(i, shift: audioShiftMs) + 500 * Double(k)
                let f = Self.frequencies[2 * i + k]
                let a = Int(onset / 1000 * rate), n = Int(0.15 * rate)
                for j in 0..<n where a + j < total { song[a + j] += Float(0.4 * sin(2 * Double.pi * f * Double(j) / rate)) }
            }
        }
        audio = song
    }

    static func onsetMs(_ i: Int, shift: Double = 0) -> Double { 3000 + 4000 * Double(i) - textLateMs + shift }

    static var lines: [AlignLineInput] {
        (0..<lineCount).map { i in
            let start = 3000 + 4000 * Double(i)
            return AlignLineInput(key: "L\(i + 1)", syllables: [AlignSyllableText(text: chars[2 * i] + chars[2 * i + 1])],
                                  priorStartMs: start, priorEndMs: start + 1200)
        }
    }

    static var vocabulary: CTCVocabulary { CTCVocabulary(tokens: ["<blank>", "<unk>"] + chars, blank: 0, wordDelimiter: nil, style: .pieces) }
}

/// 假播放器 + 假 tap:10 ms 一块,设备时钟一直走;App 知道的(在不在播、锚点)按延迟生效,工作队列每 25 块取一次。
private final class SyntheticPlayer {
    let song: SyntheticSong
    let session: AlignSession
    private(set) var events: [AlignSession.Event] = []
    private var deviceSample = 10_000.0
    private var hostNs: UInt64 = 1_000_000_000
    /// 真实在放的位置(毫秒)、在不在出声。
    private(set) var audioPos = 0.0
    private var playing = true
    private var zerosWhilePaused = true
    private var tapAlive = true
    // App 这一刻知道的。
    private var reportedPlaying = true
    private var anchorPos = 0.0
    private var anchorHost: UInt64 = 1_000_000_000
    private var reports: [(at: UInt64, apply: (SyntheticPlayer) -> Void)] = []
    private var blocks: [AlignCaptureRing.Block] = []
    private var plane: [Float] = []
    private var ticks = 0

    init(song: SyntheticSong, session: AlignSession, startMs: Double = 0) {
        self.song = song
        self.session = session
        audioPos = startMs
        anchorPos = startMs
    }

    private func schedule(afterMs: Double, _ f: @escaping (SyntheticPlayer) -> Void) {
        reports.append((hostNs + UInt64(afterMs * 1e6), f))
    }

    /// 锚点换成「此刻真实的位置」(播放器报的位置本身是准的,只是晚到)。
    private func reanchor() {
        anchorPos = audioPos
        anchorHost = hostNs
    }

    private func tick() {
        let due = reports.filter { $0.at <= hostNs }
        reports.removeAll { $0.at <= hostNs }
        for r in due { r.apply(self) }
        let n = 480
        if tapAlive {
            if playing {
                let a = Int(audioPos * 48)
                var x = [Float](repeating: 0, count: n)
                for j in 0..<n where a + j >= 0 && a + j < song.audio.count { x[j] = song.audio[a + j] }
                blocks.append(.init(sampleTime: deviceSample, hostTime: hostNs, frames: n))
                plane += x
                audioPos += 10
            } else if zerosWhilePaused {
                blocks.append(.init(sampleTime: deviceSample, hostTime: hostNs, frames: n))
                plane += [Float](repeating: 0, count: n)
            }
        } else if playing {
            audioPos += 10
        }
        deviceSample += Double(n)
        hostNs += 10_000_000
        ticks += 1
        if ticks % 25 == 0 { drain() }
    }

    private func drain() {
        let playingNow = reportedPlaying, pos = anchorPos, host0 = anchorHost
        let evs = session.ingest(blocks: blocks, planes: [plane, plane], sampleRate: 48000) { host in
            guard playingNow else { return .init(songMs: nil, rate: 0, playing: false) }
            return .init(songMs: max(0, pos + (Double(host) - Double(host0)) / 1e6), rate: 1, playing: true)
        }
        events += evs
        blocks = []
        plane = []
    }

    func play(_ ms: Double) {
        for _ in 0..<Int((ms / 10).rounded()) { tick() }
    }

    /// 播放中拖到 `toMs`:声音马上跳过去,锚点 `latencyMs` 之后才跟上。
    func seek(to toMs: Double, latencyMs: Double = 300) {
        audioPos = toMs
        schedule(afterMs: latencyMs) { $0.reanchor() }
    }

    /// 暂停 `ms`:`zeros` 为真时播放器照送全 0 的缓冲,否则回调停掉。`seekTo` 给了时暂停中拖进度条。
    func pause(_ ms: Double, zeros: Bool = true, latencyMs: Double = 150, seekTo: Double? = nil) {
        playing = false
        zerosWhilePaused = zeros
        schedule(afterMs: latencyMs) { $0.reportedPlaying = false }
        if let seekTo { schedule(afterMs: min(ms / 2, 1000)) { $0.audioPos = seekTo } }
        play(ms)
        resume(latencyMs: latencyMs)
    }

    private func resume(latencyMs: Double) {
        playing = true
        schedule(afterMs: latencyMs) { p in
            p.reportedPlaying = true
            p.reanchor()
        }
    }

    /// 长暂停:先照送 `suspendAfterMs` 的全 0,再像 App 一样放掉模型、拆 tap;恢复时重建 tap(采样时刻换了基数)、重新给模型。
    func longPause(_ ms: Double, suspendAfterMs: Double = 60000, models: () -> (AlignEngine, () -> MDXSeparator?), whileSuspended: () -> Void) {
        playing = false
        zerosWhilePaused = true
        schedule(afterMs: 150) { $0.reportedPlaying = false }
        play(suspendAfterMs)
        drain()
        session.suspend()
        tapAlive = false
        whileSuspended()
        let rest = max(0, ms - suspendAfterMs)
        deviceSample += rest * 48
        hostNs += UInt64(rest * 1e6)
        deviceSample += 7_777_777
        tapAlive = true
        let (engine, make) = models()
        session.resume(engine: engine, makeSeparator: make)
        resume(latencyMs: 150)
    }

    func finish() {
        drain()
    }
}

private func makeEngine() -> AlignEngine {
    AlignEngine(model: ToneCTCModel(vocabulary: SyntheticSong.vocabulary, frequencies: SyntheticSong.frequencies), appliesBias: false)
}

private func makeSession(fullSong: Bool = true, priorOffsetMs: Double = 0) -> AlignSession {
    let lines = SyntheticSong.lines.map { l -> AlignLineInput in
        var x = l
        x.priorStartMs -= priorOffsetMs
        x.priorEndMs -= priorOffsetMs
        return x
    }
    return AlignSession(config: .init(trackKey: "t", lines: lines, durationMs: 51000, fullSong: fullSong, priorOffsetMs: priorOffsetMs),
                        engine: makeEngine()) { MDXSeparator(model: IdentityMDXModel()) }
}

/// 交给引擎 / 进待交区的各行起点离真实起音最远差多少(毫秒)。
private func worstError(_ starts: [String: Double], shift: Double = 0) -> Double {
    starts.map { key, start in
        guard let i = Int(key.dropFirst()) else { return 1e9 }
        return abs(start - SyntheticSong.onsetMs(i - 1, shift: shift))
    }.max() ?? 1e9
}

private func starts(_ outcome: AlignFinalizer.Outcome) -> [String: Double] {
    switch outcome {
    case let .submit(lines, _, _): return Dictionary(lines.map { ($0.key, Double($0.start)) }, uniquingKeysWith: { a, _ in a })
    case let .pending(r, _): return r.lines.mapValues { Double($0.start) }
    case .skipped: return [:]
    }
}

private let sha = String(repeating: "ab", count: 32)

private func finish(_ session: AlignSession, pending: AlignPendingRecord? = nil) -> AlignFinalizer.Report {
    AlignFinalizer.finish(session: session, pending: pending, key: "artist|title", ttmlSHA256: sha, model: "sep+ctc", player: "com.example.player")
}

@MainActor
func checkAudioAlignPlayback() {
    func describe(_ o: AlignFinalizer.Outcome) -> String {
        switch o {
        case let .submit(lines, passes, c): return "submit(\(lines.count) lines, \(passes) passes, \(c))"
        case let .pending(r, c): return "pending(\(r.lines.count) lines, \(c))"
        case .skipped(let why): return "skipped(\(why))"
        }
    }

    // ---- 连续一遍:交 12 行 ----
    do {
        let song = SyntheticSong()
        let p = SyntheticPlayer(song: song, session: makeSession())
        p.play(51000)
        p.finish()
        let r = finish(p.session)
        if case let .submit(lines, passes, _) = r.outcome {
            expectEqual([lines.count, passes], [12, 1], "音频对齐 播放: 连续放完一遍,12 行一次交,拼了 1 次播放")
            expectEqual(worstError(starts(r.outcome)) < 80, true, "音频对齐 播放: 连续一遍的各行起点在真实起音 ±80 ms 内")
        } else {
            expectEqual(describe(r.outcome), "submit", "音频对齐 播放: 连续放完一遍就交")
        }
    }

    // ---- 中途暂停 5 s(照送全 0 / 回调停掉):接着采,同一串 ----
    for zeros in [true, false] {
        let song = SyntheticSong()
        let p = SyntheticPlayer(song: song, session: makeSession())
        p.play(13500)
        p.pause(5000, zeros: zeros)
        p.play(37500)
        p.finish()
        let label = zeros ? "照送全 0" : "回调停掉"
        expectEqual([p.session.seeks, p.session.resumes], [0, 1], "音频对齐 播放: 暂停 5 s(\(label))后接着放算「接着」,不算跳转")
        expectEqual(p.session.realtimeOffsetMs.map { abs($0 - 600) < 60 }, true, "音频对齐 播放: 暂停(\(label))不打断实时校正,估出 ≈ 600 ms")
        let r = finish(p.session)
        if case let .submit(lines, _, _) = r.outcome {
            expectEqual(lines.count, 12, "音频对齐 播放: 暂停(\(label))前后两段拼成一串,跨在暂停处的那一行也对上了")
            expectEqual(worstError(starts(r.outcome)) < 80, true, "音频对齐 播放: 暂停(\(label))后各行起点仍在 ±80 ms 内")
        } else {
            expectEqual(describe(r.outcome), "submit", "音频对齐 播放: 暂停 5 s(\(label))之后照样交整首")
        }
        if zeros {
            expectEqual(p.session.silentPlayingFrames < 48000, true,
                        "音频对齐 播放: 暂停时的全 0 缓冲在 App 知道暂停之后不算「播放中全 0」(没授权的判据不被它触发)")
        }
    }

    // ---- 暂停 5 min:60 s 后放掉模型,恢复时重新加载、开新的一段 ----
    do {
        let song = SyntheticSong()
        weak var ctcRef: ToneCTCModel?
        weak var mdxRef: IdentityMDXModel?
        let session: AlignSession = {
            let ctc = ToneCTCModel(vocabulary: SyntheticSong.vocabulary, frequencies: SyntheticSong.frequencies)
            let mdx = IdentityMDXModel()
            ctcRef = ctc
            mdxRef = mdx
            return AlignSession(config: .init(trackKey: "t", lines: SyntheticSong.lines, durationMs: 51000, fullSong: true),
                                engine: AlignEngine(model: ctc, appliesBias: false)) { MDXSeparator(model: mdx) }
        }()
        let p = SyntheticPlayer(song: song, session: session)
        p.play(13500)
        var releasedWhileSuspended = false
        var bytesKept = 0
        p.longPause(300_000, models: { (makeEngine(), { MDXSeparator(model: IdentityMDXModel()) }) }, whileSuspended: {
            releasedWhileSuspended = ctcRef == nil && mdxRef == nil && session.suspended
            bytesKept = session.store.bytes
        })
        p.play(37500)
        p.finish()
        expectEqual(releasedWhileSuspended, true, "音频对齐 播放: 暂停超过 1 分钟放掉分离器和 CTC 模型(没有别的引用,内存真的回来)")
        expectEqual(bytesKept > 300_000, true, "音频对齐 播放: 放掉模型时已经采到的人声留着(暂停前 13 s)")
        expectEqual(session.suspended, false, "音频对齐 播放: 恢复播放时重新拿到模型")
        let r = finish(session)
        if case let .submit(lines, _, _) = r.outcome {
            expectEqual(lines.count, 12, "音频对齐 播放: 暂停 5 min、中间放掉过模型,整首照样凑齐")
            expectEqual(worstError(starts(r.outcome)) < 80, true, "音频对齐 播放: 长暂停前后各行起点在 ±80 ms 内")
        } else {
            expectEqual(describe(r.outcome), "submit", "音频对齐 播放: 长暂停之后照样交整首")
        }
    }

    // ---- 往前跳(19 s → 31 s):跳过的几行这一遍没有,进待交区;下一遍补听那一段,凑齐了一次交 ----
    var skippedPending: AlignPendingRecord?
    do {
        let p = SyntheticPlayer(song: SyntheticSong(), session: makeSession())
        p.play(19000)
        p.seek(to: 31000)
        p.play(20000)
        p.finish()
        expectEqual(p.session.seeks, 1, "音频对齐 播放: 往前跳算一次跳转")
        let r = finish(p.session)
        if case let .pending(record, coverage) = r.outcome {
            skippedPending = record
            let keys = Set(record.lines.keys)
            expectEqual(coverage > 0.5 && coverage < 0.85, true, "音频对齐 播放: 跳过一段之后覆盖不到 85%,不交,进待交区")
            expectEqual(keys.isDisjoint(with: ["L5", "L6", "L7"]), true, "音频对齐 播放: 跳过的那几行这一遍没有结果")
            expectEqual(keys.contains("L4") && keys.contains("L9"), true, "音频对齐 播放: 跳转两边完整覆盖到的行照样对齐")
            expectEqual(worstError(starts(r.outcome)) < 80, true,
                        "音频对齐 播放: 跳转边上(锚点晚到 300 ms)的行没有对到另一处的声音上(±80 ms)")
            expectEqual(record.lines.values.allSatisfy { $0.syl.count == 2 && $0.syl.allSatisfy { $0.count == 3 } }, true,
                        "音频对齐 播放: 待交区只存每个单元的起止和置信度")
        } else {
            expectEqual(describe(r.outcome), "pending", "音频对齐 播放: 往前跳过一段,这一遍进待交区")
        }
    }
    do {
        // 第二遍:从 15 s 放到 34 s,正好补上跳过的那段。
        let p = SyntheticPlayer(song: SyntheticSong(), session: makeSession(), startMs: 15000)
        p.play(19000)
        p.finish()
        let r = finish(p.session, pending: skippedPending)
        if case let .submit(lines, passes, coverage) = r.outcome {
            expectEqual([lines.count, passes], [12, 2], "音频对齐 播放: 两次各听一部分,凑齐 12 行一次交,记「拼了 2 次播放」")
            expectEqual(coverage >= 0.99, true, "音频对齐 播放: 拼起来的覆盖是 100%")
            expectEqual(r.verdict, .consistent, "音频对齐 播放: 同一份录音的两次,整体偏移一致")
            expectEqual(worstError(starts(r.outcome)) < 80, true, "音频对齐 播放: 拼起来的各行起点在 ±80 ms 内")
            expectEqual(lines.map(\.key), (1...12).map { "L\($0)" }, "音频对齐 播放: 交给引擎的行按 TTML 次序")
            expectEqual(lines.allSatisfy { $0.syl.map(\.text).joined().count == 2 }, true, "音频对齐 播放: 单元的字按同一份 TTML 现拆回来")
        } else {
            expectEqual(describe(r.outcome), "submit", "音频对齐 播放: 下一遍补上跳过的部分就交")
        }
        expectEqual(r.aligned <= 8, true, "音频对齐 播放: 第二遍只补没覆盖的行(待交区里有的不再对,只抽查)")
    }

    // ---- 往回跳(30 s → 12 s):听了两遍的部分挑一份,不重复 ----
    do {
        let p = SyntheticPlayer(song: SyntheticSong(), session: makeSession())
        p.play(30000)
        p.seek(to: 12000)
        p.play(39000)
        p.finish()
        expectEqual(p.session.seeks, 1, "音频对齐 播放: 往回跳算一次跳转")
        let r = finish(p.session)
        let captured = p.session.capturedCoverage()
        expectEqual(captured > 0.97 && captured <= 1, true,
                    "音频对齐 播放: 覆盖按采到的歌曲时间的并集算(听两遍的部分只算一次,\(Int(captured * 1000)) ‰)")
        if case let .submit(lines, _, _) = r.outcome {
            expectEqual(Set(lines.map(\.key)).count == lines.count && lines.count == 12, true, "音频对齐 播放: 往回跳之后 12 行各交一份")
            expectEqual(worstError(starts(r.outcome)) < 80, true, "音频对齐 播放: 往回跳之后各行起点在 ±80 ms 内(没把两遍拼在一窗里)")
        } else {
            expectEqual(describe(r.outcome), "submit", "音频对齐 播放: 往回跳之后照样交整首")
        }
    }

    // ---- 连续拖动:一处只停零点几秒的碎段不分离、不存 ----
    do {
        let p = SyntheticPlayer(song: SyntheticSong(), session: makeSession())
        p.play(16000)
        for target in [20000.0, 25000, 30000, 35000, 40000, 22000] {
            p.seek(to: target)
            p.play(600)
        }
        p.seek(to: 24000)
        p.play(27000)
        p.finish()
        expectEqual(p.session.seeks >= 5, true, "音频对齐 播放: 连续拖动产生一串跳转")
        expectEqual(p.session.store.runs.count, 2, "音频对齐 播放: 拖动时的碎段(< 4 s)不分离、不存,只留拖动前后两段")
        let r = finish(p.session)
        let got = starts(r.outcome)
        expectEqual(got.count >= 7 && worstError(got) < 80, true, "音频对齐 播放: 拖动前后完整覆盖到的行照样对齐(±80 ms)")
    }

    // ---- 暂停中跳转:接着放的地方不是暂停的地方,算跳转,实时校正从新位置重估 ----
    do {
        let p = SyntheticPlayer(song: SyntheticSong(), session: makeSession())
        p.play(14000)
        p.pause(3000, seekTo: 26000)
        p.play(25000)
        p.finish()
        expectEqual([p.session.seeks, p.session.resumes], [1, 0], "音频对齐 播放: 暂停中拖了进度条,继续播放时算跳转")
        let lines = Set(p.session.realtimeSamples.map(\.line))
        expectEqual(!lines.isEmpty && lines.allSatisfy { $0 >= 6 }, true, "音频对齐 播放: 暂停中跳转之后,实时校正用新位置之后的行重估")
        expectEqual(p.session.realtimeOffsetMs.map { abs($0 - 600) < 60 }, true, "音频对齐 播放: 暂停 + 跳转之后实时校正仍是 ≈ 600 ms")
        let r = finish(p.session)
        let got = starts(r.outcome)
        expectEqual(got.keys.contains("L3") && got.keys.contains("L8") && worstError(got) < 80, true,
                    "音频对齐 播放: 暂停中跳转两边完整覆盖到的行都对上(±80 ms)")
    }

    // ---- 另一个母版(整体晚 700 ms)的一遍:跟待交区的对不上,丢掉旧的 ----
    do {
        let first = SyntheticPlayer(song: SyntheticSong(), session: makeSession())
        first.play(26000)
        first.finish()
        let r1 = finish(first.session)
        guard case let .pending(old, _) = r1.outcome else {
            expectEqual(describe(r1.outcome), "pending", "音频对齐 播放: 只听了前一半,进待交区")
            return
        }
        let other = SyntheticPlayer(song: SyntheticSong(audioShiftMs: 700), session: makeSession(), startMs: 20000)
        other.play(31000)
        other.finish()
        let r2 = finish(other.session, pending: old)
        expectEqual([r2.verdict == .inconsistent, r2.droppedOld], [true, true], "音频对齐 播放: 整体偏移差 700 ms(版本或播放器不同)判不一致,丢掉旧的")
        if case let .pending(record, _) = r2.outcome {
            expectEqual(record.lines.values.allSatisfy { $0.pass == 1 } && record.passes == 1, true, "音频对齐 播放: 丢掉旧的之后只留这一遍")
            expectEqual(worstError(starts(r2.outcome), shift: 700) < 80, true, "音频对齐 播放: 留下的是新母版的时间(±80 ms)")
            expectEqual(record.lines.keys.contains("L6"), true, "音频对齐 播放: 旧的作废后,这一遍原本跳过的行也重新对上")
        } else {
            expectEqual(describe(r2.outcome), "pending", "音频对齐 播放: 丢掉旧的之后这一遍单独进待交区")
        }
    }

    // ---- 关掉「计算完整逐字时间」:只做开头几句,出结论后不要更多声音,也不存人声 ----
    do {
        let p = SyntheticPlayer(song: SyntheticSong(), session: makeSession(fullSong: false))
        // 第一行(先验 3 s、声音 2.4 s 起)是干净的:这一行唱完 + 2.5 s 的窗口一到齐就先出一个结果。
        p.play(8000)
        let early = p.events.compactMap { e -> AlignOffsetEstimator.Estimate? in if case .realtime(let x) = e { return x } else { return nil } }
        expectEqual(early.first.map { $0.provisional && abs($0.offsetMs - 600) < 60 }, true,
                    "音频对齐 渐进校正: 第一行干净、有把握时,开唱后几秒就先出一个结果(≈ 600 ms)")
        expectEqual(p.session.wantsMoreAudio, true, "音频对齐 渐进校正: 先出的结果之后接着看后面的行,采集不停")
        p.play(30000)
        p.finish()
        expectEqual(p.session.realtimeOffsetMs.map { abs($0 - 600) < 60 }, true, "音频对齐 开关: 关掉整首时实时校正照常")
        let settled = p.events.compactMap { e -> AlignOffsetEstimator.Estimate? in
            if case .realtimeSettled(let x?, _) = e { return x } else { return nil }
        }
        expectEqual(settled.first.map { abs($0.offsetMs - 600) < 60 && $0.lines >= 5 && $0.confidence >= 0.95 }, true,
                    "音频对齐 渐进校正: 后验收窄、连续几行不再变就收工")
        expectEqual([p.session.store.bytes, p.session.wantsMoreAudio ? 1 : 0, p.session.realtimeDone ? 1 : 0], [0, 0, 1],
                    "音频对齐 开关: 关掉整首时不分离、不存人声,稳定之后采集就停")
    }

    // ---- 暂停 / 停播时怎么办 ----
    do {
        typealias P = AlignPausePolicy
        expectEqual(P.action(pausedFor: 3, positionMs: 49500, durationMs: 51000, lastLineEndMs: 48200, suspended: false), .finalize("ended"),
                    "音频对齐 收尾: 放到头、播放器停在这首(位置贴着曲长)就收尾,不等换歌")
        expectEqual(P.action(pausedFor: 6, positionMs: 49300, durationMs: 60000, lastLineEndMs: 48200, suspended: false),
                    .finalize("after-last-line"), "音频对齐 收尾: 最后一行唱完、停了几秒就收尾")
        expectEqual(P.action(pausedFor: 61, positionMs: 40000, durationMs: 60000, lastLineEndMs: 58000, suspended: false),
                    .finalize("paused-near-end"), "音频对齐 收尾: 快放完时停下超过 1 分钟就收尾")
        expectEqual(P.action(pausedFor: 30, positionMs: 20000, durationMs: 60000, lastLineEndMs: 58000, suspended: false), .none,
                    "音频对齐 收尾: 中途暂停 30 s 什么都不做(接着采)")
        expectEqual(P.action(pausedFor: 61, positionMs: 20000, durationMs: 60000, lastLineEndMs: 58000, suspended: false), .suspend,
                    "音频对齐 收尾: 中途暂停超过 1 分钟放掉模型")
        expectEqual(P.action(pausedFor: 90, positionMs: 20000, durationMs: 60000, lastLineEndMs: 58000, suspended: true), .none,
                    "音频对齐 收尾: 放掉过就不再放")
        expectEqual(P.action(pausedFor: 1201, positionMs: 20000, durationMs: 60000, lastLineEndMs: 58000, suspended: true),
                    .finalize("long-pause"), "音频对齐 收尾: 暂停超过 20 分钟这一遍收尾(覆盖不够就进待交区),人声不再留")
    }
}

@MainActor
func checkAudioAlignMemory() {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("aa-memory-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmp) }

    // ---- 待交区:按 key + TTML sha256 + 模型认,TTML 变了作废,过期作废 ----
    do {
        let store = AlignPendingStore(directory: tmp.appendingPathComponent("pending"))
        var r = AlignPendingRecord(key: "artist|title", ttmlSHA256: sha, model: "sep+ctc", createdAt: Date().timeIntervalSince1970, total: 12)
        r.passes = 1
        r.lines["L1"] = .init(start: 2400, end: 3600, conf: 0.9, voiced: 0.8, off: 600, syl: [[2400, 2900, 950], [2900, 3600, 940]], pass: 1)
        expectEqual(store.save(r), true, "音频对齐 待交区: 原子写")
        expectEqual(store.load(key: "artist|title", model: "sep+ctc", ttmlSHA256: sha)?.lines.count, 1, "音频对齐 待交区: 读回来")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: store.directory.path)) ?? []
        expectEqual(names.count == 1 && !names[0].contains("artist") && !names[0].hasPrefix("."), true,
                    "音频对齐 待交区: 文件名是哈希(不含歌名),没有留下 .part")
        let raw = names.first.flatMap { FileIO.read(store.directory.appendingPathComponent($0)) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        expectEqual(raw.contains("\"text\""), false, "音频对齐 待交区: 只存时间数据,不存歌词正文")
        expectEqual(store.load(key: "artist|title", model: "sep+ctc", ttmlSHA256: String(repeating: "cd", count: 32)) == nil, true,
                    "音频对齐 待交区: TTML 的 sha256 变了就作废")
        expectEqual(store.records(key: "artist|title").isEmpty, true, "音频对齐 待交区: 作废的当场删掉")
        r.updatedAt -= AlignPending.maxAge + 60
        store.save(r)
        expectEqual(store.load(key: "artist|title", model: "sep+ctc", ttmlSHA256: sha) == nil, true, "音频对齐 待交区: 30 天没更新就过期")
        store.save(AlignPendingRecord(key: "artist|title", ttmlSHA256: sha, model: "other", createdAt: Date().timeIntervalSince1970, total: 12))
        store.removeAll(key: "artist|title")
        expectEqual(store.records(key: "artist|title").isEmpty, true, "音频对齐 待交区: 「清除这首的记录」删掉各个模型的")
    }

    // ---- 合并规则 ----
    do {
        func aligned(_ key: String, _ start: Double, conf: Double = 0.9) -> AlignedLine {
            AlignedLine(key: key, atoms: [AlignedAtom(text: "x", startMs: start, endMs: start + 400, conf: conf, interpolated: false)],
                        conf: conf, voiced: 0.9, meanPosterior: conf)
        }
        let text = Dictionary(uniqueKeysWithValues: (1...12).map { ("L\($0)", 3000 + 4000 * Double($0 - 1)) })
        let first = AlignPending.Pass(lines: (1...6).map { aligned("L\($0)", text["L\($0)"]! - 600) }, textStarts: text, player: "a")
        let (r1, v1, _) = AlignPending.merge(existing: nil, pass: first, key: "k", ttmlSHA256: sha, model: "m", total: 12, now: Date())
        expectEqual([v1 == .first ? 1 : 0, r1?.lines.count ?? 0], [1, 6], "音频对齐 合并: 第一遍直接成一份")
        let same = AlignPending.Pass(lines: (7...12).map { aligned("L\($0)", text["L\($0)"]! - 650) }, textStarts: text, player: "a")
        let (r2, v2, _) = AlignPending.merge(existing: r1, pass: same, key: "k", ttmlSHA256: sha, model: "m", total: 12, now: Date())
        expectEqual([v2 == .consistent ? 1 : 0, r2?.lines.count ?? 0, r2?.passes ?? 0], [1, 12, 2],
                    "音频对齐 合并: 没有重叠的行时比整体偏移(差 50 ms),一致就并上")
        let shifted = AlignPending.Pass(lines: [aligned("L2", text["L2"]! - 600 + 400), aligned("L3", text["L3"]! - 600 + 420)],
                                        textStarts: text, player: "b")
        expectEqual(AlignPending.verdict(existing: r1!, pass: shifted).verdict, .inconsistent,
                    "音频对齐 合并: 两次都对上的行音频起点差 400 ms(另一个母版)判不一致")
        let few = AlignPending.Pass(lines: [aligned("L9", text["L9"]! - 600)], textStarts: text, player: "a")
        expectEqual(AlignPending.merge(existing: r1, pass: few, key: "k", ttmlSHA256: sha, model: "m", total: 12, now: Date()).verdict,
                    .unconfirmed, "音频对齐 合并: 这一遍可信的行不到 3 行、又没有重叠,判不了就不并")
        let better = AlignPending.Pass(lines: [aligned("L2", text["L2"]! - 610, conf: 0.99), aligned("L3", text["L3"]! - 590, conf: 0.2)],
                                       checks: [aligned("L4", text["L4"]! - 600)], textStarts: text, player: "a")
        let (r3, _, _) = AlignPending.merge(existing: r1, pass: better, key: "k", ttmlSHA256: sha, model: "m", total: 12, now: Date())
        expectEqual([r3?.lines["L2"]?.conf == 0.99 ? 1 : 0, r3?.lines["L3"]?.conf == 0.9 ? 1 : 0], [1, 1],
                    "音频对齐 合并: 同一行两次都有时留置信度高的那份")
    }

    // ---- 方案一测出的偏移:存取、失效、一致 / 不一致、用户改了偏移之后仍然对 ----
    do {
        let url = tmp.appendingPathComponent("offsets.json")
        let store = AlignOffsetStore(url: url, synchronous: true)
        let track = AlignOffsetStore.trackID(entryKey: "artist|title|album", identityKey: "t|a|b")
        let lyricsA = AlignOffsetMemory.lyricsVersion(ttmlSHA256: sha, lineStartsMs: [3000, 7000])
        let lyricsB = AlignOffsetMemory.lyricsVersion(ttmlSHA256: String(repeating: "cd", count: 32), lineStartsMs: [3000, 7000])
        expectEqual(lyricsA != lyricsB, true, "音频对齐 偏移记录: 聚合过的条目按 TTML 的 sha256 认歌词版本(引擎改写了 TTML 就是新的一版)")
        expectEqual(AlignOffsetMemory.lyricsVersion(ttmlSHA256: nil, lineStartsMs: [1000, 5000]) !=
                    AlignOffsetMemory.lyricsVersion(ttmlSHA256: nil, lineStartsMs: [1200, 5000]), true,
                    "音频对齐 偏移记录: 只有 LRC / YRC 行时按行时间签名认歌词版本,哪一行起点变了就是新的一版")
        expectEqual(AlignOffsetMemory.lyricsVersion(ttmlSHA256: "", lineStartsMs: [1000, 5000]),
                    AlignOffsetMemory.timingVersion([1000, 5000]),
                    "音频对齐 偏移记录: 行时间签名只看各行起点(只改了字、译文的同一版照样认得)")
        // 第一次:此刻歌词偏移(全局 + 播放器 + 单曲)= +200 ms,实时估出会话修正 +320 ms → 文本比声音晚 520 ms。
        let measured = AlignOffsetMemory.textOffset(correctionMs: 320, priorOffsetMs: 200)
        expectEqual(measured, 520, "音频对齐 偏移记录: 存跟用户偏移无关的「文本 − 音频」= 会话修正 + 当时的歌词偏移")
        let d0 = AlignOffsetMemory.decide(stored: nil, measuredTextOffsetMs: measured)
        store.set(AlignOffsetMemory.recording(nil, lyrics: lyricsA, player: "com.apple.Music", measuredTextOffsetMs: measured, lines: 4,
                                              spreadMs: 120, decision: d0, now: Date()), track: track)
        let reread = AlignOffsetStore(url: url)
        let found = AlignOffsetMemory.lookup(reread.record(track: track), lyrics: lyricsA, player: "com.apple.Music")
        expectEqual(found?.offsetMs, 520, "音频对齐 偏移记录: 写盘后重新读回来(重启以后也在)")
        // 用户之后把单曲偏移从 0 调到 +150:歌词偏移变成 +350。沿用时的修正 = 520 − 350 = 170,总共挪 350 + 170 = 520,跟重新测一样。
        let next = AlignOffsetMemory.correction(textOffsetMs: found?.offsetMs ?? 0, priorOffsetMs: 350)
        expectEqual([next, 350 + next], [170, 520], "音频对齐 偏移记录: 用户改了自己的偏移之后,沿用的修正 = 存的值 − 新的歌词偏移,跟重新测一遍一样")
        let raw = FileIO.read(url).map { String(decoding: $0, as: UTF8.self) } ?? ""
        expectEqual(raw.contains("artist") || raw.contains("title"), false, "音频对齐 偏移记录: 文件里的曲目是哈希,不写歌名")
        expectEqual(AlignOffsetMemory.lookup(reread.record(track: track), lyrics: lyricsB, player: "com.apple.Music") == nil, true,
                    "音频对齐 偏移记录: 歌词换了(TTML sha256 变了)就不再直接套用")
        let fallback = AlignOffsetMemory.lookup(reread.record(track: track), lyrics: lyricsA, player: "com.spotify.client")
        expectEqual([fallback?.ownPlayer == false ? 1 : 0, Int(fallback?.offsetMs ?? 0)], [1, 520],
                    "音频对齐 偏移记录: 这个播放器还没测过时退回别的播放器测的")
        // 下一次播放测出的跟存的比。
        expectEqual(AlignOffsetMemory.decide(stored: found, measuredTextOffsetMs: 580), .confirm, "音频对齐 偏移记录: 差 60 ms 算一致:显示不动")
        expectEqual(AlignOffsetMemory.decide(stored: found, measuredTextOffsetMs: 900), .replace, "音频对齐 偏移记录: 差 380 ms 不一致:按新值重新校正")
        let confirmed = AlignOffsetMemory.recording(reread.record(track: track), lyrics: lyricsA, player: "com.apple.Music",
                                                    measuredTextOffsetMs: 580, lines: 3, spreadMs: 80, decision: .confirm, now: Date())
        expectEqual([confirmed.players["com.apple.Music"]?.confirmations ?? 0, Int(confirmed.players["com.apple.Music"]?.offsetMs ?? 0)],
                    [1, 550], "音频对齐 偏移记录: 一致时只更新记录(确认次数 + 1,取最近几次的中位数)")
        let replaced = AlignOffsetMemory.recording(confirmed, lyrics: lyricsA, player: "com.apple.Music", measuredTextOffsetMs: 900, lines: 3,
                                                   spreadMs: 90, decision: .replace, now: Date())
        expectEqual([replaced.players["com.apple.Music"]?.confirmations ?? -1, Int(replaced.players["com.apple.Music"]?.offsetMs ?? 0)],
                    [0, 900], "音频对齐 偏移记录: 不一致时记下新值、重新数")
        let otherPlayer = AlignOffsetMemory.recording(confirmed, lyrics: lyricsA, player: "com.spotify.client", measuredTextOffsetMs: 300,
                                                      lines: 3, spreadMs: 90, decision: .replace, now: Date())
        expectEqual(otherPlayer.players.count, 2, "音频对齐 偏移记录: 不同播放器各存各的(母版前奏长度可能不一样)")
        let relyrics = AlignOffsetMemory.recording(confirmed, lyrics: lyricsB, player: "com.apple.Music", measuredTextOffsetMs: 100, lines: 3,
                                                   spreadMs: 90, decision: .replace, now: Date())
        expectEqual([relyrics.players.count, relyrics.lyrics == lyricsB ? 1 : 0], [1, 1], "音频对齐 偏移记录: 歌词换了之后整条重来")
        store.set(nil, track: track)
        expectEqual(AlignOffsetStore(url: url).record(track: track) == nil, true, "音频对齐 偏移记录: 引擎换上对过音频的 TTML / 清除记录时删掉这条")
    }

    // ---- 设置:「计算完整逐字时间」默认关 ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let settings = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/Settings/AppSettings.swift"), encoding: .utf8)) ?? ""
        expectEqual(settings.contains("static let defaultAudioAlignmentFullSong = false"), true,
                    "音频对齐 开关: 「计算完整逐字时间」默认关(新装、老用户一样,这是新键)")
    }
}
