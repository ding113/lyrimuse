# 聚合管线接入引擎(自动解析)

> 本文记录 `lyricsagg` 聚合管线怎么接进引擎的自动歌词解析,取代原来的「打分、取最高分」。
> 聚合规则见 `02-implementation-plan.md` §0–§2,边缘情况见 `03-edge-cases.md`。
> 工作分支:`lyrics-rewrite`。日期:2026-11-29。

## 0. 结论

- **分数不再决定显示哪份歌词。** 自动解析的每一条路径都改成:先过身份 / 版本闸,再把剩下的候选全部交给 `lyricsagg.Aggregate`,写回原来的正文格式。涉及的路径有首次解析(含首轮先上屏)、升级重试、补空、重评、手动重新匹配、按组重搜。
- **打分那一步照旧在跑。** 手动搜索弹窗(`search-lyrics`)照旧按分数排序、摊开分项。身份 / 版本闸的判据也出自它,包括判废、版本不符、末句超长。自动解析只拿它回答「这一份是不是这首歌、这一版」,不再拿它排名。
- **条目新增 `lyrics_aggregation`。** 它的形状就是跟 App 约定的契约,见 §3。聚合结果的 TTML 写进 `lyrimuse-lyrics-ttml/`。
- **判决退役,不再为自动解析写新的。** 不写 `lyrics_decision` / `lyrics_decision_applied`,也不写判决流水 `lyrics-decision-trace`。老条目上已有的两槽,以及 `lyrimuse-decisions/` 旁路文件,原样留着、不清。例外只有一个:按组重搜在 `lyrics_decision_applied` 留一条不带候选的同步标记(§3.4)。原来读存档判决的几处,对聚合条目改读 `lyrics_aggregation.matched` / `covers`(§3.1、§3.2)。
- **设置不再起作用。** `lyrics_sources`、`lyrics_source_mode`、`lyrics_source_order` 照常读,但每一轮都问全部没下架的源,优先级固定。
- **打分版本推到 33.1**(`lyricsScoringRevision = 1`)。按旧规则选的存量条目会走既有的重评路径,按聚合重新合成一次:播到时由 `needsLyricsRescore` 触发,受「自动跟进算法升级」管;全量扫库也会处理。节流、次数上限、熔断、额度都不变。

## 1. 改了什么

| 位置 | 改动 |
|---|---|
| `lyricsaggresolve.go`(新) | 核心逻辑,以 `autoLyricsFor` 为入口:<br>• 身份闸 `aggGateReason`;<br>• 优先级 `lyricsAggPriority`;<br>• 播放器原生时间基准 `aggPlayerSource`;<br>• 写回正文格式 `aggBodiesFromDoc`;<br>• 出处类型 `lyricsAggregation`;<br>• 换不换的判据:`autoLyricsDecidable`、`autoLyricsUpgradeApplies(For)`、`autoLyricsKeeps`;<br>• 日志 `logLyricsAggregation`、内存判决 `autoLyricsRoundDecision`;<br>• 身份 `aggTextBaseCandidate` / `aggMatchedIdentity`(`matched`、`covers`),判决形状的取法 `aggregationMatchDecision` / `matchedOrAppliedDecision` / `matchedOrLatestDecision`;<br>• 去掉同步 / 复用标记 `dropLyricsReuseMarker` |
| `lyricsttmlstore.go`(新) | TTML 落盘:<br>• 保存时写、复制、删,入口 `prepareLyricsTTMLLocked` / `runLyricsTTMLJobs`;<br>• 常驻进程启动时清理,`sweepLyricsTTMLDir` |
| `provisionallyrics.go` | • `lyricsEntryFromScored` 改为聚合:不写判决,多返回一份内存里的判决,给各源近况统计用;<br>• 新增 `withProvisionalLyricsPicking`,先上屏钩子在每个发布点重新聚合;<br>• 删掉 `keepShownLyrics` |
| `earlylyrics.go` | • `observe` 按这一刻的聚合结果判,看正文来源那条真实候选够不够格先上屏;<br>• 删掉「顺序优先」那一支(`priorityPickSettled`) |
| `enrich.go` | • `resolveTrackEnrichment`:先上屏钩子、各源近况统计;<br>• `finishTrackEnrichment`:候选封面兜底改用本轮候选现拼的判决 `scoredWinnerDecision`;<br>• `retryLyricsUpgradeWith` / `rescoreLyricsWith`:改用聚合与新的换词判据;<br>• `plainTextFallbackFromScored`:按固定优先级取;<br>• 删掉「顺序优先」的几个函数,包括 `priorityPick`、`priorityTiers`、`priorityRank`、`priorityUpgradeVerdict`、`lyricsAheadSourceAbsent`;<br>• `saveEnrichCacheChecked`:加 TTML 那一步;<br>• `enrichEntry`:加两个字段 `LyricsAggregation`、`lyricsTTMLPending`(后者不落盘) |
| `songentityshare.go` / `songentityshareplan.go` | • 按组重搜:`applyShareRound` 用聚合结果,`songShareApplyChoice` 写聚合出处,不写判决,只打同步标记(§3.4);<br>• `shareEvalPlan` 换成聚合判据;<br>• `songShareLyricsFields` 搬出处 |
| `enrichedit.go` | `applySaveEdit`(手改、采纳候选、批量导入):清掉出处 |
| `lyricsimport.go` | 歌词文件夹里正文 / 逐字 / 来源改过:清掉出处 |
| `backfilllyrics.go`、`crossalbum.go` | 搬歌词时出处一起搬。跨专辑「分高的赢」对聚合条目不再起作用,见 §6 |
| `borrowtranslation.go` | 聚合条目不再另借译文:译文由聚合挑 |
| `coverretry.go` | 补封面查歌手写法时,改用本轮候选现拼的判决 |
| `features.go` | • `resolveLyricsSources` 恒给全集;<br>• `lyricSourceEnabled` 只挡下架的源 |
| `lyricnativewordyield.go` | 不再看「匹配算法」 |
| `match.go` | `lyricsScoringRevision = 1` |
| `songentityfields.go` | 登记 `lyrics_aggregation`,归属「歌曲 · 歌词选择」 |
| `lyricsaggcli.go` | 加 `aggOptionsFor`:署名判断放过「男：」「合：」这类演唱者标签,见 §4 |
| `enrichindex.go` | 启动清理时加 `sweepLyricsTTMLDir` |
| 开发工具 | `resynclyricscli.go`、`covercli.go`、`songentityplan.go` 跟着改用聚合,报告里不再写分数 |
| 读存档判决的几处 | 聚合条目改读 `matched` / `covers`,见 §3.2:<br>• 学别名、旁证:`learnedartistalias.go`、`albumhint.go`;<br>• 别名表、编目署名:`artistsourcealias.go`、`lastfmcatalogsources.go`;<br>• 候选封面:`coversweep.go`、`placeholderalbum.go`、`playercoverchoice.go`、`coverretry.go`,以及 `enrich.go` 的外围补全;<br>• 同一首歌的证据和指纹:`songentityvariant.go`、`songentityincremental.go` |
| `lyricsaudioalign.go`(新) | App 内音频对齐的接收这一侧:盯请求目录、核对、不联网仲裁、写回、`lyrics_aggregation.audio` 摘要,重新聚合时按存着的对齐结果再仲裁(§10) |
| `lyricsagg/audioapply.go`(新) | `AggregateDetailed`(交出各文本来源的逐字时间)、`ApplyAudio`(事后并音频)、`AudioTextMatches`;聚合里的音频那一步挪到最后、走同一个入口(§10.3) |
| `lyricsttmlstore.go` | TTML 旁边的时间材料 `<名字>.timings.json.gz` 跟着写、复制、删、启动清理(§10.5) |
| `enrich.go` 补空捷径 | 新字段 `lyrics_searched_duration_secs`(§3.3),在 `songentityfields.go` 登记为记账类;`retiredsource.go` 一起清 |

## 2. 数据流

```
各源检索(scoredLyricCandidatesStreaming,打分照旧,给手动搜索和身份闸用)
  → 身份 / 版本闸(aggGateReason)          挡下的进 candidates(rejected + 原因)
  → 按固定优先级排(lyricsAggPriority)    不按分数,别让分数从输入顺序漏进去
  → aggCandidatesFromScored                 YRC / LRC 二选一、背景人声挂回主句、丢掉借来的译文
  → lyricsagg.Aggregate(TimeBase = playerNative,PlayerSource = aggPlayerSource)
  → aggBodiesFromDoc                        写回 LRC / YRC / 译文 / 罗马音 / 背景人声
  → 条目:lyrics_* 字段 + lyrics_source + lyrics_aggregation + 待写 TTML
  → 保存(saveEnrichCacheChecked):判决旁路 → TTML → 正文小文件 → 主缓存 → 索引
```

**优先级**(`lyricsAggPriority`)从高到低:

1. `import`:用户导入、选了「优先使用」的歌词,跟旧「顺序优先」同口径。
2. `lyricsagg.DefaultPriority`:applemusic > amll > netease > qq > soda > kugou > musixmatch > lrclib > kuwo > migu > lyricfind > deezer > vibe > genie > petitlyrics > zing > megalobiz。
   2026-11-30 用户把 Musixmatch 调到酷狗之后(原来排第二,紧跟 Apple Music)。正文、逐句、逐字、逐音节、读音、演唱者、背景人声
   都按这张表。
   **译文单独一套**(同一天用户定):netease > qq > applemusic > 其余照上面这张表(LRCMux 仍在最后)。做成「按部分覆盖名次」的
   通用机制:`lyricsagg.FeaturePriority` 是「特性名 → 排在最前的几家」,有表的部分按 `Options.rankFor` 挑(表里的按表的顺序在前,
   其余按全局名次),没表的部分照全局名次;合成的每一步都经 `orderFor(特性名)` 挑来源,不写特例分支。现在只有 `translation`
   一张表。App 设置页「歌词来源」卡的说明写着这一句,Swift 那边的 `LyricsSource.translationAggregationOrder` 跟这张表同序
   (`TestSwiftTranslationOrderMatchesFeaturePriority` 钉着)。
   用户导入、选了「优先使用」的那一份(第 1 条的 `import`)连译文也排第一:引擎的 `aggOptions` 用 `aggFeaturePriority()`
   在每张按部分覆盖的表前面加上 `import`(2026-11-30 定,那是用户点名这首要用的歌词);包里的表本身不动,Swift 那边的展示
   照旧只列网易云 › QQ › Apple Music。`TestAggFeaturePriorityPutsImportFirst` 钉着。
