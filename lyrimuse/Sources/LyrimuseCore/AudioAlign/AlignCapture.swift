import Foundation
import os

// 采集侧的纯逻辑:IO 块(设备采样时刻 + 主机时刻)→ 歌曲时间,连续性守卫(跳转、暂停、变速、缺口),AutoMix / 交叉淡入淡出
// 的过渡段,和有内存上限的人声缓存。真正的 tap 在 App 侧(`AlignmentCapture`),这里不碰 Core Audio,selftest 直接测。

/// 把 tap 的 IO 块换算到歌曲时间。
///
/// 一段「连续采集」(run)里,歌曲时间只按采样数往前走(音频时钟是唯一可信的连续量),起点 = 各块
/// 「锚点外推的播放位置 − 本段已采时长」的中位数:锚点每次重发都有几十到上千毫秒的抖动(QQ 音乐 ±1–1.5 s),
/// 取中位数比信最近一次稳。出现下面任一情况就结束这一段、从下一块重新起一段:
/// - 设备采样时刻接不上(暂停时被 tap 的进程不出声,回调停了;或环形缓冲溢出丢了数据);
/// - 锚点给的位置跟本段按采样数推出来的位置差超过 `seekThresholdMs`(跳转、换了锚点基准);
/// - 没在播、没有锚点、速率不是 1(变速时音频跟歌曲时间不再一比一);
/// - 这一块全是 0(有的播放器暂停时照样送全 0 的缓冲):全 0 的块不进时间轴,也不开新的一段。
///
/// 新一段算「接着上一段」(`resumed`)还是「跳转」(`seek`),两种假设各算一次,有一种接得上(差 ≤ 阈值)就算接着:
/// - 停了:歌曲时间停在上一段的终点(暂停后继续);
/// - 没停:中间那段时间照样在放(歌里一段全 0 的静音、环形缓冲溢出丢了一截),歌曲时间 = 上一段终点 + 设备时钟走过的时长。
/// 接着的几段在歌曲时间上首尾相接,对齐时可以拼成一串用(`AlignSession` 的 chain);跳转的不能。
public struct AlignCaptureTimeline: Sendable {
    public struct Parameters: Equatable, Sendable {
        public var seekThresholdMs: Double = 400
        /// 采样时刻允许的误差(帧)。
        public var gapToleranceFrames: Double = 2
        public var rateTolerance: Double = 0.02
        /// 起点中位数最多看最近多少块。
        public var originWindow: Int = 128
        public init() {}
    }

    public struct Block: Equatable, Sendable {
        /// 这一块第一帧的设备采样时刻(`AudioTimeStamp.mSampleTime`)。
        public var sampleTime: Double
        public var frames: Int
        public var sampleRate: Double
        /// 这一块每个采样都是 0。
        public var silent: Bool

        public init(sampleTime: Double, frames: Int, sampleRate: Double, silent: Bool = false) {
            self.sampleTime = sampleTime
            self.frames = frames
            self.sampleRate = sampleRate
            self.silent = silent
        }
    }

    /// 这一块第一帧那一刻,锚点外推出的播放位置。
    public struct Observation: Equatable, Sendable {
        public var songMs: Double?
        public var rate: Double
        public var playing: Bool

        public init(songMs: Double?, rate: Double, playing: Bool) {
            self.songMs = songMs
            self.rate = rate
            self.playing = playing
        }
    }

    public enum StartReason: String, Equatable, Sendable {
        /// 这首歌第一段。
        case first
        /// 歌曲时间接着上一段(暂停后继续、丢了一截采样)。
        case resumed
        /// 歌曲时间跳了。
        case seek
    }

    public enum DropReason: String, Equatable, Sendable {
        case notPlaying, noAnchor, rate, silence
    }

    public enum Event: Equatable, Sendable {
        /// 接在当前这一段后面;`frameOffset` 是这一块第一帧在段里的帧号。
        case continued(run: Int, frameOffset: Int)
        /// 新起一段。`cut`:上一段是被这一块截断的(播放中、采样接得上,歌曲时间却跳了),上一段的结尾和这一段的开头
        /// 都可能混着另一处的声音(锚点总是晚到一点,见 `AlignSession.Config.seekTailGuardMs`)。
        case started(run: Int, reason: StartReason, cut: Bool = false)
        case dropped(DropReason)
    }

    public struct Run: Equatable, Sendable {
        public var id: Int
        public var startSampleTime: Double
        public var sampleRate: Double
        public var frames: Int
        /// 起点估计样本(歌曲毫秒)。
        public var originSamples: [Double]
        public var originMs: Double

