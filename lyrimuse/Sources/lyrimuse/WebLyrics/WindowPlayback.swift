import AppKit
import Combine
import LyrimuseCore
import SwiftUI

/// 网页歌词副屏(`WebLyricsScreenRenderer`)的**窄订阅代理**:只转发副屏实际读的那些播放状态和设置,值类型逐条
/// removeDuplicates —— 当前行 / 下一句这类每句都发的高频源不转,不读的设置改了也不打醒副屏。
///
/// 副屏画的是旧歌词窗口的完整布局(背景用 `BackdropNSView` + `AMBackdrop`,列表用 `LyricsLayerListView`,渲染器没换)。
/// 样式跟歌词窗口(歌词舞台)的设置走,重合的几项一一对上:字体、字号倍数、对齐、译文、读音;动态背景开着时背景跟随封面,
/// 关了是跟歌词窗口同一色的深色纯色底。旧窗口那几项外观设置(背景档位与颜色、渐变方向、文字颜色、控件大小)随旧窗口退役:
/// 文字颜色按背景明暗自动,控件按出厂大小。
@MainActor
final class WindowPlayback: ObservableObject {
    // ---- 来自 PlaybackCoordinator ----
    @Published private(set) var title = ""
    @Published private(set) var displayTitle = ""
    @Published private(set) var artist = ""
    /// 画在界面上的那份(署名不可信的播放器在纠正落地前是空串,判据见 `PlayerArtistFix.displayArtist`)。
    /// `artist` 留着给查缓存 / 拼链接那些拿它当 key 的地方。
    @Published private(set) var displayArtist = ""
    @Published private(set) var album = ""
    @Published private(set) var displayAlbum = ""
    @Published private(set) var isPlayingNow = false
    /// 图层版逐字 / 间奏三点按墙钟自己跑动画:暂停通知先到、锚点已冻住而 isPlayingNow 还没翻时也算停着。
    var lyricsClockRunning: Bool { isPlayingNow && !(anchor?.isFrozen ?? false) }
    /// 播放控制被拦下时的说明,没拦下是 nil(见 `PlaybackCoordinator.playbackControlsWithheldReason`)。
    @Published private(set) var controlsWithheldReason: String?
    @Published private(set) var isPlayingSmoothed = false
    @Published private(set) var currentLineIndex: Int?
    /// 滚动锚(AM 式「滚动先于染色」):滚动看它,染色仍看 currentLineIndex。
    @Published private(set) var scrollLineIndex: Int?
    /// 跟当前行重叠着还在唱的前几行(对唱 / 背景人声唱进下一句),按当前行的样式点亮。
    @Published private(set) var overlappingLineIndices: [Int] = []
    @Published private(set) var currentGapIndex: Int?
    @Published private(set) var allLines: [LyricsWindowLine] = []
    @Published private(set) var lyricsGapMarkers: [LyricsGapMarker] = []
    /// 同一批间奏点按 index 建好的字典,跟 lyricsGapMarkers 同一拍更新(那边发通知)。
    private(set) var lyricsGapMarkersByIndex: [Int: LyricsGapMarker] = [:]
    @Published private(set) var currentLineFillSettled = true
    @Published private(set) var artworkData: Data?
    @Published private(set) var artworkImage: NSImage?
    /// 电台口白:这一刻在放的不是歌,台里在说话。
    @Published private(set) var isRadioTalkBreak = false
    @Published private(set) var highResArtworkImage: NSImage?
    /// 动态封面的本地文件。nil = 这张专辑没有 / 还没下好 / 被总闸拦了。
    @Published private(set) var motionCoverFile: URL?
    @Published private(set) var windowBackgroundLayers: WindowBackgroundLayers?
    @Published private(set) var anchor: ProgressAnchor?
    @Published private(set) var pausedPositionMs: Int?
    @Published private(set) var currentDurationMs: Int?
    @Published private(set) var isFavorited: Bool?
    @Published private(set) var playbackMode: MusicPlaybackController.MusicPlaybackMode?
    @Published private(set) var playbackModeOptions: MusicPlaybackController.PlaybackModeOptions = []
    @Published private(set) var hasLyricsContent = false
    @Published private(set) var isCurrentTrackInstrumental = false
    @Published private(set) var currentTrackHasNoLyrics = false
    /// 没有时间戳的纯文本歌词兜底,见 LocalPlaybackSource 同名属性的注释。
    @Published private(set) var currentTrackPlainLyrics = ""
    /// 列表末尾「创作者：…」的名单,见 LocalPlaybackSource.currentTrackSongwriters。
    @Published private(set) var songwriters: [String] = []
    @Published private(set) var engineNetworkDown = false
    @Published private(set) var engineNotRunning = false
    @Published private(set) var isCurrentTrackAdBreak = false
    // ---- 来自 AppSettings:跟歌词窗口(歌词舞台)的设置走 ----
    @Published private(set) var showRomanization = true
    @Published private(set) var showTranslation = false
    /// 背景:歌词窗口开着动态背景时跟随封面,关了是纯色底(`plainBackgroundHex`,跟歌词窗口那层纯色同一色)。
    @Published private(set) var backgroundMode: LyricsWindowBackgroundMode = .artwork
    let backgroundColorHex = WindowPlayback.plainBackgroundHex
    let backgroundColorEndHex = WindowPlayback.plainBackgroundHex
    let gradientDirection: LyricsWindowGradientDirection = .vertical
    /// 歌词字体族(空串 = 跟随系统),跟歌词窗口同一份设置。
    @Published private(set) var lyricsFontFamily = ""
    /// 对齐方式,跟歌词窗口同一份设置(居中时副屏也居中)。
    @Published private(set) var fullAlignment: LyricsRestingAlignment = .automatic
    /// 字号倍数:歌词窗口的「字号」(70–150%),乘在副屏按栏宽算出的字号上。
    @Published private(set) var fontScale: CGFloat = 1
    /// 能点的控件放大的倍数:按出厂大小(旧窗口的「控件大小」随旧窗口退役)。
    let fullControlScale: CGFloat = 1
    /// 文字颜色按背景明暗自动(旧窗口的「文字颜色」随旧窗口退役);`textColor` 只有「自定义」档读,留着出厂值。
    let textColorMode: LyricsWindowTextColorMode = .auto
    let textColor = Color.white
    let backgroundColor = WindowPlayback.plainBackground
    let backgroundColorEnd = WindowPlayback.plainBackground
    private var subs: [AnyCancellable] = []

