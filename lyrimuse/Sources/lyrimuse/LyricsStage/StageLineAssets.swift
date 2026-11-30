import AppKit
import CoreText
import LyrimuseCore

/// 一行歌词排好版、画好位图的全部素材。后台建(Core Text 与 vImage 都可以在任意线程用),主线程只拿它搭图层。
struct StageLineAssets: @unchecked Sendable {
    /// 一段人声(主唱 / 背景人声 / 逐音节读音)的素材。
    struct Block: @unchecked Sendable {
        /// 一个词落在某一折行里的那一段:整段一张位图(整词抬升或不动的词)。
        struct Piece {
            let piece: Int
            let word: Int
            let bitmap: StageRasterizer.Bitmap
        }

        /// 拆到字形的字(逐字上浮、长音强调)。
        struct Glyph {
            let row: Int
            let grapheme: Int
            let word: Int
            let ordinal: Int
            /// 运动起点(毫秒);长音强调时是这个字形窗口的起点。
            let startMs: Double
            /// 长音强调时这个字形窗口的长度(毫秒)。
            let lengthMs: Double
            let bitmap: StageRasterizer.Bitmap
            /// 长音强调的辉光(糊开的剪影)。
            let glow: StageRasterizer.Bitmap?
        }

        struct Row {
            var pieces: [Piece] = []
            var glyphs: [Glyph] = []
            /// 悬浮窗的弥散阴影:贴字的一层、大范围的一层(整行剪影糊开)。
            var shadowTight: StageRasterizer.Bitmap?
            var shadowWide: StageRasterizer.Bitmap?
        }

        let layout: StageVocalLayout
        let rows: [Row]
        let lineSynced: Bool
    }

    /// 一段纯文字(译文、整行音译):每个折行一张。逐音节读音时 `timed` 是按音节填色的那一段,`rows` 空着。
    struct Paragraph: @unchecked Sendable {
        let layout: StageParagraphLayout
        let rows: [StageRasterizer.Bitmap?]
        let shadowTight: [StageRasterizer.Bitmap?]
        let shadowWide: [StageRasterizer.Bitmap?]
        var timed: Block? = nil
    }

    let index: Int
    let main: Block
    let background: Block?
    let transliteration: Paragraph?
    let translation: Paragraph?
    /// 背景人声自己的读音、译文(挂在背景人声下面,跟它一起展开收起)。
    let backgroundTransliteration: Paragraph?
    let backgroundTranslation: Paragraph?
    let side: StageSide
    let backgroundPlacement: StageBackgroundPlacement
    /// 画的时候用的宽(块宽)和比例,变了要重建。
    let width: CGFloat
    let scale: CGFloat
    let fontSize: CGFloat

    /// 主唱的填色全部走完的时刻(句末补满动画用)。
    var mainFillEndMs: Double { StageSweep.fillEndMs(main.layout.pieces) }
}

/// 一行只排版、没画的结果(算行高、滚动位置用)。
struct StageLineLayouts: @unchecked Sendable {
    let main: StageVocalLayout
    let background: StageVocalLayout?
    let transliteration: StageParagraphLayout?
    let translation: StageParagraphLayout?
    let side: StageSide
    let backgroundPlacement: StageBackgroundPlacement
    let width: CGFloat
    let fontSize: CGFloat
    let lineSynced: Bool
    /// 逐音节读音的排版(读音带逐音节时间、开着跟唱时);这时 `transliteration` 是它的折行(行高、读屏、命中用)。
    var transliterationTimed: StageVocalLayout? = nil
    /// 背景人声自己的读音(可能逐音节)、译文。
    var backgroundTransliteration: StageParagraphLayout? = nil
    var backgroundTransliterationTimed: StageVocalLayout? = nil
    var backgroundTranslation: StageParagraphLayout? = nil
}

/// 字体:按参数表取系统字体(或指定字体族)、字重;小字号时字重加一档、字距加一点。
struct StageFonts: @unchecked Sendable {
    let main: CTFont
    let background: CTFont
    let translation: CTFont
    let transliteration: CTFont
    let trackingEm: CGFloat
    let smallTrackingEm: CGFloat
    /// 译文小档(AM `translationSmallFont`,同一行还显示读音时)、背景人声的译文和读音。`make` 一起建;nil 时按译文大档、
    /// 主唱的读音字体。
    var translationSmall: CTFont? = nil
    var backgroundTranslation: CTFont? = nil
    var backgroundTransliteration: CTFont? = nil

