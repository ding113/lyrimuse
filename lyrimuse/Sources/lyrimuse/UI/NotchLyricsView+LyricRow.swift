import AppKit
import SwiftUI
import Combine
import LyrimuseCore
import os

// 灵动岛卡片主视图(`NotchLyricsView`,主体在 NotchLyricsView.swift)的封面缩略图与歌词行:歌词那一格是歌词舞台
// (`NotchStageLyricsView`,见 14-notch-stage.md),再加广告态那一格、音浪振幅。
extension NotchLyricsView {
    // 32pt 是"在 44pt 高的歌词行里上下各留 6pt"倒推出来的观感取值,夹在 [16, 32] 之间:
    // 上限避免歌词行万一变高就把封面撑得比歌词本身还抢眼(歌词才是这个产品的主体),
    // 下限保证行高万一变矮,方块也不会缩到看不出是一张封面。
    private static func artworkSide(rowHeight: CGFloat) -> CGFloat {
        max(16, min(32, rowHeight - 12))
    }

    // 歌词行尾端(卡片右下角)那枚专辑封面小图。
    //
    // 位置选在这里而不是顶行歌名左边:顶行左耳的可用宽度是 (窗口宽 - 刘海宽 - 20) / 2,默认 360pt 宽配 179pt 刘海只有 80.5pt,
    // 放进一枚小图连间距要占掉四分之一以上,歌名被挤得只剩 50 多 pt。歌词行是整条 360pt(去掉左右各 16pt padding 还有 328pt)、
    // 行高 44pt,同一枚封面在这里能做到 32pt 见方而只占掉歌词 12.8% 的宽度,视觉上也正好落在卡片右下角这个空着的位置上。
    //
    // 稳态下这里就是卡片的右下角;hover 展开时下面会再长出"下一句预览+进度条"那一块,封面保持钉在歌词行内不动(不跟着卡片底边
    // 往下跑),避免鼠标一进一出封面就上下跳。
    //
    // 没有封面数据时不画占位方块、直接连位置一起不占:播放中绝大多数曲目都拿得到封面(拿不到的是本来没有封面的播客/取图失败这类
    // 少数情况),为少数情况长期锁掉一块位置画一个空方块不值得。换歌时不会"封面消失再出现":换歌那一刻旧封面会一直留着直到新封面
    // 取回来(见 LocalPlaybackSource 的 scheduleArtworkStaleTimeout/artworkRetryDelays),只有"启动后第一首"和"这首歌真的没有封面"
    // 两种情况才会真的发生一次宽度增减。
    //
    // 描边 + 投影是给"卡片背景可能是浅色"兜底:磨砂玻璃风格会透出桌面颜色,浅色壁纸下一张浅色封面直接贴上去边界会糊成一片,
    // 一圈极淡的白描边能把方块轮廓钉住。
    /// side:不给就按歌词行那一档(32pt)。耳朵里那枚要小一号,理由见 earArtwork。
    ///
    /// 图不在运行期缩:`Image(nsImage:).resizable().scaledToFill()` 把 600px 的封面一步缩到 46px 走的是线性采样、没有面积平均,
    /// 半调网点封面(黄底黑点那种)缩出来是一片摩尔纹黑斑,而且随展开动画里的亚像素相位一帧一个样。按目标像素边长预先重采样一次
    /// (`ArtworkThumbnailCache` → `ArtworkThumbnail.squareBitmap`,`.high` 插值),`Image(decorative:scale:)` 逐像素贴,跟左耳
    /// App 图标(`NotchIdleAppIcon`,决策 #30)同一招。裁方(aspect-fill 居中裁)也在位图里做,所以这里不 `.scaledToFill()`;
    /// `.frame` 仍钉一次,`clipShape` 才按这枚的尺寸裁圆角。悬停 / 按下反馈的状态由 `HoverReveal` 持有而不是放在本视图上,理由见
    /// 那个壳的注释(这是函数,三处调用点共用)。
    func artworkThumbnail(_ image: NSImage, side: CGFloat? = nil) -> some View {
        let side = side ?? Self.artworkSide(rowHeight: controller.lyricRowHeight)
        return HoverReveal { hovering in
            artworkButton(image, side: side, hovering: hovering)
        }
    }

