import SwiftUI

struct AppleTVMiniPlayer: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .body) private var artworkSize = 48
    @GestureState private var pressed = false
    @State private var showsMediaSheet = false
    @State private var visible = false
    @State private var executing = false
    @Environment(\.dashboardAmbience) private var dashboardAmbience
    @State private var feedback: String?
    let isActive: Bool
    let allowsMotion: Bool

    private var selectedEntityID: String { container.homeOverviewPreferences.preferences.mediaPlayerEntityID }
    private var snapshot: HAAppleTVSnapshot { .init(entity: container.entityStore.entity(id: selectedEntityID), selectedEntityID: selectedEntityID) }
    private var motion: Bool { allowsMotion && !reduceMotion }
    private var ready: Bool { !showsMediaSheet && isActive && visible && scenePhase == .active && container.homeAssistantClient.state == .connected && container.entityStore.syncState == .synchronized }
    var body: some View {
        let media = snapshot
        HStack(spacing: 11) {
            Button {
                guard ready, snapshot.canOpenMediaSheet else { return }
                showsMediaSheet = true
            } label: {
                HStack(spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12).fill(.primary.opacity(0.045))
                        if let artwork = dashboardAmbience?.artwork {
                            Image(artwork.image, scale: 1, label: Text("Jaquette du média"))
                                .resizable().scaledToFill().transition(.opacity)
                        } else {
                            Image(systemName: media.fallbackSymbol).font(.title2).foregroundStyle(.primary.opacity(0.75))
                                .transition(.opacity)
                        }
                    }
                    .frame(width: artworkSize, height: artworkSize)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        AppleTVScrollingTitle(text: media.title, active: ready && motion && media.isPlaying)
                            .font(.subheadline.weight(.semibold))
                        Text(feedback ?? media.subtitle).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).contentTransition(.interpolate)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(media.canOpenMediaSheet ? "Ouvrir le lecteur multimédia" : "")
            Button {
                guard ready, !executing, let command = snapshot.powerCommand else { return }
                executing = true
                feedback = nil
                Task {
                    defer { executing = false }
                    let result = await container.commandClient.execute(command)
                    switch result {
                    case let .failed(_, message), let .uncertain(_, message): feedback = message
                    default: break
                    }
                }
            } label: {
                Image(systemName: "power").font(.body.weight(.medium))
                    .foregroundStyle(media.isOff ? Color.secondary : Color.primary)
                    .symbolEffect(.bounce, value: media.isOff)
                    .frame(width: 38, height: 38)
            }
            .buttonStyle(AppleTVPowerStyle(motion: motion))
            .disabled(!ready || executing || media.powerCommand == nil || container.commandClient.isInProgress(entityID: selectedEntityID))
            .accessibilityLabel(media.isOff ? "Allumer \(media.playerName)" : "Éteindre \(media.playerName)")
            .accessibilityValue(executing ? "Commande en cours" : media.subtitle)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 25))
        .scaleEffect(motion && pressed ? 0.99 : 1)
        .animation(motion ? .spring(response: 0.32, dampingFraction: 0.85) : nil, value: pressed)
        .simultaneousGesture(DragGesture(minimumDistance: 0).updating($pressed) { _, pressed, _ in pressed = true })
        .symbolEffectsRemoved(!ready || !motion)
        .animation(motion ? .easeInOut(duration: 0.25) : nil, value: dashboardAmbience?.identity)
        .animation(motion ? .easeInOut(duration: 0.25) : nil, value: media.title)
        .animation(motion ? .easeInOut(duration: 0.25) : nil, value: media.subtitle)
        .sheet(isPresented: $showsMediaSheet) {
            AppleTVMediaSheet()
        }
        .onScrollVisibilityChange(threshold: 0.1) { visible = $0 }
        .onChange(of: media.subtitle) { _, _ in feedback = nil }

    }
}

private struct AppleTVPowerStyle: ButtonStyle {
    let motion: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .glassEffect(.regular.interactive(), in: .circle)
            .scaleEffect(motion && configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(motion ? .spring(response: 0.3, dampingFraction: 0.8) : nil, value: configuration.isPressed)
    }
}

/// One measured, finite sweep per title change, not an always-running marquee.
private struct AppleTVScrollingTitle: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let text: String
    let active: Bool
    @State private var width: CGFloat = 0
    @State private var viewport: CGFloat = 0
    @State private var offset: CGFloat = 0
    private struct Run: Hashable { let text: String; let active: Bool; let width: CGFloat; let viewport: CGFloat }
    @ViewBuilder var body: some View {
        if !active || voiceOver || dynamicTypeSize.isAccessibilitySize {
            Text(text).lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
        } else {
            Text(" ").hidden().frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .leading) {
                    Text(text).fixedSize(horizontal: true, vertical: false)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                        .offset(x: offset)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewport = $0 }
                .clipped()
                .accessibilityElement(children: .ignore).accessibilityLabel(text)
                .task(id: Run(text: text, active: active && !voiceOver && !dynamicTypeSize.isAccessibilitySize, width: width, viewport: viewport)) {
                    DBoardPerformance.tabTask(.home)
                    var reset = Transaction(); reset.disablesAnimations = true
                    withTransaction(reset) { offset = 0 }
                    guard active, !voiceOver, !dynamicTypeSize.isAccessibilitySize, width > viewport, viewport > 0 else { return }
                    do {
                        try await Task.sleep(for: .seconds(2))
                        let duration = Double((width - viewport) / 25)
                        withAnimation(.linear(duration: duration)) { offset = -(width - viewport) }
                        try await Task.sleep(for: .seconds(duration + 2))
                        withAnimation(.easeInOut(duration: 0.4)) { offset = 0 }
                    } catch { withTransaction(reset) { offset = 0 } }
                }
        }
    }
}
