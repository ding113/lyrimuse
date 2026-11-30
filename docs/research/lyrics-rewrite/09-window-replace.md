# 歌词窗口换引擎：新歌词窗口接管、旧歌词窗口退役

歌词舞台（Core Animation 文字 + LyricsX 式图层模型，见 `02-implementation-plan.md`）里的窗口场景 `StageListScene` 现在就是「歌词窗口」本身：

- 菜单栏、菜单栏面板、快捷键、深链、主菜单、Dock、触控栏、灵动岛和启动重开都打开它；
- 旧的 SwiftUI 歌词窗口（`LyricsWindowView` 一族，含迷你尺寸）连同它的设置项、搜索条目、功能清单条目、调试深链、自测和本地化键一起退役。

悬浮歌词那一半见 `08-overlay-polish.md`。两扇窗共用一套引擎：窗口居左，悬浮歌词居中。

这一篇记接管后的行为、参数从哪来、清理清单和验证结果。截图在本机 scratchpad 的 `window-replace/gallery/`（不入库）。

## 1. 结论速览

- **窗口**：`StageLyricsWindowController.shared`（`LyricsStage/StageLyricsWindowController.swift`）建和管一扇 AppKit 窗口 `LyricsStageWindow`：
  - 标识 `lyrics-window`，默认 1020×680，最小 360×280；
  - 透明标题栏，按住背景可拖动；
  - 固定深色外观（`darkAqua`），不跟「设置 › 通用 › 外观」；
  - 画面是 `StageHostView(kind: .window)` 加 Metal 动态背景 `StageBackdropView`。
- **入口**：只有一个，`AppActions.openLyricsWindow` → `StageLyricsWindowController.open()`。
  - 后台 / 隐身开窗（`background=1`、`invisible=1`）照旧走 `WindowActivation`：开之前 `prepareOpen`，在屏上就只 `surfaceIfOnScreen`，开完 `hideNewWindows`。
  - 启动重开：`LyricsWindowLaunchRestorer.start { openAtLaunch() }`，不激活 App。
- **沿用的行为**：
  - 位置尺寸按屏记，沿用旧窗口的键（`np:lyricsWindowFrame`、`np:lyricsWindowScreenID`），所以换引擎后老用户的窗口照旧在原处。屏幕没了就借别的屏，再按屏幕可见区夹回来；
  - 「开着没有」（`np:lyricsWindowOpen`）：退出 App 途中关窗不算用户关的；
  - 原生全屏（Esc 退出），全屏和进出过渡期间不记位置；
  - 置于最顶层（`.floating`）；
  - 滚轮或触控板看别处，停 3 秒弹回跟随；
  - 点一句跳到那一句（减掉歌词偏移；只有播放器接受跳转时才发）；拖动超过 3 pt 就是挪窗口；
  - 悬停那一行清晰、不透明，带一层淡白底块；
  - 空格播放 / 暂停，← → 切歌（`LyricsWindowTransportKeys`），⌘F 搜索歌词，⌘E 外部编辑器。
- **右键菜单**：把旧窗口「⋯」菜单和右下那排图标里跟这首歌有关的动作搬过来：
  - 前往专辑 / 前往歌手（Apple Music）、本平台的歌曲页 / 专辑页 / 歌手页、在 XX 中显示；
  - 显示 / 隐藏译文、显示 / 隐藏读音、置于最顶层、进入 / 退出全屏；
  - 搜索歌词…（⌘F）、重新自动匹配（手改过、标了纯音乐、校准过的先用确认框问）、在外部编辑器中编辑歌词（⌘E）、分享歌词…。
  - 广告、电台口白期间，跟这首歌有关的几项都点不了。
- **没有歌词时**：
  - 中间那一句走 Core 的 `LyricsWindowEmptyState`：未在播放、广告中、口白、纯音乐、暂无歌词、歌词引擎未运行、网络连接失败、搜索歌词中…、无歌词。
  - 广告和电台口白期间，`allLines` 还是上一首的。窗口的数据源 `StageLiveSource(blanksDuringBreaks: true)` 这时交空文档，不接着滚上一首的词。
