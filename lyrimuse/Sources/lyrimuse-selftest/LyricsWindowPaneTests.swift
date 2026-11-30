import CoreGraphics
import Foundation
import LyrimuseCore

// 歌词窗口左栏「播放器」(封面、歌名、进度条、播放控制、音量):Core 的几何(`LyricsWindowPlayerLayout`)、歌词栏让位
// (`StageColumnLayout`)、设置开关组合与断点;App 侧接线的源码契约(左栏图层树、进度条交给 Core Animation、窄订阅、
// 右键菜单、设置、预览、截图)。另有 19 号文档那几条 AM 对齐(末尾署名、「自动生成」声明、整页上下边、左栏次级颜色、
// 每行一个读屏元素)。由 main.swift 的注册表按组调用。

private func r1(_ x: CGFloat) -> Double { (Double(x) * 10).rounded() / 10 }
/// 比例保留三位小数。
private func ratio(_ x: CGFloat, _ w: CGFloat) -> Double { (Double(x / w) * 1000).rounded() / 1000 }

@MainActor
func runLyricsWindowPaneTests() {
    checkPaneGeometry()
    checkTitleRow()
    checkPaneOptions()
    checkColumnRegion()
    checkPaneContracts()
    checkAMParityContent()
}

@MainActor
private func checkPaneGeometry() {
    print("\n== 歌词窗口左栏:几何 ==")
    let all = LyricsWindowPaneOptions()
    let size = CGSize(width: 1020, height: 680)
    let l = LyricsWindowPlayerLayout(size: size, options: all, showsVolume: true)
    expectEqual(l.paneVisible, true, "左栏几何: 默认(封面、播放控制都开)1020 宽时左栏露着")
    expectEqual([ratio(l.paneX, 1020), ratio(l.paneWidth, 1020)], [0.111, 0.279],
                "左栏几何: 左缘 0.111W、宽(= 封面边长)0.279W(同 AM 歌词页)")
    guard let region = l.lyricsRegion, let cover = l.cover, let bar = l.progressBar, let time = l.timeRow,
          let controls = l.controlsRow, let volume = l.volumeRow else {
        expectEqual(true, false, "左栏几何: 各排都排出来了")
        return
    }
    expectEqual([ratio(region.minX, 1020), ratio(1020 - region.maxX, 1020)], [0.515, 0.06],
                "左栏几何: 歌词左缘 0.515W、右缘留 0.06W")
    expectEqual(cover.width == l.paneWidth && cover.height == cover.width && cover.minX == l.paneX, true,
                "左栏几何: 高度够时封面是满宽的正方形,贴左栏左缘")
    // 自上而下的间距(同旧窗口 playerPane:19 / 19 / 5 / 17,音量那一排再隔 20)。
    expectEqual([cover.maxY + 19 == l.titleRow.minY, l.titleRow.height == 41, l.titleRow.maxY + 19 == bar.minY,
                 bar.height == 6, bar.maxY + 5 == time.minY, time.maxY + 17 == controls.minY,
                 controls.maxY + 20 == volume.minY, volume.height == 22], [true, true, true, true, true, true, true, true],
                "左栏几何: 封面 → 19 → 歌名两行(41)→ 19 → 进度条 6 → 5 → 时间 → 17 → 播放控制 → 20 → 音量 22")
    expectEqual(controls.height, (l.transport.playFontSize * 1.21).rounded(), "左栏几何: 播放控制一排高 = 播放字形字号 × 1.21")
    expectEqual(controls.width == l.paneWidth && bar.width == l.paneWidth && l.titleRow.width == l.paneWidth, true,
                "左栏几何: 歌名、进度条、播放控制都跟左栏同宽")
    let center = l.stackTop + l.stackHeight / 2
    expectEqual(abs(center - (680 / 2 - 2)) <= 0.5, true, "左栏几何: 整组按整窗高度竖直居中再上移 2pt")
    expectEqual(l.stackTop >= LyricsWindowPlayerLayout.titlebarInset, true, "左栏几何: 整组不压进标题栏")
    expectEqual(l.paneFrame.maxX < region.minX, true, "左栏几何: 左栏和歌词栏不重叠")
    expectEqual(l.controlsBlock.map { $0.minY == bar.minY && $0.maxY == volume.maxY } ?? false, true,
                "左栏几何: 闲置淡出那一块 = 进度条到音量那一排")

    // 超宽:封面封顶 460,歌词比例照旧。
    let wide = LyricsWindowPlayerLayout(size: CGSize(width: 2400, height: 1300), options: all, showsVolume: false)
    expectEqual(wide.paneWidth == 460 && wide.cover?.width == 460, true, "左栏几何: 超宽窗口封面封顶 460pt")
    expectEqual(wide.lyricsRegion.map { ratio($0.minX, 2400) } ?? 0, 0.515, "左栏几何: 超宽时歌词左缘照旧 0.515W")
    expectEqual(wide.volumeRow == nil, true, "左栏几何: 播放器调不了音量时不占音量那一排")

    // 断点:窄于 640 只剩歌词。
    let narrow = LyricsWindowPlayerLayout(size: CGSize(width: 639, height: 680), options: all, showsVolume: true)
    let edge = LyricsWindowPlayerLayout(size: CGSize(width: 640, height: 680), options: all, showsVolume: true)
    expectEqual([narrow.paneVisible, narrow.lyricsRegion == nil, edge.paneVisible, edge.lyricsRegion != nil],
                [false, true, true, true], "左栏断点: 639pt 只剩歌词(整窗排法),640pt 起左栏出来")
    expectEqual(LyricsWindowPlayerLayout.breakpointWidth, 640, "左栏断点: 640pt(同旧窗口 / AM 拖窄时)")
    expectEqual(LyricsWindowPlayerLayout(size: size, options: all, showsVolume: true, hasTrack: false).paneVisible, false,
                "左栏: 什么都没在放时不出(窗口中间写「未在播放」)")

    // 高度不够:封面缩小(贴左缘),再矮就不画封面。
    let short = LyricsWindowPlayerLayout(size: CGSize(width: 1020, height: 420), options: all, showsVolume: true)
    let tiny = LyricsWindowPlayerLayout(size: CGSize(width: 1020, height: 300), options: all, showsVolume: true)
    expectEqual(short.cover.map { $0.width < short.paneWidth && $0.width >= LyricsWindowPlayerLayout.minimumCoverSide
                && $0.minX == short.paneX } ?? false, true, "左栏几何: 窗口矮时封面缩小、仍贴左缘")
    expectEqual(short.stackHeight <= 420 - LyricsWindowPlayerLayout.titlebarInset - 2 * LyricsWindowPlayerLayout.verticalSlack,
                true, "左栏几何: 缩过的整组放得进标题栏以下、上下各留 20")
    expectEqual(tiny.cover == nil && tiny.titleRow.height == 41 && tiny.controlsRow != nil, true,
                "左栏几何: 封面缩到 96pt 以下就不画,只留歌名和播放控制")
}

