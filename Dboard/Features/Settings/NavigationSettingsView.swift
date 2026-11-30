import SwiftUI

struct NavigationSettingsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.colorScheme) private var colorScheme
    @State private var displayedError: String?
    @State private var showsMorePages = false

    var body: some View {
        List {
            if let loadError = container.pageStore.loadError {
                Section("Configuration") {
                    Label(loadError.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(SemanticColor.warning.color(for: colorScheme))
                    Text("Les données enregistrées sont conservées. Les modifications de navigation sont indisponibles tant que cette configuration ne peut pas être lue.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }

            Section {
                ForEach(container.pageStore.orderedPages) { page in
                    pageRow(page)
                        .moveDisabled(page.isHome)
                }
                .onMove(perform: movePages)
            } header: {
                Text("Pages")
            } footer: {
                Text("Accueil reste toujours directement accessible. Les pages masquées de la barre et les onglets supplémentaires restent accessibles dans Plus. Si Autres est masqué, cet accès est disponible ici.")
            }

            if !container.pageStore.navigationLayout.showsMoreTab,
               !container.pageStore.navigationLayout.overflowPages.isEmpty {
                Section {
                    Button("Plus — toutes les autres pages", systemImage: "ellipsis") {
                        router.morePath = []
                        showsMorePages = true
                    }
                }
            }

            Section {
                Button("Rétablir l’ordre initial", systemImage: "arrow.counterclockwise") {
                    perform { try container.pageStore.restoreDefaultOrder() }
                }
            }
        }
        .navigationTitle("Navigation")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
        }
        .sheet(isPresented: $showsMorePages, onDismiss: { router.morePath = [] }) {
            MorePagesView(isPresentedAsSheet: true)
        }
        .alert("Impossible d’enregistrer", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: { Text(displayedError ?? "Erreur inconnue") }
    }

    @ViewBuilder
    private func pageRow(_ page: DashboardPage) -> some View {
        HStack(spacing: 12) {
            DboardIconView(
                icon: page.icon, size: .regular, semanticColor: .neutral,
                state: page.isVisible ? .active : .inactive,
                accessibilityLabel: page.title
            )
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(page.title)
                Text(page.isHome ? "Obligatoire" : "Page fixe")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)
            Toggle("Afficher \(page.title) dans la barre", isOn: visibilityBinding(for: page))
                .labelsHidden()
                .disabled(page.isHome)
        }
    }

    private func visibilityBinding(for page: DashboardPage) -> Binding<Bool> {
        Binding(
            get: { container.pageStore.pages.first(where: { $0.id == page.id })?.isVisible ?? false },
            set: { visible in
                perform { try container.pageStore.setVisibility(of: page.id, isVisible: visible) }
            }
        )
    }

    private func movePages(from source: IndexSet, to destination: Int) {
        perform { try container.pageStore.move(fromOffsets: source, toOffset: destination) }
    }

    private func perform(_ action: () throws -> Void) {
        let previousLayout = container.pageStore.navigationLayout
        do {
            try action()
            router.reconcile(with: container.pageStore.navigationLayout, previousLayout: previousLayout)
        } catch {
            displayedError = error.localizedDescription
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { displayedError != nil }, set: { if !$0 { displayedError = nil } })
    }
}

#Preview("Clair") {
    NavigationStack { NavigationSettingsView() }
        .environment(AppContainer()).environment(AppRouter()).preferredColorScheme(.light)
}

#Preview("Sombre") {
    NavigationStack { NavigationSettingsView() }
        .environment(AppContainer()).environment(AppRouter()).preferredColorScheme(.dark)
}
