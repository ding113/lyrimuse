# aadishv/html-music 调研笔记

> **依据**：静态阅读提交 `4ef618ea2638a0c435d23f182f7aa10e30757ef6` 的全部自写源码（`app.ts`、`app2.ts`、`bundle.ts`、`utils.ts`、两个 HTML、`music-demo/` 全部文件），以及两份内置 JS 包里与场景有关的部分（`pixi2.min.js` 的滤镜和场景类）；没有运行、没有安装依赖。
>
> **标注**：【核实】对照代码确认；【推断】由代码推得但未运行；【未定】无法确定。
>
> **许可提醒**：本仓库**没有许可证**，以下内容只作学习参考。笔记只描述算法和参数，不摘录可直接复用的代码。

---

## 1. 基本信息

| 项 | 内容 |
|---|---|
| URL | https://github.com/aadishv/html-music |
| 完整 SHA | `4ef618ea2638a0c435d23f182f7aa10e30757ef6` |
| 最近提交 | 2025-11-02 11:37:17 −0800，作者 StarLight842，提交信息"made demo"。浅克隆里只有这 1 个提交 |
| 许可证 | **无**：没有 LICENSE/COPYING 文件，根目录 `package.json` 也没有 `license` 字段。`music-demo/package.json` 里的 `"license": "MIT"` 是 `vite-template-solid` 模板自带的字段（包名仍是模板名），不能当作对整个仓库的授权。按"保留所有权利"处理 |
| 内置第三方代码 | `pixi.min.js`：PixiJS v7.4.2，文件头保留了 MIT 声明。`pixi2.min.js`：一份**美化过的压缩包**，里面有 Pixi 内部实现、pixi-filters 的滤镜（上游为 MIT），以及一个用压缩名命名的场景类 `zh`，来源未知【推断：从某个线上站点的生产包里扒出来的】 |
| 对 GPL-3.0 的含义 | 自写代码不能复制；`zh` 更不能用（来源和授权都不明）。真要用 Pixi 的 Kawase、Twist 滤镜，应直接从上游 pixi-filters（MIT）取。算法思路和数值可以参考后独立实现 |
| 技术栈 | TypeScript；PixiJS 7.4.x + pixi-filters 5.3.0（Kawase/Twist/Adjustment 各 5.1.1）；根目录用 Bun。`music-demo/`：Solid.js 1.9 + Vite 7 + Tailwind 4 + Kobalte 0.13。另有原生 WebGL2 和 Canvas2D 的实验 |
| 规模 | 自写代码约 1.1k 行：`app.ts` 426 行（**全部被注释掉**）、`app2.ts` 186、`bundle.ts` 96、`utils.ts` 38、`music-demo/src` 约 350 行。内置 JS 23,765 行 + 12,191 行。两张测试封面：`breach.jpg`（640²）、`test.jpg`（600²） |
| 定位 | **不是** Apple Music 网页版的完整复刻，**也没有任何歌词代码**（在全部自写源码和 HTML 里 grep `lyric|ttml|karaoke|syllable`，只命中类名 `LyricsScene` 及其引用）。它是一次"复刻 Apple Music（网页版）歌词页动态背景"的个人实验：先自己从零写漩涡加模糊，再移植一个 Pixi 场景类，最后做了一个 Solid 演示面板，可以逐级开关滤镜、换封面 |

---

## 2. 渲染管线

仓库里有四个版本，全部只有背景。

| 版本 | 文件 | 状态 |
|---|---|---|
| A. 原生 WebGL2 多 pass | `app.ts` | 整个文件被注释掉；`index.html` 实际加载的就是它，所以首页只剩一层 CSS `backdrop-filter: blur(100px)` 的空 div（`index.html:34-42`） |
| B. Canvas2D CPU 着色器链 | `app2.ts` | 能跑的原型，在棋盘格上演示漩涡加模糊 |
| C. Pixi 移植版 | `bundle.ts`、`music-demo/src/LyricsScene.ts` | 作者整理过的版本 |
| D. 美化后的原始场景类 | `pixi2.min.js:12068-12187` 的 `zh` | 压缩命名，【推断】是 C 的蓝本 |

