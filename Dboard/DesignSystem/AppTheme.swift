import SwiftUI
import Observation

nonisolated enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self { case .system: "Système"; case .light: "Clair"; case .dark: "Sombre" }
    }
    var colorScheme: ColorScheme? {
        switch self { case .system: nil; case .light: .light; case .dark: .dark }
    }
}

@MainActor
@Observable
final class ThemeManager {
    nonisolated static let themeKey = "appearance.theme"
    nonisolated static let animationsKey = "appearance.animationsEnabled"
    nonisolated static let hapticsKey = "appearance.hapticsEnabled"
    nonisolated static let cardShadowStyleKey = "appearance.cardShadowStyle"
    private let defaults: UserDefaults

    var theme: AppTheme { didSet { defaults.set(theme.rawValue, forKey: Self.themeKey) } }
    var animationsEnabled: Bool { didSet { defaults.set(animationsEnabled, forKey: Self.animationsKey) } }
    var hapticsEnabled: Bool { didSet { defaults.set(hapticsEnabled, forKey: Self.hapticsKey) } }
    var cardShadowStyle: DboardCardShadowStyle {
        didSet { defaults.set(cardShadowStyle.rawValue, forKey: Self.cardShadowStyleKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        theme = defaults.string(forKey: Self.themeKey).flatMap(AppTheme.init(rawValue:)) ?? .system
        animationsEnabled = defaults.object(forKey: Self.animationsKey) as? Bool ?? true
        hapticsEnabled = defaults.object(forKey: Self.hapticsKey) as? Bool ?? true
        cardShadowStyle = defaults.string(forKey: Self.cardShadowStyleKey)
            .flatMap(DboardCardShadowStyle.init(rawValue:)) ?? .default
    }

    func allowsMotion(systemReduceMotion: Bool) -> Bool { animationsEnabled && !systemReduceMotion }
}
