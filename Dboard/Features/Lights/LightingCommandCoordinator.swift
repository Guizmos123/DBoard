import Foundation
import Observation

/// Explicit intentions, one service call at a time per entity. Never cancels a transmitted action.
@MainActor
@Observable
final class LightingCommandCoordinator {
    struct Intention: Equatable {
        let sequence: Int
        let session: UUID
        let on: Bool
        let brightness: UInt8?
    }
    private(set) var intentions: [String: Intention] = [:]
    private(set) var statuses: [String: HACommandStatus] = [:]
    @ObservationIgnored private var pending: [String: Intention] = [:]
    @ObservationIgnored private var workers: Set<String> = []
    @ObservationIgnored private var ready: Set<String> = []
    @ObservationIgnored private var debounce: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var sequence = 0
    private let connection: any HAEntityCommanding
    private let store: HAEntityStore
    private let clock: any HACommandClock
    private let responseTimeout: Duration
    private let confirmationTimeout: Duration
    private let debounceDuration: Duration

    init(connection: any HAEntityCommanding, store: HAEntityStore,
         clock: any HACommandClock = ContinuousHACommandClock(), responseTimeout: Duration = .seconds(10),
         confirmationTimeout: Duration = .seconds(4), debounceDuration: Duration = .milliseconds(180)) {
        self.connection = connection; self.store = store; self.clock = clock
        self.responseTimeout = responseTimeout; self.confirmationTimeout = confirmationTimeout
        self.debounceDuration = debounceDuration
    }

    func toggle(entityID: String) {
        let current = intentions[entityID].flatMap { $0.session == connection.activeSessionID ? $0.on : nil }
            ?? (store.entity(id: entityID)?.state == "on")
        submit(entityID, on: !current, brightness: nil, delayed: false)
    }

    func scheduleBrightness(entityID: String, brightness: UInt8) {
        submit(entityID, on: true, brightness: max(LightingBrightness.minimumValue, brightness), delayed: true)
    }
    func flushBrightness(entityID: String, brightness: UInt8) {
        submit(entityID, on: true, brightness: max(LightingBrightness.minimumValue, brightness), delayed: false)
    }
    func cancelScheduledBrightness(entityID: String) {
        debounce.removeValue(forKey: entityID)?.cancel()
        if pending[entityID]?.brightness != nil {
            let cancelled = pending.removeValue(forKey: entityID)
            if cancelled != nil { store.releaseDependency(entityID) }
            ready.remove(entityID)
            if intentions[entityID] == cancelled {
                intentions.removeValue(forKey: entityID)
                statuses.removeValue(forKey: entityID)
            }
        }
    }

    private func submit(_ id: String, on: Bool, brightness: UInt8?, delayed: Bool) {
        guard let session = connection.activeSessionID, store.syncState == .synchronized else {
            invalidate(id, message: HACommandError.disconnected.localizedDescription, uncertain: false); return
        }
        guard let entity = store.entity(id: id), ["light", "switch"].contains(entity.domain),
              ["on", "off"].contains(entity.state), entity.availability == .available else {
            invalidate(id, message: HACommandError.unavailable.localizedDescription, uncertain: false); return
        }
        if brightness != nil, (entity.domain != "light" || !HALightCapabilities(entity: entity).supportsBrightness) {
            invalidate(id, message: HACommandError.unsupportedCapability.localizedDescription, uncertain: false); return
        }
        sequence += 1
        let intention = Intention(sequence: sequence, session: session, on: on, brightness: brightness)
        debounce.removeValue(forKey: id)?.cancel()
        intentions[id] = intention
        if pending[id] == nil { store.retainDependency(id) }
        pending[id] = intention
        statuses[id] = .sending(action: action(intention))
        ready.remove(id)
        if delayed {
            debounce[id] = Task { [weak self, clock, debounceDuration] in
                do { try await clock.sleep(for: debounceDuration) } catch { return }
                guard !Task.isCancelled, let self, self.pending[id] == intention else { return }
                self.debounce.removeValue(forKey: id)
                self.ready.insert(id); self.start(id)
            }
        } else { ready.insert(id); start(id) }
    }

