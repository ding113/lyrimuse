import AppKit
import Combine
import CoreAudio
import Foundation
import LyrimuseCore
import os

/// 读播放器此刻放出的声音的那一条 tap,两类消费者共用(同一个播放器不建第二条):
/// - 灵动岛音浪「跟随音乐跳动」(`AppSettings.notchEqualizerFollowsAudio`):开关开着、而且有一扇灵动岛的音浪此刻在播、
///   在窗口里(`EqualizerBarsNSView` 来登记)时要 5 段电平;
/// - 歌词窗口动态背景「随音乐律动」(`AppSettings.lyricsWindowBackgroundFollowsMusic`):开关开着、窗口看得见、动态背景开着、
///   正在播放时(`StageBackdropView` 来登记)要低频脉冲(`BassPulseDetector`),结果带主机时刻写进 `pulseTimeline`,
///   背景每帧按「显示时刻 − 输出延迟」去取。有背景在要时按结果的节奏每秒读 120 次,只有音浪时 30 次。
///
/// 读的是此刻那个播放器的进程(`ProcessAudioTap`,macOS 14.2+);换了播放器就换 tap,没人要了过几秒拆掉。
/// 读不到(没授权、播放器不在本机出声、系统太旧)时各音浪照旧走歌词时间轴那套(`EqualizerBarCurve`),判据在
/// `RealAudioLevelGate`;背景不跳。只读频段能量,采样不出内存、不写盘、不进日志。见 05 章决策 146、
/// docs/research/lyrics-rewrite/12-backdrop-audio-pulse.md。
@MainActor
final class RealAudioMeter: ObservableObject {
    static let shared = RealAudioMeter()

    private static let logger = Logger(subsystem: "io.github.ding113.cantilena", category: "real-audio")

    /// 系统支不支持进程级 tap。
    static var isSupported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    /// 播放器在出声、却一直只读到静音:多半没给「仅系统录音」授权。设置页据此提示。
    @Published private(set) var likelyDenied = false
    /// 此刻音浪是不是跟着真实音频在跳。
    private(set) var isLive = false
    private(set) var lastLevels: [Double] = []

    private struct WeakBars { weak var view: EqualizerBarsNSView? }
    private var listeners: [ObjectIdentifier: WeakBars] = [:]
    private struct WeakBackdrop { weak var view: StageBackdropView? }
    private var pulseListeners: [ObjectIdentifier: WeakBackdrop] = [:]
    private var bundleTimer: Timer?
    private var wantedBundleID: String?
    private var settingsSubscription: AnyCancellable?
    private var pulseSettingSubscription: AnyCancellable?
    private let engine: RealAudioEngine
    /// 低频脉冲的时间线:分析队列写,背景视图在主线程每帧读(加锁,不经主队列转一手)。输出延迟也挂在它上面。
    let pulseTimeline = BassPulseTimeline()

    private init() {
        engine = RealAudioEngine(pulseTimeline: pulseTimeline)
        engine.onUpdate = { [weak self] update in
            DispatchQueue.main.async { self?.receive(update) }
        }
        // 开关从关拨到开的那一下就去要授权(没在播也弹),别等到下一次播放才突然弹框。
        settingsSubscription = AppSettings.shared.$notchEqualizerFollowsAudio
            .removeDuplicates().dropFirst()
            .sink { [weak self] on in
                guard let self else { return }
                if on { self.engine.primeAuthorization() } else if !AppSettings.shared.lyricsWindowBackgroundFollowsMusic { self.likelyDenied = false }
                self.refreshDemand(followsAudio: on)
            }
        // 背景那个开关同理:拨开的那一下要授权(窗口没开、没在播也弹),之后窗口看得见、在播时背景自己来登记。
        pulseSettingSubscription = AppSettings.shared.$lyricsWindowBackgroundFollowsMusic
            .removeDuplicates().dropFirst()
            .sink { [weak self] on in
                guard let self else { return }
                if on {
                    self.engine.primeAuthorization()
                } else if !AppSettings.shared.notchEqualizerFollowsAudio {
                    self.likelyDenied = false
                }
            }
    }

