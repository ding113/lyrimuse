# yzysiu777/lyricx 研究笔记

> 依据：浅克隆静态阅读，没有构建、运行 App 或调用任何接口。
> 标注：**[码]** = 已在源码中逐行核实；**[推]** = 根据代码结构或注释推断，未实测；**[未]** = 无法确定。
> 行号均指下文 SHA；permalink 前缀 `https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/`。
> 路径简写：`Stage/` = `LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/`，`LK/` = `LyricsKit/Sources/`，`MP/` = `MusicPlayer/Sources/`，`App/` = `LyricsX/LyricsX/`。

---

## 1. 基本信息

| 项 | 内容 |
|---|---|
| URL | https://github.com/yzysiu777/lyricx |
| SHA | `b0870ca0830e49b776586e16782649a3b1a21947` |
| 最近提交 | 2026-10-28 20:16 −0700，"发布 1.0.1"（浅克隆只看到这一个提交） |
| 许可证 | MPL-2.0。根目录、`LyricsKit/`、`LyricsX/`、`MusicPlayer/` 各有一份 LICENSE |
| 技术栈 | Swift。AppKit 外壳，歌词窗口全部用 SwiftUI 写。Objective-C 只在 MusicPlayer 包里，负责 ScriptingBridge 播放器适配。依赖 OpenCC、Regex、CryptoSwift、Sparkle；MusicKit 只给"原名还原"插件用 |
| 规模 | Swift 文件 187 个，其中 31 个是 `LyricsX/swift-syntax/` 下的聚合桩，去掉后 156 个；ObjC .m/.h 27 个。去掉 swift-syntax 后 Swift 加 ObjC 共约 2.27 万行。新歌词窗口只有 `Stage/` 下 4 个文件，共 1698 行 |
| 定位 | LyricsX 的个人精简分支，只支持 Apple Music。去掉了桌面歌词、菜单栏滚动和触控栏。新增仿 AM 的 SwiftUI 歌词窗（歌词模式和欣赏模式）。LyricsKit 增加了 AMLL TTML DB、酷我、咪咕、Deezer 四个源，以及"是不是这首歌"闸门和来源可信度排序 |
| 上游 | 据 README：LyricsX `d893275`（2026-10-27）、LyricsKit develop `ffd68cc`（2026-08-29）、MusicPlayer `ced0ac7`（2026-06-21）。浅克隆无法核对这三个哈希 [未] |
| 最低系统 | macOS 14（README）。Stage 用到 `onKeyPress`、`.onChange(of:){_,_ in}`，与之相符 [码] |

**许可证对 GPL-3.0 移植的含义**

- MPL-2.0 是文件级弱 copyleft。按 §3.3，MPL 文件可以和 GPL 代码组成 Larger Work，并按 GPL-3.0 分发（GPL-3.0 属于 Secondary License）。前提是源文件没有 Exhibit B "Incompatible With Secondary Licenses" 声明。本仓库源码里没有这条声明 [码]：grep 只在 LICENSE 正文的模板文字里命中 4 处。
- 如果原样或改写后搬进 Lyrimuse：被搬的文件要保留 MPL 声明和来源说明；对这些文件的修改要按 MPL 提供源码（同时也可以按 GPL）。这些文件此后仍可被他人单独按 MPL 取用。
- 如果只参考算法、自己重写（尤其是改成 Go），不受 MPL 约束。像 0.62/0.86 这样的常量本身不构成作品。

---

## 2. 渲染管线

### 2.1 架构 [码]

```
LyricsStageWindowController（App/LyricsHUD/LyricsHUDViewController.swift:171）
└─ NSWindow（.titled .closable .miniaturizable .fullSizeContentView；不可缩放；透明标题栏；背景黑）
   └─ NSHostingView(StageRootView(model: StageModel))                         :202
      └─ ZStack（强制深色）
         ├─ StageBackdrop       30fps TimelineView：三层旋转封面 → .blur(36) → 压暗渐变
         ├─ LyricsModeView      StageHeader + StageLyricsColumn（每行 .offset(y:)，自己算位置）
         │    └─ StageLyricLine ×N
         │         └─ 活动行：TimelineView(.animation) → KaraokeWords(FlowLayout) → KaraokeWord ×M
         ├─ CoverModeView       大封面 + CoverLyrics（当前句 + 下一句）
         └─ toast
```

- 没有手写 CALayer，没有 Metal，也没有 CoreText 直绘。所有效果都是 SwiftUI 修饰器：`mask`、`offset`、`scaleEffect`、`blur`、`shadow`、`blendMode`。
- 数据方向是单向的：App 把 LyricsKit 的 `Lyrics` 转成 `[StageLine]`（`StageModel.makeLines`），界面只读 `StageModel`。
- 旧的 `LyricsHUDViewController`（`ScrollLyricsView`，NSTextView 一系）代码还在，但 `AppDelegate.lyricsHUD` 已经指向新的 `LyricsStageWindowController`（`App/Component/AppDelegate.swift:28`）。桌面歌词、菜单栏歌词、触控栏在启动时被强制关掉（`AppDelegate.swift:39-41`）。

### 2.2 帧循环与时钟 [码]

- **时钟**：`timeProvider = { selectedPlayer.playbackTime + adjustedTimeDelay }`（`LyricsHUDViewController.swift:230-232`）。其中 `adjustedTimeDelay = (歌词 [offset:] + 全局偏移) / 1000`（`App/Utility/Extension.swift:210-216`）。
- **外推**：播放中的状态存成"开始时刻" `startTime = now − position`，`playbackTime = −startTime.timeIntervalSinceNow`（`MP/LXMusicPlayer/LXPlayerState.m:156-158`）。所以读时间**不发 Apple Event**，也**不考虑播放速率**。
- **锚点来源**：
  - 监听分布式通知 `com.apple.iTunes.playerInfo`（`MP/LXMusicPlayer/Players/LXPlayerAppleMusic.m:56`）；
  - 每 1s 轮询一次 `updatePlayerState`（`App/Component/SelectedPlayer.swift:14,56-64`），读 ScriptingBridge 的 `app.playerPosition` 和 `app.playerState`（`LXPlayerAppleMusic.m:36-38`）；
  - 预计曲终时再刷新一次（`rescheduleNextTrackUpdating`，`MP/LXMusicPlayer/LXScriptingMusicPlayer.m:98-106`）。