    private func start(_ id: String) {
        guard ready.contains(id), !workers.contains(id) else { return }
        workers.insert(id)
        store.retainDependency(id)
        Task { [self] in
            defer { store.releaseDependency(id); workers.remove(id); start(id) }
            while ready.contains(id), let request = pending.removeValue(forKey: id) {
                store.releaseDependency(id) // The worker retains the transmitted intention.
                ready.remove(id)
                guard connection.activeSessionID == request.session, store.syncState == .synchronized else {
                    invalidate(id, message: HACommandError.disconnected.localizedDescription, uncertain: false); return
                }
                guard let entity = store.entity(id: id), entity.availability == .available else {
                    invalidate(id, message: HACommandError.unavailable.localizedDescription, uncertain: false); return
                }
                var data: [String: JSONValue] = ["entity_id": .string(id)]
                if let brightness = request.brightness { data["brightness"] = .number(Double(brightness)) }
                let payload: [String: JSONValue] = ["domain": .string(entity.domain),
                    "service": .string(request.on || request.brightness != nil ? "turn_on" : "turn_off"),
                    "service_data": .object(data)]
                do {
                    _ = try await connection.sendCommand(type: "call_service", payload: payload, timeout: responseTimeout)
                } catch {
                    guard let latest = intentions[id] else { continue }
                    if latest.session != request.session { continue }
                    // A timeout/disconnect does NOT mean the service was not executed. Never retry it,
                    // or dispatch a queued opposite action whose execution order is now unknowable.
                    if case HARouterError.rejected = error {
                        if intentions[id] == request {
                            invalidate(id, message: HACommandError.rejected.localizedDescription, uncertain: false)
                        }
                        continue
                    }
                    let message = (error as? HARouterError) == .timeout
                        ? "Délai de réponse HA dépassé · résultat inconnu. Aucun renvoi automatique."
                        : "Connexion ou réponse HA interrompue · résultat inconnu. Aucun renvoi automatique."
                    invalidate(id, message: message, uncertain: true)
                    return
                }
                guard connection.activeSessionID == request.session, store.syncState == .synchronized else {
                    if let latest = intentions[id], latest.session != request.session { continue }
                    invalidate(id, message: HACommandError.disconnected.localizedDescription, uncertain: true); return
                }
                guard intentions[id] == request else { continue }
                statuses[id] = .accepted(action: action(request))
                let result = await LightingConfirmation(store: store, connection: connection, clock: clock,
                    timeout: confirmationTimeout, id: id, request: request, owner: self).wait()
                guard intentions[id] == request else { continue }
                switch result {
                case .confirmed:
                    intentions.removeValue(forKey: id)
                    statuses[id] = .confirmed(action: action(request))
                case .superseded: break
                case .disconnected:
                    invalidate(id, message: HACommandError.disconnected.localizedDescription, uncertain: true)
                case .timeout:
                    invalidate(id, message: HACommandError.uncertain.localizedDescription, uncertain: true)
                }
            }
        }
    }

    private func action(_ request: Intention) -> String { request.brightness != nil ? "Régler l’intensité" : (request.on ? "Allumer" : "Éteindre") }
    private func invalidate(_ id: String, message: String, uncertain: Bool) {
        debounce.removeValue(forKey: id)?.cancel()
        if pending.removeValue(forKey: id) != nil { store.releaseDependency(id) }
        ready.remove(id); intentions.removeValue(forKey: id)
        statuses[id] = uncertain ? .uncertain(action: "Éclairage", message: message) : .failed(action: "Éclairage", message: message)
    }
}

/// One deadline and targeted observation. New intentions interrupt confirmation, not the service call.
@MainActor
private final class LightingConfirmation {
    enum Result { case confirmed, superseded, disconnected, timeout }
    let store: HAEntityStore
    let connection: any HAEntityCommanding
    let clock: any HACommandClock
    let timeout: Duration
    let id: String
    let request: LightingCommandCoordinator.Intention
    weak var owner: LightingCommandCoordinator?
    var continuation: CheckedContinuation<Result, Never>?
    var timer: Task<Void, Never>?
    var finished = false
    init(store: HAEntityStore, connection: any HAEntityCommanding, clock: any HACommandClock,
         timeout: Duration, id: String, request: LightingCommandCoordinator.Intention, owner: LightingCommandCoordinator) {
        self.store = store; self.connection = connection; self.clock = clock; self.timeout = timeout
        self.id = id; self.request = request; self.owner = owner
    }
    func wait() async -> Result {
        await withTaskCancellationHandler {
            if Task.isCancelled { return .disconnected }
            return await withCheckedContinuation { continuation in
                self.continuation = continuation
                timer = Task { [weak self, clock, timeout] in
                    do { try await clock.sleep(for: timeout) } catch { return }
                    guard !Task.isCancelled else { return }
                    self?.finish(.timeout)
                }
                observe()
            }
        } onCancel: { Task { @MainActor [weak self] in self?.finish(.disconnected) } }
    }
    func observe() {
        guard !finished else { return }
        withObservationTracking {
            _ = store.entity(id: id); _ = store.syncState; _ = connection.activeSessionID
            _ = owner?.intentions[id]
        } onChange: { [weak self] in Task { @MainActor in self?.observe() } }
        guard connection.activeSessionID == request.session, store.syncState == .synchronized,
              let entity = store.entity(id: id), entity.availability == .available else { finish(.disconnected); return }
        guard owner?.intentions[id] == request else { finish(.superseded); return }
        guard entity.state == (request.on ? "on" : "off") else { return }
        if let brightness = request.brightness, brightness > 0 {
            guard case let .number(actual) = entity.attributes["brightness"], abs(actual - Double(brightness)) <= 1 else { return }
        }
        // An acknowledged idempotent set may legitimately leave an already matching state unchanged.
        finish(.confirmed)
    }
    func finish(_ result: Result) {
        guard !finished else { return }; finished = true
        timer?.cancel(); timer = nil
        continuation?.resume(returning: result); continuation = nil
    }
}
