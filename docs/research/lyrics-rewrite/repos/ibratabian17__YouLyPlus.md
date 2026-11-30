# ibratabian17/YouLyPlus（YouLy+）研究笔记

> 依据：浅克隆静态阅读，没有运行扩展、构建脚本或任何 provider API。
> 标注：**[码]** = 已在源码中逐行核实；**[推]** = 根据代码结构或注释推断，未实测；**[未]** = 无法确定。
> 行号均指下文 SHA；permalink 前缀 `https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/`。

---

## 1. 基本信息

| 项 | 内容 |
|---|---|
| URL | https://github.com/ibratabian17/YouLyPlus |
| SHA | `2604da2ef3acebdd00d6b33aced85ba2d41865a0` |
| 最近提交 | 2026-11-23 13:04 +0700，"chore: change LICENSE to Apache 2.0"（浅克隆只有这一个提交） |
| 许可证 | Apache-2.0（`LICENSE`）。**这次提交才把许可证改成 Apache-2.0**，之前的许可证从浅克隆看不出来 [未] |
| 技术栈 | 纯 JS（无构建），MV3 浏览器扩展：content script 渲染 + 注入页面脚本取播放器时钟/元数据 + service worker 做抓取、缓存、翻译；WebGL2 背景；kuromoji（日文分词）、onnxruntime-web（阿拉伯语注音模型）、xmldom |
| 规模 | 自有代码约 2.5 万行：`lyricsRenderer.js` 7744 行、`dynamicBkg.js` 2564、`parser.js` 1570、`lyricsManager.js` 1500、`lyrics.css` 1305、`lyricsService.js` 913、`subtitleRetimer.js` 785；另有 kuromoji 等第三方库 |
| 定位 | 替换 YouTube Music / Tidal / Apple Music Web 的歌词面板，逐字歌词，"靠 CSS/WAAPI 动画在老机器上 60FPS"。作者明确说**不追求 1:1 Apple Music**（`readme.md` "Why it's not 1:1"） |

**许可证对 GPL-3.0 移植的含义**

- Apache-2.0 → GPL-3.0 是单向兼容的：可以把代码并入 Lyrimuse，整体按 GPL-3.0 发布。需要保留版权和 LICENSE 文本，有 NOTICE 时保留 NOTICE（本仓库没有 NOTICE 文件 [码]），并在改动过的文件里注明修改。
- 个别文件自称移植自别的项目，来源许可证需要单独确认 [未]：
  - `src/lib/parser.js:4-6`：`parseSyncedLyrics` 注明 "Original Implementation: Gramophone SemanticLyrics.kt"。
  - `src/lib/subtitleRetimer.js:3-4`：注明 "Originally designed for Metrolist-KMP"，`:693` 称 "1:1 implementation of MusicVideoLyricsRetimer"。
  - `dynamicBkg.js` 的 iPad 背景含大量 Apple 风格的魔法常数（网格预设、色彩 grade 系数），像是从 Apple 客户端逆向得到的 [推]。只移植算法、自己重拟参数更稳妥。
- 实际建议：移植时只借算法和结构，参数用 Lyrimuse 自己对 AM 录屏的拟合值；需要逐行搬的部分，在文件头保留 Apache-2.0 版权声明。

---

## 2. 渲染管线

### 2.1 架构 [码]

```
页面注入脚本 songTracker.js（MAIN world）
   │  postMessage: LYPLUS_TIME_UPDATE {currentTime, timestamp=performance.now, isPlaying, playbackRate}
   ▼
content script: lyricsManager.js ──FETCH_LYRICS──► service worker（lyricsService.js 等）
   │ displayLyrics()
   ▼
LyricsPlusRenderer（lyricsRenderer.js）
   ├─ DOM：.lyrics-line > .lyrics-line-container > p.main-vocal-container > span.lyrics-word > span.lyrics-syllable-wrap > span.lyrics-syllable (> span.char)
   │        另有 p.background-vocal-container、.lyrics-translation-container、.lyrics-romanization-container、.lyrics-gap
   ├─ 逐字填色：每个 syllable（或 char）一条 WAAPI mask-position 动画，整行共享一条"扫光轨迹"
   ├─ 抬升 / 状态：CSS class（highlight / finished / pre-highlight）+ CSS transition
   ├─ 长音强调：每个 char 一条 WAAPI transform 动画 + ::after 发光
   └─ 滚动：scrollTo(instant) 一次到位 + 每行一条 additive WAAPI translateY 动画（逐行延迟）
dynamicBkg.js：WebGL2 全屏背景（两套管线："android" / "ipad"）
```

- 歌词窗口只有一种形态（嵌入播放器的歌词面板），**没有悬浮窗对应物**。

### 2.2 帧循环与时钟 [码]

- **时钟锚点**（`src/inject/ytmusic/songTracker.js:95-134`）：注入脚本在 play/playing/seeked/ratechange/pause/waiting/stalled/seeking/ended/timeupdate 事件和 1s 定时器上采样 `player.getCurrentTime()`。只有在状态变、速率变或漂移超过 `DRIFT_THRESHOLD_SEC = 0.010`（10ms）时才发锚点（`:16-18`）；play/seek 后 120ms 再补一次（`SETTLE_SYNC_DELAY_MS`）。Apple Music 版同参（`src/inject/applemusic/songTracker.js:19-20`）。
- **外推**：`_getEffectivePlayerTimeSec()` = `anchorMedia + (performance.now − anchorPerf)/1000 × rate`（`lyricsRenderer.js:3150-3171`）。
- **歌词时间**：`(t − offsetLatency)×1000 − userOffsetMs`（`:3173-3175`）。其中 `offsetLatency` 来自 `AudioContext.outputLatency`（`lyricsManager.js:1247`），即补偿音频输出延迟。
- **没有逐帧循环**。`_computeNextBoundaryMs` 算出下一个会变的时刻（`:3188-3276`）：行首/行尾 − 滚动提前量、行尾 +1000ms、未来 3 行内第一行的每个音节起止 −100ms、当前活动行的每个音节起止。`_scheduleNextSync` 用 setTimeout 等到那一刻，等待 ≤16ms 时改用 rAF，最长 1000ms（`:3278-3311`）。这个思路和 Lyrimuse 的 `nextChangeMs` 一样。
- **动画执行**：填色和强调都是暂停状态的 WAAPI 动画。每次同步把 `animation.currentTime` 设到 `相对时间` 再 `play()`，之后由合成器插值。偏差超过阈值才重设：填色 16ms（`:5625`），强调 50ms（`:5984`）。
- **单调保护**：时间倒退不足 80ms 时按上一帧处理，超过 80ms 才视为回跳（`:3622-3625`）；实际时间和预测时间差超过 1000ms 视为跳转，强制滚动（`:3426-3429`）。
- **逐字提前**：`_WORD_OFFSET_MS = -100`（`:22`），逐字模式下音节状态按 `now + 100ms` 判定（`:6015-6018`），也就是**所有音节提前 100ms 点亮**。

### 2.3 排版与分词（含 CJK）[码]

