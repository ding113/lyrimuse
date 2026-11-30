# AMLL 家族：异常与边界歌词的处理目录

> **范围**：三个参考项目，四个仓库。
> - **A**：amll-dev/applemusic-like-lyrics，上游 core 0.7.2、lyric 1.1.0、ttml 1.0.1。
> - **R**：RedSTARO/AMLL_Jetpack_Compose，把 AMLL core 0.5.2、lyric 1.0.2、ttml 1.0.1 逐行译成 Kotlin。本文重点标出它和上游 0.7.2 的差别。
> - **Ac**：6xingyv/accompanist-lyrics-core（记 Ac-core）和 accompanist-lyrics-ui（记 Ac-ui）。
>
> **依据**：只读浅克隆，静态阅读源码、测试和夹具。没有运行任何构建、测试或仓库里的脚本。
> - A 的两个 Apple Music 夹具只统计了时间和 agent 结构，**没有拷贝歌词正文**。
> - 统计用的是一段只读 Python，读入夹具后只打印时间和编号。
>
> **常规行为**见 `../repos/` 下三份笔记。本文只补边界情况。
>
> **标注**：
> - **[码]**：在代码或测试里逐行核实；
> - **[推]**：由代码路径推出，没有测试佐证；
> - **[未]**：无法确定。
>
> **位置列**用短标签，完整 permalink 在文末"链接表"。

| 仓库 | SHA |
|---|---|
| A | `4d8e0270e95c49cb061599de9d08ecf93c0147eb` |
| R | `0eccec5a46ba885986229c5df799ab4cbdb8cd25` |
| Ac-core | `84f343b21da27f323cf7bafd2841af37ab8cbe50` |
| Ac-ui | `ebe07cf792b942bb7fcc57d933e5d6ae64ae451e` |

---

## 0. 速览

1. **高亮和滚动锚是两套规则**。
   - A 0.7.2：唱完的行不熄灭，直到有新行开始；锚取高亮行里下标最小的一行，而且只在新行开始时更新。
   - Ac：唱完即失焦，锚取正在唱的行里最早的一行，空隙里直接指向下一行。
   - R（0.5.2）：唱完、且没有别的行在唱时，立刻熄灭。
2. **重叠先分有意和无意**。A 的规则：
   - 重叠 ≥500ms，有意；
   - 100ms < 重叠 < 500ms，且大于下一行时长的 10%，有意；
   - 其余算时间噪声，把上一行截到下一行起点。
   - 有意重叠之后还会往后继续检查，处理链式重叠。
   - R 少了"≥500ms 一律有意"这一条；Ac 完全不清洗。
3. **间奏用"此前所有行的最大结束时间"算**，≥7s 才出（A）。背景人声的尾巴也计入，所以长行包住短行时不会误出间奏。R 和 Ac 只看紧邻的上一行，会误出。
4. **Apple 的真实数据里，重叠是常态**。夹具 `apple-music-duet.ttml` 共 58 行：
   - 21 行带 x-bg；17 行的背景人声在主唱结束后还要唱 0.65–3.1s；
   - 相邻行有 27 对重叠，中位 825ms；其中 18 对 ≥500ms，8 对在 100–500ms，1 对 ≤100ms。
   - 按 A 的阈值，20 对算有意，7 对会被截。被截的里面有一对重叠 499ms（L49/L50），差 1ms 就算有意。
5. **对唱是"换人就换边"**：合唱 group 恒在左，不参与交替；只有首个非合唱行是 `other` 时才放右。只有左右两侧，同一个人可能先后出现在两侧。
6. **整首加载失败的入口**：
   - A 的 core 遇到任何 start > end 都抛错。LRC 逐字时间乱序、用 `dur` 写的逐行 TTML 行，都会触发。
   - Ac 的行模型构造时 `require(end >= start)`。KRC、LYS、ELRC 的乱序时间会触发。
7. **TTML 方言里最易丢数据的写法**：
   - 没有 `itunes:key` 的 `<p>`：A、R 丢弃；
   - 没有 `end` 的 `<p>`：Ac 丢弃；
   - `12.5s` 这样的秒值时间：Ac 解析错；
   - 一行两段 x-bg：A、R 只留最后一段；
   - 有时间的 span 之间夹着无时间的正文，或有时间的 span 包在无时间的 span 里：A 和 Ac 都会丢。
8. **扫线**：A 的"整行一个扫描头"是串行的：时间按音节时长累加，只在正的间隙停住，所以音节乱序或重叠时也不会往回跳。Ac 按开始时间排序，会跳。A 的行末零时长音节点不亮。

---

## 1. 对唱

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置 | 评价 |
|---|---|---|---|---|---|---|
| 左右判定（Apple 风格交替） | A、R | 每行只有一个 `isDuet` 布尔；右侧行右对齐，缩放原点在右 | 按**文档顺序**遍历：person 与上一位 person 不同就翻转，相同保持；首个 person 在左 | — | [A amll-converter:112][a-conv112]、[R TtmlLyricParser:566][r-tt566]；测试 [R:142][r-ttt142] | [码] 与 Ac 注释里描述的 Apple `assembleProcessedLines` 相同 |
| 同上 | Ac | `KaraokeAlignment.Start/End`；RTL 文字再反转一次 | 先按 `begin` 排序，再按**时间顺序**交替；首行 agent 编号为偶数（v2、v4…）时从右侧起，作者自述是对 Apple 的有意改动 | — | [Ac TTMLParser:446][c-tt446]；测试 [Ac:324][c-ttt324] | [码] 起始侧与 Apple 不同 |
| 合唱 `type="group"` | 三家 | 恒在左 | 不参与交替，也不成为"上一位演唱者" | — | [a-conv112]、[c-tt446] | [码] 一致 |
| `type="other"` | A、R | 只有首个非合唱行是 other 时放右；之后 other 与 person 一样参与交替 | | — | [a-conv112]；快照 [a-snap]：以 v2000（other）开头的歌，v2000 整首在右 | [码] |
| 同上 | Ac | 注释说 other 恒在右、不参与交替；代码却和 person 走同一分支 | | — | [c-tt446] 第 464–465 行 | [码] 注释与代码不符，测试恰好只覆盖了自然交替的情形 |
| 三人以上 | 三家 | 只有左右两侧，没有第三列，也没有合唱居中 | 每换一次人翻一次 | — | 快照 [a-snap]：Bruno 夹具共 v1–v10 十个 agent | [码] 按同一规则重算该夹具：v1 在 0:01–0:43 在左、3:02 起在右；v3 在 1:10 在左、2:43 在右 |
| head 里没声明的 agent | 三家 | 当 person 处理 | | — | [a-conv112]；[c-tt446]（`?: "person"`） | [码] |
| `<p>` 没写 agent | A、R | 当作 `v1`，参与交替：上一位是 v2 时会翻回左边 | | — | [a-conv112] 第 116 行 | [码] 读第三方 TTML 时会误翻 |
| 同上 | Ac | 保持当前侧 | | — | [c-tt446] | [码] 更稳 |
| agent 写在 `<div>` 或 `<span>` 上 | 三家 | 不认 | 只读 `<p>` 自己的 `ttm:agent`，不继承 | — | [a-ttp588]、[c-tt446] | [码] |
| 对唱行的背景人声 | A | 继承主句 `isDuet`：右对齐，原点在右 | | — | [a-conv112]、[a-grpdom125] | [码] |
| 同上 | Ac | TTML 的 x-bg 继承主句对齐；ELRC 的 `[bg:]` 继承上一条逐字行；LYS 用自己的属性位 | | — | [c-tt183]、[c-elrc310]、[c-lys56] | [码] |
| 对唱版面 | A、R | 全曲只要有一行对唱，所有行都内缩：普通行右侧留 15%，对唱行左侧留 15% | | 15% | [a-css313] | [码] |
| 同上 | Ac | 全曲同时有左右两侧时，所有行按 80% 列宽折行，再贴左或贴右 | | 80% | [u-prep59] | [码] |
| 间奏点 | A、R | 下一行是对唱，间奏点右对齐 | | — | [a-idx926] | [码] |
| 逐行源（LRC）里的对唱 | A、R | 不支持；只有 LYS 属性位 2、5、8 表示右侧 | | — | [a-lys33] | [码] |
| 同上 | Ac | ELRC 行首 `v1:`、`v2:`（只认这两个） | 正则 `^(v\d+)\s*:\s*`；`v3:` 当未指定 | — | [c-elrc157] | [码] |
| 说话人前缀（"男："） | Ac | KRC：行首或行尾是冒号就在左右之间切换；冒号并进前一个音节，**前缀文字照样显示** | | — | [c-krc134]、[c-krc182] | [码] 只会切换，不认人；"合："也会切 |
| 同上 | A、R | 不识别，当正文 | | — | 搜索不到相关代码 | [码] |
| 导出 | A | 缺 agent 补 `v1`；`toTTMLResult` 只声明 v1、v2；head 里没有 agent 时，生成器从各行收集 agent，并把 v1000 推断为 group | | — | [a-gen88]、[a-gen168] | [码] |

---

