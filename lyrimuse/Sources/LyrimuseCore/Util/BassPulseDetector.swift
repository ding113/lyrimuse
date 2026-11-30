import Accelerate
import Foundation
import os

// 歌词窗口动态背景「随音乐律动」的低频脉冲检测:单声道采样流 → 每秒约 120 份 0…1 的响应。底鼓、贝斯起音那一下高,
// 持续的低音、人声、噪声、静音时低。只有纯计算,selftest 用合成信号钉住;采样从哪来见 `ProcessAudioTap` / `SampleRing`,
// 响应怎么变成画面见 `StageBackdropPulseFollower`。见 docs/research/lyrics-rewrite/12-backdrop-audio-pulse.md。
//
// 结构和常数照 Lyricify-Backgrounds 的 `AppleMusicSpectrumAnalysis.cs`
// (https://github.com/WXRIW/Lyricify-Backgrounds,提交 cbef8a66,Apache License 2.0,版权归原作者),按 Swift / vDSP
// 重写并改动:
// - 不采集,只吃调用方给的采样;按累计帧号流式处理,一次给多少都行(分块方式不影响结果),帧号接不上就从头来;
// - FFT 点数跟着采样率放大(88.2k / 96k 翻倍、176.4k / 192k 四倍),窗长和频点宽度保持 48 kHz 下那一档;
// - 包络那一路的两个频段改成真正的带通(高通 + 低通串联):原来「低通 190 − 低通 25」「低通 760 − 低通 190」两个低通相位
//   不同,减出来的参考频段漏进大量 100–200 Hz,底鼓开头那段扫频(150 Hz 往下)被算成参考频段占优,确认要晚一拍;合成底鼓上
//   从起音到响应过半 26 → 17.6 ms,混进贝斯、人声、噪声时 34 → 17.6 ms;
// - 两路 FFT 的「起音」门槛从 1.2–7 dB 提到 2.5–8 dB(包络那一路照旧):三五个频点的估计本身就有几 dB 的起伏,纯粉噪时
//   被当成起音,画面跟着乱晃(合成粉噪上缩放最大值 1.0195 → 1.0149),底鼓的检出和时刻不变;
// - 滤波器、包络、分贝都用双精度(25 Hz 低通在 96 kHz 下单精度系数不够);
// - 每份结果的时间步长按实际跳步(hop / 采样率)算,不按名义上的 1/120 秒;
// - 输入先乘 `inputGain`:tap 的单声道 mixdown 是左右相加,乘 0.5 折回 Lyricify 的声道平均,电平门槛才对得上;
// - 不在这里做输出延迟:结果带帧号交回去,时间戳和「现在 − 输出延迟」由调用方算。
//
// 只读能量,不留采样:历史只是 FFT 窗那么长的一段环形缓冲,在内存里,不出这个对象、不写盘。

/// 低频脉冲检测器(Lyricify 的三路检测 + 确认)。不是线程安全的,一个检测器只在一条队列上用。
public final class BassPulseDetector {
    /// 一份结果。
    public struct Report: Equatable, Sendable {
        /// 这份结果用到的最后一个采样的累计帧号(从 0 数)。
        public var frame: Int64
        /// 确认过的响应,0…1。
        public var response: Double

        public init(frame: Int64, response: Double) {
            self.frame = frame
            self.response = response
        }
    }

    /// 最近一份结果的三路分量和低频电平,`debug/state` 用。
    public struct Diagnostics: Equatable, Sendable {
        public var transient: Double = 0
        public var fast: Double = 0
        public var precise: Double = 0
        public var unconfirmed: Double = 0
        /// 短窗 FFT 的低频功率(dB,Lyricify 的口径)。
        public var bassDB: Double = -120
        public var referenceDB: Double = -120
    }

    // MARK: - 常数(Lyricify `AppleMusicSpectrumAnalysis`)

