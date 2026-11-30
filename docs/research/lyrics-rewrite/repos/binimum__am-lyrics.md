# binimum/am-lyrics（`<am-lyrics>` Web Component）研究笔记

> 依据：浅克隆静态阅读，没有运行 npm、构建、测试或任何 provider API。
> 标注：**[码]** = 已在源码中核实；**[推]** = 推断或手算；**[未]** = 无法确定。
> permalink 前缀：`https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/`。

---

## 1. 基本信息

| 项 | 内容 |
|---|---|
| URL | https://github.com/binimum/am-lyrics（npm 包 `@uimaxbai/am-lyrics` 1.9.2） |
| SHA | `7973747756aace31dacef8a37b161e6cbddb403a` |
| 最近提交 | 2026-11-19 22:28 +0000，"docs: add attribution disclaimer"（浅克隆只有一个提交） |
| 许可证 | MPL-2.0（`LICENSE`、`package.json`） |
| 技术栈 | TypeScript + Lit 3 的 Web Component（Shadow DOM）；所有动画都走 WAAPI，在合成器上运行；**没有背景渲染**，组件背景透明（`AmLyrics.styles.ts:65`） |
| 规模 | 核心约 1.1 万行：`AmLyrics.ts` 7959 行、`AmLyrics.styles.ts` 2093、`GoogleService.ts` 329、`LyricMotion.ts` 246、`LyricsSources.ts` 194、`InstrumentalMotion.ts` 149 |
| 定位 | "我对 Apple Music 逐字歌词的实现"。readme 说动画受 YouLy+、AMLL 和 **LyricsBlossom 的 Swift 参考实现**启发；宿主负责推送 `currenttime`，组件自己去各处取歌词 |

**许可证对 GPL-3.0 移植的含义**

- MPL-2.0 是文件级 copyleft，且和 GPL-3.0 兼容（MPL §3.3 Secondary License）：可以把 MPL 文件并入 GPL 项目，整体作为 GPL 发布。
- 但**从 MPL 文件改写、翻译出来的部分仍算该文件的修改**，必须继续以 MPL（可同时 GPL）提供源码，并保留 MPL 声明。
- 实操建议：把移植过来的 Swift 文件单独放，文件头写明 "Portions derived from am-lyrics, MPL-2.0"；只借用参数和思路、完全重写的部分，不受这条约束。
- **另一个风险**：源码注释多处写着从原生 Apple Music 二进制里定位到的 RVA 地址，例如 `LyricMotion.ts:155` "Native whole-word spring: RVA 0x2f4efd, mass 1, stiffness 14, damping 7"，以及 `AmLyrics.ts:3956`、`:6615`。RVA 是 PE 术语，很可能来自 Windows 版 Apple Music [推]。这说明这些常数来自逆向工程。数值本身可以当作"事实"拿来对照，但直接照抄逆向得来的实现细节可能触及 Apple EULA [推，非法律意见]。

---

## 2. 渲染管线

### 2.1 架构 [码]

```
宿主 ──currenttime(ms)/paused──► AmLyrics（LitElement，Shadow DOM）
   fetchLyrics() 瀑布式取词 → lyrics: LyricsLine[]
   render(): .lyrics-container > .lyrics-line > .lyrics-line-container >
              [背景人声（before）] p.main-vocal-container > span.lyrics-word > span.lyrics-syllable-wrap > span.lyrics-syllable (> span.char-motion > span.char)
              [背景人声（after）] [逐行罗马音] [译文]；.lyrics-gap（间奏三点）；footer（来源与词曲作者）
   运动：LyricMotion.ts（弹簧采样 → WAAPI 关键帧）、InstrumentalMotion.ts（间奏）
```

### 2.2 帧循环与时钟 [码]

- **宿主推时间**：宿主以任意频率推 `currentTime`（毫秒）。组件学习推送间隔 `hostCadence`（16–2000ms），并在 `horizon = clamp(2.5 × cadence, 750, 5000)` 毫秒内外推（`AmLyrics.ts:359-368`、`:635-699`）。
- **跳转判定**：
  - 时间倒退超过 32ms，或和预测值偏差超过 500ms（`SEEK_THRESHOLD_MS`），算跳转；
  - 倒退不到 32ms 算小幅修正，忽略；
  - 同一个值重复推送时继续按"仍在走"处理（`:640-672`）。
- **事件表驱动**（`_ensureLineDataCache`，`:4079-4114`）：预先算好整首歌所有"会变的时刻"并排序。
  - 每行：行首 −500 / −350 / 0，行尾 +1 / +201；
  - 每个音节：起点 −500 / −240 / −100 / 0，终点 0 / +1；
  - 每个间奏：起止和退场的几个时刻。
  - JS 只用 setTimeout 醒在"下一个事件"或"外推期满"那一刻（`:375-416`），注释写"Native effects run continuously. JS wakes only at lyric boundaries"。思路和 Lyrimuse 的 `nextChangeMs` 一致，但事件更密。
