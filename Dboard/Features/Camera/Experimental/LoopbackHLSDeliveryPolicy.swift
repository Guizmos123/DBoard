import Foundation

/// Explicit experimental opt-in for the Accueil card only. Default policy stays blocked.
@MainActor
final class LoopbackHLSDeliveryPolicy: HLSPlaybackDeliveryPolicy {
    private let client: HACameraVideoClient
    private let connection: any HAEntityCommanding
    init(client: HACameraVideoClient, connection: any HAEntityCommanding) {
        self.client = client; self.connection = connection
    }
    func open(_ stream: HACameraHLSStream) async throws -> any HLSPlaybackDeliverySession {
        try await ExperimentalHLSRelay.open(stream: stream, client: client, connection: connection)
    }
}

extension ExperimentalHLSRelay: HLSPlaybackDeliverySession {
    func observeFailure(_ handler: @escaping @MainActor @Sendable (HLSPlaybackErrorCategory) -> Void) {
        diagnosticFailure = handler
    }
}
