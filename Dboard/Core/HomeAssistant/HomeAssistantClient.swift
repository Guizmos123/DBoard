import Foundation
import Observation

enum HAConnectionState: Equatable, Sendable {
    case notConfigured
    case disconnected
    case connecting
    case authenticating
    case connected
    case reconnecting(Int)
    case offline
    case error(String)
    case authenticationRefused(String)

    var canStartConnection: Bool {
        switch self {
        case .connecting, .authenticating, .connected, .reconnecting: false
        default: true
        }
    }

    var shortDescription: String {
        switch self {
        case .notConfigured: "Non configuré"
        case .disconnected: "Déconnecté"
        case .connecting: "Connexion…"
        case .authenticating: "Authentification…"
        case .connected: "Connecté"
        case .reconnecting: "Reconnexion en cours"
        case .offline: "Hors ligne"
        case .error: "Erreur"
        case .authenticationRefused: "Authentification refusée"
        }
    }
}

protocol HomeAssistantClient: AnyObject {
    var state: HAConnectionState { get }
    var activeEndpoint: HAEndpointKind? { get }
    func connect(configuration: HAConnectionConfiguration, token: String) async
    func disconnect() async
    func suspend() async
    func resume() async
}

enum HAWebSocketSessionEvent: Sendable {
    case authenticated(UUID)
    case disconnected(UUID)
}

@MainActor
protocol HAEntityCommanding: AnyObject {
    var activeSessionID: UUID? { get }
    func sessionEvents() -> AsyncStream<HAWebSocketSessionEvent>
    func sendCommand(type: String, payload: [String: JSONValue], timeout: Duration) async throws -> HACommandResponse
    func subscribe(
        type: String,
        payload: [String: JSONValue],
        timeout: Duration,
        eventHandler: @escaping WebSocketMessageRouter.EventHandler
    ) async throws -> HACommandResponse
    func subscribeFiltered(
        type: String, payload: [String: JSONValue], timeout: Duration,
        filter: @escaping WebSocketMessageRouter.ValueFilter,
        eventHandler: @escaping WebSocketMessageRouter.EventHandler
    ) async throws -> HACommandResponse
    func sendFilteredCommand(
        type: String, payload: [String: JSONValue], timeout: Duration,
        filter: @escaping WebSocketMessageRouter.ValueFilter
    ) async throws -> HACommandResponse
    func subscribePreparedEntities(
        type: String, payload: [String: JSONValue], timeout: Duration,
        filter: @escaping WebSocketMessageRouter.ValueFilter,
        preparation: @escaping WebSocketMessageRouter.EventPreparation,
        eventHandler: @escaping WebSocketMessageRouter.EntityEventHandler
    ) async throws -> HACommandResponse
    func sendPreparedEntitySnapshot(
        payload: [String: JSONValue], timeout: Duration, filter: @escaping WebSocketMessageRouter.ValueFilter,
        preparation: @escaping WebSocketMessageRouter.SnapshotPreparation,
        onSnapshot: @escaping WebSocketMessageRouter.SnapshotHandler
    ) async throws -> HACommandResponse
    func subscribePrepared(type: String, payload: [String: JSONValue], timeout: Duration,
                           preparation: @escaping WebSocketMessageRouter.ValuePreparation) async throws -> HACommandResponse
    func sendPreparedCommand(type: String, payload: [String: JSONValue], timeout: Duration,
                             preparation: @escaping WebSocketMessageRouter.ValuePreparation) async throws -> HACommandResponse
    func unsubscribe(subscriptionID: Int, timeout: Duration) async throws
}

extension HAEntityCommanding {
    func subscribePrepared(type: String, payload: [String: JSONValue], timeout: Duration,
                           preparation: @escaping WebSocketMessageRouter.ValuePreparation) async throws -> HACommandResponse {
        try await subscribe(type: type, payload: payload, timeout: timeout) { value in preparation(value)() }
    }
    func sendPreparedCommand(type: String, payload: [String: JSONValue], timeout: Duration,
                             preparation: @escaping WebSocketMessageRouter.ValuePreparation) async throws -> HACommandResponse {
        let response = try await sendCommand(type: type, payload: payload, timeout: timeout)
        if let result = response.result, response.success { preparation(result)() }
        return response
    }

