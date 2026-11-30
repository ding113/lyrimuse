import AppKit
import CoreGraphics
import Foundation
import LyrimuseCore
import SwiftUI

/// 「录屏与系统录音」里屏幕录制这项授权的**唯一状态源**:设置页「权限与服务」那一行、悬浮歌词「随背景自动调整」那一行和
/// 取样器(`FloatingLyricsBackdropSampler`)都看它。
///
/// 谁要它:悬浮歌词「随背景自动调整」阴影 —— 只读悬浮歌词背后那一小块屏幕,缩到几十个像素在内存里算亮度,不保存、不上传。
/// 授权从不自己弹:只在用户拨开「随背景自动调整」或点「请求权限」时问(`request()`)。系统不推送授权变化,设置页出现时、
/// 回到前台时和定时轮询里调 `refresh()`。
@MainActor
final class ScreenRecordingPermission: ObservableObject {
    static let shared = ScreenRecordingPermission()
    /// 这台机器上请求过没有(调了 `CGRequestScreenCaptureAccess`):TCC 的 SPI 拿不到时据此分「没问过」和「关着」。
    /// 调试截图(`debug/stage-capture`)请求过的也算。机器状态,不随配置导出。
    static let requestedKey = "np:screenRecordingRequested"

    @Published private(set) var status: ScreenRecordingAuthorization
    /// 这台机器上授权成功过(`PermissionGrantMemory`):没授权时据此说「授权已失效」。
    @Published private(set) var everGranted: Bool

    private init() {
        status = ScreenRecordingTCC.current(requestedBefore: Self.requestedBefore)
        everGranted = PermissionGrantMemory.everGranted(PermissionGrantMemory.screenRecordingKey)
        noteGranted()
    }

    private static var requestedBefore: Bool {
        let defaults = UserDefaults.standard
        return defaults.bool(forKey: requestedKey) || defaults.bool(forKey: StageOverlayCapture.askedKey)
    }

    /// 重读授权状态(一次 `CGPreflightScreenCaptureAccess` + 一次到 tccd 的 XPC,很便宜)。
    func refresh() {
        let now = ScreenRecordingTCC.current(requestedBefore: Self.requestedBefore)
        if now != status { status = now }
        noteGranted()
    }

    private func noteGranted() {
        guard status == .granted, !everGranted else { return }
        PermissionGrantMemory.record(PermissionGrantMemory.screenRecordingKey)
        everGranted = true
    }

    var isGranted: Bool { status.isGranted }

    /// 用户点了按钮(或拨开了「随背景自动调整」):没问过 → 弹系统授权框;只差重新打开 → 重新打开;其余 → 打开系统设置那一页。
    func handleAction() {
        switch status.action {
        case .request?:
            UserDefaults.standard.set(true, forKey: Self.requestedKey)
            // 系统框里点「打开系统设置」或拒绝都会回来,返回值不可靠(授权要重开才生效):回来后照常 refresh。
            _ = CGRequestScreenCaptureAccess()
            refresh()
        case .relaunch?:
            ConfigPortability.restartApp()
        case .openSettings?:
            openSystemSettings()
        case nil:
            break
        }
    }

    /// 拨开「随背景自动调整」时:还没授权就请求(同按钮)。已经授权、只差重开时不动(说明里有按钮)。
    func requestIfNeededForUserToggle() {
        refresh()
        switch status {
        case .notDetermined, .denied, .unknown: handleAction()
        case .granted, .needsRelaunch: break
        }
    }

    func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - 措辞

    var showsAction: Bool { status.action != nil }

    var actionTitle: String {
        switch status.action {
        case .request?: return everGranted ? L10n.t("打开系统设置") : L10n.t("请求权限")
        case .relaunch?: return String(format: L10n.t("重新打开 %@"), LyrimuseIdentity.current.displayName)
        default: return L10n.t("打开系统设置")
        }
    }

    var caption: String {
        switch status {
        case .granted: return L10n.t("已授权")
        case .needsRelaunch: return String(format: L10n.t("已开启，重新打开 %@ 后生效"), LyrimuseIdentity.current.displayName)
        case .denied, .notDetermined: return everGranted ? L10n.t("授权已失效") : L10n.t("未获授权")
        case .unknown: return everGranted ? L10n.t("授权已失效") : L10n.t("未获授权")
        }
    }

    var iconName: String {
        switch status {
        case .granted: return "checkmark.circle.fill"
        case .needsRelaunch: return "arrow.clockwise.circle.fill"
        default: return "xmark.circle.fill"
        }
    }

    var iconColor: Color {
        switch status {
        case .granted: return .green
        default: return .orange
        }
    }

    /// 没授权时怎么补。授权失效的那条要删掉再加回来。
    var steps: String {
        let name = LyrimuseIdentity.current.displayName
        if everGranted && status != .granted {
            return String(format: L10n.t("授权已失效。请在「系统设置 › 隐私与安全性 › 录屏与系统录音」中移除旧的 %@，重新添加当前运行的 %@.app，然后重新打开 %@"), name, name, name)
        }
        return String(format: L10n.t("在「系统设置 › 隐私与安全性 › 录屏与系统录音」中开启 %@（不是下面的「仅系统录音」），按系统提示重新打开它。若列表中没有，请通过「+」添加当前运行的 %@.app"), name, name)
    }

    /// 「为什么要这项授权」,放在行尾的「?」里。
    static var reason: String {
        L10n.t("悬浮歌词「随背景自动调整」阴影要用：只读悬浮歌词背后那一小块屏幕，缩到几十个像素，在内存里算亮度，不保存、不上传。开着时系统可能在菜单栏显示录屏指示")
    }

    var debugState: [String: Any] {
        ["status": String(describing: status), "preflight": CGPreflightScreenCaptureAccess(),
         "tcc": ScreenRecordingTCC.preflight().map { $0 as Any } ?? NSNull(), "everGranted": everGranted,
         "requested": Self.requestedBefore]
    }
}

/// 设置页没授权时那段:怎么补 + 动作。理由在行尾的「?」里,这里不重复。
struct ScreenRecordingGuide: View {
    @ObservedObject private var model = ScreenRecordingPermission.shared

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
