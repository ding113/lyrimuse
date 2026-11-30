# 歌词窗口背景随音乐律动：低频脉冲

歌词窗口的 Metal 动态背景（`StageBackdropView`，见 `02-implementation-plan.md` §3.6、`09-window-replace.md`）多了一项「随音乐律动」：跟着播放器实际放出的鼓点和低音，三份封面副本整体以视图中心为原点轻轻放大、再落回去。

- 做法参照 Lyricify-Backgrounds 的「低频脉冲」（`repos/WXRIW__Lyricify-Backgrounds.md` §2.11、§6.2）。它是 Apache-2.0，结构和常数照着实现，改动处都在源码注释和本文里写明。
- 声音来源复用灵动岛音浪「跟随音乐跳动」那条进程级 tap（`RealAudioMeter`），同一个播放器不建第二条。
- 音频对齐（`AudioAlign/`）那条立体声 tap 没动。

这一篇记行为、参数从哪来、对 Lyricify 的改动和理由、验证结果，以及留给用户在真机上跑的步骤。图和原始数字在本机 scratchpad 的 `backdrop-pulse/`（不入库）。

## 1. 结论速览

- **开关**：「歌词显示 › 歌词窗口 › 背景 › 随音乐律动」（`np:lyricsWindowBackgroundFollowsMusic`），默认关。
  - 只在动态背景开着、系统是 macOS 14.2+ 时出现（同「背景亮度」的 RowGate；系统不支持时不进搜索结果）。
  - 开着又能确定没授权「仅系统录音」时，下面一行橙字提示 + 按钮，用 `SystemAudioRecordingPermission` 的状态和动作。
  - 拨开开关的那一下去要授权（同音浪开关）；用户没操作时不弹。
- **读声音**：背景只在窗口看得见、动态背景开着、正在播放、没开「减弱动态效果」时向 `RealAudioMeter` 登记，跟音浪共用一条 tap。有背景在要时按结果的节奏每秒读 120 次（只有音浪时照旧 30 次）。
- **检测**：Core 的 `BassPulseDetector`，纯计算，流式处理。
  - 每秒约 120 份 0…1 的响应，每份带采样的主机时刻。
  - 照 Lyricify 的三路检测 + 确认，改了四处（§3.2）。
  - 合成信号上（44.1k / 48k / 96k 一致）：
    - 规律的底鼓串每拍一个脉冲，起音后 9–23 ms 响应过半；
    - 持续的低音停在 10% 的地板；人声、静音是 0；
    - 纯粉噪偶尔冒一点，画面最多 1.5–2.0%。
- **画面**：Core 的 `StageBackdropPulseFollower` 把响应平滑成 0…1。
  - 缩放 = 1 + 0.33 × v² × 0.45，乘进三份副本的模型矩阵（CPU 上算 uniform，着色器没改），底图不跟。
  - 强的底鼓到 1.148，两拍之间落回 1.01 左右。
  - 有脉冲时 60 fps，没有时照旧 30 fps。
  - 暂停、看不见、减弱动态效果、没有新结果时照同一条衰减回到 1：0.77 秒内看不出，一帧最多落满格的两成，不跳。
- **时间**：背景每帧取「显示时刻 − 输出延迟 + 40 ms」之前的结果。
  - 合成混音上，底鼓之后画面升到一半要 42–46 ms（检测 + 平滑本身，selftest 钉着 ≤ 48 ms）。
  - 输出延迟上百毫秒的设备（蓝牙、AirPlay），40 ms 提前量整个补回来。
  - 这台机器默认输出是内建扬声器，实测输出延迟 13.7 ms，补不了，见 §5。
- **预览**：设置页预览没有真实音频，开关开着时放 100 BPM、八成力度的合成节拍。
- **调试**：
  - `debug/backdrop-pulse?bpm=&strength=` 注入合成节拍，`?live=1` 读真实音频，`?off=1` 交还；只进测试窗。
  - `debug/state` 的 `backdropPulse`、`realAudio` 两节。
