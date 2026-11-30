import AppKit
import LyrimuseCore
import QuartzCore

/// 歌词窗口的舞台:整首歌一列,锚行固定在视口某个高度,别的行按景深淡、糊、缩。
///
/// 每帧 `update` 一次:按高亮时钟(歌曲时间 + animationHeadstart)向时间线要这一刻的状态(`StageTimeline.frame`:锚、
/// 选中的行、每行带符号的距离,17-am-parity-timing.md),锚变了就挂一次滚动(原版的加法弹簧:逐行按离视口顶的距离错开,
/// 进出间奏、跳得远时整页走),走 dt,写图层。文字的填色、抬升、强调都是歌曲时间的纯函数,跳转后直接落在正确的样子;
/// 只有位置、景深、展开这些带历史的量走弹簧。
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
    private var interludeStates: [StageScrollSpring] = []
    private var nodes: [Int: StageLineNode] = [:]
    private var interludeNodes: [Int: StageInterludeNode] = [:]
    let store = StageAssetStore()
    private var viewport = CGSize(width: 800, height: 600)
    private var scale: CGFloat = 2
    private var focus: StageFocus?
    /// 上一帧的时间线状态:连续播放时状态不往回走(`StageTimeline.frame`)。
    private var frame: StageFrame?
    /// 上一帧的锚(对准哪一行或哪段间奏点、是不是开场、守着哪一行):变了就挂一次滚动。
    private var lastAnchor: StageScrollAnchor?
    /// 上一次锚换行的时刻(墙钟):换行弹簧分档按两次换行的间隔取(`lineChangeSpringTiers`)。
    private var lastLineChangeAt: CFTimeInterval = -1000
    /// 上一帧各段间奏点占不占一排:新长出来的那一排直接落位,只淡入(原版)。
    private var lastInterludeHolds: [Bool] = []
    /// 上一帧整列的平移量(视口坐标 = 排版坐标 + 它),手动滚动开始时锚停在这里。
    private var lastShift: CGFloat = 0
    private var needsSnap = true
    private var fontSize: CGFloat = 32
    /// 跟唱那一档的字号(整页时 `fontSize` 再缩小一档):末尾小字按它算,视口变高变矮时按它判断要不要重排。
    private var lyricFontSize: CGFloat = 32
    private var columnX: CGFloat = 0
    private var columnWidth: CGFloat = 0
    /// 减弱动态效果:不错开、不抬升,换行整页走一条弹簧(原版)。
    var reduceMotion = false
    /// 跟手的偏移量(画的时候加在各行位置上)。整页(没有时间轴)直接用它;跟唱时由 `manualScroll` 给(审计第 14 条:滚动期间
    /// 锚停在开始滚那一刻,停手后吸附到行,再滚回当前行,`StageManualScroll`)。
    private var userScrollOffset: CGFloat = 0
    private var manualScroll = StageManualScroll()
    /// 滚动条(AM `showsVerticalScrollIndicator`):轨道、滑块、滑块位置(0…1)、淡入淡出。平时不露,滚动时出现、停手
    /// `lingerSeconds` 后淡出;系统设成「始终显示滚动条」时一直露(`StageScroll.indicatorVisible`)。
    private let indicatorTrack = stageLayer()
    private let indicatorThumb = stageLayer()
    private var thumbFraction = StageSpringValue(0)
    private var indicatorFade = StageTween(0)
    private var chromeVisible = true
    /// 控件露 / 收是不带动画的那一下(窗口刚挂上、撤掉闲置隐藏):滚动条下一帧直接落位。
    private var chromeSnapPending = false
    /// 指针悬停(场景坐标,y 向下;nil = 指针不在窗口里):悬停那一行恢复清晰、不透明,文字背后垫一块圆角浅色
    /// (Music 的 `highlightView*`),点下去跳到那一句。
    private var hoverPoint: CGPoint?
    private(set) var hoveredLine: Int?
    /// 按下的那一行(AM `touchDownTransform`,审计第 38 条):按住时缩到 `touchDownTransform`,松手、拖走时弹回;自己一条弹簧,
    /// 乘在这一行景深的缩放上。弹回途中换了按的那一行时,上一行直接回原大小。
    private var pressedLine: Int?
    private var pressScale = StageSpringValue(1)
    private var pressScaleLine: Int?
    private let hoverLayer = stageLayer()
    private var hoverFade = StageTween(0)
    private var hoverRect: CGRect = .zero
    private(set) var lastTimeMs: Double = 0
    /// 调试状态用。
    private(set) var debugActive: [Int] = []
    /// 末尾小字那一块(一张位图),和它的高度;没有要说的时候藏着。
    private let footer = stageLayer()
    private var footerHeight: CGFloat = 0
    /// 末尾小字名单那一档的字号:吃景深时模糊按它算 em。
    private var footerFontSize: CGFloat = 12
    /// 末尾小字吃景深(`footerFollowsDepth`):透明度、模糊跟非当前行一样走弹簧。
    private var footerOpacity = StageSpringValue(0.5)
    private var footerBlur = StageSpringValue(0)
    private var footerBlurAttached = false
    /// 整页每行的行顶(上一帧排出来的,读屏估框用)。
    private var staticLineY: [Double] = []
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
        var y = StageScrollSpring(0)
        var scale = StageSpringValue(1)
        var opacity = StageSpringValue(1)
        var blur = StageSpringValue(0)
        var selection: Double = 0
        var background = StageTween(0)
        var carry = StageTween(0)
        var secondary = StageSpringValue(1)
        var height: CGFloat = 0
        /// 画法上带历史的几样:选中程度、已选中未开唱、退选中的时刻(句末补满),见 `StageLineStyleState`。
        var style = StageLineStyleState()
        /// 读音、译文各自的显示程度(开关时的过渡,显示 / 隐藏各用各的弹簧)。
        var transliteration = StageSpringValue(1)
        var translation = StageSpringValue(1)
        /// 指针在不在这一行上;悬停变化后景深走快的那条,停稳了再换回来。
        var hovered = false
        var hoverEasing = false
    }

    init(params: StageSurfaceParameters) {
        self.params = params
        staticParams = Self.staticParameters(params)
        root.isGeometryFlipped = true
        root.masksToBounds = true
        root.addSublayer(content)
        hoverLayer.backgroundColor = CGColor(gray: 1, alpha: CGFloat(params.highlightViewBackgroundAlpha))
        hoverLayer.opacity = 0
        content.addSublayer(hoverLayer)
        footer.isHidden = true
        content.addSublayer(footer)
        // 滚动条不在加亮合成的内容层里:跟原版一样是全强度的白,不跟文字一起淡。
        for layer in [indicatorTrack, indicatorThumb] {
            layer.isHidden = true
            layer.opacity = 0
            root.addSublayer(layer)
        }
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
        let timingChanged = p.timeline != params.timeline || p.groupSide != params.groupSide
        // 只开关了译文、读音(审计第 27 条):不重建,副行按显示 / 隐藏的弹簧过渡(关着的副行也排好画好了,
        // `keepsHiddenSecondaries`)。读音换主次(`prefersTransliteration`)、译文分两档时读音开关了、整页,还是重建。
        var others = p
        others.showTranslation = params.showTranslation
        others.showTransliteration = params.showTransliteration
        let transliterationToggled = p.showTransliteration != params.showTransliteration
        let tiered = p.translationSmallFontScale > 0 && p.translationSmallFontScale != p.translationFontScale
        let togglesOnly = others == params && !isStatic && store.context?.keepsHiddenSecondaries == true
            && !(transliterationToggled && (p.prefersTransliteration || tiered))
        params = p
        staticParams = Self.staticParameters(p)
        hoverLayer.backgroundColor = CGColor(gray: 1, alpha: CGFloat(p.highlightViewBackgroundAlpha))
        if togglesOnly {
            // 「自动生成」那一句按屏上画着的副行写,跟着重画。
            rebuildFooter(lyricFontSize: lyricFontSize)
            needsDisplay?()
            return
        }
        if timingChanged {
            // 时间线的规则(间奏门槛、选中行数上限…)变了:按新规则重建,状态从头算。
            timeline = StageTimeline(document: document, config: p.timeline, groupSide: p.groupSide)
            frame = nil
        }
        applyCompositing()
        rebuild()
    }

    func setDocument(_ doc: StageDocument) {
        document = doc
        timeline = StageTimeline(document: doc, config: params.timeline, groupSide: params.groupSide)
        focus = nil
        frame = nil
        userScrollOffset = 0
        manualScroll = StageManualScroll()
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
        // 字号带高度那一支(审计第 39 条):只是变高变矮、字号跟着变了也要重排。
        let heightSize = CGFloat(params.fontSize(columnWidth: Double(columnWidth), inRegion: columnRegion != nil,
                                                 viewportHeight: Double(size.height)))
        if widthChanged || regionChanged || abs(heightSize - lyricFontSize) > 0.25 { rebuild() } else { needsSnap = true }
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
        let lyricSize = CGFloat(params.fontSize(columnWidth: Double(next.width), inRegion: region != nil,
                                                viewportHeight: Double(size.height)))
        let nextFont = isStatic ? max(12, (lyricSize * CGFloat(params.staticFontScale)).rounded()) : lyricSize
        guard nextFont > 0, columnWidth > 0 else { return }
        // 缩放比取两边的栏宽比,不取字号比:两栏和整窗的字号系数不同(0.0564 / 0.05,还有上下限),按字号比缩时
        // 贴栏右缘的那一侧(对唱的另一位)对不上、半途叠出重影。按栏宽比缩,栏的左右缘都正好落到位,字大小的那点出入
        // 由交叉淡入盖住。
        let s = next.width / columnWidth
        let center = params.lineTextAlignment == .center
        let fromX = center ? columnX + columnWidth / 2 : columnX
        let toX = center ? next.x + next.width / 2 : next.x
        let anchorY = size.height * CGFloat(isStatic ? params.staticTopContentInset : params.selectedLinePosition)
        let fromY = viewport.height * CGFloat(isStatic ? params.staticTopContentInset : params.selectedLinePosition)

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
        // 所有动画从同一刻起算(`start`),而且都向前填充:这一拍要是在动画开始之前就被画出来(离屏逐帧的第 0 帧取在切换那一刻,
        // 早于提交;窗口服务器取帧也可能早一点),画的也是起点那一版:旧排法、残影不透明、新排法还没淡入。原先弹簧的 beginTime
        // 留 0(提交时才定)、又不填充,那一帧画的是图层的终值:残影已经缩到新栏、新排法已经露出来,看着就是「新排法、没有残影」,
        // 60ms 才开始真正的过渡(屏上验证的离屏逐帧撞过)。
        let start = CACurrentMediaTime()
        func spring(_ keyPath: String, _ from: Any, _ to: Any) -> CASpringAnimation {
            let a = CASpringAnimation(keyPath: keyPath)
            a.mass = 1
            a.stiffness = pow(2 * .pi / response, 2)
            a.damping = 4 * .pi / response
            a.fromValue = from
            a.toValue = to
            a.duration = a.settlingDuration
            a.beginTime = start
            a.fillMode = .backwards
            return a
        }
        func fade(_ from: Float, _ to: Float, duration: Double, delay: Double = 0) -> CABasicAnimation {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = from
            a.toValue = to
            a.duration = duration
            a.beginTime = start + delay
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
        lyricFontSize = CGFloat(params.fontSize(columnWidth: Double(columnWidth), inRegion: columnRegion != nil,
                                                viewportHeight: Double(viewport.height)))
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
                                            columnWidth: columnWidth, scale: scale,
                                            shadows: false, lineSyncedSweeps: sweeps, keepsHiddenSecondaries: !isStatic)
        store.reset(ctx)
        layouts = document.lines.indices.map { StageAssetBuilder.layouts(line: $0, ctx) }
        states = Array(repeating: LineState(), count: document.lines.count)
        interludeStates = Array(repeating: StageScrollSpring(0), count: isStatic ? 0 : timeline.interludes.count)
        lastAnchor = nil
        lastInterludeHolds = []
        // 排版重来了:手动滚动停住的那个位置不再对得上,下一帧落回当前行。
        manualScroll.requestRelease()
        rebuildFooter(lyricFontSize: lyricFontSize)
        needsSnap = true
    }

    // MARK: - 末尾小字

    /// 末尾那几行小字,自上而下:
    /// - 「自动生成」声明(AM `automaticallyCreatedDisclaimerFont`):屏上画着的译文 / 读音里有机器生成的才写;
    /// - 创作者名单(「创作者：甲、乙」,同网页歌词副屏末尾那一行的词条):标签、名单两种字体(AM `writtenByFont` /
    ///   `songwritersNamesFont`),对齐单独一项(AM `songwritersTextAlignment`,默认跟歌词);
    /// - 整页时再加一句「没有时间轴」。
    /// 画成一张位图挂在内容层里,跟着歌词一起滚;字号按跟唱字号算(整页时也一样大),不透明度 `footerTextAlpha`,
    /// 吃景深时再乘距离那一档(见 `update`)。
    private func rebuildFooter(lyricFontSize: CGFloat) {
        let names = document.songwriters.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let size = max(CGFloat(params.footerMinFontSize), (lyricFontSize * CGFloat(params.footerFontScale)).rounded())
        footerFontSize = size
        let lyricsAlignment: CTTextAlignment = params.lineTextAlignment == .center ? .center : .natural
        var paragraphs: [FooterParagraph] = []
        if let disclaimer = automaticallyCreatedDisclaimer {
            let disclaimerSize = max(CGFloat(params.footerMinFontSize),
                                     (size * CGFloat(params.automaticallyCreatedDisclaimerFontScale)).rounded())
            let font = Self.footerFont(disclaimerSize, params.automaticallyCreatedDisclaimerFontWeight)
            paragraphs.append(FooterParagraph(label: nil, text: disclaimer, labelFont: font, textFont: font,
                                              alignment: lyricsAlignment, spacingAfter: disclaimerSize * 0.5))
        }
        if !names.isEmpty {
            let labelSize = max(CGFloat(params.footerMinFontSize), (size * CGFloat(params.writtenByFontScale)).rounded())
            paragraphs.append(FooterParagraph(label: L10n.t("创作者："), text: names.joined(separator: L10n.t("、")),
                                              labelFont: Self.footerFont(labelSize, params.writtenByFontWeight),
                                              textFont: Self.footerFont(size, params.songwritersNamesFontWeight),
                                              alignment: songwritersAlignment, spacingAfter: size * 0.5))
        }
        if isStatic, !document.lines.isEmpty {
            let font = Self.footerFont(size, "regular")
            paragraphs.append(FooterParagraph(label: nil, text: L10n.t("此歌词无时间戳，无法随播放高亮或自动滚动"),
                                              labelFont: font, textFont: font, alignment: lyricsAlignment,
                                              spacingAfter: size * 0.5))
        }
        // 一行歌词都没有时不画(那时舞台不排版,小字没有地方挂)。
        guard !paragraphs.isEmpty, !document.lines.isEmpty, columnWidth > 0,
              let drawn = Self.footerImage(paragraphs, width: columnWidth, scale: scale)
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
        footerOpacity.snap(to: params.footerTextAlpha)
        footerBlur.snap(to: 0)
        setFooterBlur(0)
        footer.bounds = CGRect(x: 0, y: 0, width: columnWidth, height: drawn.height)
        footer.anchorPoint = .zero
        footer.isHidden = false
    }

    /// 末尾小字的一段:可选的标签(中粗)加正文,各用各的字体;对齐和段后距离按段给。
    private struct FooterParagraph {
        var label: String?
        var text: String
        var labelFont: NSFont
        var textFont: NSFont
        var alignment: CTTextAlignment
        var spacingAfter: CGFloat
    }

    /// 「自动生成」那一句:屏上画着的译文 / 读音里有机器生成的才写(AM `automaticallyCreatedDisclaimerFont` 那一行)。
    private var automaticallyCreatedDisclaimer: String? {
        let translation = params.showTranslation && document.hasTranslation && document.translationAutomaticallyCreated
        let transliteration = params.showTransliteration && document.hasTransliteration
            && document.transliterationAutomaticallyCreated
        switch (translation, transliteration) {
        case (true, true): return L10n.t("译文和读音为自动生成")
        case (true, false): return L10n.t("译文为自动生成")
        case (false, true): return L10n.t("读音为自动生成")
        case (false, false): return nil
        }
    }

    /// 署名的对齐(AM `songwritersTextAlignment`):auto 跟歌词(同原版),否则照参数。
    private var songwritersAlignment: CTTextAlignment {
        switch params.songwritersTextAlignment.lowercased() {
        case "start", "left": return .natural
        case "center": return .center
        case "end", "right": return .right
        default: return params.lineTextAlignment == .center ? .center : .natural
        }
    }

    /// 系统字体按参数表里的字重名(`StageFonts.weights` 那九档;认不出按常规)。
    private static func footerFont(_ size: CGFloat, _ weightName: String) -> NSFont {
        let weight = StageFonts.weights.first { $0.0 == weightName.lowercased() }?.1 ?? .regular
        return NSFont.systemFont(ofSize: size, weight: weight)
    }

    /// 几段小字画成一张白色位图(标准 CG 坐标画,挂在 y 向下的场景里照样是正的,同 `StageRasterizer`)。
    private static func footerImage(_ paragraphs: [FooterParagraph], width: CGFloat,
                                    scale: CGFloat) -> (image: CGImage, height: CGFloat)? {
        let white = CGColor(gray: 1, alpha: 1)
        let text = NSMutableAttributedString()
        for (i, p) in paragraphs.enumerated() {
            var alignment = p.alignment
            var spacing = p.spacingAfter
            let style = withUnsafeBytes(of: &alignment) { a in
                withUnsafeBytes(of: &spacing) { sp in
                    CTParagraphStyleCreate([
                        CTParagraphStyleSetting(spec: .alignment, valueSize: a.count, value: a.baseAddress!),
                        CTParagraphStyleSetting(spec: .paragraphSpacing, valueSize: sp.count, value: sp.baseAddress!),
                    ], 2)
                }
            }
            func attributes(_ font: NSFont) -> [NSAttributedString.Key: Any] {
                [NSAttributedString.Key(kCTFontAttributeName as String): font as CTFont,
                 NSAttributedString.Key(kCTForegroundColorAttributeName as String): white,
                 NSAttributedString.Key(kCTParagraphStyleAttributeName as String): style]
            }
            if let label = p.label { text.append(NSAttributedString(string: label, attributes: attributes(p.labelFont))) }
            text.append(NSAttributedString(string: p.text, attributes: attributes(p.textFont)))
            // 段尾的换行归这一段:段落样式(对齐、段后距离)按段尾那个换行认。
            if i < paragraphs.count - 1 { text.append(NSAttributedString(string: "\n", attributes: attributes(p.textFont))) }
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

    /// 末尾小字的景深模糊(同 `StageLineNode.place` 那一套滤镜)。
    private func setFooterBlur(_ blur: CGFloat) {
        let radius = blur < 0.05 ? 0 : blur
        if radius == 0 {
            if footerBlurAttached {
                footer.filters = nil
                footerBlurAttached = false
            }
            return
        }
        if !footerBlurAttached {
            footer.filters = [LyricsLayerBlur.make()]
            footerBlurAttached = true
        }
        footer.setValue(radius, forKeyPath: "filters.blur.inputRadius")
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
                                                                     viewportHeight: Double(viewport.height),
                                                                     keepFraction: 1 - params.staticBottomContentInset))
            return
        }
        // 开始滚的那一下锚停在上一帧的位置,之后换句不再带着列表走(停手后再滚回去);偏移夹在上下三屏里。
        manualScroll.scroll(by: Double(dy), now: now, currentShift: Double(lastShift), limit: Double(viewport.height * 3))
        userScrollOffset = CGFloat(manualScroll.offset)
        needsDisplay?()
    }

    /// 手动滚动中(从开始滚到滚回当前行)。
    private func isUserScrolling(_ now: CFTimeInterval) -> Bool {
        manualScroll.isActive || indicatorLingering(now)
    }

    /// 系统设置里「显示滚动条」是「始终」(或者接着鼠标时系统按传统样式显示):滚动条一直露着。
    private static var scrollersAlwaysShown: Bool { NSScroller.preferredScrollerStyle == .legacy }

    /// 滚动条还在停手后那一段里(`lingerSeconds`):到点要开始淡出,这期间不能停表。
    private func indicatorLingering(_ now: CFTimeInterval) -> Bool {
        let since = Double(now) - manualScroll.lastScrollAt
        return !Self.scrollersAlwaysShown && since >= 0 && since < params.scrollIndicator.lingerSeconds + 0.05
    }

    /// 点了一句(宿主在交给播放器跳转的同时叫):手动滚动那一段作废,下一帧滚回当前行。
    func noteLineTap() {
        manualScroll.requestRelease()
    }

    /// 窗口的控件露 / 收(「闲置时隐藏」,`LyricsStageWindow.applyIdle`):滚动条跟着淡入淡出。没开那个设置时一直是露着。
    func setChromeVisible(_ visible: Bool, animated: Bool) {
        chromeVisible = visible
        if !animated { chromeSnapPending = true }
        needsDisplay?()
    }

    /// 滚动条此刻画没画着(调试状态的 `scrollIndicator`;离屏截图照它画,跟窗口上看到的一致)。
    var isScrollIndicatorShown: Bool { !indicatorThumb.isHidden }

    // MARK: - 悬停、点按

    /// 指针挪到(场景坐标)这里;nil = 离开窗口。下一帧按各行此刻的位置判悬停的是哪一行。
    func setHover(_ point: CGPoint?) {
        hoverPoint = point
    }

    /// 按下(场景坐标)/ 松手、拖走(nil)。按在行上那一行缩一点(`touchDownTransform`)。
    func setPressed(_ point: CGPoint?) {
        let line = point.flatMap { lineIndex(at: $0) }
        pressedLine = line
        if let line { pressScaleLine = line }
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
        if let p = node.backgroundTransliteration, !p.layer.isHidden {
            add(node.assets.backgroundTransliteration?.layout.rows ?? [], dy: p.layer.position.y)
        }
        if let p = node.backgroundTranslation, !p.layer.isHidden {
            add(node.assets.backgroundTranslation?.layout.rows ?? [], dy: p.layer.position.y)
        }
        guard !rect.isNull else { return node.layer.frame }
        let frame = node.layer.frame
        return rect.offsetBy(dx: frame.minX, dy: frame.minY)
    }

    // MARK: - 每帧

    /// 停稳了(没在播放时可以降帧):弹簧都停了、过渡都走完了、素材都建好了。
    func isSettled(now: CFTimeInterval) -> Bool {
        if isStatic { return store.isIdle && !needsSnap }
        guard store.isIdle, !isUserScrolling(now), hoverFade.isSettled(now), indicatorFade.isSettled(now), thumbFraction.isSettled
        else { return false }
        return states.allSatisfy {
            $0.y.isSettled && $0.scale.isSettled && $0.opacity.isSettled && $0.blur.isSettled && $0.secondary.isSettled
                && $0.background.isSettled(now) && $0.carry.isSettled(now) && $0.style.isSettled
                && $0.translation.isSettled && $0.transliteration.isSettled
        } && interludeStates.allSatisfy(\.isSettled) && footerOpacity.isSettled && footerBlur.isSettled && pressScale.isSettled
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
        // 这一刻的时间线状态:锚、选中的行(含已选中未开唱)、每行带符号的距离(17-am-parity-timing.md §0)。连续播放时不往回走,
        // 扫线也按同一个时刻画:时钟小幅回调时停一下,不倒退。
        let current = timeline.frame(at: t + params.animationHeadstart, previous: needsSnap ? nil : frame, jumped: jumped)
        frame = current
        let hl = current.timeMs
        let newFocus = current.focus
        focus = newFocus
        let active = current.selected.filter { current.lines[$0].role == .selected }
        debugActive = active
        let scrolling = isUserScrolling(now)

        // 悬停的那一行:按上一帧各行的位置判(行在动时差一帧看不出来)。
        let hovered = hoverPoint.flatMap { lineIndex(at: $0) }
        hoveredLine = hovered

        // 1. 每行的画法(18-am-parity-visuals.md):选中程度、已选中未开唱、退选中后的句末补满(`StageLineStyleState`);整行景深按
        //    带符号距离查不对称的表、选中的行透明度直接落位(`look(for:)`,审计第 2、21–23 条);悬停那一行整行 `highlightLabelAlpha`、
        //    不糊,悬停变化时景深走快的那条(原版 0.16s,第 37 条);背景人声、读音、译文的展开。
        let depthSpring = StageSpringParameters.response(params.depthResponse, dampingRatio: 1)
        let hoverSpring = StageSpringParameters.response(params.highlightDepthResponse, dampingRatio: 1)
        let scaleSpring = StageSpringParameters.response(params.scaleResponse, dampingRatio: 1)
        // 末尾小字的景深跟各行一样:只有第一帧直接落位(`needsSnap` 到第 4 步就清掉了,先记下)。
        let depthSnap = needsSnap
        for i in lines.indices {
            var s = states[i]
            let lineState = current.lines[i]
            s.style.step(isSelected: lineState.isSelected, isUpcoming: lineState.role == .selectedUpcoming, timeMs: hl, dt: dt,
                         snap: needsSnap || jumped, params)
            s.selection = s.style.selection
            var look = params.look(for: lineState, userScrolling: scrolling)
            // 隐藏已唱过的行(AM `hidePreviousLines`,默认关):锚上方的行淡掉;手动滚动时照常显示。
            if params.hidePreviousLines, lineState.isAbove, !scrolling { look.opacity = 0 }
            let isHovered = i == hovered
            if isHovered {
                look.opacity = params.highlightLabelAlpha
                look.blurEm = 0
            }
            if isHovered != s.hovered {
                s.hovered = isHovered
                s.hoverEasing = true
            }
            let opacityTarget = look.opacity
            let blurTarget = look.blurEm * Double(fontSize)
            let depthCurve = s.hoverEasing ? hoverSpring : depthSpring
            if needsSnap {
                s.opacity.snap(to: opacityTarget)
                s.blur.snap(to: blurTarget)
                s.scale.snap(to: look.scale)
                s.hoverEasing = false
            } else {
                s.opacity.setTarget(opacityTarget)
                // 选中的行透明度瞬时到位(原版:不然跟填色相乘会先暗一拍);模糊、缩放照常走弹簧。
                if look.snapsOpacity { s.opacity.snap(to: opacityTarget) }
                s.blur.setTarget(blurTarget)
                s.scale.setTarget(look.scale)
                s.opacity.step(dt: dt, depthCurve)
                s.blur.step(dt: dt, depthCurve)
                s.scale.step(dt: dt, scaleSpring)
                if s.hoverEasing, s.opacity.isSettled, s.blur.isSettled { s.hoverEasing = false }
            }
            // 背景人声跟着行走:选中(在唱、已选中未开唱)就展开,退成非当前行、延续到下一行之后收起。
            let bgOn = timeline.backgroundExpanded(line: i, in: current) ? 1.0 : 0.0
            let carryOn = timeline.incomingCarry(line: i, t: hl) != nil ? 1.0 : 0.0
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
            // 开关读音、译文(审计第 27 条):各自一条显示程度,显示、隐藏各用各的弹簧(AM 的两组参数);行高跟着它变,下面的行
            // 跟着行高走(同背景人声展开)。
            let showsTransliteration = params.showTransliteration ? 1.0 : 0.0
            let showsTranslation = params.showTranslation ? 1.0 : 0.0
            if needsSnap {
                s.transliteration.snap(to: showsTransliteration)
                s.translation.snap(to: showsTranslation)
            } else {
                s.transliteration.setTarget(showsTransliteration)
                s.translation.setTarget(showsTranslation)
                s.transliteration.step(dt: dt, showsTransliteration > 0 ? params.showTranslationTransliterationSpringParameters
                                                                          : params.hideTranslationTransliterationSpringParameters)
                s.translation.step(dt: dt, showsTranslation > 0 ? params.showTranslationTransliterationSpringParameters
                                                                : params.hideTranslationTransliterationSpringParameters)
            }
            let carryHeight: CGFloat? = i > 0 && timeline.carries[i - 1] != nil ? layouts[i - 1].background?.height : nil
            s.height = StageLineMetrics.height(layouts[i], backgroundExpansion: s.background.value(now), carryHeight: carryHeight,
                                               carryExpansion: s.carry.value(now), secondaryVisibility: s.secondary.value,
                                               translationVisibility: s.translation.value,
                                               transliterationVisibility: s.transliteration.value, params: params)
            states[i] = s
        }

        // 2. 内容坐标:行和间奏点一行一行往下排。间奏点那一排从点出现到交出锚占位(原版:出现时插进一排、交出锚时拿掉,
        //    位置的变化由整页弹簧带过去);点自己出现、收起的样子照姿态画。
        let spacing = CGFloat(params.paragraphSpacing) * fontSize
        let dotsRowHeight = CGFloat(params.interlude.instrumentalBreakViewHeight) * fontSize
        var poses: [StageInterludePose] = timeline.interludes.map { $0.pose(at: hl, params.interlude) }
        if reduceMotion { poses = poses.map { var p = $0; p.scale = 1; return p } }
        let holds = timeline.interludes.indices.map { timeline.interludeHoldsRow($0, at: hl) }
        var lineY = [CGFloat](repeating: 0, count: lines.count)
        var interludeY = [CGFloat](repeating: 0, count: timeline.interludes.count)
        var acc: CGFloat = 0
        func placeInterludes(after line: Int) {
            for (k, gap) in timeline.interludes.enumerated() where gap.afterLine == line {
                interludeY[k] = acc
                if holds[k] { acc += dotsRowHeight + spacing }
            }
        }
        placeInterludes(after: -1)
        for i in lines.indices {
            lineY[i] = acc
            acc += states[i].height + spacing
            placeInterludes(after: i)
        }

        // 3. 锚:锚行(或间奏点那一排)「行内 selectedLinePosition 处」对准视口的同一比例处(原版,审计第 9 条);开场(第一句
        //    还没被选中)时第一句按 firstLineStartingPosition 放,有前奏点时点在它上面(审计第 10 条)。
        var anchorTop: CGFloat = 0
        var anchorHeight: CGFloat = 0
        var anchorFraction = params.selectedLinePosition
        if current.isOpening {
            anchorTop = lineY[0]
            anchorHeight = states[0].height
            anchorFraction = params.firstLineStartingPosition
        } else {
            switch newFocus {
            case let .line(a)?:
                anchorTop = lineY[a]
                anchorHeight = states[a].height
            case let .interlude(k)?:
                anchorTop = interludeY[k]
                anchorHeight = holds[k] ? dotsRowHeight : 0
            case nil:
                break
            }
        }
        // 行内的对齐点一律是 selectedLinePosition(开场时也是):开场位只换视口那一头,滚到锚位时落差正好 (0.52 − 0.37) 个视口高。
        var shift = CGFloat(StageScroll.anchorShift(viewportHeight: Double(viewport.height), top: Double(anchorTop),
                                                    height: Double(anchorHeight), fraction: anchorFraction,
                                                    lineFraction: params.selectedLinePosition))
        // 还在唱、离唱完还远的更早一行,顶部不许滚出视口(lyra;`partnerProtectMs` 为 0 时关)。
        var guardedLine: Int?
        if let p = timeline.protectedLine(at: hl), case let .line(a)? = newFocus, p < a,
           let guarded = StageScroll.guardedShift(Double(shift), guardedTop: Double(lineY[p]), viewportHeight: Double(viewport.height)) {
            shift = CGFloat(guarded)
            guardedLine = p
        }

        // 4. 位置:锚变了挂一次滚动(`StageScrollSpring`,原版的加法动画),目标的连续变化(行高、背景人声展开)直接跟。怎么动
        //    (逐行错开 / 整页 / 进出间奏)、手动滚动的停锚 / 吸附 / 滚回都在 Core(`StageScroll`、`StageManualScroll`)。
        let anchor = StageScrollAnchor(focus: newFocus, opening: current.isOpening, guardedLine: guardedLine)
        let anchorChanged = lastAnchor.map { $0 != anchor } ?? false
        let resuming = manualScroll.shouldResume(now: now, anchorChanged: anchorChanged, jumped: jumped, forced: needsSnap,
                                                 params: params)
        var motion: StageScrollMotion = .follow
        if needsSnap {
            motion = .snap
        } else if resuming {
            motion = manualScroll.resumeMotion(shift: Double(shift), viewportHeight: Double(viewport.height), params: params)
        } else if anchorChanged, !manualScroll.isActive, let old = lastAnchor {
            motion = StageScroll.motion(from: old, to: anchor, reduceMotion: reduceMotion, intervalMs: (now - lastLineChangeAt) * 1000,
                                        params: params)
            if case .stagger = motion { lastLineChangeAt = now }
        }
        if resuming {
            // 跟手的偏移并进各行的目标(画的位置不变),下面再弹回当前行。
            let held = manualScroll.resume()
            userScrollOffset = 0
            for i in states.indices { states[i].y.shift(by: held) }
            for k in interludeStates.indices { interludeStates[k].shift(by: held) }
        }
        let effectiveShift = CGFloat(manualScroll.effectiveShift(Double(shift)))
        let viewportHeight = Double(viewport.height)
        let em = Double(fontSize)
        for i in lines.indices {
            // 行高、目标先取出来:`&states[i].y` 占着 states 的时候不能再读它。
            let height = Double(states[i].height)
            let target = Double(lineY[i] + effectiveShift)
            StageScroll.advance(&states[i].y, motion: motion, to: target, height: height, viewportHeight: viewportHeight,
                                fontSize: em, params: params, dt: dt)
        }
        for k in timeline.interludes.indices {
            let target = Double(interludeY[k] + effectiveShift)
            let appearing = holds[k] && !(lastInterludeHolds.indices.contains(k) && lastInterludeHolds[k])
            if appearing {
                interludeStates[k].snap(to: target)
            } else {
                StageScroll.advance(&interludeStates[k], motion: motion, to: target, height: Double(dotsRowHeight),
                                    viewportHeight: viewportHeight, fontSize: em, params: params, dt: dt)
            }
        }
        lastInterludeHolds = holds
        lastAnchor = anchor
        lastShift = effectiveShift
        let snappedThisFrame = needsSnap
        needsSnap = false

        // 手动滚动停手后吸附到行(AM `snapScrollToLines`):离锚位最近的那一行对准锚位,整页那条弹簧滑过去。
        if manualScroll.isActive {
            let tops = states.map(\.y.target)
            let heights = states.map { Double($0.height) }
            manualScroll.stepSnap(now: now, dt: dt, lineTops: tops, lineHeights: heights, viewportHeight: viewportHeight, params: params)
            userScrollOffset = CGFloat(manualScroll.offset)
        }

        // 按下的那一行缩一点(审计第 38 条),松手弹回;手动滚动时不缩。
        let pressTarget = pressedLine != nil && !scrolling ? params.touchDownTransform : 1
        if reduceMotion {
            pressScale.snap(to: pressTarget)
        } else {
            pressScale.setTarget(pressTarget)
            pressScale.step(dt: dt, .response(params.touchDownResponse, dampingRatio: 1))
        }
        if pressedLine == nil, pressScale.isSettled { pressScaleLine = nil }

        // 5. 哪些行在屏幕上:建 / 摘图层;素材只留屏幕附近的。
        let offset = Double(userScrollOffset)
        let lowY = -Double(viewport.height) * 0.6, highY = Double(viewport.height) * 1.6
        var visible: [Int] = []
        for i in lines.indices {
            let y = states[i].y.value + offset
            if y + Double(states[i].height) > lowY && y < highY { visible.append(i) }
        }
        let want = Set(visible.flatMap { [$0 - 2, $0 - 1, $0, $0 + 1, $0 + 2] }.filter { lines.indices.contains($0) })
        let center = current.focusLine ?? current.selected.first ?? 0
        store.request(Array(want).sorted { abs($0 - center) < abs($1 - center) }, layouts: layouts)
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
            // 退选中时填色还没走完:句末补满,按往前赶过的时间画(审计第 17 条)。
            let sweepTime = s.style.sweepTime(hl, fillEndMs: node.assets.mainFillEndMs, params)
            let input = StageLineFrameInput(
                timeMs: sweepTime, selection: s.style.selection, backgroundExpansion: s.background.value(now),
                carryExpansion: s.carry.value(now), secondaryVisibility: s.secondary.value,
                lineSyncedLit: lineSynced ? StageSweep.lineSyncedLit(at: hl, beginMs: Double(lines[i].beginMs),
                                                                       fadeMs: params.lineSyncedFadeMs) : nil,
                motionEnabled: !reduceMotion, state: current.lines[i], userScrolling: scrolling,
                upcoming: s.style.upcoming, translationVisibility: s.translation.value,
                transliterationVisibility: s.transliteration.value)
            node.layoutBlocks(input, params: params)
            let x = columnX + (node.assets.side == .end && timeline.isDuet ? columnWidth - node.assets.width : 0)
            let pressFactor = i == pressScaleLine ? CGFloat(pressScale.value) : 1
            node.place(x: x, y: CGFloat(s.y.value + offset), scale: CGFloat(s.scale.value) * pressFactor, opacity: s.opacity.value,
                       blur: CGFloat(s.blur.value))
            node.update(input, params: params)
        }
        // 间奏点:点画在它那一排里(交出锚之后那一排不占位了,点照姿态收起)。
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
            // 居中排时点也居中(原版);居左时跟后面那一句同侧。
            let centered = params.lineTextAlignment == .center
            let x = centered ? columnX + columnWidth / 2 : right ? columnX + columnWidth : columnX
            node.apply(pose, rowX: x, rowY: CGFloat(interludeStates[k].value + offset), rowHeight: dotsRowHeight,
                       anchorRight: right, centered: centered)
            _ = gap
        }
        // 悬停高亮:文字范围外扩半个字号的圆角浅色块,淡入 0.16 秒、淡出 0.25 秒;手动滚动期间不出。
        let hoverNode = hovered.flatMap { nodes[$0] }
        let hoverOn = hoverNode != nil && !scrolling ? 1.0 : 0.0
        if needsSnap || reduceMotion {
            hoverFade.snap(hoverOn)
        } else {
            hoverFade.set(hoverOn, now: now, duration: (hoverOn > 0 ? params.highlightFadeInMs : params.highlightFadeOutMs) / 1000)
        }
        if let hoverNode {
            // 底块(AM `highlightViewMargin` / `highlightViewCornerRadius`,值是现值,待实测):四周外扩、上下 0.6 倍,圆角不超过半高。
            let margin = fontSize * CGFloat(params.highlightViewMargin)
            hoverRect = textRect(of: hoverNode).insetBy(dx: -margin, dy: -margin * 0.6)
            hoverLayer.cornerRadius = min(fontSize * CGFloat(params.highlightViewCornerRadius), hoverRect.height / 2)
        }
        hoverLayer.frame = hoverRect
        hoverLayer.opacity = Float(hoverFade.value(now))
        // 末尾小字跟在最后一行(弹簧位置)下面一个行距;吃景深时按排在最后一句后面的那一行算距离(原版的署名行)。
        if let last = lines.indices.last {
            placeFooter(y: CGFloat(states[last].y.value + offset) + states[last].height + spacing)
            var footerAlpha = params.footerTextAlpha
            var footerBlurTarget = 0.0
            if params.footerFollowsDepth, !scrolling {
                // 排在最后一句后面:最后一句的距离 + 1(最后一句已经在上方时按下方第 1 行)。
                let footerDistance = max(1, current.state(last).distance + 1)
                let footerDepth = params.depth(distance: footerDistance)
                footerAlpha *= footerDepth.opacity
                footerBlurTarget = footerDepth.blurEm * Double(footerFontSize)
            }
            if depthSnap {
                footerOpacity.snap(to: footerAlpha)
                footerBlur.snap(to: footerBlurTarget)
            } else {
                footerOpacity.setTarget(footerAlpha)
                footerBlur.setTarget(footerBlurTarget)
                footerOpacity.step(dt: dt, depthSpring)
                footerBlur.step(dt: dt, depthSpring)
            }
            let footerAlphaNow = Float(min(1, max(0, footerOpacity.value)))
            if footer.opacity != footerAlphaNow { footer.opacity = footerAlphaNow }
            setFooterBlur(CGFloat(footerBlur.value))
        }
        updateScrollIndicator(laidOutHeight: acc + footerHeight, scrollShift: effectiveShift + userScrollOffset,
                              snap: snappedThisFrame, dt: dt, now: now)
        CATransaction.commit()
    }

    /// 滚动条(AM `showsVerticalScrollIndicator`,原版对着 AM 量的自绘指示条):几何在 Core(`StageScrollIndicatorLayout`)。换句时
    /// 滑块沿整页那条弹簧过去,手动滚动时跟手;平时不露,滚动时出现、停手一会儿淡出,系统设成「始终显示」时一直露。
    private func updateScrollIndicator(laidOutHeight: CGFloat, scrollShift: CGFloat, snap: Bool, dt: Double, now: CFTimeInterval) {
        let style = params.scrollIndicator
        let layout = StageScrollIndicatorLayout.make(viewportWidth: Double(viewport.width), viewportHeight: Double(viewport.height),
                                                     laidOutHeight: Double(laidOutHeight), scrollShift: Double(scrollShift),
                                                     params: params)
        let wanted = StageScroll.indicatorVisible(enabled: layout.enabled, alwaysShows: Self.scrollersAlwaysShown,
                                                  sinceLastScroll: Double(now) - manualScroll.lastScrollAt,
                                                  lingerSeconds: style.lingerSeconds)
        if reduceMotion || snap || chromeSnapPending {
            indicatorFade.snap(wanted ? 1 : 0)
        } else {
            indicatorFade.set(wanted ? 1 : 0, now: now, duration: wanted ? style.fadeInSeconds : style.fadeOutSeconds)
        }
        chromeSnapPending = false
        let alpha = indicatorFade.value(now)
        let hidden = !layout.enabled || alpha < 0.001
        if indicatorTrack.isHidden != hidden {
            indicatorTrack.isHidden = hidden
            indicatorThumb.isHidden = hidden
        }
        guard layout.enabled else { return }
        if snap || manualScroll.isActive {
            thumbFraction.snap(to: layout.fraction)
        } else {
            thumbFraction.setTarget(layout.fraction)
            thumbFraction.step(dt: dt, .page)
        }
        indicatorTrack.frame = CGRect(x: layout.trackX, y: layout.trackY, width: layout.trackWidth, height: layout.trackHeight)
        indicatorTrack.cornerRadius = CGFloat(layout.trackWidth / 2)
        indicatorTrack.backgroundColor = CGColor(gray: 1, alpha: CGFloat(style.trackAlpha))
        indicatorThumb.frame = CGRect(x: layout.thumbX, y: layout.thumbY(fraction: thumbFraction.value), width: layout.thumbWidth,
                                      height: layout.thumbHeight)
        indicatorThumb.cornerRadius = CGFloat(layout.thumbWidth / 2)
        indicatorThumb.backgroundColor = CGColor(gray: 1, alpha: CGFloat(style.thumbAlpha))
        indicatorTrack.opacity = Float(alpha)
        indicatorThumb.opacity = Float(alpha)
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
                                          top: Double(viewport.height) * params.staticTopContentInset,
                                          footerHeight: Double(footerHeight))
        staticBottom = page.bottom
        staticLineY = page.lineY
        userScrollOffset = CGFloat(StageStaticPage.clampedOffset(Double(userScrollOffset), bottom: page.bottom,
                                                                 viewportHeight: Double(viewport.height),
                                                                 keepFraction: 1 - params.staticBottomContentInset))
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
        // 整页不分远近:末尾小字不吃景深。
        let footerAlpha = Float(params.footerTextAlpha)
        if footer.opacity != footerAlpha { footer.opacity = footerAlpha }
        setFooterBlur(0)
        CATransaction.commit()
    }

    // MARK: - 读屏

    /// 读屏用的一行(AM `SyncedLyricsLineAccessibilityElement` 那一级):行号、原文、屏上画着的读音和译文、此刻在场景里的框
    /// (y 向下)、是不是正在唱、能不能点(整页没有时间轴,点了不跳)。
    struct AccessibilityLine {
        var index: Int
        var text: String
        var secondary: String?
        var frame: CGRect
        var current: Bool
        var pressable: Bool
    }

    /// 正在唱的行(读屏标「选中」用;整页没有时间轴,为空)。
    var activeLines: [Int] { debugActive }

    /// 每一行一个,按行号排。
    func accessibilityLines() -> [AccessibilityLine] {
        let lines = document.lines
        guard !lines.isEmpty, states.count == lines.count else { return [] }
        let active = Set(debugActive)
        var out: [AccessibilityLine] = []
        out.reserveCapacity(lines.count)
        for i in lines.indices {
            let line = lines[i]
            let frame = accessibilityFrame(line: i) ?? .zero
            var secondary: [String] = []
            if params.showTransliteration, let t = line.transliteration?.text, !t.isEmpty { secondary.append(t) }
            if params.showTranslation, let t = line.translation, !t.isEmpty { secondary.append(t) }
            out.append(AccessibilityLine(index: i, text: line.text, secondary: secondary.isEmpty ? nil : secondary.joined(separator: "\n"),
                                         frame: frame, current: !isStatic && active.contains(i), pressable: !isStatic))
        }
        return out
    }

    /// 第 `i` 行此刻在场景里的框(y 向下):建了图层的行用图层的框,没建的按弹簧位置(整页按排出来的行顶)和行高估一个。
    func accessibilityFrame(line i: Int) -> CGRect? {
        guard document.lines.indices.contains(i), states.indices.contains(i) else { return nil }
        if let node = nodes[i] { return node.layer.frame }
        let top = isStatic ? (i < staticLineY.count ? CGFloat(staticLineY[i]) : 0) : CGFloat(states[i].y.value)
        return CGRect(x: columnX, y: top + userScrollOffset, width: columnWidth, height: max(1, states[i].height))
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
            "disclaimer": automaticallyCreatedDisclaimer != nil,
            "selected": frame?.selected ?? [],
            "upcoming": frame.map { f in f.selected.filter { f.lines[$0].role == .selectedUpcoming } } ?? [],
            "opening": frame?.isOpening ?? false,
            "userScroll": manualScroll.isActive,
            "chromeVisible": chromeVisible,
            "scrollIndicator": isScrollIndicatorShown,
        ]
    }
}
