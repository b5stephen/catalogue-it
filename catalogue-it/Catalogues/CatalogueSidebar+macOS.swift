//
//  CatalogueSidebar+macOS.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData

// MARK: - Catalogue Sidebar (macOS)

struct MacCatalogueSidebar: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.undoManager) private var undoManager
    let catalogues: [Catalogue]
    @Binding var selectedCatalogue: Catalogue?
    let onNew: () -> Void
    let onEdit: (Catalogue) -> Void
    let onDelete: (Catalogue) -> Void
    let onMove: (IndexSet, Int) -> Void

    /// Spring-loading, as in Finder: a drag held over a catalogue opens it, so the rows can be
    /// dropped in its table instead.
    @State private var springTask: Task<Void, Never>?
    /// Captured on click, so the sheet keeps its content if the status clears while it's open.
    @State private var shownProblem: SyncProblem?
    @State private var footerGap: CGFloat = 0

    var body: some View {
        // No `List(selection:)`: its highlight draws behind the card whatever the row background,
        // so selection is drawn by `MacSidebarCard`, set by click and arrow keys.
        List {
            ForEach(catalogues) { catalogue in
                MacSidebarCard(catalogue: catalogue, isSelected: catalogue == selectedCatalogue)
                    .onTapGesture { selectedCatalogue = catalogue }
                    // The tap gesture isn't the combined element's AXPress.
                    .accessibilityAction { selectedCatalogue = catalogue }
                    .accessibilityAddTraits(.isButton)
                    .listRowSeparator(.hidden)
                    .listRowInsets(
                        EdgeInsets(
                            top: MacSidebarCard.verticalInset,
                            leading: AppConstants.CatalogueCard.horizontalInset,
                            bottom: MacSidebarCard.verticalInset,
                            trailing: AppConstants.CatalogueCard.horizontalInset
                        )
                    )
                    .dropDestination(for: MacItemDrag.self) { drags, _ in
                        springTask?.cancel()
                        return copy(drags.flatMap(\.ids), to: catalogue)
                    } isTargeted: { targeted in
                        springTask?.cancel()
                        guard targeted, catalogue != selectedCatalogue else { return }
                        springTask = Task {
                            try? await Task.sleep(for: .milliseconds(900))
                            guard !Task.isCancelled else { return }
                            selectedCatalogue = catalogue
                        }
                    }
                    .contextMenu {
                        Button("Edit Catalogue…", systemImage: "pencil") { onEdit(catalogue) }
                        Divider()
                        Button("Delete Catalogue…", systemImage: "trash", role: .destructive) { onDelete(catalogue) }
                    }
            }
            .onMove(perform: onMove)

            if !catalogues.isEmpty { footer }
        }
        .listStyle(.sidebar)
        .bottomAlignsFooter(gap: $footerGap)
        .focusable()
        .focusEffectDisabled()
        .onMoveCommand(perform: moveSelection)
        .sheet(item: $shownProblem) { SyncDiagnosticsView(problem: $0) }
        .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 340)
    }

    /// Rows, not a bottom inset: the coloured cards would scroll behind the text.
    @ViewBuilder
    private var footer: some View {
        let status = CloudKitSyncMonitor.shared.status

        Button("New Catalogue", systemImage: "plus.circle", action: onNew)
            .buttonStyle(.borderless)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .padding(.top, footerGap)
            .listRowSeparator(.hidden)
        SyncStatusBar(status: status) {
            if case .failed(let problem) = status { shownProblem = problem }
        }
        .listRowSeparator(.hidden)
        SyncOffNotice()
    }

    private func moveSelection(_ direction: MoveCommandDirection) {
        let offset = switch direction {
        case .up: -1
        case .down: 1
        default: 0
        }
        guard offset != 0, !catalogues.isEmpty else { return }
        let current = selectedCatalogue.flatMap { catalogues.firstIndex(of: $0) }
        let next = current.map { min(max($0 + offset, 0), catalogues.count - 1) } ?? 0
        selectedCatalogue = catalogues[next]
    }

    /// Items dropped on their own catalogue are refused: a copy there is Duplicate's job.
    private func copy(_ ids: [PersistentIdentifier], to target: Catalogue) -> Bool {
        let sources = ids.compactMap { modelContext.model(for: $0) as? CatalogueItem }
            .filter { $0.deletedDate == nil && $0.catalogue != nil && $0.catalogue != target }
        guard !sources.isEmpty else { return false }
        return (try? ItemCreationService.copy(sources, to: target, context: modelContext, undoManager: undoManager)) != nil
    }
}


// MARK: - Selection

/// The card is already coloured, so selection can't be a fill. `.accentRing` sits outside the
/// card in the accent colour, as Photos and Finder's icon view do; `.edgeBar` is a pill inside it.
private enum MacCardSelectionStyle {
    case accentRing
    case edgeBar
}

private struct MacSidebarCard: View {
    static let style: MacCardSelectionStyle = .accentRing
    static let ringWidth: CGFloat = 2
    static let ringGap: CGFloat = 2
    /// Reserved on every card, so a selected card isn't a different size from its neighbours.
    static var ringPadding: CGFloat { style == .accentRing ? ringWidth + ringGap : 0 }
    static var verticalInset: CGFloat {
        max(0, AppConstants.CatalogueCard.rowSpacing / 2 - ringPadding)
    }

    @Environment(\.appearsActive) private var appearsActive
    let catalogue: Catalogue
    let isSelected: Bool

    var body: some View {
        CatalogueCardView(catalogue: catalogue)
            .padding(Self.ringPadding)
            .overlay {
                if Self.style == .accentRing, isSelected {
                    // Concentric with the card: its radius plus the padding.
                    RoundedRectangle(
                        cornerRadius: AppConstants.CatalogueCard.cornerRadius + Self.ringPadding,
                        style: .continuous
                    )
                    // Grey in a background window, as system selection is.
                    .strokeBorder(appearsActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary), lineWidth: Self.ringWidth)
                }
            }
            .overlay(alignment: .trailing) {
                if Self.style == .edgeBar, isSelected {
                    Capsule()
                        .fill(.white)
                        .frame(width: 4, height: 22)
                        .shadow(color: .black.opacity(0.25), radius: 1)
                        .padding(.trailing, AppConstants.CatalogueCard.contentPadding)
                }
            }
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
#endif
