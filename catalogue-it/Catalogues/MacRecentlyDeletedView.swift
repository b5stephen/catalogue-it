//
//  MacRecentlyDeletedView.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData

// MARK: - Mac Recently Deleted

/// A catalogue's deleted items in the window's main area, each with its own Restore and Delete.
struct MacRecentlyDeletedView: View {
    let catalogue: Catalogue
    let onClose: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Query private var deletedItems: [CatalogueItem]
    @State private var selection: Set<PersistentIdentifier> = []
    /// Waiting on confirmation: permanent deletion can't be undone.
    @State private var pendingDeletion: [CatalogueItem] = []

    init(catalogue: Catalogue, onClose: @escaping () -> Void) {
        self.catalogue = catalogue
        self.onClose = onClose
        let targetID = catalogue.persistentModelID
        _deletedItems = Query(
            FetchDescriptor<CatalogueItem>(
                predicate: #Predicate { item in
                    item.catalogue?.persistentModelID == targetID && item.deletedDate != nil
                },
                sortBy: [SortDescriptor(\.deletedDate, order: .reverse)]
            )
        )
    }

    private var selectedItems: [CatalogueItem] {
        deletedItems.filter { selection.contains($0.persistentModelID) }
    }

    var body: some View {
        Group {
            if deletedItems.isEmpty {
                ContentUnavailableView(
                    "No Deleted Items",
                    systemImage: "trash",
                    description: Text("Items you delete are kept here for \(PurgeService.retentionDays) days before being permanently removed.")
                )
            } else {
                List(selection: $selection) {
                    ForEach(deletedItems) { item in
                        row(item)
                    }
                }
                .listStyle(.inset)
                .contextMenu(forSelectionType: PersistentIdentifier.self) { ids in
                    let items = deletedItems.filter { ids.contains($0.persistentModelID) }
                    if !items.isEmpty {
                        Button(items.count == 1 ? "Restore" : "Restore \(items.count) Items") { restore(items) }
                        Button(items.count == 1 ? "Delete Permanently…" : "Delete \(items.count) Items Permanently…",
                               role: .destructive) { pendingDeletion = items }
                    }
                }
                .onDeleteCommand {
                    if !selectedItems.isEmpty { pendingDeletion = selectedItems }
                }
                .safeAreaBar(edge: .top) { header }
            }
        }
        .background { MacCatalogueWash(catalogue: catalogue) }
        .catalogueTint(catalogue)
        .navigationTitle("Recently Deleted")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button("Back to \(catalogue.name)", systemImage: "chevron.backward", action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .help("Back to \(catalogue.name)")
            }
        }
        .confirmationDialog(
            pendingDeletion.count == 1
                ? "Permanently delete “\(pendingDeletion.first.map(title) ?? "")”?"
                : "Permanently delete \(pendingDeletion.count) items?",
            isPresented: Binding(get: { !pendingDeletion.isEmpty }, set: { if !$0 { pendingDeletion = [] } })
        ) {
            Button("Delete Permanently", role: .destructive) {
                let items = pendingDeletion
                pendingDeletion = []
                deletePermanently(items)
            }
            Button("Cancel", role: .cancel) { pendingDeletion = [] }
        } message: {
            Text("This can't be undone.")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            Text("Items are permanently deleted \(PurgeService.retentionDays) days after you delete them.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Restore All") { restore(deletedItems) }
            Button("Delete All…", role: .destructive) { pendingDeletion = deletedItems }
                .foregroundStyle(.red)
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Row

    private func row(_ item: CatalogueItem) -> some View {
        HStack(spacing: 12) {
            ItemThumbnailView(key: ThumbnailKey(item: item))
                .frame(width: 36, height: 36)
                .clipShape(.rect(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title(item))
                    .lineLimit(1)
                expiry(item)
                    .font(.caption)
            }
            Spacer(minLength: 12)
            Button("Restore") { restore([item]) }
            Button("Delete…", role: .destructive) { pendingDeletion = [item] }
                .foregroundStyle(.red)
        }
        .padding(.vertical, 4)
        .tag(item.persistentModelID)
    }

    private func title(_ item: CatalogueItem) -> String {
        let title = item.macTitle(in: catalogue)
        return title.isEmpty ? String(localized: "Untitled Item") : title
    }

    @ViewBuilder
    private func expiry(_ item: CatalogueItem) -> some View {
        if let days = daysUntilPurge(for: item) {
            Text(days == 0 ? "Permanently deleted today" : "Permanently deleted in \(days) day\(days == 1 ? "" : "s")")
                .foregroundStyle(days <= 3 ? Color.orange : Color.secondary)
        }
    }

    private func daysUntilPurge(for item: CatalogueItem) -> Int? {
        guard let deletedDate = item.deletedDate,
              let expiresAt = Calendar.current.date(byAdding: .day, value: PurgeService.retentionDays, to: deletedDate)
        else { return nil }
        return max(0, Calendar.current.dateComponents([.day], from: .now, to: expiresAt).day ?? 0)
    }

    // MARK: - Actions

    private func restore(_ items: [CatalogueItem]) {
        for item in items { item.deletedDate = nil }
        selection.subtract(items.map(\.persistentModelID))
        try? modelContext.save()
    }

    private func deletePermanently(_ items: [CatalogueItem]) {
        selection.subtract(items.map(\.persistentModelID))
        DeletionService.deleteItemsAndSave(items, in: modelContext)
    }
}
#endif
