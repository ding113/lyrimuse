# 歌词重写实施方案 v1

> 本文是实现时的唯一依据。Go 聚合服务和 Swift 歌词引擎两边，都按 §1 的 TTML 契约对接。
> 调研结论见 `README.md`，现状见 `00-baseline.md`，Apple Music 取证见 `01-apple-music-native.md`。
> 工作分支：`lyrics-rewrite`。

## 0. 已定决策（2026-11-29）

| 项 | 决定 |
|---|---|
| 渲染路线 | 窗口和悬浮窗**共用一个歌词引擎**。照 Apple Music 原生：**文字用 Core Animation**，层级照 Apple `LyricsX` 的 Line/Word/Syllable/Glyph；**背景用 Metal**。悬浮窗只画文字，不画 Metal 背景。 |
| 对标 | **macOS 版 Music**：文字引擎、背景、动效参数都以它为准。 |
| 参数 | 先取开源项目里最接近 AM 原生的一套，主要是 am-lyrics 的逆向常量，缺的用 AMLL、YouLy+、spicy、Lyricify 补齐；然后对照 macOS Music 的截图微调，越像越好。 |
| 聚合 | **不接第三方聚合服务**。自己写一个本地聚合服务，每首歌产出一份 TTML。 |
| 聚合规则 | 不给来源打分。先按时长剔除明显不是这首的，比对前一律繁转简（非中文歌保留原文），然后做逐词、逐字符对齐，把所有候选拉到同一条时间轴上。逐句、逐字、翻译、读音四项各自按固定优先级 **Apple Music > 网易云 > QQ > 汽水 > 酷狗** 从上往下取，最后合成一份包含全部特性的歌词。 |
| 来源差异 | 要处理：时间轴整体提前或滞后；有的源按字给时间、有的按词给；有的逐字数据覆盖不到每个字。 |
| 翻译 | 用文本匹配把各源的译文对到每一句；有多个来源时，按优先级取最优先的**一个**来源。 |
| 元数据 | 系统播放器给的歌手名、专辑名可能是另一种语言，比如英文名。身份判定不能因此误杀有效来源。 |

| 音频对齐（2026-11-29 定） | 方案一和方案二结合。① 实时：用前几句的人声起音估出整体偏移和漂移，平滑应用到后面的句子，只校正行级。② 异步：第一次完整播放结束后，后台对录下的音频做逐字精对齐，结果作为 `audio` 来源，**流式改写**本地缓存的 TTML。③ 兜底：模型结果和平台、搜索歌词的偏差小，以模型为准；偏差大，要丢掉其中一方，规则见下面。模型要选效果最好的：本地实测中、英文歌，参考公开评测集。 |

**音频与文本偏差的仲裁规则**（按行判定，初值待评测后调整）：

- **第一步，先定整体偏移**：音频是播放器母版的真实时间，所以整体偏移（也可以是分段偏移）以音频为准。先把文本时间整体搬到音频的时间轴上，再逐行比较剩下的局部偏差。不先做这一步的话，"文本整体晚了 1.2 秒"会被误判成"各文本来源互相印证、模型错了"。已实现：`lyricsagg/audio.go`。
- **偏差的定义**：一行内各音节开始时间与对应音节开始时间之差的中位数，同时看行首差。
- **偏差小**（中位数 ≤ 250ms，行首差 ≤ 400ms）：采用模型的逐字时间。
- **偏差大**（中位数 > 600ms，或行首差 > 1s），分三种情况：
  - 有 ≥2 个互相独立的文本来源彼此吻合（彼此偏差 ≤ 250ms），只有模型偏离：判模型错，这一行保留文本来源；
  - 文本来源之间本身不一致，而模型和其中一个吻合：保留模型；
  - 只有一个文本来源：模型置信度高（对齐得分 ≥ 阈值，且人声活动覆盖这一行）就保留模型，否则保留来源。
- **介于两者之间**：第一版按模型置信度二选一，置信度 ≥0.7 用模型，否则用文本；等评测数据出来后，再决定要不要改成按置信度加权混合。
- **正文变化**：模型是对着上一版正文对齐的。正文变了的行，不采用模型结果。
- **整首有超过 30% 的行判为模型错时**：整首不采用模型。这通常说明录到的不是同一版本，或者采集出了问题。

