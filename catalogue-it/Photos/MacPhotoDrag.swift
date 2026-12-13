//
//  MacPhotoDrag.swift
//  catalogue-it
//

#if os(macOS)
import Foundation
import SwiftData
import UniformTypeIdentifiers

nonisolated extension UTType {
    /// Declared in Info.plist. Marks a photo dragged out of an inspector, so the filmstrip can
    /// reorder it and the inspector's own drop doesn't add it again as a copy.
    static let cataloguePhoto = UTType(exportedAs: "dev.etched.catalogue-it.photo")
}

nonisolated enum MacPhotoDrag {

    /// An image file in the photo's own format for Finder and other apps, plus the photo's
    /// identifier for this app.
    static func provider(imageData: Data, photoID: PersistentIdentifier, fileName: String) -> NSItemProvider {
        let provider = NSItemProvider()
        if let id = try? JSONEncoder().encode(photoID) {
            provider.registerDataRepresentation(for: .cataloguePhoto, visibility: .ownProcess) { completion in
                completion(id, nil)
                return nil
            }
        }
        let name = fileName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let type = imageData.imageContentType ?? .jpeg
        let fileExtension = type.preferredFilenameExtension ?? "jpg"
        provider.registerFileRepresentation(for: type, visibility: .all, openInPlace: false) { completion in
            // A folder of its own, so two photos of one item can share a name.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let url = folder.appendingPathComponent(name).appendingPathExtension(fileExtension)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try imageData.write(to: url)
                completion(url, false, nil)
            } catch {
                completion(nil, false, error)
            }
            return nil
        }
        provider.suggestedName = name
        return provider
    }

    /// The photo a drag carries, if it came from an inspector.
    static func photoID(in providers: [NSItemProvider]) async -> PersistentIdentifier? {
        guard let provider = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.cataloguePhoto.identifier)
        }) else { return nil }
        let data = await load(.cataloguePhoto, from: provider)
        return data.flatMap { try? JSONDecoder().decode(PersistentIdentifier.self, from: $0) }
    }

    /// Image data from each provider in order, skipping any that has none.
    static func images(in providers: [NSItemProvider]) async -> [Data] {
        var images: [Data] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            if let data = await load(.image, from: provider) { images.append(data) }
        }
        return images
    }

    static func isFromInspector(_ providers: [NSItemProvider]) -> Bool {
        providers.contains { $0.hasItemConformingToTypeIdentifier(UTType.cataloguePhoto.identifier) }
    }

    private static func load(_ type: UTType, from provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(for: type) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }
}
#endif
