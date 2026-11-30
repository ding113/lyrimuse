import Accelerate
import Foundation

// 音频对齐的信号处理(全部 vDSP,不碰 Core ML):实数 DFT、STFT / iSTFT(torch.stft / torch.istft 口径)、
// librosa Slaney 梅尔滤波器组、Dolphin 的 log-mel 前端、wav2vec2 的波形归一化、零群延迟的 sinc 重采样、20 ms 能量 VAD。
// 口径的依据是 docs/research/lyrics-rewrite/audio-align/coreml-models.md §3–§4;各段都有 selftest 对照数值。
// 这些类型都不是线程安全的(带工作缓冲),一个工作队列一份。

// MARK: - 实数 DFT

/// numpy.fft.rfft / irfft,底下是 vDSP_DFT_zrop(长度要是 f·2ⁿ,f ∈ {1, 3, 5, 15}:512、7680 都行)。
/// vDSP 的实数正变换输出是数学 DFT 的 2 倍,直流放在 re[0]、奈奎斯特放在 im[0];这里拆包并缩放,
/// `forward` 跟 rfft 逐项一致,`inverse` 跟 irfft 一致(含 1/N)。
public final class AARealDFT {
    public let length: Int
    private let forwardSetup: vDSP_DFT_Setup
    private let inverseSetup: vDSP_DFT_Setup
    private var even: [Float]
    private var odd: [Float]
    private var outRe: [Float]
    private var outIm: [Float]

    public init?(length: Int) {
        guard length >= 32, length % 2 == 0,
              let f = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(length), .FORWARD) else { return nil }
        guard let i = vDSP_DFT_zrop_CreateSetup(f, vDSP_Length(length), .INVERSE) else {
            vDSP_DFT_DestroySetup(f)
            return nil
        }
        self.length = length
        forwardSetup = f
        inverseSetup = i
        let h = length / 2
        even = [Float](repeating: 0, count: h)
        odd = [Float](repeating: 0, count: h)
        outRe = [Float](repeating: 0, count: h)
        outIm = [Float](repeating: 0, count: h)
    }

    deinit {
        vDSP_DFT_DestroySetup(forwardSetup)
        vDSP_DFT_DestroySetup(inverseSetup)
    }

    public var bins: Int { length / 2 + 1 }

    /// `x` 有 `length` 个实数;`re`、`im` 各写 `length/2 + 1` 个 bin(rfft,不归一化)。
    public func forward(_ x: UnsafePointer<Float>, re: UnsafeMutablePointer<Float>, im: UnsafeMutablePointer<Float>) {
        let h = length / 2
        even.withUnsafeMutableBufferPointer { ev in
            odd.withUnsafeMutableBufferPointer { od in
                var split = DSPSplitComplex(realp: ev.baseAddress!, imagp: od.baseAddress!)
                x.withMemoryRebound(to: DSPComplex.self, capacity: h) { cx in
                    vDSP_ctoz(cx, 2, &split, 1, vDSP_Length(h))
                }
                outRe.withUnsafeMutableBufferPointer { orp in
                    outIm.withUnsafeMutableBufferPointer { oip in
                        vDSP_DFT_Execute(forwardSetup, ev.baseAddress!, od.baseAddress!, orp.baseAddress!, oip.baseAddress!)
                        var half: Float = 0.5
                        let dc = orp[0], nyquist = oip[0]
                        vDSP_vsmul(orp.baseAddress!, 1, &half, re, 1, vDSP_Length(h))
                        vDSP_vsmul(oip.baseAddress!, 1, &half, im, 1, vDSP_Length(h))
                        re[0] = dc * 0.5
                        im[0] = 0
                        re[h] = nyquist * 0.5
                        im[h] = 0
                    }
                }
            }
        }
    }

    /// `re`、`im` 各 `length/2 + 1` 个 bin → `out` 写 `length` 个实数(irfft,含 1/N;直流和奈奎斯特的虚部不看)。
    public func inverse(re: UnsafePointer<Float>, im: UnsafePointer<Float>, out: UnsafeMutablePointer<Float>) {
        let h = length / 2
        even.withUnsafeMutableBufferPointer { ev in
            odd.withUnsafeMutableBufferPointer { od in
                // 打包:even = re[0..h-1],odd = im[0..h-1],其中 odd[0] 放奈奎斯特的实部。
                ev.baseAddress!.update(from: re, count: h)
                od.baseAddress!.update(from: im, count: h)
                od[0] = re[h]
                outRe.withUnsafeMutableBufferPointer { orp in
                    outIm.withUnsafeMutableBufferPointer { oip in
                        vDSP_DFT_Execute(inverseSetup, ev.baseAddress!, od.baseAddress!, orp.baseAddress!, oip.baseAddress!)
                        var scale = 1 / Float(length)
                        var split = DSPSplitComplex(realp: orp.baseAddress!, imagp: oip.baseAddress!)
                        out.withMemoryRebound(to: DSPComplex.self, capacity: h) { cx in
                            vDSP_ztoc(&split, 1, cx, 2, vDSP_Length(h))
                        }
                        vDSP_vsmul(out, 1, &scale, out, 1, vDSP_Length(length))
                    }
                }
            }
        }
    }
}

