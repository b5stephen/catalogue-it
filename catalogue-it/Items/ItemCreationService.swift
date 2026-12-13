//
//  ItemCreationService.swift
//  catalogue-it
//

import Foundation
import SwiftData

// MARK: - New Item Drafts

extension FieldValueDraft {
    /// Option-list and Yes/No defaults, then the status of the tab being viewed: adding while
    /// filtered to "Wishlist" makes a wishlist item.
    static func newItemDrafts(for catalogue: Catalogue, statusTab: StatusTab?) -> [FieldValueDraft] {
        var drafts = catalogue.sortedFieldDefinitions.map { definition in
            var draft = FieldValueDraft(fieldDefinition: definition, fieldType: definition.fieldType)
            switch definition.fieldType {
            case .optionList:
                if let options = definition.optionListOptions,
                   let value = options.defaultValue,
                   options.options.contains(value) {
                    draft.textValue = value
                }
            case .boolean:
                draft.boolValue = definition.booleanOptions?.defaultValue ?? false
            case .text, .number, .date:
                break
            }
            return draft
        }

        guard let statusField = catalogue.statusField,
              let index = drafts.firstIndex(where: { $0.fieldID == statusField.fieldID })
        else { return drafts }
        let tab: StatusTab? = if let statusTab, statusTab != .all { statusTab } else { catalogue.defaultStatusTabForNewItems }
        switch tab {
        case .option(let value) where statusField.fieldType == .optionList:
            drafts[index].textValue = value
        case .boolTrue where statusField.fieldType == .boolean:
            drafts[index].boolValue = true
        case .boolFalse where statusField.fieldType == .boolean:
            drafts[index].boolValue = false
        default:
            break
        }
        return drafts
    }

