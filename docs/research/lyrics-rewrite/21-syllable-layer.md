# 逐音节(beat-by-beat 里词内再切开的那一级):调研与设计

> **日期**:2026-11-30　**分支**:lyrics-rewrite　**状态**:调研、设计完;字母文字那一层的代码已经写好(§8),**还没编译、没跑测试**
> (由协调方统一跑,§9);中文「补字」(§4.8)这次不做
>
> 用户原话:「在现有的逐字歌词外,apple music 还有 beat-by-beat 歌词。……我希望聚合这边,也支持检测是否有来源提供逐音节的
> 歌词,如果有提供,作为新的能力层,合并并采用逐音节数据。」
>
> 依据:Apple 的 TTML 歌词交付规范(§1,出处逐条注明)、仓库里各来源的解析代码和已经脱敏的 fixture(§2,只读源码,
> 没有为这件事去问任何歌词源)、`02-implementation-plan.md` §1(TTML Profile)、`06-engine-integration.md`(聚合接进引擎)、
> `10-audio-alignment.md` §4(音频对齐的 atom)、`16-am-parity-audit.md` / `18-am-parity-visuals.md`(渲染端)。

## 0. 结论

- **Apple 的规范里没有「逐音节」这个类型**:beat-by-beat 就是「时间挂在 `<span>` 上」,一个 span 可以是词、短语或词的一部分,
  「span 不必落在词界上」;词内的音节就是同一个词拆成相邻、中间没有空格的几个 span(§1)。下发格式 `itunes:timing="Word"`
  不区分逐词和逐音节,只能看结构判。
- **哪些来源真给逐音节**(只看仓库里的解析代码和脱敏金标,没有为此联网,§2;金标一共 26 条,样本不多,下面的「少见」只是
  这点样本里的结论):
  - **AMLL**:看贡献者。金标里两首英文歌,一首 395 个多字母词里 45 个按音节切开(分布在 27 行,一个词最多 3 段,各段时长自然),
    另一首 447 个词一个没切。**目前唯一能稳定给逐音节的来源。**
  - **Apple Music**(`/syllable-lyrics`):绝大多数一词一段,只在拖长音的词上偶尔切开(金标里一首 195 个多字母词切开 1 个,
    后一段唱了 1.8 秒)。中文常把两到五个字当一段(217 段里 38 段)。
  - 酷狗、酷我(同一份上游)、汽水:金标里看到的词内切分都是假的:集中在一首法语歌里(中间单独一个字母,或者带 0 毫秒的段,
    像是重音字母被单独切出来),其余是按字母均分时长的标题行。咪咕(MRC)格式上能切,金标里没见到。
  - 本地文件、导入(TTML、增强 LRC、QRC、KRC、YRC)、lrcmux(透传上游)、洛雪音乐:格式上能带,看文件和上游。
  - **只到词级**:网易云 YRC(代码自己写「词级」)、QQ QRC、Musixmatch richsync(只有起点、按词)、LRCLIB、Deezer、
    PetitLyrics(原始逐字母,适配时并成词)、Zing(越南语一个词就是一个音节)。**只到行级**:LyricFind、VIBE、Genie、
    Megalobiz、Spotify、KKBOX、Amazon。
  - **中日韩**:一个字就是一个音节,按字给时间(网易云、QQ、酷狗、汽水、AMLL 在金标里都是 100% 一字一段)**本身就是逐音节**,
    不需要新层。缺口在 Apple 那种几个字一段的,归逐字层的「补字」(§4.8,可以晚一步做)。
- **管线现在其实已经能带音节**:所有来源都转成 YRC(一个 `(起,长,0)` 就是一段,词界靠段尾的空格),`lyricsagg.ProjectSyllables`
  按字对齐、按候选的粒度出段,TTML 写出来就是相邻的 span。缺的是:①判一份来源到底是不是逐音节(要排除假切分);
  ②逐字层取的是名次最靠前的那家,它要是词级的,名次靠后那家的音节就用不上;③出处、契约、界面不知道有这一层。
- **设计**(§3、§4):只在字母文字(拉丁、西里尔、希腊等用空格分词的文字)上判;整首判「是不是逐音节来源」(切开的词够多,
  排除逐字母、附加符号断开、0 毫秒段这几种假切分),按行采用;新层叫 `subwordTiming` / `subword_timing` / 界面「逐音节时间」
  (避开 App 已经把 `syllable…` 全认成逐字层的那几个名字);名次沿用;合成时**先定逐字层、再用名次最靠前的逐音节来源细分**:
  词的起止留逐字层的,词内按逐音节来源的音节比例切开;逐字层自己已经切开的词、两家时间对不上的词不动。PipelineVersion 1 → 2,
  老条目播到时重合成(跟改名次同一个办法,不扫库;最好跟改名次同一版发,每首只重搜一次)。渲染端基本不用改(§5)。
- **工作量**:引擎约 600–800 行(一半是测试),App 五六十行加两三条文案,一到两天;中文补字另算半天。风险主要在假切分的过滤
  和两家合并时的时间一致性(§7)。

## 1. Apple 的规范:行级、beat-by-beat、词内音节

用户给的那页(`help.apple.com/itc/videoaudioassetguide/#/itcbdfa5d43b`)是前端渲染的帮助页,直接抓只有「要打开 JavaScript」。
同一页有静态版本,跟它同一份帮助文档里的另外两页一起读:

| 页 | 地址 | 内容 |
|---|---|---|
| Beat-by-Beat Lyrics Example XML Delivery(用户给的那页) | [en.lproj/itcbdfa5d43b.html](https://help.apple.com/itc/videoaudioassetguide/en.lproj/itcbdfa5d43b.html) | 只有一段说明和一份完整的 beat-by-beat TTML 示例 |
| Overview of TTML for Lyrics | [en.lproj/itcd7579a252.html](https://help.apple.com/itc/videoaudioassetguide/en.lproj/itcd7579a252.html) | 结构、两种计时、时间值规则 |
| Lyrics Example Annotations | [en.lproj/itc8c2e23e9a.html](https://help.apple.com/itc/videoaudioassetguide/en.lproj/itc8c2e23e9a.html) | 逐个元素的注释:计时、背景人声、演唱者、段落 |
| Lyrics Guidelines(音乐风格指南) | [musicstyleguide/en.lproj/itc3ae5d4dea.html](https://help.apple.com/itc/musicstyleguide/en.lproj/itc3ae5d4dea.html) | 只说「时间轴必须对着交付的那一版音频」,不讲切分 |

规范原文的要点(引文是英文原句):

- **两种计时,靠时间挂在哪一级来区分,没有声明类型的属性**:
  - 行级:「Add timing to the `<p>` tag for line-by-line timing.」
  - beat-by-beat:「Add timing to the `<span>` tag for beat-by-beat timing of words or phases [sic].」「In the `<span>` tag, add … begin
    and end attributes to apply beat-by-beat timing to a word or phrase.」
  - 「Lyrics files can specify line-by-line lyrics or beat-by-beat lyrics.」
- **整首都是 beat-by-beat 时每一行都要有带时间的 span**:「To apply beat-by-beat timing to the entire song, all lines (`<p>` tags) must
  have `<span>` elements with timing attributes.」
- **span 不必落在词界上**:「There's no requirement to use `<span>` elements on word breaks.」也就是说 beat-by-beat 的一个计时单元
  可以是一个词、一个短语,也可以是词的一部分(音节)。规范里**没有** "syllable" 这个词,也没有专门讲怎么切音节。
- **示例里的写法**(Beat-by-Beat 示例页,只看结构,不抄歌词):
  - 每个 span 自带 `begin` / `end`;
  - 词与词之间是 span 之间的一个空格文本节点(`</span> <span …>`);
  - 一个词可以拆到连续几个 span 里,拆开的几段之间**没有空格**;span 的文字可以以连字符结尾,标点留在 span 的文字里
    (连字符是正文的一部分,不是音节分隔符,见 §3.2);
  - 背景人声是 `<span ttm:role="x-bg">` 包着几个带时间的子 span,外层不带时间,文字带括号;放在 `<p>` 的最前或最后。
- **时间值规则**:SMIL 时钟值 `(时 ":")? 分 ":" 秒 ("." 最多三位小数)?`;有时间就必须 begin、end 都写;begin 在 end 之前;
  子元素的时间在父元素之内;不超出曲长;同一位演唱者的时间段不重叠,不同演唱者的可以重叠;`<div>` 之间不重叠。
- **`itunes:timing` 不在交付规范里**。它出现在 Apple Music 自己**下发**的 TTML 里(`<tt itunes:timing="Word|Line|None">`,
  命名空间 `http://music.apple.com/lyric-ttml-internal`,跟交付规范的 `http://itunes.apple.com/lyric-ttml-extensions` 不是同一个)。
  引擎取的是 `/songs/{id}/syllable-lyrics` 端点(`applemusic.go` 头注 ②),它回的文档也是 `itunes:timing="Word"`:**下发格式不区分
  「逐词」和「逐音节」**,区别只在 span 有没有把一个词切开。我们自己的 Profile(`02-implementation-plan.md` §1)照这个口径写
  `itunes:timing="Word"`。
- Apple 自己的播放器分 Line → Word → Syllable → Glyph 四级图层(`01-apple-music-native.md`),动效参数叫 `syllableLift`:
  渲染上「词」和「词内音节」是两级。

所以三种粒度在 TTML 里的样子是:

| 粒度 | TTML 里的样子 | 我们现在的叫法 |
|---|---|---|
| 行级 | 时间在 `<p>` 上,`<p>` 里直接是正文(或在逐字文档里写成一个整行 span、标 `lm:sync="line"`) | 逐句(`lineTiming` / `line_timing`) |
| 词级 | 每个 span 一个词(或短语),词间是空格文本节点 | 逐字(`syllableTiming` / `syllables`,名字是历史原因,实际是词级) |
| 词内音节 | 一个词拆成几个相邻的 span,中间没有空格;词间照旧是空格 | **新加的这一层**(本文叫「逐音节」,内部名 `subwordTiming`) |

中日韩文字(汉字、假名、韩文音节块)一个字就是一个音节:按字给时间本身就是逐音节,不存在「词内再切」(韩文虽然用空格分词,
一个音节块就是一个音节,也归这一类);现在的逐字层对中日韩本来就按字。越南语正写法一个空格分开的词就是一个音节,按词给时间
也已经是逐音节。泰语不用空格分词,span 的边界本来就在一串字中间,判不出来,不参与。**新层只在字母文字上有意义**(拉丁、西里尔、
希腊字母,外加阿拉伯、希伯来字母这种也用空格分词的):这些文字里「一个字」是一个字母,逐字层的单位是词,词里还有音节。

## 2. 各来源给到哪一级

依据:各来源的解析代码、单元测试 fixture、脱敏金标 `lyrimuse-engine/testdata/lyricsgolden/*.json`(字母打乱、附加符号折叠,
只看结构);没有为这件事去问任何歌词源。「切开的词」= 词里有一段以字母结尾、紧跟着的下一段以字母开头(中间没有空格)。
金标一共 26 条,带拉丁类逐字的不到十条,下面的数字只说明「有没有、长什么样」,不代表比例。数字是用脚本只数结构(段数、字母数、
时长)得来的,没有输出文字。

**统一的内部格式**:每个来源的适配器都把时间转成网易云的 YRC 文本 `[行起,行长](起,长,0)文字…`(绝对毫秒),缓存里是
`lyrics_yrc` / `lyrics_bg`(`00-baseline.md`)。一个 `(起,长,0)` 就是一段,可以是字、音节或词,没有「词」「音节」之分:

- 词界靠段文字末尾的空格:`(t,d,0)word␠`;同一个词的两个音节是「前一段没有尾随空格、紧跟下一段」:`(t1,d1,0)Hel(t2,d2,0)lo␠`。
- 只有空白的段在适配时并进前一段、拉长它的时长(`yrcwhitespace.go` `yrcMergeWhitespaceTokens`);行首的空白并到下一段前面。
- 各段文字拼起来逐字等于 LRC 那一行(`amllttml_test.go` 那条不变式)。

| 来源 | 原生最细单位 | 解析 → YRC | 词内切分能不能留下来 | 金标 / fixture 里看到的(字母文字) | 中日韩 |
|---|---|---|---|---|---|
| Apple Music | TTML `<span>`;`/syllable-lyrics` 回 `itunes:timing="Word"`;`/lyrics` 回逐行 | `applemusicParseTTML` → `parseTTMLLyrics`,一个叶子 span 一段 | **能** | 一首 195 个多字母词切开 1 个(8 个字母 4+4,后一段 1.8 s,拖长音) | 217 段里 179 段一个字、38 段 2–5 个字 |
| AMLL | TTML span,看贡献者按词或按音节;注音(ruby)整组算一段 | 同一个 TTML 解析器(`parseAMLLTTMLFor`) | **能** | 两首:一首 395 个词切开 45 个(27 行,11%,一个词最多 3 段,常见 3+2、3+3、4+2、2+3+3);另一首 447 个词 0 个 | 974 段全是一个字 |
| 网易云 | YRC,代码注释「词级」 | 原样保留(撇号修正、空白合并) | 能(格式上) | 2002 个拉丁单元,0 个 | 3489 段全是一个字 |
| QQ 音乐 | QRC `文字(起,长)` | `qrcToYRC` 换顺序 | 能(格式上) | 4238 个拉丁单元;切开的 15 个词全是逐字母:14 个在一首的 3 行标题、署名里(每个字母 322 ms,均分),1 个是三个非 ASCII 字母各一段 | 5495 段全是一个字 |
| 汽水音乐 | KRC 同构 `<偏移,长,0>`,分享页是 words JSON | `krcToYRC` | **能** | 1661 个拉丁单元;切开的 5 个词都在那首法语歌里,4 个带 0 ms 的段 | 575 段全是一个字 |
| 酷狗 | KRC `<相对偏移,长,标记>` | `krcToYRC`(相对 → 绝对) | **能** | 4579 个拉丁单元;切开的 4 个词:2 个在那首法语歌里(2+1+4、1+1+3,中间单独一个字母),2 个逐字母(其中一行标题每个字母 298 ms,均分) | 4631 段全是一个字 |
| 酷我 | lrcx(加密) | `kuwoLrcxToYRC` | **能** | 跟酷狗同一份上游:同一首里同样那 2 个 | 金标里没有中文样本 |
| 咪咕 | MRC(QRC 同构) | `qrcToYRC` | **能**(单元测试里 `Hel`/`lo` 留着) | 353 个拉丁单元,0 个 | 金标里没有中文样本 |
| Musixmatch | richsync `{c,o}`:只有起点(秒),空格是单独的项 | `richsyncToYRC`(空格并进前一个词,下一项的起点当终点) | 能(格式上) | fixture 一词一段 | 中日文常是一行一项,`musixmatchRichsyncIsLineLevel` 判成逐行、不用 |
| PetitLyrics | XML,一个字一个时间(英文一个字母一个),空格也带时间 | `petitBuildLyrics` 把连续的 ASCII 字母并成词 | **不能**(并成了词);非 ASCII 字母会打断合并,留下假切分 | 403 个拉丁单元;切开的 2 个词,切口都在单独一个非 ASCII 字母上(就是这种假切分) | 一字一段(解析代码) |
| Deezer | `words[]`(毫秒) | `deezerBuildYRC` | **不能**:每两段之间强制加空格,切开的音节会变成两个词 | 692 个拉丁单元,0 个 | — |
| Zing MP3 | `sentences[].words[]` | `zingBuildYRC`(同样强制加空格) | 不需要:越南语一个词就是一个音节 | — | — |
| lrcmux | 上游 `words[]` | `lrcmuxBuildYRC` 透传 | 能 | fixture(上游是 Deezer)一词一段 | 看上游 |
| LRCLIB | lyricsfile `words[]`(尾随空格口径),或歌词里的增强 LRC 标记 | `lyricsfileYRC` / `splitWordTimedLRC` | 能(格式上) | fixture 一词一段 | — |
| 本地文件、导入 | `.lrc`、标签、增强 LRC、SYLT;导入还认 TTML、QRC、KRC、YRC、`.lrcx` | 同上几种转换;SYLT 一项写成 LRC 一行(`lrcFromSYLT`) | **能**(SYLT 除外,只到行级) | `Hel`/`lo` 的单元测试留着 | 看文件 |
| 洛雪音乐 | 逐字 | 一段对一段 | 能 | — | — |
| LyricFind、VIBE、Genie、Megalobiz、Spotify、KKBOX、Amazon | 行 | 只有 LRC | 只到行级 | — | — |

那首法语歌在金标里测的是「网易云那份重音字母成了替换字符」;金标置乱时把拉丁字母换成 a–z,重音看不出来了,所以「中间单独
一个字母、带 0 ms 的段是重音字母被切出来的」只是推断。

**会制造假切分的地方**(检测时要排除,§3.1):

- 引擎修词里多出来的空格时(`accentsplit.go` `repairAccentSplitYRC`)只删空格、不并段,一个带附加符号的词会变成两段
  (`Caf` + `é` 这种);PetitLyrics 的合并遇到非 ASCII 字母会断开,也是同一种。
- 词中间的 0 毫秒段(金标里在汽水那首法语歌里;AMLL 也有 0 毫秒的段,但都是整词,不造成切分)。
- QQ、酷狗的标题、署名行按字母均分时长(每个字母一段、时长相同)。聚合清洗(`lyricsagg/clean.go`)本来就会把「时长被均分的
  假逐字」整份丢掉,但只在整份都是这个样子时。
- 投影出来的段:`ProjectSyllables` 不把切口吸到正文的词界上(`02-implementation-plan.md` §2.3 第 7 步写的是「切点要吸附到
  基准文本的词边界……除非计时源本来就是音节级」,实际没做:`project.go` 的头注写的就是「连续属于同一音节的基准字合成一段,
  保留计时源的粒度」,只有空白断段),词级来源的一个词跟正文的词对不齐时,正文的一个词也会被切成两段。所以**判断要在候选自己的段上做,不能在投影结果上做**。

**另外两点**:

- Apple TTML 里的逐音节读音(transliteration 的 span)在 `applemusic.go` 里被拍平成整行文字,生产环境里 `TranslitPieces` 从来
  没有值;注音(ruby)的读音音节在 AMLL 解析时并成一段。这两样是「读音的逐音节」,不在这次范围,记在这里。
- App 侧的舞台 fixture `lyrimuse/Fixtures/lyrics-stage/long-notes-latin.ttml` 有合成的词内切分(一个词 4 段、两个词各 2 段),
  测试可以复用。

## 3. 检测规则

### 3.1 「切开的词」

在一份候选的一行里,把主唱计时单元(`lyricsagg.Syllable`)按空白分成词:单元文字以空白结尾、或者下一个单元以空白开头,
就是词界;没有空白隔开的相邻单元属于同一个词。一个词被算作**切开的词**,要同时满足:

1. 这个词是字母文字(§1 表下那段:拉丁、西里尔、希腊、阿拉伯、希伯来字母为主;中日韩、越南语、泰语不判);
2. 它由 ≥ 2 个**都带时间**的单元组成;
3. 至少两个单元各自含 ≥ 1 个字母(只有标点、撇号、连字符的单元不算一段,并到相邻那段里);
4. 不是**逐字母切**:单元里字母数的中位数 ≥ 2,或者单元数 ≤ 字母数 / 2;每个单元正好一个字母、而且整首有一半以上的切开都是
   这个样子的,整首判「逐字母」(多半是来源按字母插值的伪逐字),一个都不算;
5. 不是**连字符复合词**:切口正好在连字符后(`well-` | `known` 这种),那是两个词;切口在别处才算;
6. 不是**缩写尾巴**:后一段只是撇号加 ≤ 2 个字母(`don` | `'t`、`it` | `'s`)不算;
7. 不是**附加符号造成的断开**:切口一侧是单独一个带附加符号的字母(`é`、`ñ`、`ü` 这类,NFD 之后带组合符号),或者切口两侧的字母
   NFC 后本该是同一个字形,不算(`accentsplit.go` 和 PetitLyrics 的合并会留下这种,§2);
8. 时间单调、真有长度:后一段起点不早于前一段起点 − 50 ms(跟投影的乱序容差一样),每段时长 > 0(0 毫秒的段并到相邻段,
   不算一段)。

**中日韩不进这一层**(§1):一个字就是一个音节。只为 §4.8 的「补字」判一份候选是不是**按字**的:整首中日韩字的段(去掉只有
标点的段)≥ 90% 正好一个字。网易云、QQ、酷狗、汽水、AMLL 在金标里都是 100%,Apple 是 82%(217 段里 179 段)。越南语、泰语不判。

### 3.2 一份候选算不算逐音节来源:整首判,按行采用

只看单行容易被偶发的切分骗到:词级来源偶尔会把一个拖长音的词拆成两段(拖腔),或者因为排版把词断开。所以**先整首判**:

- 只看字母文字:整首里按 §3.1 算出的切开的词 ≥ 3 个,而且出现在 ≥ 2 行里,而且占这首里「多字母、需要判的词」的 ≥ 5%,这份候选
  就是**逐音节来源**;不够就当词级(切开的那几个词照旧按它给的时间留在逐字层里,显示上不丢,只是不升级成新层)。
- 拿 §2 的金标过一遍:按音节切的那首 AMLL 是 45 个词、27 行、11%,判逐音节;Apple 那首 1 个词(0.5%)、酷狗酷我那首 2 个
  (真实数据里中间那个字母多半带重音,按第 7 条排除;不排除也不够 3 个)、汽水那首 5 个(0 毫秒段并掉后剩 2 个)、QQ 的 14 个
  (逐字母,第 4 条排除),都判词级。门槛宁可漏判、不误判(§7)。
- 判成逐音节来源之后,它的**每一行**都算逐音节行,包括一个词都没切开的行:单音节词组成的行在逐音节来源里本来就不用切,
  跟词级来源长得一样,不能因为这一行没切开就降级。
- 采用照旧**按行**:哪一行用哪家的逐音节时间,跟逐字层一样逐行按名次取、逐行判投影(§4.3)。

逐字母、伪逐字(按字母均分时长)的来源整首判掉;中日韩为主的歌这一层整个不出现(§1)。

### 3.3 判出来的结果放哪

- `lyricsagg.Candidate` 加一个只在聚合内部用的结论(`subword bool`,不进候选的 JSON),由 `parse.go` 读进来之后统一判一次;
- 出处里每个候选的 `CandidateProv` 加 `subword: true`(可选键,§4.5),「聚合来源」弹窗的候选行可以标出来。

## 4. 聚合设计

### 4.1 能力层的位置和名字

现在的各项(`lyricsagg.FeatureProv.Name` → 条目 `lyrics_aggregation.features[].name`):

| 引擎名 | 条目里的名字 | 界面 | 实际含义 |
|---|---|---|---|
| `text` | `text` | 正文 | |
| `lineTiming` | `line_timing` | 逐句时间 | |
| `syllableTiming` | `syllables` | 逐字时间 | **词级**(CJK 按字);名字是历史原因,不改(改名要动已经存下的记录和 App 的解码) |
| **`subwordTiming`**(新) | **`subword_timing`**(新) | **逐音节时间**(新) | 词内再切开的音节;只在字母文字上出现(中日韩的逐字本来就是逐音节,§1) |
| `translation` / `transliteration` / `agents` / `backgroundVocals` | 照旧 | | |

- 新名字故意不用 `syllable…`:App 端 `LyricsAggregationRecord.Kind(engineName:)` 已经把 `syllableTiming`、`syllable_timing`、
  `syllables` 三种写法都认成了逐字层,新层叫任何带 `syllable` 的名字都会被老版本误认成逐字。
- 出处 features 里紧跟在逐字那一项后面(引擎的 features 次序是正文、逐句、译文、读音、逐字、逐音节、演唱者、背景人声);
  弹窗「各部分取自」按 App 的 `Kind` 次序列,「逐音节时间」紧跟在「逐字时间」后面、「译文」前面。

### 4.2 名次

沿用固定名次(`lyricsagg.DefaultPriority`:Apple Music › AMLL › 网易云 › QQ › 汽水 › 酷狗 › Musixmatch › LRCLIB › …),跟其余各项
一样:这一层取**名次最靠前、本身是逐音节来源(§3.2)、这一行投影成功**的那一家。不另设一张名次表。

### 4.3 合成:先逐字层,再拿逐音节层细分

现在第 8 步(`aggregate.go`「逐字时间」)每行取名次最高、投影成功、跟行首对得上的那家,记进 `OutLine.SylSource`,所有投影成功的
都留在 `perLine`(音频仲裁要用)。新加第 8b 步:

1. **逐字层的来源本身就是逐音节来源**(比如没有 Apple 的歌,逐字层取到一份按音节切的 AMLL):这一行的 piece 已经带着词内切分
   (`ProjectSyllables` 按候选的粒度出段,§4.4),只把 `OutLine.SubwordSource` 记成同一家,不用再做什么。
2. **逐字层来自一家词级来源、名次更靠后的另一家是逐音节来源**(最有用的情况:Apple 按词给、AMLL 按音节切):在 `perLine[j]` 里
   按名次找第一家逐音节来源,把它的切分**合并**进逐字层,而不是整行换成它:
   - 先按词对齐两边(都已经投影到同一份正文上,词界就是正文里的空白,天然对得上);
   - 逐个词比起点:两边这一行各词起点差的中位数 ≤ 150 ms、单个词 ≤ 400 ms(跟仲裁「偏差小」同一档),才算同一份时间;
   - 对得上的词:保留逐字层这个词的起止,按逐音节来源里这个词各音节的时长比例,把它切成几段;对不上的词保留原样;
   - 逐字层里这个词已经有 ≥ 2 段带时间的(名次靠前那家自己切开的,比如 Apple 偶尔切开的拖长音词;或者投影时没吸到词界切出来的),
     保留原样、不再细分;逐音节来源投影到正文后这个词只剩一段带时间的(切分在插值、贴邻段时丢了),也不细分;
   - 一行里对得上的词不到一半,这一行不合并(两家不是同一个演唱版本、或者有一家整行错位)。
   这样名次更靠前那家的词级时间不被名次靠后的覆盖,逐音节那家只贡献「词怎么切、各段占多少」。合并了的行 `SubwordSource` 记
   逐音节那家,`SylSource` 照旧。
3. **这一行只有逐音节来源、没有更靠前的逐字来源**:逐字层本来就会取到它(第 8 步按名次取第一家投影成功的),回到情况 1。
4. 背景人声照现在的规则(背景人声取自哪家就用哪家的单元),不单独再做一层;逐音节读音(`TranslitPieces`)照现在「只在它就是这一行
   逐字来源时保留」,合并进来的逐音节不改读音。

出处:逐字层照旧记 `syllableTiming`;新层按各行 `SubwordSource` 计数,跟 `syllableFeature` 同一个写法,记成
`{Name: "subwordTiming", Source: 行数最多的那家, Coverage: 有逐音节的行 / 有字母文字多字母词的行, Note: "mixed:…"}`。
一行都没有时不写这一项。

### 4.4 正文基准跟逐音节来源不是同一家

`ProjectSyllables` 已经能做:两边各自归一化(繁转简、大小写、标点)后按**字**全局对齐,每个基准字找到覆盖它的候选单元,
连续属于同一单元的基准字合成一段(「按字给就一字一段,按词给就一词一段」,音节同理);空白断段、写成不计时的文本节点;
没对上的字贴到同一个词里相邻的段,贴不上就插值;一个单元被拆到几段时按字数分时长。所以:

- 逐音节来源的切口落在正文同一个词里,正文这个词就被切开;切口落在正文的空白上,就是词界;一个来源单元跨了正文的两个词
  (来源把两个词连写了),在正文的空白处断开。
- 拼法不一样(`gonna` 对 `going to`、`'cause` 对 `because`)的词对不上,按上面的规则贴到邻段或插值,这个词的切分就丢了,
  但整行的覆盖率(≥ 80%)和乱序(≤ 10%)判据照旧挡住整行错位。
- 插值、贴邻段之后一个正文词里只剩一段带时间的,合并时这个词不细分(§4.3);「是不是逐音节来源」在候选自己的单元上判,
  不看投影结果(§2 末尾)。

### 4.5 契约与兼容

- **Pipeline 版本**:`lyricsagg.PipelineVersion` 1 → 2(合成规则变了)。TTML 出处 `lm:provenance pipeline="2"`,条目
  `lyrics_aggregation.pipeline` 跟着变。
- **老条目怎么跟上**:跟 2026-11-30 改名次同一个办法,不升打分版本号(那会让全量扫库、按组重搜把整个库重过一遍,
  `06-engine-integration.md` §2):`needsLyricsReaggregate` 再加一条「`lyrics_aggregation.pipeline` 小于现在的 PipelineVersion」,
  只在播到这首时按新规则重新合成,闸和节流照旧。重新合成会把这首的各来源重搜一轮(`rescoreLyrics`),所以最好跟这一轮改名次
  放进同一版发:老条目播到时只重搜一次,名次、管线两个判据一起满足。
- **条目 `lyrics_aggregation`**:
  - `features[]` 多一项 `{"name": "subword_timing", "source": …, "coverage": …, "note": …}`;
  - `candidates[]` 每项多一个可选 `"subword": true`;
  - 都是可选的,老版本 App 的解码器不认识的特性名、键直接跳过(`Kind(engineName:)` 返回 nil,弹窗不显示),不会出错。
  - 引擎测试 `TestLyricsAggregationJSONShape`(契约键形状那条)的特性名白名单加上 `subword_timing`。
  - `lyricsAggregation.dependsOn()`(「这些来源这一轮都得回了话」才定稿)的特性列表加上 `subword_timing`:逐音节那家没回话时
    不定稿。
- **App 端**:
  - `LyricsAggregationRecord.Kind` 加 `.subwordTiming`,`init?(engineName:)` 认 `subwordTiming` / `subword_timing`;放在
    `.syllableTiming` 后面。`Kind` 是 `Int` 原始值、`CaseIterable`,原始值只用来排序、没有落盘,插在中间不影响旧数据(实现时再
    grep 一遍 `rawValue` 确认)。
  - `Candidate` 加 `subword: Bool?`。
  - 「聚合来源」弹窗:「各部分取自」按 `Kind.allCases` 的次序列,自动多一行「逐音节时间」(覆盖不到 99.5% 时照旧标「覆盖 x%」);
    `title(_:)` 是穷举的 switch,加一个 case(漏了编译不过)。候选行在有逐音节时加一个小标记(文案「逐音节」)。新文案两三条,
    15 种语言走 `generate-strings.py`。
  - 逐字层那一行的标题「逐字时间」不改。
- **音频对齐的契约不变**:App 交的 `syl` 就是 TTML 的音节(§4.6)。

### 4.6 跟逐字层、音频对齐的关系

- 逐音节是逐字层的**细分**,不是平行的另一份时间:输出里每一行只有一套 piece。有逐音节时 piece 在词内再切开;没有时就是逐字层的。
  `OutLine` 加一个 `SubwordSource`(跟 `SylSource` 并列),新层的出处按它计数;读音照旧按 `SylSource` 判(§4.3 第 4 点)。
- **音频对齐**(`10-audio-alignment.md` §4):对齐单元(atom)就是 TTML 主唱的音节,拉丁词被音节切开时在音节边界再切开、
  共用一个词号(只在不同词之间插 `|`),所以 TTML 里有了逐音节,App 交回来的 `syl` 就是逐音节的时间,不用改。
- **引擎仲裁**(`lyricsagg.ApplyAudio`):按音节时间投回原文、逐行比「音节开始时间差的中位数」,粒度跟 TTML 走。用了模型的行
  piece 换成模型的,这时 `SylSource` 记 `audio`;`SubwordSource` 也跟着记 `audio`(模型的 atom 本来就按 TTML 的音节切)。
  `withSyllableFeature` 重算出处时把新层一起重算。
- 以后可以反过来用音频补逐音节:wav2vec2 是逐字母出后验,有了断音节规则就能给词级来源的词切出音节时间。不在这次范围。

### 4.7 TTML Profile 里怎么写

- 照 Apple 的写法:一个词拆成几个相邻的 `<span>`,中间不留空白;词与词之间是空白文本节点。`ttml_write.go` 的 `writePieces`
  已经是这样(Timed piece 写 span,空白 piece 写文本节点),不用改。
- 根元素照旧 `itunes:timing="Word"`(Apple 下发的逐音节文档也是这个值,规范里没有 "Syllable")。
- 出处加一项 `<lm:feature name="subwordTiming" source="…" coverage="…"/>`;候选 `<lm:candidate … subword="true"/>`。
- 不加逐行的标记:逐音节不逐音节由结构决定(有没有词被拆开),读的人不需要额外属性。`lm:sync="line"` 照旧只标逐字文档里的逐行句。
- 导出的逐字文件(`lyricswordformat.go`:TTML / YRC / 增强 LRC / QRC / KRC):YRC、QRC、KRC、增强 LRC 都是「一段一个时间」,
  音节就是一段,词界靠段文字末尾的空格,已经能表达,不用改。

### 4.8 中日韩的「补字」(归逐字层,可以晚一步做)

中日韩不进新层(§1),但有一个相邻的缺口:Apple 的中文常把两到五个字当一段(金标 217 段里 38 段),逐字层取了 Apple 时这几个字
共用一个时间。现在两处各自凑合:旧表面(`LyricsSyncEngine`)按时长均分成一字一段(`edge-cases/lyrimuse.md` 逐词读音分组那一行,
10 章决策 70),新舞台按字宽分(`StageLayout`,或者 `lm:charTimes`);`edge-cases/lyrimuse.md` 未结事项第 13 条说这件事「可以在
聚合时做」。

用 §4.3 同一套合并就能补上真的逐字时间:逐字层一段里有几个中日韩字,名次靠后的一家**按字**来源(§3.1)这几个字各有时间,
而且这一段的起止跟它对得上(同 §4.3 的门槛),就按它的时长比例切成一字一段。

- 输出直接切成一字一段,不写 `lm:charTimes`:旧表面、导出的逐字文件一起受益;`lm:charTimes` 留给没有按字来源的时候(现在也没写)。
- 出处记在逐字层那一项:`Note` 加 `chars:<来源>`(跟 `mixed:` 并列),`dependsOn()` 同样解析它;弹窗不用改。
- 会改变 Apple 中文歌现在的显示(多字段变成一字一段),要在歌词窗口里看几首确认;读音(按词对齐)要核对。所以建议字母文字那层
  先做,这一步单独一次。

## 5. 渲染端

歌词舞台基本不用改:

- `StageSyllable` 已经是「一个计时单元,可能是字、音节或词」,词界记在 `spaceAfter`;`StageTTMLParser` 收 span 时只在中间有空白
  时才置 `spaceAfter`,拆开的音节之间没有空白,天然属于同一个词。
- 断行(`StageLayout.breakOpportunities`)只在空白和中日韩字之间断,音节之间不会断开。
- 运动按**词**算(`motionPlans` 按字素的 `word` 编号分组):长音强调的门槛(词长 ≥ 1 s、2–7 个字母)、强调的逐字形错开,
  都是把一个词的几个音节合起来算的,有了音节之后结果不变;扫字填色本来就逐个单元走,有了音节填色会更贴唱法。
- 音频对齐的 atom、逐音节读音(按词对齐)也都按词界走,不受影响。

可能要改、实现时核对的:

1. **抬升**:现在按词整体抬(`.lift` 模式整词一起),Apple 的参数叫 `syllableLift`,有可能是逐音节抬。有了真的音节数据,可以
   试「每个音节在它自己开唱时抬」,对着 Apple Music 截帧比(`17-am-parity-timing.md` 那套方法)。不改也不会错。
2. **旧表面**(悬浮歌词、菜单栏、灵动岛、触控栏)读的是条目里的 YRC(`LyricsSyncEngine`):音节就是一个 token,填色按 token 走
   没问题;要核对的是按「词」做的那几处(罗马音按词分组 `wordGroups`、折行)有没有把没有空格的相邻 token 当成两个词。
3. **舞台的连字符**:Apple 的示例里连字符是正文(复合词),不是音节分隔符,照原样显示;只有某个来源用连字符当音节分隔符时
   才需要在 `parse.go` 里去掉(§2 查下来没有这样的来源)。

## 6. 测试计划(全部合成数据,不放真实歌词)

**引擎 `lyricsagg`(纯函数):**

- 检测(§3.1):`lu|men a|ri|on`(两个切开的词)判切开;`h|e|l|l|o`(逐字母)不判、整首逐字母时整首判掉;`well-|known`(切在
  连字符后)不判;`don|'t`(缩写尾巴)不判;`caf|é`(单独一个带附加符号的字母)不判;中间一段 0 ms 的并掉后再判;只有标点的段并到
  邻段;中日韩、越南语、泰语的行不参与;倒序的段不判。
- 整首判(§3.2):3 个切开的词分布在 2 行、占比 ≥ 5% 判逐音节来源;只有 1 个偶发切开(拖腔)判词级;逐音节来源里没切开的行
  照样算逐音节行。
- 合成(§4.3):逐字层来源本身是逐音节来源 → 直接用,`SubwordSource` = `SylSource`;逐字层来自名次靠前的词级来源、名次靠后
  有逐音节来源 → 词起止保留、按音节比例切开;逐字层里已经切开的词不再细分;两家某个词起点差 600 ms → 这个词不切;一行里一半
  以上的词对不上 → 整行不合并;只有逐音节来源 → 回到第 8 步。
- 正文基准不同(§4.4):正文 `lumenarion`、逐音节来源 `Lumen|ari|on`(大小写、标点不同)照样切开;一个词拼法不同时这个词不切、
  整行覆盖率照旧判。
- 出处:`subwordTiming` 的来源、覆盖率、`mixed:` 备注;没有逐音节时不出现这一项;`PipelineVersion` = 2;`CandidateProv.Subword`。
- TTML:同一个词的音节写成相邻 span、中间没有空白,词间有一个空格;`ParseTTML` 读回来切分不变(往返);背景人声照旧。
- 音频仲裁:逐音节的行并音频后 `SubwordSource` 记 `audio`,出处重算。

**引擎:**

- 契约键形状:`features` 名字白名单多 `subword_timing`,`candidates[].subword` 可选;老格式照收。
- `needsLyricsReaggregate`:`pipeline` = 1 的条目播到时重新合成,= 2 的不动;闸和节流同名次那条。
- `dependsOn()` 带上 `subword_timing` 的来源(和 `mixed:` 里的几家)。
- 补字(§4.8,做的时候):Apple 式的「三个字一段」+ 按字来源 → 切成一字一段、时长按比例;起止对不上不切;出处 `chars:`。

**App selftest:**

- `LyricsAggregationRecord` 解码 `subword_timing` / `subwordTiming`、`candidates[].subword`;老 App 认不出的名字不影响别的项
  (现有的「不认识的就不显示」那条照旧);「聚合来源」弹窗的标题。
- `StageTTMLParser`:合成的 `<span>lu</span><span>men</span> <span>a</span><span>ri</span><span>on</span>` 读成两个词五个单元,
  `spaceAfter` 只在词尾;长音强调按词合并(整词 1.2 s、6 个字母 → 强调;每个音节都短也照样按整词判)。
- 音频对齐:`AlignTextSplitter.atoms` 对音节切开的词共用词号(已有用例 `Hel|lo`,补一条三音节的)。

## 7. 工作量与风险

**工作量**(实现时一次做完,跟着跑一遍引擎和 App 的测试):

| 部分 | 内容 | 估计 |
|---|---|---|
| 检测 | `lyricsagg` 新文件 `subword.go`:按书写系统分词、§3.1 的切开判据和排除项、§3.2 的整首判;`Candidate` 上的内部结论 | 150–200 行 |
| 合成 | 第 8b 步(§4.3):逐字层来源本身是逐音节的直接记;否则按词比起点、按比例细分;`OutLine.SubwordSource`;出处 `subwordTiming` | 150–200 行 |
| 契约 | `PipelineVersion` → 2;`CandidateProv.Subword`;`aggFeatureNames` 加 `subword_timing`;`dependsOn()`;`needsLyricsReaggregate` 加 pipeline 判据;`ApplyAudio` 重算出处时带上新层 | 30–50 行 |
| 引擎测试 | §6 那一组(合成 fixture) | 250–350 行 |
| App | `LyricsAggregationRecord.Kind` / `Candidate`、弹窗一行和候选标记、两三条文案(15 种语言)、selftest | 50–80 行 |
| 文档 | 本文实现记录、`02` 的 Profile、`06` 的契约 | — |
| 补字(§4.8,单独一次) | 按段比起止、按字比例切;出处 `chars:`;测试 | 150–250 行 |

字母文字那层合计一到两天;补字另算半天,加上在歌词窗口里看几首中文歌。

**风险**:

1. **假切分**:§3.1 的排除项是照仓库金标里看到的几种瑕疵写的,真实数据里可能还有别的(比如某家按拍子切、切在辅音中间)。门槛
   (≥ 3 个词、≥ 2 行、≥ 5%)宁可漏判、不误判;误判的后果是一个词被别家奇怪地切开,显示上只是填色节奏不同,正文不变。
2. **两家合并的时间一致性**:按比例细分假定两家对同一个词的「词内节奏」一致、只是整体有偏差;两家对的不是同一个演唱版本时,
   词起点比对(中位数 ≤ 150 ms、单词 ≤ 400 ms、一半以上的词对得上)会挡掉大部分,剩下的风险是个别词的细分不准。
3. **样本少**:§2 的结论来自 26 条金标,Apple、酷狗、汽水的「少见」可能只是这几首的样子。实现后可以用 Cantilena 自己的缓存
   (只读,不碰原版 Lyrimuse 的数据)只数结构(同 §2 的脚本,不输出文字、不联网)再看一遍各来源的切分分布,门槛需要时再调。
4. **补字**(§4.8)会改变 Apple 中文歌现有的显示(多字段变成一字一段)。这正是想要的,但要在歌词窗口里看几首确认没有副作用,
   所以单独做。
5. **旧表面**:悬浮歌词、菜单栏、灵动岛按 YRC 的段走,英文没有空格的相邻段(补字之后还有中文多出来的段),要核对 `wordGroups`
   和折行。
6. **契约**:新特性名、候选的 `subword` 键都是可选的,老版本 App 直接跳过;唯一要同步改的是引擎的契约形状测试。
7. **存量重算会重搜**:PipelineVersion 升级只在播到时重合成,一首一首来,不扫库;但重合成走 `rescoreLyrics`,会把这首的各来源
   重搜一轮。跟改名次同一版发,每首只重搜一次;分两版发就是两轮。没播到的条目显示不变。

## 8. 实现记录(2026-11-30,第一版,未编译)

按本文 §3、§4 做了字母文字那一层;中文补字(§4.8)不做。跟实现对上的几处细节(跟上面的设计有出入的以这里为准):

- **检测**(`lyricsagg/subword.go`):`IsSubwordCandidate`(导出,纯函数)。`lineWords` 在字一级按空白切词(一个单元里夹着空白就
  在空白处断开,两边各算一截),`judgeWord` 判一个词:只判字母文字(拉丁、希腊、西里尔、亚美尼亚、格鲁吉亚、阿拉伯、希伯来)、
  至少两个字母的;没有字母的截、零时长的截先并进相邻那截;只认「前一截以字母结尾(跳过组合附加符号)、后一截以字母开头」的
  切口,所以切在连字符、撇号后面的天然不算;逐字母(每截字母数的中位数不到 2、截数多于字母数的一半)、单独一个带附加符号的
  字母(非 ASCII 拉丁字母或带组合符号)、倒序(后一截早 50 ms 以上)都不算。整首:切开的词 ≥ 3、≥ 2 行、≥ 5%;
  「有字母挨字母切口的词」里逐字母的过半时整首不算(§3.1 第 4 条的整首口径,实现时统一成这一条)。
- **合成**(`aggregate.go` 第 8b 步 + `subword.go` 的 `mergeSubword` / `subdivideWord`):只看有字母文字多字母词的行。逐字层来源
  本身是逐音节来源 → `OutLine.SubwordSource` 记它;否则按逐音节这一部分的名次在 `perLine` 里找逐音节来源,
  `mergeSubword` 成功就换分段、记它的名字,**头一家对不上就看下一家**。`mergeSubword`:两边按不计时的段切词、词数和每个词的
  文字都要一样;各词起点差的中位数 ≤ 150 ms、差 ≤ 400 ms 的词至少一半才合并;只细分「逐字层里这个词只有一段、差 ≤ 400 ms、
  是字母文字」的词;`subdivideWord` 把逐音节来源这个词从第一段起点到最后一段终点线性映射到逐字层的起止上(段间空隙也按比例
  保留),有段不计时、时长为负、倒序时不切。`perLine` 里各家的分段不动(音频仲裁照旧拿各家自己的)。
- **出处**:`subwordFeature`(覆盖率分母是有字母文字多字母词的行,`mixed:` 备注同逐字);`CandidateProv.Subword`(`subword`,
  可选);TTML 候选加 `subword="true"`;`withSyllableFeature` 并音频后两项一起重算,逐音节紧跟逐字;`ApplyAudio` 把原来有逐音节、
  换成音频音节的行记成 `audio`。`OutLine.SubwordSource` 进时间材料(`subword_source`,可选,老材料没有)。
- **版本**:`PipelineVersion` 1 → 2(同一天括号背景人声又升到 3,见 `06-engine-integration.md` §11)。引擎 `needsLyricsReaggregate`:
  名次指纹对不上、**或者** `pipeline` 小于现在的,播到时重新合成;
  `aggFeatureNames` 加 `subwordTiming` → `subword_timing`;`dependsOn()` 认 `subword_timing`。
- **App**:`LyricsAggregationRecord.Kind.subwordTiming`(认 `subwordTiming` / `subword_timing`,排在 `.syllableTiming` 后面;原始值
  不落盘)、`Candidate.subword`;「聚合来源」弹窗多一行「逐音节时间」,候选行逐音节来源标「逐音节」(代替「逐字」)。新文案两条
  (「逐音节时间」「逐音节」),15 种语言,`generate-strings.py --add`。
- **测试**(全部合成数据):`lyricsagg/subword_test.go`(判词的 11 种情况 + 零时长、倒序、单元里夹空白;整首判的五种来源形状;
  情况 1;情况 2 的按比例细分、Apple 自己切开的词不动、起点差 600 ms 的词不切、整行晚 700 ms 不合并、TTML 写法和读回来照样判成
  逐音节;`mergeSubword` 的边角;并音频后记 `audio`、出处次序)。引擎 `lyricsaggresolve_test.go`:契约形状(管线版本、新特性名)、
  `dependsOn` 带上逐音节来源、管线版本落后的条目播到时重新合成、`TestAutoLyricsSubwordLayer`(条目里的 `subword_timing`、候选的
  `subword`、写回的 YRC 里音节挨着)。App selftest `aggregation-ui`:新特性名、候选键、`Kind` 次序。
- **同一批代码**里还有「译文单独一套名次」(网易云 › QQ › Apple Music › 其余,`lyricsagg.FeaturePriority`),见
  `06-engine-integration.md` §2、`07-ui-changes.md`;名次指纹连它一起算,跟管线版本 2 同一版发,老条目播到时重新合成一次就都跟上。

## 9. 进度

- **2026-11-30**:§8 的代码、测试、文案、文档都写完了,**没编译、没跑 go test / selftest**(协调方统一跑)。没装机,没看真机界面。
- **建议的验证次序**:
  1. `cd lyrimuse-engine && GOTOOLCHAIN=go1.24.4 go test ./lyricsagg/`(新文件 `subword.go`、`subword_test.go`、
     `featurepriority_test.go`);
  2. 引擎全量 `go test ./...`,带和不带 `-tags devtools`(`lyricsaggresolve_test.go`、`lyricsourceregistry_test.go` 改了);
  3. `swift build`,`lyrimuse-selftest -f aggregation-ui`,再跑本地化守卫和 `settings-search`(换了「歌词来源」卡的副标题、加了
     两条新文案),`python3 scripts/gen-feature-list.py --check`;
  4. 真机:找一首 AMLL 按音节切、Apple 也有的英文歌,打开「聚合来源」看「逐音节时间」一行和 AMLL 候选的「逐音节」标记,歌词窗口
     看填色是否按音节走、长音强调没变;悬浮歌词、菜单栏核对 §5 第 2 条(没有空格的相邻 token 别被当成两个词)。
- **编译时最可能出问题的地方**:`subword.go` 是新文件(400 行左右,纯 Go 标准库);`aggregate.go` 第 8b 步和 `orderFor` 闭包;
  `audioapply.go` 的 `withSyllableFeature` 改写;Swift `AggregationUITests.swift` 里新加的字典字面量和 `Kind` 比较。
- **还没做**:中文补字(§4.8);引擎 `lyricsaggcli.go` 的离线报表没加逐音节那一列;用 Cantilena 自己的缓存只读、只数结构地再看
  一遍各来源的切分分布(§7 风险 3)。
