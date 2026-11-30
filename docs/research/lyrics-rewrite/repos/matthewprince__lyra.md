# matthewprince/lyra 调研笔记

> **依据**：静态阅读提交 `d075478c8ef617acfd7add51a0bf03dc117ae17b` 的全部文件（`src/*.js`、`demo/*`、`build.sh`、`README.md`、`LICENSE`），没有运行。`dist/lyra.js` 去掉首行时间戳后与 `src/ttml.js + engine.js + bg.js` 的拼接逐字节一致，下文只引 `src/`。
>
> **标注**：【核实】对照代码确认；【推断】由代码推得但未运行；【未定】无法确定。
>
> **简写**：`E` = `src/engine.js`，`B` = `src/bg.js`，`T` = `src/ttml.js`。基准 = `00-baseline.md` §2 里 Lyrimuse 对照 AM 录屏拟合的参数。

---

## 1. 基本信息

| 项 | 内容 |
|---|---|
| URL | https://github.com/matthewprince/lyra |
| 完整 SHA | `d075478c8ef617acfd7add51a0bf03dc117ae17b` |
| 最近提交 | 2026-08-08 22:24:08 −0400，"background: bake the blur into the source texture, kill the display-size filter"。浅克隆只看得到这 1 个提交 |
| 许可证 | MIT（`LICENSE`，Copyright (c) 2026 matthewprince） |
| 对 GPL-3.0 的含义 | MIT 与 GPL-3.0 兼容，代码和常量都可以并入 Lyrimuse，只需在第三方声明里保留版权行和许可全文。README 自称 clean-room：为替换 qobuzify-lyrics 里一个 AGPL 渲染包而重写，"没读过那份代码"。这一点无法核实，代码里也没看到可疑痕迹 |
| 技术栈 | 纯 JS（ES5 风格 IIFE，单全局 `Lyra`），CSS 在运行时注入；零依赖。要求 Chromium 104+（独立的 `translate`/`scale` 属性、`@property`）；主题色用相对颜色语法（Chromium 119+） |
| 规模 | `src/` 共 2034 行：`ttml.js` 409、`engine.js` 1275、`bg.js` 350。`demo/` 有演示页（251 行）、解析器测试页（221 行）、样例 TTML 生成脚本（147 行）。`build.sh` 只做拼接 |
| 定位 | 网页端"Apple Music 风格"逐字歌词渲染器：渐变扫字、辉光、弹簧级联滚动、景深模糊、间奏点、对唱、背景人声、封面漂移背景。宿主负责取歌词和播放（作者自用于 Qobuzify） |

---

## 2. 渲染管线

### 2.1 架构【核实】

DOM 每首歌只建一次，之后不重建，也没有虚拟列表（`E:420-524`）：

```
.lyra-root                      contain: layout style
├─ .lyra-bg                     ← bg.js（Lyra.Background.attach）
└─ .lyra-viewport
   └─ .lyra-canvas              ← 整体 translate（滚动弹簧作用在这里）
      └─ .lyra-content          padding clamp(24px,5.5vw,88px)，max-width min(1160px,94%)
         ├─ .lyra-sp-top        44vh
         ├─ .lyra-line × N      或 .lyra-int（间奏点）
         │  ├─ .lyra-w          词，inline-block
         │  │  ├─ .lyra-s ×     音节，扫字渐变在这一层
         │  │  └─ .lyra-wg      辉光孪生层（绝对定位）
         │  │     └─ .lyra-gs × 音节
         │  └─ .lyra-bgv        背景人声，块级，内部同样是 .lyra-w
         ├─ .lyra-credits
         └─ .lyra-sp-bot        52vh
```

- **几何测量**：只在构建、尺寸变化、字体就绪时批量测一次 `offsetTop/offsetHeight/offsetWidth`（`E:527-563`）。帧循环里不读任何布局。
- **动画属性**：只动合成属性 `translate`、`scale`、`opacity`。模糊按档位直接切换、不做过渡，因为模糊过渡会跑在主线程（`E:7-8`）。

### 2.2 帧循环与时钟【核实】

**循环**：单个 `requestAnimationFrame`（`E:1158-1195`），dt 封顶 250ms。宿主若改写过 rAF，可以用 `window.__LYRA_RAF__` 注入原生版本。

**播放位置平滑**：每帧调一次 `getPos()`，然后：

- 播放中：`est += dt`，`err = raw − est`。
  - `|err| > 900ms`：硬重同步，并重放入场动画。
  - 否则 `est += 0.12 × err`（`E:1187-1192`）。
