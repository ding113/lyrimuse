# amll-dev/applemusic-like-lyrics（AMLL）研究笔记

> **依据**：浅克隆后静态阅读源码、测试和文档。没有运行任何构建、测试或播放器，也没有调用 api.amll.dev。
>
> **标注**：
> - **[码]**：已在源码中逐行核实；
> - **[推]**：根据代码结构、注释或公式推断，没有实测；
> - **[未]**：无法确定。
>
> **行号**：都指下文 SHA。permalink 前缀为 `https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/`。
>
> **对照基准**：`../00-baseline.md`（下称"基线"）§2 的 Apple Music 拟合参数，以及 `../01-apple-music-native.md`（下称"AM 取证"）。

---

## 1. 基本信息

| 项 | 内容 |
|---|---|
| URL | https://github.com/amll-dev/applemusic-like-lyrics |
| 完整 SHA | `4d8e0270e95c49cb061599de9d08ecf93c0147eb` |
| 最近提交 | 2026-11-28 08:34:58 +0600，Naju，"fix(core): stop word animations on disabled lines once they are back at rest (#653)"。浅克隆里只有这一个提交 |
| 许可证 | 全仓库都是 **AGPL-3.0-only**：根 `LICENSE`，以及各包 `package.json` 的 `"license"` 字段 |
| 技术栈 | TypeScript monorepo（pnpm + nx + tsdown），各包如下：<br>• `core`（框架无关）：歌词组件用 DOM + CSS + Web Animations API，背景用 WebGL1/GLSL，另有一个 Pixi.js v7 背景<br>• `react` / `vue`：绑定<br>• `react-full`：完整播放页 UI，React + jotai<br>• `lyric`：多格式解析<br>• `ttml`：TTML 解析与生成<br>• `docs`：Astro Starlight 文档站，即 amll.dev<br>• `playground/*`：调试页 |
| 规模（行） | 源码：<br>• `core/src` 15 190，其中歌词播放器 7 263、背景 5 977、工具 1 414<br>• `lyric/src` 2 844<br>• `ttml/src` 2 928<br>• `react-full/src` 5 085<br>• `react/src` 670，`vue/src` 587<br>测试约 8 100（`core/test` 4 104、`lyric/test` 1 732、`ttml/tests` 1 797、`react-full/test` 469）<br>文档源码 4 228，另有 md/mdx 正文 |
| 版本 | core / react / vue 0.7.2，react-full 0.6.0，lyric 1.1.0，ttml 1.0.1 |
| 定位 | README 的说法："aims to look similar to iPad version of Apple Music"，但"目标不是完全模仿"。`core` 的类注释是"尽可能贴切 Apple Music for iPad 的歌词效果设计"（`packages/core/src/lyric-player/dom/index.ts:62`） |
| 维护状态 | README 顶部挂着"Looking for Maintainers"，只有一名活跃维护者。CHANGELOG 的贡献者名单里有 "Claude Opus 5"（`packages/core/CHANGELOG.md`），说明有 AI 参与写代码 |
| 生态 | AMLL Player 已于 2026-04 剥离到独立仓库 `amll-dev/amll-player`（`packages/docs/src/content/docs/guides/overview/eco.md`）。**本仓库不含取词或选源逻辑**。<br>配套项目：TTML 逐字词库 `amll-ttml-db`（CC0），以及 HTTP API `api.amll.dev`（本仓库只有它的文档） |

**许可证对 GPL-3.0 项目移植的含义**

1. **能不能并入**：能。GPLv3 §13 与 AGPLv3 §13 互相允许把 GPLv3 作品和 AGPLv3 作品合成一个整体并分发。
   - Lyrimuse 自己的部分仍按 GPL-3.0；
   - 移植进来的部分仍按 AGPL-3.0；
   - **AGPL §13 的网络交互条款会作用于整个组合**：凡是让用户通过网络与程序交互的功能，都要提供对应源码。Lyrimuse 是本地 macOS 应用，平时触发不到；以后如果做网页遥控、远程 UI 之类的功能，就要注意。
2. **翻译也算衍生**：把 TS 逐行翻成 Swift 或 Go，仍然是衍生作品，必须保留 AGPL 版权声明，并写进 `THIRD_PARTY_LICENSES`。
3. **建议做法**：常数、阈值、曲线形状、算法思路本身不受版权保护。只借思路和参数、自己重写，是最稳妥的；需要逐行搬的部分，单独放文件，加 AGPL 头。
4. **子组件来源**（来源许可证需单独确认）：
   - 弹簧解算器：`packages/core/src/utils/spring.ts:4` 注明 "MIT License github.com/pushkine/" [码]；
   - 取色：移植自 Storyteller-Studios/Impressionist（MIT），见 `packages/core/src/bg-render/palette/index.ts:5`、`auto.ts:5` [码]；
   - Isolation 着色器：移植自 "Storyteller-Studios/Cirrus' IsolationEffect"（`isolation.frag.glsl:1`），**原许可证未核** [未]；
   - QRC 加解密：迁移自 apoint123/qrc-decoder（`packages/lyric/src/formats/eqrc/index.ts:9`），**原许可证未核** [未]；
   - 测试夹具 `packages/ttml/tests/fixtures/apple-music-duet.ttml` 里是 Apple Music 的真实歌词正文，**不要拷贝**。

---

## 2. 渲染管线

### 2.1 架构 [码]

**逻辑与渲染分离**：抽象基类 `LyricPlayerBase`（`base/index.ts:86`）不碰 DOM 绘制，只负责编排下面这些纯逻辑模块，每个模块都输出可复用的快照或差量：

| 模块 | 位置 | 职责 |
|---|---|---|
| `TimelineController` | `base/timeline.ts:196` | 按播放时间推导"播放行 / 高亮行 / 滚动锚 / 间奏 / 曲末"，返回 `TimelineDiff` |
| `LayoutCalculator` | `base/layout.ts:153` | 行高前缀和，算出每行的目标 y、是否在视口内、间奏点和底栏的位置 |
| `FocusController` | `base/focus.ts:38` | 对齐焦点状态机，目标是行、间奏点或底栏；用户滚动期间冻结 |
| `ScrollInteractionEngine` | `base/scroll.ts:37` | 处理触摸、滚轮和惯性 |
| `SeekDetector` | `base/seek-detector.ts:36` | 自动判断一次进度变化是不是跳转 |
| `InterludeDotsBase` | `base/interlude-dots.ts:102` | 间奏点编排，输出快照，再交给子类渲染 |
| `getPosYSpringPolicy` | `base/spring.ts:27` | 纵向弹簧的参数策略 |
| `LayoutReasonStrategyMap` | `base/consts.ts:87` | 按排版原因决定三件事：是否错开、是否重置间奏、是否瞬移 |

子类 `DomLyricPlayer`（`dom/index.ts:64`）只实现 `buildLyricGroups`、`createInterludeDots`、`createBottomLine`，以及每帧的 `update` 和 `commitChanges`。

**这套"逻辑基类 + 渲染子类"的切法，可以直接当 Lyrimuse 统一管线的骨架**：时间线、排版、焦点、滚动共用一份，窗口用 Metal 画，悬浮窗另写一个渲染器。

**DOM 结构**（基于 `dom/lyric-group.ts`、`dom/lyric-line.ts`、`styles/lyric-player.module.css`）

```
div.amll-lyric-player.dom   (mix-blend-mode: plus-lighter; contain: strict; line-height 1.2)
├─ div.interludeDots > span×3                      ← 间奏点；transform: translate + scale
├─ div.lyricLineWrapper.bottomLineWrapper          ← 底栏（作者信息等）
└─ div.lyricLineWrapper[.isDuetWrapper]            ← 每"组"一个：translateY(posY 弹簧) / opacity / filter: blur(px)
   ├─ [div.bgWrapper.bgWrapperTop]                 ← 背景人声早于主句时放在上方
   ├─ div.lyricLine[.lyricDuetLine][.gradientMask] ← scale(97%↔100% 弹簧)，transform-origin 左（对唱为右）
   │  ├─ div.lyricMainLine[.lyricMainLineBright]   ← 亮层：逐词 mask（激活时 opacity 1）
   │  │  └─ span.emphasizeWrapper                  ← 一个"中间无空格"的词块（拉丁音节合并）
   │  │     └─ span（音节；mask-image + WAAPI mask-position；float 动画）
   │  │        ├─ [span.rubyWord > span×n]         ← Ruby 注音（0.5em，位于上方）
   │  │        ├─ 文本 | [长音强调时：每个字素一个 span]
   │  │        └─ [span.romanWord]                 ← 逐字音译（0.5em，位于下方，随 mask 一起扫）
   │  ├─ div.lyricSubLine                          ← 整行译文
   │  ├─ div.lyricSubLine                          ← 整行音译
   │  └─ div.lyricMainLineDim                      ← 亮层的克隆：去掉 mask，绝对定位，opacity 0.2；只在焦点 ±2 行内存在
   └─ [div.bgWrapper > div.lyricLine.lyricBgLine]  ← 背景人声在主句之后
```

### 2.2 帧循环与时钟 [码]

**宿主驱动**：每帧 rAF 里调两次（文档 `guides/component/sequence.md`）：

- `setCurrentTime(Math.round(audio.currentTime*1000))`，传**媒体时钟**；
- `update(delta)`，传**墙钟**的帧间隔。

文档明确说不要用 `timeupdate`。React 绑定自带一个 rAF 循环调 `update(time-lastTime)`（`packages/react/src/lyric-player.tsx:261-279`），`currentTime` 从 props 进来。

**`setCurrentTime` 的处理**（`base/index.ts:643-724`）

1. 先过 `SeekDetector`，判断是不是跳转（规则见下）。
2. 再进 `TimelineController.sync`，得到一份 diff。
3. 只有 diff 不为空时，才依次：启用或停用歌词组、更新弹簧参数、调 `calcLayout`。

**`SeekDetector` 的判定**（`base/seek-detector.ts:13-23,57-97`）

