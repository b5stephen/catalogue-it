//
//  AddEditItemView.swift
//  catalogue-it
//
//  Created by Stephen Denekamp on 15/03/2026.
//

import SwiftUI
import SwiftData

/// The item form's keyboard fields, in the order Next and the arrow keys move through them.
enum ItemFormFocus: Hashable {
    case field(UUID)
    case notes
}

// MARK: - Add Edit Item View

struct AddEditItemView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let catalogue: Catalogue
    let existingItem: CatalogueItem?
    let duplicateSource: CatalogueItem?
    /// The tab the user was viewing; `nil` uses the status field's own default.
    let defaultStatusTab: StatusTab?

    // MARK: - Form State

    @State private var fieldDrafts: [FieldValueDraft] = []
    @State private var photoDrafts: [PhotoDraft] = []
    @State private var notes: String = ""
    @State private var previewPhotoID: UUID? = nil
    @State private var hasLoaded: Bool = false
    /// Keeps the sheet open, drafts intact, after a failed save.
    @State private var saveError: Error?
    @State private var isSaving = false
    /// The form as loaded. Unlike `baseline` it is set when duplicating too, where the save
    /// must write every pre-filled value.
    @State private var loadedPhotoDrafts: [PhotoDraft] = []
    @State private var loadedFieldDrafts: [FieldValueDraft] = []
    @State private var loadedNotes: String = ""
    /// Set only when editing — see `EditBaseline`.
    @State private var baseline: EditBaseline?
    @FocusState private var focus: ItemFormFocus?
    /// The form's bottom safe-area inset, which rises with the keyboard.
    @State private var bottomInset: CGFloat = 0
    /// Where, in global space, the form's safe area ends and the keyboard toolbar begins.
    @State private var safeAreaBottom: CGFloat = 0
    @State private var keyboardBarTop: CGFloat?

    private let notesFieldID = "notesField"

    private var photoQuality: PhotoQuality { catalogue.layoutOptions.photoQuality }

    /// Extra inset that lifts the form's visible area above the keyboard toolbar. Keyboard
    /// avoidance counts the toolbar on some OS versions and not others (iOS 27 leaves it out once
    /// the keyboard settles), so this is measured rather than fixed.
    private var keyboardBarClearance: CGFloat {
        guard focus != nil, let keyboardBarTop else { return 0 }
        return max(0, safeAreaBottom - keyboardBarTop) + 12
    }

    // MARK: - Computed

    private var isEditing: Bool { existingItem != nil }

    private var isNotesFocused: Bool { focus == .notes }

    /// Dates, toggles and option lists don't raise the keyboard, so Next and the arrows skip them.
    private var keyboardChain: [ItemFormFocus] {
        fieldDrafts
            .filter { $0.fieldType == .text || $0.fieldType == .number }
            .map { .field($0.id) }
            + [.notes]
    }

    /// A duplicate's pre-filled values and a new item's default status don't count until touched.
    private var hasChanges: Bool {
        guard hasLoaded else { return false }
        return notes != loadedNotes
            || photoDrafts != loadedPhotoDrafts
            || fieldDrafts.count != loadedFieldDrafts.count
            || !zip(fieldDrafts, loadedFieldDrafts).allSatisfy { $0.hasSameValue(as: $1) }
    }

    // Booleans always have a value, and status and flag fields start at their defaults, so none
    // of them make an item non-empty.
    private var hasNoContent: Bool {
        photoDrafts.isEmpty && fieldDrafts.allSatisfy { draft in
            guard draft.fieldDefinition.displayRole == .none else { return true }
            switch draft.fieldType {
            case .text, .optionList:
                return draft.textValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .number:
                return draft.numberValue == nil
            case .date:
                return draft.dateValue == nil
            case .boolean:
                return true
            }
        }
    }

    init(catalogue: Catalogue, item: CatalogueItem? = nil, duplicateSource: CatalogueItem? = nil, defaultStatusTab: StatusTab? = nil) {
        self.catalogue = catalogue
        self.existingItem = item
        self.duplicateSource = duplicateSource
        self.defaultStatusTab = defaultStatusTab
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    PhotoPickerView(photos: $photoDrafts, previewPhotoID: $previewPhotoID,
                                    quality: photoQuality)
                        .acceptsPhotoDrops(into: $photoDrafts, quality: photoQuality)

                    Section("Details") {
                        ForEach($fieldDrafts) { $draft in
                            FieldInputView(label: draft.fieldDefinition.name, draft: $draft, focus: $focus)
                        }
                    }
                    .submitLabel(.next)
                    .onSubmit { moveFocus(by: 1, proxy: proxy) }
                    .acceptsPhotoDrops(into: $photoDrafts, quality: photoQuality)

                    Section("Notes") {
                        TextField("Optional notes", text: $notes, axis: .vertical)
                            .lineLimit(4...8)
                            .focused($focus, equals: .notes)
                            // Form keyboard avoidance only reveals the line that had focus, so lines added by typing
                            // or pasting would sit under the keyboard. Re-anchor on every height change.
                            .onGeometryChange(for: CGFloat.self) { geometry in
                                geometry.size.height
                            } action: { _ in
                                guard isNotesFocused else { return }
                                revealNotesField(proxy, after: .milliseconds(50))
                            }
                            // Outermost, so it names the Form row; inside other modifiers scrollTo can't find it.
                            .id(notesFieldID)
                    }
                    .acceptsPhotoDrops(into: $photoDrafts, quality: photoQuality)
                }
