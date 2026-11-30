import SwiftUI

nonisolated struct ColorComponents: Equatable, Sendable {
    let red: Double, green: Double, blue: Double, opacity: Double
    var color: Color { Color(red: red, green: green, blue: blue, opacity: opacity) }
}

nonisolated enum SemanticColor: CaseIterable, Sendable {
    case lighting, electricity, solar, climate, secure, warning, error, neutral

    func components(for scheme: ColorScheme) -> ColorComponents {
        switch (self, scheme) {
        case (.lighting, .light): .init(red: 0.82, green: 0.49, blue: 0.08, opacity: 1)
        case (.lighting, .dark): .init(red: 1.00, green: 0.70, blue: 0.25, opacity: 1)
        case (.electricity, .light): .init(red: 0.88, green: 0.38, blue: 0.12, opacity: 1)
        case (.electricity, .dark): .init(red: 1.00, green: 0.55, blue: 0.28, opacity: 1)
        case (.solar, .light): .init(red: 0.78, green: 0.57, blue: 0.04, opacity: 1)
        case (.solar, .dark): .init(red: 0.98, green: 0.78, blue: 0.24, opacity: 1)
        case (.climate, .light): .init(red: 0.12, green: 0.48, blue: 0.76, opacity: 1)
        case (.climate, .dark): .init(red: 0.35, green: 0.68, blue: 0.95, opacity: 1)
        case (.secure, .light): .init(red: 0.14, green: 0.55, blue: 0.31, opacity: 1)
        case (.secure, .dark): .init(red: 0.30, green: 0.78, blue: 0.48, opacity: 1)
        case (.warning, .light): .init(red: 0.88, green: 0.43, blue: 0.08, opacity: 1)
        case (.warning, .dark): .init(red: 1.00, green: 0.62, blue: 0.24, opacity: 1)
        case (.error, .light): .init(red: 0.80, green: 0.17, blue: 0.20, opacity: 1)
        case (.error, .dark): .init(red: 1.00, green: 0.38, blue: 0.40, opacity: 1)
        case (.neutral, .light): .init(red: 0.36, green: 0.39, blue: 0.44, opacity: 1)
        case (.neutral, .dark): .init(red: 0.68, green: 0.71, blue: 0.77, opacity: 1)
        @unknown default: .init(red: 0.5, green: 0.5, blue: 0.5, opacity: 1)
        }
    }

    func color(for scheme: ColorScheme) -> Color { components(for: scheme).color }
}

enum SemanticColors {
    static let accent = Color.accentColor
    static let primaryBackground = Color(uiColor: .systemBackground)
    static let secondaryBackground = Color(uiColor: .secondarySystemBackground)
}
