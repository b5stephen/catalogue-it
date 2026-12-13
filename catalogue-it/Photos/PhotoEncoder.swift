//
//  PhotoEncoder.swift
//  catalogue-it
//

import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Encoded Photo

/// Image data already encoded at a catalogue's quality. Photos reach a `PhotoDraft` only as
/// this, so no import path can skip the encoder.
nonisolated struct EncodedPhoto: Sendable {
    let data: Data
}

extension [PhotoDraft] {
    mutating func append(encoded: [EncodedPhoto]) {
        for photo in encoded {
            append(PhotoDraft(imageData: photo.data, priority: count))
        }
    }
}

// MARK: - Photo Encoder

nonisolated enum PhotoEncoder {

    /// Encodes off the caller's actor, two at a time, keeping the input order. Data that doesn't
    /// decode as an image is dropped.
    @concurrent
    static func encode(_ images: [Data], quality: PhotoQuality) async -> [EncodedPhoto] {
        let width = 2
        return await withTaskGroup(of: (Int, EncodedPhoto?).self) { group in
            var results = [EncodedPhoto?](repeating: nil, count: images.count)
            var next = 0
            func addNext() {
                guard next < images.count else { return }
                let index = next
                let data = images[index]
                group.addTask { (index, encode(data, quality: quality)) }
                next += 1
            }
            for _ in 0..<width { addNext() }
            while let (index, photo) = await group.next() {
                results[index] = photo
                addNext()
            }
            return results.compactMap(\.self)
        }
    }

    static func encode(_ data: Data, quality: PhotoQuality) -> EncodedPhoto? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }

        if quality == .original, let type = CGImageSourceGetType(source) as String?,
           [UTType.jpeg, .heic, .heif].map(\.identifier).contains(type),
           let copy = copyWithoutLocation(source, type: type) {
            return EncodedPhoto(data: copy)
        }

        let longSide = max(width, height)
        let target = min(quality.maxPixelSize ?? longSide, longSide)
        // Downsampling while decoding never holds the full-size bitmap, and the transform bakes
        // in the EXIF orientation, since no metadata is written.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: target,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, outputType.identifier as CFString, 1, nil)
        else { return nil }
        let destinationOptions: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality.compressionQuality]
        CGImageDestinationAddImage(destination, image, destinationOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return EncodedPhoto(data: output as Data)
    }

    /// HEIC where this device can write it, else JPEG.
    static let outputType: UTType = {
        let writable = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return writable.contains(UTType.heic.identifier) ? .heic : .jpeg
    }()

    /// The source's own bytes, re-wrapped without GPS: no re-encode, so no quality loss.
    private static func copyWithoutLocation(_ source: CGImageSource, type: String) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type as CFString, 1, nil) else { return nil }
        // Excluding GPS alone also drops the orientation, so the photo shows sideways; handing the
        // source's metadata back keeps it. (Orientation can't be passed directly alongside the
        // GPS exclusion: ImageIO rejects that combination.)
        var options: [CFString: Any] = [kCGImageMetadataShouldExcludeGPS: true]
        if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) {
            options[kCGImageDestinationMetadata] = metadata
        }
        guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil) else { return nil }
        return output as Data
    }
}

// MARK: - Content Type

extension Data {
    /// For apps that can't read HEIC. Full size, orientation and colour profile kept.
    nonisolated func convertedToJPEG(quality: Double = 0.9) -> Data? {
        guard let source = CGImageSourceCreateWithData(self as CFData, nil) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImageFromSource(destination, source, 0, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// The image format the bytes are in, read from the data rather than assumed.
    nonisolated var imageContentType: UTType? {
        guard let source = CGImageSourceCreateWithData(self as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String?
        else { return nil }
        return UTType(identifier)
    }
}
