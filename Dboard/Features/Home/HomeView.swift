import SwiftUI

struct HomeView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    var body: some View {
        @Bindable var router = router

        NavigationStack(path: $router.path) {
            VStack(spacing: 16) {
                ContentUnavailableView {
                    Label("Dboard", systemImage: "house.fill")
                } description: {
                    Text("Votre maison, simplement.")
                }

                Label(homeAssistantStatus.text, systemImage: homeAssistantStatus.symbol)
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .navigationTitle("Dboard")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Paramètres", systemImage: "gearshape") {
                        router.showSettings()
                    }
                }
            }
            .navigationDestination(for: AppRouter.Destination.self) { destination in
                switch destination {
                case .settings:
                    SettingsView()
                }
            }
        }
    }

    private var homeAssistantStatus: (text: String, symbol: String) {
        switch container.homeAssistantClient.state {
        case .connected: ("Home Assistant connecté", "checkmark.circle.fill")
        case .connecting, .authenticating, .reconnecting: ("Reconnexion en cours", "arrow.trianglehead.2.clockwise.rotate.90")
        case .authenticationRefused: ("Authentification refusée", "exclamationmark.shield.fill")
        default: ("Home Assistant hors ligne", "circle.dashed")
        }
    }
}

#Preview("Clair") {
    HomeView()
        .environment(AppContainer())
        .environment(AppRouter())
        .preferredColorScheme(.light)
}

#Preview("Sombre") {
    HomeView()
        .environment(AppContainer())
        .environment(AppRouter())
        .preferredColorScheme(.dark)
}
