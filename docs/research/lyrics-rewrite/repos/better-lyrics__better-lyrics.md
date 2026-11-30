# better-lyrics/better-lyrics 研究笔记

> 依据：浅克隆静态阅读，没有运行扩展、npm 或任何 provider API。
> 标注：**[码]** = 已在源码中核实；**[文]** = 来自仓库内文档（`STYLING.md` / `STYLING-SKILL.md`），描述的是外部渲染器的行为，代码不在本仓库；**[推]** = 推断；**[未]** = 无法确定。
> permalink 前缀：`https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/`。

---

## 1. 基本信息

| 项 | 内容 |
|---|---|
| URL | https://github.com/better-lyrics/better-lyrics |
| SHA | `a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f` |
| 最近提交 | 2026-11-28 19:48 −0800，"chore(deps): bump @braccato/core to 2.0.0-beta.13"（浅克隆只有一个提交） |
| 许可证 | GPL-3.0（`LICENSE`、`package.json`），readme 额外要求署名原作者或 Better Lyrics |
| 渲染器许可证 | **渲染、高亮和解析都在独立仓库 braccato**，以 `@braccato/core 2.0.0-beta.13`、`@braccato/highlight 0.3.2`、`@braccato/parsers 0.4.3` 精确钉版引入（`package.json`）。lockfile 标注三者都是 **MIT**（`package-lock.json:1012-1038`）[码]。本仓库没有它们的源码 |
| 技术栈 | TypeScript，extension.js（rspack）构建的 MV3 扩展；渲染器是 **WebGL2 + WebAssembly 画在 canvas 上**（`src/modules/ui/lyricsRenderer.ts:42-81`、`src/modules/ui/webglRendererWasm.ts`） |
| 规模 | `src` + `public` 约 6.2 万行，大部分是 UI（设置、主题商店、Unison 社区页、画中画、卡拉 OK）。歌词核心（providers、选择、解析接入）约 3 千行 |
| 定位 | YouTube Music 专用：多源时间同步歌词、翻译和罗马音、全屏、主题市场、Unison 社区歌词库、画中画浮窗、MV 卡拉 OK 字幕 |

**许可证对 GPL-3.0 移植的含义**

- 扩展本体和 Lyrimuse 同为 GPL-3.0，代码可以直接移植，保留版权声明和署名即可。
- braccato 是 MIT，更宽松，但源码不在本次克隆里。要研究真正的渲染实现，需要另外拉 `github.com/better-lyrics/braccato` [未]。

---

## 2. 渲染管线

> 渲染器本体（`@braccato/core`）不在仓库里。以下"效果参数"取自仓库内的主题文档 `STYLING.md` 和 `STYLING-SKILL.md`。文档写明"渲染器自己计时每个效果，视觉数值来自 CSS 变量"（`STYLING.md:211`），所以这些默认值就是渲染器的参数 [文]。

### 2.1 架构

```
public/earlyInject.js（MAIN world，document_start）：劫持 fetch，嗅探 /youtubei/v1/next、/browse
public/script.js（MAIN world）：每 1s 或在视频状态事件时发 "blyrics-send-player-time" 快照
        │
src/modules/ui/observer.ts：20ms 定时器 → mainView.tick(currentTime)
        │
src/modules/lyrics/lyrics.ts：createLyrics → providers（SSE 流）→ selection → processLyrics
        │
src/modules/ui/lyricsRenderer.ts：createLyricsView() → braccato createLyricsRenderer（WebGL2 + wasm）
        ├─ 主视图（侧栏 / 全屏）
        ├─ 画中画浮窗（Document PiP，src/modules/ui/pictureInPicture/*）
        └─ 卡拉 OK 舞台（layout: "stage"，src/modules/karaoke/*）
```

- **同一个渲染器服务三种展示面**：主视图、画中画浮窗、MV 字幕。每个视图各自建一个渲染器实例，从同一份 `ParsedLyrics` 构建（`lyrics.ts:93-114`）[码]。这正是 Lyrimuse"统一管线"想要的形态。
- **排版靠浏览器**：在隐藏的 DOM 副本里按正常块和行内文字排版，由浏览器在自然空白处折行，渲染器再把这份排版画到 canvas 上（`STYLING.md:588`）[文]。所以 CSS 只能改变量和布局，`opacity`、`filter`、`transform` 都不起作用。
- **硬件要求**：没有 WebGL2 时不降级，直接显示"打开硬件加速"的提示（`lyricsRenderer.ts:94-141`）[码]。

