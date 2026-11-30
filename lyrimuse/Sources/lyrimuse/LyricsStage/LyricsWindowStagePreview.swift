import AppKit
import Combine
import LyrimuseCore
import QuartzCore
import SwiftUI

/// 设置页歌词窗口预览放的示例:两位演唱者轮唱、一句带背景人声、一句带读音,每句带译文。文字是自我说明的句子(随界面语言,
/// 跟悬浮歌词预览同几条词条),不是哪首歌的歌词。
enum LyricsWindowPreviewScript {
    @MainActor
    static var lines: [LyricsWindowPreviewSample.Line] {
        let translation = L10n.t("这里是译文示例")
        return [
            .init(agent: "v1", text: L10n.t("第一位演唱者的一句歌词"), translation: translation),
            .init(agent: "v2", text: L10n.t("第二位演唱者接着唱"), translation: translation, background: L10n.t("背景人声")),
            .init(agent: "v1", text: L10n.t("这里是一句歌词示例"), translation: translation,
                  transliteration: L10n.t("这里是读音示例")),
            .init(agent: "v2", text: L10n.t("这里是下一句歌词示例"), translation: translation),
            .init(agent: "v1", text: L10n.t("第一位演唱者的一句歌词"), translation: translation),
            .init(agent: "v2", text: L10n.t("第二位演唱者接着唱"), translation: translation),
        ]
    }
}

/// 预览本体:跟真歌词窗口同一个场景(`StageListScene`)和同一个 Metal 背景(`StageBackdropView`),按一扇 1020×612 的窗口排,
/// 文字那一层整体缩小到预览框里 —— 字号、折行、留白跟真窗口成比例;背景按预览框的实际尺寸画(模糊半径跟着宽度折算)。
/// 示例歌词循环播放;设置窗口看不见时停表。不接鼠标(滚轮照样滚设置页)。封面跟着正在放的歌,没有时用一张程序画的。
@MainActor
final class LyricsWindowPreviewNSView: NSView {
    static let realSize = CGSize(width: 1020, height: 612)

    private let backdrop = StageBackdropView(frame: .zero)
    private let sceneHost = NSView()
    private let stage = CALayer()
    let scene: StageListScene
    /// 左栏「播放器」:跟真窗口同一棵图层树,放一份示例(歌名、歌手 · 专辑、进度停在 0:58、能调音量),按同一份几何排。
    private let pane = StagePlayerPaneLayer()
    private var paneOptions: LyricsWindowPaneOptions
    private var paneArtwork: CGImage?
    private let document: StageDocument
    private let loopMs: Double
    private var clock: StageClock
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private let start = CACurrentMediaTime()
    private var params: StageSurfaceParameters
    private var backdropStyle: LyricsWindowBackdropStyle
    private var artworkSubscription: AnyCancellable?
    /// 设置窗口此刻看不看得见(`previewHostVisible`)。看不见时停表、背景停转。
    var hostVisible = true {
        didSet { if hostVisible != oldValue { updateRunning() } }
    }

