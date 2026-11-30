import LyrimuseCore
import SwiftUI

// 「歌词显示 › 歌词窗口」那一段:新歌词窗口(歌词舞台,`StageLyricsWindowController`)的预览和全部设置。
//
// 自上而下:预览(跟真歌词窗口同一个场景、同一个 Metal 背景,示例歌词是两人轮唱带译文、背景人声和读音)→ 打开窗口 → 文字 →
// 布局 → 内容 → 背景 → 网页歌词 → 恢复默认。每一项改了当场生效:控制器订阅 AppSettings、叠到参数表上
// (`LyricsWindowStyle.applied(to:)` / `LyricsWindowBackdropStyle.applied(to:)`),预览读的是同一份参数。
//
// 只放新引擎真正认的项。旧歌词窗口那一大套(卡拉OK开关、已唱颜色、HDR 高亮、纯色 / 渐变 / 毛玻璃背景、Spotify Canvas、
// 控件大小、迷你尺寸)随旧窗口退役。

@MainActor
struct LyricsWindowSettingsSection: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var features = FeatureSettingsStore.shared
    /// 窗口此刻开没开(`LyricsWindowSession.openKey`):开着时「打开」那颗键写「显示」,按下去是切到它。
    @AppStorage(LyricsWindowSession.openKey) private var lyricsWindowOpen = false
    @State private var fontScaleThrottle = SliderCommitThrottle()
    @State private var spacingThrottle = SliderCommitThrottle()
    @State private var brightnessThrottle = SliderCommitThrottle()

    var body: some View {
        VStack(spacing: 14) {
            preview
            VStack(spacing: 14) {
                SettingsCard(cornerRadius: 18) {
                    // 歌词窗口没有「开不开」这件事:这里打开那扇真窗口(走 `AppActions.openLyricsWindow`,跟菜单栏面板、快捷键
                    // 同一个入口)。
                    SettingsRow(icon: "macwindow", title: L10n.t("歌词窗口")) {
                        Button(lyricsWindowOpen ? L10n.t("显示") : L10n.t("打开")) {
                            AppActions.shared.openLyricsWindow?()
                        }
                        .buttonBorderShape(.capsule)
                    }
                }
                SettingsGroupCard(title: L10n.t("文字")) { textRows }
                SettingsGroupCard(title: L10n.t("布局")) { layoutRows }
                SettingsGroupCard(title: L10n.t("内容")) { contentRows }
                SettingsGroupCard(title: L10n.t("背景")) { backgroundRows }
                // 网页显示的是旧歌词窗口那套完整布局(它自己的渲染器,见 `WebLyricsScreenRenderer`);动态封面只在那里播,
                // 它的开关跟着放进这一组。
                SettingsGroupCard(title: L10n.t("网页歌词"), beta: true) {
                    SettingsRowGroupStack {
                        LyricsWindowWebSettingsRows()
                        SettingsRowGroup(title: L10n.t("封面")) { motionCoverRows }
                    }
                }
                SettingsCard(cornerRadius: 18) {
                    resetRow
                }
            }
            .background { LastfmGlassGlow() }
        }
    }

    // MARK: - 预览

    private var preview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("预览"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            LyricsWindowPreviewRepresentable(params: StageLyricsWindowController.shared.parameters,
                                             backdropStyle: StageLyricsWindowController.backdropStyle(from: settings),
                                             paneOptions: StageLyricsWindowController.paneOptions(from: settings))
                .aspectRatio(LyricsWindowPreviewNSView.realSize.width / LyricsWindowPreviewNSView.realSize.height,
                             contentMode: .fit)
                .accessibilityElement()
                .accessibilityLabel(L10n.t("预览"))
        }
    }

    // MARK: - 文字

    @ViewBuilder private var textRows: some View {
        SettingsRow(icon: "textformat", title: L10n.t("字体"), help: L10n.t("歌词窗口的歌词字体（正文、译文、读音）")) {
            FontFamilyPicker(selection: $settings.lyricsWindowFontFamily)
        }
        CardDivider()
        SettingsRow(icon: "bold", title: L10n.t("粗细")) {
            SettingsGlassMenuPicker(selection: $settings.lyricsWindowFontWeight, options: OverlayFontWeight.allCases,
                                    label: \.displayName, compact: true)
        }
        CardDivider()
        SettingsRow(icon: "textformat.size", title: L10n.t("字号"), help: L10n.t("随窗口宽度自动调整，在此基础上放大或缩小")) {
            sliderControl(value: Binding(
                get: { fontScaleThrottle.value(or: settings.lyricsWindowFontScalePercent) },
                set: { fontScaleThrottle.update($0, commit: commitFontScale) }),
                range: LyricsWindowStyle.fontScaleRange, step: LyricsWindowStyle.fontScaleStep,
                editing: { fontScaleThrottle.editingChanged($0, commit: commitFontScale) },
                readout: { "\(Int($0.rounded()))%" }, widest: StableReadout.percent(LyricsWindowStyle.fontScaleRange.upperBound))
        }
    }

    // MARK: - 布局

    @ViewBuilder private var layoutRows: some View {
        // 左栏「播放器」(同 Apple Music 歌词页):封面连同歌名一行、进度条和播放控制;两项都关就只剩歌词。窗口窄于 640pt 时
        // 左栏自动收起。右键菜单、菜单栏面板歌词窗口那一格长按都能切这两项。
        SettingsRow(icon: "photo", title: L10n.t("显示封面"), help: L10n.t("在歌词左侧显示专辑封面和歌名；窗口较窄时只显示歌词")) {
            Toggle("", isOn: $settings.lyricsWindowShowsArtwork)
        }
        CardDivider()
        SettingsRow(icon: "playpause", title: L10n.t("显示播放控制"), help: L10n.t("进度条、播放键和音量（视播放器而定）")) {
            Toggle("", isOn: $settings.lyricsWindowShowsControls)
        }
        if settings.lyricsWindowShowsControls {
            CardDivider()
            SettingsSubRow(title: L10n.t("闲置时隐藏"), help: L10n.t("指针静止 3 秒或移出窗口后淡出，移动指针即可恢复")) {
                Toggle("", isOn: $settings.lyricsWindowControlsAutoHide)
            }
        }
        CardDivider()
        SettingsRow(icon: "text.alignleft", title: L10n.t("对齐方式"), help: L10n.t("居左时对唱的两位演唱者分左右排")) {
            SettingsPillSegmentedControl(
                selection: Binding(
                    get: { settings.lyricsWindowLyricsAlignment == .center ? LyricsRestingAlignment.center : .leading },
                    set: { if settings.lyricsWindowLyricsAlignment != $0 { settings.lyricsWindowLyricsAlignment = $0 } }),
                options: [LyricsRestingAlignment.leading, .center],
                label: LyricsAlignmentSegmentedControl.label(for:))
        }
        CardDivider()
        SettingsRow(icon: "arrow.up.and.down.text.horizontal", title: L10n.t("行距")) {
            sliderControl(value: Binding(
                get: { spacingThrottle.value(or: settings.lyricsWindowLineSpacing) },
                set: { spacingThrottle.update($0, commit: commitSpacing) }),
                range: LyricsWindowStyle.lineSpacingRange, step: LyricsWindowStyle.lineSpacingStep,
                editing: { spacingThrottle.editingChanged($0, commit: commitSpacing) },
                readout: { String(format: "%.1f×", $0) }, widest: "1.8×")
        }
        CardDivider()
        SettingsRow(icon: "camera.aperture", title: L10n.t("景深模糊"), help: L10n.t("当前句以外的歌词按远近逐渐模糊")) {
            Toggle("", isOn: $settings.lyricsWindowDepthBlur)
        }
    }

    // MARK: - 内容

    @ViewBuilder private var contentRows: some View {
        // 跟菜单栏面板「显示译文 / 显示读音」、快捷键里歌词窗口那一份是同一个设置。
        SettingsRow(icon: "character.book.closed", title: L10n.t("译文")) {
            Toggle("", isOn: $settings.showTranslation)
        }
        CardDivider()
        SettingsRow(icon: "character.phonetic", title: L10n.t("读音")) {
            Toggle("", isOn: $settings.showRomanization)
        }
        CardDivider()
        // AM `prefersTransliteration`(「音乐」设置:原文和读音都显示时哪个大)。
        SettingsRow(icon: "textformat.size", title: L10n.t("放大读音"),
                    help: L10n.t("原文和读音同时显示时，读音按正文大小显示，原文缩小放在它下面")) {
            Toggle("", isOn: $settings.lyricsWindowPrefersTransliteration)
        }
    }

    // MARK: - 背景

    @ViewBuilder private var backgroundRows: some View {
        SettingsRow(icon: "photo.artframe", title: L10n.t("动态背景"),
                    help: L10n.t("以专辑封面生成缓慢流动的背景；关闭后为深色纯色背景")) {
            Toggle("", isOn: $settings.lyricsWindowDynamicBackground)
        }
        if settings.lyricsWindowDynamicBackground {
            CardDivider()
            SettingsRow(icon: "sun.max", title: L10n.t("背景亮度")) {
                sliderControl(value: Binding(
                    get: { brightnessThrottle.value(or: settings.lyricsWindowBackgroundBrightness) },
                    set: { brightnessThrottle.update($0, commit: commitBrightness) }),
                    range: LyricsWindowBackdropStyle.brightnessRange, step: LyricsWindowBackdropStyle.brightnessStep,
                    editing: { brightnessThrottle.editingChanged($0, commit: commitBrightness) },
                    readout: { "\(Int($0.rounded()))%" },
                    widest: StableReadout.percent(LyricsWindowBackdropStyle.brightnessRange.upperBound))
            }
            LyricsWindowPulseRows()
        }
    }

    // MARK: - 网页歌词 › 动态封面

    @ViewBuilder private var motionCoverRows: some View {
        SettingsRow(icon: "photo.badge.arrow.down", title: L10n.t("动态封面"),
                    help: L10n.t("仅部分专辑提供；低电量或「减弱动态效果」时自动暂停")) {
            Toggle("", isOn: $settings.motionCoverEnabled)
        }
        CardDivider()
        SettingsSubRow(title: L10n.t("来源"),
                       help: String(format: L10n.t("其他平台包括 %@"),
                                    L10n.list([L10n.t("QQ 音乐"), L10n.t("网易云音乐"), L10n.t("酷狗音乐")]))) {
            HStack(spacing: 12) {
                motionCoverSourceToggle(.apple, label: L10n.t("Apple Music"))
                motionCoverSourceToggle(.other, label: L10n.t("其他平台"))
            }
            .disabled(!settings.motionCoverEnabled)
        }
        CardDivider()
        MotionCoverCacheRow()
    }

    /// 「动态封面 › 来源」里的一处,可多选,最后一处取消不掉(置灰)。文字单独画、点文字也切换:子行尾部整体 `labelsHidden()`,
    /// 写成 Toggle 自己的标题会被吃掉,只剩一个勾。
    private func motionCoverSourceToggle(_ source: MotionCoverSource, label: String) -> some View {
        let on = features.motionCoverSources.contains(source)
        let locked = on && features.motionCoverSources.count == 1
        return HStack(spacing: 5) {
            Toggle(label, isOn: Binding(
                get: { on },
                set: { if $0 != on { features.toggleMotionCoverSource(source) } }))
                .toggleStyle(.checkbox)
            Text(label)
                .font(.system(size: 13))
                .contentShape(Rectangle())
                .onTapGesture { features.toggleMotionCoverSource(source) }
                .accessibilityHidden(true)
        }
        .disabled(locked)
    }

    // MARK: - 恢复默认

    /// 文字、布局、背景几项回到默认;译文、读音(几处共用的开关)、网页歌词和窗口大小不动。
    private var resetRow: some View {
        SettingsRow(icon: "arrow.uturn.backward", title: L10n.t("恢复默认")) {
            Button(L10n.t("恢复")) { LyricsWindowSettingsDefaults.restore() }
                .buttonBorderShape(.capsule)
        }
    }

    // MARK: - 滑杆

    private func sliderControl(value: Binding<Double>, range: ClosedRange<Double>, step: Double,
                               editing: @escaping (Bool) -> Void, readout: (Double) -> String, widest: String) -> some View {
        HStack(spacing: 8) {
            SteppedSlider(value: value, in: range, step: step, onEditingChanged: editing)
                .frame(width: 150)
            StableReadout(text: readout(value.wrappedValue), widest: widest, font: nil, minWidth: 46)
                .foregroundStyle(.secondary)
        }
    }

    // 「值没变就不写」(SteppedSlider 把守卫留给调用点):每写一次都会广播 AppSettings、重排歌词窗口和预览。
    private func commitFontScale(_ v: Double) {
        let rounded = v.rounded()
        if rounded != settings.lyricsWindowFontScalePercent { settings.lyricsWindowFontScalePercent = rounded }
    }

    private func commitSpacing(_ v: Double) {
        let rounded = (v * 10).rounded() / 10
        if rounded != settings.lyricsWindowLineSpacing { settings.lyricsWindowLineSpacing = rounded }
    }

    private func commitBrightness(_ v: Double) {
        let rounded = v.rounded()
        if rounded != settings.lyricsWindowBackgroundBrightness { settings.lyricsWindowBackgroundBrightness = rounded }
    }
}

