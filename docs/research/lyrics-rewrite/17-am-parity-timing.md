# 歌词舞台的时序与滚动照 Apple Music 改（2026-11-30）

依据是 `16-am-parity-audit.md`（下称「审计」）。这一份管「每一行在什么时候处于什么状态、在哪个位置」；每种状态画成什么样归负责样式的同事。

## 〇、状态接口（给画样式的同事，先看这一节）

**一句话**：场景每帧问时间线要一份 `StageFrame`，里面有锚、选中的行、每一行的 `StageLineState`（选中 / 已选中未开唱 / 非当前行，带符号的距离）、占锚的间奏点；场景把这一行的状态放进 `StageLineFrameInput.state` 交给 `StageLineNode` 去画。

### 0.1 Core：`StageTimeline.frame(at:previous:jumped:) -> StageFrame`

文件 `lyrimuse/Sources/LyrimuseCore/LyricsStage/StageTimeline.swift`。

```swift
public enum StageLineRole: String, Codable, Equatable, Sendable {
    case selected          // 正在唱（AM selected）：已选中，行首 ≤ t
    case selectedUpcoming  // 已选中、还没开唱（AM selectedUpcoming）：已经滚到锚位，行首还没到
    case deselected        // 非当前行（AM deselected）
}

public struct StageLineState: Equatable, Sendable {
    public var role: StageLineRole
    /// 带符号的距离（行）：选中的两种都是 0；上方已唱过的为负（−1 = 紧挨着的上一行），下方还没唱到的为正。
    /// 间奏点占锚时它那一格算 0：前一行 −1、后一行 +1。开场（第一句还没被选中）时第一句 +1、第二句 +2……
    /// 不封顶，用的一方自己封顶。
    public var distance: Int
    /// 这一行是不是滚动锚（对准 selectedLinePosition 的那一行）。
    public var isFocus: Bool
    public var isSelected: Bool   // role != .deselected
    public var isAbove: Bool      // deselected 且 distance < 0（上方，已唱）
    public var isBelow: Bool      // deselected 且 distance > 0（下方，未唱）
}

public struct StageFrame: Equatable, Sendable {
    public var timeMs: Double            // 求值用的时刻（高亮时钟；连续播放时不往回走）
    public var focus: StageFocus?        // 滚动锚：.line(i) 或 .interlude(k)
    public var isOpening: Bool           // 开场：第一句还没被选中，第一句放在 firstLineStartingPosition
    public var selected: [Int]           // 选中的行（含已选中未开唱），升序
    public var lines: [StageLineState]   // 每行一份，下标同 document.lines
    public var focusedInterlude: Int?    // 占着锚的间奏点（第几段）
    public func state(_ i: Int) -> StageLineState
}
```

- 状态全由时间线定，场景不再自己猜：`selected` 就是 AM 的「选中」（同时选中最多 `maxSelectedLines` 行），`selectedUpcoming` 是其中还没到行首的那几行。
- 每行什么时候进、出「选中」也是公开的：`StageTimeline.selectStartMs[i]`（滚到锚位、变成已选中未开唱的时刻）、`selectEndMs[i]`（退成上方那一行的时刻；最后一行是 `Int.max`）。
- 间奏点：`StageInterlude` 多了 `handoffMs`。`[visibleStartMs, handoffMs)` 是点占锚、占一排的区间；`handoffMs` 起点收起（原版：0.45 s 缩到 0.4 并淡出），同一刻锚交给下一行；`endMs` 是下一行行首。前奏 `visibleStartMs = 0`。
- 旧接口留着给还没改的场景（灵动岛）：`activeLines(at:)` = 此刻正在唱的行（role == .selected）；`focus(at:scrollTime:)` = `frame(at:).focus`，`scrollTime` 不再用；`lookAheadMs(at:)` 恒为 0。

### 0.2 App：`StageLineFrameInput` 新增两项

文件 `lyrimuse/Sources/lyrimuse/LyricsStage/StageLineNode.swift`（只加字段，带默认值，旧的调用处照样编译）。

```swift
/// 这一行此刻的状态；nil = 场景没给（灵动岛还没接），按 selection 画。
var state: StageLineState? = nil
/// 用户正在手动滚动（AM deselectedScrollTextColor 那一档）。
var userScrolling: Bool = false
```

