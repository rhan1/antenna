#!/usr/bin/env swift
import Foundation

// Secrets remain in memory and travel to git only on standard input.
// Only match counts are reported, including the tracked positive control.
// No credential file is opened unless --credentials-file PATH is explicit.
let args = Array(CommandLine.arguments.dropFirst())
var credentialsFile: URL?
var positiveControlOnly = false
var index = 0
while index < args.count {
    switch args[index] {
    case "--positive-control-only": positiveControlOnly = true
    case "--credentials-file":
        guard credentialsFile == nil, index + 1 < args.count, !args[index + 1].hasPrefix("--"), !args[index + 1].isEmpty else {
            print("credential_file_argument_invalid"); exit(2)
        }
        index += 1
        credentialsFile = URL(fileURLWithPath: args[index])
    default: print("audit_argument_invalid"); exit(2)
    }
    index += 1
}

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
if positiveControlOnly { exit(0) }
guard let credentialsFile else {
    print("credential_file_required; secret_match_counts_not_measured")
    exit(2)
}
struct AuditCredentials: Decodable {
    let username: String
    let password: String
}
struct AuditCredentialFile: Decodable {
    let nord: AuditCredentials?
    let custom: [String: AuditCredentials]?
}
guard let data = try? Data(contentsOf: credentialsFile),
      let file = try? JSONDecoder().decode(AuditCredentialFile.self, from: data) else {
    print("credential_read_unavailable; secret_match_counts_not_measured")
    exit(2)
}
let credentials = (file.nord.map { [$0] } ?? []) + (file.custom ?? [:]).sorted { $0.key < $1.key }.map(\.value)
guard !credentials.isEmpty, credentials.allSatisfy({ item in
    [item.username, item.password].allSatisfy { !$0.isEmpty && !$0.contains("\n") && !$0.contains("\r") && !$0.contains("\0") }
}) else { print("credential_file_invalid; secret_match_counts_not_measured"); exit(2) }
var usernameMatches = 0
var passwordMatches = 0
for item in credentials {
    guard let first = countMatches(item.username), let second = countMatches(item.password) else { print("git_scan_failed"); exit(2) }
    usernameMatches += first
    passwordMatches += second
}
print("credential_pairs=\(credentials.count) username_matches=\(usernameMatches) password_matches=\(passwordMatches)")
exit(usernameMatches == 0 && passwordMatches == 0 ? 0 : 1)
