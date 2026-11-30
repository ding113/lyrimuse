import Foundation

/// 悬浮窗可读性的量法与自适应策略。纯函数,selftest 和调试台(`debug/stage-overlay-bench`)共用。
///
/// 量法:拿「文字叠在测试背景上、连同阴影一起合成好的图」和「只有文字的剪影遮罩」(同尺寸),在每个字形边缘的实心像素上
/// 取它的亮度,和它外面一圈(2…r 像素、遮罩为空的像素)的平均亮度比 WCAG 对比度。取所有边缘样本的第 10 百分位:
/// 最难认的那一成边缘也要够。大字的门槛是 3.0(WCAG AA 大字)。
public enum StageReadability {
    public struct Report: Equatable, Sendable {
        /// 第 10 百分位、中位数的边缘对比度。
        public var p10Contrast: Double
        public var medianContrast: Double
        public var samples: Int
        public var threshold: Double

        public var passes: Bool { samples > 0 && p10Contrast >= threshold }
    }

    /// sRGB 8 位 → 线性 → 相对亮度。
    public static func luminance(r: UInt8, g: UInt8, b: UInt8) -> Double {
        func lin(_ v: UInt8) -> Double {
            let c = Double(v) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    public static func contrast(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// `composite`:不透明的 RGBA8(每行 `width × 4` 字节,R G B A 顺序);`mask`:文字剪影(每像素 1 字节)。
    public static func evaluate(composite: [UInt8], mask: [UInt8], width: Int, height: Int, ringRadius: Int = 3,
                                threshold: Double = 3.0) -> Report {
        guard width > 0, height > 0, composite.count >= width * height * 4, mask.count >= width * height else {
            return Report(p10Contrast: 0, medianContrast: 0, samples: 0, threshold: threshold)
        }
        @inline(__always) func lum(_ x: Int, _ y: Int) -> Double {
            let i = (y * width + x) * 4
            return luminance(r: composite[i], g: composite[i + 1], b: composite[i + 2])
        }
        var ratios: [Double] = []
        let r = max(2, ringRadius)
        var y = r
        while y < height - r {
            var x = r
            while x < width - r {
                defer { x += 1 }
                guard mask[y * width + x] >= 200 else { continue }
                // 边缘:四邻域里有不是实心的像素。
                let edge = mask[y * width + x - 1] < 200 || mask[y * width + x + 1] < 200
                    || mask[(y - 1) * width + x] < 200 || mask[(y + 1) * width + x] < 200
                guard edge else { continue }
                var sum = 0.0, count = 0
                for dy in -r...r {
                    for dx in -r...r {
                        let d2 = dx * dx + dy * dy
                        guard d2 >= 4, d2 <= r * r else { continue }
                        let xx = x + dx, yy = y + dy
                        guard mask[yy * width + xx] <= 8 else { continue }
                        sum += lum(xx, yy)
                        count += 1
                    }
                }
                guard count >= 3 else { continue }
                ratios.append(contrast(lum(x, y), sum / Double(count)))
            }
            y += 1
        }
        guard !ratios.isEmpty else { return Report(p10Contrast: 0, medianContrast: 0, samples: 0, threshold: threshold) }
        ratios.sort()
        let p10 = ratios[min(ratios.count - 1, Int(Double(ratios.count) * 0.1))]
        let median = ratios[ratios.count / 2]
        return Report(p10Contrast: p10, medianContrast: median, samples: ratios.count, threshold: threshold)
    }

    // MARK: - 自适应:读数 → 阴影倍数(取样、平滑在 `StageOverlayBackdrop.swift`)

    /// 悬浮窗背后那块屏幕的读数,从缩小后的亮度网格(`StageBackdropGrid`)里最近几句字占过的那一块算出来。亮度都是线性相对亮度(0…1)。
    public struct BackdropReading: Equatable, Sendable {
        public var meanLuminance: Double
        public var luminanceStdDev: Double
        /// 亮部:第 90 百分位的格子亮度。浅色字读不读得清,看的是字背后最亮的那一成。
        public var brightLuminance: Double
        /// 局部纹理:相邻格子的感知亮度(≈ sRGB 编码值)差的平均,0 = 平。照片、满屏的小字、花纹大。
        public var texture: Double
        /// 算进来的格子数(0 = 不是从网格来的,比如调试入口喂的假读数)。
        public var cells: Int

        /// `brightLuminance` 不给时按正态估第 90 百分位(平均 + 1.28 个标准差)。
        public init(meanLuminance: Double, luminanceStdDev: Double, brightLuminance: Double? = nil, texture: Double = 0,
                    cells: Int = 0) {
            self.meanLuminance = meanLuminance
            self.luminanceStdDev = luminanceStdDev
            self.brightLuminance = brightLuminance ?? min(1, meanLuminance + 1.28 * luminanceStdDev)
            self.texture = texture
            self.cells = cells
        }
    }

    /// 自适应后的阴影强度(两层各自的倍数,乘在参数表的不透明度上,再乘设置里「阴影」那一档)和文字配色。
    public struct AdaptiveShadow: Equatable, Sendable {
        public var tightAlphaScale: Double
        public var wideAlphaScale: Double
        /// 很亮又很平的背景上改成深色字 + 浅色光晕。**只是建议**:悬浮歌词不用它(`allowsDarkText: false`),留着给以后。
        public var prefersDarkText: Bool

        public init(tightAlphaScale: Double, wideAlphaScale: Double, prefersDarkText: Bool = false) {
            self.tightAlphaScale = tightAlphaScale
            self.wideAlphaScale = wideAlphaScale
            self.prefersDarkText = prefersDarkText
        }

        /// 固定强度(没开自适应、没读数时)。
        public static let neutral = AdaptiveShadow(tightAlphaScale: 1, wideAlphaScale: 1)
    }

    /// 读数 → 倍数的策略参数。默认值由可读性台标定(`lyrimuse --lyrics-stage-render --surface bench --adaptive`,
    /// 标定背景见 `--backgrounds calibration`):每种背景上都要让必读字的 p10 边缘对比度 ≥ 3.0 还留出余量;在这个前提下暗而平的
    /// 背景上尽量轻、亮或花的背景上加强。调参时可以用 `--policy <json>` 换一份(键同属性名)。
    public struct AdaptivePolicy: Codable, Equatable, Sendable {
        /// 亮度 → 基础倍数的折线:横轴是「亮度」的感知值 x = max(亮部, 平均)^(1/2.2)(≈ sRGB 编码值,暗处分得细),
        /// 纵轴是两层共同的基础倍数。横轴递增、纵轴不减。
        public var knots: [[Double]]
        /// 暗底上的「花」:网格每格约半个字宽,满屏的亮字(终端、深色代码)、树叶缝里的天这类比一格还细的亮点被平均掉,
        /// 亮部读数偏暗,只剩纹理露馅。纹理超过 `textureFloorStart` 后贴字那层不低于
        /// `textureFloorBase + textureFloorSlope × (纹理 − textureFloorStart)`。
        public var textureFloorStart: Double
        public var textureFloorBase: Double
        public var textureFloorSlope: Double
        /// 纹理到这么大算「满花」(busy = 1)。
        public var textureFull: Double
        /// 花底给大范围那层乘的额外比例:× (1 + busyWide · busy),压住字周围的杂乱。
        public var busyWide: Double
        /// 两层倍数的上下限。贴字那层的不透明度基数 0.75,倍数到 1.33 就到 1 了,再大没用。
        public var minScale: Double
        public var maxTight: Double
        public var maxWide: Double
        /// 读得清的底线(必读字 p10 ≈ 3.0 还差一点余量):「阴影」选了柔和(倍数 < 1)时,乘完不低于它;标准、加强本来就在它上面。
        /// 横轴同 `knots`。高频纹理被缩成一片灰时跟同亮度的平灰分不开,所以 x ≈ 0.64 往上按纹理那种最难的算。
        public var floorKnots: [[Double]]
        /// 暗底「花」时的底线:纹理超过 `textureFloorStart` 后不低于 `floorTextureBase + floorTextureSlope × (纹理 − 起点)`。
        public var floorTextureBase: Double
        public var floorTextureSlope: Double

        public init(knots: [[Double]], textureFloorStart: Double, textureFloorBase: Double, textureFloorSlope: Double,
                    textureFull: Double, busyWide: Double, minScale: Double, maxTight: Double, maxWide: Double,
                    floorKnots: [[Double]], floorTextureBase: Double, floorTextureSlope: Double) {
            self.knots = knots
            self.textureFloorStart = textureFloorStart
            self.textureFloorBase = textureFloorBase
            self.textureFloorSlope = textureFloorSlope
            self.textureFull = textureFull
            self.busyWide = busyWide
            self.minScale = minScale
            self.maxTight = maxTight
            self.maxWide = maxWide
            self.floorKnots = floorKnots
            self.floorTextureBase = floorTextureBase
            self.floorTextureSlope = floorTextureSlope
        }

        public static let standard = AdaptivePolicy(
            knots: [[0, 0.25], [0.3, 0.3], [0.45, 0.5], [0.5, 0.6], [0.6, 0.76], [0.7, 0.88], [0.8, 0.97], [0.9, 1.06], [1, 1.15]],
            textureFloorStart: 0.014, textureFloorBase: 0.3, textureFloorSlope: 9, textureFull: 0.08, busyWide: 0.4,
            minScale: 0.25, maxTight: 1.3, maxWide: 1.4,
            floorKnots: [[0, 0], [0.4, 0.15], [0.47, 0.31], [0.57, 0.44], [0.637, 0.78], [0.84, 0.78], [0.92, 0.81], [1, 0.92]],
            floorTextureBase: 0.3, floorTextureSlope: 7.3)

        /// 折线插值,横轴夹在首尾之间。
        public func base(at x: Double) -> Double { Self.interpolate(knots, x) }

        /// 读得清的底线(两层共用)。
        public func floor(at x: Double, texture: Double) -> Double {
            var f = Self.interpolate(floorKnots, x)
            if texture > textureFloorStart { f = max(f, floorTextureBase + floorTextureSlope * (texture - textureFloorStart)) }
            // 再花也不比纯白那条底线高:逐点取样时纹理读数会被放大,底线跟着涨会把「柔和」顶到最强。
            return min(f, floorKnots.compactMap { $0.count >= 2 ? $0[1] : nil }.max() ?? f)
        }

        static func interpolate(_ knots: [[Double]], _ x: Double) -> Double {
            let pts = knots.filter { $0.count >= 2 }.sorted { $0[0] < $1[0] }
            guard let first = pts.first, let last = pts.last else { return 1 }
            if x <= first[0] { return first[1] }
            if x >= last[0] { return last[1] }
            for i in 1..<pts.count where x <= pts[i][0] {
                let a = pts[i - 1], b = pts[i]
                let t = b[0] > a[0] ? (x - a[0]) / (b[0] - a[0]) : 1
                return a[1] + (b[1] - a[1]) * t
            }
            return last[1]
        }
    }

    /// 暗而平的背景上阴影减轻(字更干净),亮或花的背景上加强;很亮很平(白底文档)时可以建议换深色字(`allowsDarkText`)。
    ///
    /// 结果是相对「标准」那一档的倍数,场景再乘上「阴影」那一档(`preset`,柔和 0.72 / 标准 1 / 加强 1.35)。柔和时乘完会低于
    /// 读得清的底线的,这里先垫高:最后画上去的 = max(标准结果 × preset, 底线)。
    public static func adaptiveShadow(for reading: BackdropReading, preset: Double = 1, allowsDarkText: Bool = true,
                                      policy: AdaptivePolicy = .standard) -> AdaptiveShadow {
        func clamp01(_ v: Double) -> Double { v.isFinite ? min(1, max(0, v)) : 0 }
        let mean = clamp01(reading.meanLuminance)
        let bright = clamp01(max(reading.brightLuminance, mean))
        if allowsDarkText, mean > 0.8, reading.luminanceStdDev < 0.06 {
            return AdaptiveShadow(tightAlphaScale: 1, wideAlphaScale: 0.6, prefersDarkText: true)
        }
        let x = pow(bright, 1 / 2.2)
        let texture = reading.texture.isFinite ? max(0, reading.texture) : 0
        var base = policy.base(at: x)
        if texture > policy.textureFloorStart {
            base = max(base, policy.textureFloorBase + policy.textureFloorSlope * (texture - policy.textureFloorStart))
        }
        let busy = policy.textureFull > 0 ? clamp01(texture / policy.textureFull) : 0
        var tight = min(policy.maxTight, max(policy.minScale, base))
        var wide = min(policy.maxWide, max(policy.minScale, base * (1 + policy.busyWide * busy)))
        if preset.isFinite, preset > 0, preset < 1 {
            let floor = policy.floor(at: x, texture: texture) / preset
            tight = min(policy.maxTight / preset, max(tight, floor))
            wide = min(policy.maxWide / preset, max(wide, floor))
        }
        return AdaptiveShadow(tightAlphaScale: tight, wideAlphaScale: wide)
    }
}
