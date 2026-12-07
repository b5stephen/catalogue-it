//
//  MacItemGrid.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData

// MARK: - Mac Item Grid

/// The Cards and Gallery views: an adaptive grid with Finder-style selection. Click selects,
/// ⌘-click toggles, ⇧-click extends, double-click opens; the arrow keys move through the
/// grid by its live column count. ⌥←→ are left to the caller, which steps preview photos.
struct MacItemGrid<Cell: View>: View {
    let items: [CatalogueItem]
    @Binding var selection: Set<PersistentIdentifier>
    let minimumWidth: CGFloat
    let spacing: CGFloat
    let onRowAppear: (CatalogueItem) -> Void
    let onOpen: (Set<PersistentIdentifier>) -> Void
    let actions: MacItemActions
    @ViewBuilder let cell: (MacItemRow, Bool) -> Cell

    @Environment(\.macRecentlyAdded) private var recentlyAdded
    @Environment(\.macPreviewKeys) private var previewKeys
    @FocusState private var isFocused: Bool
    @State private var columnCount = 1
    /// Where ⇧-click and the arrow keys start from.
    @State private var anchorID: PersistentIdentifier?

    private let padding: CGFloat = 16

    var body: some View {
        let generation = ThumbnailCacheState.shared.generation
        let rows = items.map {
            MacItemRow(item: $0, modifiedDate: $0.modifiedDate, generation: generation,
                       isNew: recentlyAdded.contains($0.persistentModelID))
        }

        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: minimumWidth), spacing: spacing, alignment: .top)],
                    spacing: spacing
                ) {
                    ForEach(rows) { row in
                        let isSelected = selection.contains(row.id)
                        cell(row, isSelected)
                            .background {
                                if row.isNew {
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(.tint.opacity(0.25))
                                        .padding(-4)
                                }
                            }
                            .contentShape(.rect)
                            .onTapGesture { click(row.id, in: rows) }
                            .draggable(MacItemDrag(row: row.id, selection: selection))
                            .contextMenu {
                                MacItemContextMenu(ids: isSelected ? selection : [row.id], actions: actions)
                            }
                            .onAppear { onRowAppear(row.item) }
                            .id(row.id)
                    }
                }
                .padding(padding)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    let available = width - padding * 2
                    columnCount = max(1, Int((available + spacing) / (minimumWidth + spacing)))
                }
            }
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .onAppear { isFocused = true }
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in
                guard !press.modifiers.contains(.option) else { return .ignored }
                let isBackward = press.key == .upArrow || press.key == .leftArrow
                if previewKeys?.stepItem(isBackward ? -1 : 1) == true { return .handled }
                let step: Int
                switch press.key {
                case .upArrow: step = -columnCount
                case .downArrow: step = columnCount
                case .leftArrow: step = -1
                default: step = 1
                }
                guard let id = move(by: step, in: rows) else { return .ignored }
                withAnimation(.snappy(duration: 0.15)) { proxy.scrollTo(id) }
                return .handled
            }
            .onKeyPress(.return) {
                if previewKeys?.edit() == true { return .handled }
                guard !selection.isEmpty else { return .ignored }
                onOpen(selection)
                return .handled
            }
        }
    }

    // MARK: Selection

    private func click(_ id: PersistentIdentifier, in rows: [MacItemRow]) {
        isFocused = true
        let event = NSApp.currentEvent
        let modifiers = event?.modifierFlags ?? []
        if event?.clickCount == 2 {
            selection = [id]
            onOpen([id])
        } else if modifiers.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else if modifiers.contains(.shift),
                  let anchorID,
                  let from = rows.firstIndex(where: { $0.id == anchorID }),
                  let to = rows.firstIndex(where: { $0.id == id }) {
            selection = Set(rows[min(from, to)...max(from, to)].map(\.id))
            return
        } else {
            selection = [id]
        }
        anchorID = id
    }

    private func move(by step: Int, in rows: [MacItemRow]) -> PersistentIdentifier? {
        guard !rows.isEmpty else { return nil }
        let current = anchorID.flatMap { id in rows.firstIndex { $0.id == id } }
            ?? rows.firstIndex { selection.contains($0.id) }
        let target: Int
        if let current {
            target = min(max(current + step, 0), rows.count - 1)
        } else {
            target = 0
        }
        let id = rows[target].id
        selection = [id]
        anchorID = id
        return id
    }
}

// MARK: - Card Chrome

/// Selection is a tinted ring and wash, hover a faint lift: the cards sit on the catalogue's
/// own wash, so the system's blue fill would clash.
struct MacItemCardChrome: ViewModifier {
    let isSelected: Bool
    let cornerRadius: CGFloat
    @State private var isHovered = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                shape.fill(.background.secondary)
                    .overlay(shape.fill(.tint.opacity(isSelected ? 0.12 : (isHovered ? 0.04 : 0))))
            }
            .overlay {
                shape.strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.08)),
                                   lineWidth: isSelected ? 2 : 0.5)
            }
            .shadow(color: .black.opacity(isHovered ? 0.10 : 0.05), radius: isHovered ? 8 : 3, y: isHovered ? 3 : 1)
            .onHover { isHovered = $0 }
            .animation(.snappy(duration: 0.15), value: isHovered)
            .animation(.snappy(duration: 0.15), value: isSelected)
    }
}

// MARK: - Cards

