import Foundation
import Testing
@testable import Dboard

@MainActor
struct HAEntitySynchronizationTests {
    @Test func compactSnapshotAndPartialChangesPreserveAttributes() throws {
        let initial: JSONValue = .object(["a": .object([
            "sensor.office": .object([
                "s": .string("21.5"),
                "a": .object(["friendly_name": .string("Bureau"), "unit_of_measurement": .string("°C"), "nested": .object(["ok": .bool(true)])]),
                "lc": .string("2026-10-23T18:00:00.123Z"),
                "lu": .string("2026-10-23T18:00:01Z")
            ]),
            "sensor.offline": .object(["s": .string("unavailable")])
        ])])
        let store = HAEntityStore()
        let snapshot = try HAEntityDecoder.compactDelta(from: initial)
        store.apply(snapshot)
        #expect(store.count == 2)
        #expect(store.entity(id: "sensor.offline")?.availability == .unavailable)
        #expect(store.entity(id: "sensor.office")?.lastChanged != nil)

        let change: JSONValue = .object(["c": .object([
            "sensor.office": .object(["+": .object([
                "s": .string("unknown"),
                "a": .object(["battery": .number(85)])
            ]), "-": .object(["a": .array([.string("unit_of_measurement")])])])
        ])])
        store.apply(try HAEntityDecoder.compactDelta(from: change))
        let updated = try #require(store.entity(id: "sensor.office"))
        #expect(updated.friendlyName == "Bureau")
        #expect(updated.attributes["battery"] == .number(85))
        #expect(updated.attributes["unit_of_measurement"] == nil)
        #expect(updated.availability == .unknown)
        #expect(updated.attributes["nested"] == .object(["ok": .bool(true)]))
    }

    @Test func successiveCompactAttributeChangesDistinguishNullAndDeletion() throws {
        let id = "alarm_control_panel.alarmo"
        let store = HAEntityStore()
        store.apply(try HAEntityDecoder.compactDelta(from: .object(["a": .object([
            id: .object(["s": .string("disarmed"), "a": .object([
                "friendly_name": .string("Alarmo"), "code_format": .string("number"),
                "supported_features": .number(5), "nested": .object(["kept": .bool(true)])
            ])])
        ])])))
        func apply(_ patch: [String: JSONValue]) throws {
            store.apply(try HAEntityDecoder.compactDelta(from: .object(["c": .object([id: .object(patch)])])))
        }
        try apply(["+": .object(["a": .object([
            "code_arm_required": .bool(true), "supported_features": .number(1), "code_format": .null
        ])])])
        #expect(store.entity(id: id)?.attributes["code_format"] == .null)
        #expect(store.entity(id: id)?.attributes["code_arm_required"] == .bool(true))
        #expect(store.entity(id: id)?.attributes["supported_features"] == .number(1))
        // A removal-only event is valid, even without a '+' payload.
        try apply(["-": .object(["a": .array([.string("code_format")])])])
        #expect(store.entity(id: id)?.attributes["code_format"] == nil)
        try apply(["+": .object(["a": .object(["code_format": .string("text")])]),
                   "-": .object(["a": .array([.string("code_arm_required")])])])
        let entity = try #require(store.entity(id: id))
        #expect(entity.attributes["code_format"] == .string("text"))
        #expect(entity.attributes["code_arm_required"] == nil)
        #expect(entity.friendlyName == "Alarmo")
        #expect(entity.attributes["nested"] == .object(["kept": .bool(true)]))
        #expect(entity.attributes["supported_features"] == .number(1))
    }