/// 歌名一行跟播放控制同进退(用户 2026-11-30):控件露着时靠左带星和「⋯」,关着或闲置隐藏时两颗圆钮藏、字在封面下居中。
@MainActor
private func checkTitleRow() {
    print("\n== 歌词窗口左栏:歌名一行 ==")
    let size = CGSize(width: 1020, height: 680)
    let shown = LyricsWindowPlayerLayout(size: size, options: LyricsWindowPaneOptions(), showsVolume: true)
    let off = LyricsWindowPlayerLayout(size: size, options: LyricsWindowPaneOptions(showsControls: false), showsVolume: true)
    guard let cover = off.cover, let shownCover = shown.cover else {
        expectEqual(true, false, "歌名一行: 两种设置下都有封面")
        return
    }
    // 控件露着:靠左,右边两颗圆钮(星在「⋯」左边,间隔 8),字那一段让开圆钮和 12 + 8 的间隔。
    let left = shown.title(controlsShown: true, hasStar: true)
    let row = shown.titleRow
    expectEqual([left.centered, left.buttonsShown], [false, true], "歌名一行: 控件露着时靠左、带圆钮")
    expectEqual(left.more.map { $0.maxX == row.maxX && $0.width == 26 } ?? false, true, "歌名一行: 「⋯」贴歌名行右缘,26pt")
    expectEqual(left.star.flatMap { star in left.more.map { star.maxX + 8 == $0.minX } } ?? false, true,
                "歌名一行: 星在「⋯」左边,隔 8")
    let leftFrame = left.lineFrame(textWidth: 100, line: 0)
    expectEqual([leftFrame.minX, leftFrame.width], [row.minX, row.width - 26 - 8 - 26 - 20],
                "歌名一行: 靠左时字从歌名行左缘起,让开两颗圆钮和间隔")
    expectEqual(left.lineFrame(textWidth: 100, line: 1).minY - leftFrame.minY, 19, "歌名一行: 第二行往下 19(两行叠 −3)")
    expectEqual(shown.title(controlsShown: true, hasStar: false).star == nil, true, "歌名一行: 播放器没有「喜欢」时不画星")

    // 播放控制关着:两颗圆钮不在,两行字的中线都对齐封面中线。
    let centered = off.title(controlsShown: off.options.showsControls, hasStar: true)
    expectEqual([centered.centered, centered.buttonsShown], [true, false], "歌名一行: 播放控制关着时居中、圆钮不在")
    for (width, line) in [(CGFloat(100), 0), (CGFloat(60), 1), (CGFloat(181), 0)] {
        let f = centered.lineFrame(textWidth: width, line: line)
        expectEqual(abs(f.minX + width / 2 - cover.midX) <= 0.5, true,
                    "歌名一行: 隐藏控件时字(宽 \(Int(width)))的中线 = 封面中线")
    }
    let long = centered.lineFrame(textWidth: 2000, line: 0)
    expectEqual([long.minX, long.width], [cover.minX, cover.width], "歌名一行: 长歌名居中时占满封面那么宽,照旧在里面滚")
    let mid = centered.lineFrame(textWidth: cover.width - 10, line: 0)
    expectEqual(abs(mid.midX - cover.midX) <= 0.5 && mid.width == cover.width - 10, true,
                "歌名一行: 比靠左那一段宽、封面宽装得下的字,居中时框跟字一样宽")

    // 闲置隐藏(设置开着、此刻淡出):同样居中不带圆钮;装得下的字两种排法框宽一样,只挪位置(缓动过去,不重画)。
    let idle = shown.title(controlsShown: false, hasStar: true)
    expectEqual([idle.centered, idle.buttonsShown], [true, false], "歌名一行: 闲置隐藏时也居中、圆钮跟着藏")
    let idleFrame = idle.lineFrame(textWidth: 100, line: 0)
    expectEqual(idleFrame.width == leftFrame.width && idleFrame.minY == leftFrame.minY
                && abs(idleFrame.minX + 50 - shownCover.midX) <= 0.5, true,
                "歌名一行: 装得下的字两种排法框宽相同、只横挪到封面中线")
    expectEqual(idle.more == left.more && idle.star == left.star, true, "歌名一行: 圆钮藏的时候框不动(原地淡出)")

    // 封面缩小(贴左缘)时对齐封面中线,不对齐整个左栏;没有封面时对齐整个歌名行。
    let short = LyricsWindowPlayerLayout(size: CGSize(width: 1020, height: 360), options: LyricsWindowPaneOptions(showsControls: false),
                                         showsVolume: true)
    expectEqual(short.cover.map { $0.width < short.paneWidth } ?? false, true, "歌名一行(前提): 窗口矮时封面比左栏窄")
    if let small = short.cover {
        let f = short.title(controlsShown: false, hasStar: false).lineFrame(textWidth: 80, line: 0)
        expectEqual(abs(f.minX + 40 - small.midX) <= 0.5, true, "歌名一行: 封面缩小时字对齐封面中线(不是整个左栏的中线)")
    }
    let noCover = LyricsWindowPlayerLayout(size: size, options: LyricsWindowPaneOptions(showsArtwork: false), showsVolume: true)
    expectEqual(noCover.title(controlsShown: false, hasStar: true).centeredSpan, noCover.titleRow,
                "歌名一行: 没有封面时居中对齐整个歌名行")
    // 这一处不画圆钮(OBS 样式):靠左时字占满整行。
    let bare = shown.title(controlsShown: true, showsButtons: false, hasStar: true)
    expectEqual(bare.more == nil && bare.star == nil && !bare.buttonsShown && bare.lineFrame(textWidth: 50, line: 0).width == row.width,
                true, "歌名一行: 不画圆钮的地方靠左时字占满整行")
}

