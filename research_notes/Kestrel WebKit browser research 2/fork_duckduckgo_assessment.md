# Fork DuckDuckGo macOS browser (+ WKWebExtension) vs build Kestrel from scratch

Snapshot: shallow clone of github.com/duckduckgo/apple-browsers at commit 8531546 (2026-11-11), read only, nothing built or run. Local clone: /private/tmp/claude-501/-Users-antoine-kestrel/75e7a61f-a0c3-4f60-a96b-2a9d2c5696a1/scratchpad/ddgfork/apple-browsers. Today is 2026-11-12. "Confirmed" = read in code/docs/GitHub API; "Inferred" = my reasoning.

Headline: the premise is out of date. DuckDuckGo's macOS app ALREADY contains a large, production-grade WKWebExtension implementation (about 75 Swift files reference WKWebExtension), including Chrome Web Store install, toolbar buttons, popups, permission prompts and native messaging. It is gated: only an allow-list of Bitwarden / 1Password / LastPass / iCloud Passwords / Dark Reader is installable by users, controlled by DDG's remote config. Proton Pass and uBlock Origin Lite are not in the allow-list. Third parties have already forked it to unlock arbitrary extensions.

## 1. Licence, trademarks, what must be renamed or removed, contribution terms

### Takeaway
Code is Apache-2.0, so a fork is legally easy. Obligations are: keep copyright/NOTICE text, do not use DuckDuckGo names/marks, and do not ship the proprietary Duck Sans font. A fork needs a rename and rebrand of assets, but no licence barrier.

