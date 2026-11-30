import AppKit
import Combine
import LyrimuseCore
import os

/// 一帧要的播放状态:歌词时间(毫秒,已含歌词偏移、已减输出延迟)、速率、在不在走。
struct StageSourceSample {
    var timeMs: Double
    var rate: Double
    var playing: Bool
    /// 实时音频对齐给的整首修正(毫秒)。`timeMs` 里不含它:宿主经时钟的外部修正入口渐进叠上去,画面不跳。
    var audioCorrectionMs: Double = 0
}

/// 歌词舞台的数据源:文档(换歌时换)、封面、每帧的播放位置。
@MainActor
protocol StageSource: AnyObject {
    var document: StageDocument { get }
    /// 文档换了就加一。
    var documentVersion: Int { get }
    var artwork: CGImage? { get }
    var artworkVersion: Int { get }
    func sample(now: CFTimeInterval) -> StageSourceSample
}

/// 调试数据源:一份 TTML(或内存里的文档)加一个模拟时钟,从 `startMs` 起走,或者停在那一刻。
@MainActor
final class StageFileSource: StageSource {
    private(set) var document: StageDocument
    private(set) var documentVersion = 1
    private(set) var artwork: CGImage?
    private(set) var artworkVersion = 1
    private var anchorMs: Double
    private var anchorWall: CFTimeInterval
    private(set) var paused: Bool
    var rate: Double = 1

    init(document: StageDocument, startMs: Double, paused: Bool, artwork: CGImage?) {
        self.document = document
        self.anchorMs = startMs
        self.anchorWall = CACurrentMediaTime()
        self.paused = paused
        self.artwork = artwork
    }

    func sample(now: CFTimeInterval) -> StageSourceSample {
        let t = paused ? anchorMs : anchorMs + (now - anchorWall) * 1000 * rate
        return StageSourceSample(timeMs: t, rate: rate, playing: !paused)
    }

    func seek(toMs ms: Double) {
        anchorMs = ms
        anchorWall = CACurrentMediaTime()
    }

    func setPaused(_ p: Bool) {
        let now = CACurrentMediaTime()
        anchorMs = sample(now: now).timeMs
        anchorWall = now
        paused = p
    }

    func setDocument(_ doc: StageDocument) {
        document = doc
        documentVersion += 1
    }

    func setArtwork(_ image: CGImage?) {
        artwork = image
        artworkVersion += 1
    }
}

/// 跟随真实播放:歌词先按现有同步引擎给歌词窗口的整首歌建(`PlaybackCoordinator.allLines`,经 `StageLegacyBridge`),
/// 再到后台去读聚合管线给这首写的 TTML(`StageAggregatedTTML`):对得上就换成它(演唱者、背景人声、逐字时间、译文和读音
/// 都更完整),对不上或没有(手改过、旧版本选定的)就一直用桥接那份。位置来自进度锚点外推加歌词偏移(`lyricsTimelineMs`),
/// 再减输出设备延迟。
///
/// 歌词窗口还要两样整页才有的东西(`includesPageExtras`):没有能同步的版本、只有纯文本时,交没有时间轴的整页
/// (`StageLegacyBridge.plainDocument`,舞台静态排);整首歌末尾的创作者名单(聚合 TTML 自带的优先,没有时用引擎那份
/// `currentTrackSongwriters`)。悬浮歌词只放正在唱的那一句,不要这两样。
@MainActor
final class StageLiveSource: StageSource {
    private static let logger = Logger(subsystem: "io.github.ding113.cantilena", category: "lyrics-stage")
    private static let latencyQueue = DispatchQueue(label: "io.github.ding113.cantilena.stage-latency", qos: .utility)
    /// 读聚合 TTML(读文件 + 解析)的后台队列;换歌时只认最后一次(`ttmlGeneration`)。
    private static let ttmlQueue = DispatchQueue(label: "io.github.ding113.cantilena.stage-ttml", qos: .userInitiated)
    private var ttmlGeneration = 0
    private(set) var document: StageDocument = .empty
    private(set) var documentVersion = 0
    private(set) var artwork: CGImage?
    private(set) var artworkVersion = 0
    private var cancellables: [AnyCancellable] = []
    private var latencyMs: Double = 0
    private var latencyTimer: Timer?
    var compensatesOutputLatency: Bool
    /// 广告、电台口白期间交空文档(`blanksDuringBreaks` 开着时):这时 `allLines` 还是上一首的,整段列表不能接着滚上一首的词。
    private var onBreak = false
    private var latestLines: [LyricsWindowLine] = []
    private let includesPageExtras: Bool
    private var latestPlainLyrics = ""
    private var latestSongwriters: [String] = []

