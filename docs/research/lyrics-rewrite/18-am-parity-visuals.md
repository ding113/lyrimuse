# 歌词舞台：每一行画成什么样，照 Apple Music 改（2026-11-30）

依据是 `16-am-parity-audit.md`（下称「审计」）和 README 末尾的「总原则」。分工：时序（每行什么时候处于什么状态、在哪个位置）归 `17-am-parity-timing.md`；这一份管「每种状态画成什么样」。

**状态接口**：照 17 文档 §0。`StageTimeline.frame` 给每行一份 `StageLineState`（`selected` / `selectedUpcoming` / `deselected` + 带符号距离）；样式这边用 `StageSurfaceParameters.look(for:userScrolling:highlighted:)` 把状态变成整行的不透明度、模糊、缩放，用 `StageTextPalette` 把选中程度、扫线变成字的颜色。

**用户决定的两处例外（2026-11-30）**：
- 第 26 条：背景人声照常抬升，中日文照常逐字上浮，跟主唱用同一套运动参数。强调、上浮的改动不改变这一点：背景人声本来就不做长音强调（原版和 am-lyrics 都不做）。
- 第 41 条：折行保持两行均衡，不跟随第一行排满，不加贪心折行参数。

## 一、状态和颜色

### 颜色参数怎么对上 AM 的名字（第 2 条要求的推理）

AM 取证的颜色名：`selectedTextColor`、`selectedUpcomingTextColor`、`deselectedTextColor`、`deselectedScrollTextColor`、`lineProgressionGradientColor`；背景人声另有 `selectedBackgroundVocalsTextColor`、`selectedUpcomingBackgroundVocalsTextColor`、`lineProgressionBackgroundVocalsGradientColor`。

- 旧名 `selectedTextAlpha` 其实是「当前行已唱」，旧名 `selectedUpcomingTextAlpha` 其实是「当前行未唱」。
- 新的对法：
  - **progression = 进度扫过的部分（已唱）**：`lineProgressionGradientAlpha`，1；
  - **selected = 选中的行的底色（当前行未唱）**：`selectedTextAlpha`，0.62；
  - **selectedUpcoming = 已选中、还没开唱的行**：`selectedUpcomingTextAlpha`，0.62；
  - **deselected = 非当前行的字**：`deselectedTextAlpha`，1。
- 理由：
  - 渐变层叫 `LineProgressGradientLayer`，带颜色的是「进度」那一端，只能是已唱的颜色；
  - 背景人声那三个名字，只有这种对法三者都不重复：底色、已选中未开唱、进度色。
- 另一种读法：`selectedUpcoming` 指「选中行里还没唱到的字」。这样它就等于我们的当前行未唱，`selectedTextColor` 只剩逐行歌词能用，而背景人声没有逐行，第三个名字就重复了，所以不取。
- 两种读法下原版拟合的值都是 0.62，屏上一样；录屏后如果发现「已选中未开唱」和「当前行未唱」亮度不同，只改 `selectedUpcomingTextAlpha`。
- **所有引用都已改过来**：
  - 悬浮歌词设置的「未唱部分」现在同时写 `selectedTextAlpha` 和 `selectedUpcomingTextAlpha`；
  - 灵动岛（`notchSurface` 和彩虹）、离屏可读性台的遮罩、悬浮窗场景的 `liveOnly` 都跟着改了，原样子不变。

