# WXRIW/Lyricify-Backgrounds 调研笔记

> **依据**：静态阅读提交 `cbef8a667c02a01707c78c7e76dc67d65cf161ed`，没有构建、没有运行。
> - 逐行读过：两份 HLSL、网格生成、WinUI 版 iOS 渲染器、音频频谱分析、契约与设置、WinUI 会话和交换链呈现器。
> - 用 diff 核对过：Classic 渲染器和 WPF 渲染器与 WinUI iOS 版的差异；两份网格文件除命名空间外完全相同。
> - 浏览过：宿主、Catalog、Demo、测试。
>
> **标注**：【核实】对照代码确认；【推断】由代码推得但未运行；【未定】无法确定。
>
> **简写**：
> - `IosHLSL` = `Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Resources/AppleMusicIosBackground.hlsl`
> - `ClsHLSL` = `Lyricify.Backgrounds.AppleMusicInspired.IosClassic.Shared/Resources/AppleMusicIosClassicBackground.hlsl`
> - `Mesh` = `Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Rendering/AppleMusicIosMesh.cs`
> - `R` = `Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs`
> - `CR` = `Lyricify.Backgrounds.AppleMusicInspired.IosClassic.WinUI/AppleMusicIosClassicRenderer.cs`
> - `SA` = `Lyricify.Backgrounds.AppleMusicInspired.Windows/Rendering/AppleMusicSpectrumAnalysis.cs`
> - 基准 = `00-baseline.md` §2.7 记录的 AM 背景和 Lyrimuse `AMBackdrop`
>
> 本仓库**没有歌词**：只有背景渲染器。

---

## 1. 基本信息

| 项 | 内容 |
|---|---|
| URL | https://github.com/WXRIW/Lyricify-Backgrounds |
| 完整 SHA | `cbef8a667c02a01707c78c7e76dc67d65cf161ed` |
| 最近提交 | 2026-09-29 00:08:52 +0800，XY Wang，"fix(build): use TargetFrameworks for Desktop Bridge packaging"。浅克隆只看得到这 1 个提交 |
| 许可证 | Apache-2.0（`LICENSE.txt`，标准全文）。没有 NOTICE 文件，源文件也没有版权头 |
| 对 GPL-3.0 的含义 | Apache-2.0 可以单向并入 GPL-3.0 项目。义务：<br>1. 随附 Apache-2.0 许可全文和署名；<br>2. 在改动过的文件里醒目注明"已修改"（§4(b)）；<br>3. 适用其专利授权条款，以及对发起专利诉讼者的终止条款。<br>没有 NOTICE 需要转载。<br>另见 §6 的数据来源风险 |
| 技术栈 | C#：WPF 面向 .NET 6；WinUI 3 / Windows App SDK 1.8 面向 .NET 8；契约用 netstandard2.0/2.1。HLSL Shader Model 5.0，运行时用 `d3dcompiler_47` 的 `D3DCompile` 编译（`ENABLE_STRICTNESS` + `OPTIMIZATION_LEVEL3`）。Direct3D 11 通过 Vortice 3.2.0 调用。音频用 NAudio.Wasapi 2.2.1 做 loopback 采集 |
| 规模 | 约 15.1k 行（含 csproj/xaml）。核心：两份 HLSL 各约 385 行；网格 490 行 ×2（相同）；WinUI 渲染器 1706 / 1687 行；WPF 渲染器 1982 / 1967 行；频谱分析 1247 行。四个渲染器文件大体是同一份代码的复制 |
| 定位 | 给 Lyricify（Windows 歌词软件）用的可复用动态背景库，通过稳定 ID 枚举和创建背景。现有两个背景："Apple Music Inspired · iOS"（现代版）和"· iOS Classic"（基于 iOS 13） |

---

## 2. 渲染管线

### 2.0 背景目录【核实】

| ID | 显示名 | 框架 | 音频响应 | 默认网格（控制点 / 细分级数） |
|---|---|---|---|---|
| `lyricify.backgrounds.apple-music-inspired.ios` | Apple Music Inspired · iOS | WPF、WinUI | 有（低频脉冲，`BassPulseScale` 默认 1） | 竖屏 6 / 2，横屏 9 / 2 |
| `lyricify.backgrounds.apple-music-inspired.ios-classic` | Apple Music Inspired · iOS Classic | WPF、WinUI | 无（`BassPulseScale` 默认 0，代码里也不采集） | 6 / 3，横竖屏都用竖屏网格 |

### 2.1 架构【核实】

```
契约       Lyricify.Backgrounds                 IBackgroundProvider / IBackgroundSession / BackgroundState / BackgroundArtwork
配置       *.AppleMusicInspired.Ios(Classic)    Settings + Provider（ID、显示名、默认设置）
共享资源   *.Ios(Classic).Shared                HLSL（嵌入资源）+ 网格生成
Windows    *.AppleMusicInspired.Windows         图片解码 + WASAPI 频谱分析
渲染器     *.Ios(Classic).WinUI / .Wpf           D3D11 渲染器 + 会话 + Factory
宿主       Hosting.Win32 / .Wpf / .WinUI        交换链呈现、独立 HWND、Catalog
```

