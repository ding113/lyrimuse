# RedSTARO/AMLL_Jetpack_Compose 调研笔记

> **依据**：静态阅读提交 `0eccec5a46ba885986229c5df799ab4cbdb8cd25` 的源码，没有构建，也没有运行。
>
> **对照**：为判断移植保真度，抽查了同目录下 AMLL 上游浅克隆 `amll-dev/applemusic-like-lyrics@4d8e0270`（core 0.7.2）的对应文件。本库移植的是 core 0.5.2，两者之间的差异单列在 §4.3。
>
> **标记**：【核实】表示在代码里逐行看过；【推算】表示由代码常量算出的派生值；【推断】表示没有直接代码证据的判断；【未定】表示无法确定。
>
> **路径缩写**：`P/` = `amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/`。permalink 前缀为 `https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/`。

---

## 1. 基本信息

| 项 | 内容 |
|---|---|
| URL | https://github.com/RedSTARO/AMLL_Jetpack_Compose |
| 完整 SHA | `0eccec5a46ba885986229c5df799ab4cbdb8cd25` |
| 最近提交 | 2026-11-23 17:51 +0800 "feat(lyrics): allow a base font size cap"（浅克隆，只能看到这一条） |
| 许可证 | **AGPL-3.0-only**。继承自 AMLL，每个移植文件头都带 `SPDX-License-Identifier: AGPL-3.0-only`（`THIRD_PARTY_NOTICES.md`） |
| 技术栈 | Kotlin 2.4.0、Compose Multiplatform 1.11.1、Coil 3.5.0（封面加载）、xmlutil 0.91.3（TTML 流式解析）、kotlinx-coroutines 1.11.0、JNA。目标平台：Android 24+、iOS（arm64 和模拟器）、JVM 桌面、Wasm（`gradle/libs.versions.toml`） |
| 规模 | 61 个文件。`commonMain` 9,375 行 Kotlin，平台 actual 808 行，测试 3,796 行（127 个 `@Test`） |
| 定位 | 把 AMLL 引擎**逐行翻译**成 Kotlin/Compose，不用 WebView、JS 或 HTML 宿主页。对应上游 `@applemusic-like-lyrics/core 0.5.2`、`lyric 1.0.2`、`ttml 1.0.1`，上游固定修订是 `fd7ec2d` 和 `36e5703`。本库只含渲染器和歌词模型；播放、元数据、封面加载策略、歌词源都在参考宿主 RedefineNCM KMP 里 |
| 来源审计 | `docs/AMLL_NATIVE_TRANSLATION.md` 给出了 TS/CSS/宿主 JS 到 Kotlin 的符号级映射，以及 13 条"有意的平台差异"。这是本库最有价值的文档 |

### 对 GPL-3.0 项目的含义

以下只是许可证层面的一般性分析，不构成法律意见。

- GPLv3 第 13 条允许把 GPLv3 作品和 AGPLv3 作品组合成一个整体再分发。组合之后，AGPL 部分仍按 AGPL-3.0-only，GPL 部分仍按 GPL-3.0；AGPL 第 13 条（通过网络向远程用户提供源码）适用于整个组合作品。
- 把这些 Kotlin 文件**翻译成 Swift，属于衍生作品**。翻译出来的文件必须保持 AGPL-3.0-only，并保留版权和修改说明，不能改授为 GPL。本库本身就是 AMLL 的衍生作品，所以"直接从 AMLL 移植"也受同样的约束。
- Lyrimuse 是本地桌面应用，没有远程用户交互，AGPL 网络条款的实际影响小。但有三点要注意：
  - `THIRD_PARTY_LICENSES` 和许可证声明要写明其中含 AGPL 部分；
  - 将来想换许可证会受限制；
  - 如果以后有服务端组件（例如常驻引擎通过网络服务他人）用到这部分代码，就会触发源码提供义务。
- **更干净的路线是净室重写**：只把公式、常量、算法思路当作事实来用（本笔记就是这样一份规格），独立写 Swift/Metal 实现，不搬代码结构和注释，并保留来源记录。

---

## 2. 渲染管线

### 2.1 架构

**数据流**【核实】

```
LyricParser / TtmlLyricParser            → List<WordLine>
buildAmllLyricDocument                   → 6 步优化器 + 分组 → AmllLyricDocument(lines, groups)
AmllPlayerEngine（与平台无关）           → 时间线、布局目标、弹簧，每帧产出 AmllEngineFrame
AmllLyricViewport（Compose 自定义 Layout）
├─ AmllInterludeDotsVisual               （三点，排在组之前，绘制顺序在下）
└─ 每组一个 AmllLyricGroupContent        graphicsLayer: translationY / alpha / RenderEffect 模糊
   ├─ 主行 AmllLyricLineContent           graphicsLayer: 缩放，原点为左中（对唱为右中）
   │  ├─ AmllTimedWordLine               自定义 Layout，做平衡换行
   │  │  └─ 每个原子一个 AmllWordAtom = 一个 Compose Canvas
   │  │     （saveLayer 绘制文字和阴影，再用 DstIn 渐变遮罩）
   │  ├─ AmllSubLine（译文）
   │  └─ AmllSubLine（整行罗马音）
   └─ 背景人声 wrapper                   graphicsLayer: 滑动 ±80%、缩放 0.8–1、zIndex −1
      └─ AmllLyricLineContent（0.7em）
AmllBackground（独立 composable）        静态封面模糊位图 + 亮度层 + 横向黑幕
```

**结构要点**

- **DOM 的 span 改成了 Canvas**：每个词或空白原子都是一个独立的 `Canvas` 布局节点，相当于 DOM 的 inline span（`P/AmllWordRenderer.kt:1621-1766`）。强调词还会按 grapheme 拆成多个 `TextLayoutResult`，在同一个 Canvas 里分别变换（`:1379-1405`）。
- **所有组都组合、都测量**：没有用 LazyColumn。overscan 带外的组只是跳过 `drawContent`，不画，也不跑模糊（`P/AmllLyricViewport.kt:1493-1495`、`:1720-1729`）。
- **整层 plus-lighter**：非 Android 展示时，整个视口放进离屏层，用 `BlendMode.Plus` 混合，对应 AMLL 根节点的 `mix-blend-mode: plus-lighter`（`P/AmllLyricViewport.kt:902-911`）。上游这一点确实存在（`packages/core/src/styles/lyric-player.module.css:156`），宿主页在 Android 上把它覆盖成了 normal。

### 2.2 帧循环与时钟

**弹簧帧循环**【核实】

- `LaunchedEffect` 里用 `withFrameNanos` 取帧差 → `engine.update(deltaMs)` → `publishFrame()`（`P/AmllLyricViewport.kt:775-805`）。
- `publishFrame()` 把每组的值写进 `AmllGroupPresentationState` 的独立快照状态，**只在值变化时才写**（`P/AmllGroupPresentationState.kt:42-89`）。
- 这些值只在 `graphicsLayer`、draw 和 measure 块里读，所以一次弹簧步进**不会引起任何重组**。文档 §10 记录，旧方案从整帧状态派生字段，实测更贵。

**播放位置**【核实】

- 宿主传入 `positionState: State<Long>`，视口用 `snapshotFlow` 收集后调用 `engine.setTime()`（`:752-765`）。
- `setTime` 先把时间四舍五入到整毫秒（`P/AmllPlayerEngine.kt:903`），再在排好序的全部行起止时刻上做二分。只有**跨过边界**、倒退或 seek 时才重算热组并请求布局（`:59-83`、`:924-932`）。

**逐字遮罩的时钟**【核实】

- 当前行、刚失活的行、强调动画还没播完的原子，在 draw 里直接读 `positionState.value`。
- 其余原子读快照 `inactiveWordPositionMs`，它只在 seek、倒退或跨边界时刷新（`P/AmllWordRenderer.kt:2028-2040`、`:1252-1261`）。
- 作用：屏外的 Canvas 不会每帧重画。

**README 说"视口会插值，100ms 采样就够"**【核实】【推断】

