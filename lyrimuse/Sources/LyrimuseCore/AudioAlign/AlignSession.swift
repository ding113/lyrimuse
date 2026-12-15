import Accelerate
import Foundation

/// 一首歌一次播放的对齐流程(工作队列上用,不碰 Core Audio):采集环形缓冲取出来的块 → 时间轴(歌曲时间、跳转、暂停)→
/// 重采样到 44.1 kHz → 分离 → 16 kHz 人声缓存;同时跑决策 ① 的实时偏移估计,收尾时跑决策 ② 的逐字对齐。
///
/// - **实时(决策 ①)**:从开播处(或跳转处)起逐行开窗口 [行首先验 − 2.5 s, +7.5 s],上一行离得近时把上一行也带进来做上下文
///   (`AlignSegmentPlanner.realtimeContextWindow`)。窗口里的原始音频一到齐就单独分离这一窗(不等流式分离那 6 s 的延迟)、
///   CTC 对齐、取这一行的行首,按这一类行实测的可信度加进逐行更新的后验(`AlignOffsetPosterior`);分离出来的人声电平同时
///   攒成包络,跟歌词各行比一次整体平移(`AlignEnvelopeFit`),也加进后验。渐进校正:第一行干净、有把握时单凭它先出一个结果,
///   之后每一行后验够集中就更新,收窄、稳定了就收工;窗口终点收到「这一行唱完 + 余量」。歌词用完还没有结果才放弃。
///   `AlignOffsetEstimator`(一致的一簇)只给日志和记录提供行数、跨度。暂停后接着放不重来(跨在暂停处的那一窗跳过);
///   跳转后从跳转处重新估。
/// - **整首(决策 ②)**:`fullSong` 为真时边播边做流式分离,存 16 kHz 人声。一首歌可以分好几段采(暂停、跳转、拖进度条):
///   - 每段一个分离器,分离器的上下文不跨不连续处;
///   - 暂停后接着放的几段在歌曲时间上首尾相接,算一串(chain),对齐窗口可以跨在两段的接缝上;跳转的不行;
///   - 一串加起来不到 `minChainMs` 的不分离、不存(拖进度条时的碎段);
///   - 播放中跳转时,锚点总是晚到一点:被截断那一段的结尾、新一段的开头各让出一截不用。
///   收尾时(`alignPass`)按 ≤ 25 s 的段对齐:每段挑一串能覆盖整个窗口的(同一处听了两遍时挑覆盖最全、最长的那一串),
///   没有一串能覆盖整段时按行拆开,各行在能覆盖它的那一串上对。跳过的行(待交区里已经有的)不再对,只抽两段核对。
/// - 音频只在内存里,用完即清(`discard`)。
public final class AlignSession {
    public struct Config: Sendable {
        public var trackKey: String
        /// 要对齐的行;先验是歌曲时间(文本时间按此刻的歌词偏移换算过,不含音频对齐自己的修正)。
        public var lines: [AlignLineInput]
        public var durationMs: Double?
        public var fullSong: Bool
        /// AutoMix / 交叉淡入:新歌开头还混着上一首的那一段(歌曲时间),不拿来对齐。
        public var excluded: ClosedRange<Double>?
        /// 渐进校正(27-realtime-offset-consensus.md §12):后验落在峰值 ±300 ms 里的概率 ≥ 它才显示 / 更新。
        public var realtimeShowP300 = 0.95
        /// 跟正在显示的值差不到它不更新(太小的变化不值得动)。
        public var realtimeMinStepMs = 50.0
        /// 第一行是「干净」的(窗口里没有别的歌声)、模型有把握时单独先出一个结果。
        public var realtimeFirstLine = true
        /// 稳定:后验落在峰值 ±100 ms 里的概率 ≥ `realtimeSettleP100`、有效行 ≥ `realtimeSettleLines`、
        /// 连续 `realtimeStableLines` 行没再更新,就收工(不再采)。
        public var realtimeSettleP100 = 0.95
        public var realtimeSettleLines = 5
        public var realtimeStableLines = 3
        /// 记下来的偏移换算成的这一次修正(先验 − 音频):当后验的先验,开播就已经显示着它。
        public var storedCorrectionMs: Double?
        /// 先验 = 文本时间 − `priorOffsetMs`(开播那一刻的歌词偏移,不含音频对齐自己的修正)。整体偏移换成跟用户偏移
        /// 无关的「文本 − 音频」时把它加回去。
        public var priorOffsetMs: Double = 0
        /// 一串接得上的采集加起来短于它就不分离、不存(拖进度条时一处只停一两秒的碎段)。
        public var minChainMs: Double = 4000
        /// 播放中跳转:锚点晚到(轮询最慢 2 s 一次),被截断那一段的最后这么多已经是跳转之后的声音、却按跳转之前的位置记了时间。
        public var seekTailGuardMs: Double = 2000
        /// 同上,新一段开头这么多可能还是跳转之前的声音(一次取 0.25 s 的块,按新锚点往回推了时间)。
        public var seekHeadGuardMs: Double = 500
        /// 一串里因为全 0 断开的两段之间的空档(歌里本来就是数字静音),不超过它就算采到了。
        public var silenceBridgeMs: Double = 3000

        public init(trackKey: String, lines: [AlignLineInput], durationMs: Double?, fullSong: Bool, excluded: ClosedRange<Double>? = nil,
                    priorOffsetMs: Double = 0) {
            self.trackKey = trackKey
            self.lines = lines
            self.durationMs = durationMs
            self.fullSong = fullSong
            self.excluded = excluded
            self.priorOffsetMs = priorOffsetMs
        }
    }

    public enum Event: Equatable, Sendable {
        /// 施加(或者核对时改正)一个整体偏移。
        case realtime(AlignOffsetEstimator.Estimate)
        /// 核对完了,不再采(`revised`:核对期间改正过几次)。
        case realtimeSettled(AlignOffsetEstimator.Estimate?, revised: Int)
        case realtimeGaveUp(String)
        case seek(toMs: Double)
        case resumed(atMs: Double)
        case overflow
    }

