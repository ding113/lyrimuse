# WillSuo-Github/KaraokeText 研究笔记

> 依据：浅克隆静态阅读，没有构建、运行 Demo 或预览。
> 标注：**[码]** = 已在源码中逐行核实；**[推]** = 根据代码结构、API 语义或数学推导得出，未实测；**[未]** = 无法确定。
> 行号均指下文 SHA；permalink 前缀 `https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/`。

---

## 1. 基本信息

| 项 | 内容 |
|---|---|
| URL | https://github.com/WillSuo-Github/KaraokeText |
| SHA | `08697a112d314aa360f9b2ebed3622181ab58ad8` |
| 最近提交 | 2026-08-17 17:40 +0800，"KaraokeText 1.0.0 — Apple Music-style karaoke text for SwiftUI"（浅克隆只看到这一个提交） |
| 许可证 | MIT，Copyright 2026 WillSuo |
| 技术栈 | 纯 SwiftUI 的 SwiftPM 库：`TextRenderer` 协议加 `GraphicsContext` |
| 规模 | 库只有 3 个文件 315 行：`KaraokeRenderer.swift` 146、`KaraokeConfiguration.swift` 99、`View+Karaoke.swift` 70。Demo 2 个文件 130 行。README 有中英两版，另有演示视频 |
| 定位 | 一个视图修饰器：`Text(...).karaoke(time:start:end:configuration:)`，或自循环的 `.karaokeLoop(start:end:loop:)`。给单个 `Text` 加逐字形扫光、辉光和弹跳 |
| 平台 | iOS 18、macOS 15、tvOS 18、watchOS 11、visionOS 2（`Package.swift:5-11`）。Lyrimuse 现在是 `.macOS(.v14)`，直接依赖要把最低系统抬到 15 |

**许可证对 GPL-3.0 移植的含义**：MIT 与 GPL-3.0 兼容。保留版权声明和许可文本，就可以把代码或公式并入 Lyrimuse；只借公式自己重写则没有任何约束。

---

## 2. 渲染管线

### 2.1 架构 [码]

- `KaraokeRenderer: TextRenderer`（`Sources/KaraokeText/KaraokeRenderer.swift:13`）。SwiftUI 先照常排版 `Text`，再把排好的 `Text.Layout` 交给 `draw(layout:in:)`。渲染器逐个字形重画，不改动布局。
- 入口（`Sources/KaraokeText/View+Karaoke.swift:15-36`）：
  - `.karaoke(...)` 直接返回 `textRenderer(KaraokeRenderer(...))`；
  - `.karaokeLoop(...)` 外面再包一层 `KaraokeLoopModifier`。

### 2.2 帧循环与时钟 [码]

- 库本身没有时钟。`.karaoke(time:)` 的时间由调用方传入，README 建议放在 `TimelineView` 里。
- `.karaokeLoop` 内部用 `TimelineView(.animation)`，`t = (now − epoch) mod loop`（`View+Karaoke.swift:39-53`）。
- 每帧整段重画，没有任何缓存。效果完全是 `t` 的无状态闭式函数：同一个 `t` 永远得到同一帧。

### 2.3 字形几何、排版与分词 [码 / 推]

- **遍历**：`for line in layout { for run in line { for slice in run { … } } }`，层级是 `Text.Layout` → `Line` → `Run` → `RunSlice`（`KaraokeRenderer.swift:39-48`）。[推] 按 SwiftUI API 语义，遍历一个 `Run` 时，每个元素是只含一个字形的 `RunSlice`，所以这里是逐字形的。
- **几何**：`slice.typographicBounds.rect` 给出字形的排版框。[推] 按 API 语义：x 是字形原点，宽是前进宽度（advance），纵向从"基线 − ascent"到"基线 + descent"。它不是墨迹框。
- **绘制**：`context.draw(slice)` 按原样式画出这一个字形。
- **展开宽度轴**：按阅读顺序累加每个字形的宽度，记为 `cumX`，`totalW` 是总宽。扫光在这条轴上前进，所以**跨折行也是连续的**（`:30-50`）。
- **CJK**：完全交给系统排版，每个汉字是一个字形，没有分词。时间按**宽度**均摊（见 2.4.1），既不按字数，也不按音节。
- [推] 连字（如 fi）是一个字形，不能拆开扫。双向文本没有处理：展开轴默认从左到右，RTL 文本的扫光方向可能是反的。

