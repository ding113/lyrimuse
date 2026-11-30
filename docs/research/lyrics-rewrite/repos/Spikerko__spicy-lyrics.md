# Spikerko/spicy-lyrics 研究笔记

> 依据：浅克隆静态阅读，没有运行扩展、构建、包管理器或任何 API。仓库里的 `CLAUDE.md`/`AGENTS.md` 是给它自己的开发代理看的指令（例如自动探测本机调试端口），只当作数据阅读，没有执行。
> 标注：**[码]** = 已在源码中逐行核实；**[推]** = 根据代码结构、注释或公式推断，未实测；**[未]** = 无法确定。
> 行号均指下文 SHA；permalink 前缀 `https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/`。
> 姊妹仓库 TheX24/Spicy-Player 是本仓库渲染器的 Kotlin 移植，常量与本仓库逐项一致（见 `TheX24__Spicy-Player.md`），本文里凡是 "据 Spicy-Player 核实" 的，指本仓库看不到源码、但移植版里看得到。

---

## 1. 基本信息

| 项 | 内容 |
|---|---|
| URL | https://github.com/Spikerko/spicy-lyrics |
| SHA | `7c637a2f5fbe60d25ca282caba9d16eeb878a72c` |
| 最近提交 | 2026-11-29 01:14 +0100，"Merge pull request #381 from Spikerko/development"（浅克隆只有这一个提交，看不到历史） |
| 许可证 | AGPL-3.0（`LICENSE`）。README 明确：后端服务、数据库、网站不在许可证范围内 |
| 技术栈 | TypeScript + React 19 + nanostores；Spicetify 扩展，跑在 Spotify 桌面客户端的 Chromium 里；构建 `@spicemod/creator`（bun）。渲染 = DOM + CSS 变量 + 每帧 JS；背景 = `@kawarp/core` 1.3.1（WebGL）；虚拟列表 `@tanstack/virtual-core`；`cubic-spline`、`d3-ease`、`fast-xml-parser`、`franc-all`、`kuroshiro`(+kuromoji)、`cyrillic-romanization`、`idb`；pinyin@4 运行时从 pkgs.spikerko.org 懒加载（`package.json`、`ProcessLyrics.ts:57-63`） |
| 规模 | `src/` 下 191 个 .ts/.tsx 约 4.8 万行，CSS/SCSS 约 1.65 万行。核心：`LyricsAnimator.ts` 2707 行、`LyricsVirtualizer.ts` 2637、`ttml/parser.ts` 1434、`Mixed.css` 1600、`ScrollToActiveLine.ts` 975、`dynamicBackground.ts` 979 |
| 定位 | 替换 Spotify 歌词页：逐字/逐行歌词、动态背景、罗马音。歌词来自自有 API（社区 TTML 优先，其次 Apple Music、Spotify/Musixmatch，README FAQ）。两种渲染风格：**Spring**（默认，原始弹簧版）和 **Bloom**（整行软边填色、长音逐字母膨胀、定时错开滚动）`stores.ts:86-95` [码] |
| 构建产物 | `builds/` 只有加载器（从 jsDelivr/API 拉主包），看不到打包后的 `@kawarp/core` 源码 [码] |

**Bloom 与 Apple Music 的关系** [码]：Spicy-Player 的迁移代码写明"旧的 Apple Music 风格和 Simple Lyrics Mode 并入了 Bloom"（Spicy-Player `ui/settings/RendererStyle.kt:14-16,41-44`）；本仓库 `stores.ts:66-84` 也把 `simpleLyricsMode`/`refreshedSimpleLyrics` 迁到 `bloom`。本仓库 `CLAUDE.md` 规定注释和提交信息不得写出参考来源，所以代码里不会出现 "Apple Music" 字样。

**许可证对 GPL-3.0 移植的含义**

- GPL-3.0 §13 与 AGPL-3.0 §13 互相允许把两种许可证的代码组合成一个作品：并入的 AGPL 部分仍是 AGPL，组合作品要满足 AGPL §13（若用户通过网络与之交互，须向其提供源码）。Lyrimuse 是本地 App + LaunchAgent 引擎，§13 的实际负担小，但**把 TS 逐行翻译成 Swift/Go 会让对应文件成为 AGPL 衍生作品**，以后无法按纯 GPL-3.0 处理。
- 常量、曲线参数、算法思路属于事实与思想，按行为重新实现是最稳妥的路线；本文第 6 节按这个原则给建议。
- 本仓库用到的上游 MIT 组件可以直接从 MIT 原版移植（保留版权声明）：`spr` 弹簧（`src/modules/Spring.ts:1` 注明 "Port of Fraktality/spr, MIT"）、`cubic-spline`、`@kawarp/core`（MIT，Better Lyrics 出品，见 Spicy-Player `THIRD_PARTY_NOTICES.md`）。

---

## 2. 渲染管线

### 2.1 架构 [码]

- 每行一个 `div.line`，每个音节一个 `span.word`（inline-block）；长音词拆成 `span.letterGroup > span.letter`；间奏是 `div.line.musical-line > .dotGroup > span.dot×3`（`Applyer/Synced/Syllable.ts`）。
- **字形由文字阴影画出**：所有 `.line/.word/.letter` 都是 `-webkit-text-fill-color: transparent; background-clip: text`（`Mixed.css:52-60`）。激活行用 `background-image` 渐变填色；**未激活行没有 background-image，看到的是 `text-shadow: 0 0 var(--BlurAmount) rgba(255,255,255,α)`**（`Mixed.css:232-253`）——阴影本身就是字形，阴影模糊即文字模糊。注释说这样比 `filter: blur()` 少一次离屏渲染（`LyricsAnimator.ts:775-781`）。
- 每帧 JS 计算每个词/字母的目标值，写 CSS 自定义属性和 `transform`/`scale`，批量提交（`queueStyle`/`setStyleIfChanged`/`flushStyleBatch`，`LyricsAnimator.ts:783-824,1042-1050`）。
- 列表虚拟化：`@tanstack/virtual-core`，只挂载视口附近的行（`OVERSCAN = 5`），每行一个绝对定位 wrapper，`.line` 在 wrapper 里面，这样行自身的 `scale` 绕自己中心而不受 `translateY` 影响（`LyricsVirtualizer.ts:54,184-188`）。

### 2.2 帧循环与时钟 [码]