### 2.2 帧循环与时钟 [码]

- **快照**：注入脚本每 1000ms，以及视频状态变化时，发一次快照 `{currentTime, browserTime: Date.now(), playing, playbackRate}`（`public/script.js:12`、`:74-92`）。
- **外推**：content script 按 `latestPlayerTime + (Date.now() − snapshotTime) × rate` 外推，结果夹在曲长以内（`observer.ts:62-80`）。
- **驱动**：每 **20ms** 用 setTimeout 调一次 `mainView.tick()`，不挂常驻 rAF（`observer.ts:54`、`:83-96`）。注释说明动画在合成器上跑，常驻 rAF 只会每帧白算样式。
- **时间偏移**（`STYLING.md:269-271`）[文]：
  - 逐行歌词 +0.115s，逐字歌词 +0.150s，即高亮提前；
  - 滚动另外再提前 0.5s（`--blyrics-scroll-timing-offset`）；
  - 画中画窗口里滚动提前量默认为 0（`STYLING.md:464`）。

### 2.3 排版与分词（CJK）[文]

- **分组**：同一个词的音节放在 `.blyrics-word-group` 里，作为不可断的 inline-block。
- **含 RTL 的行**：标成 `.blyrics-bidi-sensitive`，词组改成 `display: contents`，交给浏览器的双向算法排序（`STYLING.md:1123-1143`）。
- **超长词**：超过 `2 × blyrics-long-word-wrap-threshold`（默认 10，即 >20 字符）时，每 10 个字符插一个 `<wbr>`，允许词内折行，这类词不做 wobble（`STYLING.md:720-730`）。
- **CJK 字体**：`--noto-sans-universal` 在每个元素的 `lang` 边界选日、韩、简中、台、港的 Noto 子集（`STYLING.md:199`）。
- **未知**：CJK 是否拆字、是否给逐字分配时间，在 braccato 内部 [未]。
- **文字判定**（`src/modules/lyrics/nonLatinScript.ts:28-46`）[码]：把西里尔、希腊字母"冒充拉丁"的花体字当作拉丁处理，按词、行、整首三级比较拉丁字母与这类字母的多寡来判断，用于决定要不要请求罗马音。

### 2.4 逐效果实现与默认常量（[文]，`STYLING.md:209-334`、`STYLING-SKILL.md:76-169`）

**逐字填色（swipe）**

| 参数 | 值 |
|---|---|
| 起始时刻 | `wordStart − 0.1 × wordDur`（`blyrics-swipe-lead-ratio`） |
| 持续时间 | `1.6 × wordDur`（`blyrics-swipe-duration-ratio`） |
| 亮边行程 | 从词宽 −0.2 处到 1.4 处 |
| 软边宽 | `end-to − start-to = 0.1 × 词宽` |
| 缓动 | linear |

- 按上面的默认值，亮边正好在 `wordStart + wordDur` 走到词尾，剩下 0.5 × wordDur 是软边拖过词尾的尾巴（`STYLING.md:805-816`）。
- 逐字歌词的词在 `wordStart` 立即可见（不做淡入）；逐行歌词按词依次淡入，间隔 50ms（`blyrics-line-synced-animation-delay`），淡入 0.33s、淡出 0.5s。
- 未唱色 α 0.3（`--blyrics-inactive-opacity`），已唱色 α 1。
- 可选：已唱的词在本行仍活动时降到 `--blyrics-word-past-opacity`（默认 1，即不降）。

**辉光**

- 发光层是"亮边后面字形的模糊"，halo 半径 0.8rem，用 `text-shadow` 实现。
- 时长 `max(1.2 × wordDur, 1.2s)`，ease 缓动；淡出时由 0.4 倍半径的第二层 halo 接手。
- `blyrics-long-word-threshold = 1500ms`：超过的词带 `data-long-word`，主题可以单独给它们调亮辉光色（`STYLING.md:742-756`）。

**抬升**

- **默认没有"AM 抬升"**：`--blyrics-word-rest-transform` 默认 none；文档给的 AM 示例值是 `translateY(3px)`，词在开唱时用 `自身时长 + 0.2s` 升起（`STYLING-SKILL.md:204-217`）。
- **默认开启的是实验性的 letter wave**：逐字母浮起，波峰 −0.05em、静止 −0.02em，0.9s，上升 ease-in-out、回落 ease-out；长词在波峰处逐字母放大 1.11。
- **word wobble**：1s 内 `translateX(0.05em) scaleX(1.025)`，在 12.5% 处达峰、75% 处回落。

