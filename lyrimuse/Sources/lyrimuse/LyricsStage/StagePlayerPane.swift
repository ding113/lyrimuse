import AppKit
import Combine
import LyrimuseCore
import QuartzCore

// 歌词窗口左栏「播放器」:专辑封面、歌名 / 歌手 · 专辑(带星和「⋯」)、进度条和时间、播放控制五键、音量。
// 几何在 Core `LyricsWindowPlayerLayout`(对着 Apple Music 歌词页量的那一套);画在一棵 Core Animation 图层树上
// (`StagePlayerPaneLayer`),真窗口用 `StagePlayerPaneView` 托着接鼠标,设置页预览和离屏截图各自另建一份图层树。
//
// 跟旧 SwiftUI 窗口一样把每秒的进度刷新隔开:进度条是一段交给 Core Animation 的线性动画(从此刻一路走到曲末,换锚点、
// 暂停、跳转时重排一次),主线程每秒只改两行时间字;播放状态由 `StagePlayerFeed` 收拢,值没变不往下发。

// MARK: - 状态

/// 左栏此刻要画的东西。真窗口由 `StagePlayerFeed` 从播放协调器收拢,设置页预览给一份示例。
struct StagePlayerPaneState: Equatable {
    /// 进度:`sampledAt`(`CACurrentMediaTime`)那一刻在 `positionMs`,在走时按 `rate` 往前推。
    struct Progress: Equatable {
        var positionMs: Double = 0
        var sampledAt: CFTimeInterval = 0
        var durationMs: Int = 0
        var rate: Double = 1
        var running = false

        func positionMs(at now: CFTimeInterval) -> Double {
            var p = positionMs
            if running, rate > 0 { p += (now - sampledAt) * 1000 * rate }
            p = max(0, p)
            return durationMs > 0 ? min(p, Double(durationMs)) : p
        }

        func fraction(at now: CFTimeInterval) -> Double {
            durationMs > 0 ? min(1, max(0, positionMs(at: now) / Double(durationMs))) : 0
        }
    }

    /// 有一首在放(含广告、电台口白);没有时左栏不出。
    var hasTrack = false
    var artwork: CGImage?
    /// 广告中:封面换成喇叭,歌名写「广告中」,第二行留空。
    var adBreak = false
    var title = ""
    var subtitle = ""
    /// 封面缩放、播放键字形跟这个(缓收版,切歌间隙不闪)。
    var isPlaying = false
    /// nil = 这个播放器没有「喜欢」,不画星。
    var favorited: Bool?
    var shuffleShown = false
    var shuffleActive = false
    var repeatShown = false
    var repeatActive = false
    var repeatOne = false
    /// 播放控制被拦下时的说明(上一首 / 播放 / 下一首半透明,悬停给这一句)。
    var withheldReason: String?
    /// nil = 读不到音量。
    var volume: Int?
    /// 调不了音量、但说得清怎么才能调:音量那一排灰着,悬停给这一句。
    var volumeHint: String?
    var volumeHintLevel: Int?
    var progress = Progress()
    /// 拖进度条按下那一拍是哪一首:松手时换了歌就不跳。
    var trackKey = ""
    /// 背景的平均色调(HSB,0…1;`WindowBackgroundLayers` 的 tint*,烘焙背景的平均色)。次级元素按它染色(16 审计第 42 条);
    /// nil = 还没烘出来,次级元素退回半透明白。
    struct Tint: Equatable {
        var hue: Double
        var saturation: Double
        var brightness: Double
    }
    var backgroundTint: Tint?

    var showsVolumeRow: Bool { volume != nil || volumeHint != nil }
}

/// 左栏里能点的东西。
enum StagePlayerPaneControl: Hashable, CaseIterable {
    case favorite, more, progress, shuffle, previous, playPause, next, repeatMode, mute, volume
}

// MARK: - 图层树

/// 左栏的整棵图层树,铺满窗口内容区(y 向下,跟 `LyricsWindowPlayerLayout` 同一套坐标)。只管画和命中,不接事件。
///
/// 文字和控件的颜色照旧窗口的口径:歌名、播放三键是白(三键 0.72 / 0.85,旧窗口对拍 AM 的值);歌手行、时间行、进度已播段
/// 是背景色相的提亮、低饱和版(原版对 AM 歌词页逐通道反解的三档,`StagePlayerPaneColors`,16 审计第 42 条),进度轨道白 0.25,
/// 音量那一排照原版音量胶囊。都按普通混合画(颜色本身已经带着背景的色调,不再叠加亮合成)。
@MainActor
final class StagePlayerPaneLayer: CALayer {
    static let skipOpacity: Float = 0.72
    static let playOpacity: Float = 0.85
    static let modeIdleOpacity: Float = 0.55
    static let titleFont = NSFont.systemFont(ofSize: 17, weight: .semibold)
    static let subtitleFont = NSFont.systemFont(ofSize: 15.5)
    static let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    /// 歌名旁圆钮边长、间距(同旧窗口 `LyricsWindowControlScale.titleButtonSide`)。
    static let circleSide = LyricsWindowControlScale.titleButtonSide
    static let circleSpacing = LyricsWindowControlScale.titleButtonSpacing

    private(set) var layout: LyricsWindowPlayerLayout?
    private(set) var state = StagePlayerPaneState()
    private(set) var textScale: CGFloat = 2
    var reduceMotion = false
    /// 歌名一行右边那两颗圆钮(星、「⋯」)画不画。OBS 的歌词窗口样式关掉:直播画面里点不了(15 章)。
    var showsTitleButtons = true
    /// 次级元素的颜色档(调参文件 `window.playerPane`;默认是原版反解的值)。
    var colors = StagePlayerPaneColors()
    /// 背景是封面做的动态背景:次级元素按背景色调染色;关着(纯色底)时退回半透明白(同原版只在封面背景上染色)。
    var tintsWithBackground = true
    /// 播放控制此刻露着没有(「闲置时隐藏」淡出时为 false,见 `setControlsVisible`)。歌名一行跟着它:露着时靠左带圆钮,
    /// 藏着时圆钮跟着藏、字在封面下居中。
    private(set) var controlsVisible = true
    /// 歌名一行上一次排成居中没有(换排法时字缓动过去、圆钮淡出淡入)。
    private var titleCentered: Bool?
    /// 指针停在哪颗上 / 按着哪颗(按下缩小、悬停提亮)。
    private(set) var hovered: StagePlayerPaneControl?
    private(set) var pressed: StagePlayerPaneControl?

    private let coverHost = CALayer()
    private let cover = CALayer()
    private let coverGlyph = CALayer()
    private let titleSolid = CALayer()
    private let titleVibrant = CALayer()
    private let titleLayer = WebLyricsMarqueeLayer()
    private let subtitleLayer = WebLyricsMarqueeLayer()
    private let favoriteCircle = CALayer()
    private let favoriteGlyph = CALayer()
    private let moreCircle = CALayer()
    private let moreGlyph = CALayer()
    /// 进度条、时间、播放控制、音量:闲置淡出时这两层一起淡。
    private let controlsSolid = CALayer()
    private let controlsVibrant = CALayer()
    private let barTrack = CALayer()
    private let barClip = CALayer()
    private let barFill = CALayer()
    private let elapsedLayer = CATextLayer()
    private let durationLayer = CATextLayer()
    private var glyphs: [WebLyricsControlsLayout.Button: CALayer] = [:]
    private let shuffleFill = CALayer()
    private let repeatFill = CALayer()
    private let volumeTrack = CALayer()
    private let volumeClip = CALayer()
    private let volumeFill = CALayer()
    private let volumeLow = CALayer()
    private let volumeHigh = CALayer()
    private(set) var controlsLayout: WebLyricsControlsLayout?
    /// 各控件此刻的命中框(y 向下)。没画出来的不在里面。
    private(set) var hits: [StagePlayerPaneControl: CGRect] = [:]
    /// 音量滑杆的轨道(拖动换算用)。
    private(set) var volumeTrackFrame: CGRect?
    private var artworkShown: CGImage?
    private var artworkPrimed = false
    private var playingShown: Bool?
    private var elapsedShown = ""
    private var durationShown = ""

