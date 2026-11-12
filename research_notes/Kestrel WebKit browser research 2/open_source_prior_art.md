# Open-source WKWebView browsers: prior art for Kestrel (macOS, WKWebView + AppKit)

Method: shallow clones of each repo (read-only, never built or run) into the scratchpad `priorart/` dir, LICENSE files read directly, GitHub API for archived/pushed status, a couple of web searches. Snapshot date 2026-11-12. "Verified" means I read the file or API field myself. Not legal advice.

Source base for clone-based facts: https://github.com/duckduckgo/apple-browsers (cloned 2026-11-12, HEAD pushed 2026-11-11/12), https://github.com/mozilla-mobile/firefox-ios, https://github.com/brave/brave-ios, https://github.com/minbrowser/min, https://github.com/beamlegacy/beam, https://github.com/LadybirdBrowser/ladybird, https://github.com/AdguardTeam/SafariConverterLib, https://github.com/brave/adblock-rust, https://github.com/groue/GRDB.swift, https://github.com/sparkle-project/Sparkle, https://github.com/duckduckgo/TrackerRadarKit.

## 1. DuckDuckGo macOS browser: license, trademark, and what can be extracted

### Takeaway
DuckDuckGo's code is plain Apache-2.0, the best-licensed and most complete AppKit/WKWebView reference, but the macOS app is a monolith where nearly every UI component imports DDG-specific modules (PixelKit, PrivacyConfig, AIChat, Subscription, feature flags). Clean extraction is realistic for a few leaf packages and for "read and re-implement" of the tab strip, not for drop-in copy.

