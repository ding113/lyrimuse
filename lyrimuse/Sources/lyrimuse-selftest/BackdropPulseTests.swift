import CoreGraphics
import Foundation
import ImageIO
import LyrimuseCore
import Metal
import simd

// 歌词窗口背景「随音乐律动」:低频脉冲检测(`BassPulseDetector`,合成信号钉住:底鼓串每拍一个脉冲、相位对;持续的低音、
// 人声、粉噪基本不动;静音是 0;44.1k / 48k / 96k 一致)、时间线、画面那一侧的平滑(`StageBackdropPulseFollower`:跟帧率
// 无关、平滑回落)、合成节拍、缩放乘进三份模型矩阵(含 GPU 对照),以及接线契约(共用一条 tap、只在看得见 / 在播 / 动态背景
// 开着时要、设置与登记、不写盘)。
// 设了 LYRIMUSE_BACKDROP_PULSE_SHOTS=<目录> 时,另把 LYRIMUSE_STAGE_BACKDROP_ARTWORK 里的封面按几档强度画一拍里的连续帧,
// 拼成对比图(调参用);不设不碰磁盘。合成信号全是程序生成的,没有任何录音。
func runBackdropPulseTests() {
    let p = StageBackdropParameters.macOS
    let intensity = p.bassPulseIntensity, strength = p.bassPulseScale

    // ---- 检测器:采样率、FFT 点数、输入增益 ----
    do {
        expectEqual([44100.0, 48000, 88200, 96000, 176_400, 192_000].map(BassPulseDetector.fftScale), [1, 1, 2, 2, 4, 4],
                    "脉冲检测: FFT 点数跟着采样率放大,窗长保持 48k 那一档")
        expectEqual([BassPulseDetector(sampleRate: 0) == nil, BassPulseDetector(sampleRate: .nan) == nil,
                     BassPulseDetector(sampleRate: 1000) == nil], [true, true, true], "脉冲检测: 采样率不对不建")
        let d48 = BassPulseDetector(sampleRate: 48000)!, d96 = BassPulseDetector(sampleRate: 96000)!
        expectEqual([d48.fastLength, d48.preciseLength, d48.hop, d96.fastLength, d96.preciseLength, d96.hop],
                    [2048, 4096, 400, 4096, 8192, 800], "脉冲检测: 48k 下 2048 / 4096 点、每 400 个采样一份(120 份 / 秒)")
        expectEqual(BassPulseDetector.defaultInputGain, 0.5, "脉冲检测: tap 的单声道 mixdown(左 + 右)先乘 0.5")
    }

    // ---- 检测器:合成信号 ----
    for sr in [44100.0, 48000, 96000] {
        let tag = "\(Int(sr / 1000))k"
        // 规律的底鼓串:120 BPM,每拍一个,8 秒。
        let longKick = PulseSignals.kicks(sr: sr, seconds: 8, bpm: 120, short: false)
        let shortKick = PulseSignals.kicks(sr: sr, seconds: 8, bpm: 120, short: true)
        for (name, signal) in [("长底鼓", longKick), ("短底鼓", shortKick)] {
            let entries = PulseSignals.detect(signal.samples, sr: sr)
            // 前两拍是热身:慢基线从静音那一档起步,头一下底鼓的尾巴拖得长。从第三拍(1.5 秒)起看稳态。
            let beats = signal.onsets.filter { $0 > 1.4 }
            var delays: [Double] = []
            var quietBeforeNext = true
            for (i, onset) in beats.enumerated() {
                if let first = entries.first(where: { $0.time >= onset - 0.005 && $0.time < onset + 0.2 && $0.response >= 0.5 }) {
                    delays.append(first.time - onset)
                }
                let next = i + 1 < beats.count ? beats[i + 1] : onset + 0.5
                let tail = entries.filter { $0.time >= next - 0.06 && $0.time < next - 0.01 }.map(\.response).max() ?? 0
                if tail > 0.2 { quietBeforeNext = false }
            }
            let rises = PulseSignals.risingEdges(entries.filter { $0.time > (beats.first ?? 0) - 0.02 }, threshold: 0.5)
            expectEqual(rises, beats.count, "脉冲检测(\(tag)): \(name)串每拍一个脉冲(\(rises) / \(beats.count))")
            let worst = delays.max() ?? .infinity
            expectEqual(delays.count == beats.count && worst <= 0.03, true,
                        "脉冲检测(\(tag)): \(name)串相位对——起音后 30 ms 内响应过半(最晚 \(Int((worst * 1000).rounded())) ms)")
            expectEqual(quietBeforeNext, true, "脉冲检测(\(tag)): \(name)串下一拍之前落回去")
            let follower = PulseSignals.follow(entries, fps: 60, seconds: 8)
            let peak = follower.filter { $0.time > 2 }.map(\.scale).max() ?? 1
            expectEqual(peak > 1 + intensity * strength * 0.9, true,
                        "脉冲检测(\(tag)): \(name)串的画面脉冲接近满格(\(String(format: "%.3f", peak)))")
        }
        // 持续的低音:起头那一下之后基本不动(响应停在 Lyricify 的 10% 地板)。
        let sustained = PulseSignals.detect(PulseSignals.sustainedBass(sr: sr, seconds: 7), sr: sr)
        let settled = sustained.filter { $0.time > 3 }.map(\.response)
        expectEqual((settled.max() ?? 1) <= 0.12, true,
                    "脉冲检测(\(tag)): 持续的低音只剩 10% 的地板(最大 \(String(format: "%.3f", settled.max() ?? 1)))")
        let sustainedScale = PulseSignals.follow(sustained, fps: 60, seconds: 7).filter { $0.time > 3 }.map(\.scale).max() ?? 2
        expectEqual(sustainedScale - 1 < 0.001, true, "脉冲检测(\(tag)): 持续的低音画面基本不动")
        let bassline = PulseSignals.detect(PulseSignals.bassLine(sr: sr, seconds: 7), sr: sr)
        let basslineScale = PulseSignals.follow(bassline, fps: 60, seconds: 7).filter { $0.time > 1.5 }.map(\.scale).max() ?? 2
        expectEqual(basslineScale - 1 < 0.005, true,
                    "脉冲检测(\(tag)): 慢慢换音的贝斯基本不动(\(String(format: "%.4f", basslineScale)))")
        // 只有人声:低频里没有东西。
        for f0 in [130.0, 220] {
            let voice = PulseSignals.detect(PulseSignals.vocal(sr: sr, seconds: 6, f0: f0), sr: sr)
            expectEqual((voice.map(\.response).max() ?? 1) < 0.05, true, "脉冲检测(\(tag)): 只有人声(基频 \(Int(f0)) Hz)不动")
        }
        // 静音:一份份照出,全是 0。
        let silence = PulseSignals.detect([Float](repeating: 0, count: Int(sr * 2)), sr: sr)
        expectEqual(silence.count > 200 && silence.allSatisfy { $0.response == 0 }, true, "脉冲检测(\(tag)): 静音是 0")
        expectEqual(PulseSignals.follow(silence, fps: 60, seconds: 2).allSatisfy { $0.scale == 1 }, true,
                    "脉冲检测(\(tag)): 静音时画面一直是 1")
        // 混在一起(短底鼓 + 贝斯 + 人声 + 粉噪):底鼓照样一拍一个。
        if sr < 90000 {
            let mixed = PulseSignals.mix([shortKick.samples, PulseSignals.bassLine(sr: sr, seconds: 8),
                                          PulseSignals.pinkNoise(sr: sr, seconds: 8, amplitude: 0.25),
                                          PulseSignals.vocal(sr: sr, seconds: 8, f0: 220, amplitude: 0.3)])
            let entries = PulseSignals.detect(mixed, sr: sr)
            let beats = shortKick.onsets.filter { $0 > 0.9 }
            let hits = beats.filter { onset in
                entries.contains { $0.time >= onset - 0.005 && $0.time < onset + 0.04 && $0.response >= 0.5 }
            }.count
            expectEqual(Double(hits) >= Double(beats.count) * 0.9, true,
                        "脉冲检测(\(tag)): 混进贝斯、人声、粉噪,底鼓照样 40 ms 内认出(\(hits) / \(beats.count))")
            // 画面不晚于声音约 45 ms:平滑后缩放升到这一拍起落一半的时刻,减去取结果时往后挪的提前量(结果已经到了的前提下)。
            let trace = PulseSignals.follow(entries, fps: 240, seconds: 8)
            var halves: [Double] = []
            for (i, onset) in beats.enumerated() where i + 1 < beats.count {
                let segment = trace.filter { $0.time >= onset - 0.02 && $0.time < beats[i + 1] - 0.02 }
                guard let trough = segment.first?.scale, let top = segment.map(\.scale).max(), top - trough > 0.02,
                      let half = segment.first(where: { $0.scale >= trough + (top - trough) / 2 }) else { continue }
                halves.append(half.time - onset)
            }
            halves.sort()
            let medianHalf = halves.isEmpty ? 1 : halves[halves.count / 2]
            expectEqual(medianHalf <= 0.048 && medianHalf - p.bassPulseLeadSeconds <= 0.045, true,
                        "脉冲检测(\(tag)): 混音里画面升到一半比底鼓晚 \(Int((medianHalf * 1000).rounded())) ms(≤ 48 ms;结果已经到了时扣掉 \(Int(p.bassPulseLeadSeconds * 1000)) ms 提前量)")
            // 只有粉噪:偶尔冒一点,画面基本不动(比底鼓的脉冲小一个数量级)。
            let pink = PulseSignals.detect(PulseSignals.pinkNoise(sr: sr, seconds: 8), sr: sr)
            let pinkScale = PulseSignals.follow(pink, fps: 60, seconds: 8).filter { $0.time > 1.5 }.map(\.scale).max() ?? 2
            expectEqual(pinkScale - 1 < intensity * strength * 0.16, true,
                        "脉冲检测(\(tag)): 只有粉噪基本不动(\(String(format: "%.4f", pinkScale)))")
        }
    }

    // ---- 检测器:分块方式、帧号接不上、坏值 ----
    do {
        let sr = 48000.0
        let kick = PulseSignals.kicks(sr: sr, seconds: 3, bpm: 120, short: false).samples
        let whole = PulseSignals.detect(kick, sr: sr, chunk: kick.count)
        let chunked = [1, 97, 512, 4096].map { PulseSignals.detect(kick, sr: sr, chunk: $0) }
        expectEqual(chunked.allSatisfy { $0 == whole }, true, "脉冲检测: 一次给多少采样都一样(1 / 97 / 512 / 4096 一块)")
        let d = BassPulseDetector(sampleRate: sr)!
        _ = d.process(Array(kick[0..<48000]), startFrame: 0)
        let afterGap = d.process(Array(kick[72000..<kick.count]), startFrame: 72000)
        let fresh = BassPulseDetector(sampleRate: sr)!.process(Array(kick[72000..<kick.count]), startFrame: 72000)
        expectEqual(afterGap, fresh, "脉冲检测: 帧号接不上(丢了采样)就从头来")
        var junk = kick
        for i in stride(from: 0, to: junk.count, by: 997) { junk[i] = .nan }
        junk[5000] = .infinity
        let robust = PulseSignals.detect(junk, sr: sr)
        expectEqual(robust.allSatisfy { $0.response.isFinite && (0...1).contains($0.response) }, true, "脉冲检测: NaN / 无穷采样不出界")
        let reports = d.process([Float](repeating: 0, count: 1000), startFrame: 0)
        expectEqual(zip(reports, reports.dropFirst()).allSatisfy { $0.frame < $1.frame }, true, "脉冲检测: 结果按帧号递增")
    }

    // ---- 时间线 ----
    do {
        let t = BassPulseTimeline(capacity: 16)
        t.append([.init(time: 1, response: 0.5), .init(time: 2, response: 2), .init(time: 1.5, response: 0.1),
                  .init(time: .nan, response: 1), .init(time: 3, response: -1)])
        expectEqual(t.entries(after: 0, through: 10).map(\.time), [1, 2, 3], "脉冲时间线: 只收往后走的、有限的")
        expectEqual(t.entries(after: 0, through: 10).map(\.response), [0.5, 1, 0], "脉冲时间线: 响应夹在 0…1")
        expectEqual([t.entries(after: 1, through: 2).map(\.time), t.entries(after: 3, through: 9).map(\.time),
                     t.entries(after: 2, through: 2).map(\.time)], [[2], [], []], "脉冲时间线: 取 (after, through] 那一段")
        t.append((4..<40).map { .init(time: Double($0), response: 0.2) })
        expectEqual([t.count, Int(t.entries(after: -1, through: 100).first?.time ?? 0)], [16, 24], "脉冲时间线: 超出容量丢最旧的")
        t.outputLatency = 9
        let clamped = t.outputLatency
        t.outputLatency = .nan
        expectEqual([clamped, t.outputLatency], [2, 0], "脉冲时间线: 输出延迟夹在 0…2 秒")
        t.removeAll()
        expectEqual(t.latest == nil, true, "脉冲时间线: 清空")
        let s = BassPulseHostClock.frameSeconds(4800, anchorFrame: 0, anchorHostTime: 0, fallbackSeconds: 10, sampleRate: 48000)
        expectEqual(abs(s - 10.1) < 1e-9, true, "脉冲时间线: 帧号按采样率折到秒(锚点 + 帧数差 / 采样率)")
        let now = BassPulseHostClock.now
        expectEqual(abs(BassPulseHostClock.seconds(mach_absolute_time()) - now) < 0.5, true, "脉冲时间线: 主机时间折秒跟现在对得上")
        expectEqual(BassPulseTimeline.defaultCapacity, 960, "脉冲时间线: 默认存 8 秒(调试状态的 recent 看最近 8 秒)")
    }

    // ---- 调试状态的 recent(`BassPulseRecentSummary`,只用于显示):按此刻过期、同一拍里冒两下只算一下、不齐不给拍速 ----
    do {
        typealias R = BassPulseRecentSummary
        /// 每 1/120 秒一份响应,从 100 秒起。
        func synth(_ seconds: Double, _ response: (Double) -> Double) -> [BassPulseTimeline.Entry] {
            (0..<Int((seconds * 120).rounded())).map { i in
                let t = Double(i) / 120
                return BassPulseTimeline.Entry(time: 100 + t, response: response(t))
            }
        }
        /// 起音那一下:从 height 线性落到 0,用 60 毫秒。
        func bump(_ t: Double, at onset: Double, height: Double) -> Double {
            let d = t - onset
            return d >= 0 && d < 0.06 ? height * (1 - d / 0.06) : 0
        }
        // 120 BPM 的底鼓,每拍后 0.19 秒贝斯又冒一下:旧的读法数成两下,读出 313 BPM 那种数。
        let doubled = synth(8) { t in
            let beat = (t / 0.5).rounded(.down) * 0.5
            return max(bump(t, at: beat, height: 1), bump(t, at: beat + 0.19, height: 0.7))
        }
        let a = R.make(doubled)
        expectEqual([a.entries, a.peaks], [960, 16], "recent: 同一拍里底鼓、贝斯各冒一下只算一下(8 秒 16 拍)")
        expectEqual(a.pulsesPerMinute.map { abs($0 - 120) < 0.5 } ?? false, true,
                    "recent: 拍速读 120,不是 313(读到 \(a.pulsesPerMinute.map { String(format: "%.1f", $0) } ?? "nil"))")
        expectEqual(a.medianInterval.map { abs($0 - 0.5) < 0.01 } ?? false, true, "recent: 间隔中位数 0.5 秒")
        // 每四拍漏一拍(那一下没到阈值):漏拍那一下是两倍间隔,占少数,拍速照样读 120。
        let missing = synth(8) { t in
            let index = (t / 0.5).rounded(.down)
            return bump(t, at: index * 0.5, height: Int(index) % 4 == 3 ? 0.4 : 1)
        }
        let b = R.make(missing)
        expectEqual(b.peaks, 12, "recent: 漏掉的那几拍不算")
        expectEqual(b.pulsesPerMinute.map { abs($0 - 120) < 0.5 } ?? false, true, "recent: 漏了几拍拍速还是 120")
        // 间隔乱的不给拍速。
        let onsets = [0.0, 0.35, 1.25, 1.85, 3.05, 3.5, 5.0, 5.7, 6.75]
        let irregular = synth(8) { t in onsets.map { bump(t, at: $0, height: 1) }.max() ?? 0 }
        let c = R.make(irregular)
        expectEqual(c.peaks, onsets.count, "recent: 乱的那串每一下都数到")
        expectEqual(c.pulsesPerMinute == nil && c.steadyShare < R.minimumSteadyShare, true, "recent: 间隔不齐不给拍速")
        let short = R.make(synth(1.6) { t in bump(t, at: (t / 0.5).rounded(.down) * 0.5, height: 1) })
        expectEqual(short.pulsesPerMinute == nil, true, "recent: 间隔不够 \(R.minimumIntervals) 个不给拍速")
        let empty = R.make([])
        expectEqual([empty.entries, empty.peaks], [0, 0], "recent: 没有响应时全空")
        expectEqual(empty.medianInterval == nil && empty.pulsesPerMinute == nil && empty.steadyShare == 0 && empty.mean == 0
                    && empty.max == 0, true, "recent: 没有响应时没有间隔、拍速和响应")
        // 按此刻过期:声音停了(时间线不再进新的),8 秒之后就空了。
        let timeline = BassPulseTimeline()
        timeline.append(doubled)
        // 时间线里是 100 ..< 108 秒;窗口取 (now − 8, now]。
        let live = R.make(timeline: timeline, now: 107.995)
        expectEqual([live.entries, live.peaks], [960, 16], "recent: 窗口按此刻截,刚停时还是最近 8 秒")
        let fading = R.make(timeline: timeline, now: 111.995)
        expectEqual([fading.entries, fading.peaks], [480, 8], "recent: 停了 4 秒只剩后一半")
        let gone = R.make(timeline: timeline, now: 108 + R.window + 0.01)
        expectEqual([gone.entries, gone.peaks], [0, 0], "recent: 停了 8 秒以后空了,不再挂着停之前的数")
        expectEqual(gone.pulsesPerMinute == nil && gone.max == 0, true, "recent: 空了就没有拍速、没有响应")
    }

    // ---- 画面那一侧:跟帧率无关、平滑回落 ----
    do {
        let beat = StageBackdropSyntheticBeat(bpm: 120, strength: 1, origin: 0.2)
        // 整段 6 秒的格点(`entries(after:through:)` 一次最多回看 1 秒,这里直接按格点取)。
        let entries = (1...720).map { k in BassPulseTimeline.Entry(time: Double(k) / 120, response: beat.response(at: Double(k) / 120)) }
        func trace(fps: Double, gateOff: Double = .infinity) -> [Double: Double] {
            var f = StageBackdropPulseFollower(parameters: p)
            var out: [Double: Double] = [:]
            var frame = 0
            while Double(frame) / fps <= 6 {
                let t = Double(frame) / fps
                f.advance(to: t, entries: entries.filter { $0.time > f.cursor && $0.time <= t }, gate: t < gateOff)
                // 每 1/30 秒记一个点(三种帧率都落在这些时刻上)。
                let tick = (t * 30).rounded()
                if abs(t * 30 - tick) < 1e-6 { out[tick] = f.scale(intensity: intensity, strength: strength) }
                frame += 1
            }
            return out
        }
        let a = trace(fps: 30), b = trace(fps: 60), c = trace(fps: 120), d = trace(fps: 150)
        let worst = a.keys.map { k in max(abs(a[k]! - (b[k] ?? 9)), abs(a[k]! - (c[k] ?? 9)), abs(a[k]! - (d[k] ?? 9))) }.max() ?? 9
        expectEqual(worst < 1e-9, true, "脉冲平滑: 30 / 60 / 120 / 150 fps 下同一时刻的缩放一样(最大差 \(worst))")
        let peak = a.values.max() ?? 1
        expectEqual(abs(peak - (1 + intensity * strength)) < intensity * strength * 0.03, true,
                    "脉冲平滑: 满力度的一拍到满格 1 + 强度 × 倍数(\(String(format: "%.4f", peak)))")
        let beatsTrough = a.filter { $0.key / 30 > 2 }.values.min() ?? 0
        expectEqual(beatsTrough < 1 + intensity * strength * 0.35, true,
                    "脉冲平滑: 120 BPM 两拍之间落下去大半(最低 \(String(format: "%.4f", beatsTrough)))")
        // 关掉(暂停 / 减弱动态效果 / 看不见)之后平滑回到 1,不跳。
        let off = trace(fps: 60, gateOff: 3.0)
        let after = off.filter { $0.key / 30 >= 3 }.sorted { $0.key < $1.key }.map(\.value)
        let steps = zip(after, after.dropFirst()).map { $1 - $0 }
        expectEqual(steps.allSatisfy { $0 <= 1e-12 }, true, "脉冲平滑: 关掉之后只往下走")
        expectEqual((steps.map { -$0 }.max() ?? 1) < intensity * strength * 0.2, true,
                    "脉冲平滑: 回落一帧(1/30 秒)不超过满格的两成(没有跳变)")
        let back = off.filter { $0.key / 30 >= 3 }.sorted { $0.key < $1.key }
            .first { $0.value - 1 < StageBackdropPulseFollower.settledScaleDelta }?.key ?? 999
        expectEqual(back / 30 - 3 < 2.5, true, "脉冲平滑: 关掉之后 2.5 秒内回到 1(\(String(format: "%.2f", back / 30 - 3)) 秒)")
        expectEqual(off.filter { $0.key / 30 >= 5.5 }.values.allSatisfy { $0 == 1 }, true, "脉冲平滑: 停稳后正好是 1")

        var f = StageBackdropPulseFollower(parameters: p)
        f.advance(to: 1.0, entries: beat.entries(after: -1, through: 1.0), gate: true)
        let before = f
        f.advance(to: 0.5, entries: [], gate: true)
        expectEqual(f, before, "脉冲平滑: 时刻往回走不往回推")
        f.advance(to: 1.2, entries: [.init(time: 0.8, response: 1)], gate: true)
        expectEqual(f.targets == before.targets || f.targets.max()! <= before.targets.max()!, true, "脉冲平滑: 晚到 0.25 秒以上的结果不要")
        var hidden = StageBackdropPulseFollower(parameters: p)
        hidden.advance(to: 1.0, entries: beat.entries(after: -1, through: 1.0), gate: true)
        hidden.advance(to: 6.0, entries: [], gate: true)
        expectEqual(hidden.scale(intensity: intensity, strength: strength) - 1 < 1e-4, true,
                    "脉冲平滑: 窗口藏了几秒再出来,画面已经回到 1(不跳回藏起来那一刻)")
        var gated = StageBackdropPulseFollower(parameters: p)
        gated.advance(to: 2, entries: beat.entries(after: -1, through: 2), gate: false)
        gated.advance(to: 2.05, entries: beat.entries(after: gated.cursor, through: 2.05), gate: true)
        expectEqual(gated.potentialValue < 0.05, true, "脉冲平滑: 关着时读过的结果打开后不补上")
        expectEqual([gated.hasRecentInput(at: 2.05), StageBackdropPulseFollower().hasRecentInput(at: 1)], [false, false],
                    "脉冲平滑: 「最近有声」只认开着时进来的")
        var fresh = StageBackdropPulseFollower(parameters: p)
        fresh.advance(to: 0.21, entries: beat.entries(after: -1, through: 0.21), gate: true)
        expectEqual([fresh.isSettled(intensity: intensity, strength: strength), fresh.hasRecentInput(at: 0.21)], [false, true],
                    "脉冲平滑: 刚进来一拍(当前值还没追上目标)不算停稳")
        expectEqual([StageBackdropPulseFollower.scale(value: .nan, intensity: 0.33, strength: 1),
                     StageBackdropPulseFollower.scale(value: 2, intensity: 0.33, strength: 1),
                     StageBackdropPulseFollower.scale(value: 1, intensity: -1, strength: 1)], [1, 1.33, 1],
                    "脉冲平滑: 缩放夹住坏值")
        expectEqual([abs(StageBackdropPulseFollower.lyricifyReleaseSeconds - 0.825) < 0.001,
                     abs(StageBackdropPulseFollower.lyricifyAttackSeconds - 0.024) < 0.001,
                     abs(StageBackdropPulseFollower.lyricifySecondLaneRatio - 2.01) < 0.01], [true, true, true],
                    "脉冲平滑: Lyricify 的每帧常数(0.98 / 0.99 / 50%)按 60 fps 折成 0.825 / 1.66 / 0.024 秒")
        expectEqual([abs(p.bassPulseReleaseSeconds - StageBackdropPulseFollower.lyricifyReleaseSeconds / 2) < 0.001,
                     abs(p.bassPulseAttackSeconds - StageBackdropPulseFollower.lyricifyAttackSeconds / 2) < 0.001], [true, true],
                    "脉冲平滑: 默认按 120 fps 折(两拍之间落得下去)")
    }

    // ---- 合成节拍:形状跟检测器量出来的一致 ----
    do {
        let beat = StageBackdropSyntheticBeat(bpm: 100, strength: 0.8, origin: 1)
        expectEqual([abs(beat.period - 0.6) < 1e-12, beat.response(at: 1) == 0, abs(beat.response(at: 1.01) - 0.4) < 1e-9,
                     abs(beat.response(at: 1.05) - 0.8) < 1e-9, beat.response(at: 1.2) < 0.02,
                     abs(beat.response(at: 1.6) - beat.response(at: 1)) < 1e-9], [true, true, true, true, true, true],
                    "合成节拍: 每拍 20 ms 爬到力度、顶到 80 ms、之后按 25 ms 落,周期 60 / BPM")
        let grid = beat.entries(after: 0.5, through: 1.5)
        expectEqual(grid.count == 120 && grid.allSatisfy { abs($0.time * 120 - ($0.time * 120).rounded()) < 1e-6 }
                    && grid.first!.time > 0.5, true, "合成节拍: 按 1/120 秒格点出结果")
        expectEqual(beat.entries(after: -.infinity, through: 100).count, 120, "合成节拍: 最多回看 1 秒")
        expectEqual([StageBackdropSyntheticBeat(bpm: 1000, strength: 3).bpm, StageBackdropSyntheticBeat(bpm: 1000, strength: 3).strength,
                     StageBackdropSyntheticBeat(bpm: .nan, strength: .nan).bpm], [240, 1, 120], "合成节拍: BPM 夹在 30…240、力度 0…1")
        // 对照:短底鼓混在贝斯、人声、粉噪里过检测器的平均一拍。
        let sr = 48000.0
        let kick = PulseSignals.kicks(sr: sr, seconds: 8, bpm: 100, short: true)
        let mixed = PulseSignals.mix([kick.samples, PulseSignals.bassLine(sr: sr, seconds: 8),
                                      PulseSignals.pinkNoise(sr: sr, seconds: 8, amplitude: 0.25),
                                      PulseSignals.vocal(sr: sr, seconds: 8, f0: 220, amplitude: 0.3)])
        let entries = PulseSignals.detect(mixed, sr: sr)
        func profile(_ at: (Double) -> Double) -> (peak: Double, fall: Double) {
            let samples = stride(from: 0.0, to: 0.5, by: 1.0 / 240).map { ($0, at($0)) }
            let top = samples.max { $0.1 < $1.1 }!
            let fall = samples.first { $0.0 > top.0 && $0.1 < top.1 * 0.3 }?.0 ?? 0.5
            return (top.0, fall)
        }
        let measured = profile { dt in
            let values = kick.onsets.filter { $0 > 2 }.map { onset in entries.last { $0.time <= onset + dt }?.response ?? 0 }
            return values.reduce(0, +) / Double(max(1, values.count))
        }
        let synthetic = profile { StageBackdropSyntheticBeat(bpm: 100, strength: 1).response(at: $0) }
        expectEqual(abs(measured.peak - synthetic.peak) < 0.03 && abs(measured.fall - synthetic.fall) < 0.03, true,
                    "合成节拍: 跟混音里的底鼓过检测器的一拍同一个形状(峰 \(Int(measured.peak * 1000)) / \(Int(synthetic.peak * 1000)) ms,落到三成 \(Int(measured.fall * 1000)) / \(Int(synthetic.fall * 1000)) ms)")
    }

    // ---- 几何与 uniform:缩放乘进三份模型矩阵,以视图中心为原点,底图不跟 ----
    do {
        let s = StageBackdropGeometry.pulse(1.2)
        expectEqual([s.apply(SIMD2(0, 0)), s.apply(SIMD2(1, -0.5))], [SIMD2(0, 0), SIMD2(1.2, -0.6)], "脉冲几何: 以视图中心为原点等比放大")
        expectEqual([StageBackdropGeometry.pulse(0.5), StageBackdropGeometry.pulse(5), StageBackdropGeometry.pulse(.nan)],
                    [.identity, .scale(2, 2), .identity], "脉冲几何: 夹在 1…2(不缩小、不露底图)")
        let t = 37.5
        for i in 0..<3 {
            let plain = StageBackdropGeometry.modelTransform(model: i, time: t, parameters: p)
            expectEqual(StageBackdropGeometry.modelTransform(model: i, time: t, parameters: p, pulseScale: 1), plain,
                        "脉冲几何: 缩放 1 时第 \(i) 份不变")
            let pulsed = StageBackdropGeometry.modelTransform(model: i, time: t, parameters: p, pulseScale: 1.25)
            let q = SIMD2(0.3, -0.7)
            let d = pulsed.apply(q) - plain.apply(q) * 1.25
            expectEqual(abs(d.x) < 1e-12 && abs(d.y) < 1e-12, true, "脉冲几何: 第 \(i) 份整体放大 1.25 倍(含公转)")
        }
        let layout = StageBackdropLayout.make(viewSize: CGSize(width: 1020, height: 680), backingScale: 2, parameters: p)
        let base = StageBackdropUniforms.make(layout: layout, parameters: p, time: t, transitionMix: 1, schemeMix: 1)
        let same = StageBackdropUniforms.make(layout: layout, parameters: p, time: t, transitionMix: 1, schemeMix: 1, pulseScale: 1, pulseLevel: 0)
        expectEqual(base.bytes, same.bytes, "脉冲 uniform: 不跳时字节一模一样")
        let pulsed = StageBackdropUniforms.make(layout: layout, parameters: p, time: t, transitionMix: 1, schemeMix: 1, pulseScale: 1.2)
        let expected = (0..<3).map { StageBackdropGeometry.modelTransform(model: $0, time: t, parameters: p, pulseScale: 1.2) }
        expectEqual(zip(pulsed.models, expected).allSatisfy { $0.mtx == $1.matrix }
                    && zip(pulsed.inverseModels, expected).allSatisfy { $0 == ($1.inverse ?? .identity).matrix }, true,
                    "脉冲 uniform: 三份模型矩阵和逆矩阵都乘上缩放")
        expectEqual([pulsed.viewMatrix == base.viewMatrix, pulsed.inverseViewMatrix == base.inverseViewMatrix,
                     pulsed.saturation == base.saturation, pulsed.blackScrimAlpha == base.blackScrimAlpha], [true, true, true, true],
                    "脉冲 uniform: 视图矩阵、调色不动(底图不跟着放大,默认不提亮)")
        var bright = p
        bright.bassPulseBrightness = 0.2
        let lifted = StageBackdropUniforms.make(layout: layout, parameters: bright, time: t, transitionMix: 1, schemeMix: 1,
                                                pulseScale: 1.2, pulseLevel: 1)
        expectEqual(abs(Double(lifted.blackScrimAlpha) - p.blackScrimAlpha * 0.8) < 1e-6, true, "脉冲 uniform: 开了联动提亮时压黑按脉冲减轻")
        // 单位空间里一点:不跳时在第 1 份外面,放大后落进去。
        let edge = StageBackdropGeometry.modelTransform(model: 1, time: t, parameters: p).apply(SIMD2(1.05, 0))
        expectEqual([StageBackdropGeometry.topLayer(atUnit: edge * 1.0, time: t, parameters: p).model != 1,
                     StageBackdropGeometry.topLayer(atUnit: edge, time: t, parameters: p, pulseScale: 1.2).model == 1], [true, true],
                    "脉冲几何: 叠层判定跟着缩放走(CPU 镜像)")
    }

    // ---- 参数与调参文件 ----
    do {
        expectEqual([p.bassPulseIntensity, p.bassPulseFramesPerSecond], [0.33, 60], "脉冲参数: 满格 0.33(Lyricify 的 ImagePulseIntensity)、有脉冲时 60 fps")
        expectEqual(p.framesPerSecond, 30, "脉冲参数: 没有脉冲时照旧 30 fps")
        let o = StageBackdropOverrides(data: Data(#"{"bassPulseScale": 1, "bassPulseReleaseSeconds": 0.825}"#.utf8))
        expectEqual([o?.unknownKeys == [], o?.applied(to: .macOS)?.bassPulseScale == 1, o?.applied(to: .macOS)?.bassPulseReleaseSeconds == 0.825],
                    [true, true, true], "脉冲参数: 调参文件能改倍数和回落时间")
        var wild = StageBackdropParameters()
        wild.bassPulseScale = 99
        wild.bassPulseIntensity = .nan
        wild.bassPulseFramesPerSecond = 0
        wild.bassPulseLeadSeconds = 3
        wild.bassPulseBrightness = 2
        let s = wild.sanitized()
        expectEqual([s.bassPulseScale, s.bassPulseIntensity, s.bassPulseFramesPerSecond, s.bassPulseLeadSeconds, s.bassPulseBrightness],
                    [10, p.bassPulseIntensity, 1, 0.25, 0.5], "脉冲参数: 夹到安全范围")
    }

    // ---- 调试深链 ----
    do {
        func link(_ string: String) -> LyrimuseDeepLink? {
            URL(string: string).flatMap { LyrimuseDeepLink(url: $0, scheme: "lyrimuse") }
        }
        expectEqual([link("lyrimuse://debug/backdrop-pulse?bpm=100&strength=0.5"), link("lyrimuse://debug/backdrop-pulse"),
                     link("lyrimuse://debug/backdrop-pulse?live=1"), link("lyrimuse://debug/backdrop-pulse?off=1")],
                    [.debug(.backdropPulse(bpm: 100, strength: 0.5)), .debug(.backdropPulse(bpm: 120, strength: 1)),
                     .debug(.backdropPulseLive), .debug(.backdropPulseOff)],
                    "调试深链: backdrop-pulse 注入合成节拍(不给按 120 BPM / 力度 1)、live=1 读真实音频、off=1 交还")
        expectEqual([link("lyrimuse://debug/backdrop-pulse?bpm=10"), link("lyrimuse://debug/backdrop-pulse?bpm=300"),
                     link("lyrimuse://debug/backdrop-pulse?strength=2"), link("lyrimuse://debug/backdrop-pulse?bpm=abc")],
                    [nil, nil, nil, nil], "调试深链: BPM 30…240、力度 0…1 之外整条不认")
        let all: [LyrimuseDeepLink] = [.debug(.backdropPulse(bpm: 87.5, strength: 0.25)), .debug(.backdropPulseLive), .debug(.backdropPulseOff)]
        expectEqual(all.map { $0.url(scheme: "lyrimuse").flatMap { LyrimuseDeepLink(url: $0, scheme: "lyrimuse") } }, all.map { $0 },
                    "调试深链: backdrop-pulse 往返不变")
    }

    // ---- 接线(源码契约):共用一条 tap、只在该要的时候要、设置与登记、不写盘 ----
    do {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func read(_ rel: String) -> String { (try? String(contentsOf: sources.appendingPathComponent(rel), encoding: .utf8)) ?? "" }
        let meter = read("lyrimuse/UI/RealAudioMeter.swift")
        let view = read("lyrimuse/LyricsStage/Backdrop/StageBackdropView.swift")
        let controller = read("lyrimuse/LyricsStage/StageLyricsWindowController.swift")
        let preview = read("lyrimuse/LyricsStage/LyricsWindowStagePreview.swift")
        let windowSettings = read("lyrimuse/UI/LyricsWindowSettings.swift")
        let appSettings = read("lyrimuse/Settings/AppSettings.swift")
        let tap = read("LyrimuseCore/Local/ProcessAudioTap.swift")
        let detector = read("LyrimuseCore/Util/BassPulseDetector.swift")
        let pulse = read("LyrimuseCore/LyricsStage/Backdrop/StageBackdropPulse.swift")
        expectEqual([meter, view, controller, preview, windowSettings, appSettings, tap, detector, pulse].contains { $0.isEmpty }, false,
                    "随音乐律动(契约): 读到源码")
        // 共用一条 tap。
        expectEqual(sourceCount(meter, "ProcessAudioTap(processObjects: targets"), 1, "随音乐律动(契约): 音浪和背景共用 RealAudioMeter 那一条 tap")
        expectEqual([sourceHas(meter, "let levelsWanted = follows && Self.isSupported && !listeners.isEmpty"),
                     sourceHas(meter, "let pulseWanted = Self.isSupported && !pulseListeners.isEmpty"),
                     sourceHas(meter, "engine.setDemand(levels: levelsWanted, pulse: pulseWanted)"),
                     sourceHas(meter, "let wanted = levelsWanted || pulseWanted")], [true, true, true, true],
                    "随音乐律动(契约): 两类消费者各自登记,有一类要就开 tap")
        expectEqual([sourceHas(meter, "private static let pulseInterval: Double = 1.0 / 120"),
                     sourceHas(meter, "private var analysisInterval: Double { demand.pulse ? Self.pulseInterval : Self.levelsInterval }"),
                     sourceHas(meter, "if demand.pulse { analyzePulse(tap) }"), sourceHas(meter, "if demand.levels {")],
                    [true, true, true, true], "随音乐律动(契约): 有背景在要时按结果的节奏每秒读 120 次,电平和脉冲各在有人要时才算")
        expectEqual([sourceHas(meter, "$lyricsWindowBackgroundFollowsMusic .removeDuplicates().dropFirst()"),
                     sourceHas(sourceBody("pulseSettingSubscription = AppSettings.shared.$lyricsWindowBackgroundFollowsMusic", in: meter),
                               "if on { self.engine.primeAuthorization() }")], [true, true],
                    "随音乐律动(契约): 只在开关拨开的那一下要授权,启动时不弹")
        expectEqual(sourceHas(sourceBody("private func analyzePulse(_ tap: ProcessAudioTap)", in: meter),
                              "let hostTimed = chunk.anchorHostTime != 0 && abs(arrival - stated) < 0.5"), true,
                    "随音乐律动(契约): 结果按采样的主机时刻打时间戳(mHostTime 不可信时按到达时刻往回推)")
        expectEqual([sourceHas(tap, "ring.write(data.assumingMemoryBound(to: Float.self), frames: frames, stride: channels, hostTime:"),
                     sourceHas(tap, "let ring = SampleRing(capacity: SampleRing.tapCapacity)")], [true, true],
                    "随音乐律动(契约): tap 把每块的主机时刻交给采样环,环够大(慢读几百毫秒也不丢)")
        // 背景只在看得见、在播、动态背景开着、没开减弱动态效果时要真实音频。
        expectEqual([sourceHas(view, "guard effective.bassPulseScale > 0, isAnimating, !reduceMotion, window != nil, !isHiddenOrHasHiddenAncestor else { return false }"),
                     sourceHas(view, "case .liveAudio: return canAnimate || pulseOverride == .liveAudio"),
                     sourceHas(view, "let wants = effectivePulseMode == .liveAudio && pulseGateOpen"),
                     sourceHas(view, "RealAudioMeter.shared.setPulseListening(self, wants)")], [true, true, true, true],
                    "随音乐律动(契约): 背景只在看得见、在播、动态背景开着、没开减弱动态效果时登记")
        expectEqual([sourceHas(view, "pulsing ? max(effective.framesPerSecond, effective.bassPulseFramesPerSecond) : effective.framesPerSecond"),
                     sourceHas(view, "minimumInterval: 1 / currentFramesPerSecond"),
                     sourceHas(view, "|| !pulseSettled"),
                     sourceHas(view, "lookup = displayTime - meter.pulseOutputLatency + effective.bassPulseLeadSeconds"),
                     sourceHas(sourceBody("private func render(at now: CFTimeInterval)", in: view), "pulseScale: pulseScale, pulseLevel: pulseLevel"),
                     sourceHas(sourceBody("func snapshot() -> CGImage?", in: view), "updatePulse(at: now)")],
                    [true, true, true, true, true, true],
                    "随音乐律动(契约): 有脉冲时 60 fps、暂停后把回落画完、按显示时刻 − 输出延迟取结果、截图带上此刻的脉冲")
        expectEqual(sourceHas(view, "BassPulseRecentSummary.make(timeline: meter.pulseTimeline, now: CACurrentMediaTime())"), true,
                    "随音乐律动(契约): 调试状态的 recent 按此刻截,声音停了会过期")
        expectEqual([sourceHas(controller, "followsMusic: s.lyricsWindowBackgroundFollowsMusic"),
                     sourceHas(controller, "s.$lyricsWindowBackgroundFollowsMusic.map { _ in () }.eraseToAnyPublisher(),"),
                     sourceHas(controller, "window.backdrop.pulseMode = style.pulses && isLyricsWindow && RealAudioMeter.isSupported ? .liveAudio : .off"),
                     sourceHas(controller, "\"backdropPulse\": window.backdrop.pulseDebugState")], [true, true, true, true],
                    "随音乐律动(契约): 只有真歌词窗口读真实音频,开关一变当场套上,debug/state 有脉冲那一段")
        expectEqual(sourceHas(preview, "backdrop.pulseMode = backdropStyle.pulses ? .synthetic(bpm: StageBackdropSyntheticBeat.previewBPM, strength: StageBackdropSyntheticBeat.previewStrength) : .off"),
                    true, "随音乐律动(契约): 设置页预览放合成节拍,不读真实音频")
        let background = sourceBody("@ViewBuilder private var backgroundRows: some View", in: windowSettings)
        let rows = sourceBody("struct LyricsWindowPulseRows: View", in: windowSettings)
        expectEqual([sourceHas(sourceBody("if settings.lyricsWindowDynamicBackground {", in: background), "LyricsWindowPulseRows()"),
                     sourceHas(rows, "if RealAudioMeter.isSupported {"),
                     sourceHas(rows, "Toggle(\"\", isOn: $settings.lyricsWindowBackgroundFollowsMusic)"),
                     sourceHas(rows, "case .denied, .notDetermined: return true"),
                     sourceHas(rows, "Button(permission.actionTitle) { permission.handleAction() }")], [true, true, true, true, true],
                    "随音乐律动(契约): 开关只在动态背景开着、系统支持时出现;没授权时下面一行提示 + 按钮,用系统录音权限那一份状态和动作")
        expectEqual([sourceHas(appSettings, "static let defaultLyricsWindowBackgroundFollowsMusic = false"),
                     sourceHas(appSettings, "lyricsWindowBackgroundFollowsMusic = (defaults.object(forKey: Keys.lyricsWindowBackgroundFollowsMusic) as? Bool) ?? Self.defaultLyricsWindowBackgroundFollowsMusic"),
                     sourceHas(read("lyrimuse/Settings/ConfigPortability.swift"), "\"np:lyricsWindowBackgroundFollowsMusic\","),
                     sourceHas(read("lyrimuse/Settings/AppSettings+Telemetry.swift"), "(\"lyricsWindowBackgroundFollowsMusic\", lyricsWindowBackgroundFollowsMusic),"),
                     sourceHas(sourceBody("static func restore()", in: windowSettings), "s.lyricsWindowBackgroundFollowsMusic = AppSettings.defaultLyricsWindowBackgroundFollowsMusic")],
                    [true, true, true, true, true],
                    "随音乐律动(契约): 默认关;不随配置搬家(授权是每台机器的);进遥测「改过的设置」;恢复默认时关掉")
        expectEqual([sourceHas(read("lyrimuse/Settings/DebugDeepLinks.swift"), "StageLyricsWindowController.shared.debugPulseOverride = .synthetic(bpm: bpm, strength: strength)"),
                     sourceHas(sourceBody("private static func restore()", in: read("lyrimuse/Settings/DebugDeepLinks.swift")),
                               "StageLyricsWindowController.shared.debugPulseOverride = nil")], [true, true],
                    "随音乐律动(契约): 调试深链注入合成节拍,debug/restore 交还给设置")
        let reason = read("lyrimuse/Settings/SystemAudioRecordingPermission.swift")
        expectEqual([sourceHas(reason, "以及歌词窗口背景「随音乐律动」"),
                     sourceHas(read("../build.sh"), "make the notch audio wave and the lyrics window background move with the music"),
                     sourceHas(read("../Localization/generate-strings.py"), "让歌词窗口背景随音乐律动")], [true, true, true],
                    "随音乐律动(契约): 「系统录音权限」那一行的用途说明、Info.plist 的用途说明都写上这一项")
        // 隐私:采样只在内存里。检测器和画面那一侧不碰磁盘、不打日志;meter 只记状态变化,不记采样。
        let leaks = ["write(to:", "FileManager", "AVAudioFile", "ExtAudioFile", "AudioFileCreate", "FileHandle", "FileIO.", "Data(bytes"]
        expectEqual(leaks.filter { detector.contains($0) || pulse.contains($0) || meter.contains($0) || tap.contains($0) }, [],
                    "随音乐律动(契约): 采到的采样不写盘")
        expectEqual(["Logger(", "os_log", "print("].filter { detector.contains($0) || pulse.contains($0) }, [],
                    "随音乐律动(契约): 检测器和平滑器不打日志")
    }

    backdropPulseGPUChecks()
}

// MARK: - 合成信号(tap 单位:左 + 右;全是程序生成的)

enum PulseSignals {
    struct LCG {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53) * 2 - 1
        }
    }

    /// 底鼓串:正弦扫频(长:150 → 50 Hz、120 ms 衰减,像 808;短:125 → 55 Hz、60 ms 衰减,带 4 ms 的击打声)。
    static func kicks(sr: Double, seconds: Double, bpm: Double, short: Bool, amplitude: Double = 0.9,
                      first: Double = 0.5) -> (samples: [Float], onsets: [Double]) {
        let n = Int(sr * seconds)
        var out = [Float](repeating: 0, count: n)
        var onsets: [Double] = []
        var rng = LCG(state: 99)
        var t0 = first
        while t0 < seconds - 0.05 {
            onsets.append(t0)
            let start = Int((t0 * sr).rounded())
            var phase = 0.0
            for i in 0..<Int((short ? 0.3 : 0.45) * sr) where start + i < n {
                let t = Double(i) / sr
                let f = short ? 55 + 70 * exp(-t / 0.02) : 50 + 100 * exp(-t / 0.03)
                phase += 2 * Double.pi * f / sr
                let attack = short ? 0.001 : 0.002
                let env = (t < attack ? t / attack : 1) * exp(-t / (short ? 0.06 : 0.12))
                let click = short && t < 0.004 ? 0.25 * exp(-t / 0.001) * rng.next() : 0
                out[start + i] += Float(amplitude * (env * sin(phase) + click))
            }
            t0 += 60 / bpm
        }
        return (out, onsets)
    }

    /// 持续的低音:55 Hz + 110 Hz,开头 50 ms 淡入,之后一直不变。
    static func sustainedBass(sr: Double, seconds: Double, amplitude: Double = 0.8) -> [Float] {
        (0..<Int(sr * seconds)).map { i in
            let t = Double(i) / sr
            return Float(min(1, t / 0.05) * amplitude * (0.67 * sin(2 * .pi * 55 * t) + 0.33 * sin(2 * .pi * 110 * t)))
        }
    }

    /// 贝斯:每秒换一个音(55 / 73 / 82 / 62 Hz),15 ms 起音。
    static func bassLine(sr: Double, seconds: Double, amplitude: Double = 0.35) -> [Float] {
        let notes = [55.0, 73.4, 82.4, 61.7]
        var phase = 0.0
        return (0..<Int(sr * seconds)).map { i in
            let t = Double(i) / sr
            let local = t - t.rounded(.down)
            let env = min(1, local / 0.015) * (0.7 + 0.3 * exp(-local / 0.3))
            phase += 2 * .pi * notes[Int(t) % notes.count] / sr
            return Float(amplitude * env * (sin(phase) + 0.3 * sin(2 * phase)))
        }
    }

    /// 人声:基频带 5 Hz 颤音,15 次谐波按三个共振峰加权,每秒 4 个音节的起伏。
    static func vocal(sr: Double, seconds: Double, f0: Double, amplitude: Double = 0.5) -> [Float] {
        var phases = [Double](repeating: 0, count: 16)
        return (0..<Int(sr * seconds)).map { i in
            let t = Double(i) / sr
            let f = f0 * (1 + 0.02 * sin(2 * .pi * 5 * t))
            var v = 0.0
            for h in 1...15 {
                let fh = f * Double(h)
                phases[h] += 2 * .pi * fh / sr
                let formant = exp(-pow((fh - 700) / 250, 2)) + 0.7 * exp(-pow((fh - 1200) / 300, 2)) + 0.4 * exp(-pow((fh - 2600) / 400, 2))
                v += (0.15 / Double(h) + formant) * sin(phases[h])
            }
            return Float(amplitude * 0.3 * (0.25 + 0.75 * (0.5 - 0.5 * cos(2 * .pi * 4 * t))) * v)
        }
    }

    /// 粉噪(Paul Kellet 的滤波法,固定种子)。
    static func pinkNoise(sr: Double, seconds: Double, amplitude: Double = 0.6, seed: UInt64 = 7) -> [Float] {
        var rng = LCG(state: seed)
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, b3 = 0.0, b4 = 0.0, b5 = 0.0, b6 = 0.0
        return (0..<Int(sr * seconds)).map { _ in
            let white = rng.next()
            b0 = 0.99886 * b0 + white * 0.0555179
            b1 = 0.99332 * b1 + white * 0.0750759
            b2 = 0.96900 * b2 + white * 0.1538520
            b3 = 0.86650 * b3 + white * 0.3104856
            b4 = 0.55000 * b4 + white * 0.5329522
            b5 = -0.7616 * b5 - white * 0.0168980
            let pink = b0 + b1 + b2 + b3 + b4 + b5 + b6 + white * 0.5362
            b6 = white * 0.115926
            return Float(amplitude * pink * 0.11)
        }
    }

    static func mix(_ parts: [[Float]]) -> [Float] {
        let n = parts.map(\.count).min() ?? 0
        return (0..<n).map { i in parts.reduce(Float(0)) { $0 + $1[i] } }
    }

    /// 按 `chunk` 个一块喂检测器,结果的时刻 = 帧号 / 采样率。
    static func detect(_ samples: [Float], sr: Double, chunk: Int = 512) -> [BassPulseTimeline.Entry] {
        guard let d = BassPulseDetector(sampleRate: sr) else { return [] }
        var out: [BassPulseTimeline.Entry] = []
        var i = 0
        while i < samples.count {
            let end = min(samples.count, i + max(1, chunk))
            out += d.process(Array(samples[i..<end]), startFrame: Int64(i)).map { .init(time: Double($0.frame) / sr, response: $0.response) }
            i = end
        }
        return out
    }

    /// 按 `fps` 推平滑器(默认参数),每帧记缩放。
    static func follow(_ entries: [BassPulseTimeline.Entry], fps: Double, seconds: Double,
                       parameters p: StageBackdropParameters = .macOS) -> [(time: Double, scale: Double)] {
        var f = StageBackdropPulseFollower(parameters: p)
        let timeline = BassPulseTimeline(capacity: 1_000_000)
        timeline.append(entries)
        var out: [(time: Double, scale: Double)] = []
        var frame = 0
        while Double(frame) / fps <= seconds {
            let t = Double(frame) / fps
            f.advance(to: t, entries: timeline.entries(after: f.cursor, through: t), gate: true)
            out.append((t, f.scale(intensity: p.bassPulseIntensity, strength: p.bassPulseScale)))
            frame += 1
        }
        return out
    }

    /// 响应从下往上穿过 `threshold` 的次数(穿过之后要落回门槛的一半以下才算下一次)。
    static func risingEdges(_ entries: [BassPulseTimeline.Entry], threshold: Double) -> Int {
        var count = 0, armed = true
        for e in entries {
            if armed, e.response >= threshold {
                count += 1
                armed = false
            } else if !armed, e.response < threshold * 0.5 {
                armed = true
            }
        }
        return count
    }
}

