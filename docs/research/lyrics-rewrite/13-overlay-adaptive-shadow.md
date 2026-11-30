# 悬浮歌词阴影随背景自动调整

悬浮歌词的弥散阴影原来是固定强度（`08-overlay-polish.md` §5、§9）：按最难的纯白底定的，暗底上多余，白底上刚够。这一篇把它接上实时取样：用 ScreenCaptureKit 读悬浮歌词背后那一小块屏幕，缩成几十 × 十几格的亮度网格，在内存里算读数，按读数定阴影倍数，带滞回和缓动地画上去。

记的是：取样器怎么取、读数和策略、平滑、设置和登记、调试入口、可读性台标定的数和真机测试。脚本和标定数字在 `adaptive-shadow/`（入库，只有文字；标定时的图在本机 scratchpad，已随 scratchpad 清空，要看就用那里的脚本重出）。

## 1. 结论速览

- **设置**：「歌词显示 › 悬浮歌词 › 文字」里「阴影」下面一行 **随背景自动调整**，默认开。
  - 要屏幕录制权限。没授权时安静地用固定强度，**从不自己弹框**；只有用户拨开这个开关、或点「请求权限」时才请求。
  - 「阴影」的柔和 / 标准 / 加强照样乘在上面。开着自适应时柔和多一条底线：乘完不低于「读得清」（p10 ≈ 3.0）那条线（§3.4）。
  - 「权限与服务」里多一行 **屏幕录制权限**（开关开着才出现），做法照「系统录音权限」那一行。
- **取样**：`SCStream` 低帧率流，只取悬浮歌词那一块（`sourceRect` = 面板框），输出就是网格大小（默认面板 64 × 25 格，每格约半个字宽）；只排除悬浮歌词自己那扇窗。
  - 平时最小帧间隔 0.5s（约 2Hz），挪窗 / 换屏 / 前台 App 或桌面空间变了时 0.1s 撑 0.6s，读数连着差不多时放到 1s、2s。画面完全不动时流本来就一帧不送。
  - 悬浮歌词藏起来、显示状态句（没歌词）、锁屏 / 熄屏 / 切走用户、屏保、没授权、关掉时停。
- **读数**：最近 12 秒字占过的框并起来（四周放 0.6 字）里那些格子的平均、标准差、**亮部（第 90 百分位）**、**纹理**（相邻格子感知亮度差的平均）。
- **策略**：亮度 x = max(亮部, 平均)^(1/2.2) 查一条折线得基础倍数；暗底满是细碎亮点（终端、树叶缝里的天）时按纹理兜底；花底再给大范围那层多一点。
  - 纯黑 0.25×、50% 灰 0.71×、纯白 1.15×（标准那一档）。
- **平滑**：变强马上、变弱要连着 0.9s 都说可以才降；差不到 0.05 的不理；临界阻尼弹簧缓过去（变强约 0.4s、变弱约 0.8s）。换句时读数区多半不变，不会跟着句子一闪一闪。
- **可读性台**（25 种背景 × 9 个时刻，必读字 p10 边缘对比度最低值，§5）：
  - 标准：全过，最低 3.32（高频纹理），纯白 3.52 → **4.42**，50% 灰 5.56 → 4.20（阴影轻了，照样过）。
  - 柔和：全过，最低 3.11；固定强度时纯白、白底文档、浅色界面、高频纹理、左白右黑、90% 灰六种不过（最低 2.37）。
  - 加强：全过，最低 4.49。
  - 网格按面积平均和逐点取样两种缩法都跑了，都过。
- **设置页预览**跟着变：预览背景切深色 / 浅色 / 照片时，阴影照真机那条路算、缓过去（预览读的是它自己画的背景，不读屏幕、不要权限）。
- **和任务书不同的两处**（理由见 §2.5、§3.4）：
  - 「截屏时隐藏」开着时**照样取样**。
  - 柔和那一档乘完会垫到读得清的底线，不是纯乘法。

## 2. 取样器

`FloatingLyricsBackdropSampler`（App 侧 `LyricsStage/FloatingLyricsBackdropSampler.swift`），由 `FloatingLyricsController` 持有、喂状态。纯逻辑在 Core `StageOverlayBackdrop.swift`（`StageBackdropSampling`、`StageBackdropCadence`），selftest 钉着。

### 2.1 流还是截图

| | `SCStream`（选这个） | `SCScreenshotManager` |
| --- | --- | --- |
| 开销 | 建一次；窗口服务器在 GPU 上缩到几十像素；画面不变时不送帧 | 每张都要取一次可分享内容、建一次采集，一秒两次不划算 |
| 延迟 | 改 `sourceRect` / 帧间隔用 `updateConfiguration`，下一帧就是新的 | 每张几十到上百毫秒 |
| 录屏指示 | 流跑着一直亮、停了就灭，看得懂 | 一秒两次，指示会一闪一闪 |
| 立刻补一张 | 把最小帧间隔临时调到 0.1s | 直接截 |

### 2.2 取哪一块、怎么缩

