import AVFoundation
import Foundation
import Testing
@testable import Dboard

@Suite(.serialized)
@MainActor
struct HLSPlaybackCoordinatorTests {
    private func fixture(verifiedDelivery: Bool = true, policy: ContractOnlyDeliveryPolicy? = nil) throws -> (HLSPlaybackCoordinator, PlaybackConnectionFixture, PlaybackBackendFixture) {
        let connection = PlaybackConnectionFixture()
        let entities = HAEntityStore()
        entities.replace(with: [HAEntity(entityID: "camera.fixture", state: "idle", attributes: [:])])
        let configuration = try HAConnectionConfiguration(localAddress: nil, remoteAddress: "https://ha.example.test")
        let client = HACameraVideoClient(connection: connection, entities: entities,
            configuration: { configuration }, activeEndpoint: { .remote })
        let backend = PlaybackBackendFixture()
        let delivery: any HLSPlaybackDeliveryPolicy = verifiedDelivery ? (policy ?? ContractOnlyDeliveryPolicy()) : UnverifiedHLSDeliveryPolicy()
        return (HLSPlaybackCoordinator(client: client, connection: connection, delivery: delivery, backend: backend), connection, backend)
    }
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 { if condition() { return }; await Task.yield() }
        #expect(condition())
    }

    @Test func explicitStartNegotiatesAndWaitsForFirstFrame() async throws {
        let (coordinator, connection, backend) = try fixture()
        #expect(connection.types.isEmpty && coordinator.state == .stopped)
        coordinator.start(cameraID: "camera.fixture")
        defer { coordinator.stop() }
        await waitUntil { backend.playCount == 1 }
        #expect(connection.types == ["camera/capabilities", "camera/stream"])
        #expect(coordinator.state == .loading && !coordinator.soundEnabled)
        #expect(backend.preparedURL?.host == "127.0.0.1")
        backend.signal?(.playing)
        #expect(coordinator.state == .loading)
        coordinator.firstFrameDisplayed(renderID: coordinator.renderID)
        #expect(coordinator.state == .loading)
        backend.signal?(.progress(0))
        backend.signal?(.progress(1))
        #expect(coordinator.state == .playing)
    }

    @Test func stopCancelsPendingStartAndRejectsLateResponse() async throws {
        let (coordinator, connection, backend) = try fixture()
        connection.holdNext = true
        coordinator.start(cameraID: "camera.fixture")
        await waitUntil { connection.pending != nil }
        let renderID = coordinator.renderID
        coordinator.stop()
        connection.resume()
        for _ in 0..<50 { await Task.yield() }
        coordinator.firstFrameDisplayed(renderID: renderID)
        #expect(coordinator.state == .stopped && coordinator.cameraID == nil)
        #expect(backend.prepareCount == 0 && backend.playCount == 0)
        #expect(!connection.types.contains("camera/stream"))
    }

    @Test func stopReleasesBackendAndIgnoresStaleCallbacks() async throws {
        let (coordinator, _, backend) = try fixture()
        coordinator.start(cameraID: "camera.fixture")
        await waitUntil { backend.playCount == 1 }
        let oldSignal = backend.signal
        coordinator.stop()
        oldSignal?(.failed)
        oldSignal?(.firstFrame)
        #expect(coordinator.state == .stopped && backend.signal == nil)
        #expect(backend.stopCount >= 2)
    }

    @Test func disconnectAndNewSessionStopPlaybackWithoutAutomaticRestart() async throws {
        let (coordinator, connection, backend) = try fixture()
        coordinator.start(cameraID: "camera.fixture")
        await waitUntil { backend.playCount == 1 }
        connection.disconnect()
        await waitUntil { coordinator.state == .failed(.disconnected) }
        connection.authenticate()
        for _ in 0..<50 { await Task.yield() }
        #expect(backend.playCount == 1)
        coordinator.start(cameraID: "camera.fixture")
        await waitUntil { backend.playCount == 2 }
        connection.authenticate()
        await waitUntil { coordinator.state == .failed(.sessionChanged) }
    }

    @Test func negotiationFailureIsSanitized() async throws {
        let (coordinator, connection, backend) = try fixture()
        connection.reject = true
        coordinator.start(cameraID: "camera.fixture")
        await waitUntil { coordinator.state == .failed(.negotiation(.rejected)) }
        #expect(backend.prepareCount == 0)
    }

    @Test func externalSensitiveURLNeverReachesBackend() async throws {
        let (coordinator, connection, backend) = try fixture()
        connection.url = "https://external.example.test/private.m3u8?secret=fixture"
        coordinator.start(cameraID: "camera.fixture")
        await waitUntil { coordinator.state == .failed(.negotiation(.unsafeURL)) }
        #expect(backend.prepareCount == 0)
    }

    @Test func unverifiedDeliveryFailsClosedBeforeAVPlayerCreation() async throws {
        let (coordinator, _, backend) = try fixture(verifiedDelivery: false)
        coordinator.start(cameraID: "camera.fixture")
        await waitUntil { coordinator.state == .failed(.networkProtectionRequired) }
        #expect(backend.prepareCount == 0 && backend.playCount == 0)
    }

    @Test func stopClosesDeliverySession() async throws {
        let policy = ContractOnlyDeliveryPolicy()
        let (coordinator, _, backend) = try fixture(policy: policy)
        coordinator.start(cameraID: "camera.fixture")
        await waitUntil { backend.playCount == 1 }
        let session = try #require(policy.lastSession)
        coordinator.stop()
        #expect(session.playbackURL == nil)
        #expect(backend.preparedURL == nil)
    }

    @Test func cancelledLateDeliverySessionIsClosedBeforeItCanPlay() async throws {
        let policy = ContractOnlyDeliveryPolicy()
        policy.holdNext = true
        let (coordinator, _, backend) = try fixture(policy: policy)
        coordinator.start(cameraID: "camera.fixture")
        await waitUntil { policy.pending != nil }
        let session = try #require(policy.lastSession)
        coordinator.stop()
        policy.resume()
        await waitUntil { session.playbackURL == nil }
        #expect(backend.prepareCount == 0 && coordinator.state == .stopped)
    }

    @Test func startingSecondCoordinatorStopsFirst() async throws {
        let (first, _, firstBackend) = try fixture()
        let (second, _, secondBackend) = try fixture()
        first.start(cameraID: "camera.fixture")
        await waitUntil { firstBackend.playCount == 1 }
        second.start(cameraID: "camera.fixture")
        defer { second.stop() }
        await waitUntil { secondBackend.playCount == 1 }
        #expect(first.state == .stopped && firstBackend.signal == nil)
    }
}