@MainActor
private func checkPaneOptions() {
    print("\n== 歌词窗口左栏:开关组合 ==")
    let size = CGSize(width: 1020, height: 680)
    let coverOnly = LyricsWindowPlayerLayout(size: size, options: .init(showsArtwork: true, showsControls: false),
                                             showsVolume: true)
    let controlsOnly = LyricsWindowPlayerLayout(size: size, options: .init(showsArtwork: false, showsControls: true),
                                                showsVolume: true)
    let none = LyricsWindowPlayerLayout(size: size, options: .init(showsArtwork: false, showsControls: false), showsVolume: true)
    let both = LyricsWindowPlayerLayout(size: size, options: .init(), showsVolume: true)
    expectEqual([coverOnly.paneVisible, coverOnly.cover != nil, coverOnly.progressBar == nil, coverOnly.controlsRow == nil,
                 coverOnly.volumeRow == nil], [true, true, true, true, true],
                "左栏开关: 只开封面 → 封面 + 歌名,没有进度条、播放控制、音量")
    expectEqual([controlsOnly.paneVisible, controlsOnly.cover == nil, controlsOnly.progressBar != nil,
                 controlsOnly.controlsRow != nil, controlsOnly.volumeRow != nil], [true, true, true, true, true],
                "左栏开关: 只开播放控制 → 歌名 + 进度条 + 播放控制 + 音量,没有封面")
    expectEqual([none.paneVisible, none.lyricsRegion == nil], [false, true], "左栏开关: 两项都关 → 只剩歌词(整窗排法)")
    expectEqual(coverOnly.lyricsRegion == both.lyricsRegion && controlsOnly.lyricsRegion == both.lyricsRegion, true,
                "左栏开关: 只要左栏露着,歌词栏就让到同一段(只切封面 / 只切播放控制时歌词不挪)")
    expectEqual(abs((controlsOnly.stackTop + controlsOnly.stackHeight / 2) - (both.stackTop + both.stackHeight / 2)) <= 0.5,
                true, "左栏开关: 少了封面的那一组照样竖直居中")
    expectEqual([LyricsWindowPaneOptions(showsControls: true, autoHidesControls: true).fadesControlsWhenIdle,
                 LyricsWindowPaneOptions(showsControls: false, autoHidesControls: true).fadesControlsWhenIdle,
                 LyricsWindowPaneOptions(showsControls: true, autoHidesControls: false).fadesControlsWhenIdle],
                [true, false, false], "左栏开关: 「闲置时隐藏」只在播放控制开着时起作用")
    let defaults = LyricsWindowPaneOptions()
    expectEqual([defaults.showsArtwork, defaults.showsControls, defaults.autoHidesControls], [true, true, false],
                "左栏开关: 默认封面、播放控制都开,闲置不隐藏(同 Apple Music)")
}

