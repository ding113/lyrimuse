import Foundation
import LyrimuseCore

// 聚合管线接进界面的那几块纯逻辑:「系统录音权限」的状态映射、条目上 lyrics_aggregation 的解码与排列、
// 歌词舞台换用聚合 TTML 前的对得上判据。界面本身(设置页那一行、「聚合来源」弹窗)在 App target 里,这里只钉 Core。
func runAggregationUITests() {
    // ---- 系统录音权限:TCCAccessPreflight 的返回值 ----
    do {
        typealias A = SystemAudioCaptureAuthorization
        expectEqual(A.fromPreflight(0), .granted, "系统录音权限: 0 = 已授权")
        expectEqual(A.fromPreflight(1), .denied, "系统录音权限: 1 = 已拒绝")
        expectEqual(A.fromPreflight(2), .notDetermined, "系统录音权限: 2 = 没问过")
        expectEqual(A.fromPreflight(-1), .notDetermined, "系统录音权限: 别的值按没问过(点按钮会去请求,不会误报已授权)")
        // 本机能不能查到不定(看系统),但绝不能是「不支持」—— 跑 selftest 的机器都是 macOS 14.2+。
        expectEqual(SystemAudioCaptureTCC.preflight() == .unsupported, false, "系统录音权限: macOS 14.2+ 上不报「需要更高版本」")
    }

    // ---- lyrics_aggregation 解码 ----
    do {
        typealias R = LyricsAggregationRecord
        let raw: [String: Any] = [
            "pipeline": 1, "at": "2026-11-29T15:04:05Z", "text_source": "applemusic", "time_base": "qq",
            "features": [
                ["name": "text", "source": "applemusic"],
                ["name": "lineTiming", "source": "qq"],
                ["name": "syllable_timing", "source": "qq", "coverage": 0.93],
                ["name": "translation", "source": "netease", "lang": "zh-Hans", "coverage": 1.0],
                ["name": "speakers", "source": "amll"],
                ["name": "futureFeature", "source": "x"],
            ],
            "candidates": [
                ["source": "soda", "status": "rejected", "reason": "duration-overshoot", "lines": 40],
                ["source": "qq", "status": "aligned", "offset_ms": -221, "line_match": 0.97, "lines": 42, "syllables": true],
                ["source": "applemusic", "status": "text-base", "lines": 42, "syllables": true],
            ],
            "audio": NSNull(),
            "ttml": "lyrimuse-lyrics-ttml/abc.ttml",
            "unknown_field_from_newer_engine": ["x": 1],
        ]
        let record = R.decode(raw)
        expectEqual(record != nil, true, "聚合记录: 解得出来(多出来的字段忽略)")
        expectEqual(record?.textSource, "applemusic", "聚合记录: 正文来源")
        expectEqual(record?.feature(.lineTiming)?.source, "qq", "聚合记录: lyricsagg 的 camelCase 名字认得")
        expectEqual(record?.feature(.syllableTiming)?.coverage, 0.93, "聚合记录: snake_case 的旧写法也认得")
        expectEqual(record?.feature(.agents)?.source, "amll", "聚合记录: speakers 归到演唱者")
        expectEqual(record?.features?.count, 6, "聚合记录: 不认识的种类留在原始列表里,只是不展示")
        expectEqual(record?.orderedCandidates.map(\.source), ["applemusic", "qq", "soda"], "聚合记录: 正文基准在前、对上的其次、剔除的最后")
        expectEqual(record?.orderedCandidates.first?.isTextBase, true, "聚合记录: 正文基准")
        expectEqual(record?.candidates?.first { $0.source == "qq" }?.offsetMs, -221, "聚合记录: 偏移按 offset_ms 解")
        expectEqual(record?.audio == nil, true, "聚合记录: audio 为 null 时是 nil(还没做过音频对齐)")
        let aligned = R.decode(["audio": ["model": "dolphin+mdx", "captured_at": "2026-11-29T20:00:00Z", "applied": true,
                                          "offset_ms": -80, "blocks": 1, "verdicts": ["audio": 30, "text": 4]]])
        expectEqual(aligned?.audio?.audioLines, 30, "聚合记录: 音频摘要里用了音频时间的行数")
        expectEqual(aligned?.audio?.textLines, 4, "聚合记录: 保留文本时间的行数")
        expectEqual(aligned?.audio?.offsetMs, -80, "聚合记录: 整体偏移")
        expectEqual(record?.generatedAt != nil, true, "聚合记录: 合成时刻解得出")
        let fractional = R.decode(["at": "2026-11-29T15:04:05.123Z"])?.generatedAt
        expectEqual(fractional != nil, true, "聚合记录: 带毫秒的时刻也解得出")
        expectEqual(R.decode(nil) == nil && R.decode("text") == nil, true, "聚合记录: 不是对象时为 nil")

        // 逐音节层(docs/research/lyrics-rewrite/21-syllable-layer.md):条目里写 subword_timing,lyricsagg 写 subwordTiming,
        // 都归到「逐音节时间」;逐字层的几个旧名字照旧是逐字,不会被认成逐音节。候选多一个可选的 subword 键。
        let subRaw: [String: Any] = [
            "pipeline": 2,
            "features": [
                ["name": "syllables", "source": "applemusic"],
                ["name": "subword_timing", "source": "amll", "coverage": 0.6],
                ["name": "subwordTiming", "source": "applemusic"],
            ],
            "candidates": [
                ["source": "amll", "status": "aligned", "syllables": true, "subword": true],
            ],
        ]
        let sub = R.decode(subRaw)
        expectEqual(sub?.feature(.subwordTiming)?.source, "amll", "聚合记录: 逐音节那一项认得(同一种出现多次取第一条)")
        expectEqual(sub?.feature(.subwordTiming)?.coverage, 0.6, "聚合记录: 逐音节的覆盖率")
        expectEqual(sub?.feature(.syllableTiming)?.source, "applemusic", "聚合记录: 逐字那一项不受影响")
        expectEqual(R.Kind(engineName: "subwordTiming"), R.Kind.subwordTiming, "聚合记录: lyricsagg 的写法认成逐音节")
        expectEqual(R.Kind(engineName: "syllables"), R.Kind.syllableTiming, "聚合记录: 逐字层的旧名字不会被认成逐音节")
        expectEqual(R.Kind(engineName: "syllable_timing"), R.Kind.syllableTiming, "聚合记录: snake_case 的逐字照旧是逐字")
        expectEqual(sub?.candidates?.first?.subword, true, "聚合记录: 候选的 subword 键")
        expectEqual(record?.candidates?.first { $0.source == "qq" }?.subword == nil, true, "聚合记录: 老记录没有 subword 键时为 nil")
        let kinds = R.Kind.allCases
        expectEqual(kinds.firstIndex(of: .subwordTiming), kinds.firstIndex(of: .syllableTiming).map { $0 + 1 },
                    "聚合记录: 「逐音节时间」紧跟在「逐字时间」后面")

        // 背景人声按行从几家挑(06 章 §13):主来源之外各家各取了几行记在 others 里;老记录没有这个键。
        let mixedRaw: [String: Any] = [
            "features": [
                ["name": "background", "source": "applemusic", "note": "mixed:applemusic,netease,qq",
                 "others": [["source": "netease", "lines": 3], ["source": "qq", "lines": 1]]],
            ],
        ]
        let mixed = R.decode(mixedRaw)?.feature(.backgroundVocals)
        expectEqual(mixed?.source, "applemusic", "聚合记录: 背景人声的主来源")
        expectEqual(mixed?.others?.map(\.source), ["netease", "qq"], "聚合记录: others 按引擎给的次序")
        expectEqual(mixed?.others?.first?.lines, 3, "聚合记录: others 的行数")
        expectEqual(record?.feature(.syllableTiming)?.others == nil, true, "聚合记录: 没有 others 键时为 nil")
    }

    // ---- 歌词舞台换用聚合 TTML 的判据 ----
    do {
        typealias T = StageAggregatedTTML
        func doc(_ texts: [String]) -> StageDocument {
            StageDocument(timing: .word, lines: texts.enumerated().map { i, t in
                StageLine(index: i, key: "L\(i)", beginMs: i * 1000, endMs: i * 1000 + 900, agentID: nil, lineSynced: false,
                          main: [StageSyllable(text: t, beginMs: i * 1000, endMs: i * 1000 + 900, spaceAfter: false)],
                          background: [], translation: nil, transliteration: nil)
            })
        }
        let texts = (0..<10).map { "alpha bravo \($0)" }
        expectEqual(T.matches(doc(texts), expectedLineTexts: texts), true, "舞台 TTML: 同一份歌词对得上")
        expectEqual(T.matches(doc(texts), expectedLineTexts: texts.map { $0.uppercased().replacingOccurrences(of: " ", with: "  ") }), true,
                    "舞台 TTML: 大小写、空白不同照样算同一份")
        var oneOff = texts; oneOff[3] = "charlie"
        expectEqual(T.matches(doc(texts), expectedLineTexts: oneOff), true, "舞台 TTML: 十行里一行不同(手改了一个字)仍算同一份")
        var twoOff = oneOff; twoOff[7] = "delta"
        expectEqual(T.matches(doc(texts), expectedLineTexts: twoOff), false, "舞台 TTML: 两行以上不同就不换")
        expectEqual(T.matches(doc(texts), expectedLineTexts: Array(texts.dropLast())), false, "舞台 TTML: 行数不同(上一首的快照)不换")
        expectEqual(T.matches(doc([]), expectedLineTexts: []), false, "舞台 TTML: 空的不换")
        let base = URL(fileURLWithPath: "/tmp/cfg")
        expectEqual(T.resolve("lyrimuse-lyrics-ttml/a.ttml", in: base)?.path, "/tmp/cfg/lyrimuse-lyrics-ttml/a.ttml", "舞台 TTML: 相对数据目录")
        expectEqual(T.resolve("../outside.ttml", in: base) == nil && T.resolve("/etc/passwd", in: base) == nil, true,
                    "舞台 TTML: 跳出数据目录的路径不认")
    }
}
