import Foundation
import Observation

enum HAEntitySyncState: Equatable, Sendable {
    case idle, synchronizing, synchronized, stale, failed(String)
}

@MainActor
@Observable
final class HAEntityStore {
    // One canonical dictionary. Global readers keep their existing observation contract.
    @ObservationIgnored private var entityValues: [String: HAEntity] = [:]
    @ObservationIgnored private var domainIndex: [String: Set<String>] = [:]
    // Opt-in diagnostics receive each committed update synchronously, before SwiftUI coalesces renders.
    @ObservationIgnored private var diagnosticObservers: [String: [UUID: (HAEntity?) -> Void]] = [:]

    func addDiagnosticObserver(entityID: String, receive: @escaping (HAEntity?) -> Void) -> UUID {
        let token = UUID()
        diagnosticObservers[entityID, default: [:]][token] = receive
        return token
    }
    func removeDiagnosticObserver(entityID: String, token: UUID) {
        diagnosticObservers[entityID]?.removeValue(forKey: token)
        if diagnosticObservers[entityID]?.isEmpty == true { diagnosticObservers.removeValue(forKey: entityID) }
    }
    var entitiesByID: [String: HAEntity] {
        access(keyPath: \.entitiesByID)
        return entityValues
    }
    private(set) var sessionID: UUID?
    private(set) var syncState: HAEntitySyncState = .idle
    private(set) var lastSuccessfulSync: Date?
    private(set) var revision = 0
    private(set) var metadataRevision = 0
    private(set) var catalogueRevision = 0
    private(set) var updateRevision = 0
    private(set) var calendarRevision = 0

    var count: Int { entitiesByID.count }
    var entities: [HAEntity] { Array(entitiesByID.values) }
    func entity(id: String) -> HAEntity? { self[observed: id] }

    func entityIDs(in domain: String) -> Set<String> { self[domain: domain] }
    func entities(in domain: String) -> [HAEntity] { self[domain: domain].compactMap { entity(id: $0) } }
    private subscript(domain domain: String) -> Set<String> {
        access(keyPath: \HAEntityStore.[domain: domain])
        return domainIndex[domain] ?? []
    }

