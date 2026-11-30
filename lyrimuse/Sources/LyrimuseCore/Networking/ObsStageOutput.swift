import CoreGraphics
import Foundation

// OBS 输出(浏览器源)用歌词舞台离屏出帧(docs/research/lyrics-rewrite/15-obs-stage.md):两种样式、画布尺寸和倍数、
// 帧率、透明拼帧的几何、发给网页的 `layout` 消息、时间轴扣偏移、显隐规则。只有纯逻辑,出帧和网络在 App 的
// `WebLyrics/ObsStage.swift`。

/// OBS 输出的两种样式:悬浮歌词(透明底,跟悬浮歌词的设置走)、歌词窗口(跟歌词窗口的设置走)。
/// 同一个 OBS 服务、同一个端口,按路径分:悬浮歌词是根路径(旧的 OBS 链接不用改),歌词窗口是 `/window`。
public enum ObsStageStyle: String, CaseIterable, Sendable {
    case overlay, window

    /// 浏览器源的路径。
    public var path: String { self == .overlay ? "/" : "/window" }

    /// 请求路径 → 样式;别的路径 nil(404)。
    public init?(path: String) {
        switch path {
        case "/", "": self = .overlay
        case "/window", "/window/": self = .window
        default: return nil
        }
    }

    /// WebSocket 连接查询串里带样式的那一项。
    public static let queryKey = "s"

    /// 连接查询串 → 样式;缺了、认不出按悬浮歌词(旧页面、浏览器缓存的页面不带这一项)。
    public init(query: [String: String]) {
        self = query[Self.queryKey].flatMap(ObsStageStyle.init(rawValue:)) ?? .overlay
    }

    /// 帧在浏览器源里贴哪:悬浮歌词贴底(旧说明让浏览器源设成画布尺寸,扁的帧贴在画面底部),歌词窗口居中。
    public var anchor: String { self == .overlay ? "bottom" : "center" }
}

/// 输出尺寸(像素)。只认预设:浏览器源的宽高要跟它一致,随手填的数对不上 OBS 里的那一格。
public struct ObsStageSize: Hashable, Sendable, Identifiable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// 存盘和选项用的名字,如 `1920x540`。
    public var id: String { "\(width)x\(height)" }

    /// 悬浮歌词样式:默认是 1080p 画布的下半幅(扁的一条,省一半编码量);整幅 1920×1080 给把浏览器源设成画布尺寸的人。
    public static let overlayPresets: [ObsStageSize] = [
        .init(width: 1280, height: 360), .init(width: 1920, height: 540), .init(width: 2560, height: 720),
        .init(width: 3840, height: 1080), .init(width: 1920, height: 1080),
    ]
    /// 歌词窗口样式:常见的 OBS 画布尺寸。
    public static let windowPresets: [ObsStageSize] = [
        .init(width: 1280, height: 720), .init(width: 1920, height: 1080), .init(width: 2560, height: 1440),
        .init(width: 3840, height: 2160),
    ]
    public static let overlayDefault = ObsStageSize(width: 1920, height: 540)
    public static let windowDefault = ObsStageSize(width: 1920, height: 1080)

    public static func presets(for style: ObsStageStyle) -> [ObsStageSize] {
        style == .overlay ? overlayPresets : windowPresets
    }

    public static func defaultSize(for style: ObsStageStyle) -> ObsStageSize {
        style == .overlay ? overlayDefault : windowDefault
    }

    /// 存着的名字 → 这一样式的预设;缺了、坏了、不是这一样式的预设时按默认。
    public static func stored(_ raw: String?, style: ObsStageStyle) -> ObsStageSize {
        presets(for: style).first { $0.id == raw } ?? defaultSize(for: style)
    }
}

/// 输出帧率:24 / 30 / 60,默认 30(逐字填色、弹簧 30 帧已经顺,60 帧开销翻倍)。
public enum ObsStageFrameRate {
    public static let options = [24, 30, 60]
    public static let standard = 30

    /// 存着的值不是选项之一时按默认。
    public static func clamped(_ value: Int) -> Int { options.contains(value) ? value : standard }
}

/// 一路输出的画布:按点算的虚拟尺寸和倍数。画布宽固定 1280pt(倍数 = 输出宽 / 1280),字号、行距、左栏都按屏上同一套点数,
/// 倍数只决定栅格化多清楚:1920 宽是 1.5 倍,1080p 的画面上 1pt = 1.5px。
public struct ObsStageCanvas: Equatable, Sendable {
    public static let referenceWidth: Double = 1280

    public let pixelWidth: Int
    public let pixelHeight: Int
    public let scale: Double

    public init(pixelWidth: Int, pixelHeight: Int) {
        let w = max(2, pixelWidth), h = max(2, pixelHeight)
        self.pixelWidth = w
        self.pixelHeight = h
        scale = Double(w) / Self.referenceWidth
    }

