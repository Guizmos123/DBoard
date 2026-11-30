import Foundation
import Observation

/// No work starts until setActive is called by a visible foreground owner.
@MainActor
@Observable
final class CalendarStore {
    private(set) var sources: [HACalendarSource] = []
    private(set) var snapshots: [String: CalendarSourceSnapshot] = [:]
    private(set) var period: CalendarPeriod?
    private(set) var events: [CalendarEvent] = []
    private var days: [Date: [CalendarEvent]] = [:]
    @ObservationIgnored private var selectedCalendar = Calendar.current
    @ObservationIgnored private let projector = CalendarProjectionPreparation()
    @ObservationIgnored private var projectionTask: Task<Void, Never>?
    @ObservationIgnored private var projectionRevision = 0
    @ObservationIgnored private var projectionWorker = UUID()
    @ObservationIgnored private var pendingSnapshots: [String: CalendarSourceSnapshot] = [:]
    @ObservationIgnored private var observedEntities: [String: HAEntity] = [:]
    @ObservationIgnored private var observedSyncState: HAEntitySyncState?
    @ObservationIgnored private var sourceTickets: [String: UUID] = [:]

    @ObservationIgnored private let entities: HAEntityStore
    @ObservationIgnored private let connection: any HAEntityCommanding
    @ObservationIgnored private let client: HACalendarClient
    @ObservationIgnored private var diagnosticPage: DashboardPageKind?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var activeOwners: Set<UUID> = []
    @ObservationIgnored private var observing = false
    @ObservationIgnored private var session: UUID?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var sessionTask: Task<Void, Never>?
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var loadedPeriod: CalendarPeriod?
    @ObservationIgnored private var cache: [CacheEntry] = []
    private struct CacheEntry {
        let source: HACalendarSource
        let period: CalendarPeriod
        let events: [CalendarEvent]
        let date: Date
    }
    private let cacheLimit = 24

    init(entities: HAEntityStore, connection: any HAEntityCommanding, calendarPool: HACalendarSubscriptionPool? = nil) {
        self.entities = entities
        self.connection = connection
        self.client = HACalendarClient(connection: connection, pool: calendarPool)
    }

    /// Multiple visible entry points share one synchronization lifecycle.
    func setActive(visible: Bool, foreground: Bool, owner: UUID, diagnosticPage: DashboardPageKind? = nil) {
        if visible && foreground { self.diagnosticPage = diagnosticPage }
        if visible && foreground { activeOwners.insert(owner) }
        else { activeOwners.remove(owner) }
        setActive(visible: !activeOwners.isEmpty, foreground: true)
    }

    /// The owner supplies its chosen calendar/timezone; no implicit HA timezone is invented.
    func setActive(visible: Bool, foreground: Bool) {
        let newValue = visible && foreground
        guard active != newValue else { return }
        active = newValue
        if active {
            if !observing { observing = true; observeEntities() }
            sessionTask = Task { [weak self, connection] in
                for await event in connection.sessionEvents() {
                    guard !Task.isCancelled, let self else { return }
                    self.handle(event)
                }
            }
            discover()
            reload()
        } else {
            sessionTask?.cancel(); sessionTask = nil
            cancelLoads()
            markStale()
        }
    }

    func select(date: Date, mode: CalendarDisplayMode, calendar: Calendar) throws {
        let requested = try CalendarPeriod(containing: date, mode: mode, calendar: calendar)
        guard requested != period else { return }
        let zoneChanged = period?.timeZone != requested.timeZone
        let canKeepWindow = active && session == connection.activeSessionID
            && entities.syncState == .synchronized && loadedPeriod?.covers(requested) == true
            && sources.allSatisfy {
                snapshots[$0.id]?.state == .available || snapshots[$0.id]?.state == .loading
                    || $0.availability != .available
            }
        selectedCalendar = calendar
        period = requested
        scheduleProjection()
        if canKeepWindow { return }
        if zoneChanged { cache.removeAll(); snapshots.removeAll(); pendingSnapshots.removeAll(); events = []; days = [:] }
        reload()
    }

    /// Explicit foreground/manual refresh; never scheduled on a permanent timer.
    func refresh() {
        cache.removeAll()
        reload()
    }

    func events(on date: Date, calendar: Calendar) -> [CalendarEvent] {
        days[calendar.startOfDay(for: date)] ?? []
    }

