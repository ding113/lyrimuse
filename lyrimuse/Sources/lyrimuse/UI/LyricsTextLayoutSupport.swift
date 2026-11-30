import LyrimuseCore
import SwiftUI

// 几处歌词界面共用的排版件(原来写在旧悬浮歌词 `LyricsOverlayView.swift` 里,旧悬浮歌词退役时挪到这里):
// 逐字换行布局 `WrapLayout` 和它的文字矩形旁路、歌词描边(OBS 输出、主题卡片、逐字行用)、「长句处理」两个排版件、
// 行宽预算用的卡片内边距常量。新悬浮歌词走歌词舞台(`LyricsStage/`),不用这些。

/// 「悬浮歌词样式」那套宽度(`AppSettings.overlayWidth`,现在只给 OBS 输出和它的断句预算用)的区间和步长。
/// 原来的真源是旧悬浮歌词的编辑台(`OverlayEditorStage.widthRange`),编辑台随旧悬浮歌词退役,区间原样挪到这里。
enum OverlayStyleWidth {
    static let range: ClosedRange<Double> = 300 ... 1400
    static let step: Double = 2

    /// 先夹进区间再量化到步长(两端都是步长的整数倍,量化不会把值顶出界)。
    static func snapped(_ raw: Double) -> Double {
        let clamped = min(max(raw, range.lowerBound), range.upperBound)
        return (clamped / step).rounded() * step
    }
}

/// 悬浮歌词卡片的尺寸常量。放在非泛型类型上,卡片外的代码(LineLayoutBudgets)也能引用。
enum OverlayMetrics {
    /// lyricsCard 的水平内边距。算可用宽度要减掉它。
    static let cardHorizontalPadding: CGFloat = 20
    /// lyricsCard 的上下内边距。上边比下边少:第一行的行框在字顶上方自带一截空白(ascender 高过字形),
    /// 两边给一样多时上沿看起来比下沿空。那截空白别靠压行高去省,高过汉字的字形会被裁。见 04 章决策 46。
    static let cardTopPadding: CGFloat = 4
    static let cardBottomPadding: CGFloat = 8
}

// 悬浮窗背景透明、文字直接叠在桌面内容上,颜色/内容对不上时容易糊在一起——加一圈描边
// 提高辨识度,是字幕类悬浮显示的常见做法。
//
// 描边参考 katagaki/DJDX(View Modifiers/TextStroke.swift)的做法:content 先
// .blur(radius:) 让字形轮廓往外"胀"开一圈,Canvas 里用 .addFilter(.colorMatrix)
// 把这层模糊的 alpha 通道拉成实心、外沿只留一像素过渡(见 `LyricsTextStrokeMetrics.alphaRamp`),拿这个剪影当 mask 盖一层纯色矩形垫在原始文字
// (不模糊、保留自己的渐变/颜色)下面当描边。这个技术只需要文字的"形状"(alpha 通道),
// 不关心文字本身画的是纯色还是渐变,所以能像阴影一样整体套在 mainLine 外面一次搞定,
// 不需要对每个字分别处理;开销是固定的"整体渲染一遍 + 一次模糊 + 一次透明度拉伸",不随描边
// 粗细变化。备选的"N 个方向各偏移一份内容再叠加"写法更简单,但每多一个方向就多渲染一份
// 完整内容,用在这里(mainLine 是 60fps 逐字填色的热路径)会造成 N 倍重复开销,故未采用。
// maskSource(性能审计落地):剪影 mask 的自定义静态源,nil = 直接用 content
// 本身。静态文本(罗马音/译文/占位符/整行高亮)的 content 本来就不逐帧变,自身当 symbol
// 没有任何浪费;但逐字填色路径的 content 里活跃词的渐变每 tick 都在变 —— content 值一变
// Canvas symbol 就失效,整行位图被二次合成并重跑高斯模糊 + 透明度拉伸,而 mask 只
// 消费 alpha 剪影,剪影在一行存续期内根本不变。那条路径改传一份同排版的纯色副本,
// 描边层就只随换行/字体/宽度变化重建。
/// 歌词描边的外沿参数。换行模式(`OptionalTextStroke`,SwiftUI)和滚动模式
/// (`OverlayScrollingLyricRow`,位图)两条渲染路都读这一份 —— 两边算法相同(剪影模糊后
/// 按透明度拉成实心轮廓),粗细都取 `OverlayTextStrokeWidth` 的同一档,否则两种模式的描边粗细不一样。
enum LyricsTextStrokeMetrics {
    /// 描边外沿 = 模糊剪影透明度 1% 的等值线,在直边上离字边 2.326σ。
    private static let edgeSigmas = 2.326