    /// 画布的点尺寸(宽总是 1280)。
    public var pointSize: CGSize { CGSize(width: Double(pixelWidth) / scale, height: Double(pixelHeight) / scale) }
}

/// 一路输出这一次怎么画:渲染多大(像素)、透明时颜色和 alpha 怎么拼。透明的帧拼不进 H.264 的上限时按 0.75、0.5 缩小渲染,
/// 网页再放大到浏览器源的尺寸(只有 3840×2160 + 透明背景会碰到)。
public struct ObsStagePlan: Equatable, Sendable {
    public let style: ObsStageStyle
    /// 设置里选的尺寸(浏览器源该设成的宽高)。
    public let size: ObsStageSize
    public let frameRate: Int
    public let transparent: Bool
    /// 实际渲染的画布。
    public let canvas: ObsStageCanvas
    /// 透明时的拼帧几何;不透明时 nil。
    public let packing: ObsAlphaPacking?

    public init(style: ObsStageStyle, size: ObsStageSize, frameRate: Int, transparent: Bool) {
        self.style = style
        self.size = size
        self.frameRate = ObsStageFrameRate.clamped(frameRate)
        self.transparent = transparent
        var canvas = ObsStageCanvas(pixelWidth: size.width, pixelHeight: size.height)
        var packing: ObsAlphaPacking?
        if transparent {
            for factor in [1.0, 0.75, 0.5, 0.25] {
                let w = Self.even(Double(size.width) * factor), h = Self.even(Double(size.height) * factor)
                if let fitted = ObsAlphaPacking(width: w, height: h) {
                    canvas = ObsStageCanvas(pixelWidth: w, pixelHeight: h)
                    packing = fitted
                    break
                }
            }
        }
        self.canvas = canvas
        self.packing = packing
    }

    /// 编码器收的那一帧多大:透明时是拼好的,不透明时就是画布。
    public var encodedWidth: Int { packing?.packedWidth ?? canvas.pixelWidth }
    public var encodedHeight: Int { packing?.packedHeight ?? canvas.pixelHeight }

    static func even(_ v: Double) -> Int { max(2, Int(v / 2) * 2) }
}

/// 透明输出的拼帧:颜色(预乘后的 RGB)和 alpha(复制到三个通道)拼进一帧普通视频,网页在 WebGL 里合回预乘 alpha。
/// OBS 的浏览器源(CEF)不认带 alpha 的 HEVC,这样 H.264 硬件编解码照用。
///
/// 优先上下拼:alpha 区的起点 = 向上取 16 的倍数(颜色区高)+ 16,隔开一个宏块,色度下采样和去块滤波不会把一半串到另一半;
/// 总高取偶数(4:2:0)。上下拼放不下(任一边超过 4096,或宏块数超过 36864 —— H.264 5.1 / 5.2 级、苹果硬件编码器的上限)
/// 再试左右拼;都放不下返回 nil。坐标是像素,左上原点、y 向下。
public struct ObsAlphaPacking: Equatable, Sendable {
    public enum Arrangement: String, Sendable { case stacked, sideBySide }

    public static let gutter = 16
    public static let maxDimension = 4096
    public static let maxMacroblocks = 36864

    public let arrangement: Arrangement
    /// 两区都是 `width × height`(就是画布的像素尺寸)。
    public let width: Int
    public let height: Int
    /// 颜色区在左上角(0, 0);alpha 区的左上角。
    public let alphaX: Int
    public let alphaY: Int
    public let packedWidth: Int
    public let packedHeight: Int

    public init?(width: Int, height: Int) {
        guard width >= 2, height >= 2 else { return nil }
        let stackedY = Self.aligned(height) + Self.gutter
        let stackedHeight = Self.evenUp(stackedY + height)
        let sideX = Self.aligned(width) + Self.gutter
        let sideWidth = Self.evenUp(sideX + width)
        if Self.fits(width: width, height: stackedHeight) {
            arrangement = .stacked
            alphaX = 0
            alphaY = stackedY
            packedWidth = width
            packedHeight = stackedHeight
        } else if Self.fits(width: sideWidth, height: height) {
            arrangement = .sideBySide
            alphaX = sideX
            alphaY = 0
            packedWidth = sideWidth
            packedHeight = height
        } else {
            return nil
        }
        self.width = width
        self.height = height
    }

    /// 向上取 16 的倍数。
    public static func aligned(_ v: Int) -> Int { (v + 15) / 16 * 16 }

    static func evenUp(_ v: Int) -> Int { v % 2 == 0 ? v : v + 1 }

    /// 一帧放不放得进编码器:两边都不超过 4096,宏块数不超过 36864。
    public static func fits(width: Int, height: Int) -> Bool {
        guard width <= maxDimension, height <= maxDimension else { return false }
        return (aligned(width) / 16) * (aligned(height) / 16) <= maxMacroblocks
    }
}