3. 播放器本地歌词:spotify、kkbox、amazon、lxmusic、localfile。
4. `lrcmux`。
5. 名单之外的源按 `lyricSourceNames` 的固定顺序垫底。

每个源一个名次,不会出现同名次时再按分数决先后的情况。

**名次改了之后老条目怎么跟上**:只在播到那首歌时按新名次重新合成,不升打分版本号。
- 打分版本号一落后,全量扫库会把整个库当成第 2 层重新过一遍(`lyricsFullScanTier`),按组重搜也会让所有组重搜一轮
  (`songShareState.due`),对歌词源不温和。
- 所以每份聚合结果在 `lyrics_aggregation.priority` 里记下合成时的名次指纹(`lyricsagg.PrioritySignature`,全局名次连同按部分
  覆盖的表一起算,§3.1),在 `lyrics_aggregation.pipeline` 里记合成规则的版本(`lyricsagg.PipelineVersion`)。
  播到一首时,名次指纹对不上(老条目没有这个键也算)、或者管线版本比现在的旧,就走跟版本落后同一条重评
  (`needsLyricsReaggregate` → `rescoreLyrics`):一首一首来,一次全源搜一轮。
- 2026-11-30 这一版同时改了几样:全局名次(Musixmatch 调后)、译文名次、管线版本 2(加逐音节层,`21-syllable-layer.md`)、
  管线版本 3(括号写的背景人声,§11)。同一版发的话老条目播到时重新合成一次就全跟上了,只重搜一轮;用户机器上已经装过
  管线 2 的构建(2026-11-30 那首歌的条目已经是 2),所以括号这一条单独升到 3,装上修好的构建后这些条目还会再重新合成一次。
  管线 3(括号、译文行数,§11、§12)装上之后又改了背景人声的挑法(按行从几家挑,§13),升到 4。
- 闸和节流跟版本落后那条一样:手改、纯音乐、钉过时间轴、关了「自动跟进算法升级」的都不动;同一版打分规则下试满 3 次不再试,
  两次之间至少隔 1 小时。没播到的条目不动,全量扫库也不会因为改名次把它们挑出来。

**时间基准**:正在放的播放器自己给的那一份当候选,时间基准选项是 TimeBase playerNative。「自己给的」指两种:

- 它自家的歌词源,且身份由播放器本地数据给定(`IdentityFromLocalClient`);
- 读它本机缓存来的那几家(`isPlayerLocalLyricSource`)。

聚合在它进主簇、行匹配 ≥ 0.6、时间轴可用时拿它当时间基准;否则按优先级取。

**首轮先上屏**:每个发布点都按那一刻到手的候选重新聚合一次。发布点有三个:首轮中途、首轮收齐(补查轮入口)、最终定案。

- 「什么时候先上屏」照旧由 `earlyLyricsVerdict` 定:靠得住就立刻上,或者等满宽限期后上。判的是聚合正文来源那条真实候选。
- 「显示哪一份」由聚合定。
- 首轮收齐时,如果聚合结果上屏后看得出差别(`sameShownLyrics`),就再提交一次。

**身份 / 版本闸**(`aggGateReason`,机读原因):

| 原因 | 判据 |
|---|---|
| `untimed` | 纯文本、没有时间戳 |
| `identity-mismatch` | 语言对不上歌手和歌名,即 `rejectWrongLanguage` |
| `credits-only` | 整份只有署名行 |
| `instrumental-version` | 本地是伴奏版 |
| `version-mismatch` | 版本限定词不符、两场不同的现场、连续混音配不上 |
| `duration-overshoot` | 末句比曲长晚 5 秒以上 |
| `garbled` | 乱码,而且别家有干净的 |
| `timeline-intrusion` | 间奏里插进了别处的词 |
| `duration-mismatch` | 只在手动搜索换时长补搜时出现,自动路径见不到 |

下面这些**不在闸里挡**,交给聚合自己按时长、时间映射、斜率判:

- 末句早于曲长(长尾奏);
- 自报曲长对不上(当成另一次录音:正文照用,时间轴不用);
- 整体平移;
- 自报曲长差 5–12%。

## 3. JSON 契约(实现版)

```json
"lyrics_aggregation": {
  "pipeline": 3,
  "at": "2026-11-29T15:04:05Z",
  "text_source": "applemusic",
  "time_base": "applemusic",
  "features": [
    {"name": "text", "source": "applemusic"},
    {"name": "line_timing", "source": "applemusic"},
    {"name": "syllables", "source": "qq", "coverage": 1},
    {"name": "subword_timing", "source": "amll", "coverage": 0.8},
    {"name": "translation", "source": "netease", "lang": "zh-Hans", "coverage": 0.93}
  ],
  "candidates": [
    {"source": "applemusic", "status": "text-base", "lines": 42},
    {"source": "amll", "status": "aligned", "line_match": 1, "lines": 42, "syllables": true, "subword": true},
    {"source": "qq", "status": "aligned", "offset_ms": -200, "line_match": 1, "lines": 42, "syllables": true},
    {"source": "kugou", "status": "rejected", "reason": "version-mismatch", "lines": 40},
    {"source": "lrclib", "status": "rejected", "reason": "untimed", "lines": 0}
  ],
  "audio": null,
  "ttml": "lyrimuse-lyrics-ttml/<sha256(key) 前 32 位>.ttml",
  "matched": {
    "source": "applemusic",
    "artist": "Gloam Pine",
    "title": "Song",
    "album": "Album",
    "duration_secs": 61.5,
    "cover": "https://img.example/a.jpg"
  },
  "covers": [
    {"source": "qq", "url": "https://img.example/q.jpg", "album": "Album"}
  ]
}
```

**跟约定的差别**:

- **特性名**:按契约改了写法。`lineTiming` → `line_timing`,`syllableTiming` → `syllables`,`agents` → `speakers`,`backgroundVocals` → `background`。TTML 的 `lm:provenance` 照旧用 lyricsagg 自己的写法。
- **逐音节**(2026-11-30,管线版本 2,`21-syllable-layer.md`):`features` 多一项 `subword_timing`(lyricsagg 写 `subwordTiming`):
  词被切成音节的那一层取自哪家,`coverage` 的分母是有字母文字多字母词的行,几家混用时 `note` 是 `mixed:…`;只有词级数据时不写。
  `candidates` 每项多一个可选的 `subword: true`(这份候选整首判成逐音节来源)。名字故意不带 `syllable`:App 把 `syllables` /
  `syllable_timing` / `syllableTiming` 都认成逐字层,老版本读到新名字直接跳过。`dependsOn()` 把它的来源也算进去。
- **字段原样**:`features` / `candidates` 原样是 `lyricsagg.FeatureProv` / `CandidateProv`。所以 candidates 里对齐过的那几条还多带 `blocks`、`residual_ms`、`slope`,features 可能带 `confidence`,都是零值省略。
- **`candidates` 的范围**:
  - 引擎身份闸挡下的那几条也在里面,`status` 为 `rejected`,原因见 §2。
  - 「曲库里有这首、没有词」「纯音乐」这类搭车标记不是候选,不进来。
  - 整张表按 §2 的优先级排。
- **`ttml`**:
  - 聚合刚出来、还没保存时是空串;保存那一步写好文件后才填路径。
  - 复制或写失败时清空。
  - 启动清理时发现文件不在,也清空。
- **`audio`**:没并过音频对齐时是 `null`;App 交来的音频对齐结果并进来之后是仲裁摘要,见 §10.4。
- **聚合失败时没有这个字段**,也就是没有带时间戳的结果。纯文本兜底、文件自带歌词优先这两种情况也没有。

### 3.1 可选键 `matched` / `covers` / `priority`

契约八个键之外只加这三个,都可省略。App 的解码器不认识的键直接跳过,老版本读到也不出错。它们记的是「这份聚合配上的是哪一条」,给原来读存档判决的那几处用(§3.2)。

- **`matched`**:正文基准(`text_source`)那一条候选报的身份。
  - `source` 恒有。`artist` / `title` / `album` / `cover` 是那个源报的,去掉首尾空白,空的省略。
  - `duration_secs` 是「歌曲版」时长,按这个顺序取:
    1. 正文来源自报的曲长;
    2. 它没报时,用它借来的那个(amll 的 `borrowed_duration_secs`);
    3. 再没有,取对上了(`aligned`)的候选自报曲长的中位数;
    4. 都没有时省略。

    原来判决里 `song_duration_secs` 的取法是「胜者自报,否则全部候选的中位数」。这里只取对上了的候选,另一个版本(现场版、MV)的曲长混不进来。App 的进度条兜底改读这个键,键名固定为 `lyrics_aggregation.matched.duration_secs`。
  - **同一个源来了好几条时**(别名轮、换时长那一轮各带回一条),出处只记源名。当了基准的,取正文跟聚合结果对得上行数最多的那条(`aggTextBaseCandidate`)。身份跟着它走,条目上的来源页、匹配到的歌名也一样。上一版取的是同源里排在最前的那条,可能正是离群的那一条。
- **`covers`**:对上了(`aligned`)的其余候选自带的封面。
  - 按 §2 的优先级排,按地址去重。跟 `matched.cover` 重复的不记。最多 5 张。
  - 每项是 `{source, url, album}`,`album` 为空时省略。`album` 是约定之外加的,记那个源报的专辑:候选封面兜底要核它对不对得上本地这张(`candidateCoverAlbumFits`),本地有专辑名而候选没有时,那张封面用不上。
  - 不收的:被闸挡下的,离群的。同一个源来了好几条、又不是每条都对上了的也不收,因为分不清是哪一条对上了。