- **区域**：面板框换成所在显示器的坐标（左上原点），整块面板都取；读数区在网格里再挑（§3.1），换句时不用改配置。
- **大小**：每格约半个字宽，`StageBackdropGrid.gridSize`，夹在 8 × 4 到 128 × 48。默认 30pt 字、62% 宽的面板是 64 × 25（几十 × 十几）。`preservesAspectRatio = false`、`colorSpaceName = sRGB`、BGRA、`queueDepth = 3`、不带指针。
- **排除谁**：只排除悬浮歌词自己那扇窗，不排除整个 App。歌词窗口、设置窗口在它背后时，背后就是它们。
- **像素去哪了**：采样队列上把 BGRA 换成线性亮度网格（`StageBackdropGrid.fromPixels`），当场把像素还给系统。网格只在内存里：场景留最近一张，换句后读数区变了要重算；停止取样时丢掉。
  - 不写盘，不出进程，不进日志。日志只记启停和出错。
  - `debug/state` 只给汇总的几个数。

### 2.3 节奏（`StageBackdropCadence`）

- 平时最小帧间隔 0.5s。
- **立刻补一张**：挪了悬浮窗（拖完、`debug/stage-overlay-move`、换屏重摆、跟随当前窗口）、刚开始取样、前台 App 变了、桌面空间变了时，0.1s 撑 0.6s，撑完放回去。
- **降频**：连着 6 张读数的亮部、平均、纹理都差不到 0.03，放到 1s；16 张放到 2s；一变回到 0.5s。
- 流只在画面变了时送帧，静止的桌面上零开销。上面这几档管的是「一直在小变」的时候，比如视频、滚动的网页。

### 2.4 什么时候停、停了阴影怎么办

`StageBackdropSampling.stopReason` 按顺序判：关掉 → 调试假读数 → 没授权 → 锁屏 / 熄屏 / 切走用户（`ScreenVisibility`）→ 屏保（`com.apple.screensaver.didstart/didstop`）→ 悬浮歌词不在屏上 → 没歌词（文档空，或是状态句）。

停下来时网格一律丢掉，阴影分两种（`holdsLastShadow`）：

- **留着最后的强度**：换歌、暂停藏起来、锁屏、屏保。很快会回来，来回缓一遍反而难看。
  - 状态句（暂无歌词、广告中……）最多留 20 秒，再久就缓回固定强度：背后的画面可能早就变了。
- **缓回固定强度**：关掉、没权限。不会再有读数。
- **面板重建**（暂停时隐藏 → 继续播放会拆掉再建）：控制器记着上一扇窗的两个倍数（只是两个数，不含像素）。同一个位置、10 分钟内重建时，新场景直接从这个强度开始，不从固定强度再缓一遍。

### 2.5 「截屏时隐藏」开着时照样取样

任务书把「截屏时隐藏生效时」列进停止条件。现在的「截屏时隐藏」是 `sharingType = .none`：截图、录屏、共享屏幕都拿不到悬浮歌词，悬浮歌词在用户自己屏上**照常显示**，照样要读得清。取样器本来就不读悬浮歌词自己（它这时连可分享内容里都没有，也就不用排除）。所以这时不停。

这台机器上「截屏时隐藏」是开着的；按字面停的话，这个功能在这里永远不工作。

实现上：`CaptureGeometry.overlayShareable` 为假时不等悬浮窗出现在可分享内容里，过滤器什么都不排除。开关一变，`backdrop.restart()` 重建过滤器。

要改回「开着就停」只需一处：`StageBackdropSampling.Conditions` 加回那个条件。

### 2.6 授权

`ScreenRecordingPermission`（App 侧 `Settings/ScreenRecordingPermission.swift`）是唯一状态源。Core 的 `ScreenRecordingAuthorization.resolve` 合三样：

- `CGPreflightScreenCaptureAccess()` 为准：真 = 已授权；
- 没生效时问 TCC 的 SPI（`TCCAccessPreflight(kTCCServiceScreenCapture)`，同系统录音那一行的做法）：
  - 0 = 系统设置里开了，但这个进程还没生效（屏幕录制在进程启动时定），显示「已开启，重新打开 Cantilena 后生效」和「重新打开」按钮；
  - 1 = 在列表里但关着；
  - 其余 = 没问过；
- SPI 拿不到时，按「请求过没有」（`np:screenRecordingRequested`，调试截图请求过的 `debug:stageCaptureAskedPermission` 也算）猜。

按钮：没问过时调 `CGRequestScreenCaptureAccess()` 弹系统框，问过就开系统设置那一页（`Privacy_ScreenCapture`）。授权成功过记在 `np:screenRecordingEverGranted`，之后再没授权就说「授权已失效」。

取样器订阅授权状态。流因为授权被收回停下时（`SCStreamError.userDeclined`）重读一次。别的错误按 2s、10s、30s、2 分钟退避重试。

## 3. 读数和策略

### 3.1 读数（`StageBackdropGrid.reading`、`StageBackdropInkZone`）

