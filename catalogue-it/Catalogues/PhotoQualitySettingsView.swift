//
//  PhotoQualitySettingsView.swift
//  catalogue-it
//

import SwiftUI

// MARK: - Photo Quality Settings

/// Each level says what it suits and what it costs, so the choice is made in collections and
/// storage rather than pixels and codecs.
struct PhotoQualitySettingsView: View {
    @Binding var quality: PhotoQuality
    /// The catalogue's existing photos, when editing one that has any.
    var existingPhotos: PhotoStorageScan?
    /// The level saved on the catalogue, to tell whether the pick lowers it.
    var savedQuality: PhotoQuality?

    /// The size of catalogue the app is built for, used to put a level's cost in iCloud terms.
    private static let samplePhotoCount = 2000

    var body: some View {
        Form {
            Section {
                ForEach(PhotoQuality.allCases) { level in
                    PhotoQualityRow(level: level, isSelected: quality == level) {
                        quality = level
                    }
                }
            } footer: {
                Text("Applies to photos added from now on. Photos already in the catalogue keep their size unless you optimise them.")
            }

            if let existingPhotos, existingPhotos.count > 0 {
                existingPhotosSection(existingPhotos)
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(Self.samplePhotoCount.formatted()) photos at \(quality.title) would use")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(quality.estimate(forPhotos: Self.samplePhotoCount))
                        .font(.title3.weight(.semibold))
                        .contentTransition(.numericText())
                        .animation(.snappy(duration: 0.2), value: quality)
                }
                .accessibilityElement(children: .combine)
                .padding(.vertical, 2)
            } header: {
                Text("iCloud Storage")
            } footer: {
                Text("Standard \(PhotoQuality.standard.maxPixelSize ?? 0) px · High \(PhotoQuality.high.maxPixelSize ?? 0) px · HEIC")
            }
        }
        .navigationTitle("Photo Quality")
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
    }

    private func existingPhotosSection(_ scan: PhotoStorageScan) -> some View {
        Section {
            LabeledContent("Photos", value: "\(scan.count.formatted()) · \(scan.totalBytes.formatted(.byteCount(style: .file)))")
        } header: {
            Text("In This Catalogue")
        } footer: {
            if let savedQuality, quality.isLower(than: savedQuality), let offer = scan.offer(for: quality) {
                Text("After saving, you can optimise them to \(quality.title) and save about \(offer.savedBytes.formatted(.byteCount(style: .file))).")
            }
        }
    }
}

// MARK: - Row

private struct PhotoQualityRow: View {
    let level: PhotoQuality
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(level.title)
                        .font(.body.weight(.semibold))
                    Text(level.suits)
                        .font(.subheadline)
                    Text(level.costPerPhoto)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
                    .opacity(isSelected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#Preview {
    @Previewable @State var quality = PhotoQuality.standard
    NavigationStack { PhotoQualitySettingsView(quality: $quality) }
}
