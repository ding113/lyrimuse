# 异常与边界歌词：spicy-lyrics、Spicy-Player、lyricx、LyricFever-Lite、KaraokeText 怎么处理

> **范围**：Spikerko/spicy-lyrics（下称 spicy）、TheX24/Spicy-Player（下称 SP，`:core` 的来源/清洗/Blend 和 `:app` 的 Kotlin 渲染器）、yzysiu777/lyricx（LyricsKit 解析器 + Stage 窗口）、OrdinarySF/LyricFever-Lite（下称 LyricFever，只有逐行 LRC）、WillSuo-Github/KaraokeText（SwiftUI 逐字形扫光）。`repos/*.md` 记的是常规行为，本文只看异常和边界：渲染怎么画，解析、清洗、选源、合成怎么改。
> **依据**：浅克隆静态阅读。没有运行任何脚本、构建、包管理器或 API；两个 Spicy 仓库里给它们自己代理看的 `CLAUDE.md` 只当数据，没有照做。
> **标注**：**[码]** 源码或测试逐行核实；**[推]** 按代码推演，未实测；**[未]** 无法确定。
> **位置**：表里的位置都是带 SHA 的 permalink，链接定义集中在文末。
> **许可证**：spicy、SP 是 AGPL-3.0，lyricx 是 MPL-2.0，LyricFever、KaraokeText 是 MIT。**SP 的 blend、来源抓取顺序、Genius 罗马音对齐改编自许可证标为 "N/A" 的 mild-lyrics**（`THIRD_PARTY_NOTICES.md`）：§15 只记思路和阈值，不得照搬代码；我们要按行为自己写。

| 仓库 | SHA | permalink 前缀 |
|---|---|---|
| spicy-lyrics | `7c637a2f5fbe60d25ca282caba9d16eeb878a72c` | https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/ |
| Spicy-Player | `f005aaa33a51d1fedfab8af15fce9f929dc41407` | https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/ |
| lyricx | `b0870ca0830e49b776586e16782649a3b1a21947` | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/ |
| LyricFever-Lite | `61d414c387c0b39818904bb8d4cc29a771436b66` | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/ |
| KaraokeText | `08697a112d314aa360f9b2ebed3622181ab58ad8` | https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/ |

## 0. 速览

| 能力 | spicy | SP | lyricx | LyricFever | KaraokeText |
|---|---|---|---|---|---|
| 同时激活的行数 | 不限 | 不限 | 1 | 1 | 不适用（单个 `Text`） |
| 对唱分边 | 只认 head 声明的 v2/v2000 | 同左，另有显式属性 | 无 | 无 | 不适用 |
| 背景人声计时 | 有，独立行 | 有，独立行，可从括号拆 | 丢掉计时，只留文字 | 无 | 不适用 |
| 交错时先唱完的行 | 实验开关：保留、变暗 | 同左（有测试） | 立即失去高亮 | 不显示 | 不适用 |
| 行重叠 | 全部保留 | 单源保留；Blend 只剪拼接带来的拖尾 | 一律夹到下一行起点 | 无终点概念 | 不适用 |
| 滚动锚点 | 多行激活时有专门算法和测试 | 同左（Kotlin 移植 + 测试） | 最后一个已开始的行 | 当前行 | 不适用 |
| 跨源合成 | 无（在服务端） | Blend：1 个基底 + 1–2 个计时源 | 无（单源内并译文） | 无（先到先得） | 不适用 |
| 测试/夹具 | `scripts/check-scroll-target.ts` | 119 个 JUnit 测试文件、约 850 个用例，含 blend、家具、解析 | LyricsKit 测试 + 真实 QQ 夹具 | 无 | 无 |

---

## 1. 对唱与演唱者

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 侧别分配（逐字 TTML） | spicy | 对侧行 `justify-content:flex-end`；有对唱时离开的一侧内缩 15cqw（Duet Line Padding）或 5cqw | 按 **ID 表**：head 里声明的 agent，`xml:id` 是 `v2` 或 `v2000` 才是对侧；`v1`、`v1000`、`v3`… 全在左 | 15cqw / 5cqw | [parser.ts:690-708][sl-agent] | [码] 不是"换人就换边"；三人以上时 v3 永远和 v1 同侧 |
| 同上 | SP | 同上；内容区：无对唱左右各 5%，有对唱时离开的一侧 15%（或 5%） | 同 spicy；另认自家属性 `spicy:oppositeAligned`（Blend 输出会写） | 15% / 5% | [TtmlLyricsParser.kt:124-137][sp-ttml-agents]、[LyricsLayoutMetrics.kt:36-50][sp-metrics-slot] | [码] |
| agent 继承 | spicy、SP | — | `<p>` 没有 agent 时取 `<div>` 的，再取 `<body>` 的 | — | [parser.ts:842-844][sl-agent-inherit]、[TtmlLyricsParser.kt:216-219][sp-ttml-agent-inherit] | [码] 有用：有的文件把 agent 写在 div 上 |
| `<p>` 引用了 head 没声明的 agent | spicy、SP | 画在左侧 | `ttm:agent="v2"` 但 head 里没有 `<ttm:agent xml:id="v2">` 时不算对侧：对侧集合只从 head 声明里取 | — | [parser.ts:690-708][sl-agent]、[TtmlLyricsParser.kt:128-130][sp-ttml-agents] | [码] 失败：手写和第三方 TTML 常省略 head 声明，整首对唱变成单边 |
| 合唱 `type="group"`（v1000） | spicy、SP | 当主唱画在左侧 | 不读 `type` | — | [parser.ts:693-700][sl-agent] | [码] 效果上等于"合唱不换边"，但下一句是 v2 时照样换到右边 |
| 命名 agent（JSON 源） | SP（Spicy API JSON → TTML） | — | 有显式 `OppositeAligned` 就用；否则**首个出现的 agent 在左，其他任何 agent 都在右** | — | [SpicyLyricsProvider.kt:264-287][sp-spicyjson]、[测试][sp-t-spicyjson] | [码] 处理未知或多个 agent 的兜底规则 |
| RTL 对唱 | SP | 镜像：主唱在右、客串在左；不是两人挤在同一边 | — | — | [LyricsLayoutCalculator.kt:284-294][sp-layout-side] | [码] |
| 对唱 + 背景人声 | spicy、SP | 背景行继承主唱行的侧别 | 同一 `groupId`，同一 `oppositeAligned` | — | [Syllable.ts:471-473][sl-bg-side]、[TtmlLyricsParser.kt:240-274][sp-ttml-window] | [码] |
| 对唱 + 间奏点 | spicy、SP | 间奏三点放在**下一句歌手**那一侧 | — | — | [Syllable.ts:588-590][sl-dots-side]、[LyricsLayoutCalculator.kt:360-373][sp-layout-dots] | [码] 值得照搬 |
| 末句在右侧 | spicy | 署名块跟随末句的侧别（`EndsOnOppositeLine`） | 从数据判断，不依赖已挂载的行 | — | [ApplyLyricsCredits.ts:15-22][sl-lastside] | [码] 小细节 |
| 逐行 TTML 里的对唱 | spicy | 不分边 | Line 型 `<p>` 一律 `OppositeAligned: false`，不看 agent | — | [parser.ts:762-770][sl-line-opp] | [码] 失败：AM 只有逐行时间的歌丢掉对唱 |
| 同上 | SP | 不分边，除非带 `spicy:oppositeAligned` | 注释原话：逐行 TTML 从不按对唱对齐，只有自家转换器显式写 | — | [TtmlLyricsParser.kt:194-201][sp-ttml-line-opp] | [码] 失败，同上 |
| 对唱 | lyricx | 无 | 不读 `ttm:agent` | — | [Lyrics+TTML.swift:218-234][lx-ttml-line] | [码] |
| 对唱 | LyricFever、KaraokeText | 无 / 不适用 | 只有 LRC / 只有一段 `Text` | — | — | [码] |
| 演唱者文字前缀（"v1:"、"男："、"JENNIE:"） | 全部 | 当正文显示 | 没有任何前缀规则。SP 的署名正则会把"拉丁词 + 全角冒号"（`JENNIE：…`）和 `Rap:` 开头的行当署名，但只删首尾连续的那一段 | — | [LyricsFurniture.kt:42-56][sp-lf-const]、[:70-84][sp-lf-kept] | [推] 首句是 "Rap: …" 时会被当署名删掉；中间的前缀原样显示 |

### 未处理或处理不当

- **head 没声明 agent**：`<p ttm:agent="v2">` 在 spicy 和 SP 里都按主唱画在左侧，整首对唱失效。[码]
- **三人以上**：v1、v2、v3 轮唱时，v3 和 v1 同侧，v3 和 v2 同唱时一左一右。侧别由 ID 决定，跟"谁在接谁"无关。[码]
- **逐行歌词里的对唱**：AM 的逐行 TTML（这类歌不少）在 spicy、SP 里都丢掉侧别。[码]
- **一行里换人**：TTML 的 agent 是按 `<p>` 给的，一行内换人表达不了；三个仓库都没有处理，也无从处理。[码]
- **lyricx、LyricFever**：完全没有对唱。[码]

### 对我们的建议

- **渲染**：侧别在文档模型里算好，渲染器不猜。规则：①按"换演唱者就换边"（计划 §3.4）在按开始时间排好序的 person 行上逐行算；②group 不换边，沿用上一位 person 的侧别；③没声明的 agent 照样按 ID 参与（宽松解析，兼容手写文件）；④背景行继承主唱行的侧别；⑤间奏点和"下一句"同侧（spicy、SP 的做法）；⑥RTL 镜像（SP 的做法）；⑦末句在右侧时署名也靠右。
- **聚合**：输出时 head 必须声明所有用到的 agent（计划 §2.3 第 9 步已要求），这样 spicy、SP 系的解析器也能读出对唱。逐行源里的对唱只从演唱者前缀来，前缀行记成 agent 后从正文去掉；不从文字内容猜演唱者。
- **兼容**：读 AM 的逐行 TTML 时保留 agent，`lm:sync="line"` 的行照样分边。spicy 和 SP 在这里都是错的，不要照抄。

---

## 2. 两行同时开唱（起点相同、完全重叠）

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 能同时激活几行 | spicy | 不限。每帧对每一行判状态：`start ≤ t < end` 为 Active；每个激活行各自扫光、各自抬升 | — | — | [LyricsSetter.ts:7-19][sl-timesetter]、[LyricsAnimator.ts:1433-1503][sl-animate-lines] | [码] |
| 同上 | SP | 不限，同 spicy | — | — | [LyricsAnimator.kt:316-352][sp-anim-overlap] | [码] |
| 同上 | lyricx | **只有一行**：每 50ms 二分查找"最后一个 start ≤ t 的行"。起点相同的两行只亮后一行，前一行永远不亮 | 行尾被夹到下一行起点；起点相同时不夹 | 20Hz | [StageModel.swift:271-290][lx-stage-index]、[:323-331][lx-stage-end]、[StageLyricsView.swift:19-44][lx-view-active] | [码] 失败 |
| 同上 | LyricFever | 只有一行。起点相同时，第一行一直显示到下一个更晚的时间戳，第二行从不出现 | 每换一行 sleep 到下一行 | — | [viewModel.swift:276-300][lf-upcoming]、[:314-353][lf-updater] | [推] 按代码推演 |
| 景深 | spicy | 所有激活行模糊为 0；其余行的距离从"最近一次触发 `applyBlur` 的激活行"算 | — | 1.25px/行，上限 6.83px | [LyricsAnimator.ts:1311-1346][sl-blur]、[:1458-1463][sl-blur-trigger] | [码]；两行同时激活时每帧轮流触发一次全表 `applyBlur` [推]（性能） |
| 滚动锚点 | spicy、SP | 背景行归到主唱行；最上面的激活行保住锚点，条件是它和它的背景人声在"往下第 2 个真正的行"开唱前唱完；否则激活行相邻（中间只隔背景行）取第一行，不相邻取最后一行 | — | `PIN_LOOKAHEAD = 2` | [ScrollTarget.ts:13-103][sl-scrolltarget]、[ScrollPolicyController.kt:25-118][sp-scrollpolicy] | [码] 两边都有测试：[check-scroll-target.ts][sl-scrolltests]、[ScrollPolicyControllerTest.kt][sp-t-scrollpolicy] |
| LRC 两行同一时间戳 | SP | 两行都保留，都在"下一个**更晚**的时间戳"结束，于是同时激活 | 注释：同一时间戳的行（通常是译文）不结束上一行 | — | [LrcConverter.kt:52-54][sp-lrcconv]、[RemoteLyricsAdapter.kt:179-199][sp-adapter-lrc]、[LrcConverterTest.kt:66-69][sp-t-lrcconv] | [码] 没有把它识别成译文，见 §12 |
| LRC 两行同一时间戳 + 附件 | lyricx | — | `[t][tr]…` 附件用二分查找挂到"某一个"同时间戳的行上 | — | [Lyrics.swift:53-69][lx-lrc]、[:167-199][lx-lineindex] | [推] 失败：译文、逐字时间可能挂错行 |
| 一串没有时间的行 | SP | 一串未计时行**全部**占满前后两行之间的同一段空当，同时激活、整行点亮 | 注释：没有信息说明哪一行先唱 | 末尾之后 4s | [TtmlLyricsParser.kt:280-315][sp-ttml-untimed]、[UntimedLinesTest.kt][sp-t-untimed] | [码] 有意为之；代价是几行同时高亮 |
| Blend 里两行同起点 | SP | — | 防重叠的两处规则都跳过"起点 ≥ 下一行起点"的行：同起点两行的重叠原样保留 | — | [LyricsBlender.kt:877-894][sp-bl-giveway]、[:961-1007][sp-bl-nooverlap] | [码] |

### 未处理或处理不当

- **lyricx**：两行同起点时前一行永远不亮；部分重叠时先开始的行在后一行开始那一刻就失去高亮和扫光，即使它还在唱。[码]
- **LyricFever**：同时间戳的第二行不会出现。[推]
- **spicy、SP 的布局**：同时唱的两行只是上下各占一行，没有并排或"同唱"标记。和 AM 一致，不算问题。
- **spicy 的状态边界**：行状态是 `start ≤ t < end`，滚动锚点用的是 `start ≤ t ≤ end`，终点那一帧两边不一致。[码] 影响很小。

### 对我们的建议

- **渲染**：文档模型允许任意多行同时激活，每行独立求扫线和抬升。景深的"距离"从滚动目标行算，所有激活行模糊都是 0。滚动锚点照 spicy/SP 的算法自己实现，并把两边测试里的场景（"B-A-B-Y"、背景人声先唱、三行同时激活等）转写成我们的 selftest 数据。
- **聚合**：同起点不是错误，不要去重、不要错开。同起点而且是第二种文字的行，才可能是插进正文的译文（判据见 §12）；其余保留为两行。

---

