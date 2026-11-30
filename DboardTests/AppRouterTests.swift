import Testing
@testable import Dboard

@MainActor
struct AppRouterTests {
    @Test func settingsArePresentedWithoutChangingTheMainPath() {
        let router = AppRouter()

        router.showSettings()

        #expect(router.isPresentingSettings)
        #expect(router.selectedPageID == DashboardPageKind.home.stableID!)

        router.dismissSettings()
        #expect(!router.isPresentingSettings)
    }
}
