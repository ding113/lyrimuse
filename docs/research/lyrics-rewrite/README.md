# 歌词重写调研报告：悬浮歌词、歌词窗口、歌词聚合

> **用途**：决定这次重写往哪个方向走。§8 是需要你拍板的决策清单。
>
> **依据**：
> - 15 个参考仓库的源码，快照 SHA 见附录 A；
> - 本机 Music.app 的只读取证，见 `01-apple-music-native.md`；
> - Lyrimuse 现有代码，见 `00-baseline.md`。
>
> 参考项目全部只做静态阅读，没有运行。报告里写进结论的关键常量都抽查过源码。
>
> **文件导航**：
> - `00-baseline.md`：Lyrimuse 现有管线，包括四种效果、格式转换和选源；
> - `01-apple-music-native.md`：Apple Music 原生渲染的本机取证；
> - `repos/<owner>__<repo>.md`：每个仓库一份笔记。统一 7 节结构，标注 [码] 已核实、[推] 推断、[未] 无法确定，附带固定 SHA 的永久链接。

---

## 0. 结论先行

### 0.1 Apple Music 原生不是"全 Metal"

本机 Music.app（1.7.3，macOS 27.3）里能看到：

- **歌词文字用 Core Animation 图层树画。**
  - Apple 自己的 `LyricsX` 模块分 Line、Word、Syllable、Glyph 四级图层，用 TextKit 排版。
  - 景深用渲染服务的私有高斯模糊滤镜。
  - 用 `CADisplayLink` 驱动。
- **动态背景用 Metal 画。**
  - MTKView 上画 3 个封面模型，各自带转速，叠加 mesh warp、饱和度和黑白两层遮罩，再做两遍可分离高斯模糊。
  - 换封面在着色器里过渡（`textureTransitionMix`）。
- **二进制里有 Apple 歌词视图的完整样式参数表**，共 70 多个属性名，例如 `syllableLift`、`emphasizingScaleRange`、`glowRadius`、`lineProgressionGradientFeather`、`lineChangeSpringTimingParametersValues`、`animationHeadstart`、`vocalGroupWidthCoefficient`。数值编译在代码里，看不到。

所以"歌词窗口改 Metal"不等于"照搬原生架构"。它真正换来的是**原生做不到的控制力**：

- 窗口和悬浮窗共用一个渲染器；
- 用着色器做逐字形辉光；
- 背景完全按 AM 的顺序，先合成、后模糊；
- 每一帧都是播放时间的纯函数，可以逐帧对照 AM 录屏调参。

这一点不影响走 Metal，但会影响你对"原生"二字的预期。见决策 D1。

### 0.2 谁最接近 Apple Music

**动效数值有两份互相独立、彼此吻合的来源**：

1. am-lyrics 注释里写明了 Apple Music 原生二进制中的地址（RVA），常量是**逆向**得来的；
2. Lyrimuse 对着录屏**拟合**出来的参数。

两者的误差都在 5% 以内：

| 弹簧 | am-lyrics（逆向） | Lyrimuse（拟合） |
|---|---|---|
| 词的抬升 | 质量 1、刚度 14、阻尼 7，即 ω≈3.74、ζ≈0.94 | ω=3.65、ζ=0.9 |
| 行的滚动 | 质量 1、刚度 100、阻尼 18，即 ω=10、ζ=0.9 | ω≈10.1、ζ=0.84 |

另外三个项目也独立给出了几乎相同的滚动弹簧：AMLL 慢档（ω=10、ζ≈0.83）、lyricx `spring(0.62, 0.86)`、YouLy+（ζ 0.73–0.85）。其余项目的参数基本是手调或目测的。

| 维度 | 最接近 AM | 次之 |
|---|---|---|
| 动效数值 | **am-lyrics**（4.5/5，逆向常量） | YouLy+、spicy-lyrics 的 Bloom 风格（4/5）、lyricx |
| 动效结构是否完整 | **AMLL**（4/5）：效果门类和编排与 Apple 参数表几乎一一对应 | YouLy+、am-lyrics |
| 背景 | **Lyricify-Backgrounds iOS 版**、**YouLy+ 的 iPad 背景**（4/5）：都是 1.4/0.7/0.7 三层、周期 120/70/90s、第三层公转、先叠后模糊、带网格形变，与 Music.app 取证的结构逐项吻合 | lyricx（先叠后模糊）、AMLL 的 Pixi 渲染器 |
| 歌词数据与解析 | **AMLL**：能读 Apple 的 TTML 方言，包括逐字译文和音译 | accompanist-core、Spicy-Player |
| 多源聚合 | **没有任何项目做"N 路逐字对齐、按特性合成"**。最接近的是 Spicy-Player 的 Blend：两路，借时间不借字，不合并译文和读音 | YouLy+ 的字幕重定时、better-lyrics 的否决与多数派 |

Lyrimuse 现有的歌词窗口在**数值**上已经和上面两份来源互相印证。它的差距主要在实现方式：

- 逐字填色是按 token 软边，而 AM 系的实现普遍是"整行一条扫线"；
- 非当前行没有缩小；
- 背景是先模糊、后叠加；
- 换歌是两棵视图交叉淡入；
- 由事件驱动，不是逐帧求值。

悬浮窗离 AM 最远。

### 0.3 推荐路线

1. **统一渲染核心，分两个表面。**
   - 歌词文档、时钟、排版、物理动画都是播放时间的纯函数，每帧求值，两个表面共用。
   - 窗口和悬浮窗只是同一个引擎的两套预设。
   - better-lyrics 是现成先例：同一个 WebGL2 渲染器同时服务侧栏、全屏、画中画浮窗和 MV 卡拉 OK 字幕。
2. **文字和背景都用 Metal 画**（D1 选 B）。
   - 文字：用 Core Text 取字形，生成 SDF 图集；扫光、抬升、强调和辉光、景深都在着色器里做（D2）。
   - 背景：按 Music.app 的 uniform 结构，加 Lyricify iOS 版的 pass 顺序复刻，换封面在着色器里过渡。
3. **悬浮窗去掉卡片，改用 GPU 弥散阴影**，可选背后毛玻璃光晕（D5）。悬浮窗默认居中，窗口默认居左。
4. **新聚合管线：不打分。** 按共识剔错，按特性择优，用 N 路对齐取长补短，产出 TTML。
   - 身份层复用现有的歌曲实体图和别名机制，参考项目里没有比它更强的。
   - 对齐骨架参考 Spicy-Player 的 Blend 和 YouLy+ 的字幕重定时，只借思路、净室重写。
   - 时间基准优先取当前播放器自家的源（D8），其余特性按你给的固定优先级择优。
   - 存储用 Apple 的 TTML 方言，加一层出处扩展（D12）。
5. **新参数靠测量得出。**
   - 先搭一套"AM 录屏对照"调参工具，按 Apple 的参数表逐项拟合。
   - am-lyrics 的逆向常量和 Lyrimuse 的旧拟合值只用来**验收**，不直接沿用。

---

## 1. Apple Music 原生基准

列出处：

- **结构**：本机取证（`01-apple-music-native.md`）；
- **拟合数值**：Lyrimuse 对录屏的拟合（`00-baseline.md` §2）；
- **逆向或推断数值**：am-lyrics 的逆向常量，以及 Lyricify、YouLy+ 的背景常量（它们看起来来自 iOS / iPadOS）。

新渲染器的参数模型，建议照第二列 Apple 的属性名来建。

| 维度 | Apple 的结构 / 属性名 | 拟合数值（Lyrimuse） | 逆向 / 其他佐证 |
|---|---|---|---|
| 文字结构 | Line → Word → Syllable → Glyph 四级图层，TextKit 排版 | — | — |
| 逐字进度 | `LineProgressGradientLayer`、`lineProgressionGradientFeather`、`animationHeadstart` | 按 token 渐变，软边每侧 8% 词宽 | AM 系实现普遍是整行扫线：AMLL 约 0.6em，am-lyrics 0.75em，YouLy+ 0.88em，spicy Bloom 0.882em |
| 抬升 | `syllableLift` | 弹簧 ω=3.65、ζ=0.9，0.06em，约 1.4s 到顶，**保持** | am-lyrics：k14、c7（ω 3.74、ζ 0.935） |
| CJK | 未知 | 按 token 抬升，不做强调 | am-lyrics 逆向的分流规则：汉字或假名 ≥2 字时**逐字弹簧上浮**，相邻字错开 ≤50ms；韩文不算 CJK，走长音强调 |
| 长音强调 | `emphasizingScaleRange`、`glowColor`、`glowRadius`、`glowRange`、`deglowAnimator` | ≥1s、2–7 个字母、仅拉丁词；放大 ≤7%；辉光峰值 0.55；逐字形错开 | am-lyrics / YouLy+ 的公式：n=5 时，1.5s 放大约 3.7%（与拟合一致），≥2s 约 7.4%（拟合偏小）；拟合的错开约是它的 1.8 倍 |
| 换行 | `lineChangeSpringTimingParametersValues`、`lineDelay` | 逐行弹簧 response 0.62、ζ 0.84；延迟每 3em 50ms，最多 400ms | am-lyrics：k100、c18（ω 10、ζ 0.9）；每行 50ms，最多 4 行 |
| 提前量 | `animationHeadstart` | 逐字歌词唱完即滚；间奏在下一句前 800ms 起滚 | 高亮普遍提前 100–150ms，滚动提前 350–750ms（YouLy+、am-lyrics、better-lyrics、lyra） |
| 非当前行 | `deselectedTransform`、`lineBlurEnabled`、`filters.gaussianBlur`、`filters.colorBrightness` | 不透明度：下方 .56/.54/.44/.34，上方 .36/.31/.26/.22；模糊半径 = 字号 × (0.023 或 0.036 + 0.019d) | 各家都缩小到 0.93–0.98，Lyrimuse 没有缩小 |
| 版面 | `firstLineStartingPosition`、`selectedLinePosition`、`lineTextAlignment`、`maxSelectedLines` | 锚点在 37% 高度 | better-lyrics 也是 0.37；am-lyrics 是 12%（存疑） |
| 对唱 / 背景人声 | `vocalGroupWidthCoefficient`、`backgroundVocalsFont`、`backgroundVocalsDeselectedTransform` | 对唱留白 min(15% 列宽, 4 × 字号) | 背景人声只在当前行展开（AMLL、YouLy+、am-lyrics） |
| 译文 / 音译 | 各有字号、间距，显示和隐藏各一组弹簧；`automaticallyCreatedDisclaimerFont` | — | AM 的 TTML 会给自动生成的译文和读音打 `automaticallyCreated` 标记 |
| 间奏 | `instrumentalBreakCountdownDotCount` 等 | 间奏 ≥6s 才显示 | 其他实现取 ≥4s 到 ≥7s 不等 |
| 时钟 | 时间修正 <0.5s 时忽略；点击后 1s 内不采纳；1s 没有新时间源就回退 | 锚点 + 速率外推；偏差超过 250ms 才重装 | — |
| 背景 | Metal：`models[3]`（变换 + `timeScale`）、`meshWarpTimeScale`、`saturation`、`white/blackScrimAlpha`、两遍高斯、`textureTransitionMix` | 128² 封面；1.4/0.7/0.7；周期 **240/140/180s**；饱和 2.4（宽窗口档）；混 10% 白；最后过色表 | Lyricify iOS 版、YouLy+ iPad 背景：1.4/0.7/0.7，周期 **120/70/90s**；YouLy+ 的饱和 2.9/2.4，也压红、蓝色相 |

