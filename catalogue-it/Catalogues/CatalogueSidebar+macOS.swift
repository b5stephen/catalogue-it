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
    let onEdit: (Catalogue) -> Void
    let onDelete: (Catalogue) -> Void
    let onMove: (IndexSet, Int) -> Void

    /// Spring-loading, as in Finder: a drag held over a catalogue opens it, so the rows can be
    /// dropped in its table instead.
    @State private var springTask: Task<Void, Never>?

    var body: some View {
        List(selection: $selectedCatalogue) {
            Section("Catalogues") {
                ForEach(catalogues) { catalogue in
                    MacSidebarRow(catalogue: catalogue)
                        .tag(catalogue)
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
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
    }

    /// Items dropped on their own catalogue are refused: a copy there is Duplicate's job.
    private func copy(_ ids: [PersistentIdentifier], to target: Catalogue) -> Bool {
        let sources = ids.compactMap { modelContext.model(for: $0) as? CatalogueItem }
            .filter { $0.deletedDate == nil && $0.catalogue != nil && $0.catalogue != target }
        guard !sources.isEmpty else { return false }
        return (try? ItemCreationService.copy(sources, to: target, context: modelContext, undoManager: undoManager)) != nil
    }
}

// MARK: - Sidebar Row

/// The catalogue's duotone as a small squircle, as its card has on iOS, with the count as the
/// sidebar's own badge.
private struct MacSidebarRow: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    let catalogue: Catalogue

    var body: some View {
        let palette = catalogue.palette(for: colorScheme)
        Label {
            Text(catalogue.name)
                .lineLimit(1)
        } icon: {
            CatalogueIconView(
                icon: catalogue.icon,
                color: palette.iconGlyph,
                size: 12,
                tileCornerRadius: 5
            )
            .frame(width: 22, height: 22)
            .background(palette.fill, in: .rect(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            .accessibilityHidden(true)
        }
        .badge(CatalogueSummary.itemCount(for: catalogue, in: modelContext))
        .accessibilityIdentifier("catalogue-\(catalogue.name)")
    }
}
#endif
