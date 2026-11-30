# 对齐模型的 Core ML 版本：接口、前端、精度与速度

> **日期**：2026-11-29　**分支**：lyrics-rewrite　**机器**：Apple M3 Max / 36 GB / macOS 27.3
>
> 这份文档是 Swift 侧的**唯一接口依据**：模型文件、`metadata.json` 字段、前端（STFT / fbank / 波形归一化）放在哪里、怎么算、测试向量在哪，以及转换后的精度和速度。为什么选这几个模型见 `eval-results.md`；转换管线见 `scripts/audio-align/README.md`。
>
> 文中不引用任何歌词；评测数据只在本地用于算指标。

## 0. 结论

| 模型 id | 类型 | 文件（默认 FP16） | 首选计算单元 | 速度（M3 Max） | Core ML 与原模型的差异（真实音频） | 端到端（评测主协议 SEG，≤0.3 s 命中） |
|---|---|---|---|---|---|---|
| `mdx-voc-ft` | separator | 33.5 MB | `cpuAndNeuralEngine` | 每块（5.92 s）74 ms；4 分钟 4.1 s | 分离结果的 SNR：ANE 62.8 dB，GPU 64.1 dB | 和 audio-separator 的输出相比 62–65 dB |
| `dolphin-base-ctc` | ctc（zh；yue/ja/ko 未测） | 150 MB（int8 版 76 MB） | `cpuAndGPU` | 每 10 s 17 ms；4 分钟 0.8 s | log-prob 平均差：GPU 0.013；argmax 一致 99.99% | 99.61%（评测 99.56%），17 首全部 |
| `wav2vec2-large-960h-lv60-self` | ctc（en） | 631 MB | **只用 `cpuAndGPU`** | 每 10 s 57 ms；4 分钟 2.4 s | GPU 平均差 0.009；**ANE 会溢出** | 95.50%（评测 95.54%），20 首全部 |
| `wav2vec2-base-960h` | ctc（en，省空间） | 189 MB | `cpuAndGPU` | 每 10 s 22 ms；4 分钟 0.9 s | GPU 平均差 0.033（相关项 0.015） | 92.62%（评测 92.71%），20 首全部 |

1. **转换没有带来可测的精度损失**。在评测用过的全部歌曲上（英语 20 首、普通话 17 首），整条 Core ML 流水线（MDX 分离 + CTC + Viterbi）的端到端指标和原始 Python 流水线一致，差别都在 ±0.1 个百分点以内（§7.2）。
2. **计算单元有讲究**（`metadata.compute_units.preferred` / `avoid`）：
   - **MDX 用 ANE**：每块 74 ms，峰值 0.6 GB，端到端和 GPU 一致。
   - **三个 CTC 模型都用 GPU**。
   - wav2vec2-large 在 ANE 上会 FP16 溢出，算出来的结果是错的。
   - Dolphin 和 wav2vec2-base 在 ANE 上虽然能算对，但慢 8–22 倍，峰值内存 4–6 GB，每次加载都要约 4.5 s。
   - `.all` 可能把层放到 ANE 上，CTC 模型都不要用。
   - 所有模型在 `cpuOnly` 下都明显不准（CPU 上 FP16 累加），只能当兜底。
3. **8 bit 权重**：
   - Dolphin（全部层量化）以及两个 wav2vec2（只量化 linear 层）的端到端指标和 FP16 一致，作为**可选、非默认**变体安装：76 / 329 / 104 MB。
   - 代价是 GPU 推理慢 2.6 / 12 / 6.7 倍（权重在运行时解量化），所以只适合"省下载体积"。
   - MDX 的 int8 会多出一首整首崩溃的英语歌，只能省 17 MB，不安装（§7.3）。
4. **前端都放在 Swift 里**：MDX 的 STFT/iSTFT/分块交叉淡化、Dolphin 的 log-mel、wav2vec2 的归一化，都附了 numpy 参考实现和测试向量。只有 Dolphin 的全局 MVN 放在图里（§3、§4）。
5. **App 侧的简化已验证**：分离器输入不做峰值归一化、人声乘 1、`(L+R)/2` 下混、普通多相重采样，端到端指标和评测一致（§7.2 的 `app-natural`）。

## 1. 安装位置与目录结构

```
~/Library/Application Support/io.github.ding113.cantilena/models/audio-align/
  manifest.json                      已安装模型清单（§2.4）
  <model-id>/
    metadata.json                    §2 的 schema
    <model-id>.mlpackage             默认变体（FP16）
    <model-id>-int8.mlpackage        仅三个 CTC 模型：可选的 8 bit 权重变体（default: false，推理更慢，§7.3）
    tokenizer.json                   仅 dolphin-base-ctc：单字回退表 + unigram 分数（§5.3）
    frontend/*.npy                   前端常量表（float32，C 顺序）
    testvectors/index.json + *.npy   测试向量（§6）
    LICENSE                          上游许可原文（含来源 URL 和 sha256）
    ATTRIBUTION.md                   出处、署名要求、修改说明、源文件 sha256
```

- 装的是 **`.mlpackage`**。App 首次使用时用 `MLModel.compileModel(at:)` 编译成 `.mlmodelc`，缓存到 Caches，缓存键用 `variants[].sha256_tree`。
- 由 `scripts/audio-align/install.py` 生成。重新安装是原地覆盖，路径和文件名不变。

## 2. `metadata.json` schema（`schema_version = 1`）

