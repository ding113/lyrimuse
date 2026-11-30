# 灵动岛歌词换引擎：改用悬浮歌词那条管线，旧渲染整块退役

灵动岛的歌词原来是自己的一套 SwiftUI 渲染：收起时那一行（图层逐字填色、跑马灯、间奏三点、副行），展开后的多行歌词（借旧歌词窗口的 `LyricsLayerList`），还有一行单独的「下一句」预览。这一篇把这三处都换成歌词舞台（见 `02-implementation-plan.md`）：

- 收起那一行、展开那一行用**悬浮歌词的呈现**：当前句加一行副行，换句时上一句上移淡出、下一句从预览位长到正位，同一套弹簧和时机；
- 展开后的多行歌词用**歌词窗口的呈现**（`StageListScene`）；
- 两者跟歌词窗口、悬浮歌词共用数据源、时钟、时间线、行节点、栅格化、动效和空状态。

灵动岛的卡片本身（耳朵、展开头部、进度条、播放控制、快捷操作、换歌翻牌、横幅、报喜、空闲面板、广告那一格）不在这次范围里，原样留着。

悬浮歌词那一半见 `08-overlay-polish.md`，歌词窗口那一半见 `09-window-replace.md`，清理清单照 09 的写法。

## 1. 结论速览

| 形态 | 呈现 | 场景 |
| --- | --- | --- |
| 收起时那一行（稳态，卡片没展开） | 悬浮歌词式：当前句 + 副行（下一句 / 译文 / 读音 / 不显示） | 新的 `StageNotchScene` |
| 展开、没开「多行歌词」 | 同上，下面再多一行「下一句」预览 | 同上 |
| 展开、开着「多行歌词」 | 列表式：3 / 5 / 7 行，当前句在正中那一行，逐字填色，换句整段上滚，点一句跳过去 | 歌词窗口的 `StageListScene` |
| 开着「多行歌词」但这首没有带时间的歌词（状态句） | 一行式，竖直居中在列表那一格 | `StageNotchScene` |
| 广告中 | 广告那一格（倒计时、第几条、跳过广告），不是歌词，照旧 SwiftUI | — |
| 锁屏、镜像到别的屏、设置页编辑台 | 同一个 `NotchLyricsView`，自动跟着换 | — |

- **为什么收起那一行不直接用 `StageOverlayScene`**：悬浮歌词的场景是给一块面板排的（贴边锚定、四周给阴影留白、贴顶时还要给退场留一截、两句同时唱就叠两句、长句先折行）。灵动岛这一格是一条固定高度的槽：要竖直居中、只放一句、绝不折行、放不下先缩再跟唱横滚、不展开背景人声。照这些改悬浮歌词的场景要动五处，而那个文件正有同事在改。所以另起一个兄弟场景 `StageNotchScene`，**行节点、素材仓库、栅格化、时间线、弹簧、间奏点、换句的弹簧参数和时机全用悬浮歌词那一套**，只有「摆在哪」自己算。
- **为什么展开后用列表式**：多行歌词本来就是一段会滚的歌词列表，要点一句跳过去、指针停在哪句哪句变亮，这正是歌词窗口的场景；悬浮歌词的呈现只有当前句和下一句，放不出 3–7 行。
- **参数**：`StageParameterSet` 加第三节 `notch`（调参文件 `lyrimuse-stage-params.json` 写 `{"notch": {…}}` 覆盖）。收起那一行、展开那一行、多行歌词三处都从这一节出，多行歌词在它上面再叠几项（§3.3）。
- **设置**：灵动岛现有的歌词设置全部对得上新参数，**沿用原来的键，一个都不退役**；不加新设置。只改两条说明文字（§5）。
- **退役**：旧的行视图、展开列表、只给它们用的跑马灯 / 间奏三点 / 排字修饰、按灵动岛宽度断句那一路、派生字体、测试和词条，清单见 §7。

## 2. 架构

```
PlaybackCoordinator ──► StageLiveSource ──► FloatingLyricsSource ──► NotchStageSource（一份，全部灵动岛共用）
                         (桥接 + 聚合 TTML)    (广告 / 口白 / 纯音乐 / …      (卡拉OK关 → 压成整行；
                                                 状态句)                         对齐不是「自动」→ 不分对唱)
                                                                                     │
          ┌──────────────────────────────────────┬───────────────────────────────────┤
          ▼                                      ▼                                   ▼ (状态句换成空文档)
 StageHostView(kind: .notch)           StageHostView(kind: .notch)          StageHostView(kind: .window)
 StageNotchScene · 收起那一行             StageNotchScene · 展开那一行           StageListScene · 多行歌词
```

- **数据源**：`NotchStageSource` 包一份 `FloatingLyricsSource`（悬浮歌词那个类，状态句的判定链同菜单栏、悬浮歌词，Core `LyricsLineDisplay`），整个 App 一份：主灵动岛、镜像副本、锁屏那一扇、设置页编辑台都读它，桥接和聚合 TTML 每首只做一次。它再做两件只属于灵动岛的事：
  - 「卡拉OK效果」关着：每行压成整行（主唱、背景人声各压成一个音节），舞台按「整首逐行」一起亮；
  - 「对齐方式」不是「自动」：去掉演唱者，不分对唱，所有行按选的对齐排。
