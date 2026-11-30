import Foundation

actor CalendarProjectionPreparation {
    nonisolated struct Projection: Sendable {
        let snapshots: [String: CalendarSourceSnapshot]
        let events: [CalendarEvent]
        let days: [Date: [CalendarEvent]]
    }
    func prepare(_ snapshots: [String: CalendarSourceSnapshot], period: CalendarPeriod, calendar: Calendar) throws -> Projection {
        let signpost = DBoardPerformance.begin("CalendarProjection")
        defer { DBoardPerformance.end("CalendarProjection", signpost) }
        try Task.checkCancellation()
        var prepared = snapshots
        for (id, snapshot) in snapshots {
            try Task.checkCancellation()
            prepared[id]?.events = snapshot.events.filter { $0.overlaps(period) }
        }
        let events = prepared.values.flatMap(\.events).sorted {
            let a = $0.start.date(in: period.timeZone) ?? .distantPast
            let b = $1.start.date(in: period.timeZone) ?? .distantPast
            if a != b { return a < b }
            if $0.sourceID != $1.sourceID { return $0.sourceID < $1.sourceID }
            return $0.title < $1.title
        }
        var days: [Date: [CalendarEvent]] = [:]
        var date = calendar.startOfDay(for: period.start)
        while date < period.end {
            try Task.checkCancellation()
            days[date] = CalendarEventPresentation.dayEvents(date, from: events, calendar: calendar)
            guard let next = calendar.date(byAdding: .day, value: 1, to: date), next > date else { break }
            date = next
        }
        return Projection(snapshots: prepared, events: events, days: days)
    }
}