    /// 一段采集的来历。
    struct RunInfo: Equatable {
        var chain: Int
        var reason: AlignCaptureTimeline.StartReason
        /// 开头紧贴着一次播放中的跳转。
        var startedByCut = false
        /// 被播放中的跳转截断。
        var endedByCut = false
        /// 因为全 0 断开(暂停时照送的空缓冲、歌里的数字静音)。
        var endedBySilence = false
        var durationMs: Double = 0
    }

    public let config: Config
    private var engine: AlignEngine?
    private var makeSeparator: (() -> MDXSeparator?)?
    private var rtSeparator: MDXSeparator?
    public private(set) var timeline = AlignCaptureTimeline()
    public let store: AlignVocalStore
    private let priors: [(start: Double, end: Double)]
    private let keyIndex: [String: Int]

    // 各段、各串。
    private var runInfo: [Int: RunInfo] = [:]
    private var chainRuns: [Int: [Int]] = [:]
    private var nextChain = 0
    private var lastRunID: Int?

    // 当前一段连续采集。
    private var runID: Int?
    private var runRate: Int = 0
    private var toSeparatorRate: AAResampler?
    private var streamSeparator: MDXSeparator?
    /// 流式分离器从这一段的第几个 44.1 kHz 样本开始喂(一串够长了才开分离器,开的时候从 `raw` 里补喂)。
    private var separatorBase44 = 0
    private var toCTCRate: AAResampler?
    private var run44 = 0
    private var run16 = 0
    private var runOriginMs: Double = 0
    /// 这一段最近 `rawSeconds` 的 44.1 kHz 立体声(实时窗口单独分离、分离器晚开时补喂用);`rawStart` 是 raw[0] 在段里的样本号。
    private var raw: [[Float]] = [[], []]
    private var rawStart = 0
    private let rawSeconds = 24.0

    // 实时。
    public private(set) var estimator = AlignOffsetEstimator()
    public private(set) var realtimeDone = false
    private var realtimeFrom: Double = 0
    private var realtimeCandidates: [Int] = []
    public private(set) var realtimeSamples: [(line: Int, offsetMs: Double, conf: Double, seconds: Double, context: Bool)] = []
    /// 正在显示的整体偏移(先验 − 音频)、上一次变的时候试过几行、显示之后又更新了几次。
    public private(set) var realtimeApplied: AlignOffsetEstimator.Estimate?
    private var realtimeAppliedAt = 0
    public private(set) var realtimeRevisions = 0
    public private(set) var posterior = AlignOffsetPosterior()
    private var realtimeShown: Double?
    /// 实时窗口分离出来的人声电平(20 ms 一帧,dB;从 `envelopeOriginMs` 起,没采到的帧是 NaN)。
    private var envelope: [Float] = []
    private var envelopeOriginMs: Double = 0
    public private(set) var lastEnvelopeFit: AlignEnvelopeFit.Result?
    public private(set) var seeks = 0
    public private(set) var resumes = 0
    public private(set) var separationSeconds = 0.0
    public private(set) var alignSeconds = 0.0
    public private(set) var framesIn = 0
    /// 播放中收到的块里全 0 的、有声的帧数(判「没授权 = 一直全 0」用;暂停时的空缓冲不算)。
    public private(set) var silentPlayingFrames = 0
    public private(set) var audiblePlayingFrames = 0
    /// 长暂停时放掉了模型(`suspend`),恢复前不分离、不做实时窗口。
    public private(set) var suspended = false
    private var overflowReported = false

    public init(config: Config, engine: AlignEngine, storeCapBytes: Int = 40 << 20, makeSeparator: @escaping () -> MDXSeparator?) {
        self.config = config
        self.engine = engine
        self.makeSeparator = makeSeparator
        rtSeparator = makeSeparator()
        store = AlignVocalStore(capBytes: storeCapBytes)
        priors = config.lines.map { (start: $0.priorStartMs, end: $0.priorEndMs) }
        keyIndex = Dictionary(config.lines.enumerated().map { ($0.element.key, $0.offset) }, uniquingKeysWith: { a, _ in a })
    }

    /// 还要不要接着采:做整首时一直要(缓存满了就不要了),只做实时时出了结论就不要了。
    public var wantsMoreAudio: Bool { (config.fullSong && !store.overflowed) || !realtimeDone }

    // MARK: - 喂数据

    /// 一次取出来的块(`planes` 是平面采样,按块首尾相接)。`observe` 给出某个主机时刻的播放位置观测。
    public func ingest(blocks: [AlignCaptureRing.Block], planes: [[Float]], sampleRate: Int,
                       observe: (UInt64) -> AlignCaptureTimeline.Observation) -> [Event] {
        var events: [Event] = []
        var offset = 0
        for b in blocks {
            defer { offset += b.frames }
            let inRange = !planes.isEmpty && offset + b.frames <= planes[0].count
            let silent = inRange && Self.isSilent(planes, from: offset, count: b.frames)
            let obs = observe(b.hostTime)
            if obs.playing {
                if silent { silentPlayingFrames += b.frames } else { audiblePlayingFrames += b.frames }
            }
            let ev = timeline.ingest(.init(sampleTime: b.sampleTime, frames: b.frames, sampleRate: Double(sampleRate), silent: silent), obs)
            switch ev {
            case .dropped(let why):
                if why == .silence, let id = runID { runInfo[id]?.endedBySilence = true }
                endRun()
                continue
            case let .started(id, reason, cut):
                if cut, let prev = runID { runInfo[prev]?.endedByCut = true }
                endRun()
                beginRun(id, rate: sampleRate, reason: reason, cut: cut)
                let at = timeline.current?.originMs ?? 0
                switch reason {
                case .seek:
                    seeks += 1
                    events.append(.seek(toMs: at))
                    restartRealtime(from: at)
                case .first:
                    restartRealtime(from: at)
                case .resumed:
                    resumes += 1
                    events.append(.resumed(atMs: at))
                }
            case .continued:
                break
            }
            guard inRange else { continue }
            let l = Array(planes[0][offset..<(offset + b.frames)])
            let r = planes.count > 1 ? Array(planes[1][offset..<(offset + b.frames)]) : l
            feed([l, r])
            framesIn += b.frames
        }
        if let id = runID, let cur = timeline.current, cur.id == id, abs(cur.originMs - runOriginMs) > 0.5 {
            runOriginMs = cur.originMs
            store.rebase(run: id, originMs: cur.originMs)
        }
        if store.overflowed && config.fullSong && !overflowReported {
            overflowReported = true
            events.append(.overflow)
        }
        if let e = stepRealtime() { events.append(e) }
        return events
    }

