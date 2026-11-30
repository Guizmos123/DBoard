import Foundation
import Observation

@MainActor
final class EntitySyncCoordinator {
    private enum Mode { case negotiating, server, local, fallback }
    private final class Stream {
        let gate = HACompactInitialGate()
        var id: Int?
        var initialReceived = false
        var initialError: Error?
        var waiter: CheckedContinuation<Void, Error>?
        func finish(_ error: Error? = nil) {
            initialError = error
            initialReceived = error == nil
            if let error { waiter?.resume(throwing: error) } else { waiter?.resume() }
            waiter = nil
        }
    }
    private let client: any HAEntityCommanding
    private let store: HAEntityStore
    private let catalog: EntityCatalog
    var onSessionChange: (@MainActor () -> Void)?
    private let readiness: (@MainActor () -> Bool)?
    private let scopeSource: (@MainActor () -> HAOperationalEntityScope)?
    let filter: HAOperationalEntityFilter
    private var bootstrapSignpost: UInt64?
    private var sessionTask: Task<Void, Never>?
    private var synchronizationTask: Task<Void, Never>?
    private var activeSession: UUID?
    private var streams: [UUID: Stream] = [:]
    private var subscriptionIDs: Set<Int> = []
    private var mode = Mode.negotiating
    private var committedRevision: Int?
    private var failedRevision: Int?
    private var prunedRevision: Int?
    private let registryPreparation = HARegistryPreparation()
    private var registryEntries: [EntityCatalogEntry] = []
    private var fallbackGate: HACompactInitialGate?
    private var scopeObservationGeneration = UUID()

    /// nil scope is reserved for the separate catalogue store and legacy clients.
    init(client: any HAEntityCommanding, store: HAEntityStore, catalog: EntityCatalog,
         scope: (@MainActor () -> HAOperationalEntityScope)? = nil,
         readiness: (@MainActor () -> Bool)? = nil) {
        self.client = client; self.store = store; self.catalog = catalog
        self.readiness = readiness
        self.scopeSource = scope
        self.filter = HAOperationalEntityFilter(scope: scope?())
    }

    func start() {
        guard sessionTask == nil else { return }
        observeReadiness(generation: scopeObservationGeneration)
        observeScope(generation: scopeObservationGeneration)
        sessionTask = Task { [weak self] in
            guard let self else { return }
            for await event in self.client.sessionEvents() {
                guard !Task.isCancelled else { return }
                self.handle(event)
            }
        }
    }

    func stop() {
        let session = activeSession
        let ids = subscriptionIDs
        sessionTask?.cancel(); sessionTask = nil
        endSession()
        scopeObservationGeneration = UUID()
        Task { [client] in
            for id in ids {
                guard client.activeSessionID == session else { return }
                try? await client.unsubscribe(subscriptionID: id, timeout: .seconds(5))
            }
        }
    }

    private func observeReadiness(generation: UUID) {
        guard generation == scopeObservationGeneration, let readiness else { return }
        let ready = withObservationTracking { readiness() } onChange: { [weak self] in
            Task { @MainActor in self?.observeReadiness(generation: generation) }
        }
        if ready { requestRefresh() }
    }

    private func observeScope(generation: UUID) {
        guard generation == scopeObservationGeneration, let scopeSource else { return }
        let scope = withObservationTracking { scopeSource() } onChange: { [weak self] in
            Task { @MainActor in self?.observeScope(generation: generation) }
        }
        filter.configure(scope)
        prune()
        requestRefresh()
    }

    private func handle(_ event: HAWebSocketSessionEvent) {
        switch event {
        case let .authenticated(session):
            endSession()
            onSessionChange?()
            bootstrapSignpost = DBoardPerformance.begin("OperationalBootstrap")
            activeSession = session
            filter.resetMemberships()
            filter.configure(scopeSource?())
            store.beginSynchronization(session: session)
            requestRefresh()
        case let .disconnected(session):
            guard activeSession == session else { return }
            endSession()
            onSessionChange?()
            store.markStale()
        }
    }

