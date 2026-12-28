import Foundation

/// Integration:
/// 1. Initialize with the app's injected data directory (Application Support in normal use,
///    a temporary directory in self-tests), isSelfTest and the --check-availability flag.
/// 2. Call updateChannels with ALL channels, directory details, favorites, visible row IDs and
///    the active filter's IDs BEFORE availability hiding. Call setGuideOpen on window transitions.
/// 3. Observe updates() on the main actor. Use snapshot.status/countText for the guide;
///    dim unavailable rows and use status.label when hiding is off. Bind the pill to setHideUnavailable.
/// 4. Call recordPlayback for the actual stream on first decoded playback or terminal failure.
///    Start once at launch and stop at shutdown. Self-tests require explicit opt-in to probing.
public actor AvailabilityStore {
    private struct DiskState: Codable, Sendable {
        var version = 1
        var records: [String: AvailabilityRecord] = [:]
        var hideUnavailable = true
        var verifiedResolutions: [String: VerifiedResolution]?
    }
    private final class PendingPersist: @unchecked Sendable {
        private let cacheURL: URL
        private let stateLock = NSLock()
        private let writeLock = NSLock()
        private var staged: DiskState?
        private var _bytesWritten: Int64 = 0
        private var _writeCount = 0
        private var _failed = false

        init(cacheURL: URL) { self.cacheURL = cacheURL }

        var bytesWritten: Int64 { stateLock.withLock { _bytesWritten } }
        var writeCount: Int { stateLock.withLock { _writeCount } }
        var failed: Bool { stateLock.withLock { _failed } }
        var hasPending: Bool { stateLock.withLock { staged != nil } }

        func stage(_ state: DiskState) {
            stateLock.withLock { staged = state }
        }

        @discardableResult
        func flushNow() -> Bool {
            writeLock.lock()
            defer { writeLock.unlock() }
            let next: DiskState? = stateLock.withLock {
                let value = staged
                staged = nil
                return value
            }
            guard let state = next else { return false }
            do {
                let bytes = try JSONEncoder().encode(state)
                try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes.write(to: cacheURL, options: .atomic)
                stateLock.withLock {
                    _bytesWritten += Int64(bytes.count)
                    _writeCount += 1
                    _failed = false
                }
                return true
            } catch {
                stateLock.withLock {
                    if staged == nil { staged = state }
                    _failed = true
                }
                return false
            }
        }
    }
    private struct Completion: Sendable {
        let stream: AvailabilityStream
        let status: AvailabilityStatus?
        let revision: UInt64
        let body: Data?
    }

    public nonisolated let checksEnabled: Bool
    public nonisolated let isSelfTest: Bool
    private let cacheURL: URL
    private let pendingPersist: PendingPersist
    private let fetcher: any AvailabilityFetcher
    private let now: @Sendable () -> Date
    private var disk: DiskState
    private var streamsByChannel: [String: [AvailabilityStream]] = [:]
    private var orderedStreams: [AvailabilityStream] = []
    private var listedChannels: [Channel] = []
    private var listedDirectoryDate: Date?
    private var qualityPriority: [String] = []
    private var qualityStreams: [AvailabilityStream] = []
    private var qualityAttempted = Set<String>()
    private var validResolutionStreams: Set<String>?
    private var revisions: [String: UInt64] = [:]
    private var watchedStreams = Set<String>()
    private var lastLapseCheck: Date?
    private var appVisible = true
    private var guideOpen = false
    private var guideClosedAt: Date
    private var isOnline = true
    private var noAnswerUntil: [String: Date] = [:]
    private var silences: [String: Int] = [:]
    private var outageAffected = Set<String>()
    private var reconnectUnavailable = Set<String>()
    private var reconnectOutage = Set<String>()
    private var dirtySince: Date?
    private var lastPersistAt: Date?
    private var flushTask: Task<Void, Never>?
    private var hasUnpublishedChanges = false
    private var lastPublishAt: Date?
    private var publishTask: Task<Void, Never>?
    private var runner: Task<Void, Never>?
    private var checking = false
    private var observers: [UUID: AsyncStream<AvailabilitySnapshot>.Continuation] = [:]
    public private(set) var peakConcurrentRequests = 0
    public private(set) var completedRequests = 0
    public var bytesWritten: Int64 { pendingPersist.bytesWritten }
    public var writeCount: Int { pendingPersist.writeCount }
    public private(set) var publishCount = 0
    /// An unwritable cache does not discard in-memory results. No URL/header content is included.
    public private(set) var persistenceFailed = false

    public init(cacheDirectory: URL, fetcher: any AvailabilityFetcher = HTTPAvailabilityFetcher(),
                isSelfTest: Bool = false, checkAvailability: Bool = false,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.cacheURL = cacheDirectory.appendingPathComponent("availability.json")
        self.pendingPersist = PendingPersist(cacheURL: self.cacheURL)
        self.fetcher = fetcher; self.now = now
        self.isSelfTest = isSelfTest
        self.checksEnabled = !isSelfTest || checkAvailability
        self.guideClosedAt = now()
        if let bytes = try? Data(contentsOf: self.cacheURL),
           let cached = try? JSONDecoder().decode(DiskState.self, from: bytes), cached.version == 1 {
            self.disk = cached
        } else { self.disk = DiskState() }
    }

    public func snapshot() -> AvailabilitySnapshot {
        AvailabilitySnapshot(records: disk.records, streamIDsByChannel: streamsByChannel.mapValues { $0.map(\.id) },
                             hideUnavailable: disk.hideUnavailable, verifiedResolutions: disk.verifiedResolutions ?? [:],
                             asOf: now())
    }

    /// Initial snapshot plus changes; buffering keeps a busy grid from accumulating old snapshots.
    public func updates() -> AsyncStream<AvailabilitySnapshot> {
        let id = UUID()
        let pair = AsyncStream<AvailabilitySnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observers[id] = pair.continuation
        pair.continuation.yield(snapshot())
        pair.continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(id) }
        }
        return pair.stream
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }

    /// Favorites (in their order) and on-screen rows, then rows hidden as unavailable, active-filter rows and the rest.
    /// Only unavailable on-screen and hidden rows are asked again after minutes.
    /// A catalog/directory or priority change takes effect at the next free request slot.
    public func updateChannels(_ channels: [Channel], directory: DirectoryData? = nil,
                               favorites: [String] = [], onScreen: [String] = [], hidden: [String] = [], activeFilter: [String] = []) {
        var byID = streamsByChannel
        var listChanged = false
        // A new checking order keeps the hashed streams and announces nothing.
        if channels != listedChannels || directory?.fetchedAt != listedDirectoryDate {
            listedChannels = channels
            listedDirectoryDate = directory?.fetchedAt
            byID = [:]
            for channel in channels {
                byID[channel.id] = AvailabilityStream.streams(for: channel, details: directory?.details[channel.id])
            }
            listChanged = byID.mapValues { $0.map(\.id) } != streamsByChannel.mapValues { $0.map(\.id) }
            streamsByChannel = byID
            if validResolutionStreams != nil { validResolutionStreams = Set(byID.values.flatMap { $0.map(\.id) }) }
        }
        var seenChannels = Set<String>(), seenStreams = Set<String>()
        var ordered: [AvailabilityStream] = []
        // Combine geo labels when an identical request occurs in more than one row.
        let geoIDs = Set(byID.values.flatMap { $0 }.filter(\.isGeoBlocked).map(\.id))
        for id in favorites + onScreen + hidden + activeFilter + channels.map(\.id) where seenChannels.insert(id).inserted {
            for stream in byID[id] ?? [] where seenStreams.insert(stream.id).inserted {
                ordered.append(AvailabilityStream(source: stream.source, isGeoBlocked: geoIDs.contains(stream.id)))
            }
        }
        orderedStreams = ordered
        watchedStreams = Set((onScreen + hidden).flatMap { byID[$0] ?? [] }.map(\.id))
        if listChanged { publish() }
    }

    public func pruneResolutions(channels: [Channel], directory: DirectoryData? = nil) {
        let valid = Set(channels.flatMap { AvailabilityStream.streams(for: $0, details: directory?.details[$0.id]).map(\.id) })
        validResolutionStreams = valid
        qualityAttempted.formIntersection(valid)
        noAnswerUntil = noAnswerUntil.filter { valid.contains($0.key) }
        silences = silences.filter { valid.contains($0.key) }
        outageAffected.formIntersection(valid)
        reconnectUnavailable.formIntersection(valid)
        reconnectOutage.formIntersection(valid)
        var changed = false
        let keptRecords = disk.records.filter { valid.contains($0.key) }
        if keptRecords.count != disk.records.count {
            disk.records = keptRecords
            changed = true
        }
        if let existing = disk.verifiedResolutions {
            let kept = existing.filter { valid.contains($0.key) }
            if kept.count != existing.count {
                disk.verifiedResolutions = kept
                changed = true
            }
        }
        if changed { noteChange(immediatePublish: true) }
    }

    public func prioritize(channelIDs: [String]) {
        guard checksEnabled else { return }
        qualityStreams = channelIDs.flatMap { streamsByChannel[$0] ?? [] }
        qualityPriority = qualityStreams.map(\.id)
    }

    public func verifiedLines(for channel: Channel) -> Int? { snapshot().verifiedLines(for: channel) }

    public func setGuideOpen(_ open: Bool) {
        let wasOpen = guideOpen
        if guideOpen && !open { guideClosedAt = now() }
        guideOpen = open
        if isPaused { flush() }
        else if open && !wasOpen, !observers.isEmpty { publishNow(at: now()) }
    }

    public func setAppVisible(_ visible: Bool) { appVisible = visible }

    private var guideShown: Bool { guideOpen && appVisible }

    /// A mark lapses without any new answer; the list hears of it at most once a minute.
    private func publishLapsedMarks() {
        let date = now()
        guard guideShown, !observers.isEmpty,
              lastLapseCheck.map({ date.timeIntervalSince($0) >= AvailabilityPolicy.lapseCheckInterval }) ?? true else { return }
        lastLapseCheck = date
        let shown = lastPublishAt ?? .distantPast
        if disk.records.values.contains(where: {
            AvailabilityPolicy.listStatus(of: $0, at: shown).isUnavailable && !AvailabilityPolicy.listStatus(of: $0, at: date).isUnavailable
        }) { publishNow(at: date) }
    }

    public func setOnline(_ online: Bool) {
        guard isOnline != online else { return }
        isOnline = online
        if !online {
            outageAffected.formUnion(noAnswerUntil.keys)
            flush()
        } else {
            let cutoff = now().addingTimeInterval(-AvailabilityPolicy.otherRefreshInterval)
            noAnswerUntil.removeAll()
            var unavailable = Set<String>()
            var pending = outageAffected
            for (id, record) in disk.records {
                if record.status.isUnavailable, record.checkedAt.map({ $0 >= cutoff }) ?? true {
                    unavailable.insert(id)
                } else if record.firstFailureAt != nil {
                    pending.insert(id)
                }
            }
            pending.subtract(unavailable)
            outageAffected.removeAll()
            reconnectUnavailable = unavailable
            reconnectOutage = pending
        }
    }

    public var isPaused: Bool {
        !checksEnabled || !isOnline || (!guideOpen && now().timeIntervalSince(guideClosedAt) > AvailabilityPolicy.guideClosedGraceInterval)
    }

    public func setHideUnavailable(_ hide: Bool) {
        guard disk.hideUnavailable != hide else { return }
        disk.hideUnavailable = hide
        noteChange(immediatePublish: true)
    }

    /// Playback success is immediate and wins over an older in-flight probe.
    /// Playback failures are ignored while offline; while online, one failure is a first sign
    /// that needs a second look, and a failure without an HTTP answer never marks a channel unavailable.
    public func recordPlayback(_ stream: AvailabilityStream, succeeded: Bool, httpStatus: Int? = nil) {
        if succeeded {
            revisions[stream.id, default: 0] &+= 1
            noAnswerUntil[stream.id] = nil
            silences[stream.id] = nil
            reconnectUnavailable.remove(stream.id)
            reconnectOutage.remove(stream.id)
            disk.records[stream.id] = AvailabilityRecord(status: .ok, checkedAt: now())
            noteChange(immediatePublish: true)
            return
        }
        guard isOnline else { return }
        revisions[stream.id, default: 0] &+= 1
        let date = now()
        let old = disk.records[stream.id] ?? AvailabilityRecord()
        if let httpStatus {
            silences[stream.id] = nil
            let status = AvailabilityPolicy.classify(AvailabilityResponse(statusCode: httpStatus, body: Data()),
                                                     isGeoBlocked: stream.isGeoBlocked)
            disk.records[stream.id] = AvailabilityPolicy.recordingProbe(status, in: old, at: date)
        } else {
            let baseStatus = AvailabilityPolicy.effectiveStatus(of: old, at: date)
            let pendingFirst = old.firstFailureAt.flatMap { date.timeIntervalSince($0) < AvailabilityPolicy.unavailableExpiryInterval ? $0 : nil }
            disk.records[stream.id] = AvailabilityRecord(status: baseStatus, checkedAt: old.checkedAt,
                                                         firstFailureAt: pendingFirst ?? date, failureStep: old.failureStep)
        }
        noteChange(immediatePublish: false)
    }

    /// Idempotent, low-priority background loop. No checker task exists until explicitly started.
    public func start() {
        guard checksEnabled, runner == nil else { return }
        runner = Task(priority: .background) { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if await self.isPaused {
                    await self.flushIfPending()
                } else {
                    await self.runDueChecks()
                    await self.flushIfDue()
                    await self.publishIfDue()
                    await self.publishLapsedMarks()
                }
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            }
        }
    }

    /// Cancels only this store's background task and its child requests, and flushes pending changes.
    public func stop() {
        runner?.cancel()
        runner = nil
        flush()
    }

    public func flush() {
        let date = now()
        if pendingPersist.hasPending {
            persistNow(at: date)
        } else {
            flushTask?.cancel()
            flushTask = nil
            dirtySince = nil
        }
        if hasUnpublishedChanges {
            publishNow(at: date)
        } else {
            publishTask?.cancel()
            publishTask = nil
        }
    }

    /// Synchronously writes any unsaved state to disk without waiting on the actor (safe for app termination).
    public nonisolated func flushSync() {
        _ = pendingPersist.flushNow()
    }

    /// Runs due probes without sleeping for confirmation or forcing TTLs. During a long pass,
    /// confirmations that become due compete at their original priority before remaining rows.
    /// Tests and self-test proof hooks can call this directly. Concurrent calls do not duplicate requests.
    /// Returns the number of completed requests, including failures, in this pass.
    @discardableResult
    public func runDueChecks() async -> Int {
        guard !checking, !isPaused, !Task.isCancelled else { return 0 }
        checking = true
        defer { checking = false }
        var attempted: [String: Int] = [:]
        var hosts = Set<String>()
        let initialCompleted = completedRequests
        await withTaskGroup(of: Completion.self) { group in
            var active = 0
            while true {
                while active < AvailabilityPolicy.maximumConcurrentRequests && !isPaused && !Task.isCancelled {
                    let date = now()
                    let priority = Dictionary(qualityPriority.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
                    let firstReconnect = reconnectUnavailable.isEmpty ? [] : orderedStreams.filter { reconnectUnavailable.contains($0.id) }
                    let nextReconnect = reconnectOutage.isEmpty ? [] : orderedStreams.filter { reconnectOutage.contains($0.id) }
                    let candidates = firstReconnect + nextReconnect + qualityStreams + orderedStreams
                    guard let stream = candidates.first(where: {
                        let record = disk.records[$0.id] ?? AvailabilityRecord()
                        let attempts = attempted[$0.id, default: 0]
                        let cooledDown = noAnswerUntil[$0.id].map { date < $0 } ?? false
                        let isWatched = record.status.isUnavailable && guideShown && watchedStreams.contains($0.id)
                        let isReconnect = reconnectUnavailable.contains($0.id) || reconnectOutage.contains($0.id)
                        return (attempts == 0 || (attempts == 1 && record.firstFailureAt != nil) || isWatched) &&
                            !hosts.contains($0.host) && !cooledDown &&
                            (date >= AvailabilityPolicy.nextCheck(for: record, isWatched: isWatched) || isReconnect || (priority[$0.id] != nil && !qualityAttempted.contains($0.id)))
                    }) else { break }
                    if priority[stream.id] != nil { qualityAttempted.insert(stream.id) }
                    reconnectUnavailable.remove(stream.id)
                    reconnectOutage.remove(stream.id)
                    attempted[stream.id, default: 0] += 1; hosts.insert(stream.host)
                    active += 1
                    peakConcurrentRequests = max(peakConcurrentRequests, active)
                    let revision = revisions[stream.id, default: 0]
                    let fetcher = self.fetcher
                    group.addTask(priority: .background) {
                        do {
                            let response = try await fetcher.fetch(stream.request)
                            try Task.checkCancellation()
                            return Completion(stream: stream,
                                              status: AvailabilityPolicy.classify(response, isGeoBlocked: stream.isGeoBlocked),
                                              revision: revision, body: AvailabilityPolicy.classify(response, isGeoBlocked: stream.isGeoBlocked) == .ok ? response.body : nil)
                        } catch {
                            return Completion(stream: stream,
                                              status: Task.isCancelled ? nil : AvailabilityPolicy.classify(nil, isGeoBlocked: stream.isGeoBlocked),
                                              revision: revision, body: nil)
                        }
                    }
                }
                guard active > 0, let result = await group.next() else { break }
                active -= 1; hosts.remove(result.stream.host)
                if let status = result.status {
                    completedRequests += 1
                    if !isOnline && status != .ok {
                        outageAffected.insert(result.stream.id)
                    } else if status == .unknown {
                        let waits = AvailabilityPolicy.noAnswerRetryIntervals
                        let before = silences[result.stream.id, default: 0]
                        noAnswerUntil[result.stream.id] = now().addingTimeInterval(waits[min(before, waits.count - 1)])
                        silences[result.stream.id] = before + 1
                    } else if revisions[result.stream.id, default: 0] == result.revision {
                        noAnswerUntil[result.stream.id] = nil
                        silences[result.stream.id] = nil
                        if let body = result.body, validResolutionStreams?.contains(result.stream.id) != false {
                            let resolution = PlaylistResolution.maxHeight(in: body)
                            if disk.verifiedResolutions == nil { disk.verifiedResolutions = [:] }
                            disk.verifiedResolutions?[result.stream.id] = resolution.map { VerifiedResolution(height: $0.height, width: $0.width, checkedAt: now()) }
                        }
                        let old = disk.records[result.stream.id] ?? AvailabilityRecord()
                        disk.records[result.stream.id] = AvailabilityPolicy.recordingProbe(status, in: old, at: now())
                        noteChange(immediatePublish: false)
                    }
                }
                publishLapsedMarks()
                if Task.isCancelled { group.cancelAll() }
            }
        }
        if isPaused { flush() }
        return completedRequests - initialCompleted
    }

    private func publish() {
        guard !observers.isEmpty else { return }
        publishCount += 1
        let value = snapshot()
        for observer in observers.values { observer.yield(value) }
    }

    private func noteChange(immediatePublish: Bool) {
        let date = now()
        if dirtySince == nil { dirtySince = date }
        pendingPersist.stage(disk)
        if isDueToPersist(at: date) {
            persistNow(at: date)
        } else {
            scheduleFlushTask()
        }
        hasUnpublishedChanges = true
        if immediatePublish || isDueToPublish(at: date) {
            publishNow(at: date)
        } else {
            schedulePublishTask()
        }
    }

    private func isDueToPersist(at date: Date) -> Bool {
        guard pendingPersist.hasPending else { return false }
        let baseline = lastPersistAt ?? dirtySince ?? date
        return date.timeIntervalSince(baseline) >= AvailabilityPolicy.persistInterval
    }

    private func persistNow(at date: Date) {
        flushTask?.cancel()
        flushTask = nil
        guard pendingPersist.hasPending else {
            dirtySince = nil
            return
        }
        let wrote = pendingPersist.flushNow()
        persistenceFailed = pendingPersist.failed
        if wrote {
            dirtySince = nil
            lastPersistAt = date
        }
    }

    private func scheduleFlushTask() {
        guard flushTask == nil else { return }
        let delay = UInt64(AvailabilityPolicy.persistInterval * 1_000_000_000)
        flushTask = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            await self?.flushIfDue()
        }
    }

    private func flushIfDue() {
        flushTask = nil
        let date = now()
        if isDueToPersist(at: date) {
            persistNow(at: date)
        }
    }

    private func flushIfPending() {
        if pendingPersist.hasPending || hasUnpublishedChanges { flush() }
    }

    private func isDueToPublish(at date: Date) -> Bool {
        guard let last = lastPublishAt else { return true }
        return date.timeIntervalSince(last) >= AvailabilityPolicy.publishInterval
    }

    private func publishNow(at date: Date) {
        publishTask?.cancel()
        publishTask = nil
        hasUnpublishedChanges = false
        lastPublishAt = date
        publish()
    }

    private func schedulePublishTask() {
        guard publishTask == nil, !observers.isEmpty else { return }
        let delay = UInt64(AvailabilityPolicy.publishInterval * 1_000_000_000)
        publishTask = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            await self?.publishIfDue()
        }
    }

    private func publishIfDue() {
        publishTask = nil
        let date = now()
        if hasUnpublishedChanges && isDueToPublish(at: date) {
            publishNow(at: date)
        }
    }
}