- 窗口和悬浮歌词的场景每帧都填 `state`；`selection`（0…1 的选中程度）照旧给，选中的两种都朝 1 走。
- 怎么画由样式那边定，时序这边的约定只有：
  - `selectedUpcoming`：在锚位上、行首还没到。扫线函数在行首前本来就是全未唱，`selection` 为 1。
  - `selected`：正在唱。
  - `deselected` + `distance < 0`：上方已唱；`distance > 0`：下方未唱。
  - 背景人声跟着行走：行是选中的（两种都算）就展开，退成非当前行就收起；背景人声没唱完这一行就还是选中的（第四轮），所以背景人声不会跟着主唱提前收。延续（`incomingCarry`）默认关。
  - `userScrolling` 为真时，手动滚动那一档（审计第 14 条：字 0.8、不糊）。
- 场景里每行的景深（透明度、模糊、缩放）目前还按 `abs(distance)` 查对称的表（现状），审计第 21–23 条要改成按带符号距离查不对称表，改的时候直接用 `state.distance`。

### 0.3 改接口的记录

- 2026-11-30：`StageLineFrameInput.state` 定为可选（nil = 场景没给，按 `selection` 画），灵动岛的场景还没接时照旧能编译。
- 2026-11-30 第四轮（用户报：主唱唱完退场时，没唱完的背景人声跟着一起退了）：
  - 根因：
    - 一是 am-lyrics 的「背景人声延续」：背景人声拖进下一行 ≥800 ms 时，原行在 max(主唱尾, 下一行行首) 就退场，背景人声挪到下一行上方；
    - 二是三处「还在唱」只看主唱：真重叠时锚留不留在前一行、lyra 那条「还在唱的行顶部不出屏」、悬浮歌词主位留不留「另一句还在唱的」。

    选中区间本身按原版算了背景人声（`lineEndMs` = max(主唱尾, 背景人声尾)），不重叠、不延续的情况原来就对。
  - 改成（原版拟合：一行的结束 = max(主句最晚的字, 背景最晚的字)，主句唱完、背景还在唱时不换行，背景唱完才滚动）：
    - 背景人声没唱完，这一行就不算唱完：一直是「正在唱」、不退成上方那一行，背景人声不收、不变暗、不糊。
    - 下一句在背景人声唱完前就开始：两行一起选中（`maxSelectedLines` 以内）。背景人声越过下一句主唱开头 ≥100 ms 算真重叠（原版 `overlapBackgroundMinMs`），锚留在这一行，背景人声唱完才滚；只越过一点点（<100 ms，当时间噪声）时下一句开唱就滚，这一行照样亮到背景人声唱完。
    - lyra 那条「还在唱的行顶部不出屏」也算背景人声；整首逐行的歌，行里带背景人声的也等背景人声唱完再退。
    - 背景人声延续改成补充、默认关（`carriesBackgroundToNextLine` = false，打开后照旧按 `backgroundCarryMinMs` = 800 挪）。统一规则下背景人声一直留在自己那一行，不需要挪。
  - 悬浮歌词：主位「另一句还在唱」改按 `StageTimeline.isSinging`（含背景人声），背景人声唱完才收。
  - 灵动岛：换句时机走同一条时间线，不重叠时背景人声唱完才换；槽只有一行、本来就不画背景人声，下一句开唱后按原版单行面的规则放最新开唱的那句。
  - 测试：合成夹具 `Fixtures/lyrics-stage/background-tail.ttml`（背景人声晚 200 ms / 600 ms / 1.5 s，不重叠、重叠、只越过 50 ms），每 10 ms 一帧断言这一行的状态、背景人声展开、锚、重叠时两行都选中。
- 2026-11-30 第三轮（屏上验证后）：
  - 开场位改成跟锚点同一个对齐点：原来开场把第一句的「行内 52% 处」放在 52%，高的行（带译文、折行）会比按 0.15 个视口高算的位置偏高（1020×680 窗口里一行约 73 pt 高时少落 11 pt）；现在第一句「行内 37% 处」放在 52%（`StageScroll.anchorShift` 多了 `lineFraction`）。
  - `debug/snapshot` 的离屏截图按真窗口此刻滚动条露没露画（`StageOffscreen.renderWindow` 的 `scrollIndicatorVisible`，取 `StageListScene.isScrollIndicatorShown`），跟着「闲置时隐藏」收起时截图里也不画。
  - 夹具 `line-only.ttml` 的注释改成新门槛：前奏 ≥5 s、间奏 ≥6 s，L4 到 L5 的 6.9 s 现在出点，最后一行一直选中。
