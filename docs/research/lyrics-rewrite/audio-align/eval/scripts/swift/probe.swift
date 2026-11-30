import Foundation
import Speech
// Read-only probe: which SpeechTranscriber locales are supported / already installed. Installs nothing.
@main struct Probe {
  static func main() async {
    print("isAvailable:", SpeechTranscriber.isAvailable)
    let sup = await SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) }.sorted()
    let ins = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }.sorted()
    print("supported:", sup.filter { $0.hasPrefix("en") || $0.hasPrefix("zh") || $0.hasPrefix("yue") })
    print("installed:", ins)
  }
}
