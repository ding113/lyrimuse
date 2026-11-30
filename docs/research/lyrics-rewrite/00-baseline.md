# Lyrimuse 现有歌词管线基线分析

> **用途**：作为重写悬浮歌词、歌词窗口、歌词聚合三块时的对照基线。
>
> **依据**：基于提交 `9d74d785` 静态阅读源码，没有运行 App 或测试。文中的常量和机制都对照源码核实过，个别没实测的观感会注明。
>
> **路径前缀**：`App/` = `lyrimuse/Sources/lyrimuse/`，`Core/` = `lyrimuse/Sources/LyrimuseCore/`，`Engine/` = `lyrimuse-engine/`。

---

## 0. 一页结论

| 效果 | 歌词窗口（`LyricsLayerList`） | 悬浮歌词（`LyricsOverlayView`） |
|---|---|---|
| 逐字填色 | 每个 token 一条软边渐变（过渡带每侧 8% 词宽），线性扫过 | 整行一条硬边竖线，已唱、未唱两张位图互补裁剪 |
| 字符抬升 | 阻尼弹簧 ω=3.65、ζ=0.9，幅度 0.06em，1.4s 到顶 | **无** |
| 长音辉光 | 拉丁词、时长 ≥1s、2–7 个字母：逐字形错开的放大、辉光和额外上浮 | **无**（只有描边，以及可选的流动彩虹） |
| 换句滚动 | 波浪：逐行弹簧，越靠下起步越晚；另有景深（透明度加模糊） | 两格舞台的"上浮换句"（照搬 LyricsX，**默认关闭**）；长句横向跟读滚动 |
| 背景 | 封面烘焙成三层慢转色块，换歌时 0.5s 交叉淡入 | Material 圆角卡片、纯色或全透明；**没有封面背景，也没有交叉淡入** |

**两条路径的共同点**：都不在主线程逐帧绘制。状态变化时读一次播放位置，把从这一刻起的整段动画一次装成 Core Animation 动画，之后由渲染服务插值。

**两条路径的差别**：共享代码很少，窗口的效果几乎都没有用到悬浮窗上。悬浮窗那套单行图层渲染器（`OverlayScrollingLyricRow` / `WrappedKaraokeRows`）同时被灵动岛、迷你歌词窗、菜单栏面板、触控栏复用。改它会波及这些展示面。

---

## 1. 共同骨架：时钟、驱动、对表

### 播放位置

`PlaybackCoordinator.lyricsTimelineMs()`（`App/PlaybackCoordinator.swift:312-314`）的取值是：

- 有进度锚点时，用 `anchor.extrapolatedPositionMs()`，否则用暂停位置；
- 再加上歌词偏移 `currentLyricsOffsetMs`。

进度锚点的外推公式是 `progressMs + 经过时间 × rate`，结果夹在 [0, 曲长] 之间（`Core/Playback/ProgressClock.swift:31-49`）。歌词偏移已经包含歌词自带的 `[offset:]`。

### 驱动

没有逐帧代码，也没有 CADisplayLink。驱动来自 `LocalPlaybackSource` 的一次性 Timer：

- 排程时刻是 `LyricsSyncEngine.nextChangeMs`，即"下一个会变的时刻"（`Core/Lyrics/LyricsSyncEngine.swift:3035-3069`）；
- 两次触发间隔最长 1s、最短 5ms，另有 2ms 余量（`Core/Local/LocalPlaybackSource.swift:3722-3766`）；
- 每次触发只在值真的变化时，才发布当前行、滚动锚、重叠行、间奏、当前行已填满等状态（`:3918-3960`）。

### 渲染

视图收到变化后执行三步：

1. 读一次 `nowMs` 和 `CACurrentMediaTime()`；
2. 把每条动画的 `beginTime` 对齐到这两个值；
3. 一次装好，之后交给渲染服务插值，主线程不参与。

### 重装条件

满足以下任一条件就重装动画：

- `timingEpoch` 变化。它是进度锚点、暂停位置、偏移三者的哈希（`Core/Playback/LyricsTimingEpoch.swift:7-17`）；
- 播放速率或当前行变化；
- 预测位置与实际位置偏差超过 250ms（`resyncToleranceMs`）。

进度锚点只在以下时机重发，所以 `timingEpoch` 不会随每次轮询都变化：首次、换歌、真实跳变、速率或时长变化（`LocalPlaybackSource.swift:5147-5158`）。

**两条路径都没有自己的对表定时器**。漂移检查只在 SwiftUI 更新视图时才做。

---

## 2. 歌词窗口

