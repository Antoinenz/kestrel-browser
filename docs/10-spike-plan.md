# 10 - Spike plan

**Goal:** in one to three weekends, answer the questions that decide whether this project is worth continuing. Throwaway code is fine. This needs a Mac with Xcode. The research ([11](11-research-findings.md)) reordered the spikes by risk: **extensions first**, because they decide the "exactly two extensions" product. All WebKit claims so far come from WebKit `main`, not shipping macOS, so every spike below is also a check of that. Detailed plan: [12](12-implementation-plan.md).

## Spike 1 - Proton Pass and uBOL on WKWebExtension (go/no-go, 1-2 days, do first)

Unknowns: do both extensions load and work in a third-party host; `externally_connectable`; native-message replies; host permissions; MAIN-world passkey flow; uBOL's minimum macOS; DNR compile time; `init(appExtensionBundle:)`.

Route (either):
- **Test rig**: thin-patch DuckDuckGo (flip the extension allow-list, add local install, disable pixels/updater) and use its debug menu. Throwaway; never shipped. An unofficial fork (`AxxzyWasTaken/duckduckgo-extension-support`) already does this.
- **Minimal host**: a bare AppKit app with `WKWebExtensionController`, tab/window protocols, popup via `NSPopover`, and delegate stubs.

The source builds in steps 2 and 3 are optional: the installed Safari copies of both extensions already parse with `WKWebExtension` (see [spike-results.md](spike-results.md)), so load those first.

Steps:
1. Hello-world extension to verify wiring.
2. Build uBOL (`platform/mv3` Safari build); load the output directory; confirm blocking on a test page; grant host access; measure DNR compile time.
3. Build Proton Pass Safari target (`BUILD_TARGET=safari pnpm run build:extension`); load it; log in, autofill, then passkey create and sign-in (webauthn.io, plus a cross-origin relying party). Answer `readFromClipboard`, `writeToClipboard`, `fetchRelatedOrigins`; ignore `credentials`, `refreshCredentials`, `environment`.
4. Record unsupported APIs and minimum macOS.

Pass: Proton password fill and uBOL blocking work. Passkeys working is strongly desired.

## Spike 2 - Shell and instant new tab (day 1)

Build an AppKit window with plain tab strip, `NSTextField` omnibox, content area, native new-tab view; a `Cmd+T` menu item (a setting; `Ctrl+T` as an alternative binding).

Measure (`os_signpost`, Instruments): key-down to omnibox first responder; dropped characters over 50 attempts; time from hover pre-wake to `didCommit` **with and without a spare web view** and with `interactionState` restore; whether WebKit already prewarms processes.

Pass: caret within one frame, no dropped characters. Keep a spare view only if it shows a worthwhile measured gain.

## Spike 3 - Snapshot overlay and `interactionState` (day 2-3)

Capture `takeSnapshot` on switch-away; on switch show the snapshot, recreate the view, restore `interactionState`, swap on first paint; manual "sleep this tab" command.

Measure: time to snapshot visible/live; blank frames (screen-record at 60 fps); capture cost on heavy pages; whether capture of hidden or window-less views works; WebGL/video omission; scroll and SPA fidelity; blob size; whether `interactionState` is readable after process death.

Pass: zero blank frames; live view ready before click in most hover cases.

## Spike 4 - Termination and memory-pressure sleep (day 3-4)

- Characterise a plain `WKWebView` in the background (10-20 real sites; 1, 5, 30 minutes; memory constrained): blank on return? process terminated? state kept? Compare with Safari.
- Handle `webViewWebContentProcessDidTerminate`: background tab becomes sleeping; selected tab reloads once. Kill a web process to test.
- Memory-pressure handler sleeping LRU unprotected tabs one at a time; protect audio, capture, PiP, PDF, pinned and loading tabs.
- Compare `.warning` vs `.critical` delivery on this machine (DuckDuckGo uses only `.critical` after 10 min idle; make the trigger configurable).

## Spike 5 - Profiles (day 4)

Two profiles with `WKWebsiteDataStore(forIdentifier:)`: different accounts on the same site; verify cookie, IndexedDB, service-worker and cache isolation and persistence across relaunch; proxy set before view creation; extension context per profile; teardown (release all views, then `remove(forIdentifier:)`).

## Spike 6 - Paint signal (day 4-5)

Compare `didCommit` + delay, `didFinish`, a `requestAnimationFrame` probe, and the private rendering-progress SPI (in an isolated flagged target) for flash count and latency.

## Spike 7 - Platform checks and entitlement (parallel)

- **Deferred:** the `com.apple.developer.web-browser.public-key-credential` request needs a paid Developer Program account (the author has the free tier). Proton Pass handles its own passkeys, so this does not block.
- Test Netflix, Disney+, Max, Spotify, Apple Pay and password AutoFill; record honest feature claims.

## Decision after the spikes

| Outcome | Decision |
| --- | --- |
| Spike 1 passes; 2-3 pass | Proceed to Phase 1 ([12](12-implementation-plan.md)) with a from-scratch build |
| Spike 1 fails for Proton Pass | Use Apple Passwords/other fallback, or pause until the API matures |
| Spike 1 fails for uBOL | Build the `WKContentRuleList` fallback (after the licence decision) |
| Spike 3 shows unavoidable blank frames | Revisit approach (more live tabs, longer idle thresholds); may still be worthwhile on policy alone |
| Everything works but feels janky | Invest in AppKit polish before adding features |

## Write-up

Record results in [spike-results.md](spike-results.md) with numbers and screenshots, and update docs 02, 03, 05, 07 and 11 where assumptions turned out to be wrong.
