# OBS 输出改用歌词舞台：悬浮歌词样式、歌词窗口样式

OBS 输出原来是另一套东西：App 推歌词数据，网页自己用 HTML / CSS / JS 照**旧悬浮歌词**的版式画（背景卡、描边、四行字重、卡拉OK……）。旧悬浮歌词已经退役（`08-overlay-polish.md`），这一条还停在旧样子，而且跟 App 里看到的永远对不齐。

这一篇把 OBS 输出改成歌词舞台（`02-implementation-plan.md` 的那套引擎）离屏出帧，网页只负责把帧放出来：

- 同一个 OBS 服务给两个地址：**悬浮歌词样式**（透明底，跟悬浮歌词的设置走）和**歌词窗口样式**（跟歌词窗口的设置走）。
- 排版、栅格化、动效都是 App 里那一套 Swift 代码，以后引擎改参数、改动效，OBS 里自动跟着变。
- 旧的 OBS 页面画法、旧样式数据、「OBS 输出样式」那一大套设置整块退役。

## 1. 结论速览

- **路线**：推画面（§3 的 a）。离屏按固定帧率把舞台画进 IOSurface，硬件 H.264 编码，经已有的 WebSocket 推给浏览器源；网页用 WebCodecs 解码，放进 WebGL 画布。
  - 两种样式同一条管线；区别只在场景（`StageOverlayScene` / `StageListScene` + Metal 背景 + 左栏）和透明。
  - **透明**：颜色和 alpha 上下拼进一帧普通视频（中间隔 16px、按 16 对齐），网页在 WebGL 里合回预乘 alpha。OBS 的 CEF 不认带 alpha 的 HEVC，这样 H.264 硬件编解码照用。
  - 解码不了 H.264 的浏览器（不是安全上下文：别的电脑用 `.local` / IP 打开）退回逐帧 JPEG，拼帧的几何一样。
- **地址**：端口、密钥、局域网开关都沿用 OBS 那一份。
  - `http://localhost:3940/` → 悬浮歌词样式（**已有的 OBS 链接不用改**）；
  - `http://localhost:3940/window` → 歌词窗口样式。
- **尺寸、帧率**（设置里各选一档，默认加粗）：
  - 悬浮歌词样式：1280×360、**1920×540**、2560×720、3840×1080、1920×1080（整幅画布）；
  - 歌词窗口样式：1280×720、**1920×1080**、2560×1440、3840×2160；
  - 帧率 24 / **30** / 60。
  - 画布按点算：宽 1280pt 为 1 倍，1920 宽就是 1.5 倍。字号这些都是屏上同一套点数。
- **歌词窗口样式的两个选项**：**显示封面和歌名**（左栏，默认开；播放控制、进度条、音量在直播里点不了，不画）、**透明背景**（默认关；开了不画背景，用悬浮歌词那条的透明拼帧）。
- **时间**：不减输出设备延迟、扣掉「全部播放器」那档偏移（OBS 收的是进耳机之前的声音，同原 OBS 那条）；再按网页报的「从画到上屏」提前画。
- **只在有人看时干活**：没有浏览器源连着就不建渲染器；OBS 里这个源不可见（`obsSourceVisibleChanged`）或标签页藏起来时停画；停播、暂停而且画面停稳了也不出帧（网页留着最后一帧）。
- **停播、广告、口白**：悬浮歌词样式整块淡出（暂停时照「暂停时隐藏」）；歌词窗口样式只剩背景和左栏（左栏照歌词窗口写「广告中」、电台台名）。都不写「暂无歌词」「歌词引擎未运行」这类状态句：那是给自己看的，不该出现在直播画面里。
- **安全**：CSP 一项没改；默认只听本机，局域网要显式打开，别的设备要带密钥，跟原来一样。

## 2. 改之前

| 部分 | 位置 | 做什么 |
| --- | --- | --- |
| 服务 | `WebLyrics/WebLyricsServer.swift` | `.screen`、`.obs` 两个实例，各占一个端口，开关、局域网、密钥、端口各自存 |
| 网页歌词副屏 | `WebLyricsScreen.swift` + `WebLyricsVideoEncoder.swift` | 离屏画旧歌词窗口的图层树（`CARenderer`），H.264 / 逐帧 JPEG 推画面帧；码率控制、提前画、放帧余量都在这条上 |
| OBS | `WebLyricsObsFeed.swift` + Core `WebLyricsObsPayload.swift` | 推 `style` / `track` / `pos` / `song` 四种 JSON |
| OBS 页 | `WebLyricsPages.obsPage()` | 约 450 行 JS：背景卡、描边（SVG 滤镜）、卡拉OK 渐变、换句上移、彩虹、歌名卡、对唱留白…… |
| OBS 样式设置 | 悬浮歌词设置页底部折叠的「OBS 输出样式」 | 旧悬浮歌词那一整套：主题、字体、颜色、描边、毛玻璃、卡拉OK、彩虹、宽度、换句动画、读音 / 译文 / 下一句的大小和间距…… |