    /// 模糊剪影的透明度在 `lo...hi` 之间线性拉到 0...1,低于 lo 全透、高于 hi 实心。`width` 是这一档的 σ(点)。
    /// 区间按直边算:以外沿等值线为中心、横跨一个设备像素,所以描边粗细不随比例变,
    /// 外沿有一像素的过渡。别改回单一硬阈值:外沿二值化,1x 屏上是一格一格的锯齿。
    static func alphaRamp(width: CGFloat, scale: CGFloat) -> (lo: Double, hi: Double) {
        let half = Double(0.5 / (width * max(scale, 1)))
        func tail(_ x: Double) -> Double { 0.5 * erfc(x / 2.0.squareRoot()) }
        return (tail(edgeSigmas + half), tail(edgeSigmas - half))
    }
}

private struct OptionalTextStroke<MaskSource: View>: ViewModifier {
    let enabled: Bool
    let color: Color
    let maskSource: MaskSource?
    /// 剪影模糊半径 σ(点),取 `OverlayTextStrokeWidth.points`,跟图层那条同一档。
    private let width: CGFloat
    private let symbolID = "np-lyrics-stroke"
    @Environment(\.displayScale) private var displayScale

    init(enabled: Bool, width: OverlayTextStrokeWidth, color: Color, maskSource: MaskSource?) {
        self.enabled = enabled
        self.width = width.points
        self.color = color
        self.maskSource = maskSource
    }

    func body(content: Content) -> some View {
        if enabled {
            content
                // 模糊会让内容的可见范围往外"胀"出原本的 frame,这里预留出对应的空间,
                // 不然 Canvas 会把胀出来的部分裁掉,描边看起来缺一圈。描边通常只有一两个
                // 点粗,这圈额外留白很小,不会明显改变歌词行之间的间距。
                .padding(width * 2)
                .background(
                    Rectangle()
                        .foregroundStyle(color)
                        .mask {
                            // 浮点画布:外沿那段透明度只有百分之几,8 位存储只剩几级,过渡又成台阶。
                            Canvas(colorMode: .linear) { context, size in
                                context.addFilter(.colorMatrix(Self.alphaRampMatrix(width: width, scale: displayScale)))
                                context.drawLayer { ctx in
                                    if let resolved = context.resolveSymbol(id: symbolID) {
                                        ctx.draw(resolved, at: CGPoint(x: size.width / 2, y: size.height / 2))
                                    }
                                }
                            } symbols: {
                                // 这里的 .padding 必须跟上面 content 那道**一模一样**。
                                //
                                // Canvas 把剪影按居中绘制,只有"剪影与 content 在 canvas 里
                                // 占据同一块矩形"时才逐点对齐。content 是 `.padding(width*2)`
                                // 之后才被 background 包住的,所以 canvas 的尺寸 = 正文 + 这圈
                                // padding;而 symbols 拿到的提议宽度是 canvas 的**整宽**。
                                //
                                // 对普通 Text 无所谓 —— 它按自然宽度收缩,剪影比 canvas 窄一圈
                                // padding,居中绘制正好补回来。但逐字行是 WrapLayout,它**撑满
                                // 被提议的宽度**:content 撑满的是 padding 内的宽度、剪影撑满的
                                // 是 canvas 整宽,两者相差正好一圈 padding。
                                //
                                // 居中对齐时(非对唱歌)两边各差一半、正好抵消,看不出来;一旦
                                // 按 leading/trailing 靠边(对唱歌的左右声部),文字就分别贴在
                                // 各自矩形的边上 —— 偏移 width*2,比描边本身还宽,
                                // 于是整圈描边甩到一侧。
                                symbolSource(content: content)
                                    .padding(width * 2)
                                    .tag(symbolID)
                                    .blur(radius: width)
                            }
                        }
                )
        } else {
            content
        }
    }

