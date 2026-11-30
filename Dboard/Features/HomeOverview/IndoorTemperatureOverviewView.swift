import SwiftUI

/// Uses the six user-confirmed room associations; no inference from sensor names.
struct IndoorTemperatureOverviewView: View {
    var isPresentedAsSheet = true
    @Environment(AppContainer.self) private var container
    @Environment(\.colorScheme) private var colorScheme

    private var readings: [IndoorTemperatureSnapshot] {
        IndoorTemperatureRoom.rooms.map { room in
            IndoorTemperatureSnapshot(
                room: room,
                temperature: container.entityStore.entity(id: room.temperatureID),
                humidity: container.entityStore.entity(id: room.humidityID)
            )
        }
    }

    var body: some View {
        if isPresentedAsSheet {
            DboardSheetContainer(title: "Climat intérieur") { content }
                .presentationDetents([.medium, .large])
        } else {
            content
        }
    }

    private var content: some View {
        let readings = self.readings
        let summary = IndoorTemperatureSummary(readings: readings)
        return ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                hero(summary)
                Text("Votre intérieur").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 14)], spacing: 14) {
                    ForEach(readings) { reading in room(reading) }
                }
                coverage(summary)
            }
            .padding(20)
        }
        .background {
            LinearGradient(
                colors: [summary.color.opacity(colorScheme == .dark ? 0.22 : 0.10),
                         Color(.systemBackground), Color.cyan.opacity(colorScheme == .dark ? 0.10 : 0.04)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ).ignoresSafeArea()
        }
    }

    private func hero(_ reading: IndoorTemperatureSummary) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Label("MOYENNE INTÉRIEURE", systemImage: "house.fill")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Image(systemName: "thermometer.medium").font(.title2).foregroundStyle(reading.color)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(reading.temperatureText)
                    .font(.system(size: 64, weight: .light, design: .rounded))
                    .monospacedDigit().minimumScaleFactor(0.45).lineLimit(1)
                    .accessibilityLabel("Température moyenne intérieure : \(reading.temperatureText)")
                Text(reading.comfort).font(.title3.weight(.semibold)).foregroundStyle(reading.color)
                Text(reading.coverage)
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 18) {
                    extreme("Plus chaude", symbol: "thermometer.high", value: reading.hottest)
                    extreme("Plus froide", symbol: "thermometer.low", value: reading.coldest)
                }
                VStack(alignment: .leading, spacing: 16) {
                    extreme("Plus chaude", symbol: "thermometer.high", value: reading.hottest)
                    extreme("Plus froide", symbol: "thermometer.low", value: reading.coldest)
                }
            }
            Label("Écart thermique : \(reading.spread)", systemImage: "arrow.up.arrow.down")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(reading.celsius == nil ? nil : reading.color.opacity(0.20)), in: .rect(cornerRadius: 26))
    }

    private func extreme(_ title: String, symbol: String, value: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: symbol).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(value ?? "Comparaison indisponible").font(.subheadline.weight(.medium))
            if value == nil { Text("Deux mesures exploitables au minimum").font(.caption2).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func coverage(_ summary: IndoorTemperatureSummary) -> some View {
        if summary.validCount < summary.totalCount {
            Label {
                Text("Synthèse partielle : \(summary.totalCount - summary.validCount) pièce(s) sans température exploitable. Elles restent affichées ci-dessus.")
                    .font(.footnote)
            } icon: { Image(systemName: "info.circle") }
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func room(_ reading: IndoorTemperatureSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: reading.symbol)
                    .font(.title2).foregroundStyle(reading.color).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(reading.name).font(.headline)
                    Text(reading.comfort).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(reading.temperatureText).font(.system(.largeTitle, design: .rounded, weight: .medium)).monospacedDigit()
                Spacer(minLength: 8)
                if let humidity = reading.humidityText {
                    Label(humidity, systemImage: "humidity.fill")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                }
            }
            if let issue = reading.issue {
                Label(issue, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(reading.celsius == nil ? nil : reading.color.opacity(0.24)), in: .rect(cornerRadius: 22))
    }
}

private struct IndoorTemperatureRoom {
    let name: String
    let temperatureID: String
    let humidityID: String
    let symbol: String

    static let rooms: [Self] = [
        .init(name: "Salon", temperatureID: "sensor.temperature_salon", humidityID: "sensor.humidite_salon", symbol: "sofa.fill"),
        .init(name: "Buanderie", temperatureID: "sensor.temperature_buanderie", humidityID: "sensor.humidite_buanderie", symbol: "washer.fill"),
        .init(name: "Salle de bain", temperatureID: "sensor.temperature_sdb", humidityID: "sensor.humidite_sdb", symbol: "shower.fill"),
        .init(name: "Chambre parentale", temperatureID: "sensor.temperature_chambre_parentale", humidityID: "sensor.humidite_chambre_parentale", symbol: "bed.double.fill"),
        .init(name: "Chambre Louis", temperatureID: "sensor.temperature_louis", humidityID: "sensor.humidite_louis", symbol: "bed.single.fill"),
        .init(name: "Chambre Samuel", temperatureID: "sensor.temperature_samuel", humidityID: "sensor.humidite_samuel", symbol: "bed.single.fill")
    ]
}

private struct IndoorTemperatureSummary {
    let celsius: Double?
    let validCount: Int
    let totalCount: Int
    let hottest: String?
    let coldest: String?
    let spread: String

    init(readings: [IndoorTemperatureSnapshot]) {
        let valid = readings.filter { $0.celsius != nil }
        validCount = valid.count
        totalCount = readings.count
        let values = valid.compactMap(\.celsius)
        celsius = values.isEmpty ? nil : values.reduce(0) { $0 + $1 / Double(values.count) }
        if valid.count >= 2, let low = values.min(), let high = values.max() {
            func description(_ value: Double) -> String {
                let names = valid.filter { $0.celsius == value }.map(\.name)
                let title = names.count == valid.count ? "Toutes les pièces mesurées" : names.joined(separator: ", ")
                return "\(title) · \(value.formatted(.number.precision(.fractionLength(0...1)))) °C"
            }
            hottest = description(high)
            coldest = description(low)
            spread = "\((high - low).formatted(.number.precision(.fractionLength(0...1)))) °C"
        } else {
            hottest = nil; coldest = nil; spread = "Données insuffisantes"
        }
    }
    var temperatureText: String {
        celsius.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) °C" } ?? "—"
    }
    var coverage: String { "\(validCount) / \(totalCount) pièces mesurées" }
    var comfort: String { IndoorTemperatureSnapshot.comfort(celsius) }
    var color: Color { IndoorTemperatureSnapshot.color(celsius) }
}