    /// 名义上每秒几份结果;实际跳步 = 采样率 / 120 取整。
    public static let reportsPerSecond = 120
    /// 48 kHz 下的两路 FFT 点数(42.7 ms / 85.3 ms)。
    public static let baseFastLength = 2048
    public static let basePreciseLength = 4096
    /// tap 单声道 mixdown(左 + 右)折回声道平均。
    public static let defaultInputGain: Float = 0.5

    static let silenceFloorDB = -72.0
    static let levelFloorDB = -50.0
    static let levelCeilingDB = -18.0
    static let dominanceFloorDB = 0.0
    static let dominanceCeilingDB = 8.0
    /// 「起音」的范围(比慢基线高多少分贝):包络那一路照 Lyricify,两路 FFT 收紧(见文件头)。
    static let envelopeRiseFloorDB = 1.2
    static let envelopeRiseCeilingDB = 7.0
    static let spectrumRiseFloorDB = 2.5
    static let spectrumRiseCeilingDB = 8.0
    static let sharpAttackLevelFloorDB = -45.0
    static let sharpAttackRiseFloorDB = 7.0
    static let sharpAttackRiseCeilingDB = 14.0
    static let sharpAttackReleaseSeconds = 0.09
    static let harmonicConfidenceFloor = 0.12
    static let harmonicConfidenceCeiling = 0.3
    static let harmonicAttackBoost = 0.9
    static let sustainedResponse = 0.1
    static let baselineAttackSeconds = 1.1
    static let baselineReleaseSeconds = 0.16
    static let immediateTrigger = 0.72
    static let immediateSupport = 0.32
    static let confirmationCount = 3

    /// 三段低频(互相重叠,盖住深的底鼓和偏高的贝斯音)和两段参考频段(Hz)。
    static let lowBassBand = (30.0, 105.0)
    static let bassNoteBand = (75.0, 155.0)
    static let upperBassBand = (145.0, 210.0)
    static let lowMidReferenceBand = (155.0, 380.0)
    static let midReferenceBand = (380.0, 760.0)

    // MARK: - 状态

    public let sampleRate: Double
    public let inputGain: Float
    /// 短窗、长窗 FFT 的点数。
    public let fastLength: Int
    public let preciseLength: Int
    /// 跳步(采样数)。
    public let hop: Int
    /// 一跳的秒数(基线平滑、起音衰减按它算)。
    public let reportSeconds: Double

    private var envelope: Envelope
    private var history: [Float]
    private var writeIndex = 0
    private var available = 0
    private var sinceReport = 0
    private var nextFrame: Int64?
    private var fastState = FeatureState(isFast: true)
    private var preciseState = FeatureState()
    private var transientState = FeatureState()
    private var confirmation: [Double] = []
    private var confirmationIndex = 0
    private var confirmationFilled = 0
    public private(set) var diagnostics = Diagnostics()

    private let fastFFT: Spectrum
    private let preciseFFT: Spectrum

    /// 采样率不是正的有限数、或 FFT 建不起来时 nil。
    public init?(sampleRate: Double, inputGain: Float = BassPulseDetector.defaultInputGain) {
        guard sampleRate.isFinite, sampleRate >= 8000, sampleRate <= 768_000 else { return nil }
        let scale = Self.fftScale(sampleRate: sampleRate)
        let fast = Self.baseFastLength * scale, precise = Self.basePreciseLength * scale
        guard let fastFFT = Spectrum(length: fast, sampleRate: sampleRate),
              let preciseFFT = Spectrum(length: precise, sampleRate: sampleRate) else { return nil }
        self.sampleRate = sampleRate
        self.inputGain = inputGain.isFinite ? inputGain : Self.defaultInputGain
        fastLength = fast
        preciseLength = precise
        hop = max(1, Int(sampleRate) / Self.reportsPerSecond)
        reportSeconds = Double(max(1, Int(sampleRate) / Self.reportsPerSecond)) / sampleRate
        self.fastFFT = fastFFT
        self.preciseFFT = preciseFFT
        envelope = Envelope(sampleRate: sampleRate)
        history = [Float](repeating: 0, count: precise)
        confirmation = [Double](repeating: 0, count: Self.confirmationCount)
    }

