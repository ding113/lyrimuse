# 6xingyv/accompanist-lyrics-ui（含 accompanist-lyrics-core）调研笔记

> **依据**：两个仓库的浅克隆静态阅读，没有运行 gradle、样例或测试。文中常量都对照源码核对过。
>
> **标记**：「核」= 代码里直接读到；「推」= 由代码推算或依据框架默认值推断；「注」= 只见于注释或 README，代码未佐证。
>
> **路径缩写**（第 7 节给完整路径和 permalink）：
> - `UI/` = `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/`（lyrics-ui 仓库）
> - `SAMPLE/` = `sample/shared/src/commonMain/kotlin/com/mocharealm/accompanist/sample/`（lyrics-ui 仓库）
> - `CORE/` = `src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/`（lyrics-core 仓库）
>
> **对照基准**：`00-baseline.md` §2 里 Lyrimuse 对着 Apple Music 拟合的参数。

---

## 1. 基本信息

| 项 | accompanist-lyrics-ui | accompanist-lyrics-core |
|---|---|---|
| URL | https://github.com/6xingyv/accompanist-lyrics-ui | https://github.com/6xingyv/accompanist-lyrics-core |
| 完整 SHA | `ebe07cf792b942bb7fcc57d933e5d6ae64ae451e` | `84f343b21da27f323cf7bafd2841af37ab8cbe50` |
| 最近提交 | 2026-11-16 12:35 +0800（"fix: keep UI tests out of common main"） | 2026-11-16 12:28 +0800（"build: prepare lyrics-core 0.5.1 release"） |
| 许可证 | Apache-2.0（`LICENSE`）；两个仓库都**没有** `NOTICE` 文件（核） | Apache-2.0 |
| 技术栈 | Kotlin 2.4.10，Compose Multiplatform 1.12.0；目标 Android（minSdk 21）、JVM 桌面、iosArm64（ICU cinterop）；JVM 端依赖 icu4j 78.3 | Kotlin Multiplatform：JVM、JS(IR)、wasmJs、iOS；仅依赖 kotlinx-serialization-json |
| 规模 | 库代码（`src/src/*Main`）8,161 行；库测试 5,955 行；样例（Android/桌面/iOS 共享层）9,244 行 | 主代码 2,572 行，测试约 1.6k 行 |
| 定位 | Maven 坐标 `com.mocharealm.accompanist:lyrics-ui`，"Compose Multiplatform 歌词显示库"，主打对唱、伴唱行、高性能 | `lyrics-core`：解析、数据模型、导出 |

**对 GPL-3.0 移植的含义**

- Apache-2.0 可以单向并入 GPL-3.0 项目（FSF 认定 Apache-2.0 与 GPLv3 兼容，与 GPLv2 不兼容）。并入后整体按 GPL-3.0 发布。
- 义务：保留原版权声明和 Apache-2.0 许可证文本；在改过的文件里注明改动（§4b）；如果对方有 NOTICE 要随附（两仓库都没有）。Apache-2.0 自带专利授权，起诉专利侵权会令授权终止。
- 只借鉴算法和常量、在 Swift 里重写，风险最低；逐行翻译 Kotlin 代码属于演绎作品，按上面的义务处理即可。
- **不要拷贝**样例里的 `sample/shared/src/commonMain/composeResources/font/sf_pro.ttf`：这是 Apple 的字体，不在 Apache-2.0 授权范围内（推）。macOS 上直接用系统 SF 字体。

---

## 2. 渲染管线（lyrics-ui）

### 2.1 架构

整条管线分成两段：**准备**（一次性、在后台线程）和**绘制**（每帧、只读）。

```
KaraokeLyricsView
├─ rememberLyricsScene            （Dispatchers.Default 上准备整首歌）
│  ├─ prepareLyrics → PreparedLyrics      排版、分组、折行、几何、扫掠数组
│  ├─ LyricsPlaybackTimeline              事件边界索引（聚焦行、动画窗口、伴唱可见窗）
│  └─ LyricsRenderResources               文字图集（按行懒光栅化、LRU）
├─ LyricsLazyColumn（自研 LazyLayout）     逐行弹簧链 graphicsLayer.translationY
│  └─ LyricsLineItem                      行级 alpha / scale / RenderEffect 模糊
│     └─ PreparedLineText                 伴唱（before/after）、正文 band、注音 band、译文
│        └─ BandText.drawWithCache → drawPreparedRow   每帧只贴图集里的位图
└─ 整个列表包在一个 Offscreen + BlendMode.Plus 的 graphicsLayer 里，再叠边缘渐隐
```

- **绘制 API**（核）：Compose `DrawScope`。字形先用 `TextMeasurer.measure` 排一次，光栅化进图集页（`ImageBitmap`）；播放时用 `drawImageRect` 从图集贴出，不再排版。`drawText(TextLayoutResult)` 只用于光栅化和没有缓存时的兜底。
- **着色器**（核）：没有 AGSL、RuntimeShader 或 SkSL。用到的只有：
  - 线性渐变 `Brush.horizontalGradient` 加 `BlendMode.DstIn`，做逐字遮罩；
  - `BlurEffect`（RenderEffect），做行模糊、辉光和显隐模糊；
  - `BlendMode.Plus`，做整体加色合成。
- **准备与重排的触发**（核，`UI/internal/scene/RememberLyricsScene.kt:27`）：歌词、profile、字体样式、宽度、密度、方向任一变化时整首重排。字体异步加载完成（`hasStaleFonts`）时也会重排。换颜色只重做图集，不重排。

### 2.2 帧循环与时钟

- **时钟由宿主提供**（核）：`currentPosition: () -> Int` 必须读一个 Compose state。样例的做法（`SAMPLE/ui/playback/PlaybackClock.kt:22-84`）：
  - 每帧 `withFrameNanos` 外推一次，公式 `position + (now − sampledAt) × speed`，夹在 [0, 曲长]；
  - `PlaybackPositionCursor` 让时钟**单调不倒退**。只有 `discontinuity` 序号变化，或者检测到循环播放（上一值在曲尾 `min(1000ms, 曲长/4)` 内、新值在曲首同样窗口内）时才允许回跳。
  - 桌面样例的 Windows Apple Music 时钟另外对 8 个样本取平均，偏差 ≥1500ms 视为跳变（`sample/desktop-app/.../DesktopPlaybackClock.kt:48-76`）。
- **时间线推进**（核，`UI/internal/playback/LyricsPlaybackTimeline.kt`）：
  - 准备时把所有事件时刻排成有序数组。事件包括：行起止、各行动画窗口起止、伴唱可见窗起止、间奏起止。
  - 每帧 `update(time)` 用 `BoundaryCursor` 推进：顺序播放时线性走，倒退或跳变 >1000ms 时二分查找（`:11-33`）。
  - 只在跨过边界时改聚焦行（`FocusState`）和"哪些行正在动画"。正在动画的行每帧写一次时间。
- **重绘范围**（核）：每行的绘制只在 `isAnimating` 时读实时时钟，否则读静态哨兵值：未开始为 `Int.MIN_VALUE`，已结束为 `Int.MAX_VALUE`（`UI/internal/rendering/PreparedLineText.kt:415-424`，`LyricsPlaybackTimeline.kt:254-259`）。静止的行不随时钟失效。
- **换行滚动的物理**：只在链条活跃时用 `withFrameNanos` 推进（`UI/internal/layout/LyricsLazyColumn.kt:123-131`）。
- **与 Lyrimuse 的根本差别**：这里是每帧主线程（Compose 帧时钟）驱动并绘制；Lyrimuse 不做逐帧绘制，而是一次装好 Core Animation 动画。

### 2.3 排版与分词：书写系统 profile

**profile 的作用**（核，`UI/profile/LyricsProfile.kt:22-81`）：按书写系统决定三件事——怎么分组、拆成哪些可独立运动的"绘制单元"、开哪些效果。顺序是首个匹配者胜（`:354-367`）：

```
Arabic, Hebrew, Indic, SoutheastAsian, Tibetan, HangulJamo, Cyrillic, Greek, Cjk, Latin, Fallback
```

按码点一次性分派，不逐字符重复匹配（`UI/internal/text/BuiltinProfileDispatch.kt:9-73`）。

| profile | 分组（不可拆的折行单位） | 绘制单元 | 计时 | 效果门限 |
|---|---|---|---|---|
| Latin（`UI/profile/LatinProfile.kt`） | 以空白结尾切成词 | **逐字符**，从整词共享的排版结果里切片 | 音节时长按字符数均分（`:55-65`）；抬升时钟绑定所属音节 | 非伴唱、计时单元数 >1、词时长 ≥1000ms、且**平均每个计时单元 >200ms** 时，同时开放大和辉光（`:21-31`） |
| CJK（`UI/profile/CjkProfile.kt`） | 平台**词典分词**（JVM 用 ICU `BreakIterator.getWordInstance`，按 `languageTag` 分段，`:158-183`）合成词组；组合符、空白、标点并入前一个字素（`:118-128`） | **逐字素** | 源音节时长按字素数均分（`:141-148`） | 词组时长 ≥1000ms 时开**整组共用一个时钟**的辉光（`glowAsGroup`）；**不放大**（`:10-17`） |
| Arabic / Hebrew / Indic / 东南亚 / 藏文 / 谚文字母 / 西里尔 / 希腊 / Fallback | `WordLevelLyricsProfile`：不在源音节内部切分；相邻且无分隔的音节放在一起排版，保留连写形 | 逐**源音节** | 源音节时间 | 只抬升 |

