//
//  MacColumnsEditor.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI

// MARK: - Mac Columns Editor

/// Order and visibility of the table's columns, which the Cards view and preview follow too.
/// Both sync, so this is the one place to reorder: the table's own header drag is off.
struct MacColumnsEditor: View {
    let catalogue: Catalogue
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let columns = catalogue.macColumns
        let hidden = Set(catalogue.layoutOptions.hiddenColumns)

        VStack(alignment: .leading, spacing: 8) {
            Text("Columns")
                .font(.headline)
            Text("Drag to reorder. Cards and Quick Look follow the same order.")
                .font(.caption)
                .foregroundStyle(.secondary)

            List {
                ForEach(columns) { column in
                    Toggle(isOn: Binding(
                        get: { !hidden.contains(column.id) },
                        set: { catalogue.setMacColumn(column.id, hidden: !$0) }
                    )) {
                        Label(column.title, systemImage: column.field?.fieldType.icon ?? "calendar.badge.plus")
                    }
                }
                .onMove { source, destination in
                    var ids = columns.map(\.id)
                    ids.move(fromOffsets: source, toOffset: destination)
                    catalogue.setMacColumnOrder(ids)
                }
            }
            .listStyle(.bordered)
            .alternatingRowBackgrounds(.disabled)
            .frame(minHeight: 160, idealHeight: min(CGFloat(columns.count) * 28 + 12, 360))

            HStack {
                Button("Reset") {
                    catalogue.setMacColumnOrder([])
                    for column in columns { catalogue.setMacColumn(column.id, hidden: false) }
                }
                .help("Show every column, in field order")
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 280)
    }
}
#endif