### 2.1 帧循环与时钟【核实】

- 全部用 Pixi ticker（基于 rAF）。
- 运动量按 `n = deltaMS / 33.333` 归一，即以 30fps 的一帧为单位。
- 版本 D 设了 `ticker.maxFPS = 15` 和 `powerPreference: "low-power"`（`pixi2.min.js:12074-12084`）。版本 C 没有限帧（默认 60fps），music-demo 版只保留了 `low-power`。

### 2.2 背景：版本 D（`zh`）【核实】

**层**：

- 舞台最底下是一块整屏**白色**矩形（`0xFFFFFF`，`:12078-12081`）。
- 上面是一个容器，放 4 张同一封面的精灵，锚点都在中心（`:12127-12145`）：

| 精灵 | 位置 | 边长（只按宽度 W 算） | 运动（每个 30fps 单位帧） |
|---|---|---|---|
| s0 | 屏幕中心 | 1.25W | 自转 +0.003 rad |
| s1 | (W/2.5, H/2.5) | 0.8W | 自转 −0.008 rad |
| s2 | 中心 + (W/4)·(cos 0.75θ₂, sin 0.75θ₂) | 0.5W | θ₂ −= 0.006，绕中心公转；自转角 = −θ₂ |
| s3 | 中心 + 0.05W + (W/4)·(cos 0.75θ₃, sin 0.75θ₃) | 0.25W | θ₃ += 0.004，公转；自转角 = −θ₃ |

  【推断】换算成角速度是 0.09 / 0.24 / 0.18 / 0.12 rad/s，自转周期约 70 / 26 / 35 / 52s；s2、s3 的公转周期约 47s 和 70s。

**滤镜链**（作用在整个容器上，顺序为先合成、再扭曲、再模糊、再调色，`:12146-12180`）：

1. **Twist**：`angle = −3.25 rad`、`radius = 900px`、中心在屏幕中心。像素离中心距离 d < r 时，旋转角为 `angle × ((r − d)/r)²`（着色器 `:9402-9457`）。中心最强，约 −186°，到 900px 处衰减到 0。
2. **五级 Kawase 模糊**：blur 依次为 5 / 10 / 20 / 40 / 80，quality 依次为 1 / 1 / 2 / 2 / 2。
   - 每一 pass 取 4 个对角样本、偏移 (k + 0.5)px 后平均（着色器 `:9267-9293`）。
   - 每个滤镜的 pass 偏移序列为 `[blur, blur − blur/quality, …]`（`:9295-9389`）。合计 8 个 pass：5；10；20, 10；40, 20；80, 40。
   - 【推断】等效高斯 σ ≈ √Σ(k + 0.5)² ≈ 104px（画布像素，忽略双线性插值带来的额外平滑）。
3. **饱和度**：类 `Oh` 保留了 AdjustmentFilter 的 JS 外形，但片元着色器被换成精简版（`:9503-9517`）：先去预乘，`rgb = mix(vec3(dot(rgb, (.2125, .7154, .0721))), rgb, 2.75)`，再预乘回去。也就是**饱和度 ×2.75 写死**，亮度权重与 Rec.709 相近。

**死代码**：另建了一块 5% 白的整屏矩形，但从未加入舞台（`:12176-12179`）。

**换封面**（`updateArtwork`，`:12088-12126`）：

- 先 `Texture.removeFromCache`，再新建 4 张精灵，**加在旧精灵上面**、全不透明，位置重置为初始布局。
- 取容器的前 4 个子节点作为旧精灵，每个单位帧 alpha −0.02，约 1.67s 后移除。
- 【推断】新精灵在上且不透明，所以新纹理一加载完，画面基本是硬切，旧层的淡出大部分被盖住；淡出主要掩盖纹理异步加载的空档。另外每次换封面都 `ticker.add` 一个新回调且从不移除，旧回调会一直跑（小泄漏）。