**周期存疑**：两份独立实现给的都是 120/70/90s，正好是 Lyrimuse 记录值的一半。最可能的解释是 iOS / iPadOS 和 macOS 不一样，但也不能排除测量误差。要先对 macOS Music 录屏定案（D3）。

---

## 2. 15 个仓库总览

| 仓库 | 许可证 | 技术栈 | 歌词渲染 | 背景 | 格式 | 取词 / 选源 | AM 接近度 | 对我们的价值 |
|---|---|---|---|---|---|---|---|---|
| amll-dev/applemusic-like-lyrics | AGPL-3.0 | TS；DOM + CSS + Web Animations；WebGL / Pixi | 音节遮罩共用一条整行扫线；plus-lighter 亮暗交叉；弹簧；长音强调 | 网格渐变；Pixi 版 4 份副本先合成后模糊 | TTML（AMLL 和 Apple 方言）、LRC、eLRC、YRC、QRC、Lyricify；无 KRC | 本仓库没有；`api.amll.dev` 可按 ID 精确查 | 4 / 3 | 逻辑与渲染分离的骨架、效果编排、TTML 约定 |
| binimum/am-lyrics | MPL-2.0 | TS + Lit 的 Web Component | 弹簧闭式解，按当前位置和速度重新起步；按文字分流；同词共用亮边加提前填 | 无，组件透明 | TTML 等 | 串行瀑布，拿到逐字就停；ISRC 是主键 | **4.5** | **逆向常量**（只当验收值）、分流规则、重新起步的弹簧 |
| ibratabian17/YouLyPlus | Apache-2.0 | JS（MV3 扩展）；DOM + WAAPI；WebGL2 背景 | 每个视觉行一条扫光轨迹；先落位再逐行叠位移 | iPad 背景：1.4/0.7/0.7、120/70/90s、网格挤压 | TTML 等 | 并发请求，按丰富度打分；后端聚合 | 4 | 字幕重定时（词级 NW 对齐加分块平移）、版本词表、罗马音逐音节对齐 |
| Spikerko/spicy-lyrics | AGPL-3.0 | TS + React（Spicetify） | Bloom：整行 0.882em 软边；字母膨胀并推开邻字；抬升单调；定时错开滚动 | Kawarp（MIT）：128²、Kawase、噪声扭曲 | TTML | 自有 API，服务端选源，闭源 | 文字 4 / 背景 3 | Bloom 的几条规则、Kawarp 转 Metal、平滑时钟 |
| TheX24/Spicy-Player | AGPL-3.0 | Kotlin + Compose（Android） | spicy-lyrics 渲染器的移植；带类浏览器的换行器 | Kawarp 的 AGSL 版 | TTML | 时间质量分档 + 固定源序；**Blend 合成**；NativeNames | 文字 4 / 背景 3 | **Blend 的对齐思路**、NativeNames、杂项清理规则 |
| better-lyrics/better-lyrics | GPL-3.0 | TS（YTM 扩展）；渲染器在外部仓库 braccato（MIT，WebGL2 + WASM） | **同一渲染器服务多种 layout，包括画中画浮窗**；滚动用贝塞尔曲线，不是弹簧 | 静态模糊 | TTML、QRC、LRC | 静态优先级、选择状态机、参考文本否决、独立上游多数派 | 3 | 统一管线样板、否决与多数派规则（同许可，可直接移植） |
| RedSTARO/AMLL_Jetpack_Compose | AGPL-3.0 | Kotlin CMP | AMLL 0.5.2 的逐符号翻译 | 静态模糊 | 移植的 AMLL 解析器 | 无 | 3 | DOM 渲染器原生化的坑、双层阴影 |
| 6xingyv/accompanist-lyrics-ui（含 core） | Apache-2.0 | Kotlin CMP | 预排版进图集；每行一条遮罩；预模糊辉光 | 样例里是静态模糊 | TTML、Lyricify Syllable、eLRC、KRC、YRC | 无 | 3 | 准备与绘制分离、图集、均衡折行、弹簧链 |
| matthewprince/lyra | MIT | 纯 JS | 每帧求值；平滑时钟；级联回放 | 2 层预模糊纹理旋转 | TTML、LRC、Qobuzify | 无 | 3 | 每帧求值的架构、两条领先时钟、按本曲相对的长音阈值 |
| yzysiu777/lyricx | MPL-2.0 | Swift / SwiftUI（macOS） | 每词一个渐变遮罩；`spring(0.62, 0.86)` | 3 份副本先合成后模糊 | LRC、LRCX、QRC、KRC、YRC、TTML、Musixmatch | 9 个源打分；ISRC 原名还原 | 3 | 身份层（ISRC 原名还原、比较归一化） |
| WXRIW/Lyricify-Backgrounds | Apache-2.0 | C# + HLSL / D3D11 | — | **iOS 版**：3 层 + 网格形变 + 155 次采样高斯 + 调色链 | — | — | 4（背景） | **背景蓝本**，HLSL 到 MSL 近乎逐行可译 |
| OrdinarySF/LyricFever-Lite | MIT | Swift + 1 个 Metal `colorEffect` | 只有逐行 | 逆距离加权（IDW）调色板渐变 | 只有 LRC | 先到先得 | 2 | IDW 着色器、哈希抖色、Translation 框架兜底 |
| WillSuo-Github/KaraokeText | MIT | SwiftUI `TextRenderer`，需要 macOS 15 | 逐字形扫光、双层阴影辉光、弹跳 | — | — | — | 2 | 展开宽度轴、每字形扫过时刻、闭式包络 |
| aadishv/html-music | **无许可证** | TS / Pixi | 没有歌词代码 | AM **网页版**背景实验 | — | — | 2 | 只借思路；疑似含线上压缩代码，不要碰 |
| Moriafly/SaltPlayerSource | MIT，仅覆盖文档 | 闭源 | 未知 | 未知 | 文档声称支持逐字 | 内嵌 → 同名 .lrc → 网络 | — | 无 |

---

## 3. 渲染逐项对比

表中数值都来自各仓库源码，出处行号见 `repos/` 下的笔记。better-lyrics 的数值来自它的文档，因为渲染器不在本仓库。

### 3.1 逐字填色

| 实现 | 粒度 | 软边 | 词间空隙与首尾 | 颜色 |
|---|---|---|---|---|
| AM（取证） | 每行一个进度渐变层 | 有 `lineProgressionGradientFeather` 参数 | 有 `animationHeadstart` | 已唱、将唱、非当前行各一种颜色 |
| Lyrimuse 窗口 | 每个 token 一条渐变 | 每侧 8% 词宽 | 各词独立 | 未唱 α0.62 |
| Lyrimuse 悬浮窗 | 整行一条硬边 | 0 | 吸收空隙 | — |
| AMLL | 各音节的遮罩共用一条整行扫线 | 0.5 × 行盒高，约 0.6em | 词间停住；首词多走 1.5 倍软边，末词多走 0.5 倍 | 1 / 0.4，加 plus-lighter 亮暗交叉 |
| am-lyrics | 同一个词的音节和字形共用一条亮边 | 0.75em；长词最宽 1.2em；CJK 0.3em | 两词间缝 ≤180ms 时，下一个词提前 80–240ms 开填 | — |
| YouLy+ | 每个视觉行一条扫光轨迹，投影到各音节遮罩 | 0.88em | CJK 行末字多拖 500ms；只有词级时间时，按字宽把时长分给每个字 | — |
| spicy-lyrics（Bloom） | 整行一条 | 固定 0.882em | 词间停住；行末词唱完 500ms 后点亮本行剩余部分 | 静止 0.18，点亮 0.94 |
| accompanist | 每行一条遮罩 | 字母 "M" 的宽度 | — | 未唱 α0.2 |
| lyra | 每音节 | 音节宽的 18% | — | — |
| lyricx | 每词 | 单侧 12% 词宽 | — | — |
| better-lyrics（文档） | 每词 | 0.1 个词宽 | 从"起点 − 0.1 × 时长"开填，持续 1.6 × 时长 | — |
| KaraokeText | 逐字形，整段线性 | min(0.6 × 总宽, 34pt) | 不区分 | 未唱 α0.45 |

**判断**：AM 系实现在两点上高度一致：

- **整行一条扫线**；
- **固定的 em 级软边，约 0.6–0.9em**。

