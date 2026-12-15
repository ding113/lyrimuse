import Foundation

/// 歌词舞台一个表面(窗口 / 悬浮窗)的全部可调参数。名字尽量照 Apple `LyricsOptionsManager` 一带的属性名
/// (01-apple-music-native.md 证据 2),初值照 02-implementation-plan.md §3.4,之后对着 macOS Music 截图调。
///
/// 调参不用改代码:数据目录下 `lyrimuse-stage-params.json` 里写 `{"window": {…}, "overlay": {…}}`,只写要改的键,
/// 嵌套的(弹簧、时间线、悬浮窗样式)也只写要改的那几项;表面打开时读,文件变了下一次打开生效(调试命令可以重读)。
public struct StageSurfaceParameters: Codable, Equatable, Sendable {
    // MARK: 字体

    /// 主唱字号(原版对 AM 歌词页整窗截图量的 `LyricsWindowTypography.listFontSize`,16 审计第 39 条):
    /// max(`minFontSize`, min(视口高 × `fontSizeHeightFactor`, 栏宽 × `fontSizeWidthFactor`)),`maxFontSize` > 0 时再封顶
    /// (原版不封顶,默认 0)。窗口偏矮时高度那一支接管(保住「一屏约 7 行」),偏窄时宽度那一支接管。`fixedFontSize` > 0 时直接用它。
    public var fontSizeWidthFactor: Double = 0.0564
    public var fontSizeHeightFactor: Double = 0.0598
    public var minFontSize: Double = 22
    public var maxFontSize: Double = 0
    public var fixedFontSize: Double = 0
    /// 歌词让到右边那一段时(歌词窗口左栏「播放器」露着)的栏宽系数,其余同上。原版那一支本来就是对着两栏的 AM 歌词页量的
    /// 0.0564;整窗现在也取同一个数(审计第 39 条:原来 0.05,偏小 11%)。两档分开留着,录屏要是发现 AM 整窗另有一档再改。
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
    /// 锚(AM `selectedLinePosition`):锚行「行内这个比例处」对准视口高度的这个比例处。0.37 是原版对着 AM 歌词页量的
    /// (`LyricsLayerListPlacement.window.activeAnchor`,审计第 9 条)。
    public var selectedLinePosition: Double = 0.37
    /// 开场(AM `firstLineStartingPosition`):第一句还没被选中时,第一句「行内 selectedLinePosition 处」(跟锚点同一个对齐点)
    /// 放在视口的这个比例处,有前奏点时点在它上面;第一句被选中时滚到锚位,落差正好 (这个 − selectedLinePosition) 个视口高。
    /// 原版的开场位 0.52(`introAnchor`),待录屏(审计第 10 条)。
    public var firstLineStartingPosition: Double = 0.52
    /// 行与行之间的间距(em)。原版 0.98:AM 行距(基线到基线)218px / 字号 101px = 2.156em,减去单行高约 1.175em
    /// (16 审计第 40 条,临时,待实测)。
    public var paragraphSpacing: Double = 0.98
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
    /// 文字的四档不透明度,名字对 AM 的颜色参数(`StageTextPalette`;怎么对上的见 18-am-parity-visuals.md「状态和颜色」)。
    /// 取值是原版对着「音乐」同窗口拟合的(16 审计第 2、16、21 条),再按录屏亮度校(窗口文字走加亮合成,α 不等于屏上亮度):
    /// - `lineProgressionGradientAlpha`:当前行已唱(进度渐变扫过的部分),1;
    /// - `selectedTextAlpha`:当前行没扫到的部分,0.62(原版 `WordKaraokeGradient.windowDimOpacity`,同窗口对拍);
    /// - `selectedUpcomingTextAlpha`:已选中、还没开唱的行(滚到锚位、行首还没到),0.62(原版:清晰、不糊、未染色,字是未唱色);
    /// - `deselectedTextAlpha`:非当前行的字本身,1(原版「全填色」,远近全由景深那张不对称的表给)。
    public var lineProgressionGradientAlpha: Double = 1.0
    public var selectedTextAlpha: Double = 0.62
    public var selectedUpcomingTextAlpha: Double = 0.62
    public var deselectedTextAlpha: Double = 1.0
    /// 背景人声的那几档(AM `lineProgressionBackgroundVocalsGradientColor` / `selectedBackgroundVocalsTextColor` /
    /// `selectedUpcomingBackgroundVocalsTextColor`):原版整块不透明度 0.6,所以已唱 0.6、未唱 0.6 × 0.62 ≈ 0.37(审计第 25 条)。
    /// 非当前行的背景人声收着,`deselectedBackgroundVocalsTextAlpha` 只在收起途中看得到(同主唱「全填色」,取已唱那档)。
    public var lineProgressionBackgroundVocalsGradientAlpha: Double = 0.6
    public var selectedBackgroundVocalsTextAlpha: Double = 0.37
    public var selectedUpcomingBackgroundVocalsTextAlpha: Double = 0.37
    public var deselectedBackgroundVocalsTextAlpha: Double = 0.6
    /// 用户手动滚动时非当前行的不透明度(`deselectedScrollTextColor`),不模糊。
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
    /// 高亮时钟领先(`animationHeadstart`,毫秒)。AM 的值不知道,临时 100(各家 100–150,审计第 4 条),待逐帧对时间戳。
    public var animationHeadstart: Double = 100
    /// 逐行歌词:instant = 整行一起亮,sweep = 按行时长线性扫过,auto = 文档里有逐字行时扫过(逐字文档里夹的
    /// `lm:sync="line"` 行)、整首都是逐行时一起亮。
    public var lineSyncedFill: String = "auto"
    /// 「一起亮」的淡入(毫秒):0 = 行首当场亮,跟滚动同时(原版逐行歌词的做法,审计第 5 条,待录屏)。
    public var lineSyncedFadeMs: Double = 0
    /// 选中 / 取消选中的过渡(毫秒,指数逼近的时间常数)。进选中 0 = 瞬时(AM 原版:新的当前行颜色、透明度瞬时到位,
    /// 审计第 23 条);退选中淡回非当前行的颜色。
    public var selectionInTauMs: Double = 0
    public var selectionOutTauMs: Double = 220
    /// 已选中未开唱 → 开唱:没扫到的部分从 `selectedUpcomingTextAlpha` 过渡到 `selectedTextAlpha` 的时间常数(毫秒)。
    public var selectedUpcomingTransitionMs: Double = 120
    /// 句末补满(审计第 17 条):
    /// - 最后一个词最晚在下一句行首前 `lineFinishLeadMs` 填满,压完不足 `lineFinishMinFillMs` 时留够这么久的扫动(原版
    ///   `KaraokeFill.lineTailLeadMs` / `minTailFillMs`;只压最后一个词,跟下一句真重叠的行不压);负数 = 不压;
    /// - 填色没走完就被取消选中时,剩下的在 `lineFinishProgressAnimationDuration` 毫秒里补满(AM 参数名;值临时取原版的 140)。
    public var lineFinishLeadMs: Double = 140
    public var lineFinishMinFillMs: Double = 120
    public var lineFinishProgressAnimationDuration: Double = 140