/// Test double only: no production implementation claims AVPlayer media-origin enforcement.
@MainActor private final class ContractOnlyDeliveryPolicy: HLSPlaybackDeliveryPolicy {
    var lastSession: PlaybackDeliveryFixture?
    var holdNext = false
    var pending: CheckedContinuation<Void, Never>?
    func open(_ stream: HACameraHLSStream) async throws -> any HLSPlaybackDeliverySession {
        let session = PlaybackDeliveryFixture()
        lastSession = session
        if holdNext { holdNext = false; await withCheckedContinuation { pending = $0 } }
        return session
    }
    func resume() { let value = pending; pending = nil; value?.resume() }
}

@MainActor private final class PlaybackDeliveryFixture: HLSPlaybackDeliverySession {
    var playbackURL: URL? = URL(string: "http://127.0.0.1:12345/local-fixture/playlist")
    func close() { playbackURL = nil }
    func closeAndWait() async { close() }
}

@MainActor private final class PlaybackBackendFixture: HLSPlaybackBackend {
    var player: AVPlayer? { nil }
    var signal: (@MainActor @Sendable (HLSPlaybackSignal) -> Void)?
    var preparedURL: URL?
    var prepareCount = 0
    var playCount = 0
    var stopCount = 0
    func prepare(url: URL, signal: @escaping @MainActor @Sendable (HLSPlaybackSignal) -> Void) throws {
        prepareCount += 1; self.signal = signal; preparedURL = url
    }
    func play() { playCount += 1 }
    func stop() { stopCount += 1; signal = nil; preparedURL = nil }
    func setSoundEnabled(_ enabled: Bool) throws { }
}

@MainActor private final class PlaybackConnectionFixture: HAEntityCommanding {
    var activeSessionID: UUID? = UUID()
    var types: [String] = []
    var reject = false
    var url = "/api/hls/fixture/master_playlist.m3u8"
    var holdNext = false
    var pending: CheckedContinuation<Void, Never>?
    private var sessions: AsyncStream<HAWebSocketSessionEvent>.Continuation?
    func sessionEvents() -> AsyncStream<HAWebSocketSessionEvent> {
        let (stream, continuation) = AsyncStream<HAWebSocketSessionEvent>.makeStream()
        sessions = continuation
        if let activeSessionID { continuation.yield(.authenticated(activeSessionID)) }
        return stream
    }
    func sendCommand(type: String, payload: [String: JSONValue], timeout: Duration) async throws -> HACommandResponse {
        types.append(type)
        if holdNext { holdNext = false; await withCheckedContinuation { pending = $0 } }
        if reject { throw HARouterError.rejected("Refused https://ha.example.test/private-secret") }
        let result: JSONValue = type == "camera/capabilities"
            ? .object(["frontend_stream_types": .array([.string("hls")])]) : .object(["url": .string(url)])
        return HACommandResponse(id: types.count, success: true, result: result, errorCode: nil, errorMessage: nil)
    }
    func subscribe(type: String, payload: [String: JSONValue], timeout: Duration,
                   eventHandler: @escaping WebSocketMessageRouter.EventHandler) async throws -> HACommandResponse {
        throw HARouterError.rejected("Unexpected subscription")
    }
    func resume() { let value = pending; pending = nil; value?.resume() }
    func disconnect() {
        if let id = activeSessionID { activeSessionID = nil; sessions?.yield(.disconnected(id)) }
    }
    func authenticate() {
        let id = UUID(); activeSessionID = id; sessions?.yield(.authenticated(id))
    }
}
