import AppKit
import Combine
import CoreAudio
import Foundation
import LyrimuseCore
import os

/// 音频对齐(02-implementation-plan.md §0「音频对齐」,方案一 + 方案二):
///
/// - **① 实时行级校正**:开播(或跳转)后,用开头 3–5 句的人声估出整首歌词早了 / 晚了多少,几句一致才施加。修正进
///   `LocalPlaybackSource` 的歌词时间轴(所有表面共用一个数),歌词舞台经时钟的外部修正入口渐进生效。测出的值按曲目记下来
///   (`AlignOffsetStore`,存跟用户偏移无关的「文本 − 音频」),下一次开播立刻沿用;后台照样再测一遍,一致就不动显示、只更新记录,
///   不一致而且新结论够格就按新的重新校正。
/// - **② 异步逐字**(设置里「计算完整逐字时间」,默认关):边播边分离整首,一首歌可以分几次采(暂停、跳转、下次补听)。收尾时
///   (换歌、单曲循环回到开头、放到头停下、长时间暂停)对齐这一次采到的部分,跟待交区(`AlignPendingStore`)里以前的拼起来,
///   行数覆盖凑够 85% 才写成 `<数据目录>/lyrimuse-audio-alignment/<uuid>.json` 交给引擎仲裁(06-engine-integration.md §10),
///   不够就存回待交区(只有时间)。只在接着电源、或设置里允许用电池时做。
///
/// 声音只在本机内存里分析,不写盘、不上传(设置页和授权说明里的承诺);落盘的只有时间数据。实际的采集、分离、对齐都在
/// `AudioAlignmentWorker` 的 utility 队列上;这里只在主线程上判「该不该做」、接结果。
@MainActor
final class AudioAlignmentService: ObservableObject {
    static let shared = AudioAlignmentService()
    private static let logger = Logger(subsystem: "io.github.ding113.cantilena", category: "audio-align")

    struct Models: Equatable {
        var separator: String?
        var chinese: String?
        var english: String?
        var usable: Bool { separator != nil && (chinese != nil || english != nil) }

        func id(for role: AudioAlignModelRole) -> String? {
            switch role {
            case .separator: separator
            case .chinese: chinese
            case .english: english
            }
        }
    }

    /// 当前这首给界面看的样子(设置卡、菜单栏面板的提示、`debug/state`)。不含歌词。
    struct TrackStatus: Equatable {
        enum Source: String {
            /// 还没有结论。
            case none
            /// 沿用上次在这个播放器里测得的。
            case stored
            /// 沿用上次在别的播放器里测得的(这个播放器还没测过)。
            case storedOtherPlayer
            /// 这次测得的(以前没有,或者跟以前的不一致)。
            case measured
            /// 这次测得的跟上次的一致。
            case confirmed
        }

        /// 有这首(正在放、能对齐)。
        var active = false
        /// 方案一此刻施加的修正(毫秒,歌词比人声晚时为正)。
        var correctionMs = 0
        var source: Source = .none
        /// 方案二:capturing / pending / submitted / applied / off / power / not-aggregated / user-lyrics / calibrated / …
        var fullSong = ""
        /// 方案二凑到的比例(待交区 + 这一遍采到的),0…1。
        var progress: Double?
    }

    /// 装好了哪些模型(设置页显示用;后台读 metadata,不加载模型)。
    @Published private(set) var models = Models()
    /// 此刻在做什么(设置页、`debug/state`):idle / waiting / capturing / paused / suspended …
    @Published private(set) var phase = "idle"
    /// 最近一次结果的一句话(给人看的,不含歌词)。
    @Published private(set) var lastOutcome: String?
    @Published private(set) var status = TrackStatus()

    let worker = AudioAlignmentWorker()
    /// 设置页一键下载对齐模型。头一次用到才建(建的时候顺手清掉上次装到一半的残留);装好一个就重读模型目录。
    private(set) lazy var modelDownloads: AudioAlignModelDownloader = {
        let downloader = AudioAlignModelDownloader()
        downloader.onInstalled = { [weak self] _ in MainActor.assumeIsolated { self?.refreshModels() } }
        return downloader
    }()
    let offsets = AlignOffsetStore()
    let pending = AlignPendingStore()
    private var timer: Timer?
    private var cancellables: [AnyCancellable] = []
    private var started = false
    private var track: TrackState?
    /// 这次 App 运行里已经交过整首结果的条目(重复播放不再算)。
    private var submitted: [String: String] = [:]
    /// 上一首结束时的样子(判 AutoMix 过渡段)。
    private var previousEnd: (remainingMs: Double?, wasPlaying: Bool)?
    private var workerDebug: [String: Any] = [:]
    private var tickCount = 0
    /// 每开一个会话加一:工作队列的事件带着它,换掉的会话晚到的事件(换歌词重来时)不算数。
    private var nextSessionID = 0

    private struct TrackState {
        var key: String
        var bundleID: String
        var sessionID = -1
        var preparing = false
        var lyrics: AlignLyricsSource?
        var document: StageDocument?
        var modelID: String?
        var skipReason: String?
        var sessionActive = false
        var sessionDone = false
        /// 上一拍的位置(暂停时锚点为 nil,这里也是 nil;判「停着的时候跳了」用)。
        var lastPositionMs: Int?
        var lastPositionAt = Date()
        var wasPlaying = false
        /// 最后知道的位置(暂停时取播放器报的暂停位置):判放到头、单曲循环用。
        var lastKnownPositionMs: Int?
        var durationMs: Int?
        var linesSignature = ""
        var excluded: ClosedRange<Double>?
        var fullSong = false
        var fullReason = ""
        /// 开这一遍时的歌词偏移(不含音频对齐自己的修正):先验 = 文本时间 − 它。
        var priorOffsetMs: Double = 0
        var lastLineEndMs: Double?
        var pausedSince: Date?
        var suspended = false
        /// 这一遍因为放到头 / 停在末尾收尾了:之后再放这首就开新的一遍。
        var finishedAtEnd = false
        // 方案一的记录。
        var memoryTrack = ""
        var memoryLyrics = ""
        var stored: AlignOffsetMemory.Lookup?
        /// 这一次会话的结论记进方案一的记录了没有(渐进校正时只在第一次有把握时记一次,收工时再精修)。
        var recordedThisSession = false
        var correctionMs = 0
        var source: TrackStatus.Source = .none
        var progress: Double?
        var fullSongState = ""
    }

    private init() {}

    /// 设置开着、装好了分离器和这首歌语言的模型、给了「仅系统录音」授权、系统 14.2+。
    var effectiveEnabled: Bool {
        AppSettings.shared.audioAlignmentEnabled && Self.isSupported && models.usable && SystemAudioRecordingPermission.shared.isGranted
    }