- `BackgroundState` 有五个字段：`IsPlaying`、`IsVertical`、`IsLightTheme`、`IsBehindLyrics`、`IsVisible`（`BackgroundContracts.cs:30-39`）。
- 设置项（`AppleMusicIosBackground.cs:3-17`）：

  | 设置 | 默认 | 含义 |
  |---|---|---|
  | `FrameRateLimit` | −1 | −1 = 60fps；0 = 静态；>0 = 封顶 |
  | `RenderScale` | 1 | 渲染分辨率倍数，0.125–1 |
  | `RotationScale` | 1 | 转速倍数 |
  | `BassPulseScale` | 1（Classic 0） | 低频脉冲强度 |
  | `BlurScale` | 1 | 模糊半径倍数 |
  | `Portrait/Landscape ControlPointCount`、`SubdivisionLevels` | −1 | −1 = 用默认值 |

  Demo 里滑块范围：`RotationScale`、`BlurScale`、`BassPulseScale` 都是 0–10。

### 2.2 帧循环与时钟【核实】

**驱动**：

- WinUI：挂 `CompositionTarget.Rendering`，跑在 UI 线程（`AppleMusicIosSession.cs:187-211`）。
- WPF：默认放进 `IndependentWpfBackgroundHost`：独立 STA 线程，有自己的 Dispatcher 和一个从属 HWND（`WS_EX_TOOLWINDOW | NOACTIVATE | NOREDIRECTIONBITMAP`），用 DirectComposition 交换链呈现，每 50ms 同步一次窗口位置（`IndependentWpfBackgroundHost.cs:72-78`、`:248`）。也可以退回到 `D3DImage`（D3D9Ex 共享纹理）。

**每帧 `Render()`**（`R:455-505`）：

1. 不可见、未激活或正在重建时直接返回。
2. 按帧率上限节流：`FrameRateLimit` −1 → 60fps，0 → 静态（只在被强制时画一帧，没有过渡，不采音频），>0 → 封顶（`R:158-163`）。
3. `RenderFrame()`。
4. 用事件查询加 `Thread.Yield` 自旋，等 GPU 画完（`R:1377-1400`）。
5. `CopyResource` 到交换链后台缓冲，`Present(1)`（垂直同步）。

**时间**：用 `Stopwatch`，从 `Initialize()` 开始计时，到 `Dispose()` 才停。**暂停播放不会冻结旋转**，只会关掉低频脉冲；窗口不可见时不渲染，但时钟照走，重新可见时直接跳到当前时刻（`R:437`、`R:1700`）。

### 2.3 iOS 版：每帧的 pass 结构【核实】（`R:531-631`）

```
① 旋转 pass   → RGBA16F 背景面（输出尺寸 ÷ ≈7.53）
    清黑 → 铺一张 aspect-fill 的封面 → 实例化画 3 个旋转层（不透明，后画覆盖先画）
    这一步里对新旧封面做逐像素交叉溶解
② 横向模糊    → RGBA16F（77 对双线性采样 + 中心，零边界采样，保留覆盖率 alpha）
③ 纵向模糊    → RGBA16F（再除以覆盖率 alpha 归一）
   （歌词模式切换期间，①–③ 跑两遍：普通模式一遍、歌词模式一遍）
④ 合成 pass   → BGRA8 全分辨率输出
    普通模式：全屏材质
    歌词模式：全屏材质打底，上面再画形变网格
    切换中：两种都画，按 LyricsModeMix 插值
⑤ 复制到交换链，Present
```

**合成顺序是"先叠后模糊"**，每一帧都在 GPU 上重做。基准里记录的 AM 做法就是这样；Lyrimuse 的 `AMBackdrop` 则是先模糊再交给 CA 叠。

### 2.4 旋转层（iOS）【核实】（`IosHLSL:49-120`）

每层是一个 [−1, 1]² 的四边形，用 `SV_InstanceID` 区分：

| 实例 | 缩放（半边长） | 平移（NDC） | 自转周期 | 方向 | 额外 |
|---|---|---|---|---|---|
| 0 | 1.4 | (0, 0) | 120s | 逆时针 | — |
| 1 | 0.7 | (−0.25, 0.15) | 70s | 逆时针 | 独立 |
| 2 | 0.7 | (0.7, 0.7) | 90s | 逆时针 | 再随实例 0 的角度（120s）绕视图中心公转 |

**变换顺序**：自转 → 缩放 → 平移 → `ViewScale` → （仅实例 2）父级旋转 → 乘 `ImageScale()`（低频脉冲）。

- `ViewScale` 让方块按长边铺满：宽屏为 `(1, W/H)`，竖屏为 `(H/W, 1)`（`R:536-539`）。于是实例 0 是一个边长 1.4 × 长边的正方形。
- 角度 = `Time × RotationScale × 2π / 周期`。
- 【推断】父级旋转放在 `ViewScale` 之后，是在 NDC 空间里转的。视图不是正方形时，实例 2 的公转轨迹在像素空间里是椭圆，层本身也会被斜切。代码注释明确说这个顺序是有意为之（`IosHLSL:99-102`）。
- 实例 0 下面先铺一张 aspect-fill 的封面，用来填补旋转时露出的空隙（`ArtworkFillVertex`，`IosHLSL:168-176`；`R:764-766`）。

