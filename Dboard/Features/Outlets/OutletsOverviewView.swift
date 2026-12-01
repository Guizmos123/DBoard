import SwiftUI

/// Discovery reads only the synchronized switch domain, on metadata changes.
struct OutletsOverviewView: View {
    @Environment(AppContainer.self) private var container
    @State private var outletIDs: [String] = []

    private struct Discovery: Equatable {
        let metadata: Int
        let registry: Int
    }

    var body: some View {
        List {
            if container.entityStore.syncState != .synchronized {
                Section {
                    Label(synchronizationLabel, systemImage: "arrow.triangle.2.circlepath")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                if outletIDs.isEmpty && container.entityStore.syncState != .synchronized {
                    ContentUnavailableView("Prises indisponibles", systemImage: "powerplug",
                        description: Text(synchronizationLabel))
                        .listRowBackground(Color.clear)
                } else if outletIDs.isEmpty {
                    ContentUnavailableView("Aucune prise identifiable", systemImage: "powerplug",
                        description: Text("Les prises doivent être identifiées comme telles par Home Assistant parmi les entités suivies par DBoard."))
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(outletIDs, id: \.self) { id in
                        OutletCard(entityID: id)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }
            } header: {
                Text("Prises").font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary).textCase(nil)
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(.custom(12))
        .listRowSpacing(0)
        .scrollContentBackground(.hidden)
        .contentMargins(.vertical, 16, for: .scrollContent)
        .task(id: Discovery(metadata: container.entityStore.metadataRevision, registry: container.entityCatalog.revision)) {
            // No discovery or sorting during row layout or ordinary ON/OFF updates.
            let catalog = container.entityCatalog.entriesByID
            let ids = container.entityStore.entities(in: "switch")
                .filter { entity in
                    entity.attributes["device_class"]?.stringValue == "outlet"
                        && catalog[entity.entityID]?.disabled != true
                        && catalog[entity.entityID]?.hidden != true
                }
                .map(\.entityID).sorted()
            if ids != outletIDs { outletIDs = ids }
        }
    }

    private var synchronizationLabel: String {
        guard container.homeAssistantClient.state == .connected else { return "Home Assistant déconnecté" }
        switch container.entityStore.syncState {
        case .failed: return "Synchronisation impossible"
        case .stale: return "Données non actualisées"
        default: return "Synchronisation en cours…"
        }
    }
}

private struct OutletCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.colorScheme) private var colorScheme
    @State private var executing = false
    let entityID: String
    private var entity: HAEntity? { container.entityStore.entity(id: entityID) }
    private var busy: Bool { executing || container.commandClient.isInProgress(entityID: entityID) }
    private var canControl: Bool {
        container.entityStore.syncState == .synchronized
            && container.homeAssistantClient.state == .connected
            && entity?.attributes["device_class"]?.stringValue == "outlet"
            && ["on", "off"].contains(entity?.state ?? "") && !busy
    }

    var body: some View {
        let source = entity
        let name = source?.friendlyName ?? entityID
        let isOn = source?.state == "on"
        let unavailable = source?.availability == .unavailable
        let state = unavailable ? "Indisponible" : isOn ? "Activée" : source?.state == "off" ? "Désactivée" : "Inconnu"
        let tint = SemanticColor.lighting.color(for: colorScheme)
        PowerCardSurface(isOn: isOn, isUnavailable: unavailable, tint: tint) {
            HStack(spacing: 12) {
                Image(systemName: unavailable ? "wifi.slash" : "powerplug.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(isOn ? tint : .secondary)
                    .frame(minWidth: 44, minHeight: 44).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text(state).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    let message = feedback(fallback: state)
                    if message != state {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Button(isOn ? "Éteindre" : "Allumer", systemImage: "power", action: toggle)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(!canControl)
                    .accessibilityLabel("\(isOn ? "Éteindre" : "Allumer") \(name)")
                    .accessibilityValue(state)
            }
        }
    }

    private func feedback(fallback: String) -> String {
        if busy { return "Confirmation HA…" }
        switch container.commandClient.statuses[entityID] {
        case let .failed(_, message), let .uncertain(_, message): return message
        default: return fallback
        }
    }

    private func toggle() {
        guard canControl else { return }
        executing = true
        Task {
            defer { executing = false }
            // Revalidate the latest source at invocation; no optimistic state is stored.
            guard container.entityStore.syncState == .synchronized,
                  container.homeAssistantClient.state == .connected,
                  let current = entity, current.attributes["device_class"]?.stringValue == "outlet",
                  ["on", "off"].contains(current.state),
                  !container.commandClient.isInProgress(entityID: entityID) else { return }
            let command: HACommand = current.state == "on"
                ? .switchTurnOff(entityID: entityID) : .switchTurnOn(entityID: entityID)
            await container.commandClient.execute(command)
        }
    }
}