        public var durationMs: Double { Double(frames) / sampleRate * 1000 }
        public var endMs: Double { originMs + durationMs }

        /// 段里第 `frame` 帧的歌曲时间。
        public func songMs(frame: Int) -> Double { originMs + Double(frame) / sampleRate * 1000 }
    }

    public var parameters: Parameters
    public private(set) var current: Run?
    public private(set) var previous: Run?
    /// 上一段之后设备时钟还连着(没拆过 tap):「没停」那种假设才能按采样时刻算中间走过了多久。
    private var previousClockValid = true
    private var nextID = 0

    public init(parameters: Parameters = Parameters()) {
        self.parameters = parameters
    }

    /// 结束当前这一段(换歌、拆 tap 时调)。`deviceRestarts`:之后会重建 tap,采样时刻从别的基数开始,
    /// 下一段只按「停了」那种假设判接不接得上。
    public mutating func close(deviceRestarts: Bool = false) {
        if let current { previous = current }
        current = nil
        if deviceRestarts { previousClockValid = false }
    }

    public mutating func ingest(_ block: Block, _ obs: Observation) -> Event {
        guard obs.playing else {
            close()
            return .dropped(.notPlaying)
        }
        guard let songMs = obs.songMs, songMs.isFinite else {
            close()
            return .dropped(.noAnchor)
        }
        guard abs(obs.rate - 1) <= parameters.rateTolerance else {
            close()
            return .dropped(.rate)
        }
        // 全 0 的块(暂停时照送的缓冲、歌里的数字静音):这一段到上一块为止,它自己不进时间轴。
        guard !block.silent else {
            close()
            return .dropped(.silence)
        }
        if var run = current {
            let expectedSample = run.startSampleTime + Double(run.frames)
            let contiguous = abs(block.sampleTime - expectedSample) <= parameters.gapToleranceFrames
                && block.sampleRate == run.sampleRate
            let predicted = run.songMs(frame: run.frames)
            if contiguous && abs(songMs - predicted) <= parameters.seekThresholdMs {
                let offset = run.frames
                run.originSamples.append(songMs - run.durationMs)
                if run.originSamples.count > parameters.originWindow { run.originSamples.removeFirst() }
                run.originMs = Self.median(run.originSamples)
                run.frames += block.frames
                current = run
                return .continued(run: run.id, frameOffset: offset)
            }
            previous = run
            previousClockValid = true
            current = nil
            let reason = classify(block, songMs: songMs, after: run)
            // 采样接得上、歌曲时间却跳了:播放中的跳转,上一段的尾巴已经是跳转之后的声音。
            return start(block, songMs: songMs, reason: reason, cut: contiguous && reason == .seek)
        }
        guard let prev = previous else { return start(block, songMs: songMs, reason: .first, cut: false) }
        return start(block, songMs: songMs, reason: classify(block, songMs: songMs, after: prev), cut: false)
    }

    /// 「停了」「没停」两种假设有一种接得上就算接着上一段,否则算跳转。
    private func classify(_ block: Block, songMs: Double, after prev: Run) -> StartReason {
        let threshold = parameters.seekThresholdMs
        if abs(songMs - prev.endMs) <= threshold { return .resumed }
        if previousClockValid, block.sampleRate == prev.sampleRate {
            let gapFrames = block.sampleTime - (prev.startSampleTime + Double(prev.frames))
            if gapFrames >= 0, abs(songMs - (prev.endMs + gapFrames / prev.sampleRate * 1000)) <= threshold { return .resumed }
        }
        return .seek
    }

    private mutating func start(_ block: Block, songMs: Double, reason: StartReason, cut: Bool) -> Event {
        let id = nextID
        nextID += 1
        current = Run(id: id, startSampleTime: block.sampleTime, sampleRate: block.sampleRate, frames: block.frames,
                      originSamples: [songMs], originMs: songMs)
        previousClockValid = true
        return .started(run: id, reason: reason, cut: cut)
    }

    static func median(_ xs: [Double]) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// 主机时刻(秒)→ 那一刻的播放位置(毫秒):锚点 `progressMs` 在 `anchorAt` 那一刻,按 `rate` 外推。
    /// `anchorAt` 和 `hostSeconds` 是同一个时钟(App 侧用 uptime)。纯函数,selftest 覆盖。
    public static func songMs(hostSeconds: Double, anchorProgressMs: Double, anchorAt: Double, rate: Double,
                              durationMs: Double? = nil) -> Double {
        var pos = anchorProgressMs + (hostSeconds - anchorAt) * 1000 * (rate > 0 ? rate : 1)
        if let durationMs, durationMs > 0 { pos = min(durationMs, pos) }
        return max(0, pos)
    }
}