- **一个共享的 rAF 循环**驱动歌词动画和 Kawarp 背景，保证两者在同一帧重绘（`AnimationFrameLoop.ts:6-12,72-81`）。可选帧率上限 15–240（开关默认关，开时默认 60），保留相位、1ms 余量防 vsync 抖动（`:18-57`）。Document PiP 弹窗打开时改由弹窗自己的 rAF 驱动（`:83-121`）。
- 每帧：`Lyrics.TimeSetter(progress)` 设行状态，`Lyrics.Animate(progress)` 算动画（`lyrics.ts:195-243`）。
- 播放位置 `GetProgress()`（`Gets/GetProgress.ts`）：
  - 本地文件：`PlayerAPI._contextPlayer.getPositionState()`（异步 IPC），**取请求往返的中点作为采样时刻**（`:159-167`）；流媒体：`PlayerAPI._state.positionAsOfTimestamp + (now − timestamp)`，前几次轮询（0.05/0.1/0.15/0.75s）调用 `resume({})` 刷新时间戳（`:50-51,338-358`）。之后每 1/60s 轮询（`:379-385`）。
  - 本地源 500ms 不变视为卡住，切到 player state；连续 3 个新样本才切回，避免两源来回切造成抖动（`LOCAL_SOURCE_STALL_TIMEOUT = 500`、`LOCAL_SOURCE_RECOVERY_STREAK = 3`，`:66-90,251-291`）。
  - 预测时钟 `normalizeProgress`：按墙钟推进；误差 >500ms 直接跳（`JITTER_RESYNC_THRESHOLD`），否则一阶低通 `α = 1 − e^(−elapsed/300ms)` 拉回，帧率无关、无稳态偏差（`:56-65,109-150`）。
  - 输出延迟补偿 +100ms（`PROGRESS_POSITION_OFFSET = 100`，`:52-55`）；用户偏移 = 全局 Playback Offset + 每首歌偏移（±5000ms，按 URI 存 localStorage，`songOffsets.ts:6-7,49-54`）。
  - Bloom 再整体晚 33.5ms：`ProcessedPosition = position − 33.5`（`LyricsAnimator.ts:1291`）。
  - 点击行跳转时提前 300ms（Spotify 跳转后约 300ms 淡入，会吞掉首音节，`lyrics.ts:249-259`）。
- 弹簧 `dt` 来自 `performance.now()` 差值（`LyricsAnimator.ts:1298-1302`），即动画结果依赖帧间隔；Bloom 的抬升/扫光/长音则是"时间的纯函数"，跳转后直接落在正确姿态。

### 2.3 排版与分词（含 CJK）[码]

- 浏览器排版：行 `display:flex; flex-wrap:wrap`（`Mixed.css:43-50`），词间距 `::after { margin-right: 0.32ch }`（`:449-461`）；同一词的音节（`PartOfWord`）包进 `span.word-group`（inline-flex, nowrap）整体换行（`:484-489`，`Syllable.ts:431-446`）。
- 字号 `--DefaultLyricsSize = clamp(1.85rem, 7cqw, 3.5rem) × 用户缩放`（容器查询单位，`main.css:36`），字重 700，行高 1.1818（`Mixed.css:276-277`）；Bloom 行距 0.8em，Spring 默认 1cqw（可选 0.6em）（`LyricsVirtualizer.ts:77-80,154-164`）。
- 拆字母：`Intl.Segmenter` 按字素簇切，结尾是 virama 或 ZWJ 的并入下一个（泰米尔等，`Applyer/Utils/SplitLetters.ts:1-37`）。
- **CJK**：渲染层没有专门断行规则，全靠浏览器。`IsPartOfWord` 由 TTML 解析时"两个 span 之间是否紧邻、下一段是否以空白开头、本段是否以逗号/空白结尾"决定（`ttml/parser.ts:540-551`），所以中日文逐字 span 会连成一个"词"。
  - 设置项"合并音节"（`JoinSplitWords`）对 Han/假名/泰/老挝/高棉/缅甸文不合并（`Utils/JoinSplitWords.ts:28-29,49`）。
  - 但 Bloom 的 `planWords` 只沿 `IsPartOfWord` 链合并来判断长音（`Syllable.ts:134-175`），没有排除无空格文字 → **一段 2–7 个汉字、总时长 ≥1s 的粘连片段可能被当成一个长音词做逐字母膨胀** [推]。Spicy-Player 在 `LetterSynthesizer.startsNewWord` 里明确把 CJK 视为词界，避免了这一点。
- RTL：`isRtl` 检测后行加 `.rtl`，`direction: rtl`，渐变方向镜像；RTL 文本不拆字母（`Mixed.css:286-306`，`IsLetterCapable` 调用处）。

### 2.4 逐效果实现

#### 逐字填色 [码]

**Spring**（`LyricsAnimator.ts:1529-1611`，`Mixed.css:80-125`）

- 每个词自己一条 `linear-gradient(90deg, rgba(255,255,255,0.85) p, rgba(255,255,255,0.5) p+20%+offset)`；`p = −20% + 120% × 词进度`，线性；软边宽 = 词宽的 20%。
- 字母组里只有当前字母走 `easeSinOut` 扫光（`:1858-1870`）。
- 行透明度：未唱 0.51、已唱 0.497、激活 1（`Mixed.css:267-269`）；逐行 LRC 的激活行 `scale: 1.05`，渐变改 180deg 自上而下（`:272,702-708`）。

**Bloom：整行一条固定宽度软边**（`LyricsAnimator.ts:454-713`，`Mixed.css:127-168`）

- 软边宽 `FADE = 0.882em`（`RefreshedSweep.FadeEm`，与 `--SLR_FadeWidth` 一致）。
- 把一行的词按 `offsetWidth`（含词后空格）首尾相接成一条带；按 `offsetTop` 分出视觉行（换行后的每一行）。
- 每个词唱的时间里，软边中心从 `from` 线性走到 `to = 词右缘 + FADE×Reach − FADE/2`：
  - `from` = 视觉行首词从"整个软边在词前"开始；其他词接上一个词留下的位置，**词间空隙里软边停住等待**（`updateLineSweep`，`:637-684`）。
  - `Reach`：行末词 1.0；≤2 个字母的词 0.5；其他 0.25；拆字母的长音词 ≤2 字母 0.25、其他 0.12（`:471-505`）。
  - 视觉行最后一个词唱完后，该行剩余部分 500ms 内点亮（`RushMs`，`:483,654-660`）。
  - 正在唱的词显示自己的边（允许两词交叠演唱都在填）；没唱到的词只被同一视觉行前面的词照亮，不会被后面提前唱的词照亮；唱完的词跟随最远的光（`:669-683`）。
- 每个盒子的渐变位置 `pos = clamp(100 − 150 × (W + F/2 − (edge − x)) / (W + F), −50, 100)`（`:688-692`）；CSS 用 `background-size: calc(200% + fade)` + `background-position: calc((100% − pos)/1.5)` 实现（`Mixed.css:146-154`）。
- 色调（`Mixed.css:1427-1465`）：静止行一律 0.18（`--SLR_Unlit`）；正在唱的部分 0.94（`--SLR_Lit`）；激活行里还没唱到的部分 0.4（`:157-168`）；背景人声最亮 0.35；行唱完后延迟 0.25s、用 0.35s `cubic-bezier(0.39,0.575,0.565,1)` 回落到 0.18。**行不透明度恒为 1，明暗全靠色调**，不叠乘透明度。
- 逐行 LRC 在 Bloom 下整行一起亮：0.3s 亮起、0.4s 暗下，`cubic-bezier(0.33,0,0.2,1)`（`Mixed.css:1544-1599`）。

