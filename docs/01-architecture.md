# 01 - Architecture

## Stack

- **Language:** Swift.
- **UI framework:** **AppKit** for the window, tab strip, omnibox, and all focus-critical UI. SwiftUI is acceptable for settings and non-latency-critical panels, hosted via `NSHostingView`.
  - Why not SwiftUI for the shell: precise control over first-responder/focus, zero-animation guarantees, drag/reorder/tear-off behaviour, and layout determinism are all easier in AppKit. SwiftUI text/baseline quirks are also exactly the class of bug seen in Orion.
- **Engine:** `WKWebView` (WebKit). Same engine and out-of-process model as Safari.
- **Minimum OS:** macOS 15.4 (needed for `WKWebExtension`; macOS 14 is the floor for `WKWebsiteDataStore(forIdentifier:)`). uBOL's Safari manifest may need higher (to test). See [12](12-implementation-plan.md).

## Why this should keep Safari's efficiency

Most of Safari's RAM/battery advantage comes from WebKit itself (multi-process model, memory compression, hardware media decode) rather than from Safari's UI. `WKWebView` uses the same engine. What Safari-the-app adds (some tab suspension heuristics, some system integrations) is partly replaceable by our own policy (doc 03). Some Safari-only integrations may be unavailable to third-party apps (see 07).

## Component map

```
App
 |- ProfileManager            // owns profiles and their WKWebsiteDataStore
 |- WindowController(s)       // one per browser window
 |    |- TabStripView         // custom AppKit tab bar
 |    |- OmniboxView          // NSTextField-based, suggestions popover
 |    |- ContentContainer     // hosts the active tab's view (web view OR snapshot)
 |    '- Toolbar / menu wiring
 |- TabManager                // ordered tabs per window, MRU order, selection
 |    '- Tab                  // state machine, see below
 |- WebViewFactory            // builds WKWebViewConfiguration; optional spare view (only if measured, doc 02)
 |- SleepScheduler            // memory-pressure + LRU policy (doc 03)
 |- SnapshotStore             // in-memory + on-disk snapshot cache (doc 03)
 |- HistoryStore / BookmarkStore / DownloadManager
 |- ContentBlocker            // WKContentRuleList management (doc 05)
 '- ExtensionHost             // WKWebExtensionController wiring (doc 05)
```

## Tab model

Each `Tab` is a small state machine, independent of whether a `WKWebView` currently exists:

```
 Empty/NewTab --load--> Loading --> Live --(switched away)--> Background
      ^                                  ^                        |
      |                                  |                   (policy)
      |                               wake                        v
      '------- restore from state ------ Sleeping (no WKWebView; has snapshot + saved state)
```

Persisted per tab: URL, title, favicon, `interactionState` (back/forward list + scroll, via `WKWebView.interactionState`, macOS 12+), last snapshot path, last-active timestamp, profile id.

Live `WKWebView`s are held by `Tab` only in `Live`/`Background`. `Sleeping` tabs hold no web view.

## Content container

`ContentContainer` shows exactly one of:
- the live `WKWebView`, or
- a snapshot image view (while a sleeping tab wakes), cross-faded/swapped to the live view once first paint is available.

To keep a door open for split view later, model `ContentContainer` as a layout of N "panes" each hosting a tab, even though v1 only ever creates one pane.

## Windows and tab tear-off

Tear-off (drag a tab out into a new window) is **v1-priority**, not a nice-to-have: it is the replacement workflow for split view (use macOS window snapping, with independent tabs on each side). Moving a tab between windows must preserve its live web view (do not reload), which argues for `Tab` being owned by a window-independent model and re-parented between `WindowController`s.

## DevTools

Set `WKWebView.isInspectable = true` (macOS 13.3+) and use Safari's Web Inspector. No custom DevTools UI.

## Things WKWebView leaves to us (the "annoying browser stuff")

Each of these is solved but must be wired by hand through `WKUIDelegate`, `WKNavigationDelegate`, `WKDownloadDelegate`:

- popups / `window.open` / `target=_blank` handling
- JavaScript alert/confirm/prompt
- file picker for `<input type=file>`
- camera / mic / geolocation permission prompts
- HTTP auth challenges and certificate error pages
- downloads (progress, destination, quarantine)
- find in page (`WKWebView.find(_:configuration:completionHandler:)`, macOS 11+)
- printing
- fullscreen video and Picture-in-Picture
- context menus (customise via `NSMenu` / `WKUIDelegate`)
- custom URL schemes / external app handoff
- error pages (offline, DNS failure)
- default-browser registration (Info.plist URL types for http/https, and the system "default browser" selection)

## Tooling

- Xcode project plus local Swift packages (layout in [12](12-implementation-plan.md)), with private SPI isolated in one flagged package.
- Unit tests for model/policy code (SleepScheduler, tab state machine, omnibox ranking) that do not need a web view.
- UI glitch prevention: test at 1x and 2x scale, light/dark, and with larger text settings; screenshot-diff the tab strip and omnibox.
