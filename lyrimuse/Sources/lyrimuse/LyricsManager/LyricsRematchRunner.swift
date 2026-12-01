import LyrimuseCore
import SwiftUI

/// 这一刻有没有一轮「重新自动匹配」在跑。引擎一次只跑一轮,新请求先停掉在跑的那一轮:歌词管理和「搜索歌词…」窗口
/// 那两颗按钮据它互相让开,不然在一边点了会把另一边那首跑到一半的掐掉。
@MainActor
final class LyricsRematchActivity: ObservableObject {
    static let shared = LyricsRematchActivity()
    @Published private(set) var running = 0
    var isRunning: Bool { running > 0 }

    fileprivate func begin() { running += 1 }
    fileprivate func end() { running = max(0, running - 1) }
}

/// 「重新自动匹配」的发起与结论(见 LyricsRematch):请引擎对一首跑一轮重评、轮询进度、把结论翻成一句话。
/// 歌词管理详情页那颗按钮和搜索候选歌词面板那颗共用这一份,结论的说法只有一套。冠军按设置里的「匹配算法」
/// 由引擎选,换不换、写哪些字段跟后台重评是同一个函数(11 章决策 46)。
@MainActor
enum LyricsRematchRunner {
    /// 发请求、等结论。`isCurrent` 返回 false(调用方已经换代:换了歌、又点了一次)或者所在的任务被取消时返回 nil;
    /// 引擎那一轮不在这里叫停,要叫停的调用方拿自己的 `id` 去 `LyricsRematch.cancel`。请求写不出去、引擎丢了这一轮都给 `.failed`。
    static func run(key: String, id: String = UUID().uuidString, isCurrent: () -> Bool = { true },
                    onProgress: (_ sourcesDone: Int, _ sourcesTotal: Int) -> Void) async -> LyricsRematch.Line? {
        switch await perform(key: key, id: id, seed: nil, isCurrent: isCurrent, onProgress: onProgress) {
        case let .finished(conclusion)?: return LyricsRematch.line(for: conclusion)
        case .failed?: return .failed
        case nil: return nil
        }
    }

    /// 别的一轮在跑时,搜完自动聚合最多等它这么久,再等不到按 busy 说。
    static let aggregationWaitLimit: TimeInterval = 90

    /// 搜索面板搜完自动聚合(见 docs/research/lyrics-rewrite/23-search-sheet-aggregation.md):带着那一轮的种子文件请引擎聚合这一首、
    /// 等结论。引擎那一轮不联网,换不换、写什么同「重新自动匹配」,只是正文手改过 / 用的是导入文件时不动。`sources` 是交出去的能用的
    /// 来源数,换了词时结论说「已按搜到的 N 个来源自动聚合」(LyricsRematch.aggregationLine)。
    /// 别处一轮还在跑(歌词管理、别的窗口点了「重新自动匹配」:引擎一次只跑一轮,新请求会顶掉在跑的)时先等它跑完,
    /// 等过 `aggregationWaitLimit` 按 busy 说。`isCurrent` 返回 false 或任务被取消时返回 nil,引擎那一轮也叫停。
    /// 种子交出去之后归引擎删(用过就删);没交出去(等不到、换代、取消、请求写不出去)这里删。
    static func aggregate(key: String, seed: URL, sources: Int, id: String = UUID().uuidString,
                          isCurrent: () -> Bool = { true },
                          onProgress: (_ sourcesDone: Int, _ sourcesTotal: Int) -> Void) async -> LyricsRematch.Line? {
        let waitStarted = Date()
        while LyricsRematchActivity.shared.isRunning {
            guard Date().timeIntervalSince(waitStarted) < aggregationWaitLimit else {
                FileIO.remove(seed)
                return .busy
            }
            do { try await Task.sleep(nanoseconds: 400_000_000) } catch {
                FileIO.remove(seed)
                return nil
            }
            guard isCurrent() else {
                FileIO.remove(seed)
                return nil
            }
        }
        guard !Task.isCancelled, isCurrent() else {
            FileIO.remove(seed)
            return nil
        }
        // 任务被取消(换了歌、又搜了一轮、关窗)时叫停引擎那一轮:比如它还在等这首别处的搜索收尾,就不聚合了。引擎还没取走的种子
        // 一起删掉(取走了的删不删都一样:那边读完就删)。
        let outcome = await withTaskCancellationHandler {
            await perform(key: key, id: id, seed: seed, isCurrent: isCurrent, onProgress: onProgress)
        } onCancel: {
            LyricsRematch.cancel(id: id)
            FileIO.remove(seed)
        }
        switch outcome {
        case let .finished(conclusion)?: return LyricsRematch.aggregationLine(for: conclusion, sources: sources)
        case .failed?:
            // 引擎一直没接手(没在跑)或跑着跑着没了动静:种子多半还在,删掉(那边真取走了的话早删了)。
            FileIO.remove(seed)
            return .failed
        case nil:
            FileIO.remove(seed)
            return nil
        }
    }

    /// `perform` 等到的:结论,或者没拿到结论(请求写不出去、引擎一直没接手或跑着跑着没了动静)。
    private enum Wait {
        case finished(LyricsRematch.Conclusion)
        case failed
    }