#### 字符抬升 [码]

**Spring**：每个词 3 个 spr 弹簧，目标值由三次样条按词进度采样（`LyricsAnimator.ts:45-119,1517-1592`）

| 量 | 样条（进度 → 值） | 弹簧 |
|---|---|---|
| scale | 0→0.95，0.7→1.0505，1→1 | f=0.88Hz，ζ=0.64 |
| Y（×字号） | 0→+0.01，0.9→−1/60，1→0 | f=1.45Hz，ζ=0.4 |
| glow | 0→0，0.15→1，0.6→1，1→0 | f=1.18Hz，ζ=0.56 |

- 唱完回到 scale 1、Y 0，**抬升是瞬态的，不停在上方**。词辉光：`text-shadow` 模糊 `4 + 2×glow` px，不透明度 `glow×35%`（`:1600-1611`）。

**Bloom**（`LyricsAnimator.ts:274-302,446-452,1504-1592,2168-2214`）

- 解析解弹簧：`lift(t) = 1 − e^(−ζωt)·(cos ω_d t + ζω/ω_d · sin ω_d t)`，ω=5 rad/s，ζ=0.93，幅度 0.0588em，衰减到 1e−4 视为 1。按公式推算约 0.32s 到一半、0.71s 到九成 [推]。
- 词开唱即起；**行内单调约束**：后面的词不能比前面的浮得更高（`floatCap = min(floatCap, lift)`，`:1504-1563`），防止时间乱序的词抢先站起来。
- 整行唱完（`SungAt`）后用同一弹簧回落：`Y = −0.0588em × floatCap × (1 − lift(t − SungAt))`（`:2169-2196`）。**唱过的行最终回到基线。**
- Bloom 的 Y 弹簧被钉在解析值上（`SetGoal(..., true)`），不再做弹簧积分（`:1576-1577`）。

**spr 弹簧**（`src/modules/Spring.ts`，MIT 移植）：闭式解，频率以 Hz 存、内部 ×2π；临界、欠阻尼、过阻尼三分支（欠阻尼带泰勒展开兜底）；休眠阈值：位移² < (1/3840)²、速度² < 1e−4（`:3-4,28-101`）。

#### 长音强调 / 辉光 [码]

**判定** `IsLetterCapable`（`Applyer/Utils/IsLetterCapable.ts:4-37`）

- Spring：时长 ≥1000ms 即拆字母，不限字母数。
- Bloom：2–7 个字素、≥1000ms、非背景人声、非 RTL；多音节组成的词按整词判断（首音节起到末音节止，`Syllable.ts:129-175`）。
- 字母时间窗（`Utils/Emphasize.ts:7-11,94-96`）：Bloom 起点 +21ms、终点 +40ms；Spring 终点 −250ms。默认把时间窗按字母数平分；"Keep Syllable Pace"开启时按各音节自己的时长分配（`:33-64`）。

**Bloom "flame"**（`LyricsAnimator.ts:249-403,717-744`）

| 参数 | 值 |
|---|---|
| 峰值放大 | `0.14 × (clamp(时长/1000ms, 1, 2) − 1)`：1s 只抬升不放大，2s 及以上 14% |
| 字母错开 | `min(0.4 × 时长 / n, 400ms)` |
| 每个字母膨胀保持 | `2 × 时长 / n`，之后回落 |
| 膨胀、回落各自时长 | `min(时长, 3000ms)`，缓动 `cubic-bezier(0.25,0.1,0.25,1)` |
| 辉光 | 白色 `text-shadow`，α 最高 0.5，模糊 `0.17em + 1px`；α 再乘字母自身亮度（`Mixed.css:1524-1530`） |
| 变换原点 | `transform-origin: 50% 80%`（从基线附近长大，`Mixed.css:196-204`） |
| 横向推开 | 每个字母绕自己中心放大，按"自身增长的一半 + 内侧字母已被推开的量"把两侧字母向远离词中心的方向推（`:380-400`），字母不互相重叠 |
| 抬升 | 每个字母各自走同一抬升弹簧（从它的起点算） |
| 字母亮度 | 跟随整行软边：`tone = 0.18 + (0.94−0.18)×(pos+50)/150`（`:705-713`） |

- 多音节词共享一个 flame：每帧按整词算一次，各音节切出自己那段（`getWordFlame`，`:405-444`）。

**Spring 字母**（`LyricsAnimator.ts:1725-1925`）：每个字母 3 个弹簧（同词的弹簧常数）；scale 样条 0.95→1.175(@0.7)→1，Y 样条 +0.01→−1/56em(@0.9)→0 且 ×2；glow 不透明度 `glow×185%`、模糊 `4 + 12×glow` px；当前字母向两侧按 `1/(1+d^2.8)` 衰减（辉光 `1/(1+0.9d)`）；已唱字母保留 `GlowSpline(0.2)`。

#### 换行滚动 [码]

- 滚动目标 `PickScrollLineIndex`：取所有激活行，背景人声归到其主唱行，按 `PIN_LOOKAHEAD = 2` 判断最上面的激活行能否继续占住锚点（`Scrolling/ScrollTarget.ts:13-60`）。
- 用户滚动后 750ms 冷却；激活行不在视口内就不自动跟随（`ScrollToActiveLine.ts:49,853-882`）。
- 锚点：Center 模式行居中，偏移 50px（全屏 Bloom / Player-below-cover 时 85px）；Compact 模式用 Top，离顶 85px（PiP 中 `min(50, 20%高)`）（`ScrollToActiveLine.ts:422-438`）。按 `ScrollIntoCenterView` 公式（`scrollTop = top − (H/2 − h/2) − offset`，调用时 offset 取负）推断为**居中偏上** [推]。

**三种滚动方式**

1. Spring 默认：直接设 `scrollTop`（瞬移）。开启 "Smooth Scrolling" 时整页走 spr 临界阻尼弹簧，f=1Hz、ζ=1，约 0.8s 收敛，换目标保留速度（`LyricsVirtualizer.ts:33-49`）。
2. **Bloom 定时错开**（`LyricsVirtualizer.ts:97-108,1703-1746,1803-1824`；`ScrollToActiveLine.ts:363-401,613-629`）：
   - 列表先瞬移到终点，每个已挂载行用 `translate` 留在旧位置，再沿 `cubic-bezier(0.4,0.1,0,1)` 补间回 0。
   - 时长按下一行开唱前的空隙插值：`gap = clamp(空隙, 200, 750ms)`，`时长 = 480 + 270 × (gap − 200)/550` ms。
   - **目标行及其上方立刻走；目标行以下第 1、2、3、4 行及更远分别延迟 25、44、56、63ms。**
   - 位移超过视口 0.7 倍视为跳转，不做动画（`CASCADE_MAX_JUMP`）。
   - PiP 弹窗和 NPV 卡片里提前 `LeadMs = min(时长, 空隙)` 开始滚动，使行到位时正好开唱；被滚动带进来的行先拿到 `BloomFocus`（提前放大、间奏提前展开）。