- **宿主**：每块舞台一个 `StageHostView`（显示链接、时钟、外部修正都跟别的表面同一份），`kind: .notch` 挂 `StageNotchScene`，多行歌词用 `kind: .window` 挂 `StageListScene`。
- **SwiftUI 接线**：`NotchStageLyricsView`（`NSViewRepresentable`）放在原来歌词文字那一格。容器视图 `hitTest` 返回 nil：悬停判定、点封面、穿透、拖进度条都照旧归 SwiftUI 和窗口；多行歌词的悬停、点按由 SwiftUI 那一层接住再问场景是哪一行（同旧列表的做法）。
- **参数和唤醒**：`NotchStageLyrics.shared` 订阅灵动岛那几项设置和调参文件，算出每块舞台的参数推过去；播放状态、位置、歌词偏移、歌词换了时叫醒停着的舞台。

## 3. 参数

### 3.1 `notch` 这一节（`StageSurfaceParameters.notchSurface`）

在默认参数（窗口那一份）上改：

| 项 | 值 | 来由 |
| --- | --- | --- |
| 字号 | 固定 13pt（设置「字号」11–17 覆盖） | 旧灵动岛主行 |
| 字重 | semibold（设置「粗细」覆盖） | 旧灵动岛默认 |
| 对齐 | 居左（设置「对齐方式」覆盖） | 旧灵动岛默认 |
| 小字号自动加粗 / 加字距 | 关（`smallFontSizeThreshold = 0`） | 灵动岛全是小字号，用户选的粗细就是画出来的粗细 |
| 字距 | 0 | 同悬浮歌词 |
| 合成 | normal | 卡片底可能是毛玻璃、封面模糊，不是动态背景 |
| 未唱部分 | 0.35 | 旧灵动岛 `WordKaraokeGradient.dimOpacity`，跟舞台默认一致 |
| 下一句的字 | 0.55 × 整行 0.82 ≈ 0.45 | 旧副行「下一句」45% |
| 译文 / 读音 | 0.75 / 0.6 | 旧副行 |
| 副行字号 | 固定 11pt（`notch.secondaryFontSize`），比例按主行字号现算 | 旧副行；设置里「副行和下一句预览固定 11pt」这句仍然成立 |
| 主句与副行间距 | 0.23 em（13pt 时 3pt） | 旧 `NotchLyricRowMetrics.lineSpacing` |
| 景深 | 关 | 小字一糊就看不清（旧列表同一个理由） |
| 文字阴影 | 贴字一层：黑、σ 0.15 em、0.45、偏下 0.08 em；大范围那层 0 | 旧 `notchTextShadow`（黑 0.45、半径 2、下移 1）。卡片可以是毛玻璃，浅色桌面上白字要托一下 |
| 间奏点 | 点径 0.4 em、点距 0.36 em | 旧灵动岛三点（0.40 / 0.375），小字号要补偿，比窗口的 0.32 大 |
| 时间线、时钟、换句弹簧、提前量 | 不改 | 跟悬浮歌词、歌词窗口同一套时机 |

**弥散阴影**：灵动岛的底多半是黑的，悬浮歌词那层大范围暗晕（σ 0.5 em）不需要，在黑底上本来也看不见；只留贴字那一层当文字阴影，跟旧灵动岛观感一致。彩虹那一档不画阴影（字本身拿去当彩虹的遮罩，阴影会被染色）。

### 3.2 `notch.notch`（`StageNotchStyle`，灵动岛专有）

| 项 | 默认 | 说明 |
| --- | --- | --- |
| `secondary` | nextLine | 副行：off / nextLine / translation / romanization（设置「副行」覆盖） |
| `secondaryFallback` | nextLine | 选了译文 / 读音、这首一句都没有时：nextLine / mainOnly（设置覆盖） |
| `expandedPreview` | false | 副行下面再放一行下一句。只有展开那一块开（设置「展开时预览下一句」，副行本来就是下一句时不开） |
| `secondaryFontSize` | 11 | 副行和下一句的字号（点） |
| `previewAlpha` | 0.82 | 下一句整行的不透明度 |
| `rowSpacing` | 0.23 em | 主句（连译文）和下一句之间 |
| `minFitScale` | 0.8 | 长句先整句缩小，不小于这个比例 |
| `scrollAnchor` | 0.45 | 缩到底还放不下：唱到的位置停在可见宽的这个比例处（旧灵动岛跟唱滚动 `MenuBarMarquee.followAnchorFraction`） |
| `edgeFadeWidth` | 10pt | 滚动时两端渐隐（旧 `lyricEdgeFadeWidth`） |
| `statusAlpha` | 0.72 | 状态句（广告中、暂无歌词…）整行压暗，同悬浮歌词 |
| `rainbow` | false | 歌词颜色选了彩虹（设置覆盖） |
| `listFontSize` / `listParagraphSpacing` / `listLines` | 13 / 0.54 em / 5 | 多行歌词（`listLines` 由设置「行数」覆盖） |