### 2.5 模糊【核实】

**核**（`IosHLSL:178-255`）：

- 归一化的 σ = 42.5 高斯（中心权重 0.009389731878），拆成 77 个"成对双线性"采样，偏移从 1.4998 到 153。每个方向每像素采 1 + 2×77 = 155 次。
- 用零边界采样器（`Border`，颜色 (0,0,0,0)）。横向 pass 保留累积覆盖率 alpha，纵向 pass 做 `rgb /= max(a, 1/65535)` 归一。图像边缘因此像是延伸出去的，不会变暗。

**半径**（`R:640-650`）：

- 目标输出 σ = `σ_mode × 4 × BlurScale × RenderScale`（物理像素）。歌词模式 σ_mode = 42.5，普通模式 = 80。
- 着色器里的步长 `BlurScale_uniform = 目标 σ × 背景面宽 / (输出宽 × 42.5)`。

**背景面尺寸**（`R:1107-1117`）：`降采样倍数 = 4 × max(1, max(42.5, 80)/42.5 × BlurScale)`，默认 ≈7.53。按最大的 σ 定，保证 σ=80 时核的步长正好是 1 个像素、采样之间没有缝。

**例**（1920×1080 物理像素，默认设置）【推断，按公式计算】：

| 项 | 歌词模式 | 普通模式 |
|---|---|---|
| 背景面 | 255×143 | 255×143 |
| 输出 σ | 170px | 320px |

注意 σ 是**固定的物理像素**：不随视图尺寸缩放，也不乘显示缩放。2× 屏上歌词模式只相当于 85pt。基准里 Lyrimuse 的做法是按宽度折算（σ = 120pt @ 1100pt）。

### 2.6 材质（调色）【核实】（`IosHLSL:122-150`、`:312-331`）

依次执行：

1. `ApplySaturation(c, 1.4)`：标准饱和度矩阵，亮度权重为 Rec.709 的 0.2126 / 0.7152 / 0.0722。
2. `clamp(c, −0.752941, 1.25098)`。这两个数正好是 −192/255 和 319/255。
3. `ApplySaturation(c, 0.70)`。
4. `lerp(c, 0, BlackScrimAlpha)`：暗色主题 0.4、亮色主题 1/3（`R:33-34`、`R:566-568`）。
5. 抖动：`frac(52.9829189 × frac(dot(像素坐标, (0.06711056, 0.00583715)))) − 0.5`（交错梯度噪声），乘 `1/255`，即 ±0.5 LSB，用来防止 BGRA8 出现色带。
6. `clamp(c, 0.07, 0.97)`：输出永远不到纯黑、纯白。

普通模式和歌词模式都套这一整套。其中第 1–3 步的净效果约是饱和度 ×0.98，但中间那一下钳制会把提饱和后溢出的高饱和色压回来。

**色彩空间**：纹理全是 `B8G8R8A8_UNorm`（不是 `_SRGB`），所有运算都在 gamma 编码空间里做。

### 2.7 网格形变（"pinch"，仅歌词模式）【核实】

**预设**（`Mesh:25-59`、`:303-472`）：

| 方向 | 预设数 | 控制点 | From / To |
|---|---|---|---|
| 竖屏 | 4 个，5 个槽位（第 2、3 槽都映射到预设 2，所以它的概率翻倍） | 6×6，坐标大致在 [0, 1]，有的超出（−0.38…1.59） | From 和 To 都是扭曲过的，只有少数内部控制点不同 |
| 横屏 | 5 个 | 9×9 | From 是规则格子，To 是扭曲后的格子 |

- 渲染器构造时用 `System.Random` 随机挑选预设，宿主也可以用 `presetSlot` 固定。
- 可以按设置把控制点重采样成别的数量（双线性）。

**细分**（`Mesh:194-289`）：结构化网格上的 Catmull–Clark：角点不动；边界按 1/8、6/8、1/8；内部点按 `(F + 2R + P) / 4`。每细分一级，边长点数 n → 2n − 1。【推断】默认顶点数：竖屏 21×21 = 441 个、800 个三角形；横屏 33×33 = 1089 个、2048 个三角形。

**动画**（`IosHLSL:293-310`）：

- `phase = acos(sin(πt/5)) / π`：周期 10s、在 [0, 1] 之间往返的三角波。
- `mix = smoothstep(phase)`，顶点位置 = `lerp(From, To, mix)`。
- 纹理坐标 = `uv × s + (1 − s)/2`。iOS 竖屏 s = 1；横屏 s = 0.8，即只取中间 80%（`R:540-554`）。
- 网格采样的是已经模糊好的背景面，所以形变扭曲的是模糊后的画面。

**合成**（`R:791-824`）：先画一张未形变的全屏材质，再把网格画在上面，填补网格露出的空隙。切换期间，普通模式那一份按网格的屏幕坐标采样（不跟着形变），歌词模式那一份按网格纹理坐标采样，两者再插值（`IosHLSL:355-385`）。

### 2.8 封面处理（取色）【核实】（`R:1563-1646`）