- **字形切分**：`Intl.Segmenter`（`:19`）。句末标点 `!?.,;:~…‥。、！？` 并入前一个字形（`:16`、`:49-66`）。
- **CJK 拆字并分配时间**（`_splitNeedSplitSyllable`，`:579-623`）：
  - 条件：音节文本只含汉字、平假名、片假名、长音符、标点和空白（`_NEED_SPLIT_ONLY_RE`，`:13`）。**韩文不拆**（不在正则里）。
  - 做法：按 `Intl.Segmenter` 切成单字，用 canvas `measureText`（固定 `400 16px sans-serif`）量每个字的宽度，**按宽度比例**把音节时长分给每个字，首尾时间对齐原音节。
  - 结果：只有词级时间的中日文源，也能得到逐字填色和逐字抬升。
- **阿拉伯语连写**：相邻音节分别以阿拉伯字母或组合符结尾、开头时，合并成一个渲染单元，避免连写字形被切断（`_mergeJoiningSyllables`，`:84-126`）；填色时再用 `_segments` 按子段宽度推进。
- **分词**：以"音节末尾是空白、`isLineEnding`、或主唱与背景人声切换"为词边界（`:1321-1338`）。
  - 词长 ≥16 字符或含 CJK 的词允许断行（`allow-break`，`:1122-1123`）。
  - 长度 ≥12 的词遇到 `-` 结尾的音节再切一刀（`:1388`）。
- **BiDi**：行内同时有 RTL 和 LTR 时，按词包 `bidi-rtl` / `bidi-ltr` 容器（`:1290-1305`）。填色方向按音节自己的文字判断（`_resolveWipeRtl`，`:4350-4354`）。
- **折行**：交给浏览器原生排版。填色前用 `offsetTop` / `offsetLeft` 把一行切成若干"视觉行"，每个视觉行单独算扫光轨迹（`:5347-5432`）。

### 2.4 逐效果实现

#### 逐字填色（mask 扫光）[码]

- **渐变**（`_generateFadeGradient`，`:4356-4378`）：
  - 每个 syllable 或 char 的 `mask-image` 是 `linear-gradient(to right, 不透明 l%, rgb(0 0 0 / 0.35) r%)`；暗部 α 由 `--lyplus-mask-dim-alpha: 0.35` 控制（`lyrics.css:32`）。
  - 渐变图宽 = `(2 + fade/宽) × 元素宽`，靠移动 `mask-position` 扫过。
- **软边宽**：`--lyplus-sweep-gradient-width: 0.88em`（`lyrics.css:33`），即**固定 0.88em 的软边**，和词宽无关。对比 Lyrimuse 窗口：每侧 8% 词宽。
- **整行共享轨迹**（`_buildRowSweepTimeline`，`:4475-4591`）：
  - 每个视觉行生成一条一维轨迹 `(归一化时间, 行内 x)`，分段线性：词起点跳到词左缘，词内匀速推进到"右缘 + lead"；
  - 下一个词提前开始时，在切点截断（`:4540-4551`）；
  - 每个元素的 mask 关键帧都是这条轨迹的投影（`_buildTargetMaskFrames`，`:4676-4767`），所以扫光跨词连续，软边可以同时盖住相邻两个词。
- **lead（软边领先量）**（`_computeSweepLead`，`:4447-4470`）：
  - 行末词：整条软边 0.88em；
  - 词内子音节：音节 ≤2 字时 0.25×，否则 0.12×；
  - 整词：词 ≤2 字时 0.5×，否则 0.25×；
  - 中日文单字：0（有更宽的注音行时除外）。
- **CJK 行末拖尾**：行末是中日文字时，填色额外延长到 `词末 + 500ms`，并把软边推出行尾（`:4561-4573`、`:5428-5431`）。
- **可选弹簧滤波**（`_applySpringToRowTimeline`，`:4597-4670`）：把分段线性轨迹喂给二阶弹簧（默认 ζ=1、response 0.18s，4ms 子步积分），让扫光在音节交界处有惯性。
  - 默认主题关闭（`--lyplus-spring-sweep` 未设）；
  - `themes/ios-parity.css:13-15` 打开：`zeta 1`、`response 0.18`。
- **一行一个动画器**（`_getOrCreateLineMaskAnimator`，`:5158-5738`）：
  - 整行所有元素的动画时长都是 `行尾 − 行首`，`fill: both`；
  - `sync` / `pause` / `setCurrentTime` 统一驱动；`_maskStaticWindow` 记下每条动画真正在动的时间窗，窗外不重设 `currentTime`（`:4385-4397`）。
- **提前结束补满**：行在填满前失活时，`fillToEnd(250ms)` 把剩余部分用 250ms 快速填满（`:5684-5720`、`:6203`）。
- **另一种模式**：`use-background-wipe` 用 `background-clip: text` 渐变代替 mask（`:4685-4697`），用于背景人声和兼容场景。

#### 字符抬升 [码]

- **CSS 实现**：`.lyrics-word:not(.growable) .lyrics-syllable.highlight { transform: translateY(var(--lyplus-lyrics-elevation)) }`（`lyrics.css:438-441`）。
  - 幅度 `--lyplus-lyrics-elevation: -0.05em`（`:40`）；
  - 过渡 `transform 1300ms linear(0, 0.012, 0.044, …, 0.988, 1)`（`:41-42`）：41 个采样点，约 0.33s 到一半、0.78s 到 90%。
- **粒度**：一个 syllable。中日文因为拆了字，所以是逐字抬。
- **失活**：行失活后 class 被清掉，按同一条曲线**落回 0**。这和 Lyrimuse 不同：Lyrimuse 唱过的行停在浮起的位置。

#### 长音强调（放大 / 辉光 / 额外上浮 / 横向散开）[码]

- **触发**（`:1365-1372`）：同时满足以下条件。
  - 不是背景人声；没开轻量模式；不是 RTL；不是纯中日文；
  - 字形数 1–7（**没有下限 2**）；
  - 词时长 ≥1000ms。
- **参数**（`_getEmphasisParams`，`:5746-5755`），d 为词时长（秒），n 为字形数：
  - `delay = min(d/n × 0.4, 0.4)`：第 i 个字晚 `(i+1)×delay` 起动；
  - `hold = 2d/n`；`response = min(3, d)`；
  - `emphasis = clamp(d−1, 0, 1)`：1s 时为 0，2s 时满；
  - `glow = 0.45 × clamp((d−1)/0.5, 0, 1)`：1.5s 起满；
  - `spanDuration = hold + 2×response`。
- **曲线**（`_getEmphasisFrames`，`:5757-5789`）：
  - 用临界阻尼弹簧进度 `1 − (1+φ)e^{−φ}`（`φ = 2πt/response`，`:5740-5744`）；
  - 包络 = `rise(t) × (1 − rise(t − hold))`，采 61 帧；
  - 放大 `1 + 0.1·emphasis·包络`（**峰值 1.10**）；
  - 额外上浮 `−0.035em·emphasis·包络`，叠在 −0.05em 基础抬升上；
  - 横向散开 `side × 0.05em × emphasis × 包络`，side ∈ [−1, 1] 表示字在词中的位置，即**两侧的字往外扩**；
  - 字的变换原点在 `50% 80%`（`lyrics.css:532`）。