// MARK: - 窗函数

public enum AAWindow {
    /// torch.hann_window(n, periodic: true):w[k] = 0.5 − 0.5·cos(2πk/n)。
    public static func periodicHann(_ n: Int) -> [Float] {
        (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n))) }
    }

    /// numpy.hanning(m):对称 Hann,两端为 0。MDX 分块交叉淡化用。
    public static func symmetricHann(_ m: Int) -> [Float] {
        guard m > 1 else { return [Float](repeating: 1, count: max(0, m)) }
        return (0..<m).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(m - 1))) }
    }

    /// 把长度 `w.count` 的窗居中放进 `n` 点(前后补零),torch.stft 的 win_length < n_fft 口径。
    public static func centered(_ w: [Float], in n: Int) -> [Float] {
        guard w.count < n else { return Array(w.prefix(n)) }
        let left = (n - w.count) / 2
        var out = [Float](repeating: 0, count: n)
        for (i, v) in w.enumerated() { out[left + i] = v }
        return out
    }
}

// MARK: - STFT / iSTFT

/// torch.stft(center: true, pad_mode: "reflect", onesided, normalized: false) 与 torch.istft(center: true)。
public final class AASTFT {
    public let nFFT: Int
    public let hop: Int
    /// 长度 nFFT(已居中补零)。
    public let window: [Float]
    private let dft: AARealDFT
    private var frame: [Float]
    private var tmp: [Float]

    public init?(nFFT: Int, hop: Int, window: [Float]) {
        guard window.count == nFFT, hop > 0, let dft = AARealDFT(length: nFFT) else { return nil }
        self.nFFT = nFFT
        self.hop = hop
        self.window = window
        self.dft = dft
        frame = [Float](repeating: 0, count: nFFT)
        tmp = [Float](repeating: 0, count: nFFT)
    }

    public var bins: Int { nFFT / 2 + 1 }

    /// center = true 时的帧数:1 + n / hop。
    public func frameCount(samples n: Int) -> Int { 1 + n / hop }

    /// numpy pad(mode: "reflect") 的下标:不含边界点本身,超出一个周期时继续反射。纯函数,selftest 覆盖。
    public static func reflectIndex(_ j: Int, count n: Int) -> Int {
        guard n > 1 else { return 0 }
        let period = 2 * (n - 1)
        var r = j % period
        if r < 0 { r += period }
        return r < n ? r : period - r
    }

    /// 对 `x` 做中心化 STFT,逐帧回调 (帧号, re, im),re / im 各 `bins` 个。
    public func forward(_ x: UnsafeBufferPointer<Float>, _ body: (Int, UnsafePointer<Float>, UnsafePointer<Float>) -> Void) {
        let n = x.count
        let pad = nFFT / 2
        let frames = frameCount(samples: n)
        var re = [Float](repeating: 0, count: bins)
        var im = [Float](repeating: 0, count: bins)
        let base = x.baseAddress!
        for t in 0..<frames {
            let start = t * hop - pad
            frame.withUnsafeMutableBufferPointer { fp in
                if start >= 0 && start + nFFT <= n {
                    fp.baseAddress!.update(from: base + start, count: nFFT)
                } else {
                    for k in 0..<nFFT {
                        let j = start + k
                        fp[k] = (j >= 0 && j < n) ? base[j] : base[Self.reflectIndex(j, count: n)]
                    }
                }
                window.withUnsafeBufferPointer { wp in
                    vDSP_vmul(fp.baseAddress!, 1, wp.baseAddress!, 1, fp.baseAddress!, 1, vDSP_Length(nFFT))
                }
                re.withUnsafeMutableBufferPointer { rp in
                    im.withUnsafeMutableBufferPointer { ip in
                        dft.forward(fp.baseAddress!, re: rp.baseAddress!, im: ip.baseAddress!)
                        body(t, rp.baseAddress!, ip.baseAddress!)
                    }
                }
            }
        }
    }

