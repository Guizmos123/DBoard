import SwiftUI

struct ActivityCenterView: View {
    let store: ActivityCenterStore
    @Environment(AppContainer.self) private var container
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filter: ActivityCategory?
    @State private var selectedDetent: PresentationDetent
    @State private var hasExpandedForActivities: Bool
    @State private var pendingUpdates: Set<String> = []
    @State private var updateMessages: [String: String] = [:]

    init(store: ActivityCenterStore) {
        self.store = store
        let hasActivities = store.state == .ready && !store.filtered(by: nil).isEmpty
        _selectedDetent = State(initialValue: hasActivities ? .large : .medium)
        _hasExpandedForActivities = State(initialValue: hasActivities)
    }

    var body: some View {
        DboardSheetContainer(title: "Activité") {
            AppBackground {
                List {
                    header
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    summaries
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    ForEach(updateMessages.keys.sorted(), id: \.self) { entityID in
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(entityID) : \(updateMessages[entityID] ?? "")")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            if !pendingUpdates.contains(entityID) {
                                Button("Fermer", systemImage: "xmark") {
                                    updateMessages.removeValue(forKey: entityID)
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.plain)
                                .frame(minWidth: 44, minHeight: 44)
                            }
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                    activitySection
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
            .navigationDestination(for: ActivityIdentifier.self) { id in
                ActivityDetailView(store: store, id: id, pendingUpdates: pendingUpdates, requestUpdate: requestUpdate)
            }
        }
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .onChange(of: hasVisibleActivities, initial: true) { _, visible in
            guard !hasExpandedForActivities, visible else { return }
            hasExpandedForActivities = true
            selectedDetent = .large
        }
    }

    private var hasVisibleActivities: Bool {
        store.state == .ready && !store.filtered(by: filter).isEmpty
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Votre maison, en un coup d'œil")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var summaries: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 10) { summaryCards }
            } else {
                HStack(spacing: 10) { summaryCards }
            }
        }
    }

