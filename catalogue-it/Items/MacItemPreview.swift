//
//  MacItemPreview.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData

// MARK: - Mac Item Preview Card

/// A read-only look at one item, as Quick Look gives a file: floating over the items, or in a
/// window of its own. Fields follow the catalogue's column order and hidden set; empty ones are
/// left out.
struct MacItemPreviewCard: View {
    enum Placement {
        /// Over the items, moved by dragging it to `offset`.
        case floating(MacFloatingPreview)
        /// In its own window, whose title bar holds the window's controls.
        case window
    }

    let catalogue: Catalogue
    let item: CatalogueItem
    @Binding var photoIndex: Int
    let placement: Placement

    @Environment(\.colorScheme) private var colorScheme
    @State private var detailsHeight: CGFloat = 0

    /// Without photos, the band shows the first two values, so the list starts after them.
    private static let subtitleCount = 2

    private var isWindow: Bool {
        if case .window = placement { true } else { false }
    }

    var body: some View {
        // Read here so a merge that bypasses observation still redraws.
        let _ = ThumbnailCacheState.shared.generation
        let values = filledColumns
        let hasPhotos = !item.photos.isEmpty
        VStack(spacing: 0) {
            if hasPhotos {
                MacPreviewPhotos(item: item, index: $photoIndex, dragOffset: dragOffset,
                                 arrowsStepPhotos: isWindow)
            } else {
                MacPreviewBand(catalogue: catalogue,
                               subtitle: values.prefix(Self.subtitleCount).map(\.value).joined(separator: " · "))
                    .background { dragArea }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(item.macTitle(in: catalogue))
                            .font(.title2.weight(.semibold))
                            .textSelection(.enabled)
                        badges
                    }
                    details(hasPhotos ? values : Array(values.dropFirst(Self.subtitleCount)))
                    if let notes = item.notes, !notes.isEmpty {
                        Divider()
                        Text(notes)
                            .font(.body)
                            .textSelection(.enabled)
                    }
                    Divider()
                    MacItemDatesLine(item: item)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
                // The scroll view takes the mouse over its whole area, so the drag area is
                // inside it, stretched over the empty space below the details.
                .frame(maxWidth: .infinity, minHeight: detailsHeight, alignment: .topLeading)
                .background { dragArea }
                .background(alignment: .top) { wash }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, height in
                detailsHeight = height
            }

            footer
        }
        .background { dragArea }
        .overlay(alignment: .top) { controls }
        .catalogueTint(catalogue)
    }

    /// Behind the content, so it only takes drags that start on empty space: text stays
    /// selectable and buttons keep their clicks.
    private var dragArea: some View {
        Color.clear.contentShape(.rect).modifier(MacPreviewDragArea(offset: dragOffset))
    }

    private var dragOffset: Binding<CGSize>? {
        if case .floating(let floating) = placement { floating.offset } else { nil }
    }

    /// The catalogue's colour behind the title, fading out down the card, as on iOS.
    private var wash: some View {
        LinearGradient(
            colors: [catalogue.palette(for: colorScheme).tint.opacity(0.13), .clear],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 160)
        .allowsHitTesting(false)
    }

    // MARK: Badges

    /// Status, then each icon flag that is on, by name: the details leave both out.
    @ViewBuilder
    private var badges: some View {
        let flags = catalogue.iconBadgeFields.filter { item.isOn($0) }
        let status = catalogue.statusField.flatMap { field in
            field.statusLabel(for: item.statusValue).map { (label: $0, tint: field.statusChipTint(for: item.statusValue)) }
        }
        if status != nil || !flags.isEmpty {
            MacBadgeFlow(spacing: 6) {
                if let status {
                    MacPreviewBadge(tint: status.tint) {
                        Circle().fill(status.tint).frame(width: 7, height: 7)
                    } label: {
                        Text(status.label)
                    }
                }
                ForEach(flags) { flag in
                    MacPreviewBadge(tint: flag.flagColor ?? catalogue.palette(for: colorScheme).tint) {
                        if let icon = flag.flagIconName {
                            Image(systemName: icon).symbolVariant(.fill)
                        }
                    } label: {
                        Text(flag.name)
                    }
                }
            }
        }
    }

    // MARK: Details

    private struct Value: Identifiable {
        let column: MacItemColumn
        let value: String
        var id: String { column.id }
    }

    private var filledColumns: [Value] {
        // The dates line below already says when the item was added.
        catalogue.macPreviewColumns.compactMap { column in
            guard column.kind != .dateAdded else { return nil }
            let value = item.macDisplayValue(for: column)
            return value == MacItemColumn.emptyValue ? nil : Value(column: column, value: value)
        }
    }

    @ViewBuilder
    private func details(_ values: [Value]) -> some View {
        if !values.isEmpty {
            Divider()
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 8) {
                ForEach(values) { entry in
                    GridRow {
                        Text(entry.column.title)
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Text(entry.value)
                            .textSelection(.enabled)
                    }
                }
            }
            .font(.callout)
        }
    }

    // MARK: Controls

    @ViewBuilder
    private var controls: some View {
        if case .floating(let floating) = placement {
            HStack(spacing: 6) {
                Button("Close", systemImage: "xmark", action: floating.onClose)
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.circle)
                    .help("Close (Space)")
                if let position = floating.position {
                    Text(position)
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .glassEffect(.regular, in: .capsule)
                }
                Spacer()
                Button("Edit", action: floating.onEdit)
                    .buttonBorderShape(.capsule)
                    .help("Edit in the inspector (Return)")
                Button("Open in New Window", systemImage: "arrow.up.forward.app", action: floating.onPopOut)
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.circle)
                    .help("Open in a separate window (⌘O)")
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            // Plain glass over the photo: the catalogue colour would fight it.
            .tint(nil)
            .foregroundStyle(.primary)
            .padding(12)
        }
    }

    // MARK: Footer

    private var footer: some View {
        let hasPhotoSteps = item.photos.count > 1
        return HStack(spacing: 12) {
            switch placement {
            case .floating(let floating):
                keyHint(floating.itemKeys, "item")
                if hasPhotoSteps { keyHint(floating.photoKeys, "photo") }
                keyHint("Return", "edit")
                keyHint("⌘O", "pop out")
                Spacer(minLength: 8)
                keyHint("Space", "close")
            case .window:
                if hasPhotoSteps { keyHint("←→", "photo") }
                keyHint("Return", "edit")
                keyHint("Space", "put back")
                Spacer(minLength: 8)
                keyHint("⌘W", "close")
            }
        }
        .font(.caption)
        .lineLimit(1)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .background(.quaternary.opacity(0.5))
        .overlay(alignment: .top) { Divider() }
    }

    private func keyHint(_ keys: String, _ action: LocalizedStringKey) -> some View {
        HStack(spacing: 4) {
            Text(keys).fontWeight(.semibold).foregroundStyle(.primary)
            Text(action)
        }
        .fixedSize()
    }
}

