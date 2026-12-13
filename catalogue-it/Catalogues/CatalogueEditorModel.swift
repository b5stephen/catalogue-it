//
//  CatalogueEditorModel.swift
//  catalogue-it
//

import SwiftUI
import SwiftData

// MARK: - Catalogue Editor Model

/// A catalogue's settings as drafts, and the one save path for them. The iOS sheet and the Mac
/// editor both edit through it, so the sync rules the save keeps live in one place.
@MainActor @Observable
final class CatalogueEditorModel {
    let catalogue: Catalogue?
    let nextPriority: Int
    /// So a new catalogue can start on a colour not already taken. Ignored when editing.
    let existingColorHexes: [String]

    var name = ""
    var icon: CatalogueIcon = .symbol(CatalogueIcon.defaultSymbol)
    var color: Color = .blue
    var fieldDefinitions: [FieldDefinitionDraft] = []
    var showAllTab = false
    var layoutOptions = CatalogueLayoutOptions()
    private(set) var previewItems: [CataloguePreviewItem] = []
    private var baseline: Baseline?

    /// A field whose deletion waits on "this field holds data" confirmation.
    var pendingFieldDeletion: PendingFieldDeletion?

    private(set) var isSaving = false
    /// Shown only if the recompute is still running ~500ms after the save begins.
    private(set) var recomputeProgress: (current: Int, total: Int)?
    private(set) var showsRecomputeOverlay = false

    struct PendingFieldDeletion {
        let offsets: IndexSet
        let fieldName: String
        let itemCount: Int
    }

    private struct Baseline {
        var name: String
        var icon: CatalogueIcon
        var color: Color
        var showAllTab: Bool
        var layoutOptions: CatalogueLayoutOptions
        var fieldDefinitions: [FieldDefinitionDraft]
    }

    init(catalogue: Catalogue? = nil, nextPriority: Int = 0, existingColorHexes: [String] = []) {
        self.catalogue = catalogue
        self.nextPriority = nextPriority
        self.existingColorHexes = existingColorHexes
    }

    var isEditing: Bool { catalogue != nil }

    /// The catalogue's existing photos, scanned in the background when editing.
    private(set) var photoScan: PhotoStorageScan?

    func loadPhotoScan() async {
        guard let catalogue else { return }
        photoScan = await PhotoOptimiser.shared.scan(catalogueID: catalogue.persistentModelID)
    }

    /// The quality the catalogue was opened with; `nil` for a new catalogue.
    var savedPhotoQuality: PhotoQuality? {
        isEditing ? baseline?.layoutOptions.photoQuality : nil
    }

    /// When the edit lowers the photo quality, what optimising the existing photos would save.
    var optimisationOffer: (count: Int, savedBytes: Int64)? {
        guard let saved = savedPhotoQuality,
              layoutOptions.photoQuality.isLower(than: saved)
        else { return nil }
        return photoScan?.offer(for: layoutOptions.photoQuality)
    }

    /// Starts optimising the saved catalogue's photos at its saved quality.
    func startOptimising() {
        guard let catalogue else { return }
        PhotoOptimiser.shared.start(
            catalogueID: catalogue.persistentModelID,
            quality: catalogue.layoutOptions.photoQuality,
            photoCount: photoScan?.count ?? 0)
    }

    var hasChanges: Bool {
        guard let baseline else { return false }
        return name != baseline.name
            || icon != baseline.icon
            || color != baseline.color
            || showAllTab != baseline.showAllTab
            || layoutOptions != baseline.layoutOptions
            || !fieldDefinitions.hasSameContent(as: baseline.fieldDefinitions)
    }

    var hasDuplicateFieldNames: Bool {
        let names = fieldDefinitions.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        return names.count != Set(names).count
    }

