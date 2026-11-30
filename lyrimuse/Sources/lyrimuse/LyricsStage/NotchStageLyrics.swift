import AppKit
import Combine
import LyrimuseCore
import SwiftUI

/// 灵动岛的歌词舞台(14-notch-stage.md):数据源、参数、唤醒都在这里;三块舞台(收起那一行、展开那一行、多行歌词)的视图
/// 在下面。
///
/// - 数据源整个 App 一份(`NotchStageSource`):主灵动岛、镜像副本、锁屏那一扇、设置页编辑台都读它,桥接和聚合 TTML 每首
///   只做一次。第一块舞台出现时才建。
/// - 参数:调参文件的 notch 节(`LyricsStageController.parameters.notch`)叠上设置(`NotchLyricsStyle`),每块舞台再按自己的
///   角色和文字颜色叠一次。设置、调参文件变了推给所有在屏上的舞台。
/// - 唤醒:舞台停着、停稳一秒后整个停表(`NotchStageNSView`);播放状态、位置、歌词偏移、歌词和状态句的输入变了时叫醒。
@MainActor
final class NotchStageLyrics {
    static let shared = NotchStageLyrics()

    private var started = false
    private var cancellables: Set<AnyCancellable> = []
    private let views = NSHashTable<NotchStageNSView>.weakObjects()
    private var liveSource: NotchStageSource?
    private var filteredSource: NotchStageListSource?

    private init() {}

    /// 一行式那两块读的数据源。
    var source: NotchStageSource {
        if let liveSource { return liveSource }
        let live = StageLiveSource(compensatesOutputLatency: LyricsStageController.shared.parameters.notch.compensatesOutputLatency)
        let s = AppSettings.shared
        let source = NotchStageSource(inner: FloatingLyricsSource(live: live), karaoke: s.notchLyricsKaraoke,
                                      duet: s.notchLyricsAlignment == .automatic)
        liveSource = source
        return source
    }

    /// 多行歌词那一块读的数据源:同一份,状态句换成空文档。
    var listSource: NotchStageListSource {
        if let filteredSource { return filteredSource }
        let filtered = NotchStageListSource(base: source)
        filteredSource = filtered
        return filtered
    }

    func register(_ view: NotchStageNSView) {
        start()
        views.add(view)
    }

    func unregister(_ view: NotchStageNSView) {
        views.remove(view)
    }

    /// 一块舞台的参数:调参文件的 notch 节 → 设置 → 这一块的角色和文字颜色(`ink`,#RRGGBB)。
    func parameters(role: StageNotchRole, ink: String, rainbow: Bool) -> StageSurfaceParameters {
        Self.style(from: AppSettings.shared).applied(to: LyricsStageController.shared.parameters.notch, role: role, ink: ink,
                                                     rainbow: rainbow && role != .list)
    }

    static func style(from s: AppSettings) -> NotchLyricsStyle {
        NotchLyricsStyle(fontFamily: s.notchFontFamilyName, fontWeight: s.notchFontWeight.rawValue, fontSize: s.notchFontSize,
                         alignment: stageAlignment(s.notchLyricsAlignment), secondary: s.notchSecondaryLine,
                         fallback: s.notchSecondaryFallback, expandedPreview: s.notchExpandedShowsNextLine,
                         listLines: s.notchExpandedLyricListLines)
    }

    /// 「对齐方式」落到舞台上:自动按居左排(数据源留着演唱者,对唱分左右),其余一一对应(数据源去掉演唱者)。
    static func stageAlignment(_ alignment: LyricsRestingAlignment) -> StageAlignment {
        switch alignment {
        case .automatic, .leading: return .start
        case .center: return .center
        case .trailing: return .end
        }
    }

    /// SwiftUI 颜色 → "#RRGGBB"(舞台的文字颜色只认这个;不透明度不用)。
    nonisolated static func hex(_ color: Color) -> String {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return "" }
        func byte(_ v: CGFloat) -> Int { min(255, max(0, Int((v * 255).rounded()))) }
        return String(format: "#%02X%02X%02X", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
    }

    /// 调参文件重读完(`LyricsStageController.reloadParameters`)。
    func fileParametersChanged() {
        refreshAll()
    }

