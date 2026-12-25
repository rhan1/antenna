import AVFoundation
import Speech
import Foundation

@MainActor
final class BatmanTranscriber {
    private let language: String
    var httpHeaders: [String: String] = [:]
    var onText: ((String) -> Void)?
    var onStopped: ((String?) -> Void)?
    private(set) var transcript: [String] = []
    private var feed: HLSAudioFeed?
    private var tasks: [Task<Void, Never>] = []
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzer: SpeechAnalyzer?
    private(set) var diagnostics: [String: Any] = ["feedSegments": 0, "feedSeconds": 0.0, "container": "", "audioCodec": "", "recognizer": "SpeechAnalyzer", "errors": [String](), "lastError": ""]
    init?(language: String) {
        guard SpeechTranscriber.isAvailable, !language.isEmpty,
              SFSpeechRecognizer.supportedLocales().contains(where: { $0.language.languageCode?.identifier.lowercased() == Locale(identifier: language).language.languageCode?.identifier.lowercased() }) else { return nil }
        self.language = language
    }
    static func supports(language: String) async -> Bool {
        guard SpeechTranscriber.isAvailable else { return false }
        let primary = Locale(identifier: language).language.languageCode?.identifier.lowercased()
        return await SpeechTranscriber.supportedLocales.contains { $0.language.languageCode?.identifier.lowercased() == primary }
    }
    private func failure(_ message: String) -> NSError {
        var errors = diagnostics["errors"] as? [String] ?? []; errors.append(message); diagnostics["errors"] = errors; diagnostics["lastError"] = message
        return NSError(domain: "BatmanTranscriber", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    func start(item: AVPlayerItem) async throws {
        guard let url = (item.asset as? AVURLAsset)?.url else { throw failure("Player item has no AVURLAsset stream URL") }
        guard await Self.supports(language: language) else { throw failure("No on-device SpeechTranscriber for \(language)") }
        let locales = await SpeechTranscriber.installedLocales
        let matches = locales.filter { $0.language.languageCode?.identifier.lowercased() == Locale(identifier: language).language.languageCode?.identifier.lowercased() }
        guard let locale = matches.first(where: { $0.identifier.replacingOccurrences(of: "-", with: "_").lowercased() == language.replacingOccurrences(of: "-", with: "_").lowercased() }) ?? matches.first(where: { $0.identifier.lowercased() == "en_us" }) ?? matches.first else { throw failure("No installed on-device speech model for \(language)") }
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        guard let outputFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw failure("SpeechAnalyzer has no compatible audio format") }
        let analyzer = SpeechAnalyzer(modules: [transcriber]); self.analyzer = analyzer
        try await analyzer.prepareToAnalyze(in: outputFormat)
        let stream = AsyncStream<AnalyzerInput>(bufferingPolicy: .bufferingNewest(300)) { self.continuation = $0 }
        try await analyzer.start(inputSequence: stream)
        tasks.append(Task { [weak self] in
            do { for try await result in transcriber.results {
                guard let self else { return }; let text = String(result.text.characters)
                if result.isFinal && !text.isEmpty { self.transcript.append(text) }
                let caption = (self.transcript.suffix(2).joined(separator: " ") + (result.isFinal ? "" : " " + text)).trimmingCharacters(in: .whitespacesAndNewlines)
                self.onText?(String(caption.suffix(110)))
            } } catch {
                guard let self, !Task.isCancelled else { return }
                let message = "Speech recognition: \(error.localizedDescription)"
                _ = self.failure(message)
                let notify = self.onStopped
                self.onStopped = nil
                self.stop()
                notify?(message)
            }
        })
        let feed = HLSAudioFeed(url: url, headers: httpHeaders, language: language); self.feed = feed
        var converter: AVAudioConverter?; var sourceFormat: AVAudioFormat?
        feed.onBuffer = { [weak self] input in
            if sourceFormat != input.format { sourceFormat = input.format; converter = AVAudioConverter(from: input.format, to: outputFormat) }
            guard let converter else { _ = self?.failure("Could not convert feed audio format"); return }
            let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * outputFormat.sampleRate / input.format.sampleRate)) + 32
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }
            var supplied = false; var error: NSError?
            converter.convert(to: output, error: &error) { _, status in if supplied { status.pointee = .noDataNow; return nil }; supplied = true; status.pointee = .haveData; return input }
            if let error { _ = self?.failure("Audio conversion: \(error.localizedDescription)") }
            if output.frameLength > 0 { self?.continuation?.yield(AnalyzerInput(buffer: output)) }
        }
        feed.onSegment = { [weak self] container, codec, seconds in guard let self else { return }; self.diagnostics["feedSegments"] = (self.diagnostics["feedSegments"] as? Int ?? 0) + 1; self.diagnostics["feedSeconds"] = (self.diagnostics["feedSeconds"] as? Double ?? 0) + seconds; self.diagnostics["container"] = container; self.diagnostics["audioCodec"] = codec }
        feed.onError = { [weak self] message in _ = self?.failure(message) }
        feed.onStopped = { [weak self] message in
            guard let self else { return }
            let notify = self.onStopped
            self.onStopped = nil
            self.stop()
            notify?(message)
        }
        feed.start()
    }
    func stop() {
        feed?.onBuffer = nil; feed?.onSegment = nil; feed?.onError = nil; feed?.onStopped = nil
        feed?.stop(); feed = nil; continuation?.finish(); continuation = nil
        tasks.forEach { $0.cancel() }; tasks.removeAll()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }; analyzer = nil
    }
}