    static var isSupported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    func start() {
        guard !started else { return }
        started = true
        offsets.preload()
        worker.onEvent = { [weak self] event in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(event) } }
        }
        refreshModels()
        let p = PlaybackCoordinator.shared
        p.$allLines
            .map { lines in Self.signature(lines) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] signature in MainActor.assumeIsolated { self?.linesChanged(signature) } }
            .store(in: &cancellables)
        p.$anchor.combineLatest(p.$isPlayingNow)
            .sink { [weak self] anchor, playing in
                self?.worker.updateAnchor(anchor, playing: playing && !(anchor?.isFrozen ?? false))
            }
            .store(in: &cancellables)
        AppSettings.shared.$audioAlignmentEnabled.removeDuplicates().dropFirst()
            .sink { [weak self] on in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        // 关掉开关:这首的修正也撤掉(用户可能就是想让自己调的偏移原样生效);再打开时这首记过的照样沿用。
                        if on { self?.applyStoredOffset() } else { self?.clearCorrection() }
                        self?.tick()
                    }
                }
            }
            .store(in: &cancellables)
        AppSettings.shared.$audioAlignmentFullSong.removeDuplicates().dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.fullSongSettingChanged() } } }
            .store(in: &cancellables)
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
        // 模型目录有变化(装上、删掉)时设置页跟着变:每分钟重读一次 metadata 就够。
        Timer.publish(every: 60, tolerance: 10, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.refreshModels() } }
            .store(in: &cancellables)
    }

    private static func signature(_ lines: [LyricsWindowLine]) -> String {
        "\(lines.count)|\(lines.first?.timeMs ?? -1)|\(lines.last?.timeMs ?? -1)|\(lines.first?.id ?? "")"
    }

    /// 后台读一遍模型目录。
    func refreshModels() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let store = AudioAlignModelStore()
            store.excludeFromBackup()
            let m = Models(separator: store.installedID(for: .separator), chinese: store.installedID(for: .chinese),
                           english: store.installedID(for: .english))
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, m != self.models else { return }
                    self.models = m
                    Self.logger.notice("audio-align: models separator=\(m.separator ?? "-", privacy: .public) zh=\(m.chinese ?? "-", privacy: .public) en=\(m.english ?? "-", privacy: .public)")
                    if self.effectiveEnabled { self.worker.prewarm(ids: [m.separator, m.chinese].compactMap { $0 }) }
                }
            }
        }
    }

    // MARK: - 每秒看一眼

    private func tick() {
        let source = LocalPlaybackSource.shared
        let p = PlaybackCoordinator.shared
        let key = source.currentTrackIdentityKey
        let bundle = source.lastResolvedBundleID ?? ""
        let playing = p.isPlayingNow && !p.isCurrentTrackAdBreak && !p.isRadioTalkBreak
        let position = p.anchor?.extrapolatedPositionMs()
        let known = position ?? (playing ? nil : p.pausedPositionMs)

        // 单曲循环 / 放完回到开头:身份 key 不变,但位置从快放完跳回了开头 —— 算上一遍结束、新开一遍。
        let replayed: Bool = {
            guard let t = track, let last = t.lastKnownPositionMs, let dur = t.durationMs, let now = known, dur > 30000 else { return false }
            return last >= dur - 10000 && now < 5000
        }()
        if key != track?.key || replayed || (track != nil && bundle != track!.bundleID && !bundle.isEmpty) {
            finishTrack(changedTo: key)
            track = key.isEmpty ? nil : TrackState(key: key, bundleID: bundle)
            track?.excluded = excludedLead(firstPositionMs: Double(known ?? 0))
            if track != nil { prepare() }
        }
        guard var t = track else {
            phase = "idle"
            publishStatus()
            return
        }
        // 用户在播放器里跳了、而这一遍已经结束(只做实时校正、已经出了结论;或者放到头收过尾):重新开一遍。
        if let last = t.lastPositionMs, let now = position {
            let expected = Double(last) + Date().timeIntervalSince(t.lastPositionAt) * 1000 * (t.wasPlaying ? 1 : 0)
            if abs(Double(now) - expected) > 2500, t.sessionDone, !t.sessionActive, playing {
                t.sessionDone = false
                Self.logger.notice("audio-align: seek while idle, capture again")
            }
        }
        if t.finishedAtEnd, t.sessionDone, !t.sessionActive, playing {
            // 放到头收过尾、又接着放这首(往回拖、点了播放):新的一遍,待交区里的接着凑。
            t.finishedAtEnd = false
            t.sessionDone = false
        }
        t.lastPositionMs = position
        t.lastPositionAt = Date()
        t.wasPlaying = playing
        if let known { t.lastKnownPositionMs = known }
        t.durationMs = p.anchor?.durationMs ?? p.currentDurationMs ?? t.durationMs
        track = t

        // 用户在系统设置里刚授权、App 没收到通知:没授权时每 10 秒查一次(一次到 tccd 的 XPC,很便宜)。
        tickCount += 1
        if !SystemAudioRecordingPermission.shared.isGranted, tickCount % 10 == 0, AppSettings.shared.audioAlignmentEnabled {
            SystemAudioRecordingPermission.shared.refresh()
        }
        defer { publishStatus() }
        guard effectiveEnabled else {
            if t.sessionActive { stopSession(finalize: false) }
            phase = AppSettings.shared.audioAlignmentEnabled ? "waiting-for-setup" : "off"
            return
        }
        guard !t.preparing, t.skipReason == nil, t.modelID != nil else {
            phase = t.skipReason.map { "skip:\($0)" } ?? "preparing"
            return
        }
        if !t.sessionActive && !t.sessionDone && playing && !bundle.isEmpty {
            beginSession()
        }
        if track?.sessionActive == true { handlePause(playing: playing) }
        if let cur = track, cur.sessionActive {
            phase = cur.suspended ? "suspended" : (!playing ? "paused" : (cur.fullSong ? "capturing" : "capturing-realtime"))
        } else {
            phase = "done"
        }
    }

    /// 暂停时:1 分钟后放掉模型和 tap(人声留着);放到头、停在末尾、停太久就收尾这一遍。恢复播放时重新加载、接着采。
    private func handlePause(playing: Bool) {
        guard var t = track, t.sessionActive else { return }
        if playing {
            if t.suspended {
                t.suspended = false
                worker.resume()
                Self.logger.notice("audio-align: resumed after a long pause, models reloaded")
            }
            t.pausedSince = nil
            track = t
            return
        }
        let since = t.pausedSince ?? Date()
        t.pausedSince = since
        let action = AlignPausePolicy.action(pausedFor: Date().timeIntervalSince(since), positionMs: t.lastKnownPositionMs.map(Double.init),
                                             durationMs: t.durationMs.map(Double.init), lastLineEndMs: t.lastLineEndMs, suspended: t.suspended)
        switch action {
        case .none:
            track = t
        case .suspend:
            t.suspended = true
            track = t
            worker.suspend()
            Self.logger.notice("audio-align: paused over a minute, models and tap released (vocals kept)")
        case .finalize(let why):
            t.pausedSince = nil
            // 之后再放这首(往回拖、点了播放、长暂停之后接着放)就开新的一遍,待交区里的接着凑。
            t.finishedAtEnd = true
            track = t
            Self.logger.notice("audio-align: pass finished while stopped: \(why, privacy: .public)")
            stopSession(finalize: t.fullSong)
        }
    }

    /// 新歌开头那段还混着上一首的声音时排除(AutoMix / 交叉淡入)。
    private func excludedLead(firstPositionMs: Double) -> ClosedRange<Double>? {
        guard let prev = previousEnd else { return nil }
        return AlignTransitionGuard.excludedLead(previousRemainingMs: prev.remainingMs, previousWasPlaying: prev.wasPlaying,
                                                 firstPositionMs: firstPositionMs)
    }

    /// 换歌:上一首这一遍收尾(够格的话),记下它是怎么结束的。
    private func finishTrack(changedTo newKey: String) {
        guard let old = track else { return }
        let remaining: Double? = old.lastKnownPositionMs.flatMap { pos in old.durationMs.map { Double($0 - pos) } }
        previousEnd = (remaining, PlaybackCoordinator.shared.isPlayingNow)
        if old.sessionActive {
            // 提前换歌(还剩 3 s 以上)时,最后十几秒多半混着下一首,不交那一段。
            let tail: Double? = remaining.flatMap { $0 > 3000 ? Double(old.lastKnownPositionMs ?? 0) - 12000 : nil }
            stopSession(finalize: old.fullSong, tailFromMs: tail)
        }
        if old.key != newKey { LocalPlaybackSource.shared.setAudioAlignmentCorrection(0, forTrackKey: old.key) }
    }

    // MARK: - 准备歌词

    private func prepare() {
        guard var t = track else { return }
        t.preparing = true
        t.lyrics = nil
        t.document = nil
        t.modelID = nil
        t.skipReason = nil
        track = t
        let key = t.key
        let p = PlaybackCoordinator.shared
        let lines = p.allLines
        let bridged = StageLegacyBridge.document(from: lines, durationMs: p.anchor?.durationMs)
        let expected = bridged.lines.map(\.text)
        let models = self.models
        DispatchQueue.global(qos: .utility).async {
            let aggregated = AlignLyricsSource.load(matching: expected)
            let doc = aggregated?.document ?? bridged
            let role = AudioAlignLanguage.role(language: doc.language, lines: doc.lines.map(\.text))
            let modelID: String? = switch role {
            case .chinese: models.chinese
            case .english: models.english
            default: nil
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard var t = self.track, t.key == key else { return }
                    t.preparing = false
                    t.lyrics = aggregated
                    t.document = doc
                    t.modelID = modelID
                    t.linesSignature = Self.signature(lines)
                    if doc.timing == .none || doc.lines.isEmpty {
                        t.skipReason = "no-synced-lyrics"
                    } else if role == nil {
                        t.skipReason = "language"
                    } else if modelID == nil {
                        t.skipReason = "model-missing-\(role!.rawValue)"
                    }
                    self.track = t
                    Self.logger.notice("audio-align: prepared lines=\(doc.lines.count, privacy: .public) aggregated=\(aggregated != nil, privacy: .public) model=\(modelID ?? "-", privacy: .public) skip=\(t.skipReason ?? "-", privacy: .public)")
                    if t.skipReason == nil { self.applyStoredOffset() }
                    // 准备期间歌词又变了(去重过的订阅不会再报一次):按现在的再准备一遍。
                    let now = PlaybackCoordinator.shared.allLines
                    if Self.signature(now) != t.linesSignature, !t.sessionActive {
                        self.prepare()
                    }
                    self.publishStatus()
                }
            }
        }
    }

    /// 这一刻的歌词偏移(全局 + 播放器 + 单曲 + LRC `[offset:]` + MV / 空间音频),不含音频对齐自己的修正。
    private var priorOffsetNow: Double {
        Double(PlaybackCoordinator.shared.currentLyricsOffsetMs - LocalPlaybackSource.shared.currentAudioAlignmentCorrectionMs)
    }

    /// 方案一的记录认哪一首、哪一版歌词:聚合过的用 enrich key + TTML sha256;只有 LRC / YRC 行的用播放器报的身份 + 行时间签名
    /// (文档里各行起点,文本时间,用户偏移之前)。
    private static func memoryKeys(lyrics: AlignLyricsSource?, document: StageDocument, identityKey: String) -> (track: String, lyrics: String) {
        let track = AlignOffsetStore.trackID(entryKey: lyrics?.entryKey, identityKey: identityKey)
        let version = AlignOffsetMemory.lyricsVersion(ttmlSHA256: lyrics?.ttmlSHA256, lineStartsMs: document.lines.map { $0.mainBeginMs })
        return (track, version)
    }

    /// 开播(或者从中间续播)时立刻沿用上次测得的整体偏移:修正 = 存的「文本 − 音频」− 此刻的歌词偏移,走现有的渐进修正入口。
    private func applyStoredOffset() {
        guard var t = track, let doc = t.document else { return }
        let keys = Self.memoryKeys(lyrics: t.lyrics, document: doc, identityKey: t.key)
        t.memoryTrack = keys.track
        t.memoryLyrics = keys.lyrics
        if t.lyrics?.audioApplied == true {
            // 引擎已经换上对过音频的 TTML:时间整体搬到了音频的时间轴上,以前测的那条作废。
            offsets.set(nil, track: keys.track)
            t.stored = nil
            track = t
            return
        }
        var found = AlignOffsetMemory.lookup(offsets.record(track: keys.track), lyrics: keys.lyrics, player: t.bundleID)
        if found == nil, t.lyrics != nil {
            // 这首以前还没聚合、只有 LRC / YRC 行时测过(那时按播放器报的身份 + 行时间签名记的):聚合出来的各行起点跟那时一样,
            // 「文本 − 音频」照样成立,接着用;之后测出来的记在聚合那条下面。
            let earlier = AlignOffsetStore.trackID(entryKey: nil, identityKey: t.key)
            found = AlignOffsetMemory.lookup(offsets.record(track: earlier), lyrics: AlignOffsetMemory.timingVersion(doc.lines.map { $0.mainBeginMs }),
                                             player: t.bundleID)
        }
        t.stored = found
        guard AppSettings.shared.audioAlignmentEnabled, let stored = t.stored else {
            track = t
            return
        }
        let c = AlignOffsetMemory.correction(textOffsetMs: stored.offsetMs, priorOffsetMs: priorOffsetNow)
        let ms = abs(c) >= AlignOffsetMemory.minApplyMs ? Int(c.rounded()) : 0
        LocalPlaybackSource.shared.setAudioAlignmentCorrection(ms, forTrackKey: t.key)
        t.correctionMs = ms
        t.source = stored.ownPlayer ? .stored : .storedOtherPlayer
        track = t
        lastOutcome = "stored \(ms) ms"
        Self.logger.notice("audio-align: using the stored offset correction=\(ms, privacy: .public)ms own-player=\(stored.ownPlayer, privacy: .public) confirmations=\(stored.confirmations, privacy: .public)")
    }

    /// 同一首歌的歌词换了:引擎换上了对过音频的那份(我们交的那一次)时,实时修正清零就行;别的变化(换词、手改)整首重来。
    /// 开播头几秒引擎常常连着换几次更好的歌词:重来只换会话,tap 留着(工作队列里那十几秒的声音重放给新会话)。
    private func linesChanged(_ signature: String) {
        guard var t = track, !t.preparing, t.document != nil, signature != t.linesSignature else { return }
        t.linesSignature = signature
        track = t
        let key = t.key
        let entryKey = t.lyrics?.entryKey
        let ours = entryKey.flatMap { submitted[$0] }
        let lines = PlaybackCoordinator.shared.allLines
        let bridged = StageLegacyBridge.document(from: lines, durationMs: PlaybackCoordinator.shared.anchor?.durationMs)
        let expected = bridged.lines.map(\.text)
        DispatchQueue.global(qos: .utility).async {
            let aggregated = AlignLyricsSource.load(matching: expected)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.track?.key == key else { return }
                    LocalPlaybackSource.shared.setAudioAlignmentCorrection(0, forTrackKey: key)
                    self.track?.correctionMs = 0
                    self.track?.source = .none
                    if aggregated?.audioApplied == true, let memory = self.track?.memoryTrack, !memory.isEmpty {
                        self.offsets.set(nil, track: memory)
                    }
                    if let ours, aggregated?.audioApplied == true, aggregated?.audioCapturedAt == ours {
                        // 引擎已经按我们的对齐改写了时间:文本整体搬到了音频的时间轴上,会话修正不该再叠。
                        self.lastOutcome = "applied"
                        self.track?.lyrics = aggregated
                        self.track?.document = aggregated?.document
                        self.track?.fullSongState = "applied"
                        self.track?.stored = nil
                        Self.logger.notice("audio-align: engine applied the alignment; session correction cleared")
                        self.publishStatus()
                        return
                    }
                    Self.logger.notice("audio-align: lyrics changed, restarting (tap kept)")
                    if self.track?.sessionActive == true { self.stopSession(finalize: false, keepTap: true) }
                    self.track?.sessionDone = false
                    self.prepare()
                }
            }
        }
    }

    // MARK: - 会话

    private func beginSession() {
        guard var t = track, let doc = t.document, let modelID = t.modelID, let separator = models.separator else { return }
        let p = PlaybackCoordinator.shared
        // 先验 = 文本时间 − 此刻的歌词偏移(不含音频对齐自己的修正)。
        let offset = priorOffsetNow
        let lines = AlignLyricsSource.lines(of: doc, lyricsOffsetMs: offset)
        guard lines.count >= 3 else {
            t.skipReason = "too-few-lines"
            track = t
            return
        }
        var full = AppSettings.shared.audioAlignmentFullSong
        var fullReason = full ? "" : "off"
        if full, !AudioAlignPower.allowsFullSongNow(allowBattery: AppSettings.shared.audioAlignmentOnBattery) {
            full = false
            fullReason = "power"
        }
        if let lyrics = t.lyrics {
            if full, lyrics.userLyrics { full = false; fullReason = "user-lyrics" }
            if full, lyrics.audioApplied == true { full = false; fullReason = "applied" }
            if full, submitted[lyrics.entryKey] != nil { full = false; fullReason = "submitted" }
            if full, LyricsPinStore.shared.isPinned(lyrics.entryKey) || p.trackLyricsOffsetMs != 0 { full = false; fullReason = "calibrated" }
        } else if full {
            full = false
            fullReason = "not-aggregated"
        }
        t.fullSong = full
        t.fullReason = fullReason
        t.fullSongState = full ? "capturing" : fullReason
        t.priorOffsetMs = offset
        t.lastLineEndMs = lines.map(\.priorEndMs).max()
        t.recordedThisSession = false
        t.sessionActive = true
        t.pausedSince = nil
        t.suspended = false
        if full, let lyrics = t.lyrics {
            t.progress = pending.records(key: lyrics.entryKey).first(where: { $0.ttmlSHA256 == lyrics.ttmlSHA256 }).map(AlignPending.coverage)
        }
        nextSessionID += 1
        t.sessionID = nextSessionID
        track = t
        let start = AudioAlignmentWorker.SessionStart(
            id: t.sessionID, trackKey: t.key, bundleID: t.bundleID, separatorID: separator, modelID: modelID, lines: lines,
            durationMs: (p.anchor?.durationMs).map(Double.init), fullSong: full, excluded: t.excluded,
            contract: full ? t.lyrics : nil, priorOffsetMs: offset,
            storedCorrectionMs: AppSettings.shared.audioAlignmentEnabled
                ? t.stored.map { AlignOffsetMemory.correction(textOffsetMs: $0.offsetMs, priorOffsetMs: offset) } : nil)
        worker.begin(start)
        Self.logger.notice("audio-align: session lines=\(lines.count, privacy: .public) model=\(modelID, privacy: .public) fullSong=\(full, privacy: .public) \(fullReason, privacy: .public) excluded=\(t.excluded.map { "\(Int($0.upperBound))" } ?? "-", privacy: .public) stored=\(t.stored.map { "\(Int($0.offsetMs))" } ?? "-", privacy: .public)")
    }

    private func stopSession(finalize: Bool, tailFromMs: Double? = nil, keepTap: Bool = false) {
        guard track?.sessionActive == true else { return }
        track?.sessionActive = false
        track?.sessionDone = true
        track?.suspended = false
        worker.end(finalize: finalize, tailFromMs: tailFromMs, keepTap: keepTap)
    }

    /// 「计算完整逐字时间」改了:正在采的这一遍按新设置重来(关掉时只留开头几句的校正;已经攒在待交区的不动,过期自然删)。
    private func fullSongSettingChanged() {
        guard let t = track, t.sessionActive else {
            tick()
            return
        }
        if t.fullSong != AppSettings.shared.audioAlignmentFullSong {
            stopSession(finalize: false, keepTap: true)
            track?.sessionDone = false
        }
        tick()
    }

    private func clearCorrection() {
        guard let t = track else { return }
        LocalPlaybackSource.shared.setAudioAlignmentCorrection(0, forTrackKey: t.key)
        track?.correctionMs = 0
        track?.source = .none
        publishStatus()
    }

    /// 「清除这首的记录」:方案一记下的偏移、方案二待交区里的结果都删掉,这首的修正撤掉;下次播放重新测。
    func forgetCurrentTrack() {
        guard let t = track else { return }
        if !t.memoryTrack.isEmpty { offsets.set(nil, track: t.memoryTrack) }
        if let lyrics = t.lyrics { pending.removeAll(key: lyrics.entryKey) }
        track?.stored = nil
        track?.progress = nil
        clearCorrection()
        lastOutcome = "forgotten"
        Self.logger.notice("audio-align: records of the current track cleared")
    }

    /// 把这一次的结论记进方案一的记录(一致:多一次确认;不一致或没有:换成这次的),来源标成「与上次一致 / 本次测得」。
    private func recordRealtime(_ t: inout TrackState, measured: Double, estimate: AlignOffsetEstimator.Estimate,
                                decision: AlignOffsetMemory.Decision) {
        t.recordedThisSession = true
        t.source = decision == .confirm ? .confirmed : .measured
        guard !t.memoryTrack.isEmpty, !t.memoryLyrics.isEmpty else { return }
        let record = AlignOffsetMemory.recording(offsets.record(track: t.memoryTrack), lyrics: t.memoryLyrics, player: t.bundleID,
                                                 measuredTextOffsetMs: measured, lines: estimate.lines, spreadMs: estimate.spreadMs,
                                                 decision: decision, now: Date())
        offsets.set(record, track: t.memoryTrack)
        t.stored = AlignOffsetMemory.lookup(record, lyrics: t.memoryLyrics, player: t.bundleID)
    }

    private func handle(_ event: AudioAlignmentWorker.Event) {
        switch event {
        case let .realtime(id, trackKey, estimate):
            // 渐进校正:每一次更新都直接施加(渐进生效,不跳)。记录只在第一次有把握(≥ 3 行、±300 ms 的概率 ≥ 0.95、
            // 不是只凭第一行)时记一次,收工时再精修。记下来的偏移已经当成会话里后验的先验,跟它一致时会话不会发更新。
            guard var t = track, trackKey == t.key, id == t.sessionID else { return }
            let ms = Int(estimate.offsetMs.rounded())
            let apply = abs(ms) >= Int(AlignOffsetMemory.minApplyMs) ? ms : 0
            LocalPlaybackSource.shared.setAudioAlignmentCorrection(apply, forTrackKey: trackKey)
            t.correctionMs = apply
            let measured = AlignOffsetMemory.textOffset(correctionMs: estimate.offsetMs, priorOffsetMs: t.priorOffsetMs)
            var note = estimate.provisional ? "provisional (first line)" : "updated"
            if !t.recordedThisSession, !estimate.provisional, estimate.lines >= 3, estimate.confidence >= 0.95 {
                let decision = AlignOffsetMemory.decide(stored: t.stored, measuredTextOffsetMs: measured)
                recordRealtime(&t, measured: measured, estimate: estimate, decision: decision)
                note = decision == .confirm ? "recorded, agrees with the stored one" : "recorded"
            } else if t.source != .confirmed {
                t.source = .measured
            }
            lastOutcome = "realtime \(ms) ms (\(note))"
            track = t
            publishStatus()
            Self.logger.notice("audio-align: realtime offset=\(ms, privacy: .public)ms p300=\(Int((estimate.confidence * 100).rounded()), privacy: .public)% ±\(Int(estimate.ciMs.rounded()), privacy: .public)ms lines=\(estimate.lines, privacy: .public) spread=\(Int(estimate.spreadMs), privacy: .public) rival=\(estimate.rivalLines, privacy: .public) envelope=\(estimate.envelopeAgrees.map { $0 ? "agrees" : "disagrees" } ?? "-", privacy: .public) text-audio=\(Int(measured), privacy: .public)ms \(note, privacy: .public)")
        case let .realtimeSettled(id, trackKey, estimate, revised):
            guard var t = track, trackKey == t.key, id == t.sessionID else { return }
            if let e = estimate {
                let measured = AlignOffsetMemory.textOffset(correctionMs: e.offsetMs, priorOffsetMs: t.priorOffsetMs)
                if t.recordedThisSession {
                    if !t.memoryTrack.isEmpty, !t.memoryLyrics.isEmpty,
                       let record = AlignOffsetMemory.refining(offsets.record(track: t.memoryTrack), lyrics: t.memoryLyrics, player: t.bundleID,
                                                               measuredTextOffsetMs: measured, lines: e.lines, spreadMs: e.spreadMs, now: Date()) {
                        offsets.set(record, track: t.memoryTrack)
                        t.stored = AlignOffsetMemory.lookup(record, lyrics: t.memoryLyrics, player: t.bundleID)
                    }
                } else if e.lines >= 3 {
                    recordRealtime(&t, measured: measured, estimate: e, decision: AlignOffsetMemory.decide(stored: t.stored, measuredTextOffsetMs: measured))
                }
                lastOutcome = "realtime settled \(Int(e.offsetMs.rounded())) ms"
                track = t
                publishStatus()
            }
            Self.logger.notice("audio-align: realtime settled offset=\(estimate.map { "\(Int($0.offsetMs.rounded()))" } ?? "-", privacy: .public)ms p300=\(estimate.map { "\(Int(($0.confidence * 100).rounded()))" } ?? "-", privacy: .public)% ±\(estimate.map { "\(Int($0.ciMs.rounded()))" } ?? "-", privacy: .public)ms lines=\(estimate?.lines ?? 0, privacy: .public) updates=\(revised, privacy: .public)")
        case let .realtimeGaveUp(id, trackKey, why):
            guard trackKey == track?.key, id == track?.sessionID else { return }
            lastOutcome = "realtime: \(why)"
            Self.logger.notice("audio-align: realtime gave up: \(why, privacy: .public)\(self.track?.stored != nil ? " (keeping the stored offset)" : "", privacy: .public)")
        case let .captureStopped(id, trackKey, why):
            guard trackKey == track?.key, id == track?.sessionID else { return }
            track?.sessionActive = false
            track?.sessionDone = true
            Self.logger.notice("audio-align: capture stopped: \(why, privacy: .public)")
        case let .progress(id, trackKey, value):
            guard trackKey == track?.key, id == track?.sessionID, track?.fullSong == true else { return }
            track?.progress = value
            publishStatus()
        case let .submitted(entryKey, capturedAt, lines, passes, file):
            submitted[entryKey] = capturedAt
            lastOutcome = "submitted \(lines) lines (\(passes) passes)"
            if track?.lyrics?.entryKey == entryKey {
                track?.fullSongState = "submitted"
                track?.progress = 1
            }
            publishStatus()
            Self.logger.notice("audio-align: submitted lines=\(lines, privacy: .public) passes=\(passes, privacy: .public) file=\(file, privacy: .public)")
        case let .pending(entryKey, coverage, passes, lines):
            lastOutcome = "pending \(Int(coverage * 100))%"
            if track?.lyrics?.entryKey == entryKey {
                track?.fullSongState = "pending"
                track?.progress = coverage
            }
            publishStatus()
            Self.logger.notice("audio-align: pass kept for later lines=\(lines, privacy: .public) coverage=\(coverage, format: .fixed(precision: 2)) passes=\(passes, privacy: .public)")
        case let .skipped(why):
            lastOutcome = "full song: \(why)"
            Self.logger.notice("audio-align: full song skipped: \(why, privacy: .public)")
        case let .debug(state):
            workerDebug = state
        }
    }

    private func publishStatus() {
        var s = TrackStatus()
        if let t = track, t.document != nil, t.skipReason == nil {
            s.active = true
            s.correctionMs = t.correctionMs
            s.source = t.source
            s.fullSong = t.fullSongState.isEmpty ? (AppSettings.shared.audioAlignmentFullSong ? "" : "off") : t.fullSongState
            s.progress = t.progress
        }
        if s != status { status = s }
    }

    // MARK: - 调试

    /// `debug/audio-align?action=apply&ms=…`:当作实时校正给了这首一个会话修正(验证各表面不用采集权限)。
    func debugApply(ms: Int) {
        let key = LocalPlaybackSource.shared.currentTrackIdentityKey
        LocalPlaybackSource.shared.setAudioAlignmentCorrection(ms, forTrackKey: key)
        lastOutcome = "debug \(ms) ms"
    }

    var debugState: [String: Any] {
        [
            "enabled": AppSettings.shared.audioAlignmentEnabled, "effective": effectiveEnabled, "supported": Self.isSupported,
            "permission": SystemAudioRecordingPermission.shared.isGranted, "onBattery": AppSettings.shared.audioAlignmentOnBattery,
            "fullSongSetting": AppSettings.shared.audioAlignmentFullSong,
            "models": ["separator": models.separator ?? "", "zh": models.chinese ?? "", "en": models.english ?? ""],
            "phase": phase, "lastOutcome": lastOutcome ?? "",
            "correctionMs": LocalPlaybackSource.shared.currentAudioAlignmentCorrectionMs,
            "stageCorrectionMs": LyricsStageController.shared.currentCorrectionMs,
            "status": ["correctionMs": status.correctionMs, "source": status.source.rawValue, "fullSong": status.fullSong,
                       "progress": status.progress.map { ($0 * 1000).rounded() / 1000 } ?? -1],
            "track": track.map { t -> [String: Any] in
                ["model": t.modelID ?? "", "aggregated": t.lyrics != nil, "skip": t.skipReason ?? "", "session": t.sessionActive,
                 "done": t.sessionDone, "fullSong": t.fullSong, "fullReason": t.fullReason, "lines": t.document?.lines.count ?? 0,
                 "excludedMs": t.excluded.map { Int($0.upperBound) } ?? 0, "priorOffsetMs": Int(t.priorOffsetMs),
                 "pausedSeconds": t.pausedSince.map { Int(Date().timeIntervalSince($0)) } ?? 0, "suspended": t.suspended,
                 "stored": t.stored.map { ["textMinusAudioMs": Int($0.offsetMs), "ownPlayer": $0.ownPlayer,
                                           "confirmations": $0.confirmations] as [String: Any] } ?? [:],
                 "lyricsVersion": String(t.memoryLyrics.prefix(14))]
            } ?? [:],
            "submittedThisRun": submitted.count,
            "worker": workerDebug,
        ]
    }

    /// 歌词管理 / 「聚合来源」:这一条记下的开头几句偏移(文本 − 音频,毫秒;取最近测的那个播放器)和待交区进度。
    /// 待交区要读目录,同一条 10 s 内只读一次(列表的视图会反复求值)。
    func records(forEntryKey key: String) -> (textMinusAudioMs: Double?, pendingCoverage: Double?) {
        let record = offsets.record(track: AlignOffsetStore.trackID(entryKey: key, identityKey: ""))
        let latest = record?.players.values.max { $0.measuredAt < $1.measuredAt }
        let now = Date()
        if let cached = pendingCoverageCache[key], now.timeIntervalSince(cached.at) < 10 { return (latest?.offsetMs, cached.coverage) }
        let coverage = pending.records(key: key).map(AlignPending.coverage).max()
        pendingCoverageCache[key] = (now, coverage)
        if pendingCoverageCache.count > 200 { pendingCoverageCache = pendingCoverageCache.filter { now.timeIntervalSince($0.value.at) < 10 } }
        return (latest?.offsetMs, coverage)
    }

    private var pendingCoverageCache: [String: (at: Date, coverage: Double?)] = [:]

    /// 「开头几句测得歌词比声音晚 0.52 秒」(存的是文本 − 音频,跟用户自己的偏移无关)。
    static func memoryText(textMinusAudioMs ms: Double) -> String {
        let v = Int(ms.rounded())
        if abs(v) < Int(AlignOffsetMemory.minApplyMs) { return L10n.t("开头几句测得歌词跟声音对得上") }
        return v > 0 ? String(format: L10n.t("开头几句测得歌词比声音晚 %@ 秒"), AppSettings.formattedSeconds(ms: v))
            : String(format: L10n.t("开头几句测得歌词比声音早 %@ 秒"), AppSettings.formattedSeconds(ms: -v))
    }

    static func percentText(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
}