| 审计 | 改成了什么 | 参数（取值） | 来源 | 还要实测 |
|---|---|---|---|---|
| 2 已选中未开唱 | 选中的两种状态都按选中画：清晰、不糊、缩放 1、整行不透明度 1。字的颜色：还没开唱时是 upcoming 那档，开唱后没扫到的部分在 120 ms 内过渡到 selected 那档，再按扫线扫到已唱。背景人声有自己的一份。 | `selectedUpcomingTextAlpha` 0.62，`selectedUpcomingTransitionMs` 120，`selectedUpcomingBackgroundVocalsTextAlpha` 0.37 | 原版 LyricsLayerList（锚行未染色 0.62）、取证名 | 要：亮度 |
| 16 当前行未唱 | 0.35 → 0.62 | `selectedTextAlpha` 0.62，`lineProgressionGradientAlpha` 1 | 原版 `windowDimOpacity`，同窗口对拍 | 要：按录屏亮度校（加亮合成） |
| 21 非当前行亮度 | 字本身不再乘 0.44；整行查不对称的表（下方未唱、上方已唱），超出表尾按最后一项；没有锚时整行 0.45 | `deselectedTextAlpha` 1；`depthOpacityBelow` [.56,.54,.44,.34]，`depthOpacityAbove` [.36,.31,.26,.22]；`depthUnanchoredOpacity` 0.45 | 原版 `LyricsWindowDepth`（AM 同窗口截图拟合） | 要：亮度 |
| 22 景深模糊 | 不对称：字号 × (下方 0.023 / 上方 0.036 + 0.019 × 距离)；没有锚时 0.03 em | `depthBlurBelow` [.042,.061,.08,.099]，`depthBlurAbove` [.055,.074,.093,.112]，`depthUnanchoredBlurEm` 0.03 | 原版 `LyricsWindowDepth.blurRadius` | 否 |
| 23 新当前行瞬间到位 | 进选中不再淡入（颜色瞬时）；`look()` 对选中的行给 `snapsOpacity`，整行透明度不走景深弹簧 | `selectionInTauMs` 90 → 0；`StageLineLook.snapsOpacity` | 原版 LyricsLayerList「当前行透明度瞬时到位」 | 否 |
| 24 文字合成 | 维持 plusLighter（和原版逐通道反解的方向一致） | `textCompositing` "plusLighter" | 审计取值 | 要：亮色封面上逐通道量 |

- 第 2、21–23 条已经接进窗口场景：`StageListScene` 每行按时间线给的 `state` 调 `look(for:)`，每行一个 `StageLineStyleState`；
  `hidePreviousLines`（时序同事加的）、手动滚动、悬停都叠在 `look` 上面。

## 二、填色和时机的画法

| 审计 | 改成了什么 | 参数（取值） | 来源 | 还要实测 |
|---|---|---|---|---|
| 4 高亮提前量 | 原来就是参数，补了出处 | `animationHeadstart` 100 | 各家 100–150，临时 | 要：逐帧对时间戳 |
| 15 软边 | 维持每词一条边、固定 em | `lineProgressionGradientFeather` 0.75，`longWordExtraFeather` 0.45，`cjkGradientFeather` 0.3 | am-lyrics，临时 | 要：软边宽、会不会把下一个词提前带亮 |
| 17 句末补满 | ① 排版时压最后一个词：在下一句行首前 140 ms 填满，至少留 120 ms 扫动；最后一句、同时开始、跟下一句真重叠的不压。② 填色没走完就被取消选中时，剩下的在 140 ms 内补满：`StageLineStyleState.releasedAtMs` 加 `StageSweep.finishingTime`，时间只往前、连续，easeOut。 | `lineFinishLeadMs` 140，`lineFinishMinFillMs` 120，`lineFinishProgressAnimationDuration` 140（AM 名） | 原版 `KaraokeFill.tailClamped`；AM 名 | 要：AM 句末会不会补满、用多久 |

- ① 已生效（窗口和悬浮歌词都走 `StageAssetBuilder.layouts`；灵动岛有自己的排版，没接）。
- ② 已接进窗口：场景把 `sweepTime(…, fillEndMs: assets.mainFillEndMs)` 当这一行的时间交给节点；跳转那一帧直接落位，不补。

## 三、字的动效

