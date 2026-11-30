import AppKit
import LyrimuseCore
import QuartzCore

/// 本机验证用的命令行入口:不起 App、不碰数据目录、不需要屏幕录制权限,离屏画歌词舞台写 PNG。
/// 开发时直接跑编出来的可执行文件(不经过 /Applications 里那份,不影响正在用的 App):
///
///     lyrimuse --lyrics-stage-render --surface window  --ttml a.ttml --time 30 --size 1100x720 --out w.png [--artwork c.jpg]
///     lyrimuse --lyrics-stage-render --surface overlay --ttml a.ttml --time 30 --width 960 --out o.png [--background b.png]
///     lyrimuse --lyrics-stage-render --surface bench   --ttml a.ttml --time 30 --out-dir dir/
///         [--backgrounds standard|calibration|all] [--adaptive [area|point]] [--policy policy.json]
///         --adaptive:阴影随背景自动调整(背景图按取样器的样子缩成亮度网格,area = 按面积平均、point = 逐点),每行多打读数和倍数
///     lyrimuse --lyrics-stage-render --surface frames  --ttml a.ttml --time 30 --frames 45 --fps 30 --out-dir dir/ [--overlay]
///     lyrimuse --lyrics-stage-render --surface live    --ttml a.ttml --time 30 --seconds 3 --out-dir dir/   真窗口跑几秒(墙纸后面)
///     lyrimuse --lyrics-stage-render --surface pane-transition --ttml a.ttml --time 9 --size 1020x680 --out-dir dir/ [--hide]
///         [--times 0,0.1,0.3] [--artwork c.png]   歌词窗口左栏出现 / 收起的过渡,按切换后的几个时刻各画一帧
///     lyrimuse --lyrics-stage-render --defaults        打印整份默认参数(调参文件的模板)
///
/// `--params <json>` 用这份调参文件(格式同数据目录里的 lyrimuse-stage-params.json),不给就用默认值。
enum LyricsStageCLI {
    static let flag = "--lyrics-stage-render"

