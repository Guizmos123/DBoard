import Foundation
import Observation

/// A single ephemeral projection, never a locally persisted mail-present flag.
nonisolated enum MailboxActivity {
    static let id = ActivityIdentifier(rawValue: "ha.mailbox.input_boolean.bal")
    static let entityID = "input_boolean.bal"

    static func items(indicator: HAEntity?, detection: HAEntity?) -> [ActivityItem] {
        guard let indicator, indicator.state == "on" else { return [] }
        let date = detection?.availability == .available
            ? HAISO8601.date(detection.map { .string($0.state) }) : nil
        return [ActivityItem(
            id: id, category: .alert, source: .homeAssistant,
            title: "Courrier dans la boîte aux lettres",
            summary: date.map { "Dernière détection : \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Du courrier vous attend.",
            // Required sorting key only; the generic row date is not shown for this alert.
            date: date ?? indicator.lastChanged ?? .distantPast, priority: .high,
            presentation: .init(symbol: "mailbox.fill", tint: .coral)
        )]
    }
}

nonisolated struct HAPersistentNotification: Equatable, Sendable {
    let id: String
    let title: String?
    let message: String
    let createdAt: Date?
}

nonisolated struct PersistentNotificationReducer: Sendable {
    private(set) var notifications: [String: HAPersistentNotification] = [:]

    mutating func apply(_ event: JSONValue) throws -> [HAPersistentNotification] {
        guard let object = event.objectValue,
              let type = object["type"]?.stringValue,
              let values = object["notifications"]?.objectValue else {
            throw ActivitySourceDecodingError.invalidPayload
        }
        let decoded = values.reduce(into: [String: HAPersistentNotification]()) { result, pair in
            guard let value = pair.value.objectValue else { return }
            let id = value["notification_id"]?.stringValue ?? pair.key
            guard let message = value["message"]?.stringValue else { return }
            result[id] = HAPersistentNotification(
                id: id,
                title: value["title"]?.stringValue,
                message: message,
                createdAt: HAISO8601.date(value["created_at"])
            )
        }
        switch type {
        case "current": notifications = decoded
        case "added", "updated": notifications.merge(decoded) { _, new in new }
        case "removed": for id in values.keys { notifications.removeValue(forKey: id) }
        default: throw ActivitySourceDecodingError.invalidPayload
        }
        return notifications.values.sorted { $0.id < $1.id }
    }
}

nonisolated enum UpdateEntityActivityAdapter {
    static func activities(from entities: some Sequence<HAEntity>) -> [ActivityItem] {
        entities.lazy.filter {
            $0.entityID.hasPrefix("update.") && ($0.state == "on" || $0.state == "in_progress"
                || $0.attributes["in_progress"]?.boolValue == true)
        }.map { entity in
            let title = entity.attributes["title"]?.stringValue
                ?? entity.friendlyName
                ?? entity.entityID
            let installed = entity.attributes["installed_version"]?.stringValue
            let latest = entity.attributes["latest_version"]?.stringValue
            let summary: String
            if let installed, let latest { summary = "\(installed) → \(latest)" }
            else { summary = "Mise à jour disponible" }
            var information: [String: String] = ["Entité": entity.entityID]
            if let installed { information["Version installée"] = installed }
            if let latest { information["Dernière version"] = latest }
            if let progress = entity.attributes["update_percentage"]?.displayValue,
               progress != "null" { information["Progression"] = "\(progress) %" }
            information["État d’installation"] = entity.state == "in_progress"
                || entity.attributes["in_progress"]?.boolValue == true ? "En cours" : "Disponible"
            return ActivityItem(
                id: .init(rawValue: "ha:update:\(entity.entityID)"),
                category: .update, source: .homeAssistant,
                title: title, summary: summary,
                detail: entity.attributes["release_summary"]?.stringValue,
                date: entity.lastUpdated ?? entity.lastChanged ?? .distantPast,
                presentation: .init(symbol: "arrow.down.circle.fill", tint: .blue),
                additionalInformation: information
            )
        }.sorted { $0.id.rawValue < $1.id.rawValue }
    }
}

nonisolated struct HACalendarEvent: Equatable, Sendable {
    let uid: String?
    let recurrenceID: String?
    let summary: String
    let description: String?
    let location: String?
    let start: Date
    let end: Date
    let isAllDay: Bool
}

nonisolated enum CalendarEventActivityAdapter {
    static func decode(_ event: JSONValue) throws -> [HACalendarEvent] {
        guard let values = event.objectValue?["events"] else {
            throw ActivitySourceDecodingError.invalidPayload
        }
        if values == .null { throw ActivitySourceDecodingError.sourceFailed }
        guard let array = values.arrayValue else { throw ActivitySourceDecodingError.invalidPayload }
        return array.compactMap(decodeEvent)
    }

    static func activities(
        events: [HACalendarEvent], calendarID: String, calendarName: String
    ) -> [ActivityItem] {
        events.map { event in
            let fallback = [calendarID, iso(event.start), iso(event.end), event.summary].joined(separator: "|")
            let sourceID = event.uid.map { uid in
                event.recurrenceID.map { "\(uid)|\($0)" } ?? uid
            } ?? fallback
            var information = ["Calendrier": calendarName, "Fin": display(event.end, allDay: event.isAllDay)]
            if let location = event.location { information["Lieu"] = location }
            if event.isAllDay { information["Journée entière"] = "Oui" }
            return ActivityItem(
                id: .init(rawValue: "ha:calendar:\(calendarID):\(sourceID)"),
                category: .agenda, source: .calendar,
                title: event.summary,
                summary: event.isAllDay ? "Toute la journée" : display(event.start, allDay: false),
                detail: event.description,
                date: event.start,
                presentation: .init(symbol: "calendar", tint: .lavender),
                additionalInformation: information
            )
        }
    }

    private static func decodeEvent(_ value: JSONValue) -> HACalendarEvent? {
        guard let object = value.objectValue,
              let summary = object["summary"]?.stringValue,
              let startValue = object["start"], let endValue = object["end"],
              let start = date(startValue), let end = date(endValue) else { return nil }
        return HACalendarEvent(
            uid: object["uid"]?.stringValue,
            recurrenceID: object["recurrence_id"]?.stringValue,
            summary: summary,
            description: object["description"]?.stringValue,
            location: object["location"]?.stringValue,
            start: start,
            end: end,
            isAllDay: isDateOnly(startValue)
        )
    }

    private static func date(_ value: JSONValue) -> Date? {
        if let string = value.stringValue { return parse(string) }
        guard let object = value.objectValue else { return nil }
        return object["dateTime"]?.stringValue.flatMap(parse)
            ?? object["date"]?.stringValue.flatMap(parseDate)
    }

    private static func isDateOnly(_ value: JSONValue) -> Bool {
        value.objectValue?["date"]?.stringValue != nil
            || (value.stringValue?.count == 10)
    }

    private static func parse(_ value: String) -> Date? {
        HAISO8601.date(.string(value)) ?? parseDate(value)
    }

    private static func parseDate(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = .current
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: value)
    }

    private static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
    private static func display(_ date: Date, allDay: Bool) -> String {
        date.formatted(date: .abbreviated, time: allDay ? .omitted : .shortened)
    }
}