问题：

- **长得不一样**：新悬浮歌词没有卡片，靠弥散阴影；有抬升、长音放大辉光、逐行弹簧、对唱栏；这些 JS 都没有。
- **会越走越远**：引擎每改一个参数，JS 那份就要再抄一遍，抄不全、抄不准。
- **两套设置**：用户在「悬浮歌词」里调好的样子，OBS 里看不到；要去「OBS 输出样式」再调一遍旧版式。

## 3. 两条路

### 3.1 (a) 推画面

离屏按固定帧率把舞台画出来，编码后推给浏览器源。

- **歌词窗口样式**：不透明，直接沿用副屏的 H.264 视频流。
- **悬浮歌词样式**：要透明。OBS 的浏览器源是 CEF（Chromium），不认带 alpha 的 HEVC，VP9 / AV1 带 alpha 苹果的硬件编码器也不出。可行的两种：
  - **颜色和 alpha 拼进一帧普通视频**（选这个）：硬件 H.264 编码；网页 WebGL 里取颜色那半、alpha 那半合成预乘 alpha。
  - **逐帧 PNG**：自带 alpha，但 1920×540@30 的 PNG 编码在 CPU 上做，一秒几十到上百毫秒 CPU、码率几十 Mbps，直播时不能接受。

### 3.2 (b) 推素材加状态

Swift 排好版、栅格化好每行的位图（字、阴影、辉光），连同每帧每个图层的变换、不透明度、填色进度推过去，网页只做合成。

- 舞台是一棵 Core Animation 图层树：行 → 词 → 音节 → 字形四级，扫线是渐变遮罩，景深是模糊滤镜，窗口文字是加亮合成（plusLighter），弥散阴影是两层模糊剪影，背景是 Metal 四个 pass。网页要合成，就得在 WebGL 里把这些语义（遮罩、滤镜、合成模式、层级不透明度相乘）再实现一遍。
- 这正是任务要避免的「JS 里再实现一遍引擎」，只是从排版挪到了合成：引擎加一种效果（换一种合成模式、加一层辉光），网页就要跟着改，迟早漂。
- 歌词窗口样式还要 Metal 背景，那一块无论如何得推画面。

### 3.3 比较

| | (a) 推画面 | (b) 推素材加状态 |
| --- | --- | --- |
| 保真 | **逐像素一样**：同一棵图层树、同一个渲染器（`CARenderer` 就是窗口服务器那一套合成） | 合成语义要在 WebGL 里重写，模糊、加亮合成、遮罩的边缘行为难以对齐 |
| 跟引擎走 | **自动**：引擎改什么，帧里就是什么 | 每加一种效果都要改网页 |
| App 开销 | 每帧：主线程走一步场景（同屏上的悬浮歌词，约 0.5ms）、GPU 合成一帧、硬件编码；1080p30 实测量级见 §8 | 每帧只发几 KB 状态；换句时发位图 |
| 浏览器开销 | 硬件解码一路视频 + 一次纹理上传、一次全屏绘制 | 每帧几十个四边形 + 多 pass 模糊；CEF 在 OBS 里的 GPU 预算本来就紧 |
| 延迟 | 编码 + 本机回环 + 解码 + 放帧余量，本机 60–120ms；**按网页回报提前画抵掉**（副屏那套，19 章决策 28） | 低（只差状态到达） |
| 透明 | 拼帧，多一倍像素，但都是硬件做 | 天然透明 |
| 断线重连 | 重连后要一个关键帧（编码器最多每秒插一个） | 重连后要重发全部位图 |
| 带宽 | 本机回环无所谓；局域网 JPEG 退路几 MB/s | 小 |

**选 (a)，两种样式都走它。** 理由：

1. 任务的第一条要求是「跟 App 里一模一样，并且以后自动跟着变」。(b) 在结构上做不到，(a) 天然满足。
2. 开销可控：编码、解码都是硬件；悬浮歌词那条大部分像素是透明的，H.264 对静止的大片黑区几乎不花码率；没人看、看不见、画面停稳时都不画（§4.9）。
3. 延迟可以抵掉：副屏已经有一套「网页报从画到上屏多久、App 提前画」的机制，直接接上。
4. 副屏那条的编码器、码率控制、在途上限、提前画、预测切帧都现成，复用比 (b) 新写一套协议少很多代码，风险也小。

