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

- 一行说明：「同时查询全部来源，按固定顺序聚合」，副标题解释各部分怎么取。
- 按固定名次列出全部 18 个来源（`LyricsSource.aggregationOrder`）。格子上的序号就是名次，颜色是来源的身份色：
  Apple Music › Musixmatch › AMLL › 网易云 › QQ › 汽水 › 酷狗 › LRCLIB › 酷我 › 咪咕 › LyricFind › Deezer › VIBE › Genie › PetitLyrics › Zing › Megalobiz › LRCMux。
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
  - **各部分取自**：正文、逐句时间、逐字时间、译文、读音、演唱者、背景人声分别来自哪个源，带覆盖率和语言；
  - **候选**：每个源这一轮的结局，即正文基准 / 已对齐（偏移、行匹配率、行数、逐字）/ 已剔除（原因）；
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
