//
//  MacDetailRouter.swift
//  catalogue-it
//

#if os(macOS)
import SwiftUI

// MARK: - Mac Detail Router

/// What the window's main area shows for the selected catalogue. The editor and Recently
/// Deleted take the place of the items rather than opening as sheets: both need the room.
@MainActor @Observable
final class MacDetailRouter {
    enum Route {
        case items
        case editor(CatalogueEditorModel)
        case recentlyDeleted
    }

    var route = Route.items

    var editor: CatalogueEditorModel? {
        if case .editor(let model) = route { model } else { nil }
    }

    /// Leaving would drop these edits, so the caller asks first.
    var hasUnsavedEdits: Bool { editor?.hasChanges == true }

    func edit(_ catalogue: Catalogue) {
        route = .editor(CatalogueEditorModel(catalogue: catalogue))
    }

    func showRecentlyDeleted() { route = .recentlyDeleted }

    /// Set by `ContentView`, which owns the sidebar's selection and the delete confirmation.
    var requestDelete: ((Catalogue) -> Void)?

    func showItems() { route = .items }
}

extension EnvironmentValues {
    @Entry var macDetailRouter: MacDetailRouter?
}
#endif
