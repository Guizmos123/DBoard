import SwiftUI

struct HomeView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @State private var tabStatus = DashboardTabStatus()
    @State private var calendarStore: CalendarStore?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var artwork: HACameraSnapshot?
    @State private var loadedKey: ArtworkKey?
    @State private var artworkAccent: HomeAppleTVArtworkAccent?

    private var preferences: HomeOverviewPreferences { container.homeOverviewPreferences.preferences }
    private var snapshot: HAAppleTVSnapshot {
        .init(entity: container.entityStore.entity(id: preferences.mediaPlayerEntityID), selectedEntityID: preferences.mediaPlayerEntityID)
    }
    private var artworkSource: HAAppleTVSnapshot {
        .init(entity: container.entityStore.entity(id: preferences.artworkMediaPlayerEntityID), selectedEntityID: preferences.artworkMediaPlayerEntityID)
    }
    private var artworkReady: Bool {
        scenePhase == .active && container.homeAssistantClient.state == .connected && container.entityStore.syncState == .synchronized
    }
    private var sharedAmbience: DashboardAmbience {
        let valid = loadedKey == artworkKey
        return DashboardAmbience(
            artwork: valid ? artwork : nil, identity: valid ? loadedKey?.title : nil,
            accent: valid ? artworkAccent : nil,
            allowsMotion: preferences.contextualAnimations && container.themeManager.allowsMotion(systemReduceMotion: reduceMotion)
        )
    }
    private struct ArtworkKey: Equatable {
        let entityID: String
        let picture: String?
        let title: String
        let configuration: HAConnectionConfiguration?
        let endpoint: HAEndpointKind?
    }
    private var artworkKey: ArtworkKey {
        .init(entityID: artworkSource.selectedEntityID, picture: snapshot.artworkPicture(from: artworkSource), title: snapshot.artworkIdentity(from: artworkSource) ?? "", configuration: container.configurationStore.configuration, endpoint: container.homeAssistantClient.activeEndpoint)
    }
    private struct LoadRequest: Equatable { let key: ArtworkKey; let active: Bool }

    var body: some View {
        @Bindable var router = router
        let layout = container.pageStore.navigationLayout
        let statusInputs = DashboardTabStatus.inputs(
            entity: container.entityStore.entity(id:),
            preferences: container.homeOverviewPreferences.preferences
        )

        TabView(selection: $router.selectedTab) {
            ForEach(layout.directPages) { page in
                let indicator = tabStatus.indicator(
                    for: page.kind,
                    fallbackSymbol: page.systemImageName,
                    title: page.title
                )
                Group {
                    if page.isHome { HomeOverviewNavigationView() }
                    else { DashboardPageView(pageID: page.id) }
                }
                    .onAppear {
                        if DBoardPerformance.enabled { DBoardPerformance.event("TabMounted", value: DBoardPerformance.pageCode(page.kind)) }
                    }
                    .tabItem { DashboardTabLabel(title: page.title, indicator: indicator) }
                    .badge(indicator.badge.map(Text.init))
                    .tag(AppRouter.RootTab.page(page.id))
            }

            if layout.showsMoreTab {
                MorePagesView()
                    .tabItem { Label("Plus", systemImage: "ellipsis") }
                    .tag(AppRouter.RootTab.more)
            }
        }
        .background {
            HomeAtmosphericBackground(
                ambientArtwork: sharedAmbience.artwork, ambientArtworkID: sharedAmbience.identity,
                artworkAccent: sharedAmbience.accent, allowsMotion: sharedAmbience.allowsMotion
            ) { Color.clear }
        }
        .environment(\.dashboardAmbience, sharedAmbience)
        .onChange(of: artworkKey) { _, _ in
            // Never display artwork from an obsolete track, configuration or endpoint.
            artwork = nil
            loadedKey = nil
            artworkAccent = nil
        }
        .task(id: LoadRequest(key: artworkKey, active: artworkReady)) {
            DBoardPerformance.event("SharedArtworkTask")
            DBoardPerformance.tabTask(nil)
            let key = artworkKey
            guard artworkReady, let picture = key.picture, let configuration = key.configuration else { return }
            guard loadedKey != key else { return }
            artwork = nil
            artworkAccent = nil
            do {
                let image = try await container.cameraImageClient.entityPicture(picture, configuration: configuration, preferredEndpoint: key.endpoint)
                try Task.checkCancellation()
                // In addition to cancellation, check the current request identity.
                guard key == artworkKey else { return }
                artwork = image
                loadedKey = key
                let imageCopy = HomeSendableCGImage(value: image.image)
                let accent = await Task.detached(priority: .utility) {
                    let signpost = DBoardPerformance.begin("ArtworkAccent")
                    defer { DBoardPerformance.end("ArtworkAccent", signpost) }
                    return HomeAppleTVArtworkAccent.extract(from: imageCopy.value)
                }.value
                guard !Task.isCancelled, key == artworkKey else { return }
                artworkAccent = accent
            } catch {
                if !Task.isCancelled {
                    artwork = nil
                    loadedKey = nil
                    artworkAccent = nil
                }
            }
        }
        .environment(\.sharedCalendarStore, $calendarStore)
        .onAppear {
            router.reconcile(with: layout)
            tabStatus.refresh(inputs: statusInputs)
        }
        .onChange(of: router.selectedTab) { _, _ in
            router.rootSelectionChanged(in: container.pageStore.navigationLayout)
        }
        #if DEBUG
        .onChange(of: router.isPresentingSettings) { _, shown in traceNativeMove("settings sheet=\(shown)") }
        #endif
        .onChange(of: container.pageStore.pages) { previousPages, _ in
            #if DEBUG
            traceNativeMove("home pages changed direct=\(container.pageStore.navigationLayout.directPages.map(\.id)) tab=\(router.selectedTab) sheet=\(router.isPresentingSettings) reconcile begins")
            #endif
            router.reconcile(
                with: container.pageStore.navigationLayout,
                previousLayout: DashboardNavigationLayout(pages: previousPages)
            )
            #if DEBUG
            traceNativeMove("home reconcile ended tab=\(router.selectedTab) sheet=\(router.isPresentingSettings)")
            #endif
        }
        .onChange(of: statusInputs.lights) { _, input in tabStatus.refreshLights(input) }
        .onChange(of: statusInputs.security) { _, input in tabStatus.refreshSecurity(input) }
        .sheet(isPresented: $router.isPresentingSettings) { SettingsView() }
    }
}

