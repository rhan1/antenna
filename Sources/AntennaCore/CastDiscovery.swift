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

/// What the Cast menu says while no TV is listed.
public enum CastSearch: String, Sendable {
    case searching = "Searching for TVs…"
    case empty = "No TVs found"
    case blocked = "Allow Local Network in System Settings"
}

@MainActor
public final class CastDiscovery {
    public private(set) var devices: [CastDevice] = []
    public var onChange: (([CastDevice]) -> Void)?
    public private(set) var search = CastSearch.searching { didSet { if search != oldValue { onSearchChange?(search) } } }
    public var onSearchChange: ((CastSearch) -> Void)?
    /// Delayed work; a test replaces it to drive time by hand.
    public var runLater: (TimeInterval, DispatchWorkItem) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }
    private static let searchLimit: TimeInterval = 10
    private var timeLimit: DispatchWorkItem?

    private(set) var browser: NWBrowser?
    /// A test searches for a kind of service no TV offers.
    var serviceType = "_googlecast._tcp"
    private var generation = UUID()

    public init() {}

    deinit { browser?.cancel() }

    /// Starts to search, and again after a search that failed or was refused.
    public func start() {
        if search == .blocked { stop() }
        guard browser == nil else { return }
        search = .searching
        waitForTVs()
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: serviceType, domain: nil), using: .tcp)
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
                self.handle(state)
            }
        }
        browser.start(queue: .main)
    }

    func handle(_ state: NWBrowser.State) {
        switch state {
        case .failed(let error):
            stop()
            search = Self.refused(error) ? .blocked : .empty
        case .waiting(let error) where Self.refused(error):
            search = .blocked
        case .ready where search == .blocked:
            search = .searching
            waitForTVs()
        default: break
        }
    }

    /// kDNSServiceErr_PolicyDenied: Local Network is off for Antenna.
    private static func refused(_ error: NWError) -> Bool {
        if case .dns(let code) = error { return code == -65570 }
        return false
    }

    private func waitForTVs() {
        timeLimit?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.search == .searching else { return }
                self.search = .empty
            }
        }
        timeLimit = work
        runLater(Self.searchLimit, work)
    }

    public func stop() {
        timeLimit?.cancel()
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
