# 换问法的补查轮一律跑满、补到就当场更新

> 用户原话:「各种换搜法的搜索,默认要每一首歌都尽可能去换搜法搜,用尽可能多的候选进行聚合。换搜法搜出来新的候选后要立即
> 重新聚合并自动更新当前正在播放的歌词,中间不应该要任何手动点。包括换搜法也应该是全自动开始搜的。」
>
> 日期:2026-11-30。代码只改了引擎(`lyrimuse-engine/`),外加 App 侧一条出处译名和一个缓存文件名。还没编译 App、没跑整套测试,
> 由协调方统一跑。依据:本机日志 `~/Library/Logs/Cantilena/cantilena.log`(只读),和协调方用 `search-lyrics` 子命令按带时长的
> 参数复现的两首。本文不引任何歌词正文。

## 0. 结论

- **两首用户报的单曲卡在同一个地方:换歌那一拍 Apple Music 报的曲长是 0 秒。** 补查轮里认「同一份录音换了写法」的那几步全要
  曲长,0 秒时一个都认不出;更糟的是认不出的空结论被记进了缓存,之后带着曲长的重新匹配直接拿到这份空结论、不再问。
- **资料库里自己拼的合辑、罗马字署名的那几首,从歌手名出发的别名来源都够不着。** 手上其实有这一条录音的 ISRC(本机 Music.app
  缓存的那份 Apple Music 歌词就带着),按 ISRC 问各商店「这条录音署的是谁」就能拿到各家曲库认的名字。
- **改法(按要求的 R1–R6):**
  1. 补查轮的曲长:播放器没报时,按这一条录音取一个(本机播放器认出来的那份候选自报的,再不行问 Apple 目录),补查轮和合并
     重打分都按它;首轮照旧,不拖首轮出词(§3.1)。
  2. 不知道曲长、不知道 ISRC 时得出的空结论,不再进缓存(区服遍历的署名和曲名、Apple 目录匹配、按目录 id 取 ISRC、找原名)(§3.2)。
  3. 新的别名来源:按 ISRC 问 Apple 各商店和 Deezer 这一条录音的署名,出处 `isrc-recording`,在别名轮里排最前(§3.3)。
  4. 补查各路只要还有值得再问的源缺着就跑,只问缺着的源;别名按证据排序(§3.4)。
  5. 一路更新:每一轮补查并进新候选,就按到这一刻的全部候选重新聚合,屏上看得出差别就当场写回。首次解析、播到时重新合成、
     升级重试 / 补空、手动「重新自动匹配」都是(§3.5)。
  6. `lyricsagg.PipelineVersion` 5 → 6:存量条目在下次播到时按这一套重搜一轮,不扫库(§3.6)。
- **请求量**:增长只来自真缺着的源和几样带缓存的身份查询;最贵的几路(iTunes 按曲名搜、网易云猜曲名)都加了门槛(§4)。

## 1. 现象

| 歌(资料库标签) | 当时的情况 | 结果 |
|---|---|---|
| CoCo《希望你被这个世界爱着》,专辑「… - Single」 | 换歌那一拍播放器报 0 秒;区服遍历在台湾区找到同名单曲、署名是另一个人(賀敬軒),因为没有曲长认不出是同一份录音(日志:`has a same-title track by "賀敬軒", not taken as an alias`);别名只有一个查成了别人的 `CoCo李玟(qq-artist)` | 首次解析和两次手动重新匹配都只有 applemusic(本机缓存、按 id 命中)+ deezer(按 ISRC 补取) |
| Echo《时光洪流》,专辑「… - EP」 | 同上:0 秒、`same-title track by "程響"` 没收、别名只有 `回音哥(qq-artist)`、标题反查什么都没找到 | applemusic + deezer |
| 资料库里一张 21 首的混合合辑:Finn《一顆流星》、Zhen Tian《千秋家國夢 (feat. 小柯)》、Fei Xu 的两首 | 署名是罗马字,国内几家按中文名收录;区服遍历按专辑名在商店里找不到这张(`matched … by name only, none of its N tracks is …`);按曲名反查署名只在「一个可用候选都没有」时才问,而本机有 Apple Music 歌词,永远不算救急 | 只有 applemusic、没有词、或者只多一家 musixmatch |

