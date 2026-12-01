import SwiftUI
import Observation

/// Opens joining only on explicit confirmation; never retries a transmitted request.
struct ZHAPairingView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsConfirmation = false
    @State private var pairing = ZHAPairingSession()
    @State private var now = Date()

    private var usableSession: UUID? {
        container.homeAssistantClient.state == .connected
            ? container.homeAssistantClient.activeSessionID : nil
    }

    private var remainingSeconds: Int {
        guard let deadline = pairing.deadline else { return 0 }
        return max(0, Int(ceil(deadline.timeIntervalSince(now))))
    }

    var body: some View {
        Form {
            Section {
                Text("La découverte permet d’associer de nouveaux périphériques Zigbee à Home Assistant via ZHA.")
                Button("Lancer la découverte") { showsConfirmation = true }
                    .disabled(pairing.isSending || pairing.isListening || usableSession == nil)
                if pairing.isSending {
                    Text("Vérification et envoi en cours…")
                        .foregroundStyle(.secondary)
                } else if usableSession == nil {
                    Text("Une connexion Home Assistant authentifiée est nécessaire.")
                        .foregroundStyle(.secondary)
                }
            }

            if pairing.deadline != nil {
                Section {
                    if remainingSeconds > 0 {
                        Label("Appairage autorisé", systemImage: "checkmark.circle")
                        Text("Temps indicatif restant : \(remainingSeconds) s")
                            .monospacedDigit()
                        Text("Mettez votre périphérique en mode appairage en suivant ses instructions.")
                    } else {
                        Text("La durée d’appairage demandée est écoulée.")
                    }
                } footer: {
                    Text("Home Assistant a accepté la commande pour 120 secondes. Ce compte à rebours ne vérifie pas l’état réel du réseau et ne confirme pas la découverte d’un appareil.")
                }
            }

            Section("Périphériques détectés") {
                if pairing.devices.isEmpty {
                    Text("Aucun périphérique détecté")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(pairing.devices) { device in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(device.name ?? device.model ?? device.id)
                                .font(.headline)
                            if let model = device.model, device.name != nil, model != device.name {
                                Text(model).font(.subheadline)
                            }
                            Text(device.id).font(.caption).foregroundStyle(.secondary)
                            Text(device.stage).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }

            if let feedback = pairing.feedback {
                Section("Information") {
                    Text(feedback)
                }
            }
        }
        .navigationTitle("Zigbee (ZHA)")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Autoriser l’appairage Zigbee ?", isPresented: $showsConfirmation) {
            Button("Annuler", role: .cancel) {}
            Button("Lancer la découverte") {
                pairing.start(container.homeAssistantClient)
            }
        } message: {
            Text("Le réseau Zigbee sera ouvert pendant 120 secondes pour permettre l’appairage de nouveaux périphériques.")
        }
        .onChange(of: usableSession, initial: true) { _, session in
            pairing.connectionChanged(session)
            if session == nil { showsConfirmation = false }
        }
        .onDisappear { pairing.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { pairing.stop() }
        }
        .task(id: pairing.deadline) {
            now = .now
            guard let deadline = pairing.deadline else { return }
            // Local display only: no network polling, and no timer after expiry.
            while !Task.isCancelled, now < deadline {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                now = .now
            }
            if !Task.isCancelled { pairing.stop(expired: true) }
        }
    }
}

@MainActor
@Observable
private final class ZHAPairingSession {
    struct Device: Identifiable {
        let id: String
        var name: String?
        var model: String?
        var stage: String
        var rank: Int
    }

    private(set) var isSending = false
    private(set) var isListening = false
    private(set) var deadline: Date?
    private(set) var feedback: String?
    private(set) var devices: [Device] = []
    @ObservationIgnored private var connection: HomeAssistantClientModel?
    @ObservationIgnored private var session: UUID?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var subscriptionID: Int?
    @ObservationIgnored private var cleanup: Task<Void, Never>?

    func start(_ connection: HomeAssistantClientModel) {
        guard !isSending, !isListening, connection.state == .connected,
              let session = connection.activeSessionID else { return }
        self.connection = connection
        self.session = session
        generation = UUID()
        let ticket = generation
        isSending = true
        isListening = true // Accept relevant events even before the permit acknowledgement.
        deadline = nil
        feedback = nil
        devices = []
        Task { await permitJoining(connection, session: session, ticket: ticket) }
    }

    func connectionChanged(_ session: UUID?) {
        guard isListening, session != self.session else { return }
        feedback = "La connexion Home Assistant a changé ou a été perdue. L’état d’appairage ne peut plus être confirmé. L’inclusion n’est pas déclarée annulée. Aucun renvoi automatique n’est effectué."
        stop()
        deadline = nil
    }

