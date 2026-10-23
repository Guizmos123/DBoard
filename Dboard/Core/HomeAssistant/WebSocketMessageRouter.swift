import Foundation

struct HACommandResponse: Equatable, Sendable {
    let id: Int
    let success: Bool
    let result: JSONValue?
    let errorCode: String?
    let errorMessage: String?
}

enum HARouterError: LocalizedError, Equatable {
    case noSession, timeout, disconnected, cancelled, rejected(String)
    var errorDescription: String? {
        switch self {
        case .noSession: "Aucune session Home Assistant authentifiée."
        case .timeout: "La requête Home Assistant a expiré."
        case .disconnected: "La connexion Home Assistant a été fermée."
        case .cancelled: "La requête Home Assistant a été annulée."
        case let .rejected(message): message
        }
    }
}

actor WebSocketMessageRouter {
    typealias EventHandler = @MainActor @Sendable (JSONValue) -> Void

    private struct Pending {
        let continuation: CheckedContinuation<HACommandResponse, Error>
        let timeoutTask: Task<Void, Never>
    }

    private var sessionID: UUID?
    private var nextID = 1
    private var pending: [Int: Pending] = [:]
    private var subscriptions: [Int: EventHandler] = [:]

    func beginSession(_ id: UUID) {
        endSession(reason: .disconnected)
        sessionID = id
        nextID = 1
    }

    func endSession(_ id: UUID? = nil, reason: HARouterError = .disconnected) {
        if let id, id != sessionID { return }
        for request in pending.values {
            request.timeoutTask.cancel()
            request.continuation.resume(throwing: reason)
        }
        pending.removeAll()
        subscriptions.removeAll()
        sessionID = nil
    }

    func request(
        type: String,
        payload: [String: JSONValue] = [:],
        transport: any WebSocketTransport,
        session expectedSession: UUID,
        timeout: Duration,
        eventHandler: EventHandler? = nil
    ) async throws -> HACommandResponse {
        guard sessionID == expectedSession else { throw HARouterError.noSession }
        let id = nextID
        nextID += 1
        if let eventHandler { subscriptions[id] = eventHandler }
        var command = payload
        command["id"] = .number(Double(id))
        command["type"] = .string(type)
        let text = String(decoding: try JSONEncoder().encode(JSONValue.object(command)), as: UTF8.self)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let timeoutTask = Task { [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    await self?.failRequest(id: id, session: expectedSession, error: .timeout)
                }
                pending[id] = Pending(continuation: continuation, timeoutTask: timeoutTask)
                Task { [weak self] in
                    do { try await transport.send(text: text) }
                    catch { await self?.failRequest(id: id, session: expectedSession, error: .disconnected) }
                }
            }
        } onCancel: {
            Task { [weak self] in await self?.failRequest(id: id, session: expectedSession, error: .cancelled) }
        }
    }

    func route(text: String, session incomingSession: UUID) async {
        guard incomingSession == sessionID,
              let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
              let object = value.objectValue,
              let type = object["type"]?.stringValue,
              let id = object["id"]?.intValue else { return }
        switch type {
        case "result":
            let response = HACommandResponse(
                id: id,
                success: object["success"]?.boolValue ?? false,
                result: object["result"],
                errorCode: object["error"]?.objectValue?["code"]?.stringValue,
                errorMessage: object["error"]?.objectValue?["message"]?.stringValue
            )
            guard let request = pending.removeValue(forKey: id) else { return }
            request.timeoutTask.cancel()
            if response.success { request.continuation.resume(returning: response) }
            else {
                subscriptions.removeValue(forKey: id)
                request.continuation.resume(throwing: HARouterError.rejected(response.errorMessage ?? "Commande refusée."))
            }
        case "event":
            if let event = object["event"], let handler = subscriptions[id] { await handler(event) }
        case "pong":
            guard let request = pending.removeValue(forKey: id) else { return }
            request.timeoutTask.cancel()
            request.continuation.resume(returning: .init(id: id, success: true, result: nil, errorCode: nil, errorMessage: nil))
        default:
            break
        }
    }

    private func failRequest(id: Int, session expectedSession: UUID, error: HARouterError) {
        guard expectedSession == sessionID, let request = pending.removeValue(forKey: id) else { return }
        request.timeoutTask.cancel()
        subscriptions.removeValue(forKey: id)
        request.continuation.resume(throwing: error)
    }
}