协调方拿同一套 `search-lyrics`(跟自动解析共用 `scoredLyricCandidatesStreaming`)按条目里的曲长复现:CoCo 那首拿到 7 个能用的源,
Echo 那首 9 个(别名 `程響(apple-storefront)` 补出 amll / qq / kugou / kuwo / migu / netease,ISRC 再补 deezer)。同一套逻辑,
差别只在曲长和那份空缓存。日志里约 55 次「正在播放」有 16 次报的是 0 秒,这不是个别歌的问题。

## 2. 根因

1. **曲长是 0 时补查轮认不出同一份录音。** `appleStorefrontIdentitiesAndTitle` 里单曲专辑名只是曲名、署名又对不上本地的那位,只有
   `appleSameSingleByAnotherName` 按两边曲长认得出;跨文字系统的曲名在专辑曲目表里也只能靠曲长认(`appleStorefrontTrackMatches`)。
   别的几处同理:`appleTitleSearchIdentities` 没曲长时只信第一条同名的、只拿曲名搜的那批直接不收;标题反查的网易云两路和
   按原名找译名那一路,没曲长时直接不跑。
2. **0 秒得出的空结论进了缓存。** 那一轮每个商店都问成了(`complete`),署名的空结果记进了内存缓存,曲名的空结论连盘一起记。
   之后的重新匹配带着条目里的 231 秒来问,命中缓存直接返回空,日志里连那一行 storefront 都没有。
3. **别名只从歌手名出发。** MusicBrainz、QQ 歌手建议都是「这位歌手还叫什么」,本地署名是另一个人(单曲挂在 CoCo 名下)或者是
   罗马字时,查出来的是同名的另一位或者查不到。这首录音自己的元数据(ISRC → 各商店的署名)没人用。
4. **补查各路的触发口径太窄。** 首歌手变体、标题反查只在「能用的源不到 3 个」时跑;按曲名反查署名只在救急时跑。
5. **结果只在最后写一次。** 首次解析至多先上屏两次(首轮中途、首轮收齐);重评、升级重试、手动重新匹配要等整轮跑完才写回,
   补查轮动辄十几秒,正在放的这首一直挂着旧词。

## 3. 改动

### 3.1 补查轮的曲长(R1,`altrounds.go` 的 `lyricAltRoundDuration`)

- 什么时候:首轮之后、确定要跑补查轮时(救急、缺罗马音、有值得再问的源缺着,或可用源不到 3 个)。先把首轮结果上屏,再取曲长,
  不拖首轮。
- 取哪里,按这个顺序:
  1. 身份由播放器本机数据给定(`IdentityFromLocalClient`)、没被判废的那份候选自报的曲长,Apple Music 那份优先(Music.app 自己
     缓存的、或者按播放侧目录 id 取的,就是正在放的这一条录音);再看别的源的本机身份(QQ 音乐客户端正在放的那一首……)。
     比要求多了这一档,同样是「这一条录音」,不多发请求。
  2. 都没有时问 Apple 目录(`appleMusicMatchCached`,同 `searchcli.go` 那一处兜底)。首轮已有可用候选报了曲长、却没有一份跟它
     对得上(`sourceDurationFits`)时不用:多半是目录配到了另一个版本。
- 用到哪里:之后每一轮补查的检索和打分、每一次 `mergeLyricCandidateRounds` 的重打分、按 ISRC 补取。首轮那批候选不立刻按新曲长
  重打分(不然目录配错版本时会把首轮能用的候选一起判废、整轮掉进救急);它们在之后的合并里自然按新曲长重打一遍。
