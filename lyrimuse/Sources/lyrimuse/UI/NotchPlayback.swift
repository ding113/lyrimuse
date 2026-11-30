import AppKit
import SwiftUI
import Combine
import LyrimuseCore
import os

/// 灵动岛的**窄订阅代理**(性能审计落地,与悬浮歌词的 OverlayPlayback 同款
/// 模式,那边的注释讲了完整机制,这里不重复):PlaybackCoordinator 36 个 @Published 灵动岛
/// 实读约 17 个、AppSettings 47 个只读 2 个,整对象订阅会让歌词窗口拖音量、设置页无关
/// 滑杆这类写入以鼠标事件频率打醒整卡 body(含封面背景/跑马灯/音浪),开多屏镜像再按
/// 屏数翻倍。只转发实读字段,值类型一律 removeDuplicates。
///
/// sink 只用参数值,不回读源属性(@Published willSet 时机,回读是旧值)。
///
/// anchor 例外地**入订阅**(跟悬浮窗不同):灵动岛的 progressSection 要在 body 里判断
/// 「有没有锚点」决定进度条走播放态还是暂停态分支,而 LocalPlaybackSource 只在首锚/换歌/
/// seek/倍速变化时才重建锚点(稳定播放期间不赋值),它本身就是低频源,订阅无害。
/// 歌词本身不经这里:歌词舞台(`NotchStageLyrics`)有自己的数据源和时钟。
@MainActor
final class NotchPlayback: ObservableObject {
    // ---- 来自 PlaybackCoordinator ----
    @Published private(set) var title = ""
    @Published private(set) var displayTitle = ""
    @Published private(set) var artist = ""
    /// 画在歌手模块上的那份(署名不可信的播放器在纠正落地前是空串,判据见
    /// `PlayerArtistFix.displayArtist`)。`artist` 留着给广告判定那类拿它当判据的地方。
    @Published private(set) var displayArtist = ""
    /// 只有「专辑」这个耳朵模块读它。窄订阅的纪律没变:多订一个字段是因为
    /// 真的有人读,不是"顺手都订上"。
    @Published private(set) var album = ""
    @Published private(set) var displayAlbum = ""
    /// 专辑行可不可点(`trackInfoAlbumLine`):键里没专辑、但有 YouTube Music 登记的那张时也算有专辑。
    @Published private(set) var youtubeMusicAlbum = ""
    @Published private(set) var isPlayingNow = false
    /// 播放控制被拦下时的说明,没拦下是 nil(见 `PlaybackCoordinator.playbackControlsWithheldReason`)。
    @Published private(set) var controlsWithheldReason: String?
    /// 此刻在唱的那一句(灵动岛那一面,`LocalPlaybackSource.notchLyrics`):音浪的重排、快捷操作「复制当前歌词」、读屏标签读它。
    /// 歌词本身画在歌词舞台里(`NotchStageLyricsView`),不经这里。
    @Published private(set) var currentLine: SyncedLyricLine?
    /// 设置里选的副行(快捷操作「切换副行」报它)。初值必须是 `AppSettings.defaultNotchSecondaryLine`:这个 `@Published` 的初值
    /// 和 `AppSettings.init()` 的 fallback 是同一件事,写两份就会在"订阅还没首次投递"的那一帧闪一下另一档。
    @Published private(set) var secondaryLine: LyricSecondaryLine = AppSettings.defaultNotchSecondaryLine
    /// 这首有带时间的歌词(不在广告、电台口白里):开着「多行歌词」时列表只排这种,否则那一格由展开那一行写状态句。
    @Published private(set) var hasTimedLyrics = false
    @Published private(set) var isCurrentTrackAdBreak = false
    /// 电台口白:这一刻在放的不是歌,台里在说话。语义与 `isCurrentTrackAdBreak` 平行。
    @Published private(set) var isRadioTalkBreak = false
    @Published private(set) var radioStationName: String?
    @Published private(set) var radioStationImage: NSImage?
    /// 这条广告是插播里的第几条 / 一共几条(「广告中,还剩几个广告」
    /// 显示出来)。只有 YT Music 网页广告给得出;拿不到是 nil,那一段整个不画 —— 同
    /// 「时长未知不画倒计时」那条纪律,不编数字。语义见 `LocalPlaybackSource.currentAdSlot`。
    @Published private(set) var currentAdSlot: YouTubeMusicAdProbe.AdSlot? = nil
    /// 「广告中」那一行的倒计时从哪来,见 `LocalPlaybackSource.adCountdown`。
    @Published private(set) var adCountdown: AdCountdown = .track
    @Published private(set) var artworkImage: NSImage?
    @Published private(set) var highResArtworkImage: NSImage?
    // **这里刻意没有 `motionCoverFile`**(撤掉)。灵动岛这一面的封面只画静态图 ——
    // 动态封面只留在歌词窗口那张 460pt 的大卡上。理由见 artworkThumbnail 上方那段。
    // `PlaybackCoordinator.motionCoverFile` 本身还在(歌词窗口在用),别顺手把它一起删了。
    @Published private(set) var blurredArtworkImage: NSImage?
    /// coverArt 背景那层黑色压暗,按模糊图亮区算(`NotchBackdropTone.overlayOpacity`)。
    @Published private(set) var backdropOverlayOpacity: Double = LocalPlaybackSource.notchCoverArtOverlayOpacity
    @Published private(set) var anchor: ProgressAnchor?
    @Published private(set) var pausedPositionMs: Int?
    @Published private(set) var currentDurationMs: Int?
    /// 灵动岛几乎所有前景元素的颜色:音浪、歌名、歌手、歌词(含逐字染色的调色板)、三个播放键、进度条、瞬态横幅,全卡 16 处
    /// `accentOrWhite` 都是它。取到封面主色就用,否则白(见
    /// PlaybackCoordinator.notchAccentColor 注释)。两个输入在这里预组合成单个去重值,任何一个变了才发一次。
    ///
    /// "要不要跟封面走"由 `notchCardStyle == .coverArt` 决定,是灵动岛自己的设置,不借别的展示面的开关
    /// (那样只开灵动岛的用户够不到)。灵动岛「风格」里的「跟随封面」就是这件事:选它 = 整张卡跟着封面走(背景是模糊
    /// 封面、前景是封面主色),选另外三种风格 = 前景恒为白。取不到封面主色时 `notchAccentColor` 为 nil,自动落回白色,跟
    /// `.coverArt` 背景在没有封面时退回纯黑是同一种兜底。
    @Published private(set) var accent: Color = .white
    /// 展开时的那一份:按展开风格(`notchExpandedCardStyle ?? notchCardStyle`)判,其余同 `accent`。
    @Published private(set) var expandedAccent: Color = .white
    // ---- 来自 AppSettings ----
    // 灵动岛只读这一项:它既决定卡片背景(见 NotchCardStyle.backdrop / backgroundLayer),
    // 也决定前景取不取封面主色(折进上面的 accent)。
    @Published private(set) var notchCardStyle: NotchCardStyle = .coverArt
    /// hover 展开时的风格;nil = 同 `notchCardStyle`。
    @Published private(set) var notchExpandedCardStyle: NotchCardStyle?
    /// 稳态/展开那一行两只耳朵各显示什么(见 NotchEarModule)。
    @Published private(set) var leftEar: NotchEarModule = .title
    @Published private(set) var rightEar: NotchEarModule = .artist
    /// 换歌翻牌那条歌名前那枚音符的颜色:封面(高清替代优先)里最鲜艳的那种(`ArtworkVividColor`);没有封面、或封面里
    /// 没有够鲜艳的颜色时为 nil(画白)。换图时在后台算,只认最后一次换图的结果。
    @Published private(set) var vividAccent: Color?
    /// 进度线用的那份(`ArtworkVividColor.Tone.deep`):封面大片的那种色相、深色版;nil 的条件同 `vividAccent`。
    @Published private(set) var vividDeepAccent: Color?
    private var vividGeneration = 0
    /// 歌词行末尾那枚封面缩略图要不要显示、贴哪一边。走这里现读而不是
    /// `NotchChromeSource` 协议——它只影响 `lyricRowContent` 内部的 HStack 排列,不影响
    /// 卡片高度/宽度,理由同 `notchCardStyle`/`leftEar`/`rightEar`(那几个也只影响渲染)。
    @Published private(set) var lyricRowShowsArtwork: Bool = true
    @Published private(set) var lyricRowArtworkPosition: NotchLyricRowArtworkPosition = .right
    /// 歌词的颜色:强调色、自定义色或流动彩虹(`AppSettings.notchLyricsColor`),同上走这里现读,交给歌词舞台(`lyricInk`)。
    @Published private(set) var lyricsColor: NotchLyricsColor = AppSettings.defaultNotchLyricsColor
    /// 「自定义」那一档的颜色(`AppSettings.notchLyricsColorHex` 经 `NotchLyricsColor.customRGB(hex:)`),同上走这里现读。
    @Published private(set) var lyricsCustomColor: Color = .white
    /// 音浪「跟随音乐跳动」(`AppSettings.notchEqualizerFollowsAudio`),同上走这里现读。
    @Published private(set) var equalizerFollowsAudio: Bool = AppSettings.defaultNotchEqualizerFollowsAudio
    /// 广告那一格的字体(设置页「字体」组的字体族、粗细、字号):「广告中」用主行那一份,第几条、倒计时同字号细一档。
    /// 歌词本身由歌词舞台按同一组设置排(`NotchStageLyrics.style`)。初值直接读 `AppSettings.shared` 已算好的派生值。
    @Published private(set) var mainFont: Font = AppSettings.shared.notchMainFont
    @Published private(set) var mainDetailFont: Font = AppSettings.shared.notchMainDetailFont