**行缩放**

- 非活动行 0.95，活动行 1，`0.166s ease`，以 `text-align` 所在的一侧为原点。

**滚动（glide）**

- **机制**：每一行"从上一次画的位置滑到新位置"，各自有自己的时长和缓动，**重叠的滑动可以叠加**。和 Lyrimuse 的 additive 思路一致。
- **默认缓动**：`cubic-bezier(0.86, 0, 0.2, 1)`，**慢起步、慢收尾的 ease-in-out，不是弹簧**。
- **逐行时长公式**（i = 与活动行相隔的行数，按方向分侧）：
  - 落后的一侧（below）：`750ms + ln(i+2) × 80ms + (i+1) × 20ms`，即 i=0 约 825ms、i=1 约 878ms、i=2 约 921ms、i=4 约 993ms；
  - 领先的一侧（above）：`750ms + min(i, 6) × 20ms`，即 770–870ms。
  - 也就是说，**错开靠"时长递增"，不靠"起步延迟"**：所有行同时起步，越远的越晚到。
- **其他**：滚动锚 `blyrics-target-scroll-pos-ratio = 0.37`（与 Lyrimuse 的 37% 相同）；`blyrics-early-scroll-consider-s = 0.54s`，这个窗口内即将开始的行会合并成一次滚动；`blyrics-lyric-ending-threshold-s = 0.5`。

**景深**

- 按与"上一次滚动跟随的行"之间的行数取值，曲线不对称：
  - 后面的行（还没唱）：opacity `1 0.88 0.72 0.52 0.28 0`，blur `0 1.125px 2.5px 4.125px 6px`；
  - 前面的行（唱过）：opacity `1 0.4`，blur 未给默认值 [文]。
- 换算：字号 3rem ≈ 48px 时，blur 约 0.023 / 0.052 / 0.086 / 0.125em [推]。
- 还可以按距离设 saturate 和 brightness 列表。
- 这些效果在活动行滑动期间，沿用它的时长和缓动迁移到下一行；用户滚动时淡出（`STYLING-SKILL.md:163-175`）。

**背景**（`public/css/ytmusic/general.css:2-16`）[码]

- 封面整张铺满，`filter: saturate(2) brightness(25%) blur(100px)`，`transform: scale(1.2)`。
- **静态，不动、不转**。换歌直接替换 `--blyrics-background-img`（`src/modules/ui/dom.ts:1469-1476`），**没有交叉淡入**。
- 换图顺序：先用小缩略图顶上，高清图预载完成后再直接换掉（`dom.ts:1517-1554`）。

**间奏**

- braccato 解析器把 >5000ms 的空白填成 `isInstrumental` 行（`src/modules/lyrics/segmentMap.ts:4-8`）[码]。
- 图标默认是"音符"：从底部被波浪液面填满并发光，填色淡入 150ms，液面每圈 1.25s；可以改成 `dots`（"Apple Music's three dots, lit one after another"）或任意字符串。
- 可选 pulse：放大到 `--blyrics-instrumental-pulse-scale`（默认 1，即不放大），每次 1.5s；可设 idle 透明度（`STYLING.md:1373-1463`）[文]。

**对唱、背景人声、译文、罗马音**

- **对唱**：按 `data-agent` 决定对齐，v1 左、v2/v3 右、v1000（合唱）居中（`STYLING.md:1145-1165`）[文]。
- **背景人声**：放在主行下方的 `.blyrics-background-line`（`STYLING.md:597`、`:671`）[文]。
- **译文**：2rem、weight 600、α 0.6，`margin-top: 8px`。
- **罗马音**：字号为译文的 1/1.25，带 `rgba(255,255,255,0.05)` 的圆角底框，可以逐字计时（`STYLING.md:1318-1371`）[文]。
- **卡拉 OK 舞台**（MV 全屏字幕）：一次一行，**放在模糊底板上**（`backdrop-filter`，padding 0.18 / 0.55em，圆角 0.46em）；两块底板交替淡入淡出；有对唱时 v1 左、v2/v3 右、单人居中；舞台里行缩放强制为 1（`STYLING.md:1818-1936`）[文]。
- **画中画浮窗**：换源时逐行"上浮显现"，500ms，行间隔 40ms，上移 12px，模糊 3px，`cubic-bezier(.22, 1, .36, 1)`（`STYLING.md:484-503`）[文]。