    /// A transient projection, observed by ID (including missing IDs), never by the
    /// canonical dictionary. Read groups first so their changing membership is tracked.
    func projection(
        ids: [String] = [], groupIDs: [String] = [], excluding excludedIDs: [String] = []
    ) -> [String: HAEntity] {
        var result: [String: HAEntity] = [:]
        var selected = Set(ids)
        for id in groupIDs {
            let group = entity(id: id)
            result[id] = group
            selected.formUnion(group?.attributes["entity_id"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        }
        for id in selected.subtracting(excludedIDs) where !groupIDs.contains(id) {
            // Do not skip absent entities: reading the keyed accessor observes arrival.
            result[id] = entity(id: id)
        }
        return result
    }

    /// Pending commands/detail views keep their target alive across configuration edits.
    @ObservationIgnored private var dependencyRetains: [String: Int] = [:]
    private(set) var retainedEntityIDs: Set<String> = []
    func retainDependency(_ id: String) {
        dependencyRetains[id, default: 0] += 1
        if dependencyRetains[id] == 1 { retainedEntityIDs.insert(id) }
    }
    func releaseDependency(_ id: String) {
        guard let count = dependencyRetains[id] else { return }
        if count > 1 { dependencyRetains[id] = count - 1 }
        else { dependencyRetains.removeValue(forKey: id); retainedEntityIDs.remove(id) }
    }

    /// Scope removal is not a successful network synchronization; preserve freshness.
    @discardableResult
    func discardEntities(where shouldDiscard: (String) -> Bool) -> Bool {
        let removed = entityValues.keys.filter(shouldDiscard)
        guard !removed.isEmpty else { return false }
        return commit(removed.map { ($0, nil) }, updatesFreshness: false)
    }

    // A subscript key path includes its Hashable argument: missing IDs are tracked too.
    // No per-entity data copy, subscription, or independent cache is maintained.
    private subscript(observed id: String) -> HAEntity? {
        access(keyPath: \HAEntityStore.[observed: id])
        return entityValues[id]
    }

    /// The caller has already compared the full value, including dates/context.
    private func commitEntity(_ entity: HAEntity?, id: String) {
        if (entityValues[id] == nil) != (entity == nil) {
            let domain = String(id.prefix(while: { $0 != "." }))
            withMutation(keyPath: \HAEntityStore.[domain: domain]) {
                if entity == nil { domainIndex[domain]?.remove(id) }
                else { domainIndex[domain, default: []].insert(id) }
            }
        }
        withMutation(keyPath: \HAEntityStore.[observed: id]) {
            entityValues[id] = entity
        }
        if let callbacks = diagnosticObservers[id] {
            for receive in callbacks.values { receive(entity) }
        }
    }

    /// Used by the demand-only catalogue at a session/ownership boundary.
    func reset() {
        discardEntities { _ in true }
        sessionID = nil
        syncState = .idle
        lastSuccessfulSync = nil
    }

    func beginSynchronization(session: UUID? = nil) {
        sessionID = session
        syncState = .synchronizing
    }
    func markStale() { if !entityValues.isEmpty { syncState = .stale } else { syncState = .idle } }
    func markFailed(_ message: String) { syncState = .failed(message) }

    func replace(with entities: [HAEntity]) {
        replace(prepared: Dictionary(entities.map { ($0.entityID, $0) }, uniquingKeysWith: { _, last in last }))
    }

    /// Live snapshots arrive indexed by the router, without array/map rebuilding here.
    @discardableResult
    func replace(prepared replacement: [String: HAEntity]) -> Bool {
        let signpost = DBoardPerformance.begin("SnapshotCommit")
        defer { DBoardPerformance.end("SnapshotCommit", signpost) }
        if DBoardPerformance.enabled { DBoardPerformance.event("SnapshotEntities", value: replacement.count) }
        var mutations: [(String, HAEntity?)] = []
        for id in entityValues.keys where replacement[id] == nil { mutations.append((id, nil)) }
        for (id, entity) in replacement where entityValues[id] != entity { mutations.append((id, entity)) }
        return commit(mutations, updatesFreshness: true, snapshot: true)
    }

    @discardableResult
    func apply(_ delta: HAEntityDelta) -> Bool {
        // Overlay only the touched IDs. Preserve the original added -> changed ->
        // removed order, including multiple transitions for an ID in one delta.
        var overlay: [String: HAEntity?] = [:]
        var mutations: [(String, HAEntity?)] = []
        func current(_ id: String) -> HAEntity? { overlay[id] ?? entityValues[id] }
        func stage(_ entity: HAEntity?, id: String) {
            guard current(id) != entity else { return }
            overlay.updateValue(entity, forKey: id)
            mutations.append((id, entity))
        }
        for entity in delta.added.values { stage(entity, id: entity.entityID) }
        for (entityID, change) in delta.changed {
            guard var entity = current(entityID) else { continue }
            if let state = change.state { entity.state = state }
            for (key, value) in change.attributes where entity.attributes[key] != value { entity.attributes[key] = value }
            for key in change.removedAttributes where entity.attributes[key] != nil { entity.attributes.removeValue(forKey: key) }
            if let date = change.lastChanged { entity.lastChanged = date }
            if let date = change.lastUpdated { entity.lastUpdated = date }
            if let context = change.context {
                if let fields = change.contextFields {
                    let previous = entity.context
                    entity.context = HAContext(
                        id: fields.contains("id") ? context.id : previous?.id,
                        parentID: fields.contains("parent_id") ? context.parentID : previous?.parentID,
                        userID: fields.contains("user_id") ? context.userID : previous?.userID
                    )
                } else { entity.context = context }
            }
            stage(entity, id: entityID)
        }
        for entityID in delta.removed { stage(nil, id: entityID) }
        return commit(mutations, updatesFreshness: true)
    }

    private static let metadataKeys = ["friendly_name", "device_class", "state_class", "unit_of_measurement", "icon"]

    @discardableResult
    private func commit(_ mutations: [(String, HAEntity?)], updatesFreshness: Bool, snapshot: Bool = false) -> Bool {
        var metadataChanged = false
        var catalogueChanged = false
        var updateChanged = false
        var calendarChanged = false
        if !mutations.isEmpty {
            withMutation(keyPath: \.entitiesByID) {
                for (id, entity) in mutations {
                    let previous = entityValues[id]
                    if (previous == nil) != (entity == nil)
                        || Self.metadataKeys.contains(where: { previous?.attributes[$0] != entity?.attributes[$0] }) {
                        metadataChanged = true
                    }
                    catalogueChanged = catalogueChanged || (previous == nil) != (entity == nil)
                        || previous?.friendlyName != entity?.friendlyName
                    updateChanged = updateChanged || id.hasPrefix("update.")
                    calendarChanged = calendarChanged || id.hasPrefix("calendar.")
                    commitEntity(entity, id: id)
                }
            }
            if metadataChanged { metadataRevision &+= 1 }
            if catalogueChanged { catalogueRevision &+= 1 }
            if updateChanged { updateRevision &+= 1 }
            if calendarChanged { calendarRevision &+= 1 }
            revision &+= 1
        }
        // A fresh snapshot still establishes connection freshness, even when its
        // entity values are identical. A duplicate live event establishes nothing new.
        if updatesFreshness && (!mutations.isEmpty || snapshot || syncState == .synchronizing) {
            syncState = .synchronized
            lastSuccessfulSync = Date()
        }
        return !mutations.isEmpty
    }
}

struct HAEntityChange: Equatable, Sendable {
    var state: String?
    var attributes: [String: JSONValue] = [:]
    var removedAttributes: Set<String> = []
    var lastChanged: Date?
    var lastUpdated: Date?
    var context: HAContext?
    /// Present fields in a compact context patch; nil retains full-replacement semantics.
    var contextFields: Set<String>? = nil
}

struct HAEntityDelta: Equatable, Sendable {
    var added: [String: HAEntity] = [:]
    var changed: [String: HAEntityChange] = [:]
    var removed: Set<String> = []
}
