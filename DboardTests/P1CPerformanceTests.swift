import Foundation
import Observation
import Synchronization
import Testing
@testable import Dboard

@MainActor
struct P1CPerformanceTests {
    @Test func identicalActivityFramesAndFreshnessChangesDoNotPublishItems() {
        let store = ActivityCenterStore()
        let item = UpdateEntityActivityAdapter.activities(from: [HAEntity(entityID: "update.core", state: "on", attributes: [:])])
        store.replaceSnapshot(item, from: .updates)
        let changed = Mutex(false)
        withObservationTracking { _ = store.items } onChange: { changed.withLock { $0 = true } }
        for _ in 0..<100 {
            store.replaceSnapshot(item, from: .updates)
            store.setSourceState(.stale, for: .updates)
            store.setSourceState(.available, for: .updates)
        }
        #expect(!changed.withLock { $0 })
        #expect(store.items == item)
    }

    @Test func domainInventoryAndEntitiesIgnoreUnrelatedTicksAndTrackRemoval() {
        let store = HAEntityStore()
        store.replace(with: [.init(entityID: "calendar.a", state: "on", attributes: [:]),
                             .init(entityID: "sensor.other", state: "0", attributes: [:])])
        let changed = Mutex(false)
        withObservationTracking { _ = store.entities(in: "calendar") } onChange: { changed.withLock { $0 = true } }
        for index in 1...1000 { store.apply(.init(changed: ["sensor.other": .init(state: "\(index)")])) }
        #expect(!changed.withLock { $0 })
        store.apply(.init(removed: ["calendar.a"]))
        #expect(changed.withLock { $0 })
        #expect(store.entityIDs(in: "calendar").isEmpty)
    }

    @Test func sharedCalendarRequestsRequireExactSessionSourceAndWindow() async throws {
        let client = P1CCalendarConnection()
        client.hold = true
        let pool = HACalendarSubscriptionPool(connection: client)
        let start = Date(timeIntervalSince1970: 1_000), end = Date(timeIntervalSince1970: 2_000)
        let firstFrames = P1CCounter(), secondFrames = P1CCounter()
        let one = Task { try await pool.subscribe(source: "calendar.a", start: start, end: end) { _ in { firstFrames.value += 1 } } }
        let two = Task { try await pool.subscribe(source: "calendar.a", start: start, end: end) { _ in { secondFrames.value += 1 } } }
        try await eventually { client.acks.count == 1 }
        #expect(client.calendarRequests == 1)
        client.emitCalendar(id: 1)
        #expect(firstFrames.value == 1 && secondFrames.value == 1)
        client.ack(1)
        let (first, second) = try await (one.value, two.value)
        #expect(firstFrames.value == 1 && secondFrames.value == 1) // No duplicate replay.
        client.hold = false
        let other = try await pool.subscribe(source: "calendar.a", start: start, end: end.addingTimeInterval(1)) { _ in {} }
        let another = try await pool.subscribe(source: "calendar.b", start: start, end: end) { _ in {} }
        #expect(client.calendarRequests == 3)
        pool.release(first)
        for _ in 0..<10 { await Task.yield() }
        #expect(!client.unsubscribed.contains(1))
        pool.release(second)
        try await eventually { client.unsubscribed.contains(1) }
        pool.release(other); pool.release(another)
    }