- **1.5s 容差**：新状态和旧状态相差不到 1.5s 时不替换（`setPlayerState:tolerate:1.5`，`LXPlayerAppleMusic.m:84,98`；`LXScriptingMusicPlayer.m:88-92`）。[推] 也就是说，1.5s 以内的锚点误差会一直留着，不做细调。
- **当前行**：`StageModel` 自带 20Hz 的 `Timer`（`.common` 模式）调用 `tick()`，二分查找最后一个 `start <= time` 的行，值变了才发布 `currentIndex`（`Stage/StageModel.swift:208-222,273-290`）。[推] 换行最多晚 50ms。
- **逐帧部分**：只有两处包在 `TimelineView(.animation)` 里、每帧调用 `model.now()` 重算：活动行的逐字区（`Stage/StageLyricsView.swift:190-196`）和间奏圆点（`Stage/StageComponents.swift:206-207`）。非活动行没有逐帧工作。
- **其他节拍**：背景 `TimelineView(.animation(minimumInterval: 1/30, paused: !isPlaying))`，30fps，暂停时冻结（`StageComponents.swift:19`）；进度条 `TimelineView(.periodic(by: 0.25))`，4Hz（`:293`）。
- **滚动**：靠 SwiftUI 对 `currentIndex` 的隐式动画（见 2.4.4），不是显式 CA 动画。

### 2.3 排版与分词（含 CJK）[码]

- **词单位 `StageWord`**：一组 `StageSyllable` 加一个 `trailingSpace` 标志。英文按空格成词。**中日韩字符各自单独成词**，判断范围包括 CJK 标点 U+3000–303F、全角 U+FF00–FFEF 和谚文（`Stage/StageModel.swift:370-380,445-494`）。
- 一个音节里若含空格（多见于逐行数据转来的情况），会按空格再拆，时间按字符数线性插值（`timeAt(offset)`，`:459-461`）。
- 两个音节之间没有计时的字符（通常是空格）并入前一个音节（`:403-411`）。
- **折行**：自写 `FlowLayout: Layout`，按词贪心折行。词后的空格不画出来，改用 `WordGap` 这个 layoutValue 表示间距，宽 `0.28·fs`；行尾间距不计入行宽。行距 `0.1·fs`。支持 leading / center / trailing（`StageComponents.swift:62-127,138-147`）。
- [推] 没有避头尾：CJK 标点是独立的词，可能被折到行首。也没有 RTL 处理。
- **字体与字号**：一律 `Font.system(size: fs, weight: .bold)`。`fs = min(36, max(13, min(宽×0.056, 高×0.066))) × 倍率`，倍率可选 0.85 / 1 / 1.18（`Stage/StageRootView.swift:130-133`）。

### 2.4 逐效果实现

#### 2.4.1 逐字填色 [码]（`StageComponents.swift:150-196`）

- 底字是白色 α0.36（活动行）。上面叠一层纯白字，用 `LinearGradient` 做 mask。
- mask 的算法：`edge = 0.12`，`a = p × 1.12 − 0.12`，渐变色标为 `[黑 @ max(0,a), 透明 @ min(1, max(0, a+0.12))]`，方向从 leading 到 trailing。也就是**单侧软边，宽度占词宽的 12%**，p=1 时完全点亮。
- 进度 `p = StageWord.progress(at:)`：把各音节的进度**按字符数加权**累加，音节内部是线性的（`StageModel.swift:71-89`）。
- [推] mask 定义在"词宽"空间，进度却在"字符数"空间，字宽不一致时两者不完全对应。
- 只有活动行有填色。非活动行传 `time = nil`，显示纯白，靠整行的透明度压暗。

#### 2.4.2 字符抬升 [码]

- `lift = −fs × 0.045 × easeOutCubic(p)`，其中 `easeOutCubic(x) = 1 − (1−x)³`（`StageComponents.swift:163,195`）。
- 幅度 0.045em。时长**等于这个词自己的演唱时长**，不是固定时长，也不是弹簧。
- 唱完的词保持抬起，直到这一行不再是活动行。换行后这一行改走 `time = nil` 分支，lift 变成 0。
- [推] `if isActive { TimelineView{…} } else { KaraokeWords(time: nil) }` 两个分支的视图类型不同，SwiftUI 会当成两个视图。所以换行时抬升和填色是直接切掉的（伴随默认的淡入淡出过渡），不会动画落回。

#### 2.4.3 长音强调与辉光 [码]（`StageComponents.swift:159-178`）

- **触发条件**：词时长 `≥ 1.0s` 且 `text.count ≤ 6`。**不排除 CJK**，一个汉字唱满 1s 也会触发；没有字母数下限。
- **包络**：`sing = sin(π·p)`，对称，词中点最强，词尾归零。
- **放大**：`scaleEffect(1 + 0.05·sing, anchor: .bottom)`。整词一起放大，峰值 5%，没有逐字形错开。
- **辉光**：`.shadow(color: 白 α(0.55·sing), radius: fs × 0.25 × sing)`，是 SwiftUI 的运行时阴影。
- 没有额外上浮，只有 2.4.2 那条通用抬升。

#### 2.4.4 换行滚动 [码]（`Stage/StageLyricsView.swift:8-105`）

- **不用 ScrollView**。每行用 `.offset(y: ys[i] + base)` 定位，`base = 锚点 − ys[current]`。锚点在视图高度的 **30%** 处，紧凑窗（宽或高 <380）是 36%（`StageRootView.swift:99`）。首句开始前，`ys[current]` 取 `−0.6·fs`。
- **行高**：行距 `0.42·fs`。先估算：正文 `1.6·fs`，有译文加 `0.8·fs`，有背景人声再加 `0.8·fs`，间奏行 `0.9·fs`。再用 `PreferenceKey` 回填真实高度。
- **弹簧**：`.spring(response: 0.62, dampingFraction: 0.86).delay(d)`，绑定 `value: currentIndex`。
- **逐行错开**：`d = min(i − current, 8) × 0.042s`，**只作用于当前行以下的行**；当前行及以上 d = 0。最大 0.336s。
- **视口外裁剪**：`y` 不在 `(−0.8h, 1.8h)` 内的行设 opacity = 0，但仍留在视图树里。
- **上下渐隐 mask**：`[透明 @0, 黑 @0.1, 黑 @0.8, 透明 @1]`。
- **没有降级分支**：没有"跳太多行就整页滚动"之类的处理；也没有减弱动态效果支持（全仓 grep `reduceMotion` 无结果）。

#### 2.4.5 景深 [码]（`StageLyricsView.swift:176-183`）

- **不透明度**：活动行 1；上方（已唱）**0.3**；下方 **0.36**。与距离无关。
- **缩放**：非活动行 `scaleEffect(0.955, anchor: .leading)`。
- **模糊**：`blur(radius: min(|d|, 5) × 0.75)`，单位是点，不随字号变，上限 3.75pt。鼠标在歌词列上、或正在手动滚动时，**所有行**都取消模糊（`blurEnabled`，`:24,72`）；切换用 `easeOut 0.4s`。
- **活动态切换**：`spring(response: 0.55, dampingFraction: 0.82)`。

#### 2.4.6 背景 [码]（`StageComponents.swift:8-58`；`StageModel.swift:501-562`）

**预处理**：在 `setArtwork` 里主线程同步执行，只做一次。