有一项我先替你定了，可以改：**时间基准**。聚合时，如果当前播放器自家的源在候选里、并且通过了一致性校验，就以它的时间轴为基准，因为它和正在播放的音频母版对得上；否则按固定优先级。开关是 `TimeBase = playerNative | priority`，默认 `playerNative`。

---

## 1. 数据契约：Lyrimuse TTML Profile v1

### 1.1 结构

```xml
<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal"
    xmlns:lm="https://github.com/Yudaotor/lyrimuse/ns/ttml/1"
    itunes:timing="Word" xml:lang="ja">
  <head>
    <metadata>
      <ttm:agent type="person" xml:id="v1"/>
      <ttm:agent type="person" xml:id="v2"/>
      <ttm:agent type="group" xml:id="v1000"/>
      <iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
        <translations>
          <translation type="subtitle" xml:lang="zh-Hans" lm:source="netease" lm:auto="false">
            <text for="L1">译文</text>
          </translation>
        </translations>
        <transliterations>
          <transliteration xml:lang="ja-Latn" lm:source="applemusic" lm:auto="false">
            <text for="L1"><span begin="0:12.345" end="0:12.800">ko</span><span begin="0:12.800" end="0:13.100">re</span></text>
          </transliteration>
        </transliterations>
        <songwriters><songwriter>作者</songwriter></songwriters>
      </iTunesMetadata>
      <lm:provenance pipeline="1" generated="2026-11-29T12:00:00Z" textSource="applemusic" timeBase="applemusic">
        <lm:feature name="lineTiming" source="applemusic" confidence="1"/>
        <lm:feature name="syllableTiming" source="applemusic" coverage="0.98"/>
        <lm:feature name="translation" lang="zh-Hans" source="netease" coverage="1"/>
        <lm:feature name="transliteration" lang="ja-Latn" source="applemusic" coverage="1"/>
        <lm:candidate source="netease" status="aligned" offsetMs="-120" lineMatch="0.97"/>
        <lm:candidate source="kugou" status="rejected" reason="duration"/>
      </lm:provenance>
    </metadata>
  </head>
  <body dur="3:45.000">
    <div begin="0:12.345" end="3:40.000">
      <p begin="0:12.345" end="0:15.000" itunes:key="L1" ttm:agent="v1">
        <span begin="0:12.345" end="0:12.800">Hel</span><span begin="0:12.800" end="0:13.100">lo</span> <span begin="0:13.200" end="0:13.900">world</span>
        <span ttm:role="x-bg"><span begin="0:14.000" end="0:14.400">(oh</span> <span begin="0:14.400" end="0:14.900">yeah)</span></span>
      </p>
      <p begin="0:16.000" end="0:19.000" itunes:key="L2" ttm:agent="v2" lm:sync="line">只有逐行时间的一句</p>
    </div>
  </body>
</tt>
```

### 1.2 规则

**时间**

- 写成 `m:ss.mmm`，满一小时写 `h:mm:ss.mmm`。全部是整曲绝对时间，毫秒取整。
- 解析侧同时接受 TTML 的 clock-time（`hh:mm:ss.fff`）和 offset-time（`12.345s`）。

**行**

- 每个 `<p>` 必须带 `itunes:key`，按出现顺序编号 `L1`、`L2`、…。AMLL 系的解析器会静默丢掉没有 key 的行。
- `begin`、`end` 必填。`end` 取以下各项的最大值：行本身声明的结束、行首、本行全部主唱和背景人声音节的结束。

**音节**

- 一个 `<span begin end>` 就是一个计时单元，可能是一个字、一个音节或一个词，保持来源给的粒度。
- 词与词之间的空格写成 span 之间的文本节点，span 内部不带首尾空白。
- 解析侧要兼容 span 内带尾随空格的写法：现有导出和部分来源就是这样。
- 只有逐行时间的一句：在纯逐行的文档里（`itunes:timing="Line"`），`<p>` 里直接写正文；在逐字文档里，整句写成**一个**覆盖整行的 span，并标 `lm:sync="line"`。原因是 AMLL 系的解析器会丢掉 `<p>` 里不计时的正文。我们自己的渲染器认 `lm:sync`，整行线性扫过，不触发长音强调。

**演唱者**

- 用 `ttm:agent` 引用 head 里声明的 agent。`type="group"` 表示合唱。
- **不再**把演唱者写成 "v1：" 这样的文字前缀。

