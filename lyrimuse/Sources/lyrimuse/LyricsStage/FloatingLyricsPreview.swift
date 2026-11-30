import AppKit
import ImageIO
import LyrimuseCore
import QuartzCore
import SwiftUI

/// 设置页悬浮歌词预览垫在下面的背景:深色、浅色、照片(桌面墙纸,读不到时用一张程序画的花纹)。看看阴影在各种底上读不读得清。
enum FloatingLyricsPreviewBackdrop: String, CaseIterable, Identifiable {
    case dark, light, photo

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: return L10n.t("深色")
        case .light: return L10n.t("浅色")
        case .photo: return L10n.t("照片")
        }
    }
}

/// 预览里放的示例歌词:两位演唱者轮流唱(对唱分左右),循环播放。文字是自我说明的句子(随界面语言,跟歌词窗口预览同几条词条),
/// 不是哪首歌的歌词。第三句带读音、不带译文,其余带译文:「下一句」选「无译文时」(默认)时唱第三句的时候下面露出下一句,
/// 「文字」组里译文、读音、下一句三种大小在预览里都看得到。
enum FloatingLyricsSample {
    static let lineMs = 3_600
    static let gapMs = 400
    static let lineCount = 4
    static var loopMs: Double { Double(lineCount * (lineMs + gapMs)) }

    @MainActor
    static func document() -> StageDocument {
        let texts: [(agent: String, text: String, translation: String?, transliteration: String?)] = [
            ("v1", L10n.t("第一位演唱者的一句歌词"), L10n.t("这里是译文示例"), nil),
            ("v2", L10n.t("第二位演唱者接着唱"), L10n.t("这里是译文示例"), nil),
            ("v1", L10n.t("这里是一句歌词示例"), nil, L10n.t("这里是读音示例")),
            ("v2", L10n.t("这里是下一句歌词示例"), L10n.t("这里是译文示例"), nil),
        ]
        var lines: [StageLine] = []
        for (i, entry) in texts.enumerated() {
            let begin = i * (lineMs + gapMs) + 200
            let main = syllables(entry.text, beginMs: begin, durationMs: lineMs - 400)
            lines.append(StageLine(index: i, key: "L\(i + 1)", beginMs: begin, endMs: begin + lineMs - 200, agentID: entry.agent,
                                   main: main, translation: entry.translation,
                                   transliteration: entry.transliteration.map { StageTransliteration(text: $0) }))
        }
        return StageDocument(timing: .word, durationMs: Int(loopMs),
                             agents: [StageAgent(id: "v1", kind: .person), StageAgent(id: "v2", kind: .person)], lines: lines)
    }

    /// 一句的音节:有空格的文字按词分,没有空格的(中日韩、泰文)按字分;时间平分。
    static func syllables(_ text: String, beginMs: Int, durationMs: Int) -> [StageSyllable] {
        let words = text.split(separator: " ").map(String.init)
        let spaced = words.count > 1
        let units = spaced ? words : text.map { String($0) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !units.isEmpty else { return [] }
        let step = max(80, durationMs / units.count)
        return units.enumerated().map { k, unit in
            StageSyllable(text: unit, beginMs: beginMs + k * step, endMs: beginMs + (k + 1) * step,
                          spaceAfter: spaced && k < units.count - 1)
        }
    }
}

/// 预览的数据源:示例歌词,循环播放。
@MainActor
final class FloatingLyricsPreviewSource: StageSource {
    private(set) var document: StageDocument
    private(set) var documentVersion = 1
    let artwork: CGImage? = nil
    let artworkVersion = 0
    private let start = CACurrentMediaTime()

    init() {
        document = FloatingLyricsSample.document()
    }

    func sample(now: CFTimeInterval) -> StageSourceSample {
        let t = ((now - start) * 1000).truncatingRemainder(dividingBy: FloatingLyricsSample.loopMs)
        return StageSourceSample(timeMs: t, rate: 1, playing: true)
    }
}

/// 预览本体:跟真悬浮歌词同一个场景(`StageOverlayScene`,同一套图层、阴影、换句),按主屏上真面板的尺寸排,整体缩小到预览框里
/// —— 折行、字号、留白的比例跟屏幕上一样。背景一层,换背景当场换。
///
/// 开着「随背景自动调整」时,预览的阴影也按它自己的背景调:把字背后那一块背景(预览自己画的图,不读屏幕、不要权限)
/// 缩成跟真机取样器一样的亮度网格交给场景,深色 / 浅色 / 照片之间切换时能直接看到阴影缓缓变轻变重。
@MainActor
final class FloatingLyricsPreviewNSView: NSView {
    private let backdropLayer = CALayer()
    private let stage = CALayer()
    let scene: StageOverlayScene
    private let source = FloatingLyricsPreviewSource()
    private var clock = StageClock()
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var documentLoaded = false
    private var photo: CGImage?
    private var params: StageSurfaceParameters
    var backdrop: FloatingLyricsPreviewBackdrop = .dark {
        didSet { if oldValue != backdrop { updateBackdrop() } }
    }
    /// 第一次交网格时直接落位(打开设置页时不从固定强度缓一遍),之后换背景才缓过去。
    private var backdropApplied = false
    private var stageRect = CGRect.zero