- **辉光**（`lyrics.css:1262-1296`）：
  - `::after` 复制字形，`text-shadow: 0 0 0.2em rgb(255 255 255 / glow)`；
  - 只动画 opacity：`char-glow` 关键帧 0%→0，15%→0.8，30%→1，60%→0.3，100%→0；
  - 时长和延迟与该字的强调动画一致。
- **落下**：行失活时强调没跑完的话，`_startEmphasisFall` 用 smoothstep 在 ≤500ms 内把字落回（`:5912-5942`）。

#### 换行滚动（弹簧 + 逐行错开）[码]

- **何时滚**（`_updateLyricsHighlight`，`:3612-4126`）：
  - 用预测时间 `now + scrollLookAhead` 判定活动行，**比行首提前约 0.5s 激活并滚动**；
  - 逐字模式下提前量自适应（`:3796-3807`）：取本行尾到下一行首的间隔，夹到 [200, 750]ms，再线性映射到提前量 480–750ms；逐行模式固定 500ms。
- **时长**：`scrollDuration = clamp(round(提前量 × 0.65), 350, 500)`（`:3810`），进入 `_animateScroll` 后再夹到 ≤450ms（`:6374`）。
- **弹簧缓动**（`_getSpringEasing`，`:186-223`）：生成 CSS `linear()` 缓动。
  - 前段 0→峰值，形状用 `cubic-bezier(0.41, 0, 0.12, 0.99)`，峰值是 ζ 对应的超调量（ωd = π/峰时，即峰时 = 滚动时长）；
  - 后段用余弦从峰值回到 1，时长 = `滚动时长 × settleRatio 1.5`；
  - 所以总时长约 0.9–1.1s。
- **ζ**（`_resolveSpringConfig`，`:6264-6283`；`lyrics.css:44-51`）：
  - 默认 0.78；开启 dynamic 时按"到下一句的间隔"在 `zetaTight 0.85`（间隔 0）和 `zetaWide 0.73`（间隔 ≥2.5s）之间插值（`:6380-6385`），最后夹到 [0.3, 0.97] 并按 0.02 取整；
  - 由此算出的超调：ζ=0.85 约 0.6%，0.78 约 2%，0.73 约 3.5% [推，按公式算]。
- **执行**（`_animateScroll`，`:6323-6620`）：
  1. 先 `scrollTo({behavior:'instant'})` 一次到终点；
  2. 再给视口附近每行一条 WAAPI 动画：`translateY(delta) → 0`，`composite: 'add'`，`fill: 'backwards'`（`:6474-6489`）。
  - **和 Lyrimuse 窗口"先一次落位、再逐行垫回去"是同一思路**。
- **错开**：`delayIncrement = 时长 × 0.1`，约 35–45ms/行（relax 模式 0.05）。
  - 向下滚时，活动行之后的行按计数递增延迟，活动行及之前的行为 0（`:6597-6609`）；
  - 向上滚时反过来（`:6610-6619`）；
  - 按**行数**错开，不按距离。
- **远跳**：`|delta| > 2 × 视口高`（`_NATIVE_SCROLL_DISTANCE_RATIO`，`:23`）时，用原生 smooth scroll；点击跳转时改成 380ms FLIP，错开上限 6 行（`:6491-6559`）。
- **合并**：上一段滚动 400ms 内又有新滚动时，先排队（`BASE_DURATION = 400`，`:6577-6591`）。

#### 景深（透明度 / 模糊 / 缩放）[码]

- **透明度**：行级 opacity 非活动 0.8、活动 1（`lyrics.css:102`、`:147`）；未唱文字色 `#ffffff55`（α≈0.33，`:31`）。**没有按距离递减的透明度表**。
- **模糊**：只有两档（`lyrics.css:175-184`）。
  - 一般非活动行：`blur(0.07em)`；
  - 紧邻的前一行、后一行和 `lyrics-activest`：`blur(0.035em)`；
  - iOS parity 主题改为 0.09 / 0.045em（`themes/ios-parity.css:10-11`）；
  - 用户手动滚动时（`.not-focused`）不模糊。
- **缩放**：非活动行的 `.lyrics-line-container` 为 `scale3d(0.93, 0.93, 0.95)`，活动行为 1.001，`transition 0.5s ease`；变换原点：左对齐行在左边，右侧演唱者在右边（`lyrics.css:255-271`）。
- **失活延迟**：最后一个音节唱完后约 1s 无活动才失活（`:3761`）。作者在 readme 里说这是有意和 AM 不同。

#### 背景（WebGL2）[码]

**"android"（默认，`dynamicBkg.js:1`）**

- **画面**：三个实例化的旋转封面方块，画进 128px 渲染目标（轻量模式 64px，`:300-301`）。
  - 尺度 1.4 / 1.26 / 1.26，基准位置 (0, 0) / (0.75, −0.75) / (−0.75, 0.75)（`:39-50`）；
  - 初始角 0.3 / −2.1 / 2.4 rad；角速度 `[−0.10, 0.10, 0.25] × 0.8` rad/s，周期约 78 / 78 / 31s（`:379-386`）；
  - 绕圈速度 0.09 / 0.006 / 0.01 圈每秒，第 1 层位于原点所以不绕（`:387-394`）。
- **后期**：可分离高斯模糊，σ = 0.08 UV，核取 3σ（`:303-304`、`:728-753`）。合成顺序为（`:93-113`、`:135-147`）：
  1. 饱和 2.5；
  2. 混黑 0.5；
  3. 混白 13/255；
  4. 亮度、对比度；
  5. 可选色相旋转；
  6. 交错梯度噪声抖动。
- **换歌过渡**：新旧两张封面纹理双绘，`transitionProgress` 每帧加 0.03，40fps 下约 0.8s（`:327-328`、`:1448-1455`、`:1547-1550`）。
- **音频联动**：接 AnalyserNode，FFT 2048，8 个倍频带（`:407-455`）。低频提高旋转角和对比度（×(1 + 0.076·p)），高频提高饱和度（+0.166·p）和绕圈速度。

**"ipad"（`_meshPipeline`，`:1647-2564`）**

- **三层模型**：缩放 1.4 / 0.7 / 0.7，旋转周期 120 / 70 / 90s，第 3 层挂在第 1 层上公转（`MESH_MODELS`，`:1857-1860`）。
  - **结构和 Lyrimuse 记录的 AM 做法相同**，但周期正好是 Lyrimuse 的一半（240 / 140 / 180s）[码；原因未知]。
