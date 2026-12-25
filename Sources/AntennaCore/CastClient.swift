import Foundation
import Network
import Security

/// The TV cannot play this stream. The connection to the TV stays open for the next one.
public struct CastStreamFailure: LocalizedError, Sendable {
    let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

@MainActor
public final class CastClient {
    public var onState: ((String) -> Void)?
    public var onError: ((String) -> Void)?
    public var onLoaded: ((URL) -> Void)?
    /// The TV plays the media it had accepted; until then its screen can still be dark.
    public var onPlaying: ((URL) -> Void)?
    /// Whether the accepted media waits on its loading circle, with every report of the TV.
    public var onBuffering: ((Bool) -> Void)?
    public var onVolume: ((CastVolume) -> Void)?
    /// A stream that was playing on the TV failed; the TV stays connected.
    public var onStreamFailed: ((String) -> Void)?
    /// A session that ran on the TV is over: somebody ended it there, or the broken connection could not be
    /// picked up again. Replaces `onError` in that case.
    public var onLostContact: ((String) -> Void)?
    /// Connected again, but the TV had given up on the stream meanwhile.
    public var onPictureLost: (() -> Void)?

    private enum State: String { case connecting, playing, stopped }

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    private struct Receiver {
        let sessionID: String
        let transportID: String
    }

    /// The session a broken connection left running on the TV.
    private struct Rejoin {
        let receiver: Receiver
        let mediaSessionID: Int?
        let deadline: SuspendingClock.Instant
    }

    @MainActor
    private final class PendingLoad {
        let token: UUID
        let media: CastMedia
        private var continuation: CheckedContinuation<Void, Error>?
        var requestID: Int?
        var mediaSessionID: Int?
        var timeout: Task<Void, Never>?

        init(token: UUID, media: CastMedia, continuation: CheckedContinuation<Void, Error>) {
            self.token = token
            self.media = media
            self.continuation = continuation
        }

        func resolve(_ result: Result<Void, Error>) {
            timeout?.cancel()
            finishWaiting(result)
        }

        func finishWaiting(_ result: Result<Void, Error>) {
            guard let continuation else { return }
            self.continuation = nil
            continuation.resume(with: result)
        }
    }

    @MainActor
    private final class Session {
        let connection: NWConnection
        let senderID = "sender-" + UUID().uuidString.lowercased()
        var launchRequestID: Int?
        var receiver: Receiver?
        var rejoin: Rejoin?
        var rejoinTask: Task<Void, Never>?
        var rejoinRequestID: Int?
        var pending: PendingLoad?
        var activeMediaSessionID: Int?
        var lastLoadRequestID = 0
        let clock = ContinuousClock()
        var heartbeatStart: ContinuousClock.Instant?
        var heartbeat = CastHeartbeat()
        var heartbeatTask: Task<Void, Never>?
        private var nextID = 1

        init(connection: NWConnection) { self.connection = connection }

        convenience init(endpoint: NWEndpoint) {
            let tls = NWProtocolTLS.Options()
            // Cast receivers use device certificates outside system trust. Scope the exception to this connection.
            // Swift inherits this callback's MainActor isolation.
            // Network must invoke it on the main queue, including the TLS handshake.
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, complete in
                complete(true)
            }, .main)
            let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
            self.init(connection: NWConnection(to: endpoint, using: parameters))
        }