| 审计 | 改成了什么 | 参数（取值） | 来源 | 还要实测 |
|---|---|---|---|---|
| 18 长音强调曲线 | 换成原版拟合的四条，替掉 am-lyrics 那套。<br>① 放大峰值 min(7%, 2% + 1.1% × 秒)，按字形窗口进度 x：0→55% 升到峰值，70% 起回落。<br>② 额外上浮 sin(πx) × 0.06 em。<br>③ 辉光 0.55 × smoothstep(5%→80%) × (1 − smoothstep(85%→100%))，窗口末归零，不拖到词后。<br>④ 逐字形错开：一步 = 词长 × min(12.5%, 50% ÷ (字形数 − 1))，窗口一样长，最后一个在词尾收完；每个字形从自己的窗口起点按抬升弹簧浮起。<br>放大的支点在整词中心（横）、折行框中线（竖），去掉横向散开。辉光半径改成原版的 0.12 em（σ 0.06 em）。 | `motion.emphasizingScaleRange` 0.07，`emphasisScaleBase` 0.02，`emphasisScalePerSecond` 0.011，`emphasisScaleRiseEnd` 0.55，`emphasisScaleFallStart` 0.7，`emphasisExtraLiftScale` 1，`glowRange` 0.55，`glowRiseStart` 0.05，`glowPeakAt` 0.8，`glowFadeStart` 0.85，`glowRadius` 0.12，`emphasisGlyphStaggerMax` 0.125，`emphasisGlyphStaggerSpan` 0.5，`emphasisScaleAnchorY` 0.5 | 原版 `LyricsWordEmphasis`、`LyricsLayerListRow`（照 AM 正在播放界面实测） | 要：2 s 以上的峰值两源差近一倍；辉光半径 |
| 19 强调门槛 | 去掉 lyra 的最长单音节门槛；按字母数计（`CharacterSet.letters`，标点不算），2–7；汉字、假名不做；韩文照 am-lyrics 做强调；背景人声不做 | `emphasisMinDurationMs` 1000，`emphasisMinLetters` 2，`emphasisMaxLetters` 7（替掉 `emphasisMinGlyphs/MaxGlyphs`、`emphasisMinLongestSyllableMs`、`emphasisMedianFactor`） | 原版 `isEligible`；韩文按 am-lyrics 的 RVA | 要：韩文长音 |
| 20 中日文逐字上浮 | 维持现状，把系数做成参数 | `riseDelayFraction` 0.4，`riseMaxDelayMs` 50 | 落在原版和 am-lyrics 之间 | 要：从哪一刻起浮 |

- 已对齐、没改：抬升 0.06 em、弹簧 14/7（和拟合 ω3.65 / ζ0.9 差不到 3%）、唱完保持浮起。

## 四、背景人声

| 审计 | 改成了什么 | 参数（取值） | 来源 | 还要实测 |
|---|---|---|---|---|
| 25 颜色、字号 | 0.61 倍；颜色改成自己的四档，整块只乘展开程度。去掉了 `backgroundVocalsAlpha`。 | `backgroundVocalsFontScale` 0.61；`lineProgressionBackgroundVocalsGradientAlpha` 0.6，`selectedBackgroundVocalsTextAlpha` 0.37，`selectedUpcomingBackgroundVocalsTextAlpha` 0.37，`deselectedBackgroundVocalsTextAlpha` 0.6 | 原版（0.61、整层 0.6 → 已唱 0.6、未唱 0.37）；AM 三个颜色名 | 要：两种颜色 |
| 26 抬升 | 用户决定的例外：保留我们的抬升 | — | — | — |

## 五、译文和读音

| 审计 | 改成了什么 | 参数（取值） | 来源 | 还要实测 |
|---|---|---|---|---|
| 27 开关的过渡 | 排版时把关着的副行也排好画好（窗口 `keepsHiddenSecondaries`）；只开关译文、读音时 `setParameters` 不重建（读音换主次、译文分两档且读音开关时、整页还是重建）；每行读音、译文各一条显示程度，显示、隐藏各用各的弹簧；行高按它变，下面的行跟着行高走（同背景人声展开，时序那边是 `follow`） | `showTranslationTransliterationSpringParameters`、`hideTranslationTransliterationSpringParameters`（都 m1 k100 c18） | AM 名；值临时 | 要 |
| 28 两档字号、下边距、亮度 | 译文 0.57、0.73；同一行还显示读音时用小档（先跟大档一样）；读音 0.6、0.8；间距 0.27 em；补下边距。**修掉 bug**：静态副行的不透明度再乘这一行字的暗度（`secondaryLevel`）；窗口非当前行的字本身就是 1，所以副行（0.73 × 整行那档）不会再比歌词亮。 | `translationFontScale`（大档）0.57，`translationSmallFontScale` 0.57，`translationAlpha` 0.73，`transliterationFontScale` 0.6，`transliterationAlpha` 0.8，`translationSpacing` 0.27，`translationBottomPadding` 0 | 见下 | 要：什么时候切小档、小档多大、下边距 |
| 29 逐音节读音 | 有逐音节时间的读音跟着唱填色。按词对齐：每个读音词找它开唱那一刻原文唱到的字，左边对齐过去，同一行后一个词至少隔最小词距；对不齐就退回均衡折行，照样逐音节填色。读音不做逐词运动。 | `transliterationSyllableSync` true，`transliterationWordAligned` true，`transliterationMinWordSpacing` 0.25 em，`transliterationLineHeightAdjustment` 0 | AM 取证有这几个名字；值不知道 | 要：是否逐音节、是否按词对齐 |

