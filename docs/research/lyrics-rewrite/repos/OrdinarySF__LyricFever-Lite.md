# OrdinarySF/LyricFever-Lite 研究笔记

> 依据：浅克隆静态阅读，没有构建、运行 App 或调用任何接口。
> 标注：**[码]** = 已在源码中逐行核实；**[推]** = 根据代码结构或注释推断，未实测；**[未]** = 无法确定。
> 行号均指下文 SHA；permalink 前缀 `https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/`。
> 路径简写：`S/` = `SpotifyLyricsInMenubar/`。

---

## 1. 基本信息

| 项 | 内容 |
|---|---|
| URL | https://github.com/OrdinarySF/LyricFever-Lite |
| SHA | `61d414c387c0b39818904bb8d4cc29a771436b66` |
| 最近提交 | 2025-07-26 22:17 +0800，"chore: bump version to 3.0.1"（浅克隆只看到这一个提交）；`MARKETING_VERSION = 3.0.1` |
| 许可证 | MIT，Copyright 2024 Avi Wadhwa |
| 技术栈 | SwiftUI（`MenuBarExtra`、`Window`，外加自写 `NSPanel` 宿主）、ScriptingBridge、CoreData、Swift Concurrency。**唯一的 Metal 代码**是一个 SwiftUI `[[stitchable]]` 着色器，经 `.colorEffect` 调用。依赖 Sparkle、Amplitude（统计）、SDWebImageSwiftUI、ColorKit-macOS（k-means 取主色）、StringMetric、Mecab-Swift + IPADic、SwiftOTP、FontPicker、CompactSlider、LaunchAtLogin |
| 规模 | 24 个 Swift 文件共 5689 行，外加 1 个 `.metal` 58 行。`viewModel.swift` 一个文件就有 1400 行 |
| 定位 | aviwad/LyricFever 的社区分支"Lite"。三个展示面：菜单栏逐行歌词、卡拉 OK 悬浮条、全屏（README："Modeled after Apple Music's fullscreen view"）。Spotify 与 Apple Music 二选一 |
| 最低系统 | 工程设 13.0 / 13.5。全屏需要 14（`@available(macOS 14.0, *)`），翻译需要 15（Translation 框架） |

**README 与代码不符** [码]：README 说歌词来自 Spotify API，还说会用 MusicKit 把 AM 曲目经 ISRC 映射到 Spotify ID。Lite 的代码里这些都不生效了：

- `fetchNetworkLyrics` 注释写明 "Always use LRCLIB -> QQ Music -> NetEase flow"（`S/viewModel.swift:752`）；
- `generateAccessToken`、`musicToSpotifyHelper` 没有任何调用点；
- 私有 API `MRMediaRemoteGetNowPlayingInfo` 只加载、不调用（`:114,165-167`）；
- `appleMusicFetch` 只是把 `currentlyPlaying` 设成 `apple_music_<persistentID>`（`:1078-1084`）。

**许可证对 GPL-3.0 移植的含义**

- MIT 与 GPL-3.0 兼容，可以直接并入，保留版权声明和许可文本即可。
- 着色器和 `MulticolorGradient` 系列文件的文件头署名 "Alexey Vorobyov, RandomPathAinmation, 2023-09-09"。README 致谢的是 "f728743 for the mesh gradient view"。这份原始代码的许可证在仓库里没有声明 [未]。稳妥做法：按算法（公开的 Shepard 逆距离插值）自己重写，不逐行搬。

---

## 2. 渲染管线

### 2.1 架构 [码]

```
MenuBarExtra（S/SpotifyLyricsInMenubarApp.swift）
├─ label: Text(menuBarTitle)                           菜单栏逐行歌词，截断 30–60 字（默认 40）
├─ .floatingPanel(isPresented: displayKaraoke) → FloatingPanel: NSPanel → KaraokeView    卡拉 OK 条
└─ Window(id: "fullscreen") → FullscreenView                                              全屏
     ├─ 左半：封面（有歌词 550pt / 无歌词 700pt）、歌名歌手、按钮
     ├─ 右半：List + ScrollViewReader（逐行）
     └─ .background { BackgroundView → MulticolorGradient → Rectangle().colorEffect(ShaderLibrary.gradient) }
```