- README 原话是"viewport interpolates between samples with `withFrameNanos`, so 100 ms samples are enough"（`README.md:137-138`）。
- 但库里**找不到**对播放位置做外推或插值的代码：`withFrameNanos` 只用在弹簧、惯性、遮罩 alpha 和间奏点上。
- 推断：宿主必须自己提供逐帧外推的 `positionState`，否则遮罩会以采样频率阶跃。

**帧差钳制**【核实】

- 弹簧更新不钳制帧差。弹簧是解析解，不会数值发散，但延迟队列会一次跳过很多时间。
- 惯性滚动丢弃大于 100ms 的帧差（`P/AmllLyricViewport.kt:328`）。
- 上游 0.7 新增了 `MAX_FRAME_DELTA = 100ms`（`packages/core/src/lyric-player/base/consts.ts`），本库没有跟进。

**和 Lyrimuse 的差别**：Lyrimuse 不写逐帧代码，在状态变化时把整段动画一次装成 Core Animation 动画。本库是每帧按"时间 + 帧差"求纯函数值，天然适合 Metal 每帧更新 uniform 的写法。

### 2.3 排版与分词（含 CJK）

**字号与间距**【核实】（`P/AmllLyricModel.kt:386-425`）

- 视口宽 ≤768dp：字号 `8vw`；否则 `max(5vh, 2.5vw)`；最小 12dp。最新提交加了可选上限 `maxBaseFontSizeDp`。
- 视口分档：宽 ≤500 为 NARROW，≤1024 为 COMPACT，其余为 WIDE。
- 间距：水平内边距 1em（≤500 时 20dp），垂直内边距 0.4em，组内间距 0.3em，圆角 0.25em。
- 行高：桌面 1.2em，Android 1.08em（`P/AmllWordRenderer.kt:1333`）。
- 字重 `FontWeight.Normal`，字体继承宿主的 `LocalTextStyle`。

**原子化**【核实】（`chunkAndSplitAmllLyricWords`，`P/AmllWordRenderer.kt:913-1018`）

- **空白**：拆成零时长的空格原子。
- **CJK**：连续 CJK 片段长度 >1，并且这个词没有逐词罗马音时，按 **UTF-16 code unit** 逐个拆开（沿用 JS `split("")` 的语义，扩展区汉字会被拆成两个代理项），时长平均分配。例如源里的"你好"(1000ms) 会变成两个 500ms 原子。
- **非 CJK**：相邻且中间没有空白的词并成一个 chunk，例如英文音节 `beau`+`ti`+`ful`。chunk 是不可断行单元，也是强调判定和错峰的单位。
- **带 ruby 的词**：作为结构化原子，不参与拆分和合并。

**CJK 的定义**【核实】（`P/AmllTextSegmentation.kt:194-222`）

- 范围是 `U+0800–U+9FFC` 加上 Unified_Ideograph 的各扩展区，照抄 AMLL 0.5.2。
- 【推断】这个范围同时覆盖了天城文、泰文、假名等，却**不含谚文音节**（U+AC00 起）。所以韩文按"拉丁式"规则处理：连续合并，强调要求 2–7 个字。这是上游的怪癖，本库也一并保留了。

**换行**【核实】

- **平衡换行**：平台分词器可用时，用动态规划做平衡断行（`calculateAmllBalancedBreaks`，`:1052-1126`）。
  - 行代价 `(W−w)²`；单节点溢出时代价 `(w−W)²×1000`。
  - 断点罚分：CJK 词边界 `(0.15W)²`，普通边界 `(0.5W)²`。
  - 断点奖励：空格后 `−(0.4W)²`，标点后 `−(0.6W)²`。
- **避头尾**：动态规划前先把"不能出现在行首"和"不能出现在行尾"的字符和相邻节点合并（`:86-97`、`:1030-1050`），相当于 UAX#14。
- **回退**：分词器不可用时，只做贪心流式换行（`:1132-1170`）。
- **上游已改**：0.7.0 起"断行平衡不再优先断在英文句点后"，本库没有跟进。

**分词后端**【核实】

| 平台 | 词边界 | grapheme |
|---|---|---|
| iOS | `CFStringTokenizer(kCFStringTokenizerUnitWord)` | `CFStringGetRangeOfComposedCharactersAtIndex` |
| JVM | `BreakIterator.getWordInstance` | `\X` 正则 |
| Android | ICU | ICU |
| Web | `Intl.Segmenter` | `Intl.Segmenter` |

- iOS 实现见 `amll-compose/src/iosMain/.../AmllTextSegmentation.ios.kt:34-111`。macOS 上可以直接照搬这套 CoreFoundation 调用。
- 分词结果必须能无损拼回原文，否则走 FALLBACK。

**测量**【核实】

- 每个原子单独 `TextMeasurer.measure(softWrap=false)`，所以**原子之间没有字距调整**。这是有意模仿 DOM 的逐 span 排版（`:1218-1222`）。
- 逐行（LRC）文本先按分词结果切段，再用整行实测宽度校准各段宽度（`:1513-1530`）。

### 2.4 逐效果实现与常量

#### 逐字填色（遮罩）【核实】

**机制**（`withAmllMaskLayer`，`P/AmllWordRenderer.kt:2583-2622`）

1. `saveLayer`；
2. 画文字和全部阴影；
3. 画一个水平渐变矩形，从 bright α 过渡到 dark α，`BlendMode.DstIn`；
4. `restore`。

这个顺序复现了 CSS `mask-image` 作用在文字、阴影和滤镜合成之后的效果。渐变 Brush 在每个原子上缓存，帧间只平移，不重建（`AmllMaskLayerResources`，`:2547-2576`）。

**过渡带宽度**：`0.5 × 原子高度`（`AmllWordFadeWidthEm = 0.5`，`:79`、`:568`）。

- 【推算】行高 1.2em 时约等于 **0.6em**，是一个与词宽无关的常量。

**整行时间轴**（`buildAmllWebMaskTimeline`，`:559-697`）

- 每个词的遮罩位置都由**整行**的关键帧序列驱动，时间轴覆盖"行起点 → max(行终点, 末词终点)"。
- 起点位置为 `−(此前词宽之和 + fade + 本词宽 + pad + fade)`。每个词唱的期间前进一个词宽；词间空隙是静止帧，边界停住。
- 修正项：首词额外 `+1.5×fade`，末词额外 `+0.5×fade`。
- 位置夹在 `[−(w+2pad+fade), 0]` 之间，跨过夹取边界时插额外关键帧。
- 关键帧之间线性插值，没有缓动。
- 注释说明：改成"每词独立进度"会出现接缝，上游是有意避免这一点。
- **ruby 词**：按每个非空 ruby 段、每个 UTF-16 字符推进。
- **强调词**：paint padding = 1em，对应 CSS 的 `margin:-1em; padding:1em`（`:1594`、`:1858-1862`）。

**亮/暗 alpha**

- core 目标值（`targetAmllMaskAlpha`，`:375-393`）：
  - `f = clamp((scale−0.97)/0.03)`，`scale` 是该行缩放弹簧的当前值；
  - `dark = 0.2 + 0.2f`；
  - GRADIENT 模式（当前行）`bright = 0.2 + 0.8f`；SOLID 模式（非当前行）`bright = dark`。
- 平滑（`advanceAmllMaskAlpha`，`:395-412`）：每帧 `v += (target−v)·(1−e^(−speed·dt))`，变亮时 speed 50，变暗时 7，差 <0.001 时直接吸附。
- 宿主页覆盖（`visibleAmllMaskAlpha`，`:418-433`）：当前行 `bright 1.0 / dark 0.14`（Android 0.12）。core 原值是 `1.0 / 0.4`。

**颜色与阴影**（宿主 CSS，不是 core；`drawHostUnmaskedText`，`:2253-2295`）

- 当前行文字白色 α0.98，非当前行 `#CDCDCD`。
- 当前行额外两层阴影：白色辉光 α0.35（Android 0.38）、blur 10px；黑影 α0.35、y +4、blur 24px。
- Android 非当前行另有黑影 α0.55、y +2、blur 18px。
- **对悬浮窗"弥散阴影保证可读性"的需求有直接参考价值**，见 §6。

#### 字符抬升（普通上浮）【核实】