- **动画对齐**：所有 WAAPI 动画把 `startTime` 锚到 `document.timeline.currentTime − elapsed`，同一帧开始的片段共用一个文档时钟（`:5964-5968`、`:6730-6733`）。
- **暂停冻结**：宿主停推或暂停时，把活动行里的动画全部 pause（`holdPlaybackAnimations`，`:418-453`），恢复时原位 play。
- **回跳动画**：小幅回跳、且新旧活动行有交集时，所有相关动画用 260ms smoothstep 从当前姿态倒回目标时刻，不是瞬间跳过去（`startLineRewind`，`:514-633`）。

### 2.3 排版与分词（含 CJK）[码]

- **分词**：音节以空白结尾，或下一个音节以空白开头时断词（`:4019-4028`）。词长 ≥16 字符或含 CJK 的词允许折行（`allow-break`，`:7602-7606`）。
- **运动模式**（`characterMotionMode`，`:3951-3968`）。注释写"Native constructor RVA 0x2f483c–0x2f48e0 … 0x2f4080 detects Chinese/Japanese; Hangul is not part of that predicate"。
  - 含希伯来、阿拉伯等 RTL 文字（U+0590–08FF）→ `none`，不拆字；
  - 含汉字或假名、且字数 ≥2 → **`rise`**：逐字独立弹簧上浮；
  - 其余文字（**韩文也算在这里**）：非背景人声、词时长 ≥1000ms、字数 ≤7 → **`emphasis`**；
  - 其他情况 → `none`：整词弹簧上浮。
- **重叠判定**：用 `Intl.Segmenter(word)` 算词尾时刻，判断本行与下一行是否"实质重叠"，即本行有 >1 个词的结束晚于下一行开始（`:3970-4008`、`:4057-4063`）。重叠时滚动先停在前一行。
- **RTL**：`dir` 或 RTL 语言让整行 RTL，填色方向随之翻转。

### 2.4 逐效果实现

#### 逐字填色（每词一条共享边缘）[码]

- **结构**：一个词的所有音节和字形共用一条"亮边"（`getWordWipe` / `startWordWipe`，`:5666-5986`）。
  - 每个片段（音节或字形）各有一条 WAAPI 动画，关键帧是这条共享边缘在该片段上的投影；
  - 只在边缘真正穿过片段时移动，并插入精确的穿越时刻；
  - 优先用 `::before` 伪元素 + `mask-position`（`supportsMaskedWipes`），否则退回 `background-position`。
- **软边宽**（`applyWipeShape`，`:5485-5498`，常量在 `:50-53`）：
  - 基础 **0.75em**；
  - 长词加宽：`+ 0.45em × clamp((字数 − 6)/10, 0, 1)`，最宽 1.2em；
  - **CJK 0.3em**。
  - 对比：Lyrimuse 每侧 8% 词宽，YouLy+ 0.88em。
- **进场方式**：没有预填时，软边从词外整段滑入，避免开头几个字形被一闪而过（`:5872-5877`）。
- **预填交接（pre-wipe）**（`:6026-6138`，常量在 `:47-55`）：
  - 条件：上一个词结束后，下一个词在 ≤180ms 内开始；
  - 做法：下一个词提前 `clamp(64 + 9 × 字数, 80, 240)` ms 开始填，但不早于"上一个词结束 −100ms"；
  - 作用：词间短缝不会出现"灭一下"。
- **词重叠**：前一个词的边缘在下一个词开始时就走完（`:5714-5719`）。
- **颜色**：未唱 = 主色 α0.55（`color-mix(…, transparent 45%)`，`styles.ts:11-15`），已唱 = 主色。

#### 字符抬升（整词弹簧）[码]

- **曲线**（`getNormalWordFrames`，`LyricMotion.ts:152-184`）：**质量 1、刚度 14、阻尼 7**，即 ω0 = √14 ≈ 3.742 rad/s、ζ = 7/(2√14) ≈ 0.935。采样 2000ms，共 65 帧，再做误差 ≤0.005px 的 Douglas-Peucker 式精简（`:12-46`）。
- **幅度**：`--char-rise-y: -3px`（`styles.ts:50`），基准字号 34px 时约 0.088em。
- **触发**：词开始时（考虑 500ms 预看）启动（`updateNormalWordMotion`，`AmLyrics.ts:6494-6545`）。
- **静止态**：唱过的词**保持浮起**，退场的行也保持（`styles.ts:689-731`），和 Lyrimuse 一致。

#### 长音强调和 CJK 逐字上浮（`getCharacterFrames`，`LyricMotion.ts:197-246`；调度在 `AmLyrics.ts:6610-6790`）[码]

注释："Timing VM RVA 0x34722d0, emphasis VM 0x34723b0; CJK rise spring mass 1, stiffness 14, damping 7"。

**参数**（d 为词时长，秒；n 为字数）

- `hold = 2d/n`；`response = min(3, d)`；
- `emphasis = clamp(d − 1, 0, 1)`，CJK 为 0；
- 辉光 `glow = 0.45 × clamp((d − 1)/0.5, 0, 1)`，CJK 为 0；
- `spanDuration = max(hold + 2·response, CJK ? 3s : 0)`。

