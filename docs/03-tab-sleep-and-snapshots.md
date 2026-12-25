# 03 - Tab sleep, snapshots and seamless switching

## The problem

Safari appears to heavily limit tabs soon after you switch away, which saves RAM and is the right idea. But it can happen about 5 minutes after opening a tab, and switching back shows a blank/black page for 1-2 seconds. The user would rather see the page's last appearance immediately, start moving the mouse toward a target, and have the page become live by the time they click.

> What is confirmed (from WebKit `main`, not shipping macOS; see [11](11-research-findings.md)): WebKit drops the foreground assertion for non-visible views and may throttle or suspend them (audible and capturing pages are protected). After a web-process termination WebKit may reload automatically, but only when the view is visible (otherwise on next show), and not at all after some termination reasons, which leaves a blank tab. **Safari's own tab-discard policy is undocumented**, so exactly why Safari shows blank tabs (discarded process, suspended compositor, or reload) is unknown. The "~10 s decoded-image discard" idea is **unconfirmed** and is not a premise of this design. Consequence: a snapshot overlay is required, and "hover pre-wake hides the latency" is a **hypothesis to test** (Spike 2/3), not a fact. Spike plan: [10](10-spike-plan.md); detail: [12](12-implementation-plan.md).

## Strategy: three layers

### 1. Policy: sleep because of pressure, not a timer

`SleepScheduler` decides when a background tab loses its web view.

The choice is made in the Rust core (`sleep.rs`): the app reports each tab's idle time, memory and whether it is protected, and the core names one tab or none. Then the app asks again.

- **Memory is fine:** no tab sleeps, however old it is.
- **macOS warns** (`.warning`): only tabs left more than 10 minutes ago, and only when the tabs together use more than a quarter of the Mac's memory. The second rule is needed because this 8 GB Mac is at "warning" about 85% of the time in normal use, usually because of other apps.
- **macOS is nearly out** (`.critical`): every unprotected tab left more than 30 seconds ago, one after the other.
- **Which one first:** the largest result of idle time times memory. A big page left a while ago goes before a small one left long ago.
- **Never:** the current tab, and protected ones (below). Pinned tabs and running downloads join that list when they exist.
- All numbers can become settings. An optional long idle time to save battery is not needed: WebKit stops hidden pages completely after a few minutes ([measured](spike-results.md)).

**Protected** means that sleeping would lose or stop something:

| Protected because | How it is noticed |
| --- | --- |
| Playing sound, picture in picture | WebKit's private `_isPlayingAudio` and `_isPictureInPictureActive`. The public `requestMediaPlaybackState` also counts paused sound and silent video; it is the fallback |
| Camera, microphone, full screen, still loading | Public properties |
| Text typed and not sent, also in editable boxes and frames | A small script that notes real typing and forgets it when the form is sent |
| PDF | The page's type; WebKit does not keep the place in a PDF |

A paused video or recording does not protect a tab. Its position is saved and restored, still paused. A page woken by the pointer must not start playing by itself, so sound needs a click first, as in Safari.

DuckDuckGo, for comparison, reacts only to `.critical` and then sleeps tabs left more than 10 minutes ago.

This alone removes "tab slept 5 minutes after I opened it."

### 2. Snapshot: always have something to show

- **When to capture:** at the moment the user switches away (view still visible and in a window), plus a throttled refresh (e.g. on load finish and on scroll-stop) for the active tab.
  - `takeSnapshot` is a software paint on macOS and ignores `afterScreenUpdates`, and on macOS 27 it includes WebGL and video. It also works behind another page and just after the view has left the window ([measured](spike-results.md)). Treat nil results as "keep the previous snapshot".
- **How:** `WKWebView.takeSnapshot(with:completionHandler:)`. Use a configuration with `rect` = visible bounds; `afterScreenUpdates` has no effect on macOS.
- **Storage:** keep the last few in memory as `IOSurface`s, converted when taken (14 MB each, sent to the screen in 5 ms instead of 25). Pack the rest as JPEG (about 0.5 MB; HEIC is half the size but several times slower) and unpack on hover.
- **Dimensions:** snapshot at the window's content size. If the window is resized before wake, scale/letterbox the snapshot and fade as soon as live content is ready.

### 3. Seamless wake

On tab switch to a sleeping/backgrounded tab:

1. **First:** show the snapshot and flush it to the screen before touching any web view, also for a tab that is awake. No blank state is ever visible.
2. Take the spare web view, **only if its blank page has finished loading** (otherwise that page can win over the restored one), and restore `interactionState` (history, scroll and form text; this reloads the page, so anything only in its scripts is lost). If that fails, reload the saved URL. Hold the old scroll position until the page settles, because some sites scroll to the top themselves.
3. When the new web view reports it has painted, swap the live view in. Public signals are only `didCommit` and `didFinish` (DuckDuckGo uses `didFinish` plus a delay); `underPageBackgroundColor` reduces white flash. Two `requestAnimationFrame` calls after the page is back at its place, then a comparison with the snapshot, gave no blank frames in Spike 3. Swap instantly.
4. Until swapped, the snapshot is **non-interactive**. The first click or scroll on it shows the live page at once, if it has painted. Do not attempt click replay at first (risky: wrong element, side effects).

### Pre-wake (the part that hides the latency)

Start step 2 **before** the user finishes the switch:

- **Hover:** begin waking a tab when the pointer rests on it for 100 ms. The page wakes *behind* the current one, where WebKit still paints it, so it is usually live before the click.
- **Predictive switching:** on `Ctrl+Tab` / `Cmd+Option+Arrow`, wake the next tab in MRU/adjacent order as soon as the shortcut starts.
- **Prefetch neighbours:** keep the previous tab (the "A-B-A" toggle) warm longer than other tabs.
- Wake work should be low priority and cancellable (if the user moves on, drop it).
- A page that is not visible yet runs no animation frames ([measured](spike-results.md)), so a site that fades in is still blank when its tab is shown. Keep the snapshot up until it has really painted.

Goal: for hover or shortcut switching, the live page is usually ready by the time the user clicks, and the snapshot covers the remainder.

## What we do not control

WebKit and macOS manage page processes themselves. When one dies, `webViewWebContentProcessDidTerminate(_:)` fires, and Kestrel handles it so that WebKit does not reload on its own schedule. All of this is [tested](spike-results.md):

- **A hidden tab** becomes a sleeping tab with its picture. Scroll and form text come back, because `interactionState` can still be read after the process has died.
- **The current tab** is loaded again at once, with its place and typed text from at most about a second before. WebKit itself only knows them from when the page last left the window, so the page tells the app after typing and scrolling. The text stays in memory, and password and card fields are left out. Text typed in frames inside the page is not kept.
- **Twice within 30 seconds** while it is the current tab: a page that says so, with a button to load it again. Crashes of hidden tabs do not count.

Throttling of non-visible web views (timers, rendering) is expected; keep inactive web views detached/hidden, not rendering.

## Metrics to track

- Time from tab-click to "snapshot visible" (target: same frame).
- Time from tab-click to "live and interactive" with and without pre-wake.
- Count of blank frames observed (target: zero).
- RAM per live tab vs. sleeping tab; number of sleeps per hour (to check the policy is not too eager).

## Open questions

Spikes 3 and 4 answered the rest ([results](spike-results.md)).

- Unsent work that is only in a page's scripts and was not typed, such as a drawing or a game. Only the owner's own rule for a site ("never sleep") can protect that.
