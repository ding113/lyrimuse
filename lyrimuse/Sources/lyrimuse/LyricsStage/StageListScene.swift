import AppKit
import LyrimuseCore
import QuartzCore

/// 歌词窗口的舞台:整首歌一列,锚行固定在视口某个高度,别的行按景深淡、糊、缩。
///
/// 每帧 `update` 一次:按高亮时钟(歌曲时间 + animationHeadstart)和滚动时钟(再加预测提前量)查时间线,算出锚、
/// 高亮行、景深区间,再给每行的位置弹簧换目标(锚变了时锚块下面的行逐行错开 min(4, 行数) × 50ms),走 dt,写图层。
/// 文字的填色、抬升、强调都是歌曲时间的纯函数,跳转后直接落在正确的样子;只有位置、景深、展开这些带历史的量走弹簧。
///
/// 没有时间轴的文档(`timing == .none`,纯文本歌词)走另一条:静态整页(`StageStaticPage`),小一号、细几档,
/// 不跟播放、不高亮、不填色、不自动滚,点了不跳。末尾小字(创作者名单;整页时再加一句「没有时间轴」)跟着歌词一起滚。
@MainActor
final class StageListScene {
    /// 场景根图层(y 向下),尺寸 = 视口。
    let root = stageLayer()
    /// 所有行都挂在它下面;文字用加亮合成叠在背景上。
    private let content = stageLayer()
    private(set) var params: StageSurfaceParameters
    private(set) var document: StageDocument = .empty
    private(set) var timeline = StageTimeline(document: .empty)
    private var layouts: [StageLineLayouts] = []
    private var states: [LineState] = []
    private var interludeStates: [StageSpringValue] = []
    private var nodes: [Int: StageLineNode] = [:]
    private var interludeNodes: [Int: StageInterludeNode] = [:]
    let store = StageAssetStore()
    private var viewport = CGSize(width: 800, height: 600)
    private var scale: CGFloat = 2
    private var focus: StageFocus?
    private var needsSnap = true
    private var fontSize: CGFloat = 32
    private var columnX: CGFloat = 0
    private var columnWidth: CGFloat = 0
    private var medianSyllableMs = 0.0
    /// 减弱动态效果:不错开、不抬升、换行直接落位。
    var reduceMotion = false
    /// 手动滚动:偏移量和最后一次滚动的时刻。
    private var userScrollOffset: CGFloat = 0
    private var lastUserScroll: CFTimeInterval = -1000
    /// 指针悬停(场景坐标,y 向下;nil = 指针不在窗口里):悬停那一行恢复清晰、不透明,文字背后垫一块圆角浅色
    /// (Music 的 `highlightView*`),点下去跳到那一句。
    private var hoverPoint: CGPoint?
    private(set) var hoveredLine: Int?
    private let hoverLayer = stageLayer()
    private var hoverFade = StageTween(0)
    private var hoverRect: CGRect = .zero
    private(set) var lastTimeMs: Double = 0
    /// 调试状态用。
    private(set) var debugActive: [Int] = []
    /// 末尾小字那一块(一张位图),和它的高度;没有要说的时候藏着。
    private let footer = stageLayer()
    private var footerHeight: CGFloat = 0
    /// 静态整页的内容底边(上一帧排出来的),手动滚动按它夹。
    private var staticBottom: Double = 0
    /// 整页时用的参数(字重细几档、字本身不分选中)。
    private var staticParams: StageSurfaceParameters
    /// 歌词栏的横向范围:nil = 整窗(参数表的左右留白);给了就是左栏「播放器」让出来之后的那一段
    /// (`LyricsWindowPlayerLayout.lyricsRegion`)。字号照旧按栏宽算。
    private(set) var columnRegion: StageColumnRegion?
    /// 左栏出现 / 收起那一下的旧排法:原来那几行挪进这一层,淡出、缩放平移到新栏的位置,走完摘掉(`beginRegionTransition`)。
    private var regionGhost: CALayer?
    /// 调试状态用:左栏出现 / 收起的过渡做了几次。
    private(set) var regionTransitions = 0

    private struct LineState {
        var y = StageSpringValue(0)
        var scale = StageSpringValue(1)
        var opacity = StageSpringValue(1)
        var blur = StageSpringValue(0)
        var selection: Double = 0
        var background = StageTween(0)
        var carry = StageTween(0)
        var secondary = StageSpringValue(1)
        var height: CGFloat = 0
    }

    init(params: StageSurfaceParameters) {
        self.params = params
        staticParams = Self.staticParameters(params)
        root.isGeometryFlipped = true
        root.masksToBounds = true
        root.addSublayer(content)
        hoverLayer.backgroundColor = CGColor(gray: 1, alpha: 0.1)
        hoverLayer.opacity = 0
        content.addSublayer(hoverLayer)
        footer.isHidden = true
        content.addSublayer(footer)
        applyCompositing()
        store.onReady = { [weak self] in self?.needsDisplay?() }
    }

    /// 后台素材建好、需要再画一帧时叫(宿主把显示链接叫醒)。
    var needsDisplay: (() -> Void)?

