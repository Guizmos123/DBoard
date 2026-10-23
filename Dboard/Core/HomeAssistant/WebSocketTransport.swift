import Foundation

nonisolated protocol WebSocketTransport: Sendable {
    func connect(to url: URL) async throws
    func send(text: String) async throws
    func receive() async throws -> String
    func disconnect() async
}

actor URLSessionWebSocketTransport: WebSocketTransport {
    private var task: URLSessionWebSocketTask?

    func connect(to url: URL) async throws {
        guard task == nil else { return }
        let task = URLSession.shared.webSocketTask(with: url)
        self.task = task
        task.resume()
    }

    func send(text: String) async throws {
        guard let task else { throw URLError(.notConnectedToInternet) }
        try await task.send(.string(text))
    }

    func receive() async throws -> String {
        guard let task else { throw URLError(.notConnectedToInternet) }
        switch try await task.receive() {
        case let .string(text): return text
        case let .data(data): return String(decoding: data, as: UTF8.self)
        @unknown default: throw URLError(.cannotDecodeContentData)
        }
    }

    func disconnect() {
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
    }
}