### 2.3 背景：版本 C（`bundle.ts` / `LyricsScene.ts`）【核实】

精灵布局和运动与 D 相同，只有两处小差别：自转角直接作为公转相位（`rotation × 0.75`），以及 s2、s3 的自转方向与公转一致。滤镜和其他差异：

| 项 | `bundle.ts` | `music-demo/src/LyricsScene.ts` |
|---|---|---|
| 模糊 | `BlurFilter(100, 10, 1, 15)`：按 Pixi v7 签名是 strength 100、quality 10、resolution 1、kernelSize 15（`bundle.ts:26-32`）；Kawase 版本被注释掉 | 五级 Kawase，与 D 相同（`LyricsScene.ts:32-38`） |
| Twist | −3.25 / 900 / 中心 | 同左 |
| 饱和度 | `AdjustmentFilter({saturation: 2.75})` | 同左 |
| 底色 | 透明（`backgroundAlpha: 0`），没有白底 | 同左 |
| 换封面 | 无 | `updateArtwork` 新建精灵并**复制旧精灵的变换**后整体替换：瞬切，没有淡入淡出（`:92-104`） |
| 其他 | — | `paused` 开关；`update()` 可以单独开关 Twist、每一级模糊、饱和度（`:81-91`），对应 `App.tsx` 的复选框；支持文件选择器换封面（`App.tsx:63-77`） |

### 2.4 背景：版本 A 和 B（实验）【核实】

**A：`app.ts`，整体被注释**

- 第一遍：100 个"粒子"，每个带 (x, y, θ)，沿朝向每帧移动 0.0005。朝向每帧转 0.001 rad，以 0.1% 的概率反向；跑出 [−2, 3] 就重生。每个粒子在自己位置叠一张按 θ 旋转、缩放 0.7 的封面，后画的覆盖先画的（`app.ts:103-153`）。
- 第二遍：3 个漩涡，中心随机落在 [0.125, 0.875]，半径 0.4，最大角度随机取 [0, π/2]，衰减 `(1 − r/R)²`（`:156-191`）。
- 两个模糊 pass 只是占位；x 方向那个实际做的是 `pow(rgb, 1.5) × 1.5`（`:224`）。
- `utils.ts` 有一个高斯核生成函数，只被注释代码引用。

**B：`app2.ts`，CPU 版**

- 500×500 的 10×10 棋盘格上叠 20 个随机漩涡：中心随机，半径 100–200，角度 `−90° × 滑块值 × (r/R)²`。注意这里越靠外扭得越多，与 Pixi 的 Twist 相反（`app2.ts:53-68`、`:121-125`）。
- 然后做可分离高斯，半径 30（σ = 30，61 个采样点）。注释原话大意："AI 自动补全的高斯模糊，我就不争了"（`:70-119`）。

### 2.5 其余条目

排版与分词、逐字填色、抬升、长音辉光、换行滚动、景深、间奏点、对唱/背景人声/译文/罗马音、对齐、交互：**不适用**，仓库没有歌词渲染。

**性能手段**【核实】：版本 D 限 15fps、`low-power` GPU；所有模糊都在全分辨率滤镜纹理上做（没有降采样）；运动全在 CPU 上更新精灵变换。

---

## 3. 歌词解析与处理

不适用：仓库没有任何歌词解析、来源、匹配或缓存代码。

---

## 4. 与 Apple Music 原生的接近程度

**"它在复刻 Apple Music 网页版背景"的证据**【推断，代码里没有直接写明】：