### 2.1 图层结构

`App/UI/LyricsWindowView.swift:1675` 的 `debug:lyricsListLayer` 默认为 true，所以默认走图层版 `LyricsLayerList`，SwiftUI 版只留作对照。图层版的层级如下：

```
NSScrollView
└─ document（翻转坐标系）
   └─ rowsLayer
      └─ 每行一个 CALayer
         └─ 每个逐字 token 一个 element
            └─ container
               ├─ glow（可选）
               └─ fill（mask = 字形剪影）
                  └─ gradient
```

- element 结构见 `App/UI/LyricsLayerListRow.swift:40-100`。
- 所有层的隐式动画都用 `actions = NSNull` 关掉了。

### 2.2 逐字填色

- **遮罩与渐变**：字形剪影作为 `fill.mask`，里面放一条 `CAGradientLayer`。
  - 宽度是 `3w + 4·pad`，颜色排列为 `[已唱, 已唱, 未唱, 未唱]`。
  - locations 为 `[0, .5−band, .5+band, 1]`，其中 `band = 0.08 × 词宽 / 渐变宽`（`LyricsLayerListRow.swift:51,70-73`）。
- **动画**：渐变层 `position.x` 做线性 `CABasicAnimation`，软边中心从 −0.08 走到 1.08。
  - 时长为 `(1 + 2×0.08) × max(词长, 80ms) / rate`（`Core/Lyrics/LyricsLayerTiming.swift:21-27`，`Core/Lyrics/KaraokeFill.swift`）。
  - 句末字在换句前 140ms 填满，并且至少留 120ms 可见的扫动。
- **颜色**：
  - 未唱色 = 正文色 × α0.62（`App/UI/WordKaraokeGradient.swift:54`）。
  - 当前行已唱色可选"跟随封面"（`LyricsWindowKaraokeFill.accent`）。
- **HDR**：开启后，当前行已唱色中的白色和灰色在线性 sRGB 空间里乘 2，并且三层都声明 EDR。macOS 26 上另外设置 `preferredDynamicRange = .high` 和 `contentsHeadroom = 2`（`Core/Lyrics/LyricsWindowHDR.swift`，`LyricsLayerListRow.swift:75-112`）。

### 2.3 字符抬升

- **粒度**：一个 `SyncedLyricWord` token。它可能是整词、音节或单个汉字，取决于歌词源，不是逐字形。只有长音强调词才拆到逐字形（见 2.4）。
- **曲线**：`KaraokeLift`（`Core/Lyrics/KaraokeLift.swift`）。
  - 阻尼弹簧：固有频率 3.65 rad/s，阻尼比 0.9。
  - 按 1400ms 归一：约 0.44s 到一半，0.93s 到九成。
  - 幅度为 `round(字号 × 0.06)`，对齐到设备像素。
- **实现**：
  - `LyricsLayerTiming.poseTrack` 按每秒 60 个点把曲线采样成关键帧（`Core/Lyrics/LyricsLayerTiming.swift:107-131`）。
  - 关键帧装成 container 上的 **加法型** `CAKeyframeAnimation("position.y")`，取值为 `终态 − 此刻姿态`。
  - 模型值先落到终态，再配合 `fillMode = .backwards`（`LyricsLayerListRow.swift:148-191`）。
  - 不是 transform，也不是 SwiftUI offset。
- **静止状态**：唱过的行停在浮起的位置，没唱到的行在 0。
- **不抬的情况**：减弱动态效果、背景人声、逐词罗马音、迷你多行。

### 2.4 长音强调（放大、辉光、额外上浮）

- **触发条件**（`Core/Lyrics/LyricsWordEmphasis.swift`）：
  - 不含中日韩文字；
  - 从首 token 起唱到末 token 唱完 ≥1000ms；
  - 字母数在 2–7 之间；
  - 没有开逐词罗马音。

  英文按音节拆成多个 token 时，会先合回一个词再判断。
- **三条曲线**：都在词尾归零，因为句尾的词唱完就换行。
  - 放大：前 55% 升到峰值，70% 之后回落。峰值为 `min(7%, 2% + 1.1% × 秒数)`。
  - 辉光：`0.55 × smoothstep`，80% 处最亮，最后 15% 淡掉。
  - 额外上浮：`sin(π·进度) × 抬升幅度`。