    var hasUnnamedField: Bool {
        fieldDefinitions.contains { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !fieldDefinitions.isEmpty
            && !hasDuplicateFieldNames
            && !hasUnnamedField
            && !isSaving
    }

    // MARK: - Loading

    func load(in modelContext: ModelContext) {
        guard baseline == nil else { return }
        defer {
            baseline = Baseline(
                name: name,
                icon: icon,
                color: color,
                showAllTab: showAllTab,
                layoutOptions: layoutOptions,
                fieldDefinitions: fieldDefinitions
            )
        }

        guard let catalogue else {
            color = Color(hex: CatalogueColorSuggester.suggestedHex(avoiding: existingColorHexes))
            fieldDefinitions = [
                FieldDefinitionDraft(existingDefinition: nil, name: "Name", fieldType: .text, priority: 0)
            ]
            return
        }

        previewItems = CataloguePreviewItem.recent(in: catalogue, context: modelContext)
        name = catalogue.name
        icon = catalogue.icon
        color = catalogue.color
        showAllTab = catalogue.showAllTab
        layoutOptions = catalogue.layoutOptions
        fieldDefinitions = catalogue.sortedFieldDefinitions
            .map {
                FieldDefinitionDraft(
                    existingDefinition: $0,
                    name: $0.name,
                    fieldType: $0.fieldType,
                    priority: $0.priority,
                    displayRole: $0.displayRole,
                    numberOptions: $0.numberOptions ?? NumberOptions(),
                    optionListOptions: $0.optionListOptions ?? OptionListOptions(),
                    booleanOptions: $0.booleanOptions ?? BooleanOptions()
                )
            }
    }

    // MARK: - Fields

    /// Excludes the field's own name, so keeping it isn't a clash.
    func otherFieldNames(excluding id: UUID) -> [String] {
        fieldDefinitions.filter { $0.id != id }.map(\.name)
    }

    var previewModel: CataloguePreviewModel {
        CataloguePreviewModel(
            drafts: fieldDefinitions,
            items: previewItems,
            layoutOptions: layoutOptions,
            showAllTab: showAllTab,
            tint: color
        )
    }

    /// `nil` for a field being added, which goes at the end.
    func fieldPreviewContext(for id: UUID?) -> FieldPreviewContext {
        let index = id.flatMap { id in fieldDefinitions.firstIndex { $0.id == id } } ?? fieldDefinitions.endIndex
        return FieldPreviewContext(
            fieldsBefore: Array(fieldDefinitions[..<index]),
            fieldsAfter: Array(fieldDefinitions[min(index + 1, fieldDefinitions.endIndex)...]),
            layoutOptions: layoutOptions,
            tint: color
        )
    }

    /// Through the offset-based path, so a field holding data still gets confirmation.
    func deleteField(withID id: UUID) {
        guard let index = fieldDefinitions.firstIndex(where: { $0.id == id }) else { return }
        deleteFields(at: IndexSet(integer: index))
    }

    func deleteFields(at offsets: IndexSet) {
        let affected = offsets.map { fieldDefinitions[$0] }
        let dataCount = affected.reduce(0) { $0 + itemDataCount(for: $1) }
        if dataCount > 0 {
            pendingFieldDeletion = PendingFieldDeletion(
                offsets: offsets, fieldName: affected.first?.name ?? "", itemCount: dataCount)
        } else {
            fieldDefinitions.remove(atOffsets: offsets)
        }
    }

    func confirmPendingFieldDeletion() {
        if let pending = pendingFieldDeletion {
            fieldDefinitions.remove(atOffsets: pending.offsets)
        }
        pendingFieldDeletion = nil
    }

    private func itemDataCount(for draft: FieldDefinitionDraft) -> Int {
        guard let field = draft.existingDefinition else { return 0 }
        return field.fieldValues.count { fv in
            switch fv.fieldType {
            case .text, .optionList: return fv.textValue != nil
            case .number:            return fv.numberValue != nil
            case .date:              return fv.dateValue != nil
            case .boolean:           return fv.boolValue == true
            }
        }
    }

    func moveFields(from source: IndexSet, to destination: Int) {
        fieldDefinitions.move(fromOffsets: source, toOffset: destination)
        for index in fieldDefinitions.indices {
            fieldDefinitions[index].priority = index
        }
    }

    // MARK: - Saving

    /// Returns the saved catalogue: the existing one, or the one just created.
    @discardableResult
    func save(in modelContext: ModelContext) async -> Catalogue? {
        isSaving = true
        defer { isSaving = false }

        fieldDefinitions = FieldDefinitionValidation.normalised(fieldDefinitions)

        var structuralChange = false
        var facetChange = false
        var itemsNeedingSiblingRecompute: Set<PersistentIdentifier> = []
        var catalogueForRecompute: Catalogue?
        let saved: Catalogue

        if let existingCatalogue = catalogue {
            existingCatalogue.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            existingCatalogue.icon = icon
            existingCatalogue.colorHex = color.toHex()
            existingCatalogue.showAllTab = showAllTab
            existingCatalogue.layoutOptions = layoutOptions

            // An add, remove or reorder invalidates every tiebreakKey in the catalogue, which encodes
            // every other field in priority order.
            let originalFieldIDsInOrder = existingCatalogue.sortedFieldDefinitions
                .map(\.fieldID)

            // Likewise for the status/flag columns, which depend on roles and the status option set.
            let originalFacetSignature = Self.facetSignature(of: existingCatalogue.fieldDefinitions)

            // Snapshot first: deleting mutates the relationship mid-iteration. Fetch-and-delete, not
            // delete(model:where:), which throws "mandatory OTO nullify inverse" here and leaves the
            // values orphaned.
            let retained = Set(fieldDefinitions.compactMap(\.existingDefinition?.persistentModelID))
            let removedFields = existingCatalogue.fieldDefinitions.filter { !retained.contains($0.persistentModelID) }
            for field in removedFields {
                let fieldID = field.persistentModelID
                let values = (try? modelContext.fetch(FetchDescriptor<FieldValue>(
                    predicate: #Predicate { $0.fieldDefinition?.persistentModelID == fieldID }))) ?? []
                for value in values { modelContext.delete(value) }
                modelContext.delete(field)
            }

            for (index, draft) in fieldDefinitions.enumerated() {
                if let existing = draft.existingDefinition {
                    existing.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    existing.priority = index
                    existing.displayRole = draft.displayRole
                    // `fieldOptions` syncs, so an equal value rewritten on every field exports every one.
                    if existing.numberOptions != draft.numberOptions {
                        existing.numberOptions = draft.numberOptions
                    }
                    if existing.optionListOptions != draft.optionListOptions {
                        existing.optionListOptions = draft.optionListOptions
                    }
                    if existing.booleanOptions != draft.booleanOptions {
                        existing.booleanOptions = draft.booleanOptions
                    }
                    for (original, current) in draft.pendingOptionRenames where current != original {
                        guard draft.optionListOptions.options.contains(current) else { continue }
                        for fv in existing.fieldValues where fv.fieldType == .optionList && fv.textValue == original {
                            fv.textValue = current
                            fv.sortKey = SortKeyEncoder.sortKey(for: fv)
                            // The value is a tiebreak segment on the item's other FieldValues.
                            if let item = fv.item { itemsNeedingSiblingRecompute.insert(item.persistentModelID) }
                        }
                    }
                    for deleted in draft.pendingOptionDeletions {
                        for fv in existing.fieldValues where fv.fieldType == .optionList && fv.textValue == deleted {
                            fv.textValue = nil
                            fv.sortKey = SortKeyEncoder.sortKey(for: fv)
                            if let item = fv.item { itemsNeedingSiblingRecompute.insert(item.persistentModelID) }
                        }
                    }
                } else {
                    insertField(from: draft, at: index, into: existingCatalogue, context: modelContext)
                }
            }

            let newFieldIDsInOrder = fieldDefinitions.compactMap { $0.existingDefinition?.fieldID }
            let hasNewFields = fieldDefinitions.contains { $0.existingDefinition == nil }
            structuralChange = hasNewFields || newFieldIDsInOrder != originalFieldIDsInOrder
            // From the drafts: deleted fields linger in `fieldDefinitions` until the save.
            facetChange = Self.facetSignature(ofDrafts: fieldDefinitions) != originalFacetSignature
            catalogueForRecompute = existingCatalogue
            saved = existingCatalogue
        } else {
            let newCatalogue = Catalogue(name: name.trimmingCharacters(in: .whitespacesAndNewlines), colorHex: color.toHex(), priority: nextPriority)
            newCatalogue.icon = icon
            newCatalogue.showAllTab = showAllTab
            newCatalogue.layoutOptions = layoutOptions
            modelContext.insert(newCatalogue)

            for (index, draft) in fieldDefinitions.enumerated() {
                insertField(from: draft, at: index, into: newCatalogue, context: modelContext)
            }
            saved = newCatalogue
        }

        // Save first so the recompute reads final priorities.
        try? modelContext.save()

        if let catalogueForRecompute {
            if structuralChange || facetChange {
                // Covers the sibling tiebreak keys an option rename or delete invalidates too.
                await recomputeDerivedDataWithDelayedOverlay(for: catalogueForRecompute, in: modelContext)
            } else if !itemsNeedingSiblingRecompute.isEmpty {
                // Bounded by the items holding the renamed or deleted option.
                recomputeSiblingTiebreakKeys(for: catalogueForRecompute, itemIDs: itemsNeedingSiblingRecompute, in: modelContext)
                try? modelContext.save()
            }
        }
        return saved
    }

    private func insertField(from draft: FieldDefinitionDraft, at index: Int, into catalogue: Catalogue, context: ModelContext) {
        let field = FieldDefinition(
            name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
            fieldType: draft.fieldType,
            priority: index,
            displayRole: draft.displayRole
        )
        field.numberOptions = draft.numberOptions
        field.optionListOptions = draft.optionListOptions
        field.booleanOptions = draft.booleanOptions
        field.catalogue = catalogue
        context.insert(field)
    }

    /// Changes with roles, option renames and removals, and role-carrying fields coming and
    /// going — each invalidates every item's facets though no item was edited.
    private static func facetSignature(of fields: [FieldDefinition]) -> String {
        signature(from: fields.map {
            (
                id: $0.fieldID.uuidString,
                role: $0.displayRole,
                type: $0.fieldType,
                options: $0.optionListOptions?.options ?? []
            )
        })
    }

    /// New fields have no `fieldID` yet, so their index stands in.
    private static func facetSignature(ofDrafts drafts: [FieldDefinitionDraft]) -> String {
        signature(from: drafts.enumerated().map { index, draft in
            (
                id: draft.existingDefinition?.fieldID.uuidString ?? "new-\(index)",
                role: draft.displayRole,
                type: draft.fieldType,
                options: draft.optionListOptions.options
            )
        })
    }

    private static func signature(
        from fields: [(id: String, role: DisplayRole, type: FieldType, options: [String])]
    ) -> String {
        fields
            .filter { $0.role != .none }
            .sorted { $0.id < $1.id }
            .map { "\($0.id)\u{1E}\($0.role.rawValue)\u{1E}\($0.type.rawValue)\u{1E}\($0.options.joined(separator: "\u{1F}"))" }
            .joined(separator: "\u{1D}")
    }

    private func recomputeDerivedDataWithDelayedOverlay(for catalogue: Catalogue, in modelContext: ModelContext) async {
        recomputeProgress = (current: 0, total: 0)
        let overlayDelay = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled {
                showsRecomputeOverlay = true
            }
        }

        await CatalogueSortKeyMaintenance.recomputeDerivedData(
            for: catalogue,
            in: modelContext,
            onProgress: { [weak self] current, total in self?.recomputeProgress = (current: current, total: total) }
        )

        overlayDelay.cancel()
        showsRecomputeOverlay = false
        recomputeProgress = nil
    }

    /// For an option rename or delete: the value is the item's sort key, part of its search
    /// text, and a tiebreak segment on its sibling FieldValues.
    private func recomputeSiblingTiebreakKeys(for catalogue: Catalogue, itemIDs: Set<PersistentIdentifier>, in modelContext: ModelContext) {
        let sortedDefs = catalogue.sortedFieldDefinitions
        for itemID in itemIDs {
            guard let item = modelContext.model(for: itemID) as? CatalogueItem else { continue }
            ItemDerivedColumns.refresh(on: item, fieldValues: item.fieldValues, definitions: sortedDefs)
        }
    }
}