- **没有逐字渲染**。数据模型只有 `LyricLine { startTimeMS, words }`。

### 2.2 帧循环与时钟 [码]

- **没有逐帧时钟**，也没有 displayLink。
- **换行驱动**：`lyricUpdater`（Spotify，`S/viewModel.swift:314-353`）和 `lyricUpdaterAppleMusic`（`:1131-1171`）是同一个循环：
  1. 用 ScriptingBridge 读一次 `playerPosition`（同步 Apple Event）；
  2. 用 `upcomingIndex` 找下一行；
  3. `Task.sleep(下一行起点 − 当前时间)`；
  4. 醒来后更新 `currentlyPlayingLyricsIndex`。Spotify 包在 `withAnimation(.easeInOut(0.2))` 里，AM 用默认的 `withAnimation()`；
  5. 回到第 1 步。也就是每换一行重新对一次表。
- **偏移常量**：
  - AM 恒加 **+400ms**。注释写的是 "700"，代码是 400（`:369-371,1139-1141`）；
  - Spotify：卡拉 OK 或全屏可见时 +400ms；开了"Spotify Connect 延迟"再加 `spotifyConnectDelayCount`（默认 400，范围 300–3000，步长 100）；开了"AirPlay 延迟"则 −2000ms（`:322`）。
- **Spotify 漂移修正**：新歌开播 2s 后再发一次 `play()`，用来修 `playerPosition` 的漂移（`fixSpotifyLyricDrift`，`:306-312`）。
- **播放状态**：监听 `com.apple.Music.playerInfo` 和 `com.spotify.client.PlaybackStateChanged` 两个分布式通知，更新 `isPlaying`，再据此启停 updater（`S/SpotifyLyricsInMenubarApp.swift:282-330,518-527`）。
- **曲尾保护**：每首歌末尾追加一条假歌词，时间为 `曲长 + 5000ms`，文字是 "Now Playing: <title>"，让计时器在最后一句之后继续走（`SongObject+CoreDataClass.swift:28,47,74`）。
- **全屏背景的驱动**：每 20s 一次 `withAnimation(.easeInOut(20))`，把色点移到新的随机位置。`MulticolorGradient` 遵循 `Animatable`，SwiftUI 每帧插值 `animatableData`（色点位置加解析后的颜色），然后用 `.colorEffect` 重跑一遍着色器（`S/FullscreenView.swift:33-35,471-501`；`S/MulticolorGradient.swift:11-30`）。

### 2.3 排版与分词 [码]

- 没有分词，全部用 `Text(verbatim:)` 交给系统排版。
- 卡拉 OK 条：`lineLimit(2)`、`minimumScaleFactor(0.9)`、居中，固定 800×100，字体可选（默认粗体系统字 30pt）（`S/KaraokeView.swift:76-84,115`）。
- 全屏：正文 40pt bold，译文 33pt semibold（`S/FullscreenView.swift:280,297`）。

### 2.4 逐效果实现