- **逐字形错开**（Apple 的画法）：
  - 每个可见字形各成一个 element。它的剪影位图只含这一个字形：用同一条 `CTLine`、同一基线，以 `CTRunDraw` 逐个 glyph 画在真实位置，所以不需要计算字形坐标（`App/UI/LyricsLayerListText.swift:64-103`）。
  - 第 i 个字形晚 i 步起动，步长为 `词长 × min(12.5%, 50% / (字形数 − 1))`。
- **放大的实现**：container 的 transform 关键帧。多 token 的词绕整词中心放大，由 `scaleAnchorXs` 写进 `anchorPoint`。
- **辉光的实现**：不是 shadow，也不是运行时滤镜。
  - 建表时在后台线程用 vImage 做三遍方框模糊，近似高斯模糊，σ = `字号 × 0.12 / 2`（`LyricsLayerListText.swift:108-124`）。
  - 模糊后的剪影作为一个"背景填正文色"的 CALayer 的 mask，opacity 用关键帧推到 0.55（`LyricsLayerListRow.swift:78-93,174-179`）。
  - 这一层排在 fill 下面，不受渐变裁剪，也和填色进度无关。

### 2.5 波浪式滚动

**滚动锚**

- 引擎侧 `scrollLeadIndex` 决定锚指向哪一行（`LyricsSyncEngine.swift:3080-3091`）：
  - 逐字歌词唱完即滚，逐行 LRC 不抢跑。
  - 间奏 ≥6s 时，锚停在间奏前一行，到下一句前 800ms 才走（`GapRule`，`:3214-3221`）。
- 视图把锚行对齐到视口 37% 高度处（`activeAnchor = 0.37`）。前奏时首句对齐到 52%。

**机制：先一次落位，再逐行垫回去**（`App/UI/LyricsLayerList.swift:456-550`）

1. 在禁用隐式动画的事务里，把滚动量和各行位置一次改到终点。
2. 给视口附近的每一行、footer 和间奏点各加一条 `CASpringAnimation("position.y")`：
   - `isAdditive = true`，从"旧屏幕位置 − 新位置"弹回 0；
   - 包进 `CAAnimationGroup`，组的时长 = 延迟 + 弹簧时长；
   - 动画 key 每次递增，连续换句时几笔位移叠加，各自走完。

**波浪参数**（`Core/Lyrics/LyricsLineStagger.swift`）

- 弹簧：response 0.62，阻尼比 0.84，即 `stiffness = ω²`，`damping = 2ζω`。
- 每行的起步延迟 = `离视口顶的距离 / (3 × 字号) × 50ms`，最多 400ms。
- 越靠下的行越晚起步，看上去是一道从上往下传的波。

**退回整页滚动**

以下情况整页一起走一条 0.45s 的临界阻尼弹簧，不错开（`LyricsLayerList.swift:370-380`）：

- 开了减弱动态效果；
- 进出间奏；
- 锚点一次跳过 3 行以上；
- 用户滚开超过视口高度的 25%。

**手动滚动**：不会暂停自动跟随。下一次锚点变化时，视图被拉回当前行。

### 2.6 景深

**取值**：按与锚行的距离 d 取值，d 封顶 ±4（`Core/Lyrics/LyricsWindowRules.swift:121-155`）。

| 位置 | d=1 | d=2 | d=3 | d=4 |
|---|---|---|---|---|
| 下方（还没唱到）的不透明度 | 0.56 | 0.54 | 0.44 | 0.34 |
| 上方（唱过的）的不透明度 | 0.36 | 0.31 | 0.26 | 0.22 |

- 模糊半径 = `字号 × (下方 0.023 / 上方 0.036 + 0.019 × |d|)`。当前行不模糊；没有锚点时不透明度为 0.45。
- 鼠标悬停的行：不透明度为 1，模糊为 0。

**实现**

- 不透明度：行层的 `opacity`。
- 模糊：私有 `CAFilter gaussianBlur`，作用在 `filters.blur.inputRadius` 上，由渲染服务原生执行。取不到这个类时退回 `CIGaussianBlur`，注释说那样帧率会掉一半（`LyricsLayerList.swift:1010-1033`）。
- 曲线：换句时用 0.45s 临界阻尼弹簧，悬停时用 0.16s easeOut（`Core/Lyrics/LyricsDepthMotion.swift`）。

### 2.7 背景（AMBackdrop）与交叉淡入淡出

**烘焙**：每次封面变化时，在后台跑一次 `AMBackdrop.bake`（`Core/Lyrics/AMBackdrop.swift:191-252`），流程是：