第 28 条的来源：
- **偏离了审计的「取值」，有意为之**：审计写的是临时用 am-lyrics（0.6、0.5），但旧窗口代码里有原版照「音乐」同窗口实测的译文值，按依据远近（②原版拟合 > ⑤am-lyrics）应该用它。
  - 字号 0.57：`LyricsWindowView.translationFontSize`，注释「照 Apple 同窗口实测 0.57」；
  - 亮度 0.73：`lyricSecondaryTextColor`，注释「Apple 同窗口实测译文的亮度」。
- 读音原版没量过（0.54 只是旧比例），所以照审计用 am-lyrics。
- 间距 0.27 em 是原版的「6 pt + 0.12 em」按常见字号折算的。带译文的一行因此约 3 倍字号高，跟原版量的一致。

## 六、间奏点（第 32 条）

| 改成了什么 | 参数（取值） | 来源 |
|---|---|---|
| 照原版拟合的整套（`GapDotsCurve.window*`）：<br>① 那一排高 0.5 em；暗点 12% 白，按进度线性逐颗点亮。<br>② 只淡入（0.45 s easeOut）；大小从 1.19 用 1.5 s 长到 1.35，之后 1↔1.35 呼吸，周期 8 s（从顶上起）。<br>③ 收起前 1 s 起涨回 1.35；收起时 0.45 s 缩到 0.4 并淡出，行高同时收拢。<br>④ 收起的时刻用时间线的 `handoffMs`（17 文档），没有单独交锚时刻时放在显示区间的最后 0.45 s。 | `instrumentalBreakViewHeight` 0.5，`instrumentalBreakDotMargin` 0.23，`dimAlpha` 0.12，`enterFadeMs` 450，`enterScaleFrom` 1.19，`enterScaleMs` 1500，`breathMin` 1，`breathMax` 1.35，`breathHalfPeriodMs` 4000，`swellMs` 1000，`swellReach` 0.85，`exitShrinkMs` 450，`exitEnd` 0.4（去掉 `exitGrowMs`、`exitPeak`） | 原版，同窗口录屏拟合 |

- 时机（第 31、33 条）归 17 文档。
- 悬浮窗和灵动岛共用这条曲线，但保留各自的版面：那一排 1.1 em、暗点 0.25，悬浮窗点距 0.24。

## 七、交互和排版

| 审计 | 改成了什么 | 参数（取值） | 来源 | 还要实测 |
|---|---|---|---|---|
| 37 悬停 | 悬停那一行整行 `highlightLabelAlpha`、不糊（窗口非当前行的字本身是 1，所以全亮）；悬停变化时景深走 0.16 s 那条；底块的外扩、圆角、颜色、淡入淡出改读参数；背景人声的副行也算进底块。已接进窗口。 | `highlightLabelAlpha` 1，`highlightViewBackgroundAlpha` 0.1，`highlightViewCornerRadius` 0.4，`highlightViewMargin` 0.45，`highlightFadeInMs` 160，`highlightFadeOutMs` 250，`highlightDepthResponse` 0.16 | 原版：悬停那行 1、不糊，0.16 s；AM 名 | 要：底块 |
| 38 按下 | 按住一行时那一行缩到 0.96，松手、拖窗、手动滚动时弹回；自己一条弹簧（0.15 s），乘在景深缩放上。宿主按下、拖动、松手时通知场景。 | `touchDownTransform` 0.96，`touchDownResponse` 0.15 | am-lyrics；AM 名 | 要 |
| 39 字号 | max(22, min(0.0598 × 视口高, 0.0564 × 栏宽))，不封顶；整窗也用 0.0564；设置里的字号倍数也乘在高度那一支上；窗口场景把视口高传进去，只是变高变矮、字号跟着变时也重排 | `fontSizeWidthFactor` 0.0564，`fontSizeHeightFactor` 0.0598，`minFontSize` 22，`maxFontSize` 0（= 不封顶），`regionFontSizeWidthFactor` 0.0564 | 原版 `LyricsWindowTypography.listFontSize` | 要：几种窗口尺寸 |
| 40 行距 | 0.62 → 0.98 em | `paragraphSpacing` 0.98 | 原版：AM 基线距 2.156 em − 单行 1.175 em | 要 |
| 41 折行 | 用户决定的例外：不动 | — | — | — |

