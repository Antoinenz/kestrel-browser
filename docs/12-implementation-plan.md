# 12 - Implementation plan

Actionable plan derived from [11-research-findings.md](11-research-findings.md). Anything labelled "verify" is still a hypothesis. WebKit behaviour cited here was read from WebKit `main`, not shipping macOS.

## 1. Decision: build from scratch vs fork DuckDuckGo

**Decision: build Kestrel from scratch (a Rust core under an AppKit + WKWebView app), and vendor/port DuckDuckGo's Apache-2.0 WebExtensions host code. Do not fork the browser.**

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
- Rust core, Swift and AppKit shell, SwiftUI only for settings (reasons in [01](01-architecture.md)). Xcode current release; Swift 6 language mode if the vendored code allows, otherwise Swift 5 per package.
- Test at 1x/2x, light/dark, large text.

## 3. Workspace and package layout

A Cargo workspace for the portable core, and one Xcode app target for the Mac with a few local Swift packages. Start with modules inside one core crate and split it only when there is a reason.

```
Cargo.toml                   Rust workspace
crates/
  browser-core/              No Apple types; tested on Linux as well as the Mac
    model                    Profile, Window, Tab records, ids; settings; feature flags
    tabs                     Tab state machine, SleepScheduler, protection rules
    omnibox                  URL-vs-search detection, history ranking, suggestion merging
    search                   Engines (DuckDuckGo by default), suggestions, bangs
    store                    SQLite schema and migrations: history, bookmarks, sessions, per-profile data
  browser-ffi/               UniFFI bindings; the only crate the Mac app links
apps/mac/
  project.yml                XcodeGen; the .xcodeproj is generated, not committed
  Config/Name.xcconfig       The only place in the code with the app's name (09)
  App/                       App target: AppDelegate, menus, window controllers, tab strip, omnibox UI, web views, SnapshotStore, data stores
  Packages/
    ExtensionHost/           WKWebExtensionController wiring, delegates, native messaging, popup hosting (ported from DDG)
    ContentBlocking/         uBOL integration policy; WKContentRuleList fallback (disabled by default)
    WebKitSPI/               ISOLATED: all private/SPI usage behind compile-time flags (see below)
spikes/                      Throwaway test code, one folder per spike
```

Bridge rules:
- The core decides, the shell does: for example, the core returns "sleep tab X", and Swift snapshots it and releases the web view.
- Calls are coarse and carry plain data. Nothing crosses the bridge per frame.
- Database and network work never runs on the main thread. A keystroke gets its local suggestions within the same frame.

**WebKitSPI package rules**
- The only place allowed to use private API (rendering-progress events, `_doAfterNextPresentationUpdate:`, private match-pattern init, `_restoreSessionState`).
- Every entry point is behind a build flag (`KESTREL_SPI`) and a runtime flag; the default build has none, and the public fallback is always present.
- Exposed to other packages through protocols (`PaintSignalProvider`, etc.) so removing SPI is deleting one package.
- Required for a Mac App Store build to be possible at all; also contains the DDG private-initializer usage.

Dependencies: rusqlite (MIT), UniFFI (MPL-2.0) and a public-suffix crate in the core (check its licence when adding it); Sparkle >= 2.6.2 (MIT-style; ship full LICENSE) in the app if a paid membership is added.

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
- Persist the record through the core's store (Section 9). Tabs are owned by a window-independent model so tear-off keeps the live web view.

### Sleep pipeline

