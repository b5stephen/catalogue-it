//
//  PhotoStorage.swift
//  catalogue-it
//

import Foundation
import ImageIO
import SwiftData
import UniformTypeIdentifiers

// MARK: - Scan Result

nonisolated struct PhotoSize: Sendable, Equatable {
    let bytes: Int64
    let longSide: Int
}

/// What a catalogue's live photos weigh, and what optimising them to a level would save.
nonisolated struct PhotoStorageScan: Sendable, Equatable {
    var photos: [PhotoSize] = []

    var count: Int { photos.count }
    var totalBytes: Int64 { photos.reduce(0) { $0 + $1.bytes } }

    /// An estimate from sizes and pixel counts; a run reports the real figure.
    func optimisation(to quality: PhotoQuality) -> (count: Int, savedBytes: Int64) {
        photos.reduce(into: (0, Int64(0))) { result, photo in
            guard let estimate = Self.estimatedBytes(of: photo, at: quality) else { return }
            result.0 += 1
            result.1 += photo.bytes - estimate
        }
    }

    /// `nil` when optimising wouldn't shrink the photo enough to keep the result. A photo no
    /// larger than the level's size was already added or optimised at it (or is smaller still):
    /// re-encoding it saves little, however its bytes compare with the typical figure.
    static func estimatedBytes(of photo: PhotoSize, at quality: PhotoQuality) -> Int64? {
        guard let target = quality.maxPixelSize, photo.longSide > target else { return nil }
        let estimate = quality.typicalBytesPerPhoto.lowerBound
        return PhotoStorageActor.isWorthKeeping(estimate, over: photo.bytes) ? estimate : nil
    }
}

nonisolated struct PhotoOptimisationResult: Sendable, Equatable {
    var rewritten = 0
    var savedBytes: Int64 = 0
}

// MARK: - Actor

/// Reads and rewrites a catalogue's photos on its own contexts. A ModelActor runs on the calling
/// task's thread, so enter it with `Task.detached`.
@ModelActor
actor PhotoStorageActor {
    /// Items per context. A fresh context per batch lets each batch's image data go, so a large
    /// catalogue is never held in memory at once.
    private static let batchSize = 25

    /// Every re-encode loses a little, and every rewrite is an upload: a result is kept only if
    /// it saves at least 10%. This also makes a rerun skip photos already done.
    nonisolated static func isWorthKeeping(_ newBytes: Int64, over oldBytes: Int64) -> Bool {
        newBytes * 10 <= oldBytes * 9
    }

    typealias Progress = @Sendable (_ done: Int, _ result: PhotoOptimisationResult) -> Void

    func scan(catalogueID: PersistentIdentifier) throws -> PhotoStorageScan {
        var scan = PhotoStorageScan()
        try forEachPhoto(in: catalogueID) { photo in
            if let size = Self.size(of: photo.imageData) { scan.photos.append(size) }
            return false
        }
        return scan
    }

    /// Stops between photos when the task is cancelled, keeping what is already saved.
    func optimise(
        catalogueID: PersistentIdentifier,
        to quality: PhotoQuality,
        onProgress: Progress = { _, _ in }
    ) throws -> PhotoOptimisationResult {
        guard quality != .original else { return PhotoOptimisationResult() }
        var result = PhotoOptimisationResult()
        var done = 0
        try forEachPhoto(in: catalogueID) { photo in
            defer {
                done += 1
                onProgress(done, result)
            }
            let old = photo.imageData
            guard let new = PhotoEncoder.encode(old, quality: quality)?.data,
                  Self.isWorthKeeping(Int64(new.count), over: Int64(old.count))
            else { return false }
            // Thumbnails, captions, order and `modifiedDate` stay: the photo looks the same, and
            // optimising isn't an edit to the item.
            photo.imageData = new
            result.rewritten += 1
            result.savedBytes += Int64(old.count - new.count)
            return true
        }
        return result
    }

    // MARK: - Walking photos

    /// Calls `body` for each photo of the catalogue's live items, saving each batch that it
    /// reports a change in.
    private func forEachPhoto(
        in catalogueID: PersistentIdentifier,
        _ body: (ItemPhoto) throws -> Bool
    ) throws {
        assert(!Thread.isMainThread, "PhotoStorageActor must be entered via Task.detached")
        let itemIDs = try modelContext.fetchIdentifiers(FetchDescriptor<CatalogueItem>(
            // No sortBy: `fetchIdentifiers` throws `sortingPendingChangesWithIdentifiers` with one.
            predicate: #Predicate { $0.catalogue?.persistentModelID == catalogueID && $0.deletedDate == nil }))

        for start in stride(from: 0, to: itemIDs.count, by: Self.batchSize) {
            if Task.isCancelled { return }
            let batch = Array(itemIDs[start..<min(start + Self.batchSize, itemIDs.count)])
            let context = ModelContext(modelContainer)
            context.autosaveEnabled = false
            let items = try context.fetch(FetchDescriptor<CatalogueItem>(
                predicate: #Predicate { batch.contains($0.persistentModelID) },
                sortBy: [SortDescriptor(\.createdDate)]))
            var changed = false
            for item in items {
                for photo in (item.storedPhotos ?? []).sorted(by: { $0.priority < $1.priority }) {
                    if Task.isCancelled { break }
                    let wrote = try autoreleasepool { try body(photo) }
                    changed = changed || wrote
                }
            }
            if changed { try context.save() }
        }
    }

    nonisolated static func size(of data: Data) -> PhotoSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return PhotoSize(bytes: Int64(data.count), longSide: max(width, height))
    }
}
