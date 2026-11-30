# 换用聚合引擎后的界面改动

聚合管线（`lyrimuse-engine/lyricsagg`）接管自动选歌词后，界面做了两件事：

1. 退役旧的"来源选择"界面；
2. 在权限管理里加上系统录音权限。

引擎侧的接法见 `06-engine-integration.md`。

## 1. 退役来源选择

**设置 › 歌词 › 来源 ›「歌词来源」卡**（`SettingsView.sourcesCard`）

去掉了：

- 「匹配算法」二选一（智能算法 / 顺序优先）；
- 来源勾选框；
- 顺序优先列表，包括拖拽排序和上下移；
- 「未启用的来源」；
- 「已开启 X / Y」。

现在这张卡只读，只做三件事：

- 一行说明：「同时查询全部来源，按固定顺序聚合」，副标题解释各部分怎么取，末尾一句说翻译另有一套顺序（网易云音乐、QQ 音乐、
  Apple Music 在前，其余照下面的名次）。
- 按固定名次列出全部 18 个来源（`LyricsSource.aggregationOrder`）。格子上的序号就是名次，颜色是来源的身份色：
  Apple Music › AMLL › 网易云 › QQ › 汽水 › 酷狗 › Musixmatch › LRCLIB › 酷我 › 咪咕 › LyricFind › Deezer › VIBE › Genie › PetitLyrics › Zing › Megalobiz › LRCMux。
  2026-11-30 用户把 Musixmatch 调到酷狗之后(原来排第二)。已经聚合过的条目在播到时按新名次重新合成,不扫库,见 `06-engine-integration.md` §2。
  功能清单 `shared/feature-list.json` 的 `matching` 一项(16 种语言)已经是新顺序。README 里没有写名次的段落,不用改。
- **2026-11-30 用户定译文名次：网易云 › QQ › Apple Music › 其余。**其余照全局名次(AMLL › 汽水 › 酷狗 › Musixmatch › LRCLIB ›
  …,LRCMux 仍在最后);正文、逐句、逐字、逐音节、读音照旧按全局名次。引擎做成按部分覆盖名次的通用机制(`lyricsagg.FeaturePriority`,
  见 `06-engine-integration.md` §2),名次指纹连这张表一起算,老条目播到时重新合成一次(跟全局名次调整、逐音节层同一版,只重搜一轮)。
  界面：卡片副标题末尾补了一句(换键,15 种语言);`LyricsSource.translationAggregationOrder` 跟引擎那张表同序,引擎测试
  `TestSwiftTranslationOrderMatchesFeaturePriority` 钉着;设置搜索的这一行加了「翻译顺序」「译文来源」两个关键词;
  `shared/settings-catalog.json` 的副标题、功能清单 `matching` 一项(16 种语言补一句译文的顺序)跟着改了,`docs/feature-list*.md`
  已重新生成(`--check` 留给统一跑测试那一轮)。
- 各来源的状态照旧挂在格子右侧：
  - Apple Music 的连接；
  - 本地缓存要「完全磁盘访问」时的锁；
  - 单源测试。

  卡头的「测试」按钮现在测全部来源。

名次跟引擎 `lyricsagg.DefaultPriority` 逐字同序。引擎测试 `TestSwiftAggregationOrderMatchesDefaultPriority` 钉着两边一致。LRCMux 回的是别家的词，不在名次表里，排最后。

**设置读取**（`FeatureSettingsStore`）：读设置时来源一律全开。`features.json` 里的 `lyrics_sources` / `lyrics_source_order` / `lyrics_source_mode` 还在读写，只是为了兼容旧文件，已经不起作用；引擎也不再按它们挑源。老配置补新源用的迁移标记（`xxx_lyrics`）不再读。原来的引擎测试 `TestLyricsMigrationFlagsCoverNewerSources` 换成了 `TestSwiftStoreEnablesAllLyricSources`。

**歌词管理**：