    static let weights: [(String, NSFont.Weight)] = [
        ("ultralight", .ultraLight), ("thin", .thin), ("light", .light), ("regular", .regular), ("medium", .medium),
        ("semibold", .semibold), ("bold", .bold), ("heavy", .heavy), ("black", .black),
    ]

    /// 一个字号的字体(字重按参数表,小字号加一档)。
    static func font(size: CGFloat, params: StageSurfaceParameters) -> CTFont {
        var weightIndex = weights.firstIndex { $0.0 == params.fontWeight.lowercased() } ?? 6
        if Double(size) < params.smallFontSizeThreshold {
            weightIndex = min(weights.count - 1, weightIndex + max(0, params.smallFontWeightSteps))
        }
        let weight = weights[weightIndex].1
        if !params.fontFamily.isEmpty, let family = NSFontManager.shared.font(
            withFamily: params.fontFamily, traits: [], weight: Self.appKitWeight(weight), size: size) {
            return family as CTFont
        }
        return NSFont.systemFont(ofSize: size, weight: weight) as CTFont
    }

    static func make(size: CGFloat, params: StageSurfaceParameters) -> StageFonts {
        let bg = size * CGFloat(params.backgroundVocalsFontScale)
        let tr = size * CGFloat(params.translationFontScale)
        let tl = size * CGFloat(params.transliterationFontScale)
        var fonts = StageFonts(main: font(size: size, params: params), background: font(size: bg, params: params),
                               translation: font(size: tr, params: params), transliteration: font(size: tl, params: params),
                               trackingEm: CGFloat(params.trackingEm), smallTrackingEm: CGFloat(params.smallFontTrackingEm))
        if params.translationSmallFontScale > 0 {
            fonts.translationSmall = params.translationSmallFontScale == params.translationFontScale
                ? fonts.translation : font(size: size * CGFloat(params.translationSmallFontScale), params: params)
        }
        if params.translationBackgroundVocalsFontScale > 0 {
            fonts.backgroundTranslation = font(size: size * CGFloat(params.translationBackgroundVocalsFontScale), params: params)
        }
        if params.transliterationBackgroundVocalsFontScale > 0 {
            fonts.backgroundTransliteration = font(size: size * CGFloat(params.transliterationBackgroundVocalsFontScale),
                                                   params: params)
        }
        return fonts
    }

    /// NSFontManager 的字重是 0–15 的整数。
    private static func appKitWeight(_ w: NSFont.Weight) -> Int {
        switch w {
        case .ultraLight: return 2
        case .thin: return 3
        case .light: return 4
        case .regular: return 5
        case .medium: return 6
        case .semibold: return 8
        case .bold: return 9
        case .heavy: return 10
        default: return 11
        }
    }

    /// 排字样式:小字号多给一点正字距。
    func style(_ font: CTFont, language: String?, params: StageSurfaceParameters) -> StageTypesetStyle {
        let size = CTFontGetSize(font)
        let tracking = trackingEm + (Double(size) < params.smallFontSizeThreshold ? smallTrackingEm : 0)
        return StageTypesetStyle(font: font, trackingEm: tracking, language: language, rowGapEm: CGFloat(params.lineSpacing))
    }
}

/// 建素材。纯计算,任意线程。
enum StageAssetBuilder {
    struct Context: @unchecked Sendable {
        let document: StageDocument
        let timeline: StageTimeline
        let params: StageSurfaceParameters
        let fonts: StageFonts
        /// 栏宽(对唱时减掉对侧留白之前)。
        let columnWidth: CGFloat
        let scale: CGFloat
        let shadows: Bool
        let lineSyncedSweeps: Bool
        /// 译文、读音关着也排好画好(歌词窗口):开关时副行只做显示 / 隐藏的弹簧过渡,不重建整个场景(审计第 27 条)。
        var keepsHiddenSecondaries: Bool = false
    }

    /// 对唱时一行能用的宽:对侧留 min(栏宽 × 系数, 若干 em)。
    static func blockWidth(_ ctx: Context, side: StageSide) -> CGFloat {
        guard ctx.timeline.isDuet else { return ctx.columnWidth }
        // 悬浮窗对唱不分左右(按颜色区分)时整栏宽,跟独唱一样排。
        if ctx.shadows, !ctx.params.overlay.duetSplit { return ctx.columnWidth }
        let inset = min(ctx.columnWidth * CGFloat(ctx.params.vocalGroupWidthCoefficient),
                        CGFloat(ctx.params.vocalGroupMaxInsetEm) * CTFontGetSize(ctx.fonts.main))
        return max(40, ctx.columnWidth - inset)
    }

