import Foundation
import Observation

nonisolated enum ActivityCenterState: Equatable, Sendable {
    case loading
    case ready
    case unavailable
    case failed(String)
}

nonisolated enum ActivityFeedSource: String, CaseIterable, Sendable {
    case persistentNotifications
    case mailbox
    case updates
    case calendar
    case preview
}

nonisolated enum ActivitySourceState: Equatable, Sendable {
    case notStarted
    case loading
    case available
    case stale
    case unsupported
    case failed(String)
}

@MainActor
@Observable
final class ActivityCenterStore {
    private(set) var items: [ActivityItem] = []
    private(set) var state: ActivityCenterState
    private(set) var sourceStates: [ActivityFeedSource: ActivitySourceState] = [:]
    private var snapshots: [ActivityFeedSource: [ActivityItem]] = [:]
    let preferencesStore: ActivityCenterPreferencesStore
    private let persistence: ActivityCenterPersistence

    init(
        state: ActivityCenterState = .unavailable, items: [ActivityItem] = [],
        defaults: UserDefaults = .standard,
        preferencesStore: ActivityCenterPreferencesStore? = nil
    ) {
        self.preferencesStore = preferencesStore ?? ActivityCenterPreferencesStore(defaults: defaults)
        self.persistence = ActivityCenterPersistence(defaults: defaults)
        self.state = state
        receive(items, state: state)
    }

    func receive(_ incoming: [ActivityItem], state: ActivityCenterState = .ready) {
        replaceSnapshot(incoming, from: .preview, state: state == .ready ? .available : .notStarted)
        self.state = state
    }

    func replaceSnapshot(
        _ incoming: [ActivityItem],
        from source: ActivityFeedSource,
        state sourceState: ActivitySourceState = .available
    ) {
        let signpost = DBoardPerformance.begin("ActivityPublish")
        defer { DBoardPerformance.end("ActivityPublish", signpost) }
        if snapshots[source] == incoming && sourceStates[source] == sourceState { return }
        var positions: [ActivityIdentifier: Int] = [:]
        var deduplicated: [ActivityItem] = []
        for item in incoming {
            if let index = positions[item.id] {
                deduplicated[index] = item
            } else {
                positions[item.id] = deduplicated.count
                deduplicated.append(item)
            }
        }
        let prepared = deduplicated.map { item in
            var item = item
            if item.id != MailboxActivity.id, persistence.state(for: item)?.readAt != nil { item.readState = .read }
            return item
        }
        let changed = snapshots[source] != prepared
        guard changed || sourceStates[source] != sourceState else { return }
        if changed { snapshots[source] = prepared }
        sourceStates[source] = sourceState
        rebuild(rebuildItems: changed)
    }

    func setSourceState(_ sourceState: ActivitySourceState, for source: ActivityFeedSource) {
        guard sourceStates[source] != sourceState else { return }
        sourceStates[source] = sourceState
        rebuild(rebuildItems: false)
    }

    func count(for category: ActivityCategory) -> Int {
        visibleItems.count { $0.category == category && $0.resolutionState == .active }
    }

    var attentionCount: Int {
        badgeCount(now: .now)
    }

    func badgeCount(now: Date) -> Int {
        let preferences = preferencesStore.preferences
        guard preferences.showsBadge else { return 0 }
        return countedActivityCount(now: now)
    }

    // Same eligibility rules for the bell and iOS; only their display toggles differ.
    func countedActivityCount(now: Date) -> Int {
        let preferences = preferencesStore.preferences
        return visibleItems.count { item in
            guard item.resolutionState == .active else { return false }
            if preferences.badgeMode == .unread, item.readState == .read { return false }
            switch item.category {
            case .alert: return preferences.badgeIncludesAlerts
            case .update: return preferences.badgeIncludesUpdates
            case .agenda: return preferences.badgeIncludesAgenda && item.date >= now
            }
        }
    }

    var sourceNotices: [String] {
        ActivityFeedSource.allCases.compactMap { source in
            switch sourceStates[source] {
            case .stale: "\(source.title) : données non actualisées"
            case let .failed(message): message
            case .unsupported: source == .calendar ? "Aucun agenda compatible" : nil
            default: nil
            }
        }
    }