### 3.3 设置怎么叠上去（Core `NotchLyricsStyle.applied(to:role:ink:rainbow:)`）

| 设置（键，沿用） | 叠法 |
| --- | --- |
| 字体（`np:notchFontFamilyName`） | `fontFamily` |
| 粗细（`np:notchFontWeight`） | `fontWeight`（六档名字跟舞台的字重表一一对上） |
| 字号（`np:notchFontSize`） | `fixedFontSize`，夹到 11–17；副行比例 = 11 / 字号 |
| 对齐方式（`np:notchLyricsAlignment`） | 自动 → 居左，对唱分左右（起始侧靠左、结束侧靠右，合唱不换边，同悬浮歌词和歌词窗口）；左 / 中 / 右 → 对应对齐，数据源去掉演唱者 |
| 歌词颜色（`np:notchLyricsColor`、`…ColorHex`） | 跟随强调色 → 文字颜色 = 卡片的强调色（稳态、展开各取各的）；自定义 → 那个颜色；彩虹 → 白字当遮罩 + 流动彩虹，未唱 0.45（`RainbowLyrics.unsungOpacity`），不画阴影 |
| 副行（`np:notchSecondaryLine`）、无译文时（`np:notchSecondaryFallback`） | `notch.secondary`、`notch.secondaryFallback`；场景按这首有没有译文 / 读音落成实际那一档（同 `LyricSecondaryLine.resolved`） |
| 展开时预览下一句（`np:notchExpandedShowsNextLine`） | 只给展开那一块：`notch.expandedPreview` |
| 卡拉OK效果（`np:notchLyricsKaraoke`） | 数据源压成整行 |
| 多行歌词、行数（`np:notchExpandedLyricList`、`…Lines`） | 多行歌词那一块：字号 13，行距 0.54 em，左右留 16pt，当前句行顶在 (行数 − 1) / (2 × 行数) 处（3 行 1/3、5 行 0.4、7 行 3/7），译文 / 读音跟副行选的那一档，背景人声在当前句下面展开 |
| 高度（`np:notchLyricRowHeight`） | 还是卡片几何，不进参数：舞台的视口就是那一格 |

只改每帧现读的项（颜色、透明度、下一句开关）时不重排、不重新栅格化；字体、字号、对齐、副行、行数变了才重排。

## 4. 每项能力在新管线里的做法

逐条对照旧灵动岛能做到的事。**不能少做**；少数几处为了跟悬浮歌词统一改了观感，单独标出。

### 4.1 收起时那一行

