import Foundation

/// Explicit, read-only developer gate. Credentials never leave this process except on git's stdin.
enum CastCredentialAudit {
    static func runIfRequested(options: LaunchOptions, arguments: [String]) -> Int32? {
        guard arguments.contains("--audit-credentials") else { return nil }
        func fail(_ reason: String) -> Int32 { print("{\"auditError\":\"\(reason)\"}"); return 2 }
        guard options.muted, let file = options.credentialsFile,
              let index = arguments.firstIndex(of: "--audit-repository"), index + 1 < arguments.count else {
            return fail("Explicit muted mode, credentials file and repository are required")
        }
        let repository = arguments[index + 1]
        struct Credential: Decodable { let username: String; let password: String }
        struct Contents: Decodable { let nord: Credential?; let custom: [String: Credential]? }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
              let contents = try? JSONDecoder().decode(Contents.self, from: data) else {
            return fail("Credential read failed")
        }
        let pairs = (contents.nord.map { [$0] } ?? []) + Array((contents.custom ?? [:]).values)
        guard !pairs.isEmpty, pairs.allSatisfy({ pair in
            [pair.username, pair.password].allSatisfy { !$0.isEmpty && !$0.contains("\n") && !$0.contains("\r") && !$0.contains("\0") }
        }) else { return fail("Credential data is invalid") }
        func git(_ args: [String], input: Data? = nil) -> (Int32, Data)? {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", repository] + args
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardInput = input == nil ? FileHandle.nullDevice : pipe
            do { try process.run() } catch { return nil }
            if let input { pipe.fileHandleForWriting.write(input); try? pipe.fileHandleForWriting.close() }
            let bytes = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, bytes)
        }
        guard let revisions = git(["rev-list", "--all"]), revisions.0 == 0 else { return fail("History scan failed") }
        let commits = String(decoding: revisions.1, as: UTF8.self).split(separator: "\n").map(String.init)
        func matches(_ pattern: String) -> Int? {
            var total = 0
            for commit in commits {
                guard let result = git(["grep", "-a", "-F", "-c", "-f", "-", commit, "--"], input: Data((pattern + "\n").utf8)),
                      result.0 == 0 || result.0 == 1 else { return nil }
                for line in String(decoding: result.1, as: UTF8.self).split(separator: "\n") {
                    guard let value = line.split(separator: ":").last.flatMap({ Int($0) }) else { return nil }
                    total += value
                }
            }
            return total
        }
        guard let positive = matches("Antenna"), positive > 0,
              let negative = matches(UUID().uuidString), negative == 0 else { return fail("Audit controls failed") }
        var usernames = 0, passwords = 0
        for pair in pairs {
            guard let u = matches(pair.username), let p = matches(pair.password) else { return fail("Secret scan failed") }
            usernames += u; passwords += p
        }
        let fields: [String: Int] = ["credentialPairs": pairs.count, "usernameMatches": usernames,
            "passwordMatches": passwords, "positiveControlMatches": positive, "negativeControlMatches": negative,
            "commitsScanned": commits.count]
        guard let bytes = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return 2 }
        print(String(decoding: bytes, as: UTF8.self))
        return usernames == 0 && passwords == 0 ? 0 : 1
    }
}