- 「解析决策」弹窗（`LyricsDecisionSheet`）退役。它是旧打分选源那一轮的存档：候选、得分、淘汰原因、谁赢了。
- 取代它的是「聚合来源」（`LyricsAggregationSheet`），读条目上的 `lyrics_aggregation`（`LyricsAggregationRecord`），展示三块：
  - **各部分取自**：正文、逐句时间、逐字时间、逐音节时间、译文、读音、演唱者、背景人声分别来自哪个源，带覆盖率和语言
    （「逐音节时间」是 2026-11-30 加的，只在有逐音节来源时出现，见 `21-syllable-layer.md`）；
  - **候选**：每个源这一轮的结局，即正文基准 / 已对齐（偏移、行匹配率、行数、逐字或逐音节）/ 已剔除（原因）；
  - **音频对齐**：做没做、采没采用、整体偏移。
  - 底部「拷贝」把整份记录拷成 JSON，反馈问题时用。
- 入口跟原来一样：右键菜单、详情页顶栏按钮、调试深链 `debug/manager-decision`。只在条目有聚合记录时出现。
- 详情页的事实行：聚合过的条目显示「正文取自「X」」，不再显示「解析时 N 个源应答，选用「X」」。
- 「重新自动匹配」的提示改成「重新联网查询全部来源，按固定顺序重新聚合」，旧提示里提到的「匹配算法」设置已经没有了。
- 旧弹窗的代码（`LyricsDecisionSheet.swift`、Core 里的 `LyricsDecisionAnalysis` / `DecisionSidecar`）先留着，界面已经进不去。等聚合管线跑稳一段时间、确认不需要回看旧存档后再整块删掉。

**设置搜索、功能清单**：

- 「匹配算法」条目换成新的说明行，旧叫法（匹配算法、打分、顺序优先）留在关键词里。
- `shared/feature-list.json` 的 `matching` 一项改写成「固定顺序聚合」，16 种语言都改了。生成物已经重新生成。

## 2. 系统录音权限

**设置 › 播放器 › 权限与服务 ›「系统录音权限」**（`SettingsView.systemAudioRecordingRows`）

- **对应的系统授权**：「录屏与系统录音 › 仅系统录音」，TCC 服务是 `kTCCServiceAudioCapture`。
- **谁要它**：
  - 音频对齐，按播放器此刻送出的声音校正歌词时间；
  - 灵动岛音浪「跟随音乐跳动」。

  两者都走进程级 tap（`ProcessAudioTap`）。这一行不跟所选播放器走，一直列着。
- **状态**（`SystemAudioRecordingPermission`，App 侧唯一状态源）：
  - 系统没有公开 API。这里走 TCC.framework 的 SPI `TCCAccessPreflight` / `TCCAccessRequest`，按名字在运行时取符号，同 Apple 工程师的示例工程 AudioCap 的做法（`SystemAudioCaptureTCC`，在 Core 里）。
  - 分得出四种状态：已授权、已拒绝、没问过、授权已失效。最后一种靠 `PermissionGrantMemory` 判：这台机器上授权成功过，现在不算了。
  - SPI 拿不到时显示「状态未知」，并退回音浪那条旁证：播放器在出声，tap 却一直只读到静音。
- **按钮**：
  - 没问过：「请求权限」，弹系统授权框；SPI 不可用时退回建一个全局 tap 来触发授权框。
  - 拒绝过、失效、查不到：「打开系统设置」，系统不会第二次弹框。下方附操作步骤。
- **刷新**：设置页出现时、回到前台时、每 2 秒轮询一次。
- **Info.plist 用途说明**（`NSAudioCaptureUsageDescription`）改写成新的用途：校正歌词时间、音浪跟随音乐。改用 Cantilena 的名字，16 种语言都有。`NSAppleEventsUsageDescription` 也一并换成了 Cantilena 的名字。

## 3. 歌词舞台接聚合 TTML

新歌词引擎的实时数据源（`StageLiveSource`）分两步：

1. 先按现有的 LRC + YRC 桥接出一份，立刻上屏。
2. 再到后台读聚合管线给这首写的 TTML（`StageAggregatedTTML`）。条件是正在播的快照指向它，而且跟屏幕上那份行数相同、九成以上的行正文一样。满足就换成 TTML，因为对唱演唱者、背景人声、逐字时间、译文和读音都更完整；不满足就一直用桥接那份。

TTML 路径必须在数据目录里面，带 `..` 或绝对路径一律不认。

## 4. 本地化与测试