    override init() {
        super.init()
        isGeometryFlipped = true
        let quiet: [CALayer] = [self, coverHost, cover, coverGlyph, titleSolid, titleVibrant, favoriteCircle, favoriteGlyph,
                                moreCircle, moreGlyph, controlsSolid, controlsVibrant, barTrack, barClip, barFill, elapsedLayer,
                                durationLayer, shuffleFill, repeatFill, volumeTrack, volumeClip, volumeFill, volumeLow, volumeHigh]
        WebLyricsDraw.noActions(quiet)
        for l in [elapsedLayer, durationLayer] {
            l.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "string": NSNull(), "contents": NSNull(),
                         "hidden": NSNull(), "opacity": NSNull(), "foregroundColor": NSNull()]
        }
        cover.cornerRadius = 12
        cover.cornerCurve = .continuous
        cover.masksToBounds = true
        cover.contentsGravity = .resizeAspectFill
        // 高清替代动辄 3000px,缩进 460pt 以内:三线性缩小(带多级纹理)才不出锯齿和摩尔纹。
        cover.minificationFilter = .trilinear
        cover.addSublayer(coverGlyph)
        coverHost.addSublayer(cover)
        coverHost.shadowColor = NSColor.black.cgColor
        coverHost.shadowRadius = 26
        coverHost.shadowOffset = CGSize(width: 0, height: 12)
        coverHost.shadowOpacity = 0.45
        addSublayer(coverHost)

        // 次级元素那两组(`titleVibrant`、`controlsVibrant`)普通混合:颜色本身按背景色调算好了(`vibrantColor`)。
        for group in [titleSolid, titleVibrant, controlsVibrant, controlsSolid] { addSublayer(group) }
        titleSolid.addSublayer(titleLayer)
        titleVibrant.addSublayer(subtitleLayer)
        for l in [favoriteCircle, favoriteGlyph, moreCircle, moreGlyph] { titleSolid.addSublayer(l) }

