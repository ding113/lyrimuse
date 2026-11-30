import CoreGraphics
import CoreText
import Foundation
import LyrimuseCore

// 歌词舞台「每一行画成什么样」的纯逻辑(18-am-parity-visuals.md):四档颜色、整行景深(不对称表、悬停、手动滚动)、选中 / 已选中
// 未开唱 / 句末补满的过渡、字号规则、长音强调的曲线与门槛、句末压尾、逐音节按词对齐的读音、背景人声的译文和读音、间奏点姿态。
// 用例里的歌词都是合成的。

private func visualApprox(_ a: Double, _ b: Double, _ tolerance: Double = 1e-6) -> Bool { abs(a - b) <= tolerance }

func runLyricsStageVisualTests() {
    let window = StageSurfaceParameters.window

    // ---- 四档颜色(StageTextPalette) ----
    let main = window.mainPalette
    expectEqual([main.sung, main.unsung, main.upcoming, main.deselected], [1, 0.62, 0.62, 1],
                "舞台画法: 窗口四档 = 已唱 1、当前行未唱 0.62、已选中未开唱 0.62、非当前行的字 1(原版拟合)")
    let bg = window.backgroundPalette
    expectEqual([bg.sung, bg.unsung, bg.upcoming], [0.6, 0.37, 0.37], "舞台画法: 背景人声已唱 0.6、未唱 0.37(原版整块 0.6)")
    let palette = StageTextPalette(sung: 1, unsung: 0.6, upcoming: 0.4, deselected: 0.2)
    expectEqual(visualApprox(palette.alpha(lit: 0, selection: 1, upcoming: 1), 0.4), true, "舞台画法: 已选中未开唱按那一档")
    expectEqual(visualApprox(palette.alpha(lit: 0.5, selection: 1, upcoming: 0), 0.8), true, "舞台画法: 正在唱时从未唱扫到已唱")
    expectEqual(visualApprox(palette.alpha(lit: 1, selection: 0, upcoming: 0), 0.2), true, "舞台画法: 非当前行整行一档,不看扫线")
    expectEqual(visualApprox(palette.alpha(lit: 0, selection: 0.5, upcoming: 0), 0.4), true, "舞台画法: 选中程度在两档之间插值")
    let overlay = StageParameterSet().overlay
    expectEqual([overlay.selectedTextAlpha, overlay.selectedUpcomingTextAlpha, overlay.deselectedTextAlpha], [0.65, 0.65, 0.62],
                "舞台画法: 悬浮歌词保留自己的设计(未唱、还没开唱的当前句 0.65,预览 0.62)")

    // ---- 整行景深(look(for:)) ----
    let selected = window.look(for: StageLineState(role: .selected, distance: 0))
    expectEqual(selected.opacity == 1 && selected.blurEm == 0 && selected.scale == 1 && selected.snapsOpacity, true,
                "舞台画法: 选中的行清晰、不缩、透明度瞬时到位(审计第 23 条)")
    let upcomingLook = window.look(for: StageLineState(role: .selectedUpcoming, distance: 0))
    expectEqual(upcomingLook == selected, true, "舞台画法: 已选中未开唱跟当前行一样清晰、不糊、不缩(审计第 2 条)")
    let below1 = window.look(for: StageLineState(role: .deselected, distance: 1))
    let above1 = window.look(for: StageLineState(role: .deselected, distance: -1))
    expectEqual([below1.opacity, above1.opacity], [0.56, 0.36], "舞台画法: 下方第 1 行 0.56、上方第 1 行 0.36(不对称,原版拟合)")
    expectEqual([below1.blurEm, above1.blurEm], [0.042, 0.055], "舞台画法: 模糊 = 下方 0.023 / 上方 0.036 + 0.019 × 距离")
    expectEqual([window.look(for: StageLineState(role: .deselected, distance: 9)).opacity,
                 window.look(for: StageLineState(role: .deselected, distance: -9)).opacity], [0.34, 0.22],
                "舞台画法: 再远按表尾")
    expectEqual(below1.scale, window.deselectedScale, "舞台画法: 非当前行缩到 deselectedTransform")
    let scrolled = window.look(for: StageLineState(role: .deselected, distance: -3), userScrolling: true)
    expectEqual(scrolled.opacity == window.deselectedScrollTextAlpha && scrolled.blurEm == 0, true,
                "舞台画法: 手动滚动时非当前行一档、不糊")
    let hovered = window.look(for: StageLineState(role: .deselected, distance: 4), highlighted: true)
    expectEqual(hovered.opacity == 1 && hovered.blurEm == 0, true, "舞台画法: 悬停那一行整行 highlightLabelAlpha 1、不糊(审计第 37 条)")
    let unanchored = window.look(for: nil)
    expectEqual(visualApprox(unanchored.opacity, 0.45) && visualApprox(unanchored.blurEm, 0.03), true,
                "舞台画法: 没有锚时整行 0.45、模糊 0.03em(原版)")
    var noBlur = window
    noBlur.lineBlurEnabled = false
    expectEqual(noBlur.look(for: StageLineState(role: .deselected, distance: 2)).blurEm, 0, "舞台画法: 关了景深模糊只去模糊")
    expectEqual(window.depth(distance: 0).opacity, 1, "舞台画法: 距离 0 不压暗")

    // ---- 选中、已选中未开唱、句末补满(StageLineStyleState) ----
    var style = StageLineStyleState()
    style.step(isSelected: false, isUpcoming: false, timeMs: 0, dt: 0.016, snap: true, window)
    style.step(isSelected: true, isUpcoming: true, timeMs: 1000, dt: 0.016, snap: false, window)
    expectEqual([style.selection, style.upcoming], [1, 1], "舞台画法: 进选中瞬时(selectionInTauMs 0),刚进来就是已选中未开唱那一档")
    style.step(isSelected: true, isUpcoming: false, timeMs: 1500, dt: 0.12, snap: false, window)
    expectEqual(style.upcoming > 0.2 && style.upcoming < 0.5, true, "舞台画法: 开唱后从已选中未开唱过渡到当前行(\(style.upcoming))")
    style.step(isSelected: false, isUpcoming: false, timeMs: 5000, dt: 0.016, snap: false, window)
    expectEqual(style.releasedAtMs, 5000, "舞台画法: 退选中记下时刻(句末补满从这一刻起)")
    expectEqual(style.selection > 0.9 && style.selection < 1, true, "舞台画法: 退选中按 selectionOutTauMs 淡回")
    expectEqual(style.sweepTime(4999, fillEndMs: 5600, window), 4999, "舞台画法: 放开前按原时间画")
    let mid = style.sweepTime(5070, fillEndMs: 5600, window)
    expectEqual(mid > 5070 && mid < 5600, true, "舞台画法: 补满途中时间往前赶(\(mid))")
    expectEqual(style.sweepTime(5000 + window.lineFinishProgressAnimationDuration + 1, fillEndMs: 5600, window) >= 5600, true,
                "舞台画法: lineFinishProgressAnimationDuration 一到就填满")
    style.step(isSelected: true, isUpcoming: false, timeMs: 6000, dt: 0.016, snap: false, window)
    expectEqual(style.releasedAtMs == nil && style.upcoming == 0, true, "舞台画法: 再进选中不补;已经在唱的直接是当前行那一档")
    var monotone = true
    var last = -Double.infinity
    for t in stride(from: 4900.0, through: 5300, by: 5) {
        let v = StageSweep.finishingTime(at: t, releasedAtMs: 5000, fillEndMs: 5600, durationMs: 140)
        if v < last { monotone = false }
        last = v
    }
    expectEqual(monotone, true, "舞台画法: 补满的时间只往前走")

    // ---- 字号规则(审计第 39 条) ----
    expectEqual(visualApprox(window.fontSize(columnWidth: 800, viewportHeight: 500), 0.0598 * 500), true,
                "舞台排版: 矮窗口高度那一支接管(0.0598 × 视口高)")
    expectEqual(visualApprox(window.fontSize(columnWidth: 800), 0.0564 * 800), true, "舞台排版: 不给高度时按栏宽 0.0564")
    expectEqual(window.fontSize(columnWidth: 300, viewportHeight: 900), 22, "舞台排版: 下限 22")
    expectEqual(visualApprox(window.fontSize(columnWidth: 2000, viewportHeight: 2000), 0.0564 * 2000), true, "舞台排版: 不封顶")
    let scaled = LyricsWindowStyle(fontScalePercent: 150).applied(to: window)
    expectEqual(visualApprox(scaled.fontSizeHeightFactor, window.fontSizeHeightFactor * 1.5), true, "舞台排版: 字号倍数也乘在高度那一支")
    expectEqual(window.paragraphSpacing, 0.98, "舞台排版: 行距 0.98em(原版对 AM 量的)")

    // ---- 长音强调:曲线与门槛(审计第 18、19 条) ----
    let motion = StageMotionParameters()
    expectEqual([motion.emphasisPeak(durationSeconds: 1), motion.emphasisPeak(durationSeconds: 1.5), motion.emphasisPeak(durationSeconds: 10)]
                    .map { ($0 * 10_000).rounded() / 10_000 }, [0.031, 0.0365, 0.07], "舞台运动: 放大峰值 min(7%, 2% + 1.1% × 秒)")
    let w0 = StageMotion.emphasisGlyphWindow(index: 0, count: 5, durationMs: 2000, staggerMax: 0.125, staggerSpan: 0.5)
    let w4 = StageMotion.emphasisGlyphWindow(index: 4, count: 5, durationMs: 2000, staggerMax: 0.125, staggerSpan: 0.5)
    expectEqual([w0.offsetMs, w0.lengthMs, w4.offsetMs, w4.offsetMs + w4.lengthMs], [0, 1000, 1000, 2000],
                "舞台运动: 逐字形错开一步 = 词长 × 12.5%,窗口一样长,最后一个字形在词尾收完")
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 40, nil)
    let typeset = StageTypesetStyle(font: font)
    let held = StageLayoutEngine.layoutVocal([StageSyllable(text: "night", beginMs: 0, endMs: 2000)], style: typeset, maxWidth: 2000,
                                             options: StageLayoutOptions())
    if let word = held.words.first, word.mode == .emphasis, let g = word.glyphs.first {
        let peak = StageMotion.emphasisGlyph(at: g.startMs + 0.6 * g.lengthMs, windowStartMs: g.startMs, windowLengthMs: g.lengthMs,
                                             word: word, fontSize: 40, motion)
        expectEqual(visualApprox(Double(peak.scale), 1 + motion.emphasisPeak(durationSeconds: 2), 1e-6), true,
                    "舞台运动: 窗口 55%–70% 放大在峰值")
        let glow = StageMotion.emphasisGlyph(at: g.startMs + 0.82 * g.lengthMs, windowStartMs: g.startMs, windowLengthMs: g.lengthMs,
                                             word: word, fontSize: 40, motion)
        expectEqual(visualApprox(glow.glow, 0.55), true, "舞台运动: 辉光在 80%–85% 最亮 0.55")
        let after = StageMotion.emphasisGlyph(at: g.startMs + g.lengthMs + 1, windowStartMs: g.startMs, windowLengthMs: g.lengthMs,
                                              word: word, fontSize: 40, motion)
        expectEqual(after.scale == 1 && after.glow == 0 && after.dy < 0, true, "舞台运动: 窗口末放大、辉光归位,字停在抬起的高度")
        expectEqual(word.glyphs.map(\.startMs), [0, 250, 500, 750, 1000], "舞台运动: 字形窗口起点依次晚一步")
    } else {
        expectEqual(false, true, "舞台运动: 2s 的 night 该走长音强调")
    }
    func mode(_ text: String, _ ms: Int, background: Bool = false) -> StageMotionMode? {
        var options = StageLayoutOptions()
        options.isBackground = background
        return StageLayoutEngine.layoutVocal([StageSyllable(text: text, beginMs: 0, endMs: ms)], style: typeset, maxWidth: 2000,
                                             options: options).words.first?.mode
    }
    expectEqual(mode("I...", 1500), .lift, "舞台运动: 只有 1 个字母不强调(标点不算)")
    expectEqual(mode("영원히", 1500), .emphasis, "舞台运动: 韩文照 am-lyrics 做强调")
    expectEqual(mode("夜色", 1500), .rise, "舞台运动: 汉字 ≥2 字逐字上浮")
    expectEqual(mode("night", 999), .lift, "舞台运动: 不到 1s 不强调")
    expectEqual(mode("night", 2000, background: true), .lift, "舞台运动: 背景人声不强调,照常抬升")

    // ---- 句末压尾(审计第 17 条) ----
    var finish = StageLayoutOptions()
    finish.lineFinishByMs = 2000
    let clamped = StageLayoutEngine.layoutVocal([StageSyllable(text: "end", beginMs: 1000, endMs: 3000)], style: typeset, maxWidth: 2000,
                                                options: finish)
    expectEqual(clamped.pieces.last?.endMs, 2000, "舞台填色: 最后一个词在下一句行首前 140ms(这里 2000)填满")
    finish.lineFinishByMs = 1050
    let floor = StageLayoutEngine.layoutVocal([StageSyllable(text: "end", beginMs: 1000, endMs: 3000)], style: typeset, maxWidth: 2000,
                                              options: finish)
    expectEqual(floor.pieces.last?.endMs, 1120, "舞台填色: 压完不足 120ms 时留够 120ms 的扫动")
    finish.lineFinishByMs = 5000
    let untouched = StageLayoutEngine.layoutVocal([StageSyllable(text: "end", beginMs: 1000, endMs: 3000)], style: typeset,
                                                  maxWidth: 2000, options: finish)
    expectEqual(untouched.pieces.last?.endMs, 3000, "舞台填色: 来得及填满就不压")

    // ---- 逐音节、按词对齐的读音(审计第 29 条) ----
    let lyric = StageLayoutEngine.layoutVocal([
        StageSyllable(text: "Hel", beginMs: 1000, endMs: 1400), StageSyllable(text: "lo", beginMs: 1400, endMs: 1800, spaceAfter: true),
        StageSyllable(text: "world", beginMs: 2000, endMs: 3000),
    ], style: typeset, maxWidth: 2000, options: StageLayoutOptions())
    let small = StageTypesetStyle(font: CTFontCreateWithName("Helvetica" as CFString, 20, nil))
    let reading = [StageSyllable(text: "he", beginMs: 1000, endMs: 1400), StageSyllable(text: "lo", beginMs: 1400, endMs: 1800, spaceAfter: true),
                   StageSyllable(text: "wo", beginMs: 2000, endMs: 3000)]
    let aligned = StageLayoutEngine.layoutTransliteration(reading, style: small, under: lyric, maxWidth: 2000, alignment: .start,
                                                          wordAligned: true, minWordSpacingEm: 0.25, lineHeightAdjustmentEm: 0)
    expectEqual(aligned.rows.count, 2, "舞台读音: 每个读音词自成一条折行")
    if aligned.rows.count == 2, let worldX = lyric.rows.first?.graphemes.first(where: { $0.text == "w" })?.x0 {
        expectEqual(visualApprox(Double(aligned.rows[1].x), Double(worldX + (lyric.rows.first?.x ?? 0)), 0.5), true,
                    "舞台读音: 读音词左边对齐到它开唱那一刻原文唱到的字")
        expectEqual(aligned.rows[0].y == aligned.rows[1].y, true, "舞台读音: 原文同一折行的读音在同一行")
    }
    expectEqual(aligned.words.allSatisfy { $0.mode == .none }, true, "舞台读音: 读音不做逐词运动")
    expectEqual(aligned.pieces.allSatisfy { aligned.rows.indices.contains($0.row) }, true, "舞台读音: 填色段都挂在自己的折行上")
    let plainReading = StageLayoutEngine.layoutTransliteration(reading, style: small, under: lyric, maxWidth: 2000, alignment: .start,
                                                               wordAligned: false, minWordSpacingEm: 0.25, lineHeightAdjustmentEm: 0)
    expectEqual(plainReading.rows.count, 1, "舞台读音: 不对齐时退回普通排法,照样逐音节填色")
    let crowded = StageLayoutEngine.layoutTransliteration(
        [StageSyllable(text: "averyveryverylongreading", beginMs: 1000, endMs: 1800, spaceAfter: true),
         StageSyllable(text: "andanotherlongone", beginMs: 2000, endMs: 3000)],
        style: small, under: lyric, maxWidth: 300, alignment: .start, wordAligned: true, minWordSpacingEm: 0.25,
        lineHeightAdjustmentEm: 0)
    expectEqual(!crowded.rows.isEmpty && crowded.rows.allSatisfy { $0.x >= 0 && $0.x + $0.width <= 300 + 0.5 }, true,
                "舞台读音: 推到栏外放不下时退回普通排法,不出栏")

    // ---- 背景人声自己的译文、读音(解析) ----
    let appleTTML = """
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Word">
      <head><metadata><iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
        <translations><translation type="subtitle" xml:lang="zh-Hans"><text for="L1">主句译文<span ttm:role="x-bg">(背景译文)</span></text></translation></translations>
        <transliterations><transliteration xml:lang="ja-Latn"><text for="L1"><span begin="1s" end="2s">ko</span><span ttm:role="x-bg"><span begin="2s" end="3s">(a</span> <span begin="3s" end="4s">a)</span></span></text></transliteration></transliterations>
      </iTunesMetadata></metadata></head>
      <body><div><p begin="1s" end="4s" itunes:key="L1"><span begin="1s" end="2s">こ</span><span ttm:role="x-bg"><span begin="2s" end="3s">(あ</span><span begin="3s" end="4s">あ)</span></span></p></div></body>
    </tt>
    """
    if let line = (try? StageTTMLParser.parse(appleTTML))?.lines.first {
        expectEqual(line.translation, "主句译文", "舞台解析: 主句译文不含背景人声那一段")
        expectEqual(line.backgroundTranslation, "(背景译文)", "舞台解析: <text for> 里的 x-bg 段是背景人声的译文")
        expectEqual(line.transliteration?.text, "ko", "舞台解析: 主句读音不含背景人声那一段")
        expectEqual(line.backgroundTransliteration?.syllables?.map(\.text), ["(a", "a)"], "舞台解析: 背景人声的读音逐音节带时间")
        expectEqual(StageDuet.backgroundDisplayText(line.backgroundTranslation ?? ""), "背景译文", "舞台解析: 显示时去掉整段括号")
    } else {
        expectEqual(false, true, "舞台解析: 带背景人声译文的 Apple TTML 解析失败")
    }
    let amllTTML = """
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><div>
    <p begin="1s" end="3s"><span begin="1s" end="2s">Hi</span><span ttm:role="x-bg"><span begin="2s" end="3s">(oh)</span><span ttm:role="x-translation">背景</span></span><span ttm:role="x-translation">你好</span></p>
    </div></body></tt>
    """
    if let line = (try? StageTTMLParser.parse(amllTTML))?.lines.first {
        expectEqual([line.translation, line.backgroundTranslation], ["你好", "背景"],
                    "舞台解析: AMLL 背景人声里嵌的内联译文归背景人声,不顶掉主句译文")
    } else {
        expectEqual(false, true, "舞台解析: AMLL 内联背景人声译文解析失败")
    }

    // ---- 旧数据源:逐词读音 → 逐音节读音 ----
    let legacy = StageLegacyBridge.document(from: [(timeMs: 1000, line: SyncedLyricLine(
        romanization: "ko ko ro", translation: nil, mainText: nil,
        words: [SyncedLyricWord(text: "心", startMs: 1000, durationMs: 600), SyncedLyricWord(text: "が", startMs: 1600, durationMs: 400)],
        wordGroups: [SyncedLyricWordGroup(id: 0, words: [SyncedLyricWord(text: "心", startMs: 1000, durationMs: 600)], romanization: "kokoro"),
                     SyncedLyricWordGroup(id: 1, words: [SyncedLyricWord(text: "が", startMs: 1600, durationMs: 400)], romanization: "ga")],
        side: nil, backgroundRomanization: "a a"))])
    if let line = legacy.lines.first {
        expectEqual(line.transliteration?.syllables?.map(\.text), ["kokoro", "ga"], "舞台桥接: 逐词读音变成逐音节读音")
        expectEqual(line.transliteration?.syllables?.map(\.beginMs), [1000, 1600], "舞台桥接: 每组按组的起止计时")
        expectEqual(line.backgroundTransliteration?.text, "a a", "舞台桥接: 背景人声的读音")
    }

    // ---- 间奏点(审计第 32 条) ----
    let params = StageInterludeParameters()
    let gap = StageInterlude(afterLine: 0, startMs: 10_000, visibleStartMs: 11_000, endMs: 20_000, handoffMs: 19_200)
    let appear = gap.pose(at: 11_100, params)
    expectEqual(appear.scale > 1.18 && appear.scale < 1.35 && appear.opacity < 1, true, "舞台间奏点: 出现时只淡入,大小从 1.19 往上长")
    expectEqual(gap.pose(at: 11_100, params).dots.first.map { visualApprox($0, 0.12, 0.05) } ?? false, true, "舞台间奏点: 暗点约 12%")
    let swell = gap.pose(at: 19_150, params)
    expectEqual(swell.scale > 1.3, true, "舞台间奏点: 收起前涨回 1.35(\(swell.scale))")
    let exiting = gap.pose(at: 19_200 + params.exitShrinkMs, params)
    expectEqual(visualApprox(exiting.scale, params.exitEnd, 1e-3) && exiting.opacity < 1e-3, true,
                "舞台间奏点: 从交出锚(handoffMs)起 0.45s 缩到 0.4 并淡出")
    expectEqual(gap.pose(at: 19_200 + params.collapseMs, params).heightFraction < 0.01, true, "舞台间奏点: 交出锚起那一排收拢")
    expectEqual(window.interlude.instrumentalBreakViewHeight, 0.5, "舞台间奏点: 窗口那一排高 0.5em(原版)")
    expectEqual([overlay.interlude.instrumentalBreakViewHeight, overlay.interlude.dimAlpha], [1.1, 0.25],
                "舞台间奏点: 悬浮歌词保留自己的版面")
}
