import Foundation
import simd

/// 可分离高斯核,拆成「成对双线性采样」:相邻两个纹素 i、i+1 合成一次线性过滤采样,偏移落在两者按权重的重心上,
/// 每边的采样次数减半(做法同 Lyricify-Backgrounds 的 σ 42.5 核,这里按任意 σ 现算)。
public struct StageBackdropKernel: Equatable, Sendable {
    public struct Tap: Equatable, Sendable {
        /// 离中心多少个纹素(线性过滤采样的位置)。
        public let offset: Double
        /// 这一次采样的权重(两侧各用一次)。
        public let weight: Double

        public init(offset: Double, weight: Double) {
            self.offset = offset
            self.weight = weight
        }
    }

    /// 每边最多几次采样:半径最多 2 × maxTaps 个纹素。着色器里的数组按这个长度声明。
    public static let maxTaps = 64

    public let sigma: Double
    /// 核半径(纹素),取 ⌈3σ⌉。
    public let radius: Int
    public let centerWeight: Double
    public let taps: [Tap]

    public init(sigma: Double, radius: Int, centerWeight: Double, taps: [Tap]) {
        self.sigma = sigma
        self.radius = radius
        self.centerWeight = centerWeight
        self.taps = taps
    }

    /// σ(纹素)的高斯核,中心 + 两侧权重和为 1。σ 小到可以忽略时是恒等核。
    public static func gaussian(sigma: Double, radiusInSigmas: Double = 3) -> StageBackdropKernel {
        guard sigma.isFinite, sigma > 0.05 else {
            return StageBackdropKernel(sigma: 0, radius: 0, centerWeight: 1, taps: [])
        }
        let radius = max(1, min(Int((sigma * radiusInSigmas).rounded(.up)), 2 * maxTaps))
        let raw = (0...radius).map { i in exp(-Double(i * i) / (2 * sigma * sigma)) }
        let total = raw[0] + 2 * raw.dropFirst().reduce(0, +)
        let g = raw.map { $0 / total }
        var taps: [Tap] = []
        var i = 1
        while i <= radius {
            if i + 1 <= radius {
                let w = g[i] + g[i + 1]
                taps.append(Tap(offset: (Double(i) * g[i] + Double(i + 1) * g[i + 1]) / w, weight: w))
            } else {
                taps.append(Tap(offset: Double(i), weight: g[i]))
            }
            i += 2
        }
        return StageBackdropKernel(sigma: sigma, radius: radius, centerWeight: g[0], taps: taps)
    }

    /// 展开回逐纹素权重:下标 0 是中心,1…radius 是一侧(线性过滤把一次采样按小数部分分给相邻两个纹素)。
    public var discreteWeights: [Double] {
        var w = [Double](repeating: 0, count: radius + 1)
        w[0] = centerWeight
        for tap in taps {
            let i = Int(tap.offset.rounded(.down))
            let frac = tap.offset - Double(i)
            if i <= radius { w[i] += tap.weight * (1 - frac) }
            if i + 1 <= radius { w[i + 1] += tap.weight * frac }
        }
        return w
    }
}

/// 调色链的 CPU 镜像:着色器 `composite_fragment` 逐像素做的事,同一个顺序、同一组常数。测试拿它对照 GPU 输出。
///
/// 顺序(模糊之后):反预乘 → 提饱和(Rec.709 亮度权重)→ 压黑 × 配色系数 → 混白 → 夹到 0…1 → 压红 / 蓝色表
/// → 抖动 → 夹到 floor…ceiling。全部在 sRGB 编码值上算,不做线性化(同 AM)。提饱和、压黑、混白都是线性的,放在
/// 模糊之前还是之后结果一样(AM 是叠的时候就做),第一个非线性的环节是夹到 0…1,所以必须在模糊之后。
public enum StageBackdropColor {
    public static let lumaWeights = SIMD3<Double>(0.2126, 0.7152, 0.0722)

    public static func saturated(_ c: SIMD3<Double>, by s: Double) -> SIMD3<Double> {
        let luma = simd_dot(c, lumaWeights)
        return SIMD3(repeating: luma) + (c - SIMD3(repeating: luma)) * s
    }

    /// 生效的压黑比例:blackScrimAlpha × 配色系数(亮 → 暗按 schemeMix 插值),夹到 0…1。
    public static func effectiveBlackScrim(_ p: StageBackdropParameters, schemeMix: Double) -> Double {
        let factor = p.factorForLightMode + (p.factorForDarkMode - p.factorForLightMode) * schemeMix
        return min(1, max(0, p.blackScrimAlpha * factor))
    }