- 新文案全部走 `Localization/generate-strings.py --add`，15 种语言都写全：
  - 设置和权限 10 条；
  - 聚合来源弹窗 30 条。
- 两条 Info.plist 用途说明走 `--rename` 换键，`INFO_PLIST_KEYS` 和 `build.sh` 的英文原文同步改了。
- 新增 selftest 组 `aggregation-ui`，26 条断言：
  - 权限状态映射；
  - `lyrics_aggregation` 解码，两种字段写法都认，候选按「正文基准 › 已对齐 › 剔除」排列；
  - 舞台换用 TTML 的判据和路径校验。
- 跟着改的旧测试：
  - 退役界面的契约；
  - 改名带来的身份、路径、日志 subsystem、崩溃归属、发布包清单、更新地址；
  - 下线源名单为空时的剔除逻辑；
  - 遥测来源标签（加上 musixmatch / lrcmux，同步改了 `telemetry-worker`）。
- 全量 selftest：67 组、23301 条断言，只剩 `lastfm` 组 3 条「那年今日计划」失败。它们跟本机时区有关，换成 `TZ=Asia/Shanghai` 就全过，跟这次改动无关。
- App 里的 Logger subsystem 字面量（84 处）换成了 Fork 的 bundle id。不换的话，诊断导出按 bundle id 查 OSLogStore 会漏掉 App 那份日志。

## 5. 第二轮：引擎接管之后补的界面（2026-11-29）

**去掉分数**：聚合管线下引擎的 `winner_score` 恒为 0，界面上所有"多少分"都退役了。

- **重新自动匹配的结论**（`LyricsRematchRunner.text`）：改成说正文取自谁、变了什么。例如「已重新聚合，正文改取自「X」，原为「Y」」「已重新聚合：结果与现有歌词相同（正文取自「X」）」。
- **搜索候选歌词窗口**：
  - 候选那一行只写行数，被排除的写原因；
  - 打分明细的悬停说明删掉了；
  - 三处帮助文字里的「评分」改成「聚合」。
- **翻译目录**：不再使用的复数键「分数 %@ · %@ 行」从 catalog 删掉了，selftest 要求复数键必须有 `L10n.plural` 调用点。

**剔除原因补全**：「聚合来源」弹窗认得引擎身份闸的全部代码：

| 代码 | 显示为 |
|---|---|
| credits-only | 只有制作信息 |
| instrumental-version | 伴奏版 |
| garbled | 乱码 |
| timeline-intrusion | 间奏里多出歌词行 |
| identity-mismatch | 歌曲不符 |
| version-mismatch | 版本不符 |
| untimed | 没有时间轴 |
| duration-overshoot | 时长不符 |

**曲长兜底**：电台流没有曲长时，进度条分母先用老条目的 `lyrics_decision.song_duration_secs`，没有再用 `lyrics_aggregation.matched.duration_secs`（`EnrichCacheEntry.decisionSongDurationSecs`）。

**调试截图**：`debug/snapshot?window=sheet` 截当前挂着的面板。面板是单独一扇窗，截父窗口截不到它。

## 6. 装机验证（1.15.0，Apple Development 签名，指定要求绑定团队）

- **设置 › 歌词 › 来源**：只读卡片，1–18 名次、身份色点、Musixmatch / LRCMux 都在；卡头只剩「测试全部」。
  - 调试截图（`cacheDisplay`）画不出玻璃上的系统色，会变白；名次因此画成独立数字，不靠颜色。
- **设置 › 播放器 › 权限与服务**：「系统录音权限 · 未获授权 · 请求权限」。Fork 的 bundle id 是新的，TCC 里还没有这一项。
- **端到端**：对 `AGA|If I Grow Old Tonite|Ginadoll` 发了一次重新自动匹配，结论 `changed`，正文从网易云换成 Musixmatch。
  - `lyrics_aggregation` 记录：
    - 正文、逐句、逐字来自 Musixmatch；
    - 译文来自网易云 zh-Hans，覆盖 78%；
    - 已对齐：网易云 +40ms / 94%、汽水 −160ms / 94%、LRCLIB 100%；
    - 剔除：QQ / 酷狗 / 咪咕，原因「版本不符」；
    - `matched` 带曲长 211 秒。
  - TTML 写到 `lyrimuse-lyrics-ttml/`，32 行。
  - 「聚合来源」弹窗按这份记录正确显示（截图在会话 scratchpad）。