时间单位是秒，除非字段名带 `_ms` / `_samples`。

### 2.1 公共字段

| 键 | 说明 |
|---|---|
| `schema_version` | 1 |
| `id` / `kind` / `name` | `kind` ∈ `separator`、`ctc` |
| `languages` / `languages_evaluated` | BCP-47 主标签（`zh`、`yue`、`ja`、`ko`、`en`）；后者是本地实测过的语言 |
| `sample_rate` / `channels` | 前端要求的输入：分离器 44100 / 2，CTC 16000 / 1 |
| `variants[]` | `name`（`fp16`/`int8`）、`file`、`weights`、`compute_precision`、`size_bytes`、`sha256_tree`、`default`、`parity`（`testvector_vs_reference`、`realaudio_vs_reference`、`e2e`）、`bench` |
| `coreml` | `format = mlprogram`、`minimum_os = macOS 14`、`spec_version = 8`、`coremltools`、`torch`、`compile` |
| `compute_units` | `preferred`（`cpuAndGPU` / `cpuAndNeuralEngine` / `all`）、`avoid`（{单元: 原因}）、`cpu_only`（说明）、`measured`（§8 的摘要） |
| `inputs[]` / `outputs[]` | `name`、`dtype`（`float32`/`float16`）、`shape`、`shape_policy`（`fixed` / `enumerated` / `follows input`）、`enumerated_shapes`、`default_shape`、`shape_note`、`layout` |
| `frontend` | `location = "swift"`、`in_graph`（放进图里的步骤），其余字段按模型不同，见 §3、§4 |
| `license` | `spdx`、`file`、`attribution_file`、`attribution_required`、`notes` |
| `source` | `url`、`revision`、`files[]`（`name`、`url`、`sha256`、`size_bytes`）、上游实现信息 |
| `testvectors` | `{"dir": "testvectors", "index": "testvectors/index.json"}` |
| `conversion` | 转换脚本、日期、参数量 |

### 2.2 CTC 专用：`framing` 与 `ctc`

| 键 | 说明 |
|---|---|
| `framing.stride_ms` / `stride_samples` | wav2vec2 20 / 320；Dolphin 40 / 640 |
| `framing.bucket_samples` / `max_samples` / `bucket_rule` | 32000 / 544000；`N = max(32000, ceil(n/32000)·32000)` |
| `framing.model_input_for_N` / `output_frames_for_N` | 每个 `N` 对应的模型输入长度和输出帧数（直接查表，不用自己算） |
| `framing.valid_frames` | `min(T, ceil(n / stride_samples))`，`n` 是补零前的样本数 |
| `framing.frame_time` | 第 `j` 帧 = `j·stride`（相对窗口起点） |
| `framing.long_audio` | `n > max_samples` 时的分窗拼接规则（§5.5） |
| `ctc.vocab` | 完整词表，下标即 id（Dolphin 4 万多项也直接内联） |
| `ctc.blank_id` / `word_delimiter` / `word_delimiter_id` | 见 §4 |
| `ctc.unit` | `word`（英语）/ `character`（中文） |
| `ctc.text_normalization` / `wildcard` / `viterbi` | §5 |
| `ctc.calibration` | 已知系统偏差（ms，模型偏晚），可选减掉 |
| `ctc.tokenizer_file` | Dolphin 是 `tokenizer.json`，其余为 null |

### 2.3 分离器专用：`frontend.stft` / `istft` / `chunking` / `gain` / `output`（§3）

### 2.4 `manifest.json`

```json
{"schema_version": 1, "generated": "...", "root": "models/audio-align",
 "models": [{"id": "...", "kind": "ctc", "languages": ["zh", "yue", "ja", "ko"], "dir": "dolphin-base-ctc",
             "default_variant": "fp16", "variants": ["fp16", "int8"], "size_bytes": 0,
             "metadata": "dolphin-base-ctc/metadata.json", "metadata_sha256": "..."}]}
```

## 3. 分离器 `mdx-voc-ft`：前端全部在 Swift

模型就是 UVR 的 ONNX 网络（TFC-TDF U-Net，1,668 万参数），用原始权重逐算子重建成 PyTorch 再转换。图里**没有**任何额外步骤。下面每一条都和 audio-separator 0.48.0（评测用的版本）逐行核对过，numpy 参考实现见 `aa_frontends.py` 的 `mdx_stft` / `mdx_istft` / `mdx_demix`。

- **输入音频**：44.1 kHz 立体声 float32，范围 [-1, 1]。
  - 48 kHz 的采集要先重采样到 44.1 kHz：模型的频率轴按 44.1 kHz 定义，3072 个 bin 对应 0–17.6 kHz。
  - 单声道复制成两个声道。
- **STFT（每个块、每个声道分别做）**
  - `n_fft = 7680`，`hop = 1024`。
  - 窗是**周期** Hann：`w[n] = 0.5 − 0.5·cos(2πn/7680)`（`frontend/stft_window.npy`）。
  - `center`：两端各做 3840 点**反射**填充（numpy `reflect`，不含边界点）。
  - 不归一化，取单边谱：`X[k] = Σ x[n]·w[n]·e^{−2πikn/7680}`。
  - 一块 = 261120 个样本 = 256 帧。只保留 bin 0…3071，**再把 bin 0、1、2 置零**。
  - 布局：`mix_spec[0, c, f, t]`，`c` 依次是 `L.re, L.im, R.re, R.im`。
  - vDSP：7680 = 15·2⁹，`vDSP_DFT_zrop` 支持这个长度；vDSP 实数正变换的输出是 DFT 的 2 倍，要乘 0.5。
