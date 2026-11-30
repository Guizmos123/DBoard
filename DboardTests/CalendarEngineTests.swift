import Foundation
import Testing
@testable import Dboard

@MainActor
struct CalendarEngineTests {
    private func calendar(_ zone: String = "Europe/Paris") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }
    private func date(_ text: String) -> Date { HAISO8601.date(.string(text))! }
    private func row(_ start: String, _ end: String, uid: String? = nil) -> JSONValue {
        var object: [String: JSONValue] = ["summary": .string("Rendez-vous"), "start": .string(start), "end": .string(end)]
        if let uid { object["uid"] = .string(uid) }
        return .object(object)
    }
    private func decode(_ rows: [JSONValue], source: String = "calendar.fixture") throws -> [CalendarEvent] {
        try CalendarEventDecoder.decode(.array(rows), sourceID: source)
    }
    private func entity(_ id: String, state: String = "off") -> HAEntity {
        HAEntity(entityID: id, state: state, attributes: ["friendly_name": .string(id)], lastChanged: nil, lastUpdated: nil)
    }
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 {
            if condition() { return }
            await Task.yield()
        }
        #expect(condition())
    }
    private func settleReload() async throws { try await Task.sleep(for: .milliseconds(350)) }

    @Test func timedEventPreservesOffsetsAndDetails() throws {
        let payload: JSONValue = .object([
            "summary": .string("Consultation"), "start": .object(["dateTime": .string("2026-11-03T09:00:00+01:00")]),
            "end": .string("2026-11-03T09:30:00+01:00"), "uid": .string("appointment"),
            "recurrence_id": .string("occurrence"), "description": .string("Notes"), "location": .string("Paris")
        ])
        let event = try #require(decode([payload]).first)
        #expect(event.start == .instant(date("2026-11-03T08:00:00Z")))
        #expect(!event.isAllDay)
        #expect(event.uid == "appointment" && event.recurrenceID == "occurrence")
        #expect(event.description == "Notes" && event.location == "Paris")
    }

    @Test func allDayAndMultidayUseExclusiveCivilEnd() throws {
        let event = try #require(decode([row("2026-12-31", "2027-01-02")]).first)
        #expect(event.isAllDay)
        for day in ["2026-12-31T12:00:00Z", "2027-01-01T12:00:00Z"] {
            #expect(event.overlaps(try CalendarPeriod(containing: date(day), mode: .day, calendar: calendar())))
        }
        #expect(!event.overlaps(try CalendarPeriod(containing: date("2027-01-02T12:00:00Z"), mode: .day, calendar: calendar())))
        let single = try #require(decode([row("2026-11-03", "2026-11-04")]).first)
        #expect(single.isAllDay)
        #expect(!single.overlaps(try CalendarPeriod(containing: date("2026-11-04T12:00:00Z"), mode: .day, calendar: calendar())))
    }

    @Test func timedMultidayOverlapAndExclusiveBoundary() throws {
        let event = try #require(decode([row("2026-11-03T22:00:00Z", "2026-11-04T23:00:00Z")]).first)
        #expect(event.overlaps(try CalendarPeriod(containing: date("2026-11-04T12:00:00Z"), mode: .day, calendar: calendar())))
        #expect(!event.overlaps(try CalendarPeriod(containing: date("2026-11-05T12:00:00Z"), mode: .day, calendar: calendar())))
    }

    @Test func daylightSavingDaysAreNotFixedDurations() throws {
        let spring = try CalendarPeriod(containing: date("2026-03-29T12:00:00Z"), mode: .day, calendar: calendar())
        let autumn = try CalendarPeriod(containing: date("2026-10-25T12:00:00Z"), mode: .day, calendar: calendar())
        #expect(spring.end.timeIntervalSince(spring.start) == 23 * 3600)
        #expect(autumn.end.timeIntervalSince(autumn.start) == 25 * 3600)
        let day = try #require(decode([row("2026-03-29", "2026-03-30")]).first)
        #expect(day.overlaps(spring))
    }

    @Test func periodsCrossMonthYearAndRespectSixWeekLimit() throws {
        let january = try CalendarPeriod(containing: date("2027-01-01T12:00:00Z"), mode: .month, calendar: calendar())
        #expect(calendar().component(.year, from: january.start) == 2026)
        #expect(calendar().component(.weekday, from: january.start) == 2)
        #expect((calendar().dateComponents([.day], from: january.start, to: january.end).day ?? 99) <= 42)
        let week = try CalendarPeriod(containing: date("2027-01-01T12:00:00Z"), mode: .week, calendar: calendar())
        #expect(calendar().component(.year, from: week.start) == 2026)
        #expect(january.covers(week))
        let otherZone = try CalendarPeriod(containing: date("2027-01-01T12:00:00Z"), mode: .week, calendar: calendar("UTC"))
        #expect(!january.covers(otherZone))
    }

    @Test func deduplicationKeepsSourcesOccurrencesAndOverlaps() throws {
        let first = row("2026-11-03T09:00:00Z", "2026-11-03T10:00:00Z", uid: "series")
        let occurrence = row("2026-11-04T09:00:00Z", "2026-11-04T10:00:00Z", uid: "series")
        let events = try decode([first, first, occurrence])
        #expect(events.count == 2)
        let other = try decode([first], source: "calendar.other")
        #expect(Set((events + other).map(\.id)).count == 3)
        let overlap = row("2026-11-03T09:30:00Z", "2026-11-03T11:00:00Z", uid: "another")
        #expect(try decode([first, overlap]).count == 2)
    }

    @Test func invalidDateAndMixedTemporalTypesAreRejected() {
        #expect(CalendarCivilDate(iso: "2026-02-30") == nil)
        #expect(throws: CalendarEngineError.invalidPayload) {
            try decode([row("2026-11-03", "2026-11-04T10:00:00Z")])
        }
    }

    @Test func unsupportedFallbackUsesExistingServiceResponse() async throws {
        let connection = CalendarConnectionFixture()
        connection.rejectSubscription = true
        connection.fallbackEvents = .array([row("2026-11-03", "2026-11-04")])
        let client = HACalendarClient(connection: connection)
        let period = try CalendarPeriod(containing: date("2026-11-03T12:00:00Z"), mode: .day, calendar: calendar())
        var received: [CalendarEvent] = []
        for try await events in client.events(sourceID: "calendar.fixture", period: period) { received = events }
        #expect(received.count == 1)
        #expect(connection.servicePayload?["return_response"] == .bool(true))
        #expect(connection.servicePayload?["service"] == .string("get_events"))
        #expect(!HACalendarClient.isUnsupported(HARouterError.rejected("Unauthorized")))
        #expect(!HACalendarClient.isUnsupported(HARouterError.timeout))
    }

    @Test func initialConcurrencyIsLimitedUntilFirstEvents() async throws {
        let connection = CalendarConnectionFixture()
        let client = HACalendarClient(connection: connection)
        let period = try CalendarPeriod(containing: date("2026-11-03T12:00:00Z"), mode: .day, calendar: calendar())
        let tasks = (0..<4).map { index in
            Task { @MainActor in
                for try await _ in client.events(sourceID: "calendar.fixture_\(index)", period: period) { }
            }
        }
        await waitUntil { connection.handlers.count == 2 }
        #expect(connection.handlers.count == 2)
        connection.emit(id: 1, values: .array([]))
        await waitUntil { connection.handlers.count == 3 }
        for task in tasks { task.cancel() }
        for task in tasks { _ = await task.result }
        await waitUntil { connection.unsubscribed.count == connection.handlers.count }
    }

    @Test func unavailableAndPartialFailureDoNotHideHealthyCalendar() async throws {
        let entities = HAEntityStore()
        entities.replace(with: [entity("calendar.good"), entity("calendar.bad"), entity("calendar.offline", state: "unavailable")])
        let connection = CalendarConnectionFixture()
        let store = CalendarStore(entities: entities, connection: connection)
        try store.select(date: date("2026-11-03T12:00:00Z"), mode: .day, calendar: calendar())
        store.setActive(visible: true, foreground: true)
        defer { store.setActive(visible: false, foreground: true) }
        try await settleReload()
        await waitUntil { connection.handlers.count == 2 }
        let goodID = try #require(connection.idsBySource["calendar.good"])
        let badID = try #require(connection.idsBySource["calendar.bad"])
        connection.emit(id: goodID, values: .array([row("2026-11-03", "2026-11-04")]))
        connection.emit(id: badID, values: .null)
        await waitUntil { store.snapshots["calendar.bad"]?.isStale == true }
        #expect(store.snapshots["calendar.offline"]?.state == .unavailable)
        #expect(connection.idsBySource["calendar.offline"] == nil)
        #expect(store.events.count == 1)
        #expect(store.snapshots["calendar.good"]?.state == .available)
    }

    @Test func obsoletePeriodAndSessionResponsesAreIgnored() async throws {
        let entities = HAEntityStore()
        entities.replace(with: [entity("calendar.fixture")])
        let connection = CalendarConnectionFixture()
        let store = CalendarStore(entities: entities, connection: connection)
        try store.select(date: date("2026-11-03T12:00:00Z"), mode: .day, calendar: calendar())
        store.setActive(visible: true, foreground: true)
        defer { store.setActive(visible: false, foreground: true) }
        try await settleReload()
        await waitUntil { connection.handlers.count == 1 }
        let obsolete = try #require(connection.handlers[1])
        try store.select(date: date("2026-11-05T12:00:00Z"), mode: .day, calendar: calendar())
        obsolete(.object(["events": .array([row("2026-11-03", "2026-11-04")])]))
        #expect(store.events.isEmpty)
        try await settleReload()
        await waitUntil { connection.handlers.count == 2 }
        connection.emit(id: 2, values: .array([row("2026-11-05", "2026-11-06")]))
        await waitUntil { store.events.count == 1 }
        connection.disconnect()
        await waitUntil { store.snapshots["calendar.fixture"]?.state == .stale }
        connection.authenticate()
        await waitUntil { store.events.isEmpty }
        obsolete(.object(["events": .array([row("2026-11-03", "2026-11-04")])]))
        #expect(store.events.isEmpty)
    }

    @Test func coveringActiveWindowIsReusedAndTimezoneChangeInvalidatesIt() async throws {
        let entities = HAEntityStore()
        entities.replace(with: [entity("calendar.fixture")])
        let connection = CalendarConnectionFixture()
        let store = CalendarStore(entities: entities, connection: connection)
        let selected = date("2026-11-03T12:00:00Z")
        try store.select(date: selected, mode: .month, calendar: calendar())
        store.setActive(visible: true, foreground: true)
        defer { store.setActive(visible: false, foreground: true) }
        try await settleReload()
        await waitUntil { connection.handlers.count == 1 }
        connection.emit(id: 1, values: .array([row("2026-11-03", "2026-11-04")]))
        await waitUntil { store.events.count == 1 }
        try store.select(date: selected, mode: .day, calendar: calendar())
        try await settleReload()
        #expect(connection.handlers.count == 1)
        #expect(store.events.count == 1)
        try store.select(date: selected, mode: .week, calendar: calendar())
        try await settleReload()
        #expect(connection.handlers.count == 1)
        try store.select(date: selected, mode: .day, calendar: calendar("UTC"))
        #expect(store.events.isEmpty)
        try await settleReload()
        await waitUntil { connection.handlers.count == 2 }
    }

    @Test func cancellationBeforeAcknowledgementStillUnsubscribes() async throws {
        let connection = CalendarConnectionFixture()
        connection.holdAcknowledgements = true
        let client = HACalendarClient(connection: connection)
        let period = try CalendarPeriod(containing: date("2026-11-03T12:00:00Z"), mode: .day, calendar: calendar())
        let task = Task { @MainActor in
            for try await _ in client.events(sourceID: "calendar.fixture", period: period) { }
        }
        await waitUntil { connection.acknowledgements[1] != nil }
        task.cancel()
        _ = await task.result
        connection.acknowledge(1)
        await waitUntil { connection.unsubscribed.contains(1) }
    }

    @Test func changingOneCalendarRetainsOtherSubscriptionSnapshotAndProjection() async throws {
        let entities = HAEntityStore()
        entities.replace(with: [entity("calendar.a"), entity("calendar.b")])
        let connection = CalendarConnectionFixture()
        let store = CalendarStore(entities: entities, connection: connection)
        try store.select(date: date("2026-11-03T12:00:00Z"), mode: .day, calendar: calendar())
        store.setActive(visible: true, foreground: true)
        defer { store.setActive(visible: false, foreground: true) }
        try await settleReload()
        await waitUntil { connection.handlers.count == 2 }
        let a = try #require(connection.idsBySource["calendar.a"]), b = try #require(connection.idsBySource["calendar.b"])
        connection.emit(id: a, values: .array([row("2026-11-03", "2026-11-04", uid: "a")]))
        connection.emit(id: b, values: .array([row("2026-11-03", "2026-11-04", uid: "b")]))
        await waitUntil { store.events.count == 2 }
        let previous = store.snapshots["calendar.b"]
        entities.apply(.init(changed: ["calendar.a": .init(state: "on")]))
        await waitUntil { connection.idsBySource["calendar.a"] != a }
        #expect(connection.idsBySource["calendar.b"] == b)
        #expect(store.snapshots["calendar.b"] == previous)
        #expect(store.events(on: date("2026-11-03T12:00:00Z"), calendar: calendar()).contains { $0.sourceID == "calendar.b" })
        #expect(!connection.unsubscribed.contains(b))
    }

    @Test func concurrentCompatibleFallbackRequestsShareOneServiceCall() async throws {
        let connection = CalendarConnectionFixture()
        connection.holdService = true
        let pool = HACalendarSubscriptionPool(connection: connection)
        let start = date("2026-11-03T00:00:00Z"), end = date("2026-11-04T00:00:00Z")
        let one = Task { try await pool.subscribe(source: "calendar.a", start: start, end: end, fallback: true) { _ in {} } }
        let two = Task { try await pool.subscribe(source: "calendar.a", start: start, end: end, fallback: true) { _ in {} } }
        await waitUntil { connection.serviceWaiter != nil }
        #expect(connection.serviceCalls == 1)
        connection.serviceWaiter?.resume(); connection.serviceWaiter = nil
        let (first, second) = try await (one.value, two.value)
        pool.release(first); pool.release(second)
        #expect(connection.serviceCalls == 1)
        #expect(connection.unsubscribed.isEmpty) // A command ID is never an event subscription.
    }

    @Test func noSourcesAndInactiveOwnerPerformNoRequests() async throws {
        let entities = HAEntityStore()
        entities.replace(with: [])
        let connection = CalendarConnectionFixture()
        let store = CalendarStore(entities: entities, connection: connection)
        try store.select(date: date("2026-11-03T12:00:00Z"), mode: .month, calendar: calendar())
        #expect(connection.handlers.isEmpty)
        store.setActive(visible: true, foreground: false)
        #expect(connection.handlers.isEmpty)
        store.setActive(visible: true, foreground: true)
        defer { store.setActive(visible: false, foreground: true) }
        try await settleReload()
        #expect(store.sources.isEmpty && connection.handlers.isEmpty)
    }
}