1. 封面缩到 128²。
2. `CIColorMatrix` 一次完成压暗、提饱和（×2.3）、对比度（×1.07）和混入 10% 白。
3. `CIGaussianBlur`，σ 为 120pt 按参考宽度 1100pt 折算。
4. `CIColorCube` 17³ 色表，压红色和蓝色主导的高饱和色。
5. 输出两张位图：底层向外延伸铺满，上层带软边。
6. `CIAreaAverage` 取均色，作为底色。

运行时不再跑任何滤镜。

**转动**

- 三份副本：半边长 1.4 / 0.7 / 0.7，周期 240 / 140 / 180s；第三份跟着第一份绕视图中心公转。
- 动画是 `transform.rotation.z` 的**离散**关键帧，每秒 10 档（`App/UI/LyricsWindowView.swift:7776-7784`）。
- 起始相位 = `FNV1a("歌手|歌名") % 5040`，同一首歌每次从同一处开始转。
- 暂停、窗口不可见或开了减弱动态效果时，用 `speed = 0` 加 `timeOffset` 冻结，恢复后接着转。

**和 Apple Music 原版的差别**：注释记录的 AM 做法是先把三份叠好、再整体大半径模糊。这里改成每份先模糊好、转动交给 Core Animation。代价是明暗跨度变窄、彩度偏高，所以饱和度和对比度是对着 AM 截图重新拟合的。

**交叉淡入**

- 每次烘焙产出一个新的 `WindowBackgroundLayers` 实例，相等性按 `===` 判断。
- 视图上的写法是 `.id(ObjectIdentifier(layers))` 加 `.animation(.easeInOut(duration: 0.5), value:)`（`LyricsWindowView.swift:4959-4969`）。
- 实例一换，SwiftUI 就重建整棵子树，新旧两棵做 0.5s 的透明度交叉淡入。旧的那棵淡出期间继续转，新的从自己的相位起转。
- 封面暂时为空时，旧背景保留 1.5s 防闪白（`artworkGapGraceNanos`，`App/PlaybackCoordinator.swift:1497`）。
- 快速切歌时，取消上一次的烘焙。
- 高清封面到货后，会再烘一次、再淡一次。

**其他背景模式**

- 纯色、渐变、毛玻璃都是 SwiftUI 填充，没有找到切换时的过渡（推断为瞬切）。
- Spotify Canvas 视频：`AVPlayerLooper` 播放，叠 62% 不透明度的黑，带 `.transition(.opacity)`。

### 2.8 其他

- **间奏点**：三个 CALayer 圆点。逐颗点亮，三颗同步呼吸（`Core/Lyrics/GapDotsCurve.swift`）。出现时 0.45s 淡入，收起时缩小并淡出。
- **对唱**：按行的 `side` 留白，单位为 `min(15% 列宽, 4 × 字号)`（`Core/Lyrics/LyricDuetLayout.swift`）。
- **背景人声**：约 0.61 倍字号，图层不透明度 0.6，不抬升。
- **译文和整行罗马音**：静态单通道图片，跟着所在行吃景深。逐词罗马音是带填色的 element。

---

## 3. 悬浮歌词

### 3.1 渲染结构

- 窗口是无边框 `NSPanel`，`isOpaque = false`、背景 clear、层级 `.floating`（`App/UI/LyricsOverlayWindow.swift`）。
- 卡片里有两格，分别是"这一句"和"下一句"。
- 有逐字时间的行，走单行图层渲染器（`App/UI/OverlayScrollingLyricRow.swift`）；换行模式按 `WrapLayoutMath` 折行，每一行都是同一个渲染器（`App/UI/WrappedKaraokeRows.swift`）。

### 3.2 逐字填色与跟读滚动

**光栅化**：用 `NSString.draw` 把三张长图画到离屏 CGContext，分别是未唱色、已唱色和描边（`OverlayScrollingLyricRow.swift:624-684`）。

**互补裁剪**：已唱区 [0, x] 只显示已唱色那张，未唱区 [x, 末端] 只显示未唱色那张。两区不叠画，所以字形边缘不会透色（`:529-539`）。

**动画**：装三条线性 `CAKeyframeAnimation`，分别作用于 `fillClip.bounds`、`baseClip.position` 和 `baseClip.bounds`（`:541-564`）。

- 关键帧来自 `MenuBarMarquee.followReadingPath`：第 i 个词起唱时，边界在它的左缘（`Core/Lyrics/MenuBarMarquee.swift:400-424`）。
- 因此词间空隙被吸收，整行是一条分段线性的**硬边**竖线，词内也不区分字符。
- 菜单栏另有一条带"空隙保持"的 `karaokeFillPath`。悬浮窗为什么用这条而不用那条，代码里没有说明。

