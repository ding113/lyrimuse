import Foundation

/// 歌词舞台一个表面(窗口 / 悬浮窗)的全部可调参数。名字尽量照 Apple `LyricsOptionsManager` 一带的属性名
/// (01-apple-music-native.md 证据 2),初值照 02-implementation-plan.md §3.4,之后对着 macOS Music 截图调。
///
/// 调参不用改代码:数据目录下 `lyrimuse-stage-params.json` 里写 `{"window": {…}, "overlay": {…}}`,只写要改的键,
/// 嵌套的(弹簧、时间线、悬浮窗样式)也只写要改的那几项;表面打开时读,文件变了下一次打开生效(调试命令可以重读)。
public struct StageSurfaceParameters: Codable, Equatable, Sendable {
    // MARK: 字体

    /// 主唱字号 = clamp(栏宽 × 这个, min, max);`fixedFontSize` > 0 时直接用它。
    public var fontSizeWidthFactor: Double = 0.05
    public var minFontSize: Double = 20
    public var maxFontSize: Double = 56
    public var fixedFontSize: Double = 0
    /// 歌词让到右边那一段时(歌词窗口左栏「播放器」露着)的栏宽系数,上下限同上。0.0564 是旧歌词窗口对着 Apple Music
    /// 歌词页整窗截图量的(`LyricsWindowTypography.listFontSize` 的宽度那一支):两栏时 AM 的字比整窗那一档按栏宽算的大一号。
    public var regionFontSizeWidthFactor: Double = 0.0564
    /// 字重:ultralight / thin / light / regular / medium / semibold / bold / heavy / black。
    public var fontWeight: String = "bold"
    /// 字体族名,空 = 系统字体(SF;CJK 由系统补 PingFang)。
    public var fontFamily: String = ""
    /// 额外字距(em)。
    public var trackingEm: Double = -0.005
    /// 字号小于这个时字重加一档、字距加一点(小字靠字重和字距变清楚,不靠描边)。
    public var smallFontSizeThreshold: Double = 22
    public var smallFontWeightSteps: Int = 1
    public var smallFontTrackingEm: Double = 0.012

    // MARK: 版面

    public var lineTextAlignment: StageAlignment = .start
    /// 锚行行顶放在视口高度的这个比例处。
    public var selectedLinePosition: Double = 0.35
    /// 第一句开始前,第一行放在这个比例处。
    public var firstLineStartingPosition: Double = 0.35
    /// 行与行之间的间距(em)。
    public var paragraphSpacing: Double = 0.62
    /// 一行折成多行时,折行之间的间距(em)。
    public var lineSpacing: Double = 0.06
    /// 左右留白占宽度的比例和下限(点),栏宽上限(点)。
    public var horizontalMarginFraction: Double = 0.075
    public var minHorizontalMargin: Double = 28
    public var maxColumnWidth: Double = 1100
    /// 对唱:对侧留白 = min(栏宽 × 这个, `vocalGroupMaxInsetEm` em)。
    public var vocalGroupWidthCoefficient: Double = 0.15
    public var vocalGroupMaxInsetEm: Double = 4
    /// 合唱行放哪一侧:current = 跟着当前这一侧(合唱不换边)。
    public var groupSide: StageGroupSide = .current

    // MARK: 颜色

    /// 文字颜色(#RRGGBB)。
    public var textColor: String = "#FFFFFF"
    /// 当前行已唱、当前行未唱、非当前行的文字不透明度。非当前行再乘景深表的不透明度。
    public var selectedTextAlpha: Double = 1.0
    public var selectedUpcomingTextAlpha: Double = 0.35
    public var deselectedTextAlpha: Double = 0.44
    /// 用户手动滚动时所有行的不透明度(`deselectedScrollTextColor`),不模糊。
    public var deselectedScrollTextAlpha: Double = 0.8
    /// 文字的合成方式:plusLighter(加亮,叠在动态背景上像 Music 那样透出背景色)/ normal。
    public var textCompositing: String = "plusLighter"
    /// 当前行已唱部分的 HDR 提亮倍数,1 = 不提亮。
    public var hdrSungBoost: Double = 1.0