    /// 纯色底那一色:同歌词窗口关掉动态背景时那层(`LyricsWindowBackdropStyle.plainColor`,0.07 / 0.07 / 0.08)。
    static let plainBackgroundHex = "#121214FF"
    static let plainBackground = Color(red: 0.07, green: 0.07, blue: 0.08)

    init() {
        let p = PlaybackCoordinator.shared
        let s = AppSettings.shared
        subs = [
            p.$title.removeDuplicates().sink { [weak self] in self?.title = $0 },
            p.$displayTitle.removeDuplicates().sink { [weak self] in self?.displayTitle = $0 },
            p.$artist.removeDuplicates().sink { [weak self] in self?.artist = $0 },
            p.$displayArtist.removeDuplicates().sink { [weak self] in self?.displayArtist = $0 },
            p.$album.removeDuplicates().sink { [weak self] in self?.album = $0 },
            p.$displayAlbum.removeDuplicates().sink { [weak self] in self?.displayAlbum = $0 },
            p.$isPlayingNow.removeDuplicates().sink { [weak self] in self?.isPlayingNow = $0 },
            p.$playbackControlsWithheldReason.removeDuplicates().sink { [weak self] in self?.controlsWithheldReason = $0 },
            p.$isPlayingSmoothed.removeDuplicates().sink { [weak self] in self?.isPlayingSmoothed = $0 },
            p.$currentLineIndex.removeDuplicates().sink { [weak self] in self?.currentLineIndex = $0 },
            p.$scrollLineIndex.removeDuplicates().sink { [weak self] in self?.scrollLineIndex = $0 },
            p.$overlappingLineIndices.removeDuplicates().sink { [weak self] in self?.overlappingLineIndices = $0 },
            p.$currentGapIndex.removeDuplicates().sink { [weak self] in self?.currentGapIndex = $0 },
            p.$allLines.removeDuplicates().sink { [weak self] in self?.allLines = $0 },
            p.$lyricsGapMarkers.removeDuplicates().sink { [weak self] markers in
                // 先写字典再写 @Published:通知发出去时字典已经是新的。index 按理不重复,重复了留第一个,不崩。
                self?.lyricsGapMarkersByIndex = Dictionary(markers.map { ($0.index, $0) }, uniquingKeysWith: { a, _ in a })
                self?.lyricsGapMarkers = markers
            },
            p.$currentLineFillSettled.removeDuplicates().sink { [weak self] in self?.currentLineFillSettled = $0 },
            p.$artworkData.removeDuplicates().sink { [weak self] in self?.artworkData = $0 },
            p.$artworkImage.removeDuplicates(by: { $0 === $1 }).sink { [weak self] in self?.artworkImage = $0 },
            p.$isRadioTalkBreak.removeDuplicates().sink { [weak self] in self?.isRadioTalkBreak = $0 },
            p.$highResArtworkImage.removeDuplicates(by: { $0 === $1 }).sink { [weak self] in self?.highResArtworkImage = $0 },
            p.$motionCoverFile.removeDuplicates().sink { [weak self] in self?.motionCoverFile = $0 },
            p.$windowBackgroundLayers.removeDuplicates(by: { $0 === $1 }).sink { [weak self] in self?.windowBackgroundLayers = $0 },
            p.$anchor.sink { [weak self] in self?.anchor = $0 },
            p.$pausedPositionMs.removeDuplicates().sink { [weak self] in self?.pausedPositionMs = $0 },
            p.$currentDurationMs.removeDuplicates().sink { [weak self] in self?.currentDurationMs = $0 },
            p.$isFavorited.removeDuplicates().sink { [weak self] in self?.isFavorited = $0 },
            p.$playbackMode.removeDuplicates().sink { [weak self] in self?.playbackMode = $0 },
            p.$playbackModeOptions.removeDuplicates().sink { [weak self] in self?.playbackModeOptions = $0 },
            p.$hasLyricsContent.removeDuplicates().sink { [weak self] in self?.hasLyricsContent = $0 },
            p.$isCurrentTrackInstrumental.removeDuplicates().sink { [weak self] in self?.isCurrentTrackInstrumental = $0 },
            p.$currentTrackHasNoLyrics.removeDuplicates().sink { [weak self] in self?.currentTrackHasNoLyrics = $0 },
            p.$currentTrackPlainLyrics.removeDuplicates().sink { [weak self] in self?.currentTrackPlainLyrics = $0 },
            p.$currentTrackSongwriters.removeDuplicates().sink { [weak self] in self?.songwriters = $0 },
            p.$engineNetworkDown.removeDuplicates().sink { [weak self] in self?.engineNetworkDown = $0 },
            p.$engineNotRunning.removeDuplicates().sink { [weak self] in self?.engineNotRunning = $0 },
            p.$isCurrentTrackAdBreak.removeDuplicates().sink { [weak self] in self?.isCurrentTrackAdBreak = $0 },
            s.$showRomanization.removeDuplicates().sink { [weak self] in self?.showRomanization = $0 },
            s.$showTranslation.removeDuplicates().sink { [weak self] in self?.showTranslation = $0 },
            s.$lyricsWindowDynamicBackground.map { $0 ? LyricsWindowBackgroundMode.artwork : .solid }.removeDuplicates()
                .sink { [weak self] in self?.backgroundMode = $0 },
            s.$lyricsWindowFontFamily.removeDuplicates().sink { [weak self] in self?.lyricsFontFamily = $0 },
            s.$lyricsWindowLyricsAlignment.removeDuplicates().sink { [weak self] in self?.fullAlignment = $0 },
            s.$lyricsWindowFontScalePercent.map(Self.fontScale(percent:)).removeDuplicates()
                .sink { [weak self] in self?.fontScale = $0 },
        ]
    }

    /// 歌词窗口的「字号」百分比 → 副屏字号倍数,夹在设置页那根滑杆的范围里(同 `LyricsWindowStyle`)。
    static func fontScale(percent: Double) -> CGFloat {
        let range = LyricsWindowStyle.fontScaleRange
        let p = percent.isFinite ? min(max(percent, range.lowerBound), range.upperBound) : LyricsWindowStyle.defaultFontScale
        return CGFloat(p / 100)
    }
}
