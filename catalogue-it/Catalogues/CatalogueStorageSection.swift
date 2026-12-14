//
//  CatalogueStorageSection.swift
//  catalogue-it
//

import SwiftUI
import SwiftData

// MARK: - Catalogue Storage Section

/// What a catalogue's photos weigh, with the offer to optimise them beside the number it shrinks.
struct CatalogueStorageSection: View {
    let catalogue: Catalogue

    @State private var scan: PhotoStorageScan?
    @State private var confirming = false
    private var optimiser: PhotoOptimiser { .shared }

    private var quality: PhotoQuality { catalogue.layoutOptions.photoQuality }
    private var run: PhotoOptimiser.Run? { optimiser.run(for: catalogue.persistentModelID) }

    var body: some View {
        Section {
            LabeledContent("Photos") {
                if let scan {
                    Text("\(scan.count.formatted()) · \(scan.totalBytes.formatted(.byteCount(style: .file)))")
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            LabeledContent("Photo Quality", value: quality.title)
            optimiseRow
        } header: {
            Text("Storage")
        } footer: {
            Text("Photos use your iCloud storage; item details use very little.")
        }
        // Rescans when a run here finishes, so the size shows what it saved.
        .task(id: run?.isFinished) {
            scan = await optimiser.scan(catalogueID: catalogue.persistentModelID)
        }
    }

    private var offer: (count: Int, savedBytes: Int64)? {
        scan?.offer(for: quality)
    }

    @ViewBuilder
    private var optimiseRow: some View {
        if let run, !run.isFinished {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Optimising… \(run.done.formatted()) of \(max(run.total, run.done).formatted())")
                    Spacer()
                    Button("Stop") { optimiser.stop() }
                }
                ProgressView(value: Double(run.done), total: Double(max(run.total, run.done, 1)))
                Text("Keeps going if you close this sheet. Stopping keeps the photos already done.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else if let run, run.result.savedBytes > 0, offer == nil {
            VStack(alignment: .leading, spacing: 2) {
                Text("Saved \(run.result.savedBytes.formatted(.byteCount(style: .file)))")
                    .fontWeight(.semibold)
                Text("All photos are at \(run.quality.title)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        } else if let offer {
            Button {
                confirming = true
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Optimise Photos…")
                    Text("Could save about \(offer.savedBytes.formatted(.byteCount(style: .file)))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(optimiser.isRunning)
            // On the button, not the section: a section's modifiers are copied onto every row,
            // and each copy would present its own dialog and backup sheet.
            .optimisePhotosConfirmation(
                isPresented: $confirming,
                catalogueID: catalogue.persistentModelID,
                count: offer.count,
                savedBytes: offer.savedBytes,
                quality: quality
            ) {
                optimiser.start(catalogueID: catalogue.persistentModelID, quality: quality, photoCount: scan?.count ?? 0)
            }
        }
    }
}