    // MARK: 逐字进度

    /// 软边宽(em):拉丁、长词额外最多、CJK(`lineProgressionGradientFeather`)。
    public var lineProgressionGradientFeather: Double = 0.75
    public var longWordExtraFeather: Double = 0.45
    public var cjkGradientFeather: Double = 0.3
    /// 预填:空隙上限、预填时长上下限、不早于上一个词结束前多久(毫秒)。
    public var preWipeMaxGapMs: Double = 180
    public var preWipeMinMs: Double = 80
    public var preWipeMaxMs: Double = 240
    public var preWipeHandoffLeadMs: Double = 100
    /// 高亮时钟领先(`animationHeadstart`,毫秒)。
    public var animationHeadstart: Double = 100
    /// 逐行歌词:instant = 整行一起亮,sweep = 按行时长线性扫过,auto = 文档里有逐字行时扫过(逐字文档里夹的
    /// `lm:sync="line"` 行)、整首都是逐行时一起亮。
    public var lineSyncedFill: String = "auto"
    public var lineSyncedFadeMs: Double = 300
    /// 选中 / 取消选中的过渡(毫秒,指数逼近的时间常数)。
    public var selectionInTauMs: Double = 90
    public var selectionOutTauMs: Double = 220

    // MARK: 运动

    public var motion = StageMotionParameters()
    /// 长音强调门槛:2–7 个字、≥1s。
    public var emphasisMinDurationMs: Double = 1000
    public var emphasisMinGlyphs: Int = 2
    public var emphasisMaxGlyphs: Int = 7
    public var emphasisMinLongestSyllableMs: Double = 650
    public var emphasisMedianFactor: Double = 1.6
    /// CJK 逐字上浮的错开上限(毫秒)。
    public var riseMaxDelayMs: Double = 50
    /// 辉光的合成方式。
    public var glowCompositing: String = "plusLighter"
    /// 辉光颜色(#RRGGBB),空 = 文字颜色。
    public var glowColor: String = ""

    // MARK: 换行与景深

    /// 换行弹簧(`lineChangeSpringTimingParametersValues`)。
    public var lineChangeSpringTimingParametersValues: StageSpringParameters = .line
    /// 逐行错开:min(`lineStaggerMaxSteps`, 行数) × `lineStaggerMs`。
    public var lineStaggerMs: Double = 50
    public var lineStaggerMaxSteps: Int = 4
    /// 锚一次跳过这么多行以上(跳转、点击远处)直接落位,不动画。
    public var snapJumpLines: Int = 12
    /// 非当前行缩放(`deselectedTransform`)和过渡响应(秒)。
    public var deselectedScale: Double = 0.98
    public var scaleResponse: Double = 0.5
    /// 景深(`lineBlurEnabled`):按距离 0/1/2/3/4/5+ 的不透明度和模糊(em)。
    public var lineBlurEnabled: Bool = true
    public var depthOpacity: [Double] = [1, 0.8, 0.8, 0.7, 0.58, 0.46]
    public var depthBlur: [Double] = [0, 0.035, 0.05, 0.06, 0.07, 0.07]
    /// 不透明度、模糊过渡的响应(秒,临界阻尼)。
    public var depthResponse: Double = 0.45

    // MARK: 背景人声

    public var backgroundVocalsFontScale: Double = 0.6
    public var backgroundVocalsAlpha: Double = 0.6
    public var backgroundVocalsTopSpacing: Double = 0.1
    public var backgroundVocalsExpandMs: Double = 650
    public var backgroundVocalsCollapseMs: Double = 450
    /// 收起时的位移(点)和缩放(`backgroundVocalsDeselectedTransform`)。
    public var backgroundVocalsOffset: Double = 6
    public var backgroundVocalsDeselectedScale: Double = 0.96

    // MARK: 译文、音译

    public var showTranslation: Bool = true
    public var showTransliteration: Bool = true
    public var translationFontScale: Double = 0.6
    public var translationAlpha: Double = 0.6
    public var transliterationFontScale: Double = 0.6
    public var transliterationAlpha: Double = 0.8
    public var translationSpacing: Double = 0.22
    /// 显示 / 隐藏译文的弹簧(`showTranslationTransliterationSpringParameters`)。
    public var showTranslationTransliterationSpringParameters: StageSpringParameters = .line