- **真机**：用户已授权「仅系统录音」。装机后在测试窗里被动观察了真实音频驱动的律动，见 §11.3。

## 2. 文件

| 文件 | 内容 |
| --- | --- |
| `LyrimuseCore/Util/BassPulseDetector.swift` | `BassPulseDetector`（检测）、`BassPulseTimeline`（带时刻的结果，加锁，两条线程各用各的）、`BassPulseHostClock`（mach 时间 ↔ 秒） |
| `LyrimuseCore/LyricsStage/Backdrop/StageBackdropPulse.swift` | `StageBackdropPulseFollower`（画面那一侧的平滑）、`StageBackdropSyntheticBeat`（合成节拍） |
| `LyrimuseCore/LyricsStage/Backdrop/StageBackdropParameters.swift` | 新参数 `bassPulse*`（§4），调参文件 `lyrimuse-stage-backdrop.json` 能覆盖 |
| `LyrimuseCore/LyricsStage/Backdrop/StageBackdropGeometry.swift`、`…Uniforms.swift`、`…Encoder.swift` | `StageBackdropGeometry.pulse(_:)`；`make(…, pulseScale:, pulseLevel:)`；`encodeFrame` / `StageBackdropSnapshot.render` 带脉冲 |
| `LyrimuseCore/Local/ProcessAudioTap.swift` | `SampleRing` 加累计帧数、最近一块的主机时刻、`read(from:)`、`snapshot(last:)`；容量 2048 → 16384；IO 回调把 `mHostTime` 交给环（只这几处） |
| `LyrimuseCore/LyricsStage/LyricsWindowStyle.swift` | `LyricsWindowBackdropStyle.followsMusic` / `pulses` |
| `LyrimuseCore/Models/LyrimuseDeepLink.swift` | `debug/backdrop-pulse` 三种写法 |
| `lyrimuse/UI/RealAudioMeter.swift` | 两类消费者、分析频率、`analyzePulse`、`pulseTimeline`、授权 |
| `lyrimuse/LyricsStage/Backdrop/StageBackdropView.swift` | `pulseMode` / `pulseOverride`、登记、每帧推平滑器、帧率、截图带脉冲、`pulseDebugState` |
| `lyrimuse/LyricsStage/StageLyricsWindowController.swift` | 设置 → 背景的脉冲来源；调试注入 |
| `lyrimuse/LyricsStage/LyricsWindowStagePreview.swift` | 预览放合成节拍 |
| `lyrimuse/UI/LyricsWindowSettings.swift` | `LyricsWindowPulseRows`（开关 + 没授权时的提示） |
| `lyrimuse-selftest/BackdropPulseTests.swift` | selftest 组 `backdrop-pulse` |

## 3. 检测（`BassPulseDetector`）

### 3.1 Lyricify 的结构

每 1/120 秒出一份（跳步 = 采样率 / 120 取整，48 kHz 是 400 个采样）。三路各算一个响应，取最大值，再确认：

1. **包络**：低频 25–190 Hz、参考 190–760 Hz 各平方后过包络（起音 6 ms、释放 45 ms）。
2. **短窗 FFT**：2048 点 Hann。
3. **长窗 FFT**：4096 点 Hann。

FFT 两路分五段：LowBass 30–105、BassNote 75–155、UpperBass 145–210 Hz；参考 155–380（×2.3）、380–760 Hz（×1.6）。低频 = max(LowBass, BassNote × 0.9) + min(UpperBass, 那个 × 1.35) × 0.2。

每一路：

- `response = level × confidence × (0.1 + 0.9 × transient)`；
- `level`：低频电平 −50…−18 dB 映到 0…1（smoothstep）；
- `confidence`：低频比参考高多少（0…8 dB）；急剧起音（一份里涨 7–14 dB、电平 ≥ −45 dB，90 ms 释放）时另有 ×0.9 的加成；
- `transient`：比慢基线高多少（1.2…7 dB），扣掉参考频段同时涨的部分；慢基线往上追 1.1 秒、往下落 0.16 秒。

确认：包络和短窗一路 ≥ 0.72、另一路 ≥ 0.32 时立刻放行，否则取最近三份的中位数（三取二）。