**共享排版切片**（核，`UI/profile/LyricsProfile.kt:255-276`）

- 整组只排一次版。每个单元记 `[left, right]`，绘制时 `clipRect` 后用 `drawText(topLeft = -left)` 画出。这样各单元可以独立平移、缩放，又不丢连字、字距和阿拉伯文连写。
- 首尾单元的裁剪框外扩一个字高，避免切掉伸出的笔画。

**无墨裁切保护**（核，`UI/internal/text/ShapedUnitBoundaries.kt:25-159`）

- 拟切点必须满足两个条件：落在字素边界上；在离屏光栅里，切点所在像素列 ±1px 内没有墨迹。光栅宽度按 2048px 分块。
- 不满足时把相邻单元合并，宁可整块动，也不重新排版孤立字符。
- CJK 关掉"列干净"这一项，因为字格本来就各自独立（`CjkProfile.kt:47-50`）。

**均衡折行**（核，`UI/internal/text/LineBreakBoundaries.kt:25-71`，`BalancedTextWrapping.kt`）

- 断点候选取平台 UAX#14 合法断点（ICU / Android 的 LineBreaker），非法断点罚 `1e9`。
- 动态规划最小化 **Σ（行剩余宽度²）**，最后一行也计入，效果类似 CSS `text-wrap: balance`。
- 正文按"组"折行（`internal/preparation/LyricsPreparation.kt:706-774`）；译文和整行注音按字素折行后，插入显式 `\n`。
- 整行注音的断行会按译文各行的字数比例对齐（`:654-704`）。

**其他排版参数**（核）

| 参数 | 取值 | 位置 |
|---|---|---|
| 文本模式 | `TextMotion.Animated`（亚像素定位，适合做变换动画） | `LyricsPreparation.kt:177-187` |
| 列宽 | 视图宽 − 32dp（左右各 16dp 内边距） | `KaraokeLyricsView.kt:120` |
| 折行后行距 | 只有带注音的行之后加 8dp（`wrappedRowSpacing`），否则 0 | `LyricsPreparation.kt:392,577` |
| 注音与正文间距 | 4dp | `LyricsPreparation.kt:417` |

### 2.4 逐效果实现与常量

#### 逐字填色（扫掠遮罩）

**实现**（核，`UI/internal/rendering/LyricsRowRenderer.kt:61-69,214-224`，`RowRenderState.kt`）

1. 每个折行后的 row 开一个 `saveLayer`，范围是 row 外扩 `max(32dp, 15% 行宽)`（`LyricsPreparation.kt:547`），把整行按全亮画进去。
2. 再用 `DstIn` 画一个矩形：横向线性渐变，从白 α1 过渡到白 α0.2，宽度 = `sweepFadeWidth`，中心在扫掠位置。
3. 渐变 shader 只建一次，每帧用画布平移移动它，不重建（`:216`）。

**参数**

- **软边宽** = 该行样式下字母 "M" 的宽度（`LyricsPreparation.kt:188-197`）。是绝对宽度，和词长无关。对比 Lyrimuse：每侧 8% 词宽。
- **扫掠中心**（`RowRenderState.kt:19-52`）：
  - row 内所有计时单元的 `[left, right]` 按开始时间排序；中心在当前单元内**线性**从 left 走到 right；
  - 首个单元从 `left − 半带宽` 起，末个单元到 `right + 半带宽` 止，保证软边完整进出；
  - RTL 镜像几何，不镜像时间。
- **未唱部分**：α0.2（`FocusedRowUnlitAlpha`，`RowPaints.kt:7`）；已唱部分 α1。
- **row 状态**：
  - 还没开始的 row 整行 α0.2，不开图层；
  - `sweepEnd` 之后不再开图层，整行 α1（`LyricsRowRenderer.kt:55-61`）。
- **只有逐行时间的行**（`SyncedLine`）：`animate=false`，没有遮罩，没有抬升，只吃行级聚焦效果。

#### 字符抬升

**曲线**（核，`LyricsRowRenderer.kt:96-99,127-135`）

- `lift = 4px × (1 − p)²`，`p = (t − 单元动画起点) / 700ms`。
- 未唱时单元**下沉 4px**，开唱后用二次缓出回到排版位置。推算：205ms 到一半，479ms 到九成。
- 4 是 DrawScope 里的**像素字面量**，没有乘密度。在 34sp、2.75x 屏上约 0.043em，在 1x 桌面上约 0.12em（推）。
- 抬升计时按源音节（拉丁文是 `bindSyllableAnimations`），CJK 按字素，复杂文字按源音节。

**其他**

- 唱过的行停在 0，未唱的行停在 +4px。
- 伴唱行**也抬升**：`effects.lift` 默认为 true，只关放大和辉光（`ProfileEffects.kt:6-12`）。
- 没有找到"减弱动态效果"开关（推：库里没有 reduced-motion 相关代码）。

#### 长音强调：放大与辉光

只在 Latin 满足门限时，或 CJK 只开辉光时生效。

**计时**（核，`UI/preparation/PreparedGroup.kt:47-50`，`LyricsPreparation.kt:462-467`）

- `animationDuration = 0.8 × 词时长`。
- 逐单元错开：第 i 个单元起点 = `词起点 + 0.2 × 词时长 × i/(n−1)`，各持续 0.8 × 词时长。也就是所有单元的起点分布在词的前 20% 里。
- 对比 Lyrimuse 步长：`词长 × min(12.5%, 50%/(n−1))`。

**放大（swell）**（核，`NewtonPolynomialInterpolationEasing.kt:48-52`，`LyricsRowRenderer.kt:136-137,159`）

- 公式：`scale = 1 + 0.4 × I × x(1−x)`。这是过 (0,0)、(0.5, 0.1·I)、(1,0) 三点的牛顿插值，即对称抛物线，峰值 `1 + 0.1·I` 出现在单元进度 50%。
- 强度 `I = clamp((词时长 − 200ms × 单元数) / 1000ms, 0, 1)`。
- 枢轴是**整词**底边中心（`LyricsPreparation.kt:443-444`）：每个字符按自己的进度、绕同一个词心缩放，形成一道横向的波。

**辉光**（核，`NewtonPolynomialInterpolationEasing.kt:54`，`PreparedTextRaster.kt:128-141`，`RowPaints.kt:11-19`）

- 强度 `s = clamp(4.762 × x(1−x), 0, 1)`。这是过 (0,0)、(0.7,1)、(1,0) 三点的二次式，实际峰值在 0.5 处约 1.19，夹到 1 后在 **x ∈ [0.3, 0.7] 保持满强度**（推，由公式算出）。名为 Bounce，但并不在 0.7 处达峰。
- 画法：把该单元的图集贴图录进一个 `GraphicsLayer`（Offscreen），每帧设置：
  - `renderEffect = BlurEffect(10px × s, Decal)`；
  - `alpha = 不透明度 × 0.4 × s`；
  - 画在字形之下。
- 半径和不透明度各预建 65 档，按 `s × 64` 取档，不分配对象。
- 没有缓存时退回 `Shadow(color × 0.4s, blurRadius = 10px × s)`。
- CJK 的 `glowAsGroup`：整组共用一个进度，时钟取组起点（`LyricsRowRenderer.kt:107-116`）。
- **没有额外上浮**（对比 Lyrimuse 的 `sin(πp) × 抬升幅度`）。

#### 换句滚动：主滚动加逐行弹簧链

**锚点与触发**（核）

- 聚焦行顶边固定在距视口顶 **64dp** 处（`LyricsAnchor.Fixed(64.dp)`，`KaraokeLyricsView.kt:94`），另有按比例的 `Fraction` 可选。
- 滚动目标是 `focus.firstIndex`。没有行在唱时，取下一句（`LyricsPlaybackTimeline.kt:187-188`）。所以上一句**一唱完就滚**，并且换行时间会提前计入各行"稳定后高度"的预测（`LyricsLazyListState.kt:240-260`）。

**主滚动（领头者）**（核）

- `tween(650ms, FastOutSlowInEasing)`，即 `cubic-bezier(0.4, 0, 0.2, 1)`（`KaraokeLyricsView.kt:102`）。
- 同一个滚动 actor 在新目标到来时**原地重定向**，保留位置、速度和帧时间戳（`LyricsLazyListState.kt:175-470`）。
- 重定向时套 `LyricsFollowRetargetSpec`：在原 tween 上叠一项三次修正 `v_corr × T × t(1−t)²`，让起始速度等于来车速度、终点斜率为 0，tween 重定向后仍然 C¹ 连续（`UI/internal/layout/LyricsFollowRetargetSpec.kt:48-63`）。

**弹簧链（聚焦行以下的行）**（核，`UI/composable/list/LyricsScrollChain.kt:9-15`，`UI/internal/layout/LyricsScrollChainState.kt`）

