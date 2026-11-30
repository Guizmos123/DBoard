import SwiftUI

/// Back control for fixed pages opened from More.
struct DboardPageHeader: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if router.selectedTab == .more && !router.morePath.isEmpty {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").frame(width: 28, height: 28)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .frame(width: 44, height: 44)
                .accessibilityLabel("Retour à Plus")
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }
}

/// Compact heading for native pinned sections; protection stays behind the title only.
struct DboardSectionHeader: View {
    @Environment(\.dashboardAmbience) private var ambience
    @Environment(\.isPresented) private var isPresented
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let title: String

    private var needsProtection: Bool {
        ambience?.artwork != nil && !isPresented && !reduceTransparency
    }

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(needsProtection ? Color.primary : Color.secondary)
            .background {
                if needsProtection {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.regularMaterial)
                        .overlay {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color(uiColor: .systemBackground).opacity(contrast == .increased ? 0.85 : 0.60))
                        }
                        .padding(.horizontal, -6)
                        .padding(.vertical, -3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .accessibilityAddTraits(.isHeader)
    }
}