**背景人声**

- 写成 `<p>` 内的 `<span ttm:role="x-bg">`，里面再嵌音节 span。
- 括号保留在文字里，比如 `(oh`、`yeah)`，渲染侧负责去掉首尾括号。

**译文、音译**

- 放在 `iTunesMetadata`，用 `for="Lx"` 对到行。
- 音译可以是纯文本，也可以是逐音节 span。
- `lm:source` 记录来源；`lm:auto="true"` 表示机器生成。

**出处**

- 写在 `lm:provenance`，只给调试和重合成用。渲染侧可以忽略。

**兼容**

- 解析侧还要接受 AMLL 内联方言：`<span ttm:role="x-translation" xml:lang>`、`<span ttm:role="x-roman">`，以及旧的 "v1：" 文字前缀。

### 1.3 落盘

- **当前版本**：`<数据目录>/lyrimuse-lyrics-ttml/<sha256(缓存 key) 前 32 位>.ttml`，每首歌一份。
- **原始候选**：`<数据目录>/lyrimuse-lyrics-candidates/<同上>.json`，供离线重合成。
- **索引**：`lyrimuse-lyrics-ttml-index.json`，记录 key、管线版本、生成时间和各项特性的来源。

第一阶段只由 CLI 和影子模式写入；App 端通过调试开关读取。

---

## 2. 本地聚合服务（Go：`lyrimuse-engine/lyricsagg/`）

### 2.1 位置与边界

- **新包 `lyricsagg`**：只放纯函数，不碰网络和缓存，可以独立测试。包括数据模型、归一化、对齐、择优、合成、TTML 读写。
- **`main` 包里的胶水代码**（`lyricsagg*.go`）：把现有各源的抓取结果 `lyricSourceResult`（LRC、YRC、tr、roma、bg，以及元数据）转成 `lyricsagg.Candidate`。繁转简通过注入函数复用现有的 OpenCC 表。
- **CLI**：
  - `lyrimuse-engine aggregate-lyrics -artist -title -album -duration [-player] [-out]`：联网收集全部来源，聚合后输出 TTML 和一份报告。
  - `lyrimuse-engine aggregate-lyrics -candidates <dir|file>`：离线读取候选，用于测试和重合成。
- **旧的打分选源完全不动**。新管线在影子模式下跑，跑稳之后再切换。

### 2.2 中间模型

```go
type Candidate struct {
    Source   string        // "applemusic" "netease" "qq" "soda" "kugou" "amll" "lrclib" ...
    Lines    []Line        // 主唱行
    BG       []Line        // 背景人声行，按时间归属到主唱行
    Trans    []TextTrack   // 译文，可以有多种语言
    Roma     []TextTrack   // 读音、音译
    Meta     CandidateMeta // 源报的歌名、歌手、专辑、时长、ISRC、songwriters
}
type Line struct {
    Start, End int        // 毫秒；End 为 0 表示未知
    Text       string
    Syl        []Syllable // 为空表示只有逐行时间
    Agent      string     // "v1" "v2" "v1000"，没有就留空
}
type Syllable struct{ Start, End int; Text string } // Text 可以是一个字、一个音节或一个词
type TextTrack struct {
    Lang  string
    Auto  bool
    Lines []TimedText // 各自带时间戳，对齐到本候选自己的行
}
```

### 2.3 流水线

```
收集 → 解析 → 清洗 → 时长过滤 → 比对归一化 → 共识聚类 → 选基准
     → 逐候选对齐（行 → 时间映射 → 字符）→ 按特性择优 → 合成 → 校验 → TTML
```

**1. 清洗**

- 去掉零时长的演唱者前缀行，并把它们记成 agent。
- 去掉署名、标题卡、"纯音乐，请欣赏"一类说明，以及假时间戳（比如全部为 0 或不单调）。
- 合并空白词条。
- 识别插在正文里的译文行：外文行和汉字行交替出现时，把汉字行拆出来作为译文。

**2. 时长过滤**（剔除明显不是这首的）

- 末句起点 > 曲长 + 5s，剔除。
- 源报的曲长和本地曲长都已知、且相差超过 max(5s, 12%)（与旧管线的 sourceDurationOff 同一口径）：这个来源的时间轴不用，正文照用。更小的版本差异交给时间映射里的分段偏移和斜率检查。
- 曲长未知时不按时长剔除。
- 末句远早于曲长（尾奏很长）**不剔除**。

