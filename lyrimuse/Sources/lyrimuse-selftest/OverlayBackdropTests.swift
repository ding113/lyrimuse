import CoreGraphics
import Foundation
import LyrimuseCore

// 悬浮歌词「随背景自动调整」阴影:读数 → 倍数的策略(单调、各基准背景上的输出、标定出的下限)、亮度网格和读数、
// 读数区、平滑(滞回、变强马上变弱要确认、缓动不跳)、取样器什么时候跑 / 停 / 多快、屏幕录制授权的状态、调试深链,
// 加几条接线契约(只排除悬浮歌词自己、从不自己弹授权框、「截屏时隐藏」开着照样取样、改了就重建过滤器)。见 13 章。

@MainActor
func runOverlayBackdropTests() {
    typealias R = StageReadability
    func reading(_ mean: Double, _ bright: Double, std: Double = 0, texture: Double = 0) -> R.BackdropReading {
        R.BackdropReading(meanLuminance: mean, luminanceStdDev: std, brightLuminance: bright, texture: texture)
    }
    func shadow(_ r: R.BackdropReading) -> R.AdaptiveShadow { R.adaptiveShadow(for: r, allowsDarkText: false) }
    func near(_ a: Double, _ b: Double, _ tol: Double = 0.015) -> Bool { abs(a - b) <= tol }

    // ---- 策略:单调 ----
    do {
        var lastTight = 0.0, lastWide = 0.0, monotonic = true
        for i in 0...100 {
            let l = Double(i) / 100
            let s = shadow(reading(l, l))
            if s.tightAlphaScale < lastTight - 1e-9 || s.wideAlphaScale < lastWide - 1e-9 { monotonic = false }
            lastTight = s.tightAlphaScale
            lastWide = s.wideAlphaScale
        }
        expectEqual(monotonic, true, "自适应阴影策略: 背景越亮,两层倍数都不减")
        var texMonotonic = true
        for l in [0.0, 0.03, 0.2, 0.5, 1.0] {
            var t0 = 0.0, w0 = 0.0
            for k in 0...40 {
                let s = shadow(reading(l, l, texture: Double(k) / 200))
                if s.tightAlphaScale < t0 - 1e-9 || s.wideAlphaScale < w0 - 1e-9 { texMonotonic = false }
                t0 = s.tightAlphaScale
                w0 = s.wideAlphaScale
            }
        }
        expectEqual(texMonotonic, true, "自适应阴影策略: 背景越花,两层倍数都不减")
        // 平均和亮部取大的那个:平均更亮的读数(不该出现,但别因此变弱)也按平均算。
        expectEqual(shadow(reading(0.6, 0.2)).tightAlphaScale >= shadow(reading(0.2, 0.2)).tightAlphaScale, true,
                    "自适应阴影策略: 亮部读数偏低时按平均兜住")
        let p = R.AdaptivePolicy.standard
        var bounded = true
        for l in stride(from: 0.0, through: 1.0, by: 0.05) {
            for t in stride(from: 0.0, through: 0.5, by: 0.05) {
                let s = shadow(reading(l, l, std: 0.3, texture: t))
                if s.tightAlphaScale < p.minScale || s.tightAlphaScale > p.maxTight || s.wideAlphaScale < p.minScale
                    || s.wideAlphaScale > p.maxWide || s.prefersDarkText { bounded = false }
            }
        }
        expectEqual(bounded, true, "自适应阴影策略: 倍数夹在上下限里,悬浮歌词不建议换深色字")
        expectEqual(shadow(reading(.nan, .infinity, texture: .nan)).tightAlphaScale.isFinite, true, "自适应阴影策略: 坏读数不出 NaN")
        // 旧接口的「很亮很平建议深色字」只是建议:允许时照旧给,悬浮歌词传 false 不用它。
        expectEqual([R.adaptiveShadow(for: reading(0.95, 0.95)).prefersDarkText, shadow(reading(0.95, 0.95)).prefersDarkText],
                    [true, false], "自适应阴影策略: 深色字建议默认不启用(悬浮歌词关掉)")
    }

    // ---- 策略:基准背景上的输出(可读性台标定,13 章 §4) ----
    do {
        // 网格读数取自可读性台(按面积平均那一种):纯黑、纯白、50% 灰、高频纹理、深色代码编辑器、终端、白底文档、树叶。
        // 可读性台的「50% 灰」是 `CGColor(gray: 0.5)`(Gamma 2.2 的灰)画进 sRGB 画布,线性亮度 0.287,不是 0.214。
        let black = shadow(reading(0, 0)), white = shadow(reading(1, 1)), grey = shadow(reading(0.287, 0.287))
        let texture = shadow(reading(0.358, 0.371, std: 0.01, texture: 0.008))
        let code = shadow(reading(0.019, 0.034, std: 0.01, texture: 0.014))
        let terminal = shadow(reading(0.022, 0.036, std: 0.01, texture: 0.044))
        let document = shadow(reading(0.86, 1, std: 0.09, texture: 0.032))
        let foliage = shadow(reading(0.087, 0.152, std: 0.04, texture: 0.079))
        expectEqual([near(black.tightAlphaScale, 0.25), near(black.wideAlphaScale, 0.25)], [true, true],
                    "自适应阴影 纯黑: 0.25 倍(暗而平,明显减轻)")
        expectEqual([near(white.tightAlphaScale, 1.15), near(white.wideAlphaScale, 1.15)], [true, true], "自适应阴影 纯白: 1.15 倍(加强)")
        expectEqual(near(grey.tightAlphaScale, 0.71, 0.02), true, "自适应阴影 50% 灰: 约 0.71 倍")
        expectEqual([near(texture.tightAlphaScale, 0.80, 0.02), near(texture.wideAlphaScale, 0.84, 0.02)], [true, true],
                    "自适应阴影 高频纹理(被缩成一片灰): 约 0.80 / 0.84")
        expectEqual(code.tightAlphaScale <= 0.32, true, "自适应阴影 深色代码编辑器: 不超过 0.32(暗底稀疏的字,照样干净)")
        expectEqual(near(terminal.tightAlphaScale, 0.57, 0.02), true, "自适应阴影 终端(暗底满屏亮字): 纹理兜底到约 0.57")
        expectEqual([near(document.tightAlphaScale, 1.15), document.wideAlphaScale > 1.25], [true, true],
                    "自适应阴影 白底文档: 贴字 1.15,大范围那层再加")
        // 下限:可读性台扫出来的「两层一起乘多少,必读字 p10 才 ≥ 3.3」(13 章 §3 的表),策略每种都要给够。
        let need: [(String, R.AdaptiveShadow, Double)] = [("纯白", white, 0.95), ("50% 灰", grey, 0.49), ("高频纹理", texture, 0.80),
                                                          ("终端", terminal, 0.56), ("树叶", foliage, 0.61), ("白底文档", document, 0.93)]
        for (name, s, n) in need {
            expectEqual(min(s.tightAlphaScale, s.wideAlphaScale) >= n - 0.005, true, "自适应阴影 \(name): 不低于扫出来的 p10 3.3 所需 \(n)")
        }
        // 「阴影」那一档照样乘:柔和 < 标准 < 加强。
        expectEqual([FloatingLyricsShadow.soft.multiplier < 1, FloatingLyricsShadow.strong.multiplier > 1], [true, true],
                    "自适应阴影: 「阴影」的柔和 / 加强仍是乘在上面的倍数")
        // 柔和乘完不低于读得清的底线(可读性台:柔和时纯白 2.74 → 3.14、终端 2.68 → 3.12、高频纹理 2.19 → 3.15);
        // 暗底照样更轻;标准、加强不受底线影响。
        let soft = FloatingLyricsShadow.soft.multiplier, strong = FloatingLyricsShadow.strong.multiplier
        func eff(_ r: R.BackdropReading, _ k: Double) -> Double { R.adaptiveShadow(for: r, preset: k, allowsDarkText: false).tightAlphaScale * k }
        let p = R.AdaptivePolicy.standard
        expectEqual([eff(reading(1, 1), soft) >= 0.92 - 1e-9, eff(reading(0.022, 0.036, texture: 0.044), soft) >= 0.51,
                     eff(reading(0.358, 0.371, texture: 0.008), soft) >= 0.78 - 1e-9],
                    [true, true, true], "自适应阴影 柔和: 纯白、终端、高频纹理上垫到底线")
        expectEqual([eff(reading(0, 0), soft) < eff(reading(0, 0), 1), eff(reading(0.287, 0.287), soft) < eff(reading(0.287, 0.287), 1)],
                    [true, true], "自适应阴影 柔和: 暗底、中灰上照样比标准轻")
        expectEqual([near(eff(reading(1, 1), 1), 1.15), near(eff(reading(1, 1), strong), 1.15 * strong)], [true, true],
                    "自适应阴影: 标准、加强不受底线影响")
        var floorMonotonic = true, last = -1.0
        for i in 0...100 {
            let f = p.floor(at: Double(i) / 100, texture: 0)
            if f < last - 1e-9 { floorMonotonic = false }
            last = f
        }
        var underStandard = true
        for i in 0...100 {
            let l = Double(i) / 100
            for t in [0.0, 0.02, 0.05, 0.1] where p.floor(at: pow(l, 1 / 2.2), texture: t) > shadow(reading(l, l, texture: t)).tightAlphaScale + 1e-9 {
                underStandard = false
            }
        }
        expectEqual([floorMonotonic, underStandard], [true, true], "自适应阴影: 底线随亮度不减,而且总在标准那一档下面")
    }

    // ---- 亮度网格与读数 ----
    do {
        func grid(_ w: Int, _ h: Int, _ f: (Int, Int) -> Float) -> StageBackdropGrid {
            StageBackdropGrid(width: w, height: h, luminance: (0..<(w * h)).map { f($0 % w, $0 / w) })!
        }
        let flat = grid(16, 8) { _, _ in 0.3 }.reading(in: nil)!
        expectEqual([near(flat.meanLuminance, 0.3, 1e-4), near(flat.brightLuminance, 0.3, 1e-4), flat.luminanceStdDev < 1e-4,
                     flat.texture < 1e-6, flat.cells == 128], [true, true, true, true, true], "背景网格: 一片平的读数")
        let split = grid(16, 8) { x, _ in x < 8 ? 1 : 0 }
        let whole = split.reading(in: nil)!
        expectEqual([near(whole.meanLuminance, 0.5, 1e-4), near(whole.brightLuminance, 1, 1e-4), near(whole.luminanceStdDev, 0.5, 1e-3)],
                    [true, true, true], "背景网格: 左白右黑,亮部看白的那一半")
        let left = split.reading(in: CGRect(x: 0, y: 0, width: 0.5, height: 1))!
        let right = split.reading(in: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))!
        expectEqual([near(left.meanLuminance, 1, 1e-4), near(right.brightLuminance, 0, 1e-4), left.cells == 64], [true, true, true],
                    "背景网格: 只算读数区里的格子")
        let tiny = split.reading(in: CGRect(x: 0.01, y: 0.01, width: 0.001, height: 0.001))!
        expectEqual(tiny.cells >= 4, true, "背景网格: 读数区太小时至少取 2 × 2 格")
        let checker = grid(16, 8) { x, y in (x + y) % 2 == 0 ? 1 : 0 }.reading(in: nil)!
        expectEqual(checker.texture > 0.9, true, "背景网格: 一格一格黑白相间,纹理满格")
        // 纹理按感知亮度:暗底上的浅色细节也算花。
        let darkDetail = grid(16, 8) { x, _ in x % 2 == 0 ? 0.05 : 0 }.reading(in: nil)!
        // 横向一格 0.05 一格 0(线性亮度),竖向不变:线性亮度里相邻差的平均只有 0.026,按感知亮度是 0.13。
        expectEqual(darkDetail.texture > 0.1, true, "背景网格: 暗处的明暗变化按感知亮度算,不被线性亮度压没")
        // 像素顺序:纯红 → 0.2126,BGRA / RGBA 各按各的。
        let red = StageBackdropGrid.fromPixels([255, 0, 0, 255], width: 1, height: 1, order: .rgba)!
        let redBGRA = StageBackdropGrid.fromPixels([0, 0, 255, 255], width: 1, height: 1, order: .bgra)!
        expectEqual([near(Double(red.luminance[0]), 0.2126, 1e-3), near(Double(redBGRA.luminance[0]), 0.2126, 1e-3)], [true, true],
                    "背景网格: BGRA(ScreenCaptureKit)和 RGBA(自己画的图)都按 sRGB 换线性亮度")
        let rows: [UInt8] = [255, 255, 255, 255, 9, 9, 9, 9, 0, 0, 0, 255, 9, 9, 9, 9]
        let padded = rows.withUnsafeBytes { StageBackdropGrid.fromPixels($0, width: 1, height: 2, bytesPerRow: 8, order: .bgra) }!
        expectEqual([near(Double(padded.luminance[0]), 1, 1e-3), near(Double(padded.luminance[1]), 0, 1e-3)], [true, true],
                    "背景网格: 行尾有填充字节时按 bytesPerRow 走")
        expectEqual(StageBackdropGrid(width: 2, height: 2, luminance: [0, 1]) == nil, true, "背景网格: 尺寸对不上不建")
        let size = StageBackdropGrid.gridSize(panel: CGSize(width: 954, height: 372), fontSize: 30)
        expectEqual([size.width, size.height], [64, 25], "背景网格: 默认面板约每格半个字,64 × 25(几十 × 十几)")
        let huge = StageBackdropGrid.gridSize(panel: CGSize(width: 2400, height: 900), fontSize: 16)
        let small = StageBackdropGrid.gridSize(panel: CGSize(width: 120, height: 40), fontSize: 30)
        expectEqual([huge.width <= 128, huge.height <= 48, small.width >= 8, small.height >= 4], [true, true, true, true],
                    "背景网格: 最多 128 × 48、最少 8 × 4")
    }

    // ---- 读数区 ----
    do {
        var zone = StageBackdropInkZone(memorySeconds: 12)
        let a = CGRect(x: 100, y: 200, width: 300, height: 40), b = CGRect(x: 60, y: 200, width: 420, height: 40)
        expectEqual(zone.note(a, now: 0), true, "读数区: 第一句出现,区域变了")
        expectEqual(zone.note(a.offsetBy(dx: 1, dy: 0), now: 0.5), false, "读数区: 差 1pt 不算变")
        expectEqual(zone.note(b, now: 4), true, "读数区: 更长的一句伸出去,马上并进来")
        expectEqual(zone.zone(now: 4), a.union(b), "读数区: 最近几句的框并起来")
        expectEqual(zone.note(a, now: 8), false, "读数区: 换回短句,区域不缩(换句时阴影不跟着变)")
        _ = zone.note(a, now: 17)
        expectEqual(zone.zone(now: 17), a, "读数区: 12 秒前的长句过期后才缩回来")
        zone.reset()
        expectEqual(zone.zone(now: 18) == nil, true, "读数区: 清空")
    }

    // ---- 平滑:滞回、变强马上、变弱要确认、缓动 ----
    do {
        func s(_ t: Double, _ w: Double? = nil) -> R.AdaptiveShadow { R.AdaptiveShadow(tightAlphaScale: t, wideAlphaScale: w ?? t) }
        var f = StageAdaptiveShadowFilter()
        f.ingest(s(1.03), now: 0)
        expectEqual(f.target.tight, 1, "阴影平滑: 差不到 0.05 的读数不理(不抖)")
        f.ingest(s(1.2), now: 0.5)
        expectEqual(f.target.tight, 1.2, "阴影平滑: 变强下一张读数就抬上去")
        f.ingest(s(0.5), now: 1.0)
        expectEqual(f.target.tight, 1.2, "阴影平滑: 变弱先挂着")
        f.ingest(s(0.7), now: 1.5)
        expectEqual(f.target.tight, 1.2, "阴影平滑: 确认期内还不降")
        f.ingest(s(0.6), now: 1.95)
        expectEqual(f.target.tight, 0.7, "阴影平滑: 连着 0.9s 都说可以弱,降到这期间最强的那个")
        f.ingest(s(0.3), now: 2.0)
        f.ingest(s(0.72), now: 2.5)
        f.step(dt: 0.016, now: 3.0)
        expectEqual(f.target.tight, 0.7, "阴影平滑: 确认期内回到原来附近,不降")
        f.ingest(s(0.3), now: 4.0)
        f.step(dt: 0.016, now: 5.0)
        expectEqual(f.target.tight, 0.3, "阴影平滑: 画面不动不再送读数时,按时间确认")

        var g = StageAdaptiveShadowFilter()
        g.snap(to: s(1))
        g.ingest(s(0.4), now: 0)
        g.step(dt: 0.016, now: 1.0)
        var values: [Double] = []
        var t = 1.0
        for _ in 0..<240 {
            t += 1.0 / 60
            g.step(dt: 1.0 / 60, now: t)
            values.append(g.current.tight)
        }
        let jumps = zip(values, values.dropFirst()).map { abs($0 - $1) }.max() ?? 1
        expectEqual([values.first! > 0.95, jumps < 0.04, values.allSatisfy { $0 >= 0.4 - 1e-6 && $0 <= 1 + 1e-6 }, g.isSettled],
                    [true, true, true, true], "阴影平滑: 变弱是缓过去的(每帧变化 < 0.04,不越过目标),4 秒内停稳")
        var up = StageAdaptiveShadowFilter()
        up.snap(to: s(0.4))
        up.ingest(s(1.2), now: 0)
        var down = StageAdaptiveShadowFilter()
        down.snap(to: s(1.2))
        down.ingest(s(0.4), now: 0)
        down.step(dt: 0, now: 1)
        var upAt: Double?, downAt: Double?
        for k in 1...180 {
            let dt = 1.0 / 60
            up.step(dt: dt, now: Double(k) * dt)
            down.step(dt: dt, now: 1 + Double(k) * dt)
            if upAt == nil, up.current.tight >= 1.16 { upAt = Double(k) * dt }
            if downAt == nil, down.current.tight <= 0.44 { downAt = Double(k) * dt }
        }
        expectEqual([upAt.map { $0 < 0.6 } ?? false, downAt.map { $0 > (upAt ?? 0) } ?? false], [true, true],
                    "阴影平滑: 变强(约 0.4s)比变弱(约 0.8s)快")
        var r = StageAdaptiveShadowFilter()
        r.snap(to: s(0.3))
        r.release(now: 0)
        expectEqual(r.target.tight, 1, "阴影平滑: 关掉 / 没权限时缓回固定强度")
    }

    // ---- 取样器:什么时候跑、停下来阴影怎么办 ----
    do {
        typealias S = StageBackdropSampling
        let ok = S.Conditions(enabled: true, permissionGranted: true, overlayOnScreen: true, hasLyrics: true)
        expectEqual(S.stopReason(ok) == nil, true, "取样器: 开着、有权限、在屏上、有歌词就跑")
        func with(_ change: (inout S.Conditions) -> Void) -> S.StopReason? {
            var c = ok
            change(&c)
            return S.stopReason(c)
        }
        expectEqual([with { $0.enabled = false }, with { $0.permissionGranted = false }, with { $0.overlayOnScreen = false },
                     with { $0.hasLyrics = false }, with { $0.screenHidden = true }, with { $0.screenSaverRunning = true },
                     with { $0.fakeReading = true }],
                    [.disabled, .noPermission, .overlayHidden, .noLyrics, .screenHidden, .screenSaver, .fakeReading],
                    "取样器: 关掉 / 没授权 / 藏起来 / 没歌词 / 锁屏熄屏 / 屏保 / 假读数时都停")
        expectEqual(with { $0.enabled = false; $0.permissionGranted = false }, .disabled, "取样器: 关着时先报关着(不提权限)")
        expectEqual(S.StopReason.allCases.filter { S.holdsLastShadow($0) },
                    [.fakeReading, .screenHidden, .screenSaver, .overlayHidden, .noLyrics],
                    "取样器: 换歌、藏起来、锁屏时留着最后的强度;关掉、没权限时缓回固定强度")
        expectEqual(S.noLyricsHoldSeconds, 20, "取样器: 状态句最多留 20 秒")
    }

    // ---- 取样节奏 ----
    do {
        var c = StageBackdropCadence()
        expectEqual(c.interval(now: 0), 0.5, "取样节奏: 平时约 2Hz")
        c.trigger(now: 10)
        expectEqual([c.interval(now: 10.1), c.interval(now: 10.7)], [0.1, 0.5], "取样节奏: 挪窗、换屏、换前台 App 时立刻补,撑 0.6s")
        let r = reading(0.2, 0.3, texture: 0.02)
        for k in 0...6 { c.frame(r, now: 20 + Double(k)) }
        expectEqual(c.interval(now: 30), 1.0, "取样节奏: 连着 6 张差不多,放到 1s")
        for k in 7...16 { c.frame(r, now: 20 + Double(k)) }
        expectEqual(c.interval(now: 40), 2.0, "取样节奏: 连着 16 张差不多,放到 2s")
        c.frame(reading(0.9, 1), now: 41)
        expectEqual(c.interval(now: 41), 0.5, "取样节奏: 画面一变回到 2Hz")
    }

    // ---- 屏幕录制授权 ----
    do {
        typealias A = ScreenRecordingAuthorization
        expectEqual([A.resolve(preflight: true, tcc: 1, requestedBefore: true), A.resolve(preflight: false, tcc: 0, requestedBefore: true),
                     A.resolve(preflight: false, tcc: 1, requestedBefore: false), A.resolve(preflight: false, tcc: 2, requestedBefore: false),
                     A.resolve(preflight: false, tcc: 2, requestedBefore: true), A.resolve(preflight: false, tcc: nil, requestedBefore: false),
                     A.resolve(preflight: false, tcc: nil, requestedBefore: true)],
                    [.granted, .needsRelaunch, .denied, .notDetermined, .denied, .notDetermined, .unknown],
                    "屏幕录制授权: 公开 API 为准,TCC 分出没问过 / 关着 / 打开了但要重开")
        expectEqual([A.granted.action, A.notDetermined.action, A.needsRelaunch.action, A.denied.action, A.unknown.action],
                    [nil, .request, .relaunch, .openSettings, .openSettings],
                    "屏幕录制授权: 没问过才弹系统框,问过就开系统设置那一页")
    }

    // ---- 设置叠到参数表 ----
    do {
        expectEqual([FloatingLyricsStyle().applied(to: .overlaySurface).overlay.adaptiveShadow,
                     FloatingLyricsStyle(adaptiveShadow: false).applied(to: .overlaySurface).overlay.adaptiveShadow],
                    [true, false], "随背景自动调整: 默认开,关掉时参数表跟着关")
        expectEqual(StageSurfaceParameters.overlaySurface.overlay.adaptiveShadow, false, "随背景自动调整: 调参表本身默认不开(只认设置)")
    }

    // ---- 调试深链 ----
    do {
        func link(_ s: String) -> LyrimuseDeepLink? { URL(string: s).flatMap { LyrimuseDeepLink(url: $0, scheme: "lyrimuse") } }
        expectEqual(link("lyrimuse://debug/overlay-backdrop?mean=0.9&bright=1&std=0.05&texture=0.03"),
                    .debug(.overlayBackdrop(mean: 0.9, bright: 1, std: 0.05, texture: 0.03)), "深链 overlay-backdrop: 假读数")
        expectEqual(link("lyrimuse://debug/overlay-backdrop?mean=0.4"), .debug(.overlayBackdrop(mean: 0.4, bright: 0.4, std: 0, texture: 0)),
                    "深链 overlay-backdrop: 只给 mean 时亮部 = 平均")
        expectEqual(link("lyrimuse://debug/overlay-backdrop?preset=white"), .debug(.overlayBackdrop(mean: 1, bright: 1, std: 0, texture: 0)),
                    "深链 overlay-backdrop: 预设")
        expectEqual([link("lyrimuse://debug/overlay-backdrop?windows=12,34"), link("lyrimuse://debug/overlay-backdrop?off=1"),
                     link("lyrimuse://debug/overlay-backdrop?adaptive=0")],
                    [.debug(.overlayBackdropWindows([12, 34])), .debug(.overlayBackdropOff), .debug(.overlayBackdropAdaptive(on: false))],
                    "深链 overlay-backdrop: 只读几扇窗 / 撤掉 / 临时关掉自适应")
        expectEqual([link("lyrimuse://debug/overlay-backdrop"), link("lyrimuse://debug/overlay-backdrop?mean=2"),
                     link("lyrimuse://debug/overlay-backdrop?mean=x"), link("lyrimuse://debug/overlay-backdrop?preset=nope"),
                     link("lyrimuse://debug/overlay-backdrop?windows=a")], [nil, nil, nil, nil, nil],
                    "深链 overlay-backdrop: 什么都没带、超出 0…1、不是数、认不出的预设、窗口号不是数都不认")
        let values: [LyrimuseDeepLink] = [.debug(.overlayBackdrop(mean: 0.25, bright: 0.5, std: 0.1, texture: 0.04)),
                                          .debug(.overlayBackdropWindows([7, 8])), .debug(.overlayBackdropOff),
                                          .debug(.overlayBackdropAdaptive(on: true))]
        for v in values {
            let url = v.url(scheme: "lyrimuse")
            expectEqual(url.flatMap { LyrimuseDeepLink(url: $0, scheme: "lyrimuse") }, v, "深链 overlay-backdrop 往返: \(url?.absoluteString ?? "nil")")
        }
    }

    // ---- 接线契约 ----
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ rel: String) -> String { (try? String(contentsOf: sources.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
        let sampler = src("lyrimuse/LyricsStage/FloatingLyricsBackdropSampler.swift")
        expectEqual([sourceHas(sampler, "excludingWindows: overlay.map { [$0] } ?? []"),
                     sourceHas(sampler, "config.sourceRect = g.sourceRect"),
                     sourceHas(sampler, "config.width = g.gridWidth"),
                     sampler.contains("SCScreenshotManager.capture"), sampler.contains("writePNG"), sampler.contains("FileIO.write")],
                    [true, true, true, false, false, false],
                    "取样器: 低帧率流、只取悬浮歌词那一块缩成网格、只排除悬浮歌词自己,不截图、不写盘")
        let permission = src("lyrimuse/Settings/ScreenRecordingPermission.swift")
        let request = "CGRequestScreenCaptureAccess()"
        let callers = ["lyrimuse/LyricsStage/FloatingLyricsController.swift", "lyrimuse/LyricsStage/FloatingLyricsBackdropSampler.swift",
                       "lyrimuse/AppDelegate.swift"].filter { src($0).contains(request) || src($0).contains("requestIfNeededForUserToggle") }
        expectEqual(sourceHas(sourceBody("func handleAction() {", in: permission), request) && callers.isEmpty, true,
                    "屏幕录制授权: 只在用户点按钮 / 拨开关时请求,取样器和控制器从不自己弹框")
        let settingsRow = src("lyrimuse/UI/FloatingLyricsSettings.swift")
        expectEqual(sourceHas(settingsRow, "if on { screenRecording.requestIfNeededForUserToggle() }"), true,
                    "随背景自动调整: 拨开开关时没授权才请求")
        let controller = src("lyrimuse/LyricsStage/FloatingLyricsController.swift")
        expectEqual([sourceHas(sourceBody("settings.$hideDuringScreenCapture.removeDuplicates().sink", in: controller), "self.backdrop.restart()"),
                     sourceHas(sampler, "SCContentFilter(display: display, excludingWindows: overlay.map { [$0] } ?? [])")],
                    [true, true], "取样器: 「截屏时隐藏」开着照样取样(悬浮歌词不进可分享内容,不用排除),改了就重建过滤器")
        let appSettings = src("lyrimuse/Settings/AppSettings.swift")
        expectEqual([sourceHas(appSettings, "(defaults.object(forKey: Keys.floatingLyricsAdaptiveShadow) as? Bool) ?? true"),
                     FloatingLyricsStyle.defaultAdaptiveShadow], [true, true],
                    "随背景自动调整: AppSettings 的默认值(功能清单按它核)跟 Core 的默认值一致,都是开")
        let config = src("lyrimuse/Settings/ConfigPortability.swift")
        let machineLocal = sourceBody("private static let machineLocalDefaultsKeys: Set<String> = [", in: config)
        expectEqual([sourceHas(machineLocal, "\"np:screenRecordingEverGranted\""), sourceHas(machineLocal, "ScreenRecordingPermission.requestedKey"),
                     machineLocal.contains("floatingLyricsAdaptiveShadow")], [true, true, false],
                    "随背景自动调整: 授权记忆是这台机器的;开关本身随配置走")
    }
}
