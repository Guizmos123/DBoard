import Foundation
import Observation

struct EntityCatalogEntry: Identifiable, Equatable, Sendable {
    var id: String { entityID }
    let entityID: String
    var deviceID: String?
    var areaID: String?
    var name: String?
    var originalName: String?
    var category: String?
    var hidden: Bool?
    var disabled: Bool?
    var platform: String?
}

@MainActor
@Observable
final class EntityCatalog {
    private(set) var entriesByID: [String: EntityCatalogEntry] = [:]
    private(set) var revision = 0

    var entries: [EntityCatalogEntry] { Array(entriesByID.values) }

    func reconcile(registryEntries: [EntityCatalogEntry], entities: [HAEntity]) {
        var entries = Dictionary(uniqueKeysWithValues: registryEntries.map { ($0.entityID, $0) })
        for entity in entities where entries[entity.entityID] == nil {
            entries[entity.entityID] = EntityCatalogEntry(
                entityID: entity.entityID, deviceID: nil, areaID: nil,
                name: entity.friendlyName, originalName: nil, category: nil,
                hidden: nil, disabled: nil, platform: nil
            )
        }
        entriesByID = entries
        revision &+= 1
    }

    func applyStateDelta(_ delta: HAEntityDelta, currentEntities: [String: HAEntity]) {
        for entity in delta.added.values where entriesByID[entity.entityID] == nil {
            entriesByID[entity.entityID] = Self.degradedEntry(for: entity)
        }
        for entityID in delta.removed where entriesByID[entityID]?.platform == nil {
            entriesByID.removeValue(forKey: entityID)
        }
        for entityID in delta.changed.keys {
            guard entriesByID[entityID] == nil, let entity = currentEntities[entityID] else { continue }
            entriesByID[entityID] = Self.degradedEntry(for: entity)
        }
        revision &+= 1
    }

    private static func degradedEntry(for entity: HAEntity) -> EntityCatalogEntry {
        EntityCatalogEntry(
            entityID: entity.entityID, deviceID: nil, areaID: nil,
            name: entity.friendlyName, originalName: nil, category: nil,
            hidden: nil, disabled: nil, platform: nil
        )
    }

    static func decodeDisplayRegistry(_ value: JSONValue) throws -> [EntityCatalogEntry] {
        guard let result = value.objectValue,
              let entities = result["entities"]?.arrayValue else { throw EntityCatalogError.invalidPayload }
        let categories = result["entity_categories"]?.objectValue ?? [:]
        return entities.compactMap { value in
            guard let object = value.objectValue, let entityID = object["ei"]?.stringValue else { return nil }
            let categoryKey = object["ec"]?.intValue.map(String.init)
            return EntityCatalogEntry(
                entityID: entityID,
                deviceID: object["di"]?.stringValue,
                areaID: object["ai"]?.stringValue,
                name: object["en"]?.stringValue,
                originalName: nil,
                category: categoryKey.flatMap { categories[$0]?.stringValue },
                hidden: object["hb"]?.boolValue,
                disabled: nil,
                platform: object["pl"]?.stringValue
            )
        }
    }
}

enum EntityCatalogError: Error { case invalidPayload }