- 没动的:调用方(首次解析、重评、升级重试)聚合和写进条目的曲长照旧用播放器报的那个;条目的 `duration_secs` /
  `resolved_duration_secs` 不改,免得跟时长变体那一套打架。MV 交给歌词解析的时长本来就是 0(`snapshot.lyricsDurationSecs`),补查轮
  这时拿到的是录音室版的曲长 —— 那正是歌词对应的那一版,比视频长度合适,不另外挡。
- 不补的一种:手动搜索按原时长一个能用的都没有、换成不带时长再搜的那一轮(`searchcli.go`)是故意不带时长的,挂
  `withoutAltRoundDuration`,补查轮也不替它补。

### 3.2 不知道某个输入时得出的空结论不缓存(R2)

| 缓存 | 改之前 | 改之后 |
|---|---|---|
| 区服遍历的署名(`appleStorefrontArtistCache`) | 每个商店都问成了就记,空的也记在内存 | 没曲长时只记查到了的;空的不记 |
| 区服遍历的曲名(`appleStorefrontTitleCache`,落盘) | 定位到过专辑、问成了就记,空串也记 | 没曲长时一律不记(跨文字系统那一档没曲长认不出来,旧结论也不在这时转正) |
| Apple 目录匹配(`appleMusicMatchCached`) | 只有封面的、查空的(30 分钟负缓存)都记 | 单曲专辑名只是曲名、没曲长、没配上曲目页时不进缓存;负缓存只记在「不知道曲长」那一格(不知道曲长的调用 30 分钟内不重搜,带着曲长的照问) |
| 按目录 id 取演唱语言和 ISRC(`appleRecordingLocale`) | 问成了就记 | 没曲长时不记(ISRC 要两边曲长对上才认) |
| 找原名(`lookupLocalizedOriginal`,学习表落盘 30 天) | 每个请求都答了、没有别的写法就进学习表 | 曲库里没认出这一条、也没有 ISRC 时只记在进程里;带着 ISRC 再问时重查一次。否定结论落盘时带上当时的 ISRC,没带 ISRC 的老否定结论遇到带 ISRC 的调用也重查一次 |

查过、没动的:标题反查的网易云几路没曲长直接不跑、本来没有缓存;`appleTitleSearchIdentities` 的键里带整秒曲长,0 秒那一份不挡带
曲长的调用;MusicBrainz、QQ 歌手建议、学到的署名只按歌手名查;按 ISRC 查 Apple 曲库(`appleMusicRecordingByISRC`)没曲长时取第一条,
不会因为缺曲长得出空结论。

### 3.3 按 ISRC 认出这一条录音在各曲库的署名(R3,`isrcidentity.go`)

- ISRC:`trustedRecordingISRC`(播放器给的 → 已被认可的 Apple Music 候选 → Deezer 候选 → 缓存里核对过的)。
- 问哪几个 Apple 商店(`isrcIdentityStorefronts`,最多 4 个):ISRC 的登记国;样本(署名、曲名、专辑名、首轮正文)的文字系统
  按 `appleStorefrontsFor` 加的(假名 jp、谚文 kr……);以汉字为主时三个中文区(`chineseOriginStorefronts` 的顺序);本地署名带
  非拉丁文字时最后问 us(拿国际通行的写法)。全是拉丁字母、ISRC 又不登记在中日韩泰俄时不问。
- Apple 那几个一个跟本地写法不同的署名都没给时,才按 ISRC 问 Deezer(只在 Deezer 歌词源开着时,时长闸同按 ISRC 直取那一支)。
- 跟本地写法不同的署名(`normLoose`,繁简算一个)当别名,出处 `isrc-recording`,在别名轮里排最前;ISRC 是录音级的身份,不核曲名、
  时长。App 的「解析决策」面板加了这个出处的译名(「ISRC 录音署名」,15 种语言)。
- 缓存:每个 ISRC 在每个商店至多问一次(`appleMusicRecordingByISRC` 进程内记着,含查空);Deezer 一次(没拿到署名的 6 小时内
  不再问);查到的署名落盘 `lyrimuse-isrc-artist-cache.json`(缓存目录,已登记进 App 的缓存名单,清缓存时一起清),下次启动同一条
  录音不再问。手动搜索那个子进程也读、也写(写之前并进盘上那份)。