- **公式**（`computeAmllNormalFloatOffsetFromProgressEm`，`:2643-2655`）：
  - `progress = clamp((t−start)/max(1000ms, 词长))`
  - `offsetY = −ease-out(progress) × 0.05em`，ease-out 为 `cubic-bezier(0, 0, .58, 1)`
  - 背景人声幅度 0.10em
- **失活回落**（`:1972-2013`）：行失活时，从当前进度**线性回落到 0**，用时 `progress × max(1000, 词长)`。所以唱过的行会落回基线。
- 【推算】1s 的词在 34% 时长时到一半、约 74% 时到九成。词越长，上浮越慢，因为时长以词长为准、下限 1s。
- **上游已改**：0.7.0 起这部分抽到了 `dom/animation/float/index.ts`，参数不变。

#### 长音强调（放大、位移、辉光）【核实】

**触发条件**（`shouldEmphasizeAmllWord`，`:2776-2784`；chunk 级判定在 `:2716-2717`）

- CJK 原子：时长 ≥1000ms；
- 非 CJK：时长 ≥1000ms 且去空白后长度 2–7；
- chunk 中任一子词满足，或者合并后的非 CJK chunk 满足，就判为强调。
- 注意：CJK 已逐字拆开，所以要求的是**单字**时长 ≥1s。

**参数**（`computeAmllEmphasisFrame`，`:754-811`；上游 0.7.2 的 `emphasize/index.ts` 数值相同）

- `d = max(1000, chunk 时长)`
- `amount = d/2000`，大于 1 取平方根，否则取三次方；再乘 0.6
- `blur = d/3000`，同样的变换；再乘 0.5
- 行末那个词：`amount ×1.6`、`blur ×1.5`、`d ×1.2`
- 封顶：`amount ≤ 1.2`、`blur ≤ 0.8`

**逐字形错峰**

- 第 i 个字形的延迟为 `max(0, chunk 起点 − 行起点) + d/2.5/n × i`，n 是 grapheme 数；有 ruby 时用 ruby 字数。
- 效果：所有字形的起步分散在约 40% 的时长内。

**曲线**

- 32 个关键帧采样，x = (j+1)/32，帧间线性插值，不连续求缓动（`sampleAmllAuthoredKeyframes`，`:839-856`），这样才能和上游的 Web Animation 一致。
- `g(x)`：前半段为 `bezier(.2,.4,.58,1)` 从 0 升到 1，后半段为 `1−bezier(.3,0,.58,1)` 回落到 0，**在 d/2 处达到峰值**（`:858-865`）。

**每帧的四个量**

- 放大：`scale = 1 + g·0.1·amount`，以字形中心为原点；
- 横向推开：`dx = −g·0.03·amount·(n/2 − i) em`；
- 上移：`dy = −g·0.025·amount em`；
- 辉光：白色 text-shadow，α = `g·blur`，半径 `min(0.3, blur·0.3) em`。

**强调词自己的上浮**

- 0.5.2 的写法：`−sin(πx)×0.05em`，背景人声 ×2；时长 1.4d，**比字形提前 400ms 起动**（`:792-798`）。
- 上游 0.7.0 改了两处：去掉 400ms 提前量（#635）；关键帧改为 `−(sin(πx)·0.05 + x·0.05) em`（#636，见上游 `emphasize/index.ts:174-189`），这样强调词最终和普通词停在同一高度。
- **本库停在 0.5.2**：强调词唱完会回到基线，而周围普通词停在 −0.05em 的上浮位置。【推断】这是上游已修复的错位 bug。

**其他细节**

- 变换顺序是 `scale(pivot=中心)` 再 `translate`，复现 CSS `matrix3d(scale) translate(...)`，外层的 float-word 位移不参与缩放（`:2368-2383`）。
- 辉光用 Skia text shadow 实现，每个字形每帧都画一次阴影文字（`:2392-2404`）。
- 第一帧之前的"中性关键帧"，会在宿主阴影栈和第一帧辉光之间按预乘 sRGB 插值（`computeAmllEmphasisShadows`，`:222-297`）。
- 行失活后，强调动画继续播到最后一个关键帧，见 `computeAmllEmphasisEndTimeMs`（`:821-837`）。

**宿主页的紫色 ruby 辉光**（不是 AMLL core，`:161-202`）

- 触发：带 ruby 的强调词（`.emphasize .wordBody`）。
- 桌面参数：白色 3px α1.0；`#E2D6FF` 14px α0.95；`#A57EFF` 30px α0.62；drop-shadow `#BEA0FF` 10px α0.52；描边 0.55px α0.58；前景 α0.98。

**强度随时长的变化**【推算】

| chunk 时长 | 峰值放大 | 峰值辉光 α | 辉光半径 |
|---|---|---|---|
| 1.0s | +0.75% | 0.019 | 0.006em |
| 1.5s | +2.5% | 0.063 | 0.019em |
| 2.0s | +6.0% | 0.148 | 0.044em |
| 3.0s | +7.3% | 0.50 | 0.15em |
| 5.0s | +9.5% | 0.65 | 0.19em |
| 2.0s 且为行末词 | +9.6% | 0.22 | 0.067em |

#### 换行滚动（弹簧 + 逐行错开）【核实】

**弹簧求解器**（`P/AmllSpring.kt:189-235`）

- 解析解：ζ ≥ 1（或 `soft`）时统一走**临界阻尼公式**，ω = √(k/m)，过阻尼并不按过阻尼解；ζ < 1 时走欠阻尼解析式。
- 速度和加速度用中心差分求，步长 0.001s；到达判定阈值为 0.01。
- 改目标时，从当前位置和当前速度重解（`:65-78`）。
- 照搬了 0.5.2 的一个怪癖：带延迟的参数更新排队后从不清空（`:108-118`）。

**纵向位置弹簧参数**（`P/AmllPlayerEngine.kt:297-347`、`:1169-1184`、`:1224-1243`）

| 场景 | 参数 | 【推算】ζ / ω₀ |
|---|---|---|
| 初值 | m 0.9，c 15，k 90 | — |
| 常规换行 | 间隔 Δ（本行与上一行起点之差）夹到 [100, 800]ms；`r = (1 − (Δ−100)/700)^0.2`；`k = 170 + 50r`；`c = 2.2·√k`；m 仍为 0.9 | ζ ≈ 1.16，按临界处理；ω₀ ≈ 13.7–15.6 rad/s；50% 用时约 0.11–0.12s，九成约 0.25–0.28s，99% 约 0.43–0.48s |
| seek、间奏、缺上一行 | k 90，c 15（缺上一行时 0.5.2 不更新参数） | ζ ≈ 0.83，ω₀ = 10 rad/s，超调约 0.9% |

- 上游 0.7.2 另加了 `MEDIUM 140/22` 用于曲终，首尾行兜底改为 SLOW（`packages/core/src/lyric-player/base/spring.ts`）。

**逐行错开**（`calculateAmllLayoutTargets`，`P/AmllPlayerEngine.kt:603-666`）

- `baseDelay = 0.05s`；`sync` 布局时为 0。
- 从第一个底边进入视口（`currentPos ≥ 0`）的组开始，每组的延迟依次累加 `baseDelay`。
- 到达当前行之后，每行 `baseDelay /= 1.05`。
- seek 时不错开。
- 【推算】当前行以下第 10 行比当前行晚约 0.405s。整体看是一道"从视口顶部往下传"的波，单位是**行**，不是距离。

**对齐与布局**

- 锚点 CENTER，位于视口 **35%** 高度处；overscan 300px（`:433-439`）。
- 还没测量过的组按 `视口高/5` 估高（`:573`）。
- 载入时所有组从 **2×视口高** 处飞入（`:968-976`）。

**整行缩放**（`calculateAmllGroupTarget`，`:702-745`）

- 主行：非当前行且在播放时缩到 **97%**，弹簧 m 2、c 25、k 100【推算】ζ 0.88、ω₀ 7.07。缩放不吃组延迟。
- 背景人声行：非当前行缩到 75%，弹簧 m 1、c 20、k 50【推算】ζ 1.41，按临界处理。

**提前激活**