- **只有纯文本（没有时间轴）的歌**：排成一页静态文字（`StageStaticPage`），见 §4.1。悬浮歌词那边不拿纯文本当歌词摆，写一句「纯文本（无时间戳）」。
- **末尾创作者**：整首歌最后一行下面跟一行小字「创作者：甲、乙」（同网页歌词副屏那一组词条），随歌词一起滚。名单取聚合 TTML 自带的 `<songwriters>`，没有时用引擎那份（`lyrics_songwriters`，`currentTrackSongwriters`）。
- **设置**：「歌词显示 › 歌词窗口」重做，只留引擎认的几项（见 §3），改了当场叠到参数表上。歌词窗口和调试舞台窗一起变，预览也一起变。
- **预览**：设置页最上面那张预览就是歌词舞台本身（见 §4），放合成的示例：对唱、译文、背景人声、读音。

## 2. 入口改接

| 入口 | 现在的接法 |
| --- | --- |
| 菜单栏图标菜单、菜单栏面板、触控栏封面、灵动岛、Dock 菜单、Dock 图标 reopen、未知播放器通知、主菜单「窗口 › 打开歌词窗口」 | `AppActions.shared.openLyricsWindow?()`（在 `MenuBarSceneActions` 里接到控制器） |
| 快捷键「打开歌词窗口」、深链 `action/open-lyrics-window` | 同上（`LyrimuseActionRunner`） |
| 深链 `lyrics-window`、`lyrics-window/search` | 同上；`/search` 再开搜索面板 |
| 启动时上次开着 | `LyricsWindowLaunchRestorer` → `openAtLaunch()`（不激活 App、摆到最前不当 key） |
| 菜单栏面板「置顶」「全屏」两格 | `LyricsWindowRemote`（窗口没开时先开出来） |
| `debug/lyrics-window-fullscreen?state=on\|off` | 同面板那一格 |

SwiftUI 的 `Window("歌词窗口", id: "lyrics-window")` 场景删了，所以不会再被自动列进「窗口」菜单。系统按场景 id 存的那份 frame（`NSWindow Frame lyrics-window`）登记成死键。

## 3. 参数和设置

### 3.1 窗口那一份参数（`StageSurfaceParameters.window`）

参数取自离 Apple Music 最近的开源实现（AMLL、LyricsX，见 `01-apple-music-native.md`），再往 macOS「音乐」App 的歌词页调：

- 主唱字号 = clamp(栏宽 × 0.05, 20, 56) pt，粗体，居左。
- 行距 0.62 em，译文与正文之间 0.22 em。
- 非当前行不透明度 0.44、缩放 0.98，按远近查景深表逐渐模糊。
- 当前行已唱部分是不透明白。文字按 plusLighter 叠在动态背景上，像「音乐」那样透出背景色。
- 拖长音、字数不多的词（≥ 1 s、2–7 个字）放大并发光（emphasis）。
- 对唱：居左时两位演唱者分左右排，合唱不换边。
- 背景人声只在当前行下方展开。

调参文件 `lyrimuse-stage-params.json` 的 `window` 段照旧能覆盖这些（`debug/stage-reload-params` 重读）。

### 3.2 设置怎么叠上去

设置页的值不直接改参数表，而是由 Core 的两个小类型叠在参数表上（`LyricsStage/LyricsWindowStyle.swift`）。lyrics-window 自测组有行为测试。

