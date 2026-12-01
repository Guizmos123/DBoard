import Foundation
import os

/// Opt-in only: add -DBoardPerformance to the launch arguments. No timers, UI,
/// strings built at call sites, or per-entity logging when disabled.
nonisolated enum DBoardPerformance {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-DBoardPerformance")
    private static let log = OSLog(subsystem: "DBoard", category: .pointsOfInterest)

    static func begin(_ name: StaticString) -> UInt64? {
        guard enabled else { return nil }
        let id = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: name, signpostID: id)
        return id.rawValue
    }
    static func end(_ name: StaticString, _ id: UInt64?) {
        guard let id else { return }
        os_signpost(.end, log: log, name: name, signpostID: OSSignpostID(id))
    }
    static func event(_ name: StaticString, value: Int = 0) {
        guard enabled else { return }
        os_signpost(.event, log: log, name: name, "%{public}ld", value)
    }
    /// Stable codes, independent of the user's tab order. -1 means shared work.
    static func pageCode(_ page: DashboardPageKind?) -> Int {
        switch page {
        case .home: 0
        case .lights: 1
        case .security: 2
        case .energy: 3
        case .climate: 4
        case .other: 5
        case .vehicle: 6
        case .custom: 7
        case .outlets: 8
        case nil: -1
        }
    }
    static func tabTask(_ page: DashboardPageKind?) {
        guard enabled else { return }
        event("TabTaskStarted", value: pageCode(page))
    }

}
