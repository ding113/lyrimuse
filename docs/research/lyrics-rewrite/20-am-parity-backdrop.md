# 20 · Metal 背景对齐 Apple Music（审计第十四部分，43–48）

依据：`16-am-parity-audit.md` 第十四部分的「取值」一栏，以及 README 末尾的「总原则」。总原则是取离原版最近的值，证据排序为：本机取证 > 原版 Lyrimuse 拟合 > am-lyrics > Lyricify > 其他。

所有值都是 `StageBackdropParameters` 里有名字的参数，AM 的 uniform 名知道的就用 AM 的名字。调参文件 `<数据目录>/lyrimuse-stage-backdrop.json` 写了哪个键就覆盖哪个，所以录屏校准时只需要改数字。

纯计算在 Core 的 `LyricsStage/Backdrop/StageBackdropParity.swift`，selftest 在 `lyrimuse-selftest/StageBackdropTests.swift`。

## 43. 饱和度和模糊按窗口宽窄分档

**改成了什么**
- 宽窗口和窄窗口各有一档饱和度和模糊 σ。
- 宽 / 高在分界附近按 smoothstep 过渡，拖窗口改比例时不跳。
- 着色器 uniform 的 `saturation` 和离屏面的 σ 都按视图尺寸取（`tieredSaturation`、`tieredBlurSigmaPoints`）。
- CPU 调色链 `StageBackdropColor.chain(..., viewSize:)` 给了尺寸也按同一档算。

**参数和取值**

| 参数 | 取值 | 说明 |
|---|---|---|
| `saturation` | 2.4 | 宽窗口那一档，AM 的 uniform 名 |
| `portraitSaturation` | 2.0 | 窄窗口那一档 |
| `blurSigmaPoints` | 120 pt | 宽窗口那一档 |
| `portraitBlurSigmaPoints` | 85 pt | 窄窗口那一档 |
| `orientationAspect` | 1.0 | 宽 / 高 > 1 算宽窗口 |
| `orientationBlend` | 0.1 | 过渡带 0.95–1.05；0 = 硬切 |

**来源**
- 宽档：原版 `AMBackdrop`。注释写着「AM 宽窗口那一档是 2.4」，σ 是 120 pt。
- 窄档：原版和仓库历史里都没有。取 YouLy+ 的 iPad 背景：ibratabian17/YouLyPlus @2604da2e，`src/modules/lyrics/dynamicBkg.js` 里的 `_meshTargetSaturation` 和 `_meshTargetBlurRadius`。
  - 歌词态（exciting）横屏是 2.4 / σ 120，跟原版的宽档两项完全一致。所以把它的竖屏 2.0 / σ 85 当窄档。
  - 它按画布宽 > 高判横屏，这就是我们的分界 1.0。
- 过渡带是我们自己加的。YouLy+ 是按时间缓过去：σ 每秒最多变 60 pt，饱和度按 dt/0.4 逼近。

**还要不要实测**：要。录 AM 的窄窗口（竖长窗口），核对 2.0 / σ 85 和分界位置。

## 44. 网格扭曲：改到模糊之后

**改成了什么**

结构照 Lyricify iOS 的歌词态「pinch」：
- WXRIW/Lyricify-Backgrounds @cbef8a66，Apache-2.0。
- 文件：`AppleMusicIosBackground.hlsl` 的 `PinchVertex`，以及 `AppleMusicIosMesh.cs`。
- 做法分四步：
  1. 一套控制点网格，From 是规则格子，To 是扭过的格子。
  2. 在规则网格上做 Catmull–Clark 细分。
  3. 顶点 = lerp(From, To, smoothstep(acos(sin(πt/5))/π))，即 10 秒一个来回。
  4. 网格采样已经模糊好的那张面，横屏只取中间 80%。

我们的实现在合成 pass（`composite_fragment` / `stage_mesh_offset`），与 Lyricify 有三处不同：
- **反着取样**：不画网格几何，每个像素按位移往回找模糊面上的点。不会露空隙，也不会折叠。
- **细分直接取极限**：规则四边形网格上 Catmull–Clark 的极限曲面就是均匀双三次 B 样条，所以直接按 B 样条求值。
- **控制点数据自己生成**，见 `StageBackdropMeshWarp.offsets`：
  - 每个分量是两个低频平面波，系数是我们自定的；
  - 垂直于边的那个分量乘 sin(π·坐标)，到边上归零；
  - 边上只往外推，所以画面边上取样只往里收、不出模糊面。
  - 没有用 Lyricify 的预设数据，因为它可能源自 Apple。

我们只从 Lyricify 的预设里算了统计量（脚本只输出汇总数，不输出数据）：
- 横屏 5 套预设按 B 样条求值：位移均方根 0.10–0.17，最大 0.30–0.56（视图宽高记为 1）。
- 横屏预设边上的控制点只往外走，不折叠（雅可比最小 0.05–0.17）。
- 竖屏预设的边钉住不动。

