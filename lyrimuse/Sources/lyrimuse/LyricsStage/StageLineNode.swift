import AppKit
import LyrimuseCore
import QuartzCore

// 一行歌词的图层树,结构照 Apple 的 `SyncedLyricsLineLayer`(01-apple-music-native.md):
//
//     LineLayer(整行:位置、缩放、不透明度、景深模糊)
//     ├─ 延续过来的背景人声(上一行的,挂在主唱上方)
//     ├─ 背景人声(主唱前)
//     │  └─ 背景人声自己的读音、译文
//     ├─ TextContainer:主唱,每个折行一个 RowLayer
//     │  └─ RowLayer
//     │     ├─ 弥散阴影两层(只有悬浮窗)
//     │     ├─ 辉光(长音强调的字形)
//     │     └─ 文字(遮罩 = LineProgressGradientLayer:一条横向渐变,每帧按扫线改色标)
//     │        └─ WordLayer(整词一张位图)/ GlyphLayer(逐字上浮、长音强调拆开的字)
//     ├─ 背景人声(主唱后)
//     │  └─ 背景人声自己的读音、译文
//     ├─ 音译(逐音节时是一段按音节填色的人声块,按词对齐在主唱下面)
//     └─ 译文
//
// 每帧由场景按 (歌曲时间, dt) 求值后写属性,写之前关掉隐式动画;这里不装任何 CAAnimation。
// 所有图层坐标都按左上为原点、y 向下(场景根图层 geometryFlipped)。
//
// 文字的颜色按状态取四档(`StageTextPalette`,主唱、背景人声各一份,18-am-parity-visuals.md):当前行已唱 / 当前行未唱 /
// 已选中未开唱 / 非当前行;整行的景深(不透明度、模糊、缩放)由场景按 `StageSurfaceParameters.look(for:)` 写。

/// 所有图层都不要隐式动画。
private let stageNoActions: [String: CAAction] = [
    "position": NSNull(), "bounds": NSNull(), "transform": NSNull(), "opacity": NSNull(), "contents": NSNull(),
    "colors": NSNull(), "locations": NSNull(), "frame": NSNull(), "hidden": NSNull(), "filters": NSNull(),
    "sublayers": NSNull(), "mask": NSNull(), "anchorPoint": NSNull(), "backgroundColor": NSNull(),
    "contentsMultiplyColor": NSNull(), "compositingFilter": NSNull(), "cornerRadius": NSNull(),
]

@MainActor
func stageLayer() -> CALayer {
    let layer = CALayer()
    layer.actions = stageNoActions
    return layer
}

/// 一张单通道位图做内容的图层,颜色用 `contentsMultiplyColor` 乘上去。
@MainActor
func stageBitmapLayer(_ bitmap: StageRasterizer.Bitmap, scale: CGFloat, color: CGColor) -> CALayer {
    let layer = stageLayer()
    layer.contents = bitmap.image
    layer.contentsScale = scale
    layer.contentsGravity = .resize
    layer.frame = bitmap.frame
    layer.setValue(color, forKey: "contentsMultiplyColor")
    return layer
}

/// 每帧画一行要用的东西。
struct StageLineFrameInput {
    /// 高亮时钟(已加 animationHeadstart)。退选中后句末补满时是往前赶过的时间(`StageLineStyleState.sweepTime`)。
    var timeMs: Double
    /// 选中程度 0…1(当前行、已选中未开唱 1),非当前行文字按 `deselectedTextAlpha` 那一档。
    var selection: Double
    /// 背景人声展开程度、延续的背景人声展开程度、译文显示程度。
    var backgroundExpansion: Double
    var carryExpansion: Double
    var secondaryVisibility: Double
    /// 逐行歌词「一起亮」时的亮度;nil = 按扫线。
    var lineSyncedLit: Double?
    /// 抬升、强调要不要动(减弱动态效果时关)。
    var motionEnabled: Bool
    /// 这一行此刻的状态(选中 / 已选中未开唱 / 非当前行,带符号的距离;`StageTimeline.frame`,17-am-parity-timing.md §0)。
    /// nil = 场景没给,按 `selection` 画。
    var state: StageLineState? = nil
    /// 用户正在手动滚动(AM `deselectedScrollTextColor` 那一档)。
    var userScrolling: Bool = false
    /// 「已选中未开唱」的程度(1 = 那一档颜色,0 = 正在唱;`StageLineStyleState.upcoming`)。场景没给时 0:选中的行按当前行画
    /// (还没开唱时扫线本来就全未唱)。
    var upcoming: Double = 0
    /// 读音、译文各自的显示程度(歌词窗口开关时的弹簧过渡),再乘 `secondaryVisibility`。
    var translationVisibility: Double = 1
    var transliterationVisibility: Double = 1
}