- **模型**：`vocals_spec = model(mix_spec)`，输出就是人声复数谱（布局相同），**不是掩码**。
- **iSTFT（每个块）**
  - bin 3072…3840 补零，组成 `L = c0 + i·c1`、`R = c2 + i·c3`。
  - 逆单边 DFT（7680 点；bin 0 和 bin 3840 的虚部忽略），乘同一个周期 Hann 窗，按 hop 1024 重叠相加。
  - 除以窗平方的重叠和（`frontend/istft_envelope.npy`，已去掉两端各 3840 点），得到每声道 261120 个样本。
- **分块与交叉淡化**（`overlap = 0.25`，不做 denoise）：

```
trim = 3840; chunk = 261120; gen = 253440; step = 195840
mixture = [0]*trim ++ mix ++ [0]*(gen + trim − len % gen)
for start in range(0, len(mixture), step):
    m = min(chunk, len(mixture) − start)
    y = iSTFT(model(STFT(mixture[start:start+m] 末尾补零到 chunk)))
    win = np.hanning(m)            # 对称 Hann，两端为 0；最后一块 m 可能小于 chunk
    result[start:start+m]  += y[:m] * win
    divider[start:start+m] += win
out = (result / divider)[trim : trim + len(mix)]
```

- **增益**：
  - 评测（audio-separator 0.48.0）的做法：峰值 > 0.9 就先把 mix 缩到 0.9，分离结果乘回原峰值，写文件前再压到 ≤ 0.9。人声**没有**乘 `compensate = 1.021`。
  - 总效果是人声 ≈ 原电平 × `min(峰值, 0.9)`，每首歌一个常数。
  - **App 里不做任何峰值归一化，也不乘 `compensate`**。端到端已验证（§7.2 `app-natural`）。
- **交给 CTC**：人声 `(L + R)/2` → 重采样到 16 kHz。评测用的是 ffmpeg 默认参数，验证时用的是 scipy 多相滤波（`resample_poly(160, 441)`），两者结果一致。`AVAudioConverter` 就可以。
- **实时用法**：一块 5.92 s，步长 4.44 s。10 s 的实时窗口需要 2–3 块；块的计算时间见 §8。评测的 RT 协议是从整首分离结果里切窗口，不是逐窗分离。

## 4. CTC 模型

| | wav2vec2-large-960h-lv60-self | wav2vec2-base-960h | dolphin-base-ctc |
|---|---|---|---|
| 来源 | HF facebook（Apache-2.0） | torchaudio `WAV2VEC2_ASR_BASE_960H`（fairseq，MIT）；**不是** HF 同名模型 | ModelScope DataoceanAI（Apache-2.0）；只含 encoder + CTC 头（7,400 万参数） |
| 输入 | `audio` float32 [1, N] | `audio` float32 [1, N] | `fbank` float32 [1, T_in, 80]，`T_in = 1 + N/160` |
| 形状档位 | `N` = 32000·k，k = 1…17（2–34 s） | 同左 | `T_in` = 201, 401, …, 3401 |
| 前端（Swift） | 在补零**前**的 `n` 个样本上算均值和总体方差，`(x − mean)/sqrt(var + 1e-7)`，再末尾补零到 `N` | **不做归一化**，原样波形，只末尾补零 | 先把波形末尾补零到 `N`，再算 log-mel（见下） |
| 图里 | 网络 + `log_softmax` | 网络 + `log_softmax` | 全局 MVN + encoder + CTC 头 + `log_softmax` |
| 输出 | `log_probs` float32 [1, T, 32]，`T = (N − 400)//320 + 1` | `log_probs` float32 [1, T, 29]，同左 | `log_probs` **float16** [1, T, 40002]，`T = ((T_in − 1)//2 − 1)//2` |
| 例：10 s | N 160000 → T 499 | 同左 | T_in 1001 → T 249 |
| blank / 分隔符 | `<pad>`=0；`\|`=4 | `-`=0；`\|`=1 | `<blank>`=0；无 |
| 帧距 | 20 ms | 20 ms | 40 ms |
| 首选计算单元 | **`cpuAndGPU`（必须）** | 见 §8 | 见 §8 |

**Dolphin 的 log-mel**（ESPnet `DefaultFrontend`，float32）：

1. 16 kHz 单声道 [-1, 1] 波形，**不**乘 32768；先末尾补零到 `N`。
2. 两端各 256 点反射填充；帧长 512、帧移 160，第 `t` 帧取填充后信号的 `[160t, 160t + 512)`。
3. 窗：400 点**周期** Hann 居中放进 512 点（前后各 56 个 0），即 `frontend/stft_window.npy`。
4. 512 点实数 FFT 的功率谱 `re² + im²`，共 257 bin（vDSP `zrip` 输出是 2 倍，功率要除以 4）。
5. `mel = power · M`，`M` 是 `frontend/mel_filterbank.npy` [257, 80]（librosa Slaney，0–8 kHz）。
6. `fbank = ln(max(mel, 1e-10))`。
7. 全局 MVN 在**图里**做，`metadata.frontend.global_mvn` 的 mean/std 只作参考。

**为什么前端放在 Swift**：

