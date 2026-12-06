//
//  MacFilterBar.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI

// MARK: - Wash

/// The window's own background with the catalogue's colour pooled at the top only, so the
/// colour reads as an accent and the rows, sidebar and inspector stay neutral.
struct MacCatalogueWash: View {
    @Environment(\.colorScheme) private var colorScheme
    let catalogue: Catalogue

    var body: some View {
        let tint = catalogue.palette(for: colorScheme).tint
        ZStack(alignment: .top) {
            Color(nsColor: .windowBackgroundColor)
            LinearGradient(
                colors: [tint.opacity(colorScheme == .dark ? 0.16 : 0.10), tint.opacity(0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 220)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Segmented Control

struct MacSegment<Value: Hashable>: Identifiable {
    let value: Value
    let label: String
    var count: Int?

    var id: Value { value }
}

/// Neutral segments, the selected one raised, as the design's status control. Custom rather than
/// a segmented `Picker`, which fills the selection in the system accent (clashing with the
/// catalogue's colour) and can't set a count in a secondary colour.
struct MacSegmentedControl<Value: Hashable>: View {
    let segments: [MacSegment<Value>]
    @Binding var selection: Value
    /// Equal segments across the offered width, rather than each sized to its label.
    var fillsWidth = false

    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(segments) { segment in
                let isSelected = segment.value == selection
                Button {
                    withAnimation(.snappy(duration: 0.18)) { selection = segment.value }
                } label: {
                    HStack(spacing: 5) {
                        Text(segment.label)
                            .fontWeight(isSelected ? .semibold : .regular)
                        if let count = segment.count {
                            Text(count, format: .number)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .contentTransition(.numericText())
                        }
                    }
                    .font(.callout)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .frame(maxWidth: .infinity)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(.background)
                                .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
                                .matchedGeometryEffect(id: "selection", in: namespace)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8, style: .continuous))
        .fixedSize(horizontal: !fillsWidth, vertical: false)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Filter Token

/// An outlined token, lightly tinted when on: a filled chip shouts on a busy bar.
struct MacFilterTokenStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            configuration.label
                .font(.callout)
                .labelStyle(MacTokenLabelStyle(isOn: configuration.isOn))
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .foregroundStyle(configuration.isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .background(configuration.isOn ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(.clear), in: .capsule)
                .overlay(Capsule().strokeBorder(
                    configuration.isOn ? AnyShapeStyle(.tint.opacity(0.45)) : AnyShapeStyle(.separator),
                    lineWidth: 1))
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

private struct MacTokenLabelStyle: LabelStyle {
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
                .imageScale(.small)
                .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            configuration.title
        }
    }
}

// MARK: - Yes/No Mark

/// A Yes/No value as the table and cards show it: the flag's own icon, or a checkmark, in the
/// flag's colour or the catalogue's. No is a faint outline where it can be clicked (the table),
/// and nothing elsewhere. On a selected row both take the row's text colour.
struct MacBooleanMark: View {
    @Environment(\.backgroundProminence) private var prominence
    let definition: FieldDefinition
    let isOn: Bool
    var showsOff = false

    var body: some View {
        let onSelection = prominence == .increased
        if isOn {
            Image(systemName: definition.flagIconName ?? "checkmark")
                .symbolVariant(definition.flagIconName == nil ? .none : .fill)
                .foregroundStyle(onSelection ? AnyShapeStyle(.foreground)
                                 : definition.flagColor.map(AnyShapeStyle.init) ?? AnyShapeStyle(.tint))
                .accessibilityLabel(definition.name)
        } else if showsOff {
            Image(systemName: definition.flagIconName ?? "checkmark")
                .foregroundStyle(onSelection ? AnyShapeStyle(.foreground.opacity(0.35)) : AnyShapeStyle(.quaternary))
                .accessibilityLabel(Text("Not \(definition.name)"))
        }
    }
}
#endif
