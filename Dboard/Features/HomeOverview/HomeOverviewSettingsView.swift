import SwiftUI

struct HomeOverviewSettingsView: View {
    @Environment(AppContainer.self) private var container
    @State private var sourceSelection: HomeSourceSelection?
    @State private var cameraDraft: CameraAssociationDraft?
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
            NavigationLink("Sources") {
                Form {
                    Section("Sources") {
                        sourceRow("Lumières", keyPath: \.lightsGroupID, domains: ["group"])
                        sourceRow("Portes", keyPath: \.doorsGroupID, domains: ["group"])
                        sourceRow("Fenêtres", keyPath: \.windowsGroupID, domains: ["group"])
                        sourceRow("Lecteur de contrôle", keyPath: \.mediaPlayerEntityID, domains: ["media_player"])
                        sourceRow("Source des pochettes", keyPath: \.artworkMediaPlayerEntityID, domains: ["media_player"])
                        sourceRow("Alarme", keyPath: \.alarmEntityID, domains: ["alarm_control_panel"])
                        sourceRow("Météo", keyPath: \.weatherEntityID, domains: ["weather"])
                        sourceRow("Température extérieure", keyPath: \.outdoorTemperatureEntityID, domains: ["sensor"])
                        sourceRow("Température intérieure", keyPath: \.indoorTemperatureEntityID, domains: ["sensor"])
                        sourceRow("Humidité", keyPath: \.humidityEntityID, domains: ["sensor"])
                        sourceRow("Puissance", keyPath: \.currentPowerEntityID, domains: ["sensor"])
                        sourceRow("Énergie du jour", keyPath: \.todayEnergyEntityID, domains: ["sensor"])
                    }
                    Section("Lumières suivies") {
                        selectedEntities(preferences.includedLightIDs)
                            .onDelete { remove($0, from: \.includedLightIDs) }
                        Button("Ajouter une lumière", systemImage: "plus") {
                            chooseEntity("Ajouter une lumière", domains: ["light"]) { add($0, to: \.includedLightIDs) }
                }
                if !preferences.excludedLightIDs.isEmpty {
                    Text("Exclues du groupe").font(.caption).foregroundStyle(.secondary)
                    selectedEntities(preferences.excludedLightIDs)
                        .onDelete { remove($0, from: \.excludedLightIDs) }
                }
                Button("Exclure une lumière du groupe", systemImage: "minus.circle") {
                    chooseEntity("Exclure une lumière", domains: ["light"]) { add($0, to: \.excludedLightIDs) }
                }
            }
            Section("Ouvrants suivis") {
                selectedEntities(preferences.includedDoorIDs)
                    .onDelete { remove($0, from: \.includedDoorIDs) }
                Button("Ajouter une porte", systemImage: "plus") {
                    chooseEntity("Ajouter une porte", domains: ["binary_sensor"]) { add($0, to: \.includedDoorIDs) }
                }
                selectedEntities(preferences.includedWindowIDs)
                    .onDelete { remove($0, from: \.includedWindowIDs) }
                Button("Ajouter une fenêtre", systemImage: "plus") {
                    chooseEntity("Ajouter une fenêtre", domains: ["binary_sensor"]) { add($0, to: \.includedWindowIDs) }
                }
                if !preferences.additionalOpeningIDs.isEmpty {
                    Text("Complémentaires").font(.caption).foregroundStyle(.secondary)
                    selectedEntities(preferences.additionalOpeningIDs)
                        .onDelete { remove($0, from: \.additionalOpeningIDs) }
                }
                Button("Ajouter un ouvrant complémentaire", systemImage: "plus") {
                    chooseEntity("Ajouter un ouvrant", domains: ["binary_sensor"]) { add($0, to: \.additionalOpeningIDs) }
                }
            }
            Section("Caméras") {
                ForEach(preferences.cameraAssociations) { association in
                    Button { cameraDraft = .init(association: association) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(association.name).foregroundStyle(.primary)
                                Text(association.cameraEntityID).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: association.isEnabled ? "checkmark.circle.fill" : "circle")
                        }
                    }
                }
                .onDelete(perform: deleteCameras)
                .onMove(perform: moveCameras)
                Button("Ajouter une association", systemImage: "plus") { cameraDraft = .new }
                if !preferences.cameraAssociations.isEmpty {
                    Picker("Caméra par défaut", selection: preferenceBinding(\.defaultCameraID)) {
                        ForEach(preferences.cameraAssociations.filter(\.isEnabled)) { camera in
                            Text(camera.name).tag(camera.cameraEntityID)
                        }
                    }
                }
            }
                }
                .navigationTitle("Sources")
                .navigationBarTitleDisplayMode(.inline)
            }
            NavigationLink("Comportement") {
                Form {
                    Section("Comportement") {
                        preferenceToggle("Afficher la caméra détectée", \.automaticallyFocusesDetectedCamera)
                        Picker("Mise en avant", selection: preferenceBinding(\.detectionHighlightSeconds)) {
                            ForEach(HomeOverviewPreferences.allowedDetectionDurations, id: \.self) { Text("\($0) secondes").tag($0) }
                }
                preferenceToggle("Animations contextuelles", \.contextualAnimations)
                preferenceToggle("Garage et portail", \.showsAdditionalOpenings)
            }
                }
                .navigationTitle("Comportement")
                .navigationBarTitleDisplayMode(.inline)
            }
            Section {
                Button("Réinitialiser la configuration de l’Accueil", role: .destructive) { confirmsReset = true }
            } footer: { Text("Cette action ne modifie aucun dashboard ni les autres réglages de Dboard.") }
        }
        .navigationTitle("Accueil")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $sourceSelection) { selection in
            HomeEntityPicker(title: selection.title, domains: selection.domains, selection: selection.currentID) { id in selection.apply(id); sourceSelection = nil }
        }
        .sheet(item: $cameraDraft) { draft in
            CameraAssociationEditor(draft: draft) { association in saveCamera(association); cameraDraft = nil }
        }
        .confirmationDialog("Réinitialiser l’Accueil ?", isPresented: $confirmsReset, titleVisibility: .visible) {
            Button("Réinitialiser", role: .destructive) { container.homeOverviewPreferences.reset() }
            Button("Annuler", role: .cancel) {}
        } message: { Text("Seules les préférences du nouvel Accueil seront restaurées.") }
    }

    private func preferenceToggle(_ title: String, _ keyPath: WritableKeyPath<HomeOverviewPreferences, Bool>) -> some View {
        Toggle(title, isOn: preferenceBinding(keyPath))
    }
    private func preferenceBinding<Value>(_ keyPath: WritableKeyPath<HomeOverviewPreferences, Value>) -> Binding<Value> {
        Binding(get: { preferences[keyPath: keyPath] }, set: { value in var copy = preferences; copy[keyPath: keyPath] = value; container.homeOverviewPreferences.preferences = copy })
    }
    private func sourceRow(_ title: String, keyPath: WritableKeyPath<HomeOverviewPreferences, String>, domains: Set<String>) -> some View {
        let id = preferences[keyPath: keyPath]
        return Button {
            sourceSelection = .init(title: title, currentID: id, domains: domains) { newID in var copy = preferences; copy[keyPath: keyPath] = newID; container.homeOverviewPreferences.preferences = copy }
        } label: {
            HStack { VStack(alignment: .leading, spacing: 2) { Text(title).foregroundStyle(.primary); Text(container.entityStore.entity(id: id) == nil ? "Source introuvable" : (container.entityStore.entity(id: id)?.friendlyName ?? id)).font(.caption).foregroundStyle(container.entityStore.entity(id: id) == nil ? .orange : .secondary) }; Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
        }
    }
    private func deleteCameras(at offsets: IndexSet) { var copy = preferences; copy.cameraAssociations.remove(atOffsets: offsets); container.homeOverviewPreferences.preferences = copy }
    private func moveCameras(from offsets: IndexSet, to destination: Int) { var copy = preferences; copy.cameraAssociations.move(fromOffsets: offsets, toOffset: destination); for index in copy.cameraAssociations.indices { copy.cameraAssociations[index].priority = index }; container.homeOverviewPreferences.preferences = copy }
    private func saveCamera(_ association: HomeCameraAssociation) { var copy = preferences; if let index = copy.cameraAssociations.firstIndex(where: { $0.id == association.id }) { copy.cameraAssociations[index] = association } else { copy.cameraAssociations.append(association) }; container.homeOverviewPreferences.preferences = copy }
    private func chooseEntity(_ title: String, domains: Set<String>, apply: @escaping (String) -> Void) {
        sourceSelection = .init(title: title, currentID: "", domains: domains, apply: apply)
    }
    private func add(_ id: String, to keyPath: WritableKeyPath<HomeOverviewPreferences, [String]>) {
        var copy = preferences
        if !copy[keyPath: keyPath].contains(id) { copy[keyPath: keyPath].append(id) }
        container.homeOverviewPreferences.preferences = copy
    }
    private func remove(_ offsets: IndexSet, from keyPath: WritableKeyPath<HomeOverviewPreferences, [String]>) {
        var copy = preferences; copy[keyPath: keyPath].remove(atOffsets: offsets)
        container.homeOverviewPreferences.preferences = copy
    }
    private func selectedEntities(_ ids: [String]) -> some DynamicViewContent {
        ForEach(ids, id: \.self) { id in
            VStack(alignment: .leading, spacing: 2) {
                Text(container.entityStore.entity(id: id)?.friendlyName ?? id)
                Text(id).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct HomeSourceSelection: Identifiable {
    let id = UUID(); let title: String; let currentID: String; let domains: Set<String>; let apply: (String) -> Void
}

private struct HomeEntityPicker: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    let title: String; let domains: Set<String>; let selection: String; let onSelect: (String) -> Void
    @State private var query = ""
    @State private var catalogOwner = UUID()
    @State private var results = HACatalogSearchResult()
    @State private var resultGeneration: UUID?
    private var request: HACatalogSearchRequest { .init(text: query, domains: domains, style: .picker) }

    var body: some View {
        let visibleResults = resultGeneration == container.catalogAccess.cacheGeneration ? results : HACatalogSearchResult()
        NavigationStack {
            List(visibleResults.items) { item in
                Button { onSelect(item.id) } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.name ?? item.id).foregroundStyle(.primary)
                            Text(item.id).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if item.id == selection { Image(systemName: "checkmark") }
                    }
                }
            }
            .searchable(text: $query, prompt: "Rechercher une entité")
            .overlay {
                if visibleResults.compatibleCount == 0 {
                    ContentUnavailableView("Aucune entité compatible", systemImage: "square.stack.3d.up.slash")
                }
            }
            .navigationTitle(title)
            .toolbar { Button("Annuler") { dismiss() } }
        }
        .onAppear { container.catalogAccess.acquire(catalogOwner) }
        .onDisappear { container.catalogAccess.release(catalogOwner) }
        .task(id: CatalogSearchTaskID(request: request, revision: container.catalogAccess.indexRevision)) {
            let generation = container.catalogAccess.cacheGeneration
            do {
                let result = try await container.catalogAccess.search(request)
                try Task.checkCancellation()
                guard generation == container.catalogAccess.cacheGeneration else { return }
                results = result
                resultGeneration = generation
            } catch { }
        }
    }
}