    /// FFT 点数的倍数:让窗长和频点宽度保持 48 kHz 下那一档(44.1k / 48k → 1,88.2k / 96k → 2,176.4k / 192k → 4)。
    public static func fftScale(sampleRate: Double) -> Int {
        guard sampleRate.isFinite, sampleRate > 0 else { return 1 }
        var scale = 1
        while Double(scale * 2) * 44100 <= sampleRate * 1.01 { scale *= 2 }
        return scale
    }

    /// 从头来(换 tap、帧号接不上时)。
    public func reset() {
        envelope.reset()
        for i in history.indices { history[i] = 0 }
        writeIndex = 0
        available = 0
        sinceReport = 0
        nextFrame = nil
        fastState = FeatureState(isFast: true)
        preciseState = FeatureState()
        transientState = FeatureState()
        for i in confirmation.indices { confirmation[i] = 0 }
        confirmationIndex = 0
        confirmationFilled = 0
        diagnostics = Diagnostics()
    }

    /// 喂一段时间顺序的单声道采样,`startFrame` 是第一个采样的累计帧号。返回这段里产出的结果(按帧号递增)。
    /// 帧号跟上一段接不上(丢了采样、换了 tap)时先从头来。
    public func process(_ samples: [Float], startFrame: Int64) -> [Report] {
        samples.withUnsafeBufferPointer { process($0, startFrame: startFrame) }
    }

    public func process(_ samples: UnsafeBufferPointer<Float>, startFrame: Int64) -> [Report] {
        if let nextFrame, nextFrame != startFrame { reset() }
        var reports: [Report] = []
        var frame = startFrame
        for raw in samples {
            let scaled = raw.isFinite ? raw * inputGain : 0
            let x = min(4, max(-4, scaled))
            envelope.push(Double(x))
            history[writeIndex] = x
            writeIndex += 1
            if writeIndex == preciseLength { writeIndex = 0 }
            if available < preciseLength { available += 1 }
            sinceReport += 1
            if available >= fastLength, sinceReport >= hop {
                sinceReport = 0
                reports.append(Report(frame: frame, response: analyze()))
            }
            frame += 1
        }
        nextFrame = frame
        return reports
    }

    // MARK: - 一份结果

    private func analyze() -> Double {
        let fast = response(fastFFT.bandPowers(history: history, writeIndex: writeIndex), state: &fastState)
        var precise = 0.0
        if available >= preciseLength {
            precise = response(preciseFFT.bandPowers(history: history, writeIndex: writeIndex), state: &preciseState)
        }
        let transient = responseFromPowers(bass: envelope.bassPower, reference: envelope.referencePower, state: &transientState,
                                           rise: (Self.envelopeRiseFloorDB, Self.envelopeRiseCeilingDB))
        let unconfirmed = max(transient, max(fast, precise))
        let immediate = (transient >= Self.immediateTrigger && fast >= Self.immediateSupport)
            || (fast >= Self.immediateTrigger && transient >= Self.immediateSupport)
        let confirmed = confirm(unconfirmed, immediate: immediate)
        diagnostics.transient = transient
        diagnostics.fast = fast
        diagnostics.precise = precise
        diagnostics.unconfirmed = unconfirmed
        return confirmed
    }

    /// 五个频段的平均功率 → 一路的响应。
    private func response(_ bands: BandPowers, state: inout FeatureState) -> Double {
        let core = max(bands.lowBass, bands.bassNote * 0.9)
        // 偏高的那段只在下面有能量时才算进来。
        let supportedUpper = min(bands.upperBass, core * 1.35)
        let bass = core + supportedUpper * 0.2
        // 补偿频宽差异再比谁占优。
        let reference = max(bands.lowMid * 2.3, bands.mid * 1.6)
        if state.isFast {
            diagnostics.bassDB = Self.decibels(bass)
            diagnostics.referenceDB = Self.decibels(reference)
        }
        return responseFromPowers(bass: bass, reference: reference, state: &state,
                                  rise: (Self.spectrumRiseFloorDB, Self.spectrumRiseCeilingDB))
    }