3. 全屏"淡出已唱行"模式下的波纹（`LyricsVirtualizer.ts:82-95,143-149,1747-1779,1825-1843`）：每行一个临界阻尼弹簧，2.1Hz（ω≈13.2 rad/s）；逐行等待 42ms，目标行以下每行的等待步长 ×0.9；视口以上的行不等待；收敛阈值 0.2px、4px/s。

- 行高变化（间奏行开合、背景人声展开）时，其下各行 0.5s `cubic-bezier(0.22,1,0.36,1)` 平移过去（`LAYOUT_GLIDE_*`，`:65-75`）。

#### 景深 [码]

- 模糊：非激活行 `blur = min(1.25px × |行距|, 1.25×5 + 1.25×0.465 = 6.83px)`，激活行 0；只在换行时重算、只写已挂载元素（`applyBlur`，`LyricsAnimator.ts:1311-1346`；`Animator/Shared.ts:5`）。经 `--BlurAmount` 进 `text-shadow`。
- 透明度：Spring 未唱 0.51、已唱 0.497、激活 1，**不随距离衰减**；Bloom 全部为 1，靠色调 0.18/0.94。
- 悬停行：透明度 1、模糊 0（`Mixed.css:439-447`），另有 `rgba(255,255,255,.1)` 圆角 16px 底板 + `backdrop-filter: blur(2px)`，scale 0.9→1.05（`:1316-1339`）。
- Bloom 行缩放（`Mixed.css:1489-1522`）：静止 0.98；激活或被滚动带入（`BloomFocus`）的行延迟 0.15s、0.5s `cubic-bezier(0.4,0.1,0,1)` 放大到 1；结束延迟 0.05s、0.35s 缩回；原点左下角（对唱行右下角）。
- 全屏"Fade Away Previous Lines"：已唱行 scale 0.95、透明度 0；未唱行 0.965、0.5；0.4s（`Mixed.css:871-947`）。
- 上下边缘遮罩：`mask-image` 顶部 16px 全透明、64px 处全不透明，底部对称（`main.css:51-62`）。

#### 背景 [码，Kawarp 内部算法据 Spicy-Player 核实]

**Kawarp（默认"dynamic"）**（`DynamicBG/dynamicBackground.ts`）

- 选项（`:26-35`）：`warpIntensity 1, blurPasses 8, animationSpeed 0.1, saturation 1.5, dithering 0.008, transitionDuration 500, tintIntensity 0, scale 1`；首图加载 2×500ms 后把 `transitionDuration` 改为 1000ms（`:644-649`）。
- 外层 CSS：`.spicy-dynamic-bg { filter: saturate(2.5) brightness(0.65) }`（`spicy-dynamic-bg.css:11`）。
- 算法（Spicy-Player `KawarpBlurCore.kt`、`KawarpBackground.kt` 的 1:1 移植）：
  1. 换封面时：双线性降采样到 **128×128** → 可选暗部着色（这里 tint 0）→ **8 轮 Kawase 模糊**（第 i 轮在 ±(i+0.5) 像素的四个对角双线性采样取平均）→ 半精度纹理。
  2. 每帧：`uv` 先按 `scale` 缩放；domain warp：`t = time × 0.05`，4 个 simplex 噪声（两个 `uv×0.35`、两个 `uv×0.9`，各自带时间漂移和偏置），`warp = (n1·0.65 + n3·0.35, n2·0.65 + n4·0.35) × centerWeight`，`centerWeight = 1 − smoothstep(0, 0.7, |uv − 0.5|)`；按扭曲后的 uv 采样新旧两张模糊封面，按 `uBlend` 混合（半余弦缓动交叉淡化）。
  3. 输出：暗角 `1 − |vc|²×0.3`；饱和度 1.5（Rec.601 灰度混合）；按 300×150 后备缓冲逐像素加时间抖动 ±0.004；画布不设尺寸，WebGL 默认 300×150，由 CSS 拉伸铺满。
- 渲染接入：Kawarp 自带的 rAF 被取消，改由共享帧循环 `renderFrame()` 驱动（`:52-76,159-193`）；主窗口在"音乐驱动"实验开启时只用 7 轮模糊（`:195-208`）。
- 速度：播放 1、暂停 0.1；Kawarp 内部每帧以 5% 逼近目标（Spicy-Player `KawarpEngine.kt:42-46`）。可选按 Spotify 音频分析调速（`BackgroundAnimationController.ts:37-98`）：`(段落 tempo / 120) × (0.5 + 0.7 × clamp((dB+40)/40, 0, ∞))`，加节拍脉冲 `1.5 × e^(−5×拍内进度) × 置信度`（置信 >0.4），结果夹在 0.1–3。
- 实验"音乐驱动"时钟（`BackgroundMotion.ts:19-70`）：Kawarp 时间按能量逐帧积分，rate 0.66（最安静）–2.76（最响），整体 ×1.5（`MOTION_INTENSITY`）；能量 = 分段响度相对本曲 10%/95% 分位（窗口至少 6dB），起 1.1s、落 2.8s 平滑，提前 0.6s 读包络；满能量时放大 +0.025；无分析时 1.44；暂停 0.1。
- **换歌过渡**：Kawarp 内部纹理交叉淡化（500 → 1000ms 半余弦）；"Refined Background"实验另在 DOM 层叠加新 canvas：900ms 淡入 `cubic-bezier(0.45,0,0.25,1)` + 1400ms 从 scale 1.035 回落 `cubic-bezier(0.23,1,0.32,1)`，旧层 1.5s 后移除（`spicy-dynamic-bg.css:178-213`，`dynamicBackground.ts:210-272`）。慢网时大图 250ms 未到就先上小图，再交叉淡化到大图（`:457-508`）。快速切歌时加载串行化、过期即丢弃（`:510-535`）。
- 取色（"Cover Colors"背景）：Spotify GraphQL `getDynamicColorsByUris`；本地文件取 8×8 均色 × 0.6/0.35/0.3/0.55（`:725-783`）。
- 其他背景：Artist header / Cover 静态图（`brightness(0.55) contrast(1.05) saturate(1.7) blur(用户值)`、放大 1.25 倍，`spicy-dynamic-bg.css:145-176`）；Spotify Canvas 视频；冬季雪花彩蛋。

#### 间奏点 [码]