### 3.2 改动和理由

| 改动 | 理由 | 合成信号上的变化 |
| --- | --- | --- |
| 包络那一路的两个频段改成真正的带通（二阶高通 + 二阶低通串联） | 原来「低通 190 − 低通 25」「低通 760 − 低通 190」两个低通相位不同，减出来的参考频段漏进大量 100–200 Hz。底鼓开头那段扫频（150 Hz 往下）被算成参考占优，确认要晚一拍 | 从起音到响应过半：长底鼓 26 → 17.6 ms；混进贝斯、人声、粉噪时 34 → 17.6 ms |
| 两路 FFT 的起音门槛 1.2–7 dB → 2.5–8 dB（包络那一路不变） | 三五个频点的功率估计本身有几 dB 起伏，纯粉噪时被当成起音；包络那一路稳得多 | 粉噪的画面晃动 1.95% → 1.49%；底鼓的检出和时刻不变 |
| FFT 点数随采样率放大（88.2k / 96k 翻倍，176.4k / 192k 四倍） | 窗长、频点宽度保持 48 kHz 那一档；96 kHz 下 2048 点只有 21 ms、LowBass 只落两个频点 | 44.1k / 48k / 96k 的检出、时刻、画面一致（§11.1） |
| 滤波器、包络、分贝用双精度；每份的时间步按实际跳步算 | 25 Hz 低通在 96 kHz 下单精度系数不够；44.1 kHz 的跳步是 367 个采样，不是整 1/120 秒 | — |
| 输入先乘 0.5 | tap 的单声道 mixdown 是左右相加（音浪那边实测峰值过 1），乘 0.5 折回 Lyricify 的声道平均，电平门槛才对得上。真机上 `debug/state` 的 `realAudio.engine.pulse.bassDB` 可以核对 | — |
| 不在检测器里做输出延迟 | 结果带帧号交回，时间戳和「现在 − 输出延迟」由调用方算（§5），检测器保持纯计算 | — |

**分块无关**：一次喂 1、97、512、4096 个采样，结果逐份相同。帧号接不上（丢了采样、换了 tap）就从头来。

**热身**：慢基线从静音那一档起步，一首歌头一两下底鼓的响应会拖长（三四百毫秒）。约一秒后进入稳态，selftest 从第三拍起看。

### 3.3 合成信号（全是程序生成的，没有录音）

| 信号 | 结果（44.1k / 48k / 96k） |
| --- | --- |
| 长底鼓（150 → 50 Hz 扫频，120 ms 衰减，像 808），120 BPM | 每拍一个脉冲；起音后 18–23 ms 响应过半；下一拍之前落到 0.2 以下 |
| 短底鼓（125 → 55 Hz，60 ms 衰减，带 4 ms 击打声），120 BPM | 每拍一个脉冲；9–18 ms 过半 |
| 短底鼓混进贝斯（每秒换音）、人声（220 Hz）、粉噪 | 40 ms 内认出 ≥ 90% 的拍（48k 14/14，44.1k 13/14）；画面升到一半 42 ms（48k）/ 46 ms（44.1k） |
| 持续的低音（55 + 110 Hz） | 起头那一下之后停在 0.1（Lyricify 的「持续低音 10%」），画面 < 1.001 |
| 慢慢换音的贝斯 | 画面 < 1.005 |
| 只有人声（基频 130 / 220 Hz，带颤音和音节起伏） | 响应 < 0.05 |
| 只有粉噪 | 画面最多 1.015（44.1k）/ 1.020（48k），底鼓的七分之一 |
| 静音 | 一份份照出，全是 0；画面一直是 1 |

混音里的底鼓过检测器平均下来是一个约 100 ms 的脉冲：40 ms 左右到顶，110 ms 落到三成，下面垫着贝斯那 0.1。单独一下底鼓、前后全是静音时，`level` 跟着电平走，响应会拖成三百多毫秒的平台，不像正常的歌。合成节拍按混音里的形状做（§8）。

