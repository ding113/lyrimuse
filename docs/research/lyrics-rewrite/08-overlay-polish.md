# 悬浮歌词打磨：新悬浮歌词接管、旧悬浮歌词退役

歌词舞台（Core Animation 管线，见 `02-implementation-plan.md`）里的悬浮窗场景 `StageOverlayScene` 现在就是「悬浮歌词」本身：

- 菜单栏、菜单栏面板、设置、快捷键、动作深链、引导页都开关它；
- 旧的 SwiftUI 悬浮歌词（`LyricsOverlayView` 一族）连同它的编辑台、抽屉、设置项、搜索条目、功能清单条目、调试入口、自测和本地化键一起退役。

这一篇记接管后的行为、调的参数、实测数字和清理清单。图和原始数字在本机 scratchpad 的 `overlay-polish/`（不入库）。

## 1. 结论速览

- **开关**：全局快捷键默认 **⇧⌘F**，可在设置里改或清空。旧悬浮歌词的显示状态、位置、锁定和快捷键都迁过来了。
- **位置**：
  - 默认在屏幕底部居中，底边离可见区底边 10%。
  - 每块屏幕各记一份位置，换屏、断屏、改分辨率后按比例还原。
  - 拖动时靠近屏幕竖直中线（±12 pt）会吸附：出现一条细参考线，触控板给一下 `.alignment` 触感。
  - 吸附状态会记住，换屏后仍然正中。
- **锁定 = 整扇窗点击穿透**。解锁后只有字所在的那块接鼠标，最小 8 em × 1.6 em，所以一个字的短句也好抓。别处照旧穿透。
- **长句**：先折行（默认每句最多 2 行），放不下再整句缩小（最小 0.72×）。实在还放不下，整块按锚定的那条边等比缩小，**不裁切**。
- **窗口尺寸固定**，换句不改窗口大小，所以不抖。
- **对唱**：默认分左右，走一条居中的 22 em「对唱栏」，屏幕很宽时两人也不会被拉到屏幕两头。也可改成用颜色区分。
  - 两人同时唱时最多并排两句，各带译文。
  - 背景人声、读音、译文按层级缩小、压暗。
- **译文、读音、下一句字号**：设置「文字」组里分别调，存的是占「字号」的百分比（默认 62% / 58% / 70%，就是原来写死的比例），面板高度跟着只增不减。见 §10。
- **可读性**（离屏可读性台，p10 边缘对比度，门槛 3.0）：
  - 白底最低值从 2.94（不过）升到 **3.52**；六种背景、11 个时刻全过。
  - 下一句预览：白底 1.98 → 2.64，高频纹理 1.17 → 2.57。
- **实机截图**：调试入口 `debug/stage-capture`（ScreenCaptureKit）做好了，屏幕录制权限已请求一次，写这篇时还没批（见 §7）。

## 2. 接管与开关

**控制器**：`FloatingLyricsController.shared`（App 侧 `LyricsStage/FloatingLyricsController.swift`）是唯一入口。

- 显示/隐藏写 `AppSettings.classicOverlayEnabled`，键名沿用 `np:classicOverlayEnabled`，老用户的开关状态原样保留。
- 锁定写 `lockPosition`。
- 面板只在要显示时才创建，隐藏时关掉并释放。

**入口改接**：

| 入口 | 现在的接法 |
| --- | --- |
| 动作 `toggleOverlay` / `lockPosition` / 字号放大缩小 / `toggleAllLyrics` | `LyrimuseActionRunner`。快捷键和 `action/…` 深链共用 |
| 菜单栏面板、右键菜单 | `MenuBarPanel`、`MenuBarStatusMenu`、`MenuBarPanelQuickSettings` |
| 引导页、自动隐藏行 | `OnboardingView`、`AutoHideSettingsRows` |
| 快捷键提示 | `GlobalHotkeys.flashHint`：悬浮歌词在屏上时，提示画在悬浮歌词里 |

**自动隐藏**（与旧版同一组设置，都订阅着当场生效）：

- 暂停时隐藏、纯音乐/无歌词时隐藏（`NoLyricsAutoHide`）、广告时隐藏、全屏 App 时隐藏；
- 截屏时隐藏：`sharingType = .none`。调试入口开出来的那扇例外，要能被截图。

