//
//  MacItemInspector.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData
import UniformTypeIdentifiers

// MARK: - Mac Item Inspector

/// Always editable: there is no edit mode. Each field of one item commits on its own, through
/// `ItemFieldEditService`; a change across several is one bulk edit. Either is one undo step.
struct MacItemInspector: View {
    let catalogue: Catalogue
    let items: [CatalogueItem]
    /// More than `items.count` when every matching item is selected, loaded or not.
    let count: Int
    let isAllMatching: Bool
    let bulkActions: MacBulkEditActions
    let onAppendNotes: (String) -> Void
    let onAddPhotos: ([Data]) -> Void
    /// Opens the window's photo picker, which adds to whatever is selected.
    let onChoosePhotos: () -> Void
    /// Set by the preview's Edit: the single-item inspector puts the cursor in its first field,
    /// then calls `onFocusTaken`.
    var focusRequested = false
    var onFocusTaken: () -> Void = {}

    var body: some View {
        content
            .modifier(MacInspectorPanel())
            .catalogueTint(catalogue)
    }

    @ViewBuilder
    private var content: some View {
        // The workspace hides the panel while nothing is selected.
        switch count {
        case 0:
            EmptyView()
        case 1:
            if let item = items.first {
                MacSingleItemInspector(catalogue: catalogue, item: item, onChoosePhotos: onChoosePhotos,
                                       focusRequested: focusRequested, onFocusTaken: onFocusTaken)
                    .id(item.persistentModelID)
            }
        default:
            MacMultiItemInspector(
                catalogue: catalogue, items: items, count: count, isAllMatching: isAllMatching, actions: bulkActions,
                onAppendNotes: onAppendNotes, onAddPhotos: onAddPhotos, onChoosePhotos: onChoosePhotos)
        }
    }
}

// MARK: - Single Item

