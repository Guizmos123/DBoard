import SwiftUI
import Observation

struct IntegrationsSettingsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = IntegrationsSettingsModel()
    @State private var search = ""
    @State private var selectedDomain: String?

    private var session: UUID? {
        scenePhase != .background && container.homeAssistantClient.state == .connected
            ? container.homeAssistantClient.activeSessionID : nil
    }

    var body: some View {
        List {
            if session == nil {
                Section {
                    Text("Connexion Home Assistant perdue ou indisponible. Les états ne sont plus confirmés.")
                        .foregroundStyle(.secondary)
                }
            } else if let message = model.message {
                Section { Text(message).foregroundStyle(.secondary) }
            }
            if model.isLoading, session != nil {
                Section { ProgressView("Chargement des intégrations…") }
            } else if model.isReady, session != nil {
                Section {
                    LabeledContent("Chargées", value: model.loaded.formatted())
                    LabeledContent("Problèmes", value: model.problems.formatted())
                    LabeledContent("En attente", value: model.waiting.formatted())
                } footer: {
                    Text("Nombre de configurations Home Assistant. Les configurations désactivées et les états indéterminés sont exclus de ces trois compteurs.")
                }
                if model.groups.isEmpty {
                    Section {
                        Text(search.isEmpty ? "Aucune intégration configurée" : "Aucune intégration correspondante")
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    ForEach(model.groups) { group in
                        Button { selectedDomain = group.id } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(group.name).foregroundStyle(.primary)
                                    Text("\(group.entries.count) configuration\(group.entries.count > 1 ? "s" : "")")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Circle().fill(group.color).frame(width: 7, height: 7)
                                    .accessibilityLabel(group.status)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
        .navigationTitle("Intégrations")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Titre ou domaine")
        .onChange(of: search) { _, value in model.filter(value) }
        .sheet(isPresented: Binding(get: { selectedDomain != nil }, set: { if !$0 { selectedDomain = nil } })) {
            if let domain = selectedDomain {
                integrationDetail(domain)
            }
        }
        .task(id: session) {
            await model.follow(container.homeAssistantClient, session: session)
        }
    }
    private func integrationDetail(_ domain: String) -> some View {
        let group = model.group(domain)
        return DboardSheetContainer(title: group.name) {
            List {
                Section("Intégration") {
                    LabeledContent("Domaine", value: domain)
                    LabeledContent("Statut", value: session == nil ? "Non confirmé · connexion perdue" : group.status)
                    Text("Chargée décrit la configuration Home Assistant, pas la joignabilité de tous ses appareils.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Configurations") {
                    if group.entries.isEmpty { Text("Cette intégration n’est plus présente dans le catalogue.") }
                    ForEach(group.entries) { entry in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(entry.title.isEmpty ? entry.id : entry.title).font(.headline)
                            Text(entry.status).foregroundStyle(session == nil ? Color.secondary : entry.color)
                            Text(entry.id).font(.caption).foregroundStyle(.secondary)
                            if let disabled = entry.disabledBy {
                                Text("Motif de désactivation : \(disabled)").font(.caption)
                            }
                        }
                    }
                }
                Section("Appareils et entités") {
                    Text("Les caches actuels ne fournissent pas d’association fiable aux identifiants de configuration. Les appareils et entités ne sont donc pas listés ici.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

}

@MainActor
@Observable
private final class IntegrationsSettingsModel {
    struct Entry: Identifiable, Equatable {
        let id: String
        let domain: String
        let title: String
        let state: String
        let disabledBy: String?

        // Disabled is a separate HA field and takes precedence over state.
        var bucket: Int {
            guard disabledBy == nil else { return 0 }
            switch state {
            case "loaded": return 1
            case "setup_error", "migration_error", "failed_unload": return 2
            case "setup_retry", "setup_in_progress", "unload_in_progress": return 3
            default: return 0
            }
        }
        var color: Color {
            switch bucket { case 1: .green; case 2: .red; case 3: .orange; default: .secondary }
        }
        var status: String {
            if disabledBy != nil { return "Désactivée" }
            switch state {
            case "loaded": return "Chargée"
            case "setup_error": return "Erreur de chargement"
            case "migration_error": return "Erreur de migration"
            case "failed_unload": return "Échec du déchargement"
            case "setup_retry": return "Nouvelle tentative en attente"
            case "setup_in_progress": return "Chargement en cours"
            case "unload_in_progress": return "Déchargement en cours"
            case "not_loaded": return "Non chargée"
            default: return "État indéterminé : \(state)"
            }
        }
    }
    struct Group: Identifiable {
        let id: String
        let name: String
        let entries: [Entry]
        var status: String {
            if entries.contains(where: { $0.bucket == 2 }) { return "Erreur" }
            if entries.contains(where: { $0.disabledBy == nil && $0.state == "setup_retry" }) { return "Nouvelle tentative" }
            if entries.contains(where: { $0.bucket == 3 }) { return "En attente" }
            if !entries.isEmpty && entries.allSatisfy({ $0.disabledBy != nil }) { return "Désactivée" }
            if !entries.isEmpty && entries.allSatisfy({ $0.bucket == 1 }) { return "Chargée" }
            return "État partiel ou indéterminé"
        }
        var color: Color {
            if entries.contains(where: { $0.bucket == 2 }) { return .red }
            if entries.contains(where: { $0.bucket == 3 }) { return .orange }
            if !entries.isEmpty && entries.allSatisfy({ $0.bucket == 1 }) { return .green }
            return .secondary
        }
    }

    private(set) var groups: [Group] = []
    private(set) var loaded = 0
    private(set) var problems = 0
    private(set) var waiting = 0
    private(set) var isLoading = false
    private(set) var isReady = false
    private(set) var message: String?
    @ObservationIgnored private var entries: [String: Entry] = [:]
    @ObservationIgnored private var query = ""
    @ObservationIgnored private var names: [String: String] = [:]
    @ObservationIgnored private var namesSession: UUID?
    @ObservationIgnored private var grouped: [String: Group] = [:]
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var worker: Task<Void, Never>?

    func filter(_ value: String) {
        query = value.trimmingCharacters(in: .whitespacesAndNewlines)
        project()
    }

    func follow(_ connection: HomeAssistantClientModel, session: UUID?) async {
        generation = UUID()
        let ticket = generation
        let previous = worker
        previous?.cancel()
        await previous?.value // Include unsubscription before starting another listener.
        guard generation == ticket, !Task.isCancelled else { return }
        let task = Task { await self.consume(connection, session: session, ticket: ticket) }
        worker = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if generation == ticket { worker = nil }
    }

    private func consume(_ connection: HomeAssistantClientModel, session: UUID?, ticket: UUID) async {
        if namesSession != session { names = [:]; namesSession = nil }
        isReady = false
        isLoading = session != nil
        message = session == nil ? "Connexion Home Assistant perdue ou indisponible. Les états ne sont plus confirmés." : nil
        entries = [:]; grouped = [:]; groups = []; loaded = 0; problems = 0; waiting = 0
        guard let session, generation == ticket, !Task.isCancelled else { return }
        let lifetime = AsyncStream<Void>.makeStream()
        defer { lifetime.continuation.finish() }
        var subscription: Int?
        do {
            let response = try await connection.subscribeConfigEntries { [weak self] value in
                guard let self, self.generation == ticket, connection.activeSessionID == session,
                      connection.state == .connected else { return }
                do { try self.receive(value) }
                catch {
                    self.isReady = false
                    self.isLoading = false
                    self.message = "Format des événements d’intégrations incompatible avec DBoard."
                    lifetime.continuation.finish()
                }
            }
            subscription = response.id
            guard response.success else { throw HARouterError.rejected(response.errorMessage ?? "Souscription refusée") }
            let metadata = Task { [weak self] in
                guard let self, self.namesSession != session else { return }
                do {
                    let manifests = try await connection.sendCommand(type: "manifest/list", payload: [:], timeout: .seconds(10))
                    guard self.generation == ticket, connection.activeSessionID == session,
                          !Task.isCancelled, let values = manifests.result?.arrayValue else { return }
                    var names: [String: String] = [:]
                    for value in values {
                        if let object = value.objectValue, let domain = object["domain"]?.stringValue,
                           let name = object["name"]?.stringValue, !name.isEmpty { names[domain] = name }
                    }
                    self.names = names
                    self.namesSession = session
                    self.project()
                } catch { /* Optional metadata: retain the technical domain fallback. */ }
            }
            defer { metadata.cancel() }
            let initialTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard let self, self.generation == ticket, self.isLoading else { return }
                self.isLoading = false
                self.isReady = false
                self.message = "Home Assistant n’a pas fourni le catalogue initial des intégrations."
                lifetime.continuation.finish()
            }
            defer { initialTimeout.cancel() }
            if generation == ticket, connection.activeSessionID == session, !Task.isCancelled {
                // Cancellation of this page-scoped task ends the stream; no timer/polling.
                for await _ in lifetime.stream { }
            }
        } catch {
            if generation == ticket, !Task.isCancelled {
                isLoading = false
                isReady = false
                message = "Impossible de suivre les intégrations (accès refusé, API indisponible ou erreur de connexion) : \(error.localizedDescription)"
            }
        }
        let wasCurrent = generation == ticket
        if wasCurrent { generation = UUID() }
        if let subscription {
            let cleanup = Task {
                guard connection.activeSessionID == session else { return }
                do { try await connection.unsubscribe(subscriptionID: subscription, timeout: .seconds(5)) }
                catch {
                    // The client still removes its local listener on failure.
                    if wasCurrent, self.worker?.isCancelled != true {
                        self.message = "Le suivi est arrêté, mais la libération distante de l’abonnement n’a pas été confirmée : \(error.localizedDescription)"
                    }
                }
            }
            await cleanup.value
        }
    }

    private enum DecodeError: Error { case incompatible }

    private func receive(_ value: JSONValue) throws {
        guard let changes = value.arrayValue else { throw DecodeError.incompatible }
        // Validate the batch before applying it, including an empty initial catalogue.
        var decoded: [(String?, Entry)] = []
        for change in changes {
            guard let object = change.objectValue, let rawType = object["type"],
                  let entry = object["entry"]?.objectValue,
                  let id = entry["entry_id"]?.stringValue,
                  let domain = entry["domain"]?.stringValue,
                  let title = entry["title"]?.stringValue,
                  let state = entry["state"]?.stringValue else { throw DecodeError.incompatible }
            let type = rawType.stringValue
            guard rawType == .null || ["added", "updated", "removed"].contains(type ?? "") else { throw DecodeError.incompatible }
            if !isReady, type != nil { throw DecodeError.incompatible }
            if isReady, type == nil { throw DecodeError.incompatible }
            decoded.append((type, Entry(id: id, domain: domain, title: title, state: state,
                disabledBy: entry["disabled_by"]?.stringValue)))
        }
        for (type, entry) in decoded {
            if let old = entries.removeValue(forKey: entry.id) { count(old, delta: -1) }
            if type != "removed" { entries[entry.id] = entry; count(entry, delta: 1) }
        }
        isReady = true
        isLoading = false
        project()
    }

    private func count(_ entry: Entry, delta: Int) {
        switch entry.bucket {
        case 1: loaded += delta
        case 2: problems += delta
        case 3: waiting += delta
        default: break
        }
    }

    func group(_ domain: String) -> Group {
        _ = groups // Observe projection changes, including while its sheet is presented.
        return grouped[domain] ?? Group(id: domain, name: names[domain] ?? domain, entries: [])
    }

    private func project() {
        let domains = Dictionary(grouping: entries.values, by: \.domain)
        grouped = domains.mapValues { values in
            let domain = values[0].domain
            return Group(id: domain, name: names[domain] ?? domain, entries: values.sorted {
                if $0.title != $1.title { return $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                return $0.id < $1.id
            })
        }
        groups = grouped.values.filter {
            query.isEmpty || $0.id.localizedCaseInsensitiveContains(query)
                || $0.name.localizedCaseInsensitiveContains(query)
        }.sorted {
            if $0.name != $1.name { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return $0.id < $1.id
        }
    }
}
