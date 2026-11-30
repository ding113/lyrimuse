import CoreGraphics
import Foundation

/// 换封面的交叉过渡(Apple 的 `textureTransitionMix`):着色器里有「旧」「新」两张封面,在模糊之前按混合值逐像素混,
/// 几何和转动相位一直连续。这里只管时间和决策,纹理由 `StageBackdropScene` 按返回的动作摆。
///
/// - 过渡途中又来一张:把屏上**正显示的**混合结果(最后一帧用的混合值)烘成新的「旧」那张,从它接着过渡到新封面,
///   画面不跳。两张封面转角一样时在同一个 uv 上混,所以混合结果本身就能存成一张封面纹理;转角不一样(中途换了歌,
///   审计第 46 条)时烘不成一张,由 `StageBackdropScene.setArtwork` 另行处理。
/// - 曲线默认线性、时长 0.5 秒(Lyricify;AM 的不知道,审计第 45 条),`easesInOut` 可改回 ease-in-out。
/// - 连续几次换封面、中间一帧都没画出来:只换目标、「旧」那张不动(合并成一次过渡)。
/// - 不可见、还没画过第一帧时换封面:直接换上,不过渡。
public struct StageBackdropCrossfade: Equatable, Sendable {
    /// 「旧」那张纹理怎么处理。
    public enum FromAction: Equatable, Sendable {
        /// 不过渡:丢掉「旧」那张,只留新封面。
        case drop
        /// 原来的封面整张变成「旧」那张,从 0 开始过渡。
        case promote
        /// 目标还没上过屏:「旧」那张不动,只换目标,过渡从 0 重新计时。
        case keep
        /// 过渡途中:把「旧」「当前目标」按屏上那一帧的混合值烘成新的「旧」那张,再从 0 过渡到新目标。
        case bake(mix: Double)
    }

    /// 过渡时长(秒)。
    public var duration: Double
    /// 过渡曲线:false = 线性,true = ease-in-out(cubic-bezier 0.42, 0, 0.58, 1)。
    public var easesInOut: Bool
    /// 过渡开始的时刻;nil = 没在过渡(只显示目标)。
    public private(set) var startTime: Double?
    /// 换目标之后画到屏上的最后一帧用的混合值;nil = 换目标之后一帧都还没画。
    public private(set) var displayedMix: Double?

    public init(duration: Double, easesInOut: Bool = false) {
        self.duration = duration
        self.easesInOut = easesInOut
    }

    /// 线性进度 0…1;不在过渡时 1。
    public func progress(at now: Double) -> Double {
        guard let start = startTime else { return 1 }
        guard duration > 0 else { return 1 }
        return min(1, max(0, (now - start) / duration))
    }

    /// 着色器用的混合值(过曲线之后):0 = 只有「旧」那张,1 = 只有目标。
    public func mix(at now: Double) -> Double {
        let t = progress(at: now)
        return easesInOut ? StageBackdropEasing.easeInOut(t) : t
    }

    /// `mix` 的反函数:要画混合值为 `mix` 的那一帧,线性进度该是多少(离屏截图用)。
    public func progress(forMix mix: Double) -> Double {
        let m = mix.isFinite ? min(1, max(0, mix)) : 1
        guard easesInOut else { return m }
        var lo = 0.0, hi = 1.0
        for _ in 0..<50 {
            let t = (lo + hi) / 2
            if StageBackdropEasing.easeInOut(t) < m { lo = t } else { hi = t }
        }
        return (lo + hi) / 2
    }

    /// 还在过渡(包括已经走完、还没 `settle` 的那一刻)。
    public var isTransitioning: Bool { startTime != nil }

    /// 换成新目标。`animated` = false(不可见、还没画过第一帧、时长为 0)时直接换上。
    public mutating func retarget(at now: Double, animated: Bool) -> FromAction {
        guard animated, duration > 0 else {
            startTime = nil
            displayedMix = nil
            return .drop
        }
        guard startTime != nil else {
            startTime = now
            displayedMix = nil
            return .promote
        }
        let shown = displayedMix
        startTime = now
        displayedMix = nil
        guard let shown, shown > 1e-4 else { return .keep }
        return shown >= 1 - 1e-4 ? .promote : .bake(mix: shown)
    }

