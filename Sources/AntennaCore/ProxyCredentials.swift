import Foundation
import Darwin

/// Secrets have no printable or reflected representation.
public struct ProxyCredentials: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let username: String
    public let password: String
    public init(username: String, password: String) { self.username = username; self.password = password }
    public var description: String { "ProxyCredentials(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

public enum ProxyCredentialError: Error, LocalizedError {
    case unavailable, invalidKey
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "Could not access the private credentials file."
        case .invalidKey: return "Use a valid credential provider or two-letter country."
        }
    }
}

/// One file, explicitly selected by the caller. Reads fail closed; writes use a private temporary file and atomic rename.
public final class ProxyCredentialStore: @unchecked Sendable {
    public let file: URL
    private let lock = NSLock()
    private struct Contents: Codable {
        var nord: ProxyCredentials?
        var custom: [String: ProxyCredentials] = [:]
        init() {}
        enum CodingKeys: String, CodingKey { case nord, custom }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            nord = try c.decodeIfPresent(ProxyCredentials.self, forKey: .nord)
            custom = try c.decodeIfPresent([String: ProxyCredentials].self, forKey: .custom) ?? [:]
        }
    }
    public init(file: URL) { self.file = file }
    public static var defaultFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Antenna", isDirectory: true).appendingPathComponent("credentials.json")
    }
    private func key(_ value: String) throws -> String {
        if value == "nord" { return value }
        let code = normalizedCountryCode(value)
        guard code.utf8.count == 2, code.utf8.allSatisfy({ (65...90).contains($0) }) else { throw ProxyCredentialError.invalidKey }
        return code
    }
    public func read(key value: String) -> ProxyCredentials? {
        lock.lock(); defer { lock.unlock() }
        guard let k = try? key(value), let c = try? load() else { return nil }
        return k == "nord" ? c.nord : c.custom[k]
    }
    public func save(key value: String, username: String, password: String) throws {
        lock.lock(); defer { lock.unlock() }
        let k = try key(value)
        let directory = try openDirectory(create: true)
        close(directory)
        var contents = try load()
        let credential = ProxyCredentials(username: username, password: password)
        if k == "nord" { contents.nord = credential } else { contents.custom[k] = credential }
        try write(contents)
    }
    public func remove(key value: String) throws {
        lock.lock(); defer { lock.unlock() }
        let k = try key(value)
        let directory = try openDirectory(create: true)
        close(directory)
        var contents = try load()
        if k == "nord" { contents.nord = nil } else { contents.custom[k] = nil }
        try write(contents)
    }
    private func openDirectory(create: Bool) throws -> Int32 {
        let directory = file.deletingLastPathComponent()
        if create {
            do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
            catch { throw ProxyCredentialError.unavailable }
        }
        let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0, errno == ENOENT, !create { return -1 }
        guard fd >= 0 else { throw ProxyCredentialError.unavailable }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(),
              // An Antenna folder made by an earlier build may be group/world readable: tighten it instead of refusing.
              ((create || (info.st_mode & 0o077) != 0) ? fchmod(fd, 0o700) == 0 : true) else {
            close(fd); throw ProxyCredentialError.unavailable
        }
        return fd
    }
    private func load() throws -> Contents {
        let directory = try openDirectory(create: false)
        if directory < 0 { return Contents() }
        defer { close(directory) }
        let fd = openat(directory, file.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return Contents() }
        guard fd >= 0 else { throw ProxyCredentialError.unavailable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid(), (info.st_mode & 0o777) == 0o600,
              info.st_size > 0, info.st_size <= 1_048_576 else { throw ProxyCredentialError.unavailable }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw ProxyCredentialError.unavailable }
            if count == 0 { break }
            data.append(contentsOf: buffer.prefix(count))
            guard data.count <= 1_048_576 else { throw ProxyCredentialError.unavailable }
        }
        do { return try JSONDecoder().decode(Contents.self, from: data) }
        catch { throw ProxyCredentialError.unavailable }
    }
    private func write(_ contents: Contents) throws {
        let directory = try openDirectory(create: true)
        defer { close(directory) }
        let name = ".credentials-\(UUID().uuidString).tmp"
        let fd = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw ProxyCredentialError.unavailable }
        defer { close(fd); unlinkat(directory, name, 0) }
        guard fchmod(fd, 0o600) == 0 else { throw ProxyCredentialError.unavailable }
        let data: Data
        do { data = try JSONEncoder().encode(contents) } catch { throw ProxyCredentialError.unavailable }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw ProxyCredentialError.unavailable }
                offset += count
            }
        }
        guard fsync(fd) == 0, renameat(directory, name, directory, file.lastPathComponent) == 0 else { throw ProxyCredentialError.unavailable }
        _ = fsync(directory)
    }
}

extension ProxyConfig: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "ProxyConfig(\(scheme.rawValue)://\(host):\(port), auth: \(username == nil ? "none" : "<redacted>"))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["host": host, "port": port, "scheme": scheme.rawValue]) }
}