这和 Apple 的"每行一个进度渐变层加一个羽化参数"对得上。Lyrimuse 现在"按 token、软边随词宽"的做法是少数派，新渲染器应该改成：

- 每行一个扫线位置，作为 uniform 传给着色器；
- 片元着色器用 smoothstep 做软边；
- 补上词间停住、首尾补偿、提前填这几条规则。

### 3.2 字符抬升

| 实现 | 幅度 | 曲线与时长 | 唱完后 |
|---|---|---|---|
| AM（拟合） | 0.06em | 弹簧 ω=3.65、ζ=0.9，约 1.4s | **保持** |
| am-lyrics（逆向） | — | 弹簧 k14、c7、m1（ω 3.74、ζ 0.935） | 见笔记 |
| spicy-lyrics | 0.0588em | 解析弹簧 ω=5、ζ=0.93；后面的词不会比前面的浮得高 | 行唱完后回落 |
| YouLy+ | 0.05em | 近似弹簧，约 1300ms，0.33s 到一半 | 失活后回落 |
| AMLL | 0.05em | ease-out，时长 max(1s, 词长) | 行结束后沉回 |
| lyricx | 0.045em | easeOutCubic | 换行归零 |
| accompanist | 4px（不随密度缩放） | (1−p)²，700ms | — |
| lyra | 0.03–0.04em | 瞬态包络 | 不保持 |
| better-lyrics | 默认无 | 默认是逐字母波浪，−0.05em，0.9s | — |

**判断**：

- **幅度和曲线**已经基本有共识：约 0.05–0.06em，ω≈3.7、ζ≈0.93 的弹簧。
- **唱完后是保持还是落回**分歧最大：只有 Lyrimuse 的拟合是"保持"，其余都会落回。这一点必须用录屏定案。

### 3.3 长音强调与辉光

| 实现 | 触发 | 放大 | 辉光 | 错开与其他 |
|---|---|---|---|---|
| AM（拟合） | ≥1s、2–7 字母、仅拉丁 | min(7%, 2% + 1.1% × 秒) | 0.55 × smoothstep | 步长 = 词长 × min(12.5%, 50% / (n−1)) |
| am-lyrics（逆向分流） | 非 RTL、非 CJK（**韩文算这一类**）、≤7 字且 ≥1s；汉字或假名 ≥2 字走逐字上浮 | 公式同 YouLy+ | — | — |
| YouLy+ | 1–7 字、≥1s、非 CJK 和 RTL | 1 + 0.1·clamp(d−1)·包络 | 0.45 | 左右散开 ±0.05em |
| spicy-lyrics | 2–7 个字素、≥1s | 14% × (clamp(秒, 1, 2) − 1)，约为 AM 的两倍 | α0.5，模糊 0.17em + 1px | 字母间错开 min(0.4 × 时长 / n, 400ms)；两侧字母被推开，不重叠 |
| AMLL | ≥1s、2–7 字母；**CJK 单字 ≥1s 也算** | 2s 时 +6%，3s 时 +7.3%；行尾词 ×1.6 | 2s 时 0.15，3s 时 0.5 | 铺开在词长的 40% 内 |
| accompanist | ≥1s 且平均每字 >200ms；CJK 只做辉光 | 1 + 0.1·I | 模糊副本，≤10px，α≤0.4 | 起点铺开在前 20% |
| lyra | 词 ≥1s，且最长音节 ≥ max(650ms, 1.6 × 本曲音节中位数) | 最多 22% | 钟形波 | 钟形中心约 90ms 连续跟随 |
| lyricx | ≥1s、≤6 字，含 CJK | 5% | 阴影 | — |
| KaraokeText | 每个字都发光 | 1.2% | 两层阴影 | — |

**判断**：am-lyrics 逆向得到的分流规则最有价值，正好回答了"CJK 怎么处理"：

- **中文和日文不做放大辉光，改成逐字弹簧上浮**，相邻字错开 ≤50ms；
- **韩文走拉丁那一路**。

还有两条做法值得借鉴：

- spicy 把两侧字母推开、避免重叠；
- lyra 按本曲相对计算阈值，不用固定的 1 秒。

### 3.4 换行滚动与逐行错开

| 实现 | 弹簧 / 曲线 | 错开 | 提前量 | 锚点 |
|---|---|---|---|---|
| AM（拟合） | 逐行，response 0.62、ζ 0.84 | 按离视口顶的距离：每 3em 晚 50ms，最多 400ms | 唱完即滚 | 37% |
| am-lyrics（逆向） | k100、c18（ω 10、ζ 0.9）；从当前位置和速度重新起步 | 每行 50ms，最多 4 行 | 350–500ms | 12%（存疑） |
| YouLy+ | 先落位，再逐行叠位移（和 Lyrimuse 同一思路）；近似弹簧，ζ 0.73–0.85，按到下一句的间隔取 | 每行 35–45ms | 480–750ms | — |
| AMLL | 常规：临界阻尼，ω 13.7–15.6；跳转和间奏：ω 10、ζ 0.83 | 每行 50ms，焦点以下逐行 ×1/1.05 | — | — |
| lyricx | `spring(0.62, 0.86)` | 每行 42ms，最多 8 行 | — | 30% |
| spicy-lyrics | 定时补间，480–750ms 按行前空隙插值；cubic-bezier(0.4, 0.1, 0, 1) | 依次晚 25 / 44 / 56 / 63ms | — | — |
| lyra | 单个容器弹簧，k 在 74–150 之间自适应，ζ 0.65 | 回放容器运动历史，每行 45ms，最多 340ms | 450ms | 40% |
| accompanist | 领头行 650ms tween；其余是弹簧链 | 链式传递 | — | 距顶 64dp |
| better-lyrics | cubic-bezier(.86, 0, .2, 1)，不是弹簧 | 越远的行时长越长 | 0.5s | 0.37 |

**判断**：

- 弹簧本身已有强共识：ω≈10，ζ≈0.84–0.9。
- **提前量**是 Lyrimuse 缺的一块。各家普遍比行首提前 0.35–0.75s 起滚，对应 Apple 参数表里的 `animationHeadstart`。
- Apple 的 `lineChangeSpringTimingParametersValues` 是复数 "Values"，结合 AMLL 和 lyra"随换行节奏调整硬度"的做法，弹簧可能按节奏分档。

### 3.5 景深

| 实现 | 不透明度 | 模糊 | 缩放 |
|---|---|---|---|
| AM（拟合） | 下方 .56/.54/.44/.34；上方 .36/.31/.26/.22 | 字号 × (0.023 或 0.036 + 0.019d) | 有 `deselectedTransform`，数值未知 |
| am-lyrics | 上下对称 .8/.8/.7/.58/.46 | 0.035–0.07em | 0.98 |
| YouLy+ | — | 两档：0.035 / 0.07em | 0.93 |
| spicy-lyrics | 行不透明度恒为 1，靠色调区分 | 每行 1.25px，最多 6.83px；用 text-shadow 代替字形 | — |
| better-lyrics | 下方 1/.88/.72/.52/.28/0；上方 0.4 | 1.1–6px | 0.95 → 1 |
| AMLL | 非当前行 0.2，不按距离分级 | 1 + d px | 0.97 |
| lyra | 上方 .50/.42/.36/.30；下方 .62/.54/.46/.40 | 0–3.5px，分档 | 空闲词 0.96 |
| lyricx | 上方 0.3，下方 0.36 | 0.75pt × d | 0.955 |
| accompanist | 0.4 | 每行 3px | 0.98 |

**判断**：

- 模糊半径各家都在 0.035–0.11em 量级，和拟合值一致。
- **非当前行缩小**是所有实现的共识，Lyrimuse 没有做。
- 不透明度要不要随距离分级、上下是否对称，要用录屏定案。

### 3.6 背景

| 实现 | 结构 | 模糊 | 调色 | 换歌过渡 |
|---|---|---|---|---|
| AM macOS（取证） | Metal：3 个模型，各带 `timeScale`，加 mesh warp | 两遍可分离高斯 | 饱和度、白和黑遮罩、深浅色因子、floor / ceiling | 着色器内 `textureTransitionMix` |
| Lyrimuse 现状 | 用 Core Image 预烘焙每份副本，CA 离散旋转；**先模糊后叠** | 预烘焙 | 色彩矩阵 + 17³ LUT | 两棵视图 0.5s 交叉淡入 |
| Lyricify iOS 版 | 约 1/7.5 分辨率：aspect-fill 底图，加 3 层 1.4/0.7/0.7、120/70/90s，第三层公转；歌词模式下网格形变 | 155 次采样可分离高斯，覆盖率归一 | 饱和 ×1.4 → 钳制 → 饱和 ×0.7 → 黑罩 → 抖动 → 钳到 0.07–0.97 | 模糊前做 0.5s 逐像素溶解，相位连续 |
| YouLy+（iPad） | 1.4/0.7/0.7，120/70/90s；网格挤压扭曲 | 200 / 160 | 饱和 2.9 / 2.4；压红、蓝色相 | 1s 交叉淡入 |
| spicy-lyrics（Kawarp，MIT） | 128² 封面，每帧 simplex 噪声扭曲 | 8 轮 Kawase | 饱和 1.5，外加 saturate 2.5、brightness 0.65 | 500 → 1000ms 交叉淡化 |
| lyricx | 160px 预模糊；3 份副本 +5 / −7 / +3 °/s | 合成后 blur(36) | 饱和 1.7，压暗 | — |
| AMLL 网格渐变 | 32² 封面贴固定扭曲网格，只有纹理在转 | 预模糊 | 对比度 0.4 → 饱和 3 → 对比度 1.7 → 亮度 0.75 | 0.5s 淡入 |
| AM 网页版（html-music 实验） | 4 精灵加全屏扭曲 | 5 级 Kawase | 饱和 ×2.75，15fps | 近似硬切 |
| better-lyrics | 静态封面 | blur(100px) | saturate(2)、brightness(25%) | 无 |
| LyricFever-Lite | 最多 8 个色点的 IDW 渐变 | — | k-means 取色 | 每 20s 换一次位置 |