    // MARK: 间奏

    public var interlude = StageInterludeParameters()

    // MARK: 交互

    /// 手动滚动后停这么久回到跟随(毫秒)。
    public var userScrollResumeMs: Double = 3000

    // MARK: 没有时间轴的整页、末尾小字

    /// 没有时间轴的整页(纯文本歌词,`StageStaticPage`):字号 = 跟唱时那一档 × 这个,字重比正文细这么几档,
    /// 整页一个不透明度(不分当前行、不填色)。取旧歌词窗口纯文本兜底那一档(0.62×、细三档)。
    public var staticFontScale: Double = 0.62
    public var staticWeightSteps: Int = 3
    public var staticTextAlpha: Double = 0.92
    /// 第一行行顶放在视口高度的这个比例处;原文空行(新的一段)多空出这么多 em(按整页字号)。
    public var staticTopFraction: Double = 0.1
    public var staticStanzaGapEm: Double = 0.8
    /// 末尾小字(创作者名单、「没有时间轴」的说明):字号 = 跟唱字号 × 这个,不小于下限;不透明度。随歌词一起滚。
    public var footerFontScale: Double = 0.36
    public var footerMinFontSize: Double = 12
    public var footerTextAlpha: Double = 0.5

    // MARK: 时间

    public var timeline = StageTimelineConfig()
    public var clock = StageClock.Parameters()
    /// 减去输出设备延迟(`AudioOutputRoute.outputLatencySecs()`)。
    public var compensatesOutputLatency: Bool = true

    // MARK: 悬浮窗

    public var overlay = StageOverlayStyle()

    public init() {}

    /// 窗口的默认值。
    public static let window = StageSurfaceParameters()

    /// 悬浮窗的默认值:居中、固定字号、正常合成(透明窗口里没有背景可加亮)。
    public static let overlaySurface: StageSurfaceParameters = {
        var p = StageSurfaceParameters()
        p.lineTextAlignment = .center
        p.fixedFontSize = 30
        p.fontWeight = "bold"
        p.textCompositing = "normal"
        p.glowCompositing = "plusLighter"
        // 悬浮窗里不选中的只有下一句预览和退场的句子。预览的淡分两层:字本身 0.62、整行(连阴影)0.85 ——
        // 只压整行的话暗晕跟着变淡,白底、花纹底上预览糊成一片(实测 p10 白底 1.98、花纹 1.14 → 2.27 / 2.1)。
        // 预览变成当前句时字 0.62×0.85≈0.53 → 未唱 0.65、整行 0.85 → 1,两头接得上。
        p.selectedUpcomingTextAlpha = 0.65
        p.deselectedTextAlpha = 0.62
        p.lineBlurEnabled = false
        p.deselectedScale = 1
        p.paragraphSpacing = 0.3
        p.trackingEm = 0
        p.translationAlpha = 0.85
        p.transliterationAlpha = 0.85
        p.translationFontScale = 0.62
        p.transliterationFontScale = 0.58
        return p
    }()

    // MARK: 派生

    /// 软边、预填、长音强调门槛这些排版选项。
    public func layoutOptions(alignment: StageAlignment, songMedianSyllableMs: Double, background: Bool,
                              lineSynced: Bool) -> StageLayoutOptions {
        var o = StageLayoutOptions(alignment: alignment)
        o.featherEm = lineProgressionGradientFeather
        o.longWordExtraFeatherEm = longWordExtraFeather
        o.cjkFeatherEm = cjkGradientFeather
        o.preWipeMaxGapMs = preWipeMaxGapMs
        o.preWipeMinMs = preWipeMinMs
        o.preWipeMaxMs = preWipeMaxMs
        o.preWipeHandoffLeadMs = preWipeHandoffLeadMs
        o.emphasisMinDurationMs = emphasisMinDurationMs
        o.emphasisMinGlyphs = emphasisMinGlyphs
        o.emphasisMaxGlyphs = emphasisMaxGlyphs
        o.emphasisMinLongestSyllableMs = emphasisMinLongestSyllableMs
        o.emphasisMedianFactor = emphasisMedianFactor
        o.songMedianSyllableMs = songMedianSyllableMs
        o.riseMaxDelayMs = riseMaxDelayMs
        o.isBackground = background
        o.lineSynced = lineSynced
        return o
    }

