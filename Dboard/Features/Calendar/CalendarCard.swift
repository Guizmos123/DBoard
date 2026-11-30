import SwiftUI

/// Owns one engine for this card's identity, independently of SwiftUI body recalculations.
struct CalendarCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.sharedCalendarStore) private var sharedStore
    @State private var store: CalendarStore?
    @State private var isVisible = false
    @State private var activityOwner = UUID()

    var body: some View {
        Group {
            if let store {
                CalendarCardContent(store: store)
            } else {
                ProgressView("Calendrier")
                    .frame(maxWidth: .infinity, minHeight: 160)
            }
        }
        .onAppear {
            if store == nil {
                store = sharedStore.wrappedValue
                    ?? CalendarStore(entities: container.entityStore, connection: container.homeAssistantClient, calendarPool: container.calendarPool)
                sharedStore.wrappedValue = store
            }
            updateActivity()
        }
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            isVisible = visible
            updateActivity()
        }
        .onChange(of: scenePhase) { _, _ in updateActivity() }
        .onDisappear {
            isVisible = false
            store?.setActive(visible: false, foreground: false, owner: activityOwner)
        }
    }

    private func updateActivity() {
        store?.setActive(visible: isVisible, foreground: scenePhase == .active, owner: activityOwner, diagnosticPage: .other)
    }
}

private enum CalendarCardMode: String, CaseIterable, Identifiable {
    case day = "Jour", week = "Semaine", month = "Mois"
    var id: Self { self }
    var engineMode: CalendarDisplayMode {
        switch self { case .day: .day; case .week: .week; case .month: .month }
    }
    var component: Calendar.Component {
        switch self { case .day: .day; case .week: .weekOfYear; case .month: .month }
    }
}

