//
//  MacItemColumns.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI

// MARK: - Mac Item Column

/// One column of the Mac table, and one row of the preview card and Cards view, which follow
/// the same order and hidden set.
struct MacItemColumn: Identifiable, Hashable {
    enum Kind: Hashable {
        case field(FieldDefinition)
        case dateAdded
    }

    let id: String
    let kind: Kind

    nonisolated static let dateAddedID = "__dateAdded"
    /// What `macDisplayValue(for:)` shows for an empty value.
    nonisolated static let emptyValue = "—"

    var title: String {
        switch kind {
        case .field(let definition): definition.name
        case .dateAdded: String(localized: "Date Added")
        }
    }

    /// The `Catalogue.sortFieldKey` that sorts by this column.
    var sortKey: String {
        switch kind {
        case .field(let definition): ItemSortField.field(definition.fieldID).rawValue
        case .dateAdded: ItemSortField.dateAdded.rawValue
        }
    }

    var field: FieldDefinition? {
        if case .field(let definition) = kind { definition } else { nil }
    }

    /// A Yes/No field with a flag icon gets a column as narrow as its mark, headed by the icon
    /// rather than a truncated name. VoiceOver still reads the name.
    private var isIconColumn: Bool {
        field?.fieldType == .boolean && field?.flagIconName != nil
    }

    var header: Text {
        if isIconColumn, let field, let icon = field.flagIconName {
            return Text(Image(systemName: icon)).accessibilityLabel(field.name)
        }
        return Text(title)
    }

    /// A starting width by content; the user's own widths are kept per Mac.
    func idealWidth(isFirst: Bool) -> CGFloat {
        if isFirst { return 240 }
        switch kind {
        case .dateAdded: return 110
        case .field(let definition):
            switch definition.fieldType {
            case .text: return 160
            case .optionList: return 120
            case .number: return 80
            case .date: return 110
            case .boolean: return isIconColumn ? 34 : 80
            }
        }
    }

    /// How far fitting to a narrow window shrinks the column; the table scrolls sideways
    /// rather than going further.
    func readableWidth(isFirst: Bool) -> CGFloat {
        if isFirst { return 180 }
        switch kind {
        case .dateAdded: return 96
        case .field(let definition):
            switch definition.fieldType {
            case .text: return 120
            case .optionList: return 96
            case .number: return 72
            case .date: return 96
            case .boolean: return isIconColumn ? 34 : 76
            }
        }
    }

    /// The narrowest a drag can make the column.
    func minimumWidth(isFirst: Bool) -> CGFloat {
        if isFirst { return 140 }
        if isIconColumn { return 28 }
        return field?.fieldType == .boolean ? 50 : 72
    }

    /// Numbers read best trailing, as in Numbers and Finder; a Yes/No mark sits centred.
    var alignment: Alignment {
        switch field?.fieldType {
        case .number: .trailing
        case .boolean: .center
        default: .leading
        }
    }

    var textAlignment: NSTextAlignment {
        switch alignment {
        case .trailing: .right
        case .center: .center
        default: .left
        }
    }
}

// MARK: - Group Headers

extension MacItemColumn {
    /// The header an item falls under when the table groups by this column; `nil` for numbers,
    /// whose values rarely fall into useful runs.
    func groupTitle(for item: CatalogueItem) -> String? {
        switch kind {
        case .dateAdded:
            return item.createdDate.formatted(.dateTime.year())
        case .field(let definition):
            switch definition.fieldType {
            case .number:
                return nil
            case .boolean:
                return item.isOn(definition) ? definition.name : String(localized: "Not \(definition.name)")
            case .optionList:
                let value = item.displayValue(for: definition)
                return value.isEmpty ? String(localized: "No \(definition.name)") : value
            case .date:
                guard let date = item.value(for: definition)?.dateValue else {
                    return String(localized: "No \(definition.name)")
                }
                return date.formatted(.dateTime.year())
            case .text:
                let text = item.displayValue(for: definition).trimmingCharacters(in: .whitespaces)
                guard let first = text.first else { return String(localized: "No \(definition.name)") }
                let letter = String(first).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).uppercased()
                return first.isLetter ? letter : "#"
            }
        }
    }
}

/// A run of rows under one header. The store returns rows sorted, so a group is consecutive.
struct MacItemRowGroup: Identifiable {
    let id: Int
    let title: String
    var rows: [MacItemRow]

    static func groups(_ rows: [MacItemRow], by column: MacItemColumn) -> [MacItemRowGroup]? {
        var groups: [MacItemRowGroup] = []
        for row in rows {
            guard let title = column.groupTitle(for: row.item) else { return nil }
            if groups.last?.title == title {
                groups[groups.count - 1].rows.append(row)
            } else {
                groups.append(MacItemRowGroup(id: groups.count, title: title, rows: [row]))
            }
        }
        return groups
    }
}