    /// 距离 d 的景深(不透明度, 模糊 em)。超出表尾按最后一项。
    public func depth(distance d: Int) -> (opacity: Double, blurEm: Double) {
        let i = max(0, d)
        let o = depthOpacity.isEmpty ? 1 : depthOpacity[min(i, depthOpacity.count - 1)]
        let b = depthBlur.isEmpty ? 0 : depthBlur[min(i, depthBlur.count - 1)]
        return (o, lineBlurEnabled ? b : 0)
    }

    /// 主唱字号。`inRegion`:歌词让到右边那一段(左栏露着)时按 `regionFontSizeWidthFactor` 算。
    public func fontSize(columnWidth: Double, inRegion: Bool = false) -> Double {
        if fixedFontSize > 0 { return fixedFontSize }
        let factor = inRegion ? regionFontSizeWidthFactor : fontSizeWidthFactor
        return min(maxFontSize, max(minFontSize, columnWidth * factor))
    }
}

/// 悬浮窗专有的样式:尺寸、几行、弥散阴影。
public struct StageOverlayStyle: Codable, Equatable, Sendable {
    /// 栏宽(不含两边给阴影留的边)占所在屏幕可见宽的比例。
    public var maxWidthFraction: Double = 0.62
    /// 下一句预览:always(一直显示)/ auto(当前句没有译文时才显示)/ off。
    public var nextLinePreview: String = "auto"
    /// 第三行放音译。
    public var showTransliterationRow: Bool = true
    /// 下一句预览的缩放和不透明度。
    public var nextLineScale: Double = 0.7
    public var nextLineAlpha: Double = 0.85
    /// 行之间的间距(em)。
    public var rowSpacing: Double = 0.22
    /// 四周给阴影留的边(em)。
    public var padding: Double = 0.7
    /// 一句最多折成几行;再长先整句缩小(不小于 `minFitScale`),缩到底还放不下才多折。0 = 不限。
    public var maxRowsPerLine: Int = 2
    public var minFitScale: Double = 0.72
    /// 默认位置:内容底边离所在屏幕可见区底边占可见高度的比例。
    public var bottomOffsetFraction: Double = 0.1
    /// 面板高度 = 字号 × `capacityEm`,不超过所在屏幕可见高 × `maxHeightFraction`。高度不随内容变(换句、长句都不改窗口),
    /// 内容比它还高时整叠缩小。
    public var capacityEm: Double = 11
    public var maxHeightFraction: Double = 0.45
    /// 间奏、前奏:主位画三颗呼吸的点,下一句按预览的样子排在下面。
    public var interludeDots: Bool = true
    /// 拖动时吸附到所在屏幕的竖直中线、默认高度的距离(点)。
    public var snapThreshold: Double = 12
    /// 阴影强度(设置里的「阴影」),乘在两层阴影的不透明度上。
    public var shadowStrength: Double = 1
    /// 对唱不分左右时,结束侧演唱者的字换成这个颜色(#RRGGBB),用颜色区分两人;空 = 不换色。
    public var duetTintColor: String = ""
    /// 对唱分左右时的「对唱栏」宽(em):起始侧的字左边贴这一栏的左边、结束侧的右边贴它的右边,栏在面板里居中。
    /// 面板很宽时两个人不会被拉到屏幕两头;字比这一栏还宽时照常往外伸,不出面板。
    public var duetColumnEm: Double = 22
    /// 弥散阴影(两层模糊剪影):颜色(auto = 跟文字反着来,浅色字垫深色)、贴字的一层(σ em、不透明度)、大范围的一层。
    public var shadowColor: String = "auto"
    /// 初值由可读性台(`debug/stage-overlay-bench`,纯黑 / 纯白 / 50% 灰 / 饱和渐变 / 高频纹理 / 墙纸,边缘对比度第 10 百分位
    /// ≥ 3.0)扫参数定:所有背景都过的组合里,贴字那层不透明度最低的一组。卡在纯白底上:白字要读得清,字边必须有一圈够暗的晕。
    /// 贴字那层 0.65 → 0.75(悬浮歌词打磨):长音唱到一半(半句未唱 0.65)白底 p10 2.94 → 3.52,对唱白底 3.42 → 4.39,
    /// 预览 2.27 → 2.64;深色、照片背景上看不出差别。
    public var shadowTightRadius: Double = 0.14
    public var shadowTightAlpha: Double = 0.75
    public var shadowWideRadius: Double = 0.5
    public var shadowWideAlpha: Double = 0.2
    /// 糊开后的剪影再乘的增益(夹到 1):> 1 时字边上那一圈更实(高斯糊开的剪影在字边只有一半浓度),外圈照样是软的。
    public var shadowTightGain: Double = 5
    public var shadowWideGain: Double = 1
    /// 阴影位置略往下(em),像来自上方的光。
    public var shadowOffsetY: Double = 0.02
    /// 自适应:按悬浮窗背后的画面调阴影(`StageReadability.adaptiveShadow`,要屏幕录制权限)。调参表里默认关;真悬浮歌词由设置
    /// 「随背景自动调整」叠上来(`FloatingLyricsStyle.adaptiveShadow`,默认开)。见 13 章。
    public var adaptiveShadow: Bool = false
    /// 换句动画:rise(上一句上移淡出、下一句从预览位置长到正位)/ fade。
    public var lineChange: String = "rise"
    /// 对唱时两人分左右(居中排的悬浮窗里,起始侧的句子靠左、结束侧靠右)。
    public var duetSplit: Bool = true