**交互、性能**

- 点击行跳转并恢复自动滚动（`lyrics.ts:59-63`）[码]；悬停样式通过 `--blyrics-line-hover-*` 设置（`STYLING-SKILL.md:183-202`）[文]。
- 播放器栏的毛玻璃在背景模糊为默认 100px 时关掉：注释说截图对比没有像素差，但 Chromium 每帧会重算这层模糊，240Hz 下约占歌词面板 GPU 时间的四分之一（`general.css:53-61`）[码]。
- 改用 20ms 定时器、不用常驻 rAF（见 §2.2）。

---

## 3. 歌词解析与处理

### 3.1 格式与解析 [码]

- **入口**：解析全在 `@braccato/parsers`（MIT，不在仓库）。可见的调用有：
  - `parseTTMLContent(ttml, {songDurationMs})` → `{lyrics, isWordSynced, language}`（`providers/ttmlSource.ts:36-38`）；
  - `parseLRC(text, durationMs)`；
  - `parseQRC(text, durationMs, {title, artist})`（`providers/unified.ts:543`），QQ 的 QRC 逐字格式；
  - `PlainParser.parse`；
  - `LRCParser.metadata(...)` / `QRCParser.metadata(...)` / `TTMLParser.metadata(...)` 取 songwriters。
- **QRC 解析为什么要传 title、artist**：多半是为了剔除开头的"歌名 - 歌手"署名行 [推]。

### 3.2 内部数据模型（`src/modules/lyrics/providers/shared.ts:56-100`）[码]

```
LyricSourceResult = { lyrics: Lyric[] | null, language?, source, sourceHref, musicVideoSynced?, cacheAllowed?,
                      album?, artist?, song?, duration?, songwriters?, unisonData?, contributors? }
Lyric     = { startTimeMs, words, durationMs, key?, parts?: LyricPart[], agent?,
              translations?: {lang: text}, translation?: {text, lang}（旧字段）, romanization?, timedRomanization?: LyricPart[], isInstrumental? }
LyricPart = { startTimeMs, words, durationMs, isBackground?, explicit? }
```

- 每个 provider 结果带一个 `syncType` 档位：syllable / word / line / unsynced（`core/constants.ts:461-500`）。
- 同一个上游源按 sync 档拆成多个 key，例如 `unison-richsynced`、`unison-wordsynced`、`unison-synced`、`unison-plain`。

### 3.3 时间轴修正 [码]

- **MV 和音频版的时间映射**：YTM 的播放队列给同一首歌的 MV 和音频配了"counterpart"及 `segmentMap`（若干段 `{primaryStartMs, counterpartStartMs, durationMs}`）。嗅探器读出这份映射并生成反向映射（`requestSniffer/requestSniffer.ts:417-470`）。
- **重定时**（`retimeToSegmentMap`，`segmentMap.ts:61-112`）：
  - 每行取自己起点所在段的偏移，整行（含 parts、timedRomanization）一起平移，不会跨段拆开；
  - 平移后空出的静音 >5000ms 时，插入 instrumental 行；已有的 instrumental 行拉伸或裁剪到邻行；
  - 片尾补到当前版本的时长。
- **MV 换成音频版取词**：播放的是 MV 且存在音频 counterpart 时，换用音频版的 videoId 去取歌词，再按 segmentMap 映射回 MV 时间轴（`lyrics.ts:285-290`、`:388-412`）。
- **YouTube 字幕**：去掉首尾音符，全大写时转成句首大写；只用人工字幕，不用 auto-generated（`providers/ytCaptions.ts`）。

### 3.4 来源、优先级、选择、合并 [码]

**来源**：作者自建的后端 `lyrics.api.dacubeking.com`（"Cubey"）用 **SSE 流**一次推回多个 provider 的结果（`providers/unified.ts:315-618`）。

