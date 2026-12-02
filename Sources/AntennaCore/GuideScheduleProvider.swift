import Foundation

/// Adapts `GuideStore` to `ScheduleProvider` so the existing hover-bar now/next can use guide data.
public struct GuideScheduleProvider: ScheduleProvider {
    private let store: GuideStore

    public init(store: GuideStore) {
        self.store = store
    }

    public func covers(_ channel: Channel) -> Bool {
        store.hasGuide(channel)
    }

    public func programs(for channel: Channel) async throws -> [Program] {
        guard covers(channel) else { return [] }
        let items = await store.programs(for: channel, from: .distantPast, to: .distantFuture)
        return items.map { Program(title: $0.title, start: $0.start, stop: $0.stop) }
    }
}
