//
//  ItemCellText.swift
//  catalogue-it
//

import Foundation

// MARK: - Item Cell Text

/// A field value as a table cell edits it, and typed or pasted text read back as a value.
@MainActor
enum ItemCellText {

    /// Plain rather than as displayed (no grouping, no currency), so it reads back unchanged.
    static func editingText(for item: CatalogueItem, definition: FieldDefinition) -> String {
        let draft = FieldValueDraft(item: item, definition: definition)
        switch definition.fieldType {
        case .text, .optionList:
            return draft.textValue
        case .number:
            return draft.numberValue.map {
                $0.formatted(.number.grouping(.never).precision(.fractionLength(0...10)))
            } ?? ""
        case .date:
            return draft.dateValue.map { $0.formatted(date: .numeric, time: .omitted) } ?? ""
        case .boolean:
            return draft.boolValue ? definition.statusTabLabels.trueLabel : definition.statusTabLabels.falseLabel
        }
    }

    /// `nil` when the text can't be read as the field's type, or names no single option. Empty
    /// clears the value. An option may be given by any unambiguous start of its name.
    static func draft(
        from text: String,
        for definition: FieldDefinition,
        parser: ImportValueParser = ImportValueParser()
    ) -> FieldValueDraft? {
        var draft = FieldValueDraft(fieldDefinition: definition, fieldType: definition.fieldType)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch definition.fieldType {
        case .text:
            draft.textValue = trimmed
        case .optionList:
            guard !trimmed.isEmpty else { return draft }
            guard let option = option(matching: trimmed, in: definition.optionListOptions?.options ?? []) else { return nil }
            draft.textValue = option
        case .number:
            guard !trimmed.isEmpty else { return draft }
            guard let number = parser.number(trimmed) else { return nil }
            draft.numberValue = number.value
        case .date:
            guard !trimmed.isEmpty else { return draft }
            guard let date = parser.date(trimmed) else { return nil }
            draft.dateValue = date
        case .boolean:
            guard !trimmed.isEmpty else { return draft }
            let labels = definition.statusTabLabels
            guard let bool = parser.bool(trimmed, trueLabel: labels.trueLabel, falseLabel: labels.falseLabel) else { return nil }
            draft.boolValue = bool
        }
        return draft
    }

    private static func option(matching text: String, in options: [String]) -> String? {
        let key = ImportFieldMatcher.normalised(text)
        if let exact = options.first(where: { ImportFieldMatcher.normalised($0) == key }) { return exact }
        let started = options.filter { ImportFieldMatcher.normalised($0).hasPrefix(key) }
        return started.count == 1 ? started[0] : nil
    }
}
