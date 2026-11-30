import Foundation
import CoreGraphics
import ImageIO

nonisolated enum HACameraImageError: LocalizedError, Equatable, Sendable {
    case configuration, invalidCamera, accessDenied, notFound, connection, unavailable, invalidMedia, oversized

    var errorDescription: String? {
        switch self {
        case .configuration: "Adresse Home Assistant non disponible."
        case .invalidCamera: "Identifiant caméra non valide."
        case .accessDenied: "Accès à l’image refusé par Home Assistant."
        case .notFound: "Caméra introuvable sur Home Assistant."
        case .connection: "Connexion à la caméra impossible."
        case .unavailable: "Image caméra temporairement indisponible."
        case .invalidMedia: "Image caméra illisible ou format non pris en charge."
        case .oversized: "Image caméra trop volumineuse."
        }
    }
}

// CGImage is immutable; decoding and decompression finish on the image client's actor.
nonisolated struct HACameraSnapshot: @unchecked Sendable {
    let image: CGImage
}

actor HACameraImageClient {
    private let tokenStore: any HomeAssistantTokenStore
    private let resolver = HAEndpointResolver()
    private let session: URLSession
    private var loading = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let maximumBytes = 8 * 1_024 * 1_024

    init(tokenStore: any HomeAssistantTokenStore) {
        self.tokenStore = tokenStore
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 15
        self.session = URLSession(configuration: configuration, delegate: CameraImageRedirectPolicy(), delegateQueue: nil)
    }

    func snapshot(
        entityID: String, configuration: HAConnectionConfiguration,
        preferredEndpoint: HAEndpointKind?
    ) async throws -> HACameraSnapshot {
        let signpost = DBoardPerformance.begin("CameraSnapshot")
        defer { DBoardPerformance.end("CameraSnapshot", signpost) }
        // Serialize HTTP downloads across the card and sheet, including cancellation handover.
        await acquireDownload()
        defer { releaseDownload() }
        try Task.checkCancellation()
        guard entityID.range(of: #"\Acamera\.[a-z0-9_]+\z"#, options: .regularExpression) != nil else {
            throw HACameraImageError.invalidCamera
        }
        let validated: HAConnectionConfiguration
        do {
            validated = try HAConnectionConfiguration(
                localAddress: configuration.localURL?.absoluteString,
                remoteAddress: configuration.remoteURL?.absoluteString,
                automaticFallback: configuration.automaticFallback
            )
        } catch { throw HACameraImageError.configuration }
        let token: String
        do {
            guard let storedToken = try await tokenStore.readToken(), !storedToken.isEmpty else {
                throw HACameraImageError.accessDenied
            }
            token = storedToken
        } catch { throw HACameraImageError.accessDenied }

        var endpoints = resolver.endpoints(for: validated)
        if let index = endpoints.firstIndex(where: { $0.kind == preferredEndpoint }), index != 0 {
            endpoints.swapAt(0, index)
        }
        guard !endpoints.isEmpty else { throw HACameraImageError.configuration }
        for (index, endpoint) in endpoints.enumerated() {
            try Task.checkCancellation()
            do {
                return try await download(entityID: entityID, serverURL: endpoint.serverURL, token: token)
            } catch is CancellationError { throw CancellationError() }
            catch let error as HACameraImageError {
                // Fallback only for transport/server failures, never authentication or malformed media.
                guard index < endpoints.count - 1, error == .connection || error == .unavailable else { throw error }
            }
        }
        throw HACameraImageError.connection
    }

    private func download(entityID: String, serverURL: URL, token: String) async throws -> HACameraSnapshot {
        guard var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              let host = components.host,
              components.scheme == "https" || (components.scheme == "http" && HAConnectionConfiguration.isLocal(host: host))
        else { throw HACameraImageError.configuration }
        // Preserve a configured reverse-proxy path; the origin is always a validated HA endpoint.
        components.path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .split(separator: "/").map(String.init).joined(separator: "/")
        components.path = (components.path.isEmpty ? "" : "/" + components.path) + "/api/camera_proxy/" + entityID
        guard let url = components.url, url.host == serverURL.host,
              url.scheme == serverURL.scheme, url.port == serverURL.port else {
            throw HACameraImageError.configuration
        }
        return try await downloadImage(url: url, token: token, maximumPixelSize: 1_600)
    }

    /// Event-driven artwork loading shares camera authentication, decoding and redirect policy.
    func entityPicture(_ picture: String, configuration: HAConnectionConfiguration, preferredEndpoint: HAEndpointKind?, maximumPixelSize: Int = 192) async throws -> HACameraSnapshot {
        let signpost = DBoardPerformance.begin("ArtworkFetchDecode")
        defer { DBoardPerformance.end("ArtworkFetchDecode", signpost) }
        await acquireDownload()
        defer { releaseDownload() }
        try Task.checkCancellation()
        guard let token = try await tokenStore.readToken(), !token.isEmpty else { throw HACameraImageError.accessDenied }
        var endpoints = resolver.endpoints(for: configuration)
        if let index = endpoints.firstIndex(where: { $0.kind == preferredEndpoint }), index != 0 { endpoints.swapAt(0, index) }
        for (index, endpoint) in endpoints.enumerated() {
            guard let url = Self.entityPictureURL(picture, serverURL: endpoint.serverURL) else { continue }
            do { return try await downloadImage(url: url, token: token, maximumPixelSize: min(1_600, max(192, maximumPixelSize))) }
            catch is CancellationError { throw CancellationError() }
            catch let error as HACameraImageError {
                guard index < endpoints.count - 1, error == .connection || error == .unavailable else { throw error }
            }
        }
        throw HACameraImageError.invalidMedia
    }

    /// Authorization is never sent to an image origin outside the configured HA server.
    nonisolated static func entityPictureURL(_ picture: String, serverURL: URL) -> URL? {
        guard let source = URLComponents(string: picture), source.user == nil, source.password == nil, source.fragment == nil,
              let base = URLComponents(url: serverURL, resolvingAgainstBaseURL: false), let host = base.host,
              base.user == nil, base.password == nil, base.query == nil, base.fragment == nil,
              base.scheme == "https" || (base.scheme == "http" && HAConnectionConfiguration.isLocal(host: host)) else { return nil }
        if source.scheme != nil || source.host != nil {
            guard source.scheme == base.scheme, source.host?.lowercased() == host.lowercased(), source.port == base.port else { return nil }
            return source.url
        }
        guard !source.path.isEmpty else { return nil }
        var result = base
        result.path = base.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        result.path = (result.path.isEmpty ? "" : "/" + result.path) + "/" + source.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        result.percentEncodedQuery = source.percentEncodedQuery
        return result.url
    }

    private func downloadImage(url: URL, token: String, maximumPixelSize: Int) async throws -> HACameraSnapshot {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw HACameraImageError.invalidMedia }
            switch http.statusCode {
            case 200: break
            case 401, 403: throw HACameraImageError.accessDenied
            case 404: throw HACameraImageError.notFound
            case 500...599: throw HACameraImageError.unavailable
            default: throw HACameraImageError.invalidMedia
            }
            guard response.mimeType?.lowercased().hasPrefix("image/") == true else {
                throw HACameraImageError.invalidMedia
            }
            guard response.expectedContentLength <= Int64(maximumBytes) else { throw HACameraImageError.oversized }
            let downloadTask = bytes.task
            let data = try await withTaskCancellationHandler {
                var data = Data()
                data.reserveCapacity(Int(max(0, response.expectedContentLength)))
                for try await byte in bytes {
                    try Task.checkCancellation()
                    guard data.count < maximumBytes else { throw HACameraImageError.oversized }
                    data.append(byte)
                }
                return data
            } onCancel: {
                downloadTask.cancel()
            }
            try Task.checkCancellation()
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0 else { throw HACameraImageError.invalidMedia }
            guard width <= 24_000_000 / height else { throw HACameraImageError.oversized }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw HACameraImageError.invalidMedia
            }
            try Task.checkCancellation()
            return HACameraSnapshot(image: image)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if let error = error as? HACameraImageError { throw error }
            throw HACameraImageError.connection
        }
    }

    private func acquireDownload() async {
        if !loading { loading = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func releaseDownload() {
        if waiters.isEmpty { loading = false }
        else { waiters.removeFirst().resume() }
    }
}

private final class CameraImageRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    // Never forward the Authorization header to a redirect destination, even on the same host.
    nonisolated func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
