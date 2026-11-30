import CoreGraphics
import Foundation

// 悬浮歌词「随背景自动调整」阴影的纯逻辑:背后那块屏幕的亮度网格和读数、读数怎么变成阴影倍数之后的平滑(滞回 + 缓动)、
// 读数取哪一块(最近几句字占过的地方)、取样器什么时候该跑、跑多快。策略本身(读数 → 倍数)在 `StageReadability`。
// App 侧的取样器(ScreenCaptureKit)、设置页预览、可读性台都用这里,selftest「overlay-adaptive-shadow」组钉着。
// 来龙去脉见 docs/research/lyrics-rewrite/13-overlay-adaptive-shadow.md。

// MARK: - 亮度网格

/// 悬浮歌词背后那块屏幕缩小后的亮度网格:每格一个线性相对亮度(0…1),左上原点、行优先。
///
/// 真机由取样器(App 侧 `FloatingLyricsBackdropSampler`)把悬浮窗那一块缩到每格约半个字宽(默认面板约 64 × 25 格)
/// 送来;设置页预览、可读性台从自己的背景图算。**只在内存里**:不写盘、不出进程、不进日志。场景只留最近一张
/// (换句后读数区变了要重算),停止取样时丢掉。
public struct StageBackdropGrid: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let luminance: [Float]

    public init?(width: Int, height: Int, luminance: [Float]) {
        guard width > 0, height > 0, luminance.count == width * height else { return nil }
        self.width = width
        self.height = height
        self.luminance = luminance.map { $0.isFinite ? min(1, max(0, $0)) : 0 }
    }

    /// 32 位像素的通道顺序。ScreenCaptureKit 给 BGRA,CoreGraphics 画的位图是 RGBA。
    public enum PixelOrder: Sendable {
        case bgra, rgba
    }

    /// sRGB 8 位 → 线性。
    static let linearTable: [Float] = (0..<256).map { i in
        let c = Double(i) / 255
        return Float(c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4))
    }

    /// 从 32 位像素(sRGB,不透明)算。`bytes` 至少 `bytesPerRow × height` 字节。
    public static func fromPixels(_ bytes: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int,
                                  order: PixelOrder) -> StageBackdropGrid? {
        guard width > 0, height > 0, bytesPerRow >= width * 4, bytes.count >= bytesPerRow * (height - 1) + width * 4 else {
            return nil
        }
        let (ri, bi) = order == .bgra ? (2, 0) : (0, 2)
        var out = [Float](repeating: 0, count: width * height)
        let table = linearTable
        for y in 0..<height {
            let row = y * bytesPerRow
            for x in 0..<width {
                let p = row + x * 4
                out[y * width + x] = 0.2126 * table[Int(bytes[p + ri])] + 0.7152 * table[Int(bytes[p + 1])]
                    + 0.0722 * table[Int(bytes[p + bi])]
            }
        }
        return StageBackdropGrid(width: width, height: height, luminance: out)
    }

    public static func fromPixels(_ bytes: [UInt8], width: Int, height: Int, order: PixelOrder) -> StageBackdropGrid? {
        bytes.withUnsafeBytes { fromPixels($0, width: width, height: height, bytesPerRow: width * 4, order: order) }
    }

    /// 一块面板该取多大的网格:每格约 `cellEm` 个字宽(默认半个字),最多 128 × 48 格,最少 8 × 4。
    public static func gridSize(panel: CGSize, fontSize: CGFloat, cellEm: CGFloat = 0.5) -> (width: Int, height: Int) {
        guard panel.width > 0, panel.height > 0 else { return (8, 4) }
        let cell = max(4, max(fontSize * cellEm, panel.width / 128, panel.height / 48))
        let w = Int((panel.width / cell).rounded())
        let h = Int((panel.height / cell).rounded())
        return (min(128, max(8, w)), min(48, max(4, h)))
    }

    /// `zone` 里(网格的归一化坐标,0…1,左上原点;nil = 整张)那些格子的读数。区域太小(不到 4 格)时往外扩到 4 格,
    /// 一格都不沾时返回 nil。
    public func reading(in zone: CGRect?) -> StageReadability.BackdropReading? {
        var x0 = 0, x1 = width, y0 = 0, y1 = height
        if let zone, !zone.isNull, zone.width > 0, zone.height > 0 {
            x0 = Int((zone.minX * CGFloat(width)).rounded(.down))
            x1 = Int((zone.maxX * CGFloat(width)).rounded(.up))
            y0 = Int((zone.minY * CGFloat(height)).rounded(.down))
            y1 = Int((zone.maxY * CGFloat(height)).rounded(.up))
            x0 = max(0, min(width - 1, x0))
            y0 = max(0, min(height - 1, y0))
            x1 = max(x0 + 1, min(width, x1))
            y1 = max(y0 + 1, min(height, y1))
            // 至少 2 × 2 格:一条细缝的读数太跳。
            if x1 - x0 < 2 { x1 = min(width, x0 + 2); x0 = max(0, x1 - 2) }
            if y1 - y0 < 2 { y1 = min(height, y0 + 2); y0 = max(0, y1 - 2) }
        }
        let count = (x1 - x0) * (y1 - y0)
        guard count > 0 else { return nil }
        var values: [Float] = []
        values.reserveCapacity(count)
        var sum = 0.0, sumSq = 0.0
        // 纹理按感知亮度(≈ sRGB 编码值)算相邻格子的差:暗底上满屏的浅色小字在线性亮度里差得很少,看上去却很花。
        var encoded = [Float](repeating: 0, count: count)
        let w = x1 - x0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let v = luminance[y * width + x]
                values.append(v)
                sum += Double(v)
                sumSq += Double(v) * Double(v)
                encoded[(y - y0) * w + (x - x0)] = Float(pow(Double(v), 1 / 2.2))
            }
        }
        let n = Double(count)
        let mean = sum / n
        let variance = max(0, sumSq / n - mean * mean)
        values.sort()
        let p90 = Double(values[min(count - 1, Int((Double(count - 1) * 0.9).rounded()))])
        var diff = 0.0, pairs = 0
        let h = y1 - y0
        for y in 0..<h {
            for x in 0..<w {
                let v = encoded[y * w + x]
                if x + 1 < w { diff += Double(abs(v - encoded[y * w + x + 1])); pairs += 1 }
                if y + 1 < h { diff += Double(abs(v - encoded[(y + 1) * w + x])); pairs += 1 }
            }
        }
        return StageReadability.BackdropReading(meanLuminance: mean, luminanceStdDev: variance.squareRoot(),
                                                brightLuminance: p90, texture: pairs > 0 ? diff / Double(pairs) : 0,
                                                cells: count)
    }
}

