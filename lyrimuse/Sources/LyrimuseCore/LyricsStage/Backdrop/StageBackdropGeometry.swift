import CoreGraphics
import Foundation
import simd

/// 二维仿射变换 p' = M·p + t(双精度)。舞台背景的几何都在 CPU 上用它算好,再折成 float4x4 交给着色器;
/// 测试拿同一份数学对照 GPU 的输出。
public struct StageAffine2D: Equatable, Sendable {
    /// p'.x = m00·x + m01·y + tx,p'.y = m10·x + m11·y + ty。
    public var m00: Double, m01: Double, m10: Double, m11: Double
    public var tx: Double, ty: Double

    public init(m00: Double, m01: Double, m10: Double, m11: Double, tx: Double, ty: Double) {
        self.m00 = m00
        self.m01 = m01
        self.m10 = m10
        self.m11 = m11
        self.tx = tx
        self.ty = ty
    }

    public static let identity = StageAffine2D(m00: 1, m01: 0, m10: 0, m11: 1, tx: 0, ty: 0)

    /// 逆时针转 `angle` 弧度(y 向上)。
    public static func rotation(_ angle: Double) -> StageAffine2D {
        let c = cos(angle), s = sin(angle)
        return StageAffine2D(m00: c, m01: -s, m10: s, m11: c, tx: 0, ty: 0)
    }

    public static func scale(_ sx: Double, _ sy: Double) -> StageAffine2D {
        StageAffine2D(m00: sx, m01: 0, m10: 0, m11: sy, tx: 0, ty: 0)
    }

    public static func translation(_ x: Double, _ y: Double) -> StageAffine2D {
        StageAffine2D(m00: 1, m01: 0, m10: 0, m11: 1, tx: x, ty: y)
    }

    /// 复合:先做右边、再做左边(同矩阵乘法)。
    public static func * (lhs: StageAffine2D, rhs: StageAffine2D) -> StageAffine2D {
        StageAffine2D(
            m00: lhs.m00 * rhs.m00 + lhs.m01 * rhs.m10, m01: lhs.m00 * rhs.m01 + lhs.m01 * rhs.m11,
            m10: lhs.m10 * rhs.m00 + lhs.m11 * rhs.m10, m11: lhs.m10 * rhs.m01 + lhs.m11 * rhs.m11,
            tx: lhs.m00 * rhs.tx + lhs.m01 * rhs.ty + lhs.tx, ty: lhs.m10 * rhs.tx + lhs.m11 * rhs.ty + lhs.ty)
    }

    public func apply(_ p: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2(m00 * p.x + m01 * p.y + tx, m10 * p.x + m11 * p.y + ty)
    }

    /// 逆变换;退化(行列式接近 0)时 nil。
    public var inverse: StageAffine2D? {
        let det = m00 * m11 - m01 * m10
        guard det.isFinite, abs(det) > 1e-12 else { return nil }
        let i00 = m11 / det, i01 = -m01 / det, i10 = -m10 / det, i11 = m00 / det
        return StageAffine2D(m00: i00, m01: i01, m10: i10, m11: i11,
                             tx: -(i00 * tx + i01 * ty), ty: -(i10 * tx + i11 * ty))
    }

    /// 嵌进列主序 float4x4(同 MSL 的 float4x4),z 不动。
    public var matrix: simd_float4x4 {
        simd_float4x4(columns: (
            SIMD4<Float>(Float(m00), Float(m10), 0, 0),
            SIMD4<Float>(Float(m01), Float(m11), 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(Float(tx), Float(ty), 0, 1)))
    }
}

/// 舞台背景的几何。三套坐标:
/// - NDC:x、y ∈ [−1, 1],y 向上(Metal 渲染目标的约定;纹理行 0 在 y = +1 那一侧)。
/// - 单位空间:原点在视图中心,y 向上,视图长边的一半 = 1(同 `AMBackdrop`)。宽窗口 x ∈ [−1, 1]、y ∈ [−高/宽, 高/宽]。
/// - 副本方块:[−1, 1]²,纹理坐标 uv = (x·0.5 + 0.5, 0.5 − y·0.5),封面图的上沿在 y = +1。
public enum StageBackdropGeometry {
    /// 单位空间 → NDC 的缩放(Apple 的 `viewMatrix`):(长边 / 宽, 长边 / 高)。
    public static func viewScale(viewSize: CGSize) -> SIMD2<Double> {
        let w = max(1, Double(viewSize.width)), h = max(1, Double(viewSize.height))
        let longSide = max(w, h)
        return SIMD2(longSide / w, longSide / h)
    }

    public static func viewTransform(viewSize: CGSize) -> StageAffine2D {
        let s = viewScale(viewSize: viewSize)
        return .scale(s.x, s.y)
    }