- 2026-11-30 第二轮：滚动的纯逻辑挪进 Core 的 `StageScroll.swift`（`StageScrollAnchor`、`StageScrollMotion`、`StageScroll`、`StageManualScroll`、`StageScrollIndicatorLayout`），列表场景只调它；滚动条改成跟窗口「闲置时隐藏」走（`StageListScene.setChromeVisible`，`LyricsStageWindow.applyIdle` 里叫），删了 `StageScrollIndicatorStyle.idleSeconds`。
- 2026-11-30（内容那边的两处依赖，19 文档）：
  - 末尾署名吃景深：原来读 `update` 里的 `hasFocusRange` / `focusHi`，现在改成「最后一句的带符号距离 + 1」，不足 1 按 1（`max(1, frame.state(last).distance + 1)`）。
  - 读屏的 `activeLines` 读 `debugActive`：现在 `debugActive` = 角色为 `.selected`（正在唱）的行。
  - 读屏「按下」改走 `StageHostView.tapLine`（跟鼠标点同一条路：舞台当场落到那一句并冻结 1 s，再交给 `onLineClick`）；`LyricsWindowPaneTests` 里钉的那一句契约跟着改了。

## 一、逐条

格式：审计编号 → 改成了什么 → 参数名和取值 → 来源 → 还要不要实测。

**选中区间（第 1、3、5 条的共同底子）**：每行一个 `[selectStartMs, selectEndMs)`，建时间线时算好，每帧二分查找。

- 进：
  - 逐字文档：上一句唱完、下一句行首两者取早；
  - 同时开始的几行一起进；
  - 前面是间奏 / 前奏：点收起那一刻（下一句行首前 0.8 s）进；
  - 整首逐行：到行首才进。
- 出：
  - 唱完就出；有背景人声延续到下一行时截在 max(主唱尾, 下一行行首)；
  - 后面是间奏：等点出现（唱完后 1.2 s）才出；
  - 整首逐行：下一句进的时候出；
  - 最后一行一直选中（原版行为，尾奏有没有点待录屏）。
- 「唱完」= 主唱和背景人声里最晚的结束（原版 `gapLineEndMs` 含背景人声；审计第 1 条写的是「主唱的结束」，以原版代码为准）。