| 效果 | 实现 |
|---|---|
| 逐字填色 | 无 [码] |
| 字符抬升 | 无 [码] |
| 长音、辉光 | 无 [码] |
| 换行滚动 | 全屏用 `List` 加 `ScrollViewReader.scrollTo(当前行, anchor: .center)`，包在 `withAnimation()` 里；禁止手动滚动；上下用 `LinearGradient([clear, black, clear])` 遮罩；顶底各留半屏高的 `safeAreaInset`（`S/FullscreenView.swift:286-349`）。没有逐行错开 [码]。卡拉 OK 条直接替换文字，代码里有几处被注释掉的过渡尝试 [码] |
| 景深 | 全屏当前行 opacity 1，其余 0.8，末尾假歌词 0。开了"Blur surrounding lyrics"时，非当前行 `blur(5)`（`:296-300`）。与距离无关 [码] |
| 背景 | 全屏用 Metal 着色器，见 2.5。卡拉 OK 条：专辑主色（或用户自选色，默认 `#2D3CCC`）乘以透明度（默认 50%），叠在 `NSVisualEffectView(.hudWindow, .behindWindow)` 上，圆角 16，外加 `.drawingGroup()`（`S/KaraokeView.swift:88-107`）[码] |
| 间奏点 | 无。间奏时继续显示上一行 [码] |
| 对唱、背景人声 | 无 [码] |
| 译文 | 用 Apple Translation 框架（macOS 15）在本机把整首翻译成系统首选语言。失败时，用 `NLLanguageRecognizer` 找出现 ≥3 行的非系统语言当源语言重试（`S/SpotifyLyricsInMenubarApp.swift:333-353`；`S/viewModel.swift:1217-1239`）。全屏显示在原文下方，33pt、α0.85。卡拉 OK 条可以上下两行（译文 0.9 倍字号、α0.85），也可以只显示译文。**源歌词自带的译文都没用**：QQ 的 `trans`、网易的 `tlyric` [码] |
| 罗马音 | 日语用 Mecab + IPADic 转 romaji，其他语言用 `applyingTransform(.toLatin)`。显示时**替换原文**（`S/viewModel.swift:1018-1031`）[码] |
| 对齐 | 全屏歌词 leading；卡拉 OK 居中；菜单栏单行 [码] |
| 交互 | 全屏按钮：音量 ±5、播放暂停、显示歌词、翻译、暂停动画、设置、分享；除设置和分享外都有快捷键（↓/↑、空格、H、T、A）；Esc 被拦截。卡拉 OK 条可设"鼠标经过时隐藏"。菜单里可以刷新、删除歌词，或上传本地 LRC [码] |

**性能手段**

- [码] README 称 CPU 占用 0.1%（LyricsX 是 3%），来自"每换一行才醒一次"的 sleep 驱动。
- [码] 卡拉 OK 条用 `.drawingGroup()` 把文字和背景压成一张离屏纹理。
- [码] 全屏动画可以手动暂停（界面文案写着 "saves battery"）。
- [推] 全屏背景在 20s 的动画期间，SwiftUI 每帧都会重算整屏着色器；片元里有两遍最多 8 个点的循环。

### 2.5 Metal 着色器详解（`S/Shaders/MulticolorGradientShader.metal`）[码]

**宿主方式**

- `Rectangle().colorEffect(ShaderLibrary.gradient(.boundingRect, .uniforms(uniforms)))`，用的是 macOS 14 的 SwiftUI `Shader` API。**不是 MTKView，也不是 `.layerEffect`**（`S/MulticolorGradient.swift:26-29`）。
- 函数签名：`[[stitchable]] half4 gradient(float2 position, half4 currentColor, float4 box, constant Uniforms& uniforms, int size_in_bytes)`。`.boundingRect` 传进 `box`；`Uniforms` 用 `Shader.Argument.data(Data)` 按字节整块传入（`:33-38`）。
- Swift 端的 `Uniforms` 把 8 个 `simd_float2` 和 8 个 `simd_float3` 逐个字段展开，用来对齐 Metal 侧的 `float2 points[8]; float3 colors[8];`（`S/Model/Uniforms.swift:11-62`）。[推] 按 simd 对齐算：16B 头 + 64B 点 + 128B 颜色 = 208B，两边一致。

**算法：逆距离加权插值（Shepard）**

1. `noise = hash23(float3(position / size.x, 0))`。这是 Dave Hoskins 式的哈希，常量 443.897 / 441.423 / .0973，再加 19.19（`:20-24`）。
2. `uv = (position + (sin(2π·noise.x), sin(2π·noise.y)) × uniforms.noise) / size.x`。每个像素做一个静态的 ±noise 像素抖动（默认 2px），起抖色作用，去掉色带；不随时间变化（`:35-36`）。
3. 色点坐标乘 `(1, h/w)`，两个轴都按宽度归一化，衰减因此是圆形的。
4. 权重 `c_i = 1 / (bias + |uv − p_i|^power)`，归一化后 `col = Σ c_i·color_i / Σ c_i`，输出不透明（`:42-57`）。

**参数**

- `GradientParams` 默认 bias 0.001、power 2、noise 2。
- 全屏 `BackgroundView` 实际用 **bias 0.002、power 2.5、noise 2**（`S/FullscreenView.swift:476-479`）。
- 最多 8 个点；实际点数等于 ColorKit 提取出的主色数。

**颜色**（`S/FullscreenView.swift:407-419,445-467`）