**长句跟读**：同一条阅读路径派生出横向滚动，`偏移 = clamp(阅读位置 − 0.45 × 窗宽, 0, 最大偏移)`。填色和滚动用同一个 nowMs，天然同步。

### 3.3 没有逐字时间的行

- **换行模式**：整行纯色的 SwiftUI `Text`。
- **滚动模式**：整行按配速滚一遍。配速常量是每秒 4 字，上限每秒 12 字；首尾各有停留，首部 ≤1.5s，尾部 1s（`MenuBarMarquee.swift:160-180`）。

### 3.4 换句动画（`overlayLineChangeAnimation`，默认关闭）

`App/UI/OverlayLineChangeStage.swift` 直接给两格的 `NSHostingController` 图层装 `CABasicAnimation`。时长和缓动照搬 LyricsX（`Core/Lyrics/OverlayLineRise.swift`）。

- **新主句是上一拍的"下一句"时**：从预览的位置和缩放（约 0.7）以 `transform` 变回 identity。
  - 用时 0.25s，曲线为 `cubic-bezier(0.4, 0, 0.2, 1)`。
  - 起步不透明度与预览一致，然后渐亮到 1。
- **其他情况**：原地 0.25s 淡入。
- **旧句与新的下一句**：旧主句用 0.12s easeOut 淡出；新的下一句延迟 0.13s，再用 0.12s 淡入。
- 悬浮窗**没有多行滚屏，也没有波浪错开**。

### 3.5 背景

背景有三种（`App/UI/LyricsOverlayView.swift:2239-2263`）：

1. 毛玻璃：SwiftUI `Material` 圆角矩形，圆角 16pt，可选五档，默认 `.regular`，上面叠一层用户背景色作着色。
2. 纯色圆角块。
3. `Color.black.opacity(0.001)`：用户没开背景时也垫这一层，只为接住拖拽。

此外：

- 液态玻璃只用在控制胶囊上，卡片本身不是。
- 封面只通过强调色影响文字颜色。悬浮窗没有封面背景，也没有任何交叉淡入：换色、换主题都直接重画位图。
- 文字的可读性靠描边。描边用高斯模糊加 alpha ramp 做，σ 有 0.8、1.2、1.6pt 三档（`Core/Lyrics/OverlayTextStrokeWidth.swift`）。
- 内置 8 套主题。

### 3.6 副行与对唱

- **颜色**：下一句预览 = 前景色 × 0.4；整行读音 × 0.6；译文 × 0.75。
- **字号**：译文和预览是主字号 × 0.7，读音是主字号 × 0.65（`Core/Lyrics/OverlayRowFontScale.swift`）。
- **对唱**：按 `line.side` 左右内缩，布局见 `Core/Lyrics/OverlayCardGeometry.swift`。
- **不渲染**：背景人声，以及同时唱的多行。

---

## 4. 歌词格式兼容与转换

### 4.1 交换格式：逐行 LRC 加 YRC 语法

引擎把所有源都收敛成两层文本，存在缓存条目里（`Engine/enrich.go:186-228`）：

| 字段 | 内容 |
|---|---|
| `lyrics` | 逐行 LRC |
| `lyrics_yrc` | 网易云 YRC 语法 `[行始ms,行长ms](词始ms,词长ms,0)词…`，词始是**整曲绝对毫秒** |
| `lyrics_tr` / `lyrics_roma` | 逐行 LRC，时间戳抄自主歌词 |
| `lyrics_bg` | YRC 语法的背景人声轨，行头是所属主句的起止 |
| `plain_lyrics` | 没有时间戳的纯文本 |

QRC、KRC、TTML、增强 LRC 只出现在歌词文件夹的导入导出里（`Engine/lyricswordformat.go`），缓存里一律是 YRC 语法。

### 4.2 各源适配