## 4. 设计

### 4.1 地址与连接

- 页面：`GET /` → 悬浮歌词样式，`GET /window` → 歌词窗口样式（Core `ObsStageStyle(path:)`）。带 `preview=1` 时铺棋盘格底，在普通浏览器里也看得见透明。
- WebSocket：`/ws?s=overlay|window&codec=avc&k=<密钥>`。`s` 缺了按悬浮歌词（旧页面、缓存的页面也能连上：连上后 App 先发 `hello`，版本对不上网页自己刷新，10 秒内最多一次）。`codec=avc` 表示网页能用 WebCodecs 解 H.264；没有就推逐帧 JPEG。
- 同一种样式、同一种推法的浏览器源共用一个渲染器（`ObsStageHub`，照副屏的 `WebLyricsScreenHub`）；最后一个断开就停掉渲染器。

### 4.2 画布、尺寸、帧率（Core `ObsStageCanvas`、`ObsStageSize`、`ObsStageFrameRate`）

- 画布按点算，宽固定 1280pt：倍数 = 输出宽 / 1280（1280 → 1×，1920 → 1.5×，2560 → 2×，3840 → 3×）。字号、行距、左栏这些点数跟屏上同一套参数，倍数只决定栅格化的清晰度。
  - 为什么不按用户的屏幕宽：外接 2560pt 宽的屏时 30pt 的字在 1080p 画面上只剩 22px；歌词窗口左栏有固定点数的字（歌名 17pt），按大屏算会小得读不清。固定 1280pt 跟「一扇铺满 720p 的窗口」一个比例。
  - 跟原 OBS 页（`innerWidth / 1200`）差 7%，老用户的字号感觉基本不变。
- 预设见 §1。整幅 1920×1080 的悬浮歌词样式给想把浏览器源设成画布尺寸的人（旧说明就是这么写的）。
- 帧率 24 / 30 / 60，默认 30：歌词的动效（逐字填色、弹簧）30 帧已经顺，60 帧只在大画面、慢歌长音上看得出差别，开销翻倍。

### 4.3 悬浮歌词样式

- **参数**：`FloatingLyricsController.style(from:)` → `FloatingLyricsStyle.applied(to:)`，跟屏上的悬浮歌词同一份（字号、行距、最大宽度、折行、对齐、对唱、阴影、未唱不透明度、译文 / 读音、下一句，正在加的译文 / 读音 / 下一句字号也在这一层，自动跟上）。只改一项：「随背景自动调整」关掉 —— OBS 画面背后是什么 App 不知道，用固定强度。
- **面板**（Core `ObsStageOverlayLayout.panelFrame`）：宽高照屏上那块面板（`StageOverlayGeometry.panelSize`，「屏幕」换成画布，高度最多占满画布），水平居中；内容底边离画布底边 10%（同屏上的默认位置），放不下就贴底。
- **显隐**（Core `ObsStageVisibility.overlayShows`）：有一首在放、不在广告 / 口白里、没有「暂停时隐藏」又停着 —— 才露出来。藏起来时整块 0.35 秒淡出，不写状态句。
- **数据源**：`StageLiveSource(blanksDuringBreaks: true)`，不经 `FloatingLyricsSource`（那一层会在没歌词时换成状态句）。

### 4.4 歌词窗口样式

- **参数**：`StageLyricsWindowController.parameters(on:)`（字体、粗细、字号、对齐、行距、景深、译文 / 读音），背景 `StageLyricsWindowController.backdropStyle(from:)`（动态背景开关、背景亮度）。
- **背景**：动态背景开着时，主线程每帧把 Metal 背景（`StageBackdropScene`，四个 pass 跟窗口同一套）编进三块轮换的 IOSurface 之一，设成最底下那层图层的 `contents`；用的是出帧那条命令队列，GPU 按提交顺序执行，背景总在文字之前画完。关掉动态背景时是同一种近黑纯色。
  - 「随音乐律动」先不跟（要接 `RealAudioMeter`，见 §8）。
- **左栏**：只画封面和歌名两行（`LyricsWindowPaneOptions(showsArtwork:, showsControls: false)`），星和「⋯」两颗圆钮也不画（`StagePlayerPaneLayer.showsTitleButtons`）。直播画面里点不了，画出来只是噪音。关掉「显示封面和歌名」就是整宽歌词。
- **透明背景**：不画背景、不画纯色底，走悬浮歌词那条的透明拼帧。歌词窗口的字是加亮合成，叠在透明上就是原样的白字；没有弥散阴影，浅色画面上读不清 —— 设置说明里写明，要叠在画面上优先用悬浮歌词样式。
- **数据源**：`StageLiveSource(blanksDuringBreaks: true, includesPageExtras: true)`，跟歌词窗口一样（纯文本整页、末尾创作者）。停播时左栏收起、文档空着，只剩背景。

