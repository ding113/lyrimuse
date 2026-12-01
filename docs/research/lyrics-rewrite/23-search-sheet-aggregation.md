# 搜索面板搜完自动聚合

> **日期**:2026-11-30　**状态**:引擎、App、文案、文档都写完了;引擎这边的新测试跑过(§6),**Swift 这边没编译、没跑 selftest**
> (由协调方统一跑)。没装机,没看真机界面。
>
> 用户原话:「请你把自动聚合接入到搜索面板的管线，在多轮搜索后所有候选拿去自动聚合。」「换搜法搜出来新的候选后要立即重新聚合并
> 自动更新当前正在播放的歌词，中间不应该要任何手动点。」
>
> 依据:`06-engine-integration.md`(引擎改用聚合、`lyrics_aggregation` 契约)、`07-ui-changes.md`(来源选择退役)、
> `lyrimuse-engine/lyricsrematch.go`(「重新自动匹配」的通道)、`searchcli.go`(搜索面板的多轮搜索)、`enrichundo.go`(撤销)。
> 本文不含任何歌词正文。

## 0. 结论

- 以前「搜索候选歌词」面板(「搜索歌词…」窗口)只把候选列出来,要用户自己点「采用此候选」;采用 = 把**一个**来源的那份原样存成
  手动选定,条目上的聚合出处随之清掉。现在面板那一轮多轮搜索**正常搜完、有能用的候选**时,自动把这一轮的**全部候选**交给常驻引擎,
  引擎按「重新自动匹配」的规矩聚合、写回,**不再联网搜一遍**;正在放的就是这首时,屏上的歌词当场换。不用点任何按钮。
- 交接用一份「种子」文件:`search-lyrics` 子进程收尾时把最后那份候选写进引擎请求目录下的种子目录(`-candidates-out`),App 带着它
  发一次「重新自动匹配」请求(多一个 `seed` 键)。引擎在 `scoredLyricCandidatesStreaming` 最前面认出种子,原样当这一轮的搜索结果,
  后面的选词、聚合、写回、撤销记录、结论、共享组跟随全是「重新自动匹配」那一套,一行都没另写。
- 跟「重新自动匹配」只差一处:**正文是用户自己给的不动** —— 手改过的(结论 `kept_edited`,面板上说「这首的歌词手动改过，没有
  自动聚合」),用的是采用进来的导入文件(`kept_imported`,「这首用的是导入的歌词，没有自动聚合」)。原样采纳的候选(锁没锁都算)
  照换、两个标记照清 —— 下面那个案例就是这一种。
- 「采用此候选」照旧,是只要其中一个来源时的那条路;这一轮搜索期间用户在面板里自己动过这首(采用、标纯音乐、撤销、点了「重新自动
  匹配」),这一轮就不自动聚合,以用户为准。聚合换了词时结论旁有「撤销」。

## 1. 案例(不含歌词)

「CoCo - 希望你被这个世界爱着」:面板搜出 7 个能用的来源(Apple Music、网易云、QQ 音乐、酷我、咪咕、酷狗、Deezer),用户点了
网易云那条「采用此候选」,条目就成了只有网易云一家:`manual_lyrics` 为真(开着「锁定手选歌词」)、`manual_pick_sha` 对得上网易云
那份正文、没有 `lyrics_aggregation`。另外 6 家搜到的东西(逐字、译文、读音……)全没用上。

改完之后:搜完那一刻 7 家的候选一起交给引擎,聚合出来的那份写回这首,`lyrics_aggregation` 记 7 家的出处;锁定和选定标记照
「重新自动匹配」那样清掉(这一份已经是算法选的了)。用户还想要网易云那一份,照旧点「采用此候选」;想退回去,点结论旁的「撤销」。

## 2. 流程

1. **开搜**(`LyricsSearchSheet.load`):每一轮搜索都 `writesSeed: true`;`LyricsSearchService` 给这一轮起一个新的种子路径
   `<数据目录>/lyrimuse-enrich-requests/search-seeds/<UUID>.json`(`newSeedURL`),起子进程时带 `-candidates-out <路径>`。
   开搜时先叫停上一轮还没回来的自动聚合,并记下「用户在面板里动过这首几次」(`userEditCount`)。
2. **子进程**(`searchcli.go`):多轮搜索一点没变。收尾时、在打印最后那一行之前,把最后这一行的候选原子写成种子
   (`writeLyricsSeedFile`;写不成只记日志,最后那一行照常打印)。