    /// torch.istft(center: true) 的输出长度:hop·(frames − 1)。
    public func inverseLength(frames: Int) -> Int { hop * max(0, frames - 1) }

    /// 逆变换:`spectrum(t, re, im)` 填第 t 帧的 `bins` 个 bin;结果写进 `out`(长度 `inverseLength(frames:)`)。
    /// 逐帧 irfft × 窗,按 hop 重叠相加,除以窗平方的重叠和(< 1e-11 的位置给 0),去掉两端各 nFFT/2。
    public func inverse(frames: Int, out: UnsafeMutablePointer<Float>,
                        spectrum: (Int, UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) -> Void) {
        let total = nFFT + hop * max(0, frames - 1)
        var acc = [Float](repeating: 0, count: total)
        var env = [Float](repeating: 0, count: total)
        var re = [Float](repeating: 0, count: bins)
        var im = [Float](repeating: 0, count: bins)
        var wsq = [Float](repeating: 0, count: nFFT)
        vDSP_vsq(window, 1, &wsq, 1, vDSP_Length(nFFT))
        for t in 0..<frames {
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    spectrum(t, rp.baseAddress!, ip.baseAddress!)
                    tmp.withUnsafeMutableBufferPointer { tp in
                        dft.inverse(re: rp.baseAddress!, im: ip.baseAddress!, out: tp.baseAddress!)
                        window.withUnsafeBufferPointer { wp in
                            vDSP_vmul(tp.baseAddress!, 1, wp.baseAddress!, 1, tp.baseAddress!, 1, vDSP_Length(nFFT))
                        }
                        acc.withUnsafeMutableBufferPointer { ap in
                            let dst = ap.baseAddress! + t * hop
                            vDSP_vadd(dst, 1, tp.baseAddress!, 1, dst, 1, vDSP_Length(nFFT))
                        }
                    }
                }
            }
            env.withUnsafeMutableBufferPointer { ep in
                let dst = ep.baseAddress! + t * hop
                vDSP_vadd(dst, 1, wsq, 1, dst, 1, vDSP_Length(nFFT))
            }
        }
        let pad = nFFT / 2
        let length = inverseLength(frames: frames)
        for i in 0..<length {
            let e = env[i + pad]
            out[i] = e > 1e-11 ? acc[i + pad] / e : 0
        }
    }
}

// MARK: - 梅尔滤波器组

public enum AAMel {
    /// librosa.hz_to_mel(htk: false):Slaney 刻度,1 kHz 以下线性、以上对数。
    public static func hzToMel(_ f: Double) -> Double {
        let fSp = 200.0 / 3, minLogHz = 1000.0, minLogMel = minLogHz / fSp, logStep = log(6.4) / 27
        return f >= minLogHz ? minLogMel + log(f / minLogHz) / logStep : f / fSp
    }

    public static func melToHz(_ m: Double) -> Double {
        let fSp = 200.0 / 3, minLogHz = 1000.0, minLogMel = minLogHz / fSp, logStep = log(6.4) / 27
        return m >= minLogMel ? minLogHz * exp(logStep * (m - minLogMel)) : fSp * m
    }

    /// librosa.filters.mel(sr:, n_fft:, n_mels:, fmin:, fmax:, htk: false, norm: "slaney"),按 [bins, mels] 行优先排
    /// (跟 Dolphin 的 `frontend/mel_filterbank.npy` 同一布局)。模型目录里有 npy 时以 npy 为准,这份只给测试和兜底。
    public static func slaneyFilterbank(sampleRate: Double, nFFT: Int, mels: Int, fmin: Double = 0, fmax: Double? = nil) -> [Float] {
        let bins = nFFT / 2 + 1
        let top = fmax ?? sampleRate / 2
        let fft = (0..<bins).map { Double($0) * sampleRate / Double(nFFT) }
        let lo = hzToMel(fmin), hi = hzToMel(top)
        let points = (0..<(mels + 2)).map { melToHz(lo + (hi - lo) * Double($0) / Double(mels + 1)) }
        var out = [Float](repeating: 0, count: bins * mels)
        for m in 0..<mels {
            let f0 = points[m], f1 = points[m + 1], f2 = points[m + 2]
            let enorm = 2.0 / (f2 - f0)
            for b in 0..<bins {
                let lower = (fft[b] - f0) / (f1 - f0)
                let upper = (f2 - fft[b]) / (f2 - f1)
                let w = max(0, min(lower, upper))
                out[b * mels + m] = Float(w * enorm)
            }
        }
        return out
    }
}

