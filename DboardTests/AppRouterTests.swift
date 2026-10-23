import Testing
@testable import Dboard

@MainActor
struct AppRouterTests {
    @Test func settingsNavigationIsAddedToPath() {
        let router = AppRouter()

        router.showSettings()

        #expect(router.path == [.settings])
    }
}