- **MDX**：把 7680 点 STFT 做成卷积太大（光 DFT 矩阵就上亿个参数），vDSP 做起来简单而且精确。
- **Dolphin**：`1e-10` 的下限在 FP16 里会下溢，`ln` 得到 −∞，补零段的特征就和评测对不上了。
- **wav2vec2-large**：均值和方差只能在补零**前**的样本上算，而图只能看到补零后的输入。

## 5. 文本 → token、通配列与 Viterbi（与评测一致）

### 5.1 英语（两个 wav2vec2）

1. 歌词按空白切成词。每个词只保留 Unicode 类别为 `L*`、`N*` 的字符和 ASCII 撇号 U+0027；清洗后为空的词不参与对齐。注意 U+2019（`’`）也会被删掉，评测就是这样做的；先把它换成 U+0027 也许更好，但没测过。
2. `lowercased()` → NFKD → 去掉 combining class ≠ 0 的标量。每个标量查表 `{lowercase(k): id}`（`k` 取词表里所有单字符项），查不到就走通配列。数字、`ß`、非拉丁字母都走通配列。
3. 相邻词之间插 `|`；窗口开头和结尾都不插。
4. 例子见 `testvectors/text_cases.json`：`naïve` → n a i v e，`don’t` → dont，`R2D2` → r ? d ?，`İstanbul` → istanbul。

### 5.2 中文（Dolphin）

- 每个汉字是一个单元。评测只对齐 U+4E00–U+9FFF 和 U+3400–U+4DBF，行里的其他字符不参与对齐。
- 查找顺序：`vocab[ch]` → `vocab["▁" + ch]` → `tokenizer.json` 的 `char_fallback[ch]` → 通配列。`char_fallback` 是 SentencePiece 对单字的结果，主要是 NFKC 兼容字和全角字母，共 1,062 个。
- 汉字之间**没有**分隔符。
- 覆盖率：U+4E00–U+9FFF 的 20,992 个字里有 12,286 个在词表里，其余（多为生僻字）走通配列；平假名 87/93、片假名 90/96、韩文音节 3,389/11,172 在词表里（逐区间的统计在 `metadata.ctc.text_normalization.coverage`）。
- `ctc.vocab` 是 `units.txt` 的顺序，**不是** SentencePiece 的内部 id。词表里有一些多字词条，但评测仍然逐字对齐。

### 5.3 `tokenizer.json`

- `char_fallback`：`{字符: [id, ...]}`。
- `pieces`：`[[piece, unigram 分数, units.txt id], ...]`，共 38,173 个普通 piece。
- 用途：中英混排行里的拉丁词，对 `"▁" + NFKC(word)` 做 unigram Viterbi（取分数和最大的切分），结果和 SentencePiece 一致。贪心最长匹配也可以接受。评测没有覆盖这种情况。

### 5.4 通配列

每帧追加一列 `wild[t] = max_{v ≠ blank} log_probs[t, v]`（WhisperX 的做法）。blank 是第 0 列，所以就是第 1…V−1 列的最大值。

### 5.5 前向分窗（同评测的 `aligners.py`）

- `n ≤ 544000`（34 s）：一次前向。补零到 32000 的整数倍，输出截到 `valid_frames`。
- 更长的音频：
  - 按 30 s 切窗，每窗两侧各带 2 s 上下文（到边界就截断），分别前向；
  - 每窗只保留 `round((a − s0)/stride)` 到 `round((b − s0)/stride)` 这段帧；
  - 再按顺序拼起来。
- 实时窗口（10 s）就是 `N = 160000` 这一档。

### 5.6 Viterbi（`torchaudio.functional.forced_align` 的语义）

- 状态：blank 交错的 `2L + 1` 个状态。
- 转移：留在原状态；前进 1；只有进入一个非 blank、且和前两个状态的 token 不同的状态时，才允许前进 2。
- 终点：最后一个 token 或最后的 blank。
- 可行性：要求 `T_valid ≥ L + 相邻重复 token 的对数`，否则这个任务算失败。
- 时间：
  - token 区间是 `[首帧, 末帧 + 1) × stride`；
  - 一个单元的起点 = 它第一个 token 的起点，终点 = 最后一个 token 的终点；
  - `|` 不属于任何单元。
- 已知偏差（分段协议、分离后、中位有符号误差，模型偏晚）：wav2vec2-large +41 ms，wav2vec2-base +31 ms，Dolphin +20 ms（MIR-1K）/ +50 ms（GTSinger）。

## 6. 测试向量

位置：`<model-id>/testvectors/`，`index.json` 描述每个文件（`file`、`shape`、`stage`、`description`、`tolerance`、`coreml_vs_ref`）。全部是 **float32 C 顺序 `.npy`**；输入都是**合成信号**（谐波 + 共振峰 + 停顿 + 噪声），不含数据集音频。

