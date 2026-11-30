import SwiftUI

struct AppearanceSettingsView: View {
    @Environment(AppContainer.self) private var container

    var body: some View {
        @Bindable var themeManager = container.themeManager

        Form {
            Section("Thème") {
                Picker("Apparence", selection: $themeManager.theme) {
                    ForEach(AppTheme.allCases) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
                .pickerStyle(.inline)
            }

            Section("Animations et interactions") {
                Toggle("Animations non essentielles", isOn: $themeManager.animationsEnabled)
                Toggle("Retours haptiques", isOn: $themeManager.hapticsEnabled)
            }
        }
        .navigationTitle("Apparence")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview("Clair") {
    NavigationStack { AppearanceSettingsView() }
        .environment(AppContainer()).preferredColorScheme(.light)
}

#Preview("Sombre") {
    NavigationStack { AppearanceSettingsView() }
        .environment(AppContainer()).preferredColorScheme(.dark)
}
