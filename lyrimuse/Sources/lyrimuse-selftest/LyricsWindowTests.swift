import LyrimuseCore
import CoreGraphics
import Foundation

// 歌词窗口(歌词舞台)的设置叠法、预览示例、窗口控制器接线与旧窗口退役;以及旧窗口留下、还给网页歌词副屏 / 灵动岛用的那些
// 规则:空状态优先级 / 字号公式 / 景深 / 图层列表 / 封面背景 / 窗口位置恢复 / 文字色调 / AM vibrancy / Last.fm 喜欢 / 进度外推。
// 由 main.swift 的注册表按组调用。

/// 浮点比较:保留三位小数。
private func r3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
private func r3(_ x: CGFloat) -> Double { r3(Double(x)) }

@MainActor
func runLyricsWindowTests() {
    // ---- 歌名显示清洗:汉字 / 假名 / 韩文后的组合包围符号去掉,其余原样 ----
    do {
        let mark = "\u{20E0}"
        expectEqual(TrackNameDisplay.cleaned("琵\(mark) 琶\(mark) 語\(mark)(Bootleg)"), "琵 琶 語(Bootleg)",
                    "歌名显示: 汉字后的禁止号去掉")
        expectEqual(TrackNameDisplay.cleaned("あ\u{20DD}ア\u{20DE}한\u{20E4}"), "あア한", "歌名显示: 假名 / 韩文后的包围符号去掉")
        expectEqual(TrackNameDisplay.cleaned("琵\u{FE0F}\(mark)"), "琵\u{FE0F}", "歌名显示: 隔着变体选择符也认得出前一个字")
        expectEqual(TrackNameDisplay.cleaned("A\(mark) 0\(mark)"), "A\(mark) 0\(mark)", "歌名显示: 拉丁字母、数字后的照留")
        expectEqual(TrackNameDisplay.cleaned("1\u{FE0F}\u{20E3} 歌"), "1\u{FE0F}\u{20E3} 歌", "歌名显示: 数字键帽表情不动")
        expectEqual(TrackNameDisplay.cleaned("晴天"), "晴天", "歌名显示: 没有包围符号原样返回")
    }

    checkLyricsWindowChromeIdle()
    checkLyricsWindowLaunchRestore()
    // ---- 歌词窗口的空格 / ← / → ----
    do {
        print("\n== 歌词窗口按键 ==")
        typealias K = LyricsWindowKeyCommand
        func cmd(_ code: UInt16, mods: Bool = false, repeated: Bool = false, focus: Bool = false) -> K? {
            K.command(keyCode: code, hasModifiers: mods, isRepeat: repeated, keyboardFocusElsewhere: focus)
        }
        expectEqual(cmd(K.spaceKeyCode), .togglePlayPause, "歌词窗口按键: 空格播放 / 暂停")
        expectEqual(cmd(K.leftArrowKeyCode), .previousTrack, "歌词窗口按键: ← 上一首")
        expectEqual(cmd(K.rightArrowKeyCode), .nextTrack, "歌词窗口按键: → 下一首")
        expectEqual(K.spaceKeyCode, 49, "歌词窗口按键: 空格是 kVK_Space")
        expectEqual(K.leftArrowKeyCode, 123, "歌词窗口按键: ← 是 kVK_LeftArrow")
        expectEqual(K.rightArrowKeyCode, 124, "歌词窗口按键: → 是 kVK_RightArrow")
        expectEqual(cmd(53), nil, "歌词窗口按键: Esc 不接(留给退出全屏)")
        expectEqual(cmd(126), nil, "歌词窗口按键: ↑ 不接")
        expectEqual(cmd(36), nil, "歌词窗口按键: 回车不接")
        expectEqual(cmd(K.spaceKeyCode, mods: true), nil, "歌词窗口按键: 带修饰键的组合放行给菜单和系统")
        expectEqual(cmd(K.rightArrowKeyCode, mods: true), nil, "歌词窗口按键: ⌘→ 这类组合放行")
        expectEqual(cmd(K.spaceKeyCode, repeated: true), nil, "歌词窗口按键: 按住空格的自动重复不再来回切")
        expectEqual(cmd(K.rightArrowKeyCode, repeated: true), nil, "歌词窗口按键: 按住 → 不连跳")
        expectEqual(cmd(K.spaceKeyCode, focus: true), nil, "歌词窗口按键: 焦点在输入框或控件上时空格放行")
        expectEqual(cmd(K.leftArrowKeyCode, focus: true), nil, "歌词窗口按键: 焦点在滑块上时方向键放行")
        // 焦点:悬浮歌词 / 灵动岛 / 菜单栏点了之后 key window 仍是歌词窗口,但焦点已经不在它身上。
        var focus = K.Focus()
        expectEqual(focus.isFocused, false, "歌词窗口焦点: 起点不在")
        focus.windowBecameKey()
        expectEqual(focus.isFocused, true, "歌词窗口焦点: 窗口成为 key 时在")
        focus.mouseDown(inLyricsWindow: false)
        expectEqual(focus.isFocused, false, "歌词窗口焦点: 点了本 App 别的窗口(悬浮歌词 / 灵动岛)就不在")
        focus.mouseDown(inLyricsWindow: true)
        expectEqual(focus.isFocused, true, "歌词窗口焦点: 再点回歌词窗口又在")
        focus.windowResignedKey()
        expectEqual(focus.isFocused, false, "歌词窗口焦点: 窗口失去 key 就不在")
        focus.windowBecameKey()
        expectEqual(focus.isFocused, true, "歌词窗口焦点: 切回来窗口重新成为 key,不用再点一次")
        expectEqual(K.Focus(isFocused: true).isFocused, true, "歌词窗口焦点: 装上时窗口已经是 key 就从「在」开始")
    }

    // MARK: - 空状态:顺序就是优先级
    do {
        typealias E = LyricsWindowEmptyState
        let everything = E.Inputs(hasTitle: true, isAdBreak: true, isRadioTalkBreak: true,
                                  isInstrumental: true, hasNoLyrics: true, engineNotRunning: true,
                                  engineNetworkDown: true, hasLyricsContent: false, isPlaying: true)
        expectEqual(E.resolve(E.Inputs(hasTitle: false, isAdBreak: true, isPlaying: true)), .notPlaying,
                    "空状态: 曲名为空时一律「没有在播放」,哪怕别的标志还挂着")
        expectEqual(E.resolve(everything), .adBreak, "空状态: 广告排在口白 / 纯音乐 / 搜索之前")
        var i = everything
        i.isAdBreak = false
        expectEqual(E.resolve(i), .radioTalk, "空状态: 口白排在纯音乐之前(元数据还停在上一首)")
        i.isRadioTalkBreak = false
        expectEqual(E.resolve(i), .instrumental, "空状态: 纯音乐排在暂无歌词之前")
        i.isInstrumental = false
        expectEqual(E.resolve(i), .noLyrics, "空状态: 暂无歌词(明确结论)排在引擎未运行之前")
        i.hasNoLyrics = false
        expectEqual(E.resolve(i), .engineNotRunning, "空状态: 引擎未运行排在网络失败、搜索中之前")
        i.isPlaying = false
        expectEqual(E.resolve(i), .networkDown, "空状态: 没在放时不报引擎未运行(只替换「搜索中」那一档)")
        i.isPlaying = true
        i.engineNotRunning = false
        expectEqual(E.resolve(i), .networkDown, "空状态: 断网且没有歌词内容 → 网络连接失败,不是一直「搜索中」")
        i.engineNetworkDown = false
        expectEqual(E.resolve(i), .searching, "空状态: 在放、没有内容、没有定论 → 搜索中")
        i.isPlaying = false
        expectEqual(E.resolve(i), .none, "空状态: 暂停且没有内容 → 兜底「无歌词」")
        expectEqual(E.resolve(E.Inputs(hasTitle: true, engineNetworkDown: true, hasLyricsContent: true,
                                       isPlaying: true)), .none,
                    "空状态: 有歌词内容时断网不算失败(内容已经在手里)")
        expectEqual(E.resolve(E.Inputs(hasTitle: true, engineNotRunning: true, hasLyricsContent: true,
                                       isPlaying: true)), .none,
                    "空状态: 有歌词内容时引擎不在不算(内容已经在手里)")
        let allStates: [E] = [.notPlaying, .adBreak, .radioTalk, .instrumental, .noLyrics, .engineNotRunning, .networkDown,
                              .searching, .none]
        expectEqual(allStates.filter(\.offersSearch), [.noLyrics, .networkDown],
                    "空状态: 只有「暂无歌词」「网络连接失败」给搜索入口")
        expectEqual(allStates.filter(\.offersEngineSettings), [.engineNotRunning],
                    "空状态: 只有「歌词引擎未运行」给「打开设置」")
        expectEqual(E.radioTalk.icon, "dot.radiowaves.left.and.right", "空状态: 口白图标")
    }

    // MARK: - 字号公式
    do {
        typealias T = LyricsWindowTypography
        expectEqual(r3(T.listFontSize(columnWidth: 896.7, viewportHeight: 845)), r3(845 * 0.0598),
                    "列表字号: AM 标定窗口下高度锚 0.0598×视口高")
        expectEqual(r3(T.listFontSize(columnWidth: 500, viewportHeight: 845)), r3(500 * 0.0564),
                    "列表字号: 栏偏窄时宽度锚 0.0564×栏宽接管")
        expectEqual(T.listFontSize(columnWidth: 200, viewportHeight: 200), 22, "列表字号: 下限 22")
        expectEqual(r3(T.listFontSize(columnWidth: 0, viewportHeight: 0)), r3(min(640 * 0.0598, 460 * 0.0564)),
                    "列表字号: 还没量到栏尺寸时按 460×640 算")
        expectEqual(T.listFontSize(columnWidth: 2000, viewportHeight: 2000, cap: 34), 34,
                    "列表字号: 迷你多行吃字号上限")
        expectEqual(T.listFontSize(columnWidth: 200, viewportHeight: 200, cap: 34), 22,
                    "列表字号: 上限只压大不抬小")
        expectEqual(r3(T.miniFontSize(CGSize(width: 420, height: 250), cap: 40)), r3(420 * 0.075),
                    "迷你字号: 默认尺寸下宽度锚 0.075×宽")
        expectEqual(T.miniFontSize(CGSize(width: 2000, height: 2000), cap: 30), 30,
                    "迷你字号: 大窗口按用户上限")
        expectEqual(T.miniFontSize(CGSize(width: 100, height: 50), cap: 30), 12,
                    "迷你字号: 下限 12")
    }

    // MARK: - 景深
    do {
        typealias D = LyricsWindowDepth
        expectEqual(D.distance(index: 5, anchorIndex: 5, inGap: false), 0, "景深: 当前行距离 0")
        expectEqual(D.distance(index: 3, anchorIndex: 5, inGap: false), -2, "景深: 上面唱过的行距离为负")
        expectEqual(D.distance(index: 7, anchorIndex: 5, inGap: false), 2, "景深: 下面没唱到的行距离为正")
        expectEqual(D.distance(index: 5, anchorIndex: 5, inGap: true), -1, "景深: 间奏中刚唱完那行在「•••」上面第 1 行")
        expectEqual(D.distance(index: 6, anchorIndex: 5, inGap: true), 1, "景深: 间奏中下一句在「•••」下面第 1 行")
        expectEqual(D.distance(index: 3, anchorIndex: 5, inGap: true), -3, "景深: 间奏中更早的行从「•••」往上数")
        expectEqual(D.distance(index: 0, anchorIndex: 40, inGap: false), -D.maxDistance, "景深: 往上封顶 4")
        expectEqual(D.distance(index: 40, anchorIndex: 0, inGap: false), D.maxDistance, "景深: 往下封顶 4")
        expectEqual(D.distance(index: 3, anchorIndex: nil, inGap: false), nil, "景深: 没有锚点 → nil")
        expectEqual(D.opacity(distance: 0), 1, "景深: 当前行不透明度 1")
        expectEqual(r3(D.opacity(distance: 1)), 0.56, "景深: 下面第 1 行 0.56")
        expectEqual(r3(D.opacity(distance: -1)), 0.36, "景深: 上面第 1 行 0.36")
        expectEqual(r3(D.opacity(distance: 2)), 0.54, "景深: 下面第 2 行 0.54")
        expectEqual(r3(D.opacity(distance: -4)), 0.22, "景深: 上面第 4 行到底 0.22")
        expectEqual((1...D.maxDistance).allSatisfy { D.opacity(distance: $0) > D.opacity(distance: -$0) }, true,
                    "景深: 一样远时下面没唱到的比上面唱过的亮")
        expectEqual((1..<D.maxDistance).allSatisfy {
            D.opacity(distance: $0 + 1) <= D.opacity(distance: $0)
                && D.opacity(distance: -$0 - 1) <= D.opacity(distance: -$0)
        }, true, "景深: 越远越暗")
        expectEqual(D.opacity(distance: nil), 0.45, "景深: 没有锚点 0.45")
        expectEqual(D.blurRadius(distance: 0, fontSize: 50), 0, "景深: 当前行不糊")
        expectEqual(r3(D.blurRadius(distance: 1, fontSize: 100)), 4.2, "景深: 下面第 1 行 0.042×字号")
        expectEqual(r3(D.blurRadius(distance: -1, fontSize: 100)), 5.5, "景深: 上面第 1 行 0.055×字号,比下面糊")
        expectEqual(r3(D.blurRadius(distance: 3, fontSize: 100) - D.blurRadius(distance: 2, fontSize: 100)), 1.9,
                    "景深: 每远一行加 0.019×字号")
        expectEqual(r3(D.blurRadius(distance: nil, fontSize: 100)), 3, "景深: 没有锚点 0.03×字号")
    }

    // MARK: - 换句逐行错开
    do {
        typealias S = LyricsLineStagger
        expectEqual(S.progress(elapsedMs: 0), 0, "错开: 起步那一刻不动")
        expectEqual(S.progress(elapsedMs: -30), 0, "错开: 没到起步时刻不动")
        let half = (1...400).first { S.progress(elapsedMs: Double($0)) >= 0.5 } ?? 0
        expectEqual((140...165).contains(half), true, "错开: 约 0.15 秒走到一半(Apple 录屏拟合)")
        let peak = (1...1500).map { S.progress(elapsedMs: Double($0)) }.max() ?? 0
        expectEqual(peak < 1.01, true, "错开: 不回弹,过冲不到 1%(Apple 录屏拟合)")
        expectEqual(S.springDampingRatio < 1, true, "错开: 阻尼比小于 1(progress 按欠阻尼解算)")
        expectEqual(abs(S.progress(elapsedMs: S.springSettleMs) - 1) <= 0.005, true, "错开: 落定时刻剩余不到千分之五")
        expectEqual(S.delayMs(distanceFromTop: -100, fontSize: 50), 0, "错开: 视口顶上面的行不等")
        expectEqual(r3(S.delayMs(distanceFromTop: 150, fontSize: 50)), 50, "错开: 往下 3 倍字号晚 50ms")
        expectEqual(S.delayMs(distanceFromTop: 100_000, fontSize: 50), S.maxDelayMs, "错开: 起步延迟封顶")
        expectEqual(S.remaining(elapsedMs: 30, delayMs: 50), 1, "错开: 起步前整段垫着")
        expectEqual(abs(S.remaining(elapsedMs: S.settleMs, delayMs: S.maxDelayMs)) <= 0.005, true,
                    "错开: settleMs 时最晚起步的那行也落定")
    }

    // MARK: - 跑马灯的滚动动画(源码契约)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let marquee = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/MarqueeText.swift"),
                                   encoding: .utf8)) ?? ""
        expectEqual(marquee.isEmpty, false, "跑马灯(契约): 读到源码")
        expectEqual(sourceHas(marquee, ".transaction { $0.animation = nil }\n            .geometryGroup()\n            .offset(x: -offset)"),
                    true, "跑马灯(契约): 内容摘掉动画之后先 geometryGroup 再 offset —— 少了它 offset 的滚动动画一起被摘掉,一步跳到终点")
    }

    // MARK: - 逐帧时钟节流(FrameCadence)
    do {
        typealias C = FrameCadence
        expectEqual(C.isDue(sinceLast: 1.0 / 60, minimumInterval: 1.0 / 60), true, "节流: 60Hz 屏上要 60Hz,每帧都刷")
        expectEqual(C.isDue(sinceLast: 0.0160, minimumInterval: 1.0 / 60), true, "节流: 帧间隔抖短 0.7ms 仍算到点,不隔帧")
        expectEqual(C.isDue(sinceLast: 1.0 / 120, minimumInterval: 1.0 / 60), false, "节流: 120Hz 屏上要 60Hz,隔一帧刷")
        expectEqual(C.isDue(sinceLast: 2.0 / 120, minimumInterval: 1.0 / 60), true, "节流: 120Hz 屏上第二帧到点")
        expectEqual(C.isDue(sinceLast: 0.001, minimumInterval: 0), true, "节流: 间隔 0 每帧都刷")
        var updates = 0
        var last = -1.0
        for k in 0..<60 {
            let t = Double(k) / 60
            if C.isDue(sinceLast: t - last, minimumInterval: 0.25) {
                updates += 1
                last = t
            }
        }
        expectEqual(updates, 4, "节流: 0.25 秒档在 60Hz 屏上每秒刷 4 次")
    }

    // MARK: - 封面背景的颜色、几何与转动(AMBackdrop,07 章决策 186)
    do {
        let m = AMBackdrop.colorMatrix(darken: 0.65)
        func apply(_ c: [Double]) -> [Double] { m.rows.map { r in zip(r, c).map(*).reduce(0, +) + m.bias } }
        let gray = apply([0.5, 0.5, 0.5])
        expectEqual(abs(gray[0] - gray[1]) < 1e-9 && abs(gray[1] - gray[2]) < 1e-9, true, "背景颜色: 灰进灰出")
        let k = AMBackdrop.contrast, pivot = AMBackdrop.contrastPivot
        expectEqual(abs(gray[0] - (k * (0.9 * 0.65 * 0.5 + 0.1) + (1 - k) * pivot)) < 1e-9, true,
                    "背景颜色: 压暗 0.65、混 10% 白,再绕支点拉对比度")
        let warm = apply([0.6, 0.4, 0.4])
        expectEqual(abs((warm[0] - warm[1]) - k * 0.9 * 0.65 * 0.2 * AMBackdrop.saturation) < 1e-9, true, "背景颜色: 通道差按饱和倍数放大")
        let flat = AMBackdrop.colorMatrix(darken: 0.65, contrast: 1)
        expectEqual(abs(flat.bias - 0.1) < 1e-9, true, "背景颜色: 不拉对比度时纯黑混进 10% 白")
        expectEqual(apply([0.2, 0.2, 0.2])[0] < flat.rows[0].reduce(0, +) * 0.2 + flat.bias, true, "背景颜色: 对比度把暗色压得更暗")

        for v in [0.0, 0.3, 0.7, 1.0] {
            let c = AMBackdrop.lutCorrect(v, v, v)
            expectEqual(abs(c.0 - v) < 0.02 && abs(c.1 - v) < 0.02 && abs(c.2 - v) < 0.02, true, "背景色表: 灰阶基本不动(\(v))")
        }
        let red = AMBackdrop.lutCorrect(1, 0, 0), blue = AMBackdrop.lutCorrect(0, 0, 1)
        expectEqual(red.0 < 0.8 && blue.2 < 0.8, true, "背景色表: 压纯红、纯蓝")
        let yellow = AMBackdrop.lutCorrect(1, 1, 0), green = AMBackdrop.lutCorrect(0, 1, 0)
        expectEqual(yellow.0 > 0.95 && yellow.1 > 0.95 && green.1 > 0.95, true, "背景色表: 黄、绿不压")
        let wild = AMBackdrop.lutCorrect(1.7, -0.4, 0.2)
        expectEqual([wild.0, wild.1, wild.2].allSatisfy { (0...1).contains($0) }, true, "背景色表: 越界输入先夹再算")
        expectEqual(AMBackdrop.colorCube(dimension: 5).count, 5 * 5 * 5 * 16, "背景色表: 色立方按 RGBA Float32 排")

        let size = CGSize(width: 1000, height: 600)
        let p0 = AMBackdrop.placement(layer: 0, viewSize: size, time: 0)
        expectEqual(p0.center == CGPoint(x: 500, y: 300) && p0.angle == 0 && p0.halfSide == 700, true,
                    "背景几何: 第一份居中、半边长 1.4 × 长边一半")
        let p2 = AMBackdrop.placement(layer: 2, viewSize: size, time: 0)
        expectEqual(abs(p2.center.x - 850) < 1e-9 && abs(p2.center.y - 650) < 1e-9, true, "背景几何: 第三份起点偏右上")
        let q2 = AMBackdrop.placement(layer: 2, viewSize: size, time: 60)
        expectEqual(abs(q2.center.x - 850) < 1e-6 && abs(q2.center.y - (-50)) < 1e-6, true,
                    "背景几何: 第三份跟着第一份公转(240 秒一圈,60 秒顺时针转四分之一)")
        expectEqual(abs(q2.angle - (-2 * Double.pi * 60 / 180 - Double.pi / 2)) < 1e-9, true, "背景几何: 第三份总转角 = 自转 + 公转")
        let tall = AMBackdrop.placement(layer: 0, viewSize: CGSize(width: 400, height: 900), time: 0)
        expectEqual(tall.halfSide, 630, "背景几何: 竖窗按长边铺")

        let a = AMBackdrop.turnAngles(period: 140, start: 0)
        expectEqual(a.count, 1401, "背景转动: 140 秒一圈按 10Hz 取 1400 档")
        expectEqual(a.first, 0, "背景转动: 从起点出发")
        expectEqual(abs(a.last! + 2 * Double.pi) < 1e-9, true, "背景转动: 转满一整圈(顺时针),循环接得上")
        expectEqual(zip(a, a.dropFirst()).allSatisfy { $1 < $0 }, true, "背景转动: 一路同向")
        expectEqual(zip(a, a.dropFirst()).map { ($0 - $1) * 180 / .pi }.max()! < 0.3, true, "背景转动: 一档转不到 0.3°")
        let b = AMBackdrop.turnAngles(period: 240, start: 60)
        expectEqual(abs(b[0] + Double.pi / 2) < 1e-9, true, "背景转动: 起点按动画起点取")
        expectEqual((0..<50).allSatisfy { (0..<AMBackdrop.cycle).contains(AMBackdrop.startTime(seed: UInt64($0) &* 0x9E37_79B9_7F4A_7C15)) },
                    true, "背景转动: 起点落在一个完整周期里")

    }

    // MARK: - 封面背景烘焙(AMBackdrop.bake,07 章决策 173、186)
    do {
        let n = 64
        let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.8, green: 0.2, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: n, height: n))
        ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.7, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: n / 2, height: n / 2))
        if let baked = AMBackdrop.bake(ctx.makeImage()!) {
            expectEqual(baked.base.width == 240 && baked.overlay.width == 240, true, "背景烘焙: 两张位图都存 240²(07 章决策 173)")
            func alpha(_ img: CGImage, _ x: Int, _ y: Int) -> UInt8 {
                let data = img.dataProvider!.data! as Data
                return data[y * img.bytesPerRow + x * img.bitsPerPixel / 8 + 3]
            }
            expectEqual(alpha(baked.base, 0, 0), 255, "背景烘焙: 底层外延到角上仍不透明")
            expectEqual(alpha(baked.overlay, 0, 0), 0, "背景烘焙: 上层四角透明")
            expectEqual(alpha(baked.overlay, 120, 120) > 240, true, "背景烘焙: 上层中间不透明")
            expectEqual(baked.meanColor.r > baked.meanColor.b, true, "背景烘焙: 均色随封面主色(红多蓝少)")
        } else {
            expectEqual(true, false, "背景烘焙: 合成图烘得出来")
        }
    }

    // MARK: - 逐帧时钟降频(FrameCadence.linkRate,07 章决策 140)
    do {
        typealias C = FrameCadence
        expectEqual(C.linkRate(intervals: [0.25], displayRate: 60), 4, "降频: 只剩 0.25 秒档时 60Hz 屏上降到 4Hz")
        expectEqual(C.linkRate(intervals: [0.25, 0.25], displayRate: 120), 4, "降频: 120Hz 屏上同样降到 4Hz")
        expectEqual(C.linkRate(intervals: [1.0 / 30], displayRate: 60), 30, "降频: 30Hz 档在 60Hz 屏上降到 30Hz")
        expectEqual(C.linkRate(intervals: [1.0 / 60], displayRate: 120), 60, "降频: 60Hz 档在 120Hz 屏上降到 60Hz")
        expectEqual(C.linkRate(intervals: [0.25, 1.0 / 60], displayRate: 120), 60, "降频: 120Hz 屏上 4Hz 加 60Hz 降到 60Hz")
        expectEqual(C.linkRate(intervals: [0.25, 1.0 / 30], displayRate: 120), 60, "降频: 30 帧和 4 帧取公约数 2 帧")
        expectEqual(C.linkRate(intervals: [0.25, 1.0 / 60], displayRate: 60), nil, "降频: 60Hz 屏上要 60Hz 就是跟屏幕走")
        expectEqual(C.linkRate(intervals: [0.25, 0], displayRate: 60), nil, "降频: 有要逐帧的(过渡)不降")
        expectEqual(C.linkRate(intervals: [0.25, 1.0 / 30], displayRate: 60), nil, "降频: 15 帧和 2 帧没有大于 1 的公约数,不降")
        expectEqual(C.linkRate(intervals: [0.25], displayRate: 75), nil, "降频: 0.25 秒不是整数个 75Hz 帧,不降")
        expectEqual(C.linkRate(intervals: [], displayRate: 60), nil, "降频: 没有在用的票")
        expectEqual(C.linkRate(intervals: [0.25], displayRate: 0), nil, "降频: 屏幕刷新率读不到不降")
        expectEqual(C.linkRate(intervals: [0.25], displayRate: 59.94), 3.996, "降频: 59.94Hz 屏上 0.25 秒按 15 帧算")
        expectEqual(C.linkRate(intervals: [0.25], displayRate: 1 / 0.0166666), 4, "降频: 帧长读数的零头不改档位")
        expectEqual(C.animationCeiling(displayMaximum: 120), 120, "图层动画帧率: 120Hz 屏上限 120")
        expectEqual(C.animationCeiling(displayMaximum: 144), 144, "图层动画帧率: 144Hz 外接屏上限跟到 144")
        expectEqual(C.animationCeiling(displayMaximum: 60), 60, "图层动画帧率: 60Hz 屏上限 60")
        expectEqual(C.animationCeiling(displayMaximum: 48), C.animationFloor, "图层动画帧率: 不到 60Hz 的屏按下限,区间不倒挂")
        expectEqual(C.animationCeiling(displayMaximum: 0), C.animationFloor, "图层动画帧率: 读不到屏幕按下限")
        // 降下来之后每一档照旧按自己的间隔准点刷新:10 秒里刷的次数正好是 10 / 间隔
        let cases: [([Double], Double)] = [([0.25], 60), ([0.25], 120), ([0.25], 144), ([0.25], 59.94),
                                           ([1.0 / 30], 60), ([0.25, 1.0 / 60], 120), ([0.25, 1.0 / 30], 120)]
        for (intervals, display) in cases {
            guard let rate = C.linkRate(intervals: intervals, displayRate: display) else {
                expectEqual(true, false, "降频: \(intervals) 在 \(display)Hz 屏上应该降")
                continue
            }
            let ticks = Int((rate * 10).rounded())
            for interval in intervals {
                var updates = 0
                var last = -1.0
                for k in 0..<ticks {
                    let t = Double(k) / rate
                    if C.isDue(sinceLast: t - last, minimumInterval: interval) {
                        updates += 1
                        last = t
                    }
                }
                let expected = Int((10 / interval).rounded())
                expectEqual(updates, expected, "降频: \(display)Hz 屏降到 \(rate)Hz 时 \(interval) 秒档 10 秒刷 \(expected) 次")
            }
        }
    }

    // MARK: - 各行景深的过渡曲线(LyricsDepthMotion,07 章决策 106)
    do {
        typealias M = LyricsDepthMotion
        expectEqual(M.progress(.line, elapsed: 0), 0, "景深过渡: 换句弹簧从 0 起")
        expectEqual(abs(M.progress(.line, elapsed: 0.225) - 0.8210) < 0.001, true,
                    "景深过渡: 半个 response 走到 82%(同 SwiftUI .smooth(duration: 0.45) 那条临界阻尼弹簧)")
        expectEqual(abs(M.progress(.line, elapsed: 0.45) - 0.9864) < 0.001, true, "景深过渡: 一个 response 走到 98.6%")
        expectEqual(abs(M.settleSeconds(.line) - 0.6613) < 0.001, true, "景深过渡: 离终点不到千分之一算走完,约 0.66 秒")
        expectEqual(M.progress(.line, elapsed: M.settleSeconds(.line)), 1, "景深过渡: 走完恒为 1")
        let ramp = stride(from: 0.0, through: 0.7, by: 0.005).map { M.progress(.line, elapsed: $0) }
        expectEqual(zip(ramp, ramp.dropFirst()).allSatisfy { $1 >= $0 }, true, "景深过渡: 换句弹簧单调、不过冲")
        expectEqual(abs(M.progress(.hover, elapsed: 0.08) - 0.6846) < 0.001, true,
                    "景深过渡: 悬停走一半时间到 68.5%(同 SwiftUI .easeOut(duration: 0.16))")
        expectEqual(abs(M.progress(.hover, elapsed: 0.04) - 0.3781) < 0.001, true, "景深过渡: 悬停走四分之一时间到 37.8%")
        expectEqual(M.progress(.hover, elapsed: 0.16), 1, "景深过渡: 悬停 0.16 秒到位")
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        var ch = M.Channel(value: 0.3, now: t0)
        expectEqual(ch.isMoving(at: t0), false, "景深过渡: 新建时不动")
        ch.retarget(to: 1, curve: .line, now: t0)
        let t1 = t0.addingTimeInterval(0.1)
        let mid = ch.value(at: t1)
        expectEqual(mid > 0.3 && mid < 1, true, "景深过渡: 走到一半在两端之间(\(mid))")
        ch.retarget(to: 0.2, curve: .line, now: t1)
        expectEqual(abs(ch.value(at: t1) - mid) < 1e-12, true, "景深过渡: 中途换目标从此刻画着的值接着走,不跳")
        expectEqual(ch.isMoving(at: t1.addingTimeInterval(0.3)), true, "景深过渡: 换目标之后还在走")
        let done = t1.addingTimeInterval(M.settleSeconds(.line))
        expectEqual(ch.value(at: done), 0.2, "景深过渡: 走完停在新目标")
        expectEqual(ch.isMoving(at: done), false, "景深过渡: 走完不再动")
        expectEqual(ch.end, done, "景深过渡: 走完的时刻 = 开始 + 这条曲线的时长")
        ch.retarget(to: 0.9, curve: nil, now: t0.addingTimeInterval(5))
        expectEqual(ch.value(at: t0.addingTimeInterval(5)), 0.9, "景深过渡: 瞬时那一种直接落到目标")
        expectEqual(ch.isMoving(at: t0.addingTimeInterval(5)), false, "景深过渡: 瞬时不开时钟")
    }

    // MARK: - 歌词窗口逐帧时钟走 display link(源码契约)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let frame = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/FrameTimeline.swift"),
                                 encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(frame, contain: "displayLink(target: proxy, selector: selector)"), true,
                    "逐帧时钟(契约): 时钟是宿主窗口的 display link")
        let layerList = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/LyricsLayerList.swift"),
                                     encoding: .utf8)) ?? ""
        expectEqual(sourceBytes(layerList, contain: "FrameCadence.animationCeiling(displayMaximum: window?.screen?.maximumFramesPerSecond ?? 0)"), true,
                    "图层动画帧率(契约): 图层列表的动画上限取所在屏幕的最高刷新率")
        expectEqual(sourceBytes(layerList, contain: "CAFrameRateRange(minimum: 60"), false,
                    "图层动画帧率(契约): 图层列表不写死帧率区间")
        expectEqual(sourceBytes(frame, contain: "let rate = FrameCadence.linkRate(intervals: tickets.map(\\.minimumInterval), displayRate: display)"), true,
                    "逐帧时钟(契约): display link 按在用的票要的间隔降频")
        expectEqual(frame.components(separatedBy: "retune(").count - 1, 4,
                    "逐帧时钟(契约): 起链、换票、每一拍都重新定档(三处调用加定义)")
        expectEqual(sourceBytes(frame, contain: "if faster, lastFrame != nil { lastFrame = CACurrentMediaTime() }"), true,
                    "逐帧时钟(契约): 换到更快的一档时从这一刻算卡顿 —— 慢档最后一拍的目标时刻还在后面")
    }

    // MARK: - 图层列表的时间轴(LyricsLayerTiming)
    do {
        typealias T = LyricsLayerTiming
        let band = KaraokeFill.wordEdgeSoftenBand
        let f = T.fillTrack(startMs: 1000, durationMs: 500, nowMs: 900, rate: 1)
        expectEqual(abs(f.beginOffset - (1000 - band * 500 - 900) / 1000) < 1e-9, true,
                    "图层时间轴: 填色从开唱前 band 个时长起走,离此刻多少秒")
        expectEqual(abs(f.duration - (1 + 2 * band) * 0.5) < 1e-9, true, "图层时间轴: 软边从左外走到右外共 (1+2band) 个时长")
        let fast = T.fillTrack(startMs: 1000, durationMs: 500, nowMs: 900, rate: 2)
        expectEqual(abs(fast.duration - f.duration / 2) < 1e-9 && abs(fast.beginOffset - f.beginOffset / 2) < 1e-9, true,
                    "图层时间轴: 倍速时墙钟时长按速率缩短")
        let short = T.fillTrack(startMs: 0, durationMs: 10, nowMs: 0, rate: 1)
        expectEqual(abs(short.duration - (1 + 2 * band) * Double(KaraokeFill.minWordDurationMs) / 1000) < 1e-9, true,
                    "图层时间轴: 太短的词按最短可扫时长走,同 fillFraction")
        expectEqual(T.fillCenter(startMs: 1000, durationMs: 500, atMs: 0), T.unsungCenter, "图层时间轴: 开唱前整词未唱")
        expectEqual(T.fillCenter(startMs: 1000, durationMs: 500, atMs: 9000), T.sungCenter, "图层时间轴: 唱完整词已唱")
        expectEqual(abs(T.fillCenter(startMs: 1000, durationMs: 500, atMs: 1250) - 0.5) < 1e-9, true,
                    "图层时间轴: 唱到一半软边中心在词中间")
        let rise = T.Motion(riseStartMs: 1000, amplitude: 3)
        expectEqual(rise.pose(atMs: 1000).lift, 0, "图层时间轴: 开唱那一刻还没浮")
        expectEqual(rise.pose(atMs: 1000 + Double(KaraokeLift.durationMs)).lift, 3, "图层时间轴: 上浮曲线走完到顶")
        expectEqual(rise.activeRangeMs, 1000...(1000 + Double(KaraokeLift.durationMs)), "图层时间轴: 只有上浮时变化段就是那 1.4 秒")
        let span = LyricsWordEmphasis.Span(startMs: 1000, endMs: 3000)
        let emph = T.Motion(riseStartMs: 1000, amplitude: 3, emphasis: span)
        let mid = emph.pose(atMs: 2000)
        expectEqual(abs(mid.lift - (KaraokeLift.progress(elapsedMs: 1000) * 3 + LyricsWordEmphasis.frame(for: span, atMs: 2000).extraLift * 3)) < 1e-9,
                    true, "图层时间轴: 长音强调的额外上浮跟普通上浮同一个幅度,叠在上面")
        expectEqual(mid.scale > 1 && mid.glow > 0, true, "图层时间轴: 强调窗口里有放大和辉光")
        expectEqual(emph.activeRangeMs.upperBound, 3000, "图层时间轴: 有强调时变化段走到词尾")
        expectEqual(T.poseTrack(rise, nowMs: 5000, rate: 1) == nil, true, "图层时间轴: 已经走完的不排关键帧,画终态")
        if let early = T.poseTrack(rise, nowMs: 500, rate: 1) {
            expectEqual(abs(early.beginOffset - 0.5) < 1e-9, true, "图层时间轴: 还没开唱的从开唱那一刻起排")
            expectEqual(early.poses.first, .rest, "图层时间轴: 关键帧从静止的样子起")
            expectEqual(early.keyTimes.first == 0 && early.keyTimes.last == 1 && zip(early.keyTimes, early.keyTimes.dropFirst()).allSatisfy { $0 < $1 },
                        true, "图层时间轴: 关键帧时刻从 0 到 1 递增")
            expectEqual(early.poses.count >= Int(Double(KaraokeLift.durationMs) / 1000 * T.samplesPerSecond), true,
                        "图层时间轴: 每秒至少 60 个关键帧")
        } else {
            expectEqual(true, false, "图层时间轴: 还没开唱的应当排出关键帧")
        }
        if let late = T.poseTrack(rise, nowMs: 1700, rate: 1) {
            expectEqual(late.beginOffset, 0, "图层时间轴: 走到一半的从此刻起排")
            expectEqual(abs(late.poses.first!.lift - rise.pose(atMs: 1700).lift) < 1e-9, true, "图层时间轴: 第一帧就是此刻的姿态")
        } else {
            expectEqual(true, false, "图层时间轴: 走到一半的应当排出关键帧")
        }
    }

    // MARK: - 图层版歌词列表的几条硬约束(源码契约)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let list = source("lyrimuse/UI/LyricsLayerList.swift")
        let row = source("lyrimuse/UI/LyricsLayerListRow.swift")
        let text = source("lyrimuse/UI/LyricsLayerListText.swift")
        expectEqual(sourceBytes(list, contain: """
                override func viewDidChangeBackingProperties() {
                    super.viewDidChangeBackingProperties()
                    guard let scale = window?.backingScaleFactor,
                          scale != (building?.key.style.scale ?? builtKey?.style.scale) else { return }
                    discardBuilds()
            """), true, "图层列表(契约): 倍率回调先比倍率,真变了才整张重建(04 章决策 53)")
        expectEqual(sourceBytes(list, contain: "let visible = (spec?.showsScrollIndicator ?? false) && content > viewH + 4"), true,
                    "图层列表(契约): 指示条只在调用方要的时候画")
        expectEqual(sourceBytes(row, contain: "a.beginTime = gradient.convertTime(mediaNow, from: nil) + track.beginOffset"), true,
                    "图层列表(契约): 逐字填色按播放位置绝对对齐 —— 起步留给提交那一刻的话会跟演唱错开一截")
        expectEqual(sourceBytes(row, contain: "fill.mask = mask"), true,
                    "图层列表(契约): 字形遮罩挂在填色那一层,不挂在外层 —— 挂外层会把辉光也裁成字形")
        expectEqual(sourceHas(list, "spring.beginTime = delay\n            spring.fillMode = .backwards\n            let group = CAAnimationGroup()"),
                    true, "图层列表(契约): 换句位移的错开延迟放在组动画里面,组的起步留给提交那一刻 —— 装完之后主线程再卡也不会一下跳过一截")
        expectEqual(sourceBytes(list, contain: "spring.isAdditive = true"), true,
                    "图层列表(契约): 换句位移是加法动画,连续换句几笔叠着各自走完")
        expectEqual(sourceBytes(list, contain: "guard bounds.size != laidOutSize else { return }"), true,
                    "图层列表(契约): 宿主随时会叫 layout,尺寸没变不重排、不重装动画")
        expectEqual(sourceBytes(list, contain: "with: \"gaussianBlur\""), true,
                    "图层列表(契约): 景深模糊用 Core Animation 自己的 gaussianBlur —— 换成 CIGaussianBlur,渲染服务每帧要多花一倍多,窗口掉到二十几帧")
        expectEqual(sourceBytes(list, contain: "DispatchQueue.concurrentPerform(iterations: lines.count)"), true,
                    "图层列表(契约): 建表的排版、画字在后台按行并行算 —— 放回主线程,换歌那一下要卡两三百毫秒")
        expectEqual(sourceBytes(list, contain: "guard rowsCurrent else { return }"), true,
                    "图层列表(契约): 新歌词那张还在后台画时,不拿新下标去动旧的那张")
        expectEqual(sourceBytes(text, contain: "vImageBoxConvolve_Planar8"), true,
                    "图层列表(契约): 辉光在 CPU 上糊 —— 走 Core Image 要排 GPU 的队,整首歌并行也快不了")
        expectEqual(sourceBytes(text, contain: "bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue"), true,
                    "图层列表(契约): 剪影、辉光、单色的整段字画成单通道遮罩 —— 画成 RGBA 一首歌的位图大四倍,App 一份、渲染服务再拷一份")
        expectEqual(sourceBytes(list, contain: "self.silhouettes.keep(generation: pass.generation)"), true,
                    "图层列表(契约): 剪影装好之后只留这一次建表用到的 —— 不清的话前几首歌的、拖窗口时每一档字号的都攒着")
        expectEqual(sourceBytes(text, contain: ".cropping(to:"), false,
                    "图层列表(契约): 整段字裁空白要拷进新图 —— 只取子图的话底下还是整张,不省内存")
        expectEqual(sourceBytes(text, contain: "@MainActor"), false,
                    "图层列表(契约): 画字、量字不绑主线程 —— 后台建表要调")
    }

    // MARK: - 按代留的缓存(图层列表的字形剪影用,GenerationCache)
    do {
        let cache = GenerationCache<String, Int>()
        var made = 0
        func get(_ key: String, _ gen: Int) -> Int {
            cache.value(for: key, generation: gen) {
                made += 1
                return made
            }
        }
        let g1 = cache.nextGeneration()
        expectEqual(get("a", g1), 1, "按代缓存: 没有就现做")
        expectEqual(get("a", g1), 1, "按代缓存: 同一个 key 再查拿到同一个值,不重做")
        expectEqual(get("b", g1), 2, "按代缓存: 别的 key 另做")
        let g2 = cache.nextGeneration()
        expectEqual(g2 > g1, true, "按代缓存: 代号递增")
        expectEqual(get("a", g2), 1, "按代缓存: 新一代查到上一代的照样复用")
        expectEqual(get("c", g2), 3, "按代缓存: 新一代新做的")
        cache.keep(generation: g2)
        expectEqual(cache.count, 2, "按代缓存: 只留这一代碰过的(a、c),上一代没再碰的 b 放掉")
        let g3 = cache.nextGeneration()
        expectEqual(get("b", g3), 4, "按代缓存: 放掉的再要就重做")
        cache.keep(generation: g2)
        expectEqual(cache.count, 3, "按代缓存: 留的是这一代和更晚碰过的")
    }

    // MARK: - 位图里有墨迹的列(BitmapInk,图层列表裁整段字左右空白用)
    do {
        func ink(_ pixels: [UInt8], width: Int, height: Int, bpp: Int, alpha: Int, rowPad: Int = 0) -> Range<Int>? {
            pixels.withUnsafeBytes {
                BitmapInk.columns(in: $0, width: width, height: height, bytesPerRow: width * bpp + rowPad,
                                  bytesPerPixel: bpp, alphaOffset: alpha)
            }
        }
        var a8 = [UInt8](repeating: 0, count: 10 * 3)
        a8[1 * 10 + 3] = 40
        a8[2 * 10 + 6] = 1
        expectEqual(ink(a8, width: 10, height: 3, bpp: 1, alpha: 0), 3..<7, "墨迹列: 单通道取各行并起来的头尾")
        expectEqual(ink([UInt8](repeating: 0, count: 30), width: 10, height: 3, bpp: 1, alpha: 0), nil, "墨迹列: 全透明没有")
        var rgba = [UInt8](repeating: 0, count: 4 * 5 * 2)
        rgba[(1 * 5 + 2) * 4 + 0] = 255
        expectEqual(ink(rgba, width: 5, height: 2, bpp: 4, alpha: 3), nil, "墨迹列: RGBA 只看透明度,颜色通道有值不算")
        rgba[(1 * 5 + 2) * 4 + 3] = 9
        rgba[(0 * 5 + 4) * 4 + 3] = 9
        expectEqual(ink(rgba, width: 5, height: 2, bpp: 4, alpha: 3), 2..<5, "墨迹列: RGBA 按透明度那一字节")
        var padded = [UInt8](repeating: 0, count: (4 + 2) * 2)
        padded[4] = 7
        expectEqual(ink(padded, width: 4, height: 2, bpp: 1, alpha: 0, rowPad: 2), nil, "墨迹列: 行尾补齐的字节不算")
        padded[6 + 1] = 7
        expectEqual(ink(padded, width: 4, height: 2, bpp: 1, alpha: 0, rowPad: 2), 1..<2, "墨迹列: 第二行按行跨度找")
        expectEqual(ink([1, 2], width: 4, height: 2, bpp: 1, alpha: 0), nil, "墨迹列: 字节数不够整张的不读")
    }

    // MARK: - 过渡的时间轴扣掉主线程卡住的那段(FrameStall,07 章决策 108)
    do {
        let f60 = 1.0 / 60, f120 = 1.0 / 120
        expectEqual(FrameStall.missedSeconds(gap: f60, frame: f60), 0, "卡顿: 正常一帧不算")
        expectEqual(FrameStall.missedSeconds(gap: 2 * f60, frame: f60), 0, "卡顿: 偶尔掉一帧不算")
        expectEqual(FrameStall.missedSeconds(gap: 2 * f120, frame: f120), 0,
                    "卡顿: 120Hz 屏降到 60Hz 跑不算 —— 算的话每一帧都是卡顿,过渡慢一半")
        expectEqual(FrameStall.missedSeconds(gap: 0.028, frame: f120), 0, "卡顿: 不到 30ms 的空档不算")
        expectEqual(abs(FrameStall.missedSeconds(gap: 0.072, frame: f60) - (0.072 - f60)) < 1e-12, true,
                    "卡顿: 卡了几帧,多出一帧的那段都扣掉")
        expectEqual(abs(FrameStall.missedSeconds(gap: 0.05, frame: f60) - (0.05 - f60)) < 1e-12, true,
                    "卡顿: 60Hz 屏上卡三帧(50ms)就算 —— 起步那一顿常常就这么长")
        expectEqual(abs(FrameStall.missedSeconds(gap: 0.04, frame: f120) - (0.04 - f120)) < 1e-12, true,
                    "卡顿: 120Hz 屏上 40ms 的空档算")
        expectEqual(FrameStall.missedSeconds(gap: 0.3, frame: f60), 0,
                    "卡顿: 长过 0.25 秒的空档不扣(窗口被盖住、系统睡眠),过渡照真实时间走")
        expectEqual(FrameStall.missedSeconds(gap: 0.072, frame: 0), 0, "卡顿: 帧长读不到时不扣")
    }

    // MARK: - 换句错开只带视口附近的行(LyricsLineStagger.reachRows,07 章决策 109)
    do {
        expectEqual(LyricsLineStagger.reachRows(viewportHeight: 800, fontSize: 48), 12,
                    "错开范围: 800pt 高、48pt 字 → 视口放得下 8 行,再加 4 行")
        expectEqual(LyricsLineStagger.reachRows(viewportHeight: 0, fontSize: 48), Int.max, "错开范围: 还没量出尺寸时全都带上")
        expectEqual(LyricsLineStagger.reachRows(viewportHeight: 800, fontSize: 0), Int.max, "错开范围: 字号读不到时全都带上")
        // 跳 3 行、用户滚开四分之一视口的最坏情况下,原来看着的行(锚点上面约 37%、下面约 63%)都还在范围里
        for (h, f) in [(800.0, 48.0), (1200.0, 30.0), (500.0, 60.0), (900.0, 16.0)] {
            let v = h / (LyricsLineStagger.minimumRowPitchEm * f)
            let worst = Double(LyricsLineStagger.maxStaggerJumpRows) + v * (0.63 + LyricsLineStagger.maxStaggerDriftFraction)
            expectEqual(worst <= Double(LyricsLineStagger.reachRows(viewportHeight: h, fontSize: f)), true,
                        "错开范围: \(Int(h))pt 高、\(Int(f))pt 字时原来看着的行都还在范围里")
        }
    }

    // MARK: - 系统判为看不见时算盖住(源码契约)
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let monitor = (try? String(contentsOf: root.appendingPathComponent("lyrimuse/UI/WindowCoverageMonitor.swift"),
                                   encoding: .utf8)) ?? ""
        expectEqual(monitor.isEmpty, false, "覆盖(契约): 读到源码")
        expectEqual(sourceBytes(monitor, contain: "guard window.isVisible, !window.isMiniaturized, WindowSurfaceState.occlusionVisible(window) else { return true }"), true,
                    "覆盖(契约): 没上屏 / 最小化 / 被遮住 / 屏幕锁着直接算盖住 —— 窗口一上屏就被整扇盖住时系统不发遮挡通知,宿主的初值停在「可见」")
    }

    // MARK: - 记的那块屏不在时借屏、回来时送回去
    do {
        let both: Set<String> = ["内建", "外接"], builtin: Set<String> = ["内建"]
        expectEqual(WindowScreenAffinity.onScreensChanged(savedScreenID: nil, connected: builtin, borrowing: false),
                    .keep, "借屏: 没存过位置不管")
        expectEqual(WindowScreenAffinity.onScreensChanged(savedScreenID: "外接", connected: both, borrowing: false),
                    .keep, "借屏: 记的屏接着、没在借屏 → 不动")
        expectEqual(WindowScreenAffinity.onScreensChanged(savedScreenID: "外接", connected: builtin, borrowing: false),
                    .startBorrowing, "借屏: 记的屏拔掉了 → 开始借屏,之后不写盘")
        expectEqual(WindowScreenAffinity.onScreensChanged(savedScreenID: "外接", connected: builtin, borrowing: true),
                    .keep, "借屏: 已经在借屏、屏还没回来 → 不动")
        expectEqual(WindowScreenAffinity.onScreensChanged(savedScreenID: "外接", connected: both, borrowing: true),
                    .returnHome, "借屏: 记的屏插回来了 → 送回去")
    }

    // MARK: - 窗口位置恢复
    do {
        let visible = CGRect(x: 0, y: 25, width: 1440, height: 875)
        expectEqual(WindowFrameFit.clamp(CGRect(x: 100, y: 100, width: 800, height: 600), into: visible),
                    CGRect(x: 100, y: 100, width: 800, height: 600), "窗口位置: 放得下就原样")
        expectEqual(WindowFrameFit.clamp(CGRect(x: 1200, y: 100, width: 800, height: 600), into: visible),
                    CGRect(x: 640, y: 100, width: 800, height: 600), "窗口位置: 右边挂出去 → 推回来贴右缘")
        expectEqual(WindowFrameFit.clamp(CGRect(x: -300, y: -50, width: 800, height: 600), into: visible),
                    CGRect(x: 0, y: 25, width: 800, height: 600), "窗口位置: 左下挂出去 → 贴左缘和可见区底")
        expectEqual(WindowFrameFit.clamp(CGRect(x: 0, y: 0, width: 3000, height: 2000), into: visible),
                    visible, "窗口位置: 比屏幕大(换了小屏)→ 先缩到放得下")
        let size = CGSize(width: 420, height: 250), minimum = CGSize(width: 300, height: 110)
        expectEqual(WindowFrameFit.miniSize(saved: nil, defaultSize: size, minimum: minimum, visible: nil), size,
                    "迷你尺寸: 没拖过用默认")
        expectEqual(WindowFrameFit.miniSize(saved: CGSize(width: 387, height: 359), defaultSize: size,
                                            minimum: minimum, visible: nil),
                    CGSize(width: 387, height: 359), "迷你尺寸: 拖过的尺寸优先")
        expectEqual(WindowFrameFit.miniSize(saved: CGSize(width: 0, height: 359), defaultSize: size,
                                            minimum: minimum, visible: nil), size,
                    "迷你尺寸: 存坏的尺寸(宽或高为 0)不认")
        expectEqual(WindowFrameFit.miniSize(saved: CGSize(width: 200, height: 80), defaultSize: size,
                                            minimum: minimum, visible: nil), minimum,
                    "迷你尺寸: 不小于下限")
        expectEqual(WindowFrameFit.miniSize(saved: CGSize(width: 900, height: 700), defaultSize: size,
                                            minimum: minimum, visible: CGSize(width: 800, height: 600)),
                    CGSize(width: 800, height: 600), "迷你尺寸: 不大于屏幕可见区")
        let retired = [CGSize(width: 420, height: 180)]
        expectEqual(WindowFrameFit.miniSize(saved: CGSize(width: 420, height: 180), defaultSize: size,
                                            minimum: minimum, visible: nil, retiredDefaults: retired), size,
                    "迷你尺寸: 存的是旧默认(只挪过窗、没拖过大小)→ 换成现在的默认")
        expectEqual(WindowFrameFit.miniSize(saved: CGSize(width: 420, height: 181), defaultSize: size,
                                            minimum: minimum, visible: nil, retiredDefaults: retired),
                    CGSize(width: 420, height: 181), "迷你尺寸: 跟旧默认差一点的是用户拖出来的,照用")
    }

    // MARK: - 文字色调
    do {
        typealias C = LyricsWindowTextColorMode
        expectEqual(C.auto.tone(hasArtworkBackground: true), .white, "文字色: 自动档 + 封面背景 → 白(老行为)")
        expectEqual(C.auto.tone(hasArtworkBackground: false), .systemPrimary, "文字色: 自动档 + 纯色背景 → 跟随系统(老行为)")
        expectEqual(C.light.tone(hasArtworkBackground: false), .white, "文字色: 浅色档钉死白,不看背景")
        expectEqual(C.dark.tone(hasArtworkBackground: true), .dark, "文字色: 深色档钉死深色,不看背景")
        expectEqual(C.custom.tone(hasArtworkBackground: true), .custom, "文字色: 自定义档用用户的颜色")
    }

    // MARK: - AM vibrancy 亮度档
    do {
        typealias V = AMVibrancy
        expectEqual(V.brightness(base: 0.85, backgroundBrightness: 0.3, backgroundSaturation: 0.6, minContrast: 0.25), 0.85,
                    "vibrancy: 暗背景对比度够,用基础档")
        expectEqual(r3(V.brightness(base: 0.85, backgroundBrightness: 0.7, backgroundSaturation: 0.6, minContrast: 0.25)), 0.95,
                    "vibrancy: 背景亮起来 → 提亮到背景 +0.25")
        expectEqual(r3(V.brightness(base: 0.85, backgroundBrightness: 0.75, backgroundSaturation: 0.9, minContrast: 0.25)), 0.97,
                    "vibrancy: 提亮封顶 0.97")
        expectEqual(r3(V.brightness(base: 0.85, backgroundBrightness: 0.9, backgroundSaturation: 0.2, minContrast: 0.25)), 0.58,
                    "vibrancy: 近白封面(又亮又淡)→ 唯一压暗分支,背景 −0.32")
        expectEqual(V.brightness(base: 0.85, backgroundBrightness: 0.9, backgroundSaturation: 0.2, minContrast: nil), 0.85,
                    "vibrancy: 不传最小对比度(控件类)→ 不调")
        expectEqual(V.brightness(base: 0.85, backgroundBrightness: 0, backgroundSaturation: 0.2, minContrast: 0.25), 0.85,
                    "vibrancy: 背景亮度未知(0)→ 不调")
    }

    // MARK: - Last.fm 喜欢:打在哪个写法上 / 编解码
    do {
        typealias L = LastfmLove
        let np = L.Target(artist: "寶石Gem", title: "执子之手")
        expectEqual(L.resolveTarget(localArtist: "宝石Gem", localTitle: "执子之手", nowPlaying: np, nowPlayingFresh: true),
                    np, "Last.fm 喜欢: nowplaying 新鲜且歌名对得上 → 用上送的写法")
        expectEqual(L.resolveTarget(localArtist: "宝石Gem", localTitle: " 执子之手 ", nowPlaying: L.Target(artist: "寶石Gem", title: "執子之手"),
                                    nowPlayingFresh: true),
                    L.Target(artist: "宝石Gem", title: "执子之手"),
                    "Last.fm 喜欢: 歌名对不上(繁简不同)→ 退回本机写法(已知边界)")
        expectEqual(L.resolveTarget(localArtist: "A", localTitle: "Song", nowPlaying: L.Target(artist: "B", title: "song"),
                                    nowPlayingFresh: false),
                    L.Target(artist: "A", title: "Song"), "Last.fm 喜欢: nowplaying 不新鲜(停播残影)→ 不用")
        expectEqual(L.resolveTarget(localArtist: "A", localTitle: "Song", nowPlaying: L.Target(artist: "", title: "Song"),
                                    nowPlayingFresh: true),
                    L.Target(artist: "A", title: "Song"), "Last.fm 喜欢: nowplaying 歌手为空 → 不用")
        expectEqual(L.resolveTarget(localArtist: "A", localTitle: "SONG ", nowPlaying: L.Target(artist: "A & B", title: "song"),
                                    nowPlayingFresh: true),
                    L.Target(artist: "A & B", title: "song"), "Last.fm 喜欢: 大小写 / 首尾空白不算差异")
        expectEqual(L.resolveTarget(localArtist: "", localTitle: "Song", nowPlaying: nil, nowPlayingFresh: false), nil,
                    "Last.fm 喜欢: 本机歌手为空 → 没有目标")
        expectEqual(L.formBody(["track": "夜曲+窃爱 (Live)", "artist": "A B", "method": "track.love"]),
                    "artist=A%20B&method=track.love&track=%E5%A4%9C%E6%9B%B2%2B%E7%AA%83%E7%88%B1%20%28Live%29",
                    "Last.fm 喜欢: 表单体键按字母序、+ 编成 %2B(不是空格)、不做读接口那种双重转义")
        expectEqual(L.parseUserLoved(["track": ["userloved": "1"]]), true, "Last.fm 喜欢: userloved \"1\"")
        expectEqual(L.parseUserLoved(["track": ["userloved": "0"]]), false, "Last.fm 喜欢: userloved \"0\"")
        expectEqual(L.parseUserLoved(["track": ["userloved": 1]]), true, "Last.fm 喜欢: 数字形态也认")
        expectEqual(L.parseUserLoved(["error": 6, "message": "Track not found"]), false,
                    "Last.fm 喜欢: error 6(没收录)算没喜欢")
        expectEqual(L.parseUserLoved(["error": 29]), nil, "Last.fm 喜欢: 其它错误 → 没读到")
        expectEqual(L.parseUserLoved(["track": ["name": "x"]]), nil, "Last.fm 喜欢: 缺字段 → 没读到")
        expectEqual(L.writeSucceeded([:]), true, "Last.fm 喜欢: 写成功是空对象")
        expectEqual(L.writeSucceeded(["error": 9, "message": "Invalid session key"]), false,
                    "Last.fm 喜欢: HTTP 200 带 error 也是失败")

        // 喜欢列表(最近记录每行的心)。
        expectEqual(L.lovedKey(artist: " Taylor Swift ", title: "Love Story"),
                    L.lovedKey(artist: "taylor swift", title: "LOVE STORY"), "喜欢列表: 大小写 / 首尾空白不算差异")
        expectEqual(L.lovedKey(artist: "A", title: "Song") != L.lovedKey(artist: "A", title: "Song (Live)"), true,
                    "喜欢列表: 版本后缀不同就是另一首")
        expectEqual(L.lovedKey(artist: "", title: "Song"), nil, "喜欢列表: 空歌手没有键")
        let page = L.parseLovedTracksPage(["lovedtracks": [
            "track": [["name": "Love Story", "artist": ["name": "Taylor Swift"]],
                      ["name": "", "artist": ["name": "X"]]],
            "@attr": ["totalPages": "3", "total": "2001"]]])
        expectEqual(page?.targets, [L.Target(artist: "Taylor Swift", title: "Love Story")],
                    "喜欢列表: 歌手读 artist.name,空歌名丢掉")
        expectEqual(page?.totalPages, 3, "喜欢列表: 总页数读 @attr.totalPages 字符串")
        expectEqual(L.parseLovedTracksPage(["lovedtracks": [
            "track": ["name": "Only", "artist": ["name": "One"]], "@attr": ["totalPages": "1"]]])?.targets,
                    [L.Target(artist: "One", title: "Only")], "喜欢列表: 只有一首时 track 是对象也认")
        expectEqual(L.parseLovedTracksPage(["lovedtracks": ["track": [], "@attr": ["totalPages": "0", "total": "0"]]])?.targets.isEmpty,
                    true, "喜欢列表: 一首都没有 → 空列表(不是没读到)")
        expectEqual(L.parseLovedTracksPage(["lovedtracks": ["track": [], "@attr": ["totalPages": "0"]]])?.totalPages, 1,
                    "喜欢列表: 总页数至少 1")
        expectEqual(L.parseLovedTracksPage(["error": 6, "message": "User not found"]) == nil, true,
                    "喜欢列表: API 错误 → 没读到")
        // 合并:拉取先于写落地发出 / 读接口还没跟上时,窗口内以本机为准。
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let m1 = L.mergeLoved(fetched: ["a\nx"], overrides: ["b\ny": .init(loved: true, at: t0)],
                              now: t0.addingTimeInterval(5), window: 600)
        expectEqual(m1.keys, ["a\nx", "b\ny"], "喜欢列表合并: 刚点的喜欢不被旧列表盖掉")
        let m2 = L.mergeLoved(fetched: ["a\nx"], overrides: ["a\nx": .init(loved: false, at: t0)],
                              now: t0.addingTimeInterval(5), window: 600)
        expectEqual(m2.keys.isEmpty, true, "喜欢列表合并: 刚取消的不被旧列表加回来")
        let m3 = L.mergeLoved(fetched: [], overrides: ["b\ny": .init(loved: true, at: t0)],
                              now: t0.addingTimeInterval(601), window: 600)
        expectEqual(m3.keys.isEmpty && m3.overrides.isEmpty, true, "喜欢列表合并: 过了窗口以服务端为准、本机记录丢掉")
        expectEqual(m1.overrides.count, 1, "喜欢列表合并: 窗口内的本机记录留着")
    }

    // MARK: - 进度外推(逐字填色 / 进度条 / 间奏点共用的时间基准)
    do {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func anchor(progress: Int = 10_000, rate: Double = 1, ts: Int? = nil, age: Int? = nil,
                    duration: Int = 200_000) -> ProgressAnchor {
            ProgressAnchor(durationMs: duration, progressMs: progress, rate: rate, progressTs: ts,
                           baseAgeMs: age, fetchedAt: t0)
        }
        expectEqual(anchor(age: 0).extrapolatedPositionMs(now: t0.addingTimeInterval(2)), 12_000,
                    "进度外推: 锚点年龄 + 本机走过的时间 × 倍速")
        expectEqual(anchor(age: 500).extrapolatedPositionMs(now: t0.addingTimeInterval(1)), 11_500,
                    "进度外推: 服务器给的锚点年龄要加上")
        expectEqual(anchor(rate: 2, age: 0).extrapolatedPositionMs(now: t0.addingTimeInterval(1)), 12_000,
                    "进度外推: 倍速 2")
        expectEqual(anchor(rate: 0, age: 0).extrapolatedPositionMs(now: t0.addingTimeInterval(5)), 10_000,
                    "进度外推: 暂停(倍速 0)不动")
        let tsMs = Int(t0.timeIntervalSince1970 * 1000)
        expectEqual(anchor(ts: tsMs).extrapolatedPositionMs(now: t0.addingTimeInterval(3)), 13_000,
                    "进度外推: 没有锚点年龄时退回服务器时间戳")
        expectEqual(anchor().extrapolatedPositionMs(now: t0.addingTimeInterval(3)), 10_000,
                    "进度外推: 年龄和时间戳都没有 → 不外推")
        expectEqual(anchor(age: 0).extrapolatedPositionMs(now: t0.addingTimeInterval(91)), 101_000,
                    "进度外推: 不限龄(锚点放了 91s 照常外推,不回跳)")
        expectEqual(anchor(age: 0).extrapolatedPositionMs(now: t0.addingTimeInterval(-2)), 10_000,
                    "进度外推: 本机时钟倒退(年龄为负)不往回走")
        expectEqual(anchor(progress: 199_000, age: 0).extrapolatedPositionMs(now: t0.addingTimeInterval(5)), 200_000,
                    "进度外推: 不超过曲长")
    }

    // ---- HDR 高亮(LyricsWindowHDR,07 章决策 165) ----
    do {
        typealias H = LyricsWindowHDR
        let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let boosted = H.boosted(white)
        let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let parts = (boosted.converted(to: linear, intent: .defaultIntent, options: nil)?.components ?? []).map { ($0 * 100).rounded() / 100 }
        expectEqual(parts, [H.gain, H.gain, H.gain, 1], "HDR 高亮: 三个通道一起乘倍数,透明度不动")
        expectEqual(H.exceedsStandardRange(white), false, "HDR 高亮: 普通白不算超过")
        expectEqual(H.exceedsStandardRange(boosted), true, "HDR 高亮: 提亮后的白超过普通白,那几层要声明扩展范围")
        expectEqual(H.boosted(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.4)).alpha, 0.4, "HDR 高亮: 透明度不跟着乘")
        expectEqual(H.exceedsStandardRange(H.boosted(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))), false,
                    "HDR 高亮: 深色乘了倍数还在普通范围里,不声明扩展范围(浅色背景上本来就不起作用)")
        let red = CGColor(srgbRed: 252.0 / 255, green: 60.0 / 255, blue: 68.0 / 255, alpha: 1)
        expectEqual(H.boosted(red) === red || H.boosted(red) == red, true,
                    "HDR 高亮: 带颜色的已唱色(自定义 / 跟随封面)不提亮,没有余量的屏幕上各通道截断会偏色")
        expectEqual(H.exceedsStandardRange(H.boosted(CGColor(srgbRed: 0.92, green: 0.92, blue: 0.95, alpha: 1))), true,
                    "HDR 高亮: 略带冷暖的浅灰白仍算不带颜色,照样提亮")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let rows = source("lyrimuse/UI/LyricsLayerListRow.swift")
        expectEqual(sourceBytes(rows, contain: "self.activeText = style.hdrHighlight ? LyricsWindowHDR.boosted(activeText) : activeText")
                    && sourceHas(rows, "if LyricsWindowHDR.exceedsStandardRange(plan.activeSung) {\n            for layer in [container, fill, gradient] { Self.allowExtendedRange(layer) }"),
                    true, "HDR 高亮: 只提亮当前行已唱那一端,颜色超过普通白的那几层才声明扩展范围")
        expectEqual(sourceHas(rows, "if #available(macOS 26.0, *) { preferHighDynamicRange(layer) }")
                    && sourceHas(rows, "@available(macOS 26.0, *)\n    @inline(never)\n    private static func preferHighDynamicRange(_ layer: CALayer) {\n        layer.preferredDynamicRange = .high"),
                    true, "HDR 高亮: macOS 26 才有的 CADynamicRange.high 只在不内联的函数里读,优化器提不到版本判断之前")
    }

    // ---- 歌词窗口审计的修复(07 章决策 167) ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let list = source("lyrimuse/UI/LyricsLayerList.swift")
        let dots = source("lyrimuse/UI/LyricsGapDots.swift")
        let playbackSource = source("LyrimuseCore/Local/LocalPlaybackSource.swift")
        expectEqual(sourceHas(playbackSource, "baseAgeMs: nil,\n            fetchedAt: now,\n            isFrozen: true)"), true,
                    "暂停回跳: 暂停通知冻住外推的那份锚点带上 isFrozen")
        expectEqual(sourceBytes(dots, contain: "fade.duration = remainingMs / 1000 / rate")
                    && sourceBytes(dots, contain: "size.duration = remainingMs / 1000 / rate")
                    && sourceBytes(dots, contain: "let predicted = at.posMs + (CACurrentMediaTime() - at.media) * 1000 * at.rate"),
                    true, "间奏三点: 动画时长和对表都按播放速率换算")
        expectEqual(sourceHas(dots, "deinit {\n        resyncTimer?.invalidate()"), true,
                    "间奏三点: 整棵视图直接释放(离屏渲染)时对表计时器也停")
        expectEqual(sourceHas(list, "guard old?.opacity != opacity || old?.blur != blur else {\n                depthTargets[i]?.hovered = hovered"),
                    true, "景深: 透明度、模糊都没变时也写回悬停标记,换句不误走悬停那条曲线")
        expectEqual(sourceBytes(list, contain: "CATransaction.setCompletionBlock { [weak layer] in")
                    && sourceBytes(list, contain: "layer.animation(forKey: Self.depthAnimationKey + \"filters.blur.inputRadius\") == nil"),
                    true, "景深: 模糊对焦到 0 收尾后摘掉滤镜,不再每帧走离屏")
    }

    // ---- 歌词窗口第三轮审计的修复(07 章决策 179) ----
    do {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        let list = source("lyrimuse/UI/LyricsLayerList.swift")
        let menu = source("lyrimuse/UI/LyricsMoreMenuModel.swift")
        expectEqual(ProgressFillGeometry.tweens(from: 0.5, to: 0.5 + 1000.0 / 200_000, durationMs: 200_000), true, "进度条补间: 每秒一档照常补间")
        expectEqual(ProgressFillGeometry.tweens(from: 0.99, to: 0, durationMs: 200_000), false, "进度条补间: 换歌从末尾回到开头直接到位")
        expectEqual(ProgressFillGeometry.tweens(from: 0.2, to: 0.5, durationMs: 200_000), false, "进度条补间: 跳转直接到位")
        expectEqual(ProgressFillGeometry.tweens(from: 0.2, to: 0.2, durationMs: 0), false, "进度条补间: 没有时长不补间")

        expectEqual(sourceBody("static func openCatalogPage", in: menu).components(separatedBy: "NSSound.beep()").count - 1, 2,
                    "前往专辑 / 歌手: 搜不到、换算不出链接都响一声")

        expectEqual(sourceHas(list, "if NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber { updateHover(at:"),
                    true, "图层列表: 滚动时重判悬停只在指针下面最上层是这扇窗时")
        expectEqual(sourceBytes(list, contain: "language: songwriters.isEmpty ? \"\" : L10n.current"),
                    true, "图层列表: 有创作者那一行时建表键带界面语言,切语言当场重画")
        expectEqual(sourceHas(list, "if force { pendingRepositionWhileHidden = false")
                    && sourceHas(list, "pendingRepositionWhileHidden = false relayout(next, transition: transitionStyle("),
                    true, "图层列表: 恢复可见那一拍已经滚回当前行时清掉隐藏期标记")
    }

    checkStageLyricsWindow()
    checkStageUntimedPage()
    checkWebLyricsFollowsWindowStyle()
    runLyricShareContracts()
}

