import Foundation
import Synchronization
import Testing
@testable import Dboard

@MainActor
struct HomeAssistantClientTests {
    @Test func connectsToLocalEndpointFirst() async throws {
        let factory = TestTransportFactory([.success])
        let client = makeClient(factory)
        await client.connect(configuration: try dualConfiguration(), token: "test-token")
        #expect(client.state == .connected)
        #expect(client.activeEndpoint == .local)
        #expect(factory.metrics.createdCount == 1)
        await client.disconnect()
    }

    @Test func fallsBackFromLocalToRemoteWithoutParallelSockets() async throws {
        let factory = TestTransportFactory([.connectionFailure, .success])
        let client = makeClient(factory)
        await client.connect(configuration: try dualConfiguration(), token: "test-token")
        #expect(client.state == .connected)
        #expect(client.activeEndpoint == .remote)
        #expect(factory.metrics.createdCount == 2)
        #expect(factory.metrics.maximumActiveCount == 1)
        await client.disconnect()
    }

    @Test func reportsBothEndpointsUnavailable() async throws {
        let factory = TestTransportFactory([.connectionFailure, .connectionFailure])
        let client = makeClient(factory)
        await client.connect(configuration: try dualConfiguration(), token: "test-token")
        #expect(client.state == .reconnecting(1) || client.state == .error("Aucun serveur Home Assistant n’est joignable."))
        await client.disconnect()
    }

    @Test func supportsOnlyLocalOrOnlyRemote() async throws {
        let localFactory = TestTransportFactory([.success])
        let localClient = makeClient(localFactory)
        let local = try HAConnectionConfiguration(localAddress: "http://homeassistant.local:8123", remoteAddress: nil)
        await localClient.connect(configuration: local, token: "test-token")
        #expect(localClient.activeEndpoint == .local)
        await localClient.disconnect()

        let remoteFactory = TestTransportFactory([.success])
        let remoteClient = makeClient(remoteFactory)
        let remote = try HAConnectionConfiguration(localAddress: nil, remoteAddress: "https://ha.example.com")
        await remoteClient.connect(configuration: remote, token: "test-token")
        #expect(remoteClient.activeEndpoint == .remote)
        await remoteClient.disconnect()
    }

    @Test func authenticationRefusalNeverRetries() async throws {
        let factory = TestTransportFactory([.authenticationRefused, .success])
        let client = makeClient(factory)
        await client.connect(configuration: try dualConfiguration(), token: "invalid-token")
        try await Task.sleep(for: .milliseconds(80))
        #expect(client.state == .authenticationRefused("Invalid access token"))
        #expect(factory.metrics.createdCount == 1)
        await client.disconnect()
    }

    @Test func voluntaryDisconnectPreventsReconnect() async throws {
        let factory = TestTransportFactory([.success, .success])
        let client = makeClient(factory)
        await client.connect(configuration: try dualConfiguration(), token: "test-token")
        await client.disconnect()
        await client.networkStatusChanged(.unavailable)
        await client.networkStatusChanged(.available)
        try await Task.sleep(for: .milliseconds(30))
        #expect(client.state == .disconnected)
        #expect(factory.metrics.createdCount == 1)
    }

    @Test func simultaneousConnectRequestsCreateOneSocket() async throws {
        let factory = TestTransportFactory([.success, .success])
        let client = makeClient(factory)
        let configuration = try dualConfiguration()
        async let first: Void = client.connect(configuration: configuration, token: "test-token")
        async let second: Void = client.connect(configuration: configuration, token: "test-token")
        _ = await (first, second)
        #expect(factory.metrics.createdCount == 1)
        #expect(factory.metrics.maximumActiveCount == 1)
        await client.disconnect()
    }

    @Test func foregroundResumeAuthenticatesAgain() async throws {
        let factory = TestTransportFactory([.success, .success])
        let client = makeClient(factory)
        await client.connect(configuration: try dualConfiguration(), token: "test-token")
        await client.suspend()
        await client.networkStatusChanged(.unavailable)
        await client.networkStatusChanged(.available)
        try await Task.sleep(for: .milliseconds(20))
        #expect(factory.metrics.createdCount == 1)
        await client.resume()
        #expect(client.state == .connected)
        #expect(factory.metrics.createdCount == 2)
        await client.disconnect()
    }

    @Test func networkLossAndRestorationReconnects() async throws {
        let factory = TestTransportFactory([.success, .success])
        let client = makeClient(factory)
        await client.connect(configuration: try dualConfiguration(), token: "test-token")
        await client.networkStatusChanged(.unavailable)
        #expect(client.state == .offline)
        await client.networkStatusChanged(.available)
        await waitUntil { client.state == .connected }
        #expect(factory.metrics.createdCount == 2)
        await client.disconnect()
    }