- 聚焦行和它上面的行精确跟随主滚动（`followScrollTo`，`:171-191`）。
- 下面的行不跟随，原地拖后，然后以弹簧追赶。目标 = `base + 上一行当前偏移 × coupling`，coupling = 0.65，偏移逐行传递，形成波（`:193-230`）。
- 刚度和阻尼随行距 d = i − focus 衰减（`:40-46`）：
  - `response = clamp(1 − 0.25d, 0.35, 1)`；
  - `k = 100 × response`；
  - `c = 12 × response^0.3`（质量 1）。
- 积分方式：半隐式欧拉，240Hz 子步，单帧 dt 上限 50ms；偏移限幅在 ±视口高；位移和速度都 <0.08 时归位（`:196-223`）。
- 偏移通过 `graphicsLayer { translationY }` 施加（`LyricsLazyColumn.kt:99`）。

各行距下的弹簧参数（推，由公式算出）：

| d（距聚焦行） | k | c | ω (rad/s) | ζ | 等效 response = 2π/ω |
|---|---|---|---|---|---|
| 0（聚焦及以上，残余偏移时） | 100 | 12.0 | 10.0 | 0.60 | 0.63s |
| 1 | 75 | 11.0 | 8.66 | 0.64 | 0.73s |
| 2 | 50 | 9.75 | 7.07 | 0.69 | 0.89s |
| ≥3 | 35 | 8.76 | 5.92 | 0.74 | 1.06s |

- 没有显式的逐行延迟。"越靠下越晚"完全来自耦合传递和刚度衰减。对比 Lyrimuse：每行独立弹簧（response 0.62、ζ 0.84）加 `距离/3em × 50ms` 的延迟。
- 视觉推断：ζ 0.6–0.74 会有轻微过冲；Lyrimuse 的 ζ 0.84 基本不过冲（推）。
- 间奏点出现或消失引起的高度变化，用 `applyContentShift` 一次性注入链条（`LyricsLazyColumn.kt:216-219`）。

#### 景深：模糊、透明度、缩放、边缘渐隐

**行级模糊**（核，`KaraokeLyricsView.kt:252-259`，`LyricsLineItem.kt:26-29,76-80`）

- 半径 = `距聚焦区的行数 × 3px`，上限 64px，用 `tween(300)` 过渡。
- 聚焦区可以是多行（重叠行、对唱），距离按聚焦区首尾计。
- RenderEffect 预建 65 档 `BlurEffect(i px, Clamp)`。
- 手动滚动时乘一个系数：滚动中 100ms 内降到 0，恢复用 300ms（`:225-230`）。

**透明度**（核）

- 行级 alpha：聚焦行 1，其余所有行一律 0.4（`LyricsLineItem.kt:39-61`），没有按距离分档。过渡用 `animateFloatAsState` 默认弹簧（推：Compose 默认 ζ=1、stiffness 1500）。
- 叠上 row 级的 0.2，**未唱到的非聚焦行实际 α = 0.4 × 0.2 = 0.08**，唱过的行是 0.4。也就是说唱过的行比未唱的行亮（核，由 `staticTime` 哨兵推出）。
- 方向与 Lyrimuse 相反：Lyrimuse 下方（未唱）0.56–0.34，高于上方（已唱）0.36–0.22。

**缩放**（核，`LyricsLineItem.kt:45-55,72`）

- 非聚焦行缩到 0.98。变焦点时用 `tween(600, LinearOutSlowIn)`，失焦时用 `tween(300, EaseInOut)`。
- 枢轴在左下角，右对齐行在右下角。

**边缘渐隐**（核，`UI/internal/effects/LyricsEdgeFade.kt`）

- 在整列表的 Offscreen 层里用 `DstIn` 画两条线性渐变。
- 顶部：从视口顶到 `锚点 − 16dp`（默认 48dp）。底部：视口高的 50%。

**整体加色合成**（核，`KaraokeLyricsView.kt:90,242-245`）

- 整个列表是 `CompositingStrategy.Offscreen` 加 `BlendMode.Plus` 的图层，叠在背景上做加色，相当于 CSS `plus-lighter`。
- 这正是 Apple Music 的合成方式。样例的标题、歌手和控制按钮也用 Plus。

#### 背景（只在样例里，库不含背景）

`SAMPLE/ui/composable/background/PreparedBackground.kt`、`FlowingLightBackground.kt`（核）：

**烘焙**：后台线程一次性做好。

1. 视口按长边缩到 ≤512px（`:19`）。
2. 封面经颜色矩阵处理：饱和度 ×1.8，明度 ×0.5（`:26-31`）。
3. 画四层：

   | 层 | 盒子 | 放大 | 中心 | σ |
   |---|---|---|---|---|
   | 0 | 全视口 | 2.5 | 居中 | 25dp |
   | 1 | ≤800dp | 2.5 | 左上，偏 −150dp | 80dp |
   | 2 | ≤800dp | 1.5 | 居中 | 100dp |
   | 3 | ≤800dp | 2 | 右下，偏 +150dp | 150dp |

4. 每层用三遍滑动和方框模糊近似高斯，带光晕边，避免视口边缘出现模糊断层（`:65-106`）。
5. 预乘 alpha 后按 source-over 叠成一张不透明位图。

**运行时**：整张位图拉伸铺满，**静止不动**，没有旋转或流动；名字里的 "Flowing" 没有对应代码。`luminance` 参数传进去了但没用（核）。

**换歌**：新图在黑底上、盖着旧图做 `tween(600)` 淡入（`FlowingLightBackground.kt:37-43`）。

#### 间奏点（呼吸点）

**触发**（核，`LyricsPlaybackTimeline.kt:108-111,194`）

- 相邻两句的空隙 >5000ms 时，点挂在下一句的列表项顶部。
- 首句开始 >5000ms 时显示前奏点。

**外观参数**（核，`UI/composable/lyrics/KaraokeBreathingDots.kt:18-27`）：3 个点，直径 16dp，间距 12dp，颜色白。

**相位**（核，`UI/internal/effects/PreparedBreathingDots.kt`，注释称移植自作者自己的 `feature-text-engine` Rust 渲染器）

| 阶段 | 时长 | 行为 |
|---|---|---|
| 进入 | 3000ms | smoothstep 放大到 0.8 |
| 呼吸 | 剩余时间 | `0.9 − 0.1·cos`，半周期约 1500ms，取奇数个 |
| 下探回升 | 3000ms | 缩放 0.8 ± 0.2·cos |
| 静止 | 200ms | — |
| 退出 | 200ms | smoothstep 收起 |

- 总时长不够时，各阶段按比例压缩。
- 各点 α 从 0.2 到 1 **依次点亮**，每点占 `(退出起点 − 进入终点)/3`。
- 占位高度在首尾各用 220ms smoothstep 展开和收起。

#### 对唱、伴唱、译文、注音

**对唱**（核）

- `KaraokeAlignment.End` 的行右对齐；RTL 文字会反转对齐。
- 只要全曲同时有左右两侧，所有行就按 **80% 列宽**折行，再各自贴左或贴右（`LyricsPreparation.kt:59-69`）。没有额外缩进。
- 只支持两侧（Start/End），没有第三声部或合唱居中。

**伴唱（背景人声）**（核，`UI/internal/rendering/PreparedLineText.kt:98-132,289-297`，`UI/preparation/PreparedLine.kt:39-51`）

- 嵌在主句的同一个列表项里：开始早于主句的放在主句上方（`before`），其余放在下方（`after`）。
- 字号 22sp（样例 20sp），主句 34sp，比例 0.65（样例 0.59）。图层 α0.6。抬升，不放大不辉光。
- 可见窗 = `[min(伴唱起, 主句起), max(伴唱止, 主句止)]`，窗外收起。
- 显隐用临界阻尼弹簧，stiffness 180（`LyricsRevealEffects.kt:5-6`）。推算 ω≈13.4 rad/s，约 0.29s 到九成、0.49s 到 99%。显隐时：
  - 高度从 0 展开；
  - 缩放 0.8→1；
  - α 在前 65% 进度内到 1；
  - 模糊从 8dp 降到 0（`LyricsReveal.kt:33-44,94-101`）。
- 枢轴：位于主句上方的伴唱从底边展开（`revealFromBottom`），下方的从顶边展开；贴左或贴右跟随所在侧。

**译文**（核，`PreparedLineText.kt:241-288`）

- 18sp 粗体（主句 34sp，约 0.53×），整段静态。
- 颜色为正文色 × **α0.2**，再乘行级 α（聚焦 1、其余 0.4）。
- 与正文间距 8dp，开关时随显隐弹簧展开；按对齐侧左对齐或右对齐，均衡折行。

**注音（罗马音、拼音、假名）**

- **逐词注音**：像 ruby 一样排在所属词的正下方，间距 4dp，18sp SemiBold。
  - 注音比词宽时，词宽撑开到注音宽，并按需补一个注音空格宽（`LyricsPreparation.kt:631-651`）。
  - 注音 band 也吃同一条扫掠遮罩，但不抬升、不辉光（`LyricsRowRenderer.kt:193-213`）。
- **双几何形变**（核，`UI/preparation/LineVariantBinding.kt`，`UI/internal/effects/LineVariantTransition.kt`）：只有"注音撑宽了词"的行才额外准备一份无注音的紧凑几何。开关注音时用同一条显隐弹簧过渡：
  - 留在原行的单元水平滑到新 x；
  - 换行的单元在两份几何里互补淡入淡出。