| 设置（键） | 默认 | 范围 | 叠法 |
| --- | --- | --- | --- |
| 字体（`np:lyricsWindowFontFamily`） | 系统字体 | 系统 + 导入字体 | 非空就替换字体族 |
| 粗细（`np:lyricsWindowFontWeight`） | 粗体 | 九档 | 替换字重 |
| 字号（`np:lyricsWindowFontScalePercent`，新） | 100% | 70–150%，步长 5 | 乘在栏宽系数和上下限上（字号仍随窗口宽度变） |
| 对齐方式（`np:lyricsWindowLyricsAlignment`） | 居左 | 居左 / 居中 | 只认这两档，旧值「自动」「居右」都按居左 |
| 行距（`np:lyricsWindowLineSpacing`，新） | 1.0× | 0.6–1.8×，步长 0.1 | 乘在行距和译文间距上 |
| 景深模糊（`np:lyricsWindowDepthBlur`，新） | 开 | — | 和调参文件那一项取「与」 |
| 译文 / 读音（`np:showTranslation`、`np:showRomanization`） | 跟旧窗口那份 | — | 歌词窗口自己那一份，不跟悬浮歌词那份 |
| 动态背景（`np:lyricsWindowDynamicBackground`，新） | 开 | — | 关了就是深色纯色底（0.07, 0.07, 0.08） |
| 背景亮度（`np:lyricsWindowBackgroundBrightness`，新） | 100% | 60–140%，步长 5 | 按「压黑之后剩下多少」缩放：100% 时压黑 0.35；140% → 0.09；60% → 0.61；上限 0.9 |

- 控制器订阅这十项，变了就重算参数，同时推给真窗口和调试舞台窗（`applyParameters()`）。参数文件重读时也走这一条。
- 三根滑杆拖动中节流提交，同设置页其余滑杆。
- 菜单栏面板「歌词窗口」那一格长按的快捷设置换成：动态背景、景深模糊、对齐方式。
- 「恢复默认」只还原文字、布局、背景几项；译文、读音（几处共用的开关）、网页歌词和窗口大小不动。

### 3.3 网页歌词那一组

网页歌词副屏还是它自己那套整页布局（`WebLyricsScreenRenderer`，跟旧窗口同一个渲染器，没重写），设置照搬进「网页歌词」组：

- 开关、本机地址、局域网、远程控制、访问链接、密钥、端口；
- 动态封面、来源、动态封面缓存：动态封面现在只在副屏那张封面卡上播，有人在看才下载（`MotionCoverDemand` 只看 `viewerCount`）。

**副屏的样式跟歌词窗口走**（`WebLyrics/WindowPlayback.swift`）。重合的几项一一对上：

| 歌词窗口的设置 | 副屏怎么用 |
| --- | --- |
| 字体 | 同一个字体族 |
| 字号（70–150%） | 乘在副屏按栏宽算出的字号上 |
| 对齐方式 | 同一份（居中时副屏也居中） |
| 译文 / 读音 | 同一份开关 |
| 动态背景 | 开着时背景跟随封面；关了是跟歌词窗口同一色的深色纯色底（#121214） |

旧窗口留给副屏的那几项外观设置（背景档位、两个背景色、渐变方向、文字颜色和自定义色、控件大小）没有界面了，一并退役：文字颜色按背景明暗自动，控件按出厂大小。7 个键（`np:lyricsWindowBackgroundMode`、`…BackgroundColorHex`、`…BackgroundColorEndHex`、`…GradientDirection`、`…ControlScalePercent`、`…TextColorMode`、`…TextColorHex`）登记进 `obsoleteDefaultsKeys`。

## 4. 设置页预览

`LyricsWindowStagePreview.swift`：

- `LyricsWindowPreviewNSView` 跟真窗口用同一个 `StageListScene` 和同一个 `StageBackdropView`。
- 文字层按一扇 1020×612 的窗口排版，再整体缩小到预览框里，所以字号、折行、留白跟真窗口成比例。
- 背景按预览框实际尺寸画，模糊半径按宽度折算（`blurReferenceWidth = 1020`）。
- 示例来自 Core 的 `LyricsWindowPreviewSample`：
  - 几句自我说明的句子，随界面语言，复用悬浮歌词预览那几条词条；
  - 两位演唱者轮唱、一句带背景人声（自动加括号）、一句带读音，每句带译文；
  - 逐字计时：有空格按词分，没空格按字分；
  - 一遍约 25 秒，循环播放。