    // Synchronous compatibility adapters for injected clients. Production overrides
    // both requirements and prepares typed data on the existing router actor.
    func subscribePreparedEntities(
        type: String, payload: [String: JSONValue], timeout: Duration,
        filter: @escaping WebSocketMessageRouter.ValueFilter,
        preparation: @escaping WebSocketMessageRouter.EventPreparation,
        eventHandler: @escaping WebSocketMessageRouter.EntityEventHandler
    ) async throws -> HACommandResponse {
        let gate = HACompactInitialGate()
        return try await subscribeFiltered(type: type, payload: payload, timeout: timeout, filter: filter) { value in
            guard let initial = gate.take() else { return }
            eventHandler(preparation(value, initial))
        }
    }
    func sendPreparedEntitySnapshot(
        payload: [String: JSONValue], timeout: Duration, filter: @escaping WebSocketMessageRouter.ValueFilter,
        preparation: @escaping WebSocketMessageRouter.SnapshotPreparation,
        onSnapshot: @escaping WebSocketMessageRouter.SnapshotHandler
    ) async throws -> HACommandResponse {
        let response = try await sendFilteredCommand(type: "get_states", payload: payload, timeout: timeout, filter: filter)
        guard let value = response.result else { throw HAEntityDecodingError.invalidPayload }
        onSnapshot(try preparation(value))
        return HACommandResponse(id: response.id, success: response.success, result: nil,
                                 errorCode: response.errorCode, errorMessage: response.errorMessage)
    }

    // Compatibility for injected command clients; the real transport overrides these
    // requirements so filtering happens on WebSocketMessageRouter, before MainActor.
    func subscribeFiltered(
        type: String, payload: [String: JSONValue], timeout: Duration,
        filter: @escaping WebSocketMessageRouter.ValueFilter,
        eventHandler: @escaping WebSocketMessageRouter.EventHandler
    ) async throws -> HACommandResponse {
        try await subscribe(type: type, payload: payload, timeout: timeout) { event in
            if let selected = filter(event) { eventHandler(selected) }
        }
    }
    func sendFilteredCommand(
        type: String, payload: [String: JSONValue], timeout: Duration,
        filter: @escaping WebSocketMessageRouter.ValueFilter
    ) async throws -> HACommandResponse {
        let response = try await sendCommand(type: type, payload: payload, timeout: timeout)
        return HACommandResponse(id: response.id, success: response.success,
            result: response.result.flatMap(filter), errorCode: response.errorCode, errorMessage: response.errorMessage)
    }

    func unsubscribe(subscriptionID: Int, timeout: Duration) async throws {
        _ = try await sendCommand(
            type: "unsubscribe_events",
            payload: ["subscription": .number(Double(subscriptionID))],
            timeout: timeout
        )
    }
}

@MainActor
@Observable
final class HomeAssistantClientModel: HomeAssistantClient, HAEntityCommanding {
    private(set) var state: HAConnectionState = .notConfigured
    private(set) var activeEndpoint: HAEndpointKind?

    private let transportFactory: @Sendable () -> any WebSocketTransport
    private let resolver: HAEndpointResolver
    private let pathMonitor: any NetworkPathMonitoring
    private let reconnectPolicy: ReconnectPolicy
    private let connectionTimeout: Duration
    private let authenticationTimeout: Duration
    private let stabilizationDelay: Duration
    private let messageRouter = WebSocketMessageRouter()

    private var configuration: HAConnectionConfiguration?
    private var token: String?
    private var activeTransport: (any WebSocketTransport)?
    private var activeAttemptID: UUID?
    private var handshakeTask: Task<String, Error>?
    private var closingTransportTask: Task<Void, Never>?
    private var connectionWaiters: [CheckedContinuation<Void, Never>] = []
    private var socketMonitorTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var pathMonitorTask: Task<Void, Never>?
    private var stabilizationTask: Task<Void, Never>?
    private var reconnectAttempt = 0
    private var generation = 0
    private var connectionInProgress = false
    private var voluntarilyDisconnected = true
    private var isSuspended = false
    private var networkAvailable = true
    private var currentSessionID: UUID?
    @ObservationIgnored private var sessionEventContinuations: [UUID: AsyncStream<HAWebSocketSessionEvent>.Continuation] = [:]