/// 「恢复默认」的动作:文字、布局、背景几项回到 AppSettings 读盘时的兜底值。
enum LyricsWindowSettingsDefaults {
    @MainActor
    static func restore() {
        let s = AppSettings.shared
        s.lyricsWindowFontFamily = ""
        s.lyricsWindowFontWeight = .bold
        s.lyricsWindowFontScalePercent = LyricsWindowStyle.defaultFontScale
        s.lyricsWindowLyricsAlignment = .automatic
        s.lyricsWindowShowsArtwork = true
        s.lyricsWindowShowsControls = true
        s.lyricsWindowControlsAutoHide = false
        s.lyricsWindowLineSpacing = 1
        s.lyricsWindowDepthBlur = true
        s.lyricsWindowPrefersTransliteration = false
        s.lyricsWindowDynamicBackground = true
        s.lyricsWindowBackgroundBrightness = LyricsWindowBackdropStyle.defaultBrightness
        s.lyricsWindowBackgroundFollowsMusic = AppSettings.defaultLyricsWindowBackgroundFollowsMusic
    }
}

/// 「动态封面缓存」那一行:下载下来的动态封面占了多少磁盘,一键清掉(网页歌词副屏那张封面卡在播的那一份留着)。
///
/// 数字在这一行出现时现量、清完再量一次,不常驻刷新。字节数的写法走 `EnrichCacheStore.byteText`,跟「歌词库」那一行同一个口径。
struct MotionCoverCacheRow: View {
    @State private var usage: Int64?
    @State private var clearing = false

