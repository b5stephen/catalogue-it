//
//  MacItemTable.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData

// MARK: - Mac Item Table

/// Column order and visibility come from the catalogue (they sync); widths are this Mac's own,
/// kept by `TableColumnCustomization`. Header drags are off: the customization can't report an
/// order back, so a dragged order would never reach the other devices.
struct MacItemTable: View {
    @Bindable var catalogue: Catalogue
    let items: [CatalogueItem]
    @Binding var selection: Set<PersistentIdentifier>
    let showStatusChip: Bool
    let onRowAppear: (CatalogueItem) -> Void
    let onOpen: (Set<PersistentIdentifier>) -> Void
    let actions: MacItemActions

    @Environment(\.macRecentlyAdded) private var recentlyAdded
    @State private var customization = TableColumnCustomization<MacItemRow>()
    @State private var hasLoadedCustomization = false
    @AppStorage(MacItemTable.groupHeadersKey) private var showsGroupHeaders = false

    /// Per Mac, for every catalogue: a reading preference rather than part of the catalogue.
    static let groupHeadersKey = "mac.groupHeaders"

    static let customizationKeyPrefix = "macTableColumns."

    private var customizationKey: String {
        Self.customizationKeyPrefix + "\(catalogue.createdDate.timeIntervalSinceReferenceDate)"
    }

    var body: some View {
        let columns = catalogue.macColumns
        let showPhotos = catalogue.layoutOptions.showPhotosInList
        let statusField = catalogue.statusField
        let generation = ThumbnailCacheState.shared.generation
        let rows = items.map {
            MacItemRow(item: $0, modifiedDate: $0.modifiedDate, generation: generation,
                       isNew: recentlyAdded.contains($0.persistentModelID))
        }

        Table(of: MacItemRow.self, selection: $selection, sortOrder: sortOrder, columnCustomization: $customization) {
            if showPhotos {
                TableColumn("") { row in
                    MacItemThumbnail(row: row, size: 28)
                        .onAppear { onRowAppear(row.item) }
                }
                .width(36)
                .customizationID("__photo")
                .disabledCustomizationBehavior(.all)
            }

            TableColumnForEach(columns) { column in
                TableColumn(column.header, sortUsing: ItemColumnSort(key: column.sortKey)) { row in
                    MacItemCell(row: row, column: column, statusField: statusField, showStatusChip: showStatusChip)
                        .frame(maxWidth: .infinity, alignment: column.alignment)
                        .background {
                            if row.isNew {
                                Rectangle().fill(.tint.opacity(0.18)).padding(.horizontal, -6).padding(.vertical, -4)
                            }
                        }
                        .onAppear { onRowAppear(row.item) }
                }
                .width(
                    min: column.minimumWidth(isFirst: column.id == columns.first?.id),
                    ideal: column.idealWidth(isFirst: column.id == columns.first?.id)
                )
                .customizationID(column.id)
                .disabledCustomizationBehavior(.reorder)
                .alignment(column.tableAlignment)
            }
        } rows: {
            if showsGroupHeaders,
               let column = catalogue.macColumns.first(where: { $0.sortKey == catalogue.sortFieldKey }),
               let groups = MacItemRowGroup.groups(rows, by: column) {
                ForEach(groups) { group in
                    Section(group.title) {
                        ForEach(group.rows) { row in
                            TableRow(row)
                                .draggable(MacItemDrag(row: row.id, selection: selection))
                        }
                    }
                }
            } else {
                ForEach(rows) { row in
                    TableRow(row)
                        .draggable(MacItemDrag(row: row.id, selection: selection))
                }
            }
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds(.disabled)
        .contextMenu(forSelectionType: PersistentIdentifier.self) { ids in
            MacItemContextMenu(ids: ids, actions: actions)
        } primaryAction: { ids in
            onOpen(ids)
        }
        .onAppear(perform: loadCustomization)
        .onChange(of: customization) { saveCustomization() }
        .onChange(of: catalogue.layoutOptions.hiddenColumns) { applyHiddenColumns() }
    }

    // MARK: Sorting

    /// The catalogue's sort, as the header shows it; a header click writes it back.
    private var sortOrder: Binding<[ItemColumnSort]> {
        Binding {
            let ascending = catalogue.sortDirection == ItemSortDirection.ascending.rawValue
            return [ItemColumnSort(key: catalogue.sortFieldKey, order: ascending ? .forward : .reverse)]
        } set: { newValue in
            guard let first = newValue.first else { return }
            let direction = (first.order == .forward ? ItemSortDirection.ascending : .descending).rawValue
            if catalogue.sortFieldKey != first.key { catalogue.sortFieldKey = first.key }
            if catalogue.sortDirection != direction { catalogue.sortDirection = direction }
        }
    }

    // MARK: Customization

    private func loadCustomization() {
        guard !hasLoadedCustomization else { return }
        hasLoadedCustomization = true
        if let data = UserDefaults.standard.data(forKey: customizationKey),
           let saved = try? JSONDecoder().decode(TableColumnCustomization<MacItemRow>.self, from: data) {
            customization = saved
        }
        applyHiddenColumns()
    }

    /// Mirrors a header-menu hide or show into the synced set, then saves the widths here.
    private func saveCustomization() {
        guard hasLoadedCustomization else { return }
        for column in catalogue.macColumns {
            let isHidden = customization[visibility: column.id] == .hidden
            catalogue.setMacColumn(column.id, hidden: isHidden)
        }
        if let data = try? JSONEncoder().encode(customization) {
            UserDefaults.standard.set(data, forKey: customizationKey)
        }
    }

    private func applyHiddenColumns() {
        let hidden = Set(catalogue.layoutOptions.hiddenColumns)
        for column in catalogue.macColumns {
            let visibility: Visibility = hidden.contains(column.id) ? .hidden : .visible
            if customization[visibility: column.id] != visibility {
                customization[visibility: column.id] = visibility
            }
        }
    }
}

// MARK: - Row

/// `Table` redraws a row only when its value changes, and an item is the same instance before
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
                FieldChipView(text: label, tint: definition.statusChipTint(for: item.statusValue))
            } else {
                Text(item.displayValue(for: definition))
            }
        } else if definition.fieldType == .boolean {
            MacBooleanMark(definition: definition, isOn: item.isOn(definition))
        } else {
            Text(item.displayValue(for: definition))
                .monospacedDigit()
                .lineLimit(1)
                .help(item.displayValue(for: definition))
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