        for l in [barTrack, elapsedLayer, durationLayer, volumeTrack, volumeLow, volumeHigh] { controlsVibrant.addSublayer(l) }
        for t in [elapsedLayer, durationLayer] {
            t.isWrapped = false
            t.truncationMode = .end
        }
        durationLayer.alignmentMode = .right
        barTrack.cornerRadius = LyricsWindowPlayerLayout.barHeight / 2
        barClip.cornerRadius = LyricsWindowPlayerLayout.barHeight / 2
        barClip.masksToBounds = true
        barFill.cornerRadius = LyricsWindowPlayerLayout.barHeight / 2
        barFill.anchorPoint = .zero
        barClip.addSublayer(barFill)
        controlsSolid.addSublayer(barClip)
        volumeTrack.cornerRadius = 3
        volumeClip.cornerRadius = 3
        volumeClip.masksToBounds = true
        volumeFill.cornerRadius = 3
        volumeFill.anchorPoint = .zero
        volumeClip.addSublayer(volumeFill)
        controlsSolid.addSublayer(volumeClip)
        for fill in [shuffleFill, repeatFill] { controlsSolid.addSublayer(fill) }
        for button in WebLyricsControlsLayout.Button.allCases {
            let l = CALayer()
            WebLyricsDraw.noActions([l])
            controlsSolid.addSublayer(l)
            glyphs[button] = l
        }
    }

    override init(layer: Any) { super.init(layer: layer) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: 摆放

    /// 按这一份状态和几何画。`scale` 是画位图的倍数(窗口的 backingScaleFactor,离屏截图给它自己的)。
    func apply(_ s: StagePlayerPaneState, layout l: LyricsWindowPlayerLayout, scale: CGFloat) {
        state = s
        layout = l
        textScale = scale
        hits = [:]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for group in [titleSolid, titleVibrant, controlsSolid, controlsVibrant] { group.frame = bounds }
        placeCover(s, l)
        placeTitle(s, l, scale: scale)
        placeControls(s, l, scale: scale)
        CATransaction.commit()
    }

    private func placeCover(_ s: StagePlayerPaneState, _ l: LyricsWindowPlayerLayout) {
        guard let c = l.cover else {
            coverHost.isHidden = true
            return
        }
        coverHost.isHidden = false
        // 带着暂停时的缩小变换,只能设 bounds + position(设 frame 会按当前缩放反算 bounds)。
        coverHost.bounds = CGRect(origin: .zero, size: c.size)
        coverHost.position = CGPoint(x: c.midX, y: c.midY)
        cover.frame = coverHost.bounds
        coverHost.shadowPath = CGPath(roundedRect: coverHost.bounds, cornerWidth: 12, cornerHeight: 12, transform: nil)
        let artwork = s.adBreak ? nil : s.artwork
        if artwork !== artworkShown || !artworkPrimed {
            // 换封面淡入 0.5s(同旧窗口的封面卡);第一次直接上。
            if artworkPrimed, !reduceMotion {
                let fade = CABasicAnimation(keyPath: "contents")
                fade.duration = 0.5
                cover.add(fade, forKey: "lyrimuse.cover-fade")
            }
            artworkPrimed = true
            artworkShown = artwork
            cover.contents = artwork
        }
        cover.backgroundColor = artwork == nil ? NSColor.white.withAlphaComponent(0.1).cgColor : nil
        if artwork == nil {
            coverGlyph.isHidden = false
            let glyph = WebLyricsDraw.symbol(s.adBreak ? "megaphone.fill" : "music.note", size: 44, color: .white,
                                             scale: textScale)
            WebLyricsDraw.place(coverGlyph, glyph, center: CGPoint(x: c.width / 2, y: c.height / 2), scale: textScale)
            coverGlyph.opacity = 0.6
        } else {
            coverGlyph.isHidden = true
        }
        // 暂停时封面缩到 0.732(对拍 AM:暂停 599px@2x / 满幅 818px),弹簧 0.5s、阻尼 0.72;减弱动态效果时直接变。
        if s.isPlaying != playingShown {
            let k: CGFloat = s.isPlaying ? 1 : 0.732
            let target = CATransform3DMakeScale(k, k, 1)
            if playingShown != nil, !reduceMotion {
                let spring = CASpringAnimation(keyPath: "transform")
                spring.mass = 1
                spring.stiffness = pow(2 * .pi / 0.5, 2)
                spring.damping = 4 * .pi * 0.72 / 0.5
                spring.fromValue = NSValue(caTransform3D: coverHost.presentation()?.transform ?? coverHost.transform)
                spring.toValue = NSValue(caTransform3D: target)
                spring.duration = spring.settlingDuration
                coverHost.add(spring, forKey: "lyrimuse.cover-scale")
            }
            coverHost.transform = target
            playingShown = s.isPlaying
        }
    }

    /// 歌名一行(17pt 半粗,白)、歌手 · 专辑一行(15.5pt,背景色调的副行那一档),两行各 22 高、叠 −3,装不下就滚(左端渐隐
    /// 24、右端 32)。排法跟播放控制同进退(`LyricsWindowTitleLayout`):
    /// - 控件露着:字靠左;右边 26 的圆钮:星(播放器有「喜欢」才有)、「⋯」,间隔 8,跟两行字竖直居中;字和圆钮之间至少 12 + 8。
    /// - 控件关着、或者闲置隐藏着:两颗圆钮藏起来(不接点、读屏里没有),字在封面下居中。
    /// `animated`:这一次换了排法时,字的位置缓动过去、圆钮淡出淡入,时长同闲置淡出 / 唤回(`LyricsWindowChromeIdle`)。
    private func placeTitle(_ s: StagePlayerPaneState, _ l: LyricsWindowPlayerLayout, scale: CGFloat, animated: Bool = false) {
        let t = l.title(controlsShown: l.options.showsControls && controlsVisible, showsButtons: showsTitleButtons,
                        hasStar: s.favorited != nil)
        let switching = titleCentered != nil && titleCentered != t.centered
        titleCentered = t.centered
        let animate = animated && switching && !reduceMotion
        let duration = t.centered ? LyricsWindowChromeIdle.fadeOutSeconds : LyricsWindowChromeIdle.fadeInSeconds
        let marquee = !reduceMotion
        let lines: [(layer: WebLyricsMarqueeLayer, text: String, font: NSFont, color: NSColor)] = [
            (titleLayer, s.title, Self.titleFont, NSColor.white),
            (subtitleLayer, s.subtitle, Self.subtitleFont, Self.vibrantColor(colors.subtitle, tint: tint)),
        ]
        for (index, line) in lines.enumerated() {
            let from = line.layer.presentation()?.position ?? line.layer.position
            let lineFrame = t.lineFrame(textWidth: Self.textWidth(line.text, font: line.font), line: index)
            line.layer.show(line.text, font: line.font, color: line.color, frame: lineFrame, scale: scale,
                            leadingFade: 24, trailingFade: 32, animating: marquee)
            if animate, from != line.layer.position {
                let slide = CABasicAnimation(keyPath: "position")
                slide.fromValue = NSValue(point: from)
                slide.toValue = NSValue(point: line.layer.position)
                slide.duration = duration
                slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                line.layer.add(slide, forKey: "lyrimuse.title-slide")
            } else if switching {
                line.layer.removeAnimation(forKey: "lyrimuse.title-slide")
            }
        }
        // 圆钮:藏着时框照样排好(淡出时停在原处),只是不接点。
        hits[.more] = nil
        hits[.favorite] = nil
        moreCircle.isHidden = t.more == nil
        moreGlyph.isHidden = t.more == nil
        favoriteCircle.isHidden = t.star == nil
        favoriteGlyph.isHidden = t.star == nil
        if let more = t.more {
            circle(moreCircle, moreGlyph, frame: more, symbol: "ellipsis", control: .more, scale: scale)
            if t.buttonsShown { hits[.more] = more.insetBy(dx: -4, dy: -6) }
        }
        if let star = t.star, let favorited = s.favorited {
            circle(favoriteCircle, favoriteGlyph, frame: star, symbol: favorited ? "star.fill" : "star", control: .favorite,
                   scale: scale)
            if t.buttonsShown { hits[.favorite] = star.insetBy(dx: -4, dy: -6) }
        }
        let target: Float = t.buttonsShown ? 1 : 0
        for b in [moreCircle, moreGlyph, favoriteCircle, favoriteGlyph] {
            let from = b.presentation()?.opacity ?? b.opacity
            b.opacity = target
            if animate, from != target {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = from
                fade.toValue = target
                fade.duration = duration
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                b.add(fade, forKey: "lyrimuse.title-buttons")
            } else if switching {
                b.removeAnimation(forKey: "lyrimuse.title-buttons")
            }
        }
    }

    /// 一行字画出来有多宽(同 `WebLyricsDraw.text` 的量法:向上取整、至少 1;空串 0)。
    static func textWidth(_ text: String, font: NSFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return max(1, ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width))
    }

    /// 圆钮:圆底白 0.16(悬停 0.26),字形 14pt 半粗、白 0.9;按下缩到 0.9。
    private func circle(_ base: CALayer, _ glyph: CALayer, frame: CGRect, symbol: String, control: StagePlayerPaneControl,
                        scale: CGFloat) {
        let hot = hovered == control
        base.bounds = CGRect(origin: .zero, size: frame.size)
        base.position = CGPoint(x: frame.midX, y: frame.midY)
        base.cornerRadius = frame.height / 2
        base.backgroundColor = NSColor.white.withAlphaComponent(hot ? 0.26 : 0.16).cgColor
        WebLyricsDraw.place(glyph, WebLyricsDraw.symbol(symbol, size: 14, weight: .semibold,
                                                        color: NSColor.white.withAlphaComponent(0.9), scale: scale),
                            center: CGPoint(x: frame.midX, y: frame.midY), scale: scale)
        let k: CGFloat = pressed == control ? 0.9 : 1
        for l in [base, glyph] { l.transform = CATransform3DMakeScale(k, k, 1) }
    }

    private func placeControls(_ s: StagePlayerPaneState, _ l: LyricsWindowPlayerLayout, scale: CGFloat) {
        guard let bar = l.progressBar, let timeRow = l.timeRow, let row = l.controlsRow else {
            controlsSolid.isHidden = true
            controlsVibrant.isHidden = true
            controlsLayout = nil
            volumeTrackFrame = nil
            return
        }
        controlsSolid.isHidden = false
        controlsVibrant.isHidden = false
        // 进度条:轨道白 0.25;已播段是背景色调的那一档(原版 0.92 档),满宽胶囊整条往左移出、外面按固定的满宽胶囊裁一次
        // (圆头跟进度无关,`ProgressFillGeometry`),移出量交给 Core Animation 走(`syncProgress`)。
        barTrack.frame = bar
        barTrack.backgroundColor = NSColor.white.withAlphaComponent(CGFloat(colors.progressTrackAlpha)).cgColor
        barClip.frame = bar
        barFill.bounds = CGRect(x: 0, y: 0, width: bar.width, height: bar.height)
        barFill.backgroundColor = Self.vibrantColor(colors.progressFill, tint: tint).cgColor
        hits[.progress] = bar.insetBy(dx: 0, dy: -9)
        elapsedLayer.frame = Self.timeFrame(in: CGRect(x: timeRow.minX, y: timeRow.minY, width: timeRow.width / 2,
                                                       height: timeRow.height))
        durationLayer.frame = Self.timeFrame(in: CGRect(x: timeRow.midX, y: timeRow.minY, width: timeRow.width / 2,
                                                        height: timeRow.height))
        for t in [elapsedLayer, durationLayer] { t.contentsScale = scale }
        elapsedShown = ""
        durationShown = ""

        // 播放控制一排(同旧窗口 `playbackControls`):随机贴左缘、循环贴右缘,上一首 / 播放 / 下一首成组居中。
        let m = l.transport
        let skipWidth = WebLyricsDraw.symbol("backward.fill", size: m.skipFontSize, color: .white, scale: scale)?.size.width
            ?? m.skipFontSize
        let cl = WebLyricsControlsLayout(width: row.width, rowTop: row.minY, rowHeight: row.height, skipGlyphWidth: skipWidth)
        controlsLayout = cl
        let withheld: Float = s.withheldReason == nil ? 1 : Float(PlaybackCoordinator.withheldControlOpacity)
        let items: [(WebLyricsControlsLayout.Button, StagePlayerPaneControl, String, CGFloat, Float, Bool)] = [
            (.shuffle, .shuffle, "shuffle", m.modeFontSize, s.shuffleActive ? 1 : Self.modeIdleOpacity, s.shuffleShown),
            (.previous, .previous, "backward.fill", m.skipFontSize, Self.skipOpacity * withheld, true),
            (.playPause, .playPause, s.isPlaying ? "pause.fill" : "play.fill", m.playFontSize, Self.playOpacity * withheld, true),
            (.next, .next, "forward.fill", m.skipFontSize, Self.skipOpacity * withheld, true),
            (.repeatMode, .repeatMode, s.repeatOne ? "repeat.1" : "repeat", m.modeFontSize,
             s.repeatActive ? 1 : Self.modeIdleOpacity, s.repeatShown),
        ]
        for (button, control, name, size, opacity, shown) in items {
            guard let layer = glyphs[button], let cell = cl.cells[button] else { continue }
            layer.isHidden = !shown
            guard shown, let g = WebLyricsDraw.symbol(name, size: size, color: .white, scale: scale) else { continue }
            layer.contents = g.image
            layer.contentsScale = scale
            layer.bounds = CGRect(origin: .zero, size: g.size)
            layer.position = CGPoint(x: row.minX + cell.midX, y: cell.midY)
            let lift: Float = hovered == control ? 0.2 : 0
            layer.opacity = min(1, opacity + lift)
            let k: CGFloat = pressed == control ? 0.86 : 1
            layer.transform = CATransform3DMakeScale(k, k, 1)
            let hit = Self.buttonHit(cl, button, rowX: row.minX)
            if let hit { hits[control] = hit }
        }
        // 随机 / 循环点亮时那圈胶囊底:字形四周横 3、竖 4(同旧窗口 modeToggleButton),白 0.22。
        for (fill, button, active, shown) in [(shuffleFill, WebLyricsControlsLayout.Button.shuffle, s.shuffleActive, s.shuffleShown),
                                              (repeatFill, .repeatMode, s.repeatActive, s.repeatShown)] {
            let glyph = glyphs[button]
            let size = CGSize(width: (glyph?.bounds.width ?? 0) + 6, height: (glyph?.bounds.height ?? 0) + 8)
            fill.isHidden = !(shown && active)
            fill.bounds = CGRect(origin: .zero, size: size)
            fill.position = glyph?.position ?? .zero
            fill.cornerRadius = size.height / 2
            fill.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
            fill.transform = glyph?.transform ?? CATransform3DIdentity
        }

        // 音量:左喇叭(点了静音)、轨道、右喇叭,同进度条的粗细;调不了时整排灰着(0.4)。
        guard let v = l.volumeRow, s.showsVolumeRow else {
            for x in [volumeTrack, volumeClip, volumeLow, volumeHigh] { x.isHidden = true }
            volumeTrackFrame = nil
            return
        }
        for x in [volumeTrack, volumeClip, volumeLow, volumeHigh] { x.isHidden = false }
        let level = s.volume ?? s.volumeHintLevel ?? 0
        let lowName = level == 0 ? "speaker.slash.fill" : "speaker.fill"
        // 喇叭画成白,透明度放在图层上(原版音量胶囊的图标白 0.9;指针停在静音那颗上时提到 1)。
        let low = WebLyricsDraw.symbol(lowName, size: 13, color: .white, scale: scale)
        let high = WebLyricsDraw.symbol("speaker.wave.3.fill", size: 13, color: .white, scale: scale)
        let lowCell = CGRect(x: v.minX, y: v.minY, width: 22, height: v.height)
        let highCell = CGRect(x: v.maxX - 22, y: v.minY, width: 22, height: v.height)
        WebLyricsDraw.place(volumeLow, low, center: CGPoint(x: lowCell.minX + (low?.size.width ?? 0) / 2, y: lowCell.midY),
                            scale: scale)
        WebLyricsDraw.place(volumeHigh, high, center: CGPoint(x: highCell.maxX - (high?.size.width ?? 0) / 2, y: highCell.midY),
                            scale: scale)
        let track = CGRect(x: lowCell.maxX + 6, y: (v.midY - 3).rounded(), width: max(10, highCell.minX - 6 - lowCell.maxX - 6),
                           height: 6)
        volumeTrackFrame = track
        volumeTrack.frame = track
        volumeTrack.backgroundColor = NSColor.white.withAlphaComponent(CGFloat(colors.volumeTrackAlpha)).cgColor
        volumeClip.frame = track
        volumeFill.bounds = CGRect(origin: .zero, size: track.size)
        volumeFill.backgroundColor = NSColor.white.withAlphaComponent(CGFloat(colors.volumeFillAlpha)).cgColor
        showVolume(level)
        let dim: Float = s.volume == nil ? 0.4 : 1
        for x in [volumeTrack, volumeClip] { x.opacity = dim }
        // 喇叭平时 `volumeIconAlpha`,指针停在左边那颗(静音)上时提亮到 1。
        let speaker = Float(colors.volumeIconAlpha)
        volumeHigh.opacity = dim * speaker
        volumeLow.opacity = s.volume != nil && hovered == .mute ? 1 : dim * speaker
        if s.volume != nil {
            hits[.volume] = track.insetBy(dx: -4, dy: -8)
            hits[.mute] = lowCell.insetBy(dx: -4, dy: -2)
        } else {
            // 灰着的那一排整排是一个说明(悬停给 `volumeHint`),不接拖动。
            hits[.volume] = v
        }
    }

    /// 主键的命中区:格子横向扩到跟邻键的一半间距、最多 22,竖向至少 44(`WebLyricsControlsLayout.button(at:)` 的同一套)。
    private static func buttonHit(_ cl: WebLyricsControlsLayout, _ button: WebLyricsControlsLayout.Button,
                                  rowX: CGFloat) -> CGRect? {
        guard let cell = cl.cells[button] else { return nil }
        // 取格子四周扩开的框里能被 `button(at:)` 认成这颗的那一块:横向逐点探到边界。
        var minX = cell.minX, maxX = cell.maxX
        while minX > cell.minX - WebLyricsControlsLayout.hitReach, cl.button(at: CGPoint(x: minX - 1, y: cell.midY)) == button { minX -= 1 }
        while maxX < cell.maxX + WebLyricsControlsLayout.hitReach, cl.button(at: CGPoint(x: maxX + 1, y: cell.midY)) == button { maxX += 1 }
        let grow = max(0, (WebLyricsControlsLayout.minimumHitSize - cell.height) / 2)
        return CGRect(x: rowX + minX, y: cell.minY - grow, width: maxX - minX, height: cell.height + grow * 2)
    }

    private static func timeFrame(in slot: CGRect) -> CGRect {
        let font = timeFont
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let inset = max(0, (slot.height - lineHeight) / 2).rounded(.down)
        return CGRect(x: slot.minX, y: slot.minY + inset, width: slot.width, height: max(lineHeight, slot.height - inset))
    }

    // MARK: 进度、时间、音量

    /// 进度条画到此刻:`scrub` 给了就停在那里(拖动中);在走就交给 Core Animation 一路线性走到曲末,不再每秒叫主线程。
    func syncProgress(now: CFTimeInterval, scrub: Double? = nil) {
        guard let bar = layout?.progressBar, bar.width > 0 else { return }
        let p = state.progress
        let w = bar.width
        let f = scrub ?? p.fraction(at: now)
        let x = -ProgressFillGeometry.leadingOffset(containerWidth: w, fraction: CGFloat(f))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        barFill.removeAnimation(forKey: "lyrimuse.progress")
        barFill.position = CGPoint(x: x, y: 0)
        if scrub == nil, p.running, p.rate > 0, p.durationMs > 0, !reduceMotion {
            let remaining = (Double(p.durationMs) - p.positionMs(at: now)) / 1000 / p.rate
            if remaining > 0.05 {
                let a = CABasicAnimation(keyPath: "position.x")
                a.fromValue = x
                a.toValue = 0
                a.duration = remaining
                a.timingFunction = CAMediaTimingFunction(name: .linear)
                barFill.position = CGPoint(x: 0, y: 0)
                barFill.add(a, forKey: "lyrimuse.progress")
            }
        }
        CATransaction.commit()
        let shownMs = scrub.map { $0 * Double(p.durationMs) } ?? p.positionMs(at: now)
        setTimes(elapsedMs: shownMs, durationMs: p.durationMs)
    }

    /// 两行时间:左边已播、右边总长(同 AM「0:20 ··· 3:12」),时长不知道时两行都空。
    func setTimes(elapsedMs: Double, durationMs: Int) {
        let elapsed = durationMs > 0 ? Self.format(Int(elapsedMs)) : ""
        let total = durationMs > 0 ? Self.format(durationMs) : ""
        let color = Self.vibrantColor(colors.time, tint: tint)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if elapsed != elapsedShown {
            elapsedShown = elapsed
            elapsedLayer.string = NSAttributedString(string: elapsed, attributes: [.font: Self.timeFont, .foregroundColor: color])
        }
        if total != durationShown {
            durationShown = total
            durationLayer.string = NSAttributedString(string: total, attributes: [.font: Self.timeFont, .foregroundColor: color])
        }
        CATransaction.commit()
    }

    /// 音量已填段画到 `level`(0…100),拖动中当场跟手。
    func showVolume(_ level: Int) {
        guard let track = volumeTrackFrame else { return }
        let f = CGFloat(min(100, max(0, level))) / 100
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        volumeFill.position = CGPoint(x: -ProgressFillGeometry.leadingOffset(containerWidth: track.width, fraction: f), y: 0)
        CATransaction.commit()
    }

    static func format(_ ms: Int) -> String {
        let seconds = max(0, ms / 1000)
        return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }

    // MARK: 颜色

    /// 此刻用来染色的背景色调:动态背景关着时不用。
    private var tint: StagePlayerPaneState.Tint? { tintsWithBackground ? state.backgroundTint : nil }

    /// 一档次级颜色(同原版 `amVibrantColor`):色相取背景,饱和度 = min(上限, 背景饱和 × 倍数),亮度按档位、要跟背景拉开时
    /// 提亮(`AMVibrancy.brightness`)。背景色调还没有、或者背景几乎没有颜色(饱和 ≤ 0.01)时退回半透明白。
    static func vibrantColor(_ tier: StageVibrancyTier, tint: StagePlayerPaneState.Tint?) -> NSColor {
        guard let tint, tint.saturation > 0.01 else { return NSColor(white: 1, alpha: CGFloat(tier.fallbackAlpha)) }
        let v = AMVibrancy.brightness(base: tier.brightness, backgroundBrightness: tint.brightness,
                                      backgroundSaturation: tint.saturation,
                                      minContrast: tier.minContrast >= 0 ? tier.minContrast : nil)
        return NSColor(hue: CGFloat(tint.hue), saturation: CGFloat(min(tier.saturationCap, tint.saturation * tier.saturationScale)),
                       brightness: CGFloat(v), alpha: 1)
    }

    // MARK: 命中、悬停、闲置

    /// 这一点(y 向下)落在哪颗上。进度条只在能跳转时算(`seekable`)。
    func control(at point: CGPoint, seekable: Bool) -> StagePlayerPaneControl? {
        let order: [StagePlayerPaneControl] = [.favorite, .more, .mute, .volume, .shuffle, .previous, .playPause, .next,
                                               .repeatMode, .progress]
        for c in order {
            guard let rect = hits[c], rect.contains(point) else { continue }
            if c == .progress, !seekable { return nil }
            return c
        }
        return nil
    }

    /// 进度条横坐标对应的比例。
    func progressFraction(atX x: CGFloat) -> Double {
        guard let bar = layout?.progressBar, bar.width > 0 else { return 0 }
        return Double(min(1, max(0, (x - bar.minX) / bar.width)))
    }

    /// 音量滑杆横坐标对应的音量(0…100)。
    func volume(atX x: CGFloat) -> Int? {
        guard let track = volumeTrackFrame, track.width > 0 else { return nil }
        return Int((min(1, max(0, (x - track.minX) / track.width)) * 100).rounded())
    }

    func setHover(_ control: StagePlayerPaneControl?) {
        guard control != hovered else { return }
        hovered = control
        reapply()
    }

    func setPressed(_ control: StagePlayerPaneControl?) {
        guard control != pressed else { return }
        pressed = control
        reapply()
    }

    private func reapply() {
        guard let layout else { return }
        let elapsed = elapsedShown, total = durationShown
        apply(state, layout: layout, scale: textScale)
        // `apply` 清了时间行的缓存;字没变,直接写回(不重排进度条的动画)。
        elapsedShown = ""
        durationShown = ""
        let color = Self.vibrantColor(colors.time, tint: tint)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        elapsedLayer.string = NSAttributedString(string: elapsed, attributes: [.font: Self.timeFont, .foregroundColor: color])
        durationLayer.string = NSAttributedString(string: total, attributes: [.font: Self.timeFont, .foregroundColor: color])
        CATransaction.commit()
        elapsedShown = elapsed
        durationShown = total
    }

    /// 闲置淡出:进度条、时间、播放控制、音量那几排,时长同 `LyricsWindowChromeIdle`。封面、歌名一直在;歌名一行跟着
    /// 换排法:控件藏起来时星和「⋯」跟着淡出、字缓动到封面下居中,露出来时回到靠左带圆钮(`placeTitle`)。
    func setControlsVisible(_ visible: Bool, animated: Bool) {
        controlsVisible = visible
        if let layout {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            placeTitle(state, layout, scale: textScale, animated: animated)
            CATransaction.commit()
        }
        let target: Float = visible ? 1 : 0
        for group in [controlsSolid, controlsVibrant] {
            let from = group.presentation()?.opacity ?? group.opacity
            group.opacity = target
            guard animated, from != target, !reduceMotion else { continue }
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = from
            a.toValue = target
            a.duration = visible ? LyricsWindowChromeIdle.fadeInSeconds : LyricsWindowChromeIdle.fadeOutSeconds
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            group.add(a, forKey: "lyrimuse.pane-idle")
        }
    }
}

