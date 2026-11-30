import SwiftUI

@main
struct DboardApp: App {
    @UIApplicationDelegateAdaptor(CameraOrientationAppDelegate.self) private var orientationDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var container = AppContainer()
    @State private var router = AppRouter()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(container)
                .environment(router)
                .environment(\.dboardCardShadowStyle, container.themeManager.cardShadowStyle)
                .preferredColorScheme(container.themeManager.theme.colorScheme)
                .task {
                    guard scenePhase != .background else { return }
                    await container.applicationDidEnterForeground()
                }
                .onChange(of: scenePhase) { _, phase in
                    Task {
                        switch phase {
                        case .active:
                            await container.applicationDidEnterForeground()
                        case .background:
                            await container.applicationDidEnterBackground()
                        default:
                            break
                        }
                    }
                }
        }
    }
}
