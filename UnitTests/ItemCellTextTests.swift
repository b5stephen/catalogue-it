//
//  ItemCellTextTests.swift
//  UnitTests
//

import Testing
import Foundation
import SwiftData
@testable import catalogue_it

// MARK: - Item Cell Text Tests

@MainActor
struct ItemCellTextTests {
    private let parser = ImportValueParser(locale: Locale(identifier: "en_NZ"), timeZone: TimeZone(identifier: "Pacific/Auckland")!)

    private func field(_ type: FieldType, options: [String] = []) -> FieldDefinition {
        let definition = FieldDefinition(name: "Field", fieldType: type, priority: 0)
        if type == .optionList {
            definition.fieldOptions = .optionList(OptionListOptions(options: options, defaultValue: options.first ?? ""))
        }
        return definition
    }

    @Test func textIsTrimmed() throws {
        let draft = try #require(ItemCellText.draft(from: "  Alien \n", for: field(.text), parser: parser))
        #expect(draft.textValue == "Alien")
    }

    @Test func numbersReadGroupedOrPlainAndRefuseWords() throws {
        let number = field(.number)
        #expect(ItemCellText.draft(from: "1,234.5", for: number, parser: parser)?.numberValue == 1234.5)
        #expect(ItemCellText.draft(from: "7", for: number, parser: parser)?.numberValue == 7)
        #expect(ItemCellText.draft(from: "seven", for: number, parser: parser) == nil)
    }

    @Test func emptyTextClearsTheValue() throws {
        #expect(try #require(ItemCellText.draft(from: " ", for: field(.number), parser: parser)).numberValue == nil)
        #expect(try #require(ItemCellText.draft(from: "", for: field(.date), parser: parser)).dateValue == nil)
        #expect(try #require(ItemCellText.draft(from: "", for: field(.optionList, options: ["Owned"]), parser: parser)).textValue == "")
    }

    @Test func datesReadInTheLocalesOrder() throws {
        let draft = try #require(ItemCellText.draft(from: "3/2/2020", for: field(.date), parser: parser))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        let parts = calendar.dateComponents([.year, .month, .day], from: try #require(draft.dateValue))
        #expect(parts.year == 2020 && parts.month == 2 && parts.day == 3)
    }

    @Test func anOptionMatchesByAnyUnambiguousStart() throws {
        let status = field(.optionList, options: ["Owned", "On Order", "Wishlist"])
        #expect(ItemCellText.draft(from: "wish", for: status, parser: parser)?.textValue == "Wishlist")
        #expect(ItemCellText.draft(from: "OWNED", for: status, parser: parser)?.textValue == "Owned")
        // "O" starts two options, and "Lent" none.
        #expect(ItemCellText.draft(from: "O", for: status, parser: parser) == nil)
        #expect(ItemCellText.draft(from: "Lent", for: status, parser: parser) == nil)
    }

    @Test func yesAndNoRead() throws {
        let flag = field(.boolean)
        #expect(ItemCellText.draft(from: "yes", for: flag, parser: parser)?.boolValue == true)
        #expect(ItemCellText.draft(from: "0", for: flag, parser: parser)?.boolValue == false)
        #expect(ItemCellText.draft(from: "maybe", for: flag, parser: parser) == nil)
    }

    @Test func editingTextReadsBackUnchanged() throws {
        let container = try ModelContainer(
            for: Catalogue.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let catalogue = Catalogue(name: "Films")
        context.insert(catalogue)
        let rating = FieldDefinition(name: "Rating", fieldType: .number, priority: 0)
        rating.catalogue = catalogue
        context.insert(rating)
        var drafts = FieldValueDraft.newItemDrafts(for: catalogue, statusTab: nil)
        drafts[0].numberValue = 12345.25
        let item = try ItemSaveService.save(
            existing: nil, in: catalogue, notes: "", fieldDrafts: drafts, photoDrafts: [], context: context
        ).item

        let text = ItemCellText.editingText(for: item, definition: rating)
        #expect(!text.contains(","))
        #expect(ItemCellText.draft(from: text, for: rating)?.numberValue == 12345.25)
    }
}
