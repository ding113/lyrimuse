import Accelerate
import Foundation

/// MDX-Net 的网络本体:`mix_spec` [1, 4, dimF, dimT] → `vocals_spec`(同形状,人声复数谱,不是掩码),都按 C 顺序摊平。
public protocol MDXSpectrogramModel: AnyObject {
    func predict(_ spec: [Float]) throws -> [Float]
}

/// UVR MDX-Net Voc_FT 的参数(coreml-models.md §3,跟 audio-separator 0.48.0 逐行核对过)。
public struct MDXConfig: Equatable, Sendable {
    public var nFFT = 7680
    public var hop = 1024
    public var dimF = 3072
    public var dimT = 256
    public var trim = 3840
    public var overlap = 0.25
    public var zeroedBins = 3

    public init() {}

    public static let vocFT = MDXConfig()
    public var chunk: Int { hop * (dimT - 1) }
    public var gen: Int { chunk - 2 * trim }
    public var step: Int { Int((1 - overlap) * Double(chunk)) }
    public var specCount: Int { 4 * dimF * dimT }
}

/// 人声分离的 DSP 外壳:每块 STFT(周期 Hann,中心反射填充)→ 只留前 dimF 个 bin、清掉最低 3 个 → 模型 → iSTFT;
/// 块与块之间按 `demix()` 的规则补零、步进、对称 Hann 交叉淡化、除以窗和。
///
/// 两种用法:`demix` 一次处理整段(离线);`append` / `finish` 边播边喂,只交出已经定稿的样本(某个位置之后不会再有块覆盖它),
/// 结果跟一次处理整段逐样本相同。不做峰值归一化、不乘 compensate(coreml-models.md §3「增益」)。
public final class MDXSeparator {
    public let config: MDXConfig
    private let model: MDXSpectrogramModel
    private let stft: AASTFT
    private var fullWindow: [Float]

    // 流式状态:都用补零后的「混合信号坐标」(前面补了 trim 个零)。
    private var mix: [[Float]] = [[], []]
    private var mixBase = 0
    private var result: [[Float]] = [[], []]
    private var divider: [Float] = []
    private var accBase = 0
    private var nextChunk = 0
    private var received = 0
    private var emitted = 0
    public private(set) var chunksProcessed = 0
    public private(set) var modelSeconds: Double = 0
    public private(set) var dspSeconds: Double = 0

    public init?(model: MDXSpectrogramModel, config: MDXConfig = .vocFT, stftWindow: [Float]? = nil) {
        let window = stftWindow ?? AAWindow.periodicHann(config.nFFT)
        guard window.count == config.nFFT, let stft = AASTFT(nFFT: config.nFFT, hop: config.hop, window: window) else { return nil }
        self.config = config
        self.model = model
        self.stft = stft
        fullWindow = AAWindow.symmetricHann(config.chunk)
        reset()
    }

    public func reset() {
        mix = [[Float](repeating: 0, count: config.trim), [Float](repeating: 0, count: config.trim)]
        mixBase = 0
        result = [[], []]
        divider = []
        accBase = 0
        nextChunk = 0
        received = 0
        emitted = config.trim
        chunksProcessed = 0
        modelSeconds = 0
        dspSeconds = 0
    }

    /// 一块:[2][chunk] → STFT → 模型 → iSTFT → [2][chunk]。测试向量逐级对照用。
    public func processChunk(_ channels: [[Float]]) throws -> [[Float]] {
        let spec = spectrogram(channels)
        let t0 = Date()
        let out = try model.predict(spec)
        modelSeconds += Date().timeIntervalSince(t0)
        return inverse(out)
    }

    /// 两个声道各 `chunk` 个样本 → 模型输入 [1, 4, dimF, dimT](已清掉最低 `zeroedBins` 个 bin)。
    public func spectrogram(_ channels: [[Float]]) -> [Float] {
        let t0 = Date()
        let c = config
        var spec = [Float](repeating: 0, count: c.specCount)
        spec.withUnsafeMutableBufferPointer { sp in
            for ch in 0..<2 {
                let reBase = (2 * ch) * c.dimF * c.dimT
                let imBase = (2 * ch + 1) * c.dimF * c.dimT
                channels[ch].withUnsafeBufferPointer { xp in
                    stft.forward(xp) { t, re, im in
                        guard t < c.dimT else { return }
                        for f in c.zeroedBins..<c.dimF {
                            sp[reBase + f * c.dimT + t] = re[f]
                            sp[imBase + f * c.dimT + t] = im[f]
                        }
                    }
                }
            }
        }
        dspSeconds += Date().timeIntervalSince(t0)
        return spec
    }

    /// 模型输出 [1, 4, dimF, dimT] → 两个声道各 `chunk` 个样本(bin dimF 以上补零)。
    public func inverse(_ out: [Float]) -> [[Float]] {
        let t0 = Date()
        let c = config
        var channels: [[Float]] = []
        out.withUnsafeBufferPointer { op in
            for ch in 0..<2 {
                let reBase = (2 * ch) * c.dimF * c.dimT
                let imBase = (2 * ch + 1) * c.dimF * c.dimT
                var y = [Float](repeating: 0, count: stft.inverseLength(frames: c.dimT))
                y.withUnsafeMutableBufferPointer { yp in
                    stft.inverse(frames: c.dimT, out: yp.baseAddress!) { t, re, im in
                        let bins = stft.bins
                        for f in 0..<bins {
                            if f < c.dimF {
                                re[f] = op[reBase + f * c.dimT + t]
                                im[f] = op[imBase + f * c.dimT + t]
                            } else {
                                re[f] = 0
                                im[f] = 0
                            }
                        }
                    }
                }
                channels.append(y)
            }
        }
        dspSeconds += Date().timeIntervalSince(t0)
        return channels
    }