### Cited Findings
**Repo status**
- Active repo is `duckduckgo/apple-browsers` (monorepo with `iOS/`, `macOS/`, `SharedPackages/`), Apache-2.0, not archived, last push 2026-11-12 — [GitHub API](https://api.github.com/repos/duckduckgo/apple-browsers), [repo](https://github.com/duckduckgo/apple-browsers)
- `duckduckgo/macos-browser`, `duckduckgo/iOS` and `duckduckgo/BrowserServicesKit` are all archived (last pushes 2025-07-17, 2025-02-19, 2025-02-24); BSK now lives in-tree at `SharedPackages/BrowserServicesKit` — verified via GitHub API; BSK clone's last commit 2025-02-16.
- README states the repo holds "the source code for the DuckDuckGo iOS and macOS browsers, and the libraries that are shared between them" — [README](https://github.com/duckduckgo/apple-browsers/blob/main/README.md)

**License and exclusions (read `LICENSE.md`)**
- `LICENSE.md` is "Copyright (c) 2025 Duck Duck Go, Inc." followed by the standard Apache License 2.0 text (markdown formatted) — verified, `apple-browsers/LICENSE.md`. Per-file headers (e.g. `macOS/DuckDuckGo/TabBar/View/TabBarViewController.swift`) carry "Copyright © 2020 DuckDuckGo" plus the Apache boilerplate.
- No `NOTICE` file exists at the repo root or within 3 levels (find returned nothing), so Apache section 4(d) NOTICE propagation is moot for DDG code itself — verified by `find`.
- The only trademark language in the license is Apache section 6: no permission to use trade names, trademarks, service marks or product names of the Licensor — verified, `LICENSE.md` line 44. The separate logo exclusion appears in the sister repo `duckduckgo/privacy-configuration` LICENSE: "does not apply to any DuckDuckGo logos or marks ... licensed separately under the CC BY-NC-ND 4.0" — verified from that LICENSE via API; I did not find the same sentence in `apple-browsers/LICENSE.md` (grep for "logo|marks" returned only the section 6 line). Treat logos/icons/brand assets under `macOS/DuckDuckGo/Assets.xcassets` and `AppIcons` as not licensed for reuse regardless.
- Duck Sans font: README says the project depends on a private `DuckSansFont` Swift package with their "licensed Duck Sans typeface"; external contributors must remove it and the app falls back to the system font — [README, "External contributors: Duck Sans package"](https://github.com/duckduckgo/apple-browsers/blob/main/README.md). So the font is proprietary and not in the repo.
- Data licenses differ from code: `duckduckgo/tracker-radar` data is CC BY-NC-SA 4.0 (commercial licensing on request) — [tracker-radar README](https://github.com/duckduckgo/tracker-radar#licensing). `duckduckgo/TrackerRadarKit` (the Swift parser, not the data) is Apache-2.0, last push 2026-08-13 — verified LICENSE. Using the Tracker Radar dataset in a shipped product is a non-commercial/ShareAlike problem; the DDG privacy-configuration repo needs its own check (its LICENSE carries the logo clause above; I did not verify its code/data license beyond that).

**Where things live (all under `macOS/DuckDuckGo/` unless noted)**
- Tab strip: `TabBar/View/` — `TabBarViewController.swift` (3,265 lines), `TabBarCollectionView.swift`, `TabBarScrollView.swift`, `TabBarViewItem.swift`, `TabBackgroundView.swift`, `TabBackgroundShapeView.swift`, `TabShadowView.swift`, `TabTitleView.swift`, `TabFaviconView.swift`, `SpinnerView.swift`; it is an NSCollectionView-based strip.
- Drag and drop between windows: `TabBar/View/TabDragAndDropManager.swift` (83 lines, small). Tear-off logic is inside `TabBarViewController` (not isolated; unverified in detail, I only saw file sizes and imports).
- Models: `TabBar/Model/TabCollection.swift`, `TabBar/ViewModel/TabCollectionViewModel.swift`, `TabIndex.swift`; tab policy helpers `TabBar/Tools/LoadingIndicatorPolicy.swift`, `TitleDisplayPolicy.swift`; pinned tabs `PinnedTabs/`.
- Tab suspension: `TabBar/ViewModel/TabSuspensionService.swift` (199 lines), `TabSuspensionUserScript.swift`, `Tab/TabExtensions/TabSuspensionExtension.swift`. Lazy loading on restore: `Tab/TabLazyLoader/{TabLazyLoader,TabLazyLoaderDataSource,LazyLoadable}.swift`.
- Previews/snapshots: `TabPreview/` (`TabPreviewViewController`, `TabPreviewWindowController`, `Model`, `Services`) and `Tab/TabExtensions/TabSnapshotExtension.swift`.
- Address bar/omnibox: `NavigationBar/View/` — `AddressBarTextField.swift`, `AddressBarTextEditor.swift`, `AddressBarViewController.swift`, `AddressBarButtonsViewController.swift`, `AddressBarTextSelectionNavigation.swift`, `PassiveAddressBarTextField.swift`; `NavigationBar/AddressBarSharedTextState.swift`.
- Suggestions: UI in `Suggestions/{Model,View,ViewModel}` (e.g. `SuggestionViewController`, `SuggestionContainerViewModel`, `SuggestionTableCellView`); the ranking engine is the `Suggestions` target of `SharedPackages/BrowserServicesKit/Sources/Suggestions/` (`ScoringService.swift`, `SuggestionLoading.swift`, `HistorySuggestion.swift`, `Bookmark.swift`, `BrowserTab.swift`, `APIResult.swift`, `Suggestion.swift`) — depends on `Common`, `FoundationExtensions`, `CombineExtensions`, `ConcurrencyExtensions` per `SharedPackages/BrowserServicesKit/Package.swift`.
- URLPredictor (URL vs. search classification): `SharedPackages/URLPredictor/Sources/URLPredictor/Classifier.swift`; it is a thin Swift wrapper over a Rust binary xcframework downloaded from `github.com/duckduckgo/url_predictor` release 0.3.13 (binaryTarget with checksum) — verified in `Package.swift`. License of `duckduckgo/url_predictor` not checked.
- Navigation layer: `SharedPackages/BrowserServicesKit/Sources/Navigation/` (`DistributedNavigationDelegate`, `NavigationResponder`, `ResponderChain`, `Navigation`, `NavigationAction`, `WebKitDownload`, etc.) — a responder-chain abstraction over WKNavigationDelegate; high-value reference, no AppKit.
- WebKit abstractions: `SharedPackages/BrowserServicesKit/Sources/WKAbstractions`; `macOS/LocalPackages/WebKitExtensions`.
- Downloads: `FileDownload/Model/` (`FileDownloadManager`, `WebKitDownloadTask`, `DownloadListItem`, `DownloadListViewModel`, `DownloadProgress`, `DownloadResumeData`) plus `View/`.
- Permissions UI: `Permissions/{Model,View,ViewModel,Inspector,Promo}`.
- Find in page: `FindInPage/{FindInPageModel,FindInPageViewController}.swift` (two files, easiest to lift).
- Favicons: `Favicons/Model/` (`FaviconManager`, `FaviconDownloader`, `FaviconSelector`, `FaviconImageCache`, `FaviconReferenceCache`) + `Favicons/Services/FaviconStore.swift` and `Favicons.xcdatamodeld` (Core Data).
- History/bookmarks storage: `SharedPackages/BrowserServicesKit/Sources/History/` (`HistoryCoordinator`, `HistoryStore`, `Visit`, `CoreData/`) and `SharedPackages/Bookmarks`; UI in `macOS/DuckDuckGo/History`, `Bookmarks`, `BookmarksBar`. Storage is Core Data, not SQLite/GRDB.
- Content blocking: `ContentBlocker/` (`ContentBlocking.swift`, `ContentBlockerRulesLists.swift`, `AppTrackerDataSetProvider.swift`) and `SharedPackages/BrowserServicesKit/Sources/ContentBlocking` (only two debug/event files in-tree; the rule compiler is in the `TrackerRadarKit` dependency pinned at exact 4.0.0 in BSK `Package.swift`) and `AdBlocking/`.
- Fire button: `Fire/{Model,View,ViewModel,Statistics,Resources}`. Fireproofing in `Fireproofing/`.
- Session restore: `StateRestoration/` (`AppStateRestorationManager`, `StatePersistenceService`, `Tab+NSSecureCoding`, `TabCollection+NSSecureCoding`, `TabCollectionViewModel+NSSecureCoding`, `TabRestorationData`, `WindowManager+StateRestoration`) — NSSecureCoding archives, plus `RecentlyClosed/`.

**Coupling (imports observed)**
- `TabBarViewController.swift` imports `AIChat`, `Lottie`, `RemoteMessaging`, `PrivacyConfig`, `PixelKit`, `DesignResourcesKitIcons`, `FoundationExtensions`, and contains many Duck.ai (`updateDuckAIChromeSegmentedControlState` etc.) and `PixelKit.fire(AIChatPixel...)` calls — verified by grep. Not extractable as-is.
- `TabBarViewItem.swift` imports `FeatureFlags_macOS`, `PrivacyConfig`, `DesignResourcesKitIcons`.
- `AddressBarTextField.swift` imports `AIChat`, `PixelKit`, `Subscription`, `PrivacyConfig`-adjacent modules, `AddressBarPerformance`, `DesignResourcesKit`, `UIComponents`.
- `SuggestionContainerViewModel.swift` imports `AIChat`, `PrivacyConfig`.
- Cleaner leaves: `TabLazyLoader.swift` imports only Combine, `Common`, `FoundationExtensions`, `os.log`; `TabSuspensionService.swift` imports `Common`, `Persistence`, `PixelKit`, `PrivacyConfig` (needs minor stripping); `TabDragAndDropManager.swift`, `FindInPageModel`.
- SharedPackages list includes `AIChat`, `Subscription`, `PixelKit`, `PrivacyConfig`, `DataBrokerProtectionCore`, `VPN`, `DDGSync`, `RemoteMessaging`, `WebExtensions`, `AutomationServer` — all DDG-service features Kestrel would not want.

### Inferences
- Best use: read as design reference and copy patterns; extracting files is feasible for `Navigation`, `Suggestions` scoring, `TabLazyLoader`, `FindInPage`, `TabDragAndDropManager` after removing pixel/config imports. Copying the 3k-line tab bar controller would drag in the whole DDG module graph; re-implementing a smaller strip with NSCollectionView using DDG's structure as a guide is likely less work.
- Apache-2.0 is compatible with a permissive Kestrel and, as a one-way street, can be included in a GPLv3 project (not GPLv2-only). Copied files must keep their headers and be marked as modified.

### Gaps
- Exact tear-off implementation location and whether any package other than the font has additional unlicensed assets not verified.
- Whether `apple-browsers/LICENSE.md` ever carried a logo exclusion in other branches/files; none found.
- `duckduckgo/url_predictor` (Rust) license not checked.

## 2. Firefox iOS (MPL-2.0)

### Takeaway
MPL-2.0 file-level copyleft; excellent modular `BrowserKit` Swift packages (TabDataStore, WebEngine, SiteImageView) with the MPL header on each file, but it is iOS/UIKit code, so it is useful for models and logic, not AppKit views.

### Cited Findings
- `LICENSE` is "Mozilla Public License, version 2.0"; GitHub API reports MPL-2.0; repo is active (pushed 2026-11-11), not archived — verified, [firefox-ios](https://github.com/mozilla-mobile/firefox-ios). `mozilla-mobile/firefox-ios-archive` returned 404 (not verified to exist).
- Tab persistence: `BrowserKit/Sources/TabDataStore/` — `TabDataStore.swift`, `TabData.swift`, `TabFileManager.swift`, `README.md`; `TabSessionStore.swift` per the tests path `BrowserKit/Tests/TabDataStoreTests/TabSessionStoreTests.swift`.
- Tab management: `firefox-ios/Client/TabManagement/` — `TabManager.swift`, `TabManagerImplementation.swift`, `Tab.swift`, `TabRestorer.swift`, `TabRestorationResult.swift`, `TabWebView.swift`, `TabContentScriptManager.swift`, `TabConfigurationProvider.swift`, `BackForwardList.swift`.
- Screenshots: `firefox-ios/Client/Frontend/Browser/ScreenshotHelper.swift`; `TabWebViewPreview`/`SwipeUpTabWebViewPreview` in TabManagement.
- WebEngine package: `BrowserKit/Sources/WebEngine/` — `Engine`, `EngineSession`, `EngineSessionDelegate`, `EngineView`, `EngineSessionScriptResponder`, `WKWebview/` subfolder, `Security/`; each file has the MPL header (verified `BrowserURL.swift`). It abstracts engine behind protocols, for a Gecko/WebKit swap.
- Favicons: `BrowserKit/Sources/SiteImageView/` (favicon URL processing, hero images, image processing).
- Other BrowserKit packages seen: `ContentBlockingGenerator`, `ExecutableContentBlockingGenerator`, `Redux`, `ToolbarKit`, `MenuKit`, `ComponentLibrary`, `UnifiedSearchKit`, `WebDataTransfer`.

### Inferences
- MPL files can be combined with proprietary or permissive code in a larger work, but any file copied (and modifications) must stay MPL-2.0 with source available, and the MPL header kept. For a GPL Kestrel, MPL-2.0 section 3.3 allows combination as a "Larger Work" (and secondary-license compat with GPL unless the file marks itself incompatible); for permissive Kestrel it becomes a mixed-license tree with MPL files separated.
- Firefox/Mozilla names and logos are trademarks, not licensed by the MPL (MPL-2.0 section 2.3 grants no trademark rights); not read from the Mozilla policy page, flagged unverified.

### Gaps
- Not inspected: `TabDataStore` coupling to `Common`; whether any Firefox files use the "Incompatible With Secondary Licenses" notice.

## 3. Brave (MPL-2.0)

### Takeaway
`brave-ios` is archived and frozen at 2024-03-13; development moved to `brave-core/ios/`, which is a Chromium-based (//ios, GN) build and not a WKWebView-friendly Xcode project. The reusable ideas are the adblock-rust-to-WebKit conversion and the old `ContentBlockerManager`, both MPL-2.0.

### Cited Findings
- `brave/brave-ios`: MPL-2.0, archived, last push 2024-03-13; README: "The iOS codebase has moved to https://github.com/brave/brave-core. This repository will be archived in the future." — verified, [README](https://github.com/brave/brave-ios). `brave/brave-core` MPL-2.0, active.
- Old Swift paths: `Sources/Brave/WebFilters/ContentBlocker/ContentBlockerManager.swift`, `ContentBlockerHelper.swift`; `Sources/Brave/Frontend/UserContent/UserScripts/Scripts_Dynamic/ScriptHandlers/Paged/ContentBlockerScriptHandler.swift`; tests `Tests/ClientTests/ContentBlockerManagerTests.swift`; shields in `Sources/BraveShields/` (`BraveShield.swift`, `ShieldPreferences.swift`, `BraveGlobalShieldStats.swift`); favicons in `Sources/Favicon`; storage in `Sources/Data`, `Sources/Storage`.
- Current brave-core: `ios/browser/api/brave_shields/` contains `adblock_engine.mm/.h`, `adblock_service.mm/.h`, `adblock_filter_list_catalog_entry*` (ObjC++ bridge to the Rust engine), alongside `ios/browser/api/{favicon,omnibox,url_sanitizer,safari_data_import,...}` — verified via GitHub API listing. File header: "Copyright (c) 2022 The Brave Authors ... Mozilla Public License v. 2.0".
- `brave/adblock-rust`: MPL-2.0, active (pushed 2026-11-12). README: the `content-blocking` feature converts ABP-style rules into Apple's content-blocking format for iOS and macOS — verified [README](https://github.com/brave/adblock-rust).
- Brave iOS `BraveCore` directory exists in brave-ios (`BraveCore/`), pointing to a prebuilt Chromium-derived framework; not examined in detail.

### Inferences
- If Kestrel wants uBlock-style filter lists compiled to WKContentRuleList, adblock-rust (Rust, MPL-2.0) is the strongest engine but needs a Rust toolchain/FFI; MPL file-level obligations apply only to modified adblock-rust files. Brave's `ContentBlockerManager` is a useful design reference for rule list compilation/caching/limits.
- Brave name/logo are trademarks; not licensed by MPL.

### Gaps
- Did not clone brave-core (huge); only API listings. Not verified that adblock-rust content-blocking output is under the 150k rule WebKit cap in practice.

## 4. Other browsers and tab-bar libraries

### Takeaway
Few permissive AppKit/WKWebView browsers exist. The only complete ones beyond DDG are GPL (Ora, MacPin) or abandoned (Beam). Kagi Orion Mac/iOS is closed. Ladybird dropped its AppKit port.

### Cited Findings
- **Ora Browser** (`the-ora/browser`): native macOS SwiftUI/WebKit "Arc alternative"; GPL-3.0 per GitHub API; 2,243 stars; last push 2026-09-17; has `THIRD_PARTY_NOTICES.md`, `Vendor/`, Sparkle appcast; README says in active development, not ready for daily use — verified via API/search. Code layout: `ora/{App,Core,Features,Shared,Resources,...}`. GPL-3.0: do not copy code into a non-GPL Kestrel. [repo](https://github.com/the-ora/browser). Search results gave conflicting GPL-2.0 (Mintlify, AlternativeTo) and MIT (`versecafe/ora`, unrelated repo); GitHub field says GPL-3.0.
- **Kagi Orion (macOS/iOS)**: WebKit-based, closed source; October 2026 news that Kagi is ending Linux/Windows development and open-sourcing those, with macOS/iOS remaining its focus; full release promised within 30 days of announcement, not confirmed — [AlternativeTo](https://alternativeto.net/news/2026/10/kagi-ends-development-of-orion-for-linux-and-windows-open-sources-code-to-community/), [OMG Ubuntu](https://www.omgubuntu.co.uk/2026/10/orion-linux-browser-development-ended). No `kagisearch/orion` repo found (API 404). Secondary reporting only.
- **Beam** (`beamlegacy/beam`): MIT per `LICENSE` file I read, though GitHub API says NOASSERTION and README License section says "TBD"; the README says official development "stopped in November 2022" and was open-sourced by ex-team; last push 2026-04-10; 75 stars; "Extern/" has AutoUpdate and RadBlock; README says it is not complete and only aims to build in debug. Layout: `Beam/`, `BeamCore/`, `BeamHelper/`. Check every vendored dir and the unclear README license before reuse. [repo](https://github.com/beamlegacy/beam)
- **SigmaOS**: proprietary commercial Mac browser; no official open-source repo found (GitHub search returns unrelated projects such as mit-pdos/sigmaos). Unverified beyond that.
- **Ladybird** (`LadybirdBrowser/ladybird`): BSD-2-Clause, very active. The commit "Meta+UI: Remove the AppKit port" of 2026-09-29 says the AppKit port "has fallen substantially behind the Qt port"; `UI/` now has `Qt`, `Android`, `Icons`, `cmake` only — verified via GitHub commits API and clone. macOS builds use Qt; not WKWebView anyway. `Documentation/Omnibox.md` exists (web-engine-agnostic omnibox notes). Useful only through git history of the removed `UI/AppKit` (BSD-2-Clause, AppKit tab/omnibox code, but it drives Ladybird's own engine, not WKWebView).
- **WebKit MiniBrowser**: `Tools/MiniBrowser/mac/` in `WebKit/WebKit` has `BrowserWindowController`, `WK2BrowserWindowController`, `SettingsController`, `ExtensionManagerWindowController`, `HistoryButton`, `MBToolbarItem`, `AutomationConnection`, xibs — verified by API. Files carry Apple BSD-2-clause-style headers ("Redistributions of source code must retain..."), checked on `AppDelegate.m`. WebKit has no single top-level LICENSE (API 404 for `LICENSE`); per-file headers (mixed BSD/LGPL across the tree). Reference for WKWebView API usage and settings only; no tab strip.
- **Min** (`minbrowser/min`): Apache-2.0, active (pushed 2026-11-08, 9.2k stars), but Electron/Chromium, not WKWebView (package.json electron 45.x). Useful as UX reference for omnibox/tabs/search; `LICENSE.txt` is standard Apache with unfilled template.
- **MacPin** (`kfix/MacPin`): GPL-3.0, pushed 2026-10-06; WebKit.swift/JavaScriptCore site-specific browser container, scripted via JS — GPL exclusion for permissive Kestrel. [repo](https://github.com/kfix/MacPin)
- **Tab-bar libraries**:
  - `MiMo42/MMTabBarView` (a fork of the classic Objective-C MMTabBarView): no license reported by GitHub (empty), last push 2022-03-22 — license unverified; the original MMTabBarView was BSD-style but I did not confirm. Gap.
  - `onekiloparsec/KPCTabsControl`: MIT, Swift, last push 2024-05-10 (last commit in clone 2023-12-30); dated, Safari/Xcode-style tab control, not Chrome-style.
  - `robin/LYTabView`: MIT per GitHub, last push 2018-12-24 (stale).
  - `manaflow-ai/bonsplit`: MIT (Copyright 2026 Alasdair Monk), a fork of `almonk/bonsplit` (MIT, pushed 2026-05-19); SwiftUI tab bar with split panes, drag/drop within and between panes, macOS 14+, Swift Package; fork active (pushed 2026-10-12). SwiftUI, not AppKit; Chromium-like strip not claimed.
  - No maintained AppKit Chrome-style strip library found in my searches; searches were limited (GitHub search only).

### Inferences
- Permissive, current, WKWebView-based reference code is basically DDG (Apache-2.0); GPL-3.0 projects (Ora, MacPin) are read-only inspiration unless Kestrel itself is GPL-3.0.
- For a Chromium-style strip, bonsplit/KPCTabsControl are not a fit as-is; custom NSCollectionView/NSView strip modeled on DDG's is the more likely route.

### Gaps
- MMTabBarView original repo and license not located; SigmaOS code availability; Orion open-source release status after 30 days.

## 5. Supporting libraries and licenses

### Takeaway
Everything needed is MIT/BSD/Apache/MPL except AdGuard's SafariConverterLib, which is GPL-3.0, plus the Tracker Radar data (CC BY-NC-SA).

### Cited Findings
- **GRDB.swift**: MIT ("Copyright (C) 2015-2025 Gwendal Roué"), active, latest release v7.12.0 — verified LICENSE and releases API. [repo](https://github.com/groue/GRDB.swift)
- **Sparkle**: GitHub shows NOASSERTION because `LICENSE` bundles several notices: MIT-style for Sparkle core (copyright Andy Matuschak, Elgato, Kornel Lesinski, Mayur Pawashe, C.W. Betts, Petroules, Big Nerd Ranch) plus bsdiff-style (Colin Percival), Yuta Mori (MIT-style), Orson Peters (zlib-style, "may not be removed or altered"), and Mark Hamlin (BSD-style) components. Latest release 2.10.1; pushed 2026-11-11 — verified LICENSE headings. Ship the full LICENSE text in the app's acknowledgments. [repo](https://github.com/sparkle-project/Sparkle)
- **AdGuard SafariConverterLib**: `LICENSE` is GNU GPL v3 (29 June 2007) — verified; no per-file headers observed in the converter sources I printed; last commit 2026-10-15. Converts AdGuard rules to Safari content-blocker JSON (`Sources/ContentBlockerConverter`, `Sources/FilterEngine`). It depends on `PunycodeSwift` (MIT) and `swift-psl` (MIT). Podspecs exist. GPL-3.0 library: linking it into a closed or permissive Kestrel would make the combined work GPL-3.0-bound. [repo](https://github.com/AdguardTeam/SafariConverterLib)
- **swift-psl** (`ameshkov/swift-psl`): MIT; public-suffix list wrapper, active (pushed 2026-11-11). **PunycodeSwift** (`futamura/PunycodeSwift`, previously `gumob/`): MIT. The Public Suffix List data itself is MPL-2.0 (publicsuffix.org; not re-verified in this session, flag).
- **adblock-rust**: MPL-2.0, see section 3.
- **TrackerRadarKit**: Apache-2.0 (code), data CC BY-NC-SA — section 1.
- **Favicon libraries**: DDG `Favicons/` (Apache-2.0, Core Data tied) and Firefox `SiteImageView` (MPL-2.0) are the working examples found; no standalone favicon library was evaluated in this pass. Gap.

### Inferences
- A safe stack: GRDB (MIT) for storage, Sparkle (MIT-style bundle) for updates, swift-psl (MIT) for domain parsing, TrackerRadarKit (Apache-2.0) only if a compatible data source is chosen, adblock-rust (MPL-2.0) for filter lists.

### Gaps
- Public Suffix List license, WebKit content-rule-list limits per rule list not re-verified here.

## 6. License compatibility for Kestrel (not legal advice)

### Takeaway
Permissive code (Apache-2.0, MIT, BSD) can go into any Kestrel license provided notices are kept; MPL-2.0 stays file-level copyleft; GPL code forces GPL on the combined work; no license here grants brand rights.

### Cited Findings
- Apache-2.0 requires (section 4): include license copy, mark changed files, retain copyright/patent/trademark/attribution notices in source, reproduce NOTICE content if any, and grants no trademark rights (section 6) — verified in DDG `LICENSE.md`. The patent grant terminates if you sue over patents covering the Work.
- MPL-2.0: modifications to MPL files and files you copy remain MPL and must be offered as source; separate new files can use another license; "Larger Work" combination permitted (MPL text, from the Firefox/Brave LICENSE files I read; sections not individually quoted).
- GPL-3.0 (SafariConverterLib, Ora, MacPin): linking or copying makes the combined distributed work GPL-3.0; incompatible with a permissive or closed Kestrel and with Mac App Store distribution terms (MAS terms and GPL have a known conflict; general knowledge, not verified in this session).
- Apache-2.0 is one-way compatible with GPL-3.0 (not GPL-2.0-only); MIT/BSD compatible with both.
- Brand: DDG sections above, Firefox/Brave names and logos, DDG logos CC BY-NC-ND (in privacy-configuration LICENSE) — do not reuse names, icons, Duck Sans, or the "DuckDuckGo" strings in User-Agent/default search integrations. DDG-specific endpoints (e.g. its suggestions API, remote config) are service-terms questions not covered by the code license, unverified.

### Inferences
- Recommended safe path: study GPL code without copying; copy only from Apache/MIT/BSD with a `THIRD_PARTY_NOTICES` file listing source file, upstream commit and license; quarantine any MPL files in their own directory with headers intact.

### Gaps
- No legal review; Mac App Store/GPL interplay and MPL secondary-license compatibility need counsel if Kestrel picks a copyleft license.
