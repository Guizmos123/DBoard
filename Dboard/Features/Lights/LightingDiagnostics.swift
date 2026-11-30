import Foundation
import Observation

/// Temporary, opt-in, memory-only instrumentation. No network traffic, logging or periodic task.
@MainActor
@Observable
final class LightingDiagnostics {
    enum Outcome: String {
        case queued = "En attente", sending = "Envoi", accepted = "Acquittée · état attendu"
        case confirmed = "Confirmé", rejected = "Rejeté", timeout = "Timeout"
        case uncertain = "État incertain", replaced = "Remplacé", cancelled = "Annulé"
    }
    enum Evidence: String {
        case none = "Aucun retour d’état compatible observé"
        case compatible = "Événement compatible · corrélation non établie"
        case correlated = "Événement corrélé au contexte HA"
        case alreadyConforming = "État déjà conforme + acquittement · aucun nouvel événement requis"
    }
    struct Sample: Identifiable {
        let id: UUID
        let entityID: String
        let on: Bool
        let brightness: UInt8?
        let t0: ContinuousClock.Instant
        let inputWasCaptured: Bool
        let t1: ContinuousClock.Instant
        var t2: ContinuousClock.Instant?
        var t3: ContinuousClock.Instant?
        var t4: ContinuousClock.Instant?
        var ended: ContinuousClock.Instant?
        var outcome: Outcome = .queued
        var acknowledgment = "En attente"
        var evidence: Evidence = .none
        var replacements = 0
        var command: String { brightness.map { "Luminosité \($0)/255" } ?? (on ? "ON" : "OFF") }
        var total: Duration? { ended.map { t0.duration(to: $0) } }
        var acknowledgmentToState: Duration? {
            guard let t3, let t4 else { return nil }; return t3.duration(to: t4)
        }
    }
    private(set) var isEnabled = false
    private(set) var samples: [Sample] = []
    @ObservationIgnored private let now: () -> ContinuousClock.Instant
    @ObservationIgnored private var watchers: [UUID: LightingDiagnosticStateWatch] = [:]
    @ObservationIgnored private var responseContexts: [UUID: String] = [:]
    // Only bounded, ephemeral context IDs for correlation; never shown or logged.
    @ObservationIgnored private var candidateContexts: [UUID: String] = [:]

    init(now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }) { self.now = now }
    func userActionTime() -> ContinuousClock.Instant? { isEnabled ? now() : nil }
    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled { clear() }
    }
    func clear() {
        for watcher in watchers.values { watcher.stop() }
        watchers.removeAll(); samples.removeAll(); responseContexts.removeAll(); candidateContexts.removeAll()
    }
    func begin(entityID: String, on: Bool, brightness: UInt8?, inputAt: ContinuousClock.Instant?, replacing previous: UUID?) -> UUID? {
        guard isEnabled else { return nil }
        let time = now()
        let replacements = samples.first(where: { $0.id == previous }).map { $0.replacements + 1 } ?? 0
        if let previous { finish(previous, as: .replaced) }
        let id = UUID()
        var sample = Sample(id: id, entityID: entityID, on: on, brightness: brightness, t0: inputAt ?? time, inputWasCaptured: inputAt != nil, t1: time)
        sample.replacements = replacements
        samples.insert(sample, at: 0)
        while samples.count > 32 {
            let removed = samples.removeLast().id
            watchers.removeValue(forKey: removed)?.stop()
            responseContexts.removeValue(forKey: removed); candidateContexts.removeValue(forKey: removed)
        }
        return id
    }
    func sent(_ id: UUID?, store: HAEntityStore, connection: any HAEntityCommanding, session: UUID) {
        guard isEnabled, let id, let index = index(id) else { return }
        if samples[index].outcome != .replaced { samples[index].outcome = .sending }
        let sample = samples[index]
        let watcher = LightingDiagnosticStateWatch(store: store, connection: connection, session: session,
            entityID: sample.entityID, on: sample.on, brightness: sample.brightness) { [weak self] context in
                self?.stateEvent(id, context: context)
            }
        watchers[id] = watcher
        watcher.start()
        samples[index].t2 = now()
    }
    func acknowledged(_ id: UUID?, response: HACommandResponse) {
        guard isEnabled, let id, let index = index(id) else { return }
        samples[index].t3 = now()
        samples[index].acknowledgment = "Acquittement reçu"
        if samples[index].outcome != .replaced { samples[index].outcome = .accepted }
        if let context = response.result?.objectValue?["context"]?.objectValue?["id"]?.stringValue {
            responseContexts[id] = context
            if candidateContexts[id] == context { samples[index].evidence = .correlated }
        }
    }
    func failed(_ id: UUID?, error: Error) {
        guard isEnabled, let id, let index = index(id) else { return }
        samples[index].t3 = now()
        let outcome: Outcome
        switch error as? HARouterError {
        case .timeout: outcome = .timeout
        case .rejected: outcome = .rejected
        default: outcome = .uncertain
        }
        samples[index].acknowledgment = outcome.rawValue
        finish(id, as: outcome)
    }
    func finish(_ id: UUID?, as outcome: Outcome) {
        guard isEnabled, let id, let index = index(id) else { return }
        // A replaced intention remains replaced even if its old acknowledgment arrives later.
        if [.queued, .sending, .accepted].contains(samples[index].outcome) { samples[index].outcome = outcome }
        samples[index].ended = now()
        if samples[index].outcome == .confirmed, samples[index].t4 == nil { samples[index].evidence = .alreadyConforming }
        watchers.removeValue(forKey: id)?.stop()
        responseContexts.removeValue(forKey: id); candidateContexts.removeValue(forKey: id)
    }
    private func index(_ id: UUID) -> Int? { samples.firstIndex { $0.id == id } }
    private func stateEvent(_ id: UUID, context: String?) {
        guard isEnabled, let index = index(id) else { return }
        let correlated = context != nil && responseContexts[id] == context
        if samples[index].t4 == nil || (correlated && samples[index].evidence != .correlated) {
            samples[index].t4 = now()
            samples[index].evidence = correlated ? .correlated : .compatible
            if let context { candidateContexts[id] = context }
        }
    }
}

/// Watches only this entity in the existing HA store; first event may precede the service response.
@MainActor
private final class LightingDiagnosticStateWatch {
    let store: HAEntityStore
    let connection: any HAEntityCommanding
    let session: UUID
    let entityID: String
    let on: Bool
    let brightness: UInt8?
    let record: (String?) -> Void
    private var token: UUID?
    init(store: HAEntityStore, connection: any HAEntityCommanding, session: UUID, entityID: String,
         on: Bool, brightness: UInt8?, record: @escaping (String?) -> Void) {
        self.store = store; self.connection = connection; self.session = session; self.entityID = entityID
        self.on = on; self.brightness = brightness; self.record = record
    }
    func start() {
        token = store.addDiagnosticObserver(entityID: entityID) { [weak self] entity in self?.receive(entity) }
    }
    func stop() {
        if let token { store.removeDiagnosticObserver(entityID: entityID, token: token) }
        token = nil
    }
    private func receive(_ current: HAEntity?) {
        guard connection.activeSessionID == session, store.syncState == .synchronized,
              let current, current.state == (on ? "on" : "off") else { return }
        if let brightness, brightness > 0 {
            guard case let .number(value) = current.attributes["brightness"], abs(value - Double(brightness)) <= 1 else { return }
        }
        record(current.context?.id)
    }
}