- 别名轮开查时还不知道 ISRC、跑完别名轮才知道的(Apple Music / Deezer 是别名轮里才配上的),还缺着的源再拿 ISRC 署名问一遍,
  别名轮试过的名字不再问(`isrcIdentityLateRounds`)。

### 3.4 补查各路一律跑满、只问缺着的源(R4)

「缺着」= `lyricSourcesWorthAliasRetry`:启用、没给出可用候选,剔掉换问法也救不回来的(连不上的、地区限制、凭据问题、被总截止
掐掉过、被熔断 / 暂停跳过的、只在首轮问的 lrcmux)。熔断、总截止、限流、备用主机的规矩都没动。

| 一轮 | 改之前 | 改之后 |
|---|---|---|
| 别名轮 | 救急 / 缺罗马音 / 有源缺着 | 不变;身份按证据排序:ISRC 署名 → Apple 目录锚点 → 区服遍历 → 按曲名反查 → 其余(手工 / 学到 / MusicBrainz / QQ …)。只为补缺着的源跑时仍最多试 `lyricAliasMissingMaxTries`(6)位,强证据排在前面 |
| 按曲名反查署名(`appleTitleSearchIdentities`) | 只在救急时问 | 救急时问;有源缺着、本地署名的文字又跟这首歌看着的文字对不上时也问(`titleSearchIdentitiesWorth`:它只收换了文字系统的署名,别的情况问了也白问,iTunes Search 又是限流最狠的端点) |
| 按 ISRC 的署名 | 没有 | 见 §3.3 |
| 首歌手变体 | 可用源 < 3 时全源问 | 可用源 < 3 或者有源缺着就跑;有可用候选时只问缺着的源;只为补缺着的源时首歌手的别名最多试 6 位 |
| 标题反查 | 可用源 < 3 时跑,改写后的那一轮全源问 | 可用源 < 3 或者有源缺着就跑;改写后的那一轮有可用候选时只问缺着的源;网易云已经按本地曲名答上了(不是救急)时,拿网易云猜曲名的三路(专辑曲目表、歌手泛搜、按歌词搜)不跑,原名、原产地那几路照问 |
| 原产地曲名 | 只在标题反查没跑时跑 | 标题反查没按原产地曲名问过(没跑、改写成了别的、按原名 / 引号 / 双语先返回了)就跑;它自己只问缺着的源 |
| 曲名变体、按 ISRC 补取 | 有源缺着 | 不变(本来就是这个口径) |

### 3.5 一路更新(R5)

**发布点。** `scoredLyricCandidatesStreaming` 里每一轮补查并进新候选之后都调 `notifyProvisionalLyrics`(别名轮每采用一位、首歌手
变体、标题反查、原产地曲名、曲名变体、按 ISRC 的署名);首轮收齐、各轮入口那几处照旧。按 ISRC 补取是最后一轮,紧接着就是收尾
那次写回,不另调。

**钩子(`provisionallyrics.go`)。** 原来同一个 ctx 至多回调一两次,现在:每个发布点先比这批候选的指纹(`provisionalResultsSig`,
没变就不重新聚合),再按 `autoLyricsFor` 重新聚合,聚合出来的跟上一次交出去的那一份上屏后看得出差别(`shownAggregate`:正文和
逐行时间、逐字 / 逐音节、译文、读音、背景人声都按 `shownLyricsForm` 规整;TTML 去掉 `lm:provenance` 那一段 —— 里面是生成时刻
和各候选结局,屏上看不到)才回调。救急时并发的别名支线只在还什么都没交出去时先上屏(`notifyProvisionalLyricsFirst`),之后由
主循环按顺序取用时接着更新,没被取用的支线不会把屏上换来换去。