/// 网页歌词副屏的样式改跟歌词窗口(歌词舞台)的设置走;旧窗口留给它的几项外观设置退役(源码契约)。
private func checkWebLyricsFollowsWindowStyle() {
    print("\n== 网页歌词副屏跟歌词窗口的样式 ==")
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ path: String) -> String { (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    let proxy = source("lyrimuse/WebLyrics/WindowPlayback.swift")
    let screen = source("lyrimuse/WebLyrics/WebLyricsScreen.swift")
    let settings = source("lyrimuse/Settings/AppSettings.swift")
    let portability = source("lyrimuse/Settings/ConfigPortability.swift")
    expectEqual(sourceHas(proxy, "s.$lyricsWindowDynamicBackground.map { $0 ? LyricsWindowBackgroundMode.artwork : .solid }.removeDuplicates()")
                && sourceHas(proxy, "s.$lyricsWindowFontScalePercent.map(Self.fontScale(percent:)).removeDuplicates()")
                && sourceHas(proxy, "s.$lyricsWindowFontFamily.removeDuplicates()")
                && sourceHas(proxy, "s.$lyricsWindowLyricsAlignment.removeDuplicates()")
                && sourceHas(proxy, "s.$showTranslation.removeDuplicates()") && sourceHas(proxy, "s.$showRomanization.removeDuplicates()"),
                true, "网页歌词样式: 动态背景、字号倍数、字体、对齐、译文、读音都跟歌词窗口那一份")
    expectEqual(sourceHas(screen, "return (LyricsWindowTypography.listFontSize(columnWidth: column, viewportHeight: height) * playback.fontScale).rounded()"),
                true, "网页歌词样式: 字号倍数乘在副屏按栏宽算出的字号上")
    let retired = ["lyricsWindowBackgroundMode", "lyricsWindowBackgroundColorHex", "lyricsWindowBackgroundColorEndHex",
                   "lyricsWindowGradientDirection", "lyricsWindowControlScalePercent", "lyricsWindowTextColorMode",
                   "lyricsWindowTextColorHex"]
    expectEqual(retired.filter { settings.contains("var \($0):") || proxy.contains("s.$\($0)") }, [],
                "网页歌词样式: 旧窗口那几项外观设置不再有属性、副屏也不读")
    expectEqual(retired.filter { !portability.contains("\"np:\($0)\",") }, [], "网页歌词样式: 那几个键登记成死键,启动时清掉")
}

/// 没有时间轴的歌词(纯文本兜底、TTML timing="None")在歌词舞台里:静态整页、末尾小字;悬浮歌词那边的取舍。
@MainActor
private func checkStageUntimedPage() {
    print("\n== 歌词窗口:没有时间轴的整页、末尾创作者 ==")
    // ---- 纯文本 → 整页文档 ----
    let page = StageLegacyBridge.plainDocument("\n  first line  \r\nsecond line\n\n \nthird line\n", songwriters: ["A", "B"])
    expectEqual(page?.lines.map(\.text), ["first line", "second line", "third line"], "纯文本整页: 一行原文一行,去掉首尾空白,空行不成行")
    expectEqual(page?.lines.map(\.startsStanza), [false, false, true], "纯文本整页: 空行记成下一行「新的一段」,开头的空行不算")
    expectEqual(page.map { $0.timing == .none && $0.lines.allSatisfy { $0.lineSynced && $0.beginMs == 0 && $0.endMs == 0 } }, true,
                "纯文本整页: timing = .none,行的时间都是 0(不跟播放)")
    expectEqual(page?.songwriters, ["A", "B"], "纯文本整页: 创作者名单原样带上")
    expectEqual(StageLegacyBridge.plainDocument(" \n\t\n") == nil && StageLegacyBridge.plainDocument("") == nil, true,
                "纯文本整页: 全是空白时没有文档")
    let ttml = try? StageTTMLParser.parse(#"<tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="None"><body><div><p>Line one</p><p>Line two</p></div><div><p>Line three</p></div></body></tt>"#)
    expectEqual(ttml?.timing, StageDocument.Timing.none, "TTML timing=\"None\" 解成没有时间轴的文档")
    expectEqual(ttml?.lines.map(\.text), ["Line one", "Line two", "Line three"], "TTML timing=\"None\": 不带时间的 <p> 也收,按文档顺序")
    expectEqual(ttml?.lines.map(\.startsStanza), [false, false, true], "TTML timing=\"None\": 第二个 <div> 起每段第一行是「新的一段」")
    let timedTTML = try? StageTTMLParser.parse(#"<tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1.0s" end="2.0s">Timed</p><p>Untimed</p></div></body></tt>"#)
    expectEqual(timedTTML?.lines.map(\.text), ["Timed"], "有时间轴的 TTML 里不带时间的 <p> 照旧不收")
    if let page {
        let timeline = StageTimeline(document: page)
        _ = timeline.activeLines(at: 0)
        _ = timeline.focus(at: 0, scrollTime: 0)
        expectEqual(timeline.interludes.isEmpty, true, "整页文档建时间线不出间奏点(舞台整页模式不看时间线,这里只钉它不出怪东西)")
    }

    // ---- 整页怎么排、怎么滚(StageStaticPage) ----
    let laid = StageStaticPage.layout(heights: [10, 10, 10], startsStanza: [false, false, true], spacing: 5, stanzaGap: 8, top: 20,
                                      footerHeight: 0)
    expectEqual(laid.lineY, [20, 35, 58], "整页排版: 从 top 开始,行距 5,新的一段多空 8")
    expectEqual(laid.bottom == 68 && laid.footerY == 68, true, "整页排版: 没有小字时底边是最后一行的底")
    let withFooter = StageStaticPage.layout(heights: [10, 10], startsStanza: [true, false], spacing: 5, stanzaGap: 8, top: 0,
                                            footerHeight: 6)
    expectEqual([withFooter.lineY, [withFooter.footerY, withFooter.bottom]], [[0, 15], [30, 36]],
                "整页排版: 第一行前的「新的一段」不空;小字跟最后一行隔一个行距")
    expectEqual([StageStaticPage.clampedOffset(-200, bottom: 300, viewportHeight: 600),
                 StageStaticPage.clampedOffset(40, bottom: 1000, viewportHeight: 600),
                 StageStaticPage.clampedOffset(-1000, bottom: 1000, viewportHeight: 600),
                 StageStaticPage.clampedOffset(-100, bottom: 1000, viewportHeight: 600),
                 StageStaticPage.clampedOffset(.nan, bottom: 1000, viewportHeight: 600)],
                [0, 0, -550, -100, 0],
                "整页滚动: 不够一屏不动;不往下拖出顶;往上最多滚到底边停在视口 3/4;停在哪儿就是哪儿(不弹回)")
    let w = StageSurfaceParameters.window
    expectEqual(w.staticFontScale < 1 && w.staticWeightSteps > 0 && w.staticTextAlpha > 0.5 && w.staticTextAlpha <= 1
                && w.footerFontScale < w.staticFontScale && w.footerTextAlpha < w.staticTextAlpha, true,
                "整页参数: 比跟唱小一号、细几档,小字比正文再小再淡")

    // ---- 接线(源码契约) ----
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ path: String) -> String { (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    let scene = source("lyrimuse/LyricsStage/StageListScene.swift")
    let live = source("lyrimuse/LyricsStage/StageSource.swift")
    let controller = source("lyrimuse/LyricsStage/StageLyricsWindowController.swift")
    let floating = source("lyrimuse/LyricsStage/FloatingLyricsSource.swift")
    let floatingController = source("lyrimuse/LyricsStage/FloatingLyricsController.swift")
    expectEqual(sourceHas(scene, "private var isStatic: Bool { document.timing == .none }")
                && sourceHas(scene, "if isStatic {\nupdateStatic()\nreturn\n}")
                && sourceHas(scene, "guard !isStatic else { return nil }"), true,
                "整页(契约): 舞台认出 .none 走静态整页,点了不跳、不出悬停")
    expectEqual(sourceHas(scene, "node.place(x: columnX, y: CGFloat(page.lineY[i] + offset), scale: 1, opacity: params.staticTextAlpha, blur: 0)")
                && sourceHas(scene, "let input = StageLineFrameInput(timeMs: 0, selection: 0,"), true,
                "整页(契约): 整页不看时间、不分选中、不糊,一个不透明度")
    expectEqual(sourceHas(scene, "if isStatic {\nuserScrollOffset = CGFloat(StageStaticPage.clampedOffset(")
                && !sourceHas(sourceBody("private func updateStatic() {", in: scene), "isUserScrolling"), true,
                "整页(契约): 手动滚动夹在整页范围里,不弹回跟随")
    expectEqual(scene.contains("L10n.t(\"创作者：\")") && scene.contains("L10n.t(\"、\")")
                && scene.contains("L10n.t(\"此歌词无时间戳，无法随播放高亮或自动滚动\")")
                && sourceHas(scene, "placeFooter(y: CGFloat(states[last].y.value + offset) + states[last].height + spacing)"), true,
                "末尾小字(契约): 创作者名单跟网页歌词同一组词条,跟在最后一行下面一起滚;整页再加一句没有时间轴")
    expectEqual(sourceHas(live, "if lines.isEmpty, includesPageExtras, let page = StageLegacyBridge.plainDocument(latestPlainLyrics) {")
                && sourceHas(live, "if !self.includesPageExtras { doc.songwriters = [] } else if doc.songwriters.isEmpty { doc.songwriters = songwriters }"),
                true, "数据源(契约): 只有纯文本时交整页;名单 TTML 自带的优先、没有用引擎那份")
    expectEqual(sourceHas(controller, "blanksDuringBreaks: true,\nincludesPageExtras: true)")
                && sourceHas(controller, "let hasLines = !c.allLines.isEmpty || !c.currentTrackPlainLyrics.isEmpty"), true,
                "歌词窗口(契约): 窗口要整页那两样;只有纯文本时不写「暂无歌词」")
    expectEqual(floatingController.contains("includesPageExtras") || floating.contains("plainDocument"), false,
                "悬浮歌词(契约): 不拿纯文本当歌词摆(没有「正在唱的那一句」)")
    expectEqual(sourceHas(floating, "case .noLyrics: text = p.currentTrackPlainLyrics.isEmpty ? L10n.t(\"暂无歌词\") : L10n.t(\"纯文本（无时间戳）\")"),
                true, "悬浮歌词(契约): 只有纯文本时那句状态说「纯文本(无时间戳)」,不说暂无歌词")
}

/// 歌词窗口(歌词舞台):设置怎么叠到参数表上、设置页预览的示例歌词、窗口控制器的接线,以及旧窗口退役干净。
@MainActor
private func checkStageLyricsWindow() {
    print("\n== 歌词窗口(歌词舞台) ==")
    // ---- 设置 → 参数表(LyricsWindowStyle) ----
    let base = StageSurfaceParameters.window
    let plain = LyricsWindowStyle().applied(to: base)
    expectEqual([plain.fontSizeWidthFactor, plain.minFontSize, plain.maxFontSize, plain.paragraphSpacing, plain.translationSpacing],
                [base.fontSizeWidthFactor, base.minFontSize, base.maxFontSize, base.paragraphSpacing, base.translationSpacing],
                "歌词窗口设置: 默认值(100%、1×)不改参数表的字号规则和间距")
    expectEqual(plain.lineTextAlignment == .start && plain.lineBlurEnabled && plain.showTranslation && plain.showTransliteration
                && plain.fontFamily == base.fontFamily && plain.fontWeight == "bold", true,
                "歌词窗口设置: 默认居左、景深开、译文读音开、系统字体加粗")
    let big = LyricsWindowStyle(fontScalePercent: 150, lineSpacing: 1.5, alignment: .center, fontFamily: " PingFang SC ",
                                fontWeight: .medium, showTranslation: false, showTransliteration: false, depthBlur: false).applied(to: base)
    expectEqual(r3(big.fontSizeWidthFactor) == r3(base.fontSizeWidthFactor * 1.5) && big.minFontSize == base.minFontSize * 1.5
                && big.maxFontSize == base.maxFontSize * 1.5, true, "歌词窗口设置: 字号倍数乘在栏宽系数和上下限上")
    expectEqual(r3(big.paragraphSpacing) == r3(base.paragraphSpacing * 1.5) && r3(big.translationSpacing) == r3(base.translationSpacing * 1.5),
                true, "歌词窗口设置: 行距倍数乘在行间距和译文间距上")
    expectEqual(big.lineTextAlignment == .center && big.fontFamily == "PingFang SC" && big.fontWeight == "medium"
                && !big.showTranslation && !big.showTransliteration && !big.lineBlurEnabled, true,
                "歌词窗口设置: 对齐、字体(去掉首尾空白)、粗细、译文、读音、景深照设置替换")
    let wild = LyricsWindowStyle(fontScalePercent: 900, lineSpacing: .nan, alignment: .end).applied(to: base)
    expectEqual(wild.maxFontSize == base.maxFontSize * LyricsWindowStyle.fontScaleRange.upperBound / 100
                && wild.paragraphSpacing == base.paragraphSpacing && wild.lineTextAlignment == .start, true,
                "歌词窗口设置: 越界的字号夹回范围、非有限数按 1×、只认居左 / 居中")
    var noBlurBase = base
    noBlurBase.lineBlurEnabled = false
    expectEqual(LyricsWindowStyle(depthBlur: true).applied(to: noBlurBase).lineBlurEnabled, false,
                "歌词窗口设置: 调参文件关了景深,设置里开着也不开")
    // ---- 背景(LyricsWindowBackdropStyle) ----
    let backdrop = StageBackdropParameters.macOS
    expectEqual(r3(LyricsWindowBackdropStyle().applied(to: backdrop).blackScrimAlpha), r3(backdrop.blackScrimAlpha),
                "歌词窗口背景: 亮度 100% 不改压黑")
    let bright = LyricsWindowBackdropStyle(brightnessPercent: 140).applied(to: backdrop).blackScrimAlpha
    let dim = LyricsWindowBackdropStyle(brightnessPercent: 60).applied(to: backdrop).blackScrimAlpha
    expectEqual(r3(1 - bright) == r3((1 - backdrop.blackScrimAlpha) * 1.4) && r3(1 - dim) == r3((1 - backdrop.blackScrimAlpha) * 0.6),
                true, "歌词窗口背景: 亮度按「压黑之后剩下多少」缩放")
    expectEqual(LyricsWindowBackdropStyle(brightnessPercent: 1000).applied(to: backdrop).blackScrimAlpha == bright
                && LyricsWindowBackdropStyle(brightnessPercent: -5).applied(to: backdrop).blackScrimAlpha == dim, true,
                "歌词窗口背景: 亮度夹在 60%–140%")
    // ---- 设置页预览的示例歌词 ----
    let sample = LyricsWindowPreviewSample.document([
        .init(agent: "v1", text: "Sample line one", translation: "示例译文"),
        .init(agent: "v2", text: "第二位演唱者", translation: "Translation", background: "echo"),
        .init(agent: "v1", text: "Third line here", translation: "译文", transliteration: "romaji"),
    ])
    expectEqual(sample.lines.count == 3 && StageDuet.sides(for: sample).isDuet, true, "预览示例: 两位演唱者轮唱,按对唱分边")
    expectEqual(sample.lines.allSatisfy { $0.translation != nil } && sample.hasTransliteration
                && sample.lines[1].background.map(\.text).joined() == "(echo)", true, "预览示例: 每句带译文,一句带读音,一句带背景人声(带括号)")
    expectEqual(sample.lines[1].main.count == 6 && sample.lines[0].main.count == 3 && sample.lines[0].main[0].spaceAfter
                && !sample.lines[1].main[0].spaceAfter, true, "预览示例: 有空格按词分、没空格按字分")
    let times = sample.lines.flatMap { $0.main.map(\.beginMs) }
    expectEqual(zip(times, times.dropFirst()).allSatisfy { $0 < $1 } && (sample.durationMs ?? 0) > (sample.lines.last?.endMs ?? .max),
                true, "预览示例: 音节时间单调,一遍的长度盖过最后一句")

    // ---- 窗口控制器的接线、旧窗口退役(源码契约) ----
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ path: String) -> String { (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? "" }
    let controller = source("lyrimuse/LyricsStage/StageLyricsWindowController.swift")
    let host = source("lyrimuse/LyricsStage/StageHostView.swift")
    let scene = source("lyrimuse/LyricsStage/StageListScene.swift")
    let app = source("lyrimuse/App.swift")
    let sceneActions = source("lyrimuse/MenuBar/MenuBarSceneActions.swift")
    let portability = source("lyrimuse/Settings/ConfigPortability.swift")
    let settingsView = source("lyrimuse/SettingsView.swift")
    expectEqual(controller.isEmpty || host.isEmpty || scene.isEmpty || app.isEmpty, false, "歌词窗口(契约): 读到源码")
    expectEqual(app.contains("id: \"lyrics-window\""), false, "歌词窗口(契约): 不再是 SwiftUI 场景")
    expectEqual(sourceHas(sceneActions, "AppActions.shared.openLyricsWindow = { StageLyricsWindowController.shared.open() }"), true,
                "歌词窗口(契约): 菜单、快捷键、深链、Dock 都开歌词舞台那扇窗")
    expectEqual(sourceHas(controller, "private static let frameKey = \"np:lyricsWindowFrame\"")
                && sourceHas(controller, "private static let screenKey = \"np:lyricsWindowScreenID\"")
                && sourceHas(controller, "static let openKey = \"np:lyricsWindowOpen\""), true,
                "歌词窗口(契约): 位置尺寸、开着没有沿用旧窗口的键(换引擎后用户的窗口位置照旧)")
    expectEqual(sourceHas(controller, "if !AppExit.isTerminating { UserDefaults.standard.set(false, forKey: LyricsWindowSession.openKey) }"), true,
                "歌词窗口(契约): 退出 App 途中的关窗不算用户关的,下次启动照样重开")
    expectEqual(sourceHas(controller, "window.collectionBehavior = [.fullScreenPrimary]")
                && sourceHas(source("lyrimuse/LyricsStage/LyricsStageWindow.swift"), "override func cancelOperation(_ sender: Any?) {\nif styleMask.contains(.fullScreen) {"),
                true, "歌词窗口(契约): 能进原生全屏,Esc 退出全屏")
    expectEqual(sourceHas(controller, "guard !isFullScreen, !isFullScreenTransition else { return }")
                && sourceHas(controller, "guard let window, window.isVisible, !isFullScreen, !isFullScreenTransition,"), true,
                "歌词窗口(契约): 全屏(含进出过渡)时不记位置、不对屏幕的账")
    expectEqual(sourceHas(controller, "AuxiliaryWindowActivation.windowDidAppear(Self.identifier)")
                && sourceHas(controller, "AuxiliaryWindowActivation.windowDidDisappear(Self.identifier)"), true,
                "歌词窗口(契约): 辅助窗口记账一开一关成对")
    expectEqual(sourceHas(controller, "let target = max(0, line.beginMs - PlaybackCoordinator.shared.currentLyricsOffsetMs)")
                && sourceHas(host, "override var mouseDownCanMoveWindow: Bool { kind != .window }")
                && sourceHas(host, "window?.performDrag(with: press)") && sourceHas(scene, "func lineIndex(at point: CGPoint) -> Int? {"),
                true, "歌词窗口(契约): 点一句跳到那一句(减掉歌词偏移),拖着照样挪窗口")
    // 悬停(AM `highlightLabelAlpha`,审计第 37 条):场景给悬停那一行整行 `highlightLabelAlpha`、不糊;窗口非当前行的字本身不压暗,
    // 所以那一行全亮(18-am-parity-visuals.md)。
    let hoveredLook = StageSurfaceParameters.window.look(for: StageLineState(role: .deselected, distance: 3), highlighted: true)
    expectEqual(sourceHas(scene, "if isHovered {\nlook.opacity = params.highlightLabelAlpha\nlook.blurEm = 0\n}")
                && hoveredLook.opacity == 1 && hoveredLook.blurEm == 0 && StageSurfaceParameters.window.deselectedTextAlpha == 1, true,
                "歌词窗口(契约): 悬停那一行清晰、不透明")
    expectEqual(sourceHas(settingsView, "case .lyricsWindow:") && sourceHas(settingsView, "LyricsWindowSettingsSection()"), true,
                "歌词窗口(契约): 设置页那一段是歌词舞台的设置")
    for retired in ["np:lyricsWindowMiniMode", "np:lyricsWindowMiniSize", "np:lyricsWindowLyricsKaraoke", "np:lyricsWindowHDRHighlight",
                    "np:spotifyCanvasEnabled", "KeyboardShortcuts_toggleLyricsWindowMiniHotkey", "settings:lyricsWindowPreviewMini"] {
        expectEqual(portability.contains("\"\(retired)\","), true, "歌词窗口退役: 旧键 \(retired) 登记为死键,启动时清掉")
    }
    let fm = FileManager.default
    for gone in ["lyrimuse/UI/LyricsWindowView.swift", "lyrimuse/UI/LyricsMiniPanel.swift", "lyrimuse/UI/LyricsWindowFormMorph.swift",
                 "lyrimuse/UI/LyricsWindowPreviewStage.swift", "lyrimuse/UI/LyricsWindowChromeFade.swift", "lyrimuse/SpotifyCanvasStore.swift"] {
        expectEqual(fm.fileExists(atPath: root.appendingPathComponent(gone).path), false, "歌词窗口退役: \(gone) 已删")
    }
}
