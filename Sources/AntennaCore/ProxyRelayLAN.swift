import CryptoKit
import Darwin
import Foundation
import IOKit.pwr_mgt
import Network
import SystemConfiguration

/// A single cast's listener and URL namespace. Mutable state is confined to the relay queue.
final class ProxyRelayLAN: @unchecked Sendable {
    let listener: NWListener
    private let address: IPv4Address
    private let token: String
    private let signingKey = SymmetricKey(size: .bits256)
    private var assertion: IOPMAssertionID?

    static let corsHeaders = "Access-Control-Allow-Origin: *\r\n"
        + "Access-Control-Expose-Headers: Content-Range, Accept-Ranges\r\n"
    static let preflightHeaders = corsHeaders + "Access-Control-Allow-Methods: GET, HEAD, OPTIONS\r\n"
        + "Access-Control-Allow-Headers: Range\r\nAccess-Control-Allow-Private-Network: true\r\n"

    init(ipv4: String?) throws {
        let candidate = if let ipv4 { IPv4Address(ipv4) } else { Self.currentAddress() }
        guard let candidate, Self.isUnicast(candidate) else { throw URLError(.cannotFindHost) }
        address = candidate
        var random = SystemRandomNumberGenerator()
        token = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &random)) }.joined()

        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(address), port: .any)
        if address.isLoopback { parameters.requiredInterfaceType = .loopback }
        listener = try NWListener(using: parameters, on: .any)
    }

    var isActive: Bool { assertion != nil }

    func preventIdleSleep() throws {
        var id = IOPMAssertionID(kIOPMNullAssertionID)
        let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn), "Antenna routed casting" as CFString, &id)
        guard result == kIOReturnSuccess else { throw NSError(domain: NSMachErrorDomain, code: Int(result)) }
        assertion = id
    }

    func stop() {
        listener.cancel()
        if let assertion {
            IOPMAssertionRelease(assertion)
            self.assertion = nil
        }
    }

    deinit { stop() }

    func url(for remote: URL, port: UInt16) -> URL {
        // The path token grants access to the cast. A separate signing key authorizes only
        // the selected stream and the resources emitted by the playlist rewriter.
        let signature = HMAC<SHA256>.authenticationCode(for: Data(remote.absoluteString.utf8), using: signingKey)
        let code = ProxyRelay.base64URL(Data(signature))
        return URL(string: "http://\(address.debugDescription):\(port)/\(token)/\(code)\(ProxyRelay.relayPath(for: remote))")!
    }

    func remoteURL(fromPath path: String) -> URL? {
        guard ProxyRelay.hasValidLANToken(in: path, expectedToken: token) else { return nil }
        let afterToken = path.dropFirst(token.utf8.count + 2)
        guard let slash = afterToken.firstIndex(of: "/"),
              let signature = ProxyRelay.decodeBase64URL(afterToken[..<slash]),
              let remote = ProxyRelay.remoteURL(fromPath: String(afterToken[slash...])), remote.host != nil,
              HMAC<SHA256>.isValidAuthenticationCode(signature, authenticating: Data(remote.absoluteString.utf8),
                                                     using: signingKey) else { return nil }
        return remote
    }

    private static func isUnicast(_ address: IPv4Address) -> Bool {
        // Zero, multicast and reserved addresses are never suitable listener endpoints.
        address.rawValue.first.map { (1..<224).contains($0) } ?? false
    }

    private static func currentAddress() -> IPv4Address? {
        // Prefer the macOS primary IPv4 route if it is on a LAN interface. A VPN can be
        // primary, so fall back to an active Ethernet, Wi-Fi, bridge, VLAN or bond interface.
        let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let primary = state?["PrimaryInterface"] as? String
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let interfaces else { return nil }
        defer { freeifaddrs(interfaces) }

        var candidates: [(name: String, address: IPv4Address)] = []
        var next: UnsafeMutablePointer<ifaddrs>? = interfaces
        while let entry = next {
            let interface = entry.pointee
            next = interface.ifa_next
            let name = String(cString: interface.ifa_name)
            let flags = Int32(bitPattern: interface.ifa_flags)
            guard flags & (IFF_UP | IFF_RUNNING) == (IFF_UP | IFF_RUNNING),
                  flags & (IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
                  ["en", "bridge", "vlan", "bond"].contains(where: name.hasPrefix),
                  let socket = interface.ifa_addr, socket.pointee.sa_family == AF_INET else { continue }
            let ip = socket.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            guard let address = withUnsafeBytes(of: ip, { IPv4Address(Data($0)) }),
                  isUnicast(address), !address.isLoopback else { continue }
            candidates.append((name, address))
        }
        if let preferred = candidates.first(where: { $0.name == primary && !$0.address.isLinkLocal }) {
            return preferred.address
        }
        return candidates.min { lhs, rhs in
            if lhs.address.isLinkLocal != rhs.address.isLinkLocal { return !lhs.address.isLinkLocal }
            if lhs.name.hasPrefix("en") != rhs.name.hasPrefix("en") { return lhs.name.hasPrefix("en") }
            return lhs.name.compare(rhs.name, options: .numeric) == .orderedAscending
        }?.address
    }
}