**首次解析。** 回调还是原来那个(按这批候选拼一份条目、`commitEnrichEntrySince` 提交,带改动序号)。交出去过一次之后只有这首
此刻还在播(`earlyLyricsTargetPlaying`)才接着更新:预取的歌没人看,跟原来一样只先交一次,收尾整条覆盖。收尾时那次「先交歌词、
再补外围字段」如果一路更新已经交过同一份(连 TTML),不再重复提交。日志:第一次 `committed early`,之后每次一行
`updated … as the alternate rounds found more (source=…, was …, update N)`。

**重评、播到时重新合成、升级重试 / 补空、手动重新匹配(`livelyrics.go`)。** 这几条路挂的回调自己判换不换,用的是收尾那一次
同一套规则:
- 手改锁、改动序号(期间「歌词管理」改过这首就作废)、校准过时间轴,跟收尾一样先挡;
- 升级重试 / 补空按 `autoLyricsUpgradeAppliesFor`(能判、看得出差别、用户自己给的那份不动);
- 重评按 `autoLyricsDecidable`(对着开跑那一刻的条目)或「当前这份跟这一轮哪份都对不上」,再按 `autoLyricsKeeps`;
- 另加两道,只管中途:现在这份依赖的来源(`dependsOn`)这一轮还没给出能用的候选时不换(`liveCoversCurrent`,免得别名轮才找得到
  的那家还没回来、屏上先少一块),现在有的逐字、背景人声、换正文时的译文这一份没有时不换(`liveSwapLosesShown`)。这两种都留给
  收尾按规则定;
- 只在这首此刻正在放时中途写(没在放的歌只有收尾那一次)。

判得过就当场写回歌词那几块、出处和聚合结果,落单条快照、导出、`nudgeEnrichPush`。慢的(读音生成要起子进程、换正文前先翻好
译文要联网)、记账(各源到场名单、计数、打分版本)、共享组跟随、跨专辑对齐、结论,都留给收尾。收尾那一次照旧整套跑,只是
「动手之前」取第一次中途写回之前那一刻:结论按它报 changed / unchanged;中途换过词时收尾照样当换了词(机翻、导出、共享组跟上);
手动重新匹配整轮只留一份撤销记录,第一次中途写回时记下重新匹配之前的条目,收尾接着用这一份,撤销回到重新匹配之前。

**手动搜索弹窗(`search-lyrics`)** 不挂钩子,流式进度照旧;新加的几轮都包了 `mergedRoundUpdate`,弹窗按「进度回跳 = 新一轮」数
轮次照常(R7)。

### 3.6 管线版本 6(R6)

`lyricsagg.PipelineVersion` 5 → 6。合成规则没变,变的是喂给它的候选。`needsLyricsReaggregate` 看到条目上记的管线落后,在这首被
播到时走一次 `rescoreLyrics`(不扫库),于是存量条目也按上面这一整套补查轮、一路更新重搜一轮。测试里没有钉死 5 的地方
(都按常量比);新加了一条「管线 5 的条目要重新合成」。

## 4. 请求量与提交频率

- **补查各路只问缺着的源**。别名轮原来就按「有源缺着」跑,新增的请求主要是:按 ISRC 的署名(每个 ISRC 每个商店一次,查到的落盘)、
  有源缺着时的首歌手变体(只有合唱署名才有,只问缺着的源)、有源缺着时的标题反查(网易云已经答上了就不猜曲名;原产地、区服遍历
  都有缓存)、按曲名反查署名(只在署名文字跟歌对不上时,结论记在内存)。曲长取回来走 Apple 目录那一步跟收尾补封面是同一份缓存。
- **风险**:几乎每首歌都有几家曲库没有这首(缺着),所以「有源缺着就跑」实际上是每首都跑。请求的增长集中在缺着的那几家
  (每位别名一轮、每轮只问它们)。首次解析、存量条目第一次播到(管线 6)时会集中出现一次;后者每首只一轮。
- **提交频率**:只在屏上看得出差别时写;首次解析只对正在放的这首接着写;一首歌一般一到四次。每次写:单条快照、待写记录、导出
  歌词文件、通知重推,整份主缓存照旧攒着写。