    /// 只看 alpha 的 mask:透明度按 `LyricsTextStrokeMetrics.alphaRamp` 线性拉伸。
    private static func alphaRampMatrix(width: CGFloat, scale: CGFloat) -> ColorMatrix {
        let ramp = LyricsTextStrokeMetrics.alphaRamp(width: width, scale: scale)
        let k = 1 / (ramp.hi - ramp.lo)
        var m = ColorMatrix()
        m.a4 = Float(k)
        m.a5 = Float(-ramp.lo * k)
        return m
    }

    // 剪影源:有静态副本用副本,没有就用 content 本身。副本跟 content 同排版同字体,
    // 自然尺寸一致,Canvas 居中绘制后跟被描边的内容逐点对齐。
    @ViewBuilder
    private func symbolSource(content: Content) -> some View {
        if let maskSource {
            maskSource
        } else {
            content
        }
    }
}

// internal(而不是 private):设置页顶部的实时预览要用同一个描边实现渲染同一段歌词 ——
// 预览和真窗口各写一份描边最终一定会漂,而描边是这一页最难凭想象判断效果的一项。
extension View {
    func lyricsTextStroke(_ enabled: Bool, width: OverlayTextStrokeWidth, color: Color) -> some View {
        modifier(OptionalTextStroke<EmptyView>(enabled: enabled, width: width, color: color, maskSource: nil))
    }

    /// 带静态剪影源的版本,给逐字填色这类 content 逐帧变化的热路径用 —— 见
    /// OptionalTextStroke 顶部 maskSource 的注释。
    func lyricsTextStroke<M: View>(
        _ enabled: Bool, width: OverlayTextStrokeWidth, color: Color, @ViewBuilder maskSource: () -> M
    ) -> some View {
        modifier(OptionalTextStroke(enabled: enabled, width: width, color: color, maskSource: maskSource()))
    }
}

/// WrapLayout 排完之后文字**真正占据**的那块矩形,相对它自己 bounds 的原点。
///
/// 为什么要它、为什么是引用类型:「鼠标划过歌词才让开」需要知道文字的真实范围,而
/// WrapLayout 的布局尺寸是**撑满整宽**的(对唱左右对齐要靠这个)。Layout 协议里没法写
/// PreferenceKey,而给逐字行的每个字挂 GeometryReader 会把几何依赖拖进 60fps 填色热路径
/// (同类的坑见 07 章决策 0)。所以走一个纯引用的旁路:布局阶段写进来,AppKit 侧的鼠标事件
/// 处理直接读 —— 不经过 SwiftUI 的渲染循环,零重建成本。
final class WrapContentRectSink {
    /// 相对 WrapLayout bounds 原点的矩形。`.zero` = 还没排过 / 没有内容。
    var rect: CGRect = .zero
    /// 这块矩形是**哪一行**排出来的(WrapLayout 的 `contentKey`)。
    ///
    /// 没有它就会读到**上一行的残值**:间奏时主行换成
    /// `Text("♪")`(以及行级歌词、「暂无歌词」这些状态文案),**整条分支压根不经过 WrapLayout**
    /// —— 没人写 sink,而 `reportingMainLineRect` 照读不误,于是上报出"♪ 的位置 + 上一句歌词
    /// 的宽高"那么一块矩形,往右糊出一大片。`.zero` 守卫拦不住:一首逐字歌只要排过一行,
    /// sink 就再也回不到 `.zero` 了。
    ///
    /// 读取方比对 owner 而不是各自再判一次"这一行走不走 WrapLayout":那种写法要在两处保持
    /// 同步,分支结构一改就会悄悄长歪 —— 让 sink 自己带身份,读取方问的是"这块矩形是不是
    /// 我这一行的",一处判据,不会漂。
    var owner: AnyHashable?
}

