//
//  PhotoExportWriter.swift
//  catalogue-it
//

import Foundation
import SwiftData

// MARK: - Photo Export Request

nonisolated struct PhotoExportRequest: Sendable {
    enum Output: Sendable {
        /// One file to share, as on iOS.
        case zip
        /// A folder to save, as on the Mac.
        case folder
    }

    let catalogueID: PersistentIdentifier
    let itemIDs: [PersistentIdentifier]
    var output: Output
    var exportedAt = Date.now
}

// MARK: - Photo Export Writer

/// The Photos export: each item's photos as image files named after the item, exactly as
/// stored, in a zip or a folder. Items are read a batch at a time on a fresh context, as in
/// `DataFileWriter`. Enter with `Task.detached`.
@ModelActor
actor PhotoExportWriter {
    private static let batchSize = 20

    enum WriterError: Error {
        case catalogueMissing
    }

    /// In a fresh temporary directory, removed again if the write fails or is cancelled.
    func write(_ request: PhotoExportRequest, onProgress: SpreadsheetWriter.Progress = { _, _ in }) throws -> URL {
        guard let catalogue = modelContext.model(for: request.catalogueID) as? Catalogue else {
            throw WriterError.catalogueMissing
        }
        let titleField = catalogue.sortedFieldDefinitions.first
        let name = ExportFileName.make(
            catalogueName: catalogue.name,
            qualifier: String(localized: "Photos"),
            exportedAt: request.exportedAt,
            pathExtension: request.output == .zip ? "zip" : nil
        )
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let url = directory.appending(path: name, directoryHint: request.output == .zip ? .notDirectory : .isDirectory)

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let archive: ZipWriter?
            switch request.output {
            case .zip:
                archive = try ZipWriter(url: url, modified: request.exportedAt)
            case .folder:
                archive = nil
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            }

            var names = PhotoFileNames()
            let total = request.itemIDs.count
            onProgress(0, total)
            for start in stride(from: 0, to: total, by: Self.batchSize) {
                try Task.checkCancellation()
                let ids = Array(request.itemIDs[start..<min(start + Self.batchSize, total)])
                let context = ModelContext(modelContainer)
                let definition = titleField.flatMap { context.model(for: $0.persistentModelID) as? FieldDefinition }
                for item in try items(ids, in: context) {
                    let photos = item.photos.sorted { $0.priority < $1.priority }
                    guard !photos.isEmpty else { continue }
                    let base = names.base(for: definition.map { item.displayValue(for: $0) } ?? "")
                    for (index, photo) in photos.enumerated() {
                        let file = "\(base) \(index + 1).\(CatalogueBackup.fileExtension(for: photo.imageData))"
                        if let archive {
                            try archive.add(file, data: photo.imageData)
                        } else {
                            try photo.imageData.write(to: url.appending(path: file, directoryHint: .notDirectory))
                        }
                    }
                }
                onProgress(start + ids.count, total)
            }
            try archive?.finish()
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return url
    }

    /// In `ids` order; an item deleted since the caller listed it is skipped.
    private func items(_ ids: [PersistentIdentifier], in context: ModelContext) throws -> [CatalogueItem] {
        var descriptor = FetchDescriptor<CatalogueItem>(predicate: #Predicate {
            ids.contains($0.persistentModelID) && $0.deletedDate == nil
        })
        descriptor.relationshipKeyPathsForPrefetching = [\.storedFieldValues, \.storedPhotos]
        let fetched = try context.fetch(descriptor)
        let byID = Dictionary(fetched.map { ($0.persistentModelID, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }
}

// MARK: - Photo File Names

/// File names from item titles, unique within one export: a second "Spitfire" becomes
/// "Spitfire (2)". Compared case-insensitively, as the Mac and iOS file systems do.
nonisolated struct PhotoFileNames {
    /// Leaves room for the number and extension within the 255-byte name limit.
    static let maximumTitleLength = 120

    private var used: Set<String> = []

    mutating func base(for title: String) -> String {
        var cleaned = ExportFileName.safe(title.trimmingCharacters(in: .whitespacesAndNewlines))
            .replacingOccurrences(of: "\n", with: " ")
        if cleaned.hasPrefix(".") { cleaned = "_" + cleaned.dropFirst() }
        if cleaned.isEmpty { cleaned = String(localized: "Untitled Item") }
        cleaned = String(cleaned.prefix(Self.maximumTitleLength))

        var candidate = cleaned
        var number = 1
        while used.contains(candidate.lowercased()) {
            number += 1
            candidate = "\(cleaned) (\(number))"
        }
        used.insert(candidate.lowercased())
        return candidate
    }
}