// MARK: - GPU

private func backdropPulseGPUChecks() {
    guard let device = MTLCreateSystemDefaultDevice(), let encoder = try? StageBackdropEncoder(device: device) else {
        print("backdrop-pulse: 没有 Metal 设备,跳过 GPU 部分")
        return
    }
    let p = StageBackdropParameters.macOS
    // ---- 旋转 pass:放大后的三份副本逐纹素对照 CPU 镜像 ----
    do {
        let side = 64
        let size = CGSize(width: 900, height: 560)
        let time = 47.3, pulse = 1.25
        let layout = StageBackdropLayout.make(viewSize: size, backingScale: 1, parameters: p)
        let uniforms = StageBackdropUniforms.make(layout: layout, parameters: p, time: time, transitionMix: 1, schemeMix: 1,
                                                  pulseScale: pulse)
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let o = (y * side + x) * 4
                rgba[o] = UInt8((Double(x) / Double(side - 1) * 255).rounded())
                rgba[o + 1] = UInt8((Double(y) / Double(side - 1) * 255).rounded())
                rgba[o + 2] = 128
                rgba[o + 3] = 255
            }
        }
        var checked = 0
        var worst = 0.0
        if let texture = try? encoder.makeArtworkTexture(StageBackdropArtwork(side: side, rgba: rgba)),
           let offscreen = try? encoder.makeOffscreen(width: layout.offscreenWidth, height: layout.offscreenHeight),
           let commandBuffer = encoder.commandQueue.makeCommandBuffer() {
            encoder.encodeMipmaps(commandBuffer, textures: [texture])
            encoder.encodeRotation(commandBuffer, into: offscreen.primary, uniforms: uniforms.bytes, from: texture, to: texture)
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            let bytes = (try? encoder.readBytes(offscreen.primary, bytesPerPixel: 8)) ?? []
            let halves: [UInt16] = bytes.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
            let w = layout.offscreenWidth, h = layout.offscreenHeight
            let view = StageBackdropGeometry.viewTransform(viewSize: size).inverse!
            let phases = StageBackdropWarp.phases(time: time, parameters: p)
            let texelUnits = 2 / StageBackdropGeometry.viewScale(viewSize: size).x / Double(w)
            let inverses = (0..<3).map {
                StageBackdropGeometry.modelTransform(model: $0, time: time, parameters: p, pulseScale: pulse).inverse!
            }
            func ramp(_ v: Double) -> Double { min(1, max(0, (v * Double(side) - 0.5) / Double(side - 1))) }
            for y in stride(from: 1, to: h - 1, by: 3) {
                for x in stride(from: 1, to: w - 1, by: 3) where halves.count == w * h * 4 {
                    var u = view.apply(StageBackdropGeometry.ndc(texelX: x, y: y, width: w, height: h))
                    u += StageBackdropWarp.displacement(atUnit: u, phases: phases, parameters: p)
                    let nearEdge = (0..<3).contains { i in
                        let q = inverses[i].apply(u)
                        return abs(max(abs(q.x), abs(q.y)) - 1) < 3 * texelUnits / (p.models[i].halfSide * pulse)
                    }
                    let hit = StageBackdropGeometry.topLayer(atUnit: u, time: time, parameters: p, pulseScale: pulse)
                    let uv = StageBackdropGeometry.textureCoordinate(quad: hit.quad)
                    guard !nearEdge, (0.03...0.97).contains(uv.x), (0.03...0.97).contains(uv.y) else { continue }
                    let shade = 1 - Double(hit.model ?? 0) * p.modelShadeStep
                    let expected = SIMD3(ramp(uv.x), ramp(uv.y), 128.0 / 255) * shade
                    let o = (y * w + x) * 4
                    let gpu = SIMD3(Double(StageBackdropHalf.float(halves[o])), Double(StageBackdropHalf.float(halves[o + 1])),
                                    Double(StageBackdropHalf.float(halves[o + 2])))
                    let d = gpu - expected
                    worst = max(worst, abs(d.x), abs(d.y), abs(d.z))
                    checked += 1
                }
            }
        }
        expectEqual(checked > 300, true, "脉冲旋转 pass(GPU): 对照的纹素够多(\(checked) 个)")
        expectEqual(worst < 3.0 / 255, true,
                    "脉冲旋转 pass(GPU): 放大 1.25 倍的三份副本跟 CPU 镜像一致(最大差 \(String(format: "%.2f", worst * 255)) / 255)")
    }

    // ---- 整帧:放大之后画面变了,中心附近变得少、四周变得多 ----
    do {
        let side = 32
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let o = (y * side + x) * 4
                rgba[o] = UInt8(x * 255 / (side - 1)); rgba[o + 1] = UInt8(y * 255 / (side - 1)); rgba[o + 2] = 90; rgba[o + 3] = 255
            }
        }
        let art = StageBackdropArtwork(side: side, rgba: rgba)
        let size = CGSize(width: 400, height: 260)
        // 只看脉冲:模糊之后的网格扭曲(20-am-parity-backdrop.md §44)关掉、取整张模糊面,屏上的中心 / 四周就是放大的
        // 中心 / 四周,不被扭曲和宽窗口的 80% 裁切挪开。
        var unwarped = p
        unwarped.meshWarpStrength = 0
        unwarped.meshWarpLandscapeTextureScale = 1
        unwarped.meshWarpPortraitTextureScale = 1
        func frame(_ pulse: Double) -> StageBackdropSnapshot.Image? {
            guard let scene = try? StageBackdropScene(encoder: encoder, parameters: unwarped) else { return nil }
            scene.setArtwork(art, at: 0, animated: false)
            return try? StageBackdropSnapshot.render(scene: scene, viewSize: size, backingScale: 1, time: 12, now: 0, schemeMix: 1,
                                                     pulseScale: pulse)
        }
        if let still = frame(1), let again = frame(1), let pulsed = frame(1.2) {
            expectEqual(still.rgba == again.rgba, true, "脉冲整帧(GPU): 不跳时画两次一模一样")
            func meanDiff(_ x0: Int, _ x1: Int, _ y0: Int, _ y1: Int) -> Double {
                var sum = 0.0, n = 0
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let a = still.pixel(x, y), b = pulsed.pixel(x, y)
                        sum += abs(a.x - b.x) + abs(a.y - b.y) + abs(a.z - b.z)
                        n += 1
                    }
                }
                return sum / Double(max(1, n))
            }
            let w = still.width, h = still.height
            let center = meanDiff(w / 2 - 10, w / 2 + 10, h / 2 - 10, h / 2 + 10)
            let rim = meanDiff(0, w / 8, 0, h)
            expectEqual(rim > 2.0 / 255 && rim > center, true,
                        "脉冲整帧(GPU): 放大 1.2 倍画面变了,以中心为原点(中心 \(String(format: "%.1f", center * 255)) / 四周 \(String(format: "%.1f", rim * 255)))")
        }
    }

    renderBackdropPulseShots(encoder: encoder)
}