    /// `response = level × confidence × (0.1 + 0.9 × transient)`。
    private func responseFromPowers(bass: Double, reference: Double, state s: inout FeatureState,
                                    rise: (floor: Double, ceiling: Double)) -> Double {
        let bassDB = Self.decibels(bass)
        let referenceDB = Self.decibels(reference)
        if !s.initialized {
            // 第一份结果下面留出余量:一首歌第一拍就是底鼓时也认得出是起音。
            s.slowBassDB = max(Self.silenceFloorDB, bassDB - rise.ceiling)
            s.slowReferenceDB = referenceDB
            s.previousBassDB = bassDB
            s.initialized = true
        }
        let frameRise = max(0, bassDB - s.previousBassDB)
        s.previousBassDB = bassDB
        let bassRise = max(0, bassDB - s.slowBassDB)
        let referenceRise = max(0, referenceDB - s.slowReferenceDB)
        let dominance = Self.smoothRange(bassDB - referenceDB, Self.dominanceFloorDB, Self.dominanceCeilingDB)
        let sharpTarget = bassDB >= Self.sharpAttackLevelFloorDB
            ? Self.smoothRange(frameRise, Self.sharpAttackRiseFloorDB, Self.sharpAttackRiseCeilingDB) : 0
        s.sharpAttack = max(sharpTarget, s.sharpAttack * exp(-reportSeconds / Self.sharpAttackReleaseSeconds))
        // 低频占优、又是急剧起音的,给一个短暂的加成。
        let harmonic = Self.smoothRange(dominance, Self.harmonicConfidenceFloor, Self.harmonicConfidenceCeiling)
            * s.sharpAttack * Self.harmonicAttackBoost
        let confidence = max(dominance, harmonic)
        // 只对明显低频占优的起音放宽参考频段的惩罚。
        let rejection = 0.7 - dominance * 0.35
        let bassOnlyRise = bassRise - referenceRise * rejection
        s.slowBassDB = Self.smoothBaseline(s.slowBassDB, toward: bassDB, seconds: reportSeconds)
        s.slowReferenceDB = Self.smoothBaseline(s.slowReferenceDB, toward: referenceDB, seconds: reportSeconds)
        let level = Self.smoothRange(bassDB, Self.levelFloorDB, Self.levelCeilingDB)
        let transient = Self.smoothRange(bassOnlyRise, rise.floor, rise.ceiling)
        let response = level * confidence * (Self.sustainedResponse + (1 - Self.sustainedResponse) * transient)
        return response.isFinite ? min(1, max(0, response)) : 0
    }

    /// 两路都很强(一路 ≥ 0.72、另一路 ≥ 0.32)立刻放行,否则最近三份取中位数(三取二)。
    private func confirm(_ value: Double, immediate: Bool) -> Double {
        confirmation[confirmationIndex] = value
        confirmationIndex = (confirmationIndex + 1) % confirmation.count
        confirmationFilled = min(confirmationFilled + 1, confirmation.count)
        if immediate { return value }
        if confirmationFilled == 2 {
            // 起步时第二份跟第一份对得上就认。
            return min(confirmation[0], confirmation[1])
        }
        if confirmationFilled >= 3 {
            let a = confirmation[0], b = confirmation[1], c = confirmation[2]
            return a + b + c - min(a, min(b, c)) - max(a, max(b, c))
        }
        return 0
    }

    // MARK: - 小工具

    static func decibels(_ power: Double) -> Double {
        10 * log10(max(power.isFinite ? power : 0, 1e-12))
    }