| 模型 | 文件 | 用途 | 建议容差 |
|---|---|---|---|
| `mdx-voc-ft` | `chunk_in` [2,261120] → `stft_frames` [4,3072,8]（第 0,1,2,100,128,253,254,255 帧，已置零 bin 0–2） | STFT | max_abs ≤ 2e-3 |
| | `roundtrip_out` [2,261120] = iSTFT(STFT(chunk_in))，不过模型 | iSTFT | ≤ 1e-4 |
| | `model_out_frames` [4,3072,8]（ONNX fp32）、`chunk_out` [2,261120] = iSTFT(ONNX 输出) | 模型 | 块 SNR：GPU ≥ 60 dB |
| | `demix_in` [2,308700]（7 s，3 块，最后一块变短）→ `demix_identity_out`（把模型换成恒等映射，只测 DSP）、`demix_ref_out`（ONNX 模型） | 分块交叉淡化 | identity ≤ 1e-4 |
| CTC（三个） | `audio_in` [52800]（3.3 s，故意不是 2 s 的整数倍）→ `frontend_out`（补零到 N = 64000 后的模型输入） | 前端 | wav2vec2 ≤ 1e-5；Dolphin log-mel ≤ 1e-3 |
| wav2vec2 ×2 | `log_probs_ref` [165, V]（PyTorch fp32，已截到 valid_frames） | 模型 | 见 §7.1 |
| Dolphin | `log_probs_ref_cols` [83, 115]（列号在 `index.json`，含 blank 和 Viterbi 用例的目标列）、`log_probs_ref_nonblank_max` [83]、`log_probs_ref_argmax` [83] | 模型 | 见 §7.1 |
| CTC（三个） | `text_cases.json`：文本 → token 的用例，加一个 Viterbi 用例（目标序列、每个 token 的帧区间、单元时间） | 分词、Viterbi | 完全一致 |

## 7. 与原始 Python 模型的精度对照

参考实现：
- CTC 用 PyTorch fp32 CPU，加载方式和评测完全相同（Dolphin 的包装和原始 `_forward_encoder` 的输出逐位相同）。
- 分离器用 ONNX Runtime fp32 CPU EP；我用 ONNX 权重重建的 PyTorch 图和 ONNX Runtime 的差在 3e-4 以内（值域 ±255）。
- 前端：numpy 参考实现和 torch 的差，MDX STFT 3e-5、iSTFT 1e-7、Dolphin log-mel 4e-5。

### 7.1 模型级（真实音频）

CTC：从评测的分离人声里切窗口（6 首 × 2/10/15.3/27/34 s，覆盖 2–34 s 的多个档位）。"相关项"指参考 log-prob > −10 的项。MDX：评测混音里的 12 个 5.92 s 块。

| 模型 / 变体 | CPU_AND_GPU | CPU_AND_NE | CPU_ONLY |
|---|---|---|---|
| MDX FP16（块 SNR，平均） | 64.1 dB | 62.8 dB | 43.6 dB |
| MDX int8 | 36.0 dB | 36.0 dB | 34.9 dB |
| Dolphin FP16：平均差 / 相关项平均差 / 最差窗口最大差 / argmax 一致 | 0.013 / 0.009 / 0.97 / 99.99% | 0.014 / 0.012 / 1.8 / 99.98% | 0.043 / 0.030 / 5.7 / 99.96% |
| Dolphin int8 | 0.074 / 0.066 / 12.7 / 99.83% | 0.074 / 0.065 / 12.9 / 99.88% | 0.085 / 0.072 / 12.1 / 99.88% |
| wav2vec2-large FP16 | 0.009 / 0.010 / 6.3 / 99.96% | **溢出**（测试向量）：最大差约 45,000，argmax 98.8% | 0.11 / 0.12 / 21 / 99.5% |
| wav2vec2-large int8（只量化 linear，已安装） | 0.096 / 0.10 / 18.6 / 99.6% | – | 0.14 / 0.15 / 21 / 99.3% |
| wav2vec2-large int8（全部层，未安装；测试向量） | 0.96 / – / 9.1 / 92.7% | – | – |
| wav2vec2-base FP16 | 0.033 / 0.015 / 3.3 / 99.95% | 0.064 / 0.055 / 9.1 / 99.6% | 0.47 / 0.26 / 8.9 / 98.9% |
| wav2vec2-base int8（只量化 linear，已安装） | 0.19 / 0.15 / 9.8 / 99.0% | – | 0.51 / 0.31 / 10.3 / 98.4% |
| wav2vec2-base int8（全部层，未安装） | 0.35 / 0.34 / 13.5 / 97.1% | – | 0.62 / 0.45 / 13.5 / 97.0% |

- 测试向量（合成输入）上的误差和上表一个量级，每个文件的实测值都写在 `index.json` 的 `coreml_vs_ref` 里。
- CPU_ONLY 明显更差：CPU 上的 FP16 程序是用 FP16 累加的。
- wav2vec2-large 在 ANE 上算出的值是错的，最可能的原因是 LayerNorm 的平方和在 FP16 下溢出。

### 7.2 端到端（分离 + 对齐，评测协议原样）

- 做法：`e2e.py` 直接导入评测的 `common.py`（行先验噪声、分段、实时窗口的种子都相同），用同一套 Viterbi 和计分，和评测的原始预测（`results/raw/*/mdx_*.jsonl`）在同样的歌、同样的任务上比较。
- 计算单元：GPU。
- 变体：
  - `coreml-fp16`：Core ML MDX + Core ML CTC，增益链和 ffmpeg 重采样都照搬评测；
  - `app-natural`：App 的做法，自然增益、`(L+R)/2`、多相重采样；
  - `ctc-int8` / `sep-int8`：只把其中一个模型换成 int8。

**普通话：MIR-1k-partial-align，全部 17 首（2,035 字），Dolphin base**

