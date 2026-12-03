import SwiftUI

struct AppleTVMediaSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppContainer.self) private var container
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dashboardAmbience) private var dashboardAmbience
    @State private var executing = false
    @State private var feedback: String?
    @State private var artwork: HACameraSnapshot?
    @State private var loadedArtwork: ArtworkRequest?
    @State private var isSeeking = false
    @State private var draftPosition = 0.0
    @State private var selectedDetent: PresentationDetent

    init(opensExpanded: Bool = false) {
        _selectedDetent = State(initialValue: opensExpanded ? .large : .medium)
    }

    private var selectedEntityID: String { container.homeOverviewPreferences.preferences.mediaPlayerEntityID }
    private var media: HAAppleTVSnapshot { .init(entity: container.entityStore.entity(id: selectedEntityID), selectedEntityID: selectedEntityID) }
    private var artworkSource: HAAppleTVSnapshot {
        let id = container.homeOverviewPreferences.preferences.artworkMediaPlayerEntityID
        return .init(entity: container.entityStore.entity(id: id), selectedEntityID: id)
    }
    private var motion: Bool { container.homeOverviewPreferences.preferences.contextualAnimations && container.themeManager.allowsMotion(systemReduceMotion: reduceMotion) }
    private var connected: Bool { scenePhase == .active && container.homeAssistantClient.state == .connected && container.entityStore.syncState == .synchronized }
    private var busy: Bool { executing || container.commandClient.isInProgress(entityID: selectedEntityID) }
    private struct ArtworkRequest: Equatable {
        let entityID: String
        let picture: String?
        let title: String
        let configuration: HAConnectionConfiguration?
        let endpoint: HAEndpointKind?
        let active: Bool
    }
    private var request: ArtworkRequest {
        .init(entityID: artworkSource.selectedEntityID, picture: media.artworkPicture(from: artworkSource), title: media.artworkIdentity(from: artworkSource) ?? "", configuration: container.configurationStore.configuration,
              endpoint: container.homeAssistantClient.activeEndpoint, active: connected)
    }

    private var currentArtwork: HACameraSnapshot? {
        guard request.picture != nil, loadedArtwork?.entityID == request.entityID,
              loadedArtwork?.picture == request.picture, loadedArtwork?.title == request.title,
              loadedArtwork?.configuration == request.configuration,
              loadedArtwork?.endpoint == request.endpoint else { return nil }
        return artwork
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ScrollView {
                VStack(spacing: 0) {
                    cover
                    VStack(spacing: 26) {
                        VStack(spacing: 6) {
                            Text(media.sheetTitle).font(.title2.weight(.semibold))
                                .contentTransition(.interpolate)
                            Text(media.sheetSubtitle).font(.subheadline).foregroundStyle(.secondary)
                                .contentTransition(.interpolate)
                        }
                        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                        progress
                        transportControls
                        if let command = media.powerCommand {
                            Button { perform(command) } label: {
                                Label(media.isOff ? "Allumer" : "Mettre en veille", systemImage: "power")
                                    .font(.subheadline.weight(.medium)).padding(.horizontal, 8).frame(minHeight: 44)
                            }
                            .buttonStyle(.glass).buttonBorderShape(.capsule)
                            .disabled(!connected || busy)
                        }
                        if let feedback {
                            Text(feedback).font(.caption).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center).accessibilityLabel(feedback)
                        }
                    }
                    .padding(.horizontal, 28).padding(.top, 26).padding(.bottom, 32)
                    .frame(maxWidth: 600).frame(maxWidth: .infinity)
                }
                .background { cinematicBackground }
            }
            .ignoresSafeArea(.container, edges: .top)
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.medium))
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .contentShape(.rect)
            }
                .accessibilityLabel("Fermer")
                .buttonStyle(.plain)
                .padding(.top, 8)
                .padding(.trailing, 12)
        }
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .animation(motion ? .easeInOut(duration: 0.3) : nil, value: media.sheetTitle)
        .animation(motion ? .easeInOut(duration: 0.3) : nil, value: media.sheetSubtitle)
        .onChange(of: media.sheetTitle) { _, _ in isSeeking = false; feedback = nil }
        .onChange(of: media.duration) { _, _ in isSeeking = false }
        .onChange(of: media.isAvailable) { _, available in if !available { isSeeking = false } }
        .onChange(of: connected) { _, active in if !active { isSeeking = false } }
        .onChange(of: request) { _, _ in
            artwork = nil
            loadedArtwork = nil
        }
        .onChange(of: selectedEntityID) { _, _ in isSeeking = false; feedback = nil }
        .task(id: request) {
            DBoardPerformance.tabTask(.home)
            let current = request
            guard current.active, let picture = current.picture, let configuration = current.configuration else { return }
            // A sheet loads a larger rendition once per artwork/media change, never per position update.
            if let previous = loadedArtwork, previous.entityID == current.entityID, previous.picture == current.picture, previous.title == current.title,
               previous.configuration == current.configuration, previous.endpoint == current.endpoint { return }
            do {
                let image = try await container.cameraImageClient.entityPicture(picture, configuration: configuration,
                    preferredEndpoint: current.endpoint, maximumPixelSize: 960)
                try Task.checkCancellation()
                guard current == request else { return }
                withAnimation(motion ? .easeInOut(duration: 0.3) : nil) {
                    artwork = image
                    loadedArtwork = current
                }
            } catch {
                if !Task.isCancelled { artwork = nil; loadedArtwork = nil }
            }
        }
    }

    private var cinematicBackground: some View {
        GeometryReader { geometry in
            if !reduceTransparency, let image = currentArtwork {
                let posterHeight = geometry.size.width * CGFloat(image.image.height) / CGFloat(max(1, image.image.width))
                let totalHeight = max(1, geometry.size.height)
                let fadeStart = min(1, max(0, (posterHeight - 96) / totalHeight))
                let textStart = min(1, max(fadeStart, (posterHeight + 24) / totalHeight))
                let fadeEnd = min(1, max(textStart, (posterHeight + 160) / totalHeight))
                ZStack {
                    HomeArtworkAmbience(
                        artwork: image,
                        accent: dashboardAmbience?.identity == request.title ? dashboardAmbience?.accent : nil
                    )
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: fadeStart),
                            .init(color: Color(uiColor: .systemBackground).opacity(0.94), location: textStart),
                            .init(color: Color(uiColor: .systemBackground), location: fadeEnd)
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                }
            } else {
                Color(uiColor: .systemBackground)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var cover: some View {
        Group {
            if let artwork = currentArtwork {
                Image(artwork.image, scale: 1, label: Text("Pochette du média"))
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .mask {
                        if reduceTransparency {
                            Rectangle()
                        } else {
                            // Fade only the bottom edge into the same blurred image
                            // behind it; the poster remains fitted, sharp and uncropped.
                            VStack(spacing: 0) {
                                Rectangle()
                                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 64)
                            }
                        }
                    }
                    .transition(.opacity)
            } else {
                ZStack {
                    Color(uiColor: .secondarySystemGroupedBackground)
                    Image(systemName: media.fallbackSymbol).font(.system(size: 82, weight: .light))
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .aspectRatio(1, contentMode: .fit)
                .transition(.opacity)
            }
        }
        // The native sheet clips its upper corners; the poster keeps its full ratio.
    }

    @ViewBuilder private var progress: some View {
        if let duration = media.duration, let position = media.position {
            VStack(spacing: 6) {
                if media.supports(.seek(position)) {
                    Slider(value: Binding(get: { isSeeking ? min(duration, draftPosition) : position }, set: { draftPosition = $0 }), in: 0...duration) { editing in
                        if editing {
                            draftPosition = position
                            isSeeking = true
                        } else if isSeeking {
                            isSeeking = false
                            perform(.mediaPlayerTransport(entityID: selectedEntityID, action: .seek(draftPosition)))
                        }
                    }
                    .tint(.primary)
                    .disabled(!connected || busy)
                    .accessibilityLabel("Position de lecture")
                } else {
                    ProgressView(value: position, total: duration).tint(.primary)
                        .accessibilityLabel("Progression de lecture")
                }
                HStack {
                    Text(timeLabel(isSeeking ? draftPosition : position))
                    Spacer()
                    Text(timeLabel(duration))
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    private var transportControls: some View {
        HStack(spacing: 22) {
            if media.supports(.previous) { transportButton(.previous, symbol: "backward.end.fill", title: "Précédent") }
            if media.supports(.pause) { transportButton(.pause, symbol: "pause.fill", title: "Mettre en pause", prominent: true) }
            else if media.supports(.play) { transportButton(.play, symbol: "play.fill", title: "Lire", prominent: true) }
            if media.supports(.next) { transportButton(.next, symbol: "forward.end.fill", title: "Suivant") }
        }
        .frame(maxWidth: .infinity)
    }

    private func transportButton(_ action: HAMediaTransportAction, symbol: String, title: String, prominent: Bool = false) -> some View {
        Button { perform(.mediaPlayerTransport(entityID: selectedEntityID, action: action)) } label: {
            Image(systemName: symbol).font(prominent ? .title : .title3)
                .frame(width: prominent ? 66 : 44, height: prominent ? 66 : 44)
        }
        .buttonStyle(.glass).buttonBorderShape(.circle)
        .disabled(!connected || busy)
        .accessibilityLabel(title)
    }

    private func perform(_ command: HACommand) {
        guard connected, !busy else { return }
        executing = true
        feedback = nil
        Task {
            defer { executing = false }
            switch await container.commandClient.execute(command) {
            case let .failed(_, message), let .uncertain(_, message): feedback = message
            default: break
            }
        }
    }

    private func timeLabel(_ seconds: Double) -> String {
        let finite = seconds.isFinite ? max(0, min(seconds, 31_536_000)) : 0
        let value = Int(finite)
        if value >= 3600 { return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) }
        return String(format: "%d:%02d", value / 60, value % 60)
    }


}

#Preview("Apple TV clair") { AppleTVMediaSheet().environment(AppContainer()).preferredColorScheme(.light) }
#Preview("Apple TV sombre") { AppleTVMediaSheet().environment(AppContainer()).preferredColorScheme(.dark) }
