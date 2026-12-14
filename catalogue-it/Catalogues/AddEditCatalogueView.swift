//
//  AddEditCatalogueView.swift
//  catalogue-it
//
//  Created by Stephen Denekamp on 20/02/2026.
//

import SwiftUI
import SwiftData

/// The catalogue editor as a sheet, on iOS. The Mac edits in the window (`MacCatalogueEditor`).
struct AddEditCatalogueView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var model: CatalogueEditorModel
    @State private var showingIconPicker = false
    @State private var showingAddField = false
    @State private var showingPreview = false
    @State private var isReorderingFields = false
    /// Set after saving a lower quality, while the offer to optimise existing photos shows.
    @State private var optimisationOffer: (count: Int, savedBytes: Int64)?
    @State private var offeringOptimisation = false

    init(catalogue: Catalogue? = nil, nextPriority: Int = 0, existingColorHexes: [String] = []) {
        _model = State(initialValue: CatalogueEditorModel(
            catalogue: catalogue, nextPriority: nextPriority, existingColorHexes: existingColorHexes))
    }

    var body: some View {
        NavigationStack {
            Form {
                CatalogueHeaderSection(
                    name: $model.name,
                    icon: model.icon,
                    color: $model.color,
                    onChangeIcon: { showingIconPicker = true }
                )

                CataloguePreviewSection(model: model.previewModel) { showingPreview = true }

                // MARK: - Field Definitions Section
                Section {
                    ForEach($model.fieldDefinitions) { $field in
                        FieldDefinitionRow(
                            field: $field,
                            otherFieldNames: model.otherFieldNames(excluding: field.id),
                            previewContext: model.fieldPreviewContext(for: field.id),
                            onDelete: { model.deleteField(withID: field.id) }
                        )
                    }
                    .onDelete { model.deleteFields(at: $0) }
                    .onMove { model.moveFields(from: $0, to: $1) }

                    if !isReorderingFields {
                        Button {
                            showingAddField = true
                        } label: {
                            Label("Add Field", systemImage: "plus.circle.fill")
                        }
                    }
                } header: {
                    HStack {
                        Text("Fields")
                        Spacer()
                        // A mode, not the resting state: edit mode suppresses the rows' swipe actions. Stays
                        // visible with one field left, so there's always a way out.
                        if model.fieldDefinitions.count > 1 || isReorderingFields {
                            Button(isReorderingFields ? "Done" : "Reorder") {
                                withAnimation { isReorderingFields.toggle() }
                            }
                            .font(.caption)
                            .textCase(nil)
                        }
                    }
                } footer: {
                    if model.hasDuplicateFieldNames {
                        Text("Field names must be unique.")
                            .foregroundStyle(.red)
                    }
                }

                ItemListSettingsSection(
                    fields: $model.fieldDefinitions,
                    showAllTab: $model.showAllTab,
                    layoutOptions: $model.layoutOptions,
                    colorHex: model.color.toHex()
                )

                Section {
                    NavigationLink {
                        PhotoQualitySettingsView(
                            quality: $model.layoutOptions.photoQuality,
                            existingPhotos: model.photoScan,
                            savedQuality: model.savedPhotoQuality)
                    } label: {
                        SettingsSummaryLabel(
                            title: "Photo Quality",
                            value: model.layoutOptions.photoQuality.title,
                            systemImage: "photo.fill",
                            tint: .teal
                        )
                    }
                } header: {
                    Text("Photos")
                } footer: {
                    Text("How much detail photos keep, and how much iCloud storage they use.")
                }
            }
#if os(iOS)
            .environment(\.editMode, .constant(isReorderingFields ? .active : .inactive))
#endif
            .navigationTitle(model.isEditing ? "Edit Catalogue" : "New Catalogue")
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                        .disabled(model.isSaving)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button(model.isEditing ? "Save" : "Create", systemImage: "checkmark") {
                        Task {
                            let offer = model.optimisationOffer
                            await model.save(in: modelContext)
                            if let offer {
                                optimisationOffer = offer
                                offeringOptimisation = true
                            } else {
                                dismiss()
                            }
                        }
                    }
                    .disabled(!model.canSave)
                }

#if os(iOS)
                ToolbarItem(placement: .principal) {
                    CatalogueIconView(icon: model.icon, color: model.color, size: 17, tileCornerRadius: 6)
                        .frame(width: 28, height: 28)
                }
#endif
            }
            .navigationDestination(isPresented: $showingPreview) {
                CataloguePreviewView(model: model.previewModel)
            }
            .sheet(isPresented: $showingIconPicker) {
                IconPickerView(selectedIcon: $model.icon, tint: model.color)
            }
            .sheet(isPresented: $showingAddField) {
                FieldEditorView(
                    existingNames: model.fieldDefinitions.map(\.name),
                    previewContext: model.fieldPreviewContext(for: nil)
                ) { field in
                    model.fieldDefinitions.append(field)
                }
            }
            .confirmationDialog(
                "Delete \"\(model.pendingFieldDeletion?.fieldName ?? "")\"?",
                isPresented: Binding(
                    get: { model.pendingFieldDeletion != nil },
                    set: { if !$0 { model.pendingFieldDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete Field", role: .destructive) { model.confirmPendingFieldDeletion() }
                Button("Cancel", role: .cancel) { model.pendingFieldDeletion = nil }
            } message: {
                let n = model.pendingFieldDeletion?.itemCount ?? 0
                Text("This field contains data in \(n) item\(n == 1 ? "" : "s"). Deleting it will permanently remove that data when you save. You can still Cancel to keep the field.")
            }
            .onAppear {
                model.load(in: modelContext)
            }
            .task { await model.loadPhotoScan() }
            .optimisePhotosConfirmation(
                isPresented: $offeringOptimisation,
                catalogueID: model.catalogue?.persistentModelID,
                count: optimisationOffer?.count ?? 0,
                savedBytes: optimisationOffer?.savedBytes ?? 0,
                quality: model.layoutOptions.photoQuality,
                perform: {
                    model.startOptimising()
                    dismiss()
                },
                onDecline: { dismiss() }
            )
            // Dismissed some other way (a tap outside the popover on iPad): already saved.
            .onChange(of: offeringOptimisation) { _, showing in
                if !showing, optimisationOffer != nil { dismiss() }
            }
            // A swipe-down or tap outside would silently drop edits.
            .interactiveDismissDisabled(model.hasChanges)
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
        // The pick, not the saved colour, so the form follows the colour as it changes.
        .tint(CataloguePalette(hex: model.color.toHex(), scheme: colorScheme, isSelected: false).tint)
    }
}

// MARK: - Preview

#Preview("New Catalogue") {
    AddEditCatalogueView()
        .modelContainer(for: Catalogue.self, inMemory: true)
}
