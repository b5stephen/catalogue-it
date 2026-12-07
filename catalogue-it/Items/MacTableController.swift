//
//  MacTableController.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData
import AppKit
import UniformTypeIdentifiers

// MARK: - Configuration

enum MacTableEntry: Equatable {
    case header(String)
    case row(MacItemRow)

    var itemID: PersistentIdentifier? {
        if case .row(let row) = self { row.id } else { nil }
    }

    /// Whether two entries occupy the same place: a row whose value changed still matches.
    func isSameSlot(as other: MacTableEntry) -> Bool {
        switch (self, other) {
        case let (.header(a), .header(b)): a == b
        case let (.row(a), .row(b)): a.id == b.id
        default: false
        }
    }
}

/// Everything one SwiftUI update hands the table.
struct MacTableConfiguration {
    let catalogue: Catalogue
    let columns: [MacItemColumn]
    let hiddenColumns: Set<String>
    let showPhotos: Bool
    let statusField: FieldDefinition?
    let showStatusChip: Bool
    let sortKey: String
    let ascending: Bool
    let entries: [MacTableEntry]
    let selection: Set<PersistentIdentifier>
    let setSelection: (Set<PersistentIdentifier>) -> Void
    let onRowAppear: (CatalogueItem) -> Void
    let onOpen: (Set<PersistentIdentifier>) -> Void
    let actions: MacItemActions
    let keys: MacTableKeyActions
    /// Passed into each hosted cell, which an AppKit parent cuts off from SwiftUI's own.
    let environment: EnvironmentValues
    /// The catalogue's colour: the design tints selection with it rather than the system accent.
    let selectionColor: NSColor
    /// White, or near-black on a pale catalogue colour.
    let selectedTextColor: Color
    let widthsKey: String

    var modelContext: ModelContext { environment.modelContext }
    var undoManager: UndoManager? { environment.undoManager }
}

// MARK: - Controller

