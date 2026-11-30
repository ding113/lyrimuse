# 用现场音频做逐字对齐：本地模型核实与选型

> **方法**：2026-11-29 做的网络调研。没有下载、也没有运行任何模型。数字都取自所链接的一手页面（仓库、模型卡、论文、官方文档）；二手来源会单独注明。
>
> **标记**：✔ 表示与原表一致。[未核实] 表示没找到可靠来源。[推断] 表示是根据来源推出来的，来源本身没有直说。
>
> **场景**：Lyrimuse 已经能用 Core Audio process tap 拿到播放器的单声道 float32 音频。目标有两个：给没有时间轴、或只有行时间轴的歌词补上字级时间；检查并修正不准的逐字时间。歌曲以普通话、粤语、日语、韩语、英语为主，都是带伴奏的成品混音，上游可能会先做人声分离。
>
> **许可证部分不是法律意见**，只标出风险。

## 结论

这一节只做摘要，每条的来源见括号里标注的章节。

1. **原表错得最多的是体积和许可。**
   - Qwen3-ForcedAligner：BF16 是 1.84 GB，现成最小的是 Core ML INT4（约 630–662 MB），不是 1.2 GB / 450 MB；时间分辨率 80 ms；**对齐器只在语音上评测过**。
   - SOFA 和 HubertFA：都没有公开精度；权重大多没写许可，意味着默认不能再分发；HubertFA 的代码是 Apache-2.0；"SingAlign" 查无此项目。
   - fa-zh 用的是 CIF，不是 CTC；权重许可 HF 和 ModelScope 两处说法冲突。
   - MMS_FA：UINT8 版和 TS/C++ 移植都没找到。
   - stable-ts 已于 2026-05-30 归档。
   - 逐格修正见 §1。
2. **关键证据缺口**：所有候选在**带伴奏的 CJK 流行歌**上都没有公开的逐字精度。
   - 唯一接近的是 Wang 2023（普通话，先用 HT Demucs 分离，MIR-1k 混音 MAE 0.071 s，权重 CC BY 4.0）。
   - 通用语音对齐器碰到歌剧会彻底失效：MMS-FA 7.45 s，WhisperX 34.61 s。
   - 所以无论选哪个，都要先按 §5.5 自建评测（§2.7）。
3. **推荐**（§5）：

   | 场景 | 首选 | 体积 | 延迟 | 许可 |
   |---|---|---|---|---|
   | (a) 一行唱完后离线对齐 | Qwen3-ForcedAligner-0.6B，经 speech-swift 接入；备选是 Dolphin CTC 加 wav2vec2 英语模型 | 按需下载 630–980 MB；备选约 0.2 GB [推断] | M2 Max 上每行约 0.3 s；峰值内存约 1 GB | Apache-2.0 |
   | (b) 近实时跟踪 | CTC 后验 + 开放终点 Viterbi，只解码当前行；模型用 Dolphin base CTC 加 wav2vec2-base-960h | 约 0.2 GB [推断] | 目标 ≤ 300 ms [推断] | Apache-2.0 |
   | (c) 零打包兜底 | macOS 26+ 用 SpeechTranscriber 转写再做文本对齐；macOS 14–15 用 SFSpeechRecognizer 离线识别；最后一层是能量和起音启发式 | 0 | 系统决定 | 系统组件 |

4. **许可底线**（§4）：
   - 默认只用 Apache-2.0、MIT、CC BY 4.0 的权重。
   - MMS_FA（NC）、GTSinger 一系（NC-SA）、没写许可的 SOFA/HubertFA 权重，都不进安装包。
   - SenseVoice 和 fa-zh 的权重许可各有两处说法冲突，拿到书面确认之前只当实验选项。
5. **工程注意**：
   - Lyrimuse 现在最低支持 macOS 14。speech-swift 要 15+；sherpa-onnx 的预编译库在 15 以下有启动崩溃的报告。
   - Qwen3-ForcedAligner 是整段一次性预测：送进"半句音频配整句文本"，结果会出错 [推断]；它也不给置信度。SpeechTranscriber 能给置信度，但不能喂已知歌词。所以实时跟踪要另走 CTC 路线（§5.2）。

---

## 1. 核实后的对比表（原表逐格修正）

### 1.0 修正后的总表

这张表是 1.1–1.6 的摘要，每一格的来源见对应小节。

| 候选 | 架构（核实后） | 实际文件大小 | 语言 | 唱歌 / 伴奏的公开证据 | Apple Silicon 现成路径 | 代码许可 | 权重许可 |
|---|---|---|---|---|---|---|---|
| FunASR fa-zh（TP-Aligner） | CIF 时间戳预测器，**不是 CTC**；38M | `model.pt` 158 MB（FP32） | 普通话 | **无**；只有语音数据，长音频明显退化 | 只有 PyTorch；没找到官方 ONNX | MIT | **两处冲突**：HF 写 FunASR 模型协议 v1.1（没有明写可商用），ModelScope 写 Apache-2.0 |
| stable-ts | Whisper 交叉注意力 + 已知文本 teacher forcing + 静音修正 | 取决于所选 Whisper 模型 | 跟随 Whisper | 几乎没有；只有一次第三方自测（日语说唱、分离人声，**行级** 0.43 s）。作者唯一的音乐建议是先用 Demucs 分离、再开 VAD | Python 的 MLX 后端 | MIT（**2026-05-30 已归档**） | Whisper：MIT |
| SOFA | UNet 骨干 + 词典 G2P + 呼吸检测 | 官方预训练包 203–377 MB | 社区模型：普、日、英、粤、法、闽 | **无分数**，只有定性说法 | ONNX 导出脚本 | MIT | **大多没写许可**；已知一个第三方模型是 CC BY-NC-SA 4.0 |
| HubertFA（"SingAlign" 查无此项目） | HuBERT 特征 + 对齐模型 + 非词音（呼吸）模型 | release 压缩包约 256 MB | 普（拼音）、日（罗马字）、英（CMUdict） | **无分数**；作者自己不推荐自动识别呼吸 | ONNX 推理脚本 | **Apache-2.0**（不是 MIT） | 官方没写；第三方 GTSinger 版是 CC BY-NC-SA 4.0 |
| MMS_FA（ctc-forced-aligner） | wav2vec2 CTC + Viterbi，20 ms 一帧，罗马字母表 | FP32 1.26 GB；第三方 FP16 ONNX 631 MB | 1,130 种（要先罗马化） | 只有歌剧咏叹调上的评测：MAE 7.45 s，PCO 55% | 只有第三方 ONNX | BSD-2-Clause | **CC BY-NC 4.0** |
| Qwen3-ForcedAligner-0.6B | AuT 编码器 + Qwen3-0.6B，非自回归一次预测所有时间槽，**80 ms 分辨率** | BF16 1.84 GB；MLX 4-bit 979 MB；Core ML INT4 约 630–662 MB | 11 种，含中、粤、日、韩、英 | **只评测了语音**，没评测唱歌或 BGM | speech-swift（Swift 包，MLX 和 Core ML 两种后端）；M2 Max 上 RTF 0.015 | Apache-2.0 | Apache-2.0 |

**原表要改的几处**（细节见 1.1–1.6）：

1. **fa-zh 不是"CTC-like"**，是 CIF 发放点。官方没有任何唱歌数据，"干声很好、伴奏弱"属于推测。权重许可 HF 和 ModelScope 两处写的不一样：一处是 FunASR 协议，原文没有"可商用"字样；另一处是 Apache-2.0。
2. **stable-ts 仓库已在 2026-05-30 归档**，不再开发。"对伴奏较鲁棒"没有数据支撑。
3. **SOFA 和 HubertFA 都没有公布精度数字**。HubertFA 的代码是 Apache-2.0，不是 MIT。两者都要求输入拼音或音素，不会从汉字或假名自动 G2P。"社区权重多可商用"找不到依据：多数权重**根本没写许可**，而没写许可意味着默认保留所有权利。
4. **MMS_FA 的 UINT8 ≈317 MB 版本没找到实物**。找到的 ONNX 是 FP16、631 MB。"TS/C++ 移植"也没找到。uroman 会把日语汉字**按汉语拼音**罗马化，问题比原表写的更严重。唯一的唱歌评测是在歌剧咏叹调上做的，MAE 7.45 s，"起音稳"没有依据。
5. **Qwen3-ForcedAligner 的大小全部要改**：BF16 是 1.84 GB，最小的现成 4-bit 是 979 MB（MLX），Core ML INT4 是 630–662 MB。"强抗 BGM"官方没有声明，对齐器的音频类型只写了 Speech。原表漏了两个关键限制：时间分辨率 80 ms，单次最长 5 分钟。

### 1.1 FunASR fa-zh（TP-Aligner）

| 字段 | 原表 | 核实结果 | 来源 |
|---|---|---|---|
| 是否存在 | FunASR（fa-zh / TP-Aligner） | 存在。Hugging Face 上是 `funasr/fa-zh`；README 链接到 ModelScope 的 `damo/speech_timestamp_prediction-v1-16k-offline`。论文里叫 TP-Aligner，配置里的类名是 `MonotonicAligner`。Qwen3-ASR 报告里的基线 "Monotonic-Aligner" 应该就是它 [推断：名字和类名一致，而且只在中文上有分数]。ModelScope 页面靠 JS 渲染，没读到内容 | [fa-zh README][fazh-readme]、[config.yaml][fazh-config]、[FunASR 论文][funasr-paper]、[Qwen3-ASR README][qasr-gh] |
| 版本 / 日期 | — | 权重文件约 3 年没动过（Hub 显示 "almost 3 years ago"）。示例固定 `model_revision="v2.0.4"`。FunASR 当前 README 的模型表里已经没有 fa-zh | [fa-zh 文件列表][fazh-files]、[FunASR README][funasr-readme] |
| 架构 | CTC-like 帧级时间戳预测 | **改**。是 CIF（continuous integrate-and-fire）：一个较小的 SANM 编码器（30 层、320 维），加上 `CifPredictorV3`（转置卷积 + LSTM 上采样，`upsample_times: 3`），由 CIF 权重的发放点算出时间戳。输入是音频加文本。前端是 LFR 6 帧，即 60 ms 一步，上采样 3 倍后约 20 ms [推断] | [FunASR 论文 §3.2][funasr-paper]、[config.yaml][fazh-config] |
| 参数 / 大小 | 75–150 MB（38M） | 38M ✔。`model.pt` 158 MB（FP32 pickle），整个仓库 167 MB。没有官方 ONNX 或量化版 [未核实] | [fa-zh README][fazh-readme]、[文件列表][fazh-files] |
| 语言 | 普通话 + 中英混 | 语言只写了中文。训练数据的说法互相矛盾：HF 写 "5000 hours, Mandarin"，ModelScope 的 README 写约 5 万小时工业数据，元数据又写 60,000 小时。分词器是 `CharTokenizer`，另带 `seg_dict`，所以中英混合大概可用 [推断]。假名和韩文不在支持范围 [推断]。ModelScope 还特别提醒："输入的文字与语音中的内容不匹配时预测可能会不稳定" | [fa-zh README][fazh-readme]、[config.yaml][fazh-config]、[ModelScope API][fazh-ms] |
| 精度 | 干声很好；重伴奏、长拖腔较弱 | **只有语音数据**。工业测试集 AAS 69.3 ms，Kaldi 强制对齐是 60.3 ms。Qwen3 报告的测法：MFA 标注的中文 161.1 ms，人工标注 Raw 49.9 ms；但拼成 300 s 长音频后变成 1742.4 / 410.8 ms。**唱歌和伴奏没有任何公开数据**，原表这一格是 [未核实] 的推测 | [FunASR 论文 表 1][funasr-paper]、[Qwen3-ASR README][qasr-gh] |
| Apple Silicon | 很快 | 官方只有 FunASR 的 Python/PyTorch。没找到 MonotonicAligner 的官方 ONNX 导出，也没找到 sherpa-onnx 支持 [未核实]。38M 理论上很轻，但没有公开的 RTF | [fa-zh README][fazh-readme] |
| 许可 | FunASR 协议，署名可商用 | 代码 MIT。**权重许可两处说法冲突**：HF 卡片写 `license: other`，链到 FunASR 模型协议；ModelScope API 写的是 "Apache License 2.0"。FunASR 模型协议（"FunASR Model Open Source License Agreement" v1.1）的要点：可以使用、复制、修改、分享，但必须注明出处和作者、保留模型名。**协议原文没有出现"商用"字样**，另外有几条需要注意：§3 写着软件"仅供参考与学习"；§4.2 禁止"贬损"；协议可以单方修改；违约自动终止；管辖法律那一格还是占位符。所以原表"署名可商用"只能标 [未核实]：如果以 ModelScope 的 Apache-2.0 为准，问题就不存在了，但需要书面确认以哪一处为准 | [fa-zh README][fazh-readme]、[ModelScope API][fazh-ms]、[MODEL_LICENSE][funasr-license] |

### 1.2 stable-ts（whisper-tiny / base）

| 字段 | 原表 | 核实结果 | 来源 |
|---|---|---|---|
| 是否存在 | stable-ts | 存在：`jianfch/stable-ts`。**2026-05-30 已归档**，README 写着 "Development on this repository is indefinitely paused"。PyPI 最新是 2.19.1（2025-08-16） | [GitHub][st-gh]、[PyPI][st-pypi] |
| 架构 | Whisper 交叉注意力 + DTW | ✔，再补一点：`transcribe()` 的词时间来自交叉注意力加 DTW。`align()` 把已知文本当解码器输入（teacher forcing），按选出的注意力头取时间，默认再用静音抑制修正（看音量，或用 Silero VAD）。`refine()` 会逐段静音音频来微调。时间戳修正这一层也能接其他 ASR | [GitHub][st-gh]、[alignment.py][st-align] |
| 参数 / 大小 | 40–140 MB（39M/74M） | 见 §2.1 的 Whisper 模型大小 | §2.1 |
| 伴奏 | 较鲁棒；快歌会并词 | **没有正式的歌曲基准**。README 唯一针对音乐的建议是 `denoiser="demucs"` 配合 `vad=True`，也就是先把人声分离出来。唯一找到的实测来自另一个工具 lyric-align 的作者：一首日语说唱、用分离后的人声，stable-ts `align()` 20 行全部对上，**行级**平均误差 0.43 s。样本极小，也不是逐字精度。"快歌会并词"[未核实] | [GitHub][st-gh]、[lyric-align][lyric-align] |
| 语言 | 90+，不需要 G2P | 不需要 G2P ✔。`align()` 对 `zh/ja/th/lo/my` 不按空格切词，但 **`yue` 不在这个集合里**：粤语要按 `zh` 传，或者先逐字加空格 [推断] | [alignment.py][st-align] |
| 运行时 | 中等 | 只有 Python。后端可选 openai-whisper、faster-whisper、HF Transformers、**MLX Whisper**（Apple Silicon）。没有 Swift 或 C++ 版；同样的思路可以在 WhisperKit 或 whisper.cpp 上自己实现，见 §2.1 | [GitHub][st-gh] |
| 许可 | MIT | 代码 MIT ✔。权重就是 Whisper 的，见 §2.1 | [PyPI][st-pypi] |

