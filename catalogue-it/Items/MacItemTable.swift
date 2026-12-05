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

    @State private var customization = TableColumnCustomization<CatalogueItem>()
    @State private var hasLoadedCustomization = false

    private var customizationKey: String {
        "macTableColumns.\(catalogue.createdDate.timeIntervalSinceReferenceDate)"
    }

    var body: some View {
        let columns = catalogue.macColumns
        let showPhotos = catalogue.layoutOptions.showPhotosInList
        let statusField = catalogue.statusField

        Table(of: CatalogueItem.self, selection: $selection, sortOrder: sortOrder, columnCustomization: $customization) {
            if showPhotos {
                TableColumn("") { item in
                    MacItemThumbnail(item: item, size: 28)
                        .onAppear { onRowAppear(item) }
                }
                .width(36)
                .customizationID("__photo")
                .disabledCustomizationBehavior(.all)
            }

            TableColumnForEach(columns) { column in
                TableColumn(column.title, sortUsing: ItemColumnSort(key: column.sortKey)) { item in
                    MacItemCell(item: item, column: column, statusField: statusField, showStatusChip: showStatusChip)
                        .onAppear { onRowAppear(item) }
                }
                .width(min: 44, ideal: column.idealWidth(isFirst: column.id == columns.first?.id))
                .customizationID(column.id)
                .disabledCustomizationBehavior(.reorder)
                .alignment(column.alignment == .trailing ? .trailing : .leading)
            }
        } rows: {
            ForEach(items) { item in
                TableRow(item)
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
           let saved = try? JSONDecoder().decode(TableColumnCustomization<CatalogueItem>.self, from: data) {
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

// MARK: - Cell

/// Reads the thumbnail generation so a CloudKit merge, which bypasses observation and hands
/// back the same instances, still redraws the row.
struct MacItemCell: View {
    let item: CatalogueItem
    let column: MacItemColumn
    let statusField: FieldDefinition?
    let showStatusChip: Bool

    var body: some View {
        let _ = ThumbnailCacheState.shared.generation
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
            if item.isOn(definition) {
                Image(systemName: definition.flagIconName ?? "checkmark")
                    .symbolVariant(definition.flagIconName == nil ? .none : .fill)
                    .foregroundStyle(definition.flagColor ?? .accentColor)
                    .accessibilityLabel(item.displayValue(for: definition))
            }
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
    let item: CatalogueItem
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        ItemThumbnailView(key: ThumbnailKey(item: item))
            .frame(width: size, height: size)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}
#endif