我们这份数据在默认值下：均方根约 0.11，最大约 0.23，不折叠（反向映射雅可比最小约 0.12），取样不出界。差别是挤压没有 Lyricify 那么强：正向等效最小雅可比约 0.5，Lyricify 是 0.05–0.17。

其他做法：
- 横竖屏用同一个 9 × 9 网格，只有取多大一块随宽窄分档的权重过渡。Lyricify 竖屏用 6 × 6，并从 5 套预设里随机挑一套。
- 扭曲的时钟就是动画时钟，暂停时一起停。
- 原来模糊之前那层正弦位移是 Lyrimuse 自己加的，默认改为关（`meshWarpAmplitude` 0），只留着做对照。

**参数和取值**

| 参数 | 取值 | 说明 |
|---|---|---|
| `meshWarpTimeScale` | 5 | AM 的 uniform 名；一个来回 10 秒 |
| `meshWarpStrength` | 1 | 0 = 不扭 |
| `meshWarpDisplacement` | 0.24 | 生成数据的幅度 |
| `meshWarpEdgePush` | 0.25 | 边上往外推的比例 |
| `meshWarpColumns` × `meshWarpRows` | 9 × 9 | 上限 9 × 9 |
| `meshWarpLandscapeTextureScale` | 0.8 | 宽窗口取模糊面中间多大一块 |
| `meshWarpPortraitTextureScale` | 1.0 | 窄窗口取整张 |
| `meshWarpAmplitude` | 0 | 旧的模糊前正弦位移，默认关 |

uniform 追加了 `meshWarpMix`、`meshWarpTextureScale`、`meshWarpColumns`、`meshWarpRows`、`meshWarpOffsets[81]`，整个结构现在是 1536 字节。

**来源**：结构来自 Lyricify（见上）。幅度是对着 Lyricify 横屏预设的统计量定的。数据本身是自己生成的。

**还要不要实测**：要。
- 核对幅度、数据形状。
- 核对 macOS 的 AM 歌词页到底扭不扭：Lyricify 对照的是 iOS。

## 45. 换封面过渡：临时 0.5 s 线性

**改成了什么**
- 过渡曲线可以选。
- 截图时把混合值反解成进度（`progress(forMix:)`），这一步按所选曲线算。

**参数和取值**
- `textureTransitionDuration` = 0.5
- `textureTransitionEasesInOut` = false（线性）

**来源**：Lyricify 的封面 dissolve 是 0.5 s 线性。AM 的时长和曲线都不知道。

**还要不要实测**：要。这是临时值，录 AM 换歌的过渡后再定。

## 46. 暂停冻结；换歌时按歌名哈希定起始角度（临时照原版）

**改成了什么**

暂停冻结原来就有：`LyricsStageWindow` 按 `sample.playing` 设 `isAnimating`，动画时钟就停住。现在扭曲也跑在这个时钟上，暂停时一起停。

起始角度照原版：
- 原版的种子是 `PlaybackCoordinator.stableSeed("\(artist)|\(title)")`，即 FNV-1a 64。
- 起转时刻 = `AMBackdrop.startTime(seed:)` = 种子 % 5040。5040 是周期 240、140、180 的最小公倍数。
- 原版每次封面到货重新烘焙时读一次歌名；新的图层实例会触发交叉淡入，动画从起转时刻重新开始。

我们的实现：
- 计算在 `StageBackdropPhase`。
- 视图有 `trackSeedKeyProvider`，封面到货那一刻问它要「歌手|歌名」。
- 控制器提供的是 `LocalPlaybackSource.shared` 的 artist|title，和原版读的是同一个来源。
  - 只对数据源是 `StageLiveSource` 的窗口提供：真歌词窗口，以及跟随播放的调试舞台窗。
  - 放 TTML 夹具的窗口不提供，接着当前角度转。
- 新的一首歌：新封面此刻的转角 = 这首歌的起转时刻，之后随时钟走。
- 同一首歌又来一张封面（比如高清版）：接着转，不重新开始。
- 同一张专辑封面换了一首歌：照样交叉淡入到新角度，同原版。

每张封面有自己的转角偏移（`StageBackdropScene.phaseOffset` / `fromPhaseOffset`）：
- 旋转 pass 里新旧两张各按各的逆矩阵叠，再混合。uniform 追加了 `fromInverseModels[3]`。
- 两张转角一样时，结果跟原来「同一个 uv 上混两张」逐像素相同。
- 过渡途中两张转角不同时，混合结果烘不成一张纹理：
  - 同一首歌又来一张：原地换掉目标，过渡接着走；
  - 又换了一首：屏上占多数的那张留下当「旧」那张。这种情况很少，另一张那一小部分会直接撤掉。

**参数和取值**
- `phasePerTrack` = true（false = 接着当前角度转）
- `trackPhaseCycleSeconds` = 5040

**来源**：原版 Lyrimuse 的 `PlaybackCoordinator.stableSeed`、`AMBackdrop.startTime` / `cycle`，以及 `WindowBackgroundLayers` 用实例身份当触发键。AM 本身的行为不知道。

**还要不要实测**：要。录 AM：
- 换歌时转角会不会重新开始；
- 暂停时是不是冻结。

