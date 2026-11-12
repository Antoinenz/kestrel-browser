# 12 - Implementation plan

Actionable plan derived from [11-research-findings.md](11-research-findings.md). Anything labelled "verify" is still a hypothesis. WebKit behaviour cited here was read from WebKit `main`, not shipping macOS.

## 1. Decision: build from scratch vs fork DuckDuckGo

**Recommendation: build Kestrel from scratch (AppKit + WKWebView), and vendor/port DuckDuckGo's Apache-2.0 WebExtensions host code. Do not fork the browser.**

| Option | For | Against |
|---|---|---|
| Fork DuckDuckGo (full) | Extension host, tabs, omnibox exist | ~287k Swift lines, weekly releases, remote flags, no real profiles, tab bar/omnibox coupled to DDG view models, startup shaped by always-on services; upstream rejects refactors; permanent merge pain. Neutral strip estimated at 4-8 weeks (notes' estimate) |
| Thin-patch DDG fork | 1-2 weeks (notes' estimate); an unofficial fork already does it | Fights profiles, instant tabs, minimal chrome; not a product |
| **From scratch + vendored extension host** | Profiles, instant tab and snapshot design are native from day one; extension work shortened to ~2-4 weeks (notes' estimate) | Must cut DDG's PrivacyConfig/PixelKit/BrowserServicesKit seams |

Rules:
- Use a **thin-patch DDG fork only as a throwaway test rig for Spike 1** (Proton Pass and uBOL on WKWebExtension, via DDG's debug menu), or a minimal host if quicker. It is never shipped.
- Vendor candidates (Apache-2.0: keep headers, mark modifications, do not use DDG names/logos, never ship Duck Sans): `SharedPackages/WebExtensions` (manager, CRX download/verify, native messaging, popup anchoring, permission prompts, `Tab+WKWebExtensionTab`, `MainWindowController+WKWebExtensionWindow`), `Navigation`, Suggestions scoring, `TabLazyLoader`, `FindInPage`, `TabDragAndDropManager`. Record each in `THIRD_PARTY.md` with commit and licence.
- Re-implement the 3k-line tab bar instead of copying it.

## 2. Target OS and tooling

- **Minimum macOS 15.4** (WKWebExtension). macOS 14 is the floor for profiles but is not a target.
- uBOL's Safari manifest may require a higher floor. Test in Spike 1; if so, document and either raise the floor or pin an older uBOL build.
- Swift, AppKit shell, SwiftUI only for settings. Xcode current release; Swift 6 language mode if the vendored code allows, otherwise Swift 5 per package.
- Test at 1x/2x, light/dark, large text.

## 3. Xcode project and package layout

One Xcode app target (`Kestrel`) plus local Swift packages under `Packages/`. Packages have no dependency on AppKit views unless stated, so model/policy code is unit-testable without a web view.

```
Kestrel.xcodeproj
Kestrel/                     App target: AppDelegate, menus, window controllers, tab strip, omnibox UI, wiring
Packages/
  KestrelCore/               Models: Profile, Window, Tab record, ids; settings; feature flags
  TabLifecycle/              Tab state machine, SleepScheduler, SnapshotStore, protection rules (no WKWebView in tests)
  Omnibox/                   URL-vs-search detection, suggestion providers and scoring (study DDG URLPredictor/Suggestions)
  Profiles/                  ProfileManager, WKWebsiteDataStore(forIdentifier:) creation/teardown, UUID persistence
  ExtensionHost/             WKWebExtensionController wiring, delegates, native messaging, popup hosting (ported from DDG)
  ContentBlocking/           uBOL integration policy; WKContentRuleList fallback (disabled by default)
  Persistence/               GRDB schema and migrations: history, bookmarks, sessions, per-profile data
  WebKitSPI/                 ISOLATED: all private/SPI usage behind compile-time flags (see below)
```

**WebKitSPI package rules**
- The only place allowed to use private API (rendering-progress events, `_doAfterNextPresentationUpdate:`, private match-pattern init, `_restoreSessionState`).
- Every entry point is behind a build flag (`KESTREL_SPI`) and a runtime flag; the default build has none, and the public fallback is always present.
- Exposed to other packages through protocols (`PaintSignalProvider`, etc.) so removing SPI is deleting one package.
- Required for a Mac App Store build to be possible at all; also contains the DDG private-initializer usage.

Dependencies: GRDB (MIT), Sparkle >= 2.6.2 (MIT-style; ship full LICENSE), swift-psl (MIT). **Not** SafariConverterLib (GPL-3.0) until the licence is decided.

## 4. Tab model and lifecycle

### State machine

```
New --load--> Loading --> Live --deselect--> Background --(idle/pressure)--> Sleeping
                            ^                    |                              |
                            |                 (hover/shortcut pre-wake)        |
                            |                    v                              |
                            '---- first paint -- Warm <-- (wake) ---------------'
Any live state --webViewWebContentProcessDidTerminate--> Sleeping (background) | Reloading (selected)
```

- **New/NewTab**: native page, no web view required.
- **Loading / Live**: owns a `WKWebView`, attached and visible (Live) or loading.
- **Background**: owns a detached web view, not visible; WebKit may throttle/suspend it.
- **Sleeping**: data-only record (like DuckDuckGo's `UnloadedTab`): URL, title, favicon, `interactionState` blob, snapshot id, profile id, last-active time. No web view.
- **Warm**: web view created and navigating/restored off-screen after pre-wake, not yet shown; promoted to Live on select, dropped (back to Sleeping, cancellable) if the user moves on.
- Persist the record to GRDB (Section 9). Tabs are owned by a window-independent model so tear-off keeps the live web view.

### Sleep pipeline

1. **Snapshot on deselect**: capture while the view is still visible and attached, before detaching. `takeSnapshot` is a software paint, ignores `afterScreenUpdates`, and **omits WebGL and video** content. Use the window content width (DDG's preview width is too small). Treat nil, error or near-uniform images as "keep previous snapshot". Also refresh after load finish (DDG: 0.1 s delay) for the selected tab; skip tabs still loading and unchanged URL/size/interaction.
2. **Save state**: read `interactionState` while the view is live; again after navigation. Store as `Data`.
3. **Sleep**: release the web view, keep the record and snapshot.
4. **Wake**: show the snapshot in `ContentContainer` the same frame; create the view from the profile's configuration; assign `interactionState` (this reloads the page; SPA heap is lost); fall back to loading the saved URL. Overlay is non-interactive.
5. **First paint**: public signals are `didCommit` and `didFinish` (+ short delay), `underPageBackgroundColor` to reduce flash. Optional `PaintSignalProvider` backed by private rendering-progress SPI (`_observedRenderingProgressEvents`, first paint with significant area) in `WebKitSPI`, behind a flag. A `requestAnimationFrame` probe after `didCommit` is an experiment (Spike 6). Swap instantly or with a very short cross-fade; never show white.
6. **Termination**: implement `webViewWebContentProcessDidTerminate` so WebKit does not auto-reload on its own schedule (it reloads once per 30 s only when visible, and never after process-count, idle-exit or client-requested kills, leaving a blank tab). Background tab: convert to Sleeping with its snapshot. Selected tab: reload once; on a second crash within ~30 s show an error page (DDG's crash-loop heuristic is < 5 s; tune).

### Sleep policy (all configurable)

- Modelled on DDG `TabSuspensionService`: `DispatchSource.makeMemoryPressureSource`; DDG reacts only to `.critical` and sleeps non-selected tabs idle > 10 min. **Kestrel's trigger is configurable**: pressure level (`.warning` / `.critical`), idle threshold, optional live-view soft cap, optional long idle timer (off by default). Defaults conservative; test `.warning` vs `.critical` delivery on large-RAM machines (Spike 4).
- **Protected (never slept)**: selected, pinned, loading, audible, capturing (camera/mic/screen), picture-in-picture, PDF tabs. Muted tabs are excluded from sleeping because mute state is not persisted. Also active downloads.
- Measure per-tab memory via `webProcessIdentifier` + `proc_pidinfo` (`phys_footprint` is believed to be the better metric; verify).
- WebKit has its own memory-pressure handling (clears back-forward cache and idle processes); log interactions rather than assume.
- Pre-wake: hover dwell (80-150 ms), shortcut-driven (Ctrl+Tab / Cmd+Option+Arrow), keep previous tab (A-B-A) warm. Cancellable and low priority. Hypothesis to test in Spike 2.

## 5. New-tab design

- Focus first, draw second: create the tab model, select it and make the omnibox first responder on the same run-loop turn. No animation gates input (see doc 02).
- Native new-tab page (AppKit), so there is nothing to load.
- **Spare web view**: keep one spare unattached `WKWebView` per active profile **only if Spike 2 measurements justify it** (WebKit prewarming is unconfirmed; creation cost reports range from a few ms to 100+ ms, one report says warm-up did not help). Default implementation creates the web view lazily when the user commits a URL.
- Signpost `keyDown` to `becomeFirstResponder`; verify no dropped characters (50 attempts).

## 6. Extension host

Package `ExtensionHost`, ported from DuckDuckGo's `SharedPackages/WebExtensions`, behind a protocol so the browser runs with no extensions.

- `WKWebExtension(resourceBaseURL:)` loads an unpacked directory or ZIP; attach `WKWebExtensionController` through `WKWebViewConfiguration.webExtensionController`. Load asynchronously after the first window shows.
- Conform tabs and windows to `WKWebExtensionTab` / `WKWebExtensionWindow`.
- `WKWebExtensionControllerDelegate` implementations: open tab/window, present action popup (anchor an `NSPopover` to the toolbar button), badge/action updates, the three permission prompts, native messaging.
- **Permissions**: grant uBOL host access so "Complete" filtering mode works.
- **Per-profile extensions**: DDG's controller is app-wide; decide controller-per-profile in Spike 5.
- Include DDG-style resilience: page-stub user scripts for missing Chrome APIs, background-page recovery. Expect fragility.
- **Proton Pass native messages** (Safari build):
  - Answer `readFromClipboard` (NSPasteboard), `writeToClipboard` (NSPasteboard), `fetchRelatedOrigins` (URLSession; reply `{body, status, finalUrl}`).
  - Ignore with an empty reply: `credentials`, `refreshCredentials`, `environment`.
  - Passkeys are Proton's own MAIN-world `webauthn.js` bridge; no OS passkey API involved.
- **uBlock Origin Lite is the primary blocker.** Do not run Kestrel's own rule lists alongside it unless double-blocking is acceptable.
- **Fallback only if uBOL fails the spike**: `WKContentRuleList` via `WKContentRuleListStore`, 150,000 rules per list in WebKit `main` (shipping limit unconfirmed; historic 50,000; use multiple lists). No scriptlets or procedural cosmetics. Converter choice is a licensing decision (Section 12).
- Build inputs: Proton `BUILD_TARGET=safari pnpm run build:extension`; uBOL `platform/mv3` Safari build. Load the output directories; do not use the Chrome zip.
- Unknowns for Spike 1: `externally_connectable`, `init(appExtensionBundle:)`, shipping-macOS support for offscreen/sidebar, DNR compile time.

## 7. Profiles

- `WKWebsiteDataStore(forIdentifier: UUID)` per profile; `nonPersistent()` for private windows.
- **Persist the UUIDs ourselves** (`Profile.dataStoreID` in GRDB). Do not rely on `fetchAllDataStoreIdentifiers` as the source of truth; use it to reconcile orphans.
- **Teardown**: close tabs, release **all** web views using the store (including spares and warm views), then `remove(forIdentifier:)`. Delete profile rows and snapshots after success.
- Set `proxyConfigurations` before creating any view; changing it on an in-use store does not affect open connections.
- Verify per-type isolation (cookies, IndexedDB, service workers, HTTP cache) in Spike 5.
- v1: a window belongs to one profile; colour/icon per profile; default profile for external links.

## 8. Omnibox and tab strip

**Omnibox** (`Omnibox` package)
- `NSTextField`-based; study DuckDuckGo's URLPredictor and Suggestions scoring before writing ours; reimplement or vendor under Apache-2.0 after removing pixel/config imports.
- Behaviours: URL vs search detection (public suffix via swift-psl), history frecency, search suggestions (opt-in, configurable engine), Tab-to-search, Shift+Delete to remove a suggestion, switch-to-tab.

**Tab strip** (rewrite, `NSCollectionView`-based)
- Chromium behaviours: **deferred tab resize on close** (tabs keep width until the mouse leaves the strip), drag reorder, tear-off to new window preserving the live web view, pinned tabs, middle-click close, tab hover pre-wake hook.
- No AppKit Chrome-style tab library with a suitable licence was found; build in-house.
- No hand-rolled text layout (Orion lesson); use system text controls.

## 9. Persistence

GRDB (MIT). Tables: profiles, windows, tabs (session restore: URL, title, favicon id, `interactionState` blob path or BLOB, snapshot id, profile id, pinned, last active), history (per profile), bookmarks, settings. Snapshots on disk (JPEG/HEIC) keyed by tab UUID, small in-memory LRU. Migrations versioned from day one. Large blobs on disk, ids in the DB.

## 10. Keyboard shortcuts

**Needs verification against Chrome's official shortcut list** (the notes' list is from memory). Wire through the main menu key equivalents. Initial map to confirm:

| Action | Shortcut (to verify) |
|---|---|
| New tab | Cmd+T (and optionally Ctrl+T; see Decisions) |
| Close tab | Cmd+W |
| Reopen closed tab | Cmd+Shift+T |
| Next / previous tab | Ctrl+Tab / Ctrl+Shift+Tab, Cmd+Option+Right / Left |
| Tab 1-8, last tab | Cmd+1..8, Cmd+9 |
| Focus omnibox | Cmd+L |
| Find | Cmd+F |
| Reload | Cmd+R |
| New window / private | Cmd+N / Cmd+Shift+N |

All bindings configurable (milestone 3).

## 11. Distribution

- **Developer ID + Hardened Runtime + notarisation + Sparkle 2 (EdDSA), Sparkle >= 2.6.2** (earlier versions had a signature-check bypass).
- **Not the Mac App Store**, because: sandbox limits native-messaging hosts (Proton Pass); `NSWorkspace.setDefaultApplication` reportedly fails with -54 in a sandbox; profile import needs temporary exceptions; private SPI is a review risk; GPL extensions and MAS terms conflict (general knowledge, unverified). DuckDuckGo ships both direct and MAS builds, so MAS stays technically possible later.
- Default browser: http/https URL types + `NSWorkspace.setDefaultApplication` with a System Settings fallback.
- **Passkey entitlement**: request `com.apple.developer.web-browser.public-key-credential` **early**. Only the Account Holder can submit the form; approval can take weeks. Without it system passkeys (iCloud Keychain, security keys) fail with error 1004. It is a fallback only for Kestrel because Proton Pass handles its own passkeys.

## 12. Licensing options (not legal advice)

| Option | Implication |
|---|---|
| **Apache-2.0** for Kestrel | Compatible with vendored DDG code, GRDB, Sparkle. Must never link GPL code. Allows later closed forks |
| **GPLv3** for Kestrel | Allows linking SafariConverterLib, borrowing Ora/MacPin ideas as code, and bundling GPL extensions with a clean conscience; blocks MAS and permissive reuse; DDG's Apache code can be included |

- **Keep AdGuard SafariConverterLib out of the binary until this is decided.**
- Proton Pass and uBOL are GPL-3.0 but loaded as separate data; fine for personal use. Bundling them in a distributed build is a question for counsel (source obligations).
- Names, logos and data are separate from code licences (DDG marks, Duck Sans, TrackerRadar data CC BY-NC-SA).
- Add `THIRD_PARTY.md` as soon as any code is vendored.

## 13. Phased milestones

Estimates are rough and unmeasured.

### Phase 0 - Spikes (1-3 weekends)

Each spike maps to the unknowns in [doc 11, section 7](11-research-findings.md#7-questions-only-a-mac-can-answer) and the definitions in [doc 10](10-spike-plan.md).

| Spike | Unknown it answers | Exit criteria |
|---|---|---|
| 1. Extensions on WKWebExtension (first) | Do Proton Pass and uBOL run in a third-party host; `externally_connectable`; native replies; uBOL min macOS; DNR compile time | Proton password fill and passkey create/get work; uBOL blocks on a test page; list of unsupported APIs; go/no-go on extensions |
| 2. Shell + new tab + spare view | Instant new tab; value of spare view; WebKit prewarm | Caret in one frame, no dropped characters; keep/drop spare decision with numbers |
| 3. Snapshot + `interactionState` | Hidden/window-less snapshot, cost, state after process death, SPA fidelity | Zero blank frames on wake; decision whether capture must precede hiding |
| 4. Termination + memory pressure | Auto-reload behaviour, `.warning` vs `.critical`, what a blank wake is | Sleeps one tab at a time under pressure; killed process recovers; default trigger chosen |
| 5. Profiles | Isolation of cookies, IndexedDB, service workers, cache; per-profile extension contexts; proxy; teardown | Two profiles isolated across relaunch; teardown clean |
| 6. Paint signal | `didCommit`+delay vs rAF probe vs SPI | One signal chosen with measured flash count |
| 7. Platform checks + entitlement | DRM sites, Apple Pay, AutoFill, passkey sheet | Honest feature list; entitlement request filed |

Tasks, checklist form:
- [ ] Build throwaway DDG test rig (or minimal host); load uBOL and Proton Pass Safari builds
- [ ] Run filtering, login, autofill, passkey create/get on webauthn.io
- [ ] Harness for snapshot-on-deselect and `interactionState` restore with timings
- [ ] Harness to kill a web process and to induce memory pressure
- [ ] Two-profile isolation harness
- [ ] Record results in `docs/spike-results.md`; update docs 02, 03, 05, 07

### Phase 1 - Daily-driver shell (1-3 months)
- [ ] Xcode project and local packages; CI build
- [ ] Tab state machine with unit tests (no web view)
- [ ] Tab strip (deferred resize, drag, tear-off), omnibox with suggestions
- [ ] Instant new tab; spare view per Spike 2 result
- [ ] Snapshot/sleep/wake pipeline; termination handling; sleep policy
- [ ] Profiles with switcher; GRDB persistence; session restore
- [ ] Downloads, find, print, fullscreen/PiP, permission/auth/cert UI, default browser
- [ ] Shortcut map verified against Chrome's list

Exit: usable as the author's daily browser for a week without a blank wake.

### Phase 2 - Extensions and polish (1-2 months)
- [ ] Port DDG WebExtensions host; popup UI; permission prompts
- [ ] Proton Pass (native messages) and uBOL working; fallback rules only if needed
- [ ] Bookmarks, history UI, settings, import
- [ ] Polish pass: alignment, dark mode, VoiceOver, 1x/2x screenshot tests
- [ ] Sparkle + notarised build pipeline

Exit: both extensions work in daily use; no known visual glitches.

### Phase 3 - Differentiators
- [ ] Hover pre-wake tuned by metrics; memory/battery panel
- [ ] Customisable shortcuts and sleep policy UI
- [ ] Optional: project/group concept (depends on decision (a))
- [ ] Optional: notification bridge (Notification API to `UNUserNotificationCenter`, open tabs only)

## 14. Decisions for the owner

| # | Decision | Context |
|---|---|---|
| a | What did you mean by Orion "projects"? | Orion has no feature by that name. Closest candidates: Profiles as Apps (separate Dock apps per profile), containers, or tab grouping. Determines whether doc 04's "Projects" idea is a profile feature, a tab-group feature, or dropped |
| b | New tab shortcut: Cmd+T, Ctrl+T, or both? | Chrome on macOS uses Cmd+T; the original request mentioned Ctrl+T |
| c | Licence: Apache-2.0 or GPLv3? | Section 12; affects SafariConverterLib, MAS, bundling extensions |
| d | Personal use or public release? | Affects notarisation, Sparkle, licence checks, trademark check on the name, entitlement urgency |
| e | Who holds the Apple Developer account? | Passkey entitlement and Developer ID require the Account Holder to act; lead time is weeks |