@MainActor
private func checkColumnRegion() {
    print("\n== 歌词窗口左栏:歌词栏让位 ==")
    var p = StageSurfaceParameters.window
    // 不给范围:同原来的整窗排法(留白 max(28, 0.075W)、栏宽上限 1100)。
    let full = StageColumnLayout.column(viewportWidth: 1020, params: p, region: nil)
    let margin = max(CGFloat(p.minHorizontalMargin), 1020 * CGFloat(p.horizontalMarginFraction))
    expectEqual([r1(full.x), r1(full.width)], [r1(margin), r1(1020 - 2 * margin)], "歌词栏: 不给范围时照原来的左右留白排整窗")
    let region = StageColumnRegion(minX: 525, maxX: 959)
    let right = StageColumnLayout.column(viewportWidth: 1020, params: p, region: region)
    expectEqual([right.x, right.width], [525, 434], "歌词栏: 给了范围就排满那一段(居左贴范围左缘)")
    p.lineTextAlignment = .center
    p.maxColumnWidth = 300
    let centered = StageColumnLayout.column(viewportWidth: 1020, params: p, region: region)
    expectEqual([centered.x, centered.width], [525 + (434 - 300) / 2, 300], "歌词栏: 居中时在范围里居中,栏宽仍受上限")
    let squeezed = StageColumnLayout.column(viewportWidth: 1020, params: .window, region: StageColumnRegion(minX: 500, maxX: 540))
    expectEqual(squeezed.width, 120, "歌词栏: 范围再窄栏宽也至少 120")
    // 字号按栏宽算:让位之后变小,但不低于下限。
    let w = StageSurfaceParameters.window
    let paneLayout = LyricsWindowPlayerLayout(size: CGSize(width: 1020, height: 680), options: .init(), showsVolume: true)
    let fullFont = w.fontSize(columnWidth: Double(full.width))
    let paneWidth = Double(paneLayout.lyricsRegion?.width ?? 0)
    let paneFont = w.fontSize(columnWidth: paneWidth, inRegion: true)
    expectEqual(paneFont < fullFont && paneFont >= w.minFontSize, true, "歌词栏: 左栏出来后字号按变窄的栏宽重算(不低于下限)")
    expectEqual((paneFont * 10).rounded() / 10, (paneWidth * 0.0564 * 10).rounded() / 10,
                "歌词栏: 两栏时字号 = 栏宽 × 0.0564(旧窗口对着 AM 歌词页量的系数),1020 宽约 24.5pt")
    let narrowFont = w.fontSize(columnWidth: Double(
        LyricsWindowPlayerLayout(size: CGSize(width: 640, height: 600), options: .init(), showsVolume: true).lyricsRegion?.width ?? 0),
                                inRegion: true)
    expectEqual(narrowFont, w.minFontSize, "歌词栏: 640pt 宽时右栏的字号落在下限(22pt)")
    let scaled = LyricsWindowStyle(fontScalePercent: 120).applied(to: w)
    expectEqual((scaled.regionFontSizeWidthFactor * 1000).rounded() / 1000, (w.regionFontSizeWidthFactor * 1.2 * 1000).rounded() / 1000,
                "歌词栏: 设置里的字号倍数也乘在两栏那一档系数上")
}