- 插入规则：行间空隙 ≥3s（全屏淡出模式 5s）、或首句开始时间 ≥3s 时插入 `musical-line`（`lyrics.ts:12`，`Syllable.ts:233-322,570-600`）。三个点各占 1/3，整体提前 550ms 结束（`(500+50)` ms 填充），结束前 500ms 加 `pre-hidden` 收起（`lyrics.ts:362-363`）。
- Bloom（`LyricsAnimator.ts:934-1029`）：每点 750ms 二次方淡入、相互错开 50ms；按各自份额从 0.18 填到 0.94（`cubic-bezier(0,0.25,1,0.58)`）；整组按 ≥4s 的整周期呼吸 +20%（每半周期 `cubic-bezier(0.5,0.02,0.42,0.98)`）；退出：750ms 放大到 1.2，再 250ms 缩到 0.5 并淡出（`cubic-bezier(0.25,0,1,0.2)`）。
- Spring（`:121-156,1615-1723`）：每点弹簧 scale 0.75→1.05→1（f0.7 ζ0.6）、Y 0→−0.12em→0（f1.25 ζ0.4）、glow（f1 ζ0.5，辉光模糊 `4+6×glow` px、不透明度 `glow×90%`）、opacity 0.35→1（f1 ζ0.5）；组收起用 0.4s 自定义 `linear()` 回弹曲线（`Mixed.css:833-836`）。
- 间奏行未激活时高度 0，激活时恢复，虚拟列表重新测量，其下各行 glide（`Mixed.css:808-860`）。

#### 对唱 / 背景人声 / 译文 / 罗马音 [码]

- **对唱**：TTML 里只有 `ttm:agent` 的 `xml:id` 为 `v2` 或 `v2000` 才算对侧（`ttml/parser.ts:690-708`）；对侧行 `justify-content: flex-end; text-align: end`（`Mixed.css:396-400`）；有对唱的歌，行在"远离的一侧"内缩 15cqw（Duet Line Padding 开，默认）或 5cqw；没有对唱时所有行右侧留 5cqw（`:747-806`）。
- **背景人声**：独立 `.bg-line`，字号 0.75×、字重 600、上边距 −1cqw（`Mixed.css:551-553,982-989`）；Spring 亮 0.6 / 暗 0.3（`:390-394`），Bloom 最亮 0.35；Bloom 不拆字母。实验"Background Vocal Pop-Out"（仅 Bloom）：主唱和背景都未激活时高度 0、`translateY(−0.6em) scale(0.8)` 收起；激活时 0.5s `cubic-bezier(0.22,1,0.36,1)` 展开，透明度延迟 0.1s 跟上（`:991-1050`；`LyricsAnimator.ts:879-932`）。
- **译文**：桌面版不原生渲染。TTML 解析出了 `TranslatedText`，但渲染层没有使用（全仓 grep 只出现在 parser 里）；动画器兼容第三方 "Spicy Lyric Translator" 插入的 `.slt-*` 译文行（`LyricsAnimator.ts:843-849`）。
- **罗马音**（`Applyer/Utils/RomanizedRow.ts`，`Mixed.css:1340-1425`）：每行里一个 `RomanizedRow`（flex 100%），0.6em、透明度 0.65，跟着行一起模糊、缩放；逐字时每个音节用 `--RomanizedPosition` 扫光；也可"替换原文"。开关时 0.5s 展开、0.3s 收起。来源：TTML 自带的 transliteration 优先；否则本地生成——日文 kuroshiro + kuromoji（整行语境）、中文 pinyin@4（按词注音以区分多音字，`RomanizeChinese.ts:5-30`）、韩文自写规则、西里尔、希腊；`franc` 判断主语言，脚本优先级 日 > 中 > 韩 > 西里尔 > 希腊（`ProcessLyrics.ts:28-68`）。

#### 对齐 [码]

默认左对齐；对唱对侧、RTL 右对齐；没有居中对齐模式（间奏点居中除外）。

#### 交互 [码]

点击行/词跳到行首（提前 300ms）；悬停底板；手动滚动后出现"回到当前行"按钮；全屏、Cinema View、NPV 卡片、PiP 弹窗、Compact 等多种视图共用同一渲染器。

#### 性能手段 [码]

虚拟列表；样式写入缓存 + 阈值去重 + 批量提交；只有激活行的词有 `will-change`（`Mixed.css:62-70`）；静止后清掉接近 0 的 transform 以释放合成层（`parkSettledLine`，`LyricsAnimator.ts:760-773`）；Bloom 扫光几何只测一次，ResizeObserver 失效；模糊走 `text-shadow` 不走 `filter`；用 `.LinesAllSung` 类代替 `:has()` 选择器（`:2699-2703`）；`--DefaultLyricsSize` 注册成 `<length>` 避免每帧重算容器单位（`Mixed.css:20-41`）；背景与歌词同帧、可限帧。

---

## 3. 歌词解析与处理

### 3.1 来源与获取 [码]

- 自有 API：`api.spicylyrics.org/query`，批量请求 `operation: "lyrics"`，变量为 Spotify track id，Header `SpicyLyrics-WebAuth: Bearer <Spotify access token>`；401 时刷新 token 重试一次；503 = 服务端排队，客户端进入轮询重试；429 限流；有断路器（`Lyrics/fetchLyrics.ts:452-583`，`utils/API/Query.ts`，`utils/API/CircuitBreaker.ts`）。
- 返回数据用 SLObjPack 编码（`lyricsPacker.unpack`，`fetchLyrics.ts:575`）；Spicy-Player 里有其 Kotlin 版。
- **来源选择、匹配、合并全部在服务端**，客户端只拿结果。README FAQ：社区 TTML 优先，其次 Apple Music、Spotify 等。
- 本地：Lyrics Manager 可导入 TTML（"只用一次"或持久保存到 IndexedDB），优先于缓存和 API（`fetchLyrics.ts:260-365`）。

### 3.2 支持格式 [码]

- API JSON（Type = Syllable / Line / Static）。
- TTML（`ttml/parser.ts`，fast-xml-parser）：`itunes:timing`（Word/Line/None，缺失时按结构推断，未知值拒收，`:661-676`）；`ttm:agent`；`ttm:role="x-bg"`（背景人声）、`x-translation`、`x-roman`；`<iTunesMetadata>` 里的 transliterations/translations（按 `itunes:key` 对位，另做一次原始 XML 扫描来判断罗马音的词界，`:393-498`）；songwriters；`itunes:songPart="Instrumental"` 的 div 跳过。
- 没有 LRC/QRC/KRC/YRC 解析（客户端不需要）。

### 3.3 内部数据模型 [码]（`ttml/parser.ts:78-157`）

```
Syllable 歌词: { Type:'Syllable', StartTime, EndTime?, SongWriters?, Content: [
  { Type:'Vocal', OppositeAligned,
    Lead: { Syllables:[{ Text, TransliteratedText?, IsPartOfWord, TransliteratedIsPartOfWord?, StartTime, EndTime }],
            StartTime, EndTime, TransliteratedText?, TranslatedText? },
    Background?: [同 Lead 结构] } ] }      // 时间单位：秒
Line 歌词:     { Type:'Line', Content:[{ Type:'Vocal', OppositeAligned, Text, StartTime, EndTime, ... }] }
Static 歌词:   { Type:'Static', Lines:[{ Text, TransliteratedText?, TranslatedText? }] }
```

