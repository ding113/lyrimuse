import AppKit
import CoreText
import LyrimuseCore
import QuartzCore

/// 灵动岛那一行的舞台(收起时那一行;展开时那一行下面再多放一行下一句)。悬浮歌词呈现的单行版:当前句加一行副行(下一句 /
/// 译文 / 读音),换句时上一句往上挪着淡出、下一句从副行位长到正位,间奏时主位是三颗呼吸的点。行节点、素材、填色、运动、
/// 间奏点、弹簧参数和时机全用悬浮歌词那一套(`StageOverlayScene`),只有「摆在哪」不一样:
///
/// - 槽高固定(灵动岛「高度」),整叠竖直居中;放不下时整叠缩小(弹簧过去)。
/// - 只放一句:两句同时唱时放后开始的那一句。背景人声不展开(槽只有一行高)。
/// - 一句绝不折行:先整句缩小(不小于 `notch.minFitScale`),缩到底还放不下就跟唱横滚(唱到的位置停在可见宽的
///   `notch.scrollAnchor` 处),两端渐隐;译文 / 读音放不下时跟着主句按比例滚,下一句放不下只淡右端。
/// - 彩虹:字当遮罩,底下一层流动的彩虹(`RainbowGradientDriver`,全进程同一相位)。
///
/// 见 14-notch-stage.md。
@MainActor
final class StageNotchScene {
    let root = stageLayer()
    /// 整叠内容:放不下时在这一层上整体缩小,缩放原点在视口中心。彩虹时它是彩虹那一层的遮罩。
    private let content = stageLayer()
    private(set) var params: StageSurfaceParameters
    private(set) var document: StageDocument = .empty
    private(set) var timeline = StageTimeline(document: .empty)
    private var layouts: [StageLineLayouts] = []
    let store = StageAssetStore()
    private var nodes: [Int: StageLineNode] = [:]
    private var states: [Int: SlotState] = [:]
    private var viewport = CGSize(width: 240, height: 26)
    private var scale: CGFloat = 2
    private var fontSize: CGFloat = 13
    private var needsSnap = true
    private var focus: StageFocus?
    /// 这首实际用的那一档副行(选了译文 / 读音、这首一句都没有时按「无译文时」换掉)。
    private(set) var secondary: LyricSecondaryLine = .nextLine
    private var shadows = true
    var reduceMotion = false
    var needsDisplay: (() -> Void)?
    private(set) var lastTimeMs: Double = 0
    private(set) var debugRoles: [String: [Int]] = [:]
    private var fit = StageSpringValue(1)
    private var dots: StageOverlayDotsNode?
    private var dotsState = StageSpringValue(0)
    /// 横滚时两端渐隐(只在有字出界时挂,平时不挂,省一次离屏)。
    private let fadeMask = CAGradientLayer()
    private var appliedFades: (leading: CGFloat, trailing: CGFloat) = (0, 0)
    private var rainbowHost: CALayer?
    private var rainbowGradient: CAGradientLayer?
    private let rainbowDriver = RainbowGradientDriver()
    /// 彩虹上一次按什么装的(宽、高、流不流),变了才重装。
    private var rainbowApplied: (width: CGFloat, height: CGFloat, flowing: Bool)?
    private(set) var debugScroll: Double = 0

    private struct SlotState {
        var y = StageSpringValue(0)
        var scale = StageSpringValue(1)
        var opacity = StageSpringValue(0)
        var secondary = StageSpringValue(0)
        var selection: Double = 0
        /// 主唱这一块往左挪了多少(跟唱横滚)。
        var scroll = StageSpringValue(0)
        var height: CGFloat = 0
        /// 刚出现的行还没摆过位置:第一次直接落到目标,不从 0 滑过来。
        var placed = false
    }

    private enum Role {
        case primary, preview, exiting
    }

    init(params: StageSurfaceParameters) {
        self.params = params
        root.isGeometryFlipped = true
        root.masksToBounds = true
        root.addSublayer(content)
        fadeMask.actions = ["locations": NSNull(), "colors": NSNull(), "frame": NSNull(), "bounds": NSNull(),
                            "position": NSNull()]
        fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        store.onReady = { [weak self] in self?.needsDisplay?() }
        mountRainbow()
    }

