# Apple Music 原生歌词渲染：本机取证

> **方法**：只读检查本机 `/System/Applications/Music.app`（Music 1.7.3，macOS 27.3，build 26C5047e），包括链接库、资源文件，以及二进制里的字符串（类型名、属性名、着色器函数名、日志文本）。
>
> **局限**：没有反汇编，也没有运行时注入，所以拿到的是**结构和参数名**，拿不到参数的**数值**。数值仍以 Lyrimuse 对着录屏拟合的那一套为准（见 `00-baseline.md` §2）。
>
> 复现命令见文末。

## 结论

1. **歌词文字用 Core Animation 图层树渲染，不是 Metal。**
   - Apple 自己有一个 Swift 模块叫 `LyricsX`（与开源的 LyricsX 无关）。
   - 图层分 Line、Word、Syllable、Glyph 四级，进度渐变是一个单独的 `LineProgressGradientLayer`，排版用 TextKit。
   - 景深模糊和亮度调整用的是渲染服务的私有滤镜：`filters.gaussianBlur.inputRadius` 和 `filters.colorBrightness.inputAmount`。Lyrimuse 现在的歌词窗口用的是同一个模糊滤镜键路径。
2. **动态背景用 Metal 渲染（MTKView）。**
   - 3 份封面模型各带一个变换矩阵和一个转速，叠加 mesh warp、饱和度和黑白两层遮罩，再做两遍可分离高斯模糊。
   - 换封面时，过渡在**着色器里**完成（`textureTransitionMix`），不是视图层面的交叉淡入。
3. **对"歌词窗口改 Metal"的含义**：说"Metal 是原生做法"，只对**背景**成立。要贴近原生架构，应该是"Metal 画背景 + Core Animation 画文字"。如果文字也上 Metal，换来的是更大的控制力，比如和悬浮窗共用一套渲染、逐字形的着色器辉光、整屏后处理，但架构上已经偏离了 Apple 原生。两种路线的取舍见 `README.md`。

---

## 证据 1：歌词模块 `LyricsX`

**模块信息**

- 资源包 `Contents/Resources/LyricsX_LyricsX.bundle`，Bundle ID 为 `lyricsx.LyricsX.resources`，用 Xcode 27 构建，最低系统 27.3。包里只有本地化字符串。
- 二进制里残留的源文件名：

```
LyricsX/Glyph.swift            LyricsX/Line.swift              LyricsX/Syllable.swift
LyricsX/LyricsTextLayer.swift  LyricsX/TextKitLabel.swift      LyricsX/Utils.swift
LyricsX/SyncedLyricsLineLayer.swift
LyricsX/SyncedLyricsLineLayer+Text.swift
LyricsX/SyncedLyricsLineLayer+Instrumental.swift
LyricsX/SBS_SyncedLyricsLineLayer+Text.swift
LyricsX/SyncedLyricsLineView_AppKit.swift
LyricsX/resource_bundle_accessor.swift
```

**类型层级**（从 Swift 修饰名还原）

```
Music.LyricsXViewController
└─ LyricsX.SyncedLyricsViewController（内含 FlippedView）
   └─ LyricsX.SyncedLyricsLineView（AppKit）
      └─ LyricsX.SyncedLyricsLineLayer
         ├─ TextContainer        → TextContainerLayer
         ├─ Line                 → LineLayer
         ├─ Word                 → WordLayer
         ├─ Syllable             → SyllableContainerLayer / SyllableLayer
         ├─ Glyph                → GlyphLayer
         └─ SBS_TextContentLayer → TextLayer
LyricsX.LineProgressGradientLayer（内含 NoAnimationGradientLayer）
LyricsX.LayerPropertyAnimator / SpringAnimationParameters / SpringTimingParameters / NoAnimationLayer
LyricsX.TextKitLabel
LyricsX.SyncedLyricsManager / SyncedLyricsVisualExperienceManager（内含 StaticTimingProvider）
LyricsX.LyricsOptionsManager
```

- `SBS_` 推测是 "syllable-by-syllable"，即逐音节那条渲染路径。未证实。
- 二进制里有 `CADisplayLink` 和 `setPreferredFrameRateRange:`。再结合 `LayerPropertyAnimator`、`NoAnimationLayer`，推测 Apple 是**用 display link 逐帧驱动图层属性**，而不是像 Lyrimuse 那样一次装好 CA 关键帧动画。未证实。

**日志文本透露的行为**

