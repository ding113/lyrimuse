import AppKit
import Combine
import CoreMedia
import CoreVideo
import LyrimuseCore
import os
import ScreenCaptureKit

/// 悬浮歌词「随背景自动调整」的取样器:用 ScreenCaptureKit 低帧率流读悬浮歌词背后那一块屏幕,缩成每格约半个字宽的亮度网格
/// (默认面板 64 × 25 格)交给场景(`StageOverlayScene.setBackdropGrid`),场景按最近几句字占过的地方算读数、定阴影倍数。
///
/// **隐私**:只读悬浮歌词那一块(`sourceRect` = 面板框),输出就是几十 × 十几像素;像素在采样队列上换成亮度网格后当场还给
/// 系统,网格只在内存里(场景留最近一张,停止取样时丢掉),不写盘、不出进程、不进日志(日志只记启停和出错)。
///
/// **为什么是流不是截图**(`SCStream` 而不是 `SCScreenshotManager`):
/// - 截图每次都要建一次采集、各取一次可分享内容,一秒两次开销和延迟都更大;流建一次,窗口服务器在 GPU 上缩到几十像素,
///   画面不变时一帧都不送(静止的桌面上零开销)。
/// - 菜单栏的录屏指示:流跑着时一直亮、停了就灭,看得懂;截图一秒两次会让它一闪一闪。
///
/// **只排除悬浮歌词自己那扇窗**(不是整个 App):要不然读到的是自己的字和阴影;歌词窗口、设置窗口在它背后时,背后就是它们。
///
/// **节奏**(`StageBackdropCadence`):平时最小帧间隔 0.5s;挪了窗、换了屏、前台 App 或桌面空间变了时 0.1s 撑 0.6s(立刻补一次);
/// 读数一直差不多时放到 1s、2s。**什么时候停**(`StageBackdropSampling.stopReason`):关掉、没授权、锁屏 / 熄屏 / 屏保、
/// 悬浮歌词不在屏上、没有歌词(状态句)、调试入口在喂假读数。「截屏时隐藏」开着时照样取样:那时悬浮歌词本来就不进任何截图
/// (`sharingType = .none`,可分享内容里没有它),不用排除。
@MainActor
final class FloatingLyricsBackdropSampler {
    private static let logger = Logger(subsystem: "io.github.ding113.cantilena", category: "floating-lyrics")

