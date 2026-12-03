import SwiftUI

/// Reads the canonical HA store; forecast requests are tied to sheet lifetime, not state revisions.
struct WeatherOverviewView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.colorScheme) private var colorScheme
    @State private var hourly: [WeatherForecast] = []
    @State private var daily: [WeatherForecast] = []
    @State private var hourlyStatus = "Chargement des prévisions…"
    @State private var dailyStatus = "Chargement des prévisions…"
    @State private var retry = 0

    private var preferences: HomeOverviewPreferences { container.homeOverviewPreferences.preferences }
    private var sourceID: String { preferences.weatherEntityID }
    private var weather: HAEntity? { container.entityStore.entity(id: sourceID) }
    private var isOzan: Bool { sourceID == "weather.ozan" }
    private var night: Bool {
        weather?.state == "clear-night" || weather?.attributes["is_daytime"]?.boolValue == false
            || (isOzan && container.entityStore.entity(id: "sun.sun")?.state == "below_horizon")
    }
    private var accent: Color {
        switch weather?.state {
        case "sunny": .orange
        case "rainy", "pouring", "lightning-rainy": .indigo
        case "clear-night": .indigo
        default: .cyan
        }
    }

    var body: some View {
        DboardSheetContainer(title: "Météo") {
            ScrollView {
                VStack(spacing: 18) {
                    hero
                    forecastSection(title: "Prévisions horaires", rows: hourly, status: hourlyStatus, hourly: true)
                    forecastSection(title: "Prochains jours", rows: daily, status: dailyStatus, hourly: false)
                    if isOzan { precipitation }
                    metrics
                    vigilance
                    Button("Actualiser les prévisions", systemImage: "arrow.clockwise") { retry += 1 }
                        .buttonStyle(.glass).controlSize(.regular)
                }
                .padding(16)
            }
            .background {
                LinearGradient(colors: [accent.opacity(colorScheme == .dark ? 0.32 : 0.17),
                    Color(.systemBackground), night ? Color.indigo.opacity(0.18) : Color.cyan.opacity(0.10)],
                    startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea()
            }
        }
        .presentationDetents([.large])
        .task(id: "\(sourceID)|\(retry)") {
            DBoardPerformance.tabTask(.home)
            hourly = []; daily = []
            hourlyStatus = "Chargement des prévisions…"; dailyStatus = hourlyStatus
            let id = sourceID
            await loadForecast(id: id, type: "hourly")
            guard !Task.isCancelled else { return }
            await loadForecast(id: id, type: "daily")
        }
    }

    private var hero: some View {
        VStack(spacing: 8) {
            Text(isOzan ? "Ozan" : (weather?.friendlyName ?? "Météo")).font(.title2.weight(.medium))
            weatherSymbol(weather?.state, night: night, shadowRadius: 2).font(.system(size: 66)).accessibilityHidden(true)
            Text(currentTemperature).font(.system(size: 76, weight: .thin, design: .rounded))
                .minimumScaleFactor(0.5).lineLimit(1)
            Text(WeatherCondition.label(weather?.state)).font(.title3.weight(.medium))
            Text("Ressenti : \(attribute("apparent_temperature", unit: "temperature_unit"))")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 20)
    }

    private var currentTemperature: String {
        let preferred = sensor(preferences.outdoorTemperatureEntityID)
        if let value = sensorValue(preferred) { return value }
        if isOzan, let value = sensorValue(sensor("sensor.ozan_temperature")) { return value }
        return attribute("temperature", unit: "temperature_unit")
    }

    private func forecastSection(title: String, rows: [WeatherForecast], status: String, hourly: Bool) -> some View {
        glassSection(title) {
            if rows.isEmpty { Text(status).font(.subheadline).foregroundStyle(.secondary) }
            else if hourly {
                ScrollView(.horizontal) {
                    HStack(spacing: 22) {
                        ForEach(rows) { row in
                            VStack(spacing: 10) {
                                Text(row.date, format: .dateTime.hour()).font(.caption)
                                weatherSymbol(row.condition, night: row.isDaytime == false).font(.title3)
                                    .accessibilityLabel(WeatherCondition.label(row.condition))
                                Text(temperature(row.high)).font(.subheadline.bold())
                            }
                        }
                    }.padding(.vertical, 4)
                }.scrollIndicators(.hidden)
            } else {
                let values = rows.flatMap { [$0.low, $0.high].compactMap { $0 } }
                let lower = values.min() ?? 0
                let upper = values.max() ?? 0
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(row.date, format: .dateTime.weekday(.wide)).font(.subheadline.weight(.medium))
                            Spacer()
                            weatherSymbol(row.condition).accessibilityHidden(true)
                            Text("\(temperature(row.low)) / \(temperature(row.high))").font(.subheadline.monospacedDigit())
                        }
                        if let low = row.low, let high = row.high, high >= low {
                            GeometryReader { proxy in
                                let span = max(upper - lower, 1)
                                Capsule().fill(.secondary.opacity(0.12))
                                Capsule().fill(LinearGradient(colors: [.cyan, .orange], startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(4, proxy.size.width * (high - low) / span))
                                    .offset(x: proxy.size.width * (low - lower) / span)
                            }.frame(height: 5).accessibilityHidden(true)
                        }
                        Text(WeatherCondition.label(row.condition)).font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }
        }
    }

    private func weatherSymbol(_ condition: String?, night: Bool = false, shadowRadius: CGFloat = 0.8) -> some View {
        Image(systemName: WeatherCondition.symbol(condition, night: night))
            .symbolRenderingMode(.multicolor)
            .shadow(color: colorScheme == .light ? Color(red: 0.19, green: 0.28, blue: 0.38).opacity(0.55) : .clear,
                    radius: shadowRadius, y: colorScheme == .light ? shadowRadius / 2 : 0)
    }

    private var precipitation: some View {
        let entity = sensor("sensor.ozan_next_rain")
        let reference = HAISO8601.date(entity?.attributes["forecast_time_ref"])
        let entries = (entity?.attributes["1_hour_forecast"]?.objectValue ?? [:])
            .compactMap { key, value -> RainMinute? in
                guard let minute = Int(key.replacingOccurrences(of: " min", with: "")),
                      let description = value.stringValue else { return nil }
                return RainMinute(minute: minute, description: description)
            }.sorted { $0.minute < $1.minute }
        let fresh = reference.map { Date().timeIntervalSince($0) >= -300 && Date().timeIntervalSince($0) < 3600 } ?? false
        return glassSection("Précipitations · prochaine heure") {
            if let date = HAISO8601.date(entity.map { .string($0.state) }), date >= Date(), fresh {
                Text("Prochaine pluie : \(date.formatted(date: .omitted, time: .shortened))").font(.subheadline)
            } else { Text("Horaire de pluie indisponible").font(.subheadline).foregroundStyle(.secondary) }
            if !entries.isEmpty, fresh {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        ForEach(entries) { entry in
                            VStack(spacing: 6) {
                                Text("+\(entry.minute) min").font(.caption.bold())
                                Text(entry.description).font(.caption).multilineTextAlignment(.center)
                            }.frame(width: 85)
                        }
                    }
                }.scrollIndicators(.hidden)
                if let reference { Text("Prévision de \(reference.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary) }
            } else { Text("Chronologie indisponible ou périmée").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var metrics: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            metric("Humidité", symbol: "humidity.fill", value: ozanValue("humidity") ?? attribute("humidity", fixedUnit: "%"))
            metric("Vent", symbol: "wind", value: attribute("wind_speed", unit: "wind_speed_unit"), detail: "Rafales : \(attribute("wind_gust_speed", unit: "wind_speed_unit"))")
            metric("Pression", symbol: "barometer", value: attribute("pressure", unit: "pressure_unit"))
            metric("UV", symbol: "sun.max.fill", value: ozanValue("uv") ?? attribute("uv_index"))
            metric("Nuages", symbol: "cloud.fill", value: ozanValue("cloud_cover") ?? attribute("cloud_coverage", fixedUnit: "%"))
            if isOzan {
                metric("Pluie du jour", symbol: "drop.fill", value: ozanValue("daily_precipitation") ?? "— · Indisponible")
                metric("Risque de pluie", symbol: "cloud.rain.fill", value: ozanValue("rain_chance") ?? "— · Indisponible")
                metric("Neige / Gel", symbol: "snowflake", value: ozanValue("snow_chance") ?? "— · Indisponible", detail: "Gel : \(ozanValue("freeze_chance") ?? "— · Indisponible")")
            }
        }
    }

    private var vigilance: some View {
        let entity = sensor("sensor.01_weather_alert")
        let level = WeatherWarning(entity?.state)
        let risks = (entity?.attributes ?? [:]).keys.sorted().compactMap { key -> String? in
            guard let value = entity?.attributes[key]?.stringValue,
                  WeatherWarning(value).known else { return nil }
            return "\(key) : \(value)"
        }
        return glassSection("Vigilance Météo-France · Ain", tint: level.color) {
            Label(level.label, systemImage: level.known ? "exclamationmark.shield.fill" : "questionmark.circle")
                .font(.headline).foregroundStyle(level.color)
            ForEach(risks, id: \.self) { Text($0).font(.subheadline) }
        }
    }

    private func metric(_ title: String, symbol: String, value: String, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: symbol).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 105, alignment: .topLeading).padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    private func glassSection<Content: View>(_ title: String, tint: Color? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            content()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .glassEffect(.regular.tint(tint?.opacity(0.12)), in: .rect(cornerRadius: 22))
    }

    private func sensor(_ id: String) -> HAEntity? { container.entityStore.entity(id: id) }
    private func sensorValue(_ entity: HAEntity?) -> String? {
        guard let entity, entity.availability == .available, let number = WeatherForecast.number(.string(entity.state)) else { return nil }
        return display(number, unit: entity.unitOfMeasurement)
    }
    private func ozanValue(_ suffix: String) -> String? { isOzan ? sensorValue(sensor("sensor.ozan_\(suffix)")) : nil }
    private func attribute(_ key: String, unit: String? = nil, fixedUnit: String? = nil) -> String {
        guard let weather, weather.availability == .available,
              let number = WeatherForecast.number(weather.attributes[key]) else { return "— · Indisponible" }
        return display(number, unit: fixedUnit ?? unit.flatMap { weather.attributes[$0]?.stringValue })
    }
    private func temperature(_ value: Double?) -> String {
        guard let value else { return "—" }
        return display(value, unit: weather?.attributes["temperature_unit"]?.stringValue)
    }
    private func display(_ value: Double, unit: String?) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0...1)))) \(unit ?? "(unité non fournie)")"
    }

    private func loadForecast(id: String, type: String) async {
        do {
            let rows = try await HAWeatherForecastClient.load(connection: container.homeAssistantClient, entityID: id, type: type)
            try Task.checkCancellation()
            guard sourceID == id else { return }
            if type == "hourly" { hourly = rows; hourlyStatus = "Prévisions horaires indisponibles" }
            else { daily = rows; dailyStatus = "Prévisions quotidiennes indisponibles" }
        } catch {
            guard !Task.isCancelled, sourceID == id else { return }
            let message = "Prévisions \(type == "hourly" ? "horaires" : "quotidiennes") indisponibles · \(error is WeatherForecastError ? "réponse HA absente ou incompatible" : "connexion ou service HA inaccessible")"
            if type == "hourly" { hourlyStatus = message } else { dailyStatus = message }
        }
    }
}