    static func smoothRange(_ value: Double, _ floor: Double, _ ceiling: Double) -> Double {
        let x = min(1, max(0, (value - floor) / (ceiling - floor)))
        return x.isFinite ? x * x * (3 - 2 * x) : 0
    }

    /// 慢基线:往上追得慢(1.1 秒)、往下落得快(0.16 秒),不低于 −72 dB。
    static func smoothBaseline(_ current: Double, toward target: Double, seconds: Double) -> Double {
        let tau = target > current ? baselineAttackSeconds : baselineReleaseSeconds
        let mix = 1 - exp(-seconds / tau)
        return max(silenceFloorDB, current + (target - current) * mix)
    }

    struct FeatureState {
        var slowBassDB = 0.0
        var slowReferenceDB = 0.0
        var previousBassDB = 0.0
        var sharpAttack = 0.0
        var initialized = false
        /// 短窗那一路(诊断记它的电平)。
        var isFast = false
    }

    struct BandPowers {
        var lowBass = 0.0
        var bassNote = 0.0
        var upperBass = 0.0
        var lowMid = 0.0
        var mid = 0.0
    }

    /// 包络那一路:两个带通(25–190 Hz 低频、190–760 Hz 参考,各是二阶高通 + 二阶低通串联),平方后过起音 6 ms、
    /// 释放 45 ms 的包络。
    struct Envelope {
        var bassHigh: Biquad
        var bassLow: Biquad
        var referenceHigh: Biquad
        var referenceLow: Biquad
        var bassPower = 0.0
        var referencePower = 0.0
        let attackRetain: Double
        let releaseRetain: Double

        init(sampleRate: Double) {
            bassHigh = Biquad(highPass: 25, sampleRate: sampleRate)
            bassLow = Biquad(lowPass: 190, sampleRate: sampleRate)
            referenceHigh = Biquad(highPass: 190, sampleRate: sampleRate)
            referenceLow = Biquad(lowPass: 760, sampleRate: sampleRate)
            attackRetain = exp(-1 / (sampleRate * 0.006))
            releaseRetain = exp(-1 / (sampleRate * 0.045))
        }

        mutating func push(_ x: Double) {
            let bass = bassLow.process(bassHigh.process(x))
            let reference = referenceLow.process(referenceHigh.process(x))
            Self.follow(&bassPower, bass * bass, attack: attackRetain, release: releaseRetain)
            Self.follow(&referencePower, reference * reference, attack: attackRetain, release: releaseRetain)
        }

        static func follow(_ current: inout Double, _ target: Double, attack: Double, release: Double) {
            let retain = target > current ? attack : release
            current = current * retain + target * (1 - retain)
            if !current.isFinite { current = 0 }
        }

        mutating func reset() {
            bassHigh.reset()
            bassLow.reset()
            referenceHigh.reset()
            referenceLow.reset()
            bassPower = 0
            referencePower = 0
        }
    }

    /// RBJ 二阶低通 / 高通,Q = 1/√2(巴特沃斯),转置直接 II 型。
    struct Biquad {
        let b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
        var z1 = 0.0, z2 = 0.0

        init(highPass cutoff: Double, sampleRate: Double, q: Double = 0.70710678118654752) {
            let omega = 2 * Double.pi * min(max(cutoff, 1), sampleRate * 0.49) / sampleRate
            let sine = sin(omega), cosine = cos(omega)
            let alpha = sine / (2 * q)
            let inverseA0 = 1 / (1 + alpha)
            b0 = (1 + cosine) * 0.5 * inverseA0
            b1 = -(1 + cosine) * inverseA0
            b2 = b0
            a1 = -2 * cosine * inverseA0
            a2 = (1 - alpha) * inverseA0
        }