**逐字错开**：第 i 个字晚 `(i+1) × delay` 起动。

- 非 CJK：`delay = min(d/n × 0.35, 350ms)`；
- CJK：`delay = min(d/n × 0.4, 50ms, 200/n ms)`。

**每帧取值**（61 帧）

- 抬升：`0.92 × rise × 上升曲线`。非 CJK 用临界阻尼弹簧 `1 − (1+φ)e^{−φ}`（`φ = 2πt/response`，注释"Native constructor RVA 0x1559b0"）；CJK 用 14/7 弹簧。
- 额外上浮：`−2.25px × emphasis × 包络`，其中包络 = `rise(t) × (1 − rise(t − hold))`。
- 横向散开：`(i − (n−1)/2) × 0.05em × emphasis × 包络`。
- 放大：`1 + 0.1 × emphasis × 包络`。
- 原点：`.char` 为 `50% 80%`，`.char-motion` 包裹层为 `50% 100%`。

**辉光**（`styles.ts:875-904`）：`::after` 复制字形，`text-shadow: 0 0 0.3em 主色`，只动画 opacity：0% → 0，15% → 0.8g，30% → g，60% → 0.3g，100% → 0，时长为 spanDuration。

**手算核对 [推]**

- 包络峰值随 `hold/response = 2/n` 变化。n=5 时峰值约 0.74：
  - d=1.5s：放大约 +3.7%；Lyrimuse 公式 `min(7%, 2% + 1.1%×1.5) = 3.65%`，**几乎相同**；
  - d≥2s：约 +7.4%；Lyrimuse 是 4.2–5.3%，**偏小**。
- 横向散开每格 0.037em，约等于"绕词中心放大"时字形应有的外移量（0.55em 字宽 × 7.4%）。所以它和 Lyrimuse 的"绕整词中心放大"其实是同一件事。
- 逐字错开：d=2s、n=5 时为 140ms 每字；Lyrimuse 公式是 `2s × min(12.5%, 50%/4) = 250ms`，**Lyrimuse 的错开约是它的 1.8 倍**。
- 辉光：持续 spanDuration（例如 d=2s、n=5 为 4.8s），在 30% 处最亮，会延续到词尾之后；Lyrimuse 在 80% 处最亮、到词尾归零。

#### 换行滚动（逐行弹簧，连续重定向）[码]

- **弹簧**（`animateScrollYouLy`，`AmLyrics.ts:5201-5354`）：注释"LyricsBlossom's published line spring: mass 1, stiffness 100, damping 18"，即 ω0 = 10、ζ = 0.9。`createLineSpringFrames` 采样 1.2s，共 97 帧（`LyricMotion.ts:83-125`）。
  - 对比 Lyrimuse：response 0.62 → ω ≈ 10.13，ζ 0.84。**几乎一致**。
- **执行**：先读每行当前**画出来的**姿态（`getComputedStyle().transform` 的 m42）和速度；再一次把 `scrollTop` 设到终点；最后每行起一条从"旧位置 + Δ"弹回 0 的弹簧。
  - 弹簧对初始位置和速度是线性的，所以复用两条单位曲线做线性组合即可（`LyricMotion.ts:107-112`）。
  - **重定向保留速度**：和 Lyrimuse"多笔 additive 叠加"相比，物理上更正确。
- **逐行错开**：`delay = min(4, 沿滚动方向的行数) × 50ms`，即 0 / 50 / 100 / 150 / 200ms（`:5265-5276`）。重定向时保留还没用完的延迟。`line-motion="uniform"` 关闭错开，`"instant"` 直接跳。
  - 对比 Lyrimuse：50ms / 3em，上限 400ms。
- **预测提前**：`lookAhead = clamp(下一行起点 − 本行终点, 350, 500)` ms，用 `now + lookAhead` 选目标行（`:3717-3740`）。目标行提前进入 `pre-active`：去模糊，如果有逐字运动，在 `min(提前量/2, 180ms)` 内完成对焦（`:3773-3797`）。
- **滚动锚**：`--lyrics-scroll-padding-top: 12%`（`styles.ts:59`）；compact 布局 18%，wide 布局 20%（`styles.ts:2011-2035`）。**和 Lyrimuse 的 37% 差别很大**，原因见 §4 [未]。
- **重叠行**：前一行"实质重叠"且主唱还没唱完时，滚动目标留在前一行（`getPrimaryScrollLineIndex`，`:4803-4826`）。

#### 行的活跃期 [码]

- 行保持高亮直到下一行开始，前提是间隔 <7s（`computeLineHighlightEndTime`，`:4170-4207`）；间隔 ≥7s 时到本行结束为止；最后一行再延长 200ms。这是 AM 的"唱完不灭、等下一句"[推]。
- 不重叠的上一行在预测滚动开始时就加 `scroll-exiting` 开始退场：opacity 0.8、近距模糊，过渡时长取滚动时长（`styles.ts:326-336`、`AmLyrics.ts:4848-4856`）。

#### 景深（对称表）[码]