## 2. 两行同时唱

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置 | 评价 |
|---|---|---|---|---|---|---|
| 起点完全相同 | A | 两行在同一帧进入播放和高亮；锚取下标小的一行 | 优化器按起点稳定排序，同起点保持文档顺序 | — | [a-tl392]、[a-opt104]；测试 [a-tlt760] | [码] |
| 同上 | R | 两行同时 hot、同时进 buffered；锚取最小下标 | | — | [r-eng88]、[r-eng163] | [码] |
| 同上 | Ac | 两行同时聚焦；`firstIndex` 取最小下标 | | — | [u-tl155] | [码] |
| LRC 里同时间戳的两行 | A | 后一行被当成**译文**，展开成与主句同起止的独立行；core 不合并。playground 直接把它们送进播放器，两行同时高亮 | 时间精确相等即可，不必相邻，挂到同一时间最早的主句；整行括号的行不当译文 | 0ms | [a-lrc262]、[a-lrc335]；测试 [a-lrct440]；文档 [a-doc-formats61]；[a-pg] | [码] 对唱 LRC 里两人同一时间戳的行会被误当译文 |
| 同上 | R | 两行都保留。先出现的一行 end = 下一行 start，恰好是同一时刻，成了**零时长**，永不高亮；后一行（往往是译文）反而成了当前句。背景括号行例外：与主句同步后共享时间 | | — | [r-lp92]；测试 [r-lpt30]（`main` 的 endTimeMs 等于 1000） | [码] |
| 同上 | Ac | ELRC：后面任意一条起点相差 ≤150ms、文本不同的行当译文，并从列表里拿掉 | | 150ms | [c-elrc257] | [码] 会吞掉真正同时唱的另一句 |
| KRC 起点重复 | Ac | — | 行首不严格递增时，改成上一行 +3ms | 3ms | [c-krc67] | [码] 并发行被强行串行 |
| 完全包含（B 在 A 之内） | A | 两行都高亮。B 唱完后**继续亮**，直到有新行开始；锚停在 A | | — | 测试 [a-tlt80]、[a-tlt157] | [码] |
| 同上 | Ac | B 唱完即失焦（透明度 0.4），A 继续 | | — | [u-tl155] | [码] |
| 同上 | R | B 唱完后留在 buffered 里，等 buffered 里的行全部唱完才一起熄灭 | | — | [r-eng163] 第 209–219 行 | [码] |
| 同时激活的行数 | 三家 | 不设上限 | | — | A 的亮度副本只保留"高亮行范围 ±2 行" [a-idx955] | [码] |
| 并发行的排布 | 三家 | 按起点纵向堆叠，不并排 | | — | [a-idx777] | [码] |
| 并发块的视觉 | A | 锚行到最新高亮行之间的行都算 active：不模糊，缩放 100%，渐变模式；高亮行组透明度 0.85 | `resolveIsActive` | — | [a-idx1023] | [码] 块内没有"空洞" |
| 同上 | Ac | 距离按聚焦区首尾算，区内为 0，不模糊。聚焦区整体随主滚动，区内不错开，区下方的行才用弹簧链拖后 | `focusEnd` | — | [u-view252]、[u-view211]、[u-chain133] | [码] 值得照搬 |
| 填色和上浮 | 三家 | 每行按自己的音节时间独立推进 | | — | [a-ll116]、[u-tl221] | [码] |
| seek 进并发区 | A | 重建：取最后一个非零时长、起点 ≤ t 的行作锚；锚起点时还没唱完的行全部恢复高亮。结果与顺序播放到该时刻一致 | | — | [a-tl485]；测试 [a-tlt300] | [码] |
| 同上 | R | buffered = 当前 hot；没有 hot 时锚指向**下一行** | | — | [r-eng139]；测试 [r-et265] | [码] 与 A 0.7 不同 |
| 同上 | Ac | 事先算好每段区间的聚焦状态；顺序播放时游标逐个前进，倒退或前跳 >1000ms 时二分定位 | | 1000ms | [u-tl11]；测试 [u-pt219] | [码] |

---

## 3. 交错与呼应

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置 | 评价 |
|---|---|---|---|---|---|---|
| 后一句在前一句唱完前开始，前一句中间停顿后又接着唱 | A | 两行都亮；前一句的扫描头在停顿处停住，随后继续；后一句唱完也不熄；锚停在前一句 | 有意重叠，不截断 | 重叠 ≥500ms 为有意 | [a-mask174]、[a-opt149] | [码] |
| 同上 | Ac | 前一句全程聚焦；后一句唱完即失焦；扫线在停顿处停住，停顿期间这一 row 不再逐帧读时钟 | | — | [u-row19]；测试 [u-pt256] | [码] |
| 同上 | R | 后一句唱完仍留在 buffered，前一句也唱完时一起熄灭 | | — | [r-eng163] | [码] |
| Apple 数据里的呼应 | A 夹具 | `apple-music-other-duet.ttml` 共 71 行、16 对相邻重叠，中位 2289ms。例：L57（v2000）3:05.381–3:10.390 完整包住 L58（v1）3:07.575–3:09.199；L59（v1）3:09.433 在 L57 结束前开始 | 按 A 的阈值，16 对中 14 对有意、2 对（388ms、169ms）会被截 | — | [a-fix-other] | [码]（只统计时间） |
| 背景人声尾巴与下一句交错 | A 夹具 | `apple-music-duet.ttml` 的 58 行中 17 行，x-bg 在主唱结束后还要唱 0.65–3.1s；`<p end>` 已包含尾巴，于是与下一句重叠 | | — | [a-fix-duet] | [码]（只统计时间） |
| 同上 | A | 主句与背景人声取并集，整组一直高亮到尾巴唱完；重叠 ≥500ms 保留 | | — | [a-opt71]、[a-opt149] | [码] 锚会滞后一整行，见 §6 A-6 |
| 行内音节顺序与时间不一致 | A | 扫描头按数组顺序推进，时间按各音节时长**累加**，只有正的间隙才停；重叠或倒序的音节被串行扫过，扫描头不回跳 | 不排序 | — | [a-mask174]、[a-mask260] | [码] 稳健 |
| 同上 | R | 停顿时长为负也照样累加，时间往回退，关键帧时间不单调；采样器取最后一个 ≤t 的关键帧，会跳 | | — | [r-wr620]、[r-wr699] | [码] 已偏离上游 0.7 |
| 同上 | Ac | 计时单元**按开始时间排序**后插值；扫线中心落在当前单元的几何区间里，乱序时左右跳 | | — | [u-prep538]、[u-row19] | [推] |
| 文档行序与起点顺序不一致 | A | 优化器按起点稳定排序，主句带着它的背景人声一起移动；但对唱交替在排序**之前**、按文档顺序算 | | — | [a-opt104]、[a-conv112] | [码] |
| 同上 | Ac | 解析时先按 begin 排序，交替按时间顺序算 | | — | [c-tt63] | [码] |
| 同上 | R | 不排序：版面按文档顺序；锚取最小 buffered 下标，可能往回滚 | | — | [r-mod264] | [推] |
| LRC 逐字时间乱序 | A | 原样保留，产生 end < start 的音节；送进 core 时校验抛错 | | — | 测试 [a-lrct657]、[a-val37] | [码] 组合起来整首不显示 |

---

## 4. 部分重叠、嵌套重叠、链式重叠与阈值

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置 | 评价 |
|---|---|---|---|---|---|---|
| 有意与无意重叠 | A | 无意重叠：把上一行结尾截到下一行起点 | 重叠 ≥500ms 有意；100 < 重叠 < 500 且 > 下一行时长 10% 也有意；其余为无意 | 500 / 100ms / 10% | [a-opt149]；测试 [a-optt219]：100、101、200、201、499、500ms 六个边界 | [码] |
| 同上 | R（0.5.2） | 同上 | 只有"重叠 > 100ms 且 > 下一行 10%"一条；只看紧邻的下一行 | 100ms / 10% | [r-mod605] | [码] 下一行 >5s 时，500–999ms 的真重叠会被截 |
| 同上 | Ac | 不清洗；1ms 的重叠也会让两行同时聚焦 | | — | [u-tl155] | [码] |
| 链式重叠 | A | 与下一行有意重叠时，继续检查再后面的行。例：A 0–3000、B 1000–2500、C 2950–3950，A 被截到 2950 | | — | [a-opt149]；测试 [a-optt219] | [码] |
| 截断时连带背景人声 | A | 主句被截时，紧随的背景人声结尾一起截 | | — | [a-opt149] 第 181–184 行 | [码] 背景人声尾巴被截掉一段，见 §6 A-7 |
| 行提前开始（只为展示） | A | 与上一行有空隙：最多提前 600ms，不早于上一个重叠组的结束；有重叠：提前 min(400ms, 0.7×重叠)，不早于上一行（已提前的）起点 | 只改行时间，不改音节时间；背景人声起点同步 | 600 / 400ms / 0.7 | [a-opt194]；测试 [a-optt289] | [码] 提前之后，扫描头在行首静止一段 |
| 同上 | R（0.5.2） | 有重叠：提前 400ms，不早于"上一行起点 + 30% × 上一行时长" | | 400ms / 0.3 | [r-mod633] | [码] |
| 嵌套重叠与间奏 | A | 间奏从此前所有行的**最大**结束时间算到下一行起点，≥7s 才算；长行包住短行时不会提前出间奏 | | 7000ms | [a-tl6]、[a-tl611]；测试 [a-tlt157]（`[0,60000]` 包住 `[10000,12000]`） | [码] |
| 同上 | R | 只看紧邻上一组的结束；也只检查锚附近的三个空隙 | 间隙 = 上一组结束 → 下一组起点 −250ms；判定时当前时间 +20ms | 4000 / 250 / 20ms | [r-eng256]；测试 [r-et324] | [推] 长行包短行时会误出间奏 |
| 同上 | Ac | 只看下标前一行（含嵌套伴唱）的结束 | | >5000ms | [u-tl99] | [推] 同上 |
| 曲末判定 | A | 全部行里最大的结束时间 | | — | [a-tl258]；测试 [a-tlt241] | [码] |
| 同上 | R | 下标最后一组的结束 | | — | [r-eng221] | [码] |
| 换行弹簧随间隔变化 | A | 锚行与前一行的起点间隔，夹到 100–800ms 后决定刚度；跳转和间奏用慢档 | | 100–800ms | [a-idx816] | [码] |

---

## 5. 其他

