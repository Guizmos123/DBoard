import SwiftUI

struct EntityCatalogView: View {
    @Environment(AppContainer.self) private var container
    @State private var catalogOwner = UUID()
    @State private var searchText = ""
    @State private var selectedDomain = "Tous"

    @State private var results = HACatalogSearchResult()
    @State private var resultGeneration: UUID?

    private var request: HACatalogSearchRequest {
        .init(text: searchText, domains: selectedDomain == "Tous" ? [] : [selectedDomain])
    }

    var body: some View {
        let visibleResults = resultGeneration == container.catalogAccess.cacheGeneration ? results : HACatalogSearchResult()
        let categories = visibleResults.categories
        List {
            CatalogSynchronizationSection()

            Section {
                Picker("Domaine", selection: $selectedDomain) {
                    ForEach(["Tous"] + visibleResults.domains, id: \.self) { Text($0).tag($0) }
                }
            }

            if categories.isEmpty {
                Section("Catalogue") {
                    ContentUnavailableView.search(text: searchText)
                }
            } else {
                ForEach(categories) { category in
                    Section("\(category.title) (\(category.items.count))") {
                        ForEach(category.items) { item in
                            NavigationLink(value: item.id) {
                                CatalogEntityRow(entityID: item.id)
                            }
                        }
                    }
                }
            }
        }
        .navigationDestination(for: String.self) { entityID in
            EntityDetailView(entityID: entityID)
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
        .navigationTitle("Entités")
        .searchable(text: $searchText, prompt: "Nom ou entity_id")
    }
}

private struct CatalogSynchronizationSection: View {
    @Environment(AppContainer.self) private var container
    var body: some View {
        Section("Synchronisation") {
            LabeledContent("État") {
                HStack(spacing: 6) {
                    Text(syncDescription)
                    EntityStateIndicator(isValid: container.catalogAccess.store.syncState == .synchronized)
                }
            }
            LabeledContent("Entités", value: container.catalogAccess.lastKnownCount.formatted())
            if let date = container.catalogAccess.store.lastSuccessfulSync {
                LabeledContent("Dernière mise à jour") {
                    Text(date, format: .dateTime.day().month().hour().minute().second())
                }
            }
        }
    }

    private var syncDescription: String {
        switch container.catalogAccess.store.syncState {
        case .idle: "En attente"
        case .synchronizing: "Synchronisation…"
        case .synchronized: "À jour"
        case .stale: "Données hors ligne"
        case let .failed(message): message
        }
    }
}

/// State ticks invalidate only the corresponding visible row, never the search index.
private struct CatalogEntityRow: View {
    @Environment(AppContainer.self) private var container
    let entityID: String
    var body: some View {
        if let entity = container.catalogAccess.store.entity(id: entityID) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entity.friendlyName ?? entity.entityID)
                Text("\(entity.entityID) · \(entity.state)")
                    .font(.caption)
                    .foregroundStyle(entity.availability == .available ? Color.secondary : Color.orange)
            }
        }
    }
}

private struct EntityStateIndicator: View {
    let isValid: Bool

    var body: some View {
        Image(systemName: isValid ? "checkmark.circle.fill" : "xmark.circle.fill")
            .foregroundStyle(isValid ? Color.green : Color.red)
            .accessibilityLabel(isValid ? "État disponible" : "État indisponible ou en erreur")
    }
}

private struct EntityDetailView: View {
    @Environment(AppContainer.self) private var container
    let entityID: String
    @State private var catalogOwner = UUID()

    private var entity: HAEntity? { container.catalogAccess.store.entity(id: entityID) }
    private var catalogEntry: EntityCatalogEntry? { container.entityCatalog.entriesByID[entityID] }

    private var visibleAttributes: [(String, JSONValue)] {
        (entity?.attributes ?? [:])
            .filter { key, _ in
                !["token", "password", "secret", "authorization", "api_key"].contains {
                    key.localizedCaseInsensitiveContains($0)
                }
            }
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
    }