- **整行注音**：静态单独一段，颜色为全正文色。

#### 对齐

默认贴起始侧（左）；End 或 RTL 贴右（核）。**没有居中模式**。

#### 交互（核，`KaraokeLyricsView.kt:299-303`，`UI/internal/layout/LyricsAutoScroll.kt`）

- **点按**：调 `resumeAutoScroll(line.start, itemIndex)` 并回调 `onLineClicked`，样例里是跳转播放位置。点按目标最多等 1500ms（`LyricsLazyListState.kt:59`）。
- **长按**：回调 `onLinePressed`，样例里是分享。点按的涟漪裁成 8dp 连续圆角。
- **手动滚动**：拖动或滚轮立刻暂停自动跟随，同时去掉景深模糊；手离开且滚动停止 2500ms 后恢复（`:77-85`）。
- **外部跳转的识别**：时钟倒退 >1ms 或前跳 >600ms 视为外部跳转（`:86-100`）。由点按引起的跳转会被识别并消化，不重复触发滚动。

#### 性能手段（核）

| 手段 | 参数 | 位置 |
|---|---|---|
| 准备与绘制分离 | 整首歌的排版、分组、折行、扫掠数组都在 `Dispatchers.Default` 完成；列表项从不测量歌词文字 | `RememberLyricsScene.kt:27-53` |
| 文字图集 | shelf 装箱，页尺寸 ≤2048²；每个单元贴图四周留 32px（给辉光和模糊）；注音贴图留 2px | `PreparedTextRaster.kt:235-355,265,298-303` |
| 单元贴图跨行复用 | `DisplayUnitRasterCache` 按页的字节数做 LRU，上限 8MB | `:155-202` |
| 行图集缓存 | 最多 24 行或 16MB，按引用计数保留可见行，其余按 LRU 淘汰 | `LyricsRenderResources.kt:34-35,95-103` |
| GPU 预热 | 只预取 `[聚焦−1, 聚焦+6]` 行的页，每帧最多一页 `prepareToDraw()` | `LyricsTexturePrefetch.kt:33-43` |
| 零分配取值 | RenderEffect、Shadow 都预建 65 档数组，播放时只取下标 | `RowPaints.kt`，`LyricsLineItem.kt:26` |
| 静态快路径 | 不在动画窗口内的词组一次贴整组合并贴图（`combine`） | `LyricsRowRenderer.kt:81-106` |
| 分 band 绘制 | 每个 row 是独立的 draw scope，正在扫掠的 row 不会让同行邻居失效 | `PreparedLineText.kt:133-135` |
| 物理按需推进 | 只推进可见保留区内的行，链条静止即停 | `LyricsScrollChainState.kt:59-70,193-230` |
| 预组合与预测量 | 按滚动方向调度列表项（`LyricsItemPrefetch`） | `UI/internal/layout/LyricsItemPrefetch.kt` |
| Android Baseline Profile | 库 1,545 条规则；`benchmark/` 宏基准覆盖冷启动、冷加载 128 行、播放、滚动点按、开关注音 | `src/src/androidMain/generated/baselineProfiles/`，`benchmark/README.md` |
| 弹簧轨迹录制 | 二进制格式加 Python 解码脚本，用于调参和回归 | `UI/diagnostics/LyricsSpringTrace.kt`，`tools/decode_lyrics_spring_trace.py` |

### 2.5 默认参数速查（`KaraokeLyricsView` 与样例）

| 参数 | 库默认 | 样例 |
|---|---|---|
| 正文 | 34sp Bold | 34sp Bold，SF Pro |
| 伴唱 | 22sp Bold | 20sp Bold |
| 译文 | 18sp Bold | 18sp Bold |
| 注音 | 18sp SemiBold | 18sp SemiBold |
| 合成 | `BlendMode.Plus` | 同左 |
| 锚点 | `Fixed(64dp)` | 同左 |
| 渐隐 | 顶 `ToAnchor(16dp)`；底 `Fraction(0.5)` | 同左 |
| 模糊 | 每行 3px，上限 64px | 开 |
| 行距 | 列表项间 16dp | 同左 |
| 保活区 | 100dp | 同左 |
| 滚动 | tween 650ms FastOutSlowIn | 同左 |
| 恢复跟随 | 2500ms | 同左 |
| 弹簧链 | `LyricsScrollChain(100, 12, 0.65, 0.25, 0.35)` | 同左 |

---

## 3. 歌词解析与处理（lyrics-core 与样例）

### 3.1 支持格式与识别顺序

`AutoParser` 按以下顺序取第一个 `canParse` 为真的解析器（核，`CORE/parser/AutoParser.kt:16-35`）：

| 顺序 | 格式 | 识别条件 |
|---|---|---|
| 1 | TTML | 含 `http://www.w3.org/ns/ttml` |
| 2 | Lyricify Syllable（.lys） | `字母 (数字,数字)` |
| 3 | Enhanced LRC | 含 `[mm:ss.xx]` |
| 4 | 酷狗 KRC | 明文，同一行同时有 `[n,n]` 和 `<n,n,n>x` |
| 5 | 网易云 YRC | 明文正文，`[n,n](n,n,n)` |

- 普通 LRC 由 Enhanced LRC 解析器兼容处理。
- 加密的 KRC（文件头 `krc1`）只在桌面样例里解密：16 字节 XOR 密钥加 zlib 解压，之后再交给 core（核，`sample/desktop-app/.../LyricsDirectory.kt:83-101`）。
- **不支持** QRC、酷我 lrcx、咪咕 MRC、汽水，也没有任何联网歌词源。

### 3.2 内部数据模型（核）

```
SyncedLyrics(lines: List<ISyncedLine>, title, id, artists: List<Artist(type, name)>)
ISyncedLine { start, end, duration }                                  // 毫秒 Int
├─ SyncedLine(content, translation?, start, end, phonetic?, languageTag?)          // 逐行
└─ KaraokeLine (sealed)
   ├─ MainKaraokeLine(syllables, translation?, alignment, start, end, phonetic?,
   │                  accompanimentLines: List<AccompanimentKaraokeLine>?, languageTag?)
   └─ AccompanimentKaraokeLine(syllables, translation?, alignment, start, end, phonetic?, languageTag?)
KaraokeSyllable(content, start, end, phonetic?, languageTag?, phoneticSeparatorBefore = "")
KaraokeAlignment { Start, End, Unspecified }
Attributes(artist?, album?, title?, offset?, duration?)               // 只在 LRC 解析时用
```

**模型的限制**（核）

- 译文只有一个字符串，没有多语种。
- 注音只有一份（整行或逐音节）。
- 对唱只有左右两种取值，不保留 agent 标识。
- 背景人声挂在主句下面。
- 没有歌曲时长和专辑字段：`Attributes.album` 解析出来后被丢弃。

### 3.3 各格式的转换与时间轴修正（核）

**Enhanced LRC**（`CORE/parser/EnhancedLrcParser.kt`）

- **逐字写法**：同时支持 `<mm:ss.xx>` 和行内 `[mm:ss.xx]` 两种括号，按内容自动判定（`:216-242`）。
- **音节止点** = 下一音节的起点；最后一个时间戳只作行尾，不生成音节（`:244-255`）。
- **相对时间**：首音节时间早于行时间戳时，把音节时间当作相对偏移，加上行时间戳（`:165-173`）。
- **多时间戳行**：`[t1][t2]词` 展开成多行（`:169-202`）。
- **声部**：`v1:` 为 Start，`v2:` 为 End（`:157-163`）。
- **背景人声**：`[bg:…]` 生成伴唱行，并入前一主句（`:84-98`），剥掉外层括号。伴唱行继承上一主句的对齐侧（`:310-323`）。
- **译文配对**：后面某行的开始时间与本行相差 ≤**150ms** 且文本不同，就当作本行译文（`:257-308`，判定在 `:280`）。
- **逐行 `SyncedLine` 的止点** = 下一行起点；最后一行为 `Int.MAX_VALUE`（`:325-333`）。
- **元数据**：只认 `ar/ti/al/offset/length`。`[offset:]` 解析了，但**从不应用到时间轴**；`al` 也被丢弃。README 写着支持 offset，与代码不符（核）。

**KRC**（`CORE/parser/KugouKrcParser.kt`）

- 词起点 = 行首 + 相对偏移（`:168-176`）。这与 Lyrimuse 的 `krcToYRC` 一致，但没有夹到 ≥0。
- 行首时间不严格递增时，改成上一行 +3ms（`:67-71`）。
- 单独成词的冒号 `:` 或 `：` 并入前一音节。
- 对唱：行首或行尾出现冒号时，在 Start 和 End 间切换（`:182-203`）。
- `[language:]` 是 base64 编码的 JSON：type 1 为逐行译文，type 0 为逐音节读音；按行序号挂上，读音数和音节数不等时丢弃（`KugouKrcMetadataDecoder.kt:18-77`，`:121-132`）。

**YRC**（`CORE/parser/NeteaseYrcParser.kt`）

- 只解析 yrc 正文。tlyric、romalrc 需要调用方自己合并，core 不做。
- 跳过 `{` 开头的 JSON 署名行（`:38`）。
- 首音节早于行首时按相对时间处理（`:84-99`）。
- 行止点 = `max(行头声明的止点, 末音节止点)`。