/// 采集、分离、对齐、写结果,全在一条 utility 队列上。tap 在这里建、拆(建一次几十毫秒,不放主线程)。
final class AudioAlignmentWorker: @unchecked Sendable {
    struct SessionStart {
        var id: Int
        var trackKey: String
        var bundleID: String
        var separatorID: String
        var modelID: String
        var lines: [AlignLineInput]
        var durationMs: Double?
        var fullSong: Bool
        var excluded: ClosedRange<Double>?
        var contract: AlignLyricsSource?
        var priorOffsetMs: Double
        /// 记下来的偏移换算成的这一次修正(先验 − 音频);会话拿它当后验的先验。
        var storedCorrectionMs: Double?
    }

    enum Event {
        case realtime(id: Int, trackKey: String, AlignOffsetEstimator.Estimate)
        case realtimeSettled(id: Int, trackKey: String, AlignOffsetEstimator.Estimate?, revised: Int)
        case realtimeGaveUp(id: Int, trackKey: String, String)
        case captureStopped(id: Int, trackKey: String, String)
        case progress(id: Int, trackKey: String, Double)
        case submitted(entryKey: String, capturedAt: String, lines: Int, passes: Int, file: String)
        case pending(entryKey: String, coverage: Double, passes: Int, lines: Int)
        case skipped(String)
        case debug([String: Any])
    }

