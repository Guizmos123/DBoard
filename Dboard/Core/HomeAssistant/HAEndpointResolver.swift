import Foundation

enum HAEndpointKind: String, Codable, Equatable, Sendable {
    case local, remote
    var displayName: String { self == .local ? "Local" : "Distant" }
}

struct HAResolvedEndpoint: Equatable, Sendable {
    let kind: HAEndpointKind
    let serverURL: URL
    var webSocketURL: URL { HAConnectionConfiguration.webSocketURL(from: serverURL) }
}

nonisolated struct HAEndpointResolver: Sendable {
    func endpoints(for configuration: HAConnectionConfiguration) -> [HAResolvedEndpoint] {
        var result: [HAResolvedEndpoint] = []
        if let url = configuration.localURL { result.append(.init(kind: .local, serverURL: url)) }
        if let url = configuration.remoteURL, configuration.automaticFallback || result.isEmpty {
            result.append(.init(kind: .remote, serverURL: url))
        }
        return result
    }
}