| 距离 | 0–1 | 2 | 3 | ≥4 |
|---|---|---|---|---|
| opacity | 0.8 | 0.7 | 0.58 | 0.46 |
| blur | 0.035em | 0.043em | 0.057em | 0.07em |

- 来源：`styles.ts:438-468`。活动行和 pre-active 行：opacity 1、不模糊。
- 距离只数可见行，收起的间奏不算；最多往两侧各数 3 行（`updatePositionClasses`，`AmLyrics.ts:5365-5399`）。
- 行容器缩放：非活动 0.98，活动 1，`0.5s ease`；原点在左下，右侧演唱者在右下（`styles.ts:187-207`）。
- 屏幕外很远的行不加滤镜（`[data-lyric-viewport='far']`）。用户滚动时全部 opacity 0.8、不模糊。

#### 背景 [码]

- **没有**。组件透明，背景由宿主负责。

#### 间奏点（`InstrumentalMotion.ts`）[码]

- **阈值**：`INSTRUMENTAL_THRESHOLD_MS = 7000`。间隔按"所有人声尾巴"计算，背景人声也算在内（`:22-51`）。
- **呼吸**：scale 在 0.85 ↔ 1.12 之间做余弦往复，半周期 4s；相位对齐到退场时刻（`:65-115`）。
- **入场**：淡入 160ms，放大 400ms，easeOutExpo。
- **退场**：间隔结束前 500ms 开始收起高度（collapse），再往前 350ms 开始退场：先在 35% 处弹到 1.2，再 smoothstep 缩到 0，同时淡出；结束后再留 250ms。
- **点亮**：三点各占 `exitStart/3`，opacity 从 0.25 到 1 逐颗点亮（`:138-147`）。
- **尺寸**：点径 0.4em，点距 0.08em，高度 40px。

#### 对唱、背景人声、译文、罗马音 [码]

- **对唱分侧**（`calculateLineAlignments`，`:2602-2666`）：算法和 YouLy+ 相同。group 放起始侧；person 换人时交替；第一个人是 "other" 类型时从结束侧起；≥85% 的行在结束侧时整体翻转。对侧留 `max(10px, 15%)`（`styles.ts:386-394`）。
- **背景人声**（`styles.ts:216-297`）：
  - 字号 0.65em；已唱色 = 主色 70%，未唱色 = 已唱色 55%；
  - **只在活动行展开**：高度变为最多 8em，`translateY(±6px) scale(0.96)` → 1；进场 650ms，退场 450ms；布局变化交给行弹簧吸收；
  - 放在主唱前还是后，看首个音节谁先开始（`getBackgroundTextPlacement`）。
- **背景人声延续（carry）**（`syncBackgroundCarries`，`:4600-4777`）：上一行的背景人声在主唱结束、下一行开始之后还要唱 ≥800ms，且两行同一侧、同一演唱者、背景人声放在后面时，把它**克隆到下一行上方**继续显示，唱完再淡出。这是本仓库独有的细节。
- **译文、逐行罗马音**：字号 0.6em，罗马音 opacity 0.8，译文 0.5，上边距 0.2em（`styles.ts:1705-1729`）。
- **逐音节罗马音**：作为同一个 syllable-wrap 里的第二行，也带填色（`:7623-7640`），或者在行内单独渲染一行计时罗马音（`renderTimedRomanization`，`:7322` 起）。

#### 对齐、交互、性能 [码]

- **对齐**：默认左对齐；右侧演唱者用 `text-align: end`。
- **交互**：
  - 点击或回车触发 `line-click` 事件，带毫秒时间戳，由宿主负责跳转；
  - 滚轮、触摸进入 user-scrolling，5s 后恢复跟随（`:4920-4946`）；
  - 按下时缩到 0.96；键盘焦点显示圆角 16px 的高亮底面；
  - 可选：`hide-played-lines`、`no-blur`、`reduced-motion`。
- **性能**：
  - 所有运动是预采样的 WAAPI 关键帧，运行时不用 JS 逐帧计算；
  - 弹簧闭式解，不做数值积分；关键帧做误差精简；
  - 帧缓存各上限 32 或 64 条；
  - 动画完成后取消，静止姿态交给 CSS，不留合成层；
  - 屏外很远的行去掉滤镜。

---

## 3. 歌词解析与处理

### 3.1 格式 [码]

- **TTML**（`parseTTML`，`:2709-3069`）：
  - 读 `ttm:agent` 的类型、`songwriter`、`translation/text[for]`、`transliteration/text[for]`（可以逐 span 带时间）、`itunes:key`、lrc.red 内部命名空间的 key 和 songPart、`ttm:role="x-bg"`；
  - 词后面跟着空白文本节点时，在词尾补一个空格；
  - 行按开始时间稳定排序后，再计算对唱侧。
