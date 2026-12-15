import Foundation

/// 弹簧参数(质量、刚度、阻尼),名字和 Apple 的 `SpringTimingParameters` 对得上。
public struct StageSpringParameters: Codable, Equatable, Sendable {
    public var mass: Double
    public var stiffness: Double
    public var damping: Double

    public init(mass: Double, stiffness: Double, damping: Double) {
        self.mass = max(1e-6, mass)
        self.stiffness = max(1e-6, stiffness)
        self.damping = max(0, damping)
    }

    /// 固有角频率 ω0 = √(k/m)。
    public var omega0: Double { (stiffness / mass).squareRoot() }
    /// 阻尼比 ζ = c / (2√(km))。
    public var dampingRatio: Double { damping / (2 * (stiffness * mass).squareRoot()) }

    /// 按「响应时长 + 阻尼比」给(SwiftUI 的写法):ω = 2π / response,质量 1。
    public static func response(_ response: Double, dampingRatio zeta: Double) -> StageSpringParameters {
        let omega = 2 * Double.pi / max(0.01, response)
        return StageSpringParameters(mass: 1, stiffness: omega * omega, damping: 2 * zeta * omega)
    }

    /// 抬升:m1 k14 c7(ω0 3.742,ζ 0.935)。am-lyrics 从原生二进制取的数,和 Lyrimuse 对录屏拟合的 ω 3.65 / ζ 0.9 互相印证。
    public static let lift = StageSpringParameters(mass: 1, stiffness: 14, damping: 7)
    /// m1 k100 c18(ω0 10,ζ 0.9),LyricsBlossom 公布的行弹簧。现在只给译文显示 / 隐藏(审计第 27 条的临时值)这类过渡用;
    /// 换行用 `lineChange`。
    public static let line = StageSpringParameters(mass: 1, stiffness: 100, damping: 18)
    /// 换行的倍速。原版对着 macOS「音乐」拟合的那一套(弹簧 response 0.62 s、逐行错开 50 ms、景深 0.45 s、缩放 0.5 s)屏上比 AM
    /// 慢(用户对比),曲线形状不变、整套按这个倍速走:几样一起快,彼此还是同步的。见 17 文档「换行偏慢」。
    public static let lineChangeSpeed = 4.0 / 3.0
    /// 换行:原版拟合的逐行弹簧(`LyricsLineStagger.springResponse` 0.62 s、阻尼比 0.84,审计第 11 条)按 `lineChangeSpeed` 加快:
    /// response 0.465 s(ω0 13.5),静止起步、90% 到位约 233 ms(原来 311 ms)。
    public static let lineChange = StageSpringParameters.response(0.62 / lineChangeSpeed, dampingRatio: 0.84)
    /// 整页:临界阻尼、response 0.45 s,原版进出间奏、跳得远、用户滚开过、减弱动态效果时整页一起走的那一条
    /// (`LyricsDepthMotion.lineResponse`,审计第 8、13 条)。
    public static let page = StageSpringParameters.response(0.45, dampingRatio: 1)
}

/// 换行弹簧的一档(AM `lineChangeSpringTimingParametersValues` 是复数,可能按换行节奏分档):这次换行离上一次换行不超过
/// `maxIntervalMs` 毫秒时用这一档。
public struct StageLineChangeSpringTier: Codable, Equatable, Sendable {
    public var maxIntervalMs: Double
    public var spring: StageSpringParameters

    public init(maxIntervalMs: Double, spring: StageSpringParameters) {
        self.maxIntervalMs = maxIntervalMs
        self.spring = spring
    }

    /// 按间隔取档:分档按 `maxIntervalMs` 从小到大找第一档放得下的;都放不下(或没分档)用 `base`。
    public static func spring(intervalMs: Double, tiers: [StageLineChangeSpringTier], base: StageSpringParameters) -> StageSpringParameters {
        let sorted = tiers.sorted { $0.maxIntervalMs < $1.maxIntervalMs }
        return sorted.first { intervalMs <= $0.maxIntervalMs }?.spring ?? base
    }
}

