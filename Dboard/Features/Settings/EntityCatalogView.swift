import SwiftUI

struct EntityCatalogView: View {
    @Environment(AppContainer.self) private var container
    @State private var searchText = ""
    @State private var selectedDomain = "Tous"

    private var entities: [HAEntity] {
        container.entityStore.entities
            .filter { selectedDomain == "Tous" || $0.domain == selectedDomain }
            .filter {
                searchText.isEmpty
                    || $0.entityID.localizedCaseInsensitiveContains(searchText)
                    || ($0.friendlyName?.localizedCaseInsensitiveContains(searchText) ?? false)
            }
            .sorted { $0.entityID.localizedStandardCompare($1.entityID) == .orderedAscending }
    }

    private var domains: [String] {
        ["Tous"] + Set(container.entityStore.entities.map(\.domain)).sorted()
    }

    var body: some View {
        List {
            Section("Synchronisation") {
                LabeledContent("État", value: syncDescription)
                LabeledContent("Entités", value: container.entityStore.count.formatted())
                if let date = container.entityStore.lastSuccessfulSync {
                    LabeledContent("Dernière mise à jour") {
                        Text(date, format: .dateTime.day().month().hour().minute().second())
                    }
                }
            }

            Section {
                Picker("Domaine", selection: $selectedDomain) {
                    ForEach(domains, id: \.self) { Text($0).tag($0) }
                }
            }

            Section("Catalogue") {
                if entities.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    ForEach(entities) { entity in
                        NavigationLink {
                            EntityDetailView(
                                entity: entity,
                                catalogEntry: container.entityCatalog.entriesByID[entity.entityID]
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entity.friendlyName ?? entity.entityID)
                                Text("\(entity.entityID) · \(entity.state)")
                                    .font(.caption)
                                    .foregroundStyle(entity.availability == .available ? .secondary : .orange)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Entités")
        .searchable(text: $searchText, prompt: "Nom ou entity_id")
    }

    private var syncDescription: String {
        switch container.entityStore.syncState {
        case .idle: "En attente"
        case .synchronizing: "Synchronisation…"
        case .synchronized: "À jour"
        case .stale: "Données hors ligne"
        case let .failed(message): message
        }
    }
}

private struct EntityDetailView: View {
    let entity: HAEntity
    let catalogEntry: EntityCatalogEntry?

    private var visibleAttributes: [(String, JSONValue)] {
        entity.attributes
            .filter { key, _ in
                !["token", "password", "secret", "authorization", "api_key"].contains {
                    key.localizedCaseInsensitiveContains($0)
                }
            }
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
    }

    var body: some View {
        List {
            Section("État") {
                LabeledContent("entity_id", value: entity.entityID)
                LabeledContent("Valeur", value: entity.state)
                if let unit = entity.unitOfMeasurement { LabeledContent("Unité", value: unit) }
                if let date = entity.lastUpdated {
                    LabeledContent("Mise à jour") { Text(date, format: .dateTime) }
                }
            }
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
        }
        .navigationTitle(entity.friendlyName ?? entity.entityID)
        .navigationBarTitleDisplayMode(.inline)
    }
}
