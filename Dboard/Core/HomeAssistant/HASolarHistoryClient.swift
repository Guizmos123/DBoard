import Foundation

nonisolated enum SolarHistoryPeriod: Int, CaseIterable, Identifiable, Hashable, Sendable {
    case twelveHours = 12, day = 24, week = 168
    var id: Int { rawValue }
    var title: String { self == .week ? "7 jours" : "\(rawValue) h" }
}

nonisolated struct SolarHistoryPoint: Identifiable, Sendable {
    let id: Int
    let date: Date
    let value: Double
    let segment: Int
}

nonisolated struct SolarHistorySeries: Identifiable, Sendable {
    let id: String
    let name: String
    let group: Int
    let points: [SolarHistoryPoint]
    let notice: String?
}

nonisolated struct SolarHistorySource: Sendable {
    let id: String
    let name: String
    let group: Int
    static func all(powerEntityID: String) -> [Self] { [
        .init(id: powerEntityID, name: "Production", group: 0),
        .init(id: "sensor.inverter_705000042532_power_ch_1", name: "Nord", group: 1),
        .init(id: "sensor.inverter_705000042532_power_ch_2", name: "Sud", group: 1),
        .init(id: "sensor.inverter_704000328490_power_ch_1", name: "Gauche", group: 1),
        .init(id: "sensor.inverter_704000328490_power_ch_2", name: "Droite", group: 1),
        .init(id: "sensor.inverter_705000042532_temperature", name: "Abris", group: 2),
        .init(id: "sensor.inverter_704000328490_temperature", name: "Terrain", group: 2)
    ] }
}

nonisolated enum SolarHistoryError: LocalizedError {
    case malformed, excessive, disconnected
    var errorDescription: String? {
        switch self {
        case .malformed: "Réponse historique Home Assistant non reconnue."
        case .excessive: "Historique trop volumineux pour cette période."
        case .disconnected: "Home Assistant déconnecté ou session modifiée."
        }
    }
}

@MainActor
struct HASolarHistoryClient {
    private let decoder = SolarHistoryDecoder()

    func load(connection: any HAEntityCommanding, powerEntityID: String, period: SolarHistoryPeriod, end: Date) async throws -> [SolarHistorySeries] {
        try Task.checkCancellation()
        guard let session = connection.activeSessionID else { throw SolarHistoryError.disconnected }
        let start = end.addingTimeInterval(-Double(period.rawValue) * 3_600)
        let formatter = ISO8601DateFormatter()
        let sources = SolarHistorySource.all(powerEntityID: powerEntityID)
        var seen = Set<String>()
        let ids = sources.filter { seen.insert($0.id).inserted }.map { JSONValue.string($0.id) }
        var payload: [String: JSONValue] = [
            "start_time": .string(formatter.string(from: start)), "end_time": .string(formatter.string(from: end))
        ]
        var metadata: JSONValue = .array([])
        if period == .week {
            let response = try await connection.sendCommand(
                type: "recorder/get_statistics_metadata", payload: ["statistic_ids": .array(ids)], timeout: .seconds(20)
            )
            guard let result = response.result, result.arrayValue != nil else { throw SolarHistoryError.malformed }
            metadata = result
            try Task.checkCancellation()
            guard connection.activeSessionID == session else { throw SolarHistoryError.disconnected }
            payload["statistic_ids"] = .array(ids)
            payload["period"] = .string("hour")
            payload["types"] = .array([.string("mean")])
        } else {
            payload["entity_ids"] = .array(ids)
            payload["minimal_response"] = .bool(false)
            payload["no_attributes"] = .bool(false)
            payload["significant_changes_only"] = .bool(false)
            payload["include_start_time_state"] = .bool(false)
        }
        let response = try await connection.sendCommand(
            type: period == .week ? "recorder/statistics_during_period" : "history/history_during_period",
            payload: payload, timeout: .seconds(30)
        )
        try Task.checkCancellation()
        guard connection.activeSessionID == session else { throw SolarHistoryError.disconnected }
        guard let result = response.result, result.objectValue != nil else { throw SolarHistoryError.malformed }
        return try await decoder.decode(result: result, metadata: metadata, sources: sources, period: period, start: start, end: end)
    }
}

