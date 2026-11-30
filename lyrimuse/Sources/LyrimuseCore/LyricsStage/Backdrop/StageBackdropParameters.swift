import Foundation

/// 舞台背景的配色:暗色压黑按 `factorForDarkMode`,亮色按 `factorForLightMode`。
public enum StageBackdropColorScheme: String, Codable, Sendable, CaseIterable {
    case dark
    case light

    /// 着色器里的 `schemeMix`:暗 = 1、亮 = 0,两个系数之间按它插值(切换配色时它在两端之间走一段过渡)。
    public var mixValue: Double { self == .dark ? 1 : 0 }
}

/// 歌词舞台 Metal 背景的全部参数。
///
/// 前一组字段名照抄 Music.app 背景着色器的 uniform 结构(`docs/research/lyrics-rewrite/01-apple-music-native.md`
/// 证据 3:`meshWarpTimeScale`、`saturation`、`whiteScrimAlpha`、`blackScrimAlpha`、`factorForDarkMode`、
/// `factorForLightMode`、`floor`、`ceiling`、`models[3]{mtx, timeScale}`),对照调参时名字一一对得上。取证只拿到名字、
/// 拿不到数值,默认值取 Lyrimuse 对着 macOS Music 截图拟合的那一套(`AMBackdrop`):3 份副本半边长 1.4 / 0.7 / 0.7、
/// 周期 240 / 140 / 180 秒、第三份跟着第一份公转;提饱和 2.4(AM 宽窗口那一档);压黑 0.35(`AMBackdrop` 逐份压到
/// 0.65 / 0.6425 / 0.635,即每往上一份多压 0.0075);混 10% 白;最后过压红 / 蓝的色表。`AMBackdrop` 为了补「先模糊
/// 后叠」拟合出来的对比度 1.07、饱和 2.3 这里不用:Metal 版照 AM 的顺序先叠后模糊。iOS 那几家(Lyricify / YouLy+)的
/// 周期是 120 / 70 / 90 秒,比例相同、绝对值差一倍,要对照 iOS 时改 `models[i].timeScale`。
///
/// 2026-11-30 起按「离 Apple Music 原版最近」补齐(`docs/research/lyrics-rewrite/20-am-parity-backdrop.md`,审计第 43–47 条):
/// 饱和度和模糊按窗口宽窄分档、扭曲改到模糊之后、换封面 0.5 秒线性、换歌按歌名哈希定起始转角、暗 / 亮两套系数跟 App
/// 的外观走。这些值都在下面有名字,等录屏校准时只改数字。
///
/// 调参:`<数据目录>/lyrimuse-stage-backdrop.json`(`StageBackdropTuning`)里写了哪个键就覆盖哪个,没写的不动;
/// `models` 按下标逐份合并(`[{}, {"timeScale": 70}]` 只改第二份的周期)。视图按 mtime 每秒看一次这个文件,存盘即生效。
public struct StageBackdropParameters: Codable, Equatable, Sendable {
    /// 一份封面副本。单位:视图长边的一半 = 1,y 向上,原点在视图中心(同 `AMBackdrop.Layer`)。
    public struct Model: Codable, Equatable, Sendable {
        /// 副本(正方形)的半边长。
        public var halfSide: Double
        /// 副本中心相对视图中心的偏移(公转之前)。
        public var offsetX: Double
        public var offsetY: Double
        /// 自转一整圈的秒数(Apple 的 `models[i].timeScale`)。
        public var timeScale: Double
        /// 跟着哪一份一起绕视图中心公转(nil = 不公转);只能指向排在它前面的副本。
        public var parent: Int?

        public init(halfSide: Double, offsetX: Double, offsetY: Double, timeScale: Double, parent: Int? = nil) {
            self.halfSide = halfSide
            self.offsetX = offsetX
            self.offsetY = offsetY
            self.timeScale = timeScale
            self.parent = parent
        }
    }

    /// Music.app 的 uniform 里正好 3 份模型。
    public static let modelCount = 3

    /// macOS Music 的三份副本(`AMBackdrop.layers` 的几何与周期)。
    public static let macOSModels: [Model] = [
        Model(halfSide: 1.4, offsetX: 0, offsetY: 0, timeScale: 240),
        Model(halfSide: 0.7, offsetX: -0.25, offsetY: 0.15, timeScale: 140),
        Model(halfSide: 0.7, offsetX: 0.7, offsetY: 0.7, timeScale: 180, parent: 0),
    ]