**Lyricify Syllable**（`CORE/parser/LyricifySyllableParser.kt:56-72`）

- 行属性 `[n]`：0–5 是主唱，6–8 是背景人声；2、5、8 为右侧。
- 背景行剥外层括号，并入前一主句。

**TTML**（`CORE/parser/TTMLParser.kt`）

- **预处理**：兼容 AMLL 等工具把空格写在 `</span>` 前的情况（`:32-35`）。只解码 5 个 XML 实体，空白折叠。
- **音节**：`<span begin end>` 后面紧跟的 `#text` 兄弟节点（空格）并入该音节，行末音节去尾空白（`:355-411`）。
- **结构**：
  - 行按 `begin` 排序；
  - `x-bg` 生成伴唱行，剥外层括号；
  - `x-translation` 为行内译文，`x-roman` 为行内注音；
  - `xml:lang` 逐级继承。
- **头部译文**：`iTunesMetadata` 里的 `<translation><text for="Lx">`，按 `itunes:key` 挂。文本内嵌的 `x-bg` span 拆成**背景人声译文**（`:229-265`）。
- **头部注音**：`<transliteration>` 按 span 的时间重叠度挂到音节，span 数与音节数相等时按序号挂。挂不上就退成整行注音。注音**从不改动音节时间**（`:267-309`）。
- **对唱侧别**（`:430-477`）。注释（「注」）称这是逆向 Apple Music `MusicApplication` 的 `assembleProcessedLines` 得到的，并做了一处改动：
  - 首行 agent 编号为奇数（v1、v3…）起在左，偶数起在右；Apple 原版总是起在左；
  - person：同一人连续唱保持当前侧，换人就翻转；
  - group：恒在左，且不参与翻转；
  - 无 agent：保持当前侧。
  - **代码与注释不一致**（核）：注释说 `other` 恒在右，代码 `:464-465` 却把 `other` 和 `person` 放在同一分支处理，参与翻转。
- **时间格式**：`parseAsTime` 支持 `SS.fff`、`MM:SS.fff`、`HH:MM:SS.fff`，小数取前三位（`CORE/utils/TimeUtils.kt:47-66`）。带 `s` 后缀的 TTML 时值有问题（推，由代码推得，无测试覆盖）：`"12s"` 会解析成 0，`"1.5s"` 会解析成 1000。Apple 的 TTML 通常不带后缀。

**括号剥离**（`CORE/model/karaoke/mapper/KaraokeSyllableCollectionMapper.kt:66-77`）：做成对匹配检测，只剥掉包住整行的那一对，全角半角都认。`(ooh) yeah (ooh)` 不会被误剥，只改文本、不改时间。

### 3.4 注音补全（核，`CORE/utils/PhoneticProvider.kt`，`PhoneticEnrichment.kt`）

- `AutoParser(fallbackPhoneticProvider)` 只给缺注音的行补，不覆盖已有的。
- provider 收到三样东西：整句全文、按音节合并的语言提示区间（`languageTag`）、每个音节的投影区间。
  - 能逐音节对齐时，返回逐音节注音，附带分隔符元数据；
  - 对不齐时（`aligned=false`），退回整行注音。
- 样例另依赖 `lyrics-phonetics` 的普通话、粤语、日语数据包（`gradle/libs.versions.toml`），实现不在这两个仓库里。

### 3.5 导出（核，`CORE/exporter/`）

- **LRC 和 Enhanced LRC**：译文写成同时间戳的第二行；背景人声写成 `[bg:<…>]`。
- **TTML**：
  - 只有同时存在左右两侧时，才声明 `v1`、`v2` 两个 person agent；
  - 背景人声写成带自身 begin/end 的 `x-bg` span；
  - 译文写成行内 `x-translation`，`xml:lang` **写死为 `zh-CN`**（`TTMLExporter.kt:94,125`）；
  - 不导出注音（无 `x-roman`），不导出歌曲级元数据；
  - 逐字行的译文**没有做 XML 转义**（`:94`，核），含 `&` 或 `<` 时会生成非法 XML；
  - 顶层孤立的伴唱行被跳过（`:56-61`）。

### 3.6 来源、选择、合并、元数据匹配（只在样例里）

**来源**（核）：只有本地。

- Android 样例（`sample/android-app/.../MusicRepositoryImpl.kt`）：
  - 先找同目录同名文件，扩展名优先级 `ttml > lrc > elrc > lys > krc`（`SAMPLE/ui/playback/LocalLyricsMatch.kt:4-9`）；
  - 找不到再读内嵌标签：ID3 的 USLT、SYLT、TXXX、COMM，以及 MP4 和 Vorbis 标签（`:344-430`）。
- 单独的译文文件按"行起点毫秒完全相等"合并，没有容差（`:630-727`）。
- 字符集探测：先看 BOM，再依次严格尝试 UTF-8、GB18030、UTF-16LE、UTF-16BE、ISO-8859-1（`:733-771`）。

**桌面样例的目录匹配**（核，`sample/desktop-app/.../LyricsDirectory.kt:38-81`）

1. 文件名做 NFKC 归一、转小写、只留字母数字。
2. 依次尝试三种拼法：标题、`歌手 - 标题`、`标题 - 歌手`。
3. 打分：

   | 情况 | 分数 |
   |---|---|
   | 完全相等 | 100 |
   | 只多出曲序号前缀 | 90 |
   | 互相包含 | 长度比 × 90 |
   | 其他 | LCS 的 Dice 系数 `200·LCS/(len(a)+len(b))` |

4. 父目录名包含歌手名时 +20。总分 ≥65 才采纳。
5. **没有**繁简转换、时长校验或多源比较。

### 3.7 缓存与存储

- 没有歌词缓存或持久化格式（核）。每次都重新读文件、重新解析；解析结果只活在内存的 `SyncedLyrics` 里。
- 渲染侧的缓存都是内存里的图集和行几何，见 2.4 性能手段。

---

## 4. 与 Apple Music 原生的接近程度

### 4.1 证据

| 方面 | 接近 AM 的证据 | 偏离 AM 的证据 |
|---|---|---|
| 合成方式 | 整体 `BlendMode.Plus` 加色（核），与 AM 的 plus-lighter 一致 | — |
| 逐字填色 | 软边遮罩扫掠，未唱部分 20% 亮度 | 软边固定为 1 个 "M" 宽，不随词长缩放；拉丁文按字符数均分时间，而非按宽度 |
| 字符抬升 | 逐音节或逐字素上移 | 4px 像素常量，不乘密度；用 700ms 二次缓出，不用弹簧 |
| 长音强调 | 放大和辉光都有，逐字形错开，绕整词心缩放 | 峰值出现时刻、曲线形状和门限都是自定的；没有额外上浮 |
| 换句滚动 | 下方各行滞后的波浪 | 用耦合弹簧链，不用延迟；ζ 偏低会过冲；领头行用 tween |
| 景深 | 有模糊梯度 | 透明度不分档，已唱的行比未唱的亮 |
| 锚点 | — | 固定在顶部 64dp，Lyrimuse 拟合的 AM 值是 37% |
| 背景人声 | 只在演唱期间展开，带缩放和模糊显隐 | 参数自定 |
| 对唱侧别 | 注释称逆向了 AM 的 `assembleProcessedLines`（「注」，未能核实） | — |
| 背景 | — | 只有样例提供，而且是静态四层模糊图，与 AM 的转动色块差距最大 |
| 调参来源 | — | 没有找到任何对着 AM 录屏拟合的痕迹；常量注释引用的是作者自己的 `feature-text-engine` |

### 4.2 与基准参数逐项对照

| 基准项（Lyrimuse §2，对 AM 拟合） | AM 基准值 | Accompanist | 异同 |
|---|---|---|---|
| 抬升曲线 | 弹簧 ω=3.65、ζ=0.9，按 1.4s 归一（0.44s 到一半，0.93s 到九成） | `4px × (1−p)²`，700ms（0.21s 到一半，0.48s 到九成） | 快约 2 倍；不是弹簧 |
| 抬升幅度 | 0.06em | 4px（约 0.04em @2.75x，0.12em @1x） | 量纲不同，随设备密度漂移 |
| 长音触发 | 非 CJK，≥1000ms，2–7 个字母 | 拉丁文 ≥1000ms 且平均每字 >200ms；CJK ≥1000ms 只开辉光 | 没有字母上限；CJK 也有辉光 |
| 放大峰值 | `min(7%, 2% + 1.1% × 秒)`；前 55% 上升，70% 后回落 | `10% × clamp((d − 200ms·n)/1s)`，在 50% 处达峰的对称抛物线 | 峰值可达 10%，比 AM 的 7% 上限更夸张 |
| 辉光 | `0.55 × smoothstep`，80% 处最亮，最后 15% 淡出 | 模糊副本 α ≤0.4、半径 ≤10px，30%–70% 区间满强度 | 更早亮、更早灭 |
| 逐字形错开 | 步长 `词长 × min(12.5%, 50%/(n−1))` | 起点均布在前 20% 词长内，每个单元持续 80% | 错开幅度更小 |
| 额外上浮 | `sin(πp) × 抬升幅度` | 无 | 缺失 |
| 逐行错开 | 每行弹簧 response 0.62、ζ 0.84；延迟 `距离/3em × 50ms`，≤400ms | 耦合 0.65 的弹簧链；k 从 100 降到 35，ζ 0.60–0.74；领头行 tween 650ms | 机制不同；只有 d=0 一档的 response（0.63s）与 AM 接近 |
| 景深透明度 | 下方 0.56/0.54/0.44/0.34，上方 0.36/0.31/0.26/0.22 | 统一 0.4；未唱行实际 0.08 | 不分档，上下方向相反 |
| 景深模糊 | `字号 × (0.023 或 0.036 + 0.019·abs(d))` | `3px × d` | 量级相近，但不随字号变 |
| 背景 | 128² 封面，3 份转动副本，先合成再模糊，颜色矩阵加 LUT | 样例：≤512px 四层方框模糊，静止 | 差距大 |

