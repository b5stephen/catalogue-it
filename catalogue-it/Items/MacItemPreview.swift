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
        /// Over the items, moved by dragging it to `offset`. `onPopOut` moves it into a window.
        case floating(offset: Binding<CGSize>, onClose: () -> Void, onPopOut: () -> Void)
        /// In its own window, whose title bar holds the window's controls.
        case window
    }

    let catalogue: Catalogue
    let item: CatalogueItem
    @Binding var photoIndex: Int
    let placement: Placement

    var body: some View {
        // Read here so a merge that bypasses observation still redraws.
        let _ = ThumbnailCacheState.shared.generation
        VStack(spacing: 0) {
            MacPreviewPhotos(item: item, index: $photoIndex, dragOffset: dragOffset)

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
                // The scroll view takes the mouse over its whole area, so the drag area is
                // inside it, stretched over the empty space below the details.
                .frame(maxWidth: .infinity, minHeight: detailsHeight, alignment: .topLeading)
                .background { dragArea }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, height in
                detailsHeight = height
            }
        }
        .background { dragArea }
        .overlay(alignment: .topTrailing) { controls }
        .catalogueTint(catalogue)
    }

    @State private var detailsHeight: CGFloat = 0

    /// Behind the content, so it only takes drags that start on empty space: text stays
    /// selectable and buttons keep their clicks.
    private var dragArea: some View {
        Color.clear.contentShape(.rect).modifier(MacPreviewDragArea(offset: dragOffset))
    }

    private var dragOffset: Binding<CGSize>? {
        if case .floating(let offset, _, _) = placement { offset } else { nil }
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
            case .floating(_, let onClose, let onPopOut):
                Button("Open in New Window", systemImage: "arrow.up.forward.app", action: onPopOut)
                    .help("Open in a separate window")
                Button("Close", systemImage: "xmark", action: onClose)
                    .help("Close (Space)")
            case .window:
                EmptyView()
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        // Plain glass over the photo: the catalogue colour would fight it.
        .tint(nil)
        .foregroundStyle(.primary)
        .padding(12)
    }
}

// MARK: - Photos

/// Full photos, downsampled off the main thread; ←→ (handled by the caller) step `index`.
private struct MacPreviewPhotos: View {
    let item: CatalogueItem
    @Binding var index: Int
    let dragOffset: Binding<CGSize>?
    @State private var images: [NSImage] = []
    @State private var isZoomed = false
    @State private var isPinching = false
    @State private var loadedKey: ThumbnailKey?
    /// How far a trackpad swipe in progress has moved the photos, in points.
    @State private var swipeOffset: CGFloat = 0
    @State private var stripWidth: CGFloat = 0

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
                Color.clear
                    .frame(height: 320)
                    .frame(maxWidth: .infinity)
                    .overlay { GeometryReader { strip(width: $0.size.width) } }
                    .clipped()
                    .contentShape(.rect)
                    // Alongside the zoom view's gestures rather than competing with them, which
                    // cut drags short. A zoomed photo pans instead.
                    .modifier(MacPreviewDragArea(offset: dragOffset, isEnabled: !isZoomed && !isPinching,
                                                 isSimultaneous: true))
                    .modifier(MacTrackpadSwipe(
                        isEnabled: images.count > 1 && !isZoomed && !isPinching,
                        onChanged: { swipeOffset = $0 },
                        onEnded: { finishSwipe(translation: $0, lastDelta: $1) }
                    ))
                    .animation(.snappy(duration: 0.3), value: index)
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

