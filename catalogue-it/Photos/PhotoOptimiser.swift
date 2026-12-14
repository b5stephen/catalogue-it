//
//  PhotoOptimiser.swift
//  catalogue-it
//

import SwiftUI
import SwiftData

// MARK: - Photo Optimiser

/// Owns the one optimise run at a time, so it keeps going, and its progress stays visible, after
/// the sheet that started it closes.
@MainActor @Observable
final class PhotoOptimiser {
    static let shared = PhotoOptimiser()
    /// Set once at launch.
    static var container: ModelContainer?

    struct Run: Equatable {
        let catalogueID: PersistentIdentifier
        let quality: PhotoQuality
        let total: Int
        var done = 0
        var result = PhotoOptimisationResult()
        var isFinished = false
    }

    private(set) var run: Run?
    private var task: Task<Void, Never>?

    var isRunning: Bool { task != nil }

    func run(for catalogueID: PersistentIdentifier) -> Run? {
        run?.catalogueID == catalogueID ? run : nil
    }

    /// `photoCount` sizes the progress bar; the run walks whatever photos it finds.
    func start(catalogueID: PersistentIdentifier, quality: PhotoQuality, photoCount: Int) {
        guard task == nil, let container = Self.container else { return }
        run = Run(catalogueID: catalogueID, quality: quality, total: photoCount)
        let actor = PhotoStorageActor(modelContainer: container)
        // Detached: a ModelActor runs on the calling task's thread, which here is main.
        task = Task.detached(priority: .utility) { [weak self] in
            let result = try? await actor.optimise(catalogueID: catalogueID, to: quality) { done, result in
                Task { @MainActor in self?.update(done: done, result: result) }
            }
            await self?.finish(result)
        }
    }

    /// Photos already rewritten stay rewritten.
    func stop() {
        task?.cancel()
    }

    func scan(catalogueID: PersistentIdentifier) async -> PhotoStorageScan? {
        guard let container = Self.container else { return nil }
        let actor = PhotoStorageActor(modelContainer: container)
        return await Task.detached(priority: .userInitiated) {
            try? await actor.scan(catalogueID: catalogueID)
        }.value
    }

    private func update(done: Int, result: PhotoOptimisationResult) {
        guard var current = run, !current.isFinished, done > current.done else { return }
        current.done = done
        current.result = result
        run = current
    }

    private func finish(_ result: PhotoOptimisationResult?) {
        task = nil
        guard var current = run else { return }
        if let result { current.result = result }
        current.isFinished = true
        run = current
    }
}

// MARK: - Offer

extension PhotoStorageScan {
    /// Below this, offering to optimise isn't worth a one-way rewrite.
    static let minimumSaving: Int64 = 1_000_000

    /// What optimising to `quality` would save, if enough to offer.
    func offer(for quality: PhotoQuality) -> (count: Int, savedBytes: Int64)? {
        let estimate = optimisation(to: quality)
        guard estimate.count > 0, estimate.savedBytes >= Self.minimumSaving else { return nil }
        return estimate
    }
}

// MARK: - Confirmation

extension View {
    /// The one-way warning every way into Optimise goes through. `perform` runs on Optimise,
    /// `onDecline` on the other choice (when given, it is labelled "Not Now" instead of Cancel).
    /// With a `catalogueID` it also offers a full backup first, then asks again.
    func optimisePhotosConfirmation(
        isPresented: Binding<Bool>,
        catalogueID: PersistentIdentifier?,
        count: Int,
        savedBytes: Int64,
        quality: PhotoQuality,
        perform: @escaping () -> Void,
        onDecline: (() -> Void)? = nil
    ) -> some View {
        modifier(OptimiseConfirmation(
            isPresented: isPresented, catalogueID: catalogueID, count: count, savedBytes: savedBytes,
            quality: quality, perform: perform, onDecline: onDecline))
    }
}

/// `isPresented` stays true while the backup runs, so a caller that closes when the question is
/// answered (the editors) stays open until Optimise or the other choice is picked.
private struct OptimiseConfirmation: ViewModifier {
    @Binding var isPresented: Bool
    let catalogueID: PersistentIdentifier?
    let count: Int
    let savedBytes: Int64
    let quality: PhotoQuality
    let perform: () -> Void
    let onDecline: (() -> Void)?

    @State private var showsDialog = false
    @State private var backingUp = false

    func body(content: Content) -> some View {
        let saving = savedBytes.formatted(.byteCount(style: .file))
        content
            .onChange(of: isPresented, initial: true) { _, presented in
                if presented, !backingUp { showsDialog = true }
            }
            .onChange(of: showsDialog) { _, showing in
                // Dismissed without a choice, as by a tap outside.
                if !showing, !backingUp { isPresented = false }
            }
            .confirmationDialog(
                "Optimise \(count) photos to \(quality.title)?",
                isPresented: $showsDialog,
                titleVisibility: .visible
            ) {
                Button("Optimise Photos", role: .destructive) {
                    isPresented = false
                    perform()
                }
                if catalogueID != nil {
                    Button("Export a Backup First") { backingUp = true }
                }
                if let onDecline {
                    Button("Not Now", role: .cancel) {
                        isPresented = false
                        onDecline()
                    }
                } else {
                    Button("Cancel", role: .cancel) { isPresented = false }
                }
            } message: {
                Text("Saves about \(saving) of iCloud storage. Full-size originals are replaced on every device and can't be restored.")
            }
            .sheet(isPresented: $backingUp, onDismiss: { showsDialog = true }) {
                if let catalogueID {
                    CatalogueBackupSheet(catalogueID: catalogueID)
                }
            }
    }
}