        init(lowPass cutoff: Double, sampleRate: Double, q: Double = 0.70710678118654752) {
            let omega = 2 * Double.pi * min(max(cutoff, 1), sampleRate * 0.49) / sampleRate
            let sine = sin(omega), cosine = cos(omega)
            let alpha = sine / (2 * q)
            let inverseA0 = 1 / (1 + alpha)
            b0 = (1 - cosine) * 0.5 * inverseA0
            b1 = (1 - cosine) * inverseA0
            b2 = b0
            a1 = -2 * cosine * inverseA0
            a2 = (1 - alpha) * inverseA0
        }

        mutating func process(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            if !y.isFinite {
                reset()
                return 0
            }
            return y
        }

        mutating func reset() {
            z1 = 0
            z2 = 0
        }
    }

    /// 一路 Hann 窗 FFT(vDSP 实数 FFT),取环形缓冲里最近 `length` 个采样,出五个频段的平均功率。
    final class Spectrum {
        let length: Int
        private let log2n: vDSP_Length
        private let setup: FFTSetup
        private let window: [Float]
        private var windowed: [Float]
        private var real: [Float]
        private var imag: [Float]
        private var magnitudes: [Float]
        private let bins: [ClosedRange<Int>?]

        init?(length: Int, sampleRate: Double) {
            guard length >= 16, length & (length - 1) == 0 else { return nil }
            let log2n = vDSP_Length(log2(Double(length)).rounded())
            guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
            self.length = length
            self.log2n = log2n
            self.setup = setup
            // 对称 Hann(分母 N − 1),同 Lyricify。
            window = (0..<length).map { 0.5 - 0.5 * Float(cos(2 * Double.pi * Double($0) / Double(length - 1))) }
            windowed = [Float](repeating: 0, count: length)
            real = [Float](repeating: 0, count: length / 2)
            imag = [Float](repeating: 0, count: length / 2)
            magnitudes = [Float](repeating: 0, count: length / 2)
            let bands = [BassPulseDetector.lowBassBand, BassPulseDetector.bassNoteBand, BassPulseDetector.upperBassBand,
                         BassPulseDetector.lowMidReferenceBand, BassPulseDetector.midReferenceBand]
            bins = bands.map { band in
                let first = max(1, Int((band.0 * Double(length) / sampleRate).rounded(.up)))
                let last = min(length / 2 - 1, Int((band.1 * Double(length) / sampleRate).rounded(.down)))
                return last >= first ? first...last : nil
            }
        }

        deinit { vDSP_destroy_fftsetup(setup) }

        /// `history` 是长度 ≥ `length` 的环形缓冲,`writeIndex` 是下一个要写的位置(也就是最旧的那个)。
        func bandPowers(history: [Float], writeIndex: Int) -> BandPowers {
            let capacity = history.count
            var start = writeIndex - length
            if start < 0 { start += capacity }
            history.withUnsafeBufferPointer { h in
                windowed.withUnsafeMutableBufferPointer { w in
                    let firstPart = min(length, capacity - start)
                    for i in 0..<firstPart { w[i] = h[start + i] }
                    if firstPart < length {
                        for i in firstPart..<length { w[i] = h[i - firstPart] }
                    }
                }
            }
            vDSP_vmul(windowed, 1, window, 1, &windowed, 1, vDSP_Length(length))
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    windowed.withUnsafeBufferPointer { wp in
                        wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: length / 2) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(length / 2))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(length / 2))
                }
            }
            // vDSP 的正向实数 FFT 是数学 DFT 的 2 倍;Lyricify 的口径是 (DFT / N × 4)²(单边 ×2、Hann 相干增益 ×2),
            // 折过来每个频点乘 4 / N²。再按频点数平均、除以 3(Hann / RMS 修正),宽的频段不因频点多而占便宜。
            let scale = 4 / (Double(length) * Double(length))
            func average(_ range: ClosedRange<Int>?) -> Double {
                guard let range else { return 0 }
                var sum = 0.0
                for k in range { sum += Double(magnitudes[k]) }
                let value = sum * scale / (3 * Double(range.count))
                return value.isFinite ? value : 0
            }
            return BandPowers(lowBass: average(bins[0]), bassNote: average(bins[1]), upperBass: average(bins[2]),
                              lowMid: average(bins[3]), mid: average(bins[4]))
        }
    }
}

