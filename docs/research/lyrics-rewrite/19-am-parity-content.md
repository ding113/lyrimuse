# 歌词舞台照 Apple Music 改：署名、「自动生成」、纯文本页、左栏颜色、读屏（2026-11-30）

依据是 `16-am-parity-audit.md`（下称「审计」）和 README 末尾的「总原则」：每个值取离 Apple Music 原版最近的那个；原版有的先做全，我们自己的处理只在这之上补。

这一份管审计第 34、35、36、42 条，外加「AM 有、我们没有」清单里的「每一行一个读屏元素」。

- AM 的值都做成了有名字的参数。AM 的参数名知道的就用 AM 的名字。
- 参数都在 `StageSurfaceParameters` 里，调参文件 `lyrimuse-stage-params.json` 的 `window` 段能逐项覆盖（深合并，没写的项保持默认）。

**这一轮只改了代码和文档，没有编译、没有跑自测、没有装机**。要看什么写在末尾「进度」。

路径简写同审计：`C/` = `lyrimuse/Sources/LyrimuseCore/LyricsStage/`，`A/` = `lyrimuse/Sources/lyrimuse/LyricsStage/`。

---

## 34. 末尾署名

**改成了什么**

1. **两种字体**：标签（「创作者：」）和名单各用各的字体，对应 AM 的 `writtenByFont` 和 `songwritersNamesFont`。
   - 字重、标签字号相对名单字号的倍数都是参数。
   - 原来写死的是中粗和常规，默认值保持不变。
2. **署名单独对齐**，对应 AM 的 `songwritersTextAlignment`。
   - `auto` 表示跟歌词走（`lineTextAlignment`），原版就是这样。
   - 也可以写 `start`、`center`、`end`。
   - 「自动生成」声明和「没有时间轴」那一句还是跟歌词对齐。
3. **吃景深**：原版的署名行吃景深（审计第 34 条），现在照做。
   - 末尾小字算作排在最后一句后面的那一行，到焦点区间的距离跟各行同一套算法。
   - 透明度 = `footerTextAlpha` × 景深表里那一档的透明度。
   - 模糊 = 那一档的 `blurEm` × 名单字号。
   - 走的弹簧跟各行一样（`depthResponse`，阻尼 1）；第一帧直接落位。
   - 手动滚动时跟各行一样不糊，透明度回到 `footerTextAlpha`。
   - 纯文本整页不分远近，所以不吃景深。
   - 场景判「停稳」（可以降帧）时，也要等这两个弹簧停下。
4. 字号、透明度（0.36×、下限 12、α 0.5）按审计的取值先用现值。

原版署名用的是整行歌词字号，标签粗体（旧 `LyricsSongwritersFooter`）。审计第 34 条的取值写的是「现值临时」，所以字号这次没动。

**参数和取值**

| 参数 | 默认 | 说明 |
|---|---|---|
| `writtenByFontWeight` | `"semibold"` | 标签字重（AM `writtenByFont`） |
| `writtenByFontScale` | `1` | 标签字号 = 名单字号 × 这个 |
| `songwritersNamesFontWeight` | `"regular"` | 名单字重（AM `songwritersNamesFont`） |
| `songwritersTextAlignment` | `"auto"` | AM 同名；auto / start / center / end |
| `footerFollowsDepth` | `true` | 末尾小字吃不吃景深 |
| `footerFontScale` / `footerMinFontSize` / `footerTextAlpha` | 0.36 / 12 / 0.5 | 没改，现值临时 |

**来源**

- 参数名：`01-apple-music-native.md` 取证。
- 吃景深：原版窗口 `LyricsSongwritersFooter`（提交 `9d74d785`），它用 `RowDepth(opacity:blur:)`，距离是 `distance(for: allLines.count)`，即最后一句后面那一行。
- 数值：现值。

**还要实测**：要。见审计实测清单第 15 条：署名一行还是两行、字号、对齐、中文版标签怎么写；AM 的署名景深是不是跟非当前行同一张表。

代码在 `A/StageListScene.swift`，看 `rebuildFooter`、`songwritersAlignment`、`footerFont`、`setFooterBlur`，以及 `update` 末尾那一段。

---

## 35. 「自动生成」声明

**改成了什么**

1. **文档模型**：`StageDocument` 加了两个字段，`translationAutomaticallyCreated` 和 `transliterationAutomaticallyCreated`，默认 `false`。
2. **解析**：`StageTTMLParser` 看选中的那份译文、那份读音，满足任一条就记成机器生成（不分大小写）：
   - Apple TTML 带 `automaticallyCreated="true"`；
   - 聚合 TTML 带 `lm:auto="true"`。

   判据跟引擎读 TTML 的那一处一致（`lyrimuse-engine/lyricsagg/ttml_read.go:102`）。