| provider（流事件） | key | 格式 | 推断的上游 |
|---|---|---|---|
| `golyrics` | `bLyrics-richsynced` / `bLyrics-synced` | TTML | Better Lyrics 自有 TTML 库，readme 标为 Syllable，内容来源 [未] |
| `binimum` | `binimum-*` | TTML | BiniLyrics（binimum.org，am-lyrics 作者的库） |
| `spicy` | `spicy-*` | TTML | Spicy Lyrics（Spotify 社区） |
| `qq` | `portato-richsynced` | QRC | **QQ 音乐**（"Portato"） |
| `kugou` | `legato-synced` | LRC | **酷狗**（"Legato"），只取逐行 |
| `lrclib` | `lrclib-synced` / `lrclib-plain` | LRC / 纯文本 | LRCLIB |
| `unison` | `unison-*` | ttml / lrc / plain | Unison 社区库，**按 YouTube videoId 精确匹配**（`unison.ts:339`、`:373-419`） |
| — | `yt-captions` | json3 | YouTube 人工字幕 |
| — | `yt-lyrics` | 纯文本 | YTM 自带歌词（LyricFind 等），从嗅探的 browse 响应里取 |

- **请求参数**：`videoId, song, artist, duration, album, alwaysFetchMetadata`，另外从 `audioTrackData` 里深度搜索 ISRC（`unified.ts:240-275`、`:325-343`）。
- **鉴权**：Turnstile 换 JWT，到期前 1h 后台续期，403 时重试一次；整个流 20s 超时。
- **没有**：网易云、Apple Music 官方接口、Musixmatch、汽水。

**默认优先级**（`constants.ts:461-497`）：按同步档位交错排列。

1. Better Lyrics 逐音节
2. Unison 逐音节
3. Spicy 逐音节
4. BiniLyrics 逐音节
5. Unison 逐词
6. Portato（QQ）逐词
7. Better Lyrics 逐行
8. Unison 逐行
9. Spicy 逐行
10. YouTube 字幕
11. BiniLyrics 逐行
12. LRCLIB 逐行
13. Legato（酷狗）逐行
14. YouTube 纯文本
15. Unison 纯文本
16. LRCLIB 纯文本

- 用户可以在设置里拖动排序或关闭。新版本新增的 key 插到它在默认序里前驱或后继的位置（`providerList.ts:3-25`）。

**选择状态机**（`selection.ts:33-105`）

- 每个 provider 上报 pending / displayable / rejected 三种裁决之一。
- 显示"最靠前的 displayable"：前面已经没有 pending 时立即显示，否则等 **150ms 静默期**（`LYRICS_SELECTION_QUIET_MS`）让一批结果到齐。
- 已经显示之后，更靠前的结果到达就**原位替换**（upgrade），更靠后的忽略。

**校验和否决**（`lyrics.ts:451-517`）

- **对照 YouTube 自带歌词**：除 Unison 和 YT 自身外，每个结果显示后再拿去和 YTM 自带歌词文本比较，用 bigram Dice 相似度（`lyricParseUtils.ts:11-32`），**低于 0.5 就撤回**，换下一个（`sourceAgreement.ts:12-16`）。
- **多数派复活**：没有任何源和 YTM 文本匹配时，判定可能是 YTM 自带歌词本身错了或被截断。此时如果**至少两个、且超过半数的不同上游**互相匹配（同一上游的多个 key 只算一票），就把它们重新放行（`sourceAgreement.ts:25-44`）。
- 可选：只有一行 "[Instrumental Only]" 的结果当作没有歌词（`lyrics.ts:65-68`）。

**其他规则**

- **provider pin**：用户手选的源按 videoId 持久化。Unison 排在 pin 之前、且 Unison 换了新版本（lyricsId 不同）时，pin 让位给 Unison；用户投了反对票的 Unison 版本不再 pin（`providerPin.ts:28-70`、`lyrics.ts:161-184`）。
- **跨 provider 合并：没有。** 只选一个 provider，不做逐行、逐字或译文的跨源拼接 [码]。

### 3.5 元数据匹配（含跨语言）[码]

- **元数据来源**：页面劫持 fetch，从 `/next` 响应的播放队列里读每首歌的标题、歌手、专辑、时长、counterpart 和 segmentMap（`requestSniffer.ts:263-500`）。
- **跨语言处理**（`public/earlyInject.js:102-130`、`:221-234`）：
  - 页面语言不是英文（`hl ≠ en`）时，**用同样的鉴权重发一次 `hl=en` 的 `/next`**，取"规范（英文）"的歌手名和专辑名用于查词；
  - 原语言的标题和署名只留作显示（`requestSniffer.ts:70-107`）。
  - 方向和 Lyrimuse 的问题正好相反：它把查询统一成英文名，交给后端去匹配。
