import KeyboardShortcuts
import LyrimuseCore
import SwiftUI

// 「歌词显示 › 悬浮歌词」那一段:新悬浮歌词(歌词舞台,`FloatingLyricsController`)的预览和全部设置。
//
// 自上而下:预览(跟真悬浮歌词同一个场景,示例歌词是两人对唱带译文,底下可以换深色 / 浅色 / 照片看阴影读不读得清)→
// 总开关和快捷键 → 文字 → 排版 → 内容 → 位置 → 自动隐藏 → OBS。每一项改了当场生效(控制器订阅 AppSettings、叠到参数表上,
// `FloatingLyricsStyle.applied(to:)`),预览读的是同一份参数。
//
// 只放新引擎真正认的项。OBS 输出也是这条管线画的(15 章):悬浮歌词样式跟这一页的设置走,没有单独的「OBS 输出样式」。

/// 几项设置的选项文字(设置页、菜单栏面板共用)。
enum FloatingLyricsLabels {
    static func alignment(_ a: StageAlignment) -> String {
        switch a {
        case .start: return L10n.t("左对齐")
        case .center: return L10n.t("居中")
        case .end: return L10n.t("右对齐")
        }
    }

    static func nextLine(_ n: FloatingLyricsNextLine) -> String {
        switch n {
        case .always: return L10n.t("始终显示")
        case .auto: return L10n.t("无译文时")
        case .off: return L10n.t("不显示")
        }
    }

    static func duet(_ d: FloatingLyricsDuetLayout) -> String {
        switch d {
        case .split: return L10n.t("分左右")
        case .color: return L10n.t("用颜色区分")
        }
    }

    static func shadow(_ s: FloatingLyricsShadow) -> String {
        switch s {
        case .soft: return L10n.t("柔和")
        case .standard: return L10n.t("标准")
        case .strong: return L10n.t("加强")
        }
    }

    static func rows(_ n: Int) -> String { String(format: L10n.t("%@ 行"), "\(n)") }
}