3. **显示**：末尾小字最前面加一句声明。
   - 只在屏上真的画着那份内容时才写：设置开着（`showTranslation` / `showTransliteration`），文档里有这份内容，而且它是机器生成的。
   - 字体照 AM 的 `automaticallyCreatedDisclaimerFont` 单独成一档：字号 = 名单字号 × 0.9，常规字重。
   - 对齐跟歌词；透明度、景深跟末尾小字同一张图走。
4. **文案**（我按 AM 的意思定的，共 15 种语言，用生成器加进了 `Localizable.xcstrings`）：

   | 键 | en |
   |---|---|
   | 译文为自动生成 | Translation automatically generated |
   | 读音为自动生成 | Romanization automatically generated |
   | 译文和读音为自动生成 | Translation and romanization automatically generated |

   「读音」各语言的说法沿用现有词条：英、日、韩、西、法、德写作罗马字 / 转写，其余写作发音。

**参数和取值**

| 参数 | 默认 | 说明 |
|---|---|---|
| `automaticallyCreatedDisclaimerFontScale` | `0.9` | 相对名单字号；AM 的值不知道 |
| `automaticallyCreatedDisclaimerFontWeight` | `"regular"` | AM 的值不知道 |

**来源**

- 参数名：`01-apple-music-native.md` 取证。
- 要显示：README D18（「采用时像 AM 那样显示"自动生成"提示」）。
- 标记：Apple TTML 的 `automaticallyCreated`，以及我们 TTML Profile 的 `lm:auto`（`ttml_write.go:69-80` 写入）。

**已知缺口**

- 真窗口先显示的是桥接文档（`StageLegacyBridge`），聚合 TTML 读到以后才换掉（`A/StageSource.swift`）。所以没有聚合 TTML 的歌不会出声明，换掉之前那一小段时间也不会出。
  - 原因：机翻标记只存在 enrich 缓存的 `lyrics_tr_source` 里（`LyricsTranslationSource`），播放链路拿不到。
  - 要补的话，得让 `StageSource` 读这一项。这件事要改数据链路，这次没做。
- 悬浮歌词、灵动岛不画末尾小字，所以也不出声明。AM 的声明也只在歌词页上。

**还要实测**：要。文案、位置（在署名上面还是下面）、字号，见审计实测清单第 15 条。现在放在署名上面，是猜的。

---

## 36. 纯文本歌词页（没有时间轴的整页）

**改成了什么**

1. `staticTopFraction` 改名为 AM 的 `staticTopContentInset`，值不变（0.1）。
2. 新增 `staticBottomContentInset`（0.25）。
   - 原来手动往上滚时，内容底边最多停在视口 3/4 处，是 `StageStaticPage.clampedOffset` 里写死的 `keepFraction` 0.75。
   - 现在两处调用（滚轮那一下、每帧夹取）都传 `1 − staticBottomContentInset`。
   - `StageStaticPage` 本身的默认参数没动，旧测试照旧成立。
3. 其余几项照审计「现值临时」不动：`staticFontScale` 0.62、`staticWeightSteps` 3、`staticTextAlpha` 0.92、`staticStanzaGapEm` 0.8。

**参数和取值**

| 参数 | 默认 | 说明 |
|---|---|---|
| `staticTopContentInset` | 0.1 | 第一行行顶在视口高度的这个比例处 |
| `staticBottomContentInset` | 0.25 | 往上滚时内容底边离视口下缘至少留这么多（按视口高度的比例） |

**来源**：参数名来自 `01-apple-music-native.md` 取证；值是旧窗口纯文本兜底那一档，不是对拍来的。

**注意**：如果谁的调参文件里写过 `staticTopFraction`，改名后会被静默忽略（解码时多余的键直接丢掉），要改成新名字。

**还要实测**：要。见审计实测清单第 15 条：纯文本页的边距、字号、亮度。我们把 AM 的 bottom inset 理解成「滚到底时下面留的边」，这一点也要录屏确认。

---

## 42. 左栏次级文字、控件的颜色

**改成了什么**

1. 歌手副行、时间行、进度条已播段，从「加亮合成里的半透明白」改成原版逐通道反解的染色：
   - 色相取背景的平均色相；
   - 饱和度 = min(上限, 背景饱和 × 倍数)；
   - 亮度取该档的基础亮度，再用 `AMVibrancy.brightness` 保证跟背景至少差 `minContrast`，方向以提亮为主。
   - 算法跟原版 `amVibrantColor`（`WebLyrics/AMVibrantColor.swift`）一模一样。