另有一篇相关研究（语音，不是歌）：Whisper 里有一部分注意力头能精确跟踪词的时间；改用字符做 teacher forcing 后，在 20–100 ms 的严格容差下比以往方法准（ASRU 2025）。这支持"已知文本强制解码 + 选头"的做法 [Yeh et al.][whisper-internal]。

### 1.3 SOFA（qiuqiao/SOFA）

| 字段 | 原表 | 核实结果 | 来源 |
|---|---|---|---|
| 是否存在 | SOFA | 存在，全称 Singing-Oriented Forced Aligner。最新 release 是 v1.0.3（2024-08-04），之后没有新版本；仓库没有归档 | [GitHub][sofa-gh]、[releases API][sofa-rel] |
| 架构 | UNet / ConvNeXt | 骨干目录只有 `unet.py`，block 目录里有 conformer、resnet、attention 等，**没看到 ConvNeXt**，这一格要部分修正。另有呼吸（AP）检测模块，以及 `-m` 匹配模式 | [backbone 目录][sofa-backbone]、[block 目录][sofa-block]、[releases][sofa-rel] |
| 大小 | 50–120 MB | 官方预训练包：v0.0.1 普通话模型 203 MB；v1.0.1 的普通话和多语种预训练包各约 377 MB，都是 ckpt，已经去掉优化器。导出成 ONNX 之后多大 [未核实] | [releases API][sofa-rel] |
| 语言 / G2P | 每种语言一套权重 + G2P | ✔。`.lab` 里是文本，经 G2P 转音素：默认用 `DictionaryG2P` 加 `opencpop-extension` 词典，也就是拼音音节到音素；G2P 可以换。社区分享的模型有普通话 4 个、日语 3 个、英语 2 个、粤语 1 个，另有法语和闽南语各 1 个；**没有韩语** | [GitHub][sofa-gh]、[模型分享区][sofa-models] |
| 精度 | 拖腔很准，需要干声 | README 只说比 MFA "Better performance / Faster"。它定义了边界误差指标，但**没公布任何分数**，所以 [未核实]。"需要干声"是从训练数据（干声歌声库）推出来的 [推断] | [GitHub][sofa-gh] |
| 运行时 | ONNX，快 | 有 `export_onnx.py` 和 `onnx_infer.py`，文档要求装 `onnxruntime-gpu`。没有速度数据 | [GitHub][sofa-gh] |
| 许可 | 代码 MIT；社区权重多可商用 | 代码 MIT ✔。**release 和分享帖里的权重基本没写许可**。能查到许可的第三方 SOFA 模型 `Silasimo/SOFA-combined` 是 CC BY-NC-SA 4.0，理由是要跟 GTSinger 和 SynthGT 的许可一致。"多可商用"→ [未核实]，而且大概率不成立，见 §4 | [releases API][sofa-rel]、[SOFA-combined][sofa-combined] |

### 1.4 HubertFA（原表合写的 "SingAlign" 查无此项目）

| 字段 | 原表 | 核实结果 | 来源 |
|---|---|---|---|
| 是否存在 | HubertFA / SingAlign | HubertFA 存在：`wolfgitpr/HubertFA`，自述是 "Hubert-based Forced Aligner"，基于 SOFA 和 FoxBreatheLabeler。**没找到叫 "SingAlign" 的项目** [未核实] | [GitHub][hfa-gh] |
| 版本 / 日期 | — | v0.0.7（2025-12-30），v0.0.6（2025-12-17），v0.0.5（2025-12-08） | [releases API][hfa-rel-api] |
| 架构 | HuBERT 编码器 + 对齐头 + 呼吸头 | 大体 ✔，但是**两个独立训练的模型**：FA 模型做对齐，推理时要给音素序列；NLL 模型识别呼吸等非词音（AP/EP），不需要标签。编码器是 HuBERT，具体哪个 checkpoint 没写，参考文献里有 chinese-hubert | [GitHub][hfa-gh] |
| 大小 | 约 430 MB（量化 ONNX 约 150 MB） | 每个 release 只有一个 zip，约 256 MB（v0.0.7 是 256,589,553 字节）。里面有什么 [未核实]。"430 MB / 150 MB"都 [未核实] | [releases API][hfa-rel-api] |
| 语言 / G2P | 中、英、日、粤，自动 G2P | CLI 的 `--language` 可选 zh、ja、en、yue。但 release 说明里的语言只有普通话（拼音）、日语（罗马字）、英语（`ds_cmudict-07b`），**没看到粤语权重**。G2P 默认走词典，`.lab` 里要写拼音或音素，**不会从汉字或假名自动转** | [GitHub][hfa-gh]、[releases][hfa-rel] |
| 精度 | 边界最好，含呼吸 | 没有公开分数。三个 release 都写着自动识别 AP/EP "not recommend"，所以"含呼吸最好"这一格不成立，或者至少是 [未核实] | [releases][hfa-rel] |
| 运行时 | 有 ONNX 脚本 | ✔ `onnx_infer.py`，README 标为推荐方式。没有速度数据 | [GitHub][hfa-gh] |
| 许可 | 代码 MIT；部分权重 CC BY-NC-SA | **代码是 Apache-2.0**。官方 release 的权重没写许可。第三方 `Silasimo/HubertFA-GTSinger` 是 CC BY-NC-SA 4.0 ✔，这条只对一部分权重成立 | [GitHub][hfa-gh]、[releases API][hfa-rel-api]、[HubertFA-GTSinger][hfa-gts] |

### 1.5 MMS_FA ONNX（ctc-forced-aligner）

| 字段 | 原表 | 核实结果 | 来源 |
|---|---|---|---|
| 是否存在 | MMS_FA ONNX（ctc-forced-aligner） | `MahmoudAshraf97/ctc-forced-aligner` 是个 Python 包，默认模型是 `MahmoudAshraf/mms-300m-1130-forced-aligner`，即 torchaudio MMS_FA 转成的 HF 格式。README **已经不提 ONNX**。第三方 ONNX 有两个：`tatsu020/mms-300m-fa-onnx`（FP16，做给免费卡拉 OK 练习 App UtaLog 用）和 `deskpai/ctc_forced_aligner` | [GitHub][cfa-gh]、[HF 模型][mmsfa-hf]、[FP16 ONNX][mmsfa-onnx]、[deskpai][deskpai] |
| 版本 / 日期 | — | GitHub 上没有 release，日期 [未核实] | [GitHub][cfa-gh] |
| 架构 | wav2vec2 CTC + Viterbi（20 ms） | ✔。输出帧距 320 个采样点，即 16 kHz 下 20 ms。词表 31 个 token（a–z、撇号等），blank 的 ID 是 0 | [FP16 ONNX 卡][mmsfa-onnx] |
| 参数 / 大小 | FP32 1.2 GB / UINT8 约 317 MB（315M） | 0.3B ✔，safetensors 1.26 GB ✔，FP16 ONNX 631.5 MB。**没找到 FA 模型的 UINT8 实物** [未核实]。Xenova 的 `mms-300m` 有个 318 MB 的量化版，但那是预训练模型，不是对齐模型 | [文件列表][mmsfa-files]、[FP16 ONNX][mmsfa-onnx]、搜索摘要 |
| 语言 | 1100+ | torchaudio 文档：用 1,130 种语言、31K 小时的数据训练。README 写 "and 1126 more languages" | [torchaudio MMS_FA][ta-mmsfa]（搜索摘要）、[GitHub][cfa-gh] |
| 唱歌 / 伴奏 | 起音稳 | 唯一找到的唱歌评测是 LREC 2026 的 24 首意大利歌剧咏叹调：MAE 7.45 s，PCO@0.3s 55.43%；换成分离后的人声是 7.30 s / 56.02%。美声唱法属于极端情形，流行歌没有公开数据。"起音稳"[未核实] | [LREC 2026][lrec-aria] |
| CJK | 日语汉字转罗马字容易出错 | ✔，而且比原表说的严重。uroman 原文："kanji are interpreted as Chinese characters and romanized as such"，也就是日语汉字会按**汉语拼音**罗马化。中文会变成不带声调的拼音。日语要先转成假名再罗马化，这就又引入了 G2P | [uroman][uroman] |
| 运行时 | 实时潜力很高；有 TS/C++ 移植 | 官方是 Python + PyTorch，ONNX 靠第三方。**没找到专门的 TS 或 C++ 移植** [未核实]。Rust crate `wav2vec2-rs` 能用 ONNX Runtime 或 Candle 对 wav2vec2 做 CTC 强制对齐，但没说兼容 MMS（只看到搜索摘要）。Apple Silicon 上没有 RTF 数据 | [GitHub][cfa-gh]、[wav2vec2-rs][w2v2rs] |
| 许可 | CC BY-NC 4.0 | 代码 BSD-2-Clause。权重 CC BY-NC 4.0 ✔，README 自己也写了 "make sure to use a different model for commercial usage" | [GitHub][cfa-gh]、[HF 模型][mmsfa-hf] |

### 1.6 Qwen3-ForcedAligner-0.6B

| 字段 | 原表 | 核实结果 | 来源 |
|---|---|---|---|
| 是否存在 | Qwen3-ForcedAligner-0.6B | ✔ `Qwen/Qwen3-ForcedAligner-0.6B`。2026-01-29 随 Qwen3-ASR 一起发布；2026-06-26 又出了 Transformers 原生的 `-hf` 版 | [模型卡][qfa-card]、[Qwen3-ASR README][qasr-gh] |
| 架构 | AuT 编码器 + 0.6B 非自回归槽位预测 | ✔。具体是：预训练的 AuT 编码器（Fbank 下采样 8 倍，12.5 Hz，一帧 80 ms），加 Qwen3-0.6B LLM，再加一个线性时间戳层。文本里每个词或字后面插 start 和 end 两个 `[time]` 槽，**一次前向**预测出所有槽的离散索引，乘 80 ms 得到时间，最多 3,750 类即 300 s。训练标签是 MFA 生成的伪标签。**时间分辨率是 80 ms**，原表没提，而这正是做逐字卡拉 OK 的关键限制。报告没说用的是哪个 AuT；从 Core ML 版编码器 FP16 约 605 MB 来看，应该是 300M 那个 [推断] | [技术报告 §3][qasr-paper]、[Core ML 卡][qfa-coreml] |
| 参数 / 大小 | BF16 约 1.2 GB / INT4 约 450 MB | **两个都要改**。Hub 元数据写 "0.9B params"，`model.safetensors` 是 1.84 GB（BF16）。Apple 上现成的转换：MLX 4-bit 979 MB、8-bit 约 1.3–1.4 GB、bf16 约 1.8 GB；Core ML INT4 约 630–662 MB、INT8 约 0.88–1.1 GB、FP16 约 1.7 GB；GGUF Q8_0 995 MB | [文件列表][qfa-files]、[MLX 4-bit][qfa-mlx4]、[soniqo 模型目录][soniqo-arch]、[对齐指南][soniqo-align]、[Core ML 卡][qfa-coreml]、[GGUF][qfa-gguf] |
| 语言 | 中、英、粤、日、韩等 11 种 | ✔ 中、英、粤、法、德、意、日、韩、葡、俄、西。但官方的分语言 AAS 表里**没有粤语这一行**。官方代码怎么切单元：中文（粤语走同一分支）逐个汉字；日语用 nagisa 分词；韩语用 soynlp 分词；其他语言按空格切。标点会被删掉 | [模型卡][qfa-card]、[qwen3_forced_aligner.py][qfa-code] |
| 伴奏 / 唱歌 | 强抗 BGM；唱歌可混语、不要词典 | "不要词典" ✔。但**对齐器的官方音频类型只有 "Speech"**，没做唱歌或 BGM 评测。唯一沾边的是人工标注集 "Raw-Noisy" 41.8 ms，噪声类型没说。"强抗 BGM"[未核实]：支持 "Singing Voice, Songs with BGM" 的是 Qwen3-ASR 识别模型，不是对齐器。speech-swift 文档记了一个已知问题：开头有音乐前奏或长静音时，第一个词经常被标在 0 s 附近，要先用 VAD 找人声起点或裁掉前奏 | [Qwen3-ASR README][qasr-gh]、[技术报告][qasr-paper]、[对齐指南][soniqo-align] |
| 精度（语音） | — | AAS：MFA 标注的 Raw 集平均 42.9 ms（NFA 129.8、WhisperX 133.2、Monotonic 161.1）；人工标注平均 32.4 ms（NFA 101.2）。按语言（MFA 标注）：中文 33.1、日语 42.2、韩语 37.2、英语 37.5 ms | [Qwen3-ASR README][qasr-gh] |
| 速度 | 中等；整块一次很快 | GPU（型号没披露）、BF16、FlashAttention、约 1 分钟输入，并发 1 时 RTF 0.00889。报告正文说"高并发下 RTF 接近 0.001"，和它自己的表 2 对不上。Apple 上：Core ML FP16 在 M2 Max 上（debug build、20 s 片段）RTF 0.015，中位耗时约 297 ms，峰值 RSS 1071 MB，作者标为"历史数据"。编码器输入固定 30 s 梅尔谱、解码器长度固定 T=768，所以一行歌词的耗时大致恒定 [推断] | [技术报告 表 2][qasr-paper]、[Core ML 卡][qfa-coreml] |
| 运行时 | — | 官方有 `qwen-asr`（PyTorch / vLLM）和 Transformers 原生版。社区有：**speech-swift**（Swift Package，MLX 与 Core ML 两种后端，Apache-2.0，要求 macOS 15+）；ONNX（含 q4，可在 Transformers.js 里跑）；GGUF（要用 transcribe.cpp 的一个分支，还没合入上游；这个转换**去掉了 ja/ko**）。speech-swift 说 0.6B 模型"reliably trained up to about 270 seconds"，更长的会自动分块 | [speech-swift][speech-swift]、[对齐指南][soniqo-align]、[ONNX][qfa-onnx]、[GGUF][qfa-gguf] |
| 许可 | Apache-2.0 | ✔ 代码和权重都是 Apache-2.0 | [模型卡][qfa-card]、[Qwen3-ASR README][qasr-gh] |

实际用例：卡拉 OK 应用 Nightingale 把 Qwen3-ForcedAligner 作为实验选项，用来替换 wav2vec2 强制对齐，首次使用时下载约 1.8 GB 权重；任何失败都退回 WhisperX [Nightingale 文档][nightingale]。

---

## 2. 补充候选

### 2.1 Whisper 系：whisper.cpp、WhisperKit、MLX、CTranslate2

**Whisper 模型本身**