    /// 换参数。只改了颜色、透明度、展开时多放的那一行下一句这类每帧现读的项时不重排、不重新栅格化(颜色换了只重建图层,
    /// 素材照用);别的都重排。
    func setParameters(_ p: StageSurfaceParameters) {
        guard p != params else { return }
        var live = p
        live.textColor = params.textColor
        live.glowColor = params.glowColor
        live.selectedUpcomingTextAlpha = params.selectedUpcomingTextAlpha
        live.selectedTextAlpha = params.selectedTextAlpha
        live.deselectedTextAlpha = params.deselectedTextAlpha
        live.notch.expandedPreview = params.notch.expandedPreview
        live.notch.previewAlpha = params.notch.previewAlpha
        live.notch.statusAlpha = params.notch.statusAlpha
        live.notch.scrollAnchor = params.notch.scrollAnchor
        live.notch.edgeFadeWidth = params.notch.edgeFadeWidth
        let rebuilds = live != params
        let recolors = p.textColor != params.textColor || p.glowColor != params.glowColor
        params = p
        mountRainbow()
        if rebuilds {
            rebuild()
        } else if recolors {
            dropLayers()
        }
        needsDisplay?()
    }

    func setDocument(_ doc: StageDocument) {
        document = doc
        timeline = StageTimeline(document: doc, config: params.timeline, groupSide: params.groupSide)
        focus = nil
        rebuild()
    }

    func setViewport(_ size: CGSize, scale: CGFloat) {
        let widthChanged = size.width != viewport.width || scale != self.scale
        let heightChanged = size.height != viewport.height
        viewport = size
        self.scale = scale
        root.frame = CGRect(origin: .zero, size: size)
        content.bounds = CGRect(origin: .zero, size: size)
        content.position = CGPoint(x: size.width / 2, y: size.height / 2)
        rainbowHost?.frame = root.bounds
        if widthChanged {
            rebuild()
        } else if heightChanged {
            needsSnap = true
        }
    }

    var currentFontSize: CGFloat { fontSize }
    /// 状态文档(`FloatingLyricsSource.statusDocument`):`timing == .none` 而且有一行。
    private var isStatusDocument: Bool { document.timing == .none && !document.lines.isEmpty }
    private var lineSyncedSweeps: Bool { store.context?.lineSyncedSweeps ?? true }
    /// 副行、下一句的字号比主行(下一句是下一行整行缩到这么大)。
    private var previewScale: CGFloat { min(1, max(0.3, CGFloat(params.notch.secondaryFontSize) / max(1, fontSize))) }
    /// 主句下面要不要放下一句:副行这首就是下一句,或者展开时多放一行。
    private var showsPreview: Bool { secondary == .nextLine || params.notch.expandedPreview }

    /// 图层全摘(素材留着):换颜色时下一帧按新颜色重建。
    private func dropLayers() {
        for node in nodes.values { node.layer.removeFromSuperlayer() }
        nodes.removeAll()
        dots?.layer.removeFromSuperlayer()
        dots = nil
    }

    private func rebuild() {
        dropLayers()
        states.removeAll()
        fontSize = CGFloat(params.fontSize(columnWidth: Double(viewport.width)))
        secondary = params.notch.resolvedSecondary(for: document)
        shadows = !params.notch.rainbow && params.overlay.shadowTightAlpha > 0
        let fonts = StageFonts.make(size: fontSize, params: params)
        let sweeps = params.lineSyncedFill == "sweep" || (params.lineSyncedFill != "instant" && document.lines.contains { !$0.lineSynced })
        var buildParams = params
        buildParams.showTranslation = secondary == .translation
        buildParams.showTransliteration = secondary == .romanization
        let ctx = StageAssetBuilder.Context(document: document, timeline: timeline, params: buildParams, fonts: fonts,
                                            columnWidth: max(1, viewport.width), scale: scale,
                                            shadows: shadows, lineSyncedSweeps: sweeps)
        store.reset(ctx)
        layouts = document.lines.indices.map { StageNotchLayout.layouts(line: $0, ctx) }
        appliedFades = (-1, -1)
        needsSnap = true
    }