- **没有任何取色**：不算均色，不提调色板，不用 LUT。封面本身就是纹理。
- 像素数超过 100,000 时，按长边 300px 等比缩小；用 GDI+ `DrawImage`，没有显式设置插值方式。转成 32bpp ARGB，上传为 `B8G8R8A8_UNorm`，只有 1 级 mip。
- 背景面本来就只有约 255px 宽，300px 的源图足够。

### 2.9 换歌过渡【核实】（`R:337-375`、`R:714-732`、`IosHLSL:152-158`）

- `TextureTransitionMix` 在 0.5s 内从 0 **线性**走到 1。
- 旋转 pass 在同一 UV 上分别采样新旧两张封面，再 `lerp(旧, 新, mix)`。也就是在模糊之前、同一套几何和相位下做逐像素溶解：画面一直在转，不会跳相位，也不用把整套渲染跑两遍。
- 过渡结束后释放旧纹理。
- 边界情况：
  - 第一张封面：没有旧封面，直接出现，不淡入。
  - 过渡中途又来一张：旧封面被替换成当时的"新"封面，计时归零，正在进行的混合被丢弃。【推断】会有一次可见的跳变。
  - WinUI 会话每次设封面都生成一个新 GUID 当 trackId，所以同一张图重设也会再淡一次（`AppleMusicIosSession.cs:169`）。
  - `FrameRateLimit = 0` 时没有过渡。
- 切换明暗主题：WinUI 会话直接重建渲染器（`AppleMusicIosSession.cs:90-94`），没有过渡；除非宿主固定了预设，否则会重新随机一个网格预设。

### 2.10 歌词模式切换【核实】（`R:283-313`、`R:652-707`）

- `SetIsBehindLyrics` 触发 0.25s 的过渡。曲线是 `cubic-bezier(0.42, 0, 0.58, 1)`：用 12 次二分求出参数，再取 `smoothstep`，正好是这条曲线的 y 值。
- 模糊 σ 在 80（普通）和 42.5（歌词）之间插值；过渡期间两份背景面都要渲染，开销翻倍。
- 歌词模式 = 更小的模糊 + 网格形变 + 低频脉冲。【推断】对应 AM 里"打开歌词"前后的背景差别。

### 2.11 低频脉冲（音频响应，仅 iOS 版）【核实】

**采集**（`SA:18-67`、`:504-579`、`:1022-1065`）：

- WASAPI loopback，缓冲 10ms，默认取默认输出设备，宿主也可以指定 endpoint id。默认设备变化时自动重开。
- 混成单声道；每秒出 120 次分析结果。

**三路检测器**：

1. 双二阶滤波器包络：低频 25–190Hz 对比参考频段 190–760Hz；起音 6ms、释放 45ms（`SA:1093-1181`）。
2. 2048 点汉宁窗 FFT。
3. 4096 点汉宁窗 FFT。

**频段**：LowBass 30–105、BassNote 75–155、UpperBass 145–210Hz；参考频段 155–380Hz（×2.3）和 380–760Hz（×1.6）（`SA:63-67`、`:696-728`）。

**单路响应**（`SA:730-815`）：

```
response = level × confidence × (0.1 + 0.9 × transient)
```

- `level`：低频电平从 −50dB 到 −18dB 映射到 0–1。
- `confidence`：低频相对参考频段的优势（0–8dB）；或者急剧起音（每帧上升 7–14dB、电平 ≥ −45dB、90ms 释放），乘 0.9 的加成。
- `transient`：相对慢基线的上升量（1.2–7dB）；慢基线的起音时间常数 1.1s、释放 0.16s。

**合并与确认**（`SA:624-633`、`:817-852`）：三路取最大值。若一路 ≥0.72 且另一路 ≥0.32，立即触发；否则取最近三次的中位数（三取二确认）。结果按宿主给的设备延迟推迟发布。

**渲染侧**（`SA:304-384`）：

1. 最近 4 次结果按 0.1 / 0.2 / 0.3 / 0.4 加权。
2. 目标值按 (0.98, 0.99, 0.999) 逐帧衰减，当前值每帧向目标追 50%。
3. 过 smootherstep（6x⁵ − 15x⁴ + 10x³）。
4. 两条通道按 9:1 混合。
5. `scale = 1 + 0.33 × p² × BassPulseScale`。

只在 `IsPlaying` 且最新结果不超过 0.25s 时生效。这个缩放作用在三个旋转层整体上，以视图中心为原点，只用于歌词模式的背景面。

### 2.12 Classic 版（iOS 13）与 iOS 版的差异【核实】