@MainActor
private final class CalendarConnectionFixture: HAEntityCommanding {
    var activeSessionID: UUID? = UUID()
    var handlers: [Int: WebSocketMessageRouter.EventHandler] = [:]
    var idsBySource: [String: Int] = [:]
    var unsubscribed: [Int] = []
    var holdAcknowledgements = false
    var acknowledgements: [Int: CheckedContinuation<Void, Never>] = [:]
    var rejectSubscription = false
    var holdService = false
    var serviceCalls = 0
    var serviceWaiter: CheckedContinuation<Void, Never>?
    var fallbackEvents: JSONValue = .array([])
    var servicePayload: [String: JSONValue]?
    private var nextID = 0
    private var sessionContinuation: AsyncStream<HAWebSocketSessionEvent>.Continuation?

    func sessionEvents() -> AsyncStream<HAWebSocketSessionEvent> {
        let (stream, continuation) = AsyncStream<HAWebSocketSessionEvent>.makeStream()
        sessionContinuation = continuation
        if let activeSessionID { continuation.yield(.authenticated(activeSessionID)) }
        return stream
    }
    func subscribe(type: String, payload: [String: JSONValue], timeout: Duration,
                   eventHandler: @escaping WebSocketMessageRouter.EventHandler) async throws -> HACommandResponse {
        if rejectSubscription { throw HARouterError.rejected("Unknown command.") }
        nextID += 1
        let id = nextID
        handlers[id] = eventHandler
        if let source = payload["entity_id"]?.stringValue { idsBySource[source] = id }
        if holdAcknowledgements {
            await withCheckedContinuation { acknowledgements[id] = $0 }
        }
        return HACommandResponse(id: id, success: true, result: nil, errorCode: nil, errorMessage: nil)
    }
    func sendCommand(type: String, payload: [String: JSONValue], timeout: Duration) async throws -> HACommandResponse {
        serviceCalls += 1
        if holdService { await withCheckedContinuation { serviceWaiter = $0 } }
        servicePayload = payload
        let source = payload["target"]?.objectValue?["entity_id"]?.stringValue ?? ""
        return HACommandResponse(id: 100, success: true,
            result: .object(["response": .object([source: .object(["events": fallbackEvents])])]), errorCode: nil, errorMessage: nil)
    }
    func unsubscribe(subscriptionID: Int, timeout: Duration) async throws { unsubscribed.append(subscriptionID) }
    func acknowledge(_ id: Int) { acknowledgements.removeValue(forKey: id)?.resume() }
    func emit(id: Int, values: JSONValue) { handlers[id]?(.object(["events": values])) }
    func disconnect() {
        guard let id = activeSessionID else { return }
        activeSessionID = nil
        sessionContinuation?.yield(.disconnected(id))
    }
    func authenticate() {
        let id = UUID()
        activeSessionID = id
        sessionContinuation?.yield(.authenticated(id))
    }
}