**判断**：

- Metal 版背景以 **Music.app 的 uniform 结构**为参数模型、**Lyricify iOS 版的 pass 顺序**为实现蓝本。YouLy+ 的 iPad 实现可以作交叉验证。
- 换封面在**模糊前**溶解，不再是两棵视图交叉淡入。
- Kawarp（MIT）可以作为第二种"流体"主题。

### 3.7 时钟与驱动

| 实现 | 方式 |
|---|---|
| AM（取证） | display link；修正 <0.5s 时忽略；点击后保持 1s |
| Lyrimuse | 锚点 + 速率外推；一次装好 CA 动画；偏差超过 250ms 才重装；已有 `AudioOutputRoute.outputLatencySecs()` 读设备延迟，但只用在个别播放器上 |
| YouLy+ | 只在下一个会变的时刻醒来；扣掉 `AudioContext.outputLatency`；逐字提前 100ms |
| am-lyrics | 自己学宿主推送时间的间隔，用来外推；只在事件边界唤醒；小幅回跳时用 260ms 平滑倒放 |
| better-lyrics | 每 1s 取一次快照并外推，20ms 一个 tick；高亮提前 115 / 150ms，滚动再提前 0.5s |
| spicy-lyrics | 平滑时钟：τ=300ms 低通，偏差 >500ms 时直接跳 |
| lyra | 每帧追 12% 的误差，偏差 >900ms 硬同步；高亮提前 110ms，滚动提前 450ms |
| accompanist | 240Hz 子步，单帧 dt ≤50ms |

**判断**：新时钟由四部分组成：

1. 锚点 + 速率外推；
2. 低通平滑追赶，偏差超过阈值才跳；
3. **统一扣掉输出设备延迟**，复用 `AudioOutputRoute`，蓝牙耳机最需要；
4. 两条领先时钟，分别给高亮和滚动用。

### 3.8 悬浮窗去掉卡片后的可读性

参考项目里**没有**"透明悬浮窗叠在任意背景上"的完整方案。可借鉴的有：

- AMLL Compose 宿主页：白色辉光 10px、α0.35，加黑影 y+4、24px、α0.35；
- lyra：两层 drop-shadow，6px/0.5 加 22px/0.28；
- Lyricify：把背景亮度钳在 0.07–0.97，并叠一层黑罩；
- better-lyrics 的画中画浮窗和主视图**用的是同一个渲染器**，这是统一管线的先例。它的 MV 卡拉 OK 字幕用模糊底板，和"去掉卡片"正好相反，可以当对照。

具体方案见 §6.3。

---

## 4. 歌词解析与处理对比

| 实现 | 格式 | 模型（逐字/背景/对唱/译文/音译） | 时间修正 | 来源与选择 | 元数据匹配 |
|---|---|---|---|---|---|
| Lyrimuse 现状 | 16 个源的原生格式统一转成 LRC 加 YRC 语法 | 有 / 有，单独一轨 / 有，靠文字前缀 / 逐行 / 逐行 | 三条归一规则；逐字覆盖不足 50% 时丢弃；时间轴重挂 | 16 源并发，打分择一（版本 33） | 歌曲实体图、别名学习、三角校验、ISRC、多区目录名 |
| Spicy-Player | TTML 等 | 有 / 有 / 有 / 有 / 有 | 每个源各自做 ±8s 时长过滤；识别假时间戳、署名、标题卡、"纯音乐"说明、插在正文里的译文行 | 先按时间质量分档，再按固定源序；**Blend 合成**（默认关） | **NativeNames**：用 iTunes 美区的 trackId 去日、韩、台、港店面取本土名；跨文字的歌手名，在标题完全相同且时长差 ≤2s 时放行；没有繁简转换 |
| YouLy+ | TTML（解析器改编自 Gramophone）等 | 有 / 有 / 有 / 有，逐音节挂 / 有 | 用 YouTube 字幕重定时：词级 NW 对齐后分块平移 | 并发请求，按丰富度打分（逐字 3000、逐行 2000，再加特性分）；≥3150 立即用，≥3000 再等 2s | 主要交给服务器；lrc.red 的结果，时长差 >2s 就丢，版本词每个对不上扣 30 |
| better-lyrics | TTML、QRC、LRC | 有 / 有 / 有 / 有 / 有 | 用 YTM 的 segmentMap 把 MV 和音频版对齐 | 静态优先级，按同步档交错；状态机（待定 / 可显示 / 否决）；150ms 静默期；更高优先级的到了就原位升级 | 和 YTM 自带歌词比二元组相似度，<0.5 就否决；如果全被否决，取独立上游多数派；用 `hl=en` 拿规范英文名，显示名和查询名分开 |
| am-lyrics | TTML 等 | 有 / 有 / 有 / 有，机翻固定成英文 / 有，四级分配 | — | 串行瀑布，拿到逐字就停；先按时间档排，再把模型生成的往后放，最后按固定源序 | ISRC 是主键；元数据补全；没有繁简转换和别名 |
| AMLL | TTML（自家和 Apple 方言）、LRC、eLRC、YRC、QRC、Lyricify | 有 / 有 / 有，按 agent / 有，含 Apple 的逐字译文 / 有，按时间重叠对齐到音节 | 重叠 ≥500ms 才保留；最多提前 600ms；**没有行 ID 的 `<p>` 会被静默丢掉**；不读 `dur` | 本仓库没有 | — |
| lyricx | LRC、LRCX、QRC、KRC、YRC、TTML、Musixmatch | 有 / — / 无 / 有 / 丢弃 | QRC、KRC、YRC 只存词终点，**丢了词间空隙** | 9 个源，按 0.42 歌手 + 0.38 标题 + 0.20 时长打分，再加来源可信度；首个先上屏，5s 内出现更高分就替换 | 核心标题相似度 ≥0.8；时长差 >20s 拒绝；歌手对不上时要求时长差 ≤2s；ISRC 原名还原 |
| accompanist-core | TTML、Lyricify Syllable、eLRC、KRC 明文、YRC | 有 / 有 / 有，按 agent 定侧 / 有 / 有 | `[offset:]` 解析了但没有应用 | 无 | — |
| spicy-lyrics | TTML | 有 / 有 / 有 / 桌面版不渲染 / 有 | — | 自有 API，服务端闭源 | 按 Spotify ID |
| lyra | TTML、LRC、Qobuzify | 有 / 有 / 有 / 无 / 无 | 没有空格的逐字 TTML 会整行并成一个词 | 无 | — |
| LyricFever-Lite | 只有逐行 LRC | 无 / 无 / 无 / 机翻 / 本地生成 | — | 先到先得 | 不看时长 |

**对聚合管线的启示**：

1. **没人做 N 路、按特性的合成**。最接近的两个：
   - **Spicy-Player 的 Blend**：取一个基底正文，借另一个源的逐字时间，再用第三个源补洞。
     - 用 difflib 配对行，再在整首字符流上重新切分；
     - **只借时间不借字**，切点映射回基底文字后吸附到词边界；
     - 重复段用邻域中位偏移消歧（0.75s）；
     - 行首时间投票，行尾取最早；
     - 用最长不下降子序列修复时间顺序，防止行重叠；
     - 最后输出 TTML。
     - 不合并译文和读音，也没有繁简转换。
   - **YouLy+ 的字幕重定时**：词级 Needleman–Wunsch 对齐，再分块取中位偏移。阈值：分块 3s、离群 4s、每块至少 6 个匹配或 2 个锚点、匹配相似度 0.75。

   新管线可以在这两套骨架上扩展：N 路、繁转简、译文和读音的对齐。
2. **剔错有便宜又稳的做法**：
   - 时长做硬门槛：YouLy+ ±2s，am-lyrics ±3s，Spicy-Player 每个源各自 ±8s；
   - 文本一致性做仲裁，用 better-lyrics 的"参考文本否决 + 独立上游多数派"，**同一上游家族只算一票**。
3. **身份靠 ID**：
   - 以 ISRC 或目录 ID 为锚；
   - 跨语言用"本土店面名"（Spicy-Player 的 NativeNames；Lyrimuse 的 `songentitynames.go` 已经在取 Apple 美区、中国区、台区的名字）或"规范英文名"（better-lyrics）；
   - **显示名和查询名分开存**。
4. **"固定优先级"实际上要分层**：先按同步档（逐字 > 逐行 > 纯文本），再看质量标记。AM 的 `automaticallyCreated`、lrc.red 的 `byModel` 都表示机器生成，要降级。
5. **先上屏、后原位升级是共识**。合成的 TTML 会随源陆续到达而变化，所以：
   - 行和音节需要**稳定 ID**，配合差量更新，避免正在播的那一行动画重新起步；
   - MV、现场版的时间轴错位是另一类问题，要单独留一步重定时。
6. **TTML 约定**：
   - 每个 `<p>` 都带 `itunes:key`，否则 AMLL 系的解析器会静默丢行；
   - 时间写显式的 `end`，不用 `dur`；
   - 对唱侧别：换演唱者就翻边，合唱不翻；
   - 读音按时间重叠（IoU ≥0.1）对齐到音节。
7. **外部聚合服务**：`api.amll.dev`、lrc.red、Lyrics+、Unison（ODbL）、Spicy API、BiniLyrics、LRCMux。其中 AMLL TTML DB 是 CC0 的静态库，按网易、QQ、Apple、Spotify 的 ID 索引，可以直接下载文件，不经第三方 API（D17）。

---

## 5. 结论：谁更接近 AM，哪些一样，哪些不一样

**各家趋同、也和 Apple 参数表一一对应的部分**：

- 整行扫线加 em 级固定软边；
- 唱到的字抬升，约 0.05–0.06em，用 ω≈3.7、ζ≈0.93 的弹簧；
- 长音放大加辉光，逐字形错开；
- 逐行错开的弹簧滚动，ω≈10、ζ≈0.84–0.9；
- 高亮和滚动都有提前量；
- 非当前行模糊加缩小；
- 三份封面副本旋转、先叠后模糊；
- 间奏三点；
- 对唱左右分开；
- 背景人声只在当前行展开。