| 审计 | 改成了什么 | 参数名 = 取值 | 来源 | 实测 |
|---|---|---|---|---|
| 1 换行时机 | 去掉 `t + 100 + clamp(间隔, 350, 500)` 的滚动时钟；锚 = 最晚选中的那一行，选中区间见上。背靠背的两句在下一句行首滚，不再早 450 ms | 无单独参数（规则写在 `StageTimeline`）；`lookAheadMs(at:)` 只留旧接口，恒为 0 | 原版 `LyricsSyncEngine.scrollLeadIndex`（拟合·中） | 要：起滚延迟跟间隔有没有关系（清单 1） |
| 3 唱完即退 | 唱完那一刻退成非当前行、距离 −1（上方第 1 行）；不再「间隔 <7 s 亮到下一句」 | 同上 | 原版：景深锚跟滚动锚走（`LyricsLayerList.updateDepth`） | 要：唱完多久变暗（清单 3） |
| 5 逐行歌词 | 整首逐行（`timing == .line`）时行首才进选中、同时滚和亮；「一起亮」不再淡入 | `lineSyncedFadeMs` = 0（原 300） | 原版：逐行不抢跑（`scrollLeadIndex` ①） | 要（清单 5） |
| 6 合并滚动 | 删掉。起点相差多少都各自滚 | 删 `scrollGroupWindowMs`、`scrollGroupLeader`、`focusRange` | 原版每句各自滚 | 要（清单 6） |
| 7 重叠时的锚 | 维持：更早的一行还在唱（主唱或背景人声）、并且跟下一行真重叠（主唱拖过去 ≥2 个词，或背景人声越过下一句开头 ≥100 ms）时锚留在它；lyra 的「还在唱的行顶部不出屏」留着，也算背景人声 | `overlapMinTrailingWords` = 2；`overlapBackgroundMinMs` = 100；`partnerProtectMs` = 500（0 = 关）；`maxSelectedLines` = 4 | am-lyrics、lyra（⑤）；4 = 原版当前行 + 往前三行 | 要：AM 锚放哪句、最多几句同亮（清单 6）；lyra 那条 AM 不这样就设 0 |
| 8 时钟、跳转 | 偏差 < 0.5 s 只走 τ 300 ms 的低通，不硬跳（删 AMLL 的 150 ms / 60 ms 跳转判定）；点一句：舞台当场落到那一句行首，1 s 内不采纳播放器的时间，之后差得远就跳；锚一次跳过 3 行以上整页走 0.45 s 临界弹簧（不再 >12 行直接落位） | `clock.hardJumpThresholdMs` = 500；`clock.lineTapProgressFreezeDuration` = 1000；`maxStaggerJumpLines` = 3；`jumpSpringTimingParameters` = 临界、response 0.45 | AM 日志（中）；原版 `transitionStyle`、`LyricsDepthMotion.lineResponse` | 冻结时长要（清单 7） |
| 9 锚点 | 锚行「行内 37% 处」对准视口 37% 处（间奏点那一排同样） | `selectedLinePosition` = 0.37 | 原版 `activeAnchor`、`aligned()`（拟合·中） | 要（清单 8） |
| 10 开场 | 第一句还没被选中时，第一句「行内 37% 处」（跟锚点同一个对齐点）放在视口 52% 处，滚到锚位时正好落差 0.15 个视口高；有前奏点时点在它上面；第一句进选中时走「出间奏」那条弹簧滚到锚位。没有前奏点时行首才滚 | `firstLineStartingPosition` = 0.52 | 原版 `introAnchor`（弱–中） | 要（清单 8） |
| 11 换行弹簧 | response 0.62 s、阻尼比 0.84；悬浮歌词、灵动岛的换句同一条 | `lineChangeSpringTimingParametersValues` = `.lineChange`（k≈102.7、c≈17.0）；译文开关仍用 `.line`（100/18，第 27 条的临时值） | 原版 `LyricsLineStagger`（拟合·中） | 要：快歌慢歌是否不同 |
| 12 逐行错开 | 原版公式：按换句前这一行离视口顶的距离，每 3 个字号晚 50 ms，最多 400 ms，锚上方的行也在波里；位置改成加法弹簧（`StageScrollSpring`），每次换句挂一笔，几笔叠着走，连续快换句时波浪不消失 | `lineStaggerPitchEm` = 3、`lineStaggerMs` = 50、`lineStaggerMaxMs` = 400（删 `lineStaggerMaxSteps`） | 原版 `LyricsLineStagger.delayMs`、`relayout` 的加法动画 | 要（清单 8） |
| 13 进出间奏 | 整页一起走、不错开；新出现的点那一排直接落位只淡入；点那一排从出现到交出锚占位，位置变化由整页弹簧带过去 | `animateInstrumentalStartSpring`、`animateInstrumentalEndSpring` = 临界、response 0.45 | AM 日志 `animateInstrumentalStart/End`（中）；原版 `.page` | 要：曲线（清单 8） |
| 14 手动滚动 | 滚动期间锚停住（换句不带着列表走）；停手 150 ms 吸附到最近的一行；停手 5 s 滚回当前行（滚开超过视口 25% 走跳转那条弹簧，近的走换行那条）；点一句、跳转、重排时当场回；滚动时字 0.8 交给样式（`userScrolling`） | `autoSnapAfterScroll` = true、`userScrollResumeMs` = 5000、`snapScrollToLines` = true、`snapScrollDelayMs` = 150、`maxStaggerDriftFraction` = 0.25、`deselectedScrollTextAlpha` = 0.8 | am-lyrics（⑤）、AM 名字；原版漂移判定 | 要（清单 9） |
| 31 间奏门槛、时间窗 | ≥6 s 才出点；唱完后 1.2 s 出现；下一句前 0.8 s 收起并交出锚。逐行、不知道唱到几点时行首隔 ≥15 s 才出、假定唱了三分之一（最多 8 s） | `instrumentalBreakMinGapMs` = 6000、`interludeEnterDelayMs` = 1200、`interludeHandoffMs` = 800、`plainIntervalMinMs` = 15000、`plainAssumedSingingCapMs` = 8000 | 原版 `GapRule`（中） | 要（清单 14） |
| 33 前奏门槛 | ≥5 s 才出前奏点 | `introMinMs` = 5000 | 原版 `GapRule.minIntroMs` | 要（清单 14） |