| 源 | 原生格式 | 引擎转换 | 能提供 |
|---|---|---|---|
| 网易云 | v1 JSON：lrc、tlyric、romalrc、yrc | YRC 原样收下，只合并空白词条 | 逐行、逐字、译文、罗马音 |
| QQ 音乐 | 依次 hex、3DES、zlib 解码后，从 XML 里取 QRC | `qrcToYRC`：把 `词(始,长)` 重排成 `(始,长,0)词`。**按时间标记的位置切分**，所以词里带括号也不会漏（`Engine/qq.go:2041-2082`） | 逐行、逐字、译文、罗马音 |
| 酷狗 | KRC，词始是**相对行首**的偏移 | `krcToYRC` 换算成绝对时间：`max(行始 + 偏移, 0)`。不换算会整行瞬间填满（`Engine/kugou.go:146-187`）。从 `[language:]` 拆出译文和罗马音 | 逐行、逐字、译文、罗马音 |
| 酷我 | lrcx，经 zlib、base64、异或加密 | `kuwoLrcxToYRC`，丢掉烘焙进正文的译文行 | 逐行、逐字 |
| 咪咕 | MRC | 解密后是 QRC 形状，复用 `qrcToYRC` | 逐行、逐字、译文 |
| AMLL、Apple Music | TTML | `parseTTMLLyrics`（`Engine/amllttml.go:741`）：折叠空白；`x-bg` 拆成背景轨；`x-translation`、`x-roman` 拆成副轨；演唱者 agent 改写成 `v1：` 前缀 | 逐行、逐字、译文、罗马音、背景人声、对唱 |
| 汽水 | 与 KRC 同构 | 同酷狗 | 逐行、逐字、译文 |
| LRCLIB 等任意增强 LRC | `<mm:ss.xx>` 或行内 `[]` | `splitWordTimedLRC`：逐字行占一半以上才产出 YRC；没有逐字的行整行算一个词（`Engine/wordtimedlrc.go:128-219`） | 逐行、逐字 |
| Genie、VIBE、Megalobiz、LyricFind、KKBOX、Spotify 缓存 | 逐行 | 只产出 LRC | 逐行 |

### 4.3 引擎归一化（`rankLyricSourceResults`，`Engine/enrich.go:5450-5983`）

每来一个源，就把整批候选用纯函数重跑一遍，所以每一步都是幂等的。

1. **文本卫生**：
   - 去 BOM 和控制字符，统一换行符为 LF；
   - 解码 HTML 实体；
   - 修复被当成 cp1252 解码的 UTF-8 乱码；
   - 本地文件按 GB18030、Big5、Shift_JIS、EUC-KR 转码。
2. **逐字拆分**：处理增强 LRC 和行内逐字写法。
3. **摘出烘入译文**：外文行和汉字行交替出现时，识别成"烘焙进正文的译文"并摘出来。
4. **逐字可用性**：YRC 末时刻不到 LRC 末戳的 50% 视为残片，丢弃（`Engine/match.go:4433-4458`）。
5. **时间轴重挂**：LRC 和 YRC 文本逐行相同时，把 LRC 时间戳换成 YRC 行首；配对行的中位偏差 ≥10s 时弃用逐字（`Engine/lyricstimeline.go`）。
6. **括号和声拆成背景轨**：只对有逐字的候选拆，并且要求逐行、逐字两边的文本都对得上。

**存量迁移**：空白词条、KRC 负偏移、QRC 残缺词条、时间轴重挂这几项，各带水位、只跑一次。

### 4.4 引擎到 App 的交付

引擎是常驻的 LaunchAgent，交付主要靠共享配置目录里的文件，App 按 mtime 读取：

| 文件 | 内容 |
|---|---|
| `lyrimuse-enrich-cache.json` | 主缓存，另有一个精简索引写成它的硬链接 |
| `lyrimuse-lyrics-bodies/<sha>.json` | 正文小文件，带 crc |
| `lyrimuse-playing-entry.json` | 正在播那首的单条快照，先于整份缓存落盘 |

App 改动缓存时，写请求文件再等结果文件。

### 4.5 Swift 解析到渲染模型（`LyricsSyncEngine.load`）

1. **预处理**：依次做汉字兼容归一、日文汉字修复、简繁转换（只转文字，不动时间标签）（`Core/Local/LocalPlaybackSource.swift:5632-5742`）。
2. **解析**：`LRCParser` 和 `YRCParser`。YRC 正则用负向前瞻保留字面的 `(oh)`，并剔除畸形的两段元组（`Core/Lyrics/YRCParser.swift:28-45`）。
3. **时间轴归一化** `LyricTimelineNormalizer`，三条规则：
   1. 词起点倒退：整行退化。
   2. 词起点早于行首：差 ≤250ms 就夹到行首，否则整行退化。
   3. 词起点不早于下一行起点：差 ≤250ms 就拉回到换行前，否则整行退化。

   退化指整行只剩一个词，从行首匀速扫到下一行开始。例外：行头声明的行长罩住了本行所有词时，视为真重叠（对唱），保留原样。