    /// 这一块两个声道是不是每个采样都是 0。
    static func isSilent(_ planes: [[Float]], from offset: Int, count: Int) -> Bool {
        guard count > 0 else { return true }
        for p in planes.prefix(2) {
            var m: Float = 0
            p.withUnsafeBufferPointer { vDSP_maxmgv($0.baseAddress! + offset, 1, &m, vDSP_Length(count)) }
            if m != 0 { return false }
        }
        return true
    }

    private func beginRun(_ id: Int, rate: Int, reason: AlignCaptureTimeline.StartReason, cut: Bool) {
        let chain: Int
        if reason == .resumed, let prev = lastRunID, let info = runInfo[prev] {
            chain = info.chain
        } else {
            chain = nextChain
            nextChain += 1
        }
        runInfo[id] = RunInfo(chain: chain, reason: reason, startedByCut: cut)
        chainRuns[chain, default: []].append(id)
        lastRunID = id
        runID = id
        runRate = rate
        toSeparatorRate = rate == 44100 ? nil : AAResampler(inputRate: rate, outputRate: 44100, channels: 2)
        streamSeparator = nil
        separatorBase44 = 0
        toCTCRate = nil
        run44 = 0
        run16 = 0
        runOriginMs = timeline.current?.originMs ?? 0
        raw = [[], []]
        rawStart = 0
    }

    /// 结束当前一段:把重采样器和流式分离器里压着的尾巴冲出来存好。
    private func endRun() {
        guard let id = runID else { return }
        if let tail = toSeparatorRate?.finish() { push44(tail) }
        if let sep = streamSeparator, let tail = try? sep.finish() { storeVocals(tail) }
        if let tail = toCTCRate?.finish(), !tail[0].isEmpty { store16(tail[0]) }
        runInfo[id]?.durationMs = Double(run44) / 44.1
        runID = nil
        toSeparatorRate = nil
        streamSeparator = nil
        toCTCRate = nil
    }

    private func feed(_ stereo: [[Float]]) {
        if let r = toSeparatorRate { push44(r.process(stereo)) } else { push44(stereo) }
    }

    private func push44(_ x: [[Float]]) {
        guard !x[0].isEmpty else { return }
        for c in 0..<2 { raw[c].append(contentsOf: x[c]) }
        run44 += x[0].count
        // 超过上限 4 s 才一次裁回上限:每 0.25 s 搬一遍上百万个样本太浪费。
        let cap = Int(rawSeconds * 44100)
        if raw[0].count > cap + 4 * 44100 {
            let drop = raw[0].count - cap
            for c in 0..<2 { raw[c].removeFirst(drop) }
            rawStart += drop
        }
        if let sep = streamSeparator {
            separate(sep, x)
        } else if wantsSeparator {
            startSeparator()
        }
    }

    /// 这一串够长了、要做整首:开分离器。
    private var wantsSeparator: Bool {
        guard config.fullSong, makeSeparator != nil, !store.overflowed, let id = runID, let info = runInfo[id] else { return false }
        return chainDurationMs(info.chain, currentRunMs: Double(run44) / 44.1) >= config.minChainMs
    }

    /// 开流式分离器,把这一段已经攒在 `raw` 里的部分补喂进去。
    private func startSeparator() {
        guard let sep = makeSeparator?() else { return }
        streamSeparator = sep
        separatorBase44 = rawStart
        toCTCRate = AAResampler(inputRate: 44100, outputRate: AlignVocalStore.sampleRate, channels: 1)
        run16 = 0
        separate(sep, raw)
    }

    private func separate(_ sep: MDXSeparator, _ x: [[Float]]) {
        let t0 = Date()
        if let v = try? sep.append(x) { storeVocals(v) }
        separationSeconds += Date().timeIntervalSince(t0)
    }

    private func storeVocals(_ v: [[Float]]) {
        guard !v[0].isEmpty, let r = toCTCRate else { return }
        var mono = v[0]
        for i in 0..<min(mono.count, v[1].count) { mono[i] = 0.5 * (v[0][i] + v[1][i]) }
        store16(r.process([mono])[0])
    }

    private func store16(_ x: [Float]) {
        guard !x.isEmpty, let id = runID else { return }
        let offsetMs = Double(separatorBase44) / 44.1 + Double(run16) * 1000 / Double(AlignVocalStore.sampleRate)
        store.append(songStartMs: runOriginMs + offsetMs, samples: x, run: id, runOffsetMs: offsetMs)
        run16 += x.count
    }

    /// 一串已经采了多久(各段时长之和;当前这一段按 `currentRunMs` 算)。
    private func chainDurationMs(_ chain: Int, currentRunMs: Double) -> Double {
        (chainRuns[chain] ?? []).reduce(0) { sum, id in sum + (id == runID ? currentRunMs : runInfo[id]?.durationMs ?? 0) }
    }

    // MARK: - 长暂停

