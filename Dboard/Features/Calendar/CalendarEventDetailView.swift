import SwiftUI

struct CalendarEventDetailView: View {
    let event: CalendarEvent
    let sourceName: String
    let calendar: Calendar
    let locale: Locale

    var body: some View {
        DboardSheetContainer(title: "Événement") {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(event.title).font(.title2.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    field("Calendrier", value: sourceName, symbol: "calendar")
                    if let start = event.start.date(in: calendar.timeZone),
                       let end = event.end.date(in: calendar.timeZone) {
                        if event.isAllDay {
                            Label("Toute la journée", systemImage: "sun.max")
                                .font(.subheadline)
                            field("Début", value: formatted(start, template: "EEEE d MMMM y"), symbol: "calendar")
                            // HA's end is exclusive: present the last included civil day.
                            if let last = calendar.date(byAdding: .day, value: -1, to: end) {
                                field("Dernier jour", value: formatted(last, template: "EEEE d MMMM y"), symbol: "calendar")
                            }
                        } else {
                            field("Début", value: formatted(start, template: "EEEE d MMMM y HHmm"), symbol: "clock")
                            field("Fin", value: formatted(end, template: "EEEE d MMMM y HHmm"), symbol: "clock")
                            Text(calendar.timeZone.identifier).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let location = nonempty(event.location) {
                        field("Lieu", value: location, symbol: "mappin.and.ellipse")
                    }
                    if let description = nonempty(event.description) {
                        field("Description", value: description, symbol: "text.alignleft")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .textSelection(.enabled)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func field(_ title: String, value: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(value).font(.body).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
    private func nonempty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
    private func formatted(_ date: Date, template: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar; formatter.timeZone = calendar.timeZone; formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}
