import SwiftUI

struct NavigationSettingsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.colorScheme) private var colorScheme
    #if DEBUG
    @Environment(\.editMode) private var diagnosticEditMode
    #endif
    @State private var displayedError: String?
    @State private var displayedIDs: [String] = []
    @State private var hasUnsavedOrder = false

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
                ForEach(displayedIDs, id: \.self) { id in
                    if let page = container.pageStore.pages.first(where: { $0.id == id }) {
                        pageRow(page)
                            .moveDisabled(page.isHome)
                    }
                }
                .onMove(perform: movePages)
            } header: {
                Text("Pages")
            } footer: {
                Text("Jusqu’à cinq pages apparaissent directement. Au-delà, les quatre premières et l’accès Plus sont affichés ; les autres pages visibles restent accessibles dans Plus.")
            }

            Section {
                Button("Rétablir l’ordre initial", systemImage: "arrow.counterclockwise") {
                    if perform({ try container.pageStore.restoreDefaultOrder() }) {
                        hasUnsavedOrder = false
                        displayedIDs = storedIDs
                    }
                }
            }
        }
        .onAppear {
            #if DEBUG
            traceNativeMove("pages appear before=\(displayedIDs) stored=\(storedIDs) dirty=\(hasUnsavedOrder)")
            #endif
            if !hasUnsavedOrder { displayedIDs = storedIDs }
        }
        #if DEBUG
        .onDisappear { traceNativeMove("pages disappear") }
        .onChange(of: displayedIDs) { _, ids in traceNativeMove("pages list data=\(ids)") }
        .onChange(of: diagnosticEditMode?.wrappedValue) { _, mode in
            traceNativeMove("pages editMode=\(String(describing: mode))")
        }
        #endif
        .onChange(of: storedIDs) { _, ids in
            #if DEBUG
            traceNativeMove("pages storedIDs changed=\(ids) displayed=\(displayedIDs) dirty=\(hasUnsavedOrder)")
            #endif
            if !hasUnsavedOrder, displayedIDs != ids { displayedIDs = ids }
        }
        .navigationTitle("Navigation")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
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

    private var storedIDs: [String] { container.pageStore.orderedPages.map(\.id) }

    private func movePages(from source: IndexSet, to destination: Int) {
        #if DEBUG
        traceNativeMove("pages callback source=\(Array(source)) destination=\(destination) before=\(displayedIDs) editMode=\(String(describing: diagnosticEditMode?.wrappedValue))")
        #endif
        guard source.allSatisfy(displayedIDs.indices.contains), !source.contains(0),
              (0...displayedIDs.count).contains(destination) else {
            #if DEBUG
            traceNativeMove("pages guard rejected")
            #endif
            return
        }
        var proposed = displayedIDs
        proposed.move(fromOffsets: source, toOffset: max(1, destination))
        #if DEBUG
        traceNativeMove("pages proposed=\(proposed)")
        #endif
        displayedIDs = proposed
        hasUnsavedOrder = true
        if perform({ try container.pageStore.setOrder(proposed) }) {
            hasUnsavedOrder = false
        } else {
            displayedError = (displayedError ?? "Erreur inconnue")
                + " L’ordre affiché n’a pas été confirmé comme sauvegardé."
        }
    }

    @discardableResult
    private func perform(_ action: () throws -> Void) -> Bool {
        let previousLayout = container.pageStore.navigationLayout
        do {
            try action()
            #if DEBUG
            traceNativeMove("settings action accepted stored=\(storedIDs) revision=\(container.pageStore.persistenceRevision) reconcile begins")
            #endif
            router.reconcile(with: container.pageStore.navigationLayout, previousLayout: previousLayout)
            #if DEBUG
            traceNativeMove("settings reconcile ended tab=\(router.selectedTab) sheet=\(router.isPresentingSettings)")
            #endif
            return true
        } catch {
            #if DEBUG
            traceNativeMove("settings action failed: \(error.localizedDescription)")
            #endif
            displayedError = error.localizedDescription
            return false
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

#if DEBUG
@MainActor
func traceNativeMove(_ message: @autoclosure () -> String) {
    guard ProcessInfo.processInfo.arguments.contains("-DboardNativeMoveAudit") else { return }
    print("[NativeMove] \(ProcessInfo.processInfo.systemUptime) \(message())")
}
#endif
