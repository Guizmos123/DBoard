import Foundation
import Observation

@MainActor
@Observable
final class DashboardTabStatus {
    nonisolated enum Emphasis: Equatable, Sendable {
        case normal
        case attention
        case critical
        case unavailable
    }

    nonisolated struct Indicator: Equatable, Sendable {
        let symbol: String
        let badge: String?
        let accessibilityLabel: String
        let emphasis: Emphasis
    }

    private(set) var lights = Indicator(
        symbol: "lightbulb",
        badge: nil,
        accessibilityLabel: "Lumières, état indisponible",
        emphasis: .unavailable
    )
    private(set) var security = Indicator(
        symbol: "shield.slash",
        badge: nil,
        accessibilityLabel: "État de sécurité indisponible",
        emphasis: .unavailable
    )

    private let overviewStore = HomeOverviewStore()

    /// Ephemeral, comparable inputs, read directly from the canonical store.
    /// Unused preference fields and entity metadata do not affect badge calculation.
    struct Input: Equatable {
        let entities: [String: HAEntity]
        let preferences: HomeOverviewPreferences
    }

    struct Inputs: Equatable {
        let lights: Input
        let security: Input
    }

    static func inputs(
        entity: (String) -> HAEntity?, preferences: HomeOverviewPreferences
    ) -> Inputs {
        var lightPreferences = HomeOverviewPreferences.defaults
        lightPreferences.lightsGroupID = preferences.lightsGroupID
        lightPreferences.includedLightIDs = preferences.includedLightIDs
        lightPreferences.excludedLightIDs = preferences.excludedLightIDs

        // Match the fixed Security page sources, independently of Home customizations.
        let securityPreferences = HomeOverviewPreferences.defaults

        return Inputs(
            lights: Input(
                entities: projectedEntities(
                    groupIDs: [preferences.lightsGroupID], extraIDs: preferences.includedLightIDs,
                    excludedIDs: preferences.excludedLightIDs, entity: entity
                ), preferences: lightPreferences
            ),
            security: Input(
                entities: projectedEntities(
                    groupIDs: [securityPreferences.doorsGroupID, securityPreferences.windowsGroupID],
                    extraIDs: [securityPreferences.alarmEntityID],
                    entity: entity
                ), preferences: securityPreferences
            )
        )
    }

    private static func projectedEntities(
        groupIDs: [String], extraIDs: [String], excludedIDs: [String] = [],
        entity: (String) -> HAEntity?
    ) -> [String: HAEntity] {
        var result: [String: HAEntity] = [:]
        var memberIDs = Set(extraIDs)
        for id in groupIDs {
            guard let source = entity(id) else { continue }
            let members = source.attributes["entity_id"]?.arrayValue?.compactMap(\.stringValue) ?? []
            memberIDs.formUnion(members)
            result[id] = HAEntity(
                entityID: id, state: source.state,
                attributes: ["entity_id": .array(members.map(JSONValue.string))]
            )
        }
        for id in memberIDs.subtracting(excludedIDs) where result[id] == nil {
            guard let source = entity(id) else { continue }
            result[id] = HAEntity(entityID: id, state: source.state, attributes: [:])
        }
        return result
    }

    func refresh(entities: [String: HAEntity], preferences: HomeOverviewPreferences) {
        refresh(inputs: Self.inputs(entity: { entities[$0] }, preferences: preferences))
    }

    func refresh(inputs: Inputs) {
        refreshLights(inputs.lights)
        refreshSecurity(inputs.security)
    }

    func refreshLights(_ input: Input) {
        let preferences = input.preferences
        let summary = overviewStore.countSummary(
            title: "Lumières", groupID: preferences.lightsGroupID,
            entities: input.entities, includedIDs: preferences.includedLightIDs,
            excludedIDs: preferences.excludedLightIDs
        )
        let indicator = Self.lightsIndicator(from: summary)
        if lights != indicator { lights = indicator }
    }

