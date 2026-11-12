# 03 - Tab sleep, snapshots and seamless switching

## The problem

Safari appears to heavily limit tabs soon after you switch away, which saves RAM and is the right idea. But it can happen about 5 minutes after opening a tab, and switching back shows a blank/black page for 1-2 seconds. The user would rather see the page's last appearance immediately, start moving the mouse toward a target, and have the page become live by the time they click.

> Caveat: from outside, it is not known exactly what Safari does (process killed vs. layers evicted vs. throttled). Doc 10 includes an experiment to characterise the behaviour of a plain `WKWebView` before building on assumptions.

## Strategy: three layers

### 1. Policy: sleep because of pressure, not a timer

`SleepScheduler` decides when a background tab loses its web view.

Inputs:
- system memory pressure: `DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)`
- tab age/idle time, most-recently-used (MRU) rank
- tab "protection" flags: playing audio/video, capturing media, active download, pinned, has unsaved form input (heuristic), recently active
- total number of live web views (soft cap, configurable)

Default policy (tunable):
- Never sleep the active tab or tabs in protected states.
- Do nothing while memory pressure is normal and live count is under the soft cap.
- On `.warning`: sleep least-recently-used unprotected tabs until pressure clears, one at a time.
- On `.critical`: sleep aggressively.
- Optional long idle timeout (e.g. 30-60 min) as a battery measure, off by default or conservative.

This alone removes "tab slept 5 minutes after I opened it."

### 2. Snapshot: always have something to show

- **When to capture:** at the moment the user switches away (view still visible and in a window), plus a throttled refresh (e.g. on load finish and on scroll-stop) for the active tab.
  - Capturing a view that is already hidden/offscreen may yield a blank image, so capture before hiding. Verify behaviour.
- **How:** `WKWebView.takeSnapshot(with:completionHandler:)`. Use a configuration with `rect` = visible bounds, `afterScreenUpdates` appropriate.
- **Storage:** hold the most recent snapshots in memory (small LRU), persist JPEG/HEIC to disk (e.g. in Application Support) keyed by tab id. Retina snapshots are a few MB uncompressed; compress on disk and decode lazily.
- **Dimensions:** snapshot at the window's content size. If the window is resized before wake, scale/letterbox the snapshot and fade as soon as live content is ready.

### 3. Seamless wake

On tab switch to a sleeping/backgrounded tab:

1. **Same frame:** show the snapshot in `ContentContainer`. No blank state is ever visible.
2. Recreate the `WKWebView` (from the warm spare if useful) and restore `interactionState` (back/forward + scroll). If that fails, reload the saved URL.
3. When the new web view reports it has painted (e.g. `didFinish` as a baseline; investigate earlier signals such as first-paint / `didCommit` plus a short delay - verify), swap the live view in. Prefer an instant swap or a very short cross-fade.
4. Until swapped, the snapshot is **non-interactive**. Clicks on it do nothing, or optionally show a tiny "waking" cue. Do not attempt click replay at first (risky: wrong element, side effects).

### Pre-wake (the part that hides the latency)

Start step 2 **before** the user finishes the switch:

- **Hover:** begin waking a tab when the pointer dwells on its tab-strip item (e.g. 80-150 ms dwell, tune).
- **Predictive switching:** on `Ctrl+Tab` / `Cmd+Option+Arrow`, wake the next tab in MRU/adjacent order as soon as the shortcut starts.
- **Prefetch neighbours:** keep the previous tab (the "A-B-A" toggle) warm longer than other tabs.
- Wake work should be low priority and cancellable (if the user moves on, drop it).

Goal: for hover or shortcut switching, the live page is usually ready by the time the user clicks, and the snapshot covers the remainder.

## What we do not control

WebKit and macOS manage WebContent process suspension/termination internally. If the OS or WebKit kills a process, `webViewWebContentProcessDidTerminate(_:)` fires. Handle it by showing the snapshot and reloading from saved state, never a blank or "sad tab" page unless reload fails.

Throttling of non-visible web views (timers, rendering) is expected; keep inactive web views detached/hidden, not rendering.

## Metrics to track

- Time from tab-click to "snapshot visible" (target: same frame).
- Time from tab-click to "live and interactive" with and without pre-wake.
- Count of blank frames observed (target: zero).
- RAM per live tab vs. sleeping tab; number of sleeps per hour (to check the policy is not too eager).

## Open questions (verify in spike)

- Does snapshotting a tab that is not currently on screen work reliably?
- What is the cost (time, memory) of `takeSnapshot` on heavy pages?
- Best "first paint" signal to swap on without a flash.
- Do media/audio sessions survive or need explicit protection against sleeping?
- Does restoring `interactionState` restore scroll position reliably, including for SPAs?