nonisolated enum ActivitySourceDecodingError: Error, Equatable, Sendable {
    case invalidPayload
    case sourceFailed
}

@MainActor
final class HomeAssistantActivityCoordinator {
    private let client: any HAEntityCommanding
    private let entityStore: HAEntityStore
    private let activityStore: ActivityCenterStore
    private var sessionTask: Task<Void, Never>?
    private var persistentTask: Task<Void, Never>?
    private let calendarPool: HACalendarSubscriptionPool
    private var calendarTasks: [String: Task<Void, Never>] = [:]
    private var calendarTokens: [String: UUID] = [:]
    private var calendarSources: [String: HACalendarSource] = [:]
    private var preparedUpdateRevision: Int?
    private var midnightTask: Task<Void, Never>?
    private var activeSession: UUID?
    private var persistentSubscriptionID: Int?
    private var calendarSubscriptions: [String: HACalendarSubscriptionPool.Lease] = [:]
    private var calendarSnapshots: [String: [ActivityItem]] = [:]
    private var calendarWindowStart: Date?
    private var notificationReducer = PersistentNotificationReducer()

    init(client: any HAEntityCommanding, entityStore: HAEntityStore, activityStore: ActivityCenterStore, calendarPool: HACalendarSubscriptionPool? = nil) {
        self.calendarPool = calendarPool ?? HACalendarSubscriptionPool(connection: client)
        self.client = client
        self.entityStore = entityStore
        self.activityStore = activityStore
    }

    func start() {
        guard sessionTask == nil else { return }
        observeUpdateEntities()
        observeMailboxEntities()
        observeCalendarEntities()
        sessionTask = Task { [weak self] in
            guard let self else { return }
            for await event in self.client.sessionEvents() {
                guard !Task.isCancelled else { return }
                await self.handle(event)
            }
        }
    }

    func refreshForForeground() {
        guard let session = activeSession else { return }
        refreshCalendars(session: session)
    }

