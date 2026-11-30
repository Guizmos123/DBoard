import Foundation
import Observation

/// Only whitelisted, correlated feedback is exposed to the UI; event payloads are not retained.
nonisolated enum HAAlarmoFeedback {
    static let invalidCode = "Code incorrect ou non autorisé"
    static let requiredCode = "Code requis"
    static let openSensors = "Armement impossible : vérifie les ouvrants"
    static let notAllowed = "Action non autorisée"

    static func allowsCodeRetry(_ status: HACommandStatus) -> Bool {
        guard case let .failed(_, message) = status else { return false }
        return message == invalidCode || message == requiredCode
    }
}

/// One operation, using the canonical entity observation and the existing authenticated socket.
@MainActor
final class HAAlarmoCommandMonitor {
    private let connection: any HAEntityCommanding
    private let store: HAEntityStore
    private let clock: any HACommandClock
    private let timeout: Duration
    private let session: UUID
    private let entityID: String
    private let expectedState: String
    private let action: String
    private let contextID: Int
    private let onUpdate: @MainActor (HACommandStatus, Bool) -> Void
    private var subscriptionIDs: [Int] = []
    private var sessionTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var waiter: CheckedContinuation<HACommandStatus, Never>?
    private var firstResult: HACommandStatus?
    private var failure: String?
    private var acceptedEvent = false
    private var observedArming = false
    private var awaitingExitResult = false
    private var retainsDependency = false
    private var started = false
    private var stopped = false
    private var correlated = false

    init(connection: any HAEntityCommanding, store: HAEntityStore, clock: any HACommandClock,
         timeout: Duration, session: UUID, entityID: String, expectedState: String,
         action: String, contextID: Int, onUpdate: @escaping @MainActor (HACommandStatus, Bool) -> Void) {
        self.connection = connection; self.store = store; self.clock = clock; self.timeout = timeout
        self.session = session; self.entityID = entityID; self.expectedState = expectedState
        self.action = action; self.contextID = contextID; self.onUpdate = onUpdate
    }

    var correlatedFailure: HACommandStatus? {
        failure.map { .failed(action: action, message: $0) }
    }

    func subscribeForCorrelation() async throws {
        for name in ["alarmo_failed_to_arm", "alarmo_command_success"] {
            try Task.checkCancellation()
            guard connection.activeSessionID == session else { throw HARouterError.disconnected }
            let response = try await connection.subscribe(
                type: "subscribe_events", payload: ["event_type": .string(name)], timeout: .seconds(5)
            ) { [weak self] event in self?.receive(event) }
            subscriptionIDs.append(response.id)
        }
        try Task.checkCancellation()
        guard connection.activeSessionID == session else { throw HARouterError.disconnected }
        correlated = true
    }

    func discardSubscriptions() {
        correlated = false
        let ids = subscriptionIDs
        subscriptionIDs = []
        let connection = connection, session = session
        Task { @MainActor in
            for id in ids {
                guard connection.activeSessionID == session else { return }
                try? await connection.unsubscribe(subscriptionID: id, timeout: .seconds(2))
            }
        }
    }

    func start() {
        guard !stopped else { return }
        started = true
        // result() may return "arming" while this monitor continues through the
        // real exit delay. Retain independently of the execute() stack frame.
        if !retainsDependency { store.retainDependency(entityID); retainsDependency = true }
        observeEntity()
        sessionTask = Task { [weak self, connection, session] in
            for await event in connection.sessionEvents() {
                guard !Task.isCancelled, let self else { return }
                switch event {
                case let .disconnected(id) where id == session:
                    self.finish(.uncertain(action: self.action, message: "Connexion Home Assistant interrompue · résultat inconnu."))
                    return
                case let .authenticated(id) where id != session:
                    self.finish(.uncertain(action: self.action, message: "Session Home Assistant modifiée · résultat inconnu."))
                    return
                default: break
                }
            }
        }
        scheduleTimeout(message: "Résultat Alarmo non confirmé. Aucun renvoi automatique de la commande.")
        evaluate()
    }

