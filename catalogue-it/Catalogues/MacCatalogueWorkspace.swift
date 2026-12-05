//
//  MacCatalogueWorkspace.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData

// MARK: - Mac Catalogue Workspace

/// The detail column of the Mac window: one catalogue's items as a table, cards or gallery,
/// with the filter bar above and the inspector beside. Identity is per catalogue (the caller
/// sets `.id`), so filters and selection start fresh on a switch.
struct MacCatalogueWorkspace: View {
    @Bindable var catalogue: Catalogue

    @Environment(\.modelContext) private var modelContext
    @Environment(\.openWindow) private var openWindow
    @State private var pagination = ItemPaginationController()
    @State private var selection: Set<PersistentIdentifier> = []
    @State private var selectionState = ItemSelectionState()
    @State private var statusTab: StatusTab
    @State private var activeFlagIDs: Set<UUID> = []
    @State private var searchText = ""
    @State private var appliedSearchText = ""
    @AppStorage("mac.inspectorShown") private var showingInspector = true

    @State private var showingAddItem = false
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
            .onChange(of: selection) {
                photoIndex = 0
                if selection.isEmpty { isPreviewing = false }
            }
            .onChange(of: MacPreviewRequests.shared.pending, initial: true) { takePreviewRequest() }
            .focusedSceneValue(\.macWorkspace, workspaceActions)
            .overlay {
                if pagination.items.isEmpty && !pagination.isLoadingMore {
                    CatalogueEmptyStateView(
                        catalogue: catalogue,
                        statusTab: statusTab,
                        hasActiveFlags: !activeFlagIDs.isEmpty,
                        isFiltered: !appliedSearchText.isEmpty && pagination.hasAnyItems,
                        onAddItem: { showingAddItem = true }
                    )
                }
            }
            .safeAreaBar(edge: .top) { filterBar }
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
            .sheet(isPresented: $showingAddItem) {
                AddEditItemView(catalogue: catalogue, defaultStatusTab: statusTab)
                    .catalogueTint(catalogue)
            }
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
            newItem: { showingAddItem = true },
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
            Button("New Item", systemImage: "plus") { showingAddItem = true }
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