## 八、AM 有、我们原来没有的能力（归样式的这几项）

- **「已选中未开唱」的颜色**，包括背景人声那一份：见第 2、25 条。
- **背景人声三种专用颜色**：见第 25 条。
- **译文两档字号、下边距**：见第 28 条。
- **优先显示读音** `prefersTransliteration`：参数加用户设置「歌词窗口 › 内容 › 放大读音」，默认关。
  - 语义从本机「音乐」的设置说明查到：「Choose whether lyrics or pronunciation is shown larger when both appear」。
  - 打开后，读音带逐音节时间（或整行歌词）时，读音当主句（扫线、抬升、强调照常），原文缩到读音那一行，照样按词对齐、逐音节填色。
  - 背景人声不换。
  - 「音乐」另有「Show Original / Hide Original」（隐藏原文），不在这次的范围，记下来。
- **背景人声自己的译文和读音**：
  - 解析：
    - Apple TTML 的 `<text for>` 里的 x-bg 段，读音的可以逐音节带时间；
    - AMLL 背景人声 span 里嵌的 x-translation / x-roman。
    - 顺带修了一个 bug：原来背景人声里嵌的内联译文会被当成整行的译文。
  - 画法：挂在背景人声下面，跟它一起展开、收起；字号照原版背景人声的读音（跟主唱副行同一档）；不透明度再乘 0.6。
  - 参数：`translationBackgroundVocalsFontScale` 0.57，`transliterationBackgroundVocalsFontScale` 0.6，`backgroundVocalsSecondaryAlpha` 0.6。
- **按下反馈**：见第 38 条。
- **句末补满的动画**：见第 17 条。

## 九、悬浮歌词和灵动岛

- **悬浮歌词**：
  - 共用状态接口和动效曲线：长音强调、间奏点、句末补满、逐音节读音、背景人声的译文和读音都跟着变。
  - 保留自己的设计：
    - 未唱 0.65，「已选中未开唱」也是 0.65，所以还没开唱的当前句跟现在一样整句 0.65；
    - 预览 0.62；不糊不缩；进选中 90 ms；
    - 背景人声 0.6 倍、整块颜色跟原来一样；间奏那一排 1.1 em。
  - 两档译文字号在悬浮歌词关掉（`translationSmallFontScale` = 0），译文大小以另一位同事的设置为准，不冲突。
- **灵动岛**：只补了改名跟着要改的值，保住原样：
  - 未唱 0.35；进选中 90 ms；
  - 多行歌词沿用对称的旧景深表；
  - 间奏那一排 1.1 em、暗点 0.25；不分两档。
  - 灵动岛自己的排版没接句末补满、逐音节读音。

## 进度（2026-11-30 收尾）

全部改动都**没编译、没跑测试**（第一轮在用户暂停编译时写的，第二轮接窗口场景也没编译）。

### 已写完

Core：
- `StageMotion.swift`：长音强调四条曲线、字形窗口、间奏点整套。
- `StageLayout.swift`：
  - 强调门槛按字母、去掉 lyra；
  - 字形窗口、上浮系数、`noMotion`；
  - 句末压尾 `clampLineTail`；
  - 逐音节、按词对齐的读音 `layoutTransliteration`。