**没歌词时显示一句状态**：广告中 / 口白 / 纯音乐 / 暂无歌词 / 歌词引擎未运行 / 网络连接失败 / 搜索歌词中…

- 判定链跟菜单栏那一行共用 Core `LyricsLineDisplay`（`FloatingLyricsSource`）。
- 同一条管线画，透明度 72%，不做逐字填色。

## 3. 快捷键

**默认值**：`LyrimuseAction.defaultShortcut` 只给 `toggleOverlay` 一个默认值，即 ⇧⌘F。

- 全 App 只经 `KeyboardShortcuts.Name(action)` 一个入口造名字。
- KeyboardShortcuts 的 Name 判等含默认值，如果有两处各造各的，撞键检查会跟自己撞。
- 默认值只在这个名字从没存过时写入：
  - 录过别的键的老用户保留自己的；
  - 清空过的存 `false`，也保持清空。

**这台机器**：Cantilena 从上游导入过一个 ⌘F 绑定。已删掉 `KeyboardShortcuts_toggleOverlay`，现在是 ⇧⌘F（`carbonModifiers 768`）。

**冲突**：全局热键优先于 App 内快捷键，注册后下面这些 App 里按 ⇧⌘F 会被悬浮歌词吃掉。在意的话到「设置 › 快捷键」或悬浮歌词那一页改掉。

- Finder「前往 › 最近使用」；
- Xcode「在项目中查找」；
- VS Code「在文件中查找」。

本 App 自己的菜单只用 ⌘F（歌词管理、设置搜索），不冲突。

## 4. 位置、拖动与吸附

**存法**：Core `StageOverlayPlacement`，可编码，存可见区的比例。

- `centerX`：栏中点。
- `edgeY`：锚定的那条边。
- `anchorsTop`：放在屏幕上半就贴顶排、下半就贴底排，按字的竖直中点判。
- `snappedX / snappedY`：吸附标记。

**持久化**：

- 按 `ScreenIdentity` 每屏一份，存 `np:floatingLyricsPlacements`（JSON）。
- 「家」屏存 `np:floatingLyricsHomeScreen`。
- 家屏拔掉时借主屏显示，不覆盖原位置；插回来回家。

**面板尺寸**（`StageOverlayGeometry.panelSize`）：

- 宽 = 栏宽（可见宽 × 最大宽度，≥ 12 em）+ 两边留白；
- 高 = 字号 × 11 em + 留白，不超过可见高的 45%，不少于 4 em；
- 字在面板里贴锚定的那条边排，换句、折行、缩放都在面板里面发生。

**拖动**（`handlePanelMouse`）：

- 解锁时，全局和本地各一个 `mouseMoved` 监听，指针进到字的命中框才把 `ignoresMouseEvents` 关掉，同时显示张开或握紧的手形。
- 拖动走 `sendEvent`。
- 监听只在「在屏上且未锁定」时挂着。

**吸附**：

- 水平：栏中点离可见区中线 ≤ `snapThreshold`（12 pt）时吸到正中。
- 竖直：只在贴底排时，底边离默认高度 ≤ 12 pt 时吸过去。贴顶时没有默认高度可吸，不吸。
- 进入吸附的那一下发 `NSHapticFeedbackManager` `.alignment`。
- 参考线是 3 pt 宽的细面板：55% 白线 + 暗边，0.1 s 淡入淡出（`FloatingLyricsSnapGuides`）。
- 松手后 `placementAfterDrag` 记下落在哪块屏和吸附标记，然后 `disableScreenUpdatesUntilFlush` 换锚定方式，不闪。

**迁移**：旧版 `np:overlayPositionTop` + `np:overlayWidth` 只换算一次（`migratedPlacement`），换完删掉旧键。

**其它**：

- 恢复默认位置分「当前屏幕 / 全部屏幕」。
- 第一次解锁时提示一次：「按住歌词即可拖动，靠近屏幕中线会自动居中」。

## 5. 排版

- **长句**（`StageLineAssets.layouts`）：
  - 主句、译文、读音分别二分查找字号缩放，让每段 ≤「每句最多折行」（1–3，默认 2）。
  - 最小缩放 0.72（`minFitScale`）。
  - 还超出面板高度时，场景整块按锚定边缩放（弹簧过渡），不裁切。
  - 夹具 `overlay-extremes.ttml` 的超长拉丁句、超长中文句、译文比原文长三种情况都在面板内。