/// What the floating card needs from the window it floats in.
struct MacFloatingPreview {
    let offset: Binding<CGSize>
    /// "2 of 6", when previewing a selection; `nil` for a single item.
    let position: String?
    /// The keys that step the item, which differ between the table and the grids.
    let itemKeys: String
    let photoKeys: String
    let onClose: () -> Void
    let onEdit: () -> Void
    let onPopOut: () -> Void
}

// MARK: - Band

/// The header of an item without photos: the catalogue's own colour, icon and two values.
private struct MacPreviewBand: View {
    let catalogue: Catalogue
    let subtitle: String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = catalogue.palette(for: colorScheme)
        Rectangle()
            .fill(palette.fill)
            .frame(height: 118)
            .overlay(alignment: .bottomTrailing) {
                // Below the buttons, cropped by the band's bottom edge.
                CatalogueIconView(icon: catalogue.icon, color: palette.primaryText, size: 76, tileCornerRadius: 18)
                    .frame(width: 96, height: 96)
                    .opacity(0.13)
                    .offset(x: 10, y: 34)
                    .accessibilityHidden(true)
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 10) {
                    CatalogueIconView(icon: catalogue.icon, color: palette.iconGlyph, size: 17, tileCornerRadius: 10)
                        .frame(width: 34, height: 34)
                        .background(palette.iconTint, in: .rect(cornerRadius: 10, style: .continuous))
                        .clipShape(.rect(cornerRadius: 10, style: .continuous))
                        .accessibilityHidden(true)
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            }
    }
}

// MARK: - Badges

private struct MacPreviewBadge<Icon: View, Label: View>: View {
    let tint: Color
    @ViewBuilder let icon: Icon
    @ViewBuilder let label: Label

