import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol AvailabilityFetcher: Sendable {
    func fetch(_ request: URLRequest) async throws -> AvailabilityResponse
}

private final class AvailabilityRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        // Follow explicitly so redirects also obey the one-request-per-host limit.
        completionHandler(nil)
    }
}

private actor AvailabilityHostGate {
    static let shared = AvailabilityHostGate()
    private var hosts: Set<String> = []
    func acquire(_ host: String) async throws {
        while hosts.contains(host) { try await Task.sleep(nanoseconds: 20_000_000) }
        try Task.checkCancellation()
        hosts.insert(host)
    }
    func release(_ host: String) { hosts.remove(host) }
}

/// Ephemeral, cookie-free GETs with an eight-second total deadline, including redirects and body.
/// Bodies are bounded to 1 MiB: a stream returning video or an unbounded body cannot fill memory.
public struct HTTPAvailabilityFetcher: AvailabilityFetcher {
    private let session: URLSession
    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = AvailabilityPolicy.requestTimeout
        config.timeoutIntervalForResource = AvailabilityPolicy.requestTimeout
        config.httpMaximumConnectionsPerHost = 1
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        session = URLSession(configuration: config, delegate: AvailabilityRedirectDelegate(), delegateQueue: nil)
    }

    public func fetch(_ request: URLRequest) async throws -> AvailabilityResponse {
        try await withThrowingTaskGroup(of: AvailabilityResponse.self) { group in
            group.addTask { try await self.fetchRedirects(request) }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(AvailabilityPolicy.requestTimeout * 1_000_000_000))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let response = try await group.next() else { throw URLError(.badServerResponse) }
            return response
        }
    }

    private func fetchRedirects(_ original: URLRequest) async throws -> AvailabilityResponse {
        var request = original
        for _ in 0...5 {
            guard let url = request.url, let host = url.host?.lowercased(),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { throw URLError(.badURL) }
            try await AvailabilityHostGate.shared.acquire(host)
            do {
                let (bytes, response) = try await session.bytes(for: request)
                defer { bytes.task.cancel() }
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if [301, 302, 303, 307, 308].contains(http.statusCode),
                   let location = http.value(forHTTPHeaderField: "Location"),
                   let target = URL(string: location, relativeTo: url)?.absoluteURL {
                    bytes.task.cancel()
                    await AvailabilityHostGate.shared.release(host)
                    request.url = target
                    continue
                }
                if !(200..<300).contains(http.statusCode) {
                    bytes.task.cancel()
                    await AvailabilityHostGate.shared.release(host)
                    return AvailabilityResponse(statusCode: http.statusCode, body: Data())
                }
                var data = Data()
                for try await byte in bytes {
                    guard data.count < 1_048_576 else { throw URLError(.dataLengthExceedsMaximum) }
                    data.append(byte)
                }
                await AvailabilityHostGate.shared.release(host)
                return AvailabilityResponse(statusCode: http.statusCode, body: data)
            } catch {
                await AvailabilityHostGate.shared.release(host)
                throw error
            }
        }
        throw URLError(.httpTooManyRedirects)
    }
}