    /// 长暂停:冲出这一段的尾巴,放掉分离器和 CTC 模型(工作队列同时放掉自己那份引用,内存才真的回来)。人声缓存留着。
    /// 之后会重建 tap,采样时刻从别的基数开始:下一段只按「停了」那种假设判接不接得上。
    public func suspend() {
        endRun()
        timeline.close(deviceRestarts: true)
        streamSeparator = nil
        rtSeparator = nil
        makeSeparator = nil
        engine = nil
        suspended = true
    }

    /// 恢复播放:重新拿到模型,接着采(新的一段)。
    public func resume(engine: AlignEngine, makeSeparator: @escaping () -> MDXSeparator?) {
        self.engine = engine
        self.makeSeparator = makeSeparator
        rtSeparator = makeSeparator()
        suspended = false
    }

    // MARK: - 实时(决策 ①)

    private func restartRealtime(from songMs: Double) {
        estimator = AlignOffsetEstimator()
        realtimeDone = false
        realtimeFrom = songMs
        realtimeSamples = []
        realtimeApplied = nil
        realtimeAppliedAt = 0
        realtimeRevisions = 0
        posterior = AlignOffsetPosterior()
        // 记下来的偏移是以前几行一致的结论:权重 0.99 时任何一行单独反对都推不动它,两行一致地反对才换(比值见
        // 27-realtime-offset-consensus.md §12)。以前存错的值(比如 +2 s)也就是这样被改过来的。
        posterior.prior = config.storedCorrectionMs.map { ($0, 0.99) }
        realtimeShown = config.storedCorrectionMs
        envelope = []
        envelopeOriginMs = songMs
        lastEnvelopeFit = nil
        realtimeCandidates = priors.indices.filter { i in
            priors[i].start >= songMs + 300 && !(config.excluded.map { ex in priors[i].start - 2500 < ex.upperBound } ?? false)
        }
    }

    /// 段里歌曲时间 [a, b) 的原始音频还在不在(44.1 kHz 立体声)。
    private func rawSlice(fromMs a: Double, toMs b: Double) -> [[Float]]? {
        let i0 = Int(((a - runOriginMs) * 44.1).rounded()) - rawStart
        let i1 = Int(((b - runOriginMs) * 44.1).rounded()) - rawStart
        guard i0 >= 0, i1 <= raw[0].count, i1 > i0 else { return nil }
        return [Array(raw[0][i0..<i1]), Array(raw[1][i0..<i1])]
    }

    /// 一次只算一个窗口,摊开 CPU。返回这一步出的结论。
    private func stepRealtime() -> Event? {
        guard !realtimeDone, runID != nil, let engine, let sep = rtSeparator, let line = realtimeCandidates.first else { return nil }
        // 跳转、开播处离这一行太近时,窗口起点贴着采集起点(至少留 0.3 s 前导)。上一行离得近时带上它做上下文,
        // 但上一行开头得在这一段采到的原始音频里(暂停后接着放的一段,开头之前的声音不在 `raw` 里),也不能落进 AutoMix 排除的那段。
        let contextFloorMs = max(runOriginMs + Double(rawStart) / 44.1, config.excluded?.upperBound ?? 0)
        var (win, target) = AlignSegmentPlanner.realtimeContextWindow(line: line, priors: priors, durationMs: config.durationMs,
                                                                      floorMs: realtimeFrom)
        if target > 0, win.startMs < contextFloorMs {
            win = AlignSegmentPlanner.realtimeWindow(line: line, priors: priors, durationMs: config.durationMs)
            win.startMs = max(win.startMs, realtimeFrom)
            target = 0
        }
        // 终点收到「这一行唱完 + 余量」:还没有结果时余量是能测的范围 2.5 s;已经有一个值在显示时,收到按它推算的
        // 真正唱完处 + 1.2 s(这一行唱完一两秒就能算,不用等到行首后 7.5 s)。
        let tail = realtimeShown.map { max(-1300, min(2500, 1200 - $0)) } ?? 2500
        win = AlignSegmentPlanner.trimmedTail(win, target: target, priors: priors, tailMs: tail)
        let songNow = runOriginMs + Double(run44) / 44.1
        guard songNow >= win.endMs + 50 else { return nil }
        realtimeCandidates.removeFirst()
        let pad = 1000.0
        let lead = min(pad, win.startMs - (runOriginMs + Double(rawStart) / 44.1))
        // 窗口跨在这一段开头之前(暂停后接着放、窗口里有一截是上一段的):跳过这一行。
        guard lead >= 0, let mix = rawSlice(fromMs: win.startMs - lead, toMs: win.endMs) else { return finishIfNeeded(fresh: nil) }
        let t0 = Date()
        guard let vocals = try? sep.demix(mix) else { return finishIfNeeded(fresh: nil) }
        separationSeconds += Date().timeIntervalSince(t0)
        var mono16 = AudioAlignHarness.toMono16k(vocals, sampleRate: 44100)
        let skip = Int((lead * 16).rounded())
        if skip > 0 && skip < mono16.count { mono16.removeFirst(skip) }
        let vad = AAVoiceActivity(samples: mono16, sampleRate: Double(AlignVocalStore.sampleRate))
        recordEnvelope(vad.levels, fromMs: win.startMs)
        let t1 = Date()
        let result = try? engine.align(audio: mono16, windowStartMs: win.startMs, lines: win.lines.map { config.lines[$0] }, vad: vad)
        let secs = Date().timeIntervalSince(t1)
        alignSeconds += secs
        var fresh: (offset: Double, firstLineOK: Bool)?
        if let result, target < result.count, let aligned = result[target] {
            let off = priors[line].start - aligned.startMs
            estimator.add(.init(line: line, offsetMs: off, conf: aligned.conf))
            realtimeSamples.append((line, off, aligned.conf, secs, target > 0))
            // 这一行有多可信:窗口里有没有别的歌声(上一行整体偏移 ±2.5 s 内都落不进窗口 = 干净)、带没带上下文。
            let gap = line > 0 ? priors[line].start - priors[line - 1].end : .infinity
            let clean = target == 0 && (line == 0 || priors[line - 1].end + 2500 <= win.startMs)
            let startInWindow = aligned.startMs - win.startMs
            if aligned.conf >= estimator.minConf {
                let r = AlignOffsetPosterior.reliability(clean: clean, context: target > 0, gapMs: gap, conf: aligned.conf,
                                                         meanPosterior: aligned.meanPosterior, startInWindowMs: startInWindow)
                posterior.add(.init(line: line, offsetMs: off, reliability: r))
                fresh = (off, clean && aligned.conf >= 0.9 && aligned.meanPosterior >= 0.3 && startInWindow >= 300 && abs(off) <= 2500)
            }
        } else {
            estimator.add(.init(line: line, offsetMs: .nan, conf: 0))
        }
        updateEnvelopeFit(upToMs: win.endMs)
        return finishIfNeeded(fresh: fresh)
    }

