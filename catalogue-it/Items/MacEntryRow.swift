//
//  MacEntryRow.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI
import SwiftData

// MARK: - Entry Model

/// The entry row's values and pins. Owned by the workspace, so pins outlive closing the row
/// while the catalogue stays open.
@MainActor
@Observable
final class MacEntryModel {
    var texts: [UUID: String] = [:]
    var bools: [UUID: Bool] = [:]
    /// Fields whose value carries into the next item.
    var pinned: Set<UUID> = []
    var invalid: Set<UUID> = []
    var addedCount = 0

    /// Pinned values stay; everything else goes back to a new item's defaults.
    func reset(for catalogue: Catalogue, statusTab: StatusTab) {
        invalid = []
        for draft in FieldValueDraft.newItemDrafts(for: catalogue, statusTab: statusTab) where !pinned.contains(draft.fieldID) {
            switch draft.fieldType {
            case .text, .optionList: texts[draft.fieldID] = draft.textValue
            case .number, .date: texts[draft.fieldID] = ""
            case .boolean: bools[draft.fieldID] = draft.boolValue
            }
        }
    }

    /// `nil` when a value doesn't read as its field's type; `invalid` then names the fields.
    func drafts(for catalogue: Catalogue, statusTab: StatusTab) -> [FieldValueDraft]? {
        let parser = ImportValueParser()
        var drafts = FieldValueDraft.newItemDrafts(for: catalogue, statusTab: statusTab)
        var failed: Set<UUID> = []
        for index in drafts.indices {
            let id = drafts[index].fieldID
            let text = (texts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch drafts[index].fieldType {
            case .text:
                drafts[index].textValue = text
            case .optionList:
                let options = drafts[index].fieldDefinition.optionListOptions?.options ?? []
                if text.isEmpty {
                    drafts[index].textValue = ""
                } else if let match = options.first(where: { $0.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
                    drafts[index].textValue = match
                } else {
                    failed.insert(id)
                }
            case .number:
                if text.isEmpty {
                    drafts[index].numberValue = nil
                } else if let number = parser.number(text) {
                    drafts[index].numberValue = number.value
                } else {
                    failed.insert(id)
                }
            case .date:
                if text.isEmpty {
                    drafts[index].dateValue = nil
                } else if let date = parser.date(text) {
                    drafts[index].dateValue = date
                } else {
                    failed.insert(id)
                }
            case .boolean:
                drafts[index].boolValue = bools[id] ?? drafts[index].boolValue
            }
        }
        invalid = failed
        return failed.isEmpty ? drafts : nil
    }
}

// MARK: - Entry Row

/// A row of fields at the top of the items: Tab moves between them, Return adds the item and
/// starts the next, Esc closes. Pinned values carry into the next item.
struct MacEntryRow: View {
    let catalogue: Catalogue
    let statusTab: StatusTab
    @Bindable var model: MacEntryModel
    let onAdd: ([FieldValueDraft]) -> Bool
    let onClose: () -> Void

    @FocusState private var focus: UUID?

    private var fields: [MacItemColumn] {
        catalogue.visibleMacColumns.filter { $0.field != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal) {
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(fields) { column in
                        if let definition = column.field {
                            fieldView(definition)
                                .frame(width: column.idealWidth(isFirst: column.id == fields.first?.id))
                        }
                    }
                    Button("Add", systemImage: "return", action: add)
                        .labelStyle(.titleAndIcon)
                        .buttonStyle(.borderedProminent)
                        .help("Add the item and start the next (Return)")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
            }
            .scrollIndicators(.never)

            hints
                .padding(.horizontal, 16)
        }
        .padding(.vertical, 10)
        .background(.tint.opacity(0.06))
        .overlay(alignment: .bottom) { Divider() }
        .onExitCommand(perform: onClose)
        .onAppear {
            if model.texts.isEmpty && model.bools.isEmpty { model.reset(for: catalogue, statusTab: statusTab) }
            focusFirst()
        }
    }

    // MARK: Fields

    @ViewBuilder
    private func fieldView(_ definition: FieldDefinition) -> some View {
        let id = definition.fieldID
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(definition.name)
                    .font(.caption)
                    .foregroundStyle(model.invalid.contains(id) ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                Spacer(minLength: 0)
                pinButton(id)
            }
            switch definition.fieldType {
            case .boolean:
                Toggle(definition.name, isOn: Binding(
                    get: { model.bools[id] ?? false },
                    set: { model.bools[id] = $0 }
                ))
                .labelsHidden()
                .toggleStyle(.checkbox)
                .frame(height: 22)
            case .optionList:
                let options = definition.optionListOptions?.options ?? []
                let typed = model.texts[id] ?? ""
                textField(definition)
                    .textInputSuggestions {
                        ForEach(options.filter { typed.isEmpty || $0.localizedStandardContains(typed) }, id: \.self) { option in
                            Text(option).textInputCompletion(option)
                        }
                    }
            case .text, .number, .date:
                textField(definition)
            }
        }
    }

    private func textField(_ definition: FieldDefinition) -> some View {
        let id = definition.fieldID
        let binding = Binding<String>(
            get: { model.texts[id] ?? "" },
            set: {
                model.texts[id] = $0
                model.invalid.remove(id)
            }
        )
        return TextField(definition.name, text: binding, prompt: Text(definition.name))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(definition.fieldType == .number ? .trailing : .leading)
            .focused($focus, equals: id)
            .onSubmit(add)
            .help(definition.fieldType == .date
                  ? String(localized: "A date, such as \(Date.now.formatted(date: .numeric, time: .omitted))")
                  : definition.name)
            .overlay {
                if model.invalid.contains(id) {
                    RoundedRectangle(cornerRadius: 5).strokeBorder(.red, lineWidth: 1.5)
                }
            }
    }

    private func pinButton(_ id: UUID) -> some View {
        let isPinned = model.pinned.contains(id)
        return Button {
            if isPinned { model.pinned.remove(id) } else { model.pinned.insert(id) }
        } label: {
            Image(systemName: isPinned ? "pin.fill" : "pin")
                .font(.caption2)
                .foregroundStyle(isPinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
        }
        .buttonStyle(.plain)
        .help(isPinned ? "Stop keeping this value for the next item" : "Keep this value for the next item")
        .accessibilityLabel(isPinned ? "Unpin" : "Pin")
    }

    private var hints: some View {
        HStack(spacing: 14) {
            Label("next field", systemImage: "arrow.right.to.line")
            Label("add and start the next", systemImage: "return")
            Text("esc  close")
            Label("keeps a value for the next item", systemImage: "pin.fill")
            Spacer(minLength: 0)
            if model.addedCount > 0 {
                Text(model.addedCount == 1 ? "1 added" : "\(model.addedCount) added")
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .labelStyle(.titleAndIcon)
    }

    // MARK: Adding

    private func add() {
        guard let drafts = model.drafts(for: catalogue, statusTab: statusTab) else {
            NSSound.beep()
            focus = fields.compactMap(\.field?.fieldID).first(where: model.invalid.contains)
            return
        }
        guard onAdd(drafts) else {
            NSSound.beep()
            return
        }
        withAnimation(.snappy) { model.addedCount += 1 }
        model.reset(for: catalogue, statusTab: statusTab)
        focusFirst()
    }

    /// The first field still to type: pinned ones are already filled in.
    private func focusFirst() {
        let textFields = fields.compactMap(\.field).filter { $0.fieldType != .boolean }.map(\.fieldID)
        focus = textFields.first { !model.pinned.contains($0) } ?? textFields.first
    }
}
#endif
