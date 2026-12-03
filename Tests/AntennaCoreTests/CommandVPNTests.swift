import XCTest
import Darwin
@testable import AntennaCore

final class CommandVPNTests: XCTestCase {
    private final class Fixture: @unchecked Sendable {
        let root: URL
        let events: URL
        let logs: URL
        init() throws {
            let base = ProcessInfo.processInfo.environment["ANTENNA_COMMAND_TEST_ROOT"]
                .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
            root = base.appendingPathComponent("command-vpn-\(UUID().uuidString)", isDirectory: true)
            events = root.appendingPathComponent("events.txt")
            logs = root.appendingPathComponent("logs", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: root) }
        func script(_ body: String) throws -> String {
            let file = root.appendingPathComponent("fake-\(UUID().uuidString).zsh")
            try ("#!/bin/zsh\n" + body + "\n").write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            return Self.quote(file.path)
        }
        func provider(extra: String = "") throws -> CommandVPNProvider {
            let fake = try script("printf '%s:%s\\n' \"$1\" \"$2\" >> \(Self.quote(events.path))\n" + extra)
            return CommandVPNProvider(connectTemplate: fake + " connect {country}", restoreCommand: fake + " restore")
        }
        func recorded() -> String { (try? String(contentsOf: events, encoding: .utf8)) ?? "" }
        static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    }