### 2.4 逐效果实现

#### 2.4.1 逐字形填色（扫光）[码]（`KaraokeRenderer.swift:52-57,101-143`）

- 软边宽度 `feather = config.feather ?? min(totalW × 0.6, 34)`，单位是点，不是词宽比例。
- 进度 `fill = clamp((t − start) / (end − start))`。对整段 `Text` 是**线性**的。
- 亮区右缘 `edge = −feather + fill × (totalW + feather)`：在展开轴上从 −feather 走到 totalW。起点设成 −feather，是为了让第一个字形也有完整的过渡。
- 每个字形画两层：
  1. **暗层**：`drawLayer { draw(slice); blendMode = .sourceIn; fill(maskRect, dimColor) }`，把字形重新着色成暗色；
  2. **亮层**：同样的方法着色成 litColor。当 `localEdge = edge − cumX` 小于 `w + 2` 时，再用 `.destinationIn` 叠一条水平线性渐变做遮罩，色标为 `[白@0, 白@solidFrac, 透明@fadeFrac, 透明@1]`，其中 `solidFrac = (localEdge + 2)/w`，`fadeFrac = (localEdge + 2 + feather)/w`。效果是：亮区右缘之后，有一段宽 feather 的线性软边。
- 亮区右缘还没到这个字形时（`localEdge + feather ≤ 0`），整层跳过。
- `maskRect` 是排版框向外扩 2pt。
- 默认颜色：暗色 `white α0.45`，亮色 `white`。
- 暗层和亮层是叠画的，不是互补裁剪。亮色是不透明白色，压在 α0.45 的白色上，不会出现边缘透色。

#### 2.4.2 字符抬升（弹跳）[码]（`:61-63,76-99`）

- **起唱时刻**：`charSung = start + centerFrac × (end − start)`，其中 `centerFrac = (cumX + w/2) / totalW`，即字形中心在展开轴上的位置换算成时刻。[推] 它介于"软边前沿到达字形中心"和"实心亮区到达中心"之间，不是两者中的任何一个。
- **上升**：`rise = smoothstep(charSung − 0.05, charSung + bounceRise, t)`，`bounceRise = 0.30s`。
- **保持与下落**：保持 `bounceHold = 0.5s`；设成 nil 时，所有字形一起等到 `end`。之后
  `lift = rise × e^(−settleDamping·dt) × cos(settleFrequency·dt)`，默认 settleDamping 4.5、settleFrequency 6.5 rad/s。
- **变换**：位移 `−bounceHeight × lift`，`bounceHeight = 1.4pt`（**绝对点数**）；缩放 `1 + bounceScale × lift`，`bounceScale = 0.012`。缩放锚点是 `(r.midX, r.maxY)`。注释说是"基线中心"，[推] 但按 API 语义其实是排版框底边，也就是基线加 descent。
- **等效弹簧** [推，按公式算]：ω_n = √(4.5² + 6.5²) ≈ 7.91 rad/s，ζ = 4.5 / 7.91 ≈ 0.57。第一次下冲在 dt = π/6.5 ≈ 0.48s，幅度 e^(−2.17) ≈ 11%。
  - 注意：这不是"从静止释放"的弹簧解（少了 `(a/ω)·sin` 项）。下落开始的瞬间，速度从 0 突变成 −4.5·h/s。

#### 2.4.3 辉光 [码]（`:67-72,114-120`）