    private static let logger = Logger(subsystem: "io.github.ding113.cantilena", category: "audio-align")
    let queue = DispatchQueue(label: "io.github.ding113.cantilena.audio-align", qos: .utility)
    var onEvent: ((Event) -> Void)?

    private let anchorLock = NSLock()
    private var anchor: ProgressAnchor?
    private var playing = false

    private var store = AudioAlignModelStore()
    private let pendingStore = AlignPendingStore()
    private var mdx: CoreMLMDXModel?
    private var ctc: [String: CoreMLCTCModel] = [:]
    private var lastModelUse = Date()

    private var start: SessionStart?
    private var session: AlignSession?
    private var pendingRecord: AlignPendingRecord?
    private var sessionStartedAt = Date()
    private var tap: AnyObject?
    private var tapBundleID: String?
    private var ring: AlignCaptureRing?
    private var tapRate = 48000
    private var timer: DispatchSourceTimer?
    /// 没有会话时 tap 还留多久(换歌词重来那一下不拆 tap)。
    private var idleTapDeadline: Date?
    /// 会话开头这段取过的块(换歌词重来时重放给新会话);只在会话前 30 s 留,最多 12 s。只在内存里。
    private var recent: [(blocks: [AlignCaptureRing.Block], planes: [[Float]])] = []
    private var cpuSeconds = 0.0
    private var wallSeconds = 0.0
    private var drains = 0