    var body: some View {
        List {
            if let entity {
                Section("État") {
                    LabeledContent("entity_id", value: entity.entityID)
                    LabeledContent("Valeur") {
                        HStack(spacing: 6) {
                            Text(entity.state)
                            EntityStateIndicator(isValid: entity.availability == .available
                                && !["", "error"].contains(entity.state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()))
                        }
                    }
                    if let unit = entity.unitOfMeasurement { LabeledContent("Unité", value: unit) }
                    if let date = entity.lastUpdated {
                        LabeledContent("Mise à jour") { Text(date, format: .dateTime) }
                    }
                }
                CommandDiagnosticSection(entity: entity)
                Section("Registre") {
                    LabeledContent("Domaine", value: entity.domain)
                    if let area = catalogEntry?.areaID { LabeledContent("Zone", value: area) }
                    if let device = catalogEntry?.deviceID { LabeledContent("Appareil", value: device) }
                    if let platform = catalogEntry?.platform { LabeledContent("Plateforme", value: platform) }
                }
                Section("Attributs") {
                    ForEach(visibleAttributes, id: \.0) { key, value in
                        LabeledContent(key, value: value.displayValue)
                    }
                }
            } else {
                ContentUnavailableView("Entité absente", systemImage: "questionmark.circle")
            }
        }
        .onAppear {
            container.catalogAccess.acquire(catalogOwner)
            container.entityStore.retainDependency(entityID)
            if container.entityStore.syncState == .synchronized,
               container.catalogAccess.store.syncState == .synchronized,
               container.entityStore.entity(id: entityID) == nil, let entity {
                container.entityStore.apply(.init(added: [entityID: entity]))
            }
        }
        .onDisappear {
            container.entityStore.releaseDependency(entityID)
            container.catalogAccess.release(catalogOwner)
        }
        .navigationTitle(entity?.friendlyName ?? entityID)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct CommandDiagnosticSection: View {
    @Environment(AppContainer.self) private var container
    let entity: HAEntity
    @State private var brightness: Double = 128
    @State private var pendingConfirmation: HACommand?

    private var capabilities: HALightCapabilities { HALightCapabilities(entity: entity) }
    private var status: HACommandStatus? { container.commandClient.statuses[entity.entityID] }
    private var isSending: Bool { if case .sending = status { true } else { false } }

    @ViewBuilder
    var body: some View {
        if ["light", "switch", "scene", "script"].contains(entity.domain) {
            Section("Commandes de diagnostic") {
                LabeledContent("État actuel", value: entity.state)
                if let status { Text(status.description).foregroundStyle(statusColor(status)) }
                switch entity.domain {
                case "light": lightControls
                case "switch": binaryControls(
                    on: .switchTurnOn(entityID: entity.entityID),
                    off: .switchTurnOff(entityID: entity.entityID)
                )
                case "scene": confirmationButton("Déclencher la scène", command: .sceneTurnOn(entityID: entity.entityID))
                case "script": confirmationButton("Exécuter le script", command: .scriptTurnOn(entityID: entity.entityID))
                default: EmptyView()
                }
            }
            .confirmationDialog(
                "Confirmer l’action", isPresented: Binding(
                    get: { pendingConfirmation != nil },
                    set: { if !$0 { pendingConfirmation = nil } }
                ), titleVisibility: .visible
            ) {
                Button("Exécuter", role: .destructive) {
                    guard let command = pendingConfirmation else { return }
                    pendingConfirmation = nil
                    Task { await container.commandClient.execute(command) }
                }
                Button("Annuler", role: .cancel) { pendingConfirmation = nil }
            } message: {
                Text("Home Assistant exécutera explicitement cette scène ou ce script.")
            }
        }
    }

    @ViewBuilder private var lightControls: some View {
        binaryControls(
            on: .lightTurnOn(entityID: entity.entityID),
            off: .lightTurnOff(entityID: entity.entityID)
        )
        if capabilities.supportsBrightness {
            VStack(alignment: .leading) {
                Text("Luminosité : \(Int(brightness))")
                Slider(value: $brightness, in: 1...255, step: 1) { editing in
                    if editing {
                        container.commandClient.scheduleBrightness(
                            entityID: entity.entityID, brightness: UInt8(brightness)
                        )
                    } else {
                        container.commandClient.cancelScheduledBrightness(entityID: entity.entityID)
                        Task {
                            await container.commandClient.execute(.lightTurnOn(
                                entityID: entity.entityID,
                                parameters: .init(brightness: UInt8(brightness))
                            ))
                        }
                    }
                }
            }
        }
    }

    private func binaryControls(on: HACommand, off: HACommand) -> some View {
        HStack {
            Button("Activer") { Task { await container.commandClient.execute(on) } }
            Spacer()
            Button("Désactiver") { Task { await container.commandClient.execute(off) } }
        }
        .disabled(isSending || entity.availability == .unavailable)
    }

    private func confirmationButton(_ title: String, command: HACommand) -> some View {
        Button(title) { pendingConfirmation = command }
            .disabled(isSending || entity.availability == .unavailable)
    }

    private func statusColor(_ status: HACommandStatus) -> Color {
        switch status {
        case .confirmed: .green
        case .failed: .red
        case .uncertain: .orange
        case .sending, .accepted: .secondary
        }
    }
}