4. **去署名行**后决定**用逐字还是逐行**：`usingWords = 逐字行数 × 2 ≥ 逐行行数`（`LyricsSyncEngine.swift:1866`）。逐字太残缺时，整首退回逐行。
5. **`LyricDuet`**：剥掉演唱者前缀，给出左右声部（`Core/Lyrics/LyricDuet.swift`）。
6. **背景人声**：按行首时间与主句配对。
7. **译文和罗马音配对**：先按内容键查，再走兜底，最后用 700ms 容差的最近邻。源罗马音覆盖率低于 80% 时，整首改为本地现算。
8. **产出 `SyncedLyricLine`**（`LyricsSyncEngine.swift:3-131`）：
   - `words` 和 `mainText` 二选一；
   - 另有 `wordGroups`（逐词读音分组）、`side`、`backgroundWords`、`translation`、`romanization`。

### 4.6 只有逐行时间的歌词

**默认不合成逐字时间**。各展示面的表现是：

- 窗口：静态文字；
- 悬浮窗：按配速滚动；
- 菜单栏：整行一个颜色。

例外有两个：

- 引擎拆增强 LRC 时，没有逐字的行被补成"整行一个词"；
- 归一化退化的行，整行匀速扫过。

---

## 5. 多来源选择

### 5.1 扇出

- 缓存未命中时，16 个源各起一个 goroutine **同时**请求（`Engine/enrich.go:5349`），整轮截止 20s。
- 单个请求超时 4–10s（`Engine/lyricsourcetimeouts.go`）。
- 熔断：连续失败 2 次就冷却，冷却档位依次是 15s、30s、1min、2min、5min（`Engine/sourcebreaker.go`）。
- 限流：按主机分档的令牌桶。
- 依赖：AMLL 要等网易云或 QQ 先给出曲目 ID。
- 补查：首轮之后视情况追加几轮，包括拆署名、别名、标题变体、ISRC。各轮按源合并、去重。

### 5.2 源内闸与硬拒

- **源内闸**：标题归一后完全相等，歌手匹配，源自报曲长不冲突。
- **跨语言兜底**：歌手对不上时，可以用"标题逐字相同 + 专辑相同 + 时长差 ≤1%"的三角校验放行（`Engine/match.go:1820`）。这一条和"系统给的歌手名是另一种语言"的问题直接相关。
- **硬拒（-1 分）**：以下任一情况直接出局。
  - 无时间戳，或时间戳太少；
  - 语言不符；
  - 只有署名；
  - 本地是伴奏版；
  - 本地是 DJ 连播版而候选不是。

### 5.3 打分分项（`scoreLyricCandidateDetailed`，`Engine/match.go:907-1119`）

| 分项 | 分值 | 条件 |
|---|---|---|
| wordTiming | +400 | 有可用的逐字时间轴 |
| duration | +100 ~ +300 | 末句与曲长差 ≤25%，按偏差连续衰减 |
| imported | +300 | 用户导入 |
| nativeSource | +250 | 候选来自正在使用的播放器自家的源，**并且**身份来自本机客户端数据 |
| consensus | +250 / +150 | 正文 3-gram 相似度 ≥0.55 的独立信源家族数 ≥2 / =1 |
| lines | 0 ~ +200 | 按正文量折算的行数 |
| album / titleMatch | 最多 +150 / +120 | 专辑、标题匹配程度 |
| translation / romanization | +50 / +30 | 带可用的译文或罗马音 |
| versionTags / liveAlbumConflict | −600 | 版本词冲突，或现场版指向不同演出 |
| durationOvershoot / durationOff / sourceDurationOff | −700 / −500 / −400 | 末句比曲长晚 5s 以上 / 其他时长不符 / 源自报曲长不符 |

### 5.4 批级后处理

整批打完分之后、排序之前，依次做这些调整：

- 整首时间轴平移：−600。
- 在别家共同的间奏里插词：−600。
- 正文有乱码：−600。
- 第一名只靠逐字领先、但标题更差：撤回 −400（wordTimingOverride）。
- 同源候选没有逐字时，把同源加分让给时间轴对齐的逐字候选（nativeSourceYield）。

**关键设计取舍**（都写在 `Engine/match.go` 的注释里）：

- **没有静态来源偏好**。以前按来源加 10–50 分，抽样 250 首做消融实验：这一项改变了 69 首的冠军，0 次变对、6 次变错。删掉后准确率从 93% 升到 96%。
- 逐字 +400 高于时长分的封顶 300。理由是逐字是质量的直接证据，时长只是会被前奏、尾奏带偏的代理指标。
- 同源只给 +250，作用是质量接近时扭转结果，压不过逐字。

### 5.5 终选

`pickLyricCandidate`（`Engine/enrich.go:4233`）取分数**严格最高**的可用候选。