- **短句**：命中框最小 8 em × 1.6 em。宽度只随设置变，不随句子长短变。
- **间奏、前奏**：主位画三个点（加了径向暗晕，白底上看得见），下一句按预览的样子排在下面。预览设成「不显示」时只有点。
- **下一句**：始终显示 / 无译文时（默认；当前句有译文时不显示，免得叠成四行）/ 不显示。
  - 预览缩到 0.7（默认值；「下一句字号」可调，见 §10）。
  - 字 0.62 × 整行 0.85。只压整行的话暗晕跟着变淡，所以拆成两层。
  - 字的透明度不高于「未唱部分不透明度」。
- **对唱**：
  - 分左右（默认）：`duetColumnEm = 22` 的对唱栏在面板里居中，起始侧字的左边贴栏左，结束侧右边贴栏右。比栏宽的句子往外伸，但不出面板。间奏点跟着下一句那一侧。
  - 用颜色区分：都按对齐方式排，结束侧演唱者的字换成 `#FFD9A0`。
  - 合唱（group）跟当前一侧，不换边。这是 Apple Music 的规则，跟歌词窗口同一份 `StageDuet`。
- **同时在唱**：最多两句同时当主句，按开始先后上下排，各带译文。
- **层级**：
  - 读音、译文在主句下方，字号 0.58 / 0.62（默认值；设置里可分别调，见 §10），透明度 0.85。
  - 背景人声更小更暗，挂在主唱那一句上。
- **阴影**：两层模糊剪影，贴字一层 σ 0.14 em、不透明度 **0.75**（原 0.65），大范围一层 σ 0.5 em、0.2。
  - 「阴影」设置是倍数：柔和 0.72 / 标准 1 / 加强 1.35。
  - 强度原来是固定的；后来接上了实时取样，按背后画面自动调整，见 `13-overlay-adaptive-shadow.md`。

## 6. 设置页（歌词显示 › 悬浮歌词）

**预览**（`FloatingLyricsPreview`）：

- 用同一个 `StageOverlayScene`，按主屏真实面板尺寸画，再缩到卡片宽度。
- 循环播放一段合成的对唱 + 译文样例（「第一位演唱者的一句歌词 / 第二位演唱者接着唱 / 这里是译文示例」）。第三句带读音、不带译文（2026-11-30，见 §10）。
- 背景可切深色 / 浅色 / 照片，照片取当前墙纸的缩略图。
- 改任何一项当场变。

**卡片和分组**：

| 卡片 / 组 | 行 |
| --- | --- |
| 开关卡 | 悬浮歌词开关；显示/隐藏悬浮歌词（快捷键录制，默认 ⇧⌘F） |
| 文字 | 字号 16–64（30）；译文字号 / 读音字号 / 下一句字号 40–100%（62% / 58% / 70%，见 §10）；行距 0.5–2×（1.0）；未唱部分不透明度 30–100%（65%）；阴影 柔和/标准/加强；随背景自动调整（见 13 章） |
| 排版 | 最大宽度 35–90%（62%）；每句最多折行 1–3（2）；对齐方式 左/中/右（中）；对唱 分左右/用颜色区分 |
| 内容 | 读音；译文；下一句 |
| 位置 | 锁定位置；吸附到屏幕中线（开）；跟随当前窗口；恢复默认位置（当前屏幕/全部屏幕） |
| 自动隐藏 | 截屏 / 暂停 / 纯音乐或无歌词 / 广告 / 全屏时隐藏 |
| OBS | 原有那几行，加一个折叠的「OBS 输出样式」 |

「OBS 输出样式」里是旧悬浮歌词那套样式设置，现在只管 OBS 输出：主题、字体、颜色、描边、毛玻璃、卡拉OK、换句动画、宽度、长句处理……

**怎么生效**：

- 设置值经 `FloatingLyricsStyle.applied(to:)` 叠到参数表的悬浮窗那一份。参数文件 `<数据目录>/lyrimuse-stage-params.json` 先深合并，设置再叠在上面。
- 只改了透明度、阴影强度、行距、下一句方式、下一句大小这类每帧现读的项时不重建、不重新栅格化。
- 滑杆拖动中节流提交（`SliderCommitThrottle`），值没变不写。

**菜单栏面板**：