**分歧最大的七处**，新管线都要用录屏定案：

1. 抬升唱完后保持还是落回；
2. CJK 处理：am-lyrics 逆向得到的是"逐字上浮、不做放大辉光"，要验证；
3. 不透明度是否随距离分级、上下是否对称；
4. 非当前行缩放多少；
5. 滚动锚点的位置，以及弹簧是否随节奏分档；
6. 背景周期是 240/140/180s 还是 120/70/90s，以及网格扭曲的形态；
7. 长音放大峰值：Lyrimuse 的拟合偏小，spicy 偏大。

**Lyrimuse 现状**：

- 歌词窗口的数值最接近 AM，差在前面说的那几点实现方式：按 token 软边、没有非当前行缩小、没有提前量、背景先模糊后叠、换歌视图交叉淡入、事件驱动。
- 悬浮窗离 AM 最远：没有抬升、强调、辉光和景深，填色是硬边。这正是本次重写的重点。

---

## 6. 方案建议

### 6.1 总体架构：一个歌词引擎，两个表面

```
TTML（聚合管线产出）
  │
  ▼
LyricsDocument   行 / 音节 / 背景人声 / 演唱者 / 译文 / 音译 / 出处；不可变；行和音节有稳定 ID
  │
  ▼
Layout           Core Text 排版：按 grapheme 拆分、均衡折行、避头尾、RTL、ruby；
                 输出字形实例、每行几何、展开宽度轴
  │
  ▼
Motion           每帧对 (歌曲时刻 t, dt) 求值的纯函数：
                 行物理：滚动、缩放、模糊、不透明度弹簧，可从当前位置和速度重新起步
                 音节包络：扫光、抬升、强调、辉光，按文字分流
  │
  ▼
Renderer（Metal）字形实例化绘制 + SDF 着色 + 后处理（景深、辉光、弥散阴影）+ 背景
  │
  ├─ Surface: Window    居左；多行带景深；AM 背景
  └─ Surface: Overlay   居中；1–3 行；透明窗口；弥散阴影；无卡片
```

**要点**：

- **逻辑和渲染分开**（AMLL 的做法）：时间线、排版、焦点、滚动和自动跳转判定放在与渲染无关的一层。
- **准备和绘制分开**（accompanist 的做法）：整首歌在后台一次排好版并预取字形，播放时只更新 uniform。
- **每帧求值**：lyra、两个 Compose 实现、KaraokeText 都证明了效果写成歌曲时间的纯函数，既流畅，seek 又精确；而且能逐帧和 AM 录屏比对。
- **时钟**：见 §3.7 的判断。帧间隔 dt 设上限，可取 accompanist 的 ≤50ms 或 AMLL 0.7 的 100ms。
- **参数模型按 Apple 的属性名来建**，一个表面一套预设。

### 6.2 歌词窗口：Metal 渲染（D1）

| 选项 | 内容 | 优点 | 代价 |
|---|---|---|---|
| A. 贴近原生 | 背景用 Metal；文字仍用 CA 图层树，照 Apple 的四级图层和参数表重建，逐帧驱动 | 架构和 Apple 一致；文字质量、无障碍、能耗风险都最小 | 悬浮窗的弥散阴影和辉光受 CA 能力限制，两个表面很难真正共用渲染 |
| **B. 全 Metal（推荐）** | 文字和背景都用 Metal，窗口和悬浮窗共用 | 统一；效果自由度最高；逐帧确定，方便调参；背景能按 AM 的顺序做 | 文字栅格化、彩色 emoji、无障碍、命中测试、能耗都要自己做 |
| C. 分步 | 先做 A，再把文字迁到 Metal | 早出成果 | 文字层写两遍 |

推荐 B，因为你的三个目标——统一管线、悬浮窗弥散阴影、全新参数——都要求渲染层完全可控。如果更看重风险，A 是稳妥的选择。

**B 的关键设计**：

- **文字栅格化（D2）**：
  - 用 Core Text 排版，取字形路径或高分辨率位图，生成**单通道 SDF 图集**。按需生成（一首歌只用几百个字形），用 LRU 管理，每帧的上传量设上限。
  - 彩色 emoji 走 RGBA 位图图集。
  - CJK 细笔画在小字号下的质量要实测，不达标就退回"高分辨率覆盖率图集 + mipmap"。
  - MSDF 留到第二阶段。
- **着色器里的效果**：

  | 效果 | 做法 |
  |---|---|
  | 扫光 | 每行一个扫线 uniform，片元里 smoothstep 出 em 级软边；加上词间停住、首尾补偿、提前填 |
  | 抬升、强调放大 | 字形实例的变换；中日文走"逐字上浮"分支 |
  | 辉光 | 在 SDF 上取距离衰减；大半径走降采样模糊；两侧字形推开、避免重叠（spicy 的做法） |
  | 景深 | 小半径（AM 量级 1.5–4pt）用 SDF 软化近似；大半径用降采样加 Kawase 或高斯 |
  | 亮暗交叉 | one/one 加色混合，对应 AMLL 的 plus-lighter，只用于窗口 |

- **背景**：
  - 参数结构照 Music.app 的 uniform：`models[3]`（变换 + `timeScale`）、`meshWarpTimeScale`、饱和度、白黑遮罩、深浅色因子、floor 和 ceiling。
  - pass 顺序照 Lyricify iOS 版：先在低分辨率上合成，再做可分离高斯（覆盖率归一），然后调色、抖动。
  - 换封面在模糊前按 `textureTransitionMix` 过渡，转动相位连续。
  - 背景可以以 30fps 渲染到纹理，再按显示帧率合成。
  - Kawarp 作为第二主题。
- **帧驱动**：
  - `CAMetalDisplayLink`（macOS 14 起可用）跑在专用线程上；
  - 没有动画时停帧，不可见或暂停时冻结；
  - ProMotion 下歌词满帧，背景降帧。
- **HDR**：`rgba16Float` 加扩展线性 P3，保留现有的"HDR 高亮"。
- **无障碍和交互**：
  - 每行一个 `NSAccessibilityElement`，Apple 也有 `SyncedLyricsLineAccessibilityElement`；
  - 命中测试按排版几何来做；悬停、点击跳转、右键菜单都要自己实现。
- **后续可看**：better-lyrics 的渲染器 braccato（MIT，WebGL2 + WASM）是现成的"GPU 歌词渲染器 + 多 layout"实现。本次没有克隆它，进入第 3 阶段前值得单独读一遍。

### 6.3 悬浮歌词：同一引擎，换一套预设

**版面**：

- 默认居中；
- 1–3 行：当前句，加下一句或译文，再加读音（D6）；
- 对唱按 `vocalGroupWidthCoefficient` 在窗宽内分组；
- 用均衡折行，AMLL 和 accompanist 都有现成实现。

**弥散阴影**（取代圆角卡片）：

1. 把字形剪影画到 1/2 或 1/4 分辨率的离屏纹理；
2. 做两遍可分离高斯，得到两层暗晕：
   - 一层贴字：约 0.15em，α0.5 量级；
   - 一层大范围：约 0.5–0.7em，α0.25–0.35 量级；
3. 两层暗晕垫在文字下面，再画文字和辉光。

起步数值可以参考 lyra 的双层 drop-shadow，以及 AMLL Compose 宿主页的白色辉光加黑影；最终值靠实测确定。

**颜色**：

- 浅色字配暗晕，深色字配亮晕；
- 已唱部分的辉光用加色或 screen 混合，这样在暗晕上始终看得见。

**可选增强（D5）**：在 Metal 图层后面放一个 `NSVisualEffectView`，用模糊后的字形剪影当 mask，每行更新一次。效果是一圈真正的"背后毛玻璃光晕"，在花哨的桌面上最好读。

**能耗**：

- 悬浮窗默认帧率上限 60；
- 不在播放时停帧。

### 6.4 新歌词聚合管线

目标是：**不对来源打分。按共识剔除错误候选，按特性择优，用 N 路对齐取长补短，每首歌合成一份 TTML。**

```
A 身份与召回 → B 解析为富中间模型 → C 清洗与硬过滤 → D 比对归一化 → E 共识剔错
  → F 时间基准与对齐 → G 按特性择优 → H 合成与校验 → I TTML 存储 → J 渐进交付
  → K 版本时间轴重定时（MV / 现场 / 电台剪辑，按需）
```

**A. 身份与召回**：解决"系统给的是英文歌手名"的问题。

- 召回依次用：
  1. 播放器给的 ID 和 ISRC；
  2. **歌曲实体图**（`Engine/songentity*.go`）：里面已有 Apple 美区、中国区、台区的目录名字，网易云的别名和译名，以及 MusicBrainz 按 ISRC 查到的录音；
  3. 学到的歌手别名（`learnedartistalias.go`，例如"王子"对 Prince）；
  4. 本土店面名：仿 Spicy-Player 的 NativeNames，补上中国区和日、韩店面；
  5. ISRC 原名还原（lyricx 的思路）；
  6. 按 ID 精确查（AMLL TTML DB 等）。
- 显示名和查询名分开存。
- 判定"是不是同一首"，看标题核心、时长和别名图三样。**不能因为歌手名对不上就丢候选**：只要标题核心相同，且时长差 ≤2s 或专辑也对得上，就放行。

**B. 解析为富中间模型**

- 中间模型包括：
  - 行：起止、演唱者、主唱或背景人声、正文；
  - 音节：起止、正文，可选的 ruby；
  - 译文：按语言区分，带"机器生成"标记；
  - 音译：逐行或逐音节，带"机器生成"标记；
  - 出处。
- 格式转换器复用引擎现有那一批，它们攒下了大量边界处理（见 `00-baseline.md` §4）。
- **必须保留词终点和词间空隙**。lyricx 丢了空隙，这是教训。

**C. 清洗与硬过滤**