**AM 有、我们原来没有的能力（归时序这边的）**

| 能力 | 做法 | 参数 | 实测 |
|---|---|---|---|
| 换行弹簧分档 | 按这次换行离上一次换行的间隔取档，档内是一条弹簧；另有跳转、进出间奏三类各一条 | `lineChangeSpringTiers`（默认空 = 不分档，全用上面那条） | 录快歌、慢歌各一首再填 |
| 进出间奏的专用滚动 | 见第 13 条 | `animateInstrumentalStartSpring` / `EndSpring` | 要 |
| 手动滚动吸附到行 | 见第 14 条 | `snapScrollToLines`、`snapScrollDelayMs` | 要 |
| 滚动条 | 原版对着 AM 量的自绘指示条：轨道 6 pt α0.08、滑块 12 pt α0.30，中心距右缘 59 pt，上留 90、下留 40，滑块不短于 40；居左排才画；换句时滑块走整页弹簧，手动滚动跟手；跟窗口「闲置时隐藏」的控件一起淡出淡入（原版指示条在控件的淡出组里；没开那个设置、左栏收着时一直露），手动滚动时一直露（淡出 0.4 s、淡入 0.15 s） | `showsVerticalScrollIndicator`（窗口 true，其余 false）、`scrollIndicator` | 要 |
| 隐藏已唱过的行 | 锚上方的行淡到 0，手动滚动时照常显示 | `hidePreviousLines` = false（AM 默认显示） | 不用 |
| 同时选中行数上限 | 超了只留最晚开始的 | `maxSelectedLines` = 4 | 要 |
| 小于 0.5 s 的修正只平滑 | 见第 8 条 | `hardJumpThresholdMs` = 500 | 不用 |
| 点按后冻结进度 | 见第 8 条；读屏按下同一条路；调试数据源（`StageFileSource`）也能点了跳 | `lineTapProgressFreezeDuration` = 1000 | 要 |

**没做的**：`focusStyle`、`lineDelay`、`maxEndTimeOffset` 语义不明，没接；AM 日志「1 秒没有新时间源退回旧的」不适用（我们只有一个时间源）。

## 二、进度（2026-11-30，按协调要求收尾）

### 已完成（都没编译过）

- Core：
  - `StageTimeline.swift` 重写：选中区间、`StageFrame` / `StageLineState` / `StageLineRole`、间奏 `handoffMs`、逐行歌词的间奏规则、旧接口兼容（`focus(at:scrollTime:)`、`lookAheadMs`、带 `scrollTime` 的背景人声查询）；
  - `StageClock.swift`：只有 ≥0.5 s 才硬跳、点按冻结（`tap(toMs:)`）；
  - `StageSpring.swift`：`.lineChange`、`.page`、`StageLineChangeSpringTier`、加法弹簧 `StageScrollSpring`；
  - `StageParameters.swift`：上表的参数，新增 `StageScrollIndicatorStyle`；窗口的默认值打开滚动条。
- App：
  - `StageListScene.swift`：`update` 改按 `StageFrame`；锚位、开场位、加法弹簧的错开 / 整页 / 进出间奏；手动滚动停锚、吸附、回位；滚动条；`hidePreviousLines`；时间线参数变了重建时间线；
  - `StageOverlayScene.swift`：换句时机改按 `StageFrame`，交 `state`；时间线参数变了重建；
  - `StageHostView.swift`：`tapLine`（鼠标点、读屏按下）；
  - `StageLineNode.swift`：`StageLineFrameInput` 加 `state`、`userScrolling` 两个字段（只加字段）。
- 自测：`LyricsStageTests` 的时间线、时钟两节换成新值，加了选中区间、开场、间奏、点按冻结、加法弹簧、新默认值的断言；`LyricsWindowPaneTests` 改了读屏按下那一句契约。

### 第二轮（2026-11-30，同样没编译过）