    /// 一个实时窗口分离出来的人声电平写进包络(同一帧后来的窗口覆盖前面的:后面的窗口这一处前后文更全)。
    private func recordEnvelope(_ levels: [Float], fromMs startMs: Double) {
        let frameMs = AlignEnvelopeFit.frameMs
        let first = Int(((startMs - envelopeOriginMs) / frameMs).rounded())
        guard first >= 0, !levels.isEmpty else { return }
        let need = first + levels.count
        if envelope.count < need { envelope += [Float](repeating: .nan, count: need - envelope.count) }
        for (k, x) in levels.enumerated() { envelope[first + k] = x }
    }

    private func updateEnvelopeFit(upToMs: Double) {
        guard envelope.count >= 500 else { return }
        let fit = AlignEnvelopeFit.fit(levels: envelope, originMs: envelopeOriginMs, threshold: AlignEnvelopeFit.threshold(envelope),
                                       priors: priors, fromMs: envelopeOriginMs, toMs: upToMs)
        lastEnvelopeFit = fit
        estimator.envelope = fit.map { ($0.offsetMs, $0.sharpness) }
        posterior.envelope = estimator.envelope
    }

    /// 每看完一行判一次(渐进校正):
    /// - 第一行干净、模型有把握(置信度 ≥ 0.9、平均后验 ≥ 0.3、行首没贴着窗口起点)而且没有记下来的偏移时,单独先出一个结果;
    /// - 之后后验 ±300 ms 的概率 ≥ `realtimeShowP300`、跟正在显示的差 ≥ `realtimeMinStepMs` 就更新(渐进生效,不跳);
    /// - 后验收窄(±100 ms ≥ `realtimeSettleP100`)、有效行够、连续几行没再更新,就收工;
    /// - 歌词用完还一个结果都没有才放弃。
    private func finishIfNeeded(fresh: (offset: Double, firstLineOK: Bool)?) -> Event? {
        let summary = posterior.summary
        func estimate(_ offset: Double, provisional: Bool) -> AlignOffsetEstimator.Estimate {
            var e = estimator.estimate ?? AlignOffsetEstimator.Estimate(offsetMs: offset, lines: posterior.samples.count, spreadMs: 0,
                                                                         ciMs: 0, share: 1, rivalLines: 0, envelopeAgrees: nil)
            e.offsetMs = offset
            e.lines = posterior.samples.count
            e.confidence = summary?.p300 ?? 0
            e.ciMs = summary?.ci95Ms ?? e.ciMs
            e.provisional = provisional
            return e
        }
        func show(_ offset: Double, provisional: Bool) -> Event {
            if realtimeApplied != nil { realtimeRevisions += 1 }
            let e = estimate(offset, provisional: provisional)
            realtimeApplied = e
            realtimeShown = offset
            realtimeAppliedAt = estimator.attempted
            return .realtime(e)
        }
        if let fresh, config.realtimeFirstLine, realtimeShown == nil, config.storedCorrectionMs == nil, posterior.samples.count == 1,
           fresh.firstLineOK {
            return show(fresh.offset, provisional: true)
        }
        if let summary, summary.p300 >= config.realtimeShowP300,
           realtimeShown.map({ abs(summary.offsetMs - $0) >= config.realtimeMinStepMs }) ?? true {
            return show(summary.offsetMs, provisional: false)
        }
        if let summary, realtimeShown != nil, summary.p100 >= config.realtimeSettleP100, posterior.samples.count >= config.realtimeSettleLines,
           estimator.attempted - realtimeAppliedAt >= config.realtimeStableLines {
            realtimeDone = true
            return .realtimeSettled(estimate(realtimeShown ?? summary.offsetMs, provisional: false), revised: realtimeRevisions)
        }
        if realtimeCandidates.isEmpty {
            realtimeDone = true
            if let shown = realtimeShown, realtimeApplied != nil {
                return .realtimeSettled(estimate(shown, provisional: false), revised: realtimeRevisions)
            }
            return .realtimeGaveUp(posterior.samples.count < estimator.minLines ? "low-confidence" : "no-consensus")
        }
        return nil
    }

    /// 实时那一步施加的整体偏移(先验 − 音频,毫秒);没给出为 nil。
    public var realtimeOffsetMs: Double? { realtimeApplied?.offsetMs }

    // MARK: - 各段能用的范围

    /// 段 `id` 能用的歌曲时间范围:播放中跳转两边各让出一截。
    private func usableSpan(_ id: Int) -> (lo: Double, hi: Double)? {
        guard let s = store.span(run: id), let info = runInfo[id] else { return nil }
        let lo = s.lo + (info.startedByCut ? config.seekHeadGuardMs : 0)
        let hi = s.hi - (info.endedByCut ? config.seekTailGuardMs : 0)
        return hi > lo ? (lo, hi) : nil
    }

