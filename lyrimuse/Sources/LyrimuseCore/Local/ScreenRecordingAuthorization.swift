import CoreGraphics
import Foundation

/// 「录屏与系统录音」里屏幕录制这项授权(TCC 服务 `kTCCServiceScreenCapture`)此刻的状态。
///
/// 谁要它:悬浮歌词「随背景自动调整」阴影(只读悬浮歌词背后那一小块,见 `StageBackdropGrid`),和调试截图
/// `debug/stage-capture`。公开 API 只有 `CGPreflightScreenCaptureAccess()` 一个布尔(没给 = 没问过还是关着分不出);
/// 再问一下 TCC 的 SPI(同 `SystemAudioCaptureTCC` 的做法)就分得出「没问过 / 关着 / 已经打开但这个进程还没生效」。
public enum ScreenRecordingAuthorization: Equatable, Sendable {
    case granted
    /// 在系统设置的列表里,但开关关着(第一次请求后系统就把 App 加进列表、默认关)。
    case denied
    /// 还没问过:点「请求权限」会弹系统授权框。
    case notDetermined
    /// 系统设置里已经打开,这个进程却还读不到(屏幕录制在进程启动时定下,要重新打开 App)。
    case needsRelaunch
    /// 查不到(TCC 的符号拿不到):只知道没生效。
    case unknown

    /// 公开 API 的结论(`CGPreflightScreenCaptureAccess`)为准;没生效时再看 TCC 的 SPI(`TCCAccessPreflight`:
    /// 0 已授权、1 已拒绝、其余没问过;nil = 符号拿不到)。SPI 拿不到时按「请求过没有」猜没问过还是关着。
    public static func resolve(preflight: Bool, tcc: Int?, requestedBefore: Bool) -> ScreenRecordingAuthorization {
        if preflight { return .granted }
        guard let tcc else { return requestedBefore ? .unknown : .notDetermined }
        switch tcc {
        case 0: return .needsRelaunch
        case 1: return .denied
        default: return requestedBefore ? .denied : .notDetermined
        }
    }

    public var isGranted: Bool { self == .granted }

    /// 行尾按钮该做什么:没问过 → 弹系统授权框;已经打开只差重开 → 重新打开 App;其余 → 打开系统设置那一页
    /// (系统不会第二次弹框)。已授权时没有按钮。
    public enum Action: Equatable, Sendable {
        case request, relaunch, openSettings
    }

    public var action: Action? {
        switch self {
        case .granted: return nil
        case .notDetermined: return .request
        case .needsRelaunch: return .relaunch
        case .denied, .unknown: return .openSettings
        }
    }
}

/// 屏幕录制授权的 TCC SPI:按名字运行时取符号,拿不到就是 nil。不上 App Store,私有 SPI 可以用。
public enum ScreenRecordingTCC {
    private static let service = "kTCCServiceScreenCapture" as CFString
    private typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int

    nonisolated(unsafe) private static let handle: UnsafeMutableRawPointer? =
        dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let preflightFn: PreflightFn? = handle
        .flatMap { dlsym($0, "TCCAccessPreflight") }
        .map { unsafeBitCast($0, to: PreflightFn.self) }

    /// 查一次(一次到 tccd 的 XPC,很便宜,可以定时调)。nil = SPI 不可用。
    public static func preflight() -> Int? {
        preflightFn.map { $0(service, nil) }
    }

    /// 合起来的状态。
    public static func current(requestedBefore: Bool) -> ScreenRecordingAuthorization {
        ScreenRecordingAuthorization.resolve(preflight: CGPreflightScreenCaptureAccess(), tcc: preflight(),
                                             requestedBefore: requestedBefore)
    }
}