- 悬浮歌词那格：字号、最大宽度、对齐、下一句、锁定位置。
- 锁定位置那格：吸附到屏幕中线、恢复默认位置。

**登记**：设置搜索目录（`SettingsSearchCatalog`）、功能清单、面板台账（`quick-controls-ledger.json`）都已登记；31 条新文案按 15 种语言加。

## 7. 可读性实测

### 离屏可读性台（`lyrimuse --lyrics-stage-render --surface bench`）

- 11 个时刻 × 6 种背景（纯黑、纯白、50% 灰、饱和渐变、高频纹理、当前墙纸）。
- 夹具：`duet-overlap`、`long-notes-latin`、`cjk-mixed`、`background-carry`、`line-only`、`amll-inline`。
- 「前」= 本次开工时已安装 App 里的舞台悬浮窗；「后」= 现在。
- 值是必读字（当前句 + 读音 + 译文）的 p10 边缘对比度。

| 背景 | p10 最低值 前 → 后 | p10 中位 前 → 后 | 不过 | 预览 p10 最低值 前 → 后 |
| --- | --- | --- | --- | --- |
| 纯白 | 2.94 → **3.52** | 3.43 → 4.39 | 1 → 0 | 1.98 → 2.64 |
| 高频纹理 | 3.72 → 4.63 | 4.44 → 5.42 | 0 → 0 | 1.17 → 2.57 |
| 饱和渐变 | 4.41 → 5.35 | 4.98 → 6.13 | 0 → 0 | 2.33 → 3.31 |
| 50% 灰 | 4.96 → 5.56 | 5.69 → 6.51 | 0 → 0 | 3.02 → 3.90 |
| 墙纸 | 5.94 → 6.19 | 6.45 → 7.07 | 0 → 0 | 2.83 → 4.21 |
| 纯黑 | 6.25 → 6.25 | 7.92 → 7.92 | 0 → 0 | 3.99 → 4.24 |

**调参依据**：

- 贴字阴影 0.65 → 0.75 一项：长音唱到一半（半句还是未唱的 0.65）在白底上 2.94 → 3.52，对唱白底 3.42 → 4.39。深色、照片背景上看不出差别。
- 试过把长音辉光 `glowRange` 0.45 → 0.28：白底只差 0.01，问题不在辉光，没采用。
- 试过把未唱透明度 0.65 → 0.7：白底 2.97，不如加阴影，没采用。

**可读性台本身的两处修正**：

- 间奏点的 `hidden` 被 `apply` 覆盖，点混进了必读字剪影：只有 41 个采样点，白底 2.01，假性不过。已修。
- 这一刻没有必读字（前奏、间奏只有点和预览）时报 `SKIP`，不再记作失败。这时预览 p10 是 2.58–4.59。

### 实机

**ScreenCaptureKit 入口** `debug/stage-capture`：

- 用 `SCContentFilter(display:including:)` 只合成悬浮窗加点名的背景窗口（或墙纸），被别的窗口挡住也截得到。
- 再离屏画一份同一刻的字剪影对齐上去，算 p10。PNG 和 JSON 写到 `~/Library/Caches/io.github.ding113.cantilena/debug/stage-capture/`。

**权限**：屏幕录制权限只请求一次，记在 `debug:stageCaptureAskedPermission`。本次已请求，写这篇时还没批，截图返回 `no screen recording permission`。

**批了之后**：跑 scratchpad 里的 `tools/onscreen.sh`。（2026-11-30：scratchpad 已清空，这套工具没了；悬浮歌词的真机测试改用 `adaptive-shadow/scripts/onscreen.sh`，见 `13-overlay-adaptive-shadow.md` §8.3。）

- 它用自带的 `bgwin` 开一组自己的背景窗，放在所有窗口后面，不挡用户的东西、不抢焦点。背景有：白底网页、深色网页、深色代码编辑器、视频帧、Finder 样的图标网格、TextEdit 样的文档、两张照片、大理石纹理、纯白、纯黑。
- 再加上真实墙纸，逐个夹具截图出表。
- 没动用户已经开着的 Safari、Finder、TextEdit、Music 窗口。

**权限批下来之前**，在屏上那扇悬浮窗按同一刻离屏重画（`debug/snapshot?window=overlay`）再叠到背景上看排版：贴顶锚定、1470×372 pt 面板、对唱栏、超长句、同时唱、合唱都正常，没有裁切。