### 4.5 出帧管线（App `WebLyrics/ObsStage.swift`）

```
主线程 tick(1/帧率,DispatchSourceTimer)
  ├ 数据源取样 → StageClock 走一步(外部修正同 StageHostView)
  ├ [窗口] Metal 背景编进 IOSurface[i] → 底层 contents = IOSurface[i]
  ├ 场景 update(歌曲时间 + 提前量) / 左栏 apply / 悬浮歌词淡入淡出
  └ CATransaction.commit + flush → 通知出帧线程
出帧线程(串行队列)
  ├ [透明] 清空中间纹理(Metal,同一条命令队列)
  ├ CARenderer 画渲染树 → 中间纹理(透明)/ 像素缓冲(不透明)
  ├ [透明] 拼帧 pass:中间纹理 → 像素缓冲(颜色在上,alpha 在下)
  └ 完成回调 → 编码队列 → WebLyricsVideoEncoder(H.264)/ WebLyricsFrameEncoder(JPEG) → 主线程分发
```

- 场景每帧在主线程写图层属性（跟屏上一样：舞台是逐帧求值，不是一次装好的 CA 动画），所以节拍在主线程；`CARenderer` 在出帧线程画已提交的渲染树，跟副屏那条一样。
- 整棵树套一个 y 翻转（同副屏：`CARenderer` 画进 Metal 纹理是第 0 行在底，视频要第 0 行在顶）。
- 在途帧最多 2 帧，满了跳过这一拍；不按副屏那套降档（OBS 的帧率是用户选的）。
- 编码器、码率控制（`WebLyricsRateControl`）、在途上限、等关键帧（`WebLyricsVideo.deliver`）、提前画、预测切帧（`WebLyricsPredictionCut`）都复用副屏那一套。

### 4.6 透明拼帧（Core `ObsAlphaPacking`）

- 颜色区 = 预乘后的 RGB；alpha 区 = A 复制到三个通道。透明处两区都是黑，H.264 几乎不花码率。
- **几何**：优先上下拼：alpha 区起点 y = 向上取 16 的倍数(高) + 16（隔开一个宏块，色度下采样、去块滤波不串到另一半），总高取偶数；放不下（任一边 > 4096，或宏块数 > 36864，H.264 5.1 / 5.2 级的上限）再试左右拼；都放不下就按 0.75、0.5 缩小渲染尺寸，网页放大显示（只会发生在 3840×2160 + 透明背景）。
  - 1920×540 → 1920×1100；1920×1080 → 1920×2184；3840×1080 → 3840×2184。
- **网页合成**：WebGL 画布 `premultipliedAlpha: true`，片元里 `a = alpha 区.r`、`rgb = min(颜色区.rgb, a)`（压缩误差让 rgb 超过 a 时会出亮边，夹掉）。没有 WebGL 时 2D 画布只画颜色区（不透明）——OBS 的 CEF 一定有 WebGL，这只是兜底。

### 4.7 网页

- `layout` 消息：`{"type":"layout","style":…,"w":…,"h":…,"anchor":"bottom|center","color":[x,y,w,h],"alpha":[x,y,w,h]}`（不透明时没有 `alpha`）。画布按 `w × h` 一比一画，CSS 等比缩进浏览器源：悬浮歌词贴底、歌词窗口居中。所以浏览器源设成画布尺寸（旧说明）照样对：1920×540 的帧贴在 1920×1080 的底部。
- 帧：同副屏的二进制格式（视频：1 字节类型 + 8 字节画帧时刻 + avcC / AVCC；JPEG：8 字节画帧时刻 + JPEG）。
- 放帧：按画帧时刻匀速放，余量至少 40ms，到得越不齐越长（副屏同一套算法），每 200ms 回报收帧情况和余量（`{"fb":[…]}`），App 按它控码率、提前画。
- 可见性：`visibilitychange` 加 OBS 的 `obsSourceVisibleChanged`，发 `{"vis":0|1}`；这一种样式的源全看不见时 App 停画。
- 断线：画布 0.4 秒淡出，1 → 10 秒退避重连；重连后第一帧上屏再淡入。直播画面里不出现任何文字提示；带 `preview=1` 时在左下角写一行连接状态。
- 解码出错（这个浏览器解不了）：10 分钟内这个标签页改要 JPEG，同副屏。