渲染侧 `LyricsObject.Types.Syllable.Lines[]`：`{ HTMLElement, StartTime, EndTime, LeadEndTime, Syllables.Lead[{HTMLElement, StartTime, EndTime, LetterGroup, Letters[], Dot, FlameGroup, ...}], DotLine, BGLine, ... }`（毫秒，`lyrics.ts:28-136`）。

### 3.4 时间轴修正与归一化 [码]

- 缺 end 的音节延续到下一个有时间的音节开始（或行尾）；连续无时间的音节平分这段空隙；`end < begin` 视为缺失（`ttml/parser.ts:578-622`）。注释：不补会变成 NaN，词永远亮着。
- 背景人声文本去掉括号（`stripParentheses`）；零宽字符剥离（`Utils/StripZeroWidth.ts`）；空行剪除，剪空后视为无歌词（`EmptyLines.ts`，`fetchLyrics.ts:586-595`）。
- Bloom / 淡出模式：行 `EndTime` 延长到下一行开始（空隙 <3s 时），避免行在"已唱"和"激活"之间悬空（`Syllable.ts:332-342`）。
- 没有跨源时间轴对齐、偏移检测、逐字残片判断等（服务端可能有，看不到）[未]。

### 3.5 元数据匹配 [码]

无。以 Spotify track URI / id 为键，匹配在服务端。

### 3.6 缓存 [码]

- IndexedDB `LyricsStore`（带过期），TTL 来自远程配置 `cache.lyricsTtlDays`，默认 3 天（`remoteConfig.ts:60`，`fetchLyrics.ts:25-35`）；"NO_LYRICS" 也缓存；日文罗马音没算完的不缓存（`:601-611`）。
- Lyrics Manager 持久库（IndexedDB）。

---

## 4. 与 Apple Music 原生的接近程度

**证据** [码]：Bloom 是旧 "Apple Music" 风格的继任（Spicy-Player `RendererStyle.kt:14-16`）；Bloom 的效果清单（整行连续软边、唱到的词抬起、长音逐字母膨胀加辉光、逐行错开滚动、间奏三点呼吸）与 AM 的效果一一对应；关键常量与 Lyrimuse 对 AM 录屏拟合的值很接近。

| 项 | AM 基准（Lyrimuse 拟合，00-baseline §2） | Bloom | Spring |
|---|---|---|---|
| 填色 | 每 token 软边，每侧 8% 词宽，线性扫过 | 整行一条 0.882em 固定软边，空隙处停等，行末 500ms 点亮余下 | 每词软边 20% 词宽 |
| 抬升 | ω=3.65、ζ=0.9、0.06em；约 0.44s 半程、0.93s 九成；唱过的行停在浮起位置 | ω=5、ζ=0.93、0.0588em；约 0.32s 半程、0.71s 九成（推算）；**行唱完后回落** | 样条瞬态，峰 −1/60em 后回 0 |
| 长音判定 | 非 CJK、≥1000ms、2–7 字母 | 2–7 字素、≥1000ms、非背景、非 RTL（**完全一致**） | ≥1000ms，不限字母数 |
| 长音放大 | 峰值 `min(7%, 2% + 1.1%×秒)`；前 55% 升、70% 后落 | `14% × (clamp(秒,1,2) − 1)`，最高 14%（约为 AM 的 2 倍）；保持 2×时长/n 后回落 | 字母放大到 1.175 |
| 长音辉光 | `0.55 × smoothstep`，80% 处最亮 | α≤0.5，模糊 0.17em+1px | 不透明度 glow×185% |
| 逐字形错开 | `时长 × min(12.5%, 50%/(n−1))` | `min(0.4×时长/n, 400ms)`；**另把邻字向外推开** | 邻近衰减 1/(1+d^2.8) |
| 换行 | 逐行弹簧 response 0.62、ζ 0.84；延迟 = 离视口顶距离/(3×字号)×50ms，≤400ms | 定时补间 480–750ms，`cubic-bezier(0.4,0.1,0,1)`；目标行以下 25/44/56/63ms | 瞬移或 1Hz 临界弹簧 |
| 景深 | 透明度随距离：下方 0.56/0.54/0.44/0.34，上方 0.36/0.31/0.26/0.22；模糊 = 字号×(0.023 或 0.036 + 0.019×\|d\|) | 色调一律 0.18；模糊 1.25px/行，≤6.83px（56px 字号下）；行静止 0.98 | 透明度 0.51/0.497，模糊同左 |
| 背景 | 128² 封面、三份旋转副本、先合成后大半径模糊、色彩矩阵 + LUT | Kawarp：128² Kawase 模糊后做 simplex 噪声扭曲流动；饱和 1.5 后再 CSS 饱和 2.5、亮度 0.65 | 同左 |

**评分（1–5）**：**Bloom 文字动效 4 分**、**Spring 2 分**、**背景 3 分**。

- Bloom 给 4：效果结构和 AM 对得上，抬升幅度、长音判定几乎相同；扣分在于唱过的行会回落、色调不随距离分层、长音放大幅度约为 AM 的两倍、错开起点是目标行而非视口顶部。
- Spring 给 2：抬升是瞬态的，填色是逐词软边，没有逐行错开，和 AM 差异明显。
- 背景给 3：同样是 128² 封面 + 大模糊 + 高饱和压暗，但运动形态是噪声流体，而 AM 是缓慢旋转的色块。
- 以上评分基于代码与 Lyrimuse 拟合参数的对照，**没有并排看过实际画面** [推]。

---

## 5. 与 Lyrimuse 现有管线的对比

### 5.1 渲染