    /// 「跳过广告」有没有对象:广告中,**且**这条广告是 YT Music 网页广告(探针强信号判定,
    /// 见 `YouTubeMusicAdSkipper.isYouTubeMusicAd`)。计算属性、不另发布:`isCurrentTrackAdBreak` 翻成 true
    /// 的那一拍正是探针把 `.ad` 写进缓存的那一拍(`LocalPlaybackSource.apply()` 读的是同一份缓存),视图
    /// 因 `isCurrentTrackAdBreak` 重估时读到的就是它;广告期间那份缓存每 5 秒被刷一次。Spotify 广告
    /// (原生 / 网页)的 YT 判定恒 nil,键不出现。
    var canSkipAd: Bool {
        isCurrentTrackAdBreak
            && (YouTubeMusicAdSkipper.isYouTubeMusicAd(artist: artist, title: title)
                || PearDesktopAdSkip.isPear(LocalPlaybackSource.shared.lastResolvedBundleID))
            && adSkipAvailable
    }

    /// 页面上那颗「跳过」键此刻放出来没有。镜像 `YouTubeMusicAdSkipCenter.adSkipAvailable` —— 门槛轮询在那边,
    /// App 里只有一份,每块屏的灵动岛读同一个结果。必须是 `@Published`:倒计时过完、键刚放出来的那一刻,
    /// 广告态这一格没有任何别的东西在变,计算属性不会被重估,键就一直不出现。
    @Published private(set) var adSkipAvailable = false
    /// 一次跳过正在跑,镜像 `YouTubeMusicAdSkipCenter.skipInFlight`(手动与自动跳过共用那一把)。
    @Published private(set) var skipAdInFlight = false