    /// 设置页「系统录音权限」那一行在 TCC 的 SPI 不可用时用:建一个全局 tap 读一下,系统这时弹授权框。
    func requestAuthorization() {
        engine.primeAuthorization()
    }

    /// 一扇音浪要不要真实电平。音浪在播、在窗口里、开关开着时登记,否则撤销。
    func setListening(_ view: EqualizerBarsNSView, _ listening: Bool) {
        let key = ObjectIdentifier(view)
        if listening {
            listeners[key] = WeakBars(view: view)
            if isLive { view.realAudioModeChanged(live: true) }
        } else {
            listeners[key] = nil
        }
        refreshDemand()
    }

    /// 一个歌词窗口背景要不要低频脉冲。背景自己判断(开关开着、看得见、动态背景开着、在播、没开减弱动态效果)后来登记或撤销。
    func setPulseListening(_ view: StageBackdropView, _ listening: Bool) {
        let key = ObjectIdentifier(view)
        guard (pulseListeners[key] != nil) != listening else { return }
        pulseListeners[key] = listening ? WeakBackdrop(view: view) : nil
        refreshDemand()
    }

    /// 背景每帧要减掉的输出延迟(秒):tap 拿到的是送往输出设备之前的声音。
    var pulseOutputLatency: Double { pulseTimeline.outputLatency }

    /// `followsAudio` 给了就用它(设置订阅里 @Published 还没写进去),没给就现读设置。
    private func refreshDemand(followsAudio: Bool? = nil) {
        listeners = listeners.filter { $0.value.view != nil }
        pulseListeners = pulseListeners.filter { $0.value.view != nil }
        let follows = followsAudio ?? AppSettings.shared.notchEqualizerFollowsAudio
        let levelsWanted = follows && Self.isSupported && !listeners.isEmpty
        let pulseWanted = Self.isSupported && !pulseListeners.isEmpty
        engine.setDemand(levels: levelsWanted, pulse: pulseWanted)
        let wanted = levelsWanted || pulseWanted
        if wanted {
            if bundleTimer == nil {
                // 换播放器不一定伴随暂停 / 换行(两个播放器先后在放),定时看一眼此刻是谁在放。
                let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.syncBundle() }
                }
                timer.tolerance = 0.5
                RunLoop.main.add(timer, forMode: .common)
                bundleTimer = timer
            }
            syncBundle()
        } else {
            bundleTimer?.invalidate()
            bundleTimer = nil
            wantedBundleID = nil
            engine.want(bundleID: nil)
        }
    }

    private func syncBundle() {
        let id = LocalPlaybackSource.shared.lastResolvedBundleID ?? ""
        guard id != wantedBundleID else { return }
        wantedBundleID = id
        engine.want(bundleID: id)
    }

    private func receive(_ update: RealAudioEngine.Update) {
        if update.likelyDenied != likelyDenied { likelyDenied = update.likelyDenied }
        if update.live != isLive {
            isLive = update.live
            Self.logger.info("real-audio: live=\(update.live, privacy: .public) bundle=\(self.wantedBundleID ?? "", privacy: .public)")
            for entry in listeners.values { entry.view?.realAudioModeChanged(live: update.live) }
        }
        guard update.live, let levels = update.levels else { return }
        lastLevels = levels
        for entry in listeners.values { entry.view?.applyRealLevels(levels) }
    }

    /// `debug/state` 里的那一段。
    var debugState: [String: Any] {
        ["enabled": AppSettings.shared.notchEqualizerFollowsAudio, "supported": Self.isSupported,
         "listeners": listeners.values.filter { $0.view != nil }.count, "bundle": wantedBundleID ?? "",
         "pulseEnabled": AppSettings.shared.lyricsWindowBackgroundFollowsMusic,
         "pulseListeners": pulseListeners.values.filter { $0.view != nil }.count,
         "live": isLive, "likelyDenied": likelyDenied,
         "levels": lastLevels.map { ($0 * 1000).rounded() / 1000 },
         "engine": engine.debugState()]
    }
}

