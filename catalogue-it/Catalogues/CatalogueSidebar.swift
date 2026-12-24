//
//  CatalogueSidebar.swift
//  catalogue-it
//

#if !os(macOS)
import SwiftUI
import SwiftData

// MARK: - Catalogue Sidebar (iOS / iPadOS)

/// Rows are `NavigationLink(value:)`s, not `List(selection:)`: the items screen is pushed
/// within this column (see `ContentView`). The link is an invisible sibling behind the card,
/// which avoids a chevron yet keeps the row tappable with swipe actions and reordering intact.
struct CatalogueSidebar: View {
    let catalogues: [Catalogue]
    let onEdit: (Catalogue) -> Void
    let onDelete: (Catalogue) -> Void
    let onMove: (IndexSet, Int) -> Void

    /// Captured on tap, so the sheet keeps its content if the status clears while it's open.
    @State private var shownProblem: SyncProblem?
    @State private var footerGap: CGFloat = 0

    var body: some View {
        // Clear row backgrounds hand the whole row rect to the card. `listRowSpacing` rather than
        // insets keeps the swipe buttons flush with the card edges.
        List {
            ForEach(catalogues) { catalogue in
                row(catalogue)
            }
            .onMove(perform: onMove)

            if !catalogues.isEmpty { footer }
        }
        .listStyle(.plain)
        .bottomAlignsFooter(gap: $footerGap)
        .listRowSpacing(AppConstants.CatalogueCard.rowSpacing)
        .contentMargins(.vertical, AppConstants.CatalogueCard.rowSpacing, for: .scrollContent)
        .sheet(item: $shownProblem) { SyncDiagnosticsView(problem: $0) }
    }

    /// Rows, not a bottom inset: the coloured cards would scroll behind the text. At most one of
    /// them shows at a time, so each carries the gap.
    @ViewBuilder
    private var footer: some View {
        let status = CloudKitSyncMonitor.shared.status

        SyncStatusBar(status: status) {
            if case .failed(let problem) = status { shownProblem = problem }
        }
        .padding(.top, footerGap)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        SyncOffNotice()
            .padding(.top, footerGap)
    }

    @ViewBuilder
    private func row(_ catalogue: Catalogue) -> some View {
        CatalogueDropRow(catalogue: catalogue)
            .background {
                NavigationLink(value: catalogue) { EmptyView() }
                    .opacity(0)
            }
            // The reorder lift otherwise snapshots the whole row rect, insets included.
            .contentShape(
                .dragPreview,
                RoundedRectangle(cornerRadius: AppConstants.CornerRadius.card, style: .continuous)
            )
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(
                EdgeInsets(
                    top: 0,
                    leading: AppConstants.CatalogueCard.horizontalInset,
                    bottom: 0,
                    trailing: AppConstants.CatalogueCard.horizontalInset
                )
            )
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button {
                    onEdit(catalogue)
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .tint(.blue)

                // Not `role: .destructive`: in a swipe action that removes the row at once, before the
                // confirmation dialog is answered.
                Button {
                    onDelete(catalogue)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .tint(.red)
            }
    }
}

// MARK: - Drop Row

/// A card that takes a spreadsheet or Data file dropped onto it, outlined while one is over it.
private struct CatalogueDropRow: View {
    let catalogue: Catalogue
    @State private var isTargeted = false

    var body: some View {
        CatalogueCardView(catalogue: catalogue)
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: AppConstants.CornerRadius.card, style: .continuous)
                        .strokeBorder(.tint, lineWidth: 3)
                }
            }
            .importDropTarget(into: .existing(catalogue.persistentModelID), isTargeted: $isTargeted)
    }
}
#endif