## 4. 画面（`StageBackdropPulseFollower`）

### 4.1 平滑

照 Lyricify 的 `GetImageScales`：

1. 最近几份加权；
2. 目标取「这一份」和「衰减着的旧目标」的较大者，两条通道各自衰减；
3. 当前值往目标追；
4. 过 smootherstep（6x⁵ − 15x⁴ + 10x³）；
5. 两条通道 9:1 混；
6. `scale = 1 + 0.33 × v² × 倍数`。

改动：

- **连续时间**：Lyricify 每画一帧（60 fps）走一步。这里每份结果在它自己的时刻进来，两份之间按闭式解推（目标 τd 指数衰减，当前值以 τf 一阶追目标）。所以 30 / 60 / 120 / 150 fps 下同一时刻的缩放一样（selftest 最大差 7e-16）。
- **时间常数按 120 fps 折**：Lyricify 每帧把目标乘 0.98 / 0.99、往目标追 50%。
  - 按 60 fps 折：0.825 / 1.66 / 0.024 秒。两拍之间落不下去，120 BPM 的底鼓串看着像一直放大着，每拍起落只剩 0.04–0.09。
  - 按 120 fps 折（`bassPulseReleaseSeconds` 0.4125、`bassPulseAttackSeconds` 0.012）：120 BPM 两拍之间落回 1.01 左右。
- **加权少一份**：Lyricify 是四份 0.1 / 0.2 / 0.3 / 0.4，这里三份 0.2 / 0.3 / 0.5。
  - 混音上画面升到一半：53 → 44 ms。
  - 纯粉噪的晃动：1.3% → 2.0%，都看不出来。
  - 内建扬声器的输出延迟只有十几毫秒，补不回来（§5），这几毫秒直接就是画面晚于声音的量。
- **停稳后归零**：关着（gate 关）时只衰减；画面上看不出（缩放差 < 万分之一）、往后也不会再冒出来时归零。
- **晚到的结果**：比平滑器的时刻早、但不早于 0.25 秒（Lyricify 的 `MissingReportSeconds`）的，在当下补进来；更早的不要。

### 4.2 强度

| 倍数 `bassPulseScale` | 强的底鼓 | 混音里一拍：拍前 → 最大（起落） | 拍前 → 最大，整体亮度变化（色斑封面 / 暖色 / 亮色） |
| --- | --- | --- | --- |
| 0.4 | 1.131 | 1.006 → 1.131（0.125） | +1.5% / — / — |
| **0.45（默认）** | **1.148** | **1.006 → 1.147（0.141）** | **+1.7% / +1.7% / −0.1%** |
| 0.6 | 1.196 | 1.009 → 1.196（0.188） | +2.4% / +2.1% / −0.2% |
| 1（Lyricify 的默认倍数） | 1.327 | 1.014 → 1.327（0.313） | +3.9% / +3.0% / −0.2% |

数字来自 selftest 的取景模式（`LYRIMUSE_BACKDROP_PULSE_SHOTS`）：合成短底鼓 120 BPM 混上贝斯、人声、粉噪，过检测器和平滑器，按 240 fps 采样；亮度是 640×400 一帧的平均亮度（Rec.709）。Lyricify 自己的默认（倍数 1、按 60 fps 折的常数、四份加权）在同一段混音上约是拍前 1.16 → 最大 1.31，起落约 0.15。

- 选 0.45：每拍起落（0.14）跟 Lyricify 默认那一档（约 0.15）差不多。它回落慢，起落叠在一直放大着的 +16% 上；这里每拍落回 1。
- 0.6、1 时每拍胀到 1.20、1.33，2 Hz 地一下一下胀，看久了晃眼。
- 对照图：`backdrop-pulse/shots/blobs-pair-s*.png`（左：拍前，右：最大）。

### 4.3 不做的联动

考虑过 YouLy+ 那种低频时略提亮、提饱和（`repos/ibratabian17__YouLyPlus.md`），留了参数 `bassPulseBrightness`（压黑按脉冲减轻），默认 0。