    // MARK: - 与 Music.app uniform 同名

    /// 网格扭曲的时间尺度(秒,AM 的 `meshWarpTimeScale`):扭曲在原样和扭满之间往返,一个来回 2 × meshWarpTimeScale 秒
    /// (`StageBackdropMeshWarp.phase`)。5 取自 Lyricify-Backgrounds 着色器里同名常量(iOS 歌词态 10 秒一个往返)。
    /// 模糊之前那层正弦位移(`meshWarpAmplitude`,默认关)也按它定速度。
    public var meshWarpTimeScale = 5.0
    /// 提饱和倍数(宽窗口那一档),Rec.709 亮度权重,在 sRGB 编码值上算(同 AM)。2.4 是原版从 AM 的渲染器读到、
    /// 注释写明「宽窗口那一档」的值;窄窗口那一档见 `portraitSaturation`。
    public var saturation = 2.4
    /// 混白:颜色朝白插这么多(压黑之后)。
    public var whiteScrimAlpha = 0.1
    /// 压黑:颜色乘 1 − blackScrimAlpha × 配色系数。
    public var blackScrimAlpha = 0.35
    /// 暗色配色时乘在 `blackScrimAlpha` 上的系数。
    public var factorForDarkMode = 1.0
    /// 亮色配色时乘在 `blackScrimAlpha` 上的系数。Lyricify iOS 版的压黑暗色 0.4、亮色 1/3,比值即 0.8333。
    public var factorForLightMode = 0.8333
    /// 输出逐通道下限 / 上限(抖动之后夹)。Lyricify iOS 版用 0.07 / 0.97;`AMBackdrop` 拟合的 macOS 色表把纯绿留在
    /// (0, 1, 0),说明 macOS 这一档不夹,默认 0 / 1。
    public var floor = 0.0
    public var ceiling = 1.0
    /// 三份副本(Apple 的 `models[3]`)。不足 3 份按默认补齐,多的丢掉。
    public var models: [Model] = StageBackdropParameters.macOSModels

    // MARK: - Lyrimuse 自己的渲染参数

    /// 转速倍数(1 = 按 `timeScale` 的周期转)。
    public var rotationScale = 1.0
    /// 顺时针转(`AMBackdrop` 对着 AM 核过:AM 是顺时针)。
    public var clockwise = true
    /// 每往上一份副本多压暗的比例(`AMBackdrop` 0.65 → 0.6425 → 0.635,相对第一份每份约 1.15%)。
    public var modelShadeStep = 0.0115
    /// 模糊之前那层低频正弦位移的幅度(单位同 `Model`,视图长边一半 = 1)。这是 Lyrimuse 自己加的;AM(照 Lyricify)
    /// 扭的是模糊之后的画面(`meshWarpStrength` 那一套),所以默认 0 = 关,留着只为对照。
    public var meshWarpAmplitude = 0.0
    /// 上面那层正弦位移的空间频率倍数(越大起伏越密)。
    public var meshWarpFrequency = 1.0
    /// 模糊 σ(点,宽窗口那一档)。AM 按绝对点数取、不随窗口缩放(`AMBackdrop.blurSigmaPoints`);窄窗口那一档见
    /// `portraitBlurSigmaPoints`。
    public var blurSigmaPoints = 120.0
    /// 大于 0 时 σ 按视图宽度折算:σ = blurSigmaPoints × 宽 / blurReferenceWidth(`AMBackdrop.referenceWidth` 是 1100)。
    public var blurReferenceWidth = 0.0
    /// 离屏低分辨率面每个纹素对应多少点(7 ≈ Lyricify 的 ÷7.53,落在 1/6–1/8 之间)。σ 折成纹素超过
    /// `StageBackdropLayout.maxSigmaTexels` 时自动再降分辨率。
    public var offscreenPointsPerTexel = 7.0
    /// 副本边缘的羽化宽度(离屏纹素)。0 = 硬边。
    public var edgeFeatherTexels = 1.0
    /// 换封面的交叉过渡时长(秒);在模糊之前按 `textureTransitionMix` 混新旧两张封面。0.5 秒线性取自 Lyricify
    /// (AM 的时长和曲线都不知道,临时,审计第 45 条)。
    public var textureTransitionDuration = 0.5
    /// 过渡曲线:false = 线性(Lyricify),true = ease-in-out(cubic-bezier 0.42, 0, 0.58, 1)。
    public var textureTransitionEasesInOut = false
    /// 切换暗 / 亮配色的过渡时长(秒)。
    public var colorSchemeTransitionDuration = 0.35
    /// 压红 / 蓝色表的强度(0 = 不过色表,1 = 照 `AMBackdrop.lutCorrect`)。
    public var gradeStrength = 1.0
    /// 抖动幅度(8 位最低有效位,三角分布,峰值 ±ditherStrength)。浮点输出时不抖。
    public var ditherStrength = 1.0
    /// 背景帧率上限。
    public var framesPerSecond = 30.0