| 能力 | 旧 | 新 |
| --- | --- | --- |
| 逐字填色 | 图层长图 + 一条硬边扫线 | 舞台的整行扫线（软边 0.75 em、预填、词间停住），同悬浮歌词 |
| 逐字上浮、长音强调和辉光 | 没有 | 有，同悬浮歌词（CJK 逐字上浮、拉丁长音放大发光） |
| 只有逐行时间的歌 | 整行一起亮 | 整首逐行时一起亮（淡入 300ms）；逐字歌里夹的逐行句按行时长扫过 |
| 卡拉OK效果关 | 压成整行 | 数据源压成整行，一起亮 |
| 长句 | 立刻跑马灯：逐字句跟唱滚动（唱到的字停在 45% 处），逐行句来回滚 | **先整句缩小**（不小于 0.8×），**缩到底还放不下再跟唱横滚**：唱到的位置停在可见宽 45% 处，弹簧跟着走；从右往左的文字反过来滚。滚动时两端各 10pt 渐隐，到头的那一端不淡 |
| 副行：下一句 | 11pt 一行字，45%，装不下尾部省略号 | 下一句那一整行（同一个行节点）缩到 11pt、整体 45% 摆在副行位；换句时它长到主位（悬浮歌词的换句动效）。装不下也先缩，再放不下两端渐隐（不滚，没在唱） |
| 副行：译文 / 读音 | 11pt，75% / 60%，装不下省略号 | 行节点自带的译文 / 读音段落，11pt，75% / 60%。装不下先缩，再放不下跟着主句按比例横滚（主句唱到哪个比例，它就滚到哪个比例） |
| 副行：无译文 / 无读音时 | 按整首换成下一句或只显示歌词 | 同一条规则，场景按这首文档判 |
| 对齐方式 | 只管装得下的句子；自动 = 按对唱声部，合唱居中，没对唱靠左 | 只管装得下的句子；自动 = 对唱分左右，**合唱不换边**（同悬浮歌词、歌词窗口的 Apple Music 规则），没对唱靠左 |
| 对唱 | 自动对齐时谁唱靠谁那边 | 同上；两人同时唱时只放后开始的那一句（槽只有一行高） |
| 背景人声 | 主行里不单独显示 | 不展开（槽只有一行高）；展开后的多行歌词里在当前句下面展开 |
| 间奏 | 「•••」三点，**任何**句间空档都画 | 舞台的间奏点（入场、呼吸、退场同悬浮歌词），**跟时间线的间奏门槛走**（现为间奏 6 s、前奏 5 s，`StageTimelineConfig`）。短空档留着上一句，到点直接换句（统一观感，见 §6） |
| 前奏 | 三点 | 前奏够时间线的前奏门槛（现为 5 s）时三点，下一句（第一句）按副行规则排在下面；更短时第一句直接放在主位、不亮 |
| 歌词颜色 | 强调色 / 自定义 / 流动彩虹 | 同；彩虹用同一个 `RainbowGradientDriver`（全进程同一相位），暂停、看不见、减弱动态效果时停在此刻的相位上 |
| 自定义色的未唱部分 | 提亮过的不透明色（深色不沉底） | 统一按未唱 0.35 打折。深色自定义色未唱部分会更暗（§9） |
| 字体、粗细、字号 | 主行跟设置；副行固定 11pt、细一档 | 主行跟设置；副行固定 11pt，**字重跟主行一样**（舞台的字重表一行一个，跟悬浮歌词一致）。设置里「粗细」的说明随之去掉「细一档」 |
| 文字阴影 | 黑 0.45、半径 2、下移 1 | 贴字一层模糊剪影，同参数（§3.1） |
| 状态句 | 广告中 / 口白 / 纯音乐 / 暂无歌词 / 仅有纯文本，无时间戳 / 歌词引擎未运行 / 网络连接失败 / 搜索歌词中…，70% | 同一条判定链（`FloatingLyricsSource`），72%。纯文本改用悬浮歌词那句「纯文本（无时间戳）」 |
| 没有曲目 | 整行留空（卡片不留这一格） | 不变（卡片几何没动） |
| 「♪」占位 | 有曲目、没有当前句也没有间奏时 | 没有了：舞台这时放下一句（不亮）或间奏点 |
| 广告 | 广告那一格（倒计时、第几条、跳过广告） | 不变，那一格不是歌词，照旧 SwiftUI |
| 封面缩略图（左 / 右，点了开歌词窗口） | HStack 兄弟 | 不变；舞台吃剩下的宽 |
| 横幅盖住、换歌翻牌让开 | 透明度切换 | 不变；藏着的那块舞台停表 |
| 悬停时淡化（穿透） | 窗口的图层遮罩 | 不变：遮罩挂在宿主视图上，舞台在它下面一样被淡化 |
| 点击 | 歌词文字不接点击 | 不变（容器不接鼠标） |
| 主行选哪一句 | 副行关时「唱完就切、提前亮出下一句」，开时当前句 | 舞台的锚（高亮时钟 + 预测提前量 350–500ms），跟悬浮歌词同一个时机 |
| 按灵动岛宽度断句 | 有（`LineLayoutWidthReporter` → `LineLayoutBudgets`） | 退役：舞台自己缩、滚，一句就是一句（同新悬浮歌词） |

### 4.2 展开后

| 能力 | 旧 | 新 |
| --- | --- | --- |
| 展开那一行 | 同一份行视图，展开宽 | 第二块 `StageNotchScene`，展开宽 |
| 「下一句」预览 | 进度条上方一行 11pt、50% 的字 | 展开那块舞台往下多占 17pt（几何不变，`NotchExpandedMetrics.lyricPreviewBlock`），副行下面再放下一句那一整行（同一个行节点，换句时长上来）。展开区原来那一行字的位置留空，进度条和按键不挪 |
| 多行歌词 | `LyricsLayerList`，13pt，3/5/7 行，当前句正中，上下边渐隐，不糊 | `StageListScene`，13pt，3/5/7 行，当前句正中（§3.3），上下边各 6pt 渐隐，不糊，非当前行 0.98× 缩小、按远近变淡（歌词窗口那套） |
| 多行歌词：译文 / 读音 | 跟副行 | 跟副行 |
| 多行歌词：卡拉OK关 | 压成整行 | 数据源压成整行 |
| 多行歌词：对齐 | 强制贴一边，自动时按声部 | 同；居中时整列居中 |
| 多行歌词：间奏 | 「•••」占一整行 | 舞台间奏点（门槛同上） |
| 多行歌词：点一句跳过去、悬停变亮 | SwiftUI 接鼠标，问列表是哪一行；只在播放器能跳转时 | 同；悬停那一行垫一层淡白底块（歌词窗口那一块） |
| 多行歌词：颜色 | 自定义色跟，彩虹不跟 | 同 |
| 多行歌词：没有带时间的歌词 | 列表空着 | 这一格改放一行式的状态句（竖直居中） |

### 4.3 别的宿主