| 日志 | 透露的行为 |
|---|---|
| `jump: animating instead` | 跳转时用动画过渡，而不是硬切 |
| `line is not completely visible on screen, animating to it instead.` | 目标行不完全可见时，用动画滚过去 |
| `Timing provider update: difference is smaller than half a second, ignoring.` | 播放时间源的修正小于 0.5s 时忽略 |
| `Timing provider update: less than 1 second since last tap, ignoring.` | 点击后 1s 内不采纳时间源更新 |
| `No new timing provider for 1 second, resetting to old one` | 1s 没有新时间源时，回退到旧的 |
| `handleTap: after one second, current time points to a significantly different line … Forcing an update.` | 点击 1s 后，若当前时间已指向明显不同的一行，强制更新 |
| `animateInstrumentalStart` / `animateInstrumentalEnd` | 间奏开始和结束各有一段专门的滚动动画 |

## 证据 2：歌词样式参数表

`LyricsOptionsManager` 一带的属性名，基本就是 Apple 歌词视图的完整参数结构。数值在代码里，取不到。下面按用途分组：

| 类别 | 属性名 |
|---|---|
| 数据和开关 | `synced` / `static`、`spatial`、`backgroundVocals`、`lineID`、`translationLanguageCode`、`transliterationLanguageCode`、`translationEnabled`、`transliterationEnabled`、`prefersTransliteration`、`singAutoTransliterationDisabled`、`renderingMode`、`displayScale`、`debugMode` |
| 版面 | `firstLineStartingPosition`、`selectedLinePosition`、`staticTopContentInset`、`staticBottomContentInset`、`paragraphSpacing`、`lineSpacing`、`fontLeading`、`lineTextAlignment`、`songwritersTextAlignment`、`maxSelectedLines`、`vocalGroupWidthCoefficient` |
| 背景人声 | `backgroundVocalsFont`、`backgroundVocalsTopSpacing`、`backgroundVocalsDeselectedTransform`、`selectedBackgroundVocalsTextColor`、`selectedUpcomingBackgroundVocalsTextColor`、`lineProgressionBackgroundVocalsGradientColor` |
| 译文和音译 | `translationSmallFont`、`translationLargeFont`、`translationFontBackgroundVocals`、`translationSpacing`、`translationBottomPadding`、`translationTextColor`、`transliterationFont`、`transliterationFontBackgroundVocals`、`transliterationLineHeightAdjustment`、`transliterationMinWordSpacing`、`showTranslationTransliterationSpringParameters`、`hideTranslationTransliterationSpringParameters` |
| 颜色 | `selectedTextColor`、`selectedUpcomingTextColor`、`deselectedTextColor`、`deselectedScrollTextColor`、`lineProgressionGradientColor` |
| 逐字进度 | `lineProgressionGradientFeather`、`animationHeadstart`、`lineFinishProgressAnimationDuration`、`lineTapProgressFreezeDuration`、`maxEndTimeOffset`、`lineDelay` |
| 抬升、强调、辉光 | `syllableLift`、`emphasizingScaleRange`、`glowColor`、`glowRadius`、`glowRange`，以及辉光淡出用的 `deglowAnimator` |
| 换行和滚动 | `lineChangeSpringTimingParametersValues`、`deselectedTransform`、`lineBlurEnabled`、`hidePreviousLines`、`focusStyle`、`snapScrollToLines`、`autoSnapAfterScroll`、`showsVerticalScrollIndicator` |
| 交互 | `touchDownTransform`、`highlightLabelAlpha`、`highlightViewBackgroundColor`、`highlightViewCornerRadius`、`highlightViewMargin` |
| 间奏 | `instrumentalBreakCountdownDotCount`、`instrumentalBreakViewHeight`、`instrumentalBreakDotLength`、`instrumentalBreakDotMargin` |
| 署名 | `writtenByFont`、`songwritersNamesFont`、`automaticallyCreatedDisclaimerFont` |

**对新管线的启发**

- 新渲染器的参数模型可以直接按这张表来建，名字一一对应，便于以后对照调参。
- 几个值得注意的点：
  - `maxSelectedLines` 说明可以同时有多行处于"选中"状态，对应重叠演唱。
  - `vocalGroupWidthCoefficient` 用于对唱分组的宽度。
  - `animationHeadstart` 表示填色可以略早于音节起点开始。
  - `deselectedTransform` 表示非当前行带一个变换，大概率是缩小。
  - `lineProgressionGradientFeather` 是进度渐变的羽化宽度。
  - 译文和音译的显示、隐藏各有自己的弹簧参数。

## 证据 3：动态背景走 Metal

**链接库**：Music 链接了 `Metal`、`MetalKit`、`MetalPerformanceShaders`、`CoreImage`、`QuartzCore`、`SwiftUI`，以及私有的 `MusicUI`、`MediaCoreUI`。

**着色器库** `Contents/Resources/default.metallib` 里与背景相关的函数：