## 5. 测试

`lyrimuse-engine/exhaustivesearch_test.go`,钩子那几条在 `provisionallyrics_test.go`(全是编的歌名、署名、正文,不联网):

| 测试 | 钉什么 |
|---|---|
| `TestLyricAltRoundDuration` | 曲长的取法:播放器报了就用;本机身份那份(Apple Music 优先);退到 Apple 目录;目录跟候选对不上不用 |
| `TestStorefrontIdentitiesWithoutDurationLeaveNoNegative` | 协调方建议的形状:单曲专辑名只是曲名、署名换了写法,0 秒那次不留空结论,带曲长那次认得出 |
| `TestAppleMatchWithoutDurationLeavesNoMiss` | Apple 目录匹配同理,不留负缓存 |
| `TestLocalizedNegativeWithoutISRCIsNotFinal` | 找原名:没 ISRC 的否定结论不进学习表,带 ISRC 重查一次 |
| `TestISRCIdentityStorefronts` / `TestISRCRecordingIdentities` / `TestISRCIdentityLateRounds` | 按 ISRC 问哪几个商店;繁简去重;Apple 给出别的写法就不问 Deezer;再问不发请求;落盘、读回;Deezer 时长闸;别名轮之后才有 ISRC 的那一遍 |
| `TestLyricAltRoundCtx` / `TestTitleSearchIdentitiesWorth` / `TestTitleReverseSkipsNeteaseGuessesWhenNeteaseAnswered` | 只问缺着的源;按曲名反查署名的门槛;网易云答上了不猜曲名 |
| `TestExhaustiveAlternateRoundsAreWired` | 接线守卫:曲长、身份顺序、各路触发口径、各轮发布点、两处加载缓存 |
| `TestNotifyProvisionalLyrics` / `TestLiveLyricsCommitHookRetriesDeclined` / `TestShownAggregateComparesTTMLWithoutProvenance` / `TestEarlyCommitLogOneLinePerUpdate` | 钩子:看得出差别才交、支线只先上屏、预取的歌只交第一份、没收的那一份之后再问、TTML 比较 |
| `TestLiveSwapLosesShown` / `TestLiveCoversCurrent` | 中途不让屏上先少东西 |
| `TestManualRematchUpdatesPlayingTrackMidRun` | 手动重新匹配:中途就换上、收尾报 changed、只留一份撤销、撤销回到之前 |
| `TestLiveUpdateOnlyForPlayingAndUnedited` / `TestLiveUpdateFillsEmptyPlayingEntry` | 没在放的不中途写;中途被改过的不写、收尾报 edited;补空中途先有词 |
| `TestPipelineVersionBumpReaggregatesOldEntries` | 管线 5 的条目播到时重新合成 |

改了口径的老测试:`TestNotifyProvisionalLyrics`(至多一次 → 看得出差别就交)、`TestProvisionalLyricsIsWired` /
`TestRescueFanoutIsWired` / `TestOriginTitleRoundIsWired`(接线位置)、`TestEarlyCommitLogOneLinePerUpdate`(原 `…OneInfoLinePerSource`)、
`TestLocalizedOriginalNoMismatch`(没 ISRC 的否定结论不再进学习表)。

## 6. 没做的、已知边界

- 首次解析、重评的**收尾聚合**仍按播放器报的曲长(0 秒时按未知聚合);补查轮取回来的曲长只用在补查轮和合并重打分上。
- 中途写回不比 TTML 那一段(重评、升级重试的规则本来就只看正文那几块;只改了 TTML 的留给收尾)。首次解析的一路更新比 TTML。
- 中途写回之后这一轮被取消(手动停止、进程退出):中途那一份留着,记账没推进;手动重新匹配报 cancelled,撤销记录照留。
- 按 ISRC 的署名只在样本里看得出该问哪个商店时问:三项标签全是拉丁字母、ISRC 又登记在美国等地、首轮一行正文都没有的歌不问。
