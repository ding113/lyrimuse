import Foundation

// 背景「随音乐律动」的画面那一侧:把带时间戳的低频响应(`BassPulseTimeline`,检测见 `BassPulseDetector`)平滑成一个
// 0…1 的值,再折成三份副本的整体缩放 `scale = 1 + bassPulseIntensity × value² × bassPulseScale`
// (`StageBackdropGeometry.pulse`,以视图中心为原点,底图不跟)。见 docs/research/lyrics-rewrite/12-backdrop-audio-pulse.md。
//
// 平滑照 Lyricify-Backgrounds 的 `AppleMusicSpectrumAnalysis.GetImageScales`(https://github.com/WXRIW/Lyricify-Backgrounds,
// 提交 cbef8a66,Apache License 2.0):最近几份加权(它是四份 0.1 / 0.2 / 0.3 / 0.4,这里三份 0.2 / 0.3 / 0.5,见
// `recentWeights`);目标取「这一份」和「衰减着的旧目标」的较大者,
// 两条通道分别按每帧 0.98 / 0.99 衰减;当前值每帧往目标追 50%;过 smootherstep;两条通道 9:1 混。改动:Lyricify 是每画一帧
// (60 fps)走一步,这里换成连续时间 —— 衰减和追赶折成时间常数(0.825 秒 / 1.658 秒、24 毫秒),每份结果在它自己的时刻进来,
// 两份之间用闭式解推,所以 30 / 60 / 120 fps 下同一时刻的值一样;关着(暂停、减弱动态效果、看不见、没有新结果)时不再进新值,
// 照同一条衰减平滑地回到 1,停稳后归零。时间常数取 Lyricify 的每帧常数按 120 fps 走的那一档(见
// `StageBackdropParameters.bassPulseReleaseSeconds`),按 60 fps 走的那一档留作 `lyricify*` 常数。

/// 低频脉冲的平滑器。纯值类型,selftest 直接驱动。
public struct StageBackdropPulseFollower: Equatable, Sendable {
    /// Lyricify 每帧(60 fps)把目标乘 0.98 / 0.99、往目标追 50%,折成时间常数(秒):0.825、1.658、0.024。
    public static let lyricifyReleaseSeconds = -1 / (60 * log(0.98))
    public static let lyricifySecondLaneRatio = log(0.98) / log(0.99)
    public static let lyricifyAttackSeconds = -1 / (60 * log(0.5))
    /// 最近三份的权重,最旧 → 最新。Lyricify 是四份 0.1 / 0.2 / 0.3 / 0.4:合成混音上画面升到一半要 53 ms;三份
    /// 0.2 / 0.3 / 0.5 是 44 ms,纯粉噪的晃动从 1.3% 到 2.0%(都看不出来)。内建扬声器的输出延迟只有十几毫秒、补不回来,
    /// 这几毫秒直接就是画面晚于声音的量。
    public static let recentWeights: [Double] = [0.2, 0.3, 0.5]
    /// 两条通道过 smootherstep 之后,第二条占 10%。
    public static let laneMix = 0.1
    /// 晚到超过这么久的结果不要(Lyricify 的 `MissingReportSeconds`)。
    public static let freshSeconds = 0.25
    /// 缩放差小于这个就算停稳(1000 点宽的窗口边上差 0.1 点,看不出来)。
    public static let settledScaleDelta = 1e-4
    /// 响应超过这个才算「有声」(决定要不要提到高帧率)。
    public static let audibleResponse = 0.02

    /// 两条通道目标衰减的时间常数(秒;第二条是第一条的 `lyricifySecondLaneRatio` 倍),当前值追目标的时间常数(秒)。
    public let laneDecaySeconds: [Double]
    public let followSeconds: Double

    /// 推到了哪个时刻(秒);还没推过时 nil。
    public private(set) var time: Double?
    /// 时间线读到了哪一份(取 `BassPulseTimeline.entries(after: cursor, …)`)。
    public private(set) var cursor = -Double.infinity
    public private(set) var targets: [Double] = [0, 0]
    public private(set) var powers: [Double] = [0, 0]
    /// 最近一次「有声」的输入在什么时刻。
    public private(set) var lastAudibleInput: Double?
    private var recent: [Double] = Array(repeating: 0, count: StageBackdropPulseFollower.recentWeights.count)