- 暂停中：`|raw − est| > 80ms` 才软重同步，因为宿主的偏移量会抖几毫秒（`E:1178-1186`）。
- 暂停且一切静止：整帧直接返回，零样式写入（`E:1175`）。
- 【推断】`est += dt` 没有乘播放速率。2× 速播放时只靠 12% 的追赶，稳态大约落后 dt/0.12 ≈ 140ms。

**三个时间偏移**（`E:38-43`）：

| 参数 | 值 | 作用 |
|---|---|---|
| `timingOffsetMs` | 110 | 高亮整体提前 110ms。注释：音频输出有延迟，眼睛要先于声音到位 |
| `scrollLeadMs` | 450 | 滚动决策用一个比高亮再早 450ms 的时钟：视图先到位，再亮行（`E:1105-1112`） |
| `graceMs` | 350 | 行结束后再保持激活 350ms，照顾对唱重叠 |

**切后台**：rAF 停止。`visibilitychange` 回来时调用 `resync()`：先加 `.lyra-cut` 类禁用全部过渡两帧，再一次快照到位，避免"追赶风暴"（`E:1143-1155`，`E:188`）。

### 2.3 排版与分词（含 CJK）

**排版**【核实】：完全交给浏览器。

- 词是 `inline-block` 的 `.lyra-w`，词之间插一个空格文本节点；整行 `overflow-wrap: break-word`。
- 行样式：`font-weight:700; font-size:clamp(26px,3.3vw,52px); line-height:1.16; letter-spacing:-.01em`；行距 `margin-bottom: clamp(.55em,1.6vh,.9em)`（`E:71-75`）。

**分词**【核实】：来自 TTML 的空白语义。

- 相邻 `<span>` 之间没有空白文本节点，就并成同一个词；有空白才断词。
- 例外：如果全文没有任何普通空格、只有换行缩进，换行也算断词（`nlBoundary`，`T:173-189`）。

**CJK**：没有专门处理【核实】。由此推出【推断】：

- 中日文 TTML 一般逐字一个 span、字间无空格，整行会被并成"一个词"（含多个音节）。
  - 逐词效果会作用在整行上：抬升、辉光火花，以及 `SCALE_CAP_PX = 4` 的放大封顶。扫字仍然逐音节。
  - 这一行如果 3–12 个字、总长 ≥1s，且其中有一个字的时长超过长音阈值，整行会触发"字母波"。
- 反过来，如果 CJK 文件经过美化（每个 span 换行缩进、全文没有空格），每个字各成一个词。

**RTL**【核实】：每行 `dir=auto`，扫字渐变方向改成 270deg；希伯来、阿拉伯等连写文字不拆字母（`RTL_CHARS`，`E:341`）。

### 2.4 逐效果实现与常量

#### 逐字填色（扫字）【核实】

- **粒度是音节，不是词**。原因是 Chromium bug 41385122：元素有变换或定位过的后代时，`background-clip:text` 会失效，而词元素两者都有（`E:8-10`）。
- **渐变**：当前音节用 `linear-gradient(90deg, sung calc(var(--fill) − 18%), unsung var(--fill))` 配合 `background-clip:text`（`E:111-113`）。软边宽度是音节宽的 18%。
- **驱动**：
  - `--fill` 是注册过的 `@property`（`<percentage>`），每帧只写一个小 span，按整数百分比量化。
  - 从 0 线性走到 **118%**，这样软边正好在状态切到"已唱"时完全离开字形，不会突然跳掉（`E:990-992`）。
- **颜色**（`E:62-64`）：

  | 状态 | 颜色 |
  |---|---|
  | 已唱 | `--lyra-text`，默认 #fff |
  | 激活行的未唱部分 | 文本色 α .34 |
  | 非激活行的音节 | 文本色 α .92，再由行透明度压暗 |

- **单播放头**：每组（主唱一组，每个背景人声各一组）同一时刻最多一个词在扫，词内最多一个音节带渐变（`E:914-916`）。
- **逐行歌词**：默认整行一次性变亮，不扫（`E:117-120`）。可选的 `lineRipple` 会合成 60ms 的逐词错开，默认关闭（作者注释：读起来一卡一卡的）。

#### 字符抬升（逐词包络）【核实】

不是弹簧，也不用 CSS 过渡，而是每帧按歌曲时间算的包络（`E:837-874`，`E:963-980`）。

**词幅度**：`pop = clamp((时长 − 120) / 480, 0.25, 1)`。时长 ≤180ms 约为 0.25，≥600ms 为 1（`E:345`）。

**包络**：