| 情况 | 判定 |
|---|---|
| 进度倒退 | 一律算跳转 |
| 播放中 | 媒体时钟推进量 − 墙钟推进量 > `max(150ms, 0.5 × 墙钟推进量)` 时算跳转；墙钟推进量最多按 800ms 计 |
| 暂停中 | 前进超过 150ms 算跳转 |

**`update(delta)`**

- `delta` 先钳到 100ms 以内（`MAX_FRAME_DELTA`，`base/consts.ts:136`）。
- 弹簧用**解析解**推进（`utils/spring.ts:141-176`）。目标值变化时，用数值导数取出当前速度（`utils/derivative.ts`，h=0.001），再重新求解，所以速度是连续的。
- `commitChanges` 只在值变化超过阈值时才写样式：位移 0.001px、透明度 0.05、模糊 0.05px、缩放 0.0001（`dom/lyric-group.ts:175-232`、`dom/lyric-line.ts:246-254`）。

**逐字动画不进帧循环**

- 遮罩扫光、上浮、强调都是暂停状态下预建好的 `Animation` 对象（WAAPI）。
- 某行被启用时，执行一次 `a.currentTime = now − lineStart; a.play()`（`dom/lyric-line.ts:116-144`），之后交给浏览器文档时间轴（墙钟）推进。
- **只在跳转或行启用时重新对表**。`playbackRate` 恒为 1，所以**不支持倍速**：文档 `seeking.md` 明说"逐字遮罩恒以 1 倍速推进"。

**时钟对比**

- 和 Lyrimuse 一样，都是"装一次动画，交给渲染端插值"；
- 不同在于 AMLL 的行级弹簧每帧在 JS 里推进；
- AM 取证推测 Apple 用 CADisplayLink 逐帧驱动。

**其他时钟**

- 间奏点：每次推送进度都 `syncClock(mediaTime)` 对齐到媒体时间，两次推送之间按 delta 插值（`base/index.ts:669`、`interlude-dots.ts:304-336`）。
- 背景渲染器：各自跑 rAF，带 FPS 上限：`frameTime += frameDelta × flowSpeed`。

### 2.3 排版与分词（含 CJK）[码]

**字号与行高**

- 默认字号 `max(max(5vh, 2.5vw), 12px)`，视口 ≤768px 时为 `max(8vw, 12px)`；行高 1.2（`styles/index.css:14-27`）。
- react-full 有 7 档预设，从 `max(max(2.5vh,1.25vw),10px)` 到 `max(max(8vh,4vw),20px)`，默认 5vh；字重 600（`react-full/src/components/PrebuiltLyricPlayer/index.tsx:345-361`、`states/configAtoms.ts:204`）。

**分词**：`chunkAndSplitLyricWords`（`utils/lyric-split-words.ts:16-169`）

- 中间没有空格的非 CJK 音节，例如 `" su"` + `"gar"`，合成一个词块，这样换行和强调都把它当一个词；
- CJK 字、空格、带 ruby 的词不参与合并；
- 多字 CJK 词条在没有逐字音译时，**拆成单字并平分时长**（`:136-147`）；
- 带空格的词条按空格切开，时长按字符数比例分配；
- 罗马音按空格切开后，数量相同就按下标一一分配。

**`isCJK` 判定**：`/^[\p{Unified_Ideograph}ࠀ-鿼]+$/u`（`utils/is-cjk.ts:1-3`）。

- 区间 U+0800–U+9FFC 也包括印地文、泰文等文字，但**不含**韩文音节（U+AC00 起）。
- 推断的后果：泰文、天城文会按 CJK 处理，即逐字拆分、无长度门槛的强调；韩文会像拉丁文一样合并 [推]。

**平衡换行**：`calcBalancedBreaks`（`utils/lyric-line-break.ts:43-145`）

- DP 最小化 Σ(容器宽 W − 行宽 w)²。**末行也算在内**，所以效果是"各行等长"，相当于 `text-wrap: balance`。
- 词界用 `Intl.Segmenter` 的 word 粒度（`base/line.ts:31-43`）。
- 断点代价：

| 断点位置 | 代价 |
|---|---|
| 标点之后 | 奖励 −(0.6W)² |
| 空格之后 | 奖励 −(0.4W)² |
| CJK 词界 | 惩罚 (0.15W)² |
| 词中 | 惩罚 (0.5W)² |
| 单个超宽词独占一行 | 溢出² × 1000 |

- 断点处插入 `<br>`。逐行歌词先用 canvas `measureText` 测宽，再按 Range 实测宽度校准（`utils/line-balancer.ts:23-300`）。

### 2.4 逐效果实现

#### 逐字填色（mask 软边扫光）[码]

**遮罩图**

- 每个音节 span 有一张 `mask-image: linear-gradient(to right, 亮 L%, 暗 R%)`（`dom/animation/mask/utils.ts:4-16`）。
- 遮罩图宽 = `(2 + f/W) × 100%`，其中 W 是含 padding 的词宽，f 是羽化宽度。
- 排列为"全亮段 W + 羽化 f + 全暗段 W"；`mask-position` 从 `−(W+f)`（全暗）走到 0（全亮）。

**羽化宽度**

- `f = 词盒高度 × wordFadeWidth`，默认 0.5（`base/index.ts:284,351`；`animator-web.ts:76`）。
- 注释的说法：iPad 版 AM 取 0.5，Android 版 AM 取 1。
- 按行高 1.2em 换算，约 0.6em，**与词宽无关** [推]。

**一条贯穿整行的虚拟扫描头**（`animator-web.ts:123-293`）

- 每个词的动画时长都等于整行时长：从行首到 max(词末, 行末)。
- 关键帧按"同一个扫描头"推导：
  - 唱到第 j 个词时，头部匀速移动该词的宽度；
  - 第一个词额外 +1.5f，最后一个词额外 +0.5f，让软边完整进场、完整出场；
  - **词与词之间的空隙里，头部停住**；
  - 越过左右边界时补插折点，关键帧之间线性插值。
- 结果是软边可以跨在两个词的交界上，视觉上是一条连续的行级渐变。这与 AM 取证的 `LineProgressGradientLayer` 加羽化参数的思路一致。
- 带 ruby 时，主音节宽度按 ruby 字数平分，每段用该 ruby 的时间（`:202-258`）。注释自己承认这是缺陷保留功能。
- 浏览器不支持 `mask-image` 时，退回 `calc()` 加 CSS 变量 `--amll-player-time`，每帧写一次（`animator-calc.ts`、`dom/index.ts:227-232`）。

**明暗分层**：`LineBrightness`（`dom/line-brightness.ts:23-411`；CSS 在 `lyric-player.module.css:47-56,153-184`）

- 逐词 mask 的色标是固定的：亮 α=1、暗 α=0.4（`.lyricMainLineBright` / `.gradientMask`）。
- 整行的明暗由两层的 opacity 交叉淡入完成：
  - 亮层：原件，带 mask；
  - 暗层：克隆件，无 mask，静息态 opacity 0.2；
  - 两层都是 `mix-blend-mode: plus-lighter`，叠加结果是 opacity 的线性组合，**全部由合成器完成，不必逐帧重栅格化渐变**。
- 时序：
  - 进入激活：亮层 0→1，暗层 0.2→0，0.3s；
  - 退出激活：0.45s ease-out，副本至少保留 500ms（`BRIGHTNESS_SETTLE_MS`）；
  - 冷启动（行被直接激活，事先没建副本）：用 WAAPI 补一段 300ms ease-out（`:122-148`）。
- 副本只在焦点行和高亮行的 ±2 行内存在（`base/index.ts:59,955-962`）。窗口外的行由整行 `--bright/dark-mask-alpha: 0.2` 呈现同样的静息外观。

**最终可见亮度**

| 部分 | 计算 | 结果 |
|---|---|---|
| 当前行已唱 | 1 × 组透明度 0.85 | 0.85 |
| 当前行未唱 | 0.4 × 0.85 | 0.34 |
| 非当前行 | 整行 | 0.2 |

全部是 plus-lighter 叠加在背景上。组透明度见 `base/index.ts:1053-1055`：高亮行 0.85，其余 1；纯逐行歌词的非当前行为 0.2。

#### 字符抬升 [码]

**普通音节**：`createFloatAnimation`（`dom/animation/float/index.ts:36-63`）

| 参数 | 值 |
|---|---|
| 位移 | `translateY 0 → −0.05em`，背景人声为 −0.1em |
| 缓动 | `ease-out` |
| 时长 | `max(1000ms, 词长)` |
| 起点 | 音节起点，`delay = 词起 − 行起` |
| 合成 | `composite:"add"`，`fill:"both"` |

- 按 CSS ease-out 的贝塞尔曲线估算：1s 的词大约 0.34s 到一半、0.74s 到九成 [推]。
- 基线 AM 拟合是 0.06em、弹簧 ω=3.65 ζ=0.9，约 0.44s 到一半、0.93s 到九成。

**行被停用时**（`dom/lyric-line.ts:146-188`）

- 已经开始的上浮动画以 `playbackRate=-1` **原速沉回 0**。所以唱过的行最终停在基线位置，不保持浮起，这一点和基线不同。
- 还没开始的动画直接停下并归零。

#### 长音强调（放大 / 辉光 / 额外上浮 / 横向散开）[码]

**触发条件**：`LyricLineBase.shouldEmphasize`（`base/line.ts:80-88`）

| 文字 | 条件 |
|---|---|
| 非 CJK | 时长 ≥1000ms，且 trim 后 1 < 长度 ≤ 7 |
| CJK | 只要单字时长 ≥1000ms，**不限长度** |

- 拉丁词先按词块合并，再用合并后的整词判断（`dom/lyric-line.ts:416-435`）。测试覆盖：`forever` 命中、`somebody` 不命中、999ms 不命中（`core/test/lyric-line-emphasize.test.ts`）。
- 命中的词按字素拆成 span（`Intl.Segmenter` grapheme 粒度，`dom/lyric-line.ts:345-365`），不再挂普通上浮。

**参数计算**：`calculateEmphasizeParams`（`dom/animation/emphasize/index.ts:105-145`）

```
du = max(1000, 时长)
amount = du/2000 → (>1 ? √ : ³) × 0.6
blur   = du/3000 → (>1 ? √ : ³) × 0.5
行尾词（isLastWord）：amount ×1.6，blur ×1.5，du ×1.2
amount ≤ 1.2，blur ≤ 0.8
```

