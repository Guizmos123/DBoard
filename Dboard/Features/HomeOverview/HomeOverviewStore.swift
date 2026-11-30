import Foundation
import Observation

@MainActor
@Observable
final class HomeOverviewStore {
    private(set) var focusedCamera: HomeCameraFocus = .init(association: nil, cameraExists: false, detectedAt: nil)
    private var previousMotionStates: [String: String] = [:]
    private var expiryTask: Task<Void, Never>?
    private var expiryDeadline: Date?
    private var expiryGeneration = UUID()
    private var hasMotionBaseline = false
    private var trackedAssociations: [HomeCameraAssociation] = []
    private var cameraContext: (@MainActor () -> (entities: [String: HAEntity], preferences: HomeOverviewPreferences, synchronized: Bool))?

    func startCameraTracking(
        context: @escaping @MainActor () -> (entities: [String: HAEntity], preferences: HomeOverviewPreferences, synchronized: Bool)
    ) {
        cameraContext = context
    }

    func refresh(
        entities: [String: HAEntity], preferences: HomeOverviewPreferences,
        now: Date = Date(), isSynchronized: Bool = true
    ) {
        let enabled = preferences.cameraAssociations.filter(\.isEnabled)
        let resetsBaseline = !hasMotionBaseline || trackedAssociations != preferences.cameraAssociations
        trackedAssociations = preferences.cameraAssociations
        let transitions = enabled.filter { association in
            !resetsBaseline && isSynchronized
                && previousMotionStates[association.motionEntityID] == "off"
                && entities[association.motionEntityID]?.state == "on"
                && entities[association.cameraEntityID]?.availability == .available
        }
        previousMotionStates = [:]
        if isSynchronized {
            for association in enabled {
                previousMotionStates[association.motionEntityID] = entities[association.motionEntityID]?.state
            }
        }
        hasMotionBaseline = isSynchronized

        guard isSynchronized, preferences.automaticallyFocusesDetectedCamera else {
            cancelExpiry()
            selectDefault(entities: entities, preferences: preferences)
            return
        }
        if let selected = transitions.sorted(by: cameraPriority).first {
            focusedCamera = .init(association: selected, cameraExists: true, detectedAt: now)
            scheduleExpiry(deadline: now.addingTimeInterval(TimeInterval(preferences.detectionHighlightSeconds)), now: now)
            return
        }
        if let detectedAt = focusedCamera.detectedAt,
           let association = enabled.first(where: {
               $0.id == focusedCamera.association?.id
                   && $0.cameraEntityID == focusedCamera.association?.cameraEntityID
                   && $0.motionEntityID == focusedCamera.association?.motionEntityID
           }),
           entities[association.cameraEntityID]?.availability == .available,
           entities[association.motionEntityID]?.availability == .available {
            let deadline = detectedAt.addingTimeInterval(TimeInterval(preferences.detectionHighlightSeconds))
            if deadline > now {
                focusedCamera = .init(association: association, cameraExists: true, detectedAt: detectedAt)
                if expiryDeadline != deadline { scheduleExpiry(deadline: deadline, now: now) }
                return
            }
        }
        cancelExpiry()
        selectDefault(entities: entities, preferences: preferences)
    }

    func stop() {
        cancelExpiry()
        hasMotionBaseline = false
        previousMotionStates = [:]
        if let context = cameraContext?() {
            selectDefault(entities: context.entities, preferences: context.preferences)
        }
        cameraContext = nil
    }

