import Foundation

/// Resolves a symbolic guide-directory reference using the catalog's source channel IDs.
/// Addresses and provider labels stay in the remote catalog rather than the application.
public actor GuideDirectoryResolver {
    public static let shared = GuideDirectoryResolver()
    /// When the big list was last fetched; it is not fetched again within six hours, whatever fails.
    private var fetchedAt = Date.distantPast
    private var inFlight: Task<String, Error>?
    private var directory: String?

    private let fetcher: any CatalogFetcher
    private let folderFile: URL?

    public init(fetcher: any CatalogFetcher = HTTPCatalogFetcher(), folderFile: URL? = nil) {
        self.fetcher = fetcher
        self.folderFile = folderFile
    }

    private static func isValidFolder(_ name: String) -> Bool {
        !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    /// Uses the saved folder name. The big list is fetched only without one, or when `failed`, the address made from it, did not work.
    public func resolve(_ reference: URL, afterFailureOf failed: URL? = nil) async throws -> URL {
        guard reference.host == "iptv-org.github.io", reference.path == "/api/guides.json",
              let fragment = reference.fragment, fragment.hasPrefix("directory-") else { return reference }
        let file = String(fragment.dropFirst("directory-".count))
        guard !file.isEmpty, file.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            throw URLError(.badURL)
        }
        func address(_ folder: String) -> URL? { URL(string: "https://i.mjh.nz/\(folder)/\(file).xml.gz") }
        if directory == nil, let folderFile, let saved = try? String(contentsOf: folderFile, encoding: .utf8), Self.isValidFolder(saved) {
            directory = saved
        }
        let moved = failed != nil && directory.flatMap(address) == failed && Date().timeIntervalSince(fetchedAt) >= 6 * 60 * 60
        if directory == nil || moved {
            let task: Task<String, Error>
            if let existing = inFlight { task = existing }
            else {
                let fetcher = self.fetcher
                task = Task {
                    struct Entry: Decodable { let site: String?; let site_id: String? }
                    let data = try await fetcher.fetch("guides")
                    let entries = try JSONDecoder().decode([Entry].self, from: data)
                    guard let entry = entries.first(where: {
                        $0.site == "i.mjh.nz" && ($0.site_id?.hasSuffix("#GBBA3300033C2") ?? false)
                    }), let folder = entry.site_id?.split(separator: "/").first.map(String.init), Self.isValidFolder(folder) else {
                        throw URLError(.resourceUnavailable)
                    }
                    return folder
                }
                inFlight = task
            }
            do { directory = try await task.value; fetchedAt = Date(); inFlight = nil; save() }
            catch { inFlight = nil; throw error }
        }
        guard let url = directory.flatMap(address) else { throw URLError(.badURL) }
        return url
    }

    private func save() {
        guard let directory, let folderFile else { return }
        try? FileManager.default.createDirectory(at: folderFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(directory.utf8).write(to: folderFile, options: .atomic)
    }
}
