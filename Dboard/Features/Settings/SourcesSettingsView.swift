import SwiftUI

private enum SourceCategory: String, CaseIterable, Identifiable {
    case lights = "Lumières", outlets = "Prises", openings = "Ouvrants", security = "Sécurité", cameras = "Caméras"
    case weather = "Météo", climate = "Climat", energy = "Énergie", media = "Lecteurs multimédias"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .lights: "lightbulb.fill"
        case .outlets: "powerplug.fill"
        case .openings: "door.garage.closed"
        case .security: "shield.fill"
        case .cameras: "video.fill"
        case .weather: "cloud.sun.fill"
        case .climate: "thermometer.medium"
        case .energy: "bolt.fill"
        case .media: "play.rectangle.fill"
        }
    }
}

struct SourcesSettingsView: View {
    @Environment(AppContainer.self) private var container
    var body: some View {
        List {
            Section("Appareils & équipements") { rows([.lights, .outlets, .openings, .security, .cameras]) }
            Section("Environnement") { rows([.weather, .climate, .energy]) }
            Section("Multimédia") { rows([.media]) }
        }
        .navigationTitle("Sources & entités")
        .navigationBarTitleDisplayMode(.inline)
    }
    private func rows(_ categories: [SourceCategory]) -> some View {
        ForEach(categories) { category in
            NavigationLink {
                SourcesCategoryView(category: category)
            } label: {
                HStack(spacing: 12) {
                    DboardIconView(icon: .system(category.symbol), size: .regular, semanticColor: .neutral,
                        state: .active, accessibilityLabel: category.rawValue).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(category.rawValue)
                        Text(summary(category)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
    }
    private func summary(_ category: SourceCategory) -> String {
        let preferences = container.homeOverviewPreferences.preferences
        switch category {
        case .lights: return preferences.lightsGroupID
        case .outlets: return "\(preferences.configuredOutletIDs.count) prises sélectionnées"
        case .openings: return "\(preferences.doorsGroupID) · \(preferences.windowsGroupID)"
        case .security: return preferences.alarmEntityID
        case .cameras: return "\(preferences.cameraAssociations.count) associations"
        case .weather: return preferences.weatherEntityID
        case .climate: return preferences.indoorTemperatureEntityID
        case .energy: return preferences.currentPowerEntityID
        case .media: return "Contrôle et pochettes indépendants"
        }
    }

}

private struct SourcesCategoryView: View {
    @Environment(AppContainer.self) private var container
    let category: SourceCategory
    @State private var sourceSelection: HomeSourceSelection?
    @State private var cameraDraft: CameraAssociationDraft?
    @State private var showsOutletsPicker = false
    private var preferences: HomeOverviewPreferences { container.homeOverviewPreferences.preferences }

    var body: some View {
        Form {
            switch category {
            case .lights:
                Section { sourceRow("Groupe", keyPath: \.lightsGroupID, domains: ["group"]) }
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
            case .outlets:
                Section {
                    selectedEntities(preferences.configuredOutletIDs)
                        .onDelete { offsets in
                            var ids = preferences.configuredOutletIDs
                            ids.remove(atOffsets: offsets)
                            outletsSelection.wrappedValue = ids
                        }
                    Button("Choisir les prises", systemImage: "plus") { showsOutletsPicker = true }
                } header: { Text("\(preferences.configuredOutletIDs.count) prises configurées") }
                footer: { Text("Sélectionnez les switches à synchroniser et contrôler. Les prises identifiées par Home Assistant sont proposées en premier ; les autres switches restent sélectionnables.") }
                if !preferences.configuredOutletIDs.isEmpty {
                    Section {
                        ForEach(preferences.configuredOutletIDs, id: \.self) { outletID in
                            outletPowerRow(outletID)
                        }
                    } header: {
                        Text("Capteurs de puissance")
                    } footer: {
                        Text("Un capteur compatible est associé automatiquement si le registre Home Assistant identifie une seule source sur l’appareil. Vous pouvez choisir le capteur manuellement.")
                    }
                }
            case .openings:
                Section {
                    sourceRow("Portes", keyPath: \.doorsGroupID, domains: ["group"])
                    sourceRow("Fenêtres", keyPath: \.windowsGroupID, domains: ["group"])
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
                    chooseEntity("Ajouter un ouvrant", domains: ["binary_sensor", "cover"]) { add($0, to: \.additionalOpeningIDs) }
                }
            }

            case .security:
                Section { sourceRow("Centrale d’alarme", keyPath: \.alarmEntityID, domains: ["alarm_control_panel"]) }
            case .cameras:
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

                Section("Détection") {
                    Toggle("Afficher la caméra détectée", isOn: preferenceBinding(\.automaticallyFocusesDetectedCamera))
                    Picker("Mise en avant", selection: preferenceBinding(\.detectionHighlightSeconds)) {
                        ForEach(HomeOverviewPreferences.allowedDetectionDurations, id: \.self) { Text("\($0) secondes").tag($0) }
                    }
                }
            case .weather:
                sourceRow("Météo", keyPath: \.weatherEntityID, domains: ["weather"])
                sourceRow("Température extérieure", keyPath: \.outdoorTemperatureEntityID, domains: ["sensor"])
            case .climate:
                sourceRow("Température intérieure", keyPath: \.indoorTemperatureEntityID, domains: ["sensor"])
                sourceRow("Humidité", keyPath: \.humidityEntityID, domains: ["sensor"])
            case .energy:
                sourceRow("Puissance", keyPath: \.currentPowerEntityID, domains: ["sensor"])
                sourceRow("Énergie du jour", keyPath: \.todayEnergyEntityID, domains: ["sensor"])
            case .media:
                sourceRow("Lecteur de contrôle", keyPath: \.mediaPlayerEntityID, domains: ["media_player"])
                sourceRow("Source des pochettes", keyPath: \.artworkMediaPlayerEntityID, domains: ["media_player"])
            }
        }
        .navigationTitle(category.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if category == .cameras { ToolbarItem(placement: .topBarTrailing) { EditButton() } } }
        .sheet(item: $sourceSelection) { selection in
            HomeEntityPicker(title: selection.title, domains: selection.domains, selection: selection.currentID,
                onSelect: { id in selection.apply(id); sourceSelection = nil },
                preferredDeviceClass: selection.onUseAutomatic != nil ? "power" : nil,
                onUseAutomatic: selection.onUseAutomatic.map { useAutomatic in
                    { useAutomatic(); sourceSelection = nil }
                })
        }
        .sheet(item: $cameraDraft) { draft in
            CameraAssociationEditor(draft: draft) { association in saveCamera(association); cameraDraft = nil }
        }
        .sheet(isPresented: $showsOutletsPicker) {
            HomeEntityPicker(title: "Choisir les prises", domains: ["switch"], selection: "", onSelect: { _ in },
                selections: outletsSelection, preferredDeviceClass: "outlet")
        }
        .onChange(of: outletDiscovery, initial: true) { _, discovery in
            if discovery != nil { refreshAutomaticOutletPower() }
        }
    }
    private struct OutletDiscovery: Equatable {
        let outlets: [String]
        let registryRevision: Int
        let metadataRevision: Int
    }

    private var outletDiscovery: OutletDiscovery? {
        guard category == .outlets, container.catalogAccess.store.syncState == .synchronized else { return nil }
        return .init(outlets: preferences.configuredOutletIDs, registryRevision: container.entityCatalog.revision,
                     metadataRevision: container.catalogAccess.store.metadataRevision)
    }

    private func refreshAutomaticOutletPower() {
        guard outletDiscovery != nil else { return }
        var copy = preferences
        let associations = container.entityCatalog.resolveOutletPower(
            in: copy, entities: container.catalogAccess.store.entitiesByID
        )
        guard associations != copy.outletPowerAssociations else { return }
        copy.outletPowerAssociations = associations
        container.homeOverviewPreferences.preferences = copy
    }

    private func outletPowerRow(_ outletID: String) -> some View {
        let name = container.entityStore.entity(id: outletID)?.friendlyName ?? outletID
        let sensorID = preferences.outletPowerSensorID(for: outletID)
        let sensorName = sensorID.map {
            container.entityStore.entity(id: $0)?.friendlyName ?? $0
        }
        return Button {
            sourceSelection = .init(title: "Capteur de puissance", currentID: sensorID ?? "", domains: ["sensor"],
                onUseAutomatic: {
                    var copy = preferences
                    copy.outletPowerAssociations.removeValue(forKey: outletID)
                    if outletDiscovery != nil {
                        copy.outletPowerAssociations = container.entityCatalog.resolveOutletPower(
                            in: copy, entities: container.catalogAccess.store.entitiesByID
                        )
                    }
                    container.homeOverviewPreferences.preferences = copy
                }) { id in
                    var copy = preferences
                    guard copy.configuredOutletIDs.contains(outletID),
                          let sensor = container.catalogAccess.store.entity(id: id),
                          OutletPowerAssociation.wattsPerUnit(of: sensor) != nil else { return }
                    copy.outletPowerAssociations[outletID] = .init(sensorID: id, isAutomatic: false)
                    container.homeOverviewPreferences.preferences = copy
                }
        } label: {
            LabeledContent(name) {
                Text(sensorName ?? "Choisir un capteur")
            }
        }
    }

    private var outletsSelection: Binding<[String]> {
        Binding(get: { preferences.configuredOutletIDs }, set: { ids in
            var copy = preferences
            copy.selectedOutletIDs = ids
            copy.selectedOutletIDs = copy.configuredOutletIDs
            container.homeOverviewPreferences.preferences = copy
        })
    }
    private func preferenceBinding<Value>(_ keyPath: WritableKeyPath<HomeOverviewPreferences, Value>) -> Binding<Value> {
        Binding(get: { preferences[keyPath: keyPath] }, set: { value in
            var copy = preferences; copy[keyPath: keyPath] = value; container.homeOverviewPreferences.preferences = copy
        })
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
    let id = UUID()
    let title: String; let currentID: String; let domains: Set<String>
    var onUseAutomatic: (() -> Void)? = nil
    let apply: (String) -> Void
}

private struct HomeEntityPicker: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    let title: String; let domains: Set<String>; let selection: String; let onSelect: (String) -> Void
    var selections: Binding<[String]>? = nil
    var preferredDeviceClass: String? = nil
    var onUseAutomatic: (() -> Void)? = nil
    @State private var query = ""
    @State private var catalogOwner = UUID()
    @State private var results = HACatalogSearchResult()
    @State private var resultGeneration: UUID?
    private var request: HACatalogSearchRequest { .init(text: query, domains: domains, style: .picker) }
    private var requiresPowerSensor: Bool { onUseAutomatic != nil }

    var body: some View {
        let visibleResults = resultGeneration == container.catalogAccess.cacheGeneration ? results : HACatalogSearchResult()
        NavigationStack {
            List {
                ForEach(visibleResults.items) { item in
                    pickerRow(item)
                }
                if let onUseAutomatic {
                    if visibleResults.items.isEmpty && resultGeneration == container.catalogAccess.cacheGeneration {
                        Text("Aucun capteur de puissance compatible").foregroundStyle(.secondary)
                    }
                    Button("Association automatique", systemImage: "link", action: onUseAutomatic)
                }
            }
            .searchable(text: $query, prompt: "Rechercher une entité")
            .overlay {
                if case let .failed(message) = container.catalogAccess.store.syncState {
                    ContentUnavailableView("Catalogue indisponible", systemImage: "exclamationmark.triangle", description: Text(message))
                } else if container.catalogAccess.store.syncState != .synchronized {
                    ProgressView("Chargement des entités…")
                } else if visibleResults.compatibleCount == 0 && !requiresPowerSensor {
                    ContentUnavailableView("Aucune entité compatible", systemImage: "square.stack.3d.up.slash")
                }
            }
            .navigationTitle(title)
            .toolbar { Button(selections == nil ? "Annuler" : "Terminer") { dismiss() } }
        }
        .onAppear { container.catalogAccess.acquire(catalogOwner) }
        .onDisappear { container.catalogAccess.release(catalogOwner) }
        .task(id: CatalogSearchTaskID(request: request, revision: container.catalogAccess.indexRevision,
                                     metadataRevision: requiresPowerSensor ? container.catalogAccess.store.metadataRevision : nil)) {
            let generation = container.catalogAccess.cacheGeneration
            do {
                var result = try await container.catalogAccess.search(request)
                if requiresPowerSensor {
                    result.items = result.items.filter { item in
                        guard let sensor = container.catalogAccess.store.entity(id: item.id) else { return false }
                        return OutletPowerAssociation.wattsPerUnit(of: sensor) != nil
                    }
                }
                if let preferredDeviceClass {
                    let preferred = Set(result.items.compactMap { item in
                        container.catalogAccess.store.entity(id: item.id)?.attributes["device_class"]?.stringValue == preferredDeviceClass ? item.id : nil
                    })
                    result.items = result.items.filter { preferred.contains($0.id) } + result.items.filter { !preferred.contains($0.id) }
                }
                try Task.checkCancellation()
                guard generation == container.catalogAccess.cacheGeneration else { return }
                results = result
                resultGeneration = generation
            } catch { }
        }
    }

    private func pickerRow(_ item: HACatalogSearchResult.Item) -> some View {
        Button {
            if let selections {
                var ids = selections.wrappedValue
                if ids.contains(item.id) { ids.removeAll { $0 == item.id } } else { ids.append(item.id) }
                selections.wrappedValue = ids
            } else { onSelect(item.id) }
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(item.name ?? item.id).foregroundStyle(.primary)
                    Text(item.id).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if selections?.wrappedValue.contains(item.id) ?? (item.id == selection) { Image(systemName: "checkmark") }
            }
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

