import Foundation

/// 「录屏与系统录音 › 仅系统录音」这项授权(TCC 服务 `kTCCServiceAudioCapture`)此刻的状态。
///
/// 进程级 tap(`ProcessAudioTap`)读播放器的声音要它:音频对齐校正歌词时间、灵动岛音浪跟随音乐跳动。
/// 没给授权时 tap 照样建得起来、回调照来,只是采样全是 0 —— 不查授权的话,界面只能从"播放器在出声却读到静音"去猜。
public enum SystemAudioCaptureAuthorization: Equatable, Sendable {
    case granted
    case denied
    /// 还没问过:点「请求权限」会弹系统授权框。
    case notDetermined
    /// 查不到(TCC 的符号拿不到,系统改了):界面退回"读到的是不是静音"那条旁证。
    case unknown
    /// 系统太旧(进程级 tap 要 macOS 14.2+)。
    case unsupported

    /// `TCCAccessPreflight` 的返回值:0 已授权、1 已拒绝、其余(实测是 2)没问过。
    public static func fromPreflight(_ value: Int) -> SystemAudioCaptureAuthorization {
        switch value {
        case 0: return .granted
        case 1: return .denied
        default: return .notDetermined
        }
    }
}

/// 系统没有公开 API 能查、能要「仅系统录音」授权。这里走 TCC.framework 的 SPI(`TCCAccessPreflight` /
/// `TCCAccessRequest`),跟 Apple 工程师的示例工程 AudioCap 同一做法;按名字运行时取符号,拿不到就是 `.unknown`,
/// 调用方退回"建一个全局 tap 触发授权框"(`RealAudioMeter.requestAuthorization`)。不上 App Store,私有 SPI 可以用。
public enum SystemAudioCaptureTCC {
    private static let service = "kTCCServiceAudioCapture" as CFString

    private typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias RequestFn = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    nonisolated(unsafe) private static let handle: UnsafeMutableRawPointer? =
        dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let preflightFn: PreflightFn? = handle
        .flatMap { dlsym($0, "TCCAccessPreflight") }
        .map { unsafeBitCast($0, to: PreflightFn.self) }
    private static let requestFn: RequestFn? = handle
        .flatMap { dlsym($0, "TCCAccessRequest") }
        .map { unsafeBitCast($0, to: RequestFn.self) }

    /// 查一次(一次到 tccd 的 XPC,很便宜,可以定时调)。
    public static func preflight() -> SystemAudioCaptureAuthorization {
        guard #available(macOS 14.2, *) else { return .unsupported }
        guard let fn = preflightFn else { return .unknown }
        return .fromPreflight(fn(service, nil))
    }

    /// 要授权:没问过时弹系统授权框;已经拒绝过的不再弹,直接回 false。
    /// 返回 false 表示 SPI 不可用、没发出请求(调用方自己退回别的办法)。`completion` 在任意线程回调。
    @discardableResult
    public static func request(_ completion: @escaping @Sendable (Bool) -> Void) -> Bool {
        guard #available(macOS 14.2, *), let fn = requestFn else { return false }
        fn(service, nil) { granted in completion(granted) }
        return true
    }
}