- `atk = smooth((t − st) / min(120, 0.35 × 时长))`
- `e = atk × (p < .65 ? smooth(p/.65) : 1 − .45 × smooth((p − .65)/.35))`
- 也就是 65% 处到峰值，到词尾回落到 55%；之后进入 380ms 的释放段，按 `smooth(1−k)` 归零（`RELEASE_MS = 380`）。

**施加到词上**（`E:845-866`）：

- `q = pop × e`，`grow = smooth(p)`
- `scale = .96 + .04 × grow + 0.032 × q`；横向绝对增长封顶 4px（`SCALE_CAP_PX`），长词不会挤到邻词
- `translateY = 0.008 × (1 − grow) − 0.022 × q`（单位 em）：起步略低，再随弧线上升

**静止状态**：空闲词停在 `scale .96`、`transform-origin: center 80%`；唱完的词停在 1.0，这条"生长弧"是让词"活起来"的主要来源（`E:99`）。

**量化**：q、grow、glow 都按 1/50 取整，值没变就不写样式（`E:853-856`）。

【推断】最大上移：普通词约 0.022em，长音词（e 最高约 1.56）约 0.034em，再加起步时的 0.008em，总行程约 0.03–0.04em。唱完不保持抬起。

#### 长音强调与辉光【核实】

**辉光层**（`E:126-141`）：

- 每个词有一个孪生层 `.lyra-wg`，内含同样的字形，只给已唱部分上色；当前音节用渐变到透明。
- 滤镜是**静态**的：`drop-shadow(0 0 6px rgba(255,255,255,.5)) drop-shadow(0 0 22px rgba(255,255,255,.28))`。动的只有 opacity。

**普通词的"火花"**：`glow = .85 × pop × smooth(p/.15) × (1 − smooth((p − .6)/.4))`（`E:976-978`）。

**长音词**（时长 ≥800ms，`HOLD_MS`，`E:972-975`）：

- 加类 `.lyra-w-hold`，光晕换成 `7px/.68 + 32px/.42`。
- 包络乘以 `1 + smooth(p) × (0.5 + 0.06 × sin((t − st)/175))`：整体膨胀，外加约 1.1s 周期的微颤。
- `glow = min(1, .85 × pop × atk × (1 + .4 × smooth(p)))`。

**字母波（"大音符"处理）**：

- **触发条件**（`E:351-372`）：
  - `letterWave` 开启、未开减弱动态效果；
  - 词长 ≥1000ms，且**最长的单个音节 ≥ waveSylMin**；
  - 不是 RTL 文字，字形数 3–12。

  `waveSylMin = max(650, 1.6 × 全曲音节时长中位数)`，"长"是相对这首歌而言的（`E:428-442`）。像 constellation 这种多音节词，总长够了但没有单个长音节，不会触发。
- **拆法**：每个音节的时长平均分给它的字母，保留真实的演唱节奏。
- **钟形中心**（`E:994-1012`）：中心是连续位置（当前字母内的进度），再用约 90ms 的追随平滑器（`x += (目标 − x) × min(1, dt × 0.011)`）。如果按字母索引离散跳，大约 7Hz，看上去是抖动而不是波。
- **每个字母**（`E:1014-1035`）：
  - `f = 1 / (1 + d^2.2)`，钟形较宽，邻居也会参与
  - `scale = 1 + 0.22 × f × pop`
  - `translateY = −0.05 × f × pop`（em）
  - 辉光 `opacity = min(1, (0.15 + 0.85 / (1 + 0.75d)) × min(1, lift))`
- **退出**：加类 `.lyra-w-waveout`，用 CSS `scale/translate .3s ease, opacity .35s ease` 归位（`E:107`，`E:942-956`）。

#### 换行滚动（弹簧加级联）【核实】

**目标位置**（`E:566-580`）：

- 锚行中心对齐到视口 **40%** 高度（`centerBias: 0.40`），即 `clamp(natY + natH/2 − 0.40 × vh, 0, maxScroll)`。
- 锚前 3 行里如果有还在唱的对唱伙伴，且离结束还有 500ms 以上，目标会被压到它的顶部，保证它留在屏内。

**容器弹簧**（`E:644-664`）：

- 作用在 `.lyra-canvas` 的 `translate` 上，从不动 scrollTop。
- 积分：半隐式欧拉；dt 封顶 90ms；dt > 21ms 时最多分 6 个子步。收敛判定 |Δ| < 0.12px 且 |v| < 1.5px/s。
- 刚度：`followK = 100` 起步。`adaptiveSpring` 按最近 4 次换行间隔的均值自适应：`f = clamp((avg − 1200)/3800, 0, 1)`，`k = 150 − 76f`。1.2s 一句时 k=150，5s 一句时 k=74（`E:586-599`）。
- 阻尼比：`followZeta = 0.65`。注释说约 7% 过冲；0.8 以上过冲不到 2%，看不出来，显得"平"。
- 用户滚动时：k = 430、ζ = 1。
- 【推断】折算：k=100 时 ω = 10 rad/s、周期 0.63s；k 在 74–150 之间时周期 0.73–0.51s；ζ = 0.65 时过冲约 6.8%。