    @Test func compactNumericDatesAndOmittedLastUpdated() throws {
        let id = "sensor.office"
        let store = HAEntityStore()
        store.apply(try HAEntityDecoder.compactDelta(from: .object(["a": .object([
            id: .object(["s": .string("20"), "lc": .number(1_700_000_000.125), "c": .string("initial-context")])
        ])])))
        let initial = try #require(store.entity(id: id))
        #expect(initial.lastChanged == Date(timeIntervalSince1970: 1_700_000_000.125))
        #expect(initial.lastUpdated == initial.lastChanged)
        #expect(initial.context?.id == "initial-context")
        func apply(_ additions: [String: JSONValue]) throws {
            store.apply(try HAEntityDecoder.compactDelta(from: .object(["c": .object([
                id: .object(["+": .object(additions)])
            ])])))
        }
        // Attribute-only updates advance lu without changing lc.
        try apply(["lu": .number(1_700_000_010.5), "a": .object(["battery": .number(80)])])
        #expect(store.entity(id: id)?.lastChanged == initial.lastChanged)
        #expect(store.entity(id: id)?.lastUpdated == Date(timeIntervalSince1970: 1_700_000_010.5))
        // State changes may send only lc: lu must follow it, not retain its older value.
        try apply(["s": .string("21"), "lc": .number(1_700_000_020)])
        let changed = try #require(store.entity(id: id))
        #expect(changed.lastChanged == Date(timeIntervalSince1970: 1_700_000_020))
        #expect(changed.lastUpdated == changed.lastChanged)
        try apply(["a": .object(["battery": .number(79)]), "c": .string("next-context")])
        #expect(store.entity(id: id)?.lastUpdated == changed.lastUpdated)
        try apply(["lc": .string("invalid"), "lu": .number(.infinity)])
        #expect(store.entity(id: id)?.lastChanged == changed.lastChanged)
        #expect(store.entity(id: id)?.lastUpdated == changed.lastUpdated)
        #expect(store.entity(id: id)?.context?.id == "next-context")
        // An explicitly invalid lu must not be replaced with lc.
        let invalid = try HAEntityDecoder.compactDelta(from: .object(["a": .object([
            "sensor.invalid": .object(["s": .string("0"), "lc": .number(100), "lu": .string("invalid")]),
            "sensor.missing": .object(["s": .string("0")])
        ])]))
        #expect(invalid.added["sensor.invalid"]?.lastUpdated == nil)
        #expect(invalid.added["sensor.missing"]?.lastChanged == nil)
        #expect(invalid.added["sensor.missing"]?.lastUpdated == nil)
    }

    @Test func compactContextPatchesPreserveOmittedFieldsAndClearExplicitNulls() throws {
        let id = "sensor.office"
        let store = HAEntityStore()
        store.apply(try HAEntityDecoder.compactDelta(from: .object(["a": .object([
            id: .object(["s": .string("20"), "c": .object([
                "id": .string("first"), "parent_id": .string("parent"), "user_id": .string("user")
            ])])
        ])])))
        func apply(_ context: JSONValue) throws {
            store.apply(try HAEntityDecoder.compactDelta(from: .object(["c": .object([
                id: .object(["+": .object(["c": context])])
            ])])))
        }
        try apply(.object(["user_id": .null]))
        #expect(store.entity(id: id)?.context == HAContext(id: "first", parentID: "parent", userID: nil))
        try apply(.string("second"))
        #expect(store.entity(id: id)?.context == HAContext(id: "second", parentID: "parent", userID: nil))
        try apply(.object(["parent_id": .null, "id": .string("third")]))
        #expect(store.entity(id: id)?.context == HAContext(id: "third", parentID: nil, userID: nil))
        #expect(store.entity(id: id)?.lastChanged == nil)
    }

    @Test func fullStateISO8601DecodingIsPreserved() throws {
        let decoded = try HAEntityDecoder.fullStates(from: .array([.object([
            "entity_id": .string("sensor.office"), "state": .string("21"),
            "attributes": .object(["unit_of_measurement": .string("°C"), "nullable": .null]),
            "last_changed": .string("2026-10-23T18:00:00.123Z"),
            "last_updated": .string("2026-10-23T18:00:01Z"),
            "context": .object(["id": .string("full-context"), "parent_id": .null, "user_id": .string("user")])
        ])]))
        let entity = try #require(decoded.first)
        #expect(entity.lastChanged == HAISO8601.date(.string("2026-10-23T18:00:00.123Z")))
        #expect(entity.lastUpdated == HAISO8601.date(.string("2026-10-23T18:00:01Z")))
        #expect(entity.context == HAContext(id: "full-context", parentID: nil, userID: "user"))
        #expect(entity.attributes["nullable"] == .null)
    }

    @Test func compactRemovalAndFallbackDeletion() throws {
        let store = HAEntityStore()
        store.replace(with: [HAEntity(entityID: "light.desk", state: "on", attributes: [:])])
        store.apply(try HAEntityDecoder.compactDelta(from: .object(["r": .array([.string("light.desk")])])))
        #expect(store.count == 0)

        let event: JSONValue = .object(["data": .object([
            "entity_id": .string("light.desk"), "new_state": .null
        ])])
        #expect(try HAEntityDecoder.stateChangedDelta(from: event).removed == ["light.desk"])
    }

    @Test func registrySupportsMissingRelationsAndThousandsOfEntities() throws {
        let registry: JSONValue = .object([
            "entities": .array([.object(["ei": .string("light.orphan"), "en": .string("Sans pièce")])]),
            "entity_categories": .object([:])
        ])
        let decoded = try EntityCatalog.decodeDisplayRegistry(registry)
        #expect(decoded.first?.areaID == nil)
        #expect(decoded.first?.deviceID == nil)

        let entities = (0..<5_000).map {
            HAEntity(entityID: "sensor.item_\($0)", state: String($0), attributes: [:])
        }
        let catalog = EntityCatalog()
        catalog.reconcile(registryEntries: decoded, entities: entities)
        #expect(catalog.entriesByID.count == 5_001)
    }

