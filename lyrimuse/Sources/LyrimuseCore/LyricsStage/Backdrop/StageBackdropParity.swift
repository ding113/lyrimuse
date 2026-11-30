import CoreGraphics
import Foundation
import simd

// 歌词舞台背景按「离 Apple Music 原版最近」补齐的几项纯计算(审计 `docs/research/lyrics-rewrite/16-am-parity-audit.md`
// 第 43、44、46 条,做法和取值见 `20-am-parity-backdrop.md`):
// - 饱和度、模糊 σ 按窗口宽窄分档(`StageBackdropParameters.tieredSaturation(viewSize:)` 等);
// - 模糊之后的网格扭曲(`StageBackdropMeshWarp`):结构照 Lyricify-Backgrounds 的歌词态「pinch」
//   (https://github.com/WXRIW/Lyricify-Backgrounds,提交 cbef8a66,Apache License 2.0),控制点数据自己生成;
// - 换歌时的起始转角(`StageBackdropPhase`):照原版 Lyrimuse 的 `stableSeed` + `AMBackdrop.startTime`;
// - 暗 / 亮两套系数跟 App 的外观走(`StageBackdropColorScheme.resolved`,第 47 条)。
// 着色器里同样的公式在 `StageBackdropShaders`;selftest 用这里的 CPU 版对照。

// MARK: - 按窗口宽窄分档(第 43 条)

extension StageBackdropParameters {
    /// 宽窗口那一档的权重 0…1:宽 / 高在 `orientationAspect` ± `orientationBlend` / 2 之间按 smoothstep 过渡,
    /// 窄于这一段是 0(窄窗口那一档)、宽于这一段是 1(宽窗口那一档)。尺寸不对时按宽窗口算。
    public func landscapeWeight(viewSize: CGSize) -> Double {
        let w = Double(viewSize.width), h = Double(viewSize.height)
        guard w.isFinite, h.isFinite, w > 0, h > 0 else { return 1 }
        let aspect = w / h
        let half = orientationBlend / 2
        guard half > 1e-9 else { return aspect > orientationAspect ? 1 : 0 }
        let x = min(1, max(0, (aspect - (orientationAspect - half)) / (2 * half)))
        return x * x * (3 - 2 * x)
    }

    /// 这个视图尺寸下的提饱和倍数:窄窗口 `portraitSaturation` → 宽窗口 `saturation`,按 `landscapeWeight` 插值。
    public func tieredSaturation(viewSize: CGSize) -> Double {
        let k = landscapeWeight(viewSize: viewSize)
        return portraitSaturation + (saturation - portraitSaturation) * k
    }

    /// 这个视图尺寸下的模糊 σ(点,`blurReferenceWidth` 折算之前):窄 `portraitBlurSigmaPoints` → 宽 `blurSigmaPoints`。
    public func tieredBlurSigmaPoints(viewSize: CGSize) -> Double {
        let k = landscapeWeight(viewSize: viewSize)
        return portraitBlurSigmaPoints + (blurSigmaPoints - portraitBlurSigmaPoints) * k
    }

    /// 这个视图尺寸下扭曲取模糊面中间多大一块:窄 `meshWarpPortraitTextureScale` → 宽 `meshWarpLandscapeTextureScale`。
    public func meshWarpTextureScale(viewSize: CGSize) -> Double {
        let k = landscapeWeight(viewSize: viewSize)
        return meshWarpPortraitTextureScale + (meshWarpLandscapeTextureScale - meshWarpPortraitTextureScale) * k
    }
}

// MARK: - 模糊之后的网格扭曲(第 44 条)

/// 网格扭曲。Lyricify 的做法:一套控制点网格(From 是规则格子、To 是扭过的格子)→ 结构化网格上的 Catmull–Clark 细分 →
/// 顶点位置 = lerp(From, To, smoothstep(相位)),相位是 10 秒一个来回的三角波 → 网格采样已经模糊好的那张面,只取中间
/// 一块(横屏 80%)。这里保留这套结构,改动:
/// - 控制点数据自己生成(`offsets`):研究笔记提醒 Lyricify 的预设可能源自 Apple,只学结构不搬数据;
/// - 细分取极限:规则四边形网格上 Catmull–Clark 的极限曲面就是均匀双三次 B 样条,直接按 B 样条求值(`displacement`);
/// - 不画网格几何,在合成那一步对每个像素反着取样:位移场直接定义在「屏幕 → 模糊面」这个方向上(`textureCoordinate`),
///   效果同「把网格往外推」,不会露出空隙,也不用再垫一层不扭的底;
/// - 横竖屏用同一个 9 × 9 网格,只有取多大一块随宽窄过渡,窗口拖过方形时不跳。
public enum StageBackdropMeshWarp {
    /// 控制点网格的最大边长(uniform 里留 9 × 9 个位置)。
    public static let maxSide = 9
    public static let maxPoints = maxSide * maxSide

