import SwiftUI

/// Experimental HLS host for the existing Accueil image area. The sheet stays snapshot-only.
struct HomeHLSCameraView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.scenePhase) private var scenePhase
    let entityID: String?
    let isActive: Bool
    let playback: HomeCameraPlaybackSession
    private var coordinator: HLSPlaybackCoordinator? { playback.coordinator }
    @State private var viewportVisible = false
    @State private var attempted: Activation?

    private struct Activation: Equatable {
        let cameraID: String?
        let session: UUID?
        let enabled: Bool
        let presentationActive: Bool
    }
    private var activation: Activation {
        Activation(cameraID: entityID, session: container.homeAssistantClient.activeSessionID,
            enabled: isActive && viewportVisible && scenePhase == .active
                && container.homeAssistantClient.state == .connected
                && container.entityStore.syncState == .synchronized
                && entityID.flatMap { container.entityStore.entity(id: $0)?.availability } == .available,
            presentationActive: playback.hasPresentation)
    }
    private var playing: Bool { coordinator?.state == .playing }

    var body: some View {
        ZStack {
            HomeCameraImageView(entityID: entityID, isActive: isActive && viewportVisible && !playing)
            if let coordinator {
                NativeHLSVideoView(coordinator: coordinator, request: nil, isVisible: activation.enabled,
                    aspectRatio: 16.0 / 9.0, managesPlayback: false, rendersVideo: !playback.hasPresentation, showsStatus: false, transparentBackground: true)
                    .opacity(playing ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .overlay(alignment: .bottomTrailing) {
            VStack(alignment: .leading, spacing: 3) {
                Text(statusText)
                    .font(.caption2.bold())
                    .foregroundStyle(playing ? Color.green : coordinator?.errorCategory != nil ? Color.orange : Color.primary)
                Text("Étape : " + (coordinator?.failedAt ?? coordinator?.diagnosticStep ?? .stopped).rawValue)
                if let duration = coordinator?.startupSeconds {
                    let lowerBound = coordinator?.startupComplete == false && coordinator?.state != .stopped && coordinator?.errorCategory == nil
                    Text("Démarrage : \(lowerBound ? "≥ " : "")\(duration.formatted(.number.precision(.fractionLength(1)))) s")
                } else if coordinator?.state == .negotiating {
                    Text("Démarrage : en cours")
                }
                if let seconds = coordinator?.playbackSeconds {
                    Text("Temps média : \(seconds.formatted(.number.precision(.fractionLength(1)))) s")
                }
                if let category = coordinator?.errorCategory {
                    Text("Catégorie : " + category.rawValue)
                    Text("Image : SNAPSHOT")
                }
            }
            .font(.caption2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(.regularMaterial, in: .rect(cornerRadius: 10))
            .padding(8)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Diagnostic vidéo")
            .accessibilityValue(diagnosticAccessibilityValue)
            .allowsHitTesting(false)
        }
        .onAppear {
            playback.configure(container)
            updateRequest()
        }
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            viewportVisible = visible
            updateRequest()
        }
        .onChange(of: activation) { _, _ in updateRequest() }
        .onDisappear {
            viewportVisible = false
            playback.releaseCard()
            if !playback.hasPresentation { attempted = nil }
        }
    }

    private var statusText: String {
        switch coordinator?.state {
        case .playing: "LIVE · HLS"
        case .negotiating: "Connexion…"
        case .loading: "Chargement vidéo…"
        case .failed: "ERREUR"
        default: "SNAPSHOT"
        }
    }
    private var diagnosticAccessibilityValue: String {
        var values = [statusText, (coordinator?.failedAt ?? coordinator?.diagnosticStep ?? .stopped).rawValue]
        if let duration = coordinator?.startupSeconds { values.append("Démarrage au dernier signal : \(duration.formatted(.number.precision(.fractionLength(1)))) secondes") }
        if let seconds = coordinator?.playbackSeconds { values.append("Temps média : \(seconds.formatted(.number.precision(.fractionLength(1)))) secondes") }
        if let category = coordinator?.errorCategory { values.append(category.rawValue); values.append("Image de secours SNAPSHOT") }
        return values.joined(separator: ", ")
    }

    private func updateRequest() {
        let key = activation
        playback.cardActive = key.enabled
        if playback.hasPresentation { return }
        guard key.enabled, let id = key.cameraID else {
            coordinator?.stop(); attempted = nil
            return
        }
        guard coordinator != nil, attempted != key || coordinator?.state == .stopped else { return }
        attempted = key
        playback.ensurePlaying(id)
    }
}