    // MARK: 按窗口宽窄分档(审计第 43 条)

    /// 窄窗口那一档的提饱和倍数。宽窗口那一档是 `saturation`(2.4)。窄窗口的值原版没留下,取 YouLy+ iPad 背景歌词态
    /// 竖屏的 2.0:它横屏那一档正好也是 2.4、模糊 σ 120 点,跟原版从 AM 读到的宽窗口两项一致。
    public var portraitSaturation = 2.0
    /// 窄窗口那一档的模糊 σ(点):YouLy+ 歌词态竖屏 85(横屏 120 = `blurSigmaPoints`)。
    public var portraitBlurSigmaPoints = 85.0
    /// 宽窄的分界(宽 / 高):高于它按宽窗口那一档(YouLy+ 按宽 > 高算横屏)。
    public var orientationAspect = 1.0
    /// 分界两侧这么宽的比例范围内两档平滑过渡(宽 / 高之差,中心在 `orientationAspect`),拖着改窗口比例时不跳。
    public var orientationBlend = 0.1

    // MARK: 网格扭曲(审计第 44 条,模糊之后)

    /// 扭曲强度(0 = 不扭,1 = 控制点走满)。结构照 Lyricify 的歌词态「pinch」:控制点网格 → 规则网格上的 Catmull–Clark
    /// 细分(极限是双三次 B 样条)→ 在原样和扭满之间按 smoothstep(三角波) 往返 → 扭的是已经模糊好的那张面。
    /// 控制点数据是我们自己生成的(`StageBackdropMeshWarp.offsets`),不用 Lyricify 的预设(可能源自 Apple)。
    public var meshWarpStrength = 1.0
    /// 自己生成的那份控制点数据的幅度(视图宽 / 高为 1;`StageBackdropMeshWarp.offsets`)。0.24 时位移均方根约 0.11、
    /// 最大约 0.23,落在 Lyricify 横屏预设的范围里(均方根 0.10–0.17)。待录屏校准。
    public var meshWarpDisplacement = 0.24
    /// 边上的控制点往外推多少(相对 `meshWarpDisplacement`):画面边上取样只往里收,不出模糊面。
    public var meshWarpEdgePush = 0.25
    /// 控制点网格的列数、行数(Lyricify 横屏 9×9、竖屏 6×6;我们两种方向都用 9×9,过分界时不换网格、画面不跳)。
    public var meshWarpColumns = 9
    public var meshWarpRows = 9
    /// 扭曲时只取模糊面中间多大一块(宽窗口 / 窄窗口;Lyricify 横屏 0.8、竖屏 1),给控制点位移留边。
    public var meshWarpLandscapeTextureScale = 0.8
    public var meshWarpPortraitTextureScale = 1.0

    // MARK: 换歌时的转角(审计第 46 条)

    /// 换歌时新封面从哪个转角起转:true = 照原版按「歌手|歌名」的 FNV-1a 哈希定(`StageBackdropPhase`,同一首歌每次
    /// 一样);false = 接着当前角度转。暂停时转动冻结(原版、AM 一样)。
    public var phasePerTrack = true
    /// 起转时刻对它取余(秒):三份周期 240 / 140 / 180 的最小公倍数(原版 `AMBackdrop.cycle`)。
    public var trackPhaseCycleSeconds = 5040.0