/// 阻尼谐振子的闭式解。位移 x 是离平衡点的距离,向平衡点 0 收敛。没有数值积分,任意 dt 都精确。
public enum StageSpringMath {
    /// 从 (x0, v0) 出发经过 t 秒后的位移和速度。t ≤ 0 原样返回。
    public static func evolve(x0: Double, v0: Double, t: Double, _ p: StageSpringParameters) -> (x: Double, v: Double) {
        guard t > 0 else { return (x0, v0) }
        let w0 = p.omega0
        let zeta = p.dampingRatio
        if abs(zeta - 1) < 1e-6 {
            // 临界阻尼:x = e^{−ω t}(x0 + (v0 + ω x0) t)
            let e = exp(-w0 * t)
            let b = v0 + w0 * x0
            let x = e * (x0 + b * t)
            let v = e * (b - w0 * (x0 + b * t))
            return (x, v)
        } else if zeta < 1 {
            let wd = w0 * (1 - zeta * zeta).squareRoot()
            let decay = zeta * w0
            let e = exp(-decay * t)
            let c = cos(wd * t), s = sin(wd * t)
            let b = (v0 + decay * x0) / wd
            let x = e * (x0 * c + b * s)
            let v = e * (v0 * c - (decay * v0 + w0 * w0 * x0) / wd * s)
            return (x, v)
        } else {
            let root = (zeta * zeta - 1).squareRoot()
            let r1 = -w0 * (zeta - root)
            let r2 = -w0 * (zeta + root)
            let a = (v0 - r2 * x0) / (r1 - r2)
            let b = x0 - a
            let e1 = exp(r1 * t), e2 = exp(r2 * t)
            return (a * e1 + b * e2, a * r1 * e1 + b * r2 * e2)
        }
    }

    /// 从静止的 0 弹到 1 的进度(t 秒),t ≤ 0 为 0。整词抬升、CJK 逐字上浮都用它。
    public static func stepProgress(_ t: Double, _ p: StageSpringParameters) -> Double {
        guard t > 0 else { return 0 }
        return 1 - evolve(x0: 1, v0: 0, t: t, p).x
    }

    /// 单位质量临界阻尼弹簧的阶跃响应,ω = 2π / response:1 − (1 + φ)e^{−φ},φ = 2πt / response。长音强调的包络用它。
    public static func criticalProgress(_ t: Double, response: Double) -> Double {
        guard t > 0 else { return 0 }
        let phi = 2 * Double.pi * t / max(0.001, response)
        return 1 - (1 + phi) * exp(-phi)
    }
}

/// 一个跟着目标走的弹簧值(行位置、景深这类有历史的量)。每帧从当前位置和速度按闭式解走 dt,所以目标随时可以换,速度连续。
/// 可以挂一个延迟生效的目标(换行的逐行错开):延迟期间照旧往旧目标走。
public struct StageSpringValue: Equatable, Sendable {
    public private(set) var value: Double
    public private(set) var velocity: Double
    public private(set) var target: Double
    /// 延迟生效的目标与剩余延迟(秒)。
    public private(set) var pendingTarget: Double?
    public private(set) var pendingDelay: Double = 0

    public init(_ value: Double) {
        self.value = value
        self.velocity = 0
        self.target = value
    }

    /// 换目标。`delay` > 0 时延迟生效;已经挂着延迟目标时只换目标、保留剩下的延迟(连续换行时错开不重新开始)。
    public mutating func setTarget(_ newTarget: Double, delay: Double = 0) {
        if pendingTarget != nil {
            pendingTarget = newTarget
            return
        }
        guard newTarget != target else { return }
        if delay > 0 {
            pendingTarget = newTarget
            pendingDelay = delay
        } else {
            target = newTarget
        }
    }

    /// 直接落到某个值,不动画。
    public mutating func snap(to v: Double) {
        value = v
        target = v
        velocity = 0
        pendingTarget = nil
        pendingDelay = 0
    }

