# 异常与边界歌词：四个 Web 参考实现怎么处理

> **范围**：binimum/am-lyrics、ibratabian17/YouLyPlus（下称 YouLy+）、better-lyrics/better-lyrics、matthewprince/lyra。`repos/*.md` 记的是常规行为，本文只看异常和边界情况：渲染怎么画，解析、处理、选源怎么改。
> **依据**：浅克隆静态阅读。没有运行任何脚本、构建或 API。
> **标注**：**[码]** 源码核实；**[文]** 来自仓库内文档（better-lyrics 的渲染器和解析器在外部包 `@braccato/*`，不在仓库里）；**[推]** 推断或按代码推演，未实测；**[未]** 无法确定。
> **位置**：表格里的位置都是带 SHA 的 permalink。am-lyrics、lyra 用引用式链接，定义集中在文末；YouLy+、better-lyrics 的链接直接写在表格里。
> **分工**：am-lyrics、lyra 逐行通读。YouLy+、better-lyrics 由两个并行子任务通读，回来后抽查了其中最关键的结论，都和源码一致：YouLy+ 的活动集、子集规则、锚的选择、背景人声 2 行上限、间奏只比相邻行、末行提前 200ms、TTML 只遍历直接子节点、LRC 多时间戳不平移；better-lyrics 的 segmentMap、sourceAgreement、对唱文档、舞台底板常量、标题卡、开发用 diff 阈值。

| 仓库 | SHA | permalink 前缀 |
|---|---|---|
| am-lyrics | `7973747756aace31dacef8a37b161e6cbddb403a` | https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/ |
| YouLy+ | `2604da2ef3acebdd00d6b33aced85ba2d41865a0` | https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/ |
| better-lyrics | `a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f` | https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/ |
| lyra | `d075478c8ef617acfd7add51a0bf03dc117ae17b` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/ |

## 0. 一页结论

**最值得吸收的 15 条**

1. **行高亮结束的五条规则**（am-lyrics）。`rawEnd = max(行 end, 背景人声最晚结束, 行首)`：
   - 末行，或者下一行和本行同起点：rawEnd + 200ms；
   - 背景人声尾巴超出 max(主唱尾, 下一行起点)：截在那里，剩下的交给背景人声延续；
   - 和下一行重叠：rawEnd；
   - 到下一行的间隔 ≥7s：rawEnd；
   - 其余情况：保持到下一行起点。
2. **活动集和锚**（am-lyrics）：所有 `begin ≤ t < 高亮结束` 的行都活动，不设上限。锚取预测时刻最晚的活动行；但如果更早的行主唱还没唱完，并且和下一行"实质重叠"（下一行开始后它还有 >1 个词尾），锚留在更早那行。只有不和新主行重叠的上一主行才退场（opacity 0.8 + 近距模糊）。
3. **伙伴行保护**（lyra）：锚前仍在唱、离结束还有 >500ms 的行，顶部不许滚出屏。
4. **背景人声延续到下一行**（am-lyrics）：背景人声尾 − max(主唱尾, 下一行起点) ≥800ms，同侧、同 agent，背景人声在主唱之后 → 克隆到下一行上方，持续到下一行结束，退场 450ms。
5. **间奏用 running max（含背景人声尾巴）**：阈值 am-lyrics 7000ms、better-lyrics 5000ms、lyra 2600ms。前奏 am-lyrics 7000ms、lyra 4000ms。尾奏只有 lyra（≥4100ms）和 better-lyrics（>5000ms，补到曲长）。YouLy+ 只比较文档里相邻的两行，会出假间奏。
6. **滚动分组**（better-lyrics）：一行触发滚动时，0.54s 内要开始的行并进同一次滚动，组内都算景深距离 0，被并进的行到点不再触发。YouLy+：组内不延迟，组后的行再错开。
7. **激活时机**：am-lyrics 的预测提前量 = clamp(下一行起点 − 本行结束, 350, 500)ms；YouLy+ 对重叠进来的新行改用"当前 + max(250, 提前量 − 150)ms"，不会过早抢焦点。
8. **词和音节级防错**（am-lyrics、YouLy+）：前一个词的亮边在下一个词起点收尾；词内音节串行化（起点夹到前一个的结束）；空隙里亮边停住；预填只在 0–180ms 的间隙里做；扫线位置只增不减。
9. **折行**（YouLy+）：按视觉行分段扫线（`offsetTop` 跳变 > max(6px, 0.6×行高)、方向变化、横向回退 >2px 就切）；中日文视觉行的行末延长 500ms。
10. **时钟**：小幅倒退 >32ms 且活动行不变时，260ms smoothstep 倒放（am-lyrics）；外推乘速率（YouLy+、better-lyrics）；拖动、缓冲时停止外推，切换来源后 5s 内忽略"进度为 0"（better-lyrics）。
11. **TTML 容错**（lyra，有约 50 条断言）：按 localName 匹配；`nlBoundary` 空白启发式；无时间的包装 span 递归展开；x-bg 外层时间给内部定界；修复裸 `&` 和 JSON 转义。**LRC**：多时间戳展开并平移逐字时间（lyra），空行当结束标记（am-lyrics、YouLy+）。
12. **跨版本、跨源时间对齐**：YouLy+ 字幕重定时（NW 记分 +2/−1/−1，首尾空位不扣分；分块 4000/3000ms，≥6 对或 ≥2 个行首锚点，合理性 2000/1500ms）；better-lyrics segmentMap（每行一个偏移，只伸缩间奏，时长 ≤0 删除，不改原数据）。
13. **参考文本否决 + 多数派翻案**（better-lyrics）：bigram Dice <0.5 撤下；≥2 个且超过一半的独立来源一致时放回，同一上游只算一票。
14. **罗马音分配**：am-lyrics 四级（序号 → 词组 → 音节 → 中日韩按字数切片）+ YouLy+ 三级（序号 → 主唱和背景人声分别按序号 → 时间重叠）。
15. **语言与长音门槛**：译文语言按"语言 + 文字"匹配，`xml:lang` 和文字冲突时不信 `xml:lang`（better-lyrics）。长音强调要求"最长单个音节 ≥ max(650ms, 1.6 × 本曲音节中位数)"（lyra），避免长的多音节词误触发。

**这几个仓库最容易出错的地方**

- **假设有序**：lyra（TTML、JSON）、YouLy+（TTML、KPoe、LRCLIB、YTM）、am-lyrics（KPoe、Spicy、lrc.red JSON）都不排序，活动查找却假设行按 begin 有序。乱序的行永远不亮，或者延迟激活。
- **活动窗口有上限**：lyra 只看锚前 3 行；YouLy+ 只要有背景人声就最多 2 行，扫描只往回看 2 行。结果是长句或叠唱被腰斩，剩下的填色在 250ms 内扫完。
- **重叠零容差**：YouLy+ 的"子集规则 + 锚取第一行"，遇到每行都重叠 20ms 的链式时间轴，锚整首慢一行。
- **同时间戳两行**（"原文 + 译文同戳"的 LRC）：am-lyrics、YouLy+ 前一行永远不亮，lyra 只亮 350ms。
- **空白语义各错一边**：am-lyrics 把换行缩进当词边界，美化排版的 TTML 每个音节成一个词；YouLy+ 把只含换行的节点丢掉，整行粘成一个词。
- **嵌套 span 和 AMLL 内联译文**：am-lyrics 文本重复，把译文当歌词；YouLy+ 丢失内层时间，把译文拼进主唱。
- **背景人声尾巴**：YouLy+ 行 end 不含背景人声，末行还提前 200ms 失活，尾巴被截；lyra 不论时间先后，背景人声都放在主唱下方。
- **单位和格式**：am-lyrics 的 KPoe 按"是不是整数"猜秒还是毫秒；YouLy+ 字幕重定时按"是否 >1000"猜；严格的 LRC 时间戳正则会整行丢掉 `[mm:ss]`；am-lyrics、lyra 都不读 `dur`。
- **选源**：am-lyrics 多语言译文后写覆盖；better-lyrics 的 YouTube 参考文本会误杀小语种；am-lyrics、YouLy+ 让"逐字但整体偏移或模型生成"的源永远胜过时间正确的逐行源。
- **三人以上对唱**：按轮次换边（am-lyrics、YouLy+）会让同一个人在两侧来回跳；按身份（lyra、better-lyrics）则 v2、v3 同侧，分不出来。

---