@MainActor
final class StageRowNode {
    let layer = stageLayer()
    let text = stageLayer()
    let gradient = CAGradientLayer()
    let glowContainer = stageLayer()
    private var pieceLayers: [(layer: CALayer, piece: Int, word: Int, origin: CGPoint)] = []
    private var glyphLayers: [(layer: CALayer, glow: CALayer?, glyph: StageLineAssets.Block.Glyph, origin: CGPoint,
                              glowOrigin: CGPoint)] = []
    private let rowIndex: Int
    private let rowPieces: [StageWordPiece]
    /// 两层阴影和它们的基础不透明度(自适应时按倍数改)。
    private var shadows: [(layer: CALayer, base: Float, tight: Bool)] = []
    private var lastLocations: [NSNumber] = []
    private var lastColors: [CGFloat] = []
    private var maskAttached = false
    private var lastTextOpacity: Float = -1

    init(row r: Int, block: StageLineAssets.Block, scale: CGFloat, color: CGColor, glowColor: CGColor, shadowColor: CGColor?,
         params: StageSurfaceParameters) {
        rowIndex = r
        rowPieces = block.layout.pieces.filter { $0.row == r }
        let row = block.layout.rows[r]
        let assets = block.rows[r]
        layer.frame = CGRect(x: row.x, y: row.y, width: row.width, height: row.height)
        let fontSize = block.layout.fontSize
        if let shadowColor {
            let style = params.overlay
            let offset = CGFloat(style.shadowOffsetY) * fontSize
            for (bitmap, alpha, tight) in [(assets.shadowWide, style.shadowWideAlpha, false),
                                           (assets.shadowTight, style.shadowTightAlpha, true)] {
                guard let bitmap else { continue }
                let shadow = stageBitmapLayer(bitmap, scale: scale, color: shadowColor)
                shadow.frame = bitmap.frame.offsetBy(dx: 0, dy: offset)
                shadow.opacity = Float(alpha)
                layer.addSublayer(shadow)
                shadows.append((shadow, Float(alpha), tight))
            }
        }
        layer.addSublayer(glowContainer)
        glowContainer.frame = layer.bounds
        if params.glowCompositing == "plusLighter" { glowContainer.compositingFilter = StageFilters.plusLighter() }
        text.frame = layer.bounds
        layer.addSublayer(text)
        gradient.actions = stageNoActions
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        // 遮罩要盖住抬升、放大后的字形:四周放宽。
        gradient.frame = layer.bounds.insetBy(dx: -fontSize * 1.5, dy: -fontSize * 0.8)
        for piece in assets.pieces {
            let l = stageBitmapLayer(piece.bitmap, scale: scale, color: color)
            text.addSublayer(l)
            pieceLayers.append((l, piece.piece, piece.word, l.position))
        }
        // 拆开的字形绕整词的中心(横向)、折行框高度的 `emphasisScaleAnchorY` 处(竖直)放大:原版的支点。整词里离中心远的字
        // 放大时自然往外挪,不另加横向散开。支点可以落在字形图层外面。
        var wordSpan: [Int: (lo: CGFloat, hi: CGFloat)] = [:]
        for piece in rowPieces {
            let span = wordSpan[piece.word] ?? (piece.x0, piece.x1)
            wordSpan[piece.word] = (min(span.lo, piece.x0), max(span.hi, piece.x1))
        }
        let pivotY = row.height * CGFloat(params.motion.emphasisScaleAnchorY)
        func pivot(_ frame: CGRect, word: Int) -> CGPoint {
            let span = wordSpan[word] ?? (frame.minX, frame.maxX)
            let centerX = (span.lo + span.hi) / 2
            return CGPoint(x: (centerX - frame.minX) / max(1, frame.width), y: (pivotY - frame.minY) / max(1, frame.height))
        }
        for glyph in assets.glyphs {
            let l = stageBitmapLayer(glyph.bitmap, scale: scale, color: color)
            let frame = glyph.bitmap.frame
            l.anchorPoint = pivot(frame, word: glyph.word)
            l.frame = frame
            text.addSublayer(l)
            var glowLayer: CALayer?
            var glowOrigin = CGPoint.zero
            if let glow = glyph.glow {
                let g = stageBitmapLayer(glow, scale: scale, color: glowColor)
                g.opacity = 0
                g.anchorPoint = pivot(glow.frame, word: glyph.word)
                g.frame = glow.frame
                glowContainer.addSublayer(g)
                glowLayer = g
                glowOrigin = g.position
            }
            glyphLayers.append((l, glowLayer, glyph, l.position, glowOrigin))
        }
    }

