import AppKit
import LyrimuseCore
import QuartzCore

/// 悬浮窗的内容贴着面板哪条边排。面板高度固定(`StageOverlayStyle.capacityEm`),换句、长句都不改窗口;放在屏幕下半时
/// 内容底边贴着面板底边往上长,放在上半时顶边贴着面板顶边往下长,用户摆的那条边始终不动。
enum StageOverlayAnchor: String {
    case bottom, top
}

/// 悬浮窗的舞台:当前句(重叠演唱时最多两句),它的音译、译文,再加下一句预览;间奏、前奏时主位是三颗呼吸的点。没有卡片,
/// 每个字形下面垫两层糊开的剪影(弥散阴影),在任何桌面上都看得清。跟窗口共用同一套行图层、填色、运动。
///
/// 换句:上一句往上挪、淡出;原来的下一句预览从小号长到正位;新的下一句在预览位淡入。都是弹簧,目标随时可换。
/// 平时看不到下一句的歌提前换句(`timelineConfig`):新的一句从下面顶上来、开唱前到位,还没唱完的上一句让到它上方,译文先收,
/// 填色照走,唱完在原处淡出。
/// 一叠内容比面板还高时整叠缩小(弹簧过去,不跳);一句太长先在排版时整句缩小(`StageAssetBuilder.layouts`)。
@MainActor
final class StageOverlayScene {
    let root = stageLayer()
    /// 整叠内容:放不下时在这一层上整体缩小,缩放原点在锚定的那条边的中点。
    private let content = stageLayer()
    private(set) var params: StageSurfaceParameters
    private(set) var document: StageDocument = .empty
    private(set) var timeline = StageTimeline(document: .empty)
    private var layouts: [StageLineLayouts] = []
    let store = StageAssetStore()
    private var nodes: [Int: StageLineNode] = [:]
    private var states: [Int: SlotState] = [:]
    private var viewport = CGSize(width: 900, height: 200)
    private var scale: CGFloat = 2
    private var fontSize: CGFloat = 30
    private var needsSnap = true
    private var focus: StageFocus?
    /// 上一帧的时间线状态(换句时机跟窗口同一套,17-am-parity-timing.md):连续播放时不往回走。
    private var timelineFrame: StageFrame?
    var reduceMotion = false {
        didSet { if oldValue != reduceMotion { refreshTimeline(from: timelineConfig(params, reduceMotion: oldValue)) } }
    }
    /// 测可读性时画字的剪影用:间奏点照样占位,但不画。
    var hidesInterludeDots = false
    /// 内容贴哪条边(面板摆在屏幕上半还是下半,控制器定)。
    var anchor: StageOverlayAnchor = .bottom {
        didSet {
            guard oldValue != anchor else { return }
            needsSnap = true
            needsDisplay?()
        }
    }
    /// 「随背景自动调整」:背后那块屏幕的亮度网格(只在内存里,取样器送来、停止取样时丢掉)、最近几句字占过的地方、
    /// 算出来的读数,和把读数变成阴影倍数之后的平滑(滞回 + 缓动)。倍数再乘设置里「阴影」那一档。
    private var adaptive = StageAdaptiveShadowFilter()
    private var backdropGrid: StageBackdropGrid?
    private var inkZone = StageBackdropInkZone()
    private var zoneDirty = false
    private var lastZoneRecompute: CFTimeInterval = 0
    private(set) var backdropReading: StageReadability.BackdropReading?
    /// 读数是不是调试入口喂的(`debug/overlay-backdrop`),不是从网格算的。
    private var readingIsFake = false
    /// 读数 → 倍数的策略(可读性台调参时换;平时就是标定好的那一份)。
    var adaptivePolicy: StageReadability.AdaptivePolicy = .standard
    private var appliedShadowScale = (tight: 1.0, wide: 1.0)
    /// 内容(不缩放时)需要的高度:离屏渲染按它定画布高。
    private(set) var preferredHeight: CGFloat = 0
    /// 这一帧主句、预览、间奏点占的框(根图层坐标,左上原点、y 向下):解锁时按它判断指针压没压在字上。
    private(set) var contentBounds: CGRect = .null
    var needsDisplay: (() -> Void)?
    private(set) var lastTimeMs: Double = 0
    private(set) var debugRoles: [String: [Int]] = [:]
    private var fit = StageSpringValue(1)
    private var dots: StageOverlayDotsNode?
    private var dotsState = StageSpringValue(0)
    private var hint: (node: StageParagraphNode, until: CFTimeInterval, text: String)?
    private var hintOpacity = StageSpringValue(0)

    private struct SlotState {
        var y = StageSpringValue(0)
        var scale = StageSpringValue(1)
        var opacity = StageSpringValue(0)
        var selection: Double = 0
        var background = StageTween(0)
        var carry = StageTween(0)
        var secondary = StageSpringValue(0)
        var height: CGFloat = 0
        /// 刚出现的行还没摆过位置:第一次直接落到目标,不从 0 滑过来。
        var placed = false
        /// 让到主位上方过(`Role.lingering`):唱完在原处淡出,不再按退场那一下挪。
        var lingered = false
    }

    private enum Role {
        case primary, preview, exiting
        /// 提前换句时让到主位上方、还没唱完的上一句。
        case lingering
    }

    init(params: StageSurfaceParameters) {
        self.params = params
        root.isGeometryFlipped = true
        root.addSublayer(content)
        store.onReady = { [weak self] in self?.needsDisplay?() }
    }