- 用 ColorKit 的 `NSImage.dominantColors(with: .best, algorithm: .kMeansClustering)` 取主色；Spotify 封面的结果再按饱和度降序排。
- `adjustedColor`：亮度 −0.2（下限 0.1）；饱和度 <0.9 时乘 3（下限 0.1）。
- 默认两色：(33,69,152) 和 (218,62,136)。

**动画**

- 每 20s（`animationDuration`）给每种颜色在 `[0,1)²` 里随机一个新位置，`easeInOut(20s)` 移过去。
- 颜色变化时用 `easeInOut(10s)` 迁移。
- `ColorSpots` 实现了 `VectorArithmetic`，前后点数不同时缺的补零（`S/Model/ColorStop.swift:87-116`）。
- 可以一键暂停。

**封面来源**：AM 用 ScriptingBridge 的 `artworks().first.data`；Spotify 用 `artworkUrl`；都没有时，用 MusicBrainz 搜 release，再去 Cover Art Archive 取图。

[推] 这是"调色板网格渐变"，不是"封面内容模糊"：画面里看不到封面的形状和纹理，只有 2–8 个色块之间的平滑过渡。

---

## 3. 歌词解析与处理

### 3.1 支持格式 [码]

只支持逐行 LRC，而且有三套互不相同的解析器：

| 解析器 | 用于 | 要点 |
|---|---|---|
| `LRCLyrics.decodeLyrics` | LRCLIB | 正则 `\[(\d{2}:\d{2}\.\d{2})\]\s*(.*)`，只认两位小数（`S/lyricJsonStruct.swift:145-164`） |
| `QQMusicAPI.parseLRCLyrics` | QQ 音乐 | 正则 `\[(\d+):(\d+)\.(\d+)\]`，毫秒 = 小数部分 × 10（`S/QQMusicAPI.swift:181-224`）。[推] 默认是两位小数；遇到三位小数会放大 10 倍 |
| `LyricsParser`（改自 SpotlightLyrics） | 网易 LRC、本地 LRC | 支持一行多个时间标签和 `[offset:]`。取方括号内容时 `endIndex = closureIndex − 1`，再用半开区间，**会丢掉 `]` 前的最后一个字符**（`S/LyricsParser/LyricsParser.swift:137-139`）。[推] 例如 `[00:12.34]` 会解析成 12.3s，两位小数时最多早 90ms |

- Spotify JSON 的解码路径还在：`SongObject.init(from:)` 读 `lines[].startTimeMs`，要求 `syncType == "LINE_SYNCED"`。但 Lite 已经不再请求 Spotify。
- 不支持任何逐字格式（YRC / QRC / KRC / TTML / 增强 LRC）。网易响应里的 `yrc`、`klyric` 字段声明了，但没有用（`S/lyricJsonStruct.swift`，`NetEaseLyrics`）。

### 3.2 内部数据模型 [码]

- `LyricLine { startTimeMS: TimeInterval（毫秒）, words: String, id: UUID }`（`S/lyricJsonStruct.swift:18-38`）。
- 两个派生数组按下标和原文对齐：`translatedLyric: [String]`、`romanizedLyrics: [String]`。
- CoreData（`S/Lyrics.xcdatamodeld`）：
  - `SongObject { id, title, language, downloadDate, lyricsWords: [String], lyricsTimestamps: [Double] }`，两个数组是 Transformable；
  - `IDToColor { id, songColor: Int32 }`，卡拉 OK 背景色；
  - `PersistentIDToSpotify`，Lite 没有用。

### 3.3 时间轴修正与归一化 [码]

- 去掉空行；末尾追加 +5000ms 的假行（见 2.2）。
- 首次运行做一次迁移：旧缓存最后一个时间戳 +5000，并删掉空行（`S/viewModel.swift:222-262`）。
- 网易会给每首歌都返回一份"只有歌名、歌手、作曲，全在 0.0"的假歌词，这种直接丢弃（`:857`）。
- LRCLIB 响应不到 100 字节视为没有歌词（`:907`）。
- 除此之外没有任何归一化。

### 3.4 歌词来源、获取、选择、合并 [码]（`S/viewModel.swift:589-997`）