private struct DashboardTabLabel: View {
    let title: String
    let indicator: DashboardTabStatus.Indicator

    var body: some View {
        label
            .accessibilityLabel(indicator.accessibilityLabel)
    }

    @ViewBuilder private var label: some View {
        switch indicator.emphasis {
        case .attention:
            Label(title, systemImage: indicator.symbol).foregroundStyle(.orange)
        case .critical:
            Label(title, systemImage: indicator.symbol).foregroundStyle(.red)
        case .unavailable:
            Label(title, systemImage: indicator.symbol).foregroundStyle(.secondary)
        case .normal:
            Label(title, systemImage: indicator.symbol)
        }
    }
}

private struct HomeOverviewNavigationView: View {
    var body: some View { NavigationStack { HomeOverviewView() } }
}

private struct DashboardPageView: View {
    @Environment(AppContainer.self) private var container
    let pageID: String

    var body: some View {
        NavigationStack() {
            if let page = container.pageStore.navigationLayout.directPages.first(where: { $0.id == pageID }) {
                if page.kind == .vehicle {
                    VehiclePageBody(page: page)
                } else if page.kind == .lights {
                    LightsPageBody(page: page)
                } else if page.kind == .outlets {
                    OutletsPageBody(page: page)
                } else if page.kind == .security {
                    SecurityPageBody(page: page)
                } else {
                    FixedDashboardPageBody(page: page)
                }
            }
        }
    }
}

