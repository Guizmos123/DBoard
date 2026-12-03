import Foundation

nonisolated enum HAEntityAvailability: Equatable, Sendable {
    case available, unknown, unavailable
}

struct HAContext: Equatable, Sendable {
    let id: String?
    let parentID: String?
    let userID: String?
}

struct HAEntity: Identifiable, Equatable, Sendable {
    var id: String { entityID }
    let entityID: String
    var state: String
    var attributes: [String: JSONValue]
    var lastChanged: Date?
    var lastUpdated: Date?
    var context: HAContext?

    nonisolated var domain: String { entityID.split(separator: ".", maxSplits: 1).first.map(String.init) ?? entityID }
    nonisolated var friendlyName: String? { attributes["friendly_name"]?.stringValue }
    nonisolated var unitOfMeasurement: String? { attributes["unit_of_measurement"]?.stringValue }
    nonisolated var availability: HAEntityAvailability {
        switch state { case "unknown": .unknown; case "unavailable": .unavailable; default: .available }
    }

    // Home Assistant supports skip on manually updated entities offering a version.
    nonisolated var skippableUpdateVersion: String? {
        guard domain == "update", state == "on",
              attributes["auto_update"]?.boolValue != true,
              attributes["in_progress"]?.boolValue != true,
              let version = attributes["latest_version"]?.stringValue, !version.isEmpty,
              attributes["installed_version"]?.stringValue != version,
              attributes["skipped_version"]?.stringValue != version else { return nil }
        switch attributes["in_progress"] {
        case nil, .null, .bool(false): return version
        default: return nil
        }
    }
}

enum HAISO8601 {
    nonisolated static func date(_ value: JSONValue?) -> Date? {
        guard let string = value?.stringValue else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: string) ?? ISO8601DateFormatter().date(from: string)
    }
}
