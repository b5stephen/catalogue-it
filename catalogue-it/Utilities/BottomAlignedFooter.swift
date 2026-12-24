//
//  BottomAlignedFooter.swift
//  catalogue-it
//

import SwiftUI

// MARK: - Bottom-Aligned Footer

extension View {
    /// For a `List` whose last rows sit at the bottom of the visible area while the content is
    /// short, and scroll after the other rows once it isn't. Put `gap` above the first of them.
    func bottomAlignsFooter(gap: Binding<CGFloat>) -> some View {
        onScrollGeometryChange(for: CGFloat.self) { geometry in
            let visible = geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom
            return visible - geometry.contentSize.height
        } action: { _, spare in
            // The content already includes the current gap, so `spare` is only the correction.
            let needed = max(0, (gap.wrappedValue + spare).rounded(.down))
            if abs(needed - gap.wrappedValue) >= 1 { gap.wrappedValue = needed }
        }
    }
}