    /// 命令行里有这个开关就跑完退出,返回 true;没有返回 false,照常启动 App。
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard args.contains(flag) else { return false }
        let code = MainActor.assumeIsolated { run(args) }
        exit(code)
    }

    private static func say(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    private static func fail(_ text: String) -> Int32 {
        FileHandle.standardError.write(Data(("lyrics-stage-render: " + text + "\n").utf8))
        return 2
    }

    @MainActor
    private static func run(_ args: [String]) -> Int32 {
        func value(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        _ = NSApplication.shared
        if args.contains("--defaults") {
            say(StageParameterSet.defaultsJSON())
            return 0
        }
        let paramsData = value("--params").flatMap { FileIO.read(URL(fileURLWithPath: $0)) }
        let merged = StageParameterSet.merged(overrideJSON: paramsData)
        for problem in merged.problems { say("params problem: \(problem)") }
        guard let ttml = value("--ttml"), let data = FileIO.read(URL(fileURLWithPath: ttml)) else { return fail("--ttml unreadable") }
        let document: StageDocument
        do { document = try StageTTMLParser.parse(data: data) } catch { return fail("parse failed: \(error)") }
        let timeMs = (Double(value("--time") ?? "0") ?? 0) * 1000
        let scale = CGFloat(Double(value("--scale") ?? "2") ?? 2)
        let surface = value("--surface") ?? "window"
        switch surface {
        case "window":
            let size = parseSize(value("--size")) ?? CGSize(width: 1100, height: 720)
            let artwork = value("--artwork").flatMap { StageOffscreen.loadImage(path: $0) }
            guard let out = value("--out") else { return fail("--out missing") }
            guard let image = StageOffscreen.renderWindow(document: document, timeMs: timeMs, size: size, scale: scale,
                                                          params: merged.set.window, backdrop: nil, artwork: artwork)
            else { return fail("render failed") }
            StageOffscreen.writePNG(image, to: URL(fileURLWithPath: out))
            say(out)
        case "overlay":
            let width = CGFloat(Double(value("--width") ?? "960") ?? 960)
            let background = value("--background").flatMap { StageOffscreen.loadImage(path: $0) }
            guard let out = value("--out") else { return fail("--out missing") }
            guard let image = StageOffscreen.renderOverlay(document: document, timeMs: timeMs, width: width, scale: scale,
                                                           params: merged.set.overlay, background: background).image
            else { return fail("render failed") }
            StageOffscreen.writePNG(image, to: URL(fileURLWithPath: out))
            say(out)
        case "bench":
            guard let dir = value("--out-dir") else { return fail("--out-dir missing") }
            guard let set = StageOffscreen.BenchBackgroundSet(rawValue: value("--backgrounds") ?? "standard") else {
                return fail("--backgrounds must be standard|calibration|all")
            }
            var adaptive: StageOffscreen.BenchAdaptive?
            if let i = args.firstIndex(of: "--adaptive") {
                var a = StageOffscreen.BenchAdaptive()
                if i + 1 < args.count, let sampling = StageOffscreen.BenchAdaptive.Sampling(rawValue: args[i + 1]) { a.sampling = sampling }
                if let path = value("--policy") {
                    guard let data = FileIO.read(URL(fileURLWithPath: path)),
                          let policy = try? JSONDecoder().decode(StageReadability.AdaptivePolicy.self, from: data) else {
                        return fail("--policy unreadable")
                    }
                    a.policy = policy
                }
                adaptive = a
            }
            let results = StageOffscreen.runOverlayBench(document: document, timeMs: timeMs, params: merged.set.overlay,
                                                         outputDir: URL(fileURLWithPath: dir), scale: scale, backgrounds: set,
                                                         adaptive: adaptive)
            for r in results {
                var line = String(format: "%@\tp10=%.2f\tmedian=%.2f\tsamples=%d\t%@\tpreviewP10=%.2f\t%@", r.name, r.report.p10Contrast,
                                  r.report.medianContrast, r.report.samples,
                                  r.report.samples == 0 ? "SKIP" : (r.report.passes ? "PASS" : "FAIL"), r.preview.p10Contrast, r.path)
                if let shadow = r.shadow {
                    line += String(format: "\tshadow=%.2f,%.2f", shadow.tightAlphaScale, shadow.wideAlphaScale)
                    if let g = r.reading {
                        line += String(format: "\treading=mean:%.3f,bright:%.3f,std:%.3f,texture:%.3f,cells:%d", g.meanLuminance,
                                       g.brightLuminance, g.luminanceStdDev, g.texture, g.cells)
                    }
                }
                say(line)
            }
            // 这一刻没有必读的字(前奏、间奏只有点和下一句预览):不算失败,预览另看 previewP10。
            return results.allSatisfy { $0.report.passes || $0.report.samples == 0 } ? 0 : 1
        case "frames":
            guard let dir = value("--out-dir") else { return fail("--out-dir missing") }
            let size = parseSize(value("--size")) ?? CGSize(width: 1100, height: 720)
            let count = Int(value("--frames") ?? "30") ?? 30
            let fps = Double(value("--fps") ?? "30") ?? 30
            let artwork = value("--artwork").flatMap { StageOffscreen.loadImage(path: $0) }
            let paths: [String]
            if args.contains("--overlay") {
                let background = value("--background").flatMap { StageOffscreen.loadImage(path: $0) }
                paths = StageOffscreen.renderOverlaySequence(document: document, startMs: timeMs, frames: count, fps: fps,
                                                             width: size.width, height: size.height, scale: scale,
                                                             params: merged.set.overlay, background: background,
                                                             outputDir: URL(fileURLWithPath: dir))
            } else {
                paths = StageOffscreen.renderWindowSequence(document: document, startMs: timeMs, frames: count, fps: fps, size: size,
                                                            scale: scale, params: merged.set.window, artwork: artwork,
                                                            outputDir: URL(fileURLWithPath: dir))
            }
            for p in paths { say(p) }
        case "pane-transition":
            // 歌词窗口左栏出现(默认)/ 收起(--hide)的过渡:切换之后 0–1.2 秒按几个时刻各画一帧。
            guard let dir = value("--out-dir") else { return fail("--out-dir missing") }
            let size = parseSize(value("--size")) ?? CGSize(width: 1020, height: 680)
            let artwork = value("--artwork").flatMap { StageOffscreen.loadImage(path: $0) }
            let times = (value("--times") ?? "0,0.06,0.12,0.2,0.3,0.45,0.7,1.2").split(separator: ",").compactMap { Double($0) }
            let paths = StageOffscreen.renderPaneTransition(document: document, timeMs: timeMs, size: size, scale: scale,
                                                            params: merged.set.window, artwork: artwork,
                                                            show: !args.contains("--hide"), times: times,
                                                            outputDir: URL(fileURLWithPath: dir))
            for p in paths { say(p) }
            if paths.isEmpty { return fail("render failed") }
        case "live":
            // 真窗口跑几秒(压在墙纸后面,用户看不见):走显示链接、Metal 背景、窗口服务器合成那条路,最后打出两扇窗的
            // 状态(画了多少帧、背景上屏多少帧、窗口号),再各截一张(背景用 Metal 视图离屏画的那一帧)。
            let seconds = Double(value("--seconds") ?? "3") ?? 3
            guard let dir = value("--out-dir") else { return fail("--out-dir missing") }
            let artwork = value("--artwork").flatMap { StageOffscreen.loadImage(path: $0) }
            let size = parseSize(value("--size")) ?? CGSize(width: 1100, height: 720)
            NSApplication.shared.setActivationPolicy(.accessory)
            let window = LyricsStageWindow(params: merged.set.window, size: size)
            let windowSource = StageFileSource(document: document, startMs: timeMs, paused: false, artwork: artwork)
            window.host.source = windowSource
            window.level = WindowActivation.invisibleLevel
            window.orderFrontRegardless()
            let panel = LyricsStageOverlayPanel(params: merged.set.overlay)
            panel.host.source = StageFileSource(document: document, startMs: timeMs, paused: false, artwork: nil)
            panel.level = WindowActivation.invisibleLevel
            panel.orderFrontRegardless()
            var code: Int32 = 0
            Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
                MainActor.assumeIsolated {
                    let state: [String: Any] = [
                        "window": ["windowNumber": window.windowNumber, "host": window.host.debugState,
                                   "backdropFrames": window.backdrop.presentedFrames] as [String: Any],
                        "overlay": ["windowNumber": panel.windowNumber, "frame": [panel.frame.width, panel.frame.height],
                                    "host": panel.host.debugState] as [String: Any],
                    ]
                    if let data = SafeSerialization.jsonData(state, options: [.prettyPrinted, .sortedKeys]),
                       let text = String(data: data, encoding: .utf8) { say(text) }
                    let base = URL(fileURLWithPath: dir)
                    if let image = window.stageSnapshot() {
                        let url = base.appendingPathComponent("live-window.png")
                        StageOffscreen.writePNG(image, to: url)
                        say(url.path)
                    } else {
                        code = 1
                    }
                    if let image = panel.stageSnapshot() {
                        let url = base.appendingPathComponent("live-overlay.png")
                        StageOffscreen.writePNG(image, to: url)
                        say(url.path)
                    }
                    if window.host.framesDrawn < 10 { code = 1 }
                    NSApplication.shared.stop(nil)
                    // stop 要等下一个事件才生效:补一个空事件。
                    if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                                      windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                        NSApplication.shared.postEvent(event, atStart: true)
                    }
                }
            }
            NSApplication.shared.run()
            return code
        default:
            return fail("unknown --surface \(surface)")
        }
        return 0
    }

    private static func parseSize(_ text: String?) -> CGSize? {
        guard let parts = text?.lowercased().split(separator: "x"), parts.count == 2,
              let w = Double(parts[0]), let h = Double(parts[1]), w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }
}