    @Test func cancelledOpeningClosesLateAckAndRejectsOldCallbacks() async throws {
        let client = P1CCalendarConnection()
        client.hold = true
        let pool = HACalendarSubscriptionPool(connection: client)
        let frames = P1CCounter()
        let task = Task { try await pool.subscribe(source: "calendar.a", start: .distantPast, end: .distantFuture) { _ in { frames.value += 1 } } }
        try await eventually { client.acks[1] != nil }
        task.cancel()
        for _ in 0..<20 { await Task.yield() }
        client.emitCalendar(id: 1)
        #expect(frames.value == 0)
        client.ack(1)
        _ = await task.result
        try await eventually { client.unsubscribed.contains(1) }
        client.hold = false
        let lease = try await pool.subscribe(source: "calendar.a", start: .distantPast, end: .distantFuture) { _ in { frames.value += 1 } }
        client.emitCalendar(id: 1)
        #expect(frames.value == 0)
        client.emitCalendar(id: 2)
        #expect(frames.value == 1)
        client.activeSessionID = UUID()
        client.emitCalendar(id: 2, title: "obsolete")
        #expect(frames.value == 1)
        pool.release(lease)
    }

    @Test func activitiesReserveOpeningsAndOnlyReplaceChangedSource() async throws {
        let client = P1CCalendarConnection()
        client.hold = true
        let entities = HAEntityStore()
        entities.replace(with: [.init(entityID: "calendar.a", state: "on", attributes: [:]),
                                .init(entityID: "calendar.b", state: "on", attributes: [:])])
        let activities = ActivityCenterStore()
        let coordinator = HomeAssistantActivityCoordinator(client: client, entityStore: entities, activityStore: activities)
        coordinator.start()
        try await eventually { client.calendarRequests == 2 }
        for _ in 0..<100 { coordinator.refreshForForeground() }
        #expect(client.calendarRequests == 2)
        let a = try #require(client.sourceIDs["calendar.a"]), b = try #require(client.sourceIDs["calendar.b"])
        client.emitCalendar(id: a); client.emitCalendar(id: b)
        client.ack(a); client.ack(b)
        try await eventually { activities.items.filter { $0.category == .agenda }.count == 2 }
        entities.apply(.init(removed: ["calendar.a"]))
        try await eventually { activities.items.filter { $0.category == .agenda }.count == 1 }
        #expect(client.sourceIDs["calendar.b"] == b)
        #expect(client.calendarRequests == 2)
        client.emitCalendar(id: a, title: "late")
        #expect(!activities.items.contains { $0.title == "late" })
        client.disconnect()
    }

    @Test func foregroundIsSharedAndBackgroundIsABarrier() async throws {
        let lifecycle = AppForegroundCoordinator()
        let foregroundGate = P1CGate(), shutdownGate = P1CGate()
        var foregroundCount = 0, lateConnections = 0, shutdownStarted = false, nextStarted = false
        let first = Task { await lifecycle.run {
            foregroundCount += 1
            await foregroundGate.wait()
            if !Task.isCancelled { lateConnections += 1 }
        } }
        try await eventually { foregroundCount == 1 }
        let duplicate = Task { await lifecycle.run { foregroundCount += 1 } }
        for _ in 0..<20 { await Task.yield() }
        #expect(foregroundCount == 1)
        let background = Task { await lifecycle.suspend { shutdownStarted = true; await shutdownGate.wait() } }
        try await eventually { shutdownStarted }
        let next = Task { await lifecycle.run { nextStarted = true } }
        for _ in 0..<20 { await Task.yield() }
        #expect(!nextStarted)
        foregroundGate.open()
        await first.value; await duplicate.value
        #expect(lateConnections == 0)
        shutdownGate.open()
        await background.value; await next.value
        #expect(nextStarted)
    }