**3. 比对归一化**（只用于比对，不改动要存的正文）

- 全角转半角，小写；去掉标点、符号和空白。
- 中文繁转简；片假名折叠成平假名。
- 去掉演唱者前缀，去掉背景人声的括号段。
- 保留一张"归一后下标 → 原文下标"的映射表。
- 判定方式：含假名的按日文处理，不做繁转简；只有汉字没有假名的按中文处理；其余不转换。

**4. 共识聚类**（代替打分）

- 候选两两比较全文的字符 bigram Dice 系数，阈值 0.5 以上连边。
- 主簇的选法：
  1. 最高优先级候选所在的簇，只要它有 ≥2 个成员，或者全场没有任何 ≥2 个成员的簇，就选它；
  2. 否则选最大的簇，同样大时比各簇的最高优先级。
- 主簇之外的候选标为 `rejected:outlier`。

**5. 选基准**

- **文本基准**：主簇里优先级最高的候选。它的原文就是最终的显示正文。
- **时间基准**：按 `TimeBase` 开关取：
  - `playerNative`：主簇里有播放器自家的源，就用它；
  - 否则用文本基准。

**6. 逐候选对齐**（每个候选都对到文本基准上）

- **行对齐**：在行序列上做单调动态规划。
  - 动作有：1:1 匹配、1:2 或 2:1 拆并、跳过一行。
  - 匹配代价 = 1 − 归一化文本的相似度，相似度用字符级 LCS / max(长度)。相似度 <0.5 时不能作为匹配。
  - 跳过代价是常数。
  - 对齐后的行对还要满足时间单调。重复的副歌用邻近匹配的偏移来消歧：两次文本相同的匹配，取时间上离邻居中位偏移最近的那个。
- **时间映射**：在配上的行首上计算 `offset = 基准起点 − 候选起点`。
  - 整体偏移取中位数。
  - 相邻行对的偏移跳变超过 3s 时切成分块，每块各取中位数。每块要有 ≥4 对匹配，不够的并入相邻块。
  - 偏差超过 4s 的行对视为离群，不参与估计。
  - 斜率检查：用 Theil–Sen 估计 `t_基准 = a + b·t_候选`；`|b − 1| > 1%` 时，这个候选的时间类特性全部不用。
  - 这一步解决"有的歌词偏早、有的偏晚"。
- **字符对齐**：在每一对匹配行内，对归一化字符序列做 Needleman–Wunsch，记分为相等 +2、不等 −1、空位 −1。得到"候选字符 → 基准字符"的映射。

**7. 音节投影与粒度处理**

- **投影**：候选的每个音节覆盖候选的 [cs, ce) 个字符，时间是 [ts, te)。经过时间映射和字符映射后，落到基准的 [bs, be) 个字符上。
- **基准行的音节切分**：
  - **默认沿用计时源的粒度**：按字给时间的，就是一字一个 span；按词给时间的，就是一词一个 span。
  - 切点要吸附到基准文本的词边界：拉丁文字不能切在词中间，除非计时源本来就是音节级。
  - 切点落在空格或标点上时，挪到相邻的字上。
- **一个 span 覆盖多个字**（中文按词给时间，或者有的字没有单独进度）：
  - 保持一个 span，不强行拆开，渲染侧在这个 span 里线性扫过。
  - 另外在 `lm:charTimes` 里按字宽分配出每个字的时间，给"逐字弹簧上浮"使用，见 §3.4。这是可选属性，格式是一串用逗号分隔的毫秒偏移。
- **有的字没有被任何音节覆盖**：前后邻居都有时间时，按字数在两者之间插值；在行首或行尾时，贴到相邻音节上。如果一行未覆盖的字超过 20%，这一行改用下一个有逐字的源；没有可用的源，就退回逐行。
- **按行混用来源**：顶层计时源缺的行，可以用下一个源补，前提是那个源这一行的投影残差 <300ms。每行在出处里记下用的是哪个源。

**8. 按特性择优**（固定优先级：applemusic > netease > qq > soda > kugou > amll > lrclib > 其余）

