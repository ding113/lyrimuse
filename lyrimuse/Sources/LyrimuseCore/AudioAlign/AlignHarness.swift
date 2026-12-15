import AVFoundation
import Foundation

/// 选哪个 CTC 模型:看文档语言(`xml:lang`),没写就数字符。Dolphin 管中文、粤语、日语、韩语,wav2vec2 只管英语,
/// 别的语言不对齐(返回 nil)。纯函数,selftest 覆盖。
public enum AudioAlignLanguage {
    private static let dolphinTags: Set<String> = ["zh", "yue", "cmn", "ja", "ko", "wuu", "nan", "hak"]
    private static let englishWords: Set<String> = ["the", "you", "i", "me", "my", "and", "to", "a", "in", "it", "is", "love",
                                                    "your", "we", "be", "on", "of", "that", "all", "don't", "oh", "baby", "so", "for"]

    public static func role(language: String?, lines: [String]) -> AudioAlignModelRole? {
        if let tag = language?.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init), !tag.isEmpty {
            if dolphinTags.contains(tag) { return .chinese }
            if tag == "en" { return .english }
            // 声明了别的语言:不猜。
            if tag != "und" && tag != "mul" && tag != "zxx" { return nil }
        }
        var cjk = 0, latin = 0, other = 0
        for line in lines {
            let c = AlignScript.census(line)
            cjk += c.cjk + c.kana + c.hangul
            latin += c.latin
            other += c.other
        }
        let letters = cjk + latin + other
        guard letters > 0 else { return nil }
        if Double(cjk) / Double(letters) >= 0.3 { return .chinese }
        guard Double(latin) / Double(letters) >= 0.7 else { return nil }
        let words = lines.flatMap { $0.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }) }.map(String.init)
        guard !words.isEmpty else { return nil }
        let ascii = Double(words.filter { $0.allSatisfy(\.isASCII) }.count) / Double(words.count)
        let common = Double(words.filter(englishWords.contains).count) / Double(words.count)
        return ascii >= 0.95 && common >= 0.05 ? .english : nil
    }
}

/// 离线把整条管线跑一遍:本地音频文件 + TTML / LRC → 分离 → 分段 CTC 对齐 → 交给引擎的那份 JSON;外加评测模式
/// (按 Python 评测导出的窗口逐个对齐,写跟 `results/raw/*.jsonl` 同格式的预测,用来对照 eval-results.md 的数字)。
/// 不采集、不碰播放器,音频只在内存里。
public enum AudioAlignHarness {
    public struct Report: Codable, Sendable {
        public var model: String
        public var separated: Bool
        public var audioSeconds: Double
        public var separationSeconds: Double
        public var alignSeconds: Double
        public var segments: Int
        public var lines: Int
        public var alignedLines: Int
        public var realtime: Realtime?
        public var file: AudioAlignmentFile

        public struct Realtime: Codable, Sendable {
            public var samples: [Sample]
            public var decision: String
            public var offsetMs: Double?

            public struct Sample: Codable, Sendable {
                public var line: Int
                public var offsetMs: Double
                public var conf: Double
                public var seconds: Double
            }
        }
    }

    public struct Options {
        public var audio: URL
        public var lyrics: URL
        /// 输入已经是分离好的人声(跳过分离)。
        public var vocalsInput = false
        public var modelID: String?
        /// 先验整体平移(毫秒):文本时间 + shift = 先验歌曲时间。
        public var priorShiftMs: Double = 0
        public var realtime = true
        /// `simulate`:只做实时校正(不做整首,跟「计算完整逐字时间」关着时一样)。
        public var realtimeOnly = false
        public var store = AudioAlignModelStore()

        public init(audio: URL, lyrics: URL) {
            self.audio = audio
            self.lyrics = lyrics
        }
    }

    public enum HarnessError: Error, CustomStringConvertible {
        case decode(String), lyrics(String), noModel(String)
        public var description: String {
            switch self {
            case .decode(let s): return "decode: \(s)"
            case .lyrics(let s): return "lyrics: \(s)"
            case .noModel(let s): return "model: \(s)"
            }
        }
    }

