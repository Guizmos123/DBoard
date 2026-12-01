import SwiftUI

/// Presentation-only views: they never negotiate, create a player, or own a relay.
struct HomeCameraSheetVideo: View {
    let entityID: String?
    let playback: HomeCameraPlaybackSession
    var aspectRatio: CGFloat = 16.0 / 9.0

    var body: some View {
        ZStack {
            HomeCameraImageView(entityID: entityID, isActive: !playback.fullScreenOwnsRendering && playback.coordinator?.state != .playing,
                contentMode: .fit, showsBackground: false)
            if let coordinator = playback.coordinator {
                NativeHLSVideoView(coordinator: coordinator, request: nil, isVisible: true,
                    aspectRatio: aspectRatio, fillsFrame: false, managesPlayback: false,
                    rendersVideo: !playback.fullScreenOwnsRendering, showsStatus: false, transparentBackground: true)
                    .opacity(coordinator.state == .playing ? 1 : 0)
                    .allowsHitTesting(false)
            }
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .overlay(alignment: .topTrailing) {
            if let coordinator = playback.coordinator, coordinator.state == .playing, coordinator.player != nil {
                Button {
                    playback.presentFullScreen()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Afficher la vidéo en plein écran paysage")
                .padding(8)
            }
        }
        .fullScreenCover(isPresented: Binding(get: { playback.fullScreenPresented }, set: { playback.fullScreenPresented = $0 }), onDismiss: {
            playback.releaseFullScreen()
        }) {
            HomeCameraFullScreenVideo(entityID: entityID, playback: playback)
        }
    }
}

private struct HomeCameraFullScreenVideo: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var orientationDenied = false
    let entityID: String?
    let playback: HomeCameraPlaybackSession

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if let coordinator = playback.coordinator {
                    NativeHLSVideoView(coordinator: coordinator, request: nil, isVisible: true,
                        aspectRatio: max(geometry.size.width / max(geometry.size.height, 1), 0.1),
                        fillsFrame: false, managesPlayback: false, showsStatus: true, transparentBackground: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fermer le plein écran")
            .padding(16)
        }
        .overlay(alignment: .bottom) {
            if orientationDenied {
                Text("Paysage indisponible · tournez l’iPhone")
                    .font(.caption).multilineTextAlignment(.center).padding(12)
            }
        }
        .background { CameraLandscapeOrientationBridge { orientationDenied = true }.frame(width: 0, height: 0) }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .interactiveDismissDisabled(false)
        .accessibilityAction(.escape) { dismiss() }
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { playback.ensurePlaying(entityID) }
            else { playback.stopForBackground() }
        }
    }
}