- **起亮**：`attack = smoothstep(charSung − 0.05, charSung + glowAttack, t)`，`glowAttack = 0.35s`。
- **熄灭**：`releaseAt = end + index × releaseStagger`，`releaseStagger = 0.09s`，即整行唱完后从左到右每个字形晚 90ms。之后 `release = exp(−(t − releaseAt) / glowRelease)`，`glowRelease = 0.35s`。
- **强度**：`glow = attack × release × glowStrength`，`glowStrength` 默认 1.0；只有 `glow > 0.02` 才画。
- **画法**：亮层加两个阴影滤镜：
  - 内层 `shadow(glowColor × 0.62·glow, radius 4)`；
  - 外层 `shadow(glowColor × 0.30·glow, radius 4 × 2.6 = 10.4)`。

  这两个滤镜作用在已经被软边遮罩过的亮层上，所以辉光跟着扫光前沿走。
- **作用范围**：**每个唱过的字形都会发光**，与音长无关。
- **防裁切**：`displayPadding` 四周留 `glowRadius × 2.6 × 2 + 6`（默认 26.8pt），顶部再多留 `bounceHeight × 1.3`（`:21-25`）。

#### 2.4.4 其余效果 [码]

| 效果 | 状态 |
|---|---|
| 长音强调 | 没有专门逻辑，没有时长阈值；所有字形用同一套包络 |
| 换行滚动、景深、背景、间奏点 | 不适用：这只是单个 `Text` 的修饰器 |
| 对唱、背景人声、译文、罗马音 | 不适用 |
| 对齐 | 沿用 `Text` 自己的对齐和折行；扫光沿展开轴跨行连续 |
| 交互 | 无 |

#### 2.4.5 性能

- [码] 每个字形每帧有 2 个 `drawLayer`（离屏透明层），亮层再加最多 2 个阴影滤镜。没有缓存。
- [推] 只适合用在活动行、几十个字形以内。几百个字形同时运行时，录制绘制命令的 CPU 开销和离屏层数都会很可观。

### 2.5 Demo 中的四套配置 [码]（`Demo/KaraokeTextDemo/DemoScreen.swift:25-72`）

| 配置 | 参数 |
|---|---|
| 默认 | `KaraokeConfiguration.standard` |
| CJK、自定义颜色 | dim α0.22，lit mint，glow green，glowStrength 1.3，bounceHeight 3 |
| 慢扫、宽软边、不弹 | feather 90，glowRadius 6，bounceHeight 0 |
| 大弹跳、波浪下落 | bounceHeight 8，bounceScale 0.05，bounceHold 0.3，settleDamping 3.2，settleFrequency 9 |

---

## 3. 歌词解析与处理

**不适用**。库只接收 `time`、`start`、`end` 三个数，没有歌词来源、格式、缓存或匹配。

唯一的时间模型是"整段 `Text` 的起止时刻"，没有逐词、逐音节的时间表。要做逐词时间，有两条路：

- 每个词一个 `Text`：会失去跨词连续的软边；
- 改渲染器：把线性的 `fill` 换成一张"时间 → 展开轴位置"的分段映射表。

---

## 4. 与 Apple Music 原生的接近程度

**证据**

- README 和配置注释都说默认值 "reproduce the feel of Apple Music's karaoke lyrics"。
- 仓库里没有测量数据或录屏对照。

**与基准对照**（基准即 `00-baseline.md` §2）

