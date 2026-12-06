//
//  MacItemPreview.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData

// MARK: - Mac Item Preview Card

/// A read-only look at one item, as Quick Look gives a file: floating over the items, or in a
/// window of its own. Fields follow the catalogue's column order and hidden set.
struct MacItemPreviewCard: View {
    enum Placement {
        /// Over the items. `onPopOut` moves it into a window.
        case floating(onClose: () -> Void, onPopOut: () -> Void)
        /// In its own window. `onBringBack` returns it to the main window.
        case window(onBringBack: () -> Void)
    }

    let catalogue: Catalogue
    let item: CatalogueItem
    @Binding var photoIndex: Int
    let placement: Placement

    var body: some View {
        // Read here so a merge that bypasses observation still redraws.
        let _ = ThumbnailCacheState.shared.generation
        VStack(spacing: 0) {
            MacPreviewPhotos(item: item, index: $photoIndex)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    titleRow
                    details
                    if let notes = item.notes, !notes.isEmpty {
                        Divider()
                        Text(notes)
                            .font(.body)
                            .textSelection(.enabled)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .overlay(alignment: .topTrailing) { controls }
        .catalogueTint(catalogue)
    }

    // MARK: Title

    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(item.macTitle(in: catalogue))
                .font(.title2.weight(.semibold))
                .textSelection(.enabled)
            Spacer(minLength: 8)
            ForEach(catalogue.iconBadgeFields.filter { item.isOn($0) }) { flag in
                if let icon = flag.flagIconName {
                    Image(systemName: icon)
                        .symbolVariant(.fill)
                        .foregroundStyle(flag.flagColor ?? .accentColor)
                        .accessibilityLabel(flag.name)
                }
            }
            if let status = catalogue.statusField, let label = status.statusLabel(for: item.statusValue) {
                FieldChipView(text: label, tint: status.statusChipTint(for: item.statusValue))
            }
        }
    }

    // MARK: Details

    private var details: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 8) {
            ForEach(catalogue.macDetailColumns) { column in
                GridRow {
                    Text(column.title)
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                    Text(item.macDisplayValue(for: column))
                        .textSelection(.enabled)
                        .foregroundStyle(item.macDisplayValue(for: column) == "—" ? .tertiary : .primary)
                }
            }
        }
        .font(.callout)
    }

    // MARK: Controls

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: 6) {
            switch placement {
            case .floating(let onClose, let onPopOut):
                Button("Open in New Window", systemImage: "arrow.up.forward.app", action: onPopOut)
                    .help("Open in a separate window")
                Button("Close", systemImage: "xmark", action: onClose)
                    .help("Close (Space)")
            case .window(let onBringBack):
                Button("Show in Main Window", systemImage: "arrow.down.backward.and.arrow.up.forward.rectangle", action: onBringBack)
                    .help("Move back into the main window")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .padding(12)
    }
}

// MARK: - Photos

/// Full photos, downsampled off the main thread; ←→ (handled by the caller) step `index`.
private struct MacPreviewPhotos: View {
    let item: CatalogueItem
    @Binding var index: Int
    @State private var images: [NSImage] = []
    @State private var isZoomed = false
    @State private var isPinching = false
    @State private var loadedKey: ThumbnailKey?

    var body: some View {
        let key = ThumbnailKey(item: item)
        Group {
            if item.photos.isEmpty {
                EmptyView()
            } else if images.isEmpty {
                Rectangle()
                    .fill(.quaternary)
                    .frame(height: 320)
            } else {
                let current = images[min(max(index, 0), images.count - 1)]
                // Overlays on a fixed frame, not a ZStack, whose fill layer would size the stack
                // and crop the fitted photo.
                Color.clear
                    .frame(height: 320)
                    .frame(maxWidth: .infinity)
                    .overlay { MacPhotoBackdrop(image: Image(nsImage: current)) }
                    .overlay {
                        // Pinch to zoom; double-click stays "open in a window".
                        ZoomablePhotoView(
                            image: Image(nsImage: current), naturalSize: current.size,
                            isZoomed: $isZoomed, isPinching: $isPinching, doubleTapZooms: false
                        )
                        .id(min(max(index, 0), images.count - 1))
                    }
                    .clipped()
                    .contentShape(.rect)
                    .macOpensPhotoWindow(item: item, index: min(max(index, 0), images.count - 1))
                .overlay(alignment: .bottom) {
                    if images.count > 1 { pageDots }
                }
                .overlay { if images.count > 1 { pageButtons } }
                .accessibilityLabel("Photo \(index + 1) of \(images.count)")
            }
        }
        .task(id: key) {
            guard loadedKey != key else { return }
            loadedKey = key
            images = await Self.load(itemID: item.persistentModelID)
            index = min(index, max(images.count - 1, 0))
        }
    }

