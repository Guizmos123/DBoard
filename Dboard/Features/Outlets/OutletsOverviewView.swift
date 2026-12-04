import SwiftUI

/// Explicit associations survive missing or temporarily unavailable HA entities.
struct OutletsOverviewView: View {
    @Environment(AppContainer.self) private var container
    private var preferences: HomeOverviewPreferences { container.homeOverviewPreferences.preferences }

    var body: some View {
        let outletIDs = preferences.configuredOutletIDs
        List {
            if container.entityStore.syncState != .synchronized {
                Section {
                    Label(synchronizationLabel, systemImage: "arrow.triangle.2.circlepath")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                if outletIDs.isEmpty {
                    ContentUnavailableView("Aucune prise configurée", systemImage: "powerplug",
                        description: Text("Ajoutez vos prises et ventilateurs dans Paramètres > Sources & entités > Prises."))
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(outletIDs, id: \.self) { id in
                        OutletCard(entityID: id, powerSensorID: preferences.outletPowerSensorID(for: id))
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
    let powerSensorID: String?
    private var watts: Double? {
        guard container.entityStore.syncState == .synchronized,
              let powerSensorID, let sensor = container.entityStore.entity(id: powerSensorID) else { return nil }
        return OutletPowerAssociation.watts(from: sensor)
    }
    private var entity: HAEntity? { container.entityStore.entity(id: entityID) }
    private var isFan: Bool { entityID.hasPrefix("fan.") }
    private var busy: Bool { executing || container.commandClient.isInProgress(entityID: entityID) }
    private var canControl: Bool {
        container.entityStore.syncState == .synchronized
            && container.homeAssistantClient.state == .connected
            && container.homeOverviewPreferences.preferences.configuredOutletIDs.contains(entityID)
            && (entity?.domain == "switch" || entity?.domain == "fan") && entity?.availability == .available
            && ["on", "off"].contains(entity?.state ?? "") && !busy
    }

    var body: some View {
        let source = entity
        let name = source?.friendlyName ?? entityID
        let isOn = source?.state == "on"
        let unavailable = source?.availability == .unavailable
        let state = unavailable ? "Indisponible" : isOn ? (isFan ? "Activé" : "Activée") : source?.state == "off" ? (isFan ? "Désactivé" : "Désactivée") : "Inconnu"
        let tint = SemanticColor.lighting.color(for: colorScheme)
        PowerCardSurface(isOn: isOn, isUnavailable: unavailable, tint: tint) {
            HStack(spacing: 12) {
                Image(systemName: unavailable ? "wifi.slash" : (isFan ? "fan.fill" : "powerplug.fill"))
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(isOn ? tint : .secondary)
                    .frame(minWidth: 44, minHeight: 44).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text(state).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let watts {
                        let value = watts.formatted(.number.precision(.significantDigits(1...4)))
                        Label("\(value) W", systemImage: "bolt.fill")
                            .font(.caption).foregroundStyle(.secondary)
                    }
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
                  let current = entity, current.availability == .available,
                  container.homeOverviewPreferences.preferences.configuredOutletIDs.contains(entityID),
                  ["on", "off"].contains(current.state),
                  !container.commandClient.isInProgress(entityID: entityID) else { return }
            let command: HACommand
            switch (current.domain, current.state) {
            case ("switch", "on"): command = .switchTurnOff(entityID: entityID)
            case ("switch", "off"): command = .switchTurnOn(entityID: entityID)
            case ("fan", "on"): command = .fanTurnOff(entityID: entityID)
            case ("fan", "off"): command = .fanTurnOn(entityID: entityID)
            default: return
            }
            await container.commandClient.execute(command)
        }
    }
}
