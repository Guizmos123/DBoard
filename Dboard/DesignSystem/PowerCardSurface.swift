import SwiftUI

/// The same native glass surface for lighting cards and identified outlet cards.
struct PowerCardSurface<Content: View>: View {
    let isOn: Bool
    let isUnavailable: Bool
    let tint: Color
    var contentPadding: CGFloat = LayoutTokens.cardPadding
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(contentPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(
                isOn ? .regular.tint(tint.opacity(0.35)) : .regular,
                in: .rect(cornerRadius: LayoutTokens.cardRadius)
            )
            .opacity(isUnavailable ? 0.62 : 1)
            .accessibilityElement(children: .contain)
    }
}
