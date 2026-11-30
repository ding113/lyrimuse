import Foundation

/// 歌词舞台的时钟(02-implementation-plan.md §3.2):
///
///     t_lyrics = 锚点外推(progress + 经过时间 × rate) + 歌词偏移 − 输出设备延迟 + 外部修正
///
/// 调用方每帧把「此刻播放器给的歌词时间」(已经外推、加了偏移、减了输出延迟)喂进来,这里只做两件事:
/// - **平滑追赶**:新样本和外推值相差 < 0.5s 时用 τ=300ms 的低通慢慢追上;超过 0.5s(跳转、换歌)直接跳,并报告跳了。
/// - **外部修正**:音频对齐组件(实时检测人声起点,估计整首歌词早了 / 晚了多少)通过 `applyExternalCorrection` 给一个
///   修正量,这里按时间常数和最大斜率缓慢靠过去,画面上看不出跳变。`currentCorrectionMs` 只读,调试用。
///
/// 纯值类型,不碰系统时钟;dt 由调用方给(显示链接的帧间隔),上限 50ms。
public struct StageClock: Equatable, Sendable {
    public struct Parameters: Codable, Equatable, Sendable {
        /// 追赶低通的时间常数(毫秒)。
        public var catchUpTauMs: Double = 300
        /// 新样本和外推值相差超过这么多(毫秒)一定直接跳。
        public var hardJumpThresholdMs: Double = 500
        /// 跳转判定(AMLL 的 SeekDetector):播放中往前多走了 max(`seekForwardMinMs`, `seekForwardFactor` × 帧间隔)
        /// 就算跳转;往回退超过 `seekBackwardToleranceMs` 一律算跳转(容差只吸收锚点重发的抖动)。停着时变化超过
        /// `pausedSeekMs` 算跳转。
        public var seekForwardMinMs: Double = 150
        public var seekForwardFactor: Double = 0.5
        public var seekBackwardToleranceMs: Double = 60
        public var pausedSeekMs: Double = 150
        /// 单帧 dt 上限(毫秒):掉帧、断点调试回来不会一下冲很远。
        public var maxFrameDtMs: Double = 50
        /// 外部修正的时间常数(毫秒)和最大斜率(每秒墙钟最多改多少秒歌词时间,0.35 = 歌词时间最多快 / 慢 35%)。
        public var correctionTauMs: Double = 600
        public var correctionMaxSlew: Double = 0.35
        /// 外部修正的绝对上限(毫秒),防止对齐组件给出离谱的值。
        public var correctionLimitMs: Double = 5000

        public init() {}
    }

    public struct Tick: Equatable, Sendable {
        /// 平滑后的歌词时间,已叠外部修正(毫秒)。
        public var timeMs: Double
        /// 这一帧是硬跳(跳转、换歌、首帧)。
        public var jumped: Bool
        /// 夹过上限的帧间隔(毫秒)。
        public var dtMs: Double
    }

    public var parameters: Parameters
    /// 平滑后的歌词时间,不含外部修正。
    public private(set) var smoothedMs: Double = 0
    public private(set) var initialized = false
    /// 上一次播放中的速率:速率一变就按新样本重新起锚。
    public private(set) var lastRate: Double?
    /// 当前生效的外部修正(毫秒),只读。
    public private(set) var currentCorrectionMs: Double = 0
    /// 外部修正正在靠近的目标。
    public private(set) var correctionTargetMs: Double = 0

    public init(parameters: Parameters = Parameters()) {
        self.parameters = parameters
    }

    /// 外部(实时音频对齐)给的整首修正:`offsetMs` 加到歌词时钟上 —— 歌词显示得比人声早 X 毫秒时传 −X,晚了传 +X。
    /// `confidence` ∈ [0, 1]:只朝新值靠这么大比例,低置信度的估计改得少;≤ 0 不理。生效是渐进的(见 `advance`),不会跳。
    public mutating func applyExternalCorrection(offsetMs: Double, confidence: Double) {
        guard offsetMs.isFinite, confidence.isFinite, confidence > 0 else { return }
        let c = min(1, confidence)
        let limit = parameters.correctionLimitMs
        let wanted = min(limit, max(-limit, offsetMs))
        correctionTargetMs += (wanted - correctionTargetMs) * c
    }

