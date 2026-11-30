import Foundation
import Testing
@testable import Dboard

@MainActor
struct HACameraVideoClientTests {
    private let camera = "camera.video_fixture"
    private func fixture(formats: [String] = ["hls", "web_rtc"]) throws -> (HACameraVideoClient, VideoConnectionFixture, HAEntityStore) {
        let connection = VideoConnectionFixture()
        connection.formats = formats
        let entities = HAEntityStore()
        entities.replace(with: [HAEntity(entityID: camera, state: "idle", attributes: [:])])
        let configuration = try HAConnectionConfiguration(localAddress: nil, remoteAddress: "https://ha.example.test")
        let client = HACameraVideoClient(connection: connection, entities: entities,
            configuration: { configuration }, activeEndpoint: { .remote })
        return (client, connection, entities)
    }

    @Test func discoversKnownFutureAndEmptyFormatsWithoutStartingStreams() async throws {
        let (client, connection, _) = try fixture(formats: ["hls", "web_rtc", "future"])
        let capabilities = try await client.capabilities(entityID: camera)
        #expect(capabilities.supportsHLS && capabilities.supportsWebRTC)
        #expect(capabilities.otherFormats == ["future"])
        #expect(connection.types == ["camera/capabilities"])
        connection.formats = []
        #expect(try await client.capabilities(entityID: camera).hasVideo == false)
    }

    @Test func onlyExplicitHLSNegotiationStartsStreamAndRedactsURL() async throws {
        let (client, connection, _) = try fixture()
        connection.streamURL = "/api/hls/fixture-secret/master_playlist.m3u8?signature=private"
        let stream = try await client.hlsStream(entityID: camera)
        #expect(connection.types == ["camera/capabilities", "camera/stream"])
        #expect(connection.lastPayload?["format"] == .string("hls"))
        #expect(stream.playbackURL.host == "ha.example.test")
        #expect(stream.playbackURL.path == "/api/hls/fixture-secret/master_playlist.m3u8")
        #expect(!String(describing: stream).contains("fixture-secret"))
        #expect(!String(reflecting: stream).contains("private"))
        #expect(Mirror(reflecting: stream).children.count == 1)
        #expect(client.isCurrent(stream))
        connection.activeSessionID = UUID()
        #expect(!client.isCurrent(stream))
    }

    @Test func webRTCOnlyCameraDoesNotNegotiateHLS() async throws {
        let (client, connection, _) = try fixture(formats: ["web_rtc"])
        await #expect(throws: HACameraVideoError.hlsUnsupported) { try await client.hlsStream(entityID: camera) }
        #expect(connection.types == ["camera/capabilities"])
    }

    @Test func unavailableSourcesAreReportedAndConfiguredIDsDeduplicated() async throws {
        let (client, connection, entities) = try fixture()
        entities.replace(with: [HAEntity(entityID: camera, state: "unavailable", attributes: [:])])
        let association = HomeCameraAssociation(name: "Fixture", motionEntityID: "binary_sensor.fixture", cameraEntityID: camera, priority: 0)
        let results = try await client.capabilities(for: [association, association])
        #expect(results.count == 1)
        if let result = results.first?.result, case .failure(.unavailable) = result { }
        else { Issue.record("Expected unavailable camera") }
        #expect(connection.types.isEmpty)
    }

