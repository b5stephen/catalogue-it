//
//  MacItemDrag.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData
import UniformTypeIdentifiers

nonisolated extension UTType {
    /// Declared in Info.plist. Only this app reads it: the IDs mean nothing outside its store.
    static let catalogueItems = UTType(exportedAs: "dev.etched.catalogue-it.items")
}

/// Rows dragged out of the table or grid; the sidebar copies them into the catalogue they land on.
nonisolated struct MacItemDrag: Codable, Transferable {
    let ids: [PersistentIdentifier]

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .catalogueItems)
    }

    /// The whole selection when the dragged row is in it, as in Finder.
    init(row: PersistentIdentifier, selection: Set<PersistentIdentifier>) {
        ids = selection.contains(row) ? Array(selection) : [row]
    }
}
#endif