**读数区**：场景每帧把字占的框（`contentBounds`）交给 `StageBackdropInkZone`。最近 12 秒的框并起来，四周放 0.6 字（大范围那层阴影的宽），换成网格坐标。还没排过字时，取锚定那条边上 3 字高、12 字宽的一条。

- 换回短句时区域不缩，换句时读数多半不变。
- 新的一句更长、伸到亮处时马上并进来（该加强时马上加强）。
- 区域变了按留着的网格重算，最多每秒 4 次。

**读数**（`StageReadability.BackdropReading`）：

| 量 | 算法 | 用途 |
| --- | --- | --- |
| `meanLuminance` | 线性相对亮度平均 | 兜底（亮部偏低时） |
| `luminanceStdDev` | 标准差 | 取样节奏、调试 |
| `brightLuminance` | 第 90 百分位 | 主输入：白字读不读得清，看字背后最亮的那一成 |
| `texture` | 相邻格子的感知亮度（≈ sRGB 编码值）差的平均 | 「花」：照片、满屏的字、花纹。按感知亮度算，暗底上的浅色细字不会被线性亮度压没 |

### 3.2 策略（`StageReadability.adaptiveShadow`，参数 `AdaptivePolicy.standard`）

1. x = max(亮部, 平均)^(1/2.2)，按 `knots` 插值得基础倍数：

   | x | 0 | 0.3 | 0.45 | 0.5 | 0.6 | 0.7 | 0.8 | 0.9 | 1 |
   | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
   | 倍数 | 0.25 | 0.30 | 0.50 | 0.60 | 0.76 | 0.88 | 0.97 | 1.06 | 1.15 |

2. **纹理兜底**：纹理超过 0.014 后，基础倍数不低于 0.3 + 9 × (纹理 − 0.014)。
   - 网格每格半个字宽，满屏亮字的终端、树叶缝里的天这类比一格还细的亮点被平均掉，亮部读数偏暗，只剩纹理露馅。
   - 深色代码编辑器（字稀、暗）纹理约 0.014，不受影响。
3. **大范围那层**再乘 (1 + 0.4 × 花)，花 = 纹理 / 0.08 夹到 1：压住字周围的杂乱。
4. **上下限**：贴字那层 0.25…1.3，大范围那层 0.25…1.4。贴字那层的不透明度基数 0.75，倍数 1.33 就到 1。
5. 「很亮很平时建议换深色字」留着，但只是建议：悬浮歌词传 `allowsDarkText: false`，不启用。

### 3.3 怎么标定的

1. **两层一起乘 s 扫一遍**：s = 0.3…1.33，`--backgrounds all`（标准 6 种 + 标定用 19 种），9 个有必读字的时刻。按每种背景 p10 最低值，插出「过 3.0 / 过 3.3 要多少」（节选）：

   | 背景 | 读数 x | 过 3.0 | 过 3.3 |
   | --- | --- | --- | --- |
   | 20%、30% 灰，深色代码编辑器，纯黑 | ≤ 0.37 | < 0.3 | < 0.3 |
   | 50% 灰（可读性台那张，线性 0.287） | 0.57 | 0.41 | 0.49 |
   | 70% 灰 | 0.75 | 0.63 | 0.70 |
   | 90% 灰 | 0.92 | 0.78 | 0.85 |
   | 纯白 | 1 | 0.89 | 0.95 |
   | 白底文档 / 浅色界面 | 0.99 / 1 | 0.86 / 0.84 | 0.93 / 0.91 |
   | 高频纹理（缩成一片灰，x 0.64） | 0.64 | 0.75 | 0.80 |
   | 终端（暗底满屏亮字，纹理 0.044） | 0.22 | 0.49 | 0.56 |
   | 树叶（纹理 0.079） | 0.43 | 0.55 | 0.61 |

2. **折线**按「过 3.3 再留一点」定。
   - 高频纹理和同亮度的平灰在网格上分不开，所以 x 0.6…0.7 那段按纹理那种最难的给。
   - 终端、树叶靠纹理兜底。
3. **网格的两种缩法都要过**：ScreenCaptureKit 的缩放按哪种滤波没有文档。可读性台把背景按面积平均（CoreGraphics 高质量插值）、逐点取样各缩一份。
   - 逐点时高频纹理、终端、树叶的亮部和纹理都读得很高，倍数顶到上限，更稳。
   - 按面积平均是最难的那一种，上面的数都按它定。

否掉的：

- **只看平均**：左白右黑这种一半亮的背景会给一半的倍数，字压在白的那一半上读不清。
- **花底给贴字那层加固定的一截**：暗底满屏亮字时加不够，白底文档上又加过头（白底本来就要最强）。
- **更细的网格**（每格 1/4 字）：终端照样平均掉，纹理只多一点；格数翻四倍，偏离「几十 × 十几」。

### 3.4 「阴影」那一档和柔和的底线

场景画上去的 = 自适应倍数 × 「阴影」那一档（柔和 0.72 / 标准 1 / 加强 1.35，`params.overlay.shadowStrength`）。