- **服务器规范化**：后端流里的 `metadata` 事件会返回规范的 song、artist、album、duration，客户端用它覆盖本地参数（`lyrics.ts:361-382`、`unified.ts:460-479`）。后端如何匹配看不到 [未]。
- **本地只做轻量清洗**：`song.trim()`，歌手 `", & "` 换成 `", "`（`lyrics.ts:74-76`）。客户端没有标题版本词处理，也没有时长过滤。

### 3.6 缓存 [码]

- **存储**：`chrome.storage.local` 瞬态存储，带 TTL，用 fflate 压缩（`core/storage.ts:154-191`）。
- **键与有效期**：
  - 键 `blyrics_<videoId>_<providerKey>`，版本 `2.2.0`；
  - 正结果 7 天，"该源没有"的负结果 30 分钟；Unison 负结果 5 分钟，30s 内复核过的不重查（`constants.ts:230-238`、`shared.ts:196-224`）。
- **不缓存**：`cacheAllowed: false` 的结果，即纯文本和 Unison。Unison 单独维护每首歌一条记录，并在后台复核（`unison.ts`）。
- **预取**：提前预取下一首（`lyrics.ts:590-672`）。

### 3.7 译文与罗马音来源 [码]

- **译文**（`injectLyrics.ts:278-455`）：
  1. 先用歌词自带的 `translations{lang}`，用 `findBestLanguageMatch` 挑语言；
  2. 再查内存缓存；
  3. 再批量请求 Unison `/translate`，服务器端一次同时返回译文和罗马音（`translation.ts:61-117`）；
  4. 最后用 Google gtx 接口（`constants.ts:117-122`）。
- **罗马音**：歌词自带的 `romanization` / `timedRomanization` → 缓存 → Unison → Google `dt=rm`（`tl=<lang>-Latn`）。
- **语言判定**：xml:lang 和文字判定冲突时，不信 xml:lang（注释说制作工具会给每个文件盖默认语言，`injectLyrics.ts:304-307`）。

---

## 4. 与 Apple Music 原生的接近程度

**证据**：滚动锚 0.37 与 Lyrimuse 实测相同；景深曲线下方亮、上方暗，并且按距离递减；可选"AM 三点"间奏；文档把 `translateY(3px)` 称为"the Apple Music lift"。

**与 Lyrimuse 基准的对照**

| 项 | 基准 | better-lyrics 默认 | 判断 |
|---|---|---|---|
| 抬升 | 弹簧 ω=3.65、ζ=0.9，0.06em | 默认没有；letter wave 是 −0.05em 波峰、−0.02em 静止，0.9s ease | 不同：AM 是整词或逐字的弹簧抬升，这里是逐字母的波浪 |
| 长音 | 2–7 字母、≥1s，逐字形放大、辉光、上浮 | ≥1.5s 的词只标记；letter wave 波峰放大 1.11；辉光是 halo | 部分接近 |
| 滚动 | 逐行弹簧，response 0.62 / ζ 0.84，延迟错开 50ms / 3em | 全部同时起步，ease-in-out 曲线，750–1000ms，靠时长递增错开 | **不同**：AM 是弹簧（快起步、轻微超调），这里是缓起缓停 |
| 景深 | 下方 0.56→0.34，上方 0.36→0.22，模糊随距离增大 | 下方 0.88→0，上方 0.4；模糊 1.1→6px | 形状接近（不对称），数值偏亮 |
| 背景 | 三层慢转色块 + 强模糊 + 压色 | 静态封面 `blur(100px) saturate(2) brightness(25%)` | 差距大 |
| 填色 | 软边每侧 8% 词宽 | 软边 0.1 词宽，起点提前 0.1×dur，时长 1.6×dur | 接近 |

**评分：3 / 5**

- 加分：WebGL canvas 渲染器能做到 DOM 做不到的事（统一的模糊、辉光、叠加 glide），滚动锚和景深的思路都对。
- 扣分：默认滚动曲线不是弹簧；默认没有 AM 式抬升；背景是静态的；很多效果偏向"自成一派"，而不是对齐 AM。

---

## 5. 与 Lyrimuse 现有管线的对比

### 5.1 渲染