1. 封面缩到长边 **160px**；
2. `clampedToExtent().applyingGaussianBlur(σ = 14)`；
3. `CIColorControls`：饱和度 1.7、亮度 −0.04、对比度 1.05；
4. 裁回原范围。

**运行时**：黑底上叠三份同一张预模糊图。边长 `side = 2.1 × 视图对角线`，保证边缘永远不会进画面。

| 层 | 边长 | 旋转（°/s，初相） | 平移漂移（占视图宽/高） | 混合 |
|---|---|---|---|---|
| 1 | 1.0·side | `+5t` | `(sin(t/13)·0.18, cos(t/17)·0.14)` | 普通 |
| 2 | 0.8·side | `−7t + 120°` | `(cos(t/11)·0.22, sin(t/9)·0.20)` | `.screen`，α0.75 |
| 3 | 0.6·side | `+3t + 240°` | `(sin(t/19+2)·0.25, cos(t/15+1)·0.22)` | 普通，α0.55 |

- 旋转周期约为 72s / 51s / 120s。
- 三层合成后再整体 `.blur(radius: 36)`。也就是**先合成、后模糊**，顺序与基线里记录的 AM 做法一致；但运行时半径小，预模糊图分辨率也低。
- 最上面压一层黑色渐变，α 从上到下依次是 `0.22 → 0.32 → 0.48`。
- **没有封面时**：画 `LinearGradient(palette.colors)`。调色板从 10×10 缩略图里取：按 `s × (1 − |b − 0.6|)` 排序，挑 3 个色相差 >0.08 或亮度差 >0.3 的颜色（`StageModel.swift:524-556`）。
- **换歌过渡**：`backdropImage` 的赋值包在 `withAnimation(.easeInOut(duration: 0.8))` 里，两个分支各带 `.transition(.opacity)`。[推] 只有"有图↔无图"切换时会交叉淡化。图 A 换图 B 时视图身份不变，`Image` 内容又不可插值，所以大概率是**瞬切**。
- **封面晚到**：同一首歌在 1、2.5、5、10s 后重取。到 2.5s 仍没有封面时，用 iTunes Search API 依次查 cn、us、jp 区，取 600×600 的图（`LyricsHUDViewController.swift:310-323,365-388`）。

#### 2.4.7 间奏点 [码]

- **生成**：相邻两行间隔 `≥ 6s` 时插入一条 `kind = .interlude` 的伪行，`end = 下一行起点 − 0.25s`（`StageModel.swift:307-311`）。第一句之前也算，从 0 起。
- **绘制**（`StageComponents.swift:200-226`）：
  - 三颗圆点，直径 `0.34·fs`，间距 `0.28·fs`；
  - 第 i 颗的亮度 `0.28 + 0.72 × clamp(3p − i)`，即逐颗点亮；
  - 整体呼吸 `1 + 0.07 × sin(3.2t)`；
  - 最后 0.5s 用 `tail` 同时缩小并淡出；
  - 出现时 `.scale(0.3, anchor: .leading)` 加 `.opacity` 过渡，`spring(0.5, 0.7)`。
- **行定位**：时间越过间奏伪行的 `end` 后，当前行直接让给下一行（`StageModel.swift:285-288`）。

#### 2.4.8 对唱、背景人声、译文、罗马音 [码]

- **对唱**：不支持。TTML 解析不读 `ttm:agent`，模型里也没有声部字段。
- **背景人声**：取 TTML `x-bg` span 的**纯文本**，拼成一行，挂在 `.backgroundVocals` 附件上，逐字时间丢掉了（`LK/LyricsService/Lyrics+TTML.swift:353-372`）。界面上显示在主句下方，`0.58·fs semibold`，活动行时 α0.7，不填色、不抬升（`StageLyricsView.swift:156-161`）。
- **译文**：
  - 歌词模式 `0.58·fs semibold`，活动行 α0.68（`StageLyricsView.swift:162-167`）；欣赏模式 `0.62·fs`，α0.66；
  - 挑选规则：先取 `translation(languageCode: translationLanguages.first)`，没有再取 `translation()`；空的、与原文相同的、含"翻译由 / 歌词翻译 / 译者"的都丢弃（`StageModel.swift:335-339`）；
  - [推] `translationLanguages` 来自一个 `Set`，有多种语言的译文时，取到哪一种不确定。
- **罗马音**：不显示。
  - TTML 的 `x-roman` 被识别为侧轨，但 `endSpan` 的 switch 里走 `default: break`，直接丢掉（`Lyrics+TTML.swift:364-371`）；
  - KRC `[language:]` 头里 type 0（音译）的内容没用（`LK/LyricsService/Parser/KugouKrcParser.swift:54-62`）；
  - QQ 的假名注音会被解析成附件，但 Stage 不显示。
- **简繁转换**：用 OpenCC 的 `ChineseConverter` 逐音节处理正文、译文和背景人声（`LyricsHUDViewController.swift:341-345`）。按音节转换，所以不会破坏逐字时间。

#### 2.4.9 对齐 [码]

- 歌词模式左对齐（`.frame(alignment: .leading)`，`FlowLayout(alignment: .leading)`）。
- 欣赏模式竖窗居中，横窗左对齐（`StageLyricsView.swift:209-215`；`StageRootView.swift:257,333`）。

#### 2.4.10 交互 [码]

- **单击行**：跳到 `line.start + 0.01`（`StageLyricsView.swift:180`）。
- **滚轮**：用本地事件监视器累加 `userScrollOffset`，非精确滚轮的增量乘 12。停手 3s 后用 `spring(0.7, 0.86)` 回到当前行（`StageModel.swift:254-269`；`StageComponents.swift:338-376`）。
- **悬停行**：加白色 α0.09 的圆角底（圆角 `0.4·fs`），`easeOut 0.18s`。
- **快捷键**：空格播放暂停，T 切换译文，M 切换模式。把 `.lrc` 拖进窗口可导入。
- **欣赏模式换句**：当前句插入时 `offset(y: +1.2fs)` 加淡入，移除时 `offset(y: −1.2fs)` 加淡出；下一句 `0.72·fs`、α0.38（`StageLyricsView.swift:223-252`）。

#### 2.4.11 性能手段

- [码] 背景只预模糊一次，运行时只做旋转、平移和一次 blur；30fps 封顶，暂停时停帧。
- [码] 视口外的行设 opacity = 0；只有活动行逐帧重算。
- [推] 所有行都留在 SwiftUI 树里，各自带 `.blur`、`.shadow`、GeometryReader。长歌词时布局和离屏模糊的开销偏大，也没有图层缓存或光栅化。

---

## 3. 歌词解析与处理

### 3.1 支持格式 [码]

