import Foundation
import Observation

nonisolated struct DashboardPageConfiguration: Codable, Equatable, Sendable {
    static let currentVersion = 2
    let version: Int
    var pages: [DashboardPage]

    init(version: Int = currentVersion, pages: [DashboardPage]) {
        self.version = version
        self.pages = pages
    }
}

nonisolated struct DashboardPageConfigurationV1: Codable, Sendable {
    let version: Int
    var pages: [DashboardPageV1]
}

nonisolated struct DashboardPageV1: Codable, Sendable {
    let id: String
    var title: String
    var icon: DboardIcon
    var order: Int
    var isVisible: Bool
    let kind: DashboardPageKind

    func migrated() -> DashboardPage {
        DashboardPage(
            id: id, title: title, icon: icon, order: order,
            isVisible: isVisible, kind: kind,
            sections: [.main(for: id)]
        )
    }
}

private nonisolated struct DashboardConfigurationVersion: Decodable {
    let version: Int
}

nonisolated enum DashboardPageStoreError: Error, Equatable, LocalizedError, Sendable {
    case corruptedConfiguration
    case unsupportedVersion(Int)
    case pageNotFound
    case protectedPage
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .corruptedConfiguration: "La configuration des pages est illisible."
        case let .unsupportedVersion(version): "La version de configuration \(version) n’est pas prise en charge."
        case .pageNotFound: "La page demandée est introuvable."
        case .protectedPage: "Cette page système ne peut pas être modifiée ainsi."
        case .writeFailed: "La configuration des pages n’a pas pu être enregistrée."
        }
    }
}

@MainActor
@Observable
final class DashboardPageStore {
    private(set) var pages: [DashboardPage]
    private(set) var loadError: DashboardPageStoreError?
    private(set) var persistenceRevision = 0
    private let fileURL: URL
    private let fileManager: FileManager
    // Preserve retired pages and unknown fields when saving navigation preferences.
    @ObservationIgnored private var storedDocument: [String: Any]?