- **Apple Music 在非播放态的重新匹配里不应答**：取词要靠播放器给的曲库 id。正文来自 Apple Music 的条目，引擎按"当前正文来源这一轮没应答就不换"的规则保守保留。这是有意的。

## 7. 关于页精简（2026-11-30）

用户原话：「精简一下关于页面，除了 icon 名称和版本号以外的都删掉。」

**现在的关于页**：照 macOS 标准关于面板的样子居中摆三样：

- App 图标，128pt；
- 名字：按包里的 `CFBundleDisplayName` 取，没有就 `CFBundleName`；`swift run` 这类没有包信息的开发态退回 `LyrimuseIdentity.displayName`；
- 版本号：点一下拷贝「名字 版本 (芯片) · macOS 版本」，反馈问题时用。那一行短暂换成「已拷贝版本信息」，悬停有提示，没有别的装饰。

页头背景、标语、按钮、卡片、页脚全删了。

**挪走、功能没丢的**：

| 原来在关于页 | 现在 |
| --- | --- |
| 「软件更新」那一行（带更新状态） | 「软件更新」页本身没动。查到新版本时侧栏有一行；菜单栏面板底栏的版本号那格、设置搜索都能进；主菜单和状态栏菜单有「检查更新…」，查到新版本时换成那一句。检查、下载、安装都不受影响 |
| 反馈问题、邮件反馈（原来是那一行的信封图标）、使用求助、功能清单 | 「帮助」菜单：主菜单的「帮助」和状态栏菜单的「帮助」子菜单各一份 |
| 版权说明、第三方许可、开源许可证 | 同上，「帮助」菜单里单独一组 |
| 「诊断与数据」卡：导出诊断、运行日志、数据文件夹、发送匿名使用数据、缓存 | 整张搬到「通用」页，放在「备份与迁移」下面 |

- **许可那三项为什么不能删**：仓库是 GPL-3.0。GPLv3 §5(d) 要求有交互界面的程序提供一处看得到版权声明和许可证的入口（Appropriate Legal Notices），上游也一直有。THIRD_PARTY_LICENSES 随包分发，分发条款要求「随附」，也得有地方打开。关于页只留三样以后，放进「帮助」菜单，这是 macOS 上放这类信息的惯例位置。
- **诊断卡为什么单独一张，不并进「备份与迁移」**：数据文件夹是活配置，不是备份。两颗「在访达中显示」挨在一起却打开两个不同的目录，用户会把活配置当备份去拷、去删，原代码注释专门写过别这样摆。「发送匿名使用数据」是隐私开关，必须留在设置里。

**删掉的**：

- 界面：
  - 页头背景（`AboutHeroBackdrop`，连同只给它用的 `LayerFloating`）、标语；
  - 请作者喝杯咖啡、官网、GitHub（带 star 数）、Discord、Telegram、QQ 群几颗按钮（官网在菜单栏面板底栏还有）；
  - 「免费开源…」一行、版本胶囊的样式、页脚的 © 一行。
- 代码：
  - `GitHubStarsService`（App）和 Core 的 `GitHubStars`：star 数不再查。限流退避 `retryDate` 挪进 `UpdateChannel`，测试版更新查 Release 列表还在用。没有 reset 头时，兜底退避从 30 分钟变成 15 分钟（`UpdateChannel.failureBackoff`），跟这段里别的失败一致。
  - `GitHubStarsBadge`、`AboutBrandCircleButtonStyle`、`telegramBadgeImage` / `qqGroupBadgeImage` 和 `QQIcon.png`（`TelegramIcon.png` 推送渠道还在用，留着）。
  - `FeedbackLinks` 的三条社群链接、`FeedbackReporter.copyEmailAddress`、`SettingsPage` 只给关于页用的 `heroImage` 参数。
- 文案：只给这些用的 6 个键（生成器的 `canonical_text` 写回，再跑一遍生成器）。

**登记**：