## 8. 退役清单

**删掉的文件**：

- App：`LyricsOverlayView`、`LyricsOverlayWindowController`、`LyricsOverlayWindow`、`OverlayEditorStage`、`OverlayAllSettingsDrawer`、`OverlayBehaviorSettingsRows`、`OverlayPlacementSettingsRows`、`OverlayQuickSettingsMenu`、`OverlayLineChangeStage`。
- Core：`OverlayControlHitTest`、`OverlayFontZoom`、`OverlayClickReplay`、`OverlayWidthDrag`、`OverlayRowPlan`、`OverlayNoLyricsTitle`、`OverlayTextOpacity`、`OverlayNextLineArrangement`、`OverlayLineRise`。
- 自测：`OverlayClickReplayChecks`、`OverlayFontZoomChecks`、`OverlayFullScreenHideTests`、`OverlayNoLyricsTitleTests`。
- 旧悬浮窗面板类从 `LyricsStageWindow.swift` 挪成 `StageOverlayPanel.swift`。

**从删掉的文件里搬出来、别处还在用的**：

- `OverlayStyleWidth` / `OverlayMetrics` / 描边与折行布局 → `UI/LyricsTextLayoutSupport.swift`；
- `StageTopProbe` / `AllSettingsGroupNames` → `UI/SettingsStageChrome.swift`；
- 菜单里的「− 数值 + ↺」行 → `MenuBar/MenuStepperRowView.swift`（右键菜单的歌词偏移在用）。

**去掉的设置**：键进 `ConfigPortability.obsoleteDefaultsKeys`，启动时清掉。

- `np:overlayFadeOnHover`、`np:overlayDragNeedsLongPress`、`np:overlayShowHoverControls`、`np:overlayPlacementMode`、`np:overlayShowsTitleWhenNoLyrics`；
- `np:overlayNextLineArrangement`、`np:overlayTextOpacity`、`np:overlayControlsBelowCard`、`np:overlayPositionOrigin`、`np:hasShownOverlayDragHint`。

**迁移的设置**：

- 显示：`np:classicOverlayEnabled` 原样。
- 位置：`np:overlayPositionTop` + `np:overlayWidth` → `np:floatingLyricsPlacements`，迁完删旧键。
- 锁定：`np:lockPosition` 原样。
- 快捷键：`KeyboardShortcuts_toggleOverlay` 原样，加默认 ⇧⌘F。

**新键**：

- 随配置导出：`np:floatingLyricsFontSize / LineSpacing / MaxWidth / MaxRows / Alignment / NextLine / DuetLayout / Shadow / UnsungOpacity / SnapsToCenter`。
- 本机专属、不导出：`np:floatingLyricsPlacements / HomeScreen / Migrated / DragHintShown`。

**去掉的设置行和搜索条目**：下一句排法、长按拖动、悬停时淡化、悬停时显示播放控制、无歌词时显示歌名、文字不透明度、位置 / 显示在、恢复默认，以及整个「全部设置」抽屉。面板快捷设置里的主题菜单也去掉了。

**功能清单**（`shared/feature-list.json`）：

- 重写 floating-lyrics、lock-position（标题去掉「长按拖动」）、look、karaoke、line-transition；
- hover-controls、title-when-no-lyrics 改成只讲菜单栏；
- 删除 alternate-next-line、fade-on-hover（后者跟歌词窗口那一路一起退役）；
- 自动隐藏几项改到新路径；
- web-lyrics、appearance 改了悬浮歌词那一句；
- 未认领清单和面板台账同步。

**调试入口**：

- `overlayLayout` 去掉 arrangement / controller；
- `overlayText` 去掉 opacity；
- 新增 `debug/stage-overlay-move?x=&y=&snap=1` 和 `debug/stage-capture?name=&windows=&apps=&wallpaper=1&pad=`；
- `debug/state` 的 overlay 段换成新控制器的状态。

**本地化**：

- 新增 31 条，含全部 15 种语言。
- 删掉 22 条只有旧悬浮歌词用的，用生成器的 canonical 写法写回，再生成 .strings。例如：长按拖动、下一句排法、更多设置…、调整宽度、解锁位置、关闭悬浮歌词、预览两端未画全。

**保留、有歧义的**（这些都还在用）：