    /// `source`'s values carried into another catalogue's fields, matched by name. A field with
    /// no match of the same type, or an option the target doesn't offer, keeps the new-item default.
    static func copies(of source: CatalogueItem, from origin: Catalogue, into target: Catalogue) -> [FieldValueDraft] {
        var byName: [String: FieldDefinition] = [:]
        for definition in origin.sortedFieldDefinitions {
            let key = definition.name.trimmingCharacters(in: .whitespaces).lowercased()
            if byName[key] == nil { byName[key] = definition }
        }
        return newItemDrafts(for: target, statusTab: nil).map { draft in
            let key = draft.fieldDefinition.name.trimmingCharacters(in: .whitespaces).lowercased()
            guard let match = byName[key], match.fieldType == draft.fieldType else { return draft }
            var copy = FieldValueDraft(item: source, definition: match)
            copy = FieldValueDraft(fieldDefinition: draft.fieldDefinition, fieldType: draft.fieldType, copying: copy)
            guard draft.fieldType == .optionList, !copy.textValue.isEmpty else { return copy }
            let options = draft.fieldDefinition.optionListOptions?.options ?? []
            guard let option = options.first(where: {
                $0.compare(copy.textValue, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) else { return draft }
            copy.textValue = option
            return copy
        }
    }

    /// The same values under another definition of the same type.
    private init(fieldDefinition: FieldDefinition, fieldType: FieldType, copying other: FieldValueDraft) {
        self.init(fieldDefinition: fieldDefinition, fieldType: fieldType)
        textValue = other.textValue
        numberValue = other.numberValue
        dateValue = other.dateValue
        boolValue = other.boolValue
    }

    /// `source`'s values, for a duplicate.
    static func copies(of source: CatalogueItem, in catalogue: Catalogue) -> [FieldValueDraft] {
        catalogue.sortedFieldDefinitions.map { FieldValueDraft(item: source, definition: $0) }
    }
}

extension PhotoDraft {
    /// New records: a duplicate's photos must not share the source's identities.
    static func copies(of source: CatalogueItem) -> [PhotoDraft] {
        source.photos
            .sorted { $0.priority < $1.priority }
            .enumerated()
            .map { index, photo in PhotoDraft(imageData: photo.imageData, caption: photo.caption ?? "", priority: index) }
    }
}

// MARK: - Item Creation Service

/// Making items without the edit sheet: duplicates, one item per dropped photo, photos added to
/// an item. Everything goes through `ItemSaveService`, so the sync rules hold.
///
/// Creation is undone by moving the new items to Recently Deleted, not by SwiftData's own undo,
/// which is suspended: native undo of a saved insert is a delete, and those lose data.
@MainActor
enum ItemCreationService {

    /// The copies, in `sources` order.
    static func duplicate(
        _ sources: [CatalogueItem],
        in catalogue: Catalogue,
        context: ModelContext,
        undoManager: UndoManager?,
        now: Date = .now
    ) throws -> [CatalogueItem] {
        let outcomes = try context.withUndoRegistrationSuspended {
            try sources.map { source in
                try ItemSaveService.save(
                    existing: nil,
                    in: catalogue,
                    notes: source.notes ?? "",
                    fieldDrafts: FieldValueDraft.copies(of: source, in: catalogue),
                    photoDrafts: PhotoDraft.copies(of: source),
                    context: context,
                    now: now
                )
            }
        }
        cacheCovers(of: outcomes)
        let items = outcomes.map(\.item)
        registerUndo(creating: items, named: String(localized: "Duplicate"), context: context, undoManager: undoManager)
        return items
    }

    /// New items in `target` with each source's values (matched by field name), notes and photos.
    /// The sources stay where they are.
    static func copy(
        _ sources: [CatalogueItem],
        to target: Catalogue,
        context: ModelContext,
        undoManager: UndoManager?,
        now: Date = .now
    ) throws -> [CatalogueItem] {
        let outcomes = try context.withUndoRegistrationSuspended {
            try sources.compactMap { source -> ItemSaveService.Outcome? in
                guard let origin = source.catalogue else { return nil }
                return try ItemSaveService.save(
                    existing: nil,
                    in: target,
                    notes: source.notes ?? "",
                    fieldDrafts: FieldValueDraft.copies(of: source, from: origin, into: target),
                    photoDrafts: PhotoDraft.copies(of: source),
                    context: context,
                    now: now
                )
            }
        }
        cacheCovers(of: outcomes)
        let items = outcomes.map(\.item)
        registerUndo(creating: items, named: String(localized: "Copy to \(target.name)"), context: context, undoManager: undoManager)
        return items
    }

    /// One item per image, each with it as the cover. Data that isn't an image is skipped.
    static func createItems(
        fromPhotos images: [Data],
        in catalogue: Catalogue,
        statusTab: StatusTab?,
        context: ModelContext,
        undoManager: UndoManager?,
        now: Date = .now
    ) async throws -> [CatalogueItem] {
        let encoded = await PhotoEncoder.encode(images, quality: catalogue.layoutOptions.photoQuality)
        let outcomes = try context.withUndoRegistrationSuspended {
            try encoded.map { photo -> ItemSaveService.Outcome in
                var photos: [PhotoDraft] = []
                photos.append(encoded: [photo])
                return try ItemSaveService.save(
                    existing: nil,
                    in: catalogue,
                    notes: "",
                    fieldDrafts: FieldValueDraft.newItemDrafts(for: catalogue, statusTab: statusTab),
                    photoDrafts: photos,
                    context: context,
                    now: now
                )
            }
        }
        cacheCovers(of: outcomes)
        let items = outcomes.map(\.item)
        let name = items.count == 1 ? String(localized: "New Item") : String(localized: "New Items")
        registerUndo(creating: items, named: name, context: context, undoManager: undoManager)
        return items
    }

    /// One item from typed drafts, as the Mac entry row makes them.
    static func createItem(
        fieldDrafts: [FieldValueDraft],
        in catalogue: Catalogue,
        context: ModelContext,
        undoManager: UndoManager?,
        now: Date = .now
    ) throws -> CatalogueItem {
        let outcome = try context.withUndoRegistrationSuspended {
            try ItemSaveService.save(
                existing: nil, in: catalogue, notes: "",
                fieldDrafts: fieldDrafts, photoDrafts: [],
                context: context, now: now
            )
        }
        registerUndo(creating: [outcome.item], named: String(localized: "New Item"), context: context, undoManager: undoManager)
        return outcome.item
    }

    /// Appended after the item's own photos. The rest of the item is passed as its own baseline,
    /// so nothing but the photos is written. Not undoable: removing a photo is a hard delete.
    @discardableResult
    static func appendPhotos(
        _ images: [Data],
        to item: CatalogueItem,
        in catalogue: Catalogue,
        context: ModelContext,
        now: Date = .now
    ) async throws -> Bool {
        // Before reading the item: encoding suspends, and the item may change meanwhile.
        let encoded = await PhotoEncoder.encode(images, quality: catalogue.layoutOptions.photoQuality)
        guard !encoded.isEmpty, item.deletedDate == nil else { return false }
        let fields = catalogue.sortedFieldDefinitions.map { FieldValueDraft(item: item, definition: $0) }
        let stored = item.photos
            .sorted { $0.priority < $1.priority }
            .enumerated()
            .map { index, photo in
                PhotoDraft(imageData: photo.imageData, caption: photo.caption ?? "", priority: index,
                           existingPhotoID: photo.persistentModelID)
            }
        var photos = stored
        photos.append(encoded: encoded)

        let notes = item.notes ?? ""
        let hadCover = !stored.isEmpty
        let itemID = item.persistentModelID
        if !hadCover { await ImageCache.shared.removeImage(for: "cover_\(itemID)") }
        let outcome = try context.withUndoRegistrationSuspended {
            try ItemSaveService.save(
                existing: item, in: catalogue, notes: notes,
                fieldDrafts: fields, photoDrafts: photos,
                baseline: EditBaseline(fieldDrafts: fields, photoDrafts: stored, notes: notes),
                context: context, now: now
            )
        }
        if !hadCover { cacheCovers(of: [outcome]) }
        return outcome.photosChanged
    }

    /// Keeps the photos named in `order`, in that order; any other photo of the item is
    /// deleted. Not undoable, as removing a photo is a hard delete.
    @discardableResult
    static func arrangePhotos(
        _ order: [PersistentIdentifier],
        of item: CatalogueItem,
        in catalogue: Catalogue,
        context: ModelContext,
        now: Date = .now
    ) async throws -> Bool {
        let fields = catalogue.sortedFieldDefinitions.map { FieldValueDraft(item: item, definition: $0) }
        let stored = item.photos
            .sorted { $0.priority < $1.priority }
            .enumerated()
            .map { index, photo in
                PhotoDraft(imageData: photo.imageData, caption: photo.caption ?? "", priority: index,
                           existingPhotoID: photo.persistentModelID)
            }
        let storedByID = Dictionary(stored.compactMap { draft in draft.existingPhotoID.map { ($0, draft) } },
                                    uniquingKeysWith: { first, _ in first })
        let photos = order.compactMap { storedByID[$0] }.enumerated().map { index, draft in
            var draft = draft
            draft.priority = index
            return draft
        }
        guard photos.map(\.existingPhotoID) != stored.map(\.existingPhotoID) else { return false }

        // Evicted before the save, whose `modifiedDate` bump makes thumbnails reload.
        let itemID = item.persistentModelID
        let coverChanged = photos.first?.existingPhotoID != stored.first?.existingPhotoID
        if coverChanged { await ImageCache.shared.removeImage(for: "cover_\(itemID)") }
        let notes = item.notes ?? ""
        let outcome = try context.withUndoRegistrationSuspended {
            try ItemSaveService.save(
                existing: item, in: catalogue, notes: notes,
                fieldDrafts: fields, photoDrafts: photos,
                baseline: EditBaseline(fieldDrafts: fields, photoDrafts: stored, notes: notes),
                context: context, now: now
            )
        }
        if coverChanged, outcome.photosChanged {
            if let data = outcome.coverThumbnailData {
                ThumbnailLoader.writeThumbnailToCache(data, for: itemID)
            } else if let url = ThumbnailLoader.thumbnailCacheURL(for: itemID) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        return outcome.photosChanged
    }

    // MARK: Covers

    /// The cover lives in the file cache, not the model; written once the item has its
    /// permanent identifier.
    private static func cacheCovers(of outcomes: [ItemSaveService.Outcome]) {
        for outcome in outcomes where outcome.photosChanged {
            if let data = outcome.coverThumbnailData {
                ThumbnailLoader.writeThumbnailToCache(data, for: outcome.item.persistentModelID)
            }
        }
    }

    // MARK: Undo

    /// Undo moves the items to Recently Deleted; redo brings them back.
    static func registerUndo(
        creating items: [CatalogueItem],
        named name: String,
        context: ModelContext,
        undoManager: UndoManager?
    ) {
        guard let undoManager, !items.isEmpty else { return }
        let ids = items.map(\.persistentModelID)
        registerTrash(ids, deleting: true, named: name, context: context, undoManager: undoManager)
    }

    private static func registerTrash(
        _ ids: [PersistentIdentifier],
        deleting: Bool,
        named name: String,
        context: ModelContext,
        undoManager: UndoManager
    ) {
        undoManager.registerUndo(withTarget: context) { context in
            MainActor.assumeIsolated {
                setDeletedDate(deleting ? .now : nil, for: ids, context: context)
                registerTrash(ids, deleting: !deleting, named: name, context: context, undoManager: undoManager)
            }
        }
        undoManager.setActionName(name)
    }

    private static func setDeletedDate(_ date: Date?, for ids: [PersistentIdentifier], context: ModelContext) {
        do {
            try context.withUndoRegistrationSuspended {
                let items = try context.fetch(FetchDescriptor<CatalogueItem>(
                    predicate: #Predicate { ids.contains($0.persistentModelID) }))
                for item in items where item.deletedDate != date { item.deletedDate = date }
                try context.save()
            }
        } catch {
            context.rollback()
        }
    }
}