        func nextRequestID() -> Int {
            defer { nextID += 1 }
            return nextID
        }
    }

    /// The heartbeat's clock, which counts sleep; a test replaces it to let the Mac "sleep".
    var now: () -> ContinuousClock.Instant = { ContinuousClock.now }
    /// How long a TV that dropped out is tried again; time asleep does not count.
    var reconnectWindow: Duration = .seconds(60)
    private static let reconnectPause: Duration = .seconds(1)
    private static let reconnectTry: Duration = .seconds(6)
    private static let commandTimeout: Duration = .seconds(25)
    private static let receiverID = CastCommand.receiverID
    private var session: Session?
    private var state: State = .stopped
    /// Accepted by the TV, but not yet reported as playing.
    private var accepted: URL?
    private var volume: CastVolume?
    /// While our own change is on its way, the TV still reports the level from before.
    private var volumeRequestID: Int?
    private var pendingStops: [ObjectIdentifier: NWConnection] = [:]

    public init() {}

    isolated deinit {
        session?.heartbeatTask?.cancel()
        session?.rejoinTask?.cancel()
        session?.connection.cancel()
        for connection in pendingStops.values { connection.cancel() }
    }

    /// Connects and returns once the TV accepts the media in a playing or buffering state.
    /// Throws `CastStreamFailure` when the TV refuses the media and stays connected.
    public func cast(to device: CastDevice, media: CastMedia) async throws {
        try Task.checkCancellation()
        try Self.validate(media)
        if let session, session.connection.endpoint == device.endpoint {
            try await queue(media, on: session, start: false)
            return
        }
        try await queue(media, on: Session(endpoint: device.endpoint), start: true)
    }

    /// Replaces the channel in the current receiver session.
    public func load(_ media: CastMedia) async throws {
        try Task.checkCancellation()
        try Self.validate(media)
        guard let session else { throw Failure("No Cast session is active") }
        try await queue(media, on: session, start: false)
    }

    /// Only for a key the user pressed: a cast that starts or changes channel leaves the TV's volume alone.
    public func setVolume(level: Double? = nil, muted: Bool? = nil) {
        guard let session, session.launchRequestID != nil, var changed = volume else { return }
        if let level { changed.level = min(1, max(0, level)) }
        if let muted { changed.muted = muted }
        let requestID = session.nextRequestID()
        volumeRequestID = requestID
        volume = changed
        send(.init(type: "SET_VOLUME", requestId: requestID, volume: .init(level: level.map { _ in changed.level }, muted: muted)),
             on: .receiver, to: Self.receiverID, using: session)
        onVolume?(changed)
    }

    public func stop() {
        guard let session else { return }
        end(session, stopReceiver: true)
    }

    /// Keep the app's run loop alive until queued STOP/CLOSE bytes are processed.
    public func waitForStop() async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while !pendingStops.isEmpty && clock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
        }
    }

    private static func validate(_ media: CastMedia) throws {
        guard let scheme = media.url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = media.url.host, !host.isEmpty else {
            throw Failure("Cast requires an HTTP or HTTPS media URL")
        }
    }

    private func queue(_ media: CastMedia, on session: Session, start: Bool) async throws {
        let token = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if start {
                    if let previous = self.session { end(previous, stopReceiver: true, publishStop: false) }
                    self.session = session
                }
                guard self.session === session else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                // Keep the last media session ID available for STOP while a new LOAD is in flight.
                session.pending?.resolve(.failure(CancellationError()))
                let pending = PendingLoad(token: token, media: media, continuation: continuation)
                session.pending = pending
                armTimeout(pending)
                if start { beginConnection(session) }
                publish(.connecting)
                if self.session === session, session.pending === pending, let receiver = session.receiver {
                    sendLoad(pending, receiver: receiver, on: session)
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                guard let self, let session = self.session, let pending = session.pending, pending.token == token else { return }
                if session.receiver == nil && session.rejoin == nil {
                    self.end(session, stopReceiver: true)
                } else {
                    // A LOAD already sent to the TV may still play. Keep tracking it until the next command.
                    pending.finishWaiting(.failure(CancellationError()))
                }
            }
        }
    }

    private func armTimeout(_ pending: PendingLoad) {
        let token = pending.token
        pending.timeout?.cancel()
        pending.timeout = Task { [weak self] in
            do { try await Task.sleep(for: Self.commandTimeout) } catch { return }
            // A reconnect has its own limit and starts this one again.
            guard let self, let session = self.session, session.pending?.token == token, session.rejoin == nil else { return }
            if session.receiver == nil {
                self.end(session, failure: Failure("The TV did not start the Cast receiver"), stopReceiver: true)
            } else {
                self.streamFailed(session, "The TV did not start the Cast stream")
            }
        }
    }

    private func beginConnection(_ session: Session) {
        session.connection.stateUpdateHandler = { [weak self, weak session] state in
            MainActor.assumeIsolated {
                guard let self, let session, self.session === session else { return }
                switch state {
                case .ready: self.connectionReady(session)
                case .failed(let error): self.connectionFailed(session, error)
                case .waiting(let error) where session.rejoin != nil: self.connectionFailed(session, error)
                case .cancelled: self.connectionLost(session, Failure("The Cast connection closed"))
                default: break
                }
            }
        }
        session.connection.start(queue: .main)
    }

    private func connectionReady(_ session: Session) {
        guard session.launchRequestID == nil else { return }
        read(session)
        startHeartbeat(session)
        send(.connect, on: .connection, to: Self.receiverID, using: session)
        let statusID = session.nextRequestID()
        send(.init(type: "GET_STATUS", requestId: statusID), on: .receiver, to: Self.receiverID, using: session)
        if session.rejoin != nil {
            session.launchRequestID = statusID
            return
        }
        let requestID = session.nextRequestID()
        session.launchRequestID = requestID
        send(.init(type: "LAUNCH", requestId: requestID, appId: CastCommand.defaultMediaReceiver),
             on: .receiver, to: Self.receiverID, using: session)
    }

    private func connectionFailed(_ session: Session, _ error: NWError) {
        connectionLost(session, Failure("The Cast connection failed (\(error.localizedDescription))"))
    }

    /// The line broke, which says nothing about the TV: it plays on. Connect again and join the same session.
    private func connectionLost(_ session: Session, _ failure: Failure) {
        guard self.session === session else { return }
        let rejoin = session.rejoin ?? session.receiver.map {
            Rejoin(receiver: $0, mediaSessionID: session.activeMediaSessionID,
                   deadline: SuspendingClock.now.advanced(by: reconnectWindow))
        }
        guard let rejoin, SuspendingClock.now < rejoin.deadline else {
            end(session, failure: failure)
            return
        }
        let next = Session(endpoint: session.connection.endpoint)
        next.rejoin = rejoin
        next.pending = session.pending
        next.pending?.requestID = nil
        next.pending?.mediaSessionID = nil
        session.pending = nil
        self.session = next
        volumeRequestID = nil
        session.heartbeatTask?.cancel()
        session.rejoinTask?.cancel()
        session.connection.stateUpdateHandler = nil
        session.connection.cancel()
        next.rejoinTask = Task { [weak self, weak next] in
            do { try await Task.sleep(for: Self.reconnectPause) } catch { return }
            if let self, let next, self.session === next { self.beginConnection(next) }
            do { try await Task.sleep(for: Self.reconnectTry) } catch { return }
            if let self, let next, next.rejoin != nil { self.connectionLost(next, failure) }
        }
    }

    private func rejoined(_ session: Session, _ rejoin: Rejoin) {
        session.rejoin = nil
        session.rejoinTask?.cancel()
        session.receiver = rejoin.receiver
        send(.connect, on: .connection, to: rejoin.receiver.transportID, using: session)
        if let pending = session.pending {
            session.activeMediaSessionID = rejoin.mediaSessionID
            armTimeout(pending)
            sendLoad(pending, receiver: rejoin.receiver, on: session)
        } else if let mediaSessionID = rejoin.mediaSessionID {
            session.activeMediaSessionID = mediaSessionID
            let requestID = session.nextRequestID()
            session.rejoinRequestID = requestID
            send(.init(type: "GET_STATUS", requestId: requestID, sessionId: rejoin.receiver.sessionID),
                 on: .media, to: rejoin.receiver.transportID, using: session)
        }
    }

    private func startHeartbeat(_ session: Session) {
        let clock = session.clock
        let start = now()
        session.heartbeatStart = start
        session.heartbeatTask = Task { [weak self, weak session] in
            while let deadline = session?.heartbeat.nextDeadline {
                do { try await clock.sleep(until: start.advanced(by: deadline)) } catch { return }
                guard let self, let session, self.session === session else { return }
                switch session.heartbeat.poll(at: start.duration(to: self.now())) {
                case .ping:
                    self.send(.init(type: "PING"), on: .heartbeat, to: Self.receiverID, using: session)
                case .timedOut:
                    self.connectionLost(session, Failure("The TV stopped responding to Cast heartbeats"))
                    return
                case .wait: break
                }
            }
        }
    }

    private func sendLoad(_ pending: PendingLoad, receiver: Receiver, on session: Session) {
        let requestID = session.nextRequestID()
        session.lastLoadRequestID = requestID
        pending.requestID = requestID
        send(.load(pending.media, requestID: requestID, sessionID: receiver.sessionID),
             on: .media, to: receiver.transportID, using: session)
    }

    private func send(_ command: CastCommand, on namespace: CastNamespace, to destination: String, using session: Session) {
        guard self.session === session else { return }
        let frame: Data
        do {
            frame = try command.frame(from: session.senderID, to: destination, on: namespace)
        } catch {
            end(session, failure: Failure("A Cast command could not be encoded"), stopReceiver: true)
            return
        }
        session.connection.send(content: frame, completion: .contentProcessed { [weak self, weak session] error in
            MainActor.assumeIsolated {
                guard let self, let session, let error else { return }
                self.connectionFailed(session, error)
            }
        })
    }

    /// Read the bounded length before asking Network.framework to buffer a message body.
    private func read(_ session: Session, bodyLength: Int? = nil) {
        let size = bodyLength ?? CastMessage.headerLength
        session.connection.receive(minimumIncompleteLength: size, maximumLength: size) {
            [weak self, weak session] data, _, eof, error in
            MainActor.assumeIsolated {
                guard let self, let session, self.session === session else { return }
                if let error {
                    self.connectionFailed(session, error)
                    return
                }
                guard let data, data.count == size else {
                    let reason = eof && (data?.isEmpty ?? true) && bodyLength == nil
                        ? "The Cast connection closed" : "The TV sent a truncated Cast frame"
                    self.connectionLost(session, Failure(reason))
                    return
                }
                do {
                    if bodyLength == nil {
                        let length = try CastMessage.bodyLength(from: data)
                        guard !eof else { throw CastFrameError.truncated }
                        self.read(session, bodyLength: length)
                    } else {
                        try self.handle(CastMessage.decodeBody(data), on: session)
                        guard self.session === session else { return }
                        if eof {
                            self.connectionLost(session, Failure("The Cast connection closed"))
                        } else {
                            self.read(session)
                        }
                    }
                } catch {
                    self.end(session, failure: Failure("The TV sent an invalid Cast message"))
                }
            }
        }
    }

    private func handle(_ message: CastMessage, on session: Session) throws {
        guard message.destinationID == session.senderID || message.destinationID == "*",
              let namespace = CastNamespace(rawValue: message.namespace),
              case .string(let payload) = message.payload else { return }
        if ProcessInfo.processInfo.environment["ANTENNA_CAST_DEBUG"] != nil {
            FileHandle.standardError.write(Data("CAST< \(message.sourceID) \(message.namespace) \(payload.prefix(400))\n".utf8))
        }
        let fromReceiver = message.sourceID == Self.receiverID
        let fromTransport = message.sourceID == session.receiver?.transportID
        let json = Data(payload.utf8)
        let decoder = JSONDecoder()
        switch namespace {
        case .connection where fromReceiver || fromTransport:
            if try decoder.decode(CastReply.self, from: json).type == "CLOSE" {
                // A TV also says this to a Mac it has not heard from; joining again shows whether the app still runs.
                connectionLost(session, Failure("The TV closed the Cast session"))
            }
        case .heartbeat where fromReceiver:
            switch try decoder.decode(CastReply.self, from: json).type {
            case "PING": send(.init(type: "PONG"), on: .heartbeat, to: message.sourceID, using: session)
            case "PONG":
                if let start = session.heartbeatStart {
                    session.heartbeat.recordPong(at: start.duration(to: now()))
                }
            default: break
            }
        case .receiver where fromReceiver:
            let reply = try decoder.decode(CastReply.self, from: json)
            try handleReceiver(reply, json: json, decoder: decoder, on: session)
        case .media where fromTransport:
            let reply = try decoder.decode(CastReply.self, from: json)
            try handleMedia(reply, json: json, decoder: decoder, on: session)
        default: break
        }
    }

    private func volumeReported(_ reported: CastReceiverStatus.Volume?, by reply: CastReply) {
        if let volumeRequestID {
            guard reply.requestId == volumeRequestID else { return }
            self.volumeRequestID = nil
        }
        guard let level = reported?.level ?? volume?.level else { return }
        let value = CastVolume(level: level, muted: reported?.muted ?? volume?.muted ?? false)
        guard value != volume else { return }
        volume = value
        onVolume?(value)
    }

    private func handleReceiver(_ reply: CastReply, json: Data, decoder: JSONDecoder, on session: Session) throws {
        let volumeReport = reply.type == "RECEIVER_STATUS"
            ? try decoder.decode(CastReceiverStatus.self, from: json).status.volume : nil
        volumeReported(volumeReport, by: reply)
        guard let launchID = session.launchRequestID,
              reply.isUnsolicited || (reply.requestId ?? 0) >= launchID else { return }
        switch reply.type {
        case "RECEIVER_STATUS":
            let status = try decoder.decode(CastReceiverStatus.self, from: json).status
            let applications = status.applications ?? []
            if let receiver = session.receiver {
                guard applications.contains(where: {
                    $0.appId == CastCommand.defaultMediaReceiver &&
                    $0.sessionId == receiver.sessionID && $0.transportId == receiver.transportID
                }) else {
                    end(session, failure: Failure("The TV stopped the Cast receiver"))
                    return
                }
            } else if let rejoin = session.rejoin {
                guard applications.contains(where: {
                    $0.sessionId == rejoin.receiver.sessionID && $0.transportId == rejoin.receiver.transportID
                }) else {
                    end(session, failure: Failure("The TV stopped the Cast receiver"))
                    return
                }
                rejoined(session, rejoin)
            } else if let app = applications.first(where: { $0.appId == CastCommand.defaultMediaReceiver }),
                      let sessionID = app.sessionId, !sessionID.isEmpty,
                      let transportID = app.transportId, !transportID.isEmpty {
                let receiver = Receiver(sessionID: sessionID, transportID: transportID)
                session.receiver = receiver
                send(.connect, on: .connection, to: receiver.transportID, using: session)
                if let pending = session.pending { sendLoad(pending, receiver: receiver, on: session) }
            }
        case "LAUNCH_ERROR", "INVALID_REQUEST":
            if session.receiver == nil, reply.requestId == launchID || reply.isUnsolicited {
                end(session, failure: Failure("The TV rejected the Default Media Receiver"))
            }
        case "STOP":
            end(session, failure: Failure("The TV stopped the Cast receiver"))
        default: break
        }
    }

    private func handleMedia(_ reply: CastReply, json: Data, decoder: JSONDecoder, on session: Session) throws {
        guard reply.isUnsolicited || (reply.requestId ?? 0) >= session.lastLoadRequestID else { return }
        switch reply.type {
        case "MEDIA_STATUS":
            let items = try decoder.decode(CastMediaStatus.self, from: json).status
            if let pending = session.pending, let requestID = pending.requestID {
                handlePendingStatus(items, reply: reply, pending: pending, requestID: requestID, on: session)
            } else if let mediaSessionID = session.activeMediaSessionID {
                if let requestID = session.rejoinRequestID, reply.requestId == requestID {
                    session.rejoinRequestID = nil
                    let item = items.first { $0.mediaSessionId == mediaSessionID }
                    if items.isEmpty || item?.playerState == "IDLE" && Self.isStreamFault(item?.idleReason) {
                        session.activeMediaSessionID = nil
                        onPictureLost?()
                        return
                    }
                }
                if let item = items.first(where: { $0.mediaSessionId == mediaSessionID }) {
                    reportPlaying(item)
                    if item.playerState == "IDLE", Self.isStreamFault(item.idleReason) {
                        streamFailed(session, Self.idleFailure(item.idleReason).message)
                    } else if item.playerState == "IDLE" {
                        end(session, failure: Self.idleFailure(item.idleReason), stopReceiver: true)
                    }
                } else if items.isEmpty {
                    end(session, failure: Failure("The TV stopped Cast playback"), stopReceiver: true)
                }
            }
        case "LOAD_FAILED", "INVALID_REQUEST":
            if let requestID = session.pending?.requestID, requestID == reply.requestId {
                streamFailed(session, "The TV rejected the Cast stream")
            }
        case "LOAD_CANCELLED":
            if let requestID = session.pending?.requestID, requestID == reply.requestId {
                end(session, failure: Failure("The TV rejected the Cast stream"), stopReceiver: true)
            }
        case "STOP", "MEDIA_ERROR":
            let mediaSessionID = session.pending?.mediaSessionID ?? session.activeMediaSessionID
            if reply.mediaSessionId == nil || reply.mediaSessionId == mediaSessionID {
                if reply.type == "STOP" { end(session, failure: Failure("The TV stopped Cast playback")) }
                else { streamFailed(session, "The TV could not play the Cast stream") }
            }
        default: break
        }
    }

    private func handlePendingStatus(_ items: [CastMediaStatus.Item], reply: CastReply, pending: PendingLoad,
                                     requestID: Int, on session: Session) {
        guard let receiver = session.receiver, let item = items.first(where: { item in
            guard item.mediaSessionId > 0 else { return false }
            if reply.requestId == requestID {
                return item.media?.contentId.map { $0 == pending.media.url.absoluteString } ?? true
            }
            // Broadcast status can advance a correlated LOAD even when it omits requestId.
            return reply.isUnsolicited && item.mediaSessionId == pending.mediaSessionID
        }) else { return }

        pending.mediaSessionID = item.mediaSessionId
        switch item.playerState {
        case "PLAYING", "BUFFERING":
            session.activeMediaSessionID = item.mediaSessionId
            session.pending = nil
            pending.resolve(.success(()))
            send(.init(type: "GET_STATUS", requestId: session.nextRequestID(), sessionId: receiver.sessionID,
                       mediaSessionId: item.mediaSessionId), on: .media, to: receiver.transportID, using: session)
            publish(.playing)
            accepted = pending.media.url
            if self.session === session { onLoaded?(pending.media.url) }
            if self.session === session { reportPlaying(item) }
        case "IDLE":
            // Some receivers (AirScreen on Android) report IDLE with no idleReason right after LOAD,
            // before BUFFERING. Only an IDLE with a reason ends a pending LOAD; the command timeout covers the rest.
            guard item.idleReason != nil else { return }
            if Self.isStreamFault(item.idleReason) { streamFailed(session, Self.idleFailure(item.idleReason).message) }
            else { end(session, failure: Self.idleFailure(item.idleReason), stopReceiver: true) }
        default: break
        }
    }

    private func reportPlaying(_ item: CastMediaStatus.Item) {
        onBuffering?(item.playerState == "BUFFERING")
        guard item.playerState == "PLAYING", let url = accepted else { return }
        accepted = nil
        onPlaying?(url)
    }

    /// The stream itself gave up; any other reason means somebody at the TV ended it.
    private static func isStreamFault(_ idleReason: String?) -> Bool { idleReason == "ERROR" || idleReason == "FINISHED" }

    private func streamFailed(_ session: Session, _ message: String) {
        let wasPlaying = session.pending == nil && session.activeMediaSessionID != nil
        session.activeMediaSessionID = nil
        session.pending?.resolve(.failure(CastStreamFailure(message)))
        session.pending = nil
        if wasPlaying { onStreamFailed?(message) }
    }

    private static func idleFailure(_ reason: String?) -> Failure {
        switch reason {
        case "FINISHED": Failure("The Cast stream ended")
        case "ERROR": Failure("The TV could not play the Cast stream")
        case "INTERRUPTED": Failure("The Cast stream was interrupted")
        default: Failure("The TV stopped Cast playback")
        }
    }

    private func publish(_ newState: State) {
        guard state != newState else { return }
        state = newState
        onState?(newState.rawValue)
    }

    private func end(_ session: Session, failure: Failure? = nil, stopReceiver: Bool = false, publishStop: Bool = true) {
        guard self.session === session else { return }
        self.session = nil
        volume = nil
        volumeRequestID = nil
        session.heartbeatTask?.cancel()
        session.rejoinTask?.cancel()
        session.connection.stateUpdateHandler = nil
        if stopReceiver, session.launchRequestID != nil {
            stopAndClose(session)
        } else {
            session.connection.cancel()
        }
        session.pending?.resolve(.failure(failure as Error? ?? CancellationError()))
        session.pending = nil
        if publishStop { publish(.stopped) }
        if let failure, self.session == nil {
            if session.receiver == nil && session.rejoin == nil { onError?(failure.message) } else { onLostContact?(failure.message) }
        }
    }

    private func stopAndClose(_ session: Session) {
        var frames = Data()
        func append(_ command: CastCommand, on namespace: CastNamespace, to destination: String) {
            if let frame = try? command.frame(from: session.senderID, to: destination, on: namespace) {
                frames.append(frame)
            }
        }
        if let receiver = session.receiver ?? session.rejoin?.receiver {
            if let mediaSessionID = session.pending?.mediaSessionID ?? session.activeMediaSessionID {
                append(.init(type: "STOP", requestId: session.nextRequestID(), sessionId: receiver.sessionID,
                             mediaSessionId: mediaSessionID), on: .media, to: receiver.transportID)
            }
            append(.init(type: "STOP", requestId: session.nextRequestID(), sessionId: receiver.sessionID),
                   on: .receiver, to: Self.receiverID)
            append(.init(type: "CLOSE"), on: .connection, to: receiver.transportID)
        }
        append(.init(type: "CLOSE"), on: .connection, to: Self.receiverID)
        let connection = session.connection
        let id = ObjectIdentifier(connection)
        pendingStops[id] = connection
        connection.send(content: frames, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pendingStops.removeValue(forKey: id)
                connection.cancel()
            }
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(2)) { [weak self] in
            self?.pendingStops.removeValue(forKey: id)
            connection.cancel()
        }
    }
}