    func isSettled(now: CFTimeInterval) -> Bool {
        store.isIdle && fit.isSettled && dotsState.isSettled
            && states.values.allSatisfy {
                $0.y.isSettled && $0.scale.isSettled && $0.opacity.isSettled && $0.secondary.isSettled && $0.scroll.isSettled
                    && ($0.selection == 0 || $0.selection == 1)
            }
    }

    /// 这一刻放哪一句当主句(两句同时唱时放后开始的那一句)、主句下面放哪一句下一句、间奏点(第几段间奏)。
    private func roles(hl: Double) -> (primary: Int?, preview: Int?, interlude: Int?) {
        let lines = document.lines
        var primary: Int?
        var interlude: Int?
        switch focus {
        case let .line(a)?:
            primary = a
            // 同时在唱、开始得更晚的那一句(对唱、合唱分轨):槽只有一行高,放新开始的那一句。
            if let later = timeline.activeLines(at: hl).filter({ $0 > a && Double(timeline.mainEndMs[$0]) > hl }).last {
                primary = later
            }
        case let .interlude(k)?:
            interlude = k
        case nil:
            break
        }
        let after = primary ?? interlude.map { timeline.interludes[$0].afterLine } ?? -1
        let hasNext = after + 1 < lines.count
        var preview: Int?
        if primary == nil, interlude == nil {
            // 一句都还没开始、也不够格出间奏点:下一句直接放在主位,不亮。
            if hasNext { primary = after + 1 }
            if let p = primary, p + 1 < lines.count, showsPreview { preview = p + 1 }
        } else if hasNext, showsPreview {
            preview = after + 1
        }
        return (primary, preview, interlude)
    }

