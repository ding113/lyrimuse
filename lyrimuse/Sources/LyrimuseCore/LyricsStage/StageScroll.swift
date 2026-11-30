import Foundation

// 歌词窗口的滚动(17-am-parity-timing.md):锚位、换句时怎么动(逐行错开 / 整页 / 进出间奏)、手动滚动(停锚、吸附到行、
// 滚回当前行)、滚动条的几何和露不露。纯逻辑,`StageListScene` 每帧调;自测组 `lyrics-stage-scroll`。

/// 滚动锚:对准哪一行或哪段间奏点、是不是开场、守着哪一行(lyra)。变了就挂一次滚动。
public struct StageScrollAnchor: Equatable, Sendable {
    public var focus: StageFocus?
    /// 开场:第一句还没被选中,第一句按 firstLineStartingPosition 放。
    public var opening: Bool
    /// 还在唱的更早一行顶部不许滚出视口时守着的那一行(`StageScroll.guardedShift`)。
    public var guardedLine: Int?

    public init(focus: StageFocus?, opening: Bool, guardedLine: Int? = nil) {
        self.focus = focus
        self.opening = opening
        self.guardedLine = guardedLine
    }
}

/// 这一帧各行位置怎么动。
public enum StageScrollMotion: Equatable, Sendable {
    /// 直接落位(第一帧、重排)。
    case snap
    /// 跟着目标走,不另挂动画(行高、背景人声展开这类连续变化)。
    case follow
    /// 逐行错开(换句):每行按换句前离视口顶的距离晚一点起步。
    case stagger(StageSpringParameters)
    /// 整页一起(进出间奏、跳得远、减弱动态效果、滚回当前行)。
    case page(StageSpringParameters)
}

public enum StageScroll {
    /// 锚行(或间奏点那一排)「行内 `lineFraction` 处」对准视口 `fraction` 处时,整列的平移量(视口坐标 = 排版坐标 + 它)。
    /// `lineFraction` 不给时跟 `fraction` 一样:原版 `aligned(top, height, anchor)`(审计第 9 条)。开场位用同一个对齐点
    /// (行内 selectedLinePosition 处)放到 firstLineStartingPosition,开场滚到锚位时正好落差 (0.52 − 0.37) 个视口高。
    public static func anchorShift(viewportHeight: Double, top: Double, height: Double, fraction: Double,
                                   lineFraction: Double? = nil) -> Double {
        viewportHeight * fraction - (top + height * (lineFraction ?? fraction))
    }

    /// lyra:还在唱、离唱完还远的更早一行,顶部离视口顶不到 `marginFraction` 时整列往下让。返回让过之后的平移量;不用让时 nil。
    public static func guardedShift(_ shift: Double, guardedTop: Double, viewportHeight: Double,
                                    marginFraction: Double = 0.06) -> Double? {
        let top = guardedTop + shift
        let margin = viewportHeight * marginFraction
        return top < margin ? shift + (margin - top) : nil
    }

    /// 锚换了走哪种滚动(原版 `LyricsLayerList.transitionStyle`,审计第 8、11–13 条):减弱动态效果整页走跳转那一条;开场结束、
    /// 进出间奏整页走间奏那两条;一次跳过 `maxStaggerJumpLines` 行以上整页走跳转那一条;锚没换、只是守着的行变了整页走换行
    /// 那一条;其余逐行错开,弹簧按这次换行离上一次换行的间隔分档(`lineChangeSpringTiers`)。
    public static func motion(from old: StageScrollAnchor, to new: StageScrollAnchor, reduceMotion: Bool, intervalMs: Double,
                              params: StageSurfaceParameters) -> StageScrollMotion {
        if reduceMotion { return .page(params.jumpSpringTimingParameters) }
        if old.opening != new.opening { return .page(params.animateInstrumentalEndSpring) }
        switch (old.focus, new.focus) {
        case let (.line(a)?, .line(b)?):
            if a == b { return .page(params.lineChangeSpringTimingParametersValues) }
            if abs(b - a) > params.maxStaggerJumpLines { return .page(params.jumpSpringTimingParameters) }
            return .stagger(StageLineChangeSpringTier.spring(intervalMs: intervalMs, tiers: params.lineChangeSpringTiers,
                                                            base: params.lineChangeSpringTimingParametersValues))
        case (.line?, .interlude?):
            return .page(params.animateInstrumentalStartSpring)
        case (.interlude?, .line?):
            return .page(params.animateInstrumentalEndSpring)
        default:
            return .page(params.jumpSpringTimingParameters)
        }
    }

    /// 逐行错开的起步延迟(秒,原版 `LyricsLineStagger.delayMs`):按换句前这一行离视口顶的距离,每隔 `lineStaggerPitchEm`
    /// 个字号晚 `lineStaggerMs`,最多 `lineStaggerMaxMs`;视口顶上面的行不等。
    public static func staggerDelay(oldY: Double, fontSize: Double, params: StageSurfaceParameters) -> Double {
        let pitch = params.lineStaggerPitchEm * fontSize
        guard pitch > 0, oldY.isFinite else { return 0 }
        return min(params.lineStaggerMaxMs, max(0, oldY) / pitch * params.lineStaggerMs) / 1000
    }