private struct CameraAssociationDraft: Identifiable {
    let id: UUID; var name: String; var motionEntityID: String; var cameraEntityID: String; var isEnabled: Bool; var priority: Int
    init(association: HomeCameraAssociation) { id = association.id; name = association.name; motionEntityID = association.motionEntityID; cameraEntityID = association.cameraEntityID; isEnabled = association.isEnabled; priority = association.priority }
    static var new: Self { .init(association: .init(name: "Nouvelle caméra", motionEntityID: "", cameraEntityID: "", priority: 99)) }
    var association: HomeCameraAssociation { .init(id: id, name: name, motionEntityID: motionEntityID, cameraEntityID: cameraEntityID, isEnabled: isEnabled, priority: priority) }
}

private struct CameraAssociationEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: CameraAssociationDraft
    let onSave: (HomeCameraAssociation) -> Void
    var body: some View {
        DboardSheetContainer(title: "Association caméra") {
            Form {
                TextField("Nom affiché", text: $draft.name)
                TextField("Capteur de détection", text: $draft.motionEntityID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Entité caméra", text: $draft.cameraEntityID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Toggle("Activée", isOn: $draft.isEnabled)
                Stepper("Priorité : \(draft.priority)", value: $draft.priority, in: 0...99)
            }
        } leadingActions: {
            Button("Annuler") { dismiss() }
        } trailingActions: {
            Button("Enregistrer") { onSave(draft.association) }
                .disabled(
                    draft.name.trimmingCharacters(in: .whitespaces).isEmpty
                        || !draft.motionEntityID.contains(".")
                        || !draft.cameraEntityID.hasPrefix("camera.")
                )
        }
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
                    var proposed = displayedSlides
                    proposed.move(fromOffsets: source, toOffset: destination)
                    displayedSlides = proposed
                    hasUnsavedOrder = true
                    do {
                        try container.homeOverviewPreferences.setSlideOrder(proposed)
                        hasUnsavedOrder = false
                    } catch { saveError = error.localizedDescription }
                }
            }
        }
        .onAppear { if !hasUnsavedOrder { displayedSlides = storedSlides } }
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