## 3. 交错与呼应（后一行先唱完、前一行再接着唱；顺序不一致）

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 后一行先唱完，前一行还在唱 | spicy | "淡出已唱行"模式下，唱完的行原本立刻淡出。实验 Keep Overlapping Lines（默认开）给"第一个激活行之后、已经唱完"的行加 `SungAfterActive`：留在屏上，不缩小、不模糊，不透明度 0.45（Bloom 下为 1） | — | α0.45 | [LyricsAnimator.ts:854-877][sl-sungafter]、[Mixed.css:917-927][sl-sungafter-css]、[experiments.ts:190-198][sl-exp-overlap] | [码] |
| 同上 | SP | `keptAfterActive`，同 spicy | — | α0.45 | [LyricsAnimator.kt:316-352][sp-anim-overlap]、[MinimalOverlapTest.kt][sp-t-overlap] | [码] 有测试：0–5s 的长行里夹着 1–2s 的短行，3s 时短行仍是 α0.45、缩放 1、模糊 0 |
| 下面的行先开唱 | spicy、SP | "B-A-B-Y-B-O-Y"（行号按测试里的下标，从 0 起）：第 3 行在第 1 行自己的词开唱前就开始了，视图停在第 1 行，第 3 行排在它下面 | 行的"开始"按它**自己的词**算，不按提前唱的背景人声算 | `PIN_LOOKAHEAD = 2` | [ScrollTarget.ts:105-111][sl-wordsstart]、[check-scroll-target.ts:50-65][sl-scrolltests]、[ScrollPolicyControllerTest.kt:37-54][sp-t-scrollpolicy] | [码] 来自真实歌曲（Jane Remover《Music Baby》） |
| "第 1 行背景人声 → 第 3 行 → 第 1 行自己的词" | spicy | 第 1 行从背景人声开唱起就一直激活，一直占着锚点 | — | — | [check-scroll-target.ts:73-86][sl-scrolltests] | [码] |
| 行内后面的词先唱 | spicy（Bloom）、SP | 正在唱的词显示自己的软边，两个词交叉时都在填；还没唱的词只被同一视觉行**前面**的词照亮，不会被提前唱的后词照亮；已唱的词跟随最远的光。抬升也单调：后面的词浮得不会比前面的高（`floatCap`），乱序的词不会抢先站起来 | — | — | [LyricsAnimator.ts:637-684][sl-sweep-update]、[:1504-1563][sl-floatcap]、[BloomMotionTest.kt:112-122][sp-t-bloom-order]、[:264-273][sp-t-bloom-lift] | [码] 值得照搬 |
| 行内乱序 | lyricx | 每个词自己算进度，乱序时各填各的 | 结构校验只要求字符区间单调，**不要求**词与词的时间单调 | — | [SynchronizedTextTiming.swift:74-118][lx-valid] | [码] |
| 文档顺序 ≠ 开始时间顺序（整行） | spicy、SP | 不排序；每行到点激活。锚点算法按下标比较 | 保持文档顺序 | — | [parser.ts:836-1021][sl-syllable-loop] | [推] 后面的行先唱时锚点可能往回跳 |
| 同上 | lyricx | TTML 不排序，但找当前行用的是二分查找，前提是有序：乱序时找错行 | — | — | [Lyrics+TTML.swift:218-331][lx-ttml-line]、[StageModel.swift:271-290][lx-stage-index] | [推] 失败 |
| 同上（借错了副歌） | SP Blend | — | 取开始时间的最长不下降子序列，只把"不在里面、并且同一句的另一次出现就在 1.5s 内"的行退回基底的时间 | 1.5s；≥4 个起点 | [LyricsBlender.kt:608-649][sp-bl-instep] | [码] 见 §15 |
| LRC 乱序 | SP、lyricx、LyricFever | — | 全部按时间排序 | — | [LrcConverter.kt:35-45][sp-lrcconv]、[Lyrics.swift:28-46][lx-lrc]、[LyricsParser.swift:32-44][lf-parser] | [码] |

### 未处理或处理不当

- **spicy 的"淡出已唱行"**：关掉 Keep Overlapping Lines 时，交错里先唱完的那一行在上一行还在唱时就淡出了。[码]
- **lyricx**：后一行一开始，前一行立刻变成非激活，逐字填色换成整行静态白字；之后前一行"接着唱"的部分完全没有扫光。[码]
- **lyricx 遇到乱序 TTML**：二分查找假定有序，文档顺序和时间顺序不一致时当前行会跳错。[推]
- **spicy、SP 的锚点**：只看下标，文档顺序和演唱顺序不一致时视图可能往回跳；三个仓库都没有在解析时修这个问题。[推]

### 对我们的建议

- **渲染**：①照 SungAfterActive 的规则：在第一个激活行之后、已唱完的行保持可见，不缩小、不加模糊，不透明度取"已唱"值；②行内乱序照 Bloom 的三条规则画扫线，抬升加单调约束；③判断某行"开始"时用它自己的主唱音节，不用提前唱的背景人声；④所有"找当前行"的逻辑都不依赖行有序，直接线性扫一遍，行数不多，代价可以忽略。
- **聚合**：输出 TTML 时 `<p>` 的顺序就是显示顺序，保持基底的顺序；只在"借错了副歌"这种明确的错误上做 LIS 修复，不把交错的行重新排序。

---

## 4. 部分重叠、嵌套、链式；"真重叠"和"噪声"的界线

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 起止都不同的部分重叠 | spicy、SP | 两行都激活、各自填色 | 单源文档的重叠全部保留，没有噪声阈值 | — | [LyricsSetter.ts:7-19][sl-timesetter] | [码] |
| 三行链式重叠 | spicy、SP | "三行同时激活、首尾不相邻"时锚点取最后一行 | — | — | [check-scroll-target.ts:36-42][sl-scrolltests] | [码] |
| 背景人声尾巴压在后面行下 | spicy、SP | 不把锚点拉回去：某个背景行下面还有别的激活组，就只当成已过去那行的尾巴 | — | — | [ScrollTarget.ts:68-87][sl-scrolltarget]、[check-scroll-target.ts:44-48][sl-scrolltests] | [码] |
| "保持到下一行"遇到重叠 | spicy | Bloom 和淡出模式下，行终点只在"间隙 <3s 且下一行起点晚于本行终点"时延长到下一行起点；本来就重叠的行不延长 | — | 3s（Minimal 5s） | [Syllable.ts:327-350][sl-hold]、[Line.ts:201-221][sl-line-hold] | [码] |
| 重叠时的换行动画 | spicy、SP | 下一行前的"空间" = 下一行起点 − 上一组（含背景人声）最晚终点；重叠时为负，提前量为 0、动画取最短 480ms | — | 空间 200–750ms 映射到 480–750ms | [ScrollToActiveLine.ts:363-401][sl-bloomscroll]、[BloomMotionTest.kt:170-183][sp-t-bloom-scroll] | [码] |
| 重叠一律去掉 | lyricx | 只亮一行 | 行尾 = min(末词终点, max(下一行起点, 起点 + 0.2s)) | 0.2s | [StageModel.swift:323-331][lx-stage-end] | [码] 失败：呼应、同唱全被截断 |
| **Blend：保留真重叠、剪掉拖尾** | SP | — | 记下**基底自身**的重叠量 `max(0, 基底本行终点 − 基底下一行起点)`；合成后某行拖过下一行起点时，只剪到"下一行起点 + 这份重叠量"，且不短于末音节起点 + 0.05s；只剪最后一个音节（内部音节的终点就是下一个音节的起点） | 0.05s | [LyricsBlender.kt:836-863][sp-bl-end]、[:877-894][sp-bl-giveway] | [码] 核心技巧 |
| Blend：行尾收放 | SP | — | 基底这行和下一行之间有 ≥0.35s 空隙、合成结果却多拖 >0.15s → 收回到基底的终点；反过来，基底本身压过下一行 >0.15s、合成结果更短 >0.15s → 放长到基底的终点 | `BLEND_TAIL` 0.35s、`BLEND_HOLD` 0.15s | [LyricsBlender.kt:836-863][sp-bl-end] | [码] |
| Blend 输出的最后一道防重叠 | SP | — | 只对 blend 做（注释：单个来源的重叠是它自己测出来的）；起点 ≥ 下一行起点的行不处理 | — | [LyricsBlender.kt:961-1007][sp-bl-nooverlap] | [码] |
| 投票里的离群起点 | SP Blend | — | 和所有其他票都差 >1.5s 的票剔除 | 1.5s | [LyricsBlender.kt:384-400][sp-bl-agree] | [码] |
| 借来的节奏放不放得下 | SP Blend | — | 借来的音节总长 ≤ 1.6 × 到下一行的空间才用 | 1.6× | [LyricsBlender.kt:336-382][sp-bl-astray] | [码] |

### 未处理或处理不当

- **单源里的小重叠**：spicy、SP 对单源文档不设噪声阈值。四舍五入造成的 30ms 重叠，会让下一行提前 30ms 激活，锚点规则里也会多出一个"同时激活"的瞬间。[推]
- **lyricx**：把所有重叠当错误夹掉，真正的同唱和呼应被截断。[码]
- **KaraokeText、LyricFever**：没有行终点，不适用。

### 对我们的建议

- **聚合**：合成时区分两类重叠。时间基准自带的重叠保留，它是测出来的；拼接、借时间带进来的重叠剪到下一行起点，只剪末音节的尾巴。噪声阈值另定，起步可以用 SP 的 0.15s：小于它的重叠视为四舍五入或拼接误差，输出前剪掉。行尾收放照 0.35s / 0.15s 两条规则写，进 `lm:provenance` 方便回查。
- **渲染**：重叠只影响"谁激活"，不影响布局；锚点用 PIN_LOOKAHEAD 规则自然处理，不另设阈值。计划 §3.2 的滚动提前量 clamp(下一行起点 − 本行终点, 350, 500)ms 在重叠时取下限 350ms，这与 spicy 在重叠时取最短动画的做法一致。

---

## 5. 背景人声

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 背景人声早于主唱（lead-in） | spicy、SP | 行窗口向前扩到背景人声开始，整组提前激活。没有别的激活行时，背景人声把视图拉向它自己的行；有上一行在唱时，判断让不让位按主唱**自己的词**开始算 | 行窗口 = p 声明 ∪ 主唱音节 ∪ 背景音节 | — | [parser.ts:927-1006][sl-bgwiden]、[TtmlLyricsParser.kt:232-256][sp-ttml-window]、[check-scroll-target.ts:88-92][sl-scrolltests]、[SpicyLyricsTtmlConverterTest.kt:57-67][sp-t-spicyjson] | [码] |
| 背景人声拖过主唱、压到下一行 | spicy、SP | 行窗口向后扩；尾巴压在后面一行下面时不把视图拉回 | 同上 | — | [ScrollTarget.ts:68-87][sl-scrolltarget] | [码] |
| 间奏判定算上背景尾巴 | spicy、SP | 行间隙按扩展后的组窗口算：背景人声还在唱就不出三点 | — | 3s（Minimal 5s） | [Syllable.ts:571-605][sl-gap-dots]、[LyricsTimelineBuilder.kt:1-50][sp-timeline] | [码] 计划 §3.4 要求的"背景人声的尾巴也算"，两边都做到了 |
| 前奏点截到哪里 | SP | 前奏只算到第一句的**主唱音节**；第一组里提前出现的背景人声（Bologna 2 的 "Pluh"）照常显示，不截短前奏 | — | 3s | [LyricsTimelineBuilder.kt:34-38][sp-timeline]、[RendererTimelineTest.kt:45-61][sp-t-timeline] | [码]；spicy 的 TTML 路径用第一个 `<div>` 的 begin [推] |
| 背景行在列表里的位置 | SP | 背景行永远排在自己主唱行下面，即使它先开始；不会跑到间奏点上面 | 按文档顺序 | — | [RendererTimelineTest.kt:25-43][sp-t-timeline] | [码] |
| 只有背景人声的行 | spicy、SP | 主唱为空的行保留下来，作为背景行的宿主（Industry Baby 首句） | "空行"要求主唱和背景都没有字 | — | [parser.ts:1008-1017][sl-emptyline]、[SpicyLyricsTtmlConverterTest.kt:37-55][sp-t-spicyjson] | [码] |
| 一行多个背景人声段 | spicy、SP | 每个 `x-bg` 各成一行，保持顺序；主唱窗口覆盖到最后一段 | — | — | [TtmlLyricsParserTest.kt:126-133][sp-t-ttml-bgall] | [码] |
| 背景人声的样式 | spicy | 独立 `.bg-line`，0.75 倍字号、600 字重；Bloom 下不拆字母、最亮 0.35。"弹出"实验：组没激活时高度为 0，激活时展开；主唱和背景都唱完后**只在列表滚动时**收起，免得在静止时挪动正在跟随的行 | — | 0.75× | [Syllable.ts:457-569][sl-bg-build]、[LyricsAnimator.ts:879-932][sl-bgpop]、[BackgroundPopTest.kt][sp-t-bgpop] | [码] |
| 背景人声去括号 | spicy、SP | 显示文字不带括号 | `x-bg` 里的**所有** `(` `)` 都删掉："(ooh (yeah))" 变成 "ooh yeah" | — | [parser.ts:524-525][sl-bgparen]、[TtmlLyricsParserTest.kt:43-46][sp-t-ttml-bgparen] | [码] 删得太多，内部括号也没了 |
| 背景人声的罗马音、译文 | SP | 只去掉包住整段的一对括号，或边上落单的一个；"(a) b (c)" 不算包住 | — | — | [WrappingParens.kt:3-39][sp-wrapparens]、[WrappingParensTest.kt][sp-t-wrapparens] | [码] 比上一条精确 |
| 正文里的括号和声（显示用） | SP | 只把行**首尾**的括号段拆成该行的背景行；"(x2)"、"(Repeat)"、chorus、instrumental、interlude 这类说明不拆；行中间的括号不拆；整行都在括号里不拆；逐行歌词按文字切，切出的每段沿用整行时间 | — | — | [BackgroundVocals.kt:6-107][sp-bgvocals]、[BackgroundVocalsTest.kt][sp-t-bgvocals] | [码] |
| 正文里的括号和声（计时源） | SP Blend | — | 任意位置成对的 `(` `[` `（` `【` 段提成背景组；「」不算（那是引用主唱唱的词）；没闭合的括号不算；切点落在音节中间时按字符比例分时间；组内首字母大写 | — | [BlendDonors.kt:99-167][sp-bd-split]、[BlendDonorsTest.kt:25-61][sp-t-bd] | [码] |
| 背景人声 | lyricx | 只当纯文字，拼成一行放在主句下面；不填色、不抬升 | `x-bg` 的逐字时间全部丢掉 | — | [Lyrics+TTML.swift:352-373][lx-ttml-role]、[StageLyricsView.swift:153-204][lx-view-line] | [码] 失败 |
| 背景人声"延续到下一行上方"（AM 的行为） | 全部 | 无 | — | — | — | [码] 五个仓库都没有 |

### 未处理或处理不当

- **括号删得太多**：spicy、SP 把 `x-bg` 里所有括号都删掉，背景人声里本来就带的括号（比如 "(ooh (yeah))" 里那一层）也没了。[码]
- **lyricx**：背景人声没有时间，渲染不出逐字，也不参与间奏判断。[码]
- **LyricFever**：括号和声当正文。[码]
- **延续**：主唱结束后背景人声还要唱很久时，五个仓库都没有把它挪到下一行上方，只是让主唱行一直保持激活。[码]

### 对我们的建议

- **解析与模型**：行窗口取 p 声明、主唱音节、背景音节三者的并集（计划 §1.2 已这样规定，spicy、SP 的解析器也这样做）。同时单独记下"主唱自己的词从哪开始、到哪结束"，滚动和让位判断用它。
- **渲染**：背景行跟主唱行同侧；括号只去掉首尾包住整段的一对，规则照 SP 的 WrappingParens；"弹出"展开时只在列表滚动中收起，避免静止时挪动正在跟随的行；按计划实现"延续到下一行上方"时，以"主唱已结束、背景还要唱 ≥800ms"为条件。
- **聚合**：显示用的括号拆分只拆首尾、排除方向词；对齐用的去括号可以更激进（任意位置成对、「」除外、未闭合不算）。计划 §2.3 第 8 步写着"没有带背景人声的源时不从括号拆背景人声"，这样可以保持；SP 的 BackgroundVocals 是显示层的可选开关，不要写进聚合输出。

---