private actor SolarHistoryDecoder {
    func decode(result: JSONValue, metadata: JSONValue, sources: [SolarHistorySource], period: SolarHistoryPeriod, start: Date, end: Date) throws -> [SolarHistorySeries] {
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let metadataRows = metadata.arrayValue?.compactMap(\.objectValue) ?? []
        var output: [SolarHistorySeries] = []
        for source in sources {
            try Task.checkCancellation()
            let meta = metadataRows.first { $0["statistic_id"]?.stringValue == source.id }
            let unit = meta?["display_unit_of_measurement"]?.stringValue ?? meta?["unit_of_measurement"]?.stringValue
            let rows = result.objectValue?[source.id]?.arrayValue ?? []
            guard rows.count <= 100_000 else { throw SolarHistoryError.excessive }
            var samples: [(date: Date, value: Double?)] = []
            var incompatibleUnit = false
            for (index, row) in rows.enumerated() {
                if index.isMultiple(of: 256) { try Task.checkCancellation() }
                guard let row = row.objectValue else { continue }
                let time = period == .week ? row["start"] : row["lu"] ?? row["last_updated"] ?? row["last_changed"]
                let date: Date?
                if case let .number(timestamp) = time, timestamp.isFinite {
                    date = Date(timeIntervalSince1970: period == .week ? timestamp / 1_000 : timestamp)
                } else if let string = time?.stringValue {
                    date = fractional.date(from: string) ?? iso.date(from: string)
                } else { date = nil }
                guard let date, date >= start, date <= end else { continue }
                let raw = period == .week ? row["mean"] : row["s"] ?? row["state"]
                let value: Double?
                if case let .number(number) = raw { value = number }
                else { value = raw?.stringValue.flatMap(Double.init) }
                let attributes = row["a"]?.objectValue ?? row["attributes"]?.objectValue
                let declaredUnit = period == .week ? unit : attributes?["unit_of_measurement"]?.stringValue
                let converted = convert(value, unit: declaredUnit, temperature: source.group == 2)
                if value?.isFinite == true && converted == nil { incompatibleUnit = true }
                samples.append((date, converted))
            }
            samples.sort { $0.date < $1.date }
            var points: [SolarHistoryPoint] = []
            var segment = 0
            var previousDate: Date?
            let maximumGap: TimeInterval = period == .week ? 5_400 : 1_800
            for sample in samples {
                guard let value = sample.value else { segment += 1; previousDate = nil; continue }
                if let previousDate, sample.date.timeIntervalSince(previousDate) > maximumGap { segment += 1 }
                points.append(.init(id: points.count, date: sample.date, value: value, segment: segment))
                previousDate = sample.date
            }
            // Uniform selection retains the precomputed segment IDs, never reconnecting gaps.
            if points.count > 300 {
                let last = points.count - 1
                points = (0..<300).map { points[Int(Double($0) * Double(last) / 299)] }
            }
            let notice: String?
            if period == .week && meta == nil { notice = "Statistiques Recorder indisponibles" }
            else if incompatibleUnit { notice = "Unité absente ou incompatible : certaines mesures sont exclues" }
            else if points.isEmpty { notice = period == .week ? "Aucune moyenne Recorder disponible" : "Aucune mesure historique disponible" }
            else { notice = nil }
            output.append(.init(id: source.id, name: source.name, group: source.group, points: points, notice: notice))
        }
        return output
    }

    private func convert(_ value: Double?, unit: String?, temperature: Bool) -> Double? {
        guard let value, value.isFinite else { return nil }
        let converted: Double
        if temperature {
            switch unit {
            case "°C": converted = value
            case "°F": converted = (value - 32) * 5 / 9
            case "K": converted = value - 273.15
            default: return nil
            }
        } else {
            switch unit {
            case "W": converted = value
            case "kW": converted = value * 1_000
            default: return nil
            }
        }
        return converted.isFinite ? converted : nil
    }
}