    /// 整段一次处理(audio-separator `demix()`)。
    public func demix(_ channels: [[Float]]) throws -> [[Float]] {
        reset()
        var out = try append(channels)
        let tail = try finish()
        for c in 0..<2 { out[c].append(contentsOf: tail[c]) }
        return out
    }

    /// 喂一段立体声(两个声道等长),返回已经定稿的人声(从上次交出的地方接着)。
    public func append(_ channels: [[Float]]) throws -> [[Float]] {
        let n = channels[0].count
        for c in 0..<2 { mix[c].append(contentsOf: channels[c]) }
        received += n
        var out: [[Float]] = [[], []]
        let c = config
        while c.trim + received >= nextChunk * c.step + c.chunk {
            try runChunk(start: nextChunk * c.step, length: c.chunk)
            nextChunk += 1
            emit(upTo: nextChunk * c.step, into: &out)
        }
        return out
    }

    /// 输入到头了:按整段的规则补零、处理剩下的块(最后一块的窗变短),交出剩下的人声。
    public func finish() throws -> [[Float]] {
        let c = config
        let len = received
        guard len > 0 else { return [[], []] }
        let pad = c.gen + c.trim - (len % c.gen)
        let total = c.trim + len + pad
        for c2 in 0..<2 { mix[c2].append(contentsOf: [Float](repeating: 0, count: max(0, total - (mixBase + mix[c2].count)))) }
        var out: [[Float]] = [[], []]
        while nextChunk * c.step < c.trim + len {
            let s = nextChunk * c.step
            try runChunk(start: s, length: min(c.chunk, total - s))
            nextChunk += 1
        }
        emit(upTo: c.trim + len, into: &out)
        return out
    }

    /// 处理从混合坐标 `start` 起的一块(实际长度 `length`,不足 chunk 的部分补零),窗长 = `length`。
    private func runChunk(start s: Int, length m: Int) throws {
        let c = config
        var part: [[Float]] = [[], []]
        for ch in 0..<2 {
            let lo = s - mixBase
            var p = [Float](repeating: 0, count: c.chunk)
            let avail = max(0, min(m, mix[ch].count - lo))
            if avail > 0 { p.replaceSubrange(0..<avail, with: mix[ch][lo..<(lo + avail)]) }
            part[ch] = p
        }
        let y = try processChunk(part)
        chunksProcessed += 1
        let window = m == c.chunk ? fullWindow : AAWindow.symmetricHann(m)
        // 累加缓冲按需要往后长。
        let needed = s + m - accBase
        if divider.count < needed {
            let grow = needed - divider.count
            divider.append(contentsOf: [Float](repeating: 0, count: grow))
            for ch in 0..<2 { result[ch].append(contentsOf: [Float](repeating: 0, count: grow)) }
        }
        let off = s - accBase
        for ch in 0..<2 {
            result[ch].withUnsafeMutableBufferPointer { rp in
                y[ch].withUnsafeBufferPointer { yp in
                    window.withUnsafeBufferPointer { wp in
                        vDSP_vma(yp.baseAddress!, 1, wp.baseAddress!, 1, rp.baseAddress! + off, 1, rp.baseAddress! + off, 1, vDSP_Length(m))
                    }
                }
            }
        }
        divider.withUnsafeMutableBufferPointer { dp in
            vDSP_vadd(dp.baseAddress! + off, 1, window, 1, dp.baseAddress! + off, 1, vDSP_Length(m))
        }
    }

    /// 交出混合坐标 [emitted, upTo) 的结果(除以窗和;窗和为 0 的位置给 0),并丢掉不再需要的缓冲。
    private func emit(upTo end: Int, into out: inout [[Float]]) {
        guard end > emitted else { return }
        for ch in 0..<2 {
            var seg = [Float](repeating: 0, count: end - emitted)
            for i in emitted..<end {
                let k = i - accBase
                let d = k < divider.count ? divider[k] : 0
                seg[i - emitted] = d > 0 ? result[ch][k] / d : 0
            }
            out[ch].append(contentsOf: seg)
        }
        emitted = end
        // 下一块从 nextChunk·step 起:那之前的混合信号和累加结果都用不到了。
        let keepFrom = min(emitted, nextChunk * config.step)
        if keepFrom > accBase {
            let drop = min(divider.count, keepFrom - accBase)
            divider.removeFirst(drop)
            for ch in 0..<2 { result[ch].removeFirst(drop) }
            accBase += drop
        }
        let mixKeep = nextChunk * config.step
        if mixKeep > mixBase {
            let drop = min(mix[0].count, mixKeep - mixBase)
            for ch in 0..<2 { mix[ch].removeFirst(drop) }
            mixBase += drop
        }
    }
}
