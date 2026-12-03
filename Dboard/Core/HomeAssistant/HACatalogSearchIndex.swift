import Foundation

nonisolated struct HACatalogSearchRequest: Hashable, Sendable {
    enum Style: Hashable, Sendable { case browser, picker }
    var text = ""
    var domains: Set<String> = []
    var style: Style = .browser
}

nonisolated struct HACatalogSearchResult: Sendable {
    struct Item: Identifiable, Equatable, Sendable {
        var id: String
        var name: String?
        let domain: String
        init(id: String, name: String?) {
            self.id = id; self.name = name
            domain = String(id.prefix(while: { $0 != "." }))
        }
    }
    struct Category: Identifiable, Sendable {
        var id: String
        var title: String
        var items: [Item]
    }
    var items: [Item] = []
    var domains: [String] = []
    var categories: [Category] = []
    var compatibleCount = 0
}

/// Serial, cancellation-aware CPU work. Only lightweight names/IDs survive indexing;
/// full entities are released after preparation. Both consumers share these orders.
actor HACatalogSearchIndex {
    private var version: UUID?
    private var byID: [HACatalogSearchResult.Item] = []
    private var byName: [HACatalogSearchResult.Item] = []
    private var normalized: [String: String] = [:]
    private var domains: [String] = []

    func discard(version: UUID) {
        guard self.version == version else { return }
        self.version = nil
        byID = []; byName = []; normalized = [:]; domains = []
    }

    func replace(entities: [String: HAEntity], version: UUID) throws {
        try Task.checkCancellation()
        var items: [HACatalogSearchResult.Item] = []
        items.reserveCapacity(entities.count)
        var normalized: [String: String] = [:]
        var domains = Set<String>()
        for (index, entity) in entities.values.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            items.append(.init(id: entity.entityID, name: entity.friendlyName))
            domains.insert(entity.domain)
            normalized[entity.entityID] = Self.normalize("\(entity.friendlyName ?? "") \(entity.entityID)")
        }
        let byID = items.sorted {
            let order = $0.id.localizedStandardCompare($1.id)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        try Task.checkCancellation()
        let byName = items.sorted {
            ($0.name ?? $0.id).localizedStandardCompare($1.name ?? $1.id) == .orderedAscending
        }
        try Task.checkCancellation()
        self.byID = byID; self.byName = byName
        self.normalized = normalized; self.domains = domains.sorted()
        self.version = version
    }

    func search(_ request: HACatalogSearchRequest, version: UUID) throws -> HACatalogSearchResult {
        try Task.checkCancellation()
        guard self.version == version else { throw CancellationError() }
        let query = Self.normalize(request.text)
        var result = HACatalogSearchResult(domains: domains)
        for (index, item) in (request.style == .browser ? byID : byName).enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            guard request.domains.isEmpty || request.domains.contains(item.domain) else { continue }
            result.compatibleCount += 1
            if !request.text.isEmpty {
                switch request.style {
                case .browser:
                    guard item.id.localizedCaseInsensitiveContains(request.text)
                        || item.name?.localizedCaseInsensitiveContains(request.text) == true else { continue }
                case .picker:
                    guard normalized[item.id]?.contains(query) == true else { continue }
                }
            }
            result.items.append(item)
        }
        if request.style == .browser {
            result.categories = Dictionary(grouping: result.items) {
                Self.domainTitles[$0.domain] == nil ? "__other" : $0.domain
            }.map { .init(id: $0.key, title: Self.domainTitles[$0.key] ?? "Autres", items: $0.value) }
            .sorted {
                if $0.id == "__other" { return false }
                if $1.id == "__other" { return true }
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        }
        try Task.checkCancellation()
        return result
    }

    private static func normalize(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static let domainTitles: [String: String] = [
        "light": "Lumières", "sensor": "Capteurs", "binary_sensor": "Capteurs binaires",
        "switch": "Interrupteurs", "automation": "Automatisations", "camera": "Caméras",
        "climate": "Climatisation", "media_player": "Médias", "update": "Mises à jour",
        "cover": "Ouvrants", "alarm_control_panel": "Alarmes", "calendar": "Calendriers",
        "weather": "Météo", "scene": "Scènes", "script": "Scripts", "fan": "Ventilateurs",
        "lock": "Serrures", "person": "Personnes", "device_tracker": "Suivi des appareils",
        "input_boolean": "Interrupteurs virtuels", "input_number": "Valeurs numériques",
        "input_select": "Sélecteurs", "input_text": "Textes", "input_datetime": "Dates et heures",
        "button": "Boutons", "number": "Nombres", "select": "Sélections", "vacuum": "Aspirateurs"
    ]
}

nonisolated struct CatalogSearchTaskID: Hashable, Sendable {
    let request: HACatalogSearchRequest
    let revision: Int
    var metadataRevision: Int? = nil
}