- 沿用现有的文本卫生处理，并吸收 Spicy-Player 的杂项清理规则：
  - 假时间戳；
  - "纯音乐"说明；
  - 首尾署名和标题卡；
  - 被当成独立行插进正文的译文。
- 署名和段落标记单独提取，不进正文。
- 硬过滤只认确定的反证：
  - 末句比曲长晚 5s 以上；
  - 源自报的曲长和本地对不上，按 ±2–3s 量级；
  - 版本词冲突，例如现场、伴奏、加速、慢速、nightcore；
  - 只有纯文本：降级为"仅正文"候选，不丢弃。

**D. 比对归一化**：只用于比对，不改动要存储的正文。

- NFKC、全角转半角、大小写折叠、去标点和空白；
- **中文繁转简**，复用引擎和 App 两边共用的 OpenCC 表；
- 日文靠假名识别，不转换，比对时把片假名折叠成平假名；
- 去掉演唱者前缀，背景人声的括号单独比对；
- 中文按字切 token，其他语言按词切；
- 保留"归一后下标到原文下标"的映射，后面要靠它把时间投影回原文。

**E. 共识剔错**：取代打分。

- 候选两两比较正文相似度，然后聚类。
- 主簇的选法：包含最高优先级来源、且有旁证的那一簇。**同一上游家族只算一票**，否则镜像源会凑出假的多数（better-lyrics 的规则）。
- 主簇之外的作为离群剔除，通常是别的歌、别的版本，或者配错的词。
- 只有一个候选时，过了硬过滤就收下。

**F. 时间基准与对齐**

- **时间基准**：优先取**当前播放器自家的源**（D8），因为它和正在播的音频母版对得上，现有引擎的"同源 +250"就是为这个问题加的。没有自家源时，按固定优先级取第一个有逐行时间的源。
- **行对齐**：
  - 在行序列上做动态规划，允许 1:2 和 2:1 的拆并、缺行，以及副歌省略；
  - 重复段用邻域中位偏移来消歧（Spicy-Player 的做法）。
- **时间映射**：
  - 在配上的行首上做稳健回归，求出 `t_基准 = a + b·t_候选`；
  - 需要时分块平移，可以参照 YouLy+ 的阈值：分块 3s、离群 4s、每块至少 6 个匹配或 2 个锚点；
  - 残差太大、或斜率偏离 1 超过 1% 时，不采用这个候选的时间类特性。
- **字符对齐**：
  - 在配上的行内，对归一化后的字符做全局对齐（Needleman–Wunsch 或 Hirschberg）；
  - 把音节边界投影到基准正文上，**只借时间不借字**，然后吸附到词边界；
  - 最后用最长不下降子序列修复时间顺序，防止相邻行重叠。

**G. 按特性择优**

按固定优先级 **Apple Music > 网易云 > QQ 音乐 > 汽水 > 酷狗**，再接补充源（D9），从上往下找。排序键是"同步档 → 是否机器生成 → 固定源序"，每个特性都要先过自己的校验：

| 特性 | 采用条件 |
|---|---|
| 逐句时间 | 取时间基准源（见 F） |
| 逐字时间 | 覆盖 ≥90% 的行；时间单调；投影后残差小；每个词都落在本行的时间窗内。缺的行可以用下一个源补，并记下出处（D11） |
| 译文 | 语言是目标语言，默认简体中文；覆盖 ≥一半的行；不是照抄原文。机器生成的排在人工译文之后（D18） |
| 读音 | 书写系统要对：日文用罗马音或假名注音，韩文用罗马字，中文用拼音或粤拼。优先逐音节的，按时间重叠（IoU）挂到音节上。都没有时由本地 `Romanizer` 生成 |
| 背景人声、演唱者 | 只认 TTML 源（Apple、AMLL 库）；其他源用括号拆分之类的启发式兜底 |
| 显示正文 | 主簇里优先级最高那个源的原文（D10） |

**H. 合成与校验**

- 时间单调；
- 音节正文拼起来等于整行正文；
- 背景人声嵌套正确；
- 每个 `<p>` 都带 `itunes:key`，演唱者都有定义；
- 每个特性记下置信度和出处。

**I. 存储**

- 以 TTML 为准，见 §6.5。
- 同时保留各源的原始候选，换了算法也能离线重新合成。
- 记录管线版本号，升版后批量重新合成。

**J. 渐进交付**

- 第一个合格候选先上屏，沿用现有的"先上屏"机制。
- 合成结果出来后，只有屏上看得出差别才替换。
- 替换时按稳定 ID 做差量更新，正在播的那一行不重新起动画。

**测试与验收**

- 用 `Engine/testdata/lyricsgolden`（100 多个金标回放）对比新旧管线的结果。
- 新写一套对齐测试，覆盖副歌重复、拆并行、繁简混合、前奏长度不同、MV 版和音频版。
- 直接改写 lyra 的约 50 条解析测试和 Spicy-Player 的 blend 用例。

### 6.5 TTML 存储规范（D12）

推荐以 **Apple TTML 方言**为主格式，再加一层出处扩展。

| 项 | 写法 |
|---|---|
| 根元素 | `itunes:timing="Word"` |
| 演唱者 | `ttm:agent` |
| 背景人声 | `ttm:role="x-bg"` |
| 时间 | 显式写 `begin` 和 `end` |
| 行 | 每个 `<p>` 都带 `itunes:key` |
| 译文、音译 | 放在 `<head>` 的 `iTunesMetadata` 里，按 `itunes:key` 对行；可以表达逐音节音译和多语言，AMLL 也能读；带上 `automaticallyCreated` 标记 |
| 出处 | 在 `<head><metadata>` 里用自定义命名空间：每项特性的来源、对齐置信度、管线版本 |

导出时另提供 AMLL 的内联方言（`x-translation`、`x-roman`），以及给其他播放器用的 LRC 和 eLRC。

### 6.6 新参数从哪来

你要求完全不用旧参数，那新参数就必须来自**新的测量**。参考项目的现状说明，靠目测调参不可靠。

1. **先搭调参工具**：
   - 同一首歌、同一时刻，并排录 Music.app 和新渲染器。用 ScreenCaptureKit 录屏，需要屏幕录制权限。
   - 逐帧做模板跟踪，提取某一行、某个音节的位置、不透明度和模糊程度。
   - 按 Apple 的参数表逐项拟合。
2. **确定对标平台**（D3）：macOS 版还是 iOS 版 Music。背景周期的分歧就出在这里。
3. **验收锚点**：am-lyrics 的逆向常量、Lyrimuse 的旧拟合值，以及几处跨项目重合的数值，都只用来做健全性检查。新测出来的值和它们差得远时，先回头查测量本身。

### 6.7 分阶段实施

| 阶段 | 内容 | 产出 |
|---|---|---|
| 0 | 拍板决策；搭调参工具；定对标平台；读一遍 braccato | 决策记录、录屏对照工具 |
| 1 | TTML 中间模型、解析器和序列化器；各格式转富中间模型；金标测试 | 引擎和 App 共用的数据层 |
| 2 | 聚合管线 v1，以**影子模式**运行：和旧选源并行，只出差异报告，不上屏（D13） | 新旧差异报告、对齐质量指标 |
| 3 | 引擎核心（排版、物理、时钟）、Metal 窗口后端、背景；用调参工具拟合参数 | 可用开关切换的新歌词窗口 |
| 4 | 悬浮窗接入新引擎：弥散阴影、居中、对唱、译文 | 可用开关切换的新悬浮窗 |
| 5 | 切换默认值；决定灵动岛、菜单栏、触控栏、迷你窗是否迁移；下线旧管线 | — |

---

## 7. 风险与许可证

### 许可证

**AGPL-3.0**：AMLL、AMLL Compose、spicy-lyrics、Spicy-Player。

- GPLv3 §13 允许和 GPL 代码组合分发，但组合后的整体要承担 AGPL 的网络交互条款。Lyrimuse 自带网页歌词服务，正好会触发这一条。
- 逐行翻译成 Swift 仍然算衍生作品。
- 建议**只借思路和数值，净室重写**（D15）。
- spicy-lyrics 依赖的 spr 弹簧、cubic-spline、@kawarp/core 都是 MIT，可以从各自的原仓库移植。

**许可证不明，不能复制**：

- Spicy-Player 的 Blend、来源顺序、Genius 罗马音对齐改编自 mild-lyrics，许可证标注为 "N/A"。
- YouLy+ 的 `parser.js` 改编自 Gramophone，`subtitleRetimer.js` 改编自 Metrolist-KMP，上游许可证都没核实。
- html-music 没有许可证，其中的压缩类 `zh` 疑似扒自线上生产包。
- LyricFever 的着色器文件头署名另一位作者，许可证没有声明。

**疑似逆向自 Apple**：am-lyrics 的常量（注释里有 RVA）、YouLy+ 的 iPad 背景常量、Lyricify 的网格数据。数值只当验收参照；移植代码或数据前，先确认来源。

**可以直接并入**：

| 许可证 | 仓库 | 要求 |
|---|---|---|
| MIT / Apache-2.0 | lyra、KaraokeText、accompanist、Lyricify、YouLy+ | 保留版权和许可证文本，改过的文件注明改动。accompanist 样例里的 sf_pro.ttf 是 Apple 字体，不能拷 |
| GPL-3.0 | better-lyrics | 和 Lyrimuse 同许可，可以直接移植 |
| MPL-2.0 | lyricx、am-lyrics | 原样搬过来的文件要保留 MPL 头 |

### 技术风险

- **Metal 文字**：CJK 小字号的显示质量、彩色 emoji、无障碍、能耗。缓解办法：第 3、4 阶段保留旧渲染器作为开关回退。
- **聚合**：
  - 副歌重复和不同编曲会让对齐失败；
  - Apple Music 作为最高优先级源，需要用户令牌或本机 Music.app 缓存（D16）；
  - 外部服务会带来隐私问题，会变，也可能停服（D17）。

---

## 8. 决策清单