| 环节 | Lyrimuse | better-lyrics |
|---|---|---|
| 渲染技术 | Core Animation 图层，CA 动画一次装好 | 一个 WebGL2 canvas + wasm 计时；用隐藏 DOM 做排版 |
| 统一管线 | 窗口和悬浮窗各一套 | **同一渲染器服务侧栏、全屏、画中画浮窗和卡拉 OK 舞台**，用 `layout` 区分 |
| 时钟 | 锚点外推，下一变化时刻 Timer | 1s 快照外推，20ms 固定 tick |
| 滚动 | 先落位，再逐行弹簧，按距离延迟 | 叠加 glide，按距离增加时长 |
| 背景 | 三层慢转 + 交叉淡入 | 静态模糊封面 |
| 浮窗可读性 | Material 卡片 / 描边 | MV 字幕用模糊底板；画中画沿用主视图样式 |

### 5.2 聚合

| 步骤 | Lyrimuse | better-lyrics |
|---|---|---|
| 扇出 | 客户端直连 16 源 | **服务器一次 SSE 推回 7 个上游**，客户端另取 YT 字幕和 YT 自带歌词 |
| 优先级 | 打分，无静态源偏好 | **完全静态的源序（按同步档位交错）**，没有打分 |
| 校验 | 时长、标题、版本词等硬拒和扣分 | **对照 YTM 自带歌词的文本相似度 ≥0.5**，不过时再看多数派 |
| 共识 | 正文 3-gram 相似度 ≥0.55 的独立家族计数，最多 +250 | 只在所有源都和 YTM 不符时，用"≥2 且过半的独立上游互相一致"来复活 |
| 跨语言 | 别名、三角校验、繁转简搜索词 | 重发 `hl=en` 请求拿英文名 + 服务器返回规范元数据 |
| MV 时间轴 | — | YTM segmentMap 重定时 + 插 instrumental 行 |
| 合并 | 不合并 | 不合并 |
| 缓存 | 永久 + 版本重评 | 7 天 TTL，按 videoId 和 provider 分键 |

---

## 6. 可移植性

| 项 | 目标 | 价值 | 工作量 | 备注 |
|---|---|---|---|---|
| **参考文本否决 + 多数派复活**（`sourceAgreement.ts`） | Go 聚合"丢错误源"一步 | 高：可以用 Apple Music 或平台自带文本当参考；参考缺失或可疑时，用独立家族多数派。家族去重（同一上游多 key 算一票）这一点很关键 | 小（约 50 行） | GPL-3.0，可直接移植 |
| **选择状态机**（pending / displayable / rejected + 150ms 静默 + 升级替换） | Go 引擎的"先上屏后定案" | 中：比 Lyrimuse 的 2s 宽限更细 | 小 | — |
| **segmentMap 重定时 + 填 instrumental** | 多版本（MV、Live、Remaster）对齐 | 中：思路可以推广成"分段平移"；配合 YouLy+ 的词级对齐，可以从对齐结果反推 segmentMap | 小 | — |
| **重发 `hl=en` 拿规范名** | 跨语言元数据 | 低到中：Lyrimuse 面对的是系统播放器，不能改请求；但"保留显示名和查询名两套"的数据结构值得照搬 | 小 | — |
| 统一渲染器多 layout（main / pip / stage） | Swift / Metal 统一管线 | 高（架构）：一份 `ParsedLyrics` 喂给多个视图实例，各视图只是 layout 和参数不同 | 设计层面 | braccato 是 MIT，需单独研究 |
| 距离效果列表（opacity / blur / saturate / brightness，分 before / after） | Metal 渲染器的参数表 | 中：参数化方式值得借鉴，数值用 Lyrimuse 的拟合值 | 小 | — |
| 按距离增加滑动时长的错开 | 渲染器备选方案 | 低：AM 实际是延迟错开，不建议 | — | — |

**许可证约束**：本仓库 GPL-3.0 与 Lyrimuse 相同，可以直接移植，需保留署名。braccato 是 MIT，可以移植，但源码要另行获取。

---

## 7. 关键代码索引