    /// 主线程每次锚点或播放状态变了就交过来(工作队列按 IO 块的主机时刻外推)。
    func updateAnchor(_ a: ProgressAnchor?, playing p: Bool) {
        anchorLock.lock()
        anchor = a
        playing = p
        anchorLock.unlock()
    }

    private func observation(atHostTime host: UInt64, nowHost: UInt64, nowDate: Date) -> AlignCaptureTimeline.Observation {
        anchorLock.lock()
        let a = anchor, p = playing
        anchorLock.unlock()
        guard p, let a, host > 0 else { return .init(songMs: nil, rate: 0, playing: false) }
        let date = nowDate.addingTimeInterval(-(AudioAlignHostClock.seconds(nowHost) - AudioAlignHostClock.seconds(host)))
        return .init(songMs: Double(a.extrapolatedPositionMs(now: date)), rate: a.rate > 0 ? a.rate : 1, playing: true)
    }

    /// 后台先把模型编译、加载好(第一次编译要几秒到几分钟,之后有缓存)。
    func prewarm(ids: [String]) {
        queue.async {
            for id in ids { _ = self.model(id) }
        }
    }

    private func model(_ id: String) -> AnyObject? {
        lastModelUse = Date()
        if id == AudioAlignModelStore.separatorID {
            if mdx == nil {
                do {
                    let m = try CoreMLMDXModel(store: store)
                    // 第一次推理有一次性的准备开销,加载完先空跑一块,别算在第一个实时窗口头上。
                    _ = try? m.predict([Float](repeating: 0, count: m.config.specCount))
                    mdx = m
                } catch {
                    Self.logger.error("audio-align: separator load failed: \(String(describing: error), privacy: .public)")
                }
            }
            return mdx
        }
        if ctc[id] == nil {
            do {
                let m = try CoreMLCTCModel(store: store, id: id)
                // GPU 上每个枚举形状第一次调用要 0.1–0.5 s:先把实时窗口那一档(10 s)跑一遍。
                _ = try? m.emissions(audio: [Float](repeating: 0, count: 160000), tokens: [], wildcard: false)
                ctc[id] = m
            } catch {
                Self.logger.error("audio-align: \(id, privacy: .public) load failed: \(String(describing: error), privacy: .public)")
            }
        }
        return ctc[id]
    }

