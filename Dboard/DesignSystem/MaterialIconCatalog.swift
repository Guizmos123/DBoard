import Foundation

nonisolated enum MaterialIconCatalog {
    static let version = "7.4.47"
    static let assetNames: [String: String] = [
        "garage": "mdi-garage",
        "gate": "mdi-gate",
        "heat-pump": "mdi-heat-pump",
        "solar-power-variant": "mdi-solar-power-variant"
    ]

    static func assetName(for identifier: String) -> String? {
        assetNames[DboardIcon.normalizeMaterialID(identifier)]
    }

    static func contains(_ identifier: String) -> Bool { assetName(for: identifier) != nil }
}