- **其他格式**：
  - KPoe / Lyrics+ JSON：`convertKPoeLyrics`（`:3071-3217`）；
  - LRC：`parseLrcSubtitles`（`:2300-2358`），只支持逐行，最后一行 +5s；
  - Spicy Lyrics JSON：`parseSpicyLyrics`（`LyricsSources.ts:97-194`），Type 为 Syllable / Line / Static，含 Lead / Background / OppositeAligned / TransliteratedText / TranslatedText；
  - lrc.red 的 song.json：优先解析其中的原始 TTML（`source` 字段），没有时用 JSON 里的行（`parseLrcRedJson`，`:2041-2092`）。

### 3.2 内部数据模型（`LyricsSources.ts:1-50`）[码]

```
Syllable   = { text, part(是否词内续接), timestamp(ms), endtime(ms), romanizedText?, lineSynced? }
LyricsLine = { text: Syllable[], background: bool, backgroundText: Syllable[], oppositeTurn: bool, timestamp, endtime,
               isWordSynced?, alignment?: 'start'|'end', songPart?, romanizedText?, translation?, agentId?, direction?: 'ltr'|'rtl' }
LyricsSourceResult = { originalTTML?, lines, source, songwriters?, byModel?, isrc?, metadata?{title,artist,album,durationMs},
                       contributors?, confidence?, matchScore?, matchedBy? }
```

- 时间统一为毫秒。
- 译文和罗马音是**行内字段**，只保留一种语言。
- `originalTTML` 原样保留，供无损下载（组件可以导出 LRC、纯文本、TTML，`:7004-7180`）。

### 3.3 时间轴修正 [码]

- **TTML**：
  - span 缺 begin 或 end 时退回到行的 begin / end；
  - 行的 end 取 `max(p 的 end, 行首, 所有主唱和背景人声音节的 end)`；
  - 没有 span 时整行当作一个 `lineSynced` 音节。
- **KPoe**：
  - 时长为 0 的单音节当作逐行，拉到行尾；
  - 其他时长为 0 的音节（空格、逗号）是瞬时边界，不拉长；
  - 非整数数值视为秒，乘 1000（`toMilliseconds`，`:3219-3230`）。
- **逐音节罗马音分配**（`:2947-3013`）：
  1. 罗马音音节数和主唱音节数相等：按序号对应；
  2. 罗马词数等于词组数：按词组对应；
  3. 罗马词数等于音节数：按音节对应；
  4. CJK：按每组的有效字数，从罗马词序列里依次切片。
- **渲染期的时间修正**：行活跃期延长到下一行（§2.4）；词重叠时提前收边；预填交接。

### 3.4 来源、优先级、选择、合并 [码]

**输入**：`song-title`、`song-artist`、`song-album`、`song-duration`、`isrc`、`music-id`（Apple）、`spotify-id`、`query`、`ttml`。

**瀑布式取词**（`fetchLyrics`，`:980-1225`）：每一步只在"还没有可用逐字"时才执行。

1. **直接给的 `ttml`**：直接用，不发任何请求。
2. **lrc.red**，超时 3s（`:1940-2039`）：
   - 有 ISRC 时取 `lrc.red/s/<ISRC>.song.json`；
   - 否则 `match.json?track&artist&album&duration(秒)`，或 `search.json?q=`，**直接取第一个命中**的 ISRC，再拉 song.json；
   - 结果是逐字、且没有 `byModel` 标记（推测为模型生成的时间轴 [推]）时，**立刻结束**。
3. **元数据补全**（`resolveSongMetadata`，`:1599-1701`）：
   - 把 `query` 按 "标题 - 歌手" 或 "标题 by 歌手" 拆开（`:1861-1893`）；
   - 必要时查 Lyrics+ 曲库 `/v1/songlist/search?q=`，优先选带 Apple Music id 的结果，补齐标题、歌手、专辑、时长、词曲作者、Apple id、ISRC、Spotify id（`:1895-1938`）。
4. **BiniLyrics**（`lyrics-api.binimum.org`）：先按 `?isrc=` 查，再按 `?track&artist&album&duration` 查，取 `results[0].lyricsUrl` 的 TTML（`:2094-2166`）。
5. **Spicy Lyrics**（`:1774-1859`）。确定 Spotify id 的顺序：
   - 组件属性直接给的；
   - binimum 的 ISRC 转换服务 `link.binimum.org/api/v1/isrc/<ISRC>`；
   - Spotify 搜索，`isrc:` 或 `track: artist:`；后者要求 **NFKC 小写后标题完全相等、歌手之一完全相等、时长差 ≤3s**。
   - 拿到 id 后请求 `api.spicylyrics.org/v1/lyrics/<id>`。注意：代码里硬编码了 Spicy 客户端 key 和一个第三方 Spotify token 代理（`:35-38`），**不要照搬**。
6. **Unison**：按 `?isrc&song&artist&album&duration` 查，响应带 `confidence` / `matchScore` / `matchedBy`（`:2489-2600`）。
7. **Lyrics+ / KPoe**（`:2168-2294`）：
   - 4 台服务器打乱后最多试 3 台，请求 `/v2/lyrics/get?title&artist&isrc&album&duration`，拿到 Apple 逐字结果就停；
   - 都没拿到时，再强制问一次 `lyricsplus.binimum.org`；
   - 后端支持的源序常量是 `apple,lyricsplus,musixmatch,spotify,qq,deezer,musixmatch-word`（`:80-81`）。但因为常量里含 `apple`，这个参数实际上不会发出去（`:2193-2195`），用的是服务器默认顺序。
