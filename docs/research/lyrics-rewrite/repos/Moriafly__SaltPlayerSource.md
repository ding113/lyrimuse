# Moriafly/SaltPlayerSource 调研笔记

> **依据**：静态阅读提交 `041a2fe212e9d113265f79542ff10382306c255c` 的全部 45 个文件。
>
> **范围**：**仓库里没有任何源代码**，只有 README、界面字符串翻译、公告文章、隐私政策和 issue 模板。下面只记录公开写明的内容。
>
> **标记**：【核实】表示文件里原文写明；【推断】表示由字符串反推的结论；【未定】表示无法确定。
>
> **permalink 前缀**：`https://github.com/Moriafly/SaltPlayerSource/blob/041a2fe212e9d113265f79542ff10382306c255c/`

## 1. 基本信息

| 项 | 内容 |
|---|---|
| URL | https://github.com/Moriafly/SaltPlayerSource |
| 完整 SHA | `041a2fe212e9d113265f79542ff10382306c255c` |
| 最近提交 | 2026-11-06 17:58 +0800 "Update README download links" |
| 许可证 | MIT（Copyright 2021-2026 Moriafly）。只覆盖本仓库的文档和翻译；App 本身闭源，没有可以移植的代码 |
| 技术栈 | 【推断】README 推荐作者的 Salt UI（"UI Components for Compose Multiplatform"）和 Media Kit，所以 Android 版很可能用 Jetpack Compose。Windows 版的文档另见 SPW 仓库（没有调研） |
| 规模 | 45 个文件：5 种语言的 README、Android 和 Windows 的 `strings.xml`（英文版约 568 行和 346 行）、DSD 弃用公告、隐私政策 |
| 定位 | 本地音乐播放器，支持 Android、iOS 和 Windows。仓库只用于发布版本、收集反馈、发布公告（`README.md:5`） |

## 2. 渲染管线（仅公开描述）

**歌词界面的开关**【核实】（`android/translations/values/strings.xml`）

- 字号（`:135`）；
- 经典歌词视图（`:289`）；
- 居中对齐（`:290`）；
- 居左对齐（`:397-398`），关闭时"在设定的歌词宽度内居中"；
- 加粗（`:427`）、字重（`:533`）；
- 跟随系统字号缩放（`:480`）；
- **歌词视图模糊**（`:454`）；
- 播放页迷你歌词（`:429`）。

**逐字歌词**【核实】

- 有"卡拉 OK（逐字）歌词动画兼容策略"这一设置，Android 见 `:562`，Windows 见 `windows/translations/values/strings.xml:192`。
- 【推断】说明 App 支持逐字歌词动画，并且为低端设备或特定格式提供了降级方案。

**Windows 版**【核实】

- 多层实时叠加模糊（`:222-223`）；
- 模糊非当前歌词（`:274`）；
- 歌词对齐：居中或居左（`:284-286`）；
- 歌词翻译（`:343`）。
- 演示用的样式歌词取自 ZARD《マイ フレンド》（`:190`）。

**其他歌词展示面**【核实】

| 展示面 | 说明 | 位置 |
|---|---|---|
| 桌面歌词 | 需要悬浮窗权限，可锁定 | `:193`、`:359`、`:481`、`:551` |
| 系统级状态栏歌词 | 需系统支持，例如 Flyme | `:358`、`:437`；README 系统适配表见 `README.md:63` |
| MIUI Xposed 状态栏歌词 | 需安装 Xposed 模块 | `:285-286`、`:316` |
| 悬浮窗模拟状态栏歌词 | 在状态栏空白处显示小悬浮窗 | `:384-389` |
| 车载蓝牙歌词 | 以媒体会话方式发送当前歌词 | `:337-340` |

**无法确定**【未定】

- 渲染技术：Compose Canvas、自绘还是 WebView；
- 填色和抬升的曲线；
- 弹簧参数；
- 背景做法；
- 对唱、背景人声的排布；
- 上述内容公开材料均未提及。

## 3. 歌词解析与处理（仅公开描述）