- 优化器的 `tryAdvanceStartTime` 把行起点提前 600ms（与上一行之间原本有空隙时），否则提前 400ms，并且不越过"上一行起点 + 30% 上一行时长"（`P/AmllLyricModel.kt:633-699`）。
- 效果：滚动和高亮比首字早最多 0.6s 开始。

#### 景深（模糊与透明度）【核实】

**模糊级别**（`computeAmllLineBlur`，`P/AmllPlayerEngine.kt:411-431`）

- 当前行（buffered）、用户滚动中、关闭模糊时：0。
- 上方第 d 行：`1 + d + 1` px；下方第 d 行（相对于 max(scrollTo, 最新活跃行)）：`1 + d` px。
- 封顶 **5px**（上游 `lyric-group.ts:189` 同为 `Math.min(5, blur)`）；视口宽 ≤1024 时 ×0.8。

**模糊的实现**

- 组层上挂 `graphicsLayer.renderEffect = BlurEffect(r, r, Decal)`。
- 半径按 dp 换算：CSS px 是逻辑像素，先按设备像素换算会让 HiDPI 上的模糊变弱。
- 半径**量化到 0.25px 并缓存**，相同半径复用同一个 effect（`AmllBlurEffectCache`，`P/AmllGroupPresentationState.kt:154-167`）。
- 透明度和模糊合在同一个离屏层里（`P/AmllLyricViewport.kt:1499-1507`）。

**过渡与悬停**

- 透明度、模糊的目标值变化时，用 400ms 的 `cubic-bezier(.25,.1,.25,1)` 过渡（`:1464-1481`；时长见 `P/AmllLyricModel.kt:423`）。
- **鼠标悬停在视口上时，所有行的模糊都归 0**（`:1477-1481`）。

**透明度**（`computeAmllGroupPresentation`，`P/AmllPlayerEngine.kt:384-399`）

- 当前行（buffered）组透明度 **0.85**；其他组 1.0；纯逐行歌词的非当前行 0.2。`hidePassedLines` 固定为 false（`P/AmllLyricViewport.kt:1336`）。
- 非当前行的"变暗"实际来自遮罩 alpha 0.2，**不按距离分级**。

#### 背景【核实】

这一部分是**宿主页 `#bg` 的 CSS**，不是 AMLL core 的 BackgroundRender。仓库里搜不到 mesh、pixi、shader 或 RuntimeShader。

**参数**（`P/AmllBackground.kt:105-132`）

| 参数 | 桌面 | Android |
|---|---|---|
| 封面框 | 视口的 120%（每边 overscan 10%），按 cover 裁切 | 同左 |
| 饱和度 | 1.30（ColorMatrix） | 1.15 |
| 高斯模糊 | 48dp | 24dp |
| 显示缩放 | 1.10 | 1.06 |
| 亮度 | 0.55（叠黑色 α0.45） | 0.46 |

- 横向黑幕：从 α0.62 渐变到 0.56（`:235-248`）；底色 `#0A0A0A`。
- **没有任何运动**：不转动，不流动，也没有 mesh 渐变。

**烘焙一次**（`:361-410`）

- 封面加载后，用 `GraphicsLayer.record + BlurEffect(Clamp)` 在 **1/4 分辨率**下渲染成一张位图，之后每帧当普通图片画（`BackgroundCacheDownsample = 4`，`:100`）。
- 原因（`:139-145` 注释）：Compose 的 RenderEffect 每次绘制都会重算，而 Chromium 会缓存内容不变的滤镜层。
- Android 12 以下没有 RenderEffect，改用多次双线性减半近似模糊，次数 `ceil(log2(2r))`，最多 6 次（`:412-416`）。

**换歌过渡**

- `AnimatedContent` 里新旧两张图同时淡入淡出，**400ms**，`cubic-bezier(.25,.1,.25,1)`；减弱动态效果时瞬切（`:505-511`）。
- 主封面加载失败时，换成备用 URI（`:252-258`）。

**动态封面**：视频只留一个平台叶子槽位，库本身不解码。这一路实时模糊（`:208-225`）。

**没有移植的部分**：AMLL core 的 `bg-render`，包括 MeshGradientRenderer、PixiRenderer，以及上游 0.6/0.7 新增的 Isolation 四色流动着色器和 Titanium，**一概没有移植**。

#### 间奏点【核实】

**判定**（`computeAmllCurrentInterlude`，`P/AmllPlayerEngine.kt:256-287`）

- 当前时间先加 20ms；
- 间隙 = 上一组终点 → 下一组起点前 250ms；
- 间隙 ≥ **4000ms** 才算间奏；
- 检查 scrollTo−1、scrollTo、scrollTo+1 三个间隙。

**布局**

- 点组上下各留 `0.4em` 的边距，并把后面的行整体往下推（`P/AmllPlayerEngine.kt:565-631`）。
- 下一句是对唱时，点组靠右。

**视觉**（`computeAmllInterludeVisual`，`P/AmllLyricViewport.kt:1955-2001`）

- 呼吸：周期 = `时长 / ceil(时长/1500)`；`scale = sin(1.5π − t/周期·2)/20 + 1`（照搬上游的 `·2` 写法，不是 2π）。
- 入场：前 2s 缩放乘 easeOutExpo；前 500ms 全透明，500–1000ms 线性显现。
- 退场：最后 750ms 缩放乘 `1 − easeInOutBack`；最后 375ms 淡出。
- 逐颗点亮：第 k 颗在 `(时长−750)/3 × k` 处开始，透明度最低 0.25。
- 整体再乘 0.7。

**尺寸**（`:1899-1926`）

- 点径 = 1vh，夹在 [0.5em, 3em]；点间距 0.25em；水平内边距 0.75em；垂直内边距为宽度的 2.5%；每颗点右侧另有 4dp。
- 包装层透明度过渡 250ms。

#### 对唱、背景人声、译文、罗马音【核实】

**对唱**

- 来源：TTML 的 agent（规则见 §3）。
- 对唱行用物理右对齐，变换原点在右中（`P/AmllLyricViewport.kt:1584-1588`）。
- 全曲只要有对唱，对唱行左侧、非对唱行右侧各留 **15%**（`:1800-1816`）。
- 换行后的每一排也从右边排起（`P/AmllWordRenderer.kt:514-518`）。

**背景人声**（`P/AmllLyricViewport.kt:1591-1716`）

- 字号 `max(0.7em, 10dp)`。
- 透明度：宿主覆盖成 **0.88**，core 是 0.4（`P/AmllLyricModel.kt:419`）。
- 非当前行：wrapper 以 ±80% 自身高度滑出，缩到 0.8，透明度 0，且不占位。
- 当前行：滑入，按 `activeProgress` 占位。
- 背景行首词早于主行首词时，排在主行上方（`isBackgroundFirst`）。
- wrapper 透明度过渡 300ms；zIndex −1；背景人声的上浮幅度翻倍。

**译文和整行罗马音**（`AmllSubLine`，`:1821-1839`）

- `max(0.5em, 10dp)`，行高 1.5em，颜色 `#E1E1E1`；不遮罩，不上浮。
- 【未定】上游 CSS 是 `.lyricSubLine { opacity: 0.3 }`，本库代码却是**不透明**的 `#E1E1E1`，自己的映射文档也写了 0.3 alpha。可能是宿主 CSS 覆盖，但宿主文件已删除，无法核对。
- 按代码，非当前行的译文会比主文更亮：主文 alpha 只有 0.2。

**逐词罗马音和 ruby**（`:1409-1510`）

- 字号 0.5em，作为注音层：ruby 在主词上方，罗马音在主词下方。
- 和主词同在一个遮罩层里同步填色。
- 罗马音带 0.15em 的尾部内边距；没有罗马音的词插 NBSP 占位（`:494-501`）。

#### 对齐方式【核实】

- 只有"左对齐（start）"和"对唱物理右对齐"两种，**没有居中选项**。
- 纵向锚点固定为 CENTER @35%，没有对外暴露。

#### 交互【核实】

