import Foundation

nonisolated enum DboardIcon: Hashable, Sendable, Codable {
    case system(String)
    case material(String)

    static let fallback = DboardIcon.system("questionmark.square.dashed")

    init(identifier: String) {
        let value = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { self = .fallback; return }
        if value.lowercased().hasPrefix("mdi:") {
            self = .material(Self.normalizeMaterialID(value))
        } else {
            self = .system(value)
        }
    }

    init(materialIdentifier: String) {
        let normalized = Self.normalizeMaterialID(materialIdentifier)
        self = normalized.isEmpty ? .fallback : .material(normalized)
    }

    static func normalizeMaterialID(_ identifier: String) -> String {
        var value = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasPrefix("mdi:") { value.removeFirst(4) }
        return value.replacingOccurrences(of: "_", with: "-")
    }

    static func == (lhs: DboardIcon, rhs: DboardIcon) -> Bool {
        switch (lhs, rhs) {
        case let (.system(left), .system(right)): left == right
        case let (.material(left), .material(right)): normalizeMaterialID(left) == normalizeMaterialID(right)
        default: false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case let .system(name): hasher.combine(0); hasher.combine(name)
        case let .material(name): hasher.combine(1); hasher.combine(Self.normalizeMaterialID(name))
        }
    }

    private enum CodingKeys: String, CodingKey { case source, name }
    private enum Source: String, Codable { case system, material }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let source = try container.decode(Source.self, forKey: .source)
        let name = try container.decode(String.self, forKey: .name)
        self = source == .system ? .system(name) : .material(Self.normalizeMaterialID(name))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .system(name):
            try container.encode(Source.system, forKey: .source); try container.encode(name, forKey: .name)
        case let .material(name):
            try container.encode(Source.material, forKey: .source); try container.encode(Self.normalizeMaterialID(name), forKey: .name)
        }
    }
}

nonisolated enum DboardIconLibrary {
    static let home = DboardIcon.system("house.fill")
    static let lights = DboardIcon.system("lightbulb.fill")
    static let outlets = DboardIcon.system("powerplug.fill")
    static let security = DboardIcon.system("shield.checkered")
    static let alarm = DboardIcon.system("bell.and.waves.left.and.right.fill")
    static let doors = DboardIcon.system("door.left.hand.open")
    static let windows = DboardIcon.system("window.vertical.open")
    static let temperature = DboardIcon.system("thermometer.medium")
    static let humidity = DboardIcon.system("humidity.fill")
    static let energy = DboardIcon.system("bolt.fill")
    static let solar = DboardIcon.system("sun.max.fill")
    static let charts = DboardIcon.system("chart.xyaxis.line")
    static let settings = DboardIcon.system("gearshape.fill")
    static let add = DboardIcon.system("plus")
    static let edit = DboardIcon.system("pencil")
    static let delete = DboardIcon.system("trash")
    static let unknown = DboardIcon.fallback
    static let unavailable = DboardIcon.system("wifi.slash")
}
