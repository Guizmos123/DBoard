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
    func sessionEvents() -> AsyncStream<HAWebSocketSessionEvent>
    func sendCommand(type: String, payload: [String: JSONValue], timeout: Duration) async throws -> HACommandResponse
    func subscribe(
        type: String,
        payload: [String: JSONValue],
        timeout: Duration,
        eventHandler: @escaping WebSocketMessageRouter.EventHandler
    ) async throws -> HACommandResponse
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
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            state = .authenticationRefused("Le token est vide.")
            return
        }
        let replacesCurrentAttempt = self.configuration != nil
            && (self.configuration != configuration || self.token != token)
        if replacesCurrentAttempt {
            generation += 1
            reconnectTask?.cancel()
            reconnectTask = nil
            await closeCurrentTransport()
            while connectionInProgress { await Task.yield() }
        }
        self.configuration = configuration
        self.token = token
        voluntarilyDisconnected = false
        isSuspended = false
        startPathMonitoringIfNeeded()
        guard state != .connected, !connectionInProgress, reconnectTask == nil else { return }
        guard networkAvailable else { state = .offline; return }
        let currentGeneration = generation
        let outcome = await tryEndpoints(generation: currentGeneration)
        handle(outcome: outcome, generation: currentGeneration)
    }

    func disconnect() async {
        voluntarilyDisconnected = true
        isSuspended = false
        generation += 1
        cancelManagedTasks()
        await closeCurrentTransport()
        reconnectAttempt = 0
        state = configuration == nil ? .notConfigured : .disconnected
    }

    func suspend() async {
        guard !voluntarilyDisconnected else { return }
        isSuspended = true
        generation += 1
        cancelManagedTasks(keepingPathMonitor: true)
        await closeCurrentTransport()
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
        state = .notConfigured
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

    private func performCommand(
        type: String,
        payload: [String: JSONValue],
        timeout: Duration,
        eventHandler: WebSocketMessageRouter.EventHandler?
    ) async throws -> HACommandResponse {
        guard state == .connected, let transport = activeTransport, let session = currentSessionID else {
            throw HARouterError.noSession
        }
        return try await messageRouter.request(
            type: type, payload: payload, transport: transport,
            session: session, timeout: timeout, eventHandler: eventHandler
        )
    }

    private func tryEndpoints(generation expectedGeneration: Int) async -> ConnectionOutcome {
        guard !connectionInProgress, let configuration, let token else { return .temporaryFailure }
        connectionInProgress = true
        defer { connectionInProgress = false }

        for endpoint in resolver.endpoints(for: configuration) {
            guard expectedGeneration == generation, !voluntarilyDisconnected, networkAvailable else {
                return .cancelled
            }
            await closeCurrentTransport()
            let transport = transportFactory()
            activeTransport = transport
            state = .connecting
            do {
                let first = try await withTimeout(connectionTimeout) {
                    try await transport.connect(to: endpoint.webSocketURL)
                    return try await transport.receive()
                }
                guard try Self.messageType(first) == "auth_required" else {
                    throw HAClientError.unexpectedMessage
                }
                state = .authenticating
                let payload = try JSONEncoder().encode(AuthenticationMessage(accessToken: token))
                let response = try await withTimeout(authenticationTimeout) {
                    try await transport.send(text: String(decoding: payload, as: UTF8.self))
                    return try await transport.receive()
                }
                let envelope = try JSONDecoder().decode(AuthenticationResponse.self, from: Data(response.utf8))
                switch envelope.type {
                case "auth_ok":
                    let session = UUID()
                    currentSessionID = session
                    await messageRouter.beginSession(session)
                    activeEndpoint = endpoint.kind
                    state = .connected
                    beginSocketMonitoring(transport: transport, session: session, generation: expectedGeneration)
                    yieldSessionEvent(.authenticated(session))
                    beginStabilization(generation: expectedGeneration)
                    return .connected
                case "auth_invalid":
                    await closeCurrentTransport()
                    return .authenticationRefused(envelope.message ?? "Token refusé par Home Assistant.")
                default:
                    throw HAClientError.unexpectedMessage
                }
            } catch is CancellationError {
                await closeCurrentTransport()
                return .cancelled
            } catch {
                await closeCurrentTransport()
                continue
            }
        }
        return .temporaryFailure
    }

    private func handle(outcome: ConnectionOutcome, generation expectedGeneration: Int) {
        guard expectedGeneration == generation else { return }
        switch outcome {
        case .connected, .cancelled:
            break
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
            await closeCurrentTransport()
            if !voluntarilyDisconnected { state = .offline }
        case .available:
            let wasUnavailable = !networkAvailable
            networkAvailable = true
            guard wasUnavailable, !voluntarilyDisconnected, !isSuspended, state != .connected else { return }
            generation += 1
            scheduleReconnect(immediate: true)
        }
    }

    private func closeCurrentTransport() async {
        socketMonitorTask?.cancel()
        socketMonitorTask = nil
        if let session = currentSessionID {
            currentSessionID = nil
            await messageRouter.endSession(session)
            yieldSessionEvent(.disconnected(session))
        }
        if let activeTransport { await activeTransport.disconnect() }
        activeTransport = nil
        activeEndpoint = nil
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