    /// 取样器在跑的那扇悬浮歌词。控制器建 / 拆面板时换。
    private weak var panel: LyricsStageOverlayPanel?
    private var conditions = StageBackdropSampling.Conditions(enabled: false, permissionGranted: false, overlayOnScreen: false,
                                                              hasLyrics: false)
    private(set) var stopReason: StageBackdropSampling.StopReason? = .disabled
    private var cadence = StageBackdropCadence()
    private var stream: SCStream?
    private var output: BackdropStreamOutput?
    private var streamGeometry: CaptureGeometry?
    private var streamInterval: Double = 0
    /// 一次异步的开 / 关 / 改配置还没回来:这期间又有变化,回来后再对一次账。
    private var busy = false
    private var needsReconcile = false
    private var failures = 0
    private var waitingForWindow = 0
    private var retryAt: CFTimeInterval = 0
    private var lastError: String?
    private var retryTimer: Timer?
    private var burstTimer: Timer?
    private var holdTimer: Timer?
    private(set) var framesReceived = 0
    private var lastFrameAt: CFTimeInterval?
    private var startedAt: CFTimeInterval?
    /// `debug/overlay-backdrop` 喂的假读数。
    private(set) var fakeReading: StageReadability.BackdropReading?
    /// `debug/overlay-backdrop?windows=`:真取样只读这几扇窗(自己开的背景窗),不读用户的窗口。
    private(set) var debugWindows: [CGWindowID]?
    private var observers: [NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []
    private var started = false

    /// 控制器启动时调一次:听锁屏 / 熄屏、屏保、前台 App、桌面空间、授权变化。
    func start() {
        guard !started else { return }
        started = true
        ScreenVisibility.shared.$isHidden.removeDuplicates().sink { [weak self] hidden in
            guard let self else { return }
            self.conditions.screenHidden = hidden
            if !hidden { self.trigger() }
            self.reconcile()
        }.store(in: &cancellables)
        ScreenRecordingPermission.shared.$status.map(\.isGranted).removeDuplicates().sink { [weak self] granted in
            guard let self else { return }
            self.conditions.permissionGranted = granted
            if granted { self.failures = 0 }
            self.reconcile()
        }.store(in: &cancellables)
        // 屏保两个通知在 DistributedNotificationCenter(同锁屏那两个)。
        let distributed = DistributedNotificationCenter.default()
        for (name, running) in [("com.apple.screensaver.didstart", true), ("com.apple.screensaver.didstop", false)] {
            observers.append(distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.conditions.screenSaverRunning = running
                    if !running { self.trigger() }
                    self.reconcile()
                }
            })
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.backdropMayHaveChanged() }
            })
        }
        // 用户可能在系统设置里改了授权:回到本 App 时重读。
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated { ScreenRecordingPermission.shared.refresh() }
        })
        ScreenRecordingPermission.shared.refresh()
        conditions.permissionGranted = ScreenRecordingPermission.shared.isGranted
    }

    // MARK: - 控制器喂进来的状态

    /// 换了面板(新建、拆掉)。新面板先接上假读数(有的话)。
    func attach(_ panel: LyricsStageOverlayPanel?) {
        guard panel !== self.panel else { return }
        self.panel = panel
        if let panel, let fakeReading { panel.applyBackdropReading(fakeReading) }
        if panel != nil { trigger() }
        reconcile()
    }

    func update(enabled: Bool, overlayOnScreen: Bool, hasLyrics: Bool) {
        var c = conditions
        c.enabled = enabled
        c.overlayOnScreen = overlayOnScreen
        c.hasLyrics = hasLyrics
        guard c != conditions else { return }
        let resumed = (conditions.overlayOnScreen != c.overlayOnScreen && c.overlayOnScreen) || (!conditions.hasLyrics && c.hasLyrics)
        conditions = c
        if resumed { trigger() }
        reconcile()
    }

    /// 面板挪了、改了大小、换了屏:立刻按新的位置补一张。
    func geometryChanged() {
        trigger()
        reconcile()
    }

    /// 前台 App、桌面空间变了:背后的东西多半换了,立刻补一张。
    private func backdropMayHaveChanged() {
        guard stream != nil else { return }
        trigger()
        reconcile()
    }

    private func trigger() {
        cadence.trigger(now: CACurrentMediaTime())
        burstTimer?.invalidate()
        // 撑完那一阵把帧间隔放回去。
        let t = Timer(timeInterval: cadence.burstSeconds + 0.05, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        RunLoop.main.add(t, forMode: .common)
        burstTimer = t
    }

    // MARK: - 假读数(调试)

    /// `debug/overlay-backdrop`:喂一个假读数(真取样让开,阴影照真机那条路缓过去);nil = 撤掉,回到真取样。
    func setFakeReading(_ reading: StageReadability.BackdropReading?) {
        guard reading != nil || fakeReading != nil else { return }
        fakeReading = reading
        conditions.fakeReading = reading != nil
        panel?.applyBackdropReading(reading)
        if reading == nil { trigger() }
        reconcile()
    }

    /// 真取样只读这几扇窗(nil = 正常:整块屏幕只排除悬浮歌词自己)。换了就整条流重开。
    func setDebugWindows(_ ids: [CGWindowID]?) {
        guard ids != debugWindows else { return }
        debugWindows = ids
        restart()
    }

    /// 过滤器要重建(换了只读哪几扇窗、「截屏时隐藏」改了悬浮歌词进不进可分享内容):整条流重开。
    func restart() {
        if stream != nil {
            busy = true
            Task { @MainActor in
                defer { finishAsync() }
                await tearDown()
            }
        }
        trigger()
        reconcile()
    }

    /// 取样用的过滤器:正常时整块显示器只排除悬浮歌词自己那扇窗(「截屏时隐藏」开着时它本来就不在可分享内容里,没什么可排除);
    /// 调试时只要点名的那几扇(悬浮歌词不在里面,自然也排除了)。
    private func filter(display: SCDisplay, overlay: SCWindow?, content: SCShareableContent) -> SCContentFilter {
        if let ids = debugWindows {
            return SCContentFilter(display: display, including: content.windows.filter { ids.contains($0.windowID) })
        }
        return SCContentFilter(display: display, excludingWindows: overlay.map { [$0] } ?? [])
    }

    // MARK: - 对账:该跑就跑、该停就停、位置变了就改

    private func reconcile() {
        guard started else { return }
        if busy {
            needsReconcile = true
            return
        }
        let reason = StageBackdropSampling.stopReason(conditions)
        let previous = stopReason
        stopReason = reason
        if let reason {
            if stream != nil { stop(reason: reason) }
            if reason != previous { applyStopped(reason) }
            return
        }
        holdTimer?.invalidate()
        holdTimer = nil
        guard let panel, panel.isVisible, let geometry = CaptureGeometry(panel: panel) else { return }
        let now = CACurrentMediaTime()
        let interval = cadence.interval(now: now)
        if stream == nil {
            guard now >= retryAt else { scheduleRetry(at: retryAt); return }
            begin(geometry: geometry, interval: interval)
        } else if geometry != streamGeometry || interval != streamInterval {
            reconfigure(geometry: geometry, interval: interval)
        }
    }

    /// 停下来以后阴影怎么办:还会回来的(换歌、暂停藏起来、锁屏)留着最后的强度,状态句挂太久再缓回固定强度;
    /// 不会再有读数的(关掉、没权限、「截屏时隐藏」)缓回固定强度。网格一律丢掉。
    private func applyStopped(_ reason: StageBackdropSampling.StopReason) {
        guard reason != .fakeReading else { return }
        let hold = StageBackdropSampling.holdsLastShadow(reason)
        panel?.releaseBackdrop(neutral: !hold)
        holdTimer?.invalidate()
        holdTimer = nil
        if reason == .noLyrics {
            let t = Timer(timeInterval: StageBackdropSampling.noLyricsHoldSeconds, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.stopReason == .noLyrics else { return }
                    self.panel?.releaseBackdrop(neutral: true)
                }
            }
            RunLoop.main.add(t, forMode: .common)
            holdTimer = t
        }
    }

    private func scheduleRetry(at time: CFTimeInterval) {
        guard retryTimer == nil else { return }
        let t = Timer(timeInterval: max(0.2, time - CACurrentMediaTime()), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.retryTimer = nil
                self?.reconcile()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        retryTimer = t
    }

    private func noteFailure(_ message: String) {
        failures += 1
        lastError = message
        // 2s、10s、30s、2 分钟往后退,别一直撞。
        let backoff = [2.0, 10, 30, 120][min(failures - 1, 3)]
        retryAt = CACurrentMediaTime() + backoff
        Self.logger.notice("floating-lyrics backdrop: capture failed (\(message, privacy: .public)), retry in \(Int(backoff), privacy: .public)s")
        scheduleRetry(at: retryAt)
    }

    private func begin(geometry: CaptureGeometry, interval: Double) {
        busy = true
        Task { @MainActor in
            defer { finishAsync() }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == geometry.displayID }) else {
                    return noteFailure("display not shareable")
                }
                // 悬浮歌词自己那扇窗必须排除掉(要不然读到的是自己的字和阴影);刚建好的窗还没出现在可分享内容里时
                // 过 0.3s 再来(不算失败,最多等 10 次)。「截屏时隐藏」开着时它压根不在可分享内容里,也就不用排除。
                let overlay = content.windows.first(where: { $0.windowID == geometry.windowID })
                if overlay == nil, geometry.overlayShareable, debugWindows == nil {
                    waitingForWindow += 1
                    if waitingForWindow <= 10 {
                        retryAt = CACurrentMediaTime() + 0.3
                        return scheduleRetry(at: retryAt)
                    }
                    return noteFailure("overlay window not shareable")
                }
                waitingForWindow = 0
                guard StageBackdropSampling.stopReason(conditions) == nil else { return }
                let output = BackdropStreamOutput { [weak self] grid in
                    MainActor.assumeIsolated { self?.received(grid) }
                } stopped: { [weak self] error in
                    MainActor.assumeIsolated { self?.streamStopped(error) }
                }
                let filter = filter(display: display, overlay: overlay, content: content)
                let stream = SCStream(filter: filter, configuration: Self.configuration(geometry, interval: interval), delegate: output)
                try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
                // 先记下再开:开起来那一刻送来的第一帧不能因为「还没记下」被丢掉(画面不动时不会再有第二帧)。
                self.stream = stream
                self.output = output
                streamGeometry = geometry
                streamInterval = interval
                do {
                    try await stream.startCapture()
                } catch {
                    self.stream = nil
                    self.output?.invalidate()
                    self.output = nil
                    streamGeometry = nil
                    streamInterval = 0
                    throw error
                }
                startedAt = CACurrentMediaTime()
                failures = 0
                lastError = nil
                Self.logger.notice("floating-lyrics backdrop: sampling started grid=\(geometry.gridWidth, privacy: .public)x\(geometry.gridHeight, privacy: .public)")
            } catch {
                if Self.isUserDeclined(error) { ScreenRecordingPermission.shared.refresh() }
                noteFailure(error.localizedDescription)
            }
        }
    }

    private func reconfigure(geometry: CaptureGeometry, interval: Double) {
        guard let stream else { return }
        busy = true
        let old = streamGeometry
        Task { @MainActor in
            defer { finishAsync() }
            do {
                if old?.displayID != geometry.displayID || old?.windowID != geometry.windowID
                    || old?.overlayShareable != geometry.overlayShareable {
                    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                    let overlay = content.windows.first(where: { $0.windowID == geometry.windowID })
                    guard let display = content.displays.first(where: { $0.displayID == geometry.displayID }),
                          overlay != nil || !geometry.overlayShareable || debugWindows != nil else {
                        // 新屏、新窗口还对不上:整条流重开。
                        await tearDown()
                        return noteFailure("display or overlay window changed")
                    }
                    try await stream.updateContentFilter(filter(display: display, overlay: overlay, content: content))
                }
                try await stream.updateConfiguration(Self.configuration(geometry, interval: interval))
                // 改完之前排着的旧位置那几帧不要。
                output?.acceptAfter(CMClockGetTime(CMClockGetHostTimeClock()))
                streamGeometry = geometry
                streamInterval = interval
            } catch {
                await tearDown()
                noteFailure(error.localizedDescription)
            }
        }
    }

    private func stop(reason: StageBackdropSampling.StopReason) {
        busy = true
        Task { @MainActor in
            defer { finishAsync() }
            await tearDown()
            Self.logger.notice("floating-lyrics backdrop: sampling stopped reason=\(reason.rawValue, privacy: .public)")
        }
    }

    private func tearDown() async {
        let stream = self.stream
        self.stream = nil
        output?.invalidate()
        output = nil
        streamGeometry = nil
        streamInterval = 0
        startedAt = nil
        if let stream { try? await stream.stopCapture() }
    }

    private func finishAsync() {
        busy = false
        if needsReconcile {
            needsReconcile = false
            reconcile()
        }
    }

    /// 流自己停了(授权被收回、显示器拔了……)。
    private func streamStopped(_ error: Error) {
        guard stream != nil else { return }
        stream = nil
        output?.invalidate()
        output = nil
        streamGeometry = nil
        if Self.isUserDeclined(error) { ScreenRecordingPermission.shared.refresh() }
        noteFailure(error.localizedDescription)
    }

    private static func isUserDeclined(_ error: Error) -> Bool {
        let e = error as NSError
        return e.domain == SCStreamErrorDomain && e.code == SCStreamError.Code.userDeclined.rawValue
    }

    // MARK: - 收帧

    private func received(_ grid: StageBackdropGrid) {
        guard stream != nil, stopReason == nil, let panel else { return }
        let now = CACurrentMediaTime()
        framesReceived += 1
        lastFrameAt = now
        panel.applyBackdropGrid(grid)
        let before = cadence.interval(now: now)
        cadence.frame(panel.host.overlayScene?.backdropReading, now: now)
        if cadence.interval(now: now) != before { reconcile() }
    }

    // MARK: - 配置

    /// 取哪一块、缩多大:面板在所在显示器里的框(显示器坐标,左上原点),网格每格约半个字宽。
    struct CaptureGeometry: Equatable {
        var displayID: CGDirectDisplayID
        var sourceRect: CGRect
        var gridWidth: Int
        var gridHeight: Int
        var windowID: CGWindowID
        /// 悬浮歌词进不进可分享内容(「截屏时隐藏」开着时不进,也就不用排除)。
        var overlayShareable: Bool

        @MainActor
        init?(panel: LyricsStageOverlayPanel) {
            let frame = panel.frame
            guard frame.width > 1, frame.height > 1, panel.windowNumber > 0,
                  let screen = panel.screen ?? NSScreen.screens.first(where: { $0.frame.intersects(frame) }),
                  let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let primary = NSScreen.screens.first else { return nil }
            displayID = CGDirectDisplayID(number.uint32Value)
            // AppKit 全局坐标(主屏左下原点、y 向上)→ Quartz 全局坐标(主屏左上原点、y 向下)→ 显示器自己的坐标。
            let quartz = CGRect(x: frame.minX, y: primary.frame.height - frame.maxY, width: frame.width, height: frame.height)
            let bounds = CGDisplayBounds(displayID)
            let local = quartz.offsetBy(dx: -bounds.minX, dy: -bounds.minY).intersection(CGRect(origin: .zero, size: bounds.size))
            guard !local.isNull, local.width > 1, local.height > 1 else { return nil }
            sourceRect = local.integral
            let cells = StageBackdropGrid.gridSize(panel: frame.size, fontSize: panel.fontSize)
            gridWidth = cells.width
            gridHeight = cells.height
            windowID = CGWindowID(panel.windowNumber)
            overlayShareable = panel.sharingType != .none
        }
    }

    private static func configuration(_ g: CaptureGeometry, interval: Double) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.sourceRect = g.sourceRect
        config.width = g.gridWidth
        config.height = g.gridHeight
        config.minimumFrameInterval = CMTime(seconds: interval, preferredTimescale: 600)
        config.queueDepth = 3
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.preservesAspectRatio = false
        config.capturesAudio = false
        return config
    }

    // MARK: - 调试

    var debugState: [String: Any] {
        let now = CACurrentMediaTime()
        var out: [String: Any] = [
            "running": stream != nil, "busy": busy, "stopReason": stopReason?.rawValue ?? NSNull(),
            "conditions": ["enabled": conditions.enabled, "permission": conditions.permissionGranted,
                           "overlayOnScreen": conditions.overlayOnScreen, "hasLyrics": conditions.hasLyrics,
                           "screenHidden": conditions.screenHidden, "screenSaver": conditions.screenSaverRunning,
                           "fake": conditions.fakeReading],
            "intervalSec": stream != nil ? streamInterval : NSNull(), "cadenceIntervalSec": cadence.interval(now: now),
            "stableFrames": cadence.stableFrames, "frames": framesReceived,
            "lastFrameAgoSec": lastFrameAt.map { now - $0 as Any } ?? NSNull(),
            "runningForSec": startedAt.map { now - $0 as Any } ?? NSNull(),
            "failures": failures, "lastError": lastError ?? NSNull(),
            "permission": ScreenRecordingPermission.shared.debugState,
            "debugWindows": debugWindows.map { $0.map { Int($0) } as Any } ?? NSNull(),
        ]
        if let g = streamGeometry {
            out["capture"] = ["display": Int(g.displayID), "sourceRect": [g.sourceRect.minX, g.sourceRect.minY, g.sourceRect.width,
                                                                          g.sourceRect.height].map { Double($0) },
                              "grid": [g.gridWidth, g.gridHeight], "excludedWindow": g.overlayShareable ? Int(g.windowID) as Any : NSNull()]
        }
        if let f = fakeReading {
            out["fakeReading"] = ["mean": f.meanLuminance, "std": f.luminanceStdDev, "bright": f.brightLuminance, "texture": f.texture]
        }
        return out
    }
}

