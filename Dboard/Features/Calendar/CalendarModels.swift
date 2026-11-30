import Foundation

nonisolated struct HACalendarSource: Identifiable, Equatable, Sendable {
    let entityID: String
    let name: String
    let availability: HAEntityAvailability
    var id: String { entityID }
}

/// Date-only values stay civil dates: they must not shift when the device changes zones.
nonisolated struct CalendarCivilDate: Hashable, Sendable {
    let year: Int
    let month: Int
    let day: Int

    init?(iso: String) {
        let parts = iso.split(separator: "-")
        guard iso.count == 10, parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components) else { return nil }
        let verified = calendar.dateComponents([.year, .month, .day], from: date)
        guard verified.year == year, verified.month == month, verified.day == day else { return nil }
        self.year = year; self.month = month; self.day = day
    }

    func date(in timeZone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }
}

nonisolated enum CalendarEventTime: Hashable, Sendable {
    case instant(Date)
    case day(CalendarCivilDate)

    func date(in timeZone: TimeZone) -> Date? {
        switch self {
        case let .instant(date): date
        case let .day(day): day.date(in: timeZone)
        }
    }
}

nonisolated struct CalendarEvent: Identifiable, Equatable, Sendable {
    struct Identity: Hashable, Sendable {
        let sourceID: String
        let uid: String?
        let occurrence: String?
        let start: CalendarEventTime
        // A full fallback avoids unstable hashes and cross-source deduplication.
        let fallbackEnd: CalendarEventTime?
        let fallbackTitle: String?
    }
    let sourceID: String
    let uid: String?
    let recurrenceID: String?
    let title: String
    let start: CalendarEventTime
    let end: CalendarEventTime
    let description: String?
    let location: String?

    var id: Identity {
        Identity(sourceID: sourceID, uid: uid, occurrence: recurrenceID, start: start,
                 fallbackEnd: uid == nil ? end : nil, fallbackTitle: uid == nil ? title : nil)
    }
    var isAllDay: Bool { if case .day = start { true } else { false } }

    func overlaps(_ period: CalendarPeriod) -> Bool {
        guard let start = start.date(in: period.timeZone), let end = end.date(in: period.timeZone) else { return false }
        // Zero-duration timed events belong to the day containing their start.
        if start == end { return start >= period.start && start < period.end }
        return start < period.end && end > period.start
    }
}

nonisolated enum CalendarDisplayMode: Sendable { case day, week, month }

nonisolated struct CalendarPeriod: Hashable, Sendable {
    let start: Date
    let end: Date
    let timeZone: TimeZone

    init(containing date: Date, mode: CalendarDisplayMode, calendar: Calendar) throws {
        let interval: DateInterval?
        switch mode {
        case .day: interval = calendar.dateInterval(of: .day, for: date)
        case .week: interval = calendar.dateInterval(of: .weekOfYear, for: date)
        case .month:
            guard let month = calendar.dateInterval(of: .month, for: date),
                  let lastDay = calendar.date(byAdding: .day, value: -1, to: month.end),
                  let firstWeek = calendar.dateInterval(of: .weekOfYear, for: month.start),
                  let lastWeek = calendar.dateInterval(of: .weekOfYear, for: lastDay),
                  let limit = calendar.date(byAdding: .day, value: 42, to: firstWeek.start),
                  lastWeek.end <= limit else { throw CalendarEngineError.invalidPeriod }
            interval = DateInterval(start: firstWeek.start, end: lastWeek.end)
        }
        guard let interval, interval.start < interval.end else { throw CalendarEngineError.invalidPeriod }
        start = interval.start; end = interval.end; timeZone = calendar.timeZone
    }

    func covers(_ other: Self) -> Bool {
        timeZone == other.timeZone && start <= other.start && end >= other.end
    }
}

nonisolated enum CalendarEngineError: Error, Equatable, Sendable {
    case invalidPeriod, invalidPayload, sourceUnavailable, initialTimeout
    case transport(String)
}

