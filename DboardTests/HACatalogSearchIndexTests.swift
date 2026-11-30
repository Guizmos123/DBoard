import Foundation
import Testing
@testable import Dboard

struct HACatalogSearchIndexTests {
    @Test func indexPreservesBrowserCategoriesAndPickerNormalization() async throws {
        let index = HACatalogSearchIndex()
        let version = UUID()
        try await index.replace(entities: [
            "light.z": entity("light.z", "Étage 2"),
            "light.a": entity("light.a", "Étage 10"),
            "sensor.a": entity("sensor.a", "Température"),
            "custom.a": entity("custom.a", "Autre")
        ], version: version)
        let all = try await index.search(.init(), version: version)
        #expect(all.domains == ["custom", "light", "sensor"])
        #expect(all.categories.map(\.title) == ["Capteurs", "Lumières", "Autres"])
        #expect(all.items.map(\.id) == ["custom.a", "light.a", "light.z", "sensor.a"])
        let picker = try await index.search(.init(text: "  etage   ", domains: ["light"], style: .picker), version: version)
        #expect(picker.items.map(\.id) == ["light.z", "light.a"])
        #expect(picker.compatibleCount == 2)
        let browser = try await index.search(.init(text: "TEMP", domains: ["sensor"]), version: version)
        #expect(browser.items.map(\.id) == ["sensor.a"])
        let empty = try await index.search(.init(text: "missing", domains: ["light"], style: .picker), version: version)
        #expect(empty.items.isEmpty && empty.compatibleCount == 2)
    }

    @Test func replacingInventoryUpdatesNamesDomainsAndRemovesOldSessionData() async throws {
        let index = HACatalogSearchIndex()
        let first = UUID(), second = UUID()
        try await index.replace(entities: ["light.a": entity("light.a", "Old")], version: first)
        try await index.replace(entities: ["camera.b": entity("camera.b", "New")], version: second)
        await #expect(throws: CancellationError.self) { try await index.search(.init(), version: first) }
        // A late cleanup from the previous session must not remove the new index.
        await index.discard(version: first)
        let result = try await index.search(.init(text: "new"), version: second)
        #expect(result.items.map(\.id) == ["camera.b"])
        #expect(result.domains == ["camera"])
        await index.discard(version: second)
        await #expect(throws: CancellationError.self) { try await index.search(.init(), version: second) }
    }

    @Test func obsoleteSearchesAreCancelledAndLargeInventoryRemainsSearchable() async throws {
        let index = HACatalogSearchIndex()
        let version = UUID()
        var entities: [String: HAEntity] = [:]
        for number in 0..<18_000 {
            let id = "sensor.item_\(number)"
            entities[id] = entity(id, "Name \(number)")
        }
        try await index.replace(entities: entities, version: version)
        let obsolete = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await index.search(.init(text: "sensor"), version: version)
        }
        await #expect(throws: CancellationError.self) { try await obsolete.value }
        let latest = try await index.search(.init(text: "item_17999"), version: version)
        #expect(latest.items.map(\.id) == ["sensor.item_17999"])
        #expect(latest.compatibleCount == 18_000)
    }

    private func entity(_ id: String, _ name: String) -> HAEntity {
        HAEntity(entityID: id, state: "unavailable", attributes: ["friendly_name": .string(name)])
    }
}