/// 流的输出:在自己的队列上把 BGRA 小图换成亮度网格(像素当场还给系统),丢给主线程。
private final class BackdropStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "io.github.ding113.cantilena.overlay-backdrop", qos: .utility)
    private let lock = NSLock()
    private var onGrid: (@Sendable (StageBackdropGrid) -> Void)?
    private var onStop: (@Sendable (Error) -> Void)?
    private var minimumTime = CMTime.zero

    init(_ grid: @escaping @Sendable (StageBackdropGrid) -> Void, stopped: @escaping @Sendable (Error) -> Void) {
        onGrid = grid
        onStop = stopped
    }

    func acceptAfter(_ time: CMTime) {
        lock.withLock { minimumTime = time }
    }

    func invalidate() {
        lock.withLock {
            onGrid = nil
            onStop = nil
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        let (handler, minimum) = lock.withLock { (onGrid, minimumTime) }
        guard let handler else { return }
        // 只要「新的一帧」:画面没变(idle)、空白、暂停的都不算。
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if minimum.isValid, CMTimeCompare(sampleBuffer.presentationTimeStamp, minimum) < 0 { return }
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
              let base = CVPixelBufferGetBaseAddress(pixels) else { return }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixels)
        guard let grid = StageBackdropGrid.fromPixels(UnsafeRawBufferPointer(start: base, count: bytesPerRow * height),
                                                      width: width, height: height, bytesPerRow: bytesPerRow, order: .bgra) else { return }
        DispatchQueue.main.async { handler(grid) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let handler = lock.withLock { onStop }
        DispatchQueue.main.async { handler?(error) }
    }
}