    // MARK: 运动

    public var motion = StageMotionParameters()
    /// 长音强调门槛(原版拟合,16 审计第 19 条):≥1s、2–7 个字母(标点不算),不含汉字、假名;韩文照 am-lyrics(原生判定
    /// 里韩文不算 CJK)也做强调;背景人声不做。原版没有的 lyra「最长单音节」门槛去掉了。
    public var emphasisMinDurationMs: Double = 1000
    public var emphasisMinLetters: Int = 2
    public var emphasisMaxLetters: Int = 7
    /// CJK 逐字上浮:每个字在自己的填色起点之后再晚 min(字时长 × `riseDelayFraction`, `riseMaxDelayMs`) 起浮(维持现状:落在
    /// 原版「按 token 抬」和 am-lyrics「从词首逐字、相邻 ≤50ms」之间,审计第 20 条,待实测)。
    public var riseDelayFraction: Double = 0.4
    public var riseMaxDelayMs: Double = 50
    /// 辉光的合成方式。
    public var glowCompositing: String = "plusLighter"
    /// 辉光颜色(#RRGGBB),空 = 文字颜色。
    public var glowColor: String = ""

    // MARK: 换行与景深

    /// 换行弹簧(AM `lineChangeSpringTimingParametersValues`):原版拟合的曲线(response 0.62 s、阻尼比 0.84,审计第 11 条)按
    /// `StageSpringParameters.lineChangeSpeed` 加快,response 0.465 s。
    /// 悬浮歌词、灵动岛的换句也用它。
    public var lineChangeSpringTimingParametersValues: StageSpringParameters = .lineChange
    /// 换行弹簧分档(AM 的名字是复数):这次换行离上一次换行不超过 `maxIntervalMs` 毫秒时用那一档,都不中用上面那一条。
    /// 空 = 不分档。分不分、怎么分要录快歌慢歌各一首再定(审计第 11 条)。
    public var lineChangeSpringTiers: [StageLineChangeSpringTier] = []
    /// 逐行错开(原版 `LyricsLineStagger`,照 AM 录屏):每一行按换句前它离视口顶的距离起步,每隔 `lineStaggerPitchEm` 个字号
    /// 晚 `lineStaggerMs`,最多晚 `lineStaggerMaxMs`;锚上方的行也在这道波里(审计第 12 条;AM 的 `lineDelay` 可能就是它)。
    /// 原版拟合的 50 / 400 ms 跟换行弹簧按同一个倍速加快:波浪的样子不变,新的当前行起步也早了四分之一。
    public var lineStaggerPitchEm: Double = 3
    public var lineStaggerMs: Double = 50 / StageSpringParameters.lineChangeSpeed
    public var lineStaggerMaxMs: Double = 400 / StageSpringParameters.lineChangeSpeed
    /// 锚一次跳过这么多行以上(跳转、点了远处一句)不错开,整页走 `jumpSpringTimingParameters` 滚过去(AM 日志「jump:
    /// animating instead」,原版 `maxStaggerJumpRows`)。
    public var maxStaggerJumpLines: Int = 3
    public var jumpSpringTimingParameters: StageSpringParameters = .page
    /// 换句前用户自己滚开超过视口高度的这个比例,同样整页滚回来(原版 `maxStaggerDriftFraction`)。
    public var maxStaggerDriftFraction: Double = 0.25
    /// 进出间奏(AM `animateInstrumentalStart` / `animateInstrumentalEnd`):整页一起走、不错开,原版的整页弹簧(审计第 13 条,
    /// 待录屏)。开场第一句从开场位滚到锚位也走「出间奏」那一条。
    public var animateInstrumentalStartSpring: StageSpringParameters = .page
    public var animateInstrumentalEndSpring: StageSpringParameters = .page
    /// 非当前行缩放(`deselectedTransform`)和过渡响应(秒;原来 0.5,跟换行弹簧同一个倍速)。
    public var deselectedScale: Double = 0.98
    public var scaleResponse: Double = 0.5 / StageSpringParameters.lineChangeSpeed
    /// 景深(`lineBlurEnabled`):非当前行按带符号距离(下方 = 还没唱到,上方 = 唱过)查不对称的表,第 1、2、3、4 行……,再远按
    /// 最后一项。原版按 AM 同窗口截图拟合(`LyricsWindowDepth`,审计第 21、22 条):字本身不再压暗(`deselectedTextAlpha` 1),
    /// 整行不透明度下方 .56/.54/.44/.34、上方 .36/.31/.26/.22;模糊 = 字号 × (下方 0.023 / 上方 0.036 + 0.019 × 距离)。
    /// 没有锚的时候整行 0.45、模糊 0.03em。
    public var lineBlurEnabled: Bool = true
    public var depthOpacityBelow: [Double] = [0.56, 0.54, 0.44, 0.34]
    public var depthOpacityAbove: [Double] = [0.36, 0.31, 0.26, 0.22]
    public var depthBlurBelow: [Double] = [0.042, 0.061, 0.08, 0.099]
    public var depthBlurAbove: [Double] = [0.055, 0.074, 0.093, 0.112]
    public var depthUnanchoredOpacity: Double = 0.45
    public var depthUnanchoredBlurEm: Double = 0.03
    /// 不透明度、模糊过渡的响应(秒,临界阻尼;原版 0.45,跟换行弹簧同一个倍速,行到位时景深也到位)。
    public var depthResponse: Double = 0.45 / StageSpringParameters.lineChangeSpeed