## 6. 时长异常：零、负、缺失；行窗口

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| span 的 end 早于 begin | spicy、SP | — | 当作没有 end：延续到下一个有时间的音节开始 | — | [parser.ts:578-580][sl-endafter]、[TtmlLyricsParser.kt:317-354][sp-ttml-towords]、[TtmlLyricsParserTest.kt:75-79][sp-t-ttml-endbefore] | [码] |
| span 缺 end、缺 begin、整段没时间 | spicy、SP | — | 缺 end：到下一个起点（或行尾）；缺 begin：接上一个终点；连续没时间的几段平分那段空当 | — | [parser.ts:582-622][sl-fill]、[TtmlLyricsParserTest.kt:88-95][sp-t-ttml-untimedspan] | [码] 注释说明：不补的话终点是 NaN，词会一直亮着 |
| `<p>` 零时长或太短 | spicy、SP | — | 行窗口覆盖自己的词：KuGou《Bohemian Rhapsody》把 "Galileo" 写成零时长的行，词却唱了 0.8s；不扩的话这里会被当成空隙，出现间奏点、锚点停住 | — | [parser.ts:890-911][sl-window]、[TtmlLyricsParser.kt:232-236][sp-ttml-window]、[TtmlLyricsParserTest.kt:21-27][sp-t-ttml-window] | [码] |
| 行 end 早于 begin | spicy、SP | — | end = begin | — | [parser.ts:762-770][sl-line-opp]、[TtmlLyricsParserTest.kt:81-86][sp-t-ttml-endbefore] | [码] |
| `<p>` 没有 begin | spicy、SP | — | 取第一个音节的起点 | — | [TtmlLyricsParserTest.kt:119-124][sp-t-ttml-nobegin] | [码] |
| 同上 | lyricx | 这一行跑到 0:00 | begin 解析失败按 0 算 | — | [Lyrics+TTML.swift:218-234][lx-ttml-line]、[:428-469][lx-ttml-time] | [码] 失败 |
| 零时长的词 | spicy（Bloom） | t 过了终点就直接到"已唱"位置，不除以零 | — | — | [LyricsAnimator.ts:637-684][sl-sweep-update] | [码] |
| 零或负时长 | KaraokeText | 时长取 max(end − start, 1ms) | — | 1ms | [KaraokeRenderer.swift:27-57][kt-unroll] | [码] |
| 零或负时长 | lyricx | 词进度的分母不小于 1ms；逐字行的行尾不早于起点 + 0.2s | 时间区间取 max(起, 止)；行时长取 max(0, …) | 1ms、0.2s | [Lyrics+TTML.swift:333-414][lx-ttml-span]、[StageModel.swift:70-89][lx-stage-progress]、[:323-331][lx-stage-end] | [码] |
| LRC 最后一行多长 | SP | — | 三处规则不同：LrcConverter 末行 +5s；渲染适配器用歌曲时长，没有时 +4s；Blend 读 LRC 时每行最长 10s、末行 +6s | 5s / 4s / 10s / 6s | [LrcConverter.kt:52-74][sp-lrcconv]、[RemoteLyricsAdapter.kt:179-199][sp-adapter-lrc]、[BlendDocument.kt:121-143][sp-bdoc-fromlrc] | [码] 同一仓库三套默认值 |
| 增强 LRC 末词没有收尾时间 | SP | — | 延续到下一行开头，最多 3s | 3s | [LrcConverter.kt:76-125][sp-lrcconv-words]、[LrcConverterTest.kt:47-55][sp-t-lrcconv] | [码] |
| 最后一句之后 | LyricFever | 在"曲长 + 5s"处追加一行假歌词 "Now Playing: 歌名"，让计时器在最后一句之后继续走 | — | +5s | [SongObject+CoreDataClass.swift:18-33][lf-sentinel] | [码] 只是计时器的权宜之计 |
| Blend 合成的行没有终点 | SP | — | 有音节就取末音节终点，否则起点 + 4s；最短 0.05s | 4s、0.05s | [LyricsBlender.kt:836-863][sp-bl-end] | [码] |
| 同步文档里没有时间的行 | SP | 放进前后两行之间的空当，整行点亮；第一句之前的从 0 开始；最后一句之后的给 4s | 一行和它的背景行算一组 | 4s | [TtmlLyricsParser.kt:280-315][sp-ttml-untimed]、[UntimedLinesTest.kt][sp-t-untimed] | [码] |
| Blend 放不下的行 | SP | — | 输出时不写时间，交给解析器放进空当 | — | [BlendDocument.kt:149-205][sp-bdoc-tottml]、[BlendDonorsTest.kt:75-102][sp-t-bd] | [码] |

### 未处理或处理不当

- **lyricx**：`<p>` 缺 begin 时整行掉到 0:00；音节早于行首时被夹到行首（见 §7）。[码]
- **SP 的三套 LRC 默认值**：同一份 LRC 走不同路径时末行长度不同（5s、4s 或 6s），Blend 读出来的每行还被截到 10s。[码]
- **spicy**：逐字文档里既没有 begin、音节也没有时间的 `<p>`，起止都是 undefined，换算成毫秒后是 NaN。状态判断里 `t < NaN`、`t ≥ NaN` 都不成立，这一行会**一直处于 Active**；锚点算法里它又永远不算激活。[推] 按代码推演
- **SP**：没有时间的一串行同时占满整个空当，几行同时高亮（§2）。[码]

### 对我们的建议

- **解析（Swift）**：补时间的规则全部照 spicy/SP（end<begin 视为缺失；缺 end 到下一个起点；无时间的连续段平分空当；行窗口覆盖自己的词）。这些是数据修复，不是渲染技巧，应该放在 `LyrimuseCore` 的解析层。
- **聚合（Go）**：输出前就把这些修好，渲染端只是兜底。末行没有终点时统一用一个值（建议取 min(曲长, 起点 + 5s)），记进出处。没有时间的行用 SP 的做法放进空当，但不要几行同时激活：在空当里按字数平分。

---

## 7. 音节越界、跨行；行内空隙

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 音节早于行首、晚于行尾 | spicy、SP | — | 行窗口向两边扩 | — | [parser.ts:890-911][sl-window] | [码] |
| 音节早于行首 | lyricx | — | 相对行首的时间被夹到 0（`max(0, t − lineBegin)`），时间被改写 | — | [Lyrics+TTML.swift:345-349][lx-ttml-rel] | [码] 失败 |
| 音节超出所属词的时间范围 | lyricx | 这一行改为逐行显示 | 结构校验不过，整行逐字时间丢掉 | — | [SynchronizedTextTiming.swift:74-118][lx-valid]、[Lyrics.swift:53-69][lx-lrc] | [码] 严格 |
| 字符区间越界 | lyricx | 同上 | 同上（有测试） | — | [SynchronizedTextTimingTests.swift:47-62][lx-t-timing] | [码] |
| 词间停顿 | spicy（Bloom） | 软边在空隙里停住，等下一个词接着走 | — | — | [LyricsAnimator.ts:454-505][sl-sweep]、[:637-684][sl-sweep-update] | [码] |
| 词内停顿（合并音节时） | spicy、SP | "平稳合并"模式：音节之间停顿 >100ms 就不合并，否则一次连续填色会穿过停顿；某段每字符的速度和整词差 3 倍以上也不合并 | — | 100ms、3× | [JoinSplitWords.ts:15-57][sl-join]、[LetterSynthesizer.kt:109-166][sp-letter]、[LetterSynthesizerTest.kt:139-164][sp-t-letter] | [码] |
| QRC、KRC、YRC 只存词终点 | lyricx | 词间空隙并到后一个词里：后一个词从前一个词唱完就开始填 | 只记"词终点 (下标, 时间)"，词起点丢掉 | — | [QQMusicQrcParser.swift:17-40][lx-qrc]、[KugouKrcParser.swift:25-62][lx-krc]、[NetEaseKLyricParser.swift:49-89][lx-yrc]、[StageModel.swift:382-496][lx-stage-words] | [推] 失败：停顿处会提前填色 |
| 音节跨到下一行 | SP Blend | — | 借来的节奏比空间长 1.6 倍以上就不用；防重叠时只剪末音节 | 1.6× | §4 | [码] |
| 时间和字符对不上 | KaraokeText | 整段 `Text` 按**宽度**线性扫过，空格也占时间 | 没有逐词时间 | — | [KaraokeRenderer.swift:27-72][kt-unroll] | [码] 只能用在已知等速的片段上 |

### 未处理或处理不当

- **lyricx**：音节早于行首会被改写；QRC、KRC、YRC 的词起点被丢掉，停顿处提前填色。[码]/[推]
- **spicy、SP**：音节越出行窗口时窗口直接扩大，没有"多大算异常"的判断，一个错位 10s 的音节会把整行窗口拉长 10s。[推]

### 对我们的建议

- **聚合**：计划 §2.3 第 8 步"音节都落在本行窗口内（允许超出 150ms）"是对的：超出太多说明是错位，应该拒绝这个来源的这一行，而不是像 spicy、SP 那样扩窗口。解析 QRC、KRC、YRC 时必须同时保留词起点和时长（lyricx 的问题就在这里）。
- **渲染**：扫线在词间停顿处停住；"合并音节"按 100ms 停顿和 3× 速度比判定，作为我们"逐字弹簧上浮/整词"分流之前的预处理。

---

## 8. 长行折行、极快音节、长音

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 折行后的扫光 | spicy（Bloom）、SP | 每个视觉行重新从暗开始（RowStart）；视觉行的最后一个词软边伸到行外（Reach = 1）；这个词唱完后，这一视觉行剩下的部分 500ms 内点亮（Rush） | — | 软边 0.882em；Reach：行末 1、≤2 字母 0.5、其他 0.25、拆字母的短词 0.25、拆字母的长词 0.12 | [LyricsAnimator.ts:454-505][sl-sweep]、[:573-590][sl-sweep-rows]、[BloomMotionTest.kt:73-110][sp-t-bloom-rows] | [码] |
| 折行后的扫光 | KaraokeText | 所有字形按阅读顺序排在一条"展开宽度轴"上，扫光跨行连续；上一行末尾的软边会照到下一行开头 | — | 软边 = min(0.6 × 总宽, 34pt) | [KaraokeRenderer.swift:27-57][kt-unroll] | [码] 另一种思路 |
| 粘连的音节怎么折行 | SP | 粘连的一组整组换行；比一整行还宽才在组内断开，断在填满处；断开后不把单个片段留在最后一行（孤字）；避头尾两张表 | — | — | [LineWrapper.kt][sp-wrapper]、[LineWrapperTest.kt][sp-t-wrapper] | [码] 测试来自真实歌词（君の一番/かわいいところ…） |
| 一个 span 的整行混在逐字歌词里 | SP | 按逐行的方式画（不当成一个超长的词来扫）；含空格的单 span 行判为逐行；单个词的行看同文字的多数行怎么写 | — | CJK 每 3 个字算一个词 | [MixedSync.kt:5-42][sp-mixedsync]、[MixedSyncTest.kt][sp-t-mixedsync] | [码] 来自 AM 实际数据（LMYK《0 (zero)》） |
| 超长单词 | SP | 在字母之间断开，不溢出屏幕 | — | — | [LineWrapperTest.kt:97-115][sp-t-wrapper] | [码] |
| 极快的音节 | SP | — | 每个音节（或每个汉字）不到 0.06s 就"比任何人唱得都快"，用来识别挤进正文的译文行（§12） | 0.06s/单位 | [LyricsFurniture.kt:170-212][sp-lf-trans] | [码] |
| 极快音节的显示 | spicy | 没有最短显示时长；抬升是时间的纯函数，加单调约束 | — | — | [LyricsAnimator.ts:1504-1563][sl-floatcap] | [推] 快速连发时好几个词同时在上升段 |
| 长音判定 | spicy（Bloom）、SP | 2–7 个字素、≥1000ms、不是背景人声、不是 RTL；分几个音节唱的词按整个词判断 | — | 1000ms、2–7 | [IsLetterCapable.ts:3-37][sl-letter-capable]、[Syllable.ts:129-175][sl-planwords] | [码] |
| 长音判定排除 CJK 粘连 | SP | — | 汉字、假名、泰、老挝、缅、高棉文之间的粘连只表示同一行，不算同一个词；韩文按空格成词，粘连音节会合并；"I"+"愛" 不合并 | — | [LetterSynthesizer.kt:109-166][sp-letter]、[LetterSynthesizerTest.kt:58-69][sp-t-letter] | [码]；spicy 原版 planWords 没排除 CJK，2–7 个粘连汉字唱满 1s 会被当成长音词 [推] |
| 长音判定 | lyricx | ≥1s 且 ≤6 个字就整词放大 5% 加阴影；包含 CJK，一个汉字也算 | — | 1s、≤6 | [StageComponents.swift:150-196][lx-comp-word] | [码] 条件太宽 |
| 长音的字母时间窗 | spicy、SP | Bloom 起点 +21ms、终点 +40ms；Spring 终点 −250ms；"保持音节节奏"时按各音节自己的时长给字母分时间（"per" 1.5s 三个字母、"fect" 0.3s 四个字母） | — | — | [Emphasize.ts:7-65][sl-emph]、[LetterSynthesizerTest.kt:90-112][sp-t-letter] | [码] |
| 长行的辉光尾巴 | KaraokeText | 整行唱完后，字形按下标每个错开 90ms 熄灭：60 个字形的长行，最后一个字在行尾之后 5.4s 才开始熄灭 | — | 0.09s × 下标 | [KaraokeRenderer.swift:59-72][kt-charsung] | [推] 长行会拖到下一行 |
| 抬升高度单位 | KaraokeText | 固定 1.4pt，不随字号变 | — | 1.4pt | [KaraokeConfiguration.swift:63-99][kt-config] | [码] |

### 未处理或处理不当

- **spicy 原版长音判定**：沿 `IsPartOfWord` 链合并时没有排除无空格文字，中日文粘连片段可能被当成一个长音词逐字母膨胀。[推] SP 已修正。
- **lyricx**：一个汉字唱满 1s 也会放大加辉光。[码]
- **KaraokeText**：时间按宽度平摊，标点和空格也吃时间；长行唱完后辉光拖好几秒。[码]/[推]

### 对我们的建议

- **渲染**：折行后的扫线有两种做法：①spicy 的"每个视觉行重新起暗 + 行末 500ms 点亮"；②KaraokeText 的"展开轴连续扫"。我们一行一个 `CAGradientLayer` 遮罩，折行时应该每个视觉行各有一段遮罩；先按 ①实现，Reach 表照抄（数值是事实），再用截图对照 AM 决定行末要不要 Rush。
- **排版**：粘连组整组换行、孤字保护、避头尾表、超长词按字母断，四条都照 SP 的 LineWrapper 实现（我们用 Core Text，规则相同）。
- **长音**：判定照 SP：2–7 字素、≥1000ms、非背景、非 RTL，无空格文字当词界；计划 §3.4 的"含汉字或假名且 ≥2 字 → 逐字弹簧上浮"正好接在这条规则后面。
- **聚合**：标记一行是"整行一个 span"时，写成 `lm:sync="line"`，不要输出一个覆盖整行的大音节（MixedSync 说明这种数据在 AM 里真实存在）。

---

