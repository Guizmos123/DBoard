import Foundation
import Network
import UIKit

/// Experimental loopback delivery session; explicitly opted into by the Accueil card only.
/// One loopback session, two bounded requests, 180-second lifetime, no disk media cache.
@MainActor
final class ExperimentalHLSRelay: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private static weak var active: ExperimentalHLSRelay?
    private let secret = UUID().uuidString.lowercased() + UUID().uuidString.lowercased()
    private var stream: HACameraHLSStream?
    private let client: HACameraVideoClient
    private var profile: HLSRelayProfile?
    private let fetcher = HLSRelayFetcher()
    private let listener: NWListener
    private let queue = DispatchQueue(label: "dboard.experimental.hls.loopback")
    private struct Resource { let url: URL; let kind: HLSRelayResourceKind }
    private var resources: [String: Resource] = [:]
    private var connections: [UUID: NWConnection] = [:]
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var deadlines: [UUID: Task<Void, Never>] = [:]
    private var startup: CheckedContinuation<Void, Error>?
    private var lifetime: Task<Void, Never>?
    private var startupTimeout: Task<Void, Never>?
    private var sessionTask: Task<Void, Never>?
    private var backgroundObserver: NSObjectProtocol?
    private var lease = HLSRelayLease()
    var diagnosticFailure: (@MainActor @Sendable (HLSPlaybackErrorCategory) -> Void)?
    private var termination: HLSRelayError?
    private var entryID = ""
    private var port: UInt16?

    nonisolated var description: String { "ExperimentalHLSRelay(<redacted>)" }
    nonisolated var debugDescription: String { description }
    nonisolated var customMirror: Mirror { Mirror(self, children: ["session": "<redacted>"]) }
    /// Sensitive local capability URL; valid only until close/expiry. Do not log or persist.
    var playbackURL: URL? {
        guard termination == nil, (try? lease.check()) != nil, let port else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/\(secret)/\(entryID)")
    }

    static func open(stream: HACameraHLSStream, client: HACameraVideoClient,
                     connection: any HAEntityCommanding) async throws -> ExperimentalHLSRelay {
        try Task.checkCancellation()
        guard client.isCurrent(stream) else { throw HLSRelayError.closed }
        active?.close()
        let relay = try ExperimentalHLSRelay(stream: stream, client: client)
        active = relay
        do {
            try await relay.listen()
            try Task.checkCancellation()
            guard client.isCurrent(stream) else { throw HLSRelayError.closed }
            try relay.checkOpen()
            relay.watch(connection)
            return relay
        } catch {
            relay.close()
            if Task.isCancelled { throw CancellationError() }
            throw HLSRelayError.network
        }
    }

    private init(stream: HACameraHLSStream, client: HACameraVideoClient) throws {
        self.stream = stream; self.client = client
        profile = try HLSRelayProfile(entry: stream.playbackURL)
        listener = try NWListener(using: Self.loopbackParameters())
        // Never publish listener.service or bind to .any/.ipv4(0.0.0.0).
        entryID = UUID().uuidString.lowercased()
        resources[entryID] = Resource(url: stream.playbackURL, kind: .playlist)
    }

    private func listen() async throws {
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.termination == nil else { return }
                switch state {
                case .ready:
                    guard let port = self.listener.port else { self.close(reason: .network); return }
                    self.port = port.rawValue
                    let continuation = self.startup; self.startup = nil
                    self.startupTimeout?.cancel(); self.startupTimeout = nil
                    continuation?.resume()
                case .failed, .cancelled: self.close(reason: .network)
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                self.accept(connection)
            }
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                startup = continuation
                startupTimeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    self?.close(reason: .network)
                }
                lifetime = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(180)) } catch { return }
                    self?.close(reason: .expired)
                }
                listener.start(queue: queue)
            }
        } onCancel: { [weak self] in Task { @MainActor in self?.close() } }
    }

    func close() { close(reason: .closed) }
    /// Explicit teardown barrier for a future host; not called from a request handler.
    func closeAndWait() async {
        let pending = Array(tasks.values)
        close()
        await fetcher.close()
        for task in pending { await task.value }
    }
    private func close(reason: HLSRelayError) {
        guard termination == nil else { return }
        termination = reason
        let report = diagnosticFailure
        diagnosticFailure = nil
        if reason != .closed { report?(reason.playbackCategory) }
        lease.close()
        listener.newConnectionHandler = nil; listener.stateUpdateHandler = nil; listener.cancel()
        startupTimeout?.cancel(); lifetime?.cancel(); sessionTask?.cancel()
        startupTimeout = nil; lifetime = nil; sessionTask = nil
        let continuation = startup; startup = nil; continuation?.resume(throwing: reason)
        for task in tasks.values { task.cancel() }
        for task in deadlines.values { task.cancel() }
        for connection in connections.values { connection.cancel() }
        tasks.removeAll(); deadlines.removeAll(); connections.removeAll(); resources.removeAll(); port = nil
        stream = nil; profile = nil
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        backgroundObserver = nil
        Task { [fetcher] in await fetcher.close() }
        if Self.active === self { Self.active = nil }
    }

    private func watch(_ connection: any HAEntityCommanding) {
        guard let expected = stream?.sessionID else { return }
        sessionTask = Task { [weak self] in
            for await event in connection.sessionEvents() {
                guard !Task.isCancelled, let self else { return }
                switch event {
                case let .authenticated(id) where id != expected: self.close(); return
                case let .disconnected(id) where id == expected: self.close(); return
                default: break
                }
            }
        }
        backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
    }

    static func loopbackParameters() -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.acceptLocalOnly = true
        parameters.includePeerToPeer = false
        return parameters
    }

    /// Exact peer check is independent of the mandatory loopback bind.
    nonisolated static func permitsPeer(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        return host == NWEndpoint.Host("127.0.0.1")
    }

    private func accept(_ connection: NWConnection) {
        guard termination == nil, (try? lease.check()) != nil,
              let stream, client.isCurrent(stream), Self.permitsPeer(connection.endpoint), connections.count < 2 else {
            connection.cancel(); return
        }
        let id = UUID()
        connections[id] = connection
        connection.start(queue: queue)
        deadlines[id] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            self?.tasks[id]?.cancel(); connection.cancel()
        }
        tasks[id] = Task { [weak self] in
            guard let self else { connection.cancel(); return }
            defer { self.finish(id) }
            do {
                let request = try await Self.readHeader(connection)
                guard let port = self.port else { throw HLSRelayError.closed }
                let resourceID = try Self.resourceID(request, secret: self.secret, port: port)
                try self.checkOpen()
                guard let resource = self.resources[resourceID] else { throw HLSRelayError.invalidRequest }
                var data = try await self.fetcher.fetch(resource.url, kind: resource.kind)
                try Task.checkCancellation(); try self.checkOpen()
                if resource.kind == .playlist {
                    // Every reload is parsed again; never forward upstream Location or cookies.
                    guard let profile = self.profile else { throw HLSRelayError.closed }
                    data = try profile.rewrite(data, source: resource.url) { url, kind in
                        try self.register(url, kind: kind)
                    }
                }
                let mime = resource.kind == .playlist ? "application/vnd.apple.mpegurl" : resource.kind == .initialization ? "video/mp4" : resource.url.pathExtension == "ts" ? "video/mp2t" : "video/iso.segment"
                try await Self.send(connection, data: Data("HTTP/1.1 200 OK\r\nContent-Type: \(mime)\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8))
                try await Self.send(connection, data: data)
            } catch {
                // Fixed local error; never reflect HA URLs, bodies, headers, or Error descriptions.
                if !Task.isCancelled {
                    let category = (error as? HLSRelayError)?.playbackCategory ?? .network
                    self.diagnosticFailure?(category)
                    try? await Self.send(connection, data: Data("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8))
                }
            }
        }
    }

    private func checkOpen() throws {
        if let termination { throw termination }
        try lease.check()
        guard let stream, client.isCurrent(stream) else { close(); throw HLSRelayError.closed }
    }
    private func register(_ url: URL, kind: HLSRelayResourceKind) throws -> String {
        if let existing = resources.first(where: { $0.value.url == url }) { return "/\(secret)/\(existing.key)" }
        guard resources.count < HLSRelayProfile.resourceLimit else { throw HLSRelayError.capacity }
        let id = UUID().uuidString.lowercased()
        resources[id] = Resource(url: url, kind: kind)
        return "/\(secret)/\(id)"
    }
    private func finish(_ id: UUID) {
        deadlines.removeValue(forKey: id)?.cancel()
        connections.removeValue(forKey: id)?.cancel()
        tasks.removeValue(forKey: id)
    }

    nonisolated static func resourceID(_ data: Data, secret: String, port: UInt16) throws -> String {
        guard data.count <= 8192, let text = String(data: data, encoding: .utf8), text.hasSuffix("\r\n\r\n") else { throw HLSRelayError.invalidRequest }
        let lines = text.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard first.count == 3, first[0] == "GET", first[2] == "HTTP/1.1" else { throw HLSRelayError.invalidRequest }
        let path = String(first[1]).split(separator: "/", omittingEmptySubsequences: false)
        guard path.count == 3, path[0].isEmpty, path[1] == Substring(secret),
              UUID(uuidString: String(path[2])) != nil else { throw HLSRelayError.invalidRequest }
        var headers: [String: String] = [:]
        for line in lines.dropFirst().dropLast(2) {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, line.first != " ", line.first != "\t" else { throw HLSRelayError.invalidRequest }
            let key = parts[0].lowercased()
            guard headers[key] == nil else { throw HLSRelayError.invalidRequest }
            headers[key] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        guard headers["host"] == "127.0.0.1:\(port)", headers["range"] == nil,
              headers["transfer-encoding"] == nil, headers["content-length"] == nil,
              headers["authorization"] == nil, headers["cookie"] == nil else { throw HLSRelayError.invalidRequest }
        return String(path[2]).lowercased()
    }

    nonisolated private static func readHeader(_ connection: NWConnection) async throws -> Data {
        try await withTaskCancellationHandler {
            var buffer = Data()
            while buffer.count < 8192 {
                try Task.checkCancellation()
                let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 8192 - buffer.count) { content, _, complete, error in
                        if error != nil { continuation.resume(throwing: HLSRelayError.network) }
                        else if let content, !content.isEmpty { continuation.resume(returning: content) }
                        else { continuation.resume(throwing: complete ? HLSRelayError.closed : HLSRelayError.invalidRequest) }
                    }
                }
                buffer.append(chunk)
                if buffer.range(of: Data("\r\n\r\n".utf8)) != nil { return buffer }
            }
            throw HLSRelayError.tooLarge
        } onCancel: { connection.cancel() }
    }
    nonisolated private static func send(_ connection: NWConnection, data: Data) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: data, completion: .contentProcessed { error in
                    if error != nil { continuation.resume(throwing: HLSRelayError.network) }
                    else { continuation.resume() }
                })
            }
        } onCancel: { connection.cancel() }
    }
}
