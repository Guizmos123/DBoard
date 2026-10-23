import SwiftUI

struct HomeAssistantSettingsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var localAddress = ""
    @State private var remoteAddress = ""
    @State private var automaticFallback = true
    @State private var token = ""
    @State private var message: String?
    @State private var isTesting = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://homeassistant.local:8123", text: $localAddress)
                        .textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled()
                    TextField("https://ha.example.com", text: $remoteAddress)
                        .textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled()
                    Toggle("Basculement automatique", isOn: $automaticFallback)
                    SecureField("Token longue durée", text: $token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: {
                    Text("Serveurs")
                } footer: {
                    Text("L’adresse locale est facultative. L’adresse distante doit utiliser HTTPS. Le token reste dans le trousseau de cet appareil.")
                }

                Section("État") {
                    LabeledContent("Connexion", value: container.homeAssistantClient.state.shortDescription)
                    LabeledContent("Endpoint actif", value: container.homeAssistantClient.activeEndpoint?.displayName ?? "—")
                    if let message { Text(message).foregroundStyle(.red) }
                }

                Section {
                    Button("Tester la connexion") { Task { await testConnection() } }
                        .disabled(isTesting)
                    if container.configurationStore.configuration != nil {
                        Button("Supprimer la configuration", role: .destructive) {
                            Task { await deleteConfiguration() }
                        }
                    }
                }
            }
            .navigationTitle("Home Assistant")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } } }
            .onAppear {
                guard let value = container.configurationStore.configuration else { return }
                localAddress = value.localURL?.absoluteString ?? ""
                remoteAddress = value.remoteURL?.absoluteString ?? ""
                automaticFallback = value.automaticFallback
            }
        }
    }

    private func testConnection() async {
        message = nil
        do {
            let configuration = try HAConnectionConfiguration(
                localAddress: localAddress, remoteAddress: remoteAddress,
                automaticFallback: automaticFallback
            )
            guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                message = "Saisissez un token longue durée."
                return
            }
            isTesting = true
            await container.homeAssistantClient.disconnect()
            await container.homeAssistantClient.connect(configuration: configuration, token: token)
            if container.homeAssistantClient.state == .connected {
                try await container.tokenStore.saveToken(token)
                container.configurationStore.save(configuration)
                token = ""
            } else if case let .authenticationRefused(reason) = container.homeAssistantClient.state {
                message = reason
            } else if case let .error(reason) = container.homeAssistantClient.state {
                message = reason
            }
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? "Configuration invalide."
        }
        isTesting = false
    }

    private func deleteConfiguration() async {
        try? await container.tokenStore.deleteToken()
        container.configurationStore.delete()
        await container.homeAssistantClient.configurationWasRemoved()
        localAddress = ""
        remoteAddress = ""
        token = ""
        message = nil
    }
}

#Preview("Clair") {
    HomeAssistantSettingsView().environment(AppContainer()).preferredColorScheme(.light)
}

#Preview("Sombre") {
    HomeAssistantSettingsView().environment(AppContainer()).preferredColorScheme(.dark)
}
