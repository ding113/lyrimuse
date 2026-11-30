# 现场音频 ↔ 歌词对齐：人声分离、采集与 DRM、实时/流式对齐

> **日期**：2026-11-29　**分支**：lyrics-rewrite
>
> **范围**：本文只讲对齐模型的"周边"，包括人声分离、从播放器拿到音频（含 DRM 与权限）、实时/流式对齐方法、可期待的精度，以及 macOS 上的工程取舍。对齐模型本身（FunASR、stable-ts/Whisper、SOFA、HubertFA、MMS_FA、Qwen3-ForcedAligner…）的核实与选型见同目录的 `models.md`。
>
> **方法**：网页调研，加上对 Lyrimuse 代码的只读阅读。没有下载或运行任何模型，文中所有速度和精度数字都是别人发表或自报的。
>
> **图例**
> - **[未核实]**：找不到一手来源，或来源之间互相矛盾；
> - **[推断]**：本文作者根据已引用的事实推出来的，没有直接来源；
> - **[部分核实]**：只看到搜索摘要或二手转述，原文没能打开；
> - **[代码]**：Lyrimuse 仓库里的事实，后面跟着 `路径:行号`。
>
> **已有决策**：`02-implementation-plan.md` 第 20–34 行已经定下"音频对齐"的路线和仲裁阈值 [代码: docs/research/lyrics-rewrite/02-implementation-plan.md:20-34]：
> 1. 实时：用前几句的人声起音估出整体偏移和漂移，只校正行级；
> 2. 异步：第一次完整播放结束后，对录下的音频做逐字精对齐；
> 3. 仲裁：小偏差 ≤250ms 用模型，大偏差 >600ms 进入仲裁。
>
> 第 1 条中"整体偏移"的仲裁已在 `lyrimuse-engine/lyricsagg/audio.go` 实现。本文的建议按这三条展开。

---

## 0. 结论速览