/// tap 的建拆和逐帧分析,全在自己那条串行队列上做(建 tap、建聚合设备要几十毫秒,不能放主线程)。
/// 有 tap 时每秒分析 30 次(有背景要脉冲时 120 次),没有 tap 时每 2 秒看一次要读的播放器出现了没有;没人要了 `stopGrace` 秒后拆掉。
/// 音浪的电平、背景的脉冲各在有人要时才算。
private final class RealAudioEngine: @unchecked Sendable {
    struct Update: Sendable {
        var live: Bool
        var likelyDenied: Bool
        /// 已按条子顺序排好、已抬上地板的 5 个高度比例;不在跟随时 nil。
        var levels: [Double]?
    }

    /// 两类消费者此刻各要不要。
    struct Demand: Equatable {
        var levels = false
        var pulse = false
    }

    private static let logger = Logger(subsystem: "io.github.ding113.cantilena", category: "real-audio")
    private static let levelsInterval: Double = 1.0 / 30
    /// 有背景在要脉冲时按结果的节奏(120 份 / 秒)去读:30 次 / 秒的话新采样平均要多等 17 ms 才分析,内建扬声器那种
    /// 十几毫秒的输出延迟盖不住,这几毫秒直接就是画面晚于声音的量。
    private static let pulseInterval: Double = 1.0 / 120
    private static let idleInterval: Double = 2
    /// 暂停、窗口暂时不在时不马上拆:几秒内又要的话接着用,不来回建。
    private static let stopGrace: Double = 3
    /// 开开关时建一个全局 tap 去触发授权框,读这么久就拆。
    private static let primeSeconds: Double = 1.5

    var onUpdate: (@Sendable (Update) -> Void)?

