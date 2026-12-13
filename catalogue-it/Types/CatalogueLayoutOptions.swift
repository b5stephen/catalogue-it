//
//  CatalogueLayoutOptions.swift
//  catalogue-it
//

import Foundation

// MARK: - Catalogue Layout Options

/// One JSON column (`Catalogue.layoutOptionsData`), so a new option needs no schema version
/// or CloudKit deploy; the blob merges as a single value across devices.
///
/// Decoded with `decodeIfPresent`, so an older build keeps what it understands of a newer
/// blob. (Custom decoding is fine: SwiftData stores this as `Data`.)
nonisolated struct CatalogueLayoutOptions: Equatable, Sendable {
    var detailLabelLayout: DetailLabelLayout = .beside
    var showPhotosInList: Bool = true
    /// The Mac table's column IDs (`MacItemColumn.id`) in the user's order. Empty, or missing a
    /// column, falls back to field order for what is missing.
    var columnOrder: [String] = []
    /// Mac table columns the user has hidden; the Cards view and preview leave them out too.
    var hiddenColumns: [String] = []
    /// Applies to photos added from now on. An older build that saves these options drops it,
    /// which puts the catalogue back to Standard.
    var photoQuality: PhotoQuality = .standard

    init(
        detailLabelLayout: DetailLabelLayout = .beside,
        showPhotosInList: Bool = true,
        columnOrder: [String] = [],
        hiddenColumns: [String] = [],
        photoQuality: PhotoQuality = .standard
    ) {
        self.detailLabelLayout = detailLabelLayout
        self.showPhotosInList = showPhotosInList
        self.columnOrder = columnOrder
        self.hiddenColumns = hiddenColumns
        self.photoQuality = photoQuality
    }
}

nonisolated extension CatalogueLayoutOptions: Codable {
    private enum CodingKeys: String, CodingKey {
        case detailLabelLayout
        case showPhotosInList
        case columnOrder
        case hiddenColumns
        case photoQuality
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        detailLabelLayout = try container.decodeIfPresent(DetailLabelLayout.self, forKey: .detailLabelLayout) ?? .beside
        showPhotosInList = try container.decodeIfPresent(Bool.self, forKey: .showPhotosInList) ?? true
        columnOrder = try container.decodeIfPresent([String].self, forKey: .columnOrder) ?? []
        hiddenColumns = try container.decodeIfPresent([String].self, forKey: .hiddenColumns) ?? []
        // `try?`, so a level added by a newer build reads as Standard instead of failing the blob.
        photoQuality = (try? container.decodeIfPresent(PhotoQuality.self, forKey: .photoQuality)) ?? .standard
    }
}

// MARK: - Detail Label Layout

nonisolated enum DetailLabelLayout: String, Codable, CaseIterable, Identifiable, Sendable {
    case beside
    case above

    var id: Self { self }

    var title: String {
        switch self {
        case .beside: String(localized: "Labels Beside")
        case .above: String(localized: "Labels Above")
        }
    }
}
