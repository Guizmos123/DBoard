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

// Priority order also defines the stable section order in the diagnostic sheet.
nonisolated enum HomeProblemCategory: Int, CaseIterable, Hashable, Sendable {
    case security, hardware, connectivity, unavailable, battery

    var title: String {
        switch self {
        case .security: "Sécurité"
        case .hardware: "Défauts signalés"
        case .connectivity: "Connectivité"
        case .unavailable: "Entités indisponibles"
        case .battery: "Batteries faibles"
        }
    }
}

nonisolated struct HomeProblem: Identifiable, Equatable, Sendable {
    // One confirmed finding per entity, never a guessed identity derived from its name.
    let id: String
    let name: String
    let category: HomeProblemCategory
    let value: String
}

nonisolated struct HomeProblemGroup: Identifiable, Equatable, Sendable {
    var id: HomeProblemCategory { category }
    let category: HomeProblemCategory
    let problems: [HomeProblem]
}

nonisolated struct HomeProblemsReport: Equatable, Sendable {
    let problems: [HomeProblem]
    let groups: [HomeProblemGroup]
    let preview: [HomeProblem]
}

nonisolated enum HomeProblemsState: Equatable, Sendable {
    case loading
    case unavailable(String)
    case ready(HomeProblemsReport)
}

/// Snapshot enumeration, validation, deduplication and sorting never run in SwiftUI layout.
actor HomeProblemsPreparation {
    func prepare(entities: [String: HAEntity], catalog: [String: EntityCatalogEntry]) throws -> HomeProblemsReport {
        var findings: [String: HomeProblem] = [:]
        for (index, entity) in entities.values.enumerated() {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            let entry = catalog[entity.entityID]
            // Hidden is the only explicit ignore marker supplied by the display registry.
            guard entry?.disabled != true, entry?.hidden != true else { continue }
            let name = entity.friendlyName ?? entry?.name ?? entry?.originalName ?? entity.entityID
            if let finding = Self.problem(entity, name: name) { findings[entity.entityID] = finding }
        }
        try Task.checkCancellation()
        let problems = findings.values.sorted {
            if $0.category.rawValue != $1.category.rawValue { return $0.category.rawValue < $1.category.rawValue }
            // Nonlocalized ID comparison is deterministic across snapshots and locales.
            return $0.id < $1.id
        }
        let groups = HomeProblemCategory.allCases.compactMap { category -> HomeProblemGroup? in
            let items = problems.filter { $0.category == category }
            return items.isEmpty ? nil : HomeProblemGroup(category: category, problems: items)
        }
        return HomeProblemsReport(problems: problems, groups: groups, preview: Array(problems.prefix(3)))
    }

    private static func problem(_ entity: HAEntity, name: String) -> HomeProblem? {
        func finding(_ category: HomeProblemCategory, _ value: String) -> HomeProblem {
            HomeProblem(id: entity.entityID, name: name, category: category, value: value)
        }
        // Plex is normally offline when this installation's TV is switched off.
        if entity.state == "unavailable" {
            return entity.entityID == "media_player.plex_tv" ? nil : finding(.unavailable, "Indisponible")
        }
        guard entity.availability == .available else { return nil }
        let deviceClass = entity.attributes["device_class"]?.stringValue
        if entity.domain == "sensor", deviceClass == "battery", entity.unitOfMeasurement == "%",
           let value = Double(entity.state.trimmingCharacters(in: .whitespacesAndNewlines)),
           value.isFinite, (0...100).contains(value), value <= 20 {
            return finding(.battery, value.formatted(.number.precision(.fractionLength(0...1))) + " %")
        }
        guard entity.domain == "binary_sensor" else { return nil }
        if deviceClass == "connectivity", entity.state == "off" {
            return finding(.connectivity, "Déconnecté")
        }
        guard entity.state == "on" else { return nil }
        // Explicit HA device classes only: no heuristics on IDs or friendly names.
        switch deviceClass {
        case "battery": return finding(.battery, "Batterie faible signalée")
        case "problem": return finding(.hardware, "Défaut signalé")
        case "safety": return finding(.security, "Situation dangereuse signalée")
        case "tamper": return finding(.security, "Sabotage détecté")
        case "smoke": return finding(.security, "Fumée détectée")
        case "gas": return finding(.security, "Gaz détecté")
        case "carbon_monoxide": return finding(.security, "Monoxyde de carbone détecté")
        default: return nil
        }
    }
}
