import SwiftUI
import Charts

struct SolarOverviewView: View {
    var isPresentedAsSheet = true
    @Environment(AppContainer.self) private var container
    @State private var historyPeriod: SolarHistoryPeriod = .day
    @State private var historyAttempt = 0
    @State private var history: [SolarHistorySeries] = []
    @State private var historyLoading = true
    @State private var historyError: String?
    @State private var historyRange = DateInterval(start: Date().addingTimeInterval(-86_400), end: Date())
    @State private var historyClient = HASolarHistoryClient()
    @State private var displayedHistoryRequest: SolarHistoryRequest?

    var body: some View {
        if isPresentedAsSheet {
            DboardSheetContainer(title: "Production solaire") { content }
                .presentationDetents([.large])
        } else {
            content
        }
    }

    private var content: some View {
        let powerEntityID = container.homeOverviewPreferences.preferences.currentPowerEntityID
        let historyRequest = SolarHistoryRequest(powerEntityID: powerEntityID, period: historyPeriod, attempt: historyAttempt)
        let matchesRequest = displayedHistoryRequest == historyRequest
        return AppBackground {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    VStack(spacing: 12) {
                        SolarReadingCard(
                            entityID: powerEntityID,
                            title: "Puissance actuelle", symbol: "sun.max.fill",
                            kind: .power, accent: .orange, prominent: true
                        )
                        SolarReadingCard(
                            entityID: container.homeOverviewPreferences.preferences.todayEnergyEntityID,
                            title: "Production du jour", symbol: "bolt.fill",
                            kind: .energy, accent: .green, prominent: true
                        )
                    }
                    SolarHistorySection(
                        period: $historyPeriod, series: matchesRequest ? history : [], loading: !matchesRequest || historyLoading,
                        error: matchesRequest ? historyError : nil, range: historyRange,
                        retry: { historyAttempt += 1 }
                    )
                    Text("Panneaux").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        SolarReadingCard(entityID: "sensor.inverter_705000042532_power_ch_1", title: "Abris Nord", symbol: "sun.max.fill", kind: .power, accent: .orange)
                        SolarReadingCard(entityID: "sensor.inverter_705000042532_power_ch_2", title: "Abris Sud", symbol: "sun.max.fill", kind: .power, accent: .orange)
                        SolarReadingCard(entityID: "sensor.inverter_704000328490_power_ch_1", title: "Gauche", symbol: "sun.max.fill", kind: .power, accent: .orange)
                        SolarReadingCard(entityID: "sensor.inverter_704000328490_power_ch_2", title: "Droite", symbol: "sun.max.fill", kind: .power, accent: .orange)
                    }
                    Text("Micro-onduleurs").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    VStack(spacing: 12) {
                        SolarReadingCard(entityID: "sensor.inverter_705000042532_temperature", title: "Abris", symbol: "thermometer.medium", kind: .temperature, accent: .secondary)
                        SolarReadingCard(entityID: "sensor.inverter_704000328490_temperature", title: "Terrain", symbol: "thermometer.medium", kind: .temperature, accent: .secondary)
                    }
                }
                .padding(16)
            }
        }
        .task(id: historyRequest) {
            DBoardPerformance.tabTask(.energy)
            DBoardPerformance.event("TabEnergyHistoryTask")
            await loadHistory(request: historyRequest)
        }
    }

    @MainActor private func loadHistory(request: SolarHistoryRequest) async {
        guard !Task.isCancelled,
              container.homeOverviewPreferences.preferences.currentPowerEntityID == request.powerEntityID,
              historyPeriod == request.period, historyAttempt == request.attempt else { return }
        displayedHistoryRequest = request
        historyLoading = true
        historyError = nil
        history = []
        let end = Date()
        historyRange = DateInterval(start: end.addingTimeInterval(-Double(request.period.rawValue) * 3_600), end: end)
        do {
            let result = try await historyClient.load(
                connection: container.homeAssistantClient, powerEntityID: request.powerEntityID,
                period: request.period, end: end
            )
            try Task.checkCancellation()
            guard isCurrent(request) else { return }
            history = result
            historyLoading = false
        } catch {
            guard !Task.isCancelled, isCurrent(request) else { return }
            historyError = error.localizedDescription
            historyLoading = false
        }
    }

    private func isCurrent(_ request: SolarHistoryRequest) -> Bool {
        displayedHistoryRequest == request
            && container.homeOverviewPreferences.preferences.currentPowerEntityID == request.powerEntityID
            && historyPeriod == request.period && historyAttempt == request.attempt
    }
}

private enum SolarReadingKind {
    case power, energy, temperature
}

/// Display-only conversion: missing data or missing units never become a fabricated zero.
private struct SolarReading {
    let value: Double?
    let unit: String?
    let notice: String?