    // MARK: 背景人声

    /// 背景人声(审计第 25、26 条):字号 0.61 倍(原版);颜色见上面「颜色」那几档(已唱 0.6、未唱 0.37);照常抬升,中日文照常
    /// 逐字上浮(用户决定保留我们的做法,跟主唱同一套运动参数)。
    public var backgroundVocalsFontScale: Double = 0.61
    public var backgroundVocalsTopSpacing: Double = 0.1
    public var backgroundVocalsExpandMs: Double = 650
    public var backgroundVocalsCollapseMs: Double = 450
    /// 收起时的位移(点)和缩放(`backgroundVocalsDeselectedTransform`)。
    public var backgroundVocalsOffset: Double = 6
    public var backgroundVocalsDeselectedScale: Double = 0.96

    // MARK: 译文、音译

    public var showTranslation: Bool = true
    public var showTransliteration: Bool = true
    /// 译文字号(主唱字号的倍数)。AM 有大小两档(`translationLargeFont` / `translationSmallFont`):`translationFontScale` 是
    /// 大档,`translationSmallFontScale` 是小档(同一行还显示读音时用;≤ 0 = 不分档,见 `translationScale(withTransliteration:)`)。
    /// 0.57 和译文不透明度 0.73 是原版照「音乐」同窗口实测的(旧歌词窗口 `translationFontSize`、`lyricSecondaryTextColor`);
    /// 小档的值不知道,先跟大档一样,待录屏定(审计第 28 条)。
    public var translationFontScale: Double = 0.57
    public var translationSmallFontScale: Double = 0.57
    public var translationAlpha: Double = 0.73
    /// 读音(音译)字号和不透明度:临时用 am-lyrics(0.6em、0.8),审计第 28 条。
    public var transliterationFontScale: Double = 0.6
    public var transliterationAlpha: Double = 0.8
    /// 主唱(连背景人声)和下面的读音、译文之间的距离(em,AM `translationSpacing`)。原版 6pt + 0.12em,按常见字号折成 0.27em。
    public var translationSpacing: Double = 0.27
    /// 译文下面多留的距离(em,AM `translationBottomPadding`);原版没有,先 0,待实测。
    public var translationBottomPadding: Double = 0
    /// 逐音节读音(审计第 29 条):有逐音节时间的读音跟着唱填色(`transliterationSyllableSync`),按词对齐到原文下面
    /// (`transliterationWordAligned`;对不齐时退回普通排法)。同一行里读音词之间至少隔 `transliterationMinWordSpacing` em
    /// (AM 同名参数,值不知道,先取一个空格宽 0.25);读音折行之间多留 `transliterationLineHeightAdjustment` em(AM 同名,先 0)。
    public var transliterationSyllableSync: Bool = true
    public var transliterationWordAligned: Bool = true
    public var transliterationMinWordSpacing: Double = 0.25
    public var transliterationLineHeightAdjustment: Double = 0
    /// 读音和原文都显示时把读音放大当主句、原文缩到读音那一行(AM `prefersTransliteration`:「音乐」设置里的「Choose whether
    /// lyrics or pronunciation is shown larger when both appear」)。默认关(原文大)。
    public var prefersTransliteration: Bool = false
    /// 背景人声自己的译文、读音:字号(主唱字号的倍数,AM `translationFontBackgroundVocals` / `transliterationFontBackgroundVocals`;
    /// 值不知道,原版背景人声的读音跟主唱读音同一个字号,先照它),再乘的不透明度(跟背景人声一样淡,原版 0.6)。
    public var translationBackgroundVocalsFontScale: Double = 0.57
    public var transliterationBackgroundVocalsFontScale: Double = 0.6
    public var backgroundVocalsSecondaryAlpha: Double = 0.6
    /// 显示 / 隐藏译文、读音的弹簧(AM `showTranslationTransliterationSpringParameters` /
    /// `hideTranslationTransliterationSpringParameters`;值不知道,临时 m1 k100 c18,审计第 27 条)。歌词窗口开关时不重建,
    /// 副行按它淡入淡出,行高变化带来的位移交给换行弹簧(17 文档)。
    public var showTranslationTransliterationSpringParameters: StageSpringParameters = .line
    public var hideTranslationTransliterationSpringParameters: StageSpringParameters = .line