- 封面跟着正在放的歌，没有时用一张程序画的色斑图。
- 设置窗口看不见（`previewHostVisible`）时停表、背景停转；不接鼠标，滚轮照样滚设置页。

### 4.1 没有时间轴的整页

有的歌只有纯文本歌词：用户在「搜索歌词」里采纳了一条只有文字的候选，引擎那份是 `plainLyrics`，`LocalPlaybackSource.currentTrackPlainLyrics`。旧窗口把它当静态文字显示；换引擎后一度什么都不显示，现在补上：

- **数据**：
  - `StageLiveSource(includesPageExtras: true)`（只有歌词窗口开）在 `allLines` 为空、纯文本不空时，交一份没有时间轴的文档：`StageLegacyBridge.plainDocument`，`timing = .none`。
  - 一行原文一行，去首尾空白；原文空行记成下一行「新的一段」（`StageLine.startsStanza`）。
  - 不去读聚合 TTML。
  - TTML `itunes:timing="None"` 的文档同样认：`StageTTMLParser` 在这种文档里收不带时间的 `<p>`（行首当 0），第二个 `<div>` 起每段第一行记成「新的一段」。有时间轴的文档里不带时间的 `<p>` 照旧不收。
- **排版**（`StageListScene` 认出 `.none` 走 `updateStatic`，几何在 Core `StageStaticPage`）：
  - 字号是跟唱那一档的 0.62×，字重细三档（同旧窗口纯文本兜底）。
  - 第一行行顶在视口 10% 处，一行一行往下排，新的一段多空 0.8 em。
  - 整页一个不透明度（0.92）：不分当前行、不填色、不糊、不放大。
- **交互**：
  - 滚轮滚到哪儿停哪儿，不弹回跟随；只是不许把整页滚出去（往上最多滚到底边停在视口 3/4）。
  - 点了不跳、不出悬停底块；对齐跟设置走。
- **末尾**：一句「此歌词无时间戳，无法随播放高亮或自动滚动」（旧窗口那条词条，从删掉的本地化键里原样加回）。
- 窗口中间那一句状态（「暂无歌词」）这时不出。
- **悬浮歌词的取舍**：它只放「正在唱的那一句」，纯文本没有这一句。
  - 拿第一行当歌词一直摆着，像是卡住了；所以不摆。
  - 原来那句「暂无歌词」换成「纯文本（无时间戳）」（现成词条），告诉用户歌词在、只是没有时间轴，整页去歌词窗口看。
  - 开着「纯音乐/无歌词时隐藏」时照旧藏起来：判据 `currentTrackHasNoLyrics` 对纯文本的歌也是真。
  - 灵动岛、菜单栏照旧。
- lyrics-window 自测组「没有时间轴的整页、末尾创作者」一节钉这些：纯文本 → 文档、TTML `timing="None"`、整页排版和滚动的夹法、参数，以及接线的源码契约。

### 4.2 末尾创作者

- **怎么画**：最后一行下面隔一个行距，一行小字：标签中粗、名单常规，`L10n` 的「创作者：」「、」，同网页歌词副屏。
  - 字号是跟唱字号的 0.36×（不小于 12 pt），不透明度 0.5。
  - 画成一张位图挂在内容层里，跟着最后一行的弹簧位置一起滚，离开视口附近就藏起来。
- **名单从哪来**：
  - 聚合 TTML 的 `<songwriters>` 优先；没有时用引擎那份 `currentTrackSongwriters`（Apple 名单优先，再是歌词正文署名行里的作词 / 作曲）。
  - 只有歌词窗口要；悬浮歌词的文档里清掉。
- 整页（§4.1）时名单在上、「没有时间轴」那句在下。

## 5. 迷你尺寸为什么退役而不是重做

旧窗口的「迷你」不是另一扇窗，而是同一扇窗的另一种形态。它有自己的面板 `LyricsMiniPanel`、自动隐藏、悬停淡化 / 点按穿透、顶部信息、控制条、停播页、变形动画，以及一整套独立设置（字号、颜色、布局……），约占旧窗口代码的一半。