**级联**（`E:600-611`，`E:665-687`）：

- 全局只积分一个弹簧。锚行以下、目标位置加 1.3 屏以内的行，各自回放容器的**运动历史**（最近 ≤100 个样本，线性插值）。
- 每行延迟 `min((i − 锚) × 45ms, 340ms)`。
- 偏移量再乘 `1 + min(0.15, 延迟/2200)`，让波更明显。
- 锚行及以上的行与容器同步移动，不滞后。

**入场动画**（`E:76-77`，`E:510-515`，`E:1126-1140`）：

- 构建时每行播 `lyra-in`：从 opacity 0、下移 16px 进入，`.55s cubic-bezier(.2,.55,.25,1)`，错开 `min(i × 22, 480)ms`。
- seek 后对锚前 2 行到锚后 9 行重放，错开 36ms。

#### 行状态与缩放【核实】

- **样式**（`E:71-82`）：

  | 状态 | opacity | scale | 过渡 |
  |---|---|---|---|
  | 默认 | .34 | .93 | opacity `.6s cubic-bezier(.33,0,.2,1)`；scale `.6s cubic-bezier(.34,1.3,.4,1)`（带过冲） |
  | 激活 | 1 | 1.03 | 时长改为 .28s / .5s，"亮得快、暗得慢" |

  缩放原点 `left center`。
- **激活判定**（`E:1064-1083`）：锚 = 最后一个 `start ≤ pos` 的项。锚前 3 行如果 `pos < end + 350ms`，也保持激活（对唱）。

#### 景深【核实】

按与锚行的距离 d 取档，d 封顶 4（`E:85-93`，`E:741-764`）。只有锚前 5 行到锚后 7 行分档；更远的行回到默认：opacity .34、模糊 3.5px。

| | d=1 | d=2 | d=3 | d=4 |
|---|---|---|---|---|
| 上方（已唱）opacity | .50 | .42 | .36 | .30 |
| 下方（未唱）opacity | .62 | .54 | .46 | .40 |
| 上方 blur | 1px | 1.8px | 2.6px | 3.5px |
| 下方 blur | 0 | 1px | 1.6px | 2.2px |

- 激活行不模糊。悬停的行 opacity .72、去掉模糊。
- 模糊是固定像素值，不随字号变化；档位切换不做过渡。opacity 跟着行的过渡走。
- 方向与 AM 基准一致：已唱的上方退得更狠，未唱的下方保持可读（注释原意）。

#### 背景（`bg.js`）【核实】

**取色与降采样**（`B:58-85`，`B:330-345`）：

- 封面先画到 **24×24** 的 canvas（`crush(img, 24)`），顺带算均色。
- 调色板：按 `(max − min) + 0.4 × max` 给像素打分（偏好饱和、明亮），贪心选最多 4 个颜色，两两 L1 距离 ≥110。

**两张封面层**（`B:100-113`）：

- 各是一张 96×96 canvas，绘制时用 `ctx.filter = "saturate(1.6) blur(1.5px)"`；四周外扩 8px（画成 112px），防止模糊核采到透明边。
- 显示为 160vmax 的正方形、`border-radius: 38%`。显示元素上**不加** CSS filter：最近一次提交就是把显示尺寸的模糊烘进纹理，注释说 2560px 视口下 CSS 模糊要占约 18% 单核。
- 动画（`B:25-26`，`B:38-39`）：

  | 层 | opacity | 周期 | 变换 |
  |---|---|---|---|
  | A | .85 | 80s 匀速循环 | `rotate 0→180→360deg` + `translate(6vmax,0)` + `scale 1→1.18→1` |
  | B | .6 | 100s | `rotate 360→180→0deg`（反转）+ `translate(−8vmax,2vmax)` + `scale 1.25→1.05→1.25` |

**调色板 blob**：64px 的径向渐变（中心 α .5，到 62% 处为 0），显示为 95vmax。【推断】没有音频分析数据时它们没有动画，全部叠在中心。

**压暗与底色**（`B:40-41`）：`radial-gradient(ellipse at 50% 40%, rgba(0,0,0,.28) → rgba(0,0,0,.66))` 再叠一层 `rgba(8,8,12,.38)`；底色 `#0b0b0f`；"永远是暗色"。

