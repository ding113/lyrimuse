# TheX24/Spicy-Player（Spicy Lyrics Mobile）研究笔记

> 依据：浅克隆静态阅读，没有运行 Gradle、测试或任何 API。仓库里的 `CLAUDE.md` 是给它自己的开发代理看的指令（发版公告格式、调试方式等），只当作数据阅读。
> 标注：**[码]** = 已在源码中逐行核实；**[推]** = 根据代码结构、注释或公式推断，未实测；**[未]** = 无法确定。
> 行号均指下文 SHA；permalink 前缀 `https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/`。
> 路径缩写：`app/…` = `app/src/main/java/com/tx24/spicyplayer/…`，`core/…` = `core/src/main/kotlin/com/tx24/spicyplayer/…`（索引里写全路径）。
> 姊妹仓库 Spikerko/spicy-lyrics 是本仓库渲染器的原型，渲染常量逐项一致，渲染效果的完整描述见 `Spikerko__spicy-lyrics.md`；本文只写移植版的实现差异，重点在**聚合、匹配、合并**。

---

## 1. 基本信息

| 项 | 内容 |
|---|---|
| URL | https://github.com/TheX24/Spicy-Player（README 徽章已指向 `github.com/spicylyrics/mobile`，仓库疑似已迁移/改名 [推]） |
| SHA | `f005aaa33a51d1fedfab8af15fce9f929dc41407` |
| 最近提交 | 2026-11-14 20:23 +0100，"docs: release announcement format, and the retired canvas Worker's line"（浅克隆只有这一个提交） |
| 版本 | `versionName = "0.20.0"`，minSdk 23，targetSdk 36，compileSdk 37（`app/build.gradle.kts`） |
| 许可证 | AGPL-3.0（`LICENSE`）。`THIRD_PARTY_NOTICES.md` 列出改编来源：Spicy Lyrics 渲染器、TTML 解析、罗马音规则、SLObjPack（AGPL-3.0）；iPixelGalaxy 的 Spicy Lyrics fork（AGPL-3.0）；**mild-lyrics（来源抓取顺序、歌词 blend、Genius 罗马音对齐），许可证一栏写 "N/A"**；@kawarp/core 1.2.2（MIT）；cubic-spline（MIT）；spr（MIT）；pinyin 4.0.0 及其字典（MIT）；kuroshiro 1.2.0（MIT）；aromanize-js（MIT）；Lyrica 的 lrcmux 适配器（MIT） |
| 技术栈 | Kotlin + Jetpack Compose。`:core` 是纯 JVM 模块（来源、排序、blend、Spotify 匹配、TTML/LRC 解析、罗马音、翻译、歌词时钟，可给桌面端复用），`:app` 放 Android 相关（会话跟踪、后端缓存、渲染器、UI）。依赖 OkHttp/Retrofit、Gson、Coil、Haze、Kuromoji、ML Kit GenAI |
| 规模 | 361 个 .kt，约 6.2 万行（含测试；非测试约 5.1 万行）。大文件：`ExternalPlaybackViewModel.kt` 2549、`MainActivity.kt` 2389、`LyricsAnimator.kt` 1300、`LyricsBlender.kt` 1010、`SLObjPack/V2.kt` 989 |
| 定位 | 0.9.1 之前叫 Spicy Player（离线播放器，已拆到 spicy-player-old）；现在是 **Spicy Lyrics Mobile**：通过通知监听权限读取其他 App 的 MediaSession，为手机上正在播放的任何音乐显示逐字歌词；还有桌面小组件、画中画、熄屏常亮的 ambient 模式 |

**两仓库的关系** [码]

- 渲染器是 spicy-lyrics 的 Kotlin 移植：Bloom（`app/…/lyrics/spicy/animation/BloomMotion.kt`）和 Spring（`LyricsAnimator.kt`）的常数与原版一一对应（例：Spring 样条与弹簧 `LyricsAnimator.kt:58-121`，Bloom 全部常数 `BloomMotion.kt:20-401`）。
- 共用 Spicy Lyrics API：原版走 `api.spicylyrics.org/query`（Spotify token 鉴权），本仓库走 `api.spicylyrics.org/v1/lyrics`（`sl_pk_` 公开客户端 key，`core/…/providers/SpicyLyricsProvider.kt:134`）；两边都解 SLObjPack（Kotlin 版由 Spikerko 移植，`core/…/slobjpack/SLObjPack.kt:1-9`）；本仓库再把 API 的 JSON 转成 TTML（`SpicyLyricsProvider.kt:265-296`）。
- 都用 @kawarp/core：原版直接用 JS 库 1.3.1，本仓库是 1.2.0/1.2.2 的 AGSL + CPU 1:1 移植（`app/…/canvas/kawarp/`）。
- 都用 spr 弹簧（MIT）和 cubic-spline（MIT）。
- 本仓库独有：多源聚合（约 16 个 provider）、Spotify 匹配、跨语言目录名查询、**blend（把一个来源的歌词文本和另一个来源的逐字时间合成一份 TTML）**、翻译、人工罗马音对齐、MediaSession 时钟。

**许可证对 GPL-3.0 移植的含义**

- AGPL-3.0 与 GPL-3.0 可以组合（两者 §13 互认），但被并入的部分保持 AGPL；逐行翻译 Kotlin 到 Swift/Go 等于制作衍生作品。建议：只取常数、判定规则和算法思想，按行为重写。
- **blend、来源抓取顺序、Genius 罗马音对齐改编自 mild-lyrics，许可证标注 "N/A"**。若上游确实没有许可证，默认保留所有权利，本仓库对这部分的 AGPL 授权本身就可能站不住 [推，未核实上游仓库]。Lyrimuse 不应复制这部分代码（`core/…/network/data/blend/`、`LyricsOrigins.kt` 的顺序表、`HumanRomanization.kt`），只能借鉴思路后完全自行实现。代码注释里的 `` `_blended` ``、`` `_pair` ``、`` `_restream` `` 等反引号名字，以及"Python's round()"、"difflib"等说明，显示它移植自一份 Python 实现（`LyricsBlender.kt` 全文，`BlendText.kt:152,234`，`SequenceMatcher.kt:3-12`）。
- MIT 部分（Kawarp、spr、cubic-spline、pinyin 字典、kuroshiro 规则、aromanize 规则）可以从各自的 MIT 原版移植，保留版权声明。

---

## 2. 渲染管线

### 2.1 架构 [码]

- **一个 Compose `Canvas` + 一个 `withFrameNanos` 循环**，在组合之外读 `currentTimeMs()`，因此时钟变化不会触发重组（`app/…/canvas/LyricsView.kt:338-410`，`docs/architecture.md:15`）。
- 分工：`LyricsLayoutCalculator` + `LineWrapper` 排版（Compose `TextLayoutResult` 逐词测量）；`LyricsAnimator`（弹簧/样条）出每行每词的动画状态；`ScrollPolicyController` + `ScrollManager` + `RippleScroll` 管滚动；`LyricsRenderer` 绘制；`LetterSynthesizer` 生成长音的逐字母时间。
- **没有用 RenderEffect，也没有用于歌词的 AGSL**；AGSL `RuntimeShader` 只用于 Kawarp 背景（`KawarpBackground.kt:245`、`KawarpSnapshot.kt:51`）。
- 绘制手段（`app/…/canvas/LyricsRenderer.kt`）：
  - **填色**：每个词片段一个 `Brush.horizontalGradient`，在文字局部坐标里放 4 个色标，算出与 CSS 渐变"带子部分落在盒外时夹紧"一致的颜色（`:40-107`）。注释说明不走纯色快速路径，因为 Skia 用渐变着色器和纯色画同一 alpha 时深浅不同，未唱词与激活词的暗尾会对不上（`:73-78`）。
  - **辉光**：先用透明色 + `Shadow(blurRadius)` 画一遍"只有阴影"的文字，再用 `Shadow.None` 画正文；Compose 的 `TextLayoutResult` 会记住上一次的阴影，所以每次都必须显式传 `Shadow.None`（`:144-161`，`CLAUDE.md` "Renderer conventions"）。
  - **景深模糊**：非激活行同样是"透明文字 + 白色阴影"，阴影半径 = 距离模糊（`:212-236`）——与原版 CSS 的"阴影即字形"同一招。
  - **彩色 emoji**：先 `saveLayer` 画白色字形，再用 `BlendMode.SrcIn` 盖渐变，模仿 `background-clip: text` 下 emoji 只是一个形状（`:109-131`）。
  - **效果尺寸按字号缩放，不按屏幕密度**：以桌面 56px 字号为基准（`REFERENCE_LYRIC_SIZE_CSS_PX = 56`，`:314-328`）。
  - **上下边缘渐隐**：整块画到 Offscreen 图层，再用竖向渐变 `BlendMode.DstIn`；顶部 16dp 全透明、64dp 处全不透明，底部对称（`LyricsView.kt:641-651`，`LyricsMask.kt:10-20`）。

