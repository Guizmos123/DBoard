import Foundation

nonisolated struct HAConnectionConfiguration: Codable, Equatable, Sendable {
    enum ValidationError: LocalizedError, Equatable {
        case missingEndpoint, invalidURL, invalidPort, insecureLocalURL, insecureRemoteURL

        var errorDescription: String? {
            switch self {
            case .missingEndpoint: "Saisissez au moins une adresse Home Assistant."
            case .invalidURL: "Une adresse de serveur n’est pas valide."
            case .invalidPort: "Le port doit être compris entre 1 et 65535."
            case .insecureLocalURL: "HTTP local est réservé à localhost, .local et aux adresses privées."
            case .insecureRemoteURL: "L’adresse distante doit utiliser HTTPS."
            }
        }
    }

    let localURL: URL?
    let remoteURL: URL?
    var automaticFallback: Bool

    init(localAddress: String?, remoteAddress: String?, automaticFallback: Bool = true) throws {
        let local = Self.nonEmpty(localAddress)
        let remote = Self.nonEmpty(remoteAddress)
        guard local != nil || remote != nil else { throw ValidationError.missingEndpoint }
        localURL = try local.map { try Self.normalizedURL($0, kind: .local) }
        remoteURL = try remote.map { try Self.normalizedURL($0, kind: .remote) }
        self.automaticFallback = automaticFallback
    }

    /// Compatibilité avec le modèle A02-A à adresse unique.
    init(serverAddress: String) throws {
        let url = try Self.normalizedURL(serverAddress, kind: .legacy)
        if url.scheme == "http" || Self.isLocal(host: url.host ?? "") {
            localURL = url
            remoteURL = nil
        } else {
            localURL = nil
            remoteURL = url
        }
        automaticFallback = true
    }

    var serverURL: URL { localURL ?? remoteURL! }
    var webSocketURL: URL { Self.webSocketURL(from: serverURL) }

    static func webSocketURL(from url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        components.path = "/api/websocket"
        components.query = nil
        components.fragment = nil
        return components.url!
    }

    private enum EndpointKind { case local, remote, legacy }

    private static func normalizedURL(_ address: String, kind: EndpointKind) throws -> URL {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { throw ValidationError.invalidURL }
        if let port = components.port, !(1...65_535).contains(port) { throw ValidationError.invalidPort }
        if kind == .remote, scheme != "https" { throw ValidationError.insecureRemoteURL }
        if scheme == "http", !isLocal(host: host) { throw ValidationError.insecureLocalURL }
        components.scheme = scheme
        let path = components.path.split(separator: "/", omittingEmptySubsequences: true)
        components.path = path.isEmpty ? "" : "/" + path.joined(separator: "/")
        guard let url = components.url else { throw ValidationError.invalidURL }
        return url
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func isLocal(host: String) -> Bool {
        let value = host.lowercased()
        if value == "localhost" || value == "::1" || value.hasSuffix(".local") { return true }
        let parts = value.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else {
            return value.hasPrefix("fe80:")
        }
        return parts[0] == 10
            || (parts[0] == 172 && (16...31).contains(parts[1]))
            || (parts[0] == 192 && parts[1] == 168)
            || parts[0] == 127
    }
}