    static func alignment(_ ctx: Context, side: StageSide) -> StageAlignment {
        // 悬浮窗:对唱分左右时起始侧靠左、结束侧靠右;不分(按颜色区分)时一律按设置的对齐。
        if ctx.shadows {
            if ctx.params.overlay.duetSplit, ctx.timeline.isDuet { return side == .end ? .end : .start }
            return ctx.params.lineTextAlignment
        }
        switch ctx.params.lineTextAlignment {
        case .center:
            // 悬浮窗:对唱时两人分左右。
            if ctx.shadows, ctx.params.overlay.duetSplit, ctx.timeline.isDuet { return side == .end ? .end : .start }
            return .center
        case .start, .end:
            guard ctx.timeline.isDuet else { return ctx.params.lineTextAlignment }
            return side == .end ? .end : .start
        }
    }

    /// 一段副行折成了几行(逐音节读音每个词自成一条折行,按竖直位置数)。
    static func visualRowCount(_ layout: StageParagraphLayout?) -> Int {
        guard let layout else { return 0 }
        return Set(layout.rows.map { Int(($0.y * 2).rounded()) }).count
    }

    /// 只排版、不画:整首歌每行都先排一遍(算行高、滚动位置),画位图只给屏幕附近的行。
    ///
    /// 悬浮窗(`ctx.shadows`)另有一条:一句最多折 `maxRowsPerLine` 行,再长先把这一句整句缩小(主唱、背景人声一起;译文、
    /// 音译各按自己的行数另算),缩到 `minFitScale` 还放不下才继续多折。缩放只在排版时定,之后每帧不变:长句不会被裁,也不抖。
    static func layouts(line index: Int, _ ctx: Context) -> StageLineLayouts {
        let maxRows = ctx.shadows ? ctx.params.overlay.maxRowsPerLine : 0
        let plain = layouts(line: index, ctx, fonts: ctx.fonts)
        guard maxRows > 0 else { return plain }
        let rows = (main: plain.main.rows.count, translation: visualRowCount(plain.translation),
                    transliteration: visualRowCount(plain.transliteration))
        guard rows.main > maxRows || rows.translation > maxRows || rows.transliteration > maxRows else { return plain }
        let base = CTFontGetSize(ctx.fonts.main)
        let floor = min(1, max(0.4, ctx.params.overlay.minFitScale))
        /// 能放进 maxRows 行的最大缩放(二分,精度约 1%);缩到底还放不下就取底。
        func fit(_ rowsAt: (CGFloat) -> Int) -> CGFloat {
            guard rowsAt(CGFloat(floor)) <= maxRows else { return CGFloat(floor) }
            var lo = floor, hi = 1.0
            for _ in 0..<6 {
                let mid = (lo + hi) / 2
                if rowsAt(CGFloat(mid)) <= maxRows { lo = mid } else { hi = mid }
            }
            return CGFloat(lo)
        }
        func fonts(_ scale: CGFloat) -> StageFonts { StageFonts.make(size: base * scale, params: ctx.params) }
        let mainScale = rows.main > maxRows ? fit { layouts(line: index, ctx, fonts: fonts($0)).main.rows.count } : 1
        let translationScale = rows.translation > maxRows
            ? fit { visualRowCount(layouts(line: index, ctx, fonts: fonts($0)).translation) } : 1
        let transliterationScale = rows.transliteration > maxRows
            ? fit { visualRowCount(layouts(line: index, ctx, fonts: fonts($0)).transliteration) } : 1
        let m = mainScale == 1 ? ctx.fonts : fonts(mainScale)
        let t = translationScale == 1 ? ctx.fonts : fonts(translationScale)
        let r = transliterationScale == 1 ? ctx.fonts : fonts(transliterationScale)
        let mixed = StageFonts(main: m.main, background: m.background, translation: t.translation, transliteration: r.transliteration,
                               trackingEm: ctx.fonts.trackingEm, smallTrackingEm: ctx.fonts.smallTrackingEm,
                               translationSmall: t.translationSmall, backgroundTranslation: t.backgroundTranslation,
                               backgroundTransliteration: r.backgroundTransliteration)
        return layouts(line: index, ctx, fonts: mixed)
    }

