//
//  ItemFieldEditServiceTests.swift
//  UnitTests
//

import Testing
import Foundation
import SwiftData
@testable import catalogue_it

// MARK: - Item Field Edit Service Tests

@MainActor
struct ItemFieldEditServiceTests {

    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let catalogue: Catalogue
        let title: FieldDefinition
        let status: FieldDefinition
        let item: CatalogueItem
    }

    /// One item titled "Alien", owned, saved and a minute old.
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
        try context.save()

        var titleDraft = FieldValueDraft(fieldDefinition: title, fieldType: .text)
        titleDraft.textValue = "Alien"
        var statusDraft = FieldValueDraft(fieldDefinition: status, fieldType: .optionList)
        statusDraft.textValue = "Owned"
        let outcome = try ItemSaveService.save(
            existing: nil, in: catalogue, notes: "",
            fieldDrafts: [titleDraft, statusDraft], photoDrafts: [],
            context: context, now: .now.addingTimeInterval(-60)
        )
        return Fixture(container: container, context: context, catalogue: catalogue,
                       title: title, status: status, item: outcome.item)
    }

    private func edit(
        _ fixture: Fixture,
        _ definition: FieldDefinition,
        to text: String,
        undoManager: UndoManager? = nil
    ) throws -> Bool {
        let baseline = FieldValueDraft(item: fixture.item, definition: definition)
        var draft = baseline
        draft.textValue = text
        return try ItemFieldEditService.commit(
            draft, over: baseline, to: fixture.item, in: fixture.catalogue,
            context: fixture.context, undoManager: undoManager
        )
    }

    // MARK: - Writing

    @Test func commitWritesInPlaceAndRefreshesDerivedColumns() throws {
        let fixture = try makeFixture()
        let valueID = try #require(fixture.item.value(for: fixture.status)).persistentModelID
        let before = fixture.item.modifiedDate

        #expect(try edit(fixture, fixture.status, to: "Wishlist"))

        let value = try #require(fixture.item.value(for: fixture.status))
        #expect(value.persistentModelID == valueID)
        #expect(value.textValue == "Wishlist")
        #expect(fixture.item.statusValue == "Wishlist")
        #expect(fixture.item.modifiedDate > before)
        #expect(!fixture.context.hasChanges)
    }

    @Test func commitRefreshesSearchText() throws {
        let fixture = try makeFixture()
        #expect(try edit(fixture, fixture.title, to: "Aliens"))
        #expect(fixture.item.searchText.contains("aliens"))
    }

    @Test func draftEqualToBaselineWritesNothing() throws {
        let fixture = try makeFixture()
        let before = fixture.item.modifiedDate
        let baseline = FieldValueDraft(item: fixture.item, definition: fixture.title)

        // The stored value moves on (a merge) while the editor still holds its baseline.
        fixture.item.value(for: fixture.title)?.textValue = "Merged"
        try fixture.context.save()

        let wrote = try ItemFieldEditService.commit(
            baseline, over: baseline, to: fixture.item, in: fixture.catalogue,
            context: fixture.context, undoManager: nil
        )
        #expect(!wrote)
        #expect(fixture.item.value(for: fixture.title)?.textValue == "Merged")
        #expect(fixture.item.modifiedDate == before)
    }

    @Test func unchangedStoredValueWritesNothing() throws {
        let fixture = try makeFixture()
        let before = fixture.item.modifiedDate
        // Trimmed to what is already stored.
        #expect(try !edit(fixture, fixture.title, to: "Alien  "))
        #expect(fixture.item.modifiedDate == before)
    }

    @Test func missingValueIsCreated() throws {
        let fixture = try makeFixture()
        let notes = FieldDefinition(name: "Director", fieldType: .text, priority: 2)
        notes.catalogue = fixture.catalogue
        fixture.context.insert(notes)
        try fixture.context.save()
        #expect(fixture.item.value(for: notes) == nil)

        #expect(try edit(fixture, notes, to: "Ridley Scott"))
        #expect(fixture.item.value(for: notes)?.textValue == "Ridley Scott")
    }

    // MARK: - Undo

    @Test func undoRestoresTheBaselineAndRedoReapplies() throws {
        let fixture = try makeFixture()
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false

        undoManager.beginUndoGrouping()
        #expect(try edit(fixture, fixture.status, to: "Wishlist", undoManager: undoManager))
        undoManager.endUndoGrouping()
        #expect(undoManager.undoActionName == "Edit Status")

        undoManager.undo()
        #expect(fixture.item.value(for: fixture.status)?.textValue == "Owned")
        #expect(fixture.item.statusValue == "Owned")
        #expect(!fixture.context.hasChanges)

        undoManager.redo()
        #expect(fixture.item.value(for: fixture.status)?.textValue == "Wishlist")
        #expect(fixture.item.statusValue == "Wishlist")
    }
}