    @ViewBuilder private var summaryCards: some View {
        ForEach(ActivityCategory.allCases) { category in
            Button {
                withAnimation(reduceMotion ? nil : AnimationTokens.state) {
                    filter = filter == category ? nil : category
                }
            } label: {
                ActivitySummaryCard(
                    category: category,
                    count: store.count(for: category),
                    isSelected: filter == category
                )
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("\(store.count(for: category)) \(category.title)")
            .accessibilityHint(filter == category ? "Désactiver ce filtre" : "Filtrer les activités")
            .accessibilityAddTraits(filter == category ? .isSelected : [])
        }
    }

    private var activitySection: some View {
        Section {
            ForEach(store.sourceNotices, id: \.self) { notice in
                Label(notice, systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityLabel(notice)
                    .listRowBackground(Color.clear)
            }
            activityContent
        } header: {
            HStack {
                Text("Dernières activités").font(.title3.bold())
                Spacer()
                Menu {
                    Button("Tout") { filter = nil }
                    ForEach(ActivityCategory.allCases) { category in
                        Button(category.title) { filter = category }
                    }
                } label: {
                    Label(filter?.title ?? "Tout", systemImage: "line.3.horizontal.decrease.circle")
                        .font(.subheadline.weight(.medium))
                }
                .accessibilityLabel("Filtre : \(filter?.title ?? "Tout")")
            }
            .textCase(nil)
        }
    }

    @ViewBuilder private var activityContent: some View {
        switch store.state {
        case .loading:
            ProgressView("Chargement des activités…")
                .frame(maxWidth: .infinity, minHeight: 180)
        case let .failed(message):
            ContentUnavailableView(
                "Activité indisponible", systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
        case .unavailable:
            ContentUnavailableView(
                "Sources non connectées", systemImage: "bell.slash",
                description: Text("Les sources d’activité seront disponibles dans une prochaine version.")
            )
        case .ready:
            let items = store.filtered(by: filter)
            if items.isEmpty {
                ContentUnavailableView(
                    filter == nil ? "Aucune activité" : "Aucun résultat",
                    systemImage: "checkmark.circle",
                    description: Text(filter == nil
                        ? "Les nouvelles informations apparaîtront ici."
                        : "Aucune activité ne correspond à ce filtre.")
                )
            } else {
                ForEach(items) { item in
                    Group {
                        if item.id == MailboxActivity.id {
                            VStack(alignment: .leading, spacing: 0) {
                                ActivityRow(item: item)
                                MailboxResetButton().padding(.leading, 48).padding(.bottom, 10)
                            }
                        } else {
                            NavigationLink(value: item.id) {
                                ActivityRow(item: item)
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing) {
                                Button("Masquer", systemImage: "eye.slash", role: .destructive) {
                                    store.hide(id: item.id)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .glassEffect(.regular, in: .rect(cornerRadius: LayoutTokens.cardRadius))
                    .listRowBackground(Color.clear)
                }
            }
        }
    }

    private func requestUpdate(_ command: HACommand) -> Bool {
        let entityID = command.entityID
        let entity = container.entityStore.entity(id: entityID)
        guard !pendingUpdates.contains(entityID),
              !container.commandClient.isInProgress(entityID: entityID),
              entity?.state != "in_progress", entity?.attributes["in_progress"]?.boolValue != true else {
            return false
        }
        pendingUpdates.insert(entityID)
        if case .updateSkip = command {
            updateMessages[entityID] = "Demande en cours pour ignorer la mise à jour…"
        } else {
            updateMessages[entityID] = "Installation demandée…"
        }
        // Owned by the activity list so returning from the detail does not lose the result.
        Task { @MainActor in
            let result = await container.commandClient.execute(command)
            updateMessages[entityID] = result.description
            pendingUpdates.remove(entityID)
        }
        return true
    }
}

private struct ActivitySummaryCard: View {
    let category: ActivityCategory
    let count: Int
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Image(systemName: symbol)
                .font(.headline).foregroundStyle(tint)
            Text(count.formatted()).font(.title2.bold())
            Text(category.title).font(.caption.weight(.semibold)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .padding(LayoutTokens.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(
            .regular.tint(tint.opacity(isSelected ? 0.35 : 0.12)),
            in: .rect(cornerRadius: LayoutTokens.cardRadius)
        )
        .accessibilityElement(children: .contain)
    }

    private var symbol: String {
        switch category {
        case .alert: "exclamationmark.triangle.fill"
        case .update: "arrow.down.circle.fill"
        case .agenda: "calendar"
        }
    }

    private var tint: Color {
        switch category {
        case .alert: Color(red: 0.92, green: 0.32, blue: 0.30)
        case .update: Color(red: 0.25, green: 0.55, blue: 0.94)
        case .agenda: Color(red: 0.58, green: 0.42, blue: 0.88)
        }
    }

}

private struct ActivityRow: View {
    let item: ActivityItem

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.presentation.symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(tint.opacity(0.12), in: .rect(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(item.id == MailboxActivity.id ? nil : 1)
                    if item.readState == .unread {
                        Circle().fill(tint).frame(width: 7, height: 7).accessibilityLabel("Non consultée")
                    }
                }
                Text(item.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if item.id != MailboxActivity.id {
                    Text(item.date, style: .relative).font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 6)
        }
        .padding(.vertical, 11)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var tint: Color {
        switch item.presentation.tint {
        case .coral: Color(red: 0.92, green: 0.32, blue: 0.30)
        case .blue: Color(red: 0.25, green: 0.55, blue: 0.94)
        case .lavender: Color(red: 0.58, green: 0.42, blue: 0.88)
        }
    }
}

private struct MailboxResetButton: View {
    @Environment(AppContainer.self) private var container
    @State private var resetting = false
    @State private var message: String?

    private var enabled: Bool {
        !resetting && container.entityStore.entity(id: MailboxActivity.entityID)?.state == "on"
            && container.homeAssistantClient.state == .connected
            && container.entityStore.syncState == .synchronized
            && !container.commandClient.isInProgress(entityID: MailboxActivity.entityID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                guard enabled else { return }
                resetting = true
                message = nil
                Task { @MainActor in
                    let result = await container.commandClient.execute(.inputBooleanTurnOff(entityID: MailboxActivity.entityID))
                    switch result {
                    case .confirmed: break // The HA projection removes the alert, never this button.
                    default: message = result.description
                    }
                    resetting = false
                }
            } label: {
                HStack(spacing: 8) {
                    if resetting { ProgressView().controlSize(.small) }
                    Text(resetting ? "Confirmation Home Assistant…" : "Marquer comme récupéré")
                }
                .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
            }
            .buttonStyle(.plain).foregroundStyle(.red).disabled(!enabled)
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

private struct ActivityDetailView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    let store: ActivityCenterStore
    let id: ActivityIdentifier
    let pendingUpdates: Set<String>
    let requestUpdate: (HACommand) -> Bool
    @State private var confirmation: ActivityActionConfirmation?
    @State private var actionMessage: String?

    var body: some View {
        AppBackground {
            if let item = store.item(id: id) {
                List {
                    Section {
                        Text(item.summary).font(.headline)
                        if let detail = item.detail { Text(detail) }
                    }
                    Section("Informations") {
                        LabeledContent("Catégorie", value: item.category.title)
                        LabeledContent("Source", value: item.source.title)
                        LabeledContent("Date") { Text(item.date.formatted(date: .abbreviated, time: .shortened)) }
                        LabeledContent("Statut", value: item.resolutionState == .active ? "Active" : "Résolue")
                        ForEach(item.additionalInformation.keys.sorted(), id: \.self) { key in
                            LabeledContent(key, value: item.additionalInformation[key] ?? "")
                        }
                    }
                    alertActionSection(item)
                }
                .listSectionSpacing(item.category == .update ? .compact : .default)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if item.category == .update, let entityID = item.additionalInformation["Entité"] {
                        updateActions(entityID: entityID)
                    }
                }
                .scrollContentBackground(.hidden)
                .navigationTitle(item.title)
                .navigationBarTitleDisplayMode(.inline)
            } else {
                ContentUnavailableView("Information introuvable", systemImage: "questionmark.circle")
            }
        }
        .onAppear { store.markRead(id: id) }
        .alert(confirmation?.title ?? "Confirmer", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        )) {
            if let confirmation {
                switch confirmation {
                case let .install(entityID, supportsBackup):
                    Button("Installer") { submitUpdate(.updateInstall(entityID: entityID, backup: nil)) }
                    if supportsBackup { Button("Installer avec sauvegarde") { submitUpdate(.updateInstall(entityID: entityID, backup: true)) } }
                case let .skip(entityID, version):
                    Button("Ignorer") { submitUpdate(.updateSkip(entityID: entityID, version: version)) }
                case let .dismiss(notificationID):
                    Button("Acquitter", role: .destructive) { perform(.dismissPersistentNotification(notificationID: notificationID)) }
                }
                Button("Annuler", role: .cancel) { self.confirmation = nil }
            }
        } message: { Text(confirmation?.message ?? "") }
        .alert("Action Home Assistant", isPresented: Binding(get: { actionMessage != nil }, set: { if !$0 { actionMessage = nil } })) {
            Button("OK") { actionMessage = nil }
        } message: { Text(actionMessage ?? "") }
    }

    private func updateActions(entityID: String) -> some View {
        let entity = container.entityStore.entity(id: entityID)
        let inProgress = entity?.state == "in_progress" || entity?.attributes["in_progress"]?.boolValue == true
        let supportsBackup = ((entity?.attributes["supported_features"]?.intValue ?? 0) & 8) != 0
        let busy = pendingUpdates.contains(entityID) || container.commandClient.isInProgress(entityID: entityID)
        return VStack(spacing: 0) {
            Button {
                confirmation = .install(entityID: entityID, supportsBackup: supportsBackup)
            } label: {
                updateActionLabel(inProgress ? "Installation en cours…" : "Installer", symbol: "arrow.down.circle.fill")
            }
            .disabled(entity == nil || entity?.availability != .available || inProgress || busy)
            if let version = entity?.skippableUpdateVersion {
                Divider()
                Button {
                    confirmation = .skip(entityID: entityID, version: version)
                } label: {
                    updateActionLabel("Ignorer", symbol: "forward.end")
                }
                .foregroundStyle(.secondary)
                .disabled(busy || container.entityStore.syncState != .synchronized
                    || container.homeAssistantClient.state != .connected)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .glassEffect(.regular, in: .rect(cornerRadius: LayoutTokens.cardRadius))
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    private func updateActionLabel(_ title: LocalizedStringKey, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
    }

    @ViewBuilder private func alertActionSection(_ item: ActivityItem) -> some View {
        if item.category == .alert, let notificationID = item.additionalInformation["Identifiant source"] {
            Section("Action") {
                Button("Acquitter sur Home Assistant", systemImage: "checkmark.circle", role: .destructive) {
                    confirmation = .dismiss(notificationID: notificationID)
                }
                Text("Cette action est distincte du masquage local dans Dboard.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func submitUpdate(_ command: HACommand) {
        confirmation = nil
        guard requestUpdate(command) else {
            actionMessage = "Une installation ou une commande est déjà en cours."
            return
        }
        dismiss()
    }

    private func perform(_ command: HACommand) {
        confirmation = nil
        Task { @MainActor in
            let result = await container.commandClient.execute(command)
            switch result {
            case let .failed(_, message), let .uncertain(_, message): actionMessage = message
            case .sending: break
            case .accepted: actionMessage = "Commande acceptée par Home Assistant. Le résultat sera confirmé par le prochain état synchronisé."
            case .confirmed: actionMessage = "État confirmé par Home Assistant."
            }
        }
    }
}

private enum ActivityActionConfirmation {
    case install(entityID: String, supportsBackup: Bool)
    case skip(entityID: String, version: String)
    case dismiss(notificationID: String)
    var title: String { switch self { case .install: "Installer cette mise à jour ?"; case .skip: "Ignorer cette mise à jour ?"; case .dismiss: "Acquitter cette notification ?" } }
    var message: String { switch self { case .install: "L’équipement peut être interrompu ou redémarré."; case let .skip(_, version): "La version \(version) sera ignorée dans Home Assistant."; case .dismiss: "La notification sera supprimée sur Home Assistant uniquement après confirmation." } }
}


#Preview("Activité claire") {
    ActivityCenterView(store: ActivityPreviewFixtures.store())
        .preferredColorScheme(.light)
}

#Preview("Activité sombre") {
    ActivityCenterView(store: ActivityPreviewFixtures.store())
        .preferredColorScheme(.dark)
}

#Preview("Activité Dynamic Type") {
    ActivityCenterView(store: ActivityPreviewFixtures.store())
        .environment(\.dynamicTypeSize, .accessibility3)
}

#Preview("Activité vide") {
    ActivityCenterView(store: ActivityCenterStore(state: .ready))
}

@MainActor
private enum ActivityPreviewFixtures {
    static func store() -> ActivityCenterStore {
        ActivityCenterStore(state: .ready, items: items)
    }

    static let items: [ActivityItem] = {
        let now = Date.now
        return [
            item("alert-door", .alert, "Porte restée ouverte", "Entrée depuis 12 minutes", now.addingTimeInterval(-720), .high, .unread),
            item("alert-water", .alert, "Fuite résolue", "Buanderie", now.addingTimeInterval(-3_600), .critical, .read, .resolved),
            item("update-core", .update, "Mise à jour disponible", "Home Assistant Core", now.addingTimeInterval(-1_200), .normal, .unread),
            item("update-addon", .update, "Extension mise à jour", "Sauvegarde", now.addingTimeInterval(-7_200), .normal, .read),
            item("update-dboard", .update, "Dboard à jour", "Version de démonstration", now.addingTimeInterval(-10_800), .low, .read),
            item("agenda-maintenance", .agenda, "Maintenance chaudière", "Demain à 9 h", now.addingTimeInterval(86_400), .normal, .unread),
            item("agenda-bin", .agenda, "Collecte recyclage", "Vendredi matin", now.addingTimeInterval(172_800), .low, .read)
        ]
    }()

    private static func item(
        _ id: String, _ category: ActivityCategory, _ title: String, _ summary: String,
        _ date: Date, _ priority: ActivityPriority, _ read: ActivityReadState,
        _ resolution: ActivityResolutionState = .active
    ) -> ActivityItem {
        ActivityItem(
            id: .init(rawValue: id), category: category,
            source: category == .agenda ? .calendar : .system,
            title: title, summary: summary, detail: "Donnée fictive réservée à la preview.",
            date: date, priority: priority, resolutionState: resolution, readState: read,
            presentation: .init(
                symbol: category == .alert ? "exclamationmark.triangle.fill" :
                    (category == .update ? "arrow.down.circle.fill" : "calendar"),
                tint: category == .alert ? .coral : (category == .update ? .blue : .lavender)
            )
        )
    }
}
