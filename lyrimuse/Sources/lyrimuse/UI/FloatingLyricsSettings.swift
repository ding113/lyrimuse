import KeyboardShortcuts
import LyrimuseCore
import SwiftUI

// 「歌词显示 › 悬浮歌词」那一段:新悬浮歌词(歌词舞台,`FloatingLyricsController`)的预览和全部设置。
//
// 自上而下:预览(跟真悬浮歌词同一个场景,示例歌词是两人对唱带译文,底下可以换深色 / 浅色 / 照片看阴影读不读得清)→
// 总开关和快捷键 → 文字 → 排版 → 内容 → 位置 → 自动隐藏 → OBS。每一项改了当场生效(控制器订阅 AppSettings、叠到参数表上,
// `FloatingLyricsStyle.applied(to:)`),预览读的是同一份参数。
//
// 只放新引擎真正认的项。旧悬浮歌词那一大套样式(主题、字体、颜色、描边、背景卡片……)现在只给 OBS 输出用,收在「OBS」组的
// 「OBS 输出样式」里(同一套 `OverlayStyleSettingsRows`)。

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
    @State private var obsWidthThrottle = SliderCommitThrottle()
    @State private var showsObsStyle = false
    /// 设置搜索命中「OBS 输出样式」里的行时的"该展开了"信号(Settings/SettingsSearch.swift)。
    @Environment(\.settingsSearchPendingDrawer) private var pendingSearchDrawer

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
                SettingsGroupCard(title: L10n.t("OBS")) { obsRows }
            }
            .background { LastfmGlassGlow() }
        }
        .onAppear {
            expandForSearchIfNeeded()
            screenRecording.refresh()
        }
        .onChange(of: pendingSearchDrawer) { _, _ in expandForSearchIfNeeded() }
        // 用户可能切去系统设置开了屏幕录制,切回来重读。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            screenRecording.refresh()
        }
    }

    /// 搜到「OBS 输出样式」里的行时展开它(那一块默认折叠,不展开的话高亮的行不在屏上)。
    private func expandForSearchIfNeeded() {
        guard pendingSearchDrawer == .overlay else { return }
        if !showsObsStyle { withAnimation(.settingsCardReveal) { showsObsStyle = true } }
        SettingsSearchRouter.shared.consumeDrawer(.overlay)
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

    // MARK: - OBS

    /// OBS 输出(浏览器源)那一组照旧;它的样式是原来悬浮歌词那一套,收在下面「OBS 输出样式」里(默认折叠)。
    @ViewBuilder private var obsRows: some View {
        OverlayObsSettingsRows()
        CardDivider()
        Button {
            withAnimation(.settingsCardReveal) { showsObsStyle.toggle() }
        } label: {
            HStack(spacing: SettingsRowMetrics.iconTextSpacing) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(showsObsStyle ? 90 : 0))
                    .frame(width: SettingsRowMetrics.iconWidth, alignment: .center)
                Text(L10n.t("OBS 输出样式"))
                    .font(.system(size: 13))
                Spacer(minLength: 12)
                if !showsObsStyle {
                    AllSettingsGroupNames([L10n.t("主题"), L10n.t("字体"), L10n.t("颜色"), L10n.t("内容"), L10n.t("排版")])
                }
            }
            .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
            .padding(.vertical, SettingsRowMetrics.verticalPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.glassRow)
        .accessibilityValue(showsObsStyle ? L10n.t("已展开") : L10n.t("已折叠"))
        if showsObsStyle {
            SettingsRowGroupStack {
                SettingsRowGroup(title: L10n.t("主题")) { OverlayThemeSettingsRows() }
                SettingsRowGroup(title: L10n.t("字体")) { OverlayTypeSettingsRows() }
                SettingsRowGroup(title: L10n.t("颜色")) { OverlayColorSettingsRows() }
                SettingsRowGroup(title: L10n.t("内容")) { OverlayContentSettingsRows() }
                SettingsRowGroup(title: L10n.t("排版")) {
                    OverlayLayoutSettingsRows()
                    CardDivider()
                    obsWidthRow
                }
            }
        }
    }

    private var obsWidthRow: some View {
        SettingsRow(icon: "arrow.left.and.right", title: L10n.t("宽度")) {
            HStack(spacing: 8) {
                SteppedSlider(value: Binding(
                    get: { obsWidthThrottle.value(or: settings.overlayWidth) },
                    set: { obsWidthThrottle.update($0, commit: commitObsWidth) }
                ), in: OverlayStyleWidth.range, step: 10,
                   onEditingChanged: { obsWidthThrottle.editingChanged($0, commit: commitObsWidth) })
                .frame(width: 150)
                StableReadout(text: String(format: L10n.t("%@pt"), "\(Int(obsWidthThrottle.value(or: settings.overlayWidth)))"),
                              widest: StableReadout.points(OverlayStyleWidth.range.upperBound), font: nil, minWidth: 46)
                    .foregroundStyle(.secondary)
            }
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

    /// OBS 输出宽度:同旧编辑台那根,吸到 `OverlayStyleWidth` 的步长再写。
    private func commitObsWidth(_ v: Double) {
        let snapped = OverlayStyleWidth.snapped(v)
        if snapped != settings.overlayWidth { settings.overlayWidth = snapped }
    }

    private func commitUnsung(_ v: Double) {
        let fraction = (v.rounded()) / 100
        if fraction != settings.floatingLyricsUnsungOpacity { settings.floatingLyricsUnsungOpacity = fraction }
    }
}