| 项 | iOS | Classic |
|---|---|---|
| 层缩放 | 1.4 / 0.7 / 0.7 | 三层都是 1.8（`ClsHLSL:73-76`） |
| 层平移 | (0,0) / (−0.25, 0.15) / (0.7, 0.7) | (0,0) / (−0.5, 0.7)×1.8 / (−0.95, −0.7)×1.8（`ClsHLSL:60-71`） |
| 周期 | 120 / 70 / 90s | 120 / 90 / 70s |
| 旋转与嵌套 | 逆时针；实例 2 随实例 0 公转 | 顺时针；实例 1 再按同一角度转一次（嵌套）（`ClsHLSL:98-120`） |
| `ViewScale` | 按长边铺满 | `(−(a<1 ? 1/a : 1), a)`（`CR:531-533`）：x 取负，即左右镜像。【推断】竖屏下层会被横向拉伸成非正方形；镜像也让屏幕上看到的转向反过来 |
| 封面底图 | 有 | 无（1.8 倍的层足以盖满） |
| 预模糊调色 | 无 | 旋转 pass 里先提饱和度 ×1.3（`ClsHLSL:156-164`） |
| 亮度权重 | Rec.709 | fp16 化的 0.300048828125 / 0.58984375 / 0.1099853515625（`ClsHLSL:123-130`） |
| 模糊 | 42.5 / 80 → 输出 170 / 320px | 固定 40 → 输出 160px（`CR:543`） |
| 普通模式材质 | 套完整材质 | 不再处理 |
| 歌词模式材质 | 同上 | `min(饱和度×2.0, 0.998046875)` → ×0.75（25% 黑）→ 亮色主题 +0.08；暗色主题 ×0.9 + 0.10 − 0.20（`ClsHLSL:132-144`） |
| 输出 | 抖动 + 钳制到 0.07–0.97 | 钳制到 0–1，无抖动 |
| 网格 | 竖屏 6 / 2，横屏 9 / 2 | 永远用竖屏预设，6 / 3，即 41×41 = 1681 个顶点（测试断言，`Tests.Wpf/WpfBackgroundCatalogTests.cs:153-171`） |
| 纹理裁切 | 竖屏 1.0，横屏 0.8 | 一律 0.8 |
| 网格缓动 | smoothstep | `3(1−p)²p·0.18 + 3(1−p)p²·0.82 + p³`（`ClsHLSL:299-310`） |
| 音频 | 有 | 无 |
| 死参数 | — | cbuffer 里有 `BlackScrimAlpha`，但 Classic 着色器没用到 |

### 2.13 性能手段【核实】

- 模糊在约 1/7.5 分辨率的 RGBA16F 面上做，只有最终输出是全分辨率 BGRA8。
- 60fps 封顶，可调低；`FrameRateLimit = 0` 时变成静态图，只在状态变化时重画。`RenderScale` 可在 0.125–1 之间调。
- 不可见时完全不渲染。网格缓冲只在方向变化或网格设置变化时重建。封面最大 300px，单级 mip。
- 两份背景面只在 0.25s 的模式切换期间同时渲染；旧封面纹理在 0.5s 过渡结束后立即释放。
- WPF 路径在独立线程渲染，UI 线程卡顿不会拖累背景。
- 设备丢失时整套资源重建。
- 代价：每帧 CPU 自旋等 GPU 完成，再复制到交换链。

### 2.14 歌词相关条目

不适用：仓库没有歌词渲染，也就没有排版、逐字填色、抬升、滚动、景深、间奏点、对唱等内容。

---

## 3. 歌词解析与处理

不适用：仓库没有歌词。

---

## 4. 与 Apple Music 原生的接近程度

**证据**：

- 【核实】README 和背景名都写明是"Apple Music Inspired"，分为现代版和 iOS 13 版。
- 【核实】测试把这些常量钉死在着色器里（`Tests.Wpf/WpfBackgroundCatalogTests.cs:153-211`）：
  - iOS 版：`return 1.4;`、`return 0.7;`、`clamp(color, -0.752941, 1.25098)`、`clamp(color, 0.07, 0.97)`；
  - Classic 版：`return 1.8;`、周期 90 / 70、饱和度 1.3 和 2.0、`× 0.75`、缓动系数 0.18 / 0.82、输出钳制 0–1，以及 6×6 网格加 3 级细分。
- 【推断】常量的形态像是从 Apple 的实现里提取出来的，而不是目测调出来的：
  - 亮度权重是 fp16 化的 0.3 / 0.59 / 0.11；
  - 钳制值以 1/255 为单位；
  - 有成套的网格控制点（竖屏 4 套、横屏 5 套），还有"5 个槽位映射 4 个预设"这种细节。
- 【核实】与 Lyrimuse 拟合的 AM 结构高度吻合：3 份副本、半边长 1.4 / 0.7 / 0.7、第三份随第一份绕中心公转、先叠后模糊。这与 `00-baseline.md` §2.7 的描述一致。

**与基准对照**：