    // MARK: 暗 / 亮两套系数(审计第 47 条)

    /// 背景的暗 / 亮配色跟 App 的外观走(浅色 → `factorForLightMode`),同 AM 的背景按外观分两套系数。
    /// 歌词窗口本身固定深色(白字)不变。false = 只认嵌入方设的 `colorScheme`。
    public var followsAppAppearance = true

    // MARK: 低频脉冲(「随音乐律动」,`StageBackdropPulseFollower`)

    /// 脉冲满格时三份副本放大多少(Lyricify 的 `ImagePulseIntensity`):缩放 = 1 + 强度 × 脉冲² × 倍数。
    public var bassPulseIntensity = 0.33
    /// 倍数(Lyricify 的设置 `BassPulseScale`,它默认 1)。0 = 不跳。默认 0.45:强的底鼓到 1.147,混音里每拍起落约 0.14,
    /// 跟 Lyricify 默认那一档每拍的起落差不多(它回落慢,起落 0.13–0.15 叠在一直放大着的 +15–25% 上;这里每拍落回 1)。
    /// 0.6 / 1 时每拍放大到 1.20 / 1.33,2 Hz 地一下一下胀,看久了晃眼。见 12-backdrop-audio-pulse.md §4。
    public var bassPulseScale = 0.45
    /// 脉冲回落、追上去的时间常数(秒)。Lyricify 每帧把目标乘 0.98、往目标追 50%,它按 60 fps 走合 0.825 / 0.024 秒,
    /// 两拍之间落不下去(120 BPM 的底鼓串看着像一直放大着);这里按 120 fps 走:0.4125 / 0.012 秒。
    public var bassPulseReleaseSeconds = 0.4125
    public var bassPulseAttackSeconds = 0.012
    /// 有脉冲时的帧率;没有时照旧 `framesPerSecond`。
    public var bassPulseFramesPerSecond = 60.0
    /// 取结果的时刻比「显示时刻 − 输出延迟」往后挪多少秒,补检测和平滑的滞后(底鼓到画面升到一半约 44 ms)。只在结果
    /// 已经到了时有用:蓝牙、AirPlay 这类输出延迟上百毫秒的设备整个补回来;内建扬声器(十几毫秒)补不了,取最新的。
    /// 宁可画面略早:画面早于声音比晚于声音难察觉得多。
    public var bassPulseLeadSeconds = 0.04
    /// 脉冲时压黑减轻的比例(压黑 × (1 − 它 × 脉冲),0 = 只缩放、不提亮)。默认不联动:只缩放时一拍里整体亮度变化
    /// 在 ±4% 以内;提亮 0.15 时每拍整体亮度 +7–10%,一闪一闪,还会跟着改歌词(plusLighter 叠在背景上)的对比度。
    public var bassPulseBrightness = 0.0
    /// 封面缩成多大的正方形纹理(AM 是 128²)。
    public var artworkSide = 128
    /// 最终合成相对视图实际像素的分辨率(1 = 满分辨率)。
    public var drawableScale = 1.0
    /// 没有封面时的中性渐变:上端、下端颜色(sRGB 编码值)。
    public var neutralTop: [Double] = [0.34, 0.35, 0.39]
    public var neutralBottom: [Double] = [0.13, 0.13, 0.15]

    public init() {}

    /// macOS Music 那一套默认值。
    public static let macOS = StageBackdropParameters()

    // MARK: - 夹到安全范围