/// 自动换行布局(SwiftUI Layout 协议)。逐字歌词一个字一个 Text 排成一排,HStack(spacing: 0)
/// 从不换行,宽度不够时会把每个子 Text 压缩到自己装不下、表现成省略号;这个布局一行装不下
/// 下一个字就另起一行,每一行按 `rowAlignment` 整体对齐。刻意不处理"单个字本身就比一整行
/// 还宽"这种极端情况——真实歌词数据里几乎不会出现,出现了也就是这一"行"单独超宽,不做防御性拆分。
/// 纯几何计算、不依赖这个文件里的其它状态,歌词窗口、歌词管理也复用它。
struct WrapLayout: Layout {
    // 换行/对齐的几何计算全在 WrapLayoutMath(LyrimuseCore)里,selftest 够得到;这里只剩
    // Layout 协议的壳:量尺寸、缓存、把算好的坐标交给 SwiftUI 去 place。
    typealias RowAlignment = WrapLayoutMath.RowAlignment

    var horizontalSpacing: CGFloat = 0
    var verticalSpacing: CGFloat = 2
    var rowAlignment: RowAlignment = .center
    /// 内容身份 key:调用方把**一切影响子视图固有尺寸**的输入
    /// (行文本身份 + 完整字体身份 family/size/weight + 罗马音开关)拼成一个 Hashable
    /// 传进来 —— key 和子视图数量都没变,updateCache 就跳过整行重新测宽。nil = 关闭守卫、
    /// 每回合全量重测,冷调用点不必传。
    /// 漏掉一个影响尺寸的输入 = 拿陈旧尺寸错误换行,宁可多进 key 也别少。
    var contentKey: AnyHashable? = nil
    /// 可选:把"文字实际占据的矩形"写到这里,给鼠标命中判定用(见 WrapContentRectSink)。
    /// 不传就完全不参与,布局行为逐位不变。
    var contentRectSink: WrapContentRectSink? = nil
    /// 每个子视图前面能不能断行(见 `WrapLayoutMath.rows` 的 breakBefore)。nil = 处处能断。
    /// 由文本决定,文本已经在 contentKey 里,所以不另进缓存 key。
    var breakBefore: [Bool]? = nil
    /// 每个子视图末尾空白的宽,行内对齐时扣掉每行最后一项的那一截(见 `WrapLayoutMath.placements` 的 trailingSpaces)。
    var trailingSpaceWidths: [CGFloat]? = nil
    /// 非 nil = 在哪儿换行按这组宽度定,不按子视图自己的尺寸(下一句预览按开唱后主行的字宽断,
    /// 见 `WrapLayoutMath.rows(sizes:breakWidths:…)`)。影响它的输入(主行字体等)调用方要放进 contentKey。
    var breakWidths: [CGFloat]? = nil

    // 量一次子视图尺寸就存住,别每次调用都重量一遍。
    //
    // 逐字填色由 TimelineView 按渲染帧频驱动(60~120Hz)时,如果每次 sizeThatFits/placeSubviews
    // 都 `subviews.map { $0.sizeThatFits(.unspecified) }` 把整行每个字重新测一遍,SwiftUI 一个布局
    // 回合里本来就会多次询问尺寸,再乘以帧率,就是一秒几千次文字排版(sample 里主线程 90%+ 在
    // NSHostingView.layout,栈顶就是这个 Layout 的 sizeThatFits)。
    //
    // SwiftUI 在子视图值更新(逐 tick 的渐变变化)时同样回调 updateCache,只在"子视图集合真的变了"
    // 时重建缓存挡不住,所以加 contentKey 守卫:key/数量都没变就直接复用,rows(换行分组)也一起缓存。
    struct Cache {
        var sizes: [CGSize]
        var contentKey: AnyHashable?
        var subviewCount: Int
        // rows 缓存:随 sizes 重测**必须**同步失效(sizes 新 rows 旧会摆放越界/重叠),
        // key 是 (maxWidth, horizontalSpacing)——placeSubviews 的 bounds.width 偶尔不等于
        // 最后一次提案宽度,miss 了重算就是,安全。
        var rows: [WrapLayoutMath.Row]?
        var rowsWidth: CGFloat = .nan
        var rowsSpacing: CGFloat = .nan
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(sizes: subviews.map { $0.sizeThatFits(.unspecified) },
              contentKey: contentKey, subviewCount: subviews.count)
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        if let key = contentKey, key == cache.contentKey, subviews.count == cache.subviewCount {
            return // 内容身份没变:字体/文本都没变,尺寸和 rows 缓存照用
        }
        cache.sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        cache.contentKey = contentKey
        cache.subviewCount = subviews.count
        cache.rows = nil
        cache.rowsWidth = .nan
        cache.rowsSpacing = .nan
    }