// MARK: - CTC 前端

/// wav2vec2-large(HF `do_normalize`):对补零前的样本求均值和总体方差(double 累加),y = (x − mean)/sqrt(var + 1e-7)。
public enum AAWaveformNorm {
    public static func normalize(_ x: [Float], epsilon: Double = 1e-7) -> [Float] {
        guard !x.isEmpty else { return x }
        var sum = 0.0, sumSq = 0.0
        for v in x {
            let d = Double(v)
            sum += d
            sumSq += d * d
        }
        let n = Double(x.count)
        let mean = sum / n
        let variance = max(0, sumSq / n - mean * mean)
        let inv = 1 / sqrt(variance + epsilon)
        var out = [Float](repeating: 0, count: x.count)
        var m = Float(-mean), s = Float(inv)
        vDSP_vsadd(x, 1, &m, &out, 1, vDSP_Length(x.count))
        vDSP_vsmul(out, 1, &s, &out, 1, vDSP_Length(x.count))
        return out
    }
}

/// Dolphin(ESPnet DefaultFrontend):中心化 STFT(512 点,帧移 160,400 点周期 Hann 居中)→ 功率谱 → Slaney 梅尔 → ln(max(·, 1e-10))。
/// 全局 MVN 在 Core ML 图里,这里不做。输出 [帧, mels] 行优先。
public final class AALogMelFrontend {
    public let mels: Int
    private let stft: AASTFT
    /// [bins, mels] 行优先。
    private let filterbank: [Float]
    public let floor: Float

    public init?(nFFT: Int = 512, hop: Int = 160, window: [Float]? = nil, filterbank: [Float]? = nil, mels: Int = 80,
                 sampleRate: Double = 16000, floor: Float = 1e-10) {
        let w = window ?? AAWindow.centered(AAWindow.periodicHann(400), in: nFFT)
        let bins = nFFT / 2 + 1
        let fb = filterbank ?? AAMel.slaneyFilterbank(sampleRate: sampleRate, nFFT: nFFT, mels: mels)
        guard fb.count == bins * mels, let stft = AASTFT(nFFT: nFFT, hop: hop, window: w) else { return nil }
        self.mels = mels
        self.stft = stft
        self.filterbank = fb
        self.floor = floor
    }

    public func frameCount(samples n: Int) -> Int { stft.frameCount(samples: n) }

    public func features(_ x: [Float]) -> [Float] {
        let frames = stft.frameCount(samples: x.count)
        let bins = stft.bins
        var power = [Float](repeating: 0, count: frames * bins)
        x.withUnsafeBufferPointer { xp in
            power.withUnsafeMutableBufferPointer { pp in
                stft.forward(xp) { t, re, im in
                    let row = pp.baseAddress! + t * bins
                    vDSP_vsq(re, 1, row, 1, vDSP_Length(bins))
                    vDSP_vma(im, 1, im, 1, row, 1, row, 1, vDSP_Length(bins))
                }
            }
        }
        var out = [Float](repeating: 0, count: frames * mels)
        vDSP_mmul(power, 1, filterbank, 1, &out, 1, vDSP_Length(frames), vDSP_Length(mels), vDSP_Length(bins))
        var lo = floor, hi = Float.greatestFiniteMagnitude
        vDSP_vclip(out, 1, &lo, &hi, &out, 1, vDSP_Length(out.count))
        var count = Int32(out.count)
        out.withUnsafeMutableBufferPointer { op in vvlogf(op.baseAddress!, op.baseAddress!, &count) }
        return out
    }
}

// MARK: - 重采样

/// 任意有理比例的窗函数 sinc 重采样(Kaiser 窗,两侧各 `halfTaps` 个点,零群延迟):第 n 个输出对准输入的 n·(in/out) 处,
/// 不引入整体延迟(AVAudioConverter 的延迟不好确定,对齐要毫秒级)。可以流式喂:每次 `process` 交出已经能算的输出,
/// `finish` 补零冲完尾巴。多声道按平面([声道][样本])进出。
public final class AAResampler {
    public let inputRate: Int
    public let outputRate: Int
    public let channels: Int
    /// 输出 n 对应输入位置 n·up/down(约分后的整数比)。
    private let up: Int
    private let down: Int
    private let halfTaps: Int
    private let phases: Int
    /// [phase][2·halfTaps] 的系数表。
    private let table: [Float]
    private var pending: [[Float]]
    /// pending[0] 对应的绝对输入样本号。
    private var pendingStart = 0
    /// 下一个要出的输出样本号。
    private var nextOutput = 0
    private var finished = false