- **`priority`**:合成时用的来源名次的指纹(`lyricsagg.PrioritySignature`:源名按名次用 `>` 连起来;有按部分覆盖的表时,按特性名
  排好、各写成「特性名=表」用 `;` 接在后面;整串算 FNV-1a 64 位,16 位十六进制)。只给引擎自己判「是不是按旧名次合成的」
  (§2「名次改了之后老条目怎么跟上」),App 不读。2026-11-30 加的,那之前合成的条目没有。
- **没有 `matched` / `covers` 的情况**:不是聚合结果的歌词(文件自带优先、手改、老条目)。读的人照旧读存档判决。本分支更早那一版写下的聚合结果也没有 `matched`,要等这条下次重新聚合才补上。打分修订号没有为此再升。

### 3.2 谁读它们

`enrichEntry.aggregationMatchDecision()` 把 `matched` / `covers` 拼成判决的形状:胜者是正文来源,每条候选都记正分 1,`song_duration_secs` 取 `matched.duration_secs`。在它之上有两个取法:

- `matchedOrAppliedDecision`:有聚合结果时用拼出来的这份,否则回到 `lyrics_decision_applied`。
- `matchedOrLatestDecision`:同上,否则回到 `lyrics_decision`。

原有的 `decisionWinnerArtist`、`decisionSongDurationSecs`、`winnerCandidateCover`、`decisionCandidateCovers`、`coverRetryArtistNames` 都不用改。有聚合结果时,换词之前存着的旧判决一律不读,它描述的是被换掉的那份歌词。

| 读的地方 | 聚合条目读 | 老条目照旧读 |
|---|---|---|
| 学歌手别名 `learnedSourceArtistAlias`(`winningCandidateArtist`) | `matched.artist` | `lyrics_decision_applied` 的胜者署名 |
| 专辑回填的旁证 `lyricResolvedArtists` | `matched.artist` | 同上 |
| MV 的歌曲版时长 `albumHintDurationSecs` | `matched.duration_secs` | `appliedSongDurationSecs` |
| 歌手别名表:`refreshArtistSourceAliases`(常驻进程)、`loadArtistSourceAliases`(子命令读盘) | `matched.artist` | 胜者署名 |
| 编目匹配的歌词署名 `enrichLyricsWinnerArtists` | `matched.artist` | `winner_artist` |
| 后台补封面 `coverSweepFillFromDecisions`、占位专辑迁移、播放器封面挑选、外围补全兜底、补封面时缓存里那份 | `matched.cover`,然后是 `covers` | `lyrics_decision` 的候选 |
| 同一首歌的证据 `loadDecisionTitles` | `matched.title`;`matched.source` 是网易云时,它也算这个 id 登记的歌名 | 两槽的候选 |

编目匹配那一处另有一点:没搜到词的新条目既没有判决、也没有聚合结果,原来会一直算「还没解析完」(pending),每次打卡都重判。现在这一轮有源回过话(`lyrics_sources_responded` 非空)就算解析完了,只是没有名字。

同一首歌的建表指纹(`songEntityPrintOf`)加上了聚合结果的 `at`、`text_source` 和 `matched` 的源 / 歌名 / 歌手。证据改读 `matched` 之后,它一变就要重算。

### 3.3 `lyrics_searched_duration_secs`(条目字段,记账类)

`needsLyricsFirstFill` 里有一条捷径:这一轮的时长跟落成没词的那一轮不同,就不等退避马上补。原来它看那一轮判决的 `duration_secs`,`matched.duration_secs` 顶不了:

- 没歌词就没有聚合结果;
- 它记的是歌曲版时长,不是那一轮按多少秒搜的。

所以另记一个字段:

- **记**:首次解析落成没歌词、又不是纯音乐时,记下那一轮的曲长。
- **清**:第一次补空时清掉;下架源清理时一起清。
- **读**:这个字段优先;没有时看老条目判决里的时长。
- **捷径多了一道闸**:补空时刻也得是 0,也就是一次都没补过。原来补一次空会把判决里的时长改成现在的。现在不写判决了,老条目判决里那个时长不会更新;断网时补空不算一次尝试、计数不涨,不加这道闸就会每拍重搜。

### 3.4 同步 / 复用标记

- **按组重搜照旧打标记**:`applyShareRound` 在 `lyrics_decision_applied` 记一条标记,只有三个键:`path: "song-entity-share"`、`decided_at`,搜的不是这一条时再加 `reused_from`。不带候选,不带胜者,跟手改副本那条(`songShareCopyManual`)同一个形状。`songShareFollower`、`songShareAutoCopyOf`、`songOwnLyricsEntry` 靠它认出副本。上一版把它跟判决一起停写了,这是错的,这次补回。
- **换了词就去掉标记**:重评、升级重试按聚合换了词时(开发工具 `resync-lyrics` 也一样),去掉 `lyrics_decision_applied` 里从别的写法同步 / 复用来的标记(`dropLyricsReuseMarker`),包括 song-entity-share、cross-album-reuse、artist-alias-reuse 三种。原来换词时整槽改写成这一轮的判决,标记自然就没了。别的旧判决原样留着。

### 3.5 什么时候清掉 `lyrics_aggregation`

歌词不再是自动聚合的那一份时清掉。具体有:

- 手改、采纳候选、批量导入(都走 `applySaveEdit`);
- 歌词文件夹里改了正文、逐字或来源;
- 「优先用歌曲文件自带的歌词」生效;
- 下架源清理;
- 条目被删或清空。

清掉后,盘上的 TTML 在下一次保存时删掉。同曲共享、跨专辑复用、补外围收词时,出处跟着歌词族字段一起搬。

## 4. 写回格式

**LRC**:

- 每行写成 `[mm:ss.xx]` 加正文,沿用仓库既有的导出口径 `formatLRCStamp`。
- 演唱者照 TTML 来源的老写法编成行首前缀(`amllSpeakerPrefixes`)。group 写「合：」;独唱两位以上编成 v1：、v2：……,最多到 v8;只有一位独唱时不写。App 的 LyricDuet 认这一套。
- 唱完离下一句开始 ≥ 1 秒时,在唱完那一刻补一行只有时间戳的行尾标记。App 的行级歌词靠它判句尾(`parseEndMarks`)。
- 末句的行尾如果是聚合自己补的,不写标记。补的规则是 min(曲长, 行首 + 8 秒),或行首 + 5 秒。
- 末尾换行跟着正文来源原样的写法走。所以只有一个来源、什么都没改时,写回的就是它那份原文。

**YRC**:

- 有逐字时间的行占全部行一半以上时才写,口径同 `wordTimingCoverageFloor`。
- 写的时候每一行都写进去。只有逐行时间的那几行整句写成一个词,同 TTML 的 `lm:sync="line"`。
- 这一条偏离了「只在有逐字时间的地方写」的字面要求,原因是旧渲染器:App 的 `LyricsSyncEngine` 在逐字行数够正文一半时**只用逐字那一份**(`usingWords`,`baseLines` 清空),YRC 里缺的行会整句不显示。
- 覆盖不到一半时不写 YRC,TTML 里逐字照写。
- 前缀词写成零时长的 `(行始,0,0)v1：`,同 `buildYRCLine`。

**译文 / 罗马音**:

- 时间戳跟主句那一行逐字相同,App 按时间戳精确配对。
- `lyrics_tr_lang` 按 `amllTrLangTag` 记:简体记 `zh`,繁体记 `zh-Hant`,其余记主语言子标签。
- 译文来源跟正文来源不是同一家时,`lyrics_tr_source` 记成 `borrowed:<源>`。
- 聚合的目标语言就是设置里的译文语言。中文歌、目标是中文时不挂译文。

**背景人声**:`lyrics_bg` 用 YRC 语法,行头是所属主句的起止,跟 YRC 那一行的行头一样。

**`lyrics_source`**:取聚合的正文来源。来源页、匹配到的歌名 / 歌手 / 专辑 / 封面、ISRC 都跟着正文来源那条候选走。`lyrics_score` 写 0。

**署名判断修了一处**:引擎的 `isCreditLine` 有一条「1~8 个汉字 + 冒号」的结构判定,会把对唱歌里「男：」「女：」「合：」开头的每一行都当成署名,清洗之后整份候选只剩零行。现在 `aggOptionsFor` 按这一轮候选认出的演唱者标签放过这类行(`isCreditLineWithSpeakers`),CLI 的 `aggregate-lyrics` 也一起用上了。

## 5. 兜底

- **文件自带歌词优先**:开着「优先用歌曲文件自带的歌词」,而且文件自带的那份干净、能用时,原样用它,不聚合,没有 `lyrics_aggregation`。升级重试、重评的取舍照旧(`preferLocalFileUpgradeVerdict`)。
- **纯文本**:没有带时间戳的候选过关(全被闸挡下,或聚合返回 `ErrNoCandidates`)时,`plain_lyrics` 取一条纯文本。
  - 文件自带的排第一,其余按 §2 的优先级取,不看分数、不看到达顺序。
  - 原来网易云 / QQ 的纯文本排在别家后面,现在按优先级排在 lrclib 前面。
  - 「只在为空时写」的规矩不变。