8. **LRCLIB**：只在连逐行都没有时才试。用 `/api/search?q=歌手 标题`，**取第一个带 syncedLyrics 的结果，不检查时长**（`:2364-2435`）。
9. **Genius**：只在什么都没有时才试，纯文本（`:2437-2487`）。

**排序**（`compareSources`，`:1333-1344`）

1. 时间档：逐字 0 < 逐行 1 < 纯文本 2；
2. 非 `byModel` 优先；
3. 固定源序（`getRankForCollected`，`:1318-1331`）：

| 源 | lrc.red | Apple（KPoe） | BiniLyrics | Spicy | Unison | QQ / lyricsplus | Musixmatch | LRCLIB | 其他 | Genius |
|---|---|---|---|---|---|---|---|---|---|---|
| 序 | 0 | 1 | 2 | 2.5 | 3 | 4 | 5 | 6 | 7 | 8 |

- 同一来源键只保留最好的一份（`mergeAndSortSources`，`:1359-1378`）。
- `lyricsplus` 被当作 QQ 显示（`:1346-1356`）。

**渐进上屏**：每拿到一个源就重新排序并发布（`publishAvailableSources`，`:1227-1267`）。更好的到了就替换（`sourceUpgrade`）。用户可以循环切源，切到没取过的源时会在后台继续取（`discoverAlternativeSources`，`:1461-1597`）。

**合并：没有。** 只选一个源。译文和罗马音也只来自同一份 TTML，或者 Google。

### 3.5 元数据匹配（含跨语言）[码]

- **ISRC 是主键**。lrc.red、BiniLyrics、Spicy、Unison、Lyrics+ 都优先用 ISRC。
- **模糊匹配都在服务器端**。客户端只有 Spotify 搜索这一处做精确比较，用 NFKC 小写。
- **跨语言**：只有 NFKC，没有繁简转换、没有别名。缺 ISRC 时，跨语言名字就只能靠服务器。
- **query 解析**：只支持 " - " 和 " by " 两种分隔，没有清洗 MV 标题的规则（组件不面向 YouTube）。

### 3.6 缓存 [码]

- **没有持久缓存**。只在内存里缓存 Spotify token（提前 `min(30s, 10% × 有效期)` 过期，`:1735-1772`）。
- 每次更换歌曲都重新请求，靠 AbortController 取消过期的请求。

### 3.7 译文与罗马音来源 [码]

- **优先**：TTML 或 KPoe 里自带的。
- **否则**：Google 非官方接口（`GoogleService.ts`）：
  - 译文**固定翻成英文**（`AmLyrics.ts:299`），分批合并成多行文本发出去；
  - 罗马音用 `dt=rm`、`tl=en`，逐字歌词也按整行一起罗马化，保持上下文（`GoogleService.ts:179-305`）。

---

## 4. 与 Apple Music 原生的接近程度

**证据**

- 抬升弹簧和行弹簧的常数，注释说来自原生二进制和 LyricsBlossom 的 Swift 参考；
- 中日文和其他文字（含韩文）的运动分流，引用原生判断函数；
- 行活跃期延长到下一行、背景人声只在活动行展开并可以延续到下一行、预填交接，都是 AM 观感的细节。

**与 Lyrimuse 基准（AM 录屏拟合）的对照**

| 项 | Lyrimuse 基准 | am-lyrics | 判断 |
|---|---|---|---|
| 抬升弹簧 | ω=3.65，ζ=0.9 | k=14、c=7：ω0=3.742，ζ=0.935 | **几乎一致**，两条独立来源互相印证 |
| 抬升幅度 | 0.06em | 3px（34px 时 0.088em） | am-lyrics 略大 |
| 行弹簧 | response 0.62（ω≈10.13），ζ 0.84 | k=100、c=18：ω0=10，ζ=0.9 | **几乎一致** |
| 逐行错开 | 50ms / 3em，上限 400ms | 50ms / 行，上限 4 行（200ms） | 接近 |
| 长音放大 | `min(7%, 2% + 1.1%/s)` | `0.1 × clamp(d−1) × 包络`，n=5 时有效约 3.7%（1.5s）到 7.4%（≥2s）[推] | 1.5s 时一致，长音时 Lyrimuse 偏小 |
| 逐字形错开 | `词长 × min(12.5%, 50%/(n−1))` | `min(d/n × 0.35, 350ms)` | Lyrimuse 约为它的 1.8 倍 |
| 辉光 | 0.55 × smoothstep，80% 处最亮，词尾归零 | 0.45，在 30% 处最亮，持续 hold + 2×response | 形状不同 |
| CJK | 不做强调，按 token 抬升 | 逐字独立弹簧上浮，错开 ≤50ms；韩文按拉丁处理 | am-lyrics 引用原生判断，更可信 |
| 景深 | 下方 0.56→0.34，上方 0.36→0.22，模糊 (0.023 或 0.036 + 0.019·\|d\|) em | 对称：0.8 / 0.8 / 0.7 / 0.58 / 0.46，模糊 0.035→0.07em | 模糊量级接近，透明度不分上下、整体偏亮 |
| 滚动锚 | 37% | 12%（compact 18%，wide 20%） | **差异大** [未：可能 am-lyrics 面向的是嵌入式小面板，也可能某一方的测量口径不同] |
| 背景 | AMBackdrop | 无 | — |