### 4.8 时间

```
歌词时间 = 进度锚点外推 + 歌词偏移 − 「全部播放器」那档(这个播放器没单独设偏移时) + 提前量
```

- **不减输出设备延迟**（`StageLiveSource(compensatesOutputLatency: false)`）：OBS 收的是系统混音那一路，在进蓝牙耳机之前。
- **扣掉「全部播放器」那档偏移**（Core `ObsStageTimeline.deviceOffsetMs`，原 `WebLyricsObsPayload.obsTimelineMs` 的规则搬过来）：那一档是耳机这类设备侧的固定延迟；这个播放器单独设过偏移时那是播放器自己的偏差，照算。
- **提前量**：取这一种样式里「从画到上屏」最久的那个网页，每秒最多挪 0.2 秒（同副屏）。JPEG 没有回报，提前量 0。
- 实时音频对齐的修正照屏上那条接（`StageClock` 的外部修正入口）。

### 4.9 开销

- 没有浏览器源连着：不建渲染器、不订阅任何东西（同原来）。
- 这一种样式的源全看不见：主线程节拍降到 4Hz 只看状态，不画、不编。
- 没在播、场景和背景都停稳、过渡走完：再出最后一帧就停，网页留着最后一帧；一有变化接着画。新网页连上时立刻补一帧关键帧。
- 悬浮歌词藏起来（停播、广告、暂停时隐藏）淡完之后同上。
- 背景最多 30 帧（`StageBackdropParameters.framesPerSecond`），60 帧输出时隔一帧画一次。

### 4.10 安全

- 服务的边界不动：默认只绑 127.0.0.1；「允许局域网访问」开着才绑所有网卡；别的设备要带链接里的密钥；`Host` / `Origin` 校验照旧。
- CSP 头一项没改：WebCodecs、WebGL 都不受 CSP 管；帧走 `connect-src 'self' ws: wss:`，JPEG 用 `createImageBitmap(blob)`，不经 `<img>`。
- 日志不写歌词正文，只记尺寸、帧率、样式、连接数。

## 5. 设置（「歌词显示 › 悬浮歌词 › OBS」）

| 行 | 说明 |
| --- | --- |
| OBS 输出 | 开关（原样） |
| 悬浮歌词样式 | 本机地址；「预览」「拷贝」 |
| 尺寸 / 帧率 | 悬浮歌词样式的两项；说明里写「浏览器源宽高设为 1920 × 540」 |
| 歌词窗口样式 | 本机地址 `/window`；「预览」「拷贝」 |
| 尺寸 / 帧率 / 显示封面和歌名 / 透明背景 | 歌词窗口样式的四项 |
| 局域网 | 允许局域网访问；两种样式各一条访问链接（`.local`）和备用链接（IP），各带拷贝；重置访问密钥 |
| 高级 | 端口 |

样式本身没有单独的设置：悬浮歌词样式跟「悬浮歌词」那几组走，歌词窗口样式跟「歌词窗口」那几组走。

新键（随配置导出）：`np:obsOverlaySize`、`np:obsOverlayFrameRate`、`np:obsWindowSize`、`np:obsWindowFrameRate`、`np:obsWindowShowsArtwork`、`np:obsWindowTransparent`。

## 6. 退役清单

见文末「进度」一节（按 `09-window-replace.md` §6 的写法）。

## 7. 自测

- Core 纯逻辑（`obs-stage` 一组）：样式和路径、查询串；尺寸预设、存值解析、画布倍数；拼帧几何（上下 / 左右 / 缩小、16 对齐、隔离带、宏块上限）；`layout` 消息；时间轴扣偏移；显隐规则；面板位置。
- 源码契约：服务的路由、`/ws` 的样式和推法、旧 OBS 页和旧数据源删干净（`WebLyricsObsFeed`、`WebLyricsObsPayload`、`style` / `track` / `song` 消息、SVG 描边滤镜、歌名卡）、设置页两条地址、CSP 没放松。

## 8. 已知不足

- 「随音乐律动」（背景低频脉冲）OBS 里不跟：要接 `RealAudioMeter` 那条 tap，留到下一步。
- 歌词窗口样式没有状态句：停播、找不到歌词时只有背景，不写「未在播放」「暂无歌词」。
- 局域网另一台电脑上的 OBS 打开时不是安全上下文，没有 WebCodecs，走逐帧 JPEG：1080p30 约 3–6 MB/s，有线局域网没问题，Wi-Fi 上可能掉帧。
- 3840×2160 + 透明背景放不进一帧 H.264（0.75 倍拼出来 2880×3268，宏块 36900，仍超 36864），按 0.5 倍（1920×1080）渲染、网页放大，字会软一点。