    private func start() {
        guard !started else { return }
        started = true
        let s = AppSettings.shared
        let p = PlaybackCoordinator.shared
        // 设置:任何一项变了都在下一拍重算(下一拍读到的才是新值,@Published 在 willSet 时就发)。颜色不在这里:它跟着卡片的
        // 强调色走,由视图传进来(`NotchStageLyricsView.ink`)。
        let settings: [AnyPublisher<Void, Never>] = [
            s.$notchFontFamilyName.map { _ in () }.eraseToAnyPublisher(),
            s.$notchFontWeight.map { _ in () }.eraseToAnyPublisher(),
            s.$notchFontSize.map { _ in () }.eraseToAnyPublisher(),
            s.$notchLyricsAlignment.map { _ in () }.eraseToAnyPublisher(),
            s.$notchSecondaryLine.map { _ in () }.eraseToAnyPublisher(),
            s.$notchSecondaryFallback.map { _ in () }.eraseToAnyPublisher(),
            s.$notchExpandedShowsNextLine.map { _ in () }.eraseToAnyPublisher(),
            s.$notchExpandedLyricListLines.map { _ in () }.eraseToAnyPublisher(),
            s.$notchLyricsKaraoke.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(settings).dropFirst(settings.count)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.settingsChanged() }
            .store(in: &cancellables)
        // 叫醒停着的舞台:播放状态、位置、歌词偏移,以及数据源(`FloatingLyricsSource`)判状态句的那几样。
        let wakes: [AnyPublisher<Void, Never>] = [
            p.$isPlayingNow.map { _ in () }.eraseToAnyPublisher(),
            p.$anchor.map { _ in () }.eraseToAnyPublisher(),
            p.$pausedPositionMs.map { _ in () }.eraseToAnyPublisher(),
            p.$currentLyricsOffsetMs.map { _ in () }.eraseToAnyPublisher(),
            p.$allLines.map { _ in () }.eraseToAnyPublisher(),
            p.$hasLyricsContent.map { _ in () }.eraseToAnyPublisher(),
            p.$isCurrentTrackInstrumental.map { _ in () }.eraseToAnyPublisher(),
            p.$currentTrackHasNoLyrics.map { _ in () }.eraseToAnyPublisher(),
            p.$engineNetworkDown.map { _ in () }.eraseToAnyPublisher(),
            p.$engineNotRunning.map { _ in () }.eraseToAnyPublisher(),
            p.$isRadioTalkBreak.map { _ in () }.eraseToAnyPublisher(),
            p.$isCurrentTrackAdBreak.map { _ in () }.eraseToAnyPublisher(),
            p.$currentTrackPlainLyrics.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(wakes)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.wakeAll() }
            .store(in: &cancellables)
    }

    private func settingsChanged() {
        let s = AppSettings.shared
        liveSource?.setOptions(karaoke: s.notchLyricsKaraoke, duet: s.notchLyricsAlignment == .automatic)
        refreshAll()
    }

    private func refreshAll() {
        for view in views.allObjects { view.refreshParameters() }
    }

    private func wakeAll() {
        for view in views.allObjects { view.wake() }
    }

    /// `debug/state` 里灵动岛那一节的 `stage`。
    var debugState: [String: Any] {
        var out: [String: Any] = ["views": views.allObjects.map(\.debugState)]
        if let liveSource {
            out["documentLines"] = liveSource.document.lines.count
            out["timed"] = liveSource.hasTimedLyrics
        }
        return out
    }
}

/// 灵动岛的数据源:悬浮歌词那一个(`FloatingLyricsSource`:有歌词就是整首,没有时一句状态),再做两件只属于灵动岛的事
/// (`StageNotchDocument.prepared`):「卡拉OK效果」关着时每行压成整行;「对齐方式」不是「自动」时去掉演唱者、不分对唱。
@MainActor
final class NotchStageSource: StageSource {
    let inner: FloatingLyricsSource
    private var innerVersion = -1
    private var karaoke: Bool
    private var duet: Bool
    private var prepared: StageDocument = .empty
    private var version = 0

    init(inner: FloatingLyricsSource, karaoke: Bool, duet: Bool) {
        self.inner = inner
        self.karaoke = karaoke
        self.duet = duet
    }

    var document: StageDocument {
        sync()
        return prepared
    }

    var documentVersion: Int {
        sync()
        return version
    }

    var artwork: CGImage? { nil }
    var artworkVersion: Int { 0 }

    func sample(now: CFTimeInterval) -> StageSourceSample {
        let sample = inner.sample(now: now)
        sync()
        return sample
    }

    func setOptions(karaoke: Bool, duet: Bool) {
        guard karaoke != self.karaoke || duet != self.duet else { return }
        self.karaoke = karaoke
        self.duet = duet
        innerVersion = -1
    }

    /// 有带时间的歌词(不是状态句、不是空的)。
    var hasTimedLyrics: Bool {
        let doc = document
        return doc.timing != .none && !doc.lines.isEmpty
    }

