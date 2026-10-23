import Foundation

@MainActor
final class EntitySyncCoordinator {
    private let client: any HAEntityCommanding
    private let store: HAEntityStore
    private let catalog: EntityCatalog
    private var sessionTask: Task<Void, Never>?
    private var synchronizationTask: Task<Void, Never>?
    private var activeSession: UUID?
    private var registryEntries: [EntityCatalogEntry] = []
    private var fallbackBuffer: [JSONValue]? = nil

    init(client: any HAEntityCommanding, store: HAEntityStore, catalog: EntityCatalog) {
        self.client = client
        self.store = store
        self.catalog = catalog
    }

    func start() {
        guard sessionTask == nil else { return }
        sessionTask = Task { [weak self] in
            guard let self else { return }
            for await event in self.client.sessionEvents() {
                guard !Task.isCancelled else { return }
                self.handle(event)
            }
        }
    }

    private func handle(_ event: HAWebSocketSessionEvent) {
        switch event {
        case let .authenticated(session):
            synchronizationTask?.cancel()
            activeSession = session
            store.beginSynchronization()
            synchronizationTask = Task { [weak self] in await self?.synchronize(session: session) }
        case let .disconnected(session):
            guard activeSession == session else { return }
            synchronizationTask?.cancel()
            synchronizationTask = nil
            fallbackBuffer = nil
            activeSession = nil
            store.markStale()
        }
    }

    private func synchronize(session: UUID) async {
        registryEntries = await loadRegistry()
        guard isActive(session) else { return }
        do {
            _ = try await client.subscribe(
                type: "subscribe_entities", payload: [:], timeout: .seconds(10)
            ) { [weak self] event in self?.receiveCompact(event, session: session) }
        } catch is CancellationError {
            return
        } catch {
            await synchronizeUsingFallback(session: session)
        }
    }

    private func loadRegistry() async -> [EntityCatalogEntry] {
        do {
            let response = try await client.sendCommand(
                type: "config/entity_registry/list_for_display", payload: [:], timeout: .seconds(10)
            )
            guard let result = response.result else { return [] }
            return try EntityCatalog.decodeDisplayRegistry(result)
        } catch {
            return []
        }
    }

    private func receiveCompact(_ event: JSONValue, session: UUID) {
        guard isActive(session), let delta = try? HAEntityDecoder.compactDelta(from: event) else { return }
        if store.syncState == .synchronizing {
            store.replace(with: Array(delta.added.values))
            catalog.reconcile(registryEntries: registryEntries, entities: store.entities)
        } else {
            store.apply(delta)
            catalog.applyStateDelta(delta, currentEntities: store.entitiesByID)
        }
    }

    private func synchronizeUsingFallback(session: UUID) async {
        fallbackBuffer = []
        do {
            _ = try await client.subscribe(
                type: "subscribe_events", payload: ["event_type": .string("state_changed")],
                timeout: .seconds(10)
            ) { [weak self] event in self?.receiveFallback(event, session: session) }
            let response = try await client.sendCommand(type: "get_states", payload: [:], timeout: .seconds(10))
            guard isActive(session), let result = response.result else { return }
            store.replace(with: try HAEntityDecoder.fullStates(from: result))
            let buffered = fallbackBuffer ?? []
            fallbackBuffer = nil
            for event in buffered { applyFallback(event) }
            catalog.reconcile(registryEntries: registryEntries, entities: store.entities)
        } catch is CancellationError {
            return
        } catch {
            guard isActive(session) else { return }
            fallbackBuffer = nil
            store.markFailed("Synchronisation Home Assistant impossible.")
        }
    }

    private func receiveFallback(_ event: JSONValue, session: UUID) {
        guard isActive(session) else { return }
        if fallbackBuffer != nil { fallbackBuffer?.append(event) }
        else { applyFallback(event) }
    }

    private func applyFallback(_ event: JSONValue) {
        guard let delta = try? HAEntityDecoder.stateChangedDelta(from: event) else { return }
        store.apply(delta)
        catalog.applyStateDelta(delta, currentEntities: store.entitiesByID)
    }

    private func isActive(_ session: UUID) -> Bool { activeSession == session && !Task.isCancelled }
}
