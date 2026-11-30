import SwiftUI
import UIKit
import UserNotifications

struct NotificationsSettingsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.openURL) private var openURL

    private var settings: AppNotificationSettings { container.notificationSettings }
    private var preferences: ActivityCenterPreferencesStore {
        container.activityCenterStore.preferencesStore
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Notifications iOS") {
                    HStack(spacing: 6) {
                        Image(systemName: authorizationSymbol).accessibilityHidden(true)
                        Text(settings.authorizationTitle)
                    }
                    .foregroundStyle(authorizationColor)
                }
                LabeledContent("Badges iOS", value: settings.badgeTitle)
                if settings.authorizationStatus == .notDetermined {
                    Button("Autoriser les badges iOS") {
                        Task { await settings.requestAuthorization() }
                    }
                    .disabled(settings.isRequesting)
                } else if settings.authorizationStatus != nil {
                    Button("Ouvrir les réglages iOS") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    }
                }
                if settings.isRequesting { ProgressView("Demande en cours…") }
            } header: {
                Text("Autorisations iOS")
            } footer: {
                Text("Dboard ne reçoit pas de notifications push. L’autorisation demandée concerne uniquement le badge de l’icône ; le Centre d’activité fonctionne sans elle.")
            }

            Section {
                Toggle("Afficher les notifications dans le Centre d’activité", isOn: binding(\.showsNotifications))
                NavigationLink("Catégories, compteur et historique local") {
                    ActivityCenterSettingsView()
                }
            } header: {
                Text("Notifications Dboard")
            } footer: {
                Text("Masquer l’activité ne modifie ni ne supprime aucune alerte Home Assistant. Les filtres existants sont conservés.")
            }

            Section {
                Toggle("Badge sur l’icône de l’application", isOn: binding(\.showsAppIconBadge))
                if preferences.preferences.showsAppIconBadge, settings.badgeSetting != .enabled {
                    Label("Le badge doit également être autorisé dans iOS.", systemImage: "info.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("Icône de l’application")
            } footer: {
                Text("Même compteur que la cloche : catégories incluses, activités actives ou non consultées selon vos réglages. L’affichage sur l’icône est indépendant de celui de la cloche. Actualisé pendant l’utilisation et au retour dans Dboard ; aucune mise à jour en temps réel n’est garantie lorsque l’app est fermée.")
            }
            if let message = settings.message {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task { await settings.refreshAuthorization() }
    }

    private func binding(_ keyPath: WritableKeyPath<ActivityCenterPreferences, Bool>) -> Binding<Bool> {
        Binding {
            preferences.preferences[keyPath: keyPath]
        } set: { value in
            var updated = preferences.preferences
            updated[keyPath: keyPath] = value
            preferences.preferences = updated
        }
    }

    private var authorizationSymbol: String {
        switch settings.authorizationStatus {
        case .authorized: "checkmark.circle.fill"
        case .denied: "xmark.circle.fill"
        case .provisional, .ephemeral: "clock.badge.checkmark"
        default: "questionmark.circle"
        }
    }

    private var authorizationColor: Color {
        switch settings.authorizationStatus {
        case .authorized: .green
        case .denied: .red
        case .provisional, .ephemeral: .orange
        default: .secondary
        }
    }
}
