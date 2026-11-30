import Foundation
import Observation

/// One owner survives card -> sheet -> fullscreen transitions. No networking in init.
@MainActor
@Observable
final class HomeCameraPlaybackSession {
    private(set) var coordinator: HLSPlaybackCoordinator?
    var sheetPresented = false
    var fullScreenPresented = false
    private(set) var fullScreenOwnsRendering = false
    var cardActive = false
    var hasPresentation: Bool { sheetPresented || fullScreenOwnsRendering }
    private var container: AppContainer?
    private var requestedCamera: String?
    private var requestedSession: UUID?

    func configure(_ container: AppContainer) {
        guard coordinator == nil else { return }
        self.container = container
        let client = HACameraVideoClient(connection: container.homeAssistantClient,
            entities: container.entityStore, configurationStore: container.configurationStore)
        coordinator = HLSPlaybackCoordinator(client: client, connection: container.homeAssistantClient,
            delivery: LoopbackHLSDeliveryPolicy(client: client, connection: container.homeAssistantClient))
    }
    func ensurePlaying(_ cameraID: String?, retryFailure: Bool = false) {
        guard let container, let coordinator, let cameraID,
              container.entityStore.syncState == .synchronized,
              container.homeAssistantClient.state == .connected,
              container.entityStore.entity(id: cameraID)?.availability == .available,
              let session = container.homeAssistantClient.activeSessionID else { return }
        let failed: Bool
        if case .failed = coordinator.state { failed = true } else { failed = false }
        guard requestedCamera != cameraID || requestedSession != session || coordinator.state == .stopped || (retryFailure && failed) else { return }
        requestedCamera = cameraID; requestedSession = session
        coordinator.start(cameraID: cameraID)
    }
    func releaseCard() {
        cardActive = false
        if !hasPresentation { coordinator?.stop() }
    }
    func releaseSheet() {
        sheetPresented = false
        if !fullScreenOwnsRendering && !cardActive { coordinator?.stop() }
    }
    func presentFullScreen() {
        guard coordinator?.state == .playing, coordinator?.player != nil else { return }
        fullScreenOwnsRendering = true
        fullScreenPresented = true
    }
    func releaseFullScreen() {
        fullScreenPresented = false
        fullScreenOwnsRendering = false
        if !sheetPresented && !cardActive { coordinator?.stop() }
    }
    func stopForBackground() { coordinator?.stop() }
}