| 格式 | 解析入口 | 要点 |
|---|---|---|
| LRC / LRCX | `Lyrics(_:)`（`LK/LyricsCore/Lyrics.swift:18-71`） | 一行可带多个时间标签；行内 `【译文】`；附件行写成 `[time][tag]value` |
| QQ QRC | `Lyrics(qqmusicQrcContent:)` | 先过 3DES 解密（`QQMusicQrcDecrypter.swift`，1060 行）。格式是 `[行始,行长]字(始,长)`。片段正则是非贪婪的 `(.*?)\((\d+),(\d+)\)`，词里的字面括号不会丢（`Utilities/RegexPattern.swift:30`）。另有 `ts` 译文 LRC 和假名注音 |
| 酷狗 KRC | `Lyrics(kugouKrcContent:)` | `<偏移,长,0>`，偏移相对行首。`[language:]` 头是 base64 JSON，type 1 是译文，按行序号对齐（`KugouKrcParser.swift`） |
| 网易 YRC / KLyric / LRC | `NetEaseKLyricParser.swift` | YRC 是 `(绝对始,长,0)词`，解析时减去行首；KLyric 是 `(0,长)` 累加；LRC 可合并 tlyric |
| TTML | `Lyrics(ttmlContent:)`（`LK/LyricsService/Lyrics+TTML.swift`） | 支持 `<p begin end itunes:key>`；`<span begin end>` 可嵌套成音节；`ttm:role` 识别 x-translation / x-roman / x-bg；读 `<iTunesMetadata><translations><translation xml:lang><text for=…>` 和 `<songwriter>`。时间格式支持 `SS.mmm`、`M:SS.mmm`、`H:MM:SS.mmm` |
| Musixmatch | `macro.subtitles.get` 返回的 mxm JSON | 逐行 |
| LRCLIB、Deezer、酷我、咪咕 | `Lyrics(_:)` | LRC；咪咕另有一份 trc 译文 |

**YRC 的括号问题** [码]：`netEaseYrcInlineTagRegex = \((\d+),(\d+),0\)([^(]*)`（`RegexPattern.swift:22`）。[推] 词文本里一出现 `(` 就会被截断，比如 `(oh)`。这正是 Lyrimuse 用负向前瞻解决过的那类问题。

### 3.2 内部数据模型 [码]

- `Lyrics`（class）：
  - `lines: [LyricsLine]`
  - `idTags: [IDTagKey: String]`，键有 ti / al / ar / au / by / offset / length
  - `metadata.data: [Key: Any]`，存 attachmentTags、request、service、serviceToken、artworkURL、quality 缓存、localURL、needsPersist、language 等
- `LyricsLine`：`content`、`position`（秒）、`attachments`、`enabled`。
- `Attachments.content: [Tag: LyricsLineAttachment]`（`LK/LyricsCore/LyricsLineAttachment.swift:117-131`）：

| Tag | 类型 | 内容 |
|---|---|---|
| `tt` | `InlineTimeTag` | `[(index, time)]` 加整行时长；序列化成 `<ms,index>…<dur>`（`:168`） |
| `synchronized-timing` | `SynchronizedTextTiming` | `words[characterRange, timeRange, syllables[characterRange, timeRange]]` 加时长；序列化成 `1:` + base64(JSON)，时间单位 ms（`LK/LyricsCore/SynchronizedTextTiming.swift`） |
| `tr` / `tr:<lang>` | `PlainText` | 译文 |
| `fu` / `ro` | `RangeAttribute` | `<内容,lb,ub>`，注音 / 罗马字 |
| `bg` | `PlainText` | 背景和声（本 fork 新增） |

- **显示模型**：
  - `StageLine { id, kind(text | interlude), start, end, text, words: [StageWord]?, translation, background }`
  - `StageWord { id, syllables: [StageSyllable{text, start, end}], trailingSpace }`

### 3.3 时间轴修正与归一化

- **TTML** [码]：
  - `<p>` 里前导空白会让字符索引整体偏移，先减掉（`leadingOffset`，`Lyrics+TTML.swift:244-247`）；
  - 音节必须落在所属词的范围内；
  - `isValid(forCharacterCount:)` 做结构校验：单调、不重叠、非负、不超出行长。不通过就丢掉整行的逐字时间（`Lyrics.swift:63-66`；`SynchronizedTextTiming.swift:77-119`）。
- **InlineTimeTag 语义不统一** [码]：
  - TTML 写入的是"词起点 (index, time)"（`Lyrics+TTML.swift:399-401`）；
  - QRC / KRC / YRC 写入的是起始的 `(0,0)` 加上每个"词终点 (index, time)"（`KugouKrcParser.swift:33-43`，另两个同理）。
  - StageModel 的 timetag 路径把相邻两个标签之间当成一段（`StageModel.swift:422-438`）。[推] 后果是 QRC / KRC / YRC 词与词之间的空隙被并进后一个词，后一个词从前一个词唱完就开始填；TTML 万一退到 timetag 路径，空隙会并进前一个词。逐字起点信息因此丢失。
- **行尾 `end`** [码]（`StageModel.swift:323-331`）：
  - 逐字行取 `max(最后一个词结束, start + 0.2)`；
  - 逐行行用行时长；没有行时长就用下一行起点，再没有就 `start + 6s`；
  - 最后夹到不晚于下一行起点。
- **署名行过滤** [码]：只看前 40s。匹配 `creditPattern`（作词、作曲、编曲……、Lyrics by、Written by……后接冒号）或"歌名 - 歌手"形式的标题行，就不显示（`StageModel.swift:318,358-368`）。
- **用户过滤** [码]：自定义关键词或正则（`lyricsFilterKeys`），命中的行设 `enabled = false`（`Extension.swift:181-200`）。
- **没有的规则** [码]：找不到类似 Lyrimuse `LyricTimelineNormalizer` 的三条规则（词起点倒退、早于行首、越过下一行）。
- **偏移** [码]：歌词自带的 `[offset:]` 加全局偏移；菜单里每次 ±0.1s。

### 3.4 歌词来源、获取、选择、合并 [码]

**源**

- 默认启用 `freeServices = [.amll, .netease, .qq, .kugou, .kuwo, .migu, .lrclib, .deezer]`，外加 Musixmatch（有用户 token 用 token，没有走游客模式）（`App/Component/AppController.swift:75-88`；`LK/LyricsService/Provider/Service.swift:72`）。
- Apple Music 歌词源在 LyricsKit 里存在：走 amp-api 的 `/syllable-lyrics?l=<lang>&extend=ttmlLocalizations`，需要 media-user-token（`AppleMusicProvider.swift:112-121`）。但 **App 没有注册它**，偏好设置也把它排除在外（`App/Preferences/PreferenceSourceViewController.swift:14`）。

**扩搜插件**

- `LyricsSearchVariantsPlugin`：用"核心歌名 + 第一位歌手"再搜一遍（`SearchNormalizer.swift:62-75`）。
- `AppleMusicNameRecoveryPlugin`：见 3.5。

**扇出**

`Group` 对原始请求和插件派生的请求，并发运行全部 provider（`Provider/Group.swift:35-83`）。每个 provider 搜索后取前 `limit = 5` 个结果，并发获取歌词，按结果顺序逐个产出（`Provider/LyricsProvider.swift:29-66`）。

