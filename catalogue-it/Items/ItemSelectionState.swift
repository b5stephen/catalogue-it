//
//  ItemSelectionState.swift
//  catalogue-it
//

import SwiftUI
import SwiftData

// MARK: - Item Selection State

/// Select mode for one catalogue's item list: whether it is on, what is picked, and the
/// background work Share and Delete start from it.
@MainActor
@Observable
final class ItemSelectionState {
    private(set) var isSelecting = false
    private(set) var selection = ItemSelection.none

    /// Rows done and the total while background work runs; `nil` when idle.
    private(set) var progress: (done: Int, total: Int)?
    /// Set only if the work is still running after ~500ms, so quick work never flashes the overlay.
    private(set) var showsProgress = false

    var isWorking: Bool { progress != nil }

    // MARK: Selecting

    func begin() { isSelecting = true }

    func end() {
        isSelecting = false
        selection = .none
    }

    func isSelected(_ item: CatalogueItem) -> Bool {
        selection.contains(item.persistentModelID)
    }

    func toggle(_ item: CatalogueItem) {
        selection = selection.toggled(item.persistentModelID)
    }

    func selectAll(_ fingerprint: FilterFingerprint) {
        selection = .matching(fingerprint, excluding: [])
    }

    func deselectAll() { selection = .none }

    func follow(_ fingerprint: FilterFingerprint) {
        let following = selection.following(fingerprint)
        if following != selection { selection = following }
    }

    func count(totalMatching: Int) -> Int {
        selection.count(totalMatching: totalMatching)
    }

    // MARK: Background work

    /// `chosen` defaults to the user's picks.
    func resolve(
        _ chosen: ItemSelection? = nil,
        container: ModelContainer,
        current: FilterFingerprint
    ) async -> [PersistentIdentifier] {
        let selection = chosen ?? selection
        return await run { _ in
            try await selection.resolve(in: container, current: current)
        } ?? []
    }

    /// The composer's input for `chosen` (default: the picks), `nil` if it comes to no items. The
    /// IDs are resolved off the main thread; only the first few items are loaded.
    func prepareExport(
        _ chosen: ItemSelection? = nil,
        format: ExportFormat? = nil,
        filters: ExportFilters? = nil,
        container: ModelContainer,
        context: ModelContext,
        current: FilterFingerprint
    ) async -> ExportRequest? {
        let ids = await resolve(chosen, container: container, current: current)
        guard !ids.isEmpty else { return nil }
        return ExportRequest(
            export: ExportItems(ids: ids, in: context),
            format: format ?? .defaultFormat(forItemCount: ids.count),
            filters: filters
        )
    }

    func softDelete(_ ids: [PersistentIdentifier], container: ModelContainer) async -> Bool {
        await setDeletedDate(.now, for: ids, container: container)
    }

    private func setDeletedDate(_ date: Date?, for ids: [PersistentIdentifier], container: ModelContainer) async -> Bool {
        await run { progress -> Void in
            let task = Task.detached(priority: .userInitiated) {
                try await ItemTrashActor(modelContainer: container).setDeletedDate(date, for: ids, onProgress: progress)
            }
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } != nil
    }

    // MARK: Bulk edits

    /// The last bulk edit, for the confirmation with its Undo button; cleared by the view.
    var bulkToast: BulkEditToast?
    /// Undo and redo writes run in order, after whatever came before them.
    private var replayQueue: Task<Void, Never>?

    /// Writes `transform` across `ids` as one undo step. Returns how many items changed, `nil`
    /// if it failed or other work was running.
    @discardableResult
    func bulkEdit(
        _ target: BulkEditTarget,
        of ids: [PersistentIdentifier],
        catalogueID: PersistentIdentifier,
        container: ModelContainer,
        undoManager: UndoManager?,
        actionName: String,
        transform: @escaping ItemBulkEditActor.Transform
    ) async -> Int? {
        await replayQueue?.value
        let changes = await run { progress in
            let task = Task.detached(priority: .userInitiated) {
                try await ItemBulkEditActor(modelContainer: container)
                    .apply(transform, to: target, of: ids, catalogueID: catalogueID, onProgress: progress)
            }
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        }
        guard let changes else { return nil }
        if !changes.isEmpty {
            Self.redrawRows()
            registerReplay(of: changes, restoringOld: true, target: target, catalogueID: catalogueID,
                           container: container, undoManager: undoManager, actionName: actionName)
            bulkToast = BulkEditToast(
                message: changes.count == 1
                    ? String(localized: "\(actionName) on 1 item")
                    : String(localized: "\(actionName) on \(changes.count) items"),
                actionName: actionName)
        }
        return changes.count
    }