| 项 | 基准（Lyrimuse 记录的 AM / 现行 `AMBackdrop`） | Lyricify iOS | 判断 |
|---|---|---|---|
| 副本结构 | 3 份，1.4 / 0.7 / 0.7，第三份随第一份公转 | 相同 | 一致 |
| 周期 | 240 / 140 / 180s | 120 / 70 / 90s（`RotationScale = 1`） | 比例都是 12:7:9，**绝对值正好差 2 倍**，需要录屏核对【未定】 |
| 合成顺序 | AM：先叠后模糊；Lyrimuse：先模糊后叠 | 先叠后模糊，每帧做 | 与 AM 一致 |
| 源图 | 128² | 长边 ≤300px | 无关紧要 |
| 模糊 | σ = 120pt（按 1100pt 参考宽度折算） | σ = 170px（歌词）/ 320px（普通），固定物理像素 | 量级接近，缩放规则不同 |
| 调色 | Lyrimuse 为补偿"先模糊后叠"拟合出：饱和度 ×2.3、对比度 ×1.07、混入 10% 白、色表 | 饱和度 1.4 → 钳制 → 0.7 → 黑罩 0.4 → 钳制到 0.07–0.97 | 两者针对的合成顺序不同，不能直接比；Lyricify 这套更像原始做法【推断】 |
| 底色 | 均色 | aspect-fill 封面 | 不同 |
| 网格形变 | 基准未记录 | 歌词模式下 10s 周期的形变 | AM 是否有：【推断】有（iOS 的歌词背景会"流动"），macOS 版未核实 |
| 暂停 | Lyrimuse 冻结 | 不冻结 | AM 行为【未定】 |
| 换歌 | 0.5s 交叉淡入，新层从新相位起转 | 0.5s 线性纹理溶解，相位连续 | AM 行为【未定】 |

**哪个最接近 AM 动态背景**：**iOS 现代版**。结构与 Lyrimuse 拟合的 AM 证据一致，还多了网格形变和低频脉冲。Classic 是 iOS 13 的老样式：层更大（1.8），转向和嵌套关系也不同，不是 macOS Music 现在的样子。

**评分：4/5**。结构、合成顺序和材质都高度可信，网格数据成套。扣一分是因为：

- 周期和 Lyrimuse 的记录差 2 倍，谁对还要靠录屏判定；
- 模糊用固定物理像素，在 macOS 的 2× 屏上会偏小；
- 不冻结、不淡入等细节没有 AM 实测佐证；
- 来源无法核实。

---

## 5. 与 Lyrimuse 现有管线的对比

只有背景可比（Lyrimuse 侧见 `00-baseline.md` §2.7）：

| 项 | Lyrimuse `AMBackdrop` | Lyricify iOS |
|---|---|---|
| 计算时机 | 每次换封面在后台烘焙一次，运行时不跑滤镜 | 每帧在 GPU 上旋转、模糊、调色 |
| 合成顺序 | 每份先模糊，再交给 CA 转动 | 先叠后模糊 |
| 旋转 | `transform.rotation.z` 离散关键帧，每秒 10 档 | 每帧连续，≤60fps |
| 起始相位 | `FNV1a("歌手|歌名") % 5040`，同一首歌每次一样 | 渲染器初始化时从 0 开始 |
| 暂停 / 不可见 | `speed = 0` 加 `timeOffset` 冻结，恢复后接着转 | 不冻结；不可见时不渲染，时钟照走 |
| 模糊 | `CIGaussianBlur`，σ = 120pt @ 1100pt | 155 次采样的可分离高斯，在 ÷7.5 分辨率上做；σ = 170 / 320 物理像素 |
| 调色 | `CIColorMatrix` + 17³ `CIColorCube` 压红蓝高饱和 | 饱和度 1.4 → 钳制 → 0.7 → 黑罩 → 钳制到 0.07–0.97 → 抖动 |
| 底色 | `CIAreaAverage` 均色 | aspect-fill 封面 |
| 网格形变 | 无 | 歌词模式有 |
| 音频 | 无 | 低频脉冲 |
| 换歌 | SwiftUI 子树 0.5s easeInOut 交叉淡入，新层新相位；封面暂空时保留旧背景 1.5s；快速切歌时取消烘焙 | 0.5s 线性纹理溶解，相位连续；第一张不淡入 |
| 明暗主题 | — | 黑罩 0.4 / 0.333；切换时重建渲染器 |

---

## 6. 可移植性

### 6.1 HLSL → Metal Shading Language 映射

两份着色器都可以**近乎逐行**翻译：只用了纹理采样、常量数组、实例化绘制，没有 compute、UAV、几何或曲面细分着色器。

| HLSL | MSL | 备注 |
|---|---|---|
| `Texture2D<float4> Source0 : register(t0)` | `texture2d<float> source0 [[texture(0)]]` | |
| `SamplerState`（线性 + Clamp） | `constexpr sampler(filter::linear, address::clamp_to_edge)` | |
| `SamplerState`（线性 + 零边界） | `address::clamp_to_zero`，或 macOS 上的 `clamp_to_border` + `border_color::transparent_black` | 对 RGBA16F 返回 (0,0,0,0)，覆盖率归一的逻辑不用改 |
| `cbuffer FrameConstants` | `constant FrameConstants& c [[buffer(n)]]` | 【推断】现有布局在两边的偏移一致：0, 4, 8, 16, 20, 24, 32, 48, 64, 68, 72，共 80 字节；float2 不跨 16 字节边界、float4 按 16 字节对齐 |
| `SV_InstanceID` / `SV_POSITION` | `[[instance_id]]` / `[[position]]` | 都是像素中心坐标，抖动公式可以照搬 |
| `sincos(a, s, c)` | `s = sincos(a, c)` | |
| `lerp` / `frac` | `mix` / `fract` | |
| `[unroll] for (77)` + `static const float[77]` | 普通循环 + 程序作用域的 `constant float[77]` | |
| `Source0.GetDimensions(w, h)` | `source0.get_width()` / `get_height()`，或直接由常量传入像素尺寸 | |
| `DrawIndexedInstanced(6, 3)` | `drawIndexedPrimitives(.triangle, indexCount: 6, indexType: .uint16, …, instanceCount: 3)` | Metal 同样保证同一次绘制内的图元顺序，"后画覆盖先画"不变 |
| 输入布局 POSITION / TEXCOORD / FROMPOS / TOPOS | `[[stage_in]]` + `MTLVertexDescriptor` | |
| `R16G16B16A16_Float` / `B8G8R8A8_UNorm` | `.rgba16Float` / `.bgra8Unorm` | 用非 sRGB 格式，才能和"在 gamma 空间运算"保持一致 |
| `D3DCompile` 运行时编译 | 预编译 `.metallib` | |
| 事件查询自旋 + `CopyResource` + `Present(1)` | 直接渲染到 `CAMetalLayer` 的 drawable | 不需要 CPU 自旋，也省掉一次复制 |