## 进度

### 选了哪条路

(a) 推画面。OBS 页不再自己画：App 用歌词舞台（`StageOverlayScene` / `StageListScene` + 窗口的 Metal 背景）离屏画好，经 `CARenderer` 渲进 IOSurface，再走副屏那条 H.264（WebCodecs）/ 逐帧 JPEG 发给网页；要透明时颜色、alpha 上下拼进同一帧，网页在 WebGL 里合回预乘 alpha。理由见 §3.3：保真（同一套引擎、同一份参数，引擎以后改参数、动效 OBS 自动跟上）、透明（拼帧不依赖 HEVC alpha）、断线重连（网页只是播放器，重连后收一帧关键帧即可）都压过 (b)；开销只在有 OBS 连着、看得见、画面在动的时候花。

### 改了 / 删了什么（照 09 §6 的写法）

**新增**

- Core `Networking/ObsStageOutput.swift`：`ObsStageStyle`（`/`、`/window`，查询串 `s`）、`ObsStageSize`、`ObsStageFrameRate`、`ObsStageCanvas`、`ObsStagePlan`、`ObsAlphaPacking`、`ObsStageMessage.layout`、`ObsStageTimeline.deviceOffsetMs`、`ObsStageVisibility`、`ObsStageOverlayLayout.panelFrame`、`ObsStageWindowOptions`。
- App `WebLyrics/ObsStage.swift`：`ObsStageHub`（按样式 × 视频 / JPEG 分组，码率、提前量、积压、可见性同副屏 hub）、`ObsStageSource`（`StageLiveSource` 不补输出延迟、广告 / 口白时空文档，扣设备延迟、加提前量）、`ObsStageRenderer`（主线程每拍推进场景，空闲降到 4 Hz、不出帧）、`ObsStageBackdrop`（窗口同一个 `StageBackdropScene`，三块 IOSurface 轮换；换歌按「歌手|歌名」定起转角度（第 46 条）、暗 / 亮系数跟 App 外观（第 47 条）已接；第 43–45 条随共用场景自动生效）、`ObsStageFrameSource`（`CARenderer` 出帧、拼帧、编码，最多 2 帧在途）、`ObsStagePacker`（拼帧着色器）。
- `StagePlayerPaneLayer.showsTitleButtons`（OBS 关掉「…」和收藏两颗圆钮）。
- 设置：`obsOverlaySize`、`obsOverlayFrameRate`、`obsWindowSize`、`obsWindowFrameRate`、`obsWindowShowsArtwork`（默认开）、`obsWindowTransparent`（默认关）；遥测名单、设置卡、搜索目录（14 条）、`settings-catalog.json`（手改）、功能清单（`look` / `karaoke` / `web-lyrics` 改写，`line-transition` 删，16 种语言）、未认领清单、本地化 14 条新键（15 种语言）。

**改动**

- `WebLyricsServer`：`obsFeed` → `obsStage`；OBS 服务 `/` 和 `/window` 出页面，其余 404；`/ws` 按查询串 `s` 接到 `ObsStageHub`；文本帧（可见性、到帧回执）给 hub；`frameSent` 按角色分；新增 `localURL(for:)` 等四个取地址。CSP 一个字没改。
- `WebLyricsPages.obsPage(style:)`：旧画法整块换成播放器（WebCodecs → JPEG 退路，WebGL 合 alpha、2D 画布兜底，抖动缓冲，`fb` / `vis` 回报，`hello` 版本核对）；revision 摘要把两种样式都算进去，旧页面连上会自己刷新。
- `WebLyricsLinks.url(..., path:)`、`WebLyricsLANPathAddress`（Core）。
- `WebLyricsSettingsCard` 的 OBS 段重写（两组：地址 + 拷贝、尺寸、帧率；窗口样式另有「显示封面和歌名」「透明背景」）；`FloatingLyricsSettings` 删掉「OBS 输出样式」抽屉，OBS 卡只放 `OverlayObsSettingsRows`。
- `SettingsSearch`（去掉 4 个旧门条件）、`SettingsSearchCatalog`（去掉 5 条旧门，OBS 段换成 14 条）、`DebugDeepLinks`（去掉 overlay-layout / overlay-text，`debug/state` 加 `obsStage`）、`LyrimuseDeepLink`（同上两个 case，`fontFamilySurfaces` 去掉 overlay）。
- `PlaybackCoordinator`（去掉 `artworkAccentColor`、`displayForegroundColor`）、`LineLayoutBudgets`（去掉悬浮歌词那份预算）、`CustomFontStore`、`OverlayNaturalWidth`、`LyricsTextLayoutSupport`、`AppDelegate`（注释）。

