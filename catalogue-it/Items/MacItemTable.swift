//
//  MacItemTable.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData
import AppKit

// MARK: - Mac Item Table

/// An `NSTableView`, for what SwiftUI's `Table` can't do: edit a cell in place, read back a
/// dragged column order, scroll sideways past the window's width, and know which column a
/// paste is for. Cells are still the SwiftUI views below, hosted.
///
/// Column order and visibility come from the catalogue (they sync); widths are this Mac's own.
struct MacItemTable: NSViewRepresentable {
    let catalogue: Catalogue
    let items: [CatalogueItem]
    @Binding var selection: Set<PersistentIdentifier>
    let showStatusChip: Bool
    let onRowAppear: (CatalogueItem) -> Void
    let onOpen: (Set<PersistentIdentifier>) -> Void
    let actions: MacItemActions
    let keys: MacTableKeyActions

    @Environment(\.macRecentlyAdded) private var recentlyAdded
    @Environment(\.macTrailingOverlayInset) private var trailingOverlayInset
    @AppStorage(MacItemTable.groupHeadersKey) private var showsGroupHeaders = false

    /// Per Mac, for every catalogue: a reading preference rather than part of the catalogue.
    static let groupHeadersKey = "mac.groupHeaders"

    static let customizationKeyPrefix = "macTableColumnWidths."

    func makeCoordinator() -> MacTableController { MacTableController() }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeScrollView()
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        // Added to the automatic insets, so the toolbar's top inset still applies.
        if scrollView.additionalSafeAreaInsets.right != trailingOverlayInset {
            scrollView.additionalSafeAreaInsets.right = trailingOverlayInset
        }
        let generation = ThumbnailCacheState.shared.generation
        let rows = items.map {
            MacItemRow(item: $0, modifiedDate: $0.modifiedDate, generation: generation,
                       isNew: recentlyAdded.contains($0.persistentModelID))
        }
        let columns = catalogue.macColumns
        let entries: [MacTableEntry]
        if showsGroupHeaders,
           let column = columns.first(where: { $0.sortKey == catalogue.sortFieldKey }),
           let groups = MacItemRowGroup.groups(rows, by: column) {
            entries = groups.flatMap { [.header($0.title)] + $0.rows.map(MacTableEntry.row) }
        } else {
            entries = rows.map(MacTableEntry.row)
        }

        let environment = context.environment
        let palette = catalogue.palette(for: environment.colorScheme)
        context.coordinator.update(MacTableConfiguration(
            catalogue: catalogue,
            columns: columns,
            hiddenColumns: Set(catalogue.layoutOptions.hiddenColumns),
            showPhotos: catalogue.layoutOptions.showPhotosInList,
            statusField: catalogue.statusField,
            showStatusChip: showStatusChip,
            sortKey: catalogue.sortFieldKey,
            ascending: catalogue.sortDirection == ItemSortDirection.ascending.rawValue,
            entries: entries,
            selection: selection,
            setSelection: { selection = $0 },
            onRowAppear: onRowAppear,
            onOpen: onOpen,
            actions: actions,
            keys: keys,
            environment: environment,
            selectionColor: NSColor(palette.tint),
            selectedTextColor: palette.prefersDarkForeground ? Color.black.opacity(0.85) : .white,
            widthsKey: Self.customizationKeyPrefix + "\(catalogue.createdDate.timeIntervalSinceReferenceDate)"
        ))
    }
}

/// Keys the table, as AppKit's first responder, sees before SwiftUI could; each returns whether
/// it was taken.
struct MacTableKeyActions {
    var space: () -> Bool
    var escape: () -> Bool
    /// ← and →, which step the preview's photos while it is open.
    var stepPhoto: (Int) -> Bool
    /// ↑ and ↓, which step through a previewed selection instead of moving it.
    var stepItem: (Int) -> Bool
    /// Return while the preview is open, which edits its item in the inspector.
    var edit: () -> Bool
    var copy: () -> String?
    /// Anything the table doesn't paste into a column itself.
    var paste: () -> Void
    /// The outlined cell's column, which Fill Down (⌃⌘D) acts on.
    var activeColumnChanged: (String?) -> Void
}

// MARK: - Row

/// The table redraws a row only when its value changes, and an item is the same instance before
/// and after an edit. `modifiedDate` moves with every edit here; `generation` with a CloudKit
/// merge, which bypasses observation.
struct MacItemRow: Identifiable, Equatable {
    let item: CatalogueItem
    let modifiedDate: Date
    let generation: Int
    var isNew = false

    var id: PersistentIdentifier { item.persistentModelID }

    static func == (lhs: MacItemRow, rhs: MacItemRow) -> Bool {
        lhs.id == rhs.id && lhs.modifiedDate == rhs.modifiedDate && lhs.generation == rhs.generation
            && lhs.isNew == rhs.isNew
    }
}

// MARK: - Cell

/// Takes the row, not the item: a view whose only input is the same model instance is not
/// re-run, so the row's version is what makes an edited cell redraw.
struct MacItemCell: View {
    @Environment(\.backgroundProminence) private var prominence
    let row: MacItemRow
    let column: MacItemColumn
    let statusField: FieldDefinition?
    let showStatusChip: Bool

    private var item: CatalogueItem { row.item }

    var body: some View {
        switch column.kind {
        case .dateAdded:
            Text(item.createdDate, format: .dateTime.day().month(.abbreviated).year())
                .foregroundStyle(.secondary)
                .monospacedDigit()
        case .field(let definition):
            fieldContent(definition)
        }
    }

    @ViewBuilder
    private func fieldContent(_ definition: FieldDefinition) -> some View {
        if definition == statusField {
            if showStatusChip, let label = definition.statusLabel(for: item.statusValue) {
                FieldChipView(
                    text: label,
                    tint: prominence == .increased ? .white : definition.statusChipTint(for: item.statusValue),
                    font: .system(size: 11, weight: .semibold)
                )
            } else {
                Text(item.displayValue(for: definition))
            }
        } else if definition.fieldType == .boolean {
            MacBooleanMark(definition: definition, isOn: item.isOn(definition), showsOff: true)
        } else {
            // The name leads the row; dates read as supporting detail. `.secondary` follows the
            // row's own foreground, so it stays legible on the selection.
            Text(item.displayValue(for: definition))
                .fontWeight(definition.isSummaryField ? .medium : nil)
                .foregroundStyle(definition.fieldType == .date ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .monospacedDigit()
                .lineLimit(1)
        }
    }
}

// MARK: - Thumbnail

/// Concentric with the row's selection shape, with a hairline so a pale photo keeps its edge.
struct MacItemThumbnail: View {
    let row: MacItemRow
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        ItemThumbnailView(key: ThumbnailKey(item: row.item))
            .frame(width: size, height: size)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}
#endif