## 9. 重复行与时间戳、LRC 怪写法、空行、前奏/间奏/尾奏、最后一行

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 一行 LRC 带多个时间戳 | SP | — | 展开成多行，按时间排序 | — | [LrcConverter.kt:27-74][sp-lrcconv]、[LrcConverterTest.kt:31-34][sp-t-lrcconv] | [码] |
| 同上 | lyricx | — | 展开 | — | [Lyrics.swift:18-71][lx-lrc] | [码] |
| 同上 | LyricFever | 第一次出现的那一行，文字里带着后面那个时间戳的原文（"[00:20.00]Chorus"） | 三套解析器各自出错：自写解析器在循环里用"剩下的字符串"建行；LRCLIB 正则 `(.*)` 一次吃掉整行，第二个时间戳根本不会再匹配；QQ 解析器取"本次匹配之后的全部文字" | — | [LyricsParser.swift:129-163][lf-parser-stamp]、[lyricJsonStruct.swift:145-164][lf-lrclib]、[QQMusicAPI.swift:180-224][lf-qq] | [码] 失败 |
| 时间戳的位数 | LyricFever | — | 自写解析器取方括号内容时少取最后一个字符：`[00:12.34]` 读成 12.3s，`[00:12]` 读成 **1s**；LRCLIB 正则只认两位小数，三位小数的行整行丢掉；QQ 解析器把小数部分 ×10，三位小数被放大 10 倍 | — | [LyricsParser.swift:129-163][lf-parser-stamp]、[lyricJsonStruct.swift:145-164][lf-lrclib]、[QQMusicAPI.swift:180-224][lf-qq] | [码] 严重失败 |
| `[offset:]` | LyricFever | — | 偏移值按**秒**加到每行上（应为毫秒），符号也反了 | — | [LyricsParser.swift:101-104][lf-parser-skip]、[:129-163][lf-parser-stamp] | [码] 失败：`[offset:500]` 让整首晚 500 秒 |
| `[offset:]` | SP | — | 正值表示歌词提前（减去） | — | [LrcConverter.kt:27-74][sp-lrcconv]、[RemoteLyricsAdapter.kt:179-199][sp-adapter-lrc] | [码] |
| 时间戳格式 | SP | — | 小数 1–4 位（取前 3 位）；`[mm:ss]` 没有小数也行；`.` 和 `:` 都可作小数分隔 | — | [LrcConverter.kt:13-15][sp-lrcconv-regex]、[:111-116][sp-lrcconv-stamp]、[LrcConverterTest.kt:76-79][sp-t-lrcconv] | [码] |
| 只有时间戳的空行 | SP（LrcConverter） | — | 空时间戳作为上一行的终点（"空的也算"） | — | [LrcConverter.kt:52-54][sp-lrcconv]、[LrcConverterTest.kt:14-29][sp-t-lrcconv] | [码] |
| 同上 | SP（渲染适配器） | — | 空行在算终点之前就被丢掉：上一行一直延续到下一句 | — | [RemoteLyricsAdapter.kt:179-199][sp-adapter-lrc] | [码] 和 LrcConverter 不一致 |
| 同上 | LyricFever | — | 以 `]` 结尾的整行都跳过：空时间戳行、`[ti:]` 这类标签行，**还有**以 "[x2]" 之类结尾的歌词行；之后再删掉文字为空的行 | — | [LyricsParser.swift:101-107][lf-parser-skip]、[SongObject+CoreDataClass.swift:18-33][lf-sentinel] | [码] 失败 |
| 空行、零宽字符行 | spicy | — | 去掉零宽字符和空白后为空的行剪掉；剪完一行不剩就当没有歌词 | — | [EmptyLines.ts:5-32][sl-emptylines] | [码] |
| 前奏点 | spicy | 首句起点 ≥3s 就插三点 | — | 3s（Minimal 5s） | [Syllable.ts:233-322][sl-intro-dots]、[lyrics.ts:10-12][sl-dotconst] | [码] |
| 间奏点 | spicy、SP | 行间隙 ≥3s 插三点；三点各占三分之一，整体提前 550ms 结束；结束前 500ms 开始收起 | — | 3s（5s）、550ms、500ms | [Syllable.ts:571-605][sl-gap-dots]、[lyrics.ts:362-363][sl-dotpad]、[LyricsTimelineBuilder.kt:52-68][sp-dots]、[RendererTimelineTest.kt:63-69][sp-t-timeline] | [码] |
| 间奏收起时的锚点 | SP | 三点开始收起（终点前 500ms）后，锚点交给间奏后的下一句，滚动和收起一起走 | — | 500ms | [ScrollPolicyController.kt:25-118][sp-scrollpolicy]、[ScrollPolicyControllerTest.kt:82-86][sp-t-scrollpolicy] | [码] |
| 同上 | spicy | Spring 风格、非平滑滚动时，离开间奏要先等 240ms 让三点收起；Bloom 或平滑滚动时同时走 | — | 240ms | [ScrollToActiveLine.ts:883-900][sl-dotwait] | [码] |
| 间奏 | lyricx | 间隙 ≥6s 插一条伪行，终点 = 下一句起点 − 0.25s；间奏结束后当前行直接交给下一句，不再点亮前面那行 | — | 6s、0.25s | [StageModel.swift:307-311][lx-stage-interlude]、[:271-290][lx-stage-index] | [码] |
| AM 的 `itunes:songPart` | spicy、SP | — | `Instrumental` 的 div 整段跳过；`Outro` 只在纯文本歌词里跳过 | — | [parser.ts:715][sl-songpart]、[:806][sl-songpart-l]、[:837][sl-songpart-s]、[TtmlLyricsParser.kt:164-213][sp-ttml-songpart] | [码] lyricx 不读 songPart |
| 最后一行 | spicy | 后面没有行时保留自己的终点；全部唱完后滚到最后一行 | 判断"后面没有行"用的是 `下一行起点 === 0` | — | [Syllable.ts:327-350][sl-hold]、[ScrollToActiveLine.ts:729-753][sl-allsung] | [码]；下一行恰好从 0 开始时会被误判为没有下一行 [推] |
| 最后一行 | lyricx、LyricFever | 最后一行一直是当前行；LyricFever 保持到曲长 + 5s 的假行 | 没时长时 +6s | 6s | [StageModel.swift:323-331][lx-stage-end]、[SongObject+CoreDataClass.swift:18-33][lf-sentinel] | [码] |
| 副歌重复的消歧 | SP Blend | — | 见 §15 | — | — | — |

### 未处理或处理不当

- **LyricFever 的 LRC 解析**：位数、多时间戳、offset、以 `]` 结尾的行，四处都错，而且三个解析器错法不同。一首带 `[offset:500]` 和三位毫秒的本地 LRC 会同时出现时间整体偏移、行丢失、文字里混着时间戳。[码]
- **SP 内部不一致**：空时间戳在 LrcConverter 里结束上一行，在渲染适配器里被丢掉，同一份 LRC 走不同路径，间奏表现不同。[码]
- **spicy 的"下一行从 0 开始"**：用 0 表示"没有下一行"。[推]

### 对我们的建议

- **LRC 解析（Go 和 Swift 两边）**：照 SP LrcConverter 的规则写一份共享测试：多时间戳展开；同时间戳的行不互相结束；空时间戳结束上一行；`[offset:]` 正值表示提前；小数 0–4 位；`[mm:ss]`、`[mm:ss.xx]`、`[mm:ss.xxx]`、`[mm:ss:xx]` 都能读。LyricFever 的四种错法可以直接拿来当反例用例。
- **间奏**：按计划 §3.4 用 ≥7s；空隙按组窗口算（含背景人声尾巴）；前奏只算到第一句主唱音节；三点放在下一句歌手那一侧；三点开始收起时就把锚点交给下一句。
- **最后一行**：用"有没有下一行"判断，不用 0 这种哨兵值；按计划末行多保持 200ms。

---

## 10. 文字：标点行、CJK 与拉丁混排、RTL、emoji、空白、撇号、连字符

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 只有标点或符号的行 | spicy | 只要去掉零宽字符和空白后还有字就保留："…"、"♪" 照样显示成一行 | — | — | [EmptyLines.ts:5-32][sl-emptylines] | [码] |
| 整首只有时间戳和"♪" | SP | — | 一个字母或数字都没有时判为"没有歌词"，不让它冒充逐行歌词排到前面 | — | [RemoteLyricsProvider.kt:175-191][sp-nowords] | [码] |
| 标点行在 Blend 里 | SP | — | 比较键（只留字母数字）为空，不参与配对 | — | [LyricsBlender.kt:99-160][sp-bl-pair] | [码] |
| 零宽字符 | spicy、SP | 渲染时去掉 U+200B、200E、200F、2060、FEFF；ZWJ、ZWNJ 保留（阿拉伯、印度文字和 emoji 要用）；缓存里的原文不改 | — | — | [StripZeroWidth.ts][sl-zw] | [码] |
| CJK 与拉丁混排 | SP | — | 合并音节、判长音时，无空格文字（汉字、假名、泰、老挝、缅、高棉，含扩展区）两侧都算词界；韩文按空格成词 | — | [LetterSynthesizer.kt:109-166][sp-letter]、[LetterSynthesizerTest.kt:58-69][sp-t-letter] | [码] |
| 同上 | spicy | — | 合并音节对 Han、假名、泰、老挝、高棉、缅文不合并 | — | [JoinSplitWords.ts:15-57][sl-join] | [码] |
| 同上 | lyricx | 每个 CJK 字（含 CJK 标点、全角字符、谚文）单独成一个"词"；一个 span 里有几个字时按字数线性插值时间 | — | — | [StageModel.swift:370-380][lx-stage-cjk]、[:382-496][lx-stage-words] | [码]；谚文按字拆开会破坏韩文按空格成词的换行 [推] |
| RTL | spicy | 第一个强方向字符是 RTL 就整行 `direction: rtl`；不拆字母；渐变方向镜像 | — | — | [isRtl.ts:6-29][sl-rtl] | [码] |
| RTL 对唱 | SP | 镜像：主唱在右 | — | — | [LyricsLayoutCalculator.kt:284-294][sp-layout-side] | [码] |
| RTL | KaraokeText | 展开轴从左往右累加，遮罩渐变也固定从左到右：RTL 文字的扫光方向可能是反的 | — | — | [KaraokeRenderer.swift:27-57][kt-unroll]、[:101-143][kt-layers] | [推] |
| RTL | lyricx、LyricFever | 无 | — | — | — | [码] |
| 字素切分 | spicy | `Intl.Segmenter` 按字素切；以 virama 或 ZWJ 结尾的字素并到下一个（泰米尔 "ஸ்ரீ" 不被拆坏） | — | — | [SplitLetters.ts][sl-splitletters] | [码] |
| emoji 与字符下标 | lyricx | 字符区间按扩展字素簇算："👨‍👩‍👧‍👦" 算 1 个 | — | — | [TimedTextMarkupLanguageParserTests.swift:76-90][lx-t-grapheme] | [码] |
| 彩色 emoji 填色 | SP | 先画白色字形，再用 SrcIn 盖上渐变：emoji 变成单色形状。注释说明原因：Skia 画彩色字形时忽略着色器，激活那一刻会从白色剪影跳成彩色 emoji | — | — | [LyricsRenderer.kt:109-131][sp-emoji] | [码] |
| 同上 | KaraokeText | 字形用 sourceIn 填色，emoji 失去颜色 | — | — | [KaraokeRenderer.swift:101-143][kt-layers] | [推] |
| 连字符、斜杠 | spicy、SP | — | 两段之间有 `-` `‐` `–` `—` `/` 就算词界："well-" + "known"、"Ah-" "ah-" "ah" 不合并 | — | [JoinSplitWords.ts:15-57][sl-join]、[LetterSynthesizerTest.kt:50-56][sp-t-letter] | [码] |
| 撇号 | SP | — | "don" + "'t" + "," 合成 "don't,"；Blend 的字符对齐把 "It'" + "s" 切开时再合回去 | — | [LetterSynthesizerTest.kt:50-56][sp-t-letter]、[BlendText.kt:172-185][sp-bt-unsplit] | [码] |
| 逗号 | spicy、SP | — | span 文字以逗号结尾时，不和下一个 span 粘成一个词 | — | [parser.ts:540-551][sl-ispartofword]、[TtmlLyricsParserTest.kt:29-41][sp-t-ttml-join] | [码] |
| 只有空白的 span | spicy、SP | — | 去掉空白后为空的 span 丢掉，但仍参与判断前一个 span 的词界 | — | [parser.ts:517-576][sl-buildsyl]、[TtmlLyricsParserTest.kt:56-60][sp-t-ttml-instr] | [码] |
| 一个音节里带空格（逐行转来的数据） | lyricx | 按空格拆开，时间按字数插值 | — | — | [StageModel.swift:382-496][lx-stage-words] | [码] |
| 增补平面的汉字 | SP Blend | — | 比较键按 UTF-16 单元判断是不是字母数字，代理对会被丢掉 | — | [BlendText.kt:30-36][sp-bt-key] | [推] |
| 双重转义 | SP | — | "Tom &amp;amp; Jerry" 这类再解一次 | — | [RemoteLyricsAdapter.kt:138-141][sp-adapter-entities] | [码] |

### 未处理或处理不当

- **spicy 的标点行**：纯标点、"♪" 的行会作为普通歌词行显示，参与滚动和景深。[码]
- **KaraokeText**：RTL 方向、彩色 emoji 都没处理。[推]
- **lyricx**：谚文按字拆。[推]
- **SP**：比较键丢增补平面汉字（扩展 B 起的字），这些字在配对和时间搬运里等于不存在。[推]

### 对我们的建议

- **排版（Swift）**：字素切分用 Core Text 的字形簇；virama/ZWJ 规则照 spicy；"无空格文字当词界"照 SP。RTL 不拆字母，扫线方向镜像。零宽字符只在显示时去掉，ZWJ、ZWNJ 保留。
- **emoji**：先截图看 AM 的彩色 emoji 在已唱/未唱时怎么显示，再决定按 SP 的做法画成单色形状，还是保留颜色只改不透明度。
- **聚合（Go）**：比较键按码点（rune）处理，不要按 UTF-16；纯标点行在对齐时跳过，但保留在输出里（它们在 AM 原文里就有）。

---

## 11. 读音、注音与译文对齐

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| AM 逐音节音译 | spicy、SP | 罗马音视图用音译 | 按 begin/end 匹配到音节：字符串相同，或者相差不超过 2ms（"10.5s" 和 "00:00:10.500"） | 2ms | [parser.ts:1327-1352][sl-translit-match]、[TtmlLyricsParser.kt:516-525][sp-ttml-translit]、[TtmlLyricsParserTest.kt:106-111][sp-t-ttml-translit] | [码] |
| 音译的词界 | spicy、SP | 罗马音视图按**音译自己**的词界成词（罗马字在日文原文不分词的地方断开） | fast-xml-parser 丢了 span 之间的空白，spicy 另扫一遍原始 XML 恢复；SP 直接从树里取 | — | [parser.ts:380-497][sl-translit-scan]、[PickDisplayText.ts:21-30][sl-pickpart]、[TtmlLyricsParserTest.kt:135-149][sp-t-ttml-roman] | [码] |
| 背景人声的音译 | spicy、SP | — | 依次找：背景段自己 key 的条目；行条目里的 x-bg 包裹；行的主唱 spans | — | [parser.ts:1308-1325][sl-bg-translit] | [码] |
| 中文音节的音译带前导空格 | SP | 字母按去掉空格后的文字拆 | — | — | [LetterSynthesizerTest.kt:114-133][sp-t-letter] | [码] |
| 长音的罗马音行 | SP | 罗马音行按自己的字母拆，用同一个时间窗 | — | — | [LetterSynthesizerTest.kt:166-181][sp-t-letter] | [码] |
| QQ 的假名注音 | lyricx | Stage 不显示 | 全曲一条 kana 流：一个数字（覆盖几个汉字）后跟读音；连续数字串算一个单位；拉丁字母不消耗；**标题、署名行也消耗读音**，所以必须在过滤行之前套用 | — | [QQMusicKanaParser.swift:8-80][lx-kana]、[QQMusicKanaParserTests.swift:120-150][lx-t-kana] | [码] 测试用真实 QQ 数据 |
| 系统分词注音 | lyricx | — | CFStringTokenizer 取拉丁转写，转成平假名，去掉和原文相同的首尾部分 | — | [Lyrics+Furigana.swift:14-96][lx-furigana] | [码] |
| x-roman | lyricx | 不显示 | 识别为侧轨后直接丢掉 | — | [Lyrics+TTML.swift:352-373][lx-ttml-role] | [码] |
| Genius 人工罗马音 | SP | — | 以本机机器罗马音为桥做单调 DP；我方一行最多吃 4 个连续的 Genius 行（Genius 常把一句拆两行）；相似度 <0.55 不配；括号部分分给背景行（≥0.5）；配错比保留机器读音更糟，所以只留有把握的 | 0.55、4、0.5 | [HumanRomanization.kt:16-133][sp-human-roma] | [码] 改编自 mild-lyrics，只借思路 |
| 两页对齐（原文页 ↔ 译文页） | SP | — | 按长度做平行文本对齐：动作有 1:1、2:1（合并）、1:2（拆分）、跳过；代价 = 6·ln²((译文长 + 4)/(原文长 × 全页长度比 + 4))，合并另加 2.2，跳过 4.5；段落起点做锚：两边同时起段且标题相同 −1.5、只是同时起段 −0.5、一边起段一边不起 +0.8；合并不跨段；两行共用一句译文时两行都拿到；一行拆成两句时拼起来 | 2.2、4.5、−1.5/−0.5/+0.8 | [HumanTranslation.kt:9-122][sp-page-align] | [码] |
| 译文配到我方行 | SP | — | 单调 DP，相似度 ≥0.85 才配；一句副歌在页面上出现多次、每次译文不同 → 有歧义，不填；译文和原文相同 → 不填；有背景行的行比较前先去掉括号 | 0.85 | [HumanTranslation.kt:124-183][sp-human-trans] | [码] |
| 多来源译文的优先级 | SP | — | 歌词自带 > Genius 人工 > 机器翻译，逐行取 | — | [HumanTranslation.kt:185-206][sp-combine] | [码] 逐行混用来源 |
| 按时间配译文 | lyricx | — | 两个指针按时间走，差 <20ms 才配；"//"（网易表示没有译文的占位）丢掉；`forceMerge` 只在行数相等时按下标配 | 20ms | [Lyrics+Merge.swift:4-39][lx-merge] | [码] |
| KRC 语言头里的译文 | lyricx | — | 按行序号对齐，取前"行数"条 | — | [KugouKrcParser.swift:25-62][lx-krc] | [推] 行数对不上时整体错位 |
| 译文过滤 | lyricx | — | 空的、和原文相同的、含"翻译由 / 歌词翻译 / 译者"的丢掉；`translationLanguages` 来自 Set，多语言时取哪种不确定 | — | [StageModel.swift:335-339][lx-stage-trans] | [码] |
| 机器翻译 | LyricFever | 原文下方 | 整首送 Apple Translation；返回条数 ≠ 行数就整首不用；失败时找出现 ≥3 行的非系统语言当源语言重试 | 3 行 | [SpotifyLyricsInMenubarApp.swift:333-353][lf-translate]、[viewModel.swift:1217-1239][lf-reallang] | [码] |
| 本地罗马音数组 | LyricFever | 按下标取 | 用 `compactMap` 生成，某行失败就少一项：后面每一行都显示**下一行**的罗马音，最后越界 | — | [SpotifyLyricsInMenubarApp.swift:365-373][lf-romaji]、[KaraokeView.swift:39-50][lf-romaji-view] | [码] 失败 |
| 罗马音的语言判断 | LyricFever | — | 逐行用 NLLanguageRecognizer：判成日文才用 Mecab，否则 `.toLatin` | — | [viewModel.swift:1018-1031][lf-romanize] | [推] 只有汉字的日文行会被判成中文，得到拼音 |