实测提亮 0.15 时，每拍整体亮度 +6.5–9.6%，而只缩放时在 ±4% 以内（上表）。不做的理由：

- 一闪一闪，晃眼；
- 歌词按 plusLighter 叠在背景上，亮度跟着跳，歌词的对比度每拍都在变；
- Lyricify（离 Apple Music 最近的参照）只缩放。

### 4.4 帧率与停表

- 有脉冲（平滑器还没落稳，或开着、最近一秒里有声）时按 `bassPulseFramesPerSecond`（60）出帧，没有时照旧 30。
- 读真实音频但一直静音（没授权）时不提帧率。
- 暂停时动画时钟停住（转动、扭曲不走），但脉冲的回落画完才停表（`needsContinuousFrames` 多了 `!pulseSettled`）。

## 5. 时间戳与延迟

链路：

1. tap 的 IO 回调把每块采样连同 `mHostTime`（这一块第一帧的主机时刻）写进 `SampleRing`。
2. 分析队列每 1/120 秒读一次新采样，交给检测器。
3. 每份结果的时刻 = 锚点 + 帧号差 / 采样率。`mHostTime` 无效、或跟回调到达的时刻差出半秒以上时，按到达时刻往回推这一块的时长。
4. 结果写进 `BassPulseTimeline`。
5. 背景每帧（display link 的 `targetTimestamp`，即这一帧上屏的时刻）取 `显示时刻 − 输出延迟 + bassPulseLeadSeconds` 之前的结果。

- **输出延迟**：`ProcessAudioOutput.defaultOutputLatencySeconds()`（设备延迟 + 安全偏移 + 缓冲），每 2 秒随 retarget 刷新一次，挂在时间线上。
- **提前量 40 ms**：检测 + 平滑从底鼓到画面升到一半约 44 ms（混音，§3.3）。结果已经到了时，提前量把它补回来。宁可画面略早：画面早于声音比晚于声音难察觉得多（ITU-R BT.1359 的可察觉门槛：声音领先 45 ms、落后 125 ms）。
- **这台机器的读数**：默认输出 MacBook Pro 扬声器（内建），48 kHz，延迟 70 + 安全偏移 74 + 缓冲 512 = 656 帧 = **13.7 ms**（只读设备属性，没放音）。
- **内建扬声器上的预算**：
  - 输出延迟只有 13.7 ms，结果往往还没到：一块 512 帧（10.7 ms）收齐才交上来，分析队列平均再等 4 ms。
  - 画面看到的大约是「此刻听到的声音之前 7–10 ms」的那一份。
  - 再加检测 + 平滑本身：底鼓之后约 30–35 ms 画面开始动，约 55 ms 升到一半。
  - 动起来那一下在 45 ms 内；升到一半略晚于目标。
- **蓝牙、AirPlay**（输出延迟上百毫秒）：结果早就到了，提前量全额生效，升到一半比声音早几毫秒到晚几毫秒。
- **tap 的时刻到底是交给设备的时刻还是出声的时刻，要真机确认**（同 `10-audio-alignment.md` §2）。按交给设备的时刻算的，所以要加输出延迟。如果真机上发现画面整体晚了一个输出延迟（蓝牙时很明显），说明 tap 的时刻已经是出声时刻，把 `analyzePulse` 里的时刻和背景的取法改成不加输出延迟。

## 6. 共用一条 tap（`RealAudioMeter`）

- **两类消费者**：
  - 灵动岛音浪：`EqualizerBarsNSView` 来登记，照旧受 `notchEqualizerFollowsAudio` 管，要 5 段电平；
  - 歌词窗口背景：`StageBackdropView` 来登记，要低频脉冲。
  - 有一类要就开 tap；同一个播放器只建一条（`ProcessAudioTap(processObjects: targets` 只有一处）；两类都不要了照旧 3 秒后拆。
