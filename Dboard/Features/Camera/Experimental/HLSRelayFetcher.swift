import Foundation

/// No credential store or auth headers; the negotiated URL carries HA's stream capability.
actor HLSRelayFetcher {
    private let session: URLSession
    init(configuration: URLSessionConfiguration = .ephemeral) {
        let config = configuration
        config.urlCache = nil; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 10; config.timeoutIntervalForResource = 15
        session = URLSession(configuration: config, delegate: HLSRelayRedirectDenial(), delegateQueue: nil)
    }
    func fetch(_ url: URL, kind: HLSRelayResourceKind) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw HLSRelayError.upstream }
            try Self.validateStatus(http.statusCode)
            let mime = response.mimeType?.lowercased() ?? ""
            let types = kind == .playlist
                ? ["application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl"]
                : ["video/mp4", "video/iso.segment", "video/mp2t", "application/octet-stream"]
            guard types.contains(mime) else { throw HLSRelayError.unsupported }
            let limit = kind == .playlist ? HLSRelayProfile.playlistLimit : HLSRelayProfile.mediaLimit
            try Self.validateSize(response.expectedContentLength, kind: kind)
            let download = bytes.task
            return try await withTaskCancellationHandler {
                var data = Data()
                for try await byte in bytes {
                    try Task.checkCancellation()
                    guard data.count < limit else { throw HLSRelayError.tooLarge }
                    data.append(byte)
                }
                return data
            } onCancel: { download.cancel() }
        } catch is CancellationError { throw CancellationError() }
        catch let error as HLSRelayError { throw error }
        catch { if Task.isCancelled { throw CancellationError() }; throw HLSRelayError.upstream }
    }
    func close() { session.invalidateAndCancel() }
    nonisolated static func validateSize(_ count: Int64, kind: HLSRelayResourceKind) throws {
        let limit = kind == .playlist ? HLSRelayProfile.playlistLimit : HLSRelayProfile.mediaLimit
        guard count <= Int64(limit) else { throw HLSRelayError.tooLarge }
    }
    nonisolated static func validateStatus(_ status: Int) throws {
        // Never forward Location, authentication challenges, upstream bodies or diagnostics.
        guard status == 200 else { throw HLSRelayError.upstream }
    }
}

final class HLSRelayRedirectDenial: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}
