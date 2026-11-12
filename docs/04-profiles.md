# 04 - Profiles (and the "projects" idea)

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

## Projects (post-v1, needs clarification)

**Orion has no feature called "projects".** Its closest features are Profiles (in Orion 1.0 they run as separate Dock apps, "Profiles as Apps") and container-like separation. What the user liked is therefore unknown: separate profile apps, containers, tab grouping per task, or something else. This is an open owner decision (see [12](12-implementation-plan.md), Decisions (a)).

If it turns out to be task-oriented tab grouping:
- A **Project** is a named group of tabs (and optionally pinned sites) that can be opened/closed/slept as a unit.
- A project may share the profile's data store, or optionally carry its own.
- Sleeping a whole project at once is a natural fit for `SleepScheduler`.

Not in v1. Keep `Tab` and `Window` models flexible enough that adding a grouping later is additive.