@MainActor
final class MacTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    static let photoColumnID = "__photo"
    private static let cellID = NSUserInterfaceItemIdentifier("MacTableCell")
    private static let headerID = NSUserInterfaceItemIdentifier("MacTableHeader")

    let tableView = MacNSTableView()
    private(set) var config: MacTableConfiguration!
    private(set) var entries: [MacTableEntry] = []
    private(set) var rowIndex: [PersistentIdentifier: Int] = [:]
    private(set) var columnsByID: [String: MacItemColumn] = [:]
    private var columnSignature: [String] = []
    /// Set while the table is changed to match SwiftUI, so its delegate callbacks don't echo
    /// the change back.
    private(set) var isApplying = false

    /// The column a paste or Return applies to, outlined on the selected row.
    var activeColumnID: String? {
        didSet { if activeColumnID != oldValue { config?.keys.activeColumnChanged(activeColumnID) } }
    }
    /// The active cell is outlined only once the keyboard is moving around: a click already
    /// shows where it landed. Return and Fill Down use the active column either way.
    var outlinesActiveCell = false
    var editSession: MacCellEditSession?
    /// In `NSEvent.timestamp`'s time base.
    var editBeganAt: TimeInterval = 0
    /// An update that arrived mid-edit: a reload would take the editor's cell away.
    var hasDeferredUpdate = false
    private var clipOriginX: CGFloat = 0
    private var fittedClipWidth: CGFloat = 0

    private lazy var contextMenu: NSMenu = {
        let menu = NSMenu()
        menu.delegate = self
        return menu
    }()

    private lazy var headerMenu: NSMenu = {
        let menu = NSMenu()
        menu.delegate = self
        return menu
    }()

    func makeScrollView() -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        tableView.controller = self
        tableView.style = .inset
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.gridStyleMask = []
        tableView.allowsMultipleSelection = true
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        tableView.allowsTypeSelect = true
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.floatsGroupRows = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(doubleClicked(_:))
        tableView.setDraggingSourceOperationMask(.copy, forLocal: true)
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)
        tableView.menu = contextMenu
        tableView.headerView?.menu = headerMenu
        scrollView.documentView = tableView
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(clipBoundsChanged(_:)), name: name, object: scrollView.contentView
            )
        }

        Task { @MainActor [weak tableView] in
            guard let tableView else { return }
            tableView.window?.makeFirstResponder(tableView)
        }
        return scrollView
    }

    /// Row highlights are shaped to the visible part of the row, so a sideways scroll redraws
    /// them; a change of visible width refits the columns.
    @objc private func clipBoundsChanged(_ notification: Notification) {
        guard let clip = notification.object as? NSClipView else { return }
        if clip.bounds.width != fittedClipWidth, config != nil { fitColumns() }
        guard clip.bounds.minX != clipOriginX else { return }
        clipOriginX = clip.bounds.minX
        tableView.enumerateAvailableRowViews { rowView, _ in rowView.needsDisplay = true }
    }

    // MARK: Updating

    func update(_ new: MacTableConfiguration) {
        config = new
        guard editSession == nil else {
            hasDeferredUpdate = true
            return
        }
        apply()
    }

    func apply() {
        hasDeferredUpdate = false
        isApplying = true
        defer { isApplying = false }
        let rebuilt = rebuildColumnsIfNeeded()
        let shownChanged = updateColumns()
        if rebuilt || shownChanged { fitColumns() }
        applySort()
        reloadEntries(full: rebuilt)
        applySelection()
        tableView.enumerateAvailableRowViews { rowView, _ in
            guard let rowView = rowView as? MacTableRowView, rowView.selectionColor != self.config.selectionColor else { return }
            rowView.selectionColor = self.config.selectionColor
        }
    }

    private func reloadEntries(full: Bool) {
        let old = entries
        entries = config.entries
        rowIndex = [:]
        for (index, entry) in entries.enumerated() {
            if let id = entry.itemID { rowIndex[id] = index }
        }
        let sameShape = !full && old.count == entries.count
            && zip(old, entries).allSatisfy { $0.isSameSlot(as: $1) }
        guard sameShape else {
            tableView.reloadData()
            return
        }
        let changed = IndexSet(entries.indices.filter { old[$0] != entries[$0] })
        if !changed.isEmpty { reloadCells(rows: changed) }
    }

    func reloadCells(rows: IndexSet) {
        let rows = rows.filteredIndexSet { $0 < entries.count }
        guard !rows.isEmpty else { return }
        tableView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(tableView.tableColumns.indices))
    }

    private func applySelection() {
        let wanted = IndexSet(config.selection.compactMap { rowIndex[$0] })
        guard tableView.selectedRowIndexes != wanted else { return }
        let old = tableView.selectedRowIndexes
        tableView.selectRowIndexes(wanted, byExtendingSelection: false)
        // A selection made elsewhere (a new item, a pop-out sent back) is brought into view.
        if let first = wanted.first, !tableView.rows(in: tableView.visibleRect).contains(first) {
            tableView.scrollRowToVisible(first)
        }
        reloadCells(rows: old.union(wanted))
    }

    // MARK: Columns

    /// Columns are rebuilt only when the set or order changes; titles, widths and visibility
    /// are updated in place.
    private func rebuildColumnsIfNeeded() -> Bool {
        let signature = (config.showPhotos ? [Self.photoColumnID] : []) + config.columns.map(\.id)
        columnsByID = Dictionary(config.columns.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard signature != columnSignature else { return false }
        columnSignature = signature

        for column in tableView.tableColumns { tableView.removeTableColumn(column) }
        let widths = savedWidths()
        if config.showPhotos {
            let photo = NSTableColumn(identifier: .init(Self.photoColumnID))
            photo.title = ""
            photo.width = 40
            photo.minWidth = 40
            photo.maxWidth = 40
            photo.resizingMask = []
            tableView.addTableColumn(photo)
        }
        let firstID = config.columns.first?.id
        for column in config.columns {
            let isFirst = column.id == firstID
            let tableColumn = NSTableColumn(identifier: .init(column.id))
            tableColumn.minWidth = column.minimumWidth(isFirst: isFirst)
            tableColumn.maxWidth = 4000
            tableColumn.width = max(widths[column.id] ?? column.idealWidth(isFirst: isFirst), tableColumn.minWidth)
            tableColumn.resizingMask = .userResizingMask
            tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.sortKey, ascending: true)
            tableView.addTableColumn(tableColumn)
        }
        return true
    }

    /// Returns whether a column was shown or hidden.
    private func updateColumns() -> Bool {
        var shownChanged = false
        for tableColumn in tableView.tableColumns {
            guard let column = columnsByID[tableColumn.identifier.rawValue] else { continue }
            let header = headerTitle(for: column)
            if tableColumn.headerCell.attributedStringValue != header {
                tableColumn.headerCell.attributedStringValue = header
            }
            if tableColumn.headerToolTip != column.title { tableColumn.headerToolTip = column.title }
            if tableColumn.headerCell.alignment != column.textAlignment {
                tableColumn.headerCell.alignment = column.textAlignment
            }
            let hidden = config.hiddenColumns.contains(column.id)
            if tableColumn.isHidden != hidden {
                tableColumn.isHidden = hidden
                shownChanged = true
            }
        }
        return shownChanged
    }

    /// A Yes/No column with a flag icon is headed by the icon; the tooltip names it. The sorted
    /// column's title is darker, beside AppKit's sort arrow.
    private func headerTitle(for column: MacItemColumn) -> NSAttributedString {
        let isSorted = column.sortKey == config.sortKey
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: isSorted ? .semibold : .medium)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = column.textAlignment
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .paragraphStyle: paragraph,
            .foregroundColor: isSorted ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ]
        if let field = column.field, field.fieldType == .boolean, let icon = field.flagIconName,
           let image = NSImage(systemSymbolName: icon, accessibilityDescription: field.name)?
            .withSymbolConfiguration(.init(pointSize: NSFont.smallSystemFontSize, weight: .medium)) {
            let attachment = NSTextAttachment()
            attachment.image = image
            let title = NSMutableAttributedString(attachment: attachment)
            title.addAttributes(attributes, range: NSRange(location: 0, length: title.length))
            return title
        }
        return NSAttributedString(string: column.title, attributes: attributes)
    }

    private func savedWidths() -> [String: Double] {
        guard let data = UserDefaults.standard.data(forKey: config.widthsKey),
              let widths = try? JSONDecoder().decode([String: Double].self, from: data) else { return [:] }
        return widths
    }

    /// Columns start at their ideal widths, shrink evenly toward a readable width when the
    /// table is narrower, and past that the table scrolls sideways; spare width goes to the
    /// first column. A width the user dragged is kept. Runs only when the columns or the
    /// visible width change — never on scroll or paging — so nothing moves under the reader.
    private func fitColumns() {
        guard let clipWidth = tableView.enclosingScrollView?.contentView.bounds.width, clipWidth > 0 else { return }
        fittedClipWidth = clipWidth
        let columns = tableView.tableColumns.filter { !$0.isHidden }
        guard let firstColumn = columns.first, let lastColumn = columns.last,
              let firstIndex = tableView.tableColumns.firstIndex(of: firstColumn),
              let lastIndex = tableView.tableColumns.firstIndex(of: lastColumn) else { return }

        // Leading and trailing padding plus the spacing between columns.
        let overhead = tableView.rect(ofColumn: lastIndex).maxX + tableView.rect(ofColumn: firstIndex).minX
            - columns.reduce(0) { $0 + $1.width }
        let saved = savedWidths()
        let firstFieldID = config.columns.first?.id
        var widths: [CGFloat] = []
        var floors: [CGFloat] = []
        for tableColumn in columns {
            let id = tableColumn.identifier.rawValue
            if let width = saved[id] {
                widths.append(max(width, tableColumn.minWidth))
                floors.append(widths.last!)
            } else if let column = columnsByID[id] {
                widths.append(column.idealWidth(isFirst: id == firstFieldID))
                floors.append(max(column.readableWidth(isFirst: id == firstFieldID), tableColumn.minWidth))
            } else {
                widths.append(tableColumn.width)
                floors.append(tableColumn.width)
            }
        }

        let available = clipWidth - overhead
        let total = widths.reduce(0, +)
        if total > available {
            let slack = zip(widths, floors).map { max($0 - $1, 0) }
            let totalSlack = slack.reduce(0, +)
            if totalSlack > 0 {
                let shrink = min(total - available, totalSlack)
                for index in widths.indices { widths[index] -= slack[index] / totalSlack * shrink }
            }
        } else if let index = columns.firstIndex(where: { $0.identifier.rawValue == firstFieldID }),
                  saved[firstFieldID ?? ""] == nil {
            widths[index] += available - total
        }
        for (tableColumn, width) in zip(columns, widths) where tableColumn.width != width.rounded(.down) {
            tableColumn.width = width.rounded(.down)
        }
    }

    /// Only a column the user drags is saved; fitting to the window is not their choice.
    func tableViewColumnDidResize(_ notification: Notification) {
        guard !isApplying, config != nil, tableView.headerView?.resizedColumn ?? -1 >= 0,
              let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn,
              column.identifier.rawValue != Self.photoColumnID else { return }
        var widths = savedWidths()
        widths[column.identifier.rawValue] = column.width
        if let data = try? JSONEncoder().encode(widths) {
            UserDefaults.standard.set(data, forKey: config.widthsKey)
        }
    }

    /// The new order syncs, so every device shows it.
    func tableViewColumnDidMove(_ notification: Notification) {
        guard !isApplying, config != nil else { return }
        let ids = tableView.tableColumns.map(\.identifier.rawValue).filter { $0 != Self.photoColumnID }
        columnSignature = (config.showPhotos ? [Self.photoColumnID] : []) + ids
        config.catalogue.setMacColumnOrder(ids)
    }

    /// The photo column stays first.
    func tableView(_ tableView: NSTableView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool {
        guard config.showPhotos else { return true }
        return columnIndex != 0 && newColumnIndex != 0
    }

    // MARK: Sorting

    private func applySort() {
        let current = tableView.sortDescriptors.first
        if current?.key != config.sortKey || current?.ascending != config.ascending {
            tableView.sortDescriptors = [NSSortDescriptor(key: config.sortKey, ascending: config.ascending)]
        }
        for tableColumn in tableView.tableColumns {
            let isSorted = columnsByID[tableColumn.identifier.rawValue]?.sortKey == config.sortKey
            let image = isSorted
                ? NSImage(named: config.ascending ? "NSAscendingSortIndicator" : "NSDescendingSortIndicator")
                : nil
            if tableView.indicatorImage(in: tableColumn) != image {
                tableView.setIndicatorImage(image, in: tableColumn)
            }
            if isSorted, tableView.highlightedTableColumn != tableColumn {
                tableView.highlightedTableColumn = tableColumn
            }
        }
    }

    /// The store sorts; a header click only records the choice on the catalogue.
    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !isApplying, let first = tableView.sortDescriptors.first, let key = first.key else { return }
        let catalogue = config.catalogue
        let direction = (first.ascending ? ItemSortDirection.ascending : .descending).rawValue
        if catalogue.sortFieldKey != key { catalogue.sortFieldKey = key }
        if catalogue.sortDirection != direction { catalogue.sortDirection = direction }
    }

    // MARK: Data Source

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = entries[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        entries[row].itemID != nil
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = entries[row] { return 28 }
        return config.showPhotos ? 38 : 30
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = MacTableRowView()
        rowView.selectionColor = config.selectionColor
        rowView.isHovered = row == hoveredRow
        return rowView
    }

    /// The row under the pointer, drawn with a faint fill.
    private(set) var hoveredRow = -1

    func setHoveredRow(_ row: Int) {
        let row = row >= 0 && row < entries.count && entries[row].itemID != nil ? row : -1
        guard row != hoveredRow else { return }
        for old in [hoveredRow, row] where old >= 0 && old < tableView.numberOfRows {
            (tableView.rowView(atRow: old, makeIfNecessary: false) as? MacTableRowView)?.isHovered = old == row
        }
        hoveredRow = row
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch entries[row] {
        case .header(let title):
            guard tableColumn == nil else { return nil }
            let view = tableView.makeView(withIdentifier: Self.headerID, owner: nil) as? MacTableGroupHeaderView
                ?? MacTableGroupHeaderView(identifier: Self.headerID)
            view.title = title
            return view
        case .row(let rowValue):
            guard let tableColumn else { return nil }
            // Once per row: from the first column shown, as hidden ones are never asked for.
            if row >= entries.count - 20, tableColumn === tableView.tableColumns.first(where: { !$0.isHidden }) {
                let item = rowValue.item
                Task { @MainActor [onRowAppear = config.onRowAppear] in onRowAppear(item) }
            }
            let cell = tableView.makeView(withIdentifier: Self.cellID, owner: nil) as? MacTableCellView
                ?? MacTableCellView(identifier: Self.cellID)
            // A cell swapped in by a reload isn't given its row's style until the row changes.
            if let rowView = tableView.rowView(atRow: row, makeIfNecessary: false) {
                cell.backgroundStyle = rowView.interiorBackgroundStyle
            }
            let id = tableColumn.identifier.rawValue
            if id == Self.photoColumnID {
                cell.show(.photo(rowValue), environment: config.environment, selectedTextColor: config.selectedTextColor)
            } else if let column = columnsByID[id] {
                let isActive = outlinesActiveCell && id == activeColumnID && tableView.selectedRowIndexes == [row]
                cell.show(.cell(rowValue, column, config.statusField, config.showStatusChip, isActive: isActive),
                          environment: config.environment, selectedTextColor: config.selectedTextColor)
                cell.fullText = column.field.flatMap {
                    $0.fieldType == .text ? rowValue.item.displayValue(for: $0) : nil
                }
            }
            return cell
        }
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        guard case .row(let rowValue) = entries[row] else { return nil }
        return rowValue.item.macTitle(in: config.catalogue)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isApplying else { return }
        let ids = Set(tableView.selectedRowIndexes.compactMap { entries[$0].itemID })
        if ids != config.selection { config.setSelection(ids) }
        reloadActiveCells()
    }

    /// Redraws the outline after the selection or active column moves.
    private var outlinedRows = IndexSet()
    func reloadActiveCells() {
        let now = activeColumnID == nil || !outlinesActiveCell ? IndexSet() : tableView.selectedRowIndexes
        let rows = outlinedRows.union(now)
        outlinedRows = now
        reloadCells(rows: rows)
    }

    // MARK: Dragging

    /// One item per row: AppKit drags every selected row, and the drop reads them all.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard let id = entries[row].itemID,
              let data = try? JSONEncoder().encode(MacItemDrag(row: id, selection: [])) else { return nil }
        let item = NSPasteboardItem()
        item.setData(data, forType: NSPasteboard.PasteboardType(UTType.catalogueItems.identifier))
        return item
    }

    // MARK: Clicks

    func itemIDs(forClickedRow row: Int) -> Set<PersistentIdentifier> {
        guard row >= 0, row < entries.count, let id = entries[row].itemID else { return [] }
        return config.selection.contains(id) ? config.selection : [id]
    }

    /// A field cell edits; the photo and Date Added open the item, as there is nothing to edit.
    @objc private func doubleClicked(_ sender: Any?) {
        let row = tableView.clickedRow
        guard row >= 0, let id = entries[row].itemID else { return }
        let columnIndex = tableView.clickedColumn
        if columnIndex >= 0,
           let column = columnsByID[tableView.tableColumns[columnIndex].identifier.rawValue],
           let field = column.field {
            // A single click already toggled it.
            guard field.fieldType != .boolean else { return }
            // After the click: the table takes first responder back when its tracking ends.
            Task { @MainActor in self.beginEditing(row: row, columnID: column.id, fromTab: false) }
        } else {
            config.onOpen([id])
        }
    }

    /// A Yes/No cell toggles on a plain click, as the design's flag icons do.
    func toggleFlagIfClicked(at point: NSPoint, event: NSEvent) {
        guard event.clickCount == 1,
              event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty else { return }
        let row = tableView.row(at: point), column = tableView.column(at: point)
        guard row >= 0, column >= 0,
              let columnID = Optional(tableView.tableColumns[column].identifier.rawValue),
              columnsByID[columnID]?.field?.fieldType == .boolean else { return }
        beginEditing(row: row, columnID: columnID, fromTab: false)
    }

    func noteClick(at point: NSPoint) {
        let row = tableView.row(at: point)
        let column = tableView.column(at: point)
        guard row >= 0, column >= 0, entries[row].itemID != nil else { return }
        let id = tableView.tableColumns[column].identifier.rawValue
        let newValue = columnsByID[id]?.field == nil ? nil : id
        if activeColumnID != newValue || outlinesActiveCell {
            activeColumnID = newValue
            outlinesActiveCell = false
            reloadActiveCells()
        }
    }

    // MARK: Keys

    func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case 49 where modifiers.isEmpty:
            return config.keys.space()
        case 53:
            return config.keys.escape()
        case 123, 124:
            guard modifiers.isEmpty || modifiers == [.option] else { return false }
            let step = event.keyCode == 123 ? -1 : 1
            if config.keys.stepPhoto(step) { return true }
            return moveActiveColumn(by: step)
        case 125, 126:
            if modifiers.isEmpty, config.keys.stepItem(event.keyCode == 126 ? -1 : 1) { return true }
            // ↑↓ move the selection in AppKit; the outline follows from here on.
            if !outlinesActiveCell, activeColumnID != nil {
                outlinesActiveCell = true
                reloadActiveCells()
            }
            return false
        case 36, 76:
            if modifiers.isEmpty, config.keys.edit() { return true }
            guard modifiers.isEmpty,
                  tableView.selectedRowIndexes.count == 1, let row = tableView.selectedRowIndexes.first else { return false }
            let ids = editableColumnIDs(includingFlags: true)
            guard let columnID = activeColumnID.flatMap({ ids.contains($0) ? $0 : nil }) ?? ids.first else { return false }
            outlinesActiveCell = true
            beginEditing(row: row, columnID: columnID, fromTab: false)
            return true
        default:
            return false
        }
    }

    /// ← and → walk the outlined cell across the visible field columns.
    private func moveActiveColumn(by step: Int) -> Bool {
        guard !tableView.selectedRowIndexes.isEmpty else { return false }
        let ids = editableColumnIDs(includingFlags: true)
        guard !ids.isEmpty else { return false }
        let index = activeColumnID.flatMap(ids.firstIndex(of:)).map { $0 + step } ?? (step > 0 ? 0 : ids.count - 1)
        activeColumnID = ids[min(max(index, 0), ids.count - 1)]
        outlinesActiveCell = true
        if let tableIndex = tableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == activeColumnID }) {
            tableView.scrollColumnToVisible(tableIndex)
        }
        reloadActiveCells()
        return true
    }

    /// Visible field columns in the order shown. Tab skips Yes/No columns, which have no text.
    func editableColumnIDs(includingFlags: Bool) -> [String] {
        tableView.tableColumns.filter { !$0.isHidden }.compactMap { tableColumn in
            let id = tableColumn.identifier.rawValue
            guard let field = columnsByID[id]?.field else { return nil }
            return includingFlags || field.fieldType != .boolean ? id : nil
        }
    }

    func copy() {
        guard let text = config.keys.copy() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

// MARK: - Table View

final class MacNSTableView: NSTableView {
    weak var controller: MacTableController?

    override func keyDown(with event: NSEvent) {
        if controller?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        // SwiftUI's gesture recognizers above the table can hand a click over late; one from
        // before the edit began would end it at once.
        if let controller, controller.editSession != nil, event.timestamp <= controller.editBeganAt { return }
        let point = convert(event.locationInWindow, from: nil)
        controller?.noteClick(at: point)
        super.mouseDown(with: event)
        // After super, which tracks the click to the end and selects the row.
        controller?.toggleFlagIfClicked(at: point, event: event)
    }

    // MARK: Hover

    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        controller?.setHoveredRow(row(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        controller?.setHoveredRow(-1)
    }

    /// Scrolling moves rows under a still pointer.
    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        guard let window else { return }
        controller?.setHoveredRow(row(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)))
    }

    @objc func copy(_ sender: Any?) {
        controller?.copy()
    }

    @objc func paste(_ sender: Any?) {
        controller?.paste()
    }
}

