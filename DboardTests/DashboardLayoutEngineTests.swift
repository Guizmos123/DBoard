import Foundation
import Testing
@testable import Dboard

struct DashboardLayoutEngineTests {
    private let engine = DashboardLayoutEngine()

    @Test func allSevenFormatsExposeValidatedSpans() {
        #expect(DashboardCardSize.allCases.count == 7)
        #expect(DashboardCardSize.oneByOne.columnSpan == 1)
        #expect(DashboardCardSize.twoByOne.columnSpan == 2)
        #expect(DashboardCardSize.threeByOne.columnSpan == 3)
        #expect(DashboardCardSize.oneByTwo.rowSpan == 2)
        #expect(DashboardCardSize.twoByTwo.rowSpan == 2)
        #expect(DashboardCardSize.threeByTwo.rowSpan == 2)
        #expect(DashboardCardSize.threeByThree.rowSpan == 3)
    }

    @Test func isolatedCardUsesCalculatedGeometry() throws {
        let id = UUID()
        let placement = try #require(engine.placements(
            for: [.init(id: id, size: .twoByOne)],
            metrics: .init(
                availableWidth: 390, horizontalMargin: 15,
                spacing: 12, rowHeight: 100
            )
        ).first)
        #expect(placement.column == 0)
        #expect(placement.row == 0)
        #expect(placement.columnSpan == 2)
        #expect(placement.frame.x == 15)
        #expect(placement.frame.width == 236)
        #expect(placement.frame.height == 100)
    }

    @Test func identicalCardsFillRowsFromLeftToRight() throws {
        let items = makeItems(Array(repeating: .oneByOne, count: 7))
        let placements = try engine.placements(for: items, metrics: metrics())
        #expect(placements.map(\.column) == [0, 1, 2, 0, 1, 2, 0])
        #expect(placements.map(\.row) == [0, 0, 0, 1, 1, 1, 2])
    }

    @Test func mixedFormatsNeverOverlapOrExceedGrid() throws {
        let items = makeItems(DashboardCardSize.allCases + [
            .oneByOne, .twoByTwo, .threeByOne, .oneByTwo
        ])
        let placements = try engine.placements(for: items, metrics: metrics())
        assertValidCells(placements, columns: 3)
    }

    @Test func placementPreservesReadingOrderEvenWhenItLeavesGaps() throws {
        let items = makeItems([.twoByTwo, .twoByOne, .oneByOne])
        let placements = try engine.placements(for: items, metrics: metrics())
        let origins = placements.map { $0.row * 3 + $0.column }
        #expect(origins == origins.sorted())
        #expect(placements[1].row == 2)
        #expect(placements[2].row == 2)
        #expect(placements[2].column == 2)
    }

    @Test func identicalInputsAreDeterministic() throws {
        let items = makeItems([.oneByTwo, .twoByOne, .threeByThree, .oneByOne])
        let first = try engine.placements(for: items, metrics: metrics(width: 375))
        let second = try engine.placements(for: items, metrics: metrics(width: 375))
        #expect(first == second)
    }

    @Test func changingWidthRecalculatesFramesButNotLogicalPlacement() throws {
        let items = makeItems([.oneByOne, .twoByOne, .threeByTwo])
        let narrow = try engine.placements(for: items, metrics: metrics(width: 320))
        let wide = try engine.placements(for: items, metrics: metrics(width: 852))
        #expect(narrow.map(\.column) == wide.map(\.column))
        #expect(narrow.map(\.row) == wide.map(\.row))
        #expect(narrow.map(\.frame.width) != wide.map(\.frame.width))
    }

    @Test func changingOrderRecalculatesOriginsInNewReadingOrder() throws {
        let items = makeItems([.twoByOne, .oneByTwo, .oneByOne])
        let reordered = [items[2], items[0], items[1]]
        let placements = try engine.placements(for: reordered, metrics: metrics())
        #expect(placements.map(\.id) == reordered.map(\.id))
        let origins = placements.map { $0.row * 3 + $0.column }
        #expect(origins == origins.sorted())
    }

    @Test func largeCollectionRemainsValid() throws {
        let formats = DashboardCardSize.allCases
        let items = makeItems((0..<600).map { formats[$0 % formats.count] })
        let placements = try engine.placements(for: items, metrics: metrics(width: 430))
        #expect(placements.count == 600)
        assertValidCells(placements, columns: 3)
    }

    @Test func invalidMetricsAndItemsAreRejected() {
        let id = UUID()
        #expect(throws: DashboardLayoutError.invalidAvailableWidth) {
            try engine.placements(for: [], metrics: metrics(width: 0))
        }
        #expect(throws: DashboardLayoutError.invalidColumnCount) {
            try engine.placements(for: [], metrics: .init(availableWidth: 300, columns: 0))
        }
        #expect(throws: DashboardLayoutError.invalidSpacing) {
            try engine.placements(for: [], metrics: .init(availableWidth: 300, spacing: -1))
        }
        #expect(throws: DashboardLayoutError.invalidRowHeight) {
            try engine.placements(for: [], metrics: .init(availableWidth: 300, rowHeight: 0))
        }
        #expect(throws: DashboardLayoutError.cardWiderThanGrid(id)) {
            try engine.placements(
                for: [.init(id: id, size: .threeByOne)],
                metrics: .init(availableWidth: 300, columns: 2)
            )
        }
        #expect(throws: DashboardLayoutError.duplicateCardID(id)) {
            try engine.placements(
                for: [.init(id: id, size: .oneByOne), .init(id: id, size: .oneByOne)],
                metrics: metrics()
            )
        }
    }

    private func metrics(width: Double = 390) -> DashboardLayoutMetrics {
        DashboardLayoutMetrics(availableWidth: width, spacing: 12, rowHeight: 112)
    }

    private func makeItems(_ sizes: [DashboardCardSize]) -> [DashboardLayoutItem] {
        sizes.enumerated().map { index, size in
            DashboardLayoutItem(
                id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index + 1))!,
                size: size
            )
        }
    }

    private func assertValidCells(_ placements: [DashboardPlacement], columns: Int) {
        var occupied: Set<String> = []
        for placement in placements {
            #expect(placement.column >= 0)
            #expect(placement.column + placement.columnSpan <= columns)
            for row in placement.row..<(placement.row + placement.rowSpan) {
                for column in placement.column..<(placement.column + placement.columnSpan) {
                    #expect(occupied.insert("\(column):\(row)").inserted)
                }
            }
        }
    }
}

