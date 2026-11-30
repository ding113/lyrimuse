import Combine
import LyrimuseCore
import SwiftUI

// 「搜索歌词 / 重新自动匹配 / 用外部编辑器改歌词」这几个动作的状态和它们说的那一句(07 章决策 112)。原先挂在旧歌词窗口
// 右下角那排图标上;旧窗口退役后,菜单栏面板的歌词管理格、外部编辑器、全局快捷键的提示还在用这几个单例。

/// 这几个动作说的那一句(重新匹配的结论、外部编辑器的回执),几秒后自己收掉;菜单栏面板歌词管理那一格显示它。引擎给了 undo_id
/// 时那一句带「撤销」,停 `LyricsEditUndo.offerSeconds`;别的一句顶掉它、换歌都作废(见 11 章决策 178)。
@MainActor
final class LyricsWindowActionNotes: ObservableObject {
    static let shared = LyricsWindowActionNotes()

    enum Tone {
        case info, success, warning, failure
    }

    struct Note: Equatable, Identifiable {
        let id = UUID()
        /// 说的是哪一首;已经换了歌时这一句前面带上歌名。
        let title: String
        let text: String
        let symbol: String
        let tint: Color
    }

    /// 那一句上「撤销」撤的那一笔。
    struct Undo {
        let id: String
        /// 撤销成功之后要做的(单曲偏移搬回去、外部编辑器按放回去的那份重新对齐)。
        var undone: (@MainActor () -> Void)?
    }

    @Published private(set) var note: Note?
    /// 只对此刻的 `note` 有效;post 一句新的就换掉。
    @Published private(set) var undo: Undo?
    @Published private(set) var undoing = false

    private var trackChange: AnyCancellable?

    private init() {
        // 换歌,「撤销」作废(那一句照留到时候自己收)。原先挂在旧歌词窗口说明条的 onChange 上,窗口没开就漏;放这里谁开着都算。
        trackChange = PlaybackCoordinator.shared.$title.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.dropUndo() } }
    }

    func post(title: String, text: String, symbol: String, tint: Color, seconds: Double, undo: Undo? = nil) {
        let note = Note(title: title, text: text, symbol: symbol, tint: tint)
        self.note = note
        self.undo = undo
        let shown = undo == nil ? seconds : max(seconds, LyricsEditUndo.offerSeconds)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(shown))
            guard let self, self.note?.id == note.id, !self.undoing else { return }
            self.note = nil
            self.undo = nil
        }
        guard let undo else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(LyricsEditUndo.offerSeconds))
            guard let self, self.undo?.id == undo.id, !self.undoing else { return }
            self.undo = nil
        }
    }

    func post(_ tone: Tone, title: String, text: String, undo: Undo? = nil) {
        switch tone {
        case .info: post(title: title, text: text, symbol: "info.circle", tint: .secondary, seconds: 6, undo: undo)
        case .success: post(title: title, text: text, symbol: "checkmark.circle.fill", tint: .green, seconds: 6, undo: undo)
        case .warning: post(title: title, text: text, symbol: "exclamationmark.circle.fill", tint: .orange, seconds: 10, undo: undo)
        case .failure: post(title: title, text: text, symbol: "exclamationmark.triangle.fill", tint: .orange, seconds: 10, undo: undo)
        }
    }

    /// 「撤销」作废(换歌),那一句照留。
    func dropUndo() {
        if undo != nil, !undoing { undo = nil }
    }

    /// 「撤销」:引擎核对那一笔之后没被动过,原样放回(见 11 章决策 177、178);成功说「已撤销」,失败说原因。
    func performUndo() async {
        guard let undo, !undoing, let title = note?.title else { return }
        undoing = true
        let result = await EnrichCacheStore.shared.undoEdit(undoID: undo.id)
        undoing = false
        self.undo = nil
        guard result.ok else {
            post(.failure, title: title, text: LyricsEditUndo.failureText(result))
            return
        }
        undo.undone?()
        post(.success, title: title, text: L10n.t("已撤销"))
    }

    /// 快捷键回声(`GlobalHotkeys.flashHint`):不带歌名,`seconds` 秒后收掉。见 07 章决策 132。
    func flashHint(_ text: String, symbol: String, seconds: Double) {
        post(title: "", text: text, symbol: symbol, tint: .secondary, seconds: seconds)
    }

    func dismiss() {
        guard !undoing else { return }
        note = nil
        undo = nil
    }
}