    var activeSessionID: UUID? { currentSessionID }

    init(
        transportFactory: @escaping @Sendable () -> any WebSocketTransport = { URLSessionWebSocketTransport() },
        resolver: HAEndpointResolver = HAEndpointResolver(),
        pathMonitor: any NetworkPathMonitoring = NWPathMonitorService(),
        reconnectPolicy: ReconnectPolicy = .standard,
        connectionTimeout: Duration = .seconds(8),
        authenticationTimeout: Duration = .seconds(10),
        stabilizationDelay: Duration = .seconds(10)
    ) {
        self.transportFactory = transportFactory
        self.resolver = resolver
        self.pathMonitor = pathMonitor
        self.reconnectPolicy = reconnectPolicy
        self.connectionTimeout = connectionTimeout
        self.authenticationTimeout = authenticationTimeout
        self.stabilizationDelay = stabilizationDelay
    }

    func connect(configuration: HAConnectionConfiguration, token: String) async {
        let signpost = DBoardPerformance.begin("HAConnect")
        defer { DBoardPerformance.end("HAConnect", signpost) }
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            state = .authenticationRefused("Le token est vide.")
            return
        }
        let replacesCurrentAttempt = self.configuration != nil
            && (self.configuration != configuration || self.token != token)
        // Reserve the latest request before suspension, so a third request can
        // supersede a replacement which is still waiting for the old handshake.
        self.configuration = configuration
        self.token = token
        if replacesCurrentAttempt {
            generation += 1
            let replacementGeneration = generation
            reconnectTask?.cancel()
            reconnectTask = nil
            await closeCurrentTransport()
            if connectionInProgress { await withCheckedContinuation { connectionWaiters.append($0) } }
            guard replacementGeneration == generation else { return }
            guard !Task.isCancelled else { state = .disconnected; return }
        }
        voluntarilyDisconnected = false
        isSuspended = false
        startPathMonitoringIfNeeded()
        guard (replacesCurrentAttempt || state != .connected), !connectionInProgress, reconnectTask == nil else { return }
        guard networkAvailable else { state = .offline; return }
        let currentGeneration = generation
        let outcome = await tryEndpoints(generation: currentGeneration)
        handle(outcome: outcome, generation: currentGeneration)
    }

    func disconnect() async {
        voluntarilyDisconnected = true
        isSuspended = false
        generation += 1
        let closingGeneration = generation
        cancelManagedTasks()
        await closeCurrentTransport()
        guard closingGeneration == generation else { return }
        reconnectAttempt = 0
        state = configuration == nil ? .notConfigured : .disconnected
    }

    func suspend() async {
        guard !voluntarilyDisconnected else { return }
        isSuspended = true
        generation += 1
        let closingGeneration = generation
        cancelManagedTasks(keepingPathMonitor: true)
        await closeCurrentTransport()
        guard closingGeneration == generation else { return }
        state = .disconnected
    }

    func resume() async {
        guard !voluntarilyDisconnected, let configuration, let token else { return }
        isSuspended = false
        guard state != .connected, !connectionInProgress, reconnectTask == nil else { return }
        await connect(configuration: configuration, token: token)
    }

    func configurationWasRemoved() async {
        configuration = nil
        token = nil
        await disconnect()
        if configuration == nil { state = .notConfigured }
    }

    func sessionEvents() -> AsyncStream<HAWebSocketSessionEvent> {
        let streamID = UUID()
        return AsyncStream { continuation in
            sessionEventContinuations[streamID] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.sessionEventContinuations.removeValue(forKey: streamID) }
            }
            if let currentSessionID { continuation.yield(.authenticated(currentSessionID)) }
        }
    }

    func sendCommand(
        type: String,
        payload: [String: JSONValue] = [:],
        timeout: Duration = .seconds(10)
    ) async throws -> HACommandResponse {
        try await performCommand(type: type, payload: payload, timeout: timeout, eventHandler: nil)
    }

    func subscribe(
        type: String,
        payload: [String: JSONValue] = [:],
        timeout: Duration = .seconds(10),
        eventHandler: @escaping WebSocketMessageRouter.EventHandler
    ) async throws -> HACommandResponse {
        try await performCommand(type: type, payload: payload, timeout: timeout, eventHandler: eventHandler)
    }

    /// Dedicated ZHA permit subscription; never also sends the zha.permit service.
    func subscribeZHAPermit(eventHandler: @escaping WebSocketMessageRouter.EventHandler) async throws -> HACommandResponse {
        guard state == .connected, let transport = activeTransport, let session = currentSessionID else {
            throw HARouterError.noSession
        }
        return try await messageRouter.requestFiltered(
            type: "zha/devices/permit", payload: ["duration": .number(120)],
            transport: transport, session: session, timeout: .seconds(10),
            cleanupFailedSubscription: true, eventHandler: eventHandler)
    }

    /// Page-scoped config entries, with server cleanup even if acknowledgement fails.
    func subscribeConfigEntries(eventHandler: @escaping WebSocketMessageRouter.EventHandler) async throws -> HACommandResponse {
        guard state == .connected, let transport = activeTransport, let session = currentSessionID else {
            throw HARouterError.noSession
        }
        return try await messageRouter.requestFiltered(
            type: "config_entries/subscribe", transport: transport, session: session,
            timeout: .seconds(10), cleanupFailedSubscription: true, eventHandler: eventHandler)
    }

    func subscribeFiltered(
        type: String, payload: [String: JSONValue], timeout: Duration,
        filter: @escaping WebSocketMessageRouter.ValueFilter,
        eventHandler: @escaping WebSocketMessageRouter.EventHandler
    ) async throws -> HACommandResponse {
        try await performCommand(type: type, payload: payload, timeout: timeout,
                                 eventFilter: filter, eventHandler: eventHandler)
    }

    func sendFilteredCommand(
        type: String, payload: [String: JSONValue], timeout: Duration,
        filter: @escaping WebSocketMessageRouter.ValueFilter
    ) async throws -> HACommandResponse {
        try await performCommand(type: type, payload: payload, timeout: timeout,
                                 resultFilter: filter, eventHandler: nil)
    }

    func subscribePrepared(type: String, payload: [String: JSONValue], timeout: Duration,
                           preparation: @escaping WebSocketMessageRouter.ValuePreparation) async throws -> HACommandResponse {
        guard state == .connected, let transport = activeTransport, let session = currentSessionID else { throw HARouterError.noSession }
        return try await messageRouter.requestPrepared(type: type, payload: payload, transport: transport,
            session: session, timeout: timeout, subscription: true, preparation: preparation)
    }
    func sendPreparedCommand(type: String, payload: [String: JSONValue], timeout: Duration,
                             preparation: @escaping WebSocketMessageRouter.ValuePreparation) async throws -> HACommandResponse {
        guard state == .connected, let transport = activeTransport, let session = currentSessionID else { throw HARouterError.noSession }
        return try await messageRouter.requestPrepared(type: type, payload: payload, transport: transport,
            session: session, timeout: timeout, subscription: false, preparation: preparation)
    }

    func subscribePreparedEntities(
        type: String, payload: [String: JSONValue], timeout: Duration,
        filter: @escaping WebSocketMessageRouter.ValueFilter,
        preparation: @escaping WebSocketMessageRouter.EventPreparation,
        eventHandler: @escaping WebSocketMessageRouter.EntityEventHandler
    ) async throws -> HACommandResponse {
        guard state == .connected, let transport = activeTransport, let session = currentSessionID else { throw HARouterError.noSession }
        return try await messageRouter.requestEntityEvents(type: type, payload: payload, transport: transport,
            session: session, timeout: timeout, filter: filter, preparation: preparation, eventHandler: eventHandler)
    }

    func sendPreparedEntitySnapshot(
        payload: [String: JSONValue], timeout: Duration, filter: @escaping WebSocketMessageRouter.ValueFilter,
        preparation: @escaping WebSocketMessageRouter.SnapshotPreparation,
        onSnapshot: @escaping WebSocketMessageRouter.SnapshotHandler
    ) async throws -> HACommandResponse {
        guard state == .connected, let transport = activeTransport, let session = currentSessionID else { throw HARouterError.noSession }
        return try await messageRouter.requestEntitySnapshot(payload: payload, transport: transport, session: session,
            timeout: timeout, filter: filter, preparation: preparation, onSnapshot: onSnapshot)
    }

    func unsubscribe(subscriptionID: Int, timeout: Duration = .seconds(10)) async throws {
        guard let session = currentSessionID else { throw HARouterError.noSession }
        do {
            _ = try await sendCommand(
                type: "unsubscribe_events",
                payload: ["subscription": .number(Double(subscriptionID))],
                timeout: timeout
            )
            await messageRouter.removeSubscription(id: subscriptionID, session: session)
        } catch {
            await messageRouter.removeSubscription(id: subscriptionID, session: session)
            throw error
        }
    }

    private func performCommand(
        type: String,
        payload: [String: JSONValue],
        timeout: Duration,
        eventFilter: WebSocketMessageRouter.ValueFilter? = nil,
        resultFilter: WebSocketMessageRouter.ValueFilter? = nil,
        eventHandler: WebSocketMessageRouter.EventHandler?
    ) async throws -> HACommandResponse {
        guard state == .connected, let transport = activeTransport, let session = currentSessionID else {
            throw HARouterError.noSession
        }
        return try await messageRouter.requestFiltered(
            type: type, payload: payload, transport: transport,
            session: session, timeout: timeout, eventFilter: eventFilter,
            resultFilter: resultFilter, eventHandler: eventHandler
        )
    }

    private func tryEndpoints(generation expectedGeneration: Int) async -> ConnectionOutcome {
        guard !connectionInProgress, let configuration, let token else { return .temporaryFailure }
        connectionInProgress = true
        defer {
            connectionInProgress = false
            let waiters = connectionWaiters
            connectionWaiters.removeAll(keepingCapacity: true)
            for waiter in waiters { waiter.resume() }
        }

        for endpoint in resolver.endpoints(for: configuration) {
            guard expectedGeneration == generation, !voluntarilyDisconnected, networkAvailable else {
                return .cancelled
            }
            await closeCurrentTransport()
            guard expectedGeneration == generation, !voluntarilyDisconnected, networkAvailable, !Task.isCancelled else { return .cancelled }
            let transport = transportFactory()
            let attempt = UUID()
            activeAttemptID = attempt
            activeTransport = transport
            state = .connecting
            do {
                let connectionTimeout = connectionTimeout
                let connecting = Task {
                    try await withTimeout(connectionTimeout) {
                        try Task.checkCancellation()
                        try await transport.connect(to: endpoint.webSocketURL)
                        try Task.checkCancellation()
                        return try await transport.receive()
                    }
                }
                handshakeTask = connecting
                let first = try await awaitHandshake(connecting, transport: transport)
                guard activeAttemptID == attempt, expectedGeneration == generation else { return .cancelled }
                handshakeTask = nil
                guard try Self.messageType(first) == "auth_required" else {
                    throw HAClientError.unexpectedMessage
                }
                let authSignpost = DBoardPerformance.begin("HAAuthentication")
                defer { DBoardPerformance.end("HAAuthentication", authSignpost) }
                state = .authenticating
                let payload = try JSONEncoder().encode(AuthenticationMessage(accessToken: token))
                let authenticationTimeout = authenticationTimeout
                let authenticating = Task {
                    try await withTimeout(authenticationTimeout) {
                        try Task.checkCancellation()
                        try await transport.send(text: String(decoding: payload, as: UTF8.self))
                        try Task.checkCancellation()
                        return try await transport.receive()
                    }
                }
                handshakeTask = authenticating
                let response = try await awaitHandshake(authenticating, transport: transport)
                guard activeAttemptID == attempt, expectedGeneration == generation else { return .cancelled }
                handshakeTask = nil
                let envelope = try JSONDecoder().decode(AuthenticationResponse.self, from: Data(response.utf8))
                switch envelope.type {
                case "auth_ok":
                    let session = UUID()
                    currentSessionID = session
                    await messageRouter.beginSession(session)
                    guard activeAttemptID == attempt, expectedGeneration == generation, !Task.isCancelled else {
                        await closeCurrentTransport(expectedAttempt: attempt)
                        return .cancelled
                    }
                    activeEndpoint = endpoint.kind
                    state = .connected
                    beginSocketMonitoring(transport: transport, session: session, generation: expectedGeneration)
                    yieldSessionEvent(.authenticated(session))
                    beginStabilization(generation: expectedGeneration)
                    return .connected
                case "auth_invalid":
                    await closeCurrentTransport(expectedAttempt: attempt)
                    return .authenticationRefused(envelope.message ?? "Token refusé par Home Assistant.")
                default:
                    throw HAClientError.unexpectedMessage
                }
            } catch is CancellationError {
                await closeCurrentTransport(expectedAttempt: attempt)
                return .cancelled
            } catch {
                await closeCurrentTransport(expectedAttempt: attempt)
                continue
            }
        }
        return .temporaryFailure
    }

    private func handle(outcome: ConnectionOutcome, generation expectedGeneration: Int) {
        guard expectedGeneration == generation else { return }
        switch outcome {
        case .connected:
            break
        case .cancelled:
            if Task.isCancelled { state = .disconnected }
        case let .authenticationRefused(message):
            state = .authenticationRefused(message)
        case .temporaryFailure:
            state = networkAvailable
                ? .error("Aucun serveur Home Assistant n’est joignable.")
                : .offline
            scheduleReconnect()
        }
    }

    private func scheduleReconnect(immediate: Bool = false) {
        guard reconnectTask == nil, !voluntarilyDisconnected, !isSuspended, networkAvailable,
              configuration != nil, token != nil else { return }
        let expectedGeneration = generation
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            if !immediate {
                self.state = .reconnecting(self.reconnectAttempt + 1)
                do { try await Task.sleep(for: self.reconnectPolicy.delay(forAttempt: self.reconnectAttempt)) }
                catch { self.reconnectTask = nil; return }
            }
            guard expectedGeneration == self.generation, !self.voluntarilyDisconnected else {
                self.reconnectTask = nil
                return
            }
            self.reconnectTask = nil
            let outcome = await self.tryEndpoints(generation: expectedGeneration)
            if case .temporaryFailure = outcome { self.reconnectAttempt += 1 }
            self.handle(outcome: outcome, generation: expectedGeneration)
        }
    }

    private func beginSocketMonitoring(
        transport: any WebSocketTransport,
        session: UUID,
        generation expectedGeneration: Int
    ) {
        socketMonitorTask?.cancel()
        socketMonitorTask = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let message = try await transport.receive()
                    await self?.messageRouter.route(text: message, session: session)
                }
            } catch {
                guard !Task.isCancelled, let self, expectedGeneration == self.generation,
                      !self.voluntarilyDisconnected else { return }
                await self.closeCurrentTransport()
                guard expectedGeneration == self.generation, !self.voluntarilyDisconnected else { return }
                self.state = self.networkAvailable ? .reconnecting(self.reconnectAttempt + 1) : .offline
                self.scheduleReconnect()
            }
        }
    }

    private func beginStabilization(generation expectedGeneration: Int) {
        stabilizationTask?.cancel()
        stabilizationTask = Task { [weak self] in
            guard let self else { return }
            do { try await Task.sleep(for: self.stabilizationDelay) } catch { return }
            if expectedGeneration == self.generation, self.state == .connected { self.reconnectAttempt = 0 }
        }
    }

    private func startPathMonitoringIfNeeded() {
        guard pathMonitorTask == nil else { return }
        pathMonitorTask = Task { [weak self, pathMonitor] in
            let updates = await pathMonitor.updates()
            for await status in updates {
                guard let self, !Task.isCancelled else { return }
                await self.networkStatusChanged(status)
            }
        }
    }

    func networkStatusChanged(_ status: NetworkPathStatus) async {
        switch status {
        case .unavailable:
            guard networkAvailable else { return }
            networkAvailable = false
            generation += 1
            reconnectTask?.cancel()
            reconnectTask = nil
            stabilizationTask?.cancel()
            let closingGeneration = generation
            await closeCurrentTransport()
            guard closingGeneration == generation else { return }
            if !voluntarilyDisconnected { state = .offline }
        case .available:
            let wasUnavailable = !networkAvailable
            networkAvailable = true
            guard wasUnavailable, !voluntarilyDisconnected, !isSuspended, state != .connected else { return }
            generation += 1
            scheduleReconnect(immediate: true)
        }
    }

    private func awaitHandshake(_ phase: Task<String, Error>, transport: any WebSocketTransport) async throws -> String {
        try await withTaskCancellationHandler {
            do {
                let value = try await phase.value
                try Task.checkCancellation()
                return value
            } catch {
                // Explicit socket interruption can surface as URLError.cancelled;
                // preserve the caller's cancellation instead of scheduling a retry.
                try Task.checkCancellation()
                throw error
            }
        } onCancel: {
            phase.cancel()
            // One cancellation bridge for the active phase, never one task per event.
            // Also unblock transports whose receive() ignores Swift task cancellation.
            Task { await transport.disconnect() }
        }
    }

    private func closeCurrentTransport(expectedAttempt: UUID? = nil) async {
        if let expectedAttempt, expectedAttempt != activeAttemptID { return }
        if let closingTransportTask { await closingTransportTask.value; return }
        guard activeTransport != nil || handshakeTask != nil || currentSessionID != nil else { return }
        socketMonitorTask?.cancel()
        socketMonitorTask = nil
        let handshake = handshakeTask
        let transport = activeTransport
        let session = currentSessionID
        handshakeTask = nil
        activeTransport = nil
        activeAttemptID = nil
        currentSessionID = nil
        activeEndpoint = nil
        // Detach ownership before suspension. Every replacement joins this same
        // bounded shutdown, including a connect() which has not actually opened yet.
        handshake?.cancel()
        let closing = Task {
            // Some receive implementations finish only when their socket closes.
            // Interrupt first, then drain and close again to cover a late open.
            if handshake != nil, let transport { await transport.disconnect() }
            _ = try? await handshake?.value
            if let session {
                await messageRouter.endSession(session)
                yieldSessionEvent(.disconnected(session))
            }
            if let transport { await transport.disconnect() }
        }
        closingTransportTask = closing
        await closing.value
        closingTransportTask = nil
    }

    private func yieldSessionEvent(_ event: HAWebSocketSessionEvent) {
        for continuation in sessionEventContinuations.values { continuation.yield(event) }
    }

    private func cancelManagedTasks(keepingPathMonitor: Bool = false) {
        reconnectTask?.cancel()
        reconnectTask = nil
        socketMonitorTask?.cancel()
        socketMonitorTask = nil
        stabilizationTask?.cancel()
        stabilizationTask = nil
        if !keepingPathMonitor {
            pathMonitorTask?.cancel()
            pathMonitorTask = nil
            Task { await pathMonitor.cancel() }
        }
    }

    private static func messageType(_ text: String) throws -> String {
        try JSONDecoder().decode(AuthenticationResponse.self, from: Data(text.utf8)).type
    }
}

private enum ConnectionOutcome {
    case connected, temporaryFailure, authenticationRefused(String), cancelled
}

private struct AuthenticationMessage: Encodable {
    let type = "auth"
    let accessToken: String
    enum CodingKeys: String, CodingKey { case type; case accessToken = "access_token" }
}

private struct AuthenticationResponse: Decodable {
    let type: String
    let message: String?
}

private enum HAClientError: Error { case unexpectedMessage, timeout }

nonisolated private func withTimeout<T: Sendable>(
    _ duration: Duration,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: duration)
            throw HAClientError.timeout
        }
        guard let result = try await group.next() else { throw HAClientError.timeout }
        group.cancelAll()
        return result
    }
}