    /// The current photo and its neighbours side by side, so a swipe drags the next one in.
    private func strip(width: CGFloat) -> some View {
        let current = min(max(index, 0), images.count - 1)
        let atEnd = (current == 0 && swipeOffset > 0) || (current == images.count - 1 && swipeOffset < 0)
        let offset = atEnd ? swipeOffset * 0.3 : swipeOffset
        return ZStack {
            ForEach(max(current - 1, 0)...min(current + 1, images.count - 1), id: \.self) { page in
                let image = images[page]
                // Overlays on a fixed frame, not a ZStack, whose fill layer would size the stack
                // and crop the fitted photo.
                Color.clear
                    .frame(width: width, height: 320)
                    .overlay { MacPhotoBackdrop(image: Image(nsImage: image)) }
                    .overlay {
                        // One view for every page, not a branch on `current`: changing branch
                        // when a swipe lands would cross-fade instead of sliding.
                        let isCurrent = page == current
                        ZoomablePhotoView(
                            image: Image(nsImage: image), naturalSize: image.size,
                            isZoomed: isCurrent ? $isZoomed : .constant(false),
                            isPinching: isCurrent ? $isPinching : .constant(false),
                            doubleTapZooms: false
                        )
                        // It keeps its image in @State, and pages are keyed by index, so a new
                        // item's photo would otherwise reuse the last one's.
                        .id(ObjectIdentifier(image))
                    }
                    .clipped()
                    .offset(x: CGFloat(page - current) * width + offset)
                    .transition(.identity)
            }
        }
        .onChange(of: width, initial: true) { stripWidth = width }
    }

    /// A swipe past a quarter of the width, or a flick, moves one photo; anything else springs back.
    private func finishSwipe(translation: CGFloat, lastDelta: CGFloat) {
        let isFlick = abs(lastDelta) > 6 && abs(translation) > 20 && (lastDelta < 0) == (translation < 0)
        var step = 0
        if abs(translation) > stripWidth * 0.25 || isFlick {
            // Content follows the fingers: a swipe to the left brings in the next photo.
            step = translation < 0 ? 1 : -1
        }
        let target = min(max(index + step, 0), images.count - 1)
        // Each page animates from where the fingers left it.
        withAnimation(.snappy(duration: 0.3)) {
            index = target
            swipeOffset = 0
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
        .tint(nil)
        .foregroundStyle(.primary)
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

// MARK: - Dragging

/// Drags the floating card by its photo or empty space. The pop-out window has none: it moves
/// by its title bar like any window.
private struct MacPreviewDragArea: ViewModifier {
    let offset: Binding<CGSize>?
    var isEnabled = true
    var isSimultaneous = false
    /// Keyed by where the drag began: a drag cancelled by a competing gesture never reaches
    /// `onEnded`, and the next one must not resume from the old start, or the card jumps back.
    @State private var dragStart: (location: CGPoint, offset: CGSize)?

    func body(content: Content) -> some View {
        if let offset {
            let drag = dragGesture(offset)
            if isSimultaneous {
                content.simultaneousGesture(drag, isEnabled: isEnabled)
            } else {
                content.gesture(drag, isEnabled: isEnabled)
            }
        } else {
            content
        }
    }

    private func dragGesture(_ offset: Binding<CGSize>) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { value in
                if dragStart?.location != value.startLocation {
                    dragStart = (value.startLocation, offset.wrappedValue)
                }
                guard let start = dragStart?.offset else { return }
                offset.wrappedValue = CGSize(width: start.width + value.translation.width,
                                             height: start.height + value.translation.height)
            }
            .onEnded { _ in dragStart = nil }
    }
}

// MARK: - Trackpad Swipe

/// A two-finger sideways swipe over the view, reported as it moves and when the fingers lift.
/// SwiftUI has no trackpad-swipe gesture, so scroll events are watched while the pointer is
/// over it; vertical scrolls pass through.
private struct MacTrackpadSwipe: ViewModifier {
    let isEnabled: Bool
    /// The total horizontal travel so far; positive is to the right.
    let onChanged: (CGFloat) -> Void
    /// The total travel and the last event's delta, which tells a flick from a slow drag.
    let onEnded: (CGFloat, CGFloat) -> Void

    /// Read by the event monitor, which outlives any one copy of this struct.
    @MainActor
    private final class Tracker {
        enum Axis { case undecided, horizontal, vertical }
        var isHovering = false
        var isEnabled = false
        var onChanged: (CGFloat) -> Void = { _ in }
        var onEnded: (CGFloat, CGFloat) -> Void = { _, _ in }
        var axis = Axis.undecided
        var travel: CGFloat = 0
        var lastDelta: CGFloat = 0
        var monitor: Any?

        func handle(_ event: NSEvent) -> NSEvent? {
            guard isEnabled, event.hasPreciseScrollingDeltas else { return event }
            // The momentum after a swipe would otherwise scroll what's underneath.
            if !event.momentumPhase.isEmpty { return axis == .horizontal ? nil : event }
            if event.phase == .mayBegin || event.phase == .began {
                guard isHovering else { return event }
                axis = .undecided
                travel = 0
                lastDelta = 0
            }
            // Once a swipe is ours it stays ours, even if the pointer leaves the photo.
            if axis == .undecided {
                guard isHovering, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return event }
                axis = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? .horizontal : .vertical
            }
            guard axis == .horizontal else { return event }
            if event.phase == .ended || event.phase == .cancelled {
                onEnded(travel, event.phase == .cancelled ? 0 : lastDelta)
                return nil
            }
            if event.scrollingDeltaX != 0 { lastDelta = event.scrollingDeltaX }
            travel += event.scrollingDeltaX
            onChanged(travel)
            return nil
        }
    }

    @State private var tracker = Tracker()

    func body(content: Content) -> some View {
        let tracker = tracker
        content
            .onHover { tracker.isHovering = $0 }
            .onChange(of: isEnabled, initial: true) { tracker.isEnabled = isEnabled }
            .onAppear {
                tracker.onChanged = onChanged
                tracker.onEnded = onEnded
                // Local monitors run on the main thread.
                tracker.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                    tracker.handle(event)
                }
            }
            .onDisappear {
                if let monitor = tracker.monitor { NSEvent.removeMonitor(monitor) }
                tracker.monitor = nil
            }
    }
}