    var body: some View {
        HStack(spacing: 5) {
            icon
            label
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(tint.opacity(0.15), in: .capsule)
    }
}

/// Lays badges in rows, wrapping when a row is full.
private struct MacBadgeFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(for: subviews, width: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(for: subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(for subviews: Subviews, width: CGFloat) -> [Row] {
        var rows = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}

// MARK: - Photos

/// Full photos, downsampled off the main thread; ←→ (handled by the caller) step `index`.
private struct MacPreviewPhotos: View {
    let item: CatalogueItem
    @Binding var index: Int
    let dragOffset: Binding<CGSize>?
    /// Off in the floating card, where the table and grid own the arrow keys.
    let arrowsStepPhotos: Bool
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
                .keyboardShortcut(arrowsStepPhotos ? KeyboardShortcut(.leftArrow, modifiers: []) : nil)
                .disabled(index == 0)
            Spacer()
            Button("Next Photo", systemImage: "chevron.right") { index = min(index + 1, images.count - 1) }
                .keyboardShortcut(arrowsStepPhotos ? KeyboardShortcut(.rightArrow, modifiers: []) : nil)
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

// MARK: - Preview Keys

/// The preview's keys, for the grids, whose own arrow and Return handlers would otherwise take
/// them first. The table gets the same through `MacTableKeyActions`.
struct MacPreviewKeyActions {
    /// Steps through a previewed selection; `false` when none is being previewed.
    var stepItem: (Int) -> Bool
    /// Return; `false` when the card isn't open.
    var edit: () -> Bool
}

extension EnvironmentValues {
    @Entry var macPreviewKeys: MacPreviewKeyActions? = nil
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
                        // Toolbar shortcuts, not onKeyPress: nothing in this window takes focus.
                        Button("Edit", systemImage: "pencil") { bringBack(editing: true) }
                            .keyboardShortcut(.return, modifiers: [])
                            .help("Edit in the main window (Return)")
                    }
                    .sharedBackgroundVisibility(.hidden)
                    ToolbarItem(placement: .primaryAction) {
                        // Picture in Picture's "put back" symbol, as a plain title-bar icon.
                        Button("Show in Main Window", systemImage: "pip.enter") { bringBack(editing: false) }
                            .keyboardShortcut(.space, modifiers: [])
                            .help("Move back into the main window (Space)")
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
            } else {
                ContentUnavailableView("Item Not Available", systemImage: "questionmark.square.dashed",
                                       description: Text("It may have been deleted."))
            }
        }
        .frame(minWidth: 380, idealWidth: 480, minHeight: 420, idealHeight: 640)
    }

    private func bringBack(editing: Bool) {
        MacPreviewRequests.shared.editsPending = editing
        MacPreviewRequests.shared.pending = itemID
        dismissWindow()
    }
}

// MARK: - Preview Requests

/// A pop-out window asking a main window to show its item inline again.
@MainActor
@Observable
final class MacPreviewRequests {
    static let shared = MacPreviewRequests()
    var pending: PersistentIdentifier?
    /// With `pending`: open the item in the inspector to edit, rather than in the card.
    var editsPending = false
}
// MARK: - Previews

#if DEBUG
/// Built in place: a Mac preview runs the whole app, on an in-memory store (`usesIsolatedStore`).
@MainActor
private enum MacPreviewCardSample {
    static func make(withPhotos: Bool) -> (ModelContainer, Catalogue, CatalogueItem) {
        let container = try! ModelContainer(
            for: Schema(versionedSchema: CatalogueSchemaCurrent.self),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        // The card loads full photos through this container.
        ThumbnailLoader.container = container
        let context = container.mainContext
        let catalogue = withPhotos
            ? Catalogue(name: "Model Aircraft", iconName: "airplane", colorHex: "#E8590C")
            : Catalogue(name: "Books", iconName: "books.vertical", colorHex: "#2F6FDB")
        context.insert(catalogue)

        var definitions: [FieldDefinition] = []
        func field(_ name: String, _ type: FieldType, role: DisplayRole = .none,
                   configure: (FieldDefinition) -> Void = { _ in }) -> FieldDefinition {
            let definition = FieldDefinition(name: name, fieldType: type, priority: definitions.count, displayRole: role)
            context.insert(definition)
            definition.catalogue = catalogue
            configure(definition)
            definitions.append(definition)
            return definition
        }

        let item = CatalogueItem()
        context.insert(item)
        item.catalogue = catalogue
        var values: [FieldValue] = []
        func set(_ definition: FieldDefinition, _ assign: (FieldValue) -> Void) {
            let value = FieldValue(fieldDefinition: definition, fieldType: definition.fieldType)
            context.insert(value)
            assign(value)
            value.sortKey = SortKeyEncoder.sortKey(for: value)
            value.item = item
            values.append(value)
        }
        func flag(_ name: String, icon: String) -> FieldDefinition {
            field(name, .boolean, role: .flagFilter) { $0.booleanOptions = BooleanOptions(flagIconName: icon) }
        }

        if withPhotos {
            set(field("Name", .text)) { $0.textValue = "Spitfire Mk IX" }
            set(field("Kit maker", .text)) { $0.textValue = "Eduard" }
            set(field("Scale", .text)) { $0.textValue = "1:48" }
            set(field("Price", .number) {
                $0.numberOptions = NumberOptions(format: .currency, precision: 2)
            }) { $0.numberValue = 54.95 }
            set(field("Status", .optionList, role: .statusTabs) {
                $0.optionListOptions = OptionListOptions(options: ["Wishlist", "In stash", "Built"])
            }) { $0.textValue = "Built" }
            set(flag("Favourite", icon: "star")) { $0.boolValue = true }
            set(flag("Aftermarket", icon: "wrench.adjustable")) { $0.boolValue = true }
            item.notes = "Built out of the box with Eduard photo-etch. Invasion stripes hand-painted."
            for index in 0..<3 {
                if let data = TestDataGenerator.makePhotoData(index: index * 4 + 1) {
                    let photo = ItemPhoto(imageData: data, priority: index)
                    context.insert(photo)
                    photo.item = item
                }
            }
        } else {
            set(field("Title", .text)) { $0.textValue = "The Left Hand of Darkness" }
            set(field("Author", .text)) { $0.textValue = "Ursula K. Le Guin" }
            set(field("Published", .number) {
                $0.numberOptions = NumberOptions(usesGroupingSeparator: false)
            }) { $0.numberValue = 1969 }
            set(field("Publisher", .text)) { $0.textValue = "Ace" }
            set(field("Format", .optionList) {
                $0.optionListOptions = OptionListOptions(options: ["Paperback", "Hardback"])
            }) { $0.textValue = "Paperback" }
            set(field("Pages", .number)) { $0.numberValue = 304 }
            _ = field("Shelf", .text)
            set(field("Status", .optionList, role: .statusTabs) {
                $0.optionListOptions = OptionListOptions(options: ["To read", "Reading", "Read"])
            }) { $0.textValue = "Read" }
            set(flag("Signed", icon: "signature")) { $0.boolValue = true }
            _ = flag("First edition", icon: "star")
            item.notes = "Hainish cycle. The 1976 Ace reprint with the Leo and Diane Dillon cover."
        }
        item.createdDate = .now.addingTimeInterval(-86_400 * 280)
        item.modifiedDate = .now.addingTimeInterval(-86_400)
        ItemDerivedColumns.refresh(on: item, fieldValues: values, definitions: definitions)
        try? context.save()
        return (container, catalogue, item)
    }
}

private struct MacPreviewCardSampleView: View {
    let withPhotos: Bool
    let position: String?
    @State private var sample: (ModelContainer, Catalogue, CatalogueItem)?
    @State private var photoIndex = 1
    @State private var offset = CGSize.zero

    var body: some View {
        let (container, catalogue, item) = sample ?? MacPreviewCardSample.make(withPhotos: withPhotos)
        MacItemPreviewCard(
            catalogue: catalogue,
            item: item,
            photoIndex: $photoIndex,
            placement: .floating(MacFloatingPreview(
                offset: $offset, position: position, itemKeys: "↑↓", photoKeys: "←→",
                onClose: {}, onEdit: {}, onPopOut: {}
            ))
        )
        .frame(width: 520)
        .frame(maxHeight: 680)
        .background(.thickMaterial)
        .clipShape(.rect(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.22), radius: 30, y: 12)
        .padding(40)
        .frame(width: 600, height: 840)
        .background(Color(nsColor: .windowBackgroundColor))
        .modelContainer(container)
        .onAppear { if sample == nil { sample = (container, catalogue, item) } }
    }
}

#Preview("Preview card, no photos") {
    MacPreviewCardSampleView(withPhotos: false, position: nil)
}

#Preview("Preview card, photos, selection") {
    MacPreviewCardSampleView(withPhotos: true, position: "2 of 6")
}
#endif
#endif
