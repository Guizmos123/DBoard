import SwiftUI

@main
struct DboardApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var container = AppContainer()
    @State private var router = AppRouter()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(container)
                .environment(router)
                .task {
                    await container.connectIfConfigured()
                }
                .onChange(of: scenePhase) { _, phase in
                    Task {
                        switch phase {
                        case .active:
                            await container.connectIfConfigured()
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
