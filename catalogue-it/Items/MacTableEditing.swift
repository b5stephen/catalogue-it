//
//  MacTableEditing.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData
import AppKit

// MARK: - Edit Session

/// One cell being typed in. Writes go through `ItemFieldEditService`, so each is one undo step
/// and a value merged in meanwhile is only written over if the text was changed.
struct MacCellEditSession {
    enum Move { case next, previous }

    let itemID: PersistentIdentifier
    let columnID: String
    let definition: FieldDefinition
    let baseline: FieldValueDraft
    let initialText: String
    weak var cell: MacTableCellView?
    var isCancelled = false
    var move: Move?
}

// MARK: - Editing

extension MacTableController: NSTextFieldDelegate {

    /// Yes/No toggles at once, an option list pops its menu and a date its calendar; anything
    /// else, or an option list or date reached by Tab, gets a text field over the cell.
    func beginEditing(row: Int, columnID: String, fromTab: Bool) {
        guard row < entries.count, case .row(let rowValue) = entries[row],
              let definition = columnsByID[columnID]?.field,
              let columnIndex = tableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == columnID })
        else { return }
        let item = rowValue.item

        if tableView.selectedRowIndexes != [row] {
            tableView.selectRowIndexes([row], byExtendingSelection: false)
        }
        activeColumnID = columnID
        if fromTab { outlinesActiveCell = true }
        reloadActiveCells()
        tableView.scrollRowToVisible(row)
        tableView.scrollColumnToVisible(columnIndex)

        let baseline = FieldValueDraft(item: item, definition: definition)
        switch definition.fieldType {
        case .boolean:
            var draft = baseline
            draft.boolValue.toggle()
            commit(draft, over: baseline, itemID: rowValue.id)
            return
        case .optionList where !fromTab:
            showOptions(for: definition, baseline: baseline, itemID: rowValue.id, row: row, column: columnIndex)
            return
        case .date where !fromTab:
            showDatePicker(baseline: baseline, itemID: rowValue.id, row: row, column: columnIndex)
            return
        default:
            break
        }

        guard let cell = tableView.view(atColumn: columnIndex, row: row, makeIfNecessary: true) as? MacTableCellView
        else { return }
        let text = ItemCellText.editingText(for: item, definition: definition)
        let field = cell.beginEditing(text: text, alignment: columnsByID[columnID]?.textAlignment ?? .left, delegate: self)
        editSession = MacCellEditSession(
            itemID: rowValue.id, columnID: columnID, definition: definition,
            baseline: baseline, initialText: text, cell: cell
        )
        editBeganAt = ProcessInfo.processInfo.systemUptime
        tableView.window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard editSession != nil else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)),
             #selector(NSResponder.insertTab(_:)),
             #selector(NSResponder.insertBacktab(_:)):
            guard let session = editSession,
                  textView.string == session.initialText
                    || ItemCellText.draft(from: textView.string, for: session.definition) != nil
            else {
                NSSound.beep()
                return true
            }
            switch selector {
            case #selector(NSResponder.insertTab(_:)): editSession?.move = .next
            case #selector(NSResponder.insertBacktab(_:)): editSession?.move = .previous
            default: break
            }
            tableView.window?.makeFirstResponder(tableView)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            editSession?.isCancelled = true
            tableView.window?.makeFirstResponder(tableView)
            return true
        default:
            return false
        }
    }

    /// Every way out ends here: Return, Tab, Esc, or a click elsewhere. Text that can't be read
    /// as the field's type is dropped when focus leaves; Return and Tab refuse it first.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let session = editSession else { return }
        editSession = nil
        let text = session.cell?.editor?.stringValue
        session.cell?.endEditing()

        if !session.isCancelled, let text, text != session.initialText,
           let draft = ItemCellText.draft(from: text, for: session.definition) {
            commit(draft, over: session.baseline, itemID: session.itemID)
        }
        if hasDeferredUpdate { apply() }
        if let move = session.move {
            // After the window finishes making the table first responder, which ended this edit.
            Task { @MainActor in
                self.moveEditing(from: session.itemID, columnID: session.columnID, move: move)
            }
        }
    }

    /// Tab runs across the row and on to the next; Shift-Tab back.
    private func moveEditing(from itemID: PersistentIdentifier, columnID: String, move: MacCellEditSession.Move) {
        let ids = editableColumnIDs(includingFlags: false)
        guard let index = ids.firstIndex(of: columnID), var row = rowIndex[itemID] else { return }
        var next = index + (move == .next ? 1 : -1)
        if !ids.indices.contains(next) {
            let step = move == .next ? 1 : -1
            repeat { row += step } while entries.indices.contains(row) && entries[row].itemID == nil
            guard entries.indices.contains(row) else { return }
            next = move == .next ? 0 : ids.count - 1
        }
        beginEditing(row: row, columnID: ids[next], fromTab: true)
    }

    private func showOptions(for definition: FieldDefinition, baseline: FieldValueDraft,
                             itemID: PersistentIdentifier, row: Int, column: Int) {
        let options = definition.optionListOptions?.options ?? []
        let menu = NSMenu()
        var current: NSMenuItem?
        for option in options {
            let item = MacMenuItem(option, state: option == baseline.textValue ? .on : .off) { [weak self] in
                var draft = baseline
                draft.textValue = option
                self?.commit(draft, over: baseline, itemID: itemID)
            }
            if option == baseline.textValue { current = item }
            menu.addItem(item)
        }
        if !baseline.textValue.isEmpty {
            menu.addItem(.separator())
            menu.addItem(MacMenuItem(String(localized: "None")) { [weak self] in
                var draft = baseline
                draft.textValue = ""
                self?.commit(draft, over: baseline, itemID: itemID)
            })
        }
        let rect = tableView.frameOfCell(atColumn: column, row: row)
        menu.popUp(positioning: current, at: NSPoint(x: rect.minX, y: rect.maxY - 3), in: tableView)
    }

    private func showDatePicker(baseline: FieldValueDraft, itemID: PersistentIdentifier, row: Int, column: Int) {
        let popover = NSPopover()
        popover.behavior = .transient
        let controller = MacDatePopoverController(date: baseline.dateValue) { [weak self] date in
            var draft = baseline
            draft.dateValue = date
            self?.commit(draft, over: baseline, itemID: itemID)
        }
        controller.popover = popover
        popover.contentViewController = controller
        popover.delegate = controller
        popover.show(relativeTo: tableView.frameOfCell(atColumn: column, row: row), of: tableView, preferredEdge: .maxY)
    }

    private func commit(_ draft: FieldValueDraft, over baseline: FieldValueDraft, itemID: PersistentIdentifier) {
        let context = config.modelContext
        guard let item = context.model(for: itemID) as? CatalogueItem, !item.isDeleted,
              let catalogue = item.catalogue else { return }
        do {
            try ItemFieldEditService.commit(draft, over: baseline, to: item, in: catalogue,
                                            context: context, undoManager: config.undoManager)
        } catch {
            context.rollback()
            NSSound.beep()
        }
    }

    // MARK: Column Paste

    /// A single column of text goes down the outlined column: into each selected row when
    /// several are picked, else from the selected row down. Anything else (several columns,
    /// photos, no outlined cell) is the workspace's paste, which imports it.
    func paste() {
        guard let columnID = activeColumnID,
              let definition = columnsByID[columnID]?.field,
              let text = NSPasteboard.general.string(forType: .string), !text.contains("\t"),
              let first = tableView.selectedRowIndexes.first
        else {
            config.keys.paste()
            return
        }
        var lines = text.components(separatedBy: .newlines)
        while lines.last?.isEmpty == true { lines.removeLast() }
        guard !lines.isEmpty else { return }

        let selected = tableView.selectedRowIndexes
        let rows: [Int]
        if selected.count > 1 {
            rows = Array(selected)
        } else {
            rows = Array(entries.indices.filter { $0 >= first && entries[$0].itemID != nil }.prefix(lines.count))
        }
        // One line fills every selected row.
        let values = lines.count == 1 ? Array(repeating: lines[0], count: rows.count) : lines

        let parser = ImportValueParser()
        var refused = 0
        for (row, line) in zip(rows, values) {
            guard case .row(let rowValue) = entries[row] else { continue }
            guard let draft = ItemCellText.draft(from: line, for: definition, parser: parser) else {
                refused += 1
                continue
            }
            commit(draft, over: FieldValueDraft(item: rowValue.item, definition: definition), itemID: rowValue.id)
        }
        // Each row registered its own undo in this one event, so ⌘Z takes back the paste.
        config.undoManager?.setActionName(String(localized: "Paste \(definition.name)"))
        if refused > 0 { NSSound.beep() }
    }
}