private struct MacSingleItemInspector: View {
    let catalogue: Catalogue
    let item: CatalogueItem
    let onChoosePhotos: () -> Void
    let focusRequested: Bool
    let onFocusTaken: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.undoManager) private var undoManager
    @State private var drafts: [UUID: FieldValueDraft] = [:]
    /// What each field held when its editing began; see `ItemFieldEditService`.
    @State private var baselines: [UUID: FieldValueDraft] = [:]
    @State private var notes = ""
    @State private var notesBaseline = ""
    @State private var isDropTargeted = false
    @State private var shownPhotoID: PersistentIdentifier?
    @State private var photoPendingRemoval: PersistentIdentifier?
    @FocusState private var focus: InspectorFocus?

    private enum InspectorFocus: Hashable {
        case field(UUID)
        case notes
    }

    /// Changes on a save here, a save elsewhere in the app, or a CloudKit merge.
    private struct ReloadKey: Equatable {
        let modifiedDate: Date
        let generation: Int
        let fieldIDs: [UUID]
    }

    private var definitions: [FieldDefinition] { catalogue.sortedFieldDefinitions }

    /// Shown as the heading rather than a row, as the cards and preview do.
    private var titleField: FieldDefinition? {
        catalogue.macTitleColumn?.field.flatMap { $0.fieldType == .text ? $0 : nil }
    }

    /// Yes/No fields, as tiles below the other fields.
    private var booleanFields: [FieldDefinition] {
        definitions.filter { $0.fieldType == .boolean && $0 != catalogue.statusField }
    }

    private var rowFields: [FieldDefinition] {
        definitions.filter { $0 != titleField && ($0.fieldType != .boolean || $0 == catalogue.statusField) }
    }

    var body: some View {
        let reloadKey = ReloadKey(
            modifiedDate: item.modifiedDate,
            generation: ThumbnailCacheState.shared.generation,
            fieldIDs: definitions.map(\.fieldID)
        )

        ScrollView {
            VStack(alignment: .leading, spacing: MacInspectorMetrics.sectionSpacing) {
                VStack(alignment: .leading, spacing: MacInspectorMetrics.titleSpacing) {
                    header
                    if !rowFields.isEmpty {
                        MacInspectorGroup {
                            ForEach(Array(rowFields.enumerated()), id: \.element.id) { index, definition in
                                if definition == catalogue.statusField {
                                    statusRow(definition, isFirst: index == 0)
                                } else {
                                    fieldRow(definition, isFirst: index == 0)
                                }
                            }
                        }
                    }
                }
                if !booleanFields.isEmpty {
                    flagTiles
                }
                TextField("Notes", text: $notes, prompt: Text("Notes"), axis: .vertical)
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .lineLimit(3...12)
                    .focused($focus, equals: .notes)
                    .padding(8)
                    .macInspectorCard()
            }
            .padding(MacInspectorMetrics.contentInset)
        }
        .safeAreaBar(edge: .bottom) {
            MacInspectorFooter { MacItemDatesLine(item: item) }
        }
        // Providers rather than `dropDestination`, to turn away a photo dragged out of an
        // inspector, which would otherwise come back as a copy.
        .onDrop(of: [.image], isTargeted: $isDropTargeted) { providers in
            guard !MacPhotoDrag.isFromInspector(providers) else { return false }
            Task {
                let images = await MacPhotoDrag.images(in: providers)
                guard !images.isEmpty else { return }
                _ = try? await ItemCreationService.appendPhotos(images, to: item, in: catalogue, context: modelContext)
            }
            return true
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .confirmationDialog("Remove this photo?", isPresented: Binding(
            get: { photoPendingRemoval != nil },
            set: { if !$0 { photoPendingRemoval = nil } }
        )) {
            Button("Remove Photo", role: .destructive) {
                guard let id = photoPendingRemoval else { return }
                arrangePhotos(sortedPhotos.map(\.persistentModelID).filter { $0 != id })
            }
        } message: {
            Text("It's removed from this item on all your devices. This can't be undone.")
        }
        .task(id: reloadKey) {
            reload()
            takeFocusRequest()
        }
        .onChange(of: focusRequested) { takeFocusRequest() }
        .onChange(of: focus) { old, _ in
            switch old {
            case .field(let id): commit(id)
            case .notes: commitNotes()
            case nil: break
            }
        }
        .onDisappear {
            if case .field(let id) = focus { commit(id) }
            if focus == .notes { commitNotes() }
        }
    }

    // MARK: Header

    private var sortedPhotos: [ItemPhoto] {
        item.photos.sorted { $0.priority < $1.priority }
    }

    /// The photo large, then a filmstrip to pick, reorder and add photos, then the name as
    /// the heading.
    @ViewBuilder
    private var header: some View {
        let photos = sortedPhotos
        VStack(alignment: .leading, spacing: 8) {
            if photos.isEmpty {
                MacAddPhotosArea(action: onChoosePhotos)
            } else {
                let index = photos.firstIndex { $0.persistentModelID == shownPhotoID } ?? 0
                let shown = photos[index]
                MacInspectorHero(photo: shown)
                    .macOpensPhotoWindow(item: item, index: index)
                    .onDrag { dragProvider(for: shown, at: index, of: photos.count) }
                    .contextMenu { photoMenu(shown, at: index, in: photos) }
                filmstrip(photos, shown: index)
            }
            titleView
        }
    }

    private func filmstrip(_ photos: [ItemPhoto], shown: Int) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(Array(photos.enumerated()), id: \.element.id) { offset, photo in
                    let id = photo.persistentModelID
                    Button { shownPhotoID = id } label: {
                        MacInspectorThumb(photo: photo, isSelected: offset == shown)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { photoMenu(photo, at: offset, in: photos) }
                    .onDrag { dragProvider(for: photo, at: offset, of: photos.count) }
                    .onDrop(of: [.cataloguePhoto], isTargeted: nil) { providers in
                        Task {
                            guard let moved = await MacPhotoDrag.photoID(in: providers) else { return }
                            movePhoto(moved, to: id)
                        }
                        return true
                    }
                }
                Button(action: onChoosePhotos) {
                    Image(systemName: "plus")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 36)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        )
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Add Photos… (⌥⌘P)")
                .accessibilityLabel("Add Photos")
            }
        }
        .scrollIndicators(.never)
    }

    @ViewBuilder
    private func photoMenu(_ photo: ItemPhoto, at index: Int, in photos: [ItemPhoto]) -> some View {
        let id = photo.persistentModelID
        Button("Make Cover Photo", systemImage: "photo") {
            arrangePhotos([id] + photos.map(\.persistentModelID).filter { $0 != id })
        }
        .disabled(index == 0)
        Button("Add Photos…", systemImage: "photo.badge.plus", action: onChoosePhotos)
        Divider()
        Button("Remove Photo…", systemImage: "trash", role: .destructive) { photoPendingRemoval = id }
    }

    private func dragProvider(for photo: ItemPhoto, at index: Int, of count: Int) -> NSItemProvider {
        let title = titleField.map { item.displayValue(for: $0) } ?? ""
        let base = title.isEmpty ? String(localized: "Photo") : title
        return MacPhotoDrag.provider(
            imageData: photo.imageData,
            photoID: photo.persistentModelID,
            fileName: count > 1 ? "\(base) \(index + 1)" : base
        )
    }

    /// Takes the place of `target`, as a drop in the filmstrip reads.
    private func movePhoto(_ moved: PersistentIdentifier, to target: PersistentIdentifier) {
        var order = sortedPhotos.map(\.persistentModelID)
        guard moved != target, let from = order.firstIndex(of: moved), let to = order.firstIndex(of: target) else { return }
        order.remove(at: from)
        order.insert(moved, at: to)
        arrangePhotos(order)
    }

    private func arrangePhotos(_ order: [PersistentIdentifier]) {
        Task {
            _ = try? await ItemCreationService.arrangePhotos(order, of: item, in: catalogue, context: modelContext)
        }
    }

    @ViewBuilder
    private var titleView: some View {
        if let titleField, drafts[titleField.fieldID] != nil {
            let id = titleField.fieldID
            TextField(titleField.name, text: Binding(
                get: { drafts[id]?.textValue ?? "" },
                set: { drafts[id]?.textValue = $0 }
            ), prompt: Text(titleField.name), axis: .vertical)
            .labelsHidden()
            .textFieldStyle(.plain)
            .font(.title3.weight(.semibold))
            .lineLimit(1...3)
            .focused($focus, equals: .field(id))
            .onSubmit { commit(id) }
            .padding(.horizontal, 2)
        }
    }

    // MARK: Fields

    @ViewBuilder
    private func fieldRow(_ definition: FieldDefinition, isFirst: Bool) -> some View {
        let id = definition.fieldID
        if drafts[id] != nil {
            let binding = Binding<FieldValueDraft> {
                drafts[id] ?? FieldValueDraft(item: item, definition: definition)
            } set: { newValue in
                drafts[id] = newValue
                // Text commits when the field loses focus or on Return; the rest at once. A number
                // field only hands its value over on those same two events.
                if definition.fieldType != .text { commit(id) }
            }
            MacInspectorRow(label: definition.name, isFirst: isFirst) {
                FieldInputView(label: definition.name, draft: binding)
                    .macInspectorValueStyle()
                    .focused($focus, equals: .field(id))
                    .onSubmit { commit(id) }
            }
        }
    }

    /// A segmented control while the options fit across the inspector; a menu past that.
    @ViewBuilder
    private func statusRow(_ definition: FieldDefinition, isFirst: Bool) -> some View {
        let id = definition.fieldID
        let options = definition.optionListOptions?.options ?? []
        if definition.fieldType == .optionList, (2...3).contains(options.count), drafts[id] != nil {
            MacInspectorRow(label: definition.name, isFirst: isFirst) {
                MacSegmentedControl(
                    segments: options.map { MacSegment(value: $0, label: $0) },
                    selection: Binding(
                        get: { drafts[id]?.textValue ?? "" },
                        set: { newValue in
                            drafts[id]?.textValue = newValue
                            commit(id)
                        }
                    ),
                    fillsWidth: true
                )
                .accessibilityLabel(definition.name)
            }
        } else {
            fieldRow(definition, isFirst: isFirst)
        }
    }

    /// Two to a row; a tile lights in the flag's colour when on.
    private var flagTiles: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
            ForEach(booleanFields) { definition in
                let id = definition.fieldID
                MacFlagTile(definition: definition, isOn: drafts[id]?.boolValue ?? false) {
                    drafts[id]?.boolValue.toggle()
                    commit(id)
                }
            }
        }
    }

    private func commit(_ id: UUID) {
        guard let draft = drafts[id], let baseline = baselines[id] else { return }
        do {
            if try ItemFieldEditService.commit(
                draft, over: baseline, to: item, in: catalogue,
                context: modelContext, undoManager: undoManager
            ) {
                baselines[id] = draft
            }
        } catch {
            // The save failed, so the stored value stands; show it again.
            modelContext.rollback()
            reload()
        }
    }

    private func commitNotes() {
        guard notes != notesBaseline else { return }
        let previous = notesBaseline
        let itemID = item.persistentModelID
        let context = modelContext
        let wrote = (try? context.withUndoRegistrationSuspended {
            try ItemSaveService.updateNotes(notes, on: item, context: context)
        }) ?? false
        notesBaseline = notes
        guard wrote, let undoManager else { return }
        let current = notes
        undoManager.registerUndo(withTarget: context) { context in
            MainActor.assumeIsolated {
                guard let item = context.model(for: itemID) as? CatalogueItem, !item.isDeleted else { return }
                _ = try? context.withUndoRegistrationSuspended {
                    try ItemSaveService.updateNotes(previous, on: item, context: context)
                }
                undoManager.registerUndo(withTarget: context) { context in
                    MainActor.assumeIsolated {
                        guard let item = context.model(for: itemID) as? CatalogueItem, !item.isDeleted else { return }
                        _ = try? context.withUndoRegistrationSuspended {
                            try ItemSaveService.updateNotes(current, on: item, context: context)
                        }
                    }
                }
            }
        }
        undoManager.setActionName(String(localized: "Edit Notes"))
    }

    /// The field being typed in keeps its text; only its baseline moves.
    /// Waits for the drafts, which the fields need before they can take focus.
    private func takeFocusRequest() {
        guard focusRequested, !drafts.isEmpty else { return }
        onFocusTaken()
        let first = titleField ?? rowFields.first { $0 != catalogue.statusField }
        focus = first.map { .field($0.fieldID) } ?? .notes
    }

    private func reload() {
        for definition in definitions {
            let fresh = FieldValueDraft(item: item, definition: definition)
            baselines[definition.fieldID] = fresh
            if focus != .field(definition.fieldID) || drafts[definition.fieldID] == nil {
                drafts[definition.fieldID] = fresh
            }
        }
        let storedNotes = item.notes ?? ""
        notesBaseline = storedNotes
        if focus != .notes { notes = storedNotes }
    }
}