    var body: some View {
        SettingsRow(
            icon: "internaldrive",
            title: L10n.t("动态封面缓存"),
            help: L10n.t("已下载的动态封面占用的磁盘空间；清除后再次显示时会重新下载")
        ) {
            HStack(spacing: 10) {
                Text(usage.map(EnrichCacheStore.byteText) ?? "—")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button(L10n.t("清除")) {
                    clearing = true
                    Task {
                        usage = await MotionCoverStore.shared.removeAllCached(
                            keeping: PlaybackCoordinator.shared.motionCoverFile)
                        clearing = false
                    }
                }
                .disabled(clearing || (usage ?? 0) == 0)
            }
        }
        .task { usage = await MotionCoverStore.shared.diskUsage() }
    }
}

/// 「背景 › 随音乐律动」:跟着播放器放出的鼓点和低音,背景整体轻轻放大(`StageBackdropView.pulseMode`)。只在动态背景开着、
/// 系统支持进程级 tap(macOS 14.2+)时出现;开着又能确定没授权「仅系统录音」时,下面一行提示 + 按钮,用
/// `SystemAudioRecordingPermission` 的状态和动作(没问过时弹系统授权框,拒绝过 / 授权失效时开系统设置)。拨开开关的那一下
/// `RealAudioMeter` 去要授权;用户没操作时不弹。见 docs/research/lyrics-rewrite/12-backdrop-audio-pulse.md。
@MainActor
struct LyricsWindowPulseRows: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var permission = SystemAudioRecordingPermission.shared

    /// 开关开着、而且能确定没授权(没问过、拒绝了、授权失效;TCC 查不到时音浪那条旁证说一直只读到静音)才提示。
    private var showsHint: Bool {
        guard settings.lyricsWindowBackgroundFollowsMusic else { return false }
        switch permission.effectiveStatus {
        case .denied, .notDetermined: return true
        default: return false
        }
    }

    var body: some View {
        if RealAudioMeter.isSupported {
            CardDivider()
            SettingsRow(icon: "waveform.path", title: L10n.t("随音乐律动"),
                        help: L10n.t("背景随播放器正在播放的鼓点和低音轻轻起伏。需要「系统录音权限」；声音只在本机分析，不录制、不保存、不上传")) {
                Toggle("", isOn: $settings.lyricsWindowBackgroundFollowsMusic)
            }
            .onAppear { permission.refresh() }
            if showsHint {
                CardDivider()
                SettingsRawRow(insetToText: true, icon: "exclamationmark.triangle") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.t("需要先授予「系统录音权限」"))
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        if permission.requesting {
                            ProgressView().controlSize(.small)
                        } else if permission.showsAction {
                            Button(permission.actionTitle) { permission.handleAction() }
                                .controlSize(.small)
                                .settingsGlassButtons()
                                .buttonBorderShape(.capsule)
                        }
                    }
                }
                // 授权框在别处回答、去系统设置里开了再回来:这一行看得见时轮询着重读,授权了提示自己收起。
                .settingsPolling(every: 2) { permission.refresh() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    permission.refresh()
                }
            }
        }
    }
}
