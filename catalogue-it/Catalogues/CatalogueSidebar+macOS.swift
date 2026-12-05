//
//  CatalogueSidebar+macOS.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData

// MARK: - Catalogue Sidebar (macOS)

struct MacCatalogueSidebar: View {
    let catalogues: [Catalogue]
    @Binding var selectedCatalogue: Catalogue?
    let onEdit: (Catalogue) -> Void
    let onDelete: (Catalogue) -> Void
    let onMove: (IndexSet, Int) -> Void

    var body: some View {
        List(selection: $selectedCatalogue) {
            Section("Catalogues") {
                ForEach(catalogues) { catalogue in
                    MacSidebarRow(catalogue: catalogue)
                        .tag(catalogue)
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