**歌词来源**【核实】

- 获取顺序：先用内嵌歌词和同目录同名 `.lrc`，都没有时才自动匹配网络歌词（`:76`、`:160`）。
- 有"歌词来源""歌词帮助""歌词编辑"入口（`:180-181`、`:124`）。

**翻译的识别**【核实】

- "歌词翻译通过同时间戳识别"（`:396`）。
- 即采用 LRC 中**同一时间戳出现两行**的惯例，第二行当作译文。
- 另有"状态栏歌词不显示翻译"开关（`:219`）。

**无法确定**【未定】

- 逐字歌词的格式：增强 LRC、TTML、QRC、KRC 或其他；
- 网络歌词的源；
- 匹配规则与缓存；
- 罗马音支持。

## 4. 与 Apple Music 原生的接近程度

**无法评分**（N/A）：没有代码，也没有公开的动效描述。

公开材料只说明了几件事：有逐字动画、有模糊、有居中或居左对齐，以及 Windows 版的多层模糊。凭这些无法判断它与 AM 基准的接近程度。

## 5. 与 Lyrimuse 现有管线的对比

可以对照的只有功能面：

| 功能 | 是否相同 |
|---|---|
| 居中/居左对齐 | 相同：Lyrimuse 悬浮窗居中，窗口居左 |
| 非当前行模糊 | 相同：对应 Lyrimuse 的景深 |
| 桌面歌词、状态栏歌词 | 相同：对应 Lyrimuse 的悬浮窗和菜单栏 |
| 车载蓝牙歌词 | Lyrimuse 没有对应功能 |
| 同时间戳识别翻译 | 相同：Lyrimuse 引擎的"摘出烘入译文"处理的是交替行，同时间戳也属于 LRC 的常见惯例 |

## 6. 可移植性

**没有可移植的代码或参数。**

唯一值得参考的是产品层面的取舍：

- 逐字动画提供"兼容策略"开关，作为性能降级手段；
- 状态栏和车载这类"外部展示面"，统一走媒体会话或系统接口。

## 7. 关键代码索引

| 主题 | 位置 | permalink |
|---|---|---|
| 仓库用途声明 | `README.md:5` | [L5](https://github.com/Moriafly/SaltPlayerSource/blob/041a2fe212e9d113265f79542ff10382306c255c/README.md#L5) |
| Salt UI / Media Kit | `README.md:42` | [L42](https://github.com/Moriafly/SaltPlayerSource/blob/041a2fe212e9d113265f79542ff10382306c255c/README.md#L42) |
| 网络歌词获取顺序 | `android/translations/values/strings.xml:160` | [L160](https://github.com/Moriafly/SaltPlayerSource/blob/041a2fe212e9d113265f79542ff10382306c255c/android/translations/values/strings.xml#L160) |
| 同时间戳识别翻译 | `android/translations/values/strings.xml:396` | [L396](https://github.com/Moriafly/SaltPlayerSource/blob/041a2fe212e9d113265f79542ff10382306c255c/android/translations/values/strings.xml#L396) |
| 歌词视图模糊 | `android/translations/values/strings.xml:454` | [L454](https://github.com/Moriafly/SaltPlayerSource/blob/041a2fe212e9d113265f79542ff10382306c255c/android/translations/values/strings.xml#L454) |
| 逐字动画兼容策略 | `android/translations/values/strings.xml:562` | [L562](https://github.com/Moriafly/SaltPlayerSource/blob/041a2fe212e9d113265f79542ff10382306c255c/android/translations/values/strings.xml#L562) |
| Windows 多层模糊 | `windows/translations/values/strings.xml:222` | [L222](https://github.com/Moriafly/SaltPlayerSource/blob/041a2fe212e9d113265f79542ff10382306c255c/windows/translations/values/strings.xml#L222) |
| Windows 歌词对齐 | `windows/translations/values/strings.xml:284` | [L284](https://github.com/Moriafly/SaltPlayerSource/blob/041a2fe212e9d113265f79542ff10382306c255c/windows/translations/values/strings.xml#L284) |