    /// 第 i 份副本在时刻 t 的自转角(弧度,y 向上时逆时针为正;默认顺时针,所以为负)。先按圈数取小数部分,
    /// 跑得再久也不丢精度。
    public static func spinAngle(model i: Int, time t: Double, parameters p: StageBackdropParameters) -> Double {
        let turns = t * p.rotationScale / p.models[i].timeScale
        let fraction = turns - turns.rounded(.down)
        return (p.clockwise ? -1 : 1) * 2 * Double.pi * fraction
    }

    /// 第 i 份副本绕视图中心的公转角:沿 `parent` 链把各级的自转角加起来(没有 parent 是 0)。
    public static func orbitAngle(model i: Int, time t: Double, parameters p: StageBackdropParameters) -> Double {
        var angle = 0.0
        var next = p.models[i].parent
        var hops = 0
        while let k = next, p.models.indices.contains(k), hops < p.models.count {
            angle += spinAngle(model: k, time: t, parameters: p)
            next = p.models[k].parent
            hops += 1
        }
        return angle
    }

    /// 第 i 份副本的模型变换(Apple 的 `models[i].mtx`):副本方块 → 单位空间 = 公转 · 平移 · 缩放 · 自转。
    /// 先在单位空间里转好再交给 `viewMatrix` 拉成视图比例,所以宽窗口里副本还是正方形、公转轨迹还是圆。
    public static func modelTransform(model i: Int, time t: Double, parameters p: StageBackdropParameters) -> StageAffine2D {
        let m = p.models[i]
        return .rotation(orbitAngle(model: i, time: t, parameters: p))
            * .translation(m.offsetX, m.offsetY)
            * .scale(m.halfSide, m.halfSide)
            * .rotation(spinAngle(model: i, time: t, parameters: p))
    }

    /// 低频脉冲(「随音乐律动」,`StageBackdropPulseFollower`)的整体缩放:三份副本一起以视图中心为原点放大,底图不跟。
    /// Lyricify-Backgrounds 在 NDC 里乘 `ImageScale()`;单位空间的原点也在视图中心,先乘后乘等价。夹在 1…2(小于 1
    /// 会露出底图的边)。
    public static func pulse(_ scale: Double) -> StageAffine2D {
        let s = scale.isFinite ? min(2, max(1, scale)) : 1
        return .scale(s, s)
    }

    /// 带脉冲缩放的模型变换:`pulse(pulseScale) · modelTransform`。
    public static func modelTransform(model i: Int, time t: Double, parameters p: StageBackdropParameters,
                                      pulseScale: Double) -> StageAffine2D {
        pulse(pulseScale) * modelTransform(model: i, time: t, parameters: p)
    }

    /// 副本方块坐标 → 封面纹理坐标。
    public static func textureCoordinate(quad q: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2(q.x * 0.5 + 0.5, 0.5 - q.y * 0.5)
    }

    /// 离屏纹理 (x, y) 号纹素中心的 NDC(行 0 在上)。
    public static func ndc(texelX x: Int, y: Int, width: Int, height: Int) -> SIMD2<Double> {
        SIMD2((Double(x) + 0.5) / Double(width) * 2 - 1, 1 - (Double(y) + 0.5) / Double(height) * 2)
    }

    /// 单位空间里一点上叠在最上面的是哪一层(硬边判定,不算羽化):nil = 底图(半边长 1 的 aspect-fill 方块,不转);
    /// `quad` 是那一层的方块坐标。底图之后按 0、1、2 的顺序叠,后叠的盖住先叠的(同 Music.app 的实例化绘制)。
    public static func topLayer(atUnit u: SIMD2<Double>, time t: Double, parameters p: StageBackdropParameters,
                                pulseScale: Double = 1) -> (model: Int?, quad: SIMD2<Double>) {
        var hit: (model: Int?, quad: SIMD2<Double>) = (nil, u)
        for i in 0..<StageBackdropParameters.modelCount {
            guard let inverse = modelTransform(model: i, time: t, parameters: p, pulseScale: pulseScale).inverse else { continue }
            let q = inverse.apply(u)
            if abs(q.x) <= 1, abs(q.y) <= 1 { hit = (i, q) }
        }
        return hit
    }
}

/// 低频网格扭曲(Apple 的 `meshWarpTimeScale` 那一项)。不用 Lyricify / YouLy+ 的网格控制点(那些数据可能源自 Apple),
/// 自己写一个低频正弦位移场:x、y 各两个平面波,空间波长 2.5–5 个单位(一个视图宽里不到两个起伏),时间上各分量的
/// 角频率互不成整数比,画面不会周期性地重复。在旋转那一步(模糊之前)对采样位置做位移,着色器里同一份公式。
public enum StageBackdropWarp {
    /// 一个平面波分量:位移 = weight · sin(frequency · (kx·x + ky·y) + omega · time / meshWarpTimeScale + phase)。
    public struct Mode: Equatable, Sendable {
        public let kx: Double, ky: Double, omega: Double, phase: Double, weight: Double
    }