### 4.3 评分：**3 / 5**

- **加分**：AM 歌词页的效果清单几乎都覆盖到了，而且是原生实现，不依赖 DOM：加色合成、软边扫掠、逐字抬升、长音放大加辉光加逐字形错开、波浪滚动、模糊景深、伴唱显隐、对唱侧别、呼吸点。
- **减分**：
  - 几乎所有曲线和常量都是自定的，没有对 AM 录屏拟合的证据；
  - 抬升用像素常量，不乘密度；
  - 透明度层级与 AM 观感不符；
  - 锚点在顶部；
  - 背景静止。
- 作为 AM 的**参数基准**价值低；作为**原生渲染架构**的参照价值高。

---

## 5. 与 Lyrimuse 现有管线的对比

### 5.1 渲染：逐效果

| 效果 | Lyrimuse 歌词窗口（`LyricsLayerList`） | Lyrimuse 悬浮窗 | Accompanist |
|---|---|---|---|
| 驱动 | 状态变化时一次装好 Core Animation 动画，主线程不逐帧参与 | 同左 | 每帧主线程读时钟并绘制；物理按帧积分 |
| 逐字填色 | 每个 token 一条 `CAGradientLayer`，软边为 8% 词宽，线性；未唱 α0.62 | 整行硬边，两张位图互补裁剪 | 每个 row 一个 `DstIn` 渐变遮罩；软边为 1 个 "M" 宽，按计时单元线性推进；未唱 α0.2 |
| 字符抬升 | token 级加法型 `position.y` 关键帧，弹簧 3.65/0.9，0.06em | 无 | 单元级平移，`4px × (1−p)²`，700ms |
| 长音强调 | 非 CJK、2–7 字母；放大、辉光（vImage 预模糊遮罩）、额外上浮，逐字形错开 | 无 | 拉丁文放大加辉光（RenderEffect 实时模糊副本），CJK 整组辉光；无额外上浮 |
| 换句滚动 | 先一次落位，再给每行加 `CASpringAnimation` 逐行垫回；延迟错开 | 默认关闭的两格上浮 | 领头 tween 加下方弹簧链，连续重定向 |
| 景深 | 透明度分档表加私有 `CAFilter` 模糊；悬停的行清晰 | 无 | 统一 α0.4 加 3px/行模糊；非聚焦行缩到 0.98；手动滚动时去模糊 |
| 背景 | AMBackdrop：三份转动副本，0.5s 交叉淡入 | 材质或纯色卡片 | 库不含；样例为静态模糊图，600ms 淡入 |
| 合成 | 普通 source-over | 普通 source-over | `BlendMode.Plus` 加色 |
| 间奏 | 间隙 ≥6s，三点逐颗点亮并同步呼吸 | — | 间隙 >5s，另有前奏点；三点依次点亮，分进入、呼吸、下探、退出几个阶段 |
| 对唱 | 按 `side` 留白 `min(15% 列宽, 4 × 字号)` | 左右内缩 | 左右贴边，两侧都有时按 80% 列宽折行 |
| 背景人声 | 0.61×，α0.6，不抬升 | 不渲染 | 0.65×，α0.6，抬升；只在演唱窗口内弹簧展开 |
| 译文 | 静态，吃景深 | ×0.75 色，0.7× 字号 | 静态 0.53×，α0.2；带显隐弹簧，均衡折行 |
| 注音 | 整行静态；逐词注音为带填色的 element | ×0.6 色 | ruby 式逐词注音，吃扫掠遮罩；开关时两份几何逐单元形变 |
| 折行 | — | `WrapLayoutMath` | 合法断点上 Σslack² 最小的均衡折行 |
| 对齐 | 左 | 居中或左（规划改居中） | 左；End 或 RTL 贴右；无居中 |
| 交互 | 悬停高亮；手动滚动不暂停跟随 | 拖拽 | 点按跳转、长按回调；手动滚动暂停跟随，2.5s 后恢复 |
| 复杂文字 | — | — | Arabic、Hebrew、Indic 等按整音节动，保留连写；RTL 镜像扫掠 |

### 5.2 处理：逐步骤

| 步骤 | Lyrimuse | Accompanist core 与样例 |
|---|---|---|
| 来源 | 16 个在线源并发，带熔断、限流、补查轮 | 只读本地文件和内嵌标签 |
| 格式 | YRC、QRC（解密）、KRC（解密）、lrcx、MRC、TTML、汽水、增强 LRC | TTML、lys、增强 LRC、KRC（明文；样例能解 krc1）、YRC 正文；无 QRC |
| 交换格式 | 缓存统一为 LRC 加 YRC 语法 | 内存里的对象模型，不持久化 |
| 文本卫生 | BOM、控制字符、HTML 实体、cp1252 乱码修复、多编码转码 | 只解码 5 个 XML 实体并折叠空白；样例另做 BOM 和编码探测 |
| 逐字时间修正 | 3 条 250ms 夹紧或退化规则；残片丢弃；LRC 与 YRC 时间轴重挂 | 相对时间检测；音节止点取下一音节起点；KRC 行首单调化（+3ms）；无退化，无残片检测 |
| 译文配对 | 先按内容键查，再走兜底，最后 700ms 最近邻 | LRC 用 ±150ms 的后续行；KRC 按行序号；TTML 按 key；样例按起点完全相等 |
| 背景人声 | 把括号和声拆成背景轨（要求两边文本对得上） | 只认显式标记（`[bg:]`、`x-bg`、lys 6–8），并剥外层括号 |
| 罗马音 | 源覆盖率低于 80% 时本地现算 | provider 接口：语言提示加逐音节投影，对不齐时退整行 |
| 对唱 | `v1：` 前缀和 `LyricDuet` | TTML agent 侧别算法（person 翻转、group 恒左）；LRC 的 `v1:`/`v2:`；KRC 的 `：` 标记 |
| 偏移 | 包含 `[offset:]` | 解析了但不应用 |
| 选择与合并 | 打分、硬拒、批级后处理 | 无；样例只按扩展名优先级取一份 |
| 元数据匹配 | 别名、三角校验、繁转简搜索词 | 只有桌面样例的文件名模糊匹配（NFKC 加 LCS）；无繁简转换 |

---

## 6. 可移植性