3. **收尾**(`LyricsSearchService` 的 terminationHandler):退出码 0、没被停、没超时、收到了最后那一行、种子文件在,才把种子交给调用方
   (`SearchCompletion.seed`);别的情况就地删掉。
4. **要不要交**(`LyricsSearchAggregation.decision`,LyrimuseCore 纯函数):这一轮还是最新的一轮;用户这一轮搜索期间没在面板里动过这首、
   这一刻也没在动;能用的来源(分数不为负、没被排除、有正文,按来源去重)至少一个。不交的种子删掉。
5. **交给宿主**(`onAutoAggregate(seed, sources)`,宿主必须传):宿主(`LyricsQuickSearchWindow`)转给
   `LyricsRematchRunner.aggregate` —— 跟「重新自动匹配」按钮同一个 runner。别处有一轮「重新自动匹配」在跑(歌词管理、别的窗口)时先
   等它跑完(最多 90 秒,`aggregationWaitLimit`,等不到按 busy 说),再写请求 `{"id","key","seed"}`。等待和请求期间面板跟按钮那一轮
   一样置灰(复用 `autoMatching`),标题行下面说「正在自动聚合…」。
6. **引擎**(`lyricsrematch.go` → `lyricsseedagg.go`):请求照旧走 `runLyricsRematch`(一次一轮、新请求顶掉在跑的、补空扫描在跑就
   busy),带种子的交给 `runSeededLyricsRematch`:
   - 清一遍放久了的种子;取种子(`takeLyricsSeed`:校验、读完就删,§3 D4);
   - 正文是用户自己给的(`seededAggregationKeeps`)→ 结论 `kept_edited` / `kept_imported`,什么都不写;
   - 否则 `runLyricsRematchOne`(ctx 上挂着种子):有词的走 `rescoreLyricsWith`,没词的走 `retryLyricsUpgradeWith`,都带手动口径;
     `scoredLyricCandidatesStreaming` 第一句认出种子,原样交回、把答过话的联网源记成连上了;之后照常聚合、判换不换、留撤销记录、
     写决策日志(路径仍记 `manual-rematch`)、共享组跟随、当场落盘;
   - 这首正在别处搜索(首次解析、后台升级重试,`enrichInflight`;首次解析还没建出条目时也算)时隔半秒再试,最多等 60 秒
     (`lyricsSeedBusyWait`)才照那一次的结论报;
   - 收尾再核一次:写回之前那一刻条目是用户自己给的(核对之后恰好落下一笔手改),当场按撤销记录放回去,结论改成 `kept_edited`
     (`undoSeededOverUserLyrics`)。
7. **结论**:状态文件照旧;runner 把结论翻成一句(`LyricsRematch.aggregationLine`):换了词一律说「已按搜到的 N 个来源自动聚合」,
   别的跟「重新自动匹配」同一句。宿主照按钮那一路收尾:换了词让播放侧立刻重载(`refreshLyricsForCurrentTrack`),通知歌词管理重读、
   挂结论(`lyricsSearchRematched`);面板挂结论,引擎给了 `undo_id` 时旁边出「撤销」(停 `LyricsEditUndo.offerSeconds`)。

## 3. 决策

**D1 交种子,不让常驻引擎再搜一遍。** 用户要的是「搜到的全部候选」:面板那一轮可能改过查询词、跑过别名 / 标题反查 / 换时长那几轮,
常驻引擎自己再搜不一定搜得到同一批,还要再等十几秒、再打一轮各源的额度。种子就是面板最后那一行的候选,看到什么就聚合什么。

**D2 只在 `scoredLyricCandidatesStreaming` 开头加一句。** `if seeds, ok := seededLyricCandidates(ctx); ok { return neteaseInfo{}, seeds }`
是整条路唯一一处改动搜索的地方;之后的门槛、聚合、换不换、写哪些字段、撤销、落盘、通知都原样复用。种子那一轮没有逐源回话,所以
`seededLyricCandidates` 顺带把种子里答过话的联网源记进这一轮的 round(真去搜时由 `doHTTPTracked` 记):写回那一层靠它判「这一轮连没连上
歌词源」(计数、断网结论)。补查轮中途写回(同一时间别的改动加的 live 那一路)挂在搜索里面,种子那一轮直接返回,碰不到它。

