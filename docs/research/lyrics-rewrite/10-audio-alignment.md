# 音频对齐:App 内实现(方案一 + 方案二)

> **日期**:2026-11-29　**分支**:lyrics-rewrite　**机器**:Apple M3 Max / 36 GB / macOS 27.3
>
> 依据:`02-implementation-plan.md` §0(仲裁规则)、`audio-align/eval-results.md`(选型与协议)、
> `audio-align/separation-capture-streaming.md`(采集要求)、`audio-align/coreml-models.md`(Core ML 接口)、
> `06-engine-integration.md` §10(引擎接收这一侧)。本文只讲 App(Swift)这一侧。

## 0. 结论

- **两条路都接上了**,共用同一套分离器和 CTC 模型:
  - ① **实时行级校正**:开播(或跳转)后,开头最多 5 行各开一个 10 s 窗口,单独分离、CTC 对齐、取行首。至少 3 行、彼此相差 < 300 ms、
    占有效行多数时取中位数,作为会话修正。修正只有一个数,进 `LocalPlaybackSource` 的歌词时间轴,所有表面一起生效;
    歌词舞台从时间轴里把它减掉,改走时钟的外部修正入口渐进生效,不跳。**测出的值按曲目记下来**(只存「文本 − 音频」这一个
    跟用户偏移无关的数,§5.1),下一次开播立刻沿用;后台照样再测,一致就只更新记录,不一致而且新结论够格才重新校正。
    引擎换上对过音频的 TTML 时清零,记录作废。
  - ② **异步逐字**(设置里「计算完整逐字时间」,**默认关**):打开后整首边播边做流式分离、存 16 kHz 人声(默认只在接着电源时)。
    一首歌可以分几次采齐(§6.1):暂停、往前跳、往回跳、拖进度条都照样采,覆盖按采到的歌曲时间的并集算;收尾时对齐这一次
    完整覆盖到的段,跟待交区里以前的拼起来,行数覆盖凑够 85% 才写成 `<数据目录>/lyrimuse-audio-alignment/<uuid>.json`
    交给引擎(引擎「对过音频的不再收」,交早了就补不上),不够就把时间存回待交区,下次播到剩下的部分时补。人声只在内存里。
- **Swift 结果跟 Python 评测对得上**(§7):
  - 分段协议 ≤0.3 s 命中:MIR-1K 99.61%(Python 99.56%),JamendoLyrics 95.68%(95.54%);
  - 实时窗口逐窗一致,三行后偏移误差 0.020 s / 0.0505 s 与 Python 相同;
  - 从混音开始、用 Swift 分离器的整条管线:99.51% / 95.59%。
- **前端和 Core ML 运行器全部过了转换侧的测试向量**(四个模型 21 项):MDX 分离结果对 ONNX FP32 是 64.6 dB,
  Dolphin 的 argmax 逐帧一致,两个 wav2vec2 的前端误差 < 1e-6。
- **App 里实际跑的那条路**(48 kHz 块、流式分离、实时窗口单独分离、播完分段对齐)在 4 首歌上模拟:进程 CPU 是实时的
  1.4–2.9%;文本整体晚 800 ms 时,实时校正估出 741–815 ms;整首的行首准确率跟评测逐首一致(§7)。
- **按真实播放习惯模拟**(§7.1:中途暂停 5 s、往前跳、往回跳、拖进度条、暂停 5 分钟、两次各听一半、隔天补听):普通话两首、
  英语 B 交出去的行首准确率跟不跳转的一遍基本一样;最难的英语 A 在 62–74% 之间晃(不跳那一遍 73.8%),是整体偏移起点敏感,
  还要更多歌确认。CPU 是实时的 1.9–5.1%;暂停 5 分钟时模型确实放掉了。
- **真机**:用户已经给了「仅系统录音」授权,旧版本在 Spotify 上跑出过数据(§9.1);新版本的真机步骤在 §9.2。

## 1. 架构与文件

```
tap(立体声混音,48 kHz,带 mSampleTime / mHostTime)
  → AlignCaptureRing(8 s 上限)── 0.25 s 取一次 ──→ AlignSession(utility 队列)
      AlignCaptureTimeline:IO 块 → 歌曲时间(锚点外推 + 起点中位数),跳转 / 暂停 / 变速 / 缺口 / 全 0 块
      AAResampler 48 → 44.1 kHz(零群延迟 sinc)
      ├─ 实时:这一段最近 24 s 原始音频 → 窗口到齐就单独 demix → 16 kHz → AlignEngine → AlignOffsetEstimator
      │        → 结论跟 AlignOffsetStore 里记的比(一致只更新记录 / 不一致重新校正)
      └─ 整首:一串(chain)够 4 s 才开 MDXSeparator,每段一个,流式 demix → (L+R)/2 → 16 kHz
               → AlignVocalStore(按段存,Int16 块浮点,40 MB 上限)
  收尾(换歌 / 单曲循环 / 放到头停下 / 长暂停)→ AlignFinalizer:
      AlignSession.alignPass(每段挑一串能覆盖的;待交区里有的行跳过、抽两段核对)→ AlignPending.merge(比整体偏移)
      ├─ 凑够 85%:AudioAlignmentFile(带 passes)→ 引擎;删掉待交区
      └─ 不够:AlignPendingStore(只有时间)
```

