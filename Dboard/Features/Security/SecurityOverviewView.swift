import SwiftUI

struct SecurityOverviewView: View {
    var body: some View {
        List {
            Section {
                AlarmoControlCard()
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } header: {
                Text("Alarme")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .textCase(nil)
            }
            Section {
                Grid(horizontalSpacing: 12) {
                    GridRow {
                        SecurityAccessCard(title: "Portail", entityID: "cover.portail", isGarage: false)
                        SecurityAccessCard(title: "Garage", entityID: "cover.porte_garage", isGarage: true)
                    }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } header: {
                Text("Accès")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .textCase(nil)
            }
            Section {
                HStack(alignment: .top, spacing: 12) {
                    SecurityOpeningCard(group: .doors)
                    SecurityOpeningCard(group: .windows)
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } header: {
                Text("Ouvrants")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .textCase(nil)
            }
            Section {
                SecurityBatteriesCard()
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } header: {
                Text("Batteries")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .textCase(nil)
            }
            Section {
                SecurityCamerasCard()
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } header: {
                Text("Caméras")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .textCase(nil)
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(.custom(12))
        .listRowSpacing(0)
        .scrollContentBackground(.hidden)
        .contentMargins(.vertical, 16, for: .scrollContent)
    }
}

struct SecuritySurface<Content: View>: View {
    var tint: Color? = nil
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(LayoutTokens.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular.tint(tint?.opacity(0.35)), in: .rect(cornerRadius: LayoutTokens.cardRadius))
    }
}

private struct SecurityAccessCard: View {
    @Environment(AppContainer.self) private var container
    @State private var pending: HACommand?
    @State private var sending = false
    @State private var feedback: String?
    let title: String
    let entityID: String
    let isGarage: Bool

    private var entity: HAEntity? { container.entityStore.entity(id: entityID) }
    private var moving: Bool { entity?.state == "opening" || entity?.state == "closing" }
    private var busy: Bool { sending || container.commandClient.isInProgress(entityID: entityID) }
    private var command: HACommand? {
        guard let entity, entity.availability == .available else { return nil }
        let features = entity.attributes["supported_features"]?.intValue ?? 0
        if entity.state == "closed", features & 1 != 0 { return .coverOpen(entityID: entityID) }
        if entity.state == "open", features & 2 != 0 { return .coverClose(entityID: entityID) }
        return nil
    }
    private var enabled: Bool {
        command != nil && !busy && !moving && container.homeAssistantClient.state == .connected
            && container.entityStore.syncState == .synchronized
    }
    private var confirmedState: String? {
        guard container.homeAssistantClient.state == .connected,
              container.entityStore.syncState == .synchronized,
              let entity, entity.availability == .available else { return nil }
        return entity.state
    }
    private var symbol: String {
        switch confirmedState {
        case "open": isGarage ? "door.garage.open" : "door.left.hand.open"
        case "closed": isGarage ? "door.garage.closed" : "door.left.hand.closed"
        case "opening", "closing": "arrow.left.and.right"
        default: "questionmark.circle"
        }
    }
    private var stateLabel: String {
        switch confirmedState {
        case "closed": "Fermé"
        case "open": "Ouvert"
        case "opening": "Ouverture…"
        case "closing": "Fermeture…"
        case "unavailable": "Indisponible"
        default: "Indisponible"
        }
    }
    private var accent: Color {
        if confirmedState == "closed" { return .green }
        if ["open", "opening", "closing"].contains(confirmedState ?? "") { return .orange }
        return .gray
    }

    var body: some View {
        SecuritySurface {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: symbol)
                        .font(.title2.weight(.medium))
                        .foregroundStyle(accent)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    Text(stateLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if container.homeAssistantClient.state != .connected {
                    Text("Home Assistant déconnecté").font(.caption).foregroundStyle(.secondary)
                } else if container.entityStore.syncState != .synchronized {
                    Text("Synchronisation en cours").font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    guard enabled else { return }
                    pending = command
                } label: {
                    Text(entity?.state == "closed" ? "Ouvrir" : entity?.state == "open" ? "Fermer" : "Action indisponible")
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .glassEffect(.regular.interactive(), in: .capsule)
                }
                .buttonStyle(.plain)
                .disabled(!enabled)
                if busy || moving {
                    ProgressView(busy ? "Envoi…" : stateLabel).font(.caption)
                }
                if let feedback { Text(feedback).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .confirmationDialog("\(title) · Confirmer la commande", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible) {
            if let pending {
                Button(pending == .coverOpen(entityID: entityID) ? "Ouvrir" : "Fermer") { execute(pending) }
                    .disabled(!enabled || command != pending)
                Button("Annuler", role: .cancel) { self.pending = nil }
            }
        }
        .onChange(of: entity?.state) { _, _ in feedback = nil }
    }

    private func execute(_ requested: HACommand) {
        pending = nil
        guard enabled, command == requested else { feedback = "Commande indisponible pour l’état actuel."; return }
        sending = true
        feedback = nil
        Task { @MainActor in
            let status = await container.commandClient.execute(requested)
            switch status {
            case .accepted: feedback = "Commande transmise · mouvement non confirmé"
            default: feedback = status.description
            }
            sending = false
        }
    }
}

private enum SecurityOpeningGroup: String, Identifiable {
    case doors, windows
    var id: String { rawValue }
    var entityID: String { self == .doors ? "group.porte" : "group.fenetre" }
    var title: String { self == .doors ? "Portes" : "Fenêtres" }
    var symbol: String { self == .doors ? "door.left.hand.open" : "window.vertical.open" }
}

private struct SecurityOpeningSnapshot {
    let opened: [HAEntity]
    let unknownCount: Int
    let hasMembers: Bool
    let knownCount: Int

    @MainActor init(group: SecurityOpeningGroup, store: HAEntityStore) {
        let source = store.entity(id: group.entityID)
        let ids = Set(source?.attributes["entity_id"]?.arrayValue?.compactMap(\.stringValue) ?? []).sorted()
        hasMembers = !ids.isEmpty
        var opened: [HAEntity] = []
        var known = 0
        var unknown = source?.availability == .available ? 0 : 1
        for id in ids {
            guard let entity = store.entity(id: id), entity.availability == .available else {
                unknown += 1
                continue
            }
            switch entity.state {
            case "on", "open", "opening": opened.append(entity); known += 1
            case "off", "closed": known += 1
            default: unknown += 1
            }
        }
        self.opened = opened
        knownCount = known
        unknownCount = unknown
    }

    var color: Color { !opened.isEmpty ? .orange : unknownCount > 0 || !hasMembers ? .gray : .green }
    var detail: String {
        if !hasMembers { return "Membres du groupe inconnus" }
        if unknownCount > 0 { return "\(unknownCount) état(s) inconnu(s)" }
        return opened.isEmpty ? "Tout est fermé" : "Ouvertes"
    }
}

private struct SecurityOpeningCard: View {
    @Environment(AppContainer.self) private var container
    @State private var showsDetail = false
    let group: SecurityOpeningGroup

    var body: some View {
        let snapshot = SecurityOpeningSnapshot(group: group, store: container.entityStore)
        Button { showsDetail = true } label: {
            SecuritySurface(tint: snapshot.opened.isEmpty ? nil : .orange) {
                VStack(alignment: .leading, spacing: 8) {
                    Label(group.title, systemImage: group.symbol)
                        .font(.headline).foregroundStyle(snapshot.color)
                    Text(snapshot.knownCount > 0 ? snapshot.opened.count.formatted() : "—")
                        .font(.largeTitle.bold()).monospacedDigit()
                    Text(snapshot.detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
            }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showsDetail) {
            SecurityOpeningsDetail(group: group)
                .presentationDetents([.medium, .large])
        }
    }
}

private struct SecurityOpeningsDetail: View {
    @Environment(AppContainer.self) private var container
    let group: SecurityOpeningGroup

    var body: some View {
        let snapshot = SecurityOpeningSnapshot(group: group, store: container.entityStore)
        DboardSheetContainer(title: group.title) {
            List {
                if snapshot.opened.isEmpty {
                    ContentUnavailableView(
                        snapshot.hasMembers && snapshot.unknownCount == 0 ? "Tout est fermé" : "Aucun ouvrant ouvert connu",
                        systemImage: group.symbol
                    )
                }
                ForEach(snapshot.opened) { entity in
                    Label(entity.friendlyName ?? entity.entityID, systemImage: group.symbol)
                }
                if snapshot.unknownCount > 0 || !snapshot.hasMembers {
                    Text("Certaines informations sont absentes ou indisponibles.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct SecurityBattery: Identifiable {
    let id: String
    let fallbackName: String
    let entity: HAEntity?
    var name: String { entity?.friendlyName ?? fallbackName }
    var percentage: Double? {
        guard let entity, entity.availability == .available,
              entity.unitOfMeasurement?.trimmingCharacters(in: .whitespacesAndNewlines) == "%",
              let value = Double(entity.state), value.isFinite, (0...100).contains(value) else { return nil }
        return value
    }
    var severity: Int {
        guard let percentage else { return 0 }
        return percentage < 10 ? 2 : percentage < 20 ? 1 : 0
    }
    var color: Color {
        if severity == 2 { return .red }
        if severity == 1 { return .orange }
        return percentage == nil ? .gray : .green
    }
    var value: String {
        guard let entity else { return "Introuvable" }
        guard entity.availability == .available else {
            return entity.availability == .unavailable ? "Indisponible" : "Inconnu"
        }
        return entity.state + (entity.unitOfMeasurement.map { " \($0)" } ?? "")
    }

    static let definitions: [(String, String)] = [
        ("sensor.batterie_fenetre_cuisine", "Fenêtre · Cuisine"),
        ("sensor.batterie_fenetre_buanderie", "Fenêtre · Buanderie"),
        ("sensor.batterie_fenetre_garage", "Fenêtre · Garage"),
        ("sensor.batterie_fenetre_chambre_louis", "Fenêtre · Louis"),
        ("sensor.batterie_fenetre_chambre_samuel", "Fenêtre · Samuel"),
        ("sensor.batterie_fenetre_chambre_parentale", "Fenêtre · Parents"),
        ("sensor.batterie_fenetre_sdb", "Fenêtre · SdB"),
        ("sensor.batterie_porte_cuisine", "Porte · Cuisine"),
        ("sensor.batterie_porte_baie_droite", "Baie · Droite"),
        ("sensor.batterie_porte_baie_gauche", "Baie · Gauche"),
        ("sensor.batterie_porte_entree", "Porte · Entrée"),
        ("sensor.batterie_porte_garage", "Porte · Garage"),
        ("sensor.batterie_porte_bal", "Boîte aux lettres"),
        ("sensor.batterie_porte_abris", "Porte · Abris"),
        ("sensor.batterie_portail", "Portail"),
        ("sensor.batterie_porte_baie", "Porte · Baie")
    ]

    @MainActor static func readings(store: HAEntityStore) -> [Self] {
        definitions.enumerated().map { index, definition in
            (index, Self(id: definition.0, fallbackName: definition.1, entity: store.entity(id: definition.0)))
        }.sorted {
            if $0.1.severity != $1.1.severity { return $0.1.severity > $1.1.severity }
            return $0.0 < $1.0
        }.map { $0.1 }
    }
}

private struct SecurityBatteryRow: View {
    let battery: SecurityBattery
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: battery.percentage == nil ? "questionmark.circle" : battery.severity > 0 ? "battery.25percent" : "battery.100percent")
                .foregroundStyle(battery.color)
            Text(battery.name).font(.subheadline)
            Spacer(minLength: 8)
            Text(battery.value).font(.subheadline.monospacedDigit()).foregroundStyle(battery.color)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SecurityBatteriesCard: View {
    @Environment(AppContainer.self) private var container
    @State private var showsDetail = false

    var body: some View {
        let batteries = SecurityBattery.readings(store: container.entityStore)
        let lowCount = batteries.filter { $0.severity > 0 }.count
        SecuritySurface {
            VStack(alignment: .leading, spacing: 14) {
                Text(lowCount > 0 ? "\(lowCount) batterie(s) sous 20 %" : "Aucune batterie faible connue")
                    .font(.headline).foregroundStyle(lowCount > 0 ? Color.orange : .primary)
                ForEach(Array(batteries.prefix(4))) { battery in
                    SecurityBatteryRow(battery: battery)
                }
                Button("Voir les 16 batteries", systemImage: "list.bullet") { showsDetail = true }
                    .buttonStyle(.plain).foregroundStyle(.tint)
                if lowCount > 4 {
                    Text("\(lowCount - 4) autre(s) batterie(s) faible(s) dans le détail")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .sheet(isPresented: $showsDetail) {
            SecurityBatteriesDetail().presentationDetents([.medium, .large])
        }
    }
}

private struct SecurityBatteriesDetail: View {
    @Environment(AppContainer.self) private var container
    var body: some View {
        DboardSheetContainer(title: "Batteries") {
            List(SecurityBattery.readings(store: container.entityStore)) { battery in
                SecurityBatteryRow(battery: battery)
            }
        }
    }
}


private struct SecurityCamerasCard: View {
    @Environment(AppContainer.self) private var container
    @State private var isPresented = false

    private var cameras: [HomeCameraAssociation] {
        var seen = Set<String>()
        return container.homeOverviewPreferences.preferences.cameraAssociations.filter {
            seen.insert($0.cameraEntityID).inserted
        }
    }

    private var availabilityLabel: String {
        guard container.homeAssistantClient.state == .connected else { return "Home Assistant déconnecté" }
        guard container.entityStore.syncState == .synchronized else { return "Synchronisation en cours" }
        let available = cameras.filter {
            container.entityStore.entity(id: $0.cameraEntityID)?.availability == .available
        }.count
        return "\(available) disponible(s) sur \(cameras.count)"
    }

    var body: some View {
        Button { isPresented = true } label: {
            SecuritySurface {
                HStack(spacing: 12) {
                    Image(systemName: "video.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(cameras.count) caméra(s) configurée(s)").font(.headline)
                        Text(availabilityLabel).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.bold()).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Afficher toutes les caméras")
        .sheet(isPresented: $isPresented) {
            SecurityCamerasSheet(cameras: cameras)
                .presentationDetents([.large])
        }
    }
}

private struct SecurityCamerasSheet: View {
    let cameras: [HomeCameraAssociation]

    var body: some View {
        DboardSheetContainer(title: "Caméras") {
            ScrollView {
                if cameras.isEmpty {
                    ContentUnavailableView("Aucune caméra configurée", systemImage: "video.slash")
                } else {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        ForEach(cameras) { camera in
                            SecurityCameraSnapshotCard(camera: camera)
                        }
                    }
                    .padding(16)
                }
            }
        }
    }
}

private struct SecurityCameraSnapshotCard: View {
    let camera: HomeCameraAssociation

    var body: some View {
        HomeCameraImageView(
            entityID: camera.cameraEntityID,
            isActive: true,
            contentMode: .fill,
            showsBackground: false
        )
        .aspectRatio(4.0 / 3.0, contentMode: .fit)
        .overlay(alignment: .bottomLeading) {
            Text(camera.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                }
                .allowsHitTesting(false)
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(camera.name)
    }
}