1. **Snapshot on deselect**: capture while the view is still attached, behind the new page. `takeSnapshot` is a software paint and ignores `afterScreenUpdates`. Convert the result to an `IOSurface` straight away. Use the window content width (DDG's preview width is too small). Treat nil, error or near-uniform images as "keep previous snapshot". Also refresh after load finish (DDG: 0.1 s delay) for the selected tab; skip tabs still loading and unchanged URL/size/interaction.
2. **Save state**: read `interactionState` while the view is live; again after navigation. Store as `Data`.
3. **Sleep**: release the web view, keep the record and snapshot.
4. **Wake**: show the snapshot in `ContentContainer` and flush it before anything else; take the profile's spare view; assign `interactionState` (this reloads the page; SPA heap is lost); fall back to loading the saved URL. Overlay is non-interactive.
5. **First paint**: public signals are `didCommit` and `didFinish` (+ short delay), `underPageBackgroundColor` to reduce flash. Optional `PaintSignalProvider` backed by private rendering-progress SPI (`_observedRenderingProgressEvents`, first paint with significant area) in `WebKitSPI`, behind a flag. Spike 3 used two `requestAnimationFrame` calls after `didCommit` plus a comparison with the snapshot, with no blank frames, so the private one is probably not needed (Spike 6). Swap instantly; never show white.
6. **Termination**: implement `webViewWebContentProcessDidTerminate` so WebKit does not auto-reload on its own schedule (it reloads once per 30 s only when visible, and never after process-count, idle-exit or client-requested kills, leaving a blank tab). Background tab: convert to Sleeping with its snapshot. Selected tab: reload once; on a second crash within ~30 s show an error page (DDG's crash-loop heuristic is < 5 s; tune).

### Sleep policy (all configurable)

- Rules, protected tabs and the numbers are in [doc 03](03-tab-sleep-and-snapshots.md), as tested in Spike 4: nothing sleeps while memory is fine; at `.warning` only tabs older than 10 minutes and only when tabs use more than 25% of the Mac's memory; at `.critical` everything unprotected older than 30 s. One tab at a time, chosen by the core.
- React to `DispatchSource.makeMemoryPressureSource`, and look again every minute while it lasts: the source only reports changes.
- A tab's memory is the `phys_footprint` of its process (`_webProcessIdentifier` + `proc_pid_rusage`). Pages that share a process share the number.
- Muted tabs: save the mute state with the tab, so they can sleep too.
- Pre-wake: hover dwell (80-150 ms), shortcut-driven (Ctrl+Tab / Cmd+Option+Arrow), keep previous tab (A-B-A) warm. Cancellable and low priority. Hypothesis to test in Spike 2.

## 5. New-tab design

- Focus first, draw second: create the tab model, select it and make the omnibox first responder on the same run-loop turn. No animation gates input (see doc 02).
- Native new-tab page (AppKit), so there is nothing to load.
- **Spare web view**: keep one unattached `WKWebView` per active profile **with a blank page loaded**. Hand it out only once that page has finished loading (Spike 4). Spike 2 measured 20 ms instead of 100 ms to the first response, for about 10 MB ([results](spike-results.md)). Drop it when memory is short.
- Signpost `keyDown` to `becomeFirstResponder`; verify no dropped characters (50 attempts).

## 6. Extension host

Package `ExtensionHost`, ported from DuckDuckGo's `SharedPackages/WebExtensions`, behind a protocol so the browser runs with no extensions.

- `WKWebExtension(resourceBaseURL:)` loads an unpacked directory or ZIP; attach `WKWebExtensionController` through `WKWebViewConfiguration.webExtensionController`. Load asynchronously after the first window shows.
- Conform tabs and windows to `WKWebExtensionTab` / `WKWebExtensionWindow`.
- `WKWebExtensionControllerDelegate` implementations: open tab/window, present action popup (anchor an `NSPopover` to the toolbar button), badge/action updates (in place, or an open popup closes), the three permission prompts, native messaging.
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
- **Persist the UUIDs ourselves** (`Profile.dataStoreID` in the core's store). Do not rely on `fetchAllDataStoreIdentifiers` as the source of truth; use it to reconcile orphans.
- **Teardown**: close tabs, release **all** web views using the store (including spares and warm views), then `remove(forIdentifier:)`. Delete profile rows and snapshots after success.
- Set `proxyConfigurations` before creating any view; changing it on an in-use store does not affect open connections.
- Verify per-type isolation (cookies, IndexedDB, service workers, HTTP cache) in Spike 5.
- v1: a window belongs to one profile; colour/icon per profile; default profile for external links.

## 8. Omnibox and tab strip

**Omnibox** (`Omnibox` package)
- `NSTextField`-based; study DuckDuckGo's URLPredictor and Suggestions scoring before writing ours; reimplement or vendor under Apache-2.0 after removing pixel/config imports.
- Behaviours: URL vs search detection (public suffix list), history frecency, DuckDuckGo suggestions and `!bangs` (default engine, configurable; on in normal windows, off in private ones), Tab-to-search, Shift+Delete to remove a suggestion, switch-to-tab.

**Tab strip** (rewrite, `NSCollectionView`-based, horizontal first)
- Vertical tabs come later as a second view over the same model, so order, selection, pinning and drag logic stay out of the horizontal view.
- Chromium behaviours: **deferred tab resize on close** (tabs keep width until the mouse leaves the strip), drag reorder, tear-off to new window preserving the live web view, pinned tabs, middle-click close, tab hover pre-wake hook.
- No AppKit Chrome-style tab library with a suitable licence was found; build in-house.
- No hand-rolled text layout (Orion lesson); use system text controls.

## 9. Persistence

SQLite through rusqlite, in the core. Tables: profiles, windows, tabs (session restore: URL, title, favicon id, `interactionState` blob path or BLOB, snapshot id, profile id, pinned, last active), history (per profile), bookmarks, settings. Snapshots on disk (JPEG/HEIC) keyed by tab UUID, small in-memory LRU. Migrations versioned from day one. Large blobs on disk, ids in the DB.

## 10. Keyboard shortcuts

**Needs verification against Chrome's official shortcut list** (the notes' list is from memory). Wire through the main menu key equivalents. Initial map to confirm:

| Action | Shortcut (to verify) |
|---|---|
| New tab | Cmd+T by default; the binding is a setting (Ctrl+T possible as an alternative) |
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

Decided: **personal use first, with a public release kept possible even if that means unsigned builds or self-compiling.** The author holds a **free** Apple Developer account (no paid Developer Program membership).

What the free account does and does not give (general knowledge of Apple's programs; verify against Apple's current documentation):
- **Can:** build and sign with an Apple Development certificate, or ad-hoc ("Sign to Run Locally"), and run on the author's own Mac. An app compiled on the machine that runs it is not quarantined, so Gatekeeper does not block it.
- **Cannot:** get a Developer ID certificate, notarise, or obtain restricted entitlements through the paid program (including `com.apple.developer.web-browser.public-key-credential`).

Distribution tiers:
1. **Personal (now):** Xcode build on the author's Mac, signed with the same certificate every time. With ad-hoc signing macOS asks for the keychain password after each build ([Spike 4](spike-results.md)).
2. **Public source release (supported from day one):** a README with build-from-source steps (Xcode version, how to pick a signing team or ad-hoc sign, one build script). Optionally, unsigned or ad-hoc binaries on GitHub Releases with instructions for getting past Gatekeeper (`xattr -dr com.apple.quarantine`, or System Settings > Privacy & Security > Open Anyway; the old right-click Open shortcut was reportedly removed in recent macOS, so verify). Self-compilers update with `git pull` and a rebuild.
3. **Later, only if wanted:** pay for the Developer Program, then Developer ID + Hardened Runtime + notarisation + Sparkle 2 (EdDSA), **Sparkle >= 2.6.2** (earlier versions had a signature-check bypass), and file the passkey entitlement request.

Design consequences:
- Depend on no entitlement that needs paid membership. Keep entitlements minimal so anyone can self-compile with their own free team.
- Native messaging for a non-Developer-ID build is unverified: DuckDuckGo restricts its native messaging to Developer ID builds and the reason was not established. Test in Spike 1 (Proton Pass needs only clipboard and related-origins replies, which Kestrel answers itself).
- Run unsandboxed.

Other points:
- **Not the Mac App Store**, because: sandbox limits native-messaging hosts (Proton Pass); `NSWorkspace.setDefaultApplication` reportedly fails with -54 in a sandbox; profile import needs temporary exceptions; private SPI is a review risk; GPL extensions and MAS terms conflict (general knowledge, unverified). DuckDuckGo ships both direct and MAS builds, so MAS stays technically possible later. The MAS also needs a paid account.
- Default browser: http/https URL types + `NSWorkspace.setDefaultApplication` with a System Settings fallback.
- **Passkey entitlement:** not obtainable on a free account, so deferred. Without it system passkeys (iCloud Keychain, security keys) fail with error 1004. Proton Pass handles its own passkeys, so this costs little for the stated needs.

## 12. Licensing (not legal advice)

**Kestrel is GPL-3.0** (owner decision, 2026-12-25), Copyright (C) 2026 Antoine Rossi.

- Apache-2.0 (DuckDuckGo), MIT, BSD and MPL-2.0 code can be included with its notices kept. GPL-3.0 code (SafariConverterLib, Ora, MacPin) can be linked or borrowed.
- Nobody can ship a closed fork. The Mac App Store stays ruled out.
- Proton Pass and uBOL are GPL-3.0 but loaded as separate data; fine for personal use. Bundling them in a distributed build is a question for counsel (source obligations).
- Names, logos and data are separate from code licences (DuckDuckGo marks, Duck Sans, TrackerRadar data CC BY-NC-SA).
- Record every borrowed piece in `THIRD_PARTY.md`, from the first one.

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
| 7. Platform checks + entitlement | DRM sites, Apple Pay, AutoFill, passkey sheet | Honest feature list; entitlement request deferred (free account) |

Tasks, checklist form:
- [ ] Build throwaway DDG test rig (or minimal host); load uBOL and Proton Pass Safari builds
- [ ] Run filtering, login, autofill, passkey create/get on webauthn.io
- [x] Harness for snapshot-on-deselect and `interactionState` restore with timings
- [x] Harness to kill a web process and to simulate memory pressure
- [x] Two-profile isolation harness
- [ ] Record results in `docs/spike-results.md`; update docs 02, 03, 05, 07

### Phase 1 - Daily-driver shell (1-3 months)
- [ ] Cargo workspace, UniFFI bridge, Xcode project and local packages; CI build (core also on Linux). Done: all but CI
- [ ] Tab state machine with unit tests (no web view). Done: order, selection, pinning, closing and reopening (`tabs.rs`)
- [ ] Tab strip (deferred resize, drag, tear-off), omnibox with suggestions. Done: all but tear-off; dragging not yet tried by hand
- [x] Instant new tab; spare view per Spike 2 result
- [x] Snapshot/sleep/wake pipeline; termination handling; sleep policy
- [x] Keep typed text and place of the current tab for a crash (doc 03)
- [ ] Profiles with switcher; persistence in the core; session restore. Done: all but the switcher; session cookies are not kept yet
- [ ] Downloads, find, print, fullscreen/PiP, permission/auth/cert UI, default browser. Done: downloads, find. Written but not tried: print, full screen, password sheet, default browser
- [ ] Shortcut map verified against Chrome's list

Exit: usable as the author's daily browser for a week without a blank wake.

### Phase 2 - Extensions and polish (1-2 months)
- [ ] Port DDG WebExtensions host; popup UI; permission prompts
- [ ] Proton Pass (native messages) and uBOL working; fallback rules only if needed
- [ ] Bookmarks, history UI, settings, import
- [ ] Polish pass: alignment, dark mode, VoiceOver, 1x/2x screenshot tests
- [ ] Release pipeline: one build script, README build-from-source steps, unsigned or ad-hoc GitHub Release (Sparkle and notarisation only if a paid membership is added)

Exit: both extensions work in daily use; no known visual glitches.

### Phase 3 - Differentiators
- [ ] Hover pre-wake tuned by metrics; memory/battery panel
- [ ] Customisable shortcuts and sleep policy UI
- [ ] Vertical tabs
- [ ] Optional: tab groups (post-v1; Orion "projects" was not a feature, see decision (a))
- [ ] Optional: notification bridge (Notification API to `UNUserNotificationCenter`, open tabs only)

## 14. Languages

English first, more later. These rules apply from the first line of app code, because adding them afterwards means touching everything:

- **No visible text in the core.** It returns kinds and values, and the app chooses the words. For example, a suggestion is a `search` for "red kite", not "Search DuckDuckGo".
- **All text in a string catalog** (`Localizable.xcstrings`), with a comment for translators and proper plurals. A check in CI fails on text written straight into a view.
- **Layout follows the language.** Tab strip, toolbar and address bar mirror for right-to-left languages, and nothing has a fixed width that depends on English. Test with Xcode's double-length and right-to-left pseudo-languages.
- **Shortcuts are matched by the system menu**, never by comparing letters, so they work on keyboards without Latin letters.
- **Typing with an input method** (Japanese, Chinese, Korean) must work in the address bar: no suggestion or Return handling while a word is still being composed.
- **Matching ignores accents and case**, so `maori` finds `Māori`. The core ranks by Unicode text, never by bytes.
- **Dates, numbers and the search region** come from the system settings.

## 15. Decisions for the owner

| # | Decision | Outcome |
|---|---|---|
| a | Orion "projects" | **Resolved:** meant "liked the project", i.e. Orion as a whole project/app, not a feature. No projects or workspaces feature is planned (tab groups stay an optional post-v1 idea) |
| b | New tab shortcut | **Resolved:** a setting, default `Cmd+T` |
| c | Licence | **Resolved:** GPL-3.0 (section 12) |
| d | Personal or public | **Resolved:** personal first; keep public release possible even if that means unsigned binaries or self-compiling (section 11) |
| e | Apple Developer account | **Resolved:** the author holds a free account. No Developer ID, notarisation or restricted entitlements until a paid membership is added |
| f | Languages | Rust core with a thin Swift layer on the Mac, so other platforms stay possible later (section 3, [01](01-architecture.md)) |
| g | Tab strip | **Resolved:** horizontal first, vertical later |
| h | Search | **Resolved:** good DuckDuckGo support is a main goal; it is the default engine |
| i | Look and features | **Resolved:** Helium is the model ([13](13-helium-features.md)) |
| j | Name | Not final. A rename must stay easy ([09](09-naming.md)) |
| k | Languages | **Resolved:** English first, built so that others can be added (section 14) |