- **纯音乐**:跟原来一样。聚合给不出结果时看纯音乐标记、汽水本地队列、伴奏版本名。播放器自己说是纯音乐时,`autoLyricsFor` 一条都不用。
- **重评 / 升级重试换不换**,都不比分数:
  - **能不能判**(`autoLyricsDecidable`):现在这份依赖的来源这一轮都要回了话。旧管线选的,看它的来源(口径同 `rescoreDecidable`)。聚合结果,看出处里正文、逐句、逐字(含 `mixed:` 列出的几家)、译文、读音的来源。依赖播放器本地歌词、而这首此刻正用别的播放器放时,不等它。不能判时什么都不改,全量扫库会收尾再试。
  - **换**:能判,而且聚合结果换上去屏上看得出差别(`lyricsCandidateAddsNothingShown` 的反面)。
  - **不换、记出处**:看不出差别时不换词,出处记成这一轮的聚合,旧分数清零,打分版本照常追平。
  - **另一首歌的词**:跟这一轮哪份都对不上(`rescoreCurrentContradicted`,看的是正文来源那条候选的证据)时,当前来源没应答也可判,并且一律换。
  - **只有署名**:一律换。
- **用户给的那份**:
  - 手改过的(`ManualLyrics`)照旧不碰。
  - 采纳候选、内容还原样在的(`lyricsFromUser`),自动路径也不拿聚合结果顶掉。这一条比旧管线严:旧管线靠「分数高出一截才换」护着它,而聚合结果几乎总跟单个来源的候选不同。
  - 手动重新匹配照换。
- **校准过时间轴的**:照旧不碰。

## 6. 存量与旧数据

- **版本 33.1**:按 v33 及更早规则选的条目都落后,播到时和全量扫库时按聚合重新合成。节流 1 小时,每版 3 次,熔断、额度不变。下一个正式版按 match.go 的规矩把主版本号定成 34、修订号归零。
- **旧判决**:不清。重新聚合过的条目,旧的 `lyrics_decision_applied` 还留着,说的是旧打分管线那一轮。界面有 `lyrics_aggregation` 时应以它为准;引擎里读胜者身份、候选封面的几处已经这么做(§3.2)。从别的写法同步 / 复用来的那几种标记例外,换词时去掉(§3.4)。
- **跨专辑「分高的赢」不再起作用**(`adoptCrossAlbumSiblingLyrics` / `crossAlbumSiblingLyrics`):
  - 聚合条目、文件自带优先选的,分数都记 0;
  - 聚合条目本身也直接跳过;
  - 新旧打分版本之间本来就不比。
- **各源近况统计照记**:胜者记成聚合的正文来源。导入清单那一轮照旧不记(`skipStats`)。

## 7. 设置

- **`lyrics_sources`**:照常解析,`resolveLyricsSources` 恒给全集,包括热读那一路。`lyricSourceEnabled` 只挡下架的源。
- **凭据照样要紧**:Apple Music 没连账号时那一路自己报「没连接」、不发请求;musixmatch 照它自己的 token 流程走。
- **熔断、额度、冷却**:不变。「只在播放那一侧问」(megalobiz、lrcmux)也不变。
- **`lyrics_source_mode`**:不再分叉任何逻辑。只剩一个用处:没写过 `prefer_local_file_lyrics` 时按它补缺省,让「优先用歌曲文件自带的歌词」跟 App 显示的一致。
- **`lyrics_source_order`**:读了不用。
- **测试里的限定**:测试直接改 `featuresRef().LyricsSources` 的那几处,照旧能把一轮限到几个假源上,不会连到真的歌词服务。这是进程内的开关,不是用户设置:用户设置走文件,文件那一路恒为全集。

## 8. 测试

**新增 `lyricsaggresolve_test.go`**,正文一律用合成词:

- `TestAutoLyricsAggregateBeatsHigherScore`:分高的酷狗输给 Apple 当正文,逐字从酷狗投过来。
- `TestAutoLyricsWriteBackFormat`:写回格式,包括前缀、行尾标记、YRC 补行、借来的译文、背景人声。
- `TestAutoLyricsSkipsSparseYRC`:逐字覆盖不到一半时不写 YRC。
- `TestAutoLyricsUntimedFallback`:纯文本兜底。
- `TestLyricsAggregationJSONShape`:契约的八个键、特性名、被挡下的候选及原因。
- `TestAggGateReason`:身份闸。
- `TestAutoLyricsPlayerNativeTimeBase`:播放器原生时间基准。
- `TestAutoLyricsReplaceRules`:能不能判、看不出差别、采纳保护、手动重新匹配。
- `TestProvisionalLyricsReaggregate`:每个发布点重新聚合。
- `TestLyricsTTMLWrittenAndCollected`:TTML 的写、复制、删、启动清理。
- `TestManualEditClearsLyricsAggregation`:手改清出处、删 TTML。
- `TestRescoreReaggregatesOldScorerEntryEndToEnd`:旧条目重评后按聚合合成;旧判决留着,不写新的。

**新增 `lyricsaggmatched_test.go`**,覆盖 `matched` / `covers` 和读它们的每一处:

- `TestAggMatchedIdentity`:身份、曲长的三级取法、covers 的去重 / 封顶 / 只收对上了的。
- `TestAggTextBaseAmongSameSourceCandidates`:同源两条时,身份跟当了基准的那条走。
- `TestAggregationMatchDecision`:拼出来的判决形状;老条目回到判决两槽;有聚合结果时不读旧判决。
- `TestAliasAndAlbumHintReadAggregationMatched`:学别名、专辑回填旁证、MV 歌曲版时长。
- `TestArtistSourceAliasesReadAggregationMatched`:别名表的内存重算和读盘两条路。
- `TestCatalogLyricsIdentityReadsAggregationMatched`:编目署名,以及没搜到词的新条目不再一直 pending。
- `TestCoverSweepFillsFromAggregation`:后台补封面先用 `matched.cover`,专辑对不上时用 `covers`。
- `TestSongEvidenceReadsAggregationMatched`:同一首歌的证据和建表指纹。
- `TestNeedsLyricsFirstFillSearchedDuration`、`TestFirstFillRetiresSearchedDuration`:补空捷径的新字段,以及「补过一次就不再触发」。
- `TestRescoreReplacementRecordsMatchedAndDropsShareMarker`、`TestDropLyricsReuseMarker`:重评换词后的 `matched`,以及去标记。

**跟着改的用例**:

- `TestApplyShareRound` 改回钉同步标记。
- `TestLyricsAggregationJSONShape` 允许、并核对两个可选键。
- `TestPlayerCoverIsWired` 的源码钉子换成 `matchedOrLatestDecision`。
- 金标 `songGoldenEntryFieldsReplaced` 加 `LyricsAggregation`:金标里当前候选的歌名本来就换成摘好的存。

**改写 `lyricspriority_test.go`**,改钉「设置照常读、不再起作用」:

- `TestLyricsSourceSettingsAreReadButIgnored`
- `TestAutoLyricsIgnoresSourceOrderAndMode`
- `TestPickLyricCandidateIgnoresPriorityMode`
- `TestNeedsLyricsRetryIgnoresPriorityOrder`

**退役 / 改写**的旧用例,都在用例注释里写明了原因:

- 「顺序优先」的挑法、升级、先上屏、重试规则;
- 热读关源;
- 「存着的高分挡换词」「换了会丢逐字就留」;
- 最终定案留在屏上那个源(`keepShownLyrics`);
- 判决两槽的写入;
- 网易云 / QQ 纯文本垫后。

命令(go1.24.4)的结果,有标签、无标签两种都跑(CI 跑带 `-tags devtools` 的那一套):

- `go vet ./...` 与 `go vet -tags devtools ./...`:通过。
- `go test -count=1 ./...` 与 `go test -tags devtools -count=1 ./...`:最后两轮全部通过。
- **偶发失败,单跑都通过**:
  - `TestTestLyricSourcesReportsDailyQuotaPause`:改动之前的基线里就挂过一次,是共享假传输的计数问题。
  - `TestSodaSuggest*` 两个用例:中途挂过几次,当时新写的端到端用例还没套上离线环境。改成 `setupRescoreTest` 之后再没出现。

## 9. 还没做的

1. **App 侧**:
   - 「解析决策」面板对重新聚合过的条目还会显示旧判决,应改成有 `lyrics_aggregation` 时显示聚合出处。
   - 设置页的「歌词来源」开关、「匹配算法」「顺序」已经不起作用,需要隐藏或改文案。
   - 手动重新匹配的结果里 `winner_score` 恒为 0,界面别再显示分数。
2. **读存档判决的几处**:已经改读 `matched` / `covers` / `lyrics_searched_duration_secs`(§3.1–§3.3)。剩下的比旧判决少一些信息:
   - 补封面换歌手写法(`coverRetryArtistNames`)只拿得到 `matched.artist`,旧判决能给两个不同写法。
   - 网易云登记的歌名只在网易云当正文来源时有。
   - 同曲共享挑「组里现有哪份最好」(`songPlanLyricsFor` / `songPlanBetter`)还读旧判决的打分版本和分数。聚合条目没有这两样,同为逐字 / 逐行时排在老条目后面。全部重新聚合完之后,就只按份数和指纹比。
3. **原始候选不落盘**:方案 §1.3 的 `lyrimuse-lyrics-candidates/` 还没做,所以每次重新合成都要联网一轮。
4. **音频对齐**:接收这一侧已经接上(§10)。这一份分支之前写下的聚合结果没有时间材料,App 交来的对齐结果会以 `no-timings` 作废,要等那条重新聚合一次。
5. **聚合自己还没处理的**:基准本身被插词、同一句副歌出现不同译法。见 `03-edge-cases.md` 里标 ⏳ 的那几条。
6. **升级重试比旧管线保守**:
   - 当前正文来源这一轮没回话就不换。旧管线分高就换。
   - 现存那份带逐字时,`needsLyricsRetry` 照旧不重试,所以排在前面、上一轮缺席的源回来了也轮不到它。旧「顺序优先」那条越闸规则随设置一起删了,没有改成固定优先级的版本:没连账号的 Apple Music 每一轮都算「缺席」,会让几乎每一条都白重试。
7. **撤销手改的边角**:撤销会恢复旧出处,但 TTML 已经在手改那次删了。下一次常驻进程启动时路径清空,在那之前 App 读不到文件,要能退回正文那几块。
8. **主缓存变大**:每条聚合条目多 1–2 KB 出处。
9. **旧判据留作对照**:`pickLyricCandidate`、`lyricsUpgradeApplies`、`rescoreKeepsLyrics`、`keepsShownLyricsOver` 只剩单测、金标和开发工具在读。等 App 侧不再需要对照时可以删。