**逐字形错开**：第 i 个字形延迟 `de + du/2.5/字数 × i`，整体铺开 40% 的时长（`:94`）。有 ruby 时用 ruby 字数代替字形数。

**辉光与放大关键帧**（`:149-172`）

- 32 个关键帧，时长 du，`composite:replace`。
- 曲线 e(x)：前半程用 `bezier(0.2,0.4,0.58,1)` 升到 1，后半程用 `1−bezier(0.3,0,0.58,1)` 回落，**峰值在中点**。
- 每个关键帧的取值：
  - `scale(1 + 0.1·amount·e)`；
  - `translate(−0.03·amount·(n/2−i)·e em, −0.025·amount·e em)`：字形以词中心向两侧散开，模拟互相推挤；
  - `text-shadow: 0 0 min(0.3, 0.3·blur)em rgba(255,255,255, e·blur)`。

**额外上浮**（`:174-189,221-242`）

- `translateY(−(sin(πx)·0.05 + x·0.05) em)`，时长 du×1.4，`composite:add`；背景人声 ×2。
- 先冲到约 0.078em，最后停在 0.05em。

**按时长展开的峰值**（非行尾词，按上式计算）

| 时长 | 1s | 1.5s | 2s | 3s | 4s | 6s |
|---|---|---|---|---|---|---|
| AMLL 峰值放大 | +0.75% | +2.5% | +6.0% | +7.3% | +8.5% | +10.4% |
| AMLL 辉光 α | 0.019 | 0.063 | 0.15 | 0.50 | 0.58 | 0.71 |
| 基线 AM 拟合放大 `min(7%, 2%+1.1%·s)` | 3.1% | 3.65% | 4.2% | 5.3% | 6.4% | 7% |

基线 AM 拟合的辉光恒为 0.55。

**收尾（deglow）**：行被停用时，过了峰值的继续前进，没过峰值的倒放。速率取 `max(1, 剩余/250ms)`，保证 ≤250ms 内回到原状（`dom/lyric-line.ts:20,174-183`）。

#### 换行滚动（弹簧参数、逐行错开）[码]

**对齐位置**

- 目标行的**中心**对齐到容器高度 `alignPosition` 处。
- 代码初值是 0.35（`base/index.ts:120-124`），但 `setAlignPosition` 的注释写的是默认 0.5，Vue 绑定的默认也是 0.5，两处不一致 [码]。
- react-full 的设置：横屏时对齐到封面中心；竖屏时 `top` 锚点、0.1（`PrebuiltLyricPlayer/index.tsx:655-713`）。

**滚动锚**（`base/timeline.ts:392-474`）

- `scrollToIndex` = 当前高亮行里索引最小的那一行，**只在有新行开始时更新**。
- 一行唱完后不熄灭，一直高亮到下一行开始。CHANGELOG 0.6.0 说这和 AM 的行为一致。

**纵向弹簧策略**（`base/spring.ts:1-78`，默认参数在 `base/index.ts:182-201`）

| 场景 | 参数 | ω₀ | ζ |
|---|---|---|---|
| 跳转 / 间奏 / 首句 / 末句（慢速） | m=0.9 k=90 c=15 | 10.0 rad/s | 0.83 |
| 曲末（中速） | m=0.9 k=140 c=22 | 12.5 | 0.98 |
| 正常换句 | 行间隔钳到 [100, 800]ms，`r=(1−(t−100)/700)^0.2`，`k=170+50r`，`c=2.2√k` | 13.7–15.6 | 1.16 |

- 正常换句的 ζ=1.16 大于 1，代码对 ζ≥1 一律走**临界阻尼**的解析式（`utils/spring.ts:153-160`）。
- 行间隔 ≥800ms 时 k=170，到 95% 约 0.35s [推，按公式估算]。
- 其余弹簧：
  - 行缩放：m=2 k=100 c=25，ω₀=7.07、ζ=0.88；
  - 背景人声缩放：m=1 k=50 c=20，ζ=1.41，同样走临界阻尼；
  - 横向弹簧已废弃。

**和基线的对比**

- 基线 AM 拟合的"波浪弹簧"是 response 0.62、ζ 0.84，即 ω₀=10.13；
- AMLL 的**慢速档**（ω₀=10.0，ζ=0.83）几乎与之一模一样，但 AMLL 只在跳转和间奏时用它；
- 正常换句时，AMLL 用更快、无过冲的临界阻尼。

**逐行错开**（`base/index.ts:967-998`）

- 规则：
  1. 从视口顶端第一行可见的行开始，延迟逐行累加，基础步长 `baseDelay` 为 50ms；
  2. 从焦点行起，每过一行步长 ×1/1.05；
  3. 延迟没有上限；
  4. 作用于 posY 和背景人声的弹簧目标，**不作用于缩放**。
- 例子：焦点行上方有 3 行时，各行起步为 0 / 50 / 100 / 焦点 150 / 200 / 248 / 293 / 336ms……
- 和基线的差别：基线是"距视口顶的距离 ÷ 3em × 50ms，封顶 400ms"。AMLL 一行约 2em（行高 1.2em 加 padding 0.8em），相当于基线的 1.5 倍密度 [推]。

**按排版原因关闭错开**（`base/consts.ts:87-129`）

| 原因 | 行为 |
|---|---|
| 跳转、重建、resize、配置变化、滚轮、开始交互 | 关闭错开 |
| 跳转、重建 | 额外重置间奏点 |
| 连续触摸滑动 | 瞬移，不走弹簧 |

**入场**：载入歌词时，每组从 `2 × window.innerHeight` 处用慢弹簧飞入（`dom/lyric-group.ts:34`；`consts.ts:113` 的注释）。

#### 景深（模糊 / 透明度 / 缩放随距离）[码]

**模糊**（`base/index.ts:1065-1087`，`dom/lyric-group.ts:189-193`）

- 公式：模糊 = `1 + 距离` 像素，**单位是 px，不随字号变化**，封顶 5px。
- 距离的取法：
  - 下方（还没唱到）：`index − 最后一行高亮`，d=1/2/3/≥4 对应 2/3/4/5px；
  - 上方（唱过的）：`scrollTo − index + 1`，d=1/2/≥3 对应 3/4/5px。
- 不模糊的情况：当前焦点行、高亮行、视口外的行、触摸滑动期间。
- 视口宽度 ≤1024px 时 ×0.8。
- 过渡用 CSS `filter 0.4s ease`（`.lyricLineWrapper`）。
- 鼠标悬停在播放器上时，所有行的模糊都取消（`lyric-player.module.css:344-348`，`!important`）。
- 对照基线公式 `字号×(0.023/0.036+0.019|d|)`：在 48px 字号下，下方为 2.0/2.9/3.8/4.7px，上方为 2.6/3.5/4.5/5.4px，**数值几乎一致** [推，按公式计算]。

**透明度**

- **没有随距离变化**：非当前行恒为 0.2，由文字自身的 alpha 呈现；当前行组透明度 0.85，见上文。
- 组透明度只用来剔除视口外的行（设为 0），过渡为 CSS `opacity 0.4s ease`。
- `hidePassedLines` 打开时，唱过的行设为 1e-4（`base/index.ts:1036-1056`）。

**缩放**

- 播放中，非当前行 97%，当前行 100%；暂停时全部 100%（`base/group.ts:102-137`）。
- 背景人声非激活时 75%。
- `transform-origin` 为左，对唱行为右。
- 这与 AM 取证里的 `deselectedTransform` 对应。

#### 背景（技术、参数、换歌过渡）[码]

共 4 个渲染器，都由 `BackgroundRender` 包装（`bg-render/index.ts:20-89`）。基类 `BaseRenderer` 的默认值是渲染比例 0.75、流速 1（`bg-render/base.ts:73-74`）；抽象类注释里写的"流速默认 8、比例 0.5、30 FPS"与代码不符。playground 和文档示例用的是流速 0.2、60 FPS（`playground/core/src/stores/player.ts:84-86`）。

**1. MeshGradientRenderer**（默认，WebGL1，`mesh-renderer/index.ts`）

注释称"此渲染**应该是** Apple Music 使用的背景渲染方式了"，参考 movingparts.io/gradient-meshes（`:1-6`）。这是推测，没有给出证据。

- **封面处理**（`:1190-1269`）：
  1. `createImageBitmap` 缩到 32×32；
  2. 每个像素依次做：对比度 0.4 → 饱和度 3.0（灰度权重 0.3/0.59/0.11）→ 对比度 1.7 → 亮度 ×0.75；
  3. 半径 2 的方框模糊，跑 4 遍（`img.ts:1`）；
  4. 上传为纹理，LINEAR 过滤，MIRRORED_REPEAT 环绕。
- **网格**：双三次 Hermite 曲面片网格 `BHPMesh`（`:321-633`）。
  - 控制点：80% 的概率用 6 套预设之一（5×5 或 4×4，`cp-presets.ts:38`），20% 的概率随机生成 6×6（`cp-generate.ts:150-211`），细分 50（`:775-810`）。
  - **控制点颜色从未设置，恒为白**：颜色全部来自封面纹理，网格只负责扭曲 UV。
  - **网格是静态的**，不随时间扭曲。
- **片元着色器**（`mesh.frag.glsl:21-49`）：
  - UV 以 (0.2, 0.2) 为轴心旋转，再平移 +0.5，角度为 `(frameTime/10000 + 音量)·2` rad，即 0.2 rad/s × 流速：流速 1 时一圈约 31s，流速 0.2 时约 157s；
  - 低频音量会缩放 UV（"鼓点"效果），`setLowFreqVolume(v)` 内部会除以 10；
  - 暗角：`0.6 + 0.4·smoothstep(0.8, 0.3, 距中心)`；
  - 抖动：Jimenez 交错梯度噪声，±0.5/255，用来去色带。