    /// 每个字段夹到能正常渲染的范围:非有限数回默认值,副本补齐到 3 份,`parent` 只许指向前面的副本。
    public func sanitized() -> StageBackdropParameters {
        let d = StageBackdropParameters()
        var p = self
        func clamp(_ v: Double, _ lo: Double, _ hi: Double, _ fallback: Double) -> Double {
            v.isFinite ? min(hi, max(lo, v)) : fallback
        }
        p.meshWarpTimeScale = clamp(p.meshWarpTimeScale, 0.1, 100_000, d.meshWarpTimeScale)
        p.saturation = clamp(p.saturation, 0, 8, d.saturation)
        p.whiteScrimAlpha = clamp(p.whiteScrimAlpha, 0, 1, d.whiteScrimAlpha)
        p.blackScrimAlpha = clamp(p.blackScrimAlpha, 0, 1, d.blackScrimAlpha)
        p.factorForDarkMode = clamp(p.factorForDarkMode, 0, 4, d.factorForDarkMode)
        p.factorForLightMode = clamp(p.factorForLightMode, 0, 4, d.factorForLightMode)
        p.floor = clamp(p.floor, 0, 1, d.floor)
        p.ceiling = clamp(p.ceiling, p.floor, 16, d.ceiling)
        var models = Array(p.models.prefix(Self.modelCount))
        while models.count < Self.modelCount { models.append(d.models[models.count]) }
        for i in models.indices {
            let fallback = d.models[i]
            models[i].halfSide = clamp(models[i].halfSide, 0.01, 8, fallback.halfSide)
            models[i].offsetX = clamp(models[i].offsetX, -8, 8, fallback.offsetX)
            models[i].offsetY = clamp(models[i].offsetY, -8, 8, fallback.offsetY)
            models[i].timeScale = clamp(models[i].timeScale, 1, 1_000_000, fallback.timeScale)
            if let parent = models[i].parent, !(0..<i).contains(parent) { models[i].parent = nil }
        }
        p.models = models
        p.rotationScale = clamp(p.rotationScale, -64, 64, d.rotationScale)
        p.modelShadeStep = clamp(p.modelShadeStep, 0, 0.3, d.modelShadeStep)
        p.meshWarpAmplitude = clamp(p.meshWarpAmplitude, 0, 0.5, d.meshWarpAmplitude)
        p.meshWarpFrequency = clamp(p.meshWarpFrequency, 0, 8, d.meshWarpFrequency)
        p.blurSigmaPoints = clamp(p.blurSigmaPoints, 0, 2000, d.blurSigmaPoints)
        p.blurReferenceWidth = clamp(p.blurReferenceWidth, 0, 100_000, d.blurReferenceWidth)
        p.offscreenPointsPerTexel = clamp(p.offscreenPointsPerTexel, 1, 64, d.offscreenPointsPerTexel)
        p.edgeFeatherTexels = clamp(p.edgeFeatherTexels, 0, 8, d.edgeFeatherTexels)
        p.textureTransitionDuration = clamp(p.textureTransitionDuration, 0, 10, d.textureTransitionDuration)
        p.portraitSaturation = clamp(p.portraitSaturation, 0, 8, d.portraitSaturation)
        p.portraitBlurSigmaPoints = clamp(p.portraitBlurSigmaPoints, 0, 2000, d.portraitBlurSigmaPoints)
        p.orientationAspect = clamp(p.orientationAspect, 0.1, 10, d.orientationAspect)
        p.orientationBlend = clamp(p.orientationBlend, 0, 4, d.orientationBlend)
        p.meshWarpStrength = clamp(p.meshWarpStrength, 0, 2, d.meshWarpStrength)
        p.meshWarpDisplacement = clamp(p.meshWarpDisplacement, 0, 0.5, d.meshWarpDisplacement)
        p.meshWarpEdgePush = clamp(p.meshWarpEdgePush, 0, 1, d.meshWarpEdgePush)
        p.meshWarpColumns = min(StageBackdropMeshWarp.maxSide, max(2, p.meshWarpColumns))
        p.meshWarpRows = min(StageBackdropMeshWarp.maxSide, max(2, p.meshWarpRows))
        p.meshWarpLandscapeTextureScale = clamp(p.meshWarpLandscapeTextureScale, 0.1, 1, d.meshWarpLandscapeTextureScale)
        p.meshWarpPortraitTextureScale = clamp(p.meshWarpPortraitTextureScale, 0.1, 1, d.meshWarpPortraitTextureScale)
        p.trackPhaseCycleSeconds = clamp(p.trackPhaseCycleSeconds, 1, 1_000_000, d.trackPhaseCycleSeconds)
        p.colorSchemeTransitionDuration = clamp(p.colorSchemeTransitionDuration, 0, 10, d.colorSchemeTransitionDuration)
        p.gradeStrength = clamp(p.gradeStrength, 0, 1, d.gradeStrength)
        p.ditherStrength = clamp(p.ditherStrength, 0, 4, d.ditherStrength)
        p.framesPerSecond = clamp(p.framesPerSecond, 1, 120, d.framesPerSecond)
        p.bassPulseIntensity = clamp(p.bassPulseIntensity, 0, 1, d.bassPulseIntensity)
        p.bassPulseScale = clamp(p.bassPulseScale, 0, 10, d.bassPulseScale)
        p.bassPulseReleaseSeconds = clamp(p.bassPulseReleaseSeconds, 0.05, 5, d.bassPulseReleaseSeconds)
        p.bassPulseAttackSeconds = clamp(p.bassPulseAttackSeconds, 0.005, 0.2, d.bassPulseAttackSeconds)
        p.bassPulseFramesPerSecond = clamp(p.bassPulseFramesPerSecond, 1, 120, d.bassPulseFramesPerSecond)
        p.bassPulseLeadSeconds = clamp(p.bassPulseLeadSeconds, -0.25, 0.25, d.bassPulseLeadSeconds)
        p.bassPulseBrightness = clamp(p.bassPulseBrightness, 0, 0.5, d.bassPulseBrightness)
        p.artworkSide = min(512, max(16, p.artworkSide))
        p.drawableScale = clamp(p.drawableScale, 0.25, 1, d.drawableScale)
        func color(_ c: [Double], _ fallback: [Double]) -> [Double] {
            c.count == 3 && c.allSatisfy({ $0.isFinite }) ? c.map { min(1, max(0, $0)) } : fallback
        }
        p.neutralTop = color(p.neutralTop, d.neutralTop)
        p.neutralBottom = color(p.neutralBottom, d.neutralBottom)
        return p
    }

