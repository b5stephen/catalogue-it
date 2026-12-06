//
//  MacBulkEdit.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData
import UniformTypeIdentifiers

// MARK: - Draft Value

extension FieldValueDraft {
    var bulkValue: BulkFieldValue {
        switch fieldType {
        case .text, .optionList: BulkFieldValue.text(textValue).normalized
        case .number: .number(numberValue)
        case .date: .date(dateValue)
        case .boolean: .bool(boolValue)
        }
    }
}

// MARK: - Bulk Edit Actions

/// What the Item menu and a row's context menu can change across a set of items.
struct MacBulkEditActions {
    let catalogue: Catalogue
    let count: Int
    /// Whether every one of the items has the flag on; `nil` when they differ.
    var flagState: (FieldDefinition) -> Bool?
    var set: (FieldDefinition, BulkFieldValue) -> Void
    var showSetField: (FieldDefinition) -> Void
    /// `nil` unless two or more rows are picked in the table.
    var fillDown: ((FieldDefinition) -> Void)?

    var statusOptions: [String] {
        guard let status = catalogue.statusField, status.fieldType == .optionList else { return [] }
        return status.optionListOptions?.options ?? []
    }

    var booleanFields: [FieldDefinition] {
        catalogue.sortedFieldDefinitions.filter { $0.fieldType == .boolean }
    }

    var editableFields: [FieldDefinition] {
        catalogue.sortedFieldDefinitions.filter { $0.fieldType != .boolean }
    }

    /// Turns the flag off only when every item has it, as Finder's tags do.
    func toggle(_ definition: FieldDefinition) {
        set(definition, .bool(flagState(definition) != true))
    }
}

// MARK: - Bulk Edit Menu

/// The same items in the Item menu and the context menu. Shortcuts are given in the menu bar,
/// where they work; a context menu only shows them.
struct MacBulkEditMenu: View {
    let actions: MacBulkEditActions

    var body: some View {
        if let status = actions.catalogue.statusField, !actions.statusOptions.isEmpty {
            Menu(status.name) {
                ForEach(Array(actions.statusOptions.enumerated()), id: \.offset) { index, option in
                    Button(option) { actions.set(status, .text(option)) }
                        .modifier(DigitShortcut(index: index, modifiers: .control))
                }
            }
        }
        if !actions.booleanFields.isEmpty {
            Menu("Flags") {
                ForEach(Array(actions.booleanFields.enumerated()), id: \.element.fieldID) { index, field in
                    let state = actions.flagState(field)
                    Toggle(field.name, isOn: Binding(get: { state == true }, set: { _ in actions.toggle(field) }))
                        .modifier(DigitShortcut(index: index, modifiers: [.control, .option]))
                }
            }
        }
        Menu("Set Field") {
            ForEach(actions.editableFields) { field in
                Button("\(field.name)…") { actions.showSetField(field) }
            }
        }
        if let fillDown = actions.fillDown {
            Menu("Fill Down") {
                ForEach(actions.editableFields + actions.booleanFields) { field in
                    Button(field.name) { fillDown(field) }
                }
            }
        }
    }
}

/// ⌃1 to ⌃9 for the first nine; the rest have none.
private struct DigitShortcut: ViewModifier {
    let index: Int
    let modifiers: EventModifiers

    func body(content: Content) -> some View {
        if index < 9 {
            content.keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: modifiers)
        } else {
            content
        }
    }
}

// MARK: - Set Field

/// One field's editor and an Apply button, for a sheet or the multi-item inspector's popover.
struct MacSetFieldForm: View {
    let definition: FieldDefinition
    let count: Int
    let onApply: (BulkFieldValue) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: FieldValueDraft

    init(definition: FieldDefinition, count: Int, onApply: @escaping (BulkFieldValue) -> Void) {
        self.definition = definition
        self.count = count
        self.onApply = onApply
        _draft = State(initialValue: FieldValueDraft(fieldDefinition: definition, fieldType: definition.fieldType))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(count == 1 ? "Set \(definition.name)" : "Set \(definition.name) on \(count) Items")
                .font(.headline)
            Form {
                FieldInputView(label: definition.name, draft: $draft)
                    .onSubmit(apply)
            }
            .formStyle(.columns)
            Text("Leave it empty to clear the field.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply", action: apply)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func apply() {
        onApply(draft.bulkValue)
        dismiss()
    }
}

/// The field a Set Field sheet edits.
struct MacSetFieldRequest: Identifiable {
    let definition: FieldDefinition
    let ids: Set<PersistentIdentifier>
    let count: Int