// MARK: - 视图

/// 真窗口里托着左栏图层树的视图,铺满窗口内容区。只在左栏那一块接鼠标(别处 `hitTest` 返回 nil,点按、悬停、滚动照常落到
/// 歌词舞台上);左栏里空白的地方(封面、歌名)按下去照样拖窗口。
@MainActor
final class StagePlayerPaneView: NSView {
    let paneLayer = StagePlayerPaneLayer()
    private let hostLayer = CALayer()
    /// 左栏整个出没时淡入淡出、滑一下的那一层(普通图层:取 presentation 便宜)。
    private let fadeLayer = CALayer()
    var options = LyricsWindowPaneOptions() {
        didSet { if options != oldValue { relayout(restack: true) } }
    }
    /// 次级元素的颜色档从哪儿取(窗口给:歌词舞台此刻的参数表 `playerPane`);每次重排前问一次,调参文件改了在下一次重排时生效。
    var colorsProvider: (() -> StagePlayerPaneColors?)?
    /// 背景是不是封面做的动态背景(窗口按设置给):不是时次级元素退回半透明白。
    var tintsWithBackground = true {
        didSet { if tintsWithBackground != oldValue { relayout(restack: false) } }
    }
    private(set) var state = StagePlayerPaneState()
    private(set) var shownLayout: LyricsWindowPlayerLayout?
    /// 「⋯」:在这块框(视图坐标,y 向上)下面弹窗口菜单。
    var onMore: ((CGRect) -> Void)?
    /// 左栏上滚动:交给歌词舞台(左栏本身不滚)。
    var onScroll: ((NSEvent) -> Void)?
    /// 指针在左栏里动了、按了(闲置淡出用)。
    var onActivity: (() -> Void)?
    /// 指针停在某颗控件上 / 离开(停着时不淡出)。
    var onHoldChange: ((Bool) -> Void)?
    /// 左栏出没(歌词栏跟着让位,状态那一句跟着挪)。
    var onVisibilityChange: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?
    private var hovered: StagePlayerPaneControl?
    private var pressed: StagePlayerPaneControl?
    private var scrubFraction: Double?
    private var scrubTrack: String?
    private var draggingVolume = false
    private var tickTimer: Timer?
    private(set) var controlsHidden = false
    private var toolTipControls: [NSView.ToolTipTag: StagePlayerPaneControl] = [:]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        hostLayer.actions = ["sublayers": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer = hostLayer
        wantsLayer = true
        WebLyricsDraw.noActions([fadeLayer])
        hostLayer.addSublayer(fadeLayer)
        fadeLayer.addSublayer(paneLayer)
        paneLayer.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        fadeLayer.opacity = 0
        fadeLayer.isHidden = true
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        tickTimer?.invalidate()
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 左栏露着时它占的那一块(视图坐标,y 向下)。
    var paneFrame: CGRect? {
        guard let l = shownLayout, l.paneVisible else { return nil }
        return l.paneFrame
    }

    var isPaneVisible: Bool { shownLayout?.paneVisible == true }

    /// 按此刻的设置和状态、给定的尺寸排一份(歌词栏让位、状态那一句挪位都按它,跟左栏自己排的是同一份)。
    func layout(for size: CGSize) -> LyricsWindowPlayerLayout {
        LyricsWindowPlayerLayout(size: size, options: options, showsVolume: state.showsVolumeRow, hasTrack: state.hasTrack)
    }

    // MARK: 状态 → 图层

    func apply(_ next: StagePlayerPaneState) {
        guard next != state else { return }
        let restack = next.showsVolumeRow != state.showsVolumeRow || next.hasTrack != state.hasTrack
        state = next
        // 重排里会把进度条按新的锚点重挂一次(`syncProgress`)。
        relayout(restack: restack)
    }

    override func layout() {
        super.layout()
        relayout(restack: false)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        relayout(restack: false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTicking()
        if window == nil { tickTimer?.invalidate() }
    }

    /// 按此刻的尺寸、设置、状态重排。`restack` 是封面 / 播放控制 / 音量那一排出没换了排法(不是缩放窗口):整块交叉淡入,
    /// 不是一下跳过去。左栏整个出没时淡入淡出、轻轻滑一下。
    private func relayout(restack: Bool) {
        let l = layout(for: bounds.size)
        let wasVisible = shownLayout?.paneVisible ?? false
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadeLayer.frame = bounds
        paneLayer.frame = fadeLayer.bounds
        if restack, wasVisible, l.paneVisible, !paneLayer.reduceMotion {
            let t = CATransition()
            t.type = .fade
            t.duration = 0.3
            paneLayer.add(t, forKey: "lyrimuse.pane-restack")
        }
        if let colors = colorsProvider?() { paneLayer.colors = colors }
        paneLayer.tintsWithBackground = tintsWithBackground
        paneLayer.apply(state, layout: l, scale: scale)
        CATransaction.commit()
        let first = shownLayout == nil
        shownLayout = l
        if l.paneVisible != wasVisible || first {
            setPaneShown(l.paneVisible, animated: !first)
            onVisibilityChange?(l.paneVisible)
        }
        if scrubFraction == nil { syncProgress() } else { paneLayer.syncProgress(now: CACurrentMediaTime(), scrub: scrubFraction) }
        rebuildToolTips()
        refreshAccessibilityElements()
        updateTicking()
    }

    private func setPaneShown(_ shown: Bool, animated: Bool) {
        let target: Float = shown ? 1 : 0
        let from = fadeLayer.presentation()?.opacity ?? fadeLayer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if shown { fadeLayer.isHidden = false }
        fadeLayer.opacity = target
        if animated, from != target, !paneLayer.reduceMotion {
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.shownLayout?.paneVisible == false else { return }
                    self.fadeLayer.isHidden = true
                }
            }
            Self.addShowAnimations(to: fadeLayer, shown: shown, from: from)
        } else if !shown {
            fadeLayer.isHidden = true
        }
        CATransaction.commit()
    }