- **顺序固定、先到先得**：CoreData 缓存 → LRCLIB → QQ 音乐 → 网易云。第一个非空的结果直接返回，没有打分，也没有合并。
- **LRCLIB**：`GET https://lrclib.net/api/get?artist_name&track_name&album_name`，精确匹配，不带 duration（`:897`）。[推] LRCLIB 文档里 duration 是必填参数，缺了可能匹配失败。
- **QQ 音乐**（`S/QQMusicAPI.swift:50-178`）：
  1. 搜索 `c.y.qq.com/soso/fcgi-bin/client_search_cp?w=<歌名 歌手>&n=5`；
  2. 在前 5 条里取第一个"歌手互相包含、或 Levenshtein 相似度 >0.7"的；都不满足就取第 1 条。**不校验歌名，也不校验时长**；
  3. 用 `fcg_query_lyric_new.fcg?songmid&nobase64=1` 取歌词；JSON 解析失败时试 GB18030 解码；
  4. 响应里的 `trans` 字段解码了，但没有用。
- **网易云**（`S/viewModel.swift:786-886`）：
  1. 经第三方代理 `neteasecloudmusicapi-ten-wine.vercel.app`，`/search?keywords=<歌名 歌手>&limit=1`，只取第 1 条；
  2. 歌名、歌手、专辑三项各自判断"相似度 >0.75 或互相包含"；
  3. 歌名含 CJK 统一汉字的"中文歌"满足 1 项即可，其他需要 2 项（`:809-847`）；
  4. 通过后用 `/lyric?id` 取歌词。
- **没有时长过滤**：QQ 返回了 `interval`、网易返回了 `duration`，都没用。

### 3.5 元数据匹配（含跨语言）[码]

- 直接用播放器给的歌名、歌手、专辑，没有繁简归一，也没有别名。
- 唯一的宽松处理是网易对中文歌只要求 3 项中的 1 项。
- [推] 遇到跨语言（英文歌手名对中文曲库）时，基本只能靠 QQ"取第 1 条"兜底，错配风险高。

### 3.6 缓存与存储 [码]

- CoreData（SQLite）按曲目 ID 永久缓存。曲目 ID 是 Spotify ID，或 `apple_music_<persistentID>`。
- 菜单里的"Delete Lyrics"会清空这一条。
- 没有 TTL，也没有重评机制。

---

## 4. 与 Apple Music 原生的接近程度

**证据**

- README："Fullscreen Mode (Modeled after Apple Music's fullscreen view)"。
- 全屏布局是封面在左、歌词在右，周围行模糊，彩色动态背景。
- 没有任何拟合数据，也没有提到 AM 参数的注释。

**与基准对照**

| 项 | AM 基准（`00-baseline.md` §2） | LyricFever-Lite |
|---|---|---|
| 逐字填色、抬升、长音辉光 | 有，参数见基线 | 无 |
| 换行滚动 | 逐行弹簧 0.62 / ζ0.84，每 3em 错开 50ms | `scrollTo(.center)` 加默认动画，整列一起走 |
| 锚点 | 37% | 居中 |
| 景深 | 透明度、模糊都按距离分档 | 当前 1 / 其余 0.8，模糊 0 或 5 |
| 背景 | 封面内容：三份旋转副本、先合成后大半径模糊、色彩矩阵加 LUT | 2–8 个主色的逆距离网格渐变，20s 随机游走 |
| 间奏点、对唱、背景人声 | 有 | 无 |

**评分：2 / 5**

只有布局（封面左、歌词右）和"彩色背景 + 周围行模糊"的氛围接近 AM。AM 的核心手感——逐字填色、抬升、逐行弹簧、按距离的景深、基于封面的背景——一项都没有。

---

## 5. 与 Lyrimuse 现有管线的对比

### 5.1 渲染

| 项 | LyricFever-Lite | Lyrimuse 现状 |
|---|---|---|
| 时钟 | 每换一行读一次 AppleScript 位置，加常数偏移，sleep 到下一行 | 进度锚点外推（含速率）；`nextChangeMs` 调度；250ms 重装阈值 |
| 悬浮窗 | NSPanel 圆角卡片：主色或自选色加 hudWindow 毛玻璃，单行或两行静态文字，居中 | 两格卡片，逐字硬边填色，长句跟读滚动，描边，8 套主题 |
| 窗口 | 全屏 List，逐行，模糊 0 / 5 | 逐字 CALayer 列表，抬升、长音、波浪滚动、景深、AMBackdrop |
| 背景 | 主色网格渐变（Metal 着色器） | 封面烘焙三层慢转 |
| 菜单栏 | 截断的单行文字 | 单行图层渲染器（与悬浮窗共用） |
| 译文 | 本机 Translation 框架机翻 | 源歌词自带译文，按内容键配对 |
| 罗马音 | Mecab（日）或 `.toLatin`，替换原文 | 多语种本地罗马音模块，作为副行 |