| 特性 | 采用条件 |
|---|---|
| 逐句时间 | 来自时间基准。没有时间基准就按优先级找第一个有逐行时间、并且已对齐的候选 |
| 逐字时间 | 覆盖 ≥90% 的基准行；行内单调；投影后的行首残差中位数 <300ms；音节都落在本行窗口内（允许超出 150ms）。缺的行按第 7 步补 |
| 译文 | 按优先级取**一个**来源。条件：目标语言（默认 `zh-Hans`）；覆盖 ≥50% 的基准行；不是照抄原文；人工译文优先于机器译文（`auto`）。同一来源有多种语言时，取最接近目标语言的那种 |
| 读音 | 按优先级取一个来源。条件：书写系统要对，日文用罗马音或假名，韩文用罗马字，粤语用粤拼，普通话用拼音；覆盖 ≥50%；逐音节的优先于逐行的 |
| 背景人声、演唱者 | 按优先级取第一个带这两项、并且对得上的来源。TTML 的 `x-bg` 和 `ttm:agent`、引擎从括号里拆出的背景轨、正文前缀标注的对唱都算 |
| 歌词作者 | 按优先级取 |

**译文怎么对到每一句**：

1. 先在**来源自己**的行上挂好译文：按时间戳相等，或者 ±150ms 内最近的一行。Apple 的译文按 key 挂。
2. 再沿用第 6 步的行对齐结果，转到基准行上。拆并的行，译文拼接起来。
3. 对不上的行留空，不跨来源补。

**9. 合成与校验**

- 时间单调；音节文字拼起来等于整行文字（去掉空白后比较）。
- 行结束时间 ≥ 行内最后一个音节的结束。
- 背景人声挂在它所属的主唱行下。
- 每个 `<p>` 都有 key，所有 agent 都在 head 里声明过。
- 校验不通过的特性回退到下一个来源，或者降级成逐行。

### 2.4 测试

- **单元测试**：`lyricsagg/*_test.go` 覆盖以下情况：
  - 偏早偏晚：整体平移、分块平移；
  - 按字和按词的粒度；
  - 覆盖不全；
  - 繁简混合；
  - 拆行、并行；
  - 副歌重复；
  - 多来源译文择优；
  - 跨语言歌手名；
  - TTML 往返。
- **本地语料**：
  - 用本机缓存里的歌曲清单，通过 CLI 联网抓取各源候选，存成候选 JSON。抓取串行、限速。
  - 之后都用离线模式跑聚合，输出 TTML 和一份 Markdown 报告，内容包括每首选了谁、偏移多少、覆盖多少、剔除了谁、为什么。
- **对照**：和旧管线的选择比较，用引擎现有的 `testdata/lyricsgolden`。

---

## 3. 歌词引擎（Swift）

### 3.1 位置与边界

- **纯模型、纯数学**放在 `LyrimuseCore/LyricsStage/`：TTML 解析、文档模型、时钟、排版数据、动效曲线、参数表。可以用 selftest 测。
- **视图层**放在 `lyrimuse/LyricsStage/`：CA 渲染器、Metal 背景、窗口和悬浮窗两个表面、调试入口。
- **不改动旧的歌词窗口和悬浮窗**。新表面用调试开关打开，逐步接管。

### 3.2 时钟

```
t_lyrics = 锚点外推（progress + 经过时间 × rate）+ 歌词偏移 − 输出设备延迟
```

- 输出设备延迟复用 `AudioOutputRoute.outputLatencySecs()`。
- **平滑追赶**：新锚点与外推值相差 <0.5s 时，用 τ=300ms 的低通慢慢追上；超过 0.5s，或发生 seek、换歌，就直接跳。
- **两条领先时钟**：
  - 高亮时钟 = t + 100ms；
  - 滚动时钟 = t + 预测提前量。预测提前量 = clamp(下一行起点 − 本行终点, 350, 500)ms。
- **驱动**：`NSView.displayLink(target:selector:)`，macOS 14 起可用。每帧对 (t, dt) 求值，dt 上限 50ms。没有动画、也没有在播放时停帧。

### 3.3 排版

- 用 Core Text 排版，按 grapheme 拆分，得到每个字形的位置和每个 span 的字形区间。
- 拉丁文字按词断行；CJK 可以在任意字间断，但遵守避头尾规则。窗口和悬浮窗都用均衡折行。
- 字号以 em 为单位定义，所有尺寸参数都乘以字号。
- 对齐：**窗口默认居左，悬浮窗默认居中**。对唱时，右侧演唱者在窗口里居右。