/// Every visible column, not the two an iPhone row has room for. One height across the
/// catalogue, so the grid's rows line up.
struct MacItemCardsView: View {
    let catalogue: Catalogue
    let items: [CatalogueItem]
    @Binding var selection: Set<PersistentIdentifier>
    let showStatusChip: Bool
    let onRowAppear: (CatalogueItem) -> Void
    let onOpen: (Set<PersistentIdentifier>) -> Void
    let actions: MacItemActions

    private static let lineHeight: CGFloat = 19
    private static let photoSize: CGFloat = 72

    var body: some View {
        let showPhotos = catalogue.layoutOptions.showPhotosInList
        let details = catalogue.macDetailColumns
        let hasStatus = showStatusChip && catalogue.statusField != nil
        let textHeight = 24 + CGFloat(details.count) * Self.lineHeight + (hasStatus ? 28 : 0)
        let height = max(textHeight, showPhotos ? Self.photoSize : 0) + 24

        MacItemGrid(
            items: items,
            selection: $selection,
            minimumWidth: 280,
            spacing: 12,
            onRowAppear: onRowAppear,
            onOpen: onOpen,
            actions: actions
        ) { row, isSelected in
            MacItemCard(
                catalogue: catalogue,
                row: row,
                details: details,
                showPhoto: showPhotos,
                showStatusChip: showStatusChip,
                photoSize: Self.photoSize
            )
            .frame(height: height, alignment: .top)
            .modifier(MacItemCardChrome(isSelected: isSelected, cornerRadius: 14))
        }
    }
}

private struct MacItemCard: View {
    let catalogue: Catalogue
    let row: MacItemRow
    let details: [MacItemColumn]
    let showPhoto: Bool
    let showStatusChip: Bool
    let photoSize: CGFloat

    private var item: CatalogueItem { row.item }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if showPhoto {
                MacItemThumbnail(row: row, size: photoSize)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(item.macTitle(in: catalogue))
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    ForEach(catalogue.iconBadgeFields.filter { item.isOn($0) }) { flag in
                        MacBooleanMark(definition: flag, isOn: true)
                            .font(.caption)
                    }
                }
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 3) {
                    ForEach(details) { column in
                        GridRow {
                            Text(column.title)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            detailValue(column)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .font(.callout)
                if showStatusChip, let status = catalogue.statusField,
                   let label = status.statusLabel(for: item.statusValue) {
                    Spacer(minLength: 0)
                    FieldChipView(text: label, tint: status.statusChipTint(for: item.statusValue))
                }
            }
        }
        .padding(12)
        .accessibilityElement(children: .combine)
    }

    /// A Yes/No line shows its mark, or a dash for No, so it lines up with the text values.
    @ViewBuilder
    private func detailValue(_ column: MacItemColumn) -> some View {
        if let field = column.field, field.fieldType == .boolean {
            if item.isOn(field) {
                MacBooleanMark(definition: field, isOn: true)
            } else {
                Text(verbatim: "—").foregroundStyle(.tertiary)
            }
        } else {
            let value = item.macDisplayValue(for: column)
            Text(value)
                .foregroundStyle(value == MacItemColumn.emptyValue ? .tertiary : .primary)
                .lineLimit(1)
                .monospacedDigit()
        }
    }
}

// MARK: - Gallery

struct MacItemGalleryView: View {
    let catalogue: Catalogue
    let items: [CatalogueItem]
    @Binding var selection: Set<PersistentIdentifier>
    let onRowAppear: (CatalogueItem) -> Void
    let onOpen: (Set<PersistentIdentifier>) -> Void
    let actions: MacItemActions

    var body: some View {
        let size = CGFloat(catalogue.gridCardSize_mac)
        let subtitleColumn = catalogue.macDetailColumns.first

        MacItemGrid(
            items: items,
            selection: $selection,
            minimumWidth: size,
            spacing: 16,
            onRowAppear: onRowAppear,
            onOpen: onOpen,
            actions: actions
        ) { row, isSelected in
            MacGalleryTile(catalogue: catalogue, row: row, subtitleColumn: subtitleColumn, isSelected: isSelected)
        }
    }
}

private struct MacGalleryTile: View {
    let catalogue: Catalogue
    let row: MacItemRow
    let subtitleColumn: MacItemColumn?
    let isSelected: Bool
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { ItemThumbnailView(key: ThumbnailKey(item: row.item)) }
                .clipShape(shape)
                .overlay(shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5))
                .overlay {
                    if isSelected {
                        shape.strokeBorder(.tint, lineWidth: 3)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 4) {
                        ForEach(catalogue.iconBadgeFields.filter { row.item.isOn($0) }) { flag in
                            MacBooleanMark(definition: flag, isOn: true)
                                .font(.caption)
                        }
                    }
                    .padding(6)
                }
                .scaleEffect(isHovered ? 1.015 : 1)
                .shadow(color: .black.opacity(isHovered ? 0.15 : 0.06), radius: isHovered ? 10 : 4, y: 2)

            VStack(alignment: .leading, spacing: 1) {
                Text(row.item.macTitle(in: catalogue))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                if let subtitleColumn {
                    Text(row.item.macDisplayValue(for: subtitleColumn))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 4)
        }
        .onHover { isHovered = $0 }
        .animation(.snappy(duration: 0.15), value: isHovered)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
#endif
