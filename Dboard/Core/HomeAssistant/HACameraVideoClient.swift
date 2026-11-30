import Foundation

nonisolated struct HACameraVideoCapabilities: Equatable, Sendable {
    let entityID: String
    /// Preserve future formats without mistaking them for supported playback engines.
    let formats: Set<String>
    var supportsHLS: Bool { formats.contains("hls") }
    var supportsWebRTC: Bool { formats.contains("web_rtc") }
    var otherFormats: Set<String> { formats.subtracting(["hls", "web_rtc"]) }
    var hasVideo: Bool { !formats.isEmpty }
}

nonisolated enum HACameraVideoError: LocalizedError, Equatable, Sendable {
    case invalidCamera, missingCamera, unavailable, notSynchronized, disconnected
    case configuration, timeout, rejected, invalidResponse, hlsUnsupported, unsafeURL, obsoleteResponse, transport

    var errorDescription: String? {
        switch self {
        case .invalidCamera: "Identifiant caméra non valide."
        case .missingCamera: "Caméra absente de Home Assistant."
        case .unavailable: "Caméra indisponible ou état inconnu."
        case .notSynchronized: "Synchronisation Home Assistant nécessaire."
        case .disconnected: "Home Assistant déconnecté."
        case .configuration: "Adresse Home Assistant active non disponible."
        case .timeout: "La demande vidéo a expiré."
        case .rejected: "Demande vidéo refusée par Home Assistant."
        case .invalidResponse: "Réponse vidéo Home Assistant non valide."
        case .hlsUnsupported: "Cette caméra ne propose pas de flux HLS."
        case .unsafeURL: "La destination du flux vidéo n’est pas autorisée."
        case .obsoleteResponse: "La session ou la demande vidéo a changé."
        case .transport: "La demande vidéo n’a pas pu aboutir."
        }
    }
}

nonisolated struct HACameraVideoDiscovery: Identifiable, Sendable {
    let entityID: String
    let name: String
    let result: Result<HACameraVideoCapabilities, HACameraVideoError>
    var id: String { entityID }
}

/// Memory-only capability URL, not Codable. Never log playbackURL or its components.
/// Session validity does not imply a guaranteed server-side expiration time.
nonisolated struct HACameraHLSStream: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let entityID: String
    let sessionID: UUID
    fileprivate let configuration: HAConnectionConfiguration
    fileprivate let endpoint: URL
    private let sensitiveURL: URL

    /// Explicit handoff to a future player. Do not persist or include in diagnostics.
    var playbackURL: URL { sensitiveURL }
    var description: String { "HACameraHLSStream(<redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["stream": "<redacted>"]) }

    fileprivate init(entityID: String, context: HACameraVideoClient.Context, url: URL) {
        self.entityID = entityID
        sessionID = context.session
        configuration = context.configuration
        endpoint = context.endpoint
        sensitiveURL = url
    }
}

/// No startup work, cache, polling, credentials, media downloads or additional HA socket.
/// Cancelling the caller's Task uses the existing router's cancellation contract.
@MainActor
final class HACameraVideoClient {
    nonisolated fileprivate struct Context: Equatable, Sendable {
        let session: UUID
        let configuration: HAConnectionConfiguration
        let endpoint: URL
    }
    private let connection: any HAEntityCommanding
    private let entities: HAEntityStore
    private let configuration: @MainActor () -> HAConnectionConfiguration?
    private let activeEndpoint: @MainActor () -> HAEndpointKind?
    private var requests: [String: UUID] = [:]

    init(
        connection: any HAEntityCommanding, entities: HAEntityStore,
        configuration: @escaping @MainActor () -> HAConnectionConfiguration?,
        activeEndpoint: @escaping @MainActor () -> HAEndpointKind?
    ) {
        self.connection = connection
        self.entities = entities
        self.configuration = configuration
        self.activeEndpoint = activeEndpoint
    }

    convenience init(connection: HomeAssistantClientModel, entities: HAEntityStore, configurationStore: HAConfigurationStore) {
        self.init(connection: connection, entities: entities,
                  configuration: { configurationStore.configuration }, activeEndpoint: { connection.activeEndpoint })
    }