### 2.2 帧循环与时钟 [码]

- `withFrameNanos` 每帧：取时钟 → `BloomMotion.scroll()` 求本次定时滚动 → `scrollPolicy.decide()` 选目标行 → `animator.animate()` → 计算间奏开合造成的动态 Y 偏移 → 绘制（`LyricsView.kt:352-410`）。
- `dt = clamp(帧差, 0, 2 × 名义帧间隔)`，恢复后的第一帧用名义间隔（`LyricsView.kt:844-847`）。
- 省电：暂停且画面连续 30 帧不变就休眠，150ms 轮询一次或被触摸唤醒（`REST_AFTER_STILL_FRAMES = 30`、`REST_POLL_MS = 150`，`:831-833`）；不可见时停止；歌词页请求 60Hz 显示模式（"Smoother motion"可解除，`docs/architecture.md:18`）。
- **两级时钟**：
  - `PlaybackClock`（`app/…/lyrics/spicy/PlaybackClock.kt:5-39`）照搬原版 `GetProgress`：先用锚点外推（`位置 + (now − 锚点时刻)`），再用预测时钟一阶低通 τ=300ms 拉回、误差 >500ms 直接跳，播放时 +100ms 输出延迟补偿。
  - `LyricClock`（`core/…/playback/LyricClock.kt:5-33,186-209`）处理 MediaSession 上报：本机播放器的上报彼此只差 1–2ms，偏差 ≥15ms 立即采纳；"转发"会话（KDE Connect 等 `PLAYBACK_TYPE_REMOTE`）的上报当选票，两张相隔 ≥300ms、彼此差 ≤30ms 的票一致才移动；≥1s 的跳变、歌曲前 3s 的上报直接采纳；暂停上报先经 `ClockCorrection.reportBiasMs` 去偏（YouTube Music 恢复后会从旧暂停位置继续数，Spotify 恢复后的上报偏早），选票窗口 5s、最多 64 张。
  - 另有按音频输出路由（蓝牙/扬声器）分别保存的歌词延迟、每首歌延迟、点按校准（`app/…/playback/AudioOutputProfiles.kt`、`SongDelays.kt`、`TapCalibration.kt`）。

### 2.3 排版与分词（含 CJK）[码]

- 字号：`clamp(宽度dp × 0.07, 29.6sp, 56sp)`（静态歌词 `× 0.05`、12.8–40），再乘 App 字号缩放；行高 1.1818；行距 Bloom 0.8em、Spring 0.6em（**改成按字号**而非原版的 1cqw，注释说 1cqw 只有字号的 14%，新行和折行看起来一样远）（`app/…/canvas/LyricsLayoutMetrics.kt:17-34`）。
- 内容区：无对唱时左右各留 5%；有对唱时远离的一侧内缩 15%（Duet Line Padding）或 5%（`:36-50`）。
- **`LineWrapper` 模拟浏览器换行**（`app/…/canvas/LineWrapper.kt:3-121`）：
  - 逐字歌词：没有空格粘在一起的音节组成一组，整组换行；只有比一整行还宽的组才在组内断开，断在填满处，后面的词接着排在剩余空间。
  - 逐行/静态歌词（文本模式）：在空格处和**任意两个 CJK 字符之间**可断；行首禁则字符 `、。，．・：；？！゛゜ヽヾゝゞ々）］｝」』】〕〉》〙〗〟'"｠»,.!?)]}…‥`，行尾禁则 `（［｛「『【〔〈《〘〖〝'"｟«([{`。
  - 拉丁单词比一行还宽时允许任意处断开。
  - 防孤字：断开的词如果只剩一个片段落到最后一行，就从上一行多带一个下来（上一行至少保留两个、且放得下）。
- `CjkDetector`：CJK 统一表意（含扩展 A、兼容）、平假名、片假名、韩文音节/字母（`core/…/parser/CjkDetector.kt:3-15`）。`GraphemeSegmenter` 按字素切分；`ScriptFontSelector` 给阿拉伯/波斯文用 Vazirmatn、格鲁吉亚文用 Noto Sans Georgian。
- **长音判定排除 CJK 粘连**：`LetterSynthesizer.startsNewWord` 把汉字、假名、泰/老挝/缅甸/高棉文视为"无空格文字"，粘连只表示同一行、不表示同一词；韩文因为有空格分词，粘连音节会合并（`app/…/parser/LetterSynthesizer.kt:109-166`）。这一点比原版 Bloom 严谨（原版见姊妹笔记 2.3）。

### 2.4 逐效果实现

渲染常量与 spicy-lyrics 完全一致，这里只列出核实过的对应位置和移植版特有的差异。

#### 逐字填色 [码]

- Bloom：`BloomMotion.sweepEdges`（`BloomMotion.kt:79-120`）= 原版 `updateLineSweep`；`FADE_EM = 0.882`、`RUSH_MS = 500`、`reach()` 表（`:53-69`）；色调 `LIT 0.94`、`UNLIT 0.18`、背景人声 `0.35`（`:28-32`）；唱完行 250ms 后用 350ms `cubic-bezier(0.39,0.575,0.565,1)` 回暗，逐行歌词亮 300ms / 暗 400ms `cubic-bezier(0.33,0,0.2,1)`（`:42-49`）；`wipeStops` 把 −50..100 的位置换算成色标（`:152-160`）。
- Spring：`RenderConfig`（`app/…/lyrics/spicy/RenderConfig.kt:62-80`）亮 0.85、暗 0.5、逐行暗 0.35、背景人声 0.6/0.3、未唱行不透明度 0.51、已唱 0.497。逐行歌词竖向自上而下填（`LyricsRenderer.kt:163-210`）。

#### 字符抬升 [码]

- Bloom `lift()`：ω=5、ζ=0.93、0.0588em（`BloomMotion.kt:162-177`）；`POSITION_SHIFT_MS = 33.5`（`:25-26`）。
- Spring：样条与弹簧常数（`LyricsAnimator.kt:57-121`）；spr 弹簧移植 `SpringSimulation`，注释写明 `step` 不夹 dt、不做吸附，`setGoal` 保留速度（`app/…/animation/SpringSimulation.kt:9-113`）。
- 词的缩放原点：拆开的词首音节从右缘长、中间从中心、末音节从左缘，让整词向外张开（`LyricsRenderer.kt:299-312`）。

#### 长音强调 / 辉光 [码]

- 判定（`LetterSynthesizer.kt:168-182`，`RenderConfig.kt:85-88`）：时长 ≥1000ms；Bloom 2–7 个字素、非背景人声；Spring 1 个字素以上（单字 "I"、"oh" 也会拆）；非 RTL。
- 时间窗（`LetterSynthesizer.kt:191-207`）：Bloom 起点 +21ms、终点 +40ms；Spring 终点 −250ms。每个字符（含标点）都拆成独立字母。
- Bloom flame `BloomMotion.flame()`：峰值 `0.14 × (clamp(时长/1s, 1, 2) − 1)`、错开 `min(0.4×时长/n, 400ms)`、保持 `2×时长/n`、阶段 ≤3s、辉光 α 0.5、半径 `0.17em + 1/56em`、按字母宽度向外推开（`BloomMotion.kt:179-287`）。
- 多音节词按整词判断（`LetterSynthesizer.bloomWords`，`:86-107`），`runStarts` 让同一词的音节共享一次膨胀和填色边（`:71-84`）。
- "合并音节"三档：全部、平稳演唱的（音节间隔 ≤100ms、无内部空格、无非末尾连字符、各音节每字符速度与整词相差不超过 3 倍）、只合并长音词（`RenderConfig.kt:5-14`，`LetterSynthesizer.kt:124-151`）。