- `StageSweep.swift`：`finishingTime`、`fillEndMs`。
- 新文件 `StageLineLook.swift`：`StageTextPalette`、`StageLineLook`、`look(for:)`、`translationScale`、`StageLineStyleState`、`StageFontSizeRule`。
- `StageParameters.swift`：上面所有参数、带符号的 `depth(distance:)`、`fontSize(…viewportHeight:)`、悬浮窗保留项。
- `LyricsWindowStyle.swift`：字号倍数乘到高度那一支。
- `StageDocument.swift`、`StageTTMLParser.swift`：背景人声的译文、读音。

App：
- `StageLineAssets.swift`：
  - 副行常驻、读音逐音节；
  - 背景人声的副行、两档译文、`prefersTransliteration`；
  - 句末压尾；按视觉行数判断悬浮窗折行。
- `StageLineNode.swift`：
  - 四档颜色、「已选中未开唱」、强调支点；
  - 背景人声的副行、分开的显示程度、副行暗度修复。
- `StageSceneSupport.swift`：`StageLineMetrics.height` 跟新排法一致。

其他表面（改名跟着改）：
- `StageOverlaySettings.swift`、`StageOverlayScene.swift`（liveOnly）、`StageNotchStyle.swift`、`StageOffscreen.swift`。

测试：`LyricsStageTests.swift`：
- 强调调用改成新签名；
- 峰值改成 6.18%、辉光 0.55；
- lyra 门槛那条换成「超过 7 个字母」「ba·by 照样强调」「yeah!!!! 按字母数」。

窗口场景 `StageListScene`（第二轮，时序同事的 `frame` 接口出来之后）：
- 每行按 `state` 调 `look(for:)`（不对称景深、选中行透明度直接落位、手动滚动那一档），叠上 `hidePreviousLines` 和悬停；
- 每行一个 `StageLineStyleState`，把选中程度、`upcoming`、句末补满的时间交给节点；
- 字号传视口高；悬停读 `highlight*` 参数；背景人声副行算进悬停底块；
- 开关译文、读音不重建，每行两条显示程度的弹簧。
- 间奏点从 `handoffMs` 起收起（Core 的姿态函数，第一轮已改）：交出锚那一刻起 0.45 s 缩到 0.4 并淡出，那一排同时收拢，不再跟滚进来的那一行重叠。

第三轮（编译通过之后）：
- 契约「悬停那一行清晰、不透明」改成核新写法：场景里悬停那一行用 `highlightLabelAlpha`、不糊，加一条纯逻辑核对 `look(highlighted:)` 给 1、不糊，窗口非当前行的字是 1。实现本身没漏。
- 按下反馈（第 38 条）：`StageListScene.setPressed`、`StageHostView` 按下 / 拖窗 / 松手时通知。
- `StageLegacyBridge`：逐词读音（`wordGroups`）转成逐音节读音，每组按组的起止计时；`backgroundRomanization` 转成背景人声的读音。窗口现在实际用的数据源也能看到逐音节读音了。
- 「放大读音」做成用户设置：
  - `AppSettings.lyricsWindowPrefersTransliteration`（`np:lyricsWindowPrefersTransliteration`，默认关），遥测名单；
  - `LyricsWindowStyle.prefersTransliteration`，控制器订阅；设置页「内容」组一行，「恢复默认」；
  - 设置搜索目录，`SettingsSearchTests` 里「内容」组的预期改成三行；`shared/settings-catalog.json` 按导出格式手加了一条；
  - `shared/feature-list.json`（歌词窗口那一项引用它），`shared/quick-controls-ledger.json`（不加按钮）；
  - 两条文案 15 种语言。
  - 跑了 `gen-feature-list.py`（重写了 docs/feature-list*.md）和 `check-quick-controls.py`（通过）。
- 新测试组 `lyrics-stage-visuals`（`LyricsStageVisualTests.swift`，已在 main.swift 登记）：四档颜色、不对称景深、悬停与手动滚动、选中 / 已选中未开唱 / 句末补满、补满时间单调、字号规则、强调峰值与字形窗口、强调门槛、句末压尾、逐音节读音对齐与退回、背景人声译文和读音的解析（Apple、AMLL 两种）、旧数据源的逐词读音、间奏点姿态（含 `handoffMs`）。

