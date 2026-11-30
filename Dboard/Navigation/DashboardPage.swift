import Foundation

nonisolated enum DashboardPageKind: String, Codable, CaseIterable, Sendable {
    case home
    case lights
    case security
    case energy
    case climate
    case other
    case vehicle
    case custom

    var stableID: String? {
        switch self {
        case .home: "dboard.page.home"
        case .lights: "dboard.page.lights"
        case .security: "dboard.page.security"
        case .energy: "dboard.page.energy"
        case .climate: "dboard.page.climate"
        case .other: "dboard.page.other"
        case .vehicle: "dboard.fixed.vehicle"
        case .custom: nil
        }
    }
}

nonisolated struct DashboardPage: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var icon: DboardIcon
    var order: Int
    var isVisible: Bool
    let kind: DashboardPageKind
    var sections: [DashboardSection]

    init(
        id: String,
        title: String,
        icon: DboardIcon,
        order: Int,
        isVisible: Bool,
        kind: DashboardPageKind,
        sections: [DashboardSection]? = nil
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.order = order
        self.isVisible = isVisible
        self.kind = kind
        self.sections = sections ?? [.main(for: id)]
    }

    var isHome: Bool { kind == .home }
    var isCustom: Bool { kind == .custom }
    var systemImageName: String {
        guard case let .system(name) = icon, !name.isEmpty else { return "rectangle.grid.1x2" }
        return name
    }

    static let initialPages: [DashboardPage] = [
        system(.home, title: "Accueil", icon: "house.fill", order: 0),
        system(.lights, title: "Lumières", icon: "lightbulb.fill", order: 1),
        system(.security, title: "Sécurité", icon: "shield.checkered", order: 2),
        system(.energy, title: "Énergie", icon: "bolt.fill", order: 3),
        system(.climate, title: "Climat", icon: "thermometer.medium", order: 4),
        system(.other, title: "Autres", icon: "square.grid.2x2", order: 5),
        DashboardPage(
            id: DashboardPageKind.vehicle.stableID!, title: "Voiture", icon: .system("car.fill"),
            order: 6, isVisible: false, kind: .vehicle
        )
    ]

    private static func system(
        _ kind: DashboardPageKind, title: String, icon: String, order: Int
    ) -> DashboardPage {
        DashboardPage(
            id: kind.stableID!, title: title, icon: .system(icon),
            order: order, isVisible: true, kind: kind
        )
    }
}

nonisolated struct DashboardNavigationLayout: Equatable, Sendable {
    let directPages: [DashboardPage]
    let overflowPages: [DashboardPage]
    let showsMoreTab: Bool

    init(pages: [DashboardPage]) {
        let fixedPages = pages.filter { !$0.isCustom }.sorted { $0.order < $1.order }
        let visible = fixedPages.filter(\.isVisible)
        // The Other preference also controls the More entry in the tab bar.
        // Hidden pages remain reachable through the same list from Navigation settings.
        let allowsMoreTab = fixedPages.first { $0.kind == .other }?.isVisible == true
        let needsMore = visible.count > 5 || fixedPages.count > visible.count
        let directLimit = allowsMoreTab && needsMore ? 4 : 5
        directPages = Array(visible.prefix(directLimit))
        let directIDs = Set(directPages.map(\.id))
        overflowPages = fixedPages.filter { !directIDs.contains($0.id) }
        showsMoreTab = allowsMoreTab && !overflowPages.isEmpty
    }

    var accessiblePageIDs: Set<String> {
        Set((directPages + overflowPages).map(\.id))
    }

    func location(of pageID: String) -> Location? {
        if directPages.contains(where: { $0.id == pageID }) { return .direct }
        if overflowPages.contains(where: { $0.id == pageID }) { return .overflow }
        return nil
    }

    nonisolated enum Location: Sendable { case direct, overflow }
}
