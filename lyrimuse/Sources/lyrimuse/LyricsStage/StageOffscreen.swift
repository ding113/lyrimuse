import AppKit
import ImageIO
import LyrimuseCore
import Metal
import os
import QuartzCore

/// 歌词舞台的离屏渲染:另建一份场景,按某一刻求值(弹簧直接落位),用 `CARenderer` 画进一张 Metal 纹理再读回来。
/// 景深模糊、加亮合成这些靠渲染服务做的效果都画得出来,而且不需要屏幕录制权限 —— 调试截图、对比截图、可读性台都用它。
@MainActor
enum StageOffscreen {
    private static let logger = Logger(subsystem: "io.github.ding113.cantilena", category: "lyrics-stage")

    /// 一块离屏画布:Metal 纹理 + CARenderer,根图层下挂一个按点计的 `stage`(往里挂的场景根图层自己翻成 y 向下)。可以连着画好几帧(动画连拍)。
    final class Canvas {
        let stage = CALayer()
        private let root = CALayer()
        private let renderer: CARenderer
        private let texture: MTLTexture
        private let queue: MTLCommandQueue
        private let pxW: Int
        private let pxH: Int
        private let space: CGColorSpace

        init?(size: CGSize, scale: CGFloat) {
            guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
                  let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            pxW = max(1, Int((size.width * scale).rounded()))
            pxH = max(1, Int((size.height * scale).rounded()))
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pxW, height: pxH, mipmapped: false)
            desc.usage = [.renderTarget, .shaderRead]
            desc.storageMode = .managed
            guard let texture = device.makeTexture(descriptor: desc) else { return nil }
            self.texture = texture
            self.queue = queue
            self.space = space
            renderer = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace: space, kCARendererMetalCommandQueue: queue])
            // 先挂到渲染器上再改图层:CARenderer 只看得到挂上之后提交的改动。
            renderer.layer = root
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            root.frame = CGRect(x: 0, y: 0, width: pxW, height: pxH)
            // 不翻转:场景根图层自己 geometryFlipped,两层都翻会互相抵消。
            stage.anchorPoint = .zero
            stage.bounds = CGRect(origin: .zero, size: size)
            stage.position = .zero
            stage.transform = CATransform3DMakeScale(scale, scale, 1)
            root.addSublayer(stage)
            CATransaction.commit()
        }

        /// 把到此为止的改动提交、画一帧、读回来。`time` 给了就按那一刻求挂着的动画(验过渡用),不给就是此刻。
        func image(at time: CFTimeInterval? = nil) -> CGImage? {
            CATransaction.flush()
            renderer.bounds = root.bounds
            renderer.beginFrame(atTime: time ?? CACurrentMediaTime(), timeStamp: nil)
            renderer.addUpdate(renderer.bounds)
            renderer.render()
            renderer.endFrame()
            guard let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() else { return nil }
            blit.synchronize(resource: texture)
            blit.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            var bytes = [UInt8](repeating: 0, count: pxW * pxH * 4)
            texture.getBytes(&bytes, bytesPerRow: pxW * 4, from: MTLRegionMake2D(0, 0, pxW, pxH), mipmapLevel: 0)
            // 纹理第 0 行在画面底部:翻过来。
            var flipped = [UInt8](repeating: 0, count: bytes.count)
            let row = pxW * 4
            for y in 0..<pxH {
                flipped.replaceSubrange((y * row)..<((y + 1) * row), with: bytes[((pxH - 1 - y) * row)..<((pxH - y) * row)])
            }
            let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            guard let provider = CGDataProvider(data: Data(flipped) as CFData) else { return nil }
            return CGImage(width: pxW, height: pxH, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row, space: space,
                           bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }

    /// 在 `size`(点)× `scale` 的画布上画一帧:`build` 往给的图层(y 向下、按点计)里挂东西、写好这一帧。
    static func render(size: CGSize, scale: CGFloat, build: (CALayer) -> Void) -> CGImage? {
        guard let canvas = Canvas(size: size, scale: scale) else { return nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        build(canvas.stage)
        CATransaction.commit()
        return canvas.image()
    }

    /// 窗口连拍:同一份场景从 `startMs` 起按 fps 一帧一帧走(弹簧、错开、过渡都按真实帧间隔推进),每帧一张 PNG。
    static func renderWindowSequence(document: StageDocument, startMs: Double, frames: Int, fps: Double, size: CGSize, scale: CGFloat,
                                     params: StageSurfaceParameters, artwork: CGImage?, outputDir: URL) -> [String] {
        guard let canvas = Canvas(size: size, scale: scale) else { return [] }
        let scene = StageListScene(params: params)
        scene.store.synchronous = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let background = CALayer()
        background.frame = canvas.stage.bounds
        background.backgroundColor = CGColor(gray: 0.06, alpha: 1)
        background.contentsGravity = .resizeAspectFill
        background.contents = artwork.flatMap { placeholderBackdrop($0) }
        background.masksToBounds = true
        canvas.stage.addSublayer(background)
        scene.setDocument(document)
        scene.setViewport(size, scale: scale)
        canvas.stage.addSublayer(scene.root)
        CATransaction.commit()
        var clock = StageClock(parameters: params.clock)
        var paths: [String] = []
        let dtMs = 1000 / max(1, fps)
        let wall0 = CACurrentMediaTime()
        for f in 0..<max(1, frames) {
            let sample = startMs + Double(f) * dtMs
            let tick = clock.advance(sampleMs: sample, rate: 1, playing: true, dtMs: f == 0 ? 16 : dtMs)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            scene.update(timeMs: tick.timeMs, dtMs: tick.dtMs, jumped: tick.jumped, now: wall0 + Double(f) * dtMs / 1000)
            CATransaction.commit()
            guard let image = canvas.image() else { continue }
            let url = outputDir.appendingPathComponent(String(format: "stage-frame-%03d.png", f))
            if writePNG(image, to: url) { paths.append(url.path) }
        }
        return paths
    }

    /// 悬浮窗连拍:同上,固定画布高度,背景可选(看换句动画:上一句上移淡出、预览长到正位)。
    static func renderOverlaySequence(document: StageDocument, startMs: Double, frames: Int, fps: Double, width: CGFloat, height: CGFloat,
                                      scale: CGFloat, params: StageSurfaceParameters, background: CGImage?, outputDir: URL) -> [String] {
        let size = CGSize(width: width, height: height)
        guard let canvas = Canvas(size: size, scale: scale) else { return [] }
        let scene = StageOverlayScene(params: params)
        scene.store.synchronous = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bg = CALayer()
        bg.frame = canvas.stage.bounds
        bg.backgroundColor = CGColor(gray: 0.5, alpha: 1)
        bg.contents = background
        bg.contentsGravity = .resizeAspectFill
        bg.masksToBounds = true
        canvas.stage.addSublayer(bg)
        scene.setDocument(document)
        scene.setViewport(size, scale: scale)
        canvas.stage.addSublayer(scene.root)
        CATransaction.commit()
        var clock = StageClock(parameters: params.clock)
        var paths: [String] = []
        let dtMs = 1000 / max(1, fps)
        let wall0 = CACurrentMediaTime()
        for f in 0..<max(1, frames) {
            let tick = clock.advance(sampleMs: startMs + Double(f) * dtMs, rate: 1, playing: true, dtMs: f == 0 ? 16 : dtMs)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            scene.update(timeMs: tick.timeMs, dtMs: tick.dtMs, jumped: tick.jumped, now: wall0 + Double(f) * dtMs / 1000)
            CATransaction.commit()
            guard let image = canvas.image() else { continue }
            let url = outputDir.appendingPathComponent(String(format: "stage-overlay-frame-%03d.png", f))
            if writePNG(image, to: url) { paths.append(url.path) }
        }
        return paths
    }

    /// 窗口:背景(背景视图给的那一帧;没有时用封面糊开的占位;`plain` 给了且两样都没有时是那一色)+ 歌词舞台。
    /// `region` 是歌词栏让到的那一段(左栏「播放器」露着时,nil = 整窗);`overlays` 叠在歌词上面(左栏那一份图层树,
    /// 铺满画布、y 向下)。
    /// `scrollIndicatorVisible`:滚动条此刻露没露(真窗口跟着「闲置时隐藏」收起时传 false,截图里也不画,跟窗口上一致)。
    static func renderWindow(document: StageDocument, timeMs: Double, size: CGSize, scale: CGFloat, params: StageSurfaceParameters,
                             backdrop: CGImage?, artwork: CGImage?, plain: CGColor? = nil, region: StageColumnRegion? = nil,
                             overlays: [CALayer] = [], scrollIndicatorVisible: Bool = true) -> CGImage? {
        render(size: size, scale: scale) { stage in
            let background = CALayer()
            background.frame = stage.bounds
            background.backgroundColor = plain ?? CGColor(gray: 0.06, alpha: 1)
            background.contentsGravity = .resizeAspectFill
            background.contents = backdrop ?? artwork.flatMap { placeholderBackdrop($0) }
            background.masksToBounds = true
            stage.addSublayer(background)
            let scene = StageListScene(params: params)
            scene.store.synchronous = true
            scene.setDocument(document)
            scene.setViewport(size, scale: scale, region: region, animated: false)
            scene.setChromeVisible(scrollIndicatorVisible, animated: false)
            stage.addSublayer(scene.root)
            scene.update(timeMs: timeMs, dtMs: 16, jumped: true, now: CACurrentMediaTime())
            for overlay in overlays {
                overlay.frame = stage.bounds
                stage.addSublayer(overlay)
            }
        }
    }

    /// 可读性台的「随背景自动调整」:背景图按取样器的样子缩成亮度网格(`area` = 按面积平均,`point` = 不做预滤波的逐点取样,
    /// 两种都要过:ScreenCaptureKit 的缩放到底按哪种没有文档),场景照真机那条路算读数、定倍数,直接落位后再画。
    struct BenchAdaptive {
        enum Sampling: String { case area, point }
        var sampling: Sampling = .area
        var policy: StageReadability.AdaptivePolicy = .standard
    }

    /// 左栏出现(`show`)或收起的过渡,按切换之后的几个时刻各画一帧:真的 `StageListScene` 走 `setViewport(region:animated:)`
    /// (残影 + 新排法的弹簧),真的左栏图层树走 `StagePlayerPaneView.addShowAnimations`;渲染器按给的时刻求动画,不用真等。
    /// 示例同设置页预览(`LyricsWindowPreviewNSView.sampleState`)。每帧一张 PNG,返回路径。
    static func renderPaneTransition(document: StageDocument, timeMs: Double, size: CGSize, scale: CGFloat,
                                     params: StageSurfaceParameters, artwork: CGImage?, show: Bool, times: [Double],
                                     outputDir: URL) -> [String] {
        guard let canvas = Canvas(size: size, scale: scale) else { return [] }
        let hidden = LyricsWindowPaneOptions(showsArtwork: false, showsControls: false)
        let shown = LyricsWindowPaneOptions()
        let before = LyricsWindowPlayerLayout(size: size, options: show ? hidden : shown, showsVolume: true)
        let after = LyricsWindowPlayerLayout(size: size, options: show ? shown : hidden, showsVolume: true)
        let scene = StageListScene(params: params)
        scene.store.synchronous = true
        let fade = CALayer()
        let pane = StagePlayerPaneLayer()
        pane.reduceMotion = true
        pane.colors = params.playerPane
        let sample = LyricsWindowPreviewNSView.sampleState(artwork: artwork ?? LyricsWindowPreviewNSView.sampleArtwork)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let background = CALayer()
        background.frame = canvas.stage.bounds
        background.backgroundColor = CGColor(gray: 0.06, alpha: 1)
        background.contentsGravity = .resizeAspectFill
        background.contents = artwork.flatMap { placeholderBackdrop($0) }
        background.masksToBounds = true
        canvas.stage.addSublayer(background)
        scene.setDocument(document)
        scene.setViewport(size, scale: scale, region: before.lyricsRegion, animated: false)
        canvas.stage.addSublayer(scene.root)
        fade.frame = canvas.stage.bounds
        fade.actions = ["opacity": NSNull(), "transform": NSNull()]
        pane.frame = fade.bounds
        fade.addSublayer(pane)
        canvas.stage.addSublayer(fade)
        // 收起时左栏画的是收起之前那一份(淡出的是它);出现时画的是出现之后那一份。
        pane.apply(sample, layout: show ? after : before, scale: scale)
        pane.syncProgress(now: CACurrentMediaTime())
        fade.opacity = show ? 0 : 1
        let t0 = CACurrentMediaTime()
        for _ in 0..<3 { scene.update(timeMs: timeMs, dtMs: 16, jumped: true, now: t0) }
        CATransaction.commit()
        var paths: [String] = []
        if let image = canvas.image(at: t0) {
            let url = outputDir.appendingPathComponent("pane-\(show ? "show" : "hide")-before.png")
            if writePNG(image, to: url) { paths.append(url.path) }
        }
        // 切换:同一拍里歌词换范围(带过渡)、左栏淡入 / 淡出。
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let tSwitch = CACurrentMediaTime()
        scene.setViewport(size, scale: scale, region: after.lyricsRegion, animated: true)
        fade.opacity = show ? 1 : 0
        StagePlayerPaneView.addShowAnimations(to: fade, shown: show, from: show ? 0 : 1)
        scene.update(timeMs: timeMs, dtMs: 16, jumped: false, now: tSwitch)
        CATransaction.commit()
        for t in times {
            guard let image = canvas.image(at: tSwitch + t) else { continue }
            let url = outputDir.appendingPathComponent(String(format: "pane-%@-%04dms.png", show ? "show" : "hide", Int(t * 1000)))
            if writePNG(image, to: url) { paths.append(url.path) }
        }
        return paths
    }

    /// 悬浮窗:可选背景图(可读性台)+ 悬浮窗舞台。高度按内容定。`adaptive` 给了(且有背景图)时阴影按背景自适应,
    /// `report` 拿到这一帧的读数和倍数。
    static func renderOverlay(document: StageDocument, timeMs: Double, width: CGFloat, scale: CGFloat, params: StageSurfaceParameters,
                              background: CGImage?, height fixedHeight: CGFloat? = nil,
                              anchor: StageOverlayAnchor = .bottom, hidesInterludeDots: Bool = false,
                              adaptive: BenchAdaptive? = nil,
                              report: ((StageReadability.BackdropReading?, StageReadability.AdaptiveShadow) -> Void)? = nil)
        -> (image: CGImage?, size: CGSize) {
        // 先离屏排一遍拿到内容高度。
        let probe = StageOverlayScene(params: params)
        probe.store.synchronous = true
        probe.anchor = anchor
        probe.setDocument(document)
        probe.setViewport(CGSize(width: width, height: 400), scale: scale)
        probe.update(timeMs: timeMs, dtMs: 16, jumped: true, now: CACurrentMediaTime())
        let size = CGSize(width: width, height: fixedHeight ?? max(60, probe.preferredHeight))
        let image = render(size: size, scale: scale) { stage in
            if let background {
                let bg = CALayer()
                bg.frame = stage.bounds
                bg.contents = background
                bg.contentsGravity = .resizeAspectFill
                bg.masksToBounds = true
                stage.addSublayer(bg)
            }
            var sceneParams = params
            if adaptive != nil { sceneParams.overlay.adaptiveShadow = true }
            let scene = StageOverlayScene(params: sceneParams)
            scene.store.synchronous = true
            scene.anchor = anchor
            scene.hidesInterludeDots = hidesInterludeDots
            scene.setDocument(document)
            scene.setViewport(size, scale: scale)
            stage.addSublayer(scene.root)
            let now = CACurrentMediaTime()
            scene.update(timeMs: timeMs, dtMs: 16, jumped: true, now: now)
            if let adaptive, let background {
                scene.adaptivePolicy = adaptive.policy
                let cells = StageBackdropGrid.gridSize(panel: size, fontSize: scene.currentFontSize)
                if let grid = backdropGrid(of: background, canvas: size, width: cells.width, height: cells.height,
                                           sampling: adaptive.sampling) {
                    scene.setBackdropGrid(grid, now: now, snap: true)
                }
                report?(scene.backdropReading, scene.adaptiveCurrent)
            }
        }
        return (image, size)
    }

    /// 背景图铺满画布(同 `resizeAspectFill`)后缩成 `width × height` 的亮度网格:取样器从屏幕上读到的就是这个样子。
    nonisolated static func backdropGrid(of image: CGImage, canvas: CGSize, width: Int, height: Int,
                                         sampling: BenchAdaptive.Sampling) -> StageBackdropGrid? {
        guard width > 0, height > 0, canvas.width > 0, canvas.height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        guard iw > 0, ih > 0 else { return nil }
        // 画布按点,网格按格:先算铺满画布时图的框(画布坐标),再按比例换到网格。
        let fill = max(canvas.width / iw, canvas.height / ih)
        let drawn = CGRect(x: (canvas.width - iw * fill) / 2, y: (canvas.height - ih * fill) / 2, width: iw * fill, height: ih * fill)
        let sx = CGFloat(width) / canvas.width, sy = CGFloat(height) / canvas.height
        let rect = CGRect(x: drawn.minX * sx, y: drawn.minY * sy, width: drawn.width * sx, height: drawn.height * sy)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let ok: Bool = bytes.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            if sampling == .point {
                // 逐点:每格取中心那一个像素(不做任何平均),高频纹理会混叠成噪点。
                guard let src = rgbaBytes(image) else { return false }
                let out = raw.bindMemory(to: UInt8.self)
                for gy in 0..<height {
                    for gx in 0..<width {
                        // 网格坐标(左上原点)→ 图里的像素(左上原点)。
                        let cx = (CGFloat(gx) + 0.5 - rect.minX) / rect.width * iw
                        let cy = (CGFloat(gy) + 0.5 - (CGFloat(height) - rect.maxY)) / rect.height * ih
                        let px = min(image.width - 1, max(0, Int(cx))), py = min(image.height - 1, max(0, Int(cy)))
                        let si = (py * image.width + px) * 4, di = (gy * width + gx) * 4
                        out[di] = src[si]; out[di + 1] = src[si + 1]; out[di + 2] = src[si + 2]; out[di + 3] = 255
                    }
                }
                return true
            }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: rect)
            return true
        }
        guard ok else { return nil }
        return StageBackdropGrid.fromPixels(bytes, width: width, height: height, order: .rgba)
    }

    /// 没有 Metal 背景时的占位:封面缩小、加饱和、大半径糊开、压暗一点。只给离屏截图用。
    nonisolated static func placeholderBackdrop(_ artwork: CGImage) -> CGImage? {
        let input = CIImage(cgImage: artwork)
        let extent = input.extent
        guard extent.width > 0 else { return nil }
        let small = input.transformed(by: CGAffineTransform(scaleX: 256 / extent.width, y: 256 / extent.width))
        let saturated = small.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.6, kCIInputBrightnessKey: -0.12])
        let blurred = saturated.clampedToExtent().applyingGaussianBlur(sigma: 28).cropped(to: small.extent)
        return CIContext().createCGImage(blurred, from: small.extent)
    }

    nonisolated static func loadImage(path: String) -> CGImage? {
        guard let data = FileIO.read(URL(fileURLWithPath: path)), data.count < 40_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    @discardableResult
    nonisolated static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        _ = FileIO.createDirectory(url.deletingLastPathComponent())
        return FileIO.write(png, to: url)
    }

    // MARK: - 悬浮窗可读性台

    struct BenchResult {
        let name: String
        let path: String
        /// 必须读得清的字:当前句(含未唱部分)、音译、译文。
        let report: StageReadability.Report
        /// 下一句预览(提示用,透明度本来就低),只记不判。
        let preview: StageReadability.Report
        /// 自适应时这一张的读数和倍数(没开自适应时 nil)。
        var reading: StageReadability.BackdropReading? = nil
        var shadow: StageReadability.AdaptiveShadow? = nil
    }

    /// 背景组:standard = 平时验收那 6 种;calibration = 标定自适应用的一组(一串灰阶、深色代码编辑器、白底文档、照片样的色块、
    /// 树叶缝里的天、左白右黑、浅色界面),每次画出来一样;all = 两组都要。
    enum BenchBackgroundSet: String { case standard, calibration, all }

    /// 测试背景:纯黑、纯白、50% 灰、饱和渐变、高频纹理、桌面墙纸(有就加)。
    static func benchBackgrounds(size: CGSize, scale: CGFloat, set: BenchBackgroundSet) -> [(String, CGImage)] {
        switch set {
        case .standard: return benchBackgrounds(size: size, scale: scale)
        case .calibration: return calibrationBackgrounds(size: size, scale: scale)
        case .all: return benchBackgrounds(size: size, scale: scale) + calibrationBackgrounds(size: size, scale: scale)
        }
    }

    /// 标定用的背景。全是程序画的、固定种子,里面没有任何真实内容(「字」是随机的小方块)。
    static func calibrationBackgrounds(size: CGSize, scale: CGFloat) -> [(String, CGImage)] {
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return [] }
        func canvas(_ draw: (CGContext) -> Void) -> CGImage? {
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.scaleBy(x: scale, y: scale)
            draw(ctx)
            return ctx.makeImage()
        }
        let W = size.width, H = size.height
        var seed: UInt32 = 0x1234_5678
        func rnd() -> CGFloat {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return CGFloat(seed >> 8) / CGFloat(1 << 24)
        }
        func rgb(_ hex: UInt32) -> CGColor {
            CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255,
                    alpha: 1)
        }
        /// 一行假字:每个「字」是几笔随机的小横竖。
        func fakeText(_ ctx: CGContext, x0: CGFloat, y: CGFloat, chars: Int, advance: CGFloat, glyph: CGFloat, stroke: CGFloat,
                      colors: [CGColor]) {
            var x = x0
            var k = 0
            while k < chars {
                let word = 2 + Int(rnd() * 7)
                ctx.setFillColor(colors[Int(rnd() * CGFloat(colors.count)) % colors.count])
                for _ in 0..<min(word, chars - k) {
                    for _ in 0..<(2 + Int(rnd() * 3)) {
                        if rnd() < 0.5 {
                            ctx.fill(CGRect(x: x + rnd() * (advance - stroke), y: y, width: stroke, height: glyph * (0.6 + 0.4 * rnd())))
                        } else {
                            ctx.fill(CGRect(x: x, y: y + rnd() * glyph, width: advance * (0.5 + 0.4 * rnd()), height: stroke))
                        }
                    }
                    x += advance
                }
                x += advance
                k += word + 1
            }
        }
        var out: [(String, CGImage)] = []
        for v in [0.05, 0.1, 0.15, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0] {
            if let img = canvas({ $0.setFillColor(CGColor(gray: v, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: W, height: H)) }) {
                out.append((String(format: "grey-%03d", Int((v * 100).rounded())), img))
            }
        }
        // 深色代码编辑器:#1E1E1E 底,17pt 一行,浅灰为主、夹几种语法色。
        if let img = canvas({ ctx in
            ctx.setFillColor(rgb(0x1E1E1E))
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
            let colors = [rgb(0xD4D4D4), rgb(0xD4D4D4), rgb(0xD4D4D4), rgb(0x569CD6), rgb(0xCE9178), rgb(0x6A9955), rgb(0xC586C0)]
            var y: CGFloat = 6
            while y < H {
                let indent = CGFloat(Int(rnd() * 4)) * 4 * 7.2
                fakeText(ctx, x0: 10 + indent, y: y, chars: 8 + Int(rnd() * 60), advance: 7.2, glyph: 9, stroke: 1.3, colors: colors)
                y += 17
            }
        }) { out.append(("code-dark", img)) }
        // 终端:黑底满屏亮字,15pt 一行,行行写满(暗底上最花的一种)。
        if let img = canvas({ ctx in
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
            var y: CGFloat = 4
            while y < H {
                fakeText(ctx, x0: 6, y: y, chars: Int((W - 12) / 7) - Int(rnd() * 20), advance: 7, glyph: 9, stroke: 1.4,
                         colors: [CGColor(gray: 0.94, alpha: 1), CGColor(gray: 0.94, alpha: 1), rgb(0x55FF55)])
                y += 15
            }
        }) { out.append(("terminal", img)) }
        // 白底文档:深灰字,20pt 一行,段落之间空一行。
        if let img = canvas({ ctx in
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
            var y: CGFloat = 8
            while y < H {
                let chars = rnd() < 0.15 ? 20 + Int(rnd() * 40) : Int((W - 40) / 6.8)
                fakeText(ctx, x0: 20, y: y, chars: chars, advance: 6.8, glyph: 9.5, stroke: 1.2, colors: [rgb(0x1D1D1F)])
                y += rnd() < 0.12 ? 40 : 20
            }
        }) { out.append(("doc-white", img)) }
        // 照片样的色块:48pt 一格的随机明暗平滑插值,再加细颗粒。
        if let img = canvas({ ctx in
            let step: CGFloat = 48
            let cols = Int(W / step) + 2, rows = Int(H / step) + 2
            var grid = [CGFloat](repeating: 0, count: cols * rows)
            for i in grid.indices { grid[i] = 0.08 + 0.84 * rnd() }
            let hue = [rgb(0xF2C14E), rgb(0x3E7CB1), rgb(0x81A4CD), rgb(0xDBE4EE), rgb(0x2E4A3B)]
            var y: CGFloat = 0
            while y < H {
                var x: CGFloat = 0
                while x < W {
                    let gx = x / step, gy = y / step
                    let ix = Int(gx), iy = Int(gy)
                    func sm(_ t: CGFloat) -> CGFloat { t * t * (3 - 2 * t) }
                    let tx = sm(gx - CGFloat(ix)), ty = sm(gy - CGFloat(iy))
                    let a = grid[iy * cols + ix], b = grid[iy * cols + ix + 1]
                    let c = grid[(iy + 1) * cols + ix], d = grid[(iy + 1) * cols + ix + 1]
                    let v = min(1, max(0, (a + (b - a) * tx) * (1 - ty) + (c + (d - c) * tx) * ty + (rnd() - 0.5) * 0.08))
                    let tint = hue[(ix + iy * 3) % hue.count].components ?? [v, v, v]
                    ctx.setFillColor(CGColor(srgbRed: v * (0.6 + 0.4 * tint[0]), green: v * (0.6 + 0.4 * tint[1]),
                                             blue: v * (0.6 + 0.4 * tint[2]), alpha: 1))
                    ctx.fill(CGRect(x: x, y: y, width: 4, height: 4))
                    x += 4
                }
                y += 4
            }
        }) { out.append(("photo-blobs", img)) }
        // 树叶缝里的天:深绿底上一片片亮斑。
        if let img = canvas({ ctx in
            ctx.setFillColor(rgb(0x20381C))
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
            let spots = Int(W * H / 160)
            for _ in 0..<spots {
                let r = 1.5 + rnd() * 3.5
                ctx.setFillColor(rnd() < 0.7 ? rgb(0xE8F0FF) : rgb(0x6E9A4A))
                ctx.fillEllipse(in: CGRect(x: rnd() * W, y: rnd() * H, width: 2 * r, height: 2 * r))
            }
        }) { out.append(("foliage", img)) }
        // 左白右黑:字跨在两种背景上。
        if let img = canvas({ ctx in
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: W / 2, height: H))
            ctx.setFillColor(rgb(0x111111))
            ctx.fill(CGRect(x: W / 2, y: 0, width: W / 2, height: H))
        }) { out.append(("split", img)) }
        // 浅色界面:浅灰窗口底、白卡片、深色小图标和字。
        if let img = canvas({ ctx in
            ctx.setFillColor(rgb(0xECECEC))
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
            var y: CGFloat = 10
            while y < H {
                var x: CGFloat = 10
                while x < W - 120 {
                    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
                    ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: 110, height: 70), cornerWidth: 8, cornerHeight: 8, transform: nil))
                    ctx.fillPath()
                    ctx.setFillColor(rgb(0x3A3A3A))
                    ctx.fill(CGRect(x: x + 10, y: y + 44, width: 16, height: 16))
                    fakeText(ctx, x0: x + 10, y: y + 12, chars: 10, advance: 6.5, glyph: 8, stroke: 1.1, colors: [rgb(0x3A3A3A)])
                    x += 124
                }
                y += 84
            }
        }) { out.append(("ui-light", img)) }
        return out
    }

    /// 测试背景:纯黑、纯白、50% 灰、饱和渐变、高频纹理、桌面墙纸(有就加)。
    static func benchBackgrounds(size: CGSize, scale: CGFloat) -> [(String, CGImage)] {
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return [] }
        func canvas(_ draw: (CGContext) -> Void) -> CGImage? {
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            draw(ctx)
            return ctx.makeImage()
        }
        var out: [(String, CGImage)] = []
        for (name, gray) in [("black", 0.0), ("white", 1.0), ("grey50", 0.5)] {
            if let img = canvas({ $0.setFillColor(CGColor(gray: gray, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: w, height: h)) }) {
                out.append((name, img))
            }
        }
        if let img = canvas({ ctx in
            let colors = [CGColor(srgbRed: 1, green: 0.85, blue: 0.1, alpha: 1), CGColor(srgbRed: 0.1, green: 0.9, blue: 0.95, alpha: 1),
                          CGColor(srgbRed: 1, green: 0.2, blue: 0.75, alpha: 1), CGColor(srgbRed: 0.95, green: 0.95, blue: 0.9, alpha: 1)]
            if let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 0.35, 0.7, 1]) {
                ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
            }
        }) { out.append(("gradient", img)) }
        if let img = canvas({ ctx in
            // 高频纹理:2px 棋盘,一半格子亮、一半按固定种子的伪随机取暗灰,最难读的那种「花」背景。每次画出来一样,
            // 量出来的数可以前后比。
            var seed: UInt32 = 0x9E37_79B9
            for y in stride(from: 0, to: h, by: 2) {
                for x in stride(from: 0, to: w, by: 2) {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    let v = ((x / 2 + y / 2) % 2 == 0) ? 0.95 : Double(seed >> 24) / 255 * 0.5
                    ctx.setFillColor(CGColor(gray: v, alpha: 1))
                    ctx.fill(CGRect(x: x, y: y, width: 2, height: 2))
                }
            }
        }) { out.append(("texture", img)) }
        if let screen = NSScreen.main, let url = NSWorkspace.shared.desktopImageURL(for: screen),
           let img = loadImage(path: url.path) {
            out.append(("wallpaper", img))
        }
        return out
    }

    /// 悬浮窗叠在每种测试背景上各画一张,算可读性(边缘对比度第 10 百分位,WCAG 大字门槛 3.0),写 PNG、记日志。
    static func runOverlayBench(document: StageDocument, timeMs: Double, params: StageSurfaceParameters, outputDir: URL,
                                width: CGFloat = 960, scale: CGFloat = 2, backgrounds set: BenchBackgroundSet = .standard,
                                adaptive: BenchAdaptive? = nil) -> [BenchResult] {
        // 剪影遮罩:同一刻、不画阴影和辉光、所有字实心白,画在黑底上。必读的字一张(不含预览),预览单独一张。
        var maskParams = params
        maskParams.overlay.shadowTightAlpha = 0
        maskParams.overlay.shadowWideAlpha = 0
        maskParams.motion.glowRange = 0
        maskParams.selectedUpcomingTextAlpha = 1
        maskParams.selectedTextAlpha = 1
        maskParams.lineProgressionBackgroundVocalsGradientAlpha = 0.6
        maskParams.selectedBackgroundVocalsTextAlpha = 0.6
        maskParams.selectedUpcomingBackgroundVocalsTextAlpha = 0.6
        maskParams.deselectedTextAlpha = 1
        maskParams.translationAlpha = 1
        maskParams.transliterationAlpha = 1
        maskParams.textColor = "#FFFFFF"
        var mainMaskParams = maskParams
        mainMaskParams.overlay.nextLineAlpha = 0
        var allMaskParams = maskParams
        allMaskParams.overlay.nextLineAlpha = 1
        let probe = renderOverlay(document: document, timeMs: timeMs, width: width, scale: scale, params: params, background: nil)
        let size = probe.size
        guard let mainImage = renderOverlay(document: document, timeMs: timeMs, width: width, scale: scale, params: mainMaskParams,
                                            background: nil, height: size.height, hidesInterludeDots: true).image,
              let allImage = renderOverlay(document: document, timeMs: timeMs, width: width, scale: scale, params: allMaskParams,
                                           background: nil, height: size.height, hidesInterludeDots: true).image,
              let mask = luminanceBytes(mainImage, onBlack: true), let all = luminanceBytes(allImage, onBlack: true) else { return [] }
        // 预览的剪影 = 全部字 − 必读的字。
        var previewMask = all
        for i in previewMask.indices where mask[i] > 8 { previewMask[i] = 0 }
        var results: [BenchResult] = []
        for (name, background) in benchBackgrounds(size: size, scale: scale, set: set) {
            var reading: StageReadability.BackdropReading?
            var shadow: StageReadability.AdaptiveShadow?
            guard let image = renderOverlay(document: document, timeMs: timeMs, width: width, scale: scale, params: params,
                                            background: background, height: size.height, adaptive: adaptive,
                                            report: { reading = $0; shadow = $1 }).image,
                  let rgba = rgbaBytes(image) else { continue }
            let report = StageReadability.evaluate(composite: rgba, mask: mask, width: image.width, height: image.height,
                                                   ringRadius: Int(3 * scale))
            let preview = StageReadability.evaluate(composite: rgba, mask: previewMask, width: image.width, height: image.height,
                                                    ringRadius: Int(3 * scale))
            let url = outputDir.appendingPathComponent("stage-overlay-bench-\(name).png")
            writePNG(image, to: url)
            logger.notice("""
                lyrics-stage: bench background=\(name, privacy: .public) p10=\(String(format: "%.2f", report.p10Contrast), privacy: .public) \
                median=\(String(format: "%.2f", report.medianContrast), privacy: .public) samples=\(report.samples, privacy: .public) \
                pass=\(report.passes, privacy: .public) previewP10=\(String(format: "%.2f", preview.p10Contrast), privacy: .public) \
                png=\(url.path, privacy: .public)
                """)
            results.append(BenchResult(name: name, path: url.path, report: report, preview: preview, reading: reading, shadow: shadow))
        }
        return results
    }

    /// 悬浮窗必读那几行字(当前句、译文、音译;不含下一句预览和间奏点)的剪影:同一刻、同尺寸,不画阴影和辉光,字一律实心白。
    /// 每像素一字节(0…255),跟 `StageReadability.evaluate` 的 `mask` 同格式。真窗口截图(`debug/stage-capture`)对齐用。
    static func overlayMask(document: StageDocument, timeMs: Double, size: CGSize, scale: CGFloat, params: StageSurfaceParameters,
                            anchor: StageOverlayAnchor) -> [UInt8]? {
        var p = params
        p.overlay.shadowTightAlpha = 0
        p.overlay.shadowWideAlpha = 0
        p.motion.glowRange = 0
        p.selectedUpcomingTextAlpha = 1
        p.selectedTextAlpha = 1
        p.lineProgressionBackgroundVocalsGradientAlpha = 0.6
        p.selectedBackgroundVocalsTextAlpha = 0.6
        p.selectedUpcomingBackgroundVocalsTextAlpha = 0.6
        p.deselectedTextAlpha = 1
        p.translationAlpha = 1
        p.transliterationAlpha = 1
        p.textColor = "#FFFFFF"
        p.overlay.nextLineAlpha = 0
        p.overlay.duetTintColor = p.overlay.duetTintColor.isEmpty ? "" : "#FFFFFF"
        guard let image = renderOverlay(document: document, timeMs: timeMs, width: size.width, scale: scale, params: p,
                                        background: nil, height: size.height, anchor: anchor, hidesInterludeDots: true).image
        else { return nil }
        return luminanceBytes(image, onBlack: true)
    }

    /// 不透明 RGBA8(R G B A)。
    nonisolated static func rgbaBytes(_ image: CGImage) -> [UInt8]? {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return bytes
    }

    /// 文字剪影:白字黑底那张图的亮度(0…255)。
    nonisolated static func luminanceBytes(_ image: CGImage, onBlack: Bool) -> [UInt8]? {
        guard let rgba = rgbaBytes(image) else { return nil }
        var out = [UInt8](repeating: 0, count: image.width * image.height)
        for i in 0..<out.count {
            out[i] = max(rgba[i * 4], rgba[i * 4 + 1], rgba[i * 4 + 2])
        }
        return out
    }
}
