import Foundation
import LyrimuseCore

// 歌词窗口滚动的纯逻辑(17-am-parity-timing.md,`StageScroll` / `StageManualScroll` / `StageScrollIndicatorLayout`):锚位、
// 换句时怎么动(逐行错开 / 整页 / 进出间奏 / 跳转)、错开延迟、手动滚动的停锚 / 吸附 / 滚回、滚动条的几何和露不露。

private func scrollApprox(_ a: Double, _ b: Double, _ tolerance: Double = 1e-9) -> Bool { abs(a - b) <= tolerance }

func runStageScrollTests() {
    let p = StageSurfaceParameters.window

    // ---- 锚位 ----
    let shift = StageScroll.anchorShift(viewportHeight: 600, top: 100, height: 50, fraction: 0.37)
    expectEqual(scrollApprox(100 + shift + 50 * 0.37, 600 * 0.37), true, "滚动 锚位: 锚行行内 37% 处对准视口 37% 处")
    let openingShift = StageScroll.anchorShift(viewportHeight: 680, top: 0, height: 73, fraction: 0.52, lineFraction: 0.37)
    let anchoredShift = StageScroll.anchorShift(viewportHeight: 680, top: 0, height: 73, fraction: 0.37)
    expectEqual(scrollApprox(openingShift - anchoredShift, (0.52 - 0.37) * 680), true,
                "滚动 锚位: 开场位跟锚点同一个对齐点(行内 37%),滚到锚位时正好落差 0.15 个视口高(高的行也一样)")
    expectEqual(StageScroll.guardedShift(0, guardedTop: 10, viewportHeight: 600).map { scrollApprox($0, 26) }, true,
                "滚动 锚位: 还在唱的更早一行顶部离视口顶不到 6% 时整列往下让")
    expectEqual(StageScroll.guardedShift(0, guardedTop: 100, viewportHeight: 600) == nil, true, "滚动 锚位: 顶部露着时不用让")

    // ---- 换句时怎么动 ----
    var q = p
    q.jumpSpringTimingParameters = .response(0.3, dampingRatio: 1)
    q.animateInstrumentalStartSpring = .response(0.5, dampingRatio: 1)
    q.animateInstrumentalEndSpring = .response(0.6, dampingRatio: 1)
    func anchor(_ focus: StageFocus?, opening: Bool = false, guarded: Int? = nil) -> StageScrollAnchor {
        StageScrollAnchor(focus: focus, opening: opening, guardedLine: guarded)
    }
    func motion(_ old: StageScrollAnchor, _ new: StageScrollAnchor, reduce: Bool = false, interval: Double = 2000,
                _ params: StageSurfaceParameters) -> StageScrollMotion {
        StageScroll.motion(from: old, to: new, reduceMotion: reduce, intervalMs: interval, params: params)
    }
    expectEqual(motion(anchor(.line(3)), anchor(.line(4)), q), .stagger(q.lineChangeSpringTimingParametersValues),
                "滚动 换句: 相邻换句逐行错开,走换行弹簧")
    expectEqual(motion(anchor(.line(3)), anchor(.line(6)), q), .stagger(q.lineChangeSpringTimingParametersValues),
                "滚动 换句: 跳过 3 行还错开")
    expectEqual(motion(anchor(.line(3)), anchor(.line(7)), q), .page(q.jumpSpringTimingParameters),
                "滚动 换句: 跳过 3 行以上整页走跳转那一条(不再直接落位)")
    expectEqual(motion(anchor(.line(3)), anchor(.interlude(1)), q), .page(q.animateInstrumentalStartSpring),
                "滚动 换句: 进间奏整页走 animateInstrumentalStart")
    expectEqual(motion(anchor(.interlude(1)), anchor(.line(4)), q), .page(q.animateInstrumentalEndSpring),
                "滚动 换句: 出间奏整页走 animateInstrumentalEnd")
    expectEqual(motion(anchor(.interlude(0), opening: true), anchor(.line(0)), q), .page(q.animateInstrumentalEndSpring),
                "滚动 换句: 开场结束(前奏点收起)走出间奏那一条")
    expectEqual(motion(anchor(.line(0), opening: true), anchor(.line(0)), q), .page(q.animateInstrumentalEndSpring),
                "滚动 换句: 没有前奏点时第一句从开场位滚到锚位也走出间奏那一条")
    expectEqual(motion(anchor(.line(3)), anchor(.line(4)), reduce: true, q), .page(q.jumpSpringTimingParameters),
                "滚动 换句: 减弱动态效果整页走(原版)")
    expectEqual(motion(anchor(.line(3), guarded: 2), anchor(.line(3)), q), .page(q.lineChangeSpringTimingParametersValues),
                "滚动 换句: 锚没换、只是守着的行变了,整列挪一下不起波")
    var tiered = q
    tiered.lineChangeSpringTiers = [StageLineChangeSpringTier(maxIntervalMs: 1000, spring: .response(0.4, dampingRatio: 0.9))]
    expectEqual(motion(anchor(.line(3)), anchor(.line(4)), interval: 800, tiered), .stagger(.response(0.4, dampingRatio: 0.9)),
                "滚动 换句: 换得快(两次换行间隔落在档里)用那一档的弹簧")
    expectEqual(motion(anchor(.line(3)), anchor(.line(4)), interval: 1500, tiered), .stagger(tiered.lineChangeSpringTimingParametersValues),
                "滚动 换句: 不在任何一档里用基础那一条")

    // ---- 逐行错开 ----
    expectEqual(StageScroll.staggerDelay(oldY: 0, fontSize: 32, params: p), 0, "滚动 错开: 视口顶那一行不等")
    expectEqual(scrollApprox(StageScroll.staggerDelay(oldY: 96, fontSize: 32, params: p), 0.0375), true,
                "滚动 错开: 往下每隔 3 个字号晚 37.5ms")
    expectEqual(scrollApprox(StageScroll.staggerDelay(oldY: 192, fontSize: 32, params: p), 0.075), true, "滚动 错开: 隔 6 个字号晚 75ms")
    expectEqual(StageScroll.staggerDelay(oldY: -50, fontSize: 32, params: p), 0, "滚动 错开: 视口顶上面的行不等(锚上方的行也在波里)")
    expectEqual(scrollApprox(StageScroll.staggerDelay(oldY: 100_000, fontSize: 32, params: p), 0.3), true, "滚动 错开: 最多晚 300ms")
    expectEqual([StageScroll.isNear(500, height: 40, viewportHeight: 600), StageScroll.isNear(1300, height: 40, viewportHeight: 600),
                 StageScroll.isNear(-580, height: 40, viewportHeight: 600), StageScroll.isNear(-700, height: 40, viewportHeight: 600)],
                [true, false, true, false], "滚动 错开: 视口上下各多算一屏,再远的行不挂动画")

    // ---- 按运动挪一行 ----
    var line = StageScrollSpring(100)
    StageScroll.advance(&line, motion: .stagger(.lineChange), to: 300, height: 40, viewportHeight: 600, fontSize: 32, params: p, dt: 0)
    expectEqual(line.value == 100 && line.target == 300 && line.kicks.count == 1, true, "滚动 挪行: 错开时画的位置先不动,挂一笔位移")
    expectEqual(scrollApprox(line.pendingDelay, 100.0 / 96 * 37.5 / 1000), true, "滚动 挪行: 起步延迟按换句前的位置算")
    var far = StageScrollSpring(5000)
    StageScroll.advance(&far, motion: .page(.page), to: 6000, height: 40, viewportHeight: 600, fontSize: 32, params: p, dt: 0.016)
    expectEqual(far.value == 6000 && far.isSettled, true, "滚动 挪行: 前后都离视口很远的行直接落位")
    var follower = StageScrollSpring(0)
    follower.kick(offset: 30, spring: .page)
    StageScroll.advance(&follower, motion: .follow, to: 10, height: 40, viewportHeight: 600, fontSize: 32, params: p, dt: 0)
    expectEqual(follower.value == 40 && follower.kicks.count == 1, true, "滚动 挪行: 连续变化只换目标,挂着的位移照走")
    StageScroll.advance(&follower, motion: .snap, to: 50, height: 40, viewportHeight: 600, fontSize: 32, params: p, dt: 0)
    expectEqual(follower.value == 50 && follower.isSettled, true, "滚动 挪行: 落位时丢掉挂着的位移")

    // ---- 停手后吸附到行 ----
    let tops: [Double] = [0, 100, 200], heights: [Double] = [40, 40, 40]
    expectEqual(StageScroll.snapDelta(lineTops: tops, lineHeights: heights, offset: 0, viewportHeight: 600, fraction: 0.37)
                    .map { scrollApprox($0, 7.2, 1e-6) }, true, "滚动 吸附: 离锚位最近的那一行对准锚位要再挪多少")
    expectEqual(StageScroll.snapDelta(lineTops: tops, lineHeights: heights, offset: 7.2, viewportHeight: 600, fraction: 0.37) == nil, true,
                "滚动 吸附: 已经对准就不挪")
    expectEqual(StageScroll.snapDelta(lineTops: [], lineHeights: [], offset: 0, viewportHeight: 600, fraction: 0.37) == nil, true,
                "滚动 吸附: 没有行不挪")

    // ---- 手动滚动 ----
    var m = StageManualScroll()
    expectEqual(m.shouldResume(now: 0, anchorChanged: true, jumped: true, forced: true, params: p), false, "手动滚动: 没在滚时不谈回不回")
    m.scroll(by: 50, now: 10, currentShift: 120, limit: 1800)
    expectEqual([m.offset, m.holdShift ?? -1, m.lastScrollAt], [50, 120, 10], "手动滚动: 开始滚时锚停在上一帧的位置")
    expectEqual(m.effectiveShift(300), 120, "手动滚动: 滚动期间换句不带着列表走")
    m.scroll(by: 20, now: 10.5, currentShift: 999, limit: 1800)
    expectEqual([m.offset, m.holdShift ?? -1], [70, 120], "手动滚动: 接着滚时锚还停在最开始那一刻")
    expectEqual(m.shouldResume(now: 14, anchorChanged: true, jumped: false, forced: false, params: p), false,
                "手动滚动: 停手不到 5s 不回(换句也不回)")
    expectEqual(m.shouldResume(now: 15.6, anchorChanged: false, jumped: false, forced: false, params: p), true,
                "手动滚动: 停手 5s 滚回当前行(autoSnapAfterScroll)")
    expectEqual(m.shouldResume(now: 10.6, anchorChanged: true, jumped: true, forced: false, params: p), true, "手动滚动: 跳转换了锚当场回")
    expectEqual(m.shouldResume(now: 10.6, anchorChanged: false, jumped: false, forced: true, params: p), true, "手动滚动: 重排当场回")
    var manualOnly = p
    manualOnly.autoSnapAfterScroll = false
    expectEqual(m.shouldResume(now: 30, anchorChanged: false, jumped: false, forced: false, params: manualOnly), false,
                "手动滚动: 关掉自动回时,不换句就一直停着")
    expectEqual(m.shouldResume(now: 10.6, anchorChanged: true, jumped: false, forced: false, params: manualOnly), false,
                "手动滚动: 关掉自动回时,手还在动(停手不到 150ms)不回")
    expectEqual(m.shouldResume(now: 10.7, anchorChanged: true, jumped: false, forced: false, params: manualOnly), true,
                "手动滚动: 关掉自动回时,停手后下一次换句回(原版)")
    expectEqual(m.resumeMotion(shift: 300, viewportHeight: 600, params: p), .page(p.lineChangeSpringTimingParametersValues),
                "手动滚动: 滚开不到视口 25% 时走换行那条弹簧回")
    expectEqual(m.resumeMotion(shift: 300, viewportHeight: 400, params: p), .page(p.jumpSpringTimingParameters),
                "手动滚动: 滚开超过视口 25% 时整页走跳转那一条回")
    var released = m
    released.requestRelease()
    expectEqual(released.shouldResume(now: 10.6, anchorChanged: false, jumped: false, forced: false, params: p), true,
                "手动滚动: 点了一句当场回")
    var done = m
    let held = done.resume()
    expectEqual(held == 70 && !done.isActive && done.offset == 0 && done.holdShift == nil && done.effectiveShift(300) == 300, true,
                "手动滚动: 滚回时偏移交给各行、状态清零")
    var idle = StageManualScroll()
    idle.requestRelease()
    expectEqual(idle.releaseRequested, false, "手动滚动: 没在滚时点一句不留标记")
    var big = StageManualScroll()
    big.scroll(by: 5000, now: 0, currentShift: 0, limit: 1800)
    let topClamp = big.offset
    big.scroll(by: -9000, now: 0.1, currentShift: 0, limit: 1800)
    expectEqual([topClamp, big.offset], [1800, -1800], "手动滚动: 偏移夹在上下三屏里")

    var snapping = StageManualScroll()
    snapping.scroll(by: 50, now: 10, currentShift: 0, limit: 1800)
    snapping.stepSnap(now: 10.1, dt: 0.016, lineTops: tops, lineHeights: heights, viewportHeight: 600, params: p)
    expectEqual(snapping.snapped || snapping.glide != nil, false, "手动滚动 吸附: 停手不到 150ms 不吸")
    for i in 0..<300 {
        snapping.stepSnap(now: 10.2 + Double(i) * 0.016, dt: 0.016, lineTops: tops, lineHeights: heights, viewportHeight: 600, params: p)
    }
    expectEqual(snapping.snapped && snapping.glide == nil && scrollApprox(snapping.offset, 7.2, 1e-3), true,
                "手动滚动 吸附: 停手后滑到离锚位最近的那一行对准锚位(\(snapping.offset))")
    var noSnap = p
    noSnap.snapScrollToLines = false
    var free = StageManualScroll()
    free.scroll(by: 50, now: 10, currentShift: 0, limit: 1800)
    for i in 0..<30 {
        free.stepSnap(now: 10.2 + Double(i) * 0.016, dt: 0.016, lineTops: tops, lineHeights: heights, viewportHeight: 600, params: noSnap)
    }
    expectEqual(free.offset == 50 && free.glide == nil, true, "手动滚动 吸附: 关掉 snapScrollToLines 时停在哪儿是哪儿")

    // ---- 滚动条 ----
    let top = StageScrollIndicatorLayout.make(viewportWidth: 1000, viewportHeight: 800, laidOutHeight: 3000, scrollShift: 316, params: p)
    expectEqual(top.enabled && scrollApprox(top.fraction, 0), true, "滚动条: 内容顶在视口里时滑块在最上")
    expectEqual([top.trackX, top.trackY, top.trackWidth, top.trackHeight, top.thumbX, top.thumbWidth], [938, 90, 6, 670, 935, 12],
                "滚动条: 轨道 6pt、滑块 12pt,中心离右缘 59pt,上留 90、下留 40")
    expectEqual(scrollApprox(top.thumbHeight, 670.0 * 800 / 3756, 1e-6), true, "滚动条: 滑块高 = 轨道 × 视口 / 内容")
    expectEqual(top.thumbY(fraction: 0), 90, "滚动条: 位置 0 时滑块顶在轨道顶")
    expectEqual(scrollApprox(top.thumbY(fraction: 1), 90 + 670 - top.thumbHeight, 1e-6), true, "滚动条: 位置 1 时滑块底在轨道底")
    let bottom = StageScrollIndicatorLayout.make(viewportWidth: 1000, viewportHeight: 800, laidOutHeight: 3000, scrollShift: 316 - 2956,
                                                 params: p)
    expectEqual(scrollApprox(bottom.fraction, 1, 1e-6), true, "滚动条: 滚到底时滑块在最下")
    var centered = p
    centered.lineTextAlignment = .center
    expectEqual([
        StageScrollIndicatorLayout.make(viewportWidth: 1000, viewportHeight: 800, laidOutHeight: 3000, scrollShift: 0, params: centered).enabled,
        StageScrollIndicatorLayout.make(viewportWidth: 1000, viewportHeight: 800, laidOutHeight: 3000, scrollShift: 0,
                                        params: .overlaySurface).enabled,
        StageScrollIndicatorLayout.make(viewportWidth: 1000, viewportHeight: 800, laidOutHeight: 0, scrollShift: 0, params: p).enabled,
        StageScrollIndicatorLayout.make(viewportWidth: 1000, viewportHeight: 200, laidOutHeight: 3000, scrollShift: 0, params: p).enabled,
    ], [false, false, false, false], "滚动条: 居中排、悬浮歌词、内容放得下、轨道太短时不画")
    let linger = StageScrollIndicatorStyle().lingerSeconds
    expectEqual(linger, 1.0, "滚动条: 停手后默认还露 1 秒")
    expectEqual([StageScroll.indicatorVisible(enabled: true, alwaysShows: false, sinceLastScroll: 1000, lingerSeconds: linger),
                 StageScroll.indicatorVisible(enabled: true, alwaysShows: false, sinceLastScroll: 0.2, lingerSeconds: linger),
                 StageScroll.indicatorVisible(enabled: true, alwaysShows: false, sinceLastScroll: 1.2, lingerSeconds: linger),
                 StageScroll.indicatorVisible(enabled: true, alwaysShows: true, sinceLastScroll: 1000, lingerSeconds: linger),
                 StageScroll.indicatorVisible(enabled: false, alwaysShows: true, sinceLastScroll: 0.2, lingerSeconds: linger)],
                [false, true, false, true, false],
                "滚动条: 平时不露,滚动时出现、停手 1 秒后淡出;系统设成始终显示时一直露;画不出来时不露")
}