### 第四轮

- 窗口的间奏点照原版（`GapDotsCurve.windowOffset`）：每颗点绕自己的中心按倍率放大，再横挪让点距不变，整组从对齐那一侧张开（居左最左那颗的左缘不动，居右最右那颗的右缘不动，居中绕中间那颗）；居中排时点也居中。`StageInterludeNode.apply` 多了 `centered`，场景跟着传。悬浮窗、灵动岛的点照旧整组缩放。
- 清理：
  - 删掉不再用的 `layoutOptions(songMedianSyllableMs:)` 参数、`StageAssetBuilder.Context.medianSyllableMs`、`StageLayoutEngine.medianSyllableMs`，三个场景（窗口、悬浮窗、灵动岛）里的变量和调用一起改了；
  - `LyricsWindowPaneTests` 那句提示的「20pt」改成 22pt。

### 没做完（下一步）

- 待验证：`shared/settings-catalog.json` 是照导出格式手加的，要是跟目录对不上，跑 `LYRIMUSE_WRITE_SETTINGS_CATALOG=1 swift run lyrimuse-selftest -f settings-search` 重新导出，再跑 `python3 scripts/gen-feature-list.py`。
- 其余都在「需要录屏实测」里，等录屏校准数值。

### 编译时最可能报错的地方

- `StageLineNode.swift`、`StageLineAssets.swift`：几乎整份重写，以下几处最容易出错：
  - 元组赋值 `(transliteration, transliterationTimed) = secondaryLine(…)`；
  - `StageParagraphNode.init` 里的提前 `return`；
  - 嵌套函数里的 `Self.clamp`；
  - `StageFonts` 新加的可选字体，带标签的成员初始化。
- `StageLayout.layoutTransliteration`：可选值、`??` 链，`StageVocalLayout` 的成员初始化。
- `StageLineLook.swift`：用了时序同事的 `StageLineState`；他的文件要先过。
- `StageListScene.swift`（第二轮改的）：`LineState` 新加的几项、`setParameters` 里的提前返回（用到 `store.context?.keepsHiddenSecondaries`）、`StageLineFrameInput` 新加的三个带标签参数（顺序要跟声明一致：`state`、`userScrolling`、`upcoming`、`translationVisibility`、`transliterationVisibility`）、`StageLineMetrics.height` 新加的两个参数。
- 测试：`LyricsStageTests` 里有没有漏改的旧签名，包括时序同事那边的。

### 恢复构建后重点看的画面（录屏要量的点）

- **当前行和它前后几行**：下一句 0.56、上一句 0.36，跟原来的 0.35 比，下方明显亮。录屏量已选中未开唱、当前行未唱、上下各 4 行的亮度，亮色、暗色封面各一首。
- **1 s、1.5 s、2 s、3 s 的拉丁长音**：放大大约 +3.1% 到 +5.3%，封顶 7%；辉光 80% 处最亮、词尾归零；字形依次起浮；支点在词中心。
- **韩文长音**：会强调。
- **句末字比下一句晚收尾的歌**：换句前 140 ms 填满。跳到别的句时，剩下的 140 ms 补满。
- **带译文、读音的日文、韩文歌**：
  - 读音逐音节填色，按词对齐；
  - 非当前行的译文比歌词暗；
  - 开关时不重建、不闪，副行按弹簧淡入淡出、下面的行跟着挪；
  - 打开 `prefersTransliteration` 看主次互换。
- **带背景人声译文、读音的 Apple TTML 或 AMLL 歌**：挂在背景人声下面，主句译文不再被背景人声的译文顶掉。
- **间奏**：那一排 0.5 em，暗点 12%，1→1.35 呼吸，收起缩到 0.4；悬浮窗、灵动岛的点照旧大小。
- **几种窗口尺寸**：矮窗口字变小（高度那一支），大窗口不再封顶 56，整窗比原来大 11%；行距变松。
- **悬浮歌词、灵动岛**：跟改之前看起来一样，只有共用的曲线变了。