- `rotation_vertex`、`rotation_fragment`、`rotation_fragmentNoDestinationTexture`
- `blur_vertex`、`gaussianHorizontalBlur`、`gaussianVerticalBlur`

**二进制里对应的管线对象**：`rotatingArtworkPipelineState`、`horizontalBlurPipelineState`、`verticalBlurPipelineState`、`intermediateBlurredTexture`，加载日志 `ImmersionPipelineDidLoad`、`HorizontalPipelineDidLoad`、`VerticalPipelineDidLoad`，以及 `MTKView`、`MTKTextureLoader`、`OffscreenBackdropEncoder`。

**uniform 结构**（从 ObjC 类型编码还原）：

```c
struct Uniforms {
  float4x4 viewMatrix;
  float    time;
  float    textureTransitionMix;   // 新旧封面在着色器里过渡
  float    meshWarpTimeScale;      // 随时间变化的网格扭曲
  float    saturation;
  float    whiteScrimAlpha;        // 混白
  float    blackScrimAlpha;        // 压黑
  float    factorForDarkMode;
  float    factorForLightMode;
  float    floor;
  float    ceiling;                // 输出夹紧或色阶
  float    padding[3];
  struct Model { float4x4 mtx; float timeScale; } models[3];   // 3 份封面，各自的变换和转速
};
```

**和 Lyrimuse 拟合模型的对应关系**：Lyrimuse `AMBackdrop.swift` 注释里写的 AM 做法是"3 份副本各自慢转，第三份公转，提饱和，叠好后大半径高斯模糊，混 10% 白，最后过色表"。这和上面的结构逐项吻合：`models[3]`、`saturation`、`whiteScrimAlpha`，以及先旋转合成、再两遍模糊的顺序。

**新发现的两项**：

- `meshWarpTimeScale`：Apple 的背景有随时间变化的网格扭曲，Lyrimuse 现在只有整体旋转，没有扭曲。
- `textureTransitionMix`：Apple 换封面是在同一个渲染循环里按混合系数过渡，Lyrimuse 是重建整棵视图后做 0.5s 透明度交叉淡入。

**存疑的两项**：

- 同一个 metallib 里还有 `posTextureCLUTFragmentFunc` 等 CLUT 函数，以及 `CLUTManager` / `CLUTLayer` / `MetalRenderer::DrawQuadWithCLUT`。这些和背景末端的"色表"是否同一条管线，不能确定。同库里还有大量可视化器预设名（Dreamscape、Contrail、QuantumRipple 等），CLUT 也可能属于可视化器。
- `MPSImageGaussianBlur` 也被引用，用在哪里不确定。

## 与 Lyrimuse 现有实现的对照

| 方面 | Apple Music（本机取证） | Lyrimuse 歌词窗口 |
|---|---|---|
| 文字渲染 | CA 图层树，分 Line、Word、Syllable、Glyph 四级；TextKit 排版 | CA 图层树：每个 token 一个 element；只有长音词拆到字形；Core Text 栅格化 |
| 逐字进度 | 单独的 `LineProgressGradientLayer`，带羽化参数 | 每个 token 一条 `CAGradientLayer`，过渡带 0.08 倍词宽 |
| 驱动方式 | 有 `CADisplayLink` 和 `LayerPropertyAnimator`，推测逐帧驱动 | 事件驱动，一次装好 CA 关键帧和弹簧，交给渲染服务 |
| 景深 | `filters.gaussianBlur.inputRadius`，加 `colorBrightness` | 同一个 `filters.gaussianBlur.inputRadius`，加透明度 |
| 背景 | Metal：3 模型旋转、mesh warp、饱和度、白黑遮罩、两遍分离高斯；换封面在着色器内过渡 | Core Image 预烘焙每份副本的模糊，再交给 CA 旋转（先模糊后叠）；换歌 0.5s 视图交叉淡入 |

## 复现命令

```sh
M=/System/Applications/Music.app/Contents
otool -L $M/MacOS/Music | grep -iE 'metal|quartzcore|coreimage|swiftui|musicui'
strings -a $M/Resources/default.metallib | grep -E 'rotation_|gaussian|CLUT|textureTransitionMix'
strings -a $M/MacOS/Music | grep -oE 'LyricsX/[A-Za-z0-9_+]+\.swift' | sort -u
strings -a $M/MacOS/Music | grep -E '_TtC+7LyricsX' | sort -u
strings -a $M/MacOS/Music | grep -E 'Uniforms="viewMatrix"'
strings -a $M/MacOS/Music | grep -nE '^(emphasizingScaleRange|syllableLift|glowRange|lineChangeSpringTimingParametersValues)$'
```