    /// 阴影强度倍数(悬浮窗自适应用):贴字的一层、大范围的一层分别乘。
    func setShadowScale(tight: Double, wide: Double) {
        for entry in shadows {
            let o = min(1, entry.base * Float(entry.tight ? tight : wide))
            if entry.layer.opacity != o { entry.layer.opacity = o }
        }
    }

    /// 写这一帧。`words` 是整块的运动计划(按词号查),`palette` 是这段文字(主唱或背景人声)的四档不透明度。
    func update(_ input: StageLineFrameInput, block: StageLineAssets.Block, words: [Int: StageWordMotion],
                params: StageSurfaceParameters, palette: StageTextPalette) {
        let layout = block.layout
        let fontSize = layout.fontSize
        let s = input.selection
        // 填色:有选中程度时挂渐变遮罩;完全不选中时摘掉遮罩、整行一个透明度(省一次离屏)。
        if s > 0.001 {
            let stops = StageSweep.rowStops(rowPieces, at: input.timeMs, fontSize: fontSize, uniform: input.lineSyncedLit)
            let frame = gradient.frame
            var locations: [NSNumber] = []
            var alphas: [CGFloat] = []
            for stop in stops {
                let x = (stop.x - frame.minX) / max(1, frame.width)
                locations.append(NSNumber(value: Double(min(1, max(0, x)))))
                alphas.append(CGFloat(palette.alpha(lit: stop.lit, selection: s, upcoming: input.upcoming)))
            }
            if locations.isEmpty {
                let a = CGFloat(palette.alpha(lit: 0, selection: s, upcoming: input.upcoming))
                locations = [0, 1]
                alphas = [a, a]
            }
            if !maskAttached {
                text.mask = gradient
                maskAttached = true
            }
            if locations != lastLocations || alphas != lastColors {
                gradient.locations = locations
                gradient.colors = alphas.map { CGColor(gray: 1, alpha: $0) }
                lastLocations = locations
                lastColors = alphas
            }
            if lastTextOpacity != 1 {
                text.opacity = 1
                lastTextOpacity = 1
            }
        } else {
            if maskAttached {
                text.mask = nil
                maskAttached = false
                lastLocations = []
                lastColors = []
            }
            let o = Float(min(1, max(0, palette.deselected)))
            if lastTextOpacity != o {
                text.opacity = o
                lastTextOpacity = o
            }
        }
        // 运动。
        let motion = params.motion
        for entry in pieceLayers {
            guard input.motionEnabled, let word = words[entry.word], word.mode == .lift else {
                if entry.layer.position != entry.origin { entry.layer.position = entry.origin }
                continue
            }
            let dy = StageMotion.wordLift(at: input.timeMs, startMs: word.startMs, fontSize: fontSize, motion)
            let p = CGPoint(x: entry.origin.x, y: entry.origin.y + dy)
            if entry.layer.position != p { entry.layer.position = p }
        }
        for entry in glyphLayers {
            guard input.motionEnabled, let word = words[entry.glyph.word] else { continue }
            var pose = StageGlyphPose.rest
            switch word.mode {
            case .rise:
                pose.dy = StageMotion.riseGlyph(at: input.timeMs, glyphStartMs: entry.glyph.startMs, fontSize: fontSize, motion)
            case .emphasis:
                pose = StageMotion.emphasisGlyph(at: input.timeMs, windowStartMs: entry.glyph.startMs,
                                                 windowLengthMs: entry.glyph.lengthMs, word: word, fontSize: fontSize, motion)
                // 停用后放大和辉光跟着选中程度收回(≤ 几百毫秒回到原状)。
                let k = CGFloat(min(1, max(0, s)))
                pose.dx *= k
                pose.scale = 1 + (pose.scale - 1) * k
                pose.glow *= min(1, max(0, s))
            case .lift, .none:
                break
            }
            let p = CGPoint(x: entry.origin.x + pose.dx, y: entry.origin.y + pose.dy)
            if entry.layer.position != p { entry.layer.position = p }
            let t = pose.scale == 1 ? CATransform3DIdentity : CATransform3DMakeScale(pose.scale, pose.scale, 1)
            if !CATransform3DEqualToTransform(entry.layer.transform, t) { entry.layer.transform = t }
            if let glow = entry.glow {
                let gp = CGPoint(x: entry.glowOrigin.x + pose.dx, y: entry.glowOrigin.y + pose.dy)
                if glow.position != gp { glow.position = gp }
                if !CATransform3DEqualToTransform(glow.transform, t) { glow.transform = t }
                let o = Float(pose.glow)
                if glow.opacity != o { glow.opacity = o }
            }
        }
    }
}