### 未处理或处理不当

- **按下标对齐**：LyricFever 的 `compactMap`、lyricx 的 KRC 译文都按下标对齐，数组长度一变就整体错位。[码]/[推]
- **lyricx 的 20ms**：只配时间差 <20ms 的译文，来源自带的译文时间戳稍有偏差（常见几十毫秒）就配不上。[推]
- **SP 的 Blend**：译文、读音不在 Blend 里，Blend 出来的文档只能靠后面那套 Genius/机器翻译管线补。[码]

### 对我们的建议

- **聚合（Go）**：计划 §2.3 第 8 步"先在来源自己的行上挂好译文（时间戳相等或 ±150ms），再沿行对齐转到基准行"是对的，比 lyricx 的 20ms 宽容，也不会像按下标那样整体错位。再补三条：①同一句副歌各次译文不同 → 不填（SP 的歧义规则）；②译文和原文相同 → 不填；③拆并的行用 SP 的长度比 DP 作为文本匹配的补充（代价公式、2.2/4.5、段落锚点都可直接用）。全部用"对不上就留空"，不要按下标兜底。
- **读音**：逐音节音译按时间匹配，容差 2ms；罗马音视图用音译自己的词界。QQ 的 kana 流在**去掉任何行之前**套用。
- **渲染**：音译行的字母拆分、时间窗和原文共用（SP 的做法）。

---

## 12. "家具"行：署名、段落标题、说话人、标题卡、假时间戳、正文里的译文、括号说明

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 署名、版权 | SP | — | 从两端向内连续删：中文"角色：名字"；`OP/SP/ISRC：`；"未经…许可"、"著作权"、"版权所有"、"不得…翻唱"、"TME享有"、"本歌曲"；拉丁角色词 + 冒号；"Role : Name"（冒号前有空格）；拉丁词 + 全角冒号；"Recorded/Mixed at…"；`℗` `©`。连续段不限长度（BTS《Dynamite》有 21 行），标题卡只在前 8 行里找 | 8 行 | [LyricsFurniture.kt:14-84][sp-lf-const]、[LyricsFurnitureTest.kt:19-44][sp-t-lf] | [码] |
| 段落标题 | SP | — | "[Verse 1]"、"Chorus:"、"副歌"、"主歌"、"间奏"… 整行删，不限位置 | — | [LyricsFurniture.kt:14-68][sp-lf-const] | [码] |
| 标题卡"歌名 - 歌手" | SP | — | 两种顺序都认，连写也认；只要歌名完全相同，署名可以是别的写法或文字（"dØtcØmmie"、"TK from 凛冽时雨"）；比较前去掉括号里的 feat. | — | [LyricsFurniture.kt:138-168][sp-lf-card]、[LyricsFurnitureTest.kt:46-75][sp-t-lf] | [码] |
| 计时源开头的标题卡 | SP Blend | — | 开头连续的标题卡全部删 | — | [BlendDonors.kt:55-85][sp-bd-shape] | [码] |
| 署名 | lyricx | 不显示 | 只看前 40s：命中署名正则，或"以歌名开头且含 ' - '" | 40s | [StageModel.swift:299-356][lx-stage-lines]、[:358-368][lx-stage-credit] | [码]；末尾的署名不删 |
| YRC 的署名、版权行 | SP | — | 逐行判；"…版权…："额外删；只有署名时当没有歌词 | — | [NetEaseLyricsProvider.kt:131-171][sp-yrc]、[YrcToTtmlTest.kt:28-47][sp-t-yrc] | [码] |
| "纯音乐，请欣赏" | SP | — | 去掉署名后 ≤3 行、而且含"纯音乐 / 请欣赏 / 没有填词 / 暂无歌词 / instrumental / no lyrics" → 当作没命中；真实歌词里提到这些词不算 | ≤3 行 | [BlendDonors.kt:17-53][sp-bd-credit]、[ProviderTextTest.kt:29-37][sp-t-provtext] | [码] |
| LRC 假时间戳 | SP | — | 有字的行之间不到 2 个不同的时间戳（只有一行的歌除外）→ 降为纯文本，去掉标签行。针对 QQ 把未计时文本放进同步字段、酷我每行都打成歌曲结尾时间 | 2 个 | [RemoteLyricsProvider.kt:193-211][sp-fake]、[RemoteLyricsQualityTest.kt:77-109][sp-t-quality] | [码] |
| Blend 读 LRC 时的假时间戳 | SP | — | 不同时间戳 <2 个 → 当纯文本读 | 2 个 | [BlendDocument.kt:121-143][sp-bdoc-fromlrc] | [码] |
| 假逐字 | SP | — | 各音节时长的最大最小差 <6ms、且最短的 >1.2s（也就是把行长平均分给每个词）→ 退回逐行 | 6ms、1.2s | [BlendDonors.kt:14-15][sp-bd-fakeconst]、[:174-182][sp-bd-unfake] | [码] |
| 网易全部在 0 的假歌词 | LyricFever | — | 最后一行起点是 0 → 丢掉 | — | [viewModel.swift:854-859][lf-netease-fake] | [码] |
| LRCLIB 空响应 | LyricFever | — | 响应 <100 字节当没有歌词 | 100B | [viewModel.swift:905-911][lf-lrclib-size] | [码] |
| 模型生成的逐字 | SP | — | lrc.red 的 AI 逐字只保留行起点和 Apple 的文字：行终点 = 下一行起点（最多 10s），末行 +6s | 10s、6s | [BlendDocument.kt:58-74][sp-bdoc-starts]、[LyricsBlendsTest.kt:79-115][sp-t-blends] | [码] 只信模型的行起点 |
| 正文里塞进的译文行 | SP | — | 统计"相邻两行文字种类不同"的转折；后一行"挤压"（每个音节或每个字 <0.06s，或逐行时和前一行同一时间戳）的转折 ≥3 个、并且占同类转折的 ≥1/4 → 删掉所有"主语言行 → 译文语言行"的后一行。真双语歌没有挤压行，单个挤压的和声也不会触发 | 0.06s、3、1/4 | [LyricsFurniture.kt:170-212][sp-lf-trans]、[LyricsFurnitureTest.kt:52-68][sp-t-lf] | [码] |
| 酷我 LRCX 里的译文行 | SP | — | 词全部是 `<0,0>` 的行是译文，丢掉；"歌词翻译由…提供"丢掉 | — | [QqAndKuwoProviders.kt:138-185][sp-kuwo] | [码] |
| YRC 的相对时间 | SP | — | 第一个词起点 + 1s 仍早于行首 → 当成相对时间，加回行首 | 1s | [NetEaseLyricsProvider.kt:131-171][sp-yrc]、[YrcToTtmlTest.kt:13-26][sp-t-yrc] | [码] |
| 方向说明 | SP | — | "(x2)"、"(Repeat)"、chorus、instrumental、interlude 不当背景人声，留在行里 | — | [BackgroundVocals.kt:6-107][sp-bgvocals] | [码] |
| 叫喊词 | SP Blend | — | yeah、oh、ooh、ah、hey、la、baby、one…four 等；整行都是这些词才算"叫喊"；挂成背景的流浪和声另限 ≤4 个词 | 4 词 | [BlendText.kt:17-26][sp-bt-cries]、[:56-69][sp-bt-kin] | [码] |
| QRC 结尾 "~ end ~" | SP | — | 当署名删 | — | [BlendDonors.kt:17-53][sp-bd-credit] | [码] |
| 演唱者前缀 | 全部 | 当正文显示 | 没有 | — | — | [码] |
| LyricFever | — | — | 没有署名过滤；`[ti:]` 等标签行只是碰巧被"以 ] 结尾"的规则跳过 | — | [LyricsParser.swift:101-107][lf-parser-skip] | [码] |

### 未处理或处理不当

- **演唱者前缀**：五个仓库都没有。[码]
- **lyricx 的署名**：只删前 40 秒，结尾的制作名单原样显示。[码]
- **SP 的段落标题**：中间位置的 "[Chorus]" 会被删，但如果某首歌真的唱 "Chorus:"（极少）也会被删。[推]
- **SP 的同时间戳译文**：只在中文目录的抓取路径里清理；本地 LRC 文件不走这一步，同时间戳的译文行会作为第二行同时显示（§2）。[推]

### 对我们的建议

- **聚合（Go）**：计划 §2.3 第 1 步的清洗规则，可以直接参照 SP 的这一套：①署名从两端连续删，标题卡只在前 8 行找，署名段长度不设上限；②段落标题整行删；③"纯音乐"说明 ≤3 行时整份丢弃；④LRC 不足 2 个不同时间戳 → 降为纯文本；⑤假逐字（时长差 <6ms 且都 >1.2s）→ 降为逐行；⑥正文里的译文用"挤压"判据：每单位 <0.06s 或与前一行同时间戳，≥3 处且 ≥1/4；⑦酷我 `<0,0>` 行是译文；⑧YRC 相对时间加 1s 容差。正则只能参照、不能照抄（mild-lyrics 许可证不明）。
- **演唱者前缀**：自己写。只认"零时长的独立前缀行"和行首"短名字 + 冒号"，并且同一个名字在全曲出现 ≥2 次才算；拉丁短名 + 全角冒号的写法和 SP 的署名规则冲突，先判前缀，再判署名。

---

## 13. TTML 解析怪癖

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 用 `dur` 不用 `end` | 全部 | — | 都不支持 `dur`。spicy、SP 当成缺 end（延续到下一个起点），而且判断词粘连时要求 begin、end 都在，所以这些音节永远不粘连；lyricx 只留起点，不生成结构化逐字 | — | [parser.ts:275-363][sl-scanner]、[TtmlLyricsParser.kt:356-381][sp-ttml-touch]、[TimedTextMarkupLanguageParserTests.swift:92-104][lx-t-noend] | [码] |
| 时间格式 | spicy、SP | — | clock-time `[hh:]mm:ss[.f]`，4 段时第 4 段是 SMPTE 帧，直接丢；offset-time `12.5s`、`300ms`、`2m`、`1.5h`、无单位；`f`、`t` 需要帧率，不支持；负值、非有限值无效 | — | [parser.ts:1093-1154][sl-time]、[TtmlLyricsParser.kt:527-558][sp-ttml-time]、[TtmlLyricsParserTest.kt:97-104][sp-t-ttml-time] | [码] |
| 时间格式 | lyricx | — | 只认无单位秒、`M:SS.mmm`、`H:MM:SS.mmm`；`12.5s` 解析失败，`<p>` 的 begin 按 0 算 | — | [Lyrics+TTML.swift:428-469][lx-ttml-time] | [码] 失败：SP Blend 写出的 `12.345s` 格式在 lyricx 里全部落到 0:00 |
| 嵌套的音节 span | lyricx | — | 内层 span 成为外层"词"的音节（"Hel" + "lo" 同属一个词）；外层没写时间时用内层首尾的时间 | — | [Lyrics+TTML.swift:333-414][lx-ttml-span]、[TimedTextMarkupLanguageParserTests.swift:37-56][lx-t-nested] | [码] |
| 同上 | spicy、SP | — | 正文只看 `<p>` 直接子 span 自己的文字：没有自身文字的外层包裹被跳过，也不往里找，整个词丢掉。音译部分会往里找 | — | [parser.ts:517-576][sl-buildsyl]、[TtmlLyricsParser.kt:356-381][sp-ttml-touch] | [推] 按代码推演 |
| span 之间的非空白裸文字 | spicy、SP | — | `<p>` 有 span 时，裸文字不进任何音节，丢掉 | — | [parser.ts:836-1021][sl-syllable-loop]、[TtmlLyricsParser.kt:385-399][sp-ttml-linetext] | [推] |
| 同上 | lyricx | — | 留在行文字里，并到前一个音节（没有自己的时间） | — | [Lyrics+TTML.swift:137-148][lx-ttml-chars]、[StageModel.swift:382-496][lx-stage-words] | [码] |
| 词粘连 | spicy | — | fast-xml-parser 把文本节点合成一个 `#text`，span 之间的空白丢了。于是在原始 XML 里按 begin+end 找每个 span 的开标签，看闭合标签后面是不是紧跟 `<`；游标只往前走，免得匹配到 head 里时间相同的音译 | — | [parser.ts:275-363][sl-scanner]、[:540-551][sl-ispartofword] | [码]；两个 span 的 begin、end 完全相同时可能取错 [推] |
| 同上 | SP | — | 直接看树：下一个兄弟节点是元素（中间没有文本）、下一段不以空白开头、本段不以空白或逗号结尾，才粘连 | — | [TtmlLyricsParser.kt:356-381][sp-ttml-touch]、[TtmlLyricsParserTest.kt:29-41][sp-t-ttml-join] | [码] 比 spicy 稳 |
| 没写 `itunes:timing` | spicy、SP | — | 按结构推断：有 ≥2 个计时 span 的行就是逐字；有计时就是逐行；否则纯文本。认不出的值整份拒收（SP 另认小写和 static、syllable） | — | [parser.ts:661-678][sl-timing-type]、[:1156-1178][sl-infer]、[TtmlLyricsParser.kt:108-162][sp-ttml-type] | [码] |
| `<p>` 直接挂在 body 下 | spicy、SP | — | 当成一个 div | — | [parser.ts:499-507][sl-divs]、[TtmlLyricsParser.kt:143-150][sp-ttml-divs] | [码] |
| 逐字文档里没有 span 的 `<p>` | spicy、SP | 整行当一个音节 | — | — | [parser.ts:873-888][sl-fallback-p]、[TtmlLyricsParser.kt:222-231][sp-ttml-fallback] | [码] |
| 只有 x-roman 的 `<p>` | spicy、SP | 原文视图为空，罗马音视图显示 | 保留 | — | [TtmlLyricsParserTest.kt:135-149][sp-t-ttml-roman] | [码] |
| BOM、声明前的空白 | SP | — | 去掉再解析 | — | [TtmlLyricsParser.kt:53-79][sp-ttml-bom]、[TtmlLyricsParserTest.kt:62-73][sp-t-ttml-bom] | [码] |
| `&nbsp;`、数字实体 | spicy、SP | — | `&nbsp;` 读成 U+00A0；spicy 关掉库的实体处理后自己解码，数字实体拒绝代理区和控制字符 | — | [parser.ts:207-273][sl-entities]、[TtmlLyricsParser.kt:53-79][sp-ttml-bom] | [码] |
| `&nbsp;` | lyricx | — | Foundation `XMLParser` 不认识这个实体，整份解析失败 | — | [Lyrics+TTML.swift:101-107][lx-ttml-parse] | [推] |
| 命名空间前缀 | spicy、SP | — | 按字面名字匹配（`ttm:role`、`itunes:key`、`xml:id`），换了前缀就认不出 | — | [TtmlLyricsParser.kt:17-27][sp-ttml-prefix] | [码] |
| 同上 | lyricx | — | `itunes:key` 或 `key`、`ttm:role` 或 `role` 都认 | — | [Lyrics+TTML.swift:218-234][lx-ttml-line]、[:333-414][lx-ttml-span] | [码] |
| `<p>` 里的缩进 | lyricx | — | 第一个 span 前的缩进空白从字符下标里减掉，避免整体错位 | — | [Lyrics+TTML.swift:241-247][lx-ttml-lead]、[TimedTextMarkupLanguageParserTests.swift:58-74][lx-t-indent] | [码] |
| 多个 `iTunesMetadata` | spicy、SP | — | 音译合并；songwriters 取第一个有的 | — | [parser.ts:1204-1258][sl-itm-multi] | [码] |
| 多种语言的译文 | SP | — | 只取第一个 `<translation>` 块 | — | [TtmlLyricsParser.kt:412-446][sp-ttml-translations] | [码] |
| 同上 | lyricx | — | 按语言全部存下 | — | [Lyrics+TTML.swift:171-216][lx-ttml-meta]、[:309-326][lx-ttml-transattach] | [码] |
| 坏掉的 XML | SP | — | 解析异常就返回空歌词，不崩溃；空的或坏的 TTML 不能冒充逐字（按实际解析结果定质量） | — | [TtmlLyricsParser.kt:30-36][sp-ttml-catch]、[RemoteLyricsProvider.kt:157-173][sp-quality] | [码] |
| 只有空白的 span、Instrumental 段 | spicy、SP | — | 跳过 | — | [TtmlLyricsParserTest.kt:56-60][sp-t-ttml-instr] | [码] |
| 没有 `itunes:key` | 三个解析器 | — | 行照样保留，只是找不到译文和音译 | — | — | [码] |
| `xml:space` | 全部 | — | 不处理 | — | — | [码] |
| `ttm:agent`、`itunes:songPart` | lyricx | — | 都不读 | — | [Lyrics+TTML.swift:218-234][lx-ttml-line] | [码] |
| AMLL 内联角色 | lyricx | — | x-translation 按 `xml:lang` 存；x-bg 只存文字；x-roman 丢掉 | — | [Lyrics+TTML.swift:352-373][lx-ttml-role]、[LyricXLocalTests.swift:6-25][lx-t-amll] | [码] |

