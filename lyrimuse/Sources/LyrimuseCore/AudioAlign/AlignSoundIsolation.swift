import AudioToolbox
import AVFoundation
import Foundation

/// Apple 自带的声音分离效果器 AUSoundIsolation('aufx' / 'vois' / 'appl',macOS 13+,Apple 芯片;没有公开文档)。
/// 当 MDX 的另一个选择来评测:一段混音进去,人声出来。离线手动渲染(不走麦克风、不出声),单声道 (L+R)/2,保留原采样率。
///
/// - 效果器自己有处理延迟:输出按 AU 报的 `latency` 挪回来,离线工具再用互相关核对剩下的偏差(对齐要毫秒级)。
/// - 干湿比:麦克风场景里 > 85 % 会把人声门限得很狠(Szept 的经验);这里只给对齐模型听,默认全湿,评测时两种都比。
public final class SoundIsolationSeparator {
    public enum Mode: Int, Sendable {
        /// macOS 15+。
        case highQualityVoice = 0
        case voice = 1
    }

    public static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)

    /// 这台机器上有没有这个效果器(Intel 机器、老系统上没有)。
    public static var isAvailable: Bool {
        var d = componentDescription
        return AudioComponentFindNext(nil, &d) != nil
    }

    public enum Failure: Error, CustomStringConvertible {
        case unavailable, format, render(String)
        public var description: String {
            switch self {
            case .unavailable: return "AUSoundIsolation unavailable"
            case .format: return "unsupported format"
            case .render(let s): return "render: \(s)"
            }
        }
    }

    public let sampleRate: Double
    public let wetPercent: Float
    public let mode: Mode?
    /// AU 报的处理延迟(样本)。
    public private(set) var latencyFrames = 0
    public private(set) var seconds = 0.0

    private let engine = AVAudioEngine()
    private let effect: AVAudioUnitEffect
    private let format: AVAudioFormat
    private let maxFrames: AVAudioFrameCount = 4096
    private let buffer: AVAudioPCMBuffer
    // 渲染回调读的输入(离线渲染是在调用线程上同步回调的)。
    private var input: UnsafeMutablePointer<Float>?
    private var inputCount = 0
    private var cursor = 0

    public init(sampleRate: Double, wetPercent: Float = 100, mode: Mode? = nil) throws {
        guard Self.isAvailable else { throw Failure.unavailable }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { throw Failure.format }
        self.sampleRate = sampleRate
        self.wetPercent = wetPercent
        self.mode = mode
        self.format = format
        effect = AVAudioUnitEffect(audioComponentDescription: Self.componentDescription)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maxFrames) else { throw Failure.format }
        self.buffer = buffer
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: maxFrames)
        let source = AVAudioSourceNode(format: format) { [unowned self] _, _, frameCount, abl -> OSStatus in
            let list = UnsafeMutableAudioBufferListPointer(abl)
            let n = Int(frameCount)
            for b in list {
                guard let out = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let have = max(0, min(n, self.inputCount - self.cursor))
                if have > 0, let input = self.input { out.update(from: input + self.cursor, count: have) }
                if have < n { (out + have).update(repeating: 0, count: n - have) }
            }
            self.cursor += n
            return noErr
        }
        engine.attach(source)
        engine.attach(effect)
        engine.connect(source, to: effect, format: format)
        engine.connect(effect, to: engine.mainMixerNode, format: format)
        if let tree = effect.auAudioUnit.parameterTree {
            tree.parameter(withAddress: AUParameterAddress(kAUSoundIsolationParam_WetDryMixPercent))?.value = wetPercent
            if let mode {
                tree.parameter(withAddress: AUParameterAddress(kAUSoundIsolationParam_SoundToIsolate))?.value = AUValue(mode.rawValue)
            }
        }
        try engine.start()
        latencyFrames = Int((effect.auAudioUnit.latency * sampleRate).rounded())
    }

    deinit {
        engine.stop()
    }

    /// 一段单声道混音 → 分离后的单声道,长度相同、按 AU 报的延迟挪回来。每次调用前清掉效果器的状态(各段互不影响)。
    public func isolate(_ mono: [Float], extraLatencyFrames: Int = 0) throws -> [Float] {
        let t0 = Date()
        defer { seconds += Date().timeIntervalSince(t0) }
        effect.reset()
        engine.mainMixerNode.reset()
        let lag = max(0, latencyFrames + extraLatencyFrames)
        let total = mono.count + lag
        var out: [Float] = []
        out.reserveCapacity(total)
        try mono.withUnsafeBufferPointer { p in
            input = UnsafeMutablePointer(mutating: p.baseAddress)
            inputCount = mono.count
            cursor = 0
            defer { input = nil; inputCount = 0 }
            while out.count < total {
                let n = AVAudioFrameCount(min(Int(maxFrames), total - out.count))
                let status = try engine.renderOffline(n, to: buffer)
                guard status == .success else { throw Failure.render("\(status.rawValue)") }
                let got = Int(buffer.frameLength)
                guard got > 0, let ch = buffer.floatChannelData?[0] else { throw Failure.render("empty") }
                out.append(contentsOf: UnsafeBufferPointer(start: ch, count: got))
            }
        }
        return Array(out[lag..<(lag + mono.count)])
    }
}
