import Foundation
import AVFoundation

@MainActor
final class HLSAudioFeed {
    struct Segment { let sequence: Int; let url: URL; let duration: Double; let map: URL? }
    let url: URL
    let headers: [String: String]
    let language: String
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onSegment: ((String, String, Double) -> Void)?
    var onError: ((String) -> Void)?
    var onStopped: ((String?) -> Void)?
    static let retryDelay: TimeInterval = 2
    static let giveUpAfter: TimeInterval = 60
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var sleep: (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    private var task: Task<Void, Never>?
    private var converter: AVAudioConverter?
    private var converterKey = ""
    private enum FeedError: LocalizedError {
        case download(String)
        case permanent(String)
        var errorDescription: String? {
            switch self { case .download(let m), .permanent(let m): return m }
        }
    }
    init(url: URL, headers: [String: String], language: String) { self.url = url; self.headers = headers; self.language = language }
    func start() { task = Task { [weak self] in await self?.run() } }
    func stop() { task?.cancel(); task = nil }
    private func fetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw FeedError.download("Download error fetching \(url.absoluteString): \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw FeedError.download("HTTP \(code) fetching \(url.absoluteString)")
        }
        return data
    }
    private func attrs(_ line: String) -> [String: String] {
        let pattern = #"([A-Z0-9-]+)=(\"[^\"]*\"|[^,]*)"#
        let regex = try! NSRegularExpression(pattern: pattern)
        let ns = line as NSString
        var result: [String: String] = [:]
        for match in regex.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            result[ns.substring(with: match.range(at: 1))] = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return result
    }
    private func resolve(_ value: String, _ base: URL) throws -> URL { guard let u = URL(string: value, relativeTo: base)?.absoluteURL else { throw FeedError.permanent("Invalid HLS URI \(value)") }; return u }
    private func resolveMediaPlaylist() async throws -> (url: URL, text: String) {
        var playlistURL = url
        var text = ""
        for _ in 0..<5 {
            guard let string = String(data: try await fetch(playlistURL), encoding: .utf8) else { throw FeedError.download("Invalid playlist encoding") }
            text = string
            let lines = string.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            var renditions: [[String: String]] = []; var variants: [(Int, String)] = []
            for (i, line) in lines.enumerated() {
                if line.hasPrefix("#EXT-X-MEDIA:") { let a = attrs(line); if a["TYPE"] == "AUDIO", a["URI"] != nil { renditions.append(a) } }
                if line.hasPrefix("#EXT-X-STREAM-INF:"), i + 1 < lines.count { let a = attrs(line); if let next = lines[(i+1)...].first(where: { !$0.isEmpty && !$0.hasPrefix("#") }) { variants.append((Int(a["BANDWIDTH"] ?? "") ?? Int.max, next)) } }
            }
            if !renditions.isEmpty {
                let primary = Locale(identifier: language).language.languageCode?.identifier.lowercased() ?? language.lowercased()
                let match = renditions.filter { ($0["LANGUAGE"] ?? "").lowercased().split(separator: "-").first.map(String.init) == primary }
                let pool = match.isEmpty ? renditions : match
                let selected = pool.first(where: { $0["DEFAULT"] == "YES" }) ?? pool[0]
                playlistURL = try resolve(selected["URI"]!, playlistURL); continue
            }
            if let variant = variants.min(by: { $0.0 < $1.0 }) { playlistURL = try resolve(variant.1, playlistURL); continue }
            break
        }
        return (playlistURL, text)
    }
    private func run() async {
        var playlistURL: URL?
        var text = ""
        var nextSequence: Int?
        var lastCompletedSequence: Int?
        var pickNewest = false
        var failureSince: TimeInterval?
        var mapCache: [URL: Data] = [:]
        while !Task.isCancelled {
            do {
                if playlistURL == nil {
                    let resolved = try await resolveMediaPlaylist()
                    playlistURL = resolved.url
                    text = resolved.text
                }
                let currentURL = playlistURL!
                let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                var sequence = 0, target = 6.0, duration = 0.0; var map: URL?; var segments: [Segment] = []
                for line in lines {
                    if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") { sequence = Int(line.split(separator: ":").last ?? "0") ?? 0 }
                    else if line.hasPrefix("#EXT-X-TARGETDURATION:") { target = Double(line.split(separator: ":").last ?? "6") ?? 6 }
                    else if line.hasPrefix("#EXT-X-KEY:") { let method = attrs(line)["METHOD"] ?? ""; if method != "NONE" { throw FeedError.permanent("encrypted stream") } }
                    else if line.hasPrefix("#EXT-X-MAP:") { if let uri = attrs(line)["URI"] { map = try resolve(uri, currentURL) } }
                    else if line.hasPrefix("#EXTINF:") { duration = Double(line.dropFirst(8).split(separator: ",").first ?? "0") ?? 0 }
                    else if !line.isEmpty && !line.hasPrefix("#") { segments.append(Segment(sequence: sequence, url: try resolve(line, currentURL), duration: duration, map: map)); sequence += 1; duration = 0 }
                }
                if let last = segments.last?.sequence {
                    if let next = nextSequence, last < next - 1 {
                        lastCompletedSequence = nil
                        mapCache.removeAll()
                        nextSequence = pickNewest ? last : segments.suffix(2).first?.sequence
                        pickNewest = false
                    } else if pickNewest {
                        nextSequence = lastCompletedSequence == last ? last + 1 : last
                        pickNewest = false
                    } else if nextSequence == nil {
                        nextSequence = segments.suffix(2).first?.sequence
                    } else if let next = nextSequence {
                        let pending = segments.filter { $0.sequence >= next }
                        if pending.reduce(0, { $0 + $1.duration }) > 30 { nextSequence = segments.suffix(2).first?.sequence }
                    }
                }
                let pending = segments.filter { $0.sequence >= (nextSequence ?? Int.max) }
                if pending.isEmpty && !segments.isEmpty { failureSince = nil }
                for segment in pending {
                    try Task.checkCancellation()
                    let data = try await fetch(segment.url)
                    let container: String; var seconds = 0.0
                    if let mapURL = segment.map {
                        container = "fmp4"
                        let initData: Data
                        if let cached = mapCache[mapURL] { initData = cached } else { initData = try await fetch(mapURL); mapCache[mapURL] = initData }
                        seconds = try await decodeMP4(initData + data)
                    } else {
                        let bytes = [UInt8](data)
                        let isTS = segment.url.pathExtension.lowercased() == "ts" || (bytes.count > 188 && bytes[0] == 0x47 && bytes[188] == 0x47)
                        container = isTS ? "ts" : "aac"
                        let payload = try isTS ? transportAudio(bytes) : bytes
                        seconds = try decodeADTS(payload)
                    }
                    failureSince = nil
                    lastCompletedSequence = segment.sequence
                    nextSequence = segment.sequence + 1
                    onSegment?(container, "aac", seconds)
                }
                if lines.contains("#EXT-X-ENDLIST") { onStopped?(nil); return }
                try await sleep(max(2, target / 2))
                guard let updated = String(data: try await fetch(currentURL), encoding: .utf8) else { throw FeedError.download("Invalid playlist encoding") }
                text = updated
            } catch is CancellationError {
                return
            } catch let error as FeedError {
                if Task.isCancelled { return }
                switch error {
                case .permanent(let message):
                    onError?(message)
                    onStopped?(message)
                    return
                case .download(let message):
                    let since = failureSince ?? now()
                    failureSince = since
                    onError?(message)
                    if now() - since >= Self.giveUpAfter {
                        onStopped?(message)
                        return
                    }
                    playlistURL = nil
                    pickNewest = true
                    do { try await sleep(Self.retryDelay) } catch { return }
                }
            } catch {
                if Task.isCancelled { return }
                let message = error.localizedDescription
                onError?(message)
                onStopped?(message)
                return
            }
        }
    }
    private func transportAudio(_ bytes: [UInt8]) throws -> [UInt8] {
        var pmt: Int?, audio: Int?, payload: [UInt8] = []
        for offset in stride(from: 0, to: bytes.count - 187, by: 188) {
            guard bytes[offset] == 0x47 else { continue }
            let pid = (Int(bytes[offset+1] & 0x1f) << 8) | Int(bytes[offset+2]); let start = bytes[offset+1] & 0x40 != 0
            let mode = (bytes[offset+3] >> 4) & 3; if mode == 0 || mode == 2 { continue }
            var p = offset + 4; if mode == 3 { p += 1 + Int(bytes[p]) }; let end = offset + 188
            if p >= end { continue }
            if pid == 0 || pid == pmt {
                if start { p += 1 + Int(bytes[p]) }; if p + 12 >= end { continue }
                let sectionEnd = min(end, p + 3 + ((Int(bytes[p+1] & 0x0f) << 8) | Int(bytes[p+2])) - 4)
                if pid == 0 { var i = p + 8; while i + 4 <= sectionEnd { let program = (Int(bytes[i]) << 8) | Int(bytes[i+1]); if program != 0 { pmt = (Int(bytes[i+2] & 0x1f) << 8) | Int(bytes[i+3]); break }; i += 4 } }
                else { var i = p + 12 + ((Int(bytes[p+10] & 0x0f) << 8) | Int(bytes[p+11])); while i + 5 <= sectionEnd { let type = bytes[i]; let candidate = (Int(bytes[i+1] & 0x1f) << 8) | Int(bytes[i+2]); if [0x0f, 0x03, 0x04, 0x81].contains(Int(type)) { if type != 0x0f { throw FeedError.permanent(String(format: "unsupported audio codec 0x%02X", type)) }; audio = candidate; break }; i += 5 + ((Int(bytes[i+3] & 0x0f) << 8) | Int(bytes[i+4])) } }
            } else if pid == audio {
                if start { if p + 9 > end || bytes[p] != 0 || bytes[p+1] != 0 || bytes[p+2] != 1 { continue }; p += 9 + Int(bytes[p+8]) }
                if p < end { payload.append(contentsOf: bytes[p..<end]) }
            }
        }
        guard audio != nil else { throw FeedError.permanent("No AAC audio stream found in MPEG-TS") }; return payload
    }
    private func decodeADTS(_ data: [UInt8]) throws -> Double {
        let rates: [Double] = [96000,88200,64000,48000,44100,32000,24000,22050,16000,12000,11025,8000,7350]
        var i = 0, seconds = 0.0
        if data.count >= 10 && Array(data[0..<3]) == [0x49,0x44,0x33] { i = 10 + (Int(data[6] & 0x7f) << 21) + (Int(data[7] & 0x7f) << 14) + (Int(data[8] & 0x7f) << 7) + Int(data[9] & 0x7f) }
        while i + 7 <= data.count {
            guard data[i] == 0xff && data[i+1] & 0xf6 == 0xf0 else { i += 1; continue }
            let index = Int((data[i+2] >> 2) & 15), channels = (Int(data[i+2] & 1) << 2) | Int(data[i+3] >> 6)
            let length = (Int(data[i+3] & 3) << 11) | (Int(data[i+4]) << 3) | Int(data[i+5] >> 5); let header = data[i+1] & 1 == 1 ? 7 : 9
            guard index < rates.count, channels > 0, length > header, i + length <= data.count else { break }
            guard ((data[i+2] >> 6) & 3) == 1 else { throw FeedError.permanent("unsupported audio codec AAC profile") }
            let rate = rates[index], key = "\(index)-\(channels)"
            if converterKey != key {
                var desc = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
                guard let input = AVAudioFormat(streamDescription: &desc), let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: AVAudioChannelCount(channels), interleaved: false) else { throw FeedError.permanent("Cannot create AAC audio format") }
                converter = AVAudioConverter(from: input, to: output); converterKey = key
            }
            guard let converter, let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: 2048) else { throw FeedError.permanent("Cannot create AAC decoder") }
            let compressed = AVAudioCompressedBuffer(format: converter.inputFormat, packetCapacity: 1, maximumPacketSize: length - header)
            let count = length - header; _ = data.withUnsafeBytes { raw in memcpy(compressed.data, raw.baseAddress!.advanced(by: i + header), count) }; compressed.byteLength = UInt32(count); compressed.packetCount = 1
            compressed.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(count))
            var supplied = false; var error: NSError?
            converter.convert(to: output, error: &error) { _, status in if supplied { status.pointee = .noDataNow; return nil }; supplied = true; status.pointee = .haveData; return compressed }
            if let error { throw FeedError.download("AAC decode: \(error.localizedDescription)") }
            if output.frameLength > 0 { seconds += Double(output.frameLength) / rate; onBuffer?(output) }
            i += length
        }
        return seconds
    }
    private func decodeMP4(_ data: Data) async throws -> Double {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("antenna-batman-feed-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(UUID().uuidString + ".mp4"); try data.write(to: file); defer { try? FileManager.default.removeItem(at: file) }
        let asset = AVURLAsset(url: file)
        let tracks: [AVAssetTrack]
        do { tracks = try await asset.loadTracks(withMediaType: .audio) }
        catch is CancellationError { throw CancellationError() }
        catch { throw FeedError.download("fMP4 load failed: \(error.localizedDescription)") }
        guard let track = tracks.first else { throw FeedError.permanent("fMP4 has no audio track") }
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) }
        catch { throw FeedError.download("fMP4 reader failed: \(error.localizedDescription)") }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false]); reader.add(output)
        guard reader.startReading() else { throw FeedError.download((reader.error?.localizedDescription) ?? "fMP4 reader failed") }
        var seconds = 0.0
        while let sample = output.copyNextSampleBuffer() {
            guard let formatDesc = CMSampleBufferGetFormatDescription(sample), let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let format = AVAudioFormat(cmAudioFormatDescription: formatDesc)
            let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample)); guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { continue }; pcm.frameLength = frames
            let list = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList); guard let dest = list.first?.mData else { continue }
            let size = min(CMBlockBufferGetDataLength(block), Int(list[0].mDataByteSize)); CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: dest)
            seconds += Double(frames) / format.sampleRate; onBuffer?(pcm)
        }
        if reader.status == .failed { throw FeedError.download((reader.error?.localizedDescription) ?? "fMP4 decode failed") }; return seconds
    }
}