    init(
        fileURL: URL? = nil,
        fileManager: FileManager = .default
    ) {
        let signpost = DBoardPerformance.begin("PagesLoad")
        defer { DBoardPerformance.end("PagesLoad", signpost) }
        self.fileManager = fileManager
        self.fileURL = fileURL ?? Self.defaultFileURL(fileManager: fileManager)
        pages = DashboardPage.initialPages

        guard fileManager.fileExists(atPath: self.fileURL.path) else {
            do { try persist(pages) } catch { loadError = .writeFailed }
            return
        }

        do {
            let data = try Data(contentsOf: self.fileURL)
            guard let document = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                loadError = .corruptedConfiguration
                return
            }
            let decoder = JSONDecoder()
            let version = try decoder.decode(DashboardConfigurationVersion.self, from: data).version
            var loadedPages: [DashboardPage]
            switch version {
            case 1:
                let legacy = try decoder.decode(DashboardPageConfigurationV1.self, from: data)
                loadedPages = legacy.pages.map { $0.migrated() }
            case DashboardPageConfiguration.currentVersion:
                loadedPages = try decoder.decode(DashboardPageConfiguration.self, from: data).pages
            default:
                loadError = .unsupportedVersion(version)
                return
            }
            // Older configurations predate the configurable Vehicle destination.
            // Append only this known system page; preserve every existing page and setting.
            let addsVehicle = !loadedPages.contains { $0.id == DashboardPageKind.vehicle.stableID }
            if addsVehicle, var vehicle = DashboardPage.initialPages.first(where: { $0.kind == .vehicle }) {
                vehicle.order = loadedPages.count
                loadedPages.append(vehicle)
            }
            // Add only the new destination after saved pages, retaining their visibility and order.
            if !loadedPages.contains(where: { $0.id == DashboardPageKind.outlets.stableID }),
               var outlets = DashboardPage.initialPages.first(where: { $0.kind == .outlets }) {
                outlets.order = (loadedPages.map(\.order).max() ?? -1) + 1
                loadedPages.append(outlets)
            }
            guard Self.isValid(loadedPages) else {
                loadError = .corruptedConfiguration
                return
            }
            // Archive all original fields, including custom pages, without rewriting on load.
            storedDocument = document
            pages = Self.normalized(loadedPages.filter { !$0.isCustom })
        } catch {
            loadError = .corruptedConfiguration
        }
    }

    var orderedPages: [DashboardPage] { pages.sorted { $0.order < $1.order } }
    var visiblePages: [DashboardPage] { orderedPages.filter(\.isVisible) }
    var navigationLayout: DashboardNavigationLayout { DashboardNavigationLayout(pages: pages) }

    func setVisibility(of id: String, isVisible: Bool) throws {
        var candidate = orderedPages
        guard let index = candidate.firstIndex(where: { $0.id == id }) else {
            throw DashboardPageStoreError.pageNotFound
        }
        if candidate[index].isHome && !isVisible { throw DashboardPageStoreError.protectedPage }
        candidate[index].isVisible = isVisible
        try commit(candidate)
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) throws {
        var candidate = orderedPages
        guard !source.contains(0) else { throw DashboardPageStoreError.protectedPage }
        guard source.allSatisfy(candidate.indices.contains), destination >= 0, destination <= candidate.count else {
            throw DashboardPageStoreError.pageNotFound
        }
        let moving = source.sorted().map { candidate[$0] }
        for index in source.sorted(by: >) { candidate.remove(at: index) }
        let removedBeforeDestination = source.filter { $0 < destination }.count
        let insertion = max(1, min(candidate.count, destination - removedBeforeDestination))
        candidate.insert(contentsOf: moving, at: insertion)
        for index in candidate.indices { candidate[index].order = index }
        try commit(candidate)
    }

    /// Native collection edits supply the final ID order, not transient list offsets.
    func setOrder(_ ids: [String]) throws {
        guard ids.count == pages.count, Set(ids) == Set(pages.map(\.id)) else {
            throw DashboardPageStoreError.pageNotFound
        }
        let byID = Dictionary(uniqueKeysWithValues: pages.map { ($0.id, $0) })
        var candidate = ids.compactMap { byID[$0] }
        if let home = candidate.firstIndex(where: \.isHome), home != 0 {
            candidate.insert(candidate.remove(at: home), at: 0)
        }
        for index in candidate.indices { candidate[index].order = index }
        guard candidate.map(\.id) == ids, Self.normalized(candidate).map(\.id) == ids else {
            throw DashboardPageStoreError.protectedPage
        }
        try commit(candidate, verifyingOrder: true)
    }

    func restoreDefaultOrder() throws {
        let restored = DashboardPage.initialPages.compactMap { initial in
            pages.first(where: { $0.id == initial.id })
        }
        var candidate = restored
        for index in candidate.indices { candidate[index].order = index }
        try commit(candidate)
    }

    private func commit(_ candidate: [DashboardPage], verifyingOrder: Bool = false) throws {
        // Never overwrite an unreadable or unsupported user document with defaults.
        if let loadError { throw loadError }
        let normalized = Self.normalized(candidate)
        do { try persist(normalized, verifyingOrder: verifyingOrder) } catch { throw DashboardPageStoreError.writeFailed }
        pages = normalized
        persistenceRevision += 1
    }

    private func persist(_ pages: [DashboardPage], verifyingOrder: Bool = false) throws {
        var document = storedDocument ?? ["version": DashboardPageConfiguration.currentVersion, "pages": [[String: Any]]()]
        var archivedPages = document["pages"] as? [[String: Any]] ?? []
        for page in pages {
            if let index = archivedPages.firstIndex(where: { $0["id"] as? String == page.id }) {
                archivedPages[index]["order"] = page.order
                archivedPages[index]["isVisible"] = page.isVisible
            } else {
                let data = try JSONEncoder().encode(page)
                if let entry = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    archivedPages.append(entry)
                }
            }
        }
        document["pages"] = archivedPages
        let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys])
        try fileManager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        if verifyingOrder {
            let savedData = try Data(contentsOf: fileURL)
            guard let saved = try JSONSerialization.jsonObject(with: savedData) as? [String: Any],
                  let savedPages = saved["pages"] as? [[String: Any]] else { throw DashboardPageStoreError.writeFailed }
            let currentIDs = Set(pages.map(\.id))
            let savedIDs = savedPages.filter { ($0["id"] as? String).map(currentIDs.contains) == true }
                .sorted { ($0["order"] as? Int ?? Int.max) < ($1["order"] as? Int ?? Int.max) }
                .compactMap { $0["id"] as? String }
            guard savedIDs == pages.map(\.id) else { throw DashboardPageStoreError.writeFailed }
        }
        storedDocument = document
    }

    private static func normalized(_ pages: [DashboardPage]) -> [DashboardPage] {
        var ordered = pages.sorted { $0.order < $1.order }
        if let home = ordered.firstIndex(where: { $0.isHome }), home != 0 {
            ordered.insert(ordered.remove(at: home), at: 0)
        }
        for index in ordered.indices {
            ordered[index].order = index
            if ordered[index].sections.isEmpty {
                ordered[index].sections = [.main(for: ordered[index].id)]
            }
            ordered[index].sections.sort { $0.order < $1.order }
            for sectionIndex in ordered[index].sections.indices {
                ordered[index].sections[sectionIndex].order = sectionIndex
            }
        }
        if let home = ordered.firstIndex(where: { $0.isHome }) { ordered[home].isVisible = true }
        return ordered
    }

    private static func isValid(_ pages: [DashboardPage]) -> Bool {
        let ids = pages.map(\.id)
        guard !pages.isEmpty, Set(ids).count == ids.count else { return false }
        for kind in DashboardPageKind.allCases where kind != .custom {
            guard let id = kind.stableID,
                  pages.contains(where: { $0.id == id && $0.kind == kind }) else { return false }
        }
        var cardIDs: Set<UUID> = []
        return pages.allSatisfy { page in
            let sectionIDs = page.sections.map(\.id)
            guard !page.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  page.kind == .custom || page.id == page.kind.stableID,
                  Set(sectionIDs).count == sectionIDs.count
            else { return false }
            return page.sections.allSatisfy { section in
                !section.id.isEmpty
                    && !section.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && section.cards.allSatisfy { card in
                        card.isSupportedVersion && cardIDs.insert(card.id).inserted
                    }
            }
        }
    }

    private static func defaultFileURL(fileManager: FileManager) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appending(path: "Dboard", directoryHint: .isDirectory)
            .appending(path: "dashboard-pages-v1.json")
    }
}