| 效果 | Lyrimuse 窗口（`LyricsLayerList`） | Lyrimuse 悬浮窗 | spicy-lyrics |
|---|---|---|---|
| 驱动 | 不逐帧；状态变化时一次装好 CA 动画 | 同左 | 每帧 JS + 弹簧积分（Spring 依赖 dt），Bloom 为时间纯函数 |
| 时钟 | 进度锚点外推，偏差 >250ms 重装 | 同左 | 轮询 1/60s + τ=300ms 低通 + >500ms 跳变 + 卡住切源 + 100ms 延迟补偿 |
| 填色 | 每 token 软边（每侧 8%） | 整行硬边竖线 | Spring 每词 20% 软边；Bloom 整行连续固定宽软边，带 Reach/Rush 规则 |
| 抬升 | ω3.65 ζ0.9 0.06em，唱过停住 | 无 | Spring 瞬态；Bloom ω5 ζ0.93 0.0588em，行末回落，后词不高于前词 |
| 长音 | 拉丁 2–7 字母；逐字形 element，vImage 预模糊辉光 | 无 | Bloom 同判定；逐字母 span，`text-shadow` 辉光，横向推开 |
| 换行 | 逐行 CASpring（response .62 ζ .84），延迟按离视口顶距离 | 两格舞台上浮（默认关） | Bloom 定时贝塞尔，延迟从目标行往下；淡出模式 2.1Hz 临界弹簧波纹 |
| 景深 | 透明度距离表 + 私有 CAFilter 模糊 | 无 | 模糊线性 1.25px/行；Spring 透明度两档；Bloom 色调一档 |
| 背景 | AMBackdrop 三层旋转色块，0.5s 交叉淡入 | Material 圆角卡片/纯色 | Kawarp 流体扭曲；500→1000ms 纹理交叉淡化 + 可选 DOM 层 900ms 淡入 |
| 间奏 | 三点逐颗点亮，同步呼吸；间奏 ≥6s 时锚点停留 | — | 空隙 ≥3s 插入三点行；Bloom 逐点填亮 + 整组 ≥4s 呼吸 + 放大后收起 |
| 对唱 | 内缩 `min(15% 列宽, 4×字号)` | 左右内缩 | 内缩 15cqw / 5cqw，仅 v2/v2000 算对侧 |
| 背景人声 | 0.61×，α 0.6，不抬升 | 不渲染 | 0.75×、600 字重；Bloom 不拆字母；可选弹出式展开 |
| 译文 | 静态单通道图片，吃景深 | 0.7× 字号、×0.75 色 | **不原生渲染** |
| 罗马音 | 逐词带填色 / 整行静态 | 0.65× 字号 | 行内 0.6em 行，逐音节扫光；本地生成 |
| 对齐 | 左对齐 | 居中卡片 | 左对齐 |

### 5.2 处理步骤

| 步骤 | Lyrimuse 引擎/App | spicy-lyrics 客户端 |
|---|---|---|
| 来源 | 16 个源并发、熔断、限流、补查轮 | 只调自有 API（服务端决定） |
| 选择 | 打分（逐字 +400、时长、共识、同源…），无静态源偏好 | 无（服务端） |
| 交换格式 | 逐行 LRC + YRC 语法缓存 | API JSON / TTML |
| 文本卫生 | BOM、实体、乱码修复、编码转换、烘入译文摘除 | 零宽字符、空行剪除 |
| 时间轴修正 | KRC 相对偏移、逐字残片、整轴重挂、三条归一化规则 | 只补缺失 end / 平分无时间音节 |
| 背景人声 | 括号和声拆轨（需两边文本对得上） | TTML x-bg；客户端不拆括号 |
| 简繁 | 解析前简繁转换 | 无 |
| 缓存 | 永久缓存 + 打分版本重评 | IndexedDB 3 天 |

结论：spicy-lyrics 对 Lyrimuse **聚合管线几乎没有参考价值**（逻辑都在服务端）；价值集中在**渲染参数和算法**。

---

## 6. 可移植性

按"参数和思路可取、代码不照抄"的原则（AGPL），按价值排序：

| # | 内容 | 用途 | 工作量 | 说明 |
|---|---|---|---|---|
| 1 | Bloom 整行连续软边扫光（`updateLineSweep` + `getSweepGradientPosition` 的规则：固定 0.882em 软边、Reach 表、空隙停等、行末 500ms Rush、视觉行重新起暗、交叠演唱各自显示） | Metal 渲染器：每行把各词边缘位置作为 uniform，片元着色器按字形 x 算 alpha | M | 比 Lyrimuse 现在"每 token 各自软边"更接近 AM 的连续光带，尤其解决"光在每个词尾消失再出现" |
| 2 | 长音 flame：逐字母放大 + 推开邻字（`getRefreshedFlame`） | Swift 纯函数，输出每字母 scale/x/y/glow | S–M | 推开邻字是 Lyrimuse 现在没有的；放大峰值建议按 AM 拟合（≤7%）而不是 14% |
| 3 | 解析式抬升弹簧 + 行内单调约束 `floatCap` | Metal 逐帧求值 | S | ω/ζ 可沿用 Lyrimuse 的 AM 拟合值；`floatCap` 防乱序词抢跑值得照搬 |
| 4 | 定时错开滚动：时长按空隙插值（200–750ms → 480–750ms）、目标行以下延迟表、`LeadMs` 提前量、>0.7 视口算跳转 | 新滚动参数候选 | S | 用户要"全新动画参数"，可与 AM 拟合的逐行弹簧做 A/B |
| 5 | Bloom 间奏点曲线（`RefreshedDots`：750ms 淡入、份额填亮、≥4s 整周期呼吸、放大后收起） | 间奏点 | S | |
| 6 | Kawarp 背景（**MIT**，可从 better-lyrics/kawarp 原版移植） | Metal：离线 128² Kawase 模糊一次 + 每帧 simplex domain warp 片元着色器，300×150 级别小画布拉伸 | M | 作为 AMBackdrop 之外的可选风格；也可借鉴"渲染到小画布再放大"省性能 |
| 7 | 时钟平滑（τ=300ms 一阶低通、500ms 跳变阈值、卡住检测、IPC 往返中点采样） | 若新窗口改 Metal 逐帧渲染，需要一个平滑的逐帧时钟 | S | Lyrimuse 现在靠 CA 预装动画，不需要；改逐帧后需要 |
| 8 | 音频分析调速 / 能量积分时钟 | 背景随音乐快慢 | M | 需要能量数据来源（Spotify 音频分析或本地估计），可选 |
| 9 | 模糊走"阴影即字形" | — | — | Metal 下不需要，直接用预模糊纹理或 SDF；只说明"非激活行模糊不必走真滤镜" |

不值得移植：DOM/CSS 具体写法、虚拟列表、Spicetify 平台适配、API/SLObjPack（Lyrimuse 不用其服务）。

---

## 7. 关键代码索引

前缀 `https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/`

**动画与渲染**