- **背景什么时候登记**：`pulseMode == .liveAudio`（开关开着、动态背景开着、系统支持，控制器设），并且在播、没开减弱动态效果、背景没藏起来、窗口看得见。看得见的判据同背景停表那一套（遮挡状态 + 几乎整扇被盖住）。
- **分析频率**：有背景在要时每 1/120 秒读一次（定时器误差不超过间隔的四分之一），只有音浪时 1/30 秒。电平和脉冲各在有人要时才算。
- **采样环**：容量 2048 → 16384（48 kHz 下 0.34 秒），背景读慢了几百毫秒也不丢。音浪改用 `snapshot(last: 2048)`，行为不变。
- **授权**：背景开关从关拨到开的那一下建一个全局 tap 读 1.5 秒，触发系统授权框（同音浪开关）。`likelyDenied`（播放器在出声、tap 一直静音满 3 秒）两类消费者都能触发；两个开关都关了才清。

## 7. 设置、权限、登记

- **AppSettings**：`lyricsWindowBackgroundFollowsMusic`，默认关（`defaultLyricsWindowBackgroundFollowsMusic`）。
- **ConfigPortability**：登记成这台机器的偏好，不随配置搬家。开着就要这台机器的「仅系统录音」授权，带去新机器会在第一次播放时突然弹框，同音浪开关。
- **遥测**：「改过的设置」名单里加了这一项。
- **「恢复默认」**：关掉（它在背景那一组）。
- **设置页**：`LyricsWindowPulseRows`，在「背景亮度」下面，同一个 `if settings.lyricsWindowDynamicBackground`。
  - 提示行只在开关开着、而且能确定没授权（没问过、拒绝了、授权失效；TCC 查不到时音浪那条旁证说一直只读到静音）时出现。
  - 按钮文字和动作跟「权限与服务」那一行同一份：没问过时弹系统授权框，拒绝过 / 授权失效时开系统设置。
  - 提示行看得见时每 2 秒、回到前台时重读授权。
- **搜索目录**：`SettingsSearchCatalog.lyricsWindowPulseTitleKey`，RowGate 同「背景亮度」（动态背景关着时落到「动态背景」那一行）；macOS 14.2 以下不进搜索结果（同「跟随音乐跳动」）。`shared/settings-catalog.json` 重新导出。
- **功能清单**：新加一项 `lyrics-window-music-pulse`（16 种语言），默认关，`check` 指向这个设置；`docs/feature-list*.md` 重新生成。
- **按钮台账**（`shared/quick-controls-ledger.json`）：不加面板格子和快捷按钮，理由同「跟随音乐跳动」。
- **本地化**：
  - 新加两条：「随音乐律动」和它的说明；
  - 换键两条（`--rename`）：「权限与服务」系统录音那一行的用途说明（两件事 → 三件事），Info.plist 的 `NSAudioCaptureUsageDescription`。后者连同 `generate-strings.py` 的 `INFO_PLIST_KEYS`、`build.sh` 里的英文原文一起改。

## 8. 预览

设置页最上面那张预览（`LyricsWindowStagePreview`）放的是合成示例，没有真实音频。开关开着时，背景放 `StageBackdropSyntheticBeat`：

- 100 BPM、八成力度；
- 每拍 20 ms 爬到力度、顶到 80 ms、按 25 ms 落下去（混音里的底鼓过检测器的形状，selftest 钉着）。

设置窗口看不见时跟着停（预览的 `isAnimating` 跟 `previewHostVisible` 走，gate 关上就只衰减）。

## 9. 调试

- `debug/backdrop-pulse?bpm=120&strength=1`：往测试窗的背景注入合成节拍（BPM 30…240、力度 0…1，不给按 120 / 1），不碰音频、不看开关。
- `debug/backdrop-pulse?live=1`：测试窗当作开关开着读真实音频，窗口压在墙纸后面也读（被动观察用）。
- `debug/backdrop-pulse?off=1`：交还给设置。`debug/restore` 也交还。
- **只进测试窗**：调试舞台窗（`debug/stage-window`），或隐身开（压在墙纸后面）的歌词窗口。用户自己开着的歌词窗口不碰。
- **`debug/state`**：
  - `backdropPulse.lyricsWindow` / `.stageWindow`：来源、gate、有没有在读真实音频、这一刻的缩放和脉冲值、帧率、输出延迟、提前量、最新一份响应和它晚了多久；
  - `recent`：读真实音频时，最近 4 秒里几个脉冲、间隔中位数、折合的拍速、响应均值和最大值。只有从响应里数出来的数，不含采样。
  - `realAudio.engine`：两类需求、分析频率、检测器的采样率和 FFT 点数、短窗的低频电平（dB）、时刻是不是取自 `mHostTime`、那一块晚到了多少毫秒。