/// 歌词窗口里那颗「重新自动匹配」:绑在点下去那一刻在放的那首(缓存 key),跟歌词管理、搜索面板同一个
/// `LyricsRematchRunner`。手动改过、标了纯音乐、调过单曲时间轴的先问一句。
@MainActor
final class LyricsWindowRematch: ObservableObject {
    static let shared = LyricsWindowRematch()

    struct Round: Equatable {
        let id: String
        let key: String
        let title: String
        var done = 0
        var total = 0
    }

    struct Confirm: Equatable, Identifiable {
        let id = UUID()
        let key: String
        let title: String
        let reasons: [String]
    }

    @Published private(set) var round: Round?
    /// 要先确认的那一轮;胶囊上的确认框绑它。
    @Published var confirm: Confirm?

    private init() {}

    /// 在跑就叫停;没在跑就对当前这首开一轮(要确认的先确认)。
    func toggle() {
        if let round {
            stop(round)
            return
        }
        guard let target = prepare() else { return }
        if target.reasons.isEmpty {
            start(key: target.key, title: target.title)
        } else {
            confirm = target
        }
    }

    /// 当前这首开一轮之前要先确认什么(`reasons` 为空 = 不用确认);查不到条目时发一句说明、返回 nil。
    /// 菜单栏面板也走这里,它在面板里行内确认,不经 `confirm`(那个绑着歌词窗口里的确认框)。
    func prepare() -> Confirm? {
        let playback = PlaybackCoordinator.shared
        let title = playback.title
        guard !title.isEmpty else { return nil }
        guard let stored = EnrichCacheReader.storedEntry(artist: playback.artist, title: title, album: playback.album) else {
            // 歌词库正在重读时查不到不代表没有记录。
            if EnrichCacheReader.isCurrent {
                LyricsWindowActionNotes.shared.post(.warning, title: title,
                                                    text: L10n.t("歌词库中尚无这首歌曲的记录，可先通过「搜索歌词」查找"))
            } else {
                EnrichCacheReader.refreshIfNeeded()
                LyricsWindowActionNotes.shared.post(.info, title: title, text: L10n.t("歌词库正在刷新，请稍后重试"))
            }
            return nil
        }
        var reasons: [String] = []
        if stored.manualLyrics {
            reasons.append(L10n.t("这首歌曲的歌词经过手动修改或选定，更换后将被覆盖"))
        }
        if stored.instrumental {
            reasons.append(L10n.t("这首歌曲已标为纯音乐，找到歌词后将取消该标记"))
        } else if playback.trackLyricsOffsetMs != 0 {
            reasons.append(String(format: L10n.t("这首歌曲调整过歌词时间轴（%@），更换歌词后该校准可能失效"),
                                  AppSettings.signedSeconds(ms: playback.trackLyricsOffsetMs) + "s"))
        }
        return Confirm(key: stored.key, title: title, reasons: reasons)
    }

    func start(key: String, title: String) {
        guard round == nil else { return }
        let id = UUID().uuidString
        round = Round(id: id, key: key, title: title)
        Task {
            let line = await LyricsRematchRunner.run(key: key, id: id, isCurrent: { round?.id == id }) { done, total in
                guard var progress = round, progress.id == id, progress.done != done || progress.total != total else { return }
                progress.done = done
                progress.total = total
                round = progress
            }
            guard let line, round?.id == id else { return }
            round = nil
            if LyricsRematchRunner.rewroteLyrics(line) { PlaybackCoordinator.shared.refreshLyricsForCurrentTrack() }
            // 这一轮改了歌词选择时引擎在结论里给 undo_id,那一句带「撤销」。
            let undo = LyricsRematch.undoID(of: LyricsRematch.current, id: id).map { LyricsWindowActionNotes.Undo(id: $0) }
            LyricsWindowActionNotes.shared.post(
                title: title, text: LyricsRematchRunner.text(line), symbol: LyricsRematchRunner.icon(line.tone),
                tint: LyricsRematchRunner.tint(line.tone), seconds: line.tone == .changed ? 6 : 10, undo: undo)
        }
    }

    private func stop(_ round: Round) {
        LyricsRematch.cancel(id: round.id)
        self.round = nil
        LyricsWindowActionNotes.shared.post(.info, title: round.title, text: L10n.t("已停止重新匹配"))
    }
}
