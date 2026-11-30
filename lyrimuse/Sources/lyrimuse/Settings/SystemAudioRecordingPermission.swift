import AppKit
import Foundation
import LyrimuseCore
import SwiftUI

/// 「录屏与系统录音 › 仅系统录音」授权的**唯一状态源**,设置页「权限与服务」那一行用。
///
/// 谁要它:音频对齐(按播放器此刻送出的声音校正歌词时间)、灵动岛音浪「跟随音乐跳动」和歌词窗口背景「随音乐律动」
/// (后两样共用 `RealAudioMeter` 那一条),都走进程级 tap(`ProcessAudioTap`)。授权是整个 App 一份,只摆一行。
///
/// 状态走 TCC 的 SPI(`SystemAudioCaptureTCC`),分得出「没问过 / 拒绝了 / 授权了」;SPI 拿不到时(`.unknown`)
/// 退回音浪那条旁证:播放器在出声、tap 却一直只读到静音(`RealAudioMeter.likelyDenied`)。系统不推送授权变化,
/// 设置页出现时、回到前台时和定时轮询里调 `refresh()`。
@MainActor
final class SystemAudioRecordingPermission: ObservableObject {
    static let shared = SystemAudioRecordingPermission()

    @Published private(set) var status: SystemAudioCaptureAuthorization
    /// 正在等系统授权框的回答。
    @Published private(set) var requesting = false
    /// 这台机器上授权成功过(`PermissionGrantMemory`)。没授权时据此说「授权已失效」、按钮直接开系统设置。
    @Published private(set) var everGranted: Bool

    private init() {
        status = SystemAudioCaptureTCC.preflight()
        everGranted = PermissionGrantMemory.everGranted(PermissionGrantMemory.systemAudioRecordingKey)
        noteGranted()
    }

    /// 重读授权状态。
    func refresh() {
        let now = SystemAudioCaptureTCC.preflight()
        if now != status { status = now }
        noteGranted()
    }

    private func noteGranted() {
        guard status == .granted, !everGranted else { return }
        PermissionGrantMemory.record(PermissionGrantMemory.systemAudioRecordingKey)
        everGranted = true
    }

    /// 界面上按哪种状态说话:SPI 查不到时,音浪读到的一直是静音就当没授权。
    var effectiveStatus: SystemAudioCaptureAuthorization {
        if status == .unknown, RealAudioMeter.shared.likelyDenied { return .denied }
        return status
    }

    var isGranted: Bool { effectiveStatus == .granted }

    /// 行尾按钮:没问过时弹系统授权框;拒绝过、授权失效、查不到状态时直接开系统设置(系统不会第二次弹框)。
    func handleAction() {
        switch effectiveStatus {
        case .notDetermined where !everGranted:
            requesting = true
            let sent = SystemAudioCaptureTCC.request { _ in
                Task { @MainActor in
                    let permission = SystemAudioRecordingPermission.shared
                    permission.requesting = false
                    permission.refresh()
                }
            }
            if !sent {
                // SPI 不可用:建一个全局 tap 读一下,系统会在这时弹授权框。
                requesting = false
                RealAudioMeter.shared.requestAuthorization()
            }
        case .unknown where !everGranted:
            RealAudioMeter.shared.requestAuthorization()
        case .granted, .unsupported:
            break
        default:
            openSystemSettings()
        }
    }

    func openSystemSettings() {
        // 「仅系统录音」跟屏幕录制在同一个系统设置页(录屏与系统录音),深链锚点用的是屏幕录制那个。
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - 措辞

    var showsAction: Bool {
        switch effectiveStatus {
        case .granted, .unsupported: return false
        default: return true
        }
    }

    var actionTitle: String {
        switch effectiveStatus {
        case .notDetermined where !everGranted, .unknown where !everGranted: return L10n.t("请求权限")
        default: return L10n.t("打开系统设置")
        }
    }

    var caption: String {
        switch effectiveStatus {
        case .granted: return L10n.t("已授权")
        case .denied: return everGranted ? L10n.t("授权已失效") : L10n.t("已拒绝")
        case .notDetermined: return everGranted ? L10n.t("授权已失效") : L10n.t("未获授权")
        case .unknown: return L10n.t("状态未知")
        case .unsupported: return L10n.t("需要 macOS 14.2 或更高版本")
        }
    }

    var iconName: String {
        switch effectiveStatus {
        case .granted: return "checkmark.circle.fill"
        case .unknown, .unsupported: return "questionmark.circle.fill"
        default: return "xmark.circle.fill"
        }
    }

    var iconColor: Color {
        switch effectiveStatus {
        case .granted: return .green
        case .unknown, .unsupported: return .secondary
        default: return .orange
        }
    }

    /// 没授权时怎么补。拒绝过 / 授权失效时系统不会再弹框,只能去系统设置里开;授权失效的那条要删掉再加回来。
    var steps: String {
        let name = LyrimuseIdentity.current.displayName
        if everGranted && effectiveStatus != .granted {
            return String(format: L10n.t("授权已失效。请在「系统设置 › 隐私与安全性 › 录屏与系统录音」的「仅系统录音」列表中移除旧的 %@，重新添加当前运行的 %@.app，然后重启 %@"), name, name, name)
        }
        return String(format: L10n.t("在「系统设置 › 隐私与安全性 › 录屏与系统录音」的「仅系统录音」列表中开启 %@。若列表中没有，请通过「+」添加当前运行的 %@.app"), name, name)
    }

    /// 「为什么要这项授权」,放在行尾的「?」里。
    static var reason: String {
        L10n.t("用于三件事：按播放器正在播放的声音校正歌词时间（音频对齐）、灵动岛音浪「跟随音乐跳动」，以及歌词窗口背景「随音乐律动」。声音只在本机分析，不录制、不保存、不上传")
    }
}

/// 设置页没授权时那段:怎么补 + 动作。理由在行尾的「?」里,这里不重复。
struct SystemAudioRecordingGuide: View {
    @ObservedObject private var model = SystemAudioRecordingPermission.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.steps)
                .fixedSize(horizontal: false, vertical: true)
            if model.showsAction {
                HStack(spacing: 8) {
                    Button(model.actionTitle) { model.handleAction() }
                }
                .padding(.top, 2)
            }
        }
    }
}