### 5.1 背景人声

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置 | 评价 |
|---|---|---|---|---|---|---|
| 先于主句或晚于主句 | A、R | 背景人声首个音节早于主句首个音节，就放在主句上方 | 比较首词时间，因为行时间已经同步过 | — | [a-grpdom125]、[r-mod286] | [码] |
| 同上 | Ac | 按首音节早晚分成 before 和 after 两组，每组可以有多条 | | — | [u-prep310]；测试 [c-ttt81]、[u-pt45] | [码] |
| 唱过主句结束 | A | 主句与背景人声取并集，整组高亮到尾巴唱完 | | — | [a-opt71] | [码] 没有"延续到下一行上方" |
| 同上 | Ac | 显隐窗口 = [min(主, 伴), max(主, 伴)]；行的聚焦区间也按伴唱扩展；锚对准"含前导伴唱的整体顶部"，尾巴收起时不把下一句的前导伴唱推过锚点 | | — | [u-pl39]、[u-tl71]；测试 [u-aft159]（用的正是 Bruno 夹具 2:45 附近的时间） | [码] |
| 一行多段背景人声 | A、R | **只留最后一段** x-bg | | — | [a-ttp786]、[r-tt339] | [码] |
| 同上 | Ac | 每段都留 | | — | [c-tt114]；测试 [c-ttt81] | [码] |
| 只有背景人声的行 | A | 主句为空字符串，背景人声照常；首行或连续第二条起的背景行降为主句 | | — | [a-opt50] | [码] |
| 同上 | R | TTML 里只有 x-bg 的行：主句为空；整首都是这样的视为"没有歌词" | `hasPrimaryTimedLine` | — | [r-lp301]；测试 [r-ttt234] | [码] |
| 同上 | R（0.5.2） | 首行背景行**不**降级（上游 0.7 会降） | | — | [r-mod570] | [码] |
| 非 TTML 来源的括号背景人声 | A | LRC、YRC、QRC、LYS：整行首字符是 `(` 或 `（`、末字符是 `)` 或 `）`，就算背景人声，并去掉首尾各一个字符；行内括号当正文 | LRC 还要求长度 > 2 | — | [a-lrch49]、[a-yrc19]、[a-qrc22]、[a-lys33]；测试 [a-lrct574] | [码] `(ooh) yeah (ooh)` 会误判，见 §6 A-11 |
| 同上 | Ac | 成对匹配：只有一对括号恰好包住整句才剥；嵌套逐层剥；全角半角都认；只改文字，不改时间 | | — | [c-paren23]；测试 [c-pt45] | [码] 推荐 |
| 同上 | R | LRC 整行括号算背景；YRC 不识别背景人声，正文里的半角括号被正则丢掉 | | — | [r-lp92]、[r-lp86] | [码] |
| TTML x-bg 去括号 | A、R | 去掉开头所有 `(`、`（` 和结尾所有 `)`、`）`，不检查配对 | | — | [a-ttp1001] | [码] |
| 背景人声的译文 | A | sidecar 的 `<text>` 里内嵌 x-bg 时，单独挂到背景人声；只有背景译文时，主句没有译文 | | — | [a-ttp399]；测试 [a-ttt465] | [码] |
| 同上 | Ac | 同上；另外支持 bg span 里的 `x-translation`；ELRC 用紧跟的 `[bg:]` 行作背景译文 | | — | [c-tt229]；测试 [c-elt12] | [码] |

### 5.2 时长与时间异常

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置 | 评价 |
|---|---|---|---|---|---|---|
| 零时长行 | A | 不进播放，不高亮；seek 时不作锚；不挡后面的行 | | — | [a-tl485] 第 506–515 行；测试 [a-tlt300]、[a-tlt760] | [码] |
| 同上 | Ac | 不进聚焦区间，但仍是一个时间边界 | `ends > starts` 才登记 | — | [u-tl99] | [码] |
| 零时长音节 | A | 扫描头不在零时长处落关键帧，它的位移并入下一段（下一个间隙或下一个音节）。**行末的零时长音节永远点不亮** | | — | [a-mask260] 第 281–293 行 | [推] |
| 同上 | Ac | 进度在起点处直接从 0 跳到 1 | | — | [u-row19]；测试 [u-pt307] | [码] |
| start > end、负数、NaN | A | `setLyricLines` 时校验行、词、注音，任一不满足就抛错，整首不显示；优化后新产生的问题不再校验 | | — | [a-val37]、[a-dm45]；测试 [a-valt33] | [码] |
| 同上 | R | 不校验；算进度时 end 取 max(end, start) | | — | [r-mod318] | [码] 与上游不同，更宽松 |
| 同上 | Ac | `MainKaraokeLine`、`AccompanimentKaraokeLine` 构造时 `require(end >= start)`，解析直接抛异常 | | — | [c-kl67] | [码] |
| 行缺结束时间 | A LRC | 取下一行起点；末行为 999:59.999；逐字末行没有结尾时，末字 +1000ms | | 1000ms | [a-lrc455]、[a-lutil76] | [码] |
| 同上 | A TTML | `begin` 或 `end` 缺失、为 0 时，用子元素的最早起点和最晚结束；**不读 `dur`** | | — | [a-ttp692] | [码] |
| 同上 | Ac | TTML 的 `<p>` 缺 begin 或 end 就**丢行**；ELRC 逐行行的结束取列表里下一项的起点，末行为 `Int.MAX_VALUE` | | — | [c-tt121]、[c-elrc310] | [码] |
| 音节超出行范围 | A TTML | 行起止扩到覆盖全部音节和背景人声；起点只往前扩到大于 0 的子元素 | | — | [a-ttp692] | [码] |
| 同上 | A core | 行时间重置为"首词起点 → 末词终点"，按数组顺序取，不取最值 | | — | [a-opt25] | [码] 音节乱序时，行尾可能早于最晚的音节 |
| 同上 | Ac TTML | 行时间用 `<p>` 原值，不扩展；超出的音节照样扫，但行已失焦 | | — | [c-tt114] | [码] |
| 音节越进下一行 | A | 重叠不够阈值时，上一行被截到下一行起点。下一行开始那一帧，上一行被停用：遮罩暂停、切回实色，末音节的尾巴被吃掉 | | 100 / 500ms | [a-opt149]、[a-ll116] 第 146–188 行 | [推] |
| 相对时间戳 | R YRC | 音节起点 < 行起点、且 ≤ 行时长时，当作相对偏移 | | — | [r-lp217] | [码] |
| 同上 | Ac | YRC：首音节早于行首，整行按相对；ELRC：首音节早于首个行时间戳，按相对；KRC 一律相对 | | — | [c-yrc36]、[c-elrc114]、[c-krc134] | [码] |
| YRC 行尾 | R | 行结束 ≤ 起点、或超过下一行起点时，夹到下一行起点；随后优化器又按"行时间 = 词跨度"改回来 | | — | [r-lp173]；测试 [r-lpt30] | [码] |
| 特殊数值 | R | `Infinitys` 保留为无穷；`NaNs` 视为 0 | | — | 测试 [r-ttt172] | [码] |

### 5.3 行内停顿、长行折行、极短音节和长音

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置 | 评价 |
|---|---|---|---|---|---|---|
| 行内停顿 | A、R | 扫描头停住；上浮按各词自己的起点开始 | | — | [a-mask174] | [码] |
| 同上 | Ac | 扫线停在上一单元末端；动画窗口按音节合并，长停顿期间不逐帧读时钟 | | — | [u-prep462]；测试 [u-pt256] | [码] |
| 长行折行后的逐字 | A | 每个词的遮罩都由"整行累计宽度"推出，扫描头在换行处连续经过；软边可以同时跨在上一行末词和下一行首词上 | 平衡折行 DP | — | [a-mask123] | [码] |
| 同上 | Ac | 折行后每个 row 各有一条扫线，首末单元各外扩半个软边 | | — | [u-row19] | [码] |
| 极短音节 | A | 遮罩按真实时长扫；上浮时长取 max(1000ms, 词长) | | 1000ms | [a-float36] | [码] |
| 同上 | Ac | 上浮固定 700ms；拉丁文音节的时长按字符数均分到每个字母 | | 700ms | [u-latin46] | [码] |
| 长音强调 | A | 在合并后的整词上判：非 CJK 时长 ≥1000ms 且 2–7 个字；CJK 单字 ≥1000ms | | 1000ms / 2–7 字 | [a-line80]、[a-ll405]；测试 [a-emt46]（"femininomenon" 末音节拖 2.5s 也不强调） | [码] |
| 同上 | R（0.5.2） | 任一子音节满足就强调，长词里拖长一个音节也会让整词强调 | | 同上 | [r-wr2716] | [码] 与上游 0.7 #632 相反 |
| 同上 | Ac | 拉丁文：非伴唱、计时单元 >1、≥1000ms、平均每个计时单元 >200ms，才放大和辉光。拉丁文按字母计时，所以 5 个字母的词要 >1000ms；没有字数上限。CJK 词组 ≥1000ms 只开整组辉光 | | 1000 / 200ms | [u-latin21] | [码] |
| 行尾词加强 | A、R | 用 `merged.word.includes(末词文本)` 判定；末词文本出现在前面的词里，或末词为空，都会误判 | | ×1.6 / ×1.5 / ×1.2 | [a-ll465]、[r-wr2765] | [码] R 的注释承认保留了 `includes("")` 恒真 |
| 行停用时的回落 | A | 未开始的动画停在原状；上浮原速倒放；强调过了峰值继续往前、没过峰值倒放，速率保证 ≤250ms 回到原状 | | 250ms | [a-ll116] | [码] |
| 无空格音节合并成词 | A、R | 中间没有空格的非 CJK 音节合成一个不可断开的词块；`ooh-ooh`、`don't` 也是一个块 | | — | [a-split16] | [码] |
| 同上 | Ac | 拉丁文以"空白结尾"切组；标点、组合符、ZWJ 跟着前一个字 | | — | [u-res98] | [码] |

### 5.4 重复行与多时间戳

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置 | 评价 |
|---|---|---|---|---|---|---|
| `[t1][t2]歌词` | A | — | 展开成多行，重复的时间戳去重；最后统一按时间排序 | — | [a-lrc335]、[a-lrc455] | [码] |
| 同上，逐字行 | A | — | 逐字行不展开：中间的时间戳被忽略，紧挨文本的最后一个时间戳当首音节起点 | — | [a-lrc371]；测试 [a-lrct657] | [码] |
| 同上 | Ac | — | 展开；逐字音节整体平移（行时间戳之差），或者按相对时间处理；`[bg:]` 随每一份复制 | — | [c-elrc114]；测试 [c-cts] | [码] |
| 同上 | R | — | 展开；不去重 | — | [r-lp92] | [码] |
| 译文挂到重复组 | A | — | 无时间戳的译文挂到紧挨着的整组；带时间戳的，要求每个时间戳都能找到主句 | — | [a-lrc262]；测试 [a-lrct440] | [码] |
| 显式行尾 | A | — | 只有时间戳的行，作为上一（组）行的结束：只给组里最后一条；不晚于开始的忽略 | — | [a-lrc319]；测试 [a-lrct440] 末三例 | [码] |