| 文件 | 内容 |
|---|---|
| `LyrimuseCore/AudioAlign/AudioAlignDSP.swift` | vDSP 实数 DFT、STFT / iSTFT(torch 口径)、Slaney 梅尔、Dolphin log-mel、wav2vec2 归一化、sinc 重采样、20 ms 能量 VAD |
| `…/CTCForcedAlign.swift` | 按列收集的对数后验、Viterbi(逐行照 `torchaudio.functional.forced_align`,含平局规则)、`merge_tokens` |
| `…/AlignText.swift` | TTML 音节 → 对齐单元(atom)、两种词表的 token 化、英语数字读法 |
| `…/AlignEngine.swift` | 一个窗口的对齐(atom 起止、置信度、人声占比)、分段规划、实时偏移估计 |
| `…/AlignSeparator.swift` | MDX 的 STFT → 模型 → iSTFT、`demix()` 的分块交叉淡化(整段 / 流式) |
| `…/AlignCoreML.swift` | Core ML 运行器:CTC(档位、分窗、FP16 输出、列收集)、MDX |
| `…/AlignModels.swift` | `metadata.json`(schema v1)解码、模型目录、编译缓存、计算单元选择 |
| `…/AlignCapture.swift` | 采集环形缓冲、时间轴、AutoMix 过渡段、人声缓存(内存上限) |
| `…/AlignSession.swift` | 一首歌一次播放的流程(实时 + 整首):段、串、跳转边上让出的一截、长暂停放模型(`suspend` / `resume`)、`alignPass`、`AlignPausePolicy` |
| `…/AlignPending.swift` | 方案二的待交区(`AlignPendingRecord` / `AlignPendingStore`,只有时间)、合并规则(`AlignPending`)、一遍收尾(`AlignFinalizer`) |
| `…/AlignOffsetMemory.swift` | 方案一测出的偏移按曲目记下来(`AlignOffsetRecord` / `AlignOffsetStore`)、存取和一致 / 不一致的判据 |
| `…/AlignContract.swift` | 交给引擎的 JSON(原子写、sha256) |
| `…/AlignLyricsSource.swift` | 读正在播的那一首的聚合 TTML(字节、sha256、key、相对路径、引擎写的音频摘要) |
| `…/AlignHarness.swift`、`AlignTestVectors.swift`、`NpyArray.swift`、`AlignPower.swift` | 离线工具、测试向量核对、npy、电源判断与主机时钟 |
| `LyrimuseCore/Local/ProcessAudioTap.swift` | 加了 `stereo`、`alignmentRing` 两个参数(默认值下音浪那条路行为不变) |
| `LyrimuseCore/Util/StorageMigration.swift` | 启动时把 `models/audio-align/` 标成不进 Time Machine(跟 `backups/` 一起) |
| `LyrimuseCore/Local/LocalPlaybackSource.swift` | 会话修正 `setAudioAlignmentCorrection(_:forTrackKey:)`,进引擎偏移和 `currentLyricsOffsetMs`,不进 `trackLyricsOffsetMs` |
| `LyrimuseCore/LyricsStage/StageClock.swift` | `snapExternalCorrection`(换文档那一帧直接就位) |
| `lyrimuse/AudioAlign/AudioAlignmentService.swift` | 主线程判断该不该做、沿用记下的偏移、暂停 / 停播时怎么办、接结果;工作队列上建拆 tap(换歌词时留着 tap、重放刚才的声音)、跑会话、长暂停放模型、写结果文件或待交区 |
| `lyrimuse/AudioAlign/AudioAlignSettingsCard.swift`、`AudioAlignCLI.swift` | 设置卡;`--audio-align check / run / simulate [--script …] / bench` |
| `lyrimuse/MenuBar/MenuBarPanel.swift`、`LyricsManager/LyricsManagerView.swift`、`LyricsAggregationSheet.swift` | 菜单栏面板歌词时间微调的悬停说明、歌词管理详情的事实行、「聚合来源」的音频对齐一节 |
| `lyrimuse/LyricsStage/StageSource.swift`、`StageHostView.swift` | 舞台采样带上会话修正,宿主交给时钟渐进生效 |
| `lyrimuse-selftest/AudioAlignTests.swift`、`AudioAlignPlaybackTests.swift` | selftest 组 `audio-align`(228 条断言;后一个文件是按真实播放习惯合成的块序列) |

## 2. 采集

- **单独一个 tap**:`ProcessAudioTap(…, stereo: true, alignmentRing:)`,立体声混音、私有、`.unmuted`,回调在自己的队列上,
  只做拷贝(交错 / 非交错都认)、记 `mSampleTime` 和 `mHostTime`。音浪那个单声道 tap 不变,两个 tap 互不影响。
- **歌曲时间**:每块的主机时刻换成 `Date`,用那一刻的锚点外推(`ProgressAnchor.extrapolatedPositionMs`)。一段连续采集里,
  歌曲时间只按采样数往前走;段起点取各块「锚点位置 − 已采时长」的中位数(QQ 音乐锚点有 ±1–1.5 s 的抖动,信中位数不信最近一次)。
  起点估计变了,缓存里这一段的块按段内偏移重新换算(`rebase`)。
- **输出延迟**:tap 拿到的是交给 HAL 之前的声音,这一刻对应的播放位置就是那一刻外推出的位置,所以写进结果的是歌曲时间,
  **不叠**输出延迟。舞台显示时照旧减 `AudioOutputRoute.outputLatencySecs()`(不封顶,AirPlay 约 2 s)。前提是播放器报的位置
  是「已交给 HAL」的位置,这跟舞台一直以来的假设一致;tap 的时间戳到底是交付时刻还是出声时刻,要拿到授权后实测(§9)。
- **守卫**:出现下面任一情况就结束当前一段(run),下一块起新的一段:采样时刻接不上(暂停时回调停了、环形缓冲溢出)、
  歌曲时间跟按采样数推的差 > 400 ms、没在播、没有锚点、速率不是 1(±2%)、**这一块全是 0**。全 0 的块(有的播放器暂停时照送
  空缓冲;歌里偶尔有数字静音)不进时间轴、不开段,也不进分离器。
- **接着还是跳转**:新一段按两种假设各算一次,有一种差 ≤ 400 ms 就算「接着上一段」(resumed),否则算跳转:
  - 停了:歌曲时间还在上一段的终点(暂停后继续,不管暂停期间播放器送没送空缓冲);
  - 没停:中间那段照样在放,歌曲时间 = 上一段终点 + 设备时钟走过的时长(歌里的静音、缓冲溢出丢的一截)。
  重建过 tap(长暂停之后)采样时刻换了基数,只认「停了」那种。接着的几段在歌曲时间上首尾相接,算同一串(chain)。
- **跳转的边**:锚点总是晚到(轮询最慢 2 s 一拍,事件唤醒一般几百毫秒),这期间跳转之后的声音还按跳转之前的位置记时间;
  工作队列一次取 0.25 s 的块、按取的那一刻的锚点外推,新一段开头那一截又可能是跳转之前的声音。所以播放中被跳转截断的那一段
  (采样接得上、歌曲时间跳了,`cut`)结尾 2 s 不用,紧接着的新一段开头 0.5 s 不用;暂停中跳转的不截(声音本来就停了)。
- **拖进度条的碎段**:一串加起来不到 4 s 的不开分离器、不存;够 4 s 才开,开的时候把这一段攒在原始音频里的部分补喂进去,
  所以一串的人声从这一串的头开始都有。
- **没授权 / 不在本机出声**:App 认为在播的块里一直全 0、累计 8 s(而且一块有声的都没有)才停;暂停时播放器照送的空缓冲,
  App 一知道暂停就不算(只数在播的块)。
- **长暂停**:暂停超过 1 分钟冲出分离器的尾巴、放掉分离器和 CTC 模型(工作队列和会话都放掉引用,内存真的回来)、拆掉 tap
  (菜单栏的录音指示随之熄灭),人声缓存留着;恢复播放时从编译缓存重新加载(一两秒,环形缓冲有 8 s 余量)、重建 tap、开新的一段。
  暂停超过 20 分钟这一遍收尾(§6),人声不再留。
- **换歌词**(开播初期的去抖):开播头几秒引擎常常连着换几次更好的歌词(真机上每首 10 s 里换 1–3 次,§9.1),原来每次都
  拆 tap 重建、采到的声音全丢,实时结论要从最后一次重来再等 27–37 s。现在换歌词只重来会话,tap 和环形缓冲留着(10 s 内没有
  新会话才拆;只给同一首歌留,换了歌照旧拆);会话头 30 s 里取过的块留最近 12 s,重放给新会话,开头几行的实时窗口不丢。
  重来一次的代价只剩一个会话对象和 ≤ 12 s 的重放,所以没有再加「歌词稳定几秒再开」的计时去抖(那样开头几行反而要等)。
  只在内存里。换播放器、换歌照旧结束会话。
