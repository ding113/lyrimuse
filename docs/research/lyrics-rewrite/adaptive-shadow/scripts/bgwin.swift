// 背景窗:给悬浮歌词真机测试垫底用。只开自己的新窗口,不激活(accessory),进程被杀掉时窗口跟着消失。
// 编: swiftc -O -o <输出>/bgwin bgwin.swift(`onscreen.sh` 会自己编)
// 用法: bgwin <kind>:<value>@<x>,<y>,<w>,<h> ...
//   kind = img(图片路径,HEIC / JPEG / PNG 都行) | html(网页路径) | color(#RRGGBB)
//   坐标是 AppKit 屏幕坐标(原点在主屏左下,单位点)
// 环境变量 BGWIN_LEVEL=<窗口层级>:窗口摆在这一层。给桌面层以下的值时用户屏上看不见,ScreenCaptureKit 照样截得到;
//   不给时放在普通层、压到所有窗口后面(不挡用户的东西、不抢焦点)。
// 每开一扇窗往 stdout 打一行: <CGWindowID>\t<spec>,全部开完(网页排好版)再打一行 READY。
import AppKit
import WebKit

final class Delegate: NSObject, NSApplicationDelegate {
    var windows: [NSWindow] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let level = ProcessInfo.processInfo.environment["BGWIN_LEVEL"].flatMap(Int.init)
        for spec in CommandLine.arguments.dropFirst() {
            guard let at = spec.lastIndex(of: "@"), let colon = spec.firstIndex(of: ":") else { continue }
            let kind = String(spec[..<colon])
            let value = String(spec[spec.index(after: colon)..<at])
            let nums = spec[spec.index(after: at)...].split(separator: ",").compactMap { Double($0) }
            guard nums.count == 4 else { continue }
            let frame = NSRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
            let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = "overlay-bg \(kind) \((value as NSString).lastPathComponent)"
            window.hasShadow = false
            window.level = level.map { NSWindow.Level(rawValue: $0) } ?? .normal
            window.collectionBehavior = [.managed]
            let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
            content.wantsLayer = true
            switch kind {
            case "color":
                content.layer?.backgroundColor = Self.color(value)
            case "img":
                content.layer?.backgroundColor = NSColor.black.cgColor
                if let image = NSImage(contentsOfFile: value) {
                    content.layer?.contents = image
                    content.layer?.contentsGravity = .resizeAspectFill
                    content.layer?.masksToBounds = true
                }
            case "html":
                let web = WKWebView(frame: content.bounds)
                web.autoresizingMask = [.width, .height]
                let url = URL(fileURLWithPath: value)
                web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
                content.addSubview(web)
            default:
                continue
            }
            window.contentView = content
            if level != nil {
                window.orderFrontRegardless()
            } else {
                window.orderBack(nil)
            }
            windows.append(window)
            print("\(window.windowNumber)\t\(spec)")
        }
        // 网页要一点时间排版。
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            print("READY")
            fflush(stdout)
        }
        fflush(stdout)
    }

    static func color(_ hex: String) -> CGColor {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt32(s, radix: 16) ?? 0
        return CGColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = Delegate()
app.delegate = delegate
signal(SIGTERM) { _ in exit(0) }
app.run()