### 5.5 空行、间奏、前奏尾奏、高亮保持和末行

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置 | 评价 |
|---|---|---|---|---|---|---|
| 只有时间戳的空行 | A | 上一行在这里结束 | 作为显式行尾 | — | [a-lrc137] | [码] |
| 同上 | R | 同样给上一行收尾 | 先参与"结束 = 下一行起点"的计算，再被过滤掉 | — | [r-lp92] 第 135–151 行 | [码] |
| 同上 | Ac | 上一行一直延续到下一句 | ELRC 直接丢掉 | — | [c-elrc114] | [码] |
| "纯音乐，请欣赏"等说明行 | 三家 | 当普通歌词 | 不识别 | — | 无相关代码 | [码] |
| 间奏判定 | A | 进入间奏时清空全部高亮，焦点交给间奏点 | 前缀最大结束 → 下一行起点 ≥7000ms；背景人声尾巴通过主句同步计入 | 7000ms | [a-tl611]、[a-tl304]；测试 [a-tlt629]（6999ms 不算） | [码] |
| 同上 | R | 同上 | ≥4000ms；结束点提前 250ms；判定时当前时间 +20ms | 4000 / 250 / 20ms | [r-eng256]；测试 [r-et324] | [码] |
| 同上 | Ac | 呼吸点挂在下一句顶部 | 前一行（含嵌套伴唱）结束 → 下一行起点 >5000ms | 5000ms | [u-tl99] | [码] |
| 间奏点能否显示 | A | 非前奏先等 500ms；主体 <910ms 不显示，焦点直接交给下一行；主体 <3000ms 不呼吸、三点常亮；seek 进间奏也先等 500ms | | 500 / 910 / 3000ms | [a-dots153]、[a-focus101] | [码] |
| 前奏 | A | 首行之前 ≥7s 出间奏点；锚为 −1，不等 500ms | | 7000ms | [a-tl611]；测试 [a-tlt629] | [码] |
| 同上 | Ac | 首行起点 >5000ms 时显示前奏点 | | 5000ms | [u-tl155] 第 194 行 | [码] |
| 尾奏 | 三家 | 末行之后不出间奏点 | | — | [a-tl611] | [码] |
| 唱完后的保持 | A（0.7.2） | 唱完不熄灭，直到有新行开始；进入间奏或曲末才清空 | | — | [a-tl392]；测试 [a-tlt80] | [码] |
| 同上 | R（0.5.2） | 没有别的行在唱时，唱完立即熄灭 | | — | [r-eng163] 第 209–219 行；测试 [r-et227] | [码] 上游 0.6.0 已改 |
| 同上 | Ac | 唱完即失焦；空隙里锚已指向下一句 | | — | [u-tl155] 第 187–188 行 | [码] |
| 曲末 | A | 到最大结束时刻清空高亮，`isEndOfSong` 为真；有底栏对齐底栏，没有就对齐最后一行；弹簧换中速档 | | — | [a-tl304]、[a-focus101] | [码] 末行不额外保持 |
| 同上 | R | 最后一组结束后，锚到最后一行或底栏 | | — | [r-eng221]；测试 [r-et265] | [码] |
| 同上 | Ac | 没有后续行时，锚停在最后一行 | | — | [u-tl155] | [码] |

### 5.6 文字和书写系统

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置 | 评价 |
|---|---|---|---|---|---|---|
| 纯标点或符号行 | 三家 | 不特殊处理 | | — | — | [推] A 里一个拖 ≥1s 的 "..." 会触发长音强调 |
| CJK 判定 | A、R | 整串都落在 `\p{Unified_Ideograph}` 或 U+0800–U+9FFC 才算 | | — | [a-cjk]、[r-seg194] | [码] 泰文、天城文、假名、谚文字母（U+1100–11FF）被当成 CJK；谚文音节（U+AC00 起）不算 |
| CJK 拆字 | A、R | 多字 CJK 词在没有逐字音译时，按 **UTF-16 单元**（`split("")`）拆开，平分时长 | | — | [a-split136] | [码] 扩展区汉字被拆成两半；泰文、天城文的组合符脱离基字 [推] |
| 一个音节里汉字与拉丁混排（"爱you"） | A | 整串不是 CJK，按拉丁规则：不拆字，可与相邻无空格音节合并，强调要求 2–7 字 | | — | [a-split16] | [码] |
| 同上 | Ac | 按书写系统把一个音节切成几段，时长按 UTF-16 长度分配；空白、标点、组合符、ZWJ 跟前一段 | | — | [u-res98] | [码] 推荐 |
| RTL | A、R | 不支持；遮罩渐变写死 `to right` | | — | [a-maskutil] | [码]；观感 [推] |
| 同上 | Ac | 首个强方向字符决定方向（L 从左起，R/AL 从右起）；镜像几何、不镜像时间；混排时拉丁段不反转 | | — | [u-str32]、[u-row19]；测试 [u-pt286] | [码] |
| emoji | A | 强调拆字用 grapheme，emoji 不会被拆坏 | | — | [a-ll405] | [码] |
| 同上 | Ac | 代理对、ZWJ 序列保持完整 | | — | [u-res98] | [码] |
| 空白词条 | A | 连续空白压成一个（JS `\s` 含全角空格 U+3000，全角空格也变成半角）；空白词条成为零时长的空格原子，同时是词界 | | — | [a-opt14]、[a-split16] | [码] |
| TTML 词间空格 | A | span 之间的纯空白文本节点，给前一个词打 `endsWithSpace`；含换行的纯空白当排版缩进丢掉 | | — | [a-ttp765] | [码] |
| 同上 | Ac | 同上；另外把 `" </span><span"` 改成 `"</span> <span"`，把 `",</span><span"` 改成 `",</span> <span"` | | — | [c-tt32]、[c-xml118]；测试 [c-ttt400] | [码] 后一条会在逗号后硬加空格 |

### 5.7 注音和译文

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置 | 评价 |
|---|---|---|---|---|---|---|
| Ruby | A | 遮罩按注音逐字推进；作者在注释里承认这是缺陷，为兼容保留 | 支持 `tts:ruby` 的 container、base、textContainer、text；注音必须带 begin 和 end 才保留；词的时间取注音的最早起点和最晚结束 | — | [a-ttp827]、[a-mask202] | [码] |
| 同上，注音没有时间 | A | 行从 0:00 起就算在播放 | 词时间为 0–0；core 把行起点重置成首词起点 | — | [a-ttp827] 第 912–917 行、[a-opt25] | [推] |
| 逐音节音译对齐 | A、R | 音译放在音节下方，跟同一张遮罩扫 | 起点差 ≤2ms 直接配；否则取交并比最大的一个，要求 ≥0.1；游标单调前进；**每个音节只取一个片段** | 2ms / 0.1 | [a-conv198]；测试 [a-ttt534]（5ms 的"、"不配音译） | [码] 更细的片段会丢，见 §6 A-18 |
| 同上 | Ac | 注音在词下方，同一条扫线 | 片段数与音节数相等就按序号配，完全不看片段时间；否则按时间重叠最大分配（同分取起点更近），单调不回退；跳过没有字母数字的音节（标点）；片段拼起来与原文不一致就退回整行注音；从不改原音节时间 | — | [c-tt275]；测试 [c-trt18] | [码] 推荐 |
| 音译词数与原文词数不等 | A | — | 按空格切开后数量相等就一一分配，否则整条给第一段 | — | [a-split92] | [码] |
| KRC 读音 | Ac | — | 读音数与音节数不等，整行读音丢弃 | — | [c-krc121] | [码] |
| 译文配对 | A TTML | 只显示一种 | sidecar 按 `for` 挂到行；一行可以有多种语言；转换时取指定语言，没有就取第一种 | — | [a-ttp399]、[a-conv30] | [码] |
| 同上 | Ac TTML | 只显示一种 | 按 key 挂，多语言时**后出现的覆盖前面的**；行内 `x-translation` 优先 | — | [c-tt229] | [码] |
| 同上 | R | — | 单独的译文 LRC 按行起点找最近一条；不是一对一，同一条译文可能挂到多行 | 850ms | [r-mod701]；测试 [r-mt86] | [码] |
| 同上 | Ac ELRC | — | 后面 ±150ms 内、文本不同的行 | 150ms | [c-elrc257] | [码] |
| 拆行、并行之后的译文 | 三家 | — | 不处理 | — | 无相关代码 | [码] |

### 5.8 非歌词行：署名、段落、说话人

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置 | 评价 |
|---|---|---|---|---|---|---|
| 署名（作词、作曲） | 三家 | 当歌词显示 | 不过滤 | — | — | [码] |
| 网易 YRC 的 JSON 署名行 | Ac、R | — | `{` 开头的行跳过 | — | [c-yrc36]、[r-mod701] | [码] |
| LRC 元数据 | A | — | `[key:value]` 一律进元数据，值为空的除外 | — | [a-lrc111] | [码] |
| 同上 | Ac | — | 只移除 ar、ti、al、offset、length；其他标签因为没有时间戳而被丢掉；`[offset:]` 解析了但不生效 | — | [c-meta14] | [码] |
| 注释行 | A | — | `#`、`//` 开头的整行丢弃 | — | [a-lrc88] | [码] |
| `songPart` | A | 不用于渲染 | 解析并保留，`itunes:song-part` 和 `songPart` 都认；导出时按段落和 blockIndex 分 div | — | [a-ttp516] | [码] |
| 同上 | Ac | — | 忽略 | — | — | [码] |

