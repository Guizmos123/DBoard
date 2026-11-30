import Foundation
import Observation
import Synchronization
import Testing
@testable import Dboard

@MainActor
struct HAEntityPreparationTests {
    @Test func duplicateDeltasPublishNeitherGlobalNorMetadataChanges() {
        let store = HAEntityStore()
        let entity = HAEntity(entityID: "sensor.used", state: "1", attributes: ["friendly_name": .string("Used")])
        store.replace(with: [entity])
        let revision = store.revision
        let metadata = store.metadataRevision
        let date = store.lastSuccessfulSync
        let changes = P1Counter()
        withObservationTracking {
            _ = store.entitiesByID; _ = store.revision; _ = store.metadataRevision
            _ = store.lastSuccessfulSync; _ = store.entity(id: entity.entityID)
        } onChange: { changes.increment() }
        for _ in 0..<1000 {
            #expect(!store.apply(.init(added: [entity.entityID: entity])))
            #expect(!store.apply(.init(changed: [entity.entityID: .init(state: "1", attributes: ["friendly_name": .string("Used")])],
                                      removed: ["sensor.absent"])))
        }
        #expect(changes.value == 0)
        #expect(store.revision == revision)
        #expect(store.metadataRevision == metadata)
        #expect(store.lastSuccessfulSync == date)
    }

    @Test func fallbackReplacementOnlyInvalidatesMetadataWhenItActuallyChanges() throws {
        let store = HAEntityStore()
        let original = HAEntity(entityID: "sensor.used", state: "1", attributes: ["unit_of_measurement": .string("°C")])
        store.replace(with: [original])
        let metadata = store.metadataRevision
        var next = original; next.state = "2"
        let event = fullEvent(next)
        store.apply(try HAEntityDecoder.stateChangedDelta(from: event))
        #expect(store.metadataRevision == metadata)
        store.apply(.init(changed: [original.entityID: .init(attributes: ["unit_of_measurement": .string("°C")])]))
        #expect(store.metadataRevision == metadata)
        store.apply(.init(changed: [original.entityID: .init(attributes: ["unit_of_measurement": .string("°F")])]))
        #expect(store.metadataRevision == metadata + 1)
        store.apply(.init(changed: [original.entityID: .init(removedAttributes: ["unit_of_measurement"])]))
        #expect(store.metadataRevision == metadata + 2)
    }

    @Test func equalDomainSnapshotsDoNotRestartCalendarOrUpdateObservers() {
        let store = HAEntityStore()
        let entities = [HAEntity(entityID: "calendar.a", state: "off", attributes: [:]),
                        HAEntity(entityID: "update.a", state: "off", attributes: [:])]
        store.replace(with: entities)
        let calendar = store.calendarRevision, update = store.updateRevision, metadata = store.metadataRevision
        store.replace(with: entities)
        store.apply(.init(added: Dictionary(uniqueKeysWithValues: entities.map { ($0.entityID, $0) })))
        #expect(store.calendarRevision == calendar)
        #expect(store.updateRevision == update)
        #expect(store.metadataRevision == metadata)
        // A genuinely new synchronization still changes freshness, not entity revisions.
        store.markStale(); store.beginSynchronization(); store.replace(with: entities)
        #expect(store.syncState == .synchronized)
        #expect(store.calendarRevision == calendar)
    }

    @Test func timestampsContextsAndEveryWithinDeltaTransitionArePreserved() {
        let store = HAEntityStore()
        var seen: [String?] = []
        let observer = store.addDiagnosticObserver(entityID: "light.a") { seen.append($0?.state) }
        store.apply(.init(added: ["light.a": .init(entityID: "light.a", state: "off", attributes: [:])],
                          changed: ["light.a": .init(state: "on")], removed: ["light.a"]))
        #expect(seen == ["off", "on", nil])
        store.removeDiagnosticObserver(entityID: "light.a", token: observer)
        let initial = HAEntity(entityID: "light.a", state: "on", attributes: [:], lastUpdated: Date(timeIntervalSince1970: 1),
                               context: .init(id: "old", parentID: nil, userID: "user"))
        store.replace(with: [initial])
        let revision = store.revision, metadata = store.metadataRevision
        #expect(store.apply(.init(changed: ["light.a": .init(lastUpdated: Date(timeIntervalSince1970: 2),
            context: .init(id: "new", parentID: nil, userID: nil), contextFields: ["id"])])))
        #expect(store.revision == revision + 1)
        #expect(store.metadataRevision == metadata)
        #expect(store.entity(id: "light.a")?.context?.userID == "user")
        #expect(store.entity(id: "light.a")?.lastUpdated == Date(timeIntervalSince1970: 2))
    }

    @Test func identicalCatalogueChangesDoNotPublishInventoryRevisions() throws {
        let catalog = EntityCatalog()
        let store = HAEntityStore()
        let entity = HAEntity(entityID: "sensor.used", state: "1", attributes: [:])
        store.replace(with: [entity])
        let entries = try EntityCatalog.prepareEntries(registryEntries: [], entities: [entity.entityID: entity])
        catalog.replace(prepared: entries)
        let revision = catalog.revision
        let changes = P1Counter()
        withObservationTracking { _ = catalog.revision; _ = catalog.entriesByID } onChange: { changes.increment() }
        catalog.replace(prepared: entries)
        for _ in 0..<100 {
            catalog.applyStateDelta(.init(added: [entity.entityID: entity], removed: ["sensor.absent"]), currentEntities: store.entitiesByID)
        }
        #expect(catalog.revision == revision)
        #expect(changes.value == 0)
        catalog.applyStateDelta(.init(added: ["sensor.new": .init(entityID: "sensor.new", state: "1", attributes: [:])]), currentEntities: [:])
        #expect(catalog.revision == revision + 1)
    }

    @Test func routerPreparesOffMainActorAndPreserves1000OrderedTransitions() async throws {
        let router = WebSocketMessageRouter()
        let transport = P1WireTransport()
        let session = UUID()
        await router.beginSession(session)
        let store = HAEntityStore()
        let onMain = P1Counter()
        let preparations = P1Counter()
        var seen: [String] = []
        let observer = store.addDiagnosticObserver(entityID: "binary_sensor.motion") { if let value = $0 { seen.append(value.state) } }
        let request = Task { try await router.requestEntityEvents(type: "subscribe_entities", payload: [:], transport: transport,
            session: session, timeout: .seconds(5), filter: { $0 }, preparation: { value, initial in
                if Thread.isMainThread { onMain.increment() }
                preparations.increment()
                return HAEntityPreparation.event(value, compact: true, initial: initial, registry: nil)
            }, eventHandler: { event in if let delta = event.delta { store.apply(delta) } }) }
        try await until { transport.id("subscribe_entities") != nil }
        let id = try #require(transport.id("subscribe_entities"))
        await router.route(text: p1Result(id), session: session)
        _ = try await request.value
        for index in 0..<1000 {
            let state = index.isMultiple(of: 2) ? "on" : "off"
            await router.route(text: p1Event(id, .object(["a": .object(["binary_sensor.motion": .object(["s": .string(state)])])])), session: session)
        }
        #expect(onMain.value == 0)
        #expect(preparations.value == 1000)
        #expect(seen == (0..<1000).map { $0.isMultiple(of: 2) ? "on" : "off" })
        store.removeDiagnosticObserver(entityID: "binary_sensor.motion", token: observer)
        let before = preparations.value
        await router.beginSession(UUID())
        await router.route(text: p1Event(id, .object(["a": .object([:])])), session: session)
        #expect(preparations.value == before)
    }

    @Test func preparedSnapshotIsAWireOrderBarrierWithoutRollingBackLiveTransitions() async throws {
        let router = WebSocketMessageRouter()
        let transport = P1WireTransport()
        let session = UUID()
        await router.beginSession(session)
        let store = HAEntityStore()
        store.replace(with: [.init(entityID: "binary_sensor.motion", state: "off", attributes: [:])])
        var trace: [String] = []
        let observer = store.addDiagnosticObserver(entityID: "binary_sensor.motion") { if let value = $0 { trace.append(value.state) } }
        let subscription = Task { try await router.requestEntityEvents(type: "subscribe_events", payload: [:], transport: transport,
            session: session, timeout: .seconds(5), filter: { $0 },
            preparation: { HAEntityPreparation.event($0, compact: false, initial: $1, registry: nil) },
            eventHandler: { if let delta = $0.delta { store.apply(delta) } }) }
        try await until { transport.id("subscribe_events") != nil }
        let eventID = try #require(transport.id("subscribe_events"))
        await router.route(text: p1Result(eventID), session: session)
        _ = try await subscription.value
        for state in ["on", "off"] {
            await router.route(text: p1Event(eventID, fullEvent(.init(entityID: "binary_sensor.motion", state: state, attributes: [:]))), session: session)
        }
        let filter = HAOperationalEntityFilter(scope: .init(roots: ["binary_sensor.motion"], domains: []))
        let onMain = P1Counter()
        let snapshot = Task { try await router.requestEntitySnapshot(payload: [:], transport: transport, session: session,
            timeout: .seconds(5), filter: { filter.snapshot($0) }, preparation: { value in
                if Thread.isMainThread { onMain.increment() }
                return try HAEntityPreparation.snapshot(value, registry: nil)
            }, onSnapshot: { value in store.replace(prepared: value.entities); trace.append("snapshot") }) }
        try await until { transport.id("get_states") != nil }
        let snapshotID = try #require(transport.id("get_states"))
        let raw = JSONValue.array([fullValue(.init(entityID: "binary_sensor.motion", state: "off", attributes: [:])),
                                   .object(["entity_id": .string("sensor.unused"), "state": .number(123)])])
        await router.route(text: p1Result(snapshotID, raw), session: session)
        _ = try await snapshot.value
        for state in ["on", "off"] {
            await router.route(text: p1Event(eventID, fullEvent(.init(entityID: "binary_sensor.motion", state: state, attributes: [:]))), session: session)
        }
        #expect(trace == ["on", "off", "snapshot", "on", "off"])
        #expect(onMain.value == 0)
        #expect(store.entity(id: "sensor.unused") == nil)
        store.removeDiagnosticObserver(entityID: "binary_sensor.motion", token: observer)
    }

    @Test func largeSnapshotIsPreparedWithDatesAndCatalogueOffMainActor() async throws {
        let raw = JSONValue.object(["states": .array((0..<5000).map { index in
            .object(["entity_id": .string("sensor.item_\(index)"), "state": .string(String(index)),
                     "attributes": .object(["friendly_name": .string("Item \(index)")]),
                     "last_changed": .string("2026-11-28T12:00:00.123Z"),
                     "last_updated": .string("2026-11-28T12:00:01Z")])
        }), "fence": .number(42)])
        let prepared = try await Task.detached {
            try HAEntityPreparation.snapshot(raw, registry: [])
        }.value
        #expect(prepared.entities.count == 5000)
        #expect(prepared.catalogEntries?.count == 5000)
        #expect(prepared.fence == 42)
        #expect(prepared.entities["sensor.item_0"]?.lastChanged == HAISO8601.date(.string("2026-11-28T12:00:00.123Z")))
        #expect(prepared.entities["sensor.item_4999"]?.lastUpdated == HAISO8601.date(.string("2026-11-28T12:00:01Z")))
    }

    @Test func ordinaryStateTicksKeepTheResolvedScopeAndSubscriptionPayloadStable() {
        var roots = Set((0..<1000).map { "sensor.used_\($0)" })
        roots.insert("group.used")
        let scope = HAOperationalEntityScope(roots: roots, domains: [])
        let filter = HAOperationalEntityFilter(scope: scope)
        _ = filter.compact(.object(["a": .object(["group.used": .object(["s": .string("on"),
            "a": .object(["entity_id": .array([.string("light.a")])])])])]), initial: true)
        let revision = filter.selectionRevision
        let payload = filter.serverPayload
        for index in 0..<1000 {
            _ = filter.compact(.object(["c": .object(["sensor.used_\(index)": .object(["+": .object(["s": .string("2")])])])]), initial: false)
        }
        #expect(filter.selectionRevision == revision)
        #expect(filter.serverPayload == payload)
        filter.configure(scope)
        #expect(filter.selectionRevision == revision)
        _ = filter.compact(.object(["c": .object(["group.used": .object(["+": .object([
            "a": .object(["entity_id": .array([.string("light.b")])])
        ])])])]), initial: false)
        #expect(filter.selectionRevision == revision + 1)
        #expect(filter.requiredIDs.contains("light.b"))
        #expect(!filter.requiredIDs.contains("light.a"))
    }

    @Test func identicalReconnectRestoresUpdateActivityFreshnessWithoutFakeDomainRevisions() async throws {
        let entities = HAEntityStore()
        let update = HAEntity(entityID: "update.a", state: "on", attributes: [:])
        entities.replace(with: [update])
        let activities = ActivityCenterStore()
        let coordinator = HomeAssistantActivityCoordinator(client: P1IdleCommandClient(), entityStore: entities, activityStore: activities)
        coordinator.start()
        #expect(activities.sourceStates[.updates] == .available)
        let revision = entities.updateRevision
        entities.markStale()
        try await until { activities.sourceStates[.updates] == .stale }
        entities.beginSynchronization()
        entities.replace(with: [update])
        try await until { activities.sourceStates[.updates] == .available }
        #expect(entities.updateRevision == revision)
        #expect(activities.items.contains { $0.id.rawValue == "ha:update:update.a" })
    }

    @Test func cancelledSnapshotPreparationCannotReturnAPartialSnapshot() async {
        let gate = P1DecodeGate()
        let raw = JSONValue.object(["states": .array([.object(["entity_id": .string("sensor.a"), "state": .string("1")])]), "fence": .number(1)])
        let operation = Task.detached {
            await gate.wait()
            return try HAEntityPreparation.snapshot(raw, registry: nil)
        }
        while !(await gate.started) { await Task.yield() }
        operation.cancel()
        await gate.open()
        do { _ = try await operation.value; Issue.record("A cancelled preparation returned a snapshot") }
        catch is CancellationError { }
        catch { Issue.record("Unexpected error: \(error)") }
    }

    private func fullValue(_ entity: HAEntity) -> JSONValue {
        .object(["entity_id": .string(entity.entityID), "state": .string(entity.state), "attributes": .object(entity.attributes)])
    }
    private func fullEvent(_ entity: HAEntity) -> JSONValue {
        .object(["data": .object(["entity_id": .string(entity.entityID), "new_state": fullValue(entity)])])
    }
    private func until(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<1000 { if condition() { return }; try await Task.sleep(for: .milliseconds(2)) }
        throw P1TestError.timeout
    }
}

