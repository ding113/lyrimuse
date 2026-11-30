import AppKit
import CoreGraphics
import LyrimuseCore
import os
import ScreenCaptureKit

/// `debug/window-capture?window=<标识>&name=<文件名>`:用 ScreenCaptureKit 截 Lyrimuse 自己的一扇窗(歌词窗口 `lyrics-window`、
/// 调试舞台窗 `lyrics-stage-window`),是窗口服务器真合成出来的样子(Metal 动态背景、加亮合成、模糊都在里面),
/// `cacheDisplay` 截不进的那几样也截得到。只截这一扇窗自己(`desktopIndependentWindow`),压在墙纸后面、被别的窗口挡住也照样截,
/// 不挪动、不遮挡用户的任何窗口。
///
/// 输出 `<调试目录>/window-capture/<name>.png`;失败写同名 `.json`(`error`)。要屏幕录制权限:没授权时不请求(那是
/// `debug/stage-capture` 的事),只记一句。
@MainActor
enum StageWindowCapture {
    private static let logger = Logger(subsystem: "io.github.ding113.cantilena", category: "lyrics-stage")

    /// `window` 由调用方按 `debug/snapshot` 同一套名字解析好(`DebugDeepLinks.window(named:)`);`label` 只用来记日志、当默认文件名。
    static func capture(window resolved: NSWindow?, label identifier: String, name: String, outputDir: URL) {
        let base = name.isEmpty ? identifier : name
        func fail(_ reason: String) {
            logger.notice("debug window capture failed window=\(identifier, privacy: .public) reason=\(reason, privacy: .public)")
            if let data = SafeSerialization.jsonData(["error": reason], options: [.prettyPrinted]) {
                _ = FileIO.createDirectory(outputDir)
                _ = FileIO.write(data, to: outputDir.appendingPathComponent("\(base).json"))
            }
        }
        guard let window = resolved, window.isVisible else { return fail("window not open") }
        // 预检只当参考:授权之后没重启过的进程预检照旧报没有,ScreenCaptureKit 本身其实能用。真没授权时下面那一步会报错。
        let preflight = CGPreflightScreenCaptureAccess()
        let windowID = CGWindowID(window.windowNumber)
        let scale = window.backingScaleFactor
        let size = window.frame.size
        Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let target = content.windows.first(where: { $0.windowID == windowID }) else {
                    return fail("window not shareable")
                }
                let filter = SCContentFilter(desktopIndependentWindow: target)
                let config = SCStreamConfiguration()
                config.width = Int((size.width * scale).rounded())
                config.height = Int((size.height * scale).rounded())
                config.showsCursor = false
                config.ignoreShadowsSingleWindow = true
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                let png = outputDir.appendingPathComponent("\(base).png")
                StageOffscreen.writePNG(image, to: png)
                logger.notice("debug window capture window=\(identifier, privacy: .public) png=\(png.path, privacy: .public) px=\(image.width, privacy: .public)x\(image.height, privacy: .public)")
            } catch {
                fail("capture error: \(error.localizedDescription) preflight=\(preflight)")
            }
        }
    }
}