    private func handle(_ event: HAWebSocketSessionEvent) async {
        switch event {
        case let .authenticated(session):
            closeCalendars()
            activeSession = session
            persistentTask?.cancel()
            persistentTask = Task { [weak self] in await self?.subscribePersistent(session: session) }
            refreshForForeground()
            scheduleMidnightRefresh()
        case let .disconnected(session):
            guard session == activeSession else { return }
            activeSession = nil
            persistentSubscriptionID = nil
            closeCalendars()
            midnightTask?.cancel()
            activityStore.setSourceState(.stale, for: .persistentNotifications)
            activityStore.setSourceState(.stale, for: .updates)
            activityStore.setSourceState(.stale, for: .calendar)
        }
    }

    private func subscribePersistent(session: UUID) async {
        activityStore.setSourceState(.loading, for: .persistentNotifications)
        do {
            let response = try await client.subscribe(
                type: "persistent_notification/subscribe", payload: [:], timeout: .seconds(10)
            ) { [weak self] event in self?.receivePersistent(event, session: session) }
            guard activeSession == session else { return }
            persistentSubscriptionID = response.id
        } catch {
            guard activeSession == session else { return }
            activityStore.setSourceState(.failed("Notifications persistantes indisponibles."), for: .persistentNotifications)
        }
    }

    private func receivePersistent(_ event: JSONValue, session: UUID) {
        guard activeSession == session else { return }
        do {
            let notifications = try notificationReducer.apply(event)
            let activities = notifications.map { notification in
                ActivityItem(
                    id: .init(rawValue: "ha:persistent_notification:\(notification.id)"),
                    category: .alert, source: .homeAssistant,
                    title: notification.title?.isEmpty == false ? notification.title! : "Notification Home Assistant",
                    summary: notification.message,
                    detail: notification.message,
                    date: notification.createdAt ?? .distantPast,
                    priority: .normal,
                    presentation: .init(symbol: "exclamationmark.triangle.fill", tint: .coral),
                    additionalInformation: ["Identifiant source": notification.id]
                )
            }
            activityStore.replaceSnapshot(activities, from: .persistentNotifications)
        } catch {
            activityStore.setSourceState(.failed("Notification Home Assistant illisible."), for: .persistentNotifications)
        }
    }