    /// `zeroCrossings`:低采样率一侧每边多少个零点(核宽度按降采样比例放宽,过渡带跟着输出采样率走)。
    public init?(inputRate: Int, outputRate: Int, channels: Int, zeroCrossings: Int = 24, beta: Double = 8.6) {
        guard inputRate > 0, outputRate > 0, channels > 0, zeroCrossings > 0 else { return nil }
        let g = Self.gcd(inputRate, outputRate)
        self.inputRate = inputRate
        self.outputRate = outputRate
        self.channels = channels
        up = inputRate / g
        down = outputRate / g
        let ratio = min(1.0, Double(outputRate) / Double(inputRate))
        let halfTaps = Int((Double(zeroCrossings) / ratio).rounded(.up))
        self.halfTaps = halfTaps
        // 分数位置的分母就是 down:down 不大时每个相位精确一行,否则量化到 4096 档。
        let phases = down <= 4096 ? down : 4096
        self.phases = phases
        // 截止频率:降采样时取输出奈奎斯特的 0.95(抗混叠),升采样时取输入奈奎斯特的 0.95。
        let cutoff = 0.95 * ratio
        let taps = 2 * halfTaps
        var t = [Float](repeating: 0, count: (phases + 1) * taps)
        let i0 = Self.besselI0(beta)
        for p in 0...phases {
            let frac = Double(p) / Double(phases)
            var row = [Double](repeating: 0, count: taps)
            var sum = 0.0
            for k in 0..<taps {
                // 输入点 i0 + k − halfTaps + 1 相对插值位置 x 的距离。
                let d = Double(k - halfTaps + 1) - frac
                let sinc = d == 0 ? 1.0 : sin(Double.pi * cutoff * d) / (Double.pi * cutoff * d)
                let r = d / Double(halfTaps)
                let w = abs(r) >= 1 ? 0 : Self.besselI0(beta * sqrt(1 - r * r)) / i0
                row[k] = cutoff * sinc * w
                sum += row[k]
            }
            // 每个相位单独归一化到直流增益 1(相位之间没有纹波)。
            for k in 0..<taps { t[p * taps + k] = Float(sum != 0 ? row[k] / sum : row[k]) }
        }
        table = t
        pending = Array(repeating: [], count: channels)
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }

    private static func besselI0(_ x: Double) -> Double {
        var sum = 1.0, term = 1.0
        let q = x * x / 4
        for k in 1..<64 {
            term *= q / Double(k * k)
            sum += term
            if term < sum * 1e-17 { break }
        }
        return sum
    }

    /// 给定输入样本数,一共能出多少个输出(冲完尾巴时用):ceil(n·out/in)。
    public static func outputCount(inputCount n: Int, inputRate: Int, outputRate: Int) -> Int {
        (n * outputRate + inputRate - 1) / inputRate
    }

    /// 喂一段输入([声道][样本],各声道等长),返回这次能算出的输出。
    public func process(_ input: [[Float]]) -> [[Float]] {
        precondition(input.count == channels && !finished)
        for c in 0..<channels { pending[c].append(contentsOf: input[c]) }
        return drain(final: false)
    }

    /// 输入到头了:右侧补零,把剩下的输出(总数 = ceil(总输入·out/in))全部交出。
    public func finish() -> [[Float]] {
        guard !finished else { return Array(repeating: [], count: channels) }
        finished = true
        return drain(final: true)
    }