1. 作者给移植版起名 `LyricsScene`。被移植的 `zh` 用的是生产包式的压缩名（`Ti` = Application、`Lt` = Container、`Ot` = Sprite、`Me` = Graphics、`Ee` = KawaseBlurFilter、`hn` = TwistFilter、`Oh` = 精简饱和度滤镜、`N` = Texture）。它还带一个 `reduceMotionQuery` 字段和 15fps 限帧，更像产品代码，而不是玩具。
2. 同一套结构常量也出现在 AMLL 的 `PixiRenderer` 里（`amll-dev/applemusic-like-lyrics@4d8e0270e95c49cb061599de9d08ecf93c0147eb`，`packages/core/src/bg-render/pixi-renderer.ts:50-70`、`:136-143`）：第二张精灵在 (W/2.5, H/2.5)，尺寸 0.8 / 0.5 / 0.25，模糊级联 5 / 10 / 20 / 40 / 80。AMLL 里第一张是 √2 而不是 1.25，用的是 BlurFilter 而不是 Kawase，30fps 而不是 15fps。两者显然同源，但这份 AMLL 文件里也没有注明出处。

**与基准对照**（基准 = `00-baseline.md` §2.7）：

| 项 | AM 原生（基准） | html-music（版本 D） |
|---|---|---|
| 副本数与尺寸 | 3 份，半边长 1.4 / 0.7 / 0.7 | 4 份，边长 1.25W / 0.8W / 0.5W / 0.25W |
| 周期 | 240 / 140 / 180s | 约 26–70s，快得多 |
| 合成顺序 | 先叠后模糊 | 先叠后模糊，中间多一步全屏扭曲 |
| 调色 | 饱和度等矩阵 + 色表（Lyrimuse 为补偿合成顺序重新拟合过） | 只有饱和度 ×2.75 |
| 漩涡扭曲 | 基线未记录 | 有，−3.25 rad / 900px |
| 帧率 | — | 15fps |

**评分：2/5**。只有背景，而且复刻的目标【推断】是 Apple Music **网页版**的 Pixi 实现，不是 macOS/iOS 原生；原生的结构是 3 份副本加网格形变（见 `WXRIW__Lyricify-Backgrounds.md`）。没有任何歌词效果。如果只论"像 AM 网页版背景"，假设来源推断成立，可以到 3–4 分。

---

## 5. 与 Lyrimuse 现有管线的对比

只有背景可比（Lyrimuse 侧见 `00-baseline.md` §2.7）：

| 项 | Lyrimuse `AMBackdrop` | html-music（版本 D） |
|---|---|---|
| 源图 | 128² 烘焙 | 原图直接作纹理，没有降采样 |
| 层 | 3 份，各自先模糊好 | 4 张精灵，整体后模糊 |
| 运动 | CA 离散关键帧，每秒 10 档；周期 240 / 140 / 180s | 每帧 CPU 更新（≤15fps）；周期约 26–70s，带公转 |
| 形变 | 无 | 全屏 Twist |
| 模糊 | 烘焙时 CIGaussianBlur，σ = 120pt（按参考宽度 1100pt 折算） | 运行时五级 Kawase，等效 σ ≈ 104px【推断】 |
| 调色 | 色彩矩阵（饱和度 ×2.3、对比度 ×1.07、混入 10% 白、压暗）+ 17³ 色表 | 饱和度 ×2.75 |
| 底色 | `CIAreaAverage` 均色 | 白色 |
| 换歌 | 0.5s 交叉淡入，新层从自己的相位起转 | 新层盖在上面，旧层 1.67s 淡出 |
| 省电 | 每秒 10 档离散旋转；暂停/不可见时冻结 | 15fps 限帧；不冻结 |

两者都选择了"背景低帧率也看不出来"的取舍：Lyrimuse 每秒 10 档，html-music 版本 D 为 15fps。

---

## 6. 可移植性

**代码**：不可移植。没有许可证；`zh` 来源不明，风险更高。

**思路**（自己用 Metal 重写，不参照其代码）：

