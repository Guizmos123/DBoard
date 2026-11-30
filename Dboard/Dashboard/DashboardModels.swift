import Foundation

nonisolated enum DashboardCardSize: String, Codable, CaseIterable, Hashable, Sendable {
    case oneByOne = "1x1"
    case twoByOne = "2x1"
    case threeByOne = "3x1"
    case oneByTwo = "1x2"
    case twoByTwo = "2x2"
    case threeByTwo = "3x2"
    case threeByThree = "3x3"

    var columnSpan: Int {
        switch self {
        case .oneByOne, .oneByTwo: 1
        case .twoByOne, .twoByTwo: 2
        case .threeByOne, .threeByTwo, .threeByThree: 3
        }
    }

    var rowSpan: Int {
        switch self {
        case .oneByOne, .twoByOne, .threeByOne: 1
        case .oneByTwo, .twoByTwo, .threeByTwo: 2
        case .threeByThree: 3
        }
    }

    var displayName: String { rawValue.replacingOccurrences(of: "x", with: " × ") }
}

nonisolated enum DashboardCardType: String, CaseIterable, Hashable, Sendable {
    case light
    case switchControl = "switch"
    case sensor
    case binarySensor = "binary_sensor"
    case alarm
    case sceneScript = "scene_script"
    case chart
    case energy
    case solar
    case gauge
    case summary


}

extension DashboardCardType: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        switch value {
        case "security": self = .alarm
        case "climate": self = .sensor
        case "custom": self = .sceneScript
        default:
            guard let type = Self(rawValue: value) else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "Type de carte inconnu : \(value)"
                )
            }
            self = type
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

nonisolated struct CardConfiguration: Codable, Identifiable, Hashable, Sendable {
    static let currentVersion = 1

    let version: Int
    let id: UUID
    var type: DashboardCardType
    var size: DashboardCardSize
    var customTitle: String?
    var customIcon: DboardIcon?
    var entityIDs: [String]
    var presentationOptions: [String: String]

    init(
        version: Int = currentVersion,
        id: UUID = UUID(),
        type: DashboardCardType,
        size: DashboardCardSize,
        customTitle: String? = nil,
        customIcon: DboardIcon? = nil,
        entityIDs: [String] = [],
        presentationOptions: [String: String] = [:]
    ) {
        self.version = version
        self.id = id
        self.type = type
        self.size = size
        self.customTitle = customTitle
        self.customIcon = customIcon
        self.entityIDs = entityIDs
        self.presentationOptions = presentationOptions
    }

    var isSupportedVersion: Bool { version == Self.currentVersion }
}

nonisolated struct DashboardSection: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var isCollapsed: Bool
    var order: Int
    var cards: [CardConfiguration]

    init(
        id: String,
        title: String,
        isCollapsed: Bool = false,
        order: Int,
        cards: [CardConfiguration]
    ) {
        self.id = id
        self.title = title
        self.isCollapsed = isCollapsed
        self.order = order
        self.cards = cards
    }

    static func main(for pageID: String) -> DashboardSection {
        DashboardSection(
            id: "dboard.section.main.\(pageID)",
            title: "Principal",
            order: 0,
            cards: []
        )
    }
}