| 位置 | 内容 | permalink |
|---|---|---|
| `src/core/constants.ts:461-500` | provider 默认优先级与同步档 | [L461](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/core/constants.ts#L461) |
| `src/core/constants.ts:117-127` | Google 翻译、罗马音 URL，后端地址 | [L117](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/core/constants.ts#L117) |
| `src/core/constants.ts:230-238` | 缓存 TTL、选择静默期 | [L230](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/core/constants.ts#L230) |
| `src/modules/lyrics/providers/shared.ts:56-100` | 数据模型 | [L56](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providers/shared.ts#L56) |
| `shared.ts:196-284` | 按 provider 缓存、并发合并 | [L196](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providers/shared.ts#L196) |
| `src/modules/lyrics/providers/unified.ts:315-418` | SSE 流请求（参数、鉴权、超时） | [L315](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providers/unified.ts#L315) |
| `unified.ts:447-618` | 流事件 → 各 provider key（QQ、酷狗、LRCLIB、TTML） | [L447](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providers/unified.ts#L447) |
| `src/modules/lyrics/providers/ttmlSource.ts:22-71` | TTML 按逐字 / 逐行分档 | [L22](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providers/ttmlSource.ts#L22) |
| `src/modules/lyrics/providers/unison.ts:373-419` | Unison 格式映射 | [L373](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providers/unison.ts#L373) |
| `src/modules/lyrics/providers/ytCaptions.ts:6-105` | YouTube 字幕选轨与清洗 | [L6](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providers/ytCaptions.ts#L6) |
| `src/modules/lyrics/lyrics.ts:215-582` | 取词总流程（元数据覆盖、选择、YT 校验、复活） | [L215](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/lyrics.ts#L215) |
| `src/modules/lyrics/selection.ts:33-105` | 选择状态机 | [L33](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/selection.ts#L33) |
| `src/modules/lyrics/sourceAgreement.ts:12-44` | 0.5 相似度、多数派 | [L12](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/sourceAgreement.ts#L12) |
| `src/modules/lyrics/lyricParseUtils.ts:11-32` | bigram Dice 相似度 | [L11](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/lyricParseUtils.ts#L11) |
| `src/modules/lyrics/segmentMap.ts:18-112` | segmentMap 重定时 | [L18](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/segmentMap.ts#L18) |
| `src/modules/lyrics/providerPin.ts:28-70` | 用户 pin 与 Unison 让位规则 | [L28](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providerPin.ts#L28) |
| `src/modules/lyrics/injectLyrics.ts:278-455` | 译文和罗马音来源回退 | [L278](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/injectLyrics.ts#L278) |
| `src/modules/lyrics/translation.ts:61-117` | Unison 批量翻译和罗马音 | [L61](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/translation.ts#L61) |
| `src/modules/lyrics/nonLatinScript.ts:28-46` | 花体拉丁判定 | [L28](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/nonLatinScript.ts#L28) |
| `src/modules/lyrics/requestSniffer/requestSniffer.ts:70-107` | 本地化显示名与查询名分离 | [L70](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/requestSniffer/requestSniffer.ts#L70) |
| `requestSniffer.ts:417-470` | counterpart / segmentMap 解析 | [L417](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/requestSniffer/requestSniffer.ts#L417) |
| `public/earlyInject.js:102-130` | 重发 `hl=en` | [L102](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/public/earlyInject.js#L102) |
| `public/script.js:74-92` | 播放器时钟快照 | [L74](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/public/script.js#L74) |
| `src/modules/ui/observer.ts:54-96` | 20ms tick 与外推 | [L54](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/ui/observer.ts#L54) |
| `src/modules/ui/lyricsRenderer.ts:42-214` | WebGL2 + wasm 渲染器接入 | [L42](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/ui/lyricsRenderer.ts#L42) |
| `public/css/ytmusic/general.css:2-16` | 背景 | [L2](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/public/css/ytmusic/general.css#L2) |
| `STYLING.md:209-334` | 动画参数、滚动 glide 公式 | [L209](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L209) |
| `STYLING.md:385-447` | knobs（0.37 锚、swipe 比例、长词阈值） | [L385](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L385) |
| `STYLING.md:793-817` | swipe 和 glow 计时模型 | [L793](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L793) |
| `STYLING.md:1818-1936` | 卡拉 OK 舞台（底板、对唱） | [L1818](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L1818) |
| `STYLING-SKILL.md:152-217` | 景深距离列表默认值、词态 | [L152](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING-SKILL.md#L152) |

---

## 8. 未能确定

- braccato 渲染器的真实实现，包括 WebGL 着色器、glide 怎么叠加、CJK 怎么拆、背景人声的动画，以及 parsers 的时间轴修正规则。需要另外克隆 braccato。
- Cubey 后端和 Unison 服务器的匹配逻辑，包括时长容差、跨语言处理，以及 `golyrics` 的内容究竟来自哪里。
- 文档里的默认值和 braccato 2.0.0-beta.13 的实际值是否完全一致（文档写着这是"默认值"，没有对照代码）。