**换歌**（`B:170-204`）：新建一组层，双 rAF 后加类，触发 `opacity 1.1s ease` 淡入；旧组 1.3s 后移除。没有封面时用 accent → #16324a → #101018 的线性渐变兜底。

**音频响应**（可选，需 Qobuzify `/v2/analysis` 的 segments/beats/energy，`B:141-296`）：按节拍网格的"冲击"缩放整组（`1 + .22 × atkScale × punch^1.3 + …`）；层的转速随能量变化；亮度洗白层跟随能量曲线。和 Lyrimuse 没有直接关系，不展开。

#### 间奏点【核实】

**生成条件**（`E:449-459`，`E:503-508`）：

| 位置 | 最小空隙 | 点的区间 |
|---|---|---|
| 两行之间 | `interludeMinMs = 2600` | `[上一行末 + 200, 下一行起 − 150]` |
| 首行之前 | `interludeLeadMs = 4000` | `[0, 首行起 − 150]` |
| 尾奏 | 2600 + 1500 | `[末行 + 300, 曲长 − 400]` |

**三颗点**（`E:145-155`，`E:1090-1096`）：

- 直径 .32em、间距 .3em、白色。
- 进度 f 线性推进；第 k 颗（k = 0, 1, 2）`opacity = clamp(.22, 3f + .22 − k, 1)`，依次点亮，大约在 f = .26 / .59 / .93 时各自全亮。
- 呼吸：整组 `scale 1→1.09`，`ease-in-out infinite alternate`，默认半周期 2.2s。有分析数据时改为"4 拍一周期"，即 `4 × 60000 / bpm`，夹在 1200–3200ms（`E:1261-1266`）。只在激活时播放。
- 出现：opacity 0→1（.4s ease）、scale .6→1（.5s `cubic-bezier(.3,.7,.25,1.15)`）。
- 收起：结束前 450ms 进入退出态，opacity 0、scale 1.18。

#### 对唱、背景人声、译文、罗马音【核实】

- **对唱**（`T:145-163`，`E:78-79`，`E:464-468`）：
  - head 里声明的第一个 agent 左对齐；
  - 其余 agent 用 `text-align: end`，缩放原点 `right center`；
  - `type="group"` 或 `v1000` 的合唱 agent 居中。
  - JSON 源改用 `OppositeAligned` 字段。
- **背景人声**（`E:143`，`E:490-496`，`E:1098-1099`）：`x-bg` 作为主行内部的块级子元素，`.58em`、字重 600、opacity .8、上边距 .15em；有独立的扫字组，也有抬升和辉光。
- **译文、音译、罗马音**：解析时直接丢弃 `x-translation`、`x-transliteration`、`x-roman`，注释写着"不渲染（v1）"（`T:79`）。**不支持**。

#### 对齐【核实】

主行 `text-align: start`，LTR 下就是左对齐，缩放原点在左中。对唱伙伴右对齐，只有合唱 agent 居中。没有整体居中的选项。

#### 交互【核实】（`E:690-729`）

- 滚轮或触摸拖拽（鼠标拖拽不算）进入用户模式 15s（`userIdleMs`；注释：3s 比读完一段还短）。期间不自动跟随，底部出现"Resume"按钮。
- 点击某行：seek 到行首，并恢复自动跟随。悬停的行变亮、去模糊。
- 可选：宿主提供 `onRefetch` 时出现"Wrong lyrics?"按钮；另有关闭按钮和 toast。

#### 性能手段【核实】

- 每首歌建一次 DOM；帧内零布局读取；只动合成属性；`will-change` 只给附近的行和正在级联的行（`E:81`）。
- 样式写入都量化过：容器 translate 变化 <0.18px 不写；级联行 <0.22px 不写；扫字按整数百分比；包络按 1/50。
- `stats()` 暴露帧数、样式写入数和最坏帧耗时，供核对。
- 模糊按档位切换、不过渡；背景把模糊烘进 96px 纹理，显示层零滤镜。
- 减弱动态效果时：关掉级联、辉光、景深模糊、字母波和入场动画（`E:219-221`，`E:189-192`）。

---

## 3. 歌词解析与处理【核实】

