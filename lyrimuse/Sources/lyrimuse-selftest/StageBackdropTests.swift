import CoreGraphics
import Foundation
import ImageIO
import LyrimuseCore
import Metal
import simd

// 歌词舞台的 Metal 背景(Core 的 StageBackdrop*):参数默认值与调参文件、几何与公转、扭曲、模糊核、调色链、
// 过渡状态机、封面缩图、uniform 布局,以及跟 AM 对齐的几项(20-am-parity-backdrop.md:宽窄分档、模糊之后的网格扭曲、
// 换歌的起转时刻、暗 / 亮系数)。有 Metal 设备时再运行时编着色器、离屏画帧,对照 CPU 镜像:uniform 逐字段
// 读回、纯色封面整屏等于调色链(边缘不发暗)、旋转 pass 的几何、过渡途中换封面画面连续、连续换封面合并、
// 新旧两张各按各的转角、网格扭曲在扭曲量为 0 时不动。
// 设了 LYRIMUSE_STAGE_BACKDROP_SHOTS=<目录> 时,另把 LYRIMUSE_STAGE_BACKDROP_ARTWORK(目录或冒号分隔的文件)里的
// 封面画成 PNG,连同旧版 AMBackdrop 的同一时刻,调参对比用;不设不碰磁盘。
func runStageBackdropTests() {
    let p = StageBackdropParameters.macOS
    func near(_ a: Double, _ b: Double, _ tolerance: Double = 1e-9) -> Bool { abs(a - b) <= tolerance }
    func near(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ tolerance: Double = 1e-9) -> Bool {
        abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
    }
    func near(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ tolerance: Double) -> Bool {
        abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance && abs(a.z - b.z) <= tolerance
    }

    // ---- 参数:字段照 Music.app 的 uniform,默认值是 macOS 拟合的那一套 ----
    do {
        expectEqual(p.models.map(\.halfSide), [1.4, 0.7, 0.7], "背景参数: 三份副本半边长 1.4 / 0.7 / 0.7")
        expectEqual(p.models.map(\.timeScale), [240, 140, 180], "背景参数: 周期按 macOS 取 240 / 140 / 180 秒")
        expectEqual(p.models.map(\.timeScale), AMBackdrop.layers.map(\.period), "背景参数: 周期跟 AMBackdrop 是同一套")
        expectEqual(p.models.map(\.parent), [nil, nil, 0], "背景参数: 第三份跟着第一份公转")
        expectEqual(p.models.map { [$0.offsetX, $0.offsetY] }, AMBackdrop.layers.map { [$0.dx, $0.dy] },
                    "背景参数: 副本偏移跟 AMBackdrop 一致")
        expectEqual([p.saturation, p.whiteScrimAlpha, p.blackScrimAlpha], [2.4, 0.1, 0.35],
                    "背景参数: 提饱和 2.4、混白 0.1、压黑 0.35")
        expectEqual(p.clockwise, true, "背景参数: 顺时针转")
        expectEqual([p.floor, p.ceiling], [0, 1], "背景参数: macOS 默认不夹输出")
        expectEqual(p.framesPerSecond, 30, "背景参数: 30fps 上限")
        expectEqual(p.artworkSide, 128, "背景参数: 封面缩到 128²")
        // 跟 AM 对齐的几项(20-am-parity-backdrop.md,审计第 43–47 条)。
        expectEqual([p.portraitSaturation, p.portraitBlurSigmaPoints, p.orientationAspect], [2.0, 85, 1.0],
                    "背景参数: 窄窗口那一档饱和 2.0、σ 85 点,宽 / 高过 1 算宽窗口")
        expectEqual(p.blurSigmaPoints, 120, "背景参数: 宽窗口那一档 σ 120 点")
        expectEqual([p.meshWarpTimeScale, p.meshWarpStrength, p.meshWarpLandscapeTextureScale, p.meshWarpPortraitTextureScale],
                    [5, 1, 0.8, 1], "背景参数: 模糊之后的网格扭曲 10 秒一个来回、宽窗口取中间 80%")
        expectEqual([p.meshWarpColumns, p.meshWarpRows], [9, 9], "背景参数: 控制点 9 × 9")
        expectEqual(p.meshWarpAmplitude, 0, "背景参数: 模糊之前那层正弦位移默认关")
        expectEqual(p.textureTransitionDuration, 0.5, "背景参数: 换封面 0.5 秒")
        expectEqual(p.textureTransitionEasesInOut, false, "背景参数: 换封面线性")
        expectEqual([p.phasePerTrack, p.followsAppAppearance], [true, true], "背景参数: 换歌按歌名定转角、暗 / 亮系数跟 App 外观")
        expectEqual(p.trackPhaseCycleSeconds, AMBackdrop.cycle, "背景参数: 起转时刻按原版对 5040 秒取余")
        expectEqual(p.factorForLightMode, 0.8333, "背景参数: 亮色压黑系数 0.8333(Lyricify 0.333 / 0.4)")
        let shades = (0..<3).map { (1 - p.blackScrimAlpha) * (1 - Double($0) * p.modelShadeStep) }
        expectEqual(zip(shades, AMBackdrop.layers.map(\.darken)).allSatisfy { near($0, $1, 1e-3) }, true,
                    "背景参数: 压黑 × 逐份加深对上 AMBackdrop 的 0.65 / 0.6425 / 0.635")
        expectEqual(p.sanitized(), p, "背景参数: 默认值夹一遍不变")
    }

    // ---- 调参文件:写了哪个键改哪个,models 按下标合并 ----
    do {
        let json = #"{"saturation": 2.0, "models": [{}, {"timeScale": 70}], "floor": 0.07, "bogus": 1}"#
        let overrides = StageBackdropOverrides(data: Data(json.utf8))
        expectEqual(overrides?.unknownKeys, ["bogus"], "调参文件: 报出不认识的键")
        let q = overrides?.applied(to: .macOS)
        expectEqual(q?.saturation, 2.0, "调参文件: 写了的键覆盖")
        expectEqual(q?.models[1].timeScale, 70, "调参文件: models 按下标只改写了的字段")
        expectEqual(q?.models[1].halfSide, 0.7, "调参文件: 同一份没写的字段不动")
        expectEqual(q?.models[0], p.models[0], "调参文件: 空对象那一份不动")
        expectEqual(q?.models[2], p.models[2], "调参文件: 没写到的下标留底稿的")
        expectEqual(q?.floor, 0.07, "调参文件: floor 覆盖")
        expectEqual(q?.whiteScrimAlpha, 0.1, "调参文件: 没写的键保持默认")
        var base = StageBackdropParameters()
        base.whiteScrimAlpha = 0.2
        expectEqual(overrides?.applied(to: base)?.whiteScrimAlpha, 0.2, "调参文件: 盖在哪套底稿上,没写的就留哪套的")
        let detach = StageBackdropOverrides(data: Data(#"{"models": [{}, {}, {"parent": null}]}"#.utf8))
        expectEqual(detach?.applied(to: .macOS)?.models[2].parent, nil, "调参文件: parent 写 null 取消公转")
        let parity = StageBackdropOverrides(data: Data(#"{"portraitSaturation": 2.2, "meshWarpStrength": 0, "textureTransitionEasesInOut": true, "phasePerTrack": false}"#.utf8))
        let r = parity?.applied(to: .macOS)
        expectEqual(parity?.unknownKeys, [], "调参文件: 跟 AM 对齐的新参数都认得")
        expectEqual([r?.portraitSaturation, r?.meshWarpStrength], [2.2, 0], "调参文件: 窄窗口饱和、扭曲强度能覆盖")
        expectEqual([r?.textureTransitionEasesInOut, r?.phasePerTrack], [true, false], "调参文件: 过渡曲线、换歌转角能覆盖")
        let typo = StageBackdropOverrides(data: Data(#"{"saturation": "high"}"#.utf8))
        expectEqual(typo != nil && typo?.applied(to: .macOS) == nil, true, "调参文件: 类型不对整份不套")
        expectEqual(StageBackdropOverrides(data: Data("[1, 2]".utf8)) == nil, true, "调参文件: 顶层不是对象不认")
        expectEqual(StageBackdropOverrides(data: Data("{".utf8)) == nil, true, "调参文件: 坏 JSON 不认")
        let periods = StageBackdropOverrides(data: Data(#"{"models": [{"timeScale": 120}, {"timeScale": 70}, {"timeScale": 90}]}"#.utf8))
        expectEqual(periods?.applied(to: .macOS)?.models.map(\.timeScale), [120, 70, 90], "调参文件: 一行改成 iOS 的周期")
        expectEqual(StageBackdropTuning.fileURL.lastPathComponent, "lyrimuse-stage-backdrop.json", "调参文件: 文件名")

        var wild = StageBackdropParameters()
        wild.saturation = .nan
        wild.floor = 0.5
        wild.ceiling = 0.2
        wild.models = [p.models[0]]
        wild.framesPerSecond = 1000
        wild.neutralTop = [2]
        wild.artworkSide = 4
        let s = wild.sanitized()
        expectEqual(s.saturation, p.saturation, "参数夹范围: 非有限数回默认")
        expectEqual(s.ceiling >= s.floor, true, "参数夹范围: ceiling 不低于 floor")
        expectEqual(s.models.count, 3, "参数夹范围: 副本补齐 3 份")
        expectEqual(s.framesPerSecond, 120, "参数夹范围: 帧率最多 120")
        expectEqual(s.neutralTop, p.neutralTop, "参数夹范围: 颜色不是 3 个分量回默认")
        expectEqual(s.artworkSide, 16, "参数夹范围: 封面边长至少 16")
        var cycle = p
        cycle.models[0].parent = 2
        cycle.models[1].parent = 1
        expectEqual(cycle.sanitized().models.map(\.parent), [nil, nil, 0], "参数夹范围: parent 只能指向前面的副本")
    }

    // ---- 几何:单位空间 = 长边一半为 1;副本先在单位空间里转好,再拉成视图比例 ----
    do {
        let size = CGSize(width: 1000, height: 600)
        let scale = StageBackdropGeometry.viewScale(viewSize: size)
        expectEqual(near(scale, SIMD2(1, 1000.0 / 600)), true, "背景几何: viewMatrix 把单位空间拉到 NDC(宽窗口 x 不缩)")
        expectEqual(near(StageBackdropGeometry.viewScale(viewSize: CGSize(width: 400, height: 900)), SIMD2(900.0 / 400, 1)),
                    true, "背景几何: 竖窗按长边(高)铺")
        let m0 = StageBackdropGeometry.modelTransform(model: 0, time: 0, parameters: p)
        expectEqual(near(m0.apply(SIMD2(1, 0)), SIMD2(1.4, 0)), true, "背景几何: 第一份居中、半边长 1.4")
        let c2 = StageBackdropGeometry.modelTransform(model: 2, time: 60, parameters: p).apply(SIMD2(0, 0))
        expectEqual(near(c2, SIMD2(0.7, -0.7), 1e-9), true, "背景几何: 第三份跟着第一份公转(240 秒一圈,60 秒顺时针四分之一)")
        // 跟 AMBackdrop.placement(CA 版的几何)逐层逐时刻对:中心、总转角。
        var agree = true
        for t in stride(from: 0.0, through: 900, by: 37.5) {
            for i in 0..<3 {
                let legacy = AMBackdrop.placement(layer: i, viewSize: size, time: t)
                let m = StageBackdropGeometry.modelTransform(model: i, time: t, parameters: p)
                let center = m.apply(SIMD2(0, 0)) * 500 + SIMD2(500, 300)
                let angle = atan2(m.m10, m.m00)
                let delta = remainder(angle - legacy.angle, 2 * Double.pi)
                if !near(center, SIMD2(Double(legacy.center.x), Double(legacy.center.y)), 1e-6) || abs(delta) > 1e-9
                    || !near(hypot(m.m00, m.m10) * 500, legacy.halfSide, 1e-9) { agree = false }
            }
        }
        expectEqual(agree, true, "背景几何: 三份副本每一刻的中心、转角、尺寸跟 AMBackdrop.placement 一致")
        var inverseOK = true
        for t in [0.0, 13.7, 1234.5] {
            for i in 0..<3 {
                let m = StageBackdropGeometry.modelTransform(model: i, time: t, parameters: p)
                guard let inv = m.inverse else { inverseOK = false; continue }
                for v in [SIMD2(0.3, -0.8), SIMD2(1, 1), SIMD2(-2, 0.5)] where !near(inv.apply(m.apply(v)), v, 1e-12) {
                    inverseOK = false
                }
            }
        }
        expectEqual(inverseOK, true, "背景几何: 逆变换对得回去")
        let late = StageBackdropGeometry.spinAngle(model: 1, time: 1e9 + 35, parameters: p)
        expectEqual(late.isFinite && late <= 0 && late > -2 * Double.pi, true, "背景几何: 跑很久转角仍在一圈之内")
        expectEqual(near(StageBackdropGeometry.spinAngle(model: 1, time: 35, parameters: p), -Double.pi / 2), true,
                    "背景几何: 140 秒一圈,35 秒顺时针 90°")
        var ccw = p
        ccw.clockwise = false
        expectEqual(near(StageBackdropGeometry.spinAngle(model: 1, time: 35, parameters: ccw), Double.pi / 2), true,
                    "背景几何: clockwise = false 反过来转")
        // 宽窗口四角永远在第一份(1.4 > 角到中心的 1.166)里;正方形窗口转到 45° 时角上露出来,要靠底图。
        var cornersCovered = true
        for t in stride(from: 0.0, to: 240, by: 0.5) {
            for corner in [SIMD2(1.0, 0.6), SIMD2(-1.0, 0.6), SIMD2(1.0, -0.6), SIMD2(-1.0, -0.6)]
            where StageBackdropGeometry.topLayer(atUnit: corner, time: t, parameters: p).model == nil {
                cornersCovered = false
            }
        }
        expectEqual(cornersCovered, true, "背景几何: 宽窗口四角一直盖在副本下面")
        expectEqual(StageBackdropGeometry.topLayer(atUnit: SIMD2(-1, -1), time: 30, parameters: p).model == nil, true,
                    "背景几何: 正方形窗口第一份转到 45° 时左下角露出来,由 aspect-fill 底图补")
        let hit = StageBackdropGeometry.topLayer(atUnit: SIMD2(0.7, -0.7), time: 60, parameters: p)
        expectEqual(hit.model, 2, "背景几何: 后叠的副本盖在先叠的上面")
        expectEqual(near(StageBackdropGeometry.textureCoordinate(quad: SIMD2(-1, 1)), SIMD2(0, 0)), true,
                    "背景几何: 方块左上角对封面纹理 (0, 0)")
        expectEqual(near(StageBackdropGeometry.ndc(texelX: 0, y: 0, width: 4, height: 2), SIMD2(-0.75, 0.5)), true,
                    "背景几何: 纹素中心的 NDC,行 0 在上")
    }

    // ---- 模糊之前那层正弦位移(默认关,打开时):低频、有界、平滑、时间尺度 ----
    do {
        var w = p
        w.meshWarpAmplitude = 0.07
        let ph = StageBackdropWarp.phases(time: 12, parameters: w)
        expectEqual(StageBackdropWarp.displacement(atUnit: SIMD2(0.3, 0.2), phases: ph, parameters: p), SIMD2(0, 0),
                    "背景扭曲: 默认幅度 0,不动")
        var bounded = true, smooth = true
        let slope = w.meshWarpAmplitude * w.meshWarpFrequency * 2.1
        for t in stride(from: 0.0, to: 300, by: 7.3) {
            let phases = StageBackdropWarp.phases(time: t, parameters: w)
            if !(0..<(2 * Double.pi)).contains(phases.x) || !(0..<(2 * Double.pi)).contains(phases.w) { bounded = false }
            for x in stride(from: -1.2, through: 1.2, by: 0.3) {
                for y in stride(from: -1.2, through: 1.2, by: 0.3) {
                    let u = SIMD2(x, y)
                    let d = StageBackdropWarp.displacement(atUnit: u, phases: phases, parameters: w)
                    if abs(d.x) > w.meshWarpAmplitude + 1e-12 || abs(d.y) > w.meshWarpAmplitude + 1e-12 { bounded = false }
                    let e = StageBackdropWarp.displacement(atUnit: u + SIMD2(0.01, 0.01), phases: phases, parameters: w)
                    if simd_length(e - d) > slope * 0.01 * 1.5 { smooth = false }
                }
            }
        }
        expectEqual(bounded, true, "背景扭曲: 位移不超过 meshWarpAmplitude,相位在一圈之内")
        expectEqual(smooth, true, "背景扭曲: 低频(相邻点位移差受空间频率约束)")
        var slow = w
        slow.meshWarpTimeScale = w.meshWarpTimeScale * 2
        expectEqual(StageBackdropWarp.phases(time: 40, parameters: slow), StageBackdropWarp.phases(time: 20, parameters: w),
                    "背景扭曲: meshWarpTimeScale 翻倍,扭得慢一半")
        let far = StageBackdropWarp.phases(time: 1e9, parameters: w)
        expectEqual([far.x, far.y, far.z, far.w].allSatisfy { $0.isFinite && $0 >= 0 && $0 < 2 * Double.pi }, true,
                    "背景扭曲: 跑很久相位仍有效")
    }

    // ---- 模糊之后的网格扭曲(审计第 44 条):B 样条、三角波往返、自己生成的控制点不折叠不出界 ----
    do {
        typealias W = StageBackdropMeshWarp
        var basisOK = true
        for t in stride(from: 0.0, through: 1, by: 0.05) {
            let b = W.basis(t)
            if !near(b.x + b.y + b.z + b.w, 1, 1e-12) || [b.x, b.y, b.z, b.w].contains(where: { $0 < -1e-15 }) { basisOK = false }
        }
        expectEqual(basisOK, true, "网格扭曲: B 样条基函数非负、和为 1")
        let n = 9
        let constant = [SIMD2<Double>](repeating: SIMD2(0.03, -0.02), count: n * n)
        expectEqual(near(W.displacement(at: SIMD2(0.37, 0.81), offsets: constant, columns: n, rows: n), SIMD2(0.03, -0.02), 1e-12), true,
                    "网格扭曲: 控制点都一样时处处是那个位移")
        // 控制点按线性函数取值时,四邻都在网格里的那一段(uv 1/8…7/8)原样还原 —— 下标和 uv 对得上。
        let linear = (0..<(n * n)).map { k in SIMD2(0.1 * Double(k % n) / Double(n - 1), -0.05 * Double(k / n) / Double(n - 1)) }
        var linearOK = true
        for x in stride(from: 0.13, through: 0.87, by: 0.0925) {
            for y in stride(from: 0.13, through: 0.87, by: 0.0925)
            where !near(W.displacement(at: SIMD2(x, y), offsets: linear, columns: n, rows: n), SIMD2(0.1 * x, -0.05 * y), 1e-12) {
                linearOK = false
            }
        }
        expectEqual(linearOK, true, "网格扭曲: 线性的控制点在网格内部还原成同一个线性位移(行 0 在上,列 0 在左)")
        expectEqual(W.displacement(at: SIMD2(0.5, 0.5), offsets: constant, columns: 1, rows: n), SIMD2(0, 0), "网格扭曲: 网格不对时不动")

        expectEqual([W.phase(time: 0, timeScale: 5), W.phase(time: 2.5, timeScale: 5), W.phase(time: 7.5, timeScale: 5)].map {
            ($0 * 1e9).rounded() / 1e9
        }, [0.5, 0, 1], "网格扭曲: 三角波 acos(sin(πt/5))/π:0 秒在中间、2.5 秒原样、7.5 秒扭满")
        expectEqual(stride(from: 0.0, to: 20, by: 0.7).allSatisfy { near(W.phase(time: $0, timeScale: 5), W.phase(time: $0 + 10, timeScale: 5), 1e-9) },
                    true, "网格扭曲: 10 秒一个来回")
        let lateWarp = W.phase(time: 1e9 + 2.5, timeScale: 5)
        expectEqual(lateWarp.isFinite && (0...1).contains(lateWarp), true, "网格扭曲: 跑很久相位仍在 0…1")
        expectEqual([W.mix(time: 2.5, parameters: p), W.mix(time: 7.5, parameters: p)].map { ($0 * 1e9).rounded() / 1e9 }, [0, 1],
                    "网格扭曲: smoothstep 之后乘强度")
        let x6 = W.phase(time: 6, timeScale: 5)
        expectEqual(near(W.mix(time: 6, parameters: p), x6 * x6 * (3 - 2 * x6), 1e-12), true, "网格扭曲: 扭曲量 = smoothstep(相位)")
        var off = p
        off.meshWarpStrength = 0
        expectEqual(W.mix(time: 7.5, parameters: off), 0, "网格扭曲: 强度 0 不扭")
        let uv = SIMD2(0.3, 0.7)
        let grid = W.offsets(columns: n, rows: n, amplitude: p.meshWarpDisplacement, edgePush: p.meshWarpEdgePush)
        expectEqual(near(W.textureCoordinate(screen: uv, mix: 0, textureScale: 1, offsets: grid, columns: n, rows: n), uv, 1e-12), true,
                    "网格扭曲: 扭曲量 0、整张取时原样")
        expectEqual(near(W.textureCoordinate(screen: SIMD2(0.5, 0.5), mix: 0, textureScale: 0.8, offsets: grid, columns: n, rows: n),
                         SIMD2(0.5, 0.5), 1e-12)
                    && near(W.textureCoordinate(screen: SIMD2(0, 1), mix: 0, textureScale: 0.8, offsets: grid, columns: n, rows: n),
                            SIMD2(0.1, 0.9), 1e-12), true, "网格扭曲: 宽窗口只取模糊面中间 80%")
        // 自己生成的那份数据在扭满时:取样点不出模糊面(边上只往里收)、不折叠(雅可比行列式处处为正)、幅度落在
        // Lyricify 横屏预设的范围(位移均方根 0.10–0.17)附近。
        var inside = true, folded = false, sumSquares = 0.0, samples = 0.0
        let h = 1e-4, steps = 40
        for j in 0...steps {
            for i in 0...steps {
                let q = SIMD2(Double(i) / Double(steps), Double(j) / Double(steps))
                let g = W.textureCoordinate(screen: q, mix: 1, textureScale: 1, offsets: grid, columns: n, rows: n)
                if g.x < -1e-9 || g.x > 1 + 1e-9 || g.y < -1e-9 || g.y > 1 + 1e-9 { inside = false }
                let d = W.displacement(at: q, offsets: grid, columns: n, rows: n)
                sumSquares += simd_length_squared(d)
                samples += 1
                guard i > 0, i < steps, j > 0, j < steps else { continue }
                func at(_ v: SIMD2<Double>) -> SIMD2<Double> {
                    W.textureCoordinate(screen: v, mix: 1, textureScale: 1, offsets: grid, columns: n, rows: n)
                }
                let gx = (at(q + SIMD2(h, 0)) - at(q - SIMD2(h, 0))) / (2 * h)
                let gy = (at(q + SIMD2(0, h)) - at(q - SIMD2(0, h))) / (2 * h)
                if gx.x * gy.y - gx.y * gy.x <= 0.05 { folded = true }
            }
        }
        let rms = (sumSquares / samples).squareRoot()
        expectEqual(inside, true, "网格扭曲: 扭满时取样点也在模糊面里(边上的控制点只往外推)")
        expectEqual(folded, false, "网格扭曲: 扭满时不折叠")
        expectEqual((0.09...0.17).contains(rms), true, "网格扭曲: 位移均方根 \(String(format: "%.3f", rms)) 落在 Lyricify 横屏预设的范围")
        expectEqual(W.offsets(columns: 6, rows: 6, amplitude: p.meshWarpDisplacement, edgePush: p.meshWarpEdgePush).count, 36,
                    "网格扭曲: 网格大小可调(调参文件写 6 × 6 也行)")
    }

    // ---- 按窗口宽窄分档(审计第 43 条):饱和、σ、扭曲取多大一块 ----
    do {
        let wide = CGSize(width: 1100, height: 700), tall = CGSize(width: 700, height: 1100), square = CGSize(width: 600, height: 600)
        expectEqual([p.landscapeWeight(viewSize: wide), p.landscapeWeight(viewSize: tall), p.landscapeWeight(viewSize: square)]
                        .map { ($0 * 1e9).rounded() / 1e9 }, [1, 0, 0.5], "分档: 宽窗口 1、窄窗口 0、正方形在两档正中")
        expectEqual([wide, tall, square].map { p.tieredSaturation(viewSize: $0) }.map { ($0 * 1e9).rounded() / 1e9 }, [2.4, 2.0, 2.2],
                    "分档: 饱和 宽 2.4 / 窄 2.0")
        expectEqual([wide, tall, square].map { p.tieredBlurSigmaPoints(viewSize: $0) }.map { ($0 * 1e9).rounded() / 1e9 }, [120, 85, 102.5],
                    "分档: σ 宽 120 / 窄 85 点")
        expectEqual([wide, tall].map { (p.meshWarpTextureScale(viewSize: $0) * 1e9).rounded() / 1e9 }, [0.8, 1],
                    "分档: 扭曲取中间 80% / 整张")
        let weights = stride(from: 0.8, through: 1.2, by: 0.01).map { p.landscapeWeight(viewSize: CGSize(width: 1000 * $0, height: 1000)) }
        expectEqual(zip(weights, weights.dropFirst()).allSatisfy { $0 <= $1 && $1 - $0 < 0.2 }, true, "分档: 拖着改比例时连续、单调,不跳")
        var hard = p
        hard.orientationBlend = 0
        expectEqual([hard.landscapeWeight(viewSize: CGSize(width: 1001, height: 1000)), hard.landscapeWeight(viewSize: square)], [1, 0],
                    "分档: 过渡带为 0 时宽 > 高才算宽窗口")
        expectEqual(p.landscapeWeight(viewSize: .zero), 1, "分档: 尺寸不对按宽窗口")
        let portrait = StageBackdropLayout.make(viewSize: tall, backingScale: 2, parameters: p)
        expectEqual(near(portrait.sigmaPoints, 85), true, "分档: 窄窗口的离屏面按 σ 85 点")
        let made = StageBackdropUniforms.make(layout: portrait, parameters: p, time: 0, transitionMix: 1, schemeMix: 1)
        expectEqual([made.saturation, made.meshWarpTextureScale], [2.0, 1], "分档: 窄窗口的 uniform 用窄那一档")
        let warm = SIMD3(0.6, 0.4, 0.4)
        var narrowTier = p
        narrowTier.saturation = 2.0
        expectEqual(near(StageBackdropColor.chain(warm, parameters: p, schemeMix: 1, grade: nil, viewSize: tall),
                         StageBackdropColor.chain(warm, parameters: narrowTier, schemeMix: 1, grade: nil), 1e-12),
                    true, "分档: CPU 调色链给了尺寸也按那一档")
    }

    // ---- 换歌的起转时刻(审计第 46 条)、暗 / 亮系数跟 App 外观(第 47 条) ----
    do {
        typealias P = StageBackdropPhase
        expectEqual([P.seed(""), P.seed("a"), P.seed("foobar")], [0xcbf2_9ce4_8422_2325, 0xaf63_dc4c_8601_ec8c, 0x8594_4171_f739_67e8],
                    "起转时刻: FNV-1a 64(标准测试向量)")
        expectEqual(P.seedKey(artist: "Artist", title: "Title"), "Artist|Title", "起转时刻: 照原版写成「歌手|歌名」")
        expectEqual([P.startTime(seedKey: "Artist|Title", parameters: p), P.startTime(seedKey: "歌手|歌名", parameters: p)], [2464, 4907],
                    "起转时刻: 种子对 5040 秒取余(UTF-8 字节)")
        expectEqual(["", "Artist|Title", "歌手|歌名", "x|y"].allSatisfy {
            P.startTime(seedKey: $0, parameters: p) == AMBackdrop.startTime(seed: P.seed($0))
        }, true, "起转时刻: 跟原版 AMBackdrop.startTime 一致")
        typealias C = StageBackdropColorScheme
        expectEqual([C.resolved(explicit: .dark, appIsDark: false, followsAppAppearance: true),
                     C.resolved(explicit: .dark, appIsDark: true, followsAppAppearance: true),
                     C.resolved(explicit: .light, appIsDark: nil, followsAppAppearance: true),
                     C.resolved(explicit: .dark, appIsDark: false, followsAppAppearance: false)],
                    [.light, .dark, .light, .dark], "暗 / 亮系数: 跟 App 外观;读不到或关掉跟随时用嵌入方设的")
        let lit = StageBackdropUniforms.make(layout: StageBackdropLayout.make(viewSize: CGSize(width: 1100, height: 700), backingScale: 1, parameters: p),
                                             parameters: p, time: 0, transitionMix: 1, schemeMix: C.light.mixValue)
        expectEqual([lit.schemeMix, lit.factorForLightMode], [0, Float(0.8333)], "暗 / 亮系数: 浅色时着色器按 factorForLightMode 压黑")
    }

    // ---- 模糊核:成对双线性,权重和为 1,展开回去就是高斯 ----
    do {
        for sigma in [1.5, 4, 120.0 / 7, 40] {
            let k = StageBackdropKernel.gaussian(sigma: sigma)
            let sum = k.centerWeight + 2 * k.taps.map(\.weight).reduce(0, +)
            expectEqual(near(sum, 1, 1e-12), true, "模糊核 σ=\(sigma): 中心 + 两侧权重和为 1")
            expectEqual(k.radius, Int((3 * sigma).rounded(.up)), "模糊核 σ=\(sigma): 半径 ⌈3σ⌉")
            expectEqual(k.taps.count, (k.radius + 1) / 2, "模糊核 σ=\(sigma): 两个纹素合一次采样")
            expectEqual(zip(k.taps, k.taps.dropFirst()).allSatisfy { $0.offset < $1.offset }
                        && (k.taps.first?.offset ?? 1) >= 1 && (k.taps.last?.offset ?? 0) <= Double(k.radius), true,
                        "模糊核 σ=\(sigma): 偏移单调、落在 1…半径")
            let raw = (0...k.radius).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
            let total = raw[0] + 2 * raw.dropFirst().reduce(0, +)
            expectEqual(zip(k.discreteWeights, raw.map { $0 / total }).allSatisfy { near($0, $1, 1e-12) }, true,
                        "模糊核 σ=\(sigma): 展开回逐纹素权重就是归一化的高斯")
            let variance = 2 * k.discreteWeights.enumerated().map { Double($0 * $0) * $1 }.reduce(0, +)
            expectEqual(abs(variance / (sigma * sigma) - 1) < 0.05, true, "模糊核 σ=\(sigma): 方差约等于 σ²")
        }
        let identity = StageBackdropKernel.gaussian(sigma: 0)
        expectEqual(identity.centerWeight == 1 && identity.taps.isEmpty, true, "模糊核: σ = 0 是恒等核")
        let huge = StageBackdropKernel.gaussian(sigma: 1000)
        expectEqual(huge.radius == 2 * StageBackdropKernel.maxTaps && huge.taps.count == StageBackdropKernel.maxTaps, true,
                    "模糊核: 半径封顶,采样数不超过着色器数组长度")
    }

    // ---- 离屏面尺寸:1/7 点分辨率,σ 太大时自动再降 ----
    do {
        let a = StageBackdropLayout.make(viewSize: CGSize(width: 1100, height: 700), backingScale: 2, parameters: p)
        expectEqual([a.offscreenWidth, a.offscreenHeight], [158, 100], "离屏面: 1100×700 点按 7 点一纹素")
        expectEqual(near(a.sigmaTexels, 120.0 / 7), true, "离屏面: σ 120 点折成纹素")
        expectEqual([a.drawableWidth, a.drawableHeight], [2200, 1400], "离屏面: 最终合成满分辨率")
        var wide = p
        wide.blurSigmaPoints = 600
        let b = StageBackdropLayout.make(viewSize: CGSize(width: 1100, height: 700), backingScale: 2, parameters: wide)
        expectEqual(near(b.sigmaTexels, StageBackdropLayout.maxSigmaTexels), true, "离屏面: σ 超过上限时降分辨率,核不超长")
        var relative = p
        relative.blurReferenceWidth = 1100
        let c = StageBackdropLayout.make(viewSize: CGSize(width: 2200, height: 700), backingScale: 1, parameters: relative)
        expectEqual(near(c.sigmaPoints, 240), true, "离屏面: blurReferenceWidth > 0 时 σ 按宽度折算")
        let tiny = StageBackdropLayout.make(viewSize: CGSize(width: 10, height: 10), backingScale: 2, parameters: p)
        expectEqual([tiny.offscreenWidth, tiny.offscreenHeight], [8, 8], "离屏面: 最小 8×8")
        let long = StageBackdropLayout.make(viewSize: CGSize(width: 40_000, height: 300), backingScale: 1, parameters: p)
        expectEqual(long.offscreenWidth <= StageBackdropLayout.maxOffscreenSide, true, "离屏面: 边长封顶")
        var half = p
        half.drawableScale = 0.5
        expectEqual(StageBackdropLayout.make(viewSize: CGSize(width: 100, height: 50), backingScale: 2, parameters: half).drawableWidth,
                    100, "离屏面: drawableScale 缩最终合成")
    }

    // ---- 调色链:跟 AMBackdrop 的颜色矩阵逐项对上(AM 的顺序,不要对比度补偿)----
    let table = StageBackdropGradeTable.amBackdrop()
    do {
        let grey = StageBackdropColor.chain(SIMD3(repeating: 0.5), parameters: p, schemeMix: 1, grade: nil)
        expectEqual(near(grey, SIMD3(repeating: 0.5 * 0.65 * 0.9 + 0.1), 1e-12), true, "调色链: 灰进灰出,压黑 0.65、混 10% 白")
        let matrix = AMBackdrop.colorMatrix(darken: 0.65, saturation: 2.4, contrast: 1)
        var parity = true
        for c in [SIMD3(0.8, 0.4, 0.3), SIMD3(0.1, 0.5, 0.9), SIMD3(0.25, 0.25, 0.3), SIMD3(0.9, 0.85, 0.2)] {
            let legacy = (0..<3).map { r in min(1, max(0, zip(matrix.rows[r], [c.x, c.y, c.z]).map(*).reduce(0, +) + matrix.bias)) }
            let ours = StageBackdropColor.chain(c, parameters: p, schemeMix: 1, grade: nil)
            if !near(ours, SIMD3(legacy[0], legacy[1], legacy[2]), 1e-12) { parity = false }
        }
        expectEqual(parity, true, "调色链: 不过色表时等于 AMBackdrop.colorMatrix(压黑 0.65、饱和 2.4、对比度 1)再夹 0…1")
        let warm = SIMD3(0.6, 0.4, 0.4)
        let sat = StageBackdropColor.saturated(warm, by: 2.4)
        expectEqual(near(sat.x - sat.y, 0.2 * 2.4, 1e-12), true, "调色链: 通道差按饱和倍数放大")
        let light = StageBackdropColor.chain(SIMD3(repeating: 0.5), parameters: p, schemeMix: 0, grade: nil)
        expectEqual(light.x > grey.x, true, "调色链: 亮色配色压黑少一点")
        expectEqual(near(StageBackdropColor.effectiveBlackScrim(p, schemeMix: 0.5),
                         p.blackScrimAlpha * (p.factorForDarkMode + p.factorForLightMode) / 2, 1e-12), true,
                    "调色链: 配色切换途中按 schemeMix 插值")
        var clamped = p
        clamped.floor = 0.07
        clamped.ceiling = 0.97
        clamped.ditherStrength = 0
        expectEqual(StageBackdropColor.finish(SIMD3(0, 0.5, 1), pixelX: 3, y: 4, parameters: clamped), SIMD3(0.07, 0.5, 0.97),
                    "调色链: 最后夹到 floor…ceiling")
        var maxError = 0.0, sumError = 0.0, count = 0.0
        for r in stride(from: 0.0, through: 1, by: 0.1) {
            for g in stride(from: 0.0, through: 1, by: 0.1) {
                for b in stride(from: 0.0, through: 1, by: 0.1) {
                    let v = AMBackdrop.lutCorrect(r, g, b)
                    let e = simd_length(table.sample(SIMD3(r, g, b)) - SIMD3(v.0, v.1, v.2))
                    maxError = max(maxError, e)
                    sumError += e
                    count += 1
                }
            }
        }
        expectEqual(maxError < 0.03 && sumError / count < 0.004, true,
                    "色表: 33³ 三线性插值贴着 AMBackdrop.lutCorrect(最大误差 \(String(format: "%.4f", maxError)))")
        expectEqual([0.0, 0.3, 0.7, 1].allSatisfy { v in near(table.sample(SIMD3(repeating: v)), SIMD3(repeating: v), 0.02) }, true,
                    "色表: 灰阶基本不动")
        let red = table.sample(SIMD3(1, 0, 0)), green = table.sample(SIMD3(0, 1, 0))
        expectEqual(red.x < 0.8 && green.y > 0.95, true, "色表: 压纯红、绿不压")
        expectEqual(table.halfRGBA.count, 33 * 33 * 33 * 4, "色表: 33³ RGBA")
    }

    // ---- half-float、抖动、缓动 ----
    do {
        expectEqual([StageBackdropHalf.bits(1), StageBackdropHalf.bits(0.5), StageBackdropHalf.bits(-2),
                     StageBackdropHalf.bits(65504), StageBackdropHalf.bits(1e6), StageBackdropHalf.bits(0)],
                    [0x3c00, 0x3800, 0xc000, 0x7bff, 0x7c00, 0], "half-float: 常见值的位模式")
        expectEqual(StageBackdropHalf.bits(Float(pow(2.0, -24.0))), 1, "half-float: 最小非规格化数")
        expectEqual(StageBackdropHalf.float(1), Float(pow(2.0, -24.0)), "half-float: 非规格化数读回")
        var roundTrip = true
        var x: Float = 0.000_123
        while x < 4 {
            let back = StageBackdropHalf.float(StageBackdropHalf.bits(x))
            if abs(back - x) > x * 0.000_49 { roundTrip = false }
            x *= 1.013
        }
        expectEqual(roundTrip, true, "half-float: 往返误差在半个 ulp 内")

        var sum = 0.0, inner = 0, inRange = true
        for y in 0..<200 {
            for x in 0..<200 {
                let d = StageBackdropColor.dither(x: UInt32(x), y: UInt32(y))
                if !(d > -1 && d < 1) { inRange = false }
                sum += d
                if abs(d) < 0.5 { inner += 1 }
            }
        }
        expectEqual(inRange, true, "抖动: 落在 (−1, 1)")
        expectEqual(abs(sum / 40_000) < 0.01, true, "抖动: 均值约为 0")
        expectEqual(abs(Double(inner) / 40_000 - 0.75) < 0.02, true, "抖动: 三角分布(|d| < 0.5 的约占 3/4)")
        expectEqual(StageBackdropColor.dither(x: 17, y: 42), StageBackdropColor.dither(x: 17, y: 42), "抖动: 按像素固定")

        let e = StageBackdropEasing.easeInOut
        expectEqual([e(0), e(1)], [0, 1], "缓动: 端点")
        expectEqual(near(e(0.5), 0.5, 1e-6), true, "缓动: 中点")
        expectEqual(stride(from: 0.0, through: 1, by: 0.05).allSatisfy { near(e($0) + e(1 - $0), 1, 1e-6) }, true, "缓动: 中心对称")
        let samples = stride(from: 0.0, through: 1, by: 0.01).map(e)
        expectEqual(zip(samples, samples.dropFirst()).allSatisfy { $0 <= $1 }, true, "缓动: 单调")
        expectEqual(e(0.25) < 0.2, true, "缓动: 起步慢")
    }

    // ---- 过渡状态机:途中换封面从屏上的混合值接着走,没上过屏的合并 ----
    do {
        var f = StageBackdropCrossfade(duration: p.textureTransitionDuration, easesInOut: p.textureTransitionEasesInOut)
        expectEqual(f.mix(at: 0), 1, "过渡: 不在过渡时只显示目标")
        expectEqual(f.retarget(at: 10, animated: true), .promote, "过渡: 第一次换封面,原来那张变成「旧」")
        expectEqual(f.mix(at: 10), 0, "过渡: 从旧的那张起")
        expectEqual(near(f.mix(at: 10.25), 0.5, 1e-9), true, "过渡: 一半时间走到一半")
        expectEqual(near(f.mix(at: 10.125), 0.25, 1e-9), true, "过渡: 线性(四分之一时间走到四分之一)")
        expectEqual(f.mix(at: 10.5), 1, "过渡: 0.5 秒走完")
        expectEqual(near(f.progress(forMix: 0.3), 0.3, 1e-12), true, "过渡: 线性时混合值就是进度")
        var eased = f
        eased.easesInOut = true
        expectEqual(near(eased.mix(at: 10.125), StageBackdropEasing.easeInOut(0.25), 1e-12) && eased.mix(at: 10.125) < 0.2, true,
                    "过渡: easesInOut 开着时走 ease-in-out")
        expectEqual(near(StageBackdropEasing.easeInOut(eased.progress(forMix: 0.3)), 0.3, 1e-9), true, "过渡: 反解进度对得回混合值")
        let shown = f.mix(at: 10.2)
        f.markDisplayed(mix: shown)
        expectEqual(f.retarget(at: 10.25, animated: true), .bake(mix: shown), "过渡: 途中又换,按屏上那一帧的混合值烘成新的「旧」")
        expectEqual(f.mix(at: 10.25), 0, "过渡: 烘好之后从 0 重新起")
        expectEqual(f.retarget(at: 10.26, animated: true), .keep, "过渡: 一帧都没画又换,只换目标(合并)")
        expectEqual(f.settle(at: 10.5), false, "过渡: 没走完不收尾")
        expectEqual(f.settle(at: 10.9), true, "过渡: 走完收尾,放掉旧纹理")
        expectEqual(f.isTransitioning, false, "过渡: 收尾之后不在过渡")
        _ = f.retarget(at: 20, animated: true)
        f.markDisplayed(mix: 1)
        expectEqual(f.retarget(at: 20.7, animated: true), .promote, "过渡: 屏上已经是目标(混合值 1)时直接升成「旧」")
        expectEqual(f.retarget(at: 21, animated: false), .drop, "过渡: 不可见时换封面直接换上")
        expectEqual(f.isTransitioning, false, "过渡: 直接换上之后不在过渡")
        var instant = StageBackdropCrossfade(duration: 0)
        expectEqual(instant.retarget(at: 0, animated: true), .drop, "过渡: 时长 0 不过渡")

        var ramp = StageBackdropRamp(value: 1)
        ramp.retarget(0, at: 0, duration: 0.4, animated: true)
        expectEqual([ramp.value(at: 0), ramp.value(at: 0.4)], [1, 0], "配色过渡: 从当前值走到目标")
        let mid = ramp.value(at: 0.1)
        ramp.retarget(1, at: 0.1, duration: 0.4, animated: true)
        expectEqual(near(ramp.value(at: 0.1), mid, 1e-12), true, "配色过渡: 途中改回去从屏上的值接着走")
        expectEqual(ramp.isRunning(at: 0.3) && !ramp.isRunning(at: 0.6), true, "配色过渡: 走完停")
        ramp.retarget(0, at: 1, duration: 0.4, animated: false)
        expectEqual(ramp.value(at: 1), 0, "配色过渡: 不可见时直接切")
    }

    // ---- 封面缩图:居中裁成正方形、行 0 是图的上沿、透明处垫黑、同图同散列 ----
    func makeImage(width: Int, height: Int, alpha: Bool = false, _ paint: (CGContext) -> Void) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if !alpha {
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        paint(ctx)
        return ctx.makeImage()!
    }
    do {
        // 200×100:左半红、右半蓝,中间 100×100 里红蓝各半。
        let wide = makeImage(width: 200, height: 100) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
        }
        let a = StageBackdropArtwork.prepare(wide, side: 16)
        func px(_ art: StageBackdropArtwork?, _ x: Int, _ y: Int) -> [UInt8] {
            guard let art else { return [] }
            let o = (y * art.side + x) * 4
            return Array(art.rgba[o..<(o + 4)])
        }
        expectEqual(px(a, 2, 8), [255, 0, 0, 255], "封面缩图: 宽图居中裁,左边是红")
        expectEqual(px(a, 13, 8), [0, 0, 255, 255], "封面缩图: 右边是蓝(不拉伸)")
        // CGContext 的 y 向上:下半白(y < 50)、上半黑。缩出来行 0 应该是图的上沿(黑)。
        let tall = makeImage(width: 100, height: 100) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 50))
        }
        let t = StageBackdropArtwork.prepare(tall, side: 8)
        expectEqual(px(t, 4, 0), [0, 0, 0, 255], "封面缩图: 行 0 是图的上沿")
        expectEqual(px(t, 4, 7), [255, 255, 255, 255], "封面缩图: 最后一行是图的下沿")
        let clear = makeImage(width: 10, height: 10, alpha: true) { _ in }
        expectEqual(px(StageBackdropArtwork.prepare(clear, side: 4), 1, 1), [0, 0, 0, 255], "封面缩图: 透明处垫黑、不透明")
        expectEqual(StageBackdropArtwork.prepare(wide, side: 16)?.contentHash, a?.contentHash, "封面缩图: 同一张图散列一样")
        expectNotEqual(t?.contentHash, a?.contentHash, "封面缩图: 不同的图散列不同")
        let neutral = StageBackdropArtwork.neutral(side: 32, top: p.neutralTop, bottom: p.neutralBottom)
        expectEqual(neutral.rgba[(2 * 32 + 30) * 4] > neutral.rgba[(30 * 32 + 30) * 4], true, "中性渐变: 上浅下深")
    }

    // ---- uniform 布局:按 MSL 规则手排 ----
    do {
        typealias O = StageBackdropUniforms.Offset
        expectEqual(StageBackdropUniforms.byteCount, 1536, "uniform: 1536 字节(按 16 字节补齐)")
        expectEqual([O.models, O.models + 3 * O.modelStride, O.inverseModels, O.meshWarpPhases, O.fromInverseModels],
                    [128, 368, 432, 624, 672], "uniform: 矩阵与 float4 都落在 16 字节边界")
        expectEqual(O.inverseViewMatrix, O.models + 3 * O.modelStride, "uniform: 追加字段紧接在 models[3] 后面")
        expectEqual([O.meshWarpMix, O.meshWarpTextureScale, O.meshWarpColumns, O.meshWarpRows, O.meshWarpOffsets],
                    [864, 868, 872, 876, 880], "uniform: 网格扭曲那几项紧接在 fromInverseModels[3] 后面,float2 数组按 8 字节对齐")
        expectEqual(O.meshWarpOffsets + StageBackdropMeshWarp.maxPoints * 8 <= StageBackdropUniforms.byteCount
                    && StageBackdropUniforms.byteCount % 16 == 0 && StageBackdropUniforms.byteCount <= 4096, true,
                    "uniform: 装得下 9 × 9 个控制点,不超过 setFragmentBytes 的 4 KB")
        var u = StageBackdropUniforms()
        u.saturation = 2.5
        u.ceiling = 0.75
        u.models[2].timeScale = 180
        u.reserved = 9
        let bytes = u.bytes
        func float(_ offset: Int) -> Float { bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Float.self) } }
        expectEqual([float(O.saturation), float(O.ceiling), float(O.models + 2 * O.modelStride + O.modelTimeScale), float(O.reserved)],
                    [2.5, 0.75, 180, 9], "uniform: 标量按偏移写")
        let layout = StageBackdropLayout.make(viewSize: CGSize(width: 1000, height: 600), backingScale: 2, parameters: p)
        let made = StageBackdropUniforms.make(layout: layout, parameters: p, time: 60, transitionMix: 0.25, schemeMix: 1)
        let corner = made.inverseViewMatrix * SIMD4<Float>(1, 1, 0, 1)
        expectEqual(abs(corner.x - 1) < 1e-6 && abs(corner.y - 0.6) < 1e-6, true, "uniform: NDC 右上角 → 单位空间 (1, 0.6)")
        let center2 = made.models[2].mtx * SIMD4<Float>(0, 0, 0, 1)
        expectEqual(abs(center2.x - 0.7) < 1e-5 && abs(center2.y + 0.7) < 1e-5, true, "uniform: models[2].mtx 带上公转")
        expectEqual(made.models.map(\.timeScale), [240, 140, 180], "uniform: models[i].timeScale 是周期")
        expectEqual(made.textureTransitionMix, 0.25, "uniform: textureTransitionMix")
        expectEqual(made.fromInverseModels, made.inverseModels, "uniform: 不给「旧」那张的偏移时跟目标同一套转角")
        let shifted = StageBackdropUniforms.make(layout: layout, parameters: p, time: 60, transitionMix: 0.25, schemeMix: 1,
                                                 modelTimeOffset: 100, fromModelTimeOffset: -20)
        let at160 = StageBackdropUniforms.make(layout: layout, parameters: p, time: 160, transitionMix: 0.25, schemeMix: 1)
        let at40 = StageBackdropUniforms.make(layout: layout, parameters: p, time: 40, transitionMix: 0.25, schemeMix: 1)
        expectEqual(shifted.inverseModels == at160.inverseModels && shifted.models == at160.models, true,
                    "uniform: 目标的三份副本按 time + modelTimeOffset 转")
        expectEqual(shifted.fromInverseModels, at40.inverseModels, "uniform: 「旧」那张按 time + fromModelTimeOffset 转")
        expectEqual([shifted.meshWarpMix, shifted.meshWarpPhases.x], [made.meshWarpMix, made.meshWarpPhases.x],
                    "uniform: 扭曲只看动画时钟,不跟每首歌的转角偏移")
        expectEqual([Int(made.meshWarpColumns), Int(made.meshWarpRows)], [9, 9], "uniform: 控制点网格 9 × 9")
        let grid = StageBackdropMeshWarp.offsets(columns: 9, rows: 9, amplitude: p.meshWarpDisplacement, edgePush: p.meshWarpEdgePush)
        expectEqual(made.meshWarpOffsets[40], SIMD2<Float>(Float(grid[40].x), Float(grid[40].y)), "uniform: 控制点位移按行主序写进去")
        expectEqual(made.meshWarpMix, Float(StageBackdropMeshWarp.mix(time: 60, parameters: p)), "uniform: 这一刻的扭曲量")
        let k = StageBackdropKernel.gaussian(sigma: 5)
        let blur = StageBackdropBlurUniforms.bytes(for: k)
        let tapCount = blur.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }
        let firstWeight = blur.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: StageBackdropBlurUniforms.tapsOffset + 4, as: Float.self) }
        expectEqual([Int(tapCount), blur.count], [k.taps.count, 8 + 64 * 8], "模糊 uniform: 采样数与总长")
        expectEqual(abs(Double(firstWeight) - k.taps[0].weight) < 1e-7, true, "模糊 uniform: (偏移, 权重) 表")
    }

    // ---- 接线契约(扫 App 里视图的源码):公开 API 还在、HDR 默认关、可见性经 WindowSurfaceState、display link 节流 ----
    do {
        let viewURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/LyricsStage/Backdrop/StageBackdropView.swift")
        let view = (try? String(contentsOf: viewURL, encoding: .utf8)) ?? ""
        expectEqual(view.isEmpty, false, "背景视图(契约): 读得到 StageBackdropView.swift")
        for api in ["final class StageBackdropView: NSView", "func setArtwork(_ image: CGImage?)", "var isAnimating = true",
                    "var reduceMotion = ", "var colorScheme: ColorScheme = .dark", "var allowsHDR = false"] {
            expectEqual(sourceBytes(view, contain: api), true, "背景视图(契约): 公开 API 还在(\(api))")
        }
        expectEqual(sourceBytes(view, contain: "layer.wantsExtendedDynamicRangeContent = false")
                    && sourceBytes(view, contain: "layer.pixelFormat = .bgra8Unorm"), true, "背景视图(契约): 默认 8 位 sRGB,不进 EDR")
        expectEqual(sourceBytes(view, contain: "occlusionState.contains"), false,
                    "背景视图(契约): 可见性经 WindowSurfaceState,不直接读 occlusionState")
        expectEqual(sourceBytes(view, contain: "WindowCoverageMonitor(window:"), true, "背景视图(契约): 几乎整扇被盖住也停表")
        expectEqual(sourceBytes(view, contain: "displayLink(target:") && sourceBytes(view, contain: "FrameCadence.isDue("), true,
                    "背景视图(契约): display link 跟着所在屏幕走,按 framesPerSecond 节流")
        expectEqual(sourceBytes(view, contain: "StageBackdropTuning.file.read()"), true, "背景视图(契约): 调参文件在后台读")
    }

    stageBackdropGPUChecks(table: table)
}