### 5.9 TTML 怪癖

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置 | 评价 |
|---|---|---|---|---|---|---|
| `dur` | 三家 | — | 不支持 | — | [a-ttp614] | [码] |
| 缺 `itunes:key` | A、R | — | 整行丢弃 | — | [a-ttp575]、[r-tt245]；测试 [r-ttt234] | [码] |
| 同上 | Ac | — | 保留，只是对不上 sidecar | — | [c-tt114] | [码] |
| 时间写法 | A | — | 接受 `Ns`（可带小数）和 `[[H:]M:]S(.f)`；`500ms`、帧格式、`1.5m` 都得 0；四舍五入到毫秒 | — | [a-ttp481] | [码] |
| 同上 | R | — | 同 A，复现 JS `Math.round`；`NaNs` 得 0，`Infinitys` 得无穷 | — | [r-tt51]；测试 [r-ttt172] | [码] |
| 同上 | Ac | — | 接受 `SS.mmm`、`MM:SS.mmm`、`HH:MM:SS.mmm`；带 `s` 后缀的失败：`12.5s` 得 12000，`12s` 得 0；小数只取前三位 | — | [c-time24] | [码] |
| 有时间的 span 包在无时间的 span 里 | A、Ac | 全部 span 都被包住时，退化成整行一个占位词；部分被包住时，被包的字不显示 | 只遍历 `<p>` 的直接子元素，内层时间全部丢失 | — | [a-ttp940]、[c-tt355] | [码] |
| 有时间的 span 里再嵌 span | A | — | 整段文本算一个词，内层时间丢失 | — | [a-ttp940] | [码] |
| 有时间的 span 之间夹着无时间的正文 | A | 动态渲染只画词，**这段字消失** | 字进了整行文本，但不成词 | — | [a-ttp765]、[a-conv30] | [码] |
| 同上 | Ac | 逐字行里同样消失 | 非空白文字只进 content，不进 children | — | [c-xml118]、[c-tt355] | [码] |
| 纯空白的有时间 span | A | 空格保留 | 不成词，只给前一个词打 `endsWithSpace` | — | [a-ttp940] | [码] |
| 同上 | Ac | 空格丢失 | span 自己的 text 为空（空白被放进子节点），不成音节；它也不是前一个 span 的兄弟文本节点 | — | [c-xml118]、[c-tt355] | [推] |
| `xml:space` | 三家 | — | 不读；空白一律折叠 | — | [a-ttp59] | [码] |
| 命名空间前缀 | A | — | 先按命名空间取属性，再按本地名兜底 | — | [a-ttp1049] | [码] |
| 同上 | R | — | 只按本地名 | — | [r-tt76] | [码] |
| 同上 | Ac | — | 按带前缀的属性名硬匹配：`ttm:agent`、`itunes:key`、`xml:lang` | — | [c-tt63] | [码] 换前缀就失效 |
| 实体和 CDATA | Ac | `&#39;` 这类数字引用原样显示 | 只解码 5 个命名实体；不处理 CDATA | — | [c-tt32] | [码] |
| 非法 XML | A | — | DOMParser 报错就抛 | — | [a-ttp111] | [码] |
| 同上 | R | — | 抛错；另有上限：2MiB、深度 64、span 嵌套 32 层、元素 5 万、行 1 万、每行词 4096、总词 10 万、每行背景人声 64 段 | 见左 | [r-tt921] | [码] |
| 同上 | Ac | — | 自写的宽松解析器，尽力而为，不报错 | — | [c-xml118] | [码] |
| 没有 span 的 `<p>` | A | — | 补一个覆盖整行的占位词 | — | [a-ttp727] | [码] |
| 同上 | Ac | — | 生成逐行的 `SyncedLine` | — | [c-tt114] | [码] |
| 逐字与逐行混排 | A | 全曲每行都 ≤1 个词，才按逐行渲染；否则逐行的那几行也当一个词扫，内部按空格和字数**合成**逐词时间 | | — | [a-dm108]、[a-split92] | [码] 会误触发强调，见 §6 A-10 |
| 同上 | Ac | 按行决定：逐行的行不扫、不上浮 | | — | [u-prep59] | [码] |

### 5.10 跳转、拖动与倍速

| 情况 | 仓库 | 渲染处理 | 解析/处理 | 阈值 | 位置 | 评价 |
|---|---|---|---|---|---|---|
| 自动判定跳转 | A | 倒退一律算。播放中：媒体推进量 − 墙钟推进量 > max(150ms, 0.5 × 墙钟推进量) 算跳转，墙钟推进量最多按 800ms 计。暂停时：前进 >150ms 算 | | 150ms / 0.5 / 800ms | [a-seek13] | [码] 前跳 <150ms 识别不到，遮罩最多滞后 150ms |
| 同上 | Ac | 时间线：倒退或前跳 >1000ms。自动滚动：倒退 >1ms 或前跳 >600ms | | 1000 / 600ms | [u-tl221]、[u-auto86] | [码] |
| 同上 | R | 跨过任何一行的起止边界、或时间倒退时重算；是否按 seek 处理由宿主传入 `isSeek`，没有自动判定 | | — | [r-eng896] | [码] |
| seek 后重建高亮 | A | 结果与顺序播放到该时刻一致，测试逐例对比 | | — | [a-tl485]；测试 [a-tlt300] | [码] |
| 连续拖动 | A | 每帧都按跳转处理：集合差量为空，但 `hasChanged` 为真 | | — | 测试 [a-tlt486] | [码] |
| 倍速 | A | 逐字遮罩是 WAAPI，恒以 1 倍速推进，只在跳转或行启用时对表 | | — | 文档 [a-doc-seek] | [码] 2 倍速时一行唱完，遮罩只走到一半 |
| 同上 | R、Ac | 每帧从宿主时钟取值；倍速对不对，取决于宿主外推 | | — | — | [码] |
| 点击行跳转 | R | 用优化前的起点 `sourceStartTimeMs`，不跳进提前量 | | — | 见 `../repos/RedSTARO__AMLL_Jetpack_Compose.md` | [码] |

---

## 6. 未处理或处理不当：具体失败场景

### 6.1 A（上游 0.7.2）

- **A-1 用 `dur` 写的逐行 TTML，整首加载失败**。[推]
  - 输入：`<p begin="10s" dur="3s" itunes:key="L1">一句</p>`，没有子 span。
  - 过程：end 读成 0；占位词变成 [10000, 0]；`setLyricLines` 校验抛 RangeError；playground 捕获后显示加载失败。
  - 依据：[a-ttp614]、[a-ttp727]、[a-val37]、[a-pg]。
- **A-2 一行两段 x-bg，前一段丢失**。[码]
  - 输入：`(Ooh) 主句 (yeah)` 这样分在两个 x-bg 里。
  - 结果：后一段覆盖前一段。
  - 依据：[a-ttp786]。
- **A-3 有时间的 span 之间夹着无时间的正文，这段字消失**。[码]
  - 例：`<span begin end>Hel</span>lo`，屏幕上只有 Hel。
  - 依据：[a-ttp765]、[a-conv30]。
- **A-4 带样式或语言的包裹 span**。[码]
  - 全部音节都被包住：整行退化成一个按行时长扫过的占位词。
  - 部分被包住：被包的字不显示。
  - 依据：[a-ttp940]、[a-ttp727]。
- **A-5 LRC 逐字乱序，整首不显示**。[码]
  - 输入：`[05:22.0]a[05:28.0]b[05:27.0]`。
  - 过程：解析器原样保留 end < start；core 校验抛错。
  - 依据：测试 [a-lrct657]、[a-val37]。
- **A-6 背景人声尾巴造成链式重叠，滚动锚滞后一整行**。[推]；Apple 的实际表现 [未]
  - 例子用 `apple-music-duet.ttml` 的时间：
    - L3：10.522–13.518；
    - L4：12.791–19.911，其中主唱 12.791–17.585，后面 2.3s 是背景人声；
    - L5：19.257–24.640。
  - 优化后 L4 在 12.391 开始。此时 L3 还在唱，高亮 {L3, L4}，锚取 L3。
  - L3 在 13.518 唱完，但没有新行开始，锚不动。
  - 直到 L5 在 18.857 开始，锚才移到 L4。L4 的整段主唱（12.791–17.585，约 4.8s）都排在锚行 L3 下面。
  - L5 同理排在 L4 下面，直到 L6 开始。
  - 依据：规则 [a-tl455]。
- **A-7 同一例里，背景人声尾巴被截掉 378ms**。[推]
  - L5 与 L6 重叠 378ms，小于 L6 时长 5.135s 的 10%，判为无意。
  - L5 连同它的背景人声被截到 L6 起点：背景人声最后 378ms 的扫光中断，行切回实色。
  - 依据：[a-opt149] 第 181–184 行。
- **A-8 行末零时长音节点不亮**。[推]
  - 例：单独计时的末尾标点 `[t, t]`。
  - 依据：[a-mask260]。
- **A-9 没有时间的 ruby，让行从 0:00 起就亮**。[推]
  - 词时间成了 0–0；行起点被重置成首词起点，整首开头一直高亮这一行。
  - 依据：[a-ttp827]、[a-opt25]。
- **A-10 混排文档里，逐行的行误触发强调**。[推]
  - 场景：以逐字为主、个别行只有逐行时间。我们的聚合结果正是这样。
  - 过程：逐行的行被拆成按字数平分的"假逐词"。
  - 结果：2–7 个字母、≥1s 的词触发长音强调；一句 7 个汉字唱 7s 时，每个字都 ≥1s，逐字发光。
  - 依据：[a-dm108]、[a-split92]、[a-line80]。
- **A-11 括号背景人声误判**。[码]
  - LRC 只看首尾字符：`(ooh) yeah (ooh)` 整行判成背景人声，去掉首尾字符后变成 `ooh) yeah (ooh`。
  - YRC、QRC 同理，只看首词首字符和末词末字符。
  - 依据：[a-lrch49]、[a-yrc19]。正确写法见 Ac 的成对匹配 [c-paren23]。
- **A-12 对唱交替与显示顺序错位**。[码]
  - 交替按文档顺序算，显示按时间排序；第三方 TTML 行序与时间序不一致时，左右侧错位。
  - 缺 agent 的行当 v1，可能把右侧对唱翻回左边。
  - 依据：[a-conv112]。
- **A-13 行尾词误判**。[码]
  - 末词是 "a"、"oh" 这类短词，或末尾是空白词时，前面含这些字母的强调词被当成行尾词：放大 ×1.6、辉光 ×1.5、时长 ×1.2。
  - 依据：[a-ll465]。
- **A-14 CJK 区间误伤其他书写系统**。[码]；渲染效果 [推]
  - 泰文、天城文按 UTF-16 单元拆开，组合元音和声调符号脱离基字；扩展区汉字被拆成两个代理项。
  - 依据：[a-cjk]、[a-split136]。