    private var pageDots: some View {
        HStack(spacing: 6) {
            ForEach(images.indices, id: \.self) { dot in
                Circle()
                    .fill(dot == index ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.45)))
                    .frame(width: 6, height: 6)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .glassEffect(.regular, in: .capsule)
        .padding(.bottom, 10)
    }

    private var pageButtons: some View {
        HStack {
            Button("Previous Photo", systemImage: "chevron.left") { index = max(index - 1, 0) }
                .disabled(index == 0)
            Spacer()
            Button("Next Photo", systemImage: "chevron.right") { index = min(index + 1, images.count - 1) }
                .disabled(index >= images.count - 1)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .padding(.horizontal, 10)
    }

    private static func load(itemID: PersistentIdentifier) async -> [NSImage] {
        guard let container = ThumbnailLoader.container else { return [] }
        let cgImages = await Task.detached(priority: .userInitiated) { () -> [CGImage] in
            let context = ModelContext(container)
            let descriptor = FetchDescriptor<ItemPhoto>(
                predicate: #Predicate { $0.item?.persistentModelID == itemID },
                sortBy: [SortDescriptor(\.priority)]
            )
            let photos = (try? context.fetch(descriptor)) ?? []
            return photos.compactMap { makeDisplayImage(from: $0.imageData, maxPixelSize: 1600) }
        }.value
        return cgImages.map { NSImage(cgImage: $0, size: .zero) }
    }
}

// MARK: - Pop-Out Window

/// The scene value of the item windows; the main window picks up a bring-back request through
/// `MacPreviewRequests`.
struct MacItemWindow: View {
    let itemID: PersistentIdentifier?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var photoIndex = 0

    private var item: CatalogueItem? {
        guard let itemID else { return nil }
        // A fetch, not `model(for:)`, which hands back a fault for an item deleted elsewhere.
        var descriptor = FetchDescriptor<CatalogueItem>(predicate: #Predicate { $0.persistentModelID == itemID })
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    var body: some View {
        Group {
            if let item, item.deletedDate == nil, let catalogue = item.catalogue {
                MacItemPreviewCard(
                    catalogue: catalogue,
                    item: item,
                    photoIndex: $photoIndex,
                    placement: .window(onBringBack: {
                        MacPreviewRequests.shared.pending = itemID
                        dismissWindow()
                    })
                )
                // The photo runs up under a clear title bar; the title stays for the Window menu.
                .ignoresSafeArea(.container, edges: .top)
                .navigationTitle(item.macTitle(in: catalogue))
                .toolbar(removing: .title)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .onKeyPress(.leftArrow) { photoIndex = max(photoIndex - 1, 0); return .handled }
                .onKeyPress(.rightArrow) { photoIndex = min(photoIndex + 1, max(item.photos.count - 1, 0)); return .handled }
            } else {
                ContentUnavailableView("Item Not Available", systemImage: "questionmark.square.dashed",
                                       description: Text("It may have been deleted."))
            }
        }
        .frame(minWidth: 380, idealWidth: 480, minHeight: 420, idealHeight: 640)
    }
}

// MARK: - Preview Requests

/// A pop-out window asking a main window to show its item inline again.
@MainActor
@Observable
final class MacPreviewRequests {
    static let shared = MacPreviewRequests()
    var pending: PersistentIdentifier?
}
#endif
