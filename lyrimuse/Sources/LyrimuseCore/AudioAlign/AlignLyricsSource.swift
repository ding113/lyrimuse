import Foundation

/// 对齐用的歌词:正在播的那一首的聚合 TTML(引擎 `lyrics_aggregation.ttml`),外加交给引擎时要带的 key、相对路径、
/// 文件字节的 sha256(每次请求现算:引擎并过音频之后 TTML 会被重写、sha 会变)。跟 `StageAggregatedTTML.load` 同一个判据:
/// 只认正在播的那一首、而且跟屏幕上那份对得上。读文件、解析都不在主线程。
public struct AlignLyricsSource: Sendable {
    public var entryKey: String
    /// `lyrics_aggregation.ttml` 原值(相对数据目录)。
    public var ttmlPath: String
    public var ttmlSHA256: String
    public var document: StageDocument
    /// `lyrics_aggregation.audio`(引擎写的仲裁摘要);没对过音频是 nil。
    public var audioApplied: Bool?
    public var audioCapturedAt: String?
    /// 条目是用户手改的歌词(`manual_lyrics`)——引擎会以 `user-lyrics` 拒收,不用白算。
    public var userLyrics: Bool

    public static func load(matching expectedLineTexts: [String], snapshotURL: URL = PlayingEntrySnapshot.url,
                            configDir: URL = LyrimusePaths.configDir) -> AlignLyricsSource? {
        guard !expectedLineTexts.isEmpty,
              let snapshot = PlayingEntrySnapshot.read(at: snapshotURL),
              let aggregation = snapshot.entry["lyrics_aggregation"] as? [String: Any],
              let relative = aggregation["ttml"] as? String, !relative.isEmpty,
              let url = StageAggregatedTTML.resolve(relative, in: configDir),
              let data = FileIO.read(url),
              let document = try? StageTTMLParser.parse(data: data),
              StageAggregatedTTML.matches(document, expectedLineTexts: expectedLineTexts) else { return nil }
        let audio = aggregation["audio"] as? [String: Any]
        return AlignLyricsSource(entryKey: snapshot.key, ttmlPath: relative, ttmlSHA256: AudioAlignmentFile.sha256Hex(data),
                                 document: document, audioApplied: audio?["applied"] as? Bool,
                                 audioCapturedAt: audio?["captured_at"] as? String,
                                 userLyrics: snapshot.entry["manual_lyrics"] as? Bool ?? false)
    }

    /// 文档里要对齐的行:有主唱文字、有时间(整页纯文本不对齐)。先验 = 文本时间 − `lyricsOffsetMs`(换到歌曲时间)。
    public static func lines(of document: StageDocument, lyricsOffsetMs: Double) -> [AlignLineInput] {
        guard document.timing != .none else { return [] }
        return document.lines.compactMap { line in
            let syllables = line.main.map { AlignSyllableText(text: $0.text, spaceAfter: $0.spaceAfter) }
            guard syllables.contains(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
            let start = Double(line.mainBeginMs) - lyricsOffsetMs
            let end = Double(max(line.mainEndMs, line.mainBeginMs + 200)) - lyricsOffsetMs
            return AlignLineInput(key: line.key, syllables: syllables, priorStartMs: start, priorEndMs: end)
        }
    }
}
