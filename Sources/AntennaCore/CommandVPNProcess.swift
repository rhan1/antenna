import Foundation
import Darwin

/// One bounded output stream for stdout and stderr; no pipe is read to EOF.
/// A fresh shell process group allows timeout/cancellation to terminate children
/// even when the shell exits on TERM before its children do.
enum CommandVPNProcess {
    static func run(command: String, timeout: TimeInterval, log: CommandVPNLog) async throws {
        let cancellation = CommandVPNCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        try execute(command: command, timeout: timeout, log: log, cancellation: cancellation)
                        continuation.resume()
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { cancellation.cancel() }
    }

    private static func execute(command: String, timeout: TimeInterval, log: CommandVPNLog,
                                cancellation: CommandVPNCancellation) throws {
        if cancellation.isCanceled { throw CancellationError() }
        var descriptors: [Int32] = [0, 0]
        guard pipe(&descriptors) == 0 else { throw CommandVPNError.launchFailed(errno) }
        let reader = descriptors[0], writer = descriptors[1]
        defer { close(reader) }
        guard fcntl(reader, F_SETFL, fcntl(reader, F_GETFL) | O_NONBLOCK) != -1 else {
            let code = errno; close(writer); throw CommandVPNError.launchFailed(code)
        }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        let actionResult = posix_spawn_file_actions_init(&actions)
        guard actionResult == 0 else { close(writer); throw CommandVPNError.launchFailed(actionResult) }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let attrResult = posix_spawnattr_init(&attributes)
        guard attrResult == 0 else { close(writer); throw CommandVPNError.launchFailed(attrResult) }
        defer { posix_spawnattr_destroy(&attributes) }
        let setupResults = [
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0),
            posix_spawn_file_actions_adddup2(&actions, writer, STDOUT_FILENO),
            posix_spawn_file_actions_adddup2(&actions, writer, STDERR_FILENO),
            posix_spawn_file_actions_addclose(&actions, reader),
            posix_spawn_file_actions_addclose(&actions, writer),
            posix_spawnattr_setpgroup(&attributes, 0),
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        ]
        if let code = setupResults.first(where: { $0 != 0 }) {
            close(writer); throw CommandVPNError.launchFailed(code)
        }
        let words: [String] = ["/bin/zsh", "-lc", command]
        let arguments: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        let environment: [UnsafeMutablePointer<CChar>?] = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for pointer in arguments + environment { if let pointer { free(pointer) } }
        }
        var pid: pid_t = 0
        let spawnResult = arguments.withUnsafeBufferPointer { argv in
            environment.withUnsafeBufferPointer { env in
                posix_spawn(&pid, "/bin/zsh", &actions, &attributes, argv.baseAddress!, env.baseAddress!)
            }
        }
        close(writer)
        guard spawnResult == 0 else { throw CommandVPNError.launchFailed(spawnResult) }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var status: Int32 = 0
        var reaped = false
        do {
            while true {
                if cancellation.isCanceled { throw CancellationError() }
                if ProcessInfo.processInfo.systemUptime >= deadline { throw CommandVPNError.timedOut }
                try drain(reader, log: log)
                let result = waitpid(pid, &status, WNOHANG)
                if result == pid {
                    reaped = true
                    // Descendants may inherit the pipe. Drain only what's ready,
                    // then close it rather than waiting for their EOF forever.
                    try drain(reader, log: log)
                    guard status == 0 else {
                        let signal = status & 0x7f
                        throw CommandVPNError.commandFailed(signal == 0 ? (status >> 8) & 0xff : 128 + signal)
                    }
                    return
                }
                if result == -1 && errno != EINTR { throw CommandVPNError.launchFailed(errno) }
                usleep(10_000)
            }
        } catch {
            // Always signal the group, including after the leader was reaped.
            // Escalate unconditionally: a child can ignore TERM while its parent exits.
            kill(-pid, SIGTERM)
            let grace = ProcessInfo.processInfo.systemUptime + 0.15
            while ProcessInfo.processInfo.systemUptime < grace {
                try? drain(reader, log: log)
                if !reaped, waitpid(pid, &status, WNOHANG) == pid { reaped = true }
                usleep(10_000)
            }
            kill(-pid, SIGKILL)
            if !reaped {
                while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
            }
            try? drain(reader, log: log)
            throw error
        }
    }

    private static func drain(_ descriptor: Int32, log: CommandVPNLog) throws {
        var bytes = [UInt8](repeating: 0, count: 8192)
        // A producer can flood forever; bound each drain so deadlines are checked.
        for _ in 0..<16 {
            let count = read(descriptor, &bytes, bytes.count)
            if count > 0 { try log.append(Data(bytes.prefix(count))) }
            else if count == -1 && errno == EINTR { continue }
            else if count == 0 || errno == EAGAIN || errno == EWOULDBLOCK { return }
            else { throw CommandVPNError.launchFailed(errno) }
        }
    }
}

private final class CommandVPNCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var canceled = false
    var isCanceled: Bool { lock.withLock { canceled } }
    func cancel() { lock.withLock { canceled = true } }
}

/// Serialized by CommandVPNRuntime; bounded current file plus fixed backups.
/// Only command output is recorded, never templates, arguments, or credentials.
final class CommandVPNLog: @unchecked Sendable {
    private let file: URL
    private let maximumBytes: Int
    private let backups: Int
    private var handle: FileHandle?
    private var size: Int = 0

    init(directory: URL, maximumBytes: Int, backups: Int) throws {
        file = directory.appendingPathComponent("command-vpn.log")
        self.maximumBytes = maximumBytes
        self.backups = backups
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try open()
    }
    deinit { try? handle?.close() }

    func append(_ data: Data) throws {
        var offset = 0
        while offset < data.count {
            if size >= maximumBytes { try rotate() }
            let count = min(data.count - offset, maximumBytes - size)
            try handle?.write(contentsOf: data.subdata(in: offset..<(offset + count)))
            offset += count; size += count
        }
    }

    private func open() throws {
        if !FileManager.default.fileExists(atPath: file.path) {
            guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        handle = try FileHandle(forWritingTo: file)
        size = Int(try handle!.seekToEnd())
    }

    private func rotate() throws {
        try handle?.close(); handle = nil
        let manager = FileManager.default
        let oldest = file.appendingPathExtension(String(backups))
        if manager.fileExists(atPath: oldest.path) { try manager.removeItem(at: oldest) }
        if backups > 1 {
            for index in stride(from: backups - 1, through: 1, by: -1) {
                let source = file.appendingPathExtension(String(index))
                if manager.fileExists(atPath: source.path) {
                    try manager.moveItem(at: source, to: file.appendingPathExtension(String(index + 1)))
                }
            }
        }
        try manager.moveItem(at: file, to: file.appendingPathExtension("1"))
        try open()
    }
}
