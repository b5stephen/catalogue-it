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

    var body: some View {
        content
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
                MacInspectorPlaceholder(items: selectedItems, catalogue: catalogue)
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
        switch catalogue.macViewMode {
        case .table, .cards, .gallery:
            MacItemTable(
                catalogue: catalogue,
                items: pagination.items,
                selection: $selection,
                showStatusChip: statusTab == .all || statusTabs.isEmpty,
                onRowAppear: loadMoreIfNeeded,
                onOpen: { _ in showingInspector = true },
                actions: actions
            )
            .scrollContentBackground(.hidden)
        }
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
            open: { _ in showingInspector = true },
            preview: { _ in },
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
                .toggleStyle(.button)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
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

// MARK: - Inspector Placeholder

/// Stands in until the editable inspector lands.
private struct MacInspectorPlaceholder: View {
    let items: [CatalogueItem]
    let catalogue: Catalogue

    var body: some View {
        if items.isEmpty {
            ContentUnavailableView("No Selection", systemImage: "sidebar.trailing", description: Text("Select an item to see its details."))
        } else if items.count > 1 {
            ContentUnavailableView("\(items.count) Items Selected", systemImage: "square.stack")
        } else if let item = items.first {
            Form {
                ForEach(catalogue.sortedFieldDefinitions) { definition in
                    LabeledContent(definition.name, value: item.displayValue(for: definition))
                }
            }
            .formStyle(.grouped)
        }
    }
}
#endif