    // MARK: 间奏

    public var interlude = StageInterludeParameters()

    // MARK: 交互

    /// 手动滚动(审计第 14 条):停手后自动滚回当前行(AM `autoSnapAfterScroll`),停这么久(毫秒)才回(am-lyrics 5 s,待录屏)。
    /// 关掉自动回时,停手后到下一次换句才回(原版)。
    public var autoSnapAfterScroll: Bool = true
    public var userScrollResumeMs: Double = 5000
    /// 指针悬停的那一行(AM `highlightLabelAlpha` / `highlightView*`,审计第 37 条):整行不透明度 `highlightLabelAlpha`(原版 1)、
    /// 不糊;字后面垫一块圆角底:白色不透明度、圆角(em,不超过半高)、四周外扩(em;上下取 0.6 倍)。底块的值是现值,待实测。
    /// 底块淡入、淡出的时长(毫秒);景深跟着悬停变化时的响应(秒,原版 0.16s)。
    public var highlightLabelAlpha: Double = 1
    public var highlightViewBackgroundAlpha: Double = 0.1
    public var highlightViewCornerRadius: Double = 0.4
    public var highlightViewMargin: Double = 0.45
    public var highlightFadeInMs: Double = 160
    public var highlightFadeOutMs: Double = 250
    public var highlightDepthResponse: Double = 0.16
    /// 按下那一行缩到这个比例(AM `touchDownTransform`;值照 am-lyrics 的 0.96,审计第 38 条)和弹簧响应(秒)。
    public var touchDownTransform: Double = 0.96
    public var touchDownResponse: Double = 0.15
    /// 停手后吸附到行(AM `snapScrollToLines`):最近的一行对准锚位;停手这么久(毫秒)才吸。
    public var snapScrollToLines: Bool = true
    public var snapScrollDelayMs: Double = 150
    /// 隐藏已唱过的行(AM `hidePreviousLines`):锚上方的行淡掉,手动滚动时照常显示。AM 默认显示。
    public var hidePreviousLines: Bool = false
    /// 滚动条(AM `showsVerticalScrollIndicator`):原版对着 AM 量的自绘指示条,居左排时才画。灵动岛、悬浮歌词不画。
    public var showsVerticalScrollIndicator: Bool = false
    public var scrollIndicator = StageScrollIndicatorStyle()

