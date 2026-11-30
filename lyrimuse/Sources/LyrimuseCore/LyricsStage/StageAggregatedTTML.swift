import Foundation

/// 歌词舞台的实时数据源优先用聚合管线写出的 TTML(引擎 `lyrimuse-lyrics-ttml/<name>.ttml`,条目 `lyrics_aggregation.ttml`
/// 指着它):对唱的演唱者、背景人声、逐字时间、译文和读音都在里面,比从旧的 LRC + YRC 正文反推(`StageLegacyBridge`)完整。
///
/// 只认正在播的那一首(`PlayingEntrySnapshot`,引擎给当前曲写的单条完整快照),而且要跟屏幕上已经在显示的那份对得上
/// (行数相同、绝大多数行的正文一样)才换:快照可能还是上一首的、用户刚手改过还没重写快照,对不上就留着旧的那份。
/// 读文件、解析都不在主线程(调用方放后台队列)。
public enum StageAggregatedTTML {
    /// 读正在播的那一首的聚合 TTML。`expectedLineTexts` 是屏幕上那份(旧桥接出来的)每行正文;对不上返回 nil。
    public static func load(matching expectedLineTexts: [String],
                            snapshotURL: URL = PlayingEntrySnapshot.url,
                            configDir: URL = LyrimusePaths.configDir) -> StageDocument? {
        guard !expectedLineTexts.isEmpty,
              let snapshot = PlayingEntrySnapshot.read(at: snapshotURL),
              let aggregation = snapshot.entry["lyrics_aggregation"] as? [String: Any],
              let relative = aggregation["ttml"] as? String, !relative.isEmpty,
              let url = resolve(relative, in: configDir),
              let data = FileIO.read(url),
              let document = try? StageTTMLParser.parse(data: data) else { return nil }
        return matches(document, expectedLineTexts: expectedLineTexts) ? document : nil
    }

    /// 条目里写的是相对数据目录的路径;不许跳出数据目录(`..`、绝对路径一律不认)。纯函数,selftest 覆盖。
    public static func resolve(_ relative: String, in configDir: URL) -> URL? {
        guard !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else { return nil }
        return configDir.appendingPathComponent(relative)
    }

    /// 行数相同,且至少 90% 的行去掉空白、不分大小写后正文相同,才算同一份歌词。纯函数,selftest 覆盖。
    public static func matches(_ document: StageDocument, expectedLineTexts: [String]) -> Bool {
        guard document.lines.count == expectedLineTexts.count, !expectedLineTexts.isEmpty else { return false }
        func norm(_ s: String) -> String {
            s.lowercased().unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
                .map(String.init).joined()
        }
        let same = zip(document.lines, expectedLineTexts).filter { norm($0.text) == norm($1) }.count
        return Double(same) >= Double(expectedLineTexts.count) * 0.9
    }
}