/// 一段人声(主唱、背景人声、延续过来的背景人声、逐音节读音)。
@MainActor
final class StageBlockNode {
    let layer = stageLayer()
    let block: StageLineAssets.Block
    private(set) var rows: [StageRowNode] = []
    private let words: [Int: StageWordMotion]
    /// 按背景人声那几档颜色画(背景人声、延续过来的背景人声、背景人声的逐音节读音)。
    let isBackground: Bool

    init(_ block: StageLineAssets.Block, scale: CGFloat, color: CGColor, glowColor: CGColor, shadowColor: CGColor?,
         params: StageSurfaceParameters, isBackground: Bool = false) {
        self.block = block
        self.isBackground = isBackground
        var map: [Int: StageWordMotion] = [:]
        for w in block.layout.words { map[w.word] = w }
        words = map
        layer.bounds = CGRect(x: 0, y: 0, width: block.layout.width, height: block.layout.height)
        layer.anchorPoint = .zero
        for r in block.layout.rows.indices {
            let node = StageRowNode(row: r, block: block, scale: scale, color: color, glowColor: glowColor,
                                    shadowColor: shadowColor, params: params)
            rows.append(node)
            layer.addSublayer(node.layer)
        }
    }

    var height: CGFloat { block.layout.height }

    func update(_ input: StageLineFrameInput, params: StageSurfaceParameters) {
        let palette = isBackground ? params.backgroundPalette : params.mainPalette
        for row in rows { row.update(input, block: block, words: words, params: params, palette: palette) }
    }

    func setShadowScale(tight: Double, wide: Double) {
        for row in rows { row.setShadowScale(tight: tight, wide: wide) }
    }
}

/// 一段纯文字(译文、音译);逐音节读音时里面是一段按音节填色的人声块。
@MainActor
final class StageParagraphNode {
    let layer = stageLayer()
    let height: CGFloat
    private var shadows: [(layer: CALayer, base: Float, tight: Bool)] = []
    /// 逐音节读音:按音节填色的那一段(颜色按它所属那段人声的几档走,整段不透明度再乘读音那一档)。
    private(set) var timed: StageBlockNode?

