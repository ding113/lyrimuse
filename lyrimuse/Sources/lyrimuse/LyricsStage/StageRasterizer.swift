import Accelerate
import AppKit
import CoreText
import LyrimuseCore

/// 歌词舞台画字:一律画成单通道遮罩位图(每像素只有透明度一个字节),颜色交给图层的 `contentsMultiplyColor`
/// (单通道内容在 Core Animation 里按白色 × 透明度画,乘色就是任意颜色)。量和画用同一条 CTLine、同一条基线
/// (`StageRow.line`),逐字形拆开画时用 `CTRunDraw` 只画范围内的字形,拼回去跟整行逐像素重合(沿用旧歌词窗口的做法)。
///
/// 哪个线程都能调(建行时在后台画)。
enum StageRasterizer {
    /// 一张位图和它在折行坐标里的框(点;折行左上为原点,框含四周留白)。
    struct Bitmap: @unchecked Sendable {
        let image: CGImage
        let frame: CGRect
    }

    /// 画折行里 x 在 [x0, x1]、UTF-16 下标在 `range` 里的字形。`pad` 是四周留白(点)。
    static func glyphs(_ row: StageRow, range: Range<Int>, x0: CGFloat, x1: CGFloat, pad: CGFloat, scale: CGFloat) -> Bitmap? {
        let frame = CGRect(x: x0 - pad, y: -pad, width: max(1, x1 - x0) + 2 * pad, height: row.height + 2 * pad)
        guard let image = draw(frame: frame, scale: scale, body: { ctx in
            ctx.textMatrix = .identity
            // CG 坐标 y 向上:基线在框底往上 (框高 − 留白 − ascent)。
            let origin = CGPoint(x: -frame.minX, y: frame.height - pad - row.ascent)
            for run in CTLineGetGlyphRuns(row.line) as? [CTRun] ?? [] {
                let count = CTRunGetGlyphCount(run)
                guard count > 0 else { continue }
                var indices = [CFIndex](repeating: 0, count: count)
                CTRunGetStringIndices(run, CFRange(location: 0, length: count), &indices)
                var i = 0
                while i < count {
                    guard range.contains(indices[i]) else {
                        i += 1
                        continue
                    }
                    var j = i + 1
                    while j < count, range.contains(indices[j]) { j += 1 }
                    ctx.textPosition = origin
                    CTRunDraw(run, ctx, CFRange(location: i, length: j - i))
                    i = j
                }
            }
        }) else { return nil }
        return Bitmap(image: image, frame: frame)
    }

    /// 整个折行。
    static func row(_ row: StageRow, pad: CGFloat, scale: CGFloat) -> Bitmap? {
        glyphs(row, range: 0..<Int.max, x0: 0, x1: row.width, pad: pad, scale: scale)
    }

    /// 糊开的剪影(辉光、弥散阴影):σ 以点计。位图四周按 3σ 加宽,糊到边也不切。三遍同宽方框模糊叠出高斯
    /// (方差相加:每遍 (宽² − 1) / 12),在 CPU 上算。
    static func blurred(_ row: StageRow, range: Range<Int>, x0: CGFloat, x1: CGFloat, sigma: CGFloat, scale: CGFloat,
                        gain: Double = 1) -> Bitmap? {
        let pad = ceil(3 * sigma + 2)
        guard let sharp = glyphs(row, range: range, x0: x0, x1: x1, pad: pad, scale: scale) else { return nil }
        guard let image = blur(sharp.image, sigmaPixels: sigma * scale, gain: gain) else { return nil }
        return Bitmap(image: image, frame: sharp.frame)
    }

    static func blur(_ source: CGImage, sigmaPixels: CGFloat, gain: Double = 1) -> CGImage? {
        let w = source.width, h = source.height
        guard w > 0, h > 0, source.bitsPerPixel == 8, let data = source.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data), let a = canvas(w, h), let b = canvas(w, h),
              let aData = a.data, let bData = b.data else { return nil }
        var input = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: bytes), height: vImagePixelCount(h),
                                  width: vImagePixelCount(w), rowBytes: source.bytesPerRow)
        var first = vImage_Buffer(data: aData, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: a.bytesPerRow)
        var second = vImage_Buffer(data: bData, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: b.bytesPerRow)
        let sigma = Double(max(0.5, sigmaPixels))
        let box = UInt32(Int((4 * sigma * sigma + 1).squareRoot().rounded()) | 1)
        let flags = vImage_Flags(kvImageEdgeExtend)
        vImageBoxConvolve_Planar8(&input, &second, nil, 0, 0, box, box, 0, flags)
        vImageBoxConvolve_Planar8(&second, &first, nil, 0, 0, box, box, 0, flags)
        vImageBoxConvolve_Planar8(&first, &second, nil, 0, 0, box, box, 0, flags)
        if gain != 1 {
            // 增益:按查表把浓度乘上去、夹到 255(字边那一圈变实,外圈的软过渡保留)。
            var table = [UInt8](repeating: 0, count: 256)
            for i in 0..<256 { table[i] = UInt8(min(255, (Double(i) * max(0, gain)).rounded())) }
            vImageTableLookUp_Planar8(&second, &second, &table, vImage_Flags(kvImageNoFlags))
        }
        return b.makeImage()
    }

    private static func canvas(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                  bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
    }

    /// 空白遮罩上画一笔。`body` 拿到的坐标:点,原点在框的左下角(CG 惯例),y 向上。
    private static func draw(frame: CGRect, scale: CGFloat, body: (CGContext) -> Void) -> CGImage? {
        let pxW = Int((frame.width * scale).rounded(.up)), pxH = Int((frame.height * scale).rounded(.up))
        guard pxW > 0, pxH > 0, pxW < 16384, pxH < 16384, let ctx = canvas(pxW, pxH) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(false)
        body(ctx)
        return ctx.makeImage()
    }
}