    func stop(expired: Bool = false) {
        let wasListening = isListening
        generation = UUID() // Reject callbacks already queued on MainActor.
        isListening = false
        if !expired, wasListening || deadline != nil {
            deadline = nil
            if feedback == nil {
                feedback = "Le suivi est terminé. L’état du réseau n’est plus confirmé ; l’inclusion n’a pas été annulée."
            }
        }
        guard let id = subscriptionID, let connection, let session else { return }
        let ticket = generation
        subscriptionID = nil
        cleanup = Task {
            guard connection.activeSessionID == session else { return }
            do { try await connection.unsubscribe(subscriptionID: id, timeout: .seconds(5)) }
            catch {
                // No retry: a disconnected session is cleaned up by Home Assistant.
                if connection.activeSessionID == session, self.generation == ticket {
                    self.feedback = "Le suivi local est terminé, mais Home Assistant n’a pas confirmé la libération de l’abonnement : \(error.localizedDescription)"
                }
            }
        }
    }

    private func permitJoining(_ connection: HomeAssistantClientModel, session: UUID, ticket: UUID) async {
        defer { isSending = false }
        var commandSent = false
        do {
            if let cleanup { await cleanup.value }
            guard isCurrent(connection, session: session, ticket: ticket) else { return }
            let user = try await connection.sendCommand(type: "auth/current_user", payload: [:], timeout: .seconds(10))
            guard isCurrent(connection, session: session, ticket: ticket) else { return }
            guard user.result?.objectValue?["is_admin"]?.boolValue == true else {
                throw HARouterError.rejected("Le suivi d’inclusion ZHA nécessite un compte administrateur Home Assistant.")
            }
            let services = try await connection.sendCommand(type: "get_services", payload: [:], timeout: .seconds(10))
            guard isCurrent(connection, session: session, ticket: ticket) else { return }
            guard services.success else {
                throw HARouterError.rejected(services.errorMessage ?? "Home Assistant refuse la vérification des actions disponibles.")
            }
            guard services.result?.objectValue?["zha"]?.objectValue?["permit"]?.objectValue != nil else {
                feedback = "L’action zha.permit n’est pas disponible. Vérifiez que l’intégration ZHA est configurée dans Home Assistant."
                stop()
                return
            }
            commandSent = true
            let response = try await connection.subscribeZHAPermit { [weak self] event in
                guard let self, self.isCurrent(connection, session: session, ticket: ticket) else { return }
                self.receive(event)
            }
            guard isCurrent(connection, session: session, ticket: ticket) else {
                if connection.activeSessionID == session {
                    try? await connection.unsubscribe(subscriptionID: response.id, timeout: .seconds(5))
                }
                return
            }
            subscriptionID = response.id
            guard response.success else {
                throw HARouterError.rejected(response.errorMessage ?? "Home Assistant a refusé la commande ZHA.")
            }
            deadline = Date.now.addingTimeInterval(120)
        } catch {
            guard generation == ticket else { return }
            if case let HARouterError.rejected(message) = error {
                feedback = "Home Assistant a refusé la requête : \(message)"
            } else if commandSent {
                feedback = "L’état d’appairage ne peut pas être confirmé : \(error.localizedDescription) La commande a pu être exécutée. Aucun renvoi automatique n’est effectué."
            } else {
                feedback = "Impossible de vérifier l’action ZHA : \(error.localizedDescription) Aucune commande d’appairage n’a été envoyée."
            }
            stop()
        }
    }

    private func isCurrent(_ connection: HomeAssistantClientModel, session: UUID, ticket: UUID) -> Bool {
        isListening && generation == ticket && connection.state == .connected
            && connection.activeSessionID == session
            && (deadline.map { Date.now < $0 } ?? true)
    }

    private func receive(_ value: JSONValue) {
        guard let event = value.objectValue, let type = event["type"]?.stringValue,
              let info = event["device_info"]?.objectValue,
              let ieee = info["ieee"]?.stringValue, !ieee.isEmpty else { return }
        var rank: Int
        var stage: String
        switch type {
        case "device_joined":
            rank = 0
            stage = "Périphérique détecté · identification en cours"
        case "raw_device_initialized":
            rank = 1
            stage = "Identification reçue · initialisation en cours"
        case "device_fully_initialized":
            rank = 3
            stage = "Initialisation complète confirmée par ZHA"
        default: return // Logs, group events and unknown messages prove no pairing step.
        }
        // A reported pairing_status is more precise than the envelope event type.
        if let status = info["pairing_status"]?.stringValue {
            switch status {
            case "PAIRED":
                rank = 0
                stage = "Périphérique détecté · identification en cours"
            case "INTERVIEW_COMPLETE":
                rank = 1
                stage = "Identification terminée · configuration en cours"
            case "CONFIGURED":
                rank = 2
                stage = "Configuration terminée · initialisation en cours"
            case "INITIALIZED":
                rank = 3
                stage = "Initialisation complète confirmée par ZHA"
            default:
                rank = 0
                stage = "État communiqué par ZHA : \(status)"
            }
        }
        let id = ieee.lowercased()
        var device = devices.first(where: { $0.id == id })
            ?? Device(id: id, stage: stage, rank: rank)
        func text(_ key: String) -> String? {
            guard let value = info[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty, !["unknown", "unk_model", "unk_manufacturer"].contains(value.lowercased()) else { return nil }
            return value
        }
        device.name = text("user_given_name") ?? text("name") ?? device.name
        device.model = text("model") ?? device.model
        if rank >= device.rank { device.stage = stage; device.rank = rank }
        if let index = devices.firstIndex(where: { $0.id == id }) { devices[index] = device }
        else { devices.append(device) }
    }
}
