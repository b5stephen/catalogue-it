//
//  PhotoQuality.swift
//  catalogue-it
//

import Foundation

// MARK: - Photo Quality

/// How a catalogue stores photos added to it. Stored in `CatalogueLayoutOptions`, so changing it
/// rewrites nothing already stored.
nonisolated enum PhotoQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard
    case high
    case original

    var id: Self { self }

    /// Keeps fewer pixels than `other`.
    func isLower(than other: PhotoQuality) -> Bool {
        Self.allCases.firstIndex(of: self)! < Self.allCases.firstIndex(of: other)!
    }

    /// The longest side photos are reduced to; `nil` keeps full resolution.
    var maxPixelSize: Int? {
        switch self {
        case .standard: 2048
        case .high: 3000
        case .original: nil
        }
    }

    /// ImageIO's HEIC quality is stepped: 0.8 and 0.85 write identical files.
    var compressionQuality: Double {
        switch self {
        case .standard, .high: 0.8
        case .original: 0.9
        }
    }

    var title: String {
        switch self {
        case .standard: String(localized: "Standard")
        case .high: String(localized: "High")
        case .original: String(localized: "Original")
        }
    }

    var suits: String {
        switch self {
        case .standard: String(localized: "Books, records and most collections")
        case .high: String(localized: "Fine detail: stamps, decals, coins")
        case .original: String(localized: "Full resolution, as taken")
        }
    }

    /// Typical bytes per photo, measured on real catalogue photos (Dec 2026).
    var typicalBytesPerPhoto: ClosedRange<Int64> {
        switch self {
        case .standard: 400_000...400_000
        case .high: 800_000...800_000
        case .original: 2_000_000...5_000_000
        }
    }

    var costPerPhoto: String {
        String(localized: "\(Self.estimate(typicalBytesPerPhoto)) a photo")
    }

    /// "About 800 MB", or "4 GB to 10 GB" for a range.
    static func estimate(_ bytes: ClosedRange<Int64>) -> String {
        let style = ByteCountFormatStyle(style: .file)
        let lower = bytes.lowerBound.formatted(style)
        guard bytes.lowerBound != bytes.upperBound else { return String(localized: "About \(lower)") }
        return String(localized: "\(lower) to \(bytes.upperBound.formatted(style))")
    }

    func estimate(forPhotos count: Int) -> String {
        let n = Int64(count)
        return Self.estimate(typicalBytesPerPhoto.lowerBound * n...typicalBytesPerPhoto.upperBound * n)
    }
}