### 未处理或处理不当

- **`dur`**：五个仓库都不认。我们的输出不能用 `dur`。[码]
- **lyricx 不认 `12.345s`**：对 SP Blend 写出的 TTML 来说是致命的。[码]
- **spicy、SP 丢嵌套和裸文字**：AMLL 系、手写 TTML 偶尔会这样写。[推]
- **前缀写死**：spicy、SP 只认 `ttm:`、`itunes:` 这两个前缀。[码]

### 对我们的建议

- **我们的 TTML 输出**（计划 §1.2 已基本满足，这里补足"别人家解析器也读得懂"的条件）：①每个计时 span 都写 `begin` 和 `end`，不用 `dur`；②时间用 `m:ss.mmm`（spicy、SP、lyricx 都认），不用 `12.345s`（lyricx 不认）；③不嵌套主唱音节 span（spicy、SP 会丢）；④span 之间只放空白；⑤前缀固定写 `ttm:`、`itunes:`；⑥head 声明所有 agent；⑦每个 `<p>` 带 `itunes:key`。
- **我们的 TTML 解析（Swift）**：比别人宽松：认 `dur`；认嵌套 span（照 lyricx）；认 span 之间的裸文字（并到前一个音节，标为无时间）；按命名空间 URI 而不是前缀匹配；`&nbsp;` 预先替换；BOM 先去掉；解析失败时整份降级，不崩溃。粘连判断用树结构，不要学 spicy 去扫原始 XML。

---

## 14. 时钟：跳转、拖动、倍速；"保持到下一行"

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 怎么判断是跳转 | spicy | 两帧之间位置变化 >1000ms，就强制瞬移滚动；暂停时位置一变也强制重新定位（不等用户滚动的冷却） | — | 1000ms | [ScrollToActiveLine.ts:63-66][sl-drastic]、[:650-677][sl-forcescroll] | [码] |
| 同上 | SP | 变化 >1s，或从 >1s 回到 ≤100ms（重新播放）→ 直接跳；跳进两行之间的空当 → 落到最后一个已开始的行；平时两行之间视图不动 | — | 1s、100ms | [ScrollPolicyController.kt:25-118][sp-scrollpolicy]、[ScrollPolicyControllerTest.kt:66-104][sp-t-scrollpolicy] | [码] |
| 提前滚动不算跳转 | SP | 中途打开 800ms 的提前量，不会被当成一次跳转：判断跳转用真实时间，选行用提前后的时间 | — | — | [ScrollPolicyControllerTest.kt:88-104][sp-t-scrollpolicy] | [码] |
| 向后跳 | SP | 跳回去以后，后面那些"已经唱过"的行把弹簧状态清掉，重新从未唱开始 | — | — | [LyricsAnimator.kt:440-447][sp-anim-forget]、[SeekBackTest.kt][sp-t-seekback] | [码] |
| 时间的纯函数 | spicy（Bloom）、KaraokeText | 抬升、扫光、长音都是 t 的闭式函数：跳转后直接落在正确姿态，不用"播放"一遍过渡 | — | — | [LyricsAnimator.ts:1504-1563][sl-floatcap]、[KaraokeRenderer.swift:59-99][kt-envelopes] | [码] |
| 唱完后的回落 | spicy（Bloom） | 行唱完后用同一条抬升弹簧回落；回落的起点取"看到它变成已唱的时刻"，跳过去的行直接用自己的终点 | — | — | [LyricsAnimator.ts:2153-2200][sl-settle] | [码] 跳转后不会补播回落 |
| 点击行跳转 | spicy | 跳到行首前 300ms（Spotify 跳转后约有 300ms 淡入，会吞掉第一个音节） | — | 300ms | [lyrics.ts:249-259][sl-seekfade] | [码] |
| 倍速 | SP | 速度一变，两级预测器都作废，在测得的位置重新起锚；外推 = 锚点 + 经过时间 × 速度 | — | — | [PlaybackClock.kt:55-80][sp-clock]、[LyricClock.kt:95-130][sp-lyricclock] | [码] |
| 倍速 | spicy、lyricx、LyricFever | — | 不考虑速率 | — | — | [码] |
| 锚点容差 | lyricx | 新旧状态相差 <1.5s 不替换，1.5s 以内的误差一直留着 | — | 1.5s | [LXPlayerAppleMusic.m:84][lx-tolerance] | [码] |
| 换行时机 | LyricFever | 每行 sleep 到下一行；sleep 期间的跳转要等它醒来才知道 | — | — | [viewModel.swift:314-353][lf-updater] | [推] 长间奏里跳转，几十秒不更新 |
| 保持到下一行 | spicy、SP | Bloom 和淡出模式：间隙 <3s（5s）而且下一行在本行结束之后才开始，就把本行终点延到下一行起点；另存本行真实终点（LeadEndTime），算滚动时长用。提前滚动之后，上面那些自己的词已经唱完的行显示为已唱，哪怕时间还没到 | — | 3s（5s） | [Syllable.ts:327-350][sl-hold]、[LyricsTimelineBuilder.kt:1-50][sp-timeline]、[LyricsAnimator.ts:1259-1280][sl-bloomstate]、[BloomMotionTest.kt:287-297][sp-t-bloom-early] | [码] |
| 保持到下一行 | lyricx | 当前行 = 最后一个已开始的行（间奏除外），文字高亮一直保持到下一行；逐字只填到词尾 | — | — | [StageModel.swift:271-290][lx-stage-index] | [码] |
| 保持到下一行 | LyricFever | 当前行保持到下一行开始（没有终点）；最后一行保持到曲长 + 5s | — | — | [viewModel.swift:276-300][lf-upcoming]、[SongObject+CoreDataClass.swift:18-33][lf-sentinel] | [码] |

### 未处理或处理不当

- **spicy、lyricx、LyricFever 不管倍速**：0.75× 或 1.25× 播放时，外推时间每秒偏 0.25s，只能靠下一次锚点拉回。[码]
- **lyricx 的跳转**：当前行一变就整列弹簧加逐行延迟一起动，跳很远时也是这样走过去，没有"太远就瞬移"的分支。[推]
- **spicy 的回落**：跳转经过某行后，那一行的回落从它的终点算起，不会补播动画，这是对的；但 Spring 风格的弹簧依赖帧间隔，跳转后会有一段追赶。[码]/[推]

### 对我们的建议

- **时钟**（计划 §3.2）：再补两条：①速率变化时作废平滑器、按测得位置重新起锚（SP 的做法）；②判断跳转用真实时间，选滚动目标用"领先时钟"，两者分开，这样打开提前量不会被当成跳转。
- **跳转**：位置变化 >1s 或从 >1s 回到 ≤100ms → 直接跳；跳进空当落到最后一个已开始的行；向后跳时把后面已唱行的弹簧状态清零。抬升和扫线都写成 t 的纯函数，跳转后直接得到正确姿态（计划 §3.5 已经是"每帧对弹簧闭式解求值"）。
- **保持到下一行**：计划的"间隔 <7s 保持"要加两个限制：只在下一行起点晚于本行终点时延长（不延长本来就重叠的行），而且另外保存本行真实终点，滚动提前量和"已唱"判断都用真实终点。

---

## 15. 跨源合成：SP 的 Blend（与我们的聚合服务最接近）

> 默认关闭（Settings → Sources）。一个**基底**（排在它上面、时间质量最好的那份，通常是 Spicy API 返回的 AM 逐行歌词）加一个**计时源**（QQ、酷狗、网易、酷我的逐字），可选第二个计时源补洞。只借时间不借字：屏上每个字都来自基底。以下只记思路和阈值。

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 选基底 | SP Blend | — | 排在 blend 上面的答案里按时间质量排序取第一；都没有时用 LRCLIB 兜底。上面没有 AM 自己的歌词、而 lrc.red 有模型逐字时，把模型结果当"Apple 的行"，只留行起点 | — | [LyricsBlends.kt:35-130][sp-blends]、[BlendDocument.kt:58-74][sp-bdoc-starts] | [码] |
| 计时源整形 | SP Blend | — | 去署名、标题卡、"纯音乐"；括号和声提成背景组；假逐字退回逐行 | 见 §12 | [BlendDonors.kt:55-85][sp-bd-shape] | [码] |
| 比较键 | SP Blend | — | 只留字母和数字，转小写；中文按字比；**没有简繁归一** | — | [BlendText.kt:30-36][sp-bt-key] | [码] |
| 比较前去掉"另列为背景行"的和声 | SP Blend | — | 基底文字里的括号段，如果和计时源某个背景组是同一句（短串包含在长串里、多出来的不超过 20%），先删掉再比 | 20% | [LyricsBlender.kt:162-175][sp-bl-unaside]、[BlendText.kt:56-69][sp-bt-kin] | [码] |
| 行配对 | SP Blend | — | 先用 difflib 的匹配块取完全相同的行；再在相邻已配对行留下的窗口里找近似行：长度比 ≥0.65、不是"一方是另一方的完整片段"（最长公共块 ≥ 短串的 95%）、相似度 >0.75 取最高；配对数 ≥ 较短一方非空行数 × 0.55 才认为是同一首 | 0.65、0.95、0.75、0.55 | [LyricsBlender.kt:99-160][sp-bl-pair] | [码] 窗口内找近似行，所以整首把 "could have" 写成 "can have" 也能配上 |
| 重复段消歧 | SP Blend | — | 每对行的时间差，和前后各 3 对的中位数比；只判"这句在两边出现的次数或序号不一样"的配对，差 >0.75s 就丢掉；少于 4 对不做 | 0.75s、±3、≥4 | [LyricsBlender.kt:213-241][sp-bl-timely] | [码] |
| 字符流重切（拆行、并行） | SP Blend | — | 配对不全时：计时源所有音节的字母连成一串，基底所有行的字母连成一串，quick_ratio 和 ratio 都 ≥0.80 才做；按**基底的断行**把计时源音节切成行；每个音节只归一行，按顺序单调 | 0.80 | [LyricsBlender.kt:177-211][sp-bl-restream] | [码] |
| 一个音节只计时一行 | SP Blend | — | 已配对行如果用了被重切行占走的音节：重切版计时的词不少于原来、离基底这行的跨度不远于原来 +0.5s，就改用重切版；循环到不再变 | 0.5s | [LyricsBlender.kt:288-322][sp-bl-oneowner] | [码] |
| 漂移度量 | SP Blend | — | 各配对行的偏移先减去中位数（扣掉两个时钟的固定差），再取中位绝对偏差；少于 6 行不算 | ≥6 行 | [LyricsBlender.kt:254-286][sp-bl-wander] | [码] |
| 两个计时源谁当主 | SP Blend | — | 主源整体偏移 >0.05s、次源偏移比它小 0.05s 以上、次源漂移不比它大 0.05 以上 → 互换（判断哪份时间属于这次录音） | 0.05 | [LyricsBlender.kt:324-334][sp-bl-inorder] | [码] |
| 问题行换源 | SP Blend | — | 主源这行漂移 >0.75s，或 >34% 的音节起点是"猜的"（按字数均分出来的）→ 问次源；次源这行漂移 ≤0.5s，并且（主源漂移 >0.75s，或猜测比例低 ≥20 个百分点）才换；主源完全放不下的行也问次源；次源漂移 >0.5s 的行只借节奏，起点用基底，长度 ≤1.6 倍空间才用 | 0.75、0.34、0.5、0.20、1.6 | [LyricsBlender.kt:336-382][sp-bl-astray]、[:715-752][sp-bl-spare] | [码] |
| 行起点 | SP Blend | — | 投票：和所有其他票都差 >1.5s 的票剔除；剩下 ≥3 票且最大最小差 >0.35s 取中位数，否则取最早；**能把计时源音节套上基底文字的行，直接用计时源的起点** | 1.5s、0.35s | [LyricsBlender.kt:384-400][sp-bl-agree]、[:777-797][sp-bl-start] | [码] 基底只有一份、计时源一份时，投票只在套不上的行起作用 |
| 只借时间不借字 | SP Blend | — | 两边比较键相同就按长度切；不同就做字符对齐（相似度 ≥0.75，重切来的行 ≥0.65），把计时源的切点搬到基底的字上，并吸附到基底的词边界：在对齐给出的范围里找离投影位置最近的词界，一样近取后面的；切点落在词中间时退回上一个词尾再越过空格；开括号、开引号归后一个词（"destiny (destiny)"）；计时源某段搬过来没有字母时，只延长前一段；剩下的字并进最后一段；被撇号切开的词（"It'" + "s"）合回去；一段里有几个词时按字符数均分，后面的标为"猜的" | 0.75、0.65 | [BlendText.kt:89-223][sp-bt-relay] | [码] 和计划 §2.3 第 7 步"切点吸附到词边界"是同一件事 |
| 行终点 | SP Blend | — | 所有来源测得的终点里取**最早**的；不早于末音节终点；没有终点 → 末音节终点或起点 + 4s；最短 0.05s；再按 §4 的 0.35s / 0.15s 两条规则收放 | 4s、0.05s、0.35s、0.15s | [LyricsBlender.kt:836-863][sp-bl-end] | [码] |
| 基底文字里的括号和声 | SP Blend | — | 从计时源的背景组里找同一句（或同为叫喊）、起点在行 ±2s 内的，按"同一句优先、长度差小、起点差小"取最近的；用基底的字套它的时间 | ±2s | [LyricsBlender.kt:554-606][sp-bl-peelbracket] | [码] |
| 计时源把行尾和声并在行里 | SP Blend | — | 计时源这一行少了基底行尾那段、而计时源另有一行正好是它 → 剥出来当背景 | ±2s | [LyricsBlender.kt:402-438][sp-bl-peelaside] | [码] |
| 借错了副歌的修复 | SP Blend | — | 基底自己的起点单调（否则不做）、≥4 个起点时，取起点的最长不下降子序列；不在里面、并且同一句的另一次出现就在 1.5s 内的行，退回基底自己的时间 | 1.5s | [LyricsBlender.kt:608-649][sp-bl-instep] | [码] |
| 防重叠 | SP Blend | — | 见 §4：保留基底自带的重叠，只剪末音节 | 0.05s | [LyricsBlender.kt:877-894][sp-bl-giveway]、[:961-1007][sp-bl-nooverlap] | [码] |
| 谁都没配上的行 | SP Blend | — | 两个已定位行之间正好夹着一行没定位的，计时源在这段空当（前一行终点前 0.6s 到后一行起点）里又**正好只有一行**不是叫喊的 → 借它的时间 | 0.6s | [LyricsBlender.kt:486-514][sp-bl-dark] | [码] |
| 没地方放的和声 | SP Blend | — | 计时源里没用上的行：≤4 个词，是叫喊或者别处同时有人唱；起点不晚于宿主行终点 + 0.6s；宿主行的文字和背景里都没有；和已有的声部不重复（重叠 > −0.15s 算重复）→ 挂到起点之前最近一行当背景；宿主终点可以延长，但不越过下一行起点 | 4 词、0.6s、0.15s | [LyricsBlender.kt:516-552][sp-bl-strays] | [码] |
| 退位 | SP Blend | — | blend 的质量不如计时源本身、或没时间的行比例比计时源高 ≥35%、或缺了计时源 >15% 的内容（两者共享 ≥85%）→ 改为输出"用基底措辞重写过的计时源文档" | 35%、15%、85% | [LyricsBlender.kt:77-97][sp-bl-standdown]、[:913-959][sp-bl-reworded] | [码] |
| 质量 | SP Blend | — | ≥50% 的行有音节才算逐字 | 50% | [BlendText.kt:76-87][sp-bt-quality] | [码] |
| 多个 blend 并列 | SP Blend | — | 同一质量、连续排着的几个 blend 里，漂移比第一个低 max(0.015, 第一个的 20%) 以上的提到最前；不越过不是 blend 的答案 | 0.015、20% | [LyricsBlends.kt:49-80][sp-blends-steady]、[LyricsBlendsTest.kt:117-131][sp-t-blends] | [码] |
| 输出 | SP Blend | — | 放不下的行不写时间，交给解析器放进空当；音节之间不同词时补空格；背景组写成 `x-bg` | — | [BlendDocument.kt:149-205][sp-bdoc-tottml] | [码] |
| 端到端测试 | SP Blend | — | 虚构 8 行歌词、两段副歌重复；计时源把 "I'll" 写成 "Ill"、"water's" 写成 "waters"，时钟晚 0.12s。结果：基底的拼写、计时源的时钟（第 4 行 25.12s），词起点严格递增 | — | [LyricsBlendsTest.kt:14-63][sp-t-blends] | [码] |

