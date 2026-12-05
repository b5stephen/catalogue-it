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
    @State private var pagination = ItemPaginationController()
    @State private var selection: Set<PersistentIdentifier> = []
    @State private var selectionState = ItemSelectionState()
    @State private var statusTab: StatusTab
    @State private var activeFlagIDs: Set<UUID> = []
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
    @State private var showingEditCatalogue = false
    @State private var showingStats = false
    @State private var showingRecentlyDeleted = false
    @State private var showingColumns = false
    @State private var exportRequest: ExportRequest?
    @State private var pendingDeletion: Set<PersistentIdentifier> = []
    @State private var isPreviewing = false
    @State private var photoIndex = 0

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
        return pagination.items.filter { selection.contains($0.persistentModelID) }
    }

    /// The card follows the selection, as Quick Look follows Finder's.
    private var previewItem: CatalogueItem? {
        isPreviewing ? selectedItems.first : nil
    }

    var body: some View {
        content
            .environment(\.macRecentlyAdded, recentlyAdded)
            .onCopyCommand(perform: copySelection)
            .onPasteCommand(of: [.fileURL, .image, .plainText], perform: paste)
            .dropDestination(for: ImportedPhoto.self) { photos, _ in
                takeDroppedPhotos(photos.map(\.data))
            } isTargeted: { targeted in
                withAnimation(.snappy(duration: 0.15)) { isDropTargeted = targeted }
            }
            .overlay { dropGlow }
            .overlay { previewOverlay }
            .onKeyPress(.space) {
                guard !selection.isEmpty else { return .ignored }
                togglePreview()
                return .handled
            }
            .onKeyPress(.escape) {
                guard isPreviewing else { return .ignored }
                togglePreview()
                return .handled
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                // The grids move by arrow, so they step photos with ⌥.
                guard isPreviewing,
                      catalogue.macViewMode == .table || press.modifiers.contains(.option)
                else { return .ignored }
                stepPhoto(press.key == .leftArrow ? -1 : 1)
                return .handled
            }
            .onChange(of: pagination.items.count) { selectPending() }
            .onChange(of: selection) {
                photoIndex = 0
                if selection.isEmpty { isPreviewing = false }
            }
            .onChange(of: MacPreviewRequests.shared.pending, initial: true) { takePreviewRequest() }
            .focusedSceneValue(\.macWorkspace, workspaceActions)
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
            .scrollEdgeEffectStyle(.soft, for: .top)
            .catalogueGround(catalogue, glow: true, inSplitView: false)
            .catalogueTint(catalogue)
            .navigationTitle(catalogue.name)
            .searchable(text: $searchText, placement: .toolbar, prompt: Text("Search \(catalogue.name)"))
            .toolbar { toolbarContent }
            .inspector(isPresented: $showingInspector) {
                MacItemInspector(catalogue: catalogue, items: selectedItems)
                    .inspectorColumnWidth(min: 260, ideal: 320, max: 480)
            }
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
            .sheet(isPresented: $showingEditCatalogue) {
                AddEditCatalogueView(catalogue: catalogue)
            }
            .sheet(isPresented: $showingStats) {
                CatalogueStatsView(catalogue: catalogue)
                    .catalogueTint(catalogue)
            }
            .sheet(isPresented: $showingRecentlyDeleted) {
                RecentlyDeletedView(catalogue: catalogue)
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
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        let showStatusChip = statusTab == .all || statusTabs.isEmpty
        switch catalogue.macViewMode {
        case .table:
            MacItemTable(
                catalogue: catalogue,
                items: pagination.items,
                selection: $selection,
                showStatusChip: showStatusChip,
                onRowAppear: loadMoreIfNeeded,
                onOpen: openInWindows,
                actions: actions
            )
            .scrollContentBackground(.hidden)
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

    @ViewBuilder
    private var previewOverlay: some View {
        if let item = previewItem {
            MacItemPreviewCard(
                catalogue: catalogue,
                item: item,
                photoIndex: $photoIndex,
                placement: .floating(
                    onClose: { togglePreview() },
                    onPopOut: { openInWindows([item.persistentModelID]) }
                )
            )
            .frame(width: 520)
            .frame(maxHeight: 680)
            // Thick material, not clear glass: the details have to read over a busy gallery.
            .background(.thickMaterial)
            .clipShape(.rect(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.22), radius: 30, y: 12)
            .padding(32)
            .transition(.scale(scale: 0.94).combined(with: .opacity))
        }
    }

    private func togglePreview() {
        withAnimation(.snappy(duration: 0.2)) { isPreviewing.toggle() }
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
    }

    /// A pop-out window sent its item back here.
    private func takePreviewRequest() {
        guard let id = MacPreviewRequests.shared.pending,
              let item = modelContext.registeredModel(for: id) as CatalogueItem?,
              item.catalogue == catalogue else { return }
        MacPreviewRequests.shared.pending = nil
        selection = [id]
        withAnimation(.snappy(duration: 0.2)) { isPreviewing = true }
    }

    private var workspaceActions: MacWorkspaceActions {
        MacWorkspaceActions(
            newItem: startEntry,
            duplicate: selection.isEmpty ? nil : { duplicate(selection) },
            viewMode: catalogue.macViewMode,
            setViewMode: { catalogue.macViewMode = $0 },
            toggleQuickLook: selection.isEmpty ? nil : { togglePreview() },
            openInWindow: selection.isEmpty ? nil : { openInWindows(selection) },
            isInspectorShown: showingInspector,
            toggleInspector: { withAnimation { showingInspector.toggle() } }
        )
    }

    /// Rows lay out lazily, so a row near the end coming into view pulls in the next page.
    private func loadMoreIfNeeded(_ item: CatalogueItem) {
        guard pagination.hasMore,
              pagination.items.suffix(15).contains(where: { $0.persistentModelID == item.persistentModelID })
        else { return }
        pagination.loadMore(context: modelContext)
    }

    private var actions: MacItemActions {
        MacItemActions(
            open: openInWindows,
            preview: { ids in
                selection = ids
                withAnimation(.snappy(duration: 0.2)) { isPreviewing = true }
            },
            share: share,
            duplicate: duplicate,
            delete: requestDelete
        )
    }

    // MARK: - Filter Bar

    @ViewBuilder
    private var filterBar: some View {
        HStack(spacing: 12) {
            if !statusTabs.isEmpty {
                StatusTabBar(tabs: statusTabs, colorHex: catalogue.colorHex, selection: $statusTab)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !flagFields.isEmpty {
                HStack(spacing: 6) {
                    FlagFilterToggles(flagFields: flagFields, activeFlagIDs: $activeFlagIDs)
                }
                .toggleStyle(FilterChipToggleStyle())
            }
            Spacer(minLength: 0)
            Text(countLabel)
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var countLabel: String {
        let total = pagination.totalCount
        let items = total == 1 ? String(localized: "1 item") : String(localized: "\(total) items")
        guard selection.count > 1 else { return items }
        return String(localized: "\(selection.count) of \(items) selected")
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button("New Item", systemImage: "plus", action: startEntry)
                .help("Add an item to \(catalogue.name)")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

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

        ToolbarItem(placement: .primaryAction) {
            sortMenu
        }

        ToolbarItem(placement: .primaryAction) {
            Button("Share", systemImage: "square.and.arrow.up") { share(selection) }
                .help(selection.isEmpty ? "Share every item shown" : "Share the selected items")
        }

        ToolbarItem(placement: .primaryAction) {
            Menu("More", systemImage: "ellipsis") {
                Button("Columns…", systemImage: "tablecells") { showingColumns = true }
                Divider()
                Button("Edit Catalogue…", systemImage: "pencil") { showingEditCatalogue = true }
                Button("Statistics", systemImage: "chart.bar") { showingStats = true }
                Button("Recently Deleted", systemImage: "trash") { showingRecentlyDeleted = true }
            }
            .popover(isPresented: $showingColumns, arrowEdge: .bottom) {
                MacColumnsEditor(catalogue: catalogue)
            }
            .help("More options")
        }

        ToolbarSpacer(.flexible)

        ToolbarItem(placement: .primaryAction) {
            Button("Inspector", systemImage: "sidebar.trailing") {
                withAnimation { showingInspector.toggle() }
            }
            .help(showingInspector ? "Hide the inspector" : "Show the inspector")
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

    private func createItems(fromPhotos photos: [Data]) {
        guard let items = try? ItemCreationService.createItems(
            fromPhotos: photos, in: catalogue, statusTab: statusTab,
            context: modelContext, undoManager: undoManager)
        else { return }
        select(Set(items.map(\.persistentModelID)))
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
        let items = selectedItems
        guard !items.isEmpty else { return [] }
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
        return [NSItemProvider(object: text as NSString)]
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

    /// A tab or flag can disappear when the field is edited, here or on another device.
    private func reconcileFilters() {
        let resolved = catalogue.resolvedStatusTab(statusTab)
        if resolved != statusTab { statusTab = resolved }
        let live = Set(flagFields.map(\.fieldID))
        if !activeFlagIDs.isSubset(of: live) { activeFlagIDs.formIntersection(live) }
    }
}

// MARK: - Filter Chip

/// Filled when on: the system's button-style toggle barely changes on a tinted bar.
private struct FilterChipToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            configuration.label
                .font(.callout.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .foregroundStyle(configuration.isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                .background(configuration.isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.tint.opacity(0.12)), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}
#endif
