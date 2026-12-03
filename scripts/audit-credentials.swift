#!/usr/bin/env swift
import Foundation
import Security

// Secrets remain in memory and travel to git only on standard input.
// Only match counts are reported, including the tracked positive control.
func capture(_ arguments: [String], input: Data? = nil) -> (Int32, Data) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    if let input {
        let pipe = Pipe()
        process.standardInput = pipe
        do { try process.run() } catch { return (-1, Data()) }
        pipe.fileHandleForWriting.write(input)
        try? pipe.fileHandleForWriting.close()
    } else {
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, Data()) }
    }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, data)
}
let revisions = capture(["rev-list", "--all"])
guard revisions.0 == 0 else { print("git_revision_scan_failed"); exit(2) }
let commits = String(decoding: revisions.1, as: UTF8.self).split(separator: "\n").map(String.init)
func countMatches(_ pattern: String) -> Int? {
    var count = 0
    for commit in commits {
        let result = capture(["grep", "-a", "-F", "-c", "-f", "-", commit, "--"], input: Data((pattern + "\n").utf8))
        guard result.0 == 0 || result.0 == 1 else { return nil }
        for line in String(decoding: result.1, as: UTF8.self).split(separator: "\n") {
            guard let countText = line.split(separator: ":").last, let matches = Int(countText) else { return nil }
            count += matches
        }
    }
    return count
}
guard let positive = countMatches("Antenna"), positive > 0 else { print("positive_control_failed"); exit(2) }
print("positive_control_matches=\(positive)")
if CommandLine.arguments.contains("--positive-control-only") { exit(0) }
SecKeychainSetUserInteractionAllowed(false)
var result: CFTypeRef?
let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "antenna-nord-proxy", kSecMatchLimit as String: kSecMatchLimitOne,
    kSecReturnAttributes as String: true, kSecReturnData as String: true]
guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let item = result as? [String: Any], let username = item[kSecAttrAccount as String] as? String,
      let bytes = item[kSecValueData as String] as? Data,
      let password = String(data: bytes, encoding: .utf8), !username.isEmpty, !password.isEmpty else {
    print("credential_read_unavailable; secret_match_counts_not_measured")
    exit(2)
}
guard let first = countMatches(username), let second = countMatches(password) else { print("git_scan_failed"); exit(2) }
print("\(first) \(second)")
exit(first == 0 && second == 0 ? 0 : 1)