    private let queue = DispatchQueue(label: "lyrimuse.real-audio", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var timerInterval: Double = 0
    /// 要读的播放器;nil = 没人要,空串 = 有人要但此刻没识别出播放器。
    private var bundleID: String?
    private var stopGeneration = 0
    private var tap: AnyObject?
    private var analyzer: RealAudioSpectrum.Analyzer?
    private var follower = RealAudioBandFollower()
    private var delay = RealAudioDelayLine()
    private var gate = RealAudioLevelGate()
    private var lastCallbacks = 0
    private var lastHeard = 0
    private var lastAnalysisAt: Double?
    private var nextRetargetAt: Double = 0
    private var latency: Double = 0
    private var playerOutputting = false
    private var lastSent: (live: Bool, denied: Bool)?
    private var primeTap: AnyObject?
    private var tapTargets: [AudioObjectID] = []
    /// tap 着的进程,`debug/state` 用:「bundle id pid」。
    private var tapProcesses: [String] = []
    private var demand = Demand()
    private let pulseTimeline: BassPulseTimeline
    private var pulseDetector: BassPulseDetector?
    /// 下一个要交给检测器的采样的累计帧号。
    private var pulseCursor: Int64 = 0
    private var pulseReports = 0
    private var pulseLast = 0.0
    /// 最近一块采样的时刻取自 IO 回调的 mHostTime(否则按到达时刻往回推),以及那一块晚到了多少毫秒,`debug/state` 用。
    private var pulseHostTimed = false
    private var pulseArrivalLagMs = 0.0

    init(pulseTimeline: BassPulseTimeline) {
        self.pulseTimeline = pulseTimeline
    }

    private var analysisInterval: Double { demand.pulse ? Self.pulseInterval : Self.levelsInterval }

    func want(bundleID: String?) {
        queue.async { self.apply(bundleID: bundleID) }
    }

    func setDemand(levels: Bool, pulse: Bool) {
        queue.async {
            let next = Demand(levels: levels, pulse: pulse)
            guard next != self.demand else { return }
            let pulseStarted = next.pulse && !self.demand.pulse
            self.demand = next
            if pulseStarted { self.restartPulse() }
            if self.tap != nil { self.schedule(interval: self.analysisInterval, immediately: false) }
        }
    }

    /// 背景刚开始要脉冲:检测器从头来,从此刻的新采样读起(环里更早的那些不补)。
    private func restartPulse() {
        pulseDetector?.reset()
        if #available(macOS 14.2, *), let tap = tap as? ProcessAudioTap { pulseCursor = tap.framesWritten }
    }

    func primeAuthorization() {
        queue.async {
            guard #available(macOS 14.2, *), self.tap == nil, self.primeTap == nil else { return }
            self.primeTap = ProcessAudioTap(processObjects: [], label: "permission")
            self.queue.asyncAfter(deadline: .now() + Self.primeSeconds) { self.primeTapStop() }
        }
    }

    func debugState() -> [String: Any] {
        queue.sync {
            ["tap": tap != nil, "targets": tapTargets.count, "processes": tapProcesses, "latencyMs": Int((latency * 1000).rounded()),
             "everHeard": gate.everHeard, "playerOutputting": playerOutputting, "callbacks": lastCallbacks,
             "wantsLevels": demand.levels, "wantsPulse": demand.pulse, "analysisHz": tap == nil ? 0 : Int((1 / analysisInterval).rounded()),
             "pulse": ["reports": pulseReports, "last": (pulseLast * 1000).rounded() / 1000,
                       "sampleRate": pulseDetector?.sampleRate ?? 0, "fft": [pulseDetector?.fastLength ?? 0, pulseDetector?.preciseLength ?? 0],
                       "bassDB": ((pulseDetector?.diagnostics.bassDB ?? -120) * 10).rounded() / 10,
                       "hostTimed": pulseHostTimed, "arrivalLagMs": (pulseArrivalLagMs * 10).rounded() / 10] as [String: Any]]
        }
    }

    private func apply(bundleID newValue: String?) {
        if let newValue {
            stopGeneration += 1
            if newValue != bundleID {
                bundleID = newValue
                teardownTap()
                nextRetargetAt = 0
            }
            schedule(interval: tap == nil ? Self.idleInterval : analysisInterval, immediately: true)
        } else {
            guard bundleID != nil else { return }
            stopGeneration += 1
            let generation = stopGeneration
            queue.asyncAfter(deadline: .now() + Self.stopGrace) {
                guard generation == self.stopGeneration else { return }
                self.bundleID = nil
                self.teardownTap()
                self.timer?.cancel()
                self.timer = nil
                self.timerInterval = 0
                self.send(live: false, denied: false, levels: nil)
            }
        }
    }

    private func schedule(interval: Double, immediately: Bool) {
        if timer == nil {
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.setEventHandler { [weak self] in self?.tick() }
            timer = t
            t.schedule(deadline: .now() + (immediately ? 0 : interval), repeating: interval, leeway: Self.leeway(interval))
            timerInterval = interval
            t.resume()
        } else if interval != timerInterval {
            timer?.schedule(deadline: .now() + (immediately ? 0 : interval), repeating: interval, leeway: Self.leeway(interval))
            timerInterval = interval
        }
    }

    /// 定时器允许的误差:最多 5 ms,不超过间隔的四分之一(120 次 / 秒时 2 ms,不然省下的那几毫秒又被吃掉)。
    private static func leeway(_ interval: Double) -> DispatchTimeInterval {
        .microseconds(Int(min(5000, max(500, interval * 250_000))))
    }

    private func teardownTap() {
        if #available(macOS 14.2, *) { (tap as? ProcessAudioTap)?.stop() }
        tap = nil
        tapTargets = []
        tapProcesses = []
        analyzer = nil
        gate.tapStopped()
        follower.reset()
        delay.removeAll()
        lastCallbacks = 0
        lastHeard = 0
        lastAnalysisAt = nil
        pulseDetector = nil
        pulseCursor = 0
    }

    private func tick() {
        guard #available(macOS 14.2, *), let bundleID else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now >= nextRetargetAt {
            nextRetargetAt = now + Self.idleInterval
            retarget(bundleID: bundleID, now: now)
        }
        guard let tap = tap as? ProcessAudioTap, let analyzer else {
            send(live: false, denied: gate.likelyDenied(now: now, playerOutputting: playerOutputting), levels: nil)
            return
        }
        let snap = tap.snapshot(last: RealAudioSpectrum.fftSize)
        if snap.callbacks > lastCallbacks {
            let heard = snap.heardCallbacks > lastHeard
            lastCallbacks = snap.callbacks
            lastHeard = snap.heardCallbacks
            gate.noteCallbacks(at: now, heard: heard)
            if demand.levels {
                let dt = lastAnalysisAt.map { now - $0 } ?? analysisInterval
                lastAnalysisAt = now
                let levels = follower.update(powers: analyzer.bandPowers(snap.samples), dt: dt)
                delay.push(time: now, levels: RealAudioSpectrum.barBand.map { RealAudioSpectrum.barLevel(levels[$0]) })
            }
        }
        if demand.pulse { analyzePulse(tap) }
        let live = gate.isLive(now: now)
        let denied = gate.likelyDenied(now: now, playerOutputting: playerOutputting)
        send(live: live, denied: denied, levels: live && demand.levels ? delay.pop(now: now, delay: latency) : nil)
    }