    // MARK: 没有时间轴的整页、末尾小字

    /// 没有时间轴的整页(纯文本歌词,`StageStaticPage`):字号 = 跟唱时那一档 × 这个,字重比正文细这么几档,
    /// 整页一个不透明度(不分当前行、不填色)。取旧歌词窗口纯文本兜底那一档(0.62×、细三档)。
    public var staticFontScale: Double = 0.62
    public var staticWeightSteps: Int = 3
    public var staticTextAlpha: Double = 0.92
    /// 整页上下留的边(AM `staticTopContentInset` / `staticBottomContentInset`,按视口高度的比例):第一行行顶放在上边那一处;
    /// 手动往上滚时,内容底边最多停在离视口下缘这么远的地方。AM 的值不知道,先用旧窗口纯文本兜底那一档(0.1、0.25),待实测。
    public var staticTopContentInset: Double = 0.1
    public var staticBottomContentInset: Double = 0.25
    /// 原文空行(新的一段)多空出这么多 em(按整页字号)。
    public var staticStanzaGapEm: Double = 0.8
    /// 末尾小字(「自动生成」声明、创作者名单、「没有时间轴」的说明):名单字号 = 跟唱字号 × 这个,不小于下限;不透明度。
    /// 随歌词一起滚。值是现值(待实测,16 审计第 34 条)。
    public var footerFontScale: Double = 0.36
    public var footerMinFontSize: Double = 12
    public var footerTextAlpha: Double = 0.5
    /// 署名分两种字体(AM `writtenByFont` 标签、`songwritersNamesFont` 名单):字重,标签字号相对名单字号的倍数。
    public var writtenByFontWeight: String = "semibold"
    public var writtenByFontScale: Double = 1
    public var songwritersNamesFontWeight: String = "regular"
    /// 署名单独对齐(AM `songwritersTextAlignment`):auto = 跟歌词(`lineTextAlignment`,同原版),或 start / center / end。
    public var songwritersTextAlignment: String = "auto"
    /// 末尾小字吃不吃景深:按排在最后一句后面的那一行算距离,透明度、模糊同非当前行(原版的署名行就是这样)。
    /// 手动滚动时跟各行一样不糊。整页(没有时间轴)不分远近。
    public var footerFollowsDepth: Bool = true
    /// 「自动生成」声明(AM `automaticallyCreatedDisclaimerFont`):译文或读音是机器生成的、而且屏上画着时,末尾小字最前面写一句。
    /// 字号相对名单字号的倍数、字重。AM 的值不知道,待实测。
    public var automaticallyCreatedDisclaimerFontScale: Double = 0.9
    public var automaticallyCreatedDisclaimerFontWeight: String = "regular"