/// tap 的 IO 回调写、对齐工作队列读的缓冲:按块存采样(平面、设备采样率)和每块的时间戳(`mSampleTime`、`mHostTime`)。
/// 有上限(默认 8 s):工作队列跟不上时丢最老的块,丢掉的那一截在时间轴上表现为采样时刻接不上(按「继续」处理)。
/// 只在内存里。
public final class AlignCaptureRing: @unchecked Sendable {
    public struct Block: Equatable, Sendable {
        public var sampleTime: Double
        public var hostTime: UInt64
        public var frames: Int

        public init(sampleTime: Double, hostTime: UInt64, frames: Int) {
            self.sampleTime = sampleTime
            self.hostTime = hostTime
            self.frames = frames
        }
    }

    public let capacityFrames: Int
    public let channels: Int
    private var blocks: [Block] = []
    private var data: [[Float]]
    private var pendingFrames = 0
    private var dropped = 0
    private var callbacks = 0
    private var heard = 0
    private var lock = os_unfair_lock()

    public init(capacityFrames: Int, channels: Int = 2) {
        self.capacityFrames = max(1024, capacityFrames)
        self.channels = max(1, channels)
        data = Array(repeating: [], count: max(1, channels))
        for c in 0..<self.channels { data[c].reserveCapacity(Self.typicalFrames) }
    }

    /// 正常情况下两次取之间攒下的帧数(0.25 s × 48 kHz 再留点余量):只预留这么多,上限只在跟不上时才用到。
    static let typicalFrames = 16384

    /// 交错排列的一块(`stride` = 每帧多少个 float;单声道输入复制到各声道)。
    public func write(interleaved p: UnsafePointer<Float>, frames: Int, stride: Int, sampleTime: Double, hostTime: UInt64) {
        guard frames > 0 else { return }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        makeRoom(frames)
        var any = false
        for c in 0..<channels {
            let src = min(c, max(0, stride - 1))
            for i in 0..<frames {
                let v = p[i * stride + src]
                if v != 0 { any = true }
                data[c].append(v)
            }
        }
        finish(frames: frames, sampleTime: sampleTime, hostTime: hostTime, heard: any)
    }

    /// 平面排列的一块(`planes` 少于声道数时用最后一个补)。
    public func write(planes: [UnsafePointer<Float>], frames: Int, sampleTime: Double, hostTime: UInt64) {
        guard frames > 0, !planes.isEmpty else { return }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        makeRoom(frames)
        var any = false
        for c in 0..<channels {
            let p = planes[min(c, planes.count - 1)]
            for i in 0..<frames where p[i] != 0 { any = true; break }
            data[c].append(contentsOf: UnsafeBufferPointer(start: p, count: frames))
        }
        finish(frames: frames, sampleTime: sampleTime, hostTime: hostTime, heard: any)
    }

    private func makeRoom(_ frames: Int) {
        while pendingFrames + frames > capacityFrames, let first = blocks.first {
            blocks.removeFirst()
            for c in 0..<channels { data[c].removeFirst(first.frames) }
            pendingFrames -= first.frames
            dropped += first.frames
        }
    }

    private func finish(frames: Int, sampleTime: Double, hostTime: UInt64, heard any: Bool) {
        blocks.append(Block(sampleTime: sampleTime, hostTime: hostTime, frames: frames))
        pendingFrames += frames
        callbacks += 1
        if any { heard += 1 }
    }

    /// 取走攒下的全部块(平面数据按块首尾相接)。`droppedFrames` 是上次取走以来因为满了丢掉的帧数。
    public func drain() -> (blocks: [Block], channels: [[Float]], droppedFrames: Int) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        let out = (blocks, data, dropped)
        blocks = []
        data = Array(repeating: [], count: channels)
        for c in 0..<channels { data[c].reserveCapacity(Self.typicalFrames) }
        pendingFrames = 0
        dropped = 0
        return out
    }

    /// 回调次数和其中有声的次数(判「没授权 = 全是 0」用)。
    public var counts: (callbacks: Int, heard: Int) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return (callbacks, heard)
    }
}