- **顶点着色器**：按宽高比把 [−1,1] 的网格拉伸到铺满（`mesh.vert.glsl`）。
- **换封面**（`:955-1001`）：
  - 每张封面一个状态 `{mesh, texture, alpha}`；
  - 新状态的 alpha 每毫秒 +1/500，显示为 `easeInOutSine(clamp01(alpha))`，即 **0.5s 正弦缓动叠加淡入**；
  - 新状态画在旧状态上，旧状态保留到新状态 alpha ≥1.1 才释放，**中途不发暗**；
  - 每个状态先渲染到 FBO，再带 alpha 合成到屏幕；
  - 封面变为空时，所有状态以同样速率淡出；
  - 默认 60 FPS（`:696`）；静态模式下过渡完成后停止渲染。

**2. PixiRenderer**（Pixi v7，`pixi-renderer.ts:19-272`）

- **结构**：4 份封面精灵，**先合成、后整体滤镜**。
- **4 份副本的尺寸**：maxSize 的 √2、0.8、0.5、0.25 倍。
- **4 份副本的运动**（`:65-89`）：
  - 转速依次为 +1/1000、−1/500、+1/1000、−1/750 rad/帧单位，约等于 0.06/0.12/0.06/0.08 rad/s，周期约 105/52/105/79s [推：按 Pixi v7 ticker 的 delta 语义，1 = 1/60s]；
  - s3 沿对角线摆动 ±W/4，周期约 140s；s4 小幅偏移。
- **滤镜链**（`:123-178`）：
  - 模糊 5、10、20、40、80，短边 >768 时加 160，短边 >1536 时加 320；
  - 饱和度 1.2、亮度 0.6、对比度 0.3；
  - 再模糊 5；
  - 两个 BulgePinch（半径为长短边均值，强度 1），中心随机取 (0.25,1)+(0.75,0) 或镜像组合。
- **换封面**：新旧容器 alpha 各按 ±delta/60 变化，约 1s 线性交叉淡入，中途**会发暗**；30 FPS。
- **和 AM 的关系**：结构上最接近 AM 取证里"3 份模型旋转、合成后两遍高斯"的做法。

**3. IsolationRenderer** 和 **4. TitaniumRenderer**：纯程序化，**不像 AM**，可以跳过。

- Isolation（`isolation/`）：
  - 取色：从封面取 4 个主色，在 k-means 与八叉树两种结果里按色彩分散度择优，见 `palette/auto.ts`；
  - 混色：在 OkLab 空间做四点渐变，噪声驱动渐变轴转动，叠正弦扭曲。随机参数为：频率 4.5–5.5、幅度 22–29、速度 0.65–0.85（方向随机）、倾角 −5°±6°（`isolation/index.ts:223-240`）；
  - 换封面：调色板 1000ms smoothstep 过渡；30 FPS。
- Titanium：
  - 画面："金属流沙"，调色板 1400ms 余弦过渡，锋线迁移 2000ms quintic 过渡；
  - **`setHasLyric(true)` 会让背景收敛**：亮度 ×0.86，并做色调映射，保证白字可读性（`titanium.frag.glsl:228,258,262`；`titanium/index.ts:591-595`）。

**react-full 的可读性处理**：`DitherScrim`（`react-full/src/layout/dither-scrim.tsx:5-65`）

- 从 60% 高度开始向下压暗，底部 alpha 为 0x1a/255（约 0.1）；
- 每行 alpha 做随机舍入，用来打散 8-bit 合成产生的横向色带。

#### 间奏点 [码]

**判定**：间奏 = 此前所有行的最大结束时间到下一行开始时间的空隙，≥**7000ms** 才算（`base/timeline.ts:6,611-641`）。只有这段时间里没有任何高亮行时，焦点才交给间奏点。

**编排参数**（`base/interlude-dots.ts:54-89`）

| 阶段 | 参数 |
|---|---|
| 入场等待 | 500ms；第一句之前为 0 |
| 容器淡入 | 180ms，`bezier(0.59,0.02,0.07,1)` |
| 三颗点淡入 | 各 750ms，依次错开 80ms，曲线 t²，合计 910ms |
| 呼吸 | 缩放 1↔1.25，周期 = 主体时长 / floor(主体时长/4000)，约 4s，曲线见 `breathingProgress`（`:586-593`） |
| 点亮 | 点的亮度 0.2→0.9，`bezier(0.56,0.01,0.45,1)`；段长 = round((主体+750)/3)；第三颗只点到一部分，剩下的在退场时 750ms 内补满 |
| 退场（共 1000ms） | 先 750ms 放大到 1.25（`bezier(0.14,0.06,0.25,1)`），再 250ms 缩到 0.4（`bezier(0.29,0.03,1,0.38)`）；最后 250ms 淡出（`bezier(0.43,0.08,0.83,0.31)`） |
| 中途取消 | 150ms 淡出 |
| 降级 | 主体 <3000ms：不呼吸，三点常亮；主体 <910ms：不显示 |

**布局**

- 尺寸：点径 0.3em，间距 0.18em，容器高 `clamp(0.5em,1vh,3em)`（`lyric-player.module.css:258-279`）。
- 间奏点上下各留 0.4em。
- 后一行是对唱行时，间奏点右对齐（`base/index.ts:888-941`）。

#### 对唱 / 背景人声 / 译文 / 罗马音的排布 [码]

**对唱**

- 只要整首歌里有一行对唱，就给整个播放器加 `.hasDuetLine`：
  - 普通行 `padding-right: 15%`；
  - 对唱行 `padding-left: 15%`，并且右对齐，`transform-origin` 取右（`lyric-player.module.css:313-333`）。
- 左右声部的判定见 §3.2 的 TTML agent 交替逻辑。

**背景人声**（`dom/lyric-group.ts:125-232`、`base/group.ts:64-100`）

- 外观：字号 0.7em（`--amll-lp-bg-line-scale`，最小 10px），opacity 0.4。
- 位置：起唱早于主句就放在上方，否则放在下方（`isBgFirst`，可以强制后置）。
- 未激活且在播放时：
  - `position:absolute; top:100%`，**不占版面**；
  - opacity 0，`bgSlideY = ±80`，即 translateY ±80% 行高、scale 0.8。
- 激活或暂停时：变为 `position: relative`，**撑开版面**；尺寸变化经 ResizeObserver 触发重排，后面的行被弹簧推开。
- 背景人声的上浮和强调幅度 ×2。
- 与 AM 取证里的 `backgroundVocalsDeselectedTransform` 对应。

**译文和整行音译**

- 都是静态文本 `div.lyricSubLine`：0.5em（最小 10px），行高 1.5em，opacity 0.3（`:186-195`），过渡 `opacity 0.2s 0.25s`。
- 不扫光，但跟着行一起缩放、模糊。
- 一个小毛病：当前行的组透明度是 0.85，所以当前行的译文实际是 0.3×0.85=0.255，反而比非当前行的译文（0.3）略暗 [码，观感未实测]。
- 译文和音译可以对调位置：react-full 的 `enableLyricSwapTransRomanLine`。

**逐字音译**：`span.romanWord`（0.5em）放在音节 span 内部、文字下方，所以随同一张 mask 一起扫光、一起上浮。

**Ruby**：`span.rubyWord`（0.5em）放在上方，各段带自己的时间（`dom/lyric-line.ts:309-341`）。

#### 对齐方式与交互 [码]

**对齐**

- 只有**左对齐**，对唱行右对齐（`.lyricLineWrapper { align-items:flex-start }`）。
- 核心没有居中模式。

**用户滚动**（`base/scroll.ts`）

| 输入 | 处理 |
|---|---|
| 触摸 | 位移超过 10px 才算滑动意图；松手后惯性按每 60fps 帧 ×0.95 衰减，速度 <0.05px/ms 时停止 |
| 滚轮 | 像素模式直接累加，行模式 ×50；150ms 没有新事件就视为结束 |

- 滚动期间冻结对齐焦点；触摸滑动期间不模糊；连续拖动时瞬移，不走弹簧。
- **自动对齐恢复**（CHANGELOG 0.6.0 称这是"使用 Apple Music 的滚动重置逻辑"），要同时满足：
  1. 下一行开始了；
  2. 滚动结束已 ≥500ms；
  3. 目标行在真实视口内（`base/index.ts:697-706`）。
- 跳转时清除滚动位置，触摸滚动的情况除外。

**点击与悬停**

- 点击和右键派发 `line-click` / `line-contextmenu` 事件，组件自己不跳转，由宿主处理（`dom/index.ts:22-106`）。
- 悬停的行背景为 `#fff1`，圆角 0.25em；按下时为 `#ffffff05`（`lyric-player.module.css:1-28`）。对应 AM 取证的 `highlightView*`。

#### 性能手段 [码]

- **虚拟化**：
  - 行离开"视口 ± overscan 300px"后，整个从 DOM 摘除（`dom/lyric-group.ts:43-111`）；
  - 排版判断"在视口内"时，再额外放宽 0.4 倍容器高度的运动缓冲（`base/layout.ts:384-386`）；
  - 词的 DOM 和动画在首次进入范围时才构建。
- **CSS 隔离**：`contain: layout style paint`、`content-visibility: auto`、`will-change: transform`、`backface-visibility: hidden`。
- **WAAPI**：所有逐字效果都用 WAAPI，没有逐帧 JS。
- **亮度副本**只在焦点 ±2 行内存在。
- **mask 签名缓存**（`dom/lyric-line.ts:533-578`）：签名包括词尺寸、时间和容器宽度，不变就不重建。
- **背景**：渲染比例、FPS 上限、静态模式；32² 纹理；页面隐藏时跳过更新。
- **对外说法**：README 称 60FPS 需要主频 ≥3.0GHz 的 CPU，144FPS 需要 ≥4.2GHz；GPU 在 1080p 下要 GTX 10 系，在 4K 下要 RTX 2070。可见 DOM 方案的开销偏高。

---

## 3. 歌词解析与处理

### 3.1 支持格式 [码]

`packages/lyric/src/index.ts`、`packages/docs/src/content/docs/guides/lyric/formats.md`