**闸门 `isPlausibleMatch`**（`Utilities/Lyrics+Quality.swift:90-102`）

1. 先算 `titleQuality`：核心歌名相等记 1 分，比较前去掉括号段、feat. 段和破折号后缀，并做繁转简、全角转半角、去标点；不相等则记 `相似度 × 0.85`。低于 0.8 直接拒；
2. 两边都有时长、且相差超过 20s，拒；
3. 歌手相似度 ≥0.6，放行；
4. 否则只有时长差 ≤2s 才放行，用来兼容 Jay Chou / 周杰伦这类译名。

**打分** `lyricsScore = quality + sourceTrustBonus`（`App/Utility/Global.swift:178-221`；`Lyrics+Quality.swift:8-62,144-177`）

- `quality = clamp(0.42·歌手 + 0.38·标题 + 0.20·时长)`，然后：有译文 +0.05；有逐字 timetag +0.08；标题带伴奏、卡拉OK、off vocal 等版本词而请求里没有，−0.3。
  - 字段缺失时：请求方没给该字段记 0.6（中性）；请求给了、歌词没有记 0.3。
  - 时长分：差 ≤3s 记 1；≥20s 记 0.2；中间线性。
- `sourceTrustBonus = 0.3 × (8 − rank) / 8`（共 9 个源）：

| 来源 | 加分 |
|---|---|
| AMLL | 0.300 |
| QQ 音乐 | 0.2625 |
| 网易云 | 0.225 |
| Deezer | 0.1875 |
| 酷狗 | 0.150 |
| LRCLIB | 0.1125 |
| 酷我 | 0.075 |
| 咪咕 | 0.0375 |
| Musixmatch | 0 |

  用户可以在偏好里拖动排序；旧设置里没有 AMLL 时强制插到第一。
- 两份分数相差 <0.005 时，按来源排名决胜。
- [推] 带权质量分来自上游 LyricsKit（英文注释）；闸门、"核心歌名满分"和来源加分是本 fork 新增的（中文注释，README 也列在"变化"里）。

**上屏**（`AppController.swift:243-331`）

- 第一份通过闸门的结果立即上屏。
- 例外：屏上还没有歌词、且这份来自排名 ≥3 的源（Deezer 及以后）时，先暂存 1.2s；这期间来了更好的就换掉。
- 首份上屏后继续收集，窗口期 `lyricsPriorityWindow` 默认 5s；分数更高就替换，过了窗口期就停止。

**合并**

- **没有跨源合并**。
- 只在单个源内部合并译文：QQ 的 `ts`；网易的 `tlyric`（只在 klyric 和 lrc 路径合并，**YRC 路径不合并译文**，`NetEase.swift:83-94`）；咪咕的 trc；酷狗 KRC 语言头 type 1。
- `merge(translation:)` 按行时间差 <20ms 配对；`forceMerge` 要求行数相等，按下标配对（`Utilities/Lyrics+Merge.swift`）。

### 3.5 元数据匹配（含跨语言）[码]

**归一化工具**（`Utilities/SearchNormalizer.swift`）

- `comparable`：全角转半角 → ICU `Hant-Hans` 繁转简 → 大小写、变音符、宽度折叠 → 去掉标点、符号、空白（`:8-16`）。
- `coreTitle`：去掉各种括号段 `()[]（）【】〔〕［］{}<>《》`、`feat./ft./featuring/with …`、` - …` 破折号后缀（`:18-31`）。
- `artists`：按 `, ，& ＆ / ／ 、 ; ； + x × vs feat ft featuring with and` 拆分（`:34-41`）。
- `artistSimilarity`：两组歌手完全相同记 1，有交集记 0.95，否则取两两之间的最大相似度（`:44-57`）。

**`AppleMusicNameRecoveryPlugin`**（作者称 Route B，`Provider/Services/AppleMusic/AppleMusicNameRecoveryPlugin.swift`）

要解决的问题：AM 按店面和系统语言给出本地化的歌名歌手，比如「雨のメヌエット」变成「Ame No Minuet」、周杰伦变成 Jay Chou，用这个名字去搜第三方源会搜不到。流程：

1. 取用户店面 `/v1/me/storefront`；
2. 已知 adamID 就直接查；否则在用户店面按 "title artist" 搜索，取时长差 ≤4s 中最接近的一首（`:41,128-156`）；
3. 拿到 ISRC。按 ISRC 前两位国家码映射原文店面：TW→tw、JP→jp、HK→hk、CN→cn、KR→kr；对不上就扇出到 jp/cn/tw/hk/kr 五个店面（`:191-200`）；
4. 并发请求 `GET /v1/catalog/{店面}/songs?filter[isrc]=…`，收集 (name, artistName)，去重、去掉和原请求相同的（`:96-120,163-187`），作为新请求交给 Group，让所有源重搜一遍。

限制：要求 `MusicAuthorization.currentStatus == .authorized`，由 MusicKit 的 `MusicDataRequest` 自动注入开发者令牌（`AppleMusicCatalog.swift:76-92`）。[码] App 里没有任何 `MusicAuthorization.request()` 调用。[推] 在 ad-hoc 签名、没开 MusicKit App Service 的本地构建里，这个插件多半直接返回空。

**AMLL 匹配**（`Provider/Services/AMLL/AMLLTTMLDB.swift`）

- 不依赖网易或 QQ 的曲目 ID。
- 下载 `metadata/raw-lyrics-index.jsonl`（约 1.6MB）。24 小时刷新一次，内存和 `~/Library/Caches/LyricsX/` 磁盘两级缓存；断网时用旧缓存（`:124-163`）。
- 索引里 `musicName` 和 `artists` 都是多值别名，全部参与 `comparable` 比较：标题要等于核心歌名或完整歌名；歌手只要任一个包含对方即可（`:34-56`）。
- 同一首歌有多次提交时，只留文件名最大的那份，也就是最新的（`:57-64`）。
- 镜像依次试 raw.githubusercontent.com、jsDelivr（`:16-19`）。
- AMLL 结果会被设成 `length = nil`，不参与时长打分（`:82-83`）。[推] 所以 AMLL 候选歌手对不上时，闸门第 4 步的"时长差 ≤2s"永远不成立，会被拒。

### 3.6 缓存与存储 [码]

- **写入**：上屏的歌词标记 `needsPersist`。换歌时写到 `<保存目录>/<title> - <artist>.lrcx`，文件名里的 `/` 换成 `:`（`Extension.swift:131-139`；`AppController.swift:158-160`）。
- **读取顺序**（`AppController.swift:177-237`）：
  1. 曲目内嵌歌词（需开 `loadLyricsBesideTrack`）；
  2. 音频文件旁的 `.lrcx` / `.lrc`；
  3. 保存目录里的 `.lrcx`，命中就不再搜索；
  4. 保存目录里的 `.lrc`，命中后仍会搜索；
  5. 联网搜索。