| 编号 | 问题 | 选项 | 建议 |
|---|---|---|---|
| D1 | 歌词窗口的渲染路线 | A：Metal 背景 + CA 文字（贴近原生）／B：全 Metal，与悬浮窗共用／C：先 A 后 B | **B** |
| D2 | 文字栅格化 | SDF 图集／覆盖率图集 + mipmap／MSDF | **SDF**；小字号不达标时退回覆盖率图集；MSDF 放到第二阶段 |
| D3 | 对标哪个平台的 Apple Music | macOS Music／iOS Music | **macOS**；先用录屏定下背景周期等分歧 |
| D4 | 背景蓝本 | Music.app uniform 结构 + Lyricify pass 顺序／AMLL 网格渐变／Kawarp | **前者为默认**，Kawarp 作为第二主题 |
| D5 | 悬浮窗的可读性 | 只用 GPU 弥散阴影／再加背后毛玻璃光晕／再加按桌面亮度自适应 | **弥散阴影为默认**，毛玻璃光晕做开关 |
| D6 | 悬浮窗的行数与动效 | 两行（当前句 + 下一句或译文）／迷你滚动（3–5 行带景深） | **两行为默认**，迷你滚动可选 |
| D7 | 灵动岛、菜单栏、触控栏、迷你窗是否迁到新引擎 | 一起迁／保留旧渲染器 | **第 5 阶段再定** |
| D8 | 聚合的时间基准 | 播放器自家源优先／严格按固定优先级 | **自家源优先** |
| D9 | 固定优先级之外的补充源 | 加 AMLL TTML 库、LRCLIB、酷我、咪咕等／不加 | **加**，排在末尾；AMLL 库的背景人声和对唱质量高，可考虑提前 |
| D10 | 中文正文的存储字形 | 存原文、显示时转换／统一存简体 | **存原文**；比对时一律转简体；显示默认简体 |
| D11 | 逐字时间能否逐行混用来源 | 允许，带校验和出处／不允许 | **允许** |
| D12 | TTML 规范 | Apple 方言 + 出处扩展／AMLL 方言 | **Apple 方言** |
| D13 | 新旧管线并存方式 | 影子模式对比后再切／直接替换 | **影子模式** |
| D14 | 最低系统版本 | 保持 macOS 14／提到 15 | **保持 14**；方案不依赖 15 才有的 `TextRenderer` |
| D15 | 许可证策略 | AGPL 和许可证不明的代码只借思路、净室重写／允许并入 | **净室重写** |
| D16 | Apple Music 作为首选源怎么取 | 用户令牌／本机 Music.app 缓存／两者都用 | **两者都用**；取不到时按优先级往下走 |
| D17 | 是否接入外部聚合服务（`api.amll.dev`、lrc.red、Lyrics+、Unison、Spicy API、BiniLyrics、LRCMux） | 接入／不接入／只接 AMLL TTML DB 静态文件 | **只接 AMLL TTML DB（CC0）**；其余默认关闭，会把正在听的歌发给第三方 |
| D18 | 机器生成的译文和读音（AM 的 `automaticallyCreated`、lrc.red 的 `byModel`）怎么排 | 排在人工版本之后／同等对待 | **排在后面**；采用时像 AM 那样显示"自动生成"提示 |

---

## 附录 A：仓库快照

| 仓库 | 提交 | 日期 | 许可证 | 笔记 |
|---|---|---|---|---|
| amll-dev/applemusic-like-lyrics | `4d8e0270e95c49cb061599de9d08ecf93c0147eb` | 2026-11-28 | AGPL-3.0 | `repos/amll-dev__applemusic-like-lyrics.md` |
| binimum/am-lyrics | `7973747756aace31dacef8a37b161e6cbddb403a` | 2026-11-19 | MPL-2.0 | `repos/binimum__am-lyrics.md` |
| ibratabian17/YouLyPlus | `2604da2ef3acebdd00d6b33aced85ba2d41865a0` | 2026-11-23 | Apache-2.0 | `repos/ibratabian17__YouLyPlus.md` |
| Spikerko/spicy-lyrics | `7c637a2f5fbe60d25ca282caba9d16eeb878a72c` | 2026-11-29 | AGPL-3.0 | `repos/Spikerko__spicy-lyrics.md` |
| TheX24/Spicy-Player | `f005aaa33a51d1fedfab8af15fce9f929dc41407` | 2026-11-14 | AGPL-3.0 | `repos/TheX24__Spicy-Player.md` |
| better-lyrics/better-lyrics | `a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f` | 2026-11-28 | GPL-3.0 | `repos/better-lyrics__better-lyrics.md` |
| RedSTARO/AMLL_Jetpack_Compose | `0eccec5a46ba885986229c5df799ab4cbdb8cd25` | 2026-11-23 | AGPL-3.0 | `repos/RedSTARO__AMLL_Jetpack_Compose.md` |
| 6xingyv/accompanist-lyrics-ui | `ebe07cf792b942bb7fcc57d933e5d6ae64ae451e` | 2026-11-16 | Apache-2.0 | `repos/6xingyv__accompanist-lyrics-ui.md` |
| 6xingyv/accompanist-lyrics-core（附带） | `84f343b21da27f323cf7bafd2841af37ab8cbe50` | 2026-11-16 | Apache-2.0 | 同上 |
| matthewprince/lyra | `d075478c8ef617acfd7add51a0bf03dc117ae17b` | 2026-08-08 | MIT | `repos/matthewprince__lyra.md` |
| yzysiu777/lyricx | `b0870ca0830e49b776586e16782649a3b1a21947` | 2026-10-28 | MPL-2.0 | `repos/yzysiu777__lyricx.md` |
| WXRIW/Lyricify-Backgrounds | `cbef8a667c02a01707c78c7e76dc67d65cf161ed` | 2026-09-29 | Apache-2.0 | `repos/WXRIW__Lyricify-Backgrounds.md` |
| OrdinarySF/LyricFever-Lite | `61d414c387c0b39818904bb8d4cc29a771436b66` | 2025-07-26 | MIT | `repos/OrdinarySF__LyricFever-Lite.md` |
| WillSuo-Github/KaraokeText | `08697a112d314aa360f9b2ebed3622181ab58ad8` | 2026-08-17 | MIT | `repos/WillSuo-Github__KaraokeText.md` |
| aadishv/html-music | `4ef618ea2638a0c435d23f182f7aa10e30757ef6` | 2025-11-02 | 无 | `repos/aadishv__html-music.md` |
| Moriafly/SaltPlayerSource | `041a2fe212e9d113265f79542ff10382306c255c` | 2026-11-06 | MIT（仅文档） | `repos/Moriafly__SaltPlayerSource.md` |

参考仓库的浅克隆在 `/private/tmp/claude-501/-Users-ding-Github-lyrimuse/368424d2-e411-4492-9028-d223d51b07c6/scratchpad/refs/`。这个目录重启后可能被清掉，笔记里的永久链接都按上表的 SHA 固定，可以随时重新克隆。

---

## 文档索引（2026-11-29 更新）

