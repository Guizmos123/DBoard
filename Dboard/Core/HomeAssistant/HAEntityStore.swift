import Foundation
import Observation

enum HAEntitySyncState: Equatable, Sendable {
    case idle, synchronizing, synchronized, stale, failed(String)
}

@MainActor
@Observable
final class HAEntityStore {
    private(set) var entitiesByID: [String: HAEntity] = [:]
    private(set) var syncState: HAEntitySyncState = .idle
    private(set) var lastSuccessfulSync: Date?
    private(set) var revision = 0

    var count: Int { entitiesByID.count }
    var entities: [HAEntity] { Array(entitiesByID.values) }
    func entity(id: String) -> HAEntity? { entitiesByID[id] }

    func beginSynchronization() { syncState = .synchronizing }
    func markStale() { if !entitiesByID.isEmpty { syncState = .stale } else { syncState = .idle } }
    func markFailed(_ message: String) { syncState = .failed(message) }

    func replace(with entities: [HAEntity]) {
        entitiesByID = Dictionary(uniqueKeysWithValues: entities.map { ($0.entityID, $0) })
        synchronized()
    }

    func apply(_ delta: HAEntityDelta) {
        for entity in delta.added.values { entitiesByID[entity.entityID] = entity }
        for (entityID, change) in delta.changed {
            guard var entity = entitiesByID[entityID] else { continue }
            if let state = change.state { entity.state = state }
            for (key, value) in change.attributes { entity.attributes[key] = value }
            for key in change.removedAttributes { entity.attributes.removeValue(forKey: key) }
            if let date = change.lastChanged { entity.lastChanged = date }
            if let date = change.lastUpdated { entity.lastUpdated = date }
            if let context = change.context { entity.context = context }
            entitiesByID[entityID] = entity
        }
        for entityID in delta.removed { entitiesByID.removeValue(forKey: entityID) }
        synchronized()
    }

    private func synchronized() {
        syncState = .synchronized
        lastSuccessfulSync = Date()
        revision &+= 1
    }
}

struct HAEntityChange: Equatable, Sendable {
    var state: String?
    var attributes: [String: JSONValue] = [:]
    var removedAttributes: Set<String> = []
    var lastChanged: Date?
    var lastUpdated: Date?
    var context: HAContext?
}

struct HAEntityDelta: Equatable, Sendable {
    var added: [String: HAEntity] = [:]
    var changed: [String: HAEntityChange] = [:]
    var removed: Set<String> = []
}