// MARK: - 读数取哪一块

/// 读数取最近几句字占过的地方(场景坐标),而不是整块面板,也不是这一句此刻的框:
/// - 整块面板太大:字只占贴边那一条,面板上半截的东西跟读不读得清无关;
/// - 只取这一句的框会让阴影随句子长短一换句就变,看着一闪一闪。最近 `memorySeconds` 秒里出现过的框并起来,换句时多半
///   不变;新的一句更长、伸到亮处时立刻并进来(该加强时马上加强)。
public struct StageBackdropInkZone: Equatable, Sendable {
    public var memorySeconds: Double = 12
    private var entries: [Entry] = []

    private struct Entry: Equatable, Sendable {
        var time: Double
        var rect: CGRect
    }

    public init(memorySeconds: Double = 12) {
        self.memorySeconds = memorySeconds
    }

    /// 记这一帧字占的框。跟上一笔差不到 2pt 时只刷新时间,不添新的。返回并起来的读数区变没变(变了要重算读数)。
    @discardableResult
    public mutating func note(_ rect: CGRect, now: Double) -> Bool {
        let before = Self.union(entries)
        entries.removeAll { now - $0.time > memorySeconds }
        if !rect.isNull, rect.width > 0, rect.height > 0 {
            if let last = entries.last, Self.close(last.rect, rect) {
                entries[entries.count - 1].time = now
            } else {
                entries.append(Entry(time: now, rect: rect))
                if entries.count > 64 { entries.removeFirst(entries.count - 64) }
            }
        }
        let after = Self.union(entries)
        switch (before, after) {
        case (nil, nil): return false
        case let (b?, a?): return !Self.close(b, a)
        default: return true
        }
    }

    /// 最近 `memorySeconds` 秒里字占过的框并起来;一笔都没有时 nil。
    public func zone(now: Double) -> CGRect? {
        Self.union(entries.filter { now - $0.time <= memorySeconds })
    }

    private static func union(_ list: [Entry]) -> CGRect? {
        list.reduce(nil as CGRect?) { acc, e in acc.map { $0.union(e.rect) } ?? e.rect }
    }

    public mutating func reset() {
        entries.removeAll()
    }

    static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.maxX - b.maxX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.maxY - b.maxY) < 2
    }
}

// MARK: - 平滑

