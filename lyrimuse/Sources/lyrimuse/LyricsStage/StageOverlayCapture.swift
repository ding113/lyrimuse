import AppKit
import CoreGraphics
import LyrimuseCore
import os
import ScreenCaptureKit

/// `debug/stage-capture`:用 ScreenCaptureKit 截悬浮歌词那一块,只合成悬浮歌词和指定的背景窗口(窗口号、App、桌面墙纸)——
/// 是窗口服务器真合成出来的样子,又不用挪动、遮挡用户的任何窗口。悬浮歌词自己摆到背景窗口上面去(`debug/stage-overlay-move`)。
///
/// 输出 `<调试目录>/stage-capture/<name>.png`,再按同一刻离屏画一份字的剪影,对齐到截图上算可读性(`StageReadability`,
/// 字形边缘对比度第 10 百分位,门槛 3.0),写同名 `.json`。
///
/// 要屏幕录制权限:没授权时只请求一次(系统弹一次框),之后只记日志、写一份带 `error` 的 json,不反复打扰。
@MainActor
enum StageOverlayCapture {
    private static let logger = Logger(subsystem: "io.github.ding113.cantilena", category: "lyrics-stage")
    static let askedKey = "debug:stageCaptureAskedPermission"

    static func capture(name: String, windowIDs: [Int], bundleIDs: [String], wallpaper: Bool, pad: Double, outputDir: URL) {
        let jsonURL = outputDir.appendingPathComponent("\(name).json")
        func fail(_ reason: String) {
            logger.notice("debug stage capture failed name=\(name, privacy: .public) reason=\(reason, privacy: .public)")
            if let data = SafeSerialization.jsonData(["error": reason], options: [.prettyPrinted]) {
                _ = FileIO.createDirectory(outputDir)
                _ = FileIO.write(data, to: jsonURL)
            }
        }
        guard let panel = FloatingLyricsController.shared.panel, panel.isVisible else { return fail("overlay not on screen") }
        guard CGPreflightScreenCaptureAccess() else {
            if !UserDefaults.standard.bool(forKey: askedKey) {
                UserDefaults.standard.set(true, forKey: askedKey)
                CGRequestScreenCaptureAccess()
                return fail("screen recording permission requested")
            }
            return fail("no screen recording permission")
        }
        let overlayID = CGWindowID(panel.windowNumber)
        let padding = CGFloat(pad)
        let panelFrame = panel.frame
        let region = panelFrame.insetBy(dx: -padding, dy: -padding)
        let scale = panel.backingScaleFactor
        // AppKit 全局坐标(主屏左下原点、y 向上)→ Quartz 全局坐标(主屏左上原点、y 向下)。
        let primaryHeight = NSScreen.screens.first?.frame.height ?? region.maxY
        let quartz = CGRect(x: region.minX, y: primaryHeight - region.maxY, width: region.width, height: region.height)
        // 字的剪影:同一刻、同尺寸离屏画一份,放到截图里面板所在的位置(四周 pad)。
        let mask: [UInt8]? = {
            guard let source = panel.host.source, let scene = panel.host.overlayScene else { return nil }
            let timeMs = panel.host.clock.smoothedMs + panel.host.currentCorrectionMs
            return StageOffscreen.overlayMask(document: source.document, timeMs: timeMs, size: panelFrame.size, scale: scale,
                                              params: scene.params, anchor: scene.anchor)
        }()
        let panelPx = (w: Int((panelFrame.width * scale).rounded()), h: Int((panelFrame.height * scale).rounded()))
        Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let overlay = content.windows.first(where: { $0.windowID == overlayID }) else {
                    return fail("overlay window not shareable")
                }
                var include: [SCWindow] = []
                if wallpaper {
                    include += content.windows.filter { w in
                        let owner = (w.owningApplication?.bundleIdentifier ?? "").lowercased()
                        let title = (w.title ?? "").lowercased()
                        return w.windowLayer < 0 && (owner.contains("wallpaper") || owner == "com.apple.dock")
                            && (title.contains("wallpaper") || title.contains("desktop") || owner.contains("wallpaper"))
                    }
                }
                include += content.windows.filter { windowIDs.contains(Int($0.windowID)) }
                include += content.windows.filter { w in
                    guard let id = w.owningApplication?.bundleIdentifier, bundleIDs.contains(id) else { return false }
                    return w.isOnScreen && w.windowLayer == 0 && w.frame.width > 60 && w.frame.height > 60
                }
                include.append(overlay)
                guard let display = content.displays.first(where: { CGDisplayBounds($0.displayID).intersects(quartz) }) else {
                    return fail("no display under overlay")
                }
                let bounds = CGDisplayBounds(display.displayID)
                let filter = SCContentFilter(display: display, including: include)
                let config = SCStreamConfiguration()
                config.sourceRect = CGRect(x: quartz.minX - bounds.minX, y: quartz.minY - bounds.minY,
                                           width: quartz.width, height: quartz.height)
                config.width = Int((quartz.width * scale).rounded())
                config.height = Int((quartz.height * scale).rounded())
                config.showsCursor = false
                config.backgroundColor = CGColor(gray: 0, alpha: 1)
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                let png = outputDir.appendingPathComponent("\(name).png")
                StageOffscreen.writePNG(image, to: png)
                var report: [String: Any] = [
                    "png": png.path, "windows": include.map { ["id": Int($0.windowID), "app": $0.owningApplication?.bundleIdentifier ?? "",
                                                               "title": $0.title ?? ""] as [String: Any] },
                    "region": [region.minX, region.minY, region.width, region.height].map { Double($0) },
                    "scale": Double(scale),
                ]
                // 截图这一刻「随背景自动调整」的读数和倍数(开 / 关两组对照用)。
                if let scene = FloatingLyricsController.shared.panel?.host.overlayScene {
                    report["adaptiveShadow"] = scene.adaptiveDebugState
                }
                if let mask, let rgba = StageOffscreen.rgbaBytes(image) {
                    // 剪影摆进截图坐标(截图四周多了 pad)。
                    var full = [UInt8](repeating: 0, count: image.width * image.height)
                    let ox = Int((padding * scale).rounded()), oy = Int((padding * scale).rounded())
                    for y in 0..<panelPx.h where y + oy < image.height {
                        for x in 0..<panelPx.w where x + ox < image.width {
                            full[(y + oy) * image.width + x + ox] = mask[y * panelPx.w + x]
                        }
                    }
                    let r = StageReadability.evaluate(composite: rgba, mask: full, width: image.width, height: image.height,
                                                      ringRadius: Int(3 * scale))
                    report["p10Contrast"] = r.p10Contrast
                    report["medianContrast"] = r.medianContrast
                    report["samples"] = r.samples
                    report["passes"] = r.passes
                    logger.notice("debug stage capture name=\(name, privacy: .public) p10=\(String(format: "%.2f", r.p10Contrast), privacy: .public) median=\(String(format: "%.2f", r.medianContrast), privacy: .public) pass=\(r.passes, privacy: .public) png=\(png.path, privacy: .public)")
                }
                if let data = SafeSerialization.jsonData(report, options: [.prettyPrinted, .sortedKeys]) {
                    _ = FileIO.write(data, to: jsonURL)
                }
            } catch {
                fail("capture error: \(error.localizedDescription)")
            }
        }
    }
}