## 10. App 内音频对齐:接收这一侧

App 对一首歌录下的音频跑 CTC 强制对齐(可以分几次播放采齐,凑够了才交,见 `10-audio-alignment.md` §6.1),把结果交给常驻引擎;
引擎核对、仲裁、写回。这一节是最终契约,
实现在 `lyricsaudioalign.go`(接收、核对、写回、重新聚合时再仲裁)和 `lyricsagg/audioapply.go`(不联网的仲裁入口)。

### 10.1 请求

- **位置**:`<配置目录>/lyrimuse-audio-alignment/<uuid>.json`。配置目录就是主缓存所在的那个目录,也是 `lyrics_aggregation.ttml` 那个相对路径的起点。目录不在时引擎启动会建上。
- **写法**:一份结果一个文件,原子写(先写临时文件再改名)。名字以 `.` 开头、或者不是 `.json` 结尾的文件引擎不看。
- **内容**:

```json
{
  "version": 1,
  "key": "<enrich key>",
  "ttml": "lyrimuse-lyrics-ttml/<sha256(key) 前 32 位>.ttml",
  "ttml_sha256": "<这份 TTML 文件字节的 sha256,64 位十六进制>",
  "alignment": {
    "model": "…",
    "captured_at": "2026-11-29T15:30:00Z",
    "passes": 2,
    "lines": [
      {"key": "L1", "start": 1120, "end": 4120, "conf": 0.92, "voiced": 0.9,
       "syl": [{"start": 1120, "end": 2120, "text": "amber", "conf": 0.9}]}
    ]
  }
}
```

  `alignment` 就是 `lyricsagg.AudioAlignment`。时间是 TTML / 歌曲时间轴上的毫秒,行按 TTML 的 `itunes:key`(`L1`、`L2`……)对。`ttml` 填 `lyrics_aggregation.ttml` 的原值。

  `passes` 是可选字段:这份结果拼了几次播放(App 一首歌可以分几次采齐)。只记着,不参与仲裁;缺省按 1 算,没写的老格式照收。

- **音节的字**:只要是这一行正文里的那几个字就行,词间空格、标点可以不带。引擎按音节时间投回这一行原来的正文,空格和标点照原样留着。
- **处理时机**:引擎用 kqueue 盯这个目录,有新文件马上处理;盯不了时每 5 秒看一次。

### 10.2 核对

处理完的请求一律删掉,并记一行 `audio alignment` 日志(key、结局、模型、是否采用、原因、整体偏移、各结论行数)。结局有三种:`applied`、`not-applied`、`rejected:<原因>`。

作废的原因:

| 原因 | 什么时候 |
|---|---|
| `malformed` / `unreadable` | 文件读不出来,或者不是 JSON |
| `unsupported-version` | `version` 不是 1 |
| `incomplete` / `empty-alignment` | 缺 key / ttml、sha256 不是 64 位十六进制,或者一行都没有 |
| `no-entry` | 缓存里没有这个 key |
| `not-aggregated` | 条目没有 `lyrics_aggregation`。手改、采纳候选、文件自带歌词优先之后都是这样 |
| `user-lyrics` | 手改过,或者采纳的那一份还原样在(采纳锁照旧) |
| `calibrated` | 这一条(或者它读穿的同一首歌的校准)校准过时间轴。校准的偏移对着的是现在这条时间轴,换了就对不上 |
| `ttml-path-changed` / `ttml-path-invalid` | 请求里的路径不是出处里现在那条,或者不在 TTML 目录里 |
| `ttml-missing` / `ttml-sha-mismatch` | 盘上没有这份 TTML,或者字节的 sha256 对不上。也就是说,对齐时用的不是现在这份 |
| `no-timings` / `timings-stale` | TTML 旁边没有时间材料,或者时间材料不是这份 TTML 的(§10.5) |
| `text-mismatch` | 对齐结果里带音节的行,有哪一行的字跟现在的正文对不上(按聚合的归一化口径比) |
| `busy` | 见下面「先放着」,放满 30 分钟还不行 |

**先放着**:条目正有后台解析在跑,或者新的 TTML 还没落盘(下一次保存才写),请求就先留在目录里,下一拍再看。从核对到写回之间条目变了(换了词、被改了、又有后台解析在跑)也一样。请求文件的修改时间离现在超过 30 分钟,就以 `busy` 作废。

### 10.3 仲裁(不联网)

- **入口**:`lyricsagg.ApplyAudio(textDoc, timings, alignment, opt)`。
  - `textDoc`:并音频之前的那份合成结果。
  - `timings`:合成那一刻每一行上投影成功的各文本来源的逐字时间,按优先级排(`lyricsagg.TextTimings`)。
  - `textDoc` 和 `timings` 都由 `lyricsagg.AggregateDetailed` 交出来,存在时间材料里(§10.5),不用再搜一轮。
- **规则**:`applyAudio` 和 `AudioOptions` 原样不动:
  - 先按音频估整体(分段)偏移,把文本整体搬到音频的时间轴上;
  - 逐行比局部偏差:偏差小用模型;偏差大时,不同上游的文本互相印证就留文本,否则看有没有别的文本跟音频一致,只有一家文本时看置信度;中间地带按置信度二选一;
  - 对上的行不到一半,或者判「模型错」的行超过三成,整首不用模型。
- **在 lyricsagg 里改的三处**:
  - **聚合里的音频那一步挪到最后**:`Aggregate` 带着 `AudioTiming` 时,先合成整份,再走同一个 `ApplyAudio`。这样跟引擎事后并音频是同一个结果。原来夹在第 8、9 步之间,背景人声和逐音节读音是后面才挂上去的,不跟着整体偏移走,会错开。
  - **整首不用模型时正文一点不动**:原来整体偏移在逐行判之前就搬了,判出整首不用之后,时间还是搬过的,报告却说没采用。现在只交回摘要。
  - **用了模型的行按音节时间投回原文**:原来按音节的字原样拼,音节不带空格时整行的空格就没了。投回原文之后,这几行的逐音节读音丢掉,整行读音留着,因为对不上新的音节了;出处里逐字那一项按各行现在的来源重算。
  - 这三处都没动 `applyAudio` 本身。

### 10.4 写回

- **TTML**:按并过音频的结果重写。路径不变,内容和 sha256 变了。App 下一次对齐要用新的 sha256。
- **正文**:
  - LRC、YRC、背景人声按聚合的写回规则重写(§4),末尾换行跟着原来那一份。
  - 译文、读音不管是谁给的(聚合挑的、借来的、机翻、现生成的),都按主句一行一行把时间戳挪过去,文字和来源不动。App 按时间戳配对,不挪就配不上了。
  - 歌词文件夹的导出跟着更新。
- **`lyrics_aggregation`**:只改两处,其余原样(pipeline、at、text_source、time_base、candidates、ttml、matched、covers):
  - `audio`:写成仲裁摘要;
  - `features` 里的 `syllables` 和 `subword_timing`:按并过之后的来源重算(用了模型的行记 `audio`;原来有逐音节的行并进来的
    音频时间也是逐音节的,逐音节也记 `audio`)。

  `audio` 的形状(**App 要照着改**):不是完整的 `lyricsagg.AudioReport`,逐行结论只按结论数行数:

```json
"audio": {
  "model": "ctc-test",
  "captured_at": "2026-11-29T15:30:00Z",
  "applied": true,
  "reason": "",
  "offset_ms": 120,
  "blocks": 1,
  "verdicts": {"audio": 4, "text": 1},
  "passes": 2
}
```

  - `verdicts` 的键就是逐行结论:`audio` / `text` / `audio-only` / `text-only` / `no-audio`。完整的逐行结论在时间材料里。
  - `passes`:请求里写了才有(拼了几次播放);时间材料里存的对齐结果也带着它,重新聚合时再仲裁一遍照样带上。日志那一行 > 1 时记 `passes`。
  - `applied: false`(`reason` 是 `too-few-lines` 或 `too-many-deviations`)时正文、TTML 不变,只记下摘要和对齐结果。之前已经有一份用了的对齐结果时,这一份整首判不用就不记,留着之前那份(日志里结局还是 `not-applied`)。
  - `audio` 不是 `null`,就表示这条对过音频。

### 10.5 存储

- **时间材料**:`<配置目录>/lyrimuse-lyrics-ttml/<名字>.timings.json.gz`,跟 `<名字>.ttml` 同名、在同一个目录。内容是 gzip 过的 JSON:

```json
{"v": 1, "ttml_sha256": "<同一次写的那份 TTML 的 sha256>",
 "doc": { /* lyricsagg.Doc:并音频之前的合成结果 */ },
 "timings": {"chinese": false, "lines": {"L1": [{"source": "netease", "pieces": [ /* lyricsagg.Piece */ ]}]}},
 "alignment": { /* 并进来的 AudioAlignment,没并过时没有 */ },
 "report": { /* 完整的 lyricsagg.AudioReport,没并过时没有 */ }}
```

- **为什么存整份合成结果,不从 TTML 读回来**:TTML 并过音频之后就不是并之前那份了。分段偏移的映射没法从摘要里倒推;拿并过的再并一次,还会把偏移叠上去。40 行、三家逐字的一首,TTML 约 19 KB,时间材料 gzip 之后约 6 KB。
- **生命周期**:跟着它的 TTML 走(`lyricsttmlstore.go`)。
  - 写:同一个保存任务里先写 TTML,再写时间材料。
  - 复制:搬到别的 key 时一起复制,里面记的 sha256 对的正是这份一字不差的 TTML。
  - 删:出处清掉、条目没了时一起删。
  - 启动清理:TTML 没人指着了,时间材料也删;写到一半的临时文件也删。
  - 没写成时删掉旧的那份,免得配不上号。

### 10.6 重新聚合时不丢

