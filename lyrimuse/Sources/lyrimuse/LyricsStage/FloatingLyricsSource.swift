import AppKit
import Combine
import LyrimuseCore

/// 悬浮歌词的数据源:有歌词时就是 `StageLiveSource`(桥接出的整首歌,对得上时换成聚合 TTML);这一首没有能显示的歌词时,换成
/// 一句状态 —— 广告中、口白、纯音乐、暂无歌词、歌词引擎未运行、网络连接失败、搜索歌词中…(判定链同菜单栏面板那一行,
/// Core `LyricsLineDisplay`,顺序由 selftest 钉着)。状态那一句也走同一条管线画(同样的字、同样的弥散阴影),场景认出
/// 是状态文档(`timing == .none` 且有一行)后整体压暗一点、不做逐字填色。
///
/// 只有纯文本(没有时间戳)的歌:悬浮歌词只放正在唱的那一句,纯文本没有「这一句」,所以**不**拿它的第一行当歌词摆着
/// (摆着不动的一句像是卡住了),而是写一句状态「纯文本（无时间戳）」,告诉用户歌词在,只是没有时间轴(去歌词窗口看整页)。
/// 开着「纯音乐/无歌词时隐藏」时照旧藏起来(判据是 `currentTrackHasNoLyrics`,纯文本的歌也算没有能同步的歌词)。
@MainActor
final class FloatingLyricsSource: StageSource {
    let live: StageLiveSource
    private(set) var document: StageDocument = .empty
    private(set) var documentVersion = 0
    var artwork: CGImage? { live.artwork }
    var artworkVersion: Int { live.artworkVersion }
    private var lastLiveVersion = -1
    private var status: String?
    private var cancellables: [AnyCancellable] = []

    init(live: StageLiveSource) {
        self.live = live
        let p = PlaybackCoordinator.shared
        // 任何一项变了都在下一拍重判(下一拍读到的才是新值,@Published 在 willSet 时就发)。
        let changes: [AnyPublisher<Void, Never>] = [
            p.$isPlayingNow.map { _ in () }.eraseToAnyPublisher(),
            p.$hasLyricsContent.map { _ in () }.eraseToAnyPublisher(),
            p.$isCurrentTrackInstrumental.map { _ in () }.eraseToAnyPublisher(),
            p.$currentTrackHasNoLyrics.map { _ in () }.eraseToAnyPublisher(),
            p.$engineNetworkDown.map { _ in () }.eraseToAnyPublisher(),
            p.$engineNotRunning.map { _ in () }.eraseToAnyPublisher(),
            p.$isRadioTalkBreak.map { _ in () }.eraseToAnyPublisher(),
            p.$isCurrentTrackAdBreak.map { _ in () }.eraseToAnyPublisher(),
            p.$currentTrackPlainLyrics.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refresh() }
            .store(in: &cancellables)
        refresh()
    }

    func sample(now: CFTimeInterval) -> StageSourceSample {
        if live.documentVersion != lastLiveVersion { refresh() }
        return live.sample(now: now)
    }

    /// 有歌词用歌词;没有时按判定链出一句状态(没有可说的就空着)。
    private func refresh() {
        lastLiveVersion = live.documentVersion
        let p = PlaybackCoordinator.shared
        let lines = live.document.lines
        let display = LyricsLineDisplay.resolve(
            hasWordTiming: lines.contains { !$0.lineSynced }, hasCurrentLine: !lines.isEmpty,
            isAdBreak: p.isCurrentTrackAdBreak, isRadioTalk: p.isRadioTalkBreak,
            isInstrumental: p.isCurrentTrackInstrumental, hasNoLyrics: p.currentTrackHasNoLyrics,
            engineNotRunning: p.engineNotRunning, networkDown: p.engineNetworkDown,
            hasLyricsContent: p.hasLyricsContent || !lines.isEmpty, isPlaying: p.isPlayingNow)
        let text: String?
        switch display {
        case .words, .plain: text = nil
        case .adBreak: text = L10n.t("广告中")
        case .radioTalk: text = L10n.t("口白")
        case .instrumental: text = L10n.t("纯音乐")
        case .noLyrics: text = p.currentTrackPlainLyrics.isEmpty ? L10n.t("暂无歌词") : L10n.t("纯文本（无时间戳）")
        case .engineNotRunning: text = L10n.t("歌词引擎未运行")
        case .networkDown: text = L10n.t("网络连接失败")
        case .searching: text = L10n.t("搜索歌词中…")
        case .idle: text = nil
        }
        if let text, lines.isEmpty || display == .adBreak || display == .radioTalk {
            guard text != status || document.lines.first?.text != text else { return }
            status = text
            document = Self.statusDocument(text)
            documentVersion += 1
        } else if status != nil || document != live.document {
            status = nil
            document = live.document
            documentVersion += 1
        }
    }

    /// 一句状态:整句一个音节、按行计时、从 0 一直亮到很久以后(时钟走到哪儿都在),`timing = .none` 让场景认出它是状态。
    static func statusDocument(_ text: String) -> StageDocument {
        let line = StageLine(index: 0, key: "status", beginMs: 0, endMs: 86_400_000, lineSynced: true,
                             main: [StageSyllable(text: text, beginMs: 0, endMs: 86_400_000)])
        return StageDocument(timing: .none, lines: [line])
    }
}