    @Test func compatibleHomeAndActivityConsumersShareTransportWithoutSharingDateSemantics() async throws {
        let connection = P1CCalendarConnection()
        connection.hold = true
        let pool = HACalendarSubscriptionPool(connection: connection), entities = HAEntityStore()
        entities.replace(with: [.init(entityID: "calendar.a", state: "on", attributes: [:])])
        let activities = ActivityCenterStore()
        let coordinator = HomeAssistantActivityCoordinator(client: connection, entityStore: entities,
            activityStore: activities, calendarPool: pool)
        var calendar = Calendar.current
        let now = Date()
        calendar.firstWeekday = calendar.component(.weekday, from: now)
        let home = CalendarStore(entities: entities, connection: connection, calendarPool: pool)
        try home.select(date: now, mode: .week, calendar: calendar)
        let expected = HomeAssistantActivityCoordinator.calendarInterval(now: now)
        #expect(home.period?.start == expected.start && home.period?.end == expected.end)
        home.setActive(visible: true, foreground: true)
        coordinator.start()
        try await eventually { connection.acks.count == 1 }
        for _ in 0..<30 { await Task.yield() }
        #expect(connection.calendarRequests == 1)
        let id = try #require(connection.sourceIDs["calendar.a"])
        let formatter = ISO8601DateFormatter()
        connection.handlers[id]?(.object(["events": .array([.object([
            "summary": .string("Shared"), "uid": .string("shared"),
            "start": .string(formatter.string(from: now.addingTimeInterval(3600))),
            "end": .string(formatter.string(from: now.addingTimeInterval(7200)))
        ])])]))
        connection.ack(id)
        try await eventually { home.events.count == 1 && activities.items.contains { $0.title == "Shared" } }
        #expect(connection.calendarRequests == 1)
        home.setActive(visible: false, foreground: true)
        connection.disconnect()
    }

    @Test func poolBoundsConcurrentOpeningsAcrossConsumers() async throws {
        let connection = P1CCalendarConnection()
        connection.hold = true
        let pool = HACalendarSubscriptionPool(connection: connection)
        let tasks = (0..<10).map { index in
            Task { try await pool.subscribe(source: "calendar.\(index)", start: .distantPast, end: .distantFuture) { _ in {} } }
        }
        try await eventually { connection.acks.count == 2 }
        #expect(connection.calendarRequests == 2)
        connection.hold = false
        for id in Array(connection.acks.keys) { connection.ack(id) }
        for task in tasks { pool.release(try await task.value) }
        #expect(connection.calendarRequests == 10)
    }