    /// 一串能用的区间:各段能用的部分,加上因为全 0 断开、不超过 `silenceBridgeMs` 的空档(那段本来就是静音)。
    private func chainSpans(_ chain: Int) -> [(Double, Double)] {
        var spans: [(Double, Double)] = []
        var prev: (hi: Double, bySilence: Bool)?
        for id in chainRuns[chain] ?? [] {
            guard let u = usableSpan(id) else { continue }
            if let p = prev, p.bySilence, u.lo > p.hi, u.lo - p.hi <= config.silenceBridgeMs { spans.append((p.hi, u.lo)) }
            spans.append((u.lo, u.hi))
            prev = (u.hi, runInfo[id]?.endedBySilence ?? false)
        }
        return spans
    }

    /// 有存下人声的各串(串号 → 能用的区间、总时长)。
    private func chainTable() -> [(chain: Int, spans: [(Double, Double)], total: Double)] {
        chainRuns.keys.sorted().compactMap { c in
            let spans = chainSpans(c)
            guard !spans.isEmpty else { return nil }
            return (c, spans, spans.reduce(0) { $0 + ($1.1 - $1.0) })
        }
    }

    /// 能覆盖 [a, b) 九成以上的那一串里最好的:覆盖最全,一样全时挑最长的(分离器上下文最多、起点估计最稳),再一样挑后来的。
    private func bestChain(_ table: [(chain: Int, spans: [(Double, Double)], total: Double)], _ a: Double, _ b: Double) -> Int? {
        var best: (chain: Int, cov: Double, total: Double)?
        for row in table {
            let cov = AlignVocalStore.unionCoverage(row.spans, fromMs: a, toMs: b)
            guard cov >= 0.9 else { continue }
            if let cur = best, (cov, row.total, row.chain) <= (cur.cov, cur.total, cur.chain) { continue }
            best = (row.chain, cov, row.total)
        }
        return best?.chain
    }

    private func chainAudio(_ chain: Int, _ a: Double, _ b: Double) -> [Float] {
        let sources = (chainRuns[chain] ?? []).compactMap { id in usableSpan(id).map { (run: id, lo: $0.lo, hi: $0.hi) } }
        return store.audio(fromMs: a, toMs: b, sources: sources).samples
    }

    /// 采到的歌曲时间(各串能用部分的并集,同一处听了两遍只算一次)占歌词范围的比例。
    public func capturedCoverage() -> Double {
        guard let range = lyricRange() else { return 0 }
        return AlignVocalStore.unionCoverage(chainTable().flatMap(\.spans), fromMs: range.0, toMs: range.1)
    }

    /// 歌词范围:最早一行先验 − 1 s 到最晚一行 + 1 s,去掉 AutoMix 过渡段,夹在曲长里。
    private func lyricRange() -> (Double, Double)? {
        guard let first = priors.map(\.start).min(), let last = priors.map(\.end).max() else { return nil }
        var lo = max(0, first - 1000)
        if let ex = config.excluded { lo = max(lo, ex.upperBound) }
        var hi = last + 1000
        if let d = config.durationMs, d > 0 { hi = min(hi, d) }
        return hi > lo ? (lo, hi) : nil
    }

    // MARK: - 收尾(决策 ②)

    /// 一遍的结果。
    public struct PassResult: Equatable, Sendable {
        /// 这一遍新对上的行(不含 `skip` 里的)。
        public var lines: [AlignedLine] = []
        /// `skip` 里的行这一遍又对了一次(核对整体偏移用,不并进结果)。
        public var checks: [AlignedLine] = []
        /// 先验挪了多少(先验 − 音频,毫秒)。
        public var shiftMs: Double = 0
        /// 这一遍的整体偏移(先验 − 音频,毫秒):置信度 ≥ 0.5 的行(含核对的)的中位数;不到 3 行时为 nil。
        public var offsetMs: Double?
        public var confident = 0
        /// 这一遍采到的声音够对齐的行(含 `skip` 里的)。
        public var coverable: Set<String> = []
        public var segments = 0
    }

    struct Assignment {
        var chain: Int
        var lo: Double
        var hi: Double
        var lines: [Int]
    }

    /// 冲出最后一段的尾巴,结束采集。
    public func finishCapture() {
        endRun()
        timeline.close()
    }

    /// 对齐这一遍采到的部分。先验先按 `initialShiftMs`(没给就用实时估出的整体偏移)挪到音频的时间轴上;分段窗口两侧只留 1 s,
    /// 先验整体差得多就会切掉行首,所以第一遍之后用置信度够的行再估一次剩下的整体偏移,超过 150 ms 就挪过去重对一遍
    /// (`residual` 为假时不做这一步)。`skip` 里的行不再对(待交区里已经有),只在 `spotChecks` 段里顺带核对;
    /// `tailFromMs` 之后的声音不用(提前换歌时最后那段多半混着下一首)。
    public func alignPass(initialShiftMs: Double? = nil, skip: Set<String> = [], spotChecks: Int = 2, tailFromMs: Double? = nil,
                          residual: Bool = true) -> PassResult {
        finishCapture()
        guard let engine, !priors.isEmpty else { return PassResult() }
        let t0 = Date()
        defer { alignSeconds += Date().timeIntervalSince(t0) }
        var shift = initialShiftMs ?? realtimeOffsetMs ?? 0
        var result = run(engine, shift: shift, skip: skip, spotChecks: spotChecks, tailFromMs: tailFromMs)
        if residual {
            let residuals = (result.lines + result.checks).compactMap { line -> Double? in
                guard line.conf >= 0.5, let i = keyIndex[line.key] else { return nil }
                return priors[i].start - shift - line.startMs
            }
            // 只挪一次:再迭代(门槛降到 75 ms)在难的英语歌上反而更差(评测集模拟 73.8% → 64.3%),置信度够的行在起点差得多时偏向
            // 恰好对得上的那几行,中位数不是可靠的落点。
            if residuals.count >= 3 {
                let r = AlignCaptureTimeline.median(residuals)
                if abs(r) > 150 {
                    shift += r
                    result = run(engine, shift: shift, skip: skip, spotChecks: spotChecks, tailFromMs: tailFromMs)
                }
            }
        }
        result.shiftMs = shift
        let offsets = (result.lines + result.checks).compactMap { line -> Double? in
            guard line.conf >= 0.5, let i = keyIndex[line.key] else { return nil }
            return priors[i].start - line.startMs
        }
        result.confident = offsets.count
        result.offsetMs = offsets.count >= 3 ? AlignCaptureTimeline.median(offsets) : nil
        lastShiftMs = shift
        return result
    }