// MARK: - Catalogue Columns

extension Catalogue {
    /// Every column in the user's order: those named in `columnOrder` first, then the rest in
    /// field order, with Date Added last unless placed.
    var macColumns: [MacItemColumn] {
        var all = sortedFieldDefinitions.map {
            MacItemColumn(id: $0.fieldID.uuidString, kind: .field($0))
        }
        all.append(MacItemColumn(id: MacItemColumn.dateAddedID, kind: .dateAdded))

        let order = layoutOptions.columnOrder
        guard !order.isEmpty else { return all }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        // Stable: unplaced columns keep field order, after the placed ones.
        return all.enumerated()
            .sorted { lhs, rhs in
                switch (rank[lhs.element.id], rank[rhs.element.id]) {
                case let (l?, r?): l < r
                case (.some, nil): true
                case (nil, .some): false
                case (nil, nil): lhs.offset < rhs.offset
                }
            }
            .map(\.element)
    }

    var visibleMacColumns: [MacItemColumn] {
        let hidden = Set(layoutOptions.hiddenColumns)
        return macColumns.filter { !hidden.contains($0.id) }
    }

    /// Writes only a real change, since the blob syncs.
    func setMacColumnOrder(_ ids: [String]) {
        var options = layoutOptions
        guard options.columnOrder != ids else { return }
        options.columnOrder = ids
        layoutOptions = options
    }

    func setMacColumn(_ id: String, hidden: Bool) {
        var options = layoutOptions
        var set = Set(options.hiddenColumns)
        if hidden { set.insert(id) } else { set.remove(id) }
        // Sorted, so two devices hiding the same columns write the same blob.
        let sorted = set.sorted()
        guard options.hiddenColumns != sorted else { return }
        options.hiddenColumns = sorted
        layoutOptions = options
    }
}

// MARK: - Card Layout

@MainActor
extension Catalogue {
    /// The column a card or preview puts first, as its title: the first visible one a summary
    /// shows (status and icon fields show as a chip and badges instead).
    var macTitleColumn: MacItemColumn? {
        visibleMacColumns.first { $0.field?.isSummaryField == true }
    }

    /// The rest of a card's lines, in column order.
    var macDetailColumns: [MacItemColumn] {
        detailColumns(from: visibleMacColumns)
    }

    /// The preview's lines include columns hidden in the table: hiding one only saves table width.
    var macPreviewColumns: [MacItemColumn] {
        detailColumns(from: macColumns)
    }

    private func detailColumns(from columns: [MacItemColumn]) -> [MacItemColumn] {
        let titleID = macTitleColumn?.id
        let statusID = statusField?.fieldID.uuidString
        return columns.filter { column in
            guard column.id != titleID, column.id != statusID else { return false }
            return column.field?.showsIconBadge != true
        }
    }
}

@MainActor
extension CatalogueItem {
    func macTitle(in catalogue: Catalogue) -> String {
        guard let field = catalogue.macTitleColumn?.field else { return String(localized: "Untitled Item") }
        let text = displayValue(for: field)
        return text.isEmpty ? String(localized: "Untitled Item") : text
    }

    /// An em dash for an empty value, so a card's lines stay aligned.
    func macDisplayValue(for column: MacItemColumn) -> String {
        let text: String
        switch column.kind {
        case .field(let definition): text = displayValue(for: definition)
        case .dateAdded: text = createdDate.formatted(.dateTime.day().month(.abbreviated).year())
        }
        return text.isEmpty ? MacItemColumn.emptyValue : text
    }
}

// MARK: - Mac View Mode

/// Stored in `itemLayoutRaw_mac` under its own raw values; the legacy `list` and `grid` the old
/// Mac build wrote read as the table.
enum MacItemViewMode: String, CaseIterable, Identifiable {
    case table
    case cards
    case gallery

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .table: "Table"
        case .cards: "Cards"
        case .gallery: "Gallery"
        }
    }

    var icon: String {
        switch self {
        case .table: "tablecells"
        case .cards: "rectangle.grid.1x2"
        case .gallery: "square.grid.2x2"
        }
    }

    var shortcut: KeyEquivalent {
        switch self {
        case .table: "1"
        case .cards: "2"
        case .gallery: "3"
        }
    }
}

extension Catalogue {
    var macViewMode: MacItemViewMode {
        get { MacItemViewMode(rawValue: itemLayoutRaw_mac) ?? .table }
        set {
            guard itemLayoutRaw_mac != newValue.rawValue else { return }
            itemLayoutRaw_mac = newValue.rawValue
        }
    }
}

#endif