**D3 种子里放什么。** 最后那一行的候选,外加 `filterEnabledLyricSources` 本来会滤掉的两种搭车标记:纯音乐(没选出词时判纯音乐要它)、
「曲库里有、平台没词」(判当前来源这一轮答没答话要它)。关掉的源照样滤掉。候选结构体里不导出的 `unmasked`(星号补字之前的原文)
不进 JSON,种子那一轮补字那一步(`gainUnmaskedWords`)不起作用,影响很小。中途显示过、最后被判废的那几条(searchcli.go 的
`shownRejected`)也在里面:分数是 -1,聚合不收,只算「答过话」。

**D4 种子放哪、怎么校验。** 放在引擎请求目录(App 写改动请求的 `lyrimuse-enrich-requests/`)下面一层 `search-seeds/`:请求目录本层的
`.json` 会被当成改动请求认领。引擎只认:
- 绝对路径、`filepath.Clean` 过,名字是 `[A-Za-z0-9][A-Za-z0-9_-]{0,127}.json`;
- 上一层就是种子目录(字面不同时按 inode 比,数据目录前面那段可以经软链接),种子目录本身不是软链接;
- 文件 `Lstat` 是普通文件(不是软链接),打开之后核对打开的就是那个文件,不超过 16 MiB;
- JSON 版本 1、不超过 256 条、每条的源名都是引擎认得的(有一条认不出整份不用)、滤掉关掉的源之后至少剩一条。

路径合规的种子取过就删(读不成也删);路径不合规的一概不碰(那可能根本不是种子)。没人来取的(搜完没聚合、App 退了、写到一半被停)
由引擎启动时和每一轮带种子的请求清掉放了 10 分钟以上的;App 这边凡是不交出去的(被停、超时、不聚合、换代)当场删。子进程写种子之前
也过同一道路径检查,种子目录没有就建(0700),文件 0600。

**D5 跟「重新自动匹配」只差「用户自己给的不动」。** 按钮是用户点的,手改的也照换(`opts.manual`);这里只是一轮搜索搜完了,不能拿
聚合结果顶掉删了就找不回来的东西:
- 手改过的正文(`lyricsHandEdited`:锁着、而 `manual_pick_sha` 为空或对不上正文)→ `kept_edited`;
- 用的是采用进来的导入文件(来源 `import`、正文还是用户给的那份)→ `kept_imported`。这一条是协调方给的规则之外加的:面板上导入那一条
  写着「采用后不会被自动匹配替换」,导入的文件也是用户自己给的东西;
- 原样采纳的候选(`manual_pick_sha` 对得上正文;锁着的 `pickedLocked`、没锁的 `picked` 都算)照「重新自动匹配」换掉,`manual_lyrics`
  和 `lyrics_source_choice` 清掉 —— 案例那一种。这跟按钮一样越过「锁定手选歌词」:搜索是用户自己发起的,搜完的聚合当作用户这一下。
  设置页那一行的副标题没改,功能清单「随时更换、修改歌词」那一条加了一句搜完自动聚合、可撤销、也可以只采用一份;
- 别的(纯音乐标记、校准过的时间轴、共享组跟随、撤销)全照「重新自动匹配」:换了词就撤掉纯音乐标记,校准过的照换。

**D6 核对和写回之间的那一下。** 「是不是用户自己给的」在跑之前核对;核对之后、那一轮记下改动序号之前恰好落下一笔手改的话,手动口径
会照换。收尾时看撤销记录里这一首写回之前的样子,是用户自己给的就当场 `undo_edit` 放回去、结论改成没动。之后再落下的手改由那一轮
自己的改动序号核对挡住(结论 `edited`)。

**D7 忙。** 补空扫描 / 全量扫库在跑:当场 busy(跟按钮一样,它们一跑就是几分钟到几小时)。这首正在别处搜索:按钮当场 busy,自动聚合
等它最多 60 秒 —— 面板搜完就该聚合,不该让人为这个再搜一遍;60 秒低于 App 那边「多久没动静就当这一轮没了」的 90 秒。首次解析还在飞、
条目还没建出来时 `runLyricsRematchOne` 报的是 missing,同样按「正在别处搜索」等;没人在搜的 missing 当场报。App 里别处有一轮
「重新自动匹配」在跑:先等它跑完(引擎一次只跑一轮,新请求会顶掉在跑的),最多 90 秒。