    private final class Countries: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String?]
        private var count = 0
        init(_ values: [String?]) { self.values = values }
        func next() -> String? {
            lock.withLock {
                count += 1
                return values.count > 1 ? values.removeFirst() : values.first ?? nil
            }
        }
        var calls: Int { lock.withLock { count } }
    }

    private func expectError(_ expected: CommandVPNError, _ operation: () async throws -> Void,
                             file: StaticString = #filePath, line: UInt = #line) async {
        do { try await operation(); XCTFail("Expected \(expected)", file: file, line: line) }
        catch { XCTAssertEqual(error as? CommandVPNError, expected, file: file, line: line) }
    }

    func testConnectAndRestoreOnLeavingRedGreen() async throws {
        let fixture = try Fixture()
        let countries = Countries(["US"])
        let runtime = CommandVPNRuntime(logDirectory: fixture.logs, publicCountry: { countries.next() })
        try await runtime.restore()
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.logs.path))
        let provider = try fixture.provider()
        await expectError(.invalidCountry) { try await runtime.connect(provider: provider, country: "US; rm -rf x") }
        XCTAssertEqual(fixture.recorded(), "")
        XCTAssertEqual(countries.calls, 0)
        print("R3 RED country='US; rm -rf x' rejected; command calls=0; country lookups=0")
        let country = try await runtime.connect(provider: provider, country: " us ")
        XCTAssertEqual(country, "US")
        XCTAssertEqual(fixture.recorded(), "connect:US\n")
        try await runtime.restore() // caller leaves the routed channel / disables / quits
        try await runtime.restore() // idempotent after a successful restore
        XCTAssertEqual(fixture.recorded(), "connect:US\nrestore:\n")
        print("R3 GREEN fake arguments='connect:US\\nrestore:\\n'; restore calls=1")
    }

    func testAliasesAndAllPlaceholdersUseNormalizedASCII() async throws {
        let fixture = try Fixture()
        let fake = try fixture.script("printf '%s:%s\\n' \"$1\" \"$2\" >> \(Fixture.quote(fixture.events.path))")
        let runtime = CommandVPNRuntime(logDirectory: fixture.logs, publicCountry: { "GB\n" })
        let provider = CommandVPNProvider(connectTemplate: fake + " '{country}' {country}")
        let result = try await runtime.connect(provider: provider, country: "uk")
        XCTAssertEqual(result, "GB")
        XCTAssertEqual(fixture.recorded(), "GB:GB\n")
        try await runtime.restore()
    }

    func testInvalidConfigurationNeverLaunchesOrLooksUp() async throws {
        let fixture = try Fixture()
        let countries = Countries(["US"])
        let runtime = CommandVPNRuntime(logDirectory: fixture.logs, publicCountry: { countries.next() })
        let good = try fixture.provider()
        for invalid in ["", "USA", "1S", "U;", "ＵＳ", "US\n", "US$(false)", "US; rm -rf x"] {
            await expectError(.invalidCountry) { try await runtime.connect(provider: good, country: invalid) }
        }
        for template in ["", " \n", "echo saved-without-placeholder"] {
            await expectError(.missingCommand) {
                try await runtime.connect(provider: CommandVPNProvider(connectTemplate: template), country: "US")
            }
        }
        for timeout in [0.0, -1.0, .infinity, .nan] {
            await expectError(.invalidTimeout) { try await runtime.connect(provider: good, country: "US", timeout: timeout) }
        }
        XCTAssertEqual(fixture.recorded(), "")
        XCTAssertEqual(countries.calls, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.logs.path))
        try await runtime.connect(provider: good, country: "US")
        XCTAssertEqual(fixture.recorded(), "connect:US\n")
        try await runtime.restore()
    }

    func testFreshLookupPollsUntilTargetAndRepeatsOnNextConnect() async throws {
        let fixture = try Fixture()
        let countries = Countries(["VN", nil, "US"])
        let runtime = CommandVPNRuntime(logDirectory: fixture.logs, publicCountry: { countries.next() },
                                        verificationTimeout: 1, pollInterval: 0.01)
        let provider = try fixture.provider()
        try await runtime.connect(provider: provider, country: "US")
        XCTAssertEqual(countries.calls, 3)
        try await runtime.connect(provider: provider, country: "US")
        XCTAssertEqual(countries.calls, 4) // no cached success
        XCTAssertEqual(fixture.recorded(), "connect:US\nrestore:\nconnect:US\n")
        try await runtime.restore()
        print("R3 GREEN country responses=[VN,nil,US]; next connect performs fresh lookup")
    }

    func testWrongCountryTimesOutAndKeepsRestore() async throws {
        let fixture = try Fixture()
        let countries = Countries(["VN"])
        let runtime = CommandVPNRuntime(logDirectory: fixture.logs, publicCountry: { countries.next() },
                                        verificationTimeout: 0.2, pollInterval: 0.02)
        let provider = try fixture.provider()
        let start = ProcessInfo.processInfo.systemUptime
        await expectError(.countryNotVerified("US")) { try await runtime.connect(provider: provider, country: "US") }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 3)
        XCTAssertGreaterThan(countries.calls, 0)
        try await runtime.restore()
        XCTAssertEqual(fixture.recorded(), "connect:US\nrestore:\n")
        print("R3 RED public country=VN never permits US playback; restore remains available")
    }

    private final class SuspendedLookup: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String?, Never>?
        private var entered = false
        private var completed = false
        var isWaiting: Bool { lock.withLock { entered && !completed } }
        func wait() async -> String? {
            await withCheckedContinuation { continuation in
                let alreadyCompleted = lock.withLock {
                    entered = true
                    if completed { return true }
                    self.continuation = continuation
                    return false
                }
                if alreadyCompleted { continuation.resume(returning: "US") }
            }
        }
        func complete() {
            let waiting = lock.withLock {
                completed = true
                let waiting = continuation
                continuation = nil
                return waiting
            }
            waiting?.resume(returning: "US")
        }
    }

    func testHangingLookupCannotExtendVerificationDeadline() async throws {
        let fixture = try Fixture()
        let lookup = SuspendedLookup()
        // A fallback releases a broken implementation instead of hanging the suite.
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { lookup.complete() }
        defer { lookup.complete() }
        let runtime = CommandVPNRuntime(logDirectory: fixture.logs, publicCountry: { await lookup.wait() },
                                        verificationTimeout: 0.1)
        await expectError(.countryNotVerified("US")) {
            try await runtime.connect(provider: fixture.provider(), country: "US")
        }
        // Prove connect returned while the noncooperative lookup is still suspended.
        // Shell startup latency does not count against the verification deadline.
        XCTAssertTrue(lookup.isWaiting)
        lookup.complete()
        try await runtime.restore()
        print("R3 RED suspended lookup still waiting when verification deadline returns")
    }

    func testNonzeroCommandSkipsLookupAndRestores() async throws {
        let fixture = try Fixture()
        let countries = Countries(["US"])
        let fake = try fixture.script("""
        printf '%s:%s\\n' "$1" "$2" >> \(Fixture.quote(fixture.events.path))
        if [[ "$1" == connect ]]; then exit 7; fi
        """)
        let provider = CommandVPNProvider(connectTemplate: fake + " connect {country}", restoreCommand: fake + " restore")
        let runtime = CommandVPNRuntime(logDirectory: fixture.logs, publicCountry: { countries.next() })
        await expectError(.commandFailed(7)) { try await runtime.connect(provider: provider, country: "US") }
        XCTAssertEqual(countries.calls, 0)
        try await runtime.restore()
        XCTAssertEqual(fixture.recorded(), "connect:US\nrestore:\n")
    }

    func testTimeoutKillsTermIgnoringDescendantsAndAllowsRestore() async throws {
        let fixture = try Fixture()
        let pidFile = fixture.root.appendingPathComponent("child.pid")
        let child = try fixture.script("""
        trap '' TERM
        print -r -- "$$" > \(Fixture.quote(pidFile.path))
        while true; do /bin/sleep 0.1; done
        """)
        let parent = try fixture.script("""
        \(child) &
        wait
        """)
        let restore = try fixture.script("print restored >> \(Fixture.quote(fixture.events.path))")
        let countries = Countries(["US"])
        let runtime = CommandVPNRuntime(logDirectory: fixture.logs, publicCountry: { countries.next() })
        let provider = CommandVPNProvider(connectTemplate: parent + " {country}", restoreCommand: restore)
        let task = Task { try await runtime.connect(provider: provider, country: "US", timeout: 5) }
        let pid = try await waitForPID(pidFile)
        XCTAssertEqual(kill(pid, 0), 0) // positive control: child was alive before timeout
        await expectError(.timedOut) { _ = try await task.value }
        XCTAssertTrue(awaitGone(pid))
        XCTAssertEqual(countries.calls, 0)
        try await runtime.restore()
        XCTAssertEqual(fixture.recorded(), "restored\n")
        print("R3 RED hanging fake script timed out; live TERM-ignoring child terminated; GREEN restore ran")
    }

    func testCancellationKillsDescendantsAndRestores() async throws {
        let fixture = try Fixture()
        let pidFile = fixture.root.appendingPathComponent("child.pid")
        let child = try fixture.script("""
        trap '' TERM
        print -r -- "$$" > \(Fixture.quote(pidFile.path))
        while true; do /bin/sleep 0.1; done
        """)
        let parent = try fixture.script(child + " &\nwait")
        let restore = try fixture.script("print restored >> \(Fixture.quote(fixture.events.path))")
        let runtime = CommandVPNRuntime(logDirectory: fixture.logs, publicCountry: { "US" })
        let provider = CommandVPNProvider(connectTemplate: parent + " {country}", restoreCommand: restore)
        let task = Task { try await runtime.connect(provider: provider, country: "US", timeout: 20) }
        let pid = try await waitForPID(pidFile)
        XCTAssertEqual(kill(pid, 0), 0)
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(awaitGone(pid))
        try await runtime.restore()
        XCTAssertEqual(fixture.recorded(), "restored\n")
    }

    func testOutputFloodDrainsBothStreamsAndRotatesWithinBounds() async throws {
        let fixture = try Fixture()
        let fake = try fixture.script("""
        for ((i=0; i<12000; i++)); do
            printf 'stdout-record-012345678901234567890123456789\\n'
            printf 'stderr-record-012345678901234567890123456789\\n' >&2
        done
        print stdout-end
        print stderr-end >&2
        """)
        let runtime = CommandVPNRuntime(logDirectory: fixture.logs, publicCountry: { "US" },
                                        maximumLogBytes: 4096, logBackups: 2)
        try await runtime.connect(provider: CommandVPNProvider(connectTemplate: fake + " {country}"), country: "US", timeout: 10)
        let files = try FileManager.default.contentsOfDirectory(at: fixture.logs, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 3) // positive control: rotation actually occurred
        let data = try files.map { try Data(contentsOf: $0) }
        XCTAssertTrue(data.allSatisfy { $0.count <= 4096 })
        let output = data.map { String(decoding: $0, as: UTF8.self) }.joined()
        XCTAssertTrue(output.contains("stdout-end"))
        XCTAssertTrue(output.contains("stderr-end"))
        print("R3 GREEN >1 MB stdout+stderr drained; 3 log files, each <=4096 bytes; both end markers present")
    }

    func testOutputFloodStillObservesTimeout() async throws {
        let fixture = try Fixture()
        let fake = try fixture.script("while true; do printf 'infinite-output-012345678901234567890123456789\\n'; done")
        let runtime = CommandVPNRuntime(logDirectory: fixture.logs, publicCountry: { "US" }, maximumLogBytes: 8192, logBackups: 1)
        let start = ProcessInfo.processInfo.systemUptime
        await expectError(.timedOut) {
            try await runtime.connect(provider: CommandVPNProvider(connectTemplate: fake + " {country}"), country: "US", timeout: 3)
        }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 6)
        let files = try FileManager.default.contentsOfDirectory(at: fixture.logs, includingPropertiesForKeys: nil)
        let bytes = try files.reduce(0) { try $0 + Data(contentsOf: $1).count }
        XCTAssertGreaterThan(bytes, 0) // positive control: the flood really started
    }

    func testFailedRestoreIsRetriedBeforeNewConnection() async throws {
        let fixture = try Fixture()
        let marker = fixture.root.appendingPathComponent("allow-restore")
        let fake = try fixture.script("""
        printf '%s:%s\\n' "$1" "$2" >> \(Fixture.quote(fixture.events.path))
        if [[ "$1" == restore && ! -f \(Fixture.quote(marker.path)) ]]; then exit 9; fi
        """)
        let provider = CommandVPNProvider(connectTemplate: fake + " connect {country}", restoreCommand: fake + " restore")
        let runtime = CommandVPNRuntime(logDirectory: fixture.logs, publicCountry: { "US" })
        try await runtime.connect(provider: provider, country: "US")
        await expectError(.commandFailed(9)) { try await runtime.restore() }
        await expectError(.commandFailed(9)) { try await runtime.connect(provider: provider, country: "US") }
        XCTAssertEqual(fixture.recorded(), "connect:US\nrestore:\nrestore:\n")
        try Data().write(to: marker)
        try await runtime.connect(provider: provider, country: "US")
        try await runtime.restore()
        XCTAssertEqual(fixture.recorded(), "connect:US\nrestore:\nrestore:\nrestore:\nconnect:US\nrestore:\n")
    }

    func testLogFailurePreventsCommandExecution() async throws {
        let fixture = try Fixture()
        try Data("not a directory".utf8).write(to: fixture.logs)
        let runtime = CommandVPNRuntime(logDirectory: fixture.logs, publicCountry: { "US" })
        do { try await runtime.connect(provider: fixture.provider(), country: "US"); XCTFail("Expected log failure") }
        catch { XCTAssertFalse(error is CommandVPNError) }
        XCTAssertEqual(fixture.recorded(), "")
    }

    private func waitForPID(_ file: URL) async throws -> pid_t {
        let end = ProcessInfo.processInfo.systemUptime + 10
        while ProcessInfo.processInfo.systemUptime < end {
            if let text = try? String(contentsOf: file, encoding: .utf8), let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 {
                return pid
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CocoaError(.fileReadUnknown)
    }

    private func awaitGone(_ pid: pid_t) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + 2
        while ProcessInfo.processInfo.systemUptime < end {
            if kill(pid, 0) == -1 && errno == ESRCH { return true }
            usleep(10_000)
        }
        return false
    }
}