- **锁屏**（`NotchLockScreenPresenter`）、**镜像到别的屏**（`NotchMirrorManager`）：都是完整的 `NotchLyricsWindowController` + `NotchLyricsView`，自动用新管线，读同一份数据源。
- **设置页编辑台 / 预览**（`NotchEditorStage` + `NotchPreviewChrome`）：同一个 `NotchLyricsView`，舞台跟着换；设置窗口看不见时停表（`previewHostVisible` → `notchCardLayerActive`）。预览照旧放正在播的歌，没在放就是空闲卡片。

## 5. 设置

- **沿用，一个不退役**：字体、粗细、字号、对齐方式、歌词颜色（+ 自定义色）、副行、无译文时、展开时预览下一句、卡拉OK效果、高度、多行歌词、行数、显示封面 / 封面位置、悬停时淡化、收起时显示歌词。键名、默认值、配置导出、遥测都不变，`ConfigPortability.obsoleteDefaultsKeys` 不加键。
- **不加新设置**：长句缩放的底线、滚动锚点、副行字号这些都放进调参文件的 `notch` 节。
- **改的两条说明**：
  - 「对齐方式」：自动那一档的合唱从「居中」改成「不换边」，说明换成新词条「仅作用于能完整显示的句子；「自动」按对唱声部分左右，合唱不换边，无对唱信息时靠左」（15 种语言）。
  - 「粗细」：去掉「副行和展开时的下一句预览比主行细一档」这条说明（不再成立）。
- 设置搜索目录、功能清单的设置路径都没变，`shared/settings-catalog.json` 不用重新导出（文案只改了一条帮助气泡，目录里不存帮助文字）。

## 6. 跟悬浮歌词统一而改了观感的几处

原版 Apple Music 没有灵动岛，这里的原则是跟悬浮歌词同一套动效和时机：

1. **间奏点的门槛**：旧灵动岛任何空档都画三点；现在同悬浮歌词、歌词窗口，跟时间线的间奏门槛走（现为 6 s，`StageTimelineConfig`）。
2. **换句时机**：旧的「副行关着时提前亮出下一句」（`CompactLyricLead`）换成舞台的锚（预测提前量 350–500ms）。
3. **合唱**：自动对齐时合唱不再居中，跟着当前这一侧。
4. **长句**：先缩小再滚，而不是一上来就滚。
5. **副行字重**：跟主行一样，不再细一档。
6. **逐字填色**：软边扫线、预填、上浮、长音强调和辉光都有了（旧灵动岛是硬边扫线、没有动效）。

## 7. 清理清单（计划）

### 7.1 删掉的文件

- App：`UI/NotchExpandedLyricList.swift`（旧多行歌词）、`UI/LyricsGapDots.swift`（只有灵动岛那一行在用的三点）、`UI/LyricTypesettingModifier.swift`（只有灵动岛的 SwiftUI 歌词字在用）。

### 7.2 改掉的部分

- `NotchLyricsView+LyricRow.swift`：主行、副行、逐字图层行、状态文字、间奏三点整块删掉，换成舞台；封面缩略图、广告那一格、音浪振幅留着。
- `NotchLyricsView.swift`：多行歌词那一格换成舞台列表；删 `notchLyricPaint`、`lyricListTint`、`lyricsRainbowFlowing`、`reportsLineLayout`。
- `NotchLyricsView+Expanded.swift`：「下一句」那一行字换成同高的空位（下一句画在展开那块舞台里）。
- `NotchPlayback.swift`：删只给旧行视图用的订阅（要画哪一句、副行文字、下一句、下一句的声部、间奏窗口、占位、填色停稳、对齐、主行行高、字号、副行字体、AppKit 主行字体、自定义未唱色、纯文本标记）。
- `NotchChromeSource.swift`：删 `singleLineOpticalLift`、`lyricEdgeFadeWidth`。
- `NotchWindowRoot.swift`、`NotchLyricsWindowController.swift`：删「按宽度断句只让主实例报」那一对（`reportsLineLayoutWidth`）。
- `LineLayoutBudgets.swift`：删灵动岛那一路和 `LineLayoutWidthReporter`。灵动岛那一面（`LocalPlaybackSource.notchLyrics`，换歌翻牌、音浪、复制当前歌词还在读）从此不按宽度拆句。
- `AppSettings.swift`：删派生字体 `notchSecondaryFont`、`notchMainNSFont`、`notchSecondaryNSFont`（广告那一格还用 `notchMainFont`、`notchMainDetailFont`）。
- Core：
  - `NotchExpandedMetrics`：删旧列表的摆法（`lyricListActiveAnchor`、`lyricListEdgeFade`、`LyricListPlacement`、`lyricListPlacement`）；多行歌词那一格的高度算术留着（卡片几何）。
  - `LyricSecondaryLine`：删只给旧行视图用的 `expandedNextLine`、`expandedPreviewText`、`showsLyricListSecondary(in:)`。
  - `LyricsWindowRules.swift`：删 `MiniLyricsSelection`（只有旧多行歌词在用）。

### 7.3 留下的