    init(params: StageSurfaceParameters) {
        self.params = params
        scene = StageOverlayScene(params: params)
        clock = StageClock(parameters: params.clock)
        super.init(frame: .zero)
        let host = CALayer()
        host.masksToBounds = true
        host.cornerRadius = 12
        host.cornerCurve = .continuous
        host.actions = ["sublayers": NSNull(), "bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        layer = host
        wantsLayer = true
        backdropLayer.actions = ["contents": NSNull(), "backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        backdropLayer.contentsGravity = .resizeAspectFill
        // 照片按 aspectFill 铺满会画出层外;自己裁掉,不靠外层 —— `cacheDisplay`(调试截图)走 `render(in:)` 时外层的裁剪不算数,
        // 照片会盖住上面的分段标签。
        backdropLayer.masksToBounds = true
        host.addSublayer(backdropLayer)
        stage.actions = ["bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        stage.anchorPoint = CGPoint(x: 0.5, y: 0)
        host.addSublayer(stage)
        stage.addSublayer(scene.root)
        scene.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        scene.needsDisplay = { [weak self] in self?.lastTimestamp = nil }
        updateBackdrop()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setParameters(_ p: StageSurfaceParameters) {
        guard p != params else { return }
        let adaptiveTurnedOn = p.overlay.adaptiveShadow && !params.overlay.adaptiveShadow
        params = p
        scene.setParameters(p)
        needsLayout = true
        if adaptiveTurnedOn { applyBackdropGrid() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        lastTimestamp = nil
        guard window != nil else { return }
        let l = displayLink(target: self, selector: #selector(step(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdropLayer.frame = bounds
        // 真面板(主屏)多大,就按多大排,再整体缩小到预览框的宽度,底边贴着预览框底往上一点。
        let visible = (window?.screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 860)
        let font = CGFloat(params.fontSize(columnWidth: Double(visible.width)))
        let real = StageOverlayGeometry.panelSize(visible: visible, fontSize: font, maxWidthFraction: params.overlay.maxWidthFraction,
                                                  paddingEm: params.overlay.padding, capacityEm: params.overlay.capacityEm,
                                                  maxHeightFraction: params.overlay.maxHeightFraction)
        let s = max(0.2, min(1, (bounds.width - 24) / max(1, real.width)))
        stage.bounds = CGRect(origin: .zero, size: real)
        stage.position = CGPoint(x: bounds.midX, y: 6)
        stage.transform = CATransform3DMakeScale(s, s, 1)
        let backing = window?.backingScaleFactor ?? 2
        scene.setViewport(real, scale: backing * s)
        CATransaction.commit()
        if !documentLoaded {
            documentLoaded = true
            scene.setDocument(source.document)
        }
        // 舞台在预览框里的框(视图坐标,左下原点):锚点在底边中点。
        let rect = CGRect(x: bounds.midX - real.width * s / 2, y: 6, width: real.width * s, height: real.height * s)
        if rect != stageRect {
            stageRect = rect
            applyBackdropGrid()
        }
    }

    /// 「随背景自动调整」:舞台背后那一块背景(照预览里铺的样子)缩成跟取样器一样的网格交给场景。
    private func applyBackdropGrid() {
        guard params.overlay.adaptiveShadow, stageRect.width > 1, stageRect.height > 1, bounds.width > 1, bounds.height > 1,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        let cells = StageBackdropGrid.gridSize(panel: stage.bounds.size, fontSize: scene.currentFontSize)
        var bytes = [UInt8](repeating: 0, count: cells.width * cells.height * 4)
        let ok: Bool = bytes.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: cells.width, height: cells.height, bitsPerComponent: 8,
                                      bytesPerRow: cells.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            // 预览坐标 → 网格:只取舞台那一块。
            ctx.scaleBy(x: CGFloat(cells.width) / stageRect.width, y: CGFloat(cells.height) / stageRect.height)
            ctx.translateBy(x: -stageRect.minX, y: -stageRect.minY)
            ctx.interpolationQuality = .high
            ctx.setFillColor(backdropLayer.backgroundColor ?? CGColor(gray: 0.5, alpha: 1))
            ctx.fill(bounds)
            if let contents = backdropLayer.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
                let image = contents as! CGImage
                // 同 `resizeAspectFill`:铺满预览框、居中裁掉多的。
                let iw = CGFloat(image.width), ih = CGFloat(image.height)
                let fill = max(bounds.width / iw, bounds.height / ih)
                ctx.draw(image, in: CGRect(x: bounds.midX - iw * fill / 2, y: bounds.midY - ih * fill / 2, width: iw * fill,
                                           height: ih * fill))
            }
            return true
        }
        guard ok, let grid = StageBackdropGrid.fromPixels(bytes, width: cells.width, height: cells.height, order: .rgba) else { return }
        scene.setBackdropGrid(grid, snap: !backdropApplied)
        backdropApplied = true
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        let dtMs = lastTimestamp.map { min(50, (now - $0) * 1000) } ?? 16
        lastTimestamp = now
        let sample = source.sample(now: now)
        let tick = clock.advance(sampleMs: sample.timeMs, rate: 1, playing: true, dtMs: dtMs)
        scene.update(timeMs: tick.timeMs, dtMs: tick.dtMs, jumped: tick.jumped, now: now)
    }

    private func updateBackdrop() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch backdrop {
        case .dark:
            backdropLayer.contents = Self.darkImage
            backdropLayer.backgroundColor = CGColor(gray: 0.08, alpha: 1)
        case .light:
            backdropLayer.contents = nil
            backdropLayer.backgroundColor = CGColor(gray: 0.97, alpha: 1)
        case .photo:
            backdropLayer.backgroundColor = CGColor(gray: 0.4, alpha: 1)
            backdropLayer.contents = photo ?? Self.patternImage
            if photo == nil { loadWallpaper() }
        }
        CATransaction.commit()
        applyBackdropGrid()
    }

    /// 桌面墙纸(缩小一份),后台读。
    private func loadWallpaper() {
        guard let screen = NSScreen.main, let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return }
        DispatchQueue.global(qos: .utility).async {
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1600,
                           kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.photo = image
                    if self.backdrop == .photo { self.updateBackdrop() }
                }
            }
        }
    }