struct MorePagesView: View {
    @Environment(\.dismiss) private var dismiss
    var isPresentedAsSheet = false
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    var body: some View {
        @Bindable var router = router

        NavigationStack(path: $router.morePath) {
            AppBackground {
                List {
                    Section {
                        ForEach(container.pageStore.navigationLayout.overflowPages) { page in
                            NavigationLink(value: page.id) {
                                Label(page.title, systemImage: page.systemImageName)
                            }
                        }
                    } header: {
                        DboardSectionHeader(title: "Plus")
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { id in
                if let page = container.pageStore.navigationLayout.overflowPages.first(where: { $0.id == id }) {
                    if page.kind == .vehicle {
                        VehiclePageBody(page: page)
                    } else if page.kind == .lights {
                        LightsPageBody(page: page)
                    } else if page.kind == .outlets {
                        OutletsPageBody(page: page)
                    } else if page.kind == .security {
                        SecurityPageBody(page: page)
                    } else {
                        FixedDashboardPageBody(page: page)
                    }
                }
            }
        }
        .safeAreaInset(edge: .top) {
            if isPresentedAsSheet {
                HStack {
                    if !router.morePath.isEmpty {
                        Button("Retour", systemImage: "chevron.left") { router.morePath.removeLast() }
                    }
                    Spacer()
                    Button("Fermer", systemImage: "xmark") { dismiss() }
                }
                .buttonStyle(.glass)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
        .onChange(of: router.morePath) { _, _ in
            guard !isPresentedAsSheet else { return }
            router.morePathChanged(in: container.pageStore.navigationLayout)
        }
    }
}

private struct VehiclePageBody: View {
    let page: DashboardPage

    var body: some View {
        AppBackground {
            VStack(spacing: 0) {
                DboardPageHeader()
                VehicleOverviewView()
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

private struct LightsPageBody: View {
    let page: DashboardPage

    var body: some View {
        AppBackground {
            VStack(spacing: 0) {
                DboardPageHeader()
                LightsOverviewView()
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

private struct OutletsPageBody: View {
    let page: DashboardPage

    var body: some View {
        AppBackground { OutletsOverviewView() }
            .navigationTitle(page.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
    }
}

private struct SecurityPageBody: View {
    let page: DashboardPage

    var body: some View {
        AppBackground {
            VStack(spacing: 0) {
                DboardPageHeader()
                SecurityOverviewView()
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// Fixed page: saved dashboard sections remain untouched and are not presented here.
private struct OtherPageBody: View {
    let page: DashboardPage

    var body: some View {
        AppBackground {
            VStack(spacing: 0) {
                DboardPageHeader()
                List {
                    Section {
                        CalendarCard()
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    } header: {
                        Text("Calendrier")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .textCase(nil)
                    }
                }
                .listStyle(.plain)
                .listSectionSpacing(.custom(12))
                .listRowSpacing(0)
                .scrollContentBackground(.hidden)
                .contentMargins(.vertical, 12, for: .scrollContent)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

private struct FixedDashboardPageBody: View {
    @Environment(AppContainer.self) private var container
    let page: DashboardPage

    var body: some View {
        if page.kind == .other {
            OtherPageBody(page: page)
        } else {
            AppBackground {
                VStack(spacing: 0) {
                    DboardPageHeader()
                    if page.sections.contains(where: { !$0.cards.isEmpty }) {
                        DashboardGridView(sections: page.sections)
                    } else if page.kind == .climate {
                        IndoorTemperatureOverviewView(isPresentedAsSheet: false)
                    } else if page.kind == .energy {
                        SolarOverviewView(isPresentedAsSheet: false)
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

struct SettingsButton: View {
    @Environment(AppRouter.self) private var router
    var iconContainerSize: CGFloat?

    init(iconContainerSize: CGFloat? = nil) {
        self.iconContainerSize = iconContainerSize
    }

    @ViewBuilder
    var body: some View {
        if let iconContainerSize {
            Button { router.showSettings() } label: {
                Image(systemName: "gearshape")
                    .frame(width: iconContainerSize, height: iconContainerSize)
            }
            .accessibilityLabel("Paramètres")
        } else {
            Button("Paramètres", systemImage: "gearshape") { router.showSettings() }
        }
    }
}

struct ActivityButton: View {
    @Environment(AppContainer.self) private var container
    @State private var isPresented = false
    var usesStandaloneGlass = false
    var badgeOffset: CGFloat = 3
    var iconContainerSize: CGFloat?

    var body: some View {
        Group {
            if usesStandaloneGlass {
                activityButton
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
            } else {
                activityButton
            }
        }
        .sheet(isPresented: $isPresented) {
            ActivityCenterView(store: container.activityCenterStore)
                .presentationDragIndicator(.visible)
        }
    }

    private var activityButton: some View {
        let count = container.activityCenterStore.badgeCount(now: .now)
        return Button {
            isPresented = true
        } label: {
            activityIcon
        }
        .overlay(alignment: .topTrailing) {
            if count > 0 {
                Text(count > 99 ? "99+" : count.formatted())
                    .font(.caption2.bold()).foregroundStyle(.white)
                    .padding(.horizontal, count > 9 ? 5 : 6).frame(minHeight: 18)
                    .background(.red, in: .capsule)
                    .offset(x: badgeOffset, y: -badgeOffset)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel(count == 0 ? "Activité" : "Activité, \(count > 99 ? "plus de 99" : count.formatted()) éléments nécessitent votre attention")
    }

    @ViewBuilder private var activityIcon: some View {
        if let iconContainerSize {
            Image(systemName: "bell")
                .frame(width: iconContainerSize, height: iconContainerSize)
        } else {
            Image(systemName: "bell")
        }
    }
}

#Preview("Clair") {
    HomeView().environment(AppContainer()).environment(AppRouter()).preferredColorScheme(.light)
}

#Preview("Sombre") {
    HomeView().environment(AppContainer()).environment(AppRouter()).preferredColorScheme(.dark)
}