#### 换行滚动 [码]

- Bloom 定时滚动：480–750ms，按空隙 200–750ms 插值，`cubic-bezier(0.4,0.1,0,1)`，目标行以下延迟 25/44/56/63ms，`leadMs = min(时长, 空隙)`（`BloomMotion.kt:360-400`）。
- `RippleScroll`（`app/…/canvas/RippleScroll.kt:8-104`）：列表先吸附到终点，每行按自己的位置追：定时模式所有行同时长、目标行以下依次延迟；弹簧模式（"淡出已唱行"开启时）临界阻尼 2.1Hz、逐行 42ms、目标行以下步长 ×0.9；位移 >0.7 视口直接跳；收敛 0.2px、4px/s。
- `ScrollManager`（`:306-326`）：用户滚动冷却 750ms；回弹过界 60px、回位速率 12；手动 glide `cubic-bezier(0.4,0,0,1)` 最多 90 帧；平滑滚动弹簧 1Hz、ζ=1。
- 目标行选择 `ScrollPolicyController`（`PIN_LOOKAHEAD = 2`，`:52`），与原版 `ScrollTarget.ts` 一致。

#### 景深 [码]

- 模糊 `min(1.25 × 行距, 6.83125)`，乘以 `字号/56`（`LyricsAnimator.kt:114-116,682`；`LyricsRenderer.kt:212-236`）；激活行、关闭景深、低性能模式时为 0。
- 不透明度：Spring 0.51/0.497；Bloom 1。Bloom 行静止 0.98，激活时延迟 150ms 用 500ms `cubic-bezier(0.4,0.1,0,1)` 放大到 1，结束延迟 50ms、350ms 缩回（`BloomMotion.kt:34-40`）。

#### 背景 [码]

**Kawarp（Android 13+，默认）**：`app/…/canvas/kawarp/KawarpBackground.kt`

- 一个融合 AGSL 着色器（`:47-168`）= Kawarp 的 BLEND + DOMAIN_WARP + OUTPUT 三个 pass，外加原版的 CSS `saturate(2.5) brightness(0.65)`：
  - uv 先按 `uScale` 缩放；`t = uTime × 0.05`；`centerWeight = 1 − smoothstep(0, 0.7, |uv − 0.5|)`；四个 simplex 噪声 `n1 = snoise(uv×0.35 + (t, 0.7t))`、`n2 = snoise(uv×0.35 + (−0.8t, 0.5t) + 50)`、`n3 = snoise(uv×0.9 + (1.2t, −t) + (100,0))`、`n4 = snoise(uv×0.9 + (−t, 1.1t) + (0,100))`；`warp = (n1·0.65 + n3·0.35, n2·0.65 + n4·0.35) × centerWeight`（`:114-123`）。
  - 在扭曲后的坐标采样当前与下一张 128² 模糊封面，`mix(c1, c2, uBlend)`。
  - 暗角 `1 − dot(vc,vc) × 0.3`；饱和 `mix(灰, 色, 1.5)`（Rec.601）；按 300×150 后备缓冲的格子做双线性插值的逐帧抖动 `(noise − 0.5) × 0.008`；夹到 [0,1]；再做 CSS 饱和 2.5（Rec.709 权重 0.213/0.715/0.072）、夹紧、×0.65（`:132-164`）。注释：CSS 滤镜之间各自 8 位量化，所以中间也要夹紧，否则移植版偏亮。
  - 保留了浏览器里"封面上下颠倒"的现象（WebGL 纹理坐标原点在左下，图片上传不翻转），以求与网页版一致（`:107-109`）。
- 换封面：后台线程 `KawarpBlurCore.process` 做双线性降采样到 128²、可选暗部着色（`luma` 的 `1 − smoothstep(0, 0.5)`）、N 轮 Kawase（第 i 轮 ±(i+0.5) 像素四角采样平均），存成 **RGBA_F16**（避免 8 位色带）（`KawarpBlurCore.kt:3-73`，`KawarpBackground.kt:185-206`）。视频帧走拆成横竖两遍的快速版（`KawarpBlurCore.kt:76-129`）。
- 交叉淡化：半余弦 `0.5 − 0.5·cos(π·f)`，500ms，首图 1s 后改为 1000ms（`KawarpBackground.kt:263-282`）。
- **只在 300×150 的画布上跑着色器，再用 `graphicsLayer` 放大铺满**（注释：比逐屏幕像素少约 60 倍工作量，`:406-437`）。
- 动态封面（Apple Music 动态封面视频）：约 12fps 取 64px 帧，每帧用 τ=150ms 指数缓动接入，而不是交叉淡化（`:441-449`）。
- 速度：引擎每帧以 5% 逼近目标速度，播放 1、暂停 0.1（`KawarpEngine.kt:24-46`）；暂停且速度降下来后 20fps 绘制（`KawarpBackground.kt:531-536`）；"随音乐运动"用 Spotify 音频分析驱动时钟（`kawarp/BackgroundMotion.kt`，与原版相同思路）。
- 模糊滑杆：60% 对应库默认 8 轮，范围 1–40 轮（`:239-244`）。

**旧版旋转圆（Android 13 以下）**：`app/…/canvas/DynamicBackgroundRenderer.kt:12-31`

- 4 个圆，各自显示同一张模糊、圆形裁剪的封面，以不同角速度旋转、不同透明度叠加：底层居中、半径 1.5×长边、转速 −0.25×、α 1；中心 0.75–1.0×、+0.5×、α 0.75；左下 0.75×、+1.0×、α 0.5；右上 0.5–0.65×、−0.75×、α 0.5。基础转速 0.25 rad/s，128 纹理、模糊 45（`StackBlur` 三遍方框模糊近似高斯），颜色矩阵 = 饱和 2.5 + 亮度 0.65。
- 结构上比 Kawarp 更接近 AM 的"多份旋转副本"，但每份先模糊再叠加，和 Lyrimuse 现行 AMBackdrop 的做法一样（而不是 AM 的先合成后模糊）。

**其他**：Legacy（iPixelGalaxy fork 的样式，`ui/background/LegacyBackground.kt`）、静态图（滤镜 + 1.25 倍）、Color（`CoverColors` 本地取三档主色）、Spotify Canvas 视频的 80px 宽模糊氛围层（`ui/background/CanvasAmbient.kt`）。"Refined Background"开启时所有背景变化 1.5s 交叉淡化（`docs/architecture.md:15`）。

#### 间奏点 [码]

- 时间线：前一主唱行结束到下一主唱行开始 ≥3s（"淡出已唱行"模式 5s）插入 INTERLUDE 行；前奏从 0 算到首个主唱音节（不是首行，背景人声可能更早）（`core/…/models/LyricsTimelineBuilder.kt:3-50`）。三点各占 1/3，整体提前 550ms 结束（`:52-68`）。
- Bloom 曲线 `dotOpacity`/`dotGroup`（`BloomMotion.kt:289-358`）= 原版 `animateRefreshedDot`。Spring 点弹簧常数 `LyricsAnimator.kt:94-101`。

#### 对唱 / 背景人声 / 译文 / 罗马音 [码]

- 对唱：TTML 里 `v2`/`v2000` agent，或本仓库自定义属性 `spicy:oppositeAligned="true"`（blend 输出会写这个属性）为对侧（`core/…/parser/TtmlLyricsParser.kt:128-136,198,218`）。
- 背景人声：`LineRole.BACKGROUND`，与主唱行共享 `groupId`（`core/…/models/Line.kt:3-31`）；字号 0.75×（`LyricsLayoutCalculator.kt:307`）；"弹出"选项同原版。另外，行首/行尾的 "(…)" 会被拆成该行的背景人声（`core/…/lyrics/BackgroundVocals.kt:5-24`）。
- **译文**（移植版新增）：每行下一行，透明度 0.65（`app/…/canvas/TranslationRenderer.kt:16`）；可在行下或替换原文；"动画化下方行"选项让译文跟着行扫光。来源：TTML 的 `x-translation` 或 `iTunesMetadata` 翻译、Genius 人工翻译、Google 免费网页翻译或用户自己的 DeepL key（`core/…/translation/`）。
- 罗马音：0.6em 行（`LyricsLayoutCalculator.kt:92`）；本地 kuroshiro + kuromoji（日，整行语境）、pinyin 字典（中）、aromanize 规则（韩）、自写希腊/西里尔表；Genius 人工罗马音按行对齐后覆盖（见 3.7）；NetEase `romalrc` 兜底。