    /// 换参数。只改了透明度、阴影强度、行距、下一句大小这类每帧现读的项时不重建(拖滑杆时不闪、不重新栅格化);别的都重建。
    /// 面板高度(`capacityEm`)只影响面板多大,面板换了尺寸会走 `setViewport`,这里也不用重建。
    func setParameters(_ p: StageSurfaceParameters) {
        guard p != params else { return }
        var liveOnly = p
        liveOnly.overlay.shadowStrength = params.overlay.shadowStrength
        liveOnly.overlay.adaptiveShadow = params.overlay.adaptiveShadow
        liveOnly.overlay.nextLineAlpha = params.overlay.nextLineAlpha
        liveOnly.overlay.rowSpacing = params.overlay.rowSpacing
        liveOnly.overlay.nextLinePreview = params.overlay.nextLinePreview
        liveOnly.overlay.nextLineScale = params.overlay.nextLineScale
        liveOnly.overlay.capacityEm = params.overlay.capacityEm
        liveOnly.selectedUpcomingTextAlpha = params.selectedUpcomingTextAlpha
        liveOnly.selectedTextAlpha = params.selectedTextAlpha
        liveOnly.deselectedTextAlpha = params.deselectedTextAlpha
        let rebuilds = liveOnly != params
        let adaptiveTurnedOff = params.overlay.adaptiveShadow && !p.overlay.adaptiveShadow
        let presetChanged = params.overlay.shadowStrength != p.overlay.shadowStrength
        let oldConfig = timelineConfig(params, reduceMotion: reduceMotion)
        let groupSideChanged = p.groupSide != params.groupSide
        params = p
        refreshTimeline(from: groupSideChanged ? nil : oldConfig)
        if adaptiveTurnedOff { releaseBackdrop(neutral: true) }
        // 换了「阴影」那一档:柔和的底线跟着变,按留着的网格(或假读数)重算一次。
        if presetChanged, p.overlay.adaptiveShadow, let reading = backdropReading {
            if backdropGrid != nil { recomputeReading(now: CACurrentMediaTime(), snap: false) } else { ingest(reading, now: CACurrentMediaTime(), snap: false) }
        }
        if rebuilds {
            rebuild()
        } else {
            applyShadowScale(force: true)
        }
        needsDisplay?()
    }

    // MARK: - 随背景自动调整

    /// 取样器送来一张背后的亮度网格(跟面板一样大的那一块,左上原点)。按最近几句字占过的地方算读数,交给平滑。
    /// `snap` = 直接落到算出的倍数(离屏单帧渲染、可读性台)。
    func setBackdropGrid(_ grid: StageBackdropGrid?, now: CFTimeInterval = CACurrentMediaTime(), snap: Bool = false) {
        guard params.overlay.adaptiveShadow, let grid else {
            backdropGrid = nil
            return
        }
        backdropGrid = grid
        readingIsFake = false
        recomputeReading(now: now, snap: snap)
        needsDisplay?()
    }

    /// 直接给一个读数(调试入口的假读数;nil = 撤掉,回到固定强度)。不经过网格。
    func applyBackdropReading(_ reading: StageReadability.BackdropReading?, now: CFTimeInterval = CACurrentMediaTime(),
                              snap: Bool = false) {
        backdropGrid = nil
        guard let reading else {
            releaseBackdrop(neutral: true)
            return
        }
        readingIsFake = true
        backdropReading = reading
        ingest(reading, now: now, snap: snap)
        needsDisplay?()
    }

    /// 停止取样:网格一律丢掉;`neutral` 时缓回固定强度,不然留着最后定下的强度(换歌、暂停藏起来很快会回来)。
    func releaseBackdrop(neutral: Bool, now: CFTimeInterval = CACurrentMediaTime()) {
        backdropGrid = nil
        if neutral {
            backdropReading = nil
            readingIsFake = false
            adaptive.release(now: now)
        }
        needsDisplay?()
    }

    /// 新建的场景接着上一扇悬浮窗的强度(同一块屏、同一个位置刚藏起来又出来时),不从固定强度再缓一遍。
    func seedAdaptive(_ shadow: StageReadability.AdaptiveShadow) {
        guard params.overlay.adaptiveShadow else { return }
        adaptive.snap(to: shadow)
        applyShadowScale(force: true)
    }

    /// 此刻平滑后的倍数(还没乘「阴影」那一档),控制器记下来给下一扇窗接着用。
    var adaptiveCurrent: StageReadability.AdaptiveShadow {
        let c = adaptive.current
        return StageReadability.AdaptiveShadow(tightAlphaScale: c.tight, wideAlphaScale: c.wide)
    }