纯乘法时，柔和在纯白（2.74）、终端（2.68）、高频纹理（2.19）上不到 3.0。后两种比固定强度的柔和还差（4.17、2.83），因为自适应在那里本来就比固定的轻。这台机器选的正是柔和。

所以加一条**读得清的底线**（`floorKnots` + 纹理底线 0.3 + 7.3 × (纹理 − 0.014)，最高不过纯白那条 0.92）。柔和时画上去的 = max(标准结果 × 0.72, 底线)：

- 暗底、中灰上照样比标准轻：纯黑 0.18×，50% 灰 0.51×。
- 亮底、花底上垫到刚好读得清：纯白 0.92×，终端 0.50×，高频纹理 0.78×。
- 标准、加强本来就在底线上面，不受影响。

换「阴影」那一档时，按留着的网格（或假读数）当场重算。

## 4. 平滑（`StageAdaptiveShadowFilter`）

读数约每秒两次，倍数每帧走一步（`StageOverlayScene.update` 里的 `stepAdaptive`）。两层各自一套。

| 规则 | 数 | 为什么 |
| --- | --- | --- |
| 差不到这么多的读数不理 | 0.05 | 画面里小东西动一动、视频微微变亮，阴影不跟着抖 |
| 变强 | 下一张读数就把目标抬上去 | 读得清优先 |
| 变弱 | 连着 0.9s 都说可以弱才降，降到这期间最强的那个 | 视频切镜头、一扇窗一闪而过时不降 |
| 确认按时间走 | 画面不动时不会再送读数，到点就降，不用等下一张 | |
| 缓动 | 临界阻尼弹簧，变强 response 0.45s（约 0.4s 到位），变弱 0.9s（约 0.8s） | 中途换目标时速度接得上，没有过冲 |

- 场景在缓动、或者有挂着的「变弱」时不算停稳，宿主保持满帧率。
- 新出现的行、提示句、间奏点按当前倍数建，不从 1 开始。
- 关掉自适应、没权限时缓回 1，同样不跳。

## 5. 可读性台

### 5.1 命令

```
lyrimuse --lyrics-stage-render --surface bench --ttml <夹具> --time <秒> --out-dir <目录>
    [--backgrounds standard|calibration|all] [--adaptive [area|point]] [--policy policy.json] [--params p.json]
```

- `--adaptive`：背景按取样器的样子缩成网格，场景照真机那条路算读数、定倍数，直接落位后再画。每行多打 `shadow=贴字,大范围` 和读数。
- `--backgrounds calibration`：标定用的 19 种，都是程序画的、固定种子，「字」是随机小方块，没有任何真实内容：
  - 12 级灰阶；
  - 深色代码编辑器、终端、白底文档、浅色界面；
  - 照片样的色块、树叶缝里的天；
  - 左白右黑。
- `--policy`：换一份策略参数调参，键同 `AdaptivePolicy` 的属性名。
- 扫参和汇总脚本在 `adaptive-shadow/scripts/`（`sweep.sh`、`summarize.py`、`summarize_adaptive.py`、`stack.py`），数字在 `adaptive-shadow/results/`。

### 5.2 标准 6 种背景（9 个时刻里必读字 p10 的最低值；倍数是乘完「阴影」那一档的贴字 / 大范围那层）

| 背景 | 固定·标准 | 自适应·标准 | 自适应倍数 | 固定·柔和 | 自适应·柔和 | 柔和倍数 | 自适应·加强 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 纯黑 | 6.25 | 6.25 | 0.25 / 0.25 | 6.25 | 6.25 | 0.18 / 0.18 | 6.25 |
| 纯白 | 3.52 | **4.42** | 1.15 / 1.15 | 2.37 | **3.14** | 0.92 / 0.92 | 5.83 |
| 50% 灰 | 5.56 | 4.20 | 0.71 / 0.71 | 4.28 | 3.36 | 0.51 / 0.51 | 5.37 |
| 饱和渐变 | 5.35 | 5.19 | 0.88–0.97 / 0.92–1.00 | 3.73 | 4.07 | 0.78 / 0.78 | 6.14 |
| 高频纹理 | 4.63 | 3.32 | 0.80 / 0.84 | 2.83 | 3.15 | 0.78 / 0.78 | 5.26 |
| 墙纸 | 6.19 | 5.32 | 0.63–0.82 / 0.80–1.11 | 5.25 | 4.48 | 0.57–0.72 / 0.58–0.80 | 6.18 |

上表是按面积平均那一种（最难）。逐点取样时高频纹理 6.07（1.30 / 1.40），其余几种和上表一样或更高。

### 5.3 标定用的背景（自适应·标准）

