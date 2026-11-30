import AVFoundation
import SwiftUI
import UIKit

nonisolated struct HLSPlaybackRequest: Identifiable, Equatable, Sendable {
    let id: UUID
    let cameraID: String
    init(cameraID: String, id: UUID = UUID()) { self.cameraID = cameraID; self.id = id }
}

/// The host must provide an explicit request and true viewport visibility. Appearance
/// alone never starts a camera. After a stop/background transition, use a NEW request ID.
struct NativeHLSVideoView: View {
    @Environment(\.scenePhase) private var scenePhase
    let coordinator: HLSPlaybackCoordinator
    let request: HLSPlaybackRequest?
    let isVisible: Bool
    var aspectRatio: CGFloat = 4.0 / 3.0
    var fillsFrame = true
    var placeholder: Image?
    var managesPlayback = true
    var rendersVideo = true
    var showsStatus = true
    var transparentBackground = false
    @State private var lastAttemptedRequest: UUID?

    var body: some View {
        ZStack {
            (transparentBackground ? Color.clear : Color.primary.opacity(0.06))
            if let placeholder, coordinator.state != .playing {
                placeholder.resizable().scaledToFill().clipped()
                    .accessibilityHidden(true)
            }
            if rendersVideo, let player = coordinator.player {
                HLSPlayerSurface(player: player, renderID: coordinator.renderID, fillsFrame: fillsFrame) { renderID in
                    coordinator.firstFrameDisplayed(renderID: renderID)
                }
                .opacity(coordinator.state == .playing ? 1 : 0)
                .accessibilityHidden(true)
            }
            if showsStatus && coordinator.state != .playing {
                VStack(spacing: 8) {
                    if coordinator.state == .negotiating || coordinator.state == .loading {
                        ProgressView()
                    } else {
                        Image(systemName: failure == nil ? "video" : "video.slash")
                            .font(.title2).accessibilityHidden(true)
                    }
                    Text(statusText).font(.caption).multilineTextAlignment(.center)
                }
                .padding(12)
                .foregroundStyle(.primary)
                .background(.regularMaterial, in: .rect(cornerRadius: 12))
                .padding(8)
            }
        }
        .aspectRatio(aspectRatio.isFinite && aspectRatio > 0 ? aspectRatio : 4.0 / 3.0, contentMode: .fit)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Vidéo caméra")
        .accessibilityValue(statusText)
        .onAppear { updateRequest() }
        .onChange(of: request) { _, _ in updateRequest() }
        .onChange(of: isVisible) { _, _ in updateRequest() }
        .onChange(of: scenePhase) { _, _ in updateRequest() }
        .onDisappear { if managesPlayback { coordinator.stop() } }
    }

    private var failure: HLSPlaybackFailure? {
        if case let .failed(error) = coordinator.state { error } else { nil }
    }
    private var statusText: String {
        switch coordinator.state {
        case .stopped: "Vidéo arrêtée"
        case .negotiating: "Connexion à la caméra…"
        case .loading: "Chargement de la vidéo…"
        case .playing: "Vidéo en direct"
        case let .failed(error): error.errorDescription ?? "Vidéo indisponible"
        }
    }
    private func updateRequest() {
        guard managesPlayback else { return }
        guard isVisible, scenePhase == .active, let request else { coordinator.stop(); return }
        guard lastAttemptedRequest != request.id else { return }
        lastAttemptedRequest = request.id
        coordinator.start(cameraID: request.cameraID)
    }
}

private struct HLSPlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let renderID: UUID
    let fillsFrame: Bool
    let onFirstFrame: @MainActor @Sendable (UUID) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> PlayerView { PlayerView() }
    func updateUIView(_ view: PlayerView, context: Context) {
        view.playerLayer.videoGravity = fillsFrame ? .resizeAspectFill : .resizeAspect
        view.playerLayer.player = player
        context.coordinator.observe(view.playerLayer, renderID: renderID, onFirstFrame: onFirstFrame)
    }
    static func dismantleUIView(_ view: PlayerView, coordinator: Coordinator) {
        coordinator.reset()
        view.playerLayer.player = nil
    }

    @MainActor final class Coordinator {
        private var observation: NSKeyValueObservation?
        private var renderID: UUID?
        func observe(_ layer: AVPlayerLayer, renderID: UUID, onFirstFrame: @escaping @MainActor @Sendable (UUID) -> Void) {
            guard self.renderID != renderID else { return }
            reset(); self.renderID = renderID
            observation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                guard layer.isReadyForDisplay else { return }
                Task { @MainActor in
                    guard self?.renderID == renderID else { return }
                    // First frame ready for display, not proof of delivery to the physical screen.
                    onFirstFrame(renderID)
                }
            }
        }
        func reset() { observation?.invalidate(); observation = nil; renderID = nil }
    }

    @MainActor final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
