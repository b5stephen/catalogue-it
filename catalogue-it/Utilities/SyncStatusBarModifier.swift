//
//  SyncStatusBarModifier.swift
//  catalogue-it
//

import SwiftUI

// MARK: - Sync Status Bar Modifier

/// On the catalogue list only: a split-view inset doesn't reach columns pushed onto their own
/// stack in compact width, and on the item screen iOS 26 puts `.searchable` on the same edge.
private struct SyncStatusBarModifier: ViewModifier {
    let isShown: Bool
    /// Captured on tap, so the sheet keeps its content if the status clears while it's open.
    @State private var shownProblem: SyncProblem?

    func body(content: Content) -> some View {
        let status = CloudKitSyncMonitor.shared.status

        content
            .safeAreaInset(edge: .bottom) {
                if isShown {
                    SyncStatusBar(status: status) {
                        if case .failed(let problem) = status { shownProblem = problem }
                    }
                    .animation(.default, value: status)
                }
            }
            .sheet(item: $shownProblem) { problem in
                SyncDiagnosticsView(problem: problem)
            }
    }
}

extension View {
    /// Renders nothing while idle.
    func cloudSyncStatusBar(isShown: Bool = true) -> some View {
        modifier(SyncStatusBarModifier(isShown: isShown))
    }
}