- **LRCX 格式**：主行 `[mm:ss.xxx]正文`，附件行 `[mm:ss.xxx][tag]value`，tag 见 3.2。
- **写回 Music.app**：可选，写成纯文本，可附译文（`AppController.swift:112-155`）。
- **黑名单**："不再为这首歌搜索"按曲目 ID 或专辑名记录。

---

## 4. 与 Apple Music 原生的接近程度

**证据**

- README 写着"界面仿照 Apple Music 原生歌词"，并致谢 AMLL 项目的启发。
- 代码注释直接提到 AM："Apple Music 那种「前一行先走、后面的行依次跟上」的效果"（`StageLyricsView.swift:6-7`），"得到 Apple Music 那种流动色彩"（`StageComponents.swift:6`）。
- 仓库里没有录屏拟合数据或测量记录。[推] 参数是目测调出来的。

**与基准参数对照**（基准即 `00-baseline.md` §2 里 Lyrimuse 对着 AM 录屏拟合的值）

| 项 | AM 基准 | lyricx | 异同 |
|---|---|---|---|
| 逐行弹簧 | response 0.62，ζ 0.84 | response 0.62，dampingFraction 0.86 | 几乎相同 |
| 错开 | 按离视口顶的距离，每 3em 50ms，上限 400ms | 按行号，当前行以下每行 42ms，上限 8 行（336ms） | 方向一致；度量和上限不同 |
| 锚点 | 视口 37%（前奏 52%） | 30%（紧凑窗 36%） | 偏上更多 |
| 抬升 | 阻尼弹簧 ω=3.65、ζ=0.9，0.06em，约 1.4s 到顶；唱过的行停在浮起位置 | easeOutCubic，0.045em，用时等于词长；换行即归零 | 幅度、曲线、保持行为都不同 |
| 填色软边 | 每侧 8% 词宽 | 单侧 12% 词宽 | 接近 |
| 未唱色 | 正文 × α0.62 | 白 α0.36 | 更暗 |
| 长音强调 | 仅非 CJK，≥1s，2–7 字母；放大峰值 `min(7%, 2%+1.1%×秒数)`；辉光 0.55，80% 处最亮；逐字形错开 | ≥1s 且 ≤6 字（含 CJK）；整词 `sin(πp)`，放大 5%，阴影 α0.55 | 辉光强度巧合一致；没有逐字形错开；条件更宽 |
| 景深透明度 | 下方 0.56/0.54/0.44/0.34，上方 0.36/0.31/0.26/0.22（d=1..4） | 下方 0.36，上方 0.3，与距离无关；另加 0.955 缩放 | 明显简化 |
| 景深模糊 | `fs × (0.023 下 / 0.036 上 + 0.019 × \|d\|)` | `0.75pt × \|d\|`，上限 3.75pt | 按常见字号 18–20pt 算，d=1 时两者接近，远处 lyricx 更糊 |
| 背景 | 128²；三份副本，半边长 1.4/0.7/0.7，周期 240/140/180s；先合成后大半径模糊；色彩矩阵（饱和度 ×2.3）加 17³ LUT | 160px 预模糊 σ14、饱和度 1.7；三份副本（1.0/0.8/0.6）周期 72/51/120s，另加平移漂移；先合成，后 blur 36pt；再叠暗渐变 | 顺序对；转速快 2–3 倍；色彩处理粗 |
| 间奏点 | 三点逐颗点亮、同步呼吸 | 三点逐颗点亮、呼吸 7%、尾部 0.5s 收拢 | 接近 |
| 对唱、背景人声、罗马音 | 有 | 无对唱；背景人声只是静态文字；无罗马音 | 缺失 |

**评分：3 / 5**

结构性要素基本齐全：左对齐、锚点偏上、逐行弹簧错开（弹簧参数几乎与基准相同）、按距离模糊、旋转封面先合成后模糊、软边逐字填色、长音辉光、三点间奏。但细节偏差明显：

- 抬升跟着词长走，不是固定时长的弹簧，换行后抬升消失；
- 长音是整词放大，没有逐字形错开，也不排除 CJK；
- 景深透明度与距离无关；
- 背景转速快 2–3 倍，多了平移漂移，色彩处理粗糙；
- 没有对唱，背景人声没有逐字，没有罗马音。

整体观感"像 AM"，但离 Lyrimuse 现有窗口的拟合精度还有一段距离。

---

## 5. 与 Lyrimuse 现有管线的对比

### 5.1 渲染

| 项 | lyricx | Lyrimuse 现状（基线 §2） |
|---|---|---|
| 技术 | SwiftUI 修饰器；活动行用 TimelineView 逐帧重算 | CALayer 树；状态变化时一次装好 CA 动画，之后交给渲染服务插值 |
| 时钟 | Date 锚点外推，1.5s 容差，1s 轮询；当前行 20Hz 检查 | 进度锚点外推（含速率）；250ms 重装阈值；`nextChangeMs` 按需调度 |
| 逐字填色 | 每词一个 SwiftUI 渐变 mask，单侧 12%，未唱 α0.36 | 每 token 一个 `CAGradientLayer`，两侧各 8%，未唱 α0.62，线性 position 动画 |
| 抬升 | 0.045em，easeOutCubic，用时等于词长，换行归零 | 弹簧 0.06em，约 1.4s；唱过的行保持抬起 |
| 长音 | 整词放大 5% 加阴影，含 CJK | 逐字形错开放大，预模糊辉光，额外上浮，排除 CJK |
| 滚动 | offset 隐式弹簧 0.62/0.86；当前行以下每行 +42ms | 加法型 `CASpringAnimation` 0.62/0.84；离顶每 3em +50ms；有整页降级分支 |
| 景深 | 固定 0.3/0.36，0.75pt×d 模糊，0.955 缩放；悬停全列清晰 | 距离查表，按字号比例模糊（私有 CAFilter）；只有悬停的那一行清晰 |
| 背景 | 运行时先合成后模糊，30fps | 烘焙两张位图，CA 离散旋转（每秒 10 档）；换歌 0.5s 交叉淡入 |
| 间奏 | 伪行，≥6s 插入 | 三个 CALayer 点；锚点也用 ≥6s 规则 |
| 对唱、背景人声、罗马音 | 无 / 静态文字 / 无 | 按 side 留白 / 0.61× 逐字 / 有 |
| 手动滚动 | 停手 3s 后弹回 | 不暂停跟随，下次换锚时拉回 |
| 减弱动态效果 | 不支持 | 支持 |

### 5.2 解析与聚合