### Cited Findings
- LICENSE.md is Apache License 2.0, "Copyright (c) 2025 Duck Duck Go, Inc."; GitHub API reports spdx Apache-2.0 — [LICENSE.md](https://github.com/duckduckgo/apple-browsers/blob/main/LICENSE.md) (read locally)
- Apache section 6: "This License does not grant permission to use the trade names, trademarks, service marks, or product names of the Licensor" — same file. Section 4 requires retaining copyright/patent/trademark/attribution notices and a NOTICE file if present; I found no NOTICE file in the repo (searched `find -iname 'NOTICE*'`: none).
- Section 3 patent grant terminates if you sue for patent infringement over the Work — same file.
- Duck Sans is proprietary (Fontwerk, licensed to DDG): "Duck Sans font files are not licensed under the Apache License... You may not extract, copy, distribute, modify, or use Duck Sans font files for any purpose outside of running this software as distributed by DuckDuckGo." Fix: remove the private `DuckSansFont` Swift package; app falls back to the system font — [README](https://github.com/duckduckgo/apple-browsers/blob/main/README.md)
- Other licence note: the bundled Dark Reader extension ships with its own `DarkReader-LICENSE.txt` in `SharedPackages/WebExtensions/Sources/WebExtensions/BundledWebExtensions/` (read locally).
- CONTRIBUTING.md: bug-fix PRs welcome after opening an issue; "Refactoring and product/feature changes: These changes won't be considered and pull requests will be closed." No CLA mentioned in CONTRIBUTING.md — [CONTRIBUTING.md](https://github.com/duckduckgo/apple-browsers/blob/main/CONTRIBUTING.md)
- README says macOS non-DDG developers must pick their own team and bundle ID in Signing & Capabilities — README.

### Inferences
- Need to rename app, bundle IDs, app groups, icons/logo, "DuckDuckGo" strings, URLs (help.duckduckgo.com, etc.) and not imply affiliation. App icons/logos are DDG marks, not covered by Apache (inferred from section 6).
- Upstreaming an extension-support feature to DDG is pointless: they do not accept feature PRs, and they are building it themselves.

### Gaps
- Did not check whether other bundled third-party assets (SVG/Lottie/etc.) carry non-Apache licences; no top-level third-party notices file found.
- Did not read DDG's separate trademark/brand-use policy page.

## 2. Size, structure, build requirements, can an outsider build it?

### Takeaway
Very large (roughly 0.5M lines of Swift used by the macOS app plus a large test suite), multi-target, and built for DDG's team, but README documents an external-contributor path. Build from a fresh clone is plausible after removing one private package and setting your signing team; I could not verify without building.

### Cited Findings
- Monorepo `apple-browsers` holds iOS and macOS apps plus shared packages; created 2024-12-16, 274 stars, 204 open issues, about 86 contributors (GitHub API: repo + contributors page count).
- Swift line counts I measured (`find -name '*.swift' | xargs cat | wc -l`, includes comments/licence headers): macOS/DuckDuckGo app ~287k; macOS/UnitTests ~167k; macOS/LocalPackages ~88k; SharedPackages ~452k (includes tests, iOS-only and VPN/DBP code). iOS app is separate.
- macOS targets: main app, DuckDuckGoVPN, DuckDuckGoDBPBackgroundAgent, NetworkProtectionAppExtension, NetworkProtectionSystemExtension, VPNProxyExtension, DBPE2ETests, UI/Integration/Performance/Sync E2E tests — `ls macOS`.
- SharedPackages: AIChat, BrowserServicesKit (Navigation, Suggestions, History, Bookmarks, DDGSync, Subscription, PrivacyConfig, ContentBlocking, UserScript, WKAbstractions, DuckPlayer, etc.), Networking, PixelKit, URLPredictor (Rust-backed `URLPredictorRust`), VPN, WebExtensions, DataBrokerProtectionCore, Onboarding, etc.
- macOS LocalPackages include AddressBarPerformance, NewTabPage, HistoryView, PreferencesUI-macOS, AppUpdater (Sparkle), BWIntegration, Freemium, SubscriptionUI, SyncUI-macOS, NetworkProtectionMac, UserScriptActionsManager.
- Submodules: `privacy-reference-tests` (public duckduckgo repo, tests only) and `SnapshotReferences` = `duckduckgo/apple-browsers-snapshots` — `.gitmodules`. README: run `git submodule update --init --recursive`.
- Private dependency: `DuckSansFont` Swift package; "building a fork without access will fail at SPM resolution" until removed — README.
- Deployment target in macOS xcconfig: `MACOSX_DEPLOYMENT_TARGET = 12.3` (that xcconfig is the one I read; extension code is `@available(macOS 15.4, *)`).
- Release process is in GitHub Actions (many `macos_*` workflows: notarized, App Store, alpha, hotfix, Sparkle) plus fastlane; DDG tooling uses Asana, SwiftLint, Danger. These are DDG-internal and irrelevant to a fork.
- The unofficial extension fork says it was built with Xcode 27.0 and needs the macOS 15.4+ SDK; its `fork/build.sh` produces an ad-hoc signed app — [AxxzyWasTaken/duckduckgo-extension-support](https://github.com/AxxzyWasTaken/duckduckgo-extension-support). This is evidence that outsiders can build it.

### Inferences
- The app embeds network extension / system extension / VPN / DBP targets that need entitlements and signing; a fork would delete those targets (Network Protection needs Apple-granted entitlements an outsider will not have). Deleting them is likely moderate work (project file surgery), not verified.
- I did not find a minimum Xcode version in README; use latest Xcode.

### Gaps
- Not verified: whether `apple-browsers-snapshots` submodule is public or needed to build (it is used for snapshot tests; likely not for building the app).
- Not verified by actually building; I did not run anything.
- Exact external-build success depends on other secrets (API keys, remote-config endpoints); see section 3.

## 3. Coupling to DuckDuckGo services

### Takeaway
Deeply coupled. Remote privacy config and feature flags gate even extension functionality; pixels, Duck.ai, subscription, sync, DBP, VPN touch hundreds of files. Neutralising is feasible mechanically (stub/remove) but is a multi-week demolition project that also fights upstream merges.

### Cited Findings
- File counts in macOS app referencing: AIChat/duck.ai ~248 files; Subscription ~180 files; PixelKit/Pixel.fire ~329 files (my grep, `macOS/DuckDuckGo/**/*.swift`).
- Feature flags are remote-driven through the privacy config: e.g. `.webExtensions` is `Config(defaultValue: .enabled, source: .remoteReleasable(ExtensionManagementSubfeature.isLaunchedExtensions)...)`; many CPM (cookie pop-up management) subfeatures similarly — `macOS/LocalPackages/FeatureFlags-macOS/Sources/FeatureFlags/FeatureFlag.swift`.
- The Chrome Web Store catalog (which extensions are installable) is read from the remote privacy config: `ChromeWebStoreCatalog.extensionIDs` requires `chromeWebstorePatching` and `isLaunchedExtensions` to be enabled and reads per-extension subfeatures (`ExtensionsCatalogSubfeature`: bitwarden, onePassword, lastPass, iCloudPasswords, darkReader) — `SharedPackages/WebExtensions/Sources/WebExtensions/ChromeWebStore/ChromeWebStoreCatalog.swift`, `PrivacyFeature.swift` line ~1106.
- Hard-coded DDG endpoints in URL helpers (e.g. `https://duckduckgo.com`, `help.duckduckgo.com`) — `macOS/DuckDuckGo/Common/Extensions/URLExtension.swift` ~524-555.
- Pixel/telemetry per extension (e.g. bitwarden DAU pixel) — `MacOSWebExtensionPixelFiring.swift`. Unofficial fork disables "Usage pixels, wide events, ATB install statistics and crash report uploads" and the Sparkle updater (otherwise updater replaces the app with stock DDG) — fork README.
- macOS top-level folders show the breadth: AIChat, Autoconsent, Autofill, Bookmarks, DataImport, DBP, Email, Freemium, Fire, Fireproofing, HomePage, History, MaliciousSiteProtection, PrivacyDashboard, Subscription, Sync, etc. — `ls macOS/DuckDuckGo`.
- Native messaging is Sparkle-build only; "The App Store sandbox cannot launch another app's host" (code comment in `WebExtensionManager+macOS.swift`). Sandbox also matters for Proton Pass: see section 5.

### Inferences
- Stripping effort: remove/stub VPN, DBP, Subscription/Freemium, Duck.ai, Sync, Email protection, Pixels, RemoteMessaging, remote config fetch (replace with a local static privacy config + hard-coded flags). I estimate 3-6 weeks of focused work for a solo dev to get a clean, compiling, neutral build, and it must be repeated in part on each upstream merge because pixel and flag calls are sprinkled across hundreds of files. This is an estimate.
- A cheaper alternative to stripping: keep the pieces but point config to a local static JSON, and disable networked services via flags (what the unofficial fork seems to do). Less clean, still DDG-coded.
- Search: default is DDG search with DDG-specific suggestions; swappable but wired into omnibox, new tab page and SERP detection (inferred).

### Gaps
- Did not measure which of the DDG services fail hard if endpoints are unreachable.

## 4. Existing WebExtension support and DDG's public stance

### Takeaway
DDG has built a real WKWebExtension stack for macOS (and iOS) and is shipping it in stages, initially for password managers; official public docs I could find still frame extensions as limited. Unofficial community fork exists that unlocks any extension.

### Cited Findings
- Code: `SharedPackages/WebExtensions` package (Manager, Loading, Lifecycle, ChromeWebStore with downloader/verifier/updater, NativeMessaging, Messaging, Scriptlets, APICompatibility, Badge, Privacy, Shortcuts, Storage) plus 20+ macOS files in `macOS/DuckDuckGo/WebExtensions` (toolbar updater, popup, permission prompt, alerts, `Tab+WKWebExtensionTab`, `MainWindowController+WKWebExtensionWindow`, native messaging host sessions, autofill takeover) and iOS files — local read.
- Bundled first-party extensions (zips): `duckduckgo-embedded-web-extension` (cookie pop-up management, "CPM"), `content-blocker-extension-apple`, `darkreader`, `search-token-extension`; plus `WebExtensionSources/search-token` at repo root (an MV3 extension that sets a DNR header rule and uses native messaging) — local read.
- Availability: `isAvailable` is just `#available(macOS 15.4, *)`; `isExtensionManagementAvailable` = available AND `.webExtensions` flag (default enabled, remotely controlled) — `WebExtensionAvailability+macOS.swift`.
- Catalog gating: Chrome Web Store installs only for catalog IDs; `ChromeWebStoreService` returns `.unsupported` unless `catalog.contains(identifier)` — `ChromeWebStoreService.swift` ~273. `ChromeWebStoreID` constants: Bitwarden `nngceckbapebfimnlniiiahkandclblb`, 1Password, iCloud Passwords. Download source: `clients2.google.com/service/update2/crx` with `prodversion=154.0.0.0`.
- Per-extension feature flags: `webExtensionBitwarden`, `webExtensionOnePassword`, `webExtensionICloudPasswords`; also `webExtensionsPermissions` (default `.internalOnly` at snapshot), `webExtensionNativeMessaging`, `webExtensionUpdateDiscovery` (default enabled) — `FeatureFlag.swift` ~88-155, 819-844.
- Arbitrary third-party install exists only in internal Debug menu: "Install web extension" > Bitwarden / "Other..." (load from disk) — `WebExtensionsDebugMenu.swift`; PR #7133 (2026-10-06): "Impact: None for users: third-party extensions can only be installed from the Debug Menu." — [PR 7133](https://github.com/duckduckgo/apple-browsers/pull/7133)
- PR #7110 (2026-10-05): "Bitwarden from the Chrome Web Store now starts and works for internal testers: its popup opens, the vault unlocks, and it can be set as the default password manager. Chrome builds rely on browser behaviour WebKit doesn't have, so the missing pieces are filled in for third-party extensions only." Popup closes on outside click, second click on button, tab switch, or self-close — [PR 7110](https://github.com/duckduckgo/apple-browsers/pull/7110)
- PR #7943 (2026-11-06): the old native Bitwarden desktop-app integration is being retired; Passwords & Autofill settings links to "Bitwarden browser extension" in a new Settings > Extensions pane — [PR 7943](https://github.com/duckduckgo/apple-browsers/pull/7943). Other PRs: Installed/Uninstalled Extensions Management UI (#7715, #7679), update handling (#8037, #8063), 1Password and LastPass PoCs (#6715, #6901, open WIPs).
- Public help text (older): Bitwarden-in-DDG was a native-app integration, not extensions; DDG "doesn't generally support browser extensions" per forum/Wikipedia-type sources (undated, likely outdated) — [Bitwarden help](https://bitwarden.com/help/duckduckgo-macos-browser-integration), [Wikipedia](https://en.wikipedia.org/wiki/DuckDuckGo_Private_Browser)
- Unofficial fork "DuckDuckGo with extensions": "DuckDuckGo already ships WebKit's extension engine inside the browser, but it's switched off behind a remote flag and has no UI for installing your own extensions. This fork turns it on and adds the missing pieces." Adds Install Extension from .crx/.zip/folder/CWS link, toolbar buttons, Settings > Extensions, separate bundle ID, no pixels, no Sparkle. Requires macOS 15.4+. Pushed 2026-09-26; 0 stars; changes are commits rebased on upstream release tags — [AxxzyWasTaken/duckduckgo-extension-support](https://github.com/AxxzyWasTaken/duckduckgo-extension-support). Single-author, new, unproven (caution).

### Inferences
- DDG's roadmap (confirmed direction): official extension support is coming, starting with a password-manager allow-list. Likely a curated catalogue, not "any extension". Whether Proton Pass or uBO Lite will be added is unknown; Proton Pass is not in the catalog enum today.
- Bundled content-blocker is a DDG content-blocker extension; no uBO Lite (MV3 DNR) support is claimed. uBO Lite is MV3 declarativeNetRequest-heavy; DDG's `search-token` extension already uses DNR, so some DNR plumbing is exercised, but WebKit's DNR coverage is the limiting factor (inferred).
- Because user wants only Proton Pass and uBO Lite, the main risk is whether those two work in WKWebExtension, which is the same risk for a scratch build.

### Gaps
- No official DDG blog/help page for the extensions rollout found via search (search returned only old pages). Marking as unconfirmed whether any public statement/timeline exists.
- Did not test Proton Pass or uBO Lite compatibility; no source found on either under WKWebExtension.

## 5. What adding / enabling WKWebExtension involves in the DDG architecture

### Takeaway
Mostly already done: Tab and window conformance, toolbar buttons, popup, permission prompt, native messaging, update checks. For the user's two extensions the work in a fork is small to moderate: widen the catalog gate (or add local install), fix compatibility gaps specific to Proton Pass/uBO Lite, and handle sandbox/native-messaging constraints.

### Cited Findings
- `Tab+WKWebExtensionTab.swift` (208 lines) and `MainWindowController+WKWebExtensionWindow.swift` (123 lines) implement the tab/window protocols; `WebExtensionWindowTabProvider+macOS.swift` ties them to `windowControllersManager`; one toolbar button per extension per window in `WebExtensionNavigationBarUpdater` (519 lines), which doubles as the popup anchor — local read.
- Permission prompts: `WebExtensionPermissionController` + `WebExtensionPermissionPrompt` (flag `webExtensionsPermissions`, default internalOnly at snapshot) — `WebExtensionManager+macOS.swift`.
- Native messaging: `NativeMessagingHandler` only in Sparkle (Developer ID) builds, flag-gated — `WebExtensionManager+macOS.swift`. Needed by extensions that talk to a desktop app (Proton Pass does not require it as far as I know — unverified; 1Password does).
- Compatibility shims for third-party Chrome extensions: `WebExtensionPageStubUserScript` (API placeholders; comment says without them "Bitwarden's pop-out hangs on the first API WebKit lacks"), `WebExtensionAPICompatibilityLog` window, `WebExtensionAutofillTakeover` (uses `chrome.privacy.services` to turn off built-in autofill when an extension becomes default password manager) — local read. Stubs use "WebKit's private match-pattern user script initializer" (PR 7133) i.e. private API; fine outside the App Store, a risk for Mac App Store distribution.
- Per-profile: `WKWebsiteDataStore` handling appears in the extensions code (CPMNetworkProcessRecovery); extension toolbar has `isPrivateWindow` param — local read. DDG has no profile concept (section 7), so one extension controller per app. Kestrel needing profiles would require restructuring controller/context per profile (inferred).
- Extensions run in a Tab model with `TabExtensions` plug-in system (`TabExtension` protocol, `ChromeWebStoreTabExtension`) — local read.
- Extension background pages for CPM have had a lot of reliability workaround code (`CPMBackgroundWebViewGraveyard`, `CPMNetworkProcessRecovery`, `CPMMessagingHealthMonitor`, late-document recovery flags) — local read; this indicates WKWebExtension service-worker/background lifecycle is fragile in WebKit (inferred: whoever builds on WKWebExtension inherits it, DDG or scratch).

### Inferences
- Fork route for the user's goal: (a) change `ChromeWebStoreCatalog.contains` or the Debug "Other..." path to an always-on local/remote-less allow policy, (b) force flags on, (c) add UI entry points. The unofficial fork did essentially this. Effort for a working Proton Pass + uBO Lite on top of DDG: days to ~2 weeks including debugging compat (estimate).
- Scratch route: you must write all of this: WKWebExtensionController setup, tab/window protocol conformance, toolbar/popup anchor, permission delegate, CRX download/unpack (Chrome Web Store CRX3 verification), update checks, API-gap shims, native messaging. DDG's WebExtensions package is Apache-2.0 and mostly UIKit/AppKit-light; a vendoring candidate (inferred, but it depends on DDG PrivacyConfig, PixelKit and BrowserServicesKit types — expect to cut those seams).

### Gaps
- Did not read the WebKit source for host requirements; did not read Apple's WKWebExtension docs (the DDG code is itself a working reference).
- Proton Pass specifics (does it need native messaging / passkey interplay with WebKit's autofill) not researched.

## 6. Upstream-merge burden

### Takeaway
Extremely high velocity. A solo long-lived fork of the full app is not realistic unless the delta is kept tiny.

### Cited Findings
- About 784 commits in the 30 days before 2026-11-12 (GitHub search API `committer-date:>2026-10-12` total_count) — high churn across a repo with iOS+macOS+packages.
- macOS release tags: weekly-ish version bumps, e.g. 1.216.0 build 872 (2026-11-10), 1.215.0 (2026-11-09), 1.214.0 (2026-11-02); many build tags between — GitHub releases API. iOS 7.246.0 builds the same week.
- Repo moved from `duckduckgo/macos-browser` to the `apple-browsers` monorepo (created 2024-12-16) — GitHub API created_at; README says it holds iOS+macOS+shared packages.
- Extension code itself is moving: new PRs on 2026-10/11 (update discovery, URL mapping, embedded extension updates) — GitHub issues search. The unofficial fork keeps changes as commits rebased onto upstream release tags, which is the pattern they use to cope — fork README.

### Inferences
- Merge cost scales with the delta. A "flip flags + add UI + rebrand" delta (the unofficial fork's approach) is rebase-able per release; a "strip VPN/DBP/subscription/AI/sync/pixels" delta touches hundreds of files and conflicts constantly. You could instead stay on a pinned release and cherry-pick security/WebKit fixes (inferred; fine for a personal browser, riskier for a public one).
- DDG's flag/privacy-config structure means big refactors in the tab/window layers are frequent (the notes on Tab/TabCollectionViewModel changes are visible via the many tab-related flags like `sharedPinnedTabWindowClose`); I did not measure refactor frequency directly.

### Gaps
- Did not compute churn on specific files (Tab.swift, TabCollectionViewModel) because the clone is shallow.

## 7. Fork vs scratch against Kestrel's goals

### Takeaway
DDG already has many mature building blocks (lazy loading, suspension, previews, downloads, permissions, find, history, bookmarks, content blocking, extension host), but it is built around DDG's UX assumptions (no profiles, a DDG-style tab bar, Fire button model). Kestrel's differentiators (instant new tab, snapshot overlay switching, sleep policy, profiles, Chromium-style layout) would partly fight that architecture.

### Cited Findings
- Tab suspension/sleeping already exists: `TabSuspensionService`, `TabSuspensionUserScript`, `TabSuspensionDebugMenu`, plus tab bar and `TabCollectionViewModel` integration — local file listing under `macOS/DuckDuckGo/TabBar/ViewModel/`.
- Tab previews/snapshots: tab bar hover previews and `TabBarViewItem` involve snapshot/preview logic (grep hit); `AddressBarPerformance` local package exists — local read. I did not read these implementations.
- "Fire Window" = burner/ephemeral windows (122 files mention burner); this is private-window style, not profiles. No profile feature in the app: only data-import "profile pickers" (`NewProfilePickerView`, `ChromiumProfileDatabaseInspector`) matched my search for profile — local read. So: DDG does NOT have real profiles.
- Other pieces present: Bookmarks, BookmarksBar, FileDownload, FindInPage, Geolocation, JSAlert, Favicons, History, HistoryView, NewTabPage package, Fireproofing, MaliciousSiteProtection, Autofill, DataImport (Chrome/Firefox/Safari profile import) — `ls macOS/DuckDuckGo`.
- Reusable library candidates: BrowserServicesKit `Navigation` (WKNavigationDelegate responder chain), `Suggestions`, `History`, `UserScript`, `WKAbstractions`; `URLPredictor` (Rust-backed); `NewTabPage`, `HistoryView`; `WebExtensions` — `SharedPackages/` and `macOS/LocalPackages/` listings. Each are in-repo Swift packages under the repo's Apache-2.0 licence.
- The user liked DDG's browser after 5 minutes (context given by the requester; not independently verified).

### Inferences
- Where DDG helps most: extension plumbing, navigation layer, downloads, permissions, suspension, history/bookmarks. Where it fights Kestrel: no profiles (adding true profiles means a data store per profile through tab, extension, fire, history, bookmarks and settings layers: a deep change), tab strip/omnibox are DDG's AppKit components with tight coupling to Tab view models, new tab page is a web-based NTP package, startup performance is dominated by DDG services (instant new tab would need re-engineering), and efficiency is hurt by always-on services (VPN, DBP, sync, pixels, remote config). These are my judgments, not measured.
- The "minimal UI" goal is the opposite of DDG's feature-rich app; much of the UI work is removal.
- Efficiency/RAM numbers for DDG vs a lean WKWebView app: not measured.

### Gaps
- Did not read the tab suspension, preview or new-tab implementations in depth; behaviour vs Kestrel's design not verified.
- No evidence on startup time or memory.

## 8. Other fork bases (short)

### Takeaway
I did no dedicated research here; nothing found that beats DDG as a starting point, and the unusual finding is that DDG already ships the extension host.

### Cited Findings
- None collected with sources in this pass. Search results surfaced only the unofficial DDG extension fork (above) and the old Chromium-style extension repo `duckduckgo/duckduckgo-privacy-extension` (an extension, not a host).

### Inferences
- From general knowledge (uncited, verify before relying on it): WebKit's MiniBrowser is BSD-licensed and a reference for WKWebExtension hosting but not a product; Firefox iOS is iOS-only and MPL-2.0; few permissive macOS WKWebView browsers have extension hosting. DDG is likely the only open implementation of WKWebExtension host with Chrome Web Store install at this scale.

### Gaps
- MiniBrowser, Firefox iOS, and other WKWebView macOS browsers (e.g. smaller GitHub projects) were not researched in this pass.

## 9. Recommendation, effort estimate, risks, hybrid

### Takeaway
Do not fork-and-maintain the whole DDG app for Kestrel. Recommended: build Kestrel from scratch (WKWebView + AppKit) and vendor/port selectively from DDG's open-source `WebExtensions` package and a few shared packages, using DDG's code as a reference implementation for WKWebExtension hosting. If the user's overriding wish is "DDG's browser but with Proton Pass and uBO Lite, tomorrow", the fastest path is a thin patch fork (flip gates + local install), accepting DDG's architecture and rebase cadence.

### Cited Findings (supporting)
- All needed extension code is already in Apache-2.0 repo — see section 4/5 sources.
- High upstream churn: ~784 commits in 30 days and weekly macOS releases — section 6.
- DDG has no profiles; DDG's extension gating is remote and allow-listed — sections 4, 7.

### Rough effort comparison (ESTIMATES by me, not sourced; solo developer, focused work)
- Thin-patch DDG fork (unlock extensions, local install UI, disable pixels/updater, rename, ad-hoc or own signing): about 1-2 weeks to a usable daily-driver, plus about 1-3 days per upstream release to rebase if kept tiny. Unofficial fork shows this is feasible. Does not deliver Kestrel's UX goals (instant NTP, profiles, Chromium-like layout, minimal UI).
- Full neutral DDG fork (strip VPN/DBP/subscription/AI/sync/pixels/remote-config): about 4-8 weeks, then ongoing merge pain; likely end up diverging permanently (no more merges).
- Kestrel from scratch with extensions: browser shell and tab model, omnibox, history/bookmarks, downloads, permissions: months for a polished result, but the extension part can be shortened to about 2-4 weeks by porting DDG's patterns (WKWebExtensionController wiring, Tab/Window conformance, CRX install, popup anchoring, API-gap shims). Profiles designed in from day one.

### Risks
- WKWebExtension on WebKit is the main risk in both paths: DDG's own code contains extensive recovery logic for background page failures and API stubs for missing Chrome APIs, and uses a private WebKit initializer; Proton Pass (passwords + passkeys) and uBO Lite compatibility is untested by me.
- Passkeys: WebAuthn in third-party browsers on macOS requires the browser-passkey entitlement / system integration, and extension-provided passkeys depend on `chrome.privacy`/WebAuthn APIs WebKit may not expose (unverified; flag for separate research).
- Legal/branding for a DDG fork: must rename, drop Duck Sans, keep notices.
- Maintenance: DDG may ship its own complete extension UI soon; a patch fork's value shrinks then, and the user could simply use DDG (that is the "wait" option: watch the `webExtensions` flag and catalog; Proton Pass and uBO Lite are absent today).

### Hybrid options
1. Scratch Kestrel + vendor `SharedPackages/WebExtensions` (cut PrivacyConfig/PixelKit/BrowserServicesKit seams) as the extension layer, keeping the Apache notices.
2. Scratch Kestrel + reuse of `Navigation`, `Suggestions`, `History`, `UserScript`, `WKAbstractions`, `URLPredictor` if they build standalone (not verified; they depend on other BSK packages, so check dependency graphs first).
3. Immediate stopgap: use the unofficial extension fork or a local thin patch of DDG to test whether Proton Pass and uBO Lite work under WKWebExtension at all, before investing in Kestrel's extension layer. This de-risks the key unknown cheaply (a spike of about 1-2 days).

### Gaps
- No empirical test of Proton Pass / uBO Lite on WKWebExtension; no build performed; no startup/memory measurement; MiniBrowser and other bases not researched; DDG official statements on the extension roadmap not found.
