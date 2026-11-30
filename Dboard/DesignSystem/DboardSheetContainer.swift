import SwiftUI

struct DboardSheetContainer<Content: View, LeadingActions: View, TrailingActions: View>: View {
    @Environment(\.dismiss) private var dismiss

    private let title: String
    private let content: Content
    private let leadingActions: LeadingActions
    private let trailingActions: TrailingActions

    init(
        title: String,
        @ViewBuilder content: () -> Content,
        @ViewBuilder leadingActions: () -> LeadingActions,
        @ViewBuilder trailingActions: () -> TrailingActions
    ) {
        self.title = title
        self.content = content()
        self.leadingActions = leadingActions()
        self.trailingActions = trailingActions()
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        leadingActions
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        trailingActions
                        Button("Fermer", systemImage: "xmark") {
                            dismiss()
                        }
                        .labelStyle(.iconOnly)
                    }
                }
        }
    }
}

extension DboardSheetContainer where LeadingActions == EmptyView, TrailingActions == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, content: content, leadingActions: { EmptyView() }, trailingActions: { EmptyView() })
    }
}
