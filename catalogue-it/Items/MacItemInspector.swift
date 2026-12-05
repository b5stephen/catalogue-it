//
//  MacItemInspector.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData

// MARK: - Mac Item Inspector

/// Always editable: there is no edit mode. Each field commits on its own, through
/// `ItemFieldEditService`, so every commit is one undo step.
struct MacItemInspector: View {
    let catalogue: Catalogue
    let items: [CatalogueItem]

    var body: some View {
        switch items.count {
        case 0:
            ContentUnavailableView(
                "No Selection",
                systemImage: "sidebar.trailing",
                description: Text("Select an item to see and edit its details.")
            )
        case 1:
            if let item = items.first {
                MacSingleItemInspector(catalogue: catalogue, item: item)
                    .id(item.persistentModelID)
            }
        default:
            ContentUnavailableView(
                "\(items.count) Items Selected",
                systemImage: "square.stack.3d.up",
                description: Text("Editing several items at once is coming soon.")
            )
        }
    }
}

// MARK: - Single Item

private struct MacSingleItemInspector: View {
    let catalogue: Catalogue
    let item: CatalogueItem

    @Environment(\.modelContext) private var modelContext
    @Environment(\.undoManager) private var undoManager
    @State private var drafts: [UUID: FieldValueDraft] = [:]
    /// What each field held when its editing began; see `ItemFieldEditService`.
    @State private var baselines: [UUID: FieldValueDraft] = [:]
    @State private var notes = ""
    @State private var notesBaseline = ""
    @State private var isDropTargeted = false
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

    var body: some View {
        let reloadKey = ReloadKey(
            modifiedDate: item.modifiedDate,
            generation: ThumbnailCacheState.shared.generation,
            fieldIDs: definitions.map(\.fieldID)
        )

        Form {
            header

            Section {
                ForEach(definitions) { definition in
                    fieldRow(definition)
                }
            }

            Section("Notes") {
                TextField("Notes", text: $notes, prompt: Text("Add notes"), axis: .vertical)
                    .labelsHidden()
                    .lineLimit(3...12)
                    .focused($focus, equals: .notes)
            }

            Section {
                LabeledContent("Added", value: item.createdDate, format: .dateTime.day().month().year().hour().minute())
                LabeledContent("Modified", value: item.modifiedDate, format: .dateTime.day().month().year().hour().minute())
            }
            .foregroundStyle(.secondary)
            .font(.callout)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .dropDestination(for: ImportedPhoto.self) { photos, _ in
            let images = photos.map(\.data)
            Task {
                _ = try? await ItemCreationService.appendPhotos(images, to: item, in: catalogue, context: modelContext)
            }
            return !images.isEmpty
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .task(id: reloadKey) { reload() }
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

    @ViewBuilder
    private var header: some View {
        let photos = item.photos.sorted { $0.priority < $1.priority }
        if photos.isEmpty {
            Section {
                Label("Drop photos here", systemImage: "photo.badge.plus")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 56)
            }
        } else {
            Section {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(photos) { photo in
                            MacInspectorPhoto(photo: photo)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }

    // MARK: Fields

    @ViewBuilder
    private func fieldRow(_ definition: FieldDefinition) -> some View {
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
            FieldInputView(label: definition.name, draft: binding)
                .focused($focus, equals: .field(id))
                .onSubmit { commit(id) }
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

// MARK: - Photo

private struct MacInspectorPhoto: View {
    let photo: ItemPhoto

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Group {
            if let image = (photo.thumbnailData ?? photo.imageData).asImage() {
                image.resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .frame(width: 96, height: 96)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
        .accessibilityLabel(photo.caption ?? String(localized: "Photo"))
    }
}
#endif