| 格式 | 解析 | 生成 | 要点 |
|---|---|---|---|
| TTML（AMLL 方言 + Apple Music 方言） | ✓ | ✓ | 由 `packages/ttml` 实现，详见 §3.2 |
| LRC 家族：LRC、LRC A2 `<mm:ss.xx>`、ESLyric、SPL（Salt Player） | ✓（一套解析器） | ✓ | 以 SPL 规范为超集：<br>• 时间戳 `[m{1,3}:s{1,2}(.ms{1,6})]`，秒和毫秒之间也接受 `:`；毫秒按位补零，`.5` 读作 500ms<br>• 同一时间戳的后继行算译文；只有时间戳的行算显式行末<br>• 多时间戳表示重复行；末行没有结束时间时用 `999:59.999`<br>• 整行被括号包住的算背景人声<br>• 支持 `#`、`//` 注释（`lrc/parser.ts:90-551`） |
| YRC（网易云） | ✓ | ✓ | `[行始,行长](词始,词长,0)词`；整行带括号的算背景人声；导出时半角括号改为全角（`yrc.ts:36-140`） |
| QRC（QQ） | ✓ | ✓ | `词(始,长)`；加密 QRC 用自定义 3DES 加 zlib 解密，接口为 `decryptQrcHex` / `encryptQrcHex`（`qrc.ts`、`eqrc/index.ts:108,133`） |
| Lyricify Lines（`.lyl`）、Syllable（`.lys`）、Quick Export（`.lqe`） | ✓ | ✓ | LYS 用属性位 0–8 表示对唱和背景（`lys.ts:33-47`）；LQE = LYS + LRC 译文 + LRC 音译 |
| ASS | ✗ | ✓ | 只能导出，精度为厘秒 |
| **KRC（酷狗）、汽水、网易云/QQ 的 JSON 接口响应** | ✗ | ✗ | **都不支持** |

### 3.2 内部数据模型 [码]

**core 渲染输入** `LyricLine`（`core/src/interfaces.ts:27-65`）

```ts
LyricWord { startTime; endTime; word; romanWord?; obscene?; ruby?: {startTime,endTime,word}[] }
LyricLine { words: LyricWord[]; translatedLyric: string; romanLyric: string;
            startTime; endTime; isBG: boolean; isDuet: boolean }
```

- 背景人声是紧跟主句的独立一行，`isBG=true`。
- 只能放一种译文、一种音译。

**ttml 富模型** `TTMLResult`（`ttml/src/types/index.ts:56-334`）

- `LyricLine`：
  - 标识：`id`（`itunes:key`）、`agentId`、`songPart`、`blockIndex`；
  - 内容：`text`，以及 `words: Syllable[]`。`Syllable` 有 `text`、`startTime`、`endTime`、`endsWithSpace`、`ruby[]`、`obscene`、`emptyBeat`；
  - 副轨：`translations[]` / `romanizations[]`，元素为 `{language, text, words?}`，**允许多语言、逐字译文和逐字音译**；
  - `backgroundVocal`：结构同上，但不能再嵌背景人声。
- `metadata`：
  - `language`、`timingMode`；
  - 多值的 `title[]`、`artist[]`、`album[]`、`isrc[]`、`songwriters[]`；
  - `agents{id: {name, type: person|group|other}}`；
  - `platformIds{ncmMusicId, qqMusicId, spotifyId, appleMusicId}`；
  - `authorIds` / `authorNames`；
  - `rawProperties`。

**TTML 方言**（`ttml/src/parser.ts`、`constants.ts`；文档 `guides/lyric/ttml.md`）

- **命名空间**：
  - `tt`：`http://www.w3.org/ns/ttml`
  - `ttm`：`…#metadata`
  - `itunes`：`http://music.apple.com/lyric-ttml-internal`
  - `tts`：ruby
  - `amll`：`http://www.example.com/ns/amll`
- **根属性**：`xml:lang`、`itunes:timing="Word|Line"`。
- **body 结构**：`<div itunes:song-part|songPart>` 下的 `<p begin end itunes:key ttm:agent>`，以及内部的 `<span begin end>`。
- **行内角色**：`ttm:role` 取 `x-bg` / `x-translation` / `x-roman`。
- **Apple 式 sidecar**：`<iTunesMetadata><translations><translation xml:lang type="subtitle"><text for="L1">`，以及 `<transliterations>`。
  - 支持 `<text>` 里内嵌 `<span ttm:role="x-bg">`；
  - 逐字译文和逐字音译**只能放在 sidecar 里**（`parser.ts:399-479`）。
- **AMLL 扩展**：`amll:meta key value`、`amll:obscene`、`amll:empty-beat`。
- **时间写法**：`[[H:]M:]S(.f)` 或 `Ns`（`:59,481-514`）。**不解析 `dur`** [码]。
- **几处行为**：
  - **没有 `itunes:key` 的 `<p>` 会被丢弃**（`:575-576`），测试没有覆盖这一点；
  - 行时间会扩展到覆盖它的所有词和背景人声（`:692-725`）；
  - 逐行歌词会补一个占位词（`:727-744`）；
  - 多个空白压成一个，用 `endsWithSpace` 标记词后的空格；
  - 背景人声首尾的半角和全角括号会被去掉（`:1001-1019`）。
- **生成器**（`ttml/src/generator.ts`）：
  - 只要有一行缺 id，就整体重编为 `L1…`；agent 默认 `v1`；
  - 时间格式为 `m:ss.fff`，不到一分钟时为 `s.fff`；
  - 逐字译文和音译强制放进 sidecar；
  - 背景人声导出时补回括号；
  - `<body dur>` 取最晚的结束时间（`:85-118,389-460,695-711`）。

**TTML → core 的转换**：`toAmllLyrics`（`ttml/src/utils/amll-converter.ts:24-196`）

- **对唱，AM 风格**（`:112-142`）：
  - `type=group` 的 agent（例如合唱 v1000）**永远在左，也不参与交替**；
  - 第一次遇到的 person 在左，但如果它的类型是 `other`，就放右边；
  - 之后 person agent 每**换一次**就翻转一次左右，同一 agent 保持原侧。
  - 有 Apple Music 的多歌手夹具和快照测试（`ttml/tests/parser.test.ts:620-633`）。
- **译文和音译的选择**：优先取指定语言，没有就取第一条。
- **逐字音译对齐到主音节**：`alignRomanization`（`:198-262`）。
  - 起点相差 ≤2ms，直接配对（快速通道）；
  - 否则按时间区间的交并比取最大者，交并比要 ≥0.1；
  - 搜索游标单调前进。

### 3.3 时间轴修正与归一化 [码]

**core 渲染前处理**：`optimizeLyricLines`（`core/src/utils/optimize-lyric.ts:312-336`），以下步骤默认全开，按顺序执行：

1. `normalizeSpaces`：连续空白压成一个。
2. `resetLineTimestamps`：行时间改为"首词起 → 末词止"。如果只有一个 0–0 的词，就反过来把行时间写进这个词。
3. `convertExcessiveBackgroundLines`：首行、连续多行背景人声都降级为主句。
4. `syncMainAndBackgroundLines`：主句和背景人声取时间的并集。
5. `sortLyricLines`：按开始时间稳定排序，背景人声跟着主句走。
6. `cleanUnintentionalOverlaps`：处理相邻行的时间重叠（`:149-189`）：
   - 重叠 ≥500ms，视为有意，保留；
   - 重叠在 100–500ms 之间，且大于下一行时长的 10%，也视为有意；
   - 其余视为无意，把上一行的结束时间截到下一行开始处；
   - 会继续往后检查连续重叠的行。
7. `tryAdvanceStartTime`：让行提前开始，也就是提前高亮和滚动（`:194-287`）：
   - 与上一行之间有空隙：最多提前 600ms，不早于上一组的结束时间；
   - 与上一行有重叠：提前 400ms；重叠不足 400ms 时，提前重叠时长的 70%，不早于上一行的开始时间。

**校验**：`assertValidLyricTimestamps`（`core/src/utils/validate-lyric.ts:37-58`）。时间戳不是有限的非负数，或者开始晚于结束，**直接抛错**，没有降级处理。

**逐字 / 逐行的判定**：所有行的词数都 ≤1，才按逐行歌词处理（`base/lyric-data-manager.ts:108-127`）。

**不雅词掩码**：`amll:obscene` 标记的词，可以全掩，或者保留首尾字符（`:129-159`）。

### 3.4 歌词来源、获取、选择、合并

**本仓库的代码里没有多源聚合**：

- playground 只读本地文件或一个 URL，按扩展名选择解析器（`playground/core/src/lib/parse-lyric.ts:64-171`）[码]；
- AMLL Player 已经移出本仓库 [码，见 `eco.md`]，它有没有选源逻辑 [未]。

**文档描述的 AMLL TTML API**（`docs/src/content/docs/reference/http-api/{overview,native,lrclib}.mdx`，只有文档，服务端代码不在本仓库）

- 基础地址 `https://api.amll.dev`，CORS 全开，**单 IP 限速 50 次/秒**，超出返回 429。
- `GET /v1/lyrics/search`：
  - 按 `musicName` / `artistName` / `albumName` 做**模糊包含**匹配，多个条件之间是 AND；
  - `lyricText` 是全文检索；只传 `q` 时做全局模糊匹配；
  - 按相关性排序，同分时按时间降序、再按 id 升序。
- `GET /v1/lyrics/get`：
  - 参数优先级：`id` > `filename` > 平台 ID。平台 ID 包括 `ncmMusicId`、`qqMusicId`、`appleMusicId`、`spotifyId`、`isrc`，多个时取**交集**，并只返回最新的一条；
  - 用 `id` 或 `filename` 取到的内容**永久不变**，可以长期缓存；
  - 用平台 ID 取到的内容会随词库更新而变化。
- `GET /v1/lrclib/{search,get,get/{id}}`：兼容 LrcLib 协议。
  - `get` 必须传 `track_name` 和 `artist_name`，**不接受时长参数**；
  - 返回的 `duration` 是歌词里最晚的时间戳，不是音频长度；
  - 名称字段只返回第一个值。
- 返回的 `SongItem` 里，名称、歌手、专辑、各平台 ID、ISRC 都是**多值数组**。

### 3.5 元数据匹配（含跨语言）