    /// 背景的低频脉冲:把上次读到之后的新采样交给检测器,结果按采样的主机时刻写进时间线(不在这里减输出延迟)。
    /// 时刻取 IO 回调的 mHostTime;它无效、或跟到达时刻差出半秒以上时,按到达时刻往回推这一块的时长。
    @available(macOS 14.2, *)
    private func analyzePulse(_ tap: ProcessAudioTap) {
        guard let detector = pulseDetector else { return }
        let chunk = tap.samples(from: pulseCursor)
        guard !chunk.samples.isEmpty else { return }
        pulseCursor = chunk.startFrame + Int64(chunk.samples.count)
        let reports = detector.process(chunk.samples, startFrame: chunk.startFrame)
        guard !reports.isEmpty else { return }
        let rate = tap.sampleRate
        let arrival = BassPulseHostClock.seconds(chunk.anchorArrival)
        let stated = BassPulseHostClock.seconds(chunk.anchorHostTime)
        let hostTimed = chunk.anchorHostTime != 0 && abs(arrival - stated) < 0.5
        let anchor = hostTimed ? stated : arrival - Double(chunk.anchorFrames) / rate
        pulseTimeline.append(reports.map {
            BassPulseTimeline.Entry(time: anchor + Double($0.frame - chunk.anchorFrame) / rate, response: $0.response)
        })
        pulseReports += reports.count
        pulseLast = reports.last?.response ?? 0
        pulseHostTimed = hostTimed
        pulseArrivalLagMs = hostTimed ? (arrival - stated) * 1000 : 0
    }

    @available(macOS 14.2, *)
    private func retarget(bundleID: String, now: Double) {
        let rows = ProcessAudioOutput.tapTargets(bundleID: bundleID)
        let targets = rows.map(\.object)
        playerOutputting = rows.contains(where: \.outputting)
        latency = ProcessAudioOutput.defaultOutputLatencySeconds()
        pulseTimeline.outputLatency = latency
        guard ProcessAudioOutput.needsRetap(targets: targets, tapped: tapTargets, tapOutputUID: (tap as? ProcessAudioTap)?.outputDeviceUID,
                                            outputUID: ProcessAudioTap.defaultOutputDeviceUID()) else { return }
        teardownTap()
        guard !targets.isEmpty else {
            schedule(interval: Self.idleInterval, immediately: false)
            return
        }
        primeTapStop()
        guard let created = ProcessAudioTap(processObjects: targets, label: "notch-equalizer"),
              let analyzer = RealAudioSpectrum.Analyzer(sampleRate: created.sampleRate) else {
            schedule(interval: Self.idleInterval, immediately: false)
            return
        }
        tap = created
        tapTargets = targets
        tapProcesses = rows.map { "\($0.bundleID) \($0.pid)" }
        self.analyzer = analyzer
        pulseDetector = BassPulseDetector(sampleRate: created.sampleRate)
        pulseCursor = 0
        gate.tapStarted(at: now)
        Self.logger.info("real-audio: tap bundle=\(bundleID, privacy: .public) processes=\(targets.count, privacy: .public) latencyMs=\(Int(self.latency * 1000), privacy: .public) pulse=\(self.demand.pulse, privacy: .public)")
        schedule(interval: analysisInterval, immediately: false)
    }

    private func primeTapStop() {
        if #available(macOS 14.2, *) { (primeTap as? ProcessAudioTap)?.stop() }
        primeTap = nil
    }

    private func send(live: Bool, denied: Bool, levels: [Double]?) {
        let changed = lastSent.map { $0.live != live || $0.denied != denied } ?? true
        guard changed || levels != nil else { return }
        lastSent = (live, denied)
        onUpdate?(Update(live: live, likelyDenied: denied, levels: levels))
    }
}