private struct CalendarCardContent: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.calendar) private var environmentCalendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let store: CalendarStore
    @State private var mode: CalendarCardMode = .week
    @State private var anchor = Date()
    @State private var selectedDate = Date()
    @State private var detail: CalendarEvent?
    @State private var periodError = false

    private var calendar: Calendar {
        var result = environmentCalendar
        result.timeZone = timeZone
        return result
    }
    private var displayedPeriod: CalendarPeriod? {
        try? CalendarPeriod(containing: anchor, mode: mode.engineMode, calendar: calendar)
    }
    private var failedSources: [HACalendarSource] {
        store.sources.filter {
            if let state = store.snapshots[$0.id]?.state, case .failed = state { return true }
            return false
        }
    }
    private var unavailableSources: [HACalendarSource] {
        store.sources.filter { $0.availability != .available }
    }
    private var loading: Bool { store.snapshots.values.contains { $0.state == .loading } }
    private var stale: Bool { store.snapshots.values.contains { $0.isStale } }

    var body: some View {
        let events = store.events
        VStack(alignment: .leading, spacing: 16) {
            Label("Calendrier", systemImage: "calendar")
                .font(.headline).accessibilityAddTraits(.isHeader)
            sourcesLegend
            Picker("Période", selection: $mode) {
                ForEach(CalendarCardMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            navigation
            status
            if mode != .day { dateGrid(events: events) }
            agenda(events: events)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .onAppear { selectPeriod() }
        .onChange(of: mode) { _, _ in
            // Keep the selected date visible when changing the calendar's granularity.
            anchor = selectedDate
            selectPeriod()
        }
        .onChange(of: calendar) { _, _ in selectPeriod() }
        .onChange(of: locale) { _, _ in selectPeriod() }
        .sheet(item: $detail) { event in
            CalendarEventDetailView(event: event, sourceName: sourceName(event.sourceID), calendar: calendar, locale: locale)
        }
    }

    @ViewBuilder private var sourcesLegend: some View {
        if !store.sources.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { sourceLabels }
                VStack(alignment: .leading, spacing: 4) { sourceLabels }
            }
        }
    }

    @ViewBuilder private var sourceLabels: some View {
        ForEach(store.sources) { source in
            HStack(spacing: 5) {
                Image(systemName: source.availability == .available ? "circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(sourceColor(source.id))
                    .accessibilityHidden(true)
                Text(source.name)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption).foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(source.availability == .available ? source.name : "\(source.name), indisponible")
        }
    }

    private var navigation: some View {
        VStack(spacing: 8) {
            HStack(alignment: .center, spacing: 4) {
                Button { move(-1) } label: {
                    Image(systemName: "chevron.left").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Période précédente")
                Text(periodTitle)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
                Button { move(1) } label: {
                    Image(systemName: "chevron.right").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Période suivante")
            }
            Button("Aujourd’hui") {
                changeSelection {
                    anchor = Date(); selectedDate = anchor
                }
                selectPeriod()
            }
            .font(.subheadline.weight(.medium))
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
    }

    private var periodTitle: String {
        switch mode {
        case .day: format(anchor, "EEEE d MMMM y")
        case .month: format(anchor, "MMMM y")
        case .week:
            if let period = displayedPeriod,
               let last = calendar.date(byAdding: .day, value: -1, to: period.end) {
                "\(format(period.start, "d MMM y")) – \(format(last, "d MMM y"))"
            } else { format(anchor, "MMMM y") }
        }
    }

    @ViewBuilder private var status: some View {
        VStack(alignment: .leading, spacing: 8) {
            if periodError {
                Label("Cette période ne peut pas être affichée.", systemImage: "exclamationmark.triangle")
            } else if container.homeAssistantClient.state != .connected {
                Label("Home Assistant déconnecté", systemImage: "wifi.slash")
            } else if container.entityStore.syncState != .synchronized {
                ProgressView("Synchronisation des calendriers…")
            } else if store.sources.isEmpty {
                Label("Aucun calendrier configuré", systemImage: "calendar.badge.exclamationmark")
            }
            if loading { ProgressView("Chargement des événements…") }
            if !failedSources.isEmpty {
                Label("Échec du chargement : \(failedSources.map(\.name).joined(separator: ", "))", systemImage: "exclamationmark.triangle")
            }
            if !unavailableSources.isEmpty {
                Label("Indisponible : \(unavailableSources.map(\.name).joined(separator: ", "))", systemImage: "calendar.badge.exclamationmark")
            }
            if stale { Label("Données conservées · actualisation nécessaire", systemImage: "clock.arrow.circlepath") }
            if periodError || !failedSources.isEmpty || !unavailableSources.isEmpty || stale {
                Button("Réessayer", systemImage: "arrow.clockwise") {
                    selectPeriod()
                    store.refresh()
                }
                .buttonStyle(.plain).frame(minHeight: 44)
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func dateGrid(events: [CalendarEvent]) -> some View {
        let dates = gridDates
        return VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { offset in
                    let weekday = (calendar.firstWeekday - 1 + offset) % 7
                    Text(calendar.veryShortStandaloneWeekdaySymbols[weekday])
                        .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(calendar.standaloneWeekdaySymbols[weekday])
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 0), count: 7), spacing: 4) {
                ForEach(dates, id: \.self) { date in
                    let dayItems = dayEvents(date, from: events)
                    let count = dayItems.count
                    let sourceIDs = Array(Set(dayItems.map(\.sourceID))).sorted()
                    let selected = calendar.isDate(date, inSameDayAs: selectedDate)
                    Button {
                        changeSelection { selectedDate = date }
                    } label: {
                        VStack(spacing: 3) {
                            Text(format(date, "d"))
                                .font(.callout.weight(selected ? .bold : .regular))
                                .monospacedDigit()
                                .minimumScaleFactor(0.7)
                                .lineLimit(1)
                            HStack(spacing: 2) {
                                ForEach(Array(sourceIDs.prefix(3)), id: \.self) { sourceID in
                                    Circle().fill(selected ? Color.white : sourceColor(sourceID))
                                        .frame(width: 4, height: 4)
                                }
                            }
                            .frame(height: 6)
                            .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: dynamicTypeSize.isAccessibilitySize ? 60 : 44)
                        .foregroundStyle(selected ? Color.white : (mode == .month && !calendar.isDate(date, equalTo: anchor, toGranularity: .month) ? Color.secondary : Color.primary))
                        .background(selected ? Color.accentColor : Color.clear, in: .rect(cornerRadius: 10))
                        .overlay {
                            if calendar.isDateInToday(date) {
                                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.35), lineWidth: 1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(format(date, "EEEE d MMMM y"))
                    .accessibilityValue("\(count) événement(s)" + (sourceIDs.isEmpty ? "" : ", " + sourceIDs.map { sourceName($0) }.joined(separator: ", ")))
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                }
            }
        }
    }

    private var gridDates: [Date] {
        guard let period = displayedPeriod else { return [] }
        var dates: [Date] = []
        var date = period.start
        while date < period.end && dates.count < 42 {
            dates.append(date)
            guard let next = calendar.date(byAdding: .day, value: 1, to: date), next > date else { break }
            date = next
        }
        return dates
    }

    private func agenda(events: [CalendarEvent]) -> some View {
        let selected = dayEvents(selectedDate, from: events)
        return VStack(alignment: .leading, spacing: 12) {
            if mode != .day {
                Text(format(selectedDate, "EEEE d MMMM y"))
                    .font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            }
            if selected.isEmpty {
                Label(loading ? "Recherche des événements…" : "Aucun événement à afficher", systemImage: "calendar")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(selected) { event in
                    Button { detail = event } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: event.isAllDay ? "sun.max" : "clock")
                                .foregroundStyle(sourceColor(event.sourceID))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(event.title).font(.subheadline.weight(.semibold))
                                Text(eventTime(event)).font(.caption).foregroundStyle(.secondary)
                                Text(sourceName(event.sourceID)).font(.caption).foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func dayEvents(_ date: Date, from events: [CalendarEvent]) -> [CalendarEvent] {
        store.events(on: date, calendar: calendar)
    }

    private func eventTime(_ event: CalendarEvent) -> String {
        CalendarEventPresentation.eventTime(event, calendar: calendar, locale: locale)
    }

    private func sourceName(_ id: String) -> String { store.sources.first { $0.id == id }?.name ?? id }
    private func sourceColor(_ id: String) -> Color {
        let palette: [Color] = [.blue, .purple, .teal, .orange, .pink, .indigo]
        let index = id.utf8.reduce(0) { ($0 * 31 + Int($1)) % palette.count }
        return palette[index]
    }
    private func format(_ date: Date, _ template: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar; formatter.timeZone = timeZone; formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
    private func move(_ direction: Int) {
        guard let next = calendar.date(byAdding: mode.component, value: direction, to: anchor) else { return }
        changeSelection { anchor = next; selectedDate = next }
        selectPeriod()
    }
    private func changeSelection(_ action: () -> Void) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2), action)
    }
    private func selectPeriod() {
        do {
            try store.select(date: anchor, mode: mode.engineMode, calendar: calendar)
            periodError = false
        } catch { periodError = true }
    }
}

// Shares one calendar engine between the home preview and the full calendar.
extension EnvironmentValues {
    @Entry var sharedCalendarStore: Binding<CalendarStore?> = .constant(nil)
}

struct CalendarTodaySummary {
    let events: [CalendarEvent]
    let status: String?
    let isComplete: Bool

    @MainActor
    init(store: CalendarStore?, connected: Bool, synchronized: Bool, calendar: Calendar, date: Date = .now) {
        events = Self.todayEvents(store: store, calendar: calendar, date: date)
        if !connected {
            status = "Home Assistant déconnecté"; isComplete = false
        } else if !synchronized {
            status = "Synchronisation des calendriers…"; isComplete = false
        } else if let store {
            if store.sources.isEmpty {
                status = "Aucun calendrier configuré"; isComplete = false
            } else if store.snapshots.values.contains(where: { if case .failed = $0.state { true } else { false } }) {
                status = "Échec du chargement des événements"; isComplete = false
            } else if store.sources.contains(where: {
                $0.availability != .available || store.snapshots[$0.id]?.state == .unavailable
            }) {
                status = "Calendrier indisponible"; isComplete = false
            } else if store.sources.contains(where: { store.snapshots[$0.id] == nil || store.snapshots[$0.id]?.state == .idle || store.snapshots[$0.id]?.state == .loading }) {
                status = "Chargement des événements…"; isComplete = false
            } else if let day = try? CalendarPeriod(containing: date, mode: .day, calendar: calendar),
                      store.period?.covers(day) == true {
                let fresh = store.sources.allSatisfy {
                    store.snapshots[$0.id]?.state == .available
                        && store.snapshots[$0.id]?.isStale == false
                        && store.snapshots[$0.id]?.receivedAt != nil
                }
                status = fresh ? nil : "Données conservées · actualisation nécessaire"
                isComplete = fresh
            } else {
                status = "Événements du jour indisponibles"; isComplete = false
            }
        } else {
            status = "Chargement des événements…"; isComplete = false
        }
    }

    @MainActor
    private static func todayEvents(store: CalendarStore?, calendar: Calendar, date: Date) -> [CalendarEvent] {
        guard let store,
              let day = try? CalendarPeriod(containing: date, mode: .day, calendar: calendar),
              store.period?.covers(day) == true else { return [] }
        return store.events(on: date, calendar: calendar)
    }
}
