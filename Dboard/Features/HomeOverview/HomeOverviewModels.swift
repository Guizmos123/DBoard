import Foundation

nonisolated enum HomeOverviewLevel: Equatable, Sendable {
    case normal, active, attention, critical, unknown, offline
}

nonisolated struct HomeEntityStatus: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let state: String
    let availability: HAEntityAvailability
}

nonisolated struct HomeCountSummary: Equatable, Sendable {
    let title: String
    let activeCount: Int?
    let inactiveCount: Int?
    let unknownCount: Int
    let entities: [HomeEntityStatus]
    let level: HomeOverviewLevel
    let fallbackState: String?
}

nonisolated struct HomeAlarmSummary: Equatable, Sendable {
    let state: String
    let label: String
    let level: HomeOverviewLevel
    let isMissing: Bool
}

nonisolated struct HomeCameraFocus: Equatable, Sendable {
    let association: HomeCameraAssociation?
    let cameraExists: Bool
    let detectedAt: Date?
    var isDetection: Bool { detectedAt != nil }
}

nonisolated struct HomeMeasurement: Equatable, Sendable {
    let value: String
    let unit: String?
    let isAvailable: Bool
}