- **采集可行。** 现有的进程级 tap 能读到 Apple Music 在线曲库的声音，也能读到 Spotify 桌面版的声音。
  - Apple Music：唯一的一手实测来自开源项目 Vocalizer。在 macOS 27.0.1 上，tap `com.apple.Music` 拿到了真实信号（RMS 0.07–0.18），而这些在线曲库歌曲带 FairPlay（[vocalizer-mac](https://github.com/0xArx/vocalizer-mac)）。
  - 没有测过的情形：下载到本地的受保护曲目、无损、杜比全景声、AirPlay 输出、Safari 网页版。苹果的文档也没有说 tap 会屏蔽 DRM 内容。这几项都标 [未核实]，需要自己在多个系统版本上测。
  - Spotify 桌面版的输出本身没有 DRM 障碍。Lyrimuse 已经把它的 helper 进程纳入 tap 目标 [代码: lyrimuse/Sources/LyrimuseCore/Local/ProcessAudioTap.swift:231-233]。
- **分离要不要做，取决于对齐模型。**
  - 用语音或干声训练的对齐器，必须先分离。目前开源可选的对齐器几乎都属于这一类。
  - 已发表的对照：
    - Stoller 2019 在 Jamendo 上，直接用混音时平均误差 0.82s，分离后降到 0.39s（[Demirel 2021 表 1](https://arxiv.org/abs/2102.09202)）；
    - 普通话 Whisper 方案中，直接用混音 0.098s，用 HTDemucs 分离后 0.071s，改用 Spleeter 分离反而变成 0.123s（[Wang 2023](https://arxiv.org/abs/2311.12488)）。
  - 也就是说，**差的分离器比不分离还糟**。
- **分离器推荐 UVR 的 MDX-Net 人声模型**（Voc FT 约 32MB，或 9482 约 15MB），转成 Core ML fp16 跑在 ANE 上，STFT 放在 vDSP 里做。
  - 速度：Vocalizer 实测 5.94 秒的窗口在 ANE 上只要 99ms，GPU 上要 313ms。
  - 许可：UVR 声明这些模型按 MIT 授权，要求注明出处。
  - 高质量可选项：MelBand RoFormer（Kim 版，MIT，403MB，适合在 GPU 上离线跑）。
  - HTDemucs 的代码是 MIT，但作者自己说权重的许可"不清楚"，不建议随 GPL 应用分发。
  - 避开：Open-Unmix umxl（CC BY-NC-SA，含非商用条款）、Spleeter（质量低）、viperx BS-RoFormer（许可不明）。
- **精度预期**
  - 离线、西方流行乐：当前最好的系统在 Jamendo 上词起点平均绝对误差约 0.15–0.25s，0.3 秒内命中率 92–94%（[Durand 2023](https://arxiv.org/html/2306.07744v1)、[Huang 2022](https://arxiv.org/abs/2202.01646)）；报了中位数的系统在 0.05–0.10s（[Demirel 2021](https://arxiv.org/abs/2102.09202)）。
  - 中文：只有 MIR-1k 卡拉 OK 业余演唱集上的字级数字，0.071s。日语、韩语、粤语没找到可比的公开数字，必须本地实测。
  - 流式：已发表的在线系统，平均误差 0.4–1.0s，0.3 秒内命中率约 75%（只有 Park 报了这一项）（[Park 2024](https://arxiv.org/abs/2401.09200)、[Brazier & Widmer 2021](https://arxiv.org/abs/2107.14496)）。
- **实时逐字高亮不现实。** 音频证据总要晚 0.5–2 秒才能确认 [推断]，所以实时用途只适合校正行级偏移和漂移，这和已有决策①一致。逐字精对齐应该放在异步一侧，也就是决策②。
  - Lyrimuse 的问题比通用乐谱跟随简单：播放位置已知，又有行级时间，所以重复的副歌不会让它"迷路"。
- **工程**
  - 分离用 Core ML，卷积网络放 ANE，长序列 Transformer 放 GPU。
  - 不建议用 ONNX Runtime 的 CoreML EP：它不支持 STFT、DFT、LSTM，动态形状会拖慢性能，编译一次可能要几分钟。
  - MLX 只跑 CPU 和 GPU，不用 ANE。
- **隐私承诺要改。** 现在的权限说明和功能清单都写着"只读取音量、不保存声音" [代码: lyrimuse/build.sh:986-987；docs/feature-list.zh-CN.md:625]。逐字对齐要把整首歌的音频留在内存里分析，所以这两处文案必须改，并且应该单独给一个开关。

---

## 1. 人声分离候选

### 1.1 对齐到底需不需要分离：已发表的对照数字

| 研究 | 对齐器类型 | 输入条件 | 数据集与指标 | 结果 |
|---|---|---|---|---|
| Stoller 2019（数字转引自 [Demirel 2021 表 1](https://arxiv.org/abs/2102.09202)） | 端到端字符识别，用 4.4 万首内部歌曲训练 | SD1 用混音；SD2 用 Wave-U-Net 分离的人声 | Jamendo，词级 Mean AE / Median AE / PCS（0.3 秒内命中率） | SD1：0.82 / 0.10 / 0.85<br>SD2：**0.39** / 0.10 / 0.87 |
| Demirel 2021（[arXiv](https://arxiv.org/abs/2102.09202)） | 用干声训练的混合 ASR | DE1 用 Demucs 分离；DE2 用 Spleeter 分离 | Jamendo，同上 | DE1：**0.31** / 0.05 / 0.93<br>DE2：0.38 / 0.05 / 0.90 |
| Gupta 2020（[arXiv](https://arxiv.org/abs/1909.10200)） | 混合 ASR，用 DALI 训练 | 分离后人声训练的模型 vs 直接用混音、按曲风训练的模型 | Mauch / Hansen / Jamendo，AE（秒） | 分离：3.62 / 0.67 / 0.39<br>混音：**0.21 / 0.18 / 0.22** |
| Wang 2023 普通话（[arXiv](https://arxiv.org/abs/2311.12488)） | 适配到普通话单声部演唱的 Whisper | HTDemucs / Spleeter / 不分离 | MIR-1k 混音，字级 MAE（秒） | HTDemucs **0.0709**<br>Spleeter 0.1231<br>不分离 0.0980 |
| Durand 2023（[arXiv](https://arxiv.org/html/2306.07744v1)） | 对比学习嵌入，120 万参数 | 文中没有分离步骤 | Jamendo 英语，AAE / PCO | 0.15s / 92% |
| Huang & Benetos 2025（[ISMIR LBD](https://ismir2025program.ismir.net/lbd_412.html)） | 多语言对齐 | 三种常用分离器 vs 干净人声 | MUSDB18 测试集加词级标注；Multi-Lang Jamendo | 只有定性结论：分离器之间差别很大，人声质量越高、对齐越准。摘要里没有数字 |

要点：

1. **训练数据和测试输入要匹配。**
   - 用语音或干声训练的模型，喂混音会退化得很厉害。上表 Stoller 一行，平均误差 0.82s，分离后是 0.39s。
   - 用混音训练的模型不需要分离，反而是分离后的输入会伤害它。
     - Gupta 2020 在 Mauch 集上的对照：分离后训练的模型 3.62s，直接用混音的 0.21s。
     - 原因：Mauch 集有很长的间奏，分离模型在长段无人声处对不齐（[Gupta 2020](https://arxiv.org/abs/1909.10200)）。
2. **分离器的质量直接决定收益。**
   - Demucs 比 Spleeter 好：英语 0.31s 对 0.38s，普通话 0.071s 对 0.123s。
   - 而且 Spleeter 比不分离还差：普通话 0.123s 对 0.098s（[Wang 2023](https://arxiv.org/abs/2311.12488)）。
   - ISMIR 2025 的结论一致：人声越干净，对齐越准（[Huang & Benetos 2025](https://ismir2025program.ismir.net/lbd_412.html)）。
3. **均值改善大，中位数改善小。**
   - Stoller 一行，分离前后中位数都是 0.10s，均值却从 0.82s 降到 0.39s。
   - 说明分离主要消掉的是"整句对错"这种大误差的长尾，而不是把每个字都对得更细 [推断]。
4. **对 Lyrimuse 的含义**：`models.md` 里的候选，FunASR、MMS_FA、Qwen3-ForcedAligner 是语音模型，SOFA、HubertFA 是干声演唱模型，stable-ts 作者给音乐的唯一建议也是先用 Demucs 分离，所以**默认要分离**。要是将来换成用混音训练的歌词对齐模型，就重新做不分离的对比。

### 1.2 候选一览

SDR 默认是 MUSDB18-HQ 测试集上的人声成绩，按 SiSEC18 的算法，即各 1 秒片段 SDR 的中位数再取中位数（[HTDemucs 论文](https://arxiv.org/abs/2211.08553)）。"multisong" 是 MVSep 的另一个测试集，跟 MUSDB 的数字不能直接比较。

| 候选 | 人声 SDR | 体量 | Apple Silicon 上的速度 | 窗口 / 前瞻 | 流式可行性 | 代码许可 | 权重许可 |
|---|---|---|---|---|---|---|---|
| **HTDemucs**（v4） | 不加外部数据 7.93<br>加 800 首 8.93<br>微调后 9.20<br>稀疏注意力版 9.37（未发布）（[论文表 1](https://arxiv.org/abs/2211.08553)） | 2690 万–4140 万参数（论文表 2）<br>约 160MB（[demucs-mlx](https://huggingface.co/ssmall256/demucs-mlx)）<br>Core ML fp32 版约 405MB（[slaughters85j](https://huggingface.co/slaughters85j/htdemucs-coreml)） | M4 Max 上 195 秒的歌：PyTorch CPU 52.3s，MPS 6.9s，MLX 2.7s（约 72 倍实时）（[demucs-mlx](https://pypi.org/project/demucs-mlx/1.1.0/)）<br>M1 Ultra 上 Core ML：每个 7.8 秒块 0.18s，约 42 倍实时；纯 CPU 约 11.5 倍（[slaughters85j](https://huggingface.co/slaughters85j/htdemucs-coreml)） | 段长 7.8s 且不能更长，默认重叠 25%（[README](https://github.com/adefossez/demucs)） | 只能分块，时延至少几秒。缩短窗口会掉质量：用 3.4 秒段训练时整体 SDR 只有 8.17，7.8 秒段是 8.70（论文表 2） | MIT | **作者写明"不清楚"**：MUSDB 里有只能用于研究的数据。6 音轨版用 Meta 内部数据训练，"可能适用 CC-NC-BY" |
| **htdemucs_ft** | 同上，略好 | 4 个模型组成的集合 | 约 4 倍于 htdemucs 的计算量（[README](https://github.com/adefossez/demucs)） | 同上 | 同上 | MIT | 同上 |
| **KUIELab MDX-Net** | 9.00，不加外部数据（[HTDemucs 表 1](https://arxiv.org/abs/2211.08553)） | — | — | — | 可分块 | MIT（[repo](https://github.com/kuielab/mdx-net)） | — |
| **UVR MDX-Net 人声模型**（Voc FT、9482 等） | Vocalizer 用自己的 60 秒测试：MDX-Net 质量档 10.56dB，"真实歌曲约 10–11dB"（不是标准评测）（[vocalizer-mac](https://github.com/0xArx/vocalizer-mac)） | Core ML fp16：9482 约 15MB，Voc FT 约 32MB（[gyoom/UVR-MDX-CoreML](https://huggingface.co/gyoom/UVR-MDX-CoreML)） | ANE / GPU：256 帧（5.94s）99 / 313ms<br>64 帧 24–31 / 80ms<br>32 帧 12 / 42ms（[Vocalizer](https://github.com/0xArx/vocalizer-mac)） | 实时档：窗口 0.74s，步长 46ms，前瞻 23ms，算法时延 157ms<br>质量档：窗口 5.9s，步长 1s，前瞻 0.5s，算法时延 1.59s | **已有人做成流式**。时延从 3.5s 降到 157ms 只损失约 0.6dB（[Vocalizer](https://github.com/0xArx/vocalizer-mac)） | MIT（[UVR](https://github.com/Anjok07/ultimatevocalremovergui)） | UVR 说明"请按 MIT 许可注明 UVR"。但存放权重的 [TRvlvr/model_repo](https://github.com/TRvlvr/model_repo) 没有 LICENSE 文件，训练数据也不明 [部分核实] |
| **MDX23C**（ZFTurbo） | multisong 10.17（[MSST 表](https://github.com/ZFTurbo/Music-Source-Separation-Training/blob/main/docs/pretrained_models.md)） | — | — | — | 可分块 | MIT | 逐个查看 [未核实] |
| **BS-RoFormer** | 不加外部数据：L6 10.78，L9 11.02<br>加 500 首后整体 SDR 11.99，SDX23 第一名（[Mel-RoFormer 论文](https://arxiv.org/html/2310.01809)、[BS-RoFormer](https://arxiv.org/abs/2309.02612)） | 7220 万–8280 万参数 | — | — | 可分块，计算量大 | MIT（[lucidrains](https://github.com/lucidrains/BS-RoFormer)） | 社区的 viperx 1297（multisong 10.87）许可不明（[Vocalizer](https://github.com/0xArx/vocalizer-mac)） |
| **Mel-RoFormer**（MelBand） | 不加外部数据：L6 11.21，L9 11.60（[论文](https://arxiv.org/html/2310.01809)）<br>Kim 版 multisong 10.98（[MSST 表](https://github.com/ZFTurbo/Music-Source-Separation-Training/blob/main/docs/pretrained_models.md)） | 8420 万–9480 万参数<br>Kim 版 fp16 403MB | GPU 上每个 8 秒窗口约 1.6s，GPU 约 57% 时间忙；ANE 慢约 3 倍，8 位权重慢约 8 倍（[Vocalizer](https://github.com/0xArx/vocalizer-mac)） | 窗口 8s，步长 3s，前瞻 1.5s，总时延约 7s | 可以，但很重 | MIT | Kim 版标 MIT（[HF](https://huggingface.co/KimberleyJSN/melbandroformer)），训练数据 [未核实] |
| **SCNet** | 不加外部数据时整体 9.0dB，CPU 推理时间是 HTDemucs 的 48%（[arXiv](https://arxiv.org/abs/2401.13276)）<br>ZFTurbo 的 XL IHF：MUSDB 测试 11.42，multisong 9.68 | — | 已有 Core ML 移植，但 fp16 版在模拟器里输出全零（[simopa71](https://huggingface.co/simopa71/preso-stems)）[部分核实] | — | 可分块 | MIT（[repo](https://github.com/starrytong/SCNet)） | 权重只用 MUSDB 训练，数据限学术用途 |
| **DTTNet** | cSDR 10.12（[arXiv](https://arxiv.org/html/2309.08684v2)） | 每个音源 500 万参数 | — | 用 6 秒块训练，非因果（[RT-STT](https://arxiv.org/html/2511.13146v1)） | 可分块 | Apache-2.0（[repo](https://github.com/junyuchen-cjy/dttnet-pytorch)） | 用 MUSDB18-HQ 训练 |
| **Open-Unmix** | umx 6.32，umxhq 6.25，umxl 7.21 | — | — | 双向 LSTM，"不能在线或实时用" | 需要重训单向版 | MIT | **umxl 为 CC BY-NC-SA 4.0**（[README](https://github.com/sigsep/open-unmix-pytorch)） |
| **Spleeter** | 6.86（[HTDemucs 表 1](https://arxiv.org/abs/2211.08553)） | — | 自称在 GPU 上比实时快 100 倍；M1 有 TensorFlow 兼容问题（[README](https://github.com/deezer/spleeter)） | — | 可以 | MIT | README 没有单独说明 [未核实] |
| **HS-TasNet**（低时延） | 整体 4.65（只用 MUSDB）/ 5.55（加数据，[部分核实]），人声 5.13（[arXiv](https://arxiv.org/abs/2402.17701)、[RT-STT 表 I](https://arxiv.org/html/2511.13146v1)） | 4200 万参数 | — | 23ms | 真流式 | — | — |
| **RT-STT**（2025） | 人声 5.56 | 38.3 万参数 | RTX 3080Ti 上每 1024 个采样 1.01ms | 23ms | 真流式 | — | — |
| **DeepFilterNet3**（语音降噪，当作反例） | 用在歌曲上只有 1.2dB（[Vocalizer](https://github.com/0xArx/vocalizer-mac)） | — | 每 10ms 帧约 4.5ms CPU | 约 31ms | 是 | MIT / Apache | — |
| **AUSoundIsolation**（Apple 音频单元） | 苹果说是"设备端人声隔离"，没有任何音乐上的数据（[论坛](https://developer.apple.com/forums/thread/829792)）[未核实] | 系统自带 | — | — | — | 系统 API，macOS 13+（[文档](https://developer.apple.com/documentation/audiotoolbox/kaudiounitsubtype_ausoundisolation)） | — |

### 1.3 要点展开

- **HTDemucs 的端口很多**
  - C++：[demucs.cpp](https://github.com/sevagh/demucs.cpp)，MIT。
  - MLX：[demucs-mlx](https://huggingface.co/ssmall256/demucs-mlx)，以及 Swift 包 [demucs-mlx-swift](https://github.com/kylehowells/demucs-mlx-swift)，均为 MIT。
  - Core ML：[slaughters85j](https://huggingface.co/slaughters85j/htdemucs-coreml)、[schism-audio](https://huggingface.co/schism-audio/htdemucs-coreml)。
  - Core AI 格式：[arraypress](https://huggingface.co/arraypress/stems-demucs)，要求 macOS 27 [部分核实]。
- **HTDemucs 在 ANE 上有坑**
  - slaughters85j 报告，ANE 编译器拒绝展开后的 iSTFT 图，会回退到 CPU；用 fp16 时频谱重建"彻底崩坏"（[卡片](https://huggingface.co/slaughters85j/htdemucs-coreml)）。
  - schism-audio 把 STFT 和 iSTFT 放到宿主侧，只把网络放进 Core ML。它的 fp16 版残差约 −62.5dB，fp32 约 −123.8dB，并且认为 fp16 能上 ANE [部分核实：卡片返回 401，内容来自搜索摘要]。
  - 结论：**STFT 和 iSTFT 一律在 vDSP 里做**，Core ML 只装网络。Vocalizer 也是这么做的：48k 先重采样到 44.1k，STFT 和 iSTFT 用 vDSP，fp16 输出相对 ONNX fp32 原版的 SNR 为 42–45dB（[Vocalizer](https://github.com/0xArx/vocalizer-mac)）。
- **原仓库已归档，维护很少。** facebookresearch/demucs 已归档（GitHub API：archived=true）。作者在 fork 中说"不再积极开发"，README 记有 "11/07/2026: Released Demucs v4.1.0"（[README](https://github.com/adefossez/demucs)）。
- **MDX-Net 系最适合 ANE。** 原因有三：
  - TFC-TDF 是卷积 U-Net，输入形状固定，即 `[1, 4, dim_f, 256]`（[gyoom](https://huggingface.co/gyoom/UVR-MDX-CoreML)）；
  - 体积只有十几到几十 MB；
  - Vocalizer 已经在 Mac 上把它做成了 0.74 秒和 5.9 秒两档流式。
- **RoFormer 是目前质量最高的一族，但只适合放 GPU、离线跑。** 在 ANE 上它会慢 3 倍（[Vocalizer](https://github.com/0xArx/vocalizer-mac)）。
- **低时延因果模型不适合这个用途。** HS-TasNet 和 RT-STT 在 23ms 时延下人声只有约 5dB，比非因果模型低 5–6dB。对齐不需要几十毫秒的时延，几秒的缓冲完全可以接受 [推断]。
- **单声道输入**
  - 现有的 tap 是单声道混音 [代码: ProcessAudioTap.swift:31-33]。主流分离器按 44.1kHz 立体声训练，Vocalizer 用的是 `stereoMixdownOfProcesses`（[Vocalizer](https://github.com/0xArx/vocalizer-mac)）。
  - DTTNet 的实验用的是单声道中声道，可以作为单声道的参照（[DTTNet](https://arxiv.org/html/2309.08684v2)）。
  - 单声道输入对分离质量的影响没有找到数字 [未核实]。建议对齐用的 tap 改成立体声混音。

### 1.4 许可与 GPL-3.0

- **代码层面**：MIT（Expat）、2 条款 BSD、Apache-2.0 都兼容 GPLv3（[GNU 许可证列表](https://www.gnu.org/licenses/license-list.html)）。
- **权重层面**：GNU 认定 CC BY-NC 系列"不是自由许可"，因为它限制收费复制（[GNU](https://www.gnu.org/licenses/license-list.html)）。
  - 把 NC 权重跟 GPL 应用一起分发，或者设成默认依赖，会和 GPL 不允许附加限制的精神冲突 [推断，不是法律意见]。
  - 用 MUSDB18 训练的权重，法律地位本身就模糊：MUSDB18 写明"只能用于学术目的"，其中 46 首是 CC BY-NC-SA 4.0（[MUSDB18](https://sigsep.github.io/datasets/musdb.html)）。Demucs 作者也因此说权重许可"不清楚"（[README](https://github.com/adefossez/demucs)）。
- **风险分级**（不是法律意见）

| 风险 | 候选 |
|---|---|
| 低 | UVR MDX-Net 人声模型（MIT + 注明出处）、Kim MelBand RoFormer（HF 标 MIT） |
| 中 | HTDemucs、MSST 里只用 MUSDB 训练的 SCNet 和 BS-RoFormer |
| 高 | umxl、htdemucs_6s、MIR-MLPop 等明确禁止商用的资源 |

- **分发方式**：不打包进 App，用户开启后再从上游下载，校验哈希，并在设置里列出许可和出处 [推断]。

### 1.5 小结

| 档位 | 选择 |
|---|---|
| 默认 | UVR MDX-Net 人声模型，Core ML fp16，ANE |
| 高质量可选 | Kim MelBand RoFormer，GPU，只用于异步、接电源时 |
| 内部基线 | HTDemucs，只用于评测，不分发 |
| 必须保留的基线 | 不分离。用来验证新模型是不是用混音训练的 |

---

## 2. 采集与 DRM

### 2.1 现有实现（代码事实）

- **tap 参数**：私有的单声道混音 tap，`muteBehavior = .unmuted`，挂在私有聚合设备上。聚合设备的主子设备是默认输出，开了 drift compensation [代码: ProcessAudioTap.swift:31-37, 62-72]。
- **IO 回调**：只取第一声道写进环形缓冲，**忽略时间戳参数** [代码: ProcessAudioTap.swift:83-89]。缓冲容量是 `RealAudioSpectrum.fftSize = 2048` 个采样 [代码: ProcessAudioTap.swift:55；LyrimuseCore/Util/RealAudioSpectrum.swift:10]，48kHz 下只有约 43ms，对对齐不够用。
- **格式检查**：要求 tap 是 float32 线性 PCM [代码: ProcessAudioTap.swift:49-50]。
- **未授权的表现**：回调照常来，但全是零；被 tap 的进程不出声时，回调不来 [代码: ProcessAudioTap.swift:9-10]。
- **重建条件**：目标进程变了，或默认输出设备变了 [代码: ProcessAudioTap.swift:274-280]。
- **输出时延估计**：设备 latency、safety offset、buffer frame size 三项相加，限制在 0–0.5s [代码: ProcessAudioTap.swift:282-312]。
- **找播放器的进程**：从媒体代理进程（WebKit.GPU）回溯到宿主 App；认 `com.spotify.client.helper` 这类辅助进程；按负责进程归属 [代码: ProcessAudioTap.swift:217-255]。
- **请求授权**：开关打开时，建一个 1.5 秒的全局 tap 去触发授权框 [代码: lyrimuse/Sources/lyrimuse/UI/RealAudioMeter.swift:166-171]。

### 2.2 Apple Music（FairPlay）能不能 tap

- **正面实测**
  - Vocalizer 的 README 写道："Apple Music streaming (FairPlay) is capturable"，"the tap on com.apple.Music delivered the real signal (RMS 0.07–0.18)"。
  - 测试环境：Apple Silicon 的 MacBook，macOS 27.0.1，48kHz USB 输出，测的是在线曲库。
  - 下载的曲目没测，作者推断它们"在同一个进程里解码"；Safari 里的 DRM 视频也没测（[vocalizer-mac](https://github.com/0xArx/vocalizer-mac)）。
- **Lyrimuse 现有实现**也假设 Music 的声音从它自己的进程出来，selftest 期望 `targets("com.apple.Music") == [0]` [代码: lyrimuse/Sources/lyrimuse-selftest/RealAudioTests.swift:152,172]。
- **反面与旁证**
  - iPhone 屏幕录制时 Apple Music 会静音，社区里普遍归因于 DRM（[Apple 社区](https://discussions.apple.com/thread/255436950)）。这是 iOS 的系统录屏，不能套用到 macOS 的进程 tap。
  - 订阅下载的文件是受保护的 AAC，Core Audio 不能直接播放（[开发者论坛](https://developer.apple.com/forums/thread/84902)）。这是文件层面的限制，说明不了输出层。
  - 苹果的 tap 文档和示例都没提 DRM 或受保护内容（[示例](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)、[CATapDescription](https://developer.apple.com/documentation/coreaudio/catapdescription)）。
  - 另一个开源项目 Lalabob 的 PR 把"受保护曲目是有声还是静音"列为没测过（[PR #23](https://github.com/FloDevBob/Lalabob/pull/23)）。
- **结论**：在线曲库在 macOS 27 上可以 tap，有一份独立实测。macOS 14.2–26、本地下载、无损、全景声、AirPlay 路由都 **[未核实]**。苹果将来是否会在 tap 层屏蔽 FairPlay 输出 **[未核实]**，这是长期风险。
- **AutoMix**：Mac 上的 Music 在 Apple Silicon 加 macOS Tahoe 及以后支持 AutoMix，默认开启（[Apple 使用手册](https://support.apple.com/en-hk/guide/music/aside/glosa3795b5d/mac)）。媒体报道它会做时间拉伸和节拍对齐（[MusicRadar](https://www.musicradar.com/music-tech/sack-the-dj-apple-music-now-uses-ai-to-mix-tracks)）[部分核实：两处都来自搜索摘要]。过渡段里的音频不是原曲的时间轴，必须排除在对齐之外 [推断]。

### 2.3 Spotify 桌面版

- **可以录**：Audio Hijack 的"应用程序"音源可以直接选 Spotify 来录（[iMore](https://www.imore.com/how-record-any-audio-web-audio-hijack-3-mac)）[部分核实]，官方手册称它能录 Mac 上任何 App 的声音（[手册](https://rogueamoeba.com/support/manuals/audiohijack/)）。Vocalizer 把 Spotify 列为支持对象，但没有给 Spotify 的实测数字（[vocalizer-mac](https://github.com/0xArx/vocalizer-mac)）。
- **Lyrimuse 的处理**：把 `com.spotify.client` 和 `com.spotify.client.helper` 都纳入 tap 目标 [代码: lyrimuse-selftest/RealAudioTests.swift:155-156,188]。
- **没有本地声音的情形**
  - Spotify Connect 推到别的设备时（[MacRumors 2014](https://www.macrumors.com/2014/11/07/spotify-connect-for-computers/)），本机大概率不出声，只能退回文本时间 [推断]。
  - 浏览器里的 Spotify 网页版走 EME DRM，能不能 tap **[未核实]**。
- **播放位置有已知误差**：Spotify 中途重发的"晚锚点"，比真实位置晚 1–2 秒 [代码: LyrimuseCore/Local/LocalPlaybackSource.swift:642-645]。这会直接影响 2.7 节的时间映射。

### 2.4 ScreenCaptureKit 作为备选

- **能力**：SCK 的音频采样率支持 8k、16k、24k、48k，默认 48kHz，从 macOS 13 起可用（[文档](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/samplerate)）。
- **缺点一，权限更重**：要的是"屏幕录制"权限。有开发者为了只拿音频也得要录屏权限而抱怨，苹果员工的回复是改用 Core Audio taps（[论坛](https://developer.apple.com/forums/thread/832345)）。
- **缺点二，Sequoia 每月要重新确认**：弹框写着"…directly access your screen and audio"（[MacRumors](https://www.macrumors.com/2024/08/15/macos-sequoia-screen-recording-app-permissions/)）。
- **缺点三，抓不到系统守护进程的声音**：SCK 看不到电话、FaceTime 这类后台守护进程的声音，HAL 层的 tap 能抓到（[DEV](https://dev.to/nickdelv/2000-buffers-of-nothing-3i8)）。这一点只影响一般意义上的"系统声音"，播放器本身不受影响。
- **结论**：不需要 SCK。它对 DRM 音频的处理 **[未核实]**。

### 2.5 权限与用户提示

- **系统设置**：隐私与安全 › 屏幕与系统录音，可以选"录屏幕和音频"，或者"只录音频"（[Mac 使用手册](https://support.apple.com/guide/mac-help/control-access-screen-system-audio-recording-mchld6aa7d23/mac)）。对应的 TCC 服务是 `kTCCServiceAudioCapture`（[DEV](https://dev.to/nickdelv/2000-buffers-of-nothing-3i8)）。
- **何时弹框**：第一次从含 tap 的聚合设备开始读（`AudioDeviceStart`）时弹框，必须有 `NSAudioCaptureUsageDescription`（[Apple 示例](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)、[DEV](https://dev.to/nickdelv/2000-buffers-of-nothing-3i8)）。
- **拒绝时的表现**：缺了这个 key 或者被拒绝，所有调用照样返回 `noErr`，只是采样全为零（[DEV](https://dev.to/nickdelv/2000-buffers-of-nothing-3i8)）。现有代码的 `likelyDenied` 判定就是基于这一点 [代码: RealAudioMeter.swift:26-27]。
- **查不到状态**：没有公开 API 查询或请求这项权限，AudioCap 用的是 TCC 的私有 API（[AudioCap](https://github.com/insidegui/AudioCap)）。
- **只授权给 .app**：这项权限只授予 App 包，裸命令行工具只能听到静音；换签名身份会重新询问（[Vocalizer](https://github.com/0xArx/vocalizer-mac)）。Lyrimuse 的发布版用固定证书签名 [代码: lyrimuse/build.sh:261-291]。
- **版本下限不一致**：苹果示例写 macOS 14.2+，AudioCap 写 14.4+（[AudioCap](https://github.com/insidegui/AudioCap)）。14.2–14.3 上的授权行为 **[未核实]**。
- **每月重新确认**：只录音频的授权是否也有 Sequoia 那种每月一次的确认，**[未核实]**，没有找到报告。
- **必须改的文案**
  - 现在的用途说明是"Lyrimuse reads only the player's volume… No audio is saved"，中文是"只读取播放器的音量…不保存声音" [代码: lyrimuse/build.sh:986-987；Resources/zh-hans.lproj/InfoPlist.strings]。功能清单也写了同样的承诺 [代码: docs/feature-list.zh-CN.md:625]。
  - 逐字对齐要把整首歌的音频留在内存里分析。文案要改成类似"在本机分析播放器的声音来校准歌词时间，分析完即丢弃，不写盘、不上传"。并且应该和"音浪跟随音乐"分成两个开关 [推断]。

### 2.6 输出设备、采样率与故障

- **蓝牙**
  - 设备报的时延可能不准：AirPods 的 `kAudioDevicePropertyLatency` 一直报 160ms，而蓝牙日志里的实际时延从 151ms 降到了 60ms（Game Mode）（[论坛](https://developer.apple.com/forums/thread/764070)）。
  - Vocalizer 的经验是蓝牙耳机会额外增加 150–250ms（[Vocalizer](https://github.com/0xArx/vocalizer-mac)）。
- **AirPlay**
  - 多数发送端（包括 Mac）会把延迟设在 2 秒左右；在 Apple TV 4 上查到的 latency 只有约 150ms（[Mozilla bug 776137](https://bugzilla.mozilla.org/show_bug.cgi?id=776137)）。
  - 现有代码把时延限制在 0.5s 以内 [代码: ProcessAudioTap.swift:308-312]，AirPlay 下音浪的延迟一定不准。
  - Music 用自己的 AirPlay 选择器推到多台音箱时，tap 还能不能拿到音频，**[未核实]**；Vocalizer 也没测（[Vocalizer](https://github.com/0xArx/vocalizer-mac)）。
- **采样率**
  - tap 的格式以 `kAudioTapPropertyFormat` 为准，也就是"包含这个 tap 的聚合设备能拿到的数据格式"（[AudioHardwareTap](https://developer.apple.com/documentation/coreaudio/audiohardwaretap)）。
  - Mac 上的 Apple Music 不会按曲目自动切换设备采样率（[Apple 社区](https://discussions.apple.com/thread/256138473)）。但 LosslessSwitcher 这类工具会改设备采样率（[repo](https://github.com/vincentneo/LosslessSwitcher)）[部分核实：两处都来自搜索摘要]。
  - 所以必须监听格式变化并重建 tap。重采样的目标：分离器用 44.1kHz，对齐器多为 16kHz。
- **全零故障**
  - 有人报告长时间运行后 tap 会持续输出全零，而系统在正常出声。只有把 tap 和聚合设备一起拆掉重建才能恢复（macOS 26.5 beta，M2 Air）（[论坛](https://developer.apple.com/forums/thread/825780)）。
  - 楼主怀疑和 44.1k↔48k 的重协商、AirPods 睡眠唤醒有关，但没有数据支持。
- **电平衰减**：输出设备的立体声对越多，tap 的电平越低，4 对时是 −12.04dB（[论坛](https://developer.apple.com/forums/thread/806799)）。送进模型前要做响度归一化。tap 拿到的是系统音量调节前还是调节后的信号，**[未核实]**。
- **macOS 26 的新属性**
  - `CATapDescription.bundleIDs`：按 bundle ID 指定要 tap 的进程。
  - `isProcessRestoreEnabled`：进程退出再启动后自动恢复。
  - 两者都是 macOS 26 起可用（[bundleIDs](https://developer.apple.com/documentation/coreaudio/catapdescription/bundleids)、[isProcessRestoreEnabled](https://developer.apple.com/documentation/coreaudio/catapdescription/isprocessrestoreenabled)），可以简化"播放器重启后重新 tap"。

### 2.7 时钟：tap 时间 → 歌曲时间 → 扬声器时间

- **三个基本事实**
  1. tap 拿到的是进程交给 HAL 的输出，人听到它还要再过输出时延。Lyrimuse 现在给音浪也是先延迟 `latency` 再显示 [代码: RealAudioMeter.swift:254-258]。
  2. 苹果把"呈现时延"定义为 `kAudioDevicePropertyLatency` 加 `kAudioStreamPropertyLatency`（[AVAudioIONode.presentationLatency](https://developer.apple.com/documentation/avfaudio/avaudioionode/presentationlatency)）。现有代码没有加 stream latency [代码: ProcessAudioTap.swift:302-304]。
  3. 播放器报的位置本身有误差：QQ 音乐每次读数有 ±1–1.5s 的抖动，开播锚点有时比真正出声早；Spotify 有晚 1–2 秒的锚点 [代码: LocalPlaybackSource.swift:483-486, 642-645, 722-724]。
- **对齐时需要的映射**
  - 每个 IO 周期记下 `inInputTime.mHostTime` 和 `mSampleTime`，现在都被忽略了 [代码: ProcessAudioTap.swift:83]。再在同一个 host time 采样播放位置 P(t)。
  - 播放器报的位置是"已听到"的时间（做过输出时延补偿，AVFoundation 系可能如此），还是"已渲染"的时间，**[未核实]**。两种情况会差一个输出时延，AirPlay 下大约 2 秒。
  - 建议按"播放器 × 输出路由"实测一个常量偏移 [推断]。
    - 做法：拿一批有 Apple 逐音节 TTML 的歌，以 Apple 的时间为参照（AM 在聚合里优先级最高 [代码: 02-implementation-plan.md:15]），测我们从音频对出来的时间和它的差。
- **写进缓存前要扣除采集时的位置误差** [推断]
  - 已有决策里"整体偏移以音频为准" [代码: 02-implementation-plan.md:24]。如果采集那次 P(t) 被一个晚锚点带偏了 1.2 秒，这 1.2 秒会被当成"真实偏移"写进 TTML。
  - 对策：记下每段音频所属的锚点时段，在锚点跳变的地方把偏移分段估计。

### 2.8 没有本地音频的情形

以下情况应该静默退回文本时间：
- iPhone 播放桥接到 Mac、Spotify Connect 推到别的设备；
- macOS 14.0–14.1；
- 权限被拒；
- AutoMix 过渡段。

现有音浪已经有同类回退逻辑 [代码: RealAudioMeter.swift:11-13]。

### 2.9 需要实测的组合

| 维度 | 取值 |
|---|---|
| 系统 | 14.2 / 14.4 / 15.x / 26.x / 27.x |
| 播放器 × 内容 | Apple Music 在线、下载、无损、全景声；Spotify 在线、离线；Safari 网页版的 Apple Music 和 Spotify |
| 输出 | 内建扬声器、USB、蓝牙、AirPlay（系统输出 / Music 自带选择器） |

每格记录四项：有没有声（`everHeard`）、tap 格式、报告的时延、和 Apple TTML 比较得到的常量偏移。现有 `debug/state` 已经输出前三项 [代码: RealAudioMeter.swift:110-116, 174-178]。

---

## 3. 实时/流式对齐方法

### 3.1 Lyrimuse 的问题比通用乐谱跟随简单

- **通用的乐谱或歌词跟随**要在全曲范围里估计"现在唱到哪"，所以必须处理重复、跳转和迷路。
  - Nakamura 等人用两个 HMM 处理任意的重复和跳转，平均 0.7 秒内恢复跟踪，测试材料是单簧管（[arXiv 1512.07748](https://arxiv.org/abs/1512.07748)）。
  - Brazier & Widmer 的做法是围绕预期位置开 8000 帧的窗口做 OLTW（[arXiv 2107.14496](https://arxiv.org/abs/2107.14496)）。
- **Lyrimuse 已经知道播放位置**，误差在 ±1–2 秒内 [代码: LocalPlaybackSource.swift]，而且多数歌词有行级时间。
  - 所以问题退化成：已知大致位置时，在局部窗口里做强制对齐 [推断]。
  - 重复的副歌不会造成全局歧义，因为位置先验已经把搜索限制在几秒以内。

### 3.2 方法谱系与已发表的时延和精度

| 方法 | 代表 | 时延 | 精度 | 是否适用于 Lyrimuse |
|---|---|---|---|---|
| 在线 DTW（OLTW） | Dixon 2005（[IJCAI](https://www.ijcai.org/proceedings/2005/240)、[MATCH](https://webspace.eecs.qmul.ac.uk/s.e.dixon/match/index.html)）；Arzt & Widmer 2010 加了速度模型（[PDF](https://www.cp.jku.at/research/papers/Arzt_Widmer_STAIRS_2010.pdf)） | 帧级；成本随时间线性增长 | — | 要有参考音频或参考特征序列，Lyrimuse 没有 |
| OLTW + 色度 / 音素后验，用于古典声乐 | Park 2024：25 帧/秒，每 160ms 一个缓冲（[arXiv](https://arxiv.org/abs/2401.09200)） | 约 160ms 加上特征时延 | 在线最好的组合：AAE 376ms，中位数 136ms，0.3s 内 75.49%，1s 内 92.26%<br>离线同口径：302ms，0.3s 内 83.35% | 依赖乐谱和参考录音；只有钢琴伴奏 |
| 音素后验 + OLTW，对参考演出 | Brazier & Widmer 2021：不做分离，直接用混音训练（[arXiv](https://arxiv.org/abs/2107.14496)） | 感受野前瞻 280ms | 歌剧宣叙调平均 818–963ms，1s 内 76–81%；京剧平均 810–964ms，1s 内 87.5–89% | 依赖参考演出 |
| HMM 乐谱跟随，处理重复和跳转 | Nakamura 2016（[arXiv](https://arxiv.org/abs/1512.07748)） | 实时 | 平均 ≤0.7s 恢复 | 思路可借鉴；位置已知时用不上 |
| 流式 ASR，靠 LocalAgreement 确认文字 | whisper_streaming：3.3s（[arXiv](https://arxiv.org/abs/2307.14743)）<br>WhisperKit（M3 Max ANE）：假设文本平均 0.45s，确认文本 1.7s（[arXiv](https://arxiv.org/html/2507.10860v1)） | 0.45–3.3s | 针对语音；歌曲上的数字没找到 | 可以拿来做"唱到哪了"的弱信号，但时延太大 |
| 分块 CTC + 已知文本 Viterbi | NeMo Forced Aligner 的分块模式：默认 1.6s 块、4s 缓冲，用来生成 logits（[文档](https://docs.nvidia.com/nemo/speech/latest/tools/nemo_forced_aligner.html)）[部分核实]<br>CTC-segmentation：带窗口的长音频对齐，有置信度（[repo](https://github.com/lumaku/ctc-segmentation)） | 等于窗口长度 + 计算时间 | 等同离线对齐，只是晚出结果 | **推荐**。逐行开窗，见 3.5 |
| 增量 Viterbi，带固定滞后回溯 | 没有找到专门针对已知全文、固定滞后回溯的在线 CTC 对齐器的公开实现 [未核实] | 理论上等于滞后长度 | — | 可以自己实现 [推断] |

补充：
- CTC 的时间有系统偏差。有报告说 CTC 给出的 token 结束时间平均比混合模型的参考早约 52ms（[arXiv 2410.03752](https://arxiv.org/pdf/2410.03752)）[部分核实]，应该按模型标定一个常量补偿 [推断]。
- torchaudio 的强制对齐 API 在 2.8 标记为弃用，计划 2.9 移除（[torchaudio 2.8](https://docs.pytorch.org/audio/2.8.0/tutorials/ctc_forced_alignment_api_tutorial.html)）[部分核实]。移植到 Swift 时，自己实现 Viterbi 更稳妥 [推断]。

### 3.3 难点逐项

- **重复的副歌**：靠位置先验加行级时间消除歧义，不需要全局跟踪 [推断]。
  - 聚合层已经在用"取离邻居中位偏移最近的那次匹配"来消除重复副歌的歧义 [代码: 02-implementation-plan.md:229]，音频这边沿用同一个思路。
  - 已唱过的副歌行，其行内词的相对时长可以作为下一次副歌的先验 [推断]。
- **即兴和背景人声**
  - 歌词文本里往往没有即兴的内容，可以用三种办法吸收这些多出来的音频：
    - 在窗口边缘插入吸收 token：MMS_FA 有 `<star>` 维度（[torchaudio 教程](https://docs.pytorch.org/audio/2.6.0/tutorials/forced_alignment_for_multilingual_data_tutorial.html)），其作用 [部分核实]；
    - CTC-segmentation 的 `gratis_blank`，或者把 blank 之间的转移代价设为零（[repo](https://github.com/lumaku/ctc-segmentation)）；
    - 在混音中把背景人声归入"人声"类。
  - 括号标注：Jam-ALT 把副唱写在括号里（[arXiv](https://arxiv.org/abs/2311.13987)）[部分核实]。Lyrimuse 聚合时会去掉括号段，背景人声另外挂在主行下 [代码: 02-implementation-plan.md:204,259]。
  - 建议先对主唱行做对齐，背景人声行第二遍再对，范围限定在主行窗口内，允许和主行重叠 [推断]。
- **对唱和多人同时唱**
  - 公开评测会回避这种情况：Huang 2022 在 RWC 的音高评测里剔除了 6 首多歌手的歌（[arXiv](https://arxiv.org/abs/2202.01646)）。
  - 商业产品靠的是事先标好演唱者：Apple Music Sing 的对唱视图和背景人声"可以各自独立动画"（[Newsroom](https://www.apple.com/newsroom/2022/12/apple-introduces-apple-music-sing/)）。
  - Lyrimuse 的 TTML 里已经有 `ttm:agent` 和 `x-bg` [代码: 00-baseline.md:323]。重叠的段落按行分别对齐，置信度低就保留文本时间 [推断]。
- **拖腔和长元音**
  - CTC 的输出很尖，同一个标签往往只占一帧，所以字的结束时间不可靠，起点更可靠 [推断，依据 CTC 的特性，见 [arXiv 2406.02560](https://arxiv.org/pdf/2406.02560)]。
  - Huang 2022 把 Jamendo 比 Mauch 差归因于"发音更含糊"，同时估计音高能改善词级 AAE，因为"音高和音素往往同时开始"（[arXiv](https://arxiv.org/abs/2202.01646)）。
  - 仲裁时以音节起点为准，这和已有规则只比较开始时间一致 [代码: 02-implementation-plan.md:25]。
- **说唱和金属**
  - 在 Gupta 2020 的结果里，对齐误差最大的是金属，因为伴奏又响又密。说唱的退化也比流行乐明显，作者解释为训练数据里说唱最少（[arXiv](https://arxiv.org/abs/1909.10200)）。
  - 说唱还要求更细的帧率（20ms 级）和更短的窗口 [推断]。
- **间奏**
  - 用分离后人声训练的模型，在长间奏附近会对不齐：Mauch 集 3.62s，加了静音建模后是 0.21s（[Gupta 2020](https://arxiv.org/abs/1909.10200)）。Brazier 用的是单独的"器乐"类（[arXiv](https://arxiv.org/abs/2107.14496)）。
  - 对 Lyrimuse：人声活动低于阈值的窗口直接跳过，不要强行对齐 [推断]。
- **淡入淡出和 AutoMix**：过渡段排除在外（见 2.2）。

### 3.4 置信度：什么时候让音频推翻文本

可用的信号：

1. **词或音节的后验均值**：按 span 时长加权平均的分数（[torchaudio 教程](https://docs.pytorch.org/audio/2.6.0/tutorials/forced_alignment_for_multilingual_data_tutorial.html)）。
2. **行级最差窗口**：CTC-segmentation 把每 L 帧的字符概率累计成分数，取最小值作为整段置信度（[repo](https://github.com/lumaku/ctc-segmentation)）。L 越小，对文本错误越敏感。
3. **人声覆盖率**：分离后人声的能量或 VAD 在这一行窗口里的占比，即 `AudioLine.Voiced` [代码: lyrimuse-engine/lyricsagg/audio.go:16-25]。
4. **时长是否合理**：单音节时长相对语种和曲速分布的 z 分数 [推断]。
5. **一致性**
   - 和相邻行的偏移是否平滑；
   - 两条通路（分离 vs 不分离、两个模型）是否一致；
   - 和多个文本来源是否一致。这一项已经写进仲裁规则 [代码: 02-implementation-plan.md:26-31]。
6. **"岛"**：Demirel 2021 先找出高置信度的锚点词作为"置信岛"，再在岛之间分段对齐（[arXiv](https://arxiv.org/abs/2102.09202)）。可以用来判断一行里哪些词可信。

建议把 1–5 用逻辑回归校准成 0–1 的 `Conf`，校准集用 Apple TTML 有逐音节时间的本地歌 [推断]。已有的阈值是：高置信 0.8、人声覆盖 0.6、中间区 0.7 [代码: audio.go:48-80]。这些阈值应该在拿到校准结果之后再定。

### 3.5 推荐的流式结构（对应已有决策①和②）

1. **采集**
   - 单独建一个"对齐用"的 tap：立体声混音、私有、`.unmuted`。
   - IO 回调里只做三件事：拷贝数据、记下 `mHostTime` 和 `mSampleTime`、当前锚点时段的 ID。写进无锁 SPSC 环形缓冲。
   - 用 `mSampleTime` 的跳变检测缺口，例如暂停、拖动进度条、进程不出声 [推断]。
2. **实时，对应决策①**
   - 用分离后人声的能量或 VAD 曲线，跟"文本时间推出的人声活动曲线"做互相关，在 20–30 秒的滑窗里估计偏移和速度比例，用 Huber 或中位数这类稳健回归。
   - 只有在偏移超过约 300ms、并且连续 3 行以上方向一致时才平滑地施加，每秒改动不超过 50ms 左右 [推断]。
   - 先例：DALI 建库时就是拿歌声检测的概率曲线和带时间的歌词比较，找出对应的录音并修正时间（[DALI](https://arxiv.org/abs/1906.10606)）。它是否同时估计了偏移和帧率缩放 **[未核实细节]**。
   - 晚锚点、seek 这类事件之后要重新估计（见 2.7）。
3. **准实时，逐行处理**
   - 每一行唱完后，加 0.5–1 秒余量，在 [行首 − 1.5s, 行尾 + 1.5s] 的窗口上依次做分离（质量档）、CTC、Viterbi，大约 1–3 秒后出结果 [推断]。
   - 结果用于三件事：这首歌后面长句的剩余部分、下一次副歌的先验、整首歌的缓存。这样做也把峰值内存和整首的计算量摊开了。
4. **异步，对应决策②**
   - 整首播完以后，可选用高质量分离再跑一遍。在设备接电、不在低电量模式时，用 RoFormer 跑 GPU [推断]。
   - 产出 `AudioAlignment` JSON，交给 `lyricsagg/audio.go` 去仲裁 [代码: audio.go]。

---

## 4. 精度预期

### 4.1 指标

| 指标 | 含义 |
|---|---|
| AAE / Mean AE | 词起点的平均绝对误差，单位秒 |
| Median AE | 词起点误差的中位数 |
| PCO / PCS | 起点落在参考 ±0.3s 内的比例（Mauch 2012 的定义，见 [Huang 2022](https://arxiv.org/abs/2202.01646)、[Demirel 2021](https://arxiv.org/abs/2102.09202)） |

### 4.2 英语和其他西方语种

| 系统 | 是否分离 | Jamendo AAE / PCO | Mauch AAE / PCO | Hansen AAE | 来源 |
|---|---|---|---|---|---|
| 早期系统 | — | — | 4.13–11.64 | 2.07–10.57 | Gupta 2020 表中的对照（[arXiv](https://arxiv.org/abs/1909.10200)）。其中 AK、GD、CW 属于哪一年的 MIREX [部分核实] |
| Stoller 2019 | 否 / 是 | 0.82 / 85%；0.39 / 87% | 0.35（不分离）；0.26 / 87%（分离） | — | [Demirel 2021](https://arxiv.org/abs/2102.09202)、[Huang 2022](https://arxiv.org/abs/2202.01646)、[Gupta 2020](https://arxiv.org/abs/1909.10200) |
| Vaglio 2020（VHM） | 是，Spleeter | 0.37 / 92% | 0.22 / 91% | — | [Huang 2022 表 1](https://arxiv.org/abs/2202.01646) |
| Gupta 2020（GC / GYL） | 否 | 0.22 / 94% | 0.19–0.21 / 91% | 0.18 | 同上；[Gupta 2020](https://arxiv.org/abs/1909.10200) |
| Demirel 2021 | 是，Demucs | 0.31 / 93%（中位数 0.05） | — | — | [arXiv](https://arxiv.org/abs/2102.09202) |
| Huang 2022（MTL + BDR） | 是 | 0.23 / 94% | 0.20 / 91% | — | [arXiv](https://arxiv.org/abs/2202.01646) |
| Durand 2023（M6） | 文中没有 | **0.15 / 92%** | — | — | [arXiv](https://arxiv.org/html/2306.07744v1) |

- **行级精度**：Huang 2022 在 Jamendo 上行级 AAE 0.25–0.30s，在 Mauch 上 0.33–0.43s（[arXiv](https://arxiv.org/abs/2202.01646)）。也就是说，行首并不比词更准。
- **多语言**：在 Jamendo MultiLang 上，Durand 2023 带语种条件的 M6 整体 AAE 0.18s、PCO 94%。
  - 分语种：英语 0.21、法语 0.19、德语 0.16、西班牙语 0.13。
  - 同一数据集上 GYL（Gupta 的软件）整体只有 0.65s / 73%（[arXiv](https://arxiv.org/html/2306.07744v1)）。说明只用英语训练的系统换到别的语种会明显退化。
- **MIREX 原始成绩页**：MIREX 2017–2020 都有这个任务，但证书过期，原始成绩页打不开 **[未核实]**。

### 4.3 中文、日语、韩语、粤语

- **普通话**
  - Wang 2023（Whisper 加 HTDemucs）：在 MIR-1k 混音上字级 MAE 0.0709s；在 Opencpop 干声测试集上 0.0228s（[arXiv](https://arxiv.org/abs/2311.12488)）。
  - 同一工作里，用 Whisper 自带的时间戳模式在 MIR-1k 上的 MAE 是 0.822s，切成约 7 秒的段后是 0.412s。原始 Whisper 时间戳不能直接当字级时间用。
  - 局限：MIR-1k 是业余演唱、人声和伴奏分在两轨的卡拉 OK 数据，混音比商业流行乐干净。商业 C-pop 的误差会更大 [推断]。
- **粤语、闽南语、普通话**：MIR-MLPop 每种 30 首，字级时间，基于 Whisper-medium 的多任务模型（[repo](https://github.com/york135/MIRMLPop)）。
  - 数据集禁止商用。
  - README 没有给成绩，论文里的数字 **[未核实]**。
- **日语**：Fujihara 2011 的 LyricSynchronizer 用日语流行歌评测，带伴奏抑制（[PDF](https://staff.aist.go.jp/m.goto/PAPER/IEEEJSTSP201110fujihara.pdf)）[部分核实]。可比的数字 **[未核实]**。现代的、词级的、公开的日语基准没有找到。
- **韩语**：Chang & Lee 2017 在韩语和英语数据上做无监督对齐，先做无监督的歌声分离，摘要里没有数字（[arXiv](https://arxiv.org/abs/1701.06078)）。
- **结论**：CJK 必须自己建评测集。见第 6 节第 7 条。

### 4.4 在线和流式

- **古典声乐，在线最好**：AAE 0.38s，中位数 0.14s，0.3s 内 75%。离线同口径是 0.30s 和 83%（[Park 2024](https://arxiv.org/abs/2401.09200)）。
- **歌剧和京剧，在线**：平均 0.8–1.0s，1s 内 76–89%（[Brazier & Widmer 2021](https://arxiv.org/abs/2107.14496)）。
- **Lyrimuse 的设定**：位置已知、逐行开窗。精度应该接近离线，代价是延迟 1–3 秒出结果 [推断]。
  - "此刻唱到第几个字"这个问题，在线估计永远落后。所以实时侧只做行级的偏移和漂移。

### 4.5 对已有仲裁阈值的含义

- **"小偏差 ≤250ms" 是合理的**：当前最好系统的中位数误差约 50–100ms，均值 150–250ms（4.2 节），音频结果的正常误差都在这个范围内 [推断]。
- **"大偏差 >600ms" 是合理的**：均值和中位数的差（Stoller 一行 0.82 对 0.10）说明误差长尾集中在少数行。超过 0.6s 基本是整行对错，而不是细微误差 [推断]。
- **"整首 >30% 的行判为模型错就整首不用" 是合理的**：在用错版本、AutoMix、采集故障这些场景下会触发 [推断]。
- **不同语种、不同曲风的分布差别很大**（4.2 节）。阈值最好按语种分组标定 [推断]。

---

## 5. macOS 工程要点

### 5.1 计算单元的选择

- **Core ML 和 ANE**
  - 苹果为 ANE 优化 Transformer 的原则：
    - 用 `(B, C, 1, S)` 的 4D、通道优先布局；
    - 用 Conv2d 代替 Linear；
    - 尽量少做 reshape 和 transpose；
    - 把注意力切成小块。
  - 在 iPhone 13 上的 distilbert，"最多快 10 倍，峰值内存少 14 倍"，3.47ms 时功耗 0.454W，9.44ms 时 0.072W（[Apple ML Research](https://machinelearning.apple.com/research/neural-engine-transformers)）。
  - 计算单元的设置只是提示，实际在 CPU、GPU、ANE 之间怎么分由 Core ML 决定 [部分核实：[arXiv 2606.22283](https://arxiv.org/pdf/2606.22283) 的摘要]。要用 Xcode 的 Core ML instruments 确认落在哪里。
  - 按模型类型：
    - 卷积 U-Net（MDX-Net）适合 ANE，比 GPU 快约 3 倍；
    - 长序列 RoFormer 在 ANE 上慢 3 倍，放 GPU；
    - HTDemucs 的 iSTFT 图会被 ANE 拒绝（以上见 [Vocalizer](https://github.com/0xArx/vocalizer-mac)、[slaughters85j](https://huggingface.co/slaughters85j/htdemucs-coreml)）。
  - 对齐器（wav2vec2、HuBERT 一类）可以按固定长度分块转成 Core ML，放 ANE 或 GPU。实际效果要测 [推断]。
- **ONNX Runtime CoreML EP**（[文档](https://onnxruntime.ai/docs/execution-providers/CoreML-ExecutionProvider.html)）
  - 支持的算子表里没有 STFT、DFT、LSTM，也没有注意力算子；
  - 动态形状"可能明显拖慢性能"；
  - 不设 `ModelCacheDirectory` 时，每次建会话都要重新编译，复杂模型"可能要几分钟"；
  - 即使打开 ANE 选项，也"不保证整个模型只在 ANE 上跑"。
  - 结论：只适合做验证，不适合作为线上路径 [推断]。
- **MLX**
  - README 写着支持的设备"目前是 CPU 和 GPU"（[mlx](https://github.com/ml-explore/mlx)）。维护者表示，因为 ANE 是闭源 API，暂时没有支持计划，大模型在 GPU 上往往更快（[issue #18](https://github.com/ml-explore/mlx/issues/18)）。
  - 适合在 GPU 上跑 HTDemucs 或 RoFormer：demucs-mlx 在 M4 Max 上约 72 倍实时。有 Swift 包（[demucs-mlx-swift](https://github.com/kylehowells/demucs-mlx-swift)），MIT 许可，和 GPL 兼容。
- **STFT 和重采样**：放在 vDSP / Accelerate 里，不放进模型（[Vocalizer](https://github.com/0xArx/vocalizer-mac)）。

### 5.2 能耗与调度

- **公开的 ANE 功耗数字**
  - WhisperKit 的文本解码器在 ANE 上的一次前向，功耗从 1.5W 降到 0.3W（[arXiv](https://arxiv.org/html/2507.10860v1)）；
  - distilbert 在 ANE 上 0.072–0.454W（[Apple](https://machinelearning.apple.com/research/neural-engine-transformers)）；
  - 苹果的设计口径是 ANE"每瓦性能针对 10W 以下优化"（[WhisperKit](https://arxiv.org/html/2507.10860v1)）。
  - 持续分离音频的整机耗电没有找到公开数字 **[未核实]**。
- **粗估：分离的占用很低** [推断]
  - MDX-Net 质量档每 5.94 秒音频耗 99ms ANE 时间。按 25% 重叠算，大约占 2% 的实时，也就是每首 4 分钟的歌约 5 秒 ANE 时间。
  - Vocalizer 的实时档每 46ms 跑一次，计算占比到了 0.54–0.60（[Vocalizer](https://github.com/0xArx/vocalizer-mac)）。对齐不需要这么密。
- **调度**
  - 异步对齐用 `.utility` 或 `.background` QoS；
  - 遇到低电量模式或热状态到 serious，就暂停或推迟。对应 API 是 [`isLowPowerModeEnabled`](https://developer.apple.com/documentation/foundation/processinfo/islowpowermodeenabled) 和 [`thermalState`](https://developer.apple.com/documentation/foundation/processinfo/thermalstate)；
  - RoFormer 这类 GPU 重活，只在接电源、并且用户开了"高质量"时才跑 [推断]。
- **度量**：用 `powermetrics` 采 CPU、GPU、ANE 功率做 A/B。具体采样器名称 [未核实]，以本机 `man powermetrics` 为准。

### 5.3 内存与缓冲 [推断，按格式算]

| 数据 | 速率 | 一首 4 分钟的歌 |
|---|---|---|
| 16kHz 单声道 float32 | 64KB/s | 约 15MB；用 int16 约 7.7MB |
| 44.1kHz 立体声 float32（分离器输入） | 约 353KB/s | 约 85MB |

- 分离器输入的整首数据太大，应该边播边分离：只保留约 10 秒的滑窗，大约 3.5MB；分离出的人声降到 16kHz 后再留。
- 模型权重：
  - MDX-Net 15–32MB（[gyoom](https://huggingface.co/gyoom/UVR-MDX-CoreML)）；
  - Kim RoFormer fp16 403MB（[Vocalizer](https://github.com/0xArx/vocalizer-mac)）；
  - HTDemucs Core ML fp32 约 405MB（[slaughters85j](https://huggingface.co/slaughters85j/htdemucs-coreml)）。
- 推理时的激活内存 [未核实]，要实测。
- 全部放在内存里，不写盘，用完即释放（见 2.5 节的文案）。

### 5.4 同类产品的做法

- **Apple Music Sing**
  - 功能：可调人声（"会降低人声音量，但不会完全去掉"）、实时歌词、背景人声独立动画、对唱视图（[Newsroom](https://www.apple.com/newsroom/2022/12/apple-introduces-apple-music-sing/)）。
  - 设备要求：iPhone 11 及以后或 SE 第三代、指定的几款 iPad、Apple TV 4K 第三代，**不包括 Mac**（[支持文章](https://support.apple.com/en-gb/127940)）。
  - 歌词时间是事先编好的逐音节数据，不是现场对齐 [推断]。这和 Lyrimuse 把 AM 的 TTML 当作最高优先级来源的思路一致。
- **djay（Algoriddim）Neural Mix**
  - 通过 Core ML 在 ANE 上做实时分离，需要 A12 及以后的芯片，每台设备的质量档位自动选择（[帮助](https://help.algoriddim.com/user-manual/djay-pro-mac/neural-mix)、[AppleInsider](https://appleinsider.com/articles/20/06/18/apples-neural-engine-tapped-in-new-djay-pro-to-reinvent-live-mixing)、[Engadget](https://www.engadget.com/djay-pro-ai-machine-learning-neural-mix-isolate-audio-elements-on-the-fly-130014409.html)）。
  - CDM 从许可文件推测其中用了 Spleeter（[CDM](https://cdm.link/djay-pro-ai-stem-separation/)）[未核实]。
  - 订阅曲目因为 DRM 不能拉进 djay 混音（[Algoriddim](https://help.algoriddim.com/topic/music-streaming/drm-protected-songs)）[部分核实]。这是 MusicKit 文件层面的限制，跟输出层的 tap 是两回事。
- **Logic Pro Stem Splitter**：要求 M1 及以后，没有公开 API（[Newsroom 2024](https://www.apple.com/newsroom/2024/05/logic-pro-takes-music-making-to-the-next-level-with-new-ai-features/)、[支持文章](https://support.apple.com/120406)）。
- **Vocalizer**：Mac 上最接近 Lyrimuse 场景的开源实现，用进程 tap 加流式分离。上面的数字大量引用自它（[repo](https://github.com/0xArx/vocalizer-mac)）。
  - 代码 MIT，虚拟声卡驱动基于 BlackHole，是 GPL-3.0。
  - 可以直接参考它的 `StreamingSeparator` 设计：窗口、步长、前瞻、交叉淡化、启动时测时延来定安全余量。
- **Spotify Karaoke**：用麦克风给演唱打分，歌词照常滚动，人声是压低还是去除说法不一（[Tom's Guide](https://www.tomsguide.com/how-to/how-to-use-spotify-karaoke)）[未核实]。

---

## 6. 建议

1. **采集**
   - 保留现有的进程 tap 方案，另建一个对齐专用的 tap：立体声混音、`.unmuted`、私有。
   - IO 回调里记录 `mHostTime`、`mSampleTime` 和锚点时段 ID，写进无锁环形缓冲。缓冲按 16kHz 单声道保留当前这首歌。
   - 采集时同时做这些检测和处理：
     - 格式变化、默认输出变化：重建 tap；
     - 持续全零但播放器在出声：判为权限或故障，完整拆掉重建一次，再失败就降级；
     - 设备电平：做响度归一化。
   - 时延估计补上 `kAudioStreamPropertyLatency`。AirPlay 的 0.5 秒上限要么单独放宽，要么标记"不可信"。
2. **隐私和开关**
   - 新开"用声音校准歌词时间"的开关，默认关闭。
   - 改写 `NSAudioCaptureUsageDescription` 和功能清单里"只读取音量、不保存声音"的承诺，明确说明：只在本机内存里分析，用完即丢，不写盘，不上传。
   - 与"音浪跟随音乐"共用同一项系统权限，但开关分开。
3. **分离**
   - 默认用 UVR MDX-Net 人声模型（Voc FT 或 9482），转成 Core ML fp16 放 ANE，STFT 和 iSTFT 用 vDSP。
   - 用质量档：5.9 秒窗口、约 1 秒步长、0.5 秒前瞻。
   - 设置里写明出处：UVR / Anjok07 / Kimberley Jensen。
   - 高质量可选 Kim MelBand RoFormer，只在异步、接电源时用。
   - HTDemucs 只作为内部评测基线，不分发。不碰 NC 权重。
4. **实时侧，对应决策①**
   - 用人声活动曲线和文本人声曲线做互相关，稳健地估计偏移和速度比例。
   - 只在偏移超过约 300ms、连续 3 行方向一致时才平滑施加。
   - 锚点跳变（Spotify 晚锚点、QQ 的抖动、seek）后分段重新估计。
5. **逐行准实时和异步，对应决策②**
   - 逐行开窗（行首 − 1.5s 到行尾 + 1.5s），依次做分离、CTC 强制对齐，窗口边缘加吸收 token。
   - 背景人声行和对唱行第二遍再对。
   - 人声覆盖率低于阈值的窗口跳过，AutoMix 和交叉淡入淡出的过渡段跳过。
   - 输出 `AudioAlignment` 交给 `audio.go` 仲裁。
6. **置信度**：把后验均值、窗口最小值、人声覆盖率、时长 z 分数、邻行平滑度用逻辑回归校准成 `Conf`，再回头调 0.7 / 0.8 / 0.6 这几个阈值。
7. **评测**，这是最先要做的一步
   - 本地评测集：
     - 有 Apple Music 逐音节 TTML 的中英文歌，每种至少 50 首。它同时给出参照，以及"播放器 × 路由"的常量偏移；
     - 西语参照：Jamendo MultiLang，英法德西四种；
     - 普通话参照：MIR-1k，限学术用途，只在内部用。
   - 日语、韩语、粤语从 AM 的 TTML 里各挑 20–30 首。
   - 指标：AAE、中位数、0.3 秒内命中率、行首误差，按语种和曲风分别报告。
   - 对照组：不分离 vs MDX-Net vs RoFormer。
8. **先测，再做功能**：先按 2.9 节的组合做一张"能不能 tap、格式、时延、偏移"的表，重点是 Apple Music 的下载、无损、AirPlay，以及 macOS 14.2–26。结果出来再决定第 1–5 条的范围。