    public init() {}
}

/// 参数文件:`{"window": {…}, "overlay": {…}}`,各自只写要改的键,和默认值深合并。
public struct StageParameterSet: Equatable, Sendable {
    public var window: StageSurfaceParameters
    public var overlay: StageSurfaceParameters

    public init(window: StageSurfaceParameters = .window, overlay: StageSurfaceParameters = .overlaySurface) {
        self.window = window
        self.overlay = overlay
    }

    public static let fileName = "lyrimuse-stage-params.json"

    /// 把覆盖文件合到默认值上。文件坏了、某一节解不开时那一节用默认值,并在 `problems` 里说一句。
    public static func merged(overrideJSON data: Data?) -> (set: StageParameterSet, problems: [String]) {
        var set = StageParameterSet()
        var problems: [String] = []
        guard let data, !data.isEmpty else { return (set, problems) }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return (set, ["参数文件不是 JSON 对象"])
        }
        if let w = object["window"] as? [String: Any] {
            do { set.window = try merge(StageSurfaceParameters.window, w) } catch { problems.append("window: \(error)") }
        }
        if let o = object["overlay"] as? [String: Any] {
            do { set.overlay = try merge(StageSurfaceParameters.overlaySurface, o) } catch { problems.append("overlay: \(error)") }
        }
        return (set, problems)
    }

    /// 默认值编成字典,覆盖的键逐层替换,再解回来。
    public static func merge<T: Codable>(_ base: T, _ override: [String: Any]) throws -> T {
        let encoded = try JSONEncoder().encode(base)
        guard var dict = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else { return base }
        dict = deepMerge(dict, override)
        let data = try SafeSerialization.jsonDataThrowing(dict)
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func deepMerge(_ base: [String: Any], _ override: [String: Any]) -> [String: Any] {
        var out = base
        for (k, v) in override {
            if let sub = v as? [String: Any], let existing = base[k] as? [String: Any] {
                out[k] = deepMerge(existing, sub)
            } else {
                out[k] = v
            }
        }
        return out
    }

    /// 默认值整份写出来(带缩进),给调参的人当模板。
    public static func defaultsJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        struct Both: Encodable {
            let window: StageSurfaceParameters
            let overlay: StageSurfaceParameters
        }
        guard let data = try? encoder.encode(Both(window: .window, overlay: .overlaySurface)) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
