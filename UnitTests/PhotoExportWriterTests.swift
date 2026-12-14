//
//  PhotoExportWriterTests.swift
//  UnitTests
//

import Foundation
import SwiftData
import Testing
@testable import catalogue_it

// MARK: - Photo Export Writer Tests

@MainActor
struct PhotoExportWriterTests {

    private func makeCatalogue() throws -> (ModelContainer, Catalogue, FieldDefinition) {
        let container = try ModelContainer(
            for: Catalogue.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let ctx = container.mainContext
        let catalogue = Catalogue(name: "Planes", iconName: "airplane", colorHex: "#FF0000")
        ctx.insert(catalogue)
        let name = FieldDefinition(name: "Name", fieldType: .text, priority: 0)
        name.catalogue = catalogue
        ctx.insert(name)
        return (container, catalogue, name)
    }

    @discardableResult
    private func addItem(
        _ title: String?, photos: [Data], to catalogue: Catalogue, field: FieldDefinition, in ctx: ModelContext
    ) -> CatalogueItem {
        let item = CatalogueItem()
        item.catalogue = catalogue
        ctx.insert(item)
        if let title {
            let value = FieldValue(fieldDefinition: field, fieldType: .text)
            value.textValue = title
            value.item = item
            ctx.insert(value)
        }
        for (index, bytes) in photos.enumerated() {
            let photo = ItemPhoto(imageData: bytes, priority: index)
            photo.item = item
            ctx.insert(photo)
        }
        return item
    }

    private func export(
        _ items: [CatalogueItem], of catalogue: Catalogue, in container: ModelContainer, output: PhotoExportRequest.Output
    ) async throws -> URL {
        try container.mainContext.save()
        let request = PhotoExportRequest(
            catalogueID: catalogue.persistentModelID,
            itemIDs: items.map(\.persistentModelID),
            output: output,
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        return try await PhotoExportWriter(modelContainer: container).write(request)
    }

    @Test("A zip holds each photo named after its item, numbered, as stored")
    func zipOutput() async throws {
        let (container, catalogue, field) = try makeCatalogue()
        let ctx = container.mainContext
        let one = Data([0xFF, 0xD8, 0xFF, 1])
        let two = Data([0xFF, 0xD8, 0xFF, 2])
        let spitfire = addItem("Spitfire Mk IX", photos: [one, two], to: catalogue, field: field, in: ctx)
        let empty = addItem("No Photos", photos: [], to: catalogue, field: field, in: ctx)

        let url = try await export([spitfire, empty], of: catalogue, in: container, output: .zip)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        #expect(url.pathExtension == "zip")
        let archive = try ZipArchive(Data(contentsOf: url))
        #expect(archive.paths == ["Spitfire Mk IX 1.jpg", "Spitfire Mk IX 2.jpg"])
        #expect(try archive.contents(of: "Spitfire Mk IX 2.jpg") == two)
    }

    @Test("A folder gets the same files")
    func folderOutput() async throws {
        let (container, catalogue, field) = try makeCatalogue()
        let bytes = Data([0xFF, 0xD8, 0xFF, 3])
        let item = addItem("Hurricane", photos: [bytes], to: catalogue, field: field, in: container.mainContext)

        let url = try await export([item], of: catalogue, in: container, output: .folder)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        #expect(url.hasDirectoryPath)
        let files = try FileManager.default.contentsOfDirectory(atPath: url.path)
        #expect(files == ["Hurricane 1.jpg"])
        #expect(try Data(contentsOf: url.appending(path: "Hurricane 1.jpg")) == bytes)
    }

    @Test("Repeated, unsafe and missing titles still give distinct, valid names")
    func fileNames() {
        var names = PhotoFileNames()
        #expect(names.base(for: "Spitfire") == "Spitfire")
        #expect(names.base(for: "spitfire") == "spitfire (2)")
        #expect(names.base(for: "Spitfire (2)") == "Spitfire (2) (2)")
        #expect(names.base(for: "A/B: C") == "A-B- C")
        #expect(names.base(for: ".hidden") == "_hidden")
        #expect(names.base(for: "  ") == String(localized: "Untitled Item"))
        #expect(names.base(for: String(repeating: "x", count: 300)).count == PhotoFileNames.maximumTitleLength)
    }
}
