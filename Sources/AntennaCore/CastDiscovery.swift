import Foundation
import Network

public struct CastDevice: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let model: String
    public let endpoint: NWEndpoint

    public init(id: String, name: String, model: String, endpoint: NWEndpoint) {
        self.id = id
        self.name = name
        self.model = model
        self.endpoint = endpoint
    }
}

@MainActor
public final class CastDiscovery {
    public private(set) var devices: [CastDevice] = []
    public var onChange: (([CastDevice]) -> Void)?

    private var browser: NWBrowser?
    private var generation = UUID()

    public init() {}

    deinit { browser?.cancel() }

    public func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_googlecast._tcp", domain: nil), using: .tcp)
        self.browser = browser
        let generation = self.generation
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            // The browser delivers updates on its start queue.
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                self.publish(Self.devices(from: results))
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                if case .failed = state { self.stop() }
            }
        }
        browser.start(queue: .main)
    }

    public func stop() {
        generation = UUID()
        browser?.cancel()
        browser = nil
        publish([])
    }

    private func publish(_ devices: [CastDevice]) {
        guard self.devices != devices else { return }
        self.devices = devices
        onChange?(devices)
    }

    private static func devices(from results: Set<NWBrowser.Result>) -> [CastDevice] {
        var byID: [String: (device: CastDevice, metadataCount: Int)] = [:]
        for result in results {
            guard case let .service(instance, type, domain, _) = result.endpoint else { continue }
            let record: NWTXTRecord
            if case .bonjour(let txt) = result.metadata {
                record = txt
            } else {
                record = NWTXTRecord()
            }
            let id = nonempty(record["id"]) ?? "\(instance).\(type).\(domain)"
            let name = nonempty(record["fn"])
            let model = nonempty(record["md"])
            let metadataCount = (name == nil ? 0 : 1) + (model == nil ? 0 : 1)
            let device = CastDevice(id: id, name: name ?? instance, model: model ?? "", endpoint: result.endpoint)
            // Prefer the advertisement with more metadata when a device appears on multiple interfaces.
            if let current = byID[id] {
                guard metadataCount > current.metadataCount ||
                    (metadataCount == current.metadataCount &&
                     device.endpoint.debugDescription < current.device.endpoint.debugDescription) else { continue }
            }
            byID[id] = (device, metadataCount)
        }
        return byID.values.map(\.device).sorted {
            let comparison = $0.name.localizedCaseInsensitiveCompare($1.name)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}