    func filtered(by category: ActivityCategory?) -> [ActivityItem] {
        let filtered = category.map { selected in
            visibleItems.filter { $0.category == selected }
        } ?? visibleItems
        return stableSorted(filtered, agendaOnly: category == .agenda)
    }

    func item(id: ActivityIdentifier) -> ActivityItem? {
        items.first { $0.id == id }
    }

    func markRead(id: ActivityIdentifier) {
        guard id != MailboxActivity.id else { return } // HA alone clears this active alert.
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].readState == .unread else { return }
        items[index].readState = .read
        for source in snapshots.keys {
            guard let sourceIndex = snapshots[source]?.firstIndex(where: { $0.id == id }) else { continue }
            snapshots[source]?[sourceIndex].readState = .read
        }
        if let item = items.first(where: { $0.id == id }) { persistence.markRead(item) }
    }

    func hide(id: ActivityIdentifier) {
        guard id != MailboxActivity.id else { return }
        guard let item = item(id: id) else { return }
        persistence.setHidden(true, for: item)
        rebuild()
    }

    func revealAllHidden() { persistence.revealAll(); rebuild() }
    func resetReadStates() {
        persistence.resetReadStates()
        for source in snapshots.keys {
            snapshots[source] = snapshots[source]?.map { value in var copy = value; copy.readState = .unread; return copy }
        }
        rebuild()
    }


    private func rebuild(rebuildItems: Bool = true) {
        if rebuildItems {
            var seen: Set<ActivityIdentifier> = []
            let prepared = ActivityFeedSource.allCases.flatMap { snapshots[$0] ?? [] }.filter {
                seen.insert($0.id).inserted
            }
            if items != prepared { items = prepared }
        }
        let states = sourceStates.values
        if states.contains(.available) || states.contains(.stale) {
            state = .ready
        } else if states.contains(.loading) {
            state = .loading
        } else if let failure = states.compactMap({ value -> String? in
            if case let .failed(message) = value { return message }
            return nil
        }).first {
            state = .failed(failure)
        } else {
            state = .unavailable
        }
    }

    private var visibleItems: [ActivityItem] {
        let preferences = preferencesStore.preferences
        guard preferences.showsNotifications else { return [] }
        return items.filter { item in
            guard item.id == MailboxActivity.id || persistence.state(for: item)?.isHidden != true else { return false }
            switch item.category {
            case .alert: return preferences.showsAlerts
            case .update: return preferences.showsUpdates
            case .agenda: return preferences.showsAgenda
            }
        }
    }

    private func stableSorted(_ values: [ActivityItem], agendaOnly: Bool) -> [ActivityItem] {
        values.enumerated().sorted { lhs, rhs in
            let comparison = compare(lhs.element, rhs.element, agendaOnly: agendaOnly)
            return comparison == .orderedSame ? lhs.offset < rhs.offset : comparison == .orderedAscending
        }.map(\.element)
    }

    private func compare(
        _ lhs: ActivityItem, _ rhs: ActivityItem, agendaOnly: Bool
    ) -> ComparisonResult {
        if agendaOnly {
            return lhs.date == rhs.date ? .orderedSame : (lhs.date < rhs.date ? .orderedAscending : .orderedDescending)
        }
        let leftGroup = sortGroup(lhs)
        let rightGroup = sortGroup(rhs)
        if leftGroup != rightGroup {
            return leftGroup < rightGroup ? .orderedAscending : .orderedDescending
        }
        if lhs.category == .alert, lhs.priority != rhs.priority {
            return lhs.priority.rawValue > rhs.priority.rawValue ? .orderedAscending : .orderedDescending
        }
        if lhs.category == .agenda, lhs.date != rhs.date {
            return lhs.date < rhs.date ? .orderedAscending : .orderedDescending
        }
        if lhs.date != rhs.date {
            return lhs.date > rhs.date ? .orderedAscending : .orderedDescending
        }
        return .orderedSame
    }

    private func sortGroup(_ item: ActivityItem) -> Int {
        switch item.category {
        case .alert: item.priority.requiresAttention ? 0 : 1
        case .update: 2
        case .agenda: 3
        }
    }
}

private extension ActivityFeedSource {
    var title: String {
        switch self {
        case .persistentNotifications: "Alertes"
        case .mailbox: "Boîte aux lettres"
        case .updates: "Mises à jour"
        case .calendar: "Agenda"
        case .preview: "Aperçu"
        }
    }
}