    private func drain(final: Bool) -> [[Float]] {
        let available = pendingStart + pending[0].count
        let totalOut = final ? Self.outputCount(inputCount: available, inputRate: inputRate, outputRate: outputRate) : Int.max
        var out = Array(repeating: [Float](), count: channels)
        let taps = 2 * halfTaps
        var window = [Float](repeating: 0, count: taps)
        while nextOutput < totalOut {
            // 输入位置 x = nextOutput·up/down = base + frac。
            let num = nextOutput * up
            let base = num / down
            let fracNum = num % down
            let first = base - halfTaps + 1
            let last = base + halfTaps
            if !final && last >= available { break }
            let phase = phases == down ? fracNum : (fracNum * phases + down / 2) / down
            for c in 0..<channels {
                var acc: Float = 0
                pending[c].withUnsafeBufferPointer { src in
                    table.withUnsafeBufferPointer { tp in
                        let coeffs = tp.baseAddress! + phase * taps
                        let offset = first - pendingStart
                        if offset >= 0 && offset + taps <= src.count {
                            vDSP_dotpr(src.baseAddress! + offset, 1, coeffs, 1, &acc, vDSP_Length(taps))
                        } else {
                            for k in 0..<taps {
                                let j = offset + k
                                window[k] = (j >= 0 && j < src.count) ? src[j] : 0
                            }
                            vDSP_dotpr(window, 1, coeffs, 1, &acc, vDSP_Length(taps))
                        }
                    }
                }
                out[c].append(acc)
            }
            nextOutput += 1
        }
        // 丢掉以后用不到的输入(留够左侧 halfTaps 个)。
        let keepFrom = (nextOutput * up) / down - halfTaps + 1
        let drop = min(pending[0].count, max(0, keepFrom - pendingStart))
        if drop > 0 {
            for c in 0..<channels { pending[c].removeFirst(drop) }
            pendingStart += drop
        }
        return out
    }

    /// 一次性重采样整段(离线用)。
    public static func resample(_ input: [[Float]], from inputRate: Int, to outputRate: Int) -> [[Float]] {
        guard inputRate != outputRate else { return input }
        guard let r = AAResampler(inputRate: inputRate, outputRate: outputRate, channels: input.count) else { return input }
        var out = r.process(input)
        let tail = r.finish()
        for c in 0..<out.count { out[c].append(contentsOf: tail[c]) }
        return out
    }
}

// MARK: - 能量 VAD

/// 分离后人声的 20 ms 能量轨:dB,做 5 帧滑动平均(同评测 `VADTrim`)。判有声:高于 max(−50 dBFS, 参考电平 − 35 dB),
/// 参考电平取整段的第 99 百分位(不取最大值,防一个爆音拉高门限)。
public struct AAVoiceActivity: Equatable, Sendable {
    public static let frameSeconds = 0.02
    /// 每帧 dB(平滑后)。
    public var levels: [Float]
    public var thresholdDB: Float

    public init(levels: [Float], thresholdDB: Float) {
        self.levels = levels
        self.thresholdDB = thresholdDB
    }

    public init(samples x: [Float], sampleRate: Double, floorDB: Float = -50, rangeDB: Float = 35) {
        let hop = max(1, Int((Self.frameSeconds * sampleRate).rounded()))
        let n = x.count / hop
        var raw = [Float](repeating: -100, count: n)
        x.withUnsafeBufferPointer { xp in
            for i in 0..<n {
                var ms: Float = 0
                vDSP_measqv(xp.baseAddress! + i * hop, 1, &ms, vDSP_Length(hop))
                raw[i] = 10 * log10f(ms + 1e-10)
            }
        }
        var smooth = raw
        if n >= 5 {
            for i in 0..<n {
                var s: Float = 0, c: Float = 0
                for j in max(0, i - 2)...min(n - 1, i + 2) {
                    s += raw[j]
                    c += 1
                }
                smooth[i] = s / c
            }
        }
        let sorted = smooth.sorted()
        let ref = sorted.isEmpty ? -100 : sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * 0.99))]
        levels = smooth
        thresholdDB = max(floorDB, ref - rangeDB)
    }

    public func isVoiced(frame i: Int) -> Bool { i >= 0 && i < levels.count && levels[i] > thresholdDB }

    /// [fromSeconds, toSeconds) 里有声帧的占比(相对这段音频的起点)。区间为空返回 0。
    public func voicedRatio(fromSeconds a: Double, toSeconds b: Double) -> Double {
        let i0 = max(0, Int((a / Self.frameSeconds).rounded(.down)))
        let i1 = min(levels.count, Int((b / Self.frameSeconds).rounded(.up)))
        guard i1 > i0 else { return 0 }
        var voiced = 0
        for i in i0..<i1 where levels[i] > thresholdDB { voiced += 1 }
        return Double(voiced) / Double(i1 - i0)
    }

    /// 从 `seconds` 起这段连续有声区间的终点(秒);那一刻本身无声返回 nil。
    public func voicedRunEnd(fromSeconds s: Double) -> Double? {
        var i = Int((s / Self.frameSeconds).rounded(.down))
        guard isVoiced(frame: i) else { return nil }
        while isVoiced(frame: i + 1) { i += 1 }
        return Double(i + 1) * Self.frameSeconds
    }
}