    /// 一行(行顶 y、行高 h)在不在视口附近:上下各多算一屏。换句之前、之后都离得远的行直接落位,不挂动画(原版)。
    public static func isNear(_ y: Double, height: Double, viewportHeight: Double) -> Bool {
        y + height > -viewportHeight && y < 2 * viewportHeight
    }

    /// 按这一帧的运动把一行挪到 `target`(视口坐标),再走 dt。
    public static func advance(_ spring: inout StageScrollSpring, motion: StageScrollMotion, to target: Double, height: Double,
                               viewportHeight: Double, fontSize: Double, params: StageSurfaceParameters, dt: Double) {
        let old = spring.target
        let near = isNear(old, height: height, viewportHeight: viewportHeight)
            || isNear(target, height: height, viewportHeight: viewportHeight)
        switch motion {
        case .snap:
            spring.snap(to: target)
        case .follow:
            spring.follow(target)
        case let .stagger(p):
            if near {
                spring.move(to: target, delay: staggerDelay(oldY: old, fontSize: fontSize, params: params), spring: p)
            } else {
                spring.snap(to: target)
            }
        case let .page(p):
            if near { spring.move(to: target, delay: 0, spring: p) } else { spring.snap(to: target) }
        }
        spring.step(dt: dt)
    }

    /// 停手后吸附到行(AM `snapScrollToLines`):离锚位最近的那一行(行内 `fraction` 处)对准视口同一比例处,偏移还要再挪多少;
    /// 已经对准(差不到半点)或者没有行时 nil。`lineTops` 是各行的目标行顶(视口坐标,不含手动偏移)。
    public static func snapDelta(lineTops: [Double], lineHeights: [Double], offset: Double, viewportHeight: Double,
                                 fraction: Double) -> Double? {
        let anchorY = viewportHeight * fraction
        var best = Double.infinity
        for (i, top) in lineTops.enumerated() {
            let height = i < lineHeights.count ? lineHeights[i] : 0
            let delta = anchorY - (top + offset + height * fraction)
            if abs(delta) < abs(best) { best = delta }
        }
        return best.isFinite && abs(best) > 0.5 ? best : nil
    }

    /// 滚动条露不露(AM 的 `showsVerticalScrollIndicator`,UIKit 的滚动指示条):画得出来,并且系统设置是「始终显示滚动条」
    /// (`alwaysShows`),或者离最后一次滚动还不到 `lingerSeconds`。平时不露,滚动时出现、停手一会儿淡出,同 macOS 默认的
    /// 「自动显示滚动条」。
    public static func indicatorVisible(enabled: Bool, alwaysShows: Bool, sinceLastScroll: Double, lingerSeconds: Double) -> Bool {
        enabled && (alwaysShows || (sinceLastScroll >= 0 && sinceLastScroll < lingerSeconds))
    }
}

/// 手动滚动(审计第 14 条)。纯值,场景每帧走一步:
/// - 滚动期间锚停在开始滚那一刻,换句不带着列表走;
/// - 停手 `snapScrollDelayMs` 后吸附到离锚位最近的一行(`snapScrollToLines`),整页那条弹簧滑过去;
/// - 停手 `userScrollResumeMs` 后滚回当前行(`autoSnapAfterScroll`;关掉时停手后下一次换句才回,同原版);
/// - 点了一句、跳转换了锚、重排时当场回。
public struct StageManualScroll: Equatable, Sendable {
    /// 正在手动滚动(从开始滚到滚回当前行)。
    public private(set) var isActive = false
    /// 跟手的偏移(点,加在各行位置上)。
    public private(set) var offset: Double = 0
    /// 开始滚那一刻整列的平移量:滚动期间锚停在这里。
    public private(set) var holdShift: Double?
    /// 最后一次滚动的时刻(秒,跟每帧的 now 同一个时钟)。
    public private(set) var lastScrollAt: Double = -1000
    /// 这次停手以后吸附过没有。
    public private(set) var snapped = false
    /// 吸附那一下:偏移往目标滑。
    public private(set) var glide: StageSpringValue?
    /// 点了一句、重排:下一帧当场滚回。
    public private(set) var releaseRequested = false

    public init() {}

    /// 滚了一下(点,向下为正)。`currentShift` 是上一帧整列的平移量;偏移夹在 ±`limit` 里。
    public mutating func scroll(by dy: Double, now: Double, currentShift: Double, limit: Double) {
        if !isActive {
            isActive = true
            holdShift = currentShift
        }
        glide = nil
        snapped = false
        let bound = max(0, limit)
        offset = min(bound, max(-bound, offset + dy))
        lastScrollAt = now
    }

    /// 点了一句、排版重来:下一帧当场滚回(没在手动滚动时不管)。
    public mutating func requestRelease() {
        if isActive { releaseRequested = true }
    }