#### 对齐 [码]

左对齐；对侧和 RTL 右对齐。横屏布局里歌词框的当前行居中（`docs/architecture.md:17`）。

#### 交互与性能 [码 / README 自述]

- 点行跳转（可选提前 300ms）、手动滚动/甩动、点封面播放暂停等。
- README 自述（Pixel 7 实测，未核实）：后台 <1% 单核 CPU；显示歌词比桌面多耗约 0.34W；90Hz 下 5600 帧只有 1 帧卡顿。低性能模式关闭最贵的效果（辉光、景深、动画背景）。

---

## 3. 歌词解析与处理

### 3.1 识别正在播放的曲目 [码]

- `SessionAccessService` 是一个空的 `NotificationListenerService`，只为拿到 `MediaSessionManager` 权限（`docs/architecture.md:7`）。
- 选会话 `bestSession`：当前跟随的会话在"粘性"窗口内保留；否则优先正在播放的本机播放器，再是正在播放的远程镜像，再是当前会话、任意本机播放器、任意会话（`app/…/playback/NowPlayingSession.kt:32-56`）。
- **歌词按"标题 + 歌手"（小写）做键**，因为播放器会分几次更新才把元数据填全；播放时钟按完整曲目身份（`:58-65`）。
- 请求名清洗 `TrackNameCleaner`（`core/…/network/data/TrackNameCleaner.kt:3-65`）：
  - 本地文件播放器把文件名当标题：去扩展名、去曲目号（`03 - `、`1-03. `、`07) `、`01 `；裸数字只在补零时去，避免误伤 "7 rings"）、去下载站后缀（`(Official Music Video)`、`[Lyrics]`、`(HD)`……刻意不碰 `(Remix)`、`(feat. X)`、`(Taylor's Version)`）、全下划线时换成空格；歌手缺失或为 `<unknown>` 时从 "Artist - Song" 拆出。
  - 视频播放器（YouTube Music）：歌手是频道名，去掉 `VEVO`、` - Topic` 后缀；标题是 "Artist - Song (Official Video)" 时，只有当破折号前的部分与频道名（去空格小写后）相同才拆分。
- Spotify 曲目 ID：从会话的 `mediaId`/`METADATA_KEY_MEDIA_ID`/`mediaUri` 里取（Spotify App 会给），否则走匹配；用户可手动指定 Spotify ID，按标题+歌手保存、值里带时长，时长差 >3s 不复用（`NowPlayingSession.kt:99-147`）。
- 查询请求 `LyricsLookupRequest`：title、artist、album、durationSeconds、spotifyTrackId（`:67-81`）。

### 3.2 来源 [码]

约 16 个 provider（`core/…/network/data/providers/`），默认开启 Spicy Lyrics、LRCLIB、AMLL TTML DB、Unison、LRCMux、lrc.red，其余需用户打开（README）：

| provider | 要点 |
|---|---|
| Spicy Lyrics | 需要 Spotify ID；先问 Spicy 自己的曲目搜索（只信 `exact` 档的首个结果，连同最多 3 个 `variants`），否则匿名 Spotify 搜索 + `SpotifyTrackMatcher`（`core/…/spotify/SpotifyTrackResolver.kt:10-69`）；返回社区 TTML / Apple Music / Spotify(Musixmatch) |
| RMM Revival | 按 Apple Music ID 中转 Spicy 的 API |
| lrc.red | 按 ISRC 给出 Apple Music TTML（把 `itunes:` 改名成 `lrc:`，provider 再改回）；`byModel` 标记其自研模型生成的逐字，单列为 "lrc.red AI syncs" 来源；可现场请求模型逐字化 |
| AMLL TTML DB、Unison（也可经 Spicy 的商店列表按 ISRC 取）、LRCMux、LRCLIB | 见下 |
| QQ 音乐、酷狗、酷我、网易云 | 中文目录，默认关闭；QRC 解密、KRC、酷我 LRCX 改写成 KRC、YRC → TTML |
| Genius、YouTube 字幕、自定义 GET 模板 | 纯文本/逐行；自定义源排在所有内置源之后 |

- LRCLIB（`core/…/network/data/LyricsSource.kt`）：精确 GET；记录"太单薄"（歌长 >60s 却不到 3 行且不到 8 个词，任何人都能覆盖记录）时改走搜索（`:120-126`）；搜索结果要求标题、歌手归一化后相等，时长差 ≤8s，按专辑是否一致、再按时长差排序（`:128-141`）；503 先试搜索再排队。
- 网易云（`core/…/providers/NetEaseLyricsProvider.kt:50-133`）：搜索结果过滤 = `sameTitle || sameReading`、`sameArtist`、`lengthMatches`（默认 ±8s，`RemoteLyricsProvider.kt:23-24`），取前 3 个并行拿歌词，**优先第一个有 YRC 的版本**（"逐字属于发行版本而不是歌曲，搜索的首选常是未计时或只有署名的版本"），再退到有时间戳的 LRC、纯文本；罗马音可从兄弟版本借。
- YRC → TTML（`:131-168`）：词起点是整曲绝对毫秒；若首词起点 +1s 仍早于行首，视为相对时间，加回行首；署名行、版权行去掉。

### 3.3 选择：时间质量优先，其次固定来源顺序 [码]

`core/…/network/data/RemoteLyricsSource.kt:73-370`，`LyricsOrigins.kt:37-91`

- 用户排序的是**来源（origin）**而不是 provider：一个答案排在它所属来源的位置，同一来源内再按 provider 的固定顺序。默认来源顺序：**Spicy 社区 → AMLL TTML DB → Apple Music → Unison → Spotify(Musixmatch) → 酷狗 → 网易云 → QQ → 酷我 → LRCLIB → lrc.red AI → Genius → YouTube**（`LyricsOrigins.kt:73-91`）。
- 中转 provider（Spicy、RMM、lrc.red）的答案按 `originName` 归到它真正的来源（例如 Spicy 返回 Apple Music 的歌词就排在 Apple Music 的位置；没有上传者的 Spicy 答案视为 Apple Music）（`LyricsOrigins.kt:112-120,185`，`docs/architecture.md:10`）。
- 胜出规则：**先比时间质量（逐字 3 > 逐行 2 > 纯文本 1），同质量按来源顺序**，从不看"谁先回来"（`RemoteLyricsSource.kt:73-83,315-318`）。质量是解析后实测的：TTML 先解析，空的或坏的 TTML 不能冒充逐字（`RemoteLyricsProvider.kt:158-173,230-244`）。
- 每个来源可以单独关掉某种时间质量（例如只要它的逐字）（`RemoteLyricsPolicy.syncTypesOff`，`RemoteLyricsProvider.kt:137-149`）。
- 抓取：排第一的 provider 先单独请求，最多等 1s（`LEAD_HOLD_MS`），没解决就并行请求其余（`:209-230,457`）；每有结果回来就重新选一次并推给界面（`onUpdate`）；**当前最佳已是逐字、且排在它前面的都已回话时停止**（`settled`，`:249-259`）；冷却/退避由 `ProviderCooldownTracker` 管。
- 取回后的统一清洗（`fetch`，`:372-407`）：
  - `withoutFakeTiming`：LRC 里有文字的行如果不到 2 个不同时间戳（QQ 给未计时文本、酷我把每行都打成歌曲结尾时间），降级为纯文本（`RemoteLyricsProvider.kt:193-211`）。
  - `withWordTimingAsTtml`：增强 LRC（`<mm:ss.xx>`）转成逐字 TTML（`:213-222`，`core/…/lyrics/LrcConverter.kt:28`）。
  - 中文目录（QQ/酷狗/酷我/网易云）：未命中时用**本土名字**再问一次（见 3.5）；命中后过 `LyricsFurniture.clean`（见 3.4）；整首只是"纯音乐，请欣赏"之类的说明视为未命中。

### 3.4 中文目录的"家具"清理 [码]

`core/…/network/data/blend/LyricsFurniture.kt`、`BlendDonors.kt`