    /// 调色链到色表为止(不含抖动和 floor / ceiling)。输入是模糊、反预乘之后的颜色。给了 `viewSize` 就按窗口宽窄取
    /// 提饱和那一档(同 GPU,`tieredSaturation`);不给按宽窗口那一档(`saturation`)。
    public static func chain(_ input: SIMD3<Double>, parameters p: StageBackdropParameters, schemeMix: Double,
                             grade: StageBackdropGradeTable?, viewSize: CGSize? = nil) -> SIMD3<Double> {
        var c = saturated(input, by: viewSize.map { p.tieredSaturation(viewSize: $0) } ?? p.saturation)
        c *= 1 - effectiveBlackScrim(p, schemeMix: schemeMix)
        c = c * (1 - p.whiteScrimAlpha) + SIMD3(repeating: p.whiteScrimAlpha)
        c = simd_clamp(c, SIMD3(repeating: 0), SIMD3(repeating: 1))
        if let grade, p.gradeStrength > 0 {
            c += (grade.sample(c) - c) * p.gradeStrength
        }
        return c
    }

    /// 最后两步:加抖动(`ditherScale` = 0 时不抖,浮点输出用)、夹到 floor…ceiling。
    public static func finish(_ c: SIMD3<Double>, pixelX x: Int, y: Int, parameters p: StageBackdropParameters,
                              ditherScale: Double = 1) -> SIMD3<Double> {
        let d = dither(x: UInt32(truncatingIfNeeded: x), y: UInt32(truncatingIfNeeded: y)) * p.ditherStrength * ditherScale / 255
        return simd_clamp(c + SIMD3(repeating: d), SIMD3(repeating: p.floor), SIMD3(repeating: p.ceiling))
    }

    /// 32 位整数散列(lowbias32,Chris Wellons 公开的常数),着色器 `stage_hash` 逐位相同。
    public static func hash(_ value: UInt32) -> UInt32 {
        var x = value
        x ^= x >> 16
        x = x &* 0x7feb_352d
        x ^= x >> 15
        x = x &* 0x846c_a68b
        x ^= x >> 16
        return x
    }

    /// 像素 (x, y) 的三角分布抖动,范围 (−1, 1):同一个散列拆成两个 16 位均匀数相加。按像素固定、不随帧变,
    /// 慢慢转的背景上不会闪。
    public static func dither(x: UInt32, y: UInt32) -> Double {
        let h = hash(x &+ hash(y &+ 0x9e37_79b9))
        let a = Double(h & 0xffff) / 65535
        let b = Double(h >> 16) / 65535
        return a + b - 1
    }
}

/// 压红 / 蓝色表:`AMBackdrop.lutCorrect`(对 AM 色表采样拟合的多项式)采成 n³ 的立方,RGBA half-float,r 变化最快
/// (同 3D 纹理 replace 的排布)。GPU 用线性过滤的 3D 纹理查,`sample` 是同一套三线性插值。
public struct StageBackdropGradeTable: Sendable {
    public let dimension: Int
    /// RGBA 半精度位模式,长度 n³ × 4。
    public let halfRGBA: [UInt16]

    public init(dimension: Int, halfRGBA: [UInt16]) {
        self.dimension = dimension
        self.halfRGBA = halfRGBA
    }