| 项 | AM 基准 | KaraokeText 默认值 | 异同 |
|---|---|---|---|
| 填色粒度 | 每个 token（词或音节）一条软边渐变，每侧 8% 词宽 | 逐字形，展开轴上一条连续软边，宽 `min(0.6·总宽, 34pt)` | 粒度更细；软边按点数计，较宽 |
| 填色时间 | 按 token 自身的起止时间 | 整段线性，按宽度均摊 | 没有逐词时间 |
| 未唱色 | 正文 × α0.62 | white α0.45 | 更暗 |
| 抬升幅度 | `round(fs × 0.06)`，比如 40pt 字号约 2.4pt | 1.4pt，固定点数（40pt 字号时约 0.035em） | 更小，且不随字号变 |
| 抬升曲线 | 阻尼弹簧 ω=3.65、ζ=0.9，约 1.4s 到顶 | smoothstep 0.3s 到顶 | 快得多 |
| 抬升保持 | 唱过的行停在浮起位置 | 保持 0.5s 后自己落下，带 11% 下冲 | 相反 |
| 抬升时的缩放 | 只有长音词放大 | 每个字形 +1.2% | 不同 |
| 辉光 | 只给长音词（非 CJK、≥1s、2–7 字母）；`0.55 × smoothstep`，80% 处最亮 | 每个字形都发光；0.35s 起亮；唱完后 τ=0.35s 指数衰减，每字形错开 90ms | 范围和时序都不同 |
| 逐字形错开 | 仅长音词：步长 `词长 × min(12.5%, 50%/(n−1))` | 所有效果都按字形中心的"扫过时刻"自然错开 | 机制相近，对象不同 |

**评分：2 / 5**

技术路径对：拿到逐字形几何，用连续软边扫光，按每个字形的扫过时刻错开。但默认参数的观感更像一般卡拉 OK 的"弹一下"，不像 AM 的克制：

- 每个字都发光；
- 抬升又快又小，还会自己落回；
- 没有逐词时间。

拿 Lyrimuse 拟合的 AM 参数替换这些默认值后，算法框架本身能承载 AM 效果。

---

## 5. 与 Lyrimuse 现有管线的对比

| 项 | KaraokeText | Lyrimuse 窗口现状（基线 §2） |
|---|---|---|
| 字形几何 | SwiftUI `Text.Layout` 的 `RunSlice.typographicBounds`，需要 macOS 15 | CoreText：同一条 `CTLine`、同一条基线，用 `CTRunDraw` 逐个字形画到各自的剪影位图里（只用于长音词） |
| 填色粒度 | 逐字形，展开轴上一条连续软边 | 每个 token 一个 `CAGradientLayer`，每侧 8% |
| 驱动 | 每帧重算闭式函数，在 CPU 上录制绘制命令 | 状态变化时一次装好 CA 动画，之后主线程不参与 |
| 抬升 | 所有字形都弹，smoothstep 加阻尼余弦，会落回 | 每个 token 一条弹簧，保持抬起；减弱动态效果、背景人声等情况不抬 |
| 辉光 | 所有字形双层运行时阴影 | 仅长音词：建表时用 vImage 预模糊剪影做 mask，opacity 关键帧推到 0.55 |
| 释放 | 唱完后辉光按字形错开 90ms，指数衰减 | 长音曲线在词尾归零 |
| 多行 | 展开轴跨折行连续 | 按 token 逐个元素 |
| 时间模型 | 只有整段起止 | 逐 token 起止，加 `LyricTimelineNormalizer` |
| 系统要求 | macOS 15+ | macOS 14+ |

---

## 6. 可移植性

| 内容 | 价值 | 工作量 | 备注 |
|---|---|---|---|
| **展开宽度轴**加"按字形中心算扫过时刻" | 高：Metal 渲染器里，每个字形实例带上 `cumX`、宽度和 `charSung`，片元着色器里算 `smoothstep(edge, edge + feather, x_unrolled)` 就得到跨折行连续的软边 | 1 人日 | 要把线性的 `fill` 换成"逐 token 时间 → 展开轴位置"的分段映射，才能吃进逐字时间 |
| **闭式包络**：smoothstep 起亮，指数衰减加逐字形错开，smoothstep 上升 + 保持 + 阻尼余弦落回 | 高：全是 `t` 的无状态函数，可以直接搬到 GPU，每帧只更新一个 uniform `t` | 0.5 人日 | 常数要换成 Lyrimuse 的 AM 拟合值：抬升用 ω=3.65、ζ=0.9 的弹簧解析式，幅度 0.06em，唱完保持；辉光只给长音词 |
| **双层辉光**（r 和 2.6r，α 0.62 和 0.30） | 中：两次采样就能近似辉光 | Metal 里用预模糊的字形 SDF 或 alpha mip 两次采样，约 1 人日 | 可以替代现在的"vImage 预模糊剪影" |
| `displayPadding` 的留白公式 | 低 | — | 提醒：辉光和抬升都需要在字形外留出绘制余量 |
| 直接依赖这个库 | 低 | — | 需要 macOS 15；只适合 SwiftUI 里的小展示面，比如悬浮窗的单行。要注意每帧 CPU 重绘的开销 |