    /// Discovery only. Includes disabled associations as configured, deduplicated by entity ID.
    /// Serial requests keep this explicit batch lightweight and never start camera streams.
    func capabilities(for associations: [HomeCameraAssociation]) async throws -> [HACameraVideoDiscovery] {
        let session = connection.activeSessionID
        let initialConfiguration = configuration()
        let initialEndpoint = activeEndpoint()
        var seen = Set<String>()
        var discoveries: [HACameraVideoDiscovery] = []
        for association in associations where seen.insert(association.cameraEntityID).inserted {
            try Task.checkCancellation()
            let result: Result<HACameraVideoCapabilities, HACameraVideoError>
            do { result = .success(try await capabilities(entityID: association.cameraEntityID)) }
            catch is CancellationError { throw CancellationError() }
            catch { result = .failure((error as? HACameraVideoError) ?? .transport) }
            try Task.checkCancellation()
            guard connection.activeSessionID == session, configuration() == initialConfiguration,
                  activeEndpoint() == initialEndpoint else { throw HACameraVideoError.obsoleteResponse }
            discoveries.append(HACameraVideoDiscovery(entityID: association.cameraEntityID, name: association.name, result: result))
        }
        return discoveries
    }

    /// For the same camera, a newer request supersedes a pending discovery or negotiation.
    func capabilities(entityID: String) async throws -> HACameraVideoCapabilities {
        let context = try prepare(entityID)
        let ticket = UUID()
        requests[entityID] = ticket
        defer { finish(entityID, ticket: ticket) }
        return try await fetchCapabilities(entityID, context: context, ticket: ticket)
    }

    /// Only this explicit call starts a stream on HA. No automatic retries or protocol fallback.
    /// Cancellation rejects late results; HA may still finish an already-sent startup request.
    func hlsStream(entityID: String) async throws -> HACameraHLSStream {
        let context = try prepare(entityID)
        let ticket = UUID()
        requests[entityID] = ticket
        defer { finish(entityID, ticket: ticket) }
        let capabilities = try await fetchCapabilities(entityID, context: context, ticket: ticket)
        guard capabilities.supportsHLS else { throw HACameraVideoError.hlsUnsupported }
        let response = try await command("camera/stream", payload: [
            "entity_id": .string(entityID), "format": .string("hls")
        ])
        try validate(entityID, context: context, ticket: ticket)
        guard let rawURL = response.result?.objectValue?["url"]?.stringValue else {
            throw HACameraVideoError.invalidResponse
        }
        let url = try Self.validatedStreamURL(rawURL, endpoint: context.endpoint)
        return HACameraHLSStream(entityID: entityID, context: context, url: url)
    }

    /// Call before handing an existing descriptor to a player after foreground/reconnection.
    /// It cannot detect server-side URL expiry; renegotiate on expiry without reusing old URLs.
    func isCurrent(_ stream: HACameraHLSStream) -> Bool {
        guard let context = try? prepare(stream.entityID) else { return false }
        return context.session == stream.sessionID && context.configuration == stream.configuration
            && context.endpoint == stream.endpoint
    }

    private func fetchCapabilities(_ entityID: String, context: Context, ticket: UUID) async throws -> HACameraVideoCapabilities {
        let response = try await command("camera/capabilities", payload: ["entity_id": .string(entityID)])
        try validate(entityID, context: context, ticket: ticket)
        guard let formats = response.result?.objectValue?["frontend_stream_types"]?.arrayValue else {
            throw HACameraVideoError.invalidResponse
        }
        let strings = formats.compactMap(\.stringValue)
        guard strings.count == formats.count, strings.allSatisfy({ !$0.isEmpty }) else {
            throw HACameraVideoError.invalidResponse
        }
        return HACameraVideoCapabilities(entityID: entityID, formats: Set(strings))
    }

