# 04 - Profiles

## What is built

(2026-12-26)

- A profile has its own windows, logins, history, bookmarks, icons and extensions. A window belongs to one profile.
- The profile button in the toolbar lists them and goes to a window of the one you choose, or opens one. It says how many tabs are open in each. The Profiles menu does the same. The button shows the picture of the profile.
- The picture is a photo, or the first letter on a colour. The oldest profile starts with the photo of the Mac account, read with `CBUserIdentity`, which asks nobody and stays on this Mac. Chosen photos are kept as small squares in `Photos/` in the app's folder.
- Settings > Profiles changes names and pictures, makes profiles and deletes them. The extensions page asks for which profile.
- Links from other apps open in the window in front, or in the profile used last.
- Deleting a profile closes its windows and hides it at once. Its data goes a few seconds later, when WebKit lets go of it, or after the next start if the app quits before that. Until then the database remembers it as `removed`.

Not built: a fixed profile for links from other apps, moving a tab to another profile, session cookies that outlast a restart.

## Building block

`WKWebsiteDataStore(forIdentifier: UUID)` (macOS 14+; Apple documents it as the way to implement profile browsing) creates a **persistent, isolated** data store. Spike 5 checked that cookies, local storage, IndexedDB, Cache Storage, files, service workers and the HTTP cache are all separate and outlast a restart ([results](spike-results.md)). Create one per profile and assign it to the `WKWebViewConfiguration` of every web view in that profile.

`WKWebsiteDataStore.nonPersistent()` provides private/incognito-style windows. Nothing was found on disk. Windows share logins only if they use the same store object.

Use `WKWebsiteDataStore.fetchDataRecords` / `removeData` for per-profile data clearing, and `fetchAllDataStoreIdentifiers` / `remove(forIdentifier:)` for lifecycle management.

### Persistence and teardown rules

- **Kestrel stores the profile UUIDs itself** (`Profile.dataStoreID`). Use `fetchAllDataStoreIdentifiers` only to reconcile orphaned stores.
- **Release everything that uses a store before calling `remove(forIdentifier:)`**: tabs, spare and warm views, and the profile's extension controller. Until then it fails with "Data store is in use" and changes nothing.
- **Expect to wait.** After a page with a service worker it takes about 10 s until the store can be removed. So hide the profile at once, empty the store with `removeData`, retry the removal, and finish at the next start if needed. Delete the profile row and pictures after success.
- **Extension data is not part of the store.** Delete `WebExtensions/<uuid>` ourselves.
- **Files that pages wrote (OPFS) leave copies** in `com.apple.WebKit.Networking+<bundle id>` in the user's temporary folder, also after the store is removed. Delete them at every start.
- **Never call `remove` or `fetchAllDataStoreIdentifiers` before any other use of WebKit.** The app crashes.
- Set `proxyConfigurations` (if ever used) before creating views; assigning it to an in-use store does not affect open connections. A proxy applies to its own profile only.

### What the store does not keep

- **Session cookies.** Save them ourselves, encrypted, and set them again before the first page loads, or many logins are lost at every restart.
- `sessionStorage`.
- Text typed into the tab in front, unless its view leaves the window before `interactionState` is read.

### Extensions

- One `WKWebExtensionController` per open profile, with `Configuration(identifier:)` and **`defaultWebsiteDataStore` set to the profile's store**. Without that, extensions see the cookies of the default store.
- Load them when the profile's first window opens, one profile after the other. uBlock Origin Lite takes about 500 MB for a moment while its rules are compiled, 900 MB for two profiles at once, and then 30 to 50 MB per profile.

### Cost

About 11 MB for a spare web view, no matter in which profile. All profiles share one network process. A new profile is as fast as an old one. Each has its own HTTP cache of at most about 75 MB.

**Seen while building it** (2026-12-26). WebKit crashes if `WKWebsiteDataStore.remove(forIdentifier:)` is the first thing it is asked after a start, so make a web view before. It also leaves the data of extensions behind, in `~/Library/WebKit/<bundle id>/WebExtensions/<identifier>`. Delete that folder, too.

A page can stay in memory, and keep its store in use, after nothing of ours holds it: while it is loading, or while it has not answered `callAsyncJavaScript`. A hidden page never paints, so a script that waits for the next frame never answers. `WKWebView.end()` closes the page inside WebKit, which answers everything. Every page that is dropped goes through it.

## What "profiles that work how you want" should mean

(Complaint about Safari: profiles do not work the way the user wants. To be refined; candidate behaviours below.)

- Create/rename/delete a profile in a couple of clicks.
- Each profile = its own isolated cookies/logins + its own window(s) + (optionally) its own bookmarks/history.
- Fast switching: profile switcher in the toolbar, not buried in settings.
- Visual identity: colour/icon per profile so windows are distinguishable.
- Opening a link from another app goes to a configurable default profile.
- Optional: per-profile extension set (see 05; works with a `WKWebExtensionController` per profile).

## Data model

```
Profile { id: UUID, name, color, icon, dataStoreID: UUID, isDefault }
Tab     { id, profileID, url, title, ... }
Window  { id, profileID, tabIDs }   // a window belongs to one profile in v1
```

Keep bookmarks/history in a local database (SQLite through the Rust core) keyed by profile.

## Tab groups (optional, post-v1)

The owner clarified that "projects" in the earlier discussion meant liking Orion as a project/app overall, not a specific feature. Orion has no feature by that name, so no projects or workspaces feature is planned.

If task-oriented tab grouping is wanted later:
- A group is a named set of tabs (and optionally pinned sites) that can be opened, closed or slept as a unit.
- A group shares its profile's data store.
- Sleeping a whole group at once fits `SleepScheduler`.

Keep `Tab` and `Window` models flexible enough that adding a grouping later is additive.