**评分：4.5 / 5**

- 加分：三家里运动物理最接近 AM。两个核心弹簧和 Lyrimuse 的独立拟合值误差都在 5% 以内；CJK 和长音的分流、行活跃期、背景人声的处理都有原生依据。
- 扣分：没有背景；景深表对称；滚动锚 12%；辉光曲线和 Lyrimuse 的观察不一致，需要用录屏裁决。

---

## 5. 与 Lyrimuse 现有管线的对比

### 5.1 渲染

| 环节 | Lyrimuse 窗口 | am-lyrics |
|---|---|---|
| 驱动 | 下一变化时刻 Timer，CA 动画一次装好 | 事件表 + setTimeout，WAAPI 预采样关键帧，锚到 document timeline |
| 跳转 | 偏差 >250ms 重装 | 偏差 >500ms 算跳转；小幅回跳用 260ms smoothstep 倒放；暂停时冻结全部动画 |
| 填色 | token 渐变，8% 词宽软边 | 每词共享边缘，0.75em（CJK 0.3em，长词最宽 1.2em）；预填交接 |
| 抬升 | 弹簧 3.65 / 0.9，0.06em | 弹簧 3.742 / 0.935，3px |
| 强调 | 逐字形放大、辉光、上浮，绕词中心放大 | 逐字放大、散开、上浮、辉光；CJK 走逐字上浮 |
| 滚动 | 先落位，再 additive 逐行弹簧 | 先落位，再从"画出的姿态和速度"重定向的逐行弹簧 |
| 景深 | 不对称表 + CAFilter 模糊 | 对称表 + CSS blur |
| 背景人声 | 常驻，0.61×，opacity 0.6 | 只在活动行展开，0.65em，并能延续到下一行 |
| 间奏 | ≥6s，三点逐颗点亮、同步呼吸 | ≥7s；0.85–1.12 呼吸，8s 一个周期；退场时弹到 1.2 再缩小 |

### 5.2 聚合

| 步骤 | Lyrimuse | am-lyrics |
|---|---|---|
| 扇出 | 16 源并发 | **串行瀑布**，拿到逐字就停 |
| 选择 | 打分 | 时间档 → 是否模型 → 固定源序 |
| 匹配 | 客户端多维校验 | ISRC 优先，模糊匹配交给各服务器 |
| 时长过滤 | 有 | 只有 Spotify 搜索有 ±3s，LRCLIB 一项都不查 |
| 合并 | 无 | 无 |
| 缓存 | 永久缓存 + 重评 | 无 |

---

## 6. 可移植性

| 项 | 目标 | 价值 | 工作量 | 备注 |
|---|---|---|---|---|
| `sampleSpring` 闭式解 + "位置、速度线性组合"重定向 | Metal 渲染器的滚动 | **高**：比 CASpringAnimation 叠加更可控；每行保存 `(position, velocity, t0)`，每帧求闭式解 | 小 | MPL：改写算法即可，公式本身是标准欠阻尼弹簧 |
| 两个弹簧常数（14 / 7、100 / 18） | 渲染器参数 | **高**：作为 Lyrimuse 拟合值的交叉验证 | 0 | 数值是事实，但来源涉及逆向 [推] |
| `characterMotionMode` 分流（RTL 不拆、中日逐字上浮、其他 ≤7 字 ≥1s 强调、韩文不算 CJK） | 渲染器 | **高** | 小 | — |
| 强调参数（hold、response、包络、散开、逐字延迟）+ 辉光关键帧 | 渲染器 | 中：可以和 Lyrimuse 的拟合值做 A/B，长音放大差异需要用录屏裁决 | 小 | YouLy+ 里有同一套公式（Apache-2.0），可以从那边移植，避开 MPL |
| 每词共享边缘 + 预填交接（≤180ms 缝、80–240ms 预填） | Metal 填色着色器 | 中到高 | 中 | — |
| 行活跃期延长到下一行（间隔 <7s） | 引擎或渲染器 | 中 | 小 | — |
| 背景人声只在活动行展开 + 延续（≥800ms） | 渲染器 | 中 | 中 | — |
| 逐音节罗马音的四级分配（序号 → 词组 → 音节 → CJK 字数切片） | 聚合管线合成 TTML | 中：把源 B 的逐行罗马音挂到源 A 的逐字时间上时可以直接用 | 小 | — |
| 渐进上屏 + `sourceUpgrade` | 引擎 | 低：Lyrimuse 已有 | — | — |
| 瀑布式取词与固定源序 | — | 低：与新管线"全量聚合"的方向相反 | — | — |