### 未处理或处理不当

- **采用计时源的时钟**：能套上字的行，起点直接用计时源的；基底只决定文字。计时源整体早 0.3s，输出就整体早 0.3s。"谁当主"只在两个计时源之间比偏移，不会把偏移修正回来。[码]
- **只有 1 个基底 + 最多 2 个计时源**：没有 N 路对齐，也没有分块偏移、斜率检查。[码]
- **没有简繁归一，丢增补平面汉字**：网易繁体、AM 简体的同一首歌配不上；扩展区汉字在比较键里消失。[码]/[推]
- **译文、读音不在 Blend 里**：Blend 只合成文字、逐字时间和和声。[码]
- **两票投票偏早**：只有基底和一个计时源两票、又差不到 1.5s 时取较早的那个（只在套不上字的行起作用）。[码]
- **没定位的行**：输出不写时间，由解析器放进空当；同一空当里有几行时它们同时激活（§2）。[码]

### 对我们的建议（对应计划 §2.3）

- **第 6 步 行对齐**：计划用单调 DP（1:1、1:2、2:1、跳过，相似度 <0.5 不配）。SP 的经验可以补三处：①先取完全相同的行做锚，再只在锚之间的窗口里找近似行，近似行另加"长度比 ≥0.65、不是对方的完整片段"两个条件，防止短句配到长句的一部分；②同一首的判据"配对 ≥ 较短一方的 55%"可作为对齐失败时剔除候选的条件；③比较前先去掉"对方另列为背景行"的括号段。
- **第 6 步 副歌消歧**：只判出现次数或序号不一致的配对，用前后各 3 对的中位偏移，差 >0.75s 就丢；这和计划"取离邻居中位偏移最近的那个"是同一思路，0.75s、±3、≥4 三个数可作初值。
- **第 6 步 拆行并行**：DP 之外保留一条"字符流重切"兜底：整首字母串相似度 ≥0.80 时，按基底断行重切候选的音节，每个音节只归一行。
- **第 6 步 时间映射**：我们按偏移把候选映射到时间基准，比 SP 直接采用计时源时钟更对。SP 的中位绝对偏差（≥6 行）可以直接当每个候选的"稳定度"写进出处，也可以作为分块是否成立的辅助判据。
- **第 7 步 音节投影**：SP 的 relay 规则逐条可用：切点在对齐给出的范围内吸附到最近词界、平手取后者；开括号、引号跟后一个词；撇号切开的词合回去；一段多词时按字符数均分并标为"猜的"（对应我们的 `lm:charTimes` 和覆盖率统计）；搬过来没有字母的段只延长前一段。
- **第 7 步 按行混用来源**：SP 的换源条件（漂移 >0.75s 或 >34% 是猜的 → 换；新源漂移 ≤0.5s 且猜测比例低 ≥20 个百分点）可以和计划的"投影残差 <300ms"并用。
- **第 9 步 合成与校验**：①行终点取各源最早的那个，再做 0.35s / 0.15s 收放；②只剪拼接带来的重叠，保留时间基准自带的；③做一次受限的 LIS 修复，只修"借错了副歌"的行；④"谁都没配上的行"和"没地方放的和声"两条规则可以减少空洞，但都要写进出处；⑤退位判据（没时间的行多 35%、内容少 15%）可以作为"这次合成整体不如单源"的回退条件。
- **繁简与码点**：比较前繁转简（计划已有），比较键按 rune 处理。

---

## 16. 总结：值得照搬的做法、对我们的建议、可直接做成测试的反例

### 16.1 CA 渲染器

1. **多行同时激活**：按 `start ≤ t < end` 判，每个激活行独立扫线和抬升；所有激活行模糊为 0，景深距离从滚动目标算。（spicy、SP）
2. **滚动锚点**：背景行归主唱；背景尾巴压在后面行下不拉回；最上面的激活行在"往下第 2 个真正的行"用它自己的词开唱前唱完，就保住锚点；否则相邻取首、不相邻取末；三点开始收起（终点前 500ms）就交给下一句；跳进空当落到最后一个已开始的行。两边测试场景全部转写成我们的 selftest。（spicy、SP）
3. **交错**：第一个激活行之后、已唱完的行保持可见，不缩小、不模糊。（spicy、SP）
4. **行内乱序**：正在唱的词显示自己的软边；未唱的词只被同一视觉行前面的词照亮；已唱的词跟随最远的光；后面的词抬得不比前面的高。（spicy Bloom、SP）
5. **折行**：每个视觉行一段扫线遮罩，行首重新起暗，行末词 Reach = 1，唱完后 500ms 点亮余下部分；Reach 表 1 / 0.5 / 0.25 / 0.25 / 0.12。（spicy Bloom）
6. **排版**：粘连组整组换行，孤字保护，避头尾，超长词按字母断；无空格文字视为词界；virama/ZWJ 并入下一个字素；RTL 不拆字母、扫线镜像。（SP、spicy）
7. **长音**：2–7 字素、≥1000ms、非背景、非 RTL；多音节词按整词判；"保持音节节奏"按音节分字母时间。（spicy、SP）
8. **背景人声**：同侧；只去首尾包住的括号；弹出式展开只在列表滚动中收起。（SP、spicy）
9. **间奏**：空隙按组窗口算；前奏只算到第一句主唱音节；三点和下一句同侧。（SP、spicy）
10. **时钟与跳转**：>1s 或回到 ≤100ms 直接跳；倍速变化重新起锚；向后跳清掉后面已唱行的状态；所有动效写成 t 的纯函数。（SP、spicy Bloom）
11. **保持到下一行**：只在下一行起点晚于本行终点时延长，另存真实终点给滚动和"已唱"用。（spicy、SP）
12. **逐行混在逐字里**：一个 span 的整行按逐行画；没有时间的行整行点亮。（SP）

### 16.2 聚合服务

1. **清洗**（第 1 步）：署名两端连续删、标题卡只在前 8 行、段落标题整行删、"纯音乐"说明 ≤3 行丢弃、LRC 不足 2 个不同时间戳降纯文本、假逐字（差 <6ms 且都 >1.2s）降逐行、正文译文用"挤压"判据（<0.06s/单位或同时间戳，≥3 处且 ≥1/4）、酷我 `<0,0>` 行是译文、YRC 相对时间 1s 容差、QQ kana 在删行之前套用。（SP、lyricx）
2. **LRC 解析**：多时间戳展开，同时间戳不互相结束，空时间戳结束上一行，offset 正值提前，小数 0–4 位；末行长度统一。（SP；LyricFever 是反例）
3. **QRC、KRC、YRC**：保留词起点和时长；QRC、YRC 词内的字面括号不能丢：lyricx 的 QRC 用非贪婪正则，测试里 "3 (" 能保住；lyricx 和 SP 的 YRC 正则都把括号排除在词文字之外，"(oh)" 这样的词会整个丢掉 [推]。（lyricx、SP）
4. **行对齐、副歌消歧、拆并、投影、换源、终点、防重叠、LIS、退位**：见 §15 的建议，按计划 §2.3 的步骤落位。（SP）
5. **译文**：时间配对 ±150ms（计划）+ 行对齐转写；副歌多种译法 → 不填；与原文相同 → 不填；长度比 DP 处理拆并；对不上留空，绝不按下标。（SP；LyricFever、lyricx 的下标对齐是反例）
6. **输出兼容性**：只用 `begin` + `end`；时间 `m:ss.mmm`；不嵌套主唱 span；span 之间只放空白；`ttm:`、`itunes:` 前缀；head 声明全部 agent；每行 `itunes:key`；逐行行标 `lm:sync="line"`，不输出覆盖整行的单个音节。

### 16.3 可直接做成测试的反例

"出处"一栏没有标注的都是 [码]。

| 反例 | 出处 | 期望（我们） |
|---|---|---|
| `<p ttm:agent="v2">`，head 没声明 v2 | spicy、SP 画成单边 | 仍按 v2 换边 |
| AM 逐行 TTML，v1/v2 交替 | spicy、SP 丢边 | 分边 |
| 两行同起点 | lyricx 只亮后一行；LyricFever 只显示前一行 [推] | 两行都亮 |
| 0–5s 长行里夹 1–2s 短行，t = 3s | SP 测试：短行 α0.45、不缩放、不模糊 | 短行保持可见 |
| "B-A-B-Y-B-O-Y" 四个时刻的锚点 | spicy、SP 测试 | 结果一致 |
| `<p begin="195.973s" end="195.973s">` 内词唱 0.8s | SP 测试 | 行窗口 195.973–196.777 |
| 背景人声 1.5–3.5s、主唱 2–3s | SP 测试 | 行窗口 1.5–3.5 |
| span `end < begin` | SP 测试 | 延续到下一个音节起点 |
| 两个无时间 span 夹在 2s–4s 之间 | SP 测试 | 平分为 2–3s、3–4s |
| `[00:12]Hello`、`[00:12.345]Hello`、`[offset:500]` | LyricFever 读成 1s / 丢行 / +500s | 12s / 12.345s / 整体提前 0.5s |
| `[00:10.00][00:20.00]Chorus` | LyricFever 第一行文字里带 "[00:20.00]" | 两行 "Chorus" |
| `[00:01.00]こんにちは` + `[00:01.00]Hello` + `[00:05.00]Next` | SP 测试：两行都在 5s 结束 | 识别为原文 + 译文，或保留两行 |
| 只有时间戳的空行 | SP 两条路径表现不同 | 结束上一行 |
| 时间写成 `12.345s` | lyricx 全部落到 0:00 | 正常读 |
| 嵌套 span "Hel" + "lo" | spicy、SP 丢词 [推] | 一个词两个音节 |
| 用 `dur` 的 span | 五个仓库都不认 | 正常读 |
| "(ooh (yeah))" 背景人声 | spicy、SP 删光括号 | 只去首尾一对 |
| 罗马音生成中途失败一行 | LyricFever 后面全部错位 | 只有那一行没有罗马音 |
| 计时源把 "I'll" 写成 "Ill"、时钟晚 0.12s、副歌重复两次 | SP 测试 | 基底拼写；时间映射到时间基准；副歌各自配对 |
| 网易繁体 vs AM 简体 | SP Blend 配不上 [推] | 繁转简后配上 |
| 逐字文档里没有任何时间的 `<p>` | spicy 永远 Active [推] | 放进空当、不长期激活 |

---

## 链接定义