    /// 左栏整个出没的动画:淡入 0.42s(晚 0.08s 起,等歌词先动)、从左边 14pt 滑进来(0.55s,同背景人声展开那条曲线);
    /// 收起 0.28s 淡出、往左滑 14pt。离屏验过渡(`StageOffscreen.renderPaneTransition`)也用这一份。
    static func addShowAnimations(to layer: CALayer, shown: Bool, from: Float) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = shown ? 1 : 0
        fade.duration = shown ? 0.42 : 0.28
        fade.beginTime = shown ? CACurrentMediaTime() + 0.08 : 0
        fade.fillMode = .backwards
        fade.timingFunction = CAMediaTimingFunction(name: shown ? .easeInEaseOut : .easeOut)
        layer.add(fade, forKey: "lyrimuse.pane-fade")
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = shown ? -14 : 0
        slide.toValue = shown ? 0 : -14
        slide.duration = shown ? 0.55 : 0.28
        slide.beginTime = fade.beginTime
        slide.fillMode = .backwards
        slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        layer.add(slide, forKey: "lyrimuse.pane-slide")
    }

    /// 离屏截图用的一份:同样的状态和几何、此刻的进度,不挂动画(跑马灯停在开头、进度条停在此刻)。
    func snapshotLayer(size: CGSize, scale: CGFloat) -> CALayer {
        let copy = StagePlayerPaneLayer()
        copy.reduceMotion = true
        copy.colors = paneLayer.colors
        copy.tintsWithBackground = paneLayer.tintsWithBackground
        copy.frame = CGRect(origin: .zero, size: size)
        copy.apply(state, layout: layout(for: size), scale: scale)
        copy.syncProgress(now: CACurrentMediaTime(), scrub: scrubFraction)
        copy.setControlsVisible(!controlsHidden, animated: false)
        return copy
    }

    // MARK: 进度

    private func syncProgress() {
        paneLayer.syncProgress(now: CACurrentMediaTime())
    }

    /// 在走、左栏露着、窗口在屏上:每到下一整秒改一次时间字(进度条自己在 Core Animation 里走)。
    private func updateTicking() {
        let p = state.progress
        let wants = p.running && p.durationMs > 0 && isPaneVisible && options.showsControls && window?.isVisible == true
            && scrubFraction == nil
        guard wants else {
            tickTimer?.invalidate()
            tickTimer = nil
            return
        }
        guard tickTimer == nil else { return }
        scheduleTick()
    }

    private func scheduleTick() {
        let p = state.progress
        let now = CACurrentMediaTime()
        let ms = p.positionMs(at: now)
        let rate = max(0.1, p.rate)
        let wait = max(0.05, (1000 - ms.truncatingRemainder(dividingBy: 1000)) / 1000 / rate + 0.01)
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.tickTimer = nil
                // 窗口被整扇盖住时不改字(看不见);露出来那一刻 `windowDidChangeOcclusionState` 会补一次。
                if self.window?.occlusionState.contains(.visible) != false, self.scrubFraction == nil {
                    let p = self.state.progress
                    self.paneLayer.setTimes(elapsedMs: p.positionMs(at: CACurrentMediaTime()), durationMs: p.durationMs)
                }
                self.updateTicking()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    /// 窗口重新露出来(从被盖住、最小化回来):进度条和时间对齐到此刻。
    func resync() {
        guard scrubFraction == nil else { return }
        syncProgress()
        updateTicking()
    }

    // MARK: 闲置淡出

    func setControlsHidden(_ hidden: Bool, animated: Bool) {
        guard hidden != controlsHidden else { return }
        controlsHidden = hidden
        paneLayer.setControlsVisible(!hidden, animated: animated)
        // 星和「⋯」跟着藏 / 露:悬停说明和读屏元素按新的命中框重来。
        rebuildToolTips()
        refreshAccessibilityElements()
    }

    // MARK: 鼠标

    private func scenePoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: bounds.height - p.y)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let frame = paneFrame else { return nil }
        let local = convert(point, from: superview)
        let p = CGPoint(x: local.x, y: bounds.height - local.y)
        return frame.insetBy(dx: -6, dy: -10).contains(p) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    /// 收着的那几排(闲置淡出,连同歌名旁的星和「⋯」)不接点:点在那里只唤出控件。
    private func control(at p: CGPoint) -> StagePlayerPaneControl? {
        guard isPaneVisible else { return nil }
        let c = paneLayer.control(at: p, seekable: PlaybackCoordinator.shared.acceptsSeek)
        if controlsHidden { return nil }
        if c == .volume, state.volume == nil { return nil }
        return c
    }

    private func setHovered(_ c: StagePlayerPaneControl?) {
        guard c != hovered else { return }
        let held = c != nil
        let wasHeld = hovered != nil
        hovered = c
        paneLayer.setHover(c)
        if held != wasHeld { onHoldChange?(held) }
    }

    override func mouseMoved(with event: NSEvent) {
        let p = scenePoint(event)
        guard let frame = paneFrame, frame.insetBy(dx: -6, dy: -10).contains(p) else {
            setHovered(nil)
            return
        }
        onActivity?()
        setHovered(control(at: p))
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(nil)
    }

    override func mouseDown(with event: NSEvent) {
        let p = scenePoint(event)
        onActivity?()
        guard let c = control(at: p) else {
            // 封面、歌名、空白:拖窗口(同歌词舞台)。
            window?.performDrag(with: event)
            return
        }
        switch c {
        case .progress:
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            scrubTrack = state.trackKey
            scrub(to: paneLayer.progressFraction(atX: p.x))
        case .volume:
            draggingVolume = true
            setVolume(atX: p.x)
        default:
            pressed = c
            paneLayer.setPressed(c)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = scenePoint(event)
        if scrubFraction != nil {
            scrub(to: paneLayer.progressFraction(atX: p.x))
        } else if draggingVolume {
            setVolume(atX: p.x)
        } else if let pressed {
            // 按着拖出了那颗键:松开不算(同系统按钮)。
            let inside = control(at: p) == pressed
            paneLayer.setPressed(inside ? pressed : nil)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = scenePoint(event)
        defer {
            pressed = nil
            draggingVolume = false
            paneLayer.setPressed(nil)
            onActivity?()
        }
        if let f = scrubFraction {
            scrubFraction = nil
            let p = state.progress
            // 拖到一半换了歌:松手不跳(不然新歌被跳到同一比例处)。
            if scrubTrack == state.trackKey, p.durationMs > 0, PlaybackCoordinator.shared.acceptsSeek {
                PlaybackCoordinator.shared.seek(toMs: Int(f * Double(p.durationMs)))
            }
            scrubTrack = nil
            syncProgress()
            updateTicking()
            return
        }
        guard let pressed, control(at: p) == pressed else { return }
        perform(pressed)
    }

    override func scrollWheel(with event: NSEvent) {
        onActivity?()
        if let onScroll { onScroll(event) } else { super.scrollWheel(with: event) }
    }

    private func scrub(to f: Double) {
        scrubFraction = f
        tickTimer?.invalidate()
        tickTimer = nil
        paneLayer.syncProgress(now: CACurrentMediaTime(), scrub: f)
    }

    private func setVolume(atX x: CGFloat) {
        guard let v = paneLayer.volume(atX: x) else { return }
        paneLayer.showVolume(v)
        PlaybackCoordinator.shared.setVolume(v)
    }

    private func perform(_ c: StagePlayerPaneControl) {
        let p = PlaybackCoordinator.shared
        switch c {
        case .playPause:
            // 走协调器的乐观回声版:图标、封面缩放点了就动,不等轮询回读。
            p.userTogglePlayPause()
        case .previous:
            MusicPlaybackController.previousTrack()
        case .next:
            MusicPlaybackController.nextTrack()
        case .shuffle:
            p.setPlaybackMode(p.playbackMode == .shuffle ? .list : .shuffle)
        case .repeatMode:
            let options = p.playbackModeOptions
            p.setPlaybackMode((p.playbackMode ?? .list).nextRepeat(allowsRepeatOne: options.contains(.repeatOne),
                                                                   allowsRepeatAll: options.contains(.repeatAll)))
        case .favorite:
            p.toggleFavorited()
        case .more:
            onMore?(viewRect(of: .more) ?? .zero)
        case .mute:
            p.toggleMute()
        case .progress, .volume:
            break
        }
    }

    /// 控件的框换成视图坐标(y 向上)。
    func viewRect(of c: StagePlayerPaneControl) -> CGRect? {
        guard let r = paneLayer.hits[c] else { return nil }
        return CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
    }

    // MARK: 悬停说明

    private func rebuildToolTips() {
        removeAllToolTips()
        toolTipControls = [:]
        guard isPaneVisible else { return }
        for c in StagePlayerPaneControl.allCases {
            guard let rect = viewRect(of: c), tooltip(for: c) != nil else { continue }
            let tag = addToolTip(rect, owner: self, userData: nil)
            toolTipControls[tag] = c
        }
    }

    private func tooltip(for c: StagePlayerPaneControl) -> String? {
        let s = state
        switch c {
        case .favorite: return L10n.t(s.favorited == true ? "取消喜欢" : "喜欢")
        case .more: return L10n.t("更多")
        case .shuffle: return L10n.t("随机播放")
        case .repeatMode: return L10n.t(s.repeatOne ? "单曲循环" : "循环播放")
        case .previous: return s.withheldReason ?? L10n.t("上一首")
        case .playPause: return s.withheldReason ?? L10n.t("播放/暂停")
        case .next: return s.withheldReason ?? L10n.t("下一首")
        case .mute: return L10n.t(s.volume == 0 ? "取消静音" : "静音")
        case .volume: return s.volume == nil ? s.volumeHint : nil
        case .progress: return nil
        }
    }

    // MARK: 读屏

    /// 每颗控件的读屏元素,按控件留着复用。`NSAccessibilityElement` 没人持有,`accessibilityChildren` 一返回就被释放,
    /// 读屏接着问它的属性时只拿到「无效元素」(kAXErrorInvalidUIElement,屏上验证撞过)。框、名字、值在每次被问子元素时、
    /// 每次重排后更新。
    private var controlElements: [StagePlayerPaneControl: StagePaneAccessibilityElement] = [:]

    override func accessibilityChildren() -> [Any]? {
        guard isPaneVisible else { return [] }
        return StagePlayerPaneControl.allCases.compactMap { updatedAccessibilityElement($0) }
    }

    /// 这颗控件此刻的读屏元素(留着的那一个,属性按此刻的状态和几何刷新);没画出来、被闲置隐藏时给 nil(元素照样留着)。
    private func updatedAccessibilityElement(_ c: StagePlayerPaneControl) -> StagePaneAccessibilityElement? {
        // 没画出来的、藏着的(闲置隐藏;播放控制关着时歌名旁的两颗圆钮)都不给:藏着的圆钮没有命中框。
        guard let rect = viewRect(of: c), let label = accessibilityLabel(for: c) else { return nil }
        if controlsHidden { return nil }
        let e: StagePaneAccessibilityElement
        if let kept = controlElements[c] {
            e = kept
        } else {
            e = StagePaneAccessibilityElement()
            e.setAccessibilityParent(self)
            controlElements[c] = e
        }
        e.setAccessibilityFrameInParentSpace(rect)
        e.setAccessibilityLabel(label)
        e.press = nil
        e.step = nil
        switch c {
        case .progress:
            let p = state.progress
            e.setAccessibilityRole(.slider)
            e.setAccessibilityValue(StagePlayerPaneLayer.format(Int(p.positionMs(at: CACurrentMediaTime())))
                                    + " / " + StagePlayerPaneLayer.format(p.durationMs))
            e.step = { [weak self] up in self?.stepProgress(up) }
        case .volume:
            e.setAccessibilityRole(.slider)
            e.setAccessibilityValue("\(state.volume ?? state.volumeHintLevel ?? 0)%")
            if state.volume != nil { e.step = { up in Self.stepVolume(up) } }
        default:
            e.setAccessibilityRole(.button)
            e.setAccessibilitySelected((c == .shuffle && state.shuffleActive) || (c == .repeatMode && state.repeatActive))
            e.press = { [weak self] in self?.perform(c) }
        }
        return e
    }

    /// 重排后把留着的读屏元素跟上新的框和状态(读屏不一定马上再问一遍子元素)。
    private func refreshAccessibilityElements() {
        for c in Array(controlElements.keys) { _ = updatedAccessibilityElement(c) }
    }

    /// 读屏名(不带被拦下的说明;说明照旧在悬停里)。
    private func accessibilityLabel(for c: StagePlayerPaneControl) -> String? {
        switch c {
        case .progress: return L10n.t("播放进度")
        case .volume: return state.volume == nil ? state.volumeHint : L10n.t("音量")
        case .previous: return L10n.t("上一首")
        case .playPause: return L10n.t("播放/暂停")
        case .next: return L10n.t("下一首")
        default: return tooltip(for: c)
        }
    }

    /// 读屏 / 全键盘调进度:一次进退 10 秒,只在播放器接受跳转时。
    private func stepProgress(_ up: Bool) {
        let p = state.progress
        guard PlaybackCoordinator.shared.acceptsSeek, p.durationMs > 0 else { return }
        let now = Int(p.positionMs(at: CACurrentMediaTime()))
        PlaybackCoordinator.shared.seek(toMs: min(p.durationMs, max(0, now + (up ? 10_000 : -10_000))))
    }

    private static func stepVolume(_ up: Bool) {
        guard let v = PlaybackCoordinator.shared.soundVolume else { return }
        PlaybackCoordinator.shared.setVolume(min(100, max(0, v + (up ? 5 : -5))))
    }
}

extension StagePlayerPaneView: NSViewToolTipOwner {
    nonisolated func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
                          userData data: UnsafeMutableRawPointer?) -> String {
        MainActor.assumeIsolated {
            guard let c = toolTipControls[tag] else { return "" }
            return tooltip(for: c) ?? ""
        }
    }
}