// MARK: - Floating Layer

/// The window's Quick Look card. The window draws it, above the sidebar, which would otherwise
/// cover a card dragged over it; the catalogue workspace supplies it.
@MainActor
@Observable
final class MacQuickLookHost {
    var card: ((Binding<CGSize>) -> AnyView)?
    /// New each time the card opens, so it starts in the middle again.
    var openID = UUID()
}

extension EnvironmentValues {
    @Entry var macQuickLookHost: MacQuickLookHost? = nil
}

/// Holds the Quick Look card over the window, centred, and dragged within it below the
/// toolbar. Its position lives here, so a drag redraws this layer only, not the table.
struct MacFloatingPreviewLayer<Card: View>: View {
    @ViewBuilder let card: (Binding<CGSize>) -> Card
    @State private var offset: CGSize = .zero
    @State private var cardSize: CGSize = .zero

    private static var margin: CGFloat { 32 }

    var body: some View {
        GeometryReader { proxy in
            let area = proxy.frame(in: .global)
            // Zero over the whole window; kept in case the layer sits after a leading column.
            let centring = -area.minX / 2
            card(Binding(get: { offset }, set: { offset = clamped($0, in: area, centring: centring) }))
                .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
                .padding(Self.margin)
                .offset(x: centring + offset.width, y: offset.height)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    /// Inside the layer, which already ends below the toolbar.
    private func clamped(_ proposed: CGSize, in area: CGRect, centring: CGFloat) -> CGSize {
        guard cardSize.width > 0 else { return proposed }
        let halfWidth = cardSize.width / 2, halfHeight = cardSize.height / 2
        let minX = area.minX + halfWidth - (area.midX + centring)
        let maxX = area.maxX - halfWidth - (area.midX + centring)
        let maxY = max(area.height / 2 - halfHeight, 0)
        return CGSize(width: min(max(proposed.width, min(minX, maxX)), max(minX, maxX)),
                      height: min(max(proposed.height, -maxY), maxY))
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
                    placement: .window
                )
                .navigationTitle(item.macTitle(in: catalogue))
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        // Picture in Picture's "put back" symbol, as a plain title-bar icon.
                        Button("Show in Main Window", systemImage: "pip.enter") {
                            MacPreviewRequests.shared.pending = itemID
                            dismissWindow()
                        }
                        .help("Move back into the main window")
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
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