    /// 平移整条运动(位置、目标一起挪),速度不变。行高变化时给下面的行用,视觉上不起跳。
    public mutating func shift(by delta: Double) {
        value += delta
        target += delta
        if let p = pendingTarget { pendingTarget = p + delta }
    }

    public mutating func step(dt: Double, _ p: StageSpringParameters) {
        var remaining = max(0, dt)
        if let pending = pendingTarget {
            let first = min(remaining, pendingDelay)
            advance(first, p)
            remaining -= first
            pendingDelay -= first
            if pendingDelay <= 1e-9 {
                target = pending
                pendingTarget = nil
                pendingDelay = 0
            }
        }
        advance(remaining, p)
    }

    private mutating func advance(_ dt: Double, _ p: StageSpringParameters) {
        guard dt > 0 else { return }
        let r = StageSpringMath.evolve(x0: value - target, v0: velocity, t: dt, p)
        value = target + r.x
        velocity = r.v
        if abs(value - target) < 1e-4, abs(velocity) < 1e-3 {
            value = target
            velocity = 0
        }
    }

    /// 停稳了(没有延迟目标、到了目标、速度为 0)。
    public var isSettled: Bool { pendingTarget == nil && value == target && velocity == 0 }
}

/// 一行(或间奏点那一排)的竖直位置:目标 + 若干笔叠加的弹簧位移。照原版歌词窗口的加法动画(00-baseline §2.5、
/// `LyricsLayerList.relayout`):锚换一次,目标一次落到新位置,再挂一笔「从旧位置弹回 0」的位移,可以带起步延迟(逐行错开);
/// 几笔叠着各自走完,连续换句时不互相打断,每一笔都从静止起步。目标的连续变化(背景人声展开、行高变化)直接跟,不另挂一笔。
public struct StageScrollSpring: Equatable, Sendable {
    public struct Kick: Equatable, Sendable {
        /// 起始位移(旧目标 − 新目标)。
        public var offset: Double
        /// 还要等多久起步(秒)。等的时候停在起始位移上。
        public var delay: Double
        /// 起步后走了多久(秒)。
        public var elapsed: Double
        public var spring: StageSpringParameters
    }

    public private(set) var target: Double
    public private(set) var kicks: [Kick] = []

    public init(_ value: Double) {
        target = value
    }

    /// 此刻画在哪儿。
    public var value: Double { target + kicks.reduce(0) { $0 + Self.displacement($1) } }

    /// 换目标、带动画:画的位置不变,挂一笔从旧目标弹过去的位移,`delay` 秒后起步。
    public mutating func move(to newTarget: Double, delay: Double, spring: StageSpringParameters) {
        let offset = target - newTarget
        target = newTarget
        kick(offset: offset, delay: delay, spring: spring)
    }

    /// 换目标、不动画:已经挂着的几笔照走(目标连续变化时用)。
    public mutating func follow(_ newTarget: Double) {
        target = newTarget
    }

    /// 原地挂一笔位移(比如手动滚动交还):这一刻画的位置多出 `offset`,之后弹回目标。
    public mutating func kick(offset: Double, delay: Double = 0, spring: StageSpringParameters) {
        guard offset.isFinite, abs(offset) > 0.01 else { return }
        kicks.append(Kick(offset: offset, delay: max(0, delay), elapsed: 0, spring: spring))
    }

    /// 直接落到某个值,挂着的几笔全丢掉。
    public mutating func snap(to v: Double) {
        target = v
        kicks.removeAll()
    }

    /// 整条运动平移(目标跟着挪,挂着的几笔不变),视觉上不起跳。
    public mutating func shift(by delta: Double) {
        target += delta
    }