// MARK: - GPU

private func stageBackdropGPUChecks(table: StageBackdropGradeTable) {
    guard let device = MTLCreateSystemDefaultDevice() else {
        print("stage-backdrop: 没有 Metal 设备,跳过 GPU 部分")
        return
    }
    let encoder: StageBackdropEncoder
    do {
        encoder = try StageBackdropEncoder(device: device)
    } catch {
        expectEqual(String(describing: error), "", "背景着色器: 运行时编译通过")
        return
    }
    for name in ["rotation_vertex", "rotation_fragment", "blur_vertex", "gaussianHorizontalBlur", "gaussianVerticalBlur",
                 "composite_fragment", "bake_fragment"] {
        expectEqual(encoder.library.makeFunction(name: name) != nil, true, "背景着色器: 有 \(name)")
    }

    // ---- uniform 布局:计算着色器把每个字段读回来 ----
    do {
        let probe = StageBackdropShaders.declarations + """
        kernel void stage_uniform_probe(constant StageUniforms& U [[buffer(0)]],
                                        constant StageBlurUniforms& B [[buffer(1)]],
                                        device float* out [[buffer(2)]],
                                        uint id [[thread_position_in_grid]]) {
            if (id != 0) { return; }
            out[0] = U.viewMatrix[1][1]; out[1] = U.time; out[2] = U.textureTransitionMix; out[3] = U.meshWarpTimeScale;
            out[4] = U.saturation; out[5] = U.whiteScrimAlpha; out[6] = U.blackScrimAlpha; out[7] = U.factorForDarkMode;
            out[8] = U.factorForLightMode; out[9] = U.floor; out[10] = U.ceiling; out[11] = U.models[0].mtx[3][0];
            out[12] = U.models[1].timeScale; out[13] = U.models[2].mtx[0][1]; out[14] = U.models[2].timeScale;
            out[15] = U.inverseViewMatrix[1][1]; out[16] = U.inverseModels[0][3][1]; out[17] = U.inverseModels[2][1][0];
            out[18] = U.meshWarpPhases.x; out[19] = U.meshWarpPhases.w; out[20] = U.schemeMix; out[21] = U.meshWarpAmplitude;
            out[22] = U.meshWarpFrequency; out[23] = U.modelShadeStep; out[24] = U.ditherStrength; out[25] = U.gradeStrength;
            out[26] = U.edgeFeather; out[27] = U.reserved; out[28] = float(B.tapCount); out[29] = B.centerWeight;
            out[30] = B.taps[0].x; out[31] = B.taps[0].y; out[32] = B.taps[\(StageBackdropKernel.maxTaps - 1)].y;
            out[33] = U.fromInverseModels[1][2][0]; out[34] = U.meshWarpMix; out[35] = U.meshWarpTextureScale;
            out[36] = float(U.meshWarpColumns); out[37] = float(U.meshWarpRows); out[38] = U.meshWarpOffsets[0].x;
            out[39] = U.meshWarpOffsets[\(StageBackdropMeshWarp.maxPoints - 1)].y;
        }
        """
        var u = StageBackdropUniforms()
        u.viewMatrix.columns.1.y = 1.5
        u.time = 2
        u.textureTransitionMix = 3
        u.meshWarpTimeScale = 4
        u.saturation = 5
        u.whiteScrimAlpha = 6
        u.blackScrimAlpha = 7
        u.factorForDarkMode = 8
        u.factorForLightMode = 9
        u.floor = 10
        u.ceiling = 11
        u.models[0].mtx.columns.3.x = 12
        u.models[1].timeScale = 13
        u.models[2].mtx.columns.0.y = 14
        u.models[2].timeScale = 15
        u.inverseViewMatrix.columns.1.y = 16
        u.inverseModels[0].columns.3.y = 17
        u.inverseModels[2].columns.1.x = 18
        u.meshWarpPhases = SIMD4(19, 0, 0, 20)
        u.schemeMix = 21
        u.meshWarpAmplitude = 22
        u.meshWarpFrequency = 23
        u.modelShadeStep = 24
        u.ditherStrength = 25
        u.gradeStrength = 26
        u.edgeFeather = 27
        u.reserved = 28
        u.fromInverseModels[1].columns.2.x = 34
        u.meshWarpMix = 35
        u.meshWarpTextureScale = 36
        u.meshWarpColumns = 37
        u.meshWarpRows = 38
        u.meshWarpOffsets[0].x = 39
        u.meshWarpOffsets[StageBackdropMeshWarp.maxPoints - 1].y = 40
        let taps = (0..<StageBackdropKernel.maxTaps).map { StageBackdropKernel.Tap(offset: 31, weight: $0 == 0 ? 32 : 33) }
        let kernel = StageBackdropKernel(sigma: 1, radius: 1, centerWeight: 30, taps: taps)
        var read: [Float] = []
        if let library = try? device.makeLibrary(source: probe, options: MTLCompileOptions()),
           let function = library.makeFunction(name: "stage_uniform_probe"),
           let pipeline = try? device.makeComputePipelineState(function: function),
           let out = device.makeBuffer(length: 64 * 4, options: .storageModeShared),
           let commandBuffer = encoder.commandQueue.makeCommandBuffer(),
           let compute = commandBuffer.makeComputeCommandEncoder() {
            compute.setComputePipelineState(pipeline)
            let uniformBytes = u.bytes
            let blurBytes = StageBackdropBlurUniforms.bytes(for: kernel)
            uniformBytes.withUnsafeBytes { compute.setBytes($0.baseAddress!, length: $0.count, index: 0) }
            blurBytes.withUnsafeBytes { compute.setBytes($0.baseAddress!, length: $0.count, index: 1) }
            compute.setBuffer(out, offset: 0, index: 2)
            compute.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
            compute.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            read = Array(UnsafeBufferPointer(start: out.contents().assumingMemoryBound(to: Float.self), count: 40))
        }
        let expected: [Float] = [1.5] + (2...28).map(Float.init) + [Float(StageBackdropKernel.maxTaps), 30, 31, 32, 33]
            + (34...40).map(Float.init)
        expectEqual(read, expected, "uniform 布局(GPU): Swift 按偏移写的每个字段,着色器读到的都是它")
    }

    let p = StageBackdropParameters.macOS
    func solid(_ r: UInt8, _ g: UInt8, _ b: UInt8, side: Int = 16) -> StageBackdropArtwork {
        StageBackdropArtwork(side: side, rgba: (0..<(side * side)).flatMap { _ in [r, g, b, 255] })
    }
    /// 横向红绿、纵向绿蓝渐变的封面:线性渐变经双线性过滤还是线性的,CPU 能算出每个 uv 上该是什么色。
    func gradient(side: Int) -> StageBackdropArtwork {
        var rgba: [UInt8] = []
        for y in 0..<side {
            for x in 0..<side {
                rgba += [UInt8((Double(x) / Double(side - 1) * 255).rounded()), UInt8((Double(y) / Double(side - 1) * 255).rounded()), 128, 255]
            }
        }
        return StageBackdropArtwork(side: side, rgba: rgba)
    }
    func maxDifference(_ a: StageBackdropSnapshot.Image, _ b: StageBackdropSnapshot.Image) -> (max: Double, mean: Double) {
        guard a.rgba.count == b.rgba.count else { return (1, 1) }
        var worst = 0, sum = 0
        for i in a.rgba.indices where i % 4 != 3 {
            let d = abs(Int(a.rgba[i]) - Int(b.rgba[i]))
            worst = max(worst, d)
            sum += d
        }
        return (Double(worst) / 255, Double(sum) / Double(a.rgba.count / 4 * 3) / 255)
    }
    func meanColor(_ image: StageBackdropSnapshot.Image) -> SIMD3<Double> {
        var sum = SIMD3<Double>(repeating: 0)
        for y in stride(from: 0, to: image.height, by: 3) {
            for x in stride(from: 0, to: image.width, by: 3) { sum += image.pixel(x, y) }
        }
        return sum / Double(((image.height + 2) / 3) * ((image.width + 2) / 3))
    }

    // ---- 纯色封面:整屏都等于调色链 + 抖动,边角也一样(零边界模糊 + 覆盖率归一,边缘不发暗)----
    do {
        var flat = p
        flat.modelShadeStep = 0
        let color = SIMD3<Double>(200, 90, 40) / 255
        let base = StageBackdropColor.chain(color, parameters: flat, schemeMix: 1, grade: table)
        if let image = try? StageBackdropSnapshot.render(encoder: encoder, to: solid(200, 90, 40), viewSize: CGSize(width: 240, height: 150),
                                                         backingScale: 1, time: 37, parameters: flat) {
            var worst = 0.0
            for y in 0..<image.height {
                for x in 0..<image.width {
                    let expected = (StageBackdropColor.finish(base, pixelX: x, y: y, parameters: flat) * 255).rounded(.toNearestOrEven) / 255
                    let d = image.pixel(x, y) - expected
                    worst = max(worst, abs(d.x), abs(d.y), abs(d.z))
                }
            }
            // 允许 2 个最低有效位:不同 GPU 的纹理过滤精度不同,色表三线性插值差一点;边缘发暗的话差的是几十。
            expectEqual(worst <= 2.01 / 255, true,
                        "背景渲染(GPU): 纯色封面整屏等于 CPU 调色链 + 抖动,边角不发暗(最大差 \(Int((worst * 255).rounded())) / 255)")
        } else {
            expectEqual(false, true, "背景渲染(GPU): 纯色封面画得出来")
        }
        var noDither = flat
        noDither.ditherStrength = 0
        if let image = try? StageBackdropSnapshot.render(encoder: encoder, to: solid(30, 160, 220), viewSize: CGSize(width: 160, height: 160),
                                                         backingScale: 1, time: 5, parameters: noDither) {
            let first = Array(image.rgba[0..<3])
            let uniform = stride(from: 0, to: image.rgba.count, by: 4).allSatisfy { i in
                (0..<3).allSatisfy { abs(Int(image.rgba[i + $0]) - Int(first[$0])) <= 1 }
            }
            expectEqual(uniform, true, "背景渲染(GPU): 不抖时纯色封面整屏一个颜色(正方形视图、底图补角也一样)")
        }
    }

    // ---- 旋转 pass 的几何:逐纹素对照 CPU 的扭曲 + 叠层 + uv(模糊之前那层正弦位移默认关,这里打开一起核)----
    do {
        var wp = p
        wp.meshWarpAmplitude = 0.07
        let side = 64
        let size = CGSize(width: 900, height: 560)
        let time = 47.3
        let layout = StageBackdropLayout.make(viewSize: size, backingScale: 1, parameters: wp)
        let uniforms = StageBackdropUniforms.make(layout: layout, parameters: wp, time: time, transitionMix: 1, schemeMix: 1)
        var checked = 0
        var worst = 0.0
        if let texture = try? encoder.makeArtworkTexture(gradient(side: side)),
           let offscreen = try? encoder.makeOffscreen(width: layout.offscreenWidth, height: layout.offscreenHeight),
           let commandBuffer = encoder.commandQueue.makeCommandBuffer() {
            encoder.encodeMipmaps(commandBuffer, textures: [texture])
            encoder.encodeRotation(commandBuffer, into: offscreen.primary, uniforms: uniforms.bytes, from: texture, to: texture)
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            let bytes = (try? encoder.readBytes(offscreen.primary, bytesPerPixel: 8)) ?? []
            let halves: [UInt16] = bytes.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
            let w = layout.offscreenWidth, h = layout.offscreenHeight
            let view = StageBackdropGeometry.viewTransform(viewSize: size).inverse!
            let phases = StageBackdropWarp.phases(time: time, parameters: wp)
            let texelUnits = 2 / StageBackdropGeometry.viewScale(viewSize: size).x / Double(w)
            let inverses = (0..<3).map { StageBackdropGeometry.modelTransform(model: $0, time: time, parameters: wp).inverse! }
            func ramp(_ v: Double) -> Double { min(1, max(0, (v * Double(side) - 0.5) / Double(side - 1))) }
            for y in stride(from: 1, to: h - 1, by: 3) {
                for x in stride(from: 1, to: w - 1, by: 3) where halves.count == w * h * 4 {
                    var u = view.apply(StageBackdropGeometry.ndc(texelX: x, y: y, width: w, height: h))
                    u += StageBackdropWarp.displacement(atUnit: u, phases: phases, parameters: wp)
                    // 离任何一层的边缘 3 个纹素以内的不比(那里有羽化)。
                    let nearEdge = (0..<3).contains { i in
                        let q = inverses[i].apply(u)
                        return abs(max(abs(q.x), abs(q.y)) - 1) < 3 * texelUnits / wp.models[i].halfSide
                    }
                    let hit = StageBackdropGeometry.topLayer(atUnit: u, time: time, parameters: wp)
                    let uv = StageBackdropGeometry.textureCoordinate(quad: hit.quad)
                    guard !nearEdge, (0.03...0.97).contains(uv.x), (0.03...0.97).contains(uv.y) else { continue }
                    let shade = 1 - Double(hit.model ?? 0) * wp.modelShadeStep
                    let expected = SIMD3(ramp(uv.x), ramp(uv.y), 128.0 / 255) * shade
                    let o = (y * w + x) * 4
                    let gpu = SIMD3(Double(StageBackdropHalf.float(halves[o])), Double(StageBackdropHalf.float(halves[o + 1])),
                                    Double(StageBackdropHalf.float(halves[o + 2])))
                    let d = gpu - expected
                    worst = max(worst, abs(d.x), abs(d.y), abs(d.z))
                    checked += 1
                }
            }
        }
        expectEqual(checked > 300, true, "旋转 pass(GPU): 对照的纹素够多(\(checked) 个)")
        expectEqual(worst < 3.0 / 255, true,
                    "旋转 pass(GPU): 扭曲、三份副本的叠放与 uv、逐份加深跟 CPU 镜像一致(最大差 \(String(format: "%.2f", worst * 255)) / 255)")
    }

    // ---- 过渡:途中换封面画面连续;一帧没画就又换,合并成一次 ----
    do {
        let size = CGSize(width: 320, height: 200)
        let a = gradient(side: 32), b = solid(230, 40, 60), c = solid(20, 90, 200)
        if let scene = try? StageBackdropScene(encoder: encoder, parameters: p) {
            scene.setArtwork(a, at: 0, animated: false)
            _ = try? StageBackdropSnapshot.render(scene: scene, viewSize: size, backingScale: 1, time: 10, now: 0, schemeMix: 1)
            scene.setArtwork(b, at: 1, animated: true)
            let before = try? StageBackdropSnapshot.render(scene: scene, viewSize: size, backingScale: 1, time: 10, now: 1.2, schemeMix: 1)
            expectEqual(scene.crossfade.displayedMix.map { $0 > 0.1 && $0 < 0.9 } ?? false, true, "过渡(GPU): 画到了中途")
            scene.setArtwork(c, at: 1.25, animated: true)
            let after = try? StageBackdropSnapshot.render(scene: scene, viewSize: size, backingScale: 1, time: 10, now: 1.25, schemeMix: 1)
            if let before, let after {
                let d = maxDifference(before, after)
                expectEqual(d.max <= 3.0 / 255 && d.mean < 0.6 / 255, true,
                            "过渡(GPU): 途中换封面,下一帧跟屏上那一帧接得上(最大差 \(Int((d.max * 255).rounded())) / 255)")
            }
            let settled = try? StageBackdropSnapshot.render(scene: scene, viewSize: size, backingScale: 1, time: 10, now: 2, schemeMix: 1)
            let direct = try? StageBackdropSnapshot.render(encoder: encoder, to: c, viewSize: size, backingScale: 1, time: 10, parameters: p)
            if let settled, let direct {
                expectEqual(maxDifference(settled, direct).max <= 1.0 / 255, true, "过渡(GPU): 走完就是新封面本身")
            }
            expectEqual(scene.isTransitioning, false, "过渡(GPU): 走完收尾")
        }
        if let scene = try? StageBackdropScene(encoder: encoder, parameters: p) {
            scene.setArtwork(a, at: 0, animated: false)
            _ = try? StageBackdropSnapshot.render(scene: scene, viewSize: size, backingScale: 1, time: 10, now: 0, schemeMix: 1)
            scene.setArtwork(b, at: 1, animated: true)
            scene.setArtwork(c, at: 1.01, animated: true)
            let merged = try? StageBackdropSnapshot.render(scene: scene, viewSize: size, backingScale: 1, time: 10,
                                                           now: 1.01 + 0.5 * p.textureTransitionDuration, schemeMix: 1)
            let expected = try? StageBackdropSnapshot.render(encoder: encoder, from: a, to: c, transitionMix: 0.5, viewSize: size,
                                                             backingScale: 1, time: 10, parameters: p)
            if let merged, let expected {
                expectEqual(maxDifference(merged, expected).max <= 1.0 / 255, true,
                            "过渡(GPU): 中间那张没上过屏就被换掉,直接从旧封面过渡到最新那张")
            }
        }
    }

    // ---- 换歌的转角(审计第 46 条):新旧两张各按各的转角叠;同一张封面换了转角也过渡;过渡途中转角不同时不烘 ----
    do {
        let size = CGSize(width: 320, height: 200)
        // a、b、d 是渐变(转角不同画面就不同),c 是纯色。
        let a = gradient(side: 32), b = gradient(side: 48), c = solid(20, 90, 200), d = gradient(side: 40)
        if let scene = try? StageBackdropScene(encoder: encoder, parameters: p) {
            scene.setArtwork(a, at: 0, animated: false)
            _ = try? StageBackdropSnapshot.render(scene: scene, viewSize: size, backingScale: 1, time: 10, now: 0, schemeMix: 1)
            expectEqual(scene.setArtwork(b, at: 1, animated: true, phaseOffset: 100), true, "换歌转角(GPU): 换了封面、带新转角")
            expectEqual([scene.fromPhaseOffset, scene.phaseOffset], [0, 100], "换歌转角(GPU): 旧那张留原来的转角,新那张用新的")
            let start = try? StageBackdropSnapshot.render(scene: scene, viewSize: size, backingScale: 1, time: 10, now: 1, schemeMix: 1)
            let oldAlone = try? StageBackdropSnapshot.render(encoder: encoder, to: a, viewSize: size, backingScale: 1, time: 10, parameters: p)
            let oldTurned = try? StageBackdropSnapshot.render(encoder: encoder, to: a, viewSize: size, backingScale: 1, time: 110, parameters: p)
            if let start, let oldAlone, let oldTurned {
                expectEqual(maxDifference(start, oldAlone).max <= 1.0 / 255, true,
                            "换歌转角(GPU): 过渡起点就是旧封面按它自己的转角(fromInverseModels)")
                expectEqual(maxDifference(oldAlone, oldTurned).max > 4.0 / 255, true,
                            "换歌转角(GPU): 转角差 100 秒画面看得出来(上一条才有意义)")
            } else {
                expectEqual(false, true, "换歌转角(GPU): 过渡起点画得出来")
            }
            // 扭曲 10 秒一个来回,time 10 和 110 扭得一样,差别只在转角。
            let settled = try? StageBackdropSnapshot.render(scene: scene, viewSize: size, backingScale: 1, time: 10,
                                                            now: 1 + p.textureTransitionDuration, schemeMix: 1)
            let newAlone = try? StageBackdropSnapshot.render(encoder: encoder, to: b, viewSize: size, backingScale: 1, time: 110, parameters: p)
            if let settled, let newAlone {
                expectEqual(maxDifference(settled, newAlone).max <= 1.0 / 255, true,
                            "换歌转角(GPU): 走完就是新封面在「动画时钟 + 偏移」那个转角")
            } else {
                expectEqual(false, true, "换歌转角(GPU): 走完那一帧画得出来")
            }
            expectEqual(scene.isTransitioning, false, "换歌转角(GPU): 走完收尾")

            expectEqual(scene.setArtwork(b, at: 5, animated: true, phaseOffset: 100), false, "换歌转角(GPU): 同一张、同一个转角不重来")
            expectEqual(scene.setArtwork(b, at: 5, animated: true, phaseOffset: 300), true,
                        "换歌转角(GPU): 同一张专辑封面换了一首歌,照样过渡到新转角")
            expectEqual([scene.fromPhaseOffset, scene.phaseOffset], [100, 300], "换歌转角(GPU): 从旧转角过渡到新转角")
            expectEqual(scene.isTransitioning, true, "换歌转角(GPU): 在过渡")

            // 画到 0.2:过渡途中新旧两张转角不同,混合结果烘不成一张。
            _ = try? StageBackdropSnapshot.render(scene: scene, viewSize: size, backingScale: 1, time: 10, now: 5.1, schemeMix: 1)
            let began = scene.crossfade.startTime
            expectEqual(scene.setArtwork(c, at: 5.15, animated: true, phaseOffset: 300), true, "换歌转角(GPU): 同一首歌又来一张")
            expectEqual(scene.crossfade.startTime == began && [scene.fromPhaseOffset, scene.phaseOffset] == [100, 300], true,
                        "换歌转角(GPU): 过渡途中同一首歌又来一张(比如高清版),目标原地换掉、过渡接着走")
            expectEqual(scene.setArtwork(d, at: 5.2, animated: true, phaseOffset: 700), true, "换歌转角(GPU): 过渡途中又换了一首")
            expectEqual([scene.fromPhaseOffset, scene.phaseOffset], [100, 700],
                        "换歌转角(GPU): 屏上大半还是旧的那张(0.2):留它当「旧」那张")
            expectEqual(scene.crossfade.startTime, 5.2, "换歌转角(GPU): 从这一刻重新过渡")
            _ = try? StageBackdropSnapshot.render(scene: scene, viewSize: size, backingScale: 1, time: 10, now: 5.5, schemeMix: 1)
            expectEqual(scene.setArtwork(c, at: 5.55, animated: true, phaseOffset: 900), true, "换歌转角(GPU): 又换了一首")
            expectEqual([scene.fromPhaseOffset, scene.phaseOffset], [700, 900],
                        "换歌转角(GPU): 屏上大半已经是新的那张(0.6):新的那张升成「旧」那张")
            let after = try? StageBackdropSnapshot.render(scene: scene, viewSize: size, backingScale: 1, time: 10, now: 5.55, schemeMix: 1)
            let dAlone = try? StageBackdropSnapshot.render(encoder: encoder, to: d, viewSize: size, backingScale: 1, time: 710, parameters: p)
            if let after, let dAlone {
                expectEqual(maxDifference(after, dAlone).max <= 1.0 / 255, true, "换歌转角(GPU): 升成「旧」的那张按它自己的转角接着画")
            } else {
                expectEqual(false, true, "换歌转角(GPU): 升成「旧」之后那一帧画得出来")
            }
        }
    }

    // ---- 模糊之后的网格扭曲(审计第 44 条):扭曲量为 0 的那一刻跟不扭一模一样,扭满时看得出来,宽窗口只取中间那一块 ----
    do {
        let size = CGSize(width: 320, height: 200)
        // σ 设小:扭曲挪动的细节不被大半径模糊抹平。
        var sharp = p
        sharp.blurSigmaPoints = 8
        sharp.portraitBlurSigmaPoints = 8
        var unwarped = sharp
        unwarped.meshWarpStrength = 0
        var uncropped = unwarped
        uncropped.meshWarpLandscapeTextureScale = 1
        let art = gradient(side: 32)
        func shot(_ time: Double, _ q: StageBackdropParameters) -> StageBackdropSnapshot.Image? {
            try? StageBackdropSnapshot.render(encoder: encoder, to: art, viewSize: size, backingScale: 1, time: time, parameters: q)
        }
        if let calm = shot(2.5, sharp), let calmUnwarped = shot(2.5, unwarped) {
            expectEqual(maxDifference(calm, calmUnwarped).max == 0, true, "网格扭曲(GPU): 扭曲量为 0 的那一刻(2.5 秒)跟强度 0 一模一样")
        } else {
            expectEqual(false, true, "网格扭曲(GPU): 画得出来")
        }
        if let full = shot(7.5, sharp), let fullUnwarped = shot(7.5, unwarped) {
            let diff = maxDifference(full, fullUnwarped)
            expectEqual(diff.mean > 2.0 / 255, true,
                        "网格扭曲(GPU): 扭满的那一刻(7.5 秒)看得出扭了(平均差 \(String(format: "%.1f", diff.mean * 255)) / 255)")
        }
        if let cropped = shot(2.5, unwarped), let whole = shot(2.5, uncropped) {
            let w = cropped.width, h = cropped.height
            let center = cropped.pixel(w / 2, h / 2) - whole.pixel(w / 2, h / 2)
            var edge = 0.0
            for y in 0..<h {
                let e = cropped.pixel(1, y) - whole.pixel(1, y)
                edge += (abs(e.x) + abs(e.y) + abs(e.z)) / 3
            }
            edge /= Double(h)
            expectEqual(max(abs(center.x), abs(center.y), abs(center.z)) <= 3.0 / 255 && edge > 2.0 / 255, true,
                        "网格扭曲(GPU): 宽窗口取模糊面中间 80%:中心不动、边上取的是往里那一圈(边上平均差 \(String(format: "%.1f", edge * 255)) / 255)")
        }
    }

    // ---- 没有封面、配色、动画 ----
    do {
        let size = CGSize(width: 300, height: 200)
        if let neutral = try? StageBackdropSnapshot.render(encoder: encoder, to: nil, viewSize: size, backingScale: 1, time: 3, parameters: p) {
            let m = meanColor(neutral)
            let chroma = max(m.x, m.y, m.z) - min(m.x, m.y, m.z)
            expectEqual((0.12...0.4).contains(simd_dot(m, StageBackdropColor.lumaWeights)) && chroma < 0.12, true,
                        "背景渲染(GPU): 没有封面时是中性深色渐变")
        }
        let art = gradient(side: 32)
        let dark = try? StageBackdropSnapshot.render(encoder: encoder, to: art, viewSize: size, backingScale: 1, time: 3, parameters: p)
        let light = try? StageBackdropSnapshot.render(encoder: encoder, to: art, viewSize: size, backingScale: 1, time: 3,
                                                      colorScheme: .light, parameters: p)
        if let dark, let light {
            expectEqual(simd_dot(meanColor(light), StageBackdropColor.lumaWeights) > simd_dot(meanColor(dark), StageBackdropColor.lumaWeights),
                        true, "背景渲染(GPU): 亮色配色整体亮一点")
        }
        let again = try? StageBackdropSnapshot.render(encoder: encoder, to: art, viewSize: size, backingScale: 1, time: 3, parameters: p)
        let later = try? StageBackdropSnapshot.render(encoder: encoder, to: art, viewSize: size, backingScale: 1, time: 23, parameters: p)
        if let dark, let again, let later {
            expectEqual(dark.rgba == again.rgba, true, "背景渲染(GPU): 同一时刻画两次一模一样")
            expectEqual(maxDifference(dark, later).mean > 1.0 / 255, true, "背景渲染(GPU): 时钟走了画面就变")
        }
    }

    renderStageBackdropShots(encoder: encoder)
}