    init(_ paragraph: StageLineAssets.Paragraph, scale: CGFloat, color: CGColor, shadowColor: CGColor?,
         params: StageSurfaceParameters, background: Bool = false) {
        height = paragraph.layout.height
        layer.bounds = CGRect(x: 0, y: 0, width: paragraph.layout.width, height: paragraph.layout.height)
        layer.anchorPoint = .zero
        if let block = paragraph.timed {
            let node = StageBlockNode(block, scale: scale, color: color, glowColor: color, shadowColor: shadowColor, params: params,
                                      isBackground: background)
            node.layer.position = .zero
            layer.addSublayer(node.layer)
            timed = node
            return
        }
        let style = params.overlay
        for (i, row) in paragraph.layout.rows.enumerated() {
            let rowLayer = stageLayer()
            rowLayer.frame = CGRect(x: row.x, y: row.y, width: row.width, height: row.height)
            if let shadowColor {
                let offset = CGFloat(style.shadowOffsetY) * paragraph.layout.fontSize
                if i < paragraph.shadowWide.count, let b = paragraph.shadowWide[i] {
                    let l = stageBitmapLayer(b, scale: scale, color: shadowColor)
                    l.frame = b.frame.offsetBy(dx: 0, dy: offset)
                    l.opacity = Float(style.shadowWideAlpha)
                    rowLayer.addSublayer(l)
                    shadows.append((l, Float(style.shadowWideAlpha), false))
                }
                if i < paragraph.shadowTight.count, let b = paragraph.shadowTight[i] {
                    let l = stageBitmapLayer(b, scale: scale, color: shadowColor)
                    l.frame = b.frame.offsetBy(dx: 0, dy: offset)
                    l.opacity = Float(style.shadowTightAlpha)
                    rowLayer.addSublayer(l)
                    shadows.append((l, Float(style.shadowTightAlpha), true))
                }
            }
            if i < paragraph.rows.count, let bitmap = paragraph.rows[i] {
                rowLayer.addSublayer(stageBitmapLayer(bitmap, scale: scale, color: color))
            }
            layer.addSublayer(rowLayer)
        }
    }

    /// 逐音节读音按这一帧填色(静态文字什么都不做)。
    func update(_ input: StageLineFrameInput, params: StageSurfaceParameters) {
        timed?.update(input, params: params)
    }

    func setShadowScale(tight: Double, wide: Double) {
        for entry in shadows {
            let o = min(1, entry.base * Float(entry.tight ? tight : wide))
            if entry.layer.opacity != o { entry.layer.opacity = o }
        }
        timed?.setShadowScale(tight: tight, wide: wide)
    }
}

/// 一整行。
@MainActor
final class StageLineNode {
    let index: Int
    let assets: StageLineAssets
    /// 整行:位置、缩放、不透明度、模糊都写在它上面。锚点在左下(结束侧在右下),缩放从那里缩。
    let layer = stageLayer()
    let main: StageBlockNode
    let background: StageBlockNode?
    let transliteration: StageParagraphNode?
    let translation: StageParagraphNode?
    /// 背景人声自己的读音、译文(挂在背景人声下面,跟它一起展开收起)。
    let backgroundTransliteration: StageParagraphNode?
    let backgroundTranslation: StageParagraphNode?
    /// 上一行延续过来的背景人声。
    private(set) var carry: StageBlockNode?
    private(set) var carryFrom: Int?
    private let scale: CGFloat
    private let color: CGColor
    private let glowColor: CGColor
    private let shadowColor: CGColor?
    private var blurAttached = false
    private var lastBlur: CGFloat = -1
    /// 当前整行高度(随背景人声展开、副行显隐变化)。
    private(set) var height: CGFloat = 0

    init(_ assets: StageLineAssets, color: CGColor, glowColor: CGColor, shadowColor: CGColor?, params: StageSurfaceParameters) {
        index = assets.index
        self.assets = assets
        scale = assets.scale
        self.color = color
        self.glowColor = glowColor
        self.shadowColor = shadowColor
        main = StageBlockNode(assets.main, scale: assets.scale, color: color, glowColor: glowColor, shadowColor: shadowColor,
                              params: params)
        background = assets.background.map {
            StageBlockNode($0, scale: assets.scale, color: color, glowColor: glowColor, shadowColor: shadowColor, params: params,
                           isBackground: true)
        }
        transliteration = assets.transliteration.map {
            StageParagraphNode($0, scale: assets.scale, color: color, shadowColor: shadowColor, params: params)
        }
        translation = assets.translation.map {
            StageParagraphNode($0, scale: assets.scale, color: color, shadowColor: shadowColor, params: params)
        }
        backgroundTransliteration = assets.backgroundTransliteration.map {
            StageParagraphNode($0, scale: assets.scale, color: color, shadowColor: shadowColor, params: params, background: true)
        }
        backgroundTranslation = assets.backgroundTranslation.map {
            StageParagraphNode($0, scale: assets.scale, color: color, shadowColor: shadowColor, params: params, background: true)
        }
        layer.anchorPoint = CGPoint(x: assets.side == .end ? 1 : 0, y: 1)
        if let background { layer.addSublayer(background.layer) }
        if let backgroundTransliteration { layer.addSublayer(backgroundTransliteration.layer) }
        if let backgroundTranslation { layer.addSublayer(backgroundTranslation.layer) }
        layer.addSublayer(main.layer)
        if let transliteration { layer.addSublayer(transliteration.layer) }
        if let translation { layer.addSublayer(translation.layer) }
        height = assets.main.layout.height
    }