### 5.2 聚合

| 步骤 | LyricFever-Lite | Lyrimuse 现状 |
|---|---|---|
| 源 | 3 个（LRCLIB / QQ / 网易代理），按顺序先到先得 | 16 个并发，细分打分 |
| 格式 | 只有逐行 LRC，三套解析器，其中两套有截断或精度问题 | 逐字 YRC 语法加逐行 LRC，大量边界处理 |
| 匹配 | Levenshtein 0.7 / 0.75 加子串；中文歌 1/3 条件 | 标题归一后相等、歌手匹配、源时长、三角校验 |
| 时长 | 不用 | 时长分、overshoot、硬拒 |
| 缓存 | CoreData 永久，不重评 | 永久缓存，带打分版本，可后台重评 |

结论：在渲染和聚合上，Lyrimuse 都全面领先。这个仓库可借鉴的只有零星技术点（见 §6）。

---

## 6. 可移植性

| 内容 | 价值 | 工作量 | 备注 |
|---|---|---|---|
| IDW 网格渐变着色器（≤8 点，`1/(bias + d^power)`，bias 0.002、power 2.5） | 中低：适合"无封面"或低功耗时的兜底背景；也可以给悬浮窗的漫射辉光着色 | 0.5 人日：改写成普通 MTL 片元着色器，uniform buffer 布局照旧 | 不是 AM 观感，不能当主背景 |
| `hash23` 静态抖色（±2px 位置抖动） | 中：8bit 表面上做大半径模糊背景时，可以压住色带，AM 风格背景正需要 | 0.1 人日 | 在 Metal 里更常见的做法是在最终颜色上加蓝噪声或哈希噪声 ±0.5/255；思路相同 |
| SwiftUI `.colorEffect` 加 `Animatable` uniform 的宿主方式 | 低：Lyrimuse 目标是 macOS 14，可以直接用在设置预览之类的小处；主窗口计划用 MTKView / CAMetalLayer，用不上 | — | — |
| Apple Translation（macOS 15）整首机翻兜底 | 中：所有源都没有译文时的可选功能 | App 侧约 1 人日 | 结果因用户语言而异，不应写进按歌曲合成的 TTML 主体；要么只在运行时用，要么作为带 `xml:lang` 和来源标记的独立译文轨 |
| Mecab + IPADic 转 romaji | 低 | — | 体积大；Lyrimuse 已有本地罗马音模块 |
| "曲尾追加 +5s 假行" | 低 | — | Lyrimuse 的调度不需要 |

**不建议移植**：三套 LRC 解析器（截断和精度问题）；先到先得的源链；每行一次 AppleScript 对表加常数 +400ms；第三方网易代理（隐私和可用性风险）。

**许可证**：MIT，保留版权和许可声明即可。着色器原始作者（Alexey Vorobyov / f728743）的许可证在仓库里没写，建议按算法重写。

---

## 7. 关键代码索引