    private func sync() {
        guard inner.documentVersion != innerVersion else { return }
        innerVersion = inner.documentVersion
        prepared = StageNotchDocument.prepared(inner.document, karaoke: karaoke, duet: duet)
        version += 1
    }
}

/// 多行歌词那一块的数据源:同一份,状态句换成空文档 —— 状态句由一行式那一块写(竖直居中在列表那一格),列表不把它当整页排。
@MainActor
final class NotchStageListSource: StageSource {
    let base: NotchStageSource
    private var baseVersion = -1
    private var filtered: StageDocument = .empty
    private var version = 0

    init(base: NotchStageSource) {
        self.base = base
    }

    var document: StageDocument {
        sync()
        return filtered
    }

    var documentVersion: Int {
        sync()
        return version
    }

    var artwork: CGImage? { nil }
    var artworkVersion: Int { 0 }

    func sample(now: CFTimeInterval) -> StageSourceSample {
        let sample = base.sample(now: now)
        sync()
        return sample
    }

    private func sync() {
        let v = base.documentVersion
        guard v != baseVersion else { return }
        baseVersion = v
        let doc = base.document
        filtered = doc.timing == .none ? .empty : doc
        version += 1
    }
}

/// 一块灵动岛舞台的 AppKit 宿主,里面一个 `StageHostView`(收起 / 展开那一行 `kind: .notch`,多行歌词 `kind: .window`)。
/// 不接鼠标(`hitTest` 返回 nil):悬停判定、点封面、穿透、拖进度条都照旧归 SwiftUI 和窗口。
///
/// 停表(`StageHostView.isSuspended`,画面停在最后一帧):所在那一层藏着、窗口看不见(`active` = `notchCardLayerActive`)、
/// 不在窗口里时;停着且场景停稳(宿主已降到 10fps)一秒后也停,由 `NotchStageLyrics` 在播放状态、歌词、设置变了时叫醒。
@MainActor
final class NotchStageNSView: NSView {
    let role: StageNotchRole
    let host: StageHostView
    private var ink = ""
    private var rainbow = false
    private var active = false
    private var idleSince: CFTimeInterval?
    private var idleStopped = false
    /// 多行歌词上下边的渐隐(列表本身贴边裁)。
    private let edgeMask = CAGradientLayer()
    /// 多行歌词上下边渐隐的高(点),只淡掉行距那道缝。
    static let listEdgeFade: CGFloat = 6

    init(role: StageNotchRole) {
        self.role = role
        let lyrics = NotchStageLyrics.shared
        host = StageHostView(kind: role == .list ? .window : .notch, params: lyrics.parameters(role: role, ink: "", rainbow: false))
        super.init(frame: .zero)
        wantsLayer = true
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        host.isSuspended = true
        addSubview(host)
        host.onFrame = { [weak self] sample in self?.frameDrawn(sample) }
        host.source = role == .list ? lyrics.listSource : lyrics.source
        if role == .list {
            // 读屏按一下某一句(宿主给多行歌词出的那张「歌词」列表)跟点一下同一条路。
            host.onLineClick = { [weak self] index in self?.seek(toLine: index) }
            edgeMask.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "locations": NSNull()]
            edgeMask.colors = [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 1),
                               CGColor(gray: 0, alpha: 0)]
            edgeMask.startPoint = CGPoint(x: 0.5, y: 0)
            edgeMask.endPoint = CGPoint(x: 0.5, y: 1)
            layer?.mask = edgeMask
            updateEdgeMask()
        }
        lyrics.register(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateEdgeMask()
    }

    /// 多行歌词上下边各淡 `listEdgeFade` 那么高(上下对称,坐标朝向不影响)。
    private func updateEdgeMask() {
        guard role == .list else { return }
        let f = min(0.5, Self.listEdgeFade / max(1, bounds.height))
        edgeMask.frame = bounds
        edgeMask.locations = [0, NSNumber(value: Double(f)), NSNumber(value: Double(1 - f)), 1]
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncSuspension()
    }

    /// SwiftUI 每次更新都会叫:文字颜色、彩虹变了重算参数;所在那一层看不看得见。
    func configure(ink: String, rainbow: Bool, active: Bool) {
        if ink != self.ink || rainbow != self.rainbow {
            self.ink = ink
            self.rainbow = rainbow
            refreshParameters()
        }
        if active != self.active {
            self.active = active
            idleSince = nil
            idleStopped = false
            syncSuspension()
        }
    }

    func refreshParameters() {
        host.setParameters(NotchStageLyrics.shared.parameters(role: role, ink: ink, rainbow: rainbow))
        wake()
    }

    /// 有变化:停着的话放开,接着画到再停稳。
    func wake() {
        idleSince = nil
        if idleStopped {
            idleStopped = false
            syncSuspension()
        }
        host.wake()
    }

    /// 视图拆掉(SwiftUI 那一格不要它了)。
    func tearDown() {
        NotchStageLyrics.shared.unregister(self)
        host.isSuspended = true
        host.source = nil
    }

    private func syncSuspension() {
        let suspended = !active || idleStopped || window == nil
        if host.isSuspended != suspended { host.isSuspended = suspended }
        host.notchScene?.setRainbowFlowing(!suspended && host.lastSample.playing)
    }

    private func frameDrawn(_ sample: StageSourceSample) {
        host.notchScene?.setRainbowFlowing(sample.playing)
        // 停着、场景停稳(宿主已经降到 10fps)一秒后整个停表。
        guard !sample.playing, host.isIdle else {
            idleSince = nil
            return
        }
        let now = CACurrentMediaTime()
        guard let since = idleSince else {
            idleSince = now
            return
        }
        if now - since >= 1, !idleStopped {
            idleStopped = true
            syncSuspension()
        }
    }

    // MARK: - 多行歌词:悬停、点一句跳过去

    /// 指针在这一点(本视图坐标,左上原点);nil = 离开。悬停那一行清晰、垫一层淡白底块(歌词窗口那一套)。
    func hover(at point: CGPoint?) {
        host.listScene?.setHover(point)
        wake()
    }

    /// 点在这一点:跳到那一句。
    func seek(at point: CGPoint) {
        guard let index = host.listScene?.lineIndex(at: point) else { return }
        seek(toLine: index)
    }

    /// 跳到第几句(减回歌词偏移,同歌词窗口点句跳转);播放器不能跳转时不动。
    private func seek(toLine index: Int) {
        guard PlaybackCoordinator.shared.acceptsSeek, let document = host.source?.document,
              document.lines.indices.contains(index) else { return }
        PlaybackCoordinator.shared.seek(toMs: max(0, document.lines[index].beginMs - PlaybackCoordinator.shared.currentLyricsOffsetMs))
    }

    var debugState: [String: Any] {
        ["role": role.rawValue, "active": active, "idleStopped": idleStopped, "inWindow": window != nil,
         "size": [Double(bounds.width), Double(bounds.height)], "host": host.debugState]
    }
}