    private func loadModels(_ s: SessionStart) -> (AlignEngine, () -> MDXSeparator?)? {
        guard let mdx = model(s.separatorID) as? CoreMLMDXModel, let ctc = model(s.modelID) as? CoreMLCTCModel else { return nil }
        return (AlignEngine(model: ctc), { MDXSeparator(model: mdx, config: mdx.config, stftWindow: mdx.stftWindow) })
    }

    func begin(_ s: SessionStart) {
        queue.async {
            // 同一个播放器的 tap 还开着(换歌词重来):tap 和环形缓冲留着,不拆了重建。
            // 只给同一首歌留:换了歌时环形缓冲里还压着上一首的声音。
            let sameTrack = self.start?.trackKey == s.trackKey || (self.start == nil && self.lastTrackKey == s.trackKey)
            let reuseTap = self.tap != nil && self.tapBundleID == s.bundleID && sameTrack
            if !reuseTap { self.teardownCapture() }
            self.session?.discard()
            self.session = nil
            guard let loaded = self.loadModels(s) else {
                self.teardownCapture()
                self.emit(.captureStopped(id: s.id, trackKey: s.trackKey, "model-load"))
                return
            }
            let (engine, makeSeparator) = loaded
            self.pendingRecord = nil
            if s.fullSong, let c = s.contract {
                self.pendingRecord = self.pendingStore.load(key: c.entryKey, model: "\(s.separatorID)+\(s.modelID)", ttmlSHA256: c.ttmlSHA256)
            }
            var config = AlignSession.Config(trackKey: s.trackKey, lines: s.lines, durationMs: s.durationMs, fullSong: s.fullSong,
                                             excluded: s.excluded, priorOffsetMs: s.priorOffsetMs)
            config.storedCorrectionMs = s.storedCorrectionMs
            let session = AlignSession(config: config, engine: engine, makeSeparator: makeSeparator)
            self.session = session
            self.start = s
            self.lastTrackKey = s.trackKey
            self.sessionStartedAt = Date()
            self.cpuSeconds = 0
            self.wallSeconds = 0
            self.idleTapDeadline = nil
            if reuseTap, sameTrack, !self.recent.isEmpty {
                // 刚才那十几秒的声音重放给新会话:开头几行的实时窗口不丢。
                let nowHost = AudioAlignHostClock.nowHostTime, nowDate = Date()
                for chunk in self.recent {
                    _ = session.ingest(blocks: chunk.blocks, planes: chunk.planes, sampleRate: self.tapRate) { host in
                        self.observation(atHostTime: host, nowHost: nowHost, nowDate: nowDate)
                    }
                }
                Self.logger.notice("audio-align: new session on the same tap, replayed \(self.recent.reduce(0) { $0 + $1.planes[0].count } / max(1, self.tapRate), privacy: .public) s")
            } else {
                self.recent = []
            }
            if !reuseTap {
                guard self.startCapture(bundleID: s.bundleID) else {
                    self.emit(.captureStopped(id: s.id, trackKey: s.trackKey, "no-tap"))
                    return
                }
            }
        }
    }

