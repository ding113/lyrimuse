// Minimal SpeechTranscriber (macOS 26+) batch server for the aligner benchmark.
// stdin : one JSON object per line {"wav": "/abs/path.wav", "locale": "en-US"}
// stdout: one JSON object per line {"runs": [[text, start, end], ...], "secs": wall seconds, "err": null|string}
// Uses only locales that are already installed; it never requests asset downloads.
import AVFoundation
import Foundation
import Speech

struct Job: Decodable { let wav: String; let locale: String }

func transcribe(_ job: Job) async throws -> [[Any]] {
    let installed = await SpeechTranscriber.installedLocales
    guard let loc = installed.first(where: { $0.identifier(.bcp47) == job.locale }) else {
        throw NSError(domain: "st", code: 1, userInfo: [NSLocalizedDescriptionKey: "locale not installed"])
    }
    let tr = SpeechTranscriber(locale: loc, transcriptionOptions: [], reportingOptions: [],
                               attributeOptions: [.audioTimeRange])
    let analyzer = SpeechAnalyzer(modules: [tr])
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: job.wav))
    let collector = Task { () -> [[Any]] in
        var out: [[Any]] = []
        for try await r in tr.results {
            for run in r.text.runs {
                guard let tr = run.audioTimeRange else { continue }
                let s = String(r.text[run.range].characters)
                out.append([s, tr.start.seconds, tr.end.seconds])
            }
        }
        return out
    }
    if let last = try await analyzer.analyzeSequence(from: file) {
        try await analyzer.finalizeAndFinish(through: last)
    } else {
        await analyzer.cancelAndFinishNow()
    }
    return try await collector.value
}

@main struct Server {
    static func main() async {
        while let line = readLine() {
            guard let data = line.data(using: .utf8), let job = try? JSONDecoder().decode(Job.self, from: data) else {
                print("{\"runs\":[],\"secs\":0,\"err\":\"bad job\"}"); fflush(stdout); continue
            }
            let t0 = Date()
            var obj: [String: Any] = [:]
            do {
                obj["runs"] = try await transcribe(job)
                obj["err"] = NSNull()
            } catch {
                obj["runs"] = []
                obj["err"] = String(describing: error)
            }
            obj["secs"] = Date().timeIntervalSince(t0)
            let out = try! JSONSerialization.data(withJSONObject: obj)
            print(String(data: out, encoding: .utf8)!); fflush(stdout)
        }
    }
}