## 47. 浅色模式：背景的亮色系数真正生效

**改成了什么**
- 背景的暗 / 亮配色跟本 App 的外观走：`NSApp.effectiveAppearance`，用 KVO 监听。设置 › 通用 › 外观选「自动」时就是跟系统。
- 浅色时 `schemeMix` = 0，着色器按 `factorForLightMode` 压黑。
- 切换时按原有的 `colorSchemeTransitionDuration` 过渡。
- 歌词窗口本身不变：照旧固定 darkAqua，白字、深色红绿灯和菜单。
- 视图的 `colorScheme` 属性只在读不到外观、或关掉跟随时兜底。
- 映射是 Core 里的纯函数 `StageBackdropColorScheme.resolved`。

**参数和取值**
- `followsAppAppearance` = true
- `factorForLightMode` = 0.8333，`factorForDarkMode` = 1。两个都是 AM 的 uniform 名，数值没变。

**依据**
- 取证（强）：AM 背景着色器的 uniform 里分 `factorForDarkMode` / `factorForLightMode` 两套，说明 AM 按外观取。
- 「音乐」没有自己的外观设置，跟系统走，所以它的背景跟的是 App 的有效外观。我们对应的就是本 App 的有效外观。
- 我们窗口锁深色只是为了白字和窗口控件好认。背景用的是这扇窗不锁时本该有的外观。
- 0.8333 来自 Lyricify 的主题压黑：暗 0.4、亮 0.333。

能力清单里的「背景的亮色系数」和「饱和度按窗口宽度分档」（见 43）都已经落实。

**还要不要实测**：要。
- 对比 AM 浅色和深色下背景的亮度。
- 看 AM 浅色时歌词字色变不变。我们是不变。

## 48. 随音乐律动

保留，没有动（见 `12-backdrop-audio-pulse.md`）。

## 改动的文件

**Core**
- `StageBackdropParameters.swift`：新参数、默认值、夹范围。
- `StageBackdropParity.swift`（新）：分档、网格扭曲、起转时刻、配色映射。
- `StageBackdropGeometry.swift`：σ 分档。
- `StageBackdropUniforms.swift`：新字段，1536 字节。
- `StageBackdropShaders.swift`：每张封面各自叠层，合成 pass 里扭曲。
- `StageBackdropCrossfade.swift`：可选曲线。
- `StageBackdropEncoder.swift`：场景按封面带转角偏移，截图按曲线反解。
- `StageBackdropColor.swift`：`chain(..., viewSize:)`。

**App**
- `StageBackdropView.swift`：`trackSeedKeyProvider`、跟 App 外观。
- `StageLyricsWindowController.swift`：`applyBackdrop` 里接 `trackSeedKeyProvider`，只加了几行。

**Selftest**：`StageBackdropTests.swift`。

## 进度（2026-11-30）

**第一轮**
- 43、44、45、46、47 的代码和 CPU 自测都已完成。
- 协调者统一编译过，整包零报错，着色器也在其中；自测失败已由协调者修完。

**第二轮**（只写代码和文档，没有编译和测试）
- 新逻辑的 GPU 自测，在 `StageBackdropTests.swift` 里：
  - **换歌转角**
    - 过渡起点就是旧封面按它自己的转角（`fromInverseModels`）；同时核对转角差 100 秒画面确实不同，否则上一条没有意义。
    - 走完就是新封面在「动画时钟 + 偏移」那个转角。
    - 同一张、同一个转角不重来；同一张专辑封面换了转角照样过渡。
    - 过渡途中两张转角不同：同一首歌又来一张时，目标原地换掉，过渡接着走。
    - 又换了一首时，屏上占多数的那张留下当「旧」那张：0.2 时留旧的，0.6 时新的那张升上去，并按它自己的转角接着画。
  - **网格扭曲**（σ 设小，免得模糊把差别抹平）
    - 扭曲量为 0 的 2.5 s 跟强度 0 逐像素相同。
    - 扭满的 7.5 s 平均差 > 2/255。
    - 宽窗口取中间 80%：中心不动，边上取的是往里那一圈。
- `BackdropPulseTests` 的整帧对比关掉了扭曲（强度 0），并取整张模糊面（裁切 1），只看脉冲。
  - 旋转 pass 的脉冲镜像不受影响：模糊前的正弦位移默认为 0，CPU 和 GPU 两边一致。
  - 取景模式只出调参图、没有断言，照默认样子画。
- README 索引加了本章这一行；12 章开头补了一句指向本章。

**待做**
- 编译和全量自测（第二轮新加的 GPU 自测还没跑过）。
- OBS 舞台（`ObsStage.swift`）共用 `StageBackdropScene`，所以 43/44/45 自动生效；46/47 没有接，接着当前角度转，固定暗色。要不要接再定。
- 截图：宽 / 窄 / 正方形窗口的分档，10 s 一个来回的扭曲。
- 真机：浅色外观下的背景，换歌时的转角。
- 照上面各条的「实测」录 AM 校准。