    /// 这扇灵动岛在广告态时向 `YouTubeMusicAdSkipCenter` 登记要门槛结果,离开广告态撤销。
    ///
    /// **由 `NotchLyricsView` 按 `controller.isAdBreakNow` 驱动、只有真窗口登记(`drivesAdSkipGate`),不挂在
    /// `$isCurrentTrackAdBreak` 订阅上**。`NotchPlayback` 在编辑台预览里照样订阅真的 `PlaybackCoordinator`,挂在订阅上
    /// 的话,设置页只要开着,那块编辑台预览就会替轮询登记需求、跟着真广告对用户的浏览器发 AppleScript。
    func syncAdSkipGate(adBreak: Bool) {
        YouTubeMusicAdSkipCenter.shared.setNotchDemand(adSkipDemandID, active: adBreak)
    }

    /// 向门槛轮询登记需求用的 id。不用 `ObjectIdentifier(self)`:deinit 里的注销是异步排队的,那之前新建的实例可能复用同一个地址,
    /// 注销会把新实例的需求一起撤掉。
    private let adSkipDemandID = UUID()

    /// 去按 YT Music 页面自己的「跳过广告」键。每种结果的横幅见 `YouTubeMusicAdSkipCenter.reportManualOutcome`;
    /// 同一时刻只跑一份由那边的 `skipInFlight` 管。
    /// 不套 `controlButton` 那层 Apple Music 自动化权限守卫:这是浏览器自动化,权限在 `BrowserAutomationPermission`
    /// 那一套里,没权限时 osascript 直接失败、走「没能跳过」那句。
    func skipAd() {
        YouTubeMusicAdSkipCenter.shared.skip(trigger: .manual)
    }

