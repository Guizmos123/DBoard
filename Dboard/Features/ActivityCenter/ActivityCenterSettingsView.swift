import SwiftUI

struct ActivityCenterSettingsView: View {
    @Environment(AppContainer.self) private var container
    @State private var confirmsReveal = false
    @State private var confirmsResetRead = false

    private var store: ActivityCenterStore { container.activityCenterStore }
    private var preferences: ActivityCenterPreferences { store.preferencesStore.preferences }

    var body: some View {
        Form {
            Section("Affichage") {
                toggle("Alertes", \.showsAlerts)
                toggle("Mises à jour", \.showsUpdates)
                toggle("Agenda", \.showsAgenda)
            }
            Section("Compteur d’activité") {
                toggle("Afficher le compteur sur la cloche", \.showsBadge)
                Picker("Mode du badge", selection: binding(\.badgeMode)) {
                    ForEach(ActivityBadgeMode.allCases) { Text($0.title).tag($0) }
                }
                toggle("Inclure Alertes", \.badgeIncludesAlerts)
                toggle("Inclure Mises à jour", \.badgeIncludesUpdates)
                toggle("Inclure Agenda", \.badgeIncludesAgenda)
            }
            Section("Historique local") {
                Button("Réafficher les activités masquées") { confirmsReveal = true }
                Button("Réinitialiser les états de consultation", role: .destructive) { confirmsResetRead = true }
            }
        }
        .navigationTitle("Activité")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Réafficher toutes les activités masquées ?", isPresented: $confirmsReveal, titleVisibility: .visible) {
            Button("Réafficher") { store.revealAllHidden() }
            Button("Annuler", role: .cancel) {}
        }
        .confirmationDialog("Réinitialiser les consultations ?", isPresented: $confirmsResetRead, titleVisibility: .visible) {
            Button("Réinitialiser", role: .destructive) { store.resetReadStates() }
            Button("Annuler", role: .cancel) {}
        }
    }

    private func toggle(_ title: String, _ keyPath: WritableKeyPath<ActivityCenterPreferences, Bool>) -> some View {
        Toggle(title, isOn: binding(keyPath))
    }
    private func binding<Value>(_ keyPath: WritableKeyPath<ActivityCenterPreferences, Value>) -> Binding<Value> {
        Binding(get: { preferences[keyPath: keyPath] }, set: { value in var copy = preferences; copy[keyPath: keyPath] = value; store.preferencesStore.preferences = copy })
    }
}

#Preview { NavigationStack { ActivityCenterSettingsView() }.environment(AppContainer()) }