/// 自适应阴影的平滑:读数约每秒两次来,倍数每帧走一步。
///
/// - **滞回**:跟当前目标差不到 `deadband` 的读数不理(画面里小东西动一动、视频微微变亮,阴影不跟着抖)。
/// - **变强马上、变弱要确认**:背景变亮时下一张读数就把目标抬上去(读得清优先);变暗要连着 `decreaseConfirmSeconds`
///   都说「可以弱一点」才降,期间取这些读数里最强的那个(视频切镜头、一扇窗一闪而过时不降)。静止的画面不会再送读数,
///   确认按时间走,不用等下一张。
/// - **缓动**:临界阻尼弹簧,变强 `riseResponse`(约 0.4s 到位)、变弱 `fallResponse`(约 0.8s),中途换目标时速度接得上,
///   换句、动画进行中也不跳。
public struct StageAdaptiveShadowFilter: Equatable, Sendable {
    public var deadband = 0.05
    public var decreaseConfirmSeconds = 0.9
    public var riseResponse = 0.45
    public var fallResponse = 0.9
    private var tight = StageSpringValue(1)
    private var wide = StageSpringValue(1)
    private var pendingTight: Pending?
    private var pendingWide: Pending?

    private struct Pending: Equatable, Sendable {
        var since: Double
        var value: Double
    }

    public init() {}

    /// 当前的倍数(这一帧画上去的)。
    public var current: (tight: Double, wide: Double) { (tight.value, wide.value) }
    /// 正往哪儿走。
    public var target: (tight: Double, wide: Double) { (tight.target, wide.target) }

    /// 来了一张读数算出的倍数。
    public mutating func ingest(_ shadow: StageReadability.AdaptiveShadow, now: Double) {
        Self.ingest(&tight, &pendingTight, shadow.tightAlphaScale, now: now, deadband: deadband, confirm: decreaseConfirmSeconds)
        Self.ingest(&wide, &pendingWide, shadow.wideAlphaScale, now: now, deadband: deadband, confirm: decreaseConfirmSeconds)
    }

    private static func ingest(_ spring: inout StageSpringValue, _ pending: inout Pending?, _ value: Double, now: Double,
                               deadband: Double, confirm: Double) {
        guard value.isFinite else { return }
        let target = spring.target
        if value >= target + deadband {
            pending = nil
            spring.setTarget(value)
        } else if value <= target - deadband {
            if var p = pending {
                p.value = max(p.value, value)
                pending = p
                if now - p.since >= confirm {
                    pending = nil
                    spring.setTarget(p.value)
                }
            } else {
                pending = Pending(since: now, value: value)
            }
        } else {
            pending = nil
        }
    }

    /// 不要滞回、不要缓动,直接落到这个倍数(新建场景接着上一扇窗的强度、离屏单帧渲染)。
    public mutating func snap(to shadow: StageReadability.AdaptiveShadow) {
        tight.snap(to: shadow.tightAlphaScale)
        wide.snap(to: shadow.wideAlphaScale)
        pendingTight = nil
        pendingWide = nil
    }

    /// 回到固定强度(倍数 1):关掉自适应、没了权限时。照样缓过去,不跳。
    public mutating func release(now: Double) {
        pendingTight = nil
        pendingWide = nil
        tight.setTarget(1)
        wide.setTarget(1)
    }

    /// 走一帧。挂着的「变弱」到时间了就生效。
    public mutating func step(dt: Double, now: Double) {
        if let p = pendingTight, now - p.since >= decreaseConfirmSeconds {
            pendingTight = nil
            tight.setTarget(p.value)
        }
        if let p = pendingWide, now - p.since >= decreaseConfirmSeconds {
            pendingWide = nil
            wide.setTarget(p.value)
        }
        let rise = StageSpringParameters.response(riseResponse, dampingRatio: 1)
        let fall = StageSpringParameters.response(fallResponse, dampingRatio: 1)
        tight.step(dt: dt, tight.value <= tight.target ? rise : fall)
        wide.step(dt: dt, wide.value <= wide.target ? rise : fall)
    }

    public var isSettled: Bool { tight.isSettled && wide.isSettled && pendingTight == nil && pendingWide == nil }

    public static func == (a: StageAdaptiveShadowFilter, b: StageAdaptiveShadowFilter) -> Bool {
        a.tight == b.tight && a.wide == b.wide && a.pendingTight == b.pendingTight && a.pendingWide == b.pendingWide
            && a.deadband == b.deadband && a.decreaseConfirmSeconds == b.decreaseConfirmSeconds
            && a.riseResponse == b.riseResponse && a.fallResponse == b.fallResponse
    }
}

// MARK: - 什么时候取样、取多快

public enum StageBackdropSampling {
    /// 取样器看的几件事(App 侧汇总,每样变了都重判)。
    public struct Conditions: Equatable, Sendable {
        /// 设置里「随背景自动调整」开着。
        public var enabled: Bool
        /// 有屏幕录制权限。
        public var permissionGranted: Bool
        /// 悬浮歌词此刻在屏上(开着、没被自动隐藏)。
        public var overlayOnScreen: Bool
        /// 在显示歌词(不是「暂无歌词」「广告中」这类状态句,也不是空的)。
        public var hasLyrics: Bool
        /// 锁屏、显示器睡眠、切到别的用户。
        public var screenHidden: Bool
        /// 屏幕保护程序在跑。
        public var screenSaverRunning: Bool
        /// 调试入口在喂假读数(`debug/overlay-backdrop`):真取样让开。
        public var fakeReading: Bool