| 保留项 | 理由 |
| --- | --- |
| 旧悬浮歌词那套样式设置（`overlay*` 颜色 / 字体 / 描边 / 毛玻璃 / 卡拉OK / 彩虹 / 宽度 / 换句动画） | OBS 输出还在读，改归「OBS 输出样式」 |
| `overlayGlassIntensity`、`customColorThemes` | OBS 的主题 |
| `OverlayStyleSettingsRows`、`OverlayThemeGallery`、`OverlayScrollingLyricRow` | OBS 和别处还在用 |
| `LineLayoutBudgets` 里的悬浮歌词预算 | OBS 的断句 |
| `OverlayPlacement` | 裁成可见性判断，别的面板在用 |

## 9. 已知不足

- **实机截图卡在屏幕录制权限上**。入口和脚本都在，批了就能补一轮真背景实测。
- **真实的鼠标拖动和触感没有用合成事件跑过**，免得抢用户的指针。吸附、落屏、换锚定由自测（`FloatingLyricsTests`）和 `debug/stage-overlay-move` 覆盖。
- ~~**阴影强度固定**~~：已接上实时取样（「随背景自动调整」，要屏幕录制权限），见 `13-overlay-adaptive-shadow.md`。
- **分左右时，比对唱栏还宽的起始侧长句会被推向右边**，贴面板右缘以免出界，看着不对称。
- **合唱行跟当前一侧走**，不居中。
- **下一句预览在白底、纹理上 p10 约 2.6**：它本来就是压暗的次要信息，没按 3.0 要求。
- **背景人声在高频纹理上偏难读**：字小、又暗。
- **功能清单 split-join-lines 仍写着悬浮歌词「按可用宽度拆句」**：新悬浮歌词是折行加缩小，拆句只影响上游行数据。这条描述待核对。
- **设置页调试截图的问题**：`cacheDisplay` 画图层宿主视图（预览）时，外层的裁剪不生效。已给背景层自己加裁剪，屏上本来就正常。

## 10. 译文、读音、下一句字号（2026-11-30）

用户原话：「悬浮歌词，需要支持单独控制翻译、读音和下一句的字号。」

### 10.1 设置

「文字」组在「字号」下面加三行，都是**占「字号」的百分比**。读数后面跟折算出的点数，按此刻的主句字号算，如「62% · 19pt」。

| 行 | 默认 | 范围 / 一格 | 什么时候在页面上 | 键 |
| --- | --- | --- | --- | --- |
| 译文字号 | 62% | 40–100% / 2% | 「内容 › 译文」开着 | `np:floatingLyricsTranslationScale` |
| 读音字号 | 58% | 同上 | 「内容 › 读音」开着 | `np:floatingLyricsTransliterationScale` |
| 下一句字号 | 70% | 同上 | 「内容 › 下一句」不是「不显示」 | `np:floatingLyricsNextLineScale` |

- **默认值就是原来写死的比例**：`StageSurfaceParameters.overlaySurface` 的 0.62 / 0.58，`StageOverlayStyle.nextLineScale` 的 0.7。老用户升级后字和面板高度逐位不变，自测钉着。
- **存比例，不存点数**：改「字号」时（滑杆、放大 / 缩小快捷键、面板那两格），三行按同一比例跟着变。
- **范围**同 OBS 那三项（`OverlayRowFontScale`，40–100%）：
  - 下限 40%：主句最小 16pt 时副行 6.4pt，默认 30pt 时 12pt。
  - 上限 100%：副行不比主句大。下一句放到 100% 也不糊，因为预览行按整句大小栅格化，再缩小。
- **一格 2%**：OBS 那三项一格 5%，可 62、58 不在 5% 的格子上，碰一下滑杆就会被吸成 60%。2% 的格子三个默认值都在上面。滑杆值先吸到格子再除以 100（`FloatingLyricsStyle.secondaryScale(percent:)`），62 → 0.62 跟默认值逐位相等，不会平白写一次。
- **行跟着开关走**：译文、读音关着，或者下一句选了「不显示」时，那一行不在页面上。设置搜索搜到它时，落到「内容」组对应的那一行：`SettingsSearchCatalog.rowGates` 加三条，`SettingsSearchRouter.rowCondition` 加 `overlay.translation`、`overlay.romanization`、`overlay.nextLine`。
- 说明（「?」）：「占「字号」的百分比，后面是折算出的大小；调「字号」时跟着一起变」。写成调用点上的字面量，功能清单的生成脚本只认这种写法。

