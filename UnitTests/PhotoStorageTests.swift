//
//  PhotoStorageTests.swift
//  UnitTests
//

import Testing
import Foundation
import CoreGraphics
import ImageIO
import SwiftData
import UniformTypeIdentifiers
@testable import catalogue_it

// MARK: - Photo Storage Tests

@MainActor
struct PhotoStorageTests {

    private struct Fixture {
        let container: ModelContainer
        let context: ModelContext
        let catalogue: Catalogue
    }

    private func makeFixture() throws -> Fixture {
        let container = try ModelContainer(
            for: Catalogue.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let context = container.mainContext
        let catalogue = Catalogue(name: "Model Planes")
        context.insert(catalogue)
        try context.save()
        return Fixture(container: container, context: context, catalogue: catalogue)
    }

    /// A gradient at maximum JPEG quality: large, like a camera original.
    private func fullSizeJPEG(width: Int = 4000, height: Int = 3000) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let colors = [CGColor(red: 1, green: 0.2, blue: 0, alpha: 1), CGColor(red: 0, green: 0.3, blue: 1, alpha: 1)]
        let gradient = try #require(CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil))
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        let image = try #require(context.makeImage())
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return output as Data
    }

    @discardableResult
    private func addItem(
        to catalogue: Catalogue,
        photos: [Data],
        deleted: Bool = false,
        in fixture: Fixture
    ) throws -> CatalogueItem {
        let item = CatalogueItem()
        fixture.context.insert(item)
        item.catalogue = catalogue
        item.modifiedDate = Date(timeIntervalSince1970: 1_800_000_000)
        if deleted { item.deletedDate = .now }
        for (index, data) in photos.enumerated() {
            let photo = ItemPhoto(imageData: data, thumbnailData: Data([1, 2, 3]), priority: index, caption: "Side \(index)")
            fixture.context.insert(photo)
            photo.item = item
        }
        try fixture.context.save()
        return item
    }

    private func scan(_ fixture: Fixture) async throws -> PhotoStorageScan {
        let container = fixture.container
        let id = fixture.catalogue.persistentModelID
        return try await Task.detached {
            try await PhotoStorageActor(modelContainer: container).scan(catalogueID: id)
        }.value
    }

    private func optimise(_ fixture: Fixture, to quality: PhotoQuality) async throws -> PhotoOptimisationResult {
        let container = fixture.container
        let id = fixture.catalogue.persistentModelID
        return try await Task.detached {
            try await PhotoStorageActor(modelContainer: container).optimise(catalogueID: id, to: quality)
        }.value
    }