    /// 三角波的相位 0…1:acos(sin(π t / timeScale)) / π,周期 2 × timeScale(Lyricify `PinchVertex`,它的
    /// `meshWarpTimeScale` 是 5,即 10 秒一个来回)。`t` 是背景的动画时钟(暂停时停,扭曲也停)。先对一个周期取余,
    /// 跑很久也不丢精度。
    public static func phase(time t: Double, timeScale: Double) -> Double {
        guard t.isFinite, timeScale.isFinite, timeScale > 0 else { return 0 }
        let period = 2 * timeScale
        var r = t.truncatingRemainder(dividingBy: period)
        if r < 0 { r += period }
        let v = acos(min(1, max(-1, sin(Double.pi * r / timeScale)))) / Double.pi
        return min(1, max(0, v))
    }

    /// 这一刻的扭曲量:smoothstep(相位) × `meshWarpStrength`。
    public static func mix(time t: Double, parameters p: StageBackdropParameters) -> Double {
        let ph = phase(time: t, timeScale: p.meshWarpTimeScale)
        let strength = p.meshWarpStrength.isFinite ? max(0, p.meshWarpStrength) : 0
        return ph * ph * (3 - 2 * ph) * strength
    }

    /// 控制点的位移(行主序,行 0 在上;uv 单位:x 向右、y 向下,视图宽、高各为 1)。自己生成的数据(系数是这里自定的,
    /// 跟 Lyricify 的预设无关):
    /// - 里面:每个分量两个低频平面波,垂直于边的那个分量乘 sin(π·坐标),到边上归零;
    /// - 边上:只往外推 `edgePush`(相对 `amplitude`),画面边上取样只会往里收、不出模糊面(Lyricify 横屏预设的边也是
    ///   只往外走,竖屏的边钉住不动)。
    /// 只学了 Lyricify 横屏预设的统计特征定幅度:它们按 B 样条求值,位移均方根 0.10–0.17、最大 0.30–0.56(视图宽高
    /// 为 1),边上只往外。这套数据 `amplitude` 0.24、`edgePush` 0.25 时均方根约 0.11、最大约 0.23,不折叠、不出界
    /// (`20-am-parity-backdrop.md` §44)。
    public static func offsets(columns: Int, rows: Int, amplitude: Double, edgePush: Double) -> [SIMD2<Double>] {
        let c = min(maxSide, max(2, columns)), r = min(maxSide, max(2, rows))
        let a = amplitude.isFinite ? max(0, amplitude) : 0
        let e = edgePush.isFinite ? max(0, edgePush) : 0
        var out: [SIMD2<Double>] = []
        out.reserveCapacity(c * r)
        for j in 0..<r {
            for i in 0..<c {
                let x = Double(i) / Double(c - 1), y = Double(j) / Double(r - 1)
                let twoPi = 2 * Double.pi
                let x1: Double = sin(twoPi * (0.23 * x + 0.52 * y) + 0.4)
                let x2: Double = sin(twoPi * (0.71 * x - 0.36 * y) + 2.9)
                let y1: Double = sin(twoPi * (0.48 * x - 0.19 * y) + 1.7)
                let y2: Double = sin(twoPi * (0.31 * x + 0.74 * y) + 5.2)
                let dx = 0.55 * x1 + 0.45 * x2
                let dy = 0.55 * y1 + 0.45 * y2
                let px = e * (2 * x - 1) + sin(Double.pi * x) * dx
                let py = e * (2 * y - 1) + sin(Double.pi * y) * dy
                out.append(SIMD2<Double>(a * px, a * py))
            }
        }
        return out
    }

