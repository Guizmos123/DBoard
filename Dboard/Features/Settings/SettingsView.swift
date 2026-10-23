import SwiftUI

struct SettingsView: View {
    @Environment(AppContainer.self) private var container
    @State private var showsHomeAssistantConfiguration = false

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    var body: some View {
        List {
            Section("Home Assistant") {
                Button {
                    showsHomeAssistantConfiguration = true
                } label: {
                    LabeledContent("Connexion") {
                        Text(container.homeAssistantClient.state.shortDescription)
                            .foregroundStyle(.secondary)
                    }
                }

                NavigationLink("Catalogue des entités") {
                    EntityCatalogView()
                }
            }

            Section("Application") {
                LabeledContent("Version", value: version)
            }

            Section {
                Text("Configuration à venir")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Paramètres")
        .sheet(isPresented: $showsHomeAssistantConfiguration) {
            HomeAssistantSettingsView()
        }
    }
}

#Preview {
    NavigationStack {
        SettingsView()
    }
    .environment(AppContainer())
}