// MARK: - Photos

/// A photo that doesn't fill the frame sits on a blurred copy of itself rather than bars.
private struct MacInspectorHero: View {
    let photo: ItemPhoto
    /// The 300px thumbnail is soft at this size on a Retina screen; a sharper copy replaces it.
    @State private var sharp: (id: PersistentIdentifier, image: Image)?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: MacInspectorMetrics.innerRadius, style: .continuous)
        let image = sharp?.id == photo.persistentModelID
            ? sharp?.image : (photo.thumbnailData ?? photo.imageData).asImage()
        // Overlays on a fixed frame: in a ZStack the fill layer's overflow would size the stack,
        // and the fitted photo would then be cropped to it.
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 180)
            .overlay {
                if let image {
                    MacPhotoBackdrop(image: image)
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .overlay {
                image?.resizable().scaledToFit()
            }
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5))
        .accessibilityLabel(photo.caption ?? String(localized: "Photo"))
        .task(id: photo.persistentModelID) {
            let id = photo.persistentModelID
            let data = photo.imageData
            let decoded = await Task.detached(priority: .userInitiated) {
                makeDisplayImage(from: data, maxPixelSize: 1000)
            }.value
            guard let decoded, !Task.isCancelled else { return }
            sharp = (id, Image(nsImage: NSImage(cgImage: decoded, size: .zero)))
        }
    }
}