| 背景 | p10 最低 | 倍数（贴字 / 大范围） | 固定·标准 |
| --- | --- | --- | --- |
| 深色代码编辑器 | 5.68 | 0.27–0.30 / 0.27–0.32 | 6.23 |
| 终端 | 3.40 | 0.55–0.60 / 0.67–0.74 | 5.61 |
| 白底文档 | 4.64 | 1.15 / 1.33–1.40 | 3.64 |
| 浅色界面 | 4.77 | 1.15 / 1.34–1.40 | 3.77 |
| 照片样的色块 | 5.12 | 0.77–0.85 / 1.03–1.17 | 5.92 |
| 树叶 | 5.30 | 0.86–1.00 / 1.19–1.40 | 5.77 |
| 左白右黑 | 5.87 | 0.27–1.15 / 0.27–1.28 | 4.80 |
| 90% 灰 | 4.51 | 1.08 | 4.03 |

三档 × 两种缩法 × 25 种背景 × 9 个时刻全过，逐格的数在 `adaptive-shadow/results/final-bench.tsv`。最低：柔和 3.11（90% 灰），标准 3.32（高频纹理），加强 4.49（终端）。

对照图（每张从上到下：固定·标准、自适应·标准、固定·柔和、自适应·柔和）当时拼在本机 scratchpad，已随 scratchpad 清空；要看就用 `sweep.sh` 跑出图、`stack.py` 重拼。

### 5.4 顺手发现

- 可读性台的「50% 灰」用的是 `CGColor(gray: 0.5)`（Gamma 2.2 的灰）画进 sRGB 画布，线性亮度 0.287，不是 0.214。只影响这张图叫什么，不影响结论。
- 几十个进程同时跑可读性台时，偶尔有一帧没画上字（p10 = 1.00，中位数也是 1.00）。限到 6 个并行就没有了。单跑没见过。

## 6. 设置、预览、登记

**「文字」组**，「阴影」下面：

- **随背景自动调整**（`np:floatingLyricsAdaptiveShadow`，默认开）。拨开时没授权就请求（`requestIfNeededForUserToggle`）。
- **副标题**：开着却没在调时说原因：「未获屏幕录制权限，现在用固定强度」「已开启，重新打开 Cantilena 后生效」。正常工作时不说话。
- **没授权时下面一段说明**：只读背后那一小块、在内存里算、不保存不上传、可能显示录屏指示、没授权时用固定强度。带一个按钮：请求权限 / 打开系统设置 / 重新打开。

**「权限与服务」卡**：屏幕录制权限一行，「随背景自动调整」开着才出现。

- 状态：已授权 / 未获授权 / 授权已失效 / 已开启，重新打开后生效。
- 「?」里是理由。
- 没授权、又不是「没问过」时下面一段步骤（`ScreenRecordingGuide`）：去「录屏与系统录音」上面那个列表开，不是「仅系统录音」。

**预览**（`FloatingLyricsPreview`）：开着自适应时，把舞台背后那一块（照预览里 `resizeAspectFill` 铺的样子）缩成同样大小的网格交给场景。第一次直接落位，之后换背景缓过去。不读屏幕、不要权限，没授权时也能先看效果。

**登记**：

| 项 | 内容 |
| --- | --- |
| 设置搜索 | `随背景自动调整`（文字组）、`屏幕录制权限`（权限与服务） |
| 功能清单 | 新条目 `floating-lyrics-adaptive-shadow`，16 种语言，默认开，`check: floatingLyricsAdaptiveShadow`；`docs/feature-list*.md` 重新生成，`--check` 过 |
| 本地化 | 10 条新文案，15 种语言 |
| 遥测「改过的设置」 | `floatingLyricsAdaptiveShadow` |
| ConfigPortability | 开关随配置导出（它不会自己请求授权，带去新机器只是那边也开着）；`np:screenRecordingEverGranted`、`np:screenRecordingRequested` 是这台机器的，不导出 |
| README | 16 种语言的隐私段各加一句：开着这项、给了屏幕录制权限时读什么、像素只在内存里 |
| 面板台账 | `quick-controls-ledger.json` 里两行都登记为「不加」（11-30 补登） |

AppSettings 的默认值写成字面量 `?? true`：功能清单的生成脚本按字面量核默认值。selftest 核它和 Core 的 `FloatingLyricsStyle.defaultAdaptiveShadow` 一致。

## 7. 调试

**`debug/state` › `overlay.adaptiveShadow`**：

- 取样器：`running`、`stopReason`、`conditions`、`intervalSec`（流此刻的最小帧间隔）、`cadenceIntervalSec`、`stableFrames`、`frames`、`lastFrameAgoSec`、`capture`（显示器、`sourceRect`、网格、排除的窗口号）、`failures` / `lastError`、`permission`（`CGPreflight`、TCC、请求过没有）、`debugWindows`；
- 场景（`scene`）：`reading`（平均、标准差、亮部、纹理、格数）、`target` / `current` / `effective`（乘完那一档）、`grid`、`zone`。

**`debug/overlay-backdrop`**：

