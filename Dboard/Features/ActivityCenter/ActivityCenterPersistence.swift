import CryptoKit
import Foundation
import Observation

nonisolated struct ActivityCenterPreferences: Codable, Equatable, Sendable {
    var showsNotifications = true
    var showsAppIconBadge = false
    var badgeMode: ActivityBadgeMode = .unread
    var showsAlerts = true
    var showsUpdates = true
    var showsAgenda = true
    var showsBadge = true
    var badgeIncludesAlerts = true
    var badgeIncludesUpdates = true
    var badgeIncludesAgenda = false

    init() {}
    private enum CodingKeys: String, CodingKey {
        case showsNotifications, showsAppIconBadge
        case badgeMode, showsAlerts, showsUpdates, showsAgenda, showsBadge
        case badgeIncludesAlerts, badgeIncludesUpdates, badgeIncludesAgenda
    }
    init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        showsNotifications = try values.decodeIfPresent(Bool.self, forKey: .showsNotifications) ?? true
        showsAppIconBadge = try values.decodeIfPresent(Bool.self, forKey: .showsAppIconBadge) ?? false
        badgeMode = try values.decodeIfPresent(ActivityBadgeMode.self, forKey: .badgeMode) ?? .unread
        showsAlerts = try values.decodeIfPresent(Bool.self, forKey: .showsAlerts) ?? true
        showsUpdates = try values.decodeIfPresent(Bool.self, forKey: .showsUpdates) ?? true
        showsAgenda = try values.decodeIfPresent(Bool.self, forKey: .showsAgenda) ?? true
        showsBadge = try values.decodeIfPresent(Bool.self, forKey: .showsBadge) ?? true
        badgeIncludesAlerts = try values.decodeIfPresent(Bool.self, forKey: .badgeIncludesAlerts) ?? true
        badgeIncludesUpdates = try values.decodeIfPresent(Bool.self, forKey: .badgeIncludesUpdates) ?? true
        badgeIncludesAgenda = try values.decodeIfPresent(Bool.self, forKey: .badgeIncludesAgenda) ?? false
    }
}

nonisolated enum ActivityBadgeMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case unread, active
    var id: String { rawValue }
    var title: String { self == .unread ? "Non consultées" : "Actives" }
}

@MainActor
@Observable
final class ActivityCenterPreferencesStore {
    nonisolated static let storageKey = "activityCenter.preferences.v1"
    private let defaults: UserDefaults
    var preferences: ActivityCenterPreferences { didSet { persist() } }

    init(defaults: UserDefaults = .standard) {
        let signpost = DBoardPerformance.begin("ActivityPersistenceLoad")
        defer { DBoardPerformance.end("ActivityPersistenceLoad", signpost) }
        self.defaults = defaults
        preferences = defaults.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode(ActivityCenterPreferences.self, from: $0) }
            ?? ActivityCenterPreferences()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

nonisolated struct ActivityLocalState: Codable, Equatable, Sendable {
    let revision: String
    var readAt: Date?
    var isHidden: Bool
}

nonisolated struct ActivityStateDocument: Codable, Equatable, Sendable {
    var states: [String: ActivityLocalState] = [:]
}

@MainActor
@Observable
final class ActivityCenterPersistence {
    nonisolated static let storageKey = "activityCenter.localState.v1"
    private let defaults: UserDefaults
    private(set) var document: ActivityStateDocument

    init(defaults: UserDefaults = .standard) {
        let signpost = DBoardPerformance.begin("ActivityPersistenceLoad")
        defer { DBoardPerformance.end("ActivityPersistenceLoad", signpost) }
        self.defaults = defaults
        document = defaults.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode(ActivityStateDocument.self, from: $0) }
            ?? ActivityStateDocument()
    }

    func state(for item: ActivityItem) -> ActivityLocalState? {
        guard let state = document.states[item.id.rawValue], state.revision == item.revisionFingerprint else { return nil }
        return state
    }

    func markRead(_ item: ActivityItem, at date: Date = .now) {
        update(item) { $0.readAt = date }
    }

    func setHidden(_ hidden: Bool, for item: ActivityItem) {
        update(item) { $0.isHidden = hidden }
    }

    func revealAll() {
        for key in document.states.keys { document.states[key]?.isHidden = false }
        persist()
    }

    func resetReadStates() {
        for key in document.states.keys { document.states[key]?.readAt = nil }
        persist()
    }

    private func update(_ item: ActivityItem, mutation: (inout ActivityLocalState) -> Void) {
        var state = self.state(for: item) ?? ActivityLocalState(revision: item.revisionFingerprint, readAt: nil, isHidden: false)
        mutation(&state)
        document.states[item.id.rawValue] = state
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(document) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

extension ActivityItem {
    nonisolated var revisionFingerprint: String {
        var fields = [category.rawValue, source.rawValue, title, summary, detail ?? "", resolutionState.rawValue]
        for key in additionalInformation.keys.sorted() where key != "Progression" {
            fields.append(key); fields.append(additionalInformation[key] ?? "")
        }
        let digest = SHA256.hash(data: Data(fields.joined(separator: "\u{1F}").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