| 项 | 内容 |
|---|---|
| 支持格式 | Apple 风格 TTML：Word/Line/None 计时、`ttm:agent`、`x-bg`、songwriters。Qobuzify API JSON：单位是秒，`Syllable/Line`，字段 `IsPartOfWord`、`OppositeAligned`、`Background`。LRC 与增强 LRC（`<mm:ss.xx>`）。没有时间戳的纯文本，作为静态页显示 |
| 格式嗅探 | `T:390-408`：以 `<` 开头按 TTML，`{` 按 JSON，否则试 LRC，再不行按纯文本 |
| 内部模型（毫秒） | `{timing: 'word'|'line'|'none', duration, songwriters[], lines: [{kind, start, end, text, align: 'start'|'end'|'center', agent, songPart, key, words: [{start, end, text, syllables: [{start, end, text}]}], background: [{start, end, words}]}]}`（`T:4-8`） |
| 命名空间 | 一律按 localName 匹配：`ttm:`、`itunes:`、`amll:`、无前缀都认；从不按带前缀的名字取属性（`T:10-11`，`T:38-52`） |
| 时钟格式 | `h:mm:ss.fff`、`m:ss.fff`、`ss.fff`、`12.5s`、`500ms`、裸秒；同一文档里可以混用（`T:16-36`） |
| 时间修复 | 没有时间的音节：开始继承前一个的结束，结束取下一个有时间音节的开始；`end < start` 时夹平（`T:89-103`）。行没有结束时间：取下一行开始，末行 +5s（`T:251-256`）。行的时间范围会被逐字范围撑开。`x-bg` 外层自带 begin/end 时，用它给内部没有时间的音节定界（`T:233-240`）。没有时间、内含 span 的包装 `<span>` 会递归展开（`T:81`） |
| 容错 | 裸 `&` 先转义再重解析；TTML 被当成 JSON 字符串转义过（`\"`）时，去转义后重试（`T:129-137`）；去 BOM |
| LRC 细节 | `[offset:+N]` 单位毫秒，正值表示提前。同一行多个时间戳会展开成多行，逐字时间跟着平移。时间戳前没有戳的前导文本保留为第一个词。行尾取下一行开始（`T:339-387`） |
| 逐字/逐行判定 | 任一音节 `end > start` 且 `itunes:timing ≠ line` → `word`；否则有时间 → `line`；`timing="none"` 强制静态 |
| 来源、匹配、缓存 | 库本身**不取歌词**，也不做元数据匹配和缓存，由宿主调用 `load()` 传入。演示页从 `https://api.qobuzify.app/v2/track?name=&artist=` 取歌词，另从 `/v2/analysis` 取背景音频响应数据。`onRefetch` 钩子把"换一个版本"交给宿主处理 |
| 测试 | `demo/test.html` 约 50 条断言：时钟格式、空白语义、美化缩进、无空格文件、对唱、`x-bg`、行模式排除 x-bg 和译文、带前缀的命名空间、合唱居中、被转义的 TTML、LRC 的 offset/重复戳/前导文本、纯文本、JSON 信封等 |

---

## 4. 与 Apple Music 原生的接近程度

**证据**【核实】：

- README 说"全部来自公开的 TTML 文档，以及盯着真实播放器看"。
- 注释里的标定都是目测或对照录像：背景"对照参考视频，响亮段落每 10–15s 要明显重组一次"（`B:267-269`）；"boidu 从视频里发现的"（`E:134`）。
- 测试里有一节"braccato-study adoptions"（`demo/test.html:118`），说明还参考过另一个实现。
- **没有任何实测的 AM 参数**。

**与基准对照**：

| 项 | AM 基准（Lyrimuse 拟合） | Lyra | 判断 |
|---|---|---|---|
| 抬升 | 弹簧 ω=3.65、ζ=0.9，0.06em，唱过的保持 | 瞬态包络约 0.03–0.04em，380ms 回落；另有 .96→1.0 的词缩放 | 偏小，形状不同 |
| 长音 | 非 CJK、≥1s、2–7 个字母；放大 ≤7%；辉光 .55；逐字形错开 | ≥1s 且最长音节 ≥ max(650, 1.6×中位数)；3–12 个字形；放大 ≤22%；钟形连续游走 | 概念一致，幅度大很多 |
| 辉光 | 只给长音词 | 每个词都有"火花"（6px/.5 + 22px/.28） | 多于 AM【推断】 |
| 换行弹簧 | response .62、ζ .84（过冲 <1%） | k 74–150（周期 .73–.51s）、ζ .65（过冲约 7%） | 周期接近，过冲明显偏大 |
| 逐行错开 | 按离视口顶的距离，每 3em 50ms，≤400ms，全屏所有行 | 按行号，锚下方每行 45ms，≤340ms，只有下方 | 形状不同 |
| 锚位置 | 37% | 40% | 接近 |
| 景深 | 上 .36/.31/.26/.22，下 .56/.54/.44/.34；模糊随字号 | 上 .50/.42/.36/.30，下 .62/.54/.46/.40；固定 px，更轻 | 方向一致，更亮更锐 |
| 行缩放 | 基线未记录 | .93 → 1.03 | 【未定】 |
| 背景 | 3 份 1.4/0.7/0.7，240/140/180s，先叠后模糊 | 2 层，80/100s，平移加缩放呼吸，圆角 38% | 只是近似 |
| 译文/罗马音 | 有 | 无 | 缺失 |