    func update(timeMs t: Double, dtMs: Double, jumped: Bool, now: CFTimeInterval) {
        lastTimeMs = t
        let lines = document.lines
        guard !lines.isEmpty, layouts.count == lines.count else {
            debugRoles = [:]
            return
        }
        let dt = dtMs / 1000
        let hl = t + params.animationHeadstart
        let scrollTime = hl + timeline.lookAheadMs(at: hl)
        var newFocus = timeline.focus(at: hl, scrollTime: scrollTime)
        if !jumped, !needsSnap, let old = focus, let f = newFocus, f.position(in: timeline) < old.position(in: timeline) {
            newFocus = old
        }
        focus = newFocus
        let (primary, preview, interlude) = roles(hl: hl)
        var roleOf: [Int: Role] = [:]
        if let primary { roleOf[primary] = .primary }
        if let preview { roleOf[preview] = .preview }
        for i in states.keys where roleOf[i] == nil { roleOf[i] = .exiting }
        debugRoles = ["primary": primary.map { [$0] } ?? [], "preview": preview.map { [$0] } ?? [],
                      "interlude": interlude.map { [$0] } ?? [],
                      "exiting": roleOf.filter { $0.value == .exiting }.map(\.key).sorted()]

        let style = params.notch
        let rowSpacing = CGFloat(style.rowSpacing) * fontSize
        let spring = params.lineChangeSpringTimingParametersValues
        let fade = StageSpringParameters.response(0.35, dampingRatio: 1)
        let snapping = needsSnap || reduceMotion
        let previewScale = self.previewScale

        // 1. 每个用到的行:目标透明度、缩放、选中、译文显隐,以及当前高度。
        for (i, role) in roleOf {
            var s = states[i] ?? {
                var fresh = SlotState()
                // 新出现的行:下一句在副行位淡入;直接当主句出现(跳转、第一句、副行不是下一句)时在主位淡入。换句途中出现的
                // 新下一句晚一点(0.15s 按换行倍速)再淡入,等原来那一句让开副行位。
                fresh.scale.snap(to: role == .preview ? Double(previewScale) : 1)
                fresh.opacity.snap(to: 0)
                if role == .preview, !needsSnap, !states.isEmpty {
                    fresh.opacity.setTarget(style.previewAlpha, delay: 0.15 / StageSpringParameters.lineChangeSpeed)
                }
                return fresh
            }()
            let selectionTarget: Double
            switch role {
            case .primary: selectionTarget = 1
            case .exiting: selectionTarget = s.selection
            case .preview: selectionTarget = 0
            }
            let tau = (selectionTarget >= s.selection ? params.selectionInTauMs : params.selectionOutTauMs) / 1000
            s.selection = StageEasing.approach(s.selection, selectionTarget, dt: dt, tau: tau)
            let opacityTarget: Double
            let scaleTarget: Double
            let secondaryTarget: Double
            switch role {
            case .primary:
                // 状态那一句(广告中、暂无歌词…)压暗一点:它不是歌词。
                opacityTarget = isStatusDocument ? style.statusAlpha : 1
                scaleTarget = 1
                secondaryTarget = 1
            case .preview:
                opacityTarget = style.previewAlpha
                scaleTarget = Double(previewScale)
                secondaryTarget = 0
            case .exiting:
                opacityTarget = 0
                scaleTarget = 0.96
                secondaryTarget = s.secondary.target
            }
            if snapping {
                s.opacity.snap(to: opacityTarget)
                s.scale.snap(to: scaleTarget)
                s.secondary.snap(to: secondaryTarget)
                s.selection = selectionTarget
            } else {
                s.opacity.setTarget(opacityTarget)
                s.scale.setTarget(scaleTarget)
                s.secondary.setTarget(secondaryTarget)
                s.opacity.step(dt: dt, fade)
                s.scale.step(dt: dt, spring)
                s.secondary.step(dt: dt, params.showTranslationTransliterationSpringParameters)
            }
            s.height = StageLineMetrics.height(layouts[i], backgroundExpansion: 0, carryHeight: nil, carryExpansion: 0,
                                               secondaryVisibility: s.secondary.value, params: params)
            states[i] = s
        }

        // 2. 间奏点:主位的一行,高度随出现 / 收起展开、收拢(下面的下一句跟着让位)。
        let pose = interlude.map { timeline.interludes[$0].pose(at: hl, params.interlude) } ?? .hidden
        let dotsRowHeight = CGFloat(params.interlude.instrumentalBreakViewHeight) * fontSize
        if snapping {
            dotsState.snap(to: pose.heightFraction)
        } else {
            dotsState.setTarget(pose.heightFraction)
            dotsState.step(dt: dt, fade)
        }
        let dotsHeight = dotsRowHeight * CGFloat(max(0, dotsState.value))

        // 3. 从上往下排:间奏点、主句(连译文 / 读音)、下一句;整叠竖直居中。
        var y: CGFloat = 0
        if dotsHeight > 0.5 { y += dotsHeight + rowSpacing * CGFloat(min(1, dotsState.value)) }
        var slots: [(Int, CGFloat)] = []
        if let primary {
            slots.append((primary, y))
            y += (states[primary]?.height ?? 0) + rowSpacing
        }
        if let preview {
            slots.append((preview, y))
            y += (states[preview]?.height ?? 0) * previewScale + rowSpacing
        }
        let stackHeight = max(0, y - rowSpacing)
        let top = (viewport.height - stackHeight) / 2
        var targets: [Int: Double] = [:]
        for (i, offset) in slots { targets[i] = Double(top + offset) }
        let firstTop = Double(top + (dotsHeight > 0.5 ? dotsHeight + rowSpacing : 0))
        // 换句:上一句往上挪着淡出、下一句长到正位(悬浮歌词的 rise);状态句、跳转直接落。
        for (i, role) in roleOf where role == .exiting {
            targets[i] = firstTop - Double(states[i]?.height ?? 0) * 0.6 - Double(rowSpacing)
        }
        for (i, target) in targets {
            guard var s = states[i] else { continue }
            if !s.placed || snapping {
                s.y.snap(to: target)
                s.placed = true
            } else {
                s.y.setTarget(target)
                s.y.step(dt: dt, spring)
            }
            states[i] = s
        }
        // 整叠放不下(字体上下沿特别高、高度调得很矮):整叠缩小到放得下,弹簧过去。
        let fitTarget = stackHeight > viewport.height && stackHeight > 0 ? max(0.5, Double(viewport.height / stackHeight)) : 1
        if snapping {
            fit.snap(to: fitTarget)
        } else {
            fit.setTarget(fitTarget)
            fit.step(dt: dt, spring)
        }
        needsSnap = false

        // 4. 退场完的行丢掉。
        for (i, role) in roleOf where role == .exiting && (states[i]?.opacity.value ?? 0) < 0.005 {
            states.removeValue(forKey: i)
            roleOf.removeValue(forKey: i)
            if let node = nodes.removeValue(forKey: i) { node.layer.removeFromSuperlayer() }
        }
        let upcoming = preview ?? primary ?? interlude.map { timeline.interludes[$0].afterLine } ?? -1
        store.request(Array(roleOf.keys) + [upcoming + 1, upcoming + 2].filter { lines.indices.contains($0) }, layouts: layouts)

        // 5. 写图层。
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let k = CGFloat(fit.value)
        let fitTransform = k == 1 ? CATransform3DIdentity : CATransform3DMakeScale(k, k, 1)
        if !CATransform3DEqualToTransform(content.transform, fitTransform) { content.transform = fitTransform }
        let color = StageColor.parse(params.textColor)
        let glow = params.glowColor.isEmpty ? color : StageColor.parse(params.glowColor)
        let shadowColor: CGColor? = shadows ? StageColor.shadow(params.overlay.shadowColor, textColor: params.textColor) : nil
        let visible = viewport.width
        let scrollSpring = StageSpringParameters.response(0.35, dampingRatio: 1)
        var leadingFade: CGFloat = 0
        var trailingFade: CGFloat = 0
        let fadeWidth = CGFloat(max(0, style.edgeFadeWidth))
        for (i, role) in roleOf {
            guard var st = states[i] else { continue }
            var node = nodes[i]
            if node == nil, let assets = store.assets(i) {
                let created = StageLineNode(assets, color: color, glowColor: glow, shadowColor: shadowColor, params: params)
                // 锚点 y 一律在底边(`StageLineNode.place` 按它算位置);缩放后顶边的补偿在下面摆位置时做。
                created.layer.anchorPoint = CGPoint(x: anchorX(for: assets), y: 1)
                content.addSublayer(created.layer)
                nodes[i] = created
                node = created
            }
            guard let node else { continue }
            let lineSynced = lines[i].lineSynced && !lineSyncedSweeps
            let input = StageLineFrameInput(
                timeMs: hl, selection: st.selection, backgroundExpansion: 0, carryExpansion: 0, secondaryVisibility: st.secondary.value,
                lineSyncedLit: lineSynced ? StageSweep.lineSyncedLit(at: hl, beginMs: Double(lines[i].beginMs),
                                                                       fadeMs: params.lineSyncedFadeMs) : nil,
                motionEnabled: !reduceMotion && role != .preview)
            node.layoutBlocks(input, params: params)
            // 跟唱横滚:主唱块往左挪,译文 / 读音按主句唱到的比例跟着挪。下一句不滚(还没唱),退场的停在原处。
            let main = node.assets.main.layout
            let mainWidth = main.contentWidth
            let mainMax = max(0, mainWidth - visible)
            if role != .preview {
                let reading = StageNotchFit.readingX(main.pieces.filter { $0.row == 0 }, at: hl, fontSize: main.fontSize)
                if role == .primary {
                    let target = StageNotchFit.scrollOffset(contentWidth: mainWidth, visibleWidth: visible, readingX: reading,
                                                            anchor: style.scrollAnchor, rightToLeft: main.rightToLeft)
                    if snapping {
                        st.scroll.snap(to: Double(target))
                    } else {
                        st.scroll.setTarget(Double(target))
                        st.scroll.step(dt: dt, scrollSpring)
                    }
                    states[i] = st
                    debugScroll = st.scroll.value
                }
                let counts = role == .primary && st.opacity.value > 0.05
                let progress = StageNotchFit.progress(readingX: reading, contentWidth: mainWidth, rightToLeft: main.rightToLeft)
                for paragraph in [node.translation, node.transliteration].compactMap({ $0 }) {
                    let width = paragraph.layer.bounds.width
                    guard width > visible + StageNotchFit.overflowTolerance else { continue }
                    let maxOffset = width - visible
                    let offset = maxOffset * progress
                    paragraph.layer.position = CGPoint(x: -offset, y: paragraph.layer.position.y)
                    if counts {
                        leadingFade = max(leadingFade, min(fadeWidth, offset))
                        trailingFade = max(trailingFade, min(fadeWidth, maxOffset - offset))
                    }
                }
                if counts, mainMax > StageNotchFit.overflowTolerance {
                    let offset = CGFloat(st.scroll.value)
                    leadingFade = max(leadingFade, min(fadeWidth, offset))
                    trailingFade = max(trailingFade, min(fadeWidth, mainMax - offset))
                }
            } else if mainWidth * previewScale > visible + StageNotchFit.overflowTolerance {
                trailingFade = max(trailingFade, fadeWidth)
            }
            let scroll = CGFloat(st.scroll.value)
            if scroll != 0 { node.main.layer.position = CGPoint(x: -scroll, y: node.main.layer.position.y) }
            // 行图层绕底边缩放:往上补 (1 − 缩放) × 行高,缩小的下一句顶边才正好落在它的槽位上。
            let sc = CGFloat(st.scale.value)
            node.place(x: 0, y: CGFloat(st.y.value) - (1 - sc) * node.height, scale: sc, opacity: st.opacity.value, blur: 0)
            node.update(input, params: params)
        }
        // 间奏点:一组点放在主位那一行里,跟后面那一句同侧。
        if interlude != nil || (dots != nil && dotsState.value > 0.001) {
            let node = dots ?? {
                let n = StageOverlayDotsNode(fontSize: fontSize, params: params.interlude, color: color,
                                             shadowColor: shadowColor ?? CGColor(gray: 0, alpha: 1), strength: shadows ? 0.6 : 0)
                content.addSublayer(n.layer)
                dots = n
                return n
            }()
            let side: StageSide = interlude.map { timeline.interludeSide($0) } ?? .start
            let align: StageAlignment = timeline.isDuet ? (side == .end ? .end : .start) : params.lineTextAlignment
            let dotsX: CGFloat
            switch align {
            case .start: dotsX = 0
            case .center: dotsX = (visible - node.width) / 2
            case .end: dotsX = visible - node.width
            }
            node.apply(interlude == nil ? .hidden : pose, x: dotsX, y: top, rowHeight: dotsHeight)
            if interlude == nil, dotsState.value <= 0.001 {
                node.layer.removeFromSuperlayer()
                dots = nil
            }
        }
        applyFades(leading: leadingFade, trailing: trailingFade)
        applyRainbowFlow()
        CATransaction.commit()
    }

