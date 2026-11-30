import CoreGraphics
import Foundation
import LyrimuseCore

// 歌词窗口左栏「播放器」(封面、歌名、进度条、播放控制、音量):Core 的几何(`LyricsWindowPlayerLayout`)、歌词栏让位
// (`StageColumnLayout`)、设置开关组合与断点;App 侧接线的源码契约(左栏图层树、进度条交给 Core Animation、窄订阅、
// 右键菜单、设置、预览、截图)。由 main.swift 的注册表按组调用。

private func r1(_ x: CGFloat) -> Double { (Double(x) * 10).rounded() / 10 }
/// 比例保留三位小数。
private func ratio(_ x: CGFloat, _ w: CGFloat) -> Double { (Double(x / w) * 1000).rounded() / 1000 }

@MainActor
func runLyricsWindowPaneTests() {
    checkPaneGeometry()
    checkPaneOptions()
    checkColumnRegion()
    checkPaneContracts()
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
    expectEqual(narrowFont, w.minFontSize, "歌词栏: 640pt 宽时右栏的字号落在下限(20pt)")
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
