import SwiftUI

nonisolated enum DboardCardShadowStyle: String, Codable, CaseIterable, Sendable {
    case diffuseGlass
    case pureGlass
    case raised

    static let `default`: Self = .diffuseGlass

    var displayName: String {
        switch self {
        case .diffuseGlass: "Diffuse Glass"
        case .pureGlass: "Pure Glass"
        case .raised: "Relief physique"
        }
    }

    var description: String {
        switch self {
        case .diffuseGlass: "Une ombre douce et diffuse, équilibrée pour tous les thèmes."
        case .pureGlass: "Une surface vitrée presque sans ombre, soulignée par ses reflets."
        case .raised: "Une ombre plus courte et marquée, comme une carte physiquement surélevée."
        }
    }

    static func resolved(global: Self, override: Self?) -> Self {
        override ?? global
    }

    func tokens(
        for colorScheme: ColorScheme,
        reduceTransparency: Bool = false,
        increaseContrast: Bool = false
    ) -> CardShadowTokens {
        let isDark = colorScheme == .dark
        let contrastBoost = increaseContrast ? 0.08 : 0
        let opaqueBoost = reduceTransparency ? 0.04 : 0

        switch self {
        case .diffuseGlass:
            return CardShadowTokens(
                shadowOpacity: isDark ? 0.07 : 0.10,
                shadowRadius: 13, shadowX: 0, shadowY: 2,
                borderOpacity: (isDark ? 0.18 : 0.12) + contrastBoost + opaqueBoost,
                topEdgeOpacity: isDark ? 0.12 : 0.16,
                bottomEdgeOpacity: isDark ? 0.08 : 0.04,
                innerHighlightOpacity: isDark ? 0.025 : 0.04,
                surfaceSheenOpacity: isDark ? 0.025 : 0.035
            )
        case .pureGlass:
            return CardShadowTokens(
                shadowOpacity: isDark ? 0 : 0.006,
                shadowRadius: 1, shadowX: 0, shadowY: 0,
                borderOpacity: (isDark ? 0.16 : 0.12) + contrastBoost + opaqueBoost,
                topEdgeOpacity: isDark ? 0.28 : 0.38,
                bottomEdgeOpacity: isDark ? 0.14 : 0.08,
                innerHighlightOpacity: isDark ? 0.10 : 0.15,
                surfaceSheenOpacity: isDark ? 0.055 : 0.075
            )
        case .raised:
            return CardShadowTokens(
                shadowOpacity: isDark ? 0.09 : 0.14,
                shadowRadius: 5, shadowX: 0, shadowY: 4,
                borderOpacity: (isDark ? 0.18 : 0.14) + contrastBoost + opaqueBoost,
                topEdgeOpacity: isDark ? 0.24 : 0.30,
                bottomEdgeOpacity: isDark ? 0.20 : 0.16,
                innerHighlightOpacity: isDark ? 0.08 : 0.10,
                surfaceSheenOpacity: isDark ? 0.035 : 0.055
            )
        }
    }
}

private struct CardShadowStyleEnvironmentKey: EnvironmentKey {
    static let defaultValue = DboardCardShadowStyle.default
}

extension EnvironmentValues {
    var dboardCardShadowStyle: DboardCardShadowStyle {
        get { self[CardShadowStyleEnvironmentKey.self] }
        set { self[CardShadowStyleEnvironmentKey.self] = newValue }
    }
}

nonisolated struct CardShadowTokens: Equatable, Sendable {
    let shadowOpacity: Double
    let shadowRadius: CGFloat
    let shadowX: CGFloat
    let shadowY: CGFloat
    let borderOpacity: Double
    let topEdgeOpacity: Double
    let bottomEdgeOpacity: Double
    let innerHighlightOpacity: Double
    let surfaceSheenOpacity: Double
}