    // MARK: 时间

    public var timeline = StageTimelineConfig()
    public var clock = StageClock.Parameters()
    /// 减去输出设备延迟(`AudioOutputRoute.outputLatencySecs()`)。
    public var compensatesOutputLatency: Bool = true

    // MARK: 悬浮窗

    public var overlay = StageOverlayStyle()

    // MARK: 歌词窗口左栏「播放器」

    /// 左栏次级元素的颜色(原版对 AM 歌词页逐通道反解的几档,见 `StagePlayerPaneColors`)。只有歌词窗口用。
    public var playerPane = StagePlayerPaneColors()

    // MARK: 灵动岛

    /// 灵动岛专有的几项(副行、长句、多行歌词…),见 `StageNotchStyle`、14-notch-stage.md。别的表面不读。
    public var notch = StageNotchStyle()

    public init() {}

    /// 窗口的默认值:画滚动条(AM 的歌词页有)。
    public static let window: StageSurfaceParameters = {
        var p = StageSurfaceParameters()
        p.showsVerticalScrollIndicator = true
        return p
    }()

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
        // 未唱 0.65:当前句没唱到的部分(`selectedTextAlpha`)和还没开唱的当前句(`selectedUpcomingTextAlpha`)同一档。
        p.selectedTextAlpha = 0.65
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
        // 窗口照 AM 改了的几项,悬浮歌词保留原来的样子(悬浮歌词有自己的设计,16 审计第 49 条;18 文档):进选中按 90ms 淡进、
        // 译文间距 0.22、译文不分大小两档(以悬浮歌词设置里的「译文大小」为准)、背景人声 0.6 倍字号和原来那几档颜色
        // (整块 0.6 × 已唱 1 / 未唱 0.65 / 预览 0.62)、间奏点那一排 1.1em 高、暗点 0.25、点距 0.24。
        p.selectionInTauMs = 90
        p.translationSpacing = 0.22
        p.translationSmallFontScale = 0
        p.backgroundVocalsFontScale = 0.6
        p.lineProgressionBackgroundVocalsGradientAlpha = 0.6
        p.selectedBackgroundVocalsTextAlpha = 0.39
        p.selectedUpcomingBackgroundVocalsTextAlpha = 0.39
        p.deselectedBackgroundVocalsTextAlpha = 0.372
        p.interlude.instrumentalBreakViewHeight = 1.1
        p.interlude.dimAlpha = 0.25
        p.interlude.instrumentalBreakDotMargin = 0.24
        // 平时看不到下一句时(当前句带译文、或者预览关着)提前换句,新的一句开唱前就到位(用户定,08 文档 §11)。
        // 看得到下一句的歌、「淡入淡出」的换句、减弱动态效果时不提前(`StageOverlayScene.timelineConfig`)。
        p.timeline.lineChangeLeadMs = 450
        return p
    }()

    // MARK: 派生

    /// 软边、预填、长音强调门槛这些排版选项。
    public func layoutOptions(alignment: StageAlignment, background: Bool, lineSynced: Bool) -> StageLayoutOptions {
        var o = StageLayoutOptions(alignment: alignment)
        o.featherEm = lineProgressionGradientFeather
        o.longWordExtraFeatherEm = longWordExtraFeather
        o.cjkFeatherEm = cjkGradientFeather
        o.preWipeMaxGapMs = preWipeMaxGapMs
        o.preWipeMinMs = preWipeMinMs
        o.preWipeMaxMs = preWipeMaxMs
        o.preWipeHandoffLeadMs = preWipeHandoffLeadMs
        o.emphasisMinDurationMs = emphasisMinDurationMs
        o.emphasisMinLetters = emphasisMinLetters
        o.emphasisMaxLetters = emphasisMaxLetters
        o.emphasisGlyphStaggerMax = motion.emphasisGlyphStaggerMax
        o.emphasisGlyphStaggerSpan = motion.emphasisGlyphStaggerSpan
        o.riseDelayFraction = riseDelayFraction
        o.riseMaxDelayMs = riseMaxDelayMs
        o.isBackground = background
        o.lineSynced = lineSynced
        o.lineFinishMinFillMs = lineFinishMinFillMs
        return o
    }

    /// 带符号距离 d 的景深(不透明度, 模糊 em):d > 0 下方(还没唱到)、d < 0 上方(唱过)、0 = 选中的行。超出表尾按最后一项。
    public func depth(distance d: Int) -> (opacity: Double, blurEm: Double) {
        guard d != 0 else { return (1, 0) }
        let opacities = d > 0 ? depthOpacityBelow : depthOpacityAbove
        let blurs = d > 0 ? depthBlurBelow : depthBlurAbove
        let i = Int(min(d.magnitude, 1_000_000)) - 1
        let o = opacities.isEmpty ? 1 : opacities[min(i, opacities.count - 1)]
        let b = blurs.isEmpty ? 0 : blurs[min(i, blurs.count - 1)]
        return (o, lineBlurEnabled ? b : 0)
    }

    /// 主唱字号(规则见 `fontSizeWidthFactor`)。`inRegion`:歌词让到右边那一段(左栏露着)时按 `regionFontSizeWidthFactor`;
    /// `viewportHeight` > 0 时带上高度那一支(悬浮窗、灵动岛用固定字号,不传)。
    public func fontSize(columnWidth: Double, inRegion: Bool = false, viewportHeight: Double = 0) -> Double {
        if fixedFontSize > 0 { return fixedFontSize }
        let factor = inRegion ? regionFontSizeWidthFactor : fontSizeWidthFactor
        return StageFontSizeRule.size(columnWidth: columnWidth, viewportHeight: viewportHeight, widthFactor: factor,
                                      heightFactor: fontSizeHeightFactor, minimum: minFontSize, maximum: maxFontSize)
    }
}