        // 「截屏时隐藏」不在这里:它只是让截图、录屏、共享屏幕拿不到悬浮歌词(`sharingType = .none`),悬浮歌词在用户自己的
        // 屏上照常显示,该读得清还得读得清;取样器本来就不读悬浮歌词自己。见 13 章 §2。

        public init(enabled: Bool, permissionGranted: Bool, overlayOnScreen: Bool, hasLyrics: Bool, screenHidden: Bool = false,
                    screenSaverRunning: Bool = false, fakeReading: Bool = false) {
            self.enabled = enabled
            self.permissionGranted = permissionGranted
            self.overlayOnScreen = overlayOnScreen
            self.hasLyrics = hasLyrics
            self.screenHidden = screenHidden
            self.screenSaverRunning = screenSaverRunning
            self.fakeReading = fakeReading
        }
    }

    public enum StopReason: String, CaseIterable, Sendable {
        case disabled, fakeReading, noPermission, screenHidden, screenSaver, overlayHidden, noLyrics
    }

    /// nil = 该取样。几样同时成立时报排在前面的那个(设置页的说明、`debug/state` 按它说话)。
    public static func stopReason(_ c: Conditions) -> StopReason? {
        if !c.enabled { return .disabled }
        if c.fakeReading { return .fakeReading }
        if !c.permissionGranted { return .noPermission }
        if c.screenHidden { return .screenHidden }
        if c.screenSaverRunning { return .screenSaver }
        if !c.overlayOnScreen { return .overlayHidden }
        if !c.hasLyrics { return .noLyrics }
        return nil
    }

    /// 停下来以后阴影怎么办。true = 留着最后一张读数定下的强度(换歌、锁屏、暂停藏起来,很快又会回来,来回跳一下反而难看);
    /// false = 缓回固定强度(关掉了、没权限:不会再有读数)。网格本身一律丢掉。
    public static func holdsLastShadow(_ reason: StopReason) -> Bool {
        switch reason {
        case .noLyrics, .overlayHidden, .screenHidden, .screenSaver, .fakeReading: return true
        case .disabled, .noPermission: return false
        }
    }

    /// 显示状态句(暂无歌词、广告中…)时留着的强度最多撑这么久,再久就缓回固定强度:背后的画面可能早就变了。
    public static let noLyricsHoldSeconds = 20.0
}

/// 取样节奏:平时约 2Hz;挪了悬浮窗、换了屏、前台 App 变了时立刻补(`burst` 间隔撑 `burstSeconds`);读数连着几张
/// 都不怎么变就放慢到 1s、再到 2s。ScreenCaptureKit 的流本来就只在画面变了时送帧,画面完全不动时一张都不来,这里管的是
/// 「一直在小变」(视频、滚动的网页)那种时候的上限。
public struct StageBackdropCadence: Equatable, Sendable {
    public static let base = 0.5
    public static let relaxed = 1.0
    public static let idle = 2.0
    public static let burst = 0.1
    public var burstSeconds = 0.6
    /// 连着几张读数「差不多」算稳:6 张(约 3 秒)放到 1s,16 张放到 2s。
    public var relaxAfter = 6
    public var idleAfter = 16
    /// 两张读数的亮部、平均、纹理都差不到这么多算「差不多」。
    public var stableDelta = 0.03
    public private(set) var stableFrames = 0
    private var last: StageReadability.BackdropReading?
    private var burstUntil = -Double.infinity

    public init() {}

    /// 挪窗、换屏、前台 App 变了、刚开始取样。
    public mutating func trigger(now: Double) {
        burstUntil = now + burstSeconds
        stableFrames = 0
    }

    /// 收到一帧(读数)。
    public mutating func frame(_ reading: StageReadability.BackdropReading?, now: Double) {
        defer { last = reading }
        guard let reading, let last else {
            stableFrames = 0
            return
        }
        let stable = abs(reading.brightLuminance - last.brightLuminance) < stableDelta
            && abs(reading.meanLuminance - last.meanLuminance) < stableDelta
            && abs(reading.texture - last.texture) < stableDelta
        stableFrames = stable ? stableFrames + 1 : 0
    }

    /// 此刻该用的最小帧间隔(秒)。
    public func interval(now: Double) -> Double {
        if now < burstUntil { return Self.burst }
        if stableFrames >= idleAfter { return Self.idle }
        if stableFrames >= relaxAfter { return Self.relaxed }
        return Self.base
    }
}