    /// 发请求、等结论,`run` 和 `aggregate` 共用。返回 nil = 调用方不等了(换代、任务被取消)。带 `seed` 的请求写不出去时种子这里删。
    private static func perform(key: String, id: String, seed: URL?, isCurrent: () -> Bool,
                                onProgress: (_ sourcesDone: Int, _ sourcesTotal: Int) -> Void) async -> Wait? {
        guard LyricsRematch.request(id: id, key: key, seed: seed?.path) else {
            if let seed { FileIO.remove(seed) }
            return .failed
        }
        LyricsRematchActivity.shared.begin()
        defer { LyricsRematchActivity.shared.end() }
        let requestedAt = Date()
        while true {
            // 别写成 try?:任务被取消之后 sleep 立刻抛错,吞掉的话这个循环不再让出主线程,一直空转到引擎那一轮结束。
            do { try await Task.sleep(nanoseconds: 400_000_000) } catch { return nil }
            guard isCurrent() else { return nil }
            switch LyricsRematch.phase(id: id, status: LyricsRematch.current, requestedAt: requestedAt, now: Date()) {
            case .waiting:
                continue
            case let .running(sourcesDone, sourcesTotal):
                onProgress(sourcesDone, sourcesTotal)
            case .lost:
                return .failed
            case let .finished(conclusion):
                return .finished(conclusion)
            }
        }
    }

    /// 这一轮有没有改写这首的歌词:换了源、补上、同源换了版本,或者采纳了一份纯文本兜底(它的色调归在「没词」那档)。
    nonisolated static func rewroteLyrics(_ line: LyricsRematch.Line) -> Bool {
        line.tone == .changed || line == .plainText
    }

    nonisolated static func icon(_ tone: LyricsRematch.Tone) -> String {
        switch tone {
        case .changed: return "checkmark.circle.fill"
        case .unchanged: return "equal.circle"
        case .kept: return "hand.raised.fill"
        case .empty: return "text.badge.xmark"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    nonisolated static func tint(_ tone: LyricsRematch.Tone) -> Color {
        switch tone {
        case .changed: return .green
        case .unchanged: return .secondary
        case .kept, .empty, .failed: return .orange
        }
    }

    /// 结论那一句。
    static func text(_ line: LyricsRematch.Line) -> String {
        switch line {
        // 聚合管线下没有"得分"(引擎的 winner_score 恒为 0):结论只说正文取自谁、变了什么,不再报分数。
        case let .filled(source, _):
            return String(format: L10n.t("已补全歌词，正文取自「%@」"), sourceDisplayName(source))
        case let .switched(source, _, previous):
            return String(format: L10n.t("已重新聚合，正文改取自「%1$@」，原为「%2$@」"),
                          sourceDisplayName(source), sourceDisplayName(previous))
        case let .refreshed(source, _, text, timing):
            // 别说"更新的一份":只知道内容不一样,不知道哪份更新 —— 同一个源完全可能这一轮匹配到另一个版本。
            // 三句完整句子而不是拼接:中文的"都"和英文的语序都拼不出来(同 batchDeleteMessage 那条注释)。
            let template: String
            if text && timing {
                template = L10n.t("已重新聚合：正文仍取自「%@」，歌词正文和逐字时间轴均有变化，已更新为本轮结果")
            } else if timing {
                template = L10n.t("已重新聚合：正文仍取自「%@」，逐字时间轴有变化，已更新为本轮结果")
            } else {
                template = L10n.t("已重新聚合：正文仍取自「%@」，歌词正文有变化，已更新为本轮结果")
            }
            return String(format: template, sourceDisplayName(source))
        case let .unchanged(source, _):
            return String(format: L10n.t("已重新聚合：结果与现有歌词相同（正文取自「%@」）"), sourceDisplayName(source))
        case let .notDecidable(previous):
            if previous.isEmpty {
                return L10n.t("本轮有歌词源未应答，为避免误降级未作更换，可稍后重试")
            }
            return String(format: L10n.t("本轮「%@」未应答，为避免误降级未作更换，可稍后重试"), sourceDisplayName(previous))
        case let .keptWordTiming(previous):
            return String(format: L10n.t("本轮未找到逐字歌词，保留现有的「%@」（逐字），以免丢失逐字时间轴"),
                          sourceDisplayName(previous))
        case .instrumental:
            return L10n.t("有歌词源将这首歌曲标记为纯音乐，无可用的候选歌词")
        case .plainText:
            return L10n.t("未找到带时间戳的版本，已自动采用纯文本歌词（可在「歌词窗口」中查看）")
        case .noCandidate:
            return L10n.t("本轮无可用候选，保留现有歌词")
        case .offline:
            return L10n.t("网络可能不可用，本轮未找到任何候选")
        case .busy:
            return L10n.t("这首歌曲正在搜索中，或「自动匹配缺失歌词」/「重新匹配整个歌词库」正在进行，请稍后重试")
        case .missing:
            return L10n.t("这首歌曲已不在歌词库中")
        case .edited:
            return L10n.t("搜索期间这首歌曲被修改过，本轮结果未采用")
        case .failed:
            return L10n.t("本轮未得到结果，请重试")
        // 搜索面板搜完自动聚合那一轮才有的三句(LyricsRematch.aggregationLine)。
        case let .aggregated(sources):
            return String(format: L10n.plural("已按搜到的 %@ 个来源自动聚合", count: sources), sources.formatted())
        case .keptEdited:
            return L10n.t("这首的歌词手动改过，没有自动聚合")
        case .keptImported:
            return L10n.t("这首用的是导入的歌词，没有自动聚合")
        }
    }
}