- **每层压暗**：每个实例多混 0.0075 的黑（`:1657`）。
- **模糊**：模糊半径目标为横屏 200 / 竖屏 160（"exciting" 时 120 / 85），每秒最多变 60 点，在 1/4 分辨率上做（`:1653-1661`、`:1924-1932`、`:2469-2542`）。
- **饱和度**：目标横屏 2.9 / 竖屏 2.4（"exciting" 时 2.4 / 2.0）。
- **"pinch" 网格扭曲**（`:2213-2271`、`:2021-2035`）：5 组 9×9（竖屏 6×6）控制点 from/to 预设，细分两次；用 `sin(t/3.5)` 在 from 和 to 之间往复；挤压进度用 0.4s ease-in-out。
- **色彩 grade**（`MESH_PINCH_FS`，`:2049-2073`）：
  - 两个色相窗：红 0°±56°、蓝 241°±57°；
  - 窗内按 0.336 / 0.312 压亮度，按 0.473 / 0.397 和 `(1 − 0.828s)` 压饱和；
  - **作用和 Lyrimuse `AMBackdrop` 的 CIColorCube"压红、蓝主导的高饱和色"完全对应**。
- **其他**：白色 scrim 0.1，抖动 1/255，换歌交叉淡入 1.0s，用 `cubic-bezier(.42, 0, .58, 1)`（`:1660`、`:2506`）；减弱动态效果时时间流速 ×0.1（`:2453`）；30fps。

#### 间奏点 [码]

- **插入**（`:2632-2765`）：前奏 ≥7s 或两行间隔 ≥7s 时插入 `.lyrics-gap` 行。
  - 间隔从上一行尾 +0.31s 开始，到下一行首 −0.5s 结束；
  - 3 个点，每点占间隔的 1/3：前 30% 空等，后 70% 点亮。
- **样式**（`lyrics.css:541-642`）：
  - 点径 0.4em，点距 0.1em；
  - 点亮是 `::after` 的 opacity 动画（只动合成层）；
  - 整组呼吸：`scale 1.1 ↔ 0.9`，4s，ease，往复；
  - 收起：0.8s，`scale 1 → 1.2（35%）→ 0`；
  - 间隔行高度从 0 展开到 `1em + 0.8em`，展开、收起都走 FLIP 位移补偿（`_planGapChanges`，`:3561` 起）。

#### 对唱、背景人声、译文、罗马音 [码]

- **对唱分侧**（`:2560-2630`）：
  - agent 类型为 group 的行放左侧；person 换人时左右交替；第一个人是 "other" 类型时从右侧起；
  - 超过 85% 的行在右侧时整体翻转；左右都有、且左侧比例 ≤90% 才进入双侧模式；
  - 双侧模式下对侧留 **20% padding**，右侧行 `text-align: end`（`lyrics.css:205-223`）。
- **背景人声**（`lyrics.css:273-322`）：字号 0.6em。
  - **只在活动行显示**：非活动时 `max-height: 0; opacity: 0; translateY(∓1.4em) scale(0.9)`，激活时展开到 1，时长跟随滚动时长；
  - 布局高度变化用 FLIP 补偿（`_animateBgVocalReflow`，`:4167`）；
  - 背景人声早于主唱开唱、且开启 `bkgOverlap` 时，放在主唱上方（`onTop`，`:1262-1268`）。
- **译文、罗马音**：
  - 字号 0.6em，罗马音 opacity 0.8，译文 0.5，上边距 0.2em（`lyrics.css:1010-1027`）；
  - 有逐音节罗马音时，每个音节自带时间轴，跟着填色（`_renderTranslationContainer`，`:1825` 起）；
  - `hidePhoneticDup` 隐藏与原文相同的注音（`:1915`）；
  - 可以把罗马音设为大字、原文设为小字（`largerTextMode`，`:658-673`）。

#### 对齐、交互、性能 [码]

- **对齐**：默认左对齐，起点按书写方向；滚动锚在视口 25%（`--lyrics-scroll-padding-top`，`lyrics.css:81`），Apple Music Web 全屏为 36%（`src/modules/applemusic/style.css:2`、`:187`）。
- **交互**：
  - 点击行：跳到 `行首 + 用户偏移 − 50ms`（`:893-899`）；
  - 滚轮、触摸（位移 >10px）或键盘：进入 user-scrolling，停止跟随、去掉模糊，5s 后恢复（`:852-870`）；
  - 悬停：圆角 0.6em，`#ffffff21` 底色；
  - 偏移按 10ms 步进，按歌持久化（`:2860-2870`）。
- **性能**：
  - 行用 `content-visibility: auto`、`contain-intrinsic-size: auto 3.5em`（`lyrics.css:109-110`）；屏外行隐藏并停掉动画；
  - 每次更新先集中读布局（"PHASE 1"），再集中写（"PHASE 2 & 3"）（`:3930-4126`）；
  - 文字宽度缓存，超过 6000 条清空；
  - 轻量模式：不做强调，用原生 smooth scroll，背景 64px 且静止；
  - 背景空闲时降到 20fps；页面不可见时停止。

---

## 3. 歌词解析与处理

### 3.1 支持格式 [码]

| 格式 | 入口 | 要点 |
|---|---|---|
| Apple TTML | `parseAppleTTML`（`src/lib/parser.js:398-1405`） | xmldom 解析，命名空间无关；`itunes:timing` 指定 Word/Line/None；读 agents（type、name、alias）、songwriters、`translations`（type=subtitle 为译文，replacement 为替换字形）、`transliterations`（可逐字带时间）、`song-part`、`leadingSilence`、`lyricOffset`；`x-bg` 拆成背景人声；`parenthesis="keep"` |
| LRC / 增强 LRC | `parseSyncedLyrics`（`parser.js:11-207`） | `[mm:ss.xx]`、压缩多时间戳、`<mm:ss.xx>` 逐字、`v1:` / `bg:` 演唱者标签、`[offset:]` |
| KPoe / Lyrics+ JSON v1→v2 | `v1Tov2` / `normalizeV2`（`parser.js:1412-1548`）、`DataParser.parseKPoeFormat`（`dataParser.js:97-174`） | v1 是扁平音节加 `isLineEnding`，v2 是行加 syllabus |
| Unison | `parseUnisonFormat`（`dataParser.js:342-448`） | `format` 取 ttml / lrc / plain；`syncType` 取 richsync（逐字）/ linesync（逐行）/ plain |
| LRCLIB | `parseLRCLibFormat`（`dataParser.js:176-225`） | 只取 `syncedLyrics`，逐行 |
| YouTube Music 自带 | `parseYTMusicFormat`（`dataParser.js:450-587`） | `timedLyricsData` 带 `cueRange`（逐行），或纯文本 |
| YouTube 字幕 json3 | `parseYouTubeSubtitles`（`dataParser.js:227-340`） | seg 的 `tOffsetMs` 转逐词时间 |

### 3.2 内部数据模型 [码]

```
lyrics = {
  type: 'Word' | 'Line' | 'None',
  data: Line[],
  metadata: { source, provider, title, artist, album, duration, isrc?, songWriters[], agents{id→{type,typeCode,name,names,alias,artistId}},
              songParts[{name,agent,time,duration}], language, translations{lang→{lineKey→entry}}, transliterations{…},
              scriptsByLang, isTranslationAutomaticallyCreated, isPronunciationAutomaticallyCreated, leadingSilence, lyricOffset, sourceUrl, curator… },
  provider, ignoreSponsorblock, byVideoId
}
Line = { text, startTime(秒), endTime(秒), duration(秒), lineId,
         syllabus: Syllable[], element:{key, singer('v1'…), songPartIndex},
         romanizedText, translation{lang,text,syllabus?,backgroundText?}, translations{lang→…}, transliteration, transliterations{lang→…},
         scripts{lang→替换字形}, mainText, backgroundText, words, backgroundWords, validationWarnings[] }
Syllable = { text, time(毫秒), duration(毫秒), isBackground, agent, singer, wordIndex, isWhitespace, romanizedText, htmlText, keepParenthesis }
```