    /// 解码音频文件成平面 float32([声道][样本])和采样率。
    public static func decode(_ url: URL) throws -> (channels: [[Float]], sampleRate: Int) {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false) } catch {
            throw HarnessError.decode("\(url.lastPathComponent): \(error)")
        }
        let format = file.processingFormat
        let frames = AVAudioFrameCount(file.length)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw HarnessError.decode("buffer") }
        try file.read(into: buffer)
        let n = Int(buffer.frameLength)
        var channels: [[Float]] = []
        for c in 0..<Int(format.channelCount) {
            channels.append(Array(UnsafeBufferPointer(start: buffer.floatChannelData![c], count: n)))
        }
        return (channels, Int(format.sampleRate))
    }

    /// TTML(歌词舞台的解析器)或 LRC(每行一个音节,行尾 = 下一行起点)→ 要对齐的行(时间是文本时间)。
    public static func loadLines(_ url: URL) throws -> (lines: [AlignLineInput], language: String?, durationMs: Double?) {
        guard let data = FileIO.read(url) else { throw HarnessError.lyrics("unreadable") }
        let ext = url.pathExtension.lowercased()
        if ext == "csv" { return (try loadCSVLines(url), nil, nil) }
        if ext == "ttml" || ext == "xml" {
            let doc: StageDocument
            do { doc = try StageTTMLParser.parse(data: data) } catch { throw HarnessError.lyrics("\(error)") }
            let lines = doc.lines.map { line in
                AlignLineInput(key: line.key, syllables: line.main.map { AlignSyllableText(text: $0.text, spaceAfter: $0.spaceAfter) },
                               priorStartMs: Double(line.mainBeginMs), priorEndMs: Double(line.mainEndMs))
            }
            return (lines, doc.language, doc.durationMs.map(Double.init))
        }
        let text = String(decoding: data, as: UTF8.self)
        let parsed = LRCParser.parse(text)
        var lines: [AlignLineInput] = []
        for (i, l) in parsed.enumerated() {
            let end = i + 1 < parsed.count ? parsed[i + 1].timeMs : l.timeMs + 5000
            lines.append(AlignLineInput(key: "L\(i + 1)", syllables: [AlignSyllableText(text: l.text)],
                                        priorStartMs: Double(l.timeMs), priorEndMs: Double(max(l.timeMs, end))))
        }
        return (lines, nil, nil)
    }

    /// 立体声(或单声道)任意采样率 → 分离 → 16 kHz 单声道人声。
    public static func separate(_ channels: [[Float]], sampleRate: Int, separator: MDXSeparator) throws -> [Float] {
        var stereo = channels.count >= 2 ? Array(channels.prefix(2)) : [channels[0], channels[0]]
        if sampleRate != 44100 { stereo = AAResampler.resample(stereo, from: sampleRate, to: 44100) }
        let vocals = try separator.demix(stereo)
        return toMono16k(vocals, sampleRate: 44100)
    }

    /// 平面多声道 → (L+R)/2 → 16 kHz。
    public static func toMono16k(_ channels: [[Float]], sampleRate: Int) -> [Float] {
        var mono = channels[0]
        if channels.count >= 2 {
            for i in 0..<min(mono.count, channels[1].count) { mono[i] = 0.5 * (channels[0][i] + channels[1][i]) }
        }
        return sampleRate == 16000 ? mono : AAResampler.resample([mono], from: sampleRate, to: 16000)[0]
    }

    public static func run(_ o: Options, log: (String) -> Void) throws -> Report {
        let (lines0, language, durationMs) = try loadLines(o.lyrics)
        let lines = lines0.map { l -> AlignLineInput in
            var x = l
            x.priorStartMs += o.priorShiftMs
            x.priorEndMs += o.priorShiftMs
            return x
        }
        let role = AudioAlignLanguage.role(language: language, lines: lines.map { $0.syllables.map(\.text).joined() })
        guard let modelID = o.modelID ?? role.flatMap({ o.store.installedID(for: $0) }) else {
            throw HarnessError.noModel("no installed model for language \(language ?? "?") (role \(role?.rawValue ?? "none"))")
        }
        log("model \(modelID), lines \(lines.count)")
        let decoded = try decode(o.audio)
        let audioSeconds = Double(decoded.channels[0].count) / Double(decoded.sampleRate)
        var vocals: [Float]
        var sepSeconds = 0.0
        if o.vocalsInput {
            vocals = toMono16k(decoded.channels, sampleRate: decoded.sampleRate)
        } else {
            let mdx = try CoreMLMDXModel(store: o.store)
            guard let separator = MDXSeparator(model: mdx, config: mdx.config, stftWindow: mdx.stftWindow) else {
                throw HarnessError.noModel("separator dsp")
            }
            let t0 = Date()
            vocals = try separate(decoded.channels, sampleRate: decoded.sampleRate, separator: separator)
            sepSeconds = Date().timeIntervalSince(t0)
            log(String(format: "separated %.1fs audio in %.2fs (model %.2fs, dsp %.2fs, %d chunks)", audioSeconds, sepSeconds,
                       separator.modelSeconds, separator.dspSeconds, separator.chunksProcessed))
        }
        let store = AlignVocalStore(capBytes: Int.max)
        store.append(songStartMs: 0, samples: vocals)
        vocals = []
        let ctc = try CoreMLCTCModel(store: o.store, id: modelID)
        let engine = AlignEngine(model: ctc)
        let priors = lines.map { (start: $0.priorStartMs, end: $0.priorEndMs) }
        let segments = AlignSegmentPlanner.plan(priors: priors, durationMs: durationMs ?? audioSeconds * 1000)
        var out: [AudioAlignmentFile.Line] = []
        let t0 = Date()
        for seg in segments {
            let audio = store.audio(fromMs: seg.startMs, toMs: seg.endMs).samples
            do {
                let res = try engine.align(audio: audio, windowStartMs: seg.startMs, lines: seg.lines.map { lines[$0] })
                out += res.compactMap { $0?.contractLine() }
            } catch {
                log("segment \(seg.lines.first ?? 0)-\(seg.lines.last ?? 0) failed: \(error)")
            }
        }
        let alignSeconds = Date().timeIntervalSince(t0)
        var realtime: Report.Realtime?
        if o.realtime {
            var est = AlignOffsetEstimator()
            var samples: [Report.Realtime.Sample] = []
            var i = 0
            var decided: AlignOffsetEstimator.Estimate?
            while i < lines.count && decided == nil {
                defer { i += 1 }
                let (win, target) = AlignSegmentPlanner.realtimeContextWindow(line: i, priors: priors, durationMs: audioSeconds * 1000)
                let audio = store.audio(fromMs: win.startMs, toMs: win.endMs).samples
                let s0 = Date()
                guard let res = try? engine.align(audio: audio, windowStartMs: win.startMs, lines: win.lines.map { lines[$0] }),
                      target < res.count, let line = res[target] else { continue }
                let off = lines[i].priorStartMs - line.startMs
                est.add(.init(line: i, offsetMs: off, conf: line.conf))
                samples.append(.init(line: i, offsetMs: off, conf: line.conf, seconds: Date().timeIntervalSince(s0)))
                if case .apply(let e) = est.decision { decided = e }
            }
            switch est.decision {
            case .apply(let e): realtime = .init(samples: samples, decision: "apply", offsetMs: e.offsetMs)
            case .giveUp(let why): realtime = .init(samples: samples, decision: "give-up:\(why)", offsetMs: nil)
            case .wait: realtime = .init(samples: samples, decision: "wait", offsetMs: nil)
            }
        }
        let sha = FileIO.read(o.lyrics).map(AudioAlignmentFile.sha256Hex) ?? ""
        let file = AudioAlignmentFile(key: o.lyrics.deletingPathExtension().lastPathComponent, ttml: o.lyrics.lastPathComponent,
                                      ttmlSHA256: sha,
                                      alignment: .init(model: [o.vocalsInput ? nil : AudioAlignModelStore.separatorID, modelID]
                                                        .compactMap { $0 }.joined(separator: "+"),
                                                       capturedAt: AudioAlignmentFile.timestamp(Date()), lines: out))
        return Report(model: modelID, separated: !o.vocalsInput, audioSeconds: audioSeconds, separationSeconds: sepSeconds,
                      alignSeconds: alignSeconds, segments: segments.count, lines: lines.count, alignedLines: out.count,
                      realtime: realtime, file: file.rounded())
    }

    // MARK: - 模拟采集

    public struct SimulationReport: Codable, Sendable {
        public var audioSeconds: Double
        public var wallSeconds: Double
        /// 整个进程用掉的 CPU 秒(含 Core ML 的 CPU 线程;GPU / ANE 上的时间不在里面)。
        public var cpuSeconds: Double
        public var cpuPercentOfRealtime: Double
        public var separationSeconds: Double
        public var alignSeconds: Double
        public var finishSeconds: Double
        public var peakStoreBytes: Int
        /// 进程峰值常驻内存(含已加载的模型)。
        public var peakRSSMB: Double
        public var realtimeDecision: String
        public var realtimeOffsetMs: Double?
        public var realtimeLines: [Double]
        /// 每一次显示 / 更新:[歌曲时间秒, 修正毫秒, 是否只凭第一行(1/0), ±300 ms 的概率]。
        public var realtimeEvents: [[Double]] = []
        public var fullSong: String
        public var alignedLines: Int
        public var lines: Int
        public var file: AudioAlignmentFile?
    }

    /// 把一个音频文件当成 tap 采到的声音喂进 `AlignSession`(App 里实际跑的那条路:48 kHz 立体声 10 ms 一块、0.25 s 取一次、
    /// 流式分离、实时窗口单独分离、播完后整首分段对齐)。锚点就是文件时间(可以加 `jitterMs` 的抖动)。
    /// 用来量这条路的 CPU 开销和结果,不需要采集权限。
    public static func simulate(_ o: Options, jitterMs: Double = 0, log: (String) -> Void) throws -> SimulationReport {
        let (lines0, language, durationMs) = try loadLines(o.lyrics)
        let lines = lines0.map { l -> AlignLineInput in
            var x = l
            x.priorStartMs += o.priorShiftMs
            x.priorEndMs += o.priorShiftMs
            return x
        }
        let role = AudioAlignLanguage.role(language: language, lines: lines.map { $0.syllables.map(\.text).joined() })
        guard let modelID = o.modelID ?? role.flatMap({ o.store.installedID(for: $0) }) else {
            throw HarnessError.noModel("no installed model for language \(language ?? "?")")
        }
        let decoded = try decode(o.audio)
        var stereo = decoded.channels.count >= 2 ? Array(decoded.channels.prefix(2)) : [decoded.channels[0], decoded.channels[0]]
        if decoded.sampleRate != 48000 { stereo = AAResampler.resample(stereo, from: decoded.sampleRate, to: 48000) }
        let total = stereo[0].count
        let audioSeconds = Double(total) / 48000
        let mdx = try CoreMLMDXModel(store: o.store)
        let ctc = try CoreMLCTCModel(store: o.store, id: modelID)
        let engine = AlignEngine(model: ctc)
        let session = AlignSession(config: .init(trackKey: "sim", lines: lines, durationMs: durationMs ?? audioSeconds * 1000,
                                                 fullSong: !o.realtimeOnly),
                                   engine: engine) {
            MDXSeparator(model: mdx, config: mdx.config, stftWindow: mdx.stftWindow)
        }
        log("simulate \(modelID): \(String(format: "%.1f", audioSeconds)) s audio, \(lines.count) lines")
        let cpu0 = processCPUSeconds()
        let wall0 = Date()
        var peak = 0
        var pos = 0
        var host: UInt64 = 1_000_000_000
        var rng = SystemRandomNumberGenerator()
        var realtimeDecision = "wait"
        var realtimeMs: Double?
        var realtimeEvents: [[Double]] = []
        while pos < total {
            var blocks: [AlignCaptureRing.Block] = []
            var l: [Float] = [], r: [Float] = []
            var songs: [Double] = []
            for _ in 0..<25 where pos < total {
                let n = min(480, total - pos)
                blocks.append(.init(sampleTime: Double(pos), hostTime: host, frames: n))
                l.append(contentsOf: stereo[0][pos..<(pos + n)])
                r.append(contentsOf: stereo[1][pos..<(pos + n)])
                let jitter = jitterMs > 0 ? Double.random(in: -jitterMs...jitterMs, using: &rng) : 0
                songs.append(Double(pos) / 48 + jitter)
                pos += n
                host += UInt64(Double(n) / 48000 * 1e9)
            }
            var k = 0
            let events = session.ingest(blocks: blocks, planes: [l, r], sampleRate: 48000) { _ in
                defer { k += 1 }
                return .init(songMs: songs[min(k, songs.count - 1)], rate: 1, playing: true)
            }
            for e in events {
                switch e {
                case .realtime(let e):
                    realtimeEvents.append([Double(pos) / 48000, e.offsetMs, e.provisional ? 1 : 0, e.confidence])
                    let at = String(format: "%.1f", Double(pos) / 48000)
                    let text = "apply \(Int(e.offsetMs.rounded())) ms @\(at)s (\(e.lines) lines, spread \(Int(e.spreadMs)) ms, ±\(Int(e.ciMs)) ms, "
                        + "envelope \(e.envelopeAgrees.map { $0 ? "agrees" : "disagrees" } ?? "-"))"
                    realtimeDecision = realtimeMs == nil ? text : realtimeDecision + " · revised: " + text
                    realtimeMs = e.offsetMs
                case let .realtimeSettled(e, revised):
                    let at = String(format: "%.1f", Double(pos) / 48000)
                    realtimeDecision += " · settled @\(at)s \(e.map { "\(Int($0.offsetMs.rounded())) ms (\($0.lines) lines, ±\(Int($0.ciMs)) ms)" } ?? "-") revised \(revised)"
                case .realtimeGaveUp(let why): realtimeDecision = "give-up: \(why)"
                default: break
                }
            }
            peak = max(peak, session.store.bytes)
        }
        let f0 = Date()
        let outcome = session.finishFullSong()
        let finishSeconds = Date().timeIntervalSince(f0)
        let cpu = processCPUSeconds() - cpu0
        let wall = Date().timeIntervalSince(wall0)
        var file: AudioAlignmentFile?
        var aligned = 0
        var fullText = "\(outcome)"
        if case let .aligned(out, coverage) = outcome {
            aligned = out.count
            fullText = String(format: "aligned (coverage %.2f)", coverage)
            let sha = FileIO.read(o.lyrics).map(AudioAlignmentFile.sha256Hex) ?? ""
            file = AudioAlignmentFile(key: o.lyrics.deletingPathExtension().lastPathComponent, ttml: o.lyrics.lastPathComponent,
                                      ttmlSHA256: sha, alignment: .init(model: "\(AudioAlignModelStore.separatorID)+\(modelID)",
                                                                        capturedAt: AudioAlignmentFile.timestamp(Date()),
                                                                        lines: out.map { $0.contractLine() })).rounded()
        }
        let report = SimulationReport(audioSeconds: audioSeconds, wallSeconds: wall, cpuSeconds: cpu,
                                      cpuPercentOfRealtime: cpu / audioSeconds * 100, separationSeconds: session.separationSeconds,
                                      alignSeconds: session.alignSeconds, finishSeconds: finishSeconds, peakStoreBytes: peak,
                                      peakRSSMB: peakRSSMB(), realtimeDecision: realtimeDecision, realtimeOffsetMs: realtimeMs,
                                      realtimeLines: session.realtimeSamples.map(\.offsetMs), realtimeEvents: realtimeEvents, fullSong: fullText,
                                      alignedLines: aligned, lines: lines.count, file: file)
        session.discard()
        return report
    }

    // MARK: - 模拟真实的播放习惯(暂停、跳转、分几次听)

    /// 一次按脚本播放的模拟结果(不含歌词)。
    public struct PlaybackReport: Codable, Sendable {
        public struct Pass: Codable, Sendable {
            public var verdict: String
            public var outcome: String
            public var aligned: Int
            public var checked: Int
            public var captured: Double
            public var seeks: Int
            public var resumes: Int
            public var realtimeOffsetMs: Double?
            public var realtimeDecision: String
            public var droppedOld: Bool
            public var finishSeconds: Double
        }

        public var script: String
        public var playedSeconds: Double
        public var wallSeconds: Double
        public var cpuSeconds: Double
        public var cpuPercentOfRealtime: Double
        public var peakStoreBytes: Int
        public var peakRSSMB: Double
        /// 长暂停放掉模型前后的物理内存(MB),和放掉之后模型对象是不是真的没了。
        public var footprintBeforeSuspendMB: Double?
        public var footprintSuspendedMB: Double?
        public var modelsReleased: Bool?
        public var passes: [Pass]
        public var lines: Int
        public var file: AudioAlignmentFile?
    }

    /// 本进程此刻的物理内存占用(MB,`phys_footprint`,活动监视器「内存」那一栏)。
    public static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// 按脚本把一个音频文件当成 tap 采到的声音喂进 App 那条路(`AlignSession` + `AlignFinalizer`),模拟真实的播放习惯。
    /// 脚本是逗号分开的几步:`play:30`(放 30 s,`play:end` 放到头)、`pause:5`(暂停 5 s,播放器照送全 0)、`pause0:5`(回调停掉)、
    /// `seek:80` / `seek:+20` / `seek:-15`(跳到 80 s / 往前 20 s / 往回 15 s)、`|`(这一遍收尾,下一遍接着从当前位置放,
    /// 待交区在内存里传下去)。跟 App 一样:锚点晚到(跳转 300 ms、暂停 / 继续 150 ms),0.25 s 取一次块,暂停超过 60 s 放掉
    /// 模型(下次放之前重新加载)。不放音频、不采集、不写盘。
    public static func simulatePlayback(_ o: Options, script: String, log: (String) -> Void) throws -> PlaybackReport {
        let (lines0, language, durationMs) = try loadLines(o.lyrics)
        let lines = lines0.map { l -> AlignLineInput in
            var x = l
            x.priorStartMs += o.priorShiftMs
            x.priorEndMs += o.priorShiftMs
            return x
        }
        let role = AudioAlignLanguage.role(language: language, lines: lines.map { $0.syllables.map(\.text).joined() })
        guard let modelID = o.modelID ?? role.flatMap({ o.store.installedID(for: $0) }) else {
            throw HarnessError.noModel("no installed model for language \(language ?? "?")")
        }
        let decoded = try decode(o.audio)
        var stereo = decoded.channels.count >= 2 ? Array(decoded.channels.prefix(2)) : [decoded.channels[0], decoded.channels[0]]
        if decoded.sampleRate != 48000 { stereo = AAResampler.resample(stereo, from: decoded.sampleRate, to: 48000) }
        let total = stereo[0].count
        let songMs = Double(total) / 48
        let duration = durationMs ?? songMs
        var models: (mdx: CoreMLMDXModel, ctc: CoreMLCTCModel)? = (try CoreMLMDXModel(store: o.store), try CoreMLCTCModel(store: o.store, id: modelID))
        func engineAndSeparator() throws -> (AlignEngine, () -> MDXSeparator?) {
            if models == nil { models = (try CoreMLMDXModel(store: o.store), try CoreMLCTCModel(store: o.store, id: modelID)) }
            let m = models!
            return (AlignEngine(model: m.ctc), { MDXSeparator(model: m.mdx, config: m.mdx.config, stftWindow: m.mdx.stftWindow) })
        }
        let modelName = "\(AudioAlignModelStore.separatorID)+\(modelID)"
        let sha = FileIO.read(o.lyrics).map(AudioAlignmentFile.sha256Hex) ?? ""
        let key = o.lyrics.deletingPathExtension().lastPathComponent

        // 播放器 + tap 的状态(跟 selftest 的假播放器同一套口径)。
        var deviceSample = 10_000.0
        var hostNs: UInt64 = 1_000_000_000
        var audioPos = 0.0
        var playing = true
        var zerosWhilePaused = true
        var tapAlive = true
        var reportedPlaying = true
        var anchorPos = 0.0
        var anchorHost = hostNs
        var reports: [(at: UInt64, apply: () -> Void)] = []
        var blocks: [AlignCaptureRing.Block] = []
        var l: [Float] = [], r: [Float] = []
        var ticks = 0
        var played = 0.0
        var peakStore = 0
        var passes: [PlaybackReport.Pass] = []
        var pending: AlignPendingRecord?
        var submitted: AudioAlignmentFile?
        var footprintBefore: Double?, footprintSuspended: Double?, released: Bool?
        var realtimeDecision = "wait"

        func newSession() throws -> AlignSession {
            let (engine, make) = try engineAndSeparator()
            return AlignSession(config: .init(trackKey: "sim", lines: lines, durationMs: duration, fullSong: true), engine: engine,
                                makeSeparator: make)
        }
        var session = try newSession()
        func schedule(_ ms: Double, _ f: @escaping () -> Void) { reports.append((hostNs + UInt64(ms * 1e6), f)) }
        func reanchor() {
            anchorPos = audioPos
            anchorHost = hostNs
        }
        func drain() {
            let playingNow = reportedPlaying, pos = anchorPos, host0 = anchorHost
            let events = session.ingest(blocks: blocks, planes: [l, r], sampleRate: 48000) { host in
                guard playingNow else { return .init(songMs: nil, rate: 0, playing: false) }
                return .init(songMs: max(0, pos + (Double(host) - Double(host0)) / 1e6), rate: 1, playing: true)
            }
            for e in events {
                switch e {
                case .realtime(let e): realtimeDecision = "apply \(Int(e.offsetMs)) ms (\(e.lines) lines, spread \(Int(e.spreadMs)) ms, ±\(Int(e.ciMs)) ms)"
                case let .realtimeSettled(e, revised):
                    realtimeDecision += " · settled \(e.map { "\(Int($0.offsetMs))" } ?? "-") ms revised \(revised)"
                case .realtimeGaveUp(let why): realtimeDecision = "give-up: \(why)"
                default: break
                }
            }
            blocks = []
            l = []
            r = []
            peakStore = max(peakStore, session.store.bytes)
        }
        func tick() {
            let due = reports.filter { $0.at <= hostNs }
            reports.removeAll { $0.at <= hostNs }
            for rep in due { rep.apply() }
            let n = 480
            if tapAlive && (playing || zerosWhilePaused) {
                blocks.append(.init(sampleTime: deviceSample, hostTime: hostNs, frames: n))
                if playing {
                    let a = Int(audioPos * 48)
                    for c in 0..<2 {
                        var x = [Float](repeating: 0, count: n)
                        for j in 0..<n where a + j >= 0 && a + j < total { x[j] = stereo[c][a + j] }
                        if c == 0 { l += x } else { r += x }
                    }
                } else {
                    l += [Float](repeating: 0, count: n)
                    r += [Float](repeating: 0, count: n)
                }
            }
            if playing {
                audioPos += 10
                played += 0.01
            }
            deviceSample += Double(n)
            hostNs += 10_000_000
            ticks += 1
            if ticks % 25 == 0 { drain() }
        }
        func finishPass() {
            drain()
            let f0 = Date()
            let rep = AlignFinalizer.finish(session: session, pending: pending, key: key, ttmlSHA256: sha, model: modelName, player: "sim")
            var outcome = ""
            switch rep.outcome {
            case let .submit(contractLines, n, coverage):
                outcome = String(format: "submit %d lines, %d passes, coverage %.2f", contractLines.count, n, coverage)
                submitted = AudioAlignmentFile(key: key, ttml: o.lyrics.lastPathComponent, ttmlSHA256: sha,
                                               alignment: .init(model: modelName, capturedAt: AudioAlignmentFile.timestamp(Date()),
                                                                lines: contractLines, passes: n)).rounded()
                pending = nil
            case let .pending(record, coverage):
                outcome = String(format: "pending %d lines, coverage %.2f", record.lines.count, coverage)
                pending = record
            case .skipped(let why):
                outcome = "skipped \(why)"
                if rep.droppedOld { pending = nil }
            }
            passes.append(.init(verdict: rep.verdict.rawValue, outcome: outcome, aligned: rep.aligned, checked: rep.checked,
                                captured: (rep.captured * 1000).rounded() / 1000, seeks: session.seeks, resumes: session.resumes,
                                realtimeOffsetMs: session.realtimeOffsetMs, realtimeDecision: realtimeDecision, droppedOld: rep.droppedOld,
                                finishSeconds: Date().timeIntervalSince(f0)))
            log("pass \(passes.count): \(outcome) (verdict \(rep.verdict.rawValue), seeks \(session.seeks), resumes \(session.resumes))")
            session.discard()
            realtimeDecision = "wait"
        }

        let cpu0 = processCPUSeconds()
        let wall0 = Date()
        let steps = script.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        for step in steps {
            if step == "|" {
                finishPass()
                session = try newSession()
                continue
            }
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let value = parts[1]
            switch parts[0] {
            case "play":
                let ms = value == "end" ? max(0, songMs - audioPos) : (Double(value) ?? 0) * 1000
                for _ in 0..<Int((ms / 10).rounded()) where audioPos < songMs { tick() }
            case "pause", "pause0":
                let ms = (Double(value) ?? 0) * 1000
                playing = false
                zerosWhilePaused = parts[0] == "pause"
                schedule(150) { reportedPlaying = false }
                let suspendAfter = AlignPausePolicy.suspendAfter * 1000
                if ms > suspendAfter {
                    // 跟 App 一样:暂停超过 1 分钟放掉模型、拆 tap(人声留着),恢复播放前重新加载。
                    for _ in 0..<Int(suspendAfter / 10) { tick() }
                    drain()
                    footprintBefore = footprintMB()
                    weak var weakCTC: CoreMLCTCModel? = models?.ctc
                    weak var weakMDX: CoreMLMDXModel? = models?.mdx
                    session.suspend()
                    models = nil
                    tapAlive = false
                    released = weakCTC == nil && weakMDX == nil
                    footprintSuspended = footprintMB()
                    let rest = ms - suspendAfter
                    deviceSample += rest * 48 + 7_777_777
                    hostNs += UInt64(rest * 1e6)
                    let (engine, make) = try engineAndSeparator()
                    session.resume(engine: engine, makeSeparator: make)
                    tapAlive = true
                } else {
                    for _ in 0..<Int((ms / 10).rounded()) { tick() }
                }
                playing = true
                schedule(150) {
                    reportedPlaying = true
                    reanchor()
                }
            case "seek":
                var target = audioPos
                if value.hasPrefix("+") || value.hasPrefix("-") { target += (Double(value) ?? 0) * 1000 } else { target = (Double(value) ?? 0) * 1000 }
                audioPos = max(0, min(songMs - 1000, target))
                if playing { schedule(300) { reanchor() } }
            default:
                log("unknown step \(step)")
            }
        }
        finishPass()
        let cpu = processCPUSeconds() - cpu0
        return PlaybackReport(script: script, playedSeconds: played, wallSeconds: Date().timeIntervalSince(wall0), cpuSeconds: cpu,
                              cpuPercentOfRealtime: played > 0 ? cpu / played * 100 : 0, peakStoreBytes: peakStore, peakRSSMB: peakRSSMB(),
                              footprintBeforeSuspendMB: footprintBefore, footprintSuspendedMB: footprintSuspended, modelsReleased: released,
                              passes: passes, lines: lines.count, file: submitted)
    }

    /// 本进程的峰值常驻内存(MB;macOS 的 ru_maxrss 单位是字节)。
    public static func peakRSSMB() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_maxrss) / 1_048_576
    }

    /// 本进程到目前为止用掉的 CPU 秒(用户 + 系统,全部线程)。
    public static func processCPUSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
    }

    // MARK: - 评测模式

    /// 一行一个任务(JSONL):`{"sid", "task", "t0", "t1", "line", "units": [序号], "texts": [单元文字], "audio": "<16 kHz 人声 wav>",
    /// "lang": "en"|"zh", "delta"?, "prior"?}`。输出同 Python `run_aligner.py` 的 raw 格式(`pred` 是绝对秒)。
    /// `separate` 为真时 `audio` 是原混音,先用 Swift 的分离器(每首只分一次)。
    public static func bench(tasks: URL, out: URL, modelID: String, separate: Bool, store: AudioAlignModelStore = AudioAlignModelStore(),
                             log: (String) -> Void) throws {
        guard let text = FileIO.readString(tasks) else { throw HarnessError.lyrics("tasks unreadable") }
        let ctc = try CoreMLCTCModel(store: store, id: modelID)
        let engine = AlignEngine(model: ctc, spellsDigits: false, appliesBias: false)
        var separator: MDXSeparator?
        if separate {
            let mdx = try CoreMLMDXModel(store: store)
            separator = MDXSeparator(model: mdx, config: mdx.config, stftWindow: mdx.stftWindow)
        }
        var cache: (path: String, audio: [Float])?
        var lines: [String] = []
        var tasksDone = 0, failed = 0
        var compute = 0.0, audioTotal = 0.0, sepTotal = 0.0
        var warmed = false
        for row in text.split(separator: "\n") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(row.utf8)) as? [String: Any],
                  let path = obj["audio"] as? String, let t0 = (obj["t0"] as? NSNumber)?.doubleValue,
                  let t1 = (obj["t1"] as? NSNumber)?.doubleValue, let texts = obj["texts"] as? [String] else { continue }
            if cache?.path != path {
                let d = try decode(URL(fileURLWithPath: path))
                if let separator {
                    let s0 = Date()
                    cache = (path, try Self.separate(d.channels, sampleRate: d.sampleRate, separator: separator))
                    sepTotal += Date().timeIntervalSince(s0)
                } else {
                    cache = (path, toMono16k(d.channels, sampleRate: d.sampleRate))
                }
            }
            let audio = cache!.audio
            let a = max(0, min(audio.count, Int(t0 * 16000)))
            let b = max(a, min(audio.count, Int(t1 * 16000)))
            let x = Array(audio[a..<b])
            let script: AlignAtom.Script = (obj["lang"] as? String) == "en" ? .word : .cjk
            if !warmed {
                _ = try? engine.alignUnits(audio: Array(x.prefix(16000 * 8)), units: Array(texts.prefix(3)), script: script)
                warmed = true
            }
            var record = obj
            record.removeValue(forKey: "texts")
            record.removeValue(forKey: "audio")
            record.removeValue(forKey: "lang")
            let s = Date()
            do {
                let pred = try engine.alignUnitsScored(audio: x, units: texts, script: script)
                record["pred"] = pred.map { p -> Any in
                    guard let p else { return NSNull() }
                    return [((p.start + t0) * 1000).rounded() / 1000, ((p.end + t0) * 1000).rounded() / 1000]
                }
                record["score"] = pred.map { p -> Any in p.map { ($0.score * 10000).rounded() / 10000 } ?? NSNull() }
                record["err"] = NSNull()
            } catch {
                record["pred"] = NSNull()
                record["err"] = "\(error)"
                failed += 1
            }
            let secs = Date().timeIntervalSince(s)
            record["secs"] = (secs * 10000).rounded() / 10000
            compute += secs
            audioTotal += t1 - t0
            tasksDone += 1
            if let data = SafeSerialization.jsonData(record, options: [.sortedKeys]) {
                lines.append(String(decoding: data, as: UTF8.self))
            }
        }
        _ = FileIO.write(Data((lines.joined(separator: "\n") + "\n").utf8), to: out)
        log(String(format: "bench %@: tasks=%d fail=%d audio=%.0fs compute=%.1fs rtf=%.4f sep=%.1fs forward=%.1fs calls=%d",
                   modelID, tasksDone, failed, audioTotal, compute, compute / max(audioTotal, 1e-9), sepTotal,
                   ctc.forwardSeconds, ctc.forwardCalls))
    }
}
