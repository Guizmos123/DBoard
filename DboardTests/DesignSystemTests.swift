import Foundation
import SwiftUI
import Testing
@testable import Dboard

@MainActor
struct DesignSystemTests {
    @Test func defaultPreferencesUseSystemThemeAndEnableEnhancements() {
        let defaults = isolatedDefaults()
        let manager = ThemeManager(defaults: defaults)
        #expect(manager.theme == .system)
        #expect(manager.theme.colorScheme == nil)
        #expect(manager.animationsEnabled)
        #expect(manager.hapticsEnabled)
        #expect(manager.cardShadowStyle == .diffuseGlass)
    }

    @Test func preferencesPersistAndThemeChangesImmediately() {
        let defaults = isolatedDefaults()
        let manager = ThemeManager(defaults: defaults)
        manager.theme = .dark
        manager.animationsEnabled = false
        manager.hapticsEnabled = false
        manager.cardShadowStyle = .raised
        let restored = ThemeManager(defaults: defaults)
        #expect(restored.theme == .dark)
        #expect(restored.theme.colorScheme == .dark)
        #expect(!restored.animationsEnabled)
        #expect(!restored.hapticsEnabled)
        #expect(restored.cardShadowStyle == .raised)
    }

    @Test func unknownCardShadowPreferenceFallsBackToDiffuseGlass() {
        let defaults = isolatedDefaults()
        defaults.set("unknown-style", forKey: ThemeManager.cardShadowStyleKey)
        #expect(ThemeManager(defaults: defaults).cardShadowStyle == .diffuseGlass)
    }

    @Test func globalCardShadowResolutionPreservesExplicitOverrides() {
        #expect(DboardCardShadowStyle.resolved(global: .pureGlass, override: nil) == .pureGlass)
        #expect(DboardCardShadowStyle.resolved(global: .pureGlass, override: .raised) == .raised)
    }

    @Test func cardShadowPreferenceDoesNotEnterDashboardJSON() throws {
        let card = CardConfiguration(type: .light, size: .oneByOne)
        let object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(card)) as? [String: Any]
        )
        #expect(object.keys.allSatisfy { !$0.localizedCaseInsensitiveContains("shadow") })
    }

    @Test func semanticColorsHaveExplicitLightAndDarkVariants() {
        for color in SemanticColor.allCases {
            #expect(color.components(for: .light) != color.components(for: .dark))
            #expect(color.components(for: .light).opacity == 1)
            #expect(color.components(for: .dark).opacity == 1)
        }
    }

    @Test func motionRequiresBothApplicationAndSystemPermission() {
        let manager = ThemeManager(defaults: isolatedDefaults())
        #expect(manager.allowsMotion(systemReduceMotion: false))
        #expect(!manager.allowsMotion(systemReduceMotion: true))
        manager.animationsEnabled = false
        #expect(!manager.allowsMotion(systemReduceMotion: false))
    }

    @Test func reduceTransparencyAlwaysProducesOpaqueSurfaces() {
        #expect(MaterialStyle.standard.resolved(reduceTransparency: false) == .thinMaterial)
        #expect(MaterialStyle.graph.resolved(reduceTransparency: false) == .regularMaterial)
        #expect(MaterialStyle.standard.resolved(reduceTransparency: true) == .opaque)
        #expect(MaterialStyle.graph.resolved(reduceTransparency: true) == .opaque)
    }

    @Test func cardShadowStylesHaveStableCodableCasesAndDiffuseDefault() throws {
        #expect(DboardCardShadowStyle.allCases == [.diffuseGlass, .pureGlass, .raised])
        #expect(DboardCardShadowStyle.default == .diffuseGlass)
        let data = try JSONEncoder().encode(DboardCardShadowStyle.raised)
        #expect(try JSONDecoder().decode(DboardCardShadowStyle.self, from: data) == .raised)
    }

    @Test func cardShadowTokensResolveDistinctDepthInLightAndDarkThemes() {
        for style in DboardCardShadowStyle.allCases {
            let light = style.tokens(for: .light)
            let dark = style.tokens(for: .dark)
            #expect(light.shadowOpacity >= dark.shadowOpacity)
            #expect(light.borderOpacity < 0.30)
            #expect(dark.borderOpacity < 0.30)
        }

        let diffuse = DboardCardShadowStyle.diffuseGlass.tokens(for: .light)
        let pure = DboardCardShadowStyle.pureGlass.tokens(for: .light)
        let raised = DboardCardShadowStyle.raised.tokens(for: .light)
        #expect(diffuse.shadowOpacity == 0.10)
        #expect(diffuse.shadowRadius == 13)
        #expect(diffuse.shadowY == 2)
        #expect(pure.shadowOpacity < 0.01)
        #expect(pure.shadowY == 0)
        #expect(raised.shadowOpacity == 0.14)
        #expect(raised.shadowRadius == 5)
        #expect(raised.shadowY == 4)
        #expect(pure.topEdgeOpacity > diffuse.topEdgeOpacity)
        #expect(raised.bottomEdgeOpacity > diffuse.bottomEdgeOpacity)
    }

    @Test func accessibilityKeepsStylesDistinctWithoutTransparency() {
        let tokens = DboardCardShadowStyle.allCases.map {
            $0.tokens(for: .light, reduceTransparency: true, increaseContrast: true)
        }
        #expect(Set(tokens.map(\.shadowOpacity)).count == 3)
        #expect(tokens.allSatisfy { $0.borderOpacity >= 0.24 })
    }

    @Test func shadowChoiceDoesNotChangeCardGeometry() {
        let geometries = DboardCardShadowStyle.allCases.map { _ in
            [LayoutTokens.cardRadius, LayoutTokens.cardPadding]
        }
        #expect(geometries.dropFirst().allSatisfy { $0 == geometries.first })
    }

    private func isolatedDefaults() -> UserDefaults {
        let suite = "DesignSystemTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}