    /// 缩放的锚:跟这一行排版时的对齐走 —— 居中排的从中点缩,贴左 / 贴右(对唱分边、从右往左的文字)的从那一侧缩,下一句
    /// 长到正位时那一侧的字边不动。放不下要滚的从左缩。
    private func anchorX(for assets: StageLineAssets) -> CGFloat {
        if let row = assets.main.layout.rows.first, row.width > assets.width + StageNotchFit.overflowTolerance { return 0 }
        guard let ctx = store.context else { return 0 }
        var align = StageNotchLayout.alignment(ctx, side: assets.side)
        if assets.main.layout.rightToLeft { align = StageNotchLayout.mirrored(align) }
        switch align {
        case .start: return 0
        case .center: return 0.5
        case .end: return 1
        }
    }

    // MARK: - 两端渐隐

    /// 有字出界时挂一层横向渐变遮罩:左端淡出 `leading`、右端淡出 `trailing` 那么宽(滚出去多远淡多宽,到头的那一端不淡);
    /// 都是 0 时摘掉遮罩。
    private func applyFades(leading: CGFloat, trailing: CGFloat) {
        let w = viewport.width
        let l = (leading * 2).rounded() / 2, t = (trailing * 2).rounded() / 2
        guard l != appliedFades.leading || t != appliedFades.trailing else { return }
        appliedFades = (l, t)
        guard w > 0, l > 0.25 || t > 0.25 else {
            if root.mask != nil { root.mask = nil }
            return
        }
        fadeMask.frame = CGRect(origin: .zero, size: viewport)
        let clear = CGColor(gray: 0, alpha: 0), solid = CGColor(gray: 0, alpha: 1)
        fadeMask.colors = [l > 0.25 ? clear : solid, solid, solid, t > 0.25 ? clear : solid]
        fadeMask.locations = [0, NSNumber(value: Double(min(0.5, l / w))), NSNumber(value: Double(max(0.5, 1 - t / w))), 1]
        if root.mask !== fadeMask { root.mask = fadeMask }
    }

