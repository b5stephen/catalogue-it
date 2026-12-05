//
//  ItemRowView.swift
//  catalogue-it
//
//  Created by Stephen Denekamp on 20/02/2026.
//

import SwiftUI
import SwiftData

// MARK: - Item Row View

struct ItemRowView: View {
    let item: CatalogueItem
    let catalogue: Catalogue
    /// Off when the list is filtered to one status, where every row would show the same chip.
    var showStatusChip: Bool = false
    /// Decoded once by the list rather than per row.
    var showPhoto: Bool = true

    private var sortedFields: [FieldDefinition] {
        catalogue.sortedFieldDefinitions
    }

    /// Status and icon fields show as chip and badges, so they're left out of the summary lines.
    private var summaryFields: [FieldDefinition] {
        sortedFields.filter(\.isSummaryField)
    }

    private var statusChip: (label: String, tint: Color)? {
        guard showStatusChip, let statusField = catalogue.statusField,
              let label = statusField.statusLabel(for: item.statusValue)
        else { return nil }
        return (label, statusField.statusChipTint(for: item.statusValue))
    }

    /// Read from the values, not `flagKeys`, which only mirrors filter fields.
    private var setFlagFields: [FieldDefinition] {
        catalogue.iconBadgeFields.filter { item.isOn($0) }
    }

    private var primaryValue: String {
        guard let first = summaryFields.first else { return "Untitled Item" }
        let text = item.displayValue(for: first)
        return text.isEmpty ? "Untitled Item" : text
    }

    private var fieldSummaries: [(name: String, value: String)] {
        summaryFields
            .dropFirst()
            .prefix(2)
            .compactMap { field in
                let text = item.displayValue(for: field)
                return text.isEmpty ? nil : (name: field.name, value: text)
            }
    }