- **下面三项和搜索自测的卡头白名单还没落盘**：改动写成了一个脚本，要拿 catalogs 锁才能跑，可那把锁从 03:44 起一直被别人占着，收尾时还没放。脚本在 `/private/tmp/claude-501/-Users-ding-Github-lyrimuse/368424d2-e411-4492-9028-d223d51b07c6/scratchpad/about_catalog.py`，锁放了以后照协议拿锁跑一次就行。它逐处按原文定位，对不上就退出，不会改半截。
  - 设置搜索（`SettingsSearchCatalog.swift`）：关于页的 15 条删掉，`about()` 工具函数删掉；诊断与数据 5 条改成「通用 › 诊断与数据」，放在「备份与迁移」那几条后面。
  - 功能清单：`diagnostics`、`telemetry` 两条的设置路径改到通用页；「反馈问题」不再算设置行（在「帮助」菜单）。不单独列的名单里，关于页的行删掉，搬家的三行改路径。
  - 面板台账：baseline 里关于页的 15 个键删掉，通用页诊断与数据 5 行登记为「不加」。
  - 搜索覆盖检查的卡头白名单（`SettingsSearchTests.swift`）：「诊断与数据」挪到通用页那一行，「更新与帮助」删掉。
  - 不跑这个脚本，settings-search 自测和功能清单 `--check` 会红（目录里还指着关于页那些已经不存在的行）；编译不受影响。
- 自测：
  - 反馈入口、许可入口的源码契约改指「帮助」菜单（两份菜单都核）；
  - 关于页页头那段删掉；
  - star 数那组改测 `UpdateChannel.retryDate`。
- README 16 种语言：遥测开关、诊断与数据、第三方许可、反馈问题、没有 GitHub 账号这几处改到新位置，star 数那一句删掉。

**待做 / 待验证**（这一项写完时没编译、没跑自测）：

1. 等 catalogs 锁放了，跑上面那个脚本（目录、功能清单、台账、搜索自测白名单）。
2. 统一编译，跑自测：settings-search、source-contracts、ops-diagnostics、telemetry、menubar 几组。
3. 重新生成 `shared/settings-catalog.json`（要 selftest 二进制），再跑 `gen-feature-list.py`（含 `--check`）和 `check-quick-controls.py`。
4. 文案再删一批：目录重新生成以后，下面这些键如果全仓零引用就删（「官网」菜单栏面板还在用，留着）：Discord 社区、Telegram 群组、QQ 群、与其他用户交流…、更新与帮助、在 GitHub 新建 issue…、在 GitHub 讨论区…、全部功能…、开源组件与词典、GPL-3.0、尚未检查更新、上次检查：%@。
5. 「软件更新」页少了关于页那一个入口。没有新版本时，只能从菜单栏面板底栏的版本号、设置搜索进。要不要在关于页留一个入口，请用户定。
6. 截图核对：关于页居中的样子、两份「帮助」菜单、通用页新的那张卡。

## 8. 设置导出导入适配新设置（待做，2026-11-30）

用户原话：「导出导入功能已经有了，做一下迁移使其适配新的设置项就可。」这一项还没开始改代码，只开了个只读的现状调查。要做的：

1. 核清现有实现：`ConfigPortability` 导出哪些东西、文件格式、版本号（现在是 `exportFormatVersion = 1`，导入时只记日志不迁移）。
2. 新键都能导出、导入：现有机制是 `np:` 和 `KeyboardShortcuts_` 前缀默认全带，减去机器本地名单和死键名单。逐个核这一轮新加的键：
   - 悬浮歌词（阴影自适应、三项字号）、歌词窗口左栏、背景律动、音频对齐（含开头偏移的记录）、OBS、灵动岛；
   - 同事正在加的 AM 对齐参数。
3. 退役的键导入时安静地跳过，或者映射到新键；老版本导出的文件导入新版要能用，需要的话升格式版本并写迁移。
4. selftest 守卫：任何新加的 AppSettings 键，要么在导出范围里，要么明确标成机器本地或不导出。纯逻辑放 Core。
5. 只核对、不新做：现有功能带不带 Apple Music 的登录状态、能不能自选导出位置，在回报里如实说明。

**现状（只读调查的结论，还没改任何代码）**：

