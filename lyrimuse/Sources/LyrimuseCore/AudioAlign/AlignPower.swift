import Darwin
import Foundation
import IOKit.ps

/// 整首逐字对齐(决策 ②)要边播边分离一整首,只在接着电源、或用户在设置里允许用电池时做;低电量模式、过热时一律不做。
/// 实时校正(决策 ①)只算开头几个窗口,不受这条限制。
public enum AudioAlignPower {
    /// 此刻是不是接着电源。读不到(台式机没有电池信息时 IOKit 也会报 AC)返回 nil。
    public static func onACPower() -> Bool? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return nil }
        return type == kIOPSACPowerValue
    }

    /// 纯函数,selftest 覆盖。
    public static func allowsFullSong(onAC: Bool?, allowBattery: Bool, lowPowerMode: Bool, thermal: ProcessInfo.ThermalState) -> Bool {
        guard !lowPowerMode, thermal != .serious, thermal != .critical else { return false }
        return onAC ?? true || allowBattery
    }

    public static func allowsFullSongNow(allowBattery: Bool) -> Bool {
        allowsFullSong(onAC: onACPower(), allowBattery: allowBattery, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                       thermal: ProcessInfo.processInfo.thermalState)
    }
}

/// `AudioTimeStamp.mHostTime`(mach 绝对时间)→ 秒。
public enum AudioAlignHostClock {
    private static let ratio: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    public static func seconds(_ hostTime: UInt64) -> Double { Double(hostTime) * ratio }
    public static var nowHostTime: UInt64 { mach_absolute_time() }
}