@MainActor
struct FloatingLyricsSettingsSection: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var controller = FloatingLyricsController.shared
    @ObservedObject private var screenRecording = ScreenRecordingPermission.shared
    @AppStorage("settings:floatingLyricsPreviewBackdrop") private var backdropRaw = FloatingLyricsPreviewBackdrop.photo.rawValue
    @State private var fontThrottle = SliderCommitThrottle()
    @State private var spacingThrottle = SliderCommitThrottle()
    @State private var widthThrottle = SliderCommitThrottle()
    @State private var unsungThrottle = SliderCommitThrottle()
    @State private var translationScaleThrottle = SliderCommitThrottle()
    @State private var transliterationScaleThrottle = SliderCommitThrottle()
    @State private var nextLineScaleThrottle = SliderCommitThrottle()

    private var backdrop: FloatingLyricsPreviewBackdrop { FloatingLyricsPreviewBackdrop(rawValue: backdropRaw) ?? .photo }

    var body: some View {
        VStack(spacing: 14) {
            preview
            VStack(spacing: 14) {
                SettingsCard(cornerRadius: 18) {
                    SettingsRow(icon: "captions.bubble", title: L10n.t("悬浮歌词")) {
                        Toggle("", isOn: Binding(
                            get: { settings.classicOverlayEnabled },
                            set: { on in withAnimation(.settingsCardReveal) { FloatingLyricsController.shared.setVisible(on) } }))
                    }
                    CardDivider()
                    SettingsRow(icon: "keyboard", title: L10n.t("显示/隐藏悬浮歌词"),
                                subtitle: L10n.t("全局快捷键，默认 ⇧⌘F")) {
                        ShortcutRecorderControl(name: KeyboardShortcuts.Name(LyrimuseAction.toggleOverlay))
                    }
                }
                SettingsGroupCard(title: L10n.t("文字")) { textRows }
                SettingsGroupCard(title: L10n.t("排版")) { layoutRows }
                SettingsGroupCard(title: L10n.t("内容")) { contentRows }
                SettingsGroupCard(title: L10n.t("位置")) { positionRows }
                SettingsGroupCard(title: L10n.t("自动隐藏")) {
                    AutoHideSettingsRows(surface: .desktopOverlay)
                    CardDivider()
                    SettingsRow(icon: "arrow.up.left.and.arrow.down.right", title: L10n.t("全屏时隐藏"),
                                help: L10n.t("所在屏幕正在显示全屏 App 时隐藏，回到桌面后恢复")) {
                        Toggle("", isOn: $settings.overlayHideInFullScreen)
                    }
                }
                SettingsGroupCard(title: L10n.t("OBS")) { OverlayObsSettingsRows() }
            }
            .background { LastfmGlassGlow() }
        }
        .onAppear {
            screenRecording.refresh()
        }
        // 用户可能切去系统设置开了屏幕录制,切回来重读。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            screenRecording.refresh()
        }
    }

    // MARK: - 预览

    private var preview: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L10n.t("预览"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                SettingsPillSegmentedControl(
                    selection: Binding(get: { backdrop }, set: { backdropRaw = $0.rawValue }),
                    options: FloatingLyricsPreviewBackdrop.allCases, label: \.title)
                    .accessibilityLabel(L10n.t("预览背景"))
            }
            FloatingLyricsPreviewRepresentable(params: FloatingLyricsController.shared.parameters, backdrop: backdrop)
                .frame(height: 200)
                .accessibilityElement()
                .accessibilityLabel(L10n.t("悬浮歌词预览"))
        }
    }

    // MARK: - 文字

    @ViewBuilder private var textRows: some View {
        SettingsRow(icon: "textformat.size", title: L10n.t("字号")) {
            sliderControl(value: Binding(
                get: { fontThrottle.value(or: settings.floatingLyricsFontSize) },
                set: { fontThrottle.update($0, commit: commitFontSize) }),
                range: FloatingLyricsStyle.fontSizeRange, step: 1,
                editing: { fontThrottle.editingChanged($0, commit: commitFontSize) },
                readout: { String(format: L10n.t("%@pt"), "\(Int($0))") }, widest: StableReadout.points(64))
        }
        // 译文、读音、下一句的大小:相对主句字号的百分比,旁边是按此刻主句字号折算出的点数。对应的那一项关着时这一行不在
        // (设置搜索按 `SettingsSearchCatalog.rowGates` 落到「译文」「读音」「下一句」那一行)。说明写成字面量:功能清单
        // (scripts/gen-feature-list.py)只认调用点上的 `help:` 字面量。
        if settings.overlayShowTranslation {
            CardDivider()
            SettingsRow(icon: "character.book.closed", title: L10n.t("译文字号"), help: L10n.t("占「字号」的百分比，后面是折算出的大小；调「字号」时跟着一起变")) {
                sliderControl(value: Binding(
                    get: { translationScaleThrottle.value(or: settings.floatingLyricsTranslationScale * 100) },
                    set: { translationScaleThrottle.update($0, commit: commitTranslationScale) }),
                    range: secondaryScalePercentRange, step: FloatingLyricsStyle.secondaryScalePercentStep,
                    editing: { translationScaleThrottle.editingChanged($0, commit: commitTranslationScale) },
                    readout: secondarySizeReadout, widest: secondarySizeWidest)
            }
        }
        if settings.overlayShowRomanization {
            CardDivider()
            SettingsRow(icon: "character.phonetic", title: L10n.t("读音字号"), help: L10n.t("占「字号」的百分比，后面是折算出的大小；调「字号」时跟着一起变")) {
                sliderControl(value: Binding(
                    get: { transliterationScaleThrottle.value(or: settings.floatingLyricsTransliterationScale * 100) },
                    set: { transliterationScaleThrottle.update($0, commit: commitTransliterationScale) }),
                    range: secondaryScalePercentRange, step: FloatingLyricsStyle.secondaryScalePercentStep,
                    editing: { transliterationScaleThrottle.editingChanged($0, commit: commitTransliterationScale) },
                    readout: secondarySizeReadout, widest: secondarySizeWidest)
            }
        }
        if settings.floatingLyricsNextLine != .off {
            CardDivider()
            SettingsRow(icon: "text.line.last.and.arrowtriangle.forward", title: L10n.t("下一句字号"), help: L10n.t("占「字号」的百分比，后面是折算出的大小；调「字号」时跟着一起变")) {
                sliderControl(value: Binding(
                    get: { nextLineScaleThrottle.value(or: settings.floatingLyricsNextLineScale * 100) },
                    set: { nextLineScaleThrottle.update($0, commit: commitNextLineScale) }),
                    range: secondaryScalePercentRange, step: FloatingLyricsStyle.secondaryScalePercentStep,
                    editing: { nextLineScaleThrottle.editingChanged($0, commit: commitNextLineScale) },
                    readout: secondarySizeReadout, widest: secondarySizeWidest)
            }
        }
        CardDivider()
        SettingsRow(icon: "arrow.up.and.down.text.horizontal", title: L10n.t("行距")) {
            sliderControl(value: Binding(
                get: { spacingThrottle.value(or: settings.floatingLyricsLineSpacing) },
                set: { spacingThrottle.update($0, commit: commitSpacing) }),
                range: FloatingLyricsStyle.lineSpacingRange, step: 0.1,
                editing: { spacingThrottle.editingChanged($0, commit: commitSpacing) },
                readout: { String(format: "%.1f×", $0) }, widest: "2.0×")
        }
        CardDivider()
        SettingsRow(icon: "circle.lefthalf.filled", title: L10n.t("未唱部分不透明度"),
                    help: L10n.t("卡拉OK填色时还没唱到的字有多亮")) {
            sliderControl(value: Binding(
                get: { unsungThrottle.value(or: settings.floatingLyricsUnsungOpacity * 100) },
                set: { unsungThrottle.update($0, commit: commitUnsung) }),
                range: (FloatingLyricsStyle.unsungOpacityRange.lowerBound * 100)...(FloatingLyricsStyle.unsungOpacityRange.upperBound * 100),
                step: 5, editing: { unsungThrottle.editingChanged($0, commit: commitUnsung) },
                readout: { "\(Int($0))%" }, widest: StableReadout.percent(100))
        }
        CardDivider()
        SettingsRow(icon: "shadow", title: L10n.t("阴影"),
                    help: L10n.t("字下面垫一层柔和的暗晕，黑底上几乎看不见，白底和花哨的背景上靠它读清；看不清时调「加强」")) {
            SettingsPillSegmentedControl(selection: $settings.floatingLyricsShadow, options: FloatingLyricsShadow.allCases,
                                         label: FloatingLyricsLabels.shadow)
        }
        CardDivider()
        adaptiveShadowRows
    }

    // MARK: - 随背景自动调整

    /// 「随背景自动调整」:开关 + 此刻为什么没在调(没授权、授权了但要重开)。没授权时下面一段说清读什么、不读什么,
    /// 带一个按钮(没问过时请求,问过时打开系统设置那一页)。拨开开关时没授权就请求;默认开着但从不自己弹框。
    @ViewBuilder private var adaptiveShadowRows: some View {
        SettingsRow(icon: "camera.metering.matrix", title: L10n.t("随背景自动调整"),
                    subtitle: adaptiveShadowStatus,
                    help: L10n.t("按悬浮歌词背后画面的亮暗和花哨程度实时调整阴影：暗而平的背景上减轻，亮或花的背景上加强，「阴影」那一档照样生效。需要屏幕录制权限：只读悬浮歌词背后那一小块，在内存里算亮度，不保存、不上传；开着时系统可能显示录屏指示")) {
            Toggle("", isOn: Binding(get: { settings.floatingLyricsAdaptiveShadow }, set: { on in
                settings.floatingLyricsAdaptiveShadow = on
                if on { screenRecording.requestIfNeededForUserToggle() }
            }))
        }
        if settings.floatingLyricsAdaptiveShadow && !screenRecording.isGranted {
            CardDivider()
            SettingsNote {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("需要屏幕录制权限。只读悬浮歌词背后那一小块屏幕，在内存里算亮度，不保存、不上传；开着时系统可能在菜单栏显示录屏指示。没授权时阴影用固定强度"))
                        .fixedSize(horizontal: false, vertical: true)
                    if screenRecording.showsAction {
                        Button(screenRecording.actionTitle) { screenRecording.handleAction() }
                            .padding(.top, 2)
                    }
                }
            }
        }
    }

    /// 开着却没在调的原因(调着的时候不说话)。
    private var adaptiveShadowStatus: String? {
        guard settings.floatingLyricsAdaptiveShadow else { return nil }
        switch screenRecording.status {
        case .granted: return nil
        case .needsRelaunch:
            return String(format: L10n.t("已开启，重新打开 %@ 后生效"), LyrimuseIdentity.current.displayName)
        default: return L10n.t("未获屏幕录制权限，现在用固定强度")
        }
    }

    // MARK: - 排版

    @ViewBuilder private var layoutRows: some View {
        SettingsRow(icon: "arrow.left.and.right", title: L10n.t("最大宽度"), help: L10n.t("占所在屏幕宽度的比例；更长的句子先折行，再整句缩小")) {
            sliderControl(value: Binding(
                get: { widthThrottle.value(or: settings.floatingLyricsMaxWidth * 100) },
                set: { widthThrottle.update($0, commit: commitWidth) }),
                range: (FloatingLyricsStyle.maxWidthRange.lowerBound * 100)...(FloatingLyricsStyle.maxWidthRange.upperBound * 100),
                step: 1, editing: { widthThrottle.editingChanged($0, commit: commitWidth) },
                readout: { "\(Int($0))%" }, widest: StableReadout.percent(100))
        }
        CardDivider()
        SettingsRow(icon: "text.append", title: L10n.t("每句最多折行"),
                    help: L10n.t("超过这个行数时整句缩小到放得下，不裁切")) {
            SettingsPillSegmentedControl(selection: $settings.floatingLyricsMaxRows,
                                         options: Array(FloatingLyricsStyle.maxRowsRange), label: FloatingLyricsLabels.rows)
        }
        CardDivider()
        SettingsRow(icon: "text.aligncenter", title: L10n.t("对齐方式")) {
            SettingsPillSegmentedControl(selection: $settings.floatingLyricsAlignment, options: [.start, .center, .end],
                                         label: FloatingLyricsLabels.alignment)
        }
        CardDivider()
        SettingsRow(icon: "person.2", title: L10n.t("对唱"),
                    help: L10n.t("分左右：两位演唱者一左一右；用颜色区分：都按对齐方式排，第二位演唱者换一种颜色")) {
            SettingsPillSegmentedControl(selection: $settings.floatingLyricsDuetLayout,
                                         options: FloatingLyricsDuetLayout.allCases, label: FloatingLyricsLabels.duet)
        }
    }

    // MARK: - 内容

    @ViewBuilder private var contentRows: some View {
        SettingsRow(icon: "character.book.closed", title: L10n.t("译文")) {
            Toggle("", isOn: $settings.overlayShowTranslation)
        }
        CardDivider()
        SettingsRow(icon: "character.phonetic", title: L10n.t("读音")) {
            Toggle("", isOn: $settings.overlayShowRomanization)
        }
        CardDivider()
        SettingsRow(icon: "text.line.last.and.arrowtriangle.forward", title: L10n.t("下一句"),
                    help: L10n.t("「无译文时」：当前句有译文时不显示下一句，免得叠成四行")) {
            SettingsPillSegmentedControl(selection: $settings.floatingLyricsNextLine,
                                         options: FloatingLyricsNextLine.allCases, label: FloatingLyricsLabels.nextLine)
        }
    }

    // MARK: - 位置

    @ViewBuilder private var positionRows: some View {
        SettingsRow(icon: settings.lockPosition ? "lock" : "lock.open", title: L10n.t("锁定位置"),
                    help: L10n.t("锁定后整个悬浮歌词点击穿透；解锁后按住歌词即可拖动")) {
            Toggle("", isOn: Binding(get: { settings.lockPosition },
                                     set: { FloatingLyricsController.shared.setLocked($0) }))
        }
        CardDivider()
        SettingsRow(icon: "align.horizontal.center", title: L10n.t("吸附到屏幕中线"),
                    help: L10n.t("拖到屏幕竖直中线、默认高度附近时自动对齐，并显示参考线")) {
            Toggle("", isOn: $settings.floatingLyricsSnapsToCenter)
        }
        CardDivider()
        SettingsRow(icon: "display.2", title: L10n.t("跟随当前窗口"),
                    help: L10n.t("移到正在使用的窗口所在的屏幕；每块屏幕各自记住位置")) {
            Toggle("", isOn: $settings.overlayFollowsActiveScreen)
        }
        CardDivider()
        SettingsRow(icon: "arrow.uturn.backward", title: L10n.t("恢复默认位置"),
                    subtitle: L10n.t("水平居中、靠近屏幕底部")) {
            HStack(spacing: 6) {
                Button(L10n.t("当前屏幕")) { FloatingLyricsController.shared.resetPosition(allScreens: false) }
                Button(L10n.t("全部屏幕")) { FloatingLyricsController.shared.resetPosition(allScreens: true) }
            }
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

    // 「值没变就不写」(SteppedSlider 把守卫留给调用点):每写一次都会广播 AppSettings、重排悬浮歌词。
    private func commitFontSize(_ v: Double) {
        if v != settings.floatingLyricsFontSize { settings.floatingLyricsFontSize = v }
    }

    private func commitSpacing(_ v: Double) {
        let rounded = (v * 10).rounded() / 10
        if rounded != settings.floatingLyricsLineSpacing { settings.floatingLyricsLineSpacing = rounded }
    }

    private func commitWidth(_ v: Double) {
        let fraction = (v.rounded()) / 100
        if fraction != settings.floatingLyricsMaxWidth { settings.floatingLyricsMaxWidth = fraction }
    }

    // MARK: - 译文、读音、下一句的大小

    /// 滑杆按百分比走(40…100),一格 2%(`FloatingLyricsStyle.secondaryScalePercentStep`)。
    private var secondaryScalePercentRange: ClosedRange<Double> {
        (FloatingLyricsStyle.secondaryScaleRange.lowerBound * 100)...(FloatingLyricsStyle.secondaryScaleRange.upperBound * 100)
    }

    /// 读数「62% · 19pt」:点数按此刻的主句字号折算。
    private func secondarySizeReadout(_ percent: Double) -> String {
        let points = Int((settings.floatingLyricsFontSize * percent / 100).rounded())
        return "\(Int(percent.rounded()))% · " + String(format: L10n.t("%@pt"), "\(points)")
    }

    private var secondarySizeWidest: String {
        "100% · " + String(format: L10n.t("%@pt"), "64")
    }

    // 吸到 2% 一格再换成比例(`FloatingLyricsStyle.secondaryScale(percent:)`),值没变就不写。
    private func commitTranslationScale(_ v: Double) {
        let scale = FloatingLyricsStyle.secondaryScale(percent: v)
        if scale != settings.floatingLyricsTranslationScale { settings.floatingLyricsTranslationScale = scale }
    }

    private func commitTransliterationScale(_ v: Double) {
        let scale = FloatingLyricsStyle.secondaryScale(percent: v)
        if scale != settings.floatingLyricsTransliterationScale { settings.floatingLyricsTransliterationScale = scale }
    }

    private func commitNextLineScale(_ v: Double) {
        let scale = FloatingLyricsStyle.secondaryScale(percent: v)
        if scale != settings.floatingLyricsNextLineScale { settings.floatingLyricsNextLineScale = scale }
    }

    private func commitUnsung(_ v: Double) {
        let fraction = (v.rounded()) / 100
        if fraction != settings.floatingLyricsUnsungOpacity { settings.floatingLyricsUnsungOpacity = fraction }
    }
}
