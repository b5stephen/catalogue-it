//
//  MacCatalogueEditor.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData

// MARK: - Mac Catalogue Editor

/// A catalogue's settings in the window's main area: pages on the left, the chosen page on the
/// right. Edits are drafts until Save, as on iOS, through the same `CatalogueEditorModel`.
struct MacCatalogueEditor: View {
    @Bindable var model: CatalogueEditorModel
    let onClose: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @State private var page: Page? = .general
    @State private var showingIconPicker = false
    @State private var confirmingDiscard = false
    /// Per field, so an option typed on one page doesn't follow to the next.
    @State private var newOptionText = ""
    /// Set after saving a lower quality, while the offer to optimise existing photos shows.
    @State private var optimisationOffer: (count: Int, savedBytes: Int64)?
    @State private var offeringOptimisation = false

    enum Page: Hashable {
        case general
        case field(UUID)
        case tabBar
        case filterToggles
        case itemLayout
        case photoQuality
    }

    private var tint: Color {
        CataloguePalette(hex: model.color.toHex(), scheme: colorScheme, isSelected: false).tint
    }

    var body: some View {
        HStack(spacing: 0) {
            pageList
                .frame(width: 250)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(model.isEditing ? "Edit Catalogue" : "New Catalogue")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isSaving)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(model.isEditing ? "Save" : "Create", action: save)
                    .keyboardShortcut("s")
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canSave)
                    .help(saveHelp)
            }
        }
        .tint(tint)
        .onAppear { model.load(in: modelContext) }
        .task { await model.loadPhotoScan() }
        .onChange(of: page) { newOptionText = "" }
        .optimisePhotosConfirmation(
            isPresented: $offeringOptimisation,
            catalogueID: model.catalogue?.persistentModelID,
            count: optimisationOffer?.count ?? 0,
            savedBytes: optimisationOffer?.savedBytes ?? 0,
            quality: model.layoutOptions.photoQuality,
            perform: {
                model.startOptimising()
                onClose()
            },
            onDecline: onClose
        )
        // Dismissed some other way (Escape, a click outside): the catalogue is already saved.
        .onChange(of: offeringOptimisation) { _, showing in
            if !showing, optimisationOffer != nil { onClose() }
        }
        .sheet(isPresented: $showingIconPicker) {
            IconPickerView(selectedIcon: $model.icon, tint: model.color)
                .frame(minWidth: 480, minHeight: 560)
        }
        .confirmationDialog(
            "Delete \"\(model.pendingFieldDeletion?.fieldName ?? "")\"?",
            isPresented: Binding(
                get: { model.pendingFieldDeletion != nil },
                set: { if !$0 { model.pendingFieldDeletion = nil } }
            )
        ) {
            Button("Delete Field", role: .destructive) { model.confirmPendingFieldDeletion() }
            Button("Cancel", role: .cancel) { model.pendingFieldDeletion = nil }
        } message: {
            let n = model.pendingFieldDeletion?.itemCount ?? 0
            Text("This field contains data in \(n) item\(n == 1 ? "" : "s"). Deleting it will permanently remove that data when you save. You can still Cancel to keep the field.")
        }
        .confirmationDialog("Discard your changes?", isPresented: $confirmingDiscard) {
            Button("Discard Changes", role: .destructive, action: onClose)
            Button("Keep Editing", role: .cancel) {}
        }
        .overlay {
            if model.showsRecomputeOverlay, let progress = model.recomputeProgress {
                ProgressOverlay(
                    current: progress.current,
                    total: progress.total,
                    preparingText: "Updating catalogue…",
                    processingText: { current, total in "Updating \(current) of \(total) items…" }
                )
            }
        }
    }

    /// Why Save is disabled, when it is.
    private var saveHelp: String {
        if model.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "The catalogue needs a name.")
        }
        if model.hasUnnamedField { return String(localized: "Every field needs a name.") }
        if model.hasDuplicateFieldNames { return String(localized: "Field names must be unique.") }
        if model.fieldDefinitions.isEmpty { return String(localized: "A catalogue needs at least one field.") }
        return ""
    }

    // MARK: - Pages

    private var pageList: some View {
        List(selection: $page) {
            Label("General", systemImage: "info.circle")
                .tag(Page.general)

            Section("Fields") {
                ForEach(model.fieldDefinitions) { field in
                    MacEditorFieldRow(field: field, isDuplicate: isDuplicate(field))
                        .tag(Page.field(field.id))
                        .contextMenu {
                            Button("Delete Field", role: .destructive) { model.deleteField(withID: field.id) }
                        }
                }
                .onMove { model.moveFields(from: $0, to: $1) }

                Button(action: addField) {
                    Label("Add Field", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderless)
                // The menu bar's New Item is off while the editor is open.
                .keyboardShortcut("n")
                .help("Add a field (⌘N)")
            }

            Section("Item List") {
                Label("Tab Bar", systemImage: "rectangle.split.3x1")
                    .badge(Text(tabBarSummary))
                    .tag(Page.tabBar)
                Label("Filter Toggles", systemImage: "line.3.horizontal.decrease")
                    .badge(Text(filtersSummary))
                    .tag(Page.filterToggles)
                Label("Item Layout", systemImage: "list.bullet.rectangle")
                    .badge(Text(model.layoutOptions.detailLabelLayout.title))
                    .tag(Page.itemLayout)
            }

            Section("Photos") {
                Label("Photo Quality", systemImage: "photo")
                    .badge(Text(model.layoutOptions.photoQuality.title))
                    .tag(Page.photoQuality)
            }
        }
        .listStyle(.inset)
        .safeAreaInset(edge: .bottom, spacing: 0) { fieldButtons }
        // Delete removes the selected field, as in a Mac list.
        .onDeleteCommand {
            if case .field(let id) = page { model.deleteField(withID: id) }
        }
    }

    /// The Mac's +/− pair under a list.
    private var fieldButtons: some View {
        HStack(spacing: 2) {
            Button("Add Field", systemImage: "plus", action: addField)
                .help("Add a field")
            Button("Delete Field", systemImage: "minus") {
                if let id = selectedFieldID { model.deleteField(withID: id) }
            }
            .disabled(selectedFieldID == nil || model.fieldDefinitions.count <= 1)
            .help("Delete the selected field")
            Spacer()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .imageScale(.large)
        .frame(height: 28)
        .padding(.horizontal, 10)
        .background(.bar)
        .overlay(alignment: .top) { Rectangle().fill(.separator).frame(height: 1) }
    }

    private var selectedFieldID: UUID? {
        if case .field(let id) = page { id } else { nil }
    }

    private func isDuplicate(_ field: FieldDefinitionDraft) -> Bool {
        let name = field.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        return model.otherFieldNames(excluding: field.id).contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(name) == .orderedSame
        }
    }

    private var tabBarSummary: String {
        guard let id = FieldDefinitionValidation.statusFieldID(in: model.fieldDefinitions),
              let field = model.fieldDefinitions.first(where: { $0.id == id })
        else { return String(localized: "None") }
        return field.displayName
    }

    private var filtersSummary: String {
        let count = model.fieldDefinitions.count { FieldDefinitionValidation.resolvedRole(for: $0) == .flagFilter }
        return count == 0 ? String(localized: "None") : count.formatted()
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        switch page {
        case .general, nil:
            generalPage
        case .field(let id):
            if let index = model.fieldDefinitions.firstIndex(where: { $0.id == id }) {
                let field = model.fieldDefinitions[index]
                Form {
                    FieldSettingsSections(
                        draft: $model.fieldDefinitions[index],
                        newOptionText: $newOptionText,
                        isTypeLocked: field.existingDefinition != nil,
                        existingNames: model.otherFieldNames(excluding: id),
                        previewContext: model.fieldPreviewContext(for: id)
                    )
                }
                .formStyle(.grouped)
                .id(id)
            } else {
                ContentUnavailableView("No Field Selected", systemImage: "list.bullet")
            }
        case .tabBar:
            TabBarSettingsView(fields: $model.fieldDefinitions, showAllTab: $model.showAllTab,
                               colorHex: model.color.toHex())
                .formStyle(.grouped)
        case .filterToggles:
            FilterTogglesSettingsView(fields: $model.fieldDefinitions)
                .formStyle(.grouped)
        case .itemLayout:
            ItemLayoutSettingsView(layoutOptions: $model.layoutOptions)
                .formStyle(.grouped)
        case .photoQuality:
            PhotoQualitySettingsView(
                quality: $model.layoutOptions.photoQuality,
                existingPhotos: model.photoScan,
                savedQuality: model.savedPhotoQuality)
                .formStyle(.grouped)
        }
    }

    private var generalPage: some View {
        Form {
            MacCatalogueBasicsSection(model: model) { showingIconPicker = true }

            Section("Preview") {
                let preview = model.previewModel
                CataloguePreviewRow(model: preview, item: preview.items.first)
                    .mockScreen(tint: preview.tint)
                    .frame(maxWidth: 420)
                    .frame(maxWidth: .infinity)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Actions

    private func addField() {
        let field = FieldDefinitionDraft(name: "", fieldType: .text, priority: model.fieldDefinitions.count)
        model.fieldDefinitions.append(field)
        page = .field(field.id)
    }

    private func cancel() {
        if model.hasChanges { confirmingDiscard = true } else { onClose() }
    }

    private func save() {
        guard model.canSave else { return }
        Task {
            let offer = model.optimisationOffer
            await model.save(in: modelContext)
            if let offer {
                optimisationOffer = offer
                offeringOptimisation = true
            } else {
                onClose()
            }
        }
    }
}

// MARK: - Basics

/// Name, icon and colour: the editor's General page, and all New Catalogue asks for.
private struct MacCatalogueBasicsSection: View {
    @Bindable var model: CatalogueEditorModel
    let onChangeIcon: () -> Void

    var body: some View {
        Section {
            TextField("Name", text: $model.name, prompt: Text("Required"))
            LabeledContent("Icon") {
                HStack(spacing: 12) {
                    CatalogueIconView(icon: model.icon, color: model.color, size: 22, tileCornerRadius: 8)
                        .frame(width: 40, height: 40)
                    Button("Change…", action: onChangeIcon)
                }
            }
            LabeledContent("Colour") {
                MacColorSwatches(color: $model.color)
            }
        }
    }
}

// MARK: - New Catalogue Sheet

/// The first step of a new catalogue: the basics, then the editor opens on it for its fields.
struct MacNewCatalogueSheet: View {
    let onCreate: (Catalogue) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var model: CatalogueEditorModel
    @State private var showingIconPicker = false

    init(nextPriority: Int, existingColorHexes: [String], onCreate: @escaping (Catalogue) -> Void) {
        self.onCreate = onCreate
        _model = State(initialValue: CatalogueEditorModel(
            nextPriority: nextPriority, existingColorHexes: existingColorHexes))
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("New Catalogue")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .top], 20)
            Form {
                MacCatalogueBasicsSection(model: model) { showingIconPicker = true }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            Text("Next, you'll choose its fields.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create") {
                    Task {
                        guard let catalogue = await model.save(in: modelContext) else { return }
                        dismiss()
                        onCreate(catalogue)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canSave)
            }
            .padding(20)
        }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { model.load(in: modelContext) }
        .sheet(isPresented: $showingIconPicker) {
            IconPickerView(selectedIcon: $model.icon, tint: model.color)
                .frame(minWidth: 480, minHeight: 560)
        }
    }
}

// MARK: - Field Row

private struct MacEditorFieldRow: View {
    let field: FieldDefinitionDraft
    let isDuplicate: Bool

    private var isUnnamed: Bool {
        field.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(spacing: 8) {
            FieldTypeTile(symbol: field.tileSymbol, color: field.fieldType.color)
                .scaleEffect(0.8)
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(isUnnamed ? String(localized: "Untitled Field") : field.displayName)
                    .foregroundStyle(isUnnamed ? .secondary : .primary)
                    .lineLimit(1)
                Text(field.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if isUnnamed || isDuplicate {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(isUnnamed ? "Every field needs a name." : "Field names must be unique.")
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Colour Swatches

/// The catalogue palette in one row, then a well for anything else.
private struct MacColorSwatches: View {
    @Binding var color: Color

    private var currentHex: String { color.toHex() }
    private var isCustom: Bool {
        !CatalogueColorSuggester.palette.contains { $0.caseInsensitiveCompare(currentHex) == .orderedSame }
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(CatalogueColorSuggester.palette, id: \.self) { hex in
                let isSelected = !isCustom && hex.caseInsensitiveCompare(currentHex) == .orderedSame
                Button {
                    color = Color(hex: hex)
                } label: {
                    Circle()
                        .fill(Color(hex: hex))
                        .frame(width: 18, height: 18)
                        .overlay {
                            if isSelected {
                                Circle().stroke(.primary.opacity(0.6), lineWidth: 2).padding(-3)
                            }
                        }
                        .frame(width: 24, height: 24)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            ColorPicker("Custom Colour", selection: $color, supportsOpacity: false)
                .labelsHidden()
        }
    }
}
#endif