| 操作 | 行为 |
|---|---|
| 点击某行 | 以优化前的 `sourceStartTimeMs` 回调 seek，并复位滚动（`:697-710`） |
| 滚轮 | LINE/PAGE 模式乘 50；PIXEL 直加并同步布局（`:229-243`） |
| 触摸拖动 | 惯性：每帧速度 ×`0.95^(dt/16)`；初速低于 0.1px/ms 不启动；低于 0.05px/ms 停止；点击判定阈值 10px（`:109-113`、`:321-354`） |
| 滚动后 | 5s 后滚动量归零。照搬上游：此时不重新布局，也不清 `isUserScrolling`（`:660-672`） |
| 鼠标悬停 | 视口悬停时去模糊；故意去掉了 hover 底色（文档 §13） |
| 键盘 | 上下键、Home/End、Enter/Space，roving focus；焦点环 3px 白 α0.92、外偏 2px、圆角 12px |
| 无障碍 | 播报当前行的 live region |

#### 性能手段【核实】

- 每帧只写变化的图层属性，不重组（§2.2）。
- overscan 带外跳过 drawContent。
- 模糊半径量化到 0.25px 并缓存。
- 渐变 Brush 和 Paint 跨帧复用：注释称旧写法每原子每帧向 Skia cleaner 送 3 个对象。
- 非当前原子使用终态快照。
- 时间边界二分查找。
- 静态封面在 1/4 分辨率下烘焙一次。
- `fun interface AmllTimeFunction` 避免装箱（`P/AmllSpring.kt:40-48`）。

---

## 3. 歌词解析与处理

### 3.1 支持格式【核实】

**LRC**（`parseLrcLines`，`P/lyric/LyricParser.kt:92-161`）

- 一行多个时间标签时展开成多行；重复时间戳保留。
- 整行被 `()` 或 `（）` 包住时判为背景人声。
- 行终点 = 下一行起点；末行终点 = `60_039_999ms`。

**YRC**：只认 RedefineNCM 宿主用的网易方言，不是 lyric 包的通用 `yrc.ts`（`:173-258`）。

- 行头 `[起,长]`，词 `\((\d+),(\d+)(?:,\d+)?\)([^()]*)`。
  - 【推断】词文本不能含括号，字面的 `(oh)` 会被丢弃。Lyrimuse 用负向前瞻保留了它。
- **相对时间启发式**：词起点小于行起点、并且不大于行长时，当作相对偏移，加上行起点（`normalizeYrcWordStart`，`:252-258`）。
- 行终点 ≤ 起点，或者超过下一行起点时，夹到下一行起点。这会抹掉行级的真重叠。

**TTML**：按 AMLL ttml 1.0.1 移植（`P/lyric/TtmlLyricParser.kt`）。

- 解析：xmlutil 流式事件先建成一棵有界树。限制：2MiB、禁止 DOCTYPE、深度 64、span 嵌套 32、元素 5 万、行 1 万、每行词 4096、总词 10 万（`:925-934`）。
- 时间格式支持 `Ns` 和 `h:m:s.f`，按 JS `Math.round` 取整毫秒，同时保留 Double 精度（`:51-71`）。
- **`<p>` 必须带 `itunes:key`，否则整行丢弃**（`:245-246`）。上游当前版同样如此（`packages/ttml/src/parser.ts:575-576`）。
- 支持 Apple 的 `<head><iTunesMetadata>`：`translations` 和 `transliterations` 按 `text@for` 关联到对应行，背景人声的部分单独挂接（`:142-206`）。
- 支持行内 `ttm:role` 的 `x-translation`、`x-roman`、`x-bg`。
  - 背景人声去掉首尾括号。
  - 一行多个 `x-bg` 时，后一个覆盖前一个，和上游一致。
- 支持 ruby（`container / base / textContainer / text`，带时间）、`obscene`、`empty-beat`。
- **逐词音译对齐**（`alignRomanization`，`:672-720`）：起点差 ≤2ms 直接配上；否则取 IoU 最大的一个，要求 IoU ≥0.1。
- **对唱推导**（`convertToAmllLines`，`:566-606`）：
  - agent 类型为 `group`：不算对唱；
  - 遇到的第一个 person agent：类型为 `other` 才算对唱；
  - 之后 agent 每切换一次，左右翻转一次；
  - 没写 agent 时默认 `v1`。

### 3.2 内部数据模型【核实】

| 层 | 字段 |
|---|---|
| 解析层 `LyricParser.WordLine`（`:60-73`） | `startTimeMs/endTimeMs`（Long）、`exactStart/End`（Double）、`words`、`translatedLyric`、`romanLyric`、`isBackground`、`isDuet` |
| 解析层 `Word`（`:41-55`） | `text`、`romanWord`、`obscene`、`emptyBeat`、`ruby: List<RubySegment>`、`exact*` |
| 文档层 `AmllLyricLine`（`P/AmllLyricModel.kt:80-101`） | 在上面基础上加 `id`、`mainText`、`sourceStart/EndTimeMs`（优化前的时间，点击 seek 用） |
| 文档层 `AmllLyricGroup`（`:62-78`） | `mainLine`、`backgroundLine?`、`isBackgroundFirst` |

### 3.3 时间轴修正与归一化【核实】

**优化器**：`optimizeAmllLyricLines` 按顺序跑 6 步，默认全开（`P/AmllLyricModel.kt:264-280`、`:545-699`）。

1. `normalizeSpaces`：连续 ECMAScript 空白合成一个空格。
2. `resetLineTimestamps`：单词且词时间为 0/0 时，用行时间；否则行时间 = 首词起点到末词终点。
3. `convertExcessiveBackgroundLines`：连续第二条及之后的背景行改回主行。上游 0.6.0 已弃用这一步。
4. `syncMainAndBackgroundLines`：主行和紧随的背景行共享最早起点、最晚终点。
5. `cleanUnintentionalOverlaps`：与下一主行的重叠 ≤100ms，或者 ≤下一行时长的 10%，视为非刻意重叠，把本行终点裁到下一行起点。
6. `tryAdvanceStartTime`：行起点提前 600ms 或 400ms，边界规则见 §2.4。

**分组**：每个非背景行开一组，紧随的一条背景行挂进这一组（`:286-313`）。整首每行都不超过 1 个词时，判为 `isNonDynamic`（纯逐行歌词），用静态渲染。

### 3.4 来源、选择与合并【核实】

- **本库没有歌词源，没有元数据匹配，也没有缓存或存储**。这些都在宿主 RedefineNCM KMP，本次未调研。
- 唯一的辅助函数是 `hasPrimaryTimedLine()`：只有背景人声、空文本或时间倒挂的文档，视为"没有结果"（`P/lyric/LyricParser.kt:301-306`）。
- `buildAmllLyricDocument` 的选择顺序：原始 YRC > 传入的 wordLines > 原始 LRC > 传入的 lrcLines > 旧版 map（`P/AmllLyricModel.kt:164-259`）。
- 译文和罗马音来自单独的 LRC，按行起点找最近一条，**容差 850ms**（`:18`、`:728-742`）。找不到时用行内自带的译文。

---

## 4. 与 Apple Music 原生的接近程度

### 4.1 证据

- 本库对 AMLL 0.5.2 做了符号级移植，连 JS 的怪癖都保留下来，并附有 127 个测试，其中包括"Core 0.5.2 golden values"。所以它像 AM 的程度基本等于 **AMLL 0.5.2 本身**像 AM 的程度。
- 作者在映射文档里明确写了"不把尚未做跨平台截图比对的结果表述为像素完全等价"（`docs/AMLL_NATIVE_TRANSLATION.md:3`）。**没有对 AM 的录屏比对证据**。
- 偏离 AM 的部分主要来自宿主页覆盖和 0.5.2 的老行为：紫色辉光、`#CDCDCD`、背景人声 0.88、暗部 0.14、背景只有静态模糊。

### 4.2 与 Lyrimuse 拟合的 AM 基准逐项比较

