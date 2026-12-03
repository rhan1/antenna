import Foundation

/// Resolves a symbolic guide-directory reference using the catalog's source channel IDs.
/// Addresses and provider labels stay in the remote catalog rather than the application.
public actor GuideDirectoryResolver {
    public static let shared = GuideDirectoryResolver()
    private var resolved: [URL: URL] = [:]
    private var fetchedAt = Date.distantPast
    private var inFlight: Task<String, Error>?
    private var directory: String?

    private let fetcher: any CatalogFetcher

    public init(fetcher: any CatalogFetcher = HTTPCatalogFetcher()) { self.fetcher = fetcher }

    public func resolve(_ reference: URL) async throws -> URL {
        guard reference.host == "iptv-org.github.io", reference.path == "/api/guides.json",
              let fragment = reference.fragment, fragment.hasPrefix("directory-") else { return reference }
        if Date().timeIntervalSince(fetchedAt) < 6 * 60 * 60, let url = resolved[reference] { return url }
        let file = String(fragment.dropFirst("directory-".count))
        guard !file.isEmpty, file.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            throw URLError(.badURL)
        }
        if Date().timeIntervalSince(fetchedAt) >= 6 * 60 * 60 { directory = nil; resolved = [:] }
        if directory == nil {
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
                    }), let folder = entry.site_id?.split(separator: "/").first,
                    folder.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
                        throw URLError(.resourceUnavailable)
                    }
                    return String(folder)
                }
                inFlight = task
            }
            do { directory = try await task.value; fetchedAt = Date(); inFlight = nil }
            catch { inFlight = nil; throw error }
        }
        guard let directory, let url = URL(string: "https://i.mjh.nz/\(directory)/\(file).xml.gz") else {
            throw URLError(.badURL)
        }
        resolved[reference] = url
        return url
    }
}
