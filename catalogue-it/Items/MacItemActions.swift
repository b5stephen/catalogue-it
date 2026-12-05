//
//  MacItemActions.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData

// MARK: - Mac Item Actions

/// What a row, card or menu command can do to a set of items; the workspace supplies them.
struct MacItemActions {
    var open: (Set<PersistentIdentifier>) -> Void
    var preview: (Set<PersistentIdentifier>) -> Void
    var share: (Set<PersistentIdentifier>) -> Void
    var duplicate: (Set<PersistentIdentifier>) -> Void
    var delete: (Set<PersistentIdentifier>) -> Void
    var bulkEdit: (Set<PersistentIdentifier>) -> MacBulkEditActions
}

// MARK: - Context Menu

/// Acts on the clicked row, or the whole selection when the click is inside it.
struct MacItemContextMenu: View {
    let ids: Set<PersistentIdentifier>
    let actions: MacItemActions

    var body: some View {
        if !ids.isEmpty {
            Button("Quick Look", systemImage: "eye") { actions.preview(ids) }
            Button("Open in New Window", systemImage: "macwindow.badge.plus") { actions.open(ids) }
            Divider()
            Button("Duplicate", systemImage: "plus.square.on.square") { actions.duplicate(ids) }
            Button("Share…", systemImage: "square.and.arrow.up") { actions.share(ids) }
            Divider()
            MacBulkEditMenu(actions: actions.bulkEdit(ids))
            Divider()
            Button(ids.count == 1 ? "Delete Item" : "Delete \(ids.count) Items", systemImage: "trash", role: .destructive) {
                actions.delete(ids)
            }
        }
    }
}
#endif