**评分：3/5**。效果清单和 AM 一一对应，工程上很细（尤其是全部时间函数化、不卡顿）。但所有常量都是目测的，几个关键参数和 Lyrimuse 拟合的 AM 基准明显不同：抬升是否保持、弹簧过冲、错开方式、长音放大幅度。背景不是 AM 的结构，也不支持译文和罗马音。

---

## 5. 与 Lyrimuse 现有管线的对比

| 效果 | Lyra | Lyrimuse 歌词窗口 | Lyrimuse 悬浮窗 |
|---|---|---|---|
| 驱动模型 | 每帧按歌曲时间重算（纯函数，弹簧每帧积分） | 状态变化时一次装好 CA 动画 | 同左 |
| 时钟 | 每帧轮询，12% 平滑，900ms 硬同步；视觉提前 110ms；滚动再提前 450ms | 锚点外推；epoch、速率、行变化或偏差 >250ms 时重装 | 同左 |
| 扫字 | 逐音节，软边 18%（按音节宽），0→118%；未唱 α .34 | 逐 token，软边每侧 8%（按词宽）；未唱 α .62；句末提前 140ms 填满 | 整行硬边 |
| 抬升 | 瞬态包络，外加 .96→1 的词缩放 | 持久弹簧，0.06em | 无 |
| 长音 | 字母钟形波（≤+22%）+ 长音辉光 | 逐字形错开的放大（≤7%）+ 辉光 .55 + sin 上浮 | 无 |
| 辉光实现 | 孪生字形层 + 静态 CSS drop-shadow，动 opacity | 预模糊剪影作 mask，动 opacity | 无（只有描边） |
| 滚动 | 1 个容器弹簧 + 运动历史回放式级联 | 先一次落位，再逐行用加法弹簧垫回 | 两格上浮换句（默认关） |
| 景深 | 档位 opacity/blur，px 固定，无过渡 | 档位 opacity + 随字号的模糊，0.45s 弹簧过渡 | 无 |
| 背景 | 24px 取样，2 层 CSS 旋转，1.1s 淡入 | 128² 烘焙 3 层，0.5s 交叉淡入 | 无封面背景 |
| 间奏 | ≥2.6s；三点依次亮 + 呼吸 | 三点逐颗亮、同步呼吸；锚点有 ≥6s 规则 | 无 |
| 对唱 | 右对齐 | 按 side 留白 | 左右内缩 |
| 背景人声 | .58em、α .8、有抬升 | 约 .61×、α .6、不抬升 | 不渲染 |
| 译文/罗马音 | 不支持 | 静态图片 | 有 |
| 对齐 | 左（对唱右、合唱居中） | 左 | 居中 |

---

## 6. 可移植性

MIT 许可，可以直接移植，保留版权声明即可。按价值排序：

1. **每帧时间函数化的动画架构**。所有逐词效果都是"歌曲时间的函数"，滚动是每帧积分的弹簧。这正好对应 Metal 每帧渲染（CADisplayLink 或 CAMetalDisplayLink），也避开了"一次装好 CA 动画、漂移靠重装"的老问题。工作量属于架构层面，随重写一起做。
2. **时钟平滑与两条领先时钟**：`est += dt; est += 0.12·err; |err| > 900ms` 时硬同步，暂停时 80ms 门限；滚动领先 450ms；视觉提前 110ms。约 0.5 人日。参数要按 macOS 各播放器的延迟重测，并且应补乘播放速率。
3. **运动历史回放式级联**：只积分一个弹簧，每行读 `history(now − delay_i)`。连续换句时自然叠加，不用管理多条加法动画。可以把 AM 基准的"按距离，每 3em 50ms"延迟规则套进来。约 1 人日。
4. **长音判定**：用"相对本曲"的阈值 `max(650, 1.6 × 音节中位数)`，并要求"最长的单个音节"够长，避免长的多音节词误触发；钟形中心用**连续追随平滑**，避免逐字形跳变。可以和 Lyrimuse 现有的 AM 参数（放大 ≤7%、错开步长）结合。约 1 人日。
5. **TTML 解析的容错用例**：localName 匹配、混合时钟格式、美化缩进与无空格文件的断词启发式、`x-bg` 外层定界、JSON 转义修复、合唱 agent 居中。`demo/test.html` 的断言可以直接改写成 Lyrimuse 新 TTML 解析器的回归用例。约 0.5 人日。
6. **对唱重叠处理**：锚前 3 行内、结束后 350ms 内仍保持激活；滚动目标修正为把仍在唱的伙伴行留在屏内。约 0.5 人日。
7. **间奏规则**：2.6s / 首行前 4s / 尾奏，可作参考。呼吸跟 BPM 需要音频分析，Lyrimuse 暂时没有这类数据。