| 步骤 | lyricx | Lyrimuse 现状（基线 §4–5） |
|---|---|---|
| 交换格式 | LRCX，逐字信息放在 `tt` 和 `synchronized-timing` 附件里 | YRC 语法加逐行 LRC |
| 逐字起点 | QRC/KRC/YRC 只保留词终点，空隙被吸收 | 保留 `(始,长)` |
| 括号与空白词 | QRC 用非贪婪片段保住括号；YRC 会截断 `(` | QRC 按时间标记位置切；YRC 用负向前瞻；合并空白词条 |
| 时间轴归一化 | 只有 TTML 结构校验 | 三条 normalizer 规则、时间轴重挂、残片检测 |
| 源数 | 9 个（AM 源未启用） | 16 个 |
| 选择 | 闸门 + 质量分 + **静态来源加分**；先上屏，再开 5s 替换窗口；低档源暂存 1.2s | 细分打分，**明确不设静态来源偏好**（消融实验 93%→96%）；"可信即上屏 / 2s 宽限"；永久缓存、可重评 |
| 合并 | 只在单源内合并译文（20ms 配对） | 单一冠军，译文和罗马音按内容键配对，700ms 容差兜底 |
| 跨语言 | ISRC → 原文店面还原名字；AMLL 别名索引；`comparable` 繁转简 | 歌手别名学习、别名轮、三角校验（标题 + 专辑 + 时长 ≤1%）、繁转简搜索词 |
| AMLL | 本地 jsonl 索引，不依赖其他源 | 要等网易或 QQ 先给出曲目 ID |

---

## 6. 可移植性

### 值得移植（按价值排序）

1. **ISRC 原名还原**（`AppleMusicNameRecoveryPlugin`）：思路是"本地化名 → 店面搜索取时长最接近（≤4s）→ ISRC → 按国家码选原文店面 → 按 ISRC 反查原名"，正对"系统播放器给的是英文歌手名"这个问题。
   - Swift 侧用 MusicKit 约 1–2 人日。
   - 要先决定令牌来源：MusicKit 需要 App ID 开通 MusicKit 服务；Go 侧直连 Apple Music API 需要开发者 JWT。也可以由 App 解析好名字再传给引擎。
   - 只移植思路，自己重写即可，不受 MPL 约束。
2. **AMLL 本地索引匹配**：jsonl 加别名，24h 缓存，两个镜像。让 AMLL 不再依赖网易或 QQ 的 ID。Go 侧约 0.5–1 人日。
3. **`comparable` / `coreTitle` / `artists` 归一化**：正好对应"比较时繁转简"。Go 侧可复用现有的 gocc，约 0.5 人日。
4. **`isPlausibleMatch` 的阈值**：核心标题等价、时长差 >20s 拒、歌手对不上时 ≤2s 放行。可作为新管线"时长过滤 + 跨语言放行"的一组参考阈值，与 Lyrimuse 现有的 1% 三角校验互相印证。
5. **`SynchronizedTextTiming`**（词 + 嵌套音节 + 字符区间 + ms 序列化）和 TTML 解析里对嵌套 span、`itunes:key` 译文、`x-*` 角色的处理：可作为"多源对齐 → 合成 TTML"前的中间模型参考。
6. **背景的合成顺序**：三份旋转副本先合成、再整体模糊、再压暗渐变，外加 Lissajous 漂移。在 Metal 里可以用低分辨率离屏合成加 MPS 高斯模糊实现，约 2–3 人日。参数要按 AM 基准（240/140/180s 等）重新设定，不要照搬 lyricx 的转速。
7. **间奏伪行规则**（≥6s、`end − 0.25s`）和点亮公式 `0.28 + 0.72·clamp(3p − i)`、0.5s 收拢：很简单，约 0.5 人日。不过 Lyrimuse 已有 `GapDotsCurve`，只作对照。

### 不建议移植

- SwiftUI 渲染结构本身：每行一个 SwiftUI 视图，加运行时 blur 和 shadow。
- `InlineTimeTag` 的起点 / 终点混用语义。
- YRC 正则 `[^(]*`；YRC 路径丢译文；译文按 20ms 时间配对。
- 1.5s 容差的 AppleScript 时钟。
- 静态来源加分：Lyrimuse 自己的消融实验说明它有害。新管线的"固定优先级"是按功能（逐字、译文、读音）分别取源，和这里按整份候选加分不是一回事。

### 许可证约束

- 逐行搬运 MPL 文件：保留 MPL 头并注明修改，且该文件今后的改动要按 MPL 公开。
- 只借思路重写：无约束。
- `LyricsKit/` 和 `MusicPlayer/` 文件头署名 ddddxxx 和 MxIris-LyricsX-Project；Stage 是本 fork 新写的，但同样以 MPL 发布。

---

## 7. 关键代码索引