| 文档 | 内容 |
|---|---|
| `00-baseline.md` | 上游的渲染与选源管线：字符抬升、长音辉光、波浪滚动、背景交叉淡入淡出，以及格式转换与打分选源 |
| `01-apple-music-native.md` | Music.app 本机取证：LyricsX 图层、参数名、Metal 背景 uniform |
| `02-implementation-plan.md` | 实施合同：决策、TTML Profile、聚合管线、渲染参数、表面、截图流程 |
| `03-edge-cases.md` | 汇总的边缘情况规则与状态 |
| `05-fork-identity.md` | Fork 身份（Cantilena）、签名、数据迁移、构建与安装 |
| `06-engine-integration.md` | 引擎改用聚合：数据流、`lyrics_aggregation` 契约、TTML 存储、音频对齐的接收与仲裁（§10） |
| `07-ui-changes.md` | 来源选择退役、系统录音权限、「聚合来源」弹窗、装机验证 |
| `08-overlay-polish.md` | 新悬浮歌词：⇧⌘F、居中吸附、长短句、对唱与翻译、清晰度测试、旧悬浮歌词退役；译文 / 读音 / 下一句字号（§10） |
| `09-window-replace.md` | 新歌词窗口（Core Animation + Metal）、旧窗口与迷你模式退役、纯文本页、作词作曲、网页歌词 |
| `10-audio-alignment.md` | App 内音频对齐：采集、分离、CTC + Viterbi、实时偏移（方案一）、逐字回写（方案二）、开销 |
| `11-window-player-pane.md` | 歌词窗口左栏「播放器」：封面、歌名、进度条、播放控制、音量按 AM 比例加回，歌词栏让位与过渡，显示封面 / 显示播放控制 / 闲置时隐藏 |
| `12-backdrop-audio-pulse.md` | 歌词窗口背景随音乐律动：低频脉冲检测（照 Lyricify，四处改动）、跟帧率无关的平滑与强度、共用音浪那条 tap、时间戳与输出延迟、合成节拍预览、调试深链、真机观察 |
| `13-overlay-adaptive-shadow.md` | 悬浮歌词阴影随背景自动调整：ScreenCaptureKit 低帧率取样、亮度网格与读数、策略标定、滞回与缓动、屏幕录制权限、真机测试 |
| `15-obs-stage.md` | OBS 输出改用歌词舞台：推画面 vs 推素材的取舍、悬浮歌词 / 歌词窗口两种样式（`/`、`/window`）、离屏出帧与透明拼帧、时间与延迟、设置、旧 OBS 样式退役清单、进度与验证步骤 |
| `16-am-parity-audit.md` | 歌词舞台与 Apple Music 的差别审计（2026-11-30）：50 条差别，各附 AM 依据与强弱、代码位置、取值和建议，外加录屏实测清单、AM 有而我们没有的能力 |
| `17-am-parity-timing.md` | 照 Apple Music 改时序与滚动（审计第 1、3、5–14、31、33 条）：每行每帧的状态接口（选中 / 已选中未开唱 / 带符号距离 / 间奏点占锚）、唱完即滚、间奏 6 s 门槛与 1.2 s / 0.8 s 时间窗、锚 0.37 与开场 0.52、原版拟合的换行弹簧与逐行错开（加法弹簧）、进出间奏与跳转整页滚、时钟 0.5 s 内只平滑与点按冻结、手动滚动的停锚 / 吸附 / 滚回、滚动条跟「闲置时隐藏」 |
| `19-am-parity-content.md` | 照 Apple Music 改（审计第 34、35、36、42 条和读屏）：署名两种字体、单独对齐、吃景深；「自动生成」声明（解析 `lm:auto` / `automaticallyCreated`）；纯文本页上下边；左栏次级颜色按原版反解染色；每行一个读屏元素 |
| `20-am-parity-backdrop.md` | 照 Apple Music 改 Metal 背景（审计第 43–47 条）：饱和度和模糊按窗口宽窄分档；网格扭曲改到模糊之后（照 Lyricify 的结构，控制点数据自己生成）；换封面 0.5 s 线性；暂停冻结、换歌按歌名哈希定起转角度（照原版）；背景的暗 / 亮系数跟 App 外观 |
| `21-syllable-layer.md` | 逐音节（beat-by-beat 里词内再切开的那一级）的调研、设计和第一版实现（字母文字那一层，代码已写、未编译）：Apple 规范里没有「音节」类型、只看 span 有没有切开词；各来源实际给到哪一级（AMLL 看贡献者、Apple 偶尔切、其余词级或行级，中日韩按字本身就是逐音节）；假切分的排除和整首判；新层 `subwordTiming` / `subword_timing` / 「逐音节时间」、合成时用名次靠后的逐音节来源细分逐字层、PipelineVersion 2；中文「补字」另做 |
| `22-exhaustive-search.md` | 换问法的补查轮一律跑满、补到就当场更新：播放器报 0 秒时补查轮按这一条录音补上曲长、不知道曲长 / ISRC 时得出的空结论不再进缓存；按 ISRC 问各商店和 Deezer 这一条录音的署名（出处 `isrc-recording`，别名轮最前）；首歌手变体、标题反查、按曲名反查署名在「有源缺着」时也跑、只问缺着的源；每一轮补到新候选就重新聚合、当场更新正在放的这首（首次解析、播到时重新合成、升级重试、手动重新匹配，一份撤销）；PipelineVersion 6；CoCo、Echo 两首单曲和罗马字署名合辑的案例 |
| `23-search-sheet-aggregation.md` | 搜索面板搜完自动聚合：多轮搜索正常搜完、有能用的候选时，把这一轮的全部候选（种子文件）交给引擎，按「重新自动匹配」的规矩聚合写回，不再联网、不用点「采用此候选」；手改过、导入的不动；种子的位置与校验、忙时等待、取消与撤销；CoCo 那首的案例 |
| `25-recording-and-roles.md` | 同一段人声被两家写成主唱和背景人声时不挂两遍、逐字时间给主唱行；合成时核对正文基准是不是正在放的那一份录音；电台开播等目录、Apple 搜索结果按录音排序；逐行 TTML 的行尾带进合成、被截短的句尾补齐（管线 8） |
| `26-second-voice.md` | 两个人同时各唱一句、另一位写在括号里的歌，认出来拆成两行、左右分开，被压扁的逐字按主句的节奏走；歌手或歌名带汉字的外文歌，烘在正文里的译文按「唱不唱得完」认出来，这种逐行歌词忽早忽晚时不当时间基准；填出来的行尾不再拿来补句尾；只是歌名里的 Live、Remix 标注对不上的来源，按时间轴复核、同一份录音就照常用；标题卡认各家的署名写法（管线 9） |
| `27-realtime-offset-consensus.md` | 开头几句校正：实时窗口带上一行做上下文（对早了的错从 45% 降到 8%）、加权簇 + 95% 置信区间 + 竞争簇、人声包络 × 歌词行拟合印证、不设 5 行上限一直看到歌词用完、出结论后再看 6 行核对改正；AutoMix「不是从头放起」门槛 1.5 → 4 s；`AUSoundIsolation` 评测后不换；JamendoLyrics 20 首上原来 36 对 / 4 错 / 20 没修正 → 60 / 0 / 0；§12 渐进校正：逐行更新的后验，第一行干净时先出、之后每行更新到稳定，首次修正从开唱后 14 s 降到 5.7 s(中位) |
| `28-call-and-response.md` | Love U2:中英混唱、按字母数判不成中文歌的，比对时也繁转简（逐字 45% → 100%）；正文基准写进括号、别家写成主唱的那一句，逐字取自那几家，主句晚于行首也不再被当成对错；只署一位歌手的一问一答（别家写成主唱、唱在自己的时段里）也拆成两边；投影时一位数按英文读法比（管线 10） |
| `29-model-download.md` | 对齐模型一键下载:不随 App 附带(三个模型压缩后 31 / 139 / 584 MB),放在本仓库的 release `audio-align-models-v1`(tag 不以 v 开头、不标 latest);App 里写死地址、大小和 sha256,下载后校验、解到暂存目录、核对 metadata 再换进模型目录;设置页逐个或全部下载,分离器自动一起排;断线续传、签名链接过期从头下;`package.py` 打包、`--audio-align install` 走同一条路 |
| `audio-align/models.md` | 对齐模型桌面调研与许可 |
| `audio-align/separation-capture-streaming.md` | 人声分离、采集、流式对齐调研 |
| `audio-align/eval-results.md` | 本地评测：JamendoLyrics 英文 / MIR-1K 中文 / GTSinger，结论与许可 |
| `audio-align/eval/` | 评测脚本与汇总结果存档（不含音频与歌词） |
| `audio-align/coreml-models.md` | Core ML 转换、一致性、各算力单元速度、安装布局 |
| `adaptive-shadow/` | 悬浮歌词阴影随背景自动调整的真机测试脚本、可读性台批量跑参和汇总脚本、标定数据（只有文字） |
| `repos/`、`edge-cases/` | 15 个参考仓库的逐个笔记与边缘情况笔记 |

模型转换管线在 `scripts/audio-align/`，可以重跑。

---

## 暂停时的进度（2026-11-29 晚）

用户要求先停下、保存进度。四条并行的工作都已停手：锁全部释放，没有还在跑的构建。各自停在哪、接着要做什么，写在对应文档末尾的「进度（暂停于 2026-11-29）」一节：

| 工作 | 文档 | 停在哪 |
|---|---|---|
| 歌词窗口左栏：封面、播放控件，可隐藏 | `11-window-player-pane.md` | 功能和登记都做完了，自测组 `lyrics-window-pane` 全过。过渡的缩放比刚改成按栏宽算，改完还没编译。 |
| 歌词窗口背景随音乐律动 | `12-backdrop-audio-pulse.md` | 代码、登记和自测组 `backdrop-pulse` 都做完了。`build.sh` 里 Info.plist 用途说明的英文还没跟着本地化目录改，全量自测因此多红 2 条。还没装机，真机律动也还没看。 |
| 悬浮歌词阴影随背景自动调整 | `13-overlay-adaptive-shadow.md` | 整条链路都做完了，可读性台三档全部 ≥ 3.0。真机背景截图还没做。 |
| 音频对齐：暂停、跳转、跨次补齐；开头几句偏移的记录、显示与沿用；完整逐字开关（默认关） | `10-audio-alignment.md` | 功能做完了，`audio-align` 自测（228 条）和引擎测试都过。最后一处回退还没编译；还差多首歌的模拟和真机数字。 |

**总原则（用户 2026-11-30 定）**：滚动歌词的所有参数，包括显示、动画、动效、时机，一律取调研里离 Apple Music 原版最近的那个值。

- 依据的远近：本机 Music.app 取证 > 原版 Lyrimuse 对着 macOS「音乐」截图拟合的值 > am-lyrics（逆向 Apple 网页版）> Lyricify-Backgrounds（逆向 iOS）> 其他各家。来源矛盾时，写明哪个离 macOS 原版更近。
- 原版有的必须先完整做出来，不能少做、不能削弱。我们自己的边界处理只能在这之上补充。
- 原版数值未知的，先用调研里最近的近似值，再拿「音乐」App 录屏校准。

**用户追加、尚未开始**：换行时机和「已选中、还没开唱」的行，都照 Apple Music 的做法来。

- 现在的问题：滚动时钟用的是 am-lyrics 那条公式，此刻 + 100 ms + clamp(间隔, 350, 500) ms。两句之间没有在唱的行时，锚停在上一句，所以最多只提前 0.6 s 起滚；间隔在 1–7 s 之间的歌，换行明显比 Apple Music 晚。
- 方向：
  - 逐字歌词恢复原版拟合 AM 的「唱完即滚」（`00-baseline.md` §2.5，`README.md` §3.4 的「AM（拟合）」那一行）；
  - 新增「已选中但还没开唱」状态，照 AM 参数名 `selectedUpcomingTextColor` / `selectedUpcomingBackgroundVocalsTextColor` 给单独的颜色：不糊、不缩小，比非当前行亮、比已唱的暗；开唱后从这个颜色扫到已唱色；
  - 窗口和悬浮歌词共用这一套。
- 数值只有名字没有值，要先在「音乐」App 里实测：用户放几首间隔不同、带 Apple 逐字歌词的歌，只录歌词页，逐帧量出这几样再定参数：
  - 上一句唱完到开始滚动隔多久，跟间隔有没有关系；
  - 逐行歌词怎么换行；
  - 间奏点从多长的间隔开始出现；
  - 三种状态的文字亮度。

接着做之前先编译一遍，跑全量 selftest（`TZ=Asia/Shanghai` 下排除时区那 3 条），然后装机。用户已经开了「录屏与系统录音」和「仅系统录音」两项权限。不过有一次重装之后，系统拒了窗口截图（提示未授权），需要再确认一下授权是不是还在。