- **能自选导出位置**：「设置文件 › 导出…」先确认，再弹 `NSSavePanel`。
  - 默认文件名 `Lyrimuse-Config-<日期时间>.json`；默认目录是备份文件夹，没有就是桌面，用户可以改。
  - 文件权限 0600；歌词库另存一份同名的 `.json.z`。
  - 导入用 `NSOpenPanel`。「iCloud 备份」那一行写到固定的备份文件夹，卡头菜单能换文件夹。
- **不带 Apple Music 登录**：
  - token 在钥匙串凭据项的 `media_user_token` 字段，可 `CredentialVault.overlay` 只叠 config、channels 两段；数据目录的 `lyrimuse-applemusic-token.json` 和 WebKit cookie 也都不导出。
  - 导入既不写回、也不清掉它：换机以后要重新登录 Apple Music，同一台机器导入不影响现有登录。
  - 别的账号（Last.fm、ListenBrainz、推送渠道、网页中继）的凭据随 config 明文导出，导入后回写钥匙串。
- **新键已经自动覆盖**：这一轮新加的 9 个 UserDefaults 键都以 `np:` 开头，都在导出范围里：OBS 6 个，悬浮歌词三项字号。音频对齐的几个开关、背景律动是机器本地，这是有意的。
- **退役键**：一共 29 个。
  - 28 个已经在死键名单里。
  - `np:overlayWidth` 有意没进（旧位置迁移还在读它），结果是一直被导出、镜像、从不删除，跟 08 章的说法对不上。
  - `np:unsavedColorThemeSnapshotJSON` 不在任何名单里。
  - 没有旧键 → 新键的映射：旧悬浮歌词 / OBS 的三项比例，本机升级时也是直接丢掉。
- **引擎侧**：`config.json`、`features.json` 这一轮没有字段增删，老文件导入是安全的。格式版本还是 1，导入时只记日志。
- **不在导出范围的设置类文件**：
  - `lyrimuse-stage-params.json`、`lyrimuse-stage-backdrop.json`：开发者调参文件，AM 对齐参数在这里；
  - 音频对齐的开头偏移记录 `lyrimuse-audio-align-state/`。
- **自测缺口**：
  - 还没有「每个新键要么导出、要么明确分类」的守卫；可以照 `TelemetryTests` 里「每个 @Published 要么比较、要么排除」那一条写。
  - OBS 的新键、这一轮的新死键都没有自测。
  - `WebLyricsTests.swift:951-957` 还在核已经删掉的 `WebLyricsObsFeed.swift` 和 `obsSongCard`，会红。这不是关于页这一项改出来的。
- **关于页顺带留下的**：删掉 `GitHubStarsService` 以后，`githubStarCount`、`githubStarCountFetchedAt` 两个键没人删，建议加进死键名单（`pruneObsoleteDefaults` 不看前缀）。

### 8.1 设计：配置备份带上 Apple Music 登录（用户选了「补上」，等这一轮编译修错结束再实现）

**1. 恢复登录最少要什么**

| 东西 | 在哪 | 带不带 | 理由 |
| --- | --- | --- | --- |
| 令牌 `media_user_token` | 钥匙串凭据项（`CredentialVault.mediaUserTokenKey`）；钥匙串写不进时临时留在令牌文件里 | **带** | 引擎查歌词用的就是它；设置页判断「已连接」也靠它 |
| 店面 `storefront`、`saved_at`、`expires_at` | `lyrimuse-applemusic-token.json` | **带** | 引擎按店面发请求；设置页按 `expires_at` 提示「该重连了」。缺了也能连，但会先按空店面问一轮 |
| apple.com 的 WebKit cookie（`media-user-token`、`itua`） | `WKWebsiteDataStore.default()` | **不带** | 只有登录窗口那一下用它，登录完引擎和设置页都不读；导出整个网站数据存储，范围太大，也不好恢复 |
| 引擎的观察 `lyrimuse-applemusic-status.json`（`token_fp`、`rejected_at`） | 数据目录 | **不带** | 那是引擎对某个令牌问出来的结果，换了令牌就按指纹失效；带过去只会把旧的「被拒」挂到新机器上 |

**2. 怎么读写**

