import Foundation
import Testing
@testable import Dboard

@MainActor
struct DashboardPageNavigationTests {
    @Test func initialConfigurationHasSevenFixedPages() throws {
        let fixture = try Fixture()
        #expect(fixture.store.orderedPages.map(\.title) == [
            "Accueil", "Lumières", "Sécurité", "Énergie", "Climat", "Autres", "Voiture"
        ])
        #expect(fixture.store.orderedPages.map(\.id) == DashboardPage.initialPages.map(\.id))
        #expect(fixture.store.visiblePages.count == 6)
    }

    @Test func initialOverflowKeepsHomeAndFourDirectDestinations() throws {
        let fixture = try Fixture()
        let layout = fixture.store.navigationLayout
        #expect(layout.directPages.map(\.title) == ["Accueil", "Lumières", "Sécurité", "Énergie"])
        #expect(layout.overflowPages.map(\.title) == ["Climat", "Autres", "Voiture"])
    }

    @Test func hiddenPageRemainsAccessibleInMore() throws {
        let fixture = try Fixture()
        try fixture.store.setVisibility(of: DashboardPageKind.other.stableID!, isVisible: false)
        #expect(fixture.store.navigationLayout.overflowPages.contains { $0.kind == .other })
        #expect(fixture.store.navigationLayout.accessiblePageIDs.contains(DashboardPageKind.other.stableID!))
    }

    @Test func homeCannotBeHiddenOrMoved() throws {
        let fixture = try Fixture()
        let homeID = DashboardPageKind.home.stableID!
        #expect(throws: DashboardPageStoreError.protectedPage) {
            try fixture.store.setVisibility(of: homeID, isVisible: false)
        }
        #expect(throws: DashboardPageStoreError.protectedPage) {
            try fixture.store.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        }
    }

    @Test func orderPersistsAcrossStoreRestart() throws {
        let fixture = try Fixture()
        try fixture.store.move(fromOffsets: IndexSet(integer: 5), toOffset: 1)
        let reloaded = DashboardPageStore(fileURL: fixture.url)
        #expect(reloaded.orderedPages.map(\.title) == [
            "Accueil", "Autres", "Lumières", "Sécurité", "Énergie", "Climat", "Voiture"
        ])
    }

    @Test func editorOrderPreservesVisibilityAndKeepsHomeFirst() throws {
        let fixture = try Fixture()
        let initialPages = fixture.store.orderedPages
        let ids = initialPages.map(\.id)
        var reordered = ids
        reordered.swapAt(1, 4)

        try fixture.store.setOrder(reordered)
        #expect(fixture.store.orderedPages.map(\.id) == reordered)
        let reloaded = DashboardPageStore(fileURL: fixture.url)
        #expect(reloaded.orderedPages.map(\.id) == reordered)
        #expect(Set(reloaded.visiblePages.map(\.id)) == Set(initialPages.filter(\.isVisible).map(\.id)))
        #expect(reloaded.navigationLayout.showsMoreTab)

        var invalidOrder = reordered
        invalidOrder.swapAt(0, 1)
        #expect(throws: DashboardPageStoreError.protectedPage) {
            try reloaded.setOrder(invalidOrder)
        }
        #expect(DashboardPageStore(fileURL: fixture.url).orderedPages.map(\.id) == reordered)
    }

    @Test func corruptConfigurationIsNotSilentlyOverwritten() throws {
        let fixture = try Fixture(seedStore: false)
        let corrupt = Data("not-json".utf8)
        try corrupt.write(to: fixture.url)
        let store = DashboardPageStore(fileURL: fixture.url)
        #expect(store.loadError == .corruptedConfiguration)
        #expect(try Data(contentsOf: fixture.url) == corrupt)

        #expect(throws: DashboardPageStoreError.corruptedConfiguration) {
            try store.restoreDefaultOrder()
        }
        #expect(try Data(contentsOf: fixture.url) == corrupt)
    }

    @Test func routerKeepsHiddenFixedPageAccessibleInMore() throws {
        let fixture = try Fixture()
        let router = AppRouter()
        let otherID = DashboardPageKind.other.stableID!
        router.selectPage(otherID, in: fixture.store.navigationLayout)
        #expect(router.selectedTab == .more)
        try fixture.store.setVisibility(of: otherID, isVisible: false)
        router.reconcile(with: fixture.store.navigationLayout)
        #expect(router.selectedPageID == otherID)
        #expect(router.selectedTab == .more)
    }

    @Test func settingsPresentationPreservesSelectedPage() throws {
        let fixture = try Fixture()
        let router = AppRouter()
        let energyID = DashboardPageKind.energy.stableID!
        router.selectPage(energyID, in: fixture.store.navigationLayout)
        router.showSettings()
        router.dismissSettings()
        #expect(router.selectedPageID == energyID)
        #expect(router.selectedTab == .page(energyID))
    }

    @Test func repeatedFixedPageSelectionsRemainCoherent() throws {
        let fixture = try Fixture()
        let router = AppRouter()
        let ids = fixture.store.orderedPages.map(\.id)

        for _ in 0..<3 {
            for id in ids {
                router.selectPage(id, in: fixture.store.navigationLayout)
                #expect(router.selectedPageID == id)
            }
        }


    }

    @Test func pageMutationsDoNotChangeHomeAssistantConfiguration() throws {
        let fixture = try Fixture()
        let suite = "DboardTests.B02.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let configurationStore = HAConfigurationStore(defaults: defaults)
        let configuration = try HAConnectionConfiguration(
            localAddress: "http://homeassistant.local:8123",
            remoteAddress: "https://ha.example.com", automaticFallback: true
        )
        configurationStore.save(configuration)
        try fixture.store.setVisibility(of: DashboardPageKind.vehicle.stableID!, isVisible: true)
        #expect(configurationStore.configuration == configuration)
    }

    @MainActor
    private final class Fixture {
        let directory: URL
        let url: URL
        let store: DashboardPageStore

        init(seedStore: Bool = true) throws {
            directory = FileManager.default.temporaryDirectory
                .appending(path: "Dboard-B02-\(UUID().uuidString)", directoryHint: .isDirectory)
            url = directory.appending(path: "pages.json")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            store = DashboardPageStore(fileURL: url)
            if !seedStore { try? FileManager.default.removeItem(at: url) }
        }

        deinit { try? FileManager.default.removeItem(at: directory) }
    }
}