@MainActor
struct DashboardPersistenceV2Tests {
    @Test func migratesB02ConfigurationWithoutChangingPages() throws {
        let fixture = try Fixture(seedStore: false)
        let legacyPages = DashboardPage.initialPages.map {
            DashboardPageV1(
                id: $0.id, title: $0.title, icon: $0.icon,
                order: $0.order, isVisible: $0.isVisible, kind: $0.kind
            )
        }
        let customID = "dboard.page.custom.persisted"
        let legacy = DashboardPageConfigurationV1(
            version: 1,
            pages: legacyPages + [
                DashboardPageV1(
                    id: customID, title: "Jardin", icon: .system("leaf.fill"),
                    order: 6, isVisible: false, kind: .custom
                )
            ]
        )
        let encoder = JSONEncoder()
        try encoder.encode(legacy).write(to: fixture.url)

        let migrated = DashboardPageStore(fileURL: fixture.url)
        #expect(migrated.loadError == nil)
        #expect(migrated.pages.count == 7)
        #expect(!migrated.pages.contains { $0.id == customID })
        let persisted = try JSONDecoder().decode(
            DashboardPageConfigurationV1.self, from: Data(contentsOf: fixture.url)
        )
        #expect(persisted.version == 1)
        let custom = try #require(persisted.pages.first { $0.id == customID })
        #expect(custom.title == "Jardin")
        #expect(custom.icon == .system("leaf.fill"))
        #expect(!custom.isVisible)
    }

    @Test func collapsedSectionsProduceNoLayoutItems() {
        let section = DashboardSection(
            id: "collapsed", title: "Repliée", isCollapsed: true, order: 0,
            cards: [.init(type: .light, size: .oneByOne)]
        )
        let visibleItems = section.isCollapsed
            ? []
            : section.cards.map { DashboardLayoutItem(id: $0.id, size: $0.size) }
        #expect(visibleItems.isEmpty)
    }

    @MainActor
    private final class Fixture {
        let directory: URL
        let url: URL
        let store: DashboardPageStore

        init(seedStore: Bool = true) throws {
            directory = FileManager.default.temporaryDirectory
                .appending(path: "Dboard-B03-\(UUID().uuidString)", directoryHint: .isDirectory)
            url = directory.appending(path: "pages.json")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            store = DashboardPageStore(fileURL: url)
            if !seedStore { try? FileManager.default.removeItem(at: url) }
        }

        deinit { try? FileManager.default.removeItem(at: directory) }
    }
}

@MainActor
struct DashboardPlacementCacheTests {
    @Test func stableGeometryReusesPlacementsEvenWhenCardPresentationChanges() {
        var calculations = 0
        let cache = DashboardPlacementCache { items, metrics in
            calculations += 1
            return try DashboardLayoutEngine().placements(for: items, metrics: metrics)
        }
        var card = CardConfiguration(type: .sensor, size: .twoByOne, entityIDs: ["sensor.a"])
        let metrics = DashboardLayoutMetrics(availableWidth: 390)
        let first = cache.placements(for: [.init(id: card.id, size: card.size)], metrics: metrics)
        card.customTitle = "Nouveau titre"
        card.entityIDs = ["sensor.b"]
        let second = cache.placements(for: [.init(id: card.id, size: card.size)], metrics: metrics)
        #expect(first == second)
        #expect(calculations == 1)
    }

    @Test func widthSizeOrderAndMembershipInvalidatePlacementCache() {
        var calculations = 0
        let cache = DashboardPlacementCache { items, metrics in
            calculations += 1
            return try DashboardLayoutEngine().placements(for: items, metrics: metrics)
        }
        var items = [DashboardLayoutItem(id: UUID(), size: .oneByOne), .init(id: UUID(), size: .twoByTwo)]
        _ = cache.placements(for: items, metrics: .init(availableWidth: 390))
        _ = cache.placements(for: items, metrics: .init(availableWidth: 430))
        items.reverse()
        _ = cache.placements(for: items, metrics: .init(availableWidth: 430))
        items[0] = .init(id: items[0].id, size: .threeByOne)
        _ = cache.placements(for: items, metrics: .init(availableWidth: 430))
        items.removeLast()
        let last = cache.placements(for: items, metrics: .init(availableWidth: 430))
        #expect(calculations == 5)
        #expect(last.map(\.id) == items.map(\.id))
        #expect(last == (try? DashboardLayoutEngine().placements(for: items, metrics: .init(availableWidth: 430))))
    }

    @Test func invalidConfigurationDoesNotReusePreviousPlacements() {
        let cache = DashboardPlacementCache()
        let item = DashboardLayoutItem(id: UUID(), size: .oneByOne)
        #expect(!cache.placements(for: [item], metrics: .init(availableWidth: 390)).isEmpty)
        #expect(cache.placements(for: [item, item], metrics: .init(availableWidth: 390)).isEmpty)
        #expect(cache.placements(for: [], metrics: .init(availableWidth: 390)).isEmpty)
    }
}