- **行时间以秒为单位，音节时间以毫秒为单位**（`dataParser.js:105-112`）。
- 罗马音是音节上的字段，不是单独的轨道。

### 3.3 时间轴修正与归一化 [码]

- **TTML**（`parser.js:682-712`、`:901-916`、`:1310-1318`）：
  - `begin == end` 时 end 加 1ms；
  - `<p>` 缺 begin 或 end 时，取首末带时间的词补上；
  - 词超出行范围、或时长 ≤9ms：**只记 validationWarnings，不修正**；
  - `lyricOffset` 加到所有时间上。
- **LRC**：
  - `[offset:]` 直接从时间戳里减掉（`parser.js:28-41`）；
  - 行长 = 下一行起点 − 本行起点，最后一行 5000ms；
  - 首个逐字时间为 0 时用行首；末字时长补到行尾；
  - 增强 LRC 里没有逐字时间的行，整行算一个词（`:172-178`）。
- **LRCLIB**：最后一行 +5s，过滤 `♪` 和空行。
- **YTM**：`end ≤ start` 时，取下一行起点，没有下一行就 +4s。
- **YouTube 字幕**：seg 缺 offset 时按 +200ms 递推；事件缺时长时取下一事件起点，没有就 3000ms。
- **渲染期修正**：CJK 按字宽分时间（§2.3）、阿拉伯语合并、逐字 −100ms 提前、插入间奏行。
- **MV 时间轴对齐**（`src/lib/subtitleRetimer.js`）：歌词的时间轴来自录音室版，而 MV 有前奏、插段时，用 YouTube 字幕做词级全局对齐，再按块平移：
  1. 两边分词：小写，去缩写尾 `'t/'s/'re…` 和标点；长度 ≥5、以 `in` 结尾的词补成 `ing`；俚语归一（gonna→going 等 30 条，`:33-61`）；字幕里去掉 `[Music]` 这类噪声标签（`:21`、`:27-31`）；
  2. Needleman–Wunsch 全局对齐（`align`，`:359-428`）：匹配 +2、失配 −1、歌词侧空位 −1、字幕侧空位在首尾 0 分、内部 −1；词相等的判定为 Levenshtein 相似度 ≥0.75，**CJK 互相包含或相似度 ≥0.5 也算**（`wordsMatch`，`:129-137`）；
  3. 分块（`detectBlocks`，`:433-513`）：每对匹配算 `delta = 视频时间 − 音频时间`；局部（±3）中位数和全局中位数都偏离 4s 以上的视为离群；平滑后与上一块中位数差 >3s 时开新块；新块要有 ≥6 个匹配或 ≥2 个"行首对行首"锚点，还要满足时间上合理，否则并回上一块；
  4. 每块取锚点中位数（锚点不足 2 个时取全体中位数）作为平移量；按块中点决定每行属于哪块（`applyOffsets`，`:530-588`）；
  5. 最多试 8 条字幕轨，取 `匹配数 / 歌词词数` 最高、且 ≥0.25 的；遇到 ≥0.85 就停（`:724-767`）。
- **行尾延长**（`retimeLyrics`，`:594-689`，本仓库没有调用 [码]）：把彼此重叠的行聚成簇；簇尾到下一行之间有间隔时，行尾延长 `min(1300ms, 间隔)`。
- **SponsorBlock**：MV 里被跳过的片段，把后续歌词前移（`src/lib/sponsorblock.js:15` 起）。

### 3.4 歌词来源、选择、合并 [码]

**来源**

| provider | 实现 | 匹配方式 |
|---|---|---|
| `kpoe`（Lyrics+，作者自建后端，3 台服务器轮询，`constants.js:19-24`） | `KPoeService`（`services/kpoeService.js`） | `GET /v2/lyrics/get?title&artist&album&duration&isrc&source=apple,lyricsplus,qq`，**匹配在服务器端**；404 且带 ISRC 时去掉 ISRC 重试；MV 去掉 "(Official Video)" 后、duration=0 再试；上次成功的服务器排第一 |
| `lrcred`（lrc.red，AM 逐字 TTML 库） | `LrcredService`（`services/lrcredService.js`） | `?q=title artist` 搜索，**客户端打分选一条**（见下），再取 TTML |
| `unison`（better-lyrics 社区库） | `UnisonService`（`services/unisonService.js:10-34`） | 先按 YouTube videoId 精确查，再按 song / artist / album / duration 查 |
| `lrclib` | `LRCLibService`（`services/lrclibService.js:27-54`） | `/api/get?artist_name&track_name&album_name&duration`，服务器端精确匹配 |
| 平台自带 | AM：MusicKit 取 `syllable-lyrics`，`extend=ttmlLocalizations`，带 `l[lyrics]` 和 `l[script]`（`inject/applemusic/songTracker.js:287-310`）；YTM：innertube `next` → `browse MPLYt…`，web + android 两端（`inject/ytmusic/songTracker.js:584-644`） | 平台已经给出 |
| `subtitles` | YouTube 字幕，最多 8 轨（`services/youtubeService.js:8-86`） | 按 videoId |
| `local` | 用户上传的本地歌词（IndexedDB） | 标题、歌手全等，时长差 <2s（`lyricsService.js:271-300`） |

**lrc.red 客户端匹配**（`findBestMatch`，`lrcredService.js:110-279`）

- **ISRC 完全相等**：直接选中。
- **硬过滤**：时长差 >2s 的直接丢。
- **打分**：

| 项 | 分值 |
|---|---|
| 标题 | 全名完全相等 +50；去掉 feat / prod / remaster / official video 等后相等 +35；包含关系 +15；不同 −40 |
| 歌手 | 相等 +30；包含 +15；拆成多位歌手后有交集 +10；完全不同 −50 |
| 专辑 | 相等 +35；包含 +20；目标不是 single 而候选是 −15；两边都是 single +10 |
| 时长 | 差 0s +25；≤1s +20；≤2s +15 |
| 时间类型 | word +15；line +8；没有时间 −10 |
| 版本修饰词（slowed、remix、live、acoustic、sped up、nightcore… 共 25 个） | 候选有而目标没有的，每个 −30 |

- 最高分 >0 才采用。**没有任何跨语言名字处理**（不做繁简转换、不查别名）。

**选择**（`lyricsService.js`）

