//
//  ItemFieldEditService.swift
//  catalogue-it
//

import Foundation
import SwiftData

// MARK: - Field Value Draft from Item

extension FieldValueDraft {
    /// The item's stored value, as an editor holds it.
    init(item: CatalogueItem, definition: FieldDefinition) {
        self.init(fieldDefinition: definition, fieldType: definition.fieldType)
        guard let value = item.value(for: definition) else { return }
        switch definition.fieldType {
        case .text, .optionList: textValue = value.textValue ?? ""
        case .number: numberValue = value.numberValue
        case .date: dateValue = value.dateValue
        case .boolean: boolValue = value.boolValue ?? false
        }
    }
}

// MARK: - Item Field Edit Service

/// Writes one field of one item, for editors that commit field by field (the Mac inspector)
/// rather than a whole sheet at once. The same rules as `ItemSaveService`:
/// - The draft is compared with `baseline`, the value when editing began; equal means
///   untouched, so a value merged in meanwhile is not written over.
/// - The value is updated in place, found the way every reader finds it
///   (`SortKeyEncoder.preferredValue`), and derived columns refresh through
///   `ItemDerivedColumns`, compare-before-assign.
/// - `modifiedDate` moves only when something was written.
///
/// Each commit is one undo step on the window's manager, registered by hand: SwiftData's own
/// undo is suspended for the write, since it would also record the derived columns.
@MainActor
enum ItemFieldEditService {

    /// Returns whether it wrote.
    @discardableResult
    static func commit(
        _ draft: FieldValueDraft,
        over baseline: FieldValueDraft,
        to item: CatalogueItem,
        in catalogue: Catalogue,
        context: ModelContext,
        undoManager: UndoManager?,
        now: Date = .now
    ) throws -> Bool {
        guard !draft.hasSameValue(as: baseline) else { return false }
        let wrote = try context.withUndoRegistrationSuspended {
            try write(draft, to: item, in: catalogue, context: context, now: now)
        }
        guard wrote, let undoManager else { return wrote }

        let itemID = item.persistentModelID
        let fieldName = draft.fieldDefinition.name
        // Undo writes the baseline back over the draft; that commit registers the redo.
        undoManager.registerUndo(withTarget: context) { context in
            MainActor.assumeIsolated {
                guard let item = context.model(for: itemID) as? CatalogueItem,
                      !item.isDeleted,
                      let catalogue = item.catalogue else { return }
                do {
                    try commit(baseline, over: draft, to: item, in: catalogue, context: context, undoManager: undoManager)
                } catch {
                    // The save failed: drop the half-applied write rather than leave it pending.
                    context.rollback()
                }
            }
        }
        undoManager.setActionName(String(localized: "Edit \(fieldName)"))
        return true
    }

    private static func write(
        _ draft: FieldValueDraft,
        to item: CatalogueItem,
        in catalogue: Catalogue,
        context: ModelContext,
        now: Date
    ) throws -> Bool {
        let definitions = catalogue.sortedFieldDefinitions
        // The catalogue's own instance: the draft's may be stale if the field changed elsewhere.
        guard let definition = definitions.first(where: { $0.fieldID == draft.fieldID }) else { return false }

        // Fetched, not read off the relationship — see ItemSaveService.
        let itemID = item.persistentModelID
        var stored = try context.fetch(FetchDescriptor<FieldValue>(
            predicate: #Predicate { $0.item?.persistentModelID == itemID }
        ))

        var changed = false
        let value: FieldValue
        if let existing = SortKeyEncoder.preferredValue(forFieldID: draft.fieldID, among: stored) {
            value = existing
            if value.fieldType != draft.fieldType {
                value.fieldType = draft.fieldType
                value.textValue = nil
                value.numberValue = nil
                value.dateValue = nil
                value.boolValue = nil
                changed = true
            }
        } else {
            // Insert before relating: the custom-sort count filters on this FK.
            value = FieldValue(fieldDefinition: nil, fieldType: draft.fieldType)
            context.insert(value)
            value.fieldDefinition = definition
            value.item = item
            stored.append(value)
        }
        if ItemSaveService.apply(draft, to: value) { changed = true }
        guard changed else { return false }

        let perDefinition = definitions.compactMap {
            SortKeyEncoder.preferredValue(forFieldID: $0.fieldID, among: stored)
        }
        ItemDerivedColumns.refresh(on: item, fieldValues: perDefinition, definitions: definitions)
        item.modifiedDate = now
        try context.save()
        return true
    }
}
