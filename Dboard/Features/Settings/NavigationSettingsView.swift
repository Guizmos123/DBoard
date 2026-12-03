import SwiftUI

struct NavigationSettingsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.colorScheme) private var colorScheme
    @State private var displayedError: String?
    @State private var editMode: EditMode = .inactive

    var body: some View {
        let pages = container.pageStore.orderedPages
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
                ForEach(pages) { page in
                    pageRow(page)
                        .moveDisabled(page.isHome)
                }
                .onMove { source, destination in
                    movePages(pages.map(\.id), from: source, to: destination)
                }
            } header: {
                Text("Pages")
            } footer: {
                Text("Jusqu’à cinq pages apparaissent directement. Au-delà, les quatre premières et l’accès Plus sont affichés ; les autres pages visibles restent accessibles dans Plus.")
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
        .environment(\.editMode, $editMode)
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
            Toggle("Afficher \(page.title) dans la navigation", isOn: visibilityBinding(for: page))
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

    private func movePages(_ ids: [String], from source: IndexSet, to destination: Int) {
        guard !source.isEmpty, source.allSatisfy(ids.indices.contains), !source.contains(0),
              (0...ids.count).contains(destination) else { return }
        var order = ids
        order.move(fromOffsets: source, toOffset: max(1, destination))
        guard order != ids else { return }
        perform { try container.pageStore.setOrder(order) }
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