### 10.2 叠法

在 `FloatingLyricsStyle.applied(to:)`。OBS 那边要用同一套比例，也读这一层。

- `translationFontScale`、`transliterationFontScale`、`overlay.nextLineScale` 换成设置值，夹进 40–100%，不是有限数时用默认值。
- 跟字号、行距一样以设置为准：调参文件 overlay 节里这三项，在 App 里不再起作用。离屏渲染（`--lyrics-stage-render`）不叠设置，照旧读调参文件，调参时用它。
- **面板高度只增不减**：`capacityEm` × max(1, (1 + 译文 + 读音 + 下一句) / (1 + 0.62 + 0.58 + 0.7))。
  - 默认 11 em。三项都拉到 100% 时约 15.2 em，照样封顶在可见高的 45%。
  - 再放不下时，场景整叠缩小（`fit`，最小 0.5×），不裁切，跟以前一样。
  - 调小了不变矮，面板的位置和拖动手感不跟着变。

### 10.3 怎么生效

| 改了什么 | 场景怎么做 |
| --- | --- |
| 译文、读音 | 字号变了要重新排版、栅格化，跟「字号」一样重建：`setParameters` 不把它们算作现读项。滑杆拖动中节流提交（`SliderCommitThrottle`，0.12 s 一次） |
| 下一句 | 每帧现读：`setParameters` 把 `nextLineScale` 算作现读项，不重建。预览行的缩放弹簧换成新目标，缓过去 |
| 面板高度 | 也算现读项。控制器 `applyParameters` 重新摆面板，高度变了走 `setViewport`：位置直接落，不重建 |

- **换句动画**：预览升成当前句时，缩放从此刻的值（就是下一句的比例）弹到 1；排位置时，预览那一格按「行高 × `nextLineScale`」留。这几处都是每帧读 `params.overlay.nextLineScale`，没有别处写死 0.7，所以换了比例不会跳。
- 新出现的预览行一出来就是新比例（`fresh.scale.snap(to: nextLineScale)`）。
- 拖「下一句字号」越过默认值以后，面板每次提交都会变高一点；高度一变，那一帧各行直接落位（`needsSnap`），跟拖「字号」时一样。

### 10.4 对唱、背景人声

- **分左右**：行的横向位置按主句、译文、读音三段里最左、最右的字算（`blockX`）。译文调大后比主句宽，也照样贴对唱栏的边。
- **用颜色区分**：只换颜色，跟大小无关。
- **两句同时唱**：两句按同样的比例画，放不下由整叠缩小兜底。
- **背景人声**：有自己的比例（`backgroundVocalsFontScale` 0.6），不跟这三项走。它的译文用同一个译文字体。

### 10.5 预览、调试

- **预览**：
  - 示例改成第三句带读音、不带译文，其余三句带译文。默认的「无译文时」在唱第三句时也会露出下一句，三种大小在预览里都看得到。
  - 预览读控制器同一份参数（`FloatingLyricsController.parameters`）。面板高度变了，按新的真面板尺寸缩到卡片里。
- **调试**：`debug/state` 的 `overlay.host.scene` 多两项：
  - `textScales`：三个比例和面板容量；
  - `lineScales`：各行此刻的缩放。预览停在下一句的比例，换句时弹到 1。

### 10.6 登记

| 项 | 内容 |
| --- | --- |
| 设置搜索 | 三条（「文字」组），三条显隐门。`SettingsSearchTests` 里搜「字号」那条抽查改成：先是五个面的「字号」，再是这三行（标题含「字号」比以它开头低一级） |
| 功能清单 | 三行归到「桌面悬浮歌词」（`floating-lyrics`），说明里 16 种语言各补一句「字号可分别调」 |
| 面板台账 | 三行登记为「不加」：排版细项；面板里有主字号那两格，比例跟着走 |
| 遥测「改过的设置」 | 三个属性名 |
| ConfigPortability | `np:` 键默认随配置导出，不用另登记 |
| 本地化 | 4 条（三个标题、一条说明）× 15 种语言 |

### 10.7 自测

`FloatingLyricsTests`（overlay 组）：

