import AppKit
import CoreText
import LyrimuseCore

/// 一行歌词排好版、画好位图的全部素材。后台建(Core Text 与 vImage 都可以在任意线程用),主线程只拿它搭图层。
struct StageLineAssets: @unchecked Sendable {
    /// 一段人声(主唱 / 背景人声)的素材。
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
            let startMs: Double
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

    /// 一段纯文字(译文、整行音译):每个折行一张。
    struct Paragraph: @unchecked Sendable {
        let layout: StageParagraphLayout
        let rows: [StageRasterizer.Bitmap?]
        let shadowTight: [StageRasterizer.Bitmap?]
        let shadowWide: [StageRasterizer.Bitmap?]
    }

    let index: Int
    let main: Block
    let background: Block?
    let transliteration: Paragraph?
    let translation: Paragraph?
    let side: StageSide
    let backgroundPlacement: StageBackgroundPlacement
    /// 画的时候用的宽(块宽)和比例,变了要重建。
    let width: CGFloat
    let scale: CGFloat
    let fontSize: CGFloat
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
}

/// 字体:按参数表取系统字体(或指定字体族)、字重;小字号时字重加一档、字距加一点。
struct StageFonts: @unchecked Sendable {
    let main: CTFont
    let background: CTFont
    let translation: CTFont
    let transliteration: CTFont
    let trackingEm: CGFloat
    let smallTrackingEm: CGFloat

    static let weights: [(String, NSFont.Weight)] = [
        ("ultralight", .ultraLight), ("thin", .thin), ("light", .light), ("regular", .regular), ("medium", .medium),
        ("semibold", .semibold), ("bold", .bold), ("heavy", .heavy), ("black", .black),
    ]

    static func make(size: CGFloat, params: StageSurfaceParameters) -> StageFonts {
        func font(_ size: CGFloat) -> CTFont {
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
        let bg = size * CGFloat(params.backgroundVocalsFontScale)
        let tr = size * CGFloat(params.translationFontScale)
        let tl = size * CGFloat(params.transliterationFontScale)
        return StageFonts(main: font(size), background: font(bg), translation: font(tr), transliteration: font(tl),
                          trackingEm: CGFloat(params.trackingEm), smallTrackingEm: CGFloat(params.smallFontTrackingEm))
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
        let medianSyllableMs: Double
        let shadows: Bool
        let lineSyncedSweeps: Bool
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

    /// 只排版、不画:整首歌每行都先排一遍(算行高、滚动位置),画位图只给屏幕附近的行。
    ///
    /// 悬浮窗(`ctx.shadows`)另有一条:一句最多折 `maxRowsPerLine` 行,再长先把这一句整句缩小(主唱、背景人声一起;译文、
    /// 音译各按自己的行数另算),缩到 `minFitScale` 还放不下才继续多折。缩放只在排版时定,之后每帧不变:长句不会被裁,也不抖。
    static func layouts(line index: Int, _ ctx: Context) -> StageLineLayouts {
        let maxRows = ctx.shadows ? ctx.params.overlay.maxRowsPerLine : 0
        let plain = layouts(line: index, ctx, fonts: ctx.fonts)
        guard maxRows > 0 else { return plain }
        let rows = (main: plain.main.rows.count, translation: plain.translation?.rows.count ?? 0,
                    transliteration: plain.transliteration?.rows.count ?? 0)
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
            ? fit { layouts(line: index, ctx, fonts: fonts($0)).translation?.rows.count ?? 0 } : 1
        let transliterationScale = rows.transliteration > maxRows
            ? fit { layouts(line: index, ctx, fonts: fonts($0)).transliteration?.rows.count ?? 0 } : 1
        let m = mainScale == 1 ? ctx.fonts : fonts(mainScale)
        let t = translationScale == 1 ? ctx.fonts : fonts(translationScale)
        let r = transliterationScale == 1 ? ctx.fonts : fonts(transliterationScale)
        let mixed = StageFonts(main: m.main, background: m.background, translation: t.translation, transliteration: r.transliteration,
                               trackingEm: ctx.fonts.trackingEm, smallTrackingEm: ctx.fonts.smallTrackingEm)
        return layouts(line: index, ctx, fonts: mixed)
    }

    private static func layouts(line index: Int, _ ctx: Context, fonts: StageFonts) -> StageLineLayouts {
        let line = ctx.document.lines[index]
        let side = ctx.timeline.sides.indices.contains(index) ? ctx.timeline.sides[index] : .start
        let width = blockWidth(ctx, side: side)
        let align = alignment(ctx, side: side)
        let japanese = ctx.document.isJapanese
        func language(_ text: String, translation: Bool) -> String? {
            LyricTypesetting.language(for: text, translation: translation, japaneseSong: japanese, traditionalChinese: false)
        }
        let mainText = line.text
        let mainStyle = fonts.style(fonts.main, language: language(mainText, translation: false), params: ctx.params)
        let mainOptions = ctx.params.layoutOptions(alignment: align, songMedianSyllableMs: ctx.medianSyllableMs, background: false,
                                                   lineSynced: line.lineSynced)
        let main = StageLayoutEngine.layoutVocal(line.main, style: mainStyle, maxWidth: width, options: mainOptions)
        var background: StageVocalLayout?
        let bgSyllables = StageDuet.backgroundDisplaySyllables(line.background)
        if !bgSyllables.isEmpty {
            let bgStyle = fonts.style(fonts.background, language: language(StageLine.joined(bgSyllables), translation: false),
                                      params: ctx.params)
            let options = ctx.params.layoutOptions(alignment: align, songMedianSyllableMs: ctx.medianSyllableMs, background: true,
                                                   lineSynced: false)
            background = StageLayoutEngine.layoutVocal(bgSyllables, style: bgStyle, maxWidth: width, options: options)
        }
        var transliteration: StageParagraphLayout?
        if ctx.params.showTransliteration, let tl = line.transliteration?.text, !tl.isEmpty, tl != mainText {
            let style = fonts.style(fonts.transliteration, language: nil, params: ctx.params)
            transliteration = StageLayoutEngine.layoutParagraph(tl, style: style, maxWidth: width, alignment: align)
        }
        var translation: StageParagraphLayout?
        if ctx.params.showTranslation, let tr = line.translation, !tr.isEmpty, tr != mainText {
            let style = fonts.style(fonts.translation, language: language(tr, translation: true), params: ctx.params)
            translation = StageLayoutEngine.layoutParagraph(tr, style: style, maxWidth: width, alignment: align)
        }
        return StageLineLayouts(main: main, background: background, transliteration: transliteration, translation: translation,
                                side: side, backgroundPlacement: StageDuet.backgroundPlacement(line), width: width,
                                fontSize: CTFontGetSize(fonts.main), lineSynced: line.lineSynced)
    }

    static func build(line index: Int, _ ctx: Context, layouts given: StageLineLayouts? = nil) -> StageLineAssets {
        let l = given ?? layouts(line: index, ctx)
        let main = block(l.main, ctx: ctx, lineSynced: l.lineSynced)
        let background = l.background.map { block($0, ctx: ctx, lineSynced: false) }
        let transliteration = l.transliteration.map { paragraph($0, ctx: ctx) }
        let translation = l.translation.map { paragraph($0, ctx: ctx) }
        return StageLineAssets(index: index, main: main, background: background, transliteration: transliteration,
                               translation: translation, side: l.side, backgroundPlacement: l.backgroundPlacement,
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
                                                        startMs: motionGlyph.startMs, bitmap: bitmap, glow: glow))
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