    /// 封面键的本体。拆成单独一个函数只为**不给下面这四十行整体缩进**:壳套在外面、本体原位不动,
    /// diff 就只有签名和 buttonStyle 两行(这个文件同时有别的会话在改,小 diff 是硬要求)。
    private func artworkButton(_ image: NSImage, side: CGFloat, hovering: Bool) -> some View {
        let scale = max(1, displayScale)
        // 点封面 → 打开歌词窗口。走 AppActions 统一入口,激活
        // 时序(先 NSApp.activate 再 openWindow)在注册处已处理,跟快捷键/菜单/面板同路。
        return Button {
            AppActions.shared.openLyricsWindow?()
        } label: {
            Group {
                if let bitmap = ArtworkThumbnailCache.bitmap(for: image, pixelSide: Int((side * scale).rounded())) {
                    Image(decorative: bitmap, scale: scale)
                } else {
                    // 理论上到不了:CGContext 建不出来才会 nil。退回运行期缩放,至少有图。
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
                .frame(width: side, height: side)
                // 这一格只画静态封面,别叠动态封面(MotionCoverView):这一格最大也就 NotchExpandedMetrics.trackInfoArtworkSide 这个量级
                // (耳朵那档只有 32pt),Apple 的 motion artwork 是给整张专辑封面设计的慢镜头,缩到这么小基本只剩一片蠕动的色块,
                // 看不出画的是什么。歌词窗口那张 460pt 的卡才是它该出现的地方(03 章第 6 节)。
                .clipShape(RoundedRectangle(cornerRadius: NotchMetrics.artworkCornerRadius, style: .continuous))
                // 那圈 0.18 白描边搬进了 `NotchArtworkButtonStyle` —— 它现在要随悬停 / 按下
                // 抬亮(0.18 → 0.38 → 0.5),留在标签里只能是定值。
                .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
        }
        .buttonStyle(NotchArtworkButtonStyle(cornerRadius: NotchMetrics.artworkCornerRadius,
                                             hovering: hovering))
        .help(L10n.t("打开歌词窗口"))
    }

    /// 歌词行,外面包一层瞬态横幅:有瞬态提示(改歌词偏移/调音量)时这一行让位给提示条,提示到期再换回歌词。只盖歌词行、
    /// 不动卡片高度和顶行控件:提示是"顺带说一句",不该让整块卡片跳一下。
    ///
    /// `role`:收起时那一行(`.row`,稳态宽)还是展开时那一行(`.expandedRow`,展开宽,下面可能再多一行下一句)。歌词那一格是
    /// 歌词舞台(悬浮歌词那条管线的单行版,`StageNotchScene`):逐字填色、换句动效、间奏点、状态句、长句先缩再跟唱横滚都在里面。
    func lyricRow(role: StageNotchRole) -> some View {
        // NotchTransientCenter 的订阅下沉在 NotchTransientHost 子视图里 —— 横幅出现/
        // 消失(音量连调时每档一次)只失效歌词行,不打醒整卡 body。
        NotchTransientHost(tint: accentOrWhite) {
            lyricRowContent(role: role)
        }
    }

    private func lyricRowContent(role: StageNotchRole) -> some View {
        // 封面、广告那一格钉在歌词行那一截(`lyricRowHeight`)里竖直居中:展开那一行下面多一行下一句时,它们不跟着往下挪。
        HStack(alignment: .top, spacing: NotchMetrics.artworkLyricSpacing) {
            // 封面贴左还是贴右可配(`notchLyricRowShowsArtwork` / `notchLyricRowArtworkPosition`,见 NotchPlayback 的注释)。
            if playback.lyricRowArtworkPosition == .left, lyricRowArtworkPresent {
                lyricRowArtwork.frame(height: controller.lyricRowHeight)
            }
            // 「对齐方式」只管装得下的句子,参照系是歌词这一格(不含封面):放不下的先整句缩小,缩到底再跟唱横滚,一律从行首起。
            // 广告插播:这一格整个换成「广告中 · 还剩 0:21   [跳过广告]」,倒计时和跳过键不是歌词,不走舞台。
            Group {
                if playback.isCurrentTrackAdBreak {
                    adStatusColumn
                        .frame(height: controller.lyricRowHeight)
                } else {
                    NotchStageLyricsView(role: role, ink: lyricInk, rainbow: lyricsRainbow)
                        .accessibilityElement()
                        .accessibilityLabel(Text(verbatim: playback.currentLine?.plainText ?? ""))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if playback.lyricRowArtworkPosition == .right, lyricRowArtworkPresent {
                lyricRowArtwork.frame(height: controller.lyricRowHeight)
            }
        }
        .padding(.horizontal, NotchMetrics.expandedContentInset)
        // 封面在场性的变化必须是瞬时的,不能落进任何补间:封面是这个 HStack 的条件兄弟,插进来时一帧就落在终态,而歌词那一格的
        // 宽度要跟着外层的弹簧慢慢收,这段时间里歌词那一格的右边会压在已经就位的封面底下(实测 90 帧里 25 帧遮挡;加上这一行
        // 0 帧)。外层够得着这个窗口的是 NotchWindowRoot 挂在整棵子树上的三条 .animation(cardAnimation, value:) 和
        // NotchTransientHost 自己那条 0.18s。value 必须是"封面这一刻实际占不占位"这个合成布尔(开关 && 有数据)。
        .animation(nil, value: !lyricRowArtworkPresent)
    }

    /// 广告插播时歌词那一格的内容:
    ///
    ///     广告中 · 还剩 0:21                                 [⏭ 跳过广告]
    ///
    /// * 左边是这一态唯一有信息量的东西:还要多久结束。倒计时按 1Hz 走(`adCountdown`),跟耳朵里的时间模块同一套调度
    ///   (`NotchTimeFormat.clockSchedule`,相位对齐到曲目位置的整秒,跟正下方进度条同源同相),暂停时冻结、时长未知时不编数字。
    ///   这一行不带图标:左耳那枚喇叭在广告期间恒显示,同一张卡上再画一枚是重复。字体跟歌词主行同一组设置(字体、粗细、字号)。
    /// * 右边那颗「跳过广告」只在 `playback.canSkipAd` 时出现:广告中且这是 YT Music 网页广告(`YouTubeMusicAdSkipper.isYouTubeMusicAd`,
    ///   探针强信号)且页面此刻真的放出了跳过键(`adSkipAvailable`,不可跳过的广告上不挂键)。Spotify 的广告没有可点的东西,不给键。
    ///   点了去点页面自己的跳过按钮(`NotchPlayback.skipAd`,不做拖到结尾那种绕过),结果用瞬态横幅回报。
    /// * 头部在广告期间只剩快捷操作那排键(`trackInfoShowsTrackFields`),状态文字只在这一行出现。广告期间全 App 四个封面位都让位
    ///   给同一枚 `megaphone.fill`(`adBreakArtworkTile` 等,清单见 05 章「广告态」⑦);这一列自己不画封面。
    private var adStatusColumn: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                // 这一格**不画喇叭**:广告期间左耳那枚(`adBreakEarIcon`)是无条件画的
                // (`isAdBreakNow` 那条分支不看配置、不看原本有没有内容),两枚并排在同一张卡上
                // 就是把同一件事说了两遍。留文字这一路 —— 它带着计数和倒计时,是这一态唯一有信息量的东西。
                //
                // 字体跟歌词主行同一份派生值:这一格就是歌词那一格换了内容,用户换了字体后它不该
                // 突然变回系统字体。倒计时那截同字号、细一档(`mainDetailFont`),保住 semibold / medium 的主次。
                Text(L10n.t("广告中"))
                    .font(playback.mainFont)
                adSlotText
                    .font(playback.mainDetailFont)
                adCountdown
                    .font(playback.mainDetailFont)
            }
            .foregroundStyle(accentOrWhite.opacity(0.7))
            .notchTextShadow()
            .lineLimit(1)
            Spacer(minLength: 0)
            if playback.canSkipAd {
                NotchPillButton(systemName: "forward.end.fill", title: L10n.t("跳过广告"), tint: accentOrWhite) {
                    playback.skipAd()
                }
                // 正在跑(点 + 复核)时压淡、不接第二下,理由见 `NotchPlayback.skipAdInFlight`。
                .opacity(playback.skipAdInFlight ? 0.45 : 1)
                .disabled(playback.skipAdInFlight)
            }
        }
    }

    /// 「· 还剩 0:21」。来源见 `playback.adCountdown`:广告本身就是一首曲目的(Spotify、YouTube Music 网页版)按曲目算,
    /// 位置口径同 `clockText`(锚点外推 ?? 暂停冻结位置);Kaset 的广告跟接下来那首歌共用身份,曲目时长是那首歌的,按广告
    /// 自己的那只表(`AdBreakClock`,内嵌网页报的时长与进度)算;拿不到时长就整个不画(不为拿不到的数据编占位)。
    /// TimelineView 只在这一层可见(层内读的 `notchCardLayerActive`)时才排表 —— 收起态 / 编辑台预览都不该有一张每秒空转的表
    /// (理由同 `earContent` 时间模块那条)。采样用 `Date()` 而不是 `context.date`,理由见 `earContent` 头注第 ③ 条。
    private var adCountdown: some View {
        NotchLayerActiveReader { active in
            switch playback.adCountdown {
            case .own(let clock):
                // 暂停时停在取样那一刻:这只表纯按墙钟外推、每次轮询重建,暂停着照推的话每秒减 1、每次轮询又跳回去。
                if !playback.isPlayingNow {
                    Text(adRemainingText(total: clock.durationMs, position: clock.positionMs))
                } else if active {
                    TimelineView(.periodic(from: clock.capturedAt.addingTimeInterval(-NotchClockPhase.msSinceBoundary(
                        positionMs: Double(clock.positionMs), countdownFromMs: clock.durationMs) / 1000), by: 1)) { _ in
                        Text(adRemainingText(total: clock.durationMs, position: clock.positionMs(now: Date())))
                    }
                } else {
                    Text(adRemainingText(total: clock.durationMs, position: clock.positionMs(now: Date())))
                }
            case .unknown:
                EmptyView()
            case .track:
                if let total = playback.currentDurationMs, total > 0 {
                    if let anchor = playback.anchor, active {
                        TimelineView(NotchTimeFormat.clockSchedule(for: anchor, countdownFromMs: total)) { _ in
                            Text(adRemainingText(total: total, position: anchor.extrapolatedPositionMs(now: Date())))
                        }
                    } else if let position = playback.anchor?.extrapolatedPositionMs(now: Date()) ?? playback.pausedPositionMs {
                        Text(adRemainingText(total: total, position: position))
                    }
                }
            }
        }
    }

    private func adRemainingText(total: Int, position: Int) -> String {
        "· " + String(format: L10n.t("还剩 %@"), NotchTimeFormat.mmss(ms: max(0, total - position)))
    }

    /// 「这是插播里的第几条」,排在「广告中」和倒计时之间,连起来读是「广告中 · 1/2 · 还剩 0:20」。
    ///
    /// 字号跟倒计时同一档(`mainDetailFont`,主行同字号细一档),两段都是"广告中"这句话的补充说明,不该有各自的字重。
    ///
    /// 写成 `1/2` 而不是「还剩 1 条」:它跟 YouTube 自己徽章上的写法逐字一致,用户在页面上看到什么、在灵动岛上就看到什么,不用在
    /// 心里做减法;而且纯数字不需要新增本地化文案。
    ///
    /// 拿不到就整段不画:只有 YT Music 网页广告给得出这个数,Spotify 恒 nil,YT Music 英文界面(`Ad 1 of 2`)也抓不到。宁可少一段,
    /// 不编。
    @ViewBuilder
    private var adSlotText: some View {
        if let slot = playback.currentAdSlot {
            Text(verbatim: "· \(slot.index)/\(slot.total)")
        }
    }

    /// 歌词行末尾(或开头)那枚封面缩略图,就有、到之间
    /// 固定显示,现在受 `notchLyricRowShowsArtwork` 开关控制。没有封面数据(没曲目/取图
    /// 失败)或开关关着时都不画占位方块,理由见 `artworkThumbnail` 上面那段。
    @ViewBuilder
    private var lyricRowArtwork: some View {
        if playback.lyricRowShowsArtwork {
            if controller.isAdBreakNow {
                // 广告期间这一格换成广告标识:播放器在广告时给的图是广告物料的缩略图,不是"这一刻在听什么"的封面,四个封面位统一让位
                // 给同一枚喇叭。开关(`notchLyricRowShowsArtwork`)仍然管这一格在不在:关了就还是不画,广告不该把用户关掉的东西请回来。
                adBreakArtworkTile(side: Self.artworkSide(rowHeight: controller.lyricRowHeight))
            } else if let image = displayedArtworkImage {
                artworkThumbnail(image)
            }
        }
    }

    /// 广告期间顶替封面的那枚方块。外框跟 `artworkThumbnail` 逐项对齐(同一个
    /// 圆角、同一道 0.5pt 白描边、同一层投影),这样广告开始/结束时这一格只是内容换了、
    /// 几何一点不动;里面是跟状态行、跟左耳同一枚 `megaphone.fill`。
    /// 不接点击:`artworkThumbnail` 那枚点了会打开歌词窗口,而广告没有歌词可看。
    private func adBreakArtworkTile(side: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: NotchMetrics.artworkCornerRadius, style: .continuous)
            .fill(.white.opacity(0.10))
            .frame(width: side, height: side)
            .overlay(
                Image(systemName: "megaphone.fill")
                    .font(.system(size: side * 0.44, weight: .semibold))
                    .foregroundStyle(accentOrWhite.opacity(0.7))
            )
            .overlay(
                RoundedRectangle(cornerRadius: NotchMetrics.artworkCornerRadius, style: .continuous)
                    .strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
            .accessibilityHidden(true)
    }

    /// 上面那枚封面此刻是不是真的占着一个位置——给 `.animation(nil, value:)` 当判据用(见那一行的注释),
    /// 也决定 HStack 里排不排这一格(不排就不占那 10pt 间距)。
    private var lyricRowArtworkPresent: Bool {
        // 广告期间那枚替代方块同样占着这个位置(见 lyricRowArtwork),判据要跟着算上,
        // 否则 `.animation(nil, value:)` 会以为这一格是空的、放行一次不该有的布局动画。
        playback.lyricRowShowsArtwork
            && (controller.isAdBreakNow
                || displayedArtworkImage != nil)
    }

    /// 音浪振幅读的播放位置:锚点外推 ?? 暂停冻结位置 ?? `fallbackMs`,再叠歌词时间轴偏移。直读协调器、不经窄代理订阅:
    /// 锚点重建会打醒整卡 body,而这里只要调用那一刻的快照。
    private static func lyricsPositionMs(at date: Date, fallbackMs: Int = 0) -> Int {
        let coordinator = PlaybackCoordinator.shared
        return (coordinator.anchor?.extrapolatedPositionMs(now: date) ?? coordinator.pausedPositionMs ?? fallbackMs)
            + coordinator.currentLyricsOffsetMs
    }

    /// 灵动岛音浪的振幅:这一刻有没有字正在唱。
    ///
    /// 输入全部直读 `PlaybackCoordinator.shared`,**不经窄代理订阅**(同 `lyricsPositionMs`):锚点重建会打醒
    /// 整卡 body,而这里只需要"调用那一刻的快照"。
    ///
    /// 形状由 `VocalEnvelope`(LyrimuseCore,selftest 覆盖)决定:字内稳态 1 + 起音脉冲、字间从 1
    /// 指数泄放到 0.6、没有逐字 1。取舍见 VocalEnvelope 头注(字内稳态刻意不动:按已唱比例插值反而更不像人声)。
    /// 这里只剩"读协调器快照、算位置、交给 Core":XxxxView 里不放数学,是仓库的分层边界。
    static func vocalAmplitude(at date: Date) -> Double {
        let coordinator = PlaybackCoordinator.shared
        guard let words = coordinator.currentLine?.words, !words.isEmpty else {
            return VocalEnvelope.idleAmplitude
        }
        // 位置口径必须跟逐字填色一致,否则条子跟高亮的字对不上。
        return VocalEnvelope.amplitude(atMs: lyricsPositionMs(at: date), words: words)
    }
}