    /// 33³:比 `AMBackdrop` 的 17³ 更贴近多项式本身。
    public static func amBackdrop(dimension n: Int = 33) -> StageBackdropGradeTable {
        let d = Double(n - 1)
        var bits = [UInt16]()
        bits.reserveCapacity(n * n * n * 4)
        let one = StageBackdropHalf.bits(1)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let v = AMBackdrop.lutCorrect(Double(r) / d, Double(g) / d, Double(b) / d)
                    bits += [StageBackdropHalf.bits(Float(v.0)), StageBackdropHalf.bits(Float(v.1)),
                             StageBackdropHalf.bits(Float(v.2)), one]
                }
            }
        }
        return StageBackdropGradeTable(dimension: n, halfRGBA: bits)
    }

    public func entry(_ r: Int, _ g: Int, _ b: Int) -> SIMD3<Double> {
        let o = ((b * dimension + g) * dimension + r) * 4
        return SIMD3(Double(StageBackdropHalf.float(halfRGBA[o])), Double(StageBackdropHalf.float(halfRGBA[o + 1])),
                     Double(StageBackdropHalf.float(halfRGBA[o + 2])))
    }

    /// 三线性插值(输入先夹到 0…1)。着色器按 c·(n−1)/n + 0.5/n 取纹理坐标,落点同这里的 c·(n−1)。
    public func sample(_ c: SIMD3<Double>) -> SIMD3<Double> {
        let n = dimension
        let p = simd_clamp(c, SIMD3(repeating: 0), SIMD3(repeating: 1)) * Double(n - 1)
        let i0 = SIMD3<Int>(Int(p.x.rounded(.down)), Int(p.y.rounded(.down)), Int(p.z.rounded(.down)))
        let i1 = SIMD3<Int>(min(i0.x + 1, n - 1), min(i0.y + 1, n - 1), min(i0.z + 1, n - 1))
        let f = p - SIMD3(Double(i0.x), Double(i0.y), Double(i0.z))
        func lerp(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ t: Double) -> SIMD3<Double> { a + (b - a) * t }
        let c00 = lerp(entry(i0.x, i0.y, i0.z), entry(i1.x, i0.y, i0.z), f.x)
        let c10 = lerp(entry(i0.x, i1.y, i0.z), entry(i1.x, i1.y, i0.z), f.x)
        let c01 = lerp(entry(i0.x, i0.y, i1.z), entry(i1.x, i0.y, i1.z), f.x)
        let c11 = lerp(entry(i0.x, i1.y, i1.z), entry(i1.x, i1.y, i1.z), f.x)
        return lerp(lerp(c00, c10, f.y), lerp(c01, c11, f.y), f.z)
    }
}

/// IEEE 754 binary16 与 Float 互转(就近舍入到偶数)。不用 Swift 的 `Float16`:x86_64 的 macOS 上没有这个类型。
public enum StageBackdropHalf {
    public static func bits(_ value: Float) -> UInt16 {
        let f = value.bitPattern
        let sign = UInt16(truncatingIfNeeded: (f >> 16) & 0x8000)
        let exponent = Int((f >> 23) & 0xff)
        let mantissa = f & 0x7f_ffff
        if exponent == 0xff { return sign | 0x7c00 | (mantissa != 0 ? 0x200 : 0) }
        let e = exponent - 127 + 15
        if e >= 0x1f { return sign | 0x7c00 }
        if e <= 0 {
            guard e >= -10 else { return sign }
            let m = mantissa | 0x80_0000
            let shift = UInt32(14 - e)
            var h = m >> shift
            let rest = m & ((1 << shift) - 1)
            let halfway = UInt32(1) << (shift - 1)
            if rest > halfway || (rest == halfway && h & 1 == 1) { h += 1 }
            return sign | UInt16(truncatingIfNeeded: h)
        }
        var h = UInt32(e) << 10 | (mantissa >> 13)
        let rest = mantissa & 0x1fff
        if rest > 0x1000 || (rest == 0x1000 && h & 1 == 1) { h += 1 }
        return sign | UInt16(truncatingIfNeeded: h)
    }

    public static func float(_ bits: UInt16) -> Float {
        let sign: Float = bits & 0x8000 != 0 ? -1 : 1
        let exponent = Int((bits >> 10) & 0x1f)
        let mantissa = Float(bits & 0x3ff)
        switch exponent {
        case 0: return sign * mantissa * Float(pow(2.0, -24.0))
        case 0x1f: return mantissa == 0 ? sign * .infinity : .nan
        default: return sign * (1 + mantissa / 1024) * Float(pow(2.0, Double(exponent - 15)))
        }
    }
}

/// CSS 的 ease-in-out:cubic-bezier(0.42, 0, 0.58, 1)。换封面、换配色的过渡都用它。
public enum StageBackdropEasing {
    public static func easeInOut(_ x: Double) -> Double {
        guard x.isFinite else { return 1 }
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let p1 = 0.42, p2 = 0.58
        func bezier(_ t: Double, _ a: Double, _ b: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
        }
        func slope(_ t: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * p1 + 6 * u * t * (p2 - p1) + 3 * t * t * (1 - p2)
        }
        // 先牛顿迭代求曲线参数 t(x(t) = x),导数太小时退回二分;y 的两个控制点是 0 和 1。
        var t = x
        for _ in 0..<8 {
            let error = bezier(t, p1, p2) - x
            if abs(error) < 1e-9 { break }
            let d = slope(t)
            if abs(d) < 1e-6 { break }
            t = min(1, max(0, t - error / d))
        }
        var lo = 0.0, hi = 1.0
        if abs(bezier(t, p1, p2) - x) > 1e-7 {
            t = x
            for _ in 0..<40 {
                if bezier(t, p1, p2) < x { lo = t } else { hi = t }
                t = (lo + hi) / 2
            }
        }
        return bezier(t, 0, 1)
    }
}