    /// 封面换了:后台缩图取色(要把整张图解一遍),回到主线程只认最后一次换图的结果。
    private func refreshVividAccent(_ image: NSImage?) {
        vividGeneration &+= 1
        let generation = vividGeneration
        guard let cgImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            if vividAccent != nil { vividAccent = nil }
            if vividDeepAccent != nil { vividDeepAccent = nil }
            return
        }
        Task.detached(priority: .utility) { [weak self] in
            let note = ArtworkVividColor.color(image: cgImage)
            let deep = ArtworkVividColor.color(image: cgImage, tone: .deep)
            await self?.applyVividAccent(note, deep: deep, generation: generation)
        }
    }

    private func applyVividAccent(_ rgb: (r: Double, g: Double, b: Double)?, deep: (r: Double, g: Double, b: Double)?,
                                  generation: Int) {
        guard generation == vividGeneration else { return }
        let next = rgb.map { Color(.sRGB, red: $0.r, green: $0.g, blue: $0.b) }
        if vividAccent != next { vividAccent = next }
        let nextDeep = deep.map { Color(.sRGB, red: $0.r, green: $0.g, blue: $0.b) }
        if vividDeepAccent != nextDeep { vividDeepAccent = nextDeep }
    }

    deinit {
        let id = adSkipDemandID
        Task { @MainActor in YouTubeMusicAdSkipCenter.shared.setNotchDemand(id, active: false) }
    }

    /// 展开区时间行中间要不要显示「歌词时间轴微调」。同上走这里现读——只影响
    /// `NotchScrubber` 内部时间行怎么排,不影响卡片高度,理由见
    /// `AppSettings.notchExpandedShowsLyricsOffset` 的注释。
    @Published private(set) var showsLyricsOffsetControls: Bool = false
    /// 这首歌的歌词时间轴校正值(毫秒)+ 每次点击的步长——菜单栏面板那颗微调控件读的是
    /// 同一对值(`PlaybackCoordinator.trackLyricsOffsetMs`/`AppSettings.lyricsOffsetStepMs`),
    /// 这里镜像一份是因为 `NotchScrubber` 是 `private struct`、靠参数传值(不直接订阅
    /// PlaybackCoordinator/AppSettings),得有人先把值取到手。
    @Published private(set) var trackLyricsOffsetMs: Int = 0
    @Published private(set) var lyricsOffsetStepMs: Int = 200
    /// 实际生效的歌词时间轴**总**偏移(单曲 + 全局基准 + MV / LRC 自带,`PlaybackCoordinator.currentLyricsOffsetMs`)。
    /// 只订单曲那一项的话,改全局基准或 MV 偏移时逐字填色和音浪都不重排,要等换行才对上。
    @Published private(set) var lyricsOffsetMs: Int = 0
    /// 展开区随机 / 循环两颗键读的播放模式。只在这个播放器此刻随机、循环都能切(`PlaybackCoordinator.playbackModeOptions`)
    /// 时非 nil,只能切一样的(比如不允许改循环的 Spotify)和别的播放器一律 nil,两颗键据此整个不画。
    @Published private(set) var fullPlaybackMode: MusicPlaybackController.MusicPlaybackMode?
    /// 循环键走不走「单曲循环」那一档(Spotify 没有,两态)。
    @Published private(set) var playbackModeAllowsRepeatOne = false
    /// 循环键走不走「列表循环」那一档(QQ 音乐没有,两态:关 ↔ 单曲循环)。
    @Published private(set) var playbackModeAllowsRepeatAll = false
    /// 头部快捷操作那颗「喜欢」读的状态(`PlaybackCoordinator.isFavorited`);nil = 这个播放器没有「喜欢」,那颗键不画。
    @Published private(set) var isFavorited: Bool?
    private var subs: [AnyCancellable] = []
    /// 窗口摆没摆出来(`SurfaceFeedGate`):收起时换句才变的那几项(`gated`)不发,摆出来之前补发。编辑台预览没有闸,一直发。
    private let live = CurrentValueSubject<Bool, Never>(true)

    init(gate: SurfaceFeedGate? = nil) {
        if let gate { subs.append(gate.$isLive.sink { [live] in live.send($0) }) }
        let p = PlaybackCoordinator.shared
        let s = AppSettings.shared
        subs += [
            p.$title.removeDuplicates().sink { [weak self] in self?.title = $0 },
            p.$displayTitle.removeDuplicates().sink { [weak self] in self?.displayTitle = $0 },
            p.$artist.removeDuplicates().sink { [weak self] in self?.artist = $0 },
            p.$displayArtist.removeDuplicates().sink { [weak self] in self?.displayArtist = $0 },
            p.$album.removeDuplicates().sink { [weak self] in self?.album = $0 },
            p.$displayAlbum.removeDuplicates().sink { [weak self] in self?.displayAlbum = $0 },
            p.$youtubeMusicAlbum.removeDuplicates().sink { [weak self] in self?.youtubeMusicAlbum = $0 },
            p.$isPlayingNow.removeDuplicates().sink { [weak self] in self?.isPlayingNow = $0 },
            p.$playbackControlsWithheldReason.removeDuplicates().sink { [weak self] in self?.controlsWithheldReason = $0 },
            // 当前句取灵动岛自己那一份(`LocalPlaybackSource.notchLyrics`)。歌词本身画在歌词舞台里,不经这里;这一句只给音浪
            // 重排、「复制当前歌词」、读屏标签。
            p.$notchLyrics.map(\.line).gated(by: live, assign: \.currentLine, on: self),
            s.$notchSecondaryLine.removeDuplicates().sink { [weak self] in self?.secondaryLine = $0 },
            // 列表只排带时间的歌词(同歌词舞台数据源的判据:整首有行、不在广告和电台口白里)。
            Publishers.CombineLatest3(p.$allLines.map { !$0.isEmpty }.removeDuplicates(), p.$isCurrentTrackAdBreak, p.$isRadioTalkBreak)
                .map { $0 && !$1 && !$2 }
                .removeDuplicates()
                .sink { [weak self] in self?.hasTimedLyrics = $0 },
            Publishers.CombineLatest(p.$playbackMode, p.$playbackModeOptions)
                .map { mode, options in options.contains(.shuffle) && options.canRepeat ? mode : nil }
                .removeDuplicates()
                .sink { [weak self] in self?.fullPlaybackMode = $0 },
            p.$playbackModeOptions.map { $0.contains(.repeatOne) }.removeDuplicates()
                .sink { [weak self] in self?.playbackModeAllowsRepeatOne = $0 },
            p.$playbackModeOptions.map { $0.contains(.repeatAll) }.removeDuplicates()
                .sink { [weak self] in self?.playbackModeAllowsRepeatAll = $0 },
            p.$isFavorited.removeDuplicates().sink { [weak self] in self?.isFavorited = $0 },
            p.$isCurrentTrackAdBreak.removeDuplicates().sink { [weak self] in self?.isCurrentTrackAdBreak = $0 },
            YouTubeMusicAdSkipCenter.shared.$adSkipAvailable.removeDuplicates().sink { [weak self] in self?.adSkipAvailable = $0 },
            YouTubeMusicAdSkipCenter.shared.$skipInFlight.removeDuplicates().sink { [weak self] in self?.skipAdInFlight = $0 },
            p.$isRadioTalkBreak.removeDuplicates().sink { [weak self] in self?.isRadioTalkBreak = $0 },
            p.$radioStationName.removeDuplicates().sink { [weak self] in self?.radioStationName = $0 },
            p.$radioStationImage.removeDuplicates(by: { $0 === $1 })
                .sink { [weak self] in self?.radioStationImage = $0 },
            p.$currentAdSlot.removeDuplicates().sink { [weak self] in self?.currentAdSlot = $0 },
            p.$adCountdown.removeDuplicates().sink { [weak self] in self?.adCountdown = $0 },
            p.$artworkImage.removeDuplicates(by: { $0 === $1 })
                .sink { [weak self] in self?.artworkImage = $0 },
            p.$highResArtworkImage.removeDuplicates(by: { $0 === $1 })
                .sink { [weak self] in self?.highResArtworkImage = $0 },
            p.$blurredArtworkImage.removeDuplicates(by: { $0 === $1 })
                .sink { [weak self] in self?.blurredArtworkImage = $0 },
            p.$notchBackdropTone.map { $0?.overlayOpacity ?? LocalPlaybackSource.notchCoverArtOverlayOpacity }
                .removeDuplicates()
                .sink { [weak self] in self?.backdropOverlayOpacity = $0 },
            // 锚点本身低频(见类型注释),不去重(ProgressAnchor 非 Equatable,每次重锚
            // 也确实都是新值)。
            p.$anchor.sink { [weak self] in self?.anchor = $0 },
            p.$pausedPositionMs.removeDuplicates().sink { [weak self] in self?.pausedPositionMs = $0 },
            p.$currentDurationMs.removeDuplicates().sink { [weak self] in self?.currentDurationMs = $0 },
            // 第二个输入是灵动岛自己的 `notchCardStyle`,理由见 accent 的注释。
            Publishers.CombineLatest(p.$notchAccentColor, s.$notchCardStyle)
                .map { accent, style in style == .coverArt ? (accent ?? .white) : .white }
                .removeDuplicates()
                .sink { [weak self] in self?.accent = $0 },
            Publishers.CombineLatest3(p.$notchAccentColor, s.$notchCardStyle, s.$notchExpandedCardStyle)
                .map { accent, style, expanded in (expanded ?? style) == .coverArt ? (accent ?? .white) : .white }
                .removeDuplicates()
                .sink { [weak self] in self?.expandedAccent = $0 },
            s.$notchCardStyle.removeDuplicates().sink { [weak self] in self?.notchCardStyle = $0 },
            s.$notchExpandedCardStyle.removeDuplicates().sink { [weak self] in self?.notchExpandedCardStyle = $0 },
            s.$notchLeftEar.removeDuplicates().sink { [weak self] in self?.leftEar = $0 },
            s.$notchRightEar.removeDuplicates().sink { [weak self] in self?.rightEar = $0 },
            Publishers.CombineLatest(p.$highResArtworkImage, p.$artworkImage)
                .map { highRes, system in highRes ?? system }
                .removeDuplicates(by: { $0 === $1 })
                .sink { [weak self] in self?.refreshVividAccent($0) },
            s.$notchLyricRowShowsArtwork.removeDuplicates().sink { [weak self] in self?.lyricRowShowsArtwork = $0 },
            s.$notchLyricRowArtworkPosition.removeDuplicates().sink { [weak self] in self?.lyricRowArtworkPosition = $0 },
            s.$notchLyricsColor.removeDuplicates().sink { [weak self] in self?.lyricsColor = $0 },
            s.$notchLyricsColorHex.removeDuplicates()
                .sink { [weak self] hex in
                    let c = NotchLyricsColor.customRGB(hex: hex)
                    self?.lyricsCustomColor = Color(.sRGB, red: c.r, green: c.g, blue: c.b)
                },
            s.$notchEqualizerFollowsAudio.removeDuplicates().sink { [weak self] in self?.equalizerFollowsAudio = $0 },
            // 广告那一格的两份字体:派生 Font 不是 Equatable,不去重 —— 上游只在三个输入之一真变时才重算,本来就低频。
            s.$notchMainFont.sink { [weak self] in self?.mainFont = $0 },
            s.$notchMainDetailFont.sink { [weak self] in self?.mainDetailFont = $0 },
            s.$notchExpandedShowsLyricsOffset.removeDuplicates().sink { [weak self] in self?.showsLyricsOffsetControls = $0 },
            p.$trackLyricsOffsetMs.removeDuplicates().sink { [weak self] in self?.trackLyricsOffsetMs = $0 },
            p.$currentLyricsOffsetMs.removeDuplicates().sink { [weak self] in self?.lyricsOffsetMs = $0 },
            s.$lyricsOffsetStepMs.removeDuplicates().sink { [weak self] in self?.lyricsOffsetStepMs = $0 },
        ]
    }
}