    /// 阴影强度倍数(悬浮窗自适应):各块、各段文字一起改。
    func setShadowScale(tight: Double, wide: Double) {
        main.setShadowScale(tight: tight, wide: wide)
        background?.setShadowScale(tight: tight, wide: wide)
        carry?.setShadowScale(tight: tight, wide: wide)
        transliteration?.setShadowScale(tight: tight, wide: wide)
        translation?.setShadowScale(tight: tight, wide: wide)
        backgroundTransliteration?.setShadowScale(tight: tight, wide: wide)
        backgroundTranslation?.setShadowScale(tight: tight, wide: wide)
    }

    /// 挂上 / 摘掉上一行延续过来的背景人声。
    func setCarry(_ block: StageLineAssets.Block?, from line: Int?, params: StageSurfaceParameters) {
        guard line != carryFrom else { return }
        carry?.layer.removeFromSuperlayer()
        carry = nil
        carryFrom = line
        guard let block else { return }
        let node = StageBlockNode(block, scale: scale, color: color, glowColor: glowColor, shadowColor: shadowColor, params: params,
                                  isBackground: true)
        layer.insertSublayer(node.layer, at: 0)
        carry = node
    }

    private static func clamp(_ v: Double) -> CGFloat { CGFloat(min(1, max(0, v))) }

    /// 静态副行(译文、整行读音)跟着这一行的字暗:非当前行的字压暗多少,副行也压多少,不比歌词本身亮(审计第 28 条)。
    /// 歌词窗口的非当前行字本身不压(`deselectedTextAlpha` 1),这里是 1;悬浮窗、灵动岛的下一句会压。
    static func secondaryLevel(selection: Double, params: StageSurfaceParameters) -> Double {
        let d = min(1, max(0, params.deselectedTextAlpha))
        return d + (1 - d) * min(1, max(0, selection))
    }

    /// 只排版、不写别的:按展开程度、副行显示程度算出各块的位置和整行高度(跟 `StageLineMetrics.height` 同一个算法)。
    @discardableResult
    func layoutBlocks(_ input: StageLineFrameInput, params: StageSurfaceParameters) -> CGFloat {
        let font = assets.fontSize
        var y: CGFloat = 0
        let bgGap = CGFloat(params.backgroundVocalsTopSpacing) * font
        let offset = CGFloat(params.backgroundVocalsOffset)
        let bgScaleFrom = CGFloat(params.backgroundVocalsDeselectedScale)
        let v = Self.clamp(input.secondaryVisibility)
        let transliterationShown = v * Self.clamp(input.transliterationVisibility)
        let translationShown = v * Self.clamp(input.translationVisibility)
        let level = Self.secondaryLevel(selection: input.selection, params: params)
        /// 摆一段副行:逐音节读音自己按扫线的几档画,不再乘这一行的暗度。
        func show(_ node: StageParagraphNode, at position: CGPoint, alpha: Double, visibility k: CGFloat) {
            node.layer.position = position
            let o = Float(min(1, max(0, alpha * (node.timed == nil ? level : 1)))) * Float(k)
            if node.layer.opacity != o { node.layer.opacity = o }
            node.layer.isHidden = k < 0.001
        }
        /// 背景人声块(连同它自己的读音、译文):展开程度 e 决定占多高、透明度、从上 / 下方 6pt 处滑进来、0.96 → 1 放大。
        /// 主唱上方的块间距在块后,下方的在块前。块的颜色由背景人声那几档给,整块只乘展开程度。
        func place(_ node: StageBlockNode, expansion raw: Double, above: Bool,
                   secondaries: [(node: StageParagraphNode?, visibility: CGFloat, alpha: Double)]) {
            let e = Self.clamp(raw)
            if !above { y += bgGap * e }
            let shift = (above ? offset : -offset) * (1 - e)
            node.layer.position = CGPoint(x: 0, y: y + shift)
            let s = bgScaleFrom + (1 - bgScaleFrom) * e
            node.layer.transform = s == 1 ? CATransform3DIdentity : CATransform3DMakeScale(s, s, 1)
            node.layer.opacity = Float(e)
            node.layer.isHidden = e < 0.001
            y += node.height * e
            for item in secondaries {
                guard let paragraph = item.node else { continue }
                let k = e * item.visibility
                y += bgGap * k
                show(paragraph, at: CGPoint(x: 0, y: y + shift), alpha: item.alpha * params.backgroundVocalsSecondaryAlpha,
                     visibility: k)
                y += paragraph.height * k
            }
            if above { y += bgGap * e }
        }
        let backgroundSecondaries: [(node: StageParagraphNode?, visibility: CGFloat, alpha: Double)] = [
            (backgroundTransliteration, transliterationShown, params.transliterationAlpha),
            (backgroundTranslation, translationShown, params.translationAlpha),
        ]
        if let carry { place(carry, expansion: input.carryExpansion, above: true, secondaries: []) }
        if let background, assets.backgroundPlacement == .before {
            place(background, expansion: input.backgroundExpansion, above: true, secondaries: backgroundSecondaries)
        }
        main.layer.position = CGPoint(x: 0, y: y)
        y += main.height
        if let background, assets.backgroundPlacement == .after {
            place(background, expansion: input.backgroundExpansion, above: false, secondaries: backgroundSecondaries)
        }
        let gap = CGFloat(params.translationSpacing) * font
        if let transliteration {
            y += gap * transliterationShown
            show(transliteration, at: CGPoint(x: 0, y: y), alpha: params.transliterationAlpha, visibility: transliterationShown)
            y += transliteration.height * transliterationShown
        }
        if let translation {
            y += gap * translationShown
            show(translation, at: CGPoint(x: 0, y: y), alpha: params.translationAlpha, visibility: translationShown)
            y += (translation.height + CGFloat(params.translationBottomPadding) * font) * translationShown
        }
        height = max(1, y)
        return height
    }

