import Foundation
import Testing
@testable import Dboard

@MainActor
struct SettingsNavigationTests {
    @Test func menuContainsOnlyImplementedDestinations() {
        #expect(SettingsMenu.homeAssistant == [.connection, .entities, .integrations, .zigbee])
        #expect(SettingsMenu.application == [.home, .appearance, .navigation, .activity, .sources])
        #expect(SettingsMenu.about == [.about])
        #expect(SettingsMenu.allVisibleDestinations.count == SettingsDestination.allCases.count)
        #expect(Set(SettingsMenu.allVisibleDestinations) == Set(SettingsDestination.allCases))
    }

    @Test func settingsPresentationDoesNotAlterMainNavigation() {
        let router = AppRouter()
        let selectedPageID = router.selectedPageID

        router.showSettings()
        #expect(router.isPresentingSettings)
        #expect(router.selectedPageID == selectedPageID)

        router.dismissSettings()
        #expect(!router.isPresentingSettings)
        #expect(router.selectedPageID == selectedPageID)
    }

    @Test func settingsNavigationDoesNotMutateHomeAssistantConfiguration() throws {
        let suite = "DboardTests.Settings.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HAConfigurationStore(defaults: defaults)
        let configuration = try HAConnectionConfiguration(
            localAddress: "http://homeassistant.local:8123",
            remoteAddress: "https://ha.example.com",
            automaticFallback: true
        )
        store.save(configuration)

        let router = AppRouter()
        router.showSettings()
        router.dismissSettings()

        #expect(store.configuration == configuration)
    }

    @Test func aboutVersionIncludesVersionAndBuild() {
        let version = AppVersion(version: "1.2", build: "34")
        #expect(version.shortDescription == "1.2")
        #expect(version.fullDescription == "Version 1.2 (34)")
    }
}
