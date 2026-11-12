# WKWebView tab lifecycle for fast tab switching and tab sleeping (macOS, WKWebView + AppKit)

Method note: WebKit source was read from `WebKit/WebKit` main fetched on 2026-11-12 (GitHub raw / shallow sparse clone). That is WebKit main, not necessarily what ships in macOS 26/27; every "main" claim is labelled. DuckDuckGo and Firefox code was read from shallow clones of `duckduckgo/apple-browsers` and `mozilla-mobile/firefox-ios` (HEAD as of 2026-11-12). Nothing was executed. Items I could not source are in Gaps sections.

## 1. Snapshots: takeSnapshot, offscreen/hidden behaviour, alternatives, what DDG and Firefox do

### Takeaway
On macOS, `WKWebView.takeSnapshot` is a web-process software paint, not a compositor/window capture. So it works when the view is occluded or overlapped and does not depend on `afterScreenUpdates`, but it omits hardware-accelerated content (WebGL, video). DuckDuckGo macOS uses exactly this call (`snapshotWidth` only, 0.1 s delay after load) and persists the result as TIFF per tab, then shows it for suspended tabs.

### Cited Findings
- Public API: `takeSnapshotWithConfiguration:completionHandler:`, macOS 10.13+, `WKSnapshotConfiguration` has `rect` (view coords, null = bounds), `snapshotWidth` (points; height follows aspect ratio) and `afterScreenUpdates` (macOS 10.15+, default YES). — [WKSnapshotConfiguration.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKSnapshotConfiguration.h)
- macOS implementation (WebKit main): builds a bitmap sized `snapshotWidth * deviceScaleFactor`, calls `_page->takeSnapshot(...)` with `InViewCoordinates`; code comment says "Software snapshot will not capture elements rendered with hardware acceleration (WebGL, video, etc). This code doesn't consider snapshotConfiguration.afterScreenUpdates since the software snapshot always contains recent updates." Empty rect or zero width returns a 0x0 NSImage; a nil CGImage becomes `WKErrorUnknown`. The method also begins with `THROW_IF_SUSPENDED`. — [WKWebView.mm](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebView.mm) (search `takeSnapshotWithConfiguration`)
- Private config properties used there: `_usesContentsRect` (FullContentRect, whole-page image sized by WebPage), `_includesSelectionHighlighting`, `_usesTransparentBackground`. — same file, and [WKSnapshotConfigurationPrivate.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKSnapshotConfigurationPrivate.h)
- `WebPageProxy::takeSnapshot` sends `WebPage::TakeSnapshot` to the web process (async reply carries a ShareableBitmap or IOSurface handle) unless `shouldUseRemoteSnapshotting(...)` is true, which takes a different path I did not read. — [WebPageProxy.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/WebPageProxy.cpp)
- Origin of the API: bug 161450 "No reliable way to get a snapshot of WKWebView (macOS)". Reporter needed hidden/overlapped views; `cacheDisplayInRect:` returned empty and `CGWindowListCreateImage` cannot handle hidden/clipped/unparented views (it captures what overlaps). The fix chose a software-painted snapshot; Tim Horton noted it flattens 3D transforms; WebGL and some video are not captured. Fixed r212929, Feb 2017. — [bug 161450](https://bugs.webkit.org/show_bug.cgi?id=161450)
- Reported "blank/white" cases (anecdotal, mostly iOS): snapshot right at `didFinishNavigation` can be white because paint has not happened; off-window iOS snapshots work for simple pages but give blank/static images for animations/WebGL; developer workaround is to wait then sample pixels and retry if near-uniform. — search summaries of [bug 161450 thread](https://bugs.webkit.org/show_bug.cgi?id=161450), [Apple forums 786358](https://developer.apple.com/forums/thread/786358), [DEV article](https://dev.to/andrewbuilds/four-failed-fixes-for-a-wkwebview-avatar-that-refused-to-load-1m3b) (single-source, treat as weak)
- DuckDuckGo macOS `WebViewSnapshotRenderer`: sleeps `delay`, then `try await webView.takeSnapshot(configuration:)` with only `snapshotWidth = TabPreviewWindowController.width` set (so no `rect`, default `afterScreenUpdates`). Delay is 0.1 s normally, 1.0 s for Duck Player (to let video load). — [WebViewSnapshotRenderer.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/TabPreview/Model/WebViewSnapshotRenderer.swift), [TabSnapshotExtension.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/Tab/TabExtensions/TabSnapshotExtension.swift)
- DDG snapshot policy: skipped while `webView.isLoading` (sets `renderSnapshotAfterLoad`, re-run from `didFinishLoad`); skipped if same URL, same `webView.bounds.size` and no user interaction since last snapshot; cleared on `willStart(navigation)`; not persisted for burner windows. — TabSnapshotExtension.swift (same link)
- DDG persistence: `TabSnapshotStore.persistSnapshot` writes `snapshot.tiffRepresentation` to a per-tab-UUID file in a directory; loads async (`loadSnapshot(for:)`); there is a cleanup service for orphans. The snapshot id is encoded with the tab (NSCoding) so it survives relaunch. — [TabSnapshotStore.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/TabPreview/Services/TabSnapshotStore.swift), [TabSnapshotCleanupService.swift](https://github.com/duckduckgo/apple-browsers/tree/main/macOS/DuckDuckGo/TabPreview/Services)
- Firefox iOS `ScreenshotHelper.takeScreenshot`: for web content uses `WKSnapshotConfiguration` with `afterScreenUpdates = true` and optional `rect` crop (iPhone portrait) and calls `webView.takeSnapshot(with:)`; homepage and native error pages use view screenshots instead (cannot use the API for non-web content). — [ScreenshotHelper.swift](https://github.com/mozilla-mobile/firefox-ios/blob/main/firefox-ios/Client/Frontend/Browser/ScreenshotHelper.swift)

### Inferences
- Because the macOS path is a web-process software paint, snapshotting a tab that is occluded or in a hidden NSView is plausible; but the WebKit code I read gives no guarantee for a view with no window, and one Apple forum report says off-window can return blank for complex content. Kestrel should snapshot while the tab is still the selected/visible one (on deselect, before detaching), not after it is hidden, and treat nil/error/near-uniform results as "keep previous snapshot".
- Since video and WebGL are omitted, a snapshot overlay will show those regions empty; DDG accepts that (Duck Player gets a 1 s delay rather than a different method).
- Snapshot width should be chosen at point size of the window content (DDG uses a small preview width, which is too small for a full-size wake overlay); `snapshotWidth` = window content width gives retina bitmap via deviceScale automatically.

### Gaps
- No evidence found for `cacheDisplay`/CALayer render performance or correctness against WKWebView on current macOS (bug 161450 only reports `cacheDisplay` was empty in 2016). The private `_snapshotRect` is iOS-side (`_snapshotRectAfterScreenUpdates:...`, seen only in the iOS branch of WKWebView.mm); I did not verify any macOS private snapshot SPI.
- Cost (ms, memory) of takeSnapshot on very large pages not found; `_usesContentsRect` full-page snapshots are not advisable but unmeasured.
- Whether `shouldUseRemoteSnapshotting` changes behaviour for hidden views not read.
- Whether a view with `window == nil` returns an image on macOS 26/27 was not tested.

## 2. interactionState and private session-state alternatives

### Takeaway
`interactionState` (macOS 12+) is the supported way to serialize a tab (back/forward list, current page, scroll position, form data per Apple's header comment) into opaque `Data` and set it on another WKWebView; both DDG macOS and Firefox iOS rely on it. Setting it loads the restored page, so it is a reload from network/cache, not a memory-image restore.

### Cited Findings
- Header: "The interaction state (back-forward list, currently loaded page, scroll position, form data...) for the WKWebView, which can be retrieved and set on another WKWebView to restore state." Type is `id` (in practice `NSData`), `macos(12.0), ios(15.0)`. — [WKWebView.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebView.h), [Apple docs](https://developer.apple.com/documentation/webkit/wkwebview/interactionstate)
- Private alternatives in WKWebViewPrivate.h: `_sessionStateData`, `_sessionState` (`_WKSessionState`), `_restoreSessionState:andNavigate:` (navigate flag lets you restore the list without loading), `_sessionStateWithFilter:`. — [WKWebViewPrivate.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebViewPrivate.h)
- DDG: reads `webView.interactionState as? Data` when persisting/suspending, stores it in `UnloadedTab.interactionStateData`, and on materialize sets `webView.interactionState = data` (for file URLs it first loads the file with read access, then restores). A suspended tab is created via `makeSuspendedTab()` from the same restoration data used for session restore. — [Tab.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/Tab/Model/Tab.swift) (`restoreInteractionStateIfNeeded`, `makeSuspendedTab`), [UnloadedTab.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/Tab/Model/UnloadedTab.swift)
- Firefox iOS: `Tab.restore` calls `webView.load(URLRequest(url:))` and then sets `webView.interactionState = interactionState` when present; `TabManagerImplementation` saves `tab.webView?.interactionState` into a per-tab-UUID `TabSessionStore` file when a tab is deselected / on window merge. — [Tab.swift](https://github.com/mozilla-mobile/firefox-ios/blob/main/firefox-ios/Client/TabManagement/Tab.swift), [TabManagerImplementation.swift](https://github.com/mozilla-mobile/firefox-ios/blob/main/firefox-ios/Client/TabManagement/TabManagerImplementation.swift), [TabDataStore README](https://github.com/mozilla-mobile/firefox-ios/blob/main/BrowserKit/Sources/TabDataStore/README.md)
- WebKit bug 146625 (old, `_sessionState` era): current page's scroll position is lost when transferring session state between views because the current back/forward item is updated only on navigating away. Status in current WebKit not checked. — via search result, [bug 146625](https://bugs.webkit.org/show_bug.cgi?id=146625)

### Inferences
- Capture `interactionState` at the moment you sleep a tab (while the web view is still live) and again after meaningful navigation; do not rely on a stale copy for scroll fidelity.
- Treat restored tab state as "page reloads", so a snapshot overlay must cover the reload time; SPA in-memory state (JS heap, unsaved app state) is lost; only URL/history entries and whatever WebKit serialises in history items (scroll, form data, `history.state`-style data) come back. Exact SPA fidelity is unverified.
- Using `_restoreSessionState:andNavigate:NO` would allow restoring history while showing the snapshot without loading until needed (hover pre-wake could then call a navigation); this is private SPI so keep it behind a feature flag.

### Gaps
- Size of `interactionState` blobs (typical KB vs MB) not found.
- Whether setting `interactionState` always triggers a network load vs using HTTP cache/back-forward cache: not verified (WebKit treats it as a session restore load; DDG and Firefox both assume it loads).
- Fidelity for SPAs, iframes, and which form fields are included: only the header's parenthetical; no deeper source found.
- State of bug 146625 on current macOS.

## 3. First-paint signals and avoiding white flash

### Takeaway
Public delegates only give didCommit/didFinish (not "has painted"). The private `_observedRenderingProgressEvents` plus `_webView:renderingProgressDidChange:` and `_doAfterNextPresentationUpdate:` exist in WebKit main and give true paint-ish milestones, but are SPI. White flash is best handled with `underPageBackgroundColor` (public, macOS 12+) and by keeping the snapshot overlay until a paint signal arrives.

### Cited Findings
- Public delegate: `webView(_:didCommit:)` and `didFinish` exist; no public paint callback. (Standard WKNavigationDelegate; see [WKNavigationDelegate.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKNavigationDelegate.h).)
- SPI in WebKit main: `@property _WKRenderingProgressEvents _observedRenderingProgressEvents` (setter `_setObservedRenderingProgressEvents:`) in WKWebViewPrivate.h; delegate `- (void)_webView:renderingProgressDidChange:(_WKRenderingProgressEvents)` in WKNavigationDelegatePrivate.h. — [WKWebViewPrivate.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebViewPrivate.h), [WKNavigationDelegatePrivate.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKNavigationDelegatePrivate.h)
- Mapping in WKWebView.mm: events FirstLayout, FirstVisuallyNonEmptyLayout, FirstPaintWithSignificantArea (= DidHitRelevantRepaintedObjectsAreaThreshold), ReachedSessionRestorationRenderTreeSizeThreshold, FirstLayoutAfterSuppressedIncrementalRendering, FirstPaintAfterSuppressedIncrementalRendering, DidRenderSignificantAmountOfText, FirstMeaningfulPaint map to WebCore `LayoutMilestone` bits. — [WKWebView.mm](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebView.mm) (`layoutMilestones`), [LayoutMilestone.h](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/page/LayoutMilestone.h) (note its FIXME: some are layout, some paint; `ReachedSessionRestorationRenderTreeSizeThreshold` "only implemented by WK2")
- `_doAfterNextPresentationUpdate:` and `_doAfterNextPresentationUpdateWithoutWaitingForPainting:` are in WKWebViewPrivate.h (macOS 10.12+). — WKWebViewPrivate.h (link above)
- `underPageBackgroundColor` is public: `NSColor`, macOS 12.0+, null_resettable; the page's computed colour is used as the colour behind/outside content. `_drawsBackground` is private (`_setDrawsBackground:`). — [WKWebView.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebView.h), WKWebViewPrivate.h
- DDG macOS source does not use `_observedRenderingProgressEvents`, `_doAfterNextPresentationUpdate`, or `underPageBackgroundColor` (grep over `macOS/DuckDuckGo` found none); it uses `didFinishLoad` plus a timed delay before snapshotting. — [apple-browsers](https://github.com/duckduckgo/apple-browsers/tree/main/macOS/DuckDuckGo) (negative grep result)
- App Store guideline 2.5.1: private/non-public API use is flagged by review; evidence is forum reports of rejections for private symbols (some false positives). I found no official statement about private WKWebView SPI specifically; an older forum thread warns private WKWebView APIs get caught in review. — [Apple forums 87474](https://developer.apple.com/forums/thread/87474), [forums 814799](https://developer.apple.com/forums/thread/814799)

### Inferences
- If Kestrel ships outside the Mac App Store (direct/notarized), private SPI is a maintenance risk, not a review risk; if MAS, avoid all SPI, and use `didCommit` + `didFinish` + a short fixed delay (DDG's approach) plus `underPageBackgroundColor`.
- A reasonable fallback paint signal without SPI is `evaluateJavaScript` with `requestAnimationFrame` after `didCommit`, but that is my suggestion, not a sourced technique (unverified).

### Gaps
- Value of the `_WKRenderingProgressEvents` bit constants not retrieved (the header fetch via raw GitHub failed); only the mapping names above are confirmed.
- Whether the SPI names behave the same on shipping macOS 26/27 as on main: unverified.
- Whether a Mac App Store app has ever been rejected for these specific SPI selectors: no source found.

## 4. webViewWebContentProcessDidTerminate and recovery

### Takeaway
If the delegate does not handle termination, WebKit reloads automatically for crash/memory/CPU/unresponsive reasons, but only once per 30 s window and only when the view is visible (otherwise on next show). It never auto-reloads after ExceededProcessCountLimit, IdleExit or RequestedByClient, so those tabs go blank until you reload them.

### Cited Findings
- Public delegate: `webViewWebContentProcessDidTerminate:` (macOS 10.11+). Private variant `_webView:webContentProcessDidTerminateWithReason:` with `_WKProcessTerminationReason`: ExceededMemoryLimit, ExceededCPULimit, RequestedByClient, Crash, ExceededSharedProcessCrashLimit (macOS 15.2+). — [WKNavigationDelegate.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKNavigationDelegate.h), [WKNavigationDelegatePrivate.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKNavigationDelegatePrivate.h)
- `WebPageProxy::dispatchProcessDidTerminate` (main): calls navigation client; if not handled and `shouldReloadAfterProcessTermination(reason)` (true for ExceededMemoryLimit, ExceededCPULimit, RequestedByNetwork/GPU/ModelProcess, Crash, Unresponsive; false for ExceededProcessCountLimit, NavigationSwap, IdleExit, RequestedByClient, GPU/ModelProcessCrashedTooManyTimes, NonMainFrameWebContentProcessCrash) then: skip if a main-frame navigation is in flight; if the view is visible call `tryReloadAfterProcessTermination()`, else set `m_shouldReloadDueToCrashWhenVisible` and reload when it next becomes visible. — [WebPageProxy.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/WebPageProxy.cpp)
- `tryReloadAfterProcessTermination`: `maximumWebProcessRelaunchAttempts = 1`, crash counter reset after `resetRecentCrashCountDelay = 30 s`; reloads pending API request URL if any, else `reload(ExpiredOnly)`. — WebPageProxy.cpp (constants at top, function near the end)
- Process-count limit: `defaultMaxProcessCount = 400` (512 with site isolation) on main. When reached, WebKit first clears back/forward cache, web process cache and prewarmed processes, then terminates the least recently hidden page's process (skipping audible or capturing pages; prefers pages not depended on by a visible page) with reason `ExceededProcessCountLimit`. — [WebProcessProxy.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/WebProcessProxy.cpp) (`reclaimProcessesIfNeeded`), WebPageProxy.cpp (`leastRecentlyVisiblePageToUnload`). Shipping limit may differ from main (unverified).
- Memory-pressure in WebKit: `WebProcessPool::handleMemoryPressureWarning(Critical)` calls `reclaimIdleProcesses` (clears B/F cache, process cache, prewarmed processes). — [WebProcessPool.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/WebProcessPool.cpp)
- DDG `TabCrashRecoveryExtension.webContentProcessDidTerminate`: builds a `WKError(.webContentProcessTerminated)` with the reason, shows a crash error page (with "report broken site"), tracks crash loops (< 5 s apart = loop), fires a pixel (throttled to 1 per 0.1 s). — [TabCrashRecoveryExtension.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/Tab/TabExtensions/TabCrashRecoveryExtension.swift)

### Inferences
- Implement the delegate: on terminate while the tab is background, mark it "asleep" with its last snapshot and interaction state (equivalent to your own sleep state), rather than letting WebKit auto-reload on show; for the selected tab reload once and show an error page on a second crash within ~30 s.
- A process terminated for ExceededProcessCountLimit needs explicit `reload()` on wake; do not assume the page is still there.
- `webView.url` and the back/forward list remain readable after termination in most cases but I have not verified that; save interaction state before background where possible.

### Gaps
- Whether `interactionState` is still retrievable after process death was not verified.
- Exact conditions when memory-limit termination (Jetsam-style) occurs for macOS web content processes: no source.
- Shipping macOS behaviour vs main for the auto-reload logic is unverified.

## 5. Process model, throttling, background behaviour, Safari

### Takeaway
Each WKWebView gets its own web process by default (until a very high internal limit), non-visible views drop their foreground process assertion and are throttled/suspended by RunningBoard, but audible and capturing pages are protected. I found no authoritative source on Safari's own tab discard policy; only user reports. The "~10 s decoded image discard" claim is not verified.

### Cited Findings
- Apple doc text for `WKProcessPool`: by default each web view gets its own process space until an implementation-defined limit, after which views sharing a `WKProcessPool` share a process. `maximumProcessCount` is deprecated, getter returns `NSUIntegerMax`. — [Apple WKProcessPool docs](https://developer.apple.com/documentation/webkit/wkprocesspool), [_WKProcessPoolConfiguration.mm](https://webkit.googlesource.com/WebKit/+/5ee98c8883ab121686764809a2752a0eb41e4c7c/Source/WebKit/UIProcess/API/Cocoa/_WKProcessPoolConfiguration.mm) (search-result summary; "no-op since macOS 12" not confirmed from a primary source)
- `WebPageProxy::updateThrottleState` (RunningBoard builds): when the view is visible it takes a foreground "visible activity" assertion; when not visible it drops it ("releasing a foreground assertion because the view is no longer visible"); also takes activities for audible/capturing. — [WebPageProxy.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/WebPageProxy.cpp)
- Private opt-out: `pageVisibilityBasedProcessSuppressionEnabled` preference; if disabled, the page takes a token on the process pool that disables suppression of support processes (network/storage). It affects support-process suppression, not the web process's own visibility assertion in the code I read. — WebPageProxy.cpp (`updateThrottleState`), [WebProcessPoolCocoa.mm](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/Cocoa/WebProcessPoolCocoa.mm) (`processSuppressionEnabled`)
- `ProcessThrottler` constants: `processSuspensionTimeout = 20 s`, `removeAllAssertionsTimeout = 4 min`; states Foreground/Background/BackgroundIdleJetsam/NearSuspended. — [ProcessThrottler.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/ProcessThrottler.cpp)
- Visibility-driven rendering: `Page::setIsVisibleInternal` runs on activity-state change in WebCore (what it frees was not read). — [Page.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/page/Page.cpp)
- Prewarmed processes exist in `WebProcessPool` (`m_prewarmedProcesses`, `prewarmedProcessCountLimit()`, not prewarmed when near the process-count limit); they are shut down by `reclaimIdleProcesses`. — WebProcessPool.cpp. `_warmInitialProcess` not located in my fetched files (unverified).
- Site Isolation: active WebKit development through 2026 (bugs 305328, 315693, 326482 etc.); I did not find a statement that it is on by default for WKWebView on macOS. — [bug 326482](https://bugs.webkit.org/show_bug.cgi?id=326482), [bug 315693](https://bugs.webkit.org/show_bug.cgi?id=315693) (search results, content not read)
- Safari tab behaviour: no Apple/WebKit documentation of Safari's discard policy found. Only user reports of Safari reloading tabs on switch (iOS 26, Safari 26.2-26.3 on macOS per a TidBITS thread) and a Level1Techs reply about a "stop unused tabs when memory is low" setting. — [TidBITS thread](https://talk.tidbits.com/t/x-twitter-page-misbehaves-in-safari-26-2-and-26-3/32921), [Level1Techs](https://forum.level1techs.com/t/safari-keeps-reloading-tabs-when-switching-back/252245), [Apple discussions](https://discussions.apple.com/thread/256242013) (weak, anecdotal)
- Firefox iOS: ADR 0010 (status Proposed, dated 2026-04-30) would respond to memory warnings by calling `Tab.close()` on all non-selected tabs with a WebView, returning them to "zombie" state (URL/title kept, page reloads on return); existing design never creates a WebView for tabs not yet selected after restore; motivation: 7.8M Sentry watchdog terminations, users with thousands of tabs. — [adr/0010](https://github.com/mozilla-mobile/firefox-ios/blob/main/adr/0010-offload-background-webviews-on-memory-warning.md)

### Inferences
- The visible-activity assertion logic implies a hidden WKWebView is eligible for suspension; a snapshot overlay is therefore the standard way to hide the resume latency. Whether Safari "blank on switch" is discard, a process-suspended compositor, or a reload cannot be separated with the evidence found.
- A hidden WKWebView that remains in the view hierarchy but with `isHidden = true`/not in window keeps its process alive (own process, up to a very large limit), so memory, not process count, is the real constraint for sleeping policy.

### Gaps
- Not verified: RunningBoard throttle/suspension specifics for apps built with macOS 14/15 SDKs; the "~10 s discard of decoded images/rendering resources" figure (I found no source or constant; do not state it as fact); `_warmInitialProcess`; which pages stay running beyond audible/capturing (e.g. WebRTC, Now Playing, PiP).
- Whether a view removed from its window vs merely hidden changes visibility (isViewVisible) was not read; macOS `pageClient->isMainViewVisible()` implementation not checked.
- Safari's tab unload policy: no authoritative evidence.

## 6. Memory pressure and per-process memory

### Takeaway
`DispatchSource.makeMemoryPressureSource(eventMask:queue:)` delivers `.warning`/`.critical`/`.normal`; DDG uses only `.critical` as the sleep trigger and reads resident size per web-process pid via `proc_pidinfo`. Normal-level delivery is unreliable per secondary sources.

### Cited Findings
- DDG `MemoryPressureReporter`: `DispatchSource.makeMemoryPressureSource(eventMask: .critical, queue: .main)`, posts notification `memoryPressureCritical`. — [MemoryPressureReporter.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/AppHealth/MemoryPressureReporter.swift)
- DDG `TabSuspensionService`: on critical pressure, for each non-burner window and each non-suspended tab whose `lastSelectedAt` is nil or older than `minimumInactiveInterval` (default 10 minutes, overridable by remote config; 5 s debug) call `suspendTab`; skips the selected tab, pinned tabs, tabs loading, playing audio, capturing mic/camera, in PiP, displaying PDF, non-http(s), Duck.ai pages, domain exceptions, pages that report unable to suspend via a user script. Replaces the loaded `Tab` with an `UnloadedTab` (holds interaction state, title, favicon, snapshot id), freeing the WKWebView. — [TabSuspensionService.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/TabBar/ViewModel/TabSuspensionService.swift), [TabSuspensionExtension.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/Tab/TabExtensions/TabSuspensionExtension.swift), [TabCollectionViewModel.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/TabBar/ViewModel/TabCollectionViewModel.swift) (`suspendTab`)
- DDG reads the web view's pid via `webView.webProcessIdentifier` (public, macOS 15+? availability not verified) and memory via `proc_pidinfo(pid, PROC_PIDTASKINFO)` `pti_resident_size`; its monitor separately reads `phys_footprint` from `task_vm_info`. — [MemoryUsageMonitor.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/AppHealth/MemoryUsageMonitor.swift)
- DDG tab lazy loader on launch: caps at 20 lazy-loaded tabs, 10 adjacent, 3 concurrently loading; non-selected restored tabs are `UnloadedTab`s (no WKWebView) until selected. — [TabLazyLoader.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/Tab/TabLazyLoader/TabLazyLoader.swift)
- API semantics: Apple docs list warning/critical levels; third-party XNU docs describe critical as "expect latencies and consider dropping all caches"; Chromium notes handler not reliably called on return to normal on some macOS versions. — [Apple docs](https://developer.apple.com/documentation/dispatch/dispatchsourcememorypressure), [XNU doc copy](https://cs.iossec.tech/xnu/latest/source/doc/vm/memorystatus_notify.md), [Chromium memory_pressure_monitor_mac](https://chromium.googlesource.com/chromium/src/+/69b378ee1/base/memory/memory_pressure_monitor_mac.cc)
- WebKit itself reacts to memory pressure in the UI process by clearing the B/F cache and idle processes (see section 4); so hooking the same signal means your sleeping competes with WebKit's own reclaim.

### Inferences
- A defensible policy modelled on DDG: on `.warning` sleep tabs idle > N minutes largest-memory first; on `.critical` sleep all eligible background tabs older than a short threshold; never sleep the selected, audible, capturing, PiP, loading, or user-edited-form tabs. Memory per tab can be read via `webView.webProcessIdentifier` + `proc_pidinfo`/`proc_pid_rusage` (`phys_footprint` is the better measure than resident size, as the OS jetsam accounting uses it; this last point is my knowledge, not verified from a source here).
- DDG chooses only `.critical`, a conservative design; whether `.warning` is actually delivered early enough on Apple silicon Macs with large RAM is untested here.

### Gaps
- Per-process memory thresholds (jetsam limits for web processes on macOS): no source.
- Real-world frequency of `.warning` vs `.critical` events on macOS: no source.
- Availability version of `WKWebView.webProcessIdentifier` not verified.

## 7. Cost of creating a WKWebView; spare views

### Takeaway
No authoritative number found; reports range from a few ms to 100+ ms including process-pool and first-load costs, and warm-up pools are a known third-party technique with mixed evidence. WebKit already prewarms a spare web process internally.

### Cited Findings
- Apple forum report: 1+ WKWebView creations delayed app startup by 100+ ms; much time is process pool creation/management. — [Apple forums 733774](https://developer.apple.com/forums/thread/733774)
- WebKit bug: each WKWebView init spends a few ms on disk; very first page load delayed ~100-150 ms while the network process starts. — [bug 165268](https://bugs.webkit.org/show_bug.cgi?id=165268), [bug 203165](https://auto-bugs.webkit.org/show_bug.cgi?id=203165) (from search summary, not fully read)
- Warm-up libraries exist (e.g. WebViewWarmUper, eaceto/wkwebview_warmup, NSTViewWarmuper), reporting ~45% lower load time in one iOS 12.2 benchmark; a 2026 forum post on macOS 26.2 (iOS app on Mac) says pre-warming and sharing a pool did not reduce a ~3 s delay. — [WebViewWarmUper](https://github.com/bernikowich/NSTViewWarmuper), [forums 810699](https://developer.apple.com/forums/thread/810699)
- WebKit's own process prewarming: `WebProcessPool` keeps prewarmed processes (limited by `prewarmedProcessCountLimit`, skipped near the process-count limit) and clears them on memory pressure. — [WebProcessPool.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/WebProcessPool.cpp)

### Inferences
- Creating the new WKWebView for a woken tab is probably dominated by process launch plus page load, not object creation, so the snapshot overlay and hover pre-wake (create + restore on hover) target the right latency. A kept-alive spare unattached WKWebView is a plausible optimisation but unmeasured; Kestrel should benchmark it itself (cold creation, spare creation, restore-to-didCommit) on target hardware.

### Gaps
- No measured creation time for macOS 26/27 on Apple silicon; no first-party statement that a pre-created spare view is supported or beneficial; `_warmInitialProcess` not found.

## 8. How DuckDuckGo macOS and Firefox iOS implement it (design summary from the code)

### Takeaway
Both treat a sleeping tab as a data record (URL, title, favicon, interaction state, snapshot id) with no WKWebView; wake = create a WKWebView, load/restore state, with a stored snapshot shown meanwhile (DDG shows it as preview/unloaded-tab view; Firefox keeps `Tab.screenshot`).

### Cited Findings
- DDG: `UnloadedTab` is a "Lightweight data-only representation of a tab that has not yet been materialized into a full Tab"; `materialize()` constructs a `Tab`, re-applies local history IDs and snapshot identifier; a suspended tab remembers `lastSuspendedURL` for telemetry (same-URL, same-domain etc.). Selecting the tab materializes it and reloads (`reloadIfNeeded`). — [UnloadedTab.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/Tab/Model/UnloadedTab.swift), [UnloadedTabViewModel.swift](https://github.com/duckduckgo/apple-browsers/blob/main/macOS/DuckDuckGo/Tab/ViewModel/UnloadedTabViewModel.swift)
- DDG caveat in code: muted tabs are not suspended because muted state is not persisted by state restoration. — TabSuspensionExtension.swift
- Firefox: `TabDataStore` package persists window/tab data; `TabSessionStore` persists per-tab session `Data` (interactionState) in files keyed by tab UUID; `Tab.close()` sets `webView = nil`; webview recreated by `createWebview(restoreSessionData:)` which loads URL then assigns interactionState. — [TabDataStore](https://github.com/mozilla-mobile/firefox-ios/tree/main/BrowserKit/Sources/TabDataStore), Tab.swift (above)

### Inferences
- The two shipped designs converge on: data-only tab model, snapshot image per tab id on disk, interaction state per tab, eligibility guard list, and lifecycle observers on memory pressure; Kestrel's design matches that common structure.

### Gaps
- Firefox iOS has no memory-warning handler in shipped code (ADR 0010 is only "Proposed"); I did not find a Firefox desktop-like design document beyond that ADR.
- I did not read DDG's tab-switch overlay view code (where the snapshot is composited and how it is removed) in detail; it is not clear when they remove the overlay (no paint-signal SPI found, so likely on didFinish).
