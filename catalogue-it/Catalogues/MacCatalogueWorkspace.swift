//
//  MacCatalogueWorkspace.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData
import UniformTypeIdentifiers

// MARK: - Mac Catalogue Workspace

/// The detail column of the Mac window: one catalogue's items as a table, cards or gallery,
/// with the filter bar above and the inspector beside. Identity is per catalogue (the caller
/// sets `.id`), so filters and selection start fresh on a switch.
struct MacCatalogueWorkspace: View {
    @Bindable var catalogue: Catalogue

    @Environment(\.modelContext) private var modelContext
    @Environment(\.openWindow) private var openWindow
    @Environment(\.undoManager) private var undoManager
    @Environment(\.importAction) private var importAction
    @Environment(\.macQuickLookHost) private var quickLookHost
    @Environment(\.macDetailRouter) private var router
    @State private var pagination = ItemPaginationController()
    @State private var selection: Set<PersistentIdentifier> = []
    @State private var selectionState = ItemSelectionState()
    @State private var statusTab: StatusTab
    @State private var activeFlagIDs: Set<UUID> = []
    @State private var statusCounts: [StatusTab: Int] = [:]
    @State private var searchText = ""
    @State private var appliedSearchText = ""
    @AppStorage("mac.inspectorShown") private var showingInspector = true

    @State private var isEntering = false
    @State private var entryModel = MacEntryModel()
    /// Entry-row items, tinted for a moment so they can be found; other new items are selected.
    @State private var recentlyAdded: Set<PersistentIdentifier> = []
    /// Items just made, selected once the list has loaded them: the table drops IDs it has no row for.
    @State private var pendingSelection: Set<PersistentIdentifier> = []
    @State private var droppedPhotos: [Data] = []
    @State private var isDropTargeted = false
    @State private var showingStats = false
    @State private var showingColumns = false
    @State private var exportRequest: ExportRequest?
    @State private var pendingDeletion: Set<PersistentIdentifier> = []
    @State private var isPreviewing = false
    @State private var photoIndex = 0
    /// Space with several items selected previews them one at a time, in list order; empty
    /// when the card follows the selection.
    @State private var previewedSelection: [PersistentIdentifier] = []
    @State private var previewIndex = 0
    /// The card's Edit, waiting for the inspector to put the cursor in its first field.
    @State private var inspectorFocusRequested = false
    /// ⌘A in the table picks the loaded rows; past them, a bulk edit takes every matching item.
    @State private var selectsAllMatching = false
    @State private var setFieldRequest: MacSetFieldRequest?
    @State private var showingFindReplace = false
    @State private var showingPhotoImporter = false
    /// The table's outlined column, for Fill Down from the menu bar.
    @State private var activeColumnID: String?

    init(catalogue: Catalogue) {
        self.catalogue = catalogue
        _statusTab = State(initialValue: catalogue.defaultStatusTab)
    }

    private var fingerprint: FilterFingerprint {
        FilterFingerprint(
            catalogue: catalogue,
            statusTab: statusTab,
            activeFlagIDs: Array(activeFlagIDs),
            searchText: appliedSearchText
        )
    }

    private var statusTabs: [StatusTabDescriptor] { catalogue.statusTabDescriptors }
    private var flagFields: [FieldDefinition] { catalogue.flagFields }

    private var selectedItems: [CatalogueItem] {
        guard !selection.isEmpty else { return [] }
        let loaded = pagination.items.filter { selection.contains($0.persistentModelID) }
        // A re-sort can page the selected item out; the inspector still shows it.
        if loaded.isEmpty, selection.count == 1, let id = selection.first,
           let item = modelContext.registeredModel(for: id) as CatalogueItem? {
            return [item]
        }
        return loaded
    }

    /// The card follows the selection, as Quick Look follows Finder's, except while it steps
    /// through a previewed selection.
    private var previewItem: CatalogueItem? {
        guard isPreviewing else { return nil }
        guard previewedSelection.indices.contains(previewIndex) else { return selectedItems.first }
        let id = previewedSelection[previewIndex]
        return pagination.items.first { $0.persistentModelID == id } ?? modelContext.registeredModel(for: id)
    }