- 行为测试组 `lyrics-stage-scroll`（`lyrimuse-selftest/StageScrollTests.swift`，已在 `main.swift` 登记），测的是 Core 的 `StageScroll.swift`：锚位和 lyra 让位、换句走哪种滚动（逐行错开 / 整页 / 进出间奏 / 跳转 / 开场 / 减弱动态效果 / 弹簧分档）、错开延迟、离视口远的行直接落位、按运动挪行、手动滚动的停锚 / 吸附 / 滚回 / 偏移上限、滚动条的几何和露不露。列表场景的对应几段改成调这些函数。
- 滚动条跟窗口「闲置时隐藏」挂钩：`LyricsStageWindow.applyIdle` 把控件露 / 收交给 `StageListScene.setChromeVisible`；场景自己那套指针判定（3 s）删了。没开那个设置、左栏收着时一直露（同原版的「常显」），手动滚动时一直露。
- README 的文档索引加了这一份。

### 还没做的

- 间奏点的样子（第 32 条，样式那边）：姿态的收起要从 `handoffMs` 开始（原版 0.45 s 缩到 0.4 并淡出）。
- 灵动岛的场景还走旧接口（自动拿到新的换句时机）；要不要改成 `frame` 由灵动岛那边定。

### 编译时最可能报错的地方

第二轮新加的：

- `StageScroll.swift`：`StageScrollIndicatorLayout.make` 用的是结构体自动生成的逐项构造器（同一个模块里，内部可见）；`StageManualScroll.resume()` 里 `self = StageManualScroll()`；`StageScrollMotion` 带关联值的 `Equatable`。
- `StageListScene`：`StageScroll.advance(&states[i].y, …, params: params, …)`（inout 一个属性的同时读另一个属性）；`states.map(\.y.target)`；`if case .stagger = motion`。
- `StageScrollTests`：局部函数 `motion(_:_:reduce:interval:_:)` 中间有默认参数、最后一个不带标签；`.stagger(.lineChange)` 这类隐式成员。

第一轮的（已经编过、零报错，留作记录）：

1. `StageListScene.update` 里的局部函数 `move(_:to:height:)`：`inout StageScrollSpring` 参数、`switch motion` 取关联值；调用处 `move(&states[i].y, …)` 已经先把行高取出来，避免同时读写 `states`。
2. `StageListScene` 的私有类型 `AnchorKey`、`ScrollMotion` 用在私有存储属性、私有方法上。
3. `StageTimeline.frame(at:previous:jumped:)`：`if continuous, let previous, previous.timeMs > t` 这种简写；`previous.map { … } == true`。
4. `StageTimeline` 同名重载：`backgroundExpanded(line:in:)` 和 `(line:t:scrollTime:focus:)`、`isCarryActive(_:t:)` 和 `(_:t:scrollTime:)`、`incomingCarry(line:t:)` 和 `(line:t:scrollTime:)`。
5. `StageHostView.tapLine`：`source as? StageFileSource`（`source` 是 `StageSource?`）、`PlaybackCoordinator.shared.acceptsSeek`。
6. `StageParameters`：`public static let window: StageSurfaceParameters = { … }()`；新的 `Codable` 结构 `StageScrollIndicatorStyle`、`StageLineChangeSpringTier`（后者在 `StageSpring.swift`）。
7. 删掉的参数：`StageClock.Parameters` 的 `seekForwardMinMs` / `seekForwardFactor` / `seekBackwardToleranceMs` / `pausedSeekMs`，`StageTimelineConfig` 的 `lookAheadMinMs` / `lookAheadMaxMs` / `lastLineHoldMs` / `scrollGroupWindowMs` / `dimsNestedShortLines`，`StageSurfaceParameters` 的 `lineStaggerMaxSteps` / `snapJumpLines`。grep 过没有别处引用；别的同事这段时间新加的引用要再 grep 一次。
8. 自测里 `[StageFocus?]` 数组字面量写 `[.line(0), .line(1)]`。

### 恢复构建后要重点看的行为（含录屏要量的点）

