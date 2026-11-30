import Foundation

nonisolated struct DashboardLayoutMetrics: Hashable, Sendable {
    let availableWidth: Double
    let columns: Int
    let horizontalMargin: Double
    let spacing: Double
    let rowHeight: Double

    init(
        availableWidth: Double,
        columns: Int = 3,
        horizontalMargin: Double = 0,
        spacing: Double = 12,
        rowHeight: Double = 112
    ) {
        self.availableWidth = availableWidth
        self.columns = columns
        self.horizontalMargin = horizontalMargin
        self.spacing = spacing
        self.rowHeight = rowHeight
    }
}

nonisolated struct DashboardLayoutItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let size: DashboardCardSize
}

nonisolated struct DashboardFrame: Hashable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var maxY: Double { y + height }
}

nonisolated struct DashboardPlacement: Identifiable, Hashable, Sendable {
    let id: UUID
    let column: Int
    let row: Int
    let columnSpan: Int
    let rowSpan: Int
    let frame: DashboardFrame
}

nonisolated enum DashboardLayoutError: Error, Equatable, Sendable {
    case invalidAvailableWidth
    case invalidColumnCount
    case invalidMargin
    case invalidSpacing
    case invalidRowHeight
    case cardWiderThanGrid(UUID)
    case duplicateCardID(UUID)
}

nonisolated struct DashboardLayoutEngine: Sendable {
    func placements(
        for items: [DashboardLayoutItem],
        metrics: DashboardLayoutMetrics
    ) throws -> [DashboardPlacement] {
        try validate(metrics: metrics, items: items)

        let usableWidth = metrics.availableWidth
            - (metrics.horizontalMargin * 2)
            - (Double(metrics.columns - 1) * metrics.spacing)
        let columnWidth = usableWidth / Double(metrics.columns)
        guard columnWidth > 0, columnWidth.isFinite else {
            throw DashboardLayoutError.invalidAvailableWidth
        }

        var occupied: Set<Cell> = []
        var placements: [DashboardPlacement] = []
        var scanIndex = 0

        for item in items {
            let columnSpan = item.size.columnSpan
            let rowSpan = item.size.rowSpan
            var candidate = scanIndex

            while true {
                let row = candidate / metrics.columns
                let column = candidate % metrics.columns
                if fits(
                    column: column, row: row,
                    columnSpan: columnSpan, rowSpan: rowSpan,
                    columns: metrics.columns, occupied: occupied
                ) {
                    occupy(
                        column: column, row: row,
                        columnSpan: columnSpan, rowSpan: rowSpan,
                        occupied: &occupied
                    )
                    placements.append(
                        DashboardPlacement(
                            id: item.id,
                            column: column,
                            row: row,
                            columnSpan: columnSpan,
                            rowSpan: rowSpan,
                            frame: DashboardFrame(
                                x: metrics.horizontalMargin
                                    + Double(column) * (columnWidth + metrics.spacing),
                                y: Double(row) * (metrics.rowHeight + metrics.spacing),
                                width: Double(columnSpan) * columnWidth
                                    + Double(columnSpan - 1) * metrics.spacing,
                                height: Double(rowSpan) * metrics.rowHeight
                                    + Double(rowSpan - 1) * metrics.spacing
                            )
                        )
                    )
                    scanIndex = candidate + 1
                    break
                }
                candidate += 1
            }
        }

        return placements
    }

    private func validate(
        metrics: DashboardLayoutMetrics,
        items: [DashboardLayoutItem]
    ) throws {
        guard metrics.availableWidth.isFinite, metrics.availableWidth > 0 else {
            throw DashboardLayoutError.invalidAvailableWidth
        }
        guard metrics.columns > 0 else { throw DashboardLayoutError.invalidColumnCount }
        guard metrics.horizontalMargin.isFinite, metrics.horizontalMargin >= 0 else {
            throw DashboardLayoutError.invalidMargin
        }
        guard metrics.spacing.isFinite, metrics.spacing >= 0 else {
            throw DashboardLayoutError.invalidSpacing
        }
        guard metrics.rowHeight.isFinite, metrics.rowHeight > 0 else {
            throw DashboardLayoutError.invalidRowHeight
        }
        var ids: Set<UUID> = []
        for item in items {
            guard item.size.columnSpan <= metrics.columns else {
                throw DashboardLayoutError.cardWiderThanGrid(item.id)
            }
            guard ids.insert(item.id).inserted else {
                throw DashboardLayoutError.duplicateCardID(item.id)
            }
        }
    }

    private func fits(
        column: Int,
        row: Int,
        columnSpan: Int,
        rowSpan: Int,
        columns: Int,
        occupied: Set<Cell>
    ) -> Bool {
        guard column + columnSpan <= columns else { return false }
        for targetRow in row..<(row + rowSpan) {
            for targetColumn in column..<(column + columnSpan)
            where occupied.contains(Cell(column: targetColumn, row: targetRow)) {
                return false
            }
        }
        return true
    }

    private func occupy(
        column: Int,
        row: Int,
        columnSpan: Int,
        rowSpan: Int,
        occupied: inout Set<Cell>
    ) {
        for targetRow in row..<(row + rowSpan) {
            for targetColumn in column..<(column + columnSpan) {
                occupied.insert(Cell(column: targetColumn, row: targetRow))
            }
        }
    }

    private struct Cell: Hashable {
        let column: Int
        let row: Int
    }
}

/// One bounded, non-observable cache per grid section. Entity updates are not inputs.
/// Keeping this outside SwiftUI state publication avoids a second layout pass on a miss.
@MainActor
final class DashboardPlacementCache {
    private struct Key: Equatable {
        let items: [DashboardLayoutItem]
        let metrics: DashboardLayoutMetrics
    }
    private var key: Key?
    private var value: [DashboardPlacement] = []
    private let calculate: ([DashboardLayoutItem], DashboardLayoutMetrics) throws -> [DashboardPlacement]

    init(calculate: @escaping ([DashboardLayoutItem], DashboardLayoutMetrics) throws -> [DashboardPlacement] = {
        try DashboardLayoutEngine().placements(for: $0, metrics: $1)
    }) {
        self.calculate = calculate
    }

    func placements(for items: [DashboardLayoutItem], metrics: DashboardLayoutMetrics) -> [DashboardPlacement] {
        let requested = Key(items: items, metrics: metrics)
        if requested != key {
            value = (try? calculate(items, metrics)) ?? []
            key = requested
        }
        return value
    }
}