- **A-15 RTL 歌词扫光方向反了**。[码]；观感 [推]
  - 依据：[a-maskutil]。
- **A-16 倍速时遮罩与音频脱节**，直到下一行启用才对表。[码]
  - 依据：[a-doc-seek]。
- **A-17 对唱 LRC 的同时间戳行被当成译文**：两位歌手同一时间戳的两行，后一行成了前一行的"译文"。[码]
  - 依据：[a-lrc335]。
- **A-18 更细的音译片段丢失**。[推]
  - 输入：主音节"花" 1000–1600、"咲く" 1700–3000；音译片段 ha 1000–1300、na 1300–1600、sa 1700–2000、ku 2100–3000。这正是 Ac 测试 [c-trt18] 的形状。
  - 结果：每个主音节只取一个片段，"花"只得 ha，"咲く"只得 sa，na 和 ku 丢失。
  - 依据：[a-conv198]。

### 6.2 R（0.5.2 移植）

- **R-1 LRC 同时间戳的两行，原文永不高亮**。[码]
  - 前一行成了零时长；后一行（常是译文）当主句显示。
  - 依据：测试 [r-lpt30]。
- **R-2 唱完立即熄灭**。[码]
  - 两句之间的空隙里，整屏没有高亮行。
  - 依据：测试 [r-et227]。
- **R-3 长行包短行时误出间奏**。[推]
  - 间奏只看紧邻上一组，阈值 4s：短行一结束就出间奏点，长行还在唱。
  - 依据：[r-eng256]。
- **R-4 不排序，锚往回跳**。[推]
  - 文档行序与时间不一致时出现。
  - 依据：[r-mod264]。
- **R-5 真重叠被截**。[码]
  - 缺少"≥500ms 一律有意"：下一句 >5s 时，500–999ms 的真重叠被截掉。
  - 依据：[r-mod605]。
- **R-6 YRC 背景人声丢失**。[码]
  - 不识别背景人声；正文里的半角括号连同后面的字被正则丢掉。
  - 网易一般用全角括号，影响面小，见 [a-doc-formats165]。
  - 依据：[r-lp86]、[r-lp217]。
- **R-7 补充译文可能重复挂**。[码]
  - 按 850ms 最近邻挂，不是一对一：两句起点相差 <850ms 时，可能挂上同一条译文。
  - 依据：[r-mod701]。
- **R-8 长词里一个拖长的音节就让整词强调**。[码]
  - "femininomenon" 在上游不强调，这里强调。
  - 依据：[r-wr2716]，对比 [a-emt46]。
- **R-9 行内音节重叠时遮罩采样跳变**。[推]
  - 关键帧时间往回退。
  - 依据：[r-wr620]。
- **R-10 强调词唱完回到基线**。[码]
  - 周围的普通词停在 −0.05em，上游 0.7 已修。
  - 依据：见 `../repos/RedSTARO__AMLL_Jetpack_Compose.md` §2.4。

### 6.3 Ac

- **Ac-1 TTML `<p>` 缺 end 或 begin，整行丢弃**。[码]
  - 用 `dur` 写的 TTML 会因此缺 end。
  - 依据：[c-tt121]。
- **Ac-2 秒值时间解析错**。[码]
  - `12.5s` 解析成 12000，`12s` 解析成 0，用秒值写的 TTML 时间全乱。
  - 依据：[c-time24]。
- **Ac-3 任何一行 end < start，整首解析失败**。[码]
  - KRC、LYS、ELRC 的乱序时间都会触发，直接抛异常。
  - 依据：[c-kl67]。
- **Ac-4 TTML 多语言译文由出现顺序决定**。[码]
  - 最后出现的那种语言胜出，与用户选择无关。
  - 依据：[c-tt229]。
- **Ac-5 ELRC 真歌词被当译文吞掉**。[码]
  - 起点相差 ≤150ms、文本不同的后续行被当成译文；快歌、对唱里的真歌词会消失。
  - 依据：[c-elrc257]。
- **Ac-6 ELRC 不排序，可能出现负时长**。[推]
  - 逐行行的结束取列表下一项的起点；文件行序不按时间时出现负时长，进而触发 Ac-3。
  - 依据：[c-elrc310]。
- **Ac-7 ELRC 的空时间戳行被丢弃**。[码]
  - 前一行一直亮到下一句，间奏期间也亮。
  - 依据：[c-elrc114]。
- **Ac-8 长行包短行时提前出间奏点**。[推]
  - 间奏只看下标前一行。
  - 依据：[u-tl99]。
- **Ac-9 行内音节顺序与时间不一致时，扫线左右跳**。[推]
  - 扫线按音节开始时间排序。
  - 依据：[u-prep538]。
- **Ac-10 KRC 冒号说话人行只切换左右**。[码]
  - 标签文字留在歌词里；"合："也触发切换。
  - 依据：[c-krc182]。
- **Ac-11 数字字符引用不解码**，原样显示。[码]
  - 依据：[c-tt32]。
- **Ac-12 首行是 v2 时从右侧起**，与 Apple 不同。[码]
  - 依据：[c-tt446]。

### 6.4 三家都没处理

- **N-1** 拆行、并行之后的译文对齐（1:2、2:1）。
- **N-2** 署名、"纯音乐"、段落标题等非歌词行。网易的 JSON 行除外。
- **N-3** 背景人声唱进下一句时，延续到下一行上方显示。02 方案引用的 am-lyrics 有这条，三家都没有。
- **N-4** 尾奏的间奏点。
- **N-5** 三人以上的第三列，或合唱居中。
- **N-6** `dur`、帧格式时间、`xml:space`。
- **N-7** 按用户语言挑译文。只有 A 的转换函数接受语言参数，播放器层没有。

---

## 7. 对我们的建议

### 7.1 CA 渲染器（Swift）

1. **时间线状态机照 A 0.7.2 的语义重写**，不搬代码：
   - 播放集合：命中 [start, end) 的行。
   - 高亮集合：播放集合，加上"上一次有新行开始"以来唱完的行。
   - 只有新行开始，才清掉唱完的行。
   - 进入间奏或曲末时清空全部高亮：间奏取前缀最大结束，≥7s；曲末取全部行的最大结束。
   - seek：取最后一个非零时长、起点 ≤ t 的行作锚，把锚起点时还没唱完的行恢复高亮。
   - 零时长行不高亮、不作 seek 锚、不挡后续行。
   - A 的 `timeline-controller.test.ts` 有 52 例（[a-tlt80] 一带），可以改写成 selftest 规格。
2. **滚动锚单独算**，不直接用"最小高亮下标"：
   - 建议规则：锚 = 主唱尚未结束、开始最早的行；没有就取最近开始的行。背景人声尾巴不占锚。
   - 定稿前，用 `apple-music-duet.ttml` 的 L3–L6 时间在 Music.app 上截图核对。看 Apple 是滞后一行（A 的结果），还是跟着正在唱的行（Ac 的结果）。
   - 锚行到最新高亮行之间的行一律 active：不模糊、不缩小（A 的 `resolveIsActive`）。
   - 聚焦块整体随滚动、块内不错开；块下方的行才错开（Ac 的 `focusEnd`）。
3. **逐行和逐字按行区分**（Ac），不按整首（A）。
   - `lm:sync="line"` 的行不合成假逐词时间，不触发强调、辉光和逐字上浮。
   - 这种行整行线性扫过，或整行一起亮。
4. **扫线 x(t) 的构造**，用在 `LineProgressGradientLayer` 上：
   - 按逻辑顺序遍历音节，时间单调化：t′ᵢ = max(tᵢ, 上一音节的 t′ 结束)。重叠或倒序的音节串行扫过（A 的做法）；不要按开始时间排序（Ac 会跳）。
   - 只在正的间隙停住。零时长音节的宽度并到下一段。
   - 最后一段必须落一个终点帧，补上 A 的行末零时长音节点不亮。
   - 软边要完整进出：首音节外扩 1.5f、末音节外扩 0.5f（A），或首末各外扩半个软边（Ac）。
   - 折行后每个视觉行一张渐变遮罩。扫线的逻辑位置映射成"第几行、行内 x"；软边跨行时，两行同时部分点亮（A 的连续效果）。
5. **强调判定**：
   - 在合并后的整词上判（A 0.7.2 #632），不要"任一音节满足"（R）。
   - 行尾词按下标判定，不用字符串包含。
   - 时长和字数门槛按 02 方案。
6. **停用时的回落**（A）：
   - 已开始的强调，过峰继续、未过峰倒放，≤250ms 回到原状；
   - 未开始的动画停在原状，免得停用后在非活跃行上触发。
7. **书写系统**：
   - 一律按 grapheme 拆，不按 UTF-16 单元；
   - CJK 按 Unicode Script（Han、Hiragana、Katakana）判，不用 U+0800–U+9FFC 区间；
   - 一个音节里混有多种书写系统时分段，空白、标点、组合符、ZWJ 跟前一段（Ac）；
   - RTL 由首个强方向字符决定，镜像几何、不镜像时间（Ac）。
8. **背景人声**：
   - 一行允许多段（Ac），按首音节早于或晚于主句分上下；
   - 显隐窗口取主句与背景人声的并集；
   - 括号只剥"成对包住整句"的那一对（Ac 的 `stripEnclosingParentheses`）。
9. **对唱**：
   - AM 交替：person 换人就翻转；group 在左，不参与；首个 other 在右。
   - 行缺 agent 时保持当前侧（Ac），不默认 v1（A）。
   - 先按时间排好序，再算交替。
   - 间奏点跟下一行同侧。
10. **间奏点**（A）：
    - 前缀最大结束（含背景人声尾巴）到下一行起点 ≥7s；
    - 进场先等 500ms，前奏不等；
    - 可用时长不足 910ms 就不出点，焦点直接给下一行。
11. **时钟与跳转**：
    - 逐字效果每帧按 t_lyrics 求值，天然支持倍速，避开 A 的 WAAPI 问题；
    - 跳转以显式事件为主；兜底用 A 的漂移判定：max(150ms, 0.5 × Δ)，Δ 最多按 800ms 计；倒退一律当跳转。
12. **渲染侧的输入兜底**：
    - start > end 的音节就地夹成零时长，不抛错；
    - 行时间至少覆盖全部音节和背景人声；
    - 绝不因为一行坏数据整首不显示。