    /// 读数区:最近几句字占过的框,四周放出大范围那层阴影的宽(约半个字),换成网格的归一化坐标。还没排过字时取锚定的
    /// 那条边上一条 3 个字高、12 个字宽的带子。
    private func readingZone(now: CFTimeInterval) -> CGRect? {
        guard viewport.width > 0, viewport.height > 0 else { return nil }
        var rect: CGRect
        if let zone = inkZone.zone(now: now) {
            rect = zone
        } else {
            let w = min(viewport.width, fontSize * 12), h = min(viewport.height, fontSize * 3)
            let y = anchor == .bottom ? viewport.height - padding - h : padding + topHeadroom
            rect = CGRect(x: (viewport.width - w) / 2, y: y, width: w, height: h)
        }
        rect = rect.insetBy(dx: -fontSize * 0.6, dy: -fontSize * 0.6)
            .intersection(CGRect(origin: .zero, size: viewport))
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return nil }
        return CGRect(x: rect.minX / viewport.width, y: rect.minY / viewport.height, width: rect.width / viewport.width,
                      height: rect.height / viewport.height)
    }

    private func recomputeReading(now: CFTimeInterval, snap: Bool) {
        guard let grid = backdropGrid, let reading = grid.reading(in: readingZone(now: now)) else { return }
        lastZoneRecompute = now
        zoneDirty = false
        backdropReading = reading
        ingest(reading, now: now, snap: snap)
    }

    private func ingest(_ reading: StageReadability.BackdropReading, now: CFTimeInterval, snap: Bool) {
        let shadow = StageReadability.adaptiveShadow(for: reading, preset: params.overlay.shadowStrength, allowsDarkText: false,
                                                     policy: adaptivePolicy)
        if snap {
            adaptive.snap(to: shadow)
            applyShadowScale(force: true)
        } else {
            adaptive.ingest(shadow, now: now)
        }
    }

    /// 每帧:记下字占的框(换了地方、读数区变了就按留着的网格重算,最多 4 次每秒),倍数往目标走一步。
    private func stepAdaptive(dt: Double, now: CFTimeInterval) {
        if params.overlay.adaptiveShadow, !readingIsFake {
            if !contentBounds.isNull, inkZone.note(contentBounds, now: now) { zoneDirty = true }
            if zoneDirty, backdropGrid != nil, now - lastZoneRecompute >= 0.25 { recomputeReading(now: now, snap: false) }
        }
        adaptive.step(dt: dt, now: now)
    }

    private var shadowScale: (tight: Double, wide: Double) {
        let k = max(0, params.overlay.shadowStrength)
        let c = adaptive.current
        return (c.tight * k, c.wide * k)
    }

    private func applyShadowScale(force: Bool) {
        let s = shadowScale
        guard force || s != appliedShadowScale else { return }
        appliedShadowScale = s
        for node in nodes.values { node.setShadowScale(tight: s.tight, wide: s.wide) }
        hint?.node.setShadowScale(tight: s.tight, wide: s.wide)
        dots?.setShadowStrength(s.tight)
    }

    func setDocument(_ doc: StageDocument) {
        document = doc
        focus = nil
        refreshTimeline(from: nil)
        rebuild()
    }

    /// 时间线的规则:平时看不到下一句的歌提前换句(`lineChangeLeadMs`)。看得到下一句时不用提前;「淡入淡出」的换句和减弱动态效果时
    /// 上一句没法平滑地让到上方,也不提前,免得它没唱完就收。
    private func timelineConfig(_ p: StageSurfaceParameters, reduceMotion: Bool) -> StageTimelineConfig {
        var config = p.timeline
        if reduceMotion || p.overlay.lineChange == "fade"
            || p.overlay.previewsNextLine(in: document, showTranslation: p.showTranslation) {
            config.lineChangeLeadMs = 0
        }
        return config
    }

    /// 时间线的规则变了(或者换了文档,`old` 为 nil):按新规则重建,状态从头算。
    private func refreshTimeline(from old: StageTimelineConfig?) {
        let config = timelineConfig(params, reduceMotion: reduceMotion)
        guard config != old else { return }
        timeline = StageTimeline(document: document, config: config, groupSide: params.groupSide)
        timelineFrame = nil
    }

    func setViewport(_ size: CGSize, scale: CGFloat) {
        let widthChanged = size.width != viewport.width || scale != self.scale
        let heightChanged = size.height != viewport.height
        viewport = size
        self.scale = scale
        root.frame = CGRect(origin: .zero, size: size)
        content.bounds = CGRect(origin: .zero, size: size)
        content.position = CGPoint(x: size.width / 2, y: size.height / 2)
        if widthChanged {
            rebuild()
        } else if heightChanged {
            needsSnap = true
        }
    }

    /// 四周给阴影留的边(点)。
    var padding: CGFloat { CGFloat(params.overlay.padding) * fontSize }
    /// 贴顶排时顶上多留的一截:上一句往上退场的那段路,不让它撞到面板顶边被切掉。
    var topHeadroom: CGFloat { fontSize * 1.1 }
    /// 栏宽 = 面板宽减两边阴影留白。
    private var columnWidth: CGFloat { max(120, viewport.width - 2 * padding) }
    var currentFontSize: CGFloat { fontSize }

    private func rebuild() {
        for node in nodes.values { node.layer.removeFromSuperlayer() }
        nodes.removeAll()
        states.removeAll()
        dots?.layer.removeFromSuperlayer()
        dots = nil
        fontSize = CGFloat(params.fontSize(columnWidth: Double(viewport.width)))
        let fonts = StageFonts.make(size: fontSize, params: params)
        let sweeps = params.lineSyncedFill == "sweep" || (params.lineSyncedFill != "instant" && document.lines.contains { !$0.lineSynced })
        // 悬浮窗的第三行(音译)另有一个开关。
        var buildParams = params
        buildParams.showTransliteration = params.showTransliteration && params.overlay.showTransliterationRow
        let ctx = StageAssetBuilder.Context(document: document, timeline: timeline, params: buildParams, fonts: fonts,
                                            columnWidth: columnWidth, scale: scale,
                                            shadows: true, lineSyncedSweeps: sweeps)
        store.reset(ctx)
        layouts = document.lines.indices.map { StageAssetBuilder.layouts(line: $0, ctx) }
        if let text = hint?.text, let until = hint?.until {
            hint?.node.layer.removeFromSuperlayer()
            hint = nil
            showHint(text, until: until)
        }
        appliedShadowScale = (1, 1)
        needsSnap = true
    }

    private var lineSyncedSweeps: Bool { store.context?.lineSyncedSweeps ?? true }
    /// 状态文档(`FloatingLyricsSource.statusDocument`):`timing == .none` 而且有一行。
    private var isStatusDocument: Bool { document.timing == .none && !document.lines.isEmpty }

    func isSettled(now: CFTimeInterval) -> Bool {
        store.isIdle && fit.isSettled && dotsState.isSettled && hintOpacity.isSettled && (hint == nil || now >= hint!.until)
            && adaptive.isSettled
            && states.values.allSatisfy {
                $0.y.isSettled && $0.scale.isSettled && $0.opacity.isSettled && $0.secondary.isSettled && $0.background.isSettled(now)
                    && ($0.selection == 0 || $0.selection == 1)
            }
    }

    /// 这一刻放哪几句:主句(对唱、合唱分轨同时在唱时最多两句)、让到上方还没唱完的上一句、下一句预览、间奏点(第几段间奏)。
    private func roles(hl: Double) -> (primary: [Int], lingering: Int?, preview: Int?, interlude: Int?) {
        let lines = document.lines
        let style = params.overlay
        var primary: [Int] = []
        var lingering: Int?
        var interlude: Int?
        switch focus {
        case let .line(a)?:
            // 「还在唱」算背景人声:主唱唱完、背景人声还在唱的那一句留着,背景人声唱完才收(原版:一行的结束含背景人声)。
            (primary, lingering) = timeline.overlayLines(at: hl, focus: a)
        case let .interlude(k)?:
            interlude = k
        case nil:
            break
        }
        let after: Int
        if let last = primary.max() {
            after = last
        } else if let k = interlude {
            after = timeline.interludes[k].afterLine
        } else {
            after = -1
        }
        let hasNext = after + 1 < lines.count
        var preview: Int?
        if primary.isEmpty {
            if interlude != nil, style.interludeDots {
                // 间奏、前奏:主位画点,下一句按预览的样子排在下面(预览关着就只有点)。
                if hasNext, style.nextLinePreview != "off" { preview = after + 1 }
            } else {
                interlude = nil
                // 下一句直接放在主位,不亮。
                if hasNext { primary = [after + 1] }
            }
        } else {
            let hasTranslation = params.showTranslation && primary.contains { !(lines[$0].translation ?? "").isEmpty }
            let wants: Bool
            switch style.nextLinePreview {
            case "always": wants = true
            case "off": wants = false
            default: wants = !hasTranslation
            }
            if wants, hasNext { preview = after + 1 }
        }
        return (primary, lingering, preview, interlude)
    }

    func update(timeMs t: Double, dtMs: Double, jumped: Bool, now: CFTimeInterval) {
        lastTimeMs = t
        let lines = document.lines
        guard !lines.isEmpty, layouts.count == lines.count else {
            preferredHeight = 0
            contentBounds = .null
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            stepAdaptive(dt: dtMs / 1000, now: now)
            applyShadowScale(force: false)
            updateHint(now: now, dt: dtMs / 1000, stackTop: viewport.height - padding, stackBottom: viewport.height - padding)
            CATransaction.commit()
            return
        }
        let dt = dtMs / 1000
        // 换句时机跟窗口共用时间线(审计第 49 条):逐字歌词上一句唱完(和下一句行首取早)就换,下一句先以已选中未开唱的样子
        // 占主位;间奏点在上一句唱完后 1.2 s 出现、下一句前 0.8 s 收起。连续播放时状态不往回走,扫线也按同一个时刻画。
        let current = timeline.frame(at: t + params.animationHeadstart, previous: needsSnap ? nil : timelineFrame, jumped: jumped)
        timelineFrame = current
        let hl = current.timeMs
        let newFocus = current.focus
        focus = newFocus
        let (primary, lingering, preview, interlude) = roles(hl: hl)
        var roleOf: [Int: Role] = [:]
        for i in primary { roleOf[i] = .primary }
        if let lingering { roleOf[lingering] = .lingering }
        if let preview { roleOf[preview] = .preview }
        for i in states.keys where roleOf[i] == nil { roleOf[i] = .exiting }
        debugRoles = ["primary": primary, "lingering": lingering.map { [$0] } ?? [], "preview": preview.map { [$0] } ?? [],
                      "interlude": interlude.map { [$0] } ?? [],
                      "exiting": roleOf.filter { $0.value == .exiting }.map(\.key).sorted()]

        let style = params.overlay
        let rowSpacing = CGFloat(style.rowSpacing) * fontSize
        let spring = params.lineChangeSpringTimingParametersValues
        let fade = StageSpringParameters.response(0.35, dampingRatio: 1)
        // 让位的上一句收译文要快:新的一句马上要占那块地方。
        let lingerSecondaryFade = StageSpringParameters.response(0.16, dampingRatio: 1)
        let snapping = needsSnap || reduceMotion
        // 1. 每个用到的行:目标透明度、缩放、选中、译文显隐,以及当前高度。
        for (i, role) in roleOf {
            var s = states[i] ?? {
                var fresh = SlotState()
                // 新出现的行:预览位淡入;直接当主句出现(跳转、第一句)时在主位淡入。换句途中出现的新预览晚一点(0.15s 按换行倍速)再淡入,
                // 等原来的预览让开预览位。
                fresh.scale.snap(to: role == .preview ? style.nextLineScale : 1)
                fresh.opacity.snap(to: 0)
                if role == .preview, !needsSnap, !states.isEmpty {
                    fresh.opacity.setTarget(style.nextLineAlpha, delay: 0.15 / StageSpringParameters.lineChangeSpeed)
                }
                return fresh
            }()
            // 主句一律按扫线画(还没开唱就是整句未唱的样子);退场的句子保持原样淡出;预览按不选中画、整体透明度压低。
            let selectionTarget: Double
            switch role {
            case .primary, .lingering: selectionTarget = 1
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
                // 状态那一句(广告中、暂无歌词…,`FloatingLyricsSource`)压暗一点:它不是歌词。
                opacityTarget = isStatusDocument ? 0.72 : 1
                scaleTarget = 1
                secondaryTarget = 1
            case .lingering:
                // 让位的上一句:主句照样亮着唱完;译文、读音先收,那块地方让给新的一句。
                opacityTarget = 1
                scaleTarget = 1
                secondaryTarget = 0
                s.lingered = true
            case .preview:
                opacityTarget = style.nextLineAlpha
                scaleTarget = style.nextLineScale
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
                s.secondary.step(dt: dt, role == .lingering ? lingerSecondaryFade : params.showTranslationTransliterationSpringParameters)
            }
            if role == .primary { s.lingered = false }
            let sings = role == .primary || role == .lingering
            let bgOn = sings && timeline.backgroundExpanded(line: i, in: current)
            let carryOn = sings && timeline.incomingCarry(line: i, t: hl) != nil
            if snapping {
                s.background.snap(bgOn ? 1 : 0)
                s.carry.snap(carryOn ? 1 : 0)
            } else {
                s.background.set(bgOn ? 1 : 0, now: now,
                                 duration: (bgOn ? params.backgroundVocalsExpandMs : params.backgroundVocalsCollapseMs) / 1000)
                s.carry.set(carryOn ? 1 : 0, now: now,
                            duration: (carryOn ? params.backgroundVocalsExpandMs : params.backgroundVocalsCollapseMs) / 1000)
            }
            let carryHeight: CGFloat? = i > 0 && timeline.carries[i - 1] != nil ? layouts[i - 1].background?.height : nil
            s.height = StageLineMetrics.height(layouts[i], backgroundExpansion: s.background.value(now), carryHeight: carryHeight,
                                               carryExpansion: s.carry.value(now), secondaryVisibility: s.secondary.value,
                                               params: params)
            states[i] = s
        }

        // 2. 间奏点:主位的一行,高度随出现 / 收起展开、收拢(下面的预览跟着让位)。
        let pose = interlude.map { timeline.interludes[$0].pose(at: hl, params.interlude) } ?? .hidden
        let dotsRowHeight = CGFloat(params.interlude.instrumentalBreakViewHeight) * fontSize
        if snapping {
            dotsState.snap(to: pose.heightFraction)
        } else {
            dotsState.setTarget(pose.heightFraction)
            dotsState.step(dt: dt, fade)
        }
        let dotsHeight = dotsRowHeight * CGFloat(max(0, dotsState.value))

        // 3. 从上往下排:间奏点、主句、预览。贴底时整叠的底边贴着面板底边(减留白),贴顶时顶边贴着面板顶边(减留白、退场余量)。
        var stack: [(Int, CGFloat)] = []
        var y: CGFloat = 0
        let dotsY: CGFloat = 0
        if dotsHeight > 0.5 { y += dotsHeight + rowSpacing * CGFloat(min(1, dotsState.value)) }
        for i in primary {
            stack.append((i, y))
            y += (states[i]?.height ?? 0) + rowSpacing
        }
        if let preview {
            stack.append((preview, y))
            y += (states[preview]?.height ?? 0) * CGFloat(style.nextLineScale) + rowSpacing
        }
        let stackHeight = max(0, y - rowSpacing)
        preferredHeight = ceil(stackHeight + 2 * padding + (anchor == .top ? topHeadroom : 0))
        var top: CGFloat = anchor == .bottom ? viewport.height - padding - stackHeight : padding + topHeadroom
        // 让位的上一句紧挨着主位上方(按收掉译文之后的高度算,免得收的过程里忽高忽低)。贴顶时上面只有 `topHeadroom` 那一截,放得下一行;
        // 上一句折成几行放不下时,整叠先往下让,它唱完、淡得差不多了再回来(早了会跟它的字叠在一起)。
        var lingerHeight: CGFloat = 0
        var lingerTop: CGFloat = 0
        let holding = lingering ?? roleOf.first {
            $0.value == .exiting && states[$0.key]?.lingered == true && (states[$0.key]?.opacity.value ?? 0) > 0.3
        }?.key
        if let holding, let st = states[holding] {
            lingerHeight = StageLineMetrics.height(layouts[holding], backgroundExpansion: st.background.value(now), carryHeight: nil,
                                                   carryExpansion: 0, secondaryVisibility: 0, params: params)
            lingerTop = top - rowSpacing - lingerHeight
            let highest = fontSize * 0.2
            if anchor == .top, lingerTop < highest {
                top += highest - lingerTop
                lingerTop = highest
            }
        }
        var targets: [Int: Double] = [:]
        if let lingering { targets[lingering] = Double(lingerTop) }
        for (i, offset) in stack { targets[i] = Double(top + offset) }
        let firstTop = Double(top + (dotsHeight > 0.5 ? dotsHeight + rowSpacing : 0))
        // 换句:rise = 上一句往上挪着淡出、预览长到正位;fade = 原地淡出淡入,位置直接落。
        let fades = style.lineChange == "fade"
        for (i, role) in roleOf where role == .exiting {
            targets[i] = fades || states[i]?.lingered == true
                ? (states[i]?.y.target ?? firstTop) : firstTop - Double(states[i]?.height ?? 0) * 0.6 - Double(rowSpacing)
        }
        for (i, target) in targets {
            guard var s = states[i] else { continue }
            if fades, roleOf[i] == .primary, s.scale.target != 1 || s.y.target != target {
                s.scale.snap(to: 1)
            }
            if !s.placed || snapping || fades && roleOf[i] != .exiting {
                s.y.snap(to: target)
                s.placed = true
                if lingering != nil, roleOf[i] == .primary, !snapping {
                    // 提前换句时新的一句跟让位的上一句一起往上走:从下面一截起步,两句的间距不变,不叠在一起。
                    s.y.snap(to: target + Double(lingerHeight + rowSpacing))
                    s.y.setTarget(target)
                }
            } else {
                s.y.setTarget(target)
                s.y.step(dt: dt, spring)
            }
            states[i] = s
        }
        // 整叠放不下(两句同时唱、都很长、还开着译文):整叠缩小到放得下,弹簧过去。
        let available = viewport.height - 2 * padding - (anchor == .top ? topHeadroom : 0)
        let fitTarget = stackHeight > available && stackHeight > 0 ? max(0.5, Double(available / stackHeight)) : 1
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
        let upcoming = (primary.max() ?? preview.map { $0 - 1 } ?? -1)
        store.request(Array(roleOf.keys) + [upcoming + 1, upcoming + 2].filter { lines.indices.contains($0) }, layouts: layouts)

        // 5. 写图层。
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let s = CGFloat(fit.value)
        content.anchorPoint = CGPoint(x: 0.5, y: anchor == .bottom ? 1 : 0)
        content.position = CGPoint(x: viewport.width / 2, y: anchor == .bottom ? viewport.height - padding : padding)
        content.bounds = CGRect(x: 0, y: anchor == .bottom ? -padding : padding, width: viewport.width, height: viewport.height)
        let fitTransform = s == 1 ? CATransform3DIdentity : CATransform3DMakeScale(s, s, 1)
        if !CATransform3DEqualToTransform(content.transform, fitTransform) { content.transform = fitTransform }
        let color = StageColor.parse(params.textColor)
        let glow = params.glowColor.isEmpty ? color : StageColor.parse(params.glowColor)
        let tint = !style.duetSplit && timeline.isDuet && !style.duetTintColor.isEmpty ? StageColor.parse(style.duetTintColor) : nil
        let shadow = StageColor.shadow(style.shadowColor, textColor: params.textColor)
        var bounds = CGRect.null
        for (i, role) in roleOf {
            guard let st = states[i] else { continue }
            var node = nodes[i]
            if node == nil, let assets = store.assets(i) {
                let lineColor = tint != nil && assets.side == .end ? tint! : color
                let created = StageLineNode(assets, color: lineColor, glowColor: tint != nil && assets.side == .end ? lineColor : glow,
                                            shadowColor: shadow, params: params)
                // 锚点 y 一律在底边(`StageLineNode.place` 按它算位置);缩放后顶边的补偿在下面摆位置时做。
                created.layer.anchorPoint = CGPoint(x: anchorX(for: assets), y: 1)
                let sc = shadowScale
                if sc != (1, 1) { created.setShadowScale(tight: sc.tight, wide: sc.wide) }
                content.addSublayer(created.layer)
                nodes[i] = created
                node = created
            }
            guard let node else { continue }
            var carryBlock: StageLineAssets.Block?
            if i > 0, timeline.carries[i - 1] != nil, st.carry.value(now) > 0.001 {
                store.request([i - 1], layouts: layouts)
                carryBlock = store.assets(i - 1)?.background
            }
            node.setCarry(carryBlock, from: carryBlock == nil ? nil : i - 1, params: params)
            let lineSynced = lines[i].lineSynced && !lineSyncedSweeps
            let input = StageLineFrameInput(
                timeMs: hl, selection: st.selection, backgroundExpansion: st.background.value(now), carryExpansion: st.carry.value(now),
                secondaryVisibility: st.secondary.value,
                lineSyncedLit: lineSynced ? StageSweep.lineSyncedLit(at: hl, beginMs: Double(lines[i].beginMs),
                                                                       fadeMs: params.lineSyncedFadeMs) : nil,
                motionEnabled: !reduceMotion && role != .preview, state: overlayState(line: i, role: role, frame: current))
            node.layoutBlocks(input, params: params)
            let x = blockX(for: node.assets)
            // 行图层绕底边缩放:往上补 (1 − 缩放) × 行高,缩小的预览顶边才正好落在它的槽位上、底边不压进留白。
            let sc = CGFloat(st.scale.value)
            let visualTop = CGFloat(st.y.value)
            node.place(x: x, y: visualTop - (1 - sc) * node.height, scale: sc, opacity: st.opacity.value, blur: 0)
            node.update(input, params: params)
            if role != .exiting, st.opacity.value > 0.05 {
                bounds = bounds.union(inkBounds(node, x: x, top: visualTop, scale: sc))
            }
        }
        // 间奏点:一组点放在主位那一行里,跟后面那一句同侧。
        if interlude != nil || (dots != nil && dotsState.value > 0.001) {
            let node = dots ?? {
                let n = StageOverlayDotsNode(fontSize: fontSize, params: params.interlude, color: color, shadowColor: shadow,
                                             strength: shadowScale.tight)
                content.addSublayer(n.layer)
                dots = n
                return n
            }()
            let side: StageSide = interlude.map { timeline.interludeSide($0) } ?? .start
            let split = style.duetSplit && timeline.isDuet
            let dotsX: CGFloat
            if split {
                // 跟后面那一句同侧,贴「对唱栏」的边(同 `blockX`)。
                let duet = min(columnWidth, CGFloat(style.duetColumnEm) * fontSize)
                let left = padding + (columnWidth - duet) / 2
                dotsX = side == .end ? left + duet - node.width : left
            } else {
                switch params.lineTextAlignment {
                case .start: dotsX = padding
                case .center: dotsX = padding + (columnWidth - node.width) / 2
                case .end: dotsX = padding + columnWidth - node.width
                }
            }
            node.hidden = hidesInterludeDots
            node.apply(interlude == nil ? .hidden : pose, x: dotsX, y: top + dotsY, rowHeight: dotsHeight)
            if interlude != nil, pose.opacity > 0.05 {
                bounds = bounds.union(CGRect(x: dotsX, y: top + dotsY, width: node.width, height: max(dotsHeight, node.diameter)))
            }
            if interlude == nil, dotsState.value <= 0.001 {
                node.layer.removeFromSuperlayer()
                dots = nil
            }
        }
        contentBounds = bounds.isNull ? .null : fitted(bounds, scale: s)
        stepAdaptive(dt: dt, now: now)
        applyShadowScale(force: false)
        updateHint(now: now, dt: dt, stackTop: top, stackBottom: top + stackHeight)
        CATransaction.commit()
    }

    /// 交给行图层的状态:时间线给的那一份;主位上的句子一律按选中画(还没进选中的,比如开场时放在主位的第一句,按已选中
    /// 未开唱画)。
    private func overlayState(line i: Int, role: Role, frame: StageFrame) -> StageLineState {
        let state = frame.state(i)
        // 让位的上一句刚唱完、还没开始淡出的那一小会儿照样亮着。
        if role == .lingering { return StageLineState(role: .selected, distance: 0) }
        guard role == .primary, !state.isSelected else { return state }
        return StageLineState(role: .selectedUpcoming, distance: 0, isFocus: state.isFocus)
    }

    /// 一行在栏里的横向位置:对唱分左右时按「对唱栏」(`duetColumnEm`,在面板里居中)贴边 —— 起始侧字的左边贴栏左、结束侧
    /// 字的右边贴栏右,字比栏宽时往外伸但不出面板;居中排的块在栏里居中(块比栏窄时);其余贴左。
    private func blockX(for assets: StageLineAssets) -> CGFloat {
        let style = params.overlay
        if style.duetSplit, timeline.isDuet {
            let rows = assets.main.layout.rows + (assets.translation?.layout.rows ?? []) + (assets.transliteration?.layout.rows ?? [])
            let inkMin = rows.map(\.x).min() ?? 0
            let inkMax = rows.map { $0.x + $0.width }.max() ?? assets.width
            let duet = min(columnWidth, CGFloat(style.duetColumnEm) * fontSize)
            let left = padding + (columnWidth - duet) / 2
            let lowest = padding - inkMin, highest = padding + columnWidth - inkMax
            let x = assets.side == .end ? left + duet - inkMax : left - inkMin
            return min(max(x, lowest), max(lowest, highest))
        }
        switch params.lineTextAlignment {
        case .center: return padding + max(0, (columnWidth - assets.width) / 2)
        case .end: return padding + max(0, columnWidth - assets.width)
        case .start: return padding
        }
    }

    /// 一行字实际占的框(各块折行里最左到最右的字,含译文、音译),换到场景坐标,按这一行此刻的缩放算(缩放绕锚点的 x、
    /// 顶边已经补偿到 `top`)。
    private func inkBounds(_ node: StageLineNode, x: CGFloat, top: CGFloat, scale: CGFloat) -> CGRect {
        var rows = node.assets.main.layout.rows.map { ($0.x, $0.x + $0.width) }
        for p in [node.assets.translation, node.assets.transliteration].compactMap({ $0 }) {
            rows += p.layout.rows.map { ($0.x, $0.x + $0.width) }
        }
        guard let minX = rows.map(\.0).min(), let maxX = rows.map(\.1).max() else { return .null }
        let ax = node.layer.anchorPoint.x * node.assets.width
        return CGRect(x: x + ax + (minX - ax) * scale, y: top, width: (maxX - minX) * scale, height: node.height * scale)
    }

    /// 内容层整体缩放后的框(缩放原点在锚定那条边的中点)。
    private func fitted(_ rect: CGRect, scale s: CGFloat) -> CGRect {
        guard s != 1 else { return rect }
        let ox = viewport.width / 2
        let oy = anchor == .bottom ? viewport.height - padding : padding
        return CGRect(x: ox + (rect.minX - ox) * s, y: oy + (rect.minY - oy) * s, width: rect.width * s, height: rect.height * s)
    }

    /// 缩放的锚:居中排的行从锚定那条边的中点缩,对唱分边时从各自那一侧缩。
    private func anchorX(for assets: StageLineAssets) -> CGFloat {
        guard let row = assets.main.layout.rows.first else { return 0.5 }
        let width = assets.width
        let mid = (row.x + row.width / 2) / max(1, width)
        return mid < 0.4 ? 0 : mid > 0.6 ? 1 : 0.5
    }

    // MARK: - 操作回声(快捷键的提示)

    /// 在歌词旁边闪一句提示(全局快捷键的回声:「已锁定位置」「歌词偏移 +0.5s」)。同一条管线画字、带阴影。
    func showHint(_ text: String, now: CFTimeInterval = CACurrentMediaTime()) {
        showHint(text, until: now + 1.6)
    }

    private func showHint(_ text: String, until: CFTimeInterval) {
        hint?.node.layer.removeFromSuperlayer()
        hint = nil
        guard let ctx = store.context, !text.isEmpty else { return }
        let font = StageFonts.make(size: max(13, fontSize * 0.5), params: params).translation
        let style = ctx.fonts.style(font, language: nil, params: params)
        guard let layout = StageLayoutEngine.layoutParagraph(text, style: style, maxWidth: columnWidth, alignment: .center) else { return }
        let paragraph = StageAssetBuilder.paragraph(layout, ctx: ctx)
        let node = StageParagraphNode(paragraph, scale: scale, color: StageColor.parse(params.textColor),
                                      shadowColor: StageColor.shadow(params.overlay.shadowColor, textColor: params.textColor),
                                      params: params)
        let sc = shadowScale
        node.setShadowScale(tight: sc.tight, wide: sc.wide)
        node.layer.opacity = 0
        root.addSublayer(node.layer)
        hint = (node, until, text)
        needsDisplay?()
    }

    private func updateHint(now: CFTimeInterval, dt: Double, stackTop: CGFloat, stackBottom: CGFloat) {
        guard let h = hint else { return }
        let visible = now < h.until
        hintOpacity.setTarget(visible ? 0.9 : 0)
        hintOpacity.step(dt: dt, .response(visible ? 0.18 : 0.3, dampingRatio: 1))
        let gap = fontSize * 0.25
        let y = anchor == .bottom ? stackTop - gap - h.node.height : stackBottom + gap
        h.node.layer.position = CGPoint(x: padding, y: max(0, min(viewport.height - h.node.height, y)))
        h.node.layer.opacity = Float(hintOpacity.value)
        if !visible, hintOpacity.value < 0.01 {
            h.node.layer.removeFromSuperlayer()
            hint = nil
        }
    }

    var debugState: [String: Any] {
        var out: [String: Any] = [
            "timeMs": Int(lastTimeMs), "lines": document.lines.count, "roles": debugRoles, "anchor": anchor.rawValue,
            "preferredHeight": Double(preferredHeight), "fontSize": Double(fontSize), "fit": fit.value,
            "focus": focus.map { "\($0)" } ?? "none",
        ]
        // 译文、读音、下一句的大小(叠完设置的比例)和面板容量(em);各行此刻的缩放(预览停在下一句的比例,换句时弹到 1)。
        out["textScales"] = ["translation": params.translationFontScale, "transliteration": params.transliterationFontScale,
                             "nextLine": params.overlay.nextLineScale, "capacityEm": params.overlay.capacityEm]
        out["lineScales"] = Dictionary(uniqueKeysWithValues: states.map { (String($0.key), $0.value.scale.value) })
        if !contentBounds.isNull {
            out["contentBounds"] = [contentBounds.minX, contentBounds.minY, contentBounds.width, contentBounds.height].map { Double($0) }
        }
        return out
    }

    /// `debug/state` 里悬浮歌词「随背景自动调整」这一段:读数(只有汇总的几个数,不含像素)、目标和此刻的倍数。
    var adaptiveDebugState: [String: Any] {
        let k = max(0, params.overlay.shadowStrength)
        var out: [String: Any] = [
            "enabled": params.overlay.adaptiveShadow, "preset": k, "fake": readingIsFake,
            "target": [adaptive.target.tight, adaptive.target.wide],
            "current": [adaptive.current.tight, adaptive.current.wide],
            "effective": [adaptive.current.tight * k, adaptive.current.wide * k],
            "settled": adaptive.isSettled,
            "grid": backdropGrid.map { [$0.width, $0.height] as Any } ?? NSNull(),
        ]
        if let r = backdropReading {
            out["reading"] = ["mean": r.meanLuminance, "std": r.luminanceStdDev, "bright": r.brightLuminance, "texture": r.texture,
                              "cells": r.cells]
        }
        if let zone = readingZone(now: CACurrentMediaTime()) {
            out["zone"] = [zone.minX, zone.minY, zone.width, zone.height].map { Double($0) }
        }
        return out
    }
}