    @Test func replacingEndpointCancelsPreviousAttempt() async throws {
        let factory = TestTransportFactory([.timeout, .success])
        let client = makeClient(factory, timeout: .milliseconds(30))
        let old = try HAConnectionConfiguration(localAddress: "http://homeassistant.local:8123", remoteAddress: nil)
        let replacement = try HAConnectionConfiguration(localAddress: nil, remoteAddress: "https://ha.example.com")
        let first = Task { await client.connect(configuration: old, token: "test-token") }
        await waitUntil { factory.metrics.createdCount == 1 }
        await client.connect(configuration: replacement, token: "test-token")
        await first.value
        #expect(client.state == .connected)
        #expect(client.activeEndpoint == .remote)
        #expect(factory.metrics.maximumActiveCount == 1)
        await client.disconnect()
    }

    @Test func connectionTimeoutFallsBack() async throws {
        let factory = TestTransportFactory([.timeout, .success])
        let client = makeClient(factory, timeout: .milliseconds(20))
        await client.connect(configuration: try dualConfiguration(), token: "test-token")
        #expect(client.activeEndpoint == .remote)
        await client.disconnect()
    }

    private func makeClient(_ factory: TestTransportFactory, timeout: Duration = .milliseconds(100)) -> HomeAssistantClientModel {
        HomeAssistantClientModel(
            transportFactory: { factory.make() },
            pathMonitor: SilentNetworkMonitor(),
            reconnectPolicy: .init(initialDelay: .seconds(1), maximumDelay: .seconds(1), jitterFraction: 0),
            connectionTimeout: timeout,
            authenticationTimeout: timeout,
            stabilizationDelay: .zero
        )
    }

    private func dualConfiguration() throws -> HAConnectionConfiguration {
        try HAConnectionConfiguration(
            localAddress: "http://homeassistant.local:8123",
            remoteAddress: "https://ha.example.com"
        )
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<100 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }
}

private enum TransportBehavior: Equatable, Sendable {
    case success, authenticationRefused, connectionFailure, timeout
}

private final class TestTransportFactory: Sendable {
    let metrics = TransportMetrics()
    private let behaviors: Mutex<[TransportBehavior]>

    init(_ behaviors: [TransportBehavior]) { self.behaviors = Mutex(behaviors) }

    func make() -> any WebSocketTransport {
        let behavior = behaviors.withLock { values in
            values.isEmpty ? .connectionFailure : values.removeFirst()
        }
        metrics.recordCreation()
        return ScriptedTransport(behavior: behavior, metrics: metrics)
    }
}

private final class TransportMetrics: Sendable {
    private struct State { var created = 0; var active = 0; var maximumActive = 0 }
    private let state = Mutex(State())
    var createdCount: Int { state.withLock { $0.created } }
    var maximumActiveCount: Int { state.withLock { $0.maximumActive } }
    func recordCreation() { state.withLock { $0.created += 1 } }
    func opened() { state.withLock { $0.active += 1; $0.maximumActive = max($0.maximumActive, $0.active) } }
    func closed() { state.withLock { $0.active = max(0, $0.active - 1) } }
}

private actor ScriptedTransport: WebSocketTransport {
    let behavior: TransportBehavior
    let metrics: TransportMetrics
    var receiveCount = 0
    var open = false

    init(behavior: TransportBehavior, metrics: TransportMetrics) {
        self.behavior = behavior
        self.metrics = metrics
    }

    func connect(to url: URL) async throws {
        if behavior == .connectionFailure { throw URLError(.cannotConnectToHost) }
        open = true
        metrics.opened()
    }

    func send(text: String) async throws {}

    func receive() async throws -> String {
        if behavior == .timeout {
            try await Task.sleep(for: .seconds(3_600))
            throw CancellationError()
        }
        defer { receiveCount += 1 }
        if receiveCount == 0 { return #"{"type":"auth_required"}"# }
        if receiveCount == 1, behavior == .authenticationRefused {
            return #"{"type":"auth_invalid","message":"Invalid access token"}"#
        }
        if receiveCount == 1 { return #"{"type":"auth_ok"}"# }
        try await Task.sleep(for: .seconds(3_600))
        throw CancellationError()
    }

    func disconnect() {
        if open { open = false; metrics.closed() }
    }
}

private actor SilentNetworkMonitor: NetworkPathMonitoring {
    func updates() -> AsyncStream<NetworkPathStatus> { AsyncStream { _ in } }
    func cancel() {}
}