    private func observeMailboxEntities() {
        withObservationTracking {
            _ = entityStore.entity(id: MailboxActivity.entityID)
            _ = entityStore.entity(id: "sensor.bal_last_changed")
            _ = entityStore.syncState
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeMailboxEntities() }
        }
        let items = MailboxActivity.items(
            indicator: entityStore.entity(id: MailboxActivity.entityID),
            detection: entityStore.entity(id: "sensor.bal_last_changed")
        )
        let sourceState: ActivitySourceState
        switch entityStore.syncState {
        case .synchronized: sourceState = .available
        case .stale: sourceState = .stale
        case .synchronizing: sourceState = .loading
        case let .failed(message): sourceState = .failed(message)
        case .idle: sourceState = .notStarted
        }
        activityStore.replaceSnapshot(items, from: .mailbox, state: sourceState)
    }

    private func observeUpdateEntities() {
        withObservationTracking {
            _ = entityStore.updateRevision
            _ = entityStore.syncState // Freshness is independent of entity/domain changes.
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observeUpdateEntities()
            }
        }
        updateActivities()
    }

    private func updateActivities() {
        let sourceState: ActivitySourceState
        switch entityStore.syncState {
        case .synchronized: sourceState = .available
        case .stale: sourceState = .stale
        case .synchronizing: sourceState = .loading
        case let .failed(message): sourceState = .failed(message)
        case .idle: sourceState = .notStarted
        }
        if preparedUpdateRevision == entityStore.updateRevision {
            activityStore.setSourceState(sourceState, for: .updates)
        } else {
            let signpost = DBoardPerformance.begin("UpdateActivityPrepare")
            defer { DBoardPerformance.end("UpdateActivityPrepare", signpost) }
            preparedUpdateRevision = entityStore.updateRevision
            let activities = UpdateEntityActivityAdapter.activities(from: entityStore.entities(in: "update"))
            activityStore.replaceSnapshot(activities, from: .updates, state: sourceState)
        }
    }

    private func observeCalendarEntities() {
        withObservationTracking {
            _ = entityStore.calendarRevision
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.refreshForForeground()
                self.observeCalendarEntities()
            }
        }
    }

    private func closeCalendars() {
        for task in calendarTasks.values { task.cancel() }
        calendarTasks.removeAll(); calendarTokens.removeAll(); calendarSources.removeAll()
        for lease in calendarSubscriptions.values { calendarPool.release(lease) }
        calendarSubscriptions.removeAll(); calendarSnapshots.removeAll()
        calendarWindowStart = nil
    }

    private func refreshCalendars(session: UUID) {
        guard activeSession == session, client.activeSessionID == session else { return }
        let interval = Self.calendarInterval(now: .now)
        if calendarWindowStart != interval.start {
            closeCalendars()
            calendarWindowStart = interval.start
        }
        let sources = entityStore.entities(in: "calendar").filter { $0.availability == .available }
        let desired = Dictionary(uniqueKeysWithValues: sources.map {
            ($0.entityID, HACalendarSource(entityID: $0.entityID, name: $0.friendlyName ?? $0.entityID, availability: $0.availability))
        })
        var removed = false
        for id in Array(calendarSources.keys) where desired[id] != calendarSources[id] {
            removed = true
            calendarTokens.removeValue(forKey: id)
            calendarTasks.removeValue(forKey: id)?.cancel()
            if let lease = calendarSubscriptions.removeValue(forKey: id) { calendarPool.release(lease) }
            calendarSources.removeValue(forKey: id); calendarSnapshots.removeValue(forKey: id)
        }
        guard !desired.isEmpty else {
            activityStore.replaceSnapshot([], from: .calendar, state: .unsupported)
            return
        }
        for (id, source) in desired where calendarSources[id] == nil {
            let token = UUID()
            // Reserve before the first suspension. Repeated foreground and entity
            // callbacks join this opening rather than cancel/restart its handshake.
            calendarSources[id] = source; calendarTokens[id] = token
            activityStore.setSourceState(.loading, for: .calendar)
            calendarTasks[id] = Task { [weak self, calendarPool] in
                do {
                    let lease = try await calendarPool.subscribe(source: id, start: interval.start, end: interval.end) { [weak self] event in
                        let signpost = DBoardPerformance.begin("CalendarActivityPrepare")
                        defer { DBoardPerformance.end("CalendarActivityPrepare", signpost) }
                        let result: Result<[ActivityItem], ActivitySourceDecodingError>
                        do {
                            let events = try CalendarEventActivityAdapter.decode(event)
                            result = .success(CalendarEventActivityAdapter.activities(events: events, calendarID: id, calendarName: source.name))
                        } catch { result = .failure((error as? ActivitySourceDecodingError) ?? .invalidPayload) }
                        return { [weak self] in
                            guard let self, self.activeSession == session, self.calendarTokens[id] == token else { return }
                            switch result {
                            case let .success(items):
                                if self.calendarSnapshots[id] != items {
                                    self.calendarSnapshots[id] = items
                                    self.publishCalendars()
                                } else { self.activityStore.setSourceState(.available, for: .calendar) }
                            case .failure:
                                self.activityStore.setSourceState(.failed("Un agenda n’a pas pu être actualisé."), for: .calendar)
                            }
                        }
                    }
                    guard let self, !Task.isCancelled, self.activeSession == session, self.calendarTokens[id] == token else {
                        calendarPool.release(lease); return
                    }
                    self.calendarSubscriptions[id] = lease
                    self.calendarTasks.removeValue(forKey: id)
                } catch {
                    guard let self, !Task.isCancelled, self.activeSession == session, self.calendarTokens[id] == token else { return }
                    self.calendarTasks.removeValue(forKey: id)
                    self.calendarSources.removeValue(forKey: id); self.calendarTokens.removeValue(forKey: id)
                    if self.calendarSubscriptions.isEmpty && self.calendarTasks.isEmpty {
                        self.activityStore.setSourceState(.failed("Agendas Home Assistant indisponibles."), for: .calendar)
                    }
                }
            }
        }
        // Removing one source must remove its activities even if other streams
        // have no new frame to publish.
        if removed {
            activityStore.replaceSnapshot(calendarSnapshots.keys.sorted().flatMap { calendarSnapshots[$0] ?? [] },
                from: .calendar, state: calendarTasks.isEmpty ? .available : .loading)
        }
    }

    private func publishCalendars() {
        activityStore.replaceSnapshot(calendarSnapshots.keys.sorted().flatMap { calendarSnapshots[$0] ?? [] }, from: .calendar)
    }

    private func scheduleMidnightRefresh() {
        midnightTask?.cancel()
        let nextDay = Calendar.current.startOfDay(for: .now).addingTimeInterval(86_400)
        let delay = max(1, nextDay.timeIntervalSinceNow)
        midnightTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self else { return }
            self.refreshForForeground()
            self.scheduleMidnightRefresh()
        }
    }

    nonisolated static func calendarInterval(now: Date, calendar: Calendar = .current) -> DateInterval {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 7, to: start)!
        return DateInterval(start: start, end: end)
    }

    nonisolated static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withColonSeparatorInTimeZone]
        return formatter.string(from: date)
    }
}
