import Foundation
import AVFoundation

@main
struct Probe {
    @MainActor static func main() async {
        let args = CommandLine.arguments
        guard args.count == 4, let url = URL(string: args[1]), let seconds = Double(args[2]), seconds > 0 else {
            fputs("Usage: transcribe-probe <hls-url> <seconds> <language>\n", stderr); return
        }
        let asset = AVURLAsset(url: url, options: ProcessInfo.processInfo.environment["BATMAN_PRECISE"] == "1" ? [AVURLAssetPreferPreciseDurationAndTimingKey: true] : nil)
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        guard let transcriber = BatmanTranscriber(language: args[3]) else {
            print("{\"feedSegments\":0,\"feedSeconds\":0,\"container\":\"\",\"recognizer\":\"unavailable\",\"lines\":0,\"chars\":0,\"errors\":[\"SpeechTranscriber unavailable for language\"]}"); return
        }
        var printed = 0
        transcriber.onText = { _ in
            while printed < transcriber.transcript.count {
                print("\(ISO8601DateFormatter().string(from: Date())) \(transcriber.transcript[printed])")
                printed += 1
            }
        }
        var errors: [String] = []
        do { try await transcriber.start(player: player, item: item, silenceOutput: true) }
        catch { errors.append(error.localizedDescription) }
        try? await Task.sleep(for: .seconds(seconds))
        let d = transcriber.diagnostics
        for error in d["errors"] as? [String] ?? [] where !errors.contains(error) { errors.append(error) }
        if (d["feedSegments"] as? Int ?? 0) == 0 && errors.isEmpty { errors.append("HLS feed produced no segments") }
        let result: [String: Any] = ["feedSegments": d["feedSegments"] ?? 0, "feedSeconds": d["feedSeconds"] ?? 0, "container": d["container"] ?? "", "recognizer": d["recognizer"] ?? "unavailable", "lines": transcriber.transcript.count, "chars": transcriber.transcript.joined().count, "errors": errors]
        transcriber.stop()
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), let json = String(data: data, encoding: .utf8) { print(json) }
    }
}