private struct RainMinute: Identifiable {
    let minute: Int
    let description: String
    var id: Int { minute }
}

private struct WeatherWarning {
    let label: String
    let color: Color
    let known: Bool
    init(_ state: String?) {
        switch state?.lowercased() {
        case "vert", "green": label = "Vigilance verte"; color = .green; known = true
        case "jaune", "yellow": label = "Vigilance jaune"; color = .yellow; known = true
        case "orange": label = "Vigilance orange"; color = .orange; known = true
        case "rouge", "red": label = "Vigilance rouge"; color = .red; known = true
        default: label = "Vigilance indisponible"; color = .secondary; known = false
        }
    }
}

private enum WeatherCondition {
    static func label(_ state: String?) -> String {
        switch state {
        case "sunny": "Ensoleillé"
        case "clear-night": "Nuit claire"
        case "partlycloudy": "Éclaircies"
        case "cloudy": "Nuageux"
        case "rainy": "Pluvieux"
        case "pouring": "Fortes pluies"
        case "snowy": "Neige"
        case "snowy-rainy": "Pluie et neige"
        case "hail": "Grêle"
        case "fog": "Brouillard"
        case "windy", "windy-variant": "Venteux"
        case "lightning", "lightning-rainy": "Orages"
        case "exceptional": "Conditions exceptionnelles"
        case "unavailable": "Météo indisponible"
        case "unknown", nil: "Conditions inconnues"
        default: "Condition non reconnue"
        }
    }
    static func symbol(_ state: String?, night: Bool = false) -> String {
        switch state {
        case "sunny": "sun.max.fill"
        case "clear-night": "moon.stars.fill"
        case "partlycloudy": night ? "cloud.moon.fill" : "cloud.sun.fill"
        case "rainy", "pouring": "cloud.rain.fill"
        case "snowy", "snowy-rainy": "cloud.snow.fill"
        case "hail": "cloud.hail.fill"
        case "fog": "cloud.fog.fill"
        case "windy", "windy-variant": "wind"
        case "lightning", "lightning-rainy": "cloud.bolt.rain.fill"
        case "cloudy": "cloud.fill"
        default: "questionmark.circle"
        }
    }
}