    private func applyCompositing() {
        content.compositingFilter = params.textCompositing == "plusLighter" ? StageFilters.plusLighter() : nil
    }

    func setParameters(_ p: StageSurfaceParameters) {
        guard p != params else { return }
        params = p
        staticParams = Self.staticParameters(p)
        applyCompositing()
        rebuild()
    }

    func setDocument(_ doc: StageDocument) {
        document = doc
        timeline = StageTimeline(document: doc, config: params.timeline, groupSide: params.groupSide)
        medianSyllableMs = StageLayoutEngine.medianSyllableMs(doc)
        focus = nil
        userScrollOffset = 0
        lastUserScroll = -1000
        rebuild()
    }

    /// 没有时间轴的整页(纯文本歌词)。
    private var isStatic: Bool { document.timing == .none }

    /// 整页用的参数:字重比正文细 `staticWeightSteps` 档;字本身不分选中(不透明度整行由 `staticTextAlpha` 给),不糊。
    static func staticParameters(_ p: StageSurfaceParameters) -> StageSurfaceParameters {
        var q = p
        let names = StageFonts.weights.map(\.0)
        let index = names.firstIndex(of: p.fontWeight.lowercased()) ?? 6
        q.fontWeight = names[max(0, index - max(0, p.staticWeightSteps))]
        q.deselectedTextAlpha = 1
        q.lineBlurEnabled = false
        return q
    }

    func setViewport(_ size: CGSize, scale: CGFloat) {
        setViewport(size, scale: scale, region: columnRegion, animated: false)
    }

    /// 视口和歌词栏范围一起换(窗口缩放、左栏出现 / 收起都走这里,只重排一次)。范围从「整窗」变成「让出左栏」或反过来时,
    /// `animated` 开着、屏上有字就做一次过渡(`beginRegionTransition`),不跳。
    func setViewport(_ size: CGSize, scale: CGFloat, region: StageColumnRegion?, animated: Bool) {
        let regionChanged = region != columnRegion
        guard size != viewport || scale != self.scale || regionChanged else { return }
        let widthChanged = size.width != viewport.width || scale != self.scale
        let flips = (region == nil) != (columnRegion == nil)
        if flips, animated, !reduceMotion, !nodes.isEmpty || !interludeNodes.isEmpty {
            beginRegionTransition(to: region, size: size)
        }
        viewport = size
        self.scale = scale
        columnRegion = region
        root.frame = CGRect(origin: .zero, size: size)
        content.frame = root.bounds
        if widthChanged || regionChanged { rebuild() } else { needsSnap = true }
    }

    // MARK: - 左栏出现 / 收起的过渡

