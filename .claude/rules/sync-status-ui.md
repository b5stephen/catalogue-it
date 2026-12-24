---
paths:
  - "catalogue-it/Utilities/CloudKitSyncMonitor.swift"
  - "catalogue-it/Utilities/SyncStatusBar*.swift"
  - "catalogue-it/Utilities/SyncOffNotice.swift"
  - "catalogue-it/Utilities/SyncDiagnostics*.swift"
---

## Sync status UI

`CloudKitSyncMonitor` reads `NSPersistentCloudKitContainer.eventChangedNotification` (again with
`object: nil`, since SwiftData doesn't expose the container). Events carry only a type, start/end
dates, a success flag and an error — **no record counts and no percentage**, so progress is
necessarily indeterminate; the count in `SyncStatusBar` is how many items have landed in our own
store since the run began (a delta against a baseline taken at the first event — never the total,
since every launch runs an incremental import that usually fetches nothing). Behaviours worth
preserving:

- Signed out of iCloud, CloudKit posts an import event that *starts and never finishes*. The
  monitor gates on `CKContainer.default().accountStatus()` so the indicator doesn't sit on
  "Syncing…" forever for anyone not using iCloud.
- Both directions are shown: `.import`/`.setup` as "Syncing from iCloud", plus "· N new items"
  once any have arrived; `.export` as "Syncing to iCloud" with no count (the local total says
  nothing about what is still queued).
- Nothing shows until a run has been in flight for a while: 1s on an empty store (a new device
  pulling everything down, where the bar is the only sign of life), 3s once catalogues exist.
  Routine launch and foreground checks finish well inside that, so they don't flash the bar.
- The bar is a row after the last catalogue (on the Mac, after New Catalogue), so the coloured cards
  don't scroll behind it; it is pinned only while there are no catalogues.
- The bar lives on the catalogue list only. An inset on the `NavigationSplitView` doesn't reach
  columns pushed onto their own stack in compact width, and on the item screen iOS 26 renders
  `.searchable` as a bottom bar occupying the same edge.
- Network, throttling and signed-out *errors* are deliberately **not** surfaced as failures. Only
  actionable ones (quota, schema) are.
- No account shows as `Status.off`: a quiet grey "iCloud is off for Catalogue It" (`SyncOffNotice`)
  after the last catalogue, scrolling with the list (`bottomAlignsFooter` holds it at the bottom of a
  short one); pinned, it would sit over the coloured cards for good. Never in the orange failure
  style, since it is often the user's choice. CloudKit reports `.noAccount` both when signed out and
  when iCloud is switched off for the app, so the wording must fit both. `.temporarilyUnavailable`
  and `.couldNotDetermine` show nothing in the list.

## Reporting sync failures from the field

`CKError.partialFailure` (code 2) is a container, not a cause — the per-record errors are in
`userInfo[CKPartialErrorsByItemIDKey]`. `SyncDiagnostics` unwraps them, buckets them by
(code, record type), scrapes the `CD_…` field names out of the server messages, and keeps a
rolling record that survives a relaunch. Tapping a surfaced failure in the status bar opens
`SyncDiagnosticsView`: a plain explanation of the `SyncProblem` and its searchable error code
first, then the report folded under "Technical Details", which the user can copy or email to
help@etched.dev. Two rules for anything added there:

- Log at `.notice` or above with `privacy: .public`. `.debug` entries are memory-only and can
  never be recovered from a tester's device, and interpolations are redacted by default.
- Record every failure, including ones deliberately kept out of the UI. Staying quiet about a
  self-resolving error is a separate decision from discarding the evidence.