    /// 句末补满(审计第 17 条,原版 `KaraokeFill.tailClamped`):最后一个词最晚在下一句行首前 `lineFinishLeadMs` 填完。
    /// 最后一句、下一句同时开始、跟下一句真重叠(对唱、呼应)的不压。
    static func lineFinishByMs(_ index: Int, _ ctx: Context) -> Double? {
        let lead = ctx.params.lineFinishLeadMs
        let lines = ctx.document.lines
        guard lead >= 0, index + 1 < lines.count, lines[index + 1].beginMs > lines[index].beginMs else { return nil }
        let overlaps = ctx.timeline.substantialOverlap
        if overlaps.indices.contains(index), overlaps[index] { return nil }
        return Double(lines[index + 1].beginMs) - lead
    }

    private static func layouts(line index: Int, _ ctx: Context, fonts: StageFonts) -> StageLineLayouts {
        let line = ctx.document.lines[index]
        let p = ctx.params
        let side = ctx.timeline.sides.indices.contains(index) ? ctx.timeline.sides[index] : .start
        let width = blockWidth(ctx, side: side)
        let align = alignment(ctx, side: side)
        let japanese = ctx.document.isJapanese
        func language(_ text: String, translation: Bool) -> String? {
            LyricTypesetting.language(for: text, translation: translation, japaneseSong: japanese, traditionalChinese: false)
        }
        // 副行开着才排;歌词窗口(`keepsHiddenSecondaries`)关着的也排,开关时只做显示 / 隐藏的过渡。
        let wantsTranslation = p.showTranslation || ctx.keepsHiddenSecondaries
        let wantsTransliteration = p.showTransliteration || ctx.keepsHiddenSecondaries
        let mainText = line.text
        let rawTransliteration = line.transliteration
        let transliterationText = rawTransliteration?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasTransliteration = !transliterationText.isEmpty && transliterationText != mainText
        let timedTransliteration = rawTransliteration?.syllables.flatMap { $0.isEmpty ? nil : $0 }
        // AM `prefersTransliteration`:读音和原文都显示时读音当主句(逐字行要读音带逐音节时间,逐行行整行换),原文缩到读音那一行。
        let swaps = p.prefersTransliteration && p.showTransliteration && hasTransliteration
            && (line.lineSynced || timedTransliteration != nil)
        var primary = line.main
        var primaryText = mainText
        var secondarySyllables = timedTransliteration
        var secondaryText: String? = hasTransliteration ? transliterationText : nil
        if swaps {
            if let timed = timedTransliteration, !line.lineSynced {
                primary = timed
            } else {
                let begin = line.main.first?.beginMs ?? line.beginMs
                primary = [StageSyllable(text: transliterationText, beginMs: begin, endMs: max(begin, line.main.last?.endMs ?? line.endMs))]
            }
            primaryText = transliterationText
            secondarySyllables = line.lineSynced ? nil : line.main
            secondaryText = mainText
        }
        let mainStyle = fonts.style(fonts.main, language: swaps ? nil : language(primaryText, translation: false), params: p)
        var mainOptions = p.layoutOptions(alignment: align, background: false,
                                          lineSynced: line.lineSynced)
        mainOptions.lineFinishByMs = lineFinishByMs(index, ctx)
        let main = StageLayoutEngine.layoutVocal(primary, style: mainStyle, maxWidth: width, options: mainOptions)
        var background: StageVocalLayout?
        let bgSyllables = StageDuet.backgroundDisplaySyllables(line.background)
        if !bgSyllables.isEmpty {
            let bgStyle = fonts.style(fonts.background, language: language(StageLine.joined(bgSyllables), translation: false),
                                      params: p)
            let options = p.layoutOptions(alignment: align, background: true,
                                          lineSynced: false)
            background = StageLayoutEngine.layoutVocal(bgSyllables, style: bgStyle, maxWidth: width, options: options)
        }
        /// 读音那一行:有逐音节时间、开着跟唱时逐音节填色、按词对齐到主句下面;否则一段静态文字。
        func secondaryLine(_ text: String, syllables: [StageSyllable]?, font: CTFont, language: String?, under owner: StageVocalLayout,
                           synced: Bool) -> (StageParagraphLayout?, StageVocalLayout?) {
            let style = fonts.style(font, language: language, params: p)
            if synced, p.transliterationSyllableSync, let syllables, !syllables.isEmpty {
                let timed = StageLayoutEngine.layoutTransliteration(
                    syllables, style: style, under: owner, maxWidth: width, alignment: align,
                    wordAligned: p.transliterationWordAligned, minWordSpacingEm: CGFloat(p.transliterationMinWordSpacing),
                    lineHeightAdjustmentEm: CGFloat(p.transliterationLineHeightAdjustment))
                if !timed.rows.isEmpty {
                    return (StageParagraphLayout(rows: timed.rows, width: timed.width, height: timed.height, fontSize: timed.fontSize),
                            timed)
                }
            }
            return (StageLayoutEngine.layoutParagraph(text, style: style, maxWidth: width, alignment: align), nil)
        }
        var transliteration: StageParagraphLayout?
        var transliterationTimed: StageVocalLayout?
        if wantsTransliteration, let text = secondaryText, !text.isEmpty {
            (transliteration, transliterationTimed) = secondaryLine(
                text, syllables: secondarySyllables, font: fonts.transliteration,
                language: swaps ? language(text, translation: false) : nil, under: main, synced: !line.lineSynced)
        }
        var translation: StageParagraphLayout?
        if wantsTranslation, let tr = line.translation, !tr.isEmpty, tr != mainText {
            // 同一行还显示读音时用小档(AM `translationSmallFont`),否则大档。
            let small = p.showTransliteration && transliteration != nil && p.translationSmallFontScale > 0
            let font = small ? (fonts.translationSmall ?? fonts.translation) : fonts.translation
            let style = fonts.style(font, language: language(tr, translation: true), params: p)
            translation = StageLayoutEngine.layoutParagraph(tr, style: style, maxWidth: width, alignment: align)
        }
        // 背景人声自己的读音、译文:排在背景人声下面,字号按 `transliterationBackgroundVocalsFontScale` 等。
        var bgTransliteration: StageParagraphLayout?
        var bgTransliterationTimed: StageVocalLayout?
        var bgTranslation: StageParagraphLayout?
        if let bg = background {
            let bgText = StageLine.joined(bgSyllables)
            if wantsTransliteration, let raw = line.backgroundTransliteration {
                let text = StageDuet.backgroundDisplayText(raw.text)
                if !text.isEmpty, text != bgText {
                    let syllables = raw.syllables.map(StageDuet.backgroundDisplaySyllables)
                    (bgTransliteration, bgTransliterationTimed) = secondaryLine(
                        text, syllables: syllables, font: fonts.backgroundTransliteration ?? fonts.transliteration, language: nil,
                        under: bg, synced: true)
                }
            }
            if wantsTranslation, let raw = line.backgroundTranslation {
                let text = StageDuet.backgroundDisplayText(raw)
                if !text.isEmpty, text != bgText {
                    let style = fonts.style(fonts.backgroundTranslation ?? fonts.translation, language: language(text, translation: true),
                                            params: p)
                    bgTranslation = StageLayoutEngine.layoutParagraph(text, style: style, maxWidth: width, alignment: align)
                }
            }
        }
        return StageLineLayouts(main: main, background: background, transliteration: transliteration, translation: translation,
                                side: side, backgroundPlacement: StageDuet.backgroundPlacement(line), width: width,
                                fontSize: CTFontGetSize(fonts.main), lineSynced: line.lineSynced,
                                transliterationTimed: transliterationTimed, backgroundTransliteration: bgTransliteration,
                                backgroundTransliterationTimed: bgTransliterationTimed, backgroundTranslation: bgTranslation)
    }