- **导出**（`buildExportData`）：
  - 包里多一段 `appleMusic`：`{"media_user_token", "storefront", "saved_at", "expires_at"}`，时间是 Unix 秒。
  - 令牌先取钥匙串的，没有再取令牌文件里的旧字段；都没有（没连 Apple Music）就不写这一段。
  - 钥匙串读不出时这一段也不写，`lastExportOmittedCredentials` 照旧置真，界面照旧说「备份中不含账号凭证」。
  - 文件照旧 0600（`writeSecurely`）。`AppSettingsMirror` 那份镜像只取 `appSettings`，不会带上令牌。
- **导入**（`importData`）：Core 的纯函数先校验 `appleMusic` 段：令牌是非空字符串、时间是数字、店面是字符串。
  - **没有这一段**（版本 1 的文件，或导出那台没连）：本机现有的 Apple Music 登录原样不动，跟现在一样。
  - **段坏了**：整段跳过，记进 `lastImportFailures`（「Apple Music 登录」），别的部分照常导入；现有登录不动。
  - **令牌已过期**（`expires_at` 早于现在）：跳过，提示「备份里的 Apple Music 登录已过期，请重新连接」；现有登录不动。
  - **段能用**：按「先存档、再写、失败就还原」做：
    1. 先记下本机现在的钥匙串令牌和令牌文件原样；
    2. 写钥匙串（`CredentialVaultStore.update`）；失败就到此为止，什么都没改；
    3. 再原子写令牌文件（`writeCredentialFile`，0600，只写店面和时间，不写令牌）；失败就把钥匙串还原成第 1 步记下的值；
    4. 两步都成才算换好。
  - 不动 apple.com 的 cookie。只有「断开」会清 cookie，免得下次点「连接」自动登回旧账号；导入不需要。
  - 导入完照现有流程重启 App 和引擎：引擎启动时从钥匙串读令牌，新的登录当场生效。
- **跨机器**：令牌跟账号走，不跟机器走，换机后直接能用。钥匙串条目按包标识（`<bundle id>.credentials`）找；新机器上还没有条目时，`update` 会新建一条。原版 Lyrimuse 导出的文件格式一样，也能导进来。
- **日志和诊断**：
  - 令牌绝不进日志、诊断导出、`debug/state`；导入只记「Apple Music 登录：已写回 / 跳过（原因）」。
  - 自测加源码契约：`DiagnosticsExporter` 不碰 `mediaUserTokenKey`；导入、导出路径的日志行里不出现令牌变量。

**3. 格式版本**

- `exportFormatVersion` 从 1 升到 2，版本 2 只多 `appleMusic` 一段。
- 版本 1 的文件：没有这一段，按「没有这一段」处理，其余照旧。
- 新版本的包导进旧版 App：旧版本来就忽略认不出的段，照样能导入，只是不带 Apple Music 登录。
- 比本版还新的包：照现在只记日志、认得的照用。
- Core 加一个 `ConfigBundleMigration.migrate(_:from:)` 当迁移入口。1→2 不用改数据；以后改键名、拆段都在这里做。

**4. 提示文案**（实现时按 15 种语言加）

- 「设置文件」那一行副标题：「含明文凭证（含 Apple Music 登录）；导出为设置与歌词库两个文件，导入将覆盖全部设置」。
- 导出确认：「文件中包含账号凭证、密钥和 Apple Music 登录的明文，拿到文件的人可以直接使用你的账号。请妥善保管，请勿分享。歌词库将另存为同名的第二个文件，迁移时请一并拷贝」。
- 保存到 iCloud 的确认：同样点明「含 Apple Music 登录」。那一步是把明文推上 iCloud 和你所有设备。
- 导入确认：文件里带了登录时加一句「将替换本机的 Apple Music 登录」，没带时说「本机的 Apple Music 登录保持不变」。

**5. 另外两个分类缺口和守卫**

