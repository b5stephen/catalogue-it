//
//  ItemBulkEditTests.swift
//  UnitTests
//

import Testing
import Foundation
import SwiftData
@testable import catalogue_it

// MARK: - Item Bulk Edit Tests

@MainActor
struct ItemBulkEditTests {

    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let catalogue: Catalogue
        let title: FieldDefinition
        let status: FieldDefinition
        let signed: FieldDefinition
    }

    private func makeFixture() throws -> Fixture {
        let container = try ModelContainer(
            for: Catalogue.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let catalogue = Catalogue(name: "Films")
        context.insert(catalogue)

        let title = FieldDefinition(name: "Title", fieldType: .text, priority: 0)
        title.catalogue = catalogue
        context.insert(title)

        let status = FieldDefinition(name: "Status", fieldType: .optionList, priority: 1, displayRole: .statusTabs)
        status.fieldOptions = .optionList(OptionListOptions(options: ["Owned", "Wishlist"], defaultValue: "Owned"))
        status.catalogue = catalogue
        context.insert(status)

        let signed = FieldDefinition(name: "Signed", fieldType: .boolean, priority: 2)
        signed.catalogue = catalogue
        context.insert(signed)
        try context.save()
        return Fixture(container: container, context: context, catalogue: catalogue,
                       title: title, status: status, signed: signed)
    }

    private func makeItem(_ fixture: Fixture, title: String, status: String = "Owned") throws -> CatalogueItem {
        var drafts = FieldValueDraft.newItemDrafts(for: fixture.catalogue, statusTab: .option(status))
        drafts[0].textValue = title
        return try ItemSaveService.save(
            existing: nil, in: fixture.catalogue, notes: "",
            fieldDrafts: drafts, photoDrafts: [],
            context: fixture.context, now: .now.addingTimeInterval(-60)
        ).item
    }

    /// The actor saves on its own context; a fresh one reads what reached the store.
    private func reload(_ item: CatalogueItem, _ fixture: Fixture) throws -> CatalogueItem {
        let id = item.persistentModelID
        return try #require(try ModelContext(fixture.container)
            .fetch(FetchDescriptor<CatalogueItem>(predicate: #Predicate { $0.persistentModelID == id })).first)
    }

    private func apply(
        _ value: BulkFieldValue,
        to target: BulkEditTarget,
        of items: [CatalogueItem],
        _ fixture: Fixture,
        dryRun: Bool = false
    ) async throws -> [PersistentIdentifier: BulkChange] {
        let container = fixture.container
        let ids = items.map(\.persistentModelID)
        let catalogueID = fixture.catalogue.persistentModelID
        return try await Task.detached {
            try await ItemBulkEditActor(modelContainer: container)
                .apply({ _, _ in value }, to: target, of: ids, catalogueID: catalogueID, dryRun: dryRun)
        }.value
    }

    // MARK: - Writing

    @Test func setsTheValueAndSkipsItemsAlreadyHoldingIt() async throws {
        let fixture = try makeFixture()
        let owned = try makeItem(fixture, title: "Alien")
        let wished = try makeItem(fixture, title: "Brazil", status: "Wishlist")
        let ownedModified = owned.modifiedDate

        let changes = try await apply(.text("Wishlist"), to: .field(fixture.status.fieldID), of: [owned, wished], fixture)

        #expect(changes.count == 1)
        #expect(changes[owned.persistentModelID] == BulkChange(old: .text("Owned"), new: .text("Wishlist")))
        let reloaded = try reload(owned, fixture)
        #expect(reloaded.statusValue == "Wishlist")
        #expect(reloaded.modifiedDate > ownedModified)
        #expect(try reload(wished, fixture).modifiedDate == wished.modifiedDate)
    }

    @Test func refreshesDerivedColumns() async throws {
        let fixture = try makeFixture()
        let item = try makeItem(fixture, title: "Alien")

        _ = try await apply(.text("Aliens"), to: .field(fixture.title.fieldID), of: [item], fixture)

        let reloaded = try reload(item, fixture)
        #expect(reloaded.searchText.contains("aliens"))
        let value = try #require(reloaded.value(for: fixture.title))
        #expect(value.sortKey == SortKeyEncoder.sortKey(for: value))
    }

    @Test func createsAMissingValueForAFieldAddedLater() async throws {
        let fixture = try makeFixture()
        let item = try makeItem(fixture, title: "Alien")
        let added = FieldDefinition(name: "Year", fieldType: .number, priority: 3)
        added.catalogue = fixture.catalogue
        fixture.context.insert(added)
        try fixture.context.save()

        let changes = try await apply(.number(1979), to: .field(added.fieldID), of: [item], fixture)

        #expect(changes.count == 1)
        #expect(try reload(item, fixture).value(for: added)?.numberValue == 1979)
    }

    @Test func noIsTheSameAsNoValue() async throws {
        let fixture = try makeFixture()
        let item = try makeItem(fixture, title: "Alien")

        let changes = try await apply(.bool(false), to: .field(fixture.signed.fieldID), of: [item], fixture)

        #expect(changes.isEmpty)
    }

    @Test func dryRunCountsWithoutWriting() async throws {
        let fixture = try makeFixture()
        let item = try makeItem(fixture, title: "Alien")

        let changes = try await apply(.bool(true), to: .field(fixture.signed.fieldID), of: [item], fixture, dryRun: true)

        #expect(changes.count == 1)
        #expect(try reload(item, fixture).isOn(fixture.signed) == false)
    }

    @Test func writesNotes() async throws {
        let fixture = try makeFixture()
        let item = try makeItem(fixture, title: "Alien")

        _ = try await apply(.text("  Boxed  "), to: .notes, of: [item], fixture)

        #expect(try reload(item, fixture).notes == "Boxed")
    }

    // MARK: - Undo

    @Test func undoRestoresEachItemsOwnValueAndRedoReapplies() async throws {
        let fixture = try makeFixture()
        let alien = try makeItem(fixture, title: "Alien")
        let brazil = try makeItem(fixture, title: "Brazil")
        let state = ItemSelectionState()
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false

        undoManager.beginUndoGrouping()
        let count = await state.bulkEdit(
            .field(fixture.title.fieldID),
            of: [alien.persistentModelID, brazil.persistentModelID],
            catalogueID: fixture.catalogue.persistentModelID,
            container: fixture.container,
            undoManager: undoManager,
            actionName: "Set Title"
        ) { _, current in .text((current.text ?? "") + " (Director's Cut)") }
        undoManager.endUndoGrouping()

        #expect(count == 2)
        #expect(state.bulkToast?.message == "Set Title on 2 items")
        #expect(try reload(alien, fixture).value(for: fixture.title)?.textValue == "Alien (Director's Cut)")

        undoManager.undo()
        await state.waitForReplays()
        #expect(try reload(alien, fixture).value(for: fixture.title)?.textValue == "Alien")
        #expect(try reload(brazil, fixture).value(for: fixture.title)?.textValue == "Brazil")
        #expect(undoManager.canRedo)

        undoManager.redo()
        await state.waitForReplays()
        #expect(try reload(brazil, fixture).value(for: fixture.title)?.textValue == "Brazil (Director's Cut)")
        #expect(undoManager.canUndo)
    }
}
