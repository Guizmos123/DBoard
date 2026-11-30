import Foundation
import Testing
@testable import Dboard

@MainActor
struct HomeAssistantActivitySourceTests {
    @Test func persistentNotificationReducerHandlesCurrentAddUpdateRemoveAndDuplicates() throws {
        var reducer = PersistentNotificationReducer()
        let current = try reducer.apply(notificationEvent("current", [
            "door": notification("door", title: "Porte", message: "Ouverte")
        ]))
        #expect(current.count == 1)
        #expect(current[0].title == "Porte")

        _ = try reducer.apply(notificationEvent("added", [
            "door": notification("door", title: "Porte", message: "Toujours ouverte"),
            "water": notification("water", title: nil, message: "Fuite")
        ]))
        let updated = try reducer.apply(notificationEvent("updated", [
            "door": notification("door", title: "Entrée", message: "Ouverte")
        ]))
        #expect(updated.count == 2)
        #expect(updated.first(where: { $0.id == "door" })?.title == "Entrée")

        let remaining = try reducer.apply(notificationEvent("removed", [
            "door": notification("door", title: nil, message: "")
        ]))
        #expect(remaining.map(\.id) == ["water"])
    }

    @Test func unexpectedPersistentNotificationOrderRemainsDeterministic() throws {
        var reducer = PersistentNotificationReducer()
        _ = try reducer.apply(notificationEvent("updated", [
            "later": notification("later", title: nil, message: "Message")
        ]))
        let current = try reducer.apply(notificationEvent("current", [
            "initial": notification("initial", title: "Initiale", message: "Message")
        ]))
        #expect(current.map(\.id) == ["initial"])
    }

    @Test func updateAdapterUsesHAStateAndToleratesMissingAttributes() {
        let entities = [
            entity("update.core", "on", ["friendly_name": .string("Core")]),
            entity("update.off", "off"),
            entity("update.unknown", "unknown"),
            entity("update.unavailable", "unavailable"),
            entity("light.unrelated", "on")
        ]
        let activities = UpdateEntityActivityAdapter.activities(from: entities)
        #expect(activities.count == 1)
        #expect(activities[0].id.rawValue == "ha:update:update.core")
        #expect(activities[0].title == "Core")
    }

    @Test func updateAdapterExposesOptionalVersionsAndProgressWithoutComparingVersions() {
        let update = entity("update.addon", "on", [
            "installed_version": .string("10.9"),
            "latest_version": .string("2.0"),
            "update_percentage": .number(42),
            "in_progress": .bool(true)
        ])
        let activity = UpdateEntityActivityAdapter.activities(from: [update])[0]
        #expect(activity.summary == "10.9 → 2.0")
        #expect(activity.additionalInformation["Progression"] == "42 %")
    }