新引擎下它跟悬浮歌词的定位重叠：悬浮歌词已经是「一小块常驻在桌面上的歌词」，有锁定、穿透、自动隐藏、截屏时隐藏。迷你再做一份等于两套悬浮歌词。所以迷你整个退役，用户状态处理如下：

- `np:lyricsWindowMiniMode` 等会话键和全部 `np:lyricsWindowMini*` 设置登记成死键，启动时清掉。
- 退出时在迷你形态的窗口，下次按完整窗口重开，沿用完整那份 frame。
- 快捷键「切换迷你/完整尺寸」（`KeyboardShortcuts_toggleLyricsWindowMiniHotkey`）、面板的「迷你窗口」格子和灵动岛的「迷你窗口」快捷按钮都删了。存盘里认不出的格子 / 按钮会跳过，不报错。

## 6. 清理清单

### 6.1 删掉的文件

- **App**：
  - `UI/LyricsWindowView.swift`、`LyricsWindowFormMorph.swift`、`LyricsWindowHoverFade.swift`、`LyricsWindowChromeFade.swift`、`LyricsWindowControlScaleDraft.swift`、`LyricsWindowPreviewStage.swift`；
  - `LyricsMiniPanel.swift`、`LyricsMiniPanelAutoHide.swift`、`MiniIdleStandby.swift`、`IdleStandbyView.swift`、`RecentListensPanel.swift`；
  - `MotionCoverLayer.swift`、`ProgressFillLayer.swift`、`DesktopWallpaperLuma.swift`、`LayerBreathing.swift`、`SpotifyCanvasStore.swift`。
- **Core**：
  - `LyricsWindowFormMorphPlan.swift`、`LyricsWindowKaraokeFill.swift`、`LyricsWindowMiniAutoHide.swift`、`LyricsWindowMiniHoverFade.swift`；
  - `DebugLyricsWindowRestore.swift`、`FloatingPanelPlacement.swift`、`LyricsWindowMiniHeader.swift`、`LyricsWindowMiniLyricsLayout.swift`；
  - `TitlebarButtonPlacement.swift`、`TitlebarDoubleClickAction.swift`。
- **自测**：`LyricsWindowFormMorphTests`、`LyricsWindowMiniAutoHideTests`、`LyricsWindowTrafficLightTests`、`LyricsWindowHoverFadeTests`。最后一个由 `LyricsWindowChromeIdleTests` 接替，只留 Core 那条规则。
- **共用文件里随旧窗口一起死掉的部分**：
  - `SettingsDesignSystem` 的 `clearGlassCapsule`、`lyricsWindowFloatingPanelBackground`；
  - `WindowActivation` 管「形态切换」层级的 transition hold；
  - `MotionCoverDemand` 的封面卡计数；
  - `LastfmStatsService.setLocalCoversConsumer`；
  - `PlaybackCoordinator` 的 Spotify Canvas 那一路。

### 6.2 搬走、留下的

- 从删掉的文件里抽出来、别处还在用的：`WindowPlayback`（只剩副屏读的那几项）、`amVibrantColor`、`BackdropNSView`、`EditorialLinkText`（菜单栏面板）、`PlatformLinks.Platform.displayName`、`IdleLastTrack`、`RelativeDayFormat`。
- 原样留下：
  - 共用的：`LyricsLayerList`（副屏、灵动岛）、`AMBackdrop`、`LyricsSyncEngine`、菜单栏、灵动岛、触控栏、OBS / 网页歌词；
  - Core 里还有人用的那几条歌词窗口规则（空状态、字号、景深、文字颜色、启动重开……）；
  - `LyricsWindowTransportKeys`（新窗口照用）；
  - `LyricsWindowActions` 的几个模型（菜单栏面板歌词管理那一格还在用）。