    static func build(line index: Int, _ ctx: Context, layouts given: StageLineLayouts? = nil) -> StageLineAssets {
        let l = given ?? layouts(line: index, ctx)
        let main = block(l.main, ctx: ctx, lineSynced: l.lineSynced)
        let background = l.background.map { block($0, ctx: ctx, lineSynced: false) }
        func secondary(_ layout: StageParagraphLayout?, timed: StageVocalLayout?) -> StageLineAssets.Paragraph? {
            guard let layout else { return nil }
            if let timed {
                return StageLineAssets.Paragraph(layout: layout, rows: [], shadowTight: [], shadowWide: [],
                                                 timed: block(timed, ctx: ctx, lineSynced: false))
            }
            return paragraph(layout, ctx: ctx)
        }
        return StageLineAssets(index: index, main: main, background: background,
                               transliteration: secondary(l.transliteration, timed: l.transliterationTimed),
                               translation: secondary(l.translation, timed: nil),
                               backgroundTransliteration: secondary(l.backgroundTransliteration, timed: l.backgroundTransliterationTimed),
                               backgroundTranslation: secondary(l.backgroundTranslation, timed: nil),
                               side: l.side, backgroundPlacement: l.backgroundPlacement,
                               width: l.width, scale: ctx.scale, fontSize: l.fontSize)
    }