| # | 内容 | 用途 | 工作量 | 价值与说明 |
|---|---|---|---|---|
| R1 | **准备与绘制分离**加**事件边界时间线**：整首歌一次排版成几何和扫掠数组；有序边界加游标；row 只在动画窗口内读实时时钟 | 统一渲染管线的骨架（Metal 每帧重绘也适用） | M（3–4 天） | 高。Metal 渲染器每帧都画，必须有这种零排版的帧路径；与现有 `nextChangeMs` 思路相容 |
| R2 | **共享排版切片**加**无墨裁切检查**：整组 `CTLine` 排一次，单元记 [left, right]；拟切点 ±1px 内有墨就合并 | 逐字形抬升和放大，无需逐字重排 | S（1–2 天） | 高。Lyrimuse 已在用 `CTRunDraw` 逐 glyph 画，可以补上墨迹检测和"不安全就合并"的规则 |
| R3 | **单 row 扫掠遮罩**：软边宽取 "M" 宽，首尾外延半带，RTL 镜像 | Metal 片元着色器（一个 uniform 存中心 x） | S（0.5–1 天） | 中。比逐 token 渐变层便宜；软边宽是否改成 em 比例，按 AM 录屏再定 |
| R4 | **弹簧链换行**：`k = 100r`，`c = 12·r^0.3`，`r = clamp(1 − 0.25d, 0.35, 1)`，耦合 0.65；240Hz 半隐式欧拉，偏移限幅为视口高；配合 tween 重定向的三次速度修正 | 窗口滚动的另一种做法 | M（2–3 天） | 中。最大优点是连续换句时速度连续、能原地重定向（CA 加法动画只能叠加）。参数需重新对 AM 拟合：基准是 response 0.62、ζ 0.84 加延迟 |
| R5 | **文字图集**：2048² shelf 装箱，每个单元贴图留 32px，字节 LRU（8MB 单元、16MB 或 24 行），只预取 `[−1, +6]` 行，每帧最多上传 1 页 | Metal 纹理管理 | M（3–5 天） | 高。Metal 文字渲染绕不开；这些数字可以直接作起始值 |
| R6 | **均衡折行**：合法断点（`CFStringTokenizer` 或 ICU `ubrk`），最小化 Σslack²，非法断点罚 1e9 | 悬浮窗（规划为居中）和窗口 | S（1 天） | 高。居中排版时上下两行长度均衡，观感提升明显 |
| R7 | **书写系统 profile**：拉丁文逐字符加音节抬升；CJK 逐字素加词典分词组；复杂文字整音节；效果门限（拉丁 ≥1s 且平均每字 >200ms；CJK 整组辉光） | 统一渲染器的分词与效果策略 | M（3–4 天） | 中。可替换现有"长音只限非 CJK、2–7 字母"的硬规则；门限仍需对 AM 校准 |
| R8 | **背景人声显隐**：临界阻尼 k=180；高度 0→1，缩放 0.8→1，α 在前 65% 到 1，模糊 8dp→0；可见窗 = 主句 ∪ 伴唱；位于上方的从底边展开 | 窗口和悬浮窗 | S（1 天） | 中。AM 的伴唱也是演唱时才出现，这套行为可以直接借鉴 |
| R9 | **ruby 式逐词注音**加**双几何形变** | 罗马音、拼音显示 | M（3 天） | 中。比整行罗马音更像 AM 的逐词注音；成本在于第二份几何 |
| R10 | **呼吸点相位机**：进入 3s、呼吸半周期约 1.5s、下探 3s、静止 0.2s、退出 0.2s；逐点 α 0.2→1 | 间奏点 | S（0.5 天） | 低到中。Lyrimuse 已有 `GapDotsCurve`，可对照校准 |
| R11 | **加色合成**（`BlendMode.Plus`，在 Metal 里是 one/one 混合） | 窗口叠在 AMBackdrop 上 | S | 中。是否更接近 AM，建议用录屏对比验证（推：AM 用 plus-lighter） |
| A1 | **TTML 对唱侧别算法**：首行 agent 奇偶定起始侧；person 换人翻转；group 恒左；无 agent 保持 | 聚合管线合成 TTML 时决定 `side` | S（0.5 天） | 高。注意代码与注释对 `other` 的处理不一致，移植时要明确取哪种 |
| A2 | **TTML iTunes 头部译文和注音解析**：`<text for>` 里嵌的 `x-bg` 拆成背景译文；注音 span 按时间重叠度挂到音节，不改时间 | 解析 AM 和 AMLL 的 TTML | S（1 天） | 中。现有 `parseTTMLLyrics` 可以对照补漏 |
| A3 | **KRC `[language:]` 解码**（type 1 译文、type 0 逐字读音）和 `：` 对唱标记 | 酷狗适配器 | S | 低。引擎已有译文和罗马音拆分，对唱标记可补 |
| A4 | **增强 LRC 约定**：`[bg:]`、`v1:`/`v2:`、相对时间检测、±150ms 同戳译文行 | 导入导出 | S | 低到中 |
| A5 | **成对括号剥离** | 背景人声文本清洗 | S | 低 |
| A6 | **注音 provider 接口**：语言提示区间加逐音节投影，对不齐时退整行 | 本地罗马音生成 | S–M | 中 |

**不建议移植**

- `TTMLExporter`：译文语言写死为 zh-CN，不转义，不导出注音和元数据，不能当"每首歌一份 TTML"的写出器。
- 样例背景：静态，与 AM 差距大，不如现有 AMBackdrop。
- 样例匹配：只做文件名模糊匹配。
- Accompanist 没有多源聚合、时长过滤、繁简归一、跨语言元数据处理，这几块帮不上忙。

**许可证约束**：两个仓库都是 Apache-2.0，可以移植进 GPL-3.0 的 Lyrimuse。要求：

- 保留版权和许可证文本，在源文件头或 `THIRD_PARTY` 文件里注明来源；
- 改写过的文件注明改动；
- 不拷贝 `sf_pro.ttf`。

只借鉴常量和算法思路的部分不构成演绎作品，但标注出处仍是好习惯。

---

## 7. 关键代码索引

UI 仓库前缀：`https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/`
Core 仓库前缀：`https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/`

### 7.1 lyrics-ui：入口与行级效果