### 7.2 聚合器（Go）与 TTML 输出

1. **写出的 TTML 要让 A、R、Ac 三家都读对**，以最严格者为准：
   - 每个 `<p>` 都带 `itunes:key`、`begin`、`end`：A、R 丢无 key 的行，Ac 丢无 end 的行。
   - 不写 `dur`。
   - 时间一律写 clock-time `m:ss.mmm`，**不写** `12.345s`：Ac 会解析错。02 方案 §1.2 的"解析侧同时接受 offset-time"只适用于我们自己的解析器。
   - 有时间的 span 只放在 `<p>` 或 `x-bg` 的直接子层，不包在无时间的 span 里。`<p>` 里不放无时间的正文。
   - 一行最多一个 `x-bg`：A、R 只留最后一个。两段背景人声要么合并成一个 x-bg，中间靠音节时间留空；要么拆成两行。
   - 用 UTF-8 原文，不写数字字符引用：Ac 不解码。
   - 每首只写**一种**译文语言。A 取第一种，Ac 取最后一种，只写一种两边才一致。这正好与 02 方案"只取一个来源"相符。
   - 行按起点排序写出；agent 全部在 head 里声明，并带 type。
   - ruby 的每个 `tts:ruby="text"` 都要带时间，否则不写 ruby。
   - 不产生零时长的末音节：标点并进前一个音节，或者至少给 1ms。
2. **来源解析的边界规则**，吸收各家的长处：
   - LRC，照 A 的 SPL 超集：
     - 同时间戳、非括号的行是译文，可以不相邻；
     - 无时间戳的行是紧邻上一组的译文；
     - 只有时间戳的行是上一行的显式结尾；
     - `[t1][t2]` 展开并去重；
     - 秒与毫秒之间接受 `:`；毫秒位数不足时右补零，`.5` 即 500ms；
     - `#`、`//` 开头是注释；
     - 末行结束不要用 999:59.999，改用曲长，或"下一行起点 / +1000ms"。
   - 括号背景人声用成对匹配判（Ac），不要只看首尾字符（A）。
   - 同时间戳的两行，在对唱来源里可能是两人同时唱，不能一律当译文。只有文字是另一种书写系统（比如汉字对外文）才当译文，否则保留为并发行。
   - YRC、QRC、KRC：首音节早于行首按相对时间（Ac、R 的启发式）。KRC 遇到重复行首 +3ms 的做法会把真正的并发行串行化，聚合时不要用，保留同起点。
   - 网易 `{` 开头的 JSON 行跳过（Ac、R），同时并入 02 方案的署名清洗。
   - 说话人前缀：KRC 的"男：""女：""合："转成 agent（v1、v2、v1000），并从正文删掉；不要像 Ac 那样只切换左右。
3. **时间清洗**：
   - 存储的 TTML 保留来源原有的重叠，不裁。
   - A 的阈值用在聚合的校验和报告里：≥500ms 有意；100–500ms 且大于下一行 10% 有意；其余是噪声。噪声重叠在 `lm:provenance` 里记一笔，由渲染端决定是否裁。
   - 校验项：
     - 行、音节、注音、背景人声的 start ≤ end；
     - 行时间覆盖全部音节和背景人声；
     - 时间单调。
   - 逐字乱序的行（A 测试里那种）降级成逐行，不原样写出。
4. **读音对齐**：把别的来源的逐音节读音挂到基准音节上。
   - 用 Ac 的做法：
     - 片段数与音节数相等，按序号配；
     - 否则按时间重叠最大分配，单调不回退；
     - 跳过标点音节；
     - 片段拼起来与原文不一致，退回整行。
   - 再加 A 的 ±2ms 快速通道。
   - 不改基准音节的时间。
5. **译文配对**：
   - 一对一分配，每条译文最多挂一行，避免 R 的 850ms 最近邻重复挂。
   - ELRC 式"±150ms 内的下一行即译文"，只在两行书写系统不同时成立。
6. **对唱**：
   - Apple 有 agent 就照抄；
   - LYS 属性位 2、5、8 → 右侧；
   - ELRC 的 `v1:`、`v2:` → agent；
   - 其余逐行来源不臆造对唱。

### 7.3 可以直接改写成测试的用例

1. **A 时间线**，来自 [a-tlt80]、[a-tlt157]、[a-tlt300]、[a-tlt629]、[a-tlt760]：
   - 同起点同时高亮；
   - 重叠行唱完后保持到下一句；
   - 长行包住短行时不提前出间奏；
   - 6999ms 不算间奏；
   - seek 进空隙时回填上一组；
   - 零时长行不回填。
2. **A 优化器**，来自 [a-optt219]、[a-optt289]：
   - 100、101、200、201、499、500ms 六个阈值；
   - 链式 A/B/C；
   - 五种提前量。
3. **A LRC**，来自 [a-lrct440]、[a-lrct574]、[a-lrct657]：
   - 同时间戳译文，相邻和不相邻两种；
   - 无时间戳译文；
   - 显式行尾；
   - 乱序逐字；
   - 重复的逐字行；
   - 部分括号不算背景人声。
4. **A TTML**，来自 [a-ttt534]、[a-ttt465]、[a-ttt620]：
   - 5ms 的"、"不配音译；
   - 只有背景人声译文；
   - 多歌手的左右快照，只用时间和 agent。
5. **Ac**，来自 [c-pt45]、[c-trt18]、[u-pt108]、[u-pt286]、[u-pt256]：
   - 成对括号：`(ooh) yeah (ooh)` 不剥，`((x))` 剥两层；
   - 读音按序号配、按重叠配；
   - 伴唱显隐窗口；
   - RTL 混排；
   - 长停顿期间不逐帧计时。
6. **本文 §6 的失败场景，反过来做回归**：A-1、A-2、A-6、A-8、A-10、A-18、Ac-2、Ac-5。
7. **Apple 夹具的时间统计**，作为聚合清洗的基线（只用时间）：
   - `apple-music-duet.ttml`：58 行中 27 对相邻重叠，中位 825ms；按 A 的阈值 20 对有意、7 对会被截，其中 L49/L50 重叠 499ms；
   - `apple-music-other-duet.ttml`：71 行中 16 对相邻重叠，中位 2289ms；14 对有意、2 对会被截。

---

## 链接表

[a-tl6]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/timeline.ts#L6
[a-tl258]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/timeline.ts#L258-L271
[a-tl304]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/timeline.ts#L304-L385
[a-tl392]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/timeline.ts#L392-L474
[a-tl455]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/timeline.ts#L455-L473
[a-tl485]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/timeline.ts#L485-L557
[a-tl611]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/timeline.ts#L611-L641
[a-tlt80]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/test/timeline-controller.test.ts#L80-L135
[a-tlt157]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/test/timeline-controller.test.ts#L157-L223
[a-tlt241]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/test/timeline-controller.test.ts#L241-L259
[a-tlt300]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/test/timeline-controller.test.ts#L300-L377
[a-tlt486]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/test/timeline-controller.test.ts#L486-L515
[a-tlt629]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/test/timeline-controller.test.ts#L629-L675
[a-tlt760]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/test/timeline-controller.test.ts#L760-L803
[a-idx777]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/index.ts#L777-L789
[a-idx816]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/index.ts#L816-L845
[a-idx926]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/index.ts#L926-L941
[a-idx955]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/index.ts#L955-L962
[a-idx1023]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/index.ts#L1023-L1087
[a-focus101]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/focus.ts#L101-L140
[a-dots153]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/interlude-dots.ts#L153-L219
[a-seek13]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/seek-detector.ts#L13-L97
[a-dm45]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/lyric-data-manager.ts#L45-L49
[a-dm108]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/lyric-data-manager.ts#L108-L127
[a-val37]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/validate-lyric.ts#L37-L58
[a-valt33]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/test/validate-lyric.test.ts#L33-L56
[a-opt14]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/optimize-lyric.ts#L14-L20
[a-opt25]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/optimize-lyric.ts#L25-L45
[a-opt50]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/optimize-lyric.ts#L50-L64
[a-opt71]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/optimize-lyric.ts#L71-L99
[a-opt104]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/optimize-lyric.ts#L104-L137
[a-opt149]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/optimize-lyric.ts#L149-L189
[a-opt194]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/optimize-lyric.ts#L194-L287
[a-optt219]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/test/optimize-lyric.test.ts#L219-L249
[a-optt289]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/test/optimize-lyric.test.ts#L289-L351
[a-line80]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/base/line.ts#L80-L88
[a-ll116]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/lyric-line.ts#L116-L188
[a-ll405]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/lyric-line.ts#L405-L484
[a-ll465]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/lyric-line.ts#L465-L468
[a-grpdom125]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/lyric-group.ts#L125-L173
[a-float36]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/animation/float/index.ts#L36-L63
[a-mask123]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/animation/mask/animator-web.ts#L123-L172
[a-mask174]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/animation/mask/animator-web.ts#L174-L186
[a-mask202]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/animation/mask/animator-web.ts#L202-L258
[a-mask260]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/animation/mask/animator-web.ts#L260-L293
[a-maskutil]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/lyric-player/dom/animation/mask/utils.ts#L4-L16
[a-split16]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/lyric-split-words.ts#L16-L169
[a-split92]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/lyric-split-words.ts#L92-L163
[a-split136]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/lyric-split-words.ts#L136-L147
[a-cjk]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/utils/is-cjk.ts#L1-L3
[a-emt46]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/test/lyric-line-emphasize.test.ts#L46-L138
[a-css313]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/core/src/styles/lyric-player.module.css#L313-L333
[a-ttp59]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L59-L72
[a-ttp111]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L111-L155
[a-ttp399]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L399-L479
[a-ttp481]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L481-L514
[a-ttp516]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L516-L566
[a-ttp575]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L575-L576
[a-ttp588]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L588-L589
[a-ttp614]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L614-L667
[a-ttp692]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L692-L725
[a-ttp727]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L727-L744
[a-ttp765]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L765-L784
[a-ttp786]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L786-L825
[a-ttp827]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L827-L938
[a-ttp940]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L940-L999
[a-ttp1001]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L1001-L1019
[a-ttp1049]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/parser.ts#L1049-L1075
[a-conv30]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/utils/amll-converter.ts#L30-L110
[a-conv112]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/utils/amll-converter.ts#L112-L155
[a-conv198]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/utils/amll-converter.ts#L198-L262
[a-gen88]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/generator.ts#L88-L101
[a-gen168]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/src/generator.ts#L168-L197
[a-ttt465]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/tests/parser.test.ts#L465-L498
[a-ttt534]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/tests/parser.test.ts#L534-L573
[a-ttt620]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/tests/parser.test.ts#L620-L633
[a-snap]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/tests/__snapshots__/parser.test.ts.snap
[a-fix-duet]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/tests/fixtures/apple-music-duet.ttml
[a-fix-other]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/ttml/tests/fixtures/apple-music-other-duet.ttml
[a-lrc88]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/lrc/parser.ts#L88
[a-lrc111]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/lrc/parser.ts#L111-L174
[a-lrc137]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/lrc/parser.ts#L137-L149
[a-lrc262]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/lrc/parser.ts#L262-L305
[a-lrc319]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/lrc/parser.ts#L319-L333
[a-lrc335]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/lrc/parser.ts#L335-L369
[a-lrc371]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/lrc/parser.ts#L371-L453
[a-lrc455]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/lrc/parser.ts#L455-L503
[a-lrch49]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/lrc/helpers.ts#L49-L84
[a-lutil76]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/utils.ts#L76-L80
[a-yrc19]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/yrc.ts#L19-L96
[a-qrc22]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/qrc.ts#L22-L79
[a-lys33]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/src/formats/lys.ts#L33-L100
[a-lrct440]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/test/lrc-like.test.ts#L440-L572
[a-lrct574]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/test/lrc-like.test.ts#L574-L614
[a-lrct657]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/lyric/test/lrc-like.test.ts#L657-L732
[a-doc-seek]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/docs/src/content/docs/guides/component/seeking.md
[a-doc-formats61]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/docs/src/content/docs/guides/lyric/formats.md?plain=1#L61
[a-doc-formats165]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/docs/src/content/docs/guides/lyric/formats.md?plain=1#L163-L175
[a-pg]: https://github.com/amll-dev/applemusic-like-lyrics/blob/4d8e0270e95c49cb061599de9d08ecf93c0147eb/packages/playground/core/src/components/MainPlayer.vue#L63-L84

