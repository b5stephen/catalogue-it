//
//  CatalogueBackupSheet.swift
//  catalogue-it
//

import SwiftData
import SwiftUI

// MARK: - Catalogue Backup Sheet

/// Writes a whole-catalogue backup with full-size photos, then hands it to the share sheet
/// (iOS) or a save panel (Mac). Closes itself once that is done or cancelled.
struct CatalogueBackupSheet: View {
    let catalogueID: PersistentIdentifier

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var progress: (done: Int, total: Int) = (0, 0)
    @State private var pendingShare: ShareSheetContent?
    @State private var failed = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Exporting Backup")
                .font(.headline)
            if progress.total > 0 {
                ProgressView(value: Double(progress.done), total: Double(progress.total))
                    .frame(width: 240)
                Text("Exporting \(progress.done) of \(progress.total) items…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
            Text("Every item, field and full-size photo, in a file you can import again.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Cancel", role: .cancel) { dismiss() }
        }
        .padding(24)
        .frame(minWidth: 300)
        .interactiveDismissDisabled()
        .presentationDetents([.medium])
#if os(iOS)
        .background { ShareSheetAnchor(content: $pendingShare) { dismiss() } }
#endif
        .task { await export() }
        .alert("Couldn't Create Backup", isPresented: $failed) {
            Button("OK", role: .cancel) { dismiss() }
        } message: {
            Text("The backup couldn't be created. Try again.")
        }
    }

    /// Cancelled with the sheet: the writer checks for cancellation between batches.
    private func export() async {
        let container = modelContext.container
        let catalogueID = catalogueID
        let (updates, continuation) = AsyncStream.makeStream(of: (Int, Int).self, bufferingPolicy: .bufferingNewest(1))
        let watcher = Task {
            for await (done, total) in updates { progress = (done, total) }
        }
        let task = Task.detached {
            let writer = DataFileWriter(modelContainer: container)
            let ids = try await writer.liveItemIDs(catalogueID: catalogueID)
            return try await writer.write(
                DataFileRequest(catalogueID: catalogueID, itemIDs: ids),
                onProgress: { done, total in continuation.yield((done, total)) })
        }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        continuation.finish()
        watcher.cancel()

        switch result {
        case .success(let url):
            guard !Task.isCancelled else {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                return
            }
#if os(macOS)
            do {
                try ExportSavePanel.save(url)
                dismiss()
            } catch {
                failed = true
            }
#else
            pendingShare = .file(url)
#endif
        case .failure(let error):
            if !(error is CancellationError) { failed = true }
        }
    }
}