    /// 外部修正当场就位(目标和当前值一起设),不渐进。给「这一帧本来就要硬跳」的场合用:换了文档、时钟作废重起时,
    /// 音频对齐的会话修正直接带上,不用再从 0 滑过去一遍。
    public mutating func snapExternalCorrection(offsetMs: Double) {
        guard offsetMs.isFinite else { return }
        let limit = parameters.correctionLimitMs
        correctionTargetMs = min(limit, max(-limit, offsetMs))
        currentCorrectionMs = correctionTargetMs
    }

    /// 清掉外部修正(换歌时)。`immediately` 为真时当场归零,否则也渐进回去。
    public mutating func resetExternalCorrection(immediately: Bool) {
        correctionTargetMs = 0
        if immediately { currentCorrectionMs = 0 }
    }

    /// 换歌、跳转等场合:下一帧直接用样本,不追赶。
    public mutating func invalidate() {
        initialized = false
    }

    /// 走一帧。`sampleMs` 是此刻播放器给的歌词时间;`playing` 为假时只追样本不外推。
    public mutating func advance(sampleMs: Double, rate: Double, playing: Bool, dtMs rawDt: Double) -> Tick {
        // 时钟外推用真实经过的时间(卡了一帧也不会被当成跳转);动画步进用夹过上限的 dt。
        let elapsed = min(1000, max(0, rawDt.isFinite ? rawDt : 0))
        let dt = min(parameters.maxFrameDtMs, elapsed)
        let effectiveRate = playing ? (rate > 0 && rate.isFinite ? rate : 1) : 0
        // 只比播放中的速率:暂停 / 继续不算换速率。
        var rateChanged = false
        if playing {
            rateChanged = lastRate.map { abs($0 - effectiveRate) > 0.001 } ?? false
            lastRate = effectiveRate
        }
        var jumped = false
        if !initialized || !sampleMs.isFinite || rateChanged {
            smoothedMs = sampleMs.isFinite ? sampleMs : smoothedMs
            initialized = true
            jumped = true
        } else {
            let predicted = smoothedMs + elapsed * effectiveRate
            let error = sampleMs - predicted
            let forwardLimit = playing
                ? max(parameters.seekForwardMinMs, parameters.seekForwardFactor * min(elapsed, 800))
                : parameters.pausedSeekMs
            if abs(error) > parameters.hardJumpThresholdMs || error > forwardLimit
                || error < -max(parameters.seekBackwardToleranceMs, playing ? 0 : parameters.pausedSeekMs) {
                smoothedMs = sampleMs
                jumped = true
            } else {
                let k = parameters.catchUpTauMs > 0 ? 1 - exp(-dt / parameters.catchUpTauMs) : 1
                smoothedMs = predicted + error * k
                // 停着时最后一点残差直接对齐,别永远差零点几毫秒。
                if !playing, abs(sampleMs - smoothedMs) < 0.5 { smoothedMs = sampleMs }
            }
        }
        advanceCorrection(dt: dt)
        return Tick(timeMs: smoothedMs + currentCorrectionMs, jumped: jumped, dtMs: dt)
    }

    private mutating func advanceCorrection(dt: Double) {
        let gap = correctionTargetMs - currentCorrectionMs
        guard gap != 0 else { return }
        let tau = parameters.correctionTauMs
        var step = tau > 0 ? gap * (1 - exp(-dt / tau)) : gap
        let maxStep = parameters.correctionMaxSlew * dt
        if maxStep > 0 { step = min(maxStep, max(-maxStep, step)) }
        currentCorrectionMs += step
        if abs(correctionTargetMs - currentCorrectionMs) < 0.05 { currentCorrectionMs = correctionTargetMs }
    }
}