| 项 | AM 基准（Lyrimuse §2） | 本库（AMLL 0.5.2） | 判断 |
|---|---|---|---|
| 抬升曲线 | 弹簧 ω3.65、ζ0.9，按 1.4s 归一，0.44s 到一半，0.93s 到九成，与词长无关 | ease-out(0,0,.58,1)，时长 max(1s, 词长)，1s 词 0.34s 到一半、0.74s 到九成 | 形状接近；本库对长词更慢 |
| 抬升幅度 | 0.06em | 0.05em（背景人声 0.10em） | 接近 |
| 唱过的行 | 停在浮起位置 | 线性回落到 0 | 不同。上游 0.6.0 起"播放完毕的行不再熄灭，和 AM 一致"，但抬升是否保留没有核实 |
| 长音强调触发 | 仅拉丁词；≥1s；2–7 字母 | 拉丁同左；CJK 单字 ≥1s 也触发 | 本库范围更宽 |
| 放大峰值 | `min(7%, 2% + 1.1%×秒)`：1s 3.1%，2s 4.2%，3s 5.3% | 1s 0.75%，2s 6%，3s 7.3%，行末词最高 12% | 本库在 1–1.5s 明显偏弱，≥2s 偏强 |
| 辉光 | 0.55×smoothstep，80% 处最亮，最后 15% 淡出 | α = g·blur：1s 0.02，2s 0.15，3s 0.5；在 50% 处最亮 | 本库在 <2s 时几乎看不见，峰值偏早 |
| 逐字形错峰 | 每步 `min(12.5%, 50%/(n−1))` | `d/2.5/n`：全部起步分散在约 40% 时长内 | 量级相同 |
| 强调额外上浮 | `sin(π·进度) × 抬升幅度` | `sin(πx) × 0.05em`，时长 1.4d，提前 400ms | 形状相同。0.5.2 唱完回基线，上游已修 |
| 滚动弹簧 | response 0.62、ζ0.84（ω≈10.1） | 常规：k170–220、ζ≈1.16，按临界处理，ω 13.7–15.6；seek/间奏：k90、c15、m0.9，即 ζ0.83、ω10 | **本库慢档几乎等于 AM 基准**；常规档快约 1.4–1.5 倍，而且不过冲 |
| 逐行错开 | 每 3em 距离 50ms，最多 400ms | 每行 50ms，当前行以下每行 /1.05 衰减，无上限，第 10 行约 0.4s | 量级相同；本库按行，基准按距离 |
| 锚点位置 | 37%（前奏时 52%） | 35%，CENTER | 接近 |
| 景深透明度 | 下方 0.56/0.54/0.44/0.34，上方 0.36/0.31/0.26/0.22 | 统一 0.2（遮罩 alpha），当前行组透明度 0.85 | 不同：本库不分级，而且更暗 |
| 景深模糊 | `字号×(下 0.023 / 上 0.036 + 0.019·d)` | 下方 `1+d` px，上方 `2+d` px，封顶 5px | 【推算】在 54px 字号（本库默认 5vh@1080p）时几乎重合，例如下 d1 2.0 对 2.27，上 d3 5 对 5.02；但本库是绝对像素，不随字号缩放 |
| 背景 | 128² 封面、3 份旋转副本、先合成再模糊、色彩矩阵 + 色表 | 单张静态封面：饱和 1.3、模糊 48、亮度 0.55、放大 1.1、黑幕 | **差距大**，没有任何运动 |
| 换歌过渡 | 0.5s 交叉淡入 | 400ms 交叉淡入 | 接近 |
| 对唱留白 | `min(15% 列宽, 4em)` | 15% | 接近 |
| 合成方式 | — | 歌词层整体 plus-lighter | AM 风格的"发光叠加"，Lyrimuse 没有 |

### 4.3 与上游的版本漂移

本库停在 0.5.2，上游已经到 0.7.2（2026-11-21）。从上游 `packages/core/CHANGELOG.md` 看，0.6.0 和 0.7.0 中与"像 AM"相关的改动有：

- 播放完毕的行不再熄灭，以保持可读性，并和 AM 一致；
- 改用 AM 的滚动重置逻辑；
- 重做间奏点；
- 去掉辉光词上浮的 400ms 提前量（#635），修正辉光词上浮位置（#636），修正辉光词拆成音节后的上浮错位（#634）；
- 强调长度限制改为作用于"由音节拼成的完整词"（#632），Lyrimuse 已经这样做；
- 新增 Isolation 和 Titanium 背景渲染器。

结论：**移植"一个在动的目标"要固定版本，并持续跟踪上游**。

### 4.4 评分：**3 / 5**

**加分**

- 歌词动效几乎完整复现了 AMLL：
  - 整行连续时间轴的软边遮罩；
  - 逐字形强调和辉光；
  - 解析弹簧和逐行错开；
  - 背景人声滑入；
  - 间奏点；
  - plus-lighter 合成。
- 其中滚动慢档和模糊阶梯，与 Lyrimuse 对 AM 的拟合值惊人地接近。

**扣分**

1. 背景只是静态模糊封面，离 AM 的动态背景差距最大。
2. 停在 0.5.2，缺少上游后来为贴近 AM 做的修正。
3. 宿主页覆盖偏离 AM：紫色 ruby 辉光、`#CDCDCD`、背景人声 0.88、暗部 0.14。
4. 透明度不按距离分级。
5. 强调强度曲线和 AM 基准差异明显。
6. 没有任何截图或录屏比对。

只看歌词层约 3.5 分，算上背景整体给 3 分。

---

## 5. 与 Lyrimuse 现有管线的对比

### 5.1 逐效果

| 效果 | 本库 | Lyrimuse 歌词窗口 | Lyrimuse 悬浮歌词 |
|---|---|---|---|
| 渲染方式 | Compose Canvas 逐原子绘制，每帧求值 | CALayer 树，Core Animation 预装动画 | CALayer 单行渲染器，预装动画 |
| 逐字填色 | 整行连续时间轴；每词一层 saveLayer + DstIn；过渡带约 0.6em（0.5×行高）；词间停住；首词 +1.5fade、末词 +0.5fade | 每个 token 独立线性扫，过渡带每侧 8% 词宽，从 −0.08 走到 1.08 | 整行硬边分段线性，词间空隙被吸收 |
| 已唱/未唱 alpha | 1.0 / 0.14（宿主）；core 为 1.0 / 0.4 | 未唱 α0.62 | 两张位图互补 |
| 抬升 | ease-out 0.05em，时长 max(1s, 词长)，失活后回落 | 弹簧 0.06em，唱过的保持浮起 | 无 |
| 长音强调 | CJK 与拉丁都触发；32 帧；放大、推开、上移、辉光；行末词加强 | 仅拉丁；三条曲线；用 vImage 预模糊的辉光 mask | 无 |
| 整行缩放 | 非当前行 97% | 无 | 无 |
| 滚动 | 解析弹簧，每帧求值；常规档近临界；每行 50ms /1.05 错开；提前 ≤600ms 激活 | CASpringAnimation，0.62/0.84；按距离 50ms/3em，≤400ms；逐字唱完即滚 | 两格舞台（默认关闭） |
| 景深 | 统一 alpha 0.2；模糊按行号阶梯，封顶 5px，RenderEffect；悬停视口全清晰 | 分级透明度；按字号的模糊，私有 CAFilter；悬停行清晰 | 无 |
| 背景 | 静态模糊封面 + 黑幕，400ms 淡入淡出 | AMBackdrop 三份慢转，0.5s 淡入淡出 | Material、纯色或透明 |
| 合成 | plus-lighter | normal | normal |
| 间奏点 | ≥4s；三点逐颗点亮 + 呼吸 + 缩放进出 | ≥6s；逐颗点亮 + 呼吸 | — |
| 对唱 | 物理右对齐，15% 留白 | 按 side 留白 `min(15%, 4em)` | 按 side 内缩 |
| 背景人声 | 0.7em，α0.88；只在当前行出现（滑入） | 0.61em，α0.6，不抬升 | 不渲染 |
| 译文/罗马音 | 0.5em，`#E1E1E1`，静态 | 静态单通道图片，吃景深 | 0.7× / 0.65× |
| 逐词注音 | ruby 和罗马音作为 0.5em 注音层，同步填色 | 逐词罗马音是带填色的 element | — |
| 对齐 | 左对齐，对唱右对齐，没有居中 | 左对齐 | 居中 |
| 文字阴影 | 当前行：白辉光 10px α0.35 + 黑影 y4/24px α0.35 | 无 | 描边（σ 0.8/1.2/1.6） |

### 5.2 逐处理步骤