    @Test func updateAdapterHandlesLargeCatalogWithoutIncludingUnrelatedEntities() {
        var entities = (0..<5_000).map { entity("sensor.value_\($0)", "on") }
        entities.append(entity("update.only", "on"))
        #expect(UpdateEntityActivityAdapter.activities(from: entities).map(\.id.rawValue) == [
            "ha:update:update.only"
        ])
    }

    @Test func calendarAdapterDecodesTimedAllDayMultiDayAndRecurringEvents() throws {
        let payload: JSONValue = .object(["events": .array([
            calendarEvent(
                uid: "timed", recurrence: nil, summary: "Rendez-vous",
                start: .object(["dateTime": .string("2026-10-25T10:00:00+01:00")]),
                end: .object(["dateTime": .string("2026-10-25T11:00:00+01:00")])
            ),
            calendarEvent(
                uid: "series", recurrence: "20261026", summary: "Vacances",
                start: .object(["date": .string("2026-10-26")]),
                end: .object(["date": .string("2026-10-29")])
            )
        ])])
        let events = try CalendarEventActivityAdapter.decode(payload)
        #expect(events.count == 2)
        #expect(!events[0].isAllDay)
        #expect(events[1].isAllDay)
        let activities = CalendarEventActivityAdapter.activities(
            events: events, calendarID: "calendar.home", calendarName: "Maison"
        )
        #expect(Set(activities.map(\.id)).count == 2)
        #expect(activities[1].id.rawValue.contains("series|20261026"))
        #expect(activities[1].additionalInformation["Journée entière"] == "Oui")
    }

    @Test func calendarFallbackIdentifierIsStableAndSnapshotsDeduplicate() throws {
        let event = calendarEvent(
            uid: nil, recurrence: nil, summary: "Sans UID",
            start: .object(["dateTime": .string("2026-03-29T01:30:00+01:00")]),
            end: .object(["dateTime": .string("2026-03-29T04:30:00+02:00")])
        )
        let decoded = try CalendarEventActivityAdapter.decode(.object(["events": .array([event, event])]))
        let first = CalendarEventActivityAdapter.activities(
            events: decoded, calendarID: "calendar.dst", calendarName: "DST"
        )
        let second = CalendarEventActivityAdapter.activities(
            events: decoded, calendarID: "calendar.dst", calendarName: "DST"
        )
        #expect(first.map(\.id) == second.map(\.id))
        let store = ActivityCenterStore()
        store.replaceSnapshot(first, from: .calendar)
        #expect(store.items.count == 1)
        store.replaceSnapshot([], from: .calendar)
        #expect(store.items.isEmpty)
    }

    @Test func sevenDayWindowUsesLocalStartOfDayAcrossCalendarArithmetic() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Paris"))
        let now = try #require(ISO8601DateFormatter().date(from: "2026-03-28T12:00:00+01:00"))
        let interval = HomeAssistantActivityCoordinator.calendarInterval(now: now, calendar: calendar)
        #expect(calendar.component(.hour, from: interval.start) == 0)
        #expect(calendar.dateComponents([.day], from: interval.start, to: interval.end).day == 7)
    }

    @Test func sourceSnapshotsAggregateIndependentlyAndPreserveReadState() {
        let store = ActivityCenterStore()
        let alert = activity("alert", .alert)
        let update = activity("update", .update)
        store.replaceSnapshot([alert], from: .persistentNotifications)
        store.markRead(id: alert.id)
        store.replaceSnapshot([update], from: .updates)
        store.replaceSnapshot([alert], from: .persistentNotifications)
        #expect(Set(store.items.map(\.id)) == [alert.id, update.id])
        #expect(store.item(id: alert.id)?.readState == .read)
        store.setSourceState(.failed("Agenda indisponible"), for: .calendar)
        #expect(store.items.count == 2)
        #expect(store.sourceNotices.contains("Agenda indisponible"))
    }

    private func notificationEvent(_ type: String, _ values: [String: JSONValue]) -> JSONValue {
        .object(["type": .string(type), "notifications": .object(values)])
    }

    private func notification(_ id: String, title: String?, message: String) -> JSONValue {
        var value: [String: JSONValue] = [
            "notification_id": .string(id), "message": .string(message),
            "created_at": .string("2026-10-25T08:00:00+01:00")
        ]
        value["title"] = title.map(JSONValue.string) ?? .null
        return .object(value)
    }

    private func entity(
        _ id: String, _ state: String, _ attributes: [String: JSONValue] = [:]
    ) -> HAEntity {
        HAEntity(
            entityID: id, state: state, attributes: attributes,
            lastChanged: Date(timeIntervalSince1970: 1),
            lastUpdated: Date(timeIntervalSince1970: 2), context: nil
        )
    }

    private func calendarEvent(
        uid: String?, recurrence: String?, summary: String,
        start: JSONValue, end: JSONValue
    ) -> JSONValue {
        var value: [String: JSONValue] = [
            "summary": .string(summary), "start": start, "end": end,
            "description": .string("Description"), "location": .string("Maison")
        ]
        value["uid"] = uid.map(JSONValue.string) ?? .null
        value["recurrence_id"] = recurrence.map(JSONValue.string) ?? .null
        return .object(value)
    }

    private func activity(_ id: String, _ category: ActivityCategory) -> ActivityItem {
        ActivityItem(
            id: .init(rawValue: id), category: category, source: .homeAssistant,
            title: id, summary: id, date: .now,
            presentation: .init(symbol: "bell", tint: .blue)
        )
    }
}