/// 调参用的对比截图(只在设了 LYRIMUSE_STAGE_BACKDROP_SHOTS 时跑):每张封面画 3 个时刻、亮色一张、旧版 AMBackdrop
/// 同一时刻一张,再拿前两张封面画一张过渡中途、一张没有封面。
private func renderStageBackdropShots(encoder: StageBackdropEncoder) {
    let env = ProcessInfo.processInfo.environment
    guard let out = env["LYRIMUSE_STAGE_BACKDROP_SHOTS"], !out.isEmpty else { return }
    let outDir = URL(fileURLWithPath: out, isDirectory: true)
    _ = FileIO.createDirectory(outDir)
    var inputs: [URL] = []
    for part in (env["LYRIMUSE_STAGE_BACKDROP_ARTWORK"] ?? "").split(separator: ":") {
        let url = URL(fileURLWithPath: String(part))
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
        if isDirectory.boolValue {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
            inputs += names.filter { ["jpg", "jpeg", "png"].contains(($0 as NSString).pathExtension.lowercased()) }
                .map { url.appendingPathComponent($0) }
        } else {
            inputs.append(url)
        }
    }
    let size = CGSize(width: 1100, height: 700)
    var parameters = StageBackdropParameters.macOS
    if let tuning = env["LYRIMUSE_STAGE_BACKDROP_TUNING"], let data = FileIO.read(URL(fileURLWithPath: tuning)),
       let applied = StageBackdropOverrides(data: data)?.applied(to: parameters) {
        parameters = applied
    }
    func save(_ image: StageBackdropSnapshot.Image?, _ name: String) {
        guard let cg = image?.cgImage() else { return }
        let url = outDir.appendingPathComponent(name)
        if StageBackdropSnapshot.writePNG(cg, to: url) { print("stage-backdrop shot: \(url.path)") }
    }
    var arts: [StageBackdropArtwork] = []
    for url in inputs.prefix(16) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let art = StageBackdropArtwork.prepare(image, side: parameters.artworkSide) else { continue }
        arts.append(art)
        let stem = url.deletingPathExtension().lastPathComponent
        for t in [0.0, 45, 90] {
            save(try? StageBackdropSnapshot.render(encoder: encoder, to: art, viewSize: size, backingScale: 2, time: t,
                                                   parameters: parameters), "\(stem)-t\(Int(t)).png")
        }
        save(try? StageBackdropSnapshot.render(encoder: encoder, to: art, viewSize: size, backingScale: 2, time: 0,
                                               colorScheme: .light, parameters: parameters), "\(stem)-light.png")
        if let baked = AMBackdrop.bake(image),
           let ctx = CGContext(data: nil, width: Int(size.width) * 2, height: Int(size.height) * 2, bitsPerComponent: 8,
                               bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.scaleBy(x: 2, y: 2)
            AMBackdrop.drawFrame(baked, in: ctx, size: size, time: 0)
            if let legacy = ctx.makeImage(), StageBackdropSnapshot.writePNG(legacy, to: outDir.appendingPathComponent("\(stem)-legacy.png")) {
                print("stage-backdrop shot: \(outDir.appendingPathComponent("\(stem)-legacy.png").path)")
            }
        }
    }
    if arts.count >= 2 {
        save(try? StageBackdropSnapshot.render(encoder: encoder, from: arts[0], to: arts[1], transitionMix: 0.5, viewSize: size,
                                               backingScale: 2, time: 0, parameters: parameters), "transition-mid.png")
    }
    save(try? StageBackdropSnapshot.render(encoder: encoder, to: nil, viewSize: size, backingScale: 2, time: 0,
                                           parameters: parameters), "neutral.png")
}