| 变体 | SEG ≤0.3 s / MAE / 中位 | FS ≤0.3 s / MAE | RT：行首 ≤0.3 s / 3 行后偏移误差 / 误差 ≤0.3 s 的歌 |
|---|---|---|---|
| 评测原始（PyTorch MPS + audio-separator） | 99.56% / 0.0428 / 0.0321 | 99.85% / 0.0389 | 92.9% / 0.020 s / 100% |
| `coreml-fp16` | 99.61% / 0.0425 / 0.0320 | 99.85% / 0.0389 | 92.9% / 0.020 s / 100% |
| `app-natural` | 99.56% / 0.0427 / 0.0320 | 99.90% / 0.0386 | 92.9% / 0.020 s / 100% |
| `ctc-int8`（只换 Dolphin） | 99.51% / 0.0430 / 0.0321 | 99.85% / 0.0390 | 92.9% / 0.020 s / 100% |
| MDX 和 Dolphin 都用 int8 | 99.51% / 0.0433 / 0.0318 | 99.85% / 0.0389 | 91.8% / 0.020 s / 100% |

- 分离出的人声和评测文件相比（按增益对齐）：`coreml-fp16` 中位 64.3 dB（最差 62.4 dB），`app-natural` 52.9 dB（差别来自不同的重采样器和增益），int8 MDX 37.8 dB。

**英语：JamendoLyrics 英语子集，全部 20 首（5,693 词），wav2vec2-large**

| 变体 | SEG ≤0.3 s / MAE / 中位 | FS ≤0.3 s / MAE / 整首崩溃 | RT：行首 ≤0.3 s / 3 行后偏移误差 / 误差 ≤0.3 s 的歌 |
|---|---|---|---|
| 评测原始 | 95.54% / 0.1249 / 0.0495 | 94.29% / 0.505 / 15% | 67% / 0.050 s / 80% |
| `coreml-fp16` | 95.50% / 0.1249 / 0.0496 | 94.29% / 0.500 / 15% | 67% / 0.050 s / 80% |
| `mdx-ane`（MDX 在 ANE 上） | 95.50% / 0.1249 / 0.0496 | 94.31% / 0.498 / 15% | 67% / 0.050 s / 80% |
| `app-natural` | 95.66% / 0.1203 / 0.0494 | 94.34% / 0.512 / 15% | 67% / 0.050 s / 80% |
| `sep-int8`（只换 MDX） | 95.19% / 0.1265 / 0.0496 | 94.55% / 0.504 / **20%** | 67% / 0.050 s / 80% |
| `ctc-int8lin`（只量化 linear 的 wav2vec2-large） | 95.66% / 0.1223 / 0.0492 | 94.40% / 0.501 / 15% | 67% / 0.050 s / 80% |

- 分离出的人声和评测文件相比：`coreml-fp16` 中位 64.8 dB（最差 60.5 dB），int8 MDX 37.8 dB。

**英语：同 20 首，wav2vec2-base**

| 变体 | SEG ≤0.3 s / MAE / 中位 | FS ≤0.3 s / MAE / 整首崩溃 | RT：行首 ≤0.3 s / 3 行后偏移误差 / 误差 ≤0.3 s 的歌 |
|---|---|---|---|
| 评测原始 | 92.71% / 0.1215 / 0.0438 | 92.66% / 0.544 / 20% | 54% / 0.073 s / 70% |
| `coreml-fp16`（GPU） | 92.62% / 0.1219 / 0.0438 | 92.60% / 0.545 / 20% | 53% / 0.073 s / 70% |
| `mdx-ane` | 92.66% / 0.1217 / 0.0438 | 92.62% / 0.543 / 20% | 53% / 0.073 s / 70% |
| `app-natural` | 92.68% / 0.1269 / 0.0438（>1 s 粗错 2.72%，评测 2.34%） | 92.45% / 0.560 / 20% | 52% / 0.073 s / 70% |
| `ctc-int8lin`（只量化 linear） | 92.57% / 0.1237 / 0.0441 | 92.59% / 0.540 / 20% | 54% / 0.073 s / 70% |

- wav2vec2-base 不做输入归一化，所以对 App 的增益/重采样链略微敏感：`app-natural` 下粗错多了 0.4 个百分点，FS 低 0.2 个百分点。wav2vec2-large 自带归一化，没有这个问题。
- 英语 `app-natural` 分离结果和评测文件的 SNR 中位只有 32.5 dB，`mdx-ane` 是 66.1 dB。差别来自重采样器（多相滤波和 swresample 在 8 kHz 附近的过渡带不同）和是否量化成 int16，对 wav2vec2-large 的指标没有影响。

### 7.3 8 bit 权重的取舍

做法：`linear_symmetric` int8，按输出通道量化；小于 2048 个元素的张量仍是 FP16（macOS 14 支持这种格式）。