    private func observeEntities() {
        withObservationTracking {
            _ = entities.calendarRevision
            _ = entities.syncState
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.active {
                    let changed = self.discover()
                    let sync = self.entities.syncState
                    if self.observedSyncState != sync {
                        self.observedSyncState = sync
                        self.reload()
                    } else if !changed.isEmpty {
                        self.cache.removeAll { changed.contains($0.source.id) }
                        self.reload(only: changed)
                    }
                }
                self.observeEntities()
            }
        }
        observedSyncState = entities.syncState
    }

    @discardableResult
    private func discover() -> Set<String> {
        let current = Dictionary(uniqueKeysWithValues: entities.entities(in: "calendar").map { ($0.entityID, $0) })
        let changed = Set(current.keys).union(observedEntities.keys).filter { current[$0] != observedEntities[$0] }
        observedEntities = current
        let discovered = current.values.map {
            HACalendarSource(entityID: $0.entityID, name: $0.friendlyName ?? $0.entityID, availability: $0.availability)
        }.sorted { $0.entityID < $1.entityID }
        if discovered != sources {
            sources = discovered
            let ids = Set(discovered.map(\.id))
            for id in Array(tasks.keys) where !ids.contains(id) {
                tasks.removeValue(forKey: id)?.cancel(); sourceTickets.removeValue(forKey: id)
            }
            pendingSnapshots = pendingSnapshots.filter { ids.contains($0.key) }
            snapshots = snapshots.filter { ids.contains($0.key) }
            scheduleProjection()
        }
        return changed
    }

    private func handle(_ event: HAWebSocketSessionEvent) {
        switch event {
        case let .authenticated(id):
            guard session != id else { return }
            session = id
            cache.removeAll(); snapshots.removeAll(); pendingSnapshots.removeAll(); events = []; days = [:]
            discover(); reload()
        case let .disconnected(id):
            guard session == id else { return }
            session = nil
            cancelLoads(); cache.removeAll(); markStale()
        }
    }

    private func cancelLoads() {
        generation = UUID()
        loadedPeriod = nil
        sourceTickets.removeAll()
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }

    private func markStale() {
        projectionRevision += 1
        projectionTask?.cancel(); projectionTask = nil
        for id in Array(pendingSnapshots.keys) {
            pendingSnapshots[id]?.isStale = true
            pendingSnapshots[id]?.state = .stale
        }
        for id in Array(snapshots.keys) {
            snapshots[id]?.isStale = true
            snapshots[id]?.state = .stale
        }
    }

    private func reload(only ids: Set<String>? = nil) {
        if let ids {
            for id in ids { tasks.removeValue(forKey: id)?.cancel(); sourceTickets.removeValue(forKey: id) }
        } else { cancelLoads() }
        guard active, let period, let currentSession = connection.activeSessionID,
              entities.syncState == .synchronized else { markStale(); return }
        // Session changes while inactive must never reuse another session's cache.
        if session != currentSession {
            cache.removeAll(); snapshots.removeAll(); pendingSnapshots.removeAll(); events = []; days = [:]; session = currentSession
        }
        let ticket = generation
        loadedPeriod = period
        for source in sources where ids == nil || ids!.contains(source.id) {
            let cached = cache.last {
                $0.source == source && $0.period.covers(period) && Date().timeIntervalSince($0.date) < 300
            }
            var snapshot = CalendarSourceSnapshot(source: source)
            if let cached {
                snapshot.events = cached.events
                snapshot.receivedAt = cached.date
            } else if let previous = pendingSnapshots[source.id] {
                snapshot.events = previous.events
                snapshot.receivedAt = previous.receivedAt
            }
            // Cached values render immediately; revalidate once and retain live updates.
            snapshot.isStale = snapshot.receivedAt != nil
            snapshot.state = source.availability == .available ? .loading : .unavailable
            pendingSnapshots[source.id] = snapshot
        }
        scheduleProjection()
        for source in sources where (ids == nil || ids!.contains(source.id)) && source.availability == .available {
            load(source, period: period, ticket: ticket, session: currentSession)
        }
    }

    private func accepts(_ ticket: UUID, session: UUID) -> Bool {
        active && generation == ticket && connection.activeSessionID == session
    }

    private func load(_ source: HACalendarSource, period: CalendarPeriod, ticket: UUID, session: UUID) {
        let sourceTicket = UUID()
        sourceTickets[source.id] = sourceTicket
        let diagnosticPage = diagnosticPage
        tasks[source.id] = Task { [weak self] in
            DBoardPerformance.tabTask(diagnosticPage)
            DBoardPerformance.event("CalendarConsumerTask")
            guard let self, self.accepts(ticket, session: session) else { return }
            do {
                for try await events in self.client.events(sourceID: source.id, period: period) {
                    guard !Task.isCancelled, self.accepts(ticket, session: session), self.sourceTickets[source.id] == sourceTicket else { return }
                    let date = Date()
                    let filtered = events // Decoded, filtered and sorted on the router.
                    let snapshot = CalendarSourceSnapshot(
                        source: source, events: filtered, state: .available, receivedAt: date, isStale: false)
                    let previous = self.pendingSnapshots[source.id]
                    if previous?.events != filtered || previous?.state != .available || previous?.isStale != false {
                        self.pendingSnapshots[source.id] = snapshot
                        self.scheduleProjection()
                    }
                    self.cache.removeAll { $0.source.id == source.id && $0.period == period }
                    if filtered.count <= 10_000 {
                        self.cache.append(CacheEntry(source: source, period: period, events: filtered, date: date))
                    }
                    while self.cache.count > self.cacheLimit || self.cache.reduce(0, { $0 + $1.events.count }) > 10_000 {
                        self.cache.removeFirst()
                    }
                }
            } catch {
                guard !Task.isCancelled, self.accepts(ticket, session: session), self.sourceTickets[source.id] == sourceTicket else { return }
                self.pendingSnapshots[source.id]?.state = .failed((error as? CalendarEngineError) ?? .transport(error.localizedDescription))
                self.pendingSnapshots[source.id]?.isStale = true
                self.scheduleProjection()
            }
        }
    }
    /// One coalescing preparation worker, never a task per calendar frame. The
    /// published snapshot and its projections become visible in the same turn.
    private func scheduleProjection() {
        projectionRevision += 1
        guard projectionTask == nil, period != nil else { return }
        let worker = UUID()
        projectionWorker = worker
        projectionTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.projectionWorker == worker { self.projectionTask = nil } }
            while !Task.isCancelled, let period = self.period {
                let revision = self.projectionRevision
                let values = self.pendingSnapshots
                do {
                    let projection = try await self.projector.prepare(values, period: period, calendar: self.selectedCalendar)
                    guard !Task.isCancelled else { return }
                    guard revision == self.projectionRevision else { continue }
                    if self.snapshots != projection.snapshots { self.snapshots = projection.snapshots }
                    if self.events != projection.events { self.events = projection.events }
                    if self.days != projection.days { self.days = projection.days }
                    return
                } catch { return }
            }
        }
    }

}
