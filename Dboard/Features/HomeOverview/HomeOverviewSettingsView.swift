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

    @State private var displayedSlides: [HomeLivingSlide] = []
    @State private var hasUnsavedOrder = false
    @State private var saveError: String?

    private var storedSlides: [HomeLivingSlide] { container.homeOverviewPreferences.preferences.orderedSlides }

    var body: some View {
        Form {
            Section {
                Toggle("Masquage automatique", isOn: visibility(\.automaticallyHidesInactiveSlides))
            }
            Section {
                ForEach(displayedSlides) { slide in
                    Toggle(slide.title, isOn: visibility(slide.visibilityKeyPath))
                }
                .onMove { source, destination in
                    #if DEBUG
                    traceNativeMove("slideshow callback source=\(Array(source)) destination=\(destination) before=\(displayedSlides)")
                    #endif
                    var proposed = displayedSlides
                    proposed.move(fromOffsets: source, toOffset: destination)
                    #if DEBUG
                    traceNativeMove("slideshow proposed=\(proposed)")
                    #endif
                    displayedSlides = proposed
                    hasUnsavedOrder = true
                    do {
                        try container.homeOverviewPreferences.setSlideOrder(proposed)
                        hasUnsavedOrder = false
                        #if DEBUG
                        traceNativeMove("slideshow saved and verified=\(storedSlides)")
                        #endif
                    } catch {
                        #if DEBUG
                        traceNativeMove("slideshow save failed: \(error.localizedDescription)")
                        #endif
                        saveError = error.localizedDescription
                    }
                }
            }
        }
        .onAppear {
            #if DEBUG
            traceNativeMove("slideshow appear before=\(displayedSlides) stored=\(storedSlides) dirty=\(hasUnsavedOrder)")
            #endif
            if !hasUnsavedOrder { displayedSlides = storedSlides }
        }
        #if DEBUG
        .onDisappear { traceNativeMove("slideshow disappear") }
        .onChange(of: displayedSlides) { _, slides in traceNativeMove("slideshow list data=\(slides)") }
        #endif
        .onChange(of: storedSlides) { _, slides in
            if !hasUnsavedOrder, displayedSlides != slides { displayedSlides = slides }
        }
        .alert("Impossible d’enregistrer l’ordre", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(saveError ?? "Erreur inconnue") }
        .toolbar { ToolbarItem(placement: .topBarTrailing) { EditButton() } }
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