| 步骤 | 本库 | Lyrimuse |
|---|---|---|
| 交换格式 | LRC、YRC、TTML 都直接解析成 `WordLine` | 引擎把所有源收敛成 YRC 语法 + LRC；TTML、QRC、KRC 只用于导入导出 |
| YRC 相对时间 | 词起点 < 行起点且 ≤ 行长时视为相对时间 | 只对 KRC 做相对换算，见 `krcToYRC` |
| YRC 字面括号 | 会丢 | 负向前瞻保留 |
| TTML | Apple 的 iTunesMetadata 译文和音译、x-bg、ruby、agent 对唱翻转、IoU 对齐；没有 `itunes:key` 的行丢弃 | `parseTTMLLyrics`：x-bg、x-translation、x-roman 拆成副轨，agent 改写为 `v1:` 前缀 |
| 译文配对 | 最近邻 850ms | 内容键 → 兜底 → 700ms 最近邻；源罗马音覆盖率 <80% 时本地现算 |
| 时间轴修正 | 6 步优化器 + YRC 行尾夹取 | `LyricTimelineNormalizer` 三条规则（250ms 容差，整行退化）；真重叠保留 |
| 逐字/逐行判定 | 整首每行 ≤1 词才算逐行 | `逐字行数 × 2 ≥ 逐行行数` |
| 背景人声配对 | 紧随的下一行；首词更早则前置 | 按行首时间配对主句 |
| 行起点提前 | 600/400ms（展示用） | 无。另有 GapRule：间奏 ≥6s 时 800ms 预滚 |
| 歌词源与打分 | 不在本库 | 16 源扇出、打分、缓存、重评 |

---

## 6. 可移植性

### 6.1 值得移植到 Swift/Metal 渲染器的内容

1. **整行连续遮罩时间轴**（`buildAmllWebMaskTimeline`）【工作量 S，2–3 天】
   - 做法：CPU 每帧对当前行求出各词的边界位置（分段线性），作为 uniform 或实例数据交给片段着色器，按 `smoothstep(边界, 边界 + fade)` 混合亮/暗 alpha。
   - 用不着每词一个 saveLayer：Metal 里一次 instanced draw 画整行字形就够。
   - 首词 1.5fade、末词 0.5fade 的修正，和"词间停住"的行为，可以直接照搬作为规格。
2. **解析弹簧和参数表**【S，1 天】
   - 内容：临界/欠阻尼闭式解、按行间隔插值的刚度（170–220，阻尼 2.2√k，m 0.9）、慢档 90/15、缩放弹簧、50ms /1.05 的逐行错开、35% 锚点。
   - 闭式解适合每帧按时间求值，从中断处保持速度重新求解，正好对应 Lyrimuse"连续换句时几笔位移叠加"的需求。
   - 注意：Lyrimuse 自己的 0.62/0.84 拟合值就落在 AMLL 慢档上，可以互相印证。
3. **逐字形强调**【M，1 周】
   - 内容：32 帧采样的两段贝塞尔、amount/blur 与时长的非线性关系、推开和上移、错峰。
   - Metal 做法：字形实例各带变换；辉光不要每帧做高斯，改用 SDF 字形的距离衰减，或者 Lyrimuse 现有的 vImage 预模糊 mask 纹理。
   - 建议吸收上游 0.7 的两处修正（取消 400ms 提前量，上浮末值对齐普通词），参数仍以 Lyrimuse 的 AM 拟合为准。
4. **平衡换行 + 避头尾**【S–M，3–4 天】
   - 内容：动态规划常量 0.15 / 0.5 / 0.4 / 0.6 / ×1000，以及两张避头尾字符表。
   - 悬浮窗（居中）和窗口（左对齐）都受益，能避免"最后一行只剩一个字"。
   - macOS 用 `CFStringTokenizer` 分词，可以参考 `AmllTextSegmentation.ios.kt` 的写法。
   - 建议**不要照搬** AMLL 的 UTF-16 拆分和 `U+0800–9FFC` 的 CJK 定义：改为按 grapheme 拆，把谚文也算作 CJK。
5. **悬浮窗可读性阴影**【S】
   - 宿主页给当前行用的是双层弥散阴影：白色辉光 10px α0.35 + 黑影 y+4、24px、α0.35。正好对应"去掉卡片、用弥散阴影保证任意背景下可读"的需求，可以作为初始参数。
   - Metal 做法：对字形 alpha 预模糊一次，再画两遍偏移着色。
6. **plus-lighter 合成**【S】
   - 只适合**窗口**：深色、模糊的封面背景上，文字像"发光"一样叠加，接近 AM。
   - **悬浮窗不能用**：浅色桌面上会糊成一片。
   - Metal 做法：混合因子 one/one，预乘 alpha。
7. **TTML 语义**【S–M，3–5 天】
   - 对"每首歌合成一份 TTML"直接有用。要让 Lyrimuse 生成的 TTML 能被 AMLL 系解析器读懂：
     - 每个 `<p>` 必须带 `itunes:key`；
     - 译文和音译用 `head/iTunesMetadata` 侧车，或行内 `x-translation` / `x-roman`；
     - 背景人声用 `x-bg`；
     - 对唱用 `ttm:agent`，并注意"切换即翻转"的推导规则。
   - 逐词音译的 IoU 对齐（2ms 快速通道，IoU ≥0.1），可以直接作为聚合管线里"把 A 源的音译挂到 B 源的音节上"的一个基础算子。
8. **展示期时间轴优化**【S】
   - `tryAdvanceStartTime`（600/400/30%）和 `cleanUnintentionalOverlaps`（100ms/10%）应当放在**渲染器的时间线准备阶段**，不要写进存储的 TTML，好让 TTML 保持源数据语义。
9. **间奏点公式**【S】：可以作为新管线间奏点的初始参数。
10. **性能做法**：
    - 只有当前行需要逐帧更新遮罩，非当前行用终态快照；
    - 模糊半径量化后缓存；
    - overscan 外不画；
    - 静态背景烘焙一次。

    换到 Metal：一帧一次或少数几次 draw，加实例缓冲。

### 6.2 不建议移植的内容

- **背景**：静态模糊太弱。应参考 AMLL 上游的 MeshGradientRenderer、Isolation，或者 Lyrimuse 自己的 AMBackdrop，后者已经对着 AM 拟合过。
- **宿主页覆盖**：紫色辉光、`#CDCDCD`、0.88 这些都不要照搬。
- **为了和 Chromium 逐字节一致而保留的 JS 怪癖**：toFixed 舍入、`String.includes("")`、队列参数从不清空、页面可见性桥接。

### 6.3 工作量与许可证

**工作量**【推断】：只取引擎和效果规格，在 Swift/Metal 里重写，预计 3–4 周。

| 模块 | 预计 |
|---|---|
| 时间线、布局、弹簧 | 1 周 |
| 遮罩、强调、模糊的着色器 | 1.5 周 |
| 换行和分词 | 0.5 周 |
| TTML 读写 | 0.5 周 |

**许可证约束**：

- 直接翻译 Kotlin 代码，会让这些 Swift 文件变成 AGPL-3.0-only，见 §1。
- 本库的 127 个测试和 golden 值可以作为**行为规格**。建议在 Swift 里按公式重新生成断言，不要复制测试代码。

---

## 7. 关键代码索引

permalink 前缀：`https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/`