/// 检测结果的时间线:分析队列按「采样被 tap 收到的主机时刻」往里写,背景每帧按「显示时刻 − 输出延迟」去取。
/// 只存最近几秒的 (时刻, 响应),加锁,两条线程各用各的。
public final class BassPulseTimeline: @unchecked Sendable {
    public struct Entry: Equatable, Sendable {
        /// 秒,跟 `CACurrentMediaTime()` 同一个时钟(mach 绝对时间)。
        public var time: Double
        public var response: Double

        public init(time: Double, response: Double) {
            self.time = time
            self.response = response
        }
    }

    /// 默认 8 秒(120 份 / 秒)。背景每帧只取最近零点几秒的;调试状态的 `recent`(`BassPulseRecentSummary`)看最近 8 秒。
    public static let defaultCapacity = 960

    private let capacity: Int
    private var entries: [Entry] = []
    private var latency = 0.0
    private var lock = os_unfair_lock()

    public init(capacity: Int = BassPulseTimeline.defaultCapacity) {
        self.capacity = max(8, capacity)
        entries.reserveCapacity(self.capacity + 64)
    }

    /// 追加(时刻要递增;不比最后一份晚的丢掉),超出容量丢最旧的。
    public func append(_ new: [Entry]) {
        guard !new.isEmpty else { return }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        for entry in new where entry.time.isFinite && entry.response.isFinite {
            if let last = entries.last, entry.time <= last.time { continue }
            entries.append(Entry(time: entry.time, response: min(1, max(0, entry.response))))
        }
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
    }

    /// 时刻落在 (after, through] 里的那些,按时间顺序。
    public func entries(after: Double, through: Double) -> [Entry] {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard through > after, let first = entries.first, let last = entries.last, last.time > after, first.time <= through else {
            return []
        }
        // 二分找第一个晚于 after 的。
        var lo = 0, hi = entries.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if entries[mid].time <= after { lo = mid + 1 } else { hi = mid }
        }
        var out: [Entry] = []
        var i = lo
        while i < entries.count, entries[i].time <= through {
            out.append(entries[i])
            i += 1
        }
        return out
    }

    /// 最新的一份;没有时 nil。
    public var latest: Entry? {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return entries.last
    }

    public var count: Int {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return entries.count
    }

    /// 输出设备从收到声音到出声的秒数(分析队列定时更新,背景取的时候减掉)。
    public var outputLatency: Double {
        get {
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }
            return latency
        }
        set {
            os_unfair_lock_lock(&lock)
            latency = newValue.isFinite ? min(2, max(0, newValue)) : 0
            os_unfair_lock_unlock(&lock)
        }
    }

    public func removeAll() {
        os_unfair_lock_lock(&lock)
        entries.removeAll(keepingCapacity: true)
        os_unfair_lock_unlock(&lock)
    }
}

/// 最近一段响应的概况:调试状态 `debug/state` 里背景脉冲的 `recent`,被动观察「脉冲跟不跟拍子」用。只用于显示,
/// 不参与律动(画面只吃逐份响应,见 `StageBackdropPulseFollower`)。
/// - 窗口按「此刻」截(`make(timeline:now:)`):声音停了、tap 不再出结果时,`window` 秒之后就空了,不会一直挂着停之前的数。
/// - 数脉冲:响应 ≥ `peakThreshold` 记一下,回落到 `rearmThreshold` 以下才再上膛(迟滞);离上一下不到 `minimumInterval`
///   的不算 —— 同一拍里底鼓之后贝斯又冒一下,旧的读法会把它数成两下,间隔 0.19 秒,就是 313 BPM 那种读数。
/// - 每分钟几下(`pulsesPerMinute`)= 60 / 间隔中位数,只在间隔够多(`minimumIntervals`)并且大多落在中位数 ±`tolerance`
///   以内(占比 ≥ `minimumSteadyShare`)时给;漏了几拍还算齐(漏拍那一下是两倍间隔,占少数),乱的给 nil,不给一个跳来跳去的数。
public struct BassPulseRecentSummary: Equatable, Sendable {
    /// 窗口里的份数、数到的脉冲。
    public var entries: Int
    public var peaks: Int
    /// 相邻脉冲间隔的中位数(秒);不到两下时 nil。
    public var medianInterval: Double?
    /// 落在中位数 ±`tolerance` 以内的间隔占比;没有间隔时 0。
    public var steadyShare: Double
    /// 每分钟几下;不够齐、不够多时 nil。
    public var pulsesPerMinute: Double?
    /// 窗口里响应的均值、最大值。
    public var mean: Double
    public var max: Double