    /// How many of `ids` `transform` would change, without writing.
    func countChanges(
        _ target: BulkEditTarget,
        of ids: [PersistentIdentifier],
        catalogueID: PersistentIdentifier,
        container: ModelContainer,
        transform: @escaping ItemBulkEditActor.Transform
    ) async -> Int {
        let task = Task.detached(priority: .userInitiated) {
            try await ItemBulkEditActor(modelContainer: container)
                .apply(transform, to: target, of: ids, catalogueID: catalogueID, dryRun: true).count
        }
        return (try? await task.value) ?? 0
    }

    /// Registers the step that writes back one side of `changes`; running it registers the
    /// other side, so undo and redo alternate. Registered synchronously in the undo callback,
    /// as `UndoManager` only files it as the redo there; the write itself follows on the actor.
    private func registerReplay(
        of changes: [PersistentIdentifier: BulkChange],
        restoringOld: Bool,
        target: BulkEditTarget,
        catalogueID: PersistentIdentifier,
        container: ModelContainer,
        undoManager: UndoManager?,
        actionName: String
    ) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { state in
            MainActor.assumeIsolated {
                state.registerReplay(of: changes, restoringOld: !restoringOld, target: target, catalogueID: catalogueID,
                                     container: container, undoManager: undoManager, actionName: actionName)
                state.replay(changes, restoringOld: restoringOld, target: target, catalogueID: catalogueID, container: container)
            }
        }
        undoManager.setActionName(actionName)
    }

    /// For tests: undo and redo return before their write lands.
    func waitForReplays() async {
        await replayQueue?.value
    }

    private func replay(
        _ changes: [PersistentIdentifier: BulkChange],
        restoringOld: Bool,
        target: BulkEditTarget,
        catalogueID: PersistentIdentifier,
        container: ModelContainer
    ) {
        bulkToast = nil
        let previous = replayQueue
        replayQueue = Task {
            await previous?.value
            let ids = Array(changes.keys)
            let task = Task.detached(priority: .userInitiated) {
                try await ItemBulkEditActor(modelContainer: container).apply(
                    { id, _ in restoringOld ? changes[id]?.old : changes[id]?.new },
                    to: target, of: ids, catalogueID: catalogueID)
            }
            _ = try? await task.value
            Self.redrawRows()
        }
    }

    /// The actor's save merges into the main context without going through the setters, so
    /// observation misses it and mounted rows keep showing the old values. The merge can land
    /// after the actor returns, so the rows redraw again once it has.
    private static func redrawRows() {
        ThumbnailCacheState.shared.invalidateAll()
        Task {
            try? await Task.sleep(for: .seconds(1))
            ThumbnailCacheState.shared.invalidateAll()
        }
    }

    /// Runs `work`, showing progress if it takes a while. `nil` if it failed.
    private func run<Result: Sendable>(
        _ work: @escaping @Sendable (@escaping @Sendable (Int, Int) -> Void) async throws -> Result
    ) async -> Result? {
        guard progress == nil else { return nil }
        progress = (done: 0, total: 0)
        let overlayDelay = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { showsProgress = true }
        }
        let (updates, continuation) = AsyncStream.makeStream(of: (Int, Int).self, bufferingPolicy: .bufferingNewest(1))
        let watcher = Task {
            for await (done, total) in updates { progress = (done: done, total: total) }
        }
        defer {
            continuation.finish()
            watcher.cancel()
            overlayDelay.cancel()
            showsProgress = false
            progress = nil
        }
        return try? await work { done, total in continuation.yield((done, total)) }
    }
}

// MARK: - Bulk Edit Toast

struct BulkEditToast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    /// Undo from the toast only while this is still the action on top.
    let actionName: String
}