- 逐字歌词、间隔 1–5 s 的歌：上一句唱完就滚，下一句在锚位上按「已选中未开唱」等到行首；背靠背的两句在下一句行首才滚（不再早半秒）。
- 间奏 ≥6 s：上一句唱完后还亮 1.2 s，点出现时整页滚到点那一排；下一句前 0.8 s 点收起、下一句滚到锚位等着，开唱时只染色。5.9 s 的间隔不出点。
- 前奏 ≥5 s：第一句在 52% 处、点在它上面；第一句行首前 0.8 s 滚到 37%。
- 整首逐行（LRC）：行首那一刻同时亮、同时滚。
- 错开：从视口顶往下一道波，最晚 400 ms，锚上方的行也动；连续快换句时波浪还在。
- 跳转、点远处一句：整页 0.45 s 滚过去，不再直接落位；点一句时那一句当场选中，1 s 内不闪回旧位置。
- 手动滚动：滚的时候换句不带着列表走；停手后吸附到最近的一行；5 s 后滚回；滚动条一直露着、跟手。
- 滚动条：开着「闲置时隐藏」、左栏露着时，指针在窗里静止 3 s 跟左栏控件、红绿灯一起淡出，一动鼠标就回来；没开那个设置时一直露着。
- 悬浮歌词：上一句唱完就换句，下一句先以未唱的样子占主位。
- 录屏要量（审计实测清单）：
  - 第 1 条：起滚延迟与间隔的关系；
  - 第 5 条：逐行歌词的亮、滚时刻；
  - 第 6 条：0.54 s 内的连句是否各自滚；对唱时锚在哪句；最多几句同亮（`maxSelectedLines`）；
  - 第 7 条：远跳、点按的动画，点按后冻结多久（`lineTapProgressFreezeDuration`）；
  - 第 8 条：锚点、开场位、快慢歌的弹簧（`lineChangeSpringTiers`）、逐行起步差、进出间奏的曲线；
  - 第 9 条：手动滚动后多久回、吸不吸附、滚动时的颜色、滚动条；
  - 第 14 条：间奏 5 / 6 / 7 s 从多长开始出点，点出现、收起的时刻；前奏门槛；尾奏有没有点（我们最后一行一直选中、不出尾奏点）。

### 用户反馈:滚动条一直挂着(2026-11-30)

用户关着「闲置时隐藏」时,右边的滚动条一直露着。原来的规则是「窗口控件露着或正在手动滚动」就露,而没开闲置隐藏时控件一直算露着。
改成照 AM 的 `showsVerticalScrollIndicator`(UIKit 的滚动指示条)和 macOS 默认的「自动显示滚动条」:平时不露,滚动时出现,
停手 `scrollIndicator.lingerSeconds`(1 秒)后淡出;系统设置里「显示滚动条」选了「始终」(`NSScroller.preferredScrollerStyle
== .legacy`)时一直露。不再跟窗口控件的闲置隐藏走。`StageScroll.indicatorVisible(enabled:alwaysShows:sinceLastScroll:lingerSeconds:)`,
停手后那一段场景不停表(`indicatorLingering`),`lyrics-stage-scroll` 组钉着。

### 用户反馈:换行偏慢(2026-12-08)

用户对比 Apple Music:「现在换行的动画速度好像比 apple music 要慢。尝试调高换行动画速度，大致是一个非线性的动画。」

原版拟合的曲线形状不动(非线性的弹簧:起步快、落位软),整套按 4/3 倍速走(`StageSpringParameters.lineChangeSpeed`):弹簧、逐行错开、
景深、缩放一起快,彼此还是同步的。悬浮歌词、灵动岛的换句同一条。

| | 原来 | 现在 |
|---|---|---|
| 换行弹簧 | response 0.62 s、阻尼比 0.84 | 0.465 s、0.84 |
| 走到一半 / 九成 / 停稳(2%) | 152 / 311 / 404 ms | 114 / 233 / 303 ms |
| 逐行错开 | 每 3 em 晚 50 ms,最多 400 ms | 37.5 ms,最多 300 ms |
| 景深 / 缩放 response | 0.45 / 0.5 s | 0.3375 / 0.375 s |

没有照搬 AMLL 的常规档(ω 13.7–15.6、阻尼比 1.16):它起步快、尾巴长,到九成要 302–343 ms,不比原来快。进出间奏、跳转那条(0.45 s
临界)没动。这是按用户的眼睛调的,不是量的:终端没有屏幕录制权限。要再调,改 `lyrimuse-stage-params.json` 或者 `lineChangeSpeed`;有权限
之后录「音乐」的歌词页逐帧量行位置再定。