    /// 均匀三次 B 样条的四个基函数(t ∈ [0, 1],和为 1)。
    public static func basis(_ t: Double) -> SIMD4<Double> {
        let t2 = t * t, t3 = t2 * t
        let u = 1 - t
        let b0: Double = u * u * u
        let b1: Double = 3 * t3 - 6 * t2 + 4
        let b2: Double = -3 * t3 + 3 * t2 + 3 * t + 1
        return SIMD4<Double>(b0, b1, b2, t3) / 6
    }

    /// 控制点网格在 uv 处的位移:双三次 B 样条(规则网格上 Catmull–Clark 细分的极限曲面),出了边按最外一圈控制点
    /// 外延。着色器里同一份公式(`stage_mesh_offset`)。网格不对时 0。
    public static func displacement(at uv: SIMD2<Double>, offsets: [SIMD2<Double>], columns: Int, rows: Int) -> SIMD2<Double> {
        guard columns >= 2, rows >= 2, offsets.count >= columns * rows, uv.x.isFinite, uv.y.isFinite else { return .zero }
        let x = min(1, max(0, uv.x)) * Double(columns - 1)
        let y = min(1, max(0, uv.y)) * Double(rows - 1)
        let i0 = min(Int(x.rounded(.down)), columns - 2)
        let j0 = min(Int(y.rounded(.down)), rows - 2)
        let bx = basis(x - Double(i0)), by = basis(y - Double(j0))
        var sum = SIMD2<Double>(0, 0)
        for b in 0..<4 {
            let j = min(rows - 1, max(0, j0 - 1 + b))
            var row = SIMD2<Double>(0, 0)
            for a in 0..<4 {
                let i = min(columns - 1, max(0, i0 - 1 + a))
                row += bx[a] * offsets[j * columns + i]
            }
            sum += by[b] * row
        }
        return sum
    }

    /// 屏幕 uv → 模糊面的纹理坐标:采样点按位移往回挪,再只取中间 `textureScale` 那一块。mix = 0、textureScale = 1 时
    /// 原样。着色器里同一份公式(`composite_fragment`)。
    public static func textureCoordinate(screen uv: SIMD2<Double>, mix: Double, textureScale s: Double,
                                         offsets: [SIMD2<Double>], columns: Int, rows: Int) -> SIMD2<Double> {
        let g = uv - mix * displacement(at: uv, offsets: offsets, columns: columns, rows: rows)
        return g * s + SIMD2(repeating: (1 - s) / 2)
    }
}

// MARK: - 换歌时的起始转角(第 46 条)

/// 照原版:每首歌按「歌手|歌名」的 FNV-1a 哈希定一个起转时刻(`PlaybackCoordinator.stableSeed` →
/// `AMBackdrop.startTime`:种子对三份周期的最小公倍数 5040 秒取余),同一首歌每次从同一个转角转起;暂停时转动冻结。
public enum StageBackdropPhase {
    /// FNV-1a 64 位,按 UTF-8 字节(原版 `stableSeed`)。
    public static func seed(_ key: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in key.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        return h
    }

    /// 原版的种子写法:「歌手|歌名」。
    public static func seedKey(artist: String, title: String) -> String { "\(artist)|\(title)" }

    /// 这首歌从动画时钟的哪一刻转起(秒,0 ..< `trackPhaseCycleSeconds`)。
    public static func startTime(seedKey key: String, parameters p: StageBackdropParameters) -> Double {
        let cycle = p.trackPhaseCycleSeconds.isFinite ? min(1e9, max(1, p.trackPhaseCycleSeconds)) : 5040
        return Double(seed(key) % UInt64(cycle.rounded()))
    }
}

// MARK: - 暗 / 亮两套系数(第 47 条)

extension StageBackdropColorScheme {
    /// 背景实际用哪套系数。AM 的背景着色器有 `factorForDarkMode` / `factorForLightMode` 两套,按 App 的外观取;
    /// 「音乐」没有自己的外观设置,跟系统走。这里对应的是本 App 的外观(设置 › 通用 › 外观,自动 = 跟系统):
    /// `followsAppAppearance` 开着并且知道 App 是深是浅时照它,否则用嵌入方设的 `explicit`。歌词窗口本身(白字、
    /// 深色的红绿灯和菜单)不跟着变。
    public static func resolved(explicit: StageBackdropColorScheme, appIsDark: Bool?,
                                followsAppAppearance: Bool) -> StageBackdropColorScheme {
        guard followsAppAppearance, let appIsDark else { return explicit }
        return appIsDark ? .dark : .light
    }
}
