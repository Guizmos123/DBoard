import Foundation
import Synchronization

/// Only the transport is shared. Each consumer keeps its own decoder, civil-date
/// semantics, projection, errors and lifetime. Windows must match exactly.
@MainActor
final class HACalendarSubscriptionPool {
    nonisolated struct Key: Hashable, Sendable {
        let session: UUID
        let source: String
        let start: Date
        let end: Date
        let fallback: Bool
    }
    nonisolated struct Lease: Hashable, Sendable {
        let key: Key
        let owner: UUID
        let generation: UUID
    }
    private nonisolated struct Preparations: Sendable {
        var owners: [UUID: WebSocketMessageRouter.ValuePreparation] = [:]
        var latest: JSONValue?
        var sequence = 0
    }
    private nonisolated final class Shared: Sendable {
        let state = Mutex(Preparations())
    }
    private final class Record {
        let generation = UUID()
        let shared = Shared()
        var lastDelivered: [UUID: Int] = [:]
        var task: Task<HACommandResponse, Error>?
        var id: Int?
    }
    private let connection: any HAEntityCommanding
    private let replay = Replay()
    private var records: [Key: Record] = [:]
    private var openings = 0
    private var openingWaiters: [CheckedContinuation<Void, Never>] = []

    private func acquireOpening() async {
        if openings < 2 { openings += 1; return }
        await withCheckedContinuation { openingWaiters.append($0) }
    }
    private func releaseOpening() {
        if openingWaiters.isEmpty { openings -= 1 }
        else { openingWaiters.removeFirst().resume() }
    }

    init(connection: any HAEntityCommanding) { self.connection = connection }

    func subscribe(source: String, start: Date, end: Date, fallback: Bool = false,
                   preparation: @escaping WebSocketMessageRouter.ValuePreparation) async throws -> Lease {
        guard let session = connection.activeSessionID else { throw HARouterError.noSession }
        let key = Key(session: session, source: source, start: start, end: end, fallback: fallback)
        let record: Record
        if let existing = records[key] { record = existing; DBoardPerformance.event("CalendarRequestJoined") }
        else { record = Record(); records[key] = record }
        let lease = Lease(key: key, owner: UUID(), generation: record.generation)
        record.shared.state.withLock { $0.owners[lease.owner] = preparation }
        if record.task == nil {
            let shared = record.shared, generation = record.generation
            record.task = Task<HACommandResponse, Error> { @MainActor [weak self, connection] in
                guard let self else { throw HARouterError.cancelled }
                await self.acquireOpening()
                defer { self.releaseOpening() }
                guard self.records[key]?.generation == generation, connection.activeSessionID == session else { throw HARouterError.cancelled }
                let signpost = DBoardPerformance.begin("CalendarSubscribe")
                defer { DBoardPerformance.end("CalendarSubscribe", signpost) }
                let prepare: WebSocketMessageRouter.ValuePreparation = { [weak self] value in
                    let (sequence, owners): (Int, [UUID: WebSocketMessageRouter.ValuePreparation]) = shared.state.withLock { state in
                        if state.latest == value { return (state.sequence, [:]) }
                        state.sequence += 1; state.latest = value
                        return (state.sequence, state.owners)
                    }
                    let deliveries = owners.mapValues { $0(value) }
                    return { [weak self] in self?.deliver(deliveries, key: key, generation: generation, sequence: sequence) }
                }
                let response: HACommandResponse
                if fallback {
                    response = try await connection.sendPreparedCommand(type: "call_service", payload: [
                        "domain": .string("calendar"), "service": .string("get_events"),
                        "target": .object(["entity_id": .string(source)]),
                        "service_data": .object(["start_date_time": .string(Self.iso(start)), "end_date_time": .string(Self.iso(end))]),
                        "return_response": .bool(true)
                    ], timeout: .seconds(10)) { value in
                        let events = value.objectValue?["response"]?.objectValue?[source]?.objectValue?["events"]
                        return prepare(.object(events.map { ["events": $0] } ?? [:]))
                    }
                } else {
                    response = try await connection.subscribePrepared(type: "calendar/event/subscribe", payload: [
                        "entity_id": .string(source), "start": .string(Self.iso(start)), "end": .string(Self.iso(end))
                    ], timeout: .seconds(10), preparation: prepare)
                }
                if fallback { return response }
                if self.records[key]?.generation == generation, connection.activeSessionID == session {
                    self.records[key]?.id = response.id
                } else if connection.activeSessionID == session {
                    try? await connection.unsubscribe(subscriptionID: response.id, timeout: .seconds(5))
                }
                return response
            }
        }
        do {
            return try await withTaskCancellationHandler {
                _ = try await record.task!.value
                try Task.checkCancellation()
                guard records[key]?.generation == lease.generation, connection.activeSessionID == session else { throw HARouterError.disconnected }
                // Late joiners receive the latest frame, prepared off MainActor.
                // Per-owner sequence guards prevent a replay rolling back a live frame.
                let cached = record.shared.state.withLock { ($0.sequence, $0.latest) }
                if let latest = cached.1 {
                    let delivery = try await replay.prepare(latest, using: preparation)
                    try Task.checkCancellation()
                    deliver([lease.owner: delivery], key: key, generation: lease.generation, sequence: cached.0)
                }
                try Task.checkCancellation()
                return lease
            } onCancel: {
                Task { @MainActor [weak self] in self?.release(lease) }
            }
        } catch {
            release(lease)
            throw error
        }
    }

    func release(_ lease: Lease) {
        guard let record = records[lease.key], record.generation == lease.generation else { return }
        let empty = record.shared.state.withLock { state in
            state.owners.removeValue(forKey: lease.owner)
            return state.owners.isEmpty
        }
        record.lastDelivered.removeValue(forKey: lease.owner)
        guard empty else { return }
        records.removeValue(forKey: lease.key)
        // Do not cancel an opening handshake: recover its late HA ID and close it.
        if let id = record.id {
            Task { [connection] in
                guard connection.activeSessionID == lease.key.session else { return }
                try? await connection.unsubscribe(subscriptionID: id, timeout: .seconds(5))
            }
        }
    }

    private func deliver(_ deliveries: [UUID: WebSocketMessageRouter.PreparedDelivery], key: Key,
                         generation: UUID, sequence: Int) {
        guard connection.activeSessionID == key.session, let record = records[key], record.generation == generation else { return }
        let owners = record.shared.state.withLock { Set($0.owners.keys) }
        for (owner, delivery) in deliveries where owners.contains(owner) && (record.lastDelivered[owner] ?? 0) < sequence {
            record.lastDelivered[owner] = sequence
            delivery()
        }
    }

    private nonisolated static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
    private actor Replay {
        func prepare(_ value: JSONValue, using preparation: WebSocketMessageRouter.ValuePreparation) throws -> WebSocketMessageRouter.PreparedDelivery {
            try Task.checkCancellation()
            return preparation(value)
        }
    }
}