- 段落标题（verse/chorus/副歌/主歌/间奏……）整行删除（`LyricsFurniture.kt:19-27`）。
- 首尾的署名/版权连续段：中文"角色：名字"、`OP/SP/ISRC`、"未经许可"、"TME享有"、英文角色词 + 冒号、"Role : Name"形状、`℗©`……从两端向内连续删除（`:29-58,71-84`）。
- 开头的"歌名 - 歌手"卡片（任一顺序，或连写）：署名可能用目录自己的文字或拼法，只要标题精确相同即可（`:138-162`）。
- **被当成独立行塞进来的译文**（`translations`，`:194-212`）：统计"相邻两行文字种类不同"的转折；若其中至少 3 个转折的后一行"挤压"（每个音节或演唱单位 <0.06s，或逐行时与前一行同一时间戳），且挤压转折至少占同类转折的 1/4，就把所有"主语言行 → 译文语言行"的后一行删掉。真正的双语歌没有挤压行，单个挤压的和声也不会触发。
- 作为 blend 的计时来源时还会（`BlendDonors.shape`，`BlendDonors.kt:55-63`）：把括号里的和声从主唱音节里提出来成为背景组（`(` `[` `（` `【` 成对，`「」` 不算）；"假逐字"（各音节时长相差 <6ms 且都 >1.2s，即把行长平均分给每个词）退回逐行（`:174-182`）。

### 3.5 元数据匹配（含跨语言）[码]

- **`NativeNames`：拿本土名字重查中文目录**（`core/…/providers/CatalogueNames.kt:87-151`）。只在标题和歌手全是拉丁字母时触发（例："New Genesis" by Ado 在日本叫"新時代"）。流程：用 iTunes 美区搜索 `标题 歌手`（取前 10 条），筛出 `sameTitle`、歌手包含关系、时长差 ≤3s 的最接近者 → 拿它的 `trackId` 依次在 **jp、kr、tw、hk** 店面 `lookup`（Apple 的 trackId 跨店面相同），第一个返回非拉丁名字且与原名不同的就用它。每首歌只查一次、结果缓存。
- **`CatalogueTitles`**（`:17-85`）：
  - `sameTitle`：归一化后相等；或去掉任一方的括号标签后相等，但若对方的标签声明了我们没有的版本（live/acoustic/cover/remix/instrumental/karaoke/nightcore/demo/slowed/sped up……，驼峰也拆开识别）则不算。
  - `sameArtist`：对方署名包含我方；或两边文字种类不同（cjk/hangul/latin）时，**标题精确相同 + 时长差 ≤2s** 就放行（"TK from Ling tosite sigure" vs "TK from 凛として時雨"）。
  - `sameReading`：日文标题用本地罗马音读出来后，与播放器给的罗马字标题逐字母相等（"可愛くてごめん" vs "Kawaikutegomen"）。
- **`SpotifyTrackMatcher`**（`core/…/spotify/SpotifyTrackMatcher.kt:47-243`）：
  - 得分 = 100 × (标题相似度 × 0.55 + 歌手 × 0.30 + 时长 × 0.15) − 版本冲突 18 − 每个"只有 Spotify 标题才有的部分" 10；相似度为字符二元组 Sørensen–Dice；时长分 `max(0, 1 − |Δ|/15s)`；标题按 " - "、"/"、"|"、各种括号切成多部分逐一比较（feat. 等署名部分不算标题）；歌手按 feat/ft/with/x/&/,/;// 拆开，整串也保留（"Simon & Garfunkel"）。
  - 可信门槛：得分 ≥82、标题 ≥0.78、歌手 ≥0.55、时长差 ≤8s、无版本冲突（版本词含 english/japanese 等语言版本）。
  - 第一名领先 <4 分时：同分组里专辑名唯一精确匹配者胜；否则若不是同一录音则判"模糊"、不给结果（"宁可不显示，也不把现场版/混音版歌词挂到录音室版上"）。
  - 同一录音的其他 ID（单曲/专辑/合辑）作为备选，最多 3 个：标题部分有交集、歌手有交集、时长差 ≤2s。
  - 归一化：NFKD、去组合附加符号、小写、`&` → and、非字母数字换空格。**没有简繁转换。**
- **简繁**：全仓没有任何简繁转换（grep `Traditional|Simplified|opencc|Hant` 只在翻译语言代码里出现）。推论：NativeNames 从 tw/hk 店面拿到的是繁体名，去问网易云/QQ 时，`sameTitle` 的比较不做简繁归一，繁体标题对不上简体目录 [推]。

### 3.6 Blend：多源对齐合成 [码]

`core/…/network/data/LyricsBlends.kt`、`blend/LyricsBlender.kt`、`blend/BlendText.kt`、`blend/SequenceMatcher.kt`、`blend/BlendDocument.kt`。**默认关闭**（Settings → Sources）。这是两个参考仓库里与 Lyrimuse"全源对齐、按特征选源、合成一份 TTML"最接近的实现，下面按步骤记录。

**定义与排位**

- 7 个 blend（`LyricsBlends.kt:35-45`）：QQ 计时；酷狗计时；网易云计时；网易云计时 + QQ 补；网易云计时 + 酷狗补；酷我计时（注释：酷我的逐字大多就是 QQ 的数字，只增加覆盖、不算第二意见）；网易云计时 + 酷我补。
- 排位：放在计时来源所属的来源里、排在该来源 provider 之前（`LyricsOrigins.kt:64-72`）。若排在它上面的来源已有逐字答案就不建（`RemoteLyricsSource.kt:176-177`）。不额外发请求，只用已到手的答案。
- 基底（base）：排在它上面、可用的答案里时间质量最好的一份（通常是 Spicy API 返回的逐行 Apple Music）；都没有时用 LRCLIB 兜底。若上面没有 Apple Music 自家的歌词、而 lrc.red 有模型逐字，就把它当作"Apple 的行"、只保留行起点（每行结束于下一行起点、最多 10s，末行 6s）（`LyricsBlends.kt:80-108`，`BlendDocument.kt:58-75`）。
- 同为最佳质量的多个 blend 并列时，"时钟漂移"明显更小的一个可以排到这一串 blend 的最前（领先 >0.015 或 >20%），但不越过非 blend 答案（`LyricsBlends.kt:49-78`，`RemoteLyricsSource.kt:359-363`）。

**数据形状**（`BlendDocument.kt:1-48`）：`BlendSyllable{text, start, end, partOfWord, guess}`（秒）→ `BlendGroup{syllables, start, end}` → `BlendLine{text, start, end, lead, background[], agent, oppositeAligned, recut}` → `BlendDoc{lines, songwriters}`。**没有译文、罗马音字段**——blend 只合成文本与时间。

**文本键** `BlendText.key`：只保留字母和数字、转小写（`BlendText.kt:30-36`）。汉字算字母，所以中文按字比较；按 UTF-16 单元遍历，**扩展 B 等增补平面汉字（代理对）会被丢掉** [推]。没有简繁归一。

**算法流程**（`LyricsBlender.blend`，`LyricsBlender.kt:651-911`）

