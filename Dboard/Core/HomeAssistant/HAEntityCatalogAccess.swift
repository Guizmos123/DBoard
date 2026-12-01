import Foundation
import Observation

/// One live catalogue shared by its visible consumers. No full-state cache is kept
/// after the last consumer leaves; the next request always takes a fresh snapshot.
@MainActor
@Observable
final class HAEntityCatalogAccess {
    let store: HAEntityStore
    private let client: any HAEntityCommanding
    private let catalog: EntityCatalog
    @ObservationIgnored private let coordinator: EntitySyncCoordinator
    @ObservationIgnored private let searchIndex = HACatalogSearchIndex()
    @ObservationIgnored private var owners = Set<UUID>()
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    private(set) var cacheGeneration = UUID()
    @ObservationIgnored private var indexVersion = UUID()
    @ObservationIgnored private var indexedCatalogueRevision: Int?
    private var countSession: UUID?
    private var cachedCount = 0
    private(set) var indexRevision = 0

    /// Count of the complete catalogue, shared by settings and catalogue consumers.
    var knownCount: Int? {
        guard let session = client.activeSessionID, countSession == session,
              owners.isEmpty || store.syncState == .synchronized else { return nil }
        return cachedCount
    }
    var lastKnownCount: Int { knownCount ?? 0 }

    init(client: any HAEntityCommanding, catalog: EntityCatalog, operationalStore: HAEntityStore? = nil) {
        let store = HAEntityStore()
        self.store = store
        self.client = client
        self.catalog = catalog
        let readiness: (@MainActor () -> Bool)?
        if let operationalStore {
            readiness = {
                guard operationalStore.sessionID == client.activeSessionID else { return false }
                switch operationalStore.syncState {
                case .synchronized, .failed: return true
                case .idle, .synchronizing, .stale: return false
                }
            }
        } else { readiness = nil }
        coordinator = EntitySyncCoordinator(client: client, store: store, catalog: catalog, readiness: readiness)
        coordinator.onSessionChange = { [weak self] in self?.clearCache(resetCount: true) }
    }

    func acquire(_ owner: UUID) {
        guard owners.insert(owner).inserted, owners.count == 1 else { return }
        observeMetadata(generation: cacheGeneration)
        coordinator.start()
    }

    func release(_ owner: UUID) {
        guard owners.remove(owner) != nil, owners.isEmpty else { return }
        coordinator.stop()
        clearCache(resetCount: false)
    }

    func search(_ request: HACatalogSearchRequest) async throws -> HACatalogSearchResult {
        let currentGeneration = cacheGeneration
        await indexTask?.value
        try Task.checkCancellation()
        guard currentGeneration == cacheGeneration, !owners.isEmpty,
              store.sessionID == client.activeSessionID else { throw CancellationError() }
        let version = indexVersion
        let session = store.sessionID
        let result = try await searchIndex.search(request, version: version)
        try Task.checkCancellation()
        guard currentGeneration == cacheGeneration, version == indexVersion,
              store.sessionID == session, client.activeSessionID == session else { throw CancellationError() }
        return result
    }

    private func clearCache(resetCount: Bool) {
        indexTask?.cancel(); indexTask = nil
        indexedCatalogueRevision = nil
        cacheGeneration = UUID()
        let oldVersion = indexVersion
        indexVersion = UUID()
        Task { [searchIndex] in await searchIndex.discard(version: oldVersion) }
        store.reset()
        catalog.replace(prepared: [:])
        if resetCount { cachedCount = 0; countSession = nil }
        indexRevision &+= 1
        if !owners.isEmpty { observeMetadata(generation: cacheGeneration) }
    }

    private func observeMetadata(generation: UUID) {
        guard self.cacheGeneration == generation, !owners.isEmpty else { return }
        _ = withObservationTracking {
            _ = store.catalogueRevision
            _ = store.syncState
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeMetadata(generation: generation) }
        }
        // O(1) COW transfer. Enumeration, normalization and sorting happen on the
        // index actor, only for inventory/name metadata changes, never state ticks.
        let entities = store.entitiesByID
        if store.syncState == .synchronized {
            cachedCount = entities.count
            countSession = client.activeSessionID
        }
        // Freshness can change without inventory/name changes; do not rebuild the index.
        guard indexedCatalogueRevision != store.catalogueRevision else { return }
        indexedCatalogueRevision = store.catalogueRevision
        indexTask?.cancel()
        let version = UUID()
        indexVersion = version
        indexRevision &+= 1
        indexTask = Task { [weak self, searchIndex] in
            do {
                try await searchIndex.replace(entities: entities, version: version)
                try Task.checkCancellation()
                guard let self, self.cacheGeneration == generation else { return }
                self.indexRevision &+= 1
            } catch { }
        }
    }
}