    public mutating func step(dt: Double) {
        guard dt > 0, !kicks.isEmpty else { return }
        for i in kicks.indices {
            var remaining = dt
            if kicks[i].delay > 0 {
                let wait = min(remaining, kicks[i].delay)
                kicks[i].delay -= wait
                remaining -= wait
            }
            kicks[i].elapsed += remaining
        }
        kicks.removeAll { $0.delay <= 0 && Self.kickSettled($0) }
    }

    /// 还在等起步的那几笔里最长的等待(秒);没有在等的是 0。
    public var pendingDelay: Double { kicks.map(\.delay).max() ?? 0 }

    public var isSettled: Bool { kicks.isEmpty }

    static func displacement(_ k: Kick) -> Double {
        guard k.delay <= 0, k.elapsed > 0 else { return k.offset }
        return StageSpringMath.evolve(x0: k.offset, v0: 0, t: k.elapsed, k.spring).x
    }

    static func kickSettled(_ k: Kick) -> Bool {
        let r = StageSpringMath.evolve(x0: k.offset, v0: 0, t: k.elapsed, k.spring)
        return abs(r.x) < 0.05 && abs(r.v) < 0.5
    }
}

/// 缓动曲线。
public enum StageEasing {
    public static func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }

    public static func smoothstep(_ x: Double) -> Double {
        let t = clamp01(x)
        return t * t * (3 - 2 * t)
    }

    public static func easeOutExpo(_ x: Double) -> Double {
        let t = clamp01(x)
        return t >= 1 ? 1 : 1 - pow(2, -10 * t)
    }

    public static func easeInOutSine(_ x: Double) -> Double {
        let t = clamp01(x)
        return -(cos(Double.pi * t) - 1) / 2
    }

    /// CSS `cubic-bezier(x1, y1, x2, y2)`:给 x(时间进度)求 y。牛顿迭代,不收敛时二分。
    public static func cubicBezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ x: Double) -> Double {
        let t0 = clamp01(x)
        if t0 <= 0 { return 0 }
        if t0 >= 1 { return 1 }
        let cx = 3 * x1, bx = 3 * (x2 - x1) - cx, ax = 1 - cx - bx
        let cy = 3 * y1, by = 3 * (y2 - y1) - cy, ay = 1 - cy - by
        func sampleX(_ t: Double) -> Double { ((ax * t + bx) * t + cx) * t }
        func sampleY(_ t: Double) -> Double { ((ay * t + by) * t + cy) * t }
        func slopeX(_ t: Double) -> Double { (3 * ax * t + 2 * bx) * t + cx }
        var t = t0
        for _ in 0..<8 {
            let err = sampleX(t) - t0
            if abs(err) < 1e-6 { return sampleY(t) }
            let d = slopeX(t)
            if abs(d) < 1e-6 { break }
            t -= err / d
        }
        var lo = 0.0, hi = 1.0
        t = t0
        for _ in 0..<30 {
            let v = sampleX(t)
            if abs(v - t0) < 1e-6 { break }
            if v < t0 { lo = t } else { hi = t }
            t = (lo + hi) / 2
        }
        return sampleY(t)
    }

    /// 指数逼近:按时间常数 tau 从 current 往 target 走 dt。帧率无关。
    public static func approach(_ current: Double, _ target: Double, dt: Double, tau: Double) -> Double {
        guard tau > 0 else { return target }
        let k = 1 - exp(-max(0, dt) / tau)
        let next = current + (target - current) * k
        return abs(next - target) < 1e-4 ? target : next
    }

    /// 关键帧折线插值:`frames` 按 offset 升序的 (offset, value)。
    public static func keyframes(_ frames: [(Double, Double)], at x: Double) -> Double {
        guard let first = frames.first, let last = frames.last else { return 0 }
        if x <= first.0 { return first.1 }
        if x >= last.0 { return last.1 }
        for i in 1..<frames.count where x <= frames[i].0 {
            let (a, b) = (frames[i - 1], frames[i])
            let span = b.0 - a.0
            return span <= 0 ? b.1 : a.1 + (b.1 - a.1) * (x - a.0) / span
        }
        return last.1
    }
}