- `LyricsLayerList`：网页歌词副屏还在用，这次不动副屏。
- `OverlayScrollingLyricRow`、`MarqueeText`、`LayerMarquee`、`WordKaraokeGradient`、`RainbowFlow`：菜单栏、触控栏、OBS、耳朵里的歌名还在用。
- `LyricSecondaryLine` 其余部分、`CompactLyricLead`、`NotchLyricRowMetrics`、`NotchLyricsColor`：菜单栏、触控栏、卡片几何还在用。
- `LocalPlaybackSource.notchLyrics`：换歌翻牌的时机、音浪、复制当前歌词。
- 调试深链 `debug/notch-lyrics-color`、`debug/notch-lyric-list`：改的是设置，设置还在，照用。

### 7.4 本地化

- 新加 1 条（对齐方式的说明）。
- 删掉只给旧行视图、旧说明用的：「仅有纯文本，无时间戳」、旧的对齐说明、旧的粗细说明（删前 grep 确认没有别的调用点）。

## 8. 性能

灵动岛几乎一直在屏上，规矩照现有表面：

- **看不见就停表**：藏着的那一块（稳态 / 展开两份轮流显示、横幅盖着、换歌翻牌盖着、卡片收起）、窗口看不见（锁屏、屏保、熄屏、收走）、设置窗口看不见（编辑台）时，宿主的显示链接整个暂停（`StageHostView.isSuspended`），画面停在最后一帧，淡出那几帧照样是对的。
- **停着就停表**：没在播放、场景停稳（弹簧、过渡、素材都完了）1 秒后整个暂停；播放状态、位置、歌词偏移、歌词或状态变了、设置变了、素材建好时叫醒。别的表面停着时降到 10fps，灵动岛常驻屏上，干脆停掉。
- **只建屏上附近的素材**：一行式只建主句、下一句和后面两句；列表只建视口附近 ±2 句（场景原有的规矩）。栅格化在后台。
- **一份数据源**：桥接、聚合 TTML 每首一次，所有灵动岛共用。

## 9. 已知风险、跟设计的出入

- **彩虹那一档用「内容层当遮罩」**(`StageNotchScene.mountRainbow`):场景根图层是翻转坐标(y 向下),内容层挂成遮罩后字是不是还正着,没法不跑就确认(旧的图层行在不翻转的树里这样做过,网页副屏的图层列表在翻转的视图里用位图当遮罩是正的)。字倒了就改成把彩虹那一层放进一个同样翻转的宿主里。
- **自定义色未唱部分**:旧的是一份提亮过的不透明色,新的是按颜色亮度给未唱不透明度(`NotchLyricsStyle.unsungAlpha`,黑底上不暗于白字打 0.35 的折,封顶 0.85),封面取色那一档也按这条走。当前句没唱到的部分(`selectedTextAlpha`)和已选中未开唱的行(`selectedUpcomingTextAlpha`,两项按 18 文档的新含义)都按这条给,`StageNotchScene.setParameters` 把两项都当每帧现读的项。色相不变,观感接近旧的。
- **副行字重**跟主行一样(不再细一档),设置里「粗细」那条说明已经去掉。
- **展开那一行的封面、广告那一格**钉在 `lyricRowHeight` 那一截里,下一句画在下面多出来的 17pt 里(展开区原来那一行字的位置留空)。

## 10. 进度(2026-11-30,收尾于用户放行编译之前)

**状态**:设计和实现都写完了,一行都没编译过、没跑过测试、没装机。旧代码删到底,新接线都接上了,工作区里灵动岛这部分是一致的(没有删一半的东西)。所有锁已释放。

### 10.1 做了什么

- **新文件**:
  - Core `LyricsStage/StageNotchStyle.swift`:`StageNotchStyle`(参数节里灵动岛专有的几项)、`StageNotchRole`、`StageSurfaceParameters.notchSurface`、`NotchLyricsStyle`(设置 → 参数,`unsungAlpha`)、`StageNotchDocument.prepared`(卡拉OK关压成整行、非「自动」去掉演唱者)、`StageNotchFit`(缩放、唱到哪、横滚偏移、两端渐隐、多行歌词的锚)。
  - App `LyricsStage/StageNotchScene.swift`:一行式场景 + `StageNotchLayout`(一句一行、先缩再滚)。
  - App `LyricsStage/NotchStageLyrics.swift`:`NotchStageLyrics`(参数、唤醒、调参文件)、`NotchStageSource`、`NotchStageListSource`、`NotchStageNSView`(停表、多行歌词渐隐与悬停 / 点按)、`NotchStageLyricsView`(SwiftUI)。
- **改的共用文件**(改动集中、只加不重排):
  - `StageParameters.swift`:`StageSurfaceParameters.notch`、`StageParameterSet.notch`(merged / defaultsJSON)。
  - `StageHostView.swift`:`Kind.notch`、`notchScene` 的六处接线、`isSuspended`、`isIdle`、debugState 的 `suspended`。
  - `LyricsStageWindow.swift`:调参文件重读后通知 `NotchStageLyrics`。
