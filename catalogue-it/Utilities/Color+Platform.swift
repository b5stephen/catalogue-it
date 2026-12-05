//
//  Color+Platform.swift
//  catalogue-it
//

import SwiftUI

// MARK: - Grouped Backgrounds

/// The Mac has no grouped-list colours; these fall back to its window and control backgrounds.
extension Color {
    static var groupedBackground: Color {
#if os(iOS)
        Color(.systemGroupedBackground)
#else
        Color(nsColor: .windowBackgroundColor)
#endif
    }

    static var secondaryGroupedBackground: Color {
#if os(iOS)
        Color(.secondarySystemGroupedBackground)
#else
        Color(nsColor: .controlBackgroundColor)
#endif
    }
}