| 模型 | 量化范围 | 体积 | log-prob / SNR 差（真实音频，GPU） | 端到端 | GPU 每 10 s（FP16） | 结论 |
|---|---|---|---|---|---|---|
| Dolphin | 全部层 | 150 → 76 MB | 平均 0.074，argmax 99.83% | SEG 99.51%（FP16 99.61%），FS、RT 相同 | 44 ms（17 ms） | **可选变体** |
| wav2vec2-large | 只量化 linear | 631 → 329 MB | 平均 0.096，argmax 99.6% | SEG 95.66% / FS 94.40% / RT 相同（FP16 95.50 / 94.29） | 678 ms（57 ms） | **可选变体**（推理慢 12 倍） |
| wav2vec2-base | 只量化 linear | 189 → 104 MB | 平均 0.19，argmax 99.0% | SEG 92.57% / FS 92.59% / RT 54%（FP16 92.62 / 92.60 / 53%） | 148 ms（22 ms） | **可选变体**（推理慢 6.7 倍） |
| wav2vec2-large / base | 全部层 | 317 / 95 MB | argmax 92.7% / 97% | — | — | 不要：卷积特征编码器对量化很敏感 |
| MDX | 全部层 | 33.5 → 16.9 MB | 块 SNR 36 dB（FP16 64 dB） | 英语 SEG 95.19%，FS 多 1 首整首崩溃 | — | **不安装** |

- 所有 int8 变体都是 `default: false`，`variants[].note` 里写明了速度代价。
- 当前系统上，Core ML 在每次推理时都把 int8 权重展开，所以只省磁盘和下载，不省内存，也不更快。
- wav2vec2 只量化 linear 层的配置写在 `convert.py` 的 `INT8_OP_TYPES` 里，`convert.py <id> --only-int8` 可以单独重做量化。

## 8. Core ML 速度（M3 Max，Python coremltools 9.0，FP16）

测法：`bench.py`。

- `.mlpackage` 先编译一次；每个计算单元各起两个新进程，第一个算冷加载，第二个算热加载。
- 耗时取 10 次的中位数（34 s 档取 5 次），只算模型本身，不含前端。
- 整首按 4 分钟算：
  - MDX：55 块；
  - CTC：按 FS 的方式切成 8 个 ≤34 s 的窗口，另测一种按 24 个 10 s 窗口逐个算的。
- 峰值内存是子进程的 peak memory footprint，**其中约 330 MB 是 Python + coremltools 本身**。
- 测量时 Swift 侧暂停了 GPU/ANE 任务，机器负载约 5（其他 CPU 任务）。

**稳态耗时**（ms；括号里是峰值内存）

| 模型 | 计算单元 | 每 10 s 窗口 | 2 s | 20 s | 34 s | 整首 4 min：8×34 s / 24×10 s |
|---|---|---|---|---|---|---|
| dolphin-base-ctc | **GPU** | **17** | 6 | 31 | 52 | **0.82 s** / 0.54 s（1.65 GB） |
| | ANE | 137 | 32 | 339 | 685 | 5.95 s / 3.37 s（4.4 GB） |
| | CPU | 39 | 11 | 80 | 141 | 1.15 s / 0.93 s（1.21 GB） |
| dolphin-base-ctc int8 | GPU | 44 | 15 | 86 | 145 | 1.83 s / 1.28 s |
| wav2vec2-large | **GPU** | **57** | 16 | 112 | 198 | **2.41 s** / 1.64 s（0.86 GB） |
| | CPU | 158 | 42 | 408 | 779 | 6.50 s / 4.05 s（1.04 GB） |
| wav2vec2-base | **GPU** | **22** | 7 | 44 | 77 | **0.91 s** / 0.63 s（0.97 GB） |
| | ANE | 491 | 97 | 1027 | 1942 | 15.3 s / 11.2 s（6.2 GB） |
| | CPU | 68 | 15 | 164 | 317 | 2.66 s / 1.65 s（1.27 GB） |

| 模型 | 计算单元 | 每块（5.92 s） | 单独一个 10 s 窗口（3 块，含 numpy STFT/iSTFT） | 整首 4 min（55 块，只算模型） |
|---|---|---|---|---|
| mdx-voc-ft | **ANE** | **74** | 0.41 s | **4.1 s**（0.62 GB） |
| | GPU | 108 | 0.47 s | 5.4 s（1.37 GB） |
| | CPU | 254 | 0.93 s | 13.9 s（0.90 GB） |

- numpy 版 STFT + iSTFT 每块约 0.06 s；vDSP 应该更快。

**编译与加载**

| 模型 | 编译 `.mlpackage` → `.mlmodelc` | GPU 冷 / 热加载 | ANE 首次加载 / 之后 | GPU 上每个新形状的第一次调用 |
|---|---|---|---|---|
| mdx-voc-ft | 0.07 s | 0.05 / 0.05 s | 1.6 s / 0.02 s | 固定形状；首次调用 0.15 s |
| dolphin-base-ctc | 0.09 s | 0.60 / 0.18 s | 4.7 s / **每次 4.5 s** | 0.14–0.20 s（之后降到稳态） |
| wav2vec2-large | 0.10 s | 1.27 / 0.31 s | 首次编译 15 min 内没完成（不用） | 0.09–0.50 s |
| wav2vec2-base | 0.08 s | 0.60 / 0.13 s | 4.8 s / 每次 4.5 s | 0.05–0.28 s |

结论：

- **MDX 用 ANE**：最快，内存也最少，首次加载 1.6 s 之后就有缓存。
- **三个 CTC 模型都用 GPU**。在 ANE 上它们慢 8–22 倍、内存多好几 GB，17 档形状每次加载都要约 4.5 s。wav2vec2-large 在 ANE 上还算错（§7.1）。
- 实时链路的预算：MDX 每 4.44 s 的新音频算一块（74 ms），CTC 每个 10 s 窗口 17 ms（Dolphin）或 57 ms（wav2vec2-large），都远低于实时。
- GPU 上每个新形状的第一次调用多出 0.1–0.5 s。建议加载后先用 10 s 档跑一次空输入预热；其他档位第一次用到时付一次这个代价。
- int8 在 GPU 上反而更慢（Dolphin 44 vs 17 ms，权重在运行时解量化），只是为了减小下载和磁盘体积。

