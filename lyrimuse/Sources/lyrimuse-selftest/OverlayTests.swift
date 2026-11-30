import AppKit
import LyrimuseCore
import Foundation

// 桌面悬浮歌词 / 歌词窗口的几何与命中测试。
// 由 main.swift 的注册表按组调用;往这一组加断言就写进下面这个函数体里(顺序执行,失败只计
// 数不中断)。要开新的一组见 main.swift 顶部说明。

@MainActor
func runOverlayTests() {
    runFloatingLyricsChecks()
    // ---- GapDotsCurve.opacityKeyframes:间奏三点交给 Core Animation 的亮度关键帧 ----
    do {
        let start = 10_000, end = 22_000
        for dot in 0..<GapDotsCurve.dotCount {
            for from in [10_000.0, 13_500.0, 17_000.0, 21_999.0] {
                let frames = GapDotsCurve.opacityKeyframes(dot: dot, startMs: start, endMs: end, fromMs: from)
                expectEqual(frames.first?.ms, from, "间奏三点关键帧: 从装动画那一刻起排(dot \(dot) from \(from))")
                expectEqual(frames.last?.ms, Double(end), "间奏三点关键帧: 排到间奏结束")
                // 关键帧之间线性插值必须逐点等于现算的 opacity —— 这正是「4 个关键帧就精确」的前提。
                var exact = true
                var t = from
                while t <= Double(end) {
                    let k = frames.lastIndex(where: { $0.ms <= t }) ?? 0
                    let a = frames[k], b = frames[min(k + 1, frames.count - 1)]
                    let f = b.ms > a.ms ? (t - a.ms) / (b.ms - a.ms) : 0
                    let interp = a.opacity + (b.opacity - a.opacity) * f
                    let want = GapDotsCurve.opacity(dot: dot, progress: GapDotsCurve.progress(posMs: Int(t), startMs: start, endMs: end))
                    if abs(interp - want) > 0.002 { exact = false }
                    t += 37
                }
                expectEqual(exact, true, "间奏三点关键帧: 线性插值逐点等于现算亮度(dot \(dot) from \(from))")
            }
        }
        expectEqual(GapDotsCurve.opacityKeyframes(dot: 0, startMs: start, endMs: end, fromMs: 22_000).isEmpty, true,
                    "间奏三点关键帧: 已到结束时间不排")
        // 歌词窗口那一份(07 章决策 105):时刻同一套,线性插值同样逐点等于现算的 windowOpacity
        for dot in 0..<GapDotsCurve.dotCount {
            for from in [10_000.0, 15_000.0, 21_999.0] {
                let frames = GapDotsCurve.windowOpacityKeyframes(dot: dot, startMs: start, endMs: end, fromMs: from)
                expectEqual(frames.map(\.ms), GapDotsCurve.opacityKeyframes(dot: dot, startMs: start, endMs: end, fromMs: from).map(\.ms),
                            "窗口三点关键帧: 时刻跟悬浮歌词那一份相同(dot \(dot) from \(from))")
                var exact = true
                var t = from
                while t <= Double(end) {
                    let k = frames.lastIndex(where: { $0.ms <= t }) ?? 0
                    let a = frames[k], b = frames[min(k + 1, frames.count - 1)]
                    let f = b.ms > a.ms ? (t - a.ms) / (b.ms - a.ms) : 0
                    let interp = a.opacity + (b.opacity - a.opacity) * f
                    let want = GapDotsCurve.windowOpacity(dot: dot, progress: GapDotsCurve.progress(posMs: Int(t), startMs: start, endMs: end))
                    if abs(interp - want) > 0.002 { exact = false }
                    t += 37
                }
                expectEqual(exact, true, "窗口三点关键帧: 线性插值逐点等于现算亮度(dot \(dot) from \(from))")
            }
        }
    }

    // ---- WindowCoverage:几乎被别的窗口整扇盖住(补 occlusionState 的盲区) ----
    do {
        // 实测那组几何:歌词窗口 (0,33,1470×863),终端只盖到 y=880,底下露一条 16pt 的缝。
        let lw = CGRect(x: 0, y: 33, width: 1470, height: 863)
        let term = CGRect(x: 0, y: 33, width: 1470, height: 847)
        expectEqual(WindowCoverage.isEffectivelyHidden(target: lw, covers: [term]), true,
                    "窗口遮挡: 只露一条 16pt 的缝(实测那组)算看不见")
        expectEqual(WindowCoverage.isEffectivelyHidden(target: lw, covers: []), false,
                    "窗口遮挡: 没有遮挡物时可见")
        expectEqual(WindowCoverage.isEffectivelyHidden(target: lw, covers: [lw]), true,
                    "窗口遮挡: 整扇盖住算看不见")
        let fortyGap = CGRect(x: 0, y: 33, width: 1470, height: 823)
        expectEqual(WindowCoverage.isEffectivelyHidden(target: lw, covers: [fortyGap]), false,
                    "窗口遮挡: 露一条 40pt(一行歌词露得出来)仍算可见")
        let far = CGRect(x: 2000, y: 0, width: 800, height: 600)
        expectEqual(WindowCoverage.isEffectivelyHidden(target: lw, covers: [far]), false,
                    "窗口遮挡: 不相交的窗口不算遮挡")
        // 两扇窗拼起来盖住:左右各一半,中间不留缝。
        let left = CGRect(x: 0, y: 0, width: 735, height: 1000)
        let right = CGRect(x: 735, y: 0, width: 735, height: 1000)
        expectEqual(WindowCoverage.isEffectivelyHidden(target: lw, covers: [left, right]), true,
                    "窗口遮挡: 两扇窗拼起来整扇盖住也算")
        let area = WindowCoverage.uncoveredArea(target: lw, covers: [term])
        expectEqual(abs(area - 1470 * 16) < 1470 * 4, true, "窗口遮挡: 露出面积 ≈ 1470×16(实测 \(area))")
    }

    // ---- LyricDuetLayout: 对唱行的两侧内缩 ----
    do {
        let L = LyricDuetLayout.self
        // 没有对唱信息的行一律 0 —— 普通歌的排版必须逐像素不变,这是回归护栏
        do {
            let i = L.insets(for: nil, availableWidth: 400, fontSize: 30)
            expectEqual(i.leading, 0, "对唱内缩: 无声部信息不留白(leading)")
            expectEqual(i.trailing, 0, "对唱内缩: 无声部信息不留白(trailing)")
        }
        // 左声部远侧(右边)留得比近侧(左边)多,右声部反过来——近侧非零是
        // 加的:不让字贴着卡片真边缘,近侧永远是远侧的一半。
        do {
            let i = L.insets(for: .leading, availableWidth: 400, fontSize: 200)
            expectEqual(i.leading, 30, "对唱内缩: 左声部近侧(左边)也留,是远侧的一半")
            expectEqual(i.trailing, 60, "对唱内缩: 左声部远侧(右边)留 15%")
        }
        do {
            let i = L.insets(for: .trailing, availableWidth: 400, fontSize: 200)
            expectEqual(i.leading, 60, "对唱内缩: 右声部远侧(左边)留 15%")
            expectEqual(i.trailing, 30, "对唱内缩: 右声部近侧(右边)也留,是远侧的一半")
        }
        // 合唱两边都留 —— 它既不属于左也不属于右
        do {
            let i = L.insets(for: .center, availableWidth: 400, fontSize: 200)
            expectEqual(i.leading, 60, "对唱内缩: 合唱左边也留")
            expectEqual(i.trailing, 60, "对唱内缩: 合唱右边也留")
        }
        // 字号封顶接管:窗口很宽时 15% 会变成一大片空白,4 个字宽就够读出偏向了
        // (近侧同理按一半的字宽封顶)。
        do {
            let i = L.insets(for: .leading, availableWidth: 4000, fontSize: 30)
            expectEqual(i.trailing, 120, "对唱内缩: 宽窗口下远侧由 4 字宽封顶接管(不是 600)")
            expectEqual(i.leading, 60, "对唱内缩: 宽窗口下近侧由 2 字宽封顶接管(不是 300)")
        }
        // 退化输入不产生负值/NaN(近侧同步核一遍,不止远侧)
        do {
            let zeroWidth = L.insets(for: .leading, availableWidth: 0, fontSize: 30)
            expectEqual(zeroWidth.trailing, 0, "对唱内缩: 宽度为 0 时远侧不留白")
            expectEqual(zeroWidth.leading, 0, "对唱内缩: 宽度为 0 时近侧不留白")
            let negWidth = L.insets(for: .leading, availableWidth: -100, fontSize: 30)
            expectEqual(negWidth.trailing, 0, "对唱内缩: 负宽度远侧不产生负内缩")
            expectEqual(negWidth.leading, 0, "对唱内缩: 负宽度近侧不产生负内缩")
            let zeroFont = L.insets(for: .leading, availableWidth: 400, fontSize: 0)
            expectEqual(zeroFont.trailing, 0, "对唱内缩: 字号为 0 时远侧封顶为 0")
            expectEqual(zeroFont.leading, 0, "对唱内缩: 字号为 0 时近侧封顶为 0")
        }
        // 不变式:任意合法输入下远侧内缩必须 ≥ 近侧——分栏的方向感不能被磨平。
        do {
            for (w, f) in [(400.0, 200.0), (4000.0, 30.0), (100.0, 12.0), (1200.0, 48.0)] {
                let i = L.insets(for: .leading, availableWidth: w, fontSize: f)
                expectEqual(i.trailing >= i.leading, true,
                            "对唱内缩不变式(w=\(w),f=\(f)): 远侧(\(i.trailing)) 必须 ≥ 近侧(\(i.leading))")
            }
        }
    }

    // ---- OverlayDuetAlignmentOverride: 悬浮歌词「对齐方式」覆盖 ----
    do {
        typealias O = OverlayDuetAlignmentOverride
        let D = LyricDuet.Side.self
        // automatic:两个函数都等价于旧行为——对齐值原样兜底居中,装饰值原样传回。
        for real: LyricDuet.Side? in [nil, D.leading, D.trailing, D.center] {
            expectEqual(O.automatic.effectiveAlignmentSide(realSide: real), real ?? .center,
                        "覆盖-自动: 对齐值等价旧的 ?? .center 兜底(real=\(String(describing: real)))")
            expectEqual(O.automatic.effectiveDecorationSide(realSide: real), real,
                        "覆盖-自动: 装饰值原样传回(real=\(String(describing: real)))")
        }
        // 非自动:对齐值固定成选定的方向,不管真实声部是什么(包括完全没有对唱标记的普通歌)。
        for real: LyricDuet.Side? in [nil, D.leading, D.trailing, D.center] {
            expectEqual(O.center.effectiveAlignmentSide(realSide: real), .center,
                        "覆盖-居中: 对齐值恒为居中(real=\(String(describing: real)))")
            expectEqual(O.leading.effectiveAlignmentSide(realSide: real), .leading,
                        "覆盖-左对齐: 对齐值恒为左(real=\(String(describing: real)))")
            expectEqual(O.trailing.effectiveAlignmentSide(realSide: real), .trailing,
                        "覆盖-右对齐: 对齐值恒为右(real=\(String(describing: real)))")
        }
        // 核心安全约束:非自动时装饰值(两侧内缩用)必须恒为 nil——
        // 否则覆盖会让完全没有对唱标记的普通歌也冒出内缩,那不是
        // issue 要的效果(见 OverlayDuetAlignmentOverride 声明处注释)。
        for override in [O.center, O.leading, O.trailing] {
            for real: LyricDuet.Side? in [nil, D.leading, D.trailing, D.center] {
                expectEqual(override.effectiveDecorationSide(realSide: real), nil,
                            "覆盖-\(override): 装饰值恒为 nil,不管真实声部是什么(real=\(String(describing: real)))")
            }
        }
    }

    // ---- OverlayCardGeometry: 卡片内容块与它上方那排控制按钮的横向落点 ----
    //
    // 控制排若只吃外层 VStack 默认的 .center,而卡片按声部靠边,对唱歌一把歌词甩到
    // 右半边就会差出大半个窗宽。这一组钉的就是"两者贴同一条边"这条不变式:算法只有几行,
    // 但它必须跟卡片那一边逐字一致,而本仓已经为"同一个视觉属性两条渲染路径"付过三次账
    // (第 04 章:预览条对齐写死 leading / 灵动岛手搓预览 / 编辑台简化复刻件)。
    do {
        let G = OverlayCardGeometry.self
        let D = LyricDuet.Side.self
        // 1016pt 窗宽 / 31pt 字号那一档的实测 unit;具体数值不重要,不变式才重要。
        let unit: CGFloat = 124
        // = OverlayPlayback.cardHorizontalPadding(那个常量在 App target 里,core 侧拿不到)。
        let pad: CGFloat = 20

        // 卡片内缩:左右声部不留远侧空白,是哪一边看文字贴哪条边(见 04 章决策 51)。nil = 没有对唱信息
        // (普通歌的每一行、对唱歌第一个标记之前的前奏、非自动的「对齐方式」覆盖)——两侧恒为 0,
        // 普通歌排版逐像素不变。合唱两侧仍留 unit。
        expectEqual(G.cardInsets(for: nil, unit: unit).leading, 0, "卡片内缩: 无声部时左侧 0")
        expectEqual(G.cardInsets(for: nil, unit: unit).trailing, 0, "卡片内缩: 无声部时右侧 0")
        expectEqual(G.cardInsets(for: D.leading, unit: unit).leading, 0, "卡片内缩: 左声部近侧不留")
        expectEqual(G.cardInsets(for: D.leading, unit: unit).trailing, 0, "卡片内缩: 左声部远侧不再留白")
        expectEqual(G.cardInsets(for: D.trailing, unit: unit).leading, 0, "卡片内缩: 右声部远侧不再留白")
        expectEqual(G.cardInsets(for: D.trailing, unit: unit).trailing, 0, "卡片内缩: 右声部近侧不留")
        expectEqual(G.cardInsets(for: D.center, unit: unit).leading, unit, "卡片内缩: 合唱两侧都留(左)")
        expectEqual(G.cardInsets(for: D.center, unit: unit).trailing, unit, "卡片内缩: 合唱两侧都留(右)")

        // 核心不变式:控制排的两侧留白 = 卡片内缩 + 卡片水平内边距。两者再按同一个方向
        // 靠边,按钮排的近侧边缘就跟歌词块的近侧边缘严格重合 —— 这条一破,控制排立刻又不在
        // "对应歌词上面"了,而这种偏移只有对唱歌才看得见,极易漏到对拍里才发现。
        for side: LyricDuet.Side? in [nil, D.leading, D.trailing, D.center] {
            let card = G.cardInsets(for: side, unit: unit)
            let ctrl = G.controlsInsets(for: side, unit: unit, cardHorizontalPadding: pad)
            let tag = String(describing: side)
            expectEqual(ctrl.leading - card.leading, pad, "控制排落点: 左侧比卡片多且只多一份内边距(side=\(tag))")
            expectEqual(ctrl.trailing - card.trailing, pad, "控制排落点: 右侧比卡片多且只多一份内边距(side=\(tag))")
        }

        // 回归护栏:没有对唱信息(绝大多数歌)和真正的合唱,两侧留白必须**对称** —— 这两种
        // 情况对齐方向都是 .center,对称才能保证控制排的位置逐像素稳定。
        for side: LyricDuet.Side? in [nil, D.center] {
            let ctrl = G.controlsInsets(for: side, unit: unit, cardHorizontalPadding: pad)
            expectEqual(ctrl.leading, ctrl.trailing,
                        "控制排落点: 无声部/合唱两侧对称,居中位置跟改动前不变(side=\(String(describing: side)))")
        }

        // 「对齐方式」覆盖生效时(非自动),装饰声部恒为 nil —— 控制排跟卡片一起退回"当成
        // 普通歌",两侧只剩卡片内边距,不会因为用户选了左/右对齐就凭空缩进一大块。
        for override in [OverlayDuetAlignmentOverride.center, .leading, .trailing] {
            for real: LyricDuet.Side? in [nil, D.leading, D.trailing, D.center] {
                let decoration = override.effectiveDecorationSide(realSide: real)
                let ctrl = G.controlsInsets(for: decoration, unit: unit, cardHorizontalPadding: pad)
                expectEqual(ctrl.leading, pad,
                            "控制排落点: 覆盖-\(override) 下左侧只剩卡片内边距(real=\(String(describing: real)))")
                expectEqual(ctrl.trailing, pad,
                            "控制排落点: 覆盖-\(override) 下右侧只剩卡片内边距(real=\(String(describing: real)))")
            }
        }
    }

    // ---- OverlayCardGeometry.duetStageInset: 对唱舞台 ----
    //
    // 「如果歌词已经拉得很宽,这时候遇上对唱类歌词,左右两句就会分得很开……哪怕宽度拉得
    // 很宽,也尽量还是居中显示;剩余的宽度留给很长的歌词做冗余」。左右声部只在卡片正中一条
    // 固定宽度的带(舞台)里分栏:近侧多缩进"舞台两侧各让出的量",远侧不留白;带外的宽度是
    // 长句的冗余。
    do {
        let G = OverlayCardGeometry.self
        let D = LyricDuet.Side.self
        let pad: CGFloat = 20 // = OverlayPlayback.cardHorizontalPadding(App target 里的常量)
        let ref = G.duetStageReferenceWidth
        expectEqual(ref, 448, "对唱舞台: 基准宽度 = 默认窗宽 488 − 两侧 20pt 卡片内边距")

        // 回归护栏:不比默认宽的窗口(含默认本身)舞台就是整张卡片,一个像素都不挪。
        expectEqual(G.duetStageInset(availableWidth: 448, fontSize: 31), 0, "对唱舞台: 默认窗宽下不缩进")
        expectEqual(G.duetStageInset(availableWidth: 300, fontSize: 31), 0, "对唱舞台: 比默认窄也不缩进")
        // 拉宽:多出来的宽度两侧各分一半 —— 1400 窗宽可用 1360,减 448 舞台,各让 456。
        expectEqual(G.duetStageInset(availableWidth: 1360, fontSize: 31), 456,
                    "对唱舞台: 1400 窗宽 / 31pt 两侧各让 (1360−448)/2")
        // 大字号按 12 个字宽兜底:48pt × 12 = 576 > 448,舞台按 576 算。
        expectEqual(G.duetStageInset(availableWidth: 1360, fontSize: 48), (1360 - 576) / 2,
                    "对唱舞台: 大字号时舞台按 12 个字宽兜底")
        // 字宽兜底不会把舞台撑出卡片:可用 500、字号 48 → 舞台 min(500, 576) = 500 → 不缩进。
        expectEqual(G.duetStageInset(availableWidth: 500, fontSize: 48), 0,
                    "对唱舞台: 12 字宽超过可用宽度时舞台就是整张卡片")
        // 退化输入不产生负值/NaN。
        expectEqual(G.duetStageInset(availableWidth: 0, fontSize: 31), 0, "对唱舞台: 宽度 0 → 0")
        expectEqual(G.duetStageInset(availableWidth: -100, fontSize: 31), 0, "对唱舞台: 负宽度 → 0")
        expectEqual(G.duetStageInset(availableWidth: 1360, fontSize: 0), 456, "对唱舞台: 字号 0 时只剩基准宽度")
        expectEqual(G.duetStageInset(availableWidth: 1360, fontSize: -5), 456, "对唱舞台: 负字号同字号 0")

        // 1400 窗宽 / 31pt 那一档:unit 走 LyricDuetLayout(15% 被 4 字宽封顶 = 124),现在只喂给
        // 合唱用(左右声部不再用它)。
        let unit = LyricDuetLayout.insets(for: .leading, availableWidth: 1360, fontSize: 31).trailing
        expectEqual(unit, 124, "对唱舞台: 合唱用的内缩是 4 字宽封顶的 124")
        let stage = G.duetStageInset(availableWidth: 1360, fontSize: 31)

        // 舞台进 cardInsets:近侧 = 舞台让出的量,远侧不再留白(指示条已经够用);合唱
        // 本来就居中、不需要舞台,两侧仍是 unit;nil(普通歌 / 前奏 / 覆盖生效)恒 0。
        expectEqual(G.cardInsets(for: D.leading, unit: unit, stageInset: stage).leading, stage, "对唱舞台: 左声部近侧缩进舞台让出的量")
        expectEqual(G.cardInsets(for: D.leading, unit: unit, stageInset: stage).trailing, 0, "对唱舞台: 左声部远侧不再留白")
        expectEqual(G.cardInsets(for: D.trailing, unit: unit, stageInset: stage).leading, 0, "对唱舞台: 右声部远侧不再留白")
        expectEqual(G.cardInsets(for: D.trailing, unit: unit, stageInset: stage).trailing, stage, "对唱舞台: 右声部近侧缩进舞台让出的量")
        expectEqual(G.cardInsets(for: D.center, unit: unit, stageInset: stage).leading, unit, "对唱舞台: 合唱左侧不加舞台")
        expectEqual(G.cardInsets(for: D.center, unit: unit, stageInset: stage).trailing, unit, "对唱舞台: 合唱右侧不加舞台")
        expectEqual(G.cardInsets(for: nil, unit: unit, stageInset: stage).leading, 0, "对唱舞台: 无声部左侧仍是 0")
        expectEqual(G.cardInsets(for: nil, unit: unit, stageInset: stage).trailing, 0, "对唱舞台: 无声部右侧仍是 0")
        expectEqual(G.cardInsets(for: D.leading, unit: unit, stageInset: -10).leading, 0, "对唱舞台: 负的舞台量不产生负内缩")

        // 缺省 stageInset = 0 就是改动前的结果 —— 不传的调用方(歌词窗口那套不走这里,但护栏要在)行为不变。
        for side: LyricDuet.Side? in [nil, D.leading, D.trailing, D.center] {
            let old = G.cardInsets(for: side, unit: unit)
            let new = G.cardInsets(for: side, unit: unit, stageInset: 0)
            let tag = String(describing: side)
            expectEqual(old.leading, new.leading, "对唱舞台: stageInset 缺省时左侧同旧值(side=\(tag))")
            expectEqual(old.trailing, new.trailing, "对唱舞台: stageInset 缺省时右侧同旧值(side=\(tag))")
        }

        // 控制排不变式带着舞台照样成立:两侧留白 = 卡片内缩 + 一份卡片内边距 —— 按钮排跟着
        // 歌词块一起收进舞台,不会歌词进了正中、按钮还钉在窗口两端。
        for side: LyricDuet.Side? in [nil, D.leading, D.trailing, D.center] {
            let card = G.cardInsets(for: side, unit: unit, stageInset: stage)
            let ctrl = G.controlsInsets(for: side, unit: unit, stageInset: stage, cardHorizontalPadding: pad)
            let tag = String(describing: side)
            expectEqual(ctrl.leading - card.leading, pad, "对唱舞台: 控制排左侧只比卡片多一份内边距(side=\(tag))")
            expectEqual(ctrl.trailing - card.trailing, pad, "对唱舞台: 控制排右侧只比卡片多一份内边距(side=\(tag))")
        }

        // 几何核算(1400 窗宽 / 31pt):左声部的字从 x=20+456=476 起,右声部的字到 1400−20−456=924
        // 止 —— 两栏落在正中一条 448 宽的带里,而不是像改动前那样隔着 1360。
        let leftStart = pad + G.cardInsets(for: D.leading, unit: unit, stageInset: stage).leading
        let rightEnd = 1400 - pad - G.cardInsets(for: D.trailing, unit: unit, stageInset: stage).trailing
        expectEqual(leftStart, 476, "对唱舞台: 左声部起笔 x")
        expectEqual(rightEnd, 924, "对唱舞台: 右声部收笔 x")
        expectEqual(rightEnd - leftStart, ref, "对唱舞台: 两栏之间正好一个舞台宽")
        expectEqual((leftStart + rightEnd) / 2, 700, "对唱舞台: 舞台在窗口正中")
        let oldLeftStart = pad + G.cardInsets(for: D.leading, unit: unit).leading
        let oldRightEnd = 1400 - pad - G.cardInsets(for: D.trailing, unit: unit).trailing
        expectEqual(oldRightEnd - oldLeftStart, 1360, "对唱舞台: 改动前两栏隔着整个可用宽度(对照)")

        // 长句冗余:左声部远侧不再留白,换行点一路排到卡片右边缘(1400−20−0=1380)—— 舞台
        // 只挪近侧的起笔位置,不吃掉长句能用的宽度。
        let leftWrapAt = 1400 - pad - G.cardInsets(for: D.leading, unit: unit, stageInset: stage).trailing
        expectEqual(leftWrapAt, 1380, "对唱舞台: 左声部换行点")
        expectEqual(leftWrapAt, 1400 - pad - G.cardInsets(for: D.leading, unit: unit).trailing,
                    "对唱舞台: 左声部换行点跟不加舞台时相同")
    }

    // ---- OverlayCardGeometry.elasticInsetScale:留白只吃"这一行本来就用不到"的富余 ----
    //
    // 判据是**填没填满**,不是**会不会多折一行**:一句话不管让不让留白都要折两行,但让开
    // 之后第一行能多装一个词、右边那截空白才填得上。真实环境里的自然宽由 SwiftUI 的
    // `sizeThatFits(.unspecified)` 量,这里直接喂数字。
    do {
        let G = OverlayCardGeometry.self
        let pad: CGFloat = 20 // = OverlayPlayback.cardHorizontalPadding(App target 里的常量)

        // 没有留白可让:恒 1。绝大多数歌(非对唱 / 窗口不比默认宽)走这一支。
        expectEqual(G.elasticInsetScale(totalInset: 0, availableWidth: 526, naturalContentWidth: 900), 1,
                    "弹性留白: 没有留白可让时恒 1")

        // 短句:富余 126 比理想留白 39 还多,留白照留(排版逐像素不变)。
        expectEqual(G.elasticInsetScale(totalInset: 39, availableWidth: 526, naturalContentWidth: 400), 1,
                    "弹性留白: 短句留白照留")
        // 富余(扣掉 2pt 余量)正好等于理想留白:还是全留。
        expectEqual(G.elasticInsetScale(totalInset: 39, availableWidth: 526, naturalContentWidth: 485), 1,
                    "弹性留白: 富余正好够时全留")

        // 富余不够一整份:按比例退,内容宽比自然宽多出 2pt 余量,对齐到像素也不会少到折行边界以下。
        let k1 = G.elasticInsetScale(totalInset: 39, availableWidth: 526, naturalContentWidth: 500)
        expectEqual(k1, 24.0 / 39, "弹性留白: 富余不够时按比例退")
        expectEqual(526 - 39 * k1, 502, "弹性留白: 退完之后内容宽比自然宽多 2pt")
        expectEqual(G.elasticInsetScale(totalInset: 39, availableWidth: 526, naturalContentWidth: 525), 0,
                    "弹性留白: 富余不到 2pt 余量也整份让开")

        // 一行装不下:留白整份让开,换行前先把整宽吃满。**这一条就是"左侧都没满就换行了"**
        // 的修法 —— 按行数判的旧判据在这里会判成 1(让不让都是两行),空白留着不填。
        expectEqual(G.elasticInsetScale(totalInset: 39, availableWidth: 526, naturalContentWidth: 527), 0,
                    "弹性留白: 差一点装不下就整份让开")
        expectEqual(G.elasticInsetScale(totalInset: 39, availableWidth: 526, naturalContentWidth: 771), 0,
                    "弹性留白: 一行装不下时整份让开")

        // 退化输入:自然宽为负 / 0 当没有内容(全留);可用宽为 0 → 全让。
        expectEqual(G.elasticInsetScale(totalInset: 39, availableWidth: 526, naturalContentWidth: -100), 1,
                    "弹性留白: 负自然宽当空内容,全留")
        expectEqual(G.elasticInsetScale(totalInset: 39, availableWidth: 0, naturalContentWidth: 100), 0,
                    "弹性留白: 可用宽 0 时全让")
        // 留白比可用宽还大:照样只吃富余那么多,内容宽正好落在自然宽上,不会被缩成负数。
        let k2 = G.elasticInsetScale(totalInset: 600, availableWidth: 526, naturalContentWidth: 100)
        expectEqual(k2, 424.0 / 600, "弹性留白: 留白超过可用宽时也只吃掉富余")
        expectEqual(526 - 600 * k2, 102, "弹性留白: 超大留白下内容宽仍比自然宽多 2pt")

        // 控制排跟着同一份系数走 —— 让开多少按钮排就让开多少,不变式仍是"只比卡片多一份内边距"。
        let unit = LyricDuetLayout.insets(for: .leading, availableWidth: 526, fontSize: 36).trailing
        let stage = G.duetStageInset(availableWidth: 526, fontSize: 36)
        expectEqual(stage, 39, "弹性留白: 566 窗宽 / 36pt 的舞台缩进")
        for side: LyricDuet.Side? in [nil, .leading, .trailing, .center] {
            for scale: CGFloat in [0, 0.5, 1] {
                let card = G.cardInsets(for: side, unit: unit, stageInset: stage)
                let ctrl = G.controlsInsets(for: side, unit: unit, stageInset: stage, scale: scale,
                                            cardHorizontalPadding: pad)
                let tag = "side=\(String(describing: side)) scale=\(scale)"
                expectEqual(ctrl.leading - card.leading * scale, pad, "弹性留白: 控制排左侧跟着让开(\(tag))")
                expectEqual(ctrl.trailing - card.trailing * scale, pad, "弹性留白: 控制排右侧跟着让开(\(tag))")
            }
            // scale 缺省 = 1 = 改动前的结果,不传的调用点行为不变。
            let old = G.controlsInsets(for: side, unit: unit, stageInset: stage, cardHorizontalPadding: pad)
            let one = G.controlsInsets(for: side, unit: unit, stageInset: stage, scale: 1, cardHorizontalPadding: pad)
            expectEqual(old.leading, one.leading, "弹性留白: 控制排 scale 缺省同旧值(左)")
            expectEqual(old.trailing, one.trailing, "弹性留白: 控制排 scale 缺省同旧值(右)")
        }
        // 越界的 scale 被夹住,不会算出负留白或者超过一份留白。
        let clampedLow = G.controlsInsets(for: .leading, unit: unit, stageInset: stage, scale: -3, cardHorizontalPadding: pad)
        let clampedHigh = G.controlsInsets(for: .leading, unit: unit, stageInset: stage, scale: 9, cardHorizontalPadding: pad)
        expectEqual(clampedLow.leading, pad, "弹性留白: 负 scale 夹到 0")
        expectEqual(clampedHigh.leading, stage + pad, "弹性留白: 超过 1 的 scale 夹到 1")
    }

    // ---- OverlayRowLayout:图层行的横向排版(字的起止、读音落点、长图总宽) ----
    //
    // 字宽按「字数 × 10」、读音按「字数 × 6」测,每个数都能手算。
    do {
        typealias L = OverlayRowLayout
        func w(_ t: String) -> SyncedLyricWord { SyncedLyricWord(text: t, startMs: 0, durationMs: 100) }
        let main: (String) -> CGFloat = { CGFloat($0.count) * 10 }
        let roma: (String) -> CGFloat = { CGFloat($0.count) * 6 }
        let pad = L.romaSidePadding

        // 一行字:逐个紧挨着排,左右各一份 inset。
        let plain = L.layOut(words: [w("你"), w("好吗")], groups: nil, inset: 3, measureMain: main, measureRoma: roma)
        expectEqual(plain.wordStartXs, [3, 13], "图层排版: 字从 inset 起逐个紧挨")
        expectEqual(plain.wordEndXs, [13, 33], "图层排版: 每个字的右缘")
        expectEqual(plain.boxWidth, 36, "图层排版: 总宽 = 字宽之和 + 两侧 inset")
        expectEqual(plain.romaPlacements.isEmpty, true, "图层排版: 没开逐词罗马音就没有读音")

        // 逐词罗马音:读音比字宽时列宽取读音 + 两侧留白,读音从列首 + 留白起画。
        let g1 = SyncedLyricWordGroup(id: 0, words: [w("痛")], romanization: "tung3")   // 字 10,读音 30+4
        let g2 = SyncedLyricWordGroup(id: 1, words: [w("到没")], romanization: "d")      // 字 20,读音 6+4
        let grouped = L.layOut(words: [], groups: [g1, g2], inset: 0, measureMain: main, measureRoma: roma)
        expectEqual(grouped.wordStartXs, [0, 30 + 2 * pad], "图层排版: 下一组从上一列的列宽之后起")
        expectEqual(grouped.romaPlacements, [L.RomaPlacement(x: pad, text: "tung3"),
                                             L.RomaPlacement(x: 30 + 2 * pad + pad, text: "d")],
                    "图层排版: 读音从各自列首 + 留白起画")
        expectEqual(grouped.boxWidth, 30 + 2 * pad + 20, "图层排版: 字比读音宽时列宽取字宽")
        expectEqual(grouped.flatWords.map(\.text), ["痛", "到没"], "图层排版: 摊平的字保持排版顺序")
        expectEqual(plain.fillEndXs, plain.wordEndXs, "图层排版: 没有读音时填色右缘就是字的右缘")
        expectEqual(grouped.fillEndXs, [30 + 2 * pad, 30 + 2 * pad + 20],
                    "图层排版: 填色右缘延到列尾,读音比字宽的那组唱完时读音也填满(每行最后一组同理)")
        let twoWords = L.layOut(words: [], groups: [SyncedLyricWordGroup(id: 0, words: [w("心"), w("の")], romanization: "kokorono")],
                                inset: 0, measureMain: main, measureRoma: roma)
        expectEqual(twoWords.fillEndXs, [10, 48 + 2 * pad], "图层排版: 一组几个字时只有最后一个字的右缘延到列尾")

        // 没有读音的组(混语言行里的英文词)按一个空格占位,不画读音、列宽照样算留白。
        let bare = SyncedLyricWordGroup(id: 0, words: [w("a")], romanization: nil)   // 字 10,占位 6+4
        let noRoma = L.layOut(words: [], groups: [bare, g1], inset: 0, measureMain: main, measureRoma: roma)
        expectEqual(noRoma.romaPlacements.map(\.text), ["tung3"], "图层排版: 没有读音的组不画读音")
        expectEqual(noRoma.wordStartXs[1], max(10, 6 + 2 * pad), "图层排版: 没有读音的组按空格占位算列宽")

        // 相邻两组读音之间至少隔两份留白,不会首尾相接读成一串。
        let tight = L.layOut(words: [], groups: [g1, SyncedLyricWordGroup(id: 1, words: [w("到")], romanization: "dou2")],
                             inset: 0, measureMain: main, measureRoma: roma)
        let firstEnd = tight.romaPlacements[0].x + roma("tung3")
        expectEqual(tight.romaPlacements[1].x - firstEnd, 2 * pad, "图层排版: 相邻读音之间隔两份留白")

        // 组末尾带空白(词与词之间的空格)时读音后面再让出这段空白,读音比字宽的组不会吃掉词间的空格。
        let spaced = SyncedLyricWordGroup(id: 0, words: [w("면 ")], romanization: "myeon")   // 字 20,读音 30+4,空白 10
        let afterSpace = L.layOut(words: [], groups: [spaced, SyncedLyricWordGroup(id: 1, words: [w("끝")], romanization: "kkeu")],
                                  inset: 0, measureMain: main, measureRoma: roma)
        expectEqual(afterSpace.wordStartXs[1], 30 + 2 * pad + 10, "图层排版: 组末尾的空格让在读音后面,词间的空格不被读音吃掉")
        expectEqual(L.columnWidth(main: 40, roma: 10, trailingSpace: 10), 40, "图层排版: 字比读音 + 空格宽时列宽仍取字宽")
        expectEqual(L.trailingWhitespace(of: [w("가"), w("나 ")]), " ", "图层排版: 组末尾的空白取整组的最后一段")
        expectEqual(L.trailingWhitespace(of: [w("가 "), w("나")]), "", "图层排版: 组中间的空白不算")

        // 描边开着:每侧再让一份描边外扩,描边之外看到的字缝跟不描边时一样宽。
        let stroke: CGFloat = 2.4
        expectEqual(L.romaSidePadding(strokeInset: 0), pad, "图层排版: 不描边时留白就是基础值")
        expectEqual(L.romaSidePadding(strokeInset: stroke), pad + stroke, "图层排版: 描边时每侧多让一份描边外扩")
        let stroked = L.layOut(words: [], groups: [g1, SyncedLyricWordGroup(id: 1, words: [w("到")], romanization: "dou2")],
                               inset: 0, strokeInset: stroke, measureMain: main, measureRoma: roma)
        let strokedGap = stroked.romaPlacements[1].x - (stroked.romaPlacements[0].x + roma("tung3"))
        expectEqual(abs(strokedGap - 2 * stroke - 2 * pad) < 0.001, true, "图层排版: 描边时扣掉两侧描边,看得见的字缝仍是两份基础留白")
        expectEqual(abs(stroked.romaPlacements[0].x - (pad + stroke)) < 0.001, true, "图层排版: 描边时读音从列首 + 加宽后的留白起画")
    }

    // ---- 按组排读音的列宽(契约):各处都按 OverlayRowLayout.columnWidth 算;歌词窗口各列等高 ----
    do {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func read(_ rel: String) -> String {
            (try? String(contentsOf: src.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        for rel in ["lyrimuse/UI/WrappedKaraokeRows.swift", "lyrimuse/UI/LyricsLayerListRow.swift",
                    "LyrimuseCore/Lyrics/LyricsSegmenter.swift"] {
            expectEqual(sourceHas(read(rel), "OverlayRowLayout.columnWidth("), true,
                        "读音列宽(契约): \(rel) 按 OverlayRowLayout.columnWidth 算列宽")
        }
        expectEqual(sourceHas(read("lyrimuse/UI/LyricsLayerListRow.swift"), "units[k].mainHeight = mainTallest"), true,
                    "读音列宽(契约): 歌词窗口各列字那一格等高,读音对成一条线")
    }

    // ---- OverlayRowSpacing:读音 / 译文 / 下一句各自离上一行多远 ----
    do {
        typealias S = OverlayRowSpacing
        expectEqual(S.defaultValue, 4, "行间距: 默认 4pt,跟卡片里各行原来的间距一样")
        expectEqual(S.range.contains(S.defaultValue) && S.romanizationRange.contains(S.defaultValue), true,
                    "行间距: 默认值落在两种范围里")
        expectEqual(S.range.lowerBound < 0 && S.romanizationRange.lowerBound < 0, true,
                    "行间距: 两种范围都能调成负的(比默认更紧)")
        expectEqual(S.romanizationRange.lowerBound > S.range.lowerBound, true,
                    "行间距: 读音下限比译文 / 下一句高(逐词读音再往上会压到主行的描边)")
        expectEqual(S.clamped(-30, to: S.range), S.range.lowerBound, "行间距: 低于下限夹回下限")
        expectEqual(S.clamped(99, to: S.range), S.range.upperBound, "行间距: 高于上限夹回上限")
        expectEqual(S.clamped(.nan, to: S.range), S.defaultValue, "行间距: 读到 nan 按默认值")
        expectEqual(S.clamped(.infinity, to: S.range), S.defaultValue, "行间距: 读到无穷按默认值")
        // 逐词读音按设置值比默认值多出的那一截挪:默认值下不动,跟整行读音挪同样的量。
        expectEqual(S.perWordReadingGap(S.defaultValue), 0, "行间距: 默认值下逐词读音紧贴主行、排版不变")
        expectEqual(S.perWordReadingGap(10), 6, "行间距: 调大 6pt,逐词读音往下挪 6pt")
        expectEqual(S.perWordReadingGap(-20), CGFloat(S.romanizationRange.lowerBound - S.defaultValue),
                    "行间距: 逐词读音的偏移也夹在读音范围里")
        // 三项一组:构造和按项改值都夹回各自的范围。
        let clampedSet = S.Values(romanization: -30, translation: 99, nextLine: 6)
        expectEqual([clampedSet.romanization, clampedSet.translation, clampedSet.nextLine],
                    [S.romanizationRange.lowerBound, S.range.upperBound, 6], "行间距: 一组三项各自夹回自己的范围")
        var edited = S.Values.standard
        edited[.translation] = -100
        expectEqual(edited[.translation], S.range.lowerBound, "行间距: 按项改值也夹回范围")
        expectEqual([edited[.romanization], edited[.nextLine]], [S.defaultValue, S.defaultValue],
                    "行间距: 改一项不动另外两项")
        expectEqual(S.Values.standard.perWordReadingGap, 0, "行间距: 默认一组的逐词读音偏移为 0")
        expectEqual(S.Item.romanization.range, S.romanizationRange, "行间距: 读音那一项用读音的范围")
        expectEqual(S.Item.nextLine.range, S.range, "行间距: 下一句那一项用通用范围")
        // 图层行一行字的高度:位图、换行模式行距、滚动模式行框三处共用。
        typealias L = OverlayRowLayout
        expectEqual(L.blockHeight(main: 43, roma: nil, romaGap: 6), 43, "行间距: 没有逐词读音时行高只有主行,读音间距不起作用")
        expectEqual(L.blockHeight(main: 43, roma: 26), 69, "行间距: 逐词读音默认紧贴主行")
        expectEqual(L.blockHeight(main: 43, roma: 26, romaGap: 6), 75, "行间距: 读音间距加进行高")
        expectEqual(L.blockHeight(main: 43, roma: 26, romaGap: -8), 61, "行间距: 负的读音间距让行高变矮")
    }

    // ---- 图层行的倍率回调(契约):SwiftUI 做几何动画时每帧都会调,只在倍率真变了时重画(04 章决策 53) ----
    do {
        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        let row = (try? String(contentsOf: ui.appendingPathComponent("OverlayScrollingLyricRow.swift"), encoding: .utf8)) ?? ""
        let marker = "override func viewDidChangeBackingProperties() {"
        let callback = sourceBody(marker, in: row)
        expectEqual(callback.isEmpty, false, "倍率回调(契约): 找得到图层行的 viewDidChangeBackingProperties")
        let guardRange = callback.range(of: "guard let spec, bitmapScale != imageScale else { return }")
        let rebuildRange = callback.range(of: "rebuildImages(spec: spec)")
        expectEqual(guardRange != nil && rebuildRange != nil
                        && guardRange!.lowerBound < rebuildRange!.lowerBound, true,
                    "倍率回调(契约): 图层行先比倍率、相等就返回,才重画长图")
        expectEqual(sourceHas(row, "    private func adopt(_ g: OverlayRowGeometry, images: OverlayRowImages) {\n        imageScale = g.scale\n"),
                    true, "倍率回调(契约): 换上长图时记下它按哪个倍率画的")
    }

    // ---- 从右往左的句子(契约):逐词画的三条路都按 LyricTextDirection 镜像 ----
    do {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse")
        func text(_ path: String) -> String {
            (try? String(contentsOf: src.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let row = text("UI/OverlayScrollingLyricRow.swift")
        expectEqual(sourceHas(row, "rightToLeft: LyricTextDirection.isRightToLeft(spec.words.map(\\.text).joined())"), true,
                    "从右往左(契约): 图层行按整行文字判方向")
        expectEqual(sourceHas(row, "mirrorLayer.addSublayer(contentLayer)"), true,
                    "从右往左(契约): 图层行的内容挂在镜像层下")
        expectEqual(sourceHas(row, "ctx.scaleBy(x: -1, y: 1)"), true, "从右往左(契约): 图层行逐词镜像着画")
        let list = text("UI/LyricsLayerListRow.swift")
        expectEqual(sourceHas(list, "let rightToLeft = LyricTextDirection.isRightToLeft(words.map(\\.text).joined())"), true,
                    "从右往左(契约): 歌词窗口列表行按整行文字判方向")
        expectEqual(sourceHas(list, "CGFloat(rightToLeft ? 1 - center : center) * frame.width - gradientWidth / 2"), true,
                    "从右往左(契约): 歌词窗口列表行的填色从词的右端走")
        expectEqual(sourceHas(list, "word = SyncedLyricWord(text: body, startMs: word.startMs, durationMs: word.durationMs)"), true,
                    "从右往左(契约): 歌词窗口列表行的词元素不含尾空格")
        let renderer = text("MenuBar/MenuBarMarqueeRenderer.swift")
        expectEqual(sourceHas(renderer, "guard body.count < text.count, LyricTextDirection.isRightToLeft(text) else { return width }"),
                    true, "从右往左(契约): 量宽把从右往左的尾空格补回来")
        let bar = text("MenuBar/MenuBarScrollingLabel.swift")
        expectEqual(sourceHas(bar, "rightToLeft = LyricTextDirection.isRightToLeft(plan.text)"), true,
                    "从右往左(契约): 菜单栏按整句判方向")
        expectEqual(sourceHas(bar, "mirrorLayer.addSublayer(contentLayer)"), true,
                    "从右往左(契约): 菜单栏的滚动内容挂在镜像层下")
        expectEqual(sourceHas(bar, "case .leading, .automatic: alignedX = rightToLeft ? slack.rounded() : 0"), true,
                    "从右往左(契约): 菜单栏静止对齐翻转后仍在用户选的那一侧")
        expectEqual(sourceHas(bar, "x = rightToLeft ? slack.rounded() : 0"), true,
                    "从右往左(契约): 菜单栏副行装不下时露出句首")
        expectEqual(sourceHas(list, "return CGRect(x: span.minX + span.maxX - f.maxX - trailingSpace(rowY: rowY), y: f.minY,"), true,
                    "从右往左(契约): 歌词窗口列表折行扣掉行尾空格")
        expectEqual(sourceHas(text("UI/WrappedKaraokeRows.swift"), "if geo.rightToLeft { indent -= trailing }"), true,
                    "从右往左(契约): 悬浮歌词换行模式行尾空格从左边扣")
        let stageLayout = (try? String(contentsOf: src.deletingLastPathComponent()
            .appendingPathComponent("LyrimuseCore/LyricsStage/StageLayout.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(stageLayout, "let rightToLeft = StageScript.isRightToLeftParagraph(text)")
                        && sourceHas(stageLayout, "for i in pieces.indices { pieces[i].rightToLeft = rightToLeft }"), true,
                    "从右往左(契约): 歌词窗口(歌词舞台)按整句判方向,逐词排版跟着翻")
    }

    // ---- 字形出框:每一行按实际墨迹补长图,上下加高、左右加宽出血,可视窗跟着让出 ----
    do {
        func over(_ l: CGFloat, _ r: CGFloat, _ b: CGFloat, _ t: CGFloat, inset: CGFloat = 2.4, scale: CGFloat = 2) -> LyricInkExtent.Overflow {
            LyricInkExtent.overflow(inkLeft: l, inkRight: r, inkBottom: b, inkTop: t,
                                    boxWidth: 200, boxHeight: 35, inset: inset, scale: scale)
        }
        expectEqual(over(3, 197, 3, 30), .none, "字形出框: 墨迹在预留圈以内不补")
        let tall = over(3, 197, 1, 34.2)
        expectEqual(tall.top, 2, "字形出框: 顶上超出预留圈 1.6pt,2x 屏对齐到 2pt")
        expectEqual(tall.bottom, 1.5, "字形出框: 底下超出预留圈 1.4pt,2x 屏对齐到 1.5pt")
        expectEqual(tall.side, 0, "字形出框: 只出上下时不加宽")
        expectEqual(over(1.4, 197, 3, 30).side, 1, "字形出框: 首字往左超出 1pt,两侧出血各加 1pt")
        expectEqual(over(3, 199.1, 3, 30).side, 1.5, "字形出框: 末字往右超出 1.5pt,取两边较大的")
        expectEqual(over(1.9, 198.8, 3, 30).side, 1.5, "字形出框: 两边都出时取较大的一边")
        expectEqual(over(0, 200, 0, 36.2, inset: 0, scale: 1), LyricInkExtent.Overflow(top: 2, bottom: 0, side: 0),
                    "字形出框: 没有描边时以长图边沿为界,1x 屏对齐到整点")
        let row = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI/OverlayScrollingLyricRow.swift"), encoding: .utf8)) ?? ""
        expectEqual(sourceHas(row, "let ink = knownInk ?? OverlayRowRaster.inkOverflow(first, spec: spec)")
                        && sourceHas(row, "var g = ink.side > 0 ? layout(spec: spec, scale: scale, extraBleed: ink.side) : first"), true,
                    "字形出框(契约): 排版后量墨迹,左右出框的加宽出血重排")
        expectEqual(sourceHas(row, "let mainY = g.inset + g.inkPadBottom + g.romaHeight + g.romaGap + 1"), true,
                    "字形出框(契约): 出图时字往上挪底下加高的那一截")
        expectEqual(sourceHas(row, "clipLayer.masksToBounds = true") && !sourceHas(row, "layer?.masksToBounds = true"), true,
                    "字形出框(契约): 可视窗交给 clipLayer,视图自己的图层不裁")
        expectEqual(sourceHas(row, "height: bounds.height + inkPadTop + inkPadBottom)"), true,
                    "字形出框(契约): 可视窗上下让出加高的部分")
        expectEqual(sourceHas(row, "if clipLayer.mask !== fadeMask { clipLayer.mask = fadeMask }"), true,
                    "字形出框(契约): 尾部渐隐遮罩挂在可视窗上")
        expectEqual(sourceHas(row, "let sideRoom = layoutW <= viewW ? bleed : 0"), true,
                    "字形出框(契约): 装得下时可视窗左右让出出血,滚动时不让")
    }

    // ---- 图层行不设帧率区间(契约):设了系统按上限跑满,不设反而画得更少(04 章决策 68) ----
    do {
        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        let row = (try? String(contentsOf: ui.appendingPathComponent("OverlayScrollingLyricRow.swift"), encoding: .utf8)) ?? ""
        expectEqual(row.contains("func installFill("), true, "图层行帧率(契约): 找得到图层行的填色动画")
        expectEqual(row.contains(".preferredFrameRateRange ="), false,
                    "图层行帧率(契约): 填色、滚动动画不设 preferredFrameRateRange")
    }

    // ---- 描边粗细:三档,默认档 σ 1.2,两条描边路和按描边预留算的排版读同一档 ----
    do {
        typealias W = OverlayTextStrokeWidth
        expectEqual([W.default == .standard, W.standard.points == 1.2, W.standard.inset == 2.4], [true, true, true],
                    "描边粗细: 默认「标准」= 原来的 σ 1.2、四周预留 2.4,没碰过这项的人描边逐像素不变")
        expectEqual(W.allCases, [.thin, .standard, .thick], "描边粗细: 三档,由细到粗")
        expectEqual(W.allCases.map(\.points), [0.8, 1.2, 1.6], "描边粗细: 偏细 / 标准 / 偏粗 的 σ")
        expectEqual(W.allCases.allSatisfy { $0.inset == $0.points * 2 }, true, "描边粗细: 每档的预留都是 σ 的两倍")
        expectEqual(W.allCases.map { W.inset(enabled: false, width: $0) }, [0, 0, 0], "描边粗细: 描边关着时哪一档都不留预留")
        expectEqual(W.allCases.map { W.inset(enabled: true, width: $0) }, W.allCases.map(\.inset), "描边粗细: 开着时预留随档变")
        expectEqual(W(rawValue: "standard"), .standard, "描边粗细: 存的是英文名")

        // 按描边预留算的排版随档变:读音两侧留白、逐组列宽、下一句断行宽。
        typealias L = OverlayRowLayout
        let pads = W.allCases.map { L.romaSidePadding(strokeInset: $0.inset) }
        expectEqual(pads[0] < pads[1] && pads[1] < pads[2], true, "描边粗细: 读音两侧留白随档变宽")
        expectEqual(pads[1], L.romaSidePadding + 2.4, "描边粗细: 默认档的读音留白跟原来一样")
        func w(_ t: String) -> SyncedLyricWord { SyncedLyricWord(text: t, startMs: 0, durationMs: 100) }
        let groups = [SyncedLyricWordGroup(id: 0, words: [w("痛")], romanization: "tung3"),
                      SyncedLyricWordGroup(id: 1, words: [w("到")], romanization: "dou2")]
        let boxes = W.allCases.map {
            L.layOut(words: [], groups: groups, inset: $0.inset, strokeInset: $0.inset,
                     measureMain: { CGFloat($0.count) * 10 }, measureRoma: { CGFloat($0.count) * 6 }).boxWidth
        }
        expectEqual(boxes[0] < boxes[1] && boxes[1] < boxes[2], true, "描边粗细: 图层行长图宽随档变")
        let breaks = W.allCases.map {
            OverlayCardGeometry.previewBreakWidth(width: 400, ratio: 0.7, inset: $0.inset, unscaledWidth: 500)
        }
        expectEqual(breaks[0] < breaks[1] && breaks[1] < breaks[2], true, "描边粗细: 下一句收窄时描边预留按这一档留、不缩")

        // 图层行输入(`LyricLayerRowSpec`)只差描边粗细:长图要重画、换行出图缓存不能复用、文字占的宽随档变。
        func layerRow(_ stroke: LyricLayerStroke?) -> LyricLayerRowSpec {
            LyricLayerRowSpec(lineKey: "k", words: [w("痛"), w("到")],
                              font: .systemFont(ofSize: 30), romaFont: .systemFont(ofSize: 18),
                              baseColor: .white, fillColor: .white, romaBaseColor: .white, romaFillColor: .white,
                              stroke: stroke, alignment: .center, paused: false)
        }
        let layerRows = W.allCases.map { layerRow(LyricLayerStroke(color: .black, width: $0)) }
        typealias R = LyricLayerRowSpec
        expectEqual([R.sameImages(layerRows[0], layerRows[1]), R.sameImages(layerRows[1], layerRows[2]),
                     R.sameImages(layerRows[1], layerRow(LyricLayerStroke(color: .black, width: .standard)))],
                    [false, false, true], "描边粗细: 只差粗细的两行图层输入,长图判为不同")
        var retimed = layerRows[1]
        retimed.words = retimed.words.map { SyncedLyricWord(text: $0.text, startMs: $0.startMs + 500, durationMs: 300) }
        retimed.paused = true
        retimed.pacedWindow = R.PacedWindow(startMs: 0, dwellMs: 900)
        var restyled = retimed
        restyled.stroke?.width = .thick
        expectEqual([R.sameImageKey(layerRows[0], layerRows[1]), R.sameImageKey(layerRows[1], layerRows[2]),
                     R.sameImageKey(layerRows[1], retimed), R.sameImageKey(layerRows[1], restyled)],
                    [false, false, true, false], "描边粗细: 换行出图缓存按粗细分开认,只差时间戳 / 停走 / 显示窗口的仍复用")
        var paused = layerRows[1]
        paused.paused = true
        paused.pacedWindow = R.PacedWindow(startMs: 0, dwellMs: 900)
        paused.timingEpoch = 7
        paused.rate = 1.5
        paused.still = true
        paused.rainbowPaused = true
        expectEqual(R.sameImages(layerRows[1], paused), true,
                    "图层行: 停 / 走、显示窗口、时间基准、速率、减弱动态、彩虹停不停只影响动画,不重画长图")
        let rectWidths = ([layerRow(nil)] + layerRows).map {
            $0.textRect(width: 500, height: 40, measureMain: { CGFloat($0.count) * 30 }, measureRoma: { CGFloat($0.count) * 18 }).width
        }
        expectEqual(zip(rectWidths.map { $0 - rectWidths[0] }, [0] + W.allCases.map { $0.inset * 2 }).map { abs($0 - $1) < 0.001 },
                    [true, true, true, true], "描边粗细: 图层行文字占的宽 = 不描边的宽 + 两侧各一份这一档的预留")

        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func src(_ rel: String) -> String {
            (try? String(contentsOf: sources.appendingPathComponent(rel), encoding: .utf8)) ?? ""
        }
        let row = src("lyrimuse/UI/OverlayScrollingLyricRow.swift")
        let wrapped = src("lyrimuse/UI/WrappedKaraokeRows.swift")
        let budgets = src("lyrimuse/UI/LineLayoutBudgets.swift")
        expectEqual([row, wrapped, budgets].map { $0.isEmpty }, [false, false, false],
                    "描边粗细接线: 读得到三个源文件")
        expectEqual([sourceHas(row, "let inset = (spec.stroke?.inset ?? 0) + bleed"),
                     sourceHas(row, "strokeInset: spec.stroke?.inset ?? 0,"),
                     sourceHas(wrapped, "let inset = spec.stroke?.inset ?? 0")],
                    [true, true, true], "描边粗细接线: 图层行四周预留和读音留白按同一档")
        expectEqual(sourceHas(budgets, "OverlayTextStrokeWidth.inset(enabled: $0, width: $1)"), true,
                    "描边粗细接线: 长句拆分的行宽扣的描边预留跟着档变")
        expectEqual([sourceHas(row, "typealias Spec = LyricLayerRowSpec"),
                     sourceHas(sourceBody("static func sameImageKey(", in: wrapped), "OverlayScrollingLyricRow.Spec.sameImageKey(a, b)"),
                     sourceHas(sourceBody("static func textRect(spec: OverlayScrollingLyricRow.Spec", in: row), "spec.textRect(")],
                    [true, true, true], "描边粗细接线: 图层行、换行出图缓存、命中矩形用的就是上面验过的 Core 判据")
        let stale = ["LyricsTextStrokeMetrics.inset", "LyricsTextStrokeMetrics.width"]
        expectEqual([row, wrapped, budgets].map { text in stale.contains { text.contains($0) } }, [false, false, false],
                    "描边粗细接线: 不再有写死粗细的常量可读")

        let settings = src("lyrimuse/Settings/AppSettings.swift")
        expectEqual(sourceHas(settings, "textStrokeWidth = defaults.string(forKey: Keys.textStrokeWidth).flatMap(OverlayTextStrokeWidth.init(rawValue:)) ?? .default"),
                    true, "描边粗细接线: 没存过按默认档,启动不写回")
        let rows = src("lyrimuse/UI/OverlayStyleSettingsRows.swift")
        let strokeOn = sourceBody("if settings.textStrokeEnabled {", in: sourceBody("struct OverlayColorSettingsRows: View", in: rows))
        let colorAt = strokeOn.range(of: "L10n.t(\"描边颜色\")")?.lowerBound
        let widthAt = strokeOn.range(of: "L10n.t(\"描边粗细\")")?.lowerBound
        expectEqual([colorAt != nil, widthAt != nil, colorAt.flatMap { c in widthAt.map { c < $0 } } ?? false,
                     sourceHas(strokeOn, "SettingsGlassTabPicker(\n selection: $settings.textStrokeWidth,")],
                    [true, true, true, true], "描边粗细接线: 玻璃分段在「颜色」组、开着描边时紧跟在描边颜色后面")
        expectEqual(sourceHas(rows, "settings.textStrokeWidth = .default"), true, "描边粗细接线: 「恢复默认」带上它")
        let page = src("lyrimuse/WebLyrics/WebLyricsPages.swift")
        expectEqual([sourceHas(page, "const sigma = (style.strokeWidth || \\(OverlayTextStrokeWidth.default.points)) * u;"),
                     sourceHas(src("lyrimuse/WebLyrics/WebLyricsObsFeed.swift"), "strokeWidth: s.textStrokeWidth")],
                    [true, true], "描边粗细接线: OBS 页的描边跟悬浮歌词同一档")
    }

    // ---- 副行字号比例:读音 / 译文 / 下一句各占主句多少 ----
    do {
        typealias S = OverlayRowFontScale
        expectEqual(S.Values.standard, S.Values(romanization: 0.65, translation: 0.7, nextLine: 0.7),
                    "副行字号: 默认比例 = 原来写死的 0.65 / 0.7 / 0.7")
        let wild = S.Values(romanization: 0.1, translation: 3, nextLine: .nan)
        expectEqual([wild.romanization, wild.translation, wild.nextLine], [S.range.lowerBound, 1, 0.7],
                    "副行字号: 夹回 0.4~1,不是有限数按那一项的默认值")
        expectEqual(S.range.upperBound, 1, "副行字号: 上限 1,副行不比主句大")
        expectEqual(S.Item.allCases.map { S.Values.standard[$0] }, [0.65, 0.7, 0.7], "副行字号: 按项取值")
        expectEqual([S.percentText(0.65), S.percentText(0.7), S.percentText(1)], ["65%", "70%", "100%"],
                    "副行字号: 读数是占主句的百分比")

        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let settings = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/Settings/AppSettings.swift"),
                                    encoding: .utf8)) ?? ""
        let fonts = sourceBody("private func recomputeFonts()", in: settings)
        expectEqual(fonts.contains("0.65") || fonts.contains("0.7"), false,
                    "副行字号接线: 四行字体不再写死比例")
        expectEqual(["size * scale.romanization", "size * scale.translation", "size * scale.nextLine"]
                        .allSatisfy { fonts.components(separatedBy: $0 + ",").count - 1 == 2 }, true,
                    "副行字号接线: SwiftUI 字体和 AppKit 孪生各用一次同一个比例")
        expectEqual(["overlayRomanizationScale", "overlayTranslationScale", "overlayNextLineScale"].allSatisfy {
            sourceHas(settings, "defaults.set(\($0), forKey: Keys.\($0))\n            recomputeFonts()")
        }, true, "副行字号接线: 三项改了都重算字体")
        let rows = (try? String(contentsOf: sources.appendingPathComponent("lyrimuse/UI/OverlayStyleSettingsRows.swift"),
                                encoding: .utf8)) ?? ""
        expectEqual(sourceHas(rows, "settings.overlayRomanizationScale = OverlayRowFontScale.Item.romanization.defaultValue")
                        && sourceHas(rows, "settings.overlayTranslationScale = OverlayRowFontScale.Item.translation.defaultValue")
                        && sourceHas(rows, "settings.overlayNextLineScale = OverlayRowFontScale.Item.nextLine.defaultValue"), true,
                    "副行字号接线: 「恢复默认文字与配色」带上三项比例")
        expectEqual(sourceHas(rows, ".disabled(!settings.overlayShowRomanization)")
                        && sourceHas(rows, "OverlayRowFontScaleCell(item: .nextLine"), true,
                    "副行字号接线: 三格在「字体」组里,那一行关着时置灰")
        expectEqual(fonts.components(separatedBy: "size * scale.nextLine * scale.romanization").count - 1, 2,
                    "副行字号接线: 下一句逐词读音按读音比例再乘下一句比例,SwiftUI 字体和 AppKit 孪生各一次")
        typealias G = OverlayCardGeometry
        expectEqual(G.previewBreakWidth(width: 404.8, ratio: 0.7, inset: 2.4, unscaledWidth: 380), 404.8,
                    "下一句断行: 主字号一行放得下就不收窄")
        expectEqual(abs(G.previewBreakWidth(width: 404.8, ratio: 0.5, inset: 2.4, unscaledWidth: 600) - (400 * 0.5 + 4.8)) < 0.001, true,
                    "下一句断行: 放不下时文字那一截按比例收窄,描边预留不缩")
        expectEqual(G.previewBreakWidth(width: 300, ratio: 1, inset: 2.4, unscaledWidth: 900), 300,
                    "下一句断行: 比例是 1(同字号)不收窄")
        expectEqual(G.previewBreakWidth(width: 300, ratio: 0.5, inset: 0, unscaledWidth: nil), 150,
                    "下一句断行: 不知道主字号多宽时照比例收窄")
    }

    // ---- WrapLayoutMath ----
    //
    // 逐字歌词那个自动换行容器的几何(放在 Core 里才测得到，见「分层边界」)。
    do {
        func sz(_ w: CGFloat, _ h: CGFloat = 10) -> CGSize { CGSize(width: w, height: h) }
        func rowIndices(_ rows: [WrapLayoutMath.Row]) -> [[Int]] { rows.map { $0.indices } }

        // 装得下就一行。
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(10), sz(10), sz(10)], maxWidth: 100, horizontalSpacing: 0)),
                    [[0, 1, 2]], "WrapLayout: 装得下就一行")

        // 装不下就换行。
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(60), sz(60), sz(60)], maxWidth: 100, horizontalSpacing: 0)),
                    [[0], [1], [2]], "WrapLayout: 装不下逐个换行")

        // 间距要算进"还装不装得下"里：3 个 30 宽 + 2 个 10 间距 = 110 > 100。
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(30), sz(30), sz(30)], maxWidth: 100, horizontalSpacing: 10)),
                    [[0, 1], [2]], "WrapLayout: 间距要计入换行判断")

        // 宽度按整句量、正好卡满:13 个等宽字按词块累加比逐字累加大最后几位(《米店》上下交替实测,30pt 半粗),也要放成一行。
        do {
            let glyph: CGFloat = 28.50563909774436055
            let exact = (0..<13).reduce(CGFloat(0)) { acc, _ in acc + glyph }
            let clusters = [true, true, false, true, false, true, false, true, false, true, false, true, false]
            expectEqual([rowIndices(WrapLayoutMath.rows(sizes: Array(repeating: sz(glyph), count: 13), maxWidth: exact,
                                                        horizontalSpacing: 0, breakBefore: clusters)).count,
                         rowIndices(WrapLayoutMath.rows(sizes: Array(repeating: sz(glyph), count: 13), maxWidth: exact,
                                                        horizontalSpacing: 0)).count,
                         rowIndices(WrapLayoutMath.rows(sizes: Array(repeating: sz(glyph), count: 13), maxWidth: exact - 1,
                                                        horizontalSpacing: 0, breakBefore: clusters)).count],
                        [1, 1, 2], "WrapLayout: 宽度正好卡满时浮点误差不折行;真差 1pt 照样折")
        }

        // 单个元素本身就超宽时，必须独占一行且**保留**——这正是"长歌词行整行变成一串
        // 省略号"那个 bug 的修法。谁要是在这里加个"太宽就跳过"，这条会立刻红。
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(500)], maxWidth: 100, horizontalSpacing: 0)),
                    [[0]], "WrapLayout: 单个超宽元素独占一行,不能被丢掉")
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(10), sz(500), sz(10)], maxWidth: 100, horizontalSpacing: 0)),
                    [[0], [1], [2]], "WrapLayout: 超宽元素夹在中间也不丢")

        // 断点按另一组宽度定(下一句预览按开唱后主字号的宽度断),行宽行高按画出来的尺寸报。
        let small = [sz(30, 7), sz(30, 7), sz(30, 7)]
        let split = WrapLayoutMath.rows(sizes: small, breakWidths: [45, 45, 45], maxWidth: 100, horizontalSpacing: 0)
        expectEqual(rowIndices(split), [[0, 1], [2]], "按主字号断: 小字号一行放得下,按主字号的宽度断成两行")
        expectEqual(split.map(\.width), [60, 30], "按主字号断: 行宽按画出来的尺寸")
        expectEqual(split.map(\.height), [7, 7], "按主字号断: 行高按画出来的尺寸")
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: small, breakWidths: [45, 45, 45], maxWidth: 100,
                                                   horizontalSpacing: 0, breakBefore: [true, false, true])),
                    [[0, 1], [2]], "按主字号断: 守同一份断行禁则")
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: small, breakWidths: [45, 45, 45, 45, 45], maxWidth: 100,
                                                   horizontalSpacing: 0)),
                    [[0, 1, 2]], "按主字号断: 个数对不上按自己的尺寸断")

        // 行内对齐扣掉行尾那一项的末尾空白:靠右的行贴右边,居中的行不左偏。
        let words = [sz(40), sz(40)]
        let wordRows = WrapLayoutMath.rows(sizes: words, maxWidth: 100, horizontalSpacing: 0)
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 10)
        expectEqual(WrapLayoutMath.placements(rows: wordRows, sizes: words, bounds: bounds, horizontalSpacing: 0,
                                              verticalSpacing: 0, rowAlignment: .trailing,
                                              trailingSpaces: [4, 4]).map(\.origin.x), [24, 64],
                    "行尾空白: 靠右的行扣掉最后一项的末尾空白再贴右")
        expectEqual(WrapLayoutMath.placements(rows: wordRows, sizes: words, bounds: bounds, horizontalSpacing: 0,
                                              verticalSpacing: 0, rowAlignment: .center,
                                              trailingSpaces: [4, 4]).map(\.origin.x), [12, 52],
                    "行尾空白: 居中的行按去掉末尾空白的宽居中")
        expectEqual(WrapLayoutMath.placements(rows: wordRows, sizes: words, bounds: bounds, horizontalSpacing: 0,
                                              verticalSpacing: 0, rowAlignment: .trailing,
                                              trailingSpaces: [4]).map(\.origin.x), [20, 60],
                    "行尾空白: 个数对不上不扣")

        // 画的时候按多宽折行:跟定高度时的提议宽度只差像素对齐那一点,就按提议宽度折。
        expectEqual(WrapLayoutMath.drawWidth(sized: 261.1, bounds: 260.5), 261.1, "折行宽: 只差像素对齐那一点时按定高度那次的宽度")
        expectEqual(WrapLayoutMath.drawWidth(sized: 261.1, bounds: 300), 300, "折行宽: 真换了宽度就按实际宽度")
        expectEqual(WrapLayoutMath.drawWidth(sized: nil, bounds: 260.5), 260.5, "折行宽: 没量过就按实际宽度")
        // 8 个 32pt 的字、两侧各 2.4pt 描边预留:按提议宽度折是一行,按 1 倍屏对齐到 260pt 的宽度折是两行(差 0.8pt,
        // 超过折行容差;高度只留了一行,多出来那行就压到下面);按 drawWidth 折跟定高度时一样是一行。
        let eight = Array(repeating: sz(32), count: 8)
        expectEqual(WrapLayoutMath.rows(sizes: eight, maxWidth: 261.1 - 4.8, horizontalSpacing: 0).count, 1,
                    "折行宽: 定高度时按提议宽度折成一行")
        expectEqual(WrapLayoutMath.rows(sizes: eight, maxWidth: 260 - 4.8, horizontalSpacing: 0).count, 2,
                    "折行宽: 按对齐后的宽度会多折一行")
        expectEqual(WrapLayoutMath.rows(sizes: eight, maxWidth: WrapLayoutMath.drawWidth(sized: 261.1, bounds: 260.5) - 4.8,
                                        horizontalSpacing: 0).count, 1,
                    "折行宽: 按 drawWidth 折,画出来的行数跟定高度时一样")

        // 空输入不该炸，也不该造出一个空行。
        expectEqual(WrapLayoutMath.rows(sizes: [], maxWidth: 100, horizontalSpacing: 0).count, 0,
                    "WrapLayout: 空输入没有行")

        // 逐字歌词的英文按音节切:只在词边界断,一个词不拆到两行。
        let syllables = ["beau", "ti", "ful ", "girl"]
        let breaks = WrapLayoutMath.breakOpportunities(texts: syllables)
        expectEqual(breaks, [true, false, false, true], "WrapLayout: 音节之间不能断,空白后能断")
        // 「a beautiful」:逐项贪心会排成 [a beau ti][ful],按词排是 [a][beautiful]。
        let wordLead = WrapLayoutMath.breakOpportunities(texts: ["a ", "beau", "ti", "ful"])
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(20), sz(30), sz(20), sz(30)], maxWidth: 90,
                                                   horizontalSpacing: 0, breakBefore: wordLead)),
                    [[0], [1, 2, 3]], "WrapLayout: 装不下整词时整词换行")
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(30), sz(20), sz(30), sz(30)], maxWidth: 90,
                                                   horizontalSpacing: 0, breakBefore: breaks)),
                    [[0, 1, 2], [3]], "WrapLayout: 按词折行,不在音节中间断")
        expectEqual(rowIndices(WrapLayoutMath.rows(sizes: [sz(10), sz(30), sz(20), sz(30)], maxWidth: 50,
                                                   horizontalSpacing: 0,
                                                   breakBefore: [true, true, false, false])),
                    [[0], [1, 2], [3]], "WrapLayout: 一个词独占一行都放不下时退回逐项断")
        // 中文逐字、中英混排:汉字两侧都能断。
        expectEqual(WrapLayoutMath.breakOpportunities(texts: ["你", "好", "a", "b", "-", "c"]),
                    [true, false, true, false, false, true], "WrapLayout: 汉字跟拉丁字母之间能断、一个词(「你好」)中间不断,连字符后能断")

        // 长音强调:一个词的几个 token 都绕整词中心放大,放大后首尾仍然相接(不互相压住)。
        do {
            let widths = [10.0, 30.0]
            let xs = LyricsWordEmphasis.scaleAnchorXs(widths: widths)
            expectEqual(xs, [2.0, 1.0 / 3.0], "emphasis: 锚点都落在整词中心")
            let scale = 1.07
            func scaled(_ start: Double, _ w: Double, _ ax: Double) -> (Double, Double) {
                let pivot = start + ax * w
                return (pivot + (start - pivot) * scale, pivot + (start + w - pivot) * scale)
            }
            let first = scaled(0, widths[0], xs[0])
            let second = scaled(widths[0], widths[1], xs[1])
            expectEqual(abs(first.1 - second.0) < 1e-9, true, "emphasis: 放大后相邻 token 首尾相接")
            expectEqual(LyricsWordEmphasis.scaleAnchorXs(widths: [0, 20]), [0.5, 0.5],
                        "emphasis: 零宽 token 取 0.5")
        }
        // 没有宽度约束时的兜底尺寸:全部铺成一行,宽 = 各宽之和 + (n-1) 个间距,高 = 最高那个。
        expectEqual(WrapLayoutMath.unconstrainedSize(sizes: [sz(30, 10), sz(40, 24), sz(20, 12)], horizontalSpacing: 5),
                    CGSize(width: 100, height: 24), "WrapLayout: 无约束尺寸 = 宽之和 + 间距,高取最大")
        expectEqual(WrapLayoutMath.unconstrainedSize(sizes: [sz(30, 10)], horizontalSpacing: 5),
                    CGSize(width: 30, height: 10), "WrapLayout: 单个元素不加间距")
        expectEqual(WrapLayoutMath.unconstrainedSize(sizes: [], horizontalSpacing: 5), .zero,
                    "WrapLayout: 空输入尺寸为 0,不出负数间距")

        // 行高取本行最高的那个；总高度 = 各行行高 + 行距。
        let twoRows = WrapLayoutMath.totalSize(
            sizes: [sz(60, 20), sz(60, 30)], maxWidth: 100, horizontalSpacing: 0, verticalSpacing: 5)
        expectEqual(twoRows, CGSize(width: 100, height: 55), "WrapLayout: 两行高度 = 20+30+5 行距")

        // 三种对齐：同一行内容宽 60、容器宽 100，剩 40 的空隙。
        func firstX(_ alignment: WrapLayoutMath.RowAlignment) -> CGFloat {
            WrapLayoutMath.placements(
                sizes: [sz(60)], bounds: CGRect(x: 0, y: 0, width: 100, height: 50),
                horizontalSpacing: 0, verticalSpacing: 0, rowAlignment: alignment
            ).first?.origin.x ?? -1
        }
        expectEqual(firstX(.leading), 0, "WrapLayout: leading 贴左")
        expectEqual(firstX(.center), 20, "WrapLayout: center 居中")
        expectEqual(firstX(.trailing), 40, "WrapLayout: trailing 贴右")

        // bounds 不是从原点开始时，位置要跟着平移（悬浮窗里就不是原点）。
        let offsetPlacement = WrapLayoutMath.placements(
            sizes: [sz(60)], bounds: CGRect(x: 7, y: 3, width: 100, height: 50),
            horizontalSpacing: 0, verticalSpacing: 0, rowAlignment: .leading).first
        expectEqual(offsetPlacement?.origin.x, 7, "WrapLayout: 位置跟随 bounds.minX")

        // 行内竖直居中：本行高 30，这个元素高 10，应该往下让 10。
        let vcenter = WrapLayoutMath.placements(
            sizes: [sz(10, 10), sz(10, 30)], bounds: CGRect(x: 0, y: 0, width: 100, height: 50),
            horizontalSpacing: 0, verticalSpacing: 0, rowAlignment: .leading)
        expectEqual(vcenter.first?.origin.y, 10, "WrapLayout: 矮的元素在行内竖直居中")

        // 全局不变式：顺序保持、每个元素都被放置、不会超出 bounds 左边界、y 不倒退。
        var orderOK = true, allPlaced = true, noLeftOverflow = true, noOverlap = true
        for count in 1...12 {
            var sizes: [CGSize] = []
            for i in 0..<count {
                let w: CGFloat = CGFloat(20 + (i * 13) % 70)
                let h: CGFloat = CGFloat(10 + (i * 7) % 20)
                sizes.append(sz(w, h))
            }
            for alignment in [WrapLayoutMath.RowAlignment.leading, .center, .trailing] {
                let bounds = CGRect(x: 5, y: 5, width: 120, height: 500)
                let ps = WrapLayoutMath.placements(
                    sizes: sizes, bounds: bounds, horizontalSpacing: 3, verticalSpacing: 2,
                    rowAlignment: alignment)
                if ps.count != sizes.count { allPlaced = false }
                let indices: [Int] = ps.map { $0.index }
                if indices != Array(0..<sizes.count) { orderOK = false }
                for p in ps where p.origin.x < bounds.minX - 1e-9 { noLeftOverflow = false }
                // 不许有任何两个元素叠在一起。比"y 单调"强,也比它正确 —— 行内是**竖直
                // 居中**的,同一行里矮的元素 y 本来就比高的大,逐个比 y 会误判成倒退。
                for a in 0..<ps.count {
                    for b in (a + 1)..<ps.count {
                        let ra = CGRect(origin: ps[a].origin, size: ps[a].size)
                        let rb = CGRect(origin: ps[b].origin, size: ps[b].size)
                        if ra.insetBy(dx: 1e-6, dy: 1e-6).intersects(rb.insetBy(dx: 1e-6, dy: 1e-6)) {
                            noOverlap = false
                        }
                    }
                }
            }
        }
        expectEqual(allPlaced, true, "WrapLayout: 每个元素都要被放置,一个都不能少")
        expectEqual(orderOK, true, "WrapLayout: 顺序必须保持")
        expectEqual(noLeftOverflow, true, "WrapLayout: 不会跑到 bounds 左边界外")
        expectEqual(noOverlap, true, "WrapLayout: 任意两个元素都不重叠")

        // ---- contentBounds:文字真正占据的矩形(给「指针划过歌词才让开」当命中判据) ----
        //
        // 跟 totalSize 是两回事:那个恒返回 maxWidth(撑满是刻意的,对唱左右对齐要靠它),
        // 这个返回内容自己的包围盒。 hover 判据不能用整个窗口矩形:指针在歌词**附近**的
        // 空白处也会触发淡出。
        do {
            let bounds = CGRect(x: 0, y: 0, width: 200, height: 40)
            // 单行、宽 60:三种对齐分别贴左 / 居中 / 贴右
            let one = WrapLayoutMath.rows(sizes: [sz(60, 20)], maxWidth: 200, horizontalSpacing: 0)
            expectEqual(
                WrapLayoutMath.contentBounds(rows: one, bounds: bounds, verticalSpacing: 2, rowAlignment: .leading),
                CGRect(x: 0, y: 0, width: 60, height: 20), "内容矩形: 靠左时贴左缘")
            expectEqual(
                WrapLayoutMath.contentBounds(rows: one, bounds: bounds, verticalSpacing: 2, rowAlignment: .center),
                CGRect(x: 70, y: 0, width: 60, height: 20), "内容矩形: 居中时两边等分")
            expectEqual(
                WrapLayoutMath.contentBounds(rows: one, bounds: bounds, verticalSpacing: 2, rowAlignment: .trailing),
                CGRect(x: 140, y: 0, width: 60, height: 20), "内容矩形: 靠右时贴右缘")
            // 多行:宽度取最宽那行,高度含行距
            let two = WrapLayoutMath.rows(sizes: [sz(120, 20), sz(120, 20)], maxWidth: 150, horizontalSpacing: 0)
            expectEqual(two.count, 2, "内容矩形: 前置条件——两个 120 宽在 150 里装不下,折成两行")
            expectEqual(
                WrapLayoutMath.contentBounds(rows: two, bounds: CGRect(x: 0, y: 0, width: 150, height: 50),
                                             verticalSpacing: 2, rowAlignment: .leading),
                CGRect(x: 0, y: 0, width: 120, height: 42), "内容矩形: 多行取最宽行 + 行距计入高度")
            // bounds 原点非零时跟着平移
            expectEqual(
                WrapLayoutMath.contentBounds(rows: one, bounds: CGRect(x: 30, y: 7, width: 200, height: 40),
                                             verticalSpacing: 2, rowAlignment: .leading),
                CGRect(x: 30, y: 7, width: 60, height: 20), "内容矩形: 跟随 bounds 原点平移")
            // 退化输入不产生垃圾矩形
            expectEqual(
                WrapLayoutMath.contentBounds(rows: [], bounds: bounds, verticalSpacing: 2, rowAlignment: .center),
                .zero, "内容矩形: 没有行时返回 zero")
            // 内容比容器宽时钳到容器宽(不往外溢出,否则热区会盖到窗口之外)
            let wide = WrapLayoutMath.rows(sizes: [sz(300, 20)], maxWidth: 200, horizontalSpacing: 0)
            expectEqual(
                WrapLayoutMath.contentBounds(rows: wide, bounds: bounds, verticalSpacing: 2, rowAlignment: .leading).width,
                200, "内容矩形: 单个超宽子视图不让矩形溢出容器")
        }

    }

    // ---- OverlayPlacement ----
    //
    // 拔掉外接屏之后悬浮窗还找得回来吗。这台开发机只有一块内置屏，"两块屏拔掉一块"没法真机
    // 复现，这些断言是唯一覆盖它的手段。
    do {
        let mainScreen = CGRect(x: 0, y: 0, width: 1470, height: 900)
        let secondScreen = CGRect(x: 1470, y: 0, width: 1920, height: 1080)
        let overlaySize = CGSize(width: 900, height: 166)

        // 窗口好端端待在主屏上：不该动它。
        let onMain = CGRect(origin: CGPoint(x: 285, y: 700), size: overlaySize)
        expectEqual(OverlayPlacement.repositionIfOffscreen(frame: onMain, screens: [mainScreen]) == nil, true,
                    "OverlayPlacement: 窗口在屏内不动它")

        // 窗口在副屏上，两块屏都在：同样不该动。
        let onSecond = CGRect(origin: CGPoint(x: 1600, y: 100), size: overlaySize)
        expectEqual(
            OverlayPlacement.repositionIfOffscreen(frame: onSecond, screens: [mainScreen, secondScreen]) == nil, true,
            "OverlayPlacement: 窗口在副屏上、副屏还在,不动它")

        // 同一个窗口，副屏被拔掉 —— 这就是这次要修的场景。
        let rescued = OverlayPlacement.repositionIfOffscreen(frame: onSecond, screens: [mainScreen])
        expectEqual(rescued?.x, 570, "OverlayPlacement: 拔掉副屏后夹回主屏右边界内 (1470-900)")
        expectEqual(rescued?.y, 100, "OverlayPlacement: y 本来就在范围内,保持不变")

        // 保守判据：用户主动把窗口拖到边缘、只露一部分，是正常用法，不许"纠正"。
        // 露出 200pt 宽，远超 60pt 阈值。
        let mostlyOff = CGRect(origin: CGPoint(x: 1270, y: 700), size: overlaySize)
        expectEqual(OverlayPlacement.repositionIfOffscreen(frame: mostlyOff, screens: [mainScreen]) == nil, true,
                    "OverlayPlacement: 只露一部分但够得着,不动它")

        // 只剩 30pt 露在屏内，低于 60pt 阈值 → 救回来。
        let slivered = CGRect(origin: CGPoint(x: 1440, y: 700), size: overlaySize)
        expectEqual(OverlayPlacement.repositionIfOffscreen(frame: slivered, screens: [mainScreen]) != nil, true,
                    "OverlayPlacement: 只剩一丝可见时救回来")

        // 窗口比屏幕还宽：夹取不能把它推到右边界外面去（先 max 再 min 的顺序问题）。
        let tooWide = CGRect(x: 3000, y: 100, width: 2000, height: 166)
        let clampedWide = OverlayPlacement.clamped(frame: tooWide, into: mainScreen)
        expectEqual(clampedWide.x, 0, "OverlayPlacement: 比屏还宽时贴左边,不能被推出右边界")

        // 屏幕原点不是 (0,0) 时也要跟着走（多屏排列里副屏常有负坐标）。
        let leftScreen = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let strayFrame = CGRect(x: -5000, y: 0, width: 900, height: 166)
        expectEqual(OverlayPlacement.clamped(frame: strayFrame, into: leftScreen).x, -1920,
                    "OverlayPlacement: 夹取跟随屏幕自己的原点,不假设从 0 开始")

        // 窗口比阈值还小时，阈值要退让到窗口尺寸，否则它永远判不出"可见"。
        let tiny = CGRect(x: 10, y: 10, width: 20, height: 10)
        expectEqual(OverlayPlacement.isSufficientlyVisible(frame: tiny, screens: [mainScreen]), true,
                    "OverlayPlacement: 比阈值还小的窗口只要整个在屏内就算可见")
        // 露出多少才算够:宽 ≥ 60 且高 ≥ 30,两样缺一不可;跨两块屏时看任意一块。
        let main1920 = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let peek = { (x: CGFloat, y: CGFloat) in CGRect(x: x, y: y, width: 446, height: 154) }
        expectEqual(OverlayPlacement.isSufficientlyVisible(frame: peek(1920 - 60, 500), screens: [main1920]), true,
                    "OverlayPlacement: 右边只露 60pt 仍算够得着")
        expectEqual(OverlayPlacement.isSufficientlyVisible(frame: peek(1920 - 59, 500), screens: [main1920]), false,
                    "OverlayPlacement: 右边只露 59pt 不够")
        expectEqual(OverlayPlacement.isSufficientlyVisible(frame: peek(500, 1080 - 29), screens: [main1920]), false,
                    "OverlayPlacement: 宽度够但只露 29pt 高也不够")
        expectEqual(OverlayPlacement.isSufficientlyVisible(frame: peek(5000, 5000), screens: [main1920]), false,
                    "OverlayPlacement: 完全不沾屏不可见")
        expectEqual(OverlayPlacement.isSufficientlyVisible(frame: peek(-300, 500),
                                                           screens: [main1920, CGRect(x: -1920, y: 0, width: 1920, height: 1080)]),
                    true, "OverlayPlacement: 落在副屏上也算可见")
        expectEqual(OverlayPlacement.isSufficientlyVisible(frame: peek(100, 100), screens: []), false,
                    "OverlayPlacement: 没有屏幕时不算可见")

        // 一块屏都没有（理论上不会发生）时别崩、别乱动。
        expectEqual(OverlayPlacement.repositionIfOffscreen(frame: onMain, screens: []) == nil, true,
                    "OverlayPlacement: 没有任何屏幕时不动")

        // 夹取结果跟原位置相同时不返回移动 —— 免得白白触发一次位置持久化。
        let exactlyAtEdge = CGRect(origin: CGPoint(x: 570, y: 100), size: overlaySize)
        expectEqual(OverlayPlacement.repositionIfOffscreen(frame: exactlyAtEdge, screens: [mainScreen]) == nil, true,
                    "OverlayPlacement: 已经在合法位置时不发多余的移动")
    }

    // ---- OverlayPlacement:启动还原不许跨屏搬家 ----
    //
    // 用户主诉"悬浮歌词经常在我主屏幕和副屏幕之间切换位置"的那条根因。几何全部取自这台机器的
    // 真实读数,不是编的:
    //   内置屏 visibleFrame = (0, 70, 1470, 853)      —— NSScreen.main
    //   外接屏 visibleFrame = (-526, 956, 2560, 1440)
    //   盘上锚点 np:overlayPositionTop = "849.0,1202.0"(x, 顶边),窗口宽 900、初始高 120
    // 旧代码在 restoredOrigin 里把这个锚点无条件夹进 NSScreen.main.visibleFrame,于是每次启动
    // 都把好端端待在外接屏上的窗口拽回内置屏 (570, 803);用户拖回去,下次启动再拽一次。
    do {
        let builtIn = CGRect(x: 0, y: 70, width: 1470, height: 853)
        let external = CGRect(x: -526, y: 956, width: 2560, height: 1440)
        let size = CGSize(width: 900, height: 120)
        // 锚点存的是顶边,还原成 AppKit 的左下角 origin:1202 − 120 = 1082。
        let saved = CGRect(origin: CGPoint(x: 849, y: 1082), size: size)

        // 两块屏都在 → 原样保留,一个点都不许动(这是这次修的主判据)。
        let kept = OverlayPlacement.restored(frame: saved, screens: [builtIn, external])
        expectEqual(kept.origin.x, 849, "OverlayPlacement: 副屏上的锚点原样保留 x")
        expectEqual(kept.origin.y, 1082, "OverlayPlacement: 副屏上的锚点原样保留 y")
        expectEqual(kept.wasRescued, false, "OverlayPlacement: 看得见就不算救援")

        // 外接屏不在了(拔掉/休眠)→ 才允许借主屏摆,并且标记成"借来的"(调用方据此不写盘)。
        let rescued = OverlayPlacement.restored(frame: saved, screens: [builtIn])
        expectEqual(rescued.origin.x, 570, "OverlayPlacement: 一块屏都看不见时夹回主屏 (1470-900)")
        expectEqual(rescued.origin.y, 803, "OverlayPlacement: 一块屏都看不见时夹回主屏 (923-120)")
        expectEqual(rescued.wasRescued, true, "OverlayPlacement: 借屏落位必须标记出来")

        // 一块屏都枚举不到(理论上不会发生)→ 原样返回,别摆到凭空算出来的坐标上。
        let noScreens = OverlayPlacement.restored(frame: saved, screens: [])
        expectEqual(noScreens.origin.y, 1082, "OverlayPlacement: 没有屏幕时不动锚点")
        expectEqual(noScreens.wasRescued, false, "OverlayPlacement: 没有屏幕时不算救援")

        // hostVisibleFrame:窗口自身的钳制要按**它落在的那块屏**算,不是按 NSScreen.main。
        let host = OverlayPlacement.hostVisibleFrame(of: saved, screens: [builtIn, external])
        expectEqual(host?.minY, 956, "OverlayPlacement: 副屏上的窗口拿到副屏的可见区域")
        // 跨在两块屏之间时取相交面积大的那块:内置屏 200×23=4600,外接屏 200×144=28800。
        let straddling = CGRect(x: 0, y: 900, width: 200, height: 200)
        expectEqual(OverlayPlacement.hostVisibleFrame(of: straddling, screens: [builtIn, external])?.minY, 956,
                    "OverlayPlacement: 跨屏时取相交面积更大的那块")
        // 一块都不沾 → nil,调用方据此"那就不夹了",而不是硬按主屏算把窗口往主屏方向推。
        let nowhere = CGRect(x: 9000, y: 9000, width: 100, height: 100)
        expectEqual(OverlayPlacement.hostVisibleFrame(of: nowhere, screens: [builtIn, external]) == nil, true,
                    "OverlayPlacement: 不沾任何屏时没有可信边界")
    }

    // ---- 圆钮块的短按 / 长按 / 右键判定 ----
    //
    // 菜单栏面板里那三个「歌词展示形态」的格子:短按 = 开关,长按或右键 = 展开它自己的快捷
    // 设置。真正容易写错的只有一点 —— **长按已经触发过之后,松手不能再当短按用一次**
    // (SwiftUI Button 的 action 认的就是松手,这也是那些格子不再用 Button 的原因)。

    do {
        func run(_ events: [TilePressState.Event]) -> [TilePressState.Action] {
            var state = TilePressState()
            return events.map { state.handle($0) }
        }

        expectEqual(run([.down, .up]), [.none, .primary], "钮块: 按下松开 = 主动作")
        expectEqual(run([.down, .holdElapsed]), [.none, .secondary], "钮块: 按住到点 = 快捷设置")
        expectEqual(run([.down, .holdElapsed, .up]), [.none, .secondary, .none],
                    "钮块: 长按之后松手不再补一次主动作")
        expectEqual(run([.secondaryClick]), [.secondary], "钮块: 右键直接进快捷设置")
        expectEqual(run([.down, .secondaryClick, .up]), [.none, .secondary, .none],
                    "钮块: 左键按着时右键 = 只出快捷设置")
        expectEqual(run([.down, .dragOutside, .up]), [.none, .none, .none],
                    "钮块: 拖出格子再松手什么都不做")
        expectEqual(run([.down, .dragOutside, .holdElapsed]), [.none, .none, .none],
                    "钮块: 拖出去之后晚到的长按计时器不算")
        expectEqual(run([.down, .dragOutside, .dragInside, .up]), [.none, .none, .none, .primary],
                    "钮块: 拖出去又拖回来,松手仍算主动作(跟原生按钮一致)")
        expectEqual(run([.down, .up, .up]), [.none, .primary, .none],
                    "钮块: 同一轮不会放出两次主动作")
        expectEqual(run([.down, .up, .down, .up]), [.none, .primary, .none, .primary],
                    "钮块: 下一轮按下重新计数")

        // 按压态视觉:按下亮、拖出去灭、拖回来又亮、长按到点即灭(此时快捷设置已经顶上来了)。
        var visual = TilePressState()
        _ = visual.handle(.down)
        expectEqual(visual.isPressing, true, "钮块: 按下进按压态")
        _ = visual.handle(.dragOutside)
        expectEqual(visual.isPressing, false, "钮块: 拖出格子退出按压态")
        _ = visual.handle(.dragInside)
        expectEqual(visual.isPressing, true, "钮块: 拖回格子重回按压态")
        _ = visual.handle(.holdElapsed)
        expectEqual(visual.isPressing, false, "钮块: 长按触发后退出按压态")
    }

    // MARK: - ProgressFillGeometry:歌词窗口进度条"已播段"的移出量
    //
    // 不能用 scaleEffect(x: f) 横向压缩满宽胶囊来画已播段:会把两端圆头一起压扁,
    // f 越小越方。改成满宽 + offset 移出 + 固定胶囊裁剪,圆头形状与 f 无关。这里钉住
    // 那个移出量,尤其是两头的夹值。
    do {
        typealias G = ProgressFillGeometry
        let w: CGFloat = 300

        // ① 常规刻度:可见宽 = 容器宽 × f,移出量是补数
        expectEqual(G.visibleWidth(containerWidth: w, fraction: 0.5), 150, "可见宽 = w×f")
        expectEqual(G.leadingOffset(containerWidth: w, fraction: 0.5), 150, "移出量 = w - 可见宽")
        expectEqual(G.visibleWidth(containerWidth: w, fraction: 1), 300, "播完:整条可见")
        expectEqual(G.leadingOffset(containerWidth: w, fraction: 1), 0, "播完:不移出")

        // ② 下限:f=0 也要留一个 4pt 见方的小圆点,不能缩没
        expectEqual(G.visibleWidth(containerWidth: w, fraction: 0), G.minimumVisibleWidth,
                    "f=0 留下限那一小截")
        expectEqual(G.leadingOffset(containerWidth: w, fraction: 0), 296, "f=0 的移出量 = w - 4")
        // 对拍那一档(3 分钟的歌播到 0:04,f≈0.022):真实可见宽 6.6pt,已超过下限
        expectEqual(G.visibleWidth(containerWidth: w, fraction: 0.022) > G.minimumVisibleWidth, true,
                    "f≈0.022 时用真实宽度而不是下限")

        // ③ 越界的 fraction 一律夹回 [0,1],不靠调用点保证
        expectEqual(G.visibleWidth(containerWidth: w, fraction: -1), G.minimumVisibleWidth,
                    "负 fraction 夹成 0")
        expectEqual(G.visibleWidth(containerWidth: w, fraction: 2), 300, "超 1 的 fraction 夹成 1")

        // ④ 退化容器:这层 min 是防 offset 变成正数把填充往右推、露出胶囊左半截
        expectEqual(G.visibleWidth(containerWidth: 2, fraction: 0), 2,
                    "容器比下限还窄:可见宽夹到容器宽,不是 4")
        expectEqual(G.leadingOffset(containerWidth: 2, fraction: 0), 0,
                    "退化容器的移出量必须 >= 0(负数会把填充往右推)")
        expectEqual(G.visibleWidth(containerWidth: 0, fraction: 0.5), 0, "容器宽 0(首帧):不画")
        expectEqual(G.leadingOffset(containerWidth: 0, fraction: 0.5), 0, "容器宽 0:移出量 0")

        // ⑤ 移出量恒非负 —— 这是 offset 方向正确的前提,扫一遍网格
        var negatives = 0
        for wi in [0, 1, 2, 4, 8, 120, 300, 900] as [CGFloat] {
            for fi in [-0.5, 0, 0.001, 0.022, 0.5, 0.999, 1, 1.5] as [CGFloat] {
                if G.leadingOffset(containerWidth: wi, fraction: fi) < 0 { negatives += 1 }
            }
        }
        expectEqual(negatives, 0, "移出量在 8×8 组容器宽/进度组合上恒非负")
    }

    // MARK: - 歌词窗口:自定义背景色该配白字还是深色字(LyricsWindowBackgroundLuma)
    //
    // 这一组钉的是"用户填了背景色之后,窗里的文字还看不看得见"。歌词窗口的正文一直是白的,
    // 那是因为封面背景按 AM 的配方压暗(AMBackdrop);能自己填色之后这个前提
    // 就没了。判据里有 sRGB 线性化、alpha 与窗口底色混合、渐变取平均三处,算错了不会崩、
    // 只会让某个配色下文字静默糊掉,肉眼盯界面是发现不了边界的。
    do {
        typealias L = LyricsWindowBackgroundLuma

        // ---- hex 解析:三种合法写法 + 认不出来就是认不出来 ----
        expectEqual(L.parse(hex: "#000000")?.a, 1, "背景色: 6 位 hex 的 alpha 补满")
        expectEqual(L.parse(hex: "000000FF")?.a, 1, "背景色: 井号可省")
        expectEqual(L.parse(hex: "#00000080").map { ($0.a * 100).rounded() / 100 }, 0.5,
                    "背景色: 8 位 hex 读出 alpha")
        expectEqual(L.parse(hex: "#12345") == nil, true, "背景色: 位数不对 → nil(不要自己编默认色)")
        expectEqual(L.parse(hex: "#GGGGGG") == nil, true, "背景色: 非十六进制 → nil")

        // ---- 不透明色:两端 ----
        expectEqual(L.prefersLightText(hexes: ["#000000FF"], darkAppearance: false), true,
                    "背景色: 纯黑 → 白字")
        expectEqual(L.prefersLightText(hexes: ["#FFFFFFFF"], darkAppearance: false), false,
                    "背景色: 纯白 → 深色字")
        // 浅黄正是"白字会直接消失"的那一类,加这颗设置之前它必然出事
        expectEqual(L.prefersLightText(hexes: ["#FFE680FF"], darkAppearance: true), false,
                    "背景色: 浅黄 → 深色字(不因为系统是深色模式就维持白字)")
        // 默认的自定义色必须落在白字一侧 —— 否则用户切到「纯色」第一眼就是文字翻转
        expectEqual(L.prefersLightText(hexes: ["#2B2D42FF"], darkAppearance: false), true,
                    "背景色: 默认深蓝灰 → 白字")

        // ---- 半透明:同一个颜色,结论跟着系统外观走 ----
        // 半透明黑盖在浅色窗口底上,实际看到的是中灰偏亮,白字在上面是看不清的。
        // 这条最容易写错成"只看颜色自己的亮度",那样两种外观会给出同一个答案。
        expectEqual(L.prefersLightText(hexes: ["#00000080"], darkAppearance: false), false,
                    "背景色: 半透明黑 + 浅色外观 → 混出中灰,该用深色字")
        expectEqual(L.prefersLightText(hexes: ["#00000080"], darkAppearance: true), true,
                    "背景色: 同一个半透明黑 + 深色外观 → 仍然是暗底,白字")
        // 全透明 = 整个就是窗口底色,结论完全由外观决定
        expectEqual(L.prefersLightText(hexes: ["#FFFFFF00"], darkAppearance: true), true,
                    "背景色: alpha 0 → 看的是窗口底色,深色外观下白字")
        expectEqual(L.prefersLightText(hexes: ["#00000000"], darkAppearance: false), false,
                    "背景色: alpha 0 + 浅色外观 → 深色字")

        // ---- 渐变:取两端平均 ----
        expectEqual(L.prefersLightText(hexes: ["#000000FF", "#FFFFFFFF"], darkAppearance: false), false,
                    "背景色: 黑到白渐变取平均(0.5)→ 越过阈值,深色字")
        expectEqual(L.prefersLightText(hexes: ["#000000FF", "#333333FF"], darkAppearance: false), true,
                    "背景色: 黑到深灰渐变 → 主体仍是暗的,白字")

        // ---- 透明窗口下给了壁纸亮度:按壁纸混,不按系统外观猜 ----
        // 深色外观配一张浅色壁纸,20% 黑背景:按窗口底色猜会判成暗底配白字,实际是浅壁纸上的白字、看不见。
        expectEqual(L.prefersLightText(hexes: ["#00000033"], darkAppearance: true, backdropLuma: 0.8), false,
                    "背景色: 半透明黑 + 深色外观 + 浅色壁纸 → 深色字")
        expectEqual(L.prefersLightText(hexes: ["#FFFFFF33"], darkAppearance: false, backdropLuma: 0.02), true,
                    "背景色: 半透明白 + 浅色外观 + 深色壁纸 → 白字")
        expectEqual(L.prefersLightText(hexes: ["#FFFFFFFF"], darkAppearance: false, backdropLuma: 0.02), false,
                    "背景色: 不透明色不受壁纸影响")

        // ---- 认不出来时维持这扇窗原来的样子,不要翻转 ----
        expectEqual(L.prefersLightText(hexes: ["坏值"], darkAppearance: false), true,
                    "背景色: 颜色认不出来 → 维持白字(不拿坏配置去翻转文字)")
        expectEqual(L.prefersLightText(hexes: [], darkAppearance: false), true,
                    "背景色: 一个颜色都没有 → 维持白字")

        // ---- 档位:一档跟封面,两档自定义完全不碰封面 ----
        expectEqual(LyricsWindowBackgroundMode.artwork.usesArtwork, true, "背景档: 跟随封面用封面")
        expectEqual(LyricsWindowBackgroundMode.solid.usesArtwork, false, "背景档: 纯色不碰封面")
        expectEqual(LyricsWindowBackgroundMode.gradient.usesArtwork, false, "背景档: 渐变不碰封面")
        expectEqual(LyricsWindowBackgroundMode.glass.usesArtwork, false, "背景档: 毛玻璃不碰封面")
        // 颜色那一行只该在这两档出现 —— 毛玻璃画的是系统材质、不读颜色,跟随封面更不读。
        expectEqual(LyricsWindowBackgroundMode.solid.usesCustomColor, true, "背景档: 纯色要给颜色")
        expectEqual(LyricsWindowBackgroundMode.gradient.usesCustomColor, true, "背景档: 渐变要给颜色")
        expectEqual(LyricsWindowBackgroundMode.glass.usesCustomColor, false,
                    "背景档: 毛玻璃**不**读颜色(别再让颜色行跟着冒出来)")
        expectEqual(LyricsWindowBackgroundMode.artwork.usesCustomColor, false, "背景档: 跟随封面不读颜色")
        expectEqual(LyricsWindowBackgroundMode.allCases.count, 4, "背景档: 就四档")
        // 毛玻璃折射的是窗口背后的桌面 —— 窗口自己不透明的话它只折射得到窗口底色,看着是块死灰。
        // 这条不是观感取舍,是这一档能不能成立的前提,所以钉在类型上、不留给调用方记着。
        expectEqual(LyricsWindowBackgroundMode.glass.alwaysNeedsTransparentWindow, true,
                    "背景档: 毛玻璃必须让窗口透出去")
        for mode in [LyricsWindowBackgroundMode.artwork, .solid, .gradient] {
            expectEqual(mode.alwaysNeedsTransparentWindow, false,
                        "背景档: 只有毛玻璃恒需透明窗口(\(mode.rawValue) 另看 alpha)")
        }
        // 删掉的那一档:存过它的配置必须认不出来,这样 AppSettings 那边的
        // `flatMap(init(rawValue:)) ?? .artwork` 才会把它退回默认档,而不是卡在一个不存在的状态。
        expectEqual(LyricsWindowBackgroundMode(rawValue: "artworkBlur") == nil, true,
                    "背景档: 已删的「模糊封面」rawValue 认不出来 → 调用方回落默认档")

        // ---- 渐变方向 ----
        expectEqual(LyricsWindowGradientDirection.allCases.count, 2, "渐变方向: 竖向 / 横向")
        expectEqual(LyricsWindowGradientDirection(rawValue: "vertical"), .vertical, "渐变方向: 竖向 rawValue")
        expectEqual(LyricsWindowGradientDirection(rawValue: "horizontal"), .horizontal, "渐变方向: 横向 rawValue")
    }

    // ---- UI 共用组件那一批的接线(契约) ----
    do {
        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lyrimuse/UI")
        func src(_ name: String) -> String {
            (try? String(contentsOf: ui.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        expectEqual(src("CachedImage.swift").contains("private nonisolated static func load("), true,
                    "UI 接线: 图片解码不跑在主线程(View 里的静态方法默认主线程隔离)")
        expectEqual(src("DirectFirstImageLoad.swift").contains("case .serverAnswered:"), true,
                    "UI 接线: 直连拿到 404 不拉黑主机、不再走代理")
        expectEqual(src("CachedImage.swift").contains("var maxPixel: CGFloat { self == .thumbnail ? 256 : 1024 }")
                    && src("DirectFirstImageLoad.swift").contains("ImageMemoryCache.Variant.original.decode(data)"), true,
                    "UI 接线: 高清封面解码封顶 1024px(歌词窗口封面卡最大 920px),直连那条也按这一档降采样")
        expectEqual(src("SectionPreviewBars.swift").contains("MenuBarSlotPolicy.naturalWidth("), true,
                    "UI 接线: 菜单栏预览跟本体共用槽宽算式")
        // 起步槽宽、画法判据、副行按译文量:预览跟本体同一份(06 章决策 4、34)。
        let previewBar = src("SectionPreviewBars.swift")
        let statusItem = (try? String(contentsOf: ui.deletingLastPathComponent()
            .appendingPathComponent("MenuBar/MenuBarStatusItem.swift"), encoding: .utf8)) ?? ""
        for (name, text) in [("预览", previewBar), ("本体", statusItem)] {
            expectEqual(text.contains("MenuBarSlotPolicy.songSlotWidth(") && text.contains("MenuBarSlotPolicy.adaptiveDrawsWithLayers("), true,
                        "UI 接线: 菜单栏\(name)的自适应格宽从整首起步宽度起、画法判据走同一个函数")
        }
        expectEqual(previewBar.contains("$menuBarSongRowWidth") && !statusItem.contains("menuBarSongRowWidth.map {"), true,
                    "UI 接线: 预览喂的是本体同一份 menuBarSongRowWidth,本体不再自己写一份起步宽度算式")
        expectEqual(sourceHas(previewBar, "font: MenuBarMarqueeRenderer.doubleRowSecondaryFont,\ntranslation: secondaryKind == .translation)"), true,
                    "UI 接线: 预览量副行宽度时跟本体一样按译文量")
        expectEqual(src("MarqueeText.swift").contains("guard isOverflowing, !reduceMotion else { return }"), true,
                    "UI 接线: 跑马灯遵从减弱动态效果")
    }
}