/// 左栏里一颗控件的读屏元素:按钮按下、滑杆增减各走各的闭包。
private final class StagePaneAccessibilityElement: NSAccessibilityElement {
    var press: (@MainActor () -> Void)?
    var step: (@MainActor (Bool) -> Void)?

    override func accessibilityPerformPress() -> Bool {
        guard let press else { return false }
        MainActor.assumeIsolated { press() }
        return true
    }

    override func accessibilityPerformIncrement() -> Bool {
        guard let step else { return false }
        MainActor.assumeIsolated { step(true) }
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        guard let step else { return false }
        MainActor.assumeIsolated { step(false) }
        return true
    }
}

// MARK: - 播放状态 → 左栏

/// 左栏的窄订阅代理:只看左栏实际画的那几项播放状态(歌名、封面、播放中、进度锚点、播放模式、喜欢、音量……),哪一项变了都
/// 推到下一拍再收拢一次(@Published 在写入之前就发通知,当拍读到的还是旧值),收拢出来跟上一份一样就不往下发。
/// 当前行、下一句这类每句都发的高频源不看。
@MainActor
final class StagePlayerFeed {
    private(set) var state = StagePlayerPaneState()
    var onChange: ((StagePlayerPaneState) -> Void)?
    private var subscriptions: [AnyCancellable] = []
    private var scheduled = false
    private var artworkSource: NSImage?
    private var artworkImage: CGImage?
    private var progressKey: ProgressKey?
    private var progress = StagePlayerPaneState.Progress()
    /// 歌名刚变空的时刻:空着满 `emptyGrace` 才算「什么都没在放」、左栏收起(换歌、播放器切换的那一瞬也可能空一下,
    /// 不为它把整个排法翻过去再翻回来)。宽限期里左栏照旧画上一份。
    private var emptySince: Date?
    private var emptyCheck: DispatchWorkItem?
    static let emptyGrace: TimeInterval = 1.5

