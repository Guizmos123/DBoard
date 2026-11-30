import Foundation

struct WeatherForecast: Identifiable, Sendable {
    let date: Date
    let condition: String?
    let high: Double?
    let low: Double?
    let isDaytime: Bool?
    var id: Date { date }

    nonisolated static func number(_ value: JSONValue?) -> Double? {
        let number: Double?
        switch value {
        case let .number(value): number = value
        case let .string(value): number = Double(value)
        default: number = nil
        }
        return number.flatMap { $0.isFinite ? $0 : nil }
    }
}

enum WeatherForecastError: Error { case unavailable }

@MainActor
enum HAWeatherForecastClient {
    static func load(connection: HomeAssistantClientModel, entityID: String, type: String) async throws -> [WeatherForecast] {
        guard entityID.hasPrefix("weather."), ["hourly", "daily"].contains(type) else { throw WeatherForecastError.unavailable }
        let response = try await connection.sendCommand(type: "call_service", payload: [
            "domain": .string("weather"), "service": .string("get_forecasts"),
            "service_data": .object(["type": .string(type)]),
            "target": .object(["entity_id": .string(entityID)]), "return_response": .bool(true)
        ], timeout: .seconds(15))
        try Task.checkCancellation()
        guard response.success,
              let rows = response.result?.objectValue?["response"]?.objectValue?[entityID]?.objectValue?["forecast"]?.arrayValue else {
            throw WeatherForecastError.unavailable
        }
        // Small, bounded forecast response, decoded once per request, never in a SwiftUI body.
        var seen = Set<Date>()
        let now = Date()
        let earliest = type == "hourly" ? now.addingTimeInterval(-3600) : Calendar.current.startOfDay(for: now)
        return rows.compactMap { value -> WeatherForecast? in
            guard let row = value.objectValue, let date = HAISO8601.date(row["datetime"]),
                  date >= earliest,
                  seen.insert(date).inserted else { return nil }
            return WeatherForecast(date: date, condition: row["condition"]?.stringValue,
                high: WeatherForecast.number(row["temperature"]), low: WeatherForecast.number(row["templow"]),
                isDaytime: row["is_daytime"]?.boolValue)
        }.sorted { $0.date < $1.date }.prefix(type == "hourly" ? 48 : 10).map { $0 }
    }
}
