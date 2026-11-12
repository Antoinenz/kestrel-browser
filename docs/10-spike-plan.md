# 10 - Spike plan

**Goal:** in one or two weekends, answer the questions that decide whether this project is worth continuing. Throwaway code is fine. This needs a Mac with Xcode.

## Spike A - Shell and instant new tab (day 1)

Build:
- Xcode macOS app (AppKit lifecycle).
- One window: custom tab strip (plain, no drag yet) + `NSTextField` omnibox + content area hosting a `WKWebView`.
- Native new-tab view and the warm spare `WKWebView` (doc 02).
- Menu items for new tab with `Cmd+T` and `Ctrl+T`.

Measure (`os_signpost` + Instruments):
- key-down to omnibox first-responder
- dropped characters when typing immediately after the shortcut (script with `CGEvent` or type by hand, 50 attempts)
- spare hit rate

Pass: caret visible within one frame; no dropped characters.

## Spike B - What does a plain WKWebView do in the background? (day 1-2)

Before building snapshot logic, characterise the problem:
- Open 10-20 real sites (a mix: news, SPA, video, web app, maps).
- Switch away for 1 min, 5 min, 30 min; also while memory is artificially constrained (e.g. run a memory-hog tool).
- Observe on switch-back: blank flash? duration? is the process terminated (`webViewWebContentProcessDidTerminate`)? does state survive? is scroll preserved?
- Compare with Safari doing the same sites.

Output: table of behaviours. This tells us whether the blank is a dead process, an evicted layer, or just slow paint, and sets the pre-wake budget.

## Spike C - Snapshot overlay and pre-wake (day 2-3)

Build:
- Capture `takeSnapshot` on switch-away; store in memory.
- On switch: show snapshot immediately, recreate web view, restore `interactionState`, swap on first paint.
- Hover pre-wake with dwell timer.
- Manual "sleep this tab" command to test without waiting for pressure.

Measure:
- time to snapshot visible, time to live, blank frames (screen-record at 60 fps and inspect frames)
- snapshot capture cost on heavy pages, and whether capture of hidden views works
- scroll restoration fidelity

Pass: zero blank frames; live view ready before click in most hover cases.

## Spike D - Memory-pressure sleep policy (day 3)

- Implement `makeMemoryPressureSource` handler that sleeps LRU unprotected tabs.
- Stress with a memory hog; confirm tabs sleep one at a time and wake correctly.
- Confirm audio/video tabs are protected.

## Spike E - Extensions (the go/no-go, day 4-6)

Highest risk. In order:
1. Load a trivial `WKWebExtension` (e.g. hello-world content script) to verify wiring.
2. Load **uBlock Origin Lite**; check it blocks on a test page. If not, build the `WKContentRuleList` fallback.
3. Load **Proton Pass** extension: login autofill, then **passkey create/sign-in** against a test site (e.g. webauthn.io). Document exactly what works.
4. Record unsupported APIs encountered.

Pass: Proton Pass password fill works. Passkeys working is strongly desired; if not, decide the fallback (doc 05).

## Spike F - Profiles (day 4)

- Two profiles with `WKWebsiteDataStore(forIdentifier:)`; log in to the same site with different accounts; confirm isolation and persistence across relaunch.

## Decision after the spike

| Outcome | Decision |
| --- | --- |
| A, C pass; E mostly passes | Proceed to Milestone 1 |
| A, C pass; E fails (Proton Pass) | Decide: use Apple Passwords/other fallback, or pause until the API matures |
| C shows blank frames unavoidable | Revisit approach (e.g. keep more tabs live, longer idle thresholds); project may still be worthwhile on policy alone |
| Everything works but feels janky | Invest in AppKit polish before adding features |

## Write-up

Record results in `docs/spike-results.md` with numbers and screenshots, and update docs 02, 03, 05 and 07 where assumptions turned out to be wrong.