| 位置 | 内容 | permalink |
|---|---|---|
| `Stage/StageLyricsView.swift:8-105` | 歌词列：逐行 offset、30% 锚点、行高回填、视口裁剪、上下渐隐 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageLyricsView.swift#L8 |
| `Stage/StageLyricsView.swift:41-44` | `spring(0.62, 0.86).delay(…)` | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageLyricsView.swift#L41 |
| `Stage/StageLyricsView.swift:97-100` | 错开：`min(i−cur, 8) × 0.042` | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageLyricsView.swift#L97 |
| `Stage/StageLyricsView.swift:153-185` | 单行：译文、背景人声字号，景深 opacity / scale / blur，点击跳转 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageLyricsView.swift#L153 |
| `Stage/StageLyricsView.swift:190-196` | 只给活动行包 `TimelineView(.animation)` | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageLyricsView.swift#L190 |
| `Stage/StageLyricsView.swift:209-289` | 欣赏模式两行歌词与换句过渡 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageLyricsView.swift#L209 |
| `Stage/StageComponents.swift:8-58` | 背景：三层旋转、漂移、screen 混合、blur 36、暗渐变 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageComponents.swift#L8 |
| `Stage/StageComponents.swift:66-127` | `FlowLayout` 按词折行 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageComponents.swift#L66 |
| `Stage/StageComponents.swift:150-196` | 逐字填色 mask、抬升 0.045em、长音放大和阴影 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageComponents.swift#L150 |
| `Stage/StageComponents.swift:200-226` | 间奏三点 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageComponents.swift#L200 |
| `Stage/StageComponents.swift:338-376` | 滚轮捕获 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageComponents.swift#L338 |
| `Stage/StageModel.swift:54-90` | `StageWord.progress`：按字符数加权 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L54 |
| `Stage/StageModel.swift:208-222` | 20Hz `tick` | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L208 |
| `Stage/StageModel.swift:224-240` | 换封面，0.8s 动画 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L224 |
| `Stage/StageModel.swift:254-290` | 手动滚动回弹；行定位（含间奏让位） | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L254 |
| `Stage/StageModel.swift:299-356` | `makeLines`：间奏插入、署名行过滤、译文挑选、行尾 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L299 |
| `Stage/StageModel.swift:358-368` | 署名行正则 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L358 |
| `Stage/StageModel.swift:383-496` | `makeWords`：TTML 和 timetag 两条路径，CJK 逐字拆词 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L383 |
| `Stage/StageModel.swift:501-562` | 背景预模糊与调色板 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageModel.swift#L501 |
| `Stage/StageRootView.swift:130-133` | 字号公式 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsXPackage/Sources/LyricsXFoundation/Stage/StageRootView.swift#L130 |
| `App/LyricsHUD/LyricsHUDViewController.swift:171-232` | 窗口创建、NSHostingView、`timeProvider` | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsX/LyricsHUD/LyricsHUDViewController.swift#L171 |
| `App/LyricsHUD/LyricsHUDViewController.swift:300-345` | 封面重试，`makeLines` 加 OpenCC | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsX/LyricsHUD/LyricsHUDViewController.swift#L300 |
| `App/Component/AppController.swift:75-88` | 源与插件装配 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsX/Component/AppController.swift#L75 |
| `App/Component/AppController.swift:157-284` | 本地读取顺序、搜索、5s 替换窗口 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsX/Component/AppController.swift#L157 |
| `App/Component/AppController.swift:288-331` | 闸门、比较、1.2s 暂存 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsX/Component/AppController.swift#L288 |
| `App/Utility/Global.swift:178-221` | 来源顺序、可信度加分、综合分比较 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsX/Utility/Global.swift#L178 |
| `LK/LyricsService/Utilities/Lyrics+Quality.swift:8-62` | 质量分权重与加减项 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Utilities/Lyrics+Quality.swift#L8 |
| `LK/LyricsService/Utilities/Lyrics+Quality.swift:90-102` | `isPlausibleMatch` | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Utilities/Lyrics+Quality.swift#L90 |
| `LK/LyricsService/Utilities/Lyrics+Quality.swift:144-177` | 标题分、时长分 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Utilities/Lyrics+Quality.swift#L144 |
| `LK/LyricsService/Utilities/SearchNormalizer.swift:8-75` | `comparable` / `coreTitle` / `artists` / 扩搜插件 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Utilities/SearchNormalizer.swift#L8 |
| `LK/LyricsService/Provider/Group.swift:35-107` | 扇出与插件去重 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Provider/Group.swift#L35 |
| `LK/LyricsService/Provider/LyricsProvider.swift:29-66` | 单源 search → 前 5 个 fetch | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Provider/LyricsProvider.swift#L29 |
| `LK/LyricsService/Utilities/Lyrics+Merge.swift:4-39` | 译文合并（20ms / 按下标） | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Utilities/Lyrics+Merge.swift#L4 |
| `LK/LyricsService/Lyrics+TTML.swift:236-331` | TTML 行收尾：前导空白修正、逐字校验、译文挂载 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Lyrics+TTML.swift#L236 |
| `LK/LyricsService/Lyrics+TTML.swift:335-414` | span 嵌套成音节；x-translation / x-bg 处理；x-roman 被丢弃 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Lyrics+TTML.swift#L335 |
| `LK/LyricsCore/SynchronizedTextTiming.swift:9-119` | 词与音节模型、结构校验 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsCore/SynchronizedTextTiming.swift#L9 |
| `LK/LyricsCore/LyricsLineAttachment.swift:117-131` | 附件 tag 定义 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsCore/LyricsLineAttachment.swift#L117 |
| `LK/LyricsCore/Lyrics.swift:18-71` | LRC / LRCX 解析 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsCore/Lyrics.swift#L18 |
| `LK/LyricsService/Utilities/RegexPattern.swift:18-30` | KRC、QRC、YRC 正则（YRC 的 `[^(]*`） | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Utilities/RegexPattern.swift#L18 |
| `LK/LyricsService/Parser/KugouKrcParser.swift:25-62` | KRC：词终点 timetag，语言头译文 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Parser/KugouKrcParser.swift#L25 |
| `LK/LyricsService/Provider/Services/NetEase/NetEase.swift:83-94` | YRC 路径不合并 tlyric | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Provider/Services/NetEase/NetEase.swift#L83 |
| `LK/LyricsService/Provider/Services/AMLL/AMLLTTMLDB.swift:16-195` | AMLL 镜像、本地索引匹配、24h 缓存 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Provider/Services/AMLL/AMLLTTMLDB.swift#L16 |
| `LK/LyricsService/Provider/Services/AppleMusic/AppleMusicNameRecoveryPlugin.swift:49-200` | ISRC 原名还原 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Provider/Services/AppleMusic/AppleMusicNameRecoveryPlugin.swift#L49 |
| `LK/LyricsService/Provider/Services/AppleMusic/AppleMusicCatalog.swift:66-92` | 按 ISRC 查目录；MusicDataRequest | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Provider/Services/AppleMusic/AppleMusicCatalog.swift#L66 |
| `LK/LyricsService/Provider/Services/AppleMusic/AppleMusicProvider.swift:112-121` | AM syllable-lyrics 接口（未启用） | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsKit/Sources/LyricsService/Provider/Services/AppleMusic/AppleMusicProvider.swift#L112 |
| `MP/LXMusicPlayer/Players/LXPlayerAppleMusic.m:36-103` | ScriptingBridge 位置、playerInfo 通知、1.5s 容差 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/MusicPlayer/Sources/LXMusicPlayer/Players/LXPlayerAppleMusic.m#L36 |
| `MP/LXMusicPlayer/LXScriptingMusicPlayer.m:88-106` | 近似相等才忽略；曲终刷新 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/MusicPlayer/Sources/LXMusicPlayer/LXScriptingMusicPlayer.m#L88 |
| `MP/LXMusicPlayer/LXPlayerState.m:156-158` | 墙钟外推 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/MusicPlayer/Sources/LXMusicPlayer/LXPlayerState.m#L156 |
| `App/Component/SelectedPlayer.swift:14-64` | 只选 Apple Music；1s 轮询 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsX/Component/SelectedPlayer.swift#L14 |
| `App/Utility/Extension.swift:131-216` | `.lrcx` 落盘、过滤谓词、偏移合成 | https://github.com/yzysiu777/lyricx/blob/b0870ca0830e49b776586e16782649a3b1a21947/LyricsX/LyricsX/Utility/Extension.swift#L131 |

---

## 8. 未能确定

- 现在的 Music.app 是否仍发 `com.apple.iTunes.playerInfo`。MusicPlayer 只监听这个旧名字；如果不发，就只能靠 1s 轮询更新锚点 [未]。
- 换歌时背景是否真的瞬切，需要运行才能确认 [推]。
- 换行时抬升和填色是"切掉"还是"淡出"，需要运行确认 [推]。
- `AppleMusicNameRecoveryPlugin` 在发行版里是否生效，取决于签名和 entitlement；仓库内看不出 [未]。
- 上游 LyricsKit 与本 fork 的确切差异边界：浅克隆没有历史，只能靠 README 和注释语言推断 [未]。
- SwiftUI `.blur` 和 `.shadow` 在 macOS 上的实际实现方式与帧率开销 [未]。