    /// 这一帧按 `mix` 画到了屏上。
    public mutating func markDisplayed(mix: Double) {
        guard startTime != nil else { return }
        displayedMix = mix
    }

    /// 走完了就收尾,返回 true(调用方这时放掉「旧」那张纹理)。
    public mutating func settle(at now: Double) -> Bool {
        guard let start = startTime, now - start >= duration else { return false }
        startTime = nil
        displayedMix = nil
        return true
    }
}

/// 一个标量的缓动过渡(切换暗 / 亮配色时的 schemeMix):从当前值出发,过渡途中再改目标也从屏上的值接着走。
public struct StageBackdropRamp: Equatable, Sendable {
    public private(set) var from: Double
    public private(set) var to: Double
    public private(set) var startTime: Double?
    public private(set) var duration: Double

    public init(value: Double) {
        from = value
        to = value
        duration = 0
    }

    public func value(at now: Double) -> Double {
        guard let start = startTime, duration > 0 else { return to }
        let t = min(1, max(0, (now - start) / duration))
        return from + (to - from) * StageBackdropEasing.easeInOut(t)
    }

    public func isRunning(at now: Double) -> Bool {
        guard let start = startTime else { return false }
        return now - start < duration
    }

    public mutating func retarget(_ target: Double, at now: Double, duration: Double, animated: Bool) {
        let current = value(at: now)
        guard target != to else { return }
        guard animated, duration > 0 else {
            from = target
            to = target
            startTime = nil
            return
        }
        from = current
        to = target
        startTime = now
        self.duration = duration
    }
}

/// 一张备好的封面:缩成 side² 的 sRGB 编码 RGBA8(不透明,行 0 是图的上沿),外加内容散列(同一张图重设不重来)。
public struct StageBackdropArtwork: Equatable, Sendable {
    public let side: Int
    public let rgba: [UInt8]
    public let contentHash: UInt64

    public init(side: Int, rgba: [UInt8]) {
        self.side = side
        self.rgba = rgba
        var h: UInt64 = 0xcbf2_9ce4_8422_2325 ^ UInt64(side)
        for byte in rgba {
            h ^= UInt64(byte)
            h = h &* 0x0000_0100_0000_01b3
        }
        contentHash = h
    }

    /// 封面居中裁成正方形(aspect-fill,不拉伸)、缩到 side²。颜色转成 sRGB(和 CAMetalLayer 的色彩空间一致),
    /// 透明的地方垫黑。会整张解码,别在主线程调。
    public static func prepare(_ image: CGImage, side: Int = 128) -> StageBackdropArtwork? {
        guard image.width > 0, image.height > 0, side > 0,
              let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let w = Double(image.width), h = Double(image.height), s = Double(side)
        let scale = max(s / w, s / h)
        let dw = w * scale, dh = h * scale
        ctx.draw(image, in: CGRect(x: (s - dw) / 2, y: (s - dh) / 2, width: dw, height: dh))
        guard let data = ctx.data else { return nil }
        let bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: side * side * 4))
        return StageBackdropArtwork(side: side, rgba: bytes)
    }

    /// 没有封面时的中性深色渐变:上浅下深,左上再垫一团很淡的柔光,转起来有一点明暗起伏。
    public static func neutral(side: Int, top: [Double], bottom: [Double]) -> StageBackdropArtwork {
        let n = max(2, side)
        var bytes = [UInt8](repeating: 255, count: n * n * 4)
        for y in 0..<n {
            let t = Double(y) / Double(n - 1)
            for x in 0..<n {
                let dx = Double(x) / Double(n - 1) - 0.3, dy = t - 0.25
                let glow = 0.06 * exp(-(dx * dx + dy * dy) / 0.08)
                let o = (y * n + x) * 4
                for ch in 0..<3 {
                    let v = top[ch] * (1 - t) + bottom[ch] * t + glow
                    bytes[o + ch] = UInt8(max(0, min(255, (v * 255).rounded())))
                }
            }
        }
        return StageBackdropArtwork(side: n, rgba: bytes)
    }
}
