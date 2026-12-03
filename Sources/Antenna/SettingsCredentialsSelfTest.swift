import Foundation
import AntennaCore

/// File-only fixtures for the main self-test parser. The caller supplies a temporary JSON file.
/// Separate save/read phases permit a rebuild between processes; the caller owns final cleanup.
@MainActor enum SettingsSelfTest {
    static func credentials(phase: String, file: URL) -> Bool {
        guard ["save", "read", "delete"].contains(phase), file.pathExtension == "json",
              isTemporaryLocation(file) else { return false }
        let store = ProxyCredentialStore(file: file)
        do {
            switch phase {
            case "save":
                try store.save(key: "nord", username: "fake-user", password: "fake-password")
                return true
            case "read":
                guard let item = store.read(key: "nord") else { return false }
                // Only a boolean may leave this helper; credentials never enter output.
                return item.username == "fake-user" && item.password == "fake-password"
            case "delete":
                try store.remove(key: "nord")
                return store.read(key: "nord") == nil
            default: return false
            }
        } catch { return false }
    }
    static func isTemporaryLocation(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let components = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let roots = [FileManager.default.temporaryDirectory, URL(fileURLWithPath: "/tmp", isDirectory: true)]
        return roots.contains { root in
            let rootComponents = root.standardizedFileURL.resolvingSymlinksInPath().pathComponents
            return components.starts(with: rootComponents)
        }
    }
}