2. 退回半透明白的情况，各档有自己的回退值：
   - 背景色调还没烘出来；
   - 背景几乎没颜色（饱和 ≤ 0.01）；
   - 动态背景关着。原版也只在封面背景上染色（`onArtwork`）。
3. 进度条轨道改成白 0.25，即原版的 `primaryTextColor.opacity(0.25)`。
4. 音量那一排照原版标题栏音量胶囊：轨道白 0.2、已填段白 0.8、喇叭白 0.9；指针停在静音那颗上时，喇叭提到 1。
5. 这两组改回普通混合，不再叠加亮合成：颜色里已经带了背景色调，原版也是在普通混合下拟合的。
6. 背景色调来自 `PlaybackCoordinator.windowBackgroundLayers` 的 `tintHue` / `tintSaturation` / `tintBrightness`（烘焙背景的平均色）。
   - 左栏的窄订阅加订了它，换封面就重画。
   - 颜色档从歌词舞台的参数表取（`window.playerPane`）：窗口每次重排时问一次（`colorsProvider`）；离屏截图直接用参数表。
7. 旧值（已删）：副行 α 0.55、时间 α 0.45、轨道 α 0.22、已播段 α 0.85、喇叭 α 0.5 × 0.75，全在加亮合成里。

**参数和取值**（`window.playerPane`，即 `StagePlayerPaneColors`；每档是 `StageVibrancyTier`）

| 档 | 饱和倍数 | 饱和上限 | 亮度 | 最小亮度差 | 回退（白的 α） |
|---|---|---|---|---|---|
| `subtitle` 歌手 · 专辑 | 0.5 | 0.45 | 0.85 | 0.25 | 0.6 |
| `time` 时间行 | 0.62 | 0.5 | 0.68 | 0.25 | 0.6 |
| `progressFill` 已播段 | 0.5 | 0.4 | 0.92 | −1（不保护，控件） | 0.85 |

| 参数 | 默认 |
|---|---|
| `progressTrackAlpha` | 0.25 |
| `volumeTrackAlpha` / `volumeFillAlpha` / `volumeIconAlpha` | 0.2 / 0.8 / 0.9 |

**来源**：原版 `AMVibrantColor.swift` 的头注和调用处（`WebLyricsScreen.swift:1013-1020`，以及原版窗口 `LyricsWindowView` 的 `secondaryTextColor`、`ProgressFillLayer`、音量胶囊）。依据等级「中」，是太阳之子截图逐通道反解出来的。

**还要实测**：要。见审计实测清单第 19 条：在亮色封面上逐通道量。

- 新窗口的背景是 Metal 画的。它和烘焙背景出自同一张封面，但亮度、饱和处理不同，平均色可能有偏差。
- 如果偏差明显，下一步改成从 Metal 背景本身取平均色。

---

## 每一行一个读屏元素

**改成了什么**

1. 歌词窗口的舞台视图（`StageHostView`，窗口那一种）是一张读屏列表，标签「歌词」。
2. 每一句歌词是列表里的一个静态文字元素：
   - 读原文；屏上画着读音、译文时，换行接着读。
   - 正在唱的那几句标成「选中」，列表的 `accessibilitySelectedChildren` 就是它们。
   - 按一下（VoiceOver 的 VO-空格）跳到那一句，跟鼠标点一句同一条路（`onLineClick`）。
   - 纯文本整页没有时间轴：不能按，也没有选中。
3. 元素按行复用，读屏焦点不会因为换一份数组而丢；换了文档才重建。
4. 元素的框每次被问时现算，因为行一直在滚：
   - 建了图层的行用图层的框；没建的按弹簧位置（整页按排出来的行顶）和行高估一个；
   - 再换算到屏幕坐标。
5. 正在唱的行变了，就更新选中并发 `selectedChildrenChanged`；换了歌就发 `layoutChanged`。
   - 只在读屏开着、而且它已经问过这些行的时候发。
   - 平时每帧只比一下数组。
6. 场景给出 `accessibilityLines()`、`accessibilityFrame(line:)`、`activeLines` 三个接口。

**来源**：README §6.2（AM 有 `SyncedLyricsLineAccessibilityElement`），以及审计「AM 有、我们完全没有的能力」。

**没做**：

- 读屏的指针命中（`accessibilityHitTest`）：指针在歌词上移动时读屏不会跟着落到那一句。
- 自定义转子（rotor）。