1. **行配对** `pair`（`:107-160`）：基底与计时来源各自把行变成 key；用 difflib `SequenceMatcher` 的匹配块取完全相同的行；再在相邻已配对行留下的窗口里找近似行（长度比 ≥0.65、不是"一方是另一方的完整片段"、相似度 >0.75 取最高）；配对数 ≥ 较短一方行数 × 0.55 才认为是同一首歌。比较前先从基底文本里去掉"计时来源单独列为背景行"的括号和声。
2. **重复段消歧** `timely`（`:213-230`）：每对行的时间差，与前后各 3 对的中位数相差 >0.75s、且这句在两边出现次数/序号不一致时，丢掉这次配对（防止配到另一遍副歌）。
3. **字符流重切** `restream`（`:177-211`）：配对不全时，把计时来源所有音节的字母连成一条串、基底所有行的字母连成另一条串，整体相似度 ≥0.80 才做；用匹配块把计时来源的音节按**基底的断行位置**重新切成行（`recut = true`），每个音节只归一行。
4. **单一归属** `oneOwner`（`:288-322`）：已配对行若用了被重切行占走的音节，在"计时词数不少、离基底行时间不远于 0.5s"时改用重切版本，保证没有音节同时计时两行。
5. **漂移度量** `wander`（`:258-269`）：各配对行时间差的中位绝对偏差（先扣掉两个时钟的固定差），少于 6 行不算；作为 `blendSteadiness`。
6. **双计时来源排序** `inOrder`（`:324-334`）：若第一来源的整体偏移 >0.05s，而第二来源偏移更小、且漂移不大于第一来源 +0.05，就交换主次（判断哪份计时属于这次录音）。
7. **问题行换源** `astray`/`steadier`（`:355-376`）：主计时来源中漂移 >0.75s 或 >34% 的音节起点是"猜的"（由整块时长按字符数均分而来）的行，若备用来源该行漂移 ≤0.5s 且猜测比例至少低 20 个百分点，就改用备用来源；主来源完全放不下的行（holes）也尝试备用来源。
8. **逐行合成**（`:767-875`）：
   - 行起点投票 `agree`：去掉与其他所有票都差 >1.5s 的离群票；剩 ≥3 票且最大最小差 >0.35s 取中位数，否则取最早（`:384-397`）。能成功"转写"的行直接用计时来源的起点。
   - **`relay`：只借时间，不借文字**（`BlendText.kt:89-138`）：把计时来源音节的切点映射到基底文字上——两边 key 相同则直接按长度切；不同则做字符级对齐（相似度 ≥0.75，重切行 ≥0.65），切点吸附到基底的词边界（`recut`，`:140-170`）；切点落在词中间时退回到前一个词结尾再越过空格，开括号归到后一个词；最后修复被撇号切开的词（"It'" + "s"），把一个时间覆盖多个词的块按字符数均分（`unlump`，标记 `guess`）。
   - 行终点：所有来源测得终点中**最早**的一个（`lastEnd`，`:399-400`），再按基底行尾/下一行起点做若干修正（`:851-859`，`BLEND_TAIL 0.35s`、`BLEND_HOLD 0.15s`）。
   - 和声：基底文本里括号内的和声，从计时来源的背景组池里找同词（或同为"叫喊词"）且起点在行 ±2s 内的，用基底的文字套计时来源的时间（`peelBracket`）；计时来源把行尾和声并在一行里时剥离（`peelAside`）；基底没地方放的计时来源和声（≤4 个词的叫喊或在别处重复的词），挂到起点之前最近一行作背景（`liftStrays`）；两行之间夹着一行无法匹配、而计时来源在空当里恰好只有一行时，借它的时间（`placeDark`）。"叫喊词"表：yeah/oh/ooh/ah/hey/la/baby/one…four 等（`BlendText.kt:17-25`）。
9. **顺序修复** `inStep`（`:610-649`）：取起点的最长不下降子序列，不在其中、且借错了重复段的行退回基底自己的时间。
10. **防重叠**：行结束超过下一行起点的部分削掉（只削最后一个音节的尾巴，内部音节的结束就是下一个的起点）（`:879-894,961-990`）。
11. **退位** `standDown`（`:88-97,939-959`）：若 blend 质量不如计时来源本身、或未计时行比例比计时来源高 ≥35%、或缺了计时来源 >15% 的内容，就改为"用基底的措辞重写计时来源的文档"（`reworded`）输出。
12. **输出 TTML**（`BlendDocument.kt:149-207`）：`itunes:timing` 为 word/line/none；`<p begin end ttm:agent spicy:oppositeAligned>`；逐字时每个音节一个 `<span begin end>`，非同词音节之间补空格；背景组写成 `<span ttm:role="x-bg">`；`<iTunesMetadata><songwriters>`。无法放置的行不写时间，解析器把它整行放在前后行的空当里（`TtmlLyricsParser.kt:286`）。署名来源写作 "Apple Music + QQ Music" 之类（`LyricsBlender.kt:904-910`）。

### 3.7 其他跨源合并 [码]

- **Genius 人工罗马音对齐**（`core/…/romanization/HumanRomanization.kt:6-14,73-133`）：清理 Genius 页面（段落标题、说明、嵌入行）→ 以**本地机器罗马音为桥**，对"我方行 ↔ Genius 行"做单调动态规划对齐：每个我方行可吃 1–4 个连续 Genius 行（Genius 常把一句拆两行），匹配分 = difflib 相似度 − 0.55，低于 0.55 不配；再拆分误合并的行、重新平衡、按逐字时间重排；只保留可信的匹配（"配错比保留机器读音更糟"）。
- 网易云 `romalrc` 兜底：它按一个个音拍写，用本地日文分词找到的词边界重新切开，只在两者一致处采用（`docs/architecture.md:15`）。
- 混合计时 `MixedSync`（`core/…/lyrics/MixedSync.kt:5-45`）：逐字歌词里整行只有一个跨度的行（AM 和部分中文源会混用）按逐行方式画；单词行无法自判，随同文字种类的多数。

### 3.8 支持格式与内部模型 [码]

- 格式：TTML（一等公民，"逐字时间永远不被压平成 LRC"）、LRC、增强 LRC、纯文本；provider 层还解 YRC、QRC、KRC、酷我 LRCX、Spicy API JSON、SLObjPack v1/v2。
- 渲染模型（`core/…/models/`）：`Line{words, startMs, endMs, agent, role(LEAD/BACKGROUND/INTERLUDE), groupId, oppositeAligned, translationReplaces, lineTimed, translation, untimed}`；`Word{text, startMs, endMs, isPartOfWord, isLetterGroup, letters[], romanizedText, translatedText, syllables[]}`；`Letter{char, startMs, endMs}`；`LyricsDocument{lines, footer(词曲作者、来源、制作者/上传者、译文与罗马音署名), type, documentId(=歌曲 URI + 来源 + 原始数据 SHA-256), translationLanguage}`（`Line.kt:3-40`，`Word.kt:3-36`，`ParsedLyrics.kt:98-115`）。
- TTML 解析补时间规则与原版相同：缺 end 延续到下一音节，无时间音节平分空隙（`TtmlLyricsParser.kt:322-354`）。

### 3.9 缓存与存储 [码]

- 内存：每首歌一份（已问过的来源结果，改顺序后可直接重选，不重新请求，`RemoteLyricsSource.kt:97-108`）。
- 磁盘：`cacheDir/lyrics/<清洗后的标题+歌手>[-<手动 Spotify ID 的 SHA-256 前 16 位>].json`，内容 `StoredPick{version, expiresAt, order, sourceId, payload, attempts, settled}`；默认保留 3 天（"保留更久"打开时找到歌词的保留 30 天），"没有歌词"也缓存，错误不缓存；**只有当前启用的来源顺序与存储时完全相同才复用**（`app/…/lyrics/NextLyricsBackend.kt:135-210,372-374`）。
- `CACHE_VERSION = 38`（`:356`）；`CLAUDE.md` 要求匹配、转换或 TTML 布局一变就加一。
- Lyrics Manager：用户导入的 TTML 存在 `filesDir/local-lyrics`（按清洗后的标题+歌手），优先于缓存和网络；还可链接一个歌词文件夹（.ttml/.lrc，按标签或"歌手 - 标题"文件名识别），索引缓存在 `lyrics-folder-index.json`（`docs/architecture.md:9`）。
- Genius 罗马音缓存：找到 7 天、没找到 1 天（`NextLyricsBackend.kt:489-519`）。

---

## 4. 与 Apple Music 原生的接近程度

**证据** [码]：

- 渲染器与 spicy-lyrics 常数一致；Bloom 是旧 "Apple Music" 风格的继任：`RendererStyle.kt:14-16` 写明 "The Apple Music style and Simple Lyrics Mode … became Bloom"，`:41-44` 把旧值 `AppleMusic` 迁成 Bloom。
- 竖屏大封面"底部融进背景，如 Apple Music 所示"（`docs/architecture.md:17`）；动态封面从 iTunes 查 Apple Music 的动态封面视频。

与 Lyrimuse 拟合的 AM 基准对照（细表见姊妹笔记第 4 节，此处只列移植版差异）：