- `src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts:45` Spring 样条 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L45)
- `LyricsAnimator.ts:109` Spring 弹簧常数 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L109)
- `LyricsAnimator.ts:129` 间奏点（Spring）常数 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L129)
- `LyricsAnimator.ts:257` Bloom 长音 `RefreshedEmphasis` — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L257)
- `LyricsAnimator.ts:276` Bloom 抬升 `RefreshedLift` — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L276)
- `LyricsAnimator.ts:294` 解析弹簧 `getRefreshedLift` — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L294)
- `LyricsAnimator.ts:346` flame（逐字母膨胀 + 推开）— [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L346)
- `LyricsAnimator.ts:471` 扫光 `RefreshedSweep` — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L471)
- `LyricsAnimator.ts:637` `updateLineSweep` — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L637)
- `LyricsAnimator.ts:688` 渐变位置公式 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L688)
- `LyricsAnimator.ts:940` Bloom 间奏点 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L940)
- `LyricsAnimator.ts:1290` `Animate` 主循环（含 −33.5ms）— [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L1290)
- `LyricsAnimator.ts:1311` 景深模糊 `applyBlur` — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L1311)
- `LyricsAnimator.ts:1506` `floatCap` 单调约束 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L1506)
- `LyricsAnimator.ts:2168` Bloom 行末回落 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Lyrics/LyricsAnimator.ts#L2168)
- `src/utils/Lyrics/Animator/Shared.ts:5` 模糊倍数 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/Shared.ts#L5)
- `src/modules/Spring.ts:13` spr 弹簧 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/modules/Spring.ts#L13)
- `src/utils/Lyrics/Animator/CubicBezier.ts:2` — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Animator/CubicBezier.ts#L2)
- `src/css/Lyrics/Mixed.css:52` 透明填充 + background-clip — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/css/Lyrics/Mixed.css#L52)
- `Mixed.css:136` Bloom 软边渐变 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/css/Lyrics/Mixed.css#L136)
- `Mixed.css:232` 阴影即字形（未唱/已唱）— [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/css/Lyrics/Mixed.css#L232)
- `Mixed.css:747` 对唱内缩 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/css/Lyrics/Mixed.css#L747)
- `Mixed.css:991` 背景人声弹出 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/css/Lyrics/Mixed.css#L991)
- `Mixed.css:1340` 罗马音行 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/css/Lyrics/Mixed.css#L1340)
- `Mixed.css:1427` Bloom 色调 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/css/Lyrics/Mixed.css#L1427)
- `Mixed.css:1489` Bloom 行缩放 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/css/Lyrics/Mixed.css#L1489)
- `src/css/Lyrics/main.css:36` 字号与边缘遮罩 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/css/Lyrics/main.css#L36)
- `src/utils/AnimationFrameLoop.ts:72` 共享帧循环 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/AnimationFrameLoop.ts#L72)
- `src/utils/Gets/GetProgress.ts:109` 预测时钟 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Gets/GetProgress.ts#L109)
- `GetProgress.ts:152` 位置轮询 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Gets/GetProgress.ts#L152)

**滚动**

- `src/utils/Lyrics/LyricsVirtualizer.ts:33` 平滑滚动弹簧 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/LyricsVirtualizer.ts#L33)
- `LyricsVirtualizer.ts:85` 波纹常数 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/LyricsVirtualizer.ts#L85)
- `LyricsVirtualizer.ts:102` Bloom 滚动缓动与行延迟 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/LyricsVirtualizer.ts#L102)
- `LyricsVirtualizer.ts:1703` `_cascadeTo` — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/LyricsVirtualizer.ts#L1703)
- `LyricsVirtualizer.ts:1803` `_cascadeStep` — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/LyricsVirtualizer.ts#L1803)
- `src/utils/Scrolling/ScrollToActiveLine.ts:368` Bloom 滚动时长与提前量 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Scrolling/ScrollToActiveLine.ts#L368)
- `ScrollToActiveLine.ts:426` 锚点偏移 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Scrolling/ScrollToActiveLine.ts#L426)
- `src/utils/Scrolling/ScrollTarget.ts:51` 滚动目标 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Scrolling/ScrollTarget.ts#L51)

**长音与排版**

- `src/utils/Lyrics/Applyer/Utils/IsLetterCapable.ts:10` — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Utils/IsLetterCapable.ts#L10)
- `src/utils/Lyrics/Applyer/Utils/Emphasize.ts:8` 时间窗偏移 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Utils/Emphasize.ts#L8)
- `src/utils/Lyrics/Applyer/Utils/SplitLetters.ts:22` — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Utils/SplitLetters.ts#L22)
- `src/utils/Lyrics/Applyer/Utils/JoinSplitWords.ts:28` 无空格文字 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Utils/JoinSplitWords.ts#L28)
- `src/utils/Lyrics/Applyer/Synced/Syllable.ts:134` `planWords` — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Synced/Syllable.ts#L134)
- `Syllable.ts:233` 前奏间奏点 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/Applyer/Synced/Syllable.ts#L233)
- `src/utils/Lyrics/lyrics.ts:12` 间奏阈值；`:14` `SimpleLyricsMode_LetterEffectsStrengthConfig`（Bloom 下会被算出来，但随后被 flame 路径 `continue` 跳过，基本是遗留代码 [推]，见 `LyricsAnimator.ts:1787-1892`）— [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/lyrics.ts#L12)

**背景**

- `src/components/DynamicBG/dynamicBackground.ts:26` Kawarp 选项 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/components/DynamicBG/dynamicBackground.ts#L26)
- `dynamicBackground.ts:159` 每帧渲染 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/components/DynamicBG/dynamicBackground.ts#L159)
- `dynamicBackground.ts:482` 渐进加载封面 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/components/DynamicBG/dynamicBackground.ts#L482)
- `src/css/DynamicBG/spicy-dynamic-bg.css:11` CSS 滤镜 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/css/DynamicBG/spicy-dynamic-bg.css#L11)
- `src/components/DynamicBG/BackgroundAnimationController.ts:67` 音频分析调速 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/components/DynamicBG/BackgroundAnimationController.ts#L67)
- `src/components/DynamicBG/BackgroundMotion.ts:26` 音乐驱动时钟常数 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/components/DynamicBG/BackgroundMotion.ts#L26)

**解析与获取**

- `src/utils/Lyrics/ttml/parser.ts:78` 数据模型 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L78)
- `parser.ts:517` 音节构建与 IsPartOfWord — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L517)
- `parser.ts:588` 补时间 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L588)
- `parser.ts:690` agent → 对侧 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ttml/parser.ts#L690)
- `src/utils/Lyrics/fetchLyrics.ts:455` API 查询 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/fetchLyrics.ts#L455)
- `src/utils/Lyrics/ProcessLyrics.ts:28` 罗马音脚本检测 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/ProcessLyrics.ts#L28)
- `src/utils/Lyrics/RomanizeChinese.ts:11` 拼音按词注音 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/Lyrics/RomanizeChinese.ts#L11)
- `src/utils/remoteConfig.ts:60` 缓存 TTL — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/remoteConfig.ts#L60)
- `src/utils/songOffsets.ts:6` 每首歌偏移 — [link](https://github.com/Spikerko/spicy-lyrics/blob/7c637a2f5fbe60d25ca282caba9d16eeb878a72c/src/utils/songOffsets.ts#L6)

---

## 8. 未能确定

- `@kawarp/core` 1.3.1 的源码不在仓库里；算法细节依据 Spicy-Player 对 1.2.0/1.2.2 的 1:1 移植，两个版本之间的差异未知 [未]。
- 服务端的来源选择、匹配、合并规则（闭源）[未]。
- 实际观感、帧率、与 AM 并排对比（未运行）[未]。
- Bloom 是否真的会对粘连的 CJK 片段做逐字母膨胀（代码路径存在，未运行验证）[推]。
- Center 滚动偏移在虚拟列表路径下的方向（按非虚拟路径公式推断为偏上）[推]。
- 浅克隆看不到提交历史，无法判断 Bloom 各常数的调参经过 [未]。