    @Test func returnedURLMustUseActiveHAOrigin() throws {
        let endpoint = URL(string: "https://ha.example.test/prefix")!
        for raw in ["https://external.example.test/live.m3u8", "http://ha.example.test/live.m3u8",
                    "https://ha.example.test:444/live.m3u8", "//external.example.test/live",
                    "https://user:password@ha.example.test/live", "/live#secret", "file:///live", " /live", ""] {
            #expect(throws: HACameraVideoError.unsafeURL) {
                try HACameraVideoClient.validatedStreamURL(raw, endpoint: endpoint)
            }
        }
        let root = try HACameraVideoClient.validatedStreamURL("/actual/playlist.m3u8?key=fixture", endpoint: endpoint)
        #expect(root.path == "/actual/playlist.m3u8")
        let relative = try HACameraVideoClient.validatedStreamURL("actual/playlist.m3u8", endpoint: endpoint)
        #expect(relative.path == "/prefix/actual/playlist.m3u8")
        #expect(try HACameraVideoClient.validatedStreamURL("https://ha.example.test:443/actual", endpoint: endpoint).host == endpoint.host)
    }

    @Test func localHTTPIsAllowedOnlyForConfiguredLocalOrigin() throws {
        let endpoint = URL(string: "http://192.168.1.50:8123")!
        #expect(try HACameraVideoClient.validatedStreamURL("/returned/path", endpoint: endpoint).scheme == "http")
        #expect(throws: HACameraVideoError.unsafeURL) {
            try HACameraVideoClient.validatedStreamURL("/returned/path", endpoint: URL(string: "http://public.example.test")!)
        }
    }

    @Test func timeoutAndRejectionAreSanitized() async throws {
        let (client, connection, _) = try fixture()
        connection.error = .rejected("https://ha.example.test/sensitive-url")
        await #expect(throws: HACameraVideoError.rejected) { try await client.capabilities(entityID: camera) }
        connection.error = .timeout
        await #expect(throws: HACameraVideoError.timeout) { try await client.capabilities(entityID: camera) }
        connection.error = .disconnected
        await #expect(throws: HACameraVideoError.disconnected) { try await client.capabilities(entityID: camera) }
    }

    @Test func negotiationRejectsExternalURLAndMalformedCapabilityResponse() async throws {
        let (client, connection, _) = try fixture()
        connection.streamURL = "https://external.example.test/live.m3u8"
        await #expect(throws: HACameraVideoError.unsafeURL) { try await client.hlsStream(entityID: camera) }
        connection.malformedResponse = true
        await #expect(throws: HACameraVideoError.invalidResponse) { try await client.capabilities(entityID: camera) }
    }

    @Test func rejectsOldSessionAndSupersededRequest() async throws {
        let (client, connection, _) = try fixture()
        connection.holdNext = true
        let first = Task { try await client.capabilities(entityID: camera) }
        await waitUntil { connection.pending != nil }
        _ = try await client.capabilities(entityID: camera)
        connection.resume()
        await #expect(throws: HACameraVideoError.obsoleteResponse) { try await first.value }
        connection.holdNext = true
        let second = Task { try await client.hlsStream(entityID: camera) }
        await waitUntil { connection.pending != nil }
        connection.activeSessionID = UUID()
        connection.resume()
        await #expect(throws: HACameraVideoError.obsoleteResponse) { try await second.value }
        #expect(!connection.types.contains("camera/stream"))
        // The same client works after reconnection, with a new explicit request.
        _ = try await client.capabilities(entityID: camera)
    }

    @Test func cancellationNeverProceedsToStreamNegotiation() async throws {
        let (client, connection, _) = try fixture()
        connection.holdNext = true
        let task = Task { try await client.hlsStream(entityID: camera) }
        await waitUntil { connection.pending != nil }
        task.cancel()
        connection.resume()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!connection.types.contains("camera/stream"))
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 {
            if condition() { return }
            await Task.yield()
        }
        #expect(condition())
    }
}

@MainActor
private final class VideoConnectionFixture: HAEntityCommanding {
    var activeSessionID: UUID? = UUID()
    var formats = ["hls"]
    var streamURL = "/api/hls/fixture/master_playlist.m3u8"
    var types: [String] = []
    var lastPayload: [String: JSONValue]?
    var malformedResponse = false
    var error: HARouterError?
    var holdNext = false
    var pending: CheckedContinuation<Void, Never>?

    func sessionEvents() -> AsyncStream<HAWebSocketSessionEvent> { AsyncStream { $0.finish() } }
    func subscribe(type: String, payload: [String: JSONValue], timeout: Duration,
                   eventHandler: @escaping WebSocketMessageRouter.EventHandler) async throws -> HACommandResponse {
        throw HARouterError.rejected("Unexpected subscription")
    }
    func sendCommand(type: String, payload: [String: JSONValue], timeout: Duration) async throws -> HACommandResponse {
        types.append(type); lastPayload = payload
        if holdNext {
            holdNext = false
            await withCheckedContinuation { pending = $0 }
        }
        if let error { throw error }
        if malformedResponse {
            return HACommandResponse(id: types.count, success: true, result: .object([:]), errorCode: nil, errorMessage: nil)
        }
        let result: JSONValue = type == "camera/capabilities"
            ? .object(["frontend_stream_types": .array(formats.map { .string($0) })])
            : .object(["url": .string(streamURL)])
        return HACommandResponse(id: types.count, success: true, result: result, errorCode: nil, errorMessage: nil)
    }
    func resume() { let continuation = pending; pending = nil; continuation?.resume() }
}
