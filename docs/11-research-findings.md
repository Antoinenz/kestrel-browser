# 11 - Research findings

Resolved answers to the "verify" items in docs 00-10. Source: [`reports/Kestrel WebKit browser research 2.md`](../reports/Kestrel%20WebKit%20browser%20research%202.md) (full report, with every link) and the notes in [`research_notes/`](../research_notes/).

**Labels**
- **Confirmed**: the source was read (Apple docs, WebKit/DuckDuckGo/other source files, repo metadata).
- **Likely**: inference, search snippet, or user reports.
- **Unknown**: needs a Mac to answer.

**Caveats that apply to everything below**
- All WebKit behaviour was read from WebKit `main`, **not** from shipping macOS. Nothing was run. "Confirmed" for a WebKit item means "confirmed in `main`".
- The "~10 s decoded-image discard" claim found no source or constant. It is **UNCONFIRMED** and must not be treated as fact.
- Safari's own tab-unload/discard policy is undocumented. Why Safari shows blank tabs cannot be settled from the evidence.
- Effort estimates (fork 1-2 weeks thin, 4-8 weeks strip; extension port 2-4 weeks) are the notes' own estimates, not measurements.

## 1. Extensions

| Finding | Status | Source |
|---|---|---|
| `WKWebExtension`, `WKWebExtensionContext`, `WKWebExtensionController` and its delegate are public API from macOS 15.4 | Confirmed | [Apple docs](https://developer.apple.com/documentation/webkit/wkwebextension.md), [delegate](https://developer.apple.com/documentation/webkit/wkwebextensioncontrollerdelegate.md) |
| WebKit `main` implements declarativeNetRequest, scripting (incl. `world: "MAIN"`), MAIN-world manifest content scripts, storage, alarms, webNavigation, action popups, nativeMessaging; background as non-persistent service worker, scripts or page | Confirmed (in `main`) | [WebExtension.cpp](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/UIProcess/Extensions/WebExtension.cpp) |
| DNR limits: 100 static rulesets, 50 enabled at once, 30,000 dynamic + session rules | Confirmed (in `main`) | [WebExtensionConstants.h](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/Shared/Extensions/WebExtensionConstants.h) |
| `webRequest` is observation-only; `"blocking"` is silently dropped, so MV2 uBlock Origin cannot work and uBOL is the right blocker | Confirmed (in `main`) | [source](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/WebProcess/Extensions/API/Cocoa/WebExtensionAPIWebRequestEventCocoa.mm) |
| Offscreen documents are behind a compile-time flag; whether offscreen/sidebar/bookmarks flags are on in shipping macOS | Unknown | report |
| DuckDuckGo's macOS app already ships a ~75-file WKWebExtension host, gated by a remote allow-list (Bitwarden, 1Password, LastPass, iCloud Passwords, Dark Reader; not Proton Pass or uBOL) | Confirmed | [apple-browsers](https://github.com/duckduckgo/apple-browsers) |
| DuckDuckGo's Bitwarden-from-Chrome-Web-Store opens its popup and unlocks the vault for internal testers | Likely (PR text) | [PR 7110](https://github.com/duckduckgo/apple-browsers/pull/7110) |
| WWDC26 WebKit sessions cover popups, webNavigation, native messaging; new Web Extensions Working Group | Likely (search snippets) | [WebKit blog](https://webkit.org/blog/17974/web-technology-sessions-at-wwdc26/) |
| uBOL (GPL-3.0, purely declarative) has an official Safari build since Aug 2025; its Safari manifest asks only for permissions WebKit implements (activeTab, alarms, DNR, DNR-with-host-access, scripting, storage, unlimitedStorage; non-persistent scripts background) | Confirmed (manifest read) | [uBOL-home](https://github.com/uBlockOrigin/uBOL-home), [manifest](https://raw.githubusercontent.com/gorhill/uBlock/master/platform/mv3/safari/manifest.json) |
| uBOL's Safari manifest declares Safari 18.6 as its minimum (shipped alongside macOS 15.6, so above the 15.4 floor); whether `WKWebExtension` enforces it | Confirmed (manifest) / Unknown (enforcement) | [spike results](spike-results.md) |
| Proton Pass (GPL-3.0, MV3 Safari build, v1.44.0 reviewed) needs only supported permissions (activeTab, alarms, nativeMessaging, scripting, storage, unlimitedStorage, clipboardWrite, webNavigation) | Confirmed (manifest read) | [manifest-safari.json](https://raw.githubusercontent.com/ProtonMail/WebClients/main/applications/pass-extension/manifest-safari.json), [source tree](https://github.com/ProtonMail/WebClients/tree/main/applications/pass-extension) |
| Proton Pass handles passkeys itself: a MAIN-world `webauthn.js` at document start wraps `navigator.credentials.create/get`. No OS passkey API, so no Apple entitlement is needed for it | Confirmed (manifest/source) | same |
| Proton Pass Safari native messages: `credentials`, `refreshCredentials`, `environment`, `readFromClipboard`, `writeToClipboard`, `fetchRelatedOrigins`. Host must answer the last three (NSPasteboard; URLSession returning `{body,status,finalUrl}`); the rest can get an empty reply | Confirmed (source) / Likely (that empty replies are safe) | same |
| Safari passkey support in Proton since v1.32.7 | Confirmed | [CHANGELOG](https://github.com/ProtonMail/WebClients/blob/main/applications/pass-extension/CHANGELOG.md) |
| Passkeys on cross-origin sites may fail because extension fetches are tagged `Sec-Fetch-Site: cross-site` | Likely | report |
| Orion reports of Proton passkeys are mixed (one cause suggested: cross-world `instanceof ArrayBuffer`) but concern Orion's own layer | Likely (snippets); not predictive | report |
| Either extension actually running in a third-party WKWebExtension host: uBOL blocks and its popup works; Proton Pass signs in, fills and handles passkeys (owner's hands-on test) | Confirmed (macOS 27.0.1) | [spike results](spike-results.md) |
| `externally_connectable`: `account.proton.me` can message the extension if `uniqueIdentifier` is `me.proton.pass.catalyst.safari-extension (2SB5Z68H26)`; signing in works | Confirmed | [spike results](spike-results.md) |
| `init(appExtensionBundle:)` with another vendor's installed `.appex`: Proton Pass and uBOL both load and run on macOS 27.0.1 | Confirmed | [spike results](spike-results.md) |
| uBOL rule compile time with its default rulesets: blocking begins about 7.8 s after the first ever start, about 0.8 s after later ones (M1) | Confirmed | [spike results](spike-results.md) |
| Build route: Proton `BUILD_TARGET=safari pnpm run build:extension`; uBOL `platform/mv3` Safari build; load output directories. The Chrome Proton zip adds `offscreen`/`webRequest` and lacks Safari workarounds | Confirmed (from notes) | report |
| DuckDuckGo's host code uses page-stub user scripts (third-party extensions hang on first missing Chrome API), a private match-pattern initializer (MAS risk), and heavy background-page recovery code | Confirmed | `SharedPackages/WebExtensions` in apple-browsers |

## 2. Snapshots, restore, sleep

| Finding | Status | Source |
|---|---|---|
| `takeSnapshot` on macOS is a software paint in the web process: works occluded, ignores `afterScreenUpdates`, omits WebGL and video (code comment) | Confirmed in `main`, but on macOS 27.0.1 both WebGL and video **are** included ([Spike 3](spike-results.md)) | [WKWebView.mm](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebView.mm), [bug 161450](https://bugs.webkit.org/show_bug.cgi?id=161450) |
| A window-less view returns a good snapshot on shipping macOS | Unknown (one forum report says blank for complex content) | Spike 3 |
| DuckDuckGo snapshots: width-only, 0.1 s after load (1 s Duck Player), skips loading tabs and unchanged URL/size/interaction, TIFF per tab UUID. Its width is too small for a wake overlay | Confirmed | [WebViewSnapshotRenderer.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/TabPreview/Model/WebViewSnapshotRenderer.swift) |
| `interactionState` (macOS 12+) serialises back-forward list, current page, scroll, form data as opaque `Data`; DuckDuckGo (`UnloadedTab`) and Firefox iOS (`TabSessionStore`) persist and restore it | Confirmed | [WKWebView.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebView.h) |
| Setting it reloads the page (heap state of SPAs lost) | Likely | report |
| Blob size, SPA/iframe fidelity, retrievability after process death, status of old bug 146625 (scroll lost on transfer) | Unknown | Spike 3/4 |
| No public paint callback; public API gives `didCommit` and `didFinish`. SPI exists (`_observedRenderingProgressEvents`, `_doAfterNextPresentationUpdate:`) but DuckDuckGo uses none. `underPageBackgroundColor` (macOS 12+) reduces white flash | Confirmed (API) / Unknown (SPI bit values, shipping behaviour) | [forums](https://developer.apple.com/forums/thread/87474) |
| A `requestAnimationFrame` probe after `didCommit` as a paint signal | Unknown (unsourced idea) | Spike 5 |
| Unhandled web-process termination: WebKit auto-reloads for crash, memory, CPU, unresponsive once per 30 s window and only when the view is visible (else on next show); never after process-count-limit, idle-exit or client-requested terminations (blank tab) | Confirmed (in `main`) | [WebPageProxy.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/WebPageProxy.cpp) |
| Process-count limit 400 (512 with site isolation); memory, not count, is the realistic limit | Confirmed (in `main`) | same |
| Hidden views drop the foreground assertion and become eligible for throttling/suspension; audible and capturing pages are protected; 20 s suspension timeout, 4 min assertion-removal timeout | Confirmed (in `main`) | [ProcessThrottler.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/ProcessThrottler.cpp) |
| Why Safari shows blank tabs (discard vs suspended compositor vs reload) | Unknown; Safari policy undocumented. Evidence is user reports, e.g. a macOS 15.7.3 sleeping-tab bug with "WebGL: context lost" | [Mac Power Users](https://talk.macpowerusers.com/t/safari-tab-sleep-bug-macos-15-7-3/44205) |
| "~10 s decoded-image discard" | **UNCONFIRMED**: no source or constant found. Do not rely on it | report |
| DuckDuckGo `TabSuspensionService`: memory-pressure source with only `.critical`, sleeps non-selected tabs idle > 10 min; skips selected, pinned, loading, audible, capturing, PiP and PDF tabs; muted tabs excluded because mute state is not persisted | Confirmed | [TabSuspensionService.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/TabBar/ViewModel/TabSuspensionService.swift) |
| WebKit's own memory-pressure handler clears back-forward cache and idle processes, so Kestrel competes with it | Likely | report |
| `.warning` arrives early enough on large-RAM Apple silicon | Unknown there. On this 8 GB Mac it is on about 85% of the time, so it says little alone | [Spike 4](spike-results.md) |
| Web view creation is cheap relative to process launch and first load (reports: a few ms to 100+ ms; one macOS 26.2 post says warm-up did not help a ~3 s delay) | Likely | report |
| WebKit already prewarms processes (relevant to a spare view) | Unknown / unconfirmed | Spike 2 |
| A spare unattached view helps | Unknown, unmeasured | Spike 2 |
| `phys_footprint` is the better per-tab memory metric (via `webProcessIdentifier` + `proc_pidinfo`) | Likely (unsourced) | report |

## 3. Profiles and platform limits

| Finding | Status | Source |
|---|---|---|
| `WKWebsiteDataStore(forIdentifier:)`, `fetchAllDataStoreIdentifiers`, `remove(forIdentifier:)` (macOS 14); Apple documents this as the way to implement profile browsing; `nonPersistent()` for private windows | Confirmed | [Apple](https://developer.apple.com/documentation/webkit/wkwebsitedatastore.md), [WebKit blog](https://webkit.org/blog/14423/building-profiles-with-new-webkit-api/) |
| Kestrel must persist the UUIDs itself and release all web views before removal | Confirmed (docs/notes) | same |
| `proxyConfigurations` on an in-use store does not affect open connections; set before creating views | Likely (snippet) | [bug 316948](https://bugs.webkit.org/show_bug.cgi?id=316948) |
| Per-type isolation (service workers, HTTP cache), per-profile extension contexts (DuckDuckGo's controller is app-wide) | Unknown | Spike 4 |
| System passkeys need restricted entitlement `com.apple.developer.web-browser.public-key-credential`; without it WebAuthn fails with `ASAuthorizationController` error 1004. Requested via a dedicated form by the Account Holder; one Developer ID browser had waited weeks (Oct 2026). DuckDuckGo carries it in direct and App Store builds. Owner note: a free Apple Developer account cannot request it, so it is deferred | Confirmed (forum threads, entitlements file) | [774904](https://developer.apple.com/forums/thread/774904), [829169](https://developer.apple.com/forums/thread/829169), [852550](https://developer.apple.com/forums/thread/852550), [entitlements](https://raw.githubusercontent.com/duckduckgo/apple-browsers/main/macOS/DuckDuckGo/DuckDuckGo.entitlements) |
| Third-party credential providers (Proton) appear in the system passkey sheet | Unknown | test once entitled |
| Apple Pay on the web unsupported in macOS WKWebView (open bug, status NEW; nothing found for macOS 26) | Likely | [bug 282078](https://bugs.webkit.org/show_bug.cgi?id=282078) |
| Web Push does not work in WKWebView apps (Apple DTS); bridge Notification API to `UNUserNotificationCenter` for open tabs only | Confirmed (DTS reply) | [forums 760767](https://developer.apple.com/forums/thread/760767) |
| DRM unreliable: Orion users report Netflix S7361-1253 and HBO Max black screens; FairPlay missing under Mac Catalyst; no public DRM entitlement found | Likely | [orionfeedback 2785](https://orionfeedback.org/d/2785-netflix-stream-error?page=7), [bug 284841](https://bugs.webkit.org/show_bug.cgi?id=284841) |
| System password AutoFill in macOS WKWebView unreliable (macOS 26 reportedly fills but offers no save prompt) | Likely | report |
| Default browser: http/https URL types + `NSWorkspace.setDefaultApplication` (macOS 12+); reported to fail with -54 in a sandbox; keep the System Settings fallback | Likely | [forums 800777](https://developer.apple.com/forums/thread/800777) |
| `isInspectable` (macOS 13.3) is false by default; inspect via Safari's Develop menu | Confirmed | Apple docs |

## 4. Content blocking

| Finding | Status | Source |
|---|---|---|
| `WKContentRuleList` cap is 150,000 rules in `main` (`maxRuleCount`); historical limit 50,000; which macOS shipped 150k is unconfirmed | Confirmed (in `main`) / Unknown (shipping) | [ContentExtensionParser.cpp](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebCore/contentextensions/ContentExtensionParser.cpp), [bug 205719](https://bugs.webkit.org/show_bug.cgi?id=205719) |
| Actions: block, block-cookies, css-display-none, ignore-previous/following-rules, make-https, notify; redirect/modify-headers in parser but public acceptance unverified | Confirmed / Unknown | same |
| Scriptlets, procedural cosmetics, response filtering are impossible with native lists | Likely | report |
| Compile results cached by `WKContentRuleListStore`; compile cost not benchmarked | Unknown | Spike 1 |
| AdGuard SafariConverterLib is GPL-3.0, the same licence as Kestrel. Permissive options: TrackerRadarKit (Apache-2.0 code, CC BY-NC-SA data), Brave adblock-rust (MPL-2.0) | Confirmed | [SafariConverterLib](https://github.com/AdguardTeam/SafariConverterLib), [adblock-rust](https://github.com/brave/adblock-rust) |

## 5. Prior art, licensing, distribution

| Finding | Status | Source |
|---|---|---|
| DuckDuckGo code is Apache-2.0 (Copyright 2025 Duck Duck Go, Inc.); names/marks excluded (section 6); proprietary Duck Sans font must be removed; repo is now `duckduckgo/apple-browsers` | Confirmed | [README](https://github.com/duckduckgo/apple-browsers/blob/main/README.md) |
| DuckDuckGo macOS app: ~287k Swift lines, ~784 commits in 30 days, weekly releases, remote feature flags; no real profiles (Fire window is a burner window); `TabBarViewController.swift` 3,265 lines; CONTRIBUTING rejects refactors | Confirmed (clone read, 2026-11-12) | [fork assessment note](../research_notes/Kestrel%20WebKit%20browser%20research%202/fork_duckduckgo_assessment.md) |
| Unofficial thin-patch fork exists and rebases on release tags | Confirmed to exist; new and unproven | [AxxzyWasTaken/duckduckgo-extension-support](https://github.com/AxxzyWasTaken/duckduckgo-extension-support) |
| Ora and MacPin are GPL-3.0 (read-only references); Ladybird removed its AppKit port on 2026-09-29 (now Qt); Firefox iOS and Brave are MPL-2.0; GRDB MIT; Sparkle MIT-style; swift-psl MIT | Confirmed | [Ora](https://github.com/the-ora/browser), [open_source_prior_art.md](../research_notes/Kestrel%20WebKit%20browser%20research%202/open_source_prior_art.md) |
| Proton Pass and uBOL (GPL-3.0) loaded as separate data are fine for personal use; bundling in a distributed app is a licence question for counsel (not legal advice) | Likely | report |
| Paid-tier distribution path: Developer ID, Hardened Runtime, notarisation, Sparkle 2 with EdDSA, **Sparkle >= 2.6.2** (earlier versions had a signature-check bypass). Applies only if a paid membership is added; the author has the free tier, see doc 12 section 11 | Confirmed | [Sparkle](https://sparkle-project.org/documentation/security-and-reliability/) |
| Mac App Store build is possible (DuckDuckGo ships one) but adds sandbox pain (native messaging hosts, default-browser API, profile import, private SPI review risk); GPL/MAS friction is general knowledge | Likely | report |
| Minimum OS macOS 15.4 for extensions; macOS 14 floor for profiles | Confirmed | Apple docs |

## 6. UX

| Finding | Status | Source |
|---|---|---|
| Orion has no feature named "projects"; its profiles run as separate Dock apps (Orion 1.0). The owner clarified they meant liking Orion as a project/app overall, so no feature is implied | Resolved by the owner | [Kagi Help](https://help.kagi.com:443/orion/features/profiles.html) |
| Orion has recurring text misalignment, blurry tab text, tab-switch glitches (vendor admitted in 1.0.7 notes) | Confirmed | [release notes](https://orionbrowser.com/updates/orion-release-notes) |
| Safari complaints: blank/reloading tabs, lost first keystroke after Cmd+T, laggy compact-bar suggestions, broken profiles | Likely (forum reports) | [MacRumors](https://forums.macrumors.com/threads/safari-26-compact-view-problems-in-sequoia.2465952) |
| Helium (GPL-3.0, Chromium) praised as minimal; evidence thin (press reviews) | Likely | [Helium](https://github.com/imputnet/helium) |
| Arc "novelty tax" (about 5% used Spaces; second-hand figure) | Likely | [Gigazine](https://gigazine.net/gsc_news/en/20250608-letter-to-arc-members) |
| Chromium defers tab resize on close until the mouse leaves the strip | Confirmed (Mozilla bug describing the pattern) | [Mozilla 649654](https://bugzilla.mozilla.org/show_bug.cgi?id=649654) |
| Mac keyboard shortcut list in the notes | Unknown: from memory, check against Google's official list | |
| RAIL: 100 ms response, 16 ms frame; 120 Hz and sub-1 s launch targets are Kestrel's own derivations | Confirmed (RAIL) / own targets | [MDN](https://developer.mozilla.org/en-US/docs/Glossary/RAIL) |

## 7. Questions only a Mac can answer

| Unknown to test | Why it matters | Spike |
|---|---|---|
| Do Proton Pass (Safari build) and uBOL load and work under WKWebExtension on current macOS, incl. `externally_connectable` login, native-message replies, host permissions, MAIN-world passkey flow; uBOL's minimum macOS | Decides the product; no first-hand report exists | 1 |
| Time from hover pre-wake to `didCommit`, with and without a spare view and `interactionState` restore; whether WebKit prewarms | Validates instant switch / new tab design | 2 |
| Does `takeSnapshot` return a good image for a hidden or window-less view; cost on heavy pages | Decides whether capture must precede hiding | 3 |
| Is `interactionState` readable after process death; blob sizes; SPA fidelity | Sleep and crash recovery | 3 |
| Reliability of `.warning` vs `.critical` memory-pressure delivery on large-RAM machines; what Safari-style blank wake is | Tunes the sleep policy | 4 |
| Per-profile isolation of service workers and cache; extension contexts per profile; proxy set-before-load; teardown | Validates profile model | 5 |
| `didCommit` + delay vs `requestAnimationFrame` probe vs SPI paint events | Wake swap without flash | 6 |
| Netflix, Disney+, Max, Spotify, Apple Pay; password AutoFill; passkey sheet once entitled | Honest feature claims | 7 |

See [10-spike-plan.md](10-spike-plan.md) for the spike definitions and [12-implementation-plan.md](12-implementation-plan.md) for how they feed milestones.