    var id: UUID { definition.fieldID }
}

// MARK: - Find & Replace

struct MacFindReplaceSheet: View {
    let catalogue: Catalogue
    /// "3 selected items" or "all 412 items shown".
    let scope: String
    let countMatches: (BulkEditTarget, @escaping ItemBulkEditActor.Transform) async -> Int
    let onReplace: (BulkEditTarget, String, @escaping ItemBulkEditActor.Transform) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var target: BulkEditTarget?
    @State private var find = ""
    @State private var replacement = ""
    @State private var matchesCase = false
    @State private var matchCount: Int?

    private var textFields: [FieldDefinition] {
        catalogue.sortedFieldDefinitions.filter { $0.fieldType == .text }
    }

    private var transform: ItemBulkEditActor.Transform {
        let find = find, replacement = replacement
        let options: String.CompareOptions = matchesCase ? [] : [.caseInsensitive]
        return { _, current in
            guard let text = current.text, text.range(of: find, options: options) != nil else { return nil }
            return .text(text.replacingOccurrences(of: find, with: replacement, options: options))
        }
    }

    private struct CountKey: Equatable {
        let target: BulkEditTarget?
        let find: String
        let replacement: String
        let matchesCase: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Find & Replace")
                .font(.headline)
            Form {
                Picker("In", selection: $target) {
                    ForEach(textFields) { field in
                        Text(field.name).tag(BulkEditTarget?.some(.field(field.fieldID)))
                    }
                    Divider()
                    Text("Notes").tag(BulkEditTarget?.some(.notes))
                }
                TextField("Find", text: $find)
                    .textFieldStyle(.roundedBorder)
                TextField("Replace With", text: $replacement)
                    .textFieldStyle(.roundedBorder)
                Toggle("Match case", isOn: $matchesCase)
            }
            .formStyle(.columns)

            Group {
                if find.isEmpty {
                    Text("Searches \(scope).")
                } else if let matchCount {
                    Text(matchCount == 1 ? "1 item will change." : "\(matchCount) items will change.")
                        .contentTransition(.numericText())
                } else {
                    Text("Counting…")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Replace All") {
                    guard let target else { return }
                    onReplace(target, find, transform)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(target == nil || find.isEmpty || matchCount == 0)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            if target == nil { target = textFields.first.map { .field($0.fieldID) } ?? .notes }
        }
        .task(id: CountKey(target: target, find: find, replacement: replacement, matchesCase: matchesCase)) {
            matchCount = nil
            guard let target, !find.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let count = await countMatches(target, transform)
            if !Task.isCancelled { withAnimation { matchCount = count } }
        }
    }
}

// MARK: - Toast

/// The confirmation after a bulk change, with its Undo.
struct MacBulkToast: View {
    let toast: BulkEditToast
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.tint)
            Text(toast.message)
                .lineLimit(1)
            Button("Undo", action: onUndo)
                .buttonStyle(.borderless)
                .fontWeight(.semibold)
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(in: .capsule)
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }
}

// MARK: - Multi-Item Inspector

/// Changes apply to every item; a field whose values differ reads Mixed until it is set.
struct MacMultiItemInspector: View {
    let catalogue: Catalogue
    /// The loaded items picked; fewer than `count` when every matching item is.
    let items: [CatalogueItem]
    let count: Int
    let isAllMatching: Bool
    let actions: MacBulkEditActions
    let onAppendNotes: (String) -> Void
    let onAddPhotos: ([Data]) -> Void
    let onChoosePhotos: () -> Void

    @State private var editing: FieldDefinition?
    @State private var noteText = ""
    @State private var isDropTargeted = false

    private var rowFields: [FieldDefinition] {
        catalogue.sortedFieldDefinitions.filter { $0.fieldType != .boolean }
    }

    /// The shared display text, `nil` when the items differ.
    private func commonValue(_ definition: FieldDefinition) -> String? {
        var seen: String?
        for item in items {
            let text = item.displayValue(for: definition)
            if let seen, seen != text { return nil }
            seen = text
        }
        return seen
    }