## 1. 对唱与演唱者

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 侧别分配 | am-lyrics | 右侧行 `text-align:end`，缩放原点右下。左右两侧都有行时，左行留 `padding-inline-end: max(行边距, 15%)`，右行在起始侧留同样的空 | 按**轮流换边**：在按 begin 排好序的行上逐行算。第一个 person 放 start；第一个人是 `other`（v2000）则放 end。之后演唱者和"上一个 person"不同就换边。end 侧的行 ≥85% 时整体翻转 | 85%（百分比四舍五入后比较） | [AmLyrics.ts:2602-2666][am-align]、[:3045-3061][am-sort]、[styles:343-394][am-css-duet] | [码] 与 AM 的轮唱观感一致。3 人以上时，同一个人会因为"上一位是谁"而在两侧来回跳 |
| 合唱 group / v1000 | am-lyrics | 放 start（左），不居中 | `type="group"`，或没有类型且 id 为 v1000 → group。group 不更新"上一个 person"，所以 group 之后的换边按 group 之前那个人来判断 | — | [AmLyrics.ts:2616-2628][am-align] | [码] 触发整体翻转时 group 也会被翻到右侧 |
| 未声明或未知的 agent | am-lyrics | 按 person 处理 | agent 表只收同时带 `xml:id` 和 `type` 的 `ttm:agent`，并且按带前缀的标签名 `ttm:agent` 去取，前缀换了就一个也取不到。查不到类型时：v1000 → group，v2000 → other，其余 → person | — | [AmLyrics.ts:2723-2731][am-agents]、[:2616-2625][am-align] | [码] 兜底合理，前缀依赖是隐患 |
| 对唱里夹着没有 agent 的行 | am-lyrics | 放左侧 | 侧别为 undefined，不计入 85% 的统计 | — | [AmLyrics.ts:2645-2650][am-align]、[:4149-4154][am-opp] | [码] |
| 逐行源里的对唱 | am-lyrics | 同上 | lrc.red JSON：`voice === 'b'` → 右侧。KPoe：`element.singer` 走同一套换边算法，`element` 数组含 `opposite` 或 `right` 也算右侧。Spicy：`OppositeAligned`。LRC：没有任何演唱者信息 | — | [AmLyrics.ts:2083][am-lrcred]、[:3106-3112、3198-3203][am-kpoe]、[LyricsSources.ts:166-167][am-spicy]、[:2300-2358][am-lrc] | [码] |
| 文字前缀（"v1:"、"男："） | am-lyrics | 当正文显示 | 不识别 | — | [AmLyrics.ts:2300-2358][am-lrc] | [码] 解析器里没有前缀规则 |
| 对唱 + 背景人声 | am-lyrics | 背景人声跟随所在行的侧别：右侧行的背景人声容器 `margin-left:auto`，变换原点在右 | 背景人声延续（carry）要求前后两行同侧、同 agent（任一方缺 agent 也放行） | — | [styles:248-252、287-290][am-css-bg]、[AmLyrics.ts:4633-4636][am-carry] | [码] 换人时不延续，不会把 A 的和声挂到 B 的头上 |
| 侧别分配 | lyra | `.lyra-opp` 右对齐，原点右中；`.lyra-center` 居中。没有对侧留白 | 按**身份**：head 里**第一个声明**的 agent → start，其余全部 → end；`type="group"` 或 id 为 v1000 → center | — | [ttml.js:145-163][ly-agent]、[engine.js:78-80][ly-css-duet]、测试 [test.html:71-83][ly-test-duet]、[:118-127][ly-test-group] | [码] 简单可预测，但只有两档：v2、v3 都在右侧，分不出来 |
| head 没有声明 agent | lyra | 全部左对齐 | primaryAgent 为 null → 所有行都是 start | — | [ttml.js:158-162][ly-agent] | [码] |
| 声明顺序不是 v1 在前 | lyra | 主唱整首跑到右侧 | 只看声明顺序，不看 id。head 先声明 v1000 或 v2 时，v1 的行全部判为 end | — | [ttml.js:158-163][ly-agent] | [推] 按代码推演 |
| JSON 源 | lyra | — | `OppositeAligned` → end；不带 agent | — | [ttml.js:268-336][ly-json] | [码] |
| 对唱 + 背景人声 | lyra | 背景人声是主行里的块级子元素，跟随主行对齐 | — | — | [engine.js:490-496][ly-bg-build] | [码] |
| 侧别分配 | better-lyrics | 按 `data-agent` 的字面值设 `text-align`：v1 左，v2、v3 右，v1000 居中。行以自己的对齐边为缩放原点，间奏点跟随同一对齐 | braccato 把 `ttm:agent` 写进 `data-agent`；本仓库没有分侧逻辑 | — | [STYLING.md:1145-1165](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L1145-L1165)、[STYLING-SKILL.md:480-482](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING-SKILL.md#L480-L482) | [文] 按 id 静态对应，不看轮次、不交替，也没有 85% 整体翻转 |
| 不认识的 agent（v4、v2000、自定义名字） | better-lyrics | 默认规则只覆盖 v2、v3、v1000，其余值按默认的起始对齐，和 v1 同侧 | braccato 会不会归一化这些值，看不到 | — | [STYLING.md:1150-1161](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L1150-L1161) | [推]；归一化 [未] |
| 合唱 group | better-lyrics | 只有 id 为 v1000 才居中 | 不读 `type="group"` | — | [STYLING.md:1145-1165](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L1145-L1165) | [文] 认 id 不认类型；"不读 type" 为 [推] |
| 三人以上、整首只标 v2 | better-lyrics | v2、v3 都在右侧，分不开；整首只标 v2 时侧栏整首右对齐 | 没有翻转规则 | — | [STYLING.md:1145-1165](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L1145-L1165) | [文] |
| 卡拉 OK 舞台、画中画舞台 | better-lyrics | 歌里有 ≥2 个声部时容器加 `data-stage-duet`：v1 左，v2、v3 右，v1000 居中。**只有一个歌手时，不论 id 是什么都居中**。舞台里行缩放强制为 1 | — | 声部 ≥2 | [STYLING.md:1909-1935](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L1909-L1935)、[STYLING-SKILL.md:732](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING-SKILL.md#L732) | [文] 悬浮窗可以照用 |
| 舞台底板换边 | better-lyrics | 两块底板交替。新框和旧框横向重合不到 50% 时，旧板淡出、新板在新位置淡入，不横穿屏幕；新旧尺寸比 ≥1.5 时直接改尺寸 | 新框落在旧框里面走 shrink，否则走 grow | `MIN_SHARED_WIDTH = 0.5`、`MAX_SPRING_RATIO = 1.5` | [overlay.ts:9-11](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/karaoke/overlay.ts#L9-L11)、[:62-86](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/karaoke/overlay.ts#L62-L86)、[:237-287](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/karaoke/overlay.ts#L237-L287) | [码] 悬浮窗的弥散阴影换边时可以照做 |
| 对唱 + 背景人声 | better-lyrics | 背景人声固定放在主行**下方**的 `.blyrics-background-line`，沿用这一行的对齐 | braccato 把 `x-bg` 挪进背景行 | — | [STYLING.md:597](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L597)、[:645-651](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L645-L651)、[:671](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L671) | [文] 不像 am-lyrics 那样按先后放到上方或下方 |
| 逐行源（LRC、QRC、LRCLIB、酷狗） | better-lyrics | 不带 agent，全部当作 v1 | 本仓库不从 "v1:""(男)" 这类前缀识别演唱者 | — | [unified.ts:494-560](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providers/unified.ts#L494-L560) | [推]；braccato 的 `parseLRC` 认不认 `v1:` [未] |
| 正文里的演唱者前缀 | better-lyrics | — | 不剥离；预览里只去掉 LRC 时间戳 | — | [lyricsPreviewLines.ts:6](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/options/unison/lyricsPreviewLines.ts#L6) | [码] 前缀会混进 Dice 比对和送去翻译的文本 |
| 间奏行的侧别 | better-lyrics | 间奏行继承相邻行的 `data-agent`，和上一句同侧 | braccato 生成间奏行时一并写入 | — | [STYLING.md:1373-1377](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L1373-L1377) | [文] 可以照用 |
| agent 声明与类型 | YouLy+ | 分侧时只把 `group` 当特例；`character`、`organization`、`unspecified` 都按 person；`other` 只影响"第一个人从右侧起" | 从 head 里所有 `agent` 元素取 id、type、name，alias 里的 `voice` 换成 `v`；没有 type 按 person。`<p>` 没有 agent 时继承 `<div>` 的 agent | — | [lyricsRenderer.js:2573-2595](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L2573-L2595)、[parser.js:929-971](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L929-L971)、[:1219-1254](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L1219-L1254) | [码] 可靠，但细分类型被抹平；"div 继承 agent" 值得照搬 |
| head 里没声明的 agent | YouLy+ | 按 id 猜：v1000 → group，v2000 → other，其余 → person | 不检查引用是否存在 | — | [lyricsRenderer.js:2578-2581](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L2578-L2581) | [码] 与 am-lyrics 相同 |
| 侧别分配 | YouLy+ | 与 am-lyrics 同一套轮流换边算法。左右都有、且左侧占比 ≤90% 才进入双侧模式：对侧留 20% padding，右侧行 `text-align:end`、原点在右 | — | 右侧占比 ≥85% 整体镜像；左侧 ≤90% 才双侧 | [lyricsRenderer.js:2560-2630](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L2560-L2630)、[lyrics.css:205-244](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyrics.css#L205-L244) | [码] 两个人时稳定 |
| 超过 2 个演唱者 | YouLy+ | v1、v2、v3、v1 依次分到左、右、左、右，同一个人出现在不同侧 | — | — | [lyricsRenderer.js:2586-2593](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L2586-L2593) | [码] 推演 |
| 合唱 group（v1000） | YouLy+ | 固定在左侧，和 v1 同侧，不居中 | — | — | [lyricsRenderer.js:2583-2584](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L2583-L2584) | [码] 与 lyra、better-lyrics 的居中不同 |
| 一行里中途换人（span 级 agent） | YouLy+ | 不使用，分侧只看整行 | span 上的 `ttm:agent` 会解析进音节的 agent/singer 字段 | — | [parser.js:728-742](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L728-L742)、[:806-816](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L806-L816) | [码] 数据保留了，表现不出来 |
| 对唱 + 背景人声 | YouLy+ | 背景人声容器跟随整行的侧别，右侧行的原点在 100% | — | — | [lyrics.css:273-322](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyrics.css#L273-L322) | [码] 上方还是下方见 §5.1 |
| LRC 里的演唱者前缀 | YouLy+ | 和 TTML 用同一套分侧算法 | `v1:`、`bg:`、`[v2]:` 这类前缀被剥掉，设为 singer。singer 是**粘滞**的：后面没有前缀的行沿用上一个 | 前缀正则见 parser.js:17 | [parser.js:17](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L17)、[:62-68](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L62-L68)、[:185-189](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L185-L189) | [码] 粘滞合理；但 `bg:` 被当成名叫 "bg" 的歌手，会换边，不是背景人声 |
| 其他说话人前缀（"Jay:"、"(Both)"、"合："） | YouLy+ | 原样当歌词显示 | 不识别 | — | [parser.js:17](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L17) | [码] |
| 逐行源里的对唱 | YouLy+ | 有 singer 才分侧 | KPoe 行的 `element.singer` 和 LRC 前缀能用；LRCLIB、YTM、YouTube 字幕没有 agent，全部放左侧 | — | [dataParser.js:137-146](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/utils/dataParser.js#L137-L146)、[:176-225](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/utils/dataParser.js#L176-L225)、[:450-587](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/utils/dataParser.js#L450-L587) | [码] |
| 间奏行的侧别 | YouLy+ | 间奏点继承**下一行**的 `singer-left`/`singer-right` 和 `rtl-text` | — | — | [lyricsRenderer.js:2632-2660、2740-2766](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L2632-L2766) | [码] 跟下一句同侧，better-lyrics 跟上一句 |

### 未处理或处理不当

- **am-lyrics 和 YouLy+，3 人轮唱**：两者是同一套换边算法。v1、v2、v3、v1 依次唱，侧别是左、右、左、右：v3 和 v1 同侧，v1 前后两次在不同侧。[码] 按代码推演
- **better-lyrics 和 lyra，3 人以上**：按身份分侧，v2、v3 都在右侧，读者分不出谁在唱。[文]/[码]
- **YouLy+，LRC 里的 `bg:` 前缀**：被当成一个名叫 "bg" 的歌手，这一行换到另一侧；singer 是粘滞的，后面没有前缀的行也都算 "bg"。[码]
- **better-lyrics，不认识的 agent**（v4、自定义名字，或者合唱没用 v1000 这个 id）：按默认起始对齐，和主唱挤在同一侧。[推]
- **better-lyrics，整首只标了 v2**：侧栏整首右对齐；只有卡拉 OK 舞台会把单歌手居中。[文]
- **am-lyrics，TTML 用了别的前缀**（例如 `<agent>` 走默认命名空间）：`getElementsByTagName('ttm:agent')` 取不到声明，类型全靠 id 兜底；`p.getAttribute('ttm:agent')` 也取不到行上的演唱者，结果整首都按"无 agent"放在左侧。[推]
- **lyra，head 先声明合唱 v1000**：v1 的行全部右对齐，v2 也在右侧，左侧空着。[推]
- **正文里的演唱者前缀**：am-lyrics、lyra、better-lyrics 都不识别，原样显示；YouLy+ 只认 LRC 里 `v1:`、`bg:`、`[v2]:` 这一类，"男：""女：""(Both)" 仍原样显示。[码]

### 对我们的建议

- **CA 渲染器**：侧别按 am-lyrics 的"换人就换边，合唱不换"来算（和实施方案 §3.4 一致），但要在**聚合器排好序之后**算一次，结果写进文档模型，渲染器不再自己推。85% 整体翻转可以保留。合唱行放哪里要定下来：am-lyrics、YouLy+ 放起始侧，lyra、better-lyrics 居中；以 macOS Music 截图为准。三人以上时换边算法会让同一个人两侧跳，这时可以改成"每个演唱者第一次出现时分配一侧，之后固定"，同样待截图确认 [推]。
- **CA 渲染器**：背景人声跟随所在行的侧别，延续到下一行时要求同侧、同 agent。
- **CA 渲染器**：间奏三点的侧别跟随相邻的一句。better-lyrics 跟上一句，YouLy+ 跟下一句；三点是在为下一句倒数，建议跟下一句 [推]。
- **CA 渲染器（悬浮窗）**：只有一个歌手时居中，有 ≥2 个声部才分左右（better-lyrics 卡拉 OK 舞台的做法）。弥散阴影跟着换边时，新旧位置横向重合 <50% 就交叉淡入、不横穿屏幕；新旧尺寸比 ≥1.5 时直接改尺寸，不走弹簧。
- **聚合器**：agent 声明和引用都按 localName 匹配，不依赖前缀。行上引用了 head 里没有的 agent 时，补一条声明（v1000 记为 group，其余记为 person），满足 §2.3 第 9 步"所有 agent 都在 head 里声明过"的校验。`<p>` 没有 agent 时继承所在 `<div>` 的 agent（YouLy+）。
- **聚合器**：逐行源里的"男：""女：""v1:"前缀在清洗阶段转成 agent（方案 §2.3 第 1 步已有这一条）。转换时去掉前缀文本，后续行沿用同一个 agent，直到出现下一个前缀（YouLy+ 的粘滞是对的）。`bg:` 要转成背景人声，不能当成歌手。

---

## 2. 两句同时唱（起点相同或整句重叠）

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 起点相同的两行 | am-lyrics | 两行同时 `active`：opacity 1、scale 1、不模糊，各自按自己的音节时间填色 | TTML 先按 begin **稳定排序**。下一行起点 ≤ 本行起点时，本行高亮到"自身结束 +200ms"为止，不延长到下一行 | +200ms | [AmLyrics.ts:3045-3052][am-sort]、[:4185-4188][am-hl]、[styles:299-303][am-css-exit]、[styles:438-474][am-css-depth] | [码] |
| 同时 active 的行数 | am-lyrics | 不设上限 | 所有 `begin ≤ t < 高亮结束` 的行都算 active；遇到第一个起点 > t 的行就停止扫描（要求有序）；最近 8 段结果做区间缓存 | 无上限；缓存 8 段 | [AmLyrics.ts:5006-5039][am-active] | [码] |
| 滚动锚 | am-lyrics | 锚在上面那行（较早的），下面那行在锚的下方，同样全亮 | 先取"预测时刻"活跃集合里最后一行；但如果当前时刻有更早的活跃行，它的主唱还没唱完，并且和它的下一行"实质重叠"（见 §4），锚就留在更早那行 | 预测提前 350–500ms | [AmLyrics.ts:4803-4826][am-scroll-primary]、[:3717-3740][am-lookahead] | [码] |
| 两行都有背景人声 | am-lyrics | 锚行，加上预测时刻所有还有未唱完背景音符的活跃行，背景人声都展开 | — | 展开 650ms、收起 450ms | [AmLyrics.ts:4414-4498][am-bgexpand] | [码] |
| 上一主行的退场 | am-lyrics | 上一主行和新主行不重叠时才加 `scroll-exiting`（opacity 0.8、近距模糊，过渡时长等于滚动时长）；重叠就保持全亮 | 判据：上一主行的高亮结束 > 新主行起点 → 重叠 | — | [AmLyrics.ts:4848-4856][am-focus]、[styles:326-336][am-css-exit] | [码] |
| 点击起点相同的行 | am-lyrics | 点下面那行，滚到的是上面那行 | 用 `data-start-time`（= 首音节时间）查找元素，取第一个匹配 | — | [AmLyrics.ts:7735][am-render-line]、[:5095-5117][am-click] | [码] 小 bug，应该按行号定位 |
| 起点相同的两行 | lyra | 两行都亮：`.lyra-active`（opacity 1、scale 1.03、不模糊）的 CSS 优先级高于景深档位 | 锚 = 最后一个 `start ≤ pos` 的项，也就是后一行；前一行只要在"锚前 3 行以内"且 `pos < end + 350ms`，就保持 active | grace 350ms | [engine.js:1041-1048][ly-findidx]、[:1064-1083][ly-state]、[:82-93][ly-css-depth] | [码] |
| 同时 active 的行数 | lyra | 最多 4 项（锚 + 前 3 项，间奏点也占名额） | 窗口固定为 a−3..a；扫字和过期检查也只看这个窗口 | 3 行 | [engine.js:1069-1073][ly-state]、[:1085-1102][ly-sweep-window] | [码] |
| 滚动锚 | lyra | 锚取"领先 450ms 的时钟"上的后一行，行中心放在视口 40% 处 | 目标位置会被夹到"锚前 3 行里仍 active、离结束还有 >500ms 的伙伴行"的顶部，保证伙伴行不出屏 | 450ms、500ms、40% | [engine.js:1105-1112][ly-scrolllead]、[:566-612][ly-retarget] | [码] 比 am-lyrics 粗糙，但能保住上面那行 |
| 景深距离 | lyra | 距离按锚的序号算：伙伴行被记成"上方 d1"，只是被 active 盖住了；它一失活，立刻变成 opacity .5、模糊 1px | — | — | [engine.js:741-764][ly-dist] | [码] |
| 起点相同或整行嵌套 | better-lyrics | 景深按"离当前行几行"递减；最近一次自动滚动所跟随的**所有行**都算距离 0，全亮、不模糊；这些效果随这次滚动的时长和缓动迁移过去 | — | — | [STYLING.md:709](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L709)、[STYLING-SKILL.md:174](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING-SKILL.md#L174)、[STYLING.md:331](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L331) | [文] 一组行可以同时处在距离 0 |
| 几乎同时开始的行，合成一次滚动 | better-lyrics | 某一行触发滚动时，**接下来 0.54s 内要开始的行**一起参与决定滚到哪。被并进来的行到了自己的时刻不再单独触发滚动；只是进入这个窗口也不触发 | — | `blyrics-early-scroll-consider-s = 0.54` | [STYLING.md:417](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L417)、[:445](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L445)、[STYLING-SKILL.md:373](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING-SKILL.md#L373) | [文] 可以直接用 |
| 滚动意义上的"唱完" | better-lyrics | 离结束还有 0.5s 就当作唱完 | — | `blyrics-lyric-ending-threshold-s = 0.5` | [STYLING.md:416](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L416) | [文]；和重叠行怎么配合 [未] |
| 同时在唱的行数 | better-lyrics | 文档没写上限；扫光、辉光各按词自己的时间走，和滚动分开 | — | — | [STYLING.md:211](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L211)、[:809-816](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L809-L816) | [推] |
| 同时唱的行怎么排 | better-lyrics | 不并排，仍按文档顺序上下排，各自按 agent 对齐 | 在隐藏的 DOM 里排版，再画到 canvas 上 | — | [STYLING.md:588](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L588) | [文/推] |
| 滚动锚与提前量 | better-lyrics | 当前行锚在视口 0.37 处；滚动比高亮再提前 0.5s；画中画默认提前量为 0 | — | 0.37、+0.5s、画中画 0s | [STYLING.md:269-271](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L269-L271)、[:420](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L420)、[:451-470](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L451-L470) | [文] 画中画提前量为 0 时何时滚动，STYLING.md:464 说"等最后一个音节唱完"，[STYLING-SKILL.md:398](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING-SKILL.md#L398) 说"下一行开始才动" [未] |
| 卡拉 OK 舞台上同时唱 | better-lyrics | 文档写"一次一行"。舞台上的行有 current、previous、queued、gone 四种状态；舞台每次只交给宿主**一个** StageBox 来画底板 | — | — | [STYLING.md:1820](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L1820)、[:1929-1932](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L1929-L1932)、[stage.ts:46-58](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/karaoke/stage.ts#L46-L58) | [未/推] 两侧同时唱时底板怎么画看不到 |
| 起点相同或整行重叠 | YouLy+ | 两行都进入活动集，都 `.active`：opacity 1、不模糊、scale 1.001、背景人声展开。滚动锚是文档里靠前的那行 | 不合并、不排序 | — | [lyricsRenderer.js:3657-3682](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3657-L3682)、[:3848-3875](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3848-L3875)、[lyrics.css:146-150、175-184](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyrics.css#L146-L184) | [码] |
| 同时活动的行数 | YouLy+ | 活动行都没有背景人声时不设上限。**只要有一行带背景人声，就只留最后一行**，满足条件时再加上紧挨着的前一行；下标不连续时只留最后一行 | — | 有背景人声时最多 2 行 | [lyricsRenderer.js:3721-3745](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3721-L3745) | [码] 不可照搬 |
| 背景人声配对条件 | YouLy+ | 前一行能保留的条件：两行下标相邻，并且（前一行此刻没在唱主唱音节，或者前一行没有背景人声，或者后一行没有背景人声）。都不成立就踢掉前一行：剩下的填色用 `fillToEnd` 在 250ms 内扫完，背景人声收起 | 用真实时间判断主唱音节，区间 `[start, end)` | 250ms | [lyricsRenderer.js:3447-3463](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3447-L3463)、[:3729-3744](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3729-L3744)、[:6161-6217](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L6161-L6217) | [码] 两人都带背景人声、两句重叠时，前一句被腰斩 |
| 滚动锚（贴到 25% 线的那行） | YouLy+ | 活动行 ≤3 且下标连续 → 第一行；超过 3 行 → `max(第一行, 最后一行 − 2)`；下标不连续、和上一帧有交集、又出现更晚的新行 → 最新那行 | — | 3 行；锚线 25% | [lyricsRenderer.js:3848-3879](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3848-L3879)、[lyrics.css:81](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyrics.css#L81) | [码] |
| 同时唱的行怎么排、怎么填色 | YouLy+ | 没有特殊排版，按文档顺序上下堆叠。每行一个独立的扫光动画器，以本行 start 为原点同时推进；动画总时长 = 行 end − 行 start，超出行尾的音节会把它撑长。音节状态各自独立，统一提前 100ms | — | 偏差 >16ms 才重设进度 | [lyricsRenderer.js:960-1438](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L960-L1438)、[:5158-5738](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L5158-L5738)、[:6012-6120](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L6012-L6120) | [码] |
| 同时唱的行怎么滚动 | YouLy+ | 活动组里的行都不延迟，组后面的行才逐行错开；同时唱的几行作为一个整体移动 | — | 每行延迟 = 滚动时长 × 0.1（relax 模式 0.05） | [lyricsRenderer.js:6395](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L6395)、[:6597-6609](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L6597-L6609) | [码] 值得借鉴 |
| 重叠进来的新行什么时候激活 | YouLy+ | 新行在已有活动行期间开始时，用"重叠窗口时刻" = 当前 + max(250, 提前量 − 150)（逐行模式减 250）来判断，不用 480–750ms 的预测提前，不会太早抢走焦点 | — | 逐字默认约 350ms | [lyricsRenderer.js:3636-3664](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3636-L3664) | [码] 值得借鉴 |
| MV 全屏单行模式（相当于悬浮窗） | YouLy+ | 所有行叠在同一位置、opacity 0，只显示活动集里的**最后一行**。两句同时唱时，较早、仍在唱的那句被藏起来 | — | — | [ytmusic/style.css:505-533](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/ytmusic/style.css#L505-L533)、[lyricsRenderer.js:4112-4123](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L4112-L4123) | [码] 对我们的悬浮窗是反例 |

### 未处理或处理不当

- **YouLy+，两人都带背景人声且两句重叠**：L1(v1) 10–15s，L2(v2) 13–18s。L2 进入重叠窗口时（约 12.65s），如果 L1 这一刻正在唱主唱音节，L1 就被踢出活动集：剩下 2.35s 的填色在 250ms 内扫完，背景人声收起，之后也回不来。如果这一刻恰好落在 L1 两个音节之间的空隙，L1 又会被保留，结果取决于刷新时刻。[码]
- **YouLy+，MV 全屏单行模式**：两句重叠时只显示活动集的最后一行，前一句的后半段直接看不见。[码]
- **better-lyrics，卡拉 OK 舞台上左右两句同时唱**：舞台每次只交给宿主一个 StageBox，底板只能框住其中一处。[未/推]
- **am-lyrics，同起点的两行内容一样**（例如合唱分轨各写一行）：两行都亮，但点击下面那行时 `querySelector('[data-start-time=…]')` 命中上面那行。[码]
- **lyra，五行或以上同一拍起唱**（例如多声部各写一行）：锚是最后一行，窗口只覆盖它前面 3 行，最前面那行从一开始就不亮。[推]
- **lyra，同起点的两行，下面那行先唱完**：下面那行是锚，锚不看 end，一直亮到下一项开始；上面那行还在唱，唱完 350ms 后才变暗。熄灭顺序和实际演唱相反。[推]

### 对我们的建议

- **CA 渲染器**：活跃集合用 am-lyrics 的定义：`begin ≤ t < 高亮结束` 的所有行，不设"锚前 N 行"的上限，也不受背景人声影响（YouLy+ "有背景人声就最多 2 行"不可照搬，布局变化交给行弹簧吸收）。所有活跃行都用当前行的样式（不透明、不模糊、选中缩放），各自按自己的音节时钟走。
- **CA 渲染器**：锚的选择用 am-lyrics 的规则（"最晚的活跃行；但更早的行还在唱主唱并且实质重叠时，留在更早的行"），再叠加 lyra 的保护：仍在唱、离结束 >500ms 的伙伴行，顶部不许滚出可视区。
- **CA 渲染器**：同时唱的一组行作为一个整体滚动：组内不加延迟，组后面的行再按方案 §3.4 的规则错开（YouLy+）。分组方式用 better-lyrics 的：某一行触发滚动时，0.54s 内要开始的行并进同一次滚动，组内都算景深距离 0，被并进的行到点不再单独触发滚动。
- **CA 渲染器**：重叠进来的新行不要按整条预测提前量（350–750ms）激活，改用"当前 + max(250, 提前量 − 150)ms"（YouLy+），避免过早抢走焦点。
- **CA 渲染器（悬浮窗）**：两句同时唱时两行都显示，不要像 YouLy+ 的 MV 全屏模式那样只显示最后一行。
- **CA 渲染器**：点击、键盘跳转都按行号定位，不按起始时间查找。
- **聚合器**：起点相同的两行保持文档顺序（稳定排序），并保证 `itunes:key` 不变，渲染器才能稳定地"锚在上面那行"。

---

## 3. 交错与呼应（后一行先唱完、前一行再继续；顺序不一致）

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 后一行在前一行里面唱完，前一行继续 | am-lyrics | 两行都亮；前一行恢复演唱时，按它自己的音节时间接着填色 | 前一行的高亮结束 = 它自己的结束（因为下一行起点早于这个结束） | — | [AmLyrics.ts:4195-4198][am-hl]、[:6841-7002][am-syl] | [码] 每个活跃行各自更新音节，不存在"单播放头"阻塞 |
| 呼应时锚的保持 | am-lyrics | 锚留在前一行，直到它的主唱唱完 | "实质重叠"：前一行的主唱尾 > 下一行起点，**并且**下一行开始以后，前一行还有 **>1 个**词尾。词用 `Intl.Segmenter` 按词切，词尾时刻按音节时长线性插值；标点段不算词 | >1 个词 | [AmLyrics.ts:3970-4008][am-overlap-words]、[:4049-4063][am-linedata] | [码] 用"拖过去的词数"区分真重叠和尾音，很实用 |
| 只比较紧邻的下一行 | am-lyrics | — | `substantialOverlap` 只看序号 +1 的那一行，算一次就固定下来；只要这行主唱还没唱完，它就一直拉住锚 | — | [AmLyrics.ts:4053-4063][am-linedata]、[:4803-4826][am-scroll-primary] | [码] 因为已按 begin 排序，紧邻的下一行和本行的重叠总是最大的，实际够用 [推] |
| 嵌套的短行 | am-lyrics | 短行唱完后仍然亮着，直到下一行开始（间隔 <7s 时） | 短行的高亮结束按"保持到下一行"计算，不管外层长行是否还在唱 | 7000ms | [AmLyrics.ts:4170-4207][am-hl] | [推] 见下方失败场景 |
| begin 顺序和文档顺序不同 | am-lyrics | 按 begin 顺序显示 | TTML 稳定排序。**KPoe、Spicy、lrc.red JSON 都不排序**，而活跃查找和预测提前量的二分查找都假设有序 | — | [AmLyrics.ts:3045-3052][am-sort]、[:3114-3216][am-kpoe]、[LyricsSources.ts:125-174][am-spicy]、[:2041-2092][am-lrcred]、[:3719-3726][am-lookahead] | [码] 排序缺失；[推] 乱序源后面的行可能永远不激活 |
| 行内相邻词重叠 | am-lyrics | 前一个词的亮边在下一个词的起点就走完 | 下一个词起点晚于本词起点时，`end = min(end, 下一个词起点)` | — | [AmLyrics.ts:5712-5719][am-wipe] | [码] |
| 词内音节重叠或乱序 | am-lyrics | 串行化：后一个音节从前一个的结束开始 | `start = clamp(音节起点, 前一个结束, 词结束)` | — | [AmLyrics.ts:5806-5829][am-wipe-stops] | [码] |
| 后一行在前一行里面唱完 | lyra | 前一行保持 active，继续扫字 | 前一行在 a−3..a 窗口内，并且 `pos < end + 350` | 窗口 3 行 | [engine.js:1064-1083][ly-state] | [码] |
| 呼应超过 3 行 | lyra | 前一行被强制失活：它的词被释放（380ms 回落），后半句不再填色 | 锚往前走超过 3 行，前一行就出了窗口 | 3 行 | [engine.js:1069-1073][ly-state]、[:778-788][ly-release] | [推] 按代码推演 |
| begin 顺序和文档顺序不同 | lyra | 激活顺序错乱 | TTML 和 JSON 都**不排序**（只有 LRC 排序）；`findIdx` 前后扫描假设 start 单调 | — | [ttml.js:191-249][ly-ploop]、[engine.js:1041-1048][ly-findidx] | [推] 前向扫描会停在第一个 start > pos 的项上 |
| 行内词或音节乱序 | lyra | 串行化：同一组同一时刻最多一个词在扫，第一个没唱完的词挡住后面所有的词 | 每组一个播放头 | — | [engine.js:914-961][ly-sweepgroup]、[:981-993][ly-sylwalk] | [码] 很稳，但真正叠唱的两个词会被推迟点亮 |
| 后一行先唱完、前一行接着唱 | better-lyrics | 前一行剩下的词照样按时间扫光。景深跟着"最近一次滚动所跟随的那组行"走，前一行不在组里就会变暗、模糊；已经并进过一次滚动的行不会再触发滚动，视图不会退回去 | — | 0.54s | [STYLING.md:445](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L445)、[:709](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L709) | [推/未] |
| begin 顺序和文档顺序不同 | better-lyrics | 会不会按 begin 重排，看不到 | MV 重定时按数组顺序走，用"已唱部分的最晚结束时刻"兜住重叠；间奏行后面跟着一个更早开始的行时，这个间奏的时长 ≤0，被删掉 | 时长 ≤0 删除 | [segmentMap.ts:55-112](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/segmentMap.ts#L55-L112) | [码] 不会崩，但也不重排；braccato 是否重排 [未] |
| 音节乱序、音节跨到下一行 | better-lyrics | [未] | [未] | — | — | 仓库里没有证据 |
| 舞台上刚唱完的行 | better-lyrics | 有 previous（刚唱完）和 queued（排队中）两种状态 | — | — | [STYLING.md:1929-1932](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L1929-L1932) | [文]；多久淡出 [未] |
| 译文、罗马音挂在哪一行 | better-lyrics | 主视图、画中画、卡拉 OK 都按序号取同一份数据 | 按行在数组里的序号挂，和时间先后无关 | — | [injectLyrics.ts:53-61](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/injectLyrics.ts#L53-L61)、[lyricDecorations.ts:5-23](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/lyricDecorations.ts#L5-L23)、[lyrics.ts:405-412](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/lyrics.ts#L405-L412) | [码] 前提是各视图都从同一份重定时后的数组构建 |
| 后一句先唱完、前一句还在唱 | YouLy+ | 后一句结束后，新活动集是当前集的子集，**"子集规则"不更新活动集**：两句都继续 `.active`，锚仍在前一句，直到有不属于当前集的新行进来 | — | 子集规则失效条件：被丢掉的行比新活动集最大下标小 ≥2 | [lyricsRenderer.js:3666-3676](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3666-L3676)、[:3812-3846](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3812-L3846) | [码] 唱完的后一句一直亮到下一句 |
| 前一句恢复（行内长空隙，中间插了另一句） | YouLy+ | 行的时间区间覆盖空隙，前一句全程活动；扫线停在上一音节右缘加 lead，等下一个音节开始 | — | — | [lyricsRenderer.js:4505-4523](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L4505-L4523)、[:4552-4559](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L4552-L4559) | [码] |
| 长句和当前位置之间隔着已唱完的短句 | YouLy+ | 扫描从"命中行 − 2"开始，只在紧邻的前一行还没结束时才继续往前，遇到第一个已结束的行就停。更早的长句不在扫描范围里，只靠"新活动集为空时补回旧活动行"和子集规则留着；一有新行进来，长句就被丢掉，剩下的在 250ms 内扫完 | — | 往回看 2 行 | [lyricsRenderer.js:3653-3656](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3653-L3656)、[:3687-3702](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3687-L3702) | [码] 推演；见下方失败场景 |
| 不回头规则 | YouLy+ | 不是跳转时，下标小于当前最早活动行（且 >0）的行不能重新激活 | — | 下标 0 例外 | [lyricsRenderer.js:3704-3719](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3704-L3719) | [码] 能防抖动，但误踢的行回不来 |
| begin 顺序和文档顺序不同 | YouLy+ | 扫描遇到第一个 start 晚于预测时刻的行就停；查当前行的二分查找假设有序；间奏只比较文档里相邻的两行。乱序的行可能永远不亮，还可能被间奏点盖住 | TTML、KPoe、LRCLIB、YTM 都不排序，只有 LRC 排序 | — | [lyricsRenderer.js:3658-3660](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3658-L3660)、[:4284-4329](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L4284-L4329)、[:2746-2765](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L2746-L2765)、[parser.js:148](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L148) | [码] |
| 行内音节乱序 | YouLy+ | 扫线起点取 max(上一片段结束, 本音节 start)，位置只增不减，不会倒扫：比前一个音节早的音节被推到它后面、瞬间填满。但高亮和抬升按原始时间触发，两边不同步 | 不排序音节 | — | [lyricsRenderer.js:4505-4508](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L4505-L4508)、[:6085-6117](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L6085-L6117) | [码] |
| 词级重叠 | YouLy+ | 下一音节在本音节结束前开始时，到下一音节 start 就把本片段直接推到终点（连同 lead） | — | — | [lyricsRenderer.js:4540-4551](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L4540-L4551) | [码] 与 am-lyrics 提前收边同理 |
| 交错时锚怎么换 | YouLy+ | 活动集不连续（例如 {A, C}）、和上一帧有交集、又出现更晚的新行时，锚跳到 C；A 仍 `.active`，位置类为 prev-n | — | — | [lyricsRenderer.js:3869-3870](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3869-L3870)、[:6894-6930](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L6894-L6930) | [码] |

### 未处理或处理不当

- **YouLy+，行顺序乱了**：文档顺序是 L1 10–12s、L2 20–22s、L3 15–17s。扫描到 L2 就停，L3 永远不亮；L1 到 L2 间隔 8s，于是插入 12.31–19.5s 的间奏点，正好盖在 L3 上。[码]
- **YouLy+，长句被挤掉**：A 是 0–100s，后面跟四句短句。t=20s 时 A 已不在扫描范围里；19.5s 有新行进来后，A 剩下 80s 的填色在 250ms 内扫完。[码] 推演
- **better-lyrics，一问一答时前一行回不来**：前一行在后一行之后接着唱，但它不在"最近一次滚动所跟随的那组行"里，会被调暗、模糊，视图也不会滚回去。[推]
- **am-lyrics，KPoe 源里某一行的时间戳写大了**（例如本该 20s 写成 100s）：KPoe 不排序，`findActiveLineIndices` 扫到这一行就停，它后面的所有行在 100s 之前都不会激活。[推]
- **am-lyrics 和 lyra，嵌套的短呼应**：长行 A 是 10–30s，短行 B 是 12–13s，下一行 C 在 19s。B 的高亮按"保持到下一行"一直到 19s，这 6 秒里 B 和真正在唱的 A 一样亮。lyra 也一样：B 是锚，锚不看 end。[推]
- **lyra，一句长的主唱下面接 4 句短的和声呼应**：第 4 句开始时主唱被移出活跃窗口，它的词被释放，后半句在屏幕上不再填色。[推]
- **lyra，TTML 的 `<p>` 没按时间排序**：例如起点依次是 10、30、20、40s。pos=25s 时锚还停在 10s 那行，20s 那行不亮；到 30s 才和 30s 那行一起被激活。[推]

### 对我们的建议

- **CA 渲染器**：不要用 YouLy+ 的"子集规则 + 锚取第一行"，也不要像 YouLy+ 那样只往回扫 2 行。已经活动的行，只要还在 `begin ≤ t < 高亮结束` 里，就一直留在活动集里。
- **CA 渲染器**：每个活跃行、每个背景人声组都有自己的音节时钟，**不要**用 lyra 那种"一组一个播放头"。行内音节的重叠和乱序按 am-lyrics 的方式串行化：前一个词在下一个词的起点收尾；同一个词里后一个音节从前一个的结束开始。扫线、抬升、高亮必须用同一套串行化后的时间，不能像 YouLy+ 那样扫线串行化、抬升按原始时间。
- **CA 渲染器**："保持高亮到下一行"只用于没有被更早的活跃行包住的行。被包住的短行（它开始和结束时，都有一条更早开始的行还在唱）唱完 +200ms 就熄灭，不要像 am-lyrics、lyra 那样陪着外层长行一直亮。
- **聚合器**：输出前按 begin 稳定排序，并检查 key 顺序。文档顺序和 begin 顺序不一致时记一条 provenance 警告，key 仍按排序后的顺序编号。

---

## 4. 部分重叠、嵌套、链式重叠，以及阈值

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 行高亮的结束时刻（整条规则） | am-lyrics | 决定一行亮到什么时候 | `rawEnd = max(行 end, 背景人声最晚结束, 行首)`。① 没有下一行，或下一行起点 ≤ 本行起点：rawEnd 晚于行首时取 rawEnd+200，否则取 rawEnd。② 背景人声的尾巴晚于 max(主唱尾, 下一行起点)：截在 max(主唱尾, 下一行起点)，剩下的交给背景人声延续。③ 下一行起点 < rawEnd（重叠）：rawEnd。④ 到下一行的间隔 ≥7s：rawEnd。⑤ 其余：保持到下一行起点 | 200ms、7000ms | [AmLyrics.ts:4170-4207][am-hl] | [码] 最值得照搬的一条 |
| 真重叠和时间噪声 | am-lyrics | 是否把锚留在前一行 | 只有 1 个词拖到下一行起点之后，算尾音噪声，锚直接跳到新行；≥2 个词拖过去，才算真重叠 | >1 个词 | [AmLyrics.ts:3970-4008][am-overlap-words]、[:4057-4063][am-linedata] | [码] |
| 预测提前量 | am-lyrics | 滚动时长就用这个提前量 | `clamp(下一行起点 − 本行结束, 350, 500)`；重叠时差值为负，取 350 | 350–500ms | [AmLyrics.ts:3717-3736][am-lookahead]、[:4085-4097][am-events] | [码] |
| 链式重叠和假间奏 | am-lyrics | — | 间奏用"到目前为止所有人声尾巴的最大值"（含背景人声）来算，链里任何一行的尾巴都会挡住假间奏 | 7000ms | [InstrumentalMotion.ts:22-51][am-gaps] | [码] |
| 词间预填 | am-lyrics | 下一个词提前开始填色 | 只在 0 ≤ 间隔 ≤ 180ms 时预填；重叠（间隔 <0）不预填。预填时长 `clamp(64 + 9×字数, 80, 240)`，且不早于"上一个词结束 −100ms" | 180ms；80–240ms；100ms | [AmLyrics.ts:6076-6138][am-prewipe]、[:6052-6074][am-prewipe-dur] | [码] |
| 嵌套（短行整个落在长行里） | am-lyrics | 同交错 | 同上 | — | — | [推] 走同一套规则 |
| 重叠和尾音的容差 | lyra | 行结束后 350ms 内仍算 active | 同一个 `graceMs` 既当重叠容差，又当尾音容差 | 350ms | [engine.js:23-55][ly-defaults]、[:1064-1083][ly-state] | [码] 没有"实质重叠"判断，任何 >0 的重叠都会让两行同时亮 |
| 伙伴行保护 | lyra | 锚前仍在唱的行顶部不出屏 | 伙伴行离结束还有 >500ms 才拉住滚动 | 500ms | [engine.js:566-612][ly-retarget] | [码] |
| 链式重叠和假间奏 | lyra | — | 间奏用 running max（`prevEnd`）来算 | 2600ms | [engine.js:447-501][ly-build-gap] | [码] |
| 真重叠和噪声 | better-lyrics | 没有专门的重叠阈值，只有 0.54s、0.5s 两个滚动参数 | — | 0.54s、0.5s | [STYLING.md:416-417](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L416-L417) | [文] 没有 am-lyrics 那种"拖过去 >1 个词"的判断 |
| 嵌套、链式重叠和间奏 | better-lyrics | — | "本行开始 − 之前所有行的最晚结束" >5000ms 才补间奏行；用 running max | `INSTRUMENTAL_GAP_MS = 5000` | [segmentMap.ts:4-8](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/segmentMap.ts#L4-L8)、[:61-100](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/segmentMap.ts#L61-L100) | [码] 注释原话 "Lines can overlap (duets, background vocals)" |
| 剪辑版把下一行拉进了间奏 | better-lyrics | — | 间奏让位，裁到下一行开始为止；时长 ≤0 就删 | 时长 ≤0 | [segmentMap.ts:79-83](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/segmentMap.ts#L79-L83)、[segmentMap.selfcheck.ts:66-93](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/segmentMap.selfcheck.ts#L66-L93) | [码] 只处理间奏行；两句唱词被挤成重叠时不管 |
| 一行跨两个分段 | better-lyrics | — | 整行只用开头所在分段的偏移，不把一行拆成两段 | — | [segmentMap.ts:68-76](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/segmentMap.ts#L68-L76) | [码] 行尾的词可能落进被插入或被剪掉的时间里 |
| 词和词之间的重叠 | better-lyrics | 扫光从"词起点 − 0.1×词长"开始，持续 1.6×词长，最后半个词长扫过词尾、进入下一个词的时间；辉光持续 max(1.2×词长, 1.2s) | — | 0.1、1.6、1.2s | [STYLING.md:805-816](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L805-L816) | [文/推] 连续的快词，辉光会叠在一起 |
| 怎样算"真重叠" | YouLy+ | 相邻两行满足 `下一行 start < 本行 end` 就算，严格比较，差 1ms 也算；和活动集比较用 `本行 start < 活动集最大 end` | — | 容差 0ms | [lyricsRenderer.js:3657-3671](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3657-L3671) | [码] 不区分时间噪声 |
| 预测提前量 | YouLy+ | 逐字模式：间隔 = 下一真实行 start − 活动集最大 end，夹到 [200, 750]ms，线性映射成 480–750ms；两行重叠时取 480ms。逐行模式固定 500ms。跳转后重置为 500ms | — | 200、750、480、750ms | [lyricsRenderer.js:24-27](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L24-L27)、[:3628-3631](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3628-L3631)、[:3775-3808](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3775-L3808) | [码] |
| 重叠窗口 | YouLy+ | 重叠窗口时刻 = 当前 + max(250, 提前量 − 150)，逐行模式减 250；和下一行重叠的行用它判断结束，不重叠的行用预测时刻判断（也就是比真实结束早 480–750ms 就失活，再由"保持"规则接住） | — | 逐字 330–600ms，默认约 350ms | [lyricsRenderer.js:3636-3680](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3636-L3680)、[:3194-3197](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3194-L3197) | [码] |
| 滚动阻尼随间隔变化 | YouLy+ | gapT = clamp((下一行 start − 活动集最大 end) ÷ 2500, 0, 1)；ζ = 0.85 + (0.73 − 0.85)·gapT，夹到 [0.3, 0.97] 后按 0.02 取整；重叠时 ζ = 0.85 | — | 0、2500ms；0.85、0.73 | [lyricsRenderer.js:28-31](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L28-L31)、[:3786-3794](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3786-L3794)、[:6380-6385](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L6380-L6385) | [码] |
| 链式小重叠（每对相邻行只重叠几毫秒） | YouLy+ | 子集规则加"锚取第一行"，锚永远落后正在唱的那句一行，上一句一直亮着 | — | — | [lyricsRenderer.js:3812-3879](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3812-L3879) | [码] 推演，已对照代码核对；见下方失败场景 |
| 嵌套（A 包含 B）、超过 3 行同时活动 | YouLy+ | 嵌套时 A、B 同时活动；B 结束后子集规则保持 {A, B}，锚是 A。超过 3 行时锚取 `max(第一行, 最后一行 − 2)` | — | 3 行 | [lyricsRenderer.js:3848-3879](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3848-L3879) | [码] |
| 区分噪声和真重叠（写了但没被调用的 `retimeLyrics`） | YouLy+ | — | 相邻行重叠 >5ms 才并成一簇；簇末到下一行有 >1ms 的间隔时，延长 `min(1300ms, 间隔)`；簇内每行的 end 截到第一个"本行已让开它、或链在此断开"的后续行的 start；调整 ≤1ms 视为没变 | 5ms、1ms、1300ms | [subtitleRetimer.js:7-9](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/subtitleRetimer.js#L7-L9)、[:594-689](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/subtitleRetimer.js#L594-L689) | [码] 现成规则，项目里没用上 |

### 未处理或处理不当

- **YouLy+，链式小重叠让锚整首慢一行**：LRC 转出来的 TTML 常见 end = 下一行 start + 20ms。L2 进来时锚仍是 L1；L1 唱完后 {L2} 是 {L1, L2} 的子集，活动集不更新，L1 一直亮着，L2 整句都不在锚线上；直到 L3 进来，锚才移到 L2。整首歌锚始终慢一行。[码] 推演，已对照代码核对
- **am-lyrics，重叠判断只看"词尾个数"，不看时长**：前一行最后两个短词（例如 "oh oh"）拖过下一行起点 100ms，也会被算成真重叠，锚留在前一行一小会儿。[推]
- **lyra，任何重叠都让两行同时亮**：上一行的尾字比下一行起点晚 30ms，这 30ms 加上 350ms grace，两行一起亮约 0.4s，看起来像闪了一下。[推]
- **四个仓库都没有"整份时间轴系统性偏晚"的概念**：重叠是一行一行判的，不会发现"这个源所有行都比下一行晚 200ms"这种问题。[码]

### 对我们的建议

- **CA 渲染器**：高亮结束直接用 am-lyrics 的五条规则（见上表第一行）。实施方案 §3.4 的"行高亮保持"只写了"间隔 <7s 保持、最后一行多 200ms"，需要补上"同起点不延长"和"背景人声尾巴截断后交给延续"两条。
- **CA 渲染器**：真重叠要同时满足两条：下一行开始后，本行还有 ≥2 个词尾，**并且**拖过去的部分 ≥300ms（数值待截图确认）。只有一个词拖过去（哪怕是长音），或者拖过去不到 300ms，锚都交给新行；旧行照样亮到自己结束。
- **聚合器**：YouLy+ 写了但没调用的 `retimeLyrics` 给了现成的噪声阈值：相邻行重叠 ≤5ms 视为噪声，清洗时截齐。
- **聚合器**：在合成校验里加一条"相邻行重叠统计"：如果一个源 >50% 的相邻行都有 50–300ms 的小重叠，说明它的行尾普遍写晚了，把行尾裁到下一行起点（音节不动），并在 provenance 里记下来。

---

## 5. 其他影响渲染或聚合的情况

### 5.1 背景人声

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 放在主唱前还是后 | am-lyrics | before：放在主唱上方，进场位移 −6px；after：放在下方 | 比较背景人声和主唱**数组里第一个音节**的起点，背景人声更早 → before | — | [AmLyrics.ts:5129-5145][am-bgplace]、[styles:278-285][am-css-bg] | [码] 比的是第一个音节，不是最早的音节 |
| 只在展开时可见 | am-lyrics | 容器高度 0、内容透明；`bg-expanded` 时高度 = 内容高 +4px，`translateY(±6px) scale(…)` → 1；进场 650ms、退场 450ms，`cubic-bezier(0.22,1,0.36,1)` | — | 650ms、450ms | [AmLyrics.ts:4414-4498][am-bgexpand]、[styles:216-276][am-css-bg] | [码] |
| 延续到下一行（carry） | am-lyrics | 把上一行的背景人声容器克隆一份，插到下一行主唱的上方，隐藏原件；只保留一个；持续到下一行结束；退场 450ms（透明 + 上移 6px） | 条件全部满足才延续：背景人声尾 > 现在；背景人声尾 − max(主唱尾, 下一行起点) ≥800ms；主唱已唱完（主唱尾 ≤ max(现在, 下一行起点)）；下一行起点 ≤ 预测时刻；现在 < 下一行结束；同侧；同 agent（缺省放行）；背景人声在主唱之后。时间倒退时全部清除 | 800ms | [AmLyrics.ts:4600-4777][am-carry] | [码] 独有，值得照搬 |
| 背景人声尾巴超出 | am-lyrics | 本行高亮截在 max(主唱尾, 下一行起点)，剩下的部分由延续接力 | 见 §4 第一行第 ② 条 | — | [AmLyrics.ts:4191-4193][am-hl] | [码] |
| KPoe / Spicy 的背景人声 | am-lyrics | — | 行 end 不含背景人声；但高亮结束和间奏判断用到了背景人声的尾巴 | — | [AmLyrics.ts:3114-3216][am-kpoe]、[LyricsSources.ts:144-174][am-spicy] | [码] |
| 括号 | am-lyrics | 原样显示 | 没有去括号的逻辑 | — | — | [推] 全仓库搜不到 |
| 背景人声的逐字运动 | am-lyrics | 中日文背景人声可以逐字上浮；非中日文背景人声从不做长音强调 | `characterMotionMode(text, dur, background=true)` | — | [AmLyrics.ts:7427-7456][am-render-bg]、[:3951-3968][am-motion] | [码] |
| 只有背景人声的行 | am-lyrics | 主唱位置是一个空的逐行音节，下面是背景人声 | 没有主唱音节时取 `<p>` 里非 x-bg 的文本，结果是空串，当作 lineSynced 音节 | — | [AmLyrics.ts:2926-2945][am-ttml-main] | [推] 会渲染出一行空主唱 |
| 位置固定 | lyra | `.lyra-bgv` 块级、0.58em、字重 600、α0.8、上边距 .15em；不论时间先后，都在主唱下方 | — | — | [engine.js:142-143][ly-css-bg]、[:490-496][ly-bg-build] | [码] |
| 背景人声延长行尾 | lyra | 行一直 active，背景人声继续扫字 | `line.end = max(line.end, 背景人声尾)` | — | [ttml.js:229-246][ly-bg-parse]、测试 [test.html:71-83][ly-test-duet] | [码] |
| x-bg 外层自带时间 | lyra | — | 首、末无时间音节用外层的 begin/end 定界，没有外层时间就用 `<p>` 的 | — | [ttml.js:229-246][ly-bg-parse]、测试 [test.html:94-100][ly-test-bgtime] | [码] |
| 背景人声早于 `<p>` begin | lyra | 行没激活前背景人声不动 | 行 start 只用 `<p>` 的 begin，不会因为背景人声更早而前移 | — | [ttml.js:191-249][ly-ploop] | [推] |
| 逐行模式 | lyra | — | 行文本去掉 x-bg 和 x-translation，背景人声组仍收一次 | — | 测试 [test.html:85-92][ly-test-linemode] | [码] |
| 独立播放头 | lyra | 每个背景人声组单独一个播放头 | — | — | [engine.js:1085-1102][ly-sweep-window] | [码] |
| 位置 | better-lyrics | 不论时间先后，背景人声都放在主行下方的背景行 | — | — | [STYLING.md:597](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L597)、[:671](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L671) | [文] |
| 一行里多组背景人声 | better-lyrics | Unison 预览里每组各占一行，`(slow down)` 和 `(come back)` 分开显示；括号保留在文字里 | 每个片段带"是不是背景人声"和"第几组"两个标记 | — | [lyricsPreviewLines.ts:46-68](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/options/unison/lyricsPreviewLines.ts#L46-L68)、[selfcheck:18-45](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/options/unison/lyricsPreviewLines.selfcheck.ts#L18-L45) | [码]；主视图是否也拆成多行 [推] |
| 整行文本里混着背景人声 | better-lyrics | — | 有背景人声时，预览用主唱片段重新拼出主唱文本，说明整行文本含背景人声 | — | [lyricsPreviewLines.ts:46-68](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/options/unison/lyricsPreviewLines.ts#L46-L68) | [推] 送去翻译、罗马音、和 YouTube 比对的文本会混进 "(oh yeah)" |
| 只有背景人声的行、延续到下一行 | better-lyrics | 看不到处理 | — | — | [STYLING.md:671](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L671) | [未] |
| 只在活动行展开 | YouLy+ | 非活动行 `max-height:0; opacity:0; translateY(∓1.4em) scale(0.9)`；活动后展开，opacity 用 0.5×滚动时长、延迟 0.1×，transform 跟随滚动时长；高度变化用 FLIP 补偿 | 字号 0.6em | — | [lyrics.css:273-322](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyrics.css#L273-L322)、[lyricsRenderer.js:4167-4273](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L4167-L4273) | [码] |
| 放在主唱上方还是下方 | YouLy+ | `bkgOverlap` 开着（默认开），并且第一个背景人声词的 start 早于"已渲染的主唱音节里最早的 start"时，放主唱上方；否则放最下方，排在译文之后 | — | 默认 `bkgOverlap: true` | [lyricsRenderer.js:1247-1275](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L1247-L1275)、[:1433-1437](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L1433-L1437)、[settings.js:39](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/settings.js#L39) | [码] "最早主唱 start"只统计文档里排在 x-bg 前面的主唱；x-bg 写在 `<p>` 最前面时，不论时间先后都放上方 |
| 背景人声唱到 `<p>` 的 end 之后 | YouLy+ | 行的活动区间只看 `<p>` 的 begin/end。扫光动画会撑到最晚的音节，但行在 p.end 附近就失活：背景人声收起，剩下的在 250ms 内扫完 | TTML 路径不把背景人声算进行 end；KPoe v1 转 v2 时用全部音节的最早、最晚时间 | 250ms | [parser.js:1270-1273](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L1270-L1273)、[:1507-1519](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L1507-L1519)、[lyricsRenderer.js:5216](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L5216) | [码] |
| 只有背景人声的行、延续到下一行 | YouLy+ | 只有背景人声的行，不活动时是一行空的 [推]；不支持延续到下一行 | — | — | [lyricsRenderer.js:1317-1397](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L1317-L1397) | 延续：[码] 未处理 |
| 括号 | YouLy+ | 逐字渲染背景人声时删掉**所有**括号，不管 `parenthesis="keep"`；中日文拆字时把单独的括号并到相邻字上 | `formatAppleBackgroundVocalsText` 只去首尾括号并尊重 keep，但只用在纯文本字段 | — | [lyricsRenderer.js:585-596](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L585-L596)、[:1174-1177](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L1174-L1177)、[parser.js:340-386](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L340-L386) | [码] keep 在渲染里不起作用 |
| 扫线、强调、译文、关闭逐字 | YouLy+ | 背景人声有自己的扫线轨道，和主唱共用行首作原点；不做长音强调；译文显示成"主译文 (背景人声译文)"；关闭逐字后，背景人声连括号一起留在整行文本里 | 整行文本按文档顺序拼接全部音节，含背景人声 | — | [lyricsRenderer.js:5193-5204](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L5193-L5204)、[:1365-1366](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L1365-L1366)、[lyricsManager.js:414-417](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsManager.js#L414-L417)、[:627-638](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsManager.js#L627-L638) | [码] |

### 5.2 时间异常：零、负、缺失、越界、行内空隙

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| span 缺 begin 或 end | am-lyrics | — | 用 `<p>` 的 begin/end 补；`end = max(begin, end)` 防止负时长 | — | [AmLyrics.ts:2900-2923][am-ttml-main] | [码] 缺 begin 的音节落到行首，可能乱序 |
| `<p>` 缺 begin / end | am-lyrics | — | 缺 begin：取主唱音节的最早起点。缺 end：先用 begin。最后行 end = max(`<p>` end, 行首, 所有主唱和背景人声音节的 end) | — | [AmLyrics.ts:3015-3043][am-ttml-end] | [码] |
| 负时间 | am-lyrics | — | `parseTTMLTime` 钳到 ≥0 | — | [AmLyrics.ts:2668-2699][am-time] | [码] |
| KPoe 零时长 | am-lyrics | — | 整行只有 1 个音节且时长为 0 → 拉到行尾，当作逐行；多个音节里的零时长音节（空格、逗号）→ 瞬时，不拉长 | — | [AmLyrics.ts:3133-3158][am-kpoe] | [码] |
| KPoe 的时间单位 | am-lyrics | — | 非整数当作秒（×1000），整数当作毫秒；负整数钳 0，负小数不钳 | — | [AmLyrics.ts:3219-3230][am-toms] | [码] 有歧义，见下方失败场景 |
| 零时长的渲染 | am-lyrics | 词的亮边至少 1ms；回退路径里音节动画时长为 0 时改用 300ms | — | 1ms、300ms | [AmLyrics.ts:5712-5713][am-wipe]、[:6203-6297][am-sylanim] | [码] |
| 行内空隙 | am-lyrics | 共享亮边在两个音节之间停住（插入保持关键帧） | — | — | [AmLyrics.ts:5806-5829][am-wipe-stops] | [码] |
| 音节早于行首 | am-lyrics | 行激活前不动；激活那一刻按真实时间一次补齐 | — | — | — | [推] |
| 无时间音节 | lyra | — | 起点继承前一个音节的结束（第一个从 0 开始）；结束取下一个有时间音节的起点；end < start 时夹平 | — | [ttml.js:89-116][ly-towords] | [码] 第一个无时间音节从 0 开始是 bug，见下方 |
| 行缺 end | lyra | — | 取下一行起点（不小于本行起点），末行 +5s；JSON 逐行同理 | 5000ms | [ttml.js:251-261][ly-ends]、[:268-336][ly-json] | [码] |
| 词时长下限 | lyra | 1ms | — | 1ms | [engine.js:914-961][ly-sweepgroup] | [码] |
| 行内空隙 | lyra | 播放头停在空隙前：下一个音节还没开始，就不亮 | — | — | [engine.js:981-993][ly-sylwalk] | [码] |
| `dur` 属性 | lyra | — | `<p>`、`<span>` 的 `dur` 不读；只把 `<body dur>` 当曲长 | — | [ttml.js:191-249][ly-ploop]、[:258][ly-ends] | [码] |
| 只有逐行时间 | am-lyrics | 整行一起亮：未唱时 opacity 0.55，`active` 或 `pre-active` 时 1，200ms ease-out；不抬升。`pre-active` 在预测滚动时就加上，所以逐行歌词比行首提前 350–500ms 亮起；滚动目标换行时，上一句逐行行立刻熄灭 | 整行一个 lineSynced 音节 | 0.55、200ms | [styles:1270-1290][am-css-linesync]、[AmLyrics.ts:4828-4909][am-focus] | [码] |
| 只有逐行时间 | lyra | 默认整行一次性变亮（`.lyra-linemode`），不扫；可选 `lineRipple` 合成 60ms 的逐词错开，默认关（作者注释说读起来一卡一卡） | 整行当成一个词 | 60ms | [engine.js:117-123][ly-css-linemode]、[:469-489][ly-build-line] | [码] |
| 只有逐行时间 | better-lyrics | 不扫光；词按 50ms 间隔依次淡入，每个淡入 0.33s | — | 50ms、0.33s | [STYLING.md:224](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L224)、[:414-415](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L414-L415)、[:717](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L717) | [文] |
| YouTube 字幕缺时长 | better-lyrics | — | 时长字段缺了不补，直接是空值 | — | [ytCaptions.ts:79-83](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providers/ytCaptions.ts#L79-L83) | [推] |
| begin = end、只有 dur、时长为负 | YouLy+ | 时长为负的行 end 等于 start，永远不会活动 | begin 等于 end 时 end 加 1ms；**只有 end 缺失时**才用 begin + dur；时长取 max(0, end − begin) | 1ms | [parser.js:682-712](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L682-L712) | [码] am-lyrics、lyra 都不读 `dur`；better-lyrics 看不到 |
| `<p>` 缺 begin 或 end | YouLy+ | 逐行（没有 span）时永远不亮 | 有带时间的 span：用**文档里第一个**词的 begin 和**最后一个**词的 end，不是最早和最晚；没有 span：时间和时长都设为 0 | — | [parser.js:1305-1320](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L1305-L1320)、[:1360-1364](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L1360-L1364) | [码] |
| span 只有 end；越界或过短的音节 | YouLy+ | 只有 end 的 span 变成 0 秒、0 时长的音节，扫线瞬间完成；其他越界音节不修正 | 只记进 `validationWarnings`：早于行首、晚于行尾、时长 ≤9ms；之后没人用它 | 9ms | [parser.js:729](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L729)、[:901-916](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L901-L916) | [码] |
| 音节早于行首、晚于行尾 | YouLy+ | 早于行首：扫线夹到行首。晚于行尾：动画撑到最晚的音节，但行按自己的 end 失活，剩下的在 250ms 内压缩扫完 | — | 250ms | [lyricsRenderer.js:5216](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L5216)、[:6203](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L6203) | [码] |
| 各类源的时长兜底 | YouLy+ | — | LRC：行时长 = 下一条 − 本条，末行 5000ms，最后一个字补到行尾。LRCLIB：末行 +5s。YTM：end ≤ start 时取下一行，没有就 +4s。YouTube 字幕：事件无时长取下一事件，没有就 3000ms；片段无偏移按 +200ms 递推；音节时长 ≤0 取 200ms | 5000、4000、3000、200ms | [parser.js:131-178](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L131-L178)、[dataParser.js:194-305](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/utils/dataParser.js#L194-L305) | [码] |
| 行内空隙 | YouLy+ | 扫线停在上一音节右缘加 lead。lead：行末整条软边；词内子音节 ≤2 字 0.25 倍，否则 0.12 倍；整词 ≤2 字 0.5 倍，否则 0.25 倍；中日文单字 0 | — | 软边 0.88em | [lyricsRenderer.js:4447-4470](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L4447-L4470) | [码] |
| 极短的音节 | YouLy+ | 每个活动音节的起止都是唤醒点；离下次 <16ms 用 rAF，否则用 4–1000ms 的定时器；错过的音节下一次刷新补成"已唱完"，抬升不丢 | — | 16ms、1000ms | [lyricsRenderer.js:3188-3311](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3188-L3311) | [码] |

### 5.3 间奏、前奏、尾奏、末句、空行

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 间奏 | am-lyrics | 三点 | 间隔从"所有人声尾巴（含背景人声）的最大值"算到下一行起点，≥7000ms 才插入 | 7000ms | [InstrumentalMotion.ts:22-51][am-gaps] | [码] |
| 前奏、尾奏 | am-lyrics | 前奏三点；**没有尾奏** | 首行起点 ≥7000ms → [0, 首行起点] | 7000ms | [InstrumentalMotion.ts:22-29][am-gaps] | [码] |
| 间隔 <7s | am-lyrics | 上一行保持高亮到下一行起点 | 见 §4 第一行第 ⑤ 条 | 7000ms | [AmLyrics.ts:4200-4206][am-hl] | [码] |
| 末行 | am-lyrics | 高亮到 rawEnd+200；之后 footer（来源和词曲作者）激活并滚动到 footer | 末行 end + 200ms 之后 footer 激活 | 200ms | [AmLyrics.ts:4185-4188][am-hl]、[:3364-3412][am-footer] | [码] |
| LRC 空行 | am-lyrics | — | 空行跳过，但它的时间戳仍作为上一行的结束，自然形成空隙；末行 +5s | 5000ms | [AmLyrics.ts:2300-2358][am-lrc] | [码] 正确利用了"空行 = 结束标记" |
| 全部时间为 0 | am-lyrics | 当纯文本：不滚动、不高亮 | 所有行 begin、end 都是 0 → unsynced | — | [AmLyrics.ts:3944-3949][am-unsynced] | [码] |
| 间奏 | lyra | 三点逐颗点亮 | 两行之间 ≥2600ms → [上一行尾 +200, 下一行首 −150]；用 running max | 2600ms | [engine.js:447-501][ly-build-gap] | [码] |
| 前奏、尾奏 | lyra | 三点 | 前奏：首行 ≥4000ms → [0, 首行 −150]。尾奏：曲长 − 末行尾 ≥ 2600+1500ms → [末行尾 +300, 曲长 −400] | 4000ms、4100ms | [engine.js:447-460][ly-build-gap]、[:503-508][ly-outro] | [码] 四个仓库里只有它和 better-lyrics 做尾奏 |
| 锚行不看 end | lyra | 锚行总是 active，直到下一项开始，所以间隔 <2.6s 时自然"保持到下一句" | — | — | [engine.js:1064-1083][ly-state] | [码] |
| 空行 | lyra | 不建元素 | 没有文本、词和背景人声的行跳过，但会把 `prevEnd` 推到 max(prevEnd, 这一行的 end，没有 end 就用 start) | — | [engine.js:447-501][ly-build-gap] | [码] |
| LRC 的行尾 | lyra | LRC 中间**永远不出间奏点**，上一行一直亮到下一句 | 行尾 = 下一行起点；空时间戳行（常用作结束标记）的 end 也是下一行起点，`prevEnd` 被它推到下一行起点，间隔被吞掉 | — | [ttml.js:338-387][ly-lrc] | [推] 按代码推演 |
| 末行 | lyra | 没有 end 时 +5s；有 `<body dur>` 时可能出尾奏点 | — | 5000ms | [ttml.js:251-261][ly-ends] | [码] |
| 间奏 | better-lyrics | 默认是一个音符图标，可换成 AM 式三点逐颗点亮或任意字符；可设空闲透明度和 1.5s 一次的脉动；填充淡入 150ms | 解析器把 **>5000ms** 的空白补成间奏行，前奏、中间、尾奏都算 | 5000ms | [segmentMap.ts:4-8](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/segmentMap.ts#L4-L8)、[STYLING.md:1373-1400](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L1373-L1400)、[lyricsPreviewLines.selfcheck.ts:14-15](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/options/unison/lyricsPreviewLines.selfcheck.ts#L14-L15) | [码/文] |
| 尾奏 | better-lyrics | — | 尾奏补到**当前播放的那个版本**的时长；曲长也传给解析器 | 剩余 >5000ms | [segmentMap.ts:102-109](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/segmentMap.ts#L102-L109)、[ttmlSource.ts:36-38](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providers/ttmlSource.ts#L36-L38)、[lyrics.ts:405-410](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/lyrics.ts#L405-L410) | [码] |
| 整首只有 "[Instrumental Only]" | better-lyrics | 可选当成没有歌词（开关默认关） | 正则 `^\[?instrumental\s*only\]?$`，不分大小写，并且整首只有这一行 | 1 行 | [lyrics.ts:39](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/lyrics.ts#L39)、[:65-68](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/lyrics.ts#L65-L68)、[:480](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/lyrics.ts#L480) | [码] 只认英文 |
| 卡拉 OK 前奏标题卡 | better-lyrics | 显示歌名、歌手和 "Written by" | 首句开始 ≥5s 才出；0.5s 时出现；首句前 2.5s 消失；第 0 行就是间奏行时，前奏过半就让给间奏 | 5s、0.5s、2.5s、1/2 | [titleCard.ts:1-21](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/karaoke/titleCard.ts#L1-L21)、[titleCard.selfcheck.ts:7-18](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/karaoke/titleCard.selfcheck.ts#L7-L18)、[stage.ts:72-74](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/karaoke/stage.ts#L72-L74) | [码] |
| 末句之后 | better-lyrics | 作者署名行从 0.2 亮到 0.85，并成为滚动焦点；往回拖进度时焦点还给歌词 | — | 0.2、0.85 | [STYLING.md:1272-1279](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L1272-L1279) | [文] |
| 全部开始时间为 0 | better-lyrics | 当作不同步歌词，显示"没有同步歌词" | 每一行的开始时间都是 0 才这样判 | — | [injectLyrics.ts:185-193](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/injectLyrics.ts#L185-L193)、[:268-270](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/injectLyrics.ts#L268-L270) | [码] 只认"全为 0"这一种假时间戳，不检查单调 |
| 不同步歌词自动慢滚 | better-lyrics | 每行 3.5s，到底停 1.5s，0.6s 回顶，顶部停 0.8s | — | 3.5、1.5、0.6、0.8s | [STYLING.md:428-432](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L428-L432) | [文] |
| "没有歌词"占位 | better-lyrics | 一行文字 | 开始和时长都为 0，靠第一行文字识别 | — | [lyrics.ts:421-438](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/lyrics.ts#L421-L438)、[viewLyrics.ts:21-24](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/viewLyrics.ts#L21-L24) | [码] |
| 前奏和行间间奏 | YouLy+ | 三颗点各占 1/3，前 30% 空等、后 70% 点亮；呼吸 1.1↔0.9，4s 一周期；结束动画 0.8s，等 850ms 后收起布局 | 首行 ≥7.0s → [0, 首行 − 0.5s]。下一行 start − 本行 end ≥7.0s → [end + 0.31s, 下一行 − 0.5s]。**只比较文档里相邻的两行**，不看仍在唱的长句和背景人声尾巴 | 7s、0.31s、0.5s、850ms | [lyricsRenderer.js:2632-2766](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L2632-L2766)、[lyrics.css:541-600](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyrics.css#L541-L600) | [码] |
| 尾奏与末行 | YouLy+ | 尾奏不插间奏点。末行用"当前 + 200ms ≥ end"判断结束，并且不延迟失活，所以**在 end 前 200ms 就失活**，背景人声尾巴被截掉。末行 end + 0.8s 出现词曲作者块，它成为锚行 | 用文档里最后一行的 end | 200ms、0.8s | [lyricsRenderer.js:2088-2112](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L2088-L2112)、[:3636-3680](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3636-L3680) | [码] |
| 行保持到下一句 | YouLy+ | 新活动集为空时保留旧行，直到"当前 − 最大 end ≥ 1000ms"；下一句提前激活时取代上一句，上一句没填满的部分在 250ms 内扫完 | — | 1000ms、250ms | [lyricsRenderer.js:3747-3773](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3747-L3773) | [码] 比 am-lyrics "间隔 <7s 就保持到下一句"短很多 |
| 空行与器乐标记 | YouLy+ | — | LRC 空行先参与时长计算再被过滤，等于给上一行打了结束标记。"♪"：LRCLIB、YTM、YouTube 字幕会过滤；本地和 Unison 的 LRC 不过滤，显示成一行 "♪"。空 `<p>` 丢弃 | — | [parser.js:151-191](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L151-L191)、[dataParser.js:206](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/utils/dataParser.js#L206) | [码] 空行当结束标记值得借鉴 |

### 5.4 重复行、多时间戳、LRC 细节

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 一行多个时间戳 | am-lyrics | 第二个时间戳原样显示在正文里 | **只认第一个**：正则 `^\[(\d{1,3}):(\d{2})\.(\d{2,3})\]\s?(.*)$` | — | [AmLyrics.ts:2300-2324][am-lrc] | [码] |
| `[mm:ss]`、`[mm:ss:xx]` | am-lyrics | — | 不匹配，整行丢弃 | — | [AmLyrics.ts:2300-2324][am-lrc] | [码] |
| 行不按时间排列 | am-lyrics | — | 不排序，行尾 = 文件里下一行的起点，可能小于本行起点 | — | [AmLyrics.ts:2326-2331][am-lrc] | [码] 不排序；[推] 会出现负时长 |
| 同时间戳两行 | am-lyrics | 前一行永远不亮 | 前一行 end = 起点；高亮规则 ① 里 rawEnd 不晚于行首，不加 200ms，高亮时长为 0 | — | [AmLyrics.ts:2326-2331][am-lrc]、[:4185-4188][am-hl] | [推] 常见于"原文 + 译文同戳"的 LRC |
| `[offset:]` | am-lyrics | — | 不支持 | — | [AmLyrics.ts:2300-2358][am-lrc] | [码] |
| 一行多个时间戳 | lyra | — | 展开成多行，逐字时间按"本戳 − 首戳"平移；再按起点排序 | — | [ttml.js:338-387][ly-lrc]、测试 [test.html:194-207][ly-test-lrc] | [码] |
| 时间戳前面的无戳文本 | lyra | — | 保留为第一个词，时间取行戳 | — | [ttml.js:338-387][ly-lrc]、测试 [test.html:194-207][ly-test-lrc] | [码] |
| `[offset:+N]` | lyra | — | 单位毫秒，正值表示提前；只认第一个 offset 标签；平移后钳到 ≥0 | — | [ttml.js:338-387][ly-lrc]、测试 [test.html:133-134][ly-test-offset] | [码] |
| 同时间戳两行 | lyra | 前一行只在 350ms grace 里亮一下，后一行成为主行 | 前一行 end = 起点（0 时长） | — | [ttml.js:338-387][ly-lrc]、[engine.js:1064-1083][ly-state] | [推] 网易云式"原文 + 译文同戳"会让译文变成主行 |
| 增强 LRC 的词尾 | lyra | — | 词尾 = 下一个词起点，最后一个词到行尾 | — | [ttml.js:338-387][ly-lrc] | [码] |
| 同时间戳两行 | YouLy+ | LRC：排序后第一行 end 等于 start，永远不亮。TTML：begin 相同的两行都活动。副歌不去重 | — | — | [parser.js:148-161](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L148-L161) | [码] |
| 一行多个时间戳 | YouLy+ | — | `[t1][t2]text` 展开成多条，但**逐字时间不跟着平移**，第二次出现的那一行音节还停在第一次的时间；LRCLIB 只认第一个时间戳，其余留在文本里 | — | [parser.js:120-150](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L120-L150)、[dataParser.js:179-190](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/utils/dataParser.js#L179-L190) | [码] |
| 时间戳格式、结束标签、`[offset:]` | YouLy+ | — | 必须两位分钟、两位秒、2–3 位小数，LRCLIB 只认 `.` 小数：`[1:02.34]`、`[00:12]`、`[100:00.00]` 整行丢失。行末的结束标签被忽略，最后一个字延到下一行开始。`[offset:N]` 从所有时间戳里减掉 N；LRCLIB 不读 offset | — | [parser.js:14-42](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L14-L42)、[:78-118](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L78-L118) | [码] |
| 署名、段落标记、括号背景人声 | YouLy+ | 正文里的"作词：…"、"[Chorus]"照常显示；LRC 里的括号原样留在主唱文本 | LRC 元数据标签行跳过；LRC 没有背景人声的概念 | — | [parser.js:18-57](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L18-L57) | [码] |

### 5.5 文本与文字系统：CJK、RTL、标点、空白、emoji

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 断词 | am-lyrics | — | 音节以空白结尾，或下一个音节以空白开头，就在这里断词 | — | [AmLyrics.ts:4019-4028][am-linedata] | [码] |
| 空白文本节点 | am-lyrics | — | span 后面紧跟以空白开头的文本节点 → 给这个音节补一个空格（= 词边界）。**换行缩进也算**，美化排版的 TTML 会把每个音节拆成一个词 | — | [AmLyrics.ts:2900-2909][am-ttml-main] | [推] |
| 允许词内折行 | am-lyrics | `allow-break` | 词长 ≥16 字符，或者含汉字、假名、韩文 | 16 字符 | [AmLyrics.ts:7598-7613][am-render-main] | [码] |
| 运动分流 | am-lyrics | 含 U+0590–08FF → 不拆字；含汉字或假名且 ≥2 字 → 逐字上浮；其余（含韩文）非背景人声、≥1000ms、≤7 字 → 长音强调 | — | 1000ms、7 字 | [AmLyrics.ts:3951-3968][am-motion] | [码] |
| 韩文的软边 | am-lyrics | 填色软边的 CJK 判定**包含**韩文（U+AC00–D7AF），用 0.3em；运动分流**不含**韩文 | — | 0.3em | [AmLyrics.ts:5666-5766][am-wipe]、[:5477-5498][am-wipeshape] | [码] 两处不一致；是否有意 [未] |
| 标点 | am-lyrics | — | 计算词尾时去掉非 word-like 的段（`.,!?;:…。，！？、`） | — | [AmLyrics.ts:3970-4008][am-overlap-words] | [码] |
| RTL | am-lyrics | 整行 RTL，填色方向翻转；RTL 行开罗马音时改成单独一行计时罗马音 | `<p dir="rtl">`，或语言是 ar、dv、fa、he、ku、ps、ur、yi | — | [AmLyrics.ts:2701-2707][am-rtl]、[:3015-3043][am-ttml-end]、[:7458-7462][am-render-bg] | [码] |
| 全空白的源 | am-lyrics | — | 所有音节都是空白的源直接丢掉 | — | [AmLyrics.ts:1359-1378][am-merge] | [码] |
| emoji | am-lyrics | 拆字用 `Array.from`，按码位拆，ZWJ 组合 emoji 会被拆开 | — | — | [AmLyrics.ts:7642-7663][am-render-main] | [推] |
| 空白语义 | lyra | — | span 之间的空白文本节点 = 词边界，相邻 span = 同一个词。换行缩进**不算**边界，除非整份文档里一个普通空格也没有（`nlBoundary`，每份文档判一次；span 文本首尾带空格也算"有空格"的证据）。`<br>` 是边界 | — | [ttml.js:55-87][ly-collect]、[:171-189][ly-nl]、测试 [test.html:44-69][ly-test-ws]、[:102-108][ly-test-ws2] | [码] 四个仓库里最稳的空白处理 |
| CJK | lyra | 没有专门处理：逐字 span 之间没有空格 → 整行成了一个词，整行一起抬升，横向放大限 4px | — | 4px | [engine.js:837-874][ly-lift] | [推] |
| RTL | lyra | 每行 `dir=auto`；`:dir(rtl)` 时渐变 270deg、原点在右；连写文字（U+0591–08FF 等）不做字母波 | — | — | [engine.js:340-372][ly-wave]、[:114-116][ly-css-rtl]、[:78-80][ly-css-duet] | [码] 混排时整行一个方向，RTL 行里的拉丁词也从右往左扫 [推] |
| 长音字母波 | lyra | 一个音节的时长平均分给它的字母 | 词长 ≥1000ms，**并且最长的单个音节** ≥ max(650, 1.6 × 全曲音节时长中位数)，字形 3–12 个 | 1000ms、650ms、1.6×、3–12 | [engine.js:340-372][ly-wave]、[:428-442][ly-wavegate] | [码] 用"本曲相对阈值 + 最长单音节"排除多音节长词，值得借鉴 |
| emoji | lyra | `Array.from` 按码位拆字母 | — | — | [engine.js:340-372][ly-wave] | [推] |
| 超长单词 | better-lyrics | 超过 20 个字符时每 10 个字符插一个可断点，允许词内换行；这类词不做 wobble | — | 每 10 字符、>20 字符 | [STYLING.md:424](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L424)、[:720-730](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L720-L730) | [文] 其余的词都不可断 |
| 长音 | better-lyrics | 时长 >1500ms 的词标 `data-long-word`；逐字母浮动到波峰时放大到 1.11；字母数超过上限的词不算长音 | — | 1500ms、1.11 | [STYLING.md:423](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L423)、[STYLING-SKILL.md:357-358](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING-SKILL.md#L357-L358) | [文] |
| RTL | better-lyrics | 含 RTL 文字的行交给浏览器排双向顺序，不倒转 DOM；渲染器按词移动，扫光和 wobble 照常工作 | — | — | [STYLING.md:1123-1143](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L1123-L1143)、[:791](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L791) | [文] |
| 花体拉丁（西里尔、希腊字母冒充） | better-lyrics | — | 依次在词、行、整首三层比较"真拉丁字母"和"冒充字母"的数量，平局就看上一层；用来决定要不要请求罗马音 | 多数 | [nonLatinScript.ts:3-46](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/nonLatinScript.ts#L3-L46)、[selfcheck:4-48](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/nonLatinScript.selfcheck.ts#L4-L48) | [码] 测试覆盖 "Hе"、"Нi"、"Lеt's"、"Rock-н-ролл"、"Tシャツ" |
| 空白就是内容 | better-lyrics | — | 片段之间的空格、行内多出来的空白都原样保留；`self-`、`a`、`ware` 三段之间没有空格，就是一个词 | — | [ttmlLayout.ts:4-5](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/options/unison/ttmlLayout.ts#L4-L5)、[ttmlLayout.selfcheck.ts:7-55](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/options/unison/ttmlLayout.selfcheck.ts#L7-L55) | [码] |
| 长行折行 | YouLy+ | 原生排版。以下情况切成新的视觉行：`offsetTop` 跳变 > max(6px, 0.6×行高)；文字方向变化；横向回退 >2px。每个视觉行一条扫线；下一视觉行开头是拉丁或注音时，本行末端在它开始时吸附 | — | 6px、0.6、2px | [lyricsRenderer.js:5347-5383](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L5347-L5383)、[:5441-5468](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L5441-L5468) | [码] 值得借鉴 |
| 中日文视觉行的行末 | YouLy+ | 每个视觉行的最后一个字，扫线延长到 min(行尾, 末字 end + 500ms)，软边推出行外 | — | 500ms | [lyricsRenderer.js:4561-4573](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L4561-L4573)、[:5427-5431](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L5427-L5431) | [码] |
| 词内断行、连字符 | YouLy+ | 去掉空白后 ≥16 字符、或含中日韩文字的词允许换行；音节是 inline-block，只能在音节之间断；词组 ≥12 字符且音节以 `-` 结尾时拆成多个视觉词 | — | 16、12 字符 | [lyricsRenderer.js:1122-1142](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L1122-L1142)、[:1388](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L1388) | [码] |
| 中日文拆字、分词 | YouLy+ | 只有全是汉字、假名、ー或标点，且 ≥2 字形的音节才拆；按 canvas 宽度（固定 `400 16px sans-serif`）比例分时间；韩文、中英混合的音节不拆。分词只看空白、`isLineEnding` 和主唱/背景人声切换，没有空格的中日文整行是一个词组 | — | 2 字形 | [lyricsRenderer.js:579-647](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L579-L647)、[:1321-1338](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L1321-L1338) | [码] |
| 标点 | YouLy+ | 拆字形时把句末标点并进前一个字形；纯标点行没有特殊处理，并被当成拉丁文，所以不显示罗马音 | — | — | [lyricsRenderer.js:13-66](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L13-L66) | [码] |
| emoji、组合字符 | YouLy+ | 拆字形用默认粒度（grapheme）的 `Intl.Segmenter`，ZWJ 组合 emoji 不会被拆开 | — | — | [lyricsRenderer.js:13-66](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L13-L66) | [码] am-lyrics、lyra 按码位拆；better-lyrics 看不到 |
| RTL、双向文字、阿拉伯连写 | YouLy+ | 有 RTL 字符、并且首个字母也是 RTL 时整行 rtl；一行里同时有 RTL 和其他文字时，按词包上 `bidi-rtl` / `bidi-ltr` 容器；扫线方向按**实际显示的文字**决定；RTL 不做强调；阿拉伯文连写的相邻音节合并成一个单元，填色按各段宽度推进 | — | — | [lyricsRenderer.js:84-135](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L84-L135)、[:1290-1305](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L1290-L1305)、[:4350-4354](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L4350-L4354) | [码] 值得借鉴 |
| 长音强调 | YouLy+ | 触发：不是背景人声、不是 RTL、不是纯中日文、字形 1–7 个、各音节时长**之和** ≥1000ms。参数：逐字延迟 = min(d/n×0.4, 0.4s)，hold = 2d/n，response = min(3, d)，强度 = clamp(d−1, 0, 1)，辉光 = 0.45×clamp((d−1)/0.5)，放大 1 + 0.1×强度×包络；行提前失活时 ≤500ms 落回 | — | 7 字形、1000ms、500ms | [lyricsRenderer.js:1364-1372](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L1364-L1372)、[:5746-5789](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L5746-L5789)、[:5912-5942](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L5912-L5942) | [码] 判定用时长之和、参数用首尾跨度，两者不一致；中英混排又没空格的词组也可能被强调 |

### 5.6 TTML 格式怪癖

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 命名空间前缀 | am-lyrics | — | 按带前缀的名字取：`ttm:agent`、`ttm:role`、`itunes:key`、`itunes:songPart`、`xml:lang`；另外认 lrc.red 命名空间里的 key 和 songPart | — | [AmLyrics.ts:2709-2839][am-ttml] | [码] 前缀换了就全取不到 |
| 时钟格式 | am-lyrics | — | 支持 `数值 + ms/h/m/s`（允许负号）和 1–3 段 clock；负值钳 0。帧 `f`、tick `t`、4 段 SMPTE 不支持，退回默认值（`<p>` begin 退回 0） | — | [AmLyrics.ts:2668-2699][am-time] | [码] |
| `dur` 属性 | am-lyrics | — | `<p>`、`<span>` 的 `dur` 都不读 | — | [AmLyrics.ts:2817-2824][am-ttml] | [码] |
| 缺 `itunes:key` | am-lyrics | — | 行保留，但译文和音译挂不上 | — | [AmLyrics.ts:2817-2824][am-ttml]、[:2947-3013][am-roma]、[:3025-3043][am-ttml-end] | [码] |
| 嵌套 span | am-lyrics | 文本可能重复 | `getElementsByTagName('span')` 拿到所有后代并逐个当音节：没有时间的包装 span 会把子 span 的文本再算一遍 | — | [AmLyrics.ts:2841-2945][am-ttml-main] | [推] |
| AMLL 内联 `x-translation`、`x-roman` | am-lyrics | 译文被当成歌词显示 | 只认 `x-bg`，其他 role 的 span 都当主唱音节 | — | [AmLyrics.ts:2841-2945][am-ttml-main] | [推] |
| 多种语言的译文 | am-lyrics | 只显示一种 | 所有 `<translation>` 的 `text[for]` 写进同一张表，后出现的覆盖前面的；不看 `xml:lang`，也不看 `type`（subtitle 还是 replacement） | — | [AmLyrics.ts:2747-2757][am-ttml] | [码] |
| 逐音节音译 | am-lyrics | — | 只收带 begin 的 span；背景人声的音译 span 也会混进主唱的音译序列 | — | [AmLyrics.ts:2761-2812][am-ttml] | [推] |
| songPart | am-lyrics | 不用于渲染 | 只读直接父 div；只在导出 TTML 时用到 | — | [AmLyrics.ts:2830-2839][am-ttml]、[:7056-7113][am-export] | [码] |
| 畸形 XML | am-lyrics | — | 不检查 `parsererror`；解析失败时一般得到空的行列表 | — | [AmLyrics.ts:2709-2714][am-ttml] | [推] |
| `xml:space`、`automaticallyCreated`、`leadingSilence`、`lyricOffset` | am-lyrics | — | 都不读 | — | — | [码] 全仓库没有引用 |
| 命名空间前缀 | lyra | — | 一律按 localName 匹配（`ttm:`、`itunes:`、`amll:`、无前缀都认），根元素带前缀也行 | — | [ttml.js:38-52][ly-attr]、测试 [test.html:110-116][ly-test-prefix] | [码] |
| 时钟格式 | lyra | — | `h/m/s/ms` 后缀、1–3 段 clock、裸秒，同一份文档里可以混用 | — | [ttml.js:16-36][ly-clock]、测试 [test.html:31-42][ly-test-clock] | [码]；"12f""100t" 会被 `parseFloat` 当成秒，负值不钳 [推] |
| 嵌套 span | lyra | — | 没有 begin 且含 span 的包装 → 递归展开；**有** begin 的 span 取整段 `textContent` 当一个音节，子 span 的时间丢失 | — | [ttml.js:55-87][ly-collect] | [码] |
| AMLL 内联译文、音译 | lyra | 不渲染 | 解析时跳过 | — | [ttml.js:55-87][ly-collect] | [码] |
| 修复畸形输入 | lyra | — | 去 BOM；有 `parsererror` 时先转义裸 `&` 再解析；还不行就把 `\"` 还原（TTML 被当成 JSON 字符串转义过）；仍失败返回 null | — | [ttml.js:126-139][ly-repair]、测试 [test.html:129-131][ly-test-escape] | [码] |
| 缺 key | lyra | — | 行保留；key 只存不用 | — | [ttml.js:191-249][ly-ploop] | [码] |
| 逐字还是逐行 | lyra | — | 有任何音节 `end > start` 并且 `itunes:timing ≠ line` → 逐字；音节全是零时长 → 当逐行 | — | [ttml.js:201、216][ly-ploop]、[:259-260][ly-ends] | [码] |
| songPart | lyra | 不用于渲染 | 读 `<p>` 或其父元素上 localName 为 `songPart` 的属性 | — | [ttml.js:191-249][ly-ploop] | [码] |
| 没有时间的 TTML | better-lyrics | 当作没有歌词（Unison 预览另有兜底，显示段落文字） | `itunes:timing="None"` 或 `<p>` 没有 begin 时，braccato 直接跳过这些行，整份解析为 0 行 | — | [lyricsPreviewLines.selfcheck.ts:62-68](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/options/unison/lyricsPreviewLines.selfcheck.ts#L62-L68)、[ttmlSource.ts:40-47](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providers/ttmlSource.ts#L40-L47) | [码] 有正文也会被丢掉 |
| 各种不规范写法 | better-lyrics | — | 都接受：行上没有 `itunes:key`；不带单位的秒数 `1.0`；多个 `<div>`；根元素带命名空间前缀；TTML 套在 JSON 里又转义过一层 | — | [lyricsPreviewLines.selfcheck.ts:12-45](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/options/unison/lyricsPreviewLines.selfcheck.ts#L12-L45)、[ttmlMetadata.selfcheck.ts:82-92](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/options/unison/ttmlMetadata.selfcheck.ts#L82-L92)、[unified.ts:563-572](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providers/unified.ts#L563-L572) | [码] 和 AMLL 系不同，没有 key 的行不会被丢 |
| 其他工具写的元数据 | better-lyrics | — | 认 AMLL 和 Composer 的键：musicName、artists、album、isrc、ytVideoId；ISRC 先规范化再校验 | — | [ttmlMetadata.ts:46-78](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/options/unison/ttmlMetadata.ts#L46-L78) | [码] |
| 作者署名、QRC 开头的署名行 | better-lyrics | 最后一行之后加 "Written by" | 作者取自 TTML、LRC、QRC 的元数据；解析 QRC 时传入歌名和歌手，推测是用来剔除开头的署名行 | — | [unified.ts:540-560](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providers/unified.ts#L540-L560) | [推] |
| 空白节点和词边界 | YouLy+ | — | 不含换行的空白拼到前一个音节，形成词边界；**只有换行缩进的文本节点直接丢掉**；第一个 span 之前的文本也丢掉；不处理 `xml:space` | — | [parser.js:755-830](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L755-L830)、[:854-878](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L854-L878) | [码] 美化排版的 TTML（span 之间只有换行缩进）整行粘成一个词，和 am-lyrics 正好相反 |
| 时钟格式 | YouLy+ | — | 支持 `hh:mm:ss.fff`、`ss.fff`、`12.345s`、`500ms`；带帧的四段格式返回 −1；`1.5m` 这类后缀被当成秒 | — | [parser.js:283-338](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L283-L338) | [码] 只处理了一部分 |
| 缺 key、嵌套 span、AMLL 内联方言 | YouLy+ | — | 缺 key 的行保留，但挂不上译文。**只遍历 `<p>` 的直接子节点**，嵌套 span 的内层时间全部丢失。`x-translation`、`x-roman` 不识别，文本被拼进主唱 | — | [parser.js:755-830](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L755-L830) | [码] 推演 |
| 格式错误、`leadingSilence`、`lyricOffset` | YouLy+ | — | 解析出错时整份返回 null；`leadingSilence` 解析了但从不应用；`lyricOffset` 加到所有时间上；按 localName 匹配命名空间 | — | [parser.js:612-680](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L612-L680) | [码] |
| `<p>` 和 `<div>` 的 agent、songPart | YouLy+ | songPart 只用于纯文本分段和打分（+80 / +40） | `<p>` 没有 agent 时继承 `<div>` 的；读 songPart | — | [parser.js:1217-1254](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L1217-L1254) | [码] |

### 5.7 译文与音译

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 逐行音译分配到音节 | am-lyrics | 逐音节罗马音显示在音节下方，跟着填色 | 四级：① 逐音节音译的个数 = 主唱音节数 → 按序号；② 否则按空白把音译切成词，词数 = 词组数 → 挂在每组的第一个音节；③ 词数 = 音节数 → 按序号；④ 含汉字、假名或韩文 → 按每组的"有效字符数"（汉字、假名、韩文、拉丁字母、数字逐个计）依次切片 | — | [AmLyrics.ts:2947-3013][am-roma] | [码] 拉丁字母也按字符计数，中英混排时切片会错位 [推] |
| KPoe 的音译 | am-lyrics | — | 逐音节音译个数等于主唱音节数时才按序号挂 | — | [AmLyrics.ts:3175-3189][am-kpoe] | [码] |
| 与原文相同 | am-lyrics | 译文、逐行罗马音和原文相同时不显示 | — | — | [AmLyrics.ts:7694-7719][am-render-main] | [码] |
| 背景人声的译文 | am-lyrics | 不单独渲染（注释说会和主行重复） | — | — | [AmLyrics.ts:7555-7558][am-render-bg] | [码] |
| 拆行、并行 | am-lyrics | — | 译文按 key 挂在行上，没有拆并的概念 | — | [AmLyrics.ts:3025-3043][am-ttml-end] | [码] |
| 译文、音译 | lyra | 不支持 | 解析时丢弃 | — | [ttml.js:55-87][ly-collect] | [码] |
| 译文语言匹配 | better-lyrics | — | 把语言代码补全到"语言 + 文字"再比：zh-TW 对应 zh-Hant，zh-CN 对应 zh-Hans；ja-Latn 不当作 ja 的译文；he 与 iw 互认 | — | [utils.ts:30-57](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/core/utils.ts#L30-L57)、[utils.selfcheck.ts:4-48](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/core/utils.selfcheck.ts#L4-L48) | [码] 繁简不互相转换 |
| 文件声明的语言不可信 | better-lyrics | — | `xml:lang` 和按文字判断出的语言冲突时，不用 `xml:lang` 来决定是否禁用翻译、罗马音（注释：制作工具会给每个文件盖一个默认语言） | — | [injectLyrics.ts:304-307](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/injectLyrics.ts#L304-L307) | [码] |
| 批量翻译回填时段数对不上 | better-lyrics | — | 一批行用分隔符拼成一次请求；返回段数不对时先按 `;`、再按单个换行重切，必须正好等于行数才用，否则整批丢掉；罗马音段数不对也整块丢掉 | URL 上限 15000 | [translation.ts:48-50](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/translation.ts#L48-L50)、[:224-238](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/translation.ts#L224-L238)、[:407-415](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/translation.ts#L407-L415) | [码] |
| 逐字罗马音 | better-lyrics | — | 只来自歌词源自带的数据，机器罗马音只有整行文字；翻译和罗马音按原文文字缓存，重复的副歌只算一次 | — | [injectLyrics.ts:315-330](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/injectLyrics.ts#L315-L330)、[translation.ts:132-141](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/translation.ts#L132-L141) | [码] |
| 不送翻译的行 | better-lyrics | — | 跳过间奏行、空行、只有 "♪" 的行 | — | [injectLyrics.ts:298-299](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/injectLyrics.ts#L298-L299)、[translation.ts:134](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/translation.ts#L134) | [码] |
| 译文和原文相同 | better-lyrics | 译文去掉标点、转小写后和原文一样，就不显示 | — | — | [injectLyrics.ts:462-473](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/injectLyrics.ts#L462-L473) | [码] 只去掉标点类字符，♡、~ 这类符号会留下 |
| 逐音节罗马音对齐 | YouLy+ | 显示时按下标逐个覆盖 | 三级回退：① 总数相等按序号；② 主唱和背景人声分别按序号；③ 按时间重叠最大的音节归属，和谁都不重叠的音译音节被丢掉。但显示路径拿的是**没对齐的原始音节**，数量不等时就错位，②③ 实际不起作用 | — | [dataParser.js:8-95](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/utils/dataParser.js#L8-L95)、[lyricsManager.js:474-491](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsManager.js#L474-L491)、[:563-584](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsManager.js#L563-L584) | [码] 算法值得借鉴，显示路径处理不当 |
| 替换字形、ruby | YouLy+ | `translation type="replacement"` 有 span 时，整行换成替换稿的音节；没有 span 时清空音节，这一行变成静态行。不支持 ruby、振假名 | — | — | [lyricsManager.js:195-270](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsManager.js#L195-L270) | [码] |
| 译文 | YouLy+ | 规范化后和原文相同就不显示；带时间的译文 span 不显示 | 只按 `itunes:key` 挂接，没有 key 的行拿不到；合并、拆分的行不处理，严格一对一；机翻按整行翻译（含背景人声）；语言按"完全相同 → 忽略大小写 → 同语言同文字 → 同语言不冲突"匹配，不做繁简转换；不使用 `automaticallyCreated` | — | [lyricsRenderer.js:2050-2054](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L2050-L2054)、[parser.js:216-281](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L216-L281)、[:1029-1093](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/parser.js#L1029-L1093) | [码] |

### 5.8 时钟、seek、变速

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| seek 判定 | am-lyrics | — | 暂停中值有变化；或者倒退 >32ms；或者和外推值相差 >500ms | 32ms、500ms | [AmLyrics.ts:635-699][am-clock] | [码] |
| 小幅倒退 | am-lyrics | 倒退 >32ms 且新旧活跃行有交集时，用 260ms smoothstep 把这些行的动画从当前画面倒回目标时刻 | — | 32ms、260ms | [AmLyrics.ts:705-742][am-apply]、[:480-633][am-rewind] | [码] |
| 同值重复推送 | am-lyrics | — | 在 max(200, min(1000, 1.5×推送间隔)) 内按"仍在走"处理 | 200–1000ms | [AmLyrics.ts:635-699][am-clock] | [码] |
| 外推期满 | am-lyrics | 冻结所有活跃动画 | 外推期 = clamp(2.5×推送间隔, 750, 5000) | 750–5000ms | [AmLyrics.ts:348-416][am-tick] | [码] |
| 变速 | am-lyrics | 2× 时填色可能落后，并周期性跳一下 | 外推不乘速率；动画按 1× 跑，只在漂移 >200ms 时追上 | 200ms | [AmLyrics.ts:348-416][am-tick]、[:6494-6545][am-wordmotion]、[:6610-6790][am-charmotion] | [推] |
| 时间倒退与背景人声延续 | am-lyrics | 清空所有延续 | — | — | [AmLyrics.ts:4600-4612][am-carry] | [码] |
| 时钟平滑 | lyra | — | 播放中：`est += dt`；误差 >900ms 硬同步并重放入场动画；否则 `est += 0.12 × 误差`。暂停中：差 >80ms 才软同步 | 900ms、0.12、80ms | [engine.js:1157-1195][ly-tick] | [码] |
| 变速 | lyra | 2× 时稳态落后约 140ms | 外推不乘速率 | — | [engine.js:1157-1195][ly-tick] | [推] |
| seek 时的抬升 | lyra | seek（hardPass）时抬升立刻归零；正常换行时按 380ms 回落 | — | 380ms | [engine.js:778-788][ly-release]、[:1142-1155][ly-resync] | [码] |
| 视觉提前 | lyra | 高亮 +110ms，滚动再提前 450ms | — | 110ms、450ms | [engine.js:23-55][ly-defaults]、[:1050-1060][ly-frame] | [码] |
| 播放进度 | better-lyrics | — | 每 1s 拿一次播放器快照，另有事件触发；拖动或缓冲时停止推算；推算**乘播放速率**，不超过总时长；20ms 刷新一次 | 1000ms、20ms | [script.js:12-25](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/public/script.js#L12-L25)、[:74-91](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/public/script.js#L74-L91)、[observer.ts:54-80](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/ui/observer.ts#L54-L80) | [码] |
| 切换 MV 和音频版时进度先报 0 | better-lyrics | — | 切换后 5s 内忽略"进度为 0"的读数 | 5000ms | [lyrics.ts:256](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/lyrics.ts#L256)、[observer.ts:71](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/ui/observer.ts#L71) | [码] |
| 时间偏移 | better-lyrics | 逐行高亮提前 0.115s，逐字提前 0.150s，滚动再提前 0.5s | 手动偏移分三层：每首歌每个来源一份、全局一份、逐字和逐行各一份微调 | 0.115、0.150、0.5s | [STYLING.md:269-271](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/STYLING.md#L269-L271)、[offset.ts:7-36](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/ui/lyricsDock/offset.ts#L7-L36) | [码] |
| 几个视图共用一个时钟 | better-lyrics | 只有第一个刷新的视图能识别出"进度跳了" | — | — | [karaokeView.ts:118](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/karaoke/karaokeView.ts#L118) | [码] 跳变检测的结果要同时告诉所有视图 |
| 广告倒计时 | better-lyrics | 显示的秒数只减不增；剩余时间突然增加 >0.5s 才当成一条新广告 | — | 0.5s | [intermissionCountdown.ts:1-16](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/ui/pictureInPicture/intermissionCountdown.ts#L1-L16) | [码] |
| 跳转与拖动 | YouLy+ | 倒退 >80ms 才算回跳，更小的倒退被钳回上一个时间；和预测差 >1000ms 算跳转，`seeked` 事件和点击行也算。跳转时提前量重置为 500ms，跳过所有保持类规则，失活的行立刻复位。位移 >2 倍视口高时用原生平滑滚动；点击引起的改用 380ms FLIP，最多错开 6 行 | — | 80、1000、500、380ms | [lyricsRenderer.js:3426-3429](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3426-L3429)、[:3622-3631](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3622-L3631)、[:6491-6559](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L6491-L6559) | [码] |
| 倍速、暂停、时钟 | YouLy+ | 动画播放速率跟着播放器；调度间隔除以速率；提前量按媒体时间算，2 倍速时实际提前减半；暂停时冻结动画 | 按锚点外推（**乘速率**），减去音频输出延迟和用户偏移；漂移 >10ms 才更新锚点，播放或跳转后 120ms 再补一次 | 10ms、120ms | [lyricsRenderer.js:3150-3175](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/modules/lyrics/lyricsRenderer.js#L3150-L3175)、[ytmusic/songTracker.js:16-18](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/inject/ytmusic/songTracker.js#L16-L18) | [码] |

### 5.9 来源级异常与选源

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置(permalink) | 评价 |
|---|---|---|---|---|---|---|
| 模型生成的时间轴（`byModel`） | am-lyrics | — | lrc.red 结果带 `byModel` 时：不提前结束；跳过 BiniLyrics；继续问 Spicy 等后续源。排序时在**同一时间档内**排在非模型结果之后，但**模型逐字仍然高于人工逐行** | — | [AmLyrics.ts:1028-1184][am-waterfall]、[:1333-1344][am-compare] | [码]；`byModel` 的确切含义 [未] |
| 时间档判定 | am-lyrics | — | 逐字 = 有非空且带时间的音节，并且（`isWordSynced` 为真，或者音节多于 1 个且不全是逐行音节） | — | [AmLyrics.ts:1296-1316][am-tier] | [码] |
| 同源去重 | am-lyrics | — | 同一来源键只留最好的一份；全空白的源丢掉 | — | [AmLyrics.ts:1359-1378][am-merge] | [码] |
| 时长校验 | am-lyrics | — | 只有 Spotify 搜索要求时长差 ≤3s；LRCLIB 取第一个带 synced 的结果，**不查时长**；lrc.red 的 match.json 只是把时长当参数交给服务器 | 3000ms | [AmLyrics.ts:1820-1842][am-spotify]、[:2364-2435][am-lrclib]、[:1940-2039][am-lrcred-fetch] | [码] |
| Unison 置信度 | am-lyrics | 只显示徽章 | 不参与选择 | — | [AmLyrics.ts:2489-2600][am-unison]、[:7223-7226][am-unison-badge] | [码] |
| MV、现场版 | am-lyrics | — | 没有处理 | — | — | [码] |
| 歌词不对 | lyra | "Wrong lyrics?" 按钮 | 库本身不取词，交给宿主重新获取 | — | [engine.js:289-309][ly-refetch] | [码] |
| MV 和音频版的时间轴不一致 | better-lyrics | — | YouTube Music 给出两个版本之间的分段对照表（segmentMap）。只有歌词计时所用的版本和当前播放的版本不同时，才按表平移。每行只用一个偏移；两个分段之间的空档沿用前一段的偏移；不改原数据 | — | [segmentMap.ts:18-112](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/segmentMap.ts#L18-L112)、[lyrics.ts:388-412](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/lyrics.ts#L388-L412) | [码] |
| 选源顺序 | better-lyrics | 排在前面的源都答复了就马上显示，否则最多等 150ms；之后更靠前的源到了，就原位替换 | 固定顺序，按同步档位交错：逐音节 > 逐词 > 逐行 > 纯文本 | 150ms | [selection.ts:33-105](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/selection.ts#L33-L105)、[constants.ts:461-497](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/core/constants.ts#L461-L497) | [码] |
| 用 YouTube 自带歌词核对 | better-lyrics | 先显示，后核对 | 整首文本和 YouTube 自带歌词的 bigram Dice <0.5 就撤下。所有源都对不上时，如果有 ≥2 个且超过一半的独立来源彼此一致，就放回来；同一上游的多个 key 只算一票。用户手选的源不受影响 | 0.5；≥2 且 >1/2 | [lyrics.ts:486-517](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/lyrics.ts#L486-L517)、[sourceAgreement.ts:12-44](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/sourceAgreement.ts#L12-L44) | [码] |
| 同一首歌新旧两版差了多少（开发用模拟服务器） | better-lyrics | — | 文字漂移 = 1 − 词级 LCS ÷ 较长一方的词数，>15% 送审。按文本相同配对的行里，起点移动 ≥1000ms 的占比 >30% 也送审；同时给出平均偏移 | 15%、30%、1000ms | [devFixtures.ts:94-98](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/unison/devFixtures.ts#L94-L98)、[:416-438](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/unison/devFixtures.ts#L416-L438) | [码] 模拟数据；真实服务器是否同一标准 [推] |
| 缓存 | better-lyrics | — | 有歌词的结果缓存 7 天；"这个源没有"缓存 30 分钟，Unison 5 分钟；请求中途出错不记"没有" | 7 天、30 分钟、5 分钟 | [constants.ts:230-234](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/core/constants.ts#L230-L234)、[unified.ts:406-413](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providers/unified.ts#L406-L413) | [码] |
| YouTube 字幕 | better-lyrics | — | 不用自动生成的字幕；去掉首尾音符；整首全大写时改成句首大写 | — | [ytCaptions.ts:6-95](https://github.com/better-lyrics/better-lyrics/blob/a6cd3cfbf457e19ea45898ab47c9ca4b1a49839f/src/modules/lyrics/providers/ytCaptions.ts#L6-L95) | [码] |
| 模型生成的时间轴、乱序的假时间戳 | better-lyrics | — | 没有处理 | — | — | [未] |
| MV 的识别和查词重试 | YouLy+ | — | 没有专辑就当作 MV；查不到时去掉 "(Official Video)" 一类后缀，并把时长设为 0 重查；Unison 先按视频 ID 精确查，查到就跳过重定时 | — | [kpoeService.js:21-31](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/services/kpoeService.js#L21-L31)、[unisonService.js:10-47](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/services/unisonService.js#L10-L47) | [码] |
| 用 MV 字幕重定时 | YouLy+ | 先按录音室时间轴渲染，重定时完成后整份重渲染 | 歌词词（不含背景人声）和字幕词（去掉噪声标签）做 Needleman–Wunsch 全局对齐：匹配 +2，失配 −1，空位 −1，首尾空位不扣分；分块后每块偏移取行首锚点的中位数，整行（含音节）平移；最多试 8 条字幕轨，得分 ≥0.25 才采用，≥0.85 就停 | 8 轨、0.25、0.85 | [subtitleRetimer.js:149-588](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/subtitleRetimer.js#L149-L588)、[:695-767](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/subtitleRetimer.js#L695-L767) | [码] 值得借鉴；但"数值 >1000 当毫秒"会把 1 秒以内的毫秒值当成秒 |
| 重定时的分块阈值 | YouLy+ | — | 和局部（前后各 3 对）中位数、全局中位数都差 >4000ms 的匹配算离群；和上一块中位数差 >3000ms 时开新块；新块要 ≥6 对匹配或 ≥2 个行首锚点，还要合理：最早视频时间 ≥ 上一块最晚 −2000ms，中位数 ≥ 上一块 −1500ms；否则并回 | 4000、3000、6 对、2 锚点、2000、1500ms | [subtitleRetimer.js:11-14](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/subtitleRetimer.js#L11-L14)、[:433-513](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/subtitleRetimer.js#L433-L513) | [码] 可直接用于聚合器 |
| 中日韩文本的对齐粒度 | YouLy+ | — | 两边都含中日韩文字时，互相包含或相似度 ≥0.5 就算匹配，其他文字要 ≥0.75；逐行中日文按空白切词，一整行只有一个词 | 0.5、0.75 | [subtitleRetimer.js:129-137](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/subtitleRetimer.js#L129-L137) | [码] 粒度太粗 |
| SponsorBlock 片段 | YouLy+ | — | 只在字幕重定时失败时用；合并重叠片段，晚于触发点的时间加上片段时长；行首、行尾、音节分别算，行可能被拉长 | — | [sponsorblock.js:15-109](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/lib/sponsorblock.js#L15-L109) | [码] |
| 版本修饰词 | YouLy+ | — | 只在 lrc.red 打分时用：候选有、目标没有的修饰词每个扣 30 分；用的是子串匹配 | −30 | [lrcredService.js:152-172](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/services/lrcredService.js#L152-L172) | [码] "live" 会命中 "Alive" |
| 选源与源级异常 | YouLy+ | — | 质量分只看丰富度：逐字 3000、逐行 2000、无时间 1000，再加 agent（`100 + 10×min(n,5)`，只有行级 singer 加 60）、背景人声、注音等；**不看时间轴对不对、时长吻不吻合**。提前收束阈值 3150、3000（再等 2s）、2000。没有异常时间轴检测；全是 "♪" 的歌词也算有效。lrc.red 时长差 >2s 直接过滤 | 3150、3000、2000；2s | [lyricsService.js:393-554](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/core/lyricsService.js#L393-L554)、[utilities.js:6-11](https://github.com/ibratabian17/YouLyPlus/blob/2604da2ef3acebdd00d6b33aced85ba2d41865a0/src/background/utils/utilities.js#L6-L11) | [码] 未处理 |

### 未处理或处理不当（§5）

- **YouLy+，背景人声尾巴被截**：`<p>` 到 14s，背景人声唱到 16s。14–16s 之间背景人声被收起；如果下一句很晚才开始，14.31s 就出现间奏点。[码]
- **YouLy+，末行和尾奏**：末行提前 200ms 失活，背景人声被截；尾奏没有间奏点，直接滚到作者块。[码]
- **YouLy+，压缩写法的增强 LRC**（`[00:12.00][01:30.00]<00:12.00>词…`）：第二次出现的那一行，音节时间比行首早一分多钟，扫线瞬间完成。[码]
- **YouLy+，TTML 写法差异**：美化缩进（span 之间只有换行缩进）整行粘成一个词；嵌套 span 的内层时间全部丢失；AMLL 内联译文被拼进主唱，当歌词显示。[码] 推演
- **YouLy+，逐行 TTML 只有 begin**（没有 end、dur）：这一行永远不亮。[码]
- **YouLy+，时间格式被静默丢弃**：`[00:12]`、`[1:02.34]`、`[100:00.00]` 的 LRC 行直接丢掉；带帧的 TTML 时间返回 −1，音节被当成空白，`<p>` 永远不亮。[码]
- **YouLy+，罗马音错位**：主唱 6 个音节、音译 4 个时按下标覆盖，后面的音节对不上。[码]
- **YouLy+，`parenthesis="keep"` 失效**：逐字渲染背景人声时依然删光所有括号，连内层括号也删。[码]
- **YouLy+，单位猜错**：字幕重定时把 500ms 当成 500s；`leadingSilence` 不应用，依赖它平移的 TTML 整体偏移。[码]
- **YouLy+，选源没有防线**：整体偏了 2s 的逐字歌词，永远赢过时间正确的逐行歌词；"live" 子串匹配让 "Alive (Live)" 不扣分，现场版混进来。[码]
- **better-lyrics，MV 平移的三处漏洞**：一行跨两个分段时只用一个偏移，行尾的词可能落进被剪掉的时间 [码]；两段之间的空档沿用前一段的偏移，可能和别的唱词重叠 [推]；第一个分段之前的行偏移按 0 算 [推]。
- **better-lyrics，用 YouTube 自带歌词核对容易误杀**：YouTube 那份是罗马字版或别的语言版时，所有来源都会被撤下；小语种通常只有一个来源，凑不出"两个独立来源一致"来翻案；先显示、后撤下、再放回，会闪；比对前不做繁简统一，也不剥背景人声。[码]/[推]
- **better-lyrics，自带的人工译文被浪费**：来源自带繁体译文、用户要简体时匹配不上，只能改用机器翻译。[码]
- **better-lyrics，批量翻译可能整体错位一行**：原文本身含分号时，按 `;` 重切可能凑巧得到正确的段数，但每段对错了行。[推]
- **better-lyrics，没有时间的 TTML**：整份解析为 0 行，当作没有歌词，正文被丢掉。[码]
- **better-lyrics，只认英文的 "[Instrumental Only]"**：中文的"纯音乐，请欣赏"认不出来；LRC、QRC 里用括号写的背景人声也不会被拆出来，并且会混进送去翻译的文本。[码]/[推]
- **better-lyrics，客户端不按歌曲时长排除来源**。[码]
- **am-lyrics，KPoe 返回整数秒**（例如 `time: 12`）：`toMilliseconds` 把它当作 12ms；反过来，带小数的毫秒（例如 `1234.5`）会被当成 1234.5 秒。整首歌的时间轴错 1000 倍。[推]
- **am-lyrics，LRC 里"原文 + 译文"用同一个时间戳**：原文行高亮时长为 0，永远不亮，译文行成了主行。[推]
- **am-lyrics，LRC 一行写了多个时间戳**（`[00:12.00][01:30.00]副歌`）：只在 12s 出现一次，正文里还多出 `[01:30.00]`。[码]
- **am-lyrics，美化排版的 TTML**（每个 span 单独一行缩进）：每个音节都被拆成一个词，词级填色、预填、长音判断全部按音节来做，"constellation" 会变成 4 个词。[推]
- **am-lyrics，AMLL 导出的 TTML 带内联 `<span ttm:role="x-translation">`**：译文文本混进主唱，以行的起止时间整段填色。[推]
- **am-lyrics，TTML 同时带 zh-Hans 和 zh-Hant 两份译文**：后出现的那份覆盖前面的，用户选的语言不起作用。[码]
- **am-lyrics，2× 速播放**：外推按 1× 走，WAAPI 也按 1× 跑；每次漂移超过 200ms 才追一次，填色和抬升会落后并跳动。[推]
- **am-lyrics，lrc.red 只有模型时间轴、别的源只有人工逐行**：模型逐字仍然排第一。如果模型时间轴有系统性偏移，用户看到的是偏的逐字。[码]
- **am-lyrics，LRCLIB 搜索**：取第一个带 synced 的结果，不检查时长，翻唱、remix 可能被选中。[码]
- **lyra，主行 `<p>` 里有前导的裸文本**（`<p begin="10s">Oh <span begin="11s">…`）：这个无时间音节的起点继承"上一个音节的结束"，而初值是 0，于是 "Oh" 被当成从 0s 起唱，行一激活就是"已唱"状态。[推]
- **lyra，LRC 用空时间戳行标记间奏开始**：空行的 end 等于下一行起点，`prevEnd` 被推到那里，间奏点不出；上一行作为锚一直亮到下一句。[推]
- **lyra，`<p begin="1s" dur="2s">` 这种写法**：`dur` 不读，逐行模式下行尾退化为下一行起点。[码]
- **lyra，2× 速播放**：时钟稳态落后约 140ms，又低于 900ms 的硬同步门限，不会自动纠正。[推]

### 对我们的建议（§5）

- **聚合器：解析**
  - TTML 一律按 localName 匹配（lyra、YouLy+）。`<p>`、`<span>` 支持 `begin`/`end`/`dur`：end 缺失时用 begin + dur，begin = end 时 end +1ms（YouLy+）。时钟支持 clock-time、offset-time（h/m/s/ms/f/t）和 4 段 SMPTE；解析不了的时间值要报出来，不能像 YouLy+ 那样变成 −1，也不能像 am-lyrics 那样退回 0。
  - 空白：照搬 lyra 的 `nlBoundary`。span 之间的空白是词边界，换行缩进不是，除非整份文档一个普通空格也没有。am-lyrics（换行也算边界，每个音节成一个词）和 YouLy+（只含换行的节点直接丢，整行粘成一个词）正好各错一边。
  - 嵌套 span：无时间的包装递归展开（lyra）；有时间又含子 span 的，用子 span 的时间，外层只给无时间的子 span 定界。识别 `x-bg`、`x-translation`、`x-roman`、`x-transliteration`，不要把译文拼进主唱（am-lyrics、YouLy+ 都会）。
  - 无时间音节：在"前一个音节的结束"和"下一个有时间音节的起点"之间插值；行首的从 `<p>` begin 开始，不从 0 开始（lyra 的 bug）。x-bg 外层自带的时间用来给内部无时间音节定界（lyra）。
  - `<p>` 缺时间时，用音节的**最早**起点、**最晚**结束补，不要用文档里的首尾（YouLy+）。行 end 必须包含背景人声（方案 §1.2 已写；YouLy+ 不含，尾巴被截）。
  - `leadingSilence`、`lyricOffset` 都要应用（YouLy+ 只应用了后者）。
  - 修复：去 BOM、转义裸 `&`、还原 JSON 转义过的 TTML（lyra 的三步）。仍然失败的候选记 `rejected:malformed`，不要像 am-lyrics 那样静默变成空歌词。
  - LRC：
    - 时间戳格式放宽：`[m:ss]`、`[mm:ss]`、三位分钟，小数用 `.` 或 `:` 都要认（am-lyrics、YouLy+ 会整行丢）。
    - 一行多个时间戳要展开，逐字时间跟着平移（lyra 对；YouLy+ 不平移；am-lyrics 不展开）。
    - `[offset:]` 单位毫秒，正值表示提前。输入要排序。
    - 空时间戳行和 "♪" 只当上一行的结束标记（am-lyrics、YouLy+ 的做法），不当行，也不吞掉间奏（lyra 的 bug）。
    - 行末的结束时间戳当作最后一个字的结束（YouLy+ 忽略了）。
  - 同时间戳的两行：清洗时判断是不是"原文 + 译文"（方案 §2.3 第 1 步），是就并成一行加译文。am-lyrics、YouLy+ 的前一行永远不亮，lyra 只亮 350ms。
  - 整首说明：识别 "[Instrumental Only]"、"纯音乐，请欣赏" 一类，归为纯音乐。没有时间的 TTML 归为纯文本（better-lyrics 会整份丢掉）。时间全为 0 归为不同步。
  - JSON 源（KPoe 一类）：时间单位按来源固定，不要按"是不是整数"去猜（am-lyrics），也不要按"是否 >1000"去猜（YouLy+ 字幕重定时）。
- **聚合器：选源与对齐**
  - 所有候选都要过时长过滤（方案 §2.3 第 2 步），LRCLIB 也不例外（am-lyrics 不查）。
  - 模型生成的时间轴（`byModel`）记成候选属性。逐字时间这一项里，它排在所有人工逐字源之后；行级时间仍以时间基准为准。am-lyrics、YouLy+ 的排序会让"逐字但整体偏移"的源永远赢过时间正确的逐行源，不可照搬。
  - 参考文本否决加多数派翻案（better-lyrics）：方案 §2.3 第 4 步的共识聚类已经覆盖。补一条：比对前先繁转简，再剥掉背景人声的括号段和演唱者前缀；同一上游的多个结果只算一票。
  - 版本修饰词按词边界匹配，不要用子串（YouLy+ 的 "live" 会命中 "Alive"）。
  - 跨源时间对齐可以直接参考 YouLy+ 字幕重定时的参数：Needleman–Wunsch 记分 +2/−1/−1，首尾空位不扣分；离群 4000ms，换块 3000ms，新块 ≥6 对匹配或 ≥2 个行首锚点，合理性检查 2000/1500ms。这和方案 §2.3 第 6 步的 4s 离群、3s 分块、≥4 对可以互相印证。中日文要先按字切分（YouLy+ 一整行算一个词，太粗）。
  - 快速判断"是不是同一条时间轴"：文字漂移 >15%，或者起点移动 ≥1000ms 的行 >30%（better-lyrics 的模拟服务器）。可以作为细对齐之前的闸门。
  - 平台给出版本对照表（类似 YTM 的 segmentMap）时：每行一个偏移，只伸缩间奏，时长 ≤0 就删，不改原始数据（better-lyrics）。比它多做一步：检查唱词之间有没有被挤成重叠。
  - 负结果缓存 30 分钟；请求出错不记"没有"（better-lyrics）。
- **聚合器：译文与音译**
  - 多语言译文分开存，按"语言 + 文字"匹配：zh-TW → zh-Hant，zh-CN → zh-Hans，ja-Latn 不算 ja 的译文。`xml:lang` 和按文字判断出的语言冲突时，以文字为准（better-lyrics）。不要后写覆盖先写（am-lyrics）。
  - 逐音节罗马音：先用 YouLy+ 的三级对齐（序号 → 主唱和背景人声分别按序号 → 时间重叠），再用 am-lyrics 的四级分配给逐行音译兜底。对不上的音节分给时间上最近的那个，不要丢；输出时写对齐后的结果（YouLy+ 显示时用的是没对齐的原始数据）。
  - 机翻批量回填时，段数必须和行数完全一致，否则整批丢掉（better-lyrics）。
  - 背景人声的译文单独存一份。`automaticallyCreated` 写成 `lm:auto`（am-lyrics、YouLy+ 都不读它）。
- **CA 渲染器**
  - 时钟外推要乘播放速率（YouLy+、better-lyrics 乘了；am-lyrics、lyra 没乘）。拖动或缓冲时停止外推；切换来源后 5s 内忽略"进度为 0"；进度跳变的检测结果要同时通知窗口和悬浮窗（better-lyrics）。
  - 小幅倒退（32–500ms）且活动行不变时，用 260ms smoothstep 从当前画面倒回，不要瞬跳（am-lyrics）。seek 时抬升立刻归零，正常换行时按回落曲线回落（lyra 的 hardPass 区分）。
  - 扫线防错：时间和位置只增不减；词重叠时到下一音节起点收边；空隙里停在 lead；零时长音节直接跳过（am-lyrics、YouLy+）。
  - 折行：按 Core Text 排出的视觉行（CTLine）分段扫线，每个视觉行一条；中日文视觉行的最后一个字延长到 min(行尾, 末字 end + 500ms)（YouLy+）。
  - 文字：RTL 的扫线方向按实际显示的文字定；阿拉伯文连写的相邻音节合并成一个渲染单元（YouLy+）；emoji 和组合字符按 grapheme 拆（方案 §3.3 已写；am-lyrics、lyra 按码位拆）。
  - 长音强调：门槛加上 lyra 的"最长单个音节 ≥ max(650ms, 1.6 × 本曲音节中位数)"；判定和参数用同一个时长口径（YouLy+ 判定用时长之和、参数用首尾跨度）。
  - 末行：保持到 max(行 end, 背景人声 end) + 200ms（am-lyrics），之后焦点交给作者署名；不要像 YouLy+ 那样提前 200ms 失活。
  - 尾奏：有曲长时，末行之后的长尾奏也出三点（lyra ≥4.1s，better-lyrics >5s）；am-lyrics、YouLy+ 没有。AM 原生有没有尾奏点，要看截图 [未]。
  - 超长单词：≥16 字符允许词内折行（am-lyrics、YouLy+）；>20 字符时不做整词动效（better-lyrics）。

---

## 6. 落地清单：建议改进实施方案的地方

下面把各节建议按实施方案（`02-implementation-plan.md`）的章节归拢，只列需要新增或改动的条目。方案已经写了、并且和本文一致的，不再重复。

### 6.1 CA 渲染器（方案 §3）

1. **新增"活动集与锚"一节**（方案目前没有）：
   - 活动集：所有 `begin ≤ t < 高亮结束` 的行，不设上限，也不受背景人声影响。
   - 锚：预测时刻最晚的活动行。如果更早的行主唱还没唱完、并且实质重叠，锚留在更早那行。实质重叠 = 下一行开始后，本行还有 ≥2 个词尾，并且拖过去的部分 ≥300ms（数值待截图定）。
   - 伙伴保护：仍在唱、离结束还有 >500ms 的活动行，顶部不出屏。
   - 激活时机：不重叠的行用滚动时钟；重叠进来的新行用"当前 + max(250, 提前量 − 150)ms"。
   - 滚动分组：0.54s 内开始的行并进同一次滚动；组内不延迟，组后的行按 §3.4 的规则错开。
   - 退场：只有和新主行不重叠的上一主行才退场。
2. **§3.4 行高亮保持**：换成 am-lyrics 的五条规则（§4 第一行），再加一条例外：被更早的活动行包住的短行，唱完 +200ms 就熄灭，不保持到下一行。
3. **§3.4 背景人声**：
   - 放置：首个背景人声音节比首个主唱音节早，就放在主唱上方，否则放下方。
   - 延续：完整写出 am-lyrics 的八个条件（§5.1），只保留一个延续，时间倒退时清空。
   - 括号：去掉首尾括号，尊重 `parenthesis="keep"`。
4. **§3.4 间奏**：起点用"所有已开始行的最晚结束（含背景人声）"，不要只比较相邻两行。尾奏三点要不要做，看截图决定 [未]。间奏三点的侧别跟随下一句。
5. **§3.4 对唱**：
   - 合唱（group）放哪一侧要定下来：am-lyrics、YouLy+ 放起始侧，lyra、better-lyrics 居中，以 macOS Music 截图为准。
   - 悬浮窗：只有一个歌手时居中，≥2 个声部才分侧；两句同时唱时两行都显示。
6. **§3.4 扫线**：
   - 写进防错规则：时间和位置只增不减；词重叠时在下一词起点收边；词内音节串行化；空隙里停住；零时长音节跳过；抬升、高亮和扫线用同一套串行化后的时间。
   - 按 CTLine 视觉行分段；中日文视觉行的行末延长 500ms。
   - RTL 按实际显示的文字定方向；阿拉伯文连写的相邻音节合并成一个单元。
7. **§3.4 长音强调**：门槛加"最长单个音节 ≥ max(650ms, 1.6 × 本曲音节中位数)"；判定和参数用同一个时长口径。
8. **§3.2 时钟**：
   - 拖动或缓冲时停止外推；切换来源后 5s 内忽略"进度为 0"。
   - 32–500ms 的小幅倒退且活动行不变时，用 260ms smoothstep 倒放。
   - seek 时抬升立即归零，正常换行时按回落曲线回落。
   - 进度跳变要同时通知窗口和悬浮窗。
9. **交互**：点击、键盘跳转按行号定位，不按起始时间查找。

### 6.2 聚合器（方案 §1、§2）

1. **§1.2 时间**：解析侧加上 `dur`（end 缺失时用 begin + dur）、帧 `f`、tick `t`、4 段 SMPTE；begin = end 时 end +1ms；解析失败要报错，不能静默退回 0 或 −1。
2. **§1.2 行**：输出前按 begin 稳定排序，再按排序后的顺序编 key；行 end 包含背景人声（方案已写）。`<p>` 缺时间时用音节的最早起点、最晚结束补。
3. **§1.2 兼容**：解析侧照搬 lyra 的容错（localName 匹配、`nlBoundary`、包装 span 递归展开、x-bg 外层定界、修复裸 `&` 和 JSON 转义）；识别 AMLL 内联的 `x-translation`、`x-roman`，不拼进主唱；`<p>` 没有 agent 时继承 `<div>` 的。
4. **§2.3 第 1 步（清洗）**，补充：
   - LRC：时间戳格式放宽；多时间戳展开并平移逐字时间；`[offset:]` 毫秒、正值提前；空行和 "♪" 只当结束标记；行末结束时间戳当最后一个字的结束。
   - 同时间戳两行先判断是不是"原文 + 译文"。
   - 演唱者前缀转 agent 时，`bg:` 转成背景人声；前缀一直生效到下一个前缀。
   - 相邻行重叠 ≤5ms 截齐。
   - 识别"纯音乐"类整首说明，没有时间的 TTML 归为纯文本。
5. **§2.3 第 4 步（共识聚类）**：比对文本时，同一上游的多个结果只算一票（better-lyrics 的家族去重）。
6. **§2.3 第 6 步（时间映射）**：用 YouLy+ 字幕重定时的阈值和方案的阈值互相校验（4000ms 离群、3000ms 换块、≥6 对匹配或 ≥2 个行首锚点、2000/1500ms 合理性检查）。对齐前先用"文字漂移 >15%，或位移 ≥1000ms 的行 >30%"快速判断是不是同一条时间轴。中日文按字切分后再对齐。
7. **§2.3 第 8 步（逐字时间择优）**：模型生成的时间轴（`byModel`）排在所有人工逐字源之后。am-lyrics、YouLy+ 的问题是不做对齐，偏移的逐字源原样上屏。方案里，第 6 步的时间映射先校正整体偏移，第 8 步再用"投影后的行首残差中位数 <300ms"挡住不均匀的偏差。这两种情况都要有专门的测试：整体偏 2s 的逐字源应当被校正后采用；时间抖动的模型时间轴应当被拒。
8. **§2.3 第 8 步（读音）**：逐音节罗马音用 YouLy+ 三级对齐，逐行音译用 am-lyrics 四级分配兜底；对不上的音节分给时间最近的，不丢。
9. **§2.3 第 8 步（译文）**：语言按"语言 + 文字"匹配，`xml:lang` 和文字冲突时以文字为准；多语言分开存。
10. **§2.3 第 9 步（校验）**，补充：
    - 音节早于行首、晚于行尾、时长 ≤9ms 三类问题按比例统计，超过阈值降级。
    - 只有 "♪" 或纯标点的候选算空。
    - 相邻行 50–300ms 的系统性小重叠超过 50% 时，裁行尾并记进 provenance。
11. **§2.4 测试**：把 lyra `demo/test.html` 的约 50 条断言、better-lyrics 的 `segmentMap.selfcheck.ts`、`lyricsPreviewLines.selfcheck.ts`、`ttmlLayout.selfcheck.ts`、`nonLatinScript.selfcheck.ts` 改写成 `lyricsagg` 的单元测试。另外为本文各节"未处理或处理不当"里的每个失败场景各写一条回归用例。

---

## 附：链接定义

[am-align]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L2602-L2666
[am-sort]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L3045-L3061
[am-css-duet]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.styles.ts#L343-L394
[am-agents]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L2723-L2731
[am-opp]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L4149-L4154
[am-lrcred]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L2041-L2092
[am-kpoe]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L3071-L3217
[am-spicy]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/LyricsSources.ts#L97-L194
[am-lrc]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L2296-L2358
[am-css-bg]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.styles.ts#L216-L297
[am-carry]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L4600-L4777
[am-hl]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L4170-L4207
[am-active]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L5006-L5039
[am-scroll-primary]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L4803-L4826
[am-lookahead]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L3717-L3740
[am-bgexpand]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L4414-L4498
[am-render-line]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L7722-L7753
[am-click]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L5095-L5117
[am-focus]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L4828-L4909
[am-css-exit]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.styles.ts#L299-L336
[am-css-depth]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.styles.ts#L438-L474
[am-css-linesync]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.styles.ts#L1270-L1290
[ly-css-linemode]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L117-L123
[ly-build-line]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L469-L489
[am-syl]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L6841-L7002
[am-overlap-words]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L3970-L4008
[am-linedata]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L4010-L4078
[am-wipe]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L5666-L5766
[am-wipe-stops]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L5806-L5829
[am-events]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L4079-L4115
[am-gaps]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/InstrumentalMotion.ts#L3-L51
[am-prewipe]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L6076-L6138
[am-prewipe-dur]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L6052-L6074
[am-bgplace]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L5129-L5145
[am-render-bg]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L7419-L7558
[am-motion]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L3951-L3968
[am-ttml-main]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L2841-L2945
[am-ttml-end]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L3015-L3043
[am-time]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L2668-L2699
[am-toms]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L3219-L3230
[am-sylanim]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L6203-L6297
[am-footer]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L3364-L3412
[am-unsynced]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L3944-L3949
[am-render-main]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L7576-L7719
[am-wipeshape]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L5477-L5498
[am-rtl]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L2701-L2707
[am-merge]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L1359-L1378
[am-ttml]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L2709-L2839
[am-export]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L7056-L7113
[am-roma]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L2947-L3013
[am-clock]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L635-L699
[am-apply]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L705-L742
[am-rewind]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L480-L633
[am-tick]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L348-L416
[am-wordmotion]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L6494-L6545
[am-charmotion]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L6610-L6790
[am-waterfall]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L1028-L1184
[am-compare]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L1333-L1344
[am-tier]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L1296-L1316
[am-spotify]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L1820-L1842
[am-lrclib]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L2364-L2435
[am-lrcred-fetch]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L1940-L2039
[am-unison]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L2489-L2600
[am-unison-badge]: https://github.com/binimum/am-lyrics/blob/7973747756aace31dacef8a37b161e6cbddb403a/src/AmLyrics.ts#L7223-L7226
[ly-agent]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L145-L163
[ly-css-duet]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L78-L80
[ly-json]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L268-L336
[ly-test-duet]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/demo/test.html#L71-L83
[ly-test-group]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/demo/test.html#L118-L127
[ly-bg-build]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L490-L496
[ly-findidx]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L1041-L1048
[ly-state]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L1064-L1083
[ly-css-depth]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L82-L93
[ly-sweep-window]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L1085-L1102
[ly-scrolllead]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L1105-L1112
[ly-retarget]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L566-L612
[ly-dist]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L741-L764
[ly-release]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L778-L788
[ly-ploop]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L191-L249
[ly-sweepgroup]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L914-L961
[ly-sylwalk]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L981-L993
[ly-defaults]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L23-L55
[ly-build-gap]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L447-L501
[ly-outro]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L503-L508
[ly-css-bg]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L142-L143
[ly-bg-parse]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L229-L246
[ly-test-bgtime]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/demo/test.html#L94-L100
[ly-test-linemode]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/demo/test.html#L85-L92
[ly-towords]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L89-L116
[ly-ends]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L251-L261
[ly-lrc]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L338-L387
[ly-test-lrc]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/demo/test.html#L194-L207
[ly-test-offset]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/demo/test.html#L133-L134
[ly-collect]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L55-L87
[ly-nl]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L171-L189
[ly-test-ws]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/demo/test.html#L44-L69
[ly-test-ws2]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/demo/test.html#L102-L108
[ly-lift]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L837-L874
[ly-wave]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L340-L372
[ly-wavegate]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L428-L442
[ly-css-rtl]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L114-L116
[ly-attr]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L38-L52
[ly-test-prefix]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/demo/test.html#L110-L116
[ly-clock]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L16-L36
[ly-test-clock]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/demo/test.html#L31-L42
[ly-repair]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L126-L139
[ly-test-escape]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/demo/test.html#L129-L131
[ly-tick]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L1157-L1195
[ly-resync]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L1142-L1155
[ly-frame]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L1050-L1060
[ly-refetch]: https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L289-L309