/// 歌词窗口左栏次级元素的一档颜色:背景色相的提亮、低饱和版,不是半透明白(原版对 AM 歌词页逐通道反解,
/// `WebLyrics/AMVibrantColor.swift`)。色相取背景;饱和度 = min(上限, 背景饱和 × 倍数);亮度取 `brightness`,
/// `minContrast` ≥ 0 时再保证跟背景至少差这么多(`AMVibrancy.brightness`,提亮为主)。背景色调还没有时退回 `fallbackAlpha` 的
/// 半透明白。
public struct StageVibrancyTier: Codable, Equatable, Sendable {
    public var saturationScale: Double
    public var saturationCap: Double
    public var brightness: Double
    /// 跟背景的最小亮度差;< 0 = 不做对比度保护(控件类)。
    public var minContrast: Double
    public var fallbackAlpha: Double

    public init(saturationScale: Double, saturationCap: Double, brightness: Double, minContrast: Double, fallbackAlpha: Double) {
        self.saturationScale = saturationScale
        self.saturationCap = saturationCap
        self.brightness = brightness
        self.minContrast = minContrast
        self.fallbackAlpha = fallbackAlpha
    }
}

/// 歌词窗口左栏的颜色(16 审计第 42 条)。三档出自原版反解:歌手副行、时间行、进度已播段;轨道是原版的白 0.25;音量那一排
/// 照原版标题栏音量胶囊:轨道白 0.2、已填段白 0.8、喇叭白 0.9。都按普通混合画。
public struct StagePlayerPaneColors: Codable, Equatable, Sendable {
    /// 歌手 · 专辑那一行:倍数 0.5、上限 0.45、亮度 0.85,跟背景至少差 0.25。
    public var subtitle = StageVibrancyTier(saturationScale: 0.5, saturationCap: 0.45, brightness: 0.85, minContrast: 0.25,
                                            fallbackAlpha: 0.6)
    /// 时间行:倍数 0.62、上限 0.5、亮度 0.68,跟背景至少差 0.25。
    public var time = StageVibrancyTier(saturationScale: 0.62, saturationCap: 0.5, brightness: 0.68, minContrast: 0.25,
                                        fallbackAlpha: 0.6)
    /// 进度条已播段:倍数 0.5、上限 0.4、亮度 0.92;是控件,不做对比度保护。
    public var progressFill = StageVibrancyTier(saturationScale: 0.5, saturationCap: 0.4, brightness: 0.92, minContrast: -1,
                                                fallbackAlpha: 0.85)
    public var progressTrackAlpha: Double = 0.25
    public var volumeTrackAlpha: Double = 0.2
    public var volumeFillAlpha: Double = 0.8
    public var volumeIconAlpha: Double = 0.9