- **坐标约定**：D3D 和 Metal 一样，NDC 的 y 朝上、纹理原点在左上；`0.5 − y × 0.5`、四边形 UV 等公式都不用翻转。
- **剔除**：D3D 这边设了 `CullMode.None`，Metal 默认也不剔除。
- **可选替换**：模糊可以换成 `MPSImageGaussianBlur`（σ 以纹理像素为单位）。但它的边缘模式不是"零边界加覆盖率归一"，边缘效果会略有不同。

### 6.2 值得移植的内容与工作量（Lyrimuse 的 Metal 窗口）

| 内容 | 说明 | 工作量（人日，估算） |
|---|---|---|
| iOS 版着色器 | 旋转层、可分离高斯、材质、形变网格 | 0.5–1 |
| 网格数据与生成 | 9 套控制点表 + Catmull–Clark 细分 + 重采样，纯数学 | 0.5 |
| 渲染器编排 | 背景面尺寸与降采样、两种模式的双背景面、0.5s 纹理溶解、0.25s 模式切换、帧率上限、可见性 | 1–2 |
| 对照 AM 调参 | 周期（120 还是 240）、σ 的缩放规则（建议改成按视图尺寸或 pt 折算）、暂停是否冻结 | 1–2 |
| Classic 版（可选） | | +0.5 |
| 低频脉冲（可选） | macOS 需要采集系统音频：ScreenCaptureKit 的音频流，或 Core Audio process tap（macOS 14.2+），要弹权限；再用 vDSP 移植 FFT 和检测器 | +3–5，建议延后 |

**直接可用的设计**：

- 先叠后模糊；
- 在 ÷(4 × 最大 σ 比) 的面上做模糊；
- 零边界采样加覆盖率归一；
- 输出钳制到 0.07–0.97，并加 ±0.5 LSB 抖动；
- 换歌时在模糊前做纹理溶解，不用重跑两套几何。

### 6.3 许可约束

- **代码**：Apache-2.0，可以并入 GPL-3.0。需要随附许可全文和署名，并在移植后的着色器和网格文件里注明"源自 Lyricify-Backgrounds，已修改"。
- **数据来源风险**【推断】：网格控制点和若干常量很可能是从 Apple 的 App 里逆向提取的。Apache-2.0 只能覆盖 Lyricify 作者自己的权利，对原始数据可能附带的 Apple 权利无能为力。风险不大，但无法排除。稳妥的做法是：把这些表当作参考，最终用 Lyrimuse 自己的录屏拟合出的数据替换。

---

## 7. 关键代码索引

permalink 前缀：`https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/`