- 同分按固定源序决胜：网易云、QQ、酷狗、LRCLIB、LyricFind、酷我、咪咕、Deezer、Apple Music、汽水……AMLL 垫底。
- 另有两种模式可选："按顺序优先"，以及"优先用歌曲文件自带的歌词"。

### 5.6 先上屏、后定案

首轮里每有一个源回话，就整批重新打分，然后分两种情况上屏（`Engine/earlylyrics.go`）：

- **立即上屏**：冠军"可信"——没有扣分项、有逐字、标题满分、时长吻合，而且同源已经回话。
- **宽限后上屏**：第一份可用候选到达 2s 后，按手上最好的、没有扣分项的那份上屏。

之后如果换成了别的源、但屏上看不出差别，就保留原来那份（`Engine/provisionallyrics.go`）。

### 5.7 持久化与重评

- 缓存永久保留，每一条都记着打分版本，当前是 **33**（`Engine/match.go:569`）。
- 规则升版后，这首歌下次播放时在后台重评。每个版本最多 3 次，两次至少间隔 1 小时。
- 能不能换掉现有歌词，由 `rescoreKeepsLyrics` 裁决：会丢逐字、新冠军不更高、屏上没有差别，这三种情况都保留现有歌词。

### 5.8 用户覆盖

- **`manual_lyrics`**：手改正文时写入，所有自动路径一票否决。
- **手动采纳的候选**：只有打开 `manualPickLocksLyrics`，才会同样锁定。这个开关**默认关**，所以默认情况下，手动采纳的歌词仍可能被重评换掉。
- **时间轴偏移**：设过偏移的歌会被 pin 住，不再重评或重试。
- **按播放器的备用版本**：在某个播放器里播放时，可以改用它自家源的版本（`Core/Lyrics/PlayerLyricsVersion.swift`）。
- **可解释性**：每次决策的各候选 `score_terms` 都会存档，在歌词管理的决策面板里展示。

---

## 6. 对重写有直接影响的事实

1. **Apple Music 实测参数**：窗口的各项效果参数是对着 Apple Music 录屏和截图拟合的，包括 `KaraokeLift`、`LyricsWordEmphasis`、`LyricsLineStagger`、`LyricsWindowDepth`、`AMBackdrop`。即使新管线完全不复用这套动画参数，它们也可以当作 **AM 原生行为的对照基准**，用于验收新管线是否更接近原生。
2. **不能丢的边界处理**：现有引擎已经处理过一批格式和数据边界——KRC 相对偏移、QRC 词内括号、空白词条、负偏移、乱码、实体、署名行、烘焙进正文的译文、逐字残片、时间轴整体平移。新的聚合管线如果从头写，这些都要重新覆盖。`Engine/*_test.go` 和 `Engine/testdata/lyricsgolden` 里的金标回放可以当回归用例。
3. **跨语言元数据**：现有的兼容手段有歌手别名学习、别名轮、三角校验（标题、专辑、时长）、繁转简搜索词，正好对应"系统给的是英文歌手名"这类问题，可作为新管线身份匹配一步的参考。
4. **悬浮窗渲染器的影响面**：悬浮窗那套单行渲染器同时被灵动岛、迷你歌词窗、菜单栏面板、触控栏复用。统一管线时，要决定这些展示面是一起迁过去，还是继续留在旧渲染器上。
5. **现有缓存只有 YRC 语法**：新管线改用 TTML 作为统一存储后，需要一条从旧缓存到 TTML 的迁移路径，或者让两套并存。

## 7. 已核实的不一致与遗留

- `App/PlaybackCoordinator.swift:204-208`、`Core/Models/LyricsWindowBackground.swift:15-16`：注释还在描述旧的"lighten 混合 + 三区域光斑"背景，和现行的 `AMBackdrop` 不符。
- `App/UI/LyricsOverlayView.swift:24`、`App/UI/WordKaraokeGradient.swift:5-35`：注释描述的是已删除的 30Hz TimelineView 填色。
- `AMBackdrop.layers[2].darken` 是死数据：烘焙只用到 `layers[0]` 和 `layers[1]`，第三份副本复用第二份的位图。
- `Engine/match.go:782` 的注释只列了 5 个同源，实际映射表（`Engine/players_generated.go:210` 起）有十几个播放器。
- `Core/Lyrics/LyricsDecisionAnalysis.swift:126` 的 `vetoKinds` 缺 `garbledText` 和 `nativeSourceYield`。后果只是决策面板不会把这两项称为"决定性差异"。
