import SwiftUI

nonisolated struct AppVersion: Equatable, Sendable {
    let version: String
    let build: String

    static var current: AppVersion {
        AppVersion(
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—",
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        )
    }

    var shortDescription: String { version }
    var fullDescription: String { "Version \(version) (\(build))" }
}

struct AboutView: View {
    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    DboardIconView(
                        icon: .system("house.fill"),
                        size: .large,
                        semanticColor: .climate,
                        state: .active,
                        accessibilityLabel: "Dboard"
                    )
                    Text("Dboard").font(.title2.bold())
                    Text("Votre maison, simplement.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .accessibilityElement(children: .combine)
            }

            Section("Application") {
                LabeledContent("Version", value: AppVersion.current.version)
                LabeledContent("Build", value: AppVersion.current.build)
            }

            Section {
                Text("Dboard est une application native conçue pour piloter une installation Home Assistant personnelle.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("À propos")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview("Clair") {
    NavigationStack { AboutView() }.preferredColorScheme(.light)
}

#Preview("Sombre") {
    NavigationStack { AboutView() }.preferredColorScheme(.dark)
}