#if os(iOS)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Color.clear.frame(height: keyboardBarClearance)
                }
                .toolbar {
                    ToolbarItemGroup(placement: .keyboard) {
                        Button("Previous Field", systemImage: "chevron.up") { moveFocus(by: -1, proxy: proxy) }
                            .disabled(focus == keyboardChain.first)
                        Button("Next Field", systemImage: "chevron.down") { moveFocus(by: 1, proxy: proxy) }
                            .disabled(focus == keyboardChain.last)
                        Spacer()
                        Button("Done") { focus = nil }
                            .onGeometryChange(for: CGFloat.self) { geometry in
                                geometry.frame(in: .global).minY
                            } action: { keyboardBarTop = $0 }
                    }
                }
#endif
                // Reveal Notes while the keyboard is still moving, so the scroll blends with it instead
                // of following as a second jump. Re-aim on every change: on iOS 27 the inset
                // overshoots and settles back, which would otherwise leave Notes under the toolbar.
                .onGeometryChange(for: [CGFloat].self) { geometry in
                    [geometry.safeAreaInsets.bottom, geometry.frame(in: .global).maxY - geometry.safeAreaInsets.bottom]
                } action: { values in
                    bottomInset = values[0]
                    safeAreaBottom = values[1]
                    if isNotesFocused { revealNotesField(proxy) }
                }
                .onChange(of: keyboardBarClearance) {
                    if isNotesFocused { revealNotesField(proxy) }
                }
                .onChange(of: isNotesFocused) { _, focused in
                    // Only once the keyboard is up: scrolling ahead of it would be a second movement.
                    guard focused, bottomInset > 200 else { return }
                    revealNotesField(proxy)
                }
            }
            .navigationTitle(isEditing ? "Edit Item" : "New Item")
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isEditing ? "Save" : "Add", systemImage: "checkmark") {
                        Task { await saveItem() }
                    }
                    .disabled(hasNoContent || isSaving)
                }
            }
            // A swipe-down or tap outside would silently drop edits.
            .interactiveDismissDisabled(hasChanges)
            .onAppear {
                guard !hasLoaded else { return }
                hasLoaded = true
                loadItemData()
                loadedPhotoDrafts = photoDrafts
                loadedFieldDrafts = fieldDrafts
                loadedNotes = notes
                if isEditing {
                    baseline = EditBaseline(fieldDrafts: fieldDrafts, photoDrafts: photoDrafts, notes: notes)
                }
            }
            .alert("Couldn't Save Item", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError?.localizedDescription ?? "")
            }
            .sheet(isPresented: Binding(
                get: { previewPhotoID != nil },
                set: { if !$0 { previewPhotoID = nil } }
            )) {
                if let id = previewPhotoID {
                    PhotoEditDetailSheet(
                        draft: bindingFor(id),
                        totalCount: photoDrafts.count,
                        position: (photoDrafts.firstIndex(where: { $0.id == id }) ?? 0) + 1,
                        onDelete: {
                            withAnimation {
                                photoDrafts.removeAll { $0.id == id }
                                for index in photoDrafts.indices { photoDrafts[index].priority = index }
                            }
                        }
                    )
                }
            }
        }
    }

    // MARK: - Helpers

    private func revealNotesField(_ proxy: ScrollViewProxy, after delay: Duration = .zero) {
        Task { @MainActor in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard isNotesFocused else { return }
            withAnimation {
                proxy.scrollTo(notesFieldID, anchor: .bottom)
            }
        }
    }

    private func moveFocus(by offset: Int, proxy: ScrollViewProxy) {
        guard let current = focus,
              let index = keyboardChain.firstIndex(of: current),
              keyboardChain.indices.contains(index + offset)
        else { return }
        let target = keyboardChain[index + offset]
        // The Form builds rows lazily, and a row that isn't built yet can't take focus.
        switch target {
        case .field(let id): proxy.scrollTo(id)
        case .notes: proxy.scrollTo(notesFieldID)
        }
        Task { @MainActor in
            await Task.yield()
            focus = target
        }
    }

    private func bindingFor(_ id: UUID) -> Binding<PhotoDraft> {
        Binding(
            get: { photoDrafts.first(where: { $0.id == id }) ?? PhotoDraft(imageData: Data(), priority: 0) },
            set: { newDraft in
                if let index = photoDrafts.firstIndex(where: { $0.id == id }) {
                    photoDrafts[index] = newDraft
                }
            }
        )
    }

    // MARK: - Load

    private func loadItemData() {
        let sortedDefs = catalogue.sortedFieldDefinitions

        if let item = existingItem {
            fieldDrafts = sortedDefs.map { FieldValueDraft(item: item, definition: $0) }

            photoDrafts = item.photos
                .sorted { $0.priority < $1.priority }
                .enumerated()
                .map { index, photo in
                    PhotoDraft(
                        imageData: photo.imageData,
                        caption: photo.caption ?? "",
                        priority: index,
                        existingPhotoID: photo.persistentModelID
                    )
                }

            notes = item.notes ?? ""
        } else if let source = duplicateSource {
            // Duplicate: saves as a new item.
            fieldDrafts = FieldValueDraft.copies(of: source, in: catalogue)
            photoDrafts = PhotoDraft.copies(of: source)
            notes = source.notes ?? ""
        } else {
            fieldDrafts = FieldValueDraft.newItemDrafts(for: catalogue, statusTab: defaultStatusTab)
        }
    }

    // MARK: - Save

    /// Evicts the in-memory cover *before* saving: the save bumps `modifiedDate`, which the list's
    /// thumbnails reload on, and they mustn't find the old image still cached.
    private func saveItem() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }

        let photosEdited = photoDrafts != loadedPhotoDrafts
        if let existingItem, photosEdited {
            await ImageCache.shared.removeImage(for: "cover_\(existingItem.persistentModelID)")
        }

        let outcome: ItemSaveService.Outcome
        do {
            outcome = try ItemSaveService.save(
                existing: existingItem,
                in: catalogue,
                notes: notes,
                fieldDrafts: fieldDrafts,
                photoDrafts: photoDrafts,
                baseline: baseline,
                context: modelContext
            )
        } catch {
            saveError = error
            return
        }

        // The cover lives in the file cache, not the model, to keep page fetches light. Written
        // after the save so a new item has its permanent identifier.
        if outcome.photosChanged {
            let itemID = outcome.item.persistentModelID
            if !photosEdited {
                // A photo removed on another device while the sheet was open: the eviction was skipped.
                await ImageCache.shared.removeImage(for: "cover_\(itemID)")
            }
            if let data = outcome.coverThumbnailData {
                ThumbnailLoader.writeThumbnailToCache(data, for: itemID)
            } else if let url = ThumbnailLoader.thumbnailCacheURL(for: itemID) {
                try? FileManager.default.removeItem(at: url)
            }
        }

        dismiss()
    }
}

// MARK: - Preview

#Preview("New Item") {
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

    let field3 = FieldDefinition(name: "Assembled", fieldType: .boolean, priority: 2)
    field3.catalogue = catalogue
    container.mainContext.insert(field3)

    return AddEditItemView(catalogue: catalogue)
        .modelContainer(container)
}