- **AutoMix / 交叉淡入**:上一首还剩 3–40 s 就被换掉、或新歌不是从头放起时,新歌开头那一段(剩余时长 + 2 s,至少 12 s)
  不拿来对齐;提前换歌时,上一首最后 12 s 不交给引擎。
- **重采样**:自写的 Kaiser 窗 sinc(低采样率一侧每边 24 个零点,零群延迟,可流式)。不用 `AVAudioConverter`:它的延迟
  不好确定,对齐要毫秒级。
- **内存**:采集缓冲最多 8 s(平时只攒 0.25 s);实时用的原始音频 24–28 s(约 10 MB);换歌词重放用的最多 12 s(只在会话头 30 s);
  整首人声 Int16 块浮点,32 KB/s,上限 40 MB(约 21 分钟;往回跳听两遍的部分各存一份),满了之后不再存,已经存下的照样对齐,
  没存下的留给下次。模型:MDX 33 MB,Dolphin 150 MB,wav2vec2-large 631 MB(都是 FP16 默认变体;int8 变体在 GPU 上慢得多,
  不加载);暂停超过 1 分钟、或 3 分钟没有新会话就放掉。模型目录不进 Time Machine(能重新生成)。**声音从不写盘**;落盘的只有
  时间数据(§5.1、§6.1)。

## 3. 模型与前端

- 模型目录 `<数据目录>/models/audio-align/<id>/`,按 `metadata.json`(schema v1)加载;首次使用时 `MLModel.compileModel` 编成
  `.mlmodelc`,缓存在 `Caches/<bundle id>/audio-align/<id>-<sha256_tree 前 16 位>.mlmodelc`,换版本自动清掉旧的。
- **计算单元**:`compute_units.preferred`,`avoid` 里的不用。CTC 模型没测过(缺省或 `all`)时用 CPU + GPU:17 档枚举形状在
  ANE 上第一次编译要几分钟到十几分钟,wav2vec2 在 ANE 上还会 FP16 溢出;wav2vec2 一律 CPU + GPU。分离器缺省 `all`。
- **MDX**:STFT 7680 / 1024、周期 Hann、中心反射填充,只留 3072 个 bin、清掉最低 3 个,模型输出是人声复数谱;
  iSTFT 除窗平方和;`demix()` 的补零、0.75 步进、对称 Hann 交叉淡化、最后一块窗变短,流式版跟整段版逐样本相同。不做峰值归一化。
- **Dolphin**:先补零到 2 s 档位再算 log-mel(400 点周期 Hann 居中进 512、帧移 160、Slaney 梅尔、`ln(max(·,1e-10))`),
  全局 MVN 在图里。输出 FP16,按真实步长逐行用 vImage 转 float32,只收集要的列。
- **wav2vec2**:large 对补零前的样本做零均值单位方差,base 不做。
- **分窗**:≤ 34 s 一次前向;更长按 30 s 一窗、两侧各 2 s 上下文拼接(同 `aligners.py`)。有效帧 = `min(T, ceil(n / stride))`。

## 4. 文本侧

- **对齐单元**:TTML 主唱音节 → atom。CJK(汉字、假名、韩文音节)一字一个;拉丁文字按词,词被音节切开时(Hel|lo)在音节边界
  再切开、共用一个词号(只在不同词之间插 `|`)。标点、空白粘到前一个 atom 上,所以 atom 文字拼起来逐字等于这一行正文
  (引擎按归一后正文认行)。交给引擎的 `syl` 就是 atom:中文比按词给时间的源更细,英语保留 TTML 的音节粒度。