| 位置 | 内容 | permalink |
|---|---|---|
| `S/Shaders/MulticolorGradientShader.metal:11-18` | `Uniforms`（8 点 8 色） | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/Shaders/MulticolorGradientShader.metal#L11 |
| `S/Shaders/MulticolorGradientShader.metal:20-24` | `hash23` | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/Shaders/MulticolorGradientShader.metal#L20 |
| `S/Shaders/MulticolorGradientShader.metal:27-58` | `[[stitchable]] gradient`：抖动、IDW、归一化 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/Shaders/MulticolorGradientShader.metal#L27 |
| `S/MulticolorGradient.swift:11-38` | `Animatable` 视图，`.colorEffect`，`.data` 传参 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/MulticolorGradient.swift#L11 |
| `S/Model/Uniforms.swift:11-62` | Swift 端 uniform 布局 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/Model/Uniforms.swift#L11 |
| `S/Model/ColorStop.swift:15-116` | 色点可动画化、`VectorArithmetic` | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/Model/ColorStop.swift#L15 |
| `S/FullscreenView.swift:269-349` | 全屏歌词：List、opacity 0.8、blur 5、`scrollTo(.center)`、遮罩 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/FullscreenView.swift#L269 |
| `S/FullscreenView.swift:407-467` | 封面主色提取与调色 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/FullscreenView.swift#L407 |
| `S/FullscreenView.swift:471-510` | `BackgroundView`：20s 随机游走，bias / power / noise | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/FullscreenView.swift#L471 |
| `S/KaraokeView.swift:36-118` | 卡拉 OK 条 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/KaraokeView.swift#L36 |
| `S/FloatingPanel.swift:101-158` | NSPanel：非激活、`.mainMenu` 层级、所有空间、无阴影 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/FloatingPanel.swift#L101 |
| `S/FloatingPanel.swift:195-234` | 淡入淡出（淡出 0.1s）；位置在屏幕底 1/5 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/FloatingPanel.swift#L195 |
| `S/viewModel.swift:276-300` | `upcomingIndex` | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/viewModel.swift#L276 |
| `S/viewModel.swift:306-353` | Spotify 漂移修正；sleep 驱动；各项偏移 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/viewModel.swift#L306 |
| `S/viewModel.swift:744-784` | 源链：LRCLIB → QQ → 网易 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/viewModel.swift#L744 |
| `S/viewModel.swift:786-886` | 网易代理与相似度条件 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/viewModel.swift#L786 |
| `S/viewModel.swift:888-949` | LRCLIB `/api/get` | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/viewModel.swift#L888 |
| `S/viewModel.swift:1018-1031` | 罗马音（Mecab / `.toLatin`） | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/viewModel.swift#L1018 |
| `S/viewModel.swift:1131-1171` | AM 换行驱动，+400ms | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/viewModel.swift#L1131 |
| `S/viewModel.swift:1217-1239` | 翻译失败时识别源语言 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/viewModel.swift#L1217 |
| `S/QQMusicAPI.swift:50-224` | QQ 搜索、取词、LRC 解析（×10） | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/QQMusicAPI.swift#L50 |
| `S/LyricsParser/LyricsParser.swift:129-171` | LRC 解析（丢 `]` 前末字符） | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/LyricsParser/LyricsParser.swift#L129 |
| `S/lyricJsonStruct.swift:145-164` | LRCLIB 解析（只认两位小数） | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/lyricJsonStruct.swift#L145 |
| `SongObject+CoreDataClass.swift:18-82` | 落库，+5000ms 假行 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SongObject+CoreDataClass.swift#L18 |
| `S/Lyrics.xcdatamodeld/Lyrics.xcdatamodel/contents:3-30` | CoreData 实体 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/Lyrics.xcdatamodeld/Lyrics.xcdatamodel/contents#L3 |
| `S/SpotifyLyricsInMenubarApp.swift:282-330` | 播放器通知 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/SpotifyLyricsInMenubarApp.swift#L282 |
| `S/SpotifyLyricsInMenubarApp.swift:333-353` | `translationTask` | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/SpotifyLyricsInMenubarApp.swift#L333 |
| `S/SpotifyLyricsInMenubarApp.swift:658-696` | 菜单栏标题优先级 | https://github.com/OrdinarySF/LyricFever-Lite/blob/61d414c387c0b39818904bb8d4cc29a771436b66/SpotifyLyricsInMenubar/SpotifyLyricsInMenubarApp.swift#L658 |

---

## 8. 未能确定

- 着色器原始来源（Alexey Vorobyov / f728743）的许可证 [未]。
- LRCLIB `/api/get` 不带 duration 时的实际命中率 [推]。
- macOS 14+ 上 `withAnimation()` 默认动画的确切曲线；代码没有指定参数 [未]。
- AM 的 +400ms 补的是 AppleScript 位置的滞后，还是 LRC 普遍偏早：代码注释前后矛盾（写 700，实际 400）[未]。
- 全屏背景在动画期间的实际 GPU 和功耗开销 [未]。