## 9. 许可

| 模型 | 许可 | 必须做的事 |
|---|---|---|
| `mdx-voc-ft` | MIT（UVR 声明） | **在 App 里署名 UVR 及其开发者**。原文见 `ATTRIBUTION.md` |
| `dolphin-base-ctc` | Apache-2.0（模型卡："Dolphin's code and model weights are released under the Apache 2.0 License"） | 随附 LICENSE；`ATTRIBUTION.md` 写明了修改（只取 encoder + CTC 头、转换格式、加 `log_softmax`），满足 Apache-2.0 §4(b) |
| `wav2vec2-large-960h-lv60-self` | Apache-2.0（HF 模型卡 `license: apache-2.0`） | 同上 |
| `wav2vec2-base-960h` | MIT（fairseq），由 torchaudio（BSD-2-Clause 代码）再分发 | 随附两份许可原文 |

**UVR 的许可原文**（逐字记录）：

- UVR GUI 仓库 README（commit a5f88453，2026-10-06，这是目前**唯一**还在的许可声明）：
  > The **Ultimate Vocal Remover GUI** code is [MIT-licensed](LICENSE).
  > - **Please Note:** For all third-party application developers who wish to use our models, please honor the MIT license by providing credit to UVR and its developers.
- README 链接的 `LICENSE` 文件已经在 2022-12-19 被删除（commit 63a4cb69 "Delete LICENSE"），而 Voc_FT 是 2023-06-22 才上传的。被删前的最后一版（ca61edf1）是标准 MIT："Copyright (c) 2022 Anjok07, Aufr33"。这份原文写进了 `LICENSE`。
- 权重本身所在的 TRvlvr/model_repo（release `all_public_uvr_models`）**没有**任何许可文件。
- 网络结构来自 KUIELab MDX-Net（MIT，Copyright (c) 2020 KINoAI）。
- 结论：按 UVR 的要求，在 App 的"致谢"里署名"Ultimate Vocal Remover (UVR) and its developers"，并附上 MIT 原文。权重没有单独的许可文件，这一点仍是 [部分核实]。

## 10. Swift 侧必须知道的事

1. **计算单元**：
   - 按 `metadata.compute_units.preferred` 选：MDX 用 `cpuAndNeuralEngine`，三个 CTC 模型用 `cpuAndGPU`；
   - `avoid` 里列的单元不要用，`cpuOnly` 只当兜底。
2. **首次加载**：
   - `.mlpackage` → `.mlmodelc` 的编译都在 0.1 s 以内；
   - MDX 的 ANE 首次加载 1.6 s，之后系统会缓存；
   - GPU 上每个新形状的第一次调用多 0.1–0.5 s，建议加载后先用 10 s 档预热（§8）。
3. **Dolphin 输出是 float16**，形状 [1, T, 40002]。MLMultiArray 的最后一维可能被补齐，要用 `strides` 取值；通配列是第 1…V−1 列的最大值。
4. **补零档位必须是 2 s 的整数倍**（不是"最接近的某个大档"）。wav2vec2-base 的 GroupNorm 和 wav2vec2-large 的 attention 都会受补零长度影响，评测的数字就是按这个规则得到的。
5. **增益**：分离器前后都不做峰值归一化（§3）。wav2vec2-large 自带归一化；Dolphin 和 wav2vec2-base 对整体增益不敏感（端到端已验证）。
6. 分离器的块长 5.92 s、步长 4.44 s。实时链路可以按这个节奏流式分离，再从分离结果里切 10 s 的 CTC 窗口。

## 11. 变更记录

- 2026-11-29：初版接口（schema v1）。
- 2026-11-29：
  - Dolphin 的输出形状改为写明 `[1, "T", 40002]`；
  - 加了 `compute_units.avoid` 和 `cpu_only`，以及 `variants[].parity.realaudio_vs_reference` 和 `e2e`；
  - 试过把 wav2vec2-base 的 GroupNorm 统计量保留为 FP32，CPU/GPU/ANE 上都看不出差别，已撤回，仍是纯 FP16。
- 2026-11-29（定稿）：
  - 补了 §7（端到端，含 `mdx-ane`、`app-natural`、int8）和 §8（速度）；
  - MDX 的 `preferred` 改为 `cpuAndNeuralEngine`；
  - Dolphin 和 wav2vec2-base 的 `avoid` 加了 ANE（慢）；
  - 三个 CTC 模型都装了可选的 int8 变体（`default: false`，带 `note`）；
  - MDX 的 `variants[].parity.e2e` 按 CTC 模型列出端到端结果。
- Swift 侧的验证结果（来自 Swift agent）：
  - `lyrimuse --audio-align check` 用本文的测试向量做 13 项检查，全部通过：MDX demix 和 ONNX 相比 64.4 dB，Dolphin argmax 完全一致，Viterbi 区间完全一致；
  - Swift 全链路（Swift MDX 分离 + sinc 重采样 + CTC + Viterbi）在 MIR-1K 上：SEG 99.51%（评测 99.56%），MAE 0.0429 s；RT 3 行后偏移误差 0.020 s，所有歌都在 0.3 s 以内。