    private func prepare(_ entityID: String) throws -> Context {
        try Task.checkCancellation()
        guard entityID.range(of: #"\Acamera\.[a-z0-9_]+\z"#, options: .regularExpression) != nil else {
            throw HACameraVideoError.invalidCamera
        }
        guard let session = connection.activeSessionID else { throw HACameraVideoError.disconnected }
        guard entities.syncState == .synchronized else { throw HACameraVideoError.notSynchronized }
        guard let entity = entities.entity(id: entityID) else { throw HACameraVideoError.missingCamera }
        guard entity.availability == .available else { throw HACameraVideoError.unavailable }
        guard let stored = configuration(), let kind = activeEndpoint(),
              let validated = try? HAConnectionConfiguration(
                localAddress: stored.localURL?.absoluteString, remoteAddress: stored.remoteURL?.absoluteString,
                automaticFallback: stored.automaticFallback
              ), let endpoint = (kind == .local ? validated.localURL : validated.remoteURL) else {
            throw HACameraVideoError.configuration
        }
        return Context(session: session, configuration: validated, endpoint: endpoint)
    }

    private func validate(_ entityID: String, context: Context, ticket: UUID) throws {
        try Task.checkCancellation()
        guard requests[entityID] == ticket, connection.activeSessionID == context.session else {
            throw HACameraVideoError.obsoleteResponse
        }
        guard try prepare(entityID) == context else { throw HACameraVideoError.obsoleteResponse }
    }

    private func finish(_ entityID: String, ticket: UUID) {
        if requests[entityID] == ticket { requests.removeValue(forKey: entityID) }
    }

    private func command(_ type: String, payload: [String: JSONValue]) async throws -> HACommandResponse {
        try Task.checkCancellation()
        do {
            let response = try await connection.sendCommand(type: type, payload: payload, timeout: .seconds(15))
            try Task.checkCancellation()
            guard response.success else { throw HACameraVideoError.rejected }
            return response
        } catch is CancellationError { throw CancellationError() }
        catch let error as HACameraVideoError { throw error }
        catch let error as HARouterError {
            // HA messages may contain signed URLs: do not retain or forward raw diagnostics.
            switch error {
            case .cancelled: throw CancellationError()
            case .noSession, .disconnected: throw HACameraVideoError.disconnected
            case .timeout: throw HACameraVideoError.timeout
            case .rejected: throw HACameraVideoError.rejected
            }
        } catch { throw HACameraVideoError.transport }
    }

    /// Validates only the returned entry URL, not future redirects or playlist resources.
    /// AVPlayer does not use HACameraImageClient's URLSession redirect policy. The player
    /// cycle must separately handle redirects, segment origins and reverse-proxy auth.
    nonisolated static func validatedStreamURL(_ value: String, endpoint: URL) throws -> URL {
        guard !value.isEmpty, !value.hasPrefix("//"), !value.contains("\\"),
              !value.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              let base = URLComponents(url: endpoint, resolvingAgainstBaseURL: false),
              base.user == nil, base.password == nil, base.query == nil, base.fragment == nil,
              let baseScheme = base.scheme?.lowercased(), let baseHost = base.host?.lowercased(),
              baseScheme == "https" || (baseScheme == "http" && HAConnectionConfiguration.isLocal(host: baseHost)),
              let baseURL = URL(string: endpoint.absoluteString.hasSuffix("/") ? endpoint.absoluteString : endpoint.absoluteString + "/"),
              let url = URL(string: value, relativeTo: baseURL)?.absoluteURL,
              let candidate = URLComponents(url: url, resolvingAgainstBaseURL: false),
              candidate.user == nil, candidate.password == nil, candidate.fragment == nil,
              candidate.scheme?.lowercased() == baseScheme, candidate.host?.lowercased() == baseHost,
              (candidate.port ?? (baseScheme == "https" ? 443 : 80)) == (base.port ?? (baseScheme == "https" ? 443 : 80)),
              !candidate.path.isEmpty else { throw HACameraVideoError.unsafeURL }
        // Standard URL resolution preserves the HA-returned path and query; never synthesize
        // /api/hls or a token. A root-relative path stays root-relative, even behind a proxy.
        return url
    }
}