- **代码层面**：没有歌名或歌手归一化、繁简转换、别名学习、时长校验 [码]，因为本仓库根本不做匹配。
- **可借鉴的只有数据面**：
  - TTML 元数据和 API 的 `SongItem` 都把歌名、歌手、专辑存成**多值**数组，可以同时存原文名和译名 [推：词库里是否真有多语言别名未核]；
  - 用 `appleMusicId`、`isrc` 精确命中，可以完全绕开"系统给的是英文歌手名"这类问题 [推]。

### 3.6 缓存与存储格式

- **存储**：词库和交换格式统一用 TTML（AMLL 方言），文件名派生出 53 位 id，内容不可变 [码，文档]。
- **组件内缓存**：只有调色板的 LRU，上限 32 条（`bg-render/palette/index.ts`）[码]。没有歌词缓存。

---

## 4. 与 Apple Music 原生的接近程度

### 4.1 证据

**代码注释和文档里的说法** [码]

- "尽可能贴切 Apple Music for iPad"（`dom/index.ts:62`）。
- 羽化宽度：iPad 版 AM 取 0.5，Android 版 AM 取 1（`base/index.ts:340-353`）。
- "果子……把辉光解释为一种强调（emphasized）效果"（`base/line.ts:72-73`）。
- CHANGELOG 0.6.0："使用 Apple Music 的滚动重置逻辑"（#617）；"播放完毕的行不再熄灭……和 Apple Music 的行为保持一致"（#594）。
- 对唱判定标为"Apple Music 风格"（`amll-converter.ts:123`）；网格背景"**应该是** Apple Music 使用的"（推测）。

**全仓库没有任何录屏拟合或实测数据**。参数看起来都是手调的。

**与 AM 取证的结构对应**（[推]：只按名称和功能对应）

| AM 取证里的名字 | AMLL 中的对应 |
|---|---|
| 四级图层 Line / Word / Syllable / Glyph | 行 div / 词块 span / 音节 span / 强调时的字素 span |
| `LineProgressGradientLayer`、`lineProgressionGradientFeather` | 整行虚拟扫描头 + 恒定羽化 f |
| `deselectedTransform` | 非当前行缩到 97% |
| `lineBlurEnabled`、`filters.gaussianBlur`、`colorBrightness` | CSS `blur` 加文字 alpha |
| `syllableLift` | 上浮 0.05em |
| `emphasizingScaleRange`、`glowColor/Radius/Range`、`deglowAnimator` | scale、白色 text-shadow、≤250ms 收尾 |
| `maxSelectedLines` | 多行同时高亮 |
| `backgroundVocalsDeselectedTransform` | 背景人声 ±80% 位移、0.8 缩放、0 透明度 |
| `instrumentalBreakCountdownDotCount` | 3 颗间奏点 |
| `highlightView*` | 悬停背景与圆角 |
| `vocalGroupWidthCoefficient` | 对唱的 15% 内缩 |
| 日志 "line is not completely visible … animating to it instead" | 恢复自动对齐前检查目标行是否在视口内 |
| 日志"时间源修正小于 0.5s 时忽略" | `SeekDetector` 容差 `max(150ms, 0.5×Δ)`，判定规则不同 |
| `animationHeadstart` | 首词额外 +1.5f，接近"提前起扫"的效果 |
| 背景："3 份模型旋转 + 随时间的网格扭曲 + 两遍高斯 + 白黑遮罩 + 着色器内过渡" | Mesh：**静态**网格扭曲 + UV 旋转 + 预模糊的 32² 封面 + 叠加过渡<br>Pixi：4 份旋转副本，先合成再模糊<br>**两者各对一半** |

### 4.2 与基准参数的异同（数值见 §2.4）

**相同或接近**

- 波浪弹簧：慢速档 ω₀=10.0、ζ=0.83，与基线 10.13、0.84 几乎相同，但 AMLL 只在跳转和间奏时使用。
- 错开步长都是 50ms。
- 模糊的像素值：在 48px 左右的字号下几乎一致。
- 对唱内缩都是 15%。
- 换背景都约 0.5s。
- 强调门槛相同：≥1s、2–7 个字母、音节先合并再判断。
- 都会逐字形错开。

**不同**

- 正常换句：AMLL 用 ω₀≈13.7 的临界阻尼，基线是 ω₀=10.13、ζ=0.84。
- 透明度：AMLL 不随距离变化，恒为 0.2；基线 0.22–0.56 随距离递减。
- 模糊：AMLL 按 px 计，不随字号缩放。
- 抬升：AMLL 是 ease-out，行结束后沉回原位；基线是弹簧，唱过的行保持浮起。
- 强调曲线：AMLL 峰值在中点；基线是前 55% 升、70% 之后回落，辉光在 80% 处最亮。
- 强调幅度：AMLL 在 1–1.5s 时偏弱，≥3s 时偏强；辉光在 2s 以下几乎不可见，基线恒为 0.55。
- CJK：AMLL 也做强调，基线不做。
- AMLL 有字形横向散开和"行尾词加强"，基线没有。
- AMLL 不支持倍速。

### 4.3 评分：**4 / 5**

分项为：结构与行为 4.5，参数保真 3，背景 3。

- **加分**：
  - 结构上与 AM 取证逐项对得上，覆盖了绝大多数行为语义：行级羽化扫光、加法合成、景深、缩放、逐字形强调与收尾、背景人声的进出、多行高亮、间奏点、AM 式对唱判定、AM 的 TTML sidecar 方言；
  - 多个关键数值与 Lyrimuse 的拟合值重合。
- **扣分**：
  - 所有参数都是手调，没有测量依据；
  - 几处行为与基准相反或不同：抬升沉回、透明度不分层、正常换句弹簧、CJK 强调；
  - 默认背景是"猜测的网格"，不是 AM 的三模型加两遍高斯，也没有随时间的网格扭曲。

---

## 5. 与 Lyrimuse 现有管线的对比

### 5.1 渲染：逐效果

| 效果 | AMLL | Lyrimuse 窗口 | Lyrimuse 悬浮窗 | 结论 |
|---|---|---|---|---|
| 时钟 | 宿主每帧推送媒体时间；弹簧逐帧 JS 推进；逐字效果用 WAAPI，只在跳转或启用时对表；带自动跳转判定 | 事件驱动，CA 一次装好动画；偏差 >250ms 时重装 | 同左 | AMLL 的"时间线差量 + 跳转判定"值得借鉴；它不支持倍速，Lyrimuse 支持 |
| 逐字填色 | 每个音节一张 mask，但由**整行一条扫描头**统一驱动；羽化恒定约 0.6em；词间停顿；亮 1 / 暗 0.4 | 每个 token 一条软边，过渡带每侧 8% 词宽，各自线性扫过 | 整行一条硬边竖线 | AMLL 的"行级扫描头 + 恒定羽化"更接近 AM 的 `LineProgressGradientLayer` |
| 明暗切换 | 亮层与暗层副本 plus-lighter 交叉淡入：进 0.3s，出 0.45s | 唱过和未唱两色，当前行可选跟随封面 | 位图互补裁剪 | AMLL 的分层思路，在 Metal 里就是一个 mix 系数 |
| 抬升 | 0.05em，ease-out，时长 max(1s, 词长)；行结束后**沉回** | 0.06em 弹簧，唱过的行保持浮起 | 无 | 两者行为相反，需要以 AM 录屏为准 |
| 长音强调 | 放大、白色辉光、额外上浮、横向散开；铺开 40% 时长；峰值在中点；行尾词加强；CJK 也做 | 放大、辉光（预模糊遮罩）、额外上浮；逐字形错开；不含 CJK | 无 | 门槛一致；曲线和幅度不同；散开和行尾加强可选借鉴 |
| 换句滚动 | 弹簧随行间隔调参（临界阻尼，ω₀ 13.7–15.6），跳转和间奏用 ω₀=10、ζ=0.83；50ms 逐行递增，焦点下方 ×1/1.05；按原因关闭错开 | 弹簧 ω₀=10.13、ζ=0.84；按距离 ÷ 3em × 50ms，封顶 400ms；部分情况整页滚动 | 两格换句，默认关闭 | AMLL 的"原因 → 策略"表可直接借鉴 |
| 景深 | 模糊 1+d px（2–5）；文字 alpha 恒为 0.2；非当前行缩到 97%；悬停时全部去模糊 | 透明度按距离分 4 档，模糊随字号缩放；悬停行完全清晰 | 无 | 缩放是 Lyrimuse 没有的；模糊像素值相近 |
| 背景 | Mesh：32² 封面、静态 Hermite 网格、UV 旋转、暗角、抖动，0.5s 叠加过渡；Pixi：4 份副本先合成后模糊；另有两种程序化背景 | 128² 烘焙，3 份副本慢转（先模糊后叠），0.5s 视图交叉淡入 | 无封面背景 | 都没完全贴合 AM；AMLL 的 Hermite 网格和抖动可以用来补 `meshWarp` |
| 间奏点 | 间奏 ≥7s；三点依次点亮，4s 呼吸，退场先胀后缩，有完整贝塞尔参数 | 逐颗点亮、同步呼吸；滚动规则以 ≥6s 为间奏 | 无 | AMLL 的编排更细，可以整套借鉴 |
| 对唱 | 15% 内缩，右对齐 | `min(15% 列宽, 4×字号)` | 按 side 内缩 | 一致 |
| 背景人声 | 0.7em，α0.4；不激活时不占版面、隐藏，激活后撑开版面；上浮 ×2 | 0.61×，α0.6，不抬升 | 不渲染 | AMLL 的"激活时撑开"更接近 AM |
| 译文 / 音译 | 静态 0.5em、α0.3；逐字音译放在音节内部，随 mask 一起扫 | 静态图片，随景深变化；逐词罗马音带填色 | 0.7× / 0.65× 字号 | 相近 |
| 换行 | 平衡换行 DP，结合 `Intl.Segmenter` 词界和 CJK 惩罚 | 未在基线中提到 [未] | `WrapLayoutMath` | 悬浮窗居中时尤其有用 |
| 对齐 | 只有左对齐 | 左对齐 | 居中 / 两格 | — |
| 性能 | DOM 虚拟化、`content-visibility`、WAAPI | CA 图层、私有 `CAFilter` 模糊 | 位图 | Metal 重写后不再适用 |