- **灵动岛视图**:`NotchLyricsView+LyricRow.swift` 重写(歌词那一格换成舞台,留封面、广告那一格、音浪振幅);`NotchLyricsView.swift`(两份歌词行、多行歌词换成舞台;多行歌词在没有带时间的歌词时让给展开那一行);`NotchLyricsView+Expanded.swift`(「下一句」那一行留空位);`NotchPlayback.swift`(删 20 多个只给旧行视图用的订阅,加 `hasTimedLyrics`);`NotchChromeSource.swift`、`NotchWindowRoot.swift`、`NotchLyricsWindowController.swift`(删按宽度断句那一对,debugState 加 `stage`)、`NotchEditorStage.swift`(注释)。
- **删掉的文件**:`UI/NotchExpandedLyricList.swift`、`UI/LyricTypesettingModifier.swift`。
- **删掉的部分**:`LyricsGapDots.swift` 里只给灵动岛用的 `LyricsGapDotsView`、`GapDotsLayer`(`GapDotsNSView` 网页副屏还在用,留着);`LineLayoutBudgets.swift` 的灵动岛那一路和 `LineLayoutWidthReporter`;`AppSettings` 的 `notchSecondaryFont`、`notchMainNSFont`、`notchSecondaryNSFont`(遥测排除名单同步);`OverlayScrollingLyricRow` 里只给灵动岛用的 `notchCardLayerActive` 停表;Core 的 `NotchExpandedMetrics` 旧列表摆法、`LyricSecondaryLine.expandedNextLine / expandedPreviewText / showsLyricListSecondary(in:)`、`MiniLyricsSelection`、`NotchLyricsColor.customUnsungRGB`。
- **设置**:键全部沿用,没有退役键、没有新设置。「对齐方式」说明换新词条,「粗细」说明去掉。设置搜索目录「长句拆分」「短句合并」的关键词去掉「灵动岛」(目录 JSON 不含关键词,不用重新导出)。
- **本地化**:新加 1 条(对齐方式的新说明,15 种语言),删 1 条(「主行的字重；副行和展开时的下一句预览比主行细一档」,删掉的整条存在 scratchpad `notch-stage/removed-keys.json`)。「仅有纯文本，无时间戳」和旧对齐说明还有别处在用(歌词搜索、触控栏),留着。生成器跑过,.strings 已更新。
- **功能清单**(`shared/feature-list.json`,16 种语言):`notch-lyrics` 加一句歌词怎么画,`split-join-lines` 去掉灵动岛。
- **README**(16 种语言):灵动岛那一条加一句歌词怎么画。
- **台账**(`quick-controls-ledger.json`):没有新设置、没有删设置,不用改(检查脚本报的两条是悬浮歌词那边的「译文字号」「读音字号」,不是这次的)。
- **自测**:旧灵动岛歌词的断言删掉或改指新文件(`NotchTests`、`SourceContractTests`、`TouchBarTests`、`SyncEngineTests`),写法照 09 §6.4:几何(行高、列表格高)照旧钉,接线改成钉新文件,旧代码退役用反向契约(视图里不再有旧行视图、旧跑马灯歌词、旧三点、按宽度断句、内联的状态句判定链、自己排的下一句)。收尾时把这几处测试里引用的源码文字逐条对过现在的文件。

### 10.2 还没做(待做)

1. ~~新的行为测试组~~ **已写(统一编译之后,还没编译、没跑)**:新组 `notch-stage`(`lyrimuse-selftest/NotchStageTests.swift`,`main.swift` 已登记),覆盖 `NotchLyricsStyle.applied`(三种角色的字号夹取 / 副行比例 / 粗细 / 对齐 / 颜色与未唱两档 / 彩虹 / 下一句预览 / 多行歌词的行数、锚、小字)、`StageNotchStyle.resolvedSecondary`(有无译文读音、两种回退、原文照抄与空白不算、状态句与空文档原样)、`StageNotchDocument.prepared`(压成整行、背景人声、逐行句不动、去演唱者、状态句原样)、`StageNotchFit`(缩放与封底、跟唱位置含从右往左、横滚、进度、两端渐隐、列表锚)、调参文件的 `notch` 节(覆盖、深合并保默认、坏节报错、模板读回),外加三条接线契约(宿主建灵动岛场景、整个停表、调参文件重读)。
2. **`docs/feature-list*.md` 没重新生成**:`gen-feature-list.py` 这会儿报悬浮歌词那边的「译文字号」不在设置目录里(要先用 selftest 二进制重新导出 `shared/settings-catalog.json`,那是悬浮歌词那位的改动),导出之后再跑 `python3 scripts/gen-feature-list.py` 和 `--check`。
3. **`LyricsLayerList` 里只给旧多行歌词用的旋钮**(`handle` / `hoverLine` / `interactive: false` / 灵动岛的 `placement`)没删:这次不动副屏,留到副屏换引擎时一起清。
4. 设计里「状态句在多行歌词那一格竖直居中」用的是展开那一行改高度,没在屏上看过。

### 10.3 恢复构建后的验证顺序