/// App 发给 OBS 网页的文本消息(二进制的帧格式同副屏:`WebLyricsVideo` / 逐帧 JPEG)。
public enum ObsStageMessage {
    /// 帧的几何:`w` / `h` 是画布(网页画布按它一比一画,再等比缩进浏览器源),`anchor` 贴底还是居中,`color` / `alpha`
    /// 是解出来的那一帧里两个区的 `[x, y, w, h]`;不透明时没有 `alpha`。
    public static func layout(_ plan: ObsStagePlan) -> String {
        let w = plan.canvas.pixelWidth, h = plan.canvas.pixelHeight
        var o: [String: Any] = ["type": "layout", "style": plan.style.rawValue, "w": w, "h": h, "anchor": plan.style.anchor,
                                "fps": plan.frameRate]
        if let p = plan.packing {
            o["color"] = [0, 0, p.width, p.height]
            o["alpha"] = [p.alphaX, p.alphaY, p.width, p.height]
        } else {
            o["color"] = [0, 0, w, h]
        }
        guard let data = SafeSerialization.jsonData(o, options: [.sortedKeys]), let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        return text
    }
}

/// OBS 那条的时间轴。
public enum ObsStageTimeline {
    /// 要从歌词时间轴上扣掉多少毫秒:「全部播放器」那一档(蓝牙耳机这类设备侧的固定延迟,OBS 录的是进耳机之前的声音,扣了才
    /// 对得上);这个播放器单独配过偏移时那一档是播放器自己的偏差,照常算,不扣。单曲、电台两层不动。
    public static func deviceOffsetMs(bundleID: String?, playerOffsets: [String: Int], globalOffsetMs: Int) -> Int {
        if let bundleID, !bundleID.isEmpty, playerOffsets[bundleID] != nil { return 0 }
        return globalOffsetMs
    }
}

/// 悬浮歌词样式什么时候露出来。藏起来时整块淡出,不写状态句(「暂无歌词」「歌词引擎未运行」是给自己看的,不进直播画面)。
public enum ObsStageVisibility {
    /// 有一首在放、不在广告 / 口白里、没开「暂停时隐藏」或正在播。
    public static func overlayShows(hasTrack: Bool, onBreak: Bool, playing: Bool, hideWhenNotPlaying: Bool) -> Bool {
        hasTrack && !onBreak && (playing || !hideWhenNotPlaying)
    }

    /// 淡入淡出用的秒数。
    public static let fadeSeconds = 0.35

    /// 透明度往目标走一步(线性,`fadeSeconds` 走完全程)。
    public static func stepOpacity(_ current: Double, toward target: Double, dt: Double) -> Double {
        let step = max(0, dt) / fadeSeconds
        if current < target { return min(target, current + step) }
        return max(target, current - step)
    }
}

/// 悬浮歌词样式的面板摆在画布哪:宽高照屏上那块面板(`StageOverlayGeometry.panelSize`,「屏幕」换成画布,高度最多占满画布),
/// 水平居中;内容底边离画布底边 `bottomOffsetFraction`(同屏上的默认位置),放不下就贴底。点,左上原点、y 向下。
public enum ObsStageOverlayLayout {
    public static func panelFrame(canvas: CGSize, fontSize: CGFloat, style: StageOverlayStyle) -> CGRect {
        let size = StageOverlayGeometry.panelSize(visible: CGRect(origin: .zero, size: canvas), fontSize: fontSize,
                                                  maxWidthFraction: style.maxWidthFraction, paddingEm: style.padding,
                                                  capacityEm: style.capacityEm, maxHeightFraction: 1)
        let padding = CGFloat(style.padding) * fontSize
        let fraction = CGFloat(min(0.5, max(0, style.bottomOffsetFraction.isFinite ? style.bottomOffsetFraction : 0.1)))
        let maxY = min(canvas.height, canvas.height * (1 - fraction) + padding)
        let height = max(0, min(size.height, maxY))
        let width = min(size.width, canvas.width)
        return CGRect(x: ((canvas.width - width) / 2).rounded(), y: (maxY - height).rounded(), width: width, height: height.rounded())
    }
}

/// 歌词窗口样式的选项(OBS 自己的两项):左栏只画封面和歌名(播放控制、进度条、音量在直播画面里点不了,不画),透明背景。
public struct ObsStageWindowOptions: Equatable, Sendable {
    public var showsArtwork: Bool
    public var transparent: Bool

    public init(showsArtwork: Bool = true, transparent: Bool = false) {
        self.showsArtwork = showsArtwork
        self.transparent = transparent
    }

    /// 左栏:封面开关跟这一项走,播放控制一律不画。
    public var paneOptions: LyricsWindowPaneOptions {
        LyricsWindowPaneOptions(showsArtwork: showsArtwork, showsControls: false, autoHidesControls: false)
    }
}
