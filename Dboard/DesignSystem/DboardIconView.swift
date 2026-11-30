import SwiftUI

nonisolated enum DboardIconSize: CGFloat, Sendable { case small = 16, regular = 22, large = 30 }
nonisolated enum DboardIconState: Sendable { case active, inactive, unavailable }
nonisolated enum DboardIconVariant: Sendable { case none, fill }

struct DboardIconView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let icon: DboardIcon
    var size: DboardIconSize = .regular
    var semanticColor: SemanticColor = .neutral
    var explicitColor: Color?
    var state: DboardIconState = .inactive
    var variant: DboardIconVariant = .none
    let accessibilityLabel: String

    var body: some View {
        resolvedImage
            .resizable()
            .scaledToFit()
            .symbolRenderingMode(.monochrome)
            .symbolVariant(variant == .fill ? .fill : .none)
            .foregroundStyle(displayColor)
            .frame(width: size.rawValue, height: size.rawValue)
            .opacity(state == .unavailable ? 0.46 : 1)
            .animation(reduceMotion ? nil : AnimationTokens.state, value: state)
            .accessibilityLabel(accessibilityLabel)
    }

    private var resolvedImage: Image {
        switch validatedIcon {
        case let .system(name): Image(systemName: name)
        case let .material(name):
            Image(MaterialIconCatalog.assetName(for: name)!)
        }
    }

    private var validatedIcon: DboardIcon {
        switch icon {
        case let .system(name): name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .fallback : icon
        case let .material(name): MaterialIconCatalog.contains(name) ? icon : .fallback
        }
    }

    private var displayColor: Color {
        if state == .inactive || state == .unavailable { return SemanticColor.neutral.color(for: colorScheme) }
        return explicitColor ?? semanticColor.color(for: colorScheme)
    }
}

#Preview("Icônes clair") {
    HStack(spacing: 24) {
        DboardIconView(icon: .system("lightbulb.fill"), semanticColor: .lighting, state: .active, accessibilityLabel: "Éclairage")
        DboardIconView(icon: .material("mdi:garage"), state: .inactive, accessibilityLabel: "Garage")
        DboardIconView(icon: .material("inconnue"), state: .unavailable, accessibilityLabel: "Inconnue")
    }.padding().preferredColorScheme(.light)
}

#Preview("Icônes sombre") {
    HStack(spacing: 24) {
        DboardIconView(icon: .material("heat-pump"), semanticColor: .climate, state: .active, accessibilityLabel: "Pompe à chaleur")
        DboardIconView(icon: .material("gate"), semanticColor: .secure, state: .active, accessibilityLabel: "Portail")
    }.padding().preferredColorScheme(.dark)
}