1. **平台自带优先**（`:100-149`）：AM 页面上拿到了 TTML 就直接用。只有开了 `appleMusicTTMLBypass` 且 AM 不是逐字时，才去外部找；外部是逐字就用外部的；都是逐行时比较 `scoreLyrics`，外部严格更高才用外部（`:204-241`）。
2. **其余 provider 并发请求**（`fetchNewLyrics`，`:302-391`）：默认顺序 `kpoe, lrcred, unison, lrclib`（`settings.js:17`），用户可以重排；MV 可设 Unison 优先（`:576-582`）。
3. **提前收束**（`raceWithEarlyExit`，`:393-491`）：
   - 最好的候选 ≥3150 分，且排在它前面的逐字 provider 都已返回 → 立即用；
   - ≥3000 分 → 再等 2s 宽限；
   - ≥2000 分，且没有逐字 provider 在途、排在它前面的也都已返回 → 立即用；
   - 全部返回 → 取最高分。
4. **质量分**（`scoreLyrics`，`:493-554`）：
   - 基础分：逐字 3000、逐行 2000、无时间 1000；
   - 加分：有 agents `100 + 10×min(agent 数, 5)`，或行上有 singer +60；有 songParts +80，或行上有 part +40；背景人声 +40；注音 +30；译文 +20；词曲作者 +10。
   - **完全不看元数据匹配度和时长**，那些交给各 provider 自己（服务器端或 lrc.red 打分）判断。
5. **YTM 自带兜底**：YTM 自带歌词比外部冠军分高（或外部为空）时用自带（`:338-345`）；都没有时用字幕（`:347-357`）。
6. **用户切源**：每个 provider 的结果按歌缓存在内存（每首歌最多 30 条），UI 上可以手动切换（`getProviderLyrics`，`:719-778`）。

**合并**

- **跨 provider 不做任何合并** [码]：只选一个 provider 的完整结果。
- 译文和罗马音只在同一份歌词内部配对：先用 TTML 内嵌的，没有再走机器翻译或本地注音。
- Lyrics+ 后端是否在服务器端合并 Apple、QQ 等源，看不到 [未]。

### 3.5 元数据匹配（含跨语言）

- **MV 标题清洗**：只做两种字面替换，去掉 "(Official Video)" 和 "(Official Music Video)"（`kpoeService.js:21-25` 等）。另外 `isVideo = 没有专辑`（`songTracker.js:323`、`:762`）。
- **YTM 元数据**：标题、歌手取 innertube `player` 的 `videoDetails`，同时请求 WEB_REMIX 和 WEB 两个客户端；专辑从视频描述里 `标题 · 歌手` 的下一行解析（`songTracker.js:330-412`）；词曲作者取 `MPTC` 浏览页。
- **跨语言**：客户端**没有**任何跨语言处理，包括歌手别名、繁简互转、按 ISRC 换名 [码]。服务器端（Lyrics+、Unison、LRCLIB）怎么做看不到 [未]。
- **译文语言匹配**（`findFallbackLanguage`，`parser.js:228-281`）：依次试完全相等、忽略大小写、同主语言且同文字（zh-Hant 对 zh-Hant）、同主语言且文字不冲突。**繁简只用于挑选译文语言，从不转换文字**。

### 3.6 缓存与存储 [码]

- **键**：`标题 - 歌手 - 专辑 - 时长`（`lyricsService.js:58-61`）。
- **内存**：`state.lyricsCache`；另有每首歌的 provider 结果 Map，最多 30 首（`:22-37`）。
- **IndexedDB**：
  - `LyricsCacheDB` 存整份 lyrics JSON，带 `timestamp` 和 `version`；有效期 aggressive 24h、moderate 12h、none 不缓存（`constants.js:14-17`）；
  - `TranslationsDB` 的键为 `键 - translate|romanize - 目标语言 - 目标文字`，并且必须和原歌词的 `version` 一致才算命中（`translationService.js:22-25`、`:74-99`）；
  - `LocalLyricsDB` 存用户上传的歌词；
  - `LyricsOffsetDB` 存每首歌的偏移，键依次回退：全键 → 标题-歌手-时长 → 标题-歌手-专辑 → 标题-歌手（`lyricsService.js:835-866`）。

### 3.7 译文与罗马音来源 [码]

- **译文**（`translationService.js:129-215`）：先按目标语言找 TTML 内嵌译文（含背景人声的译文）。没有就走机器翻译，默认 Google，可选 DeepL（有 key 或 keyless）、Gemini、OpenRouter；所选服务失败时回落到 Google。
- **罗马音**（`:224-306`）：
  - 目标是拉丁字母且 TTML 内嵌了注音：直接用。逐音节对齐（`alignTransliterationSyllabus`，`dataParser.js:8-95`）按以下顺序：
    1. 音节数相等，按序号对；
    2. 前景、背景分别数量相等，分别按序号对；
    3. 按时间重叠最大的音节归属。
  - 否则依次试：所选 provider → 本地 → Google。本地注音按文字分派（`offlineRomanizer.js`）：日文用 kuromoji，汉语用拼音表，另有韩、西里尔、阿拉伯（含 ONNX 加注元音模型）、希伯来、天城、泰、希腊；能看歌曲级语言上下文，避免把日文汉字读成拼音。
  - 目标是非拉丁文字（转写成谚文等）：只能用 Gemini 或 OpenRouter。

---

## 4. 与 Apple Music 原生的接近程度

**证据**：iPad 背景的三层结构和红 / 蓝色相压制、AM Web 全屏滚动锚 36%、ios-parity 主题、注释里多处 "Apple Music"。readme 自述"在模仿 AM，但故意不 1:1"。

**与 Lyrimuse 基准的对照**

| 项 | Lyrimuse 基准（AM 拟合） | YouLy+ | 判断 |
|---|---|---|---|
| 抬升 | 弹簧 ω=3.65、ζ=0.9，0.06em；约 0.44s 到一半、0.93s 到九成 | `linear()` 1300ms，0.05em；约 0.33s 到一半、0.78s 到九成 | 接近，略快、略小 |
| 抬升静止态 | 唱过的行保持浮起 | 失活后落回 | 不同 |
| 长音强调 | 2–7 字母，≥1s；放大峰值 `min(7%, 2% + 1.1%/s)`；辉光 0.55；额外上浮 `sin`；逐字形步长 `词长 × min(12.5%, 50%/(n−1))` | 1–7 字形，≥1s；放大 1.10；辉光 0.45；额外上浮 0.035em；**横向散开** ±0.05em；逐字延迟 `min(d/n×0.4, 0.4s)` | 机制同类，**幅度更大**（10% 对 ≤7%） |
| 换句滚动 | 逐行弹簧 response 0.62、ζ 0.84；50ms / 3em，上限 400ms | `linear()` 近似弹簧：峰时 0.35–0.45s，收尾 ×1.5；ζ 0.73–0.85 动态；按行计 35–45ms / 行，不设上限 | 接近；YouLy 更快、更弹，并且**提前约 0.5s 起滚** |
| 景深 | 透明度表（下方 0.56→0.34，上方 0.36→0.22）；模糊 `(0.023 或 0.036 + 0.019·\|d\|) em` | 两档模糊 0.035 / 0.07em（ios-parity 0.045 / 0.09）；透明度只有 0.8 和 1，未唱色 α 0.33；非活动行缩放 0.93 | 模糊量级相近；**没有逐距离递减**；缩放是 AM 没有的 [推] |
| 填色 | 软边每侧 8% 词宽 | 固定 0.88em 软边，跨词连续，可选弹簧 | 软边更宽、更柔 [推：AM 观感更接近宽软边，未对照录屏] |
| 背景 | 三份 1.4 / 0.7 / 0.7，240 / 140 / 180s，σ 120pt，压红蓝 | iPad 模式结构相同；周期 120 / 70 / 90s；模糊半径 200 / 160；grade 压红蓝；外加网格挤压扭曲 | iPad 模式**非常接近**，周期差一倍需复核 |
| 背景人声 | 0.61×，opacity 0.6，不抬升 | 0.6em；**只在活动行展开**（AM 行为） | YouLy 更像 AM [推] |
| 滚动锚 | 37% | AM 全屏 36%，其他 25% | 接近 |