**许可证约束**：MPL-2.0 可以和 GPL-3.0 组合。逐行翻译过来的文件要保留 MPL 声明，并以 MPL 提供源码。建议重写，或者从 YouLy+（Apache-2.0）移植同类公式。注释提到的 RVA 说明部分常数来自逆向工程，引用时只把它们当作"对照数值"。

---

## 7. 关键代码索引

| 位置 | 内容 | permalink |
|---|---|---|
| `src/LyricMotion.ts:48-71` | 弹簧闭式解 `sampleSpring` | [L48](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/LyricMotion.ts#L48) |
| `src/LyricMotion.ts:83-125` | 行弹簧帧（ω 10、ζ 0.9、1.2s、位置和速度线性组合） | [L83](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/LyricMotion.ts#L83) |
| `src/LyricMotion.ts:150-184` | 整词抬升弹簧（14 / 7，2000ms） | [L150](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/LyricMotion.ts#L150) |
| `src/LyricMotion.ts:186-246` | 强调和 CJK 逐字帧 | [L186](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/LyricMotion.ts#L186) |
| `src/InstrumentalMotion.ts:3-149` | 间奏阈值、呼吸、退场 | [L3](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/InstrumentalMotion.ts#L3) |
| `src/LyricsSources.ts:1-50` | 数据模型 | [L1](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/LyricsSources.ts#L1) |
| `src/LyricsSources.ts:97-194` | Spicy Lyrics 解析 | [L97](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/LyricsSources.ts#L97) |
| `src/AmLyrics.ts:39-81` | 超时、填色常量、KPoe 服务器和源序 | [L39](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L39) |
| `src/AmLyrics.ts:359-416` | 外推期与事件驱动调度 | [L359](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L359) |
| `src/AmLyrics.ts:514-633` | 回跳 smoothstep 倒放 | [L514](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L514) |
| `src/AmLyrics.ts:635-742` | 宿主时钟、跳转判定 | [L635](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L635) |
| `src/AmLyrics.ts:980-1225` | 瀑布式取词 | [L980](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L980) |
| `src/AmLyrics.ts:1296-1378` | 时间档、固定源序、去重 | [L1296](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L1296) |
| `src/AmLyrics.ts:1599-1701` | 元数据补全 | [L1599](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L1599) |
| `src/AmLyrics.ts:1774-1859` | Spotify id 解析与精确匹配 | [L1774](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L1774) |
| `src/AmLyrics.ts:1940-2039` | lrc.red 取词 | [L1940](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L1940) |
| `src/AmLyrics.ts:2168-2294` | Lyrics+ / KPoe 多服务器 | [L2168](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L2168) |
| `src/AmLyrics.ts:2602-2666` | 对唱分侧 | [L2602](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L2602) |
| `src/AmLyrics.ts:2709-3069` | TTML 解析 + 罗马音分配 | [L2709](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L2709) |
| `src/AmLyrics.ts:3685-3819` | 预测滚动、pre-active | [L3685](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L3685) |
| `src/AmLyrics.ts:3951-4115` | 运动分流、重叠判定、事件表 | [L3951](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L3951) |
| `src/AmLyrics.ts:4170-4207` | 行活跃期 | [L4170](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L4170) |
| `src/AmLyrics.ts:4600-4777` | 背景人声延续 | [L4600](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L4600) |
| `src/AmLyrics.ts:5201-5354` | 逐行弹簧滚动（重定向、错开） | [L5201](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L5201) |
| `src/AmLyrics.ts:5365-5399` | 景深距离 | [L5365](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L5365) |
| `src/AmLyrics.ts:5477-5986` | 软边宽、每词共享边缘填色 | [L5477](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L5477) |
| `src/AmLyrics.ts:6026-6138` | 预填交接 | [L6026](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L6026) |
| `src/AmLyrics.ts:6610-6790` | 逐字运动调度 | [L6610](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L6610) |
| `src/AmLyrics.styles.ts:4-59` | 全部样式变量 | [L4](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.styles.ts#L4) |
| `src/AmLyrics.styles.ts:187-336` | 行缩放、背景人声、活动行、退场 | [L187](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.styles.ts#L187) |
| `src/AmLyrics.styles.ts:438-468` | 景深表 | [L438](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.styles.ts#L438) |
| `src/AmLyrics.styles.ts:875-904` | 辉光 | [L875](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.styles.ts#L875) |
| `src/GoogleService.ts:179-305` | Google 罗马音 | [L179](https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/GoogleService.ts#L179) |

---

## 8. 未能确定

- 注释里的 RVA 对应哪个 Apple Music 二进制、哪个版本，常数是否随版本变化。
- LyricsBlossom Swift 参考的出处和许可证。
- 滚动锚 12% 和 Lyrimuse 37% 的差异：可能是参考的 AM 布局不同（iPad、Windows 还是 macOS），也可能是测量口径不同。
- lrc.red 的 `byModel` 字段的确切含义（推测是模型生成的时间轴）。
- 各服务器端（lrc.red、BiniLyrics、Unison、Lyrics+）的匹配逻辑和时长容差。