    @Test func reconnectCreatesOneFreshCompactSubscription() async throws {
        let client = EntityCommandClientStub(mode: .compact)
        let store = HAEntityStore()
        let coordinator = EntitySyncCoordinator(client: client, store: store, catalog: EntityCatalog())
        coordinator.start()
        await waitUntil { client.isListening }
        let first = UUID()
        client.emit(.authenticated(first))
        await waitUntil { client.compactSubscriptions == 1 && store.count == 1 }
        client.emit(.disconnected(first))
        await waitUntil { store.syncState == .stale }
        #expect(store.syncState == .stale)
        client.emit(.authenticated(UUID()))
        await waitUntil { client.compactSubscriptions == 2 }
        #expect(client.compactSubscriptions == 2)
    }

    @Test func fallbackAppliesPostSnapshotEventsBeforeTheRequestReturns() async throws {
        let client = EntityCommandClientStub(mode: .fallback)
        let store = HAEntityStore()
        let coordinator = EntitySyncCoordinator(client: client, store: store, catalog: EntityCatalog())
        coordinator.start()
        await waitUntil { client.isListening }
        client.emit(.authenticated(UUID()))
        await waitUntil { store.entity(id: "sensor.buffered")?.state == "new" }
        #expect(client.eventSubscriptions == 1)
        #expect(store.entity(id: "sensor.buffered")?.state == "new")
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("Condition non atteinte")
    }
}

@MainActor
private final class EntityCommandClientStub: HAEntityCommanding {
    enum Mode { case compact, fallback }
    let mode: Mode
    var compactSubscriptions = 0
    var eventSubscriptions = 0
    private var continuation: AsyncStream<HAWebSocketSessionEvent>.Continuation?
    private var fallbackHandler: WebSocketMessageRouter.EventHandler?
    var activeSessionID: UUID? = UUID()

    init(mode: Mode) { self.mode = mode }

    var isListening: Bool { continuation != nil }

    func sessionEvents() -> AsyncStream<HAWebSocketSessionEvent> {
        AsyncStream { continuation = $0 }
    }

    func emit(_ event: HAWebSocketSessionEvent) {
        switch event {
        case let .authenticated(session): activeSessionID = session
        case .disconnected: activeSessionID = nil
        }
        continuation?.yield(event)
    }

    func sendCommand(type: String, payload: [String: JSONValue], timeout: Duration) async throws -> HACommandResponse {
        if type == "config/entity_registry/list_for_display" {
            return response(.object(["entities": .array([]), "entity_categories": .object([:])]))
        }
        if type == "get_states" {
            return response(.array([fullState(id: "sensor.buffered", state: "old")]))
        }
        throw HARouterError.rejected("Commande inattendue")
    }

    func sendPreparedEntitySnapshot(payload: [String: JSONValue], timeout: Duration,
        filter: @escaping WebSocketMessageRouter.ValueFilter, preparation: @escaping WebSocketMessageRouter.SnapshotPreparation,
        onSnapshot: @escaping WebSocketMessageRouter.SnapshotHandler) async throws -> HACommandResponse {
        let raw = try await sendCommand(type: "get_states", payload: payload, timeout: timeout)
        guard let value = raw.result.flatMap(filter) else { throw HAEntityDecodingError.invalidPayload }
        onSnapshot(try preparation(value))
        fallbackHandler?(.object(["data": .object([
            "entity_id": .string("sensor.buffered"), "new_state": fullState(id: "sensor.buffered", state: "new")
        ])]))
        return response(.null)
    }

    func subscribe(
        type: String, payload: [String: JSONValue], timeout: Duration,
        eventHandler: @escaping WebSocketMessageRouter.EventHandler
    ) async throws -> HACommandResponse {
        if type == "subscribe_entities" {
            compactSubscriptions += 1
            if mode == .fallback { throw HARouterError.rejected("unsupported") }
            eventHandler(.object(["a": .object([
                "sensor.live": .object(["s": .string("on")])
            ])]))
            return response(.null)
        }
        eventSubscriptions += 1
        fallbackHandler = eventHandler
        return response(.null)
    }

    private func response(_ result: JSONValue) -> HACommandResponse {
        HACommandResponse(id: 1, success: true, result: result, errorCode: nil, errorMessage: nil)
    }

    private func fullState(id: String, state: String) -> JSONValue {
        .object([
            "entity_id": .string(id), "state": .string(state), "attributes": .object([:]),
            "last_changed": .string("2026-10-23T18:00:00Z"),
            "last_updated": .string("2026-10-23T18:00:00Z"), "context": .object([:])
        ])
    }
}
