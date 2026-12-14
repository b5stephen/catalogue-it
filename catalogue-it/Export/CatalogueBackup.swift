//
//  CatalogueBackup.swift
//  catalogue-it
//

import Foundation
import UniformTypeIdentifiers

// MARK: - Catalogue Backup

/// The Data export: a zip with the extension `catalogue`, holding `catalogue.json` (a v3
/// `CatalogueExportFile`) and each photo exactly as stored, under `photos/`. Written by
/// `DataFileWriter`.
nonisolated enum CatalogueBackup {
    static let manifestPath = "catalogue.json"
    static let photosFolder = "photos"
    static let pathExtension = "catalogue"

    /// `nil` when the data is a zip without a manifest, such as an Excel workbook.
    static func read(_ data: Data) throws -> CatalogueExportFile? {
        guard ZipArchive.isZip(data) else { return nil }
        let archive = try ZipArchive(data)
        guard let manifest = try archive.contents(of: manifestPath) else { return nil }
        var file = try CatalogueImporter.decodeManifest(manifest)
        for c in file.catalogues.indices {
            for i in file.catalogues[c].items.indices {
                for p in file.catalogues[c].items[i].photos.indices {
                    let photo = file.catalogues[c].items[i].photos[p]
                    guard photo.imageData == nil, let path = photo.file else { continue }
                    file.catalogues[c].items[i].photos[p].imageData = try archive.contents(of: path)
                }
            }
        }
        return file
    }

    /// The photo's path in the archive, numbered in export order. The extension comes from the
    /// bytes, so a HEIC stays `.heic` and older JPEG photos stay `.jpg`.
    static func photoPath(number: Int, imageData: Data) -> String {
        "\(photosFolder)/\(number).\(fileExtension(for: imageData))"
    }

    /// `jpg` rather than the system's preferred `jpeg`, as cameras and most tools write it.
    static func fileExtension(for imageData: Data) -> String {
        guard let type = imageData.imageContentType, !type.conforms(to: .jpeg) else { return "jpg" }
        return type.preferredFilenameExtension ?? "jpg"
    }
}

// MARK: - Content Type

extension UTType {
    /// Declared in `Config/Info.plist`, conforming to `public.zip-archive`.
    nonisolated static let catalogueBackup = UTType(exportedAs: "dev.etched.catalogue-it.backup", conformingTo: .zip)
}