    /// 进度锚点里决定外推结果的那几项(锚点本身不能比较)。
    private struct ProgressKey: Equatable {
        var duration: Int
        var progress: Int
        var rate: Double
        var ts: Int?
        var age: Int?
        var fetchedAt: Date?
        var frozen: Bool
        var paused: Int?
        var running: Bool
    }

    init() {
        let p = PlaybackCoordinator.shared
        let changes: [AnyPublisher<Void, Never>] = [
            p.$title.map { _ in () }.eraseToAnyPublisher(),
            p.$displayTitle.map { _ in () }.eraseToAnyPublisher(),
            p.$artist.map { _ in () }.eraseToAnyPublisher(),
            p.$displayArtist.map { _ in () }.eraseToAnyPublisher(),
            p.$displayAlbum.map { _ in () }.eraseToAnyPublisher(),
            p.$isCurrentTrackAdBreak.map { _ in () }.eraseToAnyPublisher(),
            p.$isRadioTalkBreak.map { _ in () }.eraseToAnyPublisher(),
            p.$radioStationName.map { _ in () }.eraseToAnyPublisher(),
            p.$radioStationImage.map { _ in () }.eraseToAnyPublisher(),
            p.$highResArtworkImage.map { _ in () }.eraseToAnyPublisher(),
            p.$artworkImage.map { _ in () }.eraseToAnyPublisher(),
            p.$isPlayingSmoothed.map { _ in () }.eraseToAnyPublisher(),
            p.$isPlayingNow.map { _ in () }.eraseToAnyPublisher(),
            p.$anchor.map { _ in () }.eraseToAnyPublisher(),
            p.$pausedPositionMs.map { _ in () }.eraseToAnyPublisher(),
            p.$currentDurationMs.map { _ in () }.eraseToAnyPublisher(),
            p.$playbackControlsWithheldReason.map { _ in () }.eraseToAnyPublisher(),
            p.$playbackMode.map { _ in () }.eraseToAnyPublisher(),
            p.$playbackModeOptions.map { _ in () }.eraseToAnyPublisher(),
            p.$isFavorited.map { _ in () }.eraseToAnyPublisher(),
            p.$soundVolume.map { _ in () }.eraseToAnyPublisher(),
            p.$volumeHint.map { _ in () }.eraseToAnyPublisher(),
            p.$volumeHintLevel.map { _ in () }.eraseToAnyPublisher(),
            p.$windowBackgroundLayers.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes)
            .sink { [weak self] in MainActor.assumeIsolated { self?.schedule() } }
            .store(in: &subscriptions)
        state = makeState()
    }

    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scheduled = false
                self.refresh()
            }
        }
    }

    /// 现在就收拢一次(窗口刚上屏、从被盖住回来)。
    func refresh() {
        let next = makeState()
        if !next.hasTrack, state.hasTrack {
            let since = emptySince ?? Date()
            emptySince = since
            let left = Self.emptyGrace - Date().timeIntervalSince(since)
            if left > 0 {
                // 宽限期里不往下发;到点再看一次。
                emptyCheck?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { self?.refresh() }
                }
                emptyCheck = work
                DispatchQueue.main.asyncAfter(deadline: .now() + left + 0.02, execute: work)
                return
            }
        }
        if next.hasTrack {
            emptySince = nil
            emptyCheck?.cancel()
            emptyCheck = nil
        }
        guard next != state else { return }
        state = next
        onChange?(next)
    }

    private func makeState() -> StagePlayerPaneState {
        let p = PlaybackCoordinator.shared
        var s = StagePlayerPaneState()
        s.hasTrack = !p.title.isEmpty
        s.adBreak = p.isCurrentTrackAdBreak
        // 电台口白:台名台标顶替曲目卡(抓不到台卡就照旧显示上一首,同旧窗口)。
        let station: (name: String, image: NSImage?)? = {
            guard p.isRadioTalkBreak, let name = p.radioStationName, !name.isEmpty else { return nil }
            return (name, p.radioStationImage)
        }()
        if s.adBreak {
            s.title = L10n.t("广告中")
        } else if let station {
            s.title = station.name
        } else {
            s.title = p.displayTitle.isEmpty ? p.title : p.displayTitle
        }
        // 广告期间第二行留空:广告有时带全歌手 / 专辑字段,不清掉会冒出广告主的名字。
        s.subtitle = s.adBreak ? "" : [p.displayArtist, p.displayAlbum].filter { !$0.isEmpty }.joined(separator: " — ")
        // 封面:高清替代优先(这张卡最大 460pt,系统给的可能只有 100×100);口白时用台标;广告时不用(画喇叭)。
        let image = s.adBreak ? nil : (station?.image ?? p.highResArtworkImage ?? p.artworkImage)
        if image !== artworkSource {
            artworkSource = image
            artworkImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        s.artwork = artworkImage
        s.isPlaying = p.isPlayingSmoothed
        s.favorited = s.adBreak ? nil : p.isFavorited
        let mode = p.playbackMode, options = p.playbackModeOptions
        s.shuffleShown = mode != nil && options.contains(.shuffle)
        s.shuffleActive = mode == .shuffle
        s.repeatShown = mode != nil && options.canRepeat
        s.repeatActive = mode == .repeatAll || mode == .repeatOne
        s.repeatOne = mode == .repeatOne
        s.withheldReason = p.playbackControlsWithheldReason
        s.volume = p.soundVolume
        s.volumeHint = p.soundVolume == nil ? p.volumeHint : nil
        s.volumeHintLevel = p.volumeHintLevel
        s.progress = makeProgress(p)
        s.trackKey = "\(p.artist)\u{1F}\(p.title)\u{1F}\(s.progress.durationMs)"
        s.backgroundTint = p.windowBackgroundLayers.map {
            StagePlayerPaneState.Tint(hue: $0.tintHue, saturation: $0.tintSaturation, brightness: $0.tintBrightness)
        }
        return s
    }

    /// 进度:锚点外推(同旧窗口进度条)、暂停时冻结的位置;锚点那几项没变就沿用上一份(采样时刻不重取,值才比得出相等)。
    private func makeProgress(_ p: PlaybackCoordinator) -> StagePlayerPaneState.Progress {
        let anchor = p.anchor
        let running = p.lyricsClockRunning && anchor != nil
        let key = ProgressKey(duration: anchor?.durationMs ?? p.currentDurationMs ?? 0, progress: anchor?.progressMs ?? 0,
                              rate: anchor?.rate ?? 0, ts: anchor?.progressTs, age: anchor?.baseAgeMs, fetchedAt: anchor?.fetchedAt,
                              frozen: anchor?.isFrozen ?? false, paused: anchor == nil ? p.pausedPositionMs : nil, running: running)
        if key == progressKey { return progress }
        progressKey = key
        var out = StagePlayerPaneState.Progress()
        out.sampledAt = CACurrentMediaTime()
        if let anchor {
            out.positionMs = Double(anchor.extrapolatedPositionMs(now: Date()))
            out.durationMs = anchor.durationMs
            out.rate = anchor.rate > 0 ? anchor.rate : 1
        } else {
            out.positionMs = Double(p.pausedPositionMs ?? 0)
            out.durationMs = p.currentDurationMs ?? 0
        }
        out.running = running
        progress = out
        return out
    }
}