    // MARK: - 彩虹

    /// 彩虹开着:内容层从根图层上摘下来,当彩虹那一层的遮罩;关着:挂回根图层。
    private func mountRainbow() {
        let on = params.notch.rainbow
        if on, rainbowHost == nil {
            let host = stageLayer()
            host.frame = root.bounds
            let gradient = CAGradientLayer()
            gradient.actions = ["position": NSNull(), "bounds": NSNull(), "colors": NSNull(), "locations": NSNull(),
                                "anchorPoint": NSNull()]
            host.addSublayer(gradient)
            content.removeFromSuperlayer()
            host.mask = content
            root.addSublayer(host)
            rainbowHost = host
            rainbowGradient = gradient
            rainbowApplied = nil
        } else if !on, let host = rainbowHost {
            host.mask = nil
            host.removeFromSuperlayer()
            root.addSublayer(content)
            rainbowHost = nil
            rainbowGradient = nil
            rainbowApplied = nil
        }
    }

    /// 彩虹的流动:一圈 = 可见宽(`RainbowLyrics.cycleWidth`),播放时流,停着停在此刻的全局相位(宿主停表时也就不再改)。
    private func applyRainbowFlow() {
        guard let gradient = rainbowGradient else { return }
        let w = viewport.width, h = viewport.height
        let flowing = rainbowFlowing
        if let applied = rainbowApplied, applied.width == w, applied.height == h, applied.flowing == flowing { return }
        rainbowApplied = (w, h, flowing)
        let period = CGFloat(RainbowLyrics.cycleWidth(textWidth: Double(w), viewWidth: Double(w)))
        rainbowDriver.apply(to: [gradient], period: period, width: w, height: h, flowing: flowing)
    }

