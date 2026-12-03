import Foundation
import Observation

nonisolated struct EntityCatalogEntry: Identifiable, Equatable, Sendable {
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

    func resolveOutletPower(in preferences: HomeOverviewPreferences, entities: [String: HAEntity]) -> [String: OutletPowerAssociation] {
        let outletsByDevice = Dictionary(grouping: preferences.configuredOutletIDs.compactMap { outletID -> (String, String)? in
            guard let deviceID = entriesByID[outletID]?.deviceID, !deviceID.isEmpty else { return nil }
            return (deviceID, outletID)
        }, by: { $0.0 })
        guard !outletsByDevice.isEmpty else { return preferences.outletPowerAssociations }

        var sensorsByDevice: [String: [String]] = [:]
        for entry in entriesByID.values {
            guard entry.disabled != true, let deviceID = entry.deviceID, outletsByDevice[deviceID] != nil,
                  let entity = entities[entry.entityID], OutletPowerAssociation.wattsPerUnit(of: entity) != nil else { continue }
            sensorsByDevice[deviceID, default: []].append(entry.entityID)
        }

        var associations = preferences.outletPowerAssociations
        for (deviceID, outlets) in outletsByDevice {
            let sensors = sensorsByDevice[deviceID] ?? []
            for (_, outletID) in outlets where associations[outletID]?.isAutomatic != false {
                if outlets.count == 1, sensors.count == 1, let sensor = sensors.first {
                    associations[outletID] = .init(sensorID: sensor, isAutomatic: true)
                } else {
                    associations.removeValue(forKey: outletID)
                }
            }
        }
        return associations
    }

    func reconcile(registryEntries: [EntityCatalogEntry], entities: [HAEntity]) {
        // Compatibility entry point. Live snapshots use the prepared dictionary.
        if let prepared = try? Self.prepareEntries(registryEntries: registryEntries,
            entities: Dictionary(entities.map { ($0.entityID, $0) }, uniquingKeysWith: { _, last in last })) {
            replace(prepared: prepared)
        }
    }

    nonisolated static func prepareEntries(registryEntries: [EntityCatalogEntry], entities: [String: HAEntity]) throws -> [String: EntityCatalogEntry] {
        var entries: [String: EntityCatalogEntry] = [:]
        entries.reserveCapacity(max(registryEntries.count, entities.count))
        for (index, entry) in registryEntries.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            entries[entry.entityID] = entry
        }
        for (index, entity) in entities.values.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            if entries[entity.entityID] == nil { entries[entity.entityID] = degradedEntry(for: entity) }
        }
        return entries
    }

    func replace(prepared: [String: EntityCatalogEntry]) {
        guard entriesByID != prepared else { return }
        entriesByID = prepared
        revision &+= 1
    }

    func applyStateDelta(_ delta: HAEntityDelta, currentEntities: [String: HAEntity]) {
        var changed = false
        for entity in delta.added.values where entriesByID[entity.entityID] == nil {
            entriesByID[entity.entityID] = Self.degradedEntry(for: entity)
            changed = true
        }
        for entityID in delta.removed where entriesByID[entityID]?.platform == nil && entriesByID[entityID] != nil {
            entriesByID.removeValue(forKey: entityID)
            changed = true
        }
        for entityID in delta.changed.keys {
            guard entriesByID[entityID] == nil, let entity = currentEntities[entityID] else { continue }
            entriesByID[entityID] = Self.degradedEntry(for: entity)
            changed = true
        }
        if changed { revision &+= 1 }
    }

    nonisolated private static func degradedEntry(for entity: HAEntity) -> EntityCatalogEntry {
        EntityCatalogEntry(
            entityID: entity.entityID, deviceID: nil, areaID: nil,
            name: entity.friendlyName, originalName: nil, category: nil,
            hidden: nil, disabled: nil, platform: nil
        )
    }

    nonisolated static func decodeDisplayRegistry(_ value: JSONValue) throws -> [EntityCatalogEntry] {
        guard let result = value.objectValue,
              let entities = result["entities"]?.arrayValue else { throw EntityCatalogError.invalidPayload }
        let categories = result["entity_categories"]?.objectValue ?? [:]
        return try entities.enumerated().compactMap { index, value in
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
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