| 思路 | 价值 | 工作量 |
|---|---|---|
| 模糊前先做一次全屏漩涡（Twist），让几张旋转副本的边界变成有机的旋涡 | Lyricify 的 iOS 版用网格形变达到类似目的，二选一 | 约 0.5 人日 |
| 多级 Kawase 链（每级 4 个样本）代替大半径高斯 | 每像素开销低；Metal 上也可以直接用 MPS 高斯 | 约 0.5 人日 |
| 模糊后再统一提饱和度 | 与"先叠后模糊"配套 | 很小 |
| 背景低帧率（15fps）、`low-power` GPU | 省电思路 | 很小 |

**结论**：对 Lyrimuse 的价值主要是"另一条 AM（网页版）背景配方"的对照参考，不是移植来源。

---

## 7. 关键代码索引

permalink 前缀：`https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/`

| 内容 | 位置 | permalink |
|---|---|---|
| Pixi 移植版场景（BlurFilter 版） | `bundle.ts:9` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/bundle.ts#L9 |
| 滤镜参数（Twist / Blur / 饱和度） | `bundle.ts:26` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/bundle.ts#L26 |
| 精灵运动 | `bundle.ts:46` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/bundle.ts#L46 |
| 精灵布局 | `bundle.ts:73` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/bundle.ts#L73 |
| Solid 版场景（Kawase 链） | `music-demo/src/LyricsScene.ts:32` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/music-demo/src/LyricsScene.ts#L32 |
| 逐级开关 | `music-demo/src/LyricsScene.ts:81` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/music-demo/src/LyricsScene.ts#L81 |
| 换封面（瞬切） | `music-demo/src/LyricsScene.ts:92` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/music-demo/src/LyricsScene.ts#L92 |
| 控制面板 | `music-demo/src/App.tsx:51` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/music-demo/src/App.tsx#L51 |
| Kawase 片元着色器 | `pixi2.min.js:9267` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/pixi2.min.js#L9267 |
| KawaseBlurFilter（偏移序列） | `pixi2.min.js:9295` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/pixi2.min.js#L9295 |
| Twist 片元着色器 | `pixi2.min.js:9402` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/pixi2.min.js#L9402 |
| 写死 2.75 的饱和度着色器 | `pixi2.min.js:9512` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/pixi2.min.js#L9512 |
| 场景类 `zh` | `pixi2.min.js:12068` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/pixi2.min.js#L12068 |
| 限 15fps | `pixi2.min.js:12084` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/pixi2.min.js#L12084 |
| 换封面淡出（−0.02/帧） | `pixi2.min.js:12103` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/pixi2.min.js#L12103 |
| 模糊级联参数 | `pixi2.min.js:12159` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/pixi2.min.js#L12159 |
| Twist 参数 | `pixi2.min.js:12170` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/pixi2.min.js#L12170 |
| 滤镜顺序 | `pixi2.min.js:12175` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/pixi2.min.js#L12175 |
| WebGL 实验（注释代码） | `app.ts:103` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/app.ts#L103 |
| Canvas2D 漩涡与模糊 | `app2.ts:53` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/app2.ts#L53 |
| 首页的 CSS backdrop 模糊 | `index.html:34` | https://github.com/aadishv/html-music/blob/4ef618ea2638a0c435d23f182f7aa10e30757ef6/index.html#L34 |
| 交叉参照：AMLL PixiRenderer 同构常量 | AMLL `packages/core/src/bg-render/pixi-renderer.ts:136` | https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/bg-render/pixi-renderer.ts#L136 |

---

## 未能确定

- `zh` 的真实来源。代码和提交信息都没有提到 Apple；"来自 music.apple.com"只是基于命名风格和 AMLL 同构常量的推断。
- Apple Music 网页版当前是否仍是这套实现（未联网核对）。
- 实际观感（没有运行）。
- 仓库作者 aadishv 与提交者 StarLight842 的关系。
