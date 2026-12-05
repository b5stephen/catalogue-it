//
//  DebugToolbarItem.swift
//  catalogue-it
//

#if DEBUG
import SwiftUI

struct DebugToolbarItem: ToolbarContent {
    var onLoadTestData: () -> Void
    var onRecalculateSortKeys: () -> Void
    var onValidateCloudKitSchema: () -> Void
    var onInitializeCloudKitSchema: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("Load Test Data", systemImage: "hammer") {
                    onLoadTestData()
                }
                Button("Recalculate Sort Keys", systemImage: "arrow.triangle.2.circlepath") {
                    onRecalculateSortKeys()
                }
                Divider()
                Button("Validate CloudKit Schema", systemImage: "checkmark.icloud") {
                    onValidateCloudKitSchema()
                }
                Button("Push CloudKit Schema (Dev)", systemImage: "icloud.and.arrow.up") {
                    onInitializeCloudKitSchema()
                }
            } label: {
                Label("Developer", systemImage: "hammer")
            }
        }
        .overflowsFirst()
    }
}

// MARK: - Developer Menu

/// The Mac's home for the developer tools, where the sidebar's bar has no room for them.
struct DebugActions {
    var onLoadTestData: () -> Void
    var onRecalculateSortKeys: () -> Void
    var onValidateCloudKitSchema: () -> Void
    var onInitializeCloudKitSchema: () -> Void
}

extension FocusedValues {
    @Entry var debugActions: DebugActions?
}

struct DebugCommands: Commands {
    @FocusedValue(\.debugActions) private var actions

    var body: some Commands {
        CommandMenu("Developer") {
            Button("Load Test Data…") { actions?.onLoadTestData() }
            Button("Recalculate Sort Keys") { actions?.onRecalculateSortKeys() }
            Divider()
            Button("Validate CloudKit Schema") { actions?.onValidateCloudKitSchema() }
            Button("Push CloudKit Schema (Dev)") { actions?.onInitializeCloudKitSchema() }
        }
    }
}
#endif