    /// 最后一遍用的整体偏移(先验 − 音频,毫秒),调试用。
    public private(set) var lastShiftMs: Double = 0

    /// 此刻采到的声音够对齐哪些行(跟 `alignPass` 同一套判据;`shiftMs` 不给时用实时估出的整体偏移)。界面上的「已采到」用它。
    public func coverableKeys(shiftMs: Double? = nil) -> Set<String> {
        plan(shift: shiftMs ?? realtimeOffsetMs ?? 0, skip: [], spotChecks: 0, tailFromMs: nil).1
    }

    private func run(_ engine: AlignEngine, shift: Double, skip: Set<String>, spotChecks: Int, tailFromMs: Double?) -> PassResult {
        let (assignments, coverable) = plan(shift: shift, skip: skip, spotChecks: spotChecks, tailFromMs: tailFromMs)
        var out = PassResult()
        out.coverable = coverable
        for a in assignments {
            let audio = chainAudio(a.chain, a.lo, a.hi)
            let inputs = a.lines.map { i -> AlignLineInput in
                var l = config.lines[i]
                l.priorStartMs = priors[i].start - shift
                l.priorEndMs = priors[i].end - shift
                return l
            }
            guard let res = try? engine.align(audio: audio, windowStartMs: a.lo, lines: inputs) else { continue }
            out.segments += 1
            for line in res.compactMap({ $0 }) {
                if skip.contains(line.key) { out.checks.append(line) } else { out.lines.append(line) }
            }
        }
        return out
    }

    /// 分好段、给每段挑好用哪一串的声音。窗口里有的行文字都得在(哪怕结果不要),不然 CTC 会把别的行拉到那一行的人声上。
    private func plan(shift: Double, skip: Set<String>, spotChecks: Int, tailFromMs: Double?) -> ([Assignment], Set<String>) {
        let shifted = priors.map { (start: $0.start - shift, end: $0.end - shift) }
        let table = chainTable()
        var assignments: [Assignment] = []
        var coverable = Set<String>()
        var checks = 0
        let pad = 1000.0
        for seg in AlignSegmentPlanner.plan(priors: shifted, padMs: pad, durationMs: config.durationMs) {
            guard let clipped = clip(seg, shifted, tailFromMs: tailFromMs), !clipped.2.isEmpty else { continue }
            let (lo, hi, eligible) = clipped
            let wanted = eligible.contains { !skip.contains(config.lines[$0].key) }
            if let chain = bestChain(table, lo, hi) {
                for i in eligible { coverable.insert(config.lines[i].key) }
                if !wanted {
                    guard checks < spotChecks else { continue }
                    checks += 1
                }
                assignments.append(Assignment(chain: chain, lo: lo, hi: hi, lines: eligible))
                continue
            }
            // 没有一串能覆盖整段:按行拆开,每行在能覆盖它自己那个窗口的那一串上对;相邻、同一串的行合成一窗。
            // 拆开的窗口两头只延到跟邻行的中点,不把邻行的人声带进来。
            func window(_ k: Int, _ first: Int, _ last: Int) -> (Double, Double) {
                var a = max(lo, shifted[first].start - pad), b = min(hi, shifted[last].end + pad)
                if k > 0 { a = max(a, (shifted[eligible[k - 1]].end + shifted[first].start) / 2) }
                if let next = eligible.firstIndex(of: last).map({ $0 + 1 }), next < eligible.count {
                    b = min(b, (shifted[last].end + shifted[eligible[next]].start) / 2)
                }
                return (a, b)
            }
            var groups: [(chain: Int, startK: Int, lines: [Int])] = []
            for (k, i) in eligible.enumerated() {
                let (a, b) = window(k, i, i)
                guard b > a, let chain = bestChain(table, a, b) else { continue }
                coverable.insert(config.lines[i].key)
                if let last = groups.last, last.chain == chain, k > 0, last.lines.last == eligible[k - 1] {
                    groups[groups.count - 1].lines.append(i)
                } else {
                    groups.append((chain, k, [i]))
                }
            }
            for g in groups {
                let groupWanted = g.lines.contains { !skip.contains(config.lines[$0].key) }
                if !groupWanted {
                    guard checks < spotChecks else { continue }
                    checks += 1
                }
                let (a, b) = window(g.startK, g.lines[0], g.lines[g.lines.count - 1])
                guard b > a else { continue }
                assignments.append(Assignment(chain: g.chain, lo: a, hi: b, lines: g.lines))
            }
        }
        return (assignments, coverable)
    }

    /// 一段的窗口按 AutoMix 过渡段、提前换歌的尾巴切掉两头;跨在切口上的行连同它那段声音一起不要(字不在窗里、声音在,
    /// CTC 会把邻行拉过去)。
    private func clip(_ seg: AlignSegmentPlanner.Segment, _ shifted: [(start: Double, end: Double)],
                      tailFromMs: Double?) -> (Double, Double, [Int])? {
        var lo = seg.startMs, hi = seg.endMs
        var lines = seg.lines
        if let ex = config.excluded, ex.upperBound > lo {
            lo = ex.upperBound
            while let f = lines.first, shifted[f].start < lo {
                lo = max(lo, shifted[f].end)
                lines.removeFirst()
            }
        }
        if let tail = tailFromMs, tail < hi {
            hi = tail
            while let l = lines.last, shifted[l].end > hi {
                hi = min(hi, shifted[l].start)
                lines.removeLast()
            }
        }
        guard hi > lo else { return nil }
        return (lo, hi, lines)
    }