1. **编译**:`cd lyrimuse && swift build`。最可能报错的地方(都是不靠编译器写的):
   - `StageNotchScene.swift`:`rainbowApplied` / `appliedFades` 的具名元组赋值、`StageLineLayouts(...)` 成员逐一初始化的参数顺序、`StageNotchLayout.place` 两个重载、`node.main.layer` / `node.translation` 的访问级别。
   - `NotchStageLyrics.swift`:`NSHashTable<NotchStageNSView>`、`dismantleNSView(_:coordinator:)` 的签名、`NotchStageLyrics.hex` 标了 `nonisolated`、`@State private var handle = NotchStageHandle()`(同旧 `LyricsLayerListHandle` 的写法)。
   - `NotchPlayback.swift`:`Publishers.CombineLatest3(...).map { $0 && !$1 && !$2 }` 的类型推断(数组字面量很长,推断慢可能超时,超时就拆成单独一行)。
   - `NotchLyricsView+LyricRow.swift`:`HStack(alignment: .top)` 里条件封面、`Group { if … else … }` 两个分支的类型。
   - `StageHostView.swift`:另两位同事也在改,合并后看 `renderFrame` 里 `notchScene` 那两行还在不在。
2. **自测**:`.build/debug/lyrimuse-selftest -f notch`(连带 `notch-stage`)、`-f contracts-surfaces`、`-f contracts-core`、`-f touch-bar`、`-f lyrics-stage`、`-f sync-engine`、`-f settings`,再跑全量(`TZ=Asia/Shanghai`)。
3. **再生成**:设置目录(`LYRIMUSE_WRITE_SETTINGS_CATALOG`,拿 catalogs 锁)→ `gen-feature-list.py` → `--check` → `check-quick-controls.py`。
4. **装机后截图清单**(灵动岛各形态,用 `debug/simulate` 合成播放 + 仓库夹具,不碰用户的播放器):
   1. 收起那一行:逐字歌、逐行歌、卡拉OK关;副行四档(不显示 / 下一句 / 译文 / 读音)各一张;换句那一下连拍(上一句上移淡出、下一句长到正位)。
   2. 长句:缩小但放得下的一句;缩到底还放不下、唱到中段(看横滚停在 45%、两端渐隐、到头那一端不淡);译文比原文长的一句。
   3. 对齐四档 × 对唱夹具(`duet-overlap`):自动分左右、合唱不换边;左 / 中 / 右整首同一侧。
   4. 间奏(跟时间线的间奏门槛走,现为 6 s)三点、前奏三点 + 下一句;短空档不出点。
   5. 状态句:暂无歌词、纯音乐、搜索歌词中…、纯文本(无时间戳)、口白;广告那一格(倒计时、跳过广告)不变。
   6. 歌词颜色三档:强调色(换两张封面看颜色跟着变)、自定义深色(看未唱部分不沉底)、彩虹(**看字是不是正的**、在流动、暂停时停)。
   7. 展开、关着多行歌词:开 / 关「展开时预览下一句」,下一句在进度条上方那一行。
   8. 展开、开着多行歌词:3 / 5 / 7 行,当前句在正中那一行,上下边渐隐,悬停那一行的淡白底块,点一句跳过去;带译文的夹具;没有歌词时那一格写状态句。
   9. 毛玻璃风格 + 浅色桌面:文字阴影托得住白字。
   10. 锁屏、镜像到第二块屏、设置页编辑台预览(缩放过的那一档也看一眼)。
5. **性能**:`debug/state` 的 `notch.stage.views[*]`:收起时展开那两块 `active=false`、`suspended=true`;暂停一秒后在屏那一块 `idleStopped=true`;播放时只有在屏那一块在跑。拿活动监视器看暂停时 Cantilena 的 CPU 是不是归零附近。

### 10.4 统一编译之后(整包零报错)的 8 条自测失败

全是还在核旧实现的契约,没有测出功能退化,已逐条改指新实现(没编译、没重跑):

- **订阅总偏移**:舞台每帧按 `lyricsTimelineMs()`(位置 + 总偏移)取时间,偏移一变下一帧就到位;停表时 `NotchStageLyrics` 订阅了 `$currentLyricsOffsetMs`,会叫醒重画。契约改钉这两处。
- **主行取句 / 间奏三点(4 条)**:取句、间奏点都在 `StageNotchScene`(时间线焦点、舞台间奏点,门槛跟时间线的间奏门槛走(现为 6 s),是 §6 定下的统一观感),契约改钉场景,卡片里改成反向契约。
- **电台「口白」**:两份歌词行读悬浮歌词那个数据源,口白那句从 `FloatingLyricsSource` 来;多行歌词的 `hasTimedLyrics` 在口白、广告期间为假,让给那一行。契约改钉这两处。
- **对齐分段控件只该有两份**:悬浮歌词那份随 `OverlayStyleSettingsRows.swift` 被同事删掉,改成只剩一份。
- **悬浮歌词的断句预算**:那份预算随旧 OBS 样式退役(15 章),改成反向契约。