    /// 这一帧要不要滚回当前行。`forced` = 这一帧本来就要落位(第一帧、重排)。
    public func shouldResume(now: Double, anchorChanged: Bool, jumped: Bool, forced: Bool, params: StageSurfaceParameters) -> Bool {
        guard isActive else { return false }
        if forced || releaseRequested || (jumped && anchorChanged) { return true }
        let idleMs = (now - lastScrollAt) * 1000
        if params.autoSnapAfterScroll { return idleMs >= params.userScrollResumeMs }
        return idleMs >= params.snapScrollDelayMs && anchorChanged
    }

    /// 滚回去走哪条弹簧:滚开超过视口高度的 `maxStaggerDriftFraction` 整页走跳转那一条,近的走换行那一条(原版)。
    public func resumeMotion(shift: Double, viewportHeight: Double, params: StageSurfaceParameters) -> StageScrollMotion {
        let drift = abs((holdShift ?? shift) + offset - shift)
        return .page(drift > params.maxStaggerDriftFraction * viewportHeight
            ? params.jumpSpringTimingParameters : params.lineChangeSpringTimingParametersValues)
    }

    /// 滚回:返回要并进各行目标的偏移(这样画的位置不变,接着弹回当前行),状态清零。
    public mutating func resume() -> Double {
        let held = offset
        self = StageManualScroll()
        return held
    }

    /// 这一帧整列用的平移量:手动滚动期间停在开始滚那一刻。
    public func effectiveShift(_ shift: Double) -> Double {
        isActive ? (holdShift ?? shift) : shift
    }

    /// 停手后吸附到行:到点了按各行此刻的目标行顶(视口坐标,不含手动偏移)找离锚位最近的那一行,挂一段滑动;然后每帧走一步。
    public mutating func stepSnap(now: Double, dt: Double, lineTops: [Double], lineHeights: [Double], viewportHeight: Double,
                                  params: StageSurfaceParameters) {
        if isActive, params.snapScrollToLines, !snapped, (now - lastScrollAt) * 1000 >= params.snapScrollDelayMs {
            snapped = true
            if let delta = StageScroll.snapDelta(lineTops: lineTops, lineHeights: lineHeights, offset: offset,
                                                 viewportHeight: viewportHeight, fraction: params.selectedLinePosition) {
                var g = StageSpringValue(offset)
                g.setTarget(offset + delta)
                glide = g
            }
        }
        guard var g = glide else { return }
        g.step(dt: dt, params.jumpSpringTimingParameters)
        offset = g.value
        glide = g.isSettled ? nil : g
    }
}

/// 滚动条的几何(原版自绘指示条的口径,`StageScrollIndicatorStyle`):内容 = 上留白 max(88, 0.395 视口) + 各行 + 下留白
/// max(88, 0.55 视口),滚动位置从内容顶量起;轨道中心离视口右缘 `centerInsetFromRight`,上下留 `topInset` / `bottomInset`;
/// 滑块高 = 轨道 × 视口 / 内容,不短于 `minThumbHeight`。
public struct StageScrollIndicatorLayout: Equatable, Sendable {
    /// 画得出来:开关开着、居左排、轨道够高(> 80)、内容比视口高。
    public var enabled: Bool
    /// 滑块位置的目标(0…1)。
    public var fraction: Double
    public var trackX: Double
    public var trackY: Double
    public var trackWidth: Double
    public var trackHeight: Double
    public var thumbX: Double
    public var thumbWidth: Double
    public var thumbHeight: Double

    /// `laidOutHeight`:各行(含间奏点那一排、末尾小字)排下来的总高;`scrollShift`:整列此刻的平移量(含手动偏移)。
    public static func make(viewportWidth: Double, viewportHeight: Double, laidOutHeight: Double, scrollShift: Double,
                            params: StageSurfaceParameters) -> StageScrollIndicatorLayout {
        let style = params.scrollIndicator
        let h = viewportHeight
        let trackHeight = h - style.topInset - style.bottomInset
        let topPad = max(88, h * 0.395), bottomPad = max(88, h * 0.55)
        let content = topPad + laidOutHeight + bottomPad
        let enabled = params.showsVerticalScrollIndicator && params.lineTextAlignment != .center && trackHeight > 80 && content > h + 4
        let maxScroll = content - h
        let scrollY = topPad - scrollShift
        let fraction = maxScroll > 0 ? min(1, max(0, scrollY / maxScroll)) : 0
        let thumbHeight = content > 0 ? min(trackHeight, max(style.minThumbHeight, trackHeight * h / content)) : trackHeight
        let centerX = viewportWidth - style.centerInsetFromRight
        return StageScrollIndicatorLayout(
            enabled: enabled, fraction: fraction,
            trackX: centerX - style.trackWidth / 2, trackY: style.topInset, trackWidth: style.trackWidth, trackHeight: trackHeight,
            thumbX: centerX - style.thumbWidth / 2, thumbWidth: style.thumbWidth, thumbHeight: thumbHeight)
    }

    /// 滑块在位置 f(0…1)时的顶边。
    public func thumbY(fraction f: Double) -> Double {
        trackY + (trackHeight - thumbHeight) * min(1, max(0, f))
    }
}