**许可证**：MIT，搬代码保留声明即可；只用公式不受约束。

---

## 7. 关键代码索引

| 位置 | 内容 | permalink |
|---|---|---|
| `Sources/KaraokeText/KaraokeRenderer.swift:3-9` | `kClamp01`、`kSmoothstep` | https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/KaraokeRenderer.swift#L3 |
| `Sources/KaraokeText/KaraokeRenderer.swift:13-25` | `TextRenderer` 实现，`displayPadding` | https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/KaraokeRenderer.swift#L13 |
| `Sources/KaraokeText/KaraokeRenderer.swift:27-50` | 遍历 `Text.Layout`，累加展开宽度轴 | https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/KaraokeRenderer.swift#L27 |
| `Sources/KaraokeText/KaraokeRenderer.swift:52-57` | feather、fill、edge | https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/KaraokeRenderer.swift#L52 |
| `Sources/KaraokeText/KaraokeRenderer.swift:61-72` | `charSung`；辉光起亮与错开衰减 | https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/KaraokeRenderer.swift#L61 |
| `Sources/KaraokeText/KaraokeRenderer.swift:76-99` | 弹跳：上升、保持、阻尼余弦；位移与缩放 | https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/KaraokeRenderer.swift#L76 |
| `Sources/KaraokeText/KaraokeRenderer.swift:101-108` | 暗层（`.sourceIn` 着色） | https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/KaraokeRenderer.swift#L101 |
| `Sources/KaraokeText/KaraokeRenderer.swift:111-120` | 局部亮区边缘；双层阴影辉光 | https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/KaraokeRenderer.swift#L111 |
| `Sources/KaraokeText/KaraokeRenderer.swift:121-143` | 亮层与软边遮罩（`.destinationIn` 渐变） | https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/KaraokeRenderer.swift#L121 |
| `Sources/KaraokeText/KaraokeConfiguration.swift:63-79` | 全部默认常量 | https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/KaraokeConfiguration.swift#L63 |
| `Sources/KaraokeText/View+Karaoke.swift:15-36` | `.karaoke` / `.karaokeLoop` 入口 | https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/View+Karaoke.swift#L15 |
| `Sources/KaraokeText/View+Karaoke.swift:39-53` | `TimelineView(.animation)` 帧驱动 | https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Sources/KaraokeText/View+Karaoke.swift#L39 |
| `Package.swift:5-11` | 平台要求 | https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Package.swift#L5 |
| `Demo/KaraokeTextDemo/DemoScreen.swift:25-72` | 四套演示配置 | https://github.com/WillSuo-Github/KaraokeText/blob/08697a112d314aa360f9b2ebed3622181ab58ad8/Demo/KaraokeTextDemo/DemoScreen.swift#L25 |

---

## 8. 未能确定

- 遍历 `Text.Layout.Run` 是否总是一个元素对应一个字形；对复杂文字（组合附标、连字）的表现 [推]。
- `typographicBounds.rect` 的 `maxY` 是否就是基线加 descent，这关系到缩放锚点 [推]。
- macOS 上 `GraphicsContext` 阴影滤镜和 `drawLayer` 的实际 GPU / CPU 开销与帧率 [未]。
- 作者所说"Apple Music feel"的依据：仓库里没有对照数据 [未]。