    func result() async -> HACommandStatus {
        await withTaskCancellationHandler {
            if Task.isCancelled { cancel() }
            if let firstResult { return firstResult }
            return await withCheckedContinuation { waiter = $0 }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        if retainsDependency { store.releaseDependency(entityID); retainsDependency = false }
        timeoutTask?.cancel(); sessionTask?.cancel()
        timeoutTask = nil; sessionTask = nil
        discardSubscriptions()
    }

    private func cancel() {
        finish(.uncertain(action: action, message: "Suivi de commande annulé · résultat Alarmo inconnu."))
    }

    private func receive(_ event: JSONValue) {
        guard !stopped, correlated, connection.activeSessionID == session,
              let envelope = event.objectValue, let data = envelope["data"]?.objectValue,
              data["entity_id"]?.stringValue == entityID,
              data["context_id"] == .number(Double(contextID)) else { return }
        switch envelope["event_type"]?.stringValue {
        case "alarmo_failed_to_arm":
            let command = expectedState == "disarmed" ? "disarm" : expectedState.replacingOccurrences(of: "armed_", with: "arm_")
            guard data["command"]?.stringValue == command else { return }
            switch data["reason"]?.stringValue {
            case "invalid_code": failure = HAAlarmoFeedback.invalidCode
            case "open_sensors": failure = HAAlarmoFeedback.openSensors
            case "not_allowed": failure = HAAlarmoFeedback.notAllowed
            default: failure = "Commande refusée par Alarmo · motif non reconnu."
            }
        case "alarmo_command_success":
            guard data["action"]?.stringValue == (expectedState == "disarmed" ? "disarm" : "arm") else { return }
            if expectedState != "disarmed" {
                let mode = data["mode"]?.stringValue ?? data["arm_mode"]?.stringValue
                guard mode == expectedState || mode == expectedState.replacingOccurrences(of: "armed_", with: "") else { return }
            }
            acceptedEvent = true
        default: return
        }
        if started { evaluate() }
    }

    private func observeEntity() {
        guard !stopped else { return }
        withObservationTracking {
            _ = store.entity(id: entityID)
            _ = store.syncState
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                self.observeEntity()
                self.evaluate()
            }
        }
    }

    private func evaluate() {
        guard started, !stopped else { return }
        if let failure { finish(.failed(action: action, message: failure)); return }
        guard connection.activeSessionID == session, store.syncState == .synchronized else {
            finish(.uncertain(action: action, message: "Connexion ou synchronisation Home Assistant interrompue · résultat inconnu."))
            return
        }
        guard let entity = store.entity(id: entityID), entity.availability == .available else {
            finish(.uncertain(action: action, message: "Alarmo indisponible · résultat non confirmé.")); return
        }
        if entity.state == expectedState { finish(.confirmed(action: action)); return }
        let target = entity.attributes["arm_mode"]?.stringValue ?? entity.attributes["next_state"]?.stringValue
        if expectedState != "disarmed", entity.state == "arming", target == expectedState || (target == nil && acceptedEvent) {
            timeoutTask?.cancel(); timeoutTask = nil
            awaitingExitResult = false
            if !observedArming {
                observedArming = true
                let status = HACommandStatus.accepted(action: "Armement en cours · temporisation de sortie")
                publishFirst(status)
                onUpdate(status, false)
            }
        } else if observedArming, entity.state != "arming", !awaitingExitResult {
            // The entity delta can precede its correlated failure event on the socket.
            awaitingExitResult = true
            scheduleTimeout(message: "Armement interrompu avant le mode demandé. Consultez l’état réel d’Alarmo.")
        }
    }

    private func scheduleTimeout(message: String) {
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self, clock, timeout] in
            do { try await clock.sleep(for: timeout) } catch { return }
            guard !Task.isCancelled, let self, !self.stopped else { return }
            self.finish(.uncertain(action: self.action, message: message))
        }
    }

    private func publishFirst(_ status: HACommandStatus) {
        guard firstResult == nil else { return }
        firstResult = status
        waiter?.resume(returning: status); waiter = nil
    }

    private func finish(_ status: HACommandStatus) {
        guard !stopped else { return }
        publishFirst(status)
        stop()
        onUpdate(status, true)
    }
}