private struct IndoorTemperatureSnapshot: Identifiable {
    let id: String
    let name: String
    let symbol: String
    let temperatureText: String
    let celsius: Double?
    let humidityText: String?
    let issue: String?

    init(room: IndoorTemperatureRoom, temperature: HAEntity?, humidity: HAEntity?) {
        id = room.temperatureID
        name = room.name
        symbol = room.symbol
        let value = Self.number(temperature)
        let unit = temperature?.unitOfMeasurement
        if let value {
            temperatureText = "\(Self.format(value)) \(unit ?? "· unité non fournie")"
        } else { temperatureText = "—" }
        let normalized: Double?
        if let value {
            switch unit {
            case "°C": normalized = value
            case "°F": normalized = (value - 32) / 9 * 5
            case "K": normalized = value - 273.15
            default: normalized = nil
            }
        } else { normalized = nil }
        celsius = normalized.flatMap { $0.isFinite ? $0 : nil }
        if temperature == nil { issue = "Source introuvable" }
        else if temperature?.state == "unavailable" { issue = "Capteur indisponible" }
        else if temperature?.state == "unknown" { issue = "Température inconnue" }
        else if value == nil { issue = "Valeur non numérique · exclue de la synthèse" }
        else if celsius == nil { issue = "Unité absente ou non prise en charge · synthèse indisponible" }
        else { issue = nil }
        if let value = Self.number(humidity), humidity?.unitOfMeasurement == "%", (0...100).contains(value) {
            humidityText = "\(Self.format(value)) %"
        } else { humidityText = nil }
    }

    var comfort: String { Self.comfort(celsius) }
    var color: Color { Self.color(celsius) }
    static func comfort(_ celsius: Double?) -> String {
        guard let celsius else { return "Confort non déterminé" }
        switch celsius {
        case ..<19: return "Intérieur frais"
        case ..<25: return "Confortable"
        case ..<28: return "Intérieur chaud"
        default: return "Intérieur très chaud"
        }
    }
    static func color(_ celsius: Double?) -> Color {
        guard let celsius else { return .secondary }
        switch celsius {
        case ..<19: return .blue
        case ...21: return .green
        default: return .orange
        }
    }
    private static func number(_ entity: HAEntity?) -> Double? {
        guard let entity, entity.availability == .available,
              let value = Double(entity.state), value.isFinite else { return nil }
        return value
    }
    private static func format(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)))
    }
}