    /// The filter bar, the items and the status bar: everything left of the inspector.
    private var centre: some View {
        interactiveContent
            .contentMargins(.trailing, trailingOverlayInset, for: .scrollContent)
            .environment(\.macTrailingOverlayInset, trailingOverlayInset)
            .overlay {
                if pagination.items.isEmpty && !pagination.isLoadingMore && !isEntering {
                    CatalogueEmptyStateView(
                        catalogue: catalogue,
                        statusTab: statusTab,
                        hasActiveFlags: !activeFlagIDs.isEmpty,
                        isFiltered: !appliedSearchText.isEmpty && pagination.hasAnyItems,
                        onAddItem: startEntry
                    )
                }
            }
            .safeAreaBar(edge: .top) {
                VStack(spacing: 0) {
                    filterBar
                    if isEntering {
                        MacEntryRow(
                            catalogue: catalogue,
                            statusTab: statusTab,
                            model: entryModel,
                            onAdd: addEntry,
                            onClose: { withAnimation(.snappy(duration: 0.2)) { isEntering = false } }
                        )
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
            }
            .safeAreaBar(edge: .bottom) { statusBar }
            .scrollEdgeEffectStyle(.soft, for: .top)
    }

    private static let inspectorWidth: CGFloat = 320

    /// The toggle says whether the panel appears; a selection is what brings it up.
    private var isInspectorVisible: Bool { showingInspector && selectionCount > 0 }

    private var trailingOverlayInset: CGFloat { isInspectorVisible ? Self.inspectorWidth : 0 }

    var body: some View {
        // The panel floats over the items rather than taking an `.inspector` column, which
        // draws its own opaque background: the items run under it, inset to clear it at rest.
        centre.overlay(alignment: .trailing) {
            if isInspectorVisible {
                MacItemInspector(
                    catalogue: catalogue,
                    items: selectedItems,
                    count: selectionCount,
                    isAllMatching: selectsAllMatching,
                    bulkActions: bulkEditActions(for: selection),
                    onAppendNotes: { appendNotes($0, to: selection) },
                    onAddPhotos: { addPhotos($0, to: selection) },
                    onChoosePhotos: { showingPhotoImporter = true },
                    focusRequested: inspectorFocusRequested,
                    onFocusTaken: { inspectorFocusRequested = false }
                )
                .frame(width: Self.inspectorWidth)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: isInspectorVisible)
        .background { MacCatalogueWash(catalogue: catalogue) }
        .catalogueTint(catalogue)
        .navigationTitle(catalogue.name)
        .searchable(text: $searchText, placement: .toolbar, prompt: Text("Search"))
        .toolbar { toolbarContent }
        .onChange(of: previewItem?.persistentModelID, initial: true) { syncQuickLook() }
        // The card's key hints differ between the table and the grids.
        .onChange(of: catalogue.macViewMode) { syncQuickLook() }
        .onDisappear { if previewItem != nil { quickLookHost?.card = nil } }
        .onDeleteCommand { requestDelete(selection) }
        .task {
            pagination.reset(fingerprint: fingerprint, context: modelContext)
            PurgeService.purgeExpiredItems(for: catalogue, in: modelContext)
        }
        .onAppear { pagination.startObservingStoreChanges() }
        .onDisappear { pagination.stopObservingStoreChanges() }
        .onChange(of: fingerprint) { old, new in
            if !old.hasSameFilters(as: new) { selection.removeAll() }
            pagination.reset(fingerprint: new, context: modelContext)
        }
        .onChange(of: searchText) { _, newValue in
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                if newValue == searchText { appliedSearchText = newValue }
            }
        }
        .onChange(of: statusTabs) { reconcileFilters() }
        .onChange(of: flagFields.map(\.fieldID)) { reconcileFilters() }
        .sheet(isPresented: $showingColumns) {
            MacColumnsEditor(catalogue: catalogue)
        }
        .sheet(isPresented: $showingStats) {
            CatalogueStatsView(catalogue: catalogue)
                .catalogueTint(catalogue)
        }
        .sheet(item: $exportRequest) { request in
            ExportComposerView(catalogue: catalogue, request: request)
                .catalogueTint(catalogue)
        }
        .confirmationDialog(
            pendingDeletion.count == 1 ? "Delete 1 Item?" : "Delete \(pendingDeletion.count) Items?",
            isPresented: Binding(get: { !pendingDeletion.isEmpty }, set: { if !$0 { pendingDeletion = [] } }),
            titleVisibility: .visible
        ) {
            Button("Move to Recently Deleted", role: .destructive) { delete(pendingDeletion) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            droppedPhotos.count == 1 ? "Add 1 Photo" : "Add \(droppedPhotos.count) Photos",
            isPresented: Binding(get: { !droppedPhotos.isEmpty }, set: { if !$0 { droppedPhotos = [] } }),
            titleVisibility: .visible
        ) {
            let photos = droppedPhotos
            Button(photos.count == 1 ? "Create an Item" : "Create \(photos.count) Items") { createItems(fromPhotos: photos) }
            if let item = selectedItems.first {
                Button("Add to \(item.macTitle(in: catalogue))") { appendPhotos(photos, to: item) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each new item gets one photo as its cover.")
        }
        .overlay {
            if selectionState.showsProgress, let progress = selectionState.progress {
                ProgressOverlay(
                    current: progress.done,
                    total: progress.total,
                    preparingText: "Preparing…",
                    processingText: { current, total in "Processing \(current) of \(total) items…" }
                )
            }
        }
        .overlay(alignment: .bottom) { bulkToast }
        .sheet(item: $setFieldRequest) { request in
            MacSetFieldForm(definition: request.definition, count: request.count) { value in
                bulkSet(request.definition, value, on: request.ids)
            }
        }
        .sheet(isPresented: $showingFindReplace) { findReplaceSheet }
        .fileImporter(isPresented: $showingPhotoImporter, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            let images = urls.compactMap { url -> Data? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try? Data(contentsOf: url)
            }
            if !images.isEmpty { addPhotos(images, to: selection) }
        }
    }

    /// Split from `body` to keep each modifier chain within the type-checker's budget.
    private var interactiveContent: some View {
        content
            // Rows from another catalogue, brought here by spring-loading the sidebar.
            .dropDestination(for: MacItemDrag.self) { drags, _ in
                copyHere(drags.flatMap(\.ids))
            }
            .environment(\.macRecentlyAdded, recentlyAdded)
            .onCopyCommand(perform: copySelection)
            .onPasteCommand(of: [.fileURL, .image, .plainText], perform: paste)
            .dropDestination(for: ImportedPhoto.self) { photos, _ in
                takeDroppedPhotos(photos.map(\.data))
            } isTargeted: { targeted in
                withAnimation(.snappy(duration: 0.15)) { isDropTargeted = targeted }
            }
            .overlay { dropGlow }
            .environment(\.macPreviewKeys, MacPreviewKeyActions(stepItem: stepPreviewedItem, edit: editPreviewedItem))
            // The table takes these itself (`tableKeys`); here they would also reach a cell's
            // AppKit editor's keys first.
            .onKeyPress(.space) {
                guard !isTableMode, !selection.isEmpty else { return .ignored }
                togglePreview()
                return .handled
            }
            .onKeyPress(.escape) {
                guard !isTableMode, isPreviewing else { return .ignored }
                togglePreview()
                return .handled
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                // The grids move by arrow, so they step photos with ⌥.
                guard !isTableMode, isPreviewing, press.modifiers.contains(.option) else { return .ignored }
                stepPhoto(press.key == .leftArrow ? -1 : 1)
                return .handled
            }
            .onChange(of: pagination.items.count) { selectPending() }
            .task(id: fingerprint) { refreshStatusCounts() }
            .onChange(of: pagination.totalCount) {
                refreshStatusCounts()
                pruneSelection()
            }
            // Any save can move an item between tabs, including a background bulk write.
            .task {
                for await _ in NotificationCenter.default.notifications(named: ModelContext.didSave) {
                    refreshStatusCounts()
                }
            }
            .task {
                for await _ in NotificationCenter.default.notifications(named: .remoteChangesMerged) {
                    refreshStatusCounts()
                }
            }
            .onChange(of: selection) {
                photoIndex = 0
                if selection.isEmpty { isPreviewing = false }
                // Picking something else stops stepping through the old selection.
                if !previewedSelection.isEmpty, Set(previewedSelection) != selection { previewedSelection = [] }
                let all = selection.count > 1 && selection.count == pagination.items.count
                    && pagination.totalCount > selection.count
                if selectsAllMatching != all { selectsAllMatching = all }
            }
            .onChange(of: MacPreviewRequests.shared.pending, initial: true) { takePreviewRequest() }
            .focusedSceneValue(\.macWorkspace, workspaceActions)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        // Shown on a status tab too: the chip is how a row reads, not only a filter hint.
        let showStatusChip = true
        switch catalogue.macViewMode {
        case .table:
            MacItemTable(
                catalogue: catalogue,
                items: pagination.items,
                selection: $selection,
                showStatusChip: showStatusChip,
                onRowAppear: loadMoreIfNeeded,
                onOpen: openInWindows,
                actions: actions,
                keys: tableKeys
            )
        case .cards:
            MacItemCardsView(
                catalogue: catalogue,
                items: pagination.items,
                selection: $selection,
                showStatusChip: showStatusChip,
                onRowAppear: loadMoreIfNeeded,
                onOpen: openInWindows,
                actions: actions
            )
        case .gallery:
            MacItemGalleryView(
                catalogue: catalogue,
                items: pagination.items,
                selection: $selection,
                onRowAppear: loadMoreIfNeeded,
                onOpen: openInWindows,
                actions: actions
            )
        }
    }

    // MARK: - Quick Look

    /// The card is drawn by the window (`MacQuickLookHost`), so it can float over the sidebar
    /// too; this hands it over whenever the previewed item changes.
    private func syncQuickLook() {
        guard let host = quickLookHost else { return }
        guard let item = previewItem else {
            if host.card != nil { withAnimation(.snappy(duration: 0.2)) { host.card = nil } }
            return
        }
        let card: (Binding<CGSize>) -> AnyView = { offset in AnyView(previewCard(item, offset: offset)) }
        if host.card == nil {
            withAnimation(.snappy(duration: 0.2)) {
                host.openID = UUID()
                host.card = card
            }
        } else {
            host.card = card
        }
    }

    private func previewCard(_ item: CatalogueItem, offset: Binding<CGSize>) -> some View {
        MacItemPreviewCard(
            catalogue: catalogue,
            item: item,
            photoIndex: $photoIndex,
            placement: .floating(MacFloatingPreview(
                offset: offset,
                position: previewedSelection.count > 1
                    ? String(localized: "\(previewIndex + 1) of \(previewedSelection.count)") : nil,
                itemKeys: isTableMode ? "↑↓" : "←→↑↓",
                photoKeys: isTableMode ? "←→" : "⌥←→",
                onClose: closePreview,
                onEdit: { _ = editPreviewedItem() },
                onPopOut: { openInWindows([item.persistentModelID]) }
            ))
        )
        .frame(width: 520)
        .frame(maxHeight: 680)
        // Thick material, not clear glass: the details have to read over a busy gallery.
        .background(.thickMaterial)
        .clipShape(.rect(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.22), radius: 30, y: 12)
    }

    private func togglePreview() {
        if isPreviewing { closePreview() } else { openPreview() }
    }

    private func openPreview() {
        guard !selection.isEmpty else { return }
        let ordered = pagination.items.map(\.persistentModelID).filter(selection.contains)
        previewedSelection = ordered.count > 1 ? ordered : []
        previewIndex = 0
        photoIndex = 0
        withAnimation(.snappy(duration: 0.2)) { isPreviewing = true }
    }

    private func closePreview() {
        withAnimation(.snappy(duration: 0.2)) { isPreviewing = false }
        previewedSelection = []
    }

    /// Stops at the ends, as Quick Look does in Finder.
    private func stepPreviewedItem(_ step: Int) -> Bool {
        guard isPreviewing, previewedSelection.count > 1 else { return false }
        let next = min(max(previewIndex + step, 0), previewedSelection.count - 1)
        if next != previewIndex {
            previewIndex = next
            photoIndex = 0
        }
        return true
    }

    /// Closes the card and puts the cursor in the inspector, on the item the card was showing.
    private func editPreviewedItem() -> Bool {
        guard let item = previewItem else { return false }
        closePreview()
        selection = [item.persistentModelID]
        showingInspector = true
        inspectorFocusRequested = true
        return true
    }

    private func stepPhoto(_ step: Int) {
        guard let item = previewItem else { return }
        photoIndex = min(max(photoIndex + step, 0), max(item.photos.count - 1, 0))
    }

    /// Each in its own window; the inline card closes, as its item now has one.
    private func openInWindows(_ ids: Set<PersistentIdentifier>) {
        let ordered = pagination.items.map(\.persistentModelID).filter(ids.contains)
        for id in ordered.prefix(10) {
            openWindow(id: MacWindowID.item, value: id)
        }
        isPreviewing = false
        previewedSelection = []
    }

    /// A pop-out window sent its item back here.
    private func takePreviewRequest() {
        guard let id = MacPreviewRequests.shared.pending,
              let item = modelContext.registeredModel(for: id) as CatalogueItem?,
              item.catalogue == catalogue else { return }
        MacPreviewRequests.shared.pending = nil
        let edits = MacPreviewRequests.shared.editsPending
        MacPreviewRequests.shared.editsPending = false
        selection = [id]
        previewedSelection = []
        if edits {
            showingInspector = true
            inspectorFocusRequested = true
        } else {
            withAnimation(.snappy(duration: 0.2)) { isPreviewing = true }
        }
    }

    private var workspaceActions: MacWorkspaceActions {
        MacWorkspaceActions(
            newItem: startEntry,
            duplicate: selection.isEmpty ? nil : { duplicate(selection) },
            viewMode: catalogue.macViewMode,
            setViewMode: { catalogue.macViewMode = $0 },
            toggleQuickLook: selection.isEmpty ? nil : { togglePreview() },
            openInWindow: selection.isEmpty ? nil : { openInWindows(selection) },
            addPhotos: selection.isEmpty ? nil : { showingPhotoImporter = true },
            isInspectorShown: showingInspector,
            toggleInspector: { showingInspector.toggle() },
            showColumns: { showingColumns = true },
            editCatalogue: { router?.edit(catalogue) },
            showStatistics: { showingStats = true },
            showRecentlyDeleted: { router?.showRecentlyDeleted() },
            deleteCatalogue: { router?.requestDelete?(catalogue) },
            bulkEdit: selection.isEmpty ? nil : bulkEditActions(for: selection),
            findReplace: { showingFindReplace = true },
            fillDown: fillDownActiveColumn,
            moveToRecentlyDeleted: selection.isEmpty ? nil : { requestDelete(selection) },
            exportSelection: { share(selection) },
            hasSelection: !selection.isEmpty,
            stepStatusTab: statusTabs.count < 2 ? nil : { step in stepStatusTab(step) }
        )
    }

    /// The table's outlined column, down through the picked rows.
    private var fillDownActiveColumn: (() -> Void)? {
        guard isTableMode, selection.count > 1, !selectsAllMatching,
              let field = catalogue.macColumns.first(where: { $0.id == activeColumnID })?.field
        else { return nil }
        return { fillDown(field, in: selection) }
    }

    /// Wraps at the ends, as ⌃⇥ does between tabs elsewhere.
    private func stepStatusTab(_ step: Int) {
        let tabs = statusTabs.map(\.tab)
        guard let index = tabs.firstIndex(of: statusTab) else { return }
        statusTab = tabs[(index + step + tabs.count) % tabs.count]
    }

    /// Rows lay out lazily, so a row near the end coming into view pulls in the next page.
    private func loadMoreIfNeeded(_ item: CatalogueItem) {
        guard pagination.hasMore,
              pagination.items.suffix(15).contains(where: { $0.persistentModelID == item.persistentModelID })
        else { return }
        pagination.loadMore(context: modelContext)
    }

    private var isTableMode: Bool { catalogue.macViewMode == .table }

    /// The table is an AppKit first responder, so it hands these over rather than letting them
    /// reach the `onKeyPress` and copy/paste handlers the grids rely on.
    private var tableKeys: MacTableKeyActions {
        MacTableKeyActions(
            space: {
                guard !selection.isEmpty else { return false }
                togglePreview()
                return true
            },
            escape: {
                guard isPreviewing else { return false }
                togglePreview()
                return true
            },
            stepPhoto: { step in
                guard isPreviewing else { return false }
                stepPhoto(step)
                return true
            },
            stepItem: stepPreviewedItem,
            edit: editPreviewedItem,
            copy: copySelectionText,
            paste: { paste([]) },
            activeColumnChanged: { activeColumnID = $0 }
        )
    }

    private var actions: MacItemActions {
        MacItemActions(
            open: openInWindows,
            preview: { ids in
                selection = ids
                openPreview()
            },
            share: share,
            duplicate: duplicate,
            delete: requestDelete,
            bulkEdit: { bulkEditActions(for: $0) }
        )
    }

    // MARK: - Filter Bar

    @ViewBuilder
    private var filterBar: some View {
        HStack(spacing: 12) {
            if !statusTabs.isEmpty {
                MacSegmentedControl(
                    segments: statusTabs.map { MacSegment(value: $0.tab, label: $0.label, count: statusCounts[$0.tab]) },
                    selection: $statusTab
                )
                .accessibilityLabel("Status")
            }
            if !flagFields.isEmpty {
                HStack(spacing: 6) {
                    FlagFilterToggles(flagFields: flagFields, activeFlagIDs: $activeFlagIDs)
                }
                .toggleStyle(MacFilterTokenStyle())
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .padding(.trailing, trailingOverlayInset)
    }

    // MARK: - Status Bar

    private var statusBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 6) {
                if let sortLabel {
                    Text(sortLabel)
                    Text(verbatim: "·").accessibilityHidden(true)
                }
                Text(countLabel)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Spacer(minLength: 0)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.trailing, trailingOverlayInset)
            .frame(height: 26)
        }
    }

    private var sortLabel: String? {
        guard let column = catalogue.macColumns.first(where: { $0.sortKey == catalogue.sortFieldKey }) else { return nil }
        return catalogue.sortDirection == ItemSortDirection.ascending.rawValue
            ? String(localized: "Sorted by \(column.title), ascending")
            : String(localized: "Sorted by \(column.title), descending")
    }

    private var countLabel: String {
        let total = pagination.totalCount
        let items = total == 1 ? String(localized: "1 item") : String(localized: "\(total) items")
        guard selection.count > 1 else { return items }
        return String(localized: "\(selectionCount) of \(items) selected")
    }

    // MARK: - Toolbar

    /// The design's set, grouped so related buttons share a capsule. Catalogue-level commands
    /// (Columns, Edit, Statistics, Recently Deleted) live in the menu bar instead.
    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button("New Item", systemImage: "plus", action: startEntry)
                .help("Add an item to \(catalogue.name) (⌘N)")
        }

        ToolbarItem(placement: .primaryAction) {
            Picker("View", selection: $catalogue.macViewMode) {
                ForEach(MacItemViewMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.icon).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelStyle(.iconOnly)
            .help("Show items as a table, cards or gallery")
        }

        // One capsule: separate items each get their own glass.
        ToolbarItem(placement: .primaryAction) {
            ControlGroup {
                sortMenu
                Button("Share", systemImage: "square.and.arrow.up") { share(selection) }
                    .help(selection.isEmpty ? "Share every item shown" : "Share the selected items")
            }
        }

        ToolbarSpacer(.flexible)

        ToolbarItem(placement: .primaryAction) {
            // A toggle, drawn highlighted while on: with nothing selected the panel is hidden
            // either way, so the button is how to tell whether a click will bring it up.
            Toggle(isOn: $showingInspector) {
                Label("Inspector", systemImage: "info.circle")
            }
            .help(showingInspector
                  ? "Inspector on: selecting an item shows its details (⌥⌘I)"
                  : "Inspector off: selecting an item doesn't show its details (⌥⌘I)")
        }
    }

    private var sortMenu: some View {
        Menu("Sort", systemImage: "arrow.up.arrow.down") {
            Picker("Sort By", selection: Binding(
                get: { catalogue.sortFieldKey },
                set: { if catalogue.sortFieldKey != $0 { catalogue.sortFieldKey = $0 } }
            )) {
                ForEach(catalogue.macColumns) { column in
                    Text(column.title).tag(column.sortKey)
                }
            }
            .pickerStyle(.inline)
            Picker("Order", selection: Binding(
                get: { catalogue.sortDirection },
                set: { if catalogue.sortDirection != $0 { catalogue.sortDirection = $0 } }
            )) {
                Text("Ascending").tag(ItemSortDirection.ascending.rawValue)
                Text("Descending").tag(ItemSortDirection.descending.rawValue)
            }
            .pickerStyle(.inline)
        }
        .help("Sort items")
    }

    // MARK: - Actions

    /// With nothing selected, everything the filters show.
    private func share(_ ids: Set<PersistentIdentifier>) {
        let chosen: ItemSelection = ids.isEmpty ? .matching(fingerprint, excluding: []) : .items(ids)
        Task {
            exportRequest = await selectionState.prepareExport(
                chosen,
                container: modelContext.container,
                context: modelContext,
                current: fingerprint
            )
        }
    }

    private func requestDelete(_ ids: Set<PersistentIdentifier>) {
        guard !ids.isEmpty else { return }
        pendingDeletion = ids
    }

    private func delete(_ ids: Set<PersistentIdentifier>) {
        let container = modelContext.container
        Task {
            if await selectionState.softDelete(Array(ids), container: container) {
                selection.subtract(ids)
            }
        }
    }

    // MARK: - Bulk Edits

    /// An edit can move picked items out of the filter; they leave the selection with it.
    private func pruneSelection() {
        guard !selectsAllMatching, !selection.isEmpty else { return }
        let loaded = Set(pagination.items.map(\.persistentModelID))
        let kept = selection.intersection(loaded)
        if kept != selection { selection = kept }
    }

    private var selectionCount: Int {
        selectsAllMatching ? pagination.totalCount : selection.count
    }

    /// The items a bulk edit of `ids` takes: every matching one when all are picked.
    private func resolveBulk(_ ids: Set<PersistentIdentifier>) async -> [PersistentIdentifier] {
        guard selectsAllMatching, ids == selection else { return Array(ids) }
        return await selectionState.resolve(
            .matching(fingerprint, excluding: []), container: modelContext.container, current: fingerprint)
    }

    private func bulkEditActions(for ids: Set<PersistentIdentifier>) -> MacBulkEditActions {
        let isWholeSelection = ids == selection
        let count = isWholeSelection ? selectionCount : ids.count
        return MacBulkEditActions(
            catalogue: catalogue,
            count: count,
            flagState: { definition in
                let states = Set(pagination.items.lazy
                    .filter { ids.contains($0.persistentModelID) }
                    .map { $0.isOn(definition) })
                return states.count == 1 ? states.first : nil
            },
            set: { definition, value in bulkSet(definition, value, on: ids) },
            showSetField: { definition in
                setFieldRequest = MacSetFieldRequest(definition: definition, ids: ids, count: count)
            },
            fillDown: catalogue.macViewMode == .table && ids.count > 1 && !(selectsAllMatching && isWholeSelection)
                ? { definition in fillDown(definition, in: ids) } : nil
        )
    }

    private func bulkSet(_ definition: FieldDefinition, _ value: BulkFieldValue, on ids: Set<PersistentIdentifier>) {
        let name = definition.name
        let actionName: String
        switch value {
        case .bool(true): actionName = String(localized: "Turn On \(name)")
        case .bool(false): actionName = String(localized: "Turn Off \(name)")
        default: actionName = String(localized: "Set \(name)")
        }
        runBulk(.field(definition.fieldID), on: ids, actionName: actionName) { _, _ in value }
    }

    /// The topmost picked row's value, written to the rest.
    private func fillDown(_ definition: FieldDefinition, in ids: Set<PersistentIdentifier>) {
        let rows = pagination.items.filter { ids.contains($0.persistentModelID) }
        guard let top = rows.first else { return }
        let value = FieldValueDraft(item: top, definition: definition).bulkValue
        let rest = Set(rows.dropFirst().map(\.persistentModelID))
        runBulk(.field(definition.fieldID), on: rest, actionName: String(localized: "Fill Down \(definition.name)")) { _, _ in value }
    }

    private func appendNotes(_ text: String, to ids: Set<PersistentIdentifier>) {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        runBulk(.notes, on: ids, actionName: String(localized: "Append to Notes")) { _, current in
            guard let notes = current.text else { return .text(line) }
            return .text(notes + "\n" + line)
        }
    }

    private func runBulk(
        _ target: BulkEditTarget,
        on ids: Set<PersistentIdentifier>,
        actionName: String,
        transform: @escaping ItemBulkEditActor.Transform
    ) {
        let container = modelContext.container
        let catalogueID = catalogue.persistentModelID
        Task {
            let resolved = await resolveBulk(ids)
            guard !resolved.isEmpty else { return }
            await selectionState.bulkEdit(
                target, of: resolved, catalogueID: catalogueID, container: container,
                undoManager: undoManager, actionName: actionName, transform: transform)
        }
    }

    /// Photos go after each item's own; not an undo step, as adding photos to one item isn't.
    private func addPhotos(_ photos: [Data], to ids: Set<PersistentIdentifier>) {
        Task {
            for id in await resolveBulk(ids) {
                guard let item = modelContext.model(for: id) as? CatalogueItem, item.deletedDate == nil else { continue }
                _ = try? await ItemCreationService.appendPhotos(photos, to: item, in: catalogue, context: modelContext)
            }
        }
    }

    private var findReplaceSheet: some View {
        let ids = selection
        let scope = selection.isEmpty
            ? String(localized: "all \(pagination.totalCount) items shown")
            : selectionCount == 1 ? String(localized: "the selected item") : String(localized: "\(selectionCount) selected items")
        let container = modelContext.container
        let catalogueID = catalogue.persistentModelID
        return MacFindReplaceSheet(
            catalogue: catalogue,
            scope: scope,
            countMatches: { target, transform in
                let resolved = await findReplaceIDs(ids)
                return await selectionState.countChanges(
                    target, of: resolved, catalogueID: catalogueID, container: container, transform: transform)
            },
            onReplace: { target, _, transform in
                Task {
                    let resolved = await findReplaceIDs(ids)
                    guard !resolved.isEmpty else { return }
                    await selectionState.bulkEdit(
                        target, of: resolved, catalogueID: catalogueID, container: container,
                        undoManager: undoManager, actionName: String(localized: "Replace"), transform: transform)
                }
            }
        )
    }

    /// With nothing selected, everything the filters show.
    private func findReplaceIDs(_ ids: Set<PersistentIdentifier>) async -> [PersistentIdentifier] {
        guard ids.isEmpty else { return await resolveBulk(ids) }
        return (try? await ItemSelection.matching(fingerprint, excluding: [])
            .resolve(in: modelContext.container, current: fingerprint)) ?? []
    }

    @ViewBuilder
    private var bulkToast: some View {
        if let toast = selectionState.bulkToast {
            MacBulkToast(toast: toast) {
                if undoManager?.undoActionName == toast.actionName { undoManager?.undo() }
                selectionState.bulkToast = nil
            }
            .padding(.bottom, 38)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: toast.id) {
                try? await Task.sleep(for: .seconds(6))
                if selectionState.bulkToast?.id == toast.id {
                    withAnimation(.snappy) { selectionState.bulkToast = nil }
                }
            }
        }
    }

    // MARK: - Fast Entry

    private func startEntry() {
        withAnimation(.snappy(duration: 0.2)) { isEntering = true }
    }

    /// Refuses an item with nothing typed: defaults alone would make a blank row.
    private func addEntry(_ drafts: [FieldValueDraft]) -> Bool {
        let typed = drafts.contains { draft in
            switch draft.fieldType {
            case .text: !draft.textValue.isEmpty
            case .number: draft.numberValue != nil
            case .date: draft.dateValue != nil
            case .optionList, .boolean: false
            }
        }
        guard typed,
              let item = try? ItemCreationService.createItem(
                fieldDrafts: drafts, in: catalogue, context: modelContext, undoManager: undoManager)
        else { return false }
        highlight([item.persistentModelID])
        return true
    }

    private func duplicate(_ ids: Set<PersistentIdentifier>) {
        let sources = pagination.items.filter { ids.contains($0.persistentModelID) }
        guard !sources.isEmpty,
              let copies = try? ItemCreationService.duplicate(
                sources, in: catalogue, context: modelContext, undoManager: undoManager)
        else { return }
        select(Set(copies.map(\.persistentModelID)))
    }

    /// Items already in this catalogue are skipped: dragging within the table copies nothing.
    private func copyHere(_ ids: [PersistentIdentifier]) {
        let sources = ids.compactMap { modelContext.model(for: $0) as? CatalogueItem }
            .filter { $0.deletedDate == nil && $0.catalogue != nil && $0.catalogue != catalogue }
        guard !sources.isEmpty,
              let copies = try? ItemCreationService.copy(sources, to: catalogue, context: modelContext, undoManager: undoManager)
        else { return }
        select(Set(copies.map(\.persistentModelID)))
    }

    private func createItems(fromPhotos photos: [Data]) {
        Task {
            guard let items = try? await ItemCreationService.createItems(
                fromPhotos: photos, in: catalogue, statusTab: statusTab,
                context: modelContext, undoManager: undoManager),
                  !items.isEmpty
            else { return }
            select(Set(items.map(\.persistentModelID)))
        }
    }

    private func select(_ ids: Set<PersistentIdentifier>) {
        pendingSelection = ids
        selectPending()
    }

    private func selectPending() {
        guard !pendingSelection.isEmpty else { return }
        let loaded = pendingSelection.filter { id in pagination.items.contains { $0.persistentModelID == id } }
        guard !loaded.isEmpty else { return }
        selection = loaded
        pendingSelection.subtract(loaded)
    }

    private func appendPhotos(_ photos: [Data], to item: CatalogueItem) {
        Task {
            _ = try? await ItemCreationService.appendPhotos(photos, to: item, in: catalogue, context: modelContext)
        }
    }

    /// With one item selected, asks whether the photos go to it or make new items.
    private func takeDroppedPhotos(_ photos: [Data]) -> Bool {
        guard !photos.isEmpty else { return false }
        if selection.count == 1 {
            droppedPhotos = photos
        } else {
            createItems(fromPhotos: photos)
        }
        return true
    }

    private func highlight(_ ids: Set<PersistentIdentifier>) {
        recentlyAdded.formUnion(ids)
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation(.easeOut(duration: 0.6)) { recentlyAdded.subtract(ids) }
        }
    }

    @ViewBuilder
    private var dropGlow: some View {
        if isDropTargeted {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.tint.opacity(0.08))
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                Label(selection.count == 1 ? "Drop to create items or add to the selected item" : "Drop to create an item from each photo",
                      systemImage: "photo.badge.plus")
                    .font(.headline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: .capsule)
            }
            .padding(8)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    // MARK: - Pasteboard

    /// The selected rows as tab-separated text, visible columns in table order, under a header
    /// row so pasting them back here maps the columns by name.
    private func copySelection() -> [NSItemProvider] {
        copySelectionText().map { [NSItemProvider(object: $0 as NSString)] } ?? []
    }

    private func copySelectionText() -> String? {
        let items = selectedItems
        guard !items.isEmpty else { return nil }
        let chosen: [ExportColumn] = catalogue.visibleMacColumns.map { column in
            if let field = column.field { .field(field.fieldID) } else { .dateAdded }
        }
        let columns = SpreadsheetEncoding.columns(chosen, in: catalogue.fieldDefinitions)
        let style = SpreadsheetEncoding.Options().valueStyle
        var text = SpreadsheetEncoding.row(SpreadsheetEncoding.headerCells(for: columns), as: .tsv)
        for item in items {
            text += SpreadsheetEncoding.row(
                SpreadsheetEncoding.cells(for: item, columns: columns, photoCount: 0, style: style), as: .tsv)
        }
        return text
    }

    /// Image files or image data make items; text goes to the import sheet as spreadsheet rows.
    private func paste(_ providers: [NSItemProvider]) {
        let pasteboard = NSPasteboard.general
        let imageFiles = (pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingContentsConformToTypes: [UTType.image.identifier]]
        ) as? [URL]) ?? []
        let images = imageFiles.compactMap { try? Data(contentsOf: $0) }
        if !images.isEmpty {
            _ = takeDroppedPhotos(images)
        } else if pasteboard.string(forType: .string) == nil,
                  let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) {
            _ = takeDroppedPhotos([data])
        } else {
            importAction(.paste, into: .existing(catalogue.persistentModelID))
        }
    }

    /// What each segment would show with the current flags and search: a count per tab, each
    /// one `fetchCount` on the status index.
    private func refreshStatusCounts() {
        guard !statusTabs.isEmpty else { return }
        var counts: [StatusTab: Int] = [:]
        for descriptor in statusTabs {
            let tabFingerprint = FilterFingerprint(
                catalogue: catalogue,
                statusTab: descriptor.tab,
                activeFlagIDs: Array(activeFlagIDs),
                searchText: appliedSearchText
            )
            counts[descriptor.tab] = try? ItemQuery.matchingCount(fingerprint: tabFingerprint, context: modelContext)
        }
        if counts != statusCounts { statusCounts = counts }
    }

    /// A tab or flag can disappear when the field is edited, here or on another device.
    private func reconcileFilters() {
        let resolved = catalogue.resolvedStatusTab(statusTab)
        if resolved != statusTab { statusTab = resolved }
        let live = Set(flagFields.map(\.fieldID))
        if !activeFlagIDs.isSubset(of: live) { activeFlagIDs.formIntersection(live) }
    }
}
#endif