| 参数 | 作用 |
| --- | --- |
| `?mean=&bright=&std=&texture=` 或 `?preset=white\|black\|grey\|texture\|busy-dark\|document` | 喂假读数，真取样让开，阴影照真机那条路缓过去。没授权也能看动画和策略 |
| `?windows=12,34` | 真取样只读这几扇窗（自己开的背景窗），验真机那条路又不读用户的窗口 |
| `?adaptive=0\|1` | 临时盖掉开关，截开 / 关对照图时不动用户的设置 |
| `?off=1` | 全撤掉。`debug/stage-close` 也会撤 |

`debug/stage-capture` 的 json 多一段 `adaptiveShadow`：截图那一刻的读数和倍数。

## 8. 验证

### 8.1 selftest

新组 **overlay-adaptive-shadow**（81 条）：

- 策略单调（亮度、纹理）、上下限、坏读数；
- 基准背景上的输出、不低于扫出来的「过 3.3 所需」；
- 柔和的底线；
- 网格和读数（像素顺序、行尾填充、读数区、感知亮度纹理）、读数区并集与过期；
- 滞回（不理小变化、变强马上、变弱确认取最强、按时间确认）、缓动不跳不过冲、变强快于变弱；
- 停止条件与优先级、停下后留不留强度；取样节奏；授权状态映射；设置叠参数表；
- 调试深链解析与往返；
- 接线契约：只取那一块、只排除悬浮歌词自己、不截图不写盘、从不自己弹授权框、「截屏时隐藏」改了重建过滤器、授权记忆不导出、两处默认值一致。

相关几组照跑：overlay、lyrics-stage、deep-links、telemetry、settings-ui、contracts-*。跑的时候剩下的红都是同事进行中的改动（音频对齐、歌词窗口「随音乐律动」的新行和文案还没登记），不是这一项的。

### 8.2 真机

还没跑（见文末「进度」）。跑完把 `results.tsv` 整理成一张表补在这里：每种背景开 / 关两行，p10、贴字 / 大范围倍数、读数（平均、亮部、纹理）；再记一笔正常取样那一下（`normal.txt`：在不在跑、帧数、帧间隔、读数）。

### 8.3 真机测试的步骤

脚本都在 `adaptive-shadow/scripts/`，说明见那里的 README。要已经装好、正在跑的 Cantilena，屏幕录制权限已给。

1. **装机**（需要的话）：拿 install 锁。装之前 `prefs.sh snapshot <仓库外的文件>` 记一份悬浮歌词的状态，装完再记一份，`prefs.sh compare` 比对：开关、各屏位置、家屏、锁定、几项自动隐藏、「阴影」那一档、「随背景自动调整」都要一致。
2. **核对装着的是不是新代码**：`debug/state` 里有 `overlay.adaptiveShadow`；柔和档下喂 `debug/overlay-backdrop?mean=0.2&bright=0.9&texture=0.4`，`scene.effective` 贴字那层约 0.94 是定稿代码（底线封顶后），1.3 是封顶之前的。看完 `debug/overlay-backdrop?off=1`。
3. **跑** `onscreen.sh <输出目录> duet-overlap:3.5 long-notes-latin:4.0 cjk-mixed:12.0`，脚本自己做下面这些：
   - 编 `bgwin`，用 `make-backgrounds.py` 生成背景网页；
   - `debug/stage-overlay?…&invisible=1` 把悬浮歌词压到桌面以下（`WindowActivation.invisibleLevel` = 桌面层 − 2），读它的 frame；
   - `bgwin` 在它后面再低一层（桌面层 − 3）开背景窗，四周各多 40pt：纯黑、深色网页、深色代码、视频帧、系统自带的照片（`Sonoma.heic`，`.thumbnails` 里的 `The Beach`、`Tree`，在就用）、纹理、白网页、纯白。用户屏上什么都看不见，不挪、不挡用户的窗口，不放声音、不碰播放器；
   - 每个时刻 × 每种背景：`debug/overlay-backdrop?windows=<背景窗号>` 让真取样只读这一扇，`adaptive=1`、`adaptive=0` 各等 3.2s，`debug/stage-capture` 截一张（只合成悬浮歌词和这扇背景窗）；
   - 撤掉只读哪几扇窗，让取样器按正常那条路读 3 秒，只把 `debug/state` 里的取样状态和读数存进 `state-normal.json` / `normal.txt`，不截图；
   - 不管从哪一步退出，都 `debug/overlay-backdrop?off=1`、`debug/stage-close`，关掉背景窗。悬浮歌词回到原来的开关、位置和数据源。
4. **看结果**：`results.tsv` 里开着自适应的那几行 p10 都要 ≥ 3.0；关着的那几行就是固定强度（这台机器选的是柔和，白底上本来就不到 3.0）。倍数应当跟 `results/final-bench.tsv` 同种背景的量级一致：暗底 0.2 左右，白底 0.9 左右（柔和）。真机读数离「按面积平均」还是「逐点」更近，回答 §9 那条「缩放滤波没有文档」。

## 9. 已知问题