    /// 一段人声的位图:整词一张,拆字形的词每个字一张(长音强调再带一张辉光)。悬浮窗再给每个折行两层阴影。
    static func block(_ layout: StageVocalLayout, ctx: Context, lineSynced: Bool) -> StageLineAssets.Block {
        let fontSize = layout.fontSize
        let pad = ceil(max(4, fontSize * 0.3))
        let glowSigma = CGFloat(ctx.params.motion.glowRadius) * fontSize / 2
        var splitGlyphs: [Int: StageWordMotion] = [:]
        for word in layout.words where word.mode == .rise || word.mode == .emphasis { splitGlyphs[word.word] = word }
        var rows: [StageLineAssets.Block.Row] = Array(repeating: .init(), count: layout.rows.count)
        for (i, piece) in layout.pieces.enumerated() {
            let row = layout.rows[piece.row]
            if let word = splitGlyphs[piece.word] {
                for g in piece.graphemes {
                    let grapheme = row.graphemes[g]
                    guard let motionGlyph = word.glyphs.first(where: { $0.row == piece.row && $0.index == g }),
                          let bitmap = StageRasterizer.glyphs(row, range: grapheme.utf16Range, x0: grapheme.x0, x1: grapheme.x1,
                                                              pad: pad, scale: ctx.scale) else { continue }
                    let glow = word.mode == .emphasis
                        ? StageRasterizer.blurred(row, range: grapheme.utf16Range, x0: grapheme.x0, x1: grapheme.x1,
                                                  sigma: glowSigma, scale: ctx.scale)
                        : nil
                    rows[piece.row].glyphs.append(.init(row: piece.row, grapheme: g, word: piece.word, ordinal: motionGlyph.ordinal,
                                                        startMs: motionGlyph.startMs, lengthMs: motionGlyph.lengthMs,
                                                        bitmap: bitmap, glow: glow))
                }
            } else {
                let lo = row.graphemes[piece.graphemes.lowerBound].utf16Range.lowerBound
                let hi = row.graphemes[piece.graphemes.upperBound - 1].utf16Range.upperBound
                if let bitmap = StageRasterizer.glyphs(row, range: lo..<hi, x0: piece.x0, x1: piece.x1, pad: pad, scale: ctx.scale) {
                    rows[piece.row].pieces.append(.init(piece: i, word: piece.word, bitmap: bitmap))
                }
            }
        }
        if ctx.shadows {
            let style = ctx.params.overlay
            for (r, row) in layout.rows.enumerated() {
                rows[r].shadowTight = StageRasterizer.blurred(row, range: 0..<Int.max, x0: 0, x1: row.width,
                                                             sigma: CGFloat(style.shadowTightRadius) * fontSize, scale: ctx.scale,
                                                             gain: style.shadowTightGain)
                rows[r].shadowWide = StageRasterizer.blurred(row, range: 0..<Int.max, x0: 0, x1: row.width,
                                                            sigma: CGFloat(style.shadowWideRadius) * fontSize, scale: ctx.scale,
                                                            gain: style.shadowWideGain)
            }
        }
        return StageLineAssets.Block(layout: layout, rows: rows, lineSynced: lineSynced)
    }

    static func paragraph(_ layout: StageParagraphLayout, ctx: Context) -> StageLineAssets.Paragraph {
        let size = layout.fontSize
        let pad = ceil(max(3, size * 0.25))
        let rows = layout.rows.map { StageRasterizer.row($0, pad: pad, scale: ctx.scale) }
        var tight: [StageRasterizer.Bitmap?] = []
        var wide: [StageRasterizer.Bitmap?] = []
        if ctx.shadows {
            let s = ctx.params.overlay
            // 副行字小:阴影半径按副行与主行字号的平均算,太小压不住背景,太大又糊成一片。
            let base = (size + CTFontGetSize(ctx.fonts.main)) / 2
            tight = layout.rows.map { StageRasterizer.blurred($0, range: 0..<Int.max, x0: 0, x1: $0.width,
                                                              sigma: CGFloat(s.shadowTightRadius) * base, scale: ctx.scale,
                                                              gain: s.shadowTightGain) }
            wide = layout.rows.map { StageRasterizer.blurred($0, range: 0..<Int.max, x0: 0, x1: $0.width,
                                                             sigma: CGFloat(s.shadowWideRadius) * base, scale: ctx.scale,
                                                             gain: s.shadowWideGain) }
        }
        return StageLineAssets.Paragraph(layout: layout, rows: rows, shadowTight: tight, shadowWide: wide)
    }
}