**评分：4 / 5**

- 加分：滚动和填色的实现思路与 AM 一致（一次落位加逐行 additive 弹簧；软边 mask；逐字长音强调加辉光；背景人声只在活动行展开）；iPad 背景几乎复刻了 AM 的结构和色彩处理。
- 扣分：作者主动偏离 AM，包括抬升会落回、非活动行缩到 0.93、1s 失活、强调幅度偏大、没有逐距离透明度表，以及默认的 "android" 背景。

---

## 5. 与 Lyrimuse 现有管线的对比

### 5.1 渲染

| 环节 | Lyrimuse（窗口 / 悬浮窗） | YouLy+ | 可借鉴点 |
|---|---|---|---|
| 驱动 | 下一变化时刻 Timer；动画一次装进 Core Animation | 同样按下一边界调度（setTimeout / rAF ≤1s），动画交给 WAAPI | 思路一致，可互相印证 |
| 时钟 | 进度锚点外推，250ms 偏差才重装 | 锚点外推，10ms 漂移就发新锚，16ms 偏差重设动画；**减 `AudioContext.outputLatency`** | Metal 渲染器每帧读时钟时，可以加输出延迟补偿（AVAudio 或系统播放器的输出延迟）[推] |
| 填色 | 窗口：token 渐变，8% 词宽软边；悬浮窗：整行硬边 | 整行共享轨迹的跨词连续软边（0.88em）+ lead + 可选弹簧 + CJK 末字拖尾 | Metal 着色器里可以直接实现"行内 x(t) 一维轨迹 + 固定 em 软边"；悬浮窗和窗口可以共用 |
| CJK | 按源给的 token | 只有词级时间时，按字宽分配到逐字 | 聚合管线合成 TTML 时可以做同样的逐字细化，也可以放到渲染期 |
| 抬升 | 弹簧，保持浮起 | CSS spring-like，落回 | — |
| 长音强调 | 逐字形错开、放大、辉光、上浮 | 同类，另有横向散开；按 `d−1` 连续缩放强度 | "emphasis = clamp(d−1)"这种连续强度可借鉴 |
| 滚动 | 先落位再逐行弹簧，按距离延迟 | 同构，按行数延迟；预测性提前 0.5s；按到下一句的间隔动态调 ζ | 动态 ζ、提前量随间隔变化可以作为实验参数 |
| 景深 | 表驱动透明度 + CAFilter 模糊 | 两档模糊，缩放 0.93 | — |
| 背景 | 预烘焙 3 份 + CA 离散旋转 | 运行时 WebGL：旋转、模糊、grade、网格扭曲、音频联动 | Metal 版可以直接做实时模糊加 pinch 扭曲，代价可控（1/4 分辨率模糊） |
| 间奏 | ≥6s，三点逐颗点亮、同步呼吸 | ≥7s，三点各占 1/3（30% 空、70% 亮）；4s 呼吸 0.9–1.1；收起 1.2→0 | 参数可以对照 |
| 对唱 | `min(15%列宽, 4×字号)` 内缩 | 20% padding；agent 类型交替算法；85% 翻转 | 分侧算法值得移植（group 居左，person 交替） |
| 背景人声 | 常驻显示，0.61× | 只在活动行展开（FLIP） | 建议改成"活动行展开" |
| 译文、罗马音 | 静态图层 | 0.6em；罗马音可逐字计时 | — |

### 5.2 聚合

| 步骤 | Lyrimuse | YouLy+ |
|---|---|---|
| 扇出 | 16 源并发，整轮 20s，熔断加限流 | 4 个外部 provider 并发 + 平台自带 + 字幕；单请求 8s 超时 |
| 匹配 | 源内闸 + 跨语言三角校验 + 别名 | 交给服务器；只有 lrc.red 在客户端打分；**没有跨语言** |
| 选择 | 多维打分，没有静态源偏好 | 只看"丰富度"（逐字 3000 / 逐行 2000 + 富信息加分），排序只在提前收束时起作用 |
| 时长过滤 | 末句和曲长比较，多档扣分 | 只有 lrc.red 有 ±2s 硬过滤，其余交给服务器 |
| 合并 | 不合并（选一个） | 不合并（选一个） |
| 时间轴对齐 | 不同源之间不做对齐 | **MV 字幕做词级 Needleman–Wunsch 加分块平移** |
| 存储 | 永久缓存 + 打分版本 + 重评 | IndexedDB，24h 过期 |
| 译文、罗马音 | 源自带 + 本地现算 | 源自带 + 机器翻译 / 本地注音，按语言和文字回退 |

---

## 6. 可移植性

| 项 | 目标 | 价值 | 工作量 | 备注 |
|---|---|---|---|---|
| 词级序列对齐 + 分块平移（`subtitleRetimer.js` 的 align / detectBlocks） | Go 聚合管线："多候选对齐到一条时间轴" | **高**：可以直接作为"把 NetEase / QQ 等候选对齐到 AM 主时间轴"的第一版；把字幕侧换成主候选即可 | 中（约 300 行 Go，外加中文按字切分、繁简归一后比较） | 注释称源自 Metrolist-KMP，许可证需确认 [未]；建议重写 |
| `findBestMatch` 打分表 + 修饰词惩罚 | Go 身份匹配 | 中：修饰词表（slowed、sped up、nightcore…）可以补进 Lyrimuse 的版本词冲突 | 小 | — |
| `alignTransliterationSyllabus` | 罗马音、译文逐字对齐 | 中：三级回退（序号 → 前景 / 背景分别 → 时间重叠） | 小 | — |
| `findFallbackLanguage` | 选译文语言 | 中：繁简按文字匹配，可以用在多源译文挑选 | 小 | — |
| 行共享扫光轨迹 + lead + 弹簧滤波 | Metal 填色着色器 | **高**：天然支持跨词连续软边；CPU 端每行算一次 x(t) 采样，着色器按像素求 alpha | 中 | 参数用 Lyrimuse 自己的拟合值 |
| CJK 按字宽分时间 | 合成 TTML 或渲染期 | 中 | 小 | 注意 AM 自己对中文是逐字给时间的，只在源只有词级时用 |
| 长音强调公式（连续强度 `clamp(d−1)`，散开） | Metal 渲染器 | 中：作为可调参数的候选 | 小 | 幅度需要按 AM 录屏重新拟合 |
| 背景 iPad 管线（三层 + 模糊 + grade + pinch） | Metal 背景 | **高**：结构已经和 AM 一致，grade 系数可以对照 Lyrimuse 的 CIColorCube | 中到大（网格预设要自己拟合） | 常数疑似逆向自 Apple [推]，只借结构 |
| 背景人声"活动行展开" | 渲染器 | 中 | 小 | — |
| 对唱分侧算法 | 渲染器 / 聚合 | 中 | 小 | — |
| 时钟输出延迟补偿 | Swift 时钟 | 中 | 小 | — |

