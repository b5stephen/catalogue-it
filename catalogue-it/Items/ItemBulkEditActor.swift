//
//  ItemBulkEditActor.swift
//  catalogue-it
//

import Foundation
import SwiftData

// MARK: - Bulk Value

/// One field's value as a bulk edit reads and writes it, free of any context so it can cross
/// to and from the actor. Text and option lists share `text`; `nil` is empty.
nonisolated enum BulkFieldValue: Sendable, Hashable {
    case text(String?)
    case number(Double?)
    case date(Date?)
    case bool(Bool)

    var text: String? {
        if case .text(let text) = self { text } else { nil }
    }

    /// Trimmed, with blank as empty, the way `ItemSaveService` stores text.
    var normalized: BulkFieldValue {
        guard case .text(let text) = self else { return self }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return .text(trimmed.isEmpty ? nil : trimmed)
    }

    static func empty(for type: FieldType) -> BulkFieldValue {
        switch type {
        case .text, .optionList: .text(nil)
        case .number: .number(nil)
        case .date: .date(nil)
        case .boolean: .bool(false)
        }
    }
}

/// One item's value before and after a bulk edit; undo writes `old` back, redo `new`.
nonisolated struct BulkChange: Sendable, Hashable {
    let old: BulkFieldValue
    let new: BulkFieldValue
}

/// What a bulk edit writes: one field, or the item's notes.
nonisolated enum BulkEditTarget: Sendable, Hashable {
    case field(UUID)
    case notes
}

// MARK: - Bulk Edit Actor

/// Writes one field across many items on its own context, in batches. A ModelActor runs on
/// the calling task's thread, so enter it with `Task.detached`.
///
/// Items already holding the new value are skipped and keep their `modifiedDate`; derived
/// columns refresh through `ItemDerivedColumns`, compare-before-assign. The result holds each
/// changed item's value before and after, which undo and redo write back through the same path.
@ModelActor
actor ItemBulkEditActor {
    private static let batchSize = 200

    typealias Progress = @Sendable (_ done: Int, _ total: Int) -> Void
    /// The new value for an item given its current one; `nil` leaves it alone.
    typealias Transform = @Sendable (_ id: PersistentIdentifier, _ current: BulkFieldValue) -> BulkFieldValue?

    /// With `dryRun`, nothing is written and the result only counts what would change.
    func apply(
        _ transform: Transform,
        to target: BulkEditTarget,
        of ids: [PersistentIdentifier],
        catalogueID: PersistentIdentifier,
        dryRun: Bool = false,
        now: Date = .now,
        onProgress: Progress = { _, _ in }
    ) throws -> [PersistentIdentifier: BulkChange] {
        guard let catalogue = modelContext.model(for: catalogueID) as? Catalogue else { return [:] }
        let definitions = (catalogue.storedFieldDefinitions ?? []).sorted(by: FieldDefinition.isOrderedBefore)
        let definition: FieldDefinition?
        switch target {
        case .field(let fieldID):
            guard let match = definitions.first(where: { $0.fieldID == fieldID }) else { return [:] }
            definition = match
        case .notes:
            definition = nil
        }

        var changes: [PersistentIdentifier: BulkChange] = [:]
        onProgress(0, ids.count)
        for start in stride(from: 0, to: ids.count, by: Self.batchSize) {
            try Task.checkCancellation()
            let batch = Array(ids[start..<min(start + Self.batchSize, ids.count)])
            let items = try modelContext.fetch(FetchDescriptor<CatalogueItem>(
                predicate: #Predicate { batch.contains($0.persistentModelID) }))
            for item in items where item.deletedDate == nil {
                let id = item.persistentModelID
                if let definition {
                    if let change = try write(transform, definition: definition, definitions: definitions,
                                              to: item, dryRun: dryRun, now: now) {
                        changes[id] = change
                    }
                } else {
                    let old = BulkFieldValue.text(item.notes).normalized
                    guard let new = transform(id, old)?.normalized, new != old else { continue }
                    changes[id] = BulkChange(old: old, new: new)
                    if !dryRun {
                        item.notes = new.text
                        item.modifiedDate = now
                    }
                }
            }
            if !dryRun, modelContext.hasChanges { try modelContext.save() }
            onProgress(start + batch.count, ids.count)
        }
        return changes
    }

    /// `nil` when the item already held the new value.
    private func write(
        _ transform: Transform,
        definition: FieldDefinition,
        definitions: [FieldDefinition],
        to item: CatalogueItem,
        dryRun: Bool,
        now: Date
    ) throws -> BulkChange? {
        let itemID = item.persistentModelID
        // Fetched, not read off the relationship — see ItemSaveService.
        var stored = try modelContext.fetch(FetchDescriptor<FieldValue>(
            predicate: #Predicate { $0.item?.persistentModelID == itemID }))
        let existing = SortKeyEncoder.preferredValue(forFieldID: definition.fieldID, among: stored)
        let old = existing.map { Self.read($0, as: definition.fieldType) } ?? .empty(for: definition.fieldType)
        guard let new = transform(itemID, old)?.normalized, new != old else { return nil }
        let change = BulkChange(old: old, new: new)
        guard !dryRun else { return change }

        let value: FieldValue
        if let existing {
            value = existing
            if value.fieldType != definition.fieldType { value.fieldType = definition.fieldType }
        } else {
            // Insert before relating: the custom-sort count filters on this FK.
            value = FieldValue(fieldDefinition: nil, fieldType: definition.fieldType)
            modelContext.insert(value)
            value.fieldDefinition = definition
            value.item = item
            stored.append(value)
        }
        Self.store(new, in: value)

        let perDefinition = definitions.compactMap {
            SortKeyEncoder.preferredValue(forFieldID: $0.fieldID, among: stored)
        }
        ItemDerivedColumns.refresh(on: item, fieldValues: perDefinition, definitions: definitions)
        item.modifiedDate = now
        return change
    }

    private static func read(_ value: FieldValue, as type: FieldType) -> BulkFieldValue {
        switch type {
        case .text, .optionList: BulkFieldValue.text(value.textValue).normalized
        case .number: .number(value.numberValue)
        case .date: .date(value.dateValue)
        case .boolean: .bool(value.boolValue ?? false)
        }
    }

    /// Clears the other slots, so a value whose field changed type holds only its own.
    private static func store(_ new: BulkFieldValue, in value: FieldValue) {
        let text: String?, number: Double?, date: Date?, bool: Bool?
        switch new {
        case .text(let v): (text, number, date, bool) = (v, nil, nil, nil)
        case .number(let v): (text, number, date, bool) = (nil, v, nil, nil)
        case .date(let v): (text, number, date, bool) = (nil, nil, v, nil)
        case .bool(let v): (text, number, date, bool) = (nil, nil, nil, v)
        }
        if value.textValue != text { value.textValue = text }
        if value.numberValue != number { value.numberValue = number }
        if value.dateValue != date { value.dateValue = date }
        if value.boolValue != bool { value.boolValue = bool }
    }
}