**D8 什么时候交。** 只在这一轮正常搜完时:子进程退出码 0、没被停、没超时(超时停掉的那一轮没有种子)、收到了最后那一行、种子写成了;
面板上这一轮还是最新的一轮;能用的来源至少一个。查询词改过也交(要的就是搜到的全部候选;交出去的 key 仍是面板为之打开的那一首)。
用户这一轮搜索期间在面板里点过「采用此候选」、标 / 撤纯音乐、「撤销」、「重新自动匹配」,或者搜完那一刻这些还在飞,这一轮不交:
用户这一下是明确的意思,自动的不能盖过它。下一次搜完照常聚合(会换掉之前采纳的那一份,能撤销)。

**D9 不要了。** 换歌、又搜一轮、关窗:面板取消在飞的那一轮(`cancelAutoAggregation`),runner 被取消时叫停引擎那一轮
(`LyricsRematch.cancel`)、删掉引擎还没取走的种子,结论不挂。引擎那一轮不联网,通常一眨眼就写完了,取消多半只是不挂结论。

**D10 说法。** 换了词(补上、换源、同源换版本都算):「已按搜到的 N 个来源自动聚合」(N 是交出去的能用的来源数,按单复数译);
手改的、导入的各一句;进度「正在自动聚合…」(不联网,没有几个源回了话可报);种子取不出来按「本轮未得到结果，请重试」;别的结论
(没换、当前来源这一轮没应答、没有能用的候选、纯音乐、busy、被改过……)跟「重新自动匹配」同一句。结论码新加 `kept_edited`、
`kept_imported`、`seed_invalid`,App 侧 `LyricsRematch.Outcome` / `Line` 跟着加,selftest 从 lyricsrematch.go 读出的结论码数 12 → 15。

## 4. 改了哪些地方

| 位置 | 改了什么 |
|---|---|
| `lyrimuse-engine/lyricsseedagg.go`(新) | 种子目录、路径校验、读写、清扫;ctx 上的种子;`runSeededLyricsRematch`(取种子、用户自己给的不动、忙时等、收尾核对) |
| `lyrimuse-engine/lyricsrematch.go` | 请求多一个 `seed`;三个结论码;带种子的请求走 `lyricsRematchSeededRun`,没开跑就收场时删种子;启动时清种子 |
| `lyrimuse-engine/enrich.go` | `scoredLyricCandidatesStreaming` 第一句认种子 |
| `lyrimuse-engine/searchcli.go` | `-candidates-out`:收尾写种子 |
| `LyrimuseCore/Local/LyricsRematch.swift` | 请求带 `seed`;新结论码和 `Line`;`aggregationLine` |
| `LyrimuseCore/Local/LyricsSearchAggregation.swift`(新) | 搜完要不要交、能用的来源数(纯函数) |
| `LyricsManager/LyricsSearchService.swift` | `writesSeed`、`-candidates-out`、`SearchCompletion.seed`、不交出去的种子删掉 |
| `LyricsManager/LyricsRematchRunner.swift` | `aggregate`(等别的一轮、带种子请求、取消时叫停引擎那一轮);三句新结论 |
| `LyricsManager/LyricsSearchSheet.swift` | 必传的 `onAutoAggregate`;搜完判、交、挂结论和「撤销」;换歌 / 重搜 / 关窗取消 |
| `LyricsManager/LyricsQuickSearchWindow.swift` | 宿主接 `onAutoAggregate`,收尾同「重新自动匹配」按钮 |
| 文案、功能清单 | 四条新文案(15 种语言,`generate-strings.py --add`);`shared/feature-list.json` 的 `fix-lyrics` 加一句,重新生成 `docs/feature-list*.md` |

## 5. 交接口径(给同时在改搜索那一路的人)

- 带种子的那一轮靠 `scoredLyricCandidatesStreaming` 第一句挡住一切联网。重评 / 补空那两条路以后要是在这个函数**外面**另起搜索
  (直接调 `fetchScoredLyricCandidatesStreaming` 或别的取词函数),得先看一眼 `seededLyricCandidates(ctx)`,不然种子那一轮会联网。
- `lyricsRescoreOpts.beginUndoLocked` / `finishUndoLocked`、`runLyricsRematchOne` 的形状不归这里管;这里只读撤销记录里这一首写回之前
  的样子(`enrichUndos[id].slots[key].before`)。补查轮中途写回那一路让一轮只留一份撤销记录,种子那一轮没有中途写回,口径不变。

## 6. 测试

引擎(`lyricsseedagg_test.go`,歌词全是编的占位句;只开假 Deezer,传输拨号即失败):