- **wav2vec2**:评测的 `clean_word` 口径(字母、数字、ASCII 撇号;’ 换成 '),小写 → NFKD → 去组合附加符 → 大写字母 token,
  词表外走通配列。App 里把阿拉伯数字读成英文(年份两位一读),评测对照时关掉。
- **Dolphin**:vocab[字] → vocab[▁字] → `tokenizer.json` 字符回退 → 通配;拉丁词按 `pieces` 的分数做 unigram Viterbi
  (等价 SentencePiece);数字逐位。中英混排的行照样整行对齐;没有 token 的 atom 按邻居插值。
- **Viterbi**:2L+1 个状态,平局规则跟 torchaudio 一致(在 45 组随机 + 平局样例上逐帧对照过)。
- **时间**:atom 起点 = 首个 token 首帧 × 帧长 − 模型已知偏差(wav2vec2-large 41 ms、base 31 ms、Dolphin 两个评测集 20 / 50 取 35 ms);
  终点 = 下一个 atom 的起点,中间有停顿时按人声能量截在这口气结束处;行尾延到这口气结束,不超过下一行、不超过起点后 3 s。
- **置信度**:逻辑回归输出「行首误差 ≤ 0.3 s」的概率,特征是各单元平均后验(通配 token 不算)里 ≥ 0.25 的占比和最低四分之一的均值,
  在评测集上用 Swift 管线标定(分段 + 实时窗口):
  - wav2vec2:JamendoLyrics 968 行,AUC 0.76;conf ≥ 0.9 时留下 71% 的行,其中 95% 落在 0.3 s 内(全体 90%);
  - Dolphin:MIR-1K 337 行只有 10 行出错,后验几乎区分不开(AUC 0.58),只用「强单元占比」一项,输出接近这个集的命中率(0.96–0.99),
    偏乐观。两组都要拿 Apple 逐音节 TTML 重新标定(§9)。
  - 人声占比 = 行窗里 20 ms 帧高于 max(−50 dBFS, 第 99 百分位 − 35 dB) 的比例。

## 5. 方案一:实时行级校正

- 从采集起点(或跳转处)之后 ≥ 0.3 s 开始的行里取最多 5 行,窗口 [行首先验 − 2.5 s, +7.5 s](跳转后贴着采集起点),
  文本 = 这一行 + 先验完全落在窗里的后续行。原始音频一到齐就单独 demix 这一窗,不等流式分离那 6 s 的延迟。
- 每行给出「先验行首 − 音频行首」;置信度 ≥ 0.5、|偏移| ≤ 2.5 s 的才算。跨度 < 300 ms 的最大一簇至少 3 行、占有效行多数时,
  取中位数;看满 5 行还没有就放弃。|修正| < 30 ms 不施加。置信度挡不住实时窗口里的错(多半是对到了上一行的尾音上,后验照样高),
  真正把关的是「几行一致」。
- **一处真源**:先验 = 文本时间 − (当前歌词偏移 − 会话修正),所以修正是相对「此刻显示」的残差,用户自己的全局 / 播放器 /
  单曲偏移照样叠在上面。修正进 `LocalPlaybackSource`,`currentLyricsOffsetMs` 和引擎偏移一起变,灵动岛、菜单栏、触控栏直接用;
  歌词舞台(窗口、悬浮)从 `lyricsTimelineMs` 里减掉它,再经 `applyExternalCorrection` 按 τ = 600 ms、最大斜率 0.35 渐进生效;
  换文档那一帧(本来就硬跳)直接就位。`trackLyricsOffsetMs`(「你调了多少」)不含它。
- **不重复施加**:换歌即失效;同一首歌的歌词换了时,如果是引擎按我们交的结果改写的(`lyrics_aggregation.audio.applied`、
  `captured_at` 对得上)只清零、不再估;别的变化清零后重来。
- **延迟**:一行开唱后约 7.5 s 窗口到齐,再加分离和对齐(§8),3 行一致时一般在开唱后 15–20 s 生效;记过的歌开播就生效(§5.1)。
- **暂停、跳转**:暂停后接着放不重来,跨在暂停处的那一窗跳过、后面的行接着估;跳转(包括暂停中跳转)后从新位置重新估,
  先验照旧不含会话修正,新结论直接替换,不叠加。

### 5.1 记下来,下次沿用

- **存什么**:`<数据目录>/lyrimuse-audio-align-state/offsets.json`(原子写,只有时间数据;曲目是哈希,不写歌名)。每首一条,
  按播放器分开,记「文本 − 音频」:实时估计的先验是「文本 − 此刻的歌词偏移 L」,估出的会话修正 C = 先验 − 音频,所以
  文本 − 音频 = C + L(L = 全局 + 播放器 + 单曲 + LRC `[offset:]` + MV / 空间音频,不含音频对齐自己的修正,以
  `LocalPlaybackSource.applyOffsets` 为准)。下次用的时候 C' = 存的值 − 那一刻的 L:用户之后改了自己的偏移,C' 跟重新测一遍
  得到的一样;会话进行中用户再调,照旧叠在上面(跟原来的会话修正语义一样)。
- **认什么**:曲目 = 聚合过的用 enrich key(歌词管理按它找),没聚合的用播放器报的身份;歌词版本 = 聚合 TTML 的 sha256,
  没有 TTML(只有 LRC / YRC 行,真机上 Spotify 那几首都是这样)时用**行时间签名**:各行起点(文本时间、用户偏移之前,
  `LyricsWindowLine.timeMs` 那条原始时间轴)的哈希。「文本 − 音频」只跟各行时间有关,所以签名里不放正文:引擎只改了字
  (繁简、标点、译文)时照样认得,哪一行起点变了(开播头几秒引擎换了更好的一版)就是新的一版、重新测。这首后来聚合了、
  按 enrich key 查不到时,再按播放器报的身份 + 聚合文档的行时间签名查一次,各行起点没变就接着用以前测的,之后记在聚合那条下面。
  引擎换上对过音频的 TTML(`lyrics_aggregation.audio.applied`)时删掉这条。
- **按播放器分开**:同一首歌在不同播放器里母版可能不同(前奏长度不一样),报的位置口径也不一样。这个播放器自己测过就用它的,
  没有就退回别的播放器最近测的那份(界面上写「另一个播放器测得」),之后这个播放器自己测出来照常比。
- **开播就用**:准备好歌词(开播、从中间续播、换了歌词之后)立刻按 C' 施加,走现有的渐进修正入口,不等 15–20 s。
- **后台再测**(先验本来就不含会话修正,跟存的值直接可比):
  - 新结论跟存的差 ≤ 100 ms:显示不动,只更新记录(确认次数 + 1,最近 5 次的中位数);
  - 差得多、而新结论本身够格(≥ 3 行一致那套判据,不够格的根本出不了结论):按新值重新校正(渐进,不跳),记下新值、重新数;
  - 这次没出结论(`disagree`、`low-confidence`):继续用存的值。
- **清除**:设置卡上「清除这首的记录」(也删这首待交区里的),或 `debug/audio-align?action=forget`。关掉「用声音校正歌词时间」时
  这首的修正撤掉、不再沿用,记录留着。

## 6. 方案二:异步逐字与引擎契约

- **什么时候做**:设置里打开「计算完整逐字时间」(**默认关**,新键,新装和老用户一样;关着时只做 ①,出结论后采集就停,
  不分离、不攒待交结果,已经攒着的不清,30 天没更新自然过期)。打开后还要接着电源,或打开「使用电池时也计算逐字时间」
  (这一行只在上面那个开关打开时出现);低电量模式、过热时不做。条目要有聚合 TTML;手改的歌词、已校准(钉住或调过单曲偏移)、
  已经对过音频的、这次运行里交过的都不做(引擎反正会拒)。
- **做什么**(一遍收尾,`AlignFinalizer`):冲出流式分离的尾巴,按评测 SEG 协议分段(组跨度 ≤ 25 s、> 3 s 的间隙断开、
  窗口两侧各 1 s;分组只看行与行的间隔,跟整体偏移无关);每段挑一串能覆盖窗口九成以上的声音(§6.1);AutoMix 过渡段、
  提前换歌的最后 12 s 连同跨在切口上的行一起不用。先验先按整体偏移挪过去:待交区里有就用它(几次播放估出来的,比这一遍
  开头几行稳),没有用 ① 估出的。窗口两侧只留 1 s,先验整体差得多就会切掉行首:第一遍之后用置信度 ≥ 0.5 的行再估一次剩下的
  整体偏移,超过 150 ms 就挪过去再对一遍(① 没出结论、文本整体晚 800 ms 的歌,行首准确率从 67% 回到 74%,跟评测持平)。
  凑够了要交时,用全部结果(各次播放的)再估一次整体偏移,这一遍用的偏移跟它差 150 ms 以上就按它把这一遍重对一次。
- **契约**(引擎侧见 `06-engine-integration.md` §10):

```json
{"version":1, "key":"<enrich key>", "ttml":"<lyrics_aggregation.ttml 原值>", "ttml_sha256":"<对齐时那份 TTML 字节的 sha256>",
 "alignment": {"model":"mdx-voc-ft+dolphin-base-ctc", "captured_at":"RFC3339", "passes":2,
               "lines":[{"key":"L1","start":ms,"end":ms,"conf":0..1,"voiced":0..1,
                         "syl":[{"start":ms,"end":ms,"text":"…","conf":0..1}]}]}}
```

  - 先写 `.<uuid>.json.part` 再改名(引擎不看点开头的文件);写之前再算一次 TTML 的 sha256,变了就不交(待交区也删)。
  - 时间是歌曲时间轴上的毫秒;置信度留 3 位小数。
  - `passes`(可选,新加):这份结果拼了几次播放。引擎只记着(日志、`lyrics_aggregation.audio.passes`、时间材料里的对齐结果),
    不参与仲裁;缺省按 1 算,老格式照收。
  - 交完马上丢掉缓存的人声,删掉待交区里这一首。

### 6.1 暂停、跳转、分几次听

| 场景 | 处理 |
|---|---|
| 中途暂停(任意时长) | 暂停那一刻这一段结束(全 0 的空缓冲不进时间轴);接着放时新的一段跟它在歌曲时间上接得上,算同一串,对齐窗口可以跨在接缝上。分离器每段各一个,上下文不跨不连续处 |
| 暂停超过 1 分钟 | 冲出分离器尾巴、放掉模型和 tap,人声留着;恢复时重新加载、重建 tap、开新的一段(同一串) |
| 暂停超过 20 分钟 | 这一遍收尾,人声丢掉,对上的进待交区 |
| 往前跳 | 跳过的部分这一遍没有;两边完整覆盖到的段照样对齐 |
| 往回跳 | 听了两遍的部分各存一份;每段挑能完整覆盖它的那一串,一样全时挑更长的(分离器上下文更多、起点估计更稳)。覆盖按歌曲时间的并集算,不重复计 |
| 连续拖动 | 一处只停一两秒的碎段(一串 < 4 s)不分离、不存;播放中跳转两边各让出一截(§2) |
| 暂停中跳转 | 继续播放时按跳转处理,实时校正从新位置重估;两边都不截 |
| 放到头停下、不换歌 | 停在曲长附近 2 s、或最后一行唱完停了 5 s、或离结尾 30 s 内停了 1 分钟:这一遍收尾;之后再放这首就开新的一遍 |
| 换歌 / 单曲循环回到开头 | 跟原来一样收尾 |

- **没有一串能覆盖整段时**按行拆开:每行在能覆盖它自己窗口的那一串上对,相邻、同一串的行合成一窗;拆开的窗口两头只延到
  跟邻行的中点,不把邻行的人声带进来。窗口里有的行文字都得在(哪怕结果不要),不然 CTC 会把别的行拉到那一行的人声上。
- **待交区**:`<数据目录>/lyrimuse-audio-align-state/pending/<sha256(key) 前 24 位>-<sha256(模型) 前 8 位>.json`,原子写,
  按 enrich key + TTML sha256 + 模型 id 认;TTML 变了、换了模型当场作废,30 天没更新过期,最多留 400 首。每行只存起止、置信度、
  人声占比、「文本 − 音频」和每个对齐单元的 [起, 止, 置信度],**不存字**:交给引擎时按同一份 TTML 现拆,单元个数对不上的行不交。
  key 也只存哈希。
- **下一次只补没覆盖的**:待交区里有的行不再对,只抽两段核对(窗口里的字照样给全)。
- **几次是不是同一份录音**:两次都对上的行 ≥ 2 行时,比音频行首差的中位数(≤ 150 ms 一致);没有重叠时比两边的整体偏移
  (文本 − 音频,各自 ≥ 3 行可信的中位数,≤ 300 ms 一致,宽一些是因为里面还带着文本时间本身的逐行误差)。不一致说明换了版本
  或播放器:丢掉旧的,这一遍原本跳过的行重新对(声音还在内存里),只留这一遍。这一遍可信的行不到 3 行、又没有重叠,判不了,
  不并,旧的留着;只有这一遍、它自己不到 3 行可信时也不存(存了下次也判不了)。
- **什么时候交**:待交区 + 这一遍的行数覆盖 ≥ 85%(分母是有可对齐单元的行)。一遍放完就够的,跟原来一样当场交。

## 7. 离线工具与对照结果

`lyrimuse --audio-align check | run | simulate | bench`(App 可执行文件,不起 App、不采集),或者
`cantilena://debug/audio-align?action=run|check|apply|reset`(在 App 里跑,结果写调试目录)。

| 集 / 协议 | Swift | Python 评测 | 说明 |
|---|---|---|---|
| MIR-1K SEG(Dolphin,评测的 MDX 人声) | 99.61% / MAE 0.0423 s / 中位 0.0321 s | 99.56% / 0.0428 / 0.0321 | 行首 98.41% 对 98.02% |
| MIR-1K SEG(Dolphin,Swift 从混音分离) | 99.51% / 0.0429 / 0.0320 | 99.56% / 0.0428 / 0.0321 | 整条 Swift 管线 |
| MIR-1K RT(Dolphin,评测的 MDX 人声) | 行首 ≤0.3 s 92.94%;3 行后偏移误差 0.020 s,100% 的歌 ≤0.3 s | 92.94%;0.020 s;100% | 逐窗一致 |
| MIR-1K RT(Swift 分离) | 91.76%;0.020 s;100% | — | |
| JamendoLyrics SEG(wav2vec2-large,评测的 MDX 人声) | 95.68% / 0.1232 / 0.0494 | 95.54% / 0.1249 / 0.0495 | 行首 92.97% 对 92.74% |
| JamendoLyrics SEG(wav2vec2-large,Swift 从混音分离) | 95.59% / 0.1233 / 0.0496 | 95.54% / 0.1249 / 0.0495 | 整条 Swift 管线 |
| JamendoLyrics RT(wav2vec2-large) | 行首 ≤0.3 s 67%;3 行后偏移误差 0.0505 s,80% 的歌 ≤0.3 s | 67%;0.0505 s;80% | 逐窗一致 |
| JamendoLyrics SEG / RT(wav2vec2-base) | 92.71%;RT 3 行后 0.0725 s、70% | 92.7%;0.0725 s;70% | |

- 格式是 ≤0.3 s 命中率 / 词字起点 MAE / 中位误差。评测模式不减模型偏差、不读数字,跟 Python 口径一致。
- 评测数据(MIR-1K、JamendoLyrics)只在 scratch 目录里用,不进仓库;导出窗口和打分的脚本也在 scratch 里。

**App 那条路的模拟**(`--audio-align simulate`:文件按 48 kHz 立体声 10 ms 一块喂进 `AlignSession`,锚点 = 文件时间;
LRC 由评测的行时间生成,整体推后 800 ms,「带噪」是评测 SEG 协议的逐行噪声 N(0, 0.25 s) 截在 ±0.6 s):

| 歌 | 实时校正(干净 / 带噪先验) | 整首行首 ≤0.3 s(带噪先验) | 评测同一首(SEG 行首) |
|---|---|---|---|
| 英语 A(4:03) | 761 ms / 放弃(几行不一致) | 73.8% | 73.8% |
| 英语 B(3:42) | 741 ms / 841 ms | 91.9% | 94.6% |
| 普通话 A(0:32) | 815 ms / 975 ms | 90.0% | 90.0% |
| 普通话 B(1:02) | 815 ms / 1055 ms | 100% | 100% |

带噪先验下实时那一步偏得多,是因为每行本身就差了几百毫秒(这正是 ② 要修的),中位数跟着动。

### 7.1 按真实播放习惯模拟(`--audio-align simulate --script`)

跟上面同一条路(48 kHz 立体声 10 ms 一块喂进 `AlignSession`),外加 App 的口径:锚点晚到(跳转 300 ms、暂停 / 继续 150 ms),
工作队列每 0.25 s 取一次块、按取的那一刻的锚点外推;暂停时播放器照送全 0;暂停超过 60 s 放掉模型(`suspend`),恢复前重新加载;
`|` 是这一遍收尾(`AlignFinalizer`,待交区在内存里传给下一遍)。LRC 同上:带噪先验 + 整体晚 800 ms。指标是交出去的行里
行首 ≤ 0.3 s 的比例(只算指标,不输出歌词)。

| 脚本(4 分钟英语歌;普通话短歌按比例缩短) | 内容 |
|---|---|
| 不跳 | `play:end` |
| 暂停 + 往前 + 往回 | `play:40,pause:5,play:20,seek:+30,play:40,seek:-75,play:end`(普通话:`play:9,pause:5,play:4,seek:+5,play:5,seek:-9,play:end`) |
| 拖动 | `play:30,seek:+15,play:1,seek:+20,play:1,seek:-10,play:1,seek:40,play:end` |
| 暂停 5 min | `play:50,pause:300,play:end`(普通话 `play:12,…`) |
| 两次各听一半 | `play:110,\|,seek:100,play:end`(普通话 `play:16,\|,seek:12,play:end`) |
| 隔天补听 | `play:60,seek:+60,play:end,\|,seek:0,play:end` |

| 歌 | 不跳 | 暂停 + 往前 + 往回 | 拖动 | 暂停 5 min | 两次各一半 | 隔天补听 |
|---|---|---|---|---|---|---|
| 英语 A(4:03,42 行) | 73.8% | 69.0% | 65.0%(交 40 行) | 66.7% | 61.9%(2 次) | 73.8%(2 次) |
| 英语 B(3:42,37 行) | 89.2% | 94.6% | 88.2%(交 34 行) | 91.9% | 89.2%(2 次) | 91.9%(2 次) |
| 普通话 A(0:32,10 行) | 90.0% | 没交:凑到 80%,进待交区 | — | 90.0% | 90.0%(2 次) | — |
| 普通话 B(1:02,20 行) | 100% | 100%(交 17 行) | — | 100% | 100%(2 次) | — |

- 不跳那一遍跟 §7 的 simulate 一致(英语 A 73.8%)。普通话两首、英语 B 在各种脚本下基本不变(英语 B 89–95%,波动两个方向都有)。
- 英语 A 在 62–74% 之间晃:逐行对照,翻转的是评测里本来就差 > 1 s 的那几行附近的边缘行,原因是整体偏移的起点不同(暂停前后
  实时校正有没有出结论、出了多少,分几次听时每遍各自估),窗口两侧只有 1 s。试过把剩余偏移迭代到收敛(门槛 75 ms),
  不跳那一遍反而掉到 64.3%,已改回只挪一次。要更多歌才能说清是不是系统性的(`aa/playsim3.sh`:再加 4 首英语、4 首普通话,
  还没跑)。
- 普通话 A 那个脚本没凑够 85%:13 s 处往前跳截断的那一段让出 2 s、往回跳到 14 s 的那一段又让出 0.5 s,正好吃掉两行。
- 开销:进程 CPU 是实时的 1.9–5.1%(拖动、暂停时多出来的是碎段和重开分离器);峰值常驻 0.8–1.7 GB(模型);人声缓存峰值
  ≤ 8.8 MB(往回跳听两遍的部分各存一份);暂停 5 min 时模型对象确实释放(弱引用变空),物理内存 689 → 474、673 → 557、
  463 → 297、497 → 330 MB(Core ML 权重是映射进来的干净页,大头不算在 phys_footprint 里)。

## 8. 开销

release 构建,M3 Max。模型单独的耗时见 `coreml-models.md` §8(MDX 在 ANE 上每块 74 ms,Dolphin / wav2vec2 在 GPU 上每 10 s
窗口 17 / 57 ms)。

| 项 | 数 |
|---|---|
| 整条路的进程 CPU(流式分离整首 + 5 个实时窗口 + 播完对齐) | 实时的 1.4–2.9%(4 分钟英语歌 4.4–6.7 s CPU) |
| 分离(Core ML,ANE) | 4 分钟歌 5.6–6.6 s,摊到播放过程里 |
| 实时窗口 | CTC 每窗 Dolphin 18 ms、wav2vec2-large 约 150 ms;单独分离 11 s 音频 3 块 |
| 播完后整首对齐 | 4 分钟英语歌 2.7–7.1 s(带两遍),普通话 1 分钟 0.6–1.1 s |
| 内存(不含模型) | 采集缓冲预留 2 × 16k 帧、实时原始音频 ≤ 28 s × 44.1 kHz 立体声(约 10 MB)、整首人声 32 KB/s(4 分钟 7.5 MB,上限 40 MB) |
| 进程峰值常驻(含模型) | 英语(wav2vec2-large + MDX)约 1.7 GB,普通话(Dolphin + MDX)约 0.8 GB;3 分钟没有新会话、或暂停超过 1 分钟就放掉模型 |
| 按脚本播放(暂停、跳转、拖动、分几次听,§7.1) | 进程 CPU 是实时的 1.9–5.1%;暂停 5 min 放掉模型后物理内存降 116–215 MB |

- 工作队列是 utility QoS;tap 回调只拷贝。音浪那个 tap 不受影响。
- 第一次加载:`.mlpackage` 编译 < 0.1 s;MDX 第一次上 ANE 约 1.6 s,之后系统缓存;加载后各空跑一次(MDX 一块、CTC 10 s 档),
  避开 GPU 每个新形状第一次调用的 0.1–0.5 s。
- 没测功耗(`powermetrics` 要 root)。

## 9. 已验证 / 待验证

**已验证**

- 前端与 Core ML:四个模型 21 项测试向量全过(`--audio-align check`)。
- Viterbi、token 化、实时偏移估计、契约 JSON、采集时间轴、内存上限、分段、语言选择、重采样、VAD、npy:selftest `audio-align`。
- 整条会话流程(合成音频 + 假模型):48 kHz 块 → 时间轴 → 重采样 → 流式分离 → 缓存 → 实时窗口单独分离 → 偏移估计
  → 跳转处理 → 整首分段对齐,文本整体晚 600 ms 时估出 +600 ms,逐行起点误差 < 80 ms。
- 按真实播放习惯合成的块序列(`AudioAlignPlaybackTests.swift`,假播放器的锚点晚到:跳转 300 ms、暂停 / 继续 150 ms;
  12 行的合成歌,底下一层很轻的伴奏,行与行之间不是数字静音):
  - 中途暂停 5 s(照送全 0 / 回调停掉两种):算「接着」不算跳转,实时校正不被打断(≈ 600 ms),跨在暂停处的那一行也对上,12 行一次交;
    暂停时的空缓冲不算「播放中全 0」;
  - 暂停 5 min:60 s 后分离器和 CTC 模型确实释放(弱引用变空),采到的人声留着;恢复后重新拿到模型,整首照样凑齐;
  - 往前跳:跳过的几行没有,两边完整覆盖到的照样对齐、没有对到另一处的声音上(±80 ms);进待交区;
  - 往回跳:12 行各交一份、±80 ms;覆盖按歌曲时间的并集算;
  - 连续拖动:碎段不分离不存,只留拖动前后两段;
  - 暂停中跳转:算跳转,实时校正用新位置之后的行重估,仍是 ≈ 600 ms;
  - 两次各听一部分:一致、凑齐 12 行一次交,`passes` = 2,第二遍只补没覆盖的行,交出去的按 TTML 次序、单元的字现拆回来;
  - TTML 的 sha256 变了作废、30 天过期、「清除这首的记录」删掉各个模型的;待交区只存时间(没有 `text`),文件名是哈希;
  - 另一个母版(整体晚 700 ms)那一遍:判不一致,丢掉旧的,原本跳过的行重新对上;
  - 合并规则:没有重叠时比整体偏移、两次都对上的行比音频起点、可信的行不够判不了就不并、同一行留置信度高的;
  - 方案一的记录:写盘后重读、跟用户偏移无关的口径(用户把单曲偏移从 0 调到 +150 后,沿用的修正跟重新测一样)、歌词换了不套用、
    退回别的播放器测的、一致 / 不一致的判据、按播放器分开存、歌词换了整条重来、作废时删掉;
  - 暂停 / 停播的策略(放到头、最后一行唱完、快放完时停下、中途暂停、长暂停);「计算完整逐字时间」关着时不分离、不存人声、
    出结论后不要更多声音;这个开关默认关。
- 会话修正经 `debug/audio-align?action=apply&ms=…` 可以不靠采集验证各表面。
- 引擎:请求里的 `alignment.passes` 记进摘要和时间材料,没写的不记(`TestAudioAlignmentRequestCarriesPasses`)。

### 9.1 真机:旧版本在 Spotify 上的数据(17:13 那次构建,用户自己放歌,被动观察)

- 开播头 10 s 里「lyrics changed, restarting」连着 4 次:先是没有逐行歌词,然后 59 行 → 53 行 → 53 行,每次都拆了 tap 重建。
  这一版换歌词只重来会话、tap 留着、重放刚才那十几秒(§2)。
- 第一首:开始约 45 s 后实时偏移 +141 ms,3 行一致,跨度 180 ms;生效后采集停止(只做 ① 时就该这样)。
- 第二首:「realtime gave up: disagree」;用户随后跳了一下进度,「seek while idle」重新开了采集。
- 这几首都是 `aggregated=false`(条目没有聚合 TTML,只有 LRC / YRC 行),方案二本来就不做;方案一的记录按行指纹认歌词版本(§5.1)。
- 用户暂停在 95.9 s 时会话一直开着(capturing-realtime)、tap 也一直开着;这一版暂停超过 1 分钟就放掉模型、拆掉 tap。

### 9.2 真机验证步骤(新版本,要用户自己放歌;不放音频、不控制播放器)

看日志:`/usr/bin/log show --last 30m --style compact --predicate 'subsystem == "io.github.ding113.cantilena" && category == "audio-align"'`;
看状态:`open -g "cantilena://debug/state"`,读 `~/Library/Caches/io.github.ding113.cantilena/debug/state.json` 里的 `audioAlign`
(标题、歌手、歌词行这类字段当正文,不往外贴)。

1. **记下来、下次沿用**:放一首出过实时结论的歌(日志 `realtime offset=… text-audio=…`),切走再切回来:开播就有
   `using the stored offset`,设置卡「开头几句校正」写「沿用上次」;十几秒后再出结论,差 ≤ 100 ms 时日志写 `agrees with the stored one`、
   卡上变「与上次一致」,显示不跳。换个播放器放同一首:先写「另一个播放器测得」。
2. **用户偏移**:沿用之后在菜单栏面板把这首调 +0.2 s,悬停中间那个数,说明里「合计」随之变;下次播放时沿用的修正 = 存的值 − 新的偏移。
3. **暂停**:播到一半暂停 5 s 再放:`resumes` + 1、没有 `seek`;暂停超过 1 分钟:日志 `suspended (models released…)`,`debug/state` 里
   `modelsLoaded` 为空、`capturing` 为 false,菜单栏录音指示熄灭;再放:`resumed after a long pause`,`modelsLoaded` 回来。
4. **换歌词**:开播头几秒引擎换歌词时日志是 `lyrics changed, restarting (tap kept)` 和 `new session on the same tap, replayed … s`,
   不再有反复的 `tap rate=` 建 tap。
5. **方案二**(要先在设置里打开「计算完整逐字时间」,插着电源,条目要有聚合 TTML):中途往前跳过一段、放完:日志
   `pass kept for later … coverage=0.6x`,设置卡写「这首已采到 6x%,下次播到剩下的部分时补上」;下次补听那一段放完:
   `submitted … passes=2`,引擎日志 `audio alignment … passes=2`。放到头让播放器停在这首不换歌:几秒后 `pass finished while stopped: ended`。
6. **没授权 / 全 0**:暂停期间(播放器照送空缓冲)不出现 `capture stopped: silent`。

### 9.3 还没验证

- 真机 tap:`mSampleTime` / `mHostTime` 的含义(交付时刻还是出声时刻)、各播放器 × 输出路由的常量偏移
  (内建、蓝牙、AirPlay;拿 Apple Music 逐音节 TTML 当参照);Spotify 的 +141 ms 是文本差还是这条路的常量,要拿逐音节 TTML 对照。
- Apple Music 在线 / 下载 / 无损 / AutoMix 的实际表现;各播放器暂停时到底是停回调还是照送空缓冲。
- 置信度系数的标定、仲裁阈值的回调(用 Apple TTML 做本地集);`disagree` 的比例。
- 粤语、日语、韩语、中英混排(模型声明支持,本轮没有评测集)。

## 10. 设置与隐私

- 设置 › 歌词 › 时间与断句 ›「音频对齐」卡:
  - 「用声音校正歌词时间」(默认开;装好模型、给了授权才生效,副标题说缺什么);
  - 「开头几句校正」(有正在放的歌时才有):当前这首施加的修正和方向(「歌词晚了 0.32 秒,已提前」)、来源(沿用上次 /
    另一个播放器测得 / 本次测得 / 与上次一致),右边「清除这首的记录」;
  - 「计算完整逐字时间」(默认关;关着时副标题说打开后能得到什么、代价是什么;打开后下面一行写这首凑到多少、交没交);
  - 「使用电池时也计算逐字时间」(默认关;只在上一个开关打开时出现,设置搜索登记了 RowGate);
  - 「对齐模型」(三类模型装没装,「在访达中显示」打开模型目录;没装时给放置说明);
  - 没授权时附「系统录音权限」的引导;
  - 隐私说明:「声音只在这台 Mac 上分析，不保存、不上传」。
- 三个开关都是这台机器的偏好,不随配置搬家(`ConfigPortability.machineLocalDefaultsKeys`),都进遥测的开关名单。
- 别处:菜单栏面板歌词时间微调中间那个数,悬停说明里写「开头几句校正另外挪了 +0.32 秒,合计 +0.52 秒」(中间那个数只是这首
  单独调的);歌词管理这首歌的详情事实行写「开头几句测得歌词比声音晚 0.52 秒」(存的是文本 − 音频)和「逐字时间已采到 62%」;
  「聚合来源」的音频对齐一节加上同样两行,外加「这份逐字时间拼了 2 次播放」。
- 模型目录 `<数据目录>/models/audio-align/`(约 1.4 GB,能用 `scripts/audio-align` 重新生成)不进 Time Machine:启动时标一次,
  App 运行时装上的模型在重读目录时补标。
- 调试:`cantilena://debug/audio-align?action=apply&ms=-300` 当作实时校正给当前这首一个会话修正(`reset` 清掉,`forget` 清掉这首的
  记录),`debug/state` 里 `audioAlign` 一段有开关、模型、阶段(capturing / paused / suspended / done…)、修正值和来源、记下的
  「文本 − 音频」、方案二的进度、各段各串(段号、来历、存下的范围、跳转截断)、待交区行数、重放了几秒、采集和分离的耗时。
- 设置搜索(两行新的 + 两条 RowGate)、功能清单(`audio-alignment` 改成只说方案一,新加默认关的 `audio-alignment-word-timing`)、
  15 种语言的文案都已登记;README 里没有讲音频对齐的段落,没改。

## 进度(2026-11-30:只改代码和文档,编译、测试、模拟、装机都暂停)

用户要求暂停时,本机负载太大:在另行通知之前不编译、不跑 selftest / go test、不模拟、不加载模型、不装机、不起 App、
不发调试深链。下面是停下时的状态,恢复构建后从「恢复后的验证顺序」开始。

**已完成(11-29 编译、测试过)**

- 方案二适配暂停 / 跳转 / 分几次听(§2、§6、§6.1):时间轴(全 0 块不进时间轴、「停了 / 没停」两种假设判接着还是跳转、
  重建 tap 后只认「停了」)、会话(段、串、跳转两边让出的一截、碎段 < 4 s 不分离、长暂停 `suspend` / `resume`、`alignPass`、
  `AlignPausePolicy`)、待交区(`AlignPending.swift`:记录、合并、一致性、`AlignFinalizer`)、工作队列(换歌词留 tap 并重放、
  长暂停放模型拆 tap、只数播放中的全 0、收尾写结果文件或待交区、事件带会话号、跨歌不复用 tap)、服务(放到头 / 最后一行唱完 /
  快放完停下 / 长暂停收尾,之后再放开新的一遍)。
- 用户追加的三条:开头几句的偏移按曲目持久化并下次沿用、一致 / 不一致的决策(§5.1);显示(设置卡、菜单栏面板悬停说明、
  歌词管理事实行、「聚合来源」、`debug/state`、`debug/audio-align?action=forget`);「计算完整逐字时间」开关默认关
  (设置、遥测名单、ConfigPortability、设置搜索 + RowGate、`settings-catalog.json` 再生成、`feature-list.json` + 功能清单再生成并
  `--check` 通过、15 种语言)。
- 引擎可选字段 `alignment.passes` + 测试;`06-engine-integration.md` §10 已同步。Go vet、全部测试带 / 不带 `-tags devtools` 都过。
- selftest:`audio-align` 228 条、`deep-links`、`settings-search`、`settings-ui`、`telemetry`、`contracts-settings`、
  `aggregation-ui`、`menu-bar`、`lyrics-manager`、`identity`、`main-thread-io` 都过(11-29 最后一次 debug 编译之后)。
- 按脚本模拟 4 首歌,结果写在 §7.1;真机(旧版本)的数写在 §9.1。

**11-30 只改了代码、没编译过的地方**(恢复后第一件事就是编译它们)

1. `LyrimuseCore/AudioAlign/AlignSession.swift` `alignPass`:剩余偏移改回只挪一次(试过迭代到收敛,英语 A 不跳那一遍
   73.8% → 64.3%)。改回的就是 11-29 编译过的那段原样代码。
2. `LyrimuseCore/AudioAlign/AlignOffsetMemory.swift`:`lyricsVersion(ttmlSHA256:lines:)` 改成
   `lyricsVersion(ttmlSHA256:lineStartsMs:)`,新加 `timingVersion(_:)`(没有 TTML 时的行时间签名,只看各行起点,不放正文)。
3. `lyrimuse/AudioAlign/AudioAlignmentService.swift`:`memoryKeys` 跟着改;`applyStoredOffset` 按 enrich key 查不到时,
   再按播放器报的身份 + 行时间签名查一次(这首以前只有 LRC / YRC 行时测过的那条)。
4. `lyrimuse-selftest/AudioAlignPlaybackTests.swift`:跟着 2 改了三处调用,加了「行时间签名只看起点」「TTML sha256 不同就是新的一版」两条。
   以上都逐处核对过类型、可选值、参数标签(都在 Core 或同一个 `@MainActor` 服务里,不涉及新的跨线程访问;没有新文件)。

**关于用户提过的两条**

- 开播初期歌词连着变几次、每次都拆 tap 重建:11-29 已改成换歌词只重来会话、tap 留着、重放刚才最多 12 s 的声音(§2「换歌词」),
  没再加计时去抖(理由写在 §2)。真机上要看到的日志:`lyrics changed, restarting (tap kept)`、
  `new session on the same tap, replayed … s`,不再反复出现 `tap rate=`。
- 只有 LRC / YRC 行的条目用什么当歌词版本签名:行时间签名(上面第 2、3 条,§5.1)。待交区只给有聚合 TTML 的条目用(引擎契约要
  TTML 的 sha256),没有 TTML 的只有方案一的记录。

**恢复后的验证顺序**

1. `cd lyrimuse && DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer swift build`,先确认上面四处能编。
2. `.build/debug/lyrimuse-selftest -f audio-align`,再跑 `-f deep-links -f settings-search -f settings-ui -f telemetry -f contracts-settings
   -f aggregation-ui -f menu-bar -f lyrics-manager`,最后全量(lastfm 组那 3 条时区相关的照旧不管,`TZ=Asia/Shanghai` 下能过)。
3. 引擎 11-30 没改,Go 不用重跑;要跑就是 `GOTOOLCHAIN=go1.24.4`,带 / 不带 `-tags devtools`。
4. `swift build -c release --product lyrimuse`,跑 scratchpad 里的 `aa/playsim3.sh`(6 首英语、6 首普通话,LRC 和真值已生成),
   把结果补进 §7.1,重点看英语歌在各脚本下跟不跳那一遍差多少。
5. 拿 install 锁装机(`LYRIMUSE_VERSION=1.15.0 ./build.sh`),确认 App 起来、窗口和悬浮歌词恢复原状。注意:暂停时在跑的
   App 是别人装机时从工作树快照带进去的中间版本,不一定含最后几处修正。
6. 真机被动观察(用户自己放歌),按 §9.2 的步骤看日志和 `debug/state`,把偏移分布、`disagree` 的比例、暂停 / 跳转 / 换歌词时的
   行为写进 §9.1。
7. 回报。

**已知问题 / 风险**

- 英语难歌在不同播放路径下行首准确率有 ±5–12 个点的波动(整体偏移起点敏感),普通话和英语 B 稳定;要更多歌的模拟才能下结论。
- 跳转边上让出的 2 s 在短歌、跳转频繁时会吃掉一两行(普通话 A 那个脚本因此没凑够 85%);锚点到底晚多少要真机量。
- 服务层的状态机(暂停策略、换歌词重来、会话号、按身份回查以前的记录)只有编译和合成层面的验证,没有端到端测过。
- 方案一记录在「歌词还在被引擎逐步换」时按每一版歌词各记一条,只有最后那版下次用得上(行时间没变的那几版共用一条)。
