import Foundation

/// 「搜索候选歌词」面板搜完自动聚合(见 docs/research/lyrics-rewrite/23-search-sheet-aggregation.md):一轮多轮搜索正常搜完、有能用的
/// 候选时,把这一轮的全部候选交给引擎聚合,按「重新自动匹配」的规矩写回(`LyricsRematch` 带 seed 的那一轮),不用点「采用此候选」。
/// 这里是面板那一侧要不要交的判断。放在 LyrimuseCore 为的是能测:面板在 App target 里,selftest 够不着。
public enum LyricsSearchAggregation {
    /// 一条搜索结果里决定它能不能交给聚合的那几样。
    public struct Candidate: Equatable, Sendable {
        public let source: String
        public let score: Int
        /// 评分时被排除(打分明细第一项是排除原因),同面板「不可用」那一组。
        public let rejected: Bool
        public let hasLyrics: Bool

        public init(source: String, score: Int, rejected: Bool, hasLyrics: Bool) {
            self.source = source
            self.score = score
            self.rejected = rejected
            self.hasLyrics = hasLyrics
        }
    }

    /// 能交给聚合的有几个来源(按来源去重):分数不为负、没被排除、有正文。纯文本那几条分数是 -1,不算。
    public static func usableSources(_ candidates: [Candidate]) -> Int {
        Set(candidates.filter { $0.score >= 0 && !$0.rejected && $0.hasLyrics }.map(\.source)).count
    }

    public enum Decision: Equatable, Sendable {
        /// 交给引擎聚合;`sources` 是能用的来源数(结论那一句「已按搜到的 N 个来源自动聚合」)。
        case aggregate(sources: Int)
        /// 一个能用的都没有,不聚合(空状态那几句在说为什么)。
        case nothingUsable
        /// 这一轮搜索期间用户在面板里自己动过这一首(采用了候选、标 / 撤纯音乐、撤销了一笔、点了「重新自动匹配」),
        /// 或者这一刻正在动:以用户为准,这一轮不聚合。
        case userActed
    }

    /// 搜完要不要聚合。只在这一轮正常搜完(子进程退出码 0、没被停、收到了最后那一行、种子写成了)时问。纯函数,selftest 覆盖。
    public static func decision(_ candidates: [Candidate], userActed: Bool) -> Decision {
        if userActed { return .userActed }
        let sources = usableSources(candidates)
        return sources > 0 ? .aggregate(sources: sources) : .nothingUsable
    }
}