    /// 彩虹流不流:宿主按播放状态叫 `setRainbowFlowing`(停着、看不见时不流)。
    private var rainbowFlowing = false

    func setRainbowFlowing(_ flowing: Bool) {
        guard flowing != rainbowFlowing else { return }
        rainbowFlowing = flowing
        needsDisplay?()
    }

    var debugState: [String: Any] {
        [
            "timeMs": Int(lastTimeMs), "lines": document.lines.count, "roles": debugRoles, "fontSize": Double(fontSize),
            "fit": fit.value, "focus": focus.map { "\($0)" } ?? "none", "secondary": secondary.rawValue,
            "preview": showsPreview, "scroll": debugScroll, "fades": [Double(appliedFades.leading), Double(appliedFades.trailing)],
            "rainbow": params.notch.rainbow, "shadows": shadows, "viewport": [Double(viewport.width), Double(viewport.height)],
        ]
    }
}

/// 一行式的排版:一句绝不折行。主唱、译文、音译各自按一行排(不限宽),放不下先整句缩小(不小于 `notch.minFitScale`),
/// 缩完放得下就按对齐摆进可见宽;还放不下就贴左、块宽 = 字宽,交给场景跟唱横滚。背景人声不排(这一格只有一行高)。
enum StageNotchLayout {
    /// 「不限宽」:排一行用的宽,比任何一句都宽。
    static let unbounded: CGFloat = 100_000

