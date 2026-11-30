import SwiftUI

struct AppBackground<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isPresented) private var isPresented
    @Environment(\.dashboardAmbience) private var ambience
    @Environment(\.dashboardBackgroundRendered) private var backgroundRendered
    @ViewBuilder let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ZStack {
            if let ambience, ambience.artwork != nil, !isPresented {
                if !backgroundRendered {
                    HomeAtmosphericBackground(
                        ambientArtwork: ambience.artwork, ambientArtworkID: ambience.identity,
                        artworkAccent: ambience.accent, allowsMotion: ambience.allowsMotion
                    ) { Color.clear }
                }
            } else {
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [Color(red: 0.055, green: 0.075, blue: 0.11), Color(red: 0.09, green: 0.08, blue: 0.13)]
                        : [Color(red: 0.96, green: 0.98, blue: 1.0), Color(red: 0.99, green: 0.97, blue: 0.95)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ).ignoresSafeArea()
            }
            content
                .environment(\.dashboardBackgroundRendered, !isPresented && ambience?.artwork != nil)
        }
        .animation(ambience?.allowsMotion == true ? .easeInOut(duration: 0.6) : nil, value: ambience?.identity)
    }

}

#Preview("Fond clair") { AppBackground { Text("Dboard").font(.largeTitle.bold()) }.preferredColorScheme(.light) }
#Preview("Fond sombre") { AppBackground { Text("Dboard").font(.largeTitle.bold()) }.preferredColorScheme(.dark) }

struct DashboardAmbience: Sendable {
    var artwork: HACameraSnapshot?
    var identity: String?
    var accent: HomeAppleTVArtworkAccent?
    var allowsMotion: Bool
}

extension EnvironmentValues {
    @Entry var dashboardBackgroundRendered = false
    @Entry var dashboardAmbience: DashboardAmbience? = nil
}