// MARK: - Row View

/// The design's inset, rounded selection in the catalogue's colour, paler while the table isn't
/// first responder; and a faint fill under the pointer.
final class MacTableRowView: NSTableRowView {
    var selectionColor: NSColor = .controlAccentColor {
        didSet { if selectionColor != oldValue { needsDisplay = true } }
    }
    var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }

    /// Rounded and inset only at the row's real ends. Where the row runs on past the viewport
    /// (scrolled sideways, under the inspector or sidebar), the fill runs off the visible edge,
    /// so a cut-off row doesn't look finished.
    private var shape: NSBezierPath {
        let visible = visibleRect
        let inset: CGFloat = 6, overhang: CGFloat = 12
        var minX = bounds.minX + inset, maxX = bounds.maxX - inset
        if !visible.isEmpty {
            if visible.minX > minX { minX = visible.minX - overhang }
            if visible.maxX < maxX { maxX = visible.maxX + overhang }
        }
        let rect = NSRect(x: minX, y: bounds.minY + 1, width: maxX - minX, height: bounds.height - 2)
        return NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard isHovered, !isSelected, !isGroupRowStyle else { return }
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        shape.fill()
    }

    /// A group row's own rule doubles up with the header's, so it is left out.
    override func drawSeparator(in dirtyRect: NSRect) {
        guard !isGroupRowStyle else { return }
        super.drawSeparator(in: dirtyRect)
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        (isEmphasized ? selectionColor : selectionColor.withAlphaComponent(0.22)).setFill()
        shape.fill()
    }

    /// White text only on the full-strength fill; the pale one keeps the normal colours.
    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        isSelected && isEmphasized ? .emphasized : .normal
    }
}