- **录屏指示**：开着这项、有权限时，只要悬浮歌词在显示歌词，菜单栏的录屏指示就一直亮。这是系统行为，说明里写了。
- **系统定期确认**：较新的 macOS 对不经系统选择器直接读屏幕的 App，可能隔一段时间弹一次「是否继续允许」。没法在 App 里避免。
- **网格分不清「细花」和平灰**：比半个字还细的花纹按面积平均后跟同亮度的平灰一样，所以 x 0.6…0.7 那段按最难的纹理给，平的中灰上阴影没有压到最轻（50% 灰 0.71×）。
- **ScreenCaptureKit 的缩放滤波没有文档**：两种极端（按面积平均、逐点）都标定过。真机读数落在哪一边看 §8.2。
- **柔和不再是纯乘法**：亮底、花底上会垫到读得清的底线，偏离任务书「叠在自适应结果上」的字面（§3.4）。
- **「截屏时隐藏」开着照样取样**：偏离任务书字面，理由见 §2.5。
- **下一句预览**没按 3.0 要求（同 08 章），自适应只在必读字上标定；白底上预览跟着阴影一起变强，比固定时好读。
- **深色字**：「很亮很平时换深色字」没做，建议接口留着、悬浮歌词不启用。

## 进度（2026-11-30）

**已完成**

- 代码（11-29 写完，之后没有功能改动）：
  - Core：`StageOverlayBackdrop.swift`（网格、读数、读数区、平滑、启停、节奏）、`StageReadability`（读数字段、标定好的策略、柔和底线）、`Local/ScreenRecordingAuthorization.swift`、`StageOverlaySettings`（`adaptiveShadow`）。
  - App：`FloatingLyricsBackdropSampler.swift`（SCStream 取样器）、`Settings/ScreenRecordingPermission.swift`、控制器接线、场景接入、面板接口、预览跟着变、设置行和说明、权限卡一行、调试深链 `debug/overlay-backdrop`、`stage-capture` 的 json 带倍数、可读性台的 `--adaptive` / `--backgrounds` / `--policy`。
- 登记：
  - AppSettings、遥测、ConfigPortability、PermissionGrantMemory；
  - 设置搜索目录和 `settings-catalog.json`；
  - 功能清单新条目，`docs/feature-list*.md` 已重新生成，`--check` 过；
  - 10 条文案 × 15 种语言；16 种语言的 README 隐私段；本目录 README 索引；08 章指过来。
- 验证（11-29）：
  - selftest 新组 overlay-adaptive-shadow 81 条全过。
  - 全量（`TZ=Asia/Shanghai`）22714 条，4 条红，都在同事进行中的「随音乐律动」（backdrop-pulse）和 `NSAudioCaptureUsageDescription` 上。
  - 可读性台：25 种背景 × 3 档 × 两种缩法全过 3.0。最低：柔和 3.11，标准 3.32，加强 4.49。
- 11-30（不编译、不跑测试，只改文字）：
  - 本机 scratchpad 夜里被清空，测试脚本、标定的图和数字、上一轮留下的背景网页都没了。按会话里的原文重建成 `adaptive-shadow/`（入库，只有文字）：
    - `scripts/`：真机测试、背景窗、背景网页生成、装机前后核对、可读性台批量跑和汇总、拼对照图；
    - `results/`：两层一起乘 s 的扫描表、定稿策略的逐格结果。
    - 背景改成脚本现生成的（lorem ipsum、随机拼的通用代码、CSS 渐变的视频帧、CSS 纹理），照片用系统自带的桌面图片。
    - 脚本只做过语法检查（`bash -n`、Python 解析），没跑过。
  - 不靠编译器，逐行读了一遍自己的代码：Core 两个文件、取样器、场景接入、控制器、授权、设置。没找到逻辑问题。
  - 修了三处过时的注释：`StageOverlayBackdrop.swift` 里的组名，取样器和自测文件里两处「截屏时隐藏」的旧说法。只改了注释。
  - 文档：背景数从「26 / 20」改成实际的 25 / 19；scratchpad 路径换成 `adaptive-shadow/`；§8.2、§8.3 按新脚本重写。
  - 面板台账（`shared/quick-controls-ledger.json`）补登「随背景自动调整」「屏幕录制权限」两行，都是「不加」。之前漏了，`check-quick-controls.py` 会报没登记。
- 11-30 另一项：**悬浮歌词译文、读音、下一句字号**。用户原话「悬浮歌词，需要支持单独控制翻译、读音和下一句的字号」。写在 08 章 §10，那边有设计、叠法、登记和验证清单。代码、登记、自测、文档都写完了，没编译、没跑：
  - 设置「文字」组三行，占「字号」的百分比，40–100%，一格 2%，默认 62% / 58% / 70%（就是原来写死的比例）。译文、读音关着，或下一句「不显示」时，那一行不在页面上；搜索落到「内容」组对应那一行。
  - 叠在 `FloatingLyricsStyle.applied(to:)`，OBS 那边复用也读这一层。面板容量只增不减。下一句的比例和面板容量是每帧现读项，换句动画跟着新比例走；译文、读音照字号的做法重建，滑杆节流提交。
  - 预览示例第三句改成带读音、不带译文，三种大小在预览里都看得到。`debug/state` 的场景多 `textScales`、`lineScales`。
  - 登记：设置搜索（三条 + 三条门）、功能清单（归到 `floating-lyrics`，说明 16 种语言各补一句）、面板台账、遥测、文案 4 条 × 15 种语言。ConfigPortability 不用另登记（`np:` 键默认随配置导出）。
  - 自测：`FloatingLyricsTests` 新一段（默认不变、叠法、只增不减、夹范围、2% 格子往返、接线契约）；`SettingsSearchTests` 的「字号」抽查改成五个面之后再接这三行，加三条门和显隐同步。

