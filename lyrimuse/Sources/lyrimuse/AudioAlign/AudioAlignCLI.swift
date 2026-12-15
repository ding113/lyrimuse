import Foundation
import LyrimuseCore

/// 音频对齐的离线入口(不起 App、不采集、不碰播放器,音频只在内存里):
///
///     lyrimuse --audio-align check
///         用各模型目录里的测试向量核对 Swift 前端和 Core ML 运行器。
///     lyrimuse --audio-align run --audio a.m4a --lyrics a.ttml [--vocals] [--model <id>] [--shift <ms>] [--out r.json]
///         整条管线:分离(--vocals 表示输入已经是人声)→ 分段 CTC 对齐 → 交给引擎的 JSON,外加实时偏移估计的模拟。
///     lyrimuse --audio-align simulate --audio a.m4a --lyrics a.lrc [--shift <ms>] [--realtime-only] [--script "play:30,pause:5,seek:+20,play:end"] [--out r.json]
///         把文件当成 tap 采到的声音喂进 App 那条路;给 `--script` 时按脚本模拟暂停、跳转、分几次听(见 AudioAlignHarness.simulatePlayback)。
///         `--realtime-only`:只做开头几句校正(「计算完整逐字时间」关着时那条路)。歌词也可以是 `start_time,end_time,lyrics_line` 的 CSV。
///     lyrimuse --audio-align rteval --audio a.mp3 --lyrics truth.csv --out rows.jsonl [--sep mdx,iso:100:hq,mix] [--shifts -1500,0,1500] [--noise 200]
///         开头几句校正的逐行样本(两种实时窗口 × 几种分离器 × 几种整体偏移),外加人声包络;只有时间和分数,不含歌词。
///     lyrimuse --audio-align bench --tasks t.jsonl --out o.jsonl --model <id> [--separate]
///         评测模式:按 Python 评测导出的窗口逐个对齐,输出同 run_aligner.py 的 raw 格式。
///     lyrimuse --audio-align install [all | separator | zh | en ...]
///         跟设置页「下载」同一条路:从本仓库的 release 下载、校验、装进模型目录;缺省 all,已经装了的跳过。
///
/// 模型从 `<数据目录>/models/audio-align/` 读(`--models <dir>` 可以换)。
enum AudioAlignCLI {
    static let flag = "--audio-align"

    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag) else { return false }
        exit(run(Array(args[(i + 1)...])))
    }

    private static func say(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    private static func fail(_ text: String) -> Int32 {
        FileHandle.standardError.write(Data(("audio-align: " + text + "\n").utf8))
        return 2
    }

    static func run(_ args: [String]) -> Int32 {
        func value(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        var store = AudioAlignModelStore()
        if let dir = value("--models") { store.root = URL(fileURLWithPath: dir) }
        switch args.first {
        case "install":
            var roles: [AudioAlignModelRole] = []
            for name in args.dropFirst() {
                if name.hasPrefix("--") { break }
                switch name {
                case "all": roles += AudioAlignModelRole.allCases
                case "separator": roles.append(.separator)
                case "zh": roles.append(.chinese)
                case "en": roles.append(.english)
                default: return fail("unknown model \(name) (all, separator, zh, en)")
                }
            }
            let entries = AudioAlignModelCatalog.needed(for: roles.isEmpty ? AudioAlignModelRole.allCases : roles, store: store)
            guard !entries.isEmpty else {
                say("nothing to install under \(store.root.path)")
                return 0
            }
            let downloader = AudioAlignModelDownloader(store: store)
            downloader.onInstalled = { say("installed \($0.id)") }
            downloader.download(entries)
            var lastReport = Date.distantPast
            while downloader.isBusy {
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.25))
                guard Date().timeIntervalSince(lastReport) >= 5 else { continue }
                lastReport = Date()
                for (id, state) in downloader.states.sorted(by: { $0.key < $1.key }) {
                    if case .downloading(let received, let total) = state {
                        say(String(format: "%@: %.1f / %.1f MB", id, Double(received) / 1_048_576, Double(total) / 1_048_576))
                    }
                }
            }
            let failures = downloader.states.sorted(by: { $0.key < $1.key }).compactMap { id, state -> String? in
                if case .failed(let failure) = state { return "\(id): \(failure)" }
                return nil
            }
            return failures.isEmpty ? 0 : fail(failures.joined(separator: "; "))
        case "check":
            let checks = AudioAlignTestVectors.checkAll(store: store, log: say)
            if checks.isEmpty { return fail("no installed models under \(store.root.path)") }
            say(checks.allSatisfy(\.passed) ? "all \(checks.count) checks passed" : "\(checks.filter { !$0.passed }.count) check(s) FAILED")
            return checks.allSatisfy(\.passed) ? 0 : 1
        case "run":
            guard let audio = value("--audio"), let lyrics = value("--lyrics") else { return fail("run needs --audio and --lyrics") }
            var o = AudioAlignHarness.Options(audio: URL(fileURLWithPath: audio), lyrics: URL(fileURLWithPath: lyrics))
            o.vocalsInput = args.contains("--vocals")
            o.modelID = value("--model")
            o.priorShiftMs = Double(value("--shift") ?? "0") ?? 0
            o.store = store
            do {
                let report = try AudioAlignHarness.run(o, log: say)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                let data = try encoder.encode(report)
                if let out = value("--out") {
                    _ = FileIO.write(data, to: URL(fileURLWithPath: out))
                    say("wrote \(out)")
                }
                say(String(format: "lines %d aligned %d segments %d · separation %.2fs · alignment %.2fs · audio %.1fs",
                           report.lines, report.alignedLines, report.segments, report.separationSeconds, report.alignSeconds,
                           report.audioSeconds))
                if let rt = report.realtime {
                    say("realtime: \(rt.decision) \(rt.offsetMs.map { String(format: "%.0f ms", $0) } ?? "") from \(rt.samples.count) lines")
                }
                return 0
            } catch {
                return fail("\(error)")
            }
        case "simulate":
            guard let audio = value("--audio"), let lyrics = value("--lyrics") else { return fail("simulate needs --audio and --lyrics") }
            var o = AudioAlignHarness.Options(audio: URL(fileURLWithPath: audio), lyrics: URL(fileURLWithPath: lyrics))
            o.modelID = value("--model")
            o.priorShiftMs = Double(value("--shift") ?? "0") ?? 0
            o.realtimeOnly = args.contains("--realtime-only")
            o.store = store
            if let script = value("--script") {
                do {
                    let report = try AudioAlignHarness.simulatePlayback(o, script: script, log: say)
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                    if let out = value("--out") {
                        _ = FileIO.write(try encoder.encode(report), to: URL(fileURLWithPath: out))
                        say("wrote \(out)")
                    }
                    say(String(format: "played %.1fs · wall %.1fs · cpu %.1fs (%.1f%% of real time) · peak store %d KB · peak RSS %.0f MB",
                               report.playedSeconds, report.wallSeconds, report.cpuSeconds, report.cpuPercentOfRealtime,
                               report.peakStoreBytes / 1024, report.peakRSSMB))
                    if let before = report.footprintBeforeSuspendMB, let after = report.footprintSuspendedMB {
                        say(String(format: "long pause: footprint %.0f MB → %.0f MB, models released: %@", before, after,
                                   report.modelsReleased == true ? "yes" : "no"))
                    }
                    return 0
                } catch {
                    return fail("\(error)")
                }
            }
            do {
                let report = try AudioAlignHarness.simulate(o, jitterMs: Double(value("--jitter") ?? "0") ?? 0, log: say)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                if let out = value("--out") {
                    _ = FileIO.write(try encoder.encode(report), to: URL(fileURLWithPath: out))
                    say("wrote \(out)")
                }
                say(String(format: "audio %.1fs · wall %.1fs · cpu %.1fs (%.1f%% of real time) · separation %.1fs · align %.1fs · finish %.1fs · peak store %d KB",
                           report.audioSeconds, report.wallSeconds, report.cpuSeconds, report.cpuPercentOfRealtime,
                           report.separationSeconds, report.alignSeconds, report.finishSeconds, report.peakStoreBytes / 1024))
                say("realtime: \(report.realtimeDecision) \(report.realtimeOffsetMs.map { String(format: "%.0f ms", $0) } ?? "") · full song: \(report.fullSong), \(report.alignedLines)/\(report.lines) lines")
                return 0
            } catch {
                return fail("\(error)")
            }
        case "rteval":
            guard let audio = value("--audio"), let lyrics = value("--lyrics"), let out = value("--out") else {
                return fail("rteval needs --audio, --lyrics, --out")
            }
            var o = AudioAlignHarness.RealtimeEvalOptions(audio: URL(fileURLWithPath: audio), lyrics: URL(fileURLWithPath: lyrics))
            o.modelID = value("--model")
            o.store = store
            if let s = value("--shifts") { o.shiftsMs = s.split(separator: ",").compactMap { Double($0) } }
            if let s = value("--noise"), let n = Double(s) { o.noiseMs = n }
            if let s = value("--seed"), let n = UInt64(s) { o.seed = n }
            if let s = value("--sep") { o.separators = s.split(separator: ",").map(String.init) }
            if let s = value("--variants") { o.variants = s.split(separator: ",").map(String.init) }
            do {
                let rows = try AudioAlignHarness.realtimeEval(o, log: say)
                let text = rows.compactMap { SafeSerialization.jsonData($0, options: [.sortedKeys]) }
                    .map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n") + "\n"
                _ = FileIO.write(Data(text.utf8), to: URL(fileURLWithPath: out))
                say("wrote \(rows.count) rows to \(out)")
                return 0
            } catch {
                return fail("\(error)")
            }
        case "bench":
            guard let tasks = value("--tasks"), let out = value("--out"), let model = value("--model") else {
                return fail("bench needs --tasks, --out, --model")
            }
            do {
                try AudioAlignHarness.bench(tasks: URL(fileURLWithPath: tasks), out: URL(fileURLWithPath: out), modelID: model,
                                            separate: args.contains("--separate"), store: store, log: say)
                return 0
            } catch {
                return fail("\(error)")
            }
        default:
            return fail("usage: --audio-align check | run --audio A --lyrics L [--vocals] [--model ID] [--shift MS] [--out F] | "
                        + "simulate --audio A --lyrics L [--shift MS] [--realtime-only] [--script S] [--out F] | "
                        + "rteval --audio A --lyrics L --out F [--sep S] [--shifts MS,…] [--noise MS] | "
                        + "bench --tasks T --out O --model ID [--separate]")
        }
    }
}