    static func layouts(line index: Int, _ ctx: StageAssetBuilder.Context) -> StageLineLayouts {
        let line = ctx.document.lines[index]
        let side = ctx.timeline.sides.indices.contains(index) ? ctx.timeline.sides[index] : .start
        let visible = max(1, ctx.columnWidth)
        let align = alignment(ctx, side: side)
        let japanese = ctx.document.isJapanese
        let base = CTFontGetSize(ctx.fonts.main)
        let minScale = ctx.params.notch.minFitScale
        func language(_ text: String, translation: Bool) -> String? {
            LyricTypesetting.language(for: text, translation: translation, japaneseSong: japanese, traditionalChinese: false)
        }
        func fonts(_ s: CGFloat) -> StageFonts { s >= 1 ? ctx.fonts : StageFonts.make(size: base * s, params: ctx.params) }

        // 主唱:先按原字号排一行,放不下再按比例缩一次重排。
        let mainText = line.text
        let options = ctx.params.layoutOptions(alignment: .start, background: false,
                                               lineSynced: line.lineSynced)
        func vocal(_ f: StageFonts) -> StageVocalLayout {
            let style = f.style(f.main, language: language(mainText, translation: false), params: ctx.params)
            return StageLayoutEngine.layoutVocal(line.main, style: style, maxWidth: unbounded, options: options)
        }
        var mainFonts = ctx.fonts
        var main = vocal(mainFonts)
        let mainScale = StageNotchFit.scale(contentWidth: main.contentWidth, available: visible, minScale: minScale)
        if mainScale < 1 {
            mainFonts = fonts(mainScale)
            main = vocal(mainFonts)
        }
        place(&main, visible: visible, alignment: align)

        // 译文 / 音译:各自一行,放不下各自缩。
        func paragraph(_ text: String?, translation: Bool) -> StageParagraphLayout? {
            guard let text, StageNotchStyle.hasText(text, besides: mainText) else { return nil }
            func lay(_ f: StageFonts) -> StageParagraphLayout? {
                let font = translation ? f.translation : f.transliteration
                let style = f.style(font, language: translation ? language(text, translation: true) : nil, params: ctx.params)
                return StageLayoutEngine.layoutParagraph(text, style: style, maxWidth: unbounded, alignment: .start)
            }
            guard var p = lay(ctx.fonts) else { return nil }
            let s = StageNotchFit.scale(contentWidth: p.rows.map(\.width).max() ?? 0, available: visible, minScale: minScale)
            if s < 1, let smaller = lay(fonts(s)) { p = smaller }
            place(&p, visible: visible, alignment: align)
            return p
        }
        let transliteration = ctx.params.showTransliteration ? paragraph(line.transliteration?.text, translation: false) : nil
        let translation = ctx.params.showTranslation ? paragraph(line.translation, translation: true) : nil
        return StageLineLayouts(main: main, background: nil, transliteration: transliteration, translation: translation,
                                side: side, backgroundPlacement: StageDuet.backgroundPlacement(line), width: visible,
                                fontSize: CTFontGetSize(mainFonts.main), lineSynced: line.lineSynced)
    }

    /// 这一行按什么对齐:对唱(数据源留着演唱者,「对齐方式 · 自动」)时起始侧靠左、结束侧靠右;否则按设置。
    static func alignment(_ ctx: StageAssetBuilder.Context, side: StageSide) -> StageAlignment {
        if ctx.timeline.isDuet { return side == .end ? .end : .start }
        return ctx.params.lineTextAlignment
    }

    /// 放得下:按对齐摆进可见宽(从右往左的文字起始侧在右);放不下:贴左,块宽 = 字宽。
    static func place(_ layout: inout StageVocalLayout, visible: CGFloat, alignment: StageAlignment) {
        let width = layout.contentWidth
        let fits = width <= visible + StageNotchFit.overflowTolerance
        let resolved = layout.rightToLeft ? mirrored(alignment) : alignment
        for r in layout.rows.indices {
            layout.rows[r].x = fits ? x(for: layout.rows[r].width, visible: visible, alignment: resolved) : 0
        }
        layout.width = fits ? visible : width
    }

    static func place(_ layout: inout StageParagraphLayout, visible: CGFloat, alignment: StageAlignment) {
        let width = layout.rows.map(\.width).max() ?? 0
        let fits = width <= visible + StageNotchFit.overflowTolerance
        let rtl = StageScript.isRightToLeftParagraph(layout.rows.first?.text ?? "")
        let resolved = rtl ? mirrored(alignment) : alignment
        for r in layout.rows.indices {
            layout.rows[r].x = fits ? x(for: layout.rows[r].width, visible: visible, alignment: resolved) : 0
        }
        layout.width = fits ? visible : width
    }

    private static func x(for width: CGFloat, visible: CGFloat, alignment: StageAlignment) -> CGFloat {
        switch alignment {
        case .start: return 0
        case .center: return max(0, (visible - width) / 2)
        case .end: return max(0, visible - width)
        }
    }

    static func mirrored(_ a: StageAlignment) -> StageAlignment {
        switch a {
        case .start: return .end
        case .end: return .start
        case .center: return .center
        }
    }
}