    /// 歌词栏从整窗换到右边那一段(或者反过来),字号跟着栏宽变:屏上这一版挪进一层「残影」,按两边的栏宽比缩放、平移到新栏
    /// 的位置并淡出;新排出来的一版从旧位置、旧大小缩放平移回来并淡入。缩放的基点是锚行(视口 `selectedLinePosition` 处)
    /// 在栏里的对齐点(居左是栏左缘,居中是栏中线),所以当前那一句看起来是原地变小、滑过去。两版的透明度一个往下一个往上,
    /// 按加亮合成叠在背景上时两者相加,中途不会整体变暗。弹簧临界阻尼,响应 0.55s;残影 0.3s 淡完、弹簧停了就摘掉。
    private func beginRegionTransition(to region: StageColumnRegion?, size: CGSize) {
        regionGhost?.removeFromSuperlayer()
        regionGhost = nil
        guard viewport.width > 0, viewport.height > 0, size.width > 0, size.height > 0, fontSize > 0 else { return }
        let next = StageColumnLayout.column(viewportWidth: size.width, params: params, region: region)
        let lyricSize = CGFloat(params.fontSize(columnWidth: Double(next.width), inRegion: region != nil))
        let nextFont = isStatic ? max(12, (lyricSize * CGFloat(params.staticFontScale)).rounded()) : lyricSize
        guard nextFont > 0, columnWidth > 0 else { return }
        // 缩放比取两边的栏宽比,不取字号比:两栏和整窗的字号系数不同(0.0564 / 0.05,还有上下限),按字号比缩时
        // 贴栏右缘的那一侧(对唱的另一位)对不上、半途叠出重影。按栏宽比缩,栏的左右缘都正好落到位,字大小的那点出入
        // 由交叉淡入盖住。
        let s = next.width / columnWidth
        let center = params.lineTextAlignment == .center
        let fromX = center ? columnX + columnWidth / 2 : columnX
        let toX = center ? next.x + next.width / 2 : next.x
        let anchorY = size.height * CGFloat(isStatic ? params.staticTopFraction : params.selectedLinePosition)
        let fromY = viewport.height * CGFloat(isStatic ? params.staticTopFraction : params.selectedLinePosition)

        let ghost = stageLayer()
        ghost.frame = CGRect(origin: .zero, size: viewport)
        ghost.compositingFilter = content.compositingFilter
        for node in nodes.values { ghost.addSublayer(node.layer) }
        nodes.removeAll()
        for node in interludeNodes.values { ghost.addSublayer(node.layer) }
        interludeNodes.removeAll()
        if !footer.isHidden, footer.contents != nil {
            let copy = stageLayer()
            copy.contents = footer.contents
            copy.contentsScale = footer.contentsScale
            copy.opacity = footer.opacity
            copy.anchorPoint = footer.anchorPoint
            copy.bounds = footer.bounds
            copy.position = footer.position
            ghost.addSublayer(copy)
        }
        root.insertSublayer(ghost, below: content)
        regionGhost = ghost
        regionTransitions += 1

        // 两层都是铺满视口的一层、锚点在中心:层里的点 p 画到 position + k·(p − 中心)。要「把 A 处缩放 k 倍再放到 B」,
        // 就把 position 挪到 B − k·A + k·中心、缩放取 k。position 在父层(y 向下)的坐标里,缩放对称,翻转坐标不影响方向。
        func position(scale k: CGFloat, from a: CGPoint, to b: CGPoint, center c: CGPoint) -> CGPoint {
            CGPoint(x: b.x - k * a.x + k * c.x, y: b.y - k * a.y + k * c.y)
        }
        let ghostCenter = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let contentCenter = CGPoint(x: size.width / 2, y: size.height / 2)
        let fromAnchor = CGPoint(x: fromX, y: fromY), toAnchor = CGPoint(x: toX, y: anchorY)
        let ghostEnd = position(scale: s, from: fromAnchor, to: toAnchor, center: ghostCenter)
        let contentStart = position(scale: 1 / s, from: toAnchor, to: fromAnchor, center: contentCenter)
        let response = 0.55
        func spring(_ keyPath: String, _ from: Any, _ to: Any) -> CASpringAnimation {
            let a = CASpringAnimation(keyPath: keyPath)
            a.mass = 1
            a.stiffness = pow(2 * .pi / response, 2)
            a.damping = 4 * .pi / response
            a.fromValue = from
            a.toValue = to
            a.duration = a.settlingDuration
            return a
        }
        func fade(_ from: Float, _ to: Float, duration: Double, delay: Double = 0) -> CABasicAnimation {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = from
            a.toValue = to
            a.duration = duration
            a.beginTime = delay > 0 ? CACurrentMediaTime() + delay : 0
            a.fillMode = .backwards
            a.timingFunction = CAMediaTimingFunction(name: to > from ? .easeInEaseOut : .easeOut)
            return a
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak ghost] in
            MainActor.assumeIsolated {
                guard let self, let ghost, self.regionGhost === ghost else { return }
                ghost.removeFromSuperlayer()
                self.regionGhost = nil
            }
        }
        ghost.position = ghostEnd
        ghost.transform = CATransform3DMakeScale(s, s, 1)
        ghost.opacity = 0
        ghost.add(spring("position", NSValue(point: ghostCenter), NSValue(point: ghostEnd)), forKey: "lyrimuse.region-move")
        ghost.add(spring("transform.scale", 1.0, Double(s)), forKey: "lyrimuse.region-scale")
        ghost.add(fade(1, 0, duration: 0.3), forKey: "lyrimuse.region-fade")
        content.add(spring("position", NSValue(point: contentStart), NSValue(point: contentCenter)), forKey: "lyrimuse.region-move")
        content.add(spring("transform.scale", Double(1 / s), 1.0), forKey: "lyrimuse.region-scale")
        content.add(fade(0, 1, duration: 0.42, delay: 0.06), forKey: "lyrimuse.region-fade")
        CATransaction.commit()
    }

    /// 字号、栏宽、排版全部重来(换文档、换宽、换参数)。
    private func rebuild() {
        for node in nodes.values { node.layer.removeFromSuperlayer() }
        nodes.removeAll()
        for node in interludeNodes.values { node.layer.removeFromSuperlayer() }
        interludeNodes.removeAll()
        let column = StageColumnLayout.column(viewportWidth: viewport.width, params: params, region: columnRegion)
        columnWidth = column.width
        columnX = column.x
        let lyricFontSize = CGFloat(params.fontSize(columnWidth: Double(columnWidth), inRegion: columnRegion != nil))
        fontSize = isStatic ? max(12, (lyricFontSize * CGFloat(params.staticFontScale)).rounded()) : lyricFontSize
        let built = isStatic ? staticParams : params
        let fonts = StageFonts.make(size: fontSize, params: built)
        let sweeps: Bool
        switch params.lineSyncedFill {
        case "sweep": sweeps = true
        case "instant": sweeps = false
        default: sweeps = document.lines.contains { !$0.lineSynced }
        }
        let ctx = StageAssetBuilder.Context(document: document, timeline: timeline, params: built, fonts: fonts,
                                            columnWidth: columnWidth, scale: scale, medianSyllableMs: medianSyllableMs,
                                            shadows: false, lineSyncedSweeps: sweeps)
        store.reset(ctx)
        layouts = document.lines.indices.map { StageAssetBuilder.layouts(line: $0, ctx) }
        states = Array(repeating: LineState(), count: document.lines.count)
        interludeStates = Array(repeating: StageSpringValue(0), count: isStatic ? 0 : timeline.interludes.count)
        rebuildFooter(lyricFontSize: lyricFontSize)
        needsSnap = true
    }

    // MARK: - 末尾小字

    /// 末尾那几行小字:创作者名单(「创作者：甲、乙」,同网页歌词副屏末尾那一行的词条),整页时再加一句「没有时间轴」。
    /// 画成一张位图挂在内容层里,跟着歌词一起滚;字号按跟唱字号算(整页时也一样大),不透明度 `footerTextAlpha`。
    private func rebuildFooter(lyricFontSize: CGFloat) {
        let names = document.songwriters.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var paragraphs: [(label: String?, text: String)] = []
        if !names.isEmpty { paragraphs.append((L10n.t("创作者："), names.joined(separator: L10n.t("、")))) }
        if isStatic, !document.lines.isEmpty { paragraphs.append((nil, L10n.t("此歌词无时间戳，无法随播放高亮或自动滚动"))) }
        let size = max(CGFloat(params.footerMinFontSize), (lyricFontSize * CGFloat(params.footerFontScale)).rounded())
        // 一行歌词都没有时不画(那时舞台不排版,小字没有地方挂)。
        guard !paragraphs.isEmpty, !document.lines.isEmpty, columnWidth > 0,
              let drawn = Self.footerImage(paragraphs, size: size, width: columnWidth, centered: params.lineTextAlignment == .center,
                                           scale: scale)
        else {
            footer.contents = nil
            footer.isHidden = true
            footerHeight = 0
            return
        }
        footerHeight = drawn.height
        footer.contents = drawn.image
        footer.contentsScale = scale
        footer.opacity = Float(params.footerTextAlpha)
        footer.bounds = CGRect(x: 0, y: 0, width: columnWidth, height: drawn.height)
        footer.anchorPoint = .zero
        footer.isHidden = false
    }

    /// 几段小字画成一张白色位图(标准 CG 坐标画,挂在 y 向下的场景里照样是正的,同 `StageRasterizer`)。
    /// 有标签的那段标签用中粗、名单用常规字重。
    private static func footerImage(_ paragraphs: [(label: String?, text: String)], size: CGFloat, width: CGFloat, centered: Bool,
                                    scale: CGFloat) -> (image: CGImage, height: CGFloat)? {
        var alignment: CTTextAlignment = centered ? .center : .natural
        var spacing = size * 0.5
        let style = withUnsafeBytes(of: &alignment) { a in
            withUnsafeBytes(of: &spacing) { sp in
                CTParagraphStyleCreate([
                    CTParagraphStyleSetting(spec: .alignment, valueSize: a.count, value: a.baseAddress!),
                    CTParagraphStyleSetting(spec: .paragraphSpacing, valueSize: sp.count, value: sp.baseAddress!),
                ], 2)
            }
        }
        let white = CGColor(gray: 1, alpha: 1)
        func attributes(_ weight: NSFont.Weight) -> [NSAttributedString.Key: Any] {
            [NSAttributedString.Key(kCTFontAttributeName as String): NSFont.systemFont(ofSize: size, weight: weight) as CTFont,
             NSAttributedString.Key(kCTForegroundColorAttributeName as String): white,
             NSAttributedString.Key(kCTParagraphStyleAttributeName as String): style]
        }
        let text = NSMutableAttributedString()
        for (i, p) in paragraphs.enumerated() {
            if i > 0 { text.append(NSAttributedString(string: "\n", attributes: attributes(.regular))) }
            if let label = p.label { text.append(NSAttributedString(string: label, attributes: attributes(.semibold))) }
            text.append(NSAttributedString(string: p.text, attributes: attributes(.regular)))
        }
        let framesetter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: 0, length: 0), nil,
                                                               CGSize(width: width, height: .greatestFiniteMagnitude), nil)
        let height = ceil(fit.height) + 2
        let pw = Int(ceil(width * scale)), ph = Int(ceil(height * scale))
        guard pw > 0, ph > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0),
                                             CGPath(rect: CGRect(x: 0, y: 0, width: width, height: height), transform: nil), nil)
        CTFrameDraw(frame, ctx)
        guard let image = ctx.makeImage() else { return nil }
        return (image, height)
    }

    /// 小字放在内容坐标 `y`(行顶)处;在视口附近才露出来。
    private func placeFooter(y: CGFloat) {
        guard footerHeight > 0 else { return }
        footer.position = CGPoint(x: columnX, y: y)
        let visible = y + footerHeight > -viewport.height * 0.6 && y < viewport.height * 1.6
        if footer.isHidden == visible { footer.isHidden = !visible }
    }

    private var lineSyncedSweeps: Bool { store.context?.lineSyncedSweeps ?? true }

    // MARK: - 手动滚动

    /// 滚轮 / 触控板:整列跟手,停 `userScrollResumeMs` 后弹回跟随。整页(没有时间轴)不弹回,夹在整页范围里。
    func scroll(by dy: CGFloat, now: CFTimeInterval) {
        if isStatic {
            userScrollOffset = CGFloat(StageStaticPage.clampedOffset(Double(userScrollOffset + dy), bottom: staticBottom,
                                                                     viewportHeight: Double(viewport.height)))
            return
        }
        userScrollOffset += dy
        let limit = viewport.height * 3
        userScrollOffset = min(limit, max(-limit, userScrollOffset))
        lastUserScroll = now
    }

    private func isUserScrolling(_ now: CFTimeInterval) -> Bool {
        now - lastUserScroll < params.userScrollResumeMs / 1000
    }

    // MARK: - 悬停、点按

    /// 指针挪到(场景坐标)这里;nil = 离开窗口。下一帧按各行此刻的位置判悬停的是哪一行。
    func setHover(_ point: CGPoint?) {
        hoverPoint = point
    }

    /// 场景坐标落在哪一行上(只认屏上已经建好图层的行):行框上下各放宽半个行间距、左右放宽一点,行与行之间没有缝。
    func lineIndex(at point: CGPoint) -> Int? {
        // 整页没有时间:点了不跳,也不出悬停底块。
        guard !isStatic else { return nil }
        let spacing = CGFloat(params.paragraphSpacing) * fontSize
        let slop = fontSize * 0.3
        return nodes.first { _, node in
            node.layer.frame.insetBy(dx: -slop, dy: -spacing / 2).contains(point)
        }?.key
    }

    /// 悬停那一行文字的范围(场景坐标):主唱、背景人声、音译、译文各折行的并集。
    private func textRect(of node: StageLineNode) -> CGRect {
        var rect = CGRect.null
        func add(_ rows: [StageRow], dy: CGFloat) {
            for row in rows { rect = rect.union(CGRect(x: row.x, y: dy + row.y, width: row.width, height: row.height)) }
        }
        add(node.assets.main.layout.rows, dy: node.main.layer.position.y)
        if let bg = node.background, !bg.layer.isHidden { add(node.assets.background?.layout.rows ?? [], dy: bg.layer.position.y) }
        if let tl = node.transliteration, !tl.layer.isHidden {
            add(node.assets.transliteration?.layout.rows ?? [], dy: tl.layer.position.y)
        }
        if let tr = node.translation, !tr.layer.isHidden { add(node.assets.translation?.layout.rows ?? [], dy: tr.layer.position.y) }
        guard !rect.isNull else { return node.layer.frame }
        let frame = node.layer.frame
        return rect.offsetBy(dx: frame.minX, dy: frame.minY)
    }

    // MARK: - 每帧

    /// 停稳了(没在播放时可以降帧):弹簧都停了、过渡都走完了、素材都建好了。
    func isSettled(now: CFTimeInterval) -> Bool {
        if isStatic { return store.isIdle && !needsSnap }
        guard store.isIdle, !isUserScrolling(now), hoverFade.isSettled(now) else { return false }
        return states.allSatisfy {
            $0.y.isSettled && $0.scale.isSettled && $0.opacity.isSettled && $0.blur.isSettled && $0.secondary.isSettled
                && $0.background.isSettled(now) && $0.carry.isSettled(now) && ($0.selection == 0 || $0.selection == 1)
        } && interludeStates.allSatisfy(\.isSettled)
    }

    func update(timeMs t: Double, dtMs: Double, jumped: Bool, now: CFTimeInterval) {
        lastTimeMs = t
        let lines = document.lines
        guard !lines.isEmpty, layouts.count == lines.count else { return }
        if isStatic {
            updateStatic()
            return
        }
        let dt = dtMs / 1000
        let hl = t + params.animationHeadstart
        let scrollTime = hl + timeline.lookAheadMs(at: hl)
        let active = timeline.activeLines(at: hl)
        debugActive = active
        var newFocus = timeline.focus(at: hl, scrollTime: scrollTime)
        // 连续播放时锚不往回跳;跳转、第一帧不管。
        if !jumped, !needsSnap, let old = focus, let f = newFocus, f.position(in: timeline) < old.position(in: timeline) {
            newFocus = old
        }
        let focusChanged = newFocus != focus
        let previousFocus = focus
        focus = newFocus
        let range = timeline.focusRange(focus: newFocus, active: active)
        // 景深距离从焦点区间量起;间奏点占锚时区间是间奏点那一格(前后两行距离都是 1)。
        var focusLo = Double(range?.lowerBound ?? 0), focusHi = Double(range?.upperBound ?? 0)
        if case let .interlude(k)? = newFocus {
            let at = Double(timeline.interludes[k].afterLine) + 0.5
            focusLo = min(at, range.map { Double($0.lowerBound) } ?? at)
            focusHi = max(at, range.map { Double($0.upperBound) } ?? at)
        }
        let hasFocusRange = range != nil || newFocus != nil
        let scrolling = isUserScrolling(now)
        if !scrolling, userScrollOffset != 0 {
            // 手动滚动结束:把偏移交给各行的弹簧,弹回跟随。
            for i in states.indices { states[i].y.shift(by: userScrollOffset) }
            for k in interludeStates.indices { interludeStates[k].shift(by: userScrollOffset) }
            userScrollOffset = 0
        }

        // 悬停的那一行:按上一帧各行的位置判(行在动时差一帧看不出来)。
        let hovered = hoverPoint.flatMap { lineIndex(at: $0) }
        hoveredLine = hovered

        // 1. 每行的选中程度、景深、展开。
        let depthSpring = StageSpringParameters.response(params.depthResponse, dampingRatio: 1)
        let scaleSpring = StageSpringParameters.response(params.scaleResponse, dampingRatio: 1)
        for i in lines.indices {
            var s = states[i]
            let selected = active.contains(i)
            let tau = (selected ? params.selectionInTauMs : params.selectionOutTauMs) / 1000
            s.selection = needsSnap ? (selected ? 1 : 0) : StageEasing.approach(s.selection, selected ? 1 : 0, dt: dt, tau: tau)
            var distance = 0
            if hasFocusRange {
                let x = Double(i)
                if x < focusLo { distance = Int((focusLo - x).rounded(.up)) } else if x > focusHi { distance = Int((x - focusHi).rounded(.up)) }
            }
            let depth = params.depth(distance: distance)
            var opacityTarget = depth.opacity
            var blurTarget = depth.blurEm * Double(fontSize)
            if scrolling {
                opacityTarget = distance == 0 ? 1 : params.deselectedScrollTextAlpha
                blurTarget = 0
            }
            if i == hovered {
                opacityTarget = 1
                blurTarget = 0
            }
            let scaleTarget = distance == 0 ? 1 : params.deselectedScale
            if needsSnap {
                s.opacity.snap(to: opacityTarget)
                s.blur.snap(to: blurTarget)
                s.scale.snap(to: scaleTarget)
            } else {
                s.opacity.setTarget(opacityTarget)
                s.blur.setTarget(blurTarget)
                s.scale.setTarget(scaleTarget)
                s.opacity.step(dt: dt, depthSpring)
                s.blur.step(dt: dt, depthSpring)
                s.scale.step(dt: dt, scaleSpring)
            }
            let bgOn = timeline.backgroundExpanded(line: i, t: hl, scrollTime: scrollTime, focus: newFocus) ? 1.0 : 0.0
            let carryOn = timeline.incomingCarry(line: i, t: hl, scrollTime: scrollTime) != nil ? 1.0 : 0.0
            if needsSnap || reduceMotion {
                s.background.snap(bgOn)
                s.carry.snap(carryOn)
            } else {
                s.background.set(bgOn, now: now, duration: (bgOn > 0 ? params.backgroundVocalsExpandMs : params.backgroundVocalsCollapseMs) / 1000)
                s.carry.set(carryOn, now: now, duration: (carryOn > 0 ? params.backgroundVocalsExpandMs : params.backgroundVocalsCollapseMs) / 1000)
            }
            let secondaryTarget = 1.0
            if needsSnap { s.secondary.snap(to: secondaryTarget) } else {
                s.secondary.setTarget(secondaryTarget)
                s.secondary.step(dt: dt, params.showTranslationTransliterationSpringParameters)
            }
            let carryHeight: CGFloat? = i > 0 && timeline.carries[i - 1] != nil ? layouts[i - 1].background?.height : nil
            s.height = StageLineMetrics.height(layouts[i], backgroundExpansion: s.background.value(now), carryHeight: carryHeight,
                                               carryExpansion: s.carry.value(now), secondaryVisibility: s.secondary.value,
                                               params: params)
            states[i] = s
        }

        // 2. 内容坐标:行和间奏点一行一行往下排。
        let spacing = CGFloat(params.paragraphSpacing) * fontSize
        let dotsRowHeight = CGFloat(params.interlude.instrumentalBreakViewHeight) * fontSize
        var poses: [StageInterludePose] = timeline.interludes.map { $0.pose(at: hl, params.interlude) }
        if reduceMotion { poses = poses.map { var p = $0; p.scale = 1; return p } }
        var lineY = [CGFloat](repeating: 0, count: lines.count)
        var interludeY = [CGFloat](repeating: 0, count: timeline.interludes.count)
        var interludeH = [CGFloat](repeating: 0, count: timeline.interludes.count)
        var acc: CGFloat = 0
        func placeInterludes(after line: Int) {
            for (k, gap) in timeline.interludes.enumerated() where gap.afterLine == line {
                let h = (dotsRowHeight + spacing) * CGFloat(poses[k].heightFraction)
                interludeY[k] = acc
                interludeH[k] = dotsRowHeight * CGFloat(poses[k].heightFraction)
                acc += h
            }
        }
        placeInterludes(after: -1)
        for i in lines.indices {
            lineY[i] = acc
            acc += states[i].height + spacing
            placeInterludes(after: i)
        }

        // 3. 锚放在视口的 selectedLinePosition 处(第一句开始前用 firstLineStartingPosition)。
        var anchorContentY: CGFloat = 0
        var anchorFraction = params.selectedLinePosition
        switch newFocus {
        case let .line(a)?:
            anchorContentY = lineY[a]
            if a == 0, hl < Double(lines[0].beginMs) { anchorFraction = params.firstLineStartingPosition }
        case let .interlude(k)?:
            anchorContentY = interludeY[k]
        case nil:
            break
        }
        var shift = viewport.height * CGFloat(anchorFraction) - anchorContentY
        // 还在唱、离唱完还远的更早一行,顶部不许滚出视口(lyra)。
        if let p = timeline.protectedLine(at: hl), case let .line(a)? = newFocus, p < a {
            let top = lineY[p] + shift
            let margin = viewport.height * 0.06
            if top < margin { shift += margin - top }
        }

        // 4. 位置弹簧:锚变了时锚块下面的行逐行错开;跳转一大截时直接落位。
        let lineSpring = params.lineChangeSpringTimingParametersValues
        var snapAll = needsSnap || reduceMotion
        if jumped, let old = previousFocus, let f = newFocus,
           abs(f.position(in: timeline) - old.position(in: timeline)) > Double(params.snapJumpLines) {
            snapAll = true
        }
        let staggerOn = focusChanged && !jumped && !snapAll
        let blockEnd = Int(focusHi.rounded(.down))
        for i in lines.indices {
            let target = Double(lineY[i] + shift)
            if snapAll {
                states[i].y.snap(to: target)
                continue
            }
            var delay = 0.0
            if staggerOn, i > blockEnd, states[i].y.isSettled {
                delay = Double(min(params.lineStaggerMaxSteps, i - blockEnd)) * params.lineStaggerMs / 1000
            }
            states[i].y.setTarget(target, delay: delay)
            states[i].y.step(dt: dt, lineSpring)
        }
        for k in timeline.interludes.indices {
            let target = Double(interludeY[k] + shift)
            if snapAll {
                interludeStates[k].snap(to: target)
            } else {
                interludeStates[k].setTarget(target)
                interludeStates[k].step(dt: dt, lineSpring)
            }
        }
        needsSnap = false

        // 5. 哪些行在屏幕上:建 / 摘图层;素材只留屏幕附近的。
        let offset = Double(userScrollOffset)
        let lowY = -Double(viewport.height) * 0.6, highY = Double(viewport.height) * 1.6
        var visible: [Int] = []
        for i in lines.indices {
            let y = states[i].y.value + offset
            if y + Double(states[i].height) > lowY && y < highY { visible.append(i) }
        }
        let want = Set(visible.flatMap { [$0 - 2, $0 - 1, $0, $0 + 1, $0 + 2] }.filter { lines.indices.contains($0) })
        store.request(Array(want).sorted { abs($0 - (range?.lowerBound ?? 0)) < abs($1 - (range?.lowerBound ?? 0)) }, layouts: layouts)
        store.retain(only: Set(want.flatMap { [$0 - 6, $0, $0 + 6] }).union(want))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, node) in nodes where !visible.contains(i) {
            node.layer.removeFromSuperlayer()
            nodes.removeValue(forKey: i)
        }
        let color = StageColor.parse(params.textColor)
        let glow = params.glowColor.isEmpty ? color : StageColor.parse(params.glowColor)
        for i in visible {
            var node = nodes[i]
            if node == nil, let assets = store.assets(i) {
                let created = StageLineNode(assets, color: color, glowColor: glow, shadowColor: nil, params: params)
                content.addSublayer(created.layer)
                nodes[i] = created
                node = created
            }
            guard let node else { continue }
            let s = states[i]
            var carryBlock: StageLineAssets.Block?
            if i > 0, timeline.carries[i - 1] != nil, s.carry.value(now) > 0.001 { carryBlock = store.assets(i - 1)?.background }
            node.setCarry(carryBlock, from: carryBlock == nil ? nil : i - 1, params: params)
            let lineSynced = lines[i].lineSynced && !lineSyncedSweeps
            let input = StageLineFrameInput(
                timeMs: hl, selection: s.selection, backgroundExpansion: s.background.value(now),
                carryExpansion: s.carry.value(now), secondaryVisibility: s.secondary.value,
                lineSyncedLit: lineSynced ? StageSweep.lineSyncedLit(at: hl, beginMs: Double(lines[i].beginMs),
                                                                       fadeMs: params.lineSyncedFadeMs) : nil,
                motionEnabled: !reduceMotion)
            node.layoutBlocks(input, params: params)
            let x = columnX + (node.assets.side == .end && timeline.isDuet ? columnWidth - node.assets.width : 0)
            node.place(x: x, y: CGFloat(s.y.value + offset), scale: CGFloat(s.scale.value), opacity: s.opacity.value,
                       blur: CGFloat(s.blur.value))
            node.update(input, params: params)
        }
        // 间奏点。
        for (k, gap) in timeline.interludes.enumerated() {
            let pose = poses[k]
            guard pose.opacity > 0.001 || pose.heightFraction > 0.001 else {
                if let n = interludeNodes.removeValue(forKey: k) { n.layer.removeFromSuperlayer() }
                continue
            }
            let node = interludeNodes[k] ?? {
                let n = StageInterludeNode(fontSize: fontSize, params: params.interlude, color: color)
                content.addSublayer(n.layer)
                interludeNodes[k] = n
                return n
            }()
            let right = timeline.interludeSide(k) == .end && timeline.isDuet
            let x = right ? columnX + columnWidth : columnX
            node.apply(pose, rowX: x, rowY: CGFloat(interludeStates[k].value + offset), rowHeight: max(interludeH[k], 1),
                       anchorRight: right)
            _ = gap
        }
        // 悬停高亮:文字范围外扩半个字号的圆角浅色块,淡入 0.16 秒、淡出 0.25 秒;手动滚动期间不出。
        let hoverNode = hovered.flatMap { nodes[$0] }
        let hoverOn = hoverNode != nil && !scrolling ? 1.0 : 0.0
        if needsSnap || reduceMotion {
            hoverFade.snap(hoverOn)
        } else {
            hoverFade.set(hoverOn, now: now, duration: hoverOn > 0 ? 0.16 : 0.25)
        }
        if let hoverNode {
            let margin = fontSize * 0.45
            hoverRect = textRect(of: hoverNode).insetBy(dx: -margin, dy: -margin * 0.6)
            hoverLayer.cornerRadius = min(fontSize * 0.4, hoverRect.height / 2)
        }
        hoverLayer.frame = hoverRect
        hoverLayer.opacity = Float(hoverFade.value(now))
        // 末尾小字跟在最后一行(弹簧位置)下面一个行距。
        if let last = lines.indices.last {
            placeFooter(y: CGFloat(states[last].y.value + offset) + states[last].height + spacing)
        }
        CATransaction.commit()
    }

    /// 没有时间轴的整页:从视口上方一点开始一行一行排,空行多空一段,手动滚到哪儿停哪儿(`StageStaticPage`)。
    /// 不看时间、不分选中、不填色、不糊,点了不跳。
    private func updateStatic() {
        let lines = document.lines
        for i in lines.indices {
            states[i].height = StageLineMetrics.height(layouts[i], backgroundExpansion: 0, carryHeight: nil, carryExpansion: 0,
                                                       secondaryVisibility: 1, params: staticParams)
        }
        let spacing = Double(params.paragraphSpacing) * Double(fontSize)
        let page = StageStaticPage.layout(heights: states.map { Double($0.height) }, startsStanza: lines.map(\.startsStanza),
                                          spacing: spacing, stanzaGap: params.staticStanzaGapEm * Double(fontSize),
                                          top: Double(viewport.height) * params.staticTopFraction, footerHeight: Double(footerHeight))
        staticBottom = page.bottom
        userScrollOffset = CGFloat(StageStaticPage.clampedOffset(Double(userScrollOffset), bottom: page.bottom,
                                                                 viewportHeight: Double(viewport.height)))
        let offset = Double(userScrollOffset)
        needsSnap = false
        hoveredLine = nil
        debugActive = []

        let lowY = -Double(viewport.height) * 0.6, highY = Double(viewport.height) * 1.6
        var visible: [Int] = []
        for i in lines.indices {
            let y = page.lineY[i] + offset
            if y + Double(states[i].height) > lowY && y < highY { visible.append(i) }
        }
        let want = Set(visible.flatMap { [$0 - 2, $0 - 1, $0, $0 + 1, $0 + 2] }.filter { lines.indices.contains($0) })
        store.request(Array(want).sorted(), layouts: layouts)
        store.retain(only: Set(want.flatMap { [$0 - 6, $0, $0 + 6] }).union(want))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, node) in nodes where !visible.contains(i) {
            node.layer.removeFromSuperlayer()
            nodes.removeValue(forKey: i)
        }
        for (_, node) in interludeNodes { node.layer.removeFromSuperlayer() }
        interludeNodes.removeAll()
        let color = StageColor.parse(params.textColor)
        let input = StageLineFrameInput(timeMs: 0, selection: 0, backgroundExpansion: 0, carryExpansion: 0, secondaryVisibility: 1,
                                        lineSyncedLit: nil, motionEnabled: false)
        for i in visible {
            var node = nodes[i]
            if node == nil, let assets = store.assets(i) {
                let created = StageLineNode(assets, color: color, glowColor: color, shadowColor: nil, params: staticParams)
                content.addSublayer(created.layer)
                nodes[i] = created
                node = created
            }
            guard let node else { continue }
            node.setCarry(nil, from: nil, params: staticParams)
            node.layoutBlocks(input, params: staticParams)
            node.place(x: columnX, y: CGFloat(page.lineY[i] + offset), scale: 1, opacity: params.staticTextAlpha, blur: 0)
            node.update(input, params: staticParams)
        }
        hoverFade.snap(0)
        hoverLayer.opacity = 0
        placeFooter(y: CGFloat(page.footerY + offset))
        CATransaction.commit()
    }

    // MARK: - 调试

    var debugState: [String: Any] {
        [
            "timeMs": Int(lastTimeMs),
            "lines": document.lines.count,
            "active": debugActive,
            "focus": focus.map { "\($0)" } ?? "none",
            "nodes": nodes.keys.sorted(),
            "fontSize": Double(fontSize),
            "duet": timeline.isDuet,
            "interludes": timeline.interludes.count,
            "static": isStatic,
            "footer": footerHeight > 0 ? (document.songwriters.isEmpty ? "note" : "songwriters") : "none",
            "column": [Double(columnX), Double(columnWidth)],
            "region": columnRegion.map { [Double($0.minX), Double($0.maxX)] } ?? NSNull(),
            "regionTransitions": regionTransitions,
        ]
    }
}