/// AutoMix / 交叉淡入淡出:换歌时上一首还没放完(剩下 3–40 s 就被换掉,多半是过渡而不是用户切歌),或者新歌不是从头放起,
/// 新歌开头那一段里还混着上一首的声音,不拿来对齐。返回新歌里要排除的歌曲时间区间(毫秒)。纯函数,selftest 覆盖。
///
/// 「不是从头放起」只认第一次看到的位置 > `notFromStartMs`:换歌要隔一两秒才认出来(每秒看一次、播放器报位置也晚),
/// 第一次看到的位置本来就在 1.5–2.5 s(真机上几乎每首都这样,原来 1.5 s 的门槛让几乎每首歌开头 14 s 都不对齐,
/// 没有前奏的歌最好对的开头几行全被扔掉了)。
public enum AlignTransitionGuard {
    public static let notFromStartMs = 4000.0

    public static func excludedLead(previousRemainingMs: Double?, previousWasPlaying: Bool, firstPositionMs: Double) -> ClosedRange<Double>? {
        var overlap: Double = 0
        if previousWasPlaying, let remaining = previousRemainingMs, remaining > 3000, remaining <= 40000 {
            overlap = min(remaining, 20000) + 2000
        }
        let start = max(0, firstPositionMs)
        if start > notFromStartMs { overlap = max(overlap, 12000) }
        guard overlap > 0 else { return nil }
        return 0...(start + overlap)
    }
}

/// 分离后的人声,16 kHz 单声道,按歌曲时间放,有硬上限。
///
/// 每次追加一块(通常是分离器一步的输出,4 秒多),按块存成 Int16 + 这块自己的缩放系数(块浮点):采到的电平随系统设置、
/// 输出设备声道数能低十几 dB,固定满刻度的 Int16 会白白丢掉动态范围。内存 = 样本数 × 2 字节,超过 `capBytes` 就拒收
/// 并记 `overflowed`(之后不再存,已经存下的照样对齐,没存下的那部分留给下一次播放补;开头几句的实时校正不受影响)。
/// 一首歌几段采集(暂停、跳转)按段号(`run`)分开存,对齐时按段挑,不把跳转两边的声音拼在一起。只在内存里,从不落盘。
public final class AlignVocalStore {
    public static let sampleRate = 16000

    public struct Chunk: Sendable {
        public var songStartMs: Double
        public var samples: [Int16]
        public var scale: Float
        /// 属于哪一段连续采集、在段里从第几毫秒起(段的起点估计更新时按它重新换算歌曲时间,见 `rebase`)。
        public var run: Int = -1
        public var runOffsetMs: Double = 0

        public var durationMs: Double { Double(samples.count) * 1000 / Double(AlignVocalStore.sampleRate) }
        public var endMs: Double { songStartMs + durationMs }
    }

    public let capBytes: Int
    public private(set) var chunks: [Chunk] = []
    public private(set) var overflowed = false
    public private(set) var bytes = 0

    public init(capBytes: Int = 40 << 20) {
        self.capBytes = capBytes
    }

    /// 追加一块;超过上限返回 false(之后都拒收,直到 `removeAll`)。
    @discardableResult
    public func append(songStartMs: Double, samples: [Float], run: Int = -1, runOffsetMs: Double = 0) -> Bool {
        guard !samples.isEmpty else { return true }
        let cost = samples.count * MemoryLayout<Int16>.size
        guard !overflowed, bytes + cost <= capBytes else {
            overflowed = true
            return false
        }
        var peak: Float = 0
        for s in samples { peak = max(peak, abs(s)) }
        let scale = peak > 0 ? peak / 32767 : 1
        let q = samples.map { Int16(max(-32767, min(32767, ($0 / scale).rounded()))) }
        chunks.append(Chunk(songStartMs: songStartMs, samples: q, scale: scale, run: run, runOffsetMs: runOffsetMs))
        bytes += cost
        return true
    }

    /// 段 `run` 的起点估计变成了 `originMs`:这一段的块按段内偏移重新换算歌曲时间。
    public func rebase(run: Int, originMs: Double) {
        for i in chunks.indices where chunks[i].run == run {
            chunks[i].songStartMs = originMs + chunks[i].runOffsetMs
        }
    }

    public func removeAll() {
        chunks = []
        bytes = 0
        overflowed = false
    }

    /// 丢掉 `beforeMs` 以前的块(只要开头几句时用,控制内存)。
    public func dropChunks(endingBefore beforeMs: Double) {
        let keep = chunks.filter { $0.endMs > beforeMs }
        bytes = keep.reduce(0) { $0 + $1.samples.count * MemoryLayout<Int16>.size }
        chunks = keep
    }

