import CoreGraphics
import CoreText
import Foundation
import LyrimuseCore

// 灵动岛歌词(歌词舞台的第三个表面,14-notch-stage.md)的纯逻辑:设置怎么叠到参数上(`NotchLyricsStyle`)、这首实际用哪一档
// 副行(`StageNotchStyle.resolvedSecondary`)、数据源对文档做的两件事(`StageNotchDocument`)、一行式的先缩再跟唱横滚和多行歌词的锚
// (`StageNotchFit`)、调参文件里灵动岛那一节(`StageParameterSet`),最后几条接线契约。歌词文本全是合成的占位词。
func runNotchStageTests() {
    func near(_ a: CGFloat?, _ b: CGFloat, _ eps: CGFloat = 0.001) -> Bool {
        guard let a else { return false }
        return abs(a - b) < eps
    }
    func syllable(_ text: String, _ begin: Int, _ end: Int, space: Bool = false) -> StageSyllable {
        StageSyllable(text: text, beginMs: begin, endMs: end, spaceAfter: space)
    }

    // ---- 副行:这首实际用哪一档(同 `LyricSecondaryLine.resolved` 的口径,按舞台文档判)----
    do {
        func line(_ i: Int, translation: String? = nil, roma: String? = nil) -> StageLine {
            StageLine(index: i, key: "l\(i)", beginMs: i * 2000, endMs: i * 2000 + 1500,
                      main: [syllable("la \(i)", i * 2000, i * 2000 + 1500)],
                      translation: translation, transliteration: roma.map { StageTransliteration(text: $0) })
        }
        func style(_ secondary: String, fallback: String = "nextLine") -> StageNotchStyle {
            var s = StageNotchStyle()
            s.secondary = secondary
            s.secondaryFallback = fallback
            return s
        }
        let translated = StageDocument(lines: [line(0), line(1, translation: "tr one")])
        let bare = StageDocument(lines: [line(0), line(1)])
        let romanized = StageDocument(lines: [line(0, roma: "ro zero"), line(1)])
        expectEqual(style("translation").resolvedSecondary(for: translated), .translation, "灵动岛副行: 有一句译文就按译文")
        expectEqual(style("translation").resolvedSecondary(for: bare), .nextLine, "灵动岛副行: 整首没有译文时按回退换成下一句")
        expectEqual(style("translation", fallback: "mainOnly").resolvedSecondary(for: bare), .off,
                    "灵动岛副行: 回退选「只显示主行」时收成一行")
        expectEqual(style("romanization").resolvedSecondary(for: romanized), .romanization, "灵动岛副行: 有一句读音就按读音")
        expectEqual(style("romanization").resolvedSecondary(for: translated), .nextLine, "灵动岛副行: 选读音、整首只有译文时照样回退")
        let echo = StageDocument(lines: [line(0, translation: "la 0"), line(1, translation: "   ")])
        expectEqual(style("translation").resolvedSecondary(for: echo), .nextLine, "灵动岛副行: 跟原文一样的、只有空白的译文不算有")
        expectEqual([style("off").resolvedSecondary(for: bare), style("nextLine").resolvedSecondary(for: bare)], [.off, .nextLine],
                    "灵动岛副行: 不显示 / 下一句原样")
        let status = StageDocument(timing: .none, lines: [line(0)])
        expectEqual([style("translation").resolvedSecondary(for: status), style("translation").resolvedSecondary(for: StageDocument(lines: []))],
                    [.translation, .translation], "灵动岛副行: 状态句、空文档不回退(没有可判的)")
        expectEqual(style("bogus").secondaryLine, .nextLine, "灵动岛副行: 参数里认不出的值按下一句")
        let written = NotchLyricsStyle(secondary: .translation, fallback: .mainOnly)
            .applied(to: .notchSurface, role: .row, ink: "", rainbow: false)
        expectEqual(written.notch.resolvedSecondary(for: bare), .off, "灵动岛副行: 设置写进参数的那两项,场景按文档读回来同一个结论")
    }

    // ---- 数据源对文档做的两件事:卡拉OK关压成整行,对齐不是「自动」时去掉演唱者 ----
    do {
        let words = StageLine(index: 0, key: "w0", beginMs: 1000, endMs: 2600, agentID: "v1",
                              main: [syllable("Aa", 1000, 1400, space: true), syllable("Bb", 1500, 2000)],
                              background: [syllable("(oh", 2100, 2300, space: true), syllable("yeah)", 2300, 2600)])
        let lineOnly = StageLine(index: 1, key: "w1", beginMs: 3000, endMs: 4000, agentID: "v2", lineSynced: true,
                                 main: [syllable("Cc Dd", 3000, 4000)])
        let duet = StageDocument(timing: .word, agents: [StageAgent(id: "v1", kind: .person), StageAgent(id: "v2", kind: .person)],
                                 lines: [words, lineOnly])
        expectEqual(StageNotchDocument.prepared(duet, karaoke: true, duet: true), duet, "灵动岛数据源: 逐字、「自动」对齐时原样")
        let flat = StageNotchDocument.prepared(duet, karaoke: false, duet: true)
        expectEqual(flat.lines[0].main, [StageSyllable(text: "Aa Bb", beginMs: 1000, endMs: 2000)],
                    "灵动岛数据源: 卡拉OK关时一句压成一个音节(文字照拼、时间取首尾)")
        expectEqual(flat.lines[0].lineSynced, true, "灵动岛数据源: 压过的句子按逐行画(一起亮)")
        expectEqual(flat.lines[0].background, [StageSyllable(text: "(oh yeah)", beginMs: 2100, endMs: 2600)],
                    "灵动岛数据源: 背景人声也压成一个")
        expectEqual(flat.lines[1], lineOnly, "灵动岛数据源: 本来就是逐行的句子不动")
        expectEqual(flat.agents.count == 2 && flat.lines.map(\.agentID) == ["v1", "v2"], true,
                    "灵动岛数据源: 「自动」对齐时留着演唱者(对唱分左右)")
        let single = StageNotchDocument.prepared(duet, karaoke: true, duet: false)
        expectEqual(single.agents.isEmpty && single.lines.allSatisfy { $0.agentID == nil }, true,
                    "灵动岛数据源: 左 / 中 / 右时去掉演唱者,不分对唱")
        expectEqual(single.lines.map(\.main), duet.lines.map(\.main), "灵动岛数据源: 只去演唱者时字和时间不动")
        let status = StageDocument(timing: .none, lines: [
            StageLine(index: 0, key: "status", beginMs: 0, endMs: 86_400_000, lineSynced: true, main: [syllable("status", 0, 86_400_000)]),
        ])
        expectEqual(StageNotchDocument.prepared(status, karaoke: false, duet: false), status, "灵动岛数据源: 状态句原样")
    }

    // ---- 设置叠到参数上(`NotchLyricsStyle.applied`)----
    do {
        let base = StageSurfaceParameters.notchSurface
        let row = NotchLyricsStyle().applied(to: base, role: .row, ink: "", rainbow: false)
        expectEqual(row.fixedFontSize, 13, "灵动岛参数: 默认字号 13")
        expectEqual([row.translationFontScale, row.transliterationFontScale],
                    [base.notch.secondaryFontSize / 13, base.notch.secondaryFontSize / 13], "灵动岛参数: 副行字号按参数表那一项(默认 11pt)")
        expectEqual(row.textColor, base.textColor, "灵动岛参数: 没给颜色时用参数表的")
        expectEqual([row.selectedTextAlpha, row.selectedUpcomingTextAlpha], [base.selectedTextAlpha, base.selectedUpcomingTextAlpha],
                    "灵动岛参数: 白字未唱就是参数表那一档")
        expectEqual([row.notch.secondary, row.notch.secondaryFallback], ["nextLine", "nextLine"], "灵动岛参数: 副行、回退原样记进参数")
        func size(_ s: Double) -> Double {
            NotchLyricsStyle(fontSize: s).applied(to: base, role: .row, ink: "", rainbow: false).fixedFontSize
        }
        expectEqual([size(30), size(5), size(15), size(.nan)], [17, 11, 15, 13], "灵动岛参数: 字号夹在 11…17,认不出时 13")
        expectEqual(NotchLyricsStyle(fontSize: 17).applied(to: base, role: .row, ink: "", rainbow: false).translationFontScale,
                    base.notch.secondaryFontSize / 17, "灵动岛参数: 副行字号不跟主行字号走")
        expectEqual(NotchLyricsStyle(fontWeight: "Bold").applied(to: base, role: .row, ink: "", rainbow: false).fontWeight, "bold",
                    "灵动岛参数: 粗细按舞台的字重表(大小写不论)")
        expectEqual(NotchLyricsStyle(fontWeight: "nope").applied(to: base, role: .row, ink: "", rainbow: false).fontWeight, base.fontWeight,
                    "灵动岛参数: 认不出的粗细用参数表的")
        expectEqual(NotchLyricsStyle(fontFamily: "Avenir Next").applied(to: base, role: .row, ink: "", rainbow: false).fontFamily,
                    "Avenir Next", "灵动岛参数: 字体原样")
        expectEqual(NotchLyricsStyle(alignment: .center).applied(to: base, role: .expandedRow, ink: "", rainbow: false).lineTextAlignment,
                    .center, "灵动岛参数: 对齐原样")

        let orange = NotchLyricsStyle().applied(to: base, role: .row, ink: "#FF8000", rainbow: false)
        expectEqual(orange.textColor, "#FF8000", "灵动岛参数: 文字颜色用这一块的强调色 / 自定义色")
        expectEqual(orange.selectedTextAlpha == NotchLyricsStyle.unsungAlpha(ink: "#FF8000", base: base.selectedTextAlpha)
                        && orange.selectedTextAlpha > base.selectedTextAlpha
                        && orange.selectedUpcomingTextAlpha == orange.selectedTextAlpha, true,
                    "灵动岛参数: 颜色暗一点时未唱部分给得更不透明,当前句没唱到的和已选中未开唱的两档都按这条")
        let rainbowRow = NotchLyricsStyle().applied(to: base, role: .row, ink: "#FF8000", rainbow: true)
        expectEqual(rainbowRow.textColor == "#FFFFFF" && rainbowRow.notch.rainbow
                        && rainbowRow.selectedTextAlpha == RainbowLyrics.unsungOpacity
                        && rainbowRow.selectedUpcomingTextAlpha == RainbowLyrics.unsungOpacity, true,
                    "灵动岛参数: 彩虹时字画白色当遮罩,未唱按彩虹那一档")

        func preview(_ role: StageNotchRole, _ secondary: LyricSecondaryLine, _ toggle: Bool) -> Bool {
            NotchLyricsStyle(secondary: secondary, expandedPreview: toggle).applied(to: base, role: role, ink: "", rainbow: false)
                .notch.expandedPreview
        }
        expectEqual([preview(.expandedRow, .translation, true), preview(.expandedRow, .off, true), preview(.expandedRow, .nextLine, true),
                     preview(.expandedRow, .translation, false), preview(.row, .translation, true), preview(.list, .translation, true)],
                    [true, true, false, false, false, false],
                    "灵动岛参数: 下一句预览只放在展开那一行,开关开着、副行本来不是下一句时才放")

        func list(_ lines: Int, _ secondary: LyricSecondaryLine = .nextLine, rainbow: Bool = false) -> StageSurfaceParameters {
            NotchLyricsStyle(secondary: secondary, listLines: lines).applied(to: base, role: .list, ink: "", rainbow: rainbow)
        }
        expectEqual([3, 5, 7, 4, 100].map { list($0).notch.listLines }, [3, 5, 7, 3, 7], "多行歌词参数: 行数落到 3 / 5 / 7")
        expectEqual([3, 5, 7].map { list($0).selectedLinePosition }, [1.0 / 3, 0.4, 3.0 / 7],
                    "多行歌词参数: 当前句上面正好放下 (行数 − 1) / 2 整行")
        let five = list(5)
        expectEqual(five.firstLineStartingPosition, five.selectedLinePosition, "多行歌词参数: 第一句开唱前也停在同一个锚")
        expectEqual(five.fixedFontSize == base.notch.listFontSize && five.paragraphSpacing == base.notch.listParagraphSpacing
                        && five.translationFontScale == base.notch.secondaryFontSize / base.notch.listFontSize, true,
                    "多行歌词参数: 字号、行距按参数表那一节,不跟「字号」走")
        expectEqual([list(5, .translation), list(5, .romanization), list(5, .nextLine), list(5, .off)]
                        .map { [$0.showTranslation, $0.showTransliteration] },
                    [[true, false], [false, true], [false, false], [false, false]],
                    "多行歌词参数: 选译文 / 读音时每句下面跟一行小字,下一句 / 不显示时不跟")
        expectEqual(list(5, rainbow: true).notch.rainbow || five.notch.expandedPreview, false, "多行歌词参数: 不画彩虹、没有下一句预览")
    }

    // ---- 一行式:先缩,再跟唱横滚;多行歌词的锚(`StageNotchFit`)----
    do {
        typealias F = StageNotchFit
        expectEqual(F.scale(contentWidth: 100, available: 200, minScale: 0.8), 1, "长句: 放得下不缩")
        let shrunk = F.scale(contentWidth: 200, available: 190, minScale: 0.8)
        expectEqual(shrunk < 1 && shrunk > 0.9 && 200 * shrunk <= 190, true, "长句: 放不下按比例缩,缩完放得下(留一点余量)")
        expectEqual(F.scale(contentWidth: 400, available: 200, minScale: 0.8), 0.8, "长句: 缩到底封底(再放不下就跟唱横滚)")
        expectEqual(F.scale(contentWidth: 1000, available: 100, minScale: 0.1), 0.3, "长句: 封底不低于 0.3")
        expectEqual(F.scale(contentWidth: 400, available: 200, minScale: 2), 1, "长句: 封底不超过 1(= 不缩,直接横滚)")
        expectEqual([F.scale(contentWidth: 0, available: 200, minScale: 0.8), F.scale(contentWidth: 100, available: 0, minScale: 0.8)],
                    [1, 1], "长句: 量不出宽时不缩")

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 20, nil)
        let style = StageTypesetStyle(font: font)
        let size: CGFloat = 20
        let two = StageLayoutEngine.layoutVocal([syllable("one", 1000, 2000, space: true), syllable("two", 3000, 4000)],
                                                style: style, maxWidth: 2000, options: StageLayoutOptions())
        expectEqual(two.pieces.count, 2, "跟唱位置: 两个词两段")
        if two.pieces.count == 2 {
            let p0 = two.pieces[0], p1 = two.pieces[1]
            expectEqual(F.readingX(two.pieces, at: 500, fontSize: size) == nil, true, "跟唱位置: 一个词都没开唱时没有")
            expectEqual(near(F.readingX(two.pieces, at: 2500, fontSize: size), p0.x1), true, "跟唱位置: 唱完的词取词尾,词间空档里停着")
            let mid = F.readingX(two.pieces, at: 3500, fontSize: size)
            expectEqual(mid.map { $0 >= p0.x1 - 0.001 && $0 < p1.x1 } ?? false, true, "跟唱位置: 唱到一半的词取它的填色边")
            expectEqual(near(F.readingX(two.pieces, at: 4500, fontSize: size), p1.x1), true, "跟唱位置: 整句唱完到句尾")
            var last = -CGFloat.infinity, monotone = true
            for t in stride(from: 900.0, through: 4100, by: 50) {
                let x = F.readingX(two.pieces, at: t, fontSize: size) ?? -CGFloat.infinity
                if x < last - 0.001 { monotone = false }
                last = x
            }
            expectEqual(monotone, true, "跟唱位置: 只往前走")
        }
        let hebrew = StageLayoutEngine.layoutVocal([syllable("שלום", 0, 1000)], style: style, maxWidth: 2000, options: StageLayoutOptions())
        if let piece = hebrew.pieces.first, piece.rightToLeft {
            expectEqual(near(F.readingX(hebrew.pieces, at: 0, fontSize: size), piece.x1)
                            && near(F.readingX(hebrew.pieces, at: 1000, fontSize: size), piece.x0), true,
                        "跟唱位置: 从右往左的文字从右边唱到左边")
        } else {
            expectEqual(true, false, "跟唱位置: 从右往左的文字排出来应带 rightToLeft")
        }

        expectEqual(F.scrollOffset(contentWidth: 100, visibleWidth: 200, readingX: 50, anchor: 0.45, rightToLeft: false), 0,
                    "横滚: 放得下不滚")
        expectEqual(F.scrollOffset(contentWidth: 200.4, visibleWidth: 200, readingX: 150, anchor: 0.45, rightToLeft: false), 0,
                    "横滚: 只宽出零点几个点不算放不下")
        func scrollLTR(_ x: CGFloat?) -> CGFloat {
            F.scrollOffset(contentWidth: 400, visibleWidth: 200, readingX: x, anchor: 0.45, rightToLeft: false)
        }
        func scrollRTL(_ x: CGFloat?) -> CGFloat {
            F.scrollOffset(contentWidth: 400, visibleWidth: 200, readingX: x, anchor: 0.45, rightToLeft: true)
        }
        expectEqual(scrollLTR(nil) == 0 && scrollLTR(50) == 0 && near(scrollLTR(190), 100) && scrollLTR(380) == 200, true,
                    "横滚: 开唱前停在开头,唱到的位置停在可见宽的 45% 处,快唱完时停在结尾")
        expectEqual(scrollRTL(nil) == 200 && scrollRTL(390) == 200 && near(scrollRTL(210), 100) && scrollRTL(10) == 0, true,
                    "横滚: 从右往左的文字开头在右边,反过来滚")
        expectEqual(near(F.scrollOffset(contentWidth: 400, visibleWidth: 200, readingX: 300, anchor: 2, rightToLeft: false), 100), true,
                    "横滚: 锚的比例夹在 0…1")

        expectEqual([F.progress(readingX: nil, contentWidth: 400, rightToLeft: false),
                     F.progress(readingX: 100, contentWidth: 400, rightToLeft: false),
                     F.progress(readingX: 100, contentWidth: 400, rightToLeft: true),
                     F.progress(readingX: 500, contentWidth: 400, rightToLeft: false),
                     F.progress(readingX: 100, contentWidth: 0, rightToLeft: false)],
                    [0, 0.25, 0.75, 1, 0], "跟唱进度: 唱到几成(从右往左反过来),夹在 0…1,开唱前 0")

        func fades(_ offset: CGFloat, _ maxOffset: CGFloat) -> [CGFloat] {
            let f = F.edgeFades(offset: offset, maxOffset: maxOffset, width: 10)
            return [f.leading, f.trailing]
        }
        expectEqual([fades(0, 0.3), fades(0, 200), fades(100, 200), fades(200, 200), fades(199.8, 200)],
                    [[0, 0], [0, 10], [10, 10], [10, 0], [10, 0]],
                    "横滚渐隐: 还有字在外面的那一端淡,滚到头的那一端不淡;放得下两端都不淡")

        expectEqual([1, 3, 5, 7, 0].map { F.listAnchor(lines: $0) }, [0, 1.0 / 3, 0.4, 3.0 / 7, 0],
                    "多行歌词的锚: 行顶放在上面正好放下 (行数 − 1) / 2 整行处,行数不合法按 1 行")
    }

    // ---- 调参文件里灵动岛那一节(`StageParameterSet.notch`)----
    do {
        let notchDefaults = StageSurfaceParameters.notchSurface
        expectEqual(StageParameterSet.merged(overrideJSON: nil).set.notch, notchDefaults, "灵动岛参数文件: 没有调参文件时是默认值")
        let override = #"{"notch": {"fixedFontSize": 15, "notch": {"scrollAnchor": 0.5}}}"#
        let merged = StageParameterSet.merged(overrideJSON: Data(override.utf8))
        expectEqual(merged.problems, [], "灵动岛参数文件: 覆盖没有问题")
        expectEqual([merged.set.notch.fixedFontSize, merged.set.notch.notch.scrollAnchor], [15, 0.5],
                    "灵动岛参数文件: 顶层的键、notch 子节里的键都能覆盖")
        expectEqual([merged.set.notch.notch.edgeFadeWidth, merged.set.notch.selectedTextAlpha],
                    [notchDefaults.notch.edgeFadeWidth, notchDefaults.selectedTextAlpha],
                    "灵动岛参数文件: 没写的键保持灵动岛那一节的默认(不是窗口那份)")
        expectEqual(merged.set.window == .window && merged.set.overlay == .overlaySurface, true,
                    "灵动岛参数文件: 改灵动岛那一节不动窗口、悬浮歌词")
        let bad = StageParameterSet.merged(overrideJSON: Data(#"{"notch": {"fixedFontSize": "big"}}"#.utf8))
        expectEqual(bad.set.notch == notchDefaults && bad.problems.contains { $0.hasPrefix("notch:") }, true,
                    "灵动岛参数文件: 这一节解不开时用默认值,并报出来")
        let template = StageParameterSet.defaultsJSON()
        expectEqual(template.contains("\"notch\"") && template.contains("scrollAnchor") && template.contains("listParagraphSpacing"), true,
                    "灵动岛参数文件: 默认值模板带灵动岛那一节")
        if let object = (try? JSONSerialization.jsonObject(with: Data(template.utf8))) as? [String: Any],
           let section = object["notch"],
           let data = try? JSONSerialization.data(withJSONObject: ["notch": section]) {
            let roundTrip = StageParameterSet.merged(overrideJSON: data)
            expectEqual(roundTrip.problems.isEmpty && roundTrip.set.notch == notchDefaults, true,
                        "灵动岛参数文件: 模板里那一节原样读回来不变")
        } else {
            expectEqual(true, false, "灵动岛参数文件: 默认值模板里找不到灵动岛那一节")
        }
    }

    // ---- 接线:舞台宿主认第三种场景、能整个停表,调参文件重读后灵动岛跟着变 ----
    do {
        let stageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/LyricsStage")
        func read(_ name: String) -> String {
            (try? String(contentsOf: stageDir.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let host = read("StageHostView.swift")
        expectEqual(sourceHas(host, "case window, overlay, notch")
                        && sourceHas(host, "notchScene = StageNotchScene(params: params)")
                        && sourceHas(host, "notchScene?.setParameters(p)")
                        && sourceHas(host, "notchScene?.setDocument(source.document)")
                        && sourceHas(host, "notchScene?.update(timeMs: tick.timeMs, dtMs: tick.dtMs, jumped: tick.jumped, now: now)"), true,
                    "灵动岛接线: 舞台宿主建灵动岛场景,参数、文档、每一帧都接上")
        expectEqual(sourceHas(host, "var isSuspended = false {") && sourceHas(host, "link?.isPaused = isSuspended"), true,
                    "灵动岛接线: 舞台能整个停表(藏着的那一块、停着一秒后)")
        expectEqual(sourceHas(read("LyricsStageWindow.swift"), "NotchStageLyrics.shared.fileParametersChanged()"), true,
                    "灵动岛接线: 调参文件重读后灵动岛那一节当场生效")
    }
}
