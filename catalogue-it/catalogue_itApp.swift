//
//  catalogue_itApp.swift
//  catalogue-it
//
//  Created by Stephen Denekamp on 20/02/2026.
//

import SwiftUI
import SwiftData

@main
struct catalogue_itApp: App {
    let sharedModelContainer: ModelContainer = {
        let schema = Schema(versionedSchema: CatalogueSchemaCurrent.self)
        // CloudKit can't back an in-memory store, so UI tests opt out. `.automatic` adopts the
        // entitlement's container, so the id isn't repeated here.
        let modelConfiguration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: catalogue_itApp.usesIsolatedStore,
            cloudKitDatabase: catalogue_itApp.usesIsolatedStore ? .none : .automatic
        )

        do {
            return try ModelContainer(
                for: schema,
                migrationPlan: CatalogueMigrationPlan.self,
                configurations: [modelConfiguration]
            )
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    init() {
        ThumbnailLoader.container = sharedModelContainer
        IntentStore.container = sharedModelContainer
        BackgroundDeletionActor.container = sharedModelContainer
        PhotoOptimiser.container = sharedModelContainer
        SyncDiagnostics.load()
        RemoteChangeObserver.start(container: sharedModelContainer)
        // Xcode Cloud builds the Mac UI-test app without the iCloud entitlement (see
        // ci_scripts/ci_pre_xcodebuild.sh), and `CKContainer.default()` traps without it.
        if !Self.usesIsolatedStore {
            CloudKitSyncMonitor.shared.start(container: sharedModelContainer)
        }
    }

    /// UI tests, and Xcode previews: a Mac preview runs this whole app, so without this a
    /// preview's sample models land in the user's real, synced store.
    private static var usesIsolatedStore: Bool {
        let processInfo = ProcessInfo.processInfo
        return processInfo.arguments.contains("--ui-testing")
            || processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    }

    var body: some Scene {
#if os(macOS)
        WindowGroup(id: MacWindowID.main) { mainWindowContent }
            .modelContainer(sharedModelContainer)
            .commands {
                ImportCommands()
                SidebarCommands()
                MacWorkspaceCommands()
#if DEBUG
                DebugCommands()
#endif
            }

        // Read-only, so it needs no undo manager. Not restored: an item can be gone by next launch.
        WindowGroup("Item", id: MacWindowID.item, for: PersistentIdentifier.self) { $itemID in
            MacItemWindow(itemID: itemID)
        }
        .modelContainer(sharedModelContainer)
        .defaultSize(width: 480, height: 660)
        // A standard-height title bar: the window holds one card, not a workspace.
        .windowToolbarStyle(.unifiedCompact)
        .restorationBehavior(.disabled)

        WindowGroup("Photo", id: MacWindowID.photo, for: MacPhotoWindowValue.self) { $value in
            MacPhotoWindow(value: value)
        }
        .modelContainer(sharedModelContainer)
        .defaultSize(width: 1000, height: 750)
        .restorationBehavior(.disabled)

        Settings {
            MacSettingsView()
                .modelContainer(sharedModelContainer)
        }
#else
        WindowGroup { mainWindowContent }
            .modelContainer(sharedModelContainer)
            .commands { ImportCommands() }
#endif
    }

    private var mainWindowContent: some View {
        ContentView()
            // Before anything touches the store: an inner modifier's onAppear and `.task` bodies run
            // before an outer onAppear, and attaching after the backfill has written crashes its next
            // save — see ModelContextUndoModifier.
            .withModelContextUndoManager()
            .onAppear { seedUITestDataIfNeeded() }
            .task {
                BackgroundDeletionActor.resumePendingDeletions()
                await DerivedDataBackfill.runIfNeeded(in: sharedModelContainer.mainContext)
            }
    }

    private func seedUITestDataIfNeeded() {
        guard ProcessInfo.processInfo.arguments.contains("--ui-testing") else { return }
        let ctx = sharedModelContainer.mainContext
        guard (try? ctx.fetch(FetchDescriptor<Catalogue>()))?.isEmpty == true else { return }

        let catalogue = Catalogue(name: "Test Catalogue", iconName: "star", colorHex: "#007AFF")
        ctx.insert(catalogue)

        // A known layout, so UI tests start predictably.
        if let layoutRaw = ProcessInfo.processInfo.environment["UITESTING_LAYOUT"],
           let layout = ItemLayout(rawValue: layoutRaw) {
            catalogue.itemLayout = layout
        }

        let fieldDef = FieldDefinition(name: "Name", fieldType: .text, priority: 0)
        fieldDef.catalogue = catalogue
        ctx.insert(fieldDef)

        let item = CatalogueItem()
        item.catalogue = catalogue
        ctx.insert(item)

        let fieldValue = FieldValue(fieldDefinition: fieldDef, fieldType: .text)
        fieldValue.textValue = "Test Item"
        fieldValue.item = item
        ctx.insert(fieldValue)

        // Saved now, so no change is pending when the undo manager is attached.
        try? ctx.save()
    }
}
