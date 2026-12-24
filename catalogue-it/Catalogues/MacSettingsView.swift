//
//  MacSettingsView.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI

// MARK: - Settings

/// ⌘, on the Mac. App-wide only: anything a catalogue owns is in Edit Catalogue.
struct MacSettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { MacGeneralSettings() }
            Tab("iCloud", systemImage: "icloud") { MacICloudSettings() }
        }
        .frame(width: 460)
        .scenePadding()
    }
}

// MARK: - General

private struct MacGeneralSettings: View {
    @State private var didReset = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Column widths") {
                    Button(didReset ? "Reset" : "Reset All…") { resetWidths() }
                        .disabled(didReset)
                }
            } footer: {
                Text("Widths are kept on this Mac for each catalogue. Column order and hidden columns sync, and are changed in View ▸ Columns….")
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Recently Deleted", value: String(localized: "\(PurgeService.retentionDays) days"))
            } footer: {
                Text("Deleted items can be restored until then, on every device.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Takes effect the next time each catalogue's table opens.
    private func resetWidths() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(MacItemTable.customizationKeyPrefix) {
            defaults.removeObject(forKey: key)
        }
        didReset = true
    }
}

// MARK: - iCloud

private struct MacICloudSettings: View {
    @State private var problem: SyncProblem?

    private var monitor: CloudKitSyncMonitor { .shared }

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") { status }
            } footer: {
                Group {
                    if case .off(let reason) = monitor.status {
                        Text(reason.explanation)
                    } else {
                        Text("Catalogues, items and photos sync through your iCloud account to every device signed in to it.")
                    }
                }
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(item: $problem) { SyncDiagnosticsView(problem: $0) }
    }

    @ViewBuilder
    private var status: some View {
        switch monitor.status {
        case .idle:
            if monitor.accountAvailable {
                Label("Up to date", systemImage: "checkmark.icloud")
            } else {
                Label("iCloud isn't available right now", systemImage: "icloud.slash")
                    .foregroundStyle(.secondary)
            }
        case .off(let reason):
            Label(reason.title, systemImage: "icloud.slash")
                .foregroundStyle(.secondary)
        case .syncing(.download, _):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Syncing from iCloud")
            }
        case .syncing(.upload, _):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Syncing to iCloud")
            }
        case .failed(let failure):
            HStack(spacing: 8) {
                Label("Paused", systemImage: "exclamationmark.icloud")
                    .foregroundStyle(.orange)
                Button("Details…") { problem = failure }
            }
        }
    }
}
#endif