| 主题 | 位置 | permalink |
|---|---|---|
| 符号级来源映射与 13 条平台差异 | `docs/AMLL_NATIVE_TRANSLATION.md:127` | [L127](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/docs/AMLL_NATIVE_TRANSLATION.md#L127) |
| 弹簧闭式解 | `P/AmllSpring.kt:189` | [L189](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllSpring.kt#L189) |
| 弹簧状态机与排队参数怪癖 | `P/AmllSpring.kt:96` | [L96](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllSpring.kt#L96) |
| 间奏判定 | `P/AmllPlayerEngine.kt:256` | [L256](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L256) |
| 按行间隔取弹簧参数 | `P/AmllPlayerEngine.kt:297` | [L297](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L297) |
| 组透明度 | `P/AmllPlayerEngine.kt:358` | [L358](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L358) |
| 模糊阶梯 | `P/AmllPlayerEngine.kt:411` | [L411](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L411) |
| 对齐位置与 overscan | `P/AmllPlayerEngine.kt:433` | [L433](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L433) |
| 布局目标 | `P/AmllPlayerEngine.kt:522` | [L522](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L522) |
| 逐行错开 | `P/AmllPlayerEngine.kt:660` | [L660](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L660) |
| 缩放 97/75 与背景滑动 ±80 | `P/AmllPlayerEngine.kt:702` | [L702](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L702) |
| 跨边界才重算 | `P/AmllPlayerEngine.kt:898` | [L898](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L898) |
| 弹簧默认参数 | `P/AmllPlayerEngine.kt:1170` | [L1170](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L1170) |
| 引擎常量表 | `P/AmllPlayerEngine.kt:1224` | [L1224](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L1224) |
| 渲染常量（32 帧、0.5em、换行罚分） | `P/AmllWordRenderer.kt:78` | [L78](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L78) |
| 宿主紫色辉光 | `P/AmllWordRenderer.kt:161` | [L161](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L161) |
| 遮罩 alpha 目标值 | `P/AmllWordRenderer.kt:375` | [L375](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L375) |
| 遮罩 alpha 平滑（50/7） | `P/AmllWordRenderer.kt:395` | [L395](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L395) |
| 宿主覆盖 1.0/0.14 | `P/AmllWordRenderer.kt:418` | [L418](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L418) |
| 整行遮罩时间轴 | `P/AmllWordRenderer.kt:559` | [L559](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L559) |
| 强调帧计算 | `P/AmllWordRenderer.kt:754` | [L754](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L754) |
| 强调缓动 | `P/AmllWordRenderer.kt:858` | [L858](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L858) |
| 原子化与 CJK 拆分 | `P/AmllWordRenderer.kt:913` | [L913](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L913) |
| 避头尾合并 | `P/AmllWordRenderer.kt:1030` | [L1030](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L1030) |
| 平衡换行动态规划 | `P/AmllWordRenderer.kt:1063` | [L1063](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L1063) |
| 逐字行 composable 与逐 grapheme 测量 | `P/AmllWordRenderer.kt:1264` | [L1264](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L1264) |
| 每原子一个 Canvas | `P/AmllWordRenderer.kt:1908` | [L1908](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L1908) |
| 宿主阴影配方 | `P/AmllWordRenderer.kt:2253` | [L2253](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L2253) |
| 逐字形变换与辉光 | `P/AmllWordRenderer.kt:2341` | [L2341](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L2341) |
| saveLayer + DstIn 遮罩 | `P/AmllWordRenderer.kt:2583` | [L2583](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L2583) |
| 普通上浮 | `P/AmllWordRenderer.kt:2643` | [L2643](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L2643) |
| 强调触发条件 | `P/AmllWordRenderer.kt:2776` | [L2776](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L2776) |
| 交互常量 | `P/AmllLyricViewport.kt:109` | [L109](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricViewport.kt#L109) |
| 惯性滚动 | `P/AmllLyricViewport.kt:321` | [L321](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricViewport.kt#L321) |
| 每帧只写变化值 | `P/AmllLyricViewport.kt:590` | [L590](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricViewport.kt#L590) |
| 弹簧帧循环 | `P/AmllLyricViewport.kt:775` | [L775](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricViewport.kt#L775) |
| plus-lighter | `P/AmllLyricViewport.kt:907` | [L907](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricViewport.kt#L907) |
| 组层（位移、透明度、模糊） | `P/AmllLyricViewport.kt:1499` | [L1499](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricViewport.kt#L1499) |
| 背景人声结构 | `P/AmllLyricViewport.kt:1591` | [L1591](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricViewport.kt#L1591) |
| 对唱 15% 留白 | `P/AmllLyricViewport.kt:1800` | [L1800](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricViewport.kt#L1800) |
| 译文行 | `P/AmllLyricViewport.kt:1821` | [L1821](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricViewport.kt#L1821) |
| 间奏点视觉 | `P/AmllLyricViewport.kt:1955` | [L1955](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricViewport.kt#L1955) |
| 模糊 effect 缓存 | `P/AmllGroupPresentationState.kt:154` | [L154](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllGroupPresentationState.kt#L154) |
| 文档构建与源选择 | `P/AmllLyricModel.kt:164` | [L164](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricModel.kt#L164) |
| 6 步优化器 | `P/AmllLyricModel.kt:264` | [L264](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricModel.kt#L264) |
| 响应式字号与视觉参数 | `P/AmllLyricModel.kt:386` | [L386](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricModel.kt#L386) |
| 非刻意重叠裁剪 | `P/AmllLyricModel.kt:605` | [L605](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricModel.kt#L605) |
| 行起点提前 | `P/AmllLyricModel.kt:633` | [L633](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricModel.kt#L633) |
| 译文 850ms 最近邻 | `P/AmllLyricModel.kt:728` | [L728](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricModel.kt#L728) |
| 背景参数（桌面/Android） | `P/AmllBackground.kt:115` | [L115](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllBackground.kt#L115) |
| 背景层叠 | `P/AmllBackground.kt:147` | [L147](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllBackground.kt#L147) |
| 1/4 分辨率烘焙 | `P/AmllBackground.kt:361` | [L361](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllBackground.kt#L361) |
| 400ms 交叉淡入淡出 | `P/AmllBackground.kt:505` | [L505](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllBackground.kt#L505) |
| CJK 判定范围 | `P/AmllTextSegmentation.kt:205` | [L205](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllTextSegmentation.kt#L205) |
| iOS CFStringTokenizer 分词 | `amll-compose/src/iosMain/.../AmllTextSegmentation.ios.kt:34` | [L34](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/iosMain/kotlin/com/leejlredstar/amll/compose/AmllTextSegmentation.ios.kt#L34) |
| LRC 解析 | `P/lyric/LyricParser.kt:92` | [L92](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/LyricParser.kt#L92) |
| YRC 解析 | `P/lyric/LyricParser.kt:173` | [L173](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/LyricParser.kt#L173) |
| YRC 相对时间启发式 | `P/lyric/LyricParser.kt:252` | [L252](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/LyricParser.kt#L252) |
| TTML 入口与限制 | `P/lyric/TtmlLyricParser.kt:32` | [L32](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/TtmlLyricParser.kt#L32) |
| iTunesMetadata 侧车 | `P/lyric/TtmlLyricParser.kt:142` | [L142](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/TtmlLyricParser.kt#L142) |
| 缺 itunes:key 即丢行 | `P/lyric/TtmlLyricParser.kt:245` | [L245](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/TtmlLyricParser.kt#L245) |
| agent 对唱推导 | `P/lyric/TtmlLyricParser.kt:566` | [L566](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/TtmlLyricParser.kt#L566) |
| 罗马音 IoU 对齐 | `P/lyric/TtmlLyricParser.kt:672` | [L672](https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/TtmlLyricParser.kt#L672) |

---

## 8. 未能确定 / 待验证

- **宿主页**：RedefineNCM 宿主的 `player.html` 和 `style.css` 已从其仓库删除，只能在其历史提交里恢复（`d3cfaf1…`），本次没有调研。凡标为"宿主覆盖"的数值，来源都是本库的注释和代码。
- **译文透明度**：译文行是不透明 `#E1E1E1`（代码），还是 0.3 alpha（上游 CSS 和本库文档的说法），没有截图无法判断实际观感。
- **README 的插值说法**：README 称视口会对 100ms 采样做插值，库内没有找到对应代码。宿主侧是否做了外推，没有核实。
- **上游 0.5.2 原文**：手边的上游克隆是 0.7.2，0.5.2 的原文只能通过 CHANGELOG 和本库的逐符号注释间接确认。§4.3 列的差异来自 CHANGELOG，加上 0.7.2 源码的对照。
- **AM 的真实行为**：例如唱过的行是否保持上浮、背景人声的透明度，本库和 Lyrimuse 的基准都没有给出直接的录屏证据。
- **运行时性能**：每原子一个 Canvas、每词一层 saveLayer、每字形每帧画阴影，这些在长歌词或 120Hz 下的实际帧耗时，没有跑过。
