# 04 - Profiles (and the "projects" idea)

## Building block

`WKWebsiteDataStore(forIdentifier: UUID)` (macOS 14+, verify in Xcode) creates a **persistent, isolated** data store: separate cookies, local storage, IndexedDB, caches. Create one per profile and assign it to the `WKWebViewConfiguration` of every web view in that profile.

`WKWebsiteDataStore.nonPersistent()` provides private/incognito-style windows.

Use `WKWebsiteDataStore.fetchDataRecords` / `removeData` for per-profile data clearing, and `WKWebsiteDataStore.allDataStoreIdentifiers` / `remove(forIdentifier:)` for lifecycle management (verify exact API names).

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

## Projects (Orion-inspired, post-v1)

The user liked Orion's projects concept but not its quality. Open question to clarify before designing: what exactly was liked - tab grouping per task, workspace separation, saved sets of tabs, or something else?

Likely mapping:
- A **Project** is a named group of tabs (and optionally pinned sites) that can be opened/closed/slept as a unit.
- A project may share the profile's data store, or optionally carry its own.
- Sleeping a whole project at once is a natural fit for `SleepScheduler`.

Not in v1. Keep `Tab` and `Window` models flexible enough that adding a `Project` grouping later is additive.