    private var lastTrackKey: String?

    /// 结束这一遍:`finalize` 时冲出尾巴、对齐采到的部分、跟待交区拼起来,凑够了写交给引擎的文件,不够存回待交区;
    /// 不管哪种都把缓存的声音扔掉。`keepTap`:马上要换一个会话接着采(换歌词重来),tap 先留 10 s。
    func end(finalize: Bool, tailFromMs: Double?, keepTap: Bool = false) {
        queue.async {
            if keepTap {
                self.idleTapDeadline = Date().addingTimeInterval(10)
            } else {
                self.teardownCapture()
            }
            defer {
                self.session?.discard()
                self.session = nil
                self.start = nil
                self.pendingRecord = nil
                self.publishDebug()
            }
            self.scheduleUnload()
            guard finalize, let session = self.session, let start = self.start, let contract = start.contract else { return }
            if session.suspended, let loaded = self.loadModels(start) {
                // 长暂停时放掉了模型:收尾要对齐,先拿回来。
                session.resume(engine: loaded.0, makeSeparator: loaded.1)
            }
            let t0 = ProcessInfo.processInfo.systemUptime
            let model = "\(start.separatorID)+\(start.modelID)"
            let report = AlignFinalizer.finish(session: session, pending: self.pendingRecord, key: contract.entryKey,
                                               ttmlSHA256: contract.ttmlSHA256, model: model, player: start.bundleID, tailFromMs: tailFromMs)
            let secs = ProcessInfo.processInfo.systemUptime - t0
            Self.logger.notice("audio-align: pass verdict=\(report.verdict.rawValue, privacy: .public) aligned=\(report.aligned, privacy: .public) checked=\(report.checked, privacy: .public) captured=\(report.captured, format: .fixed(precision: 2)) shift=\(Int(report.shiftMs), privacy: .public)ms delta=\(report.deltaMs.map { "\(Int($0))" } ?? "-", privacy: .public) droppedOld=\(report.droppedOld, privacy: .public) realigned=\(report.realigned, privacy: .public) secs=\(secs, format: .fixed(precision: 2))")
            switch report.outcome {
            case .skipped(let why):
                if report.droppedOld { self.pendingStore.remove(key: contract.entryKey, model: model) }
                self.emit(.skipped(why))
            case let .pending(record, coverage):
                self.pendingStore.save(record)
                self.emit(.pending(entryKey: contract.entryKey, coverage: coverage, passes: record.passes, lines: record.lines.count))
            case let .submit(lines, passes, _):
                // 对齐期间 TTML 被重写了(引擎重聚合、用户改了)就不交:引擎也会按 sha 拒收,不如不写。
                guard let url = StageAggregatedTTML.resolve(contract.ttmlPath, in: LyrimusePaths.configDir),
                      let data = FileIO.read(url), AudioAlignmentFile.sha256Hex(data) == contract.ttmlSHA256 else {
                    self.pendingStore.remove(key: contract.entryKey, model: model)
                    self.emit(.skipped("ttml-changed"))
                    return
                }
                let capturedAt = AudioAlignmentFile.timestamp(self.sessionStartedAt)
                let file = AudioAlignmentFile(key: contract.entryKey, ttml: contract.ttmlPath, ttmlSHA256: contract.ttmlSHA256,
                                              alignment: .init(model: model, capturedAt: capturedAt, lines: lines, passes: passes))
                if let written = file.write(toDataDir: LyrimusePaths.configDir) {
                    self.pendingStore.remove(key: contract.entryKey, model: model)
                    self.emit(.submitted(entryKey: contract.entryKey, capturedAt: capturedAt, lines: lines.count, passes: passes,
                                         file: written.lastPathComponent))
                } else {
                    self.emit(.skipped("write-failed"))
                }
            }
        }
    }