    func refreshSecurity(_ input: Input) {
        let groupIDs = [input.preferences.doorsGroupID, input.preferences.windowsGroupID]
        var memberIDs = Set<String>()
        var unknownCount = 0
        for id in groupIDs {
            guard let group = input.entities[id] else { unknownCount += 1; continue }
            let members = group.attributes["entity_id"]?.arrayValue?.compactMap(\.stringValue) ?? []
            memberIDs.formUnion(members)
            if members.isEmpty || group.availability != .available { unknownCount += 1 }
        }
        var opened = 0
        var closed = 0
        for id in memberIDs {
            guard let entity = input.entities[id], entity.availability == .available else {
                unknownCount += 1
                continue
            }
            if entity.state == "on" { opened += 1 }
            else if ["off", "closed"].contains(entity.state) { closed += 1 }
            else { unknownCount += 1 }
        }
        let openings = HomeCountSummary(
            title: "Ouvrants", activeCount: opened, inactiveCount: closed,
            unknownCount: unknownCount, entities: [],
            level: opened > 0 ? .attention : (unknownCount > 0 ? .unknown : .normal),
            fallbackState: nil
        )
        let alarm = overviewStore.alarm(entityID: input.preferences.alarmEntityID, entities: input.entities)
        let indicator = Self.securityIndicator(alarm: alarm, openings: openings)
        if security != indicator { security = indicator }
    }

    func indicator(for kind: DashboardPageKind, fallbackSymbol: String, title: String) -> Indicator {
        switch kind {
        case .lights: lights
        case .security: security
        default: .init(symbol: fallbackSymbol, badge: nil, accessibilityLabel: title, emphasis: .normal)
        }
    }

    private static func lightsIndicator(from summary: HomeCountSummary) -> Indicator {
        guard let activeCount = summary.activeCount else {
            return .init(
                symbol: "lightbulb.slash",
                badge: nil,
                accessibilityLabel: "Lumières, état indisponible",
                emphasis: .unavailable
            )
        }
        guard activeCount > 0 else {
            let label = summary.unknownCount > 0
                ? "Lumières, aucune allumée, \(summary.unknownCount) indisponible(s)"
                : "Lumières, aucune allumée"
            return .init(symbol: "lightbulb", badge: nil, accessibilityLabel: label, emphasis: summary.unknownCount > 0 ? .unavailable : .normal)
        }
        let badge = activeCount > 99 ? "99+" : activeCount.formatted()
        let unavailable = summary.unknownCount > 0 ? ", \(summary.unknownCount) indisponible(s)" : ""
        let activeDescription = activeCount == 1 ? "1 allumée" : "\(activeCount) allumées"
        return .init(
            symbol: "lightbulb.fill",
            badge: badge,
            accessibilityLabel: "Lumières, \(activeDescription)\(unavailable)",
            emphasis: .attention
        )
    }

    private static func securityIndicator(
        alarm: HomeAlarmSummary,
        openings: HomeCountSummary
    ) -> Indicator {
        if alarm.state == "triggered" {
            return .init(symbol: "exclamationmark.shield.fill", badge: "!", accessibilityLabel: "Sécurité, alarme déclenchée", emphasis: .critical)
        }
        if let opened = openings.activeCount, opened > 0 {
            let openingDescription = opened == 1 ? "1 ouvrant ouvert" : "\(opened) ouvrants ouverts"
            return .init(
                symbol: "exclamationmark.shield.fill",
                badge: opened > 99 ? "99+" : String(opened),
                accessibilityLabel: "Sécurité, \(openingDescription)",
                emphasis: .attention
            )
        }
        if alarm.level == .unknown || openings.unknownCount > 0 || openings.activeCount == nil {
            return .init(symbol: "shield.slash", badge: nil, accessibilityLabel: "État de sécurité indisponible", emphasis: .unavailable)
        }
        return .init(symbol: "shield.checkered", badge: nil, accessibilityLabel: "Sécurité, situation normale", emphasis: .normal)
    }
}