    func countSummary(
        title: String, groupID: String, entities: [String: HAEntity], activeState: String = "on",
        includedIDs: [String] = [], excludedIDs: [String] = []
    ) -> HomeCountSummary {
        guard let group = entities[groupID] else {
            return .init(title: title, activeCount: nil, inactiveCount: nil, unknownCount: 1, entities: [], level: .unknown, fallbackState: "Source introuvable")
        }
        let memberIDs = group.attributes["entity_id"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let selectedIDs = Array(Set(memberIDs + includedIDs).subtracting(excludedIDs)).sorted()
        guard !selectedIDs.isEmpty else {
            let level: HomeOverviewLevel = group.availability == .available
                ? (group.state == activeState ? .active : .normal) : .unknown
            return .init(title: title, activeCount: nil, inactiveCount: nil, unknownCount: group.availability == .available ? 0 : 1, entities: [], level: level, fallbackState: group.state)
        }
        let statuses = selectedIDs.map { status(for: $0, entities: entities) }
        let active = statuses.filter { $0.availability == .available && $0.state == activeState }.count
        let inactive = statuses.filter { $0.availability == .available && $0.state != activeState }.count
        let unknown = statuses.filter { $0.availability != .available }.count
        return .init(
            title: title, activeCount: active, inactiveCount: inactive, unknownCount: unknown,
            entities: statuses, level: active > 0 ? .attention : (unknown > 0 ? .unknown : .normal), fallbackState: nil
        )
    }

    func openings(preferences: HomeOverviewPreferences, entities: [String: HAEntity]) -> HomeCountSummary {
        let groups = [(preferences.doorsGroupID, preferences.includedDoorIDs), (preferences.windowsGroupID, preferences.includedWindowIDs)]
        var ids: [String] = []
        var missingGroups = 0
        for (id, explicit) in groups {
            ids.append(contentsOf: explicit)
            guard let group = entities[id] else { missingGroups += 1; continue }
            let members = group.attributes["entity_id"]?.arrayValue?.compactMap(\.stringValue) ?? []
            if members.isEmpty { ids.append(id) } else { ids.append(contentsOf: members) }
        }
        if preferences.showsAdditionalOpenings { ids.append(contentsOf: preferences.additionalOpeningIDs) }
        ids = Array(Set(ids)).sorted()
        let statuses = ids.map { status(for: $0, entities: entities) }
        let opened = statuses.filter { $0.availability == .available && isOpen($0.state) }.count
        let closed = statuses.filter { $0.availability == .available && !isOpen($0.state) }.count
        let unknown = statuses.filter { $0.availability != .available }.count + missingGroups
        return .init(title: "Ouvrants", activeCount: opened, inactiveCount: closed, unknownCount: unknown, entities: statuses, level: opened > 0 ? .attention : (unknown > 0 ? .unknown : .normal), fallbackState: nil)
    }

    func alarm(entityID: String, entities: [String: HAEntity]) -> HomeAlarmSummary {
        guard let entity = entities[entityID] else { return .init(state: "missing", label: "Source introuvable", level: .unknown, isMissing: true) }
        let mapping: [String: (String, HomeOverviewLevel)] = [
            "disarmed": ("Désarmée", .normal), "armed_home": ("Présence", .active),
            "armed_night": ("Nuit", .active), "armed_away": ("Absence", .active),
            "arming": ("Armement…", .attention), "pending": ("Temporisation", .attention),
            "triggered": ("Alarme déclenchée", .critical), "unavailable": ("Indisponible", .unknown),
            "unknown": ("État inconnu", .unknown)
        ]
        let result = mapping[entity.state] ?? (entity.state, .unknown)
        return .init(state: entity.state, label: result.0, level: result.1, isMissing: false)
    }

    func measurement(_ id: String, entities: [String: HAEntity], fallbackUnit: String? = nil) -> HomeMeasurement {
        guard let entity = entities[id], entity.availability == .available else {
            return .init(value: "—", unit: fallbackUnit, isAvailable: false)
        }
        return .init(value: entity.state, unit: entity.unitOfMeasurement ?? fallbackUnit, isAvailable: true)
    }

    private func selectDefault(entities: [String: HAEntity], preferences: HomeOverviewPreferences) {
        let enabled = preferences.cameraAssociations.filter(\.isEnabled)
        // Keep the configured resting camera even when unavailable; its image view reports
        // the missing/unavailable source instead of silently showing another camera.
        let selected = enabled.first(where: { $0.cameraEntityID == preferences.defaultCameraID })
        // Entity existence is only used for the UI's missing-source state, not media reachability.
        focusedCamera = .init(association: selected, cameraExists: selected.map { entities[$0.cameraEntityID] != nil } ?? false, detectedAt: nil)
    }

    private func cancelExpiry() {
        expiryTask?.cancel()
        expiryTask = nil
        expiryDeadline = nil
        expiryGeneration = UUID()
    }

    private func scheduleExpiry(deadline: Date, now: Date) {
        cancelExpiry()
        expiryDeadline = deadline
        let generation = expiryGeneration
        expiryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSince(now)))) }
            catch { return }
            guard !Task.isCancelled, let self, self.expiryGeneration == generation else { return }
            self.expiryTask = nil
            self.expiryDeadline = nil
            guard let context = self.cameraContext?() else { return }
            self.refresh(
                entities: context.entities, preferences: context.preferences,
                isSynchronized: context.synchronized
            )
        }
    }

    private func status(for id: String, entities: [String: HAEntity]) -> HomeEntityStatus {
        guard let entity = entities[id] else { return .init(id: id, name: id, state: "missing", availability: .unavailable) }
        return .init(id: id, name: entity.friendlyName ?? id, state: entity.state, availability: entity.availability)
    }

    private func isOpen(_ state: String) -> Bool { ["on", "open", "opening"].contains(state) }
    private func cameraPriority(_ lhs: HomeCameraAssociation, _ rhs: HomeCameraAssociation) -> Bool {
        if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
        return lhs.motionEntityID < rhs.motionEntityID
    }
}

/// Independent input scopes shared by the view, camera expiry and observation tests.
/// These dictionaries are small, ephemeral projections, not additional entity stores.
@MainActor
enum HomeOverviewEntityScope {
    static func lights(_ store: HAEntityStore, _ preferences: HomeOverviewPreferences) -> [String: HAEntity] {
        store.projection(ids: preferences.includedLightIDs, groupIDs: [preferences.lightsGroupID],
                         excluding: preferences.excludedLightIDs)
    }

    static func openings(_ store: HAEntityStore, _ preferences: HomeOverviewPreferences) -> [String: HAEntity] {
        store.projection(
            ids: preferences.includedDoorIDs + preferences.includedWindowIDs
                + (preferences.showsAdditionalOpenings ? preferences.additionalOpeningIDs : []),
            groupIDs: [preferences.doorsGroupID, preferences.windowsGroupID]
        )
    }

    static func cameras(_ store: HAEntityStore, _ preferences: HomeOverviewPreferences) -> [String: HAEntity] {
        store.projection(ids: preferences.cameraAssociations.filter(\.isEnabled).flatMap {
            [$0.cameraEntityID, $0.motionEntityID]
        })
    }
}