    /// 按背景参数(`bassPulseReleaseSeconds` / `bassPulseAttackSeconds`)建。
    public init(parameters p: StageBackdropParameters) {
        self.init(release: p.bassPulseReleaseSeconds, attack: p.bassPulseAttackSeconds)
    }

    /// `release`:第一条通道目标衰减的时间常数;`attack`:当前值追目标的时间常数(都是秒,夹到 5 ms…10 s)。
    public init(release: Double = StageBackdropPulseFollower.lyricifyReleaseSeconds,
                attack: Double = StageBackdropPulseFollower.lyricifyAttackSeconds) {
        let r = release.isFinite ? min(10, max(0.02, release)) : Self.lyricifyReleaseSeconds
        laneDecaySeconds = [r, r * Self.lyricifySecondLaneRatio]
        // 两个时间常数相等时闭式解要换一种写法;追赶比衰减快得多,夹开就行。
        let a = attack.isFinite ? min(r * 0.5, max(0.005, attack)) : Self.lyricifyAttackSeconds
        followSeconds = a
    }

    /// 推到时刻 `t`:先把时刻在 (cursor, t] 里的结果 `entries`(按时间顺序)逐份放进来,再推到 `t`。
    /// `gate` 为 false 时结果照读不用(读过的不会在 gate 打开后补上),只衰减。`t` 比上一次早时不往回推,只收晚到的结果。
    public mutating func advance(to t: Double, entries: [BassPulseTimeline.Entry], gate: Bool) {
        guard t.isFinite else { return }
        if time == nil { time = t - Self.freshSeconds }
        for entry in entries where entry.time > cursor && entry.time.isFinite {
            cursor = entry.time
            guard gate, t - entry.time <= Self.freshSeconds else { continue }
            if let now = time, entry.time > now {
                evolve(by: entry.time - now)
                time = entry.time
            }
            input(entry.response.isFinite ? min(1, max(0, entry.response)) : 0)
        }
        if !gate { recent = Array(repeating: 0, count: Self.recentWeights.count) }
        if let now = time, t > now {
            evolve(by: t - now)
            time = t
        }
        if !gate, isSettled(intensity: 1, strength: 1) {
            targets = [0, 0]
            powers = [0, 0]
        }
    }

    private mutating func input(_ response: Double) {
        recent.removeFirst()
        recent.append(response)
        var weighted = 0.0
        for i in recent.indices { weighted += recent[i] * Self.recentWeights[i] }
        for lane in targets.indices { targets[lane] = max(targets[lane], weighted) }
        if response > Self.audibleResponse { lastAudibleInput = time }
    }

    /// 两份结果之间:目标按 τd 指数衰减,当前值按 τf 追目标(一阶低通),闭式解。
    private mutating func evolve(by dt: Double) {
        guard dt > 0, dt.isFinite else { return }
        let tf = followSeconds
        let eF = exp(-dt / tf)
        for lane in targets.indices {
            let td = laneDecaySeconds[lane]
            let eD = exp(-dt / td)
            let t0 = targets[lane], p0 = powers[lane]
            powers[lane] = min(1, max(0, p0 * eF + t0 * (td / (td - tf)) * (eD - eF)))
            targets[lane] = t0 * eD
        }
    }

    /// 6x⁵ − 15x⁴ + 10x³。
    public static func smootherstep(_ x: Double) -> Double {
        let c = x.isFinite ? min(1, max(0, x)) : 0
        return c * c * c * (c * (c * 6 - 15) + 10)
    }

    /// 平滑后的脉冲,0…1。
    public var value: Double {
        let a = Self.smootherstep(powers[0]), b = Self.smootherstep(powers[1])
        return a + (b - a) * Self.laneMix
    }

    /// 三份副本的整体缩放(≥ 1)。
    public func scale(intensity: Double, strength: Double) -> Double {
        Self.scale(value: value, intensity: intensity, strength: strength)
    }