- **再仲裁一遍**:升级重试、重评、按组重搜、`resync-lyrics` 拿新的聚合结果顶掉一条对过音频的条目之前,先走 `reapplyStoredAudio`:读出时间材料里存着的对齐结果,按新的那份并音频之前的结果再仲裁一遍。
  - 正文没变时,结果跟原来并过的一样,重评那条路会判成「看不出差别」,不换词。
  - 按组重搜时,每一位对过音频的成员各自按自己存着的对齐结果再仲裁,预先生成的罗马音时间戳跟着挪。
- **正文变了就不用它**:对齐结果里带音节的行,只要有一行跟新的对不上,就不用它,记一行日志(`audio alignment: dropped, the new aggregate's text differs from the aligned one`)。新的那份没有 `audio`。
- **不碰的**:
  - 手改、采纳的条目本来就不走这几条路。
  - 同曲共享「跟着别的写法」是整份复制那一条写法(连同它的音频状态),不在这里再仲裁。

### 10.7 测试

**`lyricsagg/audioapply_test.go`**:

- 事后并跟聚合时并是同一个结果(存下的逐字时间经过 JSON 往返照样能用)。
- 偏差小用模型。
- 偏差大时两家文本印证就留文本。
- 整首不用时正文不动。
- 音节不带空格时原文空格照留。
- 正文变了能数出来。

**`lyricsaudioalign_test.go`**:

- 采用:TTML、LRC、YRC、译文时间戳、出处、时间材料都对;装着一碰就挂的传输层,全程不联网。
- `alignment.passes` 记进摘要和时间材料,没写的请求摘要里不出现这个键(`TestAudioAlignmentRequestCarriesPasses`)。
- 十二种作废,作废时条目一点不动。
- 正忙时先放着,放太久作废。
- 三条仲裁路径:一行偏差大、整首不用、之前用了的那份不被判错的顶掉。
- 时间材料跟着 TTML 写、复制、删、启动清理。
- `reapplyStoredAudio`:正文没变就再仲裁,变了就丢。
- 走一遍重评之后,还是音频的时间。

把重评那条路的再仲裁拿掉,最后那个用例会挂。

## 11. 括号写的背景人声(2026-11-30)

**症状**(用户报的一首英文歌):有的来源用括号标背景人声,聚合没认出来、没从正文剥掉,叠唱时显示很乱,还有重复的歌词行。

**查到的结构**(引擎缓存里这首的聚合结果和时间材料;原始候选没存,只看结构,文字一律打码):

- 正文基准是 Apple Music 的**逐行**那一份(没有逐字,所以也没有 x-bg),65 行,其中 13 行**整行在括号里**、单独成一行,
  时间紧跟在上一行主句后面:Apple 自己没有行尾,按合成结果里的行尾算,行首等于上一行的行尾、或者晚 65–232 ms,
  有 4 行跟上一行重叠。
- QQ、酷狗、酷我(同一上游)也把和声写成单独的括号行,13 行里有 11 行跟 Apple 那几行 1:1 对上。
- 网易云把和声写在主句行内,引擎的 bgparen.go 在装候选时就把它拆成了背景人声轨;它的一行常常是 Apple 的两行,
  背景人声挂在 6 行上。
- 合成结果:背景人声取了网易云(那时按名次取第一家有背景人声的来源,Apple 没有);Apple 的 13 行括号行照样是主唱行。
  TTML 里 65 个 `<p>`,13 个整行括号的主唱行,6 个 x-bg,13 个 `<p>` 的行首早于上一行的行尾。网易云挂的 6 句背景人声
  全都跟某一行主唱(括号行,或者一行没加括号的主唱)同一句、时间又重叠 —— 同一时刻显示两遍,这就是「重复的歌词行」。

**根因**:新管线里没有任何认括号背景人声的步骤。引擎 bgparen.go 只拆**有逐字**的来源、只拆**行内**的括号,整行括号行
特意不拆(旧显示按主句挂背景人声,主句空了这一行就没了),Apple Music 也不在它的名单里;聚合拿 Apple 当正文基准,括号行
就成了主唱行;背景人声又从别家取,跟这些主唱行重复。显示乱是数据造成的(TTML 里就是这样),不是渲染端的问题。

**修法**(`lyricsagg/bgparen.go`,`aggregate.go` 第 1、10 步,`PipelineVersion` 3):

- `SplitParenBackground`:Clean 之后、对齐之前,每份候选里括号写的背景人声拆出来挂成那一行的背景人声。
  - 行内的:判据照引擎 `parenBGLine`(版本 / 段落标注、重复次数、演唱者标签、行首几个中日韩字的人名、紧贴前一个字的注释、
    署名与标题行、嵌套或不成对的括号都不拆,拿不准就整行不拆),中段落词多认了「间奏、前奏、尾奏、副歌、主歌、纯音乐」;
    有逐字的按计时单元分(一个单元跨着括号边界就不拆),背景人声带自己的逐字;没有逐字的按文字拆,用这一行的起止。
  - 单独成行、整行在括号里的:挂到上一行主句上,条件是跟主句同一时刻(±100 ms)、或者早于主句的行尾(重叠)、或者晚于
    行尾不超过 300 ms;主句没有行尾的(LRC)看主句开唱后 10 秒以内。都不满足的(独白、旁白)、开头那一行,照旧当主唱行。
  - 挂走的括号行在译文、读音里对应的那一行一起去掉;行内拆过的,译文、读音同一行里的括号段一起去掉。
  - 逐字 TTML 来源(AMLL、Apple Music 逐字)不拆:有 x-bg 的以它为准,没有的,正文里的括号是来源判成主唱的。中英文括号都认。
- 第 10 步背景人声:有结构化背景人声(逐字 TTML 的 x-bg)的来源优先,没有再按名次(这首就取 Apple 自己拆出来的);
  取到的那一行只有逐行时间时,借别家同一行(1:1)、文字一样、带逐字的背景人声的时间;没有行尾的补到下一行开头;
  跟附近一行主唱同一句、时间又重叠的不挂。(这一步后来改成了每一行单独挑、可以来自不同的来源,见 §13。)

**这首修好前后**(修好后的数字是用存下来的结果离线重建候选、重跑新管线得到的,原始候选没存、也不联网重搜,所以只看结构):

| | 修前(存着的) | 修后(重建重跑) |
|---|---|---|
| 主唱行 | 65 | 52 |
| 整行括号的主唱行 | 13 | 0 |
| 带背景人声的行 | 6(网易云) | 13(Apple 拆出来的;有 1:1 逐字的借了 QQ 的时间) |
| 行首早于上一行行尾 | 13 | 2(一处是逐字差 22 ms,一处是回声唱进下一行开头 0.3 s) |
| 背景人声跟别的主唱行同一句、时间重叠 | 6 | 0 |

**怎么生效**:装上带这次修改的引擎(管线 3,已随 c077b8d7 装上;§13 又升到 4)以后,这首(以及所有落后的聚合条目)播到时自动重新合成一次
(`needsLyricsReaggregate`,跟上一次重搜至少隔 1 小时;这首现在试过 1 次,上限 3 次);想马上看,在「歌词管理」里对这首点
「重新自动匹配」。

**测试**(全部合成数据):`lyricsagg/bgparen_test.go` —— 行内能拆 / 不能拆的 23 种写法、整行括号的判定;行内有逐字 / 没逐字;
整行括号行紧挨着、重叠、同一时刻、隔得远(独白)、开头、嵌套、LRC 10 秒窗口、译文跟着去掉;逐字 TTML 不拆;照这首结构
仿写的端到端(行数对上、没有叠行、背景人声取正文基准那一家并借 QQ 的逐字、网易云那句重复的不取);x-bg 优先;跟主唱
重复的不挂。`go test ./...`(带和不带 `-tags devtools`)全过。

**已知的限制**:LRC 里离上一行开唱超过 10 秒的整行括号行照旧当主唱行。(「一份歌词的背景人声只取一个来源」「借逐字时间要
1:1 对上」两条已经在 §13 改掉。)

## 12. 译文行数对不上、译文的逗号(2026-11-30)

> **2026-12-02 更新**:译文对行整套重写,见 `24-translation-alignment.md`。下面这两层规则(拆给两行、补空行)都保留,
> 改的是用在哪:第一层并进了按词分译文(中日文之间的空格也算切口),第二层改在来源自己的行上做、只有语气词的行不补。

**用户原话**:「有时候会出现翻译歌词和逐行歌词行数不对的情况,这时候有两个方法:如果空行(无翻译)的上一行有翻译,且有逗号,
取最后一个逗号后的内容,把逗号换成换行。如果有多个逗号和多个连续空行,以此类推。如果空行上一句无逗号,则上一句翻译直接重复到
下一句原文歌词里。」又加一条:「另外加一个规范化,把所有翻译里的逗号归一化为空格」。

**查到的根源**(还是 §11 那首,只看结构):译文取自 QQ,65 行里 51 行有译文;空着的 14 行里 12 行正好是行对齐 2:1 配对
(正文基准两行对 QQ 的一行)的第二行 —— 译文只挂到了第一行(`transferToBase`「2:1 时挂到第一行」);另外 2 行是只有 Apple 有的
整行括号行。QQ 这首的译文里没有逗号,按规则第二行会挂同一句。

**做法**(`lyricsagg/translation.go`,聚合第 11 步;引擎旧的借译文路径 `borrowtranslation.go` 用同一套函数):

- **第一层,行对齐那一步**:2:1 配对(两行原文对来源的一行)挂在第一行的译文,按逗号拆给两行(`SplitTranslation`):挑最接近两行
  原文字数比例的那个逗号切开(只有一个逗号时就是它);没有逗号两行都挂整句。第二行原文不该有译文的(见下)不拆。借译文路径里
  「这一份的几行对供体的一行」的组同样按逗号拆给这几行。