    /// 深色:一张暗蓝到黑的渐变,像晚上的桌面。
    private static let darkImage: CGImage? = {
        let w = 640, h = 240
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let g = CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: 0.10, green: 0.12, blue: 0.20, alpha: 1),
                                                               CGColor(srgbRed: 0.02, green: 0.02, blue: 0.04, alpha: 1)] as CFArray,
                                 locations: [0, 1]) else { return nil }
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: CGFloat(h)), end: CGPoint(x: CGFloat(w), y: 0), options: [])
        return ctx.makeImage()
    }()

    /// 读不到墙纸时的「照片」:几块大色斑加细碎的明暗,最难读的那种花底。
    private static let patternImage: CGImage? = {
        let w = 640, h = 240
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let colors = [CGColor(srgbRed: 0.95, green: 0.78, blue: 0.35, alpha: 1), CGColor(srgbRed: 0.25, green: 0.55, blue: 0.75, alpha: 1),
                      CGColor(srgbRed: 0.92, green: 0.92, blue: 0.88, alpha: 1), CGColor(srgbRed: 0.30, green: 0.45, blue: 0.25, alpha: 1)]
        if let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 0.35, 0.65, 1]) {
            ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: CGFloat(w), y: CGFloat(h)), options: [])
        }
        var seed: UInt32 = 0x2545_F491
        for _ in 0..<2400 {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let x = CGFloat(seed % UInt32(w))
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let y = CGFloat(seed % UInt32(h))
            let v = CGFloat((seed >> 24) & 0xFF) / 255
            ctx.setFillColor(CGColor(gray: v, alpha: 0.35))
            ctx.fill(CGRect(x: x, y: y, width: 3, height: 3))
        }
        return ctx.makeImage()
    }()
}

/// SwiftUI 那层:设置改了当场换参数(`FloatingLyricsController.parameters`,跟真悬浮歌词同一份),背景切换照传。
struct FloatingLyricsPreviewRepresentable: NSViewRepresentable {
    let params: StageSurfaceParameters
    let backdrop: FloatingLyricsPreviewBackdrop

    func makeNSView(context: Context) -> FloatingLyricsPreviewNSView {
        let view = FloatingLyricsPreviewNSView(params: params)
        view.backdrop = backdrop
        return view
    }

    func updateNSView(_ view: FloatingLyricsPreviewNSView, context: Context) {
        view.setParameters(params)
        view.backdrop = backdrop
    }
}