- 重新匹配 / 外部编辑器那一句带「撤销」的回执，原先只在旧窗口的说明条上撤。现在菜单栏面板歌词管理那一格多了「撤销」键（⌘Z）。「换歌就作废」挪进 `LyricsWindowActionNotes` 自己，窗口没开也作废。

### 6.3 设置、搜索、功能清单、本地化

- **AppSettings**：删掉卡拉OK开关、填色、HDR 高亮、玻璃浓淡、Spotify Canvas、全部迷你设置。新加 5 项（§3.2），遥测「改过的设置」名单同步。
- **ConfigPortability**：上面那些键、迷你的会话键、迷你快捷键、`settings:lyricsWindowPreviewMini`、`NSWindow Frame lyrics-window` 追加进 `obsoleteDefaultsKeys`。
- **设置搜索目录**：
  - 歌词窗口那一段重登记：歌词窗口；文字（字体、粗细、字号）；布局（对齐方式、行距、景深模糊）；内容（译文、读音）；背景（动态背景、背景亮度）；网页歌词那一组；恢复默认。
  - 「背景亮度」只在动态背景开着时搜得到（`RowGate`）。
  - 迷你那套标注（`lyricsWindowMini`）整个删了。
  - `shared/settings-catalog.json` 重新导出。
- **功能清单**（`shared/feature-list.json`，16 种语言）：
  - 删掉 HDR 高亮、迷你歌词窗口、迷你窗自动隐藏、Spotify Canvas。
  - 重写这几条：歌词窗口；未播放时（改写菜单栏面板和灵动岛）；动态封面（改到网页歌词下）；播放控制（窗口里用按键和点句跳转）；简介（灵动岛和副屏「⋯」）；换 / 改歌词（右键菜单）；外观（歌词窗口固定深色）。
  - 截屏时隐藏、无歌词时隐藏、广告时隐藏这三条去掉迷你那一处，个数一起改。
  - 「设置、歌词窗口、歌词管理与菜单栏面板的配色」换成新词条「设置、歌词管理与菜单栏面板的配色」。
  - `docs/feature-list*.md` 重新生成，`--check` 通过。
- **菜单栏 / 灵动岛按钮台账**（`shared/quick-controls-ledger.json`）：删掉旧窗口的键，新加的 10 项写明加不加按钮。
- **README（16 种语言）**：改写歌词窗口、悬浮歌词、播控、简介、停播、外观、快捷键、液态玻璃几段，以及隐私那一段（动态封面「副屏有人看时」才取、删掉 Spotify Canvas 那一句、Megalobiz 链接的出处）。
  - 删掉迷你窗口和「停播时在歌词窗口看总览」两条。
  - 写进新事实：Metal 动态背景、⇧⌘F、吸附屏幕中线、每块屏幕各记位置。
  - 歌词源个数那几句没动（引擎测试 `TestDocsSourceCountMatchesSourceCount` 钉着，跑过通过）。
- **深链文档**（`docs/url-scheme*.md`，15 份）：删掉 `toggle-lyrics-window-mini` 那一行和 `quick=mini-window`。
- **本地化**：新加 8 个键（`--add`），删掉 77 个只给旧窗口用的键。删除经 `generate-strings.py` 的 `canonical_text` 写回，再跑一遍生成器。删掉的整条存在 scratchpad `window-replace/l10n/removed-window-keys.json`。
  - 另有 6 个没人用的键不是这次改掉的（「歌词 › 来源 › 匹配算法」那一块），没动。

### 6.4 调试深链和自测

- **深链**：退役 `debug/lyrics-window-controls`、`-pointer`、`-traffic-hover`、`-key`、`-preview`，以及 capture-hide、ad-hide、no-lyrics-hide 的 `mini:` 参数、字体 surface `mini`。
  - `debug/state` 的 `lyricsWindow` 节换成控制器的状态：open、frame、置顶、全屏、动态背景、背景帧数、状态那一句、舞台时钟。
  - `debug/snapshot?window=lyrics-window` 截新窗口：背景离屏画一帧（关了动态背景就是那层纯色底），歌词树按同一时刻再画一份，没有歌词时那一句叠在上面。