**许可证约束**：Apache-2.0 可以并入 GPL-3.0。逐字搬代码时保留版权和许可证声明，并标注修改。上面两个注明外部来源的文件，在弄清上游许可证之前只借思路。

---

## 7. 关键代码索引

| 位置 | 内容 | permalink |
|---|---|---|
| `src/modules/lyrics/lyricsRenderer.js:22-31` | 逐字 −100ms、滚动提前、动态 ζ 常量 | [L22](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L22) |
| `lyricsRenderer.js:186-223` | `_getSpringEasing`：弹簧 → CSS `linear()` | [L186](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L186) |
| `lyricsRenderer.js:579-623` | CJK 按字宽拆时间 | [L579](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L579) |
| `lyricsRenderer.js:936-1439` | 逐字行 DOM 构建、分词、强调判定（`:1365-1372`） | [L936](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L936) |
| `lyricsRenderer.js:2560-2630` | 对唱分侧算法 | [L2560](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L2560) |
| `lyricsRenderer.js:2632-2765` | 间奏行插入（≥7s） | [L2632](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L2632) |
| `lyricsRenderer.js:3150-3175` | 时钟外推 + 输出延迟 | [L3150](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3150) |
| `lyricsRenderer.js:3188-3311` | 下一边界调度 | [L3188](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3188) |
| `lyricsRenderer.js:3612-4126` | 活动行判定、预测提前、读写分相 | [L3612](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3612) |
| `lyricsRenderer.js:4356-4378` | 填色渐变 | [L4356](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L4356) |
| `lyricsRenderer.js:4447-4670` | lead、行扫光轨迹、弹簧滤波 | [L4447](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L4447) |
| `lyricsRenderer.js:5158-5738` | 行 mask 动画器 | [L5158](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L5158) |
| `lyricsRenderer.js:5740-5942` | 长音强调参数、帧、落下 | [L5740](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L5740) |
| `lyricsRenderer.js:6264-6283` | 弹簧配置（CSS 变量） | [L6264](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L6264) |
| `lyricsRenderer.js:6323-6620` | 滚动：一次落位 + 逐行 additive | [L6323](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L6323) |
| `src/modules/lyrics/lyrics.css:30-51` | 全部动画变量 | [L30](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyrics.css#L30) |
| `lyrics.css:175-184`、`:255-322` | 模糊两档、缩放、背景人声展开 | [L175](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyrics.css#L175) |
| `lyrics.css:386-459` | 抬升 | [L386](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyrics.css#L386) |
| `lyrics.css:541-642`、`:1230-1249` | 间奏点 | [L541](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyrics.css#L541) |
| `lyrics.css:1262-1296` | 辉光 | [L1262](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyrics.css#L1262) |
| `themes/ios-parity.css:6-16` | iOS parity 参数 | [L6](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/themes/ios-parity.css#L6) |
| `src/modules/lyrics/dynamicBkg.js:39-147` | android 背景层与后期 | [L39](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/dynamicBkg.js#L39) |
| `dynamicBkg.js:297-394` | 背景尺寸、模糊、旋转常量 | [L297](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/dynamicBkg.js#L297) |
| `dynamicBkg.js:1430-1559` | 背景帧循环与交叉淡入 | [L1430](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/dynamicBkg.js#L1430) |
| `dynamicBkg.js:1647-1932` | iPad 管线常量、MESH_MODELS、模糊和饱和目标 | [L1647](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/dynamicBkg.js#L1647) |
| `dynamicBkg.js:2037-2102` | grade 着色器（压红蓝） | [L2037](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/dynamicBkg.js#L2037) |
| `dynamicBkg.js:2443-2564` | iPad 管线帧渲染 | [L2443](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/dynamicBkg.js#L2443) |
| `src/background/core/lyricsService.js:58-61` | 缓存键 | [L58](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/core/lyricsService.js#L58) |
| `lyricsService.js:92-248` | 平台自带与外部的取舍 | [L92](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/core/lyricsService.js#L92) |
| `lyricsService.js:393-554` | 提前收束 + 丰富度打分 | [L393](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/core/lyricsService.js#L393) |
| `lyricsService.js:556-585` | provider 顺序 | [L556](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/core/lyricsService.js#L556) |
| `src/background/services/kpoeService.js:51-112` | Lyrics+ 请求 | [L51](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/services/kpoeService.js#L51) |
| `src/background/services/lrcredService.js:110-279` | lrc.red 匹配打分 | [L110](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/services/lrcredService.js#L110) |
| `src/background/utils/dataParser.js:8-95` | 罗马音逐音节对齐 | [L8](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/utils/dataParser.js#L8) |
| `src/lib/parser.js:11-207` | LRC 解析 | [L11](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L11) |
| `parser.js:228-281` | 译文语言回退（繁简按文字） | [L228](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L228) |
| `parser.js:398-1405` | Apple TTML 解析 | [L398](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L398) |
| `src/lib/subtitleRetimer.js:7-61` | 对齐常量、俚语归一 | [L7](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/subtitleRetimer.js#L7) |
| `subtitleRetimer.js:359-513` | Needleman–Wunsch + 分块 | [L359](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/subtitleRetimer.js#L359) |
| `subtitleRetimer.js:594-689` | 行尾延长（未被调用） | [L594](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/subtitleRetimer.js#L594) |
| `src/background/core/translationService.js:129-306` | 译文和罗马音来源回退 | [L129](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/core/translationService.js#L129) |
| `src/inject/ytmusic/songTracker.js:16-134` | 时钟锚点与漂移 | [L16](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/inject/ytmusic/songTracker.js#L16) |
| `src/inject/ytmusic/songTracker.js:584-776` | YTM 歌词和元数据 | [L584](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/inject/ytmusic/songTracker.js#L584) |
| `src/inject/applemusic/songTracker.js:287-363` | AM `syllable-lyrics` 获取 | [L287](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/inject/applemusic/songTracker.js#L287) |

---

## 8. 未能确定

- 许可证变更之前的许可证，以及历史代码的许可状态（浅克隆）。
- Lyrics+ 后端（`ibratabian17/lyricsplus`）和 Unison 服务器端的匹配、合并逻辑，包括有没有跨语言处理、有没有把 Apple 和 QQ 的译文拼到一起。
- iPad 背景周期（120 / 70 / 90s）和 Lyrimuse 记录（240 / 140 / 180s）差一倍的原因：可能是 AM 不同平台的差异，也可能是某一方的计时口径不同。
- 填色观感（0.88em 软边）和 AM 的实际差距：没有录屏对照。
- `retimeLyrics`（行尾延长）为什么写了却没用。