    public init() {}
}

/// 歌词窗口的滚动条:原版对着 AM 歌词页量的自绘指示条(旧 `LyricsScrollIndicator`:暗轨道 6pt + 白滑块 12pt、圆角胶囊,
/// 中心距窗口右缘 59pt,上留 90、下留 40;滑块高 = 轨道 × 视口 / 内容,不小于 40)。不跟文字一起加亮、不在渐隐里。
/// 露不露照 AM 的 `showsVerticalScrollIndicator`(UIKit 的滚动指示条):只在滚动时出现,停手 `lingerSeconds` 后淡出;系统设置
/// 里选了「始终显示滚动条」时一直露着。不再跟窗口「闲置时隐藏」的控件走(2026-11-30 用户反馈:关着那个设置时滚动条一直挂着)。
/// 换句时滑块沿整页那条弹簧过去,手动滚动时跟手。几何见 `StageScrollIndicatorLayout`。
public struct StageScrollIndicatorStyle: Codable, Equatable, Sendable {
    public var trackWidth: Double = 6
    public var thumbWidth: Double = 12
    /// 中心离视口右缘(点)。
    public var centerInsetFromRight: Double = 59
    public var topInset: Double = 90
    public var bottomInset: Double = 40
    public var minThumbHeight: Double = 40
    public var trackAlpha: Double = 0.08
    public var thumbAlpha: Double = 0.30
    /// 淡出、淡入的时长(秒,同旧窗口 `LyricsWindowChromeIdle`)。
    public var fadeOutSeconds: Double = 0.4
    public var fadeInSeconds: Double = 0.15
    /// 最后一次滚动之后还露多久再开始淡出(秒,UIKit 滚动指示条停手后约 1 秒消失)。
    public var lingerSeconds: Double = 1.0

    public init() {}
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

    /// 这首歌平时看不看得到下一句:预览一直显示;或者「无译文时」显示、而这首没有要显示的译文。
    public func previewsNextLine(in document: StageDocument, showTranslation: Bool) -> Bool {
        switch nextLinePreview {
        case "always": return true
        case "off": return false
        default: return !(showTranslation && document.lines.contains { !($0.translation ?? "").isEmpty })
        }
    }
}

/// 参数文件:`{"window": {…}, "overlay": {…}, "notch": {…}}`,各自只写要改的键,和默认值深合并。
public struct StageParameterSet: Equatable, Sendable {
    public var window: StageSurfaceParameters
    public var overlay: StageSurfaceParameters
    /// 灵动岛:收起 / 展开那一行和展开后的多行歌词都从这一节出(`NotchLyricsStyle.applied`)。
    public var notch: StageSurfaceParameters

    public init(window: StageSurfaceParameters = .window, overlay: StageSurfaceParameters = .overlaySurface,
                notch: StageSurfaceParameters = .notchSurface) {
        self.window = window
        self.overlay = overlay
        self.notch = notch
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
        if let n = object["notch"] as? [String: Any] {
            do { set.notch = try merge(StageSurfaceParameters.notchSurface, n) } catch { problems.append("notch: \(error)") }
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
            let notch: StageSurfaceParameters
        }
        guard let data = try? encoder.encode(Both(window: .window, overlay: .overlaySurface, notch: .notchSurface)) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