- **许可**："Whisper's code and model weights are released under the MIT License" [openai/whisper][whisper-gh]。HF 上 large-v3 的卡片却标 apache-2.0，两处不一致 [HF][whisper-v3]。
- **参数量**：tiny 39M，base 74M，small 244M，medium 769M，large 1550M，turbo 809M [openai/whisper][whisper-gh]。原表的"39M/74M"✔。
- **ggml 文件大小**：tiny 75 MiB，base 142 MiB，small 466 MiB，large-v3-turbo 1.5 GiB。量化版：tiny q5_1 32.2 MB，base q5_1 59.7 MB，turbo q5_0 547 MiB [模型说明][wcpp-models]、[HF][wcpp-hf]。
- **粤语**：large-v3 新增了粤语语言 token；按 99 种语言构建的旧模型里**没有** `<|yue|>` [HF][whisper-v3]、[tokenizer.py][whisper-tok]。
- **CJK 怎么切词**：分词器是字节级 BPE。对 `zh/ja/th/lo/my/yue`，词时间按"能解码成完整字符的最小 token 组"来切，可能是一个字，也可能是几个字；韩语按空格切 [tokenizer.py][whisper-tok]。一个汉字可能跨好几个 token [whisper.cpp PR #3751][wcpp-3751]。
- **唱歌时的已知问题**：
  - 论文自己列了重复循环、漏掉开头或结尾的词、完全幻觉 [Whisper 论文][whisper-paper]。
  - Jam-ALT 发现 Whisper 常常漏掉部分歌词，有时整首都漏，先做分离反而更糟 [Jam-ALT][jamalt]。
  - 词时间的启发式是按语音调的：词时长中位数封顶 0.7 s，超过两倍中位数会被截 [timing.py][whisper-timing]。长音可能因此被截短 [推断]。
  - **唯一找到的歌词时间戳数字**：微调过的 Whisper 时间戳 token，在 MIR-1k 混音上 MAE 0.822 s，在干净的 Opencpop 上是 0.0193 s [Wang 2023][wang2023-ar5iv]。
  - 没找到 WhisperX、stable-ts、whisper-timestamped 在 JamendoLyrics 上的逐词评测。

**whisper.cpp**（MIT，v1.9.6，2026-11-23）[releases][wcpp-rel]

- **Apple Silicon**：全程跑在 Metal GPU 上。编码器可以用 Core ML 跑在 ANE 上，README 说 "more than x3 faster compared with CPU-only execution" [README][wcpp-readme]。M1 Ultra 上 Core ML + Metal 的编码器耗时：tiny 18.88 ms，base 34.28 ms，small 114.99 ms [issue #89][wcpp-89]。
- **DTW token 时间戳**：各尺寸都有对齐头预设，包括 large-v3-turbo [whisper.h][wcpp-h]。有三个坑：
  - **flash attention 默认开着，而开着时 DTW 会被静默关掉**，必须加 `-nfa` [源码][wcpp-src]、[PR #4170][wcpp-4170]。
  - `t_dtw` 是 token 的**结束**时间。`t_dtw_start` 要到 2026-11-25 合入的 PR #4170 才有，晚于 v1.9.6，目前只在 master 上 [PR #4170][wcpp-4170]。
  - 作者自己说 "DTW timestamps are a imperfect source of information" [PR #1485][wcpp-1485]。
- **不能强制对齐已知文本**：ggerganov 在 2022 年说 "This is too complicated for the whisper.cpp project so likely won't be included" [issue #270][wcpp-270]。能想到的变通办法都没在歌词上验证过：
  - initial prompt 最多约 224 个 token [whisper.h][wcpp-h]。
  - 用 `logits_filter_callback` 逐个强制下一个 token [推断，未核实]。
  - 一个还没合入的 PR #3660 想把交叉注意力 QK 暴露出来 [PR #3660][wcpp-3660]。

**WhisperKit，现名 Argmax OSS**（Swift，MIT，v1.1.1，2026-10-08，macOS 14+）[README][wk-readme]、[releases][wk-rel]

- **运行方式**：Core ML，编码器和解码器默认放在 ANE [Models.swift][wk-models]。
- **词时间**：解码器每一步都输出 `alignment_heads_weights`，Swift 端再做 DTW [SegmentSeeker.swift][wk-seeker]。v1.1.0 修过中文词时间戳 [v1.1.0][wk-110]。
- **可以借 `prefixTokens` 喂已知歌词**：
  - 读源码看到，前缀 token 是逐个被强制送进解码器的，这些强制步也会记录对齐权重；每个窗口最多约 112 个 token [TextDecoder.swift][wk-decoder]。
  - 这等于 stable-ts 的 `align()` 思路，但**官方没写这种用法**，用在歌词上 [未核实]。
- **模型大小**：tiny 76.6 MB，base 146.7 MB，small 486 MB（压缩版 216 MB），turbo 1.64 GB（压缩版 632 MB）[HF][wk-hf]。
- **速度**：M4 Mac mini 上 base.en 是 111 倍实时，small.en 35 倍 [Argmax][sa-argmax]。
- **定位**：在 Lyrimuse 现有的 macOS 14 底线上，它是最成熟的"纯 Swift、MIT、小模型"选项；短板是 Whisper 在唱歌上的计时很弱。

**MLX**

- **mlx-whisper**（MIT，0.4.3）：`find_alignment(…, text_tokens, …)` 接受任意文本 token，所以能对齐已知歌词 [推断]。stable-ts 有 `[mlx]` 可选依赖 [timing.py][mlxw-timing]、[PyPI][mlxw-pypi]。
- **mlx-audio**（Python，MIT，0.6.8）：支持 Whisper、Qwen3-ASR、**Qwen3-ForcedAligner**（`mlx-community/Qwen3-ForcedAligner-0.6B-8bit`）、Parakeet、MMS 等 [GitHub][mlx-audio]。
- **mlx-audio-swift**（MIT，**macOS 14+**）：模型列表里有 `mlx-community/Qwen3-ForcedAligner-0.6B-bf16`、wav2vec2、MMS，但**没有文档化的对齐 API** [GitHub][mlx-audio-swift]。它能满足 macOS 14 的要求，speech-swift 不能（§5.1）。

**CTranslate2**（MIT，4.9.1）

- C++ 的 `Whisper::align(features, start_sequence, text_tokens, num_frames, median_filter_width)` 返回对齐路径和逐 token 概率，faster-whisper 就是这么用的 [whisper.h][ct2-h]、[faster-whisper][fw-src]。
- 这是找到的**唯一一个 C/C++ 层面正式的"对齐已知文本"接口**。Apple GPU（`mps`）还是实验状态 [GitHub][ct2-gh]。

**whisper-timestamped**：GitHub 上标 AGPL-3.0，PyPI 上标 GPLv3，两处不一致；没有对齐给定文本的模式 [GitHub API][wts-api]、[PyPI][wts-pypi]。

### 2.2 WhisperX 与 wav2vec2 字符 CTC 模型

**WhisperX 本身**

- BSD-2-Clause，3.8.6（2026-05-25）[PyPI][whisperx-pypi]。
- `align()` 可以直接吃用户给的文本段，维护者原话是 "WhisperX's align() function is a forced aligner" [issue #1311][whisperx-1311]。
- `zh`、`ja` 逐字符对齐；字典里没有的字映射成通配列；韩语按空格切 [alignment.py][whisperx-align]。

**各语言的默认对齐模型**（都是 wav2vec2 CTC。帧距 20 ms，即 16 kHz 下 320 个采样点，和 MMS 相同 [推断]）[alignment.py][whisperx-align]：

| 语言 | 模型 | 许可 | 大小（FP32） | 词表 | 自报精度 |
|---|---|---|---|---|---|
| en | torchaudio `WAV2VEC2_ASR_BASE_960H`，回退到 `facebook/wav2vec2-base-960h` | MIT（fairseq）/ Apache-2.0 | 94.4M 参数，378 MB | 字母 | — |
| zh | `jonatasgrosman/wav2vec2-large-xlsr-53-chinese-zh-cn` | Apache-2.0 | 1.28 GB | 约 3.5k，以简体字为主 | Common Voice CER 19.03% |
| ja | `jonatasgrosman/wav2vec2-large-xlsr-53-japanese` | Apache-2.0 | 1.27 GB | 约 2.3k，汉字加假名 | CER 20.16% |
| ko | `kresnik/wav2vec2-large-xlsr-korean` | Apache-2.0 | 317M 参数，1.27 GB | 预组合韩文音节 | Zeroth WER 4.74% |
| yue | **没有默认**，不指定就报错；可以换 `ctl/wav2vec2-large-xlsr-cantonese` | Apache-2.0 | 1.28 GB | — | CV zh-HK CER 15.51% |

来源：[en][w2v-en]、[zh][w2v-zh]、[ja][w2v-ja]、[ko][w2v-ko]、[yue][w2v-yue]。

**评价**：

- 许可干净，帧距 20 ms，能直接拿 CTC 后验算置信度。
- 但每种语言一个约 1.27 GB 的 FP32 模型，INT8 估计约 0.3 GB 一个 [推断]，覆盖五种语言就太重了。
- 拿去对歌剧咏叹调时 WhisperX 彻底失效（MAE 34.61 s，§2.7）。流行歌上会怎样 [未核实]。

**torchaudio `forced_align`**：2.9 的文档写着要删，但 2.10（2026-01-21）改口保留，2.11 的文档已经没有弃用说明 [2.9 文档][ta-fa-29]、[v2.10.0][ta-210]、[2.11 文档][ta-fa-211]。

### 2.3 sherpa-onnx 及其模型（SenseVoice、Dolphin、Paraformer、FireRedASR、Zipformer、KWS）

**运行时本身**

- **许可和版本**：Apache-2.0，v2.0.3（2026-11-22）[LICENSE][sherpa-lic]、[PyPI][sherpa-pypi]。
- **接口**：有 C、C++、Go、Swift 等绑定。Go 绑定刚好对上 Lyrimuse 的 Go 部分 [README][sherpa-gh]。
- **SwiftPM**：用 xcframework 二进制分发，声明的最低版本是 `.macOS(.v10_15)`。压缩包大小：静态库 13.7 MB；动态库 4.04 MB，另加 ONNX Runtime 静态库 18 MB [Package.swift][sherpa-pkg]、[xcframework 资产][sherpa-xcf]。
- **兼容性风险**：有人报告 v1.13.3 的 macOS 动态库里带的 `libonnxruntime.1.24.4.dylib` 最低系统是 15.5，在 macOS 15 以下启动就崩，这个 issue 目前没有回复。v2.0.3 是否也有这个问题 [未核实]。**Lyrimuse 支持 macOS 14，必须先验证这一点** [issue #3840][sherpa-3840]。
- **Core ML EP**：代码里有，但实测不理想。FireRedASR int8 在 M2 Max 上：Core ML RTF 0.470，CPU 是 0.427（2 线程）[issue #2409][sherpa-2409]。维护者计划把 sherpa-mlx 并进来，改走 MLX [issue #2910][sherpa-2910]。

**强制对齐：不是 CTC，是 GMM-HMM**

- v2.0.2 起提供强制对齐，有 C、Swift、Go 接口；用的是 MFA 训练的 GMM-HMM 模型，目前只打包了英语和普通话 [v2.0.2][sherpa-202]、[MFA 脚本说明][sherpa-mfa]。
- 维护者明确说 "we prefer not to use CTC for forced alignment" [issue #3536][sherpa-3536]。
- 汉字逐字处理，集外词只报告、不猜，运行时没有 G2P [MFA 脚本说明][sherpa-mfa]。
- 模型是用语音训练的 MFCC 特征，用在唱歌上大概需要先分离人声 [推断]。

**CJK 相关的现成模型**

| 模型 | 语言 | 类型 | int8 大小 | 在 sherpa 里出时间戳 | 权重许可 |
|---|---|---|---|---|---|
| SenseVoice-Small（2024-07-17） | 中、英、日、韩、粤 | 非流式 CTC | 228–239 MB | 逐 token | **冲突**：HF 链到 FunASR 协议 v1.1，ModelScope API 写 Apache-2.0 |
| SenseVoice 粤语加强版（WSYue-ASR，2025-09-09） | 同上，另加 2.18 万小时粤语 | 非流式 CTC | 226 MB | 有 | 标 apache-2.0；作为 SenseVoice 的派生物是否仍受 FunASR 协议约束 [未核实] |
| **Dolphin base CTC** | 中、粤、日、韩；**没有英语** | CTC（E-Branchformer 的 CTC 分支） | 99 MB（base 0.1B 参数） | 有 | **Apache-2.0**，代码和权重都是 |
| Paraformer-zh（2023-09-14） | 中（含英文词） | CIF | 232 MB | 有 | Apache-2.0 |
| Paraformer 三语（中、粤、英） | 中、粤、英 | CIF | 234 MB | **没有** | 上游 ModelScope 写 Apache-2.0，但对应关系 [未核实] |
| FireRedASR2-CTC zh_en | 中、英 | CTC | 740 MB | 有 | Apache-2.0；上游自称支持唱歌 ASR，Opencpop CER 1.17（AED 版） |
| Zipformer CTC zh（2025-07-03） | 中 | CTC | 350 MB | 有 | [未核实] |
| Zipformer ja（ReazonSpeech） | 日 | 转导器 | 编码器 148 MB | 有 | 权重 Apache-2.0；但训练数据是 CDLA-Sharing-1.0，并限于"日本著作权法第 30 条之 4"的目的 |
| Zipformer ko | 韩 | 转导器 | 编码器 68 MB | 有 | Apache-2.0 |
| Zipformer yue | 粤 | 转导器 | 编码器 67 MB | 有 | [未核实] |
| Parakeet tdt_ctc 0.6b ja | 日 | CTC | 625 MB | 有 | CC BY 4.0 |
| Qwen3-ASR 0.6B | 52 种 | LLM | 约 0.94 GB | **没有** | Apache-2.0 |
| KWS Zipformer（zh-en 3M、wenetspeech 3.3M、gigaspeech 3.3M） | 中、英 | 流式关键词检测 | 编码器约 4.4 MB | 逐 token | [未核实] |

来源：

- SenseVoice：[sherpa 文档][sherpa-sv]、[HF 文件列表][sherpa-sv-hf]、[HF 模型卡][sensevoice-card]、[ModelScope API][sensevoice-ms]、[WSYue-ASR][wsyue]
- Dolphin：[sherpa 文档][sherpa-dolphin]、[GitHub][dolphin-gh]、[语言表][dolphin-lang]
- Paraformer：[sherpa 文档][sherpa-para]、[ModelScope][para-ms-onnx]
- FireRedASR：[sherpa 文档][sherpa-firered]、[FireRedASR2S][firered-gh]
- Zipformer：[离线][sherpa-zip-off]、[ReazonSpeech 权重][reazon-k2]、[ReazonSpeech 数据][reazon-data]、[韩语][zip-ko]
- 其他：[Parakeet ja][sherpa-nemo-ja]、[Qwen3-ASR][sherpa-qwen3asr]、[KWS][sherpa-kws]

**SenseVoice-Small 的细节**

- **架构**：纯编码器、非自回归的 SAN-M，用 CTC 训练。234M 参数，约 30 万小时数据。在 A800 上处理 10 s 音频要 70 ms（RTF 0.007）[论文][sensevoice-paper]。
- **时间戳的来历**：FunASR 的 `output_timestamp` 是拿贪心解码出的 token 再做一次 CTC 强制对齐，60 ms 一帧 [model.py][sensevoice-src]。
- **自己做歌词对齐的路子**：sherpa 导出的 ONNX 直接输出 CTC `logits` [导出脚本][sherpa-sv-export]，歌词用 `chn_jpn_yue_eng_ko_spectok.bpe.model` 分词 [HF][sensevoice-hf]，然后自己写 Viterbi [推断]。
- **许可**：代码 MIT [LICENSE][sensevoice-lic]。权重见上表的冲突。维护者在 2026-07-26 回复过 "Commercial use of the official SenseVoiceSmall weights is permitted"，但 2026-09-22 又加注说那是早期回复、不是许可方的最终确认，issue 也被重新打开了 [issue #334][sensevoice-334]。
- **唱歌评测**：没有 [论文][sensevoice-paper]。

**KWS（开放词表的关键词检测）**

- "you can specify any keywords without re-training the model"；每个流都能在运行时设置关键词，结果带逐 token 时间 [KWS 文档][sherpa-kws-doc]、[c-api.h][sherpa-capi]。
- 只有中文和英语的模型。关键词要先用 Python 的 `text2token` 转成 token，Swift 里得自己实现拼音或音素的转换 [推断]。
- 适合用来做近实时的"这句开始唱了"锚点（§5.2）。

### 2.4 NVIDIA NeMo Forced Aligner（NFA）

- **代码**：NeMo 是 Apache-2.0 [LICENSE][nemo-lic]。
- **原理**：对 CTC 对数概率做 Viterbi；CTC/转导器混合模型按 CTC 模式跑；纯转导器不行。输出 token、词、段三级的 CTM 和 ASS。文档说 "only English has been tested so far" [NFA 文档][nfa-doc]。
- **能对 CJK 的权重**：
  - `nvidia/stt_zh_citrinet_1024_gamma_0_25`：CC BY 4.0，约 140M，CTC，字符词表 [HF][citrinet-zh]。
  - `nvidia/parakeet-tdt_ctc-0.6b-ja`：CC BY 4.0，约 0.6B，混合 TDT-CTC，用 ReazonSpeech v2.0 训练 [HF][parakeet-ja]。sherpa-onnx 有它的 int8 版（§2.3）。
  - 普通话的 Parakeet（`parakeet-ctc-riva-0-6b-unified-zh-cn`）**只在 NGC/Riva 上提供**，许可是 NVIDIA Community Model License，需要登录 [NGC][parakeet-zh-ngc]。
  - Nemotron-3.5 流式模型覆盖中、日、韩，但它是 RNNT，用不了 NFA；许可是 OpenMDW-1.1 [HF][nemotron]。
  - Parakeet TDT 0.6B v2（英语）和 v3（25 种欧洲语言）都是 CC BY 4.0，**不含 CJK**。v2 自称对 "song lyrics transcription" 鲁棒 [v2][parakeet-v2]、[v3][parakeet-v3]。
- **精度参照（语音）**：Qwen3 报告里 NFA 的 AAS 是 129.8 ms，Qwen3-ForcedAligner 是 42.9 ms [Qwen3-ASR README][qasr-gh]。
- **能不能嵌进 App**：NFA 是 Python + NeMo，不能直接嵌。但算法只是 CTC Viterbi，模型可以导成 ONNX，日语那个已经在 sherpa-onnx 里了 [推断]。

### 2.5 Montreal Forced Aligner 及其他对齐工具

**MFA**（MIT，v3.4.5，2026-11-25）[GitHub][mfa-gh]、[releases][mfa-rel]

- **安装**：要用 conda，依赖 Kaldi（通过 kalpy 绑定）、Pynini 和 OpenFst [安装文档][mfa-install]、[kalpy][kalpy]。默认会不会启动 PostgreSQL，文档前后说法矛盾 [服务器文档][mfa-pg]。日语还要装 spacy 和 sudachipy，普通话要装 spacy-pkuseg 和 dragonmapper [示例][mfa-example]。
- **预训练模型**：都是 GMM-HMM，CC BY 4.0。mandarin_mfa（约 612 h 朗读语音）、japanese_mfa（约 154 h）、korean_mfa（约 100 h）、english_mfa（约 3,614 h）；**没有粤语** [普通话][mfa-zh]、[日语][mfa-ja]、[韩语][mfa-ko]、[英语][mfa-en]、[模型总表][mfa-index]。词典和 G2P 模型也都是 CC BY 4.0 [词典][mfa-dict]、[G2P][mfa-g2p]。
- **精度**：MFA 3.0 论文说 "mean boundary errors below 15 ms"，只针对语音 [论文][mfa-paper]。
- **为什么嵌不进 App**：Python、conda、Kaldi、Pynini 加上可能的 PostgreSQL，这一整套没法塞进沙盒里的菜单栏 App [推断]。退一步的办法是用 sherpa-onnx 的 C/Swift/Go 对齐器来跑 MFA 格式的模型，不需要 Python（§2.3）。
- **用在唱歌上**：DiffSinger 的 MakeDiffSinger 用 MFA 配 opencpop-extension 词典来标注歌声，但要求干净的单人人声、切成 5–15 s，`--beam 100`，并且提醒 "MFA results might not be good on some long utterances" [MakeDiffSinger][makediffsinger]。Wav2Karaoke 在 DALI 英语歌上用 MFA，最终精度只算中等 [Wav2Karaoke][wav2karaoke]。

**其他**

- **ctc-segmentation**（Apache-2.0）：用 CTC 字符后验做句级切分，本身不能独立用 [GitHub][ctcseg]。
- **Gentle**（MIT）：基于 Kaldi 的对齐器，带 macOS App 和 Docker 镜像；是不是只支持英语 [未核实] [GitHub][gentle]。
- **aeneas**（AGPL-3.0）：见 §2.6。
- **k2 / icefall**（Apache-2.0）：icefall 有一篇用 kaldi-decoder 和 kaldifst 给 CTC 模型做 FST 强制对齐的教程，可以当自写 CTC 对齐的参考实现 [icefall][icefall-fa]。

### 2.6 Apple 系统框架（零打包）

> Apple 文档页面要靠 JS 渲染，实际读的是同一路径的 JSON 版本（`developer.apple.com/tutorials/data/documentation/<path>.json`）。下面给的是普通页面链接。

**SFSpeechRecognizer（macOS 10.15+）**

- **离线识别**：`supportsOnDeviceRecognition` 和 `requiresOnDeviceRecognition` 都是 macOS 10.15+。文档说离线 "won't be as accurate" [Apple][sf-reqondevice]。WWDC19 说：所有 Mac 都能离线识别，离线不受服务端的次数和时长限制 [WWDC19][wwdc19]。
- **哪些语言能离线：Apple 没公布清单。** `supportedLocales()` 的文档只说与键盘听写相同 [Apple][sf-locales]。最接近的权威替代是 macOS 27 功能页里 "On-Device and Modeless Dictation" 那份清单：普通话（中国大陆）、粤语（香港）、粤语（简体，中国大陆）、日语、韩语、英语（美国等）都在离线清单里；**普通话（台湾）只在服务端清单里** [功能可用性][apple-feat]。两份清单是否完全一致 [未核实]，要实机检查。
- **词级时间**：`SFTranscriptionSegment` 有 `timestamp`、`duration`、`confidence` 和 `alternativeSubstrings` [Apple][sf-segment]。2020 年论坛有人报告：部分结果的时间戳多为 0，或者长文件中途清零，Apple 没回复，现在是否还这样 [未核实] [论坛 665843][sf-forum1]、[论坛 128722][sf-forum2]。CJK 的分段是按字还是按词 [未核实]。
- **偏置到已知歌词**：`contextualStrings` 最多 100 条，每条最好一两个词 [Apple][sf-ctx]。`SFCustomLanguageModelData`（macOS 14+）支持带权重的短语和 X-SAMPA 发音，只在离线时生效，WWDC23 提醒准备阶段 "can have a large amount of associated latency" [Apple][sf-clm]、[WWDC23][wwdc23]。逐首歌现建一个自定义 LM 是否可行、是否支持中日韩 [未核实]。
- **唱歌**：没找到 Apple 文档或开发者报告。

**SpeechAnalyzer / SpeechTranscriber / DictationTranscriber（macOS 26+）**

- **可用性**：都是 26.0 引入；SpeechTranscriber "with certain hardware requirements"，要在运行时查 `isAvailable` [Apple][sa-st]、[WWDC25][wwdc25]。Apple DTS 说 "We typically do not publish such lists" [论坛 802863][sa-forum-dev]。一份在 x86_64、没有 Apple Intelligence 的 macOS 26.7.3 上做的探测显示 `isAvailable` 为 false，语言列表为空 [darling PR][sa-intel]；M1、M2 Pro、M4、M5 Pro/Max 上都有人用成功 [HN][sa-hn]、[Argmax][sa-argmax]、[openless][sa-openless]、[IraVoice][sa-iravoice]。Apple 没有公布最低机型。
- **语言：Apple 没公布。** 多位开发者在 macOS 26.6 和 27 上看到了 `zh_CN`、`zh_TW`、`zh_HK`、`yue_CN` [openless][sa-openless]、[scrawl][sa-scrawl]、[FluidVoice][sa-fluidvoice]。**`ja_JP`、`ko_KR` 只出现在一份 2025 年 beta 期的清单里**，正式版里有没有 [未核实] [Gubarenko][sa-beta-list]。
- **时间信息**：请求 `.audioTimeRange` 后，结果的 AttributedString 每个 run 都带 `TimeRangeAttribute`；请求 `.transcriptionConfidence` 还能拿到 0–1 的置信度属性。WWDC25 说时间码 "precise down to an individual audio sample" [Apple][sa-attr]、[WWDC25][wwdc25]。**run 的粒度没有文档**：有开发者说 "not necessarily one word" [theswift.dev][sa-runs]；CJK 的 run 粒度 [未核实]。
- **实时性**：volatile 结果是可选项，几乎随说随出，但准确度较低；最终结果靠 finalize 得到 [WWDC25][wwdc25]。一家厂商测得英语短句从最后一块音频到最终结果的中位延迟是 125–132 ms（M5 Max，macOS 26.5）[IraVoice][sa-iravoice]。
- **模型管理**：模型由系统下载、放在系统存储、各 App 共享，不占 App 体积 [AssetInventory][sa-assets]、[WWDC25][wwdc25]。
- **不能喂已知文本**：Apple 论坛的回答（被采纳为答案）说 SpeechTranscriber "does not currently take contextual strings into account" [论坛 811083][sa-noctx]。DictationTranscriber 用的是旧模型，但支持 contextual strings 和自定义 LM [Apple][sa-dt]。
- **速度和精度（英语）**：MacStories 的测试比 MacWhisper Large V3 Turbo 快 2.2 倍，质量 "no noticeable difference" [MacStories][sa-macstories]。Argmax（厂商）在 earnings22 上测得 SpeechTranscriber 的 WER 14.0，whisper-small.en 是 12.8 [Argmax][sa-argmax]。
- **唱歌**：没找到任何测试。

**AVSpeechSynthesizer + DTW（aeneas 那种做法）**

- macOS 上有粤语（香港）、普通话（大陆和台湾）、日语、韩语的系统语音 [功能可用性][apple-feat-voice]。`write(_:toBufferCallback:toMarkerCallback:)`（macOS 13+）能直接拿到带词边界标记的合成音频 [Apple][avss-marker]。标记里的 `byteSampleOffset` 究竟是字节还是采样点、CJK 的"词"怎么切，都 [未核实]。
- **aeneas 本身是 AGPL-3.0**，做法是用 TTS 合成文本，再对 MFCC 做 DTW。它的 README 明说音频 "assumed to be spoken"，并且 "not suitable for song captioning" [aeneas][aeneas]。没找到任何"TTS 语音对唱歌"的公开评测。

### 2.7 歌词专用研究系统与基准

**评测口径**：AAE 是词起点的平均绝对误差（秒），PCO 是起点落在 τ = 0.3 s 以内的比例。MIREX 的评测脚本是 `georgid/AlignmentEvaluation`（AGPL-3.0）[Vaglio 2020][vaglio]、[评测脚本][mirex-eval]。几篇论文给同一指标起的名字不一样：Stoller 2019 的 "Perc" 是按时长算的，不是 PCO [Stoller][stoller]。

**数据集**：

- **JamendoLyrics**：英语 20 首。**MultiLang** 版在 HF 上共 79 首（英、德、西各 20 首，法 19 首），各曲是不同的 CC 许可，包括 BY-NC-ND 和 BY-NC-SA [Durand 2023][durand]、[HF 数据集][jamendo-hf]。
- **DALI**：v2 有 7,756 首，32 种语言，以英语为主。许可两处写法冲突：TISMIR 文章写 AFL-3.0，GitHub 写 CC BY-NC-SA 4.0 [TISMIR][dali-tismir]、[GitHub][dali-gh]。

**英语 Jamendo 上的代表结果**（数字都是论文自报）：

| 系统 | AAE | PCO@0.3s | 是否要人声分离 | 能拿到的代码 / 权重 | 来源 |
|---|---|---|---|---|---|
| Durand 2023（Spotify，对比学习，1.2M 参数） | 0.15 s | 92% | 不需要 | 都没有 | [论文][durand] |
| HCLAS-X（Gaudio，英韩） | 0.16 s | 93% | 需要，用自家分离器 | 都没有 | [论文][hclasx] |
| Kick 2024（ETH） | 0.20 s | 94% | 不需要；喂分离后的人声反而变差 | 有代码，没写许可 | [论文][kick] |
| Gupta 2020（AutoLyrixAlign，Kaldi） | 0.22 s | 94% | 不需要 | **GPL-3.0** 代码 + 模型；但平均内存 13.7 GB | [论文][gupta]、[GitHub][autolyrix]、[Demirel][demirel] |
| Huang 2022（音高多任务） | 0.23 s | 94% | 需要 | **MIT** 代码 + checkpoint；仅英语 | [论文][huang]、[GitHub][huang-gh] |
| Stoller 2019 | 0.82 s（不分离）/ 0.38 s（分离后重训） | — | 都试过 | 都没有 | [论文][stoller] |

**多语种（JamendoLyrics MultiLang）**：Durand M6 用 4 种语言训练、带语言条件，平均 0.18 s / 94%；只用英语训练时掉到 0.35 s / 89%。AutoLyrixAlign 是 0.65 s / 73% [Durand 2023][durand]。作为云端商用参照：ElevenLabs 自报它的 Cue 在 22 首 MultiLang 歌上，92.7% 的词落在 0.3 s 以内，"next best tool" 是 82.0%，但没说是哪个工具 [ElevenLabs][elevenlabs-cue]。

**通用语音对齐器拿去对歌**：LREC 2026 用 24 首意大利歌剧咏叹调做了评测，这是极端情形，有长拖腔和美声唱法 [LREC 2026][lrec-aria]：

| 对齐器 | MAE | PCO@0.3s |
|---|---|---|
| MMS-FA | 7.45 s | 55.43% |
| MMS-FA，喂分离后的人声 | 7.30 s | 56.02% |
| WhisperX | 34.61 s | 23.34% |

**跟中文直接相关的**：

- **Wang 2023（ASRU）**：Whisper-medium 编码器，加一个 BiGRU "align RNN"，输出 401 个拼音音节，CTC + Viterbi，前面先用 HT Demucs 分离人声 [Wang 2023][wang2023]。
  - 字边界 MAE：Opencpop 0.0228 s，MIR-1k 混音 0.0709 s。
  - 预处理对比：HT Demucs 0.0709 s，原混音 0.0980 s，Spleeter 0.1231 s。
  - **权重是 CC BY 4.0**：Zenodo 上的 `checkpoints.zip` 有 5.8 GB，里面是对齐和转写两个 checkpoint，2023-11-21 发布 [Zenodo][wang-zenodo]。**代码仓库没写许可** [GitHub][wang-gh]，所以推理代码只能照论文自己重写。
  - 这是唯一一个在**带伴奏的普通话歌曲**上公开了字级精度、权重许可又与 GPL 兼容的模型。缺点是只支持普通话，而且要自己移植到 Core ML 或 MLX [推断]。
- **其他**：STARS（中文音素对齐）报告的 BER@20ms 是 18.6，SOFA 20.9，MFA 40.3 [STARS][stars]。SongTrans 在 M4Singer 上的字时长 MAE 是 0.108 s，MFA 是 0.1474 s [SongTrans][songtrans]。韩语：2017 年一篇论文在 11 首 K-pop 上只有 62.76% 的音节落在 1 s 以内 [Chang & Lee][chang-lee]。**日语和粤语都没找到逐字或逐拍的公开数字。**

**音素后验图（PPG）路线**：

- Kruspe 2024 的综述指出，MIREX 2017 里误差最低的对齐器，是把音素后验图和由歌词生成的模板做 DTW；同一篇还说，用语音训练的模型对唱歌普遍吃力，原因是音高变化、元音拉长和伴奏 [Kruspe][kruspe]。
- Vaglio 2020 用的是 62 个通用 IPA 音素 [论文][vaglio]。
- 下面两个实时跟踪系统也都基于 PPG。

**只做转写、不做对齐的**：

- LyricWhiz（Whisper + GPT-4，Jamendo WER 24.25%，没有时间戳）[LyricWhiz][lyricwhiz]。
- Jam-ALT（转写基准）：Whisper v2 先做 HTDemucs 分离后，WER 从 27.9% 变成 44.5%，分离反而伤了 Whisper [Jam-ALT][jamalt]。
- Fun-ASR-Nano（Apache-2.0，800M，中英日）：自报的"歌词"测试集 WER 30.85%，Whisper-large-v3 是 54.82%；但时间戳还在 TODO 里 [模型卡][funasr-nano]。
- Qwen3-ASR-1.7B：整首带伴奏的歌，中文 WER 13.91%，英文 14.60% [技术报告][qasr-paper]。

**实时 / 在线跟踪**：

- **Park et al.（ICASSP 2024）**：用色度加 5 类音素后验图做在线时间规整（OLTW），160 ms 音频缓冲，3 s 窗口，事先要对参考录音做离线预对齐 [论文][park2024]。
  - 结果：在线 AAE 376 ms，中位 136 ms，75.49% 在 300 ms 以内；对象是德语古典艺术歌曲。
  - 代码是 CC BY-NC 4.0 [GitHub][park-gh]。
- **Brazier & Widmer（ISMIR 2021）**：在线追踪误差 810–964 ms [论文][brazier]。
- **没找到在带伴奏流行歌上评测过的实时歌词跟踪器。**

**从这些结果能推出的几点** [推断]：

1. 专门为歌词训练的对齐器在英语上已经做到 0.15–0.25 s 的平均起点误差。但能拿到权重、许可又干净的，只有 AutoLyrixAlign（GPL-3.0，但它是 Kaldi 管线，内存 13.7 GB，没法嵌进 App）和 Huang 2022（MIT，仅英语）。
2. 通用语音对齐器碰到拖腔很重的唱法会彻底失效。好在流行歌的唱法离语音近得多，但还没有公开的 CJK 流行歌数据。
3. 人声分离不是稳赚：强分离器（HT Demucs）有帮助，弱分离器（Spleeter）不如不分；对按混音训练的模型，分离甚至有害。

### 2.8 其他值得一提的

- **speech-swift**（Apache-2.0）：一个 Swift Package，把 Qwen3-ASR、Qwen3-ForcedAligner、Parakeet、Silero VAD 等都包好了，后端是 MLX 和 Core ML，要求 macOS 15+ [GitHub][speech-swift]。这是 Lyrimuse 接入 Qwen3-ForcedAligner 最省事的路径。
- **UtaLog**：一个免费的卡拉 OK 练习 App，用的就是 MMS_FA 的 FP16 ONNX 做歌词对齐 [模型卡][mmsfa-onnx]。这说明 NC 许可的权重确实有人在免费 App 里用，但这改变不了 §4 里说的下游风险。
- **Nightingale**：一个卡拉 OK 应用，管线是"人声分离 → WhisperX（large-v3）转写 → wav2vec2 字符 CTC 强制对齐"，CJK 逐字处理，Qwen3-ForcedAligner 作为实验选项 [文档][nightingale]。CJK 的具体做法见 §3。
- **lyric-align**（MIT，0.4.2，2026-10-17）：自称 "CJK-first, built for sung vocals and rap"。做法是先转写再匹配：faster-whisper 默认用 medium 转写，按字符相似度把已知歌词行贴到转写段上，输出行级或字级时间 [PyPI][lyric-align]。作者在 3 首日语说唱上做了自测：
  - 分离人声后 19/20 行对上，平均误差 0.50 s；直接用混音只有 8/20 行，1.59 s。
  - 重复的副歌会被贴错 ±4–6 s。
  - 慢歌里的长音会被 VAD 当成静音。
  - large-v3 在其中一首上反而比 medium 差（0.35 s → 1.35 s）。

  这是"转写 + 文本对齐"路线在 CJK 歌曲上仅有的实测，可以当 §5.3 的参照。
- **人声分离（上游）**：Demucs 官方仓库从 2025-01-01 起只读。HTDemucs 权重的许可有争议：Hub 上标的是 MIT，但有人指出训练用的 MusDB 只限研究用途 [GitHub][demucs]、[讨论][htdemucs-lic]。所以分离模型也要按 §4 的思路审查。


---

## 3. CJK 专项

### 3.1 结论

1. **对齐单元直接用汉字、假名、韩文音节的模型最省事**：不需要 G2P，也就绕开了多音字、日语读法、粤语读音这些坑。属于这一类的有 Qwen3-ForcedAligner、wav2vec2 字符 CTC（§2.2）、SenseVoice 和 Dolphin 这类 CTC 模型（§2.3），以及 fa-zh（仅普通话）。
2. **音素类对齐器全都需要上游 G2P**，而 CJK 的 G2P 恰恰是最容易出错的一环。SOFA、HubertFA、MFA，以及需要罗马化的 MMS_FA，都属于这一类。
3. **公开的逐字精度数字只有普通话有**：Wang 2023 在 MIR-1k 混音上是 0.071 s（§2.7）。**粤语和日语在唱歌场景下一个公开数字都没有**，只能靠自己测。

### 3.2 各模型的对齐单元和 G2P 需求

| 方案 | 普通话 | 粤语 | 日语 | 韩语 | 英语 | 要不要 G2P / 罗马化 | 来源 |
|---|---|---|---|---|---|---|---|
| Qwen3-ForcedAligner | 逐汉字 | 逐汉字（走中文分支） | 官方用 nagisa 按词切；speech-swift 用 NLTokenizer 按词切 | 官方用 soynlp 按词切；speech-swift 用 NLTokenizer 按词切 | 按空格 | 不要 | [代码][qfa-code]、[Swift 版][ss-textprep] |
| fa-zh | 逐汉字 | ✗ 只有普通话模型 | ✗ | ✗ | 英文词（`seg_dict`）[推断] | 不要；文本按字加空格 | [ModelScope][fazh-ms] |
| Whisper（stable-ts、WhisperKit、whisper.cpp） | 按完整 Unicode 字符切，可能一字或多字 | 只有 large-v3 系有 `yue` token；stable-ts 不把 `yue` 当无空格语言 | 同普通话 | 按空格 | 按空格 | 不要 | [tokenizer.py][whisper-tok]、[stable-ts][st-align]、[WhisperKit][wk-models] |
| WhisperX + wav2vec2 | zh-CN 模型逐字，约 3.5k 字表 | 没有默认；可换 `ctl` 粤语模型 | 汉字和假名模型逐字，约 2.3k 字表；或者用平假名模型，但要先转成读音 | 预组合音节，但 WhisperX 按空格切 | 字母 | 一般不要；日语平假名模型要读音 | [alignment.py][whisperx-align]、[zh][w2v-zh]、[ja][w2v-ja]、[ko][w2v-ko]、[Nightingale][nightingale] |
| SenseVoice / Dolphin CTC（自己写 Viterbi） | 按模型的 BPE token，CJK 多为单字 [推断] | ✓ | ✓ | ✓ | SenseVoice ✓，Dolphin ✗ | 不要 | [SenseVoice][sensevoice-hf]、[Dolphin][dolphin-lang] |
| MMS_FA | 无声调拼音 | 也按普通话拼音 [推断] | 汉字按**汉语拼音**（错），要先转假名 | 罗马化方式 [未核实] | 字母 | **要**：罗马化，日语还要读音 | [uroman][uroman] |
| SOFA / HubertFA | 拼音→音素词典 | SOFA 有一个社区粤语模型 | 罗马字词典 | 没有模型 | CMUdict | **要**：拼音、粤拼、罗马字 | [SOFA][sofa-models]、[HubertFA][hfa-rel] |
| MFA（sherpa-onnx 的 GMM 对齐器） | mandarin_mfa；sherpa 版逐汉字 | ✗ 没有模型 | japanese_mfa，要 sudachi | korean_mfa | english_mfa | **要**：发音词典 / G2P | [MFA 模型][mfa-index]、[sherpa][sherpa-mfa] |
| NFA + NeMo CTC | citrinet zh，字符词表 | ✗ | parakeet-ja | ✗ | parakeet 系 | 不要 | [citrinet][citrinet-zh]、[parakeet-ja][parakeet-ja] |

### 3.3 分语言要点

**普通话**

- 汉字几乎都是一字一音节（"nearly always a single syllable"）[Wikipedia][wiki-hanzi]。所以"逐字"天然就是逐音节，和卡拉 OK 的高亮单位一致。
- 字级模型不需要 G2P。音素类对齐器要先用 pypinyin 之类转拼音。pypinyin 靠词组上下文挑多音字的读音，会出错，README 里专门有"拼音有误？"的 FAQ，建议用自定义词典或先用 jieba 分词 [pypinyin][pypinyin]。
- Qwen3-ForcedAligner 的官方代码把每个 CJK 汉字切成一个单元，中英混排里的拉丁词保持整词 [代码][qfa-code]。

**粤语**

- Cantopop 的歌词大多用现代书面中文写，也有用粤语口语写的；粤语有声调，传统上旋律要贴合字调 [Wikipedia][wiki-cantopop]。结果是**同一串汉字，按普通话读和按粤语读完全不同**：只懂普通话的模型（fa-zh、wav2vec2 zh-CN）给的声学预期是错的 [推断]。Nightingale 就是直接拿普通话的 wav2vec2 模型对粤语，属于凑合用 [文档][nightingale]。
- 原生支持粤语的选择很少：Qwen3-ForcedAligner（官方声明支持，但分语言 AAS 表里没有粤语这一行）[模型卡][qfa-card]、SOFA 的一个社区粤语模型（需要粤拼）[模型分享区][sofa-models]，以及几个能出逐 token 时间的 CTC 或 ASR 模型：SenseVoice（还有一个多训了 2.18 万小时粤语的派生版）、Dolphin（语言代码 `ct`，Apache-2.0）、Whisper large-v3（`yue` token）、wav2vec2 的 `ctl` 粤语模型（§2.1–2.3）。另有一个输出 Jyutping 的 CTC 模型 `hon9kon9ize/wav2vec2bert-jyutping`（基于 Common Voice 粤语数据），许可 [未核实] [HF][jyutping-w2v]。
- 没有公开的粤语流行歌对齐基准（§2.7）。

**日语**

- 每个假名对应一个音拍（mora）[Wikipedia][wiki-kana]。卡拉 OK 通常按假名逐拍高亮，而汉字往往一个字对应好几拍。
- 汉字通常有音读和训读，"only context can determine the intended reading"；熟字训的读音属于整个词，不能逐字拆开 [Wikipedia][wiki-kanji]。
- **歌词还常用注音给出非标准读法**：维基百科写着 "The song lyrics are often written in kanji pronounced quite differently from the furigana"（该句标了 citation needed）；义训（gikun）可以完全不顾汉字本身的读音 [Wikipedia][wiki-furigana]。词典式 G2P（MeCab、fugashi 等）会给出词典读音，和实际唱的对不上 [推断]。
- 对各方案的影响：
  - MMS_FA：uroman 把汉字当中文读，**必须先转成假名**再罗马化 [uroman][uroman]。
  - wav2vec2 平假名模型：Nightingale 先用 fugashi 把歌词转成平假名，按假名对齐，再把时间合回原来的词 [文档][nightingale]。
  - Qwen3-ForcedAligner：官方 Python 代码用 nagisa 按词切，不要求读音 [代码][qfa-code]。speech-swift 的 Swift 实现改用 `NLTokenizer(unit: .word)` 的词边界，明确"不按假名逐字切"，也没有传入预切单元的公开接口；要按假名或逐字切，只能把单元用空格隔开、语言参数走默认的空格分支，或者自己改它的 `TextPreprocessing.swift`（Apache-2.0）[源码][ss-textprep]。歌词读法和词典读法不一致时它的表现 [未核实]。
  - 歌词源如果带了注音或罗马字，应优先拿它来生成读音，不要自己猜 [推断]。Lyrimuse 的聚合方案本来就有一条"读音"轨道：日文用罗马音或假名，粤语用粤拼，普通话用拼音，逐音节的优先，都没有时由本地 `Romanizer` 生成（见 `../02-implementation-plan.md` 和 `../README.md`）。
- macOS 自带的 `CFStringTokenizer` 有 `kCFStringTokenizerAttributeLatinTranscription`，可以给 token 生成拉丁转写，可能是零打包的日语、中文读音来源。但文档没写支持哪些语言 [未核实]，要实测 [Apple][cf-latin]。

**韩语**

- 韩文字母按音节块拼写（moasseugi）[Wikipedia][wiki-hangul]，逐"字"对齐就是逐音节对齐。
- 拼写和发音会因连音等音变而不同，例如 "신을" 读作 "시늘"。音素类对齐器要用 g2pK（Apache-2.0）这类做音变的 G2P [g2pK][g2pk]。字级模型没有这个问题。
- Qwen3-ForcedAligner 的官方代码用 soynlp 按词切 [代码][qfa-code]，speech-swift 用 `NLTokenizer` 按词切 [源码][ss-textprep]。要逐音节，可以把每个音节块当一个单元送进去：模型训练时 start/end 槽是随机插在词或字之后的 [技术报告][qasr-paper]，所以这样做大概可行 [推断]。

**英语**

- 词就是单元。卡拉 OK 要按音节高亮的话，还得再切音节：Wav2Karaoke 用 MFA 加 Pyphen 来切，发现正字法音节和语音音节常对不上，比如 "ty-pi-cal" 和 "typ-i-cal" [Wav2Karaoke][wav2karaoke]。

### 3.4 80 ms 和 20 ms

- Qwen3-ForcedAligner 的时间槽是 80 ms 一格 [技术报告][qasr-paper]。CTC 类的 wav2vec2 和 MMS 是 20 ms 一帧 [MMS ONNX 卡][mmsfa-onnx]；SenseVoice 是 60 ms 一帧 [model.py][sensevoice-src]；fa-zh 约 20 ms [推断，见 1.1]。
- 唱快歌时一个字只有一两百毫秒，80 ms 的量化会让相邻字的边界抖动一格 [推断]。好在显示层只需要"哪个字正在唱"，±40 ms 的量化误差在可接受范围内 [推断]。如果要更细，可以在 Qwen3 给出的边界附近，再用 20 ms 的 CTC 后验或能量起音做局部细化（§5）。

## 4. 许可证与分发风险（不是法律意见）

### 4.1 依据（原文摘录）

- **GPLv3 §10**："You may not impose any further restrictions on the exercise of the rights granted or affirmed under this License." §7 把一切非宽松附加条款都算作 "further restrictions"，接收者可以直接删掉 [GPLv3][gpl3]。
- **GPLv3 §5 聚合**："Inclusion of a covered work in an aggregate does not cause this License to apply to the other parts of the aggregate." 前提是这个合集的版权不被用来限制用户在各个组成作品许可之外的权利 [GPLv3][gpl3]。GPL FAQ 补充：聚合里可以有非自由组件；编进同一个可执行文件的，肯定算一个程序 [GPL FAQ #MereAggregation][gpl-faq-agg]。
- **GPLv3 §12**：如果无法同时满足 GPL 和其他义务，就不能分发 [GPLv3][gpl3]。
- **解释器类比**：GPL FAQ 认为，被一个普通解释器执行的程序只是数据，"there are no requirements about licensing that data to anyone" [GPL FAQ #IfInterpreterIsGPL][gpl-faq-interp]。Lyrimuse 加载 ONNX 或 Core ML 模型的情形与此相近：GPL 不会传染到权重上 [推断]。反过来，权重的许可也不因此失效。
- **FSF 许可证列表**（gnu.org 当时返回 429 限流，原文从镜像读取，规范链接见右）[FSF 列表][fsf-list]：
  - CC BY 4.0："compatible with all versions of the GNU GPL"。
  - CC BY-SA 4.0：与 GPLv3 **单向**兼容。
  - CC NonCommercial："does not qualify as free"。
  - Apache-2.0："compatible with version 3 of the GNU GPL"。
- **Creative Commons 的兼容声明**：GPLv3 在 2015-10-08 被宣布为 BY-SA 4.0 的兼容许可；BY-NC-SA 4.0 "Currently, no non-CC licenses have been designated as compatible" [CC 兼容页][cc-compat]。
- **CC BY-NC 4.0 正文** [CC BY-NC 4.0][cc-bync]：
  - NonCommercial 的定义是 "not primarily intended for or directed towards commercial advantage or monetary compensation"。
  - 改编物（Adapted Material）同样只能非商业使用。
  - §2(a)(5)(B) 禁止对下游附加限制。
- **没写许可等于没有授权**："the work is under exclusive copyright by default"；能在 GitHub 上看到和 fork，"does not imply that you are permitted to use, modify, or share" [choosealicense][nolicense]。

### 4.2 按权重许可分类

| 权重许可 | 本文涉及的例子 | 打进 GPL 安装包 | 由用户按需下载 | 主要风险 |
|---|---|---|---|---|
| Apache-2.0 | Qwen3-ForcedAligner、Qwen3-ASR、Fun-ASR-Nano、Dolphin、wav2vec2 系（facebook、jonatasgrosman、kresnik、ctl）、Paraformer-zh、FireRedASR2 | 可以。随包带上 LICENSE，有 NOTICE 也要带上 | 可以 | 低 |
| MIT | Whisper（见 §2.1） | 可以 | 可以 | 低 |
| GPL-3.0 | AutoLyrixAlign 的代码和模型（另有商业授权）| 许可上可以，两边同为 GPL；但它是 Kaldi 管线，平均内存 13.7 GB，技术上嵌不进 App | — | 许可风险低，工程上不可行 [GitHub][autolyrix]、[Demirel][demirel] |
| CC BY 4.0 | NeMo 的 citrinet-zh、parakeet-ja、Parakeet v2/v3（§2.4）；MFA 的模型、词典和 G2P（§2.5）；Wang 2023 的对齐权重（§2.7） | 可以。要署名并注明改动，比如量化 | 可以 | 低。FSF 认为它与 GPL 兼容 |
| Apache-2.0，但训练数据有用途限制 | ReazonSpeech 训练的日语 Zipformer：数据是 CDLA-Sharing-1.0，并限于"日本著作权法第 30 条之 4"的目的 [数据卡][reazon-data] | 权重本身可以；数据条款会不会约束模型的使用 [未核实] | 可以 | 中 |
| FunASR 模型协议 v1.1，**和 Apache-2.0 两处冲突** | fa-zh、SenseVoice-Small：HF 链到 FunASR 协议，ModelScope 写 Apache-2.0（§1.1、§2.3） | 如果按 FunASR 协议：技术上可以作为独立数据文件聚合分发，但条款不是自由许可（§3"仅供参考学习"、§4.2 禁止贬损、可单方修改） | 可以。下载前展示协议原文 | 中。可商用与否不明确；维护者说过可以商用，但后来又加注说那不是最终确认 [issue #334][sensevoice-334]；坚持自由许可的发行渠道和下游打包者可能不收 [推断] |
| NVIDIA Community Model License | 普通话 Parakeet（只在 NGC/Riva 上，需要登录） | 不建议，条款没细看 [未核实] | 下载要登录，不适合 | 高 [推断] |
| CC BY-NC 4.0 | MMS_FA | **不建议**。App 免费，不代表每个下游都是非商业用途。GPL 允许任何人收费分发程序，但只要包里带着 NC 权重，收费再分发（付费合集、企业部署）就会违反 NC。这在实际上限制了 GPL 给下游的权利 | 只能做成"用户明确选择的可选组件"，并标明"仅限非商业" | 高 |
| CC BY-NC-SA 4.0 | GTSinger 训练的 SOFA / HubertFA | 不建议。除了 NC，还有 SA：转成 Core ML 或量化后很可能算改编物，必须以 BY-NC-SA 发布，不能并入 GPL | 同上 | 高 |
| **没写许可** | SOFA、HubertFA 官方 release 与多数社区权重 | **不可以**，默认保留所有权利。要拿到作者的书面许可 | 让用户自己从原地址下载，App 只负责加载 | 高 |

### 4.3 对 Lyrimuse 的建议

1. **默认引擎只用 Apache-2.0、MIT、CC BY 4.0 的权重。** 这样安装包、Homebrew cask 和第三方重新打包都不受额外限制。
2. **NC 或没写许可的权重**：不进安装包，不进仓库，也不在发布 CI 里下载。如果要支持，就做成"实验功能，由用户自己下载"：
   - 下载前展示许可全文，并提示"仅限非商业用途"；
   - 本地记下来源 URL 和 SHA-256；
   - 权重放在 `~/Library/Application Support/…`，不放进 `.app`。
3. **训练数据的许可也要看。** 常用的中文和多语歌声数据集都是非商业许可：
   - Opencpop：CC BY-NC-ND 4.0 [Opencpop][opencpop-lic]
   - M4Singer：CC BY-NC-SA 4.0，另附赔偿条款 [M4Singer][m4singer-lic]
   - GTSinger：CC BY-NC-SA 4.0 [GTSinger][gtsinger-lic]

   这些许可本身都没说"用它训练出的模型"受不受约束。但模型作者常常会"随数据集"把权重也定为 NC，比如前面提到的 Silasimo 那两个模型。社区歌声对齐权重的权属普遍不清楚，这是 SOFA 和 HubertFA 路线的根本风险 [推断]。
4. **代码也要看。**
   - GPL FAQ 说 GPLv3 和 AGPLv3 允许互相链接 [GPL FAQ #AGPLGPL][gpl-faq-agpl]。所以 AGPL 的组件（aeneas、GitHub 上标 AGPL 的 whisper-timestamped、MIREX 评测脚本）可以组合进来，只是组合之后 AGPL 部分的网络交互条款仍然有效。
   - Park 2024 的实时对齐代码是 CC BY-NC 4.0，**不能**并入，只能借鉴方法自己重写（§5.2）。
   - 推理代码没写许可的（Wang 2023、Kick 2024），也只能照论文自己写。

---

## 5. 推荐方案

> **前提**：所有候选都**没有**在带伴奏的 CJK 流行歌上公开过逐字精度（§2.7、§3）。下面的选择依据是许可、语言覆盖、Apple Silicon 上能否落地、语音上的精度，再加上推理。上线前必须先跑 §5.5 的评测。

### 5.1 (a) 一行唱完后做离线逐行对齐

**首选：Qwen3-ForcedAligner-0.6B，通过 speech-swift 接入**

- **理由**：
  - 代码和权重都是 Apache-2.0。
  - 一个模型覆盖中、粤、日、韩、英，输入就是汉字或假名，不需要 G2P。
  - 在语音上精度最好：人工标注 AAS 32.4 ms，NFA 是 101.2 ms。
  - 已有 Swift Package，可走 MLX 或 Core ML [模型卡][qfa-card]、[speech-swift][speech-swift]。
- **用法**：
  - 已有行时间轴时，截取 `[行起点 − 0.3 s, 行终点 + 0.3 s]`，重采样到 16 kHz，连同这一行的文本一起送进去。中文和粤语逐字切，这是 speech-swift 的默认行为。日语想按假名切、韩语想按音节块切，就要改它的 `TextPreprocessing.swift`，加一个"传入预切单元"的接口（§3.3）。
  - 没有行时间轴时，先按段落或整首（≤ 270 s）对齐一遍，再按行切开 [对齐指南][soniqo-align]。
  - 前奏或长静音会让第一个词被标在 0 s 附近，所以先用 VAD 找人声起点 [对齐指南][soniqo-align]。
- **预算**：
  - 下载：Core ML INT4 约 630–662 MB，MLX 4-bit 979 MB [soniqo 模型目录][soniqo-arch]、[对齐指南][soniqo-align]。**按需下载**，不进安装包：许可允许打包，只是体积不合适。
  - 延迟：M2 Max 上 20 s 片段约 297 ms（Core ML FP16）[Core ML 卡][qfa-coreml]。输入形状固定为 30 s，所以每行耗时大致恒定，约 0.3 s 量级 [推断]。M1 等低端机要实测。
  - 内存：峰值 RSS 约 1.07 GB [Core ML 卡][qfa-coreml]。对菜单栏 App 来说偏大，用完就要卸载。
  - 系统版本：Lyrimuse 现在最低支持 macOS 14（`lyrimuse/Package.swift` 里是 `.macOS(.v14)`），而 speech-swift 要求 macOS 15+ [speech-swift][speech-swift]。SwiftPM 通常不允许依赖的最低版本高于宿主 [推断]，所以有三条路：
    - 把这个功能所在的模块提到 macOS 15+。
    - 只取 speech-swift 的对齐器代码自己移植，Apache-2.0 允许这样做。
    - 改用 mlx-audio-swift。它是 MIT，支持 macOS 14+，模型列表里有 Qwen3-ForcedAligner，但只列了 bf16（约 1.8 GB），对齐 API 也没有文档 [GitHub][mlx-audio-swift]。
- **已知短板**：
  - 80 ms 一格。
  - 不输出置信度：官方结果只有 text、start、end [模型卡][qfa-card]；speech-swift 的 `align()` 只取每个时间槽 logits 的 argmax，返回 `text/startTime/endTime` [源码][ss-aligner]。可以改成同时输出 softmax 最大概率，当作置信度用 [推断]。
  - 对齐器只评测过语音。
  - 一定会为每个字都给出时间，即使那个字根本没唱 [推断]。一个电台项目的 issue 也写道 "An aligner places a word somewhere even over silence"，所以每个词都要记置信度，置信度太低就退回行时间；这个项目同样选了 Qwen3-ForcedAligner 作默认、WhisperX 作备选，MMS 因为 NC 被排除 [WXYC][wxyc]。

**备选 1：CTC 模型 + 自己写 Viterbi**（和 §5.2 共用一套，许可干净）

- **模型**：
  - Dolphin base 的 CTC 分支：Apache-2.0，int8 99 MB，覆盖中、粤、日、韩 [sherpa 文档][sherpa-dolphin]、[GitHub][dolphin-gh]。
  - 英语用 `facebook/wav2vec2-base-960h`：Apache-2.0，94.4M 参数，378 MB FP32 [HF][w2v-en]。
- **好处**：
  - 帧级后验能直接给出置信度，也能做前缀对齐。
  - 体积在 0.1–0.5 GB 量级 [推断]。
  - wav2vec2 是 20 ms 一帧；Dolphin 的帧距 [未核实]。
- **代价**：
  - 两个模型都**没评测过唱歌**。
  - 歌词分词和 Viterbi 都要自己写。可以参考 icefall 基于 FST 的 CTC 对齐 [icefall][icefall-fa]，或 OpenAI、WhisperX 的 trellis 实现 [alignment.py][whisperx-align]。
  - sherpa-onnx 的 Swift/Go API 只返回解码文本和 token 时间，不暴露 logits [推断]，所以要直接用 ONNX Runtime 跑导出的模型，比如 sherpa 的 SenseVoice 导出脚本就直接输出 `logits` [导出脚本][sherpa-sv-export]。

**备选 2（只限普通话，证据最好）：Wang 2023 的 Whisper-medium 编码器 + BiGRU 对齐器**

- 带伴奏的普通话歌曲上，先用 HT Demucs 分离、再对齐，MAE 0.071 s。权重 CC BY 4.0，打包时署名即可 [论文][wang2023]、[Zenodo][wang-zenodo]。
- 代价：
  - 代码仓库没写许可，推理代码要照论文重写。
  - 要自己转成 Core ML 或 MLX。
  - checkpoint 压缩包有 5.8 GB（含转写模型），对齐用的那部分有多大 [未核实]。

**备选 3（下载最小、纯 Swift、支持 macOS 14）：WhisperKit 的 `prefixTokens` 强制解码 + 对齐头 DTW**

- MIT；base 约 147 MB，small 压缩版 216 MB [HF][wk-hf]。
- Whisper 在唱歌上计时很弱，微调后的时间戳 token 在混音上 MAE 0.822 s [Wang 2023][wang2023-ar5iv]；用 `prefixTokens` 做强制对齐的路子也没验证过 [TextDecoder.swift][wk-decoder]。
- 只适合当评测里的对照组。

**不推荐当默认方案的**：

- MMS_FA：NC 许可（§4）。
- SOFA 和 HubertFA：权重没写许可或是 NC，要 G2P，也没有精度数字。
- MFA：嵌不进 App；GMM 语音模型（§2.5）。
- fa-zh：38M 很轻，但只支持普通话，权重许可两处冲突，长音频明显退化（§1.1）。如果确认以 ModelScope 的 Apache-2.0 为准，可以留作普通话的轻量备选。

### 5.2 (b) 近实时跟踪当前唱到哪

**思路**：

- 行级位置交给已有的 LRC 行时间轴。
- 行内位置用 **CTC 帧后验加"开放终点"的 Viterbi**：只在当前行的 token 序列上解码，路径允许停在任意一个 token 上。每 200–320 ms 用最近 2–4 s 的音频更新一次，输出"当前唱到第几个字"，并保证只往前走。
- 这一行唱完后，再用 §5.1 的离线结果覆盖掉临时结果。

**为什么不用 Qwen3-ForcedAligner 做实时**：

- 它是"整段文本对整段音频"的一次性预测，官方的流式模式只给转写，不给时间戳 [模型卡][qfa-card]。
- 送进去半句音频配整句文本，它也会把所有字都塞进这段音频里 [推断]。
- 而 CTC 后验天然支持"前缀对齐"，帧距 20–60 ms（wav2vec2 是 20 ms，SenseVoice 是 60 ms），还能顺带给出置信度 [推断]。

**模型选择**（按许可安全度排序）：

1. **Dolphin base CTC + wav2vec2-base-960h（英语）**：都是 Apache-2.0，int8 合计估计 0.2 GB 左右 [推断]（Dolphin int8 是 99 MB [sherpa 文档][sherpa-dolphin]）。
2. **SenseVoice-Small int8**：228 MB，一个模型覆盖五种语言，60 ms 一帧；A800 上 10 s 音频只要 70 ms [论文][sensevoice-paper]，M 系芯片上的速度 [未核实]。**权重许可两处冲突**（§2.3），书面确认前只做实验。
3. **中英两种语言可以加 KWS**：sherpa-onnx 的流式关键词检测，模型很小（编码器约 4.4 MB），关键词可以在运行时逐流设置，用来判断"下一行开始唱了"并纠正行级漂移 [KWS 文档][sherpa-kws-doc]。KWS 权重的许可 [未核实]。
4. **零打包的近实时替代**：SpeechTranscriber 的 volatile 结果，见 §5.3。

**运行时**：

- 用 ONNX Runtime，先走 CPU：sherpa-onnx 的实测里 Core ML EP 在 M2 Max 上比 CPU 还慢 [issue #2409][sherpa-2409]。
- 如果用 sherpa-onnx 的预编译库，要先确认它在 macOS 14 上能启动 [issue #3840][sherpa-3840]。

**研究参考**：Park et al. 2024 用在线时间规整做实时歌词跟踪，在古典歌曲上 AAE 376 ms，75% 落在 300 ms 以内 [论文][park2024]。可以借鉴它的做法（OLTW、160 ms 缓冲），但它的代码是 CC BY-NC 4.0，**不要复制代码** [GitHub][park-gh]。

**预算**（目标值 [推断]）：

- 端到端延迟 ≤ 300 ms。
- 常驻内存 ≤ 300 MB。
- M1 上单核占用低于 10%。
- 超出预算就降级成"只用行时间轴 + §5.3 的启发式"。

### 5.3 (c) 零打包兜底（不随 App 带模型，也不额外下载）

1. **macOS 26+：SpeechTranscriber 转写，再做文本对齐。**
   - 做法：打开 `.audioTimeRange`，拿到每个 run 的时间 [Apple][sa-attr]。把转写结果和已知歌词做全局对齐（Needleman–Wunsch；CJK 先转成拼音或假名，以容忍同音字），把匹配上的字当锚点，没匹配上的字在相邻锚点之间按音节数插值 [推断]。这一步可以复用 Lyrimuse 聚合方案里已有的"字符级 NW 对齐"（`../README.md` F 阶段）。
   - 优点：模型由系统下载和管理，不占 App 体积 [WWDC25][wwdc25]；普通话和粤语的 locale 已有多人在实机上看到（§2.6）。
   - 限制：
     - 不能喂已知歌词，contextual strings 对 SpeechTranscriber 不起作用 [论坛 811083][sa-noctx]。
     - `ja_JP`、`ko_KR` 能不能用 [未核实]。
     - run 的粒度 [未核实]。
     - 唱歌下的表现完全未知。
2. **macOS 14–15：SFSpeechRecognizer 离线识别。**
   - 可以用 `contextualStrings`（≤ 100 条短语）或自定义 LM（macOS 14+）把识别偏向歌词 [Apple][sf-ctx]、[Apple][sf-clm]。
   - 离线 locale 要在运行时查 `supportsOnDeviceRecognition`。按键盘听写清单推测，普通话（台湾）只能走服务端，所以要关掉（§2.6）。
   - macOS 26+ 上如果想把识别偏向歌词，可以改用 DictationTranscriber：它是 26.0 才有的，用的是同一套旧模型，但支持 contextual strings 和自定义 LM [Apple][sa-dt]。
3. **最后一层：纯信号启发式，没有任何模型。**
   - 在行时间轴之内，按音节数分配每个字的时长：中文和粤语一字一音节，日语按假名数，韩语按音节块，英语按音节估计。
   - 再把边界吸附到 tap 音频里的人声能量或起音峰上（比如 200–4000 Hz 带内的谱通量）。
   - 精度未知 [推断]，但永远可用。
4. **不推荐 TTS + DTW**：aeneas 自己就说它 "not suitable for song captioning" [aeneas][aeneas]。

### 5.4 检测和修正不准的逐字时间

- 拿已有的逐字时间和对齐器的输出逐字比较：先算整行的中位偏移，修正整体平移（思路同 YouLy+ 的分块中位平移，`../README.md`）；再看剩下的逐字偏差 [推断]。
- 判定规则举例 [推断]：一行里超过 30% 的字偏差大于 0.3 s，或者中位偏差大于 0.15 s，就标为"可疑"。
- 有 CTC 后验时，可以算"按现有时间切分的对数似然"和"最优对齐的对数似然"之差，差值大的字就是可疑的字 [推断]。
- 人工制作的逐字 TTML 默认不覆盖。只在置信度高时替换，并在 TTML 的出处元数据里记下"由音频对齐修正"。聚合方案的出处元数据本来就有"对齐置信度"这一项（`../README.md`）。

### 5.5 上线前要跑的评测

- **参考数据**：手头已有逐字或逐音节时间轴的歌，比如 Apple Music 的音节级 TTML，正好可以当内部评测的参考答案 [推断]。每种语言 10 首以上，包括快歌、拖腔、合唱、中英混。
- **指标**：AAE、MedAE、PCO@0.3 s 和 @0.1 s（MIREX 口径，§2.7），按语言分别统计。
- **对照组**：混音直送 vs. 先做 HT Demucs 分离；Qwen3（INT4 和 8-bit）vs. CTC 备选 vs. §5.3 启发式。
- **资源**：在 M1 8 GB 和最新机型上，记录每行延迟、峰值内存、首次加载时间。


---

## 参考链接

<!-- 第 1 节 -->
[fazh-readme]: https://huggingface.co/funasr/fa-zh/raw/main/README.md
[fazh-config]: https://huggingface.co/funasr/fa-zh/raw/main/config.yaml
[fazh-files]: https://huggingface.co/funasr/fa-zh/tree/main
[fazh-ms]: https://www.modelscope.cn/api/v1/models/iic/speech_timestamp_prediction-v1-16k-offline
[funasr-paper]: https://arxiv.org/abs/2305.11013
[funasr-readme]: https://github.com/modelscope/FunASR
[funasr-license]: https://github.com/modelscope/FunASR/blob/main/MODEL_LICENSE
[qasr-gh]: https://github.com/QwenLM/Qwen3-ASR
[st-gh]: https://github.com/jianfch/stable-ts
[st-pypi]: https://pypi.org/project/stable-ts/
[st-align]: https://github.com/jianfch/stable-ts/blob/main/stable_whisper/alignment.py
[whisper-internal]: https://arxiv.org/abs/2509.09987
[sofa-gh]: https://github.com/qiuqiao/SOFA
[sofa-rel]: https://api.github.com/repos/qiuqiao/SOFA/releases
[sofa-backbone]: https://github.com/qiuqiao/SOFA/tree/main/modules/layer/backbone
[sofa-block]: https://github.com/qiuqiao/SOFA/tree/main/modules/layer/block
[sofa-models]: https://github.com/qiuqiao/SOFA/discussions/categories/pretrained-model-sharing
[sofa-combined]: https://huggingface.co/Silasimo/SOFA-combined
[hfa-gh]: https://github.com/wolfgitpr/HubertFA
[hfa-rel]: https://github.com/wolfgitpr/HubertFA/releases
[hfa-rel-api]: https://api.github.com/repos/wolfgitpr/HubertFA/releases
[hfa-gts]: https://huggingface.co/Silasimo/HubertFA-GTSinger
[cfa-gh]: https://github.com/MahmoudAshraf97/ctc-forced-aligner
[mmsfa-hf]: https://huggingface.co/MahmoudAshraf/mms-300m-1130-forced-aligner
[mmsfa-files]: https://huggingface.co/MahmoudAshraf/mms-300m-1130-forced-aligner/tree/main
[mmsfa-onnx]: https://huggingface.co/tatsu020/mms-300m-fa-onnx
[deskpai]: https://huggingface.co/deskpai/ctc_forced_aligner
[ta-mmsfa]: https://docs.pytorch.org/audio/main/generated/torchaudio.pipelines.MMS_FA.html
[uroman]: https://github.com/isi-nlp/uroman
[w2v2rs]: https://docs.rs/crate/wav2vec2-rs/latest/source/README.md
[qfa-card]: https://huggingface.co/Qwen/Qwen3-ForcedAligner-0.6B
[qfa-files]: https://huggingface.co/Qwen/Qwen3-ForcedAligner-0.6B/tree/main
[qasr-paper]: https://arxiv.org/html/2601.21337v2
[qfa-coreml]: https://huggingface.co/aufklarer/Qwen3-ForcedAligner-0.6B-CoreML-FP16
[qfa-mlx4]: https://huggingface.co/aufklarer/Qwen3-ForcedAligner-0.6B-4bit/tree/main
[soniqo-arch]: https://soniqo.audio/architecture
[soniqo-align]: https://soniqo.audio/guides/align
[qfa-gguf]: https://huggingface.co/Adit2K/Qwen3-ForcedAligner-0.6B-gguf
[qfa-code]: https://github.com/QwenLM/Qwen3-ASR/blob/main/qwen_asr/inference/qwen3_forced_aligner.py
[qfa-onnx]: https://huggingface.co/valoomba/Qwen3-ForcedAligner-0.6B-ONNX
[speech-swift]: https://github.com/soniqo/speech-swift
[ss-textprep]: https://github.com/soniqo/speech-swift/blob/main/Sources/Qwen3ASR/TextPreprocessing.swift
[ss-aligner]: https://github.com/soniqo/speech-swift/blob/main/Sources/Qwen3ASR/ForcedAligner.swift
[nightingale]: https://nightingale.cafe/docs/lyrics

<!-- 2.1 Whisper 系 -->
[whisper-gh]: https://github.com/openai/whisper
[whisper-v3]: https://huggingface.co/openai/whisper-large-v3
[whisper-tok]: https://github.com/openai/whisper/blob/main/whisper/tokenizer.py
[whisper-timing]: https://github.com/openai/whisper/blob/main/whisper/timing.py
[whisper-paper]: https://arxiv.org/abs/2212.04356
[wang2023-ar5iv]: https://ar5iv.labs.arxiv.org/html/2311.12488
[wcpp-rel]: https://github.com/ggml-org/whisper.cpp/releases/tag/v1.9.6
[wcpp-readme]: https://github.com/ggml-org/whisper.cpp/blob/master/README.md
[wcpp-models]: https://github.com/ggml-org/whisper.cpp/blob/master/models/README.md
[wcpp-hf]: https://huggingface.co/ggerganov/whisper.cpp/tree/main
[wcpp-89]: https://github.com/ggml-org/whisper.cpp/issues/89
[wcpp-h]: https://github.com/ggml-org/whisper.cpp/blob/master/include/whisper.h
[wcpp-src]: https://github.com/ggml-org/whisper.cpp/blob/master/src/whisper.cpp
[wcpp-1485]: https://github.com/ggml-org/whisper.cpp/pull/1485
[wcpp-4170]: https://github.com/ggml-org/whisper.cpp/pull/4170
[wcpp-270]: https://github.com/ggml-org/whisper.cpp/issues/270
[wcpp-3660]: https://github.com/ggml-org/whisper.cpp/pull/3660
[wcpp-3751]: https://github.com/ggml-org/whisper.cpp/pull/3751
[wk-readme]: https://github.com/argmaxinc/argmax-oss-swift/blob/main/README.md
[wk-rel]: https://github.com/argmaxinc/argmax-oss-swift/releases
[wk-110]: https://github.com/argmaxinc/argmax-oss-swift/releases/tag/v1.1.0
[wk-models]: https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/Models.swift
[wk-seeker]: https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/Text/SegmentSeeker.swift
[wk-decoder]: https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/TextDecoder.swift
[wk-hf]: https://huggingface.co/argmaxinc/whisperkit-coreml/tree/main
[mlxw-timing]: https://github.com/ml-explore/mlx-examples/blob/main/whisper/mlx_whisper/timing.py
[mlxw-pypi]: https://pypi.org/project/mlx-whisper/
[mlx-audio]: https://github.com/Blaizzy/mlx-audio
[mlx-audio-swift]: https://github.com/Blaizzy/mlx-audio-swift
[ct2-h]: https://github.com/OpenNMT/CTranslate2/blob/master/include/ctranslate2/models/whisper.h
[ct2-gh]: https://github.com/OpenNMT/CTranslate2
[fw-src]: https://github.com/SYSTRAN/faster-whisper/blob/master/faster_whisper/transcribe.py
[wts-api]: https://api.github.com/repos/linto-ai/whisper-timestamped
[wts-pypi]: https://pypi.org/pypi/whisper-timestamped/json

<!-- 2.2 WhisperX / wav2vec2 -->
[whisperx-pypi]: https://pypi.org/project/whisperx/
[whisperx-align]: https://github.com/m-bain/whisperX/blob/main/whisperx/alignment.py
[whisperx-1311]: https://github.com/m-bain/whisperX/issues/1311
[w2v-en]: https://huggingface.co/facebook/wav2vec2-base-960h
[w2v-zh]: https://huggingface.co/jonatasgrosman/wav2vec2-large-xlsr-53-chinese-zh-cn
[w2v-ja]: https://huggingface.co/jonatasgrosman/wav2vec2-large-xlsr-53-japanese
[w2v-ko]: https://huggingface.co/kresnik/wav2vec2-large-xlsr-korean
[w2v-yue]: https://huggingface.co/ctl/wav2vec2-large-xlsr-cantonese
[ta-fa-29]: https://docs.pytorch.org/audio/2.9.0/generated/torchaudio.functional.forced_align.html
[ta-210]: https://github.com/pytorch/audio/releases/tag/v2.10.0
[ta-fa-211]: https://docs.pytorch.org/audio/2.11/generated/torchaudio.functional.forced_align.html

<!-- 2.3 sherpa-onnx -->
[sherpa-gh]: https://github.com/k2-fsa/sherpa-onnx
[sherpa-lic]: https://github.com/k2-fsa/sherpa-onnx/blob/master/LICENSE
[sherpa-pypi]: https://pypi.org/project/sherpa-onnx/
[sherpa-pkg]: https://github.com/k2-fsa/sherpa-onnx/blob/master/Package.swift
[sherpa-xcf]: https://github.com/k2-fsa/sherpa-onnx/releases/expanded_assets/xcframework
[sherpa-202]: https://github.com/k2-fsa/sherpa-onnx/releases/tag/v2.0.2
[sherpa-3536]: https://github.com/k2-fsa/sherpa-onnx/issues/3536
[sherpa-3840]: https://github.com/k2-fsa/sherpa-onnx/issues/3840
[sherpa-2409]: https://github.com/k2-fsa/sherpa-onnx/issues/2409
[sherpa-2910]: https://github.com/k2-fsa/sherpa-onnx/issues/2910
[sherpa-mfa]: https://github.com/k2-fsa/sherpa-onnx/blob/master/scripts/mfa/README.md
[sherpa-capi]: https://github.com/k2-fsa/sherpa-onnx/blob/master/sherpa-onnx/c-api/c-api.h
[sherpa-sv]: https://k2-fsa.github.io/sherpa/onnx/sense-voice/pretrained.html
[sherpa-sv-hf]: https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/tree/main
[sherpa-sv-export]: https://github.com/k2-fsa/sherpa-onnx/blob/master/scripts/sense-voice/export-onnx.py
[sherpa-dolphin]: https://k2-fsa.github.io/sherpa/onnx/Dolphin/pretrained.html
[sherpa-para]: https://k2-fsa.github.io/sherpa/onnx/pretrained_models/offline-paraformer/paraformer-models.html
[sherpa-firered]: https://k2-fsa.github.io/sherpa/onnx/FireRedAsr/pretrained.html
[sherpa-zip-off]: https://k2-fsa.github.io/sherpa/onnx/pretrained_models/offline-transducer/zipformer-transducer-models.html
[sherpa-nemo-ja]: https://k2-fsa.github.io/sherpa/onnx/pretrained_models/offline-ctc/nemo/japanese.html
[sherpa-qwen3asr]: https://k2-fsa.github.io/sherpa/onnx/qwen3-asr/pretrained.html
[sherpa-kws]: https://k2-fsa.github.io/sherpa/onnx/kws/pretrained_models/index.html
[sherpa-kws-doc]: https://k2-fsa.github.io/sherpa/onnx/kws/index.html
[sensevoice-paper]: https://arxiv.org/html/2407.04051
[sensevoice-src]: https://github.com/modelscope/FunASR/blob/main/funasr/models/sense_voice/model.py
[sensevoice-hf]: https://huggingface.co/FunAudioLLM/SenseVoiceSmall/tree/main
[sensevoice-card]: https://huggingface.co/FunAudioLLM/SenseVoiceSmall/raw/main/README.md
[sensevoice-ms]: https://www.modelscope.cn/api/v1/models/iic/SenseVoiceSmall
[sensevoice-lic]: https://github.com/FunAudioLLM/SenseVoice/blob/main/LICENSE
[sensevoice-334]: https://github.com/FunAudioLLM/SenseVoice/issues/334
[wsyue]: https://huggingface.co/ASLP-lab/WSYue-ASR
[dolphin-gh]: https://github.com/DataoceanAI/Dolphin
[dolphin-lang]: https://github.com/DataoceanAI/Dolphin/blob/main/languages.md
[para-ms-onnx]: https://www.modelscope.cn/api/v1/models/iic/speech_paraformer-large-vad-punc_asr_nat-zh-cn-16k-common-vocab8404-onnx
[firered-gh]: https://github.com/FireRedTeam/FireRedASR2S
[reazon-k2]: https://huggingface.co/reazon-research/reazonspeech-k2-v2
[reazon-data]: https://huggingface.co/datasets/reazon-research/reazonspeech
[zip-ko]: https://huggingface.co/johnBamma/icefall-asr-ksponspeech-zipformer-2024-06-24

<!-- 2.4 NeMo -->
[nemo-lic]: https://github.com/NVIDIA-NeMo/NeMo/blob/main/LICENSE
[nfa-doc]: https://docs.nvidia.com/nemo/speech/latest/tools/nemo_forced_aligner.html
[citrinet-zh]: https://huggingface.co/nvidia/stt_zh_citrinet_1024_gamma_0_25
[parakeet-ja]: https://huggingface.co/nvidia/parakeet-tdt_ctc-0.6b-ja
[parakeet-zh-ngc]: https://catalog.ngc.nvidia.com/orgs/nvidia/teams/riva/models/parakeet-ctc-riva-0-6b-unified-zh-cn
[nemotron]: https://huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b
[parakeet-v2]: https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2
[parakeet-v3]: https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3

<!-- 2.5 MFA 及其他 -->
[mfa-gh]: https://github.com/MontrealCorpusTools/Montreal-Forced-Aligner
[mfa-rel]: https://github.com/MontrealCorpusTools/Montreal-Forced-Aligner/releases
[mfa-install]: https://montreal-forced-aligner.readthedocs.io/en/latest/installation.html
[kalpy]: https://github.com/mmcauliffe/kalpy
[mfa-pg]: https://montreal-forced-aligner.readthedocs.io/en/latest/user_guide/server/index.html
[mfa-example]: https://montreal-forced-aligner.readthedocs.io/en/latest/first_steps/alignment_example.html
[mfa-zh]: https://mfa-models.readthedocs.io/en/latest/acoustic/Mandarin/Mandarin%20MFA%20acoustic%20model%20v3_0_0.html
[mfa-ja]: https://mfa-models.readthedocs.io/en/latest/acoustic/Japanese/Japanese%20MFA%20acoustic%20model%20v3_0_0.html
[mfa-ko]: https://mfa-models.readthedocs.io/en/latest/acoustic/Korean/Korean%20MFA%20acoustic%20model%20v3_0_0.html
[mfa-en]: https://mfa-models.readthedocs.io/en/latest/acoustic/English/English%20MFA%20acoustic%20model%20v3_1_0.html
[mfa-index]: https://mfa-models.readthedocs.io/en/latest/acoustic/index.html
[mfa-dict]: https://mfa-models.readthedocs.io/en/latest/dictionary/index.html
[mfa-g2p]: https://mfa-models.readthedocs.io/en/latest/g2p/index.html
[mfa-paper]: https://arxiv.org/abs/2606.18466
[makediffsinger]: https://github.com/openvpi/MakeDiffSinger/tree/main/acoustic_forced_alignment
[ctcseg]: https://github.com/lumaku/ctc-segmentation
[gentle]: https://github.com/lowerquality/gentle
[icefall-fa]: https://k2-fsa.github.io/icefall/fst-based-forced-alignment/kaldi-based.html

<!-- 2.6 Apple -->
[sf-reqondevice]: https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition
[wwdc19]: https://developer.apple.com/videos/play/wwdc2019/256/
[sf-locales]: https://developer.apple.com/documentation/speech/sfspeechrecognizer/supportedlocales()
[apple-feat]: https://www.apple.com/macos/feature-availability/
[apple-feat-voice]: https://www.apple.com/macos/feature-availability/#accessibility-voice-over-live-speech-spoken-content
[sf-segment]: https://developer.apple.com/documentation/speech/sftranscriptionsegment
[sf-forum1]: https://developer.apple.com/forums/thread/665843
[sf-forum2]: https://developer.apple.com/forums/thread/128722
[sf-ctx]: https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/contextualstrings
[sf-clm]: https://developer.apple.com/documentation/speech/sfcustomlanguagemodeldata
[wwdc23]: https://developer.apple.com/videos/play/wwdc2023/10101/
[sa-st]: https://developer.apple.com/documentation/speech/speechtranscriber
[sa-dt]: https://developer.apple.com/documentation/speech/dictationtranscriber
[sa-attr]: https://developer.apple.com/documentation/speech/speechtranscriber/resultattributeoption
[sa-assets]: https://developer.apple.com/documentation/speech/assetinventory
[wwdc25]: https://developer.apple.com/videos/play/wwdc2025/277/
[sa-forum-dev]: https://developer.apple.com/forums/thread/802863
[sa-noctx]: https://developer.apple.com/forums/thread/811083
[sa-intel]: https://github.com/darlinghq/darling/pull/2739
[sa-hn]: https://hn.algolia.com/api/v1/items/48894752
[sa-argmax]: https://www.argmaxinc.com/blog/apple-and-argmax
[sa-openless]: https://github.com/Open-Less/openless/issues/1278
[sa-scrawl]: https://github.com/kitlangton/scrawl/issues/51
[sa-fluidvoice]: https://github.com/altic-dev/FluidVoice/issues/1202
[sa-beta-list]: https://antongubarenko.substack.com/p/ios-26-speechanalyzer-guide
[sa-iravoice]: https://dev.to/iravoice/apple-speechanalyzer-vs-whispercpp-a-40-speaker-mac-benchmark-40i4
[sa-runs]: https://www.theswift.dev/posts/save-speech-transcripts-without-losing-their-timestamps/
[sa-macstories]: https://www.macstories.net/stories/hands-on-how-apples-new-speech-apis-outpace-whisper-for-lightning-fast-transcription/
[avss-marker]: https://developer.apple.com/documentation/avfaudio/avspeechsynthesizer/write(_:tobuffercallback:tomarkercallback:)
[aeneas]: https://github.com/readbeyond/aeneas

<!-- 2.7 研究 -->
[vaglio]: https://program.ismir2020.net/static/final_papers/101.pdf
[mirex-eval]: https://github.com/georgid/AlignmentEvaluation
[stoller]: https://arxiv.org/abs/1902.06797
[durand]: https://arxiv.org/abs/2306.07744
[jamendo-hf]: https://huggingface.co/datasets/jamendolyrics/jamendolyrics
[dali-tismir]: https://transactions.ismir.net/articles/10.5334/tismir.30
[dali-gh]: https://github.com/gabolsgabs/DALI
[hclasx]: https://arxiv.org/abs/2307.04377
[kick]: https://www.research-collection.ethz.ch/server/api/core/bitstreams/1569974e-3b0f-46cf-b622-92411f1f7e26/content
[gupta]: https://arxiv.org/abs/1909.10200
[autolyrix]: https://github.com/chitralekha18/AutoLyrixAlign
[demirel]: https://arxiv.org/abs/2102.09202
[huang]: https://arxiv.org/abs/2202.01646
[huang-gh]: https://github.com/jhuang448/LyricsAlignment-MTL
[lrec-aria]: https://www.lsv.uni-saarland.de/wp-content/uploads/2026/04/LREC_2026_Audio_Lyrics_Alignment-11.pdf
[wang2023]: https://arxiv.org/abs/2311.12488
[wang-gh]: https://github.com/navi0105/LyricAlignment
[wang-zenodo]: https://zenodo.org/records/10373790
[stars]: https://arxiv.org/html/2507.06670v1
[songtrans]: https://arxiv.org/html/2409.14619v2
[chang-lee]: https://arxiv.org/abs/1701.06078
[lyricwhiz]: https://arxiv.org/html/2306.17103v4
[jamalt]: https://arxiv.org/html/2408.06370v1
[funasr-nano]: https://huggingface.co/FunAudioLLM/Fun-ASR-Nano-2512
[park2024]: https://arxiv.org/html/2401.09200v1
[park-gh]: https://github.com/laurenceyoon/real-time-lyrics-alignment
[brazier]: https://ar5iv.arxiv.org/html/2107.14496
[demucs]: https://github.com/facebookresearch/demucs
[htdemucs-lic]: https://huggingface.co/adefossez/HTDemucs/discussions/1
[elevenlabs-cue]: https://elevenlabs.io/blog/cue-aligner
[wxyc]: https://github.com/WXYC/media-worker/issues/8
[lyric-align]: https://pypi.org/project/lyric-align/
[kruspe]: https://arxiv.org/html/2403.09298v1

<!-- 第 3 节 -->
[wiki-hanzi]: https://en.wikipedia.org/wiki/Chinese_characters
[pypinyin]: https://github.com/mozillazg/python-pinyin
[wiki-cantopop]: https://en.wikipedia.org/wiki/Cantopop
[jyutping-w2v]: https://huggingface.co/hon9kon9ize/wav2vec2bert-jyutping
[wiki-kana]: https://en.wikipedia.org/wiki/Kana
[wiki-kanji]: https://en.wikipedia.org/wiki/Kanji
[wiki-furigana]: https://en.wikipedia.org/wiki/Furigana
[cf-latin]: https://developer.apple.com/documentation/corefoundation/kcfstringtokenizerattributelatintranscription
[wiki-hangul]: https://en.wikipedia.org/wiki/Hangul
[g2pk]: https://github.com/Kyubyong/g2pK
[wav2karaoke]: https://www.anlp.jp/proceedings/annual_meeting/2026/pdf_dir/C2-17.pdf

<!-- 第 4 节 -->
[gpl3]: https://www.gnu.org/licenses/gpl-3.0.en.html
[gpl-faq-agg]: https://www.gnu.org/licenses/gpl-faq.html#MereAggregation
[gpl-faq-interp]: https://www.gnu.org/licenses/gpl-faq.html#IfInterpreterIsGPL
[gpl-faq-agpl]: https://www.gnu.org/licenses/gpl-faq.html#AGPLGPL
[fsf-list]: https://www.gnu.org/licenses/license-list.html
[cc-compat]: https://creativecommons.org/share-your-work/licensing-considerations/compatible-licenses/
[cc-bync]: https://creativecommons.org/licenses/by-nc/4.0/legalcode.en
[nolicense]: https://choosealicense.com/no-permission/
[opencpop-lic]: https://wenet-e2e.github.io/opencpop/liscense/
[m4singer-lic]: https://raw.githubusercontent.com/M4Singer/M4Singer/master/dataset_license.md
[gtsinger-lic]: https://raw.githubusercontent.com/AaronZ345/GTSinger/main/dataset_license.md