    /// - Parameters:
    ///   - blanksDuringBreaks: 广告、电台口白期间文档换成空的(歌词窗口要它;悬浮歌词自己在 `FloatingLyricsSource` 里处理)。
    ///   - includesPageExtras: 纯文本整页、末尾创作者名单(歌词窗口要;见类型头注)。
    init(compensatesOutputLatency: Bool, blanksDuringBreaks: Bool = false, includesPageExtras: Bool = false) {
        self.compensatesOutputLatency = compensatesOutputLatency
        self.includesPageExtras = includesPageExtras
        let coordinator = PlaybackCoordinator.shared
        coordinator.$allLines
            .receive(on: DispatchQueue.main)
            .sink { [weak self] lines in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.latestLines = lines
                    if !self.onBreak { self.rebuild(from: lines) }
                }
            }
            .store(in: &cancellables)
        if includesPageExtras {
            coordinator.$currentTrackPlainLyrics.combineLatest(coordinator.$currentTrackSongwriters)
                .map { PageExtras(plain: $0, songwriters: $1) }
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] extras in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.latestPlainLyrics = extras.plain
                        self.latestSongwriters = extras.songwriters
                        if !self.onBreak { self.rebuild(from: self.latestLines) }
                    }
                }
                .store(in: &cancellables)
        }
        if blanksDuringBreaks {
            coordinator.$isCurrentTrackAdBreak.combineLatest(coordinator.$isRadioTalkBreak)
                .map { $0 || $1 }
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] onBreak in
                    MainActor.assumeIsolated { self?.setOnBreak(onBreak) }
                }
                .store(in: &cancellables)
        }
        coordinator.$highResArtworkImage.combineLatest(coordinator.$artworkImage)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] high, low in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let image = (high ?? low)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    if image !== self.artwork {
                        self.artwork = image
                        self.artworkVersion += 1
                    }
                }
            }
            .store(in: &cancellables)
        refreshLatency()
        // 输出设备延迟问 CoreAudio,可能同步等 coreaudiod:放后台,隔几秒问一次就够(换设备时会变)。
        latencyTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshLatency() }
        }
    }

    deinit {
        latencyTimer?.invalidate()
    }

    private func refreshLatency() {
        Self.latencyQueue.async { [weak self] in
            let secs = AudioOutputRoute.outputLatencySecs() ?? 0
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.latencyMs = max(0, min(1000, secs * 1000)) }
            }
        }
    }

    private func setOnBreak(_ value: Bool) {
        guard value != onBreak else { return }
        onBreak = value
        if value {
            ttmlGeneration += 1
            document = .empty
            documentVersion += 1
        } else {
            rebuild(from: latestLines)
        }
    }

    private struct PageExtras: Equatable {
        let plain: String
        let songwriters: [String]
    }

    private func rebuild(from lines: [LyricsWindowLine]) {
        let duration = PlaybackCoordinator.shared.anchor?.durationMs
        if lines.isEmpty, includesPageExtras, let page = StageLegacyBridge.plainDocument(latestPlainLyrics) {
            // 只有纯文本:没有时间轴的整页,不去读聚合 TTML(那是给能同步的版本的)。
            ttmlGeneration += 1
            document = page
            documentVersion += 1
            Self.logger.notice("lyrics-stage: plain page lines=\(page.lines.count, privacy: .public)")
            return
        }
        var bridged = StageLegacyBridge.document(from: lines, durationMs: duration)
        let songwriters = includesPageExtras ? latestSongwriters : []
        bridged.songwriters = songwriters
        document = bridged
        documentVersion += 1
        Self.logger.notice("lyrics-stage: live document lines=\(self.document.lines.count, privacy: .public)")
        ttmlGeneration += 1
        let generation = ttmlGeneration
        let expected = bridged.lines.map(\.text)
        guard !expected.isEmpty else { return }
        Self.ttmlQueue.async { [weak self] in
            guard let aggregated = StageAggregatedTTML.load(matching: expected) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, generation == self.ttmlGeneration else { return }
                    var doc = aggregated
                    if doc.durationMs == nil { doc.durationMs = duration }
                    // 末尾名单:TTML 自带的(Apple 的 <songwriters>)优先;悬浮歌词不要这一块。
                    if !self.includesPageExtras { doc.songwriters = [] } else if doc.songwriters.isEmpty { doc.songwriters = songwriters }
                    self.document = doc
                    self.documentVersion += 1
                    Self.logger.notice("lyrics-stage: aggregated ttml lines=\(doc.lines.count, privacy: .public) agents=\(doc.agents.count, privacy: .public)")
                }
            }
        }
    }

    func sample(now: CFTimeInterval) -> StageSourceSample {
        let coordinator = PlaybackCoordinator.shared
        // 歌词时间轴里已经叠了实时音频对齐的会话修正(所有表面共用一个数,见 LocalPlaybackSource.setAudioAlignmentCorrection);
        // 舞台把它减掉、单独交给时钟的外部修正入口渐进生效,不然一改就是一次硬跳。
        let audio = Double(LocalPlaybackSource.shared.currentAudioAlignmentCorrectionMs)
        let raw = Double(coordinator.lyricsTimelineMs()) - audio
        let latency = compensatesOutputLatency ? latencyMs : 0
        return StageSourceSample(timeMs: raw - latency, rate: coordinator.anchor?.rate ?? 1,
                                 playing: coordinator.lyricsClockRunning, audioCorrectionMs: audio)
    }
}
