//
//  MacCommands.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData

// MARK: - Workspace Actions

/// What the menu bar can do in the key window's catalogue.
struct MacWorkspaceActions {
    var newItem: () -> Void
    /// `nil` with nothing selected.
    var duplicate: (() -> Void)?
    var viewMode: MacItemViewMode
    var setViewMode: (MacItemViewMode) -> Void
    /// `nil` with nothing selected.
    var toggleQuickLook: (() -> Void)?
    var openInWindow: (() -> Void)?
    /// `nil` with nothing selected.
    var addPhotos: (() -> Void)?
    var isInspectorShown: Bool
    var toggleInspector: () -> Void
    var showColumns: () -> Void
    var editCatalogue: () -> Void
    var showStatistics: () -> Void
    var showRecentlyDeleted: () -> Void
    var deleteCatalogue: () -> Void
    /// `nil` with nothing selected.
    var bulkEdit: MacBulkEditActions?
    var findReplace: () -> Void
    /// `nil` unless two or more table rows are picked and a field column is outlined.
    var fillDown: (() -> Void)?
    /// `nil` with nothing selected.
    var moveToRecentlyDeleted: (() -> Void)?
    /// With nothing selected, everything the filters show.
    var exportSelection: () -> Void
    var hasSelection: Bool
    /// `nil` with fewer than two status tabs.
    var stepStatusTab: ((Int) -> Void)?
}

/// A struct, not a bare closure, so the focused value can hold it without the macro's warning.
struct MacNewCatalogueAction {
    let perform: () -> Void

    func callAsFunction() { perform() }
}

extension EnvironmentValues {
    /// Items just made, shown highlighted for a moment.
    @Entry var macRecentlyAdded: Set<PersistentIdentifier> = []
    /// How far the floating inspector covers the trailing edge: scroll content stays clear of it
    /// at rest but runs underneath.
    @Entry var macTrailingOverlayInset: CGFloat = 0
}

extension FocusedValues {
    @Entry var macWorkspace: MacWorkspaceActions?
    @Entry var macNewCatalogue: MacNewCatalogueAction?
}

// MARK: - Commands

struct MacWorkspaceCommands: Commands {
    @FocusedValue(\.macWorkspace) private var workspace
    @FocusedValue(\.macNewCatalogue) private var newCatalogue
    @Environment(\.openWindow) private var openWindow
    @AppStorage(MacItemTable.groupHeadersKey) private var showsGroupHeaders = false

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Item") { workspace?.newItem() }
                .keyboardShortcut("n")
                .disabled(workspace == nil)
            Button("New Catalogue…") { newCatalogue?() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(newCatalogue == nil)
            Button("New Window") { openWindow(id: MacWindowID.main) }
                .keyboardShortcut("n", modifiers: [.command, .option])
        }

        CommandGroup(after: .importExport) {
            Button(workspace?.hasSelection == true ? "Export Selection…" : "Export…") { workspace?.exportSelection() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(workspace == nil)
        }

        CommandGroup(after: .pasteboard) {
            Button("Duplicate") { workspace?.duplicate?() }
                .keyboardShortcut("d")
                .disabled(workspace?.duplicate == nil)
            Button("Fill Down") { workspace?.fillDown?() }
                .keyboardShortcut("d", modifiers: [.command, .control])
                .disabled(workspace?.fillDown == nil)
        }

        CommandGroup(before: .sidebar) {
            ForEach(MacItemViewMode.allCases) { mode in
                Toggle(isOn: Binding(
                    get: { workspace?.viewMode == mode },
                    set: { if $0 { workspace?.setViewMode(mode) } }
                )) {
                    Text("as \(Text(mode.title))")
                }
                .keyboardShortcut(mode.shortcut)
                .disabled(workspace == nil)
            }
            Divider()
            Button("Quick Look") { workspace?.toggleQuickLook?() }
                .keyboardShortcut("y")
                .disabled(workspace?.toggleQuickLook == nil)
            Toggle("Show Inspector", isOn: Binding(
                get: { workspace?.isInspectorShown == true },
                set: { _ in workspace?.toggleInspector() }
            ))
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(workspace == nil)
            Toggle("Show Group Headers", isOn: $showsGroupHeaders)
                .keyboardShortcut("g", modifiers: [.command, .control])
                .disabled(workspace?.viewMode != .table)
            Button("Columns…") { workspace?.showColumns() }
                .disabled(workspace == nil)
            Divider()
            Button("Next Status") { workspace?.stepStatusTab?(1) }
                .keyboardShortcut(.tab, modifiers: .control)
                .disabled(workspace?.stepStatusTab == nil)
            Button("Previous Status") { workspace?.stepStatusTab?(-1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(workspace?.stepStatusTab == nil)
            Divider()
        }

        CommandMenu("Catalogue") {
            Button("Edit Catalogue…") { workspace?.editCatalogue() }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(workspace == nil)
            Button("Statistics") { workspace?.showStatistics() }
                .disabled(workspace == nil)
            Divider()
            Button("Recently Deleted") { workspace?.showRecentlyDeleted() }
                .disabled(workspace == nil)
            Divider()
            Button("Delete Catalogue…") { workspace?.deleteCatalogue() }
                .disabled(workspace == nil)
        }

        CommandMenu("Item") {
            Button("Open in New Window") { workspace?.openInWindow?() }
                .keyboardShortcut("o")
                .disabled(workspace?.openInWindow == nil)
            Button("Add Photos…") { workspace?.addPhotos?() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(workspace?.addPhotos == nil)
            Divider()
            if let bulkEdit = workspace?.bulkEdit {
                MacBulkEditMenu(actions: bulkEdit)
            }
            Button("Find & Replace…") { workspace?.findReplace() }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(workspace == nil)
            Divider()
            Button("Move to Recently Deleted") { moveToRecentlyDeleted() }
                .keyboardShortcut(.delete)
                .disabled(workspace?.moveToRecentlyDeleted == nil)
        }
    }
}

extension MacWorkspaceCommands {
    /// A menu's key equivalent wins over the text view being typed in, where ⌘⌫ deletes to the
    /// start of the line; it is passed on there rather than deleting items.
    private func moveToRecentlyDeleted() {
        if NSApp.keyWindow?.firstResponder is NSTextView {
            NSApp.sendAction(#selector(NSResponder.deleteToBeginningOfLine(_:)), to: nil, from: nil)
        } else {
            workspace?.moveToRecentlyDeleted?()
        }
    }
}

enum MacWindowID {
    static let main = "main"
    static let item = "item"
    static let photo = "photo"
}
#endif