// MARK: - Cells

/// A hosted SwiftUI cell. Clicks go to the table, not the hosted view, unless a cell is being
/// edited; otherwise a hosting view can swallow the mouse-down that selects the row.
final class MacTableCellView: NSTableCellView {
    private let host = NSHostingView(rootView: MacTableCellRoot(content: .empty, environment: EnvironmentValues(), selectedTextColor: nil))
    private(set) var editor: NSTextField?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        host.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard editor == nil else { return super.hitTest(point) }
        return super.hitTest(point) == nil ? nil : self
    }

    /// Shown on hover only while the column is too narrow for it.
    var fullText: String? {
        didSet { if fullText != oldValue { updateToolTip() } }
    }
    private var toolTipTag: NSView.ToolTipTag?

    private func updateToolTip() {
        if let toolTipTag { removeToolTip(toolTipTag) }
        toolTipTag = fullText == nil ? nil : addToolTip(bounds, owner: self, userData: nil)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if fullText != nil { updateToolTip() }
    }

    private var content = MacTableCellContent.empty
    private var environment = EnvironmentValues()
    private var selectedTextColor = Color.white

    func show(_ content: MacTableCellContent, environment: EnvironmentValues, selectedTextColor: Color) {
        self.content = content
        self.environment = environment
        self.selectedTextColor = selectedTextColor
        render()
    }

    /// The row sets this when it is selected; SwiftUI reads it as prominence, to draw text in
    /// white on the selection.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            if backgroundStyle != oldValue { render() }
        }
    }

    private func render() {
        host.rootView = MacTableCellRoot(
            content: content,
            environment: environment,
            selectedTextColor: backgroundStyle == .emphasized ? selectedTextColor : nil
        )
    }

    func beginEditing(text: String, alignment: NSTextAlignment, delegate: NSTextFieldDelegate) -> NSTextField {
        endEditing()
        let field = NSTextField(string: text)
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.focusRingType = .exterior
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.alignment = alignment
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.delegate = delegate
        let height: CGFloat = 20
        field.frame = NSRect(x: 2, y: ((bounds.height - height) / 2).rounded(), width: bounds.width - 4, height: height)
        field.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        addSubview(field)
        host.isHidden = true
        editor = field
        return field
    }

    func endEditing() {
        editor?.removeFromSuperview()
        editor = nil
        host.isHidden = false
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        endEditing()
        toolTip = nil
    }
}

