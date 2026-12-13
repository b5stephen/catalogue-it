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
    func optimisePhotosConfirmation(
        isPresented: Binding<Bool>,
        count: Int,
        savedBytes: Int64,
        quality: PhotoQuality,
        perform: @escaping () -> Void,
        onDecline: (() -> Void)? = nil
    ) -> some View {
        let saving = savedBytes.formatted(.byteCount(style: .file))
        return confirmationDialog(
            "Optimise \(count) photos to \(quality.title)?",
            isPresented: isPresented,
            titleVisibility: .visible
        ) {
            Button("Optimise Photos", role: .destructive, action: perform)
            if let onDecline {
                Button("Not Now", role: .cancel, action: onDecline)
            } else {
                Button("Cancel", role: .cancel) {}
            }
        } message: {
            Text("Saves about \(saving) of iCloud storage. Full-size originals are replaced on every device and can't be restored.")
        }
    }
}