**进行中**

- 没有。没有改了一半的文件。
- 最近一次编译（`swift build`，11-29 约 20:20）通过。之后改过、还没编过的（按协调要求留给统一编译）：
  - 只改注释：`StageParameters.swift`（一处）；`StageOverlayBackdrop.swift`、`FloatingLyricsBackdropSampler.swift`、`OverlayBackdropTests.swift`（各一处）。
  - 字号这一项（功能改动）：
    - Core：`StageOverlaySettings.swift`、`SettingsSearchCatalog.swift`；
    - App：`AppSettings.swift`、`AppSettings+Telemetry.swift`、`FloatingLyricsController.swift`（样式接线、订阅）、`StageOverlayScene.swift`（`setParameters` 两行现读项、`debugState` 两项）、`FloatingLyricsSettings.swift`、`FloatingLyricsPreview.swift`、`SettingsSearch.swift`；
    - 自测：`FloatingLyricsTests.swift`、`SettingsSearchTests.swift`；
    - 数据：`Localizable.xcstrings` 和各语言 `.strings`（生成器加的 4 键）、`shared/feature-list.json`、`shared/quick-controls-ledger.json`；
    - 脚本：`adaptive-shadow/scripts/prefs.sh` 多核对四个键（字号和这三项）。
- 没有编译器兜底，逐处读过。编译时最可能出声的三处：
  - `FloatingLyricsSettings` 里 `readout: secondarySizeReadout`，把实例方法当非逃逸闭包传；
  - `FloatingLyricsPreview` 示例数组的元组带两个可选字段，`nil` 靠数组的类型标注推断；
  - `StageOverlayScene.debugState` 里 `Dictionary(uniqueKeysWithValues:)` 从 `states` 拼字典。

**待做**（都是验证，等通知再做；编译和自测由协调统一跑）

1. 统一编译、跑自测：这两项看 overlay-adaptive-shadow（81 条）、overlay（含字号那一段）、settings-search、deep-links、telemetry、contracts-* 几组。
2. 重新生成 `shared/settings-catalog.json`（要 selftest 二进制，`LYRIMUSE_WRITE_SETTINGS_CATALOG=1 .build/debug/lyrimuse-selftest -f settings-search`），再跑：
   - `python3 scripts/gen-feature-list.py`，然后 `--check`（`docs/feature-list*.md` 跟着重新生成）；
   - `python3 scripts/check-quick-controls.py`。
   重新生成目录之前，这两个检查会报字号那三行不在目录里。
3. 真机测试，按 §8.3：
   - 拿 install 锁；
   - 装机前后用 `prefs.sh` 核对悬浮歌词的状态；
   - 核对装着的是不是定稿代码；
   - 跑 `onscreen.sh`，结果补进 §8.2。
4. 字号这一项的验证，按 08 章 §10.8：离屏把三项拉到两头看排版和换句；设置页那几步会改用户的设置，只在用户在场时做；`debug/state` 核对比例。
5. 设置页「随背景自动调整」那两行、「权限与服务」那一行、「文字」组新加的三行截个图（可选）。
6. 用户确认两处偏离（§2.5「截屏时隐藏」开着照样调整，§3.4 柔和有底线）。要改回字面的话：
   - 前者是 `StageBackdropSampling.Conditions` 加回一个条件；
   - 后者是 `adaptiveShadow(for:preset:)` 里去掉 `preset < 1` 那一段。
   - 两处都有 selftest 钉着，要一起改。

**已知问题**

- 见 §9。
- 真机那条路还没在这台机器上实测过：ScreenCaptureKit 的缩放滤波；「截屏时隐藏」开着时不排除悬浮窗；压在桌面以下的窗口能不能被取样和截到。
- scratchpad 清空以后，08 章 §7 提到的 `tools/onscreen.sh`、`bgwin`、`backgrounds/` 也没了。悬浮歌词的真机测试改用 `adaptive-shadow/scripts/`。
- scratchpad 里的锁目录（`locks/`）也跟着清空过：锁协议的 `mkdir $L/<名字>` 要先有 `$L`。11-30 02:47 已经有人补建了空的 `$L`。
- 新来的同事要改共用的舞台文件（`StageHostView`、`StageParameters`），给灵动岛复用这条管线。这一项用到 `StageOverlayStyle.shadowStrength`、`adaptiveShadow` 和 `StageOverlayScene` 的几处接口；他改完以后统一编译时留意。
