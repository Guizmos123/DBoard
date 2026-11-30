import Foundation

nonisolated struct ActivityIdentifier: RawRepresentable, Codable, Hashable, Sendable, Identifiable {
    let rawValue: String
    var id: String { rawValue }

    init(rawValue: String) { self.rawValue = rawValue }
}

nonisolated enum ActivityCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case alert
    case update
    case agenda
    var id: String { rawValue }

    var title: String {
        switch self {
        case .alert: "Alertes"
        case .update: "Mises à jour"
        case .agenda: "Agenda"
        }
    }
}

nonisolated enum ActivityPriority: Int, Codable, CaseIterable, Sendable {
    case low
    case normal
    case high
    case critical

    var requiresAttention: Bool { self == .high || self == .critical }
}

nonisolated enum ActivitySource: String, Codable, Sendable {
    case dboard
    case system
    case calendar
    case homeAssistant

    var title: String {
        switch self {
        case .dboard: "Dboard"
        case .system: "Système"
        case .calendar: "Agenda"
        case .homeAssistant: "Home Assistant"
        }
    }
}

nonisolated enum ActivityReadState: String, Codable, Sendable {
    case unread
    case read
}

nonisolated enum ActivityResolutionState: String, Codable, Sendable {
    case active
    case resolved
}

nonisolated enum ActivityTint: String, Codable, Sendable {
    case coral
    case blue
    case lavender
}

nonisolated struct ActivityPresentationMetadata: Codable, Equatable, Sendable {
    let symbol: String
    let tint: ActivityTint
}

nonisolated struct ActivityItem: Identifiable, Codable, Equatable, Sendable {
    let id: ActivityIdentifier
    let category: ActivityCategory
    let source: ActivitySource
    let title: String
    let summary: String
    let detail: String?
    let date: Date
    let priority: ActivityPriority
    var resolutionState: ActivityResolutionState
    var readState: ActivityReadState
    let presentation: ActivityPresentationMetadata
    let additionalInformation: [String: String]

    init(
        id: ActivityIdentifier,
        category: ActivityCategory,
        source: ActivitySource,
        title: String,
        summary: String,
        detail: String? = nil,
        date: Date,
        priority: ActivityPriority = .normal,
        resolutionState: ActivityResolutionState = .active,
        readState: ActivityReadState = .unread,
        presentation: ActivityPresentationMetadata,
        additionalInformation: [String: String] = [:]
    ) {
        self.id = id
        self.category = category
        self.source = source
        self.title = title
        self.summary = summary
        self.detail = detail
        self.date = date
        self.priority = priority
        self.resolutionState = resolutionState
        self.readState = readState
        self.presentation = presentation
        self.additionalInformation = additionalInformation
    }
}