[r-eng88]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L88-L134
[r-eng896]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L898-L955
[r-eng139]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L139-L151
[r-eng163]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L163-L244
[r-eng221]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L221-L234
[r-eng256]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngine.kt#L256-L287
[r-mod264]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricModel.kt#L264-L280
[r-mod286]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricModel.kt#L286-L313
[r-mod318]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricModel.kt#L318-L329
[r-mod570]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricModel.kt#L570-L580
[r-mod605]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricModel.kt#L605-L631
[r-mod633]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricModel.kt#L633-L699
[r-mod701]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllLyricModel.kt#L701-L742
[r-lp86]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/LyricParser.kt#L82-L87
[r-lp92]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/LyricParser.kt#L92-L161
[r-lp173]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/LyricParser.kt#L173-L192
[r-lp217]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/LyricParser.kt#L217-L258
[r-lp301]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/LyricParser.kt#L301-L306
[r-tt51]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/TtmlLyricParser.kt#L51-L71
[r-tt76]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/TtmlLyricParser.kt#L76-L140
[r-tt245]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/TtmlLyricParser.kt#L245-L246
[r-tt339]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/TtmlLyricParser.kt#L339-L346
[r-tt566]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/TtmlLyricParser.kt#L566-L606
[r-tt921]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/lyric/TtmlLyricParser.kt#L921-L934
[r-wr620]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L620-L624
[r-wr699]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L699-L745
[r-wr2716]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L2716-L2717
[r-wr2765]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllWordRenderer.kt#L2764-L2765
[r-seg194]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonMain/kotlin/com/leejlredstar/amll/compose/AmllTextSegmentation.kt#L194-L222
[r-et227]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonTest/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngineTest.kt#L227-L263
[r-et265]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonTest/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngineTest.kt#L265-L321
[r-et324]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonTest/kotlin/com/leejlredstar/amll/compose/AmllPlayerEngineTest.kt#L324-L376
[r-lpt30]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonTest/kotlin/com/leejlredstar/amll/compose/lyric/LyricParserTest.kt#L30-L63
[r-ttt142]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonTest/kotlin/com/leejlredstar/amll/compose/lyric/TtmlLyricParserTest.kt#L142-L169
[r-ttt172]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonTest/kotlin/com/leejlredstar/amll/compose/lyric/TtmlLyricParserTest.kt#L172-L232
[r-ttt234]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonTest/kotlin/com/leejlredstar/amll/compose/lyric/TtmlLyricParserTest.kt#L234-L266
[r-mt86]: https://github.com/RedSTARO/AMLL_Jetpack_Compose/blob/0eccec5a46ba885986229c5df799ab4cbdb8cd25/amll-compose/src/commonTest/kotlin/com/leejlredstar/amll/compose/AmllLyricModelTest.kt#L86-L128

[c-tt32]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParser.kt#L32-L50
[c-tt63]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParser.kt#L63-L96
[c-tt114]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParser.kt#L114-L181
[c-tt121]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParser.kt#L121-L122
[c-tt183]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParser.kt#L183-L212
[c-tt229]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParser.kt#L229-L265
[c-tt275]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParser.kt#L275-L309
[c-tt355]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParser.kt#L355-L411
[c-tt446]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParser.kt#L446-L477
[c-xml118]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/utils/SimpleXmlParser.kt#L118-L142
[c-time24]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/utils/TimeUtils.kt#L24-L66
[c-elrc114]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/EnhancedLrcParser.kt#L114-L214
[c-elrc157]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/EnhancedLrcParser.kt#L157-L167
[c-elrc257]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/EnhancedLrcParser.kt#L257-L308
[c-elrc310]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/EnhancedLrcParser.kt#L310-L333
[c-krc67]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/KugouKrcParser.kt#L67-L71
[c-krc121]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/KugouKrcParser.kt#L121-L132
[c-krc134]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/KugouKrcParser.kt#L134-L180
[c-krc182]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/KugouKrcParser.kt#L182-L203
[c-yrc36]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/NeteaseYrcParser.kt#L21-L99
[c-lys56]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/parser/LyricifySyllableParser.kt#L56-L100
[c-kl67]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/model/karaoke/KaraokeLine.kt#L67-L89
[c-paren23]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/model/karaoke/mapper/KaraokeSyllableCollectionMapper.kt#L23-L77
[c-meta14]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/core/utils/LrcMetadataHelper.kt#L14-L62
[c-ttt81]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonTest/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParserTest.kt#L81-L110
[c-ttt324]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonTest/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParserTest.kt#L324-L398
[c-ttt400]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonTest/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLParserTest.kt#L400-L407
[c-trt18]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonTest/kotlin/com/mocharealm/accompanist/lyrics/core/parser/TTMLTransliterationTest.kt#L18-L71
[c-cts]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonTest/kotlin/com/mocharealm/accompanist/lyrics/core/parser/CompressedTimestampTest.kt#L11-L90
[c-elt12]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonTest/kotlin/com/mocharealm/accompanist/lyrics/core/parser/EnhancedLrcParserTest.kt#L12-L31
[c-pt45]: https://github.com/6xingyv/accompanist-lyrics-core/blob/84f343b21da27f323cf7bafd2841af37ab8cbe50/src/commonTest/kotlin/com/mocharealm/accompanist/lyrics/core/model/karaoke/mapper/StripEnclosingParenthesesTest.kt#L45-L62

[u-tl11]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/playback/LyricsPlaybackTimeline.kt#L11-L33
[u-tl71]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/playback/LyricsPlaybackTimeline.kt#L71-L90
[u-tl99]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/playback/LyricsPlaybackTimeline.kt#L99-L112
[u-tl155]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/playback/LyricsPlaybackTimeline.kt#L155-L196
[u-tl221]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/playback/LyricsPlaybackTimeline.kt#L221-L252
[u-pl39]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/preparation/PreparedLine.kt#L39-L51
[u-prep59]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/preparation/LyricsPreparation.kt#L59-L120
[u-prep310]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/preparation/LyricsPreparation.kt#L310-L315
[u-prep462]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/preparation/LyricsPreparation.kt#L462-L491
[u-prep538]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/preparation/LyricsPreparation.kt#L538-L546
[u-row19]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/rendering/RowRenderState.kt#L19-L52
[u-view211]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/composable/lyrics/KaraokeLyricsView.kt#L211-L220
[u-view252]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/composable/lyrics/KaraokeLyricsView.kt#L252-L258
[u-auto86]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/layout/LyricsAutoScroll.kt#L86-L100
[u-chain133]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/layout/LyricsScrollChainState.kt#L133-L149
[u-latin21]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/profile/LatinProfile.kt#L21-L31
[u-latin46]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/profile/LatinProfile.kt#L41-L85
[u-res98]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/text/ProfileResolver.kt#L98-L161
[u-str32]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/commonMain/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/text/String.kt#L32-L46
[u-pt45]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/jvmTest/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/playback/LyricsPlaybackTest.kt#L45-L72
[u-pt108]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/jvmTest/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/playback/LyricsPlaybackTest.kt#L108-L151
[u-pt219]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/jvmTest/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/playback/LyricsPlaybackTest.kt#L219-L240
[u-pt256]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/jvmTest/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/playback/LyricsPlaybackTest.kt#L256-L284
[u-pt286]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/jvmTest/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/playback/LyricsPlaybackTest.kt#L286-L305
[u-pt307]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/jvmTest/kotlin/com/mocharealm/accompanist/lyrics/ui/internal/playback/LyricsPlaybackTest.kt#L307-L317
[u-aft159]: https://github.com/6xingyv/accompanist-lyrics-ui/blob/ebe07cf792b942bb7fcc57d933e5d6ae64ae451e/src/src/jvmTest/kotlin/com/mocharealm/accompanist/lyrics/ui/composable/lyrics/AccompanimentFollowTest.kt#L159-L223