### 3.4 动效参数 v1（初值，之后用截图对比调整）

| 参数（对应 Apple 的属性名） | 初值 | 出处 |
|---|---|---|
| 逐字进度 `lineProgressionGradientFeather` | 整行一条扫线，软边 0.75em；超长的词最宽 1.2em；CJK 0.3em | am-lyrics |
| 进场 | 没有预填时，软边从词外整段滑入 | am-lyrics |
| 提前填 | 两词之间的间隙 ≤180ms 时，下一个词提前 80–240ms 开始填 | am-lyrics |
| 颜色 | 已唱 α1.0，未唱 α0.35（待截图定），非当前行见景深 | — |
| 抬升 `syllableLift` | 弹簧 m1、k14、c7（ω0 3.742、ζ 0.935），幅度 0.06em；唱完**保持**（待截图定） | am-lyrics、Lyrimuse 拟合 |
| 文字分流 | 含汉字或假名且 ≥2 字：**逐字弹簧上浮**（每字一条 14/7 弹簧，相邻错开 ≤50ms），不做放大和辉光。其他文字（含韩文），非背景人声、时长 ≥1000ms、≤7 字：**长音强调**。其余：整词弹簧上浮。RTL 不拆字 | am-lyrics |
| 长音强调 `emphasizingScaleRange` | 强度 `e = clamp(d − 1, 0, 1)`（d 以秒计）；包络 = rise(t) × (1 − rise(t − hold))；放大 1 + 0.1·e·包络；额外上浮 −0.04em·e·包络；横向散开 (i − (n−1)/2)·0.05em·e·包络；逐字错开 min(d/n × 0.35, 350ms) | am-lyrics、YouLy+ |
| 辉光 `glowRadius` / `glowRange` | 强度 g = 0.45·clamp((d − 1)/0.5, 0, 1)；字形模糊副本半径 0.3em；不透明度关键帧 0→0、15%→0.8g、30%→g、60%→0.3g、100%→0；时长 = 强调持续时间；CJK 为 0 | am-lyrics |
| 换行 `lineChangeSpringTimingParametersValues` | 行弹簧 m1、k100、c18（ω0 10、ζ 0.9）；从当前画出的位置和速度重新起弹；错开 min(4, 行距) × 50ms | am-lyrics（LyricsBlossom） |
| 滚动锚 `selectedLinePosition` | 窗口取 0.35，悬浮窗不滚动（待截图定） | 各家在 12%–40% 之间，取 macOS 观感的中间值 |
| 行高亮保持 | 下一句开始前保持高亮，前提是间隔 <7s；最后一行多保持 200ms | am-lyrics |
| 非当前行 `deselectedTransform` | 缩放 0.98，原点在左下（右侧演唱者在右下），过渡 0.5s | am-lyrics |
| 景深 `lineBlurEnabled` | 按距离 0/1/2/3/4 的不透明度：1 / 0.8 / 0.8 / 0.7 / 0.58，再远 0.46；模糊 0 / 0.035 / 0.05 / 0.06 / 0.07em；最多算 3–4 行 | am-lyrics |
| 退场行 | 不透明度 0.8，模糊较近，过渡时长 = 滚动时长 | am-lyrics |
| 用户手动滚动 | 全部行不透明度 0.8、不模糊，停 3s 后回到跟随 | am-lyrics、AM 日志 |
| 间奏 `instrumentalBreak*` | 间隔 ≥7s 才出（背景人声的尾巴也算）；三颗点；入场：淡入 160ms，放大 400ms easeOutExpo；退场：750ms 胀到 1.25，再 250ms 缩到 0.4 | am-lyrics、AMLL |
| 背景人声 `backgroundVocals*` | 0.6 倍字号，不透明度 0.6，只在当前行展开：translateY(±6px) 加 scale 0.96→1，展开 650ms、收起 450ms；主唱结束后背景人声还要唱 ≥800ms 时，延续到下一行上方 | am-lyrics |
| 对唱 `vocalGroupWidthCoefficient` | 换演唱者就换边，合唱不换；侧向留白 min(15% 列宽, 4em) | AMLL、Lyrimuse |
| 译文 `translation*` | 0.6 倍字号，不透明度 0.6，跟主句共用景深；显示和隐藏用弹簧 m1、k100、c18 | — |