### 5.2 处理：逐步骤

| 步骤 | AMLL | Lyrimuse |
|---|---|---|
| 来源 | 仓库内无；api.amll.dev 可按平台 ID 或 ISRC 精确获取 | 16 个源并发，带熔断和限流 |
| 格式 | TTML（含 AM sidecar）、LRC 家族（SPL 规则）、YRC、QRC（含解密）、LYS / LYL / LQE；**无 KRC、汽水** | 统一收敛为 YRC 语法缓存；KRC、QRC、TTML 只用于导入导出 |
| 文本卫生 | 只合并空白；去背景人声的括号 | BOM、实体、乱码修复、多编码转码 |
| 译文配对 | TTML 按 `itunes:key` 配对；LRC 按相同时间戳配对 | 内容键 → 兜底 → 700ms 最近邻 |
| 逐字音译 | 按交并比对齐到音节（≥0.1，±2ms 快速通道） | 按 `wordGroups` 分组；覆盖率 <80% 时本地现算 |
| 对唱 | 按 agent 类型和变化交替（AM 风格） | 用 `v1：` 前缀推断 `side` |
| 背景人声 | TTML `x-bg`；YRC、QRC、LRC 整行带括号 | `lyrics_bg` 轨；括号拆分要求逐行和逐字两边对得上 |
| 时间归一化 | 行时间 = 词的跨度；重叠清洗（100 / 500ms / 10%）；提前 600 / 400ms / 70%；非法值抛错 | 三条规则，容差 250ms，不合格就退化成整行匀速扫 |
| 逐字 / 逐行判定 | 所有行词数 ≤1 才算逐行 | 逐字行数 ×2 ≥ 逐行行数 |
| 选择 / 打分 | 无 | 打分、硬拒、批级后处理 |
| 跨语言元数据 | 只有多值元数据，加平台 ID 和 ISRC | 别名学习、三角校验、繁转简搜索词 |
| 存储 | TTML，内容不可变 | `enrich-cache.json` + 正文小文件，YRC 语法 |

---

## 6. 可移植性

### 6.1 渲染（Swift / Metal）

| 项 | 价值 | 工作量 | 方式 |
|---|---|---|---|
| **逻辑核心的拆分**：`TimelineController` 的"高亮持续到下一行开始、滚动锚取最小高亮行、间奏按前缀最大结束时间计算 ≥7s"；`FocusController`；`SeekDetector`；"排版原因 → 策略"表 | 高：统一管线的骨架，窗口和悬浮窗共用 | 2–3 人日 | 按语义重写，参数照抄 |
| **行级扫描头**：词间停顿、首词 +1.5f、末词 +0.5f、恒定羽化 0.5×行高 | 高：直接对应 AM 的 `LineProgressGradientLayer` | Metal 里只要一个 uniform（行内 x 进度）加片元 smoothstep，1–2 人日 | 重写算法 |
| **亮层与暗层**：非当前行 0.2 / 当前行 1 与 0.4，进 0.3s、出 0.45s | 中 | 着色器里一个 mix 系数，0.5 人日 | 参数参考 |
| **强调扩展**：横向散开 0.03·amount·(n/2−i)em、行尾词加强（1.6 / 1.5 / 1.2）、≤250ms 收尾 | 中：可作为 Lyrimuse 拟合版的补充 | 1–2 人日，需重新对照 AM 调参 | 只借思路 |
| **间奏点整套编排**（§2.4 的常数和贝塞尔曲线） | 中 | 1 人日 | 参数参考，自写曲线 |
| **平衡换行 DP**：在 Swift 里用 `NLTokenizer(.word)` 或 `CFStringTokenizer` 求词界 | 中高：悬浮窗居中折行、窗口长句都用得上 | 1–2 人日 | 重写 |
| **背景**：Hermite 网格（6 套预设和随机生成器，细分 50）用来补 AM 的 `meshWarpTimeScale`，但要让控制点随时间动起来；交错梯度噪声抖动去色带 | 中：建议按 AM 取证的结构自写，即 3 个模型、网格扭曲、两遍可分离高斯、饱和度和黑白遮罩、着色器内 `mix` 过渡 | 网格 + 抖动 1–2 人日；完整背景 4–6 人日 | 抖动公式和网格数学可以直接用（Hermite 矩阵是公知数学）；预设数值在 AGPL 下，建议自己重新生成 |
| **背景人声"激活时撑开版面"**：±80% 位移、0.8→1 缩放 | 中 | 1 人日 | 思路 |
| **Titanium 的"有歌词时收敛背景"、`DitherScrim` 随机舍入** | 低–中：窗口背景的可读性 | 0.5 人日 | 思路 |

**不建议移植**：DOM 虚拟化、WAAPI 或 CSS 层的实现细节；Isolation 和 Titanium 渲染器（不像 AM）；Pixi 的滤镜栈（Metal 里应直接写可分离高斯）。

**悬浮窗的"弥散阴影保证可读性"**：AMLL **没有可直接借鉴的东西**。它的文字靠 plus-lighter 叠在深色背景上，而透明窗口里拿不到桌面像素，做不了 plus-lighter。

### 6.2 聚合（Go / Swift）

| 项 | 价值 | 工作量 |
|---|---|---|
| **TTML 合成规范**：根属性 `itunes:timing`；`itunes:key` 统一重编 `L1…`；`ttm:agent` 用 v1 / v2 / v1000，group 类型；逐字译文和音译强制放 sidecar（`iTunesMetadata` translations / transliterations，`type="subtitle"`，`for=`）；背景人声补括号；时间写 `m:ss.fff`；`amll:meta` 键名。作为"每首歌合成一份 TTML"的输出方言，可以与 AMLL 词库、AM 方言双向兼容 | **高** | 1–2 人日（Lyrimuse 已有 `amllttml.go` 解析器） |
| **逐字音译按交并比对齐**（≥0.1，±2ms 快速通道，单调游标），把读音和译文从别的源对齐到主时间轴的音节上 | **高**：正好对应"逐字对齐到一条时间轴"这一步 | 0.5 人日 |
| **AM 风格对唱交替** | 中 | 0.5 人日 |
| **显示层的时间修正**：重叠清洗 100 / 500ms / 10%，提前 600 / 400ms / 70% | 中：可以放在渲染端做，不写进存储 | 0.5 人日 |
| **SPL 解析边界**：同一时间戳算译文；`[m:s:ms]` 写法；毫秒补零；显式行末；`999:59.999` | 中：回归用例 | 0.5 人日 |
| **api.amll.dev 新接口**：按 `appleMusicId`、`isrc`、`ncmMusicId`、`qqMusicId` 精确获取，按 id 永久缓存，单 IP 50 次/秒。能直接绕开跨语言歌手名的问题 | **高**：替换现有的 AMLL 源；现在它要等网易云或 QQ 先给出曲目 ID | 1 人日 |

### 6.3 许可证约束（汇总）

- **全部代码都是 AGPL-3.0-only**：
  - 搬进 GPL-3.0 的 Lyrimuse，法律上可行，依据是 GPLv3 §13；
  - 但组合作品要承担 AGPL §13 的网络条款；
  - 逐行翻译算衍生作品，必须保留 AGPL 声明和归属。
- **推荐做法**：只借**算法思路和数值参数**，参数是事实而不是表达，再用 Swift / Go 自己实现。
- **可单独使用的部分**：弹簧解析解来自 pushkine（MIT）；交错梯度噪声是公开公式。
- **来源未核的部分**：Isolation（Cirrus）和 QRC 解码器的上游许可证未核，不要搬。
- **词库数据**：amll-ttml-db 是 CC0（`eco.md`），通过 API 获取的 TTML 时间轴数据可以自由使用。歌词正文的著作权属于权利人，另当别论。

---

## 7. 关键代码索引

### 渲染：逻辑核心