    /// The actor saves on its own contexts; a fresh one reads what reached the store.
    private func storedPhotos(of item: CatalogueItem, _ fixture: Fixture) throws -> [ItemPhoto] {
        let id = item.persistentModelID
        let fresh = try #require(try ModelContext(fixture.container)
            .fetch(FetchDescriptor<CatalogueItem>(predicate: #Predicate { $0.persistentModelID == id })).first)
        return (fresh.storedPhotos ?? []).sorted { $0.priority < $1.priority }
    }

    // MARK: - Threshold

    @Test func keepsAResultOnlyIfItSavesAtLeastTenPercent() {
        #expect(PhotoStorageActor.isWorthKeeping(90, over: 100))
        #expect(!PhotoStorageActor.isWorthKeeping(91, over: 100))
        #expect(!PhotoStorageActor.isWorthKeeping(120, over: 100))
    }

    // MARK: - Scan

    @Test func scanCountsOnlyThisCataloguesLivePhotos() async throws {
        let f = try makeFixture()
        let big = try fullSizeJPEG()
        let small = try fullSizeJPEG(width: 400, height: 300)
        try addItem(to: f.catalogue, photos: [big, small], in: f)
        try addItem(to: f.catalogue, photos: [big], deleted: true, in: f)
        let other = Catalogue(name: "Stamps")
        f.context.insert(other)
        try addItem(to: other, photos: [big], in: f)

        let result = try await scan(f)

        #expect(result.count == 2)
        #expect(result.totalBytes == Int64(big.count + small.count))
        #expect(result.photos.map(\.longSide).sorted() == [400, 4000])
    }

    @Test func estimateOffersOnlyPhotosThatWouldShrink() throws {
        let scan = PhotoStorageScan(photos: [
            PhotoSize(bytes: 3_000_000, longSide: 4000),
            PhotoSize(bytes: 400_000, longSide: 2048),
        ])
        let standard = scan.optimisation(to: .standard)
        #expect(standard.count == 1)
        #expect(standard.savedBytes == 2_600_000)
        #expect(scan.optimisation(to: .original).count == 0)
        #expect(scan.offer(for: .standard) != nil)
        #expect(PhotoStorageScan(photos: [PhotoSize(bytes: 500_000, longSide: 4000)]).offer(for: .standard) == nil,
                "too little to be worth offering")
        #expect(PhotoStorageScan(photos: Array(repeating: PhotoSize(bytes: 900_000, longSide: 2048), count: 10))
                    .offer(for: .standard) == nil,
                "photos already at Standard's size are never offered, however detailed")
        #expect(PhotoStorageScan(photos: Array(repeating: PhotoSize(bytes: 900_000, longSide: 2048), count: 10))
                    .offer(for: .high) == nil, "nor at a higher level")
    }

    // MARK: - Optimise

    @Test func optimiseShrinksFullSizePhotosAndLeavesEverythingElse() async throws {
        let f = try makeFixture()
        let big = try fullSizeJPEG()
        let item = try addItem(to: f.catalogue, photos: [big], in: f)
        let modified = item.modifiedDate

        let result = try await optimise(f, to: .standard)

        let photo = try #require(try storedPhotos(of: item, f).first)
        #expect(result.rewritten == 1)
        #expect(result.savedBytes == Int64(big.count - photo.imageData.count))
        #expect(PhotoStorageActor.size(of: photo.imageData)?.longSide == 2048)
        #expect(photo.thumbnailData == Data([1, 2, 3]))
        #expect(photo.caption == "Side 0")
        #expect(photo.priority == 0)
        #expect(item.modifiedDate == modified, "optimising is not an edit to the item")
    }

    @Test func aSecondRunRewritesNothing() async throws {
        let f = try makeFixture()
        let item = try addItem(to: f.catalogue, photos: [try fullSizeJPEG()], in: f)
        _ = try await optimise(f, to: .standard)
        let first = try #require(try storedPhotos(of: item, f).first).imageData

        let again = try await optimise(f, to: .standard)

        #expect(again.rewritten == 0)
        #expect(try storedPhotos(of: item, f).first?.imageData == first)
    }

    @Test func recentlyDeletedItemsAreLeftAlone() async throws {
        let f = try makeFixture()
        let big = try fullSizeJPEG()
        let item = try addItem(to: f.catalogue, photos: [big], deleted: true, in: f)

        let result = try await optimise(f, to: .standard)

        #expect(result.rewritten == 0)
        #expect(try storedPhotos(of: item, f).first?.imageData == big)
    }

    @Test func originalNeverRewrites() async throws {
        let f = try makeFixture()
        let big = try fullSizeJPEG()
        let item = try addItem(to: f.catalogue, photos: [big], in: f)

        let result = try await optimise(f, to: .original)

        #expect(result.rewritten == 0)
        #expect(try storedPhotos(of: item, f).first?.imageData == big)
    }

    @Test func qualityLevelsAreOrdered() {
        #expect(PhotoQuality.standard.isLower(than: .high))
        #expect(PhotoQuality.high.isLower(than: .original))
        #expect(!PhotoQuality.high.isLower(than: .standard))
        #expect(!PhotoQuality.high.isLower(than: .high))
    }
}