/// 悬浮窗的间奏点:三颗圆点,每颗垫一圈贴边的暗晕(径向渐变,同字形的弥散阴影:纯白底上也看得见,黑底上看不出来)。
@MainActor
final class StageOverlayDotsNode {
    let layer = stageLayer()
    private var dots: [CALayer] = []
    private var halos: [CALayer] = []
    let diameter: CGFloat
    private let margin: CGFloat
    private let baseHaloOpacity: Float = 0.75
    /// 测可读性时只要字的剪影:点照样占位,但不画(`StageOffscreen.runOverlayBench`)。
    var hidden = false {
        didSet { layer.isHidden = hidden }
    }

    init(fontSize: CGFloat, params: StageInterludeParameters, color: CGColor, shadowColor: CGColor, strength: Double) {
        diameter = CGFloat(params.instrumentalBreakDotLength) * fontSize
        margin = CGFloat(params.instrumentalBreakDotMargin) * fontSize
        let count = max(1, params.instrumentalBreakCountdownDotCount)
        let width = CGFloat(count) * diameter + CGFloat(count - 1) * margin
        layer.bounds = CGRect(x: 0, y: 0, width: width, height: diameter)
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        let dark = shadowColor.copy(alpha: 1) ?? shadowColor
        let clear = shadowColor.copy(alpha: 0) ?? shadowColor
        for i in 0..<count {
            let frame = CGRect(x: CGFloat(i) * (diameter + margin), y: 0, width: diameter, height: diameter)
            let halo = CAGradientLayer()
            halo.actions = ["opacity": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
            halo.type = .radial
            halo.frame = frame.insetBy(dx: -diameter * 0.45, dy: -diameter * 0.45)
            halo.startPoint = CGPoint(x: 0.5, y: 0.5)
            halo.endPoint = CGPoint(x: 1, y: 1)
            // 点的半径占晕的 1/1.9:实心到点边外一点,然后软软地淡掉。
            halo.colors = [dark, dark, clear]
            halo.locations = [0, 0.6, 1]
            layer.addSublayer(halo)
            halos.append(halo)
            let dot = stageLayer()
            dot.frame = frame
            dot.cornerRadius = diameter / 2
            dot.backgroundColor = color
            layer.addSublayer(dot)
            dots.append(dot)
        }
        setShadowStrength(strength)
    }

    var width: CGFloat { layer.bounds.width }

    func setShadowStrength(_ k: Double) {
        let o = min(1, baseHaloOpacity * 0.6 * Float(max(0, k)))
        for halo in halos where halo.opacity != o { halo.opacity = o }
    }

    /// 摆进行框 (x, y, 行高),竖直居中;按姿态写整组缩放、透明度和每颗点的亮度。
    func apply(_ pose: StageInterludePose, x: CGFloat, y: CGFloat, rowHeight: CGFloat) {
        layer.position = CGPoint(x: x + width / 2, y: y + rowHeight / 2)
        let s = CGFloat(pose.scale)
        layer.transform = CATransform3DMakeScale(s, s, 1)
        layer.opacity = Float(pose.opacity)
        layer.isHidden = hidden || pose.opacity < 0.001
        for (i, dot) in dots.enumerated() {
            dot.opacity = Float(i < pose.dots.count ? pose.dots[i] : 0)
        }
    }
}