private enum P1TestError: Error { case timeout }
private final class P1Counter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}
private final class P1WireTransport: WebSocketTransport, Sendable {
    private let commands = Mutex<[String: Int]>([:])
    func id(_ type: String) -> Int? { commands.withLock { $0[type] } }
    func connect(to url: URL) async throws {}
    func send(text: String) async throws {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        if let object = value.objectValue, let type = object["type"]?.stringValue, let id = object["id"]?.intValue {
            commands.withLock { $0[type] = id }
        }
    }
    func receive() async throws -> String { throw CancellationError() }
    func disconnect() async {}
}
private func p1Text(_ value: JSONValue) -> String { String(decoding: try! JSONEncoder().encode(value), as: UTF8.self) }
private func p1Result(_ id: Int, _ value: JSONValue = .null) -> String {
    p1Text(.object(["id": .number(Double(id)), "type": .string("result"), "success": .bool(true), "result": value]))
}
private func p1Event(_ id: Int, _ value: JSONValue) -> String {
    p1Text(.object(["id": .number(Double(id)), "type": .string("event"), "event": value]))
}

private actor P1DecodeGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var started = false
    func wait() async {
        started = true
        await withCheckedContinuation { continuation = $0 }
    }
    func open() { continuation?.resume(); continuation = nil }
}

@MainActor
private final class P1IdleCommandClient: HAEntityCommanding {
    var activeSessionID: UUID? { nil }
    func sessionEvents() -> AsyncStream<HAWebSocketSessionEvent> { AsyncStream { $0.finish() } }
    func sendCommand(type: String, payload: [String: JSONValue], timeout: Duration) async throws -> HACommandResponse { throw HARouterError.noSession }
    func subscribe(type: String, payload: [String: JSONValue], timeout: Duration,
        eventHandler: @escaping WebSocketMessageRouter.EventHandler) async throws -> HACommandResponse { throw HARouterError.noSession }
}