- **第二层,事后补空行**(`FillTranslationGaps`,管别的错位):只在这家的译文**行数比它自己的原文少**(译文把几句写成了一行)时做;
  该有译文的行里有译文的要占 2/3 以上(不到的是整段没译,不是行数没对上);空行要紧跟在有译文的一行后面、连续不超过 3 行。
  上一行的译文有逗号:从后往前分,最后一段给最后一个空行、倒数第二段给倒数第二个……上一行留前面剩下的;逗号不够分时,
  分不到的空行复制上一行留下的那段;没有逗号就整句复制。分出去的段去掉逗号和首尾的空白、标点。
- **该有译文的行**:有字母;不是整行括号(纯背景人声、标注);不是署名行;不是间奏、前奏这类标注。整首没有译文的不补。
- **逗号规范化**(`NormalizeTranslationCommas`):拆分、补空行之后,所有行的译文里剩下的逗号换成空格,连续空白并成一个,去掉首尾
  空白(句尾的逗号直接没了,逗号旁边本来有空格的不会留两个)。只改译文,正文和读音不动;引擎的机器翻译那条路不在这次范围。
- **逗号**:「，」「,」和全角小逗号「﹐」、竖排逗号「︐」;顿号「、」(连同「﹑」「､」)不算,拆分和规范化都不动它。

**拿不准、按理解定下的**:2:1 那一层挑切口按原文字数比例(比一律「最后一个逗号」准,只有一个逗号时两者一样);补空行的覆盖门槛
2/3、一处最多 3 行;「逗号不够分」时分不到的空行复制上一行留下的那段(也就是它上面那行的译文)。

**测试**(合成数据):`lyricsagg/translation_test.go` —— 一个逗号一个空行、两个逗号两个空行、逗号不够、没有逗号、中英文逗号、
全角小逗号、顿号不算、句尾逗号、按字数比例挑切口;补空行的不该补(覆盖不到 2/3、整首无译文、整行括号、没有字母、署名、间奏、
连空四行);逗号规范化(中英文、句尾、旁边有空格、连续逗号、不含逗号的不变);聚合端到端(2:1 按逗号拆 / 整句复制、来源译文行数
少的补空行、译文行数没少只是没配上的不补)。引擎 `borrowtranslation_test.go`:拆成两行的组按逗号拆或整句复制、供体译文行数少的
补空行加逗号规范化。`go test ./...`(带和不带 `-tags devtools`)全过。

**生效**:跟 §11 一起算在管线版本 3 里(已随 c077b8d7 装上),老条目播到时重新合成一次;借译文路径(手动搜索里
采纳候选、不是聚合结果的条目补借来的译文)下一次走到时就是新规则。

## 13. 背景人声按行从几家挑(2026-11-30)

**用户原话**:「另外,现在对于没有直接标记为背景人声但是用括号标记了的,括号里的要视为背景人声,剥离出来,将其视作有背景人声的
来源。在比较多个背景人声来源的时候,如果在不同行,可以多来源背景人声合并。」

前半句 §11 已经做了:第 1 步 `SplitParenBackground` 拆出来的背景人声挂在候选的 `Line.BG` 上,第 10 步把它跟 x-bg 一样当
「有背景人声的来源」,x-bg 照旧优先。这一节改后半句:原来一首歌的背景人声只取一个来源,现在**每一行单独挑**
(`lyricsagg/bgmerge.go`,第 10 步;`PipelineVersion` 4)。

- **每家先挂好**:每家的背景人声按它自己的时间映射搬到终态时间轴上(同原来)。这家的一行对着正文基准两行(行对齐的 2:1)时,
  按背景人声开头落在哪一行的时间里挂哪一行 —— 原来一律挂第一行,唱在第二行的背景人声会给第一行拖一串长尾巴、跟第二行假重叠;
  1:1 的照原行(结构化来源的 x-bg 写在哪一行就是哪一行,拖进下一行是真重叠);这家两行对基准一行的,两段按时间先后接起来。
- **每一行单独挑**:这一行有背景人声的来源里,x-bg 的在前,再按背景人声这一部分的名次,取第一家;不同的行可以来自不同的来源。
  只有逐行时间的借同一行别家文字一样、带逐字的那段的时间(不再要求 1:1);行尾不知道的补到下一行开头为止,不再往后补。
  跟附近一行主唱同一句、时间重叠的不挂(同 §11);新加一条:这一行主唱正文里本来就留着同一段括号(结构化来源把括号判成了主唱)的
  不挂,不然同一句显示两遍。
- **相邻两行去重**:两家把同一句挂在相邻两行(各家断行不同)、归一后相同或相似度 ≥ 0.8、时间又重叠的,只留排在前面的那家
  (x-bg 先、再名次),挂在它那一行。同一家挂在相邻两行的不去重。
- **时间关系**:背景人声唱进下一行的长度只来自来源自己的数据。App 那边一行唱完要等背景人声唱完,背景人声越过下一行行首 ≥ 100 ms
  算真重叠、两行同时选中(`LyricsSyncEngine.overlapHoldEnds`、`StageTimeline`);合成这边不人为加长,也就不会造出假重叠。
- **出处**:`backgroundVocals` 这一项 `source` 是挂了最多行的那家;几家混用时新加的可选键 `others`(`[{source, lines}]`,行数
  从多到少)记其余各家各挂了几行,`note` 照逐字那一项写 `mixed:…`(TTML 的 `lm:feature` 也带)。每一行另记 `bg_source`
  (`OutLine.BGSource`,时间材料里,可选)。契约只加可选键,老版本 App 跳过。
- **App**:`LyricsAggregationRecord.Feature.others`(`Part{source, lines}`);「聚合来源」弹窗各部分那一行下面,每家一行小字
  「另有 N 行取自 X」(按行数分单复数,15 种语言)。

**测试**(合成数据,`lyricsagg/bgmerge_test.go`):两家在不同行、合并(出处的主来源和 others);同一行两家都有(x-bg 先、再名次);
相邻两行同一句去重(文字不一样的不去);x-bg 和括号混合、逐行的背景人声只唱到下一行开头、没有行拖进下一行;两家时间映射不同;
2:1 配对按时间挂第二行;结构化来源把括号留在主唱里的不重复挂。App selftest `aggregation-ui`:`others` 的解码。

**生效**:管线 3 已经装上,这次升到 4;装上之后老条目播到时按新规则再重新合成一次(`needsLyricsReaggregate`)。

## 14. 括号还是没被拆掉的排查(2026-11-30,管线 5)

**用户反馈**:原文歌词里有括号时,括号还是没有被识别、去掉作为背景人声(当时装着管线 4,正在放的那首暂停着)。

**逐一核实**(只看结构;正在放的那首按引擎日志最后一次「正在播放」认,只记键的哈希):

1. **还没重新合成 —— 就是这首的原因。** 它的聚合结果停在管线 2(装管线 3 之前合成的),TTML 和写回的 LRC 都是 50 行,其中 11 行
   行尾 / 行中带括号、2 行整行括号;背景人声另取自 Musixmatch 的 13 行,有几行跟正文里留着的括号同一句。装上管线 4 之后它只在
   换曲那一拍播到过一次,那一拍的后台任务名额给了排在前面的封面 / 外围补全(`trackEnrichment` 一拍只起一路后台任务,重新合成
   那条排在最后),之后用户暂停、没换歌,就一直没重新合成。重搜的节流(1 小时、3 次)没挡它(这首没重搜过)。
2. **聚合出来了、舞台没换上 TTML —— 不是原因。** 写回的旧字段(LRC / YRC / 背景人声轨)跟 TTML 出自同一份合成结果(`aggBodiesFromDoc`):
   主唱行一样多、正文一样,`StageAggregatedTTML.matches` 对得上;两条路显示的是同一份,这首两条路都带括号是因为合成结果本身带着。
   桥接(`StageLegacyBridge`)自己不认括号,也不需要:括号在引擎这边拆。
3. **拆分规则排除了这类括号 —— 有几个缺口**(管线 3 合成的几首里还看得到):
   - 逐字 TTML 来源(Apple Music 逐字、AMLL)整份不拆(§11 当时的规则),它们正文里没标 x-bg 的括号留在了主唱里;
   - 整行括号行前面没有主句(歌开头的几行)时照旧当主唱行;
   - 整行括号行离上一行主句开唱超过 10 秒(LRC 看不到行尾,长句后面的回声就算不进去)时照旧当主唱行;
   - LRC 把背景人声写在主句**前面**、同一个时间戳时,先挂到了上一行。

**改了什么**(`lyricsagg/bgparen.go`、`bgmerge.go`,引擎 `enrich.go`;`PipelineVersion` 5):

- **括号一律当背景人声**:所有来源都拆,逐字 TTML 来源也一样;它们已有的 x-bg 保留、挑的时候照旧优先,拆出来的按时间接在后面。
- **整行括号行**:先看能不能挂上一行(同一时刻、重叠、紧挨着、LRC 10 秒窗口,同 §11);挂不上的,连着的几行当一组,挂到离得近的
  那一边 —— 上一行主句之后,或者下一行主句的开头,隔 10 秒以内;两边都隔得更远的(间奏里单独唱的一句)照旧当主唱行。跟后面
  那一行主句同一个时间戳的直接挂那一行。
- **开头挂上去的背景人声**:这一行从背景人声开唱算起(TTML 的 `<p>` 包住它,同 Apple 的写法;不越过上一行的开头),上一行补出来
  的行尾收回到这里。
- **「跟主唱重复的不挂」收紧**:只有几乎同时开始(行首差 1 秒以内)、时间又重叠的同一句才算重复;接在一句后面把整句再唱一遍的
  回声照挂。
- **播到时重新合成排到最前面**:`trackEnrichment` 的后台任务链里,按旧名次、旧合成规则合成的条目重新合成(`needsLyricsReaggregate`)
  挪到最前面,装上新版本后第一次播到就重新合成,不再被封面、外围补全占掉那一拍。打分版本落后的那条(`needsLyricsRescore`)
  位置不变。

**这首(以及最近几首)修好前后**(修后是用存下来的时间材料离线重建候选、重跑新管线得到的近似结构,原始候选没存、不联网重搜):

