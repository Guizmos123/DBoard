import Observation

@MainActor
@Observable
final class AppRouter {
    enum RootTab: Hashable, Sendable {
        case page(String)
        case more
    }

    var isPresentingSettings = false
    var selectedTab: RootTab = .page(DashboardPageKind.home.stableID!)
    private(set) var selectedPageID: String? = DashboardPageKind.home.stableID!
    var morePath: [String] = []

    func showSettings() {
        isPresentingSettings = true
    }

    func dismissSettings() { isPresentingSettings = false }

    func selectPage(_ id: String, in layout: DashboardNavigationLayout) {
        switch layout.location(of: id) {
        case .direct:
            selectedTab = .page(id); selectedPageID = id; morePath = []
        case .overflow:
            guard layout.showsMoreTab else { goHome(); return }
            selectedTab = .more; selectedPageID = id; morePath = [id]
        case nil: goHome()
        }
    }

    func rootSelectionChanged(in layout: DashboardNavigationLayout) {
        switch selectedTab {
        case let .page(id): selectPage(id, in: layout)
        case .more:
            guard layout.showsMoreTab else { goHome(); return }
            selectedPageID = morePath.last.flatMap {
                layout.location(of: $0) == .overflow ? $0 : nil
            }
        }
    }

    func morePathChanged(in layout: DashboardNavigationLayout) {
        guard selectedTab == .more else { return }
        selectedPageID = morePath.last.flatMap {
            layout.location(of: $0) == .overflow ? $0 : nil
        }
    }

    func reconcile(with layout: DashboardNavigationLayout, previousLayout: DashboardNavigationLayout? = nil) {
        if let selectedPageID, let previousLayout {
            let previousPages = previousLayout.directPages + previousLayout.overflowPages
            let currentPages = layout.directPages + layout.overflowPages
            if previousPages.first(where: { $0.id == selectedPageID })?.isVisible == true,
               currentPages.first(where: { $0.id == selectedPageID })?.isVisible == false {
                goHome()
                return
            }
        }
        if selectedTab == .more && !layout.showsMoreTab {
            goHome()
            return
        }
        guard let selectedPageID else {
            if selectedTab != .more || !layout.showsMoreTab { goHome() }
            return
        }
        // An explicitly requested hidden page can be opened from More, but removing
        // an active direct tab must never reopen it through the overflow destination.
        if case .page = selectedTab,
           (layout.directPages + layout.overflowPages).first(where: { $0.id == selectedPageID })?.isVisible != true {
            goHome()
            return
        }
        selectPage(selectedPageID, in: layout)
    }

    func goHome() {
        let homeID = DashboardPageKind.home.stableID!
        selectedTab = .page(homeID); selectedPageID = homeID; morePath = []
    }
}