/// SwiftUI 里拿到那块舞台的视图(悬停、点按要问它)。
@MainActor
final class NotchStageHandle {
    weak var view: NotchStageNSView?
}

/// 灵动岛里的一块歌词舞台。`ink`:文字颜色(跟卡片的强调色 / 自定义色);`rainbow`:流动彩虹(只有一行式画)。所在那一层藏着、
/// 窗口看不见时停表(`notchCardLayerActive`,同卡片里别的会动的东西)。
///
/// 多行歌词那一块的悬停、点按由这一层接住,再问场景是哪一行(同旧多行歌词:卡片同一个宿主视图里有 SwiftUI 的悬停判定,
/// AppKit 那一层收不到),只在播放器能跳转时接;滚轮照旧归触控板手势。
struct NotchStageLyricsView: View {
    let role: StageNotchRole
    let ink: Color
    var rainbow = false
    @Environment(\.notchCardLayerActive) private var active
    @State private var handle = NotchStageHandle()

    var body: some View {
        NotchStageRepresentable(role: role, ink: NotchStageLyrics.hex(ink), rainbow: rainbow, active: active, handle: handle)
            .overlay {
                if role == .list, PlaybackCoordinator.shared.acceptsSeek {
                    Color.clear
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let point): handle.view?.hover(at: point)
                            case .ended: handle.view?.hover(at: nil)
                            }
                        }
                        .gesture(SpatialTapGesture().onEnded { value in handle.view?.seek(at: value.location) })
                        // 这一层撤掉时(换到不能跳转的播放器)收不到「指针离开」,自己把点亮的那句放掉。
                        .onDisappear { handle.view?.hover(at: nil) }
                        .accessibilityHidden(true)
                }
            }
    }
}

private struct NotchStageRepresentable: NSViewRepresentable {
    let role: StageNotchRole
    let ink: String
    let rainbow: Bool
    let active: Bool
    let handle: NotchStageHandle

    func makeNSView(context: Context) -> NotchStageNSView {
        let view = NotchStageNSView(role: role)
        handle.view = view
        view.configure(ink: ink, rainbow: rainbow, active: active)
        return view
    }

    func updateNSView(_ view: NotchStageNSView, context: Context) {
        handle.view = view
        view.configure(ink: ink, rainbow: rainbow, active: active)
    }

    static func dismantleNSView(_ view: NotchStageNSView, coordinator: ()) {
        view.tearDown()
    }
}