    /// 写这一帧的文字(填色、运动)。位置、缩放、透明度、模糊由 `place` 写。
    func update(_ input: StageLineFrameInput, params: StageSurfaceParameters) {
        main.update(input, params: params)
        var sideInput = input
        sideInput.lineSyncedLit = nil
        if let transliteration, !transliteration.layer.isHidden { transliteration.update(sideInput, params: params) }
        if let background, input.backgroundExpansion > 0.001 {
            background.update(sideInput, params: params)
            if let p = backgroundTransliteration, !p.layer.isHidden { p.update(sideInput, params: params) }
        }
        if let carry, input.carryExpansion > 0.001 {
            var carryInput = sideInput
            carryInput.selection = 1
            carryInput.upcoming = 0
            carry.update(carryInput, params: params)
        }
    }

    /// 摆到 (x, y)(行的左上角,场景坐标),写缩放、透明度、模糊(点)。
    func place(x: CGFloat, y: CGFloat, scale s: CGFloat, opacity: Double, blur: CGFloat) {
        let width = assets.width
        layer.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let ax = layer.anchorPoint.x
        layer.position = CGPoint(x: x + ax * width, y: y + height)
        let t = s == 1 ? CATransform3DIdentity : CATransform3DMakeScale(s, s, 1)
        if !CATransform3DEqualToTransform(layer.transform, t) { layer.transform = t }
        let o = Float(min(1, max(0, opacity)))
        if layer.opacity != o { layer.opacity = o }
        let radius = blur < 0.05 ? 0 : blur
        if radius == 0 {
            if blurAttached {
                layer.filters = nil
                blurAttached = false
                lastBlur = -1
            }
        } else {
            if !blurAttached {
                layer.filters = [LyricsLayerBlur.make()]
                blurAttached = true
            }
            if abs(radius - lastBlur) > 0.01 {
                layer.setValue(radius, forKeyPath: "filters.blur.inputRadius")
                lastBlur = radius
            }
        }
    }
}

/// 私有合成滤镜(加亮):取不到时退回 Core Image 的加法合成。
enum StageFilters {
    @MainActor
    static func plusLighter() -> Any? {
        let selector = NSSelectorFromString("filterWithType:")
        if let type = NSClassFromString("CAFilter") as? NSObject.Type, type.responds(to: selector),
           let f = type.perform(selector, with: "plusL")?.takeUnretainedValue() as? NSObject {
            return f
        }
        return CIFilter(name: "CIAdditionCompositing")
    }
}
