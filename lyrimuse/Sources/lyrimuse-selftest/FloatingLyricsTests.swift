import CoreGraphics
import Foundation
import LyrimuseCore

// 新悬浮歌词(歌词舞台,`FloatingLyricsController`)的纯逻辑:按屏幕记住的位置、面板 frame、吸附、拖完存哪一份、旧位置迁移、
// 设置叠到参数表,以及几条接线契约(⇧⌘F 默认快捷键、位置键不随备份走、旧悬浮歌词的键登记为废弃)。
// 由 `runOverlayTests` 调用(「overlay」组)。

@MainActor
func runFloatingLyricsChecks() {
    typealias G = StageOverlayGeometry
    typealias P = StageOverlayPlacement
    // 内置屏的真实可见区(Dock 在底部占掉 70pt,菜单栏 37pt)。
    let builtIn = CGRect(x: 0, y: 70, width: 1470, height: 853)
    let external = CGRect(x: 1470, y: 0, width: 2560, height: 1415)
    let size = CGSize(width: 954, height: 372)

    // ---- 默认位置:水平居中、内容底边在可见区底往上 10% ----
    do {
        let p = P.defaultPlacement(bottomFraction: 0.1)
        expectEqual([p.snappedX, p.snappedY, p.anchorsTop], [true, true, false], "悬浮歌词位置: 默认吸附在中线和默认高度,贴底")
        let f = G.panelFrame(for: p, visible: builtIn, size: size, bottomInset: 21, topInset: 54, defaultBottomFraction: 0.1)
        expectEqual(f.midX, builtIn.midX, "悬浮歌词位置: 默认面板水平居中")
        expectEqual(abs((f.minY + 21) - (builtIn.minY + builtIn.height * 0.1)) <= 1, true, "悬浮歌词位置: 内容底边在默认高度")
        // 吸附着的位置换了可见区(Dock 换边、分辨率)照样居中、照样在默认高度。
        let wide = CGRect(x: 0, y: 0, width: 1728, height: 1079)
        let g = G.panelFrame(for: p, visible: wide, size: size, bottomInset: 21, topInset: 54, defaultBottomFraction: 0.1)
        expectEqual(g.midX, wide.midX, "悬浮歌词位置: 换了可见区,吸附着的照样居中")
        // 不吸附时按比例:中点 25%,换屏后还在 25%。
        let q = P(centerX: 0.25, edgeY: 0.3, anchorsTop: false, snappedX: false, snappedY: false)
        let h = G.panelFrame(for: q, visible: external, size: size, bottomInset: 21, topInset: 54, defaultBottomFraction: 0.1)
        expectEqual(abs(h.midX - (external.minX + external.width * 0.25)) <= 1, true, "悬浮歌词位置: 不吸附时中点按可见区比例")
        // 贴顶:内容顶边落在存的比例上,面板往下长。
        let t = P(centerX: 0.5, edgeY: 0.9, anchorsTop: true, snappedX: true, snappedY: false)
        let tf = G.panelFrame(for: t, visible: builtIn, size: size, bottomInset: 21, topInset: 54, defaultBottomFraction: 0.1)
        expectEqual(abs((tf.maxY - 54) - (builtIn.minY + builtIn.height * 0.9)) <= 1, true, "悬浮歌词位置: 贴顶时内容顶边在存的位置")
        // 面板不出可见区左右;锚边夹在可见区里(拖不丢)。
        let far = P(centerX: 1.4, edgeY: -0.5, anchorsTop: false, snappedX: false, snappedY: false)
        let ff = G.panelFrame(for: far, visible: builtIn, size: size, bottomInset: 21, topInset: 54, defaultBottomFraction: 0.1)
        expectEqual([ff.maxX <= builtIn.maxX + 0.5, ff.minX >= builtIn.minX - 0.5, ff.minY + 21 >= builtIn.minY - 0.5], [true, true, true],
                    "悬浮歌词位置: 存坏了的位置也夹回可见区")
    }

    // ---- 吸附 ----
    do {
        expectEqual(G.snapX(builtIn.midX + 11, visible: builtIn, threshold: 12).snapped, true, "悬浮歌词吸附: 离中线 11pt 吸过去")
        expectEqual(G.snapX(builtIn.midX + 11, visible: builtIn, threshold: 12).x, builtIn.midX, "悬浮歌词吸附: 吸过去就在中线上")
        expectEqual(G.snapX(builtIn.midX - 30, visible: builtIn, threshold: 12).snapped, false, "悬浮歌词吸附: 离得远不吸")
        let target = builtIn.minY + builtIn.height * 0.1
        expectEqual(G.snapY(target + 8, visible: builtIn, defaultBottomFraction: 0.1, threshold: 12, anchorsTop: false).snapped, true,
                    "悬浮歌词吸附: 底边靠近默认高度时吸过去")
        expectEqual(G.snapY(target + 8, visible: builtIn, defaultBottomFraction: 0.1, threshold: 12, anchorsTop: true).snapped, false,
                    "悬浮歌词吸附: 贴顶排时没有默认高度可吸")
    }

    // ---- 拖完松手存哪一份 ----
    do {
        let screens = [builtIn, external]
        // 拖到外接屏下半:存在外接屏,贴底,中点按外接屏比例。
        let panel = CGRect(x: 2000, y: 100, width: 954, height: 372)
        let content = CGRect(x: 2200, y: 121, width: 500, height: 40)
        let r = G.placementAfterDrag(panelFrame: panel, contentFrame: content, bottomInset: 21, topInset: 54, anchorsTopNow: false,
                                     snappedX: false, snappedY: false, screens: screens)
        expectEqual(r?.screen, 1, "悬浮歌词拖动: 落在字所在的那块屏")
        expectEqual(r.map { abs($0.placement.centerX - Double((panel.midX - external.minX) / external.width)) < 1e-6 }, true,
                    "悬浮歌词拖动: 水平存面板中点的比例")
        expectEqual(r?.placement.anchorsTop, false, "悬浮歌词拖动: 下半屏贴底")
        // 拖到上半屏:换成贴顶,锚边取字此刻的顶边(换方向那一下字不动)。
        let highPanel = CGRect(x: 300, y: 600, width: 954, height: 372)
        let highContent = CGRect(x: 500, y: 830, width: 400, height: 40)
        let up = G.placementAfterDrag(panelFrame: highPanel, contentFrame: highContent, bottomInset: 21, topInset: 54, anchorsTopNow: false,
                                      snappedX: true, snappedY: true, screens: screens)
        expectEqual(up?.placement.anchorsTop, true, "悬浮歌词拖动: 拖到上半屏换成贴顶")
        expectEqual(up.map { abs(($0.placement.edgeY * Double(builtIn.height) + Double(builtIn.minY)) - Double(highContent.maxY)) < 1e-6 },
                    true, "悬浮歌词拖动: 换成贴顶时锚边是字的顶边")
        expectEqual(up?.placement.snappedY, false, "悬浮歌词拖动: 贴顶时不记竖直吸附")
        // 一块屏都不沾(拖出屏外):落到最近的那块。
        let off = G.placementAfterDrag(panelFrame: CGRect(x: -2000, y: 300, width: 954, height: 372),
                                       contentFrame: CGRect(x: -1800, y: 321, width: 300, height: 40), bottomInset: 21, topInset: 54,
                                       anchorsTopNow: false, snappedX: false, snappedY: false, screens: screens)
        expectEqual(off?.screen, 0, "悬浮歌词拖动: 拖出屏外时归到最近的屏")
    }

    // ---- 旧悬浮歌词的位置迁过来 ----
    do {
        // 旧键「x,顶边」+ 宽 434:窗口在内置屏中线附近 → 记成吸附居中。
        let m = G.migratedPlacement(legacyAnchor: "\(Double(builtIn.midX) - 217 + 5),972.0", legacyWidth: 434,
                                    screens: [builtIn, external], snapThreshold: 24)
        expectEqual(m?.screen, 0, "悬浮歌词迁移: 旧位置所在的那块屏")
        expectEqual(m?.placement.snappedX, true, "悬浮歌词迁移: 离中线不到吸附距离的当作居中")
        expectEqual(G.migratedPlacement(legacyAnchor: "nonsense", legacyWidth: 434, screens: [builtIn], snapThreshold: 24) == nil, true,
                    "悬浮歌词迁移: 存坏了的旧位置不迁")
        expectEqual(G.migratedPlacement(legacyAnchor: "-9000,-9000", legacyWidth: 434, screens: [builtIn], snapThreshold: 24) == nil, true,
                    "悬浮歌词迁移: 一块屏都不沾的旧位置不迁(用默认位置)")
    }

    // ---- 面板尺寸:宽跟屏幕走,高按字号定、封顶 ----
    do {
        let s = G.panelSize(visible: builtIn, fontSize: 30, maxWidthFraction: 0.62, paddingEm: 0.7, capacityEm: 11, maxHeightFraction: 0.45)
        expectEqual(s.width, (builtIn.width * 0.62 + 42).rounded(), "悬浮歌词面板: 宽 = 栏宽 + 两边阴影留白")
        expectEqual(s.height, (30 * 11 + 42).rounded(), "悬浮歌词面板: 高 = 字号 × 容量 + 留白")
        let big = G.panelSize(visible: builtIn, fontSize: 64, maxWidthFraction: 0.9, paddingEm: 0.7, capacityEm: 11, maxHeightFraction: 0.45)
        expectEqual(big.height, (builtIn.height * 0.45).rounded(), "悬浮歌词面板: 大字号时高度封顶在可见高的比例")
        expectEqual(big.width <= builtIn.width, true, "悬浮歌词面板: 宽不超过可见区")
    }

    // ---- 设置叠到参数表 ----
    do {
        let base = StageParameterSet().overlay
        let defaults = FloatingLyricsStyle().applied(to: base)
        expectEqual([defaults.fixedFontSize, defaults.overlay.maxWidthFraction, Double(defaults.overlay.maxRowsPerLine)],
                    [30, 0.62, 2], "悬浮歌词设置: 默认 30pt、屏宽 62%、一句最多折两行")
        expectEqual([defaults.lineTextAlignment == .center, defaults.overlay.duetSplit, defaults.overlay.nextLinePreview == "auto"],
                    [true, true, true], "悬浮歌词设置: 默认居中、对唱分左右、下一句在没有译文时显示")
        expectEqual(defaults.overlay.shadowStrength, base.overlay.shadowStrength, "悬浮歌词设置: 默认阴影强度就是调参值")
        var style = FloatingLyricsStyle()
        style.fontSize = 500
        style.lineSpacing = 2
        style.duetLayout = .color
        style.shadow = .strong
        style.unsungOpacity = 0
        style.nextLine = .off
        style.maxRows = 9
        let p = style.applied(to: base)
        expectEqual(p.fixedFontSize, FloatingLyricsStyle.fontSizeRange.upperBound, "悬浮歌词设置: 字号夹进范围")
        expectEqual([p.overlay.rowSpacing, p.translationSpacing], [base.overlay.rowSpacing * 2, base.translationSpacing * 2],
                    "悬浮歌词设置: 行距是乘在调参值上的倍数")
        expectEqual([p.overlay.duetSplit, p.overlay.duetTintColor.isEmpty], [false, false], "悬浮歌词设置: 用颜色区分时不分左右、给第二位换色")
        expectEqual(abs(p.overlay.shadowStrength - base.overlay.shadowStrength * 1.35) < 1e-9, true, "悬浮歌词设置: 加强是 1.35 倍")
        expectEqual(p.selectedUpcomingTextAlpha, FloatingLyricsStyle.unsungOpacityRange.lowerBound, "悬浮歌词设置: 未唱不透明度夹进范围")
        expectEqual([p.overlay.nextLinePreview, String(p.overlay.maxRowsPerLine)], ["off", "3"], "悬浮歌词设置: 下一句、最多折行照传(夹到 3)")
        expectEqual(FloatingLyricsStyle.steppedFontSize(from: 30, direction: 1), 32, "悬浮歌词字号快捷键: 一档 2pt")
        expectEqual(FloatingLyricsStyle.steppedFontSize(from: 64, direction: 1), 64, "悬浮歌词字号快捷键: 到上限不再大")
        // 调参文件照样能改悬浮窗专有的几项(合并按键深合并)。
        let merged = StageParameterSet.merged(overrideJSON: Data(#"{"overlay": {"overlay": {"nextLinePreview": "always", "maxRowsPerLine": 3}}}"#.utf8))
        expectEqual([merged.set.overlay.overlay.nextLinePreview, String(merged.set.overlay.overlay.maxRowsPerLine)], ["always", "3"],
                    "悬浮歌词设置: 调参文件能改下一句和最多折行")
    }

    // ---- 译文、读音、下一句的大小:相对主句字号的比例(08 章 §10) ----
    do {
        let base = StageParameterSet().overlay
        expectEqual([FloatingLyricsStyle.defaultTranslationScale, FloatingLyricsStyle.defaultTransliterationScale,
                     FloatingLyricsStyle.defaultNextLineScale],
                    [base.translationFontScale, base.transliterationFontScale, base.overlay.nextLineScale],
                    "悬浮歌词字号: 译文、读音、下一句的默认比例就是参数表原来写死的值(0.62 / 0.58 / 0.7)")
        let defaults = FloatingLyricsStyle().applied(to: base)
        expectEqual([defaults.translationFontScale, defaults.transliterationFontScale, defaults.overlay.nextLineScale,
                     defaults.overlay.capacityEm],
                    [base.translationFontScale, base.transliterationFontScale, base.overlay.nextLineScale, base.overlay.capacityEm],
                    "悬浮歌词字号: 默认设置叠上去,三个比例和面板容量逐位不变(老用户看到的字和面板高度不变)")
        var style = FloatingLyricsStyle()
        style.translationScale = 0.8
        style.transliterationScale = 0.5
        style.nextLineScale = 0.9
        let p = style.applied(to: base)
        expectEqual([p.translationFontScale, p.transliterationFontScale, p.overlay.nextLineScale], [0.8, 0.5, 0.9],
                    "悬浮歌词字号: 三个比例照设置叠上去(译文、读音的字号按它们定,预览行按下一句的比例缩放)")
        let grown = base.overlay.capacityEm * (1 + 0.8 + 0.5 + 0.9) / (1 + 0.62 + 0.58 + 0.7)
        expectEqual(abs(p.overlay.capacityEm - grown) < 1e-9, true, "悬浮歌词字号: 调大了面板按「主句 + 译文 + 读音 + 下一句」的总高照比例加高")
        var small = FloatingLyricsStyle()
        small.translationScale = 0.4
        small.transliterationScale = 0.4
        small.nextLineScale = 0.4
        expectEqual(small.applied(to: base).overlay.capacityEm, base.overlay.capacityEm, "悬浮歌词字号: 调小了面板不跟着变矮(只增不减)")
        var wild = FloatingLyricsStyle()
        wild.translationScale = 5
        wild.transliterationScale = .nan
        wild.nextLineScale = 0.1
        let w = wild.applied(to: base)
        expectEqual([w.translationFontScale, w.transliterationFontScale, w.overlay.nextLineScale],
                    [1, FloatingLyricsStyle.defaultTransliterationScale, 0.4], "悬浮歌词字号: 夹进 40%…100%,不是有限数时用默认值")
        expectEqual([FloatingLyricsStyle.defaultTranslationScale, FloatingLyricsStyle.defaultTransliterationScale,
                     FloatingLyricsStyle.defaultNextLineScale].map { FloatingLyricsStyle.secondaryScale(percent: $0 * 100) == $0 },
                    [true, true, true], "悬浮歌词字号: 默认比例在滑杆 2% 的格子上,读出来再存回去逐位相等(碰一下滑杆不会改掉默认值)")
        expectEqual(FloatingLyricsStyle.secondaryScale(percent: 73.1), 0.74, "悬浮歌词字号: 滑杆值吸到最近的 2%")

        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ rel: String) -> String {
            (try? String(contentsOf: sources.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        let setParameters = sourceBody("func setParameters(_ p: StageSurfaceParameters) {", in: src("lyrimuse/LyricsStage/StageOverlayScene.swift"))
        expectEqual([sourceHas(setParameters, "liveOnly.overlay.nextLineScale = params.overlay.nextLineScale"),
                     sourceHas(setParameters, "liveOnly.overlay.capacityEm = params.overlay.capacityEm"),
                     setParameters.contains("liveOnly.translationFontScale"), setParameters.contains("liveOnly.transliterationFontScale")],
                    [true, true, false, false],
                    "悬浮歌词字号: 下一句比例、面板容量每帧现读不重建;译文、读音要重新栅格化,跟字号一样重建(设置页滑杆节流提交)")
        let controller = src("lyrimuse/LyricsStage/FloatingLyricsController.swift")
        expectEqual(["settings.$floatingLyricsTranslationScale", "settings.$floatingLyricsTransliterationScale",
                     "settings.$floatingLyricsNextLineScale", "translationScale: s.floatingLyricsTranslationScale",
                     "transliterationScale: s.floatingLyricsTransliterationScale", "nextLineScale: s.floatingLyricsNextLineScale"]
                        .allSatisfy { sourceHas(controller, $0) }, true,
                    "悬浮歌词字号: 三项设置接进样式,改了当场换参数(真悬浮歌词和设置页预览读同一份)")
        let appSettings = src("lyrimuse/Settings/AppSettings.swift")
        let config = src("lyrimuse/Settings/ConfigPortability.swift")
        expectEqual([["?? FloatingLyricsStyle.defaultTranslationScale", "?? FloatingLyricsStyle.defaultTransliterationScale",
                      "?? FloatingLyricsStyle.defaultNextLineScale"].allSatisfy { sourceHas(appSettings, $0) },
                     ["floatingLyricsTranslationScale", "floatingLyricsTransliterationScale", "floatingLyricsNextLineScale"]
                        .contains { config.contains($0) }],
                    [true, false], "悬浮歌词字号: AppSettings 的兜底值就是 Core 的默认比例;三个键随配置导出(np: 前缀,不在机器专属名单里)")
        expectEqual(sourceHas(src("lyrimuse/LyricsStage/FloatingLyricsPreview.swift"),
                              "(\"v1\", L10n.t(\"这里是一句歌词示例\"), nil, L10n.t(\"这里是读音示例\"))"), true,
                    "设置页预览: 第三句带读音、不带译文,默认「无译文时」也露出下一句,三种大小在预览里都看得到")
    }

    // ---- 接线契约 ----
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ rel: String) -> String {
            (try? String(contentsOf: sources.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        let hotkeys = src("lyrimuse/Settings/GlobalHotkeys.swift")
        expectEqual([sourceHas(hotkeys, "self.init(action.rawValue, default: action.defaultShortcut)"),
                     sourceHas(hotkeys, "case .toggleOverlay: return KeyboardShortcuts.Shortcut(.f, modifiers: [.command, .shift])"),
                     sourceHas(hotkeys, "KeyboardShortcuts.onKeyUp(for: KeyboardShortcuts.Name(action))")],
                    [true, true, true], "悬浮歌词快捷键: 显示/隐藏默认 ⇧⌘F,全 App 只经一个入口造快捷键名(撞键检查不会跟自己撞)")
        let config = src("lyrimuse/Settings/ConfigPortability.swift")
        expectEqual(["FloatingLyricsController.placementsKey", "FloatingLyricsController.homeScreenKey",
                     "FloatingLyricsController.migratedKey"].allSatisfy { sourceHas(config, $0) }, true,
                    "悬浮歌词位置: 每块屏记的位置是这台机器的,不随备份走")
        expectEqual(["np:overlayFadeOnHover", "np:overlayDragNeedsLongPress", "np:overlayShowHoverControls", "np:overlayPlacementMode",
                     "np:overlayShowsTitleWhenNoLyrics", "np:overlayNextLineArrangement", "np:overlayTextOpacity",
                     "np:overlayControlsBelowCard", "np:hasShownOverlayDragHint"].allSatisfy {
                        sourceHas(sourceBody("static let obsoleteDefaultsKeys: Set<String> = [", in: config), "\"\($0)\"")
                     }, true, "旧悬浮歌词退役: 没人读的键登记为废弃,启动时清掉")
        let controller = src("lyrimuse/LyricsStage/FloatingLyricsController.swift")
        expectEqual([sourceHas(controller, "NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)"),
                     sourceHas(controller, "AppSettings.shared.floatingLyricsSnapsToCenter"),
                     sourceHas(controller, "defaults.removeObject(forKey: \"np:overlayPositionTop\")")],
                    [true, true, true], "悬浮歌词: 吸附时触控板给对齐反馈、吸附可关、旧位置迁完就删")
        let runner = src("lyrimuse/Settings/LyrimuseActionRunner.swift")
        expectEqual([sourceHas(runner, "FloatingLyricsController.shared.setVisible(on ?? !AppSettings.shared.classicOverlayEnabled)"),
                     runner.contains("LyricsOverlayWindowController")],
                    [true, false], "悬浮歌词: 快捷键 / 深链开关走新悬浮歌词,旧控制器不再有人调")
    }
}