| | 主唱行 | 整行括号的主唱行 | 带括号的主唱行 | 带背景人声的行 |
|---|---|---|---|---|
| 正在放的那首(管线 2) | 50 → 48 | 2 → 0 | 11 → 0 | 13 → 17 |
| 另一首(管线 3,开头三行括号) | 7 → 4 | 3 → 0 | 0 | 1 → 1 |
| 另一首(管线 3) | 27 → 26 | 1 → 0 | 0 | 1 → 2 |
| 另一首(管线 3,间奏里单独一句) | 71 → 70 | 2 → 1(前后都隔 16 秒以上那句,按规则留着) | 0 | 0 → 2 |

**测试**(合成数据):`bgparen_test.go` 改了两条(整行括号行的去向、逐字 TTML 也拆);`bgmerge_test.go` 新加:逐字正文基准里的
括号拆成它自己的背景人声、别家同一句不再重复;开头的括号行挂到第一行、第一行从它们开唱算起,两边都远的留着;跟后面主句同一个
时间戳的挂后面那一行;接在后面的整句回声照挂、同时开始的同一句不挂。引擎 `go test ./...`(带和不带 `-tags devtools`)全过。

**怎么生效**:装上这一版(管线 5)以后:
- 换一首歌再播到它,开播那一拍就重新合成(全源搜一轮,几秒到十几秒),括号拆成背景人声;正在暂停着的这首,继续播放不算换曲,
  从头再放要播放器报成重新起播才算(单曲循环那种),最稳的是在「歌词管理」里对它点「重新自动匹配」,马上重来;
- 其余老条目各自在下一次播到时重新合成一次,不扫库。

## 15. 播放器报的是 Apple 英文译名的中文歌(2026-11-30)

**用户反馈**:本地有一首中文歌,Apple Music 报的是英文歌名,所有来源都没有返回、配不上;用户手动改了歌名才配上。要自动处理。

**排查**(只看结构,不看词):

- 条目的键三段:歌手是「汉字名 + 英文名」的双语写法,歌名是三个拉丁字母词,专辑是「同名 - Single」;播放器 Music.app,用户的
  Apple Music 账号在美区。
- 没有 Apple 目录 id,也没有 ISRC:锚点缓存里没有这一首。用户从资料库放,系统报的是资料库 persistent ID(负数),不是目录 id;
  就算放的是目录流、报的是目录 id,锚点核对要求目录里的曲名跟本地逐字相同,中国区查回来的原名也对不上,锚点立不起来。
- 首轮 18 个源只有 Genie 回了话,而且不可用。救急别名轮拿歌手的汉字那半又问了一遍,歌名还是译名。标题反查四路全空:
  - 网易云专辑曲目表、歌手泛搜都没按时长挑出来;
  - 区服遍历按专辑名在美区、台区各定位到一张同名单曲,但没核歌手,是别人的那张,曲目对不上;
  - 按歌词搜没有歌词样本。
- 用户的「改名」走的是歌词管理的「搜索候选歌词」(search-lyrics,改过的歌名只是那一次的搜索词)。选中一条后记成手动歌词
  (manual_lyrics 加 manual_pick_sha,来源 Apple Music)。条目的歌名仍是译名,引擎没学到任何对应关系。

**根因**:Apple Music 给这首中文歌登记了英文译名,美区默认语言就显示它,Music.app 原样报给系统。国内几个源只收原名,而现有几路
救法都拿本地的译名标签当输入,结构上够不到原名。本机 Apple 目录名字补扫的 283 首里,有 4 首中文歌在美区是拉丁字母名、在中国区或
台区是汉字名。这种情况不多,但 Apple 确实是这么登记的。

**改了什么**(引擎新增 `localizedtitle.go`,改 `titlereverse.go`、`enrich.go`、`querylog.go`):

- **找原名**(`lookupLocalizedOriginal`):
  1. 在 Apple Music 曲库里按本地的「歌手 歌名」搜这一条,最多搜 3 次,依次是:
     - 用户所在区的默认语言;
     - 那个区默认不是英文时,按它的英文标签再搜;
     - 双语署名时,只拿英文那半搜;
     - 只拿歌名搜。
  2. 认这一条的条件:
     - 去掉括号后歌名逐字相同;
     - 歌手对得上,双语署名只写了一半也认;
     - 时长差 4 秒以内;
     - 几条分不开、又是两份录音(ISRC 不同)时不认。
  3. 拿它的曲目 id,按演唱语种到中文区(简体 cn,繁体 tw、hk)、日区、韩区问一次,同一个 id 在那边叫原名。那个区没上架这个 id 时
     按它的 ISRC 问;Apple 都没有时按 ISRC 问 Deezer。只认去掉括号后换了文字的写法。
  4. 只用 developer token,不碰用户的 Apple Music 令牌。一首最多 7 次请求,常见的是 2 次:一次搜索、一次按 id。
- **什么时候问**:
  - **标题反查最先走这一路**。排在「歌手『歌名』」「English 中文」两种直接改写之后,要同时满足:
    - 本地歌名去掉括号后只有拉丁字母;
    - 时长不短于 75 秒;
    - 有这首是中日韩歌的迹象:标签里有中日韩文字、首轮正文以中日韩文字为主、ISRC 登记在中日韩、歌手的别名(手工表或缓存)
      有中日韩文字、别的源报了中日韩文字的歌名或歌手、这位歌手别的歌按原名配上过。只有「账号在中日韩的商店」「歌名像拼音」这类
      弱迹象时,还要首轮一个能用的候选都没有。

    查到了就只多问一轮:按原名和原名那边的署名问,挂上 ISRC,各源的身份闸、时长闸不变。网易云那两路、区服遍历、按歌词搜都不再跑。
  - **首轮之前**(`localizedOriginalPreRound`):学习表或条目上记着这首的原名,或者这位歌手别的歌按原名配上过(这时先查这一首的
    原名),就直接按原名整个重入一次(同「署名 - 曲名」拆分重入),不再拿译名白问一轮全源。救不回来照常走首轮,标题反查不再找原名。
- **学到**:按原名那一轮有被认可的候选才记。
  - 学习表 `lyrimuse-localized-titles.json`(缓存目录,派生数据):「歌手|歌名」对应原名、原名那边的署名、ISRC、来路、时刻。
    查全了、确实没有别的写法的也记,30 天内不再问。写回前先读回盘上那份按时刻合并,因为手动搜索是另一个进程,也会往里记。
  - 条目上记 `lyrics_original_title` / `lyrics_original_artist`:首次解析、升级重试、重评、resync、外围补全收词都记,已记的不抹。
  - 这个进程里的结论按「歌手|歌名|专辑」记住。
- **界面**:歌词管理详情页的事实行显示「按原名「…」匹配」(有歌词、不是手动歌词时);解析决策的查询来路「标题反查：Apple 曲库原名」。
  15 种语言。
- **手动**:各自动写入口的手动闸照旧,手动选的歌词不会被替换。手动搜索时,用户改成了带汉字的歌名就不走这一路;还是英文歌名时
  用学到的原名。
- **没改的**:目录锚点照旧逐字核对,不认译名;区服遍历按专辑名挑专辑时不核歌手(这次撞上别人同名单曲的原因)。这次靠搜索找回
  id,这两处没动。

**这首的离线推演**:用存下来的标签,假曲库按 Music.app 显示的这份名字应答,只看结构。
- 标签的形状是「CCC Aaaaaaaaa Aaaa | Aaaa aa Aaaaaa | … - Single」:本地歌名只有拉丁字母,迹象是 tags(署名带汉字那半),够格去问;
  双语署名拆得出两半。
- 一次搜索、一次中国区按 id 之后,标题反查返回原名,来路是 title-from-apple-localized,署名换成原名那边的写法。
- 同一个英文名的别人那首、差 20 秒的同一位歌手那首都不认:搜 3 次后停,不按 id 问。
- 真实曲库的应答没有联网核对。

**测试**(合成的歌手、歌名、词,Apple 和 Deezer 都是假服务器),都在 `localizedtitle_test.go`:
- 译名搜不到、按 id 在中国区找到原名:同名别人的、现场版都不认;一次搜索一次按 id;结论记住;按原名那一轮挂上 ISRC。
- 双语署名拿英文那半搜到。
- 按 id 没上架时按 ISRC 在台区找到;Apple 都没有时按 ISRC 问 Deezer;请求不超上限。
- 同名不同歌不误配;别的区也写拉丁字母时不认;这两种都记成否定结论,不再问;两份录音分不开时不认。
- 西文歌一个请求都不发;只有弱迹象、首轮又有可用候选时不问;首轮前已经试过的不再问。
- 问哪几个区。
- 学到之后:同一首在首轮之前直接按原名问,只问一次,不问 Apple,不拿译名问;同一歌手的另一首先查原名,再直接按原名问,并记进学习表;
  条目记下原名;学习表丢了、条目上还记着原名时照样直接按它问;没记过原名的歌首轮之前什么都不做,补查轮里也不再套一层。
- 学习表合并落盘;按原名那一轮没有被认可的候选时不记。
- 接线守卫。

引擎 `go test ./...`(带和不带 `-tags devtools`)全过,`go vet` 干净。Swift 没编译。

**怎么生效**:装上这一版以后:
- 这首现在是手动歌词,自动路径不会动它。想换成自动匹配,在「歌词管理」里对它点「重新自动匹配」:首轮(译名)没结果,救急时
  标题反查先找原名(两次 Apple 请求),再按原名问一轮,合成。条目记下原名,详情页显示「按原名「…」匹配」,学习表也记下。
- 以后这首重搜(升级重试、重评、重新合成)时,首轮之前直接按原名问;同一歌手别的英文译名歌,首轮之前先查原名。
- 别的歌照旧。只有走到标题反查轮(首轮可用源不够)、本地歌名只有拉丁字母、又有中日韩迹象的歌,才会多问 Apple。
