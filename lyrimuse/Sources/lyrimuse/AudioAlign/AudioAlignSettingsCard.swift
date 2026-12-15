import AppKit
import LyrimuseCore
import SwiftUI

/// 设置 › 歌词 › 时间与断句 ›「音频对齐」卡:开关、当前这首开头几句测出的时间差、要不要计算完整逐字时间(默认关)、
/// 用电池时要不要做、模型装没装(缺的可以一键下载)、隐私说明。开关默认开,装好模型、给了「仅系统录音」授权才真的生效
/// (`AudioAlignmentService.effectiveEnabled`);没生效时副标题说缺什么。
struct AudioAlignSettingsCard: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var service = AudioAlignmentService.shared
    @ObservedObject private var permission = SystemAudioRecordingPermission.shared
    @ObservedObject private var downloads = AudioAlignmentService.shared.modelDownloads

    private var statusText: String {
        if !AudioAlignmentService.isSupported { return L10n.t("需要 macOS 14.2 或更高版本") }
        if !service.models.usable { return L10n.t("需要先安装对齐模型") }
        if !permission.isGranted { return L10n.t("需要先授予「系统录音权限」") }
        return L10n.t("开头几句校正整首的时间，下次播放直接沿用")
    }

    private func modelState(_ id: String?) -> String { id == nil ? L10n.t("未安装") : L10n.t("已安装") }

    private var modelSummary: String {
        [L10n.t("人声分离") + " " + modelState(service.models.separator),
         L10n.t("中文、粤语、日语、韩语") + " " + modelState(service.models.chinese),
         L10n.t("英语") + " " + modelState(service.models.english)].joined(separator: " · ")
    }

    /// 「歌词晚了 0.32 秒，已提前 · 沿用上次」。
    static func correctionText(_ status: AudioAlignmentService.TrackStatus) -> String? {
        let ms = status.correctionMs
        guard status.source != .none || ms != 0 else { return nil }
        let value = ms > 0 ? String(format: L10n.t("歌词晚了 %@ 秒，已提前"), AppSettings.formattedSeconds(ms: ms))
            : ms < 0 ? String(format: L10n.t("歌词早了 %@ 秒，已推后"), AppSettings.formattedSeconds(ms: -ms))
            : L10n.t("跟声音对得上，没有调整")
        let source: String? = switch status.source {
        case .stored: L10n.t("沿用上次")
        case .storedOtherPlayer: L10n.t("沿用上次（另一个播放器测得）")
        case .measured: L10n.t("本次测得")
        case .confirmed: L10n.t("与上次一致")
        case .none: nil
        }
        return [value, source].compactMap { $0 }.joined(separator: " · ")
    }

    /// 方案二这首此刻的样子。
    static func fullSongText(_ status: AudioAlignmentService.TrackStatus) -> String? {
        let percent = status.progress.map { "\(Int(($0 * 100).rounded()))%" }
        switch status.fullSong {
        case "pending": return percent.map { String(format: L10n.t("这首已采到 %@，下次播到剩下的部分时补上"), $0) }
        case "capturing": return percent.map { String(format: L10n.t("这首已采到 %@"), $0) }
        case "submitted": return L10n.t("这首的逐字时间已交给引擎")
        case "applied": return L10n.t("这首已用上按声音对出的逐字时间")
        case "power": return L10n.t("接通电源后才计算")
        case "not-aggregated": return L10n.t("这首没有聚合歌词，不计算逐字时间")
        case "user-lyrics", "calibrated": return L10n.t("这首的歌词改过或校准过，不计算逐字时间")
        default: return nil
        }
    }

    var body: some View {
        SettingsCard(cornerRadius: 18) {
            SettingsCardHeader(title: L10n.t("音频对齐"), subtitle: L10n.t("按播放器放出的声音校正歌词时间"))
            SettingsRow(icon: "waveform", title: L10n.t("用声音校正歌词时间"), subtitle: statusText) {
                Toggle("", isOn: $settings.audioAlignmentEnabled)
            }
            if settings.audioAlignmentEnabled, service.status.active {
                CardDivider()
                SettingsRow(icon: "timer", title: L10n.t("开头几句校正"),
                            subtitle: Self.correctionText(service.status) ?? L10n.t("正在用开头几句测量")) {
                    if service.status.source != .none || service.status.correctionMs != 0 || service.status.progress != nil {
                        Button(L10n.t("清除这首的记录")) { service.forgetCurrentTrack() }
                    }
                }
            }
            CardDivider()
            SettingsRow(icon: "text.word.spacing", title: L10n.t("计算完整逐字时间"),
                        subtitle: settings.audioAlignmentFullSong
                            ? L10n.t("播完后在后台生成逐字时间，交给歌词引擎比对后写回")
                            : L10n.t("打开后，每首播完会在后台生成逐字时间，交给歌词引擎比对后写回；接通电源时整首边播边分离人声，会占用一些 CPU")) {
                Toggle("", isOn: $settings.audioAlignmentFullSong)
            }
            .disabled(!settings.audioAlignmentEnabled)
            if settings.audioAlignmentFullSong {
                if settings.audioAlignmentEnabled, service.status.active, let text = Self.fullSongText(service.status) {
                    SettingsNote {
                        Text(text)
                    }
                }
                CardDivider()
                SettingsRow(icon: "battery.50percent", title: L10n.t("使用电池时也计算逐字时间"),
                            subtitle: L10n.t("默认只在接通电源时计算")) {
                    Toggle("", isOn: $settings.audioAlignmentOnBattery)
                }
                .disabled(!settings.audioAlignmentEnabled)
            }
            CardDivider()
            SettingsRow(icon: "shippingbox", iconTint: service.models.usable ? .green : nil, title: L10n.t("对齐模型"),
                        subtitle: modelSummary) {
                HStack(spacing: 8) {
                    if missingDownloads.count > 1, !downloads.isBusy {
                        Button(String(format: L10n.t("全部下载（%@）"), Self.byteText(missingDownloads.map(\.archiveBytes).reduce(0, +)))) {
                            download(AudioAlignModelRole.allCases)
                        }
                    }
                    Button(L10n.t("在访达中显示")) { revealModels() }
                }
            }
            ForEach(missingDownloads) { entry in
                CardDivider()
                modelDownloadRow(entry)
            }
            if !missingDownloads.isEmpty {
                CardDivider()
                SettingsNote {
                    Text(L10n.t("模型从本项目在 GitHub 上的 Release 下载，核对无误后自动安装，装好就能用"))
                }
            }
            if AudioAlignmentService.isSupported && !permission.isGranted {
                CardDivider()
                SettingsNote {
                    SystemAudioRecordingGuide()
                }
            }
            CardDivider()
            SettingsNote {
                Label(L10n.t("声音只在这台 Mac 上分析，不保存、不上传"), systemImage: "lock")
            }
        }
        .onAppear {
            service.refreshModels()
            permission.refresh()
        }
    }

    /// 还没装、可以一键下载的模型(清单顺序)。这次刚装好、模型目录还没重读完的先不列。
    private var missingDownloads: [AudioAlignModelDownload] {
        AudioAlignModelCatalog.all.filter { service.models.id(for: $0.role) == nil && !downloads.installedIDs.contains($0.id) }
    }

    /// 要了哪种语言、分离器又缺着,分离器一起排上(`AudioAlignModelCatalog.needed`)。
    private func download(_ roles: [AudioAlignModelRole]) {
        let installed = downloads.installedIDs
        downloads.download(AudioAlignModelCatalog.needed(for: roles) { role in
            service.models.id(for: role) != nil
                || AudioAlignModelCatalog.entry(for: role).map { installed.contains($0.id) } == true
        })
    }

    private func modelDownloadRow(_ entry: AudioAlignModelDownload) -> some View {
        let state = downloads.states[entry.id]
        var failed = false
        var fraction: Double?
        let subtitle: String
        switch state {
        case nil:
            subtitle = L10n.t("未安装") + " · " + Self.byteText(entry.archiveBytes)
        case .queued?:
            subtitle = L10n.t("等待下载")
        case .downloading(let received, let total)?:
            subtitle = String(format: L10n.t("已下载 %@ / %@"), Self.byteText(received), Self.byteText(total))
            fraction = total > 0 ? min(1, Double(received) / Double(total)) : nil
        case .installing?:
            subtitle = L10n.t("正在安装…")
        case .failed(.checksum)?:
            subtitle = L10n.t("下载的文件校验不通过，已丢弃")
            failed = true
        case .failed(.network(let message))?:
            subtitle = String(format: L10n.t("下载失败：%@"), message)
            failed = true
        case .failed(.install(let message))?:
            subtitle = String(format: L10n.t("安装失败：%@"), message)
            failed = true
        }
        return SettingsRow(icon: Self.roleIcon(entry.role), title: Self.roleTitle(entry.role), subtitle: subtitle,
                           subtitleTint: failed ? .red : nil,
                           footer: fraction.map { AnyView(ProgressView(value: $0).progressViewStyle(.linear).frame(maxWidth: 260)) }) {
            switch state {
            case .queued?, .downloading?:
                Button(L10n.t("取消")) { downloads.cancelAll() }
            case .installing?:
                ProgressView().controlSize(.small)
            case .failed?:
                Button(L10n.t("重试")) { download([entry.role]) }
            case nil:
                Button(L10n.t("下载")) { download([entry.role]) }
            }
        }
    }

    static func roleTitle(_ role: AudioAlignModelRole) -> String {
        switch role {
        case .separator: L10n.t("人声分离")
        case .chinese: L10n.t("中文、粤语、日语、韩语")
        case .english: L10n.t("英语")
        }
    }

    static func roleIcon(_ role: AudioAlignModelRole) -> String {
        switch role {
        case .separator: "waveform"
        case .chinese: "character"
        case .english: "textformat.abc"
        }
    }

    /// 跟「软件更新」页的下载进度同一个写法(`.file`,按量级挑单位)。
    static func byteText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// 在访达里打开模型目录(没有就先建上)。用户点了按钮才打开。
    private func revealModels() {
        let dir = AudioAlignModelStore().root
        _ = FileIO.createDirectory(dir)
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }
}