| 内容 | 位置 | permalink |
|---|---|---|
| 会话契约 | `Lyricify.Backgrounds/BackgroundContracts.cs:18` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds/BackgroundContracts.cs#L18 |
| 状态字段 | `Lyricify.Backgrounds/BackgroundContracts.cs:30` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds/BackgroundContracts.cs#L30 |
| iOS 设置默认值 | `Lyricify.Backgrounds.AppleMusicInspired.Ios/AppleMusicIosBackground.cs:3` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios/AppleMusicIosBackground.cs#L3 |
| Classic 设置默认值 | `Lyricify.Backgrounds.AppleMusicInspired.IosClassic/AppleMusicIosClassicBackground.cs:3` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.IosClassic/AppleMusicIosClassicBackground.cs#L3 |
| iOS 常量缓冲 | `IosHLSL:6` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Resources/AppleMusicIosBackground.hlsl#L6 |
| 层平移 / 缩放 / 周期 | `IosHLSL:49` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Resources/AppleMusicIosBackground.hlsl#L49 |
| 旋转顶点着色器 | `IosHLSL:93` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Resources/AppleMusicIosBackground.hlsl#L93 |
| 饱和度矩阵与材质 | `IosHLSL:122` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Resources/AppleMusicIosBackground.hlsl#L122 |
| 纹理溶解 | `IosHLSL:152` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Resources/AppleMusicIosBackground.hlsl#L152 |
| 封面底图 | `IosHLSL:169` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Resources/AppleMusicIosBackground.hlsl#L169 |
| σ 42.5 高斯核 | `IosHLSL:178` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Resources/AppleMusicIosBackground.hlsl#L178 |
| 覆盖率归一模糊 | `IosHLSL:227` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Resources/AppleMusicIosBackground.hlsl#L227 |
| 形变网格顶点 | `IosHLSL:293` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Resources/AppleMusicIosBackground.hlsl#L293 |
| 抖动与输出钳制 | `IosHLSL:322` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Resources/AppleMusicIosBackground.hlsl#L322 |
| 模式合成 | `IosHLSL:355` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Resources/AppleMusicIosBackground.hlsl#L355 |
| Classic 层参数 | `ClsHLSL:60` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.IosClassic.Shared/Resources/AppleMusicIosClassicBackground.hlsl#L60 |
| Classic 旋转与嵌套 | `ClsHLSL:98` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.IosClassic.Shared/Resources/AppleMusicIosClassicBackground.hlsl#L98 |
| Classic 调色 | `ClsHLSL:123` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.IosClassic.Shared/Resources/AppleMusicIosClassicBackground.hlsl#L123 |
| Classic 网格缓动 | `ClsHLSL:299` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.IosClassic.Shared/Resources/AppleMusicIosClassicBackground.hlsl#L299 |
| 网格常量与预设选择 | `Mesh:25` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Rendering/AppleMusicIosMesh.cs#L25 |
| 网格生成 | `Mesh:67` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Rendering/AppleMusicIosMesh.cs#L67 |
| Catmull–Clark 细分 | `Mesh:194` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Rendering/AppleMusicIosMesh.cs#L194 |
| 竖屏预设表 | `Mesh:303` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Rendering/AppleMusicIosMesh.cs#L303 |
| 横屏预设表 | `Mesh:395` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Shared/Rendering/AppleMusicIosMesh.cs#L395 |
| 渲染器常量 | `R:27` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs#L27 |
| 帧率上限 | `R:158` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs#L158 |
| 歌词模式开关 | `R:283` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs#L283 |
| 换封面 | `R:337` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs#L337 |
| 每帧主流程 | `R:531` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs#L531 |
| 模糊半径换算 | `R:640` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs#L640 |
| 模式切换缓动 | `R:652` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs#L652 |
| 换歌过渡进度 | `R:714` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs#L714 |
| 旋转 pass | `R:747` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs#L747 |
| 合成 pass | `R:791` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs#L791 |
| 背景面降采样与格式 | `R:1107` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs#L1107 |
| 等待 GPU 完成 | `R:1377` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs#L1377 |
| 封面缩放（≤300px） | `R:1563` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosRenderer.cs#L1563 |
| Classic 的镜像 ViewScale | `CR:531` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.IosClassic.WinUI/AppleMusicIosClassicRenderer.cs#L531 |
| 频谱分析常量 | `SA:18` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Windows/Rendering/AppleMusicSpectrumAnalysis.cs#L18 |
| 脉冲缩放输出 | `SA:304` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Windows/Rendering/AppleMusicSpectrumAnalysis.cs#L304 |
| 频谱分析主流程 | `SA:581` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Windows/Rendering/AppleMusicSpectrumAnalysis.cs#L581 |
| 低频响应公式 | `SA:730` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Windows/Rendering/AppleMusicSpectrumAnalysis.cs#L730 |
| 滤波器包络检测 | `SA:1093` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Windows/Rendering/AppleMusicSpectrumAnalysis.cs#L1093 |
| WinUI 会话（状态与重建） | `Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosSession.cs:84` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/AppleMusicIosSession.cs#L84 |
| 交换链参数 | `Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/SwapChainPanelPresenter.cs:52` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.WinUI/SwapChainPanelPresenter.cs#L52 |
| WPF 渲染器常量 | `Lyricify.Backgrounds.AppleMusicInspired.Ios.Wpf/AppleMusicIosRendererView.cs:34` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.AppleMusicInspired.Ios.Wpf/AppleMusicIosRendererView.cs#L34 |
| WPF 独立渲染线程 | `Lyricify.Backgrounds.Hosting.Wpf/IndependentWpfBackgroundHost.cs:73` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.Hosting.Wpf/IndependentWpfBackgroundHost.cs#L73 |
| 着色器常量测试 | `Lyricify.Backgrounds.Tests.Wpf/WpfBackgroundCatalogTests.cs:175` | https://github.com/WXRIW/Lyricify-Backgrounds/blob/cbef8a667c02a01707c78c7e76dc67d65cf161ed/Lyricify.Backgrounds.Tests.Wpf/WpfBackgroundCatalogTests.cs#L175 |

---

## 未能确定

- 120 / 70 / 90s 与 Lyrimuse 记录的 240 / 140 / 180s，哪个才是 AM 的真实周期。需要对 macOS Music 录屏测量。
- AM 原生暂停时背景是否冻结；换歌时是交叉淡入，还是像这里一样在纹理层溶解。
- macOS Music 的歌词背景有没有网格形变和低频脉冲。这里的数据标的是 iOS。
- 网格预设和常量的来源：是否逆向自 Apple，有没有附带权利。
- 实际观感（没有运行），尤其是 Classic 竖屏下的横向拉伸，以及 iOS 版实例 2 在非正方形视图里的斜切。
- 更早的提交历史（浅克隆）。