nonisolated enum CalendarSourceLoadState: Equatable, Sendable {
    case idle, loading, available, unavailable, stale, failed(CalendarEngineError)
}

nonisolated struct CalendarSourceSnapshot: Equatable, Sendable {
    var source: HACalendarSource
    var events: [CalendarEvent] = []
    var state: CalendarSourceLoadState = .idle
    var receivedAt: Date?
    var isStale = false
}

nonisolated enum CalendarEventDecoder {
    static func decode(_ values: JSONValue, sourceID: String) throws -> [CalendarEvent] {
        guard let rows = values.arrayValue else { throw CalendarEngineError.invalidPayload }
        var events: [CalendarEvent.Identity: CalendarEvent] = [:]
        for (index, value) in rows.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            guard let row = value.objectValue, let title = row["summary"]?.stringValue,
                  let start = time(row["start"]), let end = time(row["end"]) else {
                throw CalendarEngineError.invalidPayload
            }
            switch (start, end) {
            case let (.instant(a), .instant(b)) where b >= a: break
            case let (.day(a), .day(b)):
                guard let a = a.date(in: TimeZone(secondsFromGMT: 0)!),
                      let b = b.date(in: TimeZone(secondsFromGMT: 0)!), b > a else {
                    throw CalendarEngineError.invalidPayload
                }
            default: throw CalendarEngineError.invalidPayload
            }
            let event = CalendarEvent(sourceID: sourceID, uid: row["uid"]?.stringValue,
                recurrenceID: row["recurrence_id"]?.stringValue, title: title, start: start, end: end,
                description: row["description"]?.stringValue, location: row["location"]?.stringValue)
            events[event.id] = event
        }
        return events.values.sorted { a, b in
            let zone = TimeZone(secondsFromGMT: 0)!
            let first = a.start.date(in: zone) ?? .distantPast
            let second = b.start.date(in: zone) ?? .distantPast
            return first == second ? a.title < b.title : first < second
        }
    }

    private static func time(_ value: JSONValue?) -> CalendarEventTime? {
        let raw = value?.stringValue ?? value?.objectValue?["date"]?.stringValue
            ?? value?.objectValue?["dateTime"]?.stringValue
        guard let raw else { return nil }
        if let day = CalendarCivilDate(iso: raw) { return .day(day) }
        // Never guess a timezone for a floating datetime.
        return HAISO8601.date(.string(raw)).map(CalendarEventTime.instant)
    }
}

/// Date filtering and time labels shared by the existing agenda and its home preview.
nonisolated enum CalendarEventPresentation {
    static func dayEvents(_ date: Date, from events: [CalendarEvent], calendar: Calendar) -> [CalendarEvent] {
        guard let day = try? CalendarPeriod(containing: date, mode: .day, calendar: calendar) else { return [] }
        var seen: Set<CalendarEvent.Identity> = []
        return events.filter { $0.overlaps(day) && seen.insert($0.id).inserted }.sorted {
            if $0.isAllDay != $1.isAllDay { return $0.isAllDay }
            let a = $0.start.date(in: calendar.timeZone) ?? .distantPast
            let b = $1.start.date(in: calendar.timeZone) ?? .distantPast
            return a == b ? $0.title < $1.title : a < b
        }
    }

    static func eventTime(_ event: CalendarEvent, calendar: Calendar, locale: Locale) -> String {
        if event.isAllDay { return "Toute la journée" }
        guard let start = event.start.date(in: calendar.timeZone),
              let end = event.end.date(in: calendar.timeZone) else { return "Horaire indisponible" }
        let formatter = DateFormatter()
        formatter.calendar = calendar; formatter.timeZone = calendar.timeZone; formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate(calendar.isDate(start, inSameDayAs: end) ? "HHmm" : "d MMM HHmm")
        return "\(formatter.string(from: start)) – \(formatter.string(from: end))"
    }
}
