//
//  MacPhotoWindow.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData

// MARK: - Photo Window

/// Which item's photos a photo window shows, and the one it opens on.
struct MacPhotoWindowValue: Hashable, Codable {
    let itemID: PersistentIdentifier
    let index: Int
}

/// An item's photos at full size, opened by double-clicking one in the inspector or preview.
struct MacPhotoWindow: View {
    let value: MacPhotoWindowValue?

    @Environment(\.modelContext) private var modelContext

    private var item: CatalogueItem? {
        guard let itemID = value?.itemID else { return nil }
        // A fetch, not `model(for:)`, which hands back a fault for an item deleted elsewhere.
        var descriptor = FetchDescriptor<CatalogueItem>(predicate: #Predicate { $0.persistentModelID == itemID })
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    var body: some View {
        Group {
            if let value, let item, item.deletedDate == nil, !item.photos.isEmpty {
                let photos = item.photos.sorted { $0.priority < $1.priority }
                FullScreenPhotoView(photos: photos, initialIndex: min(value.index, photos.count - 1))
                    .navigationTitle(item.catalogue.map { item.macTitle(in: $0) } ?? String(localized: "Photos"))
            } else {
                ContentUnavailableView("Photo Not Available", systemImage: "photo",
                                       description: Text("It may have been removed."))
            }
        }
        .frame(minWidth: 420, minHeight: 320)
    }
}

extension View {
    /// Double-click opens the photo at `index` in its own window.
    func macOpensPhotoWindow(item: CatalogueItem, index: Int) -> some View {
        modifier(MacOpensPhotoWindow(itemID: item.persistentModelID, index: index))
    }
}

private struct MacOpensPhotoWindow: ViewModifier {
    let itemID: PersistentIdentifier
    let index: Int
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .onTapGesture(count: 2) {
                openWindow(id: MacWindowID.photo, value: MacPhotoWindowValue(itemID: itemID, index: index))
            }
            .accessibilityAction(named: "Open Photo") {
                openWindow(id: MacWindowID.photo, value: MacPhotoWindowValue(itemID: itemID, index: index))
            }
            .help("Double-click to open the photo")
    }
}
#endif

#if os(macOS)
/// The photo's own colours, blurred, behind a photo that doesn't fill its frame, so a
/// portrait shot doesn't sit between grey bars.
struct MacPhotoBackdrop: View {
    let image: Image

    var body: some View {
        image
            .resizable()
            .scaledToFill()
            .blur(radius: 36, opaque: true)
            .saturation(1.3)
            .overlay(.black.opacity(0.12))
            .accessibilityHidden(true)
    }
}
#endif