    init(params: StageSurfaceParameters, backdropStyle: LyricsWindowBackdropStyle, paneOptions: LyricsWindowPaneOptions) {
        self.params = params
        self.backdropStyle = backdropStyle
        self.paneOptions = paneOptions
        scene = StageListScene(params: params)
        clock = StageClock(parameters: params.clock)
        document = LyricsWindowPreviewSample.document(LyricsWindowPreviewScript.lines)
        loopMs = Double(document.durationMs ?? 20_000)
        super.init(frame: .zero)
        wantsLayer = true
        let plain = LyricsWindowBackdropStyle.plainColor
        layer?.backgroundColor = CGColor(srgbRed: plain[0], green: plain[1], blue: plain[2], alpha: 1)
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        addSubview(backdrop)
        let host = CALayer()
        host.actions = ["sublayers": NSNull(), "bounds": NSNull(), "position": NSNull()]
        sceneHost.layer = host
        sceneHost.wantsLayer = true
        addSubview(sceneHost)
        stage.actions = ["bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        stage.anchorPoint = .zero
        host.addSublayer(stage)
        stage.addSublayer(scene.root)
        pane.reduceMotion = true
        stage.addSublayer(pane)
        // 只有几句:素材当场建,改设置时不会先空一帧再长出来。
        scene.store.synchronous = true
        scene.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        scene.needsDisplay = { [weak self] in self?.lastTimestamp = nil }
        scene.setDocument(document)
        applyBackdropStyle()
        let c = PlaybackCoordinator.shared
        artworkSubscription = c.$highResArtworkImage.combineLatest(c.$artworkImage)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] high, low in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let image = (high ?? low)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    self.backdrop.setArtwork(image ?? Self.sampleArtwork)
                    self.paneArtwork = image ?? Self.sampleArtwork
                    self.needsLayout = true
                }
            }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setParameters(_ p: StageSurfaceParameters, backdrop style: LyricsWindowBackdropStyle, pane options: LyricsWindowPaneOptions) {
        if p != params {
            params = p
            scene.setParameters(p)
            needsLayout = true
        }
        if options != paneOptions {
            paneOptions = options
            needsLayout = true
        }
        if style != backdropStyle {
            backdropStyle = style
            applyBackdropStyle()
        }
    }

    private func applyBackdropStyle() {
        backdrop.isHidden = !backdropStyle.enabled
        var p = backdropStyle.applied(to: .macOS)
        // 模糊半径按宽度折算:预览比真窗口窄,按绝对点数糊会糊得比真窗口重。
        p.blurReferenceWidth = Double(Self.realSize.width)
        if backdrop.parameters != p { backdrop.parameters = p }
        // 随音乐律动:预览里没有真实音频,放一段合成节拍(100 BPM 的底鼓)让人不放歌也看得到;设置窗口看不见时跟着停。
        backdrop.pulseMode = backdropStyle.pulses
            ? .synthetic(bpm: StageBackdropSyntheticBeat.previewBPM, strength: StageBackdropSyntheticBeat.previewStrength) : .off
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
        updateRunning()
        needsLayout = true
    }

    private func updateRunning() {
        link?.isPaused = !hostVisible
        backdrop.isAnimating = hostVisible
        lastTimestamp = nil
    }

    override func layout() {
        super.layout()
        backdrop.frame = bounds
        sceneHost.frame = bounds
        let real = Self.realSize
        let s = max(0.2, bounds.width / real.width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.bounds = CGRect(origin: .zero, size: real)
        stage.position = CGPoint(x: 0, y: bounds.height - real.height * s)
        stage.transform = CATransform3DMakeScale(s, s, 1)
        let scale = (window?.backingScaleFactor ?? 2) * s
        let paneLayout = LyricsWindowPlayerLayout(size: real, options: paneOptions, showsVolume: true)
        // 左栏出没时歌词栏照样滑过去(同真窗口)。
        scene.setViewport(real, scale: scale, region: paneLayout.lyricsRegion, animated: true)
        pane.frame = CGRect(origin: .zero, size: real)
        pane.isHidden = !paneLayout.paneVisible
        pane.apply(Self.sampleState(artwork: paneArtwork ?? Self.sampleArtwork), layout: paneLayout, scale: scale)
        pane.syncProgress(now: CACurrentMediaTime())
        CATransaction.commit()
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        let dtMs = lastTimestamp.map { min(50, (now - $0) * 1000) } ?? 16
        lastTimestamp = now
        let t = ((now - start) * 1000).truncatingRemainder(dividingBy: loopMs)
        let tick = clock.advance(sampleMs: t, rate: 1, playing: true, dtMs: dtMs)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scene.update(timeMs: tick.timeMs, dtMs: tick.dtMs, jumped: tick.jumped, now: now)
        CATransaction.commit()
    }

    /// 左栏的示例:歌名、歌手 · 专辑写的是这两个字段的名字(随界面语言),进度停在 0:58 / 3:24,播放中,能调音量。
    static func sampleState(artwork: CGImage?) -> StagePlayerPaneState {
        var s = StagePlayerPaneState()
        s.hasTrack = true
        s.artwork = artwork
        s.title = L10n.t("歌名")
        s.subtitle = L10n.t("歌手") + " — " + L10n.t("专辑")
        s.isPlaying = true
        s.favorited = false
        s.shuffleShown = true
        s.repeatShown = true
        s.volume = 60
        s.progress = .init(positionMs: 58_000, sampledAt: 0, durationMs: 204_000, rate: 1, running: false)
        return s
    }

    /// 没在放歌(或封面还没到)时垫给动态背景的封面:几块暖色、冷色的大色斑。
    static let sampleArtwork: CGImage? = {
        let side = 256
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 0.16, green: 0.20, blue: 0.42, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let blobs: [(CGFloat, CGFloat, CGFloat, CGColor)] = [
            (0.25, 0.70, 0.45, CGColor(srgbRed: 0.92, green: 0.42, blue: 0.36, alpha: 1)),
            (0.75, 0.30, 0.50, CGColor(srgbRed: 0.22, green: 0.62, blue: 0.72, alpha: 1)),
            (0.70, 0.80, 0.30, CGColor(srgbRed: 0.96, green: 0.76, blue: 0.40, alpha: 1)),
            (0.20, 0.20, 0.35, CGColor(srgbRed: 0.48, green: 0.30, blue: 0.62, alpha: 1)),
        ]
        for (x, y, r, color) in blobs {
            let c = CGPoint(x: x * CGFloat(side), y: y * CGFloat(side))
            if let g = CGGradient(colorsSpace: space, colors: [color, color.copy(alpha: 0)!] as CFArray, locations: [0, 1]) {
                ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: r * CGFloat(side), options: [])
            }
        }
        return ctx.makeImage()
    }()
}

/// SwiftUI 那层:设置改了当场换参数(`StageLyricsWindowController.parameters`,跟真歌词窗口同一份),设置窗口看不见时停表。
struct LyricsWindowPreviewRepresentable: NSViewRepresentable {
    let params: StageSurfaceParameters
    let backdropStyle: LyricsWindowBackdropStyle
    let paneOptions: LyricsWindowPaneOptions

    func makeNSView(context: Context) -> LyricsWindowPreviewNSView {
        let view = LyricsWindowPreviewNSView(params: params, backdropStyle: backdropStyle, paneOptions: paneOptions)
        view.hostVisible = context.environment.previewHostVisible
        return view
    }

    func updateNSView(_ view: LyricsWindowPreviewNSView, context: Context) {
        view.setParameters(params, backdrop: backdropStyle, pane: paneOptions)
        view.hostVisible = context.environment.previewHostVisible
    }
}
