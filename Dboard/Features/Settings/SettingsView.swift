import SwiftUI

nonisolated enum SettingsDestination: String, CaseIterable, Hashable, Sendable {
    case connection
    case entities
    case integrations
    case zigbee
    case sources
    case home
    case activity
    case navigation
    case appearance
    case about
}

nonisolated enum SettingsMenu {
    static let homeAssistant: [SettingsDestination] = [.connection, .entities, .integrations, .zigbee]
    static let application: [SettingsDestination] = [.sources, .home, .activity, .navigation, .appearance]
    static let about: [SettingsDestination] = [.about]
    static let allVisibleDestinations = homeAssistant + application + about
}

struct SettingsView: View {
    @Environment(AppContainer.self) private var container
    @State private var catalogOwner = UUID()

    var body: some View {
        DboardSheetContainer(title: "Paramètres") {
            List {
                Section("Home Assistant") {
                    SettingsNavigationRow(
                        destination: .connection,
                        icon: .system("antenna.radiowaves.left.and.right"),
                        title: "Connexion",
                        detail: container.homeAssistantClient.state == .connected ? "Connecté" : "Déconnecté",
                        detailColor: container.homeAssistantClient.state == .connected ? .green : .red
                    )
                    SettingsEntitiesNavigationRow()
                    SettingsNavigationRow(
                        destination: .integrations,
                        icon: .system("puzzlepiece.extension"),
                        title: "Intégrations",
                        detail: nil
                    )
                    SettingsNavigationRow(
                        destination: .zigbee,
                        icon: .system("antenna.radiowaves.left.and.right"),
                        title: "Zigbee (ZHA)",
                        detail: nil
                    )
                }

                Section("Application") {
                    SettingsNavigationRow(destination: .sources, icon: .system("point.3.connected.trianglepath.dotted"),
                        title: "Sources & entités", detail: "Associations Home Assistant")
                    SettingsNavigationRow(
                        destination: .home,
                        icon: .system("house.fill"),
                        title: "Accueil",
                        detail: "Présentation et comportement"
                    )
                    SettingsNavigationRow(
                        destination: .activity,
                        icon: .system("bell.badge.fill"),
                        title: "Notifications",
                        detail: "Autorisations, badges et activité"
                    )
                    SettingsNavigationRow(
                        destination: .navigation,
                        icon: .system("rectangle.3.group"),
                        title: "Navigation",
                        detail: "\(container.pageStore.visiblePages.count) pages visibles"
                    )
                    SettingsNavigationRow(
                        destination: .appearance,
                        icon: .system("circle.lefthalf.filled"),
                        title: "Apparence",
                        detail: container.themeManager.theme.title
                    )
                }

                Section("À propos") {
                    SettingsNavigationRow(
                        destination: .about,
                        icon: .system("info.circle"),
                        title: "À propos de Dboard",
                        detail: AppVersion.current.shortDescription
                    )
                }
            }
            .navigationDestination(for: SettingsDestination.self) { destination in
                switch destination {
                case .connection: HomeAssistantSettingsView()
                case .entities: EntityCatalogView()
                case .integrations: IntegrationsSettingsView()
                case .zigbee: ZHAPairingView()
                case .navigation: NavigationSettingsView()
                case .appearance: AppearanceSettingsView()
                case .sources: SourcesSettingsView()
                case .home: HomeOverviewSettingsView()
                case .activity: NotificationsSettingsView()
                case .about: AboutView()
                }
            }
        }
        .onAppear { container.catalogAccess.acquire(catalogOwner) }
        .onDisappear { container.catalogAccess.release(catalogOwner) }
    }
}

/// Uses the same shared catalogue as the Entités destination.
private struct SettingsEntitiesNavigationRow: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        SettingsNavigationRow(destination: .entities, icon: .system("square.stack.3d.up"),
            title: "Entités", detail: detail)
    }

    private var detail: String {
        guard container.homeAssistantClient.state == .connected else { return "Indisponible" }
        if case .failed = container.catalogAccess.store.syncState { return "Indisponible" }
        guard let count = container.catalogAccess.knownCount else { return "Chargement…" }
        return count == 0 ? "Aucune" : count.formatted()
    }
}

private struct SettingsNavigationRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let destination: SettingsDestination
    let icon: DboardIcon
    let title: String
    let detail: String?
    var detailColor: Color = .secondary

    var body: some View {
        NavigationLink(value: destination) {
            if dynamicTypeSize.isAccessibilitySize && destination != .connection {
                HStack(alignment: .top, spacing: 12) {
                    rowIcon.padding(.top, 4)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                        if let detail {
                            Text(detail)
                                .font(.subheadline)
                                .foregroundStyle(detailColor)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: 12) {
                    rowIcon
                    Text(title)
                    Spacer(minLength: 8)
                    if let detail {
                        Text(detail)
                            .foregroundStyle(detailColor)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private var rowIcon: some View {
        DboardIconView(
            icon: icon,
            size: .regular,
            semanticColor: .neutral,
            state: .active,
            accessibilityLabel: title
        )
        .accessibilityHidden(true)
    }
}

#Preview("Clair") {
    SettingsView().environment(AppContainer()).preferredColorScheme(.light)
}

#Preview("Sombre") {
    SettingsView().environment(AppContainer()).preferredColorScheme(.dark)
}