**删除**

- App：`WebLyricsObsFeed.swift`、`OverlayThemeGallery.swift`、`ColorTheme.swift`、`ColorThemeSwatch.swift`、`OverlayGlassIntensity.swift`、`OverlayStyleSettingsRows.swift`（`OverlayStyleSummary.fontText` 挪到 `UI/OverlayStyleSummary.swift`，灵动岛编辑台还在用）。
- Core：`WebLyricsObsPayload.swift`。
- `AppSettings` 里只给旧 OBS 版式用的整套：卡拉OK、下一句预览、对唱对齐、长句处理、换句动画、三个间距、三个比例、描边、未唱颜色、字体 / 字号 / 粗细 / 宽度、前景 / 背景色、彩虹、毛玻璃、跟随封面、自定义主题、歌名卡，以及派生的颜色、字体和迁移。
- 键：上面这些都登记进 `ConfigPortability.obsoleteDefaultsKeys`（`np:obsSongCard`、`np:overlayLyricsKaraoke` … `np:legacyBuiltInThemesMigrated`），启动时清掉。**`np:overlayWidth` 故意不登记**：`FloatingLyricsController` 的旧位置迁移还读它。
- 本地化：只给旧 OBS 样式用的 48 条键删掉（主题、描边、毛玻璃、间距、歌名卡、换句动画等，删前逐条核过源码和 shared/*.json 里没人用）。

### 自测（已改，未跑）

- `WebLyricsTests`：旧「OBS 消息」整块换成 Core 新逻辑（路径 / 查询串、尺寸存值、画布倍数、拼帧几何：1920×540 → 1920×1100、1920×1080 → 1920×2184、3840×1080 → 3840×2184、4K 透明缩到 1920×1080、左右拼、放不下、宏块上限；layout 消息；扣设备延迟；显隐和淡入淡出；面板位置；左栏选项）。接线契约里旧 OBS 页那些（彩虹、描边、读音列、歌名卡、`WebLyricsObsFeed`）删掉，换成：路由（`/`、`/window`）、`/ws` 按样式接 hub、CSP 原样、`WebLyricsObsFeed` 文件不在、旧页面标识（`songCardShown`、`lmRainbow`、`#card`…）不在、OBS 页认 `obsSourceVisibleChanged` 和 `hello`。
- `DeepLinkTests`：overlay-layout / overlay-text 改成「认不出」，往返列表里去掉这两个 case；`font-family` 的 surface 换成 menubar，`surface=overlay` 认不出。
- `SettingsSearchTests`：旧「未唱颜色」门换成「旧 OBS 行不再登记、新 OBS 行都登记」。
- `OverlayTests`：描边设置行 / AppSettings 键 / OBS 页描边、副行字号比例的 AppSettings 和抽屉接线这些断言删掉；「长句拆分按描边扣行宽」改成「不再扣」（悬浮歌词那份预算已退役）。Core 判据（`OverlayTextStrokeWidth`、`OverlayRowFontScale`、`OverlayCardGeometry`）的断言保留。

### 还没编译过的

本节列的全部改动都没编译、没跑自测（期间暂停编译）。最可能报错的地方：

1. `WebLyrics/ObsStage.swift`（约 1000 行，全新）：并发隔离（`DispatchSourceTimer` 里的 `MainActor.assumeIsolated`、`ObsStageFrameSource` 的出帧队列 → 主线程回调、`@unchecked Sendable` 里捕获的 Metal / CV 对象）、`CVMetalTextureCacheCreateTextureFromImage` / `CVPixelBufferCreate` 的可选值、`CARenderer(mtlTexture:options:)` 的选项键类型、`WebLyricsVideoEncoder` / `WebLyricsFrameEncoder` 的调用签名（照副屏写的，没对着编译器核）。
2. `WebLyricsServer.swift`：`frameSent` 按角色分、`page(for:)`、四个取地址函数。
3. `AppSettings.swift`：删掉的那一大套如果还有漏网的读写（已用 grep 核过 `s.` / `settings.` / `$settings.` / `AppSettings.` 几种写法，剩下的只在注释里）。
4. `WebLyricsSettingsCard.swift`：`SettingsGlassMenuPicker` / `SettingsPillSegmentedControl` 的参数名照别处用法写的。
5. 自测：`WebLyricsTests` 新块里的 `expectEqual` 都是 Equatable 的可选值 / 数组比较。

### 待做

- **settings-catalog.json 要用 selftest 二进制重新导出一次**（这次是照格式手改的：OBS 段 32 条换成 14 条，同事的译文 / 读音 / 下一句字号三条插在「字号」后面），导出后 diff 应为空或只有次序。
- ~~源码契约里引用已删文件 / 设置的断言~~：首轮全量自测后已清（47 条：主题那一大组 32 条删掉、换成两条「删干净」；其余 15 条改成反向契约或改指新位置——字体摘要指 `UI/OverlayStyleSummary.swift`、字号范围和「内容」浮层指 `FloatingLyricsSettings`、删字体只退剩下三处、设置搜索改扫 `WebLyricsSettingsCard`）。没有发现真退化。
- ~~README 的 OBS 那两句（16 种语言）~~：已改。OBS 那句改成两种样式（悬浮歌词样式透明底、歌词窗口样式带动态背景和封面，都由同一套歌词引擎画）；配色那句去掉 OBS 和配色主题。
- ~~注释里还提到已删的东西~~：已清（AppSettings、SettingsView、SettingsDesignSystem、MenuBarEditorStage、NotchSettingsRows、NotchModuleDisplay、NotchPlayback、LyricsAlignmentSegmentedControl、AppColorPicker、SettingsSearchCatalog、Core 的 LyricsOffsetStore / OverlayFontWeight）；只留下说明「随旧 OBS 样式退役」的历史注记。
- ~~文档：README 索引加 15 章一行~~：已加。08 章里「OBS 输出样式」那几处还没标成被 15 章取代。
- 功能清单：同事新加的「读音字号」「下一句字号」已在 `floating-lyrics` 里认领；`--check` 现在是绿的。
- 窗口那边第 46 条的种子还没接（`StageBackdropView.trackSeedKeyProvider` 没人设）。OBS 用的是 `PlaybackCoordinator.shared.artist` / `title`（原样，不是 display 版）；窗口接的时候用同一对，两边起转角度才一致。
- 已核：OBS 代码没有自己按 `selectedUpcomingTextAlpha` 算颜色 / 透明度，字的样子全由场景按参数画，这次改名不影响。

### 恢复构建后的验证

1. `swift build`、selftest（`obs-stage`、网页歌词、深链、设置搜索几组），再导出 settings-catalog 比对；`python3 scripts/gen-feature-list.py --check`。
2. 浏览器：开「OBS 输出」，Chrome 打开 `http://localhost:3940/?preview=1` 和 `/window?preview=1`。preview 下有棋盘格底和状态字：悬浮歌词样式字周围应看得见棋盘格（透明），边缘没有黑边 / 白边（预乘 alpha 合对了）；按 D 或 `?stats=1` 看帧率、码率、余量；关掉标签页再开，几秒内重连出画面。
3. OBS：加浏览器源，地址 `http://localhost:3940/`，宽高 1920×540（或整个画布 1920×1080，歌词贴底）；另加一个 `/window`，1920×1080。核对：①跟 App 里的悬浮歌词 / 歌词窗口逐帧对比（字体、行距、逐字填色、弹簧、景深、背景）；②透明：放在亮色画面上，悬浮歌词样式阴影正常、没有底色块；窗口样式开「透明背景」后无背景；③延迟：拍手测试（播一首有明确鼓点的歌，OBS 录屏后逐帧看字跟声音），或在设置里给「全部播放器」配一个大偏移，看 OBS 是不是同样扣了；④广告 / 口白 / 暂停（开「暂停时隐藏」）时悬浮歌词样式淡出、窗口样式空文档；⑤隐藏浏览器源（眼睛图标）后 `debug/state` 的 `obsStage` 里 visible=false、App 不出帧；⑥改尺寸 / 帧率 / 封面开关后画面跟着变，不用刷新。
4. 开销：活动监视器看 Cantilena 的 CPU / GPU（1080p30 预期跟副屏同档）；暂停且画面停住后 CPU 应回落（4 Hz 空转、不出帧）；没有 OBS 连着时 `obsStage` 里没有渲染器。
5. 局域网：开「允许局域网访问」，另一台机器用带密钥的链接打开（非安全上下文 → JPEG），确认能看、关局域网后断开。
6. 风险点：`CARenderer` 对 IOSurface 作 contents 的图层每帧是否重新取样（背景不动就是没取到新帧）；`CARenderer` 是否会先清目标（透明时我们自己先清了 scratch）；OBS 自带的 CEF 有没有 WebCodecs 的 H.264（没有会自动退 JPEG，stats 里看得出）；`obsSourceVisibleChanged` 在当前 OBS 版本里是否还发。