[sl-agent]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L690-L708
[sl-agent-inherit]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L842-L844
[sl-line-opp]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L762-L770
[sl-endafter]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L578-L580
[sl-fill]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L582-L622
[sl-window]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L890-L911
[sl-bgwiden]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L927-L1006
[sl-emptyline]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L1008-L1017
[sl-buildsyl]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L517-L576
[sl-ispartofword]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L540-L551
[sl-bgparen]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L524-L525
[sl-scanner]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L275-L363
[sl-translit-scan]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L380-L497
[sl-translit-match]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L1327-L1352
[sl-bg-translit]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L1308-L1325
[sl-time]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L1093-L1154
[sl-timing-type]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L661-L678
[sl-infer]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L1156-L1178
[sl-divs]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L499-L507
[sl-fallback-p]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L873-L888
[sl-entities]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L207-L273
[sl-itm-multi]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L1204-L1258
[sl-syllable-loop]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L836-L1021
[sl-songpart]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L715
[sl-songpart-l]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L806
[sl-songpart-s]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L837
[sl-intro-dots]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Synced/Syllable.ts#L233-L322
[sl-hold]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Synced/Syllable.ts#L327-L350
[sl-bg-build]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Synced/Syllable.ts#L457-L569
[sl-bg-side]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Synced/Syllable.ts#L471-L473
[sl-gap-dots]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Synced/Syllable.ts#L571-L605
[sl-dots-side]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Synced/Syllable.ts#L588-L590
[sl-planwords]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Synced/Syllable.ts#L129-L175
[sl-line-hold]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Synced/Line.ts#L201-L221
[sl-lastside]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Credits/ApplyLyricsCredits.ts#L15-L22
[sl-timesetter]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsSetter.ts#L7-L19
[sl-sweep]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L454-L505
[sl-sweep-rows]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L573-L590
[sl-sweep-update]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L637-L684
[sl-sungafter]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L854-L877
[sl-bgpop]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L879-L932
[sl-bloomstate]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L1259-L1280
[sl-blur]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L1311-L1346
[sl-animate-lines]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L1433-L1503
[sl-blur-trigger]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L1458-L1463
[sl-floatcap]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L1504-L1563
[sl-settle]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L2153-L2200
[sl-sungafter-css]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/css/Lyrics/Mixed.css#L917-L927
[sl-exp-overlap]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/experiments.ts#L190-L198
[sl-scrolltarget]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Scrolling/ScrollTarget.ts#L13-L103
[sl-wordsstart]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Scrolling/ScrollTarget.ts#L105-L111
[sl-scrolltests]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/scripts/check-scroll-target.ts#L30-L97
[sl-drastic]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Scrolling/ScrollToActiveLine.ts#L63-L66
[sl-bloomscroll]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Scrolling/ScrollToActiveLine.ts#L363-L401
[sl-forcescroll]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Scrolling/ScrollToActiveLine.ts#L650-L677
[sl-allsung]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Scrolling/ScrollToActiveLine.ts#L729-L753
[sl-dotwait]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Scrolling/ScrollToActiveLine.ts#L883-L900
[sl-dotconst]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/lyrics.ts#L10-L12
[sl-seekfade]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/lyrics.ts#L249-L259
[sl-dotpad]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/lyrics.ts#L362-L363
[sl-emptylines]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/EmptyLines.ts#L5-L32
[sl-zw]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Utils/StripZeroWidth.ts#L1-L17
[sl-rtl]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/isRtl.ts#L6-L29
[sl-join]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Utils/JoinSplitWords.ts#L15-L57
[sl-letter-capable]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Utils/IsLetterCapable.ts#L3-L37
[sl-splitletters]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Utils/SplitLetters.ts#L1-L37
[sl-emph]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Utils/Emphasize.ts#L7-L65
[sl-pickpart]: https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Utils/PickDisplayText.ts#L21-L30
[sp-ttml-catch]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L30-L36
[sp-ttml-prefix]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L17-L27
[sp-ttml-bom]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L53-L79
[sp-ttml-type]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L108-L162
[sp-ttml-agents]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L124-L137
[sp-ttml-divs]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L143-L150
[sp-ttml-songpart]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L164-L213
[sp-ttml-line-opp]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L194-L201
[sp-ttml-agent-inherit]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L216-L219
[sp-ttml-fallback]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L222-L231
[sp-ttml-window]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L232-L274
[sp-ttml-untimed]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L280-L315
[sp-ttml-towords]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L317-L354
[sp-ttml-touch]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L356-L381
[sp-ttml-linetext]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L385-L399
[sp-ttml-translations]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L412-L446
[sp-ttml-translit]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L516-L525
[sp-ttml-time]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L527-L558
[sp-t-ttml-window]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParserTest.kt#L21-L27
[sp-t-ttml-join]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParserTest.kt#L29-L41
[sp-t-ttml-bgparen]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParserTest.kt#L43-L46
[sp-t-ttml-instr]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParserTest.kt#L56-L60
[sp-t-ttml-bom]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParserTest.kt#L62-L73
[sp-t-ttml-endbefore]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParserTest.kt#L75-L86
[sp-t-ttml-untimedspan]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParserTest.kt#L88-L95
[sp-t-ttml-time]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParserTest.kt#L97-L104
[sp-t-ttml-translit]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParserTest.kt#L106-L111
[sp-t-ttml-nobegin]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParserTest.kt#L119-L124
[sp-t-ttml-bgall]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParserTest.kt#L126-L133
[sp-t-ttml-roman]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParserTest.kt#L135-L149
[sp-t-untimed]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/UntimedLinesTest.kt#L10-L65
[sp-mixedsync]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/MixedSync.kt#L5-L45
[sp-t-mixedsync]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/MixedSyncTest.kt#L6-L40
[sp-bgvocals]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/BackgroundVocals.kt#L6-L107
[sp-t-bgvocals]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/BackgroundVocalsTest.kt#L7-L50
[sp-wrapparens]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/WrappingParens.kt#L3-L39
[sp-t-wrapparens]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/WrappingParensTest.kt#L6-L22
[sp-timeline]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/models/LyricsTimelineBuilder.kt#L1-L50
[sp-dots]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/models/LyricsTimelineBuilder.kt#L52-L68
[sp-t-timeline]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/spicy/models/RendererTimelineTest.kt#L11-L85
[sp-lrcconv]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/LrcConverter.kt#L27-L74
[sp-lrcconv-regex]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/LrcConverter.kt#L13-L15
[sp-lrcconv-stamp]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/LrcConverter.kt#L111-L116
[sp-lrcconv-words]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/LrcConverter.kt#L76-L125
[sp-t-lrcconv]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/lyrics/LrcConverterTest.kt#L11-L79
[sp-adapter-entities]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/RemoteLyricsAdapter.kt#L137-L141
[sp-adapter-lrc]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/RemoteLyricsAdapter.kt#L179-L199
[sp-quality]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/RemoteLyricsProvider.kt#L157-L173
[sp-nowords]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/RemoteLyricsProvider.kt#L175-L191
[sp-fake]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/RemoteLyricsProvider.kt#L193-L211
[sp-t-quality]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/network/data/RemoteLyricsQualityTest.kt#L77-L109
[sp-yrc]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/providers/NetEaseLyricsProvider.kt#L131-L171
[sp-t-yrc]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/network/data/providers/YrcToTtmlTest.kt#L9-L47
[sp-kuwo]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/providers/QqAndKuwoProviders.kt#L138-L185
[sp-spicyjson]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/providers/SpicyLyricsProvider.kt#L264-L287
[sp-t-spicyjson]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/network/data/providers/SpicyLyricsTtmlConverterTest.kt#L18-L67
[sp-t-provtext]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/network/data/providers/ProviderTextTest.kt#L29-L37
[sp-bl-standdown]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L77-L97
[sp-bl-pair]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L99-L160
[sp-bl-unaside]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L162-L175
[sp-bl-restream]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L177-L211
[sp-bl-timely]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L213-L241
[sp-bl-wander]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L254-L286
[sp-bl-oneowner]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L288-L322
[sp-bl-inorder]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L324-L334
[sp-bl-astray]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L336-L382
[sp-bl-agree]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L384-L400
[sp-bl-peelaside]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L402-L438
[sp-bl-dark]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L486-L514
[sp-bl-strays]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L516-L552
[sp-bl-peelbracket]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L554-L606
[sp-bl-instep]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L608-L649
[sp-bl-spare]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L715-L752
[sp-bl-start]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L777-L797
[sp-bl-end]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L836-L863
[sp-bl-giveway]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L877-L894
[sp-bl-reworded]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L913-L959
[sp-bl-nooverlap]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L961-L1007
[sp-bt-cries]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendText.kt#L17-L26
[sp-bt-key]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendText.kt#L30-L36
[sp-bt-kin]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendText.kt#L56-L69
[sp-bt-quality]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendText.kt#L76-L87
[sp-bt-relay]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendText.kt#L89-L223
[sp-bt-unsplit]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendText.kt#L172-L185
[sp-bd-fakeconst]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendDonors.kt#L14-L15
[sp-bd-credit]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendDonors.kt#L17-L53
[sp-bd-shape]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendDonors.kt#L55-L85
[sp-bd-split]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendDonors.kt#L99-L167
[sp-bd-unfake]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendDonors.kt#L174-L182
[sp-t-bd]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/network/data/blend/BlendDonorsTest.kt#L25-L102
[sp-lf-const]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsFurniture.kt#L14-L68
[sp-lf-kept]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsFurniture.kt#L70-L84
[sp-lf-card]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsFurniture.kt#L138-L168
[sp-lf-trans]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsFurniture.kt#L170-L212
[sp-t-lf]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsFurnitureTest.kt#L19-L93
[sp-bdoc-starts]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendDocument.kt#L58-L74
[sp-bdoc-fromlrc]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendDocument.kt#L121-L143
[sp-bdoc-tottml]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendDocument.kt#L149-L205
[sp-blends]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/LyricsBlends.kt#L35-L130
[sp-blends-steady]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/LyricsBlends.kt#L49-L80
[sp-t-blends]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/test/kotlin/com/tx24/spicyplayer/network/data/LyricsBlendsTest.kt#L14-L131
[sp-page-align]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/translation/HumanTranslation.kt#L9-L122
[sp-human-trans]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/translation/HumanTranslation.kt#L124-L183
[sp-combine]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/translation/HumanTranslation.kt#L185-L206
[sp-human-roma]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/romanization/HumanRomanization.kt#L16-L133
[sp-lyricclock]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/playback/LyricClock.kt#L95-L130
[sp-scrollpolicy]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/ScrollPolicyController.kt#L25-L118
[sp-t-scrollpolicy]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/test/java/com/tx24/spicyplayer/lyrics/spicy/canvas/ScrollPolicyControllerTest.kt#L17-L104
[sp-anim-overlap]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/animation/LyricsAnimator.kt#L316-L352
[sp-anim-forget]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/animation/LyricsAnimator.kt#L440-L447
[sp-t-overlap]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/test/java/com/tx24/spicyplayer/lyrics/spicy/animation/MinimalOverlapTest.kt#L11-L25
[sp-t-seekback]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/test/java/com/tx24/spicyplayer/lyrics/spicy/animation/SeekBackTest.kt#L10-L27
[sp-t-bgpop]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/test/java/com/tx24/spicyplayer/lyrics/spicy/animation/BackgroundPopTest.kt#L12-L30
[sp-t-bloom-rows]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/test/java/com/tx24/spicyplayer/lyrics/spicy/animation/BloomMotionTest.kt#L73-L110
[sp-t-bloom-order]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/test/java/com/tx24/spicyplayer/lyrics/spicy/animation/BloomMotionTest.kt#L112-L122
[sp-t-bloom-scroll]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/test/java/com/tx24/spicyplayer/lyrics/spicy/animation/BloomMotionTest.kt#L170-L183
[sp-t-bloom-lift]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/test/java/com/tx24/spicyplayer/lyrics/spicy/animation/BloomMotionTest.kt#L264-L273
[sp-t-bloom-early]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/test/java/com/tx24/spicyplayer/lyrics/spicy/animation/BloomMotionTest.kt#L287-L297
[sp-letter]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/parser/LetterSynthesizer.kt#L109-L166
[sp-t-letter]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/test/java/com/tx24/spicyplayer/lyrics/spicy/parser/LetterSynthesizerTest.kt#L10-L181
[sp-wrapper]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LineWrapper.kt#L1-L121
[sp-t-wrapper]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/test/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LineWrapperTest.kt#L20-L115
[sp-layout-side]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LyricsLayoutCalculator.kt#L284-L294
[sp-layout-dots]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LyricsLayoutCalculator.kt#L360-L373
[sp-metrics-slot]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LyricsLayoutMetrics.kt#L36-L50
[sp-emoji]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LyricsRenderer.kt#L109-L131
[sp-clock]: https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/PlaybackClock.kt#L55-L80
[lx-ttml-parse]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Lyrics+TTML.swift#L101-L107
[lx-ttml-chars]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Lyrics+TTML.swift#L137-L148
[lx-ttml-meta]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Lyrics+TTML.swift#L171-L216
[lx-ttml-line]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Lyrics+TTML.swift#L218-L331
[lx-ttml-lead]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Lyrics+TTML.swift#L241-L247
[lx-ttml-transattach]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Lyrics+TTML.swift#L309-L326
[lx-ttml-span]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Lyrics+TTML.swift#L333-L414
[lx-ttml-rel]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Lyrics+TTML.swift#L345-L349
[lx-ttml-role]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Lyrics+TTML.swift#L352-L373
[lx-ttml-time]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Lyrics+TTML.swift#L428-L469
[lx-valid]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsCore/SynchronizedTextTiming.swift#L74-L118
[lx-lrc]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsCore/Lyrics.swift#L18-L71
[lx-lineindex]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsCore/Lyrics.swift#L167-L199
[lx-qrc]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Parser/QQMusicQrcParser.swift#L17-L40
[lx-krc]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Parser/KugouKrcParser.swift#L25-L62
[lx-yrc]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Parser/NetEaseKLyricParser.swift#L49-L89
[lx-merge]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Utilities/Lyrics+Merge.swift#L4-L39
[lx-kana]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Parser/QQMusicKanaParser.swift#L8-L80
[lx-furigana]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsCore/Lyrics+Furigana.swift#L14-L96
[lx-stage-progress]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L70-L89
[lx-stage-index]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L271-L290
[lx-stage-lines]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L299-L356
[lx-stage-interlude]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L307-L311
[lx-stage-end]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L323-L331
[lx-stage-trans]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L335-L339
[lx-stage-credit]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L358-L368
[lx-stage-cjk]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L370-L380
[lx-stage-words]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L382-L496
[lx-view-active]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageLyricsView.swift#L17-L44
[lx-view-line]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageLyricsView.swift#L153-L204
[lx-comp-word]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageComponents.swift#L150-L196
[lx-t-nested]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Tests/LyricsKitTests/TimedTextMarkupLanguageParserTests.swift#L37-L56
[lx-t-indent]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Tests/LyricsKitTests/TimedTextMarkupLanguageParserTests.swift#L58-L74
[lx-t-grapheme]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Tests/LyricsKitTests/TimedTextMarkupLanguageParserTests.swift#L76-L90
[lx-t-noend]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Tests/LyricsKitTests/TimedTextMarkupLanguageParserTests.swift#L92-L104
[lx-t-timing]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Tests/LyricsKitTests/SynchronizedTextTimingTests.swift#L35-L102
[lx-t-kana]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Tests/LyricsKitTests/QQMusicKanaParserTests.swift#L120-L150
[lx-t-amll]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Tests/LyricsKitTests/LyricXLocalTests.swift#L6-L25
[lx-tolerance]: https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/MusicPlayer/Sources/LXMusicPlayer/Players/LXPlayerAppleMusic.m#L84
[lf-parser]: https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/LyricsParser/LyricsParser.swift#L32-L44
[lf-parser-skip]: https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/LyricsParser/LyricsParser.swift#L101-L107
[lf-parser-stamp]: https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/LyricsParser/LyricsParser.swift#L129-L163
[lf-lrclib]: https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/lyricJsonStruct.swift#L145-L164
[lf-qq]: https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/QQMusicAPI.swift#L180-L224
[lf-upcoming]: https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/viewModel.swift#L276-L300
[lf-updater]: https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/viewModel.swift#L314-L353
[lf-netease-fake]: https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/viewModel.swift#L854-L859
[lf-lrclib-size]: https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/viewModel.swift#L905-L911
[lf-romanize]: https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/viewModel.swift#L1018-L1031
[lf-reallang]: https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/viewModel.swift#L1217-L1239
[lf-sentinel]: https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SongObject+CoreDataClass.swift#L18-L33
[lf-translate]: https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/SpotifyLyricsInMenubarApp.swift#L333-L353
[lf-romaji]: https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/SpotifyLyricsInMenubarApp.swift#L365-L373
[lf-romaji-view]: https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/KaraokeView.swift#L39-L50
[kt-unroll]: https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/KaraokeRenderer.swift#L27-L57
[kt-charsung]: https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/KaraokeRenderer.swift#L59-L72
[kt-envelopes]: https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/KaraokeRenderer.swift#L59-L99
[kt-layers]: https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/KaraokeRenderer.swift#L101-L143
[kt-config]: https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/KaraokeConfiguration.swift#L63-L99