    init(entity: HAEntity?, kind: SolarReadingKind) {
        guard let entity else {
            value = nil; unit = nil; notice = "Entité introuvable"
            return
        }
        guard entity.availability == .available else {
            value = nil; unit = nil
            notice = entity.availability == .unavailable ? "Indisponible" : "État inconnu"
            return
        }
        guard let raw = Double(entity.state), raw.isFinite else {
            value = nil; unit = nil; notice = "Valeur non numérique"
            return
        }
        guard let declaredUnit = entity.unitOfMeasurement?.trimmingCharacters(in: .whitespacesAndNewlines), !declaredUnit.isEmpty else {
            value = nil; unit = nil; notice = "Unité non renseignée"
            return
        }
        switch (kind, declaredUnit) {
        case (.power, "W"):
            value = raw; unit = "W"; notice = nil
        case (.power, "kW"):
            let converted = raw * 1_000
            value = converted.isFinite ? converted : nil
            unit = "W"; notice = converted.isFinite ? nil : "Valeur invalide"
        case (.energy, "kWh"):
            value = raw; unit = "kWh"; notice = nil
        case (.energy, "Wh"):
            value = raw / 1_000; unit = "kWh"; notice = nil
        case (.temperature, _):
            value = raw; unit = declaredUnit; notice = nil
        default:
            value = nil; unit = declaredUnit; notice = "Unité non prise en charge : \(declaredUnit)"
        }
    }
}

private struct SolarReadingCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let entityID: String
    let title: String
    let symbol: String
    let kind: SolarReadingKind
    let accent: Color
    var prominent = false

    var body: some View {
        let reading = SolarReading(entity: container.entityStore.entity(id: entityID), kind: kind)
        VStack(alignment: .leading, spacing: prominent ? 12 : 8) {
            Label(title, systemImage: symbol)
                .font(prominent ? .headline : .subheadline.weight(.semibold))
                .foregroundStyle(reading.value == nil ? Color.secondary : accent)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    number(reading)
                    if reading.value != nil, let unit = reading.unit {
                        Text(unit).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    number(reading)
                    if reading.value != nil, let unit = reading.unit {
                        Text(unit).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    }
                }
            }
            if let notice = reading.notice {
                Text(notice).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(LayoutTokens.cardPadding)
        .glassEffect(
            .regular.tint(kind != .temperature && (reading.value ?? 0) > 0 ? accent.opacity(0.18) : nil),
            in: .rect(cornerRadius: LayoutTokens.cardRadius)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(reading.value.map { "\($0.formatted()) \(reading.unit ?? "")" } ?? "Valeur inconnue, \(reading.notice ?? "")")
    }

    private func number(_ reading: SolarReading) -> some View {
        Text(reading.value.map { $0.formatted(.number.precision(.fractionLength(0...3))) } ?? "—")
            .font(prominent && !dynamicTypeSize.isAccessibilitySize ? .system(size: 36, weight: .bold, design: .rounded) : .title2.bold())
            .monospacedDigit()
            .foregroundStyle(.primary)
    }
}

private struct SolarHistoryRequest: Equatable {
    let powerEntityID: String
    let period: SolarHistoryPeriod
    let attempt: Int
}

private struct SolarHistorySection: View {
    @Binding var period: SolarHistoryPeriod
    let series: [SolarHistorySeries]
    let loading: Bool
    let error: String?
    let range: DateInterval
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Historique solaire").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Picker("Période historique", selection: $period) {
                ForEach(SolarHistoryPeriod.allCases) { period in Text(period.title).tag(period) }
            }
            .pickerStyle(.segmented)
            Text(period == .week ? "Moyennes horaires Recorder" : "Mesures enregistrées par Home Assistant")
                .font(.caption).foregroundStyle(.secondary)
            if loading {
                ProgressView("Chargement de l’historique…")
                    .frame(maxWidth: .infinity, minHeight: 100)
            } else if let error {
                Text(error).font(.subheadline).foregroundStyle(.secondary)
                retryButton
            } else {
                SolarHistoryChart(title: "Puissance solaire", unit: "W", series: series.filter { $0.group == 0 }, range: range)
                SolarHistoryChart(title: "Comparaison des panneaux", unit: "W", series: series.filter { $0.group == 1 }, range: range)
                SolarHistoryChart(title: "Températures", unit: "°C", series: series.filter { $0.group == 2 }, range: range)
                if series.contains(where: { $0.notice != nil || $0.points.isEmpty }) {
                    retryButton
                }
            }
        }
    }

    private var retryButton: some View {
        HStack {
            Spacer(minLength: 0)
            Button(action: retry) {
                Label("Réessayer", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 4)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            Spacer(minLength: 0)
        }
    }
}

private struct SolarHistoryChart: View {
    let title: String
    let unit: String
    let series: [SolarHistorySeries]
    let range: DateInterval
    private let palette: [Color] = [.orange, .cyan, .mint, .purple]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            if series.allSatisfy({ $0.points.isEmpty }) {
                Text("Aucune donnée exploitable sur cette période.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 100, alignment: .leading)
            } else {
                Chart {
                    ForEach(series) { item in
                        ForEach(item.points) { point in
                            LineMark(
                                x: .value("Date", point.date), y: .value(unit, point.value),
                                series: .value("Segment", "\(item.id)#\(point.segment)")
                            )
                            .foregroundStyle(by: .value("Série", item.name))
                            .interpolationMethod(.monotone)
                            .symbol(.circle).symbolSize(3)
                        }
                    }
                }
                .chartXScale(domain: range.start...range.end)
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                .chartYAxisLabel(unit)
                .chartForegroundStyleScale(domain: series.map(\.name), range: Array(palette.prefix(series.count)))
                .chartLegend(position: .bottom, alignment: .leading, spacing: 8)
                .frame(height: 200)
            }
            ForEach(series.filter { $0.notice != nil }) { item in
                Text("\(item.name) : \(item.notice ?? "")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: LayoutTokens.cardRadius))
    }
}
