# 04 - Profiles

## Building block

`WKWebsiteDataStore(forIdentifier: UUID)` (macOS 14+; Apple documents it as the way to implement profile browsing) creates a **persistent, isolated** data store: separate cookies, local storage, IndexedDB, caches. Create one per profile and assign it to the `WKWebViewConfiguration` of every web view in that profile.

`WKWebsiteDataStore.nonPersistent()` provides private/incognito-style windows.

Use `WKWebsiteDataStore.fetchDataRecords` / `removeData` for per-profile data clearing, and `fetchAllDataStoreIdentifiers` / `remove(forIdentifier:)` for lifecycle management.

### Persistence and teardown rules

- **Kestrel stores the profile UUIDs itself** (`Profile.dataStoreID`). Use `fetchAllDataStoreIdentifiers` only to reconcile orphaned stores.
- **Release every web view that uses a store before calling `remove(forIdentifier:)`**: close the profile's tabs, windows, any spare/warm views, and drop snapshots. Only then remove the store, and delete the profile row after success.
- Set `proxyConfigurations` (if ever used) before creating views; assigning it to an in-use store does not affect open connections.
- Per-type isolation (service workers, HTTP cache) is implied but not confirmed, and extension contexts per profile need design (DuckDuckGo's controller is app-wide). Both are tested in Spike 5.

## What "profiles that work how you want" should mean

(Complaint about Safari: profiles do not work the way the user wants. To be refined; candidate behaviours below.)

- Create/rename/delete a profile in a couple of clicks.
- Each profile = its own isolated cookies/logins + its own window(s) + (optionally) its own bookmarks/history.
- Fast switching: profile switcher in the toolbar, not buried in settings.
- Visual identity: colour/icon per profile so windows are distinguishable.
- Opening a link from another app goes to a configurable default profile.
- Optional: per-profile extension set (see 05; depends on `WKWebExtensionController` per profile).

## Data model

```
Profile { id: UUID, name, color, icon, dataStoreID: UUID, isDefault }
Tab     { id, profileID, url, title, ... }
Window  { id, profileID, tabIDs }   // a window belongs to one profile in v1
```

Keep bookmarks/history in a local database (SQLite via GRDB or SQLite.swift; evaluate) keyed by profile.

## Tab groups (optional, post-v1)

The owner clarified that "projects" in the earlier discussion meant liking Orion as a project/app overall, not a specific feature. Orion has no feature by that name, so no projects or workspaces feature is planned.

If task-oriented tab grouping is wanted later:
- A group is a named set of tabs (and optionally pinned sites) that can be opened, closed or slept as a unit.
- A group shares its profile's data store.
- Sleeping a whole group at once fits `SleepScheduler`.

Keep `Tab` and `Window` models flexible enough that adding a grouping later is additive.
