import Foundation

/// Summary of how many listed channels have a matching program guide entry.
public struct GuideCoverage: Sendable, Equatable, Hashable {
    public let listed: Int
    public let withGuide: Int

    public init(listed: Int, withGuide: Int) {
        self.listed = listed
        self.withGuide = withGuide
    }

    public var text: String {
        "\(withGuide) of \(listed) channels have a program guide"
    }

    public static func compute(channels: [Channel], store: GuideStore) -> GuideCoverage {
        let covered = channels.reduce(into: 0) { count, channel in
            if store.hasGuide(channel) {
                count += 1
            }
        }
        return GuideCoverage(listed: channels.count, withGuide: covered)
    }
}
