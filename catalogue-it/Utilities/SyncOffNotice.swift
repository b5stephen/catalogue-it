//
//  SyncOffNotice.swift
//  catalogue-it
//

import SwiftUI

// MARK: - Sync Off Notice

/// Scrolls after the last catalogue, or sits at the bottom of a short list: it can stay up for
/// good, and pinned it would sit over the coloured cards. Quiet, with no warning colour, since it's
/// often the user's own choice. Renders nothing while iCloud is on.
struct SyncOffNotice: View {
    @State private var showingExplanation = false

    var body: some View {
        if case .off(let reason) = CloudKitSyncMonitor.shared.status {
            Button { showingExplanation = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "icloud.slash")
                    Text(reason.title)
                    // Sets it apart from the sync status line, which can't be tapped.
                    Image(systemName: "info.circle")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
                .font(.footnote)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .alert(reason.title, isPresented: $showingExplanation) {
                Button("OK") {}
            } message: {
                Text(reason.explanation)
            }
        }
    }
}
