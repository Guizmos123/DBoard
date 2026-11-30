import Foundation

/// Uses only the caller's authenticated WebSocket. Each stream owns its subscription.
@MainActor
final class HACalendarClient {
    private struct Subscription {
        let session: UUID
        let continuation: AsyncThrowingStream<[CalendarEvent], Error>.Continuation
        var receivedInitial = false
        var lease: HACalendarSubscriptionPool.Lease?
        var initialTimeout: Task<Void, Never>?
    }
    private struct Pending {
        let token: UUID
        let session: UUID
        let sourceID: String
        let period: CalendarPeriod
    }
    private var pending: [Pending] = []
    private var initialLoads = Set<UUID>()
    private let pool: HACalendarSubscriptionPool
    private let connection: any HAEntityCommanding
    private var subscriptions: [UUID: Subscription] = [:]

    init(connection: any HAEntityCommanding, pool: HACalendarSubscriptionPool? = nil) {
        self.connection = connection
        self.pool = pool ?? HACalendarSubscriptionPool(connection: connection)
    }

    func events(sourceID: String, period: CalendarPeriod) -> AsyncThrowingStream<[CalendarEvent], Error> {
        let token = UUID()
        let (stream, continuation) = AsyncThrowingStream<[CalendarEvent], Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        guard let session = connection.activeSessionID else {
            continuation.finish(throwing: HARouterError.noSession)
            return stream
        }
        subscriptions[token] = Subscription(session: session, continuation: continuation)
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in await self?.close(token) }
        }
        pending.append(Pending(token: token, session: session, sourceID: sourceID, period: period))
        drain()
        return stream
    }

    private func drain() {
        while initialLoads.count < 2, !pending.isEmpty {
            let request = pending.removeFirst()
            guard subscriptions[request.token] != nil else { continue }
            initialLoads.insert(request.token)
            subscriptions[request.token]?.initialTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                self?.finish(request.token, error: CalendarEngineError.initialTimeout)
            }
            // Complete the handshake even after cancellation, to recover and close its HA ID.
            Task { [weak self] in
                await self?.open(request.token, session: request.session, sourceID: request.sourceID, period: request.period)
            }
        }
    }

    private func releaseInitial(_ token: UUID) {
        initialLoads.remove(token)
        drain()
    }

    private func open(_ token: UUID, session: UUID, sourceID: String, period: CalendarPeriod) async {
        guard subscriptions[token] != nil, connection.activeSessionID == session else {
            finish(token, error: HARouterError.disconnected)
            releaseInitial(token)
            return
        }
        do {
            let lease = try await pool.subscribe(source: sourceID, start: period.start, end: period.end) { [weak self] event in
                let signpost = DBoardPerformance.begin("CalendarPrepare")
                defer { DBoardPerformance.end("CalendarPrepare", signpost) }
                let result: Result<[CalendarEvent], CalendarEngineError>
                do {
                    guard let values = event.objectValue?["events"] else { throw CalendarEngineError.invalidPayload }
                    if values == .null { throw CalendarEngineError.sourceUnavailable }
                    result = .success(try CalendarEventDecoder.decode(values, sourceID: sourceID).filter { $0.overlaps(period) })
                } catch { result = .failure((error as? CalendarEngineError) ?? .invalidPayload) }
                return { [weak self] in
                    guard let self, self.connection.activeSessionID == session, self.subscriptions[token] != nil else { return }
                    switch result {
                    case let .success(events): self.receive(events, token: token)
                    case let .failure(error): self.finish(token, error: error)
                    }
                }
            }
            guard connection.activeSessionID == session else {
                pool.release(lease)
                finish(token, error: HARouterError.disconnected)
                releaseInitial(token)
                return
            }
            if subscriptions[token] != nil {
                subscriptions[token]?.lease = lease
                if subscriptions[token]?.receivedInitial == true { releaseInitial(token) }
            } else {
                pool.release(lease)
                releaseInitial(token)
            }
        } catch {
            guard subscriptions[token] != nil, connection.activeSessionID == session else {
                finish(token, error: HARouterError.disconnected)
                releaseInitial(token)
                return
            }
            // The existing router preserves the rejection message, not the error code.
            // Never fall back for permission failures, timeouts or malformed responses.
            if Self.isUnsupported(error) {
                await fallback(token, sourceID: sourceID, period: period, session: session)
            } else { finish(token, error: error) }
            releaseInitial(token)
        }
    }

    private func fallback(_ token: UUID, sourceID: String, period: CalendarPeriod, session: UUID) async {
        do {
            let lease = try await pool.subscribe(source: sourceID, start: period.start, end: period.end, fallback: true) { [weak self] response in
                let result: Result<[CalendarEvent], CalendarEngineError>
                do {
                    guard let values = response.objectValue?["events"] else {
                        throw CalendarEngineError.invalidPayload
                    }
                    result = .success(try CalendarEventDecoder.decode(values, sourceID: sourceID).filter { $0.overlaps(period) })
                } catch { result = .failure((error as? CalendarEngineError) ?? .invalidPayload) }
                return { [weak self] in
                    guard let self, self.subscriptions[token] != nil, self.connection.activeSessionID == session else { return }
                    switch result {
                    case let .success(events):
                        self.receive(events, token: token)
                        self.subscriptions[token]?.continuation.finish()
                    case let .failure(error): self.finish(token, error: error)
                    }
                }
            }
            if subscriptions[token] != nil { subscriptions[token]?.lease = lease }
            else { pool.release(lease) }
        } catch { finish(token, error: error) }
    }

    private func receive(_ events: [CalendarEvent], token: UUID) {
        subscriptions[token]?.initialTimeout?.cancel()
        subscriptions[token]?.initialTimeout = nil
        subscriptions[token]?.receivedInitial = true
        if subscriptions[token]?.lease != nil { releaseInitial(token) }
        subscriptions[token]?.continuation.yield(events)
    }

    private func finish(_ token: UUID, error: Error) {
        subscriptions[token]?.continuation.finish(throwing: error)
    }

    private func close(_ token: UUID) async {
        guard let record = subscriptions.removeValue(forKey: token) else { return }
        record.initialTimeout?.cancel()
        pending.removeAll { $0.token == token }
        if record.lease != nil || !initialLoads.contains(token) { releaseInitial(token) }
        if let lease = record.lease { pool.release(lease) }
    }

    static func isUnsupported(_ error: Error) -> Bool {
        guard case let HARouterError.rejected(message) = error else { return false }
        let text = message.lowercased()
        return text == "unknown command" || text == "unknown command." || text == "unknown_command"
            || text == "unknown command calendar/event/subscribe"
    }

    private static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
}