    var body: some View {
        // Read for its dependency: a bulk write merges in from the actor without observation
        // firing, so the shared values and flag states below would otherwise go stale.
        let _ = ThumbnailCacheState.shared.generation
        ScrollView {
            VStack(alignment: .leading, spacing: MacInspectorMetrics.sectionSpacing) {
                VStack(alignment: .leading, spacing: MacInspectorMetrics.titleSpacing) {
                    header
                    MacInspectorGroup {
                        ForEach(Array(rowFields.enumerated()), id: \.element.id) { index, definition in
                            if definition == catalogue.statusField {
                                statusRow(definition, isFirst: index == 0)
                            } else {
                                fieldRow(definition, isFirst: index == 0)
                            }
                        }
                    }
                }

                if !actions.booleanFields.isEmpty {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                        ForEach(actions.booleanFields) { definition in
                            let state = actions.flagState(definition)
                            MacFlagTile(definition: definition, isOn: state == true, isMixed: state == nil) {
                                actions.toggle(definition)
                            }
                        }
                    }
                }

                VStack(alignment: .trailing, spacing: 6) {
                    TextField("Append to Notes", text: $noteText, prompt: Text("Add a line to every item's notes"), axis: .vertical)
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .lineLimit(2...6)
                    Button("Append to Notes") {
                        onAppendNotes(noteText)
                        noteText = ""
                    }
                    .controlSize(.small)
                    .disabled(noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(8)
                .macInspectorCard()

                VStack(alignment: .leading, spacing: 4) {
                    Button("Add Photos to All…", systemImage: "photo.badge.plus") { onChoosePhotos() }
                        .buttonStyle(.borderless)
                    Text("Or drop photos here. They go after each item's own.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .macInspectorCard()
            }
            .padding(MacInspectorMetrics.contentInset)
        }
        .safeAreaBar(edge: .bottom) {
            MacInspectorFooter { Text("⌘Z undoes each change in one step") }
        }
        .dropDestination(for: ImportedPhoto.self) { photos, _ in
            let images = photos.map(\.data)
            if !images.isEmpty { onAddPhotos(images) }
            return !images.isEmpty
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
    }

    /// Up to three of the selected items' photos fanned out, then the count.
    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !items.isEmpty {
                HStack(spacing: -18) {
                    ForEach(items.prefix(3)) { item in
                        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
                        ItemThumbnailView(key: ThumbnailKey(item: item))
                            .frame(width: 52, height: 52)
                            .clipShape(shape)
                            .overlay(shape.strokeBorder(Color(nsColor: .controlBackgroundColor), lineWidth: 2))
                            .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                    }
                }
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(isAllMatching ? "All \(count) Items" : "\(count) Items Selected")
                    .font(.title3.weight(.semibold))
                Text("Changes apply to all \(count).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 2)
    }

    /// A segmented control while the options fit, none raised when the items differ.
    @ViewBuilder
    private func statusRow(_ definition: FieldDefinition, isFirst: Bool) -> some View {
        let options = definition.optionListOptions?.options ?? []
        if definition.fieldType == .optionList, (2...3).contains(options.count) {
            MacInspectorRow(label: definition.name, isFirst: isFirst) {
                MacSegmentedControl(
                    segments: options.map { MacSegment(value: Optional($0), label: $0) },
                    selection: Binding(
                        get: { commonValue(definition) },
                        set: { if let option = $0 { actions.set(definition, .text(option)) } }
                    ),
                    fillsWidth: true
                )
                .accessibilityLabel(definition.name)
            }
        } else {
            fieldRow(definition, isFirst: isFirst)
        }
    }

    /// The shared value, or Mixed; clicking opens the field's editor.
    private func fieldRow(_ definition: FieldDefinition, isFirst: Bool) -> some View {
        let common = commonValue(definition)
        return MacInspectorRow(label: definition.name, isFirst: isFirst) {
            Button {
                editing = definition
            } label: {
                HStack(spacing: 4) {
                    Spacer(minLength: 4)
                    Text(common.map { $0.isEmpty ? "—" : $0 } ?? String(localized: "Mixed"))
                        .foregroundStyle(common == nil ? .secondary : .primary)
                        .italic(common == nil)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .imageScale(.small)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Set \(definition.name) on every selected item")
            .popover(isPresented: Binding(
                get: { editing == definition },
                set: { if !$0, editing == definition { editing = nil } }
            ), arrowEdge: .leading) {
                MacSetFieldForm(definition: definition, count: count) { value in
                    actions.set(definition, value)
                }
            }
        }
    }
}
#endif