/// 调参用的连续帧(只在设了 LYRIMUSE_BACKDROP_PULSE_SHOTS 时跑):合成短底鼓 120 BPM 混上贝斯、人声、粉噪,过检测器和
/// 平滑器,按几档倍数画一拍里的 12 帧(每 1/24 秒),每档一行拼成对比图;每档再出一张「拍前 | 最大」的左右对照(640×400);
/// 另写一份 CSV(时刻、各档缩放)。
private func renderBackdropPulseShots(encoder: StageBackdropEncoder) {
    let env = ProcessInfo.processInfo.environment
    guard let out = env["LYRIMUSE_BACKDROP_PULSE_SHOTS"], !out.isEmpty else { return }
    let outDir = URL(fileURLWithPath: out, isDirectory: true)
    _ = FileIO.createDirectory(outDir)
    var arts: [(String, StageBackdropArtwork)] = (env["LYRIMUSE_STAGE_BACKDROP_ARTWORK"] ?? "").split(separator: ":").compactMap {
        let url = URL(fileURLWithPath: String($0))
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let art = StageBackdropArtwork.prepare(image, side: 128) else { return nil }
        return (url.deletingPathExtension().lastPathComponent, art)
    }
    // 程序画的一张:深蓝底上四块饱和的暖色、冷色大色斑(同设置页预览没在放歌时垫的那张),模糊之后结构最明显。
    if let space = CGColorSpace(name: CGColorSpace.sRGB),
       let ctx = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 256 * 4, space: space,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        ctx.setFillColor(CGColor(srgbRed: 0.16, green: 0.20, blue: 0.42, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
        let blobs: [(CGFloat, CGFloat, CGFloat, CGColor)] = [
            (0.25, 0.70, 0.45, CGColor(srgbRed: 0.92, green: 0.42, blue: 0.36, alpha: 1)),
            (0.75, 0.30, 0.50, CGColor(srgbRed: 0.22, green: 0.62, blue: 0.72, alpha: 1)),
            (0.70, 0.80, 0.30, CGColor(srgbRed: 0.96, green: 0.76, blue: 0.40, alpha: 1)),
            (0.20, 0.20, 0.35, CGColor(srgbRed: 0.48, green: 0.30, blue: 0.62, alpha: 1)),
        ]
        for (x, y, r, color) in blobs {
            let c = CGPoint(x: x * 256, y: y * 256)
            if let g = CGGradient(colorsSpace: space, colors: [color, color.copy(alpha: 0)!] as CFArray, locations: [0, 1]) {
                ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: r * 256, options: [])
            }
        }
        if let image = ctx.makeImage(), let art = StageBackdropArtwork.prepare(image, side: 128) {
            arts.append(("blobs", art))
            // 原图也存一份:装机后用调试深链截屏时当封面(`debug/stage-window?artwork=`)。
            _ = StageBackdropSnapshot.writePNG(image, to: outDir.appendingPathComponent("blobs-artwork.png"))
        }
    }
    let strengths = (env["LYRIMUSE_BACKDROP_PULSE_STRENGTHS"] ?? "0.45,0.6,0.8,1").split(separator: ",").compactMap { Double($0) }
    let brightness = Double(env["LYRIMUSE_BACKDROP_PULSE_BRIGHTNESS"] ?? "0") ?? 0
    let sr = 48000.0
    let kick = PulseSignals.kicks(sr: sr, seconds: 6, bpm: 120, short: true)
    let mixed = PulseSignals.mix([kick.samples, PulseSignals.bassLine(sr: sr, seconds: 6),
                                  PulseSignals.pinkNoise(sr: sr, seconds: 6, amplitude: 0.25),
                                  PulseSignals.vocal(sr: sr, seconds: 6, f0: 220, amplitude: 0.3)])
    let entries = PulseSignals.detect(mixed, sr: sr)
    let beat = kick.onsets.first { $0 > 4 } ?? 4.5
    let frameTimes = (0..<12).map { beat - 1.0 / 24 + Double($0) / 24 }
    var csv = "t," + strengths.map { "s\($0)" }.joined(separator: ",") + "\n"
    var scales: [[Double]] = []
    for s in strengths {
        var params = StageBackdropParameters.macOS
        params.bassPulseScale = s
        params.bassPulseBrightness = brightness
        let trace = PulseSignals.follow(entries, fps: 240, seconds: 6, parameters: params)
        scales.append(frameTimes.map { t in trace.min { abs($0.time - t) < abs($1.time - t) }!.scale })
    }
    for (i, t) in frameTimes.enumerated() {
        csv += String(format: "%.4f", t - beat) + "," + scales.map { String(format: "%.4f", $0[i]) }.joined(separator: ",") + "\n"
    }
    _ = FileIO.write(Data(csv.utf8), to: outDir.appendingPathComponent("pulse-scales.csv"))
    let size = CGSize(width: 480, height: 300)
    for (stem, art) in arts {
        let thumbW = Int(size.width), thumbH = Int(size.height)
        let cols = frameTimes.count, rows = strengths.count
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let sheet = CGContext(data: nil, width: cols * thumbW, height: rows * thumbH, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
        for (r, s) in strengths.enumerated() {
            var params = StageBackdropParameters.macOS
            params.bassPulseScale = s
            params.bassPulseBrightness = brightness
            for (c, _) in frameTimes.enumerated() {
                guard let scene = try? StageBackdropScene(encoder: encoder, parameters: params) else { continue }
                scene.setArtwork(art, at: 0, animated: false)
                let scale = scales[r][c]
                let level = sqrt(max(0, scale - 1) / max(1e-9, params.bassPulseIntensity * s))
                guard let image = try? StageBackdropSnapshot.render(scene: scene, viewSize: size, backingScale: 1, time: 30, now: 0,
                                                                    schemeMix: 1, pulseScale: scale, pulseLevel: level).cgImage() else { continue }
                sheet.draw(image, in: CGRect(x: c * thumbW, y: (rows - 1 - r) * thumbH, width: thumbW, height: thumbH))
            }
        }
        if let cg = sheet.makeImage() {
            let url = outDir.appendingPathComponent("\(stem)-pulse-sheet.png")
            if StageBackdropSnapshot.writePNG(cg, to: url) { print("backdrop-pulse shot: \(url.path)") }
        }
        // 「拍前 | 最大」对照。
        let pairSize = CGSize(width: 640, height: 400)
        for (r, s) in strengths.enumerated() {
            var params = StageBackdropParameters.macOS
            params.bassPulseScale = s
            params.bassPulseBrightness = brightness
            let peakIndex = scales[r].indices.max { scales[r][$0] < scales[r][$1] } ?? 0
            guard let ctx = CGContext(data: nil, width: Int(pairSize.width) * 2 + 8, height: Int(pairSize.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
            var lumas: [Double] = []
            for (slot, scale) in [1.0, scales[r][peakIndex]].enumerated() {
                guard let scene = try? StageBackdropScene(encoder: encoder, parameters: params) else { continue }
                scene.setArtwork(art, at: 0, animated: false)
                let level = sqrt(max(0, scale - 1) / max(1e-9, params.bassPulseIntensity * s))
                guard let frame = try? StageBackdropSnapshot.render(scene: scene, viewSize: pairSize, backingScale: 1, time: 30, now: 0,
                                                                    schemeMix: 1, pulseScale: scale, pulseLevel: level),
                      let image = frame.cgImage() else { continue }
                var sum = 0.0
                for y in stride(from: 0, to: frame.height, by: 4) {
                    for x in stride(from: 0, to: frame.width, by: 4) { sum += simd_dot(frame.pixel(x, y), StageBackdropColor.lumaWeights) }
                }
                lumas.append(sum / Double(((frame.height + 3) / 4) * ((frame.width + 3) / 4)))
                ctx.draw(image, in: CGRect(x: CGFloat(slot) * (pairSize.width + 8), y: 0, width: pairSize.width, height: pairSize.height))
            }
            if lumas.count == 2 {
                print(String(format: "backdrop-pulse luma: %@ s=%.2f brightness=%.2f peak=%.4f trough %.4f → peak %.4f (%+.1f%%)",
                             stem, s, brightness, scales[r][peakIndex], lumas[0], lumas[1], (lumas[1] / lumas[0] - 1) * 100))
            }
            if let cg = ctx.makeImage() {
                let url = outDir.appendingPathComponent("\(stem)-pair-s\(s)\(brightness > 0 ? "-b\(brightness)" : "").png")
                if StageBackdropSnapshot.writePNG(cg, to: url) { print("backdrop-pulse shot: \(url.path)") }
            }
        }
    }
}