    private func endSession() {
        DBoardPerformance.end("OperationalBootstrap", bootstrapSignpost); bootstrapSignpost = nil
        synchronizationTask?.cancel(); synchronizationTask = nil
        for stream in streams.values { stream.gate.close(); stream.finish(CancellationError()) }
        fallbackGate?.close(); fallbackGate = nil
        streams.removeAll(); subscriptionIDs.removeAll()
        activeSession = nil
        committedRevision = nil; failedRevision = nil; prunedRevision = nil; mode = .negotiating
    }

    private func requestRefresh() {
        guard readiness?() != false, synchronizationTask == nil, let session = activeSession,
              client.activeSessionID == session,
              committedRevision != filter.selectionRevision, failedRevision != filter.selectionRevision else { return }
        synchronizationTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.activeSession == session { self.synchronizationTask = nil } }
            do {
                if self.scopeSource == nil, self.mode == .negotiating {
                    let entries = await self.loadRegistry()
                    guard self.isActive(session) else { return }
                    self.registryEntries = entries
                }
                while self.isActive(session) {
                    let revision = self.filter.selectionRevision
                    if self.committedRevision == revision { return }
                    let payload = self.filter.serverPayload
                    if self.mode == .fallback { try await self.loadFallbackSnapshot(session: session) }
                    else { try await self.openCompact(session: session, requestedPayload: payload) }
                    guard self.isActive(session) else { return }
                    // Membership may change again while the first root snapshot is
                    // in flight. Until a complete snapshot is published, force another
                    // atomic snapshot even if the selection returned to the same IDs.
                    self.committedRevision = self.store.syncState == .synchronizing ? nil : revision
                }
            } catch is CancellationError { }
            catch {
                guard self.isActive(session) else { return }
                DBoardPerformance.end("OperationalBootstrap", self.bootstrapSignpost); self.bootstrapSignpost = nil
                DBoardPerformance.event("OperationalBootstrapFailed")
                self.failedRevision = self.filter.selectionRevision // No retry storm on every unrelated useful tick.
                if self.store.syncState == .synchronizing {
                    self.store.markFailed("Synchronisation Home Assistant impossible.")
                }
            }
        }
    }

    private func loadRegistry() async -> [EntityCatalogEntry] {
        do {
            let response = try await client.sendCommand(type: "config/entity_registry/list_for_display", payload: [:], timeout: .seconds(10))
            guard let result = response.result else { return [] }
            return try await registryPreparation.decode(result)
        } catch { return [] }
    }

    private func openCompact(session: UUID, requestedPayload: [String: JSONValue]) async throws {
        let token = UUID()
        let stream = Stream()
        streams[token] = stream
        let gate = stream.gate
        let usesServerFilter = scopeSource != nil && mode != .local
        let coveredIDs = filter.requiredIDs
        let registry = scopeSource == nil ? registryEntries : nil
        do {
            let response = try await client.subscribePreparedEntities(
                type: "subscribe_entities", payload: usesServerFilter ? requestedPayload : [:], timeout: .seconds(10),
                filter: { [filter] event in
                    guard let initial = gate.take() else { return nil }
                    return filter.compact(event, initial: initial)
                }, preparation: { [filter] value, initial in
                    let prepared = HAEntityPreparation.event(value, compact: true, initial: initial, registry: registry)
                    if prepared.delta != nil { filter.recordDecoded() }
                    return prepared
                }
            ) { [weak self] event in
                self?.receiveCompact(event, session: session, token: token,
                                     coveredIDs: usesServerFilter ? coveredIDs : nil)
            }
            stream.id = response.id
            guard isActive(session) else {
                if client.activeSessionID == session { try? await client.unsubscribe(subscriptionID: response.id, timeout: .seconds(5)) }
                throw CancellationError()
            }
            subscriptionIDs.insert(response.id)
            if let error = stream.initialError { throw error }
            // Ack is not enough: keep the old subscription until the new atomic
            // snapshot has arrived. The router serializes both streams in wire order.
            let timeout = Task { [weak stream] in
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                stream?.finish(HARouterError.timeout)
            }
            defer { timeout.cancel() }
            try await withTaskCancellationHandler {
                if !stream.initialReceived {
                    try await withCheckedThrowingContinuation { stream.waiter = $0 }
                }
            } onCancel: { Task { @MainActor in stream.finish(CancellationError()) } }
            guard isActive(session) else { throw CancellationError() }
            mode = usesServerFilter ? .server : .local
            let obsolete = subscriptionIDs.subtracting([response.id])
            subscriptionIDs = [response.id]
            for (oldToken, oldStream) in streams where oldToken != token { oldStream.gate.close() }
            streams = [token: stream]
            for id in obsolete {
                guard isActive(session) else { throw CancellationError() }
                try? await client.unsubscribe(subscriptionID: id, timeout: .seconds(5))
            }
        } catch {
            stream.gate.close()
            streams.removeValue(forKey: token)
            if let id = stream.id, isActive(session) {
                subscriptionIDs.remove(id)
                try? await client.unsubscribe(subscriptionID: id, timeout: .seconds(5))
            }
            guard isActive(session) else { throw CancellationError() }
            guard Self.isUnsupported(error) else { throw error }
            if usesServerFilter {
                // A schema rejection proves this server cannot safely express the
                // roots OR the dynamically discovered activity/calendar domains.
                mode = .local
                try await openCompact(session: session, requestedPayload: requestedPayload)
            } else {
                mode = .fallback
                try await startFallback(session: session)
            }
        }
    }

    private func receiveCompact(_ event: HAPreparedEntityEvent, session: UUID, token: UUID, coveredIDs: Set<String>?) {
        guard isActive(session), let stream = streams[token] else { return }
        let initial = !stream.initialReceived
        if initial { DBoardPerformance.event("OperationalSnapshotRound") }
        // A partial patch cannot stand in for the still-missing bootstrap snapshot.
        if store.syncState == .synchronizing && !initial { return }
        // Bootstrap groups to a fixed point before publishing a partial initial store.
        if store.syncState == .synchronizing, let coveredIDs,
           !filter.requiredIDs.isSubset(of: coveredIDs) {
            if initial { stream.finish() }
            return
        }
        guard var delta = event.delta else {
            if initial { stream.finish(HAEntityDecodingError.invalidPayload) }
            return
        }
        if let scope = filter.resolvedScope {
            // A prepared frame may have waited for MainActor while preferences
            // changed. Revalidate its IDs before mutation, not after publishing them.
            if delta.added.keys.contains(where: { !scope.contains($0) }) { delta.added = delta.added.filter { scope.contains($0.key) } }
            if delta.changed.keys.contains(where: { !scope.contains($0) }) { delta.changed = delta.changed.filter { scope.contains($0.key) } }
            if delta.removed.contains(where: { !scope.contains($0) }) { delta.removed = delta.removed.filter { scope.contains($0) } }
        }
        if initial { stream.finish() }
        var changed = false
        if store.syncState == .synchronizing {
            changed = store.replace(prepared: delta.added)
        } else {
            if initial {
                let present = Set(delta.added.keys)
                let domains = filter.scope?.domains ?? []
                // Absence from a fresh, covered snapshot also matters (deletion or
                // revoked read permission). Never retain an old "available" state.
                changed = store.discardEntities { id in
                    let covered = coveredIDs?.contains(id) ?? true
                    let domainCovered = domains.contains(String(id.prefix(while: { $0 != "." })))
                    return (covered || domainCovered) && !present.contains(id)
                }
            }
            changed = store.apply(delta) || changed
        }
        if store.syncState == .synchronized {
            DBoardPerformance.end("OperationalBootstrap", bootstrapSignpost); bootstrapSignpost = nil
        }
        prune()
        if changed { filter.recordApplied(count: store.count) }
        if scopeSource == nil {
            if let entries = event.catalogEntries { catalog.replace(prepared: entries) }
            else { catalog.applyStateDelta(delta, currentEntities: store.entitiesByID) }
        }
        requestRefresh()
    }

    private func startFallback(session: UUID) async throws {
        let gate = HACompactInitialGate()
        fallbackGate = gate
        let response = try await client.subscribePreparedEntities(
            type: "subscribe_events", payload: ["event_type": .string("state_changed")], timeout: .seconds(10),
            filter: { [filter] event in
                guard gate.take() != nil else { return nil }
                return filter.stateChanged(event)
            }, preparation: { [filter] value, initial in
                let prepared = HAEntityPreparation.event(value, compact: false, initial: initial, registry: nil)
                if prepared.delta != nil { filter.recordDecoded() }
                return prepared
            }
        ) { [weak self] event in self?.receiveFallback(event, session: session) }
        guard isActive(session) else {
            if client.activeSessionID == session { try? await client.unsubscribe(subscriptionID: response.id, timeout: .seconds(5)) }
            throw CancellationError()
        }
        subscriptionIDs.insert(response.id)
        try await loadFallbackSnapshot(session: session)
    }

    private func loadFallbackSnapshot(session: UUID) async throws {
        let registry = scopeSource == nil ? registryEntries : nil
        _ = try await client.sendPreparedEntitySnapshot(payload: [:], timeout: .seconds(10),
            filter: { [filter] in filter.snapshot($0) },
            preparation: { [filter] value in
                let snapshot = try HAEntityPreparation.snapshot(value, registry: registry)
                filter.recordDecoded()
                return snapshot
            }, onSnapshot: { [weak self] snapshot in self?.commitFallbackSnapshot(snapshot, session: session) })
        guard isActive(session) else { throw CancellationError() }
    }

    private func commitFallbackSnapshot(_ snapshot: HAPreparedEntitySnapshot, session: UUID) {
        guard isActive(session) else { return }
        let changed: Bool
        if let scope = filter.resolvedScope, snapshot.entities.keys.contains(where: { !scope.contains($0) }) {
            // Only filter again if configuration changed during the executor hop.
            changed = store.replace(prepared: snapshot.entities.filter { scope.contains($0.key) })
        } else { changed = store.replace(prepared: snapshot.entities) }
        if let entries = snapshot.catalogEntries { catalog.replace(prepared: entries) }
        if store.syncState == .synchronized {
            DBoardPerformance.end("OperationalBootstrap", bootstrapSignpost); bootstrapSignpost = nil
        }
        prune()
        if changed { filter.recordApplied(count: store.count) }
    }

    private func receiveFallback(_ event: HAPreparedEntityEvent, session: UUID) {
        guard isActive(session), event.delta != nil else { return }
        // Before the first authoritative snapshot there is no usable operational
        // baseline. Afterwards each transition is committed immediately, never queued
        // or coalesced. The router commits a snapshot before reading the next frame.
        if store.syncState == .synchronized { applyFallback(event) }
        requestRefresh()
    }

    private func applyFallback(_ event: HAPreparedEntityEvent) {
        guard let delta = event.delta,
              let id = delta.added.keys.first ?? delta.removed.first, filter.includes(id) else { return }
        let changed = store.apply(delta)
        if store.syncState == .synchronized {
            DBoardPerformance.end("OperationalBootstrap", bootstrapSignpost); bootstrapSignpost = nil
        }
        prune()
        if changed { filter.recordApplied(count: store.count) }
        if scopeSource == nil { catalog.applyStateDelta(delta, currentEntities: store.entitiesByID) }
    }

    private func prune() {
        // Keep last-known values while a reconnect is still discovering fresh groups.
        guard scopeSource != nil, store.syncState != .synchronizing, let scope = filter.resolvedScope else { return }
        let revision = filter.selectionRevision
        guard prunedRevision != revision else { return }
        store.discardEntities { !scope.contains($0) }
        prunedRevision = revision
        filter.recordOperationalCount(store.count)
    }
    private func isActive(_ session: UUID) -> Bool { activeSession == session && !Task.isCancelled }
    private static func isUnsupported(_ error: Error) -> Bool {
        guard case let HARouterError.rejected(message) = error else { return false }
        let text = message.lowercased()
        guard !text.contains("unauthor"), !text.contains("permission"), !text.contains("forbidden") else { return false }
        return text.contains("unknown command") || text.contains("unknown_command") || text.contains("unsupported")
            || text.contains("not supported") || text.contains("extra keys") || text.contains("unknown field")
    }
}