### 3.5 CA 渲染结构

层级照 Apple 的 `SyncedLyricsLineLayer`：

```
LineLayer（整行：位置弹簧、缩放、不透明度、模糊滤镜）
├─ TextContainerLayer
│  ├─ WordLayer（整词抬升；长音强调时放大）
│  │  └─ SyllableLayer → GlyphLayer（逐字上浮、强调和辉光时才拆到字形）
│  └─ LineProgressGradientLayer（整行扫线遮罩：一层 CAGradientLayer 做 mask，平移它的位置）
├─ BackgroundVocalsLayer
└─ Translation / TransliterationLayer
```

**各效果的做法**

- **文字绘制**：用 Core Text 画进 `CALayer.contents`。每个 Word 或 Glyph 一张位图，在后台线程预先栅格化，按字号和缩放缓存。
- **扫线**：一行一个扫线 x(t)，由音节时间分段线性推出，在词间停住并带提前填。每帧更新渐变遮罩的位置。
- **抬升、强调、辉光**：每帧对弹簧闭式解求值，然后写入图层属性。写之前用 `CATransaction.setDisableActions(true)` 关掉隐式动画。
- **辉光**：用 vImage 生成字形剪影的模糊副本，作为一层"着色 + mask"的 layer 叠在字形下面，只对 opacity 做动画。
- **景深模糊**：用私有 `CAFilter gaussianBlur`（`filters.blur.inputRadius`），取不到时退回 `CIGaussianBlur`。这一路沿用现有实现。
- **驱动方式**：每帧求值写属性。这和 Apple 的 `LayerPropertyAnimator` 加 `CADisplayLink` 一致，不同于现有窗口"一次装好 CA 动画"的做法。

### 3.6 Metal 背景（只用于窗口）

- **宿主**：在 `CAMetalLayer` 上挂 `MTKView`。macOS 只有命令行工具、没有 `metal` 离线编译器，所以 MSL 源码在运行时用 `device.makeLibrary(source:)` 编译。
- **Uniform**：照 Music.app 的结构：`viewMatrix`、`time`、`textureTransitionMix`、`meshWarpTimeScale`、`saturation`、`whiteScrimAlpha`、`blackScrimAlpha`、`factorForDarkMode`、`factorForLightMode`、`floor`、`ceiling`，以及 `models[3]`（每个 `mtx` 加 `timeScale`）。
- **渲染步骤**：
  1. 在低分辨率离屏纹理（视图长边的 1/6–1/8）上画一张 aspect-fill 底图，再叠 3 个旋转模型：
     - 半边长 1.4 / 0.7 / 0.7；
     - 周期初值 240 / 140 / 180s（macOS，待录屏定；iOS 是 120/70/90）；
     - 第三层随第一层公转。
  2. 网格扭曲，`meshWarpTimeScale` 控制速度。初版用自写的低频正弦位移场，不搬 Lyricify 的网格数据，因为它可能源自 Apple。
  3. 两遍可分离高斯，覆盖率归一。σ 按 pt 定义，初值是视图宽度的约 0.11 倍。
  4. 调色：饱和 → 钳制 → 黑白遮罩 → 抖动 → 钳到 floor 到 ceiling。初值照 Lyricify iOS 版的调色链，再对 macOS 截图调。
  5. 按显示帧率合成。背景本身 30fps。
- **换封面**：新旧两张纹理在**模糊之前**按 `textureTransitionMix` 混合，0.6s easeInOut，旋转相位连续。过渡中途又换封面时，以当前混合结果为起点重新开始。
- **暂停、不可见、减弱动态效果**：时间冻结，只保留最后一帧。

### 3.7 两个表面

**窗口**

- 新开一个调试窗口 `LyricsStageWindow`，用 `debug/stage-window?ttml=<path>&time=<秒>&paused=1` 打开。
- 正常模式下跟随当前播放和当前歌词。在聚合 TTML 接入之前，先把现有的 `SyncedLyricLine` 转成文档模型，作为过渡数据源。

**悬浮窗**

- 新开一个 `LyricsStageOverlay`：透明 `NSPanel`，跟现有悬浮窗一样置顶，可以点穿。
- 默认居中，1–3 行：当前句，加译文或下一句，再加读音。
- 没有卡片，改用**弥散阴影**：
  1. 每一行的字形剪影离屏画一份；
  2. 用 vImage 做两层模糊：贴字的一层 σ≈0.15em、α0.5，大范围的一层 σ≈0.55em、α0.3；
  3. 两层颜色都是文字颜色的反色或可配置的暗色，垫在文字下面。