    /// 长暂停:冲出分离器的尾巴、放掉模型(Dolphin 约 150 MB、英语 large 约 630 MB)、拆掉 tap(菜单栏的录音指示也就灭了),
    /// 人声缓存留着。
    func suspend() {
        queue.async {
            guard let session = self.session, !session.suspended else { return }
            self.teardownCapture()
            session.suspend()
            self.mdx = nil
            self.ctc = [:]
            self.recent = []
            Self.logger.notice("audio-align: suspended (models released, \(session.store.bytes / 1024, privacy: .public) KB of vocals kept)")
            self.publishDebug()
        }
    }

    /// 长暂停之后恢复播放:重新加载模型(从编译缓存,一两秒)、重建 tap,接着采新的一段。
    func resume() {
        queue.async {
            guard let session = self.session, session.suspended, let start = self.start else { return }
            guard let loaded = self.loadModels(start) else {
                self.emit(.captureStopped(id: start.id, trackKey: start.trackKey, "model-load"))
                return
            }
            session.resume(engine: loaded.0, makeSeparator: loaded.1)
            if !self.startCapture(bundleID: start.bundleID) {
                self.emit(.captureStopped(id: start.id, trackKey: start.trackKey, "no-tap"))
            }
            self.publishDebug()
        }
    }

    /// 3 分钟没有新会话就把模型放掉(Dolphin 约 150 MB、英语 large 约 630 MB);下次用时再从编译缓存加载,一两秒。
    private func scheduleUnload() {
        queue.asyncAfter(deadline: .now() + 180) {
            guard self.session == nil, Date().timeIntervalSince(self.lastModelUse) >= 175 else { return }
            if self.mdx != nil || !self.ctc.isEmpty {
                self.mdx = nil
                self.ctc = [:]
                Self.logger.notice("audio-align: models released after idle")
                self.publishDebug()
            }
        }
    }

    @discardableResult
    private func startCapture(bundleID: String) -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        let targets = ProcessAudioOutput.tapTargets(bundleID: bundleID).map(\.object)
        guard !targets.isEmpty else { return false }
        // 8 s 的余量(按 96 kHz 算);工作队列每 0.25 s 取一次,正常时里面只有一两万帧。
        let ring = AlignCaptureRing(capacityFrames: 96000 * 8, channels: 2)
        guard let created = ProcessAudioTap(processObjects: targets, label: "audio-align", stereo: true, alignmentRing: ring) else {
            return false
        }
        tap = created
        tapBundleID = bundleID
        self.ring = ring
        tapRate = Int(created.sampleRate.rounded())
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.setEventHandler { [weak self] in self?.drain() }
        t.schedule(deadline: .now() + 0.25, repeating: 0.25, leeway: .milliseconds(50))
        t.resume()
        timer = t
        Self.logger.notice("audio-align: tap rate=\(created.sampleRate, privacy: .public) processes=\(targets.count, privacy: .public)")
        return true
    }

    private func teardownCapture() {
        timer?.cancel()
        timer = nil
        if #available(macOS 14.2, *) { (tap as? ProcessAudioTap)?.stop() }
        tap = nil
        tapBundleID = nil
        if let ring { _ = ring.drain() }
        ring = nil
        recent = []
        idleTapDeadline = nil
    }

    private func drain() {
        guard let ring else { return }
        guard let session, let start else {
            // 换歌词重来的空档:块留在环形缓冲里(最多 8 s)等新会话;过了期限还没有新会话就拆掉。
            if let deadline = idleTapDeadline, Date() > deadline { teardownCapture() }
            return
        }
        let cpu0 = Self.threadCPUSeconds()
        let w0 = ProcessInfo.processInfo.systemUptime
        let (blocks, planes, _) = ring.drain()
        let nowHost = AudioAlignHostClock.nowHostTime
        let nowDate = Date()
        let events = session.ingest(blocks: blocks, planes: planes, sampleRate: tapRate) { host in
            self.observation(atHostTime: host, nowHost: nowHost, nowDate: nowDate)
        }
        if !blocks.isEmpty, Date().timeIntervalSince(sessionStartedAt) < 30 {
            recent.append((blocks, planes))
            var frames = recent.reduce(0) { $0 + $1.planes[0].count }
            while frames > tapRate * 12, !recent.isEmpty {
                frames -= recent.removeFirst().planes[0].count
            }
        } else if !recent.isEmpty, Date().timeIntervalSince(sessionStartedAt) >= 30 {
            recent = []
        }
        for e in events {
            switch e {
            case .realtime(let e): emit(.realtime(id: start.id, trackKey: start.trackKey, e))
            case let .realtimeSettled(e, revised): emit(.realtimeSettled(id: start.id, trackKey: start.trackKey, e, revised: revised))
            case .realtimeGaveUp(let why): emit(.realtimeGaveUp(id: start.id, trackKey: start.trackKey, why))
            case .seek, .resumed, .overflow: break
            }
        }
        // 播放中一直全 0(多半没授权,或播放器不在本机出声):停。暂停时播放器照送的全 0 不算(只数 App 认为在播的块)。
        if session.audiblePlayingFrames == 0, session.silentPlayingFrames > tapRate * 8 {
            teardownCapture()
            emit(.captureStopped(id: start.id, trackKey: start.trackKey, "silent"))
        } else if !session.wantsMoreAudio && tap != nil {
            teardownCapture()
            emit(.captureStopped(id: start.id, trackKey: start.trackKey, "realtime-done"))
        }
        drains += 1
        if start.fullSong, drains % 8 == 0 {
            // 界面上的「已采到」:待交区里有的 + 这一遍采到的声音够对齐的行。
            let total = Double(max(1, start.lines.count))
            let have = Set(pendingRecord?.lines.keys.map { $0 } ?? []).union(session.coverableKeys())
            emit(.progress(id: start.id, trackKey: start.trackKey, min(1, Double(have.count) / total)))
        }
        cpuSeconds += Self.threadCPUSeconds() - cpu0
        wallSeconds += ProcessInfo.processInfo.systemUptime - w0
        publishDebug()
    }

    private func publishDebug() {
        var state = session?.debugState ?? [:]
        state["capturing"] = tap != nil
        state["tapRate"] = tapRate
        let elapsed = Date().timeIntervalSince(sessionStartedAt)
        state["cpuSeconds"] = (cpuSeconds * 1000).rounded() / 1000
        state["cpuPercent"] = elapsed > 0 ? (cpuSeconds / elapsed * 1000).rounded() / 10 : 0
        state["modelsLoaded"] = [mdx != nil ? AudioAlignModelStore.separatorID : nil].compactMap { $0 } + Array(ctc.keys)
        state["pendingLines"] = pendingRecord?.lines.count ?? 0
        state["pendingPasses"] = pendingRecord?.passes ?? 0
        state["replaySeconds"] = recent.reduce(0) { $0 + $1.planes[0].count } / max(1, tapRate)
        emit(.debug(state))
    }

    private func emit(_ e: Event) { onEvent?(e) }

    /// 本线程用掉的 CPU 秒数(用户 + 系统),量对齐的开销用。Core ML 在 GPU / ANE 上的时间不算在里面。
    static func threadCPUSeconds() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let port = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1e6
            + Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1e6
    }
}