    /// 顶层的全部键名(覆盖文件里出现别的键时报出来,多半是拼错了)。
    public static let keyNames: Set<String> = {
        guard let data = try? JSONEncoder().encode(StageBackdropParameters()),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return Set(object.keys)
    }()
}

/// 调参文件里的一份覆盖:原样留着 JSON,套到哪一套参数上都只改文件里写了的键。
public struct StageBackdropOverrides: Equatable, Sendable {
    /// 文件原文(顶层必须是 JSON 对象)。
    public let json: Data
    /// 顶层里不认识的键(按字母排),给日志用。
    public let unknownKeys: [String]

    /// 顶层不是 JSON 对象时 nil。
    public init?(data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else { return nil }
        json = data
        unknownKeys = dictionary.keys.filter { !StageBackdropParameters.keyNames.contains($0) }.sorted()
    }

    /// 把覆盖套到 `base` 上:字典按键递归合并,数组按下标逐个合并(覆盖里没写到的下标留 base 的),别的值整个替换;
    /// 合并完再夹一遍范围。值的类型不对(比如数字写成了字符串)时整份解不开,返回 nil。
    public func applied(to base: StageBackdropParameters) -> StageBackdropParameters? {
        guard let over = try? JSONSerialization.jsonObject(with: json),
              let baseData = try? JSONEncoder().encode(base),
              let baseObject = try? JSONSerialization.jsonObject(with: baseData) else { return nil }
        guard let data = SafeSerialization.jsonData(Self.merge(baseObject, over)),
              let decoded = try? JSONDecoder().decode(StageBackdropParameters.self, from: data) else { return nil }
        return decoded.sanitized()
    }

    static func merge(_ base: Any, _ over: Any) -> Any {
        if let b = base as? [String: Any], let o = over as? [String: Any] {
            var out = b
            for (key, value) in o { out[key] = b[key].map { merge($0, value) } ?? value }
            return out
        }
        if let b = base as? [Any], let o = over as? [Any] {
            let head = o.enumerated().map { i, value in i < b.count ? merge(b[i], value) : value }
            return o.count < b.count ? head + b[o.count...] : head
        }
        return over
    }
}

/// 调参文件 `<数据目录>/lyrimuse-stage-backdrop.json`。
public enum StageBackdropTuning {
    public static let fileName = "lyrimuse-stage-backdrop.json"
    public static var fileURL: URL { LyrimusePaths.configFile(fileName) }

    /// 按 mtime 缓存的那份覆盖:文件没变只 stat 一次。会碰磁盘,别在主线程读。
    public static let file = MTimeCachedFile<StageBackdropOverrides>(url: LyrimusePaths.configFile(fileName)) {
        StageBackdropOverrides(data: $0)
    }
}