/// Shown in place of the photo while the item has none.
private struct MacAddPhotosArea: View {
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: MacInspectorMetrics.innerRadius, style: .continuous)
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: "photo.badge.plus")
                    .font(.title2)
                    .padding(.bottom, 2)
                Text("Add Photos")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                Text("or drop them here")
                    .font(.caption)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 128)
            .background(.tint.opacity(0.06), in: shape)
            .overlay(shape.strokeBorder(.tint.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help("Add Photos… (⌥⌘P)")
    }
}

private struct MacInspectorThumb: View {
    let photo: ItemPhoto
    let isSelected: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Group {
            if let image = (photo.thumbnailData ?? photo.imageData).asImage() {
                image.resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .frame(width: 44, height: 36)
        .clipShape(shape)
        .overlay(shape.strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.1)),
                                    lineWidth: isSelected ? 2 : 0.5))
        .accessibilityLabel(photo.caption ?? String(localized: "Photo"))
    }
}

// MARK: - Flag Tile

struct MacFlagTile: View {
    let definition: FieldDefinition
    let isOn: Bool
    /// Some of several items have it: a dash, and turning it on sets it for all.
    var isMixed = false
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let accent = definition.flagColor.map(AnyShapeStyle.init) ?? AnyShapeStyle(.tint)
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isMixed ? "minus.circle" : definition.flagIconName ?? "checkmark.circle")
                    .symbolVariant(isOn ? .fill : .none)
                    .foregroundStyle(isOn ? accent : AnyShapeStyle(.secondary))
                Text(definition.name)
                    .lineLimit(1)
                    .foregroundStyle(isOn ? .primary : .secondary)
                Spacer(minLength: 0)
            }
            .font(.callout)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(isOn ? AnyShapeStyle(.tint.opacity(0.14)) : AnyShapeStyle(.clear), in: shape)
            .overlay(shape.strokeBorder(isOn ? AnyShapeStyle(.tint.opacity(0.4)) : AnyShapeStyle(.separator), lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(definition.name)
        .accessibilityValue(isMixed ? String(localized: "Mixed") : isOn ? String(localized: "On") : String(localized: "Off"))
        .accessibilityAddTraits(.isToggle)
    }
}
// MARK: - Layout