// MARK: - Date Popover

/// A calendar over a date cell. Closing it (a click elsewhere) keeps the picked day; Esc keeps
/// the old one; Clear empties the field.
final class MacDatePopoverController: NSViewController, NSPopoverDelegate {
    weak var popover: NSPopover?
    private let picker = NSDatePicker()
    private let initial: Date?
    private let onCommit: (Date?) -> Void
    private var outcome: Outcome = .unchanged

    private enum Outcome { case unchanged, picked, cleared, cancelled }

    init(date: Date?, onCommit: @escaping (Date?) -> Void) {
        initial = date
        self.onCommit = onCommit
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        picker.datePickerStyle = .clockAndCalendar
        picker.datePickerElements = .yearMonthDay
        picker.isBezeled = false
        picker.drawsBackground = false
        picker.dateValue = initial ?? Calendar.current.startOfDay(for: .now)
        picker.target = self
        picker.action = #selector(picked)

        let clear = NSButton(title: String(localized: "Clear"), target: self, action: #selector(clearDate))
        clear.controlSize = .small
        clear.isEnabled = initial != nil

        let stack = NSStackView(views: [picker, clear])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        view = stack
    }

    @objc private func picked() { outcome = .picked }

    @objc private func clearDate() {
        outcome = .cleared
        popover?.performClose(nil)
    }

    override func cancelOperation(_ sender: Any?) {
        outcome = .cancelled
        popover?.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        switch outcome {
        case .picked: onCommit(picker.dateValue)
        case .cleared: onCommit(nil)
        case .unchanged, .cancelled: break
        }
    }
}

// MARK: - Menus

extension MacTableController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard config != nil else { return }
        if menu === tableView.headerView?.menu {
            buildHeaderMenu(menu)
        } else {
            buildContextMenu(menu, ids: itemIDs(forClickedRow: tableView.clickedRow))
        }
    }

    /// Shows or hides a column on every device; the last visible one stays.
    private func buildHeaderMenu(_ menu: NSMenu) {
        let catalogue = config.catalogue
        let visibleCount = config.columns.count { !config.hiddenColumns.contains($0.id) }
        for column in config.columns {
            let isHidden = config.hiddenColumns.contains(column.id)
            let item = MacMenuItem(column.title, state: isHidden ? .off : .on) {
                catalogue.setMacColumn(column.id, hidden: !isHidden)
            }
            item.isEnabled = isHidden || visibleCount > 1
            menu.addItem(item)
        }
    }

    /// The same commands as `MacItemContextMenu`, which can't be used here: SwiftUI's context
    /// menu can't tell which row of an AppKit table was clicked.
    private func buildContextMenu(_ menu: NSMenu, ids: Set<PersistentIdentifier>) {
        guard !ids.isEmpty else { return }
        let actions = config.actions
        menu.addItem(MacMenuItem(String(localized: "Quick Look"), symbol: "eye") { actions.preview(ids) })
        menu.addItem(MacMenuItem(String(localized: "Open in New Window"), symbol: "macwindow.badge.plus") { actions.open(ids) })
        menu.addItem(.separator())
        menu.addItem(MacMenuItem(String(localized: "Duplicate"), symbol: "plus.square.on.square") { actions.duplicate(ids) })
        menu.addItem(MacMenuItem(String(localized: "Share…"), symbol: "square.and.arrow.up") { actions.share(ids) })
        menu.addItem(.separator())

        let bulk = actions.bulkEdit(ids)
        if let status = bulk.catalogue.statusField, !bulk.statusOptions.isEmpty {
            menu.addItem(submenu(status.name, bulk.statusOptions.map { option in
                MacMenuItem(option) { bulk.set(status, .text(option)) }
            }))
        }
        if !bulk.booleanFields.isEmpty {
            menu.addItem(submenu(String(localized: "Flags"), bulk.booleanFields.map { field in
                let state: NSControl.StateValue = switch bulk.flagState(field) {
                case true?: .on
                case false?: .off
                case nil: .mixed
                }
                return MacMenuItem(field.name, state: state) { bulk.toggle(field) }
            }))
        }
        menu.addItem(submenu(String(localized: "Set Field"), bulk.editableFields.map { field in
            MacMenuItem(String(localized: "\(field.name)…")) { bulk.showSetField(field) }
        }))
        if let fillDown = bulk.fillDown {
            menu.addItem(submenu(String(localized: "Fill Down"), (bulk.editableFields + bulk.booleanFields).map { field in
                MacMenuItem(field.name) { fillDown(field) }
            }))
        }
        menu.addItem(.separator())
        let deleteTitle = ids.count == 1 ? String(localized: "Delete Item") : String(localized: "Delete \(ids.count) Items")
        menu.addItem(MacMenuItem(deleteTitle, symbol: "trash") { actions.delete(ids) })
    }

    private func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        item.submenu = menu
        return item
    }
}

/// A menu item that runs a closure. AppKit declares menu items nonisolated; menus only ever
/// fire on the main thread.
nonisolated final class MacMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(_ title: String, symbol: String? = nil, state: NSControl.StateValue = .off,
         handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        self.state = state
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func run() {
        let handler = handler
        MainActor.assumeIsolated { handler() }
    }
}
#endif