    /// x 方向位移的两个分量。
    public static let modesX: [Mode] = [
        Mode(kx: 0.37, ky: 1.31, omega: 0.91, phase: 1.3, weight: 0.62),
        Mode(kx: 1.73, ky: -1.12, omega: 0.63, phase: 4.1, weight: 0.38),
    ]
    /// y 方向位移的两个分量。
    public static let modesY: [Mode] = [
        Mode(kx: 1.47, ky: -0.29, omega: 0.77, phase: 2.2, weight: 0.62),
        Mode(kx: 1.05, ky: 1.61, omega: 0.51, phase: 0.7, weight: 0.38),
    ]

    /// 四个分量此刻的时间相位(x0, x1, y0, y1),已对 2π 取模:在 CPU 上用双精度算好再交给着色器,
    /// 跑上几天 float 的 time 也不会抖。
    public static func phases(time t: Double, parameters p: StageBackdropParameters) -> SIMD4<Double> {
        let tau = t / p.meshWarpTimeScale
        let all = modesX + modesY
        func phase(_ m: Mode) -> Double {
            let v = (m.omega * tau + m.phase).truncatingRemainder(dividingBy: 2 * Double.pi)
            return v < 0 ? v + 2 * Double.pi : v
        }
        return SIMD4(phase(all[0]), phase(all[1]), phase(all[2]), phase(all[3]))
    }

    /// 单位空间一点的位移(单位空间长度)。幅度上限 = meshWarpAmplitude(两个分量的权重和为 1)。
    public static func displacement(atUnit u: SIMD2<Double>, phases ph: SIMD4<Double>,
                                    parameters p: StageBackdropParameters) -> SIMD2<Double> {
        let f = p.meshWarpFrequency
        func wave(_ m: Mode, _ phase: Double) -> Double { m.weight * sin(f * (m.kx * u.x + m.ky * u.y) + phase) }
        let dx = wave(modesX[0], ph.x) + wave(modesX[1], ph.y)
        let dy = wave(modesY[0], ph.z) + wave(modesY[1], ph.w)
        return p.meshWarpAmplitude * SIMD2(dx, dy)
    }
}

/// 离屏低分辨率面的尺寸与模糊半径。先叠后模糊这几步都在这张面上做,只有最后的调色合成是满分辨率。
public struct StageBackdropLayout: Equatable, Sendable {
    /// 视图尺寸(点)。
    public let viewSize: CGSize
    public let backingScale: Double
    /// 离屏面的纹素尺寸。
    public let offscreenWidth: Int
    public let offscreenHeight: Int
    /// 每个纹素对应多少点。
    public let pointsPerTexel: Double
    /// 模糊 σ(点、纹素)。
    public let sigmaPoints: Double
    public let sigmaTexels: Double
    /// 最终合成的像素尺寸(CAMetalLayer 的 drawableSize)。
    public let drawableWidth: Int
    public let drawableHeight: Int

    /// σ 折成纹素的上限:核取 3σ,成对双线性采样每边最多 `StageBackdropKernel.maxTaps` 个,σ 再大就降离屏分辨率。
    public static let maxSigmaTexels = 40.0
    public static let maxOffscreenSide = 2048
    public static let minOffscreenSide = 8

    public static func make(viewSize: CGSize, backingScale: Double, parameters p: StageBackdropParameters) -> StageBackdropLayout {
        let w = max(1, Double(viewSize.width)), h = max(1, Double(viewSize.height))
        let scale = backingScale.isFinite ? max(0.5, backingScale) : 1
        // σ 按窗口宽窄分档(宽 120 / 窄 85 点,审计第 43 条),再按 `blurReferenceWidth` 折算。
        let tiered = p.tieredBlurSigmaPoints(viewSize: CGSize(width: w, height: h))
        let sigma = tiered * (p.blurReferenceWidth > 0 ? w / p.blurReferenceWidth : 1)
        let points = max(p.offscreenPointsPerTexel, sigma / maxSigmaTexels, 1 / scale,
                         max(w, h) / Double(maxOffscreenSide))
        let drawable = scale * p.drawableScale
        return StageBackdropLayout(
            viewSize: CGSize(width: w, height: h), backingScale: scale,
            offscreenWidth: max(minOffscreenSide, Int((w / points).rounded(.up))),
            offscreenHeight: max(minOffscreenSide, Int((h / points).rounded(.up))),
            pointsPerTexel: points, sigmaPoints: sigma, sigmaTexels: sigma / points,
            drawableWidth: max(1, Int((w * drawable).rounded())),
            drawableHeight: max(1, Int((h * drawable).rounded())))
    }
}
