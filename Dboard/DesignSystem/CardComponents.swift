import SwiftUI

struct CardSurface<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dboardCardShadowStyle) private var globalShadowStyle
    let state: CardVisualState
    let accent: SemanticColor?
    let material: MaterialStyle
    let shadowStyle: DboardCardShadowStyle?
    @ViewBuilder let content: Content

    init(
        state: CardVisualState = .inactive,
        accent: SemanticColor? = nil,
        material: MaterialStyle = .standard,
        shadowStyle: DboardCardShadowStyle? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.state = state
        self.accent = accent
        self.material = material
        self.shadowStyle = shadowStyle
        self.content = content()
    }

    var body: some View {
        content
            .padding(LayoutTokens.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background, in: .rect(cornerRadius: LayoutTokens.cardRadius))
            .overlay { surfaceSheen }
            .overlay {
                RoundedRectangle(cornerRadius: LayoutTokens.cardRadius)
                    .strokeBorder(borderColor, lineWidth: state == .active ? 1.25 : 0.7)
            }
            .overlay { edgeTreatment }
            .shadow(
                color: .black.opacity(shadowTokens.shadowOpacity),
                radius: shadowTokens.shadowRadius,
                x: shadowTokens.shadowX,
                y: shadowTokens.shadowY
            )
            .opacity(state == .unavailable ? 0.62 : 1)
            .accessibilityElement(children: .contain)
    }

    private var background: AnyShapeStyle {
        switch material.resolved(reduceTransparency: reduceTransparency) {
        case .opaque: AnyShapeStyle(Color(uiColor: .secondarySystemBackground))
        case .regularMaterial: AnyShapeStyle(.regularMaterial)
        case .thinMaterial: AnyShapeStyle(.thinMaterial)
        }
    }

    private var borderColor: Color {
        if state == .active, let accent { return accent.color(for: colorScheme).opacity(0.58) }
        return Color.primary.opacity(shadowTokens.borderOpacity)
    }

    @ViewBuilder
    private var surfaceSheen: some View {
        RoundedRectangle(cornerRadius: LayoutTokens.cardRadius)
            .fill(
                LinearGradient(
                    colors: [
                        Color.white.opacity(shadowTokens.surfaceSheenOpacity),
                        Color.clear,
                        Color.black.opacity(shadowTokens.surfaceSheenOpacity * 0.45)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var edgeTreatment: some View {
        RoundedRectangle(cornerRadius: LayoutTokens.cardRadius)
            .strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(shadowTokens.topEdgeOpacity),
                        Color.clear,
                        Color.black.opacity(shadowTokens.bottomEdgeOpacity)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 1
            )
            .overlay {
                RoundedRectangle(cornerRadius: LayoutTokens.cardRadius - 1)
                    .inset(by: 1)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(shadowTokens.innerHighlightOpacity),
                                Color.clear
                            ],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: 0.75
                    )
            }
            .allowsHitTesting(false)
    }

    private var shadowTokens: CardShadowTokens {
        DboardCardShadowStyle.resolved(global: globalShadowStyle, override: shadowStyle).tokens(
            for: colorScheme,
            reduceTransparency: reduceTransparency,
            increaseContrast: colorSchemeContrast == .increased
        )
    }
}

struct CardHeader: View {
    let title: String; let subtitle: String?; let icon: DboardIcon; let accent: SemanticColor
    init(_ title: String, subtitle: String? = nil, symbol: String, accent: SemanticColor = .neutral) {
        self.title = title; self.subtitle = subtitle; self.icon = .system(symbol); self.accent = accent
    }
    init(_ title: String, subtitle: String? = nil, icon: DboardIcon, accent: SemanticColor = .neutral) {
        self.title = title; self.subtitle = subtitle; self.icon = icon; self.accent = accent
    }
    var body: some View {
        HStack(spacing: 12) {
            DboardIconView(icon: icon, semanticColor: accent, state: .active, accessibilityLabel: title)
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
        }.accessibilityElement(children: .combine)
    }
}

struct CardStatus: View {
    let text: String; let symbol: String; let color: SemanticColor
    var body: some View {
        HStack(spacing: 5) {
            DboardIconView(icon: .system(symbol), size: .small, semanticColor: color, state: .active, accessibilityLabel: text)
            Text(text)
        }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 6).background(.thinMaterial, in: .capsule)
            .accessibilityLabel(text)
    }
}

#Preview("Cartes") {
    AppBackground { VStack {
        CardSurface(state: .active, accent: .lighting) { CardHeader("Salon", subtitle: "3 éclairages", symbol: "lightbulb.fill", accent: .lighting) }
        CardSurface(state: .unavailable) { CardStatus(text: "Indisponible", symbol: "wifi.slash", color: .warning) }
    }.padding() }
}