**不建议移植**：

- 具体运动常量（抬升、弹簧 ζ、景深值、长音放大幅度）：都是目测值，应以 `00-baseline.md` §2 的 AM 拟合值为准。
- CSS 背景：结构和 AM 不像。
- 依赖浏览器排版和 CSS 滤镜的实现细节。

---

## 7. 关键代码索引

permalink 前缀：`https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/`

| 内容 | 位置 | permalink |
|---|---|---|
| 全部运动参数 `DEFAULTS` | `src/engine.js:23` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L23 |
| 行样式与过渡曲线 | `src/engine.js:71` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L71 |
| 激活行 opacity/scale | `src/engine.js:82` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L82 |
| 景深 opacity 档位 | `src/engine.js:87` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L87 |
| 景深 blur 档位 | `src/engine.js:89` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L89 |
| 空闲词 scale .96 | `src/engine.js:99` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L99 |
| 扫字渐变（18% 软边） | `src/engine.js:111` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L111 |
| 辉光层滤镜 | `src/engine.js:128` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L128 |
| 长音辉光 | `src/engine.js:131` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L131 |
| 背景人声样式 | `src/engine.js:143` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L143 |
| 间奏点样式 | `src/engine.js:145` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L145 |
| 词构建、pop、字母波门槛 | `src/engine.js:342` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L342 |
| 本曲长音阈值 | `src/engine.js:441` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L441 |
| 间奏插入 | `src/engine.js:453` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L453 |
| 滚动目标（40%） | `src/engine.js:566` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L566 |
| 自适应刚度、级联布置 | `src/engine.js:571` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L571 |
| 弹簧积分与历史回放 | `src/engine.js:644` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L644 |
| 景深分档逻辑 | `src/engine.js:741` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L741 |
| 包络常量 | `src/engine.js:845` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L845 |
| `applyLift` | `src/engine.js:852` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L852 |
| 释放段 | `src/engine.js:888` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L888 |
| 扫字、包络、字母波主体 | `src/engine.js:916` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L916 |
| 包络公式 | `src/engine.js:966` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L966 |
| 扫到 118% | `src/engine.js:992` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L992 |
| 字母波 | `src/engine.js:998` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L998 |
| 帧函数 | `src/engine.js:1050` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L1050 |
| 滚动领先时钟 | `src/engine.js:1108` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L1108 |
| 重同步 | `src/engine.js:1143` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L1143 |
| 帧循环与时钟平滑 | `src/engine.js:1158` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/engine.js#L1158 |
| 背景层 CSS 动画 | `src/bg.js:23` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/bg.js#L23 |
| 封面压缩与调色板 | `src/bg.js:58` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/bg.js#L58 |
| 层纹理烘焙 | `src/bg.js:100` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/bg.js#L100 |
| 换歌淡入 | `src/bg.js:170` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/bg.js#L170 |
| 时钟格式 | `src/ttml.js:18` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L18 |
| 音节收集与断词 | `src/ttml.js:59` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L59 |
| 无时间修复与成词 | `src/ttml.js:90` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L90 |
| `parseTTML` | `src/ttml.js:126` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L126 |
| agent 对齐 | `src/ttml.js:147` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L147 |
| 换行断词启发式 | `src/ttml.js:173` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L173 |
| `x-bg` 处理 | `src/ttml.js:230` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L230 |
| JSON 适配 | `src/ttml.js:268` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L268 |
| LRC | `src/ttml.js:339` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L339 |
| 格式嗅探 | `src/ttml.js:390` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/src/ttml.js#L390 |
| 解析器测试 | `demo/test.html:31` | https://github.com/matthewprince/lyra/blob/d075478c8ef617acfd7add51a0bf03dc117ae17b/demo/test.html#L31 |

---

## 未能确定

- 更早的提交历史：浅克隆只有 1 个提交。
- 实际观感：没有运行。尤其是 CJK 整行成词后的效果，以及没有分析数据时 blob 是否全叠在中心。
- "braccato"指哪个项目。
- clean-room 声明是否属实。
- AM 原生是否有"非激活行 .93 / 激活行 1.03"这种行缩放，基线没有记录。
