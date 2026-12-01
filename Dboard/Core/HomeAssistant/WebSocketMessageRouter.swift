import Foundation

struct HACommandResponse: Equatable, Sendable {
    let id: Int
    let success: Bool
    let result: JSONValue?
    let errorCode: String?
    let errorMessage: String?
}

enum HARouterError: LocalizedError, Equatable {
    case noSession, timeout, disconnected, cancelled, rejected(String)
    var errorDescription: String? {
        switch self {
        case .noSession: "Aucune session Home Assistant authentifiée."
        case .timeout: "La requête Home Assistant a expiré."
        case .disconnected: "La connexion Home Assistant a été fermée."
        case .cancelled: "La requête Home Assistant a été annulée."
        case let .rejected(message): message
        }
    }
}

actor WebSocketMessageRouter {
    typealias PreparedDelivery = @MainActor @Sendable () -> Void
    typealias ValuePreparation = @Sendable (JSONValue) -> PreparedDelivery
    typealias ValueFilter = @Sendable (JSONValue) -> JSONValue?
    typealias EventHandler = @MainActor @Sendable (JSONValue) -> Void
    typealias EntityEventHandler = @MainActor @Sendable (HAPreparedEntityEvent) -> Void
    typealias EventPreparation = @Sendable (JSONValue, Bool) -> HAPreparedEntityEvent
    typealias SnapshotPreparation = @Sendable (JSONValue) throws -> HAPreparedEntitySnapshot
    typealias SnapshotHandler = @MainActor @Sendable (HAPreparedEntitySnapshot) -> Void

    private struct Pending {
        let continuation: CheckedContinuation<HACommandResponse, Error>
        let timeoutTask: Task<Void, Never>
        let resultPreparation: ValuePreparation?
        let resultFilter: ValueFilter?
        let snapshotPreparation: SnapshotPreparation?
        let snapshotHandler: SnapshotHandler?
        let failedSubscriptionTransport: (any WebSocketTransport)?
    }

    private var sessionID: UUID?
    private var nextID = 1
    private var pending: [Int: Pending] = [:]
    private struct Subscription {
        let valuePreparation: ValuePreparation?
        let handler: EventHandler?
        let entityHandler: EntityEventHandler?
        let filter: ValueFilter?
        let preparation: EventPreparation?
        var initial = true

        init(handler: EventHandler? = nil, entityHandler: EntityEventHandler? = nil,
             filter: ValueFilter?, preparation: EventPreparation? = nil, valuePreparation: ValuePreparation? = nil) {
            self.valuePreparation = valuePreparation
            self.handler = handler; self.entityHandler = entityHandler
            self.filter = filter; self.preparation = preparation
        }
    }
    private var subscriptions: [Int: Subscription] = [:]

    func beginSession(_ id: UUID) {
        endSession(reason: .disconnected)
        sessionID = id
        nextID = 1
    }

    func endSession(_ id: UUID? = nil, reason: HARouterError = .disconnected) {
        if let id, id != sessionID { return }
        for request in pending.values {
            request.timeoutTask.cancel()
            request.continuation.resume(throwing: reason)
        }
        pending.removeAll()
        subscriptions.removeAll()
        sessionID = nil
    }

    func request(
        type: String, payload: [String: JSONValue] = [:], transport: any WebSocketTransport,
        session: UUID, timeout: Duration, eventHandler: EventHandler? = nil
    ) async throws -> HACommandResponse {
        try await requestFiltered(type: type, payload: payload, transport: transport,
                                  session: session, timeout: timeout, eventHandler: eventHandler)
    }

    func requestFiltered(
        type: String,
        payload: [String: JSONValue] = [:],
        transport: any WebSocketTransport,
        session expectedSession: UUID,
        timeout: Duration,
        eventFilter: ValueFilter? = nil,
        resultFilter: ValueFilter? = nil,
        cleanupFailedSubscription: Bool = false,
        eventHandler: EventHandler? = nil
    ) async throws -> HACommandResponse {
        try await performRequest(type: type, payload: payload, transport: transport, session: expectedSession,
            timeout: timeout, subscription: eventHandler.map { Subscription(handler: $0, filter: eventFilter) },
            resultFilter: resultFilter, cleanupFailedSubscription: cleanupFailedSubscription)
    }

    /// Preparation is synchronous on this serial router; delivery is awaited in
    /// wire order. No detached task or unbounded event queue is introduced.
    func requestPrepared(type: String, payload: [String: JSONValue], transport: any WebSocketTransport,
                         session: UUID, timeout: Duration, subscription: Bool,
                         preparation: @escaping ValuePreparation) async throws -> HACommandResponse {
        try await performRequest(type: type, payload: payload, transport: transport, session: session,
            timeout: timeout,
            subscription: subscription ? Subscription(filter: nil, valuePreparation: preparation) : nil,
            resultPreparation: subscription ? nil : preparation)
    }

    func requestEntityEvents(
        type: String, payload: [String: JSONValue], transport: any WebSocketTransport, session: UUID,
        timeout: Duration, filter: @escaping ValueFilter, preparation: @escaping EventPreparation,
        eventHandler: @escaping EntityEventHandler
    ) async throws -> HACommandResponse {
        try await performRequest(type: type, payload: payload, transport: transport, session: session,
            timeout: timeout, subscription: Subscription(entityHandler: eventHandler, filter: filter, preparation: preparation))
    }

    func requestEntitySnapshot(
        payload: [String: JSONValue], transport: any WebSocketTransport, session: UUID, timeout: Duration,
        filter: @escaping ValueFilter, preparation: @escaping SnapshotPreparation, onSnapshot: @escaping SnapshotHandler
    ) async throws -> HACommandResponse {
        try await performRequest(type: "get_states", payload: payload, transport: transport, session: session,
            timeout: timeout, resultFilter: filter, snapshotPreparation: preparation, snapshotHandler: onSnapshot)
    }

    private func performRequest(
        type: String, payload: [String: JSONValue], transport: any WebSocketTransport,
        session expectedSession: UUID, timeout: Duration, subscription: Subscription? = nil,
        resultFilter: ValueFilter? = nil, snapshotPreparation: SnapshotPreparation? = nil,
        snapshotHandler: SnapshotHandler? = nil, resultPreparation: ValuePreparation? = nil,
        cleanupFailedSubscription: Bool = false
    ) async throws -> HACommandResponse {
        guard sessionID == expectedSession else { throw HARouterError.noSession }
        let id = nextID
        nextID += 1
        if let subscription { subscriptions[id] = subscription }
        var command = payload
        command["id"] = .number(Double(id))
        command["type"] = .string(type)
        let text = String(decoding: try JSONEncoder().encode(JSONValue.object(command)), as: UTF8.self)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let timeoutTask = Task { [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    await self?.failRequest(id: id, session: expectedSession, error: .timeout)
                }
                pending[id] = Pending(continuation: continuation, timeoutTask: timeoutTask, resultPreparation: resultPreparation, resultFilter: resultFilter,
                                      snapshotPreparation: snapshotPreparation, snapshotHandler: snapshotHandler,
                                      failedSubscriptionTransport: cleanupFailedSubscription ? transport : nil)
                Task { [weak self] in
                    do { try await transport.send(text: text) }
                    catch { await self?.failRequest(id: id, session: expectedSession, error: .disconnected) }
                }
            }
        } onCancel: {
            Task { [weak self] in await self?.failRequest(id: id, session: expectedSession, error: .cancelled) }
        }
    }

    func route(text: String, session incomingSession: UUID) async {
        guard incomingSession == sessionID,
              let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
              let object = value.objectValue,
              let type = object["type"]?.stringValue,
              let id = object["id"]?.intValue else { return }
        switch type {
        case "result":
            guard let request = pending.removeValue(forKey: id) else { return }
            let rawResult = object["result"]
            let filteredResult = rawResult.flatMap { value in
                if let filter = request.resultFilter { return filter(value) }
                return value
            }
            let response = HACommandResponse(
                id: id,
                success: object["success"]?.boolValue ?? false,
                result: request.snapshotPreparation == nil && request.resultPreparation == nil ? filteredResult : nil,
                errorCode: object["error"]?.objectValue?["code"]?.stringValue,
                errorMessage: object["error"]?.objectValue?["message"]?.stringValue
            )
            request.timeoutTask.cancel()
            if response.success {
                do {
                    if let prepare = request.snapshotPreparation, let commit = request.snapshotHandler {
                        guard let filteredResult else { throw HAEntityDecodingError.invalidPayload }
                        let snapshot = try prepare(filteredResult)
                        // A wire-order barrier: commit the snapshot before receiving
                        // later deltas, rather than rolling back/replaying live states.
                        await commit(snapshot)
                        guard incomingSession == sessionID else { throw HARouterError.disconnected }
                    }
                    if let prepare = request.resultPreparation {
                        let deliver = prepare(filteredResult ?? .null)
                        await deliver()
                        guard incomingSession == sessionID else { throw HARouterError.disconnected }
                    }
                    request.continuation.resume(returning: response)
                } catch { request.continuation.resume(throwing: error) }
            } else {
                subscriptions.removeValue(forKey: id)
                cleanupFailedSubscription(request, id: id, session: incomingSession)
                request.continuation.resume(throwing: HARouterError.rejected(response.errorMessage ?? "Commande refusée."))
            }
        case "event":
            if let event = object["event"], var subscription = subscriptions[id] {
                let selected: JSONValue?
                if let filter = subscription.filter { selected = filter(event) }
                else { selected = event }
                if let selected {
                    if let prepare = subscription.preparation, let handler = subscription.entityHandler {
                        let initial = subscription.initial
                        subscription.initial = false
                        subscriptions[id] = subscription
                        let prepared = prepare(selected, initial)
                        await handler(prepared)
                    } else if let prepare = subscription.valuePreparation {
                        let deliver = prepare(selected)
                        await deliver()
                    } else if let handler = subscription.handler { await handler(selected) }
                }
            }
        case "pong":
            guard let request = pending.removeValue(forKey: id) else { return }
            request.timeoutTask.cancel()
            request.continuation.resume(returning: .init(id: id, success: true, result: nil, errorCode: nil, errorMessage: nil))
        default:
            break
        }
    }

    func removeSubscription(id: Int, session expectedSession: UUID) {
        guard expectedSession == sessionID else { return }
        subscriptions.removeValue(forKey: id)
    }

    private func failRequest(id: Int, session expectedSession: UUID, error: HARouterError) {
        guard expectedSession == sessionID, let request = pending.removeValue(forKey: id) else { return }
        request.timeoutTask.cancel()
        subscriptions.removeValue(forKey: id)
        cleanupFailedSubscription(request, id: id, session: expectedSession)
        request.continuation.resume(throwing: error)
    }

    /// Opt-in for subscriptions whose server listener can precede acknowledgement.
    /// Ordinary commands/subscriptions keep their existing failure behavior.
    private func cleanupFailedSubscription(_ request: Pending, id: Int, session: UUID) {
        guard let transport = request.failedSubscriptionTransport else { return }
        Task {
            _ = try? await self.request(type: "unsubscribe_events",
                payload: ["subscription": .number(Double(id))], transport: transport,
                session: session, timeout: .seconds(5))
        }
    }
}