- **自测**：旧窗口的源码契约删掉或改指新文件，嵌在里面、管共用代码的几条挪出来留着。新加 lyrics-window 组的「歌词窗口（歌词舞台）」一节：设置叠法、背景亮度、预览示例、窗口接线和旧窗口退役的源码契约。

## 7. 已知缺口

- 网页歌词副屏还是旧那套整页布局和渲染器（样式已改跟歌词窗口走，见 §3.3）。背景亮度、景深、行距这几项副屏的渲染器不认，不跟。
- ~~窗口里没有播控排和进度条~~：已补回左栏「播放器」（封面、歌名、进度条、播放控制、音量，可以隐藏），见 `11-window-player-pane.md`。
- 旧窗口的简介面板、你的常听、Last.fm 喜欢、资料库添加 / 减少推荐、歌词时间轴微调这几项没进右键菜单；它们在菜单栏面板、灵动岛或副屏里还有入口。
- 改设置会重建场景，真窗口可能闪一帧。
- 快捷键回声（`GlobalHotkeys.flashHint`）原先显示在旧窗口的说明条上，现在不再在窗口里显示。
- 只有纯文本的歌没法在本机实测（要用户自己采纳过一条纯文本候选），整页用合成的 `timing="None"` TTML 走同一个场景验过（`U1`）；悬浮歌词那句状态只有源码契约。
- Core 的 `SpotifyCanvas`（地址校验、缓存解码）留着没用上。
- README 的两张主图（`hero-surfaces`、`hero-profile`）还是旧窗口和停播页的截图，说明文字照着图没改，要重新截。

## 8. 验证

- **自测**：`.build/debug/lyrimuse-selftest` 67 组、22182 条断言，只剩 3 条那年今日计划（跟时区有关，改动之前就红）。`gen-feature-list.py --check` 通过，引擎 `TestDocsSourceCountMatchesSourceCount` 通过。
- **装机**：`LYRIMUSE_VERSION=1.15.0 ./build.sh` 装进 `/Applications/Cantilena.app`。
- **截图**：调试深链 `open -g` 发、窗口压在墙纸后面（`invisible=1`）。只用仓库里的合成夹具和程序画的封面，没碰用户的播放器；测完 `debug/restore` 关窗，用户原来那份窗口位置写回去。图在 `window-replace/gallery/`：
  - `A1`–`A5`：调试舞台窗用歌词窗口那份参数放夹具（`Fixtures/lyrics-stage`）。依次是对唱左右分排、中日韩混排、背景人声、长音、只有行时间轴。
  - `B1`–`B3`：真窗口在模拟播放下（`debug/simulate`，不碰播放器）：没有歌词、广告中、未在播放，动态背景上写那一句。
  - `C1`：设置页歌词窗口那一段和预览。截图走 `cacheDisplay`，Metal 背景截不进去，所以那一张只看得到纯色底。
  - `V1`–`V4`：改设置（写偏好、后台重开 App）后截的几组：
    - `V1`：居中、字号 130%、行距 1.4×；
    - `V2`：关景深、关动态背景；
    - `V3` / `V4`：背景亮度 140% / 60%。
    - 整张平均亮度：60% 时 0.225，100% 时 0.291，140% 时 0.357。
    - 测完删掉这几个键，再重开一次。
  - `U1`：没有时间轴的整页（合成的 `timing="None"` TTML，三段），小一号细几档、段间多空，末尾创作者名单和「没有时间轴」那句。
  - `U2`：有时间轴的歌放到末尾，最后一行下面那行「创作者：…」。
- **状态**（`debug/state`）：模拟广告时状态是「广告中」、文档 0 行；模拟停播时是「未在播放」；交还真实播放器后状态为空、文档按当前这首重建。
- **没在屏上实测的**：进出全屏（会切桌面空间，打扰用户）、点句跳转（模拟播放下会把跳转发给真实播放器）。这两条有源码契约兜着。