    @Test func projectionPreservesLargeDSTDayAndCivilAllDayEvents() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Paris"))
        let date = try #require(HAISO8601.date(.string("2026-03-29T12:00:00Z")))
        let period = try CalendarPeriod(containing: date, mode: .day, calendar: calendar)
        #expect(period.end.timeIntervalSince(period.start) == 23 * 3600)
        var events = (0..<1000).map { index in
            CalendarEvent(sourceID: "calendar.a", uid: "\(index)", recurrenceID: nil, title: "Event \(index)",
                start: .instant(period.start.addingTimeInterval(Double(index * 60))),
                end: .instant(period.start.addingTimeInterval(Double(index * 60 + 30))), description: nil, location: nil)
        }
        events.append(CalendarEvent(sourceID: "calendar.a", uid: "civil", recurrenceID: nil, title: "All day",
            start: .day(try #require(CalendarCivilDate(iso: "2026-03-29"))),
            end: .day(try #require(CalendarCivilDate(iso: "2026-03-30"))), description: nil, location: nil))
        let source = HACalendarSource(entityID: "calendar.a", name: "A", availability: .available)
        let snapshot = CalendarSourceSnapshot(source: source, events: events, state: .available, receivedAt: date, isStale: false)
        let projection = try await CalendarProjectionPreparation().prepare([source.id: snapshot], period: period, calendar: calendar)
        #expect(projection.events.count == 1001)
        #expect(projection.days[period.start] == CalendarEventPresentation.dayEvents(date, from: events, calendar: calendar))
        #expect(projection.days[period.start]?.first?.uid == "civil")
    }

    @Test func lateCancelledForegroundCompletionCannotClearNewOperation() async throws {
        let lifecycle = AppForegroundCoordinator(), oldGate = P1CGate(), newGate = P1CGate()
        var oldStarted = false, newStarted = false, duplicateStarted = false
        let old = Task { await lifecycle.run { oldStarted = true; await oldGate.wait() } }
        try await eventually { oldStarted }
        await lifecycle.suspend { }
        let new = Task { await lifecycle.run { newStarted = true; await newGate.wait() } }
        try await eventually { newStarted }
        oldGate.open(); await old.value
        let duplicate = Task { await lifecycle.run { duplicateStarted = true } }
        for _ in 0..<30 { await Task.yield() }
        #expect(!duplicateStarted)
        newGate.open(); await new.value; await duplicate.value
    }

    @Test func connectionDoesNotAwaitNotificationAuthorization() async throws {
        let lifecycle = AppForegroundCoordinator(), authorizationGate = P1CGate()
        var connected = false, authorizationStarted = false
        let task = Task { await lifecycle.run(connection: { connected = true }, authorization: {
            authorizationStarted = true
            await authorizationGate.wait()
        }) }
        try await eventually { authorizationStarted && connected }
        authorizationGate.open()
        await task.value
    }

    @Test func diagnosticsAreOffByDefault() {
        #expect(!DBoardPerformance.enabled)
        #expect(DBoardPerformance.begin("DisabledTest") == nil)
        DBoardPerformance.event("DisabledTest")
    }

    private func eventually(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw P1CFailure.timeout
    }
}

private enum P1CFailure: Error { case timeout }
@MainActor private final class P1CGate {
    var waiter: CheckedContinuation<Void, Never>?
    func wait() async { await withCheckedContinuation { waiter = $0 } }
    func open() { waiter?.resume(); waiter = nil }
}

@MainActor
private final class P1CCalendarConnection: HAEntityCommanding {
    var activeSessionID: UUID? = UUID()
    var hold = false
    var calendarRequests = 0
    var acks: [Int: CheckedContinuation<Void, Never>] = [:]
    var handlers: [Int: WebSocketMessageRouter.EventHandler] = [:]
    var sourceIDs: [String: Int] = [:]
    var unsubscribed: [Int] = []
    var sessions: [AsyncStream<HAWebSocketSessionEvent>.Continuation] = []
    var nextID = 0
    func sessionEvents() -> AsyncStream<HAWebSocketSessionEvent> {
        AsyncStream { continuation in
            sessions.append(continuation)
            if let activeSessionID { continuation.yield(.authenticated(activeSessionID)) }
        }
    }
    func subscribe(type: String, payload: [String: JSONValue], timeout: Duration,
                   eventHandler: @escaping WebSocketMessageRouter.EventHandler) async throws -> HACommandResponse {
        guard type == "calendar/event/subscribe" else {
            return .init(id: 10000, success: true, result: nil, errorCode: nil, errorMessage: nil)
        }
        nextID += 1; calendarRequests += 1
        let id = nextID
        handlers[id] = eventHandler
        sourceIDs[payload["entity_id"]?.stringValue ?? ""] = id
        if hold { await withCheckedContinuation { acks[id] = $0 } }
        return .init(id: id, success: true, result: nil, errorCode: nil, errorMessage: nil)
    }
    func sendCommand(type: String, payload: [String: JSONValue], timeout: Duration) async throws -> HACommandResponse {
        throw HARouterError.rejected("Unexpected command")
    }
    func unsubscribe(subscriptionID: Int, timeout: Duration) async throws { unsubscribed.append(subscriptionID) }
    func ack(_ id: Int) { acks.removeValue(forKey: id)?.resume() }
    func emitCalendar(id: Int, title: String = "Event") {
        handlers[id]?(.object(["events": .array([.object([
            "summary": .string(title), "uid": .string("id"),
            "start": .string("2026-11-03T09:00:00Z"), "end": .string("2026-11-03T10:00:00Z")
        ])])]))
    }
    func disconnect() {
        let old = activeSessionID; activeSessionID = nil
        if let old { for session in sessions { session.yield(.disconnected(old)) } }
    }
}

@MainActor private final class P1CCounter { var value = 0 }
