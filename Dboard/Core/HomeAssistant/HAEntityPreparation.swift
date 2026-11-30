import Foundation

/// Typed values crossing into MainActor. No raw state JSON or duplicate canonical cache.
nonisolated struct HAPreparedEntityEvent: Sendable {
    let delta: HAEntityDelta?
    let sequence: Int
    let catalogEntries: [String: EntityCatalogEntry]?
}

nonisolated struct HAPreparedEntitySnapshot: Sendable {
    let entities: [String: HAEntity]
    let fence: Int
    let catalogEntries: [String: EntityCatalogEntry]?
}

nonisolated enum HAEntityPreparation {
    static func event(_ value: JSONValue, compact: Bool, initial: Bool,
                      registry: [EntityCatalogEntry]?) -> HAPreparedEntityEvent {
        let signpost = DBoardPerformance.begin(initial ? "InitialEntityPrepare" : "EntityDeltaPrepare")
        defer { DBoardPerformance.end(initial ? "InitialEntityPrepare" : "EntityDeltaPrepare", signpost) }
        do {
            try Task.checkCancellation()
            let delta = try compact ? HAEntityDecoder.compactDelta(from: value) : HAEntityDecoder.stateChangedDelta(from: value)
            let catalog: [String: EntityCatalogEntry]?
            if compact, initial, let registry {
                catalog = try EntityCatalog.prepareEntries(registryEntries: registry, entities: delta.added)
            } else { catalog = nil }
            return .init(delta: delta, sequence: value.objectValue?["_dboard_sequence"]?.intValue ?? 0, catalogEntries: catalog)
        } catch { return .init(delta: nil, sequence: 0, catalogEntries: nil) }
    }

    static func snapshot(_ value: JSONValue, registry: [EntityCatalogEntry]?) throws -> HAPreparedEntitySnapshot {
        let signpost = DBoardPerformance.begin("FallbackSnapshotPrepare")
        defer { DBoardPerformance.end("FallbackSnapshotPrepare", signpost) }
        guard let object = value.objectValue, let states = object["states"] else { throw HAEntityDecodingError.invalidPayload }
        let entities = try HAEntityDecoder.indexedStates(from: states)
        let catalog = try registry.map { try EntityCatalog.prepareEntries(registryEntries: $0, entities: entities) }
        return .init(entities: entities, fence: object["fence"]?.intValue ?? 0, catalogEntries: catalog)
    }
}

/// One awaited registry operation per session, not a detached task per message.
actor HARegistryPreparation {
    func decode(_ value: JSONValue) throws -> [EntityCatalogEntry] {
        try Task.checkCancellation()
        return try EntityCatalog.decodeDisplayRegistry(value)
    }
}