    public static func scale(value: Double, intensity: Double, strength: Double) -> Double {
        let v = value.isFinite ? min(1, max(0, value)) : 0
        let k = (intensity.isFinite ? max(0, intensity) : 0) * (strength.isFinite ? max(0, strength) : 0)
        return 1 + k * v * v
    }

    /// 不再有新结果进来时往后最多还会到多大:每条通道的当前值不会超过 max(当前值, 目标)。
    public var potentialValue: Double {
        let a = Self.smootherstep(max(powers[0], targets[0])), b = Self.smootherstep(max(powers[1], targets[1]))
        return a + (b - a) * Self.laneMix
    }

    /// 画面上已经看不出脉冲了,往后也不会再冒出来(没有新结果的话)。
    public func isSettled(intensity: Double, strength: Double) -> Bool {
        Self.scale(value: potentialValue, intensity: intensity, strength: strength) - 1 < Self.settledScaleDelta
    }

    /// `t` 之前 `window` 秒里有没有「有声」的输入(要不要维持高帧率)。
    public func hasRecentInput(at t: Double, within window: Double = 1) -> Bool {
        guard let last = lastAudibleInput else { return false }
        return t - last <= window
    }
}

/// 合成节拍:设置页预览(没有真实音频)和调试深链 `debug/backdrop-pulse` 用。按 120 份 / 秒出跟检测器同一种形状的响应:
/// 每拍开头 20 毫秒爬到 `strength`,顶住到 80 毫秒,之后按 25 毫秒的时间常数落下去 —— 底鼓混在贝斯、人声、噪声里过
/// `BassPulseDetector` 量出来的样子(selftest 钉着;单独一下底鼓、前后全是静音时响应会拖到三百多毫秒,不像正常的歌)。
/// 确定性:同一个时刻永远是同一个值。
public struct StageBackdropSyntheticBeat: Equatable, Sendable {
    public static let bpmRange: ClosedRange<Double> = 30...240
    public static let attackSeconds = 0.02
    public static let holdUntilSeconds = 0.08
    public static let decaySeconds = 0.025
    /// 设置页预览那一档:100 BPM、八成力度(跟一首正常响度的流行歌差不多)。
    public static let previewBPM = 100.0
    public static let previewStrength = 0.8

    public var bpm: Double
    public var strength: Double
    /// 第 0 拍的时刻(秒)。
    public var origin: Double

    public init(bpm: Double, strength: Double, origin: Double = 0) {
        self.bpm = bpm.isFinite ? min(Self.bpmRange.upperBound, max(Self.bpmRange.lowerBound, bpm)) : 120
        self.strength = strength.isFinite ? min(1, max(0, strength)) : 1
        self.origin = origin.isFinite ? origin : 0
    }

    public var period: Double { 60 / bpm }

    public func response(at t: Double) -> Double {
        guard t.isFinite else { return 0 }
        var phase = (t - origin).truncatingRemainder(dividingBy: period)
        if phase < 0 { phase += period }
        let shape: Double
        if phase < Self.attackSeconds {
            shape = phase / Self.attackSeconds
        } else if phase < Self.holdUntilSeconds {
            shape = 1
        } else {
            shape = exp(-(phase - Self.holdUntilSeconds) / Self.decaySeconds)
        }
        return strength * shape
    }

    /// 时刻落在 (after, through] 里、对齐到 1/120 秒格点的那些。最多回看 1 秒。
    public func entries(after: Double, through: Double) -> [BassPulseTimeline.Entry] {
        guard through.isFinite else { return [] }
        let rate = Double(BassPulseDetector.reportsPerSecond)
        let start = max(after.isFinite ? after : -.infinity, through - 1)
        var k = (start * rate).rounded(.down) + 1
        let last = (through * rate).rounded(.down)
        var out: [BassPulseTimeline.Entry] = []
        while k <= last {
            let t = k / rate
            if t > after { out.append(.init(time: t, response: response(at: t))) }
            k += 1
        }
        return out
    }
}