- 辉光用加色混合，在暗晕上始终看得见。
- 对唱：两人分左右；译文放在主句下面。

**可读性要求**（2026-11-29 补充，验收标准）：

- **最重要**：在纯黑、纯白、中灰、高饱和渐变、杂乱照片和真实桌面上都能读清，而且存在感尽可能低。
  - 不要深色卡片、大块黑底或粗边。
  - 默认用浅色字，配两层跟随字形的柔和暗晕：
    - 贴字的一层：约 0.08–0.15em，低透明度，相当于一圈柔边；
    - 大范围的一层：约 0.4–0.7em，透明度更低。
  - 黑底上暗晕应当几乎看不见。
  - 默认不描边。只有暗晕单独通不过可读性测试时，才提供描边选项。
- **自适应模式**（开关，默认关，需要屏幕录制权限）：
  - 约每秒 2 次低频采样悬浮窗背后的区域，排除自己的窗口，计算亮度均值和局部方差，据此调整暗晕强度；
  - 遇到很亮、很均匀的背景时，可以切成深色字配亮晕。
- **小字号**：靠字重和字距提升可读性，不靠描边。低于阈值字号时字重升一档（中文用苹方 Semibold，拉丁字母用 SF Semibold），字距略微加大。
- **版面**：
  - 居中；
  - 译文、下一句、换句动画都走和窗口同一条 Core Animation 管线；
  - 最大宽度、字号、行距、译文和预览的缩放、边距（含暗晕外延）都进参数表，面板随内容缩放并保持居中。
- **测试台** `debug/stage-overlay-bench`：
  - 把悬浮窗依次叠在上面几类背景上，每种背景截一张图；
  - 计算字形边缘的对比度，例如 WCAG 对比度或第 10 百分位的边缘对比度；
  - 以"每种背景都通过的最小暗晕透明度"作为默认值。

**调试**

- `debug/stage-snapshot?window=stage|overlay`：沿用现有的 `debug/snapshot` 机制。
- 要看模糊、毛玻璃等真实合成效果时，用 `screencapture -l <窗口号>`，窗口号从调试状态里取。

---

## 4. 截图对比流程（对标 macOS Music）

1. 在 Music.app 里播放同一首歌，打开歌词视图，用 AppleScript 定到某一秒并暂停；用 `screencapture -l` 截 Music 的窗口。这一步需要给终端授予屏幕录制权限。
2. 用 `debug/stage-window` 打开新歌词窗口，载入这首歌的聚合 TTML，定到同一秒，窗口尺寸与 Music 相同；截图。
3. 两张图左右拼接，逐项对照：字号、行距、锚点位置、扫线软边、未唱透明度、景深、背景饱和度和亮度。
4. 动效参数（弹簧、错开、辉光）用连拍对照：两边各自间隔 1/30s 连续截 1–2s。
5. 每轮调整都要记录：参数名、旧值、新值、依据的截图。

---

## 5. 里程碑

| # | 内容 | 验收 |
|---|---|---|
| M1 | `lyricsagg` 包：模型、归一化、对齐、择优、合成、TTML 读写，加单元测试；CLI 离线模式 | `go test ./lyricsagg/` 全绿；对本地语料能产出 TTML 和报告 |
| M2 | CLI 联网收集各源候选，建本地语料 | 语料 JSON 加报告 |
| M3 | Swift：TTML 解析、文档模型、时钟、动效曲线（Core，带 selftest） | selftest 全绿 |
| M4 | Swift：CA 文字渲染器加窗口表面（调试入口） | 能载入 TTML、定到任意时刻截图 |
| M5 | Swift：Metal 背景 | 截图里背景与 Music 接近 |
| M6 | Swift：悬浮窗表面加弥散阴影 | 在白底、黑底、花底上截图都清楚可读 |
| M7 | 截图对比调参（多轮） | 对比报告 |
| M8 | 接入 App：聚合结果写缓存，新表面跟随播放，设置开关 | 可以日常使用 |


> 边缘情况的统一规则与实现状态见 `03-edge-cases.md`；Fork 身份、签名与打包见 `05-fork-identity.md`。