@MainActor
private func checkPaneContracts() {
    print("\n== 歌词窗口左栏:接线(源码契约) ==")
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ path: String) -> String { (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    let pane = source("lyrimuse/LyricsStage/StagePlayerPane.swift")
    let window = source("lyrimuse/LyricsStage/LyricsStageWindow.swift")
    let controller = source("lyrimuse/LyricsStage/StageLyricsWindowController.swift")
    let scene = source("lyrimuse/LyricsStage/StageListScene.swift")
    let host = source("lyrimuse/LyricsStage/StageHostView.swift")
    let status = source("lyrimuse/LyricsStage/StageStatusView.swift")
    let preview = source("lyrimuse/LyricsStage/LyricsWindowStagePreview.swift")
    let offscreen = source("lyrimuse/LyricsStage/StageOffscreen.swift")
    let idle = source("lyrimuse/LyricsStage/StagePaneIdleFade.swift")
    let settingsView = source("lyrimuse/UI/LyricsWindowSettings.swift")
    let quick = source("lyrimuse/MenuBar/MenuBarPanelQuickSettings.swift")
    let appSettings = source("lyrimuse/Settings/AppSettings.swift")
    let telemetry = source("lyrimuse/Settings/AppSettings+Telemetry.swift")
    let search = source("lyrimuse/Settings/SettingsSearch.swift")
    expectEqual([pane, window, controller, scene, host, status, preview, offscreen, idle].contains(where: \.isEmpty), false,
                "左栏(契约): 读到源码")

    // 歌词栏让位、过渡。
    expectEqual(sourceHas(scene, "let column = StageColumnLayout.column(viewportWidth: viewport.width, params: params, region: columnRegion)")
                && sourceHas(scene, "if flips, animated, !reduceMotion, !nodes.isEmpty || !interludeNodes.isEmpty {\nbeginRegionTransition(to: region, size: size)"),
                true, "左栏(契约): 歌词栏按范围排,左栏出没(整窗 ↔ 让位)且屏上有字时做过渡")
    let transition = sourceBody("private func beginRegionTransition(to region: StageColumnRegion?, size: CGSize) {", in: scene)
    expectEqual(sourceHas(transition, "for node in nodes.values { ghost.addSublayer(node.layer) }")
                && sourceHas(transition, "ghost.compositingFilter = content.compositingFilter")
                && sourceHas(transition, "spring(\"transform.scale\"") && sourceHas(transition, "spring(\"position\"")
                && sourceHas(transition, "fade(0, 1, duration: 0.42, delay: 0.06)") && sourceHas(transition, "fade(1, 0, duration: 0.3)"),
                true, "左栏(契约): 过渡 = 旧排法挪进残影层淡出、新排法从旧位置旧大小弹回并淡入(加亮合成两版相加,不变暗)")
    expectEqual(sourceHas(transition, "let s = next.width / columnWidth") && !transition.contains("let s = nextFont / fontSize"),
                true, "左栏(契约): 过渡按两边的栏宽比缩放(不按字号比):栏的左右缘都落到位,对唱贴右那一侧半途不叠重影")
    expectEqual(sourceHas(transition, "let start = CACurrentMediaTime()")
                && sourceHas(transition, "a.duration = a.settlingDuration\na.beginTime = start\na.fillMode = .backwards")
                && sourceHas(transition, "a.beginTime = start + delay\na.fillMode = .backwards")
                && !transition.contains("CACurrentMediaTime() + delay : 0"), true,
                "左栏(契约): 过渡的弹簧和淡入淡出从同一刻起算、向前填充:开始之前画出来的那一帧是起点(旧排法、残影在),不先闪新排法")
    expectEqual(sourceHas(host, "listScene.setViewport(bounds.size, scale: scale, region: region, animated: animated && window != nil)")
                && sourceHas(window, "host.columnRegionProvider = { [weak self] size in self?.pane.layout(for: size).lyricsRegion }")
                && sourceHas(window, "status.columnRegionProvider = host.columnRegionProvider"), true,
                "左栏(契约): 歌词舞台、状态那一句跟左栏同一份几何让位")
    expectEqual(sourceHas(status, "if let region = columnRegionProvider?(bounds.size) {"), true, "左栏(契约): 没有歌词时那一句也挪到右栏")

    // 每秒的进度刷新不击穿整窗:进度条是一段 Core Animation 线性动画,主线程只每秒改两行时间字。
    let sync = sourceBody("func syncProgress(now: CFTimeInterval, scrub: Double? = nil) {", in: pane)
    expectEqual(sourceHas(sync, "let a = CABasicAnimation(keyPath: \"position.x\")")
                && sourceHas(sync, "a.timingFunction = CAMediaTimingFunction(name: .linear)")
                && sourceHas(sync, "ProgressFillGeometry.leadingOffset"), true,
                "左栏(契约): 进度条交给 Core Animation 一路走到曲末,已播段按 ProgressFillGeometry 移出(圆头不变形)")
    expectEqual(!pane.contains("displayLink(") && !pane.contains("TimelineView") && sourceHas(pane, "let timer = Timer(timeInterval: wait, repeats: false)"),
                true, "左栏(契约): 不挂逐帧时钟,时间字按整秒改")
    expectEqual(sourceHas(pane, "if self.window?.occlusionState.contains(.visible) != false, self.scrubFraction == nil {"), true,
                "左栏(契约): 窗口被整扇盖住时不改字")
    let feed = sourceBody("init() {\nlet p = PlaybackCoordinator.shared\nlet changes", in: pane)
    expectEqual(!feed.contains("$currentLine") && !feed.contains("$nextLineText") && !feed.contains("$allLines")
                && sourceHas(pane, "guard next != state else { return }"), true,
                "左栏(契约): 窄订阅不看每句都发的高频源,值没变不往下发")

    // 广告、口白、封面、拦下的控件。
    expectEqual(sourceHas(pane, "s.title = L10n.t(\"广告中\")")
                && sourceHas(pane, "s.subtitle = s.adBreak ? \"\" : [p.displayArtist, p.displayAlbum].filter { !$0.isEmpty }.joined(separator: \" — \")")
                && sourceHas(pane, "s.adBreak ? \"megaphone.fill\" : \"music.note\""), true,
                "左栏(契约): 广告中歌名写「广告中」、第二行留空、封面换成喇叭")
    expectEqual(sourceHas(pane, "let image = s.adBreak ? nil : (station?.image ?? p.highResArtworkImage ?? p.artworkImage)")
                && sourceHas(pane, "s.title = station.name"), true, "左栏(契约): 封面高清替代优先;电台口白时台名台标顶替")
    expectEqual(sourceHas(pane, "let withheld: Float = s.withheldReason == nil ? 1 : Float(PlaybackCoordinator.withheldControlOpacity)")
                && sourceHas(pane, "case .previous: return s.withheldReason ?? L10n.t(\"上一首\")"), true,
                "左栏(契约): 播放控制被拦下时三键半透明、悬停给原因")
    expectEqual(sourceHas(pane, "s.shuffleShown = mode != nil && options.contains(.shuffle)")
                && sourceHas(pane, "s.repeatShown = mode != nil && options.canRepeat"), true,
                "左栏(契约): 随机 / 循环只在播放器支持时出现")
    expectEqual(sourceHas(pane, "if scrubTrack == state.trackKey, p.durationMs > 0, PlaybackCoordinator.shared.acceptsSeek {")
                && sourceHas(pane, "if c == .progress, !seekable { return nil }"), true,
                "左栏(契约): 进度条只在播放器接受跳转时能拖,拖到一半换了歌松手不跳")
    expectEqual(sourceHas(pane, "case .playPause:\n// 走协调器的乐观回声版:图标、封面缩放点了就动,不等轮询回读。\np.userTogglePlayPause()")
                && sourceHas(pane, "let k: CGFloat = s.isPlaying ? 1 : 0.732"), true,
                "左栏(契约): 播放键走乐观回声;暂停时封面缩到 0.732(同旧窗口 / AM)")
    // 读屏元素要有人持有:现建现扔的 NSAccessibilityElement 一返回就被释放,读屏再问属性只拿到无效元素(屏上验证撞过)。
    let paneChildren = sourceBody("override func accessibilityChildren() -> [Any]? {", in: pane)
    expectEqual(sourceHas(pane, "private var controlElements: [StagePlayerPaneControl: StagePaneAccessibilityElement] = [:]")
                && sourceHas(pane, "if let kept = controlElements[c] {\ne = kept\n} else {\ne = StagePaneAccessibilityElement()")
                && !paneChildren.isEmpty && !paneChildren.contains("StagePaneAccessibilityElement()")
                && sourceHas(pane, "rebuildToolTips()\nrefreshAccessibilityElements()"), true,
                "左栏(契约): 读屏元素按控件留着复用,框和状态在被问子元素时、每次重排后更新")
    let visibility = sourceBody("func setControlsVisible(_ visible: Bool, animated: Bool) {", in: pane)
    let hide = sourceBody("func setControlsHidden(_ hidden: Bool, animated: Bool) {", in: pane)
    expectEqual(sourceHas(pane, "let t = l.title(controlsShown: l.options.showsControls && controlsVisible, showsButtons: showsTitleButtons,")
                && sourceHas(visibility, "placeTitle(state, layout, scale: textScale, animated: animated)")
                && sourceHas(pane, "if t.buttonsShown { hits[.more] = more.insetBy(dx: -4, dy: -6) }")
                && sourceHas(pane, "if t.buttonsShown { hits[.favorite] = star.insetBy(dx: -4, dy: -6) }")
                && sourceHas(pane, "slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)")
                && sourceHas(hide, "rebuildToolTips()") && sourceHas(hide, "refreshAccessibilityElements()")
                && pane.components(separatedBy: "if controlsHidden { return nil }").count == 3, true,
                "左栏(契约): 歌名一行跟播放控制同进退:藏起来时圆钮不接点、读屏里没有,字缓动到封面下居中")
    expectEqual(sourceHas(controller, "menu.addItem(item(L10n.t(favorited ? \"取消喜欢\" : \"喜欢\")) { PlaybackCoordinator.shared.toggleFavorited() })"),
                true, "左栏(契约): 星藏起来时「喜欢」在右键菜单里还有一份(「⋯」本来就是同一份菜单)")
    expectEqual(sourceHas(pane, "override func hitTest(_ point: NSPoint) -> NSView? {")
                && sourceHas(pane, "window?.performDrag(with: event)") && sourceHas(pane, "if let onScroll { onScroll(event) }"), true,
                "左栏(契约): 只在左栏那一块接鼠标,空白处照样拖窗口,滚轮交给歌词")

    // 菜单、设置、预览、截图、闲置。
    expectEqual(sourceHas(controller, "window.pane.menu = menu") && sourceHas(controller, "self.popUpMoreMenu(in: window, below: rect)")
                && sourceHas(controller, "menuNeedsUpdate(menu)"), true, "左栏(契约): 「⋯」和左栏右键弹的是窗口那份菜单")
    expectEqual(sourceHas(controller, "menu.addItem(item(L10n.t(s.lyricsWindowShowsArtwork ? \"隐藏封面\" : \"显示封面\")) {")
                && sourceHas(controller, "menu.addItem(item(L10n.t(s.lyricsWindowShowsControls ? \"隐藏播放控制\" : \"显示播放控制\")) {"),
                true, "左栏(契约): 右键菜单能快速切封面、播放控制")
    for key in ["lyricsWindowShowsArtwork", "lyricsWindowShowsControls", "lyricsWindowControlsAutoHide"] {
        expectEqual(sourceHas(controller, "s.$\(key).map { _ in () }.eraseToAnyPublisher(),")
                    && sourceHas(appSettings, "static let \(key) = \"np:\(key)\"") && sourceHas(telemetry, "(\"\(key)\", \(key)),"),
                    true, "左栏(契约): \(key) 有键、进遥测名单、控制器订阅着(改了当场生效)")
    }
    expectEqual(sourceHas(appSettings, "lyricsWindowShowsArtwork = (defaults.object(forKey: Keys.lyricsWindowShowsArtwork) as? Bool) ?? true")
                && sourceHas(appSettings, "lyricsWindowShowsControls = (defaults.object(forKey: Keys.lyricsWindowShowsControls) as? Bool) ?? true")
                && sourceHas(appSettings, "lyricsWindowControlsAutoHide = (defaults.object(forKey: Keys.lyricsWindowControlsAutoHide) as? Bool) ?? false"),
                true, "左栏(契约): 默认封面、播放控制开,闲置隐藏关")
    expectEqual(sourceHas(settingsView, "Toggle(\"\", isOn: $settings.lyricsWindowShowsArtwork)")
                && sourceHas(settingsView, "Toggle(\"\", isOn: $settings.lyricsWindowShowsControls)")
                && sourceHas(settingsView, "if settings.lyricsWindowShowsControls {")
                && sourceHas(settingsView, "paneOptions: StageLyricsWindowController.paneOptions(from: settings))")
                && sourceHas(search, "case \"lyricsWindow.showsControls\": return s.lyricsWindowShowsControls"), true,
                "左栏(契约): 设置页「布局」组三行(闲置隐藏是播放控制的子行),预览跟着同一份开关")
    expectEqual(sourceHas(quick, "isOn: $settings.lyricsWindowShowsArtwork)") && sourceHas(quick, "isOn: $settings.lyricsWindowShowsControls)"),
                true, "左栏(契约): 菜单栏面板歌词窗口那一格长按能切封面、播放控制")
    expectEqual(sourceHas(preview, "let paneLayout = LyricsWindowPlayerLayout(size: real, options: paneOptions, showsVolume: true)")
                && sourceHas(preview, "scene.setViewport(real, scale: scale, region: paneLayout.lyricsRegion, animated: true)"), true,
                "左栏(契约): 设置页预览按同一份几何画左栏、歌词让位(跟真窗口成比例)")
    expectEqual(sourceHas(window, "let paneCopy = paneLayout.paneVisible ? pane.snapshotLayer(size: size, scale: scale) : nil")
                && sourceHas(offscreen, "scene.setViewport(size, scale: scale, region: region, animated: false)"), true,
                "左栏(契约): debug/snapshot 截图里有左栏(另建一份图层树离屏画),歌词同样让位")
    expectEqual(sourceHas(idle, "LyricsWindowChromeIdle.isVisible(state, now: now)")
                && sourceHas(window, "let on = paneOptions.fadesControlsWhenIdle && pane.isPaneVisible && isVisible")
                && sourceHas(window, "let target: CGFloat = visible || styleMask.contains(.fullScreen) ? 1 : 0"),
                true, "左栏(契约): 闲置隐藏复用 Core 那条规则,只在设置开着、左栏露着时挂上")
    // 调试状态的字典字面量里键不能重复:Swift 运行时遇到重复键直接崩(装机后 `debug/state` 撞过一次)。
    func duplicateKeys(_ body: String) -> [String] {
        var seen: Set<String> = [], dup: [String] = []
        var rest = Substring(body)
        while let q = rest.firstIndex(of: "\"") {
            let after = rest[rest.index(after: q)...]
            guard let end = after.firstIndex(of: "\"") else { break }
            let key = String(after[..<end])
            let tail = after[after.index(after: end)...]
            if tail.hasPrefix(":"), !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber }) {
                if !seen.insert(key).inserted { dup.append(key) }
            }
            rest = tail
        }
        return dup
    }
    let paneDebug = sourceBody("var paneDebugState: [String: Any] {", in: window)
    let sceneDebug = sourceBody("var debugState: [String: Any] {", in: scene)
    expectEqual(paneDebug.isEmpty || sceneDebug.isEmpty, false, "左栏(契约): 读到两处调试状态")
    expectEqual(duplicateKeys(paneDebug) + duplicateKeys(sceneDebug), [], "左栏(契约): 调试状态的字典里没有重复键(重复键运行时直接崩)")
    let catalog = SettingsSearchCatalog.entries.filter { $0.sectionValue == SettingsSearchCatalog.lyricsWindowSectionValue }
    for title in ["显示封面", "显示播放控制", "闲置时隐藏"] {
        expectEqual(catalog.contains { $0.titleKey == title && $0.pathKeys == ["歌词显示", "歌词窗口", "布局"] }, true,
                    "左栏(契约): 设置搜索里有「布局 › \(title)」")
    }
}

