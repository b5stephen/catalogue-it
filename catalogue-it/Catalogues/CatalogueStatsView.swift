//
//  CatalogueStatsView.swift
//  catalogue-it
//
//  Created by Stephen Denekamp on 15/03/2026.
//

import SwiftUI
import SwiftData

// MARK: - Catalogue Stats View

struct CatalogueStatsView: View {
    @Bindable var catalogue: Catalogue
    @Environment(\.dismiss) private var dismiss

    private var activeItems: [CatalogueItem] {
        catalogue.items.filter { $0.deletedDate == nil }
    }

    private var totalPhotos: Int {
        activeItems.reduce(0) { $0 + $1.photos.count }
    }

    private var sortedFields: [FieldDefinition] {
        catalogue.sortedFieldDefinitions
    }

    /// Excludes the synthetic "All".
    private var statusCounts: [(label: String, count: Int)] {
        catalogue.statusTabDescriptors
            .filter { $0.tab != .all }
            .compactMap { descriptor in
                guard let stored = descriptor.tab.storedValue else { return nil }
                return (descriptor.label, activeItems.count { $0.statusValue == stored })
            }
    }

    /// Counted separately: flags don't partition the total as statuses do.
    private var flagCounts: [(label: String, count: Int)] {
        catalogue.flagFields.map { flag in
            let token = ItemFacetBuilder.flagToken(for: flag.fieldID)
            return (flag.name, activeItems.count { $0.flagKeys.contains(token) })
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Items") {
                    LabeledContent("Total", value: activeItems.count.formatted())
                    ForEach(statusCounts + flagCounts, id: \.label) { entry in
                        LabeledContent(entry.label, value: entry.count.formatted())
                    }
                    LabeledContent("Photos", value: totalPhotos.formatted())
                }

                CatalogueStorageSection(catalogue: catalogue)

                if !sortedFields.isEmpty {
                    Section("Field Completion") {
                        ForEach(sortedFields) { field in
                            FieldCompletionRow(field: field, items: activeItems)
                        }
                    }
                }
            }
            .navigationTitle("Statistics")
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#else
            .formStyle(.grouped)
#endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
#if os(macOS)
        // A sheet sizes to its content's ideal height, which a Form doesn't have.
        .frame(width: 440)
        .frame(minHeight: 260, idealHeight: 400)
#endif
    }
}

// MARK: - Field Completion Row

private struct FieldCompletionRow: View {
    let field: FieldDefinition
    let items: [CatalogueItem]

    private var completionRate: Double {
        guard !items.isEmpty else { return 0 }
        let filled = items.count { item in
            item.value(for: field)?.displayValue(options: field.fieldOptions).isEmpty == false
        }
        return Double(filled) / Double(items.count) * 100
    }

    var body: some View {
        LabeledContent(field.name) {
            HStack(spacing: 10) {
#if os(macOS)
                ProgressView(value: completionRate, total: 100)
                    .frame(width: 120)
                    .tint(completionRate == 100 ? Color.green : Color.accentColor)
#endif
                Text(completionRate.formatted(.number.precision(.fractionLength(0))) + "%")
                    .monospacedDigit()
                    .foregroundStyle(completionRate == 100 ? Color.green : Color.secondary)
#if os(macOS)
                    .frame(minWidth: 36, alignment: .trailing)
#endif
            }
        }
    }
}