/// `selectedTextColor` is set on a selected row: text takes it, and marks and chips read the
/// raised prominence to drop their own colours.
struct MacTableCellRoot: View {
    let content: MacTableCellContent
    let environment: EnvironmentValues
    let selectedTextColor: Color?

    var body: some View {
        if let selectedTextColor {
            // Inner environment modifiers win, so the copied environment goes outermost.
            content
                .foregroundStyle(selectedTextColor)
                .environment(\.backgroundProminence, .increased)
                .environment(\.self, environment)
        } else {
            content.environment(\.self, environment)
        }
    }
}

enum MacTableCellContent: View {
    case empty
    case photo(MacItemRow)
    case cell(MacItemRow, MacItemColumn, FieldDefinition?, Bool, isActive: Bool)

    var body: some View {
        switch self {
        case .empty:
            Color.clear
        case .photo(let row):
            MacItemThumbnail(row: row, size: 30)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .cell(row, column, statusField, showStatusChip, isActive):
            MacItemCell(row: row, column: column, statusField: statusField, showStatusChip: showStatusChip)
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: column.alignment)
                .padding(.horizontal, 4)
                .background {
                    if row.isNew {
                        Rectangle().fill(.tint.opacity(0.18))
                    }
                }
                .overlay {
                    // Only ever on a selected row: drawn in its text colour and kept clear of the
                    // highlight's edge.
                    if isActive {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(.foreground.opacity(0.55), lineWidth: 1.5)
                            .padding(.vertical, 4)
                    }
                }
        }
    }
}

extension MacTableCellView: NSViewToolTipOwner {
    /// Asked at hover time, so a column resized since the cell was filled is measured as it
    /// is now. Empty shows no tip.
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let fullText else { return "" }
        // The medium weight a name column uses, so a tip is never missing where text is cut.
        let width = (fullText as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)]).width
        // The cell pads its text 4pt each side.
        return width > bounds.width - 8 ? fullText : ""
    }
}

final class MacTableGroupHeaderView: NSTableCellView {
    private let label = NSTextField(labelWithString: "")

    var title: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
#endif
