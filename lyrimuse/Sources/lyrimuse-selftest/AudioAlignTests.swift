import Foundation
import LyrimuseCore

// 音频对齐(LyrimuseCore/AudioAlign)的纯逻辑:信号处理、CTC Viterbi、文本 → token、实时偏移估计、交给引擎的 JSON、
// 采集时刻 → 歌曲时间、内存上限、分段。全部是合成数据(不含任何歌词、不放任何音频文件)。参照值取自 torch / torchaudio /
// librosa(评测环境里现算的,见 docs/research/lyrics-rewrite/10-audio-alignment.md §8)。

@MainActor
func runAudioAlignTests() {
    func close(_ a: Double, _ b: Double, _ tol: Double) -> Bool { abs(a - b) <= tol }

    // ---- 实数 DFT / STFT / iSTFT ----
    do {
        let n = 512
        let x: [Float] = (0..<n).map { i in Float(sin(Double(i) * 0.21) + 0.3 * cos(Double(i) * 1.7) + (i % 11 == 0 ? 0.25 : 0)) }
        let dft = AARealDFT(length: n)!
        var re = [Float](repeating: 0, count: n / 2 + 1), im = re
        x.withUnsafeBufferPointer { dft.forward($0.baseAddress!, re: &re, im: &im) }
        var worst = 0.0
        for k in [0, 1, 7, 100, 255, 256] {
            var r = 0.0, s = 0.0
            for t in 0..<n {
                let a = -2 * Double.pi * Double(k * t) / Double(n)
                r += Double(x[t]) * cos(a)
                s += Double(x[t]) * sin(a)
            }
            worst = max(worst, abs(Double(re[k]) - r), abs(Double(im[k]) - s))
        }
        expectEqual(worst < 1e-3, true, "音频对齐 DFT: vDSP zrop 拆包后跟直接 DFT 逐 bin 一致(含直流、奈奎斯特,2 倍缩放已除掉)")
        var back = [Float](repeating: 0, count: n)
        dft.inverse(re: re, im: im, out: &back)
        expectEqual(zip(back, x).map { abs($0 - $1) }.max()! < 1e-5, true, "音频对齐 DFT: irfft(rfft(x)) 还原 x(含 1/N)")
        expectEqual(AARealDFT(length: 7680) != nil, true, "音频对齐 DFT: 7680 = 15·2⁹ 能建(MDX 的 n_fft)")
    }
    do {
        expectEqual([-1, -2, 5, 6, -5, 9, 0, 4].map { AASTFT.reflectIndex($0, count: 5) }, [1, 2, 3, 2, 3, 1, 0, 4],
                    "音频对齐 STFT: 反射填充下标同 numpy reflect(不含边界点,超出一个周期接着反射)")
        let stft = AASTFT(nFFT: 512, hop: 128, window: AAWindow.periodicHann(512))!
        expectEqual(stft.frameCount(samples: 16000), 1 + 16000 / 128, "音频对齐 STFT: 中心化帧数 = 1 + n / hop")
        let x: [Float] = (0..<4096).map { Float(sin(Double($0) * 0.05) * 0.4 + sin(Double($0) * 0.91) * 0.1) }
        let frames = stft.frameCount(samples: x.count)
        var spec = [[Float]](repeating: [], count: frames * 2)
        x.withUnsafeBufferPointer { xp in
            stft.forward(xp) { t, re, im in
                spec[2 * t] = Array(UnsafeBufferPointer(start: re, count: stft.bins))
                spec[2 * t + 1] = Array(UnsafeBufferPointer(start: im, count: stft.bins))
            }
        }
        var y = [Float](repeating: 0, count: stft.inverseLength(frames: frames))
        stft.inverse(frames: frames, out: &y) { t, re, im in
            for f in 0..<stft.bins {
                re[f] = spec[2 * t][f]
                im[f] = spec[2 * t + 1][f]
            }
        }
        let err = (0..<y.count).map { abs(y[$0] - x[$0]) }.max() ?? 1
        expectEqual(y.count, 128 * (frames - 1), "音频对齐 iSTFT: 输出长度 = hop·(帧数 − 1)(torch.istft center 口径)")
        expectEqual(err < 1e-4, true, "音频对齐 iSTFT: istft(stft(x)) 还原 x(除以窗平方和)")
        let sym = AAWindow.symmetricHann(5)
        expectEqual(sym.map { ($0 * 1000).rounded() / 1000 }, [0, 0.5, 1, 0.5, 0], "音频对齐: 交叉淡化窗是对称 Hann(np.hanning),两端为 0")
        expectEqual(AAWindow.centered([1, 1], in: 6), [0, 0, 1, 1, 0, 0], "音频对齐: 短窗居中放进 n_fft(torch.stft win_length < n_fft)")
    }

    // ---- 梅尔与 Dolphin log-mel(librosa / torch 参照值)----
    do {
        let fb = AAMel.slaneyFilterbank(sampleRate: 16000, nFFT: 512, mels: 80)
        expectEqual(fb.count, 257 * 80, "音频对齐 梅尔: [257, 80] 行优先(同 frontend/mel_filterbank.npy)")
        // librosa.filters.mel(sr=16000, n_fft=512, n_mels=80, htk=False):第 0 / 40 / 79 个滤波器的峰值 bin 和权重。
        expectEqual(close(Double(fb[1 * 80 + 0]), 0.022534560412168503, 1e-7), true, "音频对齐 梅尔: 第 0 个滤波器峰值(bin 1)同 librosa")
        expectEqual(close(Double(fb[55 * 80 + 40]), 0.014444176107645035, 1e-7), true, "音频对齐 梅尔: 第 40 个滤波器峰值(bin 55)同 librosa")
        expectEqual(close(Double(fb[246 * 80 + 79]), 0.0032521483954042196, 1e-7), true, "音频对齐 梅尔: 第 79 个滤波器峰值(bin 246)同 librosa")
        expectEqual(close(AAMel.melToHz(AAMel.hzToMel(3210)), 3210, 1e-6), true, "音频对齐 梅尔: Slaney 刻度往返")
        let fe = AALogMelFrontend()!
        let x: [Float] = (0..<8000).map { Float(0.5 * sin(2 * Double.pi * 440 * Double($0) / 16000)) }
        let feats = fe.features(x)
        expectEqual(feats.count, 51 * 80, "音频对齐 log-mel: 0.5 s → 1 + 8000/160 = 51 帧 × 80")
        // torch.stft(n_fft 512, hop 160, 400 点周期 Hann 居中, reflect)+ librosa 梅尔 + ln(max(·, 1e-10)) 的参照值。
        let ref: [(Int, Int, Double)] = [(0, 0, 0.0699), (0, 8, 1.9686), (0, 20, -1.3454), (10, 0, -11.3503), (10, 8, -3.2929),
                                         (25, 20, -10.8045)]
        let worst = ref.map { abs(Double(feats[$0.0 * 80 + $0.1]) - $0.2) }.max()!
        expectEqual(worst < 2e-3, true, "音频对齐 log-mel: 跟 ESPnet DefaultFrontend(torch + librosa)逐值一致")
        expectEqual(feats[10 * 80 + 60] < -20, true, "音频对齐 log-mel: 没有能量的 bin 夹在 ln(1e-10) 附近")
        let w = AAWaveformNorm.normalize([1, 2, 3, 4])
        let mean = w.reduce(0, +) / 4, varr = w.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / 4
        expectEqual(close(Double(mean), 0, 1e-6) && close(Double(varr), 1, 1e-3), true,
                    "音频对齐 wav2vec2 前端: 零均值、单位方差(总体方差 + 1e-7)")
    }

    // ---- 重采样 ----
    do {
        var impulse = [Float](repeating: 0, count: 9600)
        impulse[4800] = 1
        let out = AAResampler.resample([impulse], from: 48000, to: 44100)[0]
        expectEqual(out.count, AAResampler.outputCount(inputCount: 9600, inputRate: 48000, outputRate: 44100),
                    "音频对齐 重采样: 输出个数 = ceil(n·out/in)")
        let peak = out.indices.max { out[$0] < out[$1] }!
        expectEqual(peak, 4410, "音频对齐 重采样: 零群延迟(48 kHz 第 4800 点的脉冲落在 44.1 kHz 第 4410 点)")
        let tone: [Float] = (0..<44100).map { Float(0.5 * sin(2 * Double.pi * 1000 * Double($0) / 44100)) }
        let down = AAResampler.resample([tone], from: 44100, to: 16000)[0]
        let mid = Array(down[2000..<14000])
        let rms = sqrt(mid.map { Double($0 * $0) }.reduce(0, +) / Double(mid.count))
        expectEqual(close(rms, 0.5 / sqrt(2), 0.005), true, "音频对齐 重采样: 通带里正弦的幅度不变(44.1 → 16 kHz)")
        let r = AAResampler(inputRate: 44100, outputRate: 16000, channels: 1)!
        var streamed: [Float] = []
        var i = 0
        while i < tone.count {
            streamed += r.process([Array(tone[i..<min(tone.count, i + 997)])])[0]
            i += 997
        }
        streamed += r.finish()[0]
        let full = AAResampler.resample([tone], from: 44100, to: 16000)[0]
        expectEqual(streamed.count == full.count && zip(streamed, full).allSatisfy { abs($0 - $1) < 1e-6 }, true,
                    "音频对齐 重采样: 分块流式喂跟一次处理整段逐样本相同")
    }

    // ---- 能量 VAD ----
    do {
        var x = [Float](repeating: 0, count: 16000)
        for i in 4000..<12000 { x[i] = Float(0.3 * sin(Double(i) * 0.3)) }
        let vad = AAVoiceActivity(samples: x, sampleRate: 16000)
        expectEqual(close(vad.voicedRatio(fromSeconds: 0, toSeconds: 1), 0.5, 0.05), true, "音频对齐 VAD: 一半有声的窗口,有声占比约 0.5")
        expectEqual(close(vad.voicedRatio(fromSeconds: 0.3, toSeconds: 0.7), 1, 0.01), true, "音频对齐 VAD: 有声段内占比 1")
        expectEqual(vad.voicedRunEnd(fromSeconds: 0.5).map { close($0, 0.75, 0.05) }, true, "音频对齐 VAD: 这口气在 0.75 s 结束")
        expectEqual(vad.voicedRunEnd(fromSeconds: 0.1) == nil, true, "音频对齐 VAD: 无声处没有「这口气」")
    }

    // ---- CTC Viterbi(torchaudio forced_align 语义)----
    do {
        // torchaudio.functional.forced_align 的参照:T=9、V=4,目标 [1, 1, 2](带一对相邻重复)。
        let lp: [[Float]] = [[-1.2691, -0.6741, -1.8198, -3.0527], [-3.698, -4.772, -2.6684, -0.1083], [-2.6649, -2.9214, -0.7008, -0.9667],
                             [-1.6377, -3.7095, -1.9071, -0.458], [-2.1203, -0.3471, -3.2343, -2.0109], [-4.5794, -1.3661, -3.4308, -0.3534],
                             [-0.5633, -1.2507, -5.9104, -1.9542], [-1.05, -0.7264, -4.0132, -1.9085], [-4.1414, -3.802, -0.0625, -3.7994]]
        let e = CTCEmissions(frames: 9, columns: 4, logProbs: lp.flatMap { $0 }, frameSeconds: 0.02, columnTokens: [0, 1, 2, 3])
        let (labels, scores) = try! CTCForcedAligner.align(e, targets: [1, 1, 2])
        expectEqual(labels.map(Int.init), [1, 0, 0, 0, 1, 1, 0, 0, 2], "音频对齐 Viterbi: 跟 torchaudio forced_align 逐帧一致(相邻重复中间必须隔 blank)")
        let spans = CTCForcedAligner.mergeTokens(labels: labels, scores: scores)
        expectEqual(spans.map { [$0.column, $0.start, $0.end] }, [[1, 0, 1], [1, 4, 6], [2, 8, 9]],
                    "音频对齐 merge_tokens: 连续同 token 的帧合成区间 [start, end)")
        expectEqual(close(Double(spans[1].score), Double(exp(-0.3471) + exp(-1.3661)) / 2, 1e-5), true, "音频对齐 merge_tokens: 分数是区间内概率的平均")
        // 平局:均匀后验时 torchaudio 回溯偏好「留在原地」、终点平局取最后一个 token,结果是 token 尽早出现
        // (torchaudio 实测:T=5、目标 [1, 2] → [1, 2, 2, 2, 2])。
        let uniform = CTCEmissions(frames: 5, columns: 4, logProbs: [Float](repeating: log(0.25), count: 20), frameSeconds: 0.02,
                                   columnTokens: [0, 1, 2, 3])
        expectEqual(try! CTCForcedAligner.align(uniform, targets: [1, 2]).labels.map(Int.init), [1, 2, 2, 2, 2],
                    "音频对齐 Viterbi: 平局规则同 torchaudio(只有严格更大才换,终点平局取最后一个 token)")
        var threw = false
        do { _ = try CTCForcedAligner.align(uniform, targets: [1, 1, 1, 2]) } catch { threw = true }
        expectEqual(threw, true, "音频对齐 Viterbi: T < L + 相邻重复数时报错(评测里算这一窗失败)")
        // 小规模穷举:Viterbi 的路径分数等于所有合法 CTC 路径里的最大值。
        var rng = SystemRandomNumberGenerator()
        var mismatches = 0
        for trial in 0..<60 {
            let T = 3 + trial % 4, V = 3
            var g = SeededGenerator(seed: UInt64(trial + 1))
            let raw = (0..<(T * V)).map { _ in Float.random(in: -4...0, using: &g) }
            _ = rng.next()
            let targets = (0..<(1 + trial % 2)).map { _ in Int.random(in: 1..<V, using: &g) }
            let em = CTCEmissions(frames: T, columns: V, logProbs: raw, frameSeconds: 0.02, columnTokens: Array(0..<V))
            guard let (path, _) = try? CTCForcedAligner.align(em, targets: targets) else { continue }
            let score = (0..<T).map { raw[$0 * V + Int(path[$0])] }.reduce(0, +)
            let best = bruteForceCTC(raw, T: T, V: V, targets: targets)
            if abs(score - best) > 1e-4 { mismatches += 1 }
        }
        expectEqual(mismatches, 0, "音频对齐 Viterbi: 穷举小例子,路径分数就是全部合法路径里的最大值")
        let gathered = [Float](arrayLiteral: -5, -0.1, -3, -2, -9, -0.5)
        let ge = gathered.withUnsafeBufferPointer {
            CTCEmissions.gather(full: $0.baseAddress!, frames: 2, vocabSize: 3, blank: 0, tokens: [2], wildcard: true, frameSeconds: 0.04)
        }
        expectEqual(ge.logProbs, [-5, -3, -0.1, -2, -0.5, -0.5], "音频对齐 通配列: 只收集要的列,通配 = 每帧非 blank 列的最大值")
    }

    // ---- 文本 → atom → token ----
    do {
        func syl(_ s: [(String, Bool)]) -> [(text: String, spaceAfter: Bool)] { s.map { (text: $0.0, spaceAfter: $0.1) } }
        let lines: [[(String, Bool)]] = [[("Hel", false), ("lo", true), ("world,", false)], [("你好", false), ("世界", false)],
                                         [("我爱", true), ("you", true), ("们!", false)], [("(oh", true), ("yeah)", false)],
                                         [("Lo-", false), ("ve", true), ("don’t", false)], [("…", false)]]
        for parts in lines {
            let atoms = AlignTextSplitter.atoms(syllables: syl(parts))
            let joined = parts.enumerated().map { $0.element.0 + ($0.element.1 && $0.offset < parts.count - 1 ? " " : "") }.joined()
            if !atoms.isEmpty {
                expectEqual(atoms.map(\.text).joined(), joined, "音频对齐 atom: 拼起来逐字等于这一行正文(\(parts.count) 个音节)")
            }
        }
        let hello = AlignTextSplitter.atoms(syllables: syl([("Hel", false), ("lo", true), ("world,", false)]))
        expectEqual(hello.map(\.spoken), ["Hel", "lo", "world"], "音频对齐 atom: 词被音节切开时按音节切,标点不念")
        expectEqual(hello.map(\.word), [0, 0, 1], "音频对齐 atom: 同一个词的两段共用词号(之间不插 |)")
        let cjk = AlignTextSplitter.atoms(syllables: syl([("你好", false), ("世界", false)]))
        expectEqual(cjk.map(\.spoken), ["你", "好", "世", "界"], "音频对齐 atom: CJK 一字一个(按字给时间,比按词的源更细)")
        let mixed = AlignTextSplitter.atoms(syllables: syl([("我爱", true), ("you", true), ("们!", false)]))
        expectEqual(mixed.map(\.script), [.cjk, .cjk, .word, .cjk], "音频对齐 atom: 中英混排,拉丁词整词一个")
        expectEqual(mixed.last?.text, "们!", "音频对齐 atom: 句末标点粘在最后一个字上")
        expectEqual(AlignTextSplitter.atoms(syllables: syl([("…", false)])).isEmpty, true, "音频对齐 atom: 只有标点的行没有可对齐单元")
        let apos = AlignTextSplitter.atoms(syllables: syl([("Lo-", false), ("ve", true), ("don’t", false)]))
        expectEqual(apos.map(\.spoken), ["Lo", "ve", "don't"], "音频对齐 atom: ’ 换成 ',词中连字符不断词")
        expectEqual(apos.map(\.word), [0, 0, 1], "音频对齐 atom: 「Lo-」「ve」还是同一个词")

        // wav2vec2 风格的合成词表(大写字母、撇号、| 分隔)。
        let letters = Array("ETAONIHSRDLUMWCFGYPBVK'XJQZ").map(String.init)
        let w2v = CTCVocabulary(tokens: ["<pad>", "<s>", "</s>", "<unk>", "|"] + letters, blank: 0, wordDelimiter: 4, style: .characters)
        let tok = AlignTokenizer(vocabulary: w2v)
        func id(_ c: String) -> Int { w2v.tokens.firstIndex(of: c)! }
        let w = AlignAtom(text: "Café", spoken: "Café", script: .word, word: 0, syllable: 0)
        expectEqual(tok.tokens(for: w), ["C", "A", "F", "E"].map(id), "音频对齐 token(英语): 小写 → NFKD → 去掉组合附加符 → 大写字母 token")
        expectEqual(tok.tokens(for: AlignAtom(text: "ok", spoken: "ok", script: .word, word: 0, syllable: 0)), [id("O"), id("K")],
                    "音频对齐 token(英语): 小写字母映射到大写 token")
        let year = AlignTokenizer(vocabulary: w2v).tokens(for: AlignAtom(text: "1999", spoken: "1999", script: .word, word: 0, syllable: 0))
        expectEqual(year.filter { $0 == 4 }.count, 2, "音频对齐 token(英语): 年份读成三个词(nineteen ninety nine),中间两个 |")
        let bench = AlignTokenizer(vocabulary: w2v, spellsDigits: false)
        expectEqual(bench.tokens(for: AlignAtom(text: "24", spoken: "24", script: .word, word: 0, syllable: 0)), [-1, -1],
                    "音频对齐 token(评测口径): 数字走通配列")
        expectEqual(bench.tokens(for: AlignAtom(text: "ß", spoken: "ß", script: .word, word: 0, syllable: 0)), [-1],
                    "音频对齐 token(英语): 词表外的字母走通配")
        let targets = AlignTargets.build(hello + [AlignAtom(text: "x", spoken: "x", script: .word, word: 2, syllable: 3)], tokenizer: bench)
        expectEqual(targets.ids.filter { $0 == 4 }.count, 2, "音频对齐 token: 只在不同的词之间插 |(Hel|lo 之间不插)")
        expectEqual(targets.owners.filter { $0 == -1 }.count, 2, "音频对齐 token: | 不属于任何单元")
        expectEqual(targets.ranges.map { $0?.count ?? 0 }, [3, 2, 5, 1], "音频对齐 token: 每个单元的 token 区间")

        // Dolphin 风格:CJK 单字、▁ 前缀、字符回退、unigram 分数切拉丁词。
        let pieces: [String] = ["<blank>", "<unk>", "<zh>", "你", "▁好", "▁", "lo", "ve", "▁love", "▁l", "o", "v", "e", "▁lo"]
        var scores: [String: (score: Double, id: Int)] = [:]
        for (p, s) in [("▁love", -8.0), ("▁lo", -6.0), ("ve", -5.0), ("▁l", -7.0), ("o", -4.0), ("v", -4.5), ("e", -4.0), ("▁", -3.0)] {
            scores[p] = (s, pieces.firstIndex(of: p)!)
        }
        let dol = CTCVocabulary(tokens: pieces, blank: 0, wordDelimiter: nil, style: .pieces, charFallback: ["兀": [3, 1]], pieceScores: scores)
        let dt = AlignTokenizer(vocabulary: dol)
        func cjkAtom(_ c: String) -> AlignAtom { AlignAtom(text: c, spoken: c, script: .cjk, word: 0, syllable: 0) }
        expectEqual(dt.tokens(for: cjkAtom("你")), [3], "音频对齐 token(Dolphin): 先查 vocab[字]")
        expectEqual(dt.tokens(for: cjkAtom("好")), [4], "音频对齐 token(Dolphin): 再查 vocab[▁字]")
        expectEqual(dt.tokens(for: cjkAtom("兀")), [3, -1], "音频对齐 token(Dolphin): 再查 tokenizer.json 的字符回退(特殊符号换成通配)")
        expectEqual(dt.tokens(for: cjkAtom("乂")), [-1], "音频对齐 token(Dolphin): 都没有就走通配")
        let love = dt.tokens(for: AlignAtom(text: "Love", spoken: "Love", script: .word, word: 0, syllable: 0))
        expectEqual(love, [pieces.firstIndex(of: "▁love")!], "音频对齐 token(Dolphin): 拉丁词按 unigram 分数取分数和最大的切分")
        expectEqual(dol.reserved.contains(2) && dol.reserved.contains(1), true, "音频对齐 词表: <unk>、语言标签这类特殊符号不当目标")
    }

    // ---- 对齐引擎(假模型)----
    do {
        let letters = Array("ETAONIHSRDLUMWCFGYPBVK'XJQZ").map(String.init)
        let vocab = CTCVocabulary(tokens: ["<pad>", "<s>", "</s>", "<unk>", "|"] + letters, blank: 0, wordDelimiter: 4, style: .characters)
        let model = ScriptedCTCModel(vocabulary: vocab, frameSeconds: 0.02, frames: 150)
        // 「AB CD」:A 在第 10 帧、B 第 14 帧、| 第 30 帧、C 第 50 帧、D 第 54 帧(相对窗口起点)。
        func vid(_ s: String) -> Int { vocab.tokens.firstIndex(of: s)! }
        model.peaks = [(10, vid("A")), (14, vid("B")), (30, 4), (50, vid("C")), (54, vid("D"))]
        let engine = AlignEngine(model: model, appliesBias: false)
        let line = AlignLineInput(key: "L1", syllables: [AlignSyllableText(text: "AB", spaceAfter: true), AlignSyllableText(text: "CD,")],
                                  priorStartMs: 1000, priorEndMs: 3000)
        let audio = [Float](repeating: 0, count: 48000)
        let result = try? engine.align(audio: audio, windowStartMs: 1000, lines: [line])
        let aligned = result?.first ?? nil
        expectEqual(aligned?.atoms.map { Int($0.startMs.rounded()) }, [1200, 2000], "音频对齐 引擎: 单元起点 = 窗口起点 + 首帧 × 帧长")
        expectEqual(aligned?.atoms.map(\.text), ["AB ", "CD,"], "音频对齐 引擎: syl 文字照原文(空格、标点都在)")
        expectEqual((aligned?.conf ?? 0) > 0.9, true, "音频对齐 引擎: token 帧后验高时行置信度高")
        let contract = aligned?.contractLine()
        expectEqual(contract.map { [$0.start, $0.syl.count] }, [1200, 2], "音频对齐 引擎: 交给引擎的一行(起点取首个单元)")
        let biased = AlignEngine(model: model, appliesBias: true)
        model.onsetBiasMs = 40
        biased.biasMs = 40
        let b = (try? biased.align(audio: audio, windowStartMs: 1000, lines: [line]))?.first ?? nil
        expectEqual(b.map { Int($0.startMs.rounded()) }, 1160, "音频对齐 引擎: 减掉模型已知的起点偏差")
    }

    // ---- 实时偏移估计(决策 ①)----
    do {
        var est = AlignOffsetEstimator()
        est.add(.init(line: 0, offsetMs: 820, conf: 0.9))
        expectEqual(est.decision, .wait, "音频对齐 实时偏移: 1 行不够,等")
        est.add(.init(line: 1, offsetMs: 760, conf: 0.85))
        est.add(.init(line: 2, offsetMs: 900, conf: 0.8))
        if case .apply(let ms, let n, _) = est.decision {
            expectEqual([Int(ms), n], [820, 3], "音频对齐 实时偏移: 3 行彼此相差 < 300 ms,取中位数")
        } else {
            expectEqual("\(est.decision)", "apply", "音频对齐 实时偏移: 3 行一致时施加")
        }
        var outlier = AlignOffsetEstimator()
        for (i, v) in [-410.0, 1600, -380, -450].enumerated() { outlier.add(.init(line: i, offsetMs: v, conf: 0.9)) }
        if case .apply(let ms, let n, _) = outlier.decision {
            expectEqual([Int(ms), n], [-410, 3], "音频对齐 实时偏移: 一行离群时取多数那一簇")
        } else {
            expectEqual("\(outlier.decision)", "apply", "音频对齐 实时偏移: 一行离群时取多数那一簇")
        }
        var split = AlignOffsetEstimator()
        for (i, v) in [-900.0, 200, 1100, -50, 700].enumerated() { split.add(.init(line: i, offsetMs: v, conf: 0.9)) }
        expectEqual(split.decision, .giveUp("disagree"), "音频对齐 实时偏移: 5 行都对不上就放弃")
        var weak = AlignOffsetEstimator()
        for i in 0..<5 { weak.add(.init(line: i, offsetMs: 300, conf: 0.2)) }
        expectEqual(weak.decision, .giveUp("low-confidence"), "音频对齐 实时偏移: 置信度低的行不算")
        var far = AlignOffsetEstimator()
        for i in 0..<3 { far.add(.init(line: i, offsetMs: 4000, conf: 0.9)) }
        expectEqual(far.decision, .wait, "音频对齐 实时偏移: 超出窗口能测的 ±2.5 s 不算")
    }

    // ---- 交给引擎的 JSON ----
    do {
        expectEqual(AudioAlignmentFile.sha256Hex(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                    "音频对齐 契约: ttml_sha256 是小写十六进制 SHA-256")
        let file = AudioAlignmentFile(key: "artist|title", ttml: "lyrimuse-lyrics-ttml/abc.ttml", ttmlSHA256: "00ff",
                                      alignment: .init(model: "mdx-voc-ft+dolphin-base-ctc", capturedAt: "2026-11-29T12:00:00Z",
                                                       lines: [.init(key: "L1", start: 1200, end: 2400,
                                                                     syl: [.init(start: 1200, end: 1800, text: "合成", conf: 0.91234),
                                                                           .init(start: 1800, end: 2400, text: "文字", conf: 1.7)],
                                                                     conf: 0.876543, voiced: 0.9)]))
        let data = try! file.encoded()
        let obj = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        expectEqual(Set(obj.keys), ["version", "key", "ttml", "ttml_sha256", "alignment"], "音频对齐 契约: 顶层键名")
        let alignment = obj["alignment"] as! [String: Any]
        expectEqual(Set(alignment.keys), ["model", "captured_at", "lines"], "音频对齐 契约: alignment 就是 lyricsagg.AudioAlignment 的字段")
        let line = (alignment["lines"] as! [[String: Any]])[0]
        expectEqual(Set(line.keys), ["key", "start", "end", "syl", "conf", "voiced"], "音频对齐 契约: 行字段")
        expectEqual(Set((line["syl"] as! [[String: Any]])[0].keys), ["start", "end", "text", "conf"], "音频对齐 契约: 音节字段")
        expectEqual(line["conf"] as? Double, 0.877, "音频对齐 契约: 置信度留 3 位小数")
        expectEqual(((line["syl"] as! [[String: Any]])[1]["conf"] as? Double), 1, "音频对齐 契约: 置信度夹在 0…1")
        expectEqual(obj["version"] as? Int, 1, "音频对齐 契约: version = 1")
        let decoded = try? JSONDecoder().decode(AudioAlignmentFile.self, from: data)
        expectEqual(decoded?.alignment.lines.first?.syl.map(\.text), ["合成", "文字"], "音频对齐 契约: 往返解码")
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("aa-selftest-\(UUID().uuidString)")
        let written = file.write(toDataDir: tmp, id: UUID(uuidString: "00000000-0000-0000-0000-0000000000AB")!)
        let dir = AudioAlignmentFile.directory(in: tmp)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        expectEqual(names, ["00000000-0000-0000-0000-0000000000ab.json"], "音频对齐 契约: 写完只剩最终文件(.part 改名掉了)")
        expectEqual(written?.deletingLastPathComponent().lastPathComponent, "lyrimuse-audio-alignment", "音频对齐 契约: 目录名")
        try? FileManager.default.removeItem(at: tmp)
    }

    // ---- 采集时刻 → 歌曲时间 ----
    do {
        expectEqual(AlignCaptureTimeline.songMs(hostSeconds: 105.5, anchorProgressMs: 30000, anchorAt: 100, rate: 1), 35500,
                    "音频对齐 采集: 主机时刻按锚点外推成播放位置")
        expectEqual(AlignCaptureTimeline.songMs(hostSeconds: 99, anchorProgressMs: 500, anchorAt: 100, rate: 1), 0,
                    "音频对齐 采集: 外推到 0 以前夹在 0")
        var tl = AlignCaptureTimeline()
        let rate = 48000.0
        var sample = 1000.0
        var song = 12000.0
        func block(_ jitter: Double = 0, playing: Bool = true, r: Double = 1) -> AlignCaptureTimeline.Event {
            defer {
                sample += 480
                song += 10
            }
            return tl.ingest(.init(sampleTime: sample, frames: 480, sampleRate: rate), .init(songMs: song + jitter, rate: r, playing: playing))
        }
        expectEqual(block(), .started(run: 0, reason: .first), "音频对齐 采集: 第一块起一段")
        expectEqual(block(150), .continued(run: 0, frameOffset: 480), "音频对齐 采集: 锚点抖 150 ms 照样接上")
        for k in 0..<20 { _ = block([-120.0, 0, 120][k % 3]) }
        expectEqual(close(tl.current!.originMs, 12000, 1), true, "音频对齐 采集: 起点取各块估计的中位数,不被抖动带偏")
        expectEqual(close(tl.current!.songMs(frame: 4800), 12100, 1), true, "音频对齐 采集: 段内按采样数换算歌曲时间")
        sample += 48000 * 3  // 暂停 3 s:回调停了,设备采样时刻跳过去,歌曲位置没动
        song -= 0
        expectEqual(block(), .started(run: 1, reason: .resumed), "音频对齐 采集: 暂停后继续 = 歌曲时间接得上的新一段")
        song += 30000
        expectEqual(block(), .started(run: 2, reason: .seek, cut: true),
                    "音频对齐 采集: 播放中锚点跳了 30 s = 跳转,上一段是被截断的(结尾可能已经是跳转之后的声音)")
        expectEqual(block(playing: false), .dropped(.notPlaying), "音频对齐 采集: 没在播的块不要")
        expectEqual(block(r: 1.5), .dropped(.rate), "音频对齐 采集: 变速播放不对齐")
        song += 20000
        expectEqual(block(), .started(run: 3, reason: .seek), "音频对齐 采集: 停着的时候跳了(暂停中拖进度条)= 跳转,但不算截断")

        // 全 0 的块:不进时间轴、不开段;歌曲时间停着(暂停照送空缓冲)和接着走(歌里的数字静音)两种都算接着上一段。
        func zeros(_ n: Int, songAdvances: Bool) -> [AlignCaptureTimeline.Event] {
            (0..<n).map { _ in
                defer {
                    sample += 480
                    if songAdvances { song += 10 }
                }
                return tl.ingest(.init(sampleTime: sample, frames: 480, sampleRate: rate, silent: true), .init(songMs: song, rate: 1, playing: true))
            }
        }
        for _ in 0..<5 { _ = block() }
        let paused = zeros(300, songAdvances: false)
        expectEqual(paused.allSatisfy { $0 == .dropped(.silence) }, true, "音频对齐 采集: 暂停时照送的全 0 缓冲一块都不进时间轴")
        expectEqual(tl.current == nil, true, "音频对齐 采集: 全 0 的块把当前这一段结束在上一块")
        expectEqual(block(), .started(run: 4, reason: .resumed), "音频对齐 采集: 全 0 之后歌曲时间还停在原处 = 暂停后继续")
        for _ in 0..<5 { _ = block() }
        _ = zeros(200, songAdvances: true)
        expectEqual(block(), .started(run: 5, reason: .resumed), "音频对齐 采集: 全 0 期间歌曲时间按设备时钟走了 2 s(歌里的静音)= 接着上一段")
        for _ in 0..<5 { _ = block() }
        sample += 48000
        song += 1000
        expectEqual(block(), .started(run: 6, reason: .resumed), "音频对齐 采集: 环形缓冲溢出丢了 1 s(采样、歌曲时间一起往前)= 接着上一段")
        tl.close(deviceRestarts: true)
        sample = 5_000_000
        song += 1000
        expectEqual(block(), .started(run: 7, reason: .seek), "音频对齐 采集: 重建 tap 之后只认「停着」那种假设(采样时刻换了基数)")
        expectEqual(AlignTransitionGuard.excludedLead(previousRemainingMs: 9000, previousWasPlaying: true, firstPositionMs: 0), 0...11000,
                    "音频对齐 采集: 上一首还剩 9 s 就换了(AutoMix / 交叉淡入)时,新歌开头那段不对齐")
        expectEqual(AlignTransitionGuard.excludedLead(previousRemainingMs: 95000, previousWasPlaying: true, firstPositionMs: 0) == nil, true,
                    "音频对齐 采集: 中途切歌不算过渡")
        expectEqual(AlignTransitionGuard.excludedLead(previousRemainingMs: nil, previousWasPlaying: false, firstPositionMs: 4000), 0...16000,
                    "音频对齐 采集: 新歌不是从头放起时排除开头")
    }

    // ---- 人声缓存的内存上限 ----
    do {
        let store = AlignVocalStore(capBytes: 100_000)
        let second: [Float] = (0..<16000).map { Float(0.1 * sin(Double($0) * 0.05)) }
        expectEqual([store.append(songStartMs: 0, samples: second), store.append(songStartMs: 1000, samples: second),
                     store.append(songStartMs: 2000, samples: second)], [true, true, true], "音频对齐 内存: 上限内照收")
        expectEqual(store.bytes, 96_000, "音频对齐 内存: 按 Int16 记账(1 s = 32 KB)")
        expectEqual(store.append(songStartMs: 3000, samples: second), false, "音频对齐 内存: 超过上限拒收")
        expectEqual(store.overflowed, true, "音频对齐 内存: 记下溢出(整首逐字对齐放弃)")
        let (audio, coverage) = store.audio(fromMs: 500, toMs: 3500)
        expectEqual(audio.count, 48000, "音频对齐 内存: 取一段按 16 kHz 给样本")
        expectEqual(close(coverage, 2.5 / 3, 0.001), true, "音频对齐 内存: 没采到的地方补零、计入覆盖率")
        // audio 从 500 ms 起:第 8000 个样本是 1000 ms,即第二块的第 0 个样本。
        let err = (0..<16000).map { abs(audio[8000 + $0] - second[$0]) }.max()!
        expectEqual(err < 1e-4, true, "音频对齐 内存: 块浮点 Int16 的量化误差很小")
        store.dropChunks(endingBefore: 1500)
        expectEqual([store.chunks.count, store.bytes], [2, 64_000], "音频对齐 内存: 丢掉用不到的开头")
        store.removeAll()
        expectEqual([store.bytes, store.overflowed ? 1 : 0], [0, 0], "音频对齐 内存: 用完即清")
    }

    // ---- 分段 ----
    do {
        let priors: [(start: Double, end: Double)] = [(1000, 3000), (3200, 6000), (6100, 9000), (13000, 15000), (15500, 30000), (30100, 40000)]
        let segs = AlignSegmentPlanner.plan(priors: priors, durationMs: 40500)
        expectEqual(segs.map(\.lines), [[0, 1, 2], [3, 4], [5]], "音频对齐 分段: > 3 s 的间隙断开、组跨度 ≤ 25 s(评测 SEG 协议)")
        expectEqual(segs.map { [Int($0.startMs), Int($0.endMs)] }, [[0, 10000], [12000, 31000], [29100, 40500]],
                    "音频对齐 分段: 窗口 = 先验 ± 1 s,夹在 [0, 曲长]")
        let rt = AlignSegmentPlanner.realtimeWindow(line: 1, priors: priors)
        expectEqual([Int(rt.startMs), Int(rt.endMs)], [700, 10700], "音频对齐 分段: 实时窗口 = [行首 − 2.5 s, +10 s]")
        expectEqual(rt.lines, [1, 2], "音频对齐 分段: 实时窗口的文本 = 这一行 + 完全落在窗里的后续行")
    }

    // ---- 选模型、读数字 ----
    do {
        expectEqual(AudioAlignLanguage.role(language: "ja", lines: ["x"]), .chinese, "音频对齐 语言: 日语走 Dolphin")
        expectEqual(AudioAlignLanguage.role(language: "en-US", lines: ["x"]), .english, "音频对齐 语言: 英语走 wav2vec2")
        expectEqual(AudioAlignLanguage.role(language: "es", lines: ["x"]) == nil, true, "音频对齐 语言: 别的语言不对齐")
        expectEqual(AudioAlignLanguage.role(language: nil, lines: ["合成的一行", "又一行 la la"]), .chinese, "音频对齐 语言: 没写语言时数字符")
        expectEqual(AudioAlignLanguage.role(language: nil, lines: ["you and me in the night", "oh my love"]), .english,
                    "音频对齐 语言: 拉丁字母为主、像英语")
        expectEqual(AudioAlignLanguage.role(language: nil, lines: ["la noche es tuya y mía", "corazón"]) == nil, true,
                    "音频对齐 语言: 拉丁字母但不像英语时不猜")
        expectEqual(EnglishNumberWords.expand("1999"), ["nineteen", "ninety", "nine"], "音频对齐 数字: 年份两位一读")
        expectEqual(EnglishNumberWords.expand("2008"), ["two", "thousand", "eight"], "音频对齐 数字: 2000–2009")
        expectEqual(EnglishNumberWords.expand("mp3"), ["mp", "three"], "音频对齐 数字: 字母数字混写只换数字段")
        expectEqual(EnglishNumberWords.expand("007"), ["zero", "zero", "seven"], "音频对齐 数字: 前导零逐位读")
        expectEqual(EnglishNumberWords.expand("345"), ["three", "hundred", "forty", "five"], "音频对齐 数字: 三位数")
    }

    // ---- 一首歌的完整流程(假模型):采集块 + 时间戳 → 时间轴 → 重采样 → 分离 → 人声缓存 → 实时偏移 → 跳转 → 整首 ----
    do {
        let report = runSyntheticSession(seekAtMs: nil)
        expectEqual(report.realtimeMs.map { close($0, 600, 60) }, true,
                    "音频对齐 流程: 文本整体晚 600 ms 时,开头几行的窗口估出 ≈ +600 ms(先验 − 音频)")
        expectEqual(report.seeks, 0, "音频对齐 流程: 连续播放没有跳转")
        if case .aligned(let lines, let coverage) = report.full {
            expectEqual(coverage > 0.95, true, "音频对齐 流程: 整首覆盖")
            let errors = lines.compactMap { line -> Double? in
                guard let i = Int(line.key.dropFirst()) else { return nil }
                return abs(line.startMs - (3000 + 4000 * Double(i - 1) - 600))
            }
            expectEqual(errors.count >= 5 && errors.max()! < 80, true, "音频对齐 流程: 整首逐行起点落在真实起音 ±80 ms 内(帧长 40 ms)")
            expectEqual(lines.allSatisfy { $0.atoms.count == 2 && $0.conf > 0.5 }, true, "音频对齐 流程: 每行两个字、置信度高")
        } else {
            expectEqual("\(report.full)", "aligned", "音频对齐 流程: 整首对齐有结果")
        }
        let seeked = runSyntheticSession(seekAtMs: 9000)
        expectEqual(seeked.seeks, 1, "音频对齐 流程: 锚点跳了算一次跳转")
        if case .aligned(let lines, _) = seeked.full {
            expectEqual(Set(lines.map(\.key)).count, lines.count, "音频对齐 流程: 往回跳之后听了两遍的那几行只交一份")
        } else {
            expectEqual("\(seeked.full)", "aligned", "音频对齐 流程: 往回跳 5 s 照样做整首(不再要求「这一遍没碰过」)")
        }
        expectEqual(seeked.realtimeMs.map { close($0, 600, 60) }, true, "音频对齐 流程: 跳转之后实时校正从跳转处重新估")
    }

    checkAudioAlignPlayback()
    checkAudioAlignMemory()

    // ---- 歌词舞台:会话修正经时钟的外部修正入口生效 ----
    do {
        var clock = StageClock()
        _ = clock.advance(sampleMs: 10000, rate: 1, playing: true, dtMs: 16)
        clock.applyExternalCorrection(offsetMs: 400, confidence: 1)
        var t = clock.advance(sampleMs: 10016, rate: 1, playing: true, dtMs: 16)
        expectEqual(t.timeMs > 10016 && t.timeMs < 10016 + 400, true, "音频对齐 舞台: 会话修正渐进叠上去(一帧只走一小步,不跳)")
        // 先按最大斜率(0.35)走,剩下的按 τ = 600 ms 指数靠近:6 s 内到位。
        for i in 2...400 { t = clock.advance(sampleMs: 10000 + Double(i) * 16, rate: 1, playing: true, dtMs: 16) }
        expectEqual(close(clock.currentCorrectionMs, 400, 1), true, "音频对齐 舞台: 几秒内靠到目标值")
        expectEqual(t.jumped, false, "音频对齐 舞台: 渐进修正期间不算硬跳")
        var snapped = StageClock()
        snapped.snapExternalCorrection(offsetMs: -250)
        expectEqual([snapped.currentCorrectionMs, snapped.correctionTargetMs], [-250, -250], "音频对齐 舞台: 换文档那一帧直接就位")
        snapped.snapExternalCorrection(offsetMs: 99_000)
        expectEqual(snapped.currentCorrectionMs, snapped.parameters.correctionLimitMs, "音频对齐 舞台: 就位也夹在上限里")
    }

    // ---- metadata.json(schema v1)的几种真实写法 ----
    do {
        let json = """
        {"schema_version": 1, "id": "wav2vec2-large-960h-lv60-self", "kind": "ctc", "languages": ["en"], "sample_rate": 16000,
         "variants": [{"name": "fp16", "file": "m.mlpackage", "default": true, "sha256_tree": "abcdef0123456789ff"}],
         "compute_units": {"preferred": "cpuAndGPU", "avoid": {"cpuAndNeuralEngine": "fp16 overflow", "all": "may use the ANE"}},
         "inputs": [{"name": "audio", "dtype": "float32", "shape_policy": "enumerated", "enumerated_shapes": [[1, 32000], [1, 64000]]}],
         "outputs": [{"name": "log_probs", "dtype": "float32", "shape": [1, "T", 32]}],
         "frontend": {"type": "zero_mean_unit_variance"},
         "framing": {"stride_ms": 20, "stride_samples": 320, "bucket_samples": 32000, "max_samples": 544000},
         "ctc": {"vocab": ["<pad>", "<s>"], "blank_id": 0, "word_delimiter": "|", "word_delimiter_id": 4, "unit": "word",
                 "calibration": {"median_signed_onset_bias_ms": {"JamendoLyrics-en (MDX vocals, SEG)": 41}}, "tokenizer_file": null}}
        """
        let meta = try? JSONDecoder().decode(AudioAlignModelMetadata.self, from: Data(json.utf8))
        expectEqual(meta?.outputs.first?.shape, [1, -1, 32], "音频对齐 metadata: 输出形状里的符号维度(\"T\")记成 −1,不让整份解码失败")
        expectEqual(meta?.computeUnits?.avoid, ["all", "cpuAndNeuralEngine"], "音频对齐 metadata: avoid 写成 {名字: 原因} 也认")
        expectEqual(meta.map { AudioAlignModelStore.computeUnits($0) == .cpuAndGPU }, true, "音频对齐 metadata: wav2vec2 用 CPU + GPU")
        expectEqual(meta?.onsetBiasMs, 41, "音频对齐 metadata: 起点偏差取 calibration 里的数")
        expectEqual(meta?.defaultVariant?.file, "m.mlpackage", "音频对齐 metadata: 默认变体")
        var dolphin = json.replacingOccurrences(of: "wav2vec2-large-960h-lv60-self", with: "dolphin-base-ctc")
        dolphin = dolphin.replacingOccurrences(of: #"{"JamendoLyrics-en (MDX vocals, SEG)": 41}"#, with: #"{"a": 20, "b": 50}"#)
        dolphin = dolphin.replacingOccurrences(of: #""preferred": "cpuAndGPU""#, with: #""preferred": "all""#)
        let dm = try? JSONDecoder().decode(AudioAlignModelMetadata.self, from: Data(dolphin.utf8))
        expectEqual(dm?.onsetBiasMs, 35, "音频对齐 metadata: 分数据集的偏差取平均(Dolphin 20 / 50 → 35)")
        expectEqual(dm.map { AudioAlignModelStore.computeUnits($0) == .cpuAndGPU }, true,
                    "音频对齐 metadata: CTC 没测过(all)时不放 ANE(17 档形状首次编译太慢)")
    }

    // ---- npy ----
    do {
        let a = NpyArray(shape: [2, 3], values: [1, 2, 3, 4, 5, 6.5])
        let b = try? NpyArray.parse(a.encoded())
        expectEqual(b, a, "音频对齐 npy: float32 C 顺序往返(测试向量、前端常量表)")
    }
}

/// 穷举 T 帧上所有合法 CTC 路径(blank = 0)的最大对数后验和。
private func bruteForceCTC(_ lp: [Float], T: Int, V: Int, targets: [Int]) -> Float {
    var ext = [0]
    for t in targets { ext += [t, 0] }
    let S = ext.count
    var best = -Float.infinity
    func walk(_ t: Int, _ s: Int, _ acc: Float) {
        let score = acc + lp[t * V + ext[s]]
        if t == T - 1 {
            if s == S - 1 || s == S - 2 { best = max(best, score) }
            return
        }
        for next in [s, s + 1, s + 2] where next < S {
            if next == s + 2 && (ext[next] == 0 || ext[next] == ext[s]) { continue }
            walk(t + 1, next, score)
        }
    }
    walk(0, 0, 0)
    if S > 1 { walk(0, 1, 0) }
    return best
}

/// 假的 CTC 模型:`peaks` 里每个 (帧, 词表 id) 那一帧几乎确定是这个 token,其余帧几乎确定是 blank。
private final class ScriptedCTCModel: CTCAcousticModel {
    let modelID = "scripted"
    let vocabulary: CTCVocabulary
    let frameSeconds: Double
    var onsetBiasMs: Double = 0
    let frames: Int
    var peaks: [(Int, Int)] = []

    init(vocabulary: CTCVocabulary, frameSeconds: Double, frames: Int) {
        self.vocabulary = vocabulary
        self.frameSeconds = frameSeconds
        self.frames = frames
    }

    func emissions(audio: [Float], tokens: [Int], wildcard: Bool) throws -> CTCEmissions {
        let V = vocabulary.count
        var full = [Float](repeating: log(1e-4), count: frames * V)
        for t in 0..<frames { full[t * V + vocabulary.blank] = log(0.99) }
        for (t, id) in peaks {
            full[t * V + vocabulary.blank] = log(1e-4)
            full[t * V + id] = log(0.99)
        }
        return full.withUnsafeBufferPointer {
            CTCEmissions.gather(full: $0.baseAddress!, frames: frames, vocabSize: V, blank: vocabulary.blank, tokens: tokens,
                                wildcard: wildcard, frameSeconds: frameSeconds)
        }
    }
}

/// 可复现的伪随机数(SplitMix64),穷举测试用。
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}


/// 假的「一首歌」:6 行,每行两个字;每个字是一段 150 ms 的正弦,频率按字区分(假 CTC 模型靠频率认字)。文本时间
/// 3000 + 4000·i ms,真实起音早 600 ms。48 kHz 立体声按 10 ms 一块喂进流程,锚点按块的主机时刻外推。分离器用恒等网络。
@MainActor
private func runSyntheticSession(seekAtMs: Double?) -> (realtimeMs: Double?, seeks: Int, full: AlignSession.FullSongOutcome) {
    let chars = Array("一二三四五六七八九十甲乙").map(String.init)
    let freqs = (0..<chars.count).map { 500.0 + 150.0 * Double($0) }
    let vocab = CTCVocabulary(tokens: ["<blank>", "<unk>"] + chars, blank: 0, wordDelimiter: nil, style: .pieces)
    let model = ToneCTCModel(vocabulary: vocab, frequencies: freqs)
    let engine = AlignEngine(model: model, appliesBias: false)
    var lines: [AlignLineInput] = []
    for i in 0..<6 {
        let start = 3000 + 4000 * Double(i)
        lines.append(AlignLineInput(key: "L\(i + 1)", syllables: [AlignSyllableText(text: chars[2 * i] + chars[2 * i + 1])],
                                    priorStartMs: start, priorEndMs: start + 1200))
    }
    let durationMs = 27000.0
    let rate = 48000.0
    let total = Int(durationMs / 1000 * rate)
    // 一层很轻的伴奏(60 Hz):行与行之间不是数字静音(全 0 的块按暂停时的空缓冲处理,不进时间轴)。
    var song = (0..<total).map { Float(0.002 * sin(2 * Double.pi * 60 * Double($0) / rate)) }
    for i in 0..<6 {
        for k in 0..<2 {
            let onset = 3000 + 4000 * Double(i) - 600 + 500 * Double(k)
            let f = freqs[2 * i + k]
            let a = Int(onset / 1000 * rate), n = Int(0.15 * rate)
            for j in 0..<n where a + j < total { song[a + j] += Float(0.4 * sin(2 * Double.pi * f * Double(j) / rate)) }
        }
    }
    let session = AlignSession(config: .init(trackKey: "t", lines: lines, durationMs: durationMs, fullSong: true), engine: engine) {
        MDXSeparator(model: IdentityMDXModel())
    }
    var realtime: Double?
    let block = 480
    var pos = 0
    var hostNs: UInt64 = 1_000_000_000
    var jumped = false
    // 每 25 块(0.25 s)取一次,跟工作队列的节拍一样。
    while pos < total {
        var blocks: [AlignCaptureRing.Block] = []
        var plane: [Float] = []
        for _ in 0..<25 where pos < total {
            var start = pos
            if let seek = seekAtMs, !jumped, Double(pos) / rate * 1000 >= seek {
                // 往回跳 5 s:采样时刻接着走,播放位置倒回去。
                jumped = true
                start = pos - Int(5 * rate)
            }
            let n = min(block, total - pos)
            blocks.append(.init(sampleTime: Double(pos) + 10_000, hostTime: hostNs, frames: n))
            plane.append(contentsOf: song[start..<(start + n)])
            if jumped { pos = start + n } else { pos += n }
            hostNs += UInt64(Double(n) / rate * 1e9)
        }
        var idx = 0
        var songMsList: [Double] = []
        // 这一批每块的播放位置(跳转之后接着新位置往前走)。
        var cursor = Double(pos - plane.count) / rate * 1000
        for b in blocks {
            songMsList.append(cursor)
            cursor += Double(b.frames) / rate * 1000
        }
        let events = session.ingest(blocks: blocks, planes: [plane, plane], sampleRate: Int(rate)) { _ in
            defer { idx += 1 }
            return .init(songMs: songMsList[min(idx, songMsList.count - 1)], rate: 1, playing: true)
        }
        for e in events {
            if case .realtime(let ms, _, _) = e { realtime = ms }
        }
    }
    let full = session.finishFullSong()
    let seeks = session.seeks
    session.discard()
    return (realtime ?? session.realtimeOffsetMs, seeks, full)
}

/// 恒等的 MDX 网络:分离器原样交回输入的谱(只去掉最低 3 个 bin 和 17.6 kHz 以上)。
final class IdentityMDXModel: MDXSpectrogramModel {
    func predict(_ spec: [Float]) throws -> [Float] { spec }
}

/// 假的 CTC 模型:每 40 ms 一帧,用 Goertzel 量每个字对应频率的能量,最强的那个超过门限就认成那个字,否则 blank。
final class ToneCTCModel: CTCAcousticModel {
    let modelID = "tone"
    let vocabulary: CTCVocabulary
    let frameSeconds = 0.04
    let onsetBiasMs = 0.0
    let frequencies: [Double]

    init(vocabulary: CTCVocabulary, frequencies: [Double]) {
        self.vocabulary = vocabulary
        self.frequencies = frequencies
    }

    func emissions(audio: [Float], tokens: [Int], wildcard: Bool) throws -> CTCEmissions {
        let hop = 640
        let frames = max(1, audio.count / hop)
        let V = vocabulary.count
        var full = [Float](repeating: log(1e-4), count: frames * V)
        for t in 0..<frames {
            let seg = audio[(t * hop)..<min(audio.count, t * hop + hop)]
            var best = -1
            var bestPower = 0.0
            for (k, f) in frequencies.enumerated() {
                let w = 2 * Double.pi * f / 16000
                var s1 = 0.0, s2 = 0.0
                for x in seg {
                    let s0 = Double(x) + 2 * cos(w) * s1 - s2
                    s2 = s1
                    s1 = s0
                }
                let power = s1 * s1 + s2 * s2 - 2 * cos(w) * s1 * s2
                if power > bestPower { bestPower = power; best = k }
            }
            if best >= 0, bestPower > 100 {
                full[t * V + 2 + best] = log(0.98)
            } else {
                full[t * V + vocabulary.blank] = log(0.98)
            }
        }
        return full.withUnsafeBufferPointer {
            CTCEmissions.gather(full: $0.baseAddress!, frames: frames, vocabSize: V, blank: vocabulary.blank, tokens: tokens,
                                wildcard: wildcard, frameSeconds: frameSeconds)
        }
    }
}