/// 19 号文档(16 审计第 34、35、36、42 条和每行一个读屏元素):Core 的解析、参数默认值、调参文件覆盖;App 侧的源码契约。
@MainActor
private func checkAMParityContent() {
    print("\n== 歌词窗口:AM 对齐(署名、自动生成声明、整页、左栏颜色、读屏) ==")
    // ---- 35:「自动生成」标记(聚合 TTML 的 lm:auto、Apple TTML 的 automaticallyCreated)----
    func ttml(translation: String, transliteration: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" xmlns:lm="https://github.com/Yudaotor/lyrimuse/ns/ttml/1" itunes:timing="Line" xml:lang="en">
          <head><metadata><iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
            <translations><translation type="subtitle" xml:lang="zh-Hans" \(translation)><text for="L1">甲</text></translation></translations>
            <transliterations><transliteration xml:lang="en-Latn" \(transliteration)><text for="L1">a</text></transliteration></transliterations>
          </iTunesMetadata></metadata></head>
          <body dur="0:10.000"><div><p begin="0:01.000" end="0:03.000" itunes:key="L1">line one</p></div></body>
        </tt>
        """
    }
    func flags(_ text: String) -> [Bool]? {
        guard let doc = try? StageTTMLParser.parse(text) else { return nil }
        return [doc.translationAutomaticallyCreated, doc.transliterationAutomaticallyCreated]
    }
    expectEqual(flags(ttml(translation: "lm:auto=\"false\"", transliteration: "lm:auto=\"false\"")), [false, false],
                "自动生成(35): lm:auto=false 两份都不是")
    expectEqual(flags(ttml(translation: "lm:auto=\"true\"", transliteration: "")), [true, false],
                "自动生成(35): 聚合 TTML 的 lm:auto=true 记在译文上")
    expectEqual(flags(ttml(translation: "", transliteration: "automaticallyCreated=\"TRUE\"")), [false, true],
                "自动生成(35): Apple TTML 的 automaticallyCreated(不分大小写)记在读音上")
    expectEqual(StageDocument(lines: []).translationAutomaticallyCreated || StageDocument(lines: []).transliterationAutomaticallyCreated,
                false, "自动生成(35): 不知道的(桥接来的文档)默认不是")

    // ---- 34、36、42:参数默认值(AM 的名字)和调参文件覆盖 ----
    let w = StageSurfaceParameters.window
    expectEqual([w.staticTopContentInset, w.staticBottomContentInset], [0.1, 0.25],
                "整页(36): staticTopContentInset / staticBottomContentInset 先用旧窗口那一档")
    expectEqual([w.writtenByFontWeight, w.songwritersNamesFontWeight, w.songwritersTextAlignment], ["semibold", "regular", "auto"],
                "署名(34): 标签中粗、名单常规两种字体,对齐默认跟歌词")
    expectEqual(w.footerFollowsDepth, true, "署名(34): 末尾小字吃景深(同原版的署名行)")
    let c = w.playerPane
    func tier(_ t: StageVibrancyTier) -> [Double] { [t.saturationScale, t.saturationCap, t.brightness, t.minContrast, t.fallbackAlpha] }
    expectEqual(tier(c.subtitle), [0.5, 0.45, 0.85, 0.25, 0.6], "左栏颜色(42): 歌手副行那一档(原版反解)")
    expectEqual(tier(c.time), [0.62, 0.5, 0.68, 0.25, 0.6], "左栏颜色(42): 时间行那一档")
    expectEqual(tier(c.progressFill), [0.5, 0.4, 0.92, -1, 0.85], "左栏颜色(42): 进度已播段那一档(控件,不做对比度保护)")
    expectEqual([c.progressTrackAlpha, c.volumeTrackAlpha, c.volumeFillAlpha, c.volumeIconAlpha], [0.25, 0.2, 0.8, 0.9],
                "左栏颜色(42): 进度轨道白 0.25,音量那一排照原版音量胶囊")
    let override = #"{"window":{"staticBottomContentInset":0.3,"songwritersTextAlignment":"end","playerPane":{"time":{"brightness":0.7}}}}"#
    let merged = StageParameterSet.merged(overrideJSON: Data(override.utf8))
    expectEqual(merged.problems, [], "AM 参数: 调参文件读得进")
    expectEqual([merged.set.window.staticBottomContentInset, merged.set.window.playerPane.time.brightness,
                 merged.set.window.playerPane.time.saturationScale], [0.3, 0.7, 0.62],
                "AM 参数: 调参文件能逐项覆盖(没写的那几项保持默认)")
    expectEqual(merged.set.window.songwritersTextAlignment, "end", "AM 参数: 署名对齐能单独改")

    // ---- App 侧接线(源码契约) ----
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ path: String) -> String { (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    let scene = source("lyrimuse/LyricsStage/StageListScene.swift")
    let host = source("lyrimuse/LyricsStage/StageHostView.swift")
    let pane = source("lyrimuse/LyricsStage/StagePlayerPane.swift")
    let window = source("lyrimuse/LyricsStage/LyricsStageWindow.swift")
    expectEqual([scene, host, pane, window].contains(where: \.isEmpty), false, "AM 对齐(契约): 读到源码")
    expectEqual(sourceHas(scene, "let translation = params.showTranslation && document.hasTranslation && document.translationAutomaticallyCreated")
                && sourceHas(scene, "case (true, true): return L10n.t(\"译文和读音为自动生成\")")
                && sourceHas(scene, "case (true, false): return L10n.t(\"译文为自动生成\")")
                && sourceHas(scene, "case (false, true): return L10n.t(\"读音为自动生成\")"), true,
                "自动生成(35 契约): 屏上画着的译文 / 读音是机器生成的才在末尾写一句")
    expectEqual(sourceHas(scene, "labelFont: Self.footerFont(labelSize, params.writtenByFontWeight)")
                && sourceHas(scene, "textFont: Self.footerFont(size, params.songwritersNamesFontWeight)")
                && sourceHas(scene, "alignment: songwritersAlignment, spacingAfter: size * 0.5)")
                && sourceHas(scene, "switch params.songwritersTextAlignment.lowercased() {"), true,
                "署名(34 契约): 标签、名单各用各的字体,对齐单独一项")
    expectEqual(sourceHas(scene, "let footerDepth = params.depth(distance: footerDistance)")
                && sourceHas(scene, "footerBlurTarget = footerDepth.blurEm * Double(footerFontSize)")
                && sourceHas(scene, "if params.footerFollowsDepth, !scrolling {")
                && sourceHas(scene, "&& footerOpacity.isSettled && footerBlur.isSettled"), true,
                "署名(34 契约): 末尾小字按排在最后一句后面那一行算景深,手动滚动时不糊,停稳要等它")
    expectEqual(scene.components(separatedBy: "keepFraction: 1 - params.staticBottomContentInset").count == 3
                && sourceHas(scene, "top: Double(viewport.height) * params.staticTopContentInset,")
                && !scene.contains("staticTopFraction"), true,
                "整页(36 契约): 上边、下边都从参数来(手动滚动和每帧夹取两处)")
    expectEqual(sourceHas(host, "setAccessibilityRole(.list)") && sourceHas(host, "e.setAccessibilityRole(.staticText)")
                && sourceHas(host, "e.setAccessibilitySelected(line.current)")
                && sourceHas(host, "e.press = { [weak self] i in self?.tapLine(i) }")
                && sourceHas(host, "func tapLine(_ index: Int) {") && sourceHas(host, "onLineClick?(index)\n}")
                && sourceHas(host, "guard !lineElements.isEmpty, NSWorkspace.shared.isVoiceOverEnabled else { return }")
                && sourceHas(host, "NSAccessibility.post(element: self, notification: .selectedChildrenChanged)")
                && sourceHas(scene, "current: !isStatic && active.contains(i), pressable: !isStatic))"), true,
                "读屏(契约): 每行一个元素,正在唱的标选中、换行时告诉读屏(只在读屏开着时),按一下跳过去,整页不能按")
    expectEqual(sourceHas(pane, "subtitleLayer.show(s.subtitle, font: Self.subtitleFont, color: Self.vibrantColor(colors.subtitle, tint: tint),")
                && sourceHas(pane, "barFill.backgroundColor = Self.vibrantColor(colors.progressFill, tint: tint).cgColor")
                && pane.components(separatedBy: "let color = Self.vibrantColor(colors.time, tint: tint)").count == 3
                && sourceHas(pane, "guard let tint, tint.saturation > 0.01 else { return NSColor(white: 1, alpha: CGFloat(tier.fallbackAlpha)) }")
                && !pane.contains("plusLighter"), true,
                "左栏颜色(42 契约): 副行、时间、已播段按背景色调染色(普通混合),没有色调时退回半透明白")
    expectEqual(sourceHas(pane, "p.$windowBackgroundLayers.map { _ in () }.eraseToAnyPublisher(),")
                && sourceHas(window, "pane.colorsProvider = { [weak self] in self?.host.listScene?.params.playerPane }")
                && sourceHas(window, "pane.tintsWithBackground = on"), true,
                "左栏颜色(42 契约): 色调跟着背景烘焙走,颜色档来自调参文件,动态背景关着时不染色")
}