**还要实测**：要在真窗口上开 VoiceOver 或「辅助功能检查器」看，见「进度」。

---

## 自测

新加 `checkAMParityContent()`，放在 `lyrimuse-selftest/LyricsWindowPaneTests.swift`，挂在已有的 `lyrics-window-pane` 组里，不用新登记组。

- **Core**：
  - 三份合成 TTML（不含真实歌词），分别验证 `lm:auto` 为 false / true，以及 Apple 的 `automaticallyCreated="TRUE"`；
  - 桥接文档默认不是机器生成；
  - 四条的参数默认值；
  - 调参文件逐项覆盖（`playerPane.time.brightness` 改了、同档其他项不变）。
- **源码契约**：
  - 声明三种文案和显示条件；
  - 署名两种字体和单独对齐；
  - 末尾小字的景深和停稳；
  - 整页上下边两处都从参数来；
  - 读屏列表、选中、按下、只在读屏开着时通知；
  - 左栏三档染色、不再加亮合成、订阅背景色调、动态背景关着时不染色。

已有测试里跟这些代码相关的契约（整页滚动、末尾小字跟在最后一行下面、调试状态无重复键）都没有改到它们查的那几行。

---

## 进度（2026-11-30）

代码和文档都写完了，**全部没有编译过**，也没跑任何自测、没装机、没截图。改动的文件：

- Core：`C/StageParameters.swift`（新参数，以及 `StageVibrancyTier`、`StagePlayerPaneColors`）、`C/StageDocument.swift`、`C/StageTTMLParser.swift`。
- App：
  - `A/StageListScene.swift`（末尾小字、整页上下边、读屏接口、调试状态多一个 `disclaimer` 键）；
  - `A/StageHostView.swift`（读屏列表和每行元素）；
  - `A/StagePlayerPane.swift`（左栏颜色）；
  - `A/LyricsStageWindow.swift`（颜色档来源、动态背景开关传给左栏）；
  - `A/StageOffscreen.swift`（离屏左栏用参数表的颜色档）。
- 本地化：`Localization/Localizable.xcstrings`，加了三个键（经 `generate-strings.py --add` 生成）。
- 自测：`lyrimuse-selftest/LyricsWindowPaneTests.swift`。

**恢复构建后按这个顺序看**

1. `swift build`。下面这些最可能报错：
   - `StageHostView`：
     - `accessibilitySelectedChildren()` 的重写签名；
     - `NSAccessibilityElement` 子类里重写 `accessibilityFrame()`；
     - `MainActor.assumeIsolated` 返回 `NSRect?`；
     - `NSAccessibility.post(element:notification:)` 和 `.layoutChanged`。

     这几处我对过 SDK 头文件，写法照左栏 `StagePaneAccessibilityElement`。
   - `StageListScene`：
     - 私有嵌套类型 `FooterParagraph` 用在私有静态方法的签名里；
     - `StageFonts.weights.first { … }?.1`。
   - `StagePlayerPane`：`NSColor(hue:saturation:brightness:alpha:)`。
2. 自测，先跑这几组：
   - `lyrics-window-pane`：新的 AM 对齐那一段，加上调试状态无重复键；
   - `lyrics-window`：整页、末尾小字的契约；
   - `lyrics-stage`：解析器；
   - 本地化覆盖那一组：三个新键 15 种语言齐不齐。
3. 跟负责时序的同事对一下（`17-am-parity-timing.md`，他们正在改 `update`）：
   - 末尾小字的景深用的是 `update` 里的 `hasFocusRange` / `focusHi`；
   - 读屏的 `activeLines` 读的是 `debugActive`。

   如果那边改成按 `StageFrame` 的带符号距离画，末尾小字的距离应该取「最后一句的距离 + 1」（只在 ≥ 1 时），`activeLines` 改成 role == selected 的那几行。
4. 上屏（只开测试窗，测完 `debug/restore`）：
   - 末尾小字：唱到最后几句时由暗变亮、由糊变清，滚轮滚动时不糊；整页不糊。
   - 「自动生成」声明：用 `debug/stage-window` 载一份带 `lm:auto="true"` 的合成 TTML，看文案、位置、字号；关掉译文以后，声明要跟着消失。
   - 左栏颜色：亮、暗封面各一首，`debug/snapshot` 截图跟旧窗口的数对一下；关掉动态背景后要退回半透明白。
   - 读屏：用「辅助功能检查器」看列表的子元素个数、正在唱的那句是不是选中、按下能不能跳、框是不是跟着行滚。
5. 录屏校准：审计实测清单第 15 条（署名、声明、纯文本页）和第 19 条（左栏颜色）。