- **截图**：`debug/snapshot` 截背景时先把脉冲推到此刻，再离屏画一帧。连着截几张就是一拍里的不同时刻，窗口压在墙纸后面也行。

## 10. 隐私

- 采样只在 `SampleRing`（tap 那一份环）和检测器里那一小段 FFT 窗里，在内存里；不写盘、不出进程、不进日志。
- 时间线里存的是每 1/120 秒一个 0…1 的数，最多 4 秒。
- `debug/state` 只写从响应里数出来的概况。
- selftest 钉着：检测器、平滑器、meter、tap 这几个文件里没有写文件的 API，检测器和平滑器不打日志。
- 测试信号全是程序生成的（扫频底鼓、正弦贝斯、谐波人声、粉噪），没有录音，也没有歌词。

## 11. 验证

### 11.1 selftest

- 新组 `backdrop-pulse`：
  - 检测器（44.1k / 48k / 96k 各跑一遍合成信号，§3.3）；
  - 分块无关、帧号接不上从头来、坏值；
  - 时间线；
  - 平滑器（跟帧率无关、满格、两拍之间落回、关掉之后单调回落不跳、0.77 秒停稳、停稳后正好是 1、往回走不推、晚到 0.25 秒以上不要、藏了几秒再出来不跳、关着读过的不补）；
  - 合成节拍跟检测器同一个形状；
  - 几何与 uniform（缩放 1 时字节不变、三份模型矩阵和逆矩阵乘上缩放、底图和调色不动）；
  - 参数与调参文件；调试深链；
  - GPU：放大 1.25 倍的旋转 pass 逐纹素对照 CPU 镜像，最大差 0.57 / 255；整帧以中心为原点变化；
  - 接线契约。
- 全量结果见 §11.4。

### 11.2 装机截图（合成节拍）

（装机后补）

### 11.3 真实音频（被动观察）

（装机后补）

### 11.4 全量 selftest

（补）

### 11.5 留给用户在真机上跑的步骤

（补）

## 12. 已知不足

（补）

## 进度（暂停于 2026-11-29）

### 已完成

- **Core**：
  - `Util/BassPulseDetector.swift`（检测器、时间线、主机时钟）；
  - `Backdrop/StageBackdropPulse.swift`（平滑器、合成节拍）；
  - `StageBackdropParameters` 的 `bassPulse*` 参数；
  - 几何、uniform、编码器带脉冲缩放；
  - `LyricsWindowBackdropStyle.followsMusic`；
  - 深链 `debug/backdrop-pulse`（`bpm/strength`、`live=1`、`off=1`）。
- **`ProcessAudioTap.swift`**（持 audio-tap 锁改的，已释放）：采样环 16384、主机时刻锚点、`read(from:)`、`snapshot(last:)`。
- **App**：
  - `RealAudioMeter`：两类消费者共用一条 tap，有背景时 120 Hz；
  - `StageBackdropView`：来源 / 登记 / 60 fps / 回落 / 截图 / 状态；
  - 控制器：只有真窗口读真实音频，调试注入只进测试窗，`debug/state` 的 `backdropPulse`；
  - 预览放合成节拍；
  - 设置行 `LyricsWindowPulseRows`（开关 + 没授权提示）；
  - `DebugDeepLinks` 处理三种深链，`debug/restore` 交还。
- **设置登记**：
  - AppSettings（默认关）、遥测名单、ConfigPortability（机器本地）、恢复默认；
  - 搜索目录 + RowGate + 14.2 以下过滤，`settings-catalog.json` 已重新导出；
  - 功能清单新项（16 种语言），`docs/feature-list*.md` 已重新生成；
  - 按钮台账。