    /// [fromMs, toMs) 的音频;没采到的地方补零。`coverage` 是真有数据的比例。块有重叠时后来的覆盖先来的。
    public func audio(fromMs: Double, toMs: Double) -> (samples: [Float], coverage: Double) {
        let rate = Double(Self.sampleRate)
        let n = max(0, Int(((toMs - fromMs) * rate / 1000).rounded()))
        guard n > 0 else { return ([], 0) }
        var out = [Float](repeating: 0, count: n)
        var have = [Bool](repeating: false, count: n)
        for chunk in chunks where chunk.endMs > fromMs && chunk.songStartMs < toMs {
            let offset = Int(((chunk.songStartMs - fromMs) * rate / 1000).rounded())
            let lo = max(0, -offset)
            let hi = min(chunk.samples.count, n - offset)
            guard lo < hi else { continue }
            for i in lo..<hi {
                out[offset + i] = Float(chunk.samples[i]) * chunk.scale
                have[offset + i] = true
            }
        }
        let covered = have.reduce(0) { $0 + ($1 ? 1 : 0) }
        return (out, Double(covered) / Double(n))
    }

    /// [fromMs, toMs) 里有数据的比例。
    public func coverage(fromMs: Double, toMs: Double) -> Double {
        Self.unionCoverage(chunks.map { ($0.songStartMs, $0.endMs) }, fromMs: fromMs, toMs: toMs)
    }

    /// 几个区间的并集占 [fromMs, toMs) 的比例(重叠的只算一次)。
    public static func unionCoverage(_ spans: [(Double, Double)], fromMs: Double, toMs: Double) -> Double {
        guard toMs > fromMs else { return 0 }
        var clipped: [(Double, Double)] = spans.compactMap { s in
            let a = max(fromMs, s.0), b = min(toMs, s.1)
            return b > a ? (a, b) : nil
        }
        clipped.sort { $0.0 < $1.0 }
        var covered = 0.0
        var cursor = fromMs
        for (a, b) in clipped where b > cursor {
            covered += b - max(a, cursor)
            cursor = b
        }
        return covered / (toMs - fromMs)
    }

    /// 段 `run` 存下的歌曲时间范围。
    public func span(run: Int) -> (lo: Double, hi: Double)? {
        var lo = Double.infinity, hi = -Double.infinity
        for c in chunks where c.run == run {
            lo = min(lo, c.songStartMs)
            hi = max(hi, c.endMs)
        }
        return hi > lo ? (lo, hi) : nil
    }

    /// 存着的段。
    public var runs: Set<Int> { Set(chunks.map(\.run)) }

    /// 丢掉一整段(太短的碎段)。
    public func removeRun(_ run: Int) {
        chunks.removeAll { $0.run == run }
        bytes = chunks.reduce(0) { $0 + $1.samples.count * MemoryLayout<Int16>.size }
    }

    /// [fromMs, toMs) 的音频,只取 `sources` 里那几段、各自限在 [lo, hi) 里(跳转边上不可信的那一截不要);没采到的地方补零。
    /// 段与段在歌曲时间上重叠时后列的覆盖先列的。`coverage` 是真有数据的比例。
    public func audio(fromMs: Double, toMs: Double, sources: [(run: Int, lo: Double, hi: Double)]) -> (samples: [Float], coverage: Double) {
        let rate = Double(Self.sampleRate)
        let n = max(0, Int(((toMs - fromMs) * rate / 1000).rounded()))
        guard n > 0 else { return ([], 0) }
        var out = [Float](repeating: 0, count: n)
        var have = [Bool](repeating: false, count: n)
        for src in sources {
            let lo = max(fromMs, src.lo), hi = min(toMs, src.hi)
            guard hi > lo else { continue }
            let i0 = max(0, Int(((lo - fromMs) * rate / 1000).rounded()))
            let i1 = min(n, Int(((hi - fromMs) * rate / 1000).rounded()))
            for chunk in chunks where chunk.run == src.run && chunk.endMs > lo && chunk.songStartMs < hi {
                let offset = Int(((chunk.songStartMs - fromMs) * rate / 1000).rounded())
                let a = max(i0, offset), b = min(i1, offset + chunk.samples.count)
                guard a < b else { continue }
                for i in a..<b {
                    out[i] = Float(chunk.samples[i - offset]) * chunk.scale
                    have[i] = true
                }
            }
        }
        let covered = have.reduce(0) { $0 + ($1 ? 1 : 0) }
        return (out, Double(covered) / Double(n))
    }

    /// 已存的歌曲时间范围(最早起点、最晚终点)。
    public var spanMs: ClosedRange<Double>? {
        guard let lo = chunks.map(\.songStartMs).min(), let hi = chunks.map(\.endMs).max() else { return nil }
        return lo...hi
    }
}
