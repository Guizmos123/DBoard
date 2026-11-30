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

    @Test func replacingAnAlreadyAuthenticatedEndpointConnectsToTheNewEndpoint() async throws {
        let factory = TestTransportFactory([.success, .success])
        let client = makeClient(factory)
        let local = try HAConnectionConfiguration(localAddress: "http://homeassistant.local:8123", remoteAddress: nil)
        let remote = try HAConnectionConfiguration(localAddress: nil, remoteAddress: "https://ha.example.com")
        await client.connect(configuration: local, token: "test-token")
        let session = client.activeSessionID
        await client.connect(configuration: remote, token: "test-token")
        #expect(client.state == .connected)
        #expect(client.activeEndpoint == .remote)
        #expect(client.activeSessionID != session)
        #expect(factory.metrics.createdCount == 2)
        #expect(factory.metrics.maximumActiveCount == 1)
        await client.disconnect()
    }

    @Test func replacementDrainsAConnectThatOpensAfterCancellation() async throws {
        let factory = DeferredOpeningFactory()
        let client = HomeAssistantClientModel(transportFactory: { factory.make() }, pathMonitor: SilentNetworkMonitor(),
            reconnectPolicy: .init(initialDelay: .seconds(1), maximumDelay: .seconds(1), jitterFraction: 0),
            connectionTimeout: .seconds(2), authenticationTimeout: .seconds(2), stabilizationDelay: .zero)
        let local = try HAConnectionConfiguration(localAddress: "http://homeassistant.local:8123", remoteAddress: nil)
        let remote = try HAConnectionConfiguration(localAddress: nil, remoteAddress: "https://ha.example.com")
        let first = Task { await client.connect(configuration: local, token: "test-token") }
        defer { factory.gate.release() }
        await waitUntil { factory.gate.isWaiting }
        #expect(factory.gate.isWaiting)
        let replacement = Task { await client.connect(configuration: remote, token: "test-token") }
        for _ in 0..<50 { await Task.yield() }
        #expect(factory.metrics.createdCount == 1) // No replacement socket until shutdown has drained.
        factory.gate.release()
        await first.value; await replacement.value
        #expect(client.state == .connected)
        #expect(client.activeEndpoint == .remote)
        #expect(factory.metrics.maximumActiveCount == 1)
        await client.disconnect()
    }

    @Test func newestEndpointWinsWhileTwoReplacementsWaitForTheOldHandshake() async throws {
        let factory = DeferredOpeningFactory()
        let client = HomeAssistantClientModel(transportFactory: { factory.make() }, pathMonitor: SilentNetworkMonitor(),
            connectionTimeout: .seconds(2), authenticationTimeout: .seconds(2))
        let local = try HAConnectionConfiguration(localAddress: "http://homeassistant.local:8123", remoteAddress: nil)
        let remote = try HAConnectionConfiguration(localAddress: nil, remoteAddress: "https://ha.example.com")
        let first = Task { await client.connect(configuration: local, token: "test-token") }
        defer { factory.gate.release() }
        await waitUntil { factory.gate.isWaiting }
        let middle = Task { await client.connect(configuration: remote, token: "test-token") }
        for _ in 0..<50 { await Task.yield() }
        let latest = Task { await client.connect(configuration: local, token: "test-token") }
        for _ in 0..<50 { await Task.yield() }
        factory.gate.release()
        await first.value; await middle.value; await latest.value
        #expect(client.state == .connected)
        #expect(client.activeEndpoint == .local)
        #expect(factory.metrics.createdCount == 2)
        #expect(factory.metrics.maximumActiveCount == 1)
        await client.disconnect()
    }

    @Test func replacementInterruptsAReceiveWhichOnlyCompletesOnDisconnect() async throws {
        let factory = DisconnectDrivenFactory()
        let client = HomeAssistantClientModel(transportFactory: { factory.make() }, pathMonitor: SilentNetworkMonitor(),
            connectionTimeout: .seconds(2), authenticationTimeout: .seconds(2))
        let local = try HAConnectionConfiguration(localAddress: "http://homeassistant.local:8123", remoteAddress: nil)
        let remote = try HAConnectionConfiguration(localAddress: nil, remoteAddress: "https://ha.example.com")
        let watchdogFired = Mutex(false)
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            watchdogFired.withLock { $0 = true }
            await factory.blocked.disconnect()
        }
        defer { watchdog.cancel() }
        let first = Task { await client.connect(configuration: local, token: "test-token") }
        await waitUntil { factory.flag.waiting }
        #expect(factory.flag.waiting)
        await client.connect(configuration: remote, token: "test-token")
        await first.value
        #expect(!watchdogFired.withLock { $0 })
        #expect(client.state == .connected)
        #expect(client.activeEndpoint == .remote)
        #expect(factory.metrics.maximumActiveCount == 1)
        await client.disconnect()
    }

    @Test func cancellingTheConnectTaskInterruptsItsOwnedReceive() async throws {
        let factory = DisconnectDrivenFactory()
        let client = HomeAssistantClientModel(transportFactory: { factory.make() }, pathMonitor: SilentNetworkMonitor(),
            connectionTimeout: .seconds(2), authenticationTimeout: .seconds(2))
        let local = try HAConnectionConfiguration(localAddress: "http://homeassistant.local:8123", remoteAddress: nil)
        let watchdogFired = DisconnectReceiveFlag()
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            watchdogFired.started()
            await factory.blocked.disconnect()
        }
        defer { watchdog.cancel() }
        let connection = Task { await client.connect(configuration: local, token: "test-token") }
        await waitUntil { factory.flag.waiting }
        connection.cancel()
        await connection.value
        #expect(!watchdogFired.waiting)
        #expect(client.state == .disconnected)
        #expect(client.activeSessionID == nil)
        #expect(factory.metrics.createdCount == 1)
        await client.disconnect()
    }

    @Test func cancellingAReplacementDuringShutdownLeavesNoConnectingStateOrExtraSocket() async throws {
        let factory = DeferredOpeningFactory()
        let client = HomeAssistantClientModel(transportFactory: { factory.make() }, pathMonitor: SilentNetworkMonitor(),
            connectionTimeout: .seconds(2), authenticationTimeout: .seconds(2))
        let local = try HAConnectionConfiguration(localAddress: "http://homeassistant.local:8123", remoteAddress: nil)
        let remote = try HAConnectionConfiguration(localAddress: nil, remoteAddress: "https://ha.example.com")
        let first = Task { await client.connect(configuration: local, token: "test-token") }
        defer { factory.gate.release() }
        await waitUntil { factory.gate.isWaiting }
        let replacement = Task { await client.connect(configuration: remote, token: "test-token") }
        for _ in 0..<50 { await Task.yield() }
        replacement.cancel()
        factory.gate.release()
        await first.value; await replacement.value
        #expect(client.state == .disconnected)
        #expect(client.activeSessionID == nil)
        #expect(factory.metrics.createdCount == 1)
        await client.disconnect()
    }

    @Test(arguments: 0..<16)
    func endpointReplacementKeepsOneSocketUnderConcurrentScheduling(_ iteration: Int) async throws {
        try await replacingEndpointCancelsPreviousAttempt()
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

private final class DeferredOpeningGate: Sendable {
    private struct State: Sendable {
        var waiting = false
        var released = false
        var continuation: CheckedContinuation<Void, Never>?
    }
    private let state = Mutex(State())
    var isWaiting: Bool { state.withLock { $0.waiting } }
    func wait() async {
        await withCheckedContinuation { continuation in
            let released = state.withLock {
                $0.waiting = true
                if $0.released { return true }
                $0.continuation = continuation
                return false
            }
            if released { continuation.resume() }
        }
    }
    func release() {
        let continuation = state.withLock {
            $0.released = true
            let result = $0.continuation; $0.continuation = nil; return result
        }
        continuation?.resume()
    }
}
private final class DeferredOpeningFactory: Sendable {
    let gate = DeferredOpeningGate()
    let metrics = TransportMetrics()
    private let index = Mutex(0)
    func make() -> any WebSocketTransport {
        let current = index.withLock { let result = $0; $0 += 1; return result }
        metrics.recordCreation()
        if current == 0 { return DeferredOpeningTransport(gate: gate, metrics: metrics) }
        return ScriptedTransport(behavior: .success, metrics: metrics)
    }
}
private actor DeferredOpeningTransport: WebSocketTransport {
    let gate: DeferredOpeningGate
    let metrics: TransportMetrics
    var received = 0
    var opened = false
    init(gate: DeferredOpeningGate, metrics: TransportMetrics) { self.gate = gate; self.metrics = metrics }
    func connect(to url: URL) async throws {
        // Deliberately non-cooperative: expose the old disconnect-before-connect race.
        await gate.wait()
        opened = true; metrics.opened()
    }
    func send(text: String) async throws {}
    func receive() async throws -> String {
        defer { received += 1 }
        if received == 0 { return #"{"type":"auth_required"}"# }
        if received == 1 { return #"{"type":"auth_ok"}"# }
        try await Task.sleep(for: .seconds(3600))
        throw CancellationError()
    }
    func disconnect() async { if opened { opened = false; metrics.closed() } }
}

private final class DisconnectReceiveFlag: Sendable {
    private let value = Mutex(false)
    var waiting: Bool { value.withLock { $0 } }
    func started() { value.withLock { $0 = true } }
}
private final class DisconnectDrivenFactory: Sendable {
    let metrics: TransportMetrics
    let flag: DisconnectReceiveFlag
    let blocked: DisconnectDrivenTransport
    private let index = Mutex(0)
    init() {
        let metrics = TransportMetrics(), flag = DisconnectReceiveFlag()
        self.metrics = metrics; self.flag = flag
        blocked = DisconnectDrivenTransport(metrics: metrics, flag: flag)
    }
    func make() -> any WebSocketTransport {
        let current = index.withLock { let result = $0; $0 += 1; return result }
        metrics.recordCreation()
        if current == 0 { return blocked }
        return ScriptedTransport(behavior: .success, metrics: metrics)
    }
}
private actor DisconnectDrivenTransport: WebSocketTransport {
    let metrics: TransportMetrics
    let flag: DisconnectReceiveFlag
    private var opened = false
    private var receiveWaiter: CheckedContinuation<String, Error>?
    init(metrics: TransportMetrics, flag: DisconnectReceiveFlag) { self.metrics = metrics; self.flag = flag }
    func connect(to url: URL) async throws { opened = true; metrics.opened() }
    func send(text: String) async throws {}
    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { receiveWaiter = $0; flag.started() }
    }
    func disconnect() async {
        if opened { opened = false; metrics.closed() }
        let waiter = receiveWaiter; receiveWaiter = nil
        waiter?.resume(throwing: URLError(.cancelled))
    }
}