    var body: some View {
        HStack(spacing: 12) {
            // Radius derived from the card's so the corners run parallel.
            if showPhoto {
                ItemThumbnailView(key: ThumbnailKey(item: item))
                    .frame(width: AppConstants.ThumbnailSize.list, height: AppConstants.ThumbnailSize.list)
                    .clipShape(.rect(cornerRadius: AppConstants.ItemCard.thumbnailCornerRadius, style: .continuous))
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(primaryValue)
                    .font(.headline)
                    .lineLimit(1)

                ForEach(fieldSummaries, id: \.name) { summary in
                    Text("\(summary.name): \(summary.value)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            // Keep the thumbnail's height as the floor when the photo is off, so rows stay one height.
            .frame(minHeight: AppConstants.ThumbnailSize.list, alignment: .leading)

            Spacer(minLength: 0)

            // Flags inboard of the status chip, so the chips' trailing edges line up down the list.
            ForEach(setFlagFields) { flag in
                if let icon = flag.flagIconName {
                    Image(systemName: icon)
                        .symbolVariant(.fill)
                        .foregroundStyle(flag.flagColor ?? .accentColor)
                        .font(.caption)
                        .accessibilityLabel(flag.name)
                }
            }

            if let chip = statusChip {
                FieldChipView(text: chip.label, tint: chip.tint)
            }
        }
        // A container, so the identifier names the row rather than spreading to each child.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("item-\(primaryValue)")
    }
}

// MARK: - Item Thumbnail View

struct ItemThumbnailView: View {
    /// See `ThumbnailKey`: the load re-runs whenever any part of it changes.
    let key: ThumbnailKey
    @State private var loadedImage: Image?

    var body: some View {
        Group {
            if let loadedImage {
                loadedImage
                    .resizable()
                    .scaledToFill()
            } else {
                // The row clips to the tile shape.
                Rectangle()
                    .fill(.quaternary)
                    .overlay {
                        Image(systemName: "photo")
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
            }
        }
        .task(id: key) {
#if os(iOS)
            let itemID = key.itemID
            let key = "cover_\(itemID)"
            if let cached = await ImageCache.shared.image(for: key) {
                loadedImage = Image(uiImage: cached)
                return
            }
            // Off the actor so visible rows read in parallel; preparingForDisplay() decodes here too.
            let diskImage = await Task.detached(priority: .utility) { () -> UIImage? in
                guard let url = ThumbnailLoader.thumbnailCacheURL(for: itemID),
                      let data = try? Data(contentsOf: url),
                      let img = UIImage(data: data) else { return nil }
                return img.preparingForDisplay()
            }.value
            // A load in flight when the item was saved mustn't overwrite the thumbnail the save wrote.
            guard !Task.isCancelled else { return }
            if let ui = diskImage {
                await ImageCache.shared.store(ui, for: key)
                loadedImage = Image(uiImage: ui)
                return
            }
            // Each row gets its own ModelContext so visible rows fetch and decode in parallel.
            guard let container = ThumbnailLoader.container else { loadedImage = nil; return }
            let generated = await Task.detached(priority: .utility) { () -> (data: Data, image: UIImage)? in
                let context = ModelContext(container)
                var descriptor = FetchDescriptor<ItemPhoto>(
                    predicate: #Predicate { $0.item?.persistentModelID == itemID },
                    sortBy: [SortDescriptor(\.priority)]
                )
                descriptor.fetchLimit = 1
                guard let imageData = try? context.fetch(descriptor).first?.imageData,
                      let thumbData = makeThumbnailData(from: imageData),
                      let image = UIImage(data: thumbData)?.preparingForDisplay() else { return nil }
                return (thumbData, image)
            }.value
            guard !Task.isCancelled else { return }
            guard let generated else { loadedImage = nil; return }
            let thumbData = generated.data
            Task.detached(priority: .utility) { ThumbnailLoader.writeThumbnailToCache(thumbData, for: itemID) }
            await ImageCache.shared.store(generated.image, for: key)
            loadedImage = Image(uiImage: generated.image)
#elseif os(macOS)
            let itemID = key.itemID
            let key = "cover_\(itemID)"
            if let cached = await ImageCache.shared.image(for: key) {
                loadedImage = Image(nsImage: cached)
                return
            }
            let diskImage = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let url = ThumbnailLoader.thumbnailCacheURL(for: itemID),
                      let data = try? Data(contentsOf: url) else { return nil }
                return makeDisplayImage(from: data)
            }.value
            guard !Task.isCancelled else { return }
            if let diskImage {
                let image = NSImage(cgImage: diskImage, size: .zero)
                await ImageCache.shared.store(image, for: key)
                loadedImage = Image(nsImage: image)
                return
            }
            guard let container = ThumbnailLoader.container else { loadedImage = nil; return }
            let generated = await Task.detached(priority: .utility) { () -> (data: Data, image: CGImage)? in
                let context = ModelContext(container)
                var descriptor = FetchDescriptor<ItemPhoto>(
                    predicate: #Predicate { $0.item?.persistentModelID == itemID },
                    sortBy: [SortDescriptor(\.priority)]
                )
                descriptor.fetchLimit = 1
                guard let imageData = try? context.fetch(descriptor).first?.imageData,
                      let thumbData = makeThumbnailData(from: imageData),
                      let image = makeDisplayImage(from: thumbData) else { return nil }
                return (thumbData, image)
            }.value
            guard !Task.isCancelled else { return }
            guard let generated else { loadedImage = nil; return }
            let thumbData = generated.data
            Task.detached(priority: .utility) { ThumbnailLoader.writeThumbnailToCache(thumbData, for: itemID) }
            let image = NSImage(cgImage: generated.image, size: .zero)
            await ImageCache.shared.store(image, for: key)
            loadedImage = Image(nsImage: image)
#endif
        }
    }
}

// MARK: - Preview

#Preview {
    let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    let container = try! ModelContainer(for: Catalogue.self, configurations: config)

    let catalogue = Catalogue(name: "Model Planes", iconName: "airplane", colorHex: "#007AFF")
    container.mainContext.insert(catalogue)

    let field1 = FieldDefinition(name: "Manufacturer", fieldType: .text, priority: 0)
    field1.catalogue = catalogue
    container.mainContext.insert(field1)

    let field2 = FieldDefinition(name: "Year", fieldType: .number, priority: 1)
    field2.catalogue = catalogue
    container.mainContext.insert(field2)

    let item = CatalogueItem()
    item.catalogue = catalogue
    container.mainContext.insert(item)

    let val1 = FieldValue(fieldDefinition: field1, fieldType: .text)
    val1.textValue = "Airfix"
    val1.item = item
    container.mainContext.insert(val1)

    let val2 = FieldValue(fieldDefinition: field2, fieldType: .number)
    val2.numberValue = 1969
    val2.item = item
    container.mainContext.insert(val2)

    return List {
        ItemRowView(item: item, catalogue: catalogue)
    }
    .modelContainer(container)
}