| 内容 | 位置 |
|---|---|
| 排版策略表 / 帧间隔钳制 | [packages/core/src/lyric-player/base/consts.ts:87](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/consts.ts#L87) / [:136](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/consts.ts#L136) |
| 纵向弹簧策略 | [packages/core/src/lyric-player/base/spring.ts:27](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/spring.ts#L27) |
| 弹簧解析解（ζ≥1 走临界） | [packages/core/src/utils/spring.ts:141](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/spring.ts#L141) |
| 对齐配置 / 各弹簧默认值 | [packages/core/src/lyric-player/base/index.ts:120](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/index.ts#L120) / [:182](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/index.ts#L182) |
| `setCurrentTime` / `syncTime` | [packages/core/src/lyric-player/base/index.ts:643](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/index.ts#L643) / [:661](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/index.ts#L661) |
| 自动对齐恢复条件 | [packages/core/src/lyric-player/base/index.ts:697](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/index.ts#L697) |
| `calcLayout` / 逐行错开 | [packages/core/src/lyric-player/base/index.ts:857](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/index.ts#L857) / [:967](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/index.ts#L967) |
| 组透明度 / 模糊档位 | [packages/core/src/lyric-player/base/index.ts:1036](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/index.ts#L1036) / [:1065](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/index.ts#L1065) |
| 时间线：间奏阈值 / 正常推导 / 跳转推导 / 间奏预计算 | [packages/core/src/lyric-player/base/timeline.ts:6](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/timeline.ts#L6) / [:392](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/timeline.ts#L392) / [:485](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/timeline.ts#L485) / [:611](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/timeline.ts#L611) |
| 排版提交 / 运动缓冲 | [packages/core/src/lyric-player/base/layout.ts:358](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/layout.ts#L358) / [:384](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/layout.ts#L384) |
| 焦点状态机 | [packages/core/src/lyric-player/base/focus.ts:38](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/focus.ts#L38) |
| 滚动常数 / 惯性 / 滚轮 | [packages/core/src/lyric-player/base/scroll.ts:26](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/scroll.ts#L26) / [:247](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/scroll.ts#L247) / [:285](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/scroll.ts#L285) |
| 跳转判定 | [packages/core/src/lyric-player/base/seek-detector.ts:13](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/seek-detector.ts#L13) |
| 间奏点：常数 / 编排 / 呼吸曲线 | [packages/core/src/lyric-player/base/interlude-dots.ts:54](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/interlude-dots.ts#L54) / [:153](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/interlude-dots.ts#L153) / [:586](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/interlude-dots.ts#L586) |
| 缩放 97 / 75 与背景人声位移 | [packages/core/src/lyric-player/base/group.ts:102](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/group.ts#L102) |
| 强调门槛 | [packages/core/src/lyric-player/base/line.ts:80](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/line.ts#L80) |

### 渲染：DOM 实现

| 内容 | 位置 |
|---|---|
| 行启用 / 停用（沉回与收尾） | [packages/core/src/lyric-player/dom/lyric-line.ts:116](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/lyric-line.ts#L116) / [:146](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/lyric-line.ts#L146) |
| 建词 / 强调判定 / 行尾词 | [packages/core/src/lyric-player/dom/lyric-line.ts:309](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/lyric-line.ts#L309) / [:405](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/lyric-line.ts#L405) / [:465](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/lyric-line.ts#L465) |
| 遮罩重建 | [packages/core/src/lyric-player/dom/lyric-line.ts:549](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/lyric-line.ts#L549) |
| 组样式提交（模糊封顶 5、背景人声） | [packages/core/src/lyric-player/dom/lyric-group.ts:175](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/lyric-group.ts#L175) |
| 亮层与暗层 | [packages/core/src/lyric-player/dom/line-brightness.ts:21](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/line-brightness.ts#L21) |
| 上浮动画 | [packages/core/src/lyric-player/dom/animation/float/index.ts:36](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/animation/float/index.ts#L36) |
| 强调：参数 / 辉光关键帧 / 上浮关键帧 | [packages/core/src/lyric-player/dom/animation/emphasize/index.ts:105](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/animation/emphasize/index.ts#L105) / [:149](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/animation/emphasize/index.ts#L149) / [:174](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/animation/emphasize/index.ts#L174) |
| 羽化渐变 | [packages/core/src/lyric-player/dom/animation/mask/utils.ts:4](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/animation/mask/utils.ts#L4) |
| 扫描头关键帧 / 普通词推进 / 折点 | [packages/core/src/lyric-player/dom/animation/mask/animator-web.ts:123](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/animation/mask/animator-web.ts#L123) / [:260](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/animation/mask/animator-web.ts#L260) / [:295](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/animation/mask/animator-web.ts#L295) |
| 样式：组 / 行与 mask 透明度 / 背景人声 / 亮层与暗层 / 副行 / 间奏点 / 对唱 / 悬停 | [packages/core/src/styles/lyric-player.module.css:1](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/styles/lyric-player.module.css#L1) / [:30](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/styles/lyric-player.module.css#L30) / [:137](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/styles/lyric-player.module.css#L137) / [:153](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/styles/lyric-player.module.css#L153) / [:186](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/styles/lyric-player.module.css#L186) / [:258](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/styles/lyric-player.module.css#L258) / [:313](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/styles/lyric-player.module.css#L313) / [:344](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/styles/lyric-player.module.css#L344) |
| 全局字号与 plus-lighter | [packages/core/src/styles/index.css:6](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/styles/index.css#L6) |
| 分词 / CJK 拆字 | [packages/core/src/utils/lyric-split-words.ts:16](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/lyric-split-words.ts#L16) / [:136](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/lyric-split-words.ts#L136) |
| `isCJK` | [packages/core/src/utils/is-cjk.ts:1](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/is-cjk.ts#L1) |
| 平衡换行代价 / DP | [packages/core/src/utils/lyric-line-break.ts:12](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/lyric-line-break.ts#L12) / [:43](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/lyric-line-break.ts#L43) |
| 歌词优化：默认 / 重叠清洗 / 提前开始 | [packages/core/src/utils/optimize-lyric.ts:3](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/optimize-lyric.ts#L3) / [:149](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/optimize-lyric.ts#L149) / [:194](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/optimize-lyric.ts#L194) |

### 背景

| 内容 | 位置 |
|---|---|
| 渲染器基类默认值 | [packages/core/src/bg-render/base.ts:73](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/bg-render/base.ts#L73) |
| Mesh：BHP 网格 / 建状态（细分 50、预设） | [packages/core/src/bg-render/mesh-renderer/index.ts:407](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/bg-render/mesh-renderer/index.ts#L407) / [:775](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/bg-render/mesh-renderer/index.ts#L775) |
| Mesh：过渡与绘制 / 封面调色 | [packages/core/src/bg-render/mesh-renderer/index.ts:955](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/bg-render/mesh-renderer/index.ts#L955) / [:1240](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/bg-render/mesh-renderer/index.ts#L1240) |
| Mesh 片元着色器 | [packages/core/src/bg-render/mesh-renderer/mesh.frag.glsl:21](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/bg-render/mesh-renderer/mesh.frag.glsl#L21) |
| 控制点预设 / 随机生成 | [packages/core/src/bg-render/mesh-renderer/cp-presets.ts:38](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/bg-render/mesh-renderer/cp-presets.ts#L38) / [cp-generate.ts:150](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/bg-render/mesh-renderer/cp-generate.ts#L150) |
| Pixi：转动 / 滤镜链 | [packages/core/src/bg-render/pixi-renderer.ts:32](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/bg-render/pixi-renderer.ts#L32) / [:123](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/bg-render/pixi-renderer.ts#L123) |
| Isolation 着色器 / 随机参数 | [packages/core/src/bg-render/isolation/isolation.frag.glsl:1](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/bg-render/isolation/isolation.frag.glsl#L1) / [isolation/index.ts:223](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/bg-render/isolation/index.ts#L223) |
| Titanium 常数 / 歌词收敛 | [packages/core/src/bg-render/titanium/index.ts:48](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/bg-render/titanium/index.ts#L48) / [:591](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/bg-render/titanium/index.ts#L591) |
| 抖动压暗遮罩 | [packages/react-full/src/layout/dither-scrim.tsx:5](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/react-full/src/layout/dither-scrim.tsx#L5) |

### 绑定与 react-full

| 内容 | 位置 |
|---|---|
| React 绑定的帧循环 | [packages/react/src/lyric-player.tsx:261](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/react/src/lyric-player.tsx#L261) |
| react-full 字号预设 / 对齐逻辑 | [packages/react-full/src/components/PrebuiltLyricPlayer/index.tsx:345](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/react-full/src/components/PrebuiltLyricPlayer/index.tsx#L345) / [:655](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/react-full/src/components/PrebuiltLyricPlayer/index.tsx#L655) |

### 解析与处理

| 内容 | 位置 |
|---|---|
| TTML 解析器 / sidecar / 时间解析 | [packages/ttml/src/parser.ts:56](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L56) / [:399](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L399) / [:481](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L481) |
| 无 key 的 `<p>` 被丢弃 / 背景人声去括号 | [packages/ttml/src/parser.ts:575](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L575) / [:1001](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L1001) |
| TTML 数据模型 | [packages/ttml/src/types/index.ts:81](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/types/index.ts#L81) |
| 对唱交替 / 音译交并比对齐 | [packages/ttml/src/utils/amll-converter.ts:112](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/utils/amll-converter.ts#L112) / [:198](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/utils/amll-converter.ts#L198) |
| TTML 生成：重编 id / 正文 / 时间格式 | [packages/ttml/src/generator.ts:85](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/generator.ts#L85) / [:389](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/generator.ts#L389) / [:695](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/generator.ts#L695) |
| LRC 家族解析器 | [packages/lyric/src/formats/lrc/parser.ts:90](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/lrc/parser.ts#L90) |
| YRC / QRC / LYS 属性位 / 加密 QRC | [packages/lyric/src/formats/yrc.ts:36](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/yrc.ts#L36) / [qrc.ts:22](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/qrc.ts#L22) / [lys.ts:33](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/lys.ts#L33) / [eqrc/index.ts:108](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/eqrc/index.ts#L108) |

### 文档

| 内容 | 位置 |
|---|---|
| 跳转语义 | [packages/docs/src/content/docs/guides/component/seeking.md](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/docs/src/content/docs/guides/component/seeking.md) |
| TTML 格式 | [packages/docs/src/content/docs/guides/lyric/ttml.md](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/docs/src/content/docs/guides/lyric/ttml.md) |
| 各歌词格式 | [packages/docs/src/content/docs/guides/lyric/formats.md](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/docs/src/content/docs/guides/lyric/formats.md) |
| API 概览 / 原生接口 / LrcLib 兼容 | [overview.mdx](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/docs/src/content/docs/reference/http-api/overview.mdx) / [native.mdx](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/docs/src/content/docs/reference/http-api/native.mdx) / [lrclib.mdx](https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/docs/src/content/docs/reference/http-api/lrclib.mdx) |

---

## 8. 未能确定

- **所有观感都没有实测**，因为没有运行任何东西。下面这些都只是按公式或代码推算：羽化约 0.6em、弹簧"到 95% 约 0.35s"、ease-out 的到达时刻、Pixi 的周期。
- **Pixi 的 `delta` 语义**：peer 依赖写的是 `"*"`，按 v7 语义推算，没有确认实际安装的版本。
- **CSS 冲突**：`.lyricMainLine { transition: opacity 0.3s 0.1s }` 与 `.lyricMainLineBright` 的 0.45s 写在同一元素上，按层叠顺序推断后者生效 [推]。
- **上游许可证**：Isolation 着色器上游（Storyteller-Studios/Cirrus）和 QRC 解码上游（apoint123/qrc-decoder）的许可证未核。
- **其他仓库的取源逻辑**：AMLL Player（`amll-dev/amll-player`）和 api.amll.dev 服务端有没有选源、合并或模糊匹配的算法，不在本仓库。API 的"相关性"具体怎么算，未知。
- **词库内容**：amll-ttml-db 里 `musicNames` / `artistNames` 是否真的存了多语言别名，未核。
- **与 AM 的定量差距**：仓库里没有任何测量数据。§4 的异同完全依赖 Lyrimuse 自己的拟合值，以及 AM 取证里的名称对应。
