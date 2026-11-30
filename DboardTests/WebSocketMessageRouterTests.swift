import Foundation
import Synchronization
import Testing
@testable import Dboard

struct WebSocketMessageRouterTests {
    @Test func correlatesOutOfOrderResponsesAndEvents() async throws {
        let router = WebSocketMessageRouter()
        let transport = CapturingTransport()
        let session = UUID()
        await router.beginSession(session)
        let first = Task { try await router.request(type: "one", transport: transport, session: session, timeout: .seconds(1)) }
        let second = Task { try await router.request(type: "two", transport: transport, session: session, timeout: .seconds(1)) }
        try await waitForMessages(2, transport: transport)
        let commands = transport.commands
        let firstID = try #require(commands["one"])
        let secondID = try #require(commands["two"])
        await router.route(text: result(id: secondID), session: session)
        await router.route(text: result(id: firstID), session: session)
        #expect(try await first.value.id == firstID)
        #expect(try await second.value.id == secondID)
    }

    @Test func timesOutAndRejectsMessagesFromAnOldSession() async throws {
        let router = WebSocketMessageRouter()
        let transport = CapturingTransport()
        let old = UUID()
        await router.beginSession(old)
        let request = Task { try await router.request(type: "slow", transport: transport, session: old, timeout: .milliseconds(20)) }
        try await waitForMessages(1, transport: transport)
        await router.beginSession(UUID())
        await router.route(text: result(id: transport.ids[0]), session: old)
        do {
            _ = try await request.value
            Issue.record("La requête de l’ancienne session aurait dû échouer")
        } catch {
            #expect(error as? HARouterError == .disconnected)
        }
    }

    @Test @MainActor func removedSubscriptionIgnoresLaterEvents() async throws {
        let router = WebSocketMessageRouter()
        let transport = CapturingTransport()
        let session = UUID()
        await router.beginSession(session)
        var received = 0
        let request = Task { try await router.request(
            type: "calendar/event/subscribe", transport: transport,
            session: session, timeout: .seconds(1)
        ) { _ in received += 1 } }
        try await waitForMessages(1, transport: transport)
        let id = try #require(transport.commands["calendar/event/subscribe"])
        await router.route(text: result(id: id), session: session)
        _ = try await request.value
        await router.removeSubscription(id: id, session: session)
        await router.route(
            text: #"{"id":#(id),"type":"event","event":{"events":[]}}"#,
            session: session
        )
        #expect(received == 0)
    }

    @Test @MainActor func preparedDeliveryRunsCPUOffMainAndDeliversFramesInOrder() async throws {
        let router = WebSocketMessageRouter(), transport = CapturingTransport(), session = UUID()
        await router.beginSession(session)
        let offMain = Mutex(true), delivered = Mutex<[Int]>([])
        let opening = Task {
            try await router.requestPrepared(type: "calendar/event/subscribe", payload: [:], transport: transport,
                session: session, timeout: .seconds(2), subscription: true) { value in
                offMain.withLock { $0 = $0 && !Thread.isMainThread }
                let sequence = value.objectValue?["sequence"]?.intValue ?? -1
                return {
                    MainActor.assertIsolated()
                    delivered.withLock { $0.append(sequence) }
                }
            }
        }
        try await waitForMessages(1, transport: transport)
        let id = try #require(transport.commands["calendar/event/subscribe"])
        for sequence in 0..<100 {
            await router.route(text: "{\"id\":\(id),\"type\":\"event\",\"event\":{\"sequence\":\(sequence)}}", session: session)
        }
        await router.route(text: result(id: id), session: session)
        _ = try await opening.value
        #expect(offMain.withLock { $0 })
        #expect(delivered.withLock { $0 } == Array(0..<100))
        await router.beginSession(UUID())
        await router.route(text: "{\"id\":\(id),\"type\":\"event\",\"event\":{\"sequence\":101}}", session: session)
        #expect(delivered.withLock { $0.count } == 100)
    }

    private func result(id: Int) -> String { #"{"id":\#(id),"type":"result","success":true,"result":{}}"# }

    private func waitForMessages(_ count: Int, transport: CapturingTransport) async throws {
        for _ in 0..<100 {
            if transport.ids.count >= count { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("Commandes non envoyées")
    }
}

private final class CapturingTransport: WebSocketTransport, Sendable {
    private let sent = Mutex<[String: Int]>([:])
    var commands: [String: Int] { sent.withLock { $0 } }
    var ids: [Int] { Array(commands.values) }
    func connect(to url: URL) async throws {}
    func send(text: String) async throws {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        if let object = value.objectValue, let id = object["id"]?.intValue,
           let type = object["type"]?.stringValue { sent.withLock { $0[type] = id } }
    }
    func receive() async throws -> String { throw CancellationError() }
    func disconnect() async {}
}