- **本地化**：
  - 新加 2 键；
  - `--rename` 2 键：权限用途说明「两件事 → 三件事」，Info.plist 用途说明（连 `INFO_PLIST_KEYS`）。
- **其他**：
  - selftest 组 `backdrop-pulse`（129 条断言），已登记进 `main.swift`；
  - README 索引已加行；
  - 本文 §1–§10 已写。
- **调参定案**：带通、FFT 起音门槛、120 fps 常数、三份加权、倍数 0.45、不提亮、提前量 40 ms。
- **真机读数**：默认输出为内建扬声器，输出延迟 13.7 ms。

### 进行中

- **停在哪一步**：在等 install 锁，拿到后要做以下几件：
  1. 改 `build.sh` 的英文用途说明；
  2. 装机；
  3. 跑 `scratchpad/backdrop-pulse/session.sh`：合成节拍截图 → 被动看真实音频 → restore。
- **install 锁**：等锁的循环在 20:46:46 拿到过一次，暂停时什么都没做就立刻释放了。
- **改了一半的文件**：没有，代码改动都是完整的。
- **最近一次编译**：通过（全量 `swift build`，约 20:23）。
- **最近一次全量 selftest**：71 组，22716 条断言，5 条 FAIL：
  - 3 条：lastfm 那年今日计划，跟时区有关，原本就红；
  - 2 条：`build.sh` 的英文还没改，跟 catalog 不一致（`backdrop-pulse` 契约、`contracts-core` 本地化守卫）。在改 `build.sh` 之前，别人跑全量也会看到这 2 条。
- **已装的 App**：同事约 20:0x 装的，已经带着本功能的中间版本。

### 待做

1. **改 `build.sh`**（持 install 锁）：约 1018 行英文改成
   「Cantilena analyzes what the player is playing, on this Mac only, to correct lyric timing and make the notch audio wave and the lyrics window background move with the music. Audio is never recorded, saved or uploaded」
   （跟 catalog 的 en 一字不差）。改完重跑全量 selftest。
2. **装机并确认窗口恢复**：`LYRIMUSE_VERSION=1.15.0 ./build.sh`。对照 `scratchpad/backdrop-pulse/state-before-install.json`：
   - 歌词窗口关着；悬浮歌词开着；灵动岛、菜单栏关着；
   - 当时还有同事隐身开的调试舞台窗。
3. **屏上测试**：
   - `session.sh synthetic`：checkpoint → 墙纸后调试舞台窗（夹具 + `shots/blobs-artwork.png`）→ 120 / 100 BPM 连拍 + 状态；
   - 用户放歌时跑 `session.sh live`，被动观察。要记的读数：
     - `realAudio.engine.latencyMs`、`pulse.hostTimed`、`arrivalLagMs`、`bassDB`；
     - `backdropPulse.stageWindow.recent.bpm`。
   - 最后 `session.sh restore`。
4. **补文档**：§11.2–§11.5（截图路径、真实音频读数、全量结果、留给用户的真机步骤）和 §12；可选补一张设置页「随音乐律动」那一行的截图。

### 已知问题

- **内建扬声器上的延迟**：输出延迟 13.7 ms，提前量补不回来。按模型，底鼓之后约 30–35 ms 开始动、约 55 ms 升到一半，后者略超 45 ms 的目标。要再快得让 tap 的 IO 回调直接叫醒分析，这要改 `ProcessAudioTap`，没做。
- **没在真机上核实的假设**：
  - tap 的时刻是「交给设备」还是「出声」；
  - 单声道 mixdown 是左右相加（输入乘 0.5 的依据）。
- **别人的新设置还没登记**：`gen-feature-list.py --check` 和 `check-quick-controls.py` 报了几项，都不是本功能的：
  - 「开头几句校正」「计算完整逐字时间」；
  - 「系统录音权限」行的按钮台账；
  - 「屏幕录制权限」「随背景自动调整」；
  - 已删的「匹配算法」还在台账里。