    public enum FullSongOutcome: Equatable, Sendable {
        case aligned(lines: [AlignedLine], coverage: Double)
        case skipped(String)
    }

    /// 只看这一遍、不管待交区:采到的覆盖歌词范围 ≥ 85% 时对齐整首(离线工具、selftest 用;App 收尾走 `AlignFinalizer`)。
    public func finishFullSong() -> FullSongOutcome {
        finishCapture()
        guard config.fullSong else { return .skipped("not-full-song") }
        guard !priors.isEmpty else { return .skipped("no-lines") }
        let coverage = capturedCoverage()
        guard coverage >= 0.85 else { return .skipped(String(format: "coverage-%.2f", coverage)) }
        let pass = alignPass()
        return pass.lines.isEmpty ? .skipped("nothing-aligned") : .aligned(lines: pass.lines, coverage: coverage)
    }

    /// 整首最后用的整体偏移(先验 − 音频,毫秒),调试用。
    public var fullSongShiftMs: Double { lastShiftMs }

    /// 用完即清:缓存里的人声、原始音频都扔掉。
    public func discard() {
        endRun()
        timeline.close()
        store.removeAll()
        raw = [[], []]
        realtimeCandidates = []
    }

    /// 采集的段、串(调试用,不含声音)。
    public var runSummary: [[String: Any]] {
        runInfo.keys.sorted().map { id in
            let info = runInfo[id]!
            var row: [String: Any] = ["run": id, "chain": info.chain, "reason": info.reason.rawValue,
                                      "ms": Int(id == runID ? Double(run44) / 44.1 : info.durationMs)]
            if let s = store.span(run: id) { row["stored"] = [Int(s.lo), Int(s.hi)] }
            if info.startedByCut { row["cutStart"] = true }
            if info.endedByCut { row["cutEnd"] = true }
            if info.endedBySilence { row["silenceEnd"] = true }
            return row
        }
    }

    public var debugState: [String: Any] {
        [
            "track": config.trackKey.isEmpty ? "" : "set",
            "lines": config.lines.count,
            "fullSong": config.fullSong,
            "seeks": seeks,
            "resumes": resumes,
            "suspended": suspended,
            "storeBytes": store.bytes,
            "storeOverflowed": store.overflowed,
            "storeSpanMs": store.spanMs.map { [Int($0.lowerBound), Int($0.upperBound)] } ?? [],
            "runs": runSummary.suffix(12).map { $0 },
            "chains": chainTable().count,
            "rawSeconds": Double(raw[0].count) / 44100,
            "framesIn": framesIn,
            "silentPlayingSeconds": (Double(silentPlayingFrames) / Double(max(runRate, 1)) * 10).rounded() / 10,
            "realtimeDone": realtimeDone,
            "realtimeSamples": realtimeSamples.suffix(40).map { ["line": $0.line, "offsetMs": Int($0.offsetMs.isFinite ? $0.offsetMs : 0),
                                                                 "conf": ($0.conf * 1000).rounded() / 1000, "context": $0.context] },
            "realtimeDecision": "\(estimator.decision)",
            "realtimeApplied": realtimeApplied.map { ["offsetMs": Int($0.offsetMs.rounded()), "lines": $0.lines, "ciMs": Int($0.ciMs.rounded())] }
                ?? [:],
            "realtimeRevisions": realtimeRevisions,
            "envelopeFit": lastEnvelopeFit.map { ["offsetMs": Int($0.offsetMs), "sharpness": ($0.sharpness * 1000).rounded() / 1000,
                                                  "lines": $0.lines] } ?? [:],
            "separationSeconds": (separationSeconds * 1000).rounded() / 1000,
            "alignSeconds": (alignSeconds * 1000).rounded() / 1000,
            "run": runID ?? -1,
            "originMs": Int(runOriginMs),
        ]
    }
}

/// 暂停、停播时这一遍该怎么办(App 的服务每秒按它判一次;纯函数,selftest 覆盖)。
public enum AlignPausePolicy {
    /// 暂停超过它:冲出分离器的尾巴、放掉模型和 tap,人声缓存留着。
    public static let suspendAfter: TimeInterval = 60
    /// 暂停超过它:不等了,这一遍收尾(覆盖不够就进待交区),声音全部丢掉。
    public static let finalizeAfter: TimeInterval = 20 * 60

    public enum Action: Equatable, Sendable {
        case none
        case suspend
        /// 这一遍收尾;参数是原因(日志、调试用)。
        case finalize(String)
    }

    /// `positionMs` 是停下时的歌曲位置,`lastLineEndMs` 是最后一行的结尾(歌曲时间)。
    public static func action(pausedFor: TimeInterval, positionMs: Double?, durationMs: Double?, lastLineEndMs: Double?,
                              suspended: Bool) -> Action {
        if let pos = positionMs {
            // 放到头、播放器停在这首:位置贴着曲长。
            if let d = durationMs, d > 0, pos >= d - 3000, pausedFor >= 2 { return .finalize("ended") }
            // 最后一行已经唱完、停了几秒(尾奏里停下、队列放完回到别处)。
            if let last = lastLineEndMs, pos >= last + 1000, pausedFor >= 5 { return .finalize("after-last-line") }
            // 快放完时停下、一直没回来。
            if let d = durationMs, d > 0, pos >= d - 30000, pausedFor >= suspendAfter { return .finalize("paused-near-end") }
        }
        if pausedFor >= finalizeAfter { return .finalize("long-pause") }
        if pausedFor >= suspendAfter && !suspended { return .suspend }
        return .none
    }
}