    private func cachedRows(_ cache: inout Cache, maxWidth: CGFloat) -> [WrapLayoutMath.Row] {
        if let rows = cache.rows, cache.rowsWidth == maxWidth, cache.rowsSpacing == horizontalSpacing {
            return rows
        }
        let rows = breakWidths.map {
            WrapLayoutMath.rows(sizes: cache.sizes, breakWidths: $0, maxWidth: maxWidth,
                                horizontalSpacing: horizontalSpacing, breakBefore: breakBefore)
        } ?? WrapLayoutMath.rows(
            sizes: cache.sizes, maxWidth: maxWidth, horizontalSpacing: horizontalSpacing,
            breakBefore: breakBefore)
        cache.rows = rows
        cache.rowsWidth = maxWidth
        cache.rowsSpacing = horizontalSpacing
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard let maxWidth = proposal.width, maxWidth.isFinite else {
            // 没有宽度限制 = 在问"你不换行的话要多宽"。铺成一行如实作答 ——
            // `DuetStageInsetLayout` 正是拿这一支量自然宽、决定两侧留白让多少
            // (有限提案那一支恒等于提案宽,量不出内容自己有多宽)。
            return WrapLayoutMath.unconstrainedSize(
                sizes: cache.sizes, horizontalSpacing: horizontalSpacing)
        }
        return WrapLayoutMath.totalSize(
            rows: cachedRows(&cache, maxWidth: maxWidth),
            maxWidth: maxWidth, verticalSpacing: verticalSpacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let rows = cachedRows(&cache, maxWidth: bounds.width)
        if let sink = contentRectSink {
            // 记的是**相对 bounds 原点**的矩形:bounds 的绝对位置取决于父容器,而调用方
            // (LyricsOverlayView)另有一条 GeometryReader 报 WrapLayout 自己在悬浮窗坐标
            // 空间里的位置,两者在控制器侧相加。
            let local = WrapLayoutMath.contentBounds(
                rows: rows, bounds: CGRect(origin: .zero, size: bounds.size),
                verticalSpacing: verticalSpacing, rowAlignment: rowAlignment)
            sink.rect = local
            // 跟矩形一起写,缺一不可 —— 只更新 rect 会让 owner 停在上一行,等于没有守卫。
            sink.owner = contentKey
        }
        for p in WrapLayoutMath.placements(
            rows: rows,
            sizes: cache.sizes, bounds: bounds,
            horizontalSpacing: horizontalSpacing, verticalSpacing: verticalSpacing,
            rowAlignment: rowAlignment, trailingSpaces: trailingSpaceWidths)
        {
            subviews[p.index].place(
                at: p.origin, anchor: .topLeading, proposal: ProposedViewSize(p.size))
        }
    }
}

// MARK: - 「长句处理」的两个排版件

extension View {
    /// 一行放不下时这一行怎么量自己:
    /// - 换行:`fixedSize(horizontal: false, vertical: true)` —— 横向接受外部提案(于是会折行)、
    ///   纵向如实撑高不被裁。
    /// - 滚动:钉成一行、两轴都按自然尺寸报 —— 跑马灯靠这个自然宽度判断有没有溢出,
    ///   让外部提案把它压窄的话它会永远"装得下"、一格都不滚。
    @ViewBuilder
    func overlayLineFit(_ overflow: OverlayLineOverflow) -> some View {
        switch overflow {
        case .wrap: fixedSize(horizontal: false, vertical: true)
        case .scroll: lineLimit(1).fixedSize()
        }
    }

    /// 「长句处理 = 滚动」时把这一行套进跑马灯;换行模式原样返回、一个修饰符都不多套(默认档的
    /// 排版必须逐像素不变)。
    /// `height` 必须给(取 `OverlayPlayback.scrollRowHeight`):`MarqueeText` 外壳没有固有高度。
    @ViewBuilder
    func overlayScroll(_ on: Bool, id: AnyHashable, alignment: Alignment,
                       height: CGFloat) -> some View {
        if on {
            // loops: false —— 歌词行滚到底就停在句尾,等换句(id 变)才归零。
            MarqueeText(id: id, restingAlignment: alignment, loops: false) { self }
                .frame(height: height)
        } else {
            self
        }
    }
}