- **`np:overlayWidth`**：旧悬浮窗位置迁移读完它就删（`FloatingLyricsController` 现在只删 `np:overlayPositionTop`），并放进机器本地名单：它只跟那台机器的屏幕坐标配对才有意义。不进死键名单，因为死键在启动时就被删，会抢在迁移之前。
- **`np:unsavedColorThemeSnapshotJSON`**：没人读了，进死键名单，启动时删、不导出不导入。
- **`githubStarCount`、`githubStarCountFetchedAt`**（关于页删 star 数以后留下的）：一并进死键名单。
- **守卫**：
  - Core 放纯函数 `DefaultsKeyAudit`：输入全部默认键、导出前缀、机器本地名单、死键名单、明确不导出的名单，返回「没归类的键」和「名单里已经没人读的键」。
  - 自测扫 App 源码里的默认键字面量和 `AppSettings.Keys`，再读 `ConfigPortability` 里的几张名单，喂给这个函数。照 `TelemetryTests` 里「每个 @Published 要么比较、要么排除」那条的写法。
  - 判据：
    - 带 `np:` / `KeyboardShortcuts_` 前缀的键默认算导出，新键不用登记，满足「默认就覆盖到」；
    - 不带前缀的键（`settings:lastTab`、`betaFeedURL` 这类）必须列进「明确不导出」名单，写一句理由，不然自测红；
    - 机器本地名单里的键要还有代码在用；死键名单里的键不许还有读取方。
- **旧比例键不做映射**：旧悬浮歌词 / OBS 那三项比例（0.65 / 0.7 / 0.7）跟新的三项字号（0.62 / 0.58 / 0.7）含义和默认值都不一样，本机升级时也没迁移、启动时直接删掉。只在导入时映射，反而会让导入和升级的结果不一样。

**实现时的自测**：

- 导出段 → 导入计划往返一致，用合成的假令牌；
- 版本 1 的包不动现有登录；
- 坏段、过期段跳过，不改动现有登录；
- 写钥匙串失败、写文件失败时都还原；
- 令牌文件 0600；
- 令牌不进日志和诊断的源码契约；
- `DefaultsKeyAudit` 的几种归类。

**实现（2026-11-30，按上面的设计；没编译、没跑测试，等统一编译）**：

- Core：
  - 新文件 `Local/AppleMusicBackup.swift`，里面三样：
    - `AppleMusicBackup`：拼导出的那一段、判断导入能不能写回、算写回后的令牌文件。`Login` 打日志时令牌打码。
    - `ConfigBundleMigration`：格式版本 2 和迁移入口。
    - `DefaultsKeyAudit`：键分类的判据。
  - `AppleMusicTokenFile` 加 `tokenFileName` 常量。
- App：
  - `ConfigPortability`：
    - 格式版本改成 `ConfigBundleMigration.currentVersion`；
    - 导出带 `appleMusic` 段，钥匙串读不出时照旧算「不含账号凭证」；
    - 导入先迁移，再按判断结果写回或跳过；跳过、失败都记进 `lastImportFailures`（「Apple Music 登录」）；
    - `np:overlayWidth` 进机器本地名单；主题草稿和 star 数那两个键进死键名单；
    - 新加「不带前缀、不导出」的名单 `unprefixedDefaultsKeys`，每一项写了理由。
  - `AppleMusicConnection.restoreLogin`：先记下原令牌，写保险箱，再原子写令牌文件；令牌文件没写成就把保险箱还原。
  - `FloatingLyricsController`：旧位置迁移时读完 `np:overlayWidth` 就删；已经迁过的，下次启动删。
  - 设置页：
    - 导出确认、iCloud 保存确认（两种文案）都写明「含 Apple Music 登录的明文」；
    - 导入确认按包里这一段说「将替换」「已过期不写回」「无法读取不写回」，没带就不提。
  - 「设置文件」那一行的副标题没改：确认框里已经写明，改副标题还要连带改设置搜索目录。
- 文案：新加 7 个键 × 15 种语言；被替换的 3 个旧键删掉。
- 自测（`OpsDiagnosticsTests`「配置备份」一段）：
  - 往返、各种坏段、过期、版本 1 不动登录、迁移；
  - 判据，以及对真代码的键分类守卫；
  - 主题草稿、star 数缓存、`np:overlayWidth` 的分类和迁移后删除；
  - 接线：先写保险箱后写令牌文件、日志不带令牌、诊断导出不碰令牌。
  - 原来那条「导入认不出就返回 false」的契约跟着改成 `rawBundle`。
- README 16 种语言：「换新 Mac」那一条补了一句「完整备份会带上 Apple Music 登录（明文），请妥善保管」。
