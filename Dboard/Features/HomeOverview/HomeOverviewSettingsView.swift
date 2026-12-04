import SwiftUI

struct HomeOverviewSettingsView: View {
    @Environment(AppContainer.self) private var container
    @State private var confirmsReset = false

    private var preferences: HomeOverviewPreferences { container.homeOverviewPreferences.preferences }

    var body: some View {
        Form {
            NavigationLink("Slideshow") {
                HomeSlideshowSettingsView()
            }
            NavigationLink("Modules") {
                Form {
                    Section("Modules") {
                        preferenceToggle("Afficher les lumières", \.showsLights)
                        preferenceToggle("Afficher les ouvrants", \.showsOpenings)
                        preferenceToggle("Afficher les caméras", \.showsCameras)
                        preferenceToggle("Afficher la météo", \.showsWeather)
                        preferenceToggle("Afficher le climat intérieur", \.showsIndoorClimate)
                        preferenceToggle("Afficher l’énergie", \.showsEnergy)
                    }
                }
                .navigationTitle("Modules")
                .navigationBarTitleDisplayMode(.inline)
            }
            NavigationLink("Comportement") {
                Form {
                    Section("Comportement") {
                        preferenceToggle("Slideshow", \.automaticallyAdvancesSlides)
                        preferenceToggle("Animations contextuelles", \.contextualAnimations)
                        preferenceToggle("Garage et portail", \.showsAdditionalOpenings)
                    }
                }
                .navigationTitle("Comportement")
                .navigationBarTitleDisplayMode(.inline)
            }
            Section {
                Button("Réinitialiser les préférences d’affichage", role: .destructive) { confirmsReset = true }
            } footer: { Text("Cette action ne modifie aucun dashboard ni les autres réglages de Dboard.") }
        }
        .navigationTitle("Accueil")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Réinitialiser l’Accueil ?", isPresented: $confirmsReset, titleVisibility: .visible) {
            Button("Réinitialiser", role: .destructive) { container.homeOverviewPreferences.resetDisplayPreferences() }
            Button("Annuler", role: .cancel) {}
        } message: { Text("Les préférences d’affichage seront restaurées. Les associations de sources et de prises seront conservées.") }
    }

    private func preferenceToggle(_ title: String, _ keyPath: WritableKeyPath<HomeOverviewPreferences, Bool>) -> some View {
        Toggle(title, isOn: preferenceBinding(keyPath))
    }
    private func preferenceBinding<Value>(_ keyPath: WritableKeyPath<HomeOverviewPreferences, Value>) -> Binding<Value> {
        Binding(get: { preferences[keyPath: keyPath] }, set: { value in var copy = preferences; copy[keyPath: keyPath] = value; container.homeOverviewPreferences.preferences = copy })
    }
}

#Preview { NavigationStack { HomeOverviewSettingsView() }.environment(AppContainer()) }

private struct HomeSlideshowSettingsView: View {
    @Environment(AppContainer.self) private var container

    @State private var editMode: EditMode = .inactive
    @State private var saveError: String?

    var body: some View {
        let slides = container.homeOverviewPreferences.preferences.orderedSlides
        Form {
            Section {
                Toggle("Masquage automatique", isOn: visibility(\.automaticallyHidesInactiveSlides))
            }
            Section {
                ForEach(slides) { slide in
                    Toggle(slide.title, isOn: visibility(slide.visibilityKeyPath))
                }
                .onMove { source, destination in
                    var order = slides
                    order.move(fromOffsets: source, toOffset: destination)
                    guard order != slides else { return }
                    do {
                        try container.homeOverviewPreferences.setSlideOrder(order)
                    } catch {
                        saveError = error.localizedDescription
                    }
                }
            }
        }
        .alert("Impossible d’enregistrer l’ordre", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(saveError ?? "Erreur inconnue") }
        .toolbar { ToolbarItem(placement: .topBarTrailing) { EditButton() } }
        .environment(\.editMode, $editMode)
        .navigationTitle("Slideshow")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func visibility(_ keyPath: WritableKeyPath<HomeOverviewPreferences, Bool>) -> Binding<Bool> {
        Binding(get: { container.homeOverviewPreferences.preferences[keyPath: keyPath] }, set: { value in
            var preferences = container.homeOverviewPreferences.preferences
            preferences[keyPath: keyPath] = value
            container.homeOverviewPreferences.preferences = preferences
        })
    }
}