enum MacInspectorMetrics {
    /// Between the panel's edge and everything in it, on every side.
    static let contentInset: CGFloat = 12
    /// Between the photo, cards, flag tiles and notes.
    static let sectionSpacing: CGFloat = 8
    /// Tighter, so the name reads as the heading of the fields below it.
    static let titleSpacing: CGFloat = 4
    static let panelRadius = AppConstants.CornerRadius.card
    /// Concentric with the panel (see the `card-design` skill).
    static let innerRadius = panelRadius - contentInset
}

extension View {
    /// A card on the panel, for a group of rows or the notes. Opaque: the glass showing
    /// through a translucent fill turns it grey.
    func macInspectorCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: MacInspectorMetrics.innerRadius, style: .continuous)
        return background(Color(nsColor: .textBackgroundColor), in: shape)
            .overlay(shape.strokeBorder(.separator, lineWidth: 0.5))
    }

    /// Controls sit borderless in the card, so values read as text that can be edited in place.
    /// Values sit against the card's trailing edge, across from their labels.
    func macInspectorValueStyle() -> some View {
        labelsHidden()
            .textFieldStyle(.plain)
            .buttonStyle(.borderless)
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// Rows of `MacInspectorRow` on one card. A grid, so every value starts at the same edge: the
/// label column is as wide as the longest label.
struct MacInspectorGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 0) {
            content
        }
        .padding(.horizontal, 12)
        .macInspectorCard()
    }
}

struct MacInspectorRow<Value: View>: View {
    let label: String
    let isFirst: Bool
    @ViewBuilder let value: Value

    var body: some View {
        if !isFirst {
            Divider().gridCellUnsizedAxes(.horizontal)
        }
        GridRow {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                // No flexible frame: the grid would hand a flexible label column spare width.
                .help(label)
            value
                .frame(minHeight: 34)
        }
    }
}

/// Pinned to the panel's foot.
struct MacInspectorFooter<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            content
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
    }
}

// MARK: - Panel

/// The inspector floats as a rounded panel over the catalogue's wash, as the sidebar does,
/// rather than filling its column edge to edge.
private struct MacInspectorPanel: ViewModifier {
    private static let inset: CGFloat = 8

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: MacInspectorMetrics.panelRadius, style: .continuous)
        content
            .clipShape(shape)
            // The glass is a layer behind the content, not applied to it: content inside a glass
            // effect is drawn vibrant, which lightens every label and value. The fill, rather than
            // a glass tint (which still renders mid-grey over rows), keeps it as light as the page.
            .background {
                shape.fill(Color(nsColor: .textBackgroundColor).opacity(0.85))
                    .background { Color.clear.glassEffect(.regular, in: shape) }
            }
            .padding(Self.inset)
    }
}

// MARK: - Dates Line

/// One quiet line: when the item was added, and when it last changed if it has since.
struct MacItemDatesLine: View {
    let item: CatalogueItem

    var body: some View {
        let added = item.createdDate.formatted(date: .abbreviated, time: .omitted)
        let edited = item.modifiedDate.formatted(.relative(presentation: .named))
        let full = Date.FormatStyle(date: .abbreviated, time: .shortened)
        Group {
            if item.modifiedDate.timeIntervalSince(item.createdDate) < 60 {
                Text("Added \(added)")
            } else {
                Text("Added \(added) · edited \(edited)")
            }
        }
        .help("Added \(item.createdDate.formatted(full)), last edited \(item.modifiedDate.formatted(full))")
    }
}
#endif