- 默认比例 = 参数表原值；默认设置叠上去，三个比例和面板容量逐位不变。
- 改了照叠；调大了面板按比例加高，调小了不变矮。
- 夹进范围；不是有限数时用默认值。
- 默认值在 2% 的格子上，读出来再存回去逐位相等。
- 源码契约：场景的现读项、控制器接线、AppSettings 的兜底值、配置导出、预览示例。

`SettingsSearchTests`：三条门的落点，显隐条件跟搜索喂的条件同步。

### 10.8 验证（还没做）

这一项写完时没编译、没跑自测、没装机，等统一安排。进度和清单记在 13 章末的「进度」。

1. 统一编译，跑自测：overlay、settings-search、telemetry 几组。
2. 重新生成 `shared/settings-catalog.json`（要 selftest 二进制：`LYRIMUSE_WRITE_SETTINGS_CATALOG=1 .build/debug/lyrimuse-selftest -f settings-search`），再跑：
   - `python3 scripts/gen-feature-list.py`，然后 `--check`；
   - `python3 scripts/check-quick-controls.py`。
   在这之前，这两个检查会报三行「不在目录里」。
3. 离屏（不碰用户的设置）：调参文件把三项拉到两头，看排版和换句。
   - `big.json`：`{"overlay": {"fixedFontSize": 30, "translationFontScale": 1, "transliterationFontScale": 1, "overlay": {"nextLineScale": 1, "nextLinePreview": "always"}}}`；`small.json` 同样写法，三项都是 0.4。
   - 排版：`lyrimuse --lyrics-stage-render --surface overlay --params big.json --ttml <夹具> --time <秒> --width 960 --out o.png`。夹具用 `cjk-mixed`（译文 + 读音）、`duet-overlap`（对唱、同时唱）、`background-carry`（背景人声）、`overlay-extremes`（超长句）。看有没有裁切、对唱栏贴边对不对。
   - 换句：`--surface frames --overlay --size 960x497 --frames 30 --fps 30`，从换句前 0.3 s 起画。预览升成当前句的那几帧，大小要连续变，不跳。
4. 设置页（会改用户的设置，只在用户在场时做；这是新功能，用户现在的值就是默认值，测完拖回 62 / 58 / 70 就是原样）：
   - 关掉译文、读音，「下一句」选「不显示」，对应的行消失；搜「译文字号」落到「译文」那一行。
   - 读数跟着「字号」变。
   - 拖三根滑杆，预览跟着变：译文、读音节流重排，下一句平滑缩放。
   - 拉大以后，悬浮歌词面板变高，锚定的那条边不动（放在屏幕下半时是底边）。
5. 真悬浮歌词：`debug/state` 里 `textScales` 跟设置一致；预览行的 `lineScales` 停在下一句比例。装机前后用 `adaptive-shadow/scripts/prefs.sh` 核对（已加上这三个键和「字号」）。

## 11. 看不到下一句时提前换句（2026-12-08）

**用户原话**：「对于悬浮歌词，由于下一行并不会显示，因此要更早换到下一行，或者下一行更早出现。」「但是上一句也不能提前结束。」

当前句带译文（「下一句」默认「无译文时」）或预览关着时，一次只看得到一句。背靠背的句子原来到下一句开唱才换，来不及读。

- **新的一句提前 450 ms 进主位**（`StageTimelineConfig.lineChangeLeadMs`，各家实现在 350–750 ms）：从下面顶上来，开唱前约 0.2 s 到位，按已选中未开唱画。上一句开唱之前、在主位放满它那一段的 55% 之前不换。
- **上一句照样唱完**：让到新的一句上方（`Role.lingering`），译文、读音先收，填色按原来的速度走，唱完（连背景人声）再留 150 ms（`lineChangeLingerTailMs`：时间线走高亮时钟，比声音早约 0.1 s）才在原处淡出。贴顶时上面的 `topHeadroom` 放得下一行；上一句折成几行放不下时，整叠先往下让，它唱完再回来。
- **叠唱的两句**照旧一起放在主位，后一句提前出现；两句还在唱时，没开唱的第三句先等着。
- **不提前的**：看得到下一句的歌、「淡入淡出」的换句、减弱动态效果（上一句没法平滑让位）。窗口、灵动岛不变。

谁放在哪儿由 `StageTimeline.overlayLines(at:focus:)` 定。自测 `lyrics-stage` 每 10 ms 走一帧，核对每一句从开唱到唱完一直放着、一直按正在唱画。