    public static let window = 8.0
    public static let peakThreshold = 0.5
    public static let rearmThreshold = 0.25
    /// 两下脉冲最短隔多久(秒):0.3 秒 = 每分钟最多 200 下。
    public static let minimumInterval = 0.3
    public static let minimumIntervals = 4
    public static let tolerance = 0.15
    public static let minimumSteadyShare = 0.6

    /// 时间线里 (now − window, now] 那一段的概况。
    public static func make(timeline: BassPulseTimeline, now: Double) -> BassPulseRecentSummary {
        guard now.isFinite else { return make([]) }
        return make(timeline.entries(after: now - window, through: now))
    }

    /// 一段按时间顺序的响应的概况。
    public static func make(_ entries: [BassPulseTimeline.Entry]) -> BassPulseRecentSummary {
        var peaks: [Double] = []
        var armed = true
        for entry in entries {
            if armed, entry.response >= peakThreshold {
                armed = false
                if let last = peaks.last, entry.time - last < minimumInterval { continue }
                peaks.append(entry.time)
            } else if !armed, entry.response < rearmThreshold {
                armed = true
            }
        }
        let intervals = zip(peaks.dropFirst(), peaks).map { $0 - $1 }.sorted()
        var median: Double?
        if !intervals.isEmpty {
            let mid = intervals.count / 2
            median = intervals.count % 2 == 1 ? intervals[mid] : (intervals[mid - 1] + intervals[mid]) / 2
        }
        var share = 0.0
        if let median, median > 0 {
            share = Double(intervals.filter { abs($0 - median) <= tolerance * median }.count) / Double(intervals.count)
        }
        var perMinute: Double?
        if let median, median > 0, intervals.count >= minimumIntervals, share >= minimumSteadyShare {
            perMinute = 60 / median
        }
        let responses = entries.map(\.response)
        return BassPulseRecentSummary(
            entries: entries.count, peaks: peaks.count, medianInterval: median, steadyShare: share, pulsesPerMinute: perMinute,
            mean: responses.isEmpty ? 0 : responses.reduce(0, +) / Double(responses.count), max: responses.max() ?? 0)
    }
}

/// mach 绝对时间 ↔ 秒(跟 `CACurrentMediaTime()`、display link 的时间戳同一个时钟)。
public enum BassPulseHostClock {
    private static let ratio: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    public static func seconds(_ hostTime: UInt64) -> Double { Double(hostTime) * ratio }
    public static var now: Double { seconds(mach_absolute_time()) }

    /// 采样环的锚点(某一帧的主机时刻)→ 任意一帧的秒数。`anchorHostTime` 是 0 时用 `fallbackSeconds`(那一帧到达的时刻)。
    public static func frameSeconds(_ frame: Int64, anchorFrame: Int64, anchorHostTime: UInt64, fallbackSeconds: Double,
                                    sampleRate: Double) -> Double {
        let base = anchorHostTime != 0 ? seconds(anchorHostTime) : fallbackSeconds
        guard sampleRate > 0 else { return base }
        return base + Double(frame - anchorFrame) / sampleRate
    }
}