| 项 | AM 基准 | 本仓库 |
|---|---|---|
| 文字动效 | 见基线 §2 | 同 spicy-lyrics Bloom；绘制改为 Compose 文字 + 阴影，效果尺寸按 56px 基准缩放 |
| 行距 | — | 改为按字号（0.8em），比原版 1cqw 更稳定 |
| 背景（13+） | 128² 封面、三份旋转副本、先合成后模糊 | Kawarp 噪声流体，同原版 |
| 背景（<13） | 同上 | 4 个旋转圆形副本，各自先模糊再叠加（结构更像 AM，但模糊顺序不同） |
| 时钟 | — | 两级平滑 + MediaSession 选票，比原版更复杂 |

**评分（1–5）**：**Bloom 文字动效 4 分**（理由同姊妹笔记：效果结构和关键常数接近，扣在唱后回落、色调不分层、长音放大约为 AM 两倍）；**背景 3 分**（Kawarp）/ **旧版旋转圆 3 分**（结构接近但先模糊后合成、亮度饱和用 CSS 风格的 2.5/0.65）。没有并排看过实际画面 [推]。

---

## 5. 与 Lyrimuse 现有管线的对比

### 5.1 渲染

与 spicy-lyrics 相同（见姊妹笔记 5.1），另有三点不同：

1. 绘制在单个 Compose Canvas 上逐帧完成，与 Lyrimuse 计划的 Metal 单渲染管线**形态最接近**（逐帧求值、自己做布局和换行、背景用着色器）；Lyrimuse 现在是 CA 预装动画。
2. 换行器 `LineWrapper` 自己实现"粘连组整体换行 + 禁则 + 防孤字"，Lyrimuse 用 CoreText/`WrapLayoutMath`。
3. 已经有译文行（0.65 透明度，可在行下或替换原文），渲染层面和 Lyrimuse 现有能力相当。

### 5.2 聚合与处理

| 环节 | Lyrimuse 现状（基线 §4–5） | Lyrimuse 新方案 | Spicy-Player |
|---|---|---|---|
| 来源数 | 16 源并发，熔断限流，补查轮 | 全部聚合 | 约 16 provider；首源先问 1s，再并发；冷却退避 |
| 剔错 | 源内闸（标题、歌手、源自报时长）+ 硬拒 + 打分扣分 | 时长过滤 | 每个 provider 自己过滤：中文目录时长 ±8s、LRCLIB ±8s、NativeNames ±3s、跨文字种类歌手 ±2s；Spotify 匹配 ≤8s；"纯音乐"说明、假时间戳、单薄记录 |
| 选择 | 打分（逐字 +400 等），无静态来源偏好 | 按特征的固定来源优先级（AM > 网易云 > QQ > 汽水 > 酷狗） | **时间质量优先，同质量按用户可调的固定来源顺序**——与新方案的"固定优先级"思路一致，但只选整份，不按特征拆 |
| 简繁 | 解析前转换（显示用） | 比较前繁转简 | **无** |
| 对齐 | 逐行文本相同才重挂时间轴；3-gram 共识 | 全候选逐字/逐字符对齐到同一时间轴 | blend：base + 1 个计时来源 + 1 个备用来源；difflib 行配对 + 字符流重切 + 切点映射；行起点投票（中位/最早）、终点取最早 |
| 特征合成 | 各源整份择优 | 行时间、逐字时间、译文、读音分别择源 | blend 只合成"文字 + 逐字时间 + 和声"；译文、罗马音走独立管线（Genius/机器翻译/本地罗马音/网易云 romalrc） |
| 输出 | YRC 语法缓存 | 每首一份 TTML | blend 输出 TTML；其他 provider 也尽量转成 TTML |
| 烘入译文 | 外文行与汉字行交替时摘出 | — | `LyricsFurniture.translations`：要求"挤压"（<0.06s/单位）的第二文字行 ≥3 处且 ≥1/4 |
| 括号和声 | 逐行逐字两边对得上才拆成背景轨 | — | 行首/行尾括号拆成背景行；中文目录的括号和声提成背景组；blend 中按计时来源的背景组配时间 |
| 跨语言元数据 | 歌手别名学习、别名轮、标题+专辑+时长 ≤1% 三角校验、繁转简搜索词 | 需要处理系统播放器给英文名 | **iTunes 店面换名（jp/kr/tw/hk）**、跨文字种类歌手放行（标题精确 + ±2s）、日文读音匹配 |
| 缓存 | 永久 + 打分版本重评 | — | 3 天/30 天，来源顺序一变就失效，`CACHE_VERSION` 38 |

---

## 6. 可移植性

所有条目都按"读懂后自行实现"处理：渲染部分是 AGPL，**blend/来源顺序/罗马音对齐源自许可证不明的 mild-lyrics**，只能借鉴思路。

| # | 内容 | 目标 | 工作量 | 说明 |
|---|---|---|---|---|
| 1 | blend 的对齐骨架：行级 difflib 匹配块 + 窗口内近似配对 → 字符流整体对齐重切 → 切点映射到基底文字（只借时间不借字）→ 重复段消歧（邻域中位偏移 0.75s）→ 漂移度量（中位绝对偏差）→ 行起点投票、终点取最早 → LIS 顺序修复 → 防重叠 → 退位条件 | Go 引擎的"全候选对齐到同一时间轴"一步 | L | 它是"1 个基底 + 1–2 个计时来源"的两两对齐；Lyrimuse 要 N 路，可以把基底换成"按特征优先级选出的文字源"，其他候选两两对齐到它，再按特征择源。需要补：**比较前繁转简**、增补平面汉字、译文与读音的对齐 |
| 2 | `relay` 的"切点映射 + 词边界吸附 + 撇号修复 + 按字符数均分 lump" | Go，逐字时间搬运 | M | 这是把 A 源逐字时间套到 B 源文字上的核心，与新方案"按特征选源"直接相关 |
| 3 | `NativeNames`：iTunes 美区搜索 → 同 trackId 在本土店面 lookup | Go，身份匹配一步 | S | 对"系统播放器给英文歌手名"正中要害；Lyrimuse 应加 **cn** 店面（简体），tw/hk 的繁体结果要先繁转简再比 |
| 4 | `CatalogueTitles`：版本词冲突、括号标签去留、跨文字种类歌手"标题精确 + ±2s"放行、日文读音匹配 | Go，源内闸 | S | 与 Lyrimuse 的三角校验互补（它不要求专辑相同） |
| 5 | `LyricsFurniture` 的署名/版权/标题卡/段落标题正则与"挤压第二文字行"译文检测 | Go，文本卫生 | S | 与现有"摘出烘入译文"对照补强；挤压阈值 0.06s/单位、≥3 处、≥1/4 |
| 6 | `withoutFakeTiming`（<2 个不同时间戳降为纯文本）、`unfake`（各音节等长即假逐字）、"纯音乐"说明识别、YRC 相对时间防护 | Go | S | 都是现成的边界规则 |
| 7 | `HumanRomanization.align`：单调 DP、1 对 ≤4 行合并、阈值 0.55、低置信不配 | Go/Swift，把别源的译文/读音按行对齐到基底 | S–M | 新方案"译文、读音按优先级择源"后需要这一步 |
| 8 | `MixedSync`：整行单跨度的行按逐行画，单词行随同文字种类多数 | 渲染输入归一化 | S | |
| 9 | `LetterSynthesizer` 的"无空格文字不合并成词"规则、"平稳演唱"合并条件（间隔 ≤100ms、速度比 ≤3） | Swift，长音判定 | S | 防止中文粘连片段误触发长音 |
| 10 | `LineWrapper`（粘连组整体换行、禁则表、防孤字） | Metal 渲染器排版 | S–M | |
| 11 | Kawarp AGSL → MSL（MIT 原版可直接移植） | Metal 背景 | M | 128² F16 纹理、300×150 小画布放大、逐帧抖动、半余弦交叉淡化；可作为 AMBackdrop 之外的风格 |
| 12 | `SpotifyTrackMatcher`（Dice 二元组、55/30/15、门槛 82/0.78/0.55/8s、领先 4 分、同录音判定） | 仅当需要 Spotify ID 时 | S | `CLAUDE.md` 称这些启发式"已定型" |
| 13 | `LyricClock` 选票与暂停去偏 | — | — | macOS 上播放器多为本机，参考价值低；Spotify 恢复播放后上报偏早的现象可留意 |

---

## 7. 关键代码索引

前缀 `https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/`

**渲染**

- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/animation/BloomMotion.kt:20` Bloom 全部常数与纯函数 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/animation/BloomMotion.kt#L20)
- `BloomMotion.kt:79` 整行软边 `sweepEdges` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/animation/BloomMotion.kt#L79)
- `BloomMotion.kt:170` 抬升 `lift` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/animation/BloomMotion.kt#L170)
- `BloomMotion.kt:236` 长音 `flame` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/animation/BloomMotion.kt#L236)
- `BloomMotion.kt:313` 间奏点 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/animation/BloomMotion.kt#L313)
- `BloomMotion.kt:365` 定时滚动 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/animation/BloomMotion.kt#L365)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/animation/LyricsAnimator.kt:58` Spring 样条与弹簧 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/animation/LyricsAnimator.kt#L58)
- `LyricsAnimator.kt:682` 景深模糊 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/animation/LyricsAnimator.kt#L682)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/animation/SpringSimulation.kt:19` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/animation/SpringSimulation.kt#L19)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/RenderConfig.kt:62` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/RenderConfig.kt#L62)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/PlaybackClock.kt:23` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/PlaybackClock.kt#L23)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LyricsRenderer.kt:40` 填色 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LyricsRenderer.kt#L40)
- `LyricsRenderer.kt:153` 辉光单独一遍 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LyricsRenderer.kt#L153)
- `LyricsRenderer.kt:217` 模糊即阴影 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LyricsRenderer.kt#L217)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LyricsView.kt:352` 帧循环 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LyricsView.kt#L352)
- `LyricsView.kt:641` 边缘遮罩 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LyricsView.kt#L641)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/RippleScroll.kt:31` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/RippleScroll.kt#L31)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/ScrollManager.kt:306` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/ScrollManager.kt#L306)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LineWrapper.kt:30` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LineWrapper.kt#L30)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LyricsLayoutMetrics.kt:19` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/LyricsLayoutMetrics.kt#L19)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/parser/LetterSynthesizer.kt:115` 无空格文字 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/parser/LetterSynthesizer.kt#L115)
- `LetterSynthesizer.kt:175` 长音判定 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/parser/LetterSynthesizer.kt#L175)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/kawarp/KawarpBackground.kt:56` AGSL 着色器 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/kawarp/KawarpBackground.kt#L56)
- `KawarpBackground.kt:406` 300×150 小画布 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/kawarp/KawarpBackground.kt#L406)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/kawarp/KawarpBlurCore.kt:15` Kawase 模糊 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/kawarp/KawarpBlurCore.kt#L15)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/kawarp/KawarpEngine.kt:24` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/kawarp/KawarpEngine.kt#L24)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/DynamicBackgroundRenderer.kt:12` 旋转圆 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/spicy/canvas/DynamicBackgroundRenderer.kt#L12)
- `app/src/main/java/com/tx24/spicyplayer/ui/settings/RendererStyle.kt:14` AM 风格并入 Bloom — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/ui/settings/RendererStyle.kt#L14)

**会话、时钟、匹配**

- `app/src/main/java/com/tx24/spicyplayer/playback/NowPlayingSession.kt:37` 选会话 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/playback/NowPlayingSession.kt#L37)
- `NowPlayingSession.kt:59` 歌词键 / `:68` 查询请求 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/playback/NowPlayingSession.kt#L59)
- `core/src/main/kotlin/com/tx24/spicyplayer/playback/LyricClock.kt:33` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/playback/LyricClock.kt#L33)
- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/TrackNameCleaner.kt:29` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/TrackNameCleaner.kt#L29)
- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/spotify/SpotifyTrackMatcher.kt:55` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/spotify/SpotifyTrackMatcher.kt#L55)
- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/spotify/SpotifyTrackResolver.kt:57` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/spotify/SpotifyTrackResolver.kt#L57)
- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/providers/CatalogueNames.kt:41` 标题/歌手/读音匹配 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/providers/CatalogueNames.kt#L41)
- `CatalogueNames.kt:93` 本土名字 `NativeNames` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/providers/CatalogueNames.kt#L93)

**来源与选择**

- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/RemoteLyricsSource.kt:102` 抓取与选择 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/RemoteLyricsSource.kt#L102)
- `RemoteLyricsSource.kt:250` 停止条件 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/RemoteLyricsSource.kt#L250)
- `RemoteLyricsSource.kt:372` 取回后清洗、本土名重试 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/RemoteLyricsSource.kt#L372)
- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/LyricsOrigins.kt:74` 默认来源顺序 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/LyricsOrigins.kt#L74)
- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/RemoteLyricsProvider.kt:165` 实测质量 / `:200` 假时间戳 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/RemoteLyricsProvider.kt#L165)
- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/LyricsSource.kt:121` LRCLIB 单薄记录与搜索兜底 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/LyricsSource.kt#L121)
- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/providers/NetEaseLyricsProvider.kt:66` 网易云过滤 / `:135` YRC→TTML — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/providers/NetEaseLyricsProvider.kt#L66)
- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/providers/SpicyLyricsProvider.kt:265` Spicy JSON→TTML — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/providers/SpicyLyricsProvider.kt#L265)

**Blend 与清理**

- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/LyricsBlends.kt:35` blend 定义与构建 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/LyricsBlends.kt#L35)
- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt:44` 阈值常数 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L44)
- `LyricsBlender.kt:113` 行配对 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L113)
- `LyricsBlender.kt:178` 字符流重切 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L178)
- `LyricsBlender.kt:214` 重复段消歧 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L214)
- `LyricsBlender.kt:263` 漂移度量 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L263)
- `LyricsBlender.kt:390` 行起点投票 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L390)
- `LyricsBlender.kt:656` 主流程 `blend` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L656)
- `LyricsBlender.kt:916` 退位与重写措辞 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsBlender.kt#L916)
- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendText.kt:31` 文本键 / `:94` `relay` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendText.kt#L94)
- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/SequenceMatcher.kt:12` difflib 移植 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/SequenceMatcher.kt#L12)
- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendDocument.kt:150` 输出 TTML — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendDocument.kt#L150)
- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendDonors.kt:55` 计时来源整形 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/BlendDonors.kt#L55)
- `core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsFurniture.kt:201` 译文行检测 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/network/data/blend/LyricsFurniture.kt#L201)
- `core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/romanization/HumanRomanization.kt:78` 单调 DP 对齐 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/romanization/HumanRomanization.kt#L78)

**解析、模型、缓存**

- `core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt:30` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/parser/TtmlLyricsParser.kt#L30)
- `core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/models/Line.kt:8` / `Word.kt:6` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/models/Line.kt#L8)
- `core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/models/LyricsTimelineBuilder.kt:21` 间奏插入 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/spicy/models/LyricsTimelineBuilder.kt#L21)
- `core/src/main/kotlin/com/tx24/spicyplayer/lyrics/MixedSync.kt:14` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/MixedSync.kt#L14)
- `core/src/main/kotlin/com/tx24/spicyplayer/lyrics/BackgroundVocals.kt:14` — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/core/src/main/kotlin/com/tx24/spicyplayer/lyrics/BackgroundVocals.kt#L14)
- `app/src/main/java/com/tx24/spicyplayer/lyrics/NextLyricsBackend.kt:141` 磁盘缓存 / `:356` 缓存版本 — [link](https://github.com/TheX24/Spicy-Player/blob/f005aaa33a51d1fedfab8af15fce9f929dc41407/app/src/main/java/com/tx24/spicyplayer/lyrics/NextLyricsBackend.kt#L141)

---

## 8. 未能确定

- mild-lyrics 上游是否真的没有许可证（只看到本仓库标注 "N/A"）[未]。
- Kawarp 移植基于 1.2.0/1.2.2，与 spicy-lyrics 用的 1.3.1 是否有差异 [未]。
- blend 在真实歌曲上的命中率与错误率（仓库有测试，但没有运行）[未]；blend 默认关闭，作者对其可靠性的判断不明 [未]。
- 繁体本土名对中文目录的实际影响（网易云/QQ 的搜索接口本身可能容忍繁体，但结果过滤不做简繁归一）[推]。
- `key()` 丢弃增补平面汉字的实际影响 [推]。
- README 的功耗与卡顿数字未核实 [未]。
- 实际观感（未运行）[未]。