- `TestParseLyricsRematchRequestSeed`:请求带 / 不带 `seed`。
- `TestLyricsSeedPathCheck`:相对路径、没 Clean、目录外、请求目录本层、子目录、名字不合规、超长名都不认;经软链接到种子目录的认;
  种子目录被换成软链接时什么都不认、也不清扫那边的文件。
- `TestTakeLyricsSeedValidates`:超 16 MiB、软链接、认不出的源名、版本不对、解不开、空、超过 256 条都不用,读不成也删;软链接只删链接;
  目录外的文件不读不删。
- `TestWriteLyricsSeedFileKeepsMarkers`:建目录(0700)、文件 0600、标记留着、关掉的源滤掉、目录外不写。
- `TestSweepStaleLyricsSeeds`:放久了的和临时文件删掉,新的、子目录留着。
- `TestLyricsSeedDirMatchesSwift`:种子目录名、`-candidates-out` 两边对得上。
- `TestSeededCandidatesSkipTheSearch`:挂着种子时一个源都不问,原样交回、联网源记成连上了、交出去的是副本;认种子那一句排在最前面。
- `TestSeededRematchAggregatesWithoutSearching`:整条路(请求 → 状态文件)不联网、按种子聚合写回、`changed` 带 `undo_id`、种子删掉;
  撤销后条目和整棵数据目录跟之前逐字节一致。
- `TestSeededRematchReplacesAdoptedPick`:锁着的、没锁的原样采纳都换成聚合结果、标记清掉。
- `TestSeededRematchKeepsUserLyrics`:手改的(没指纹、指纹对不上)→ `kept_edited`,导入的(锁没锁)→ `kept_imported`,条目一个字节不变、
  种子删掉、没有 `undo_id`;同一首点「重新自动匹配」照旧换。
- `TestSeededRematchPutsBackHandEditLandingMidway`:手改恰好落在核对之后时当场放回、结论改成 `kept_edited`。
- `TestSeededRematchBusy`:一直在别处搜索 → busy、不写、种子删掉;等的这段时间那边搜完 → 接着聚合;首次解析还没建出条目 → 等它建出来
  再聚合,真没有这一首 → 当场 missing;补空扫描在跑 → busy、种子删掉。
- `TestSeededRematchInvalidSeed`:种子读不成、在目录外 → `seed_invalid`、不写;请求带不带种子分别走两条路。

结果:`GOTOOLCHAIN=go1.24.4 go test -run '<上面这些>|TestLyricsRematch|TestRunLyricsRematch|TestManualRematch|TestUndoManualRematch' .`
带不带 `-tags devtools` 都过,`-race` 也过;`go vet ./...` 干净。引擎全量测试留给协调方统一跑。

App selftest(没跑):`LyricsManagerTests` 的「重新自动匹配」组加了带种子的请求体、三个新结论码到那一句、`aggregationLine`、
`LyricsSearchAggregation` 的几种情况,结论码数 12 → 15;`SourceContractTests` 的「采纳候选入口」守卫加了 `onAutoAggregate:`、
`LyricsRematchRunner.aggregate(key:` 两个记号,外加一条接线守卫(要种子、按纯逻辑判、在飞时置灰、换歌 / 重搜 / 关窗叫停、runner 取消时
叫停引擎那一轮)。

## 7. 风险与没做的

- **没编译 Swift**:`LyricsRematchRunner.aggregate` 里的 `withTaskCancellationHandler`、面板里新加的 `Task`、`LyricsSearchService` 收尾
  那段最可能出编译问题。
- **跳过的源没带过来**:面板那一轮哪些源在冷却里被跳过,种子里没有。重评那条路据此判「这一轮完整」、追平打分版本;缺席的源靠
  `lyrics_sources_responded` 那条升级重试照样会补。
- **锁定手选歌词**:搜完的聚合会换掉锁着的原样采纳(D5)。设置页副标题「手动选定的歌词不会被自动匹配替换」没改,说的是后台的自动匹配;
  要不要再说清楚,看用户。
- **只要看看候选也会换词**:打开「搜索歌词…」只为看看,搜完照样聚合(能撤销,撤销只停一小会儿)。这是用户要的「中间不要任何手动点」。
- **纯音乐标记**:搜完聚合换了词会撤掉纯音乐标记(跟「重新自动匹配」一样)。
- **真机**:没看。要验:CoCo 那首搜完自动聚合、屏上当场换、结论和「撤销」;手改的一首搜完说「手动改过」;搜索途中采用一条,搜完不聚合。
