//
//  CatalogueIntents.swift
//  catalogue-it
//

import AppIntents
import SwiftData
import SwiftUI

// MARK: - Store

/// The app's container, set at launch, for intents that run without a scene.
enum IntentStore {
    nonisolated(unsafe) static var container: ModelContainer?

    @MainActor
    static var context: ModelContext {
        get throws {
            guard let container else { throw IntentError.storeUnavailable }
            return container.mainContext
        }
    }

    /// A catalogue's entity ID: its creation instant, which every device shares. The model has no
    /// synced UUID, and a `PersistentIdentifier` is local to one store.
    nonisolated static func id(for createdDate: Date) -> String {
        String(createdDate.timeIntervalSinceReferenceDate)
    }

    @MainActor
    static func catalogues(in context: ModelContext) throws -> [Catalogue] {
        try context.fetch(FetchDescriptor<Catalogue>(
            predicate: #Predicate { !$0.pendingDeletion },
            sortBy: [SortDescriptor(\.priority)]))
    }

    @MainActor
    static func catalogue(id: String, in context: ModelContext) throws -> Catalogue? {
        try catalogues(in: context).first { Self.id(for: $0.createdDate) == id }
    }
}

nonisolated enum IntentError: Error, CustomLocalizedStringResourceConvertible {
    case storeUnavailable
    case catalogueGone
    case noNameField

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .storeUnavailable: "Catalogue-It isn't ready yet. Try again in a moment."
        case .catalogueGone: "That catalogue has been deleted."
        case .noNameField: "That catalogue has no text field to put a name in."
        }
    }
}

// MARK: - Catalogue Entity

struct CatalogueEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Catalogue"
    static let defaultQuery = CatalogueEntityQuery()

    let id: String
    @Property(title: "Name") var name: String

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

nonisolated struct CatalogueEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [CatalogueEntity] {
        try await all().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [CatalogueEntity] {
        try await all().filter { $0.name.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [CatalogueEntity] {
        try await all()
    }

    private func all() async throws -> [CatalogueEntity] {
        try await MainActor.run {
            try IntentStore.catalogues(in: IntentStore.context).map {
                CatalogueEntity(id: IntentStore.id(for: $0.createdDate), name: $0.name)
            }
        }
    }
}

// MARK: - Add Item

struct AddItemIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Item"
    static let description = IntentDescription("Adds an item to a catalogue, with its name and the catalogue's defaults for everything else.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Catalogue") var catalogue: CatalogueEntity
    @Parameter(title: "Name") var name: String

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$name) to \(\.$catalogue)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let catalogueID = catalogue.id
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let catalogueName = try await MainActor.run {
            let context = try IntentStore.context
            guard let target = try IntentStore.catalogue(id: catalogueID, in: context) else {
                throw IntentError.catalogueGone
            }
            // The first text field is the one a new item's name goes in, as in the entry row.
            var drafts = FieldValueDraft.newItemDrafts(for: target, statusTab: nil)
            guard let index = drafts.firstIndex(where: { $0.fieldType == .text }) else {
                throw IntentError.noNameField
            }
            drafts[index].textValue = name
            _ = try ItemCreationService.createItem(fieldDrafts: drafts, in: target, context: context, undoManager: nil)
            return target.name
        }
        return .result(dialog: "Added \(name) to \(catalogueName).")
    }
}

// MARK: - Count Items

struct CountItemsIntent: AppIntent {
    static let title: LocalizedStringResource = "Count Items"
    static let description = IntentDescription("Returns how many items a catalogue holds, not counting Recently Deleted.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Catalogue") var catalogue: CatalogueEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Count the items in \(\.$catalogue)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let catalogueID = catalogue.id
        let (count, catalogueName) = try await MainActor.run {
            let context = try IntentStore.context
            guard let target = try IntentStore.catalogue(id: catalogueID, in: context) else {
                throw IntentError.catalogueGone
            }
            return (CatalogueSummary.itemCount(for: target, in: context), target.name)
        }
        return .result(value: count, dialog: "\(catalogueName) has \(count) items.")
    }
}

// MARK: - Open Catalogue

struct OpenCatalogueIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Catalogue"
    static let description = IntentDescription("Opens Catalogue-It on a catalogue.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Catalogue") var catalogue: CatalogueEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$catalogue)")
    }

    func perform() async throws -> some IntentResult {
        let catalogueID = catalogue.id
        await MainActor.run { IntentNavigation.shared.pendingCatalogueID = catalogueID }
        return .result()
    }
}

/// A catalogue an intent asked to show; `ContentView` takes it and clears it.
@MainActor
@Observable
final class IntentNavigation {
    static let shared = IntentNavigation()
    var pendingCatalogueID: String?
}

// MARK: - App Shortcuts

nonisolated struct CatalogueShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddItemIntent(),
            phrases: ["Add an item to \(\.$catalogue) in \(.applicationName)"],
            shortTitle: "Add Item",
            systemImageName: "plus"
        )
        AppShortcut(
            intent: CountItemsIntent(),
            phrases: ["How many items are in \(\.$catalogue) in \(.applicationName)"],
            shortTitle: "Count Items",
            systemImageName: "number"
        )
        AppShortcut(
            intent: OpenCatalogueIntent(),
            phrases: ["Open \(\.$catalogue) in \(.applicationName)"],
            shortTitle: "Open Catalogue",
            systemImageName: "square.grid.2x2"
        )
    }
}