| 内容 | 路径:行 | permalink |
|---|---|---|
| 入口与全部默认参数 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/composable/lyrics/KaraokeLyricsView.kt:52` | [L52](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/composable/lyrics/KaraokeLyricsView.kt#L52) |
| 手动滚动去模糊 | 同上 `:225` | [L225](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/composable/lyrics/KaraokeLyricsView.kt#L225) |
| Offscreen 加 Plus 合成与边缘渐隐 | 同上 `:242` | [L242](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/composable/lyrics/KaraokeLyricsView.kt#L242) |
| 景深距离与 3px/行模糊 | 同上 `:252` | [L252](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/composable/lyrics/KaraokeLyricsView.kt#L252) |
| 行级 alpha 0.4、缩放 0.98、模糊档 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/composable/lyrics/LyricsLineItem.kt:26` | [L26](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/composable/lyrics/LyricsLineItem.kt#L26) |

### 7.2 lyrics-ui：逐字绘制（填色、抬升、强调）

| 内容 | 路径:行 | permalink |
|---|---|---|
| row 绘制：遮罩图层 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/LyricsRowRenderer.kt:61` | [L61](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/LyricsRowRenderer.kt#L61) |
| 静态快路径的抬升 | 同上 `:96` | [L96](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/LyricsRowRenderer.kt#L96) |
| 单元抬升、放大、辉光档 | 同上 `:127` | [L127](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/LyricsRowRenderer.kt#L127) |
| `DstIn` 扫掠遮罩 | 同上 `:214` | [L214](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/LyricsRowRenderer.kt#L214) |
| 未唱 α0.2，辉光与模糊 65 档 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/RowPaints.kt:7` | [L7](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/RowPaints.kt#L7) |
| 遮罩渐变与扫掠中心 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/RowRenderState.kt:11` | [L11](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/RowRenderState.kt#L11) |
| Swell 与 Bounce 曲线 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/effects/NewtonPolynomialInterpolationEasing.kt:48` | [L48](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/effects/NewtonPolynomialInterpolationEasing.kt#L48) |
| 0.8 倍时长、强度、swell | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/preparation/PreparedGroup.kt:47` | [L47](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/preparation/PreparedGroup.kt#L47) |

### 7.3 lyrics-ui：准备与排版

| 内容 | 路径:行 | permalink |
|---|---|---|
| 对唱时 80% 列宽 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/preparation/LyricsPreparation.kt:69` | [L69](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/preparation/LyricsPreparation.kt#L69) |
| 软边宽取 "M" 宽 | 同上 `:188` | [L188](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/preparation/LyricsPreparation.kt#L188) |
| 枢轴与逐单元错开 | 同上 `:443` | [L443](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/preparation/LyricsPreparation.kt#L443) |
| row 外扩 max(32dp, 15%) | 同上 `:547` | [L547](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/preparation/LyricsPreparation.kt#L547) |
| 均衡折行（正文） | 同上 `:706` | [L706](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/preparation/LyricsPreparation.kt#L706) |
| Σslack² 动态规划 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/text/LineBreakBoundaries.kt:25` | [L25](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/text/LineBreakBoundaries.kt#L25) |
| 无墨裁切保护 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/text/ShapedUnitBoundaries.kt:25` | [L25](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/text/ShapedUnitBoundaries.kt#L25) |
| 共享排版裁剪绘制 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/profile/LyricsProfile.kt:255` | [L255](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/profile/LyricsProfile.kt#L255) |
| profile 顺序 | 同上 `:354` | [L354](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/profile/LyricsProfile.kt#L354) |
| 拉丁文效果门限 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/profile/LatinProfile.kt:21` | [L21](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/profile/LatinProfile.kt#L21) |
| CJK 效果、逐字素、分词组 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/profile/CjkProfile.kt:10` | [L10](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/profile/CjkProfile.kt#L10) |

### 7.4 lyrics-ui：图集与缓存

| 内容 | 路径:行 | permalink |
|---|---|---|
| 辉光 GraphicsLayer 绘制 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/PreparedTextRaster.kt:128` | [L128](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/PreparedTextRaster.kt#L128) |
| 8MB 单元贴图 LRU | 同上 `:155` | [L155](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/PreparedTextRaster.kt#L155) |
| 2048² shelf 图集 | 同上 `:235` | [L235](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/PreparedTextRaster.kt#L235) |
| 24 行或 16MB 行缓存 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/LyricsRenderResources.kt:34` | [L34](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/LyricsRenderResources.kt#L34) |
| −1/+6 行预取，每帧一页 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/LyricsTexturePrefetch.kt:33` | [L33](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/LyricsTexturePrefetch.kt#L33) |
| 后台准备场景 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/scene/RememberLyricsScene.kt:27` | [L27](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/scene/RememberLyricsScene.kt#L27) |

### 7.5 lyrics-ui：滚动、时间线与交互

| 内容 | 路径:行 | permalink |
|---|---|---|
| 弹簧链默认参数 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/composable/list/LyricsScrollChain.kt:9` | [L9](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/composable/list/LyricsScrollChain.kt#L9) |
| 刚度和阻尼随行距衰减 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/layout/LyricsScrollChainState.kt:40` | [L40](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/layout/LyricsScrollChainState.kt#L40) |
| 跟随与拖后 | 同上 `:171` | [L171](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/layout/LyricsScrollChainState.kt#L171) |
| 240Hz 积分 | 同上 `:193` | [L193](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/layout/LyricsScrollChainState.kt#L193) |
| translationY 与帧循环 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/layout/LyricsLazyColumn.kt:99` | [L99](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/layout/LyricsLazyColumn.kt#L99) |
| tween 重定向三次修正 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/layout/LyricsFollowRetargetSpec.kt:48` | [L48](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/layout/LyricsFollowRetargetSpec.kt#L48) |
| 2.5s 恢复跟随与跳转识别 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/layout/LyricsAutoScroll.kt:77` | [L77](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/layout/LyricsAutoScroll.kt#L77) |
| 间奏 >5s | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/playback/LyricsPlaybackTimeline.kt:108` | [L108](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/playback/LyricsPlaybackTimeline.kt#L108) |
| 时间线推进 | 同上 `:221` | [L221](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/playback/LyricsPlaybackTimeline.kt#L221) |

### 7.6 lyrics-ui：伴唱、译文、注音、间奏点与边缘

| 内容 | 路径:行 | permalink |
|---|---|---|
| 伴唱 α0.6 与显隐 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/PreparedLineText.kt:98` | [L98](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/PreparedLineText.kt#L98) |
| 译文 α0.2 | 同上 `:262` | [L262](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/PreparedLineText.kt#L262) |
| 显隐弹簧 k=180 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/effects/LyricsRevealEffects.kt:5` | [L5](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/effects/LyricsRevealEffects.kt#L5) |
| 显隐：高度、缩放、模糊 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/effects/LyricsReveal.kt:25` | [L25](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/effects/LyricsReveal.kt#L25) |
| 注音双几何形变 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/effects/LineVariantTransition.kt:38` | [L38](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/effects/LineVariantTransition.kt#L38) |
| 呼吸点参数 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/composable/lyrics/KaraokeBreathingDots.kt:18` | [L18](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/composable/lyrics/KaraokeBreathingDots.kt#L18) |
| 呼吸点相位 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/effects/PreparedBreathingDots.kt:12` | [L12](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/effects/PreparedBreathingDots.kt#L12) |
| 边缘渐隐 | `src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/effects/LyricsEdgeFade.kt:12` | [L12](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/effects/LyricsEdgeFade.kt#L12) |

### 7.7 样例

| 内容 | 路径:行 | permalink |
|---|---|---|
| 样例背景烘焙 | `sample/shared/src/commonMain/kotlin/com/mocharealm/accompanist/sample/ui/composable/background/PreparedBackground.kt:12` | [L12](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/sample/shared/src/commonMain/kotlin/com/mocharealm/accompanist/sample/ui/composable/background/PreparedBackground.kt#L12) |
| 样例换歌 600ms 淡入 | `sample/shared/src/commonMain/kotlin/com/mocharealm/accompanist/sample/ui/composable/background/FlowingLightBackground.kt:31` | [L31](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/sample/shared/src/commonMain/kotlin/com/mocharealm/accompanist/sample/ui/composable/background/FlowingLightBackground.kt#L31) |
| 样例时钟外推与单调 | `sample/shared/src/commonMain/kotlin/com/mocharealm/accompanist/sample/ui/playback/PlaybackClock.kt:22` | [L22](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/sample/shared/src/commonMain/kotlin/com/mocharealm/accompanist/sample/ui/playback/PlaybackClock.kt#L22) |
| 样例字体参数 | `sample/shared/src/commonMain/kotlin/com/mocharealm/accompanist/sample/ui/composable/player/PlayerPresentation.kt:52` | [L52](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/sample/shared/src/commonMain/kotlin/com/mocharealm/accompanist/sample/ui/composable/player/PlayerPresentation.kt#L52) |
| 本地扩展名优先级 | `sample/shared/src/commonMain/kotlin/com/mocharealm/accompanist/sample/ui/playback/LocalLyricsMatch.kt:4` | [L4](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/sample/shared/src/commonMain/kotlin/com/mocharealm/accompanist/sample/ui/playback/LocalLyricsMatch.kt#L4) |
| 译文合并（起点完全相等） | `sample/android-app/src/main/kotlin/com/mocharealm/accompanist/sample/data/repository/MusicRepositoryImpl.kt:675` | [L675](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/sample/android-app/src/main/kotlin/com/mocharealm/accompanist/sample/data/repository/MusicRepositoryImpl.kt#L675) |
| 字符集探测 | 同上 `:733` | [L733](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/sample/android-app/src/main/kotlin/com/mocharealm/accompanist/sample/data/repository/MusicRepositoryImpl.kt#L733) |
| 桌面文件名匹配打分 | `sample/desktop-app/src/main/kotlin/com/mocharealm/accompanist/sample/desktop/LyricsDirectory.kt:38` | [L38](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/sample/desktop-app/src/main/kotlin/com/mocharealm/accompanist/sample/desktop/LyricsDirectory.kt#L38) |
| krc1 解密 | 同上 `:86` | [L86](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/sample/desktop-app/src/main/kotlin/com/mocharealm/accompanist/sample/desktop/LyricsDirectory.kt#L86) |
| Apple Music 8 样本时钟 | `sample/desktop-app/src/main/kotlin/com/mocharealm/accompanist/sample/desktop/DesktopPlaybackClock.kt:48` | [L48](https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/sample/desktop-app/src/main/kotlin/com/mocharealm/accompanist/sample/desktop/DesktopPlaybackClock.kt#L48) |

### 7.8 lyrics-core

| 内容 | 路径:行 | permalink |
|---|---|---|
| 自动识别顺序 | `src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/AutoParser.kt:16` | [L16](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/AutoParser.kt#L16) |
| 数据模型 | `src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/model/karaoke/KaraokeLine.kt:55` | [L55](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/model/karaoke/KaraokeLine.kt#L55) |
| 音节模型 | `src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/model/karaoke/KaraokeSyllable.kt:4` | [L4](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/model/karaoke/KaraokeSyllable.kt#L4) |
| LRC 相对时间 | `src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/EnhancedLrcParser.kt:166` | [L166](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/EnhancedLrcParser.kt#L166) |
| ±150ms 译文配对 | 同上 `:280` | [L280](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/EnhancedLrcParser.kt#L280) |
| KRC 行首单调化 | `src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/KugouKrcParser.kt:67` | [L67](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/KugouKrcParser.kt#L67) |
| KRC 冒号对唱标记 | 同上 `:182` | [L182](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/KugouKrcParser.kt#L182) |
| KRC `[language:]` 解码 | `src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/utils/KugouKrcMetadataDecoder.kt:18` | [L18](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/utils/KugouKrcMetadataDecoder.kt#L18) |
| YRC 相对时间 | `src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/NeteaseYrcParser.kt:84` | [L84](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/NeteaseYrcParser.kt#L84) |
| lys 行属性 | `src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/LyricifySyllableParser.kt:56` | [L56](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/LyricifySyllableParser.kt#L56) |
| TTML 头部译文 | `src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParser.kt:229` | [L229](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParser.kt#L229) |
| TTML 注音挂接 | 同上 `:275` | [L275](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParser.kt#L275) |
| TTML 音节与空格 | 同上 `:355` | [L355](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParser.kt#L355) |
| TTML 对唱侧别（`other` 不一致处） | 同上 `:446` | [L446](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParser.kt#L446) |
| 时间解析 | `src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/utils/TimeUtils.kt:47` | [L47](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/utils/TimeUtils.kt#L47) |
| 注音补全 | `src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/utils/PhoneticEnrichment.kt:9` | [L9](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/utils/PhoneticEnrichment.kt#L9) |
| 成对括号剥离 | `src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/model/karaoke/mapper/KaraokeSyllableCollectionMapper.kt:66` | [L66](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/model/karaoke/mapper/KaraokeSyllableCollectionMapper.kt#L66) |
| TTML 导出（zh-CN 写死、未转义） | `src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/exporter/TTMLExporter.kt:94` | [L94](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/exporter/TTMLExporter.kt#L94) |
| LRC 元数据（offset 未应用） | `src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/utils/LrcMetadataHelper.kt:14` | [L14](https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/utils/LrcMetadataHelper.kt#L14) |

### 7.9 未能确定的事项

- **实际观感**：没有运行样例，所有观感判断都由代码推断。弹簧链是否过冲、0.08 的未唱行是否过暗、Plus 合成在亮色封面上的效果，都需要实测。
- **对唱算法的出处**：TTML 侧别算法是否真来自 Apple `assembleProcessedLines`（「注」，无法核实）。
- **作者的其他实现**：`feature-text-engine`（作者自己的 Rust 渲染器）不在这两个仓库里，呼吸点和跑马灯的原始依据看不到。
- **注音数据**：`lyrics-phonetics` 的普通话、粤语、日语数据包实现不在这两个仓库里。
- **平台细节**：iOS 端的 ICU 断行和分词实现只看了接口。Android RenderEffect 在 API 31 以下时 `BlurEffect` 的降级行为（推：不生效）未核实。
- **提交历史**：浅克隆只有 1 个提交，看不到历史演进和调参依据。
