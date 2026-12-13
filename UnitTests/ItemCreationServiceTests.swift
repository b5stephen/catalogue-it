//
//  ItemCreationServiceTests.swift
//  UnitTests
//

import Testing
import Foundation
import SwiftData
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import catalogue_it

// MARK: - Item Creation Service Tests

@MainActor
struct ItemCreationServiceTests {

    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let catalogue: Catalogue
        let title: FieldDefinition
        let status: FieldDefinition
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
        try context.save()
        return Fixture(container: container, context: context, catalogue: catalogue, title: title, status: status)
    }

    private func makeItem(_ fixture: Fixture, title: String, photos: [Data] = [], notes: String = "") throws -> CatalogueItem {
        var drafts = FieldValueDraft.newItemDrafts(for: fixture.catalogue, statusTab: nil)
        drafts[0].textValue = title
        var photoDrafts: [PhotoDraft] = []
        photoDrafts.append(encoded: photos.compactMap { PhotoEncoder.encode($0, quality: .standard) })
        return try ItemSaveService.save(
            existing: nil, in: fixture.catalogue, notes: notes,
            fieldDrafts: drafts, photoDrafts: photoDrafts,
            context: fixture.context, now: .now.addingTimeInterval(-60)
        ).item
    }

    private func liveItems(_ fixture: Fixture) throws -> [CatalogueItem] {
        try fixture.context.fetch(FetchDescriptor<CatalogueItem>()).filter { $0.deletedDate == nil }
    }

    /// A small PNG, so the photo encoder has something to decode.
    private func pngData(red: CGFloat) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: red, green: 0.2, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    // MARK: - New Item Drafts

    @Test func newItemDraftsTakeTheViewedStatusTab() throws {
        let fixture = try makeFixture()
        let drafts = FieldValueDraft.newItemDrafts(for: fixture.catalogue, statusTab: .option("Wishlist"))
        #expect(drafts.first { $0.fieldID == fixture.status.fieldID }?.textValue == "Wishlist")
    }

    @Test func newItemDraftsOnAllUseTheOptionDefault() throws {
        let fixture = try makeFixture()
        let drafts = FieldValueDraft.newItemDrafts(for: fixture.catalogue, statusTab: .all)
        #expect(drafts.first { $0.fieldID == fixture.status.fieldID }?.textValue == "Owned")
    }

    // MARK: - Duplicate

    @Test func duplicateCopiesValuesNotesAndPhotosAsNewRecords() throws {
        let fixture = try makeFixture()
        let source = try makeItem(fixture, title: "Alien", photos: [try pngData(red: 0.9)], notes: "Director's cut")

        let copies = try ItemCreationService.duplicate(
            [source], in: fixture.catalogue, context: fixture.context, undoManager: nil)

        let copy = try #require(copies.first)
        #expect(copy.persistentModelID != source.persistentModelID)
        #expect(copy.value(for: fixture.title)?.textValue == "Alien")
        #expect(copy.statusValue == "Owned")
        #expect(copy.notes == "Director's cut")
        #expect(copy.searchText.contains("alien"))
        #expect(copy.photos.count == 1)
        #expect(copy.photos.first?.persistentModelID != source.photos.first?.persistentModelID)
        #expect(source.photos.count == 1)
        #expect(try liveItems(fixture).count == 2)
    }

    @Test func undoMovesCreatedItemsToRecentlyDeletedAndRedoRestores() throws {
        let fixture = try makeFixture()
        let source = try makeItem(fixture, title: "Alien")
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false

        undoManager.beginUndoGrouping()
        let copy = try #require(try ItemCreationService.duplicate(
            [source], in: fixture.catalogue, context: fixture.context, undoManager: undoManager).first)
        undoManager.endUndoGrouping()
        #expect(undoManager.undoActionName == "Duplicate")

        undoManager.undo()
        #expect(copy.deletedDate != nil)
        #expect(source.deletedDate == nil)
        #expect(!fixture.context.hasChanges)

        undoManager.redo()
        #expect(copy.deletedDate == nil)
    }

    // MARK: - Copy to Another Catalogue

    /// "title" in lower case and "Status" offering only "Owned", so name matching and an
    /// option the target doesn't offer are both exercised.
    private func makeTarget(_ fixture: Fixture) throws -> (Catalogue, FieldDefinition, FieldDefinition) {
        let target = Catalogue(name: "Wanted")
        fixture.context.insert(target)
        let title = FieldDefinition(name: "title", fieldType: .text, priority: 0)
        title.catalogue = target
        fixture.context.insert(title)
        let status = FieldDefinition(name: "Status", fieldType: .optionList, priority: 1, displayRole: .statusTabs)
        status.fieldOptions = .optionList(OptionListOptions(options: ["Owned", "Sold"], defaultValue: "Sold"))
        status.catalogue = target
        fixture.context.insert(status)
        try fixture.context.save()
        return (target, title, status)
    }

    @Test func copyMatchesFieldsByNameAndKeepsTheSource() throws {
        let fixture = try makeFixture()
        let source = try makeItem(fixture, title: "Alien", photos: [try pngData(red: 0.4)], notes: "Boxed")
        let (target, title, status) = try makeTarget(fixture)

        let copy = try #require(try ItemCreationService.copy(
            [source], to: target, context: fixture.context, undoManager: nil).first)

        #expect(copy.catalogue == target)
        #expect(copy.value(for: title)?.textValue == "Alien")
        #expect(copy.value(for: status)?.textValue == "Owned")
        #expect(copy.notes == "Boxed")
        #expect(copy.photos.count == 1)
        #expect(source.catalogue == fixture.catalogue)
        #expect(source.deletedDate == nil)
    }

    @Test func anOptionTheTargetDoesNotOfferKeepsItsDefault() throws {
        let fixture = try makeFixture()
        var drafts = FieldValueDraft.newItemDrafts(for: fixture.catalogue, statusTab: .option("Wishlist"))
        drafts[0].textValue = "Brazil"
        let source = try ItemSaveService.save(
            existing: nil, in: fixture.catalogue, notes: "", fieldDrafts: drafts, photoDrafts: [],
            context: fixture.context).item
        let (target, _, status) = try makeTarget(fixture)

        let copy = try #require(try ItemCreationService.copy(
            [source], to: target, context: fixture.context, undoManager: nil).first)

        #expect(copy.value(for: status)?.textValue == "Sold")
    }

    // MARK: - Photos

    @Test func eachImageMakesOneItemAndNonImagesAreSkipped() async throws {
        let fixture = try makeFixture()
        let images = [try pngData(red: 0.1), Data("not an image".utf8), try pngData(red: 0.8)]

        let items = try await ItemCreationService.createItems(
            fromPhotos: images, in: fixture.catalogue, statusTab: .option("Wishlist"),
            context: fixture.context, undoManager: nil)

        #expect(items.count == 2)
        for item in items {
            #expect(item.photos.count == 1)
            #expect(item.statusValue == "Wishlist")
        }
    }

    @Test func appendedPhotosGoLastAndLeaveFieldsAlone() async throws {
        let fixture = try makeFixture()
        let item = try makeItem(fixture, title: "Alien", photos: [try pngData(red: 0.5)])
        let firstPhotoID = try #require(item.photos.first).persistentModelID
        let before = item.modifiedDate
        let valueID = try #require(item.value(for: fixture.title)).persistentModelID

        let wrote = try await ItemCreationService.appendPhotos(
            [try pngData(red: 0.2), try pngData(red: 0.3)], to: item, in: fixture.catalogue, context: fixture.context)

        #expect(wrote)
        let photos = item.photos.sorted { $0.priority < $1.priority }
        #expect(photos.count == 3)
        #expect(photos.first?.persistentModelID == firstPhotoID)
        #expect(item.value(for: fixture.title)?.persistentModelID == valueID)
        #expect(item.value(for: fixture.title)?.textValue == "Alien")
        #expect(item.modifiedDate > before)
    }

    @Test func appendingNothingDecodableWritesNothing() async throws {
        let fixture = try makeFixture()
        let item = try makeItem(fixture, title: "Alien")
        let before = item.modifiedDate

        let wrote = try await ItemCreationService.appendPhotos(
            [Data("nope".utf8)], to: item, in: fixture.catalogue, context: fixture.context)

        #expect(!wrote)
        #expect(item.modifiedDate == before)
    }

    // MARK: Arranging photos

    @Test func arrangingReordersAndKeepsEachPhotoRecord() async throws {
        let fixture = try makeFixture()
        let item = try makeItem(fixture, title: "Alien", photos: [try pngData(red: 0.1), try pngData(red: 0.2), try pngData(red: 0.3)])
        let ids = item.photos.sorted { $0.priority < $1.priority }.map(\.persistentModelID)

        let wrote = try await ItemCreationService.arrangePhotos(
            [ids[2], ids[0], ids[1]], of: item, in: fixture.catalogue, context: fixture.context)

        #expect(wrote)
        let photos = item.photos.sorted { $0.priority < $1.priority }
        #expect(photos.map(\.persistentModelID) == [ids[2], ids[0], ids[1]])
        #expect(photos.map(\.priority) == [0, 1, 2])
    }

    @Test func aPhotoLeftOutIsRemoved() async throws {
        let fixture = try makeFixture()
        let item = try makeItem(fixture, title: "Alien", photos: [try pngData(red: 0.1), try pngData(red: 0.2)])
        let ids = item.photos.sorted { $0.priority < $1.priority }.map(\.persistentModelID)
        let before = item.modifiedDate

        let wrote = try await ItemCreationService.arrangePhotos([ids[1]], of: item, in: fixture.catalogue, context: fixture.context)

        #expect(wrote)
        #expect(item.photos.map(\.persistentModelID) == [ids[1]])
        #expect(item.photos.first?.priority == 0)
        #expect(try fixture.context.fetchCount(FetchDescriptor<ItemPhoto>()) == 1)
        #expect(item.modifiedDate > before)
    }

    @Test func theSameOrderWritesNothing() async throws {
        let fixture = try makeFixture()
        let item = try makeItem(fixture, title: "Alien", photos: [try pngData(red: 0.1), try pngData(red: 0.2)])
        let ids = item.photos.sorted { $0.priority < $1.priority }.map(\.persistentModelID)
        let before = item.modifiedDate

        let wrote = try await ItemCreationService.arrangePhotos(ids, of: item, in: fixture.catalogue, context: fixture.context)

        #expect(!wrote)
        #expect(item.modifiedDate == before)
    }
}
