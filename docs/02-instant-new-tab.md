# 02 - Instant new tab

## The problem

In Safari, opening a tab triggers an animation as the tab is added to the tab bar. Input is effectively delayed until it finishes. In Chrome, the shortcut gives an immediate new tab with the omnibox focused, and typing works straight away.

## Cause

This is a UI choice, not an engine limit. Since we own the UI, we can remove it.

## Design

1. **Focus first, draw second.** On the new-tab command: create the `Tab` model, set it selected, and make the omnibox first responder **synchronously on the same run-loop turn**. Any visual transition happens afterwards and never gates input.
2. **No animation on the critical path.** Insert the tab into the strip with animation disabled (`NSAnimationContext.runAnimationGroup` with `duration = 0`, or `CATransaction.setDisableActions(true)`). If a subtle animation is wanted later, make it start after focus is set, run on layer properties only (opacity/transform), and keep it under ~100 ms.
   - Done 2026-12-26, in 0.2 s (`Motion.swift`). Every view is at its final place in the same turn of the run loop, so clicks and keys never wait. Only the picture slides there: Core Animation adds a shrinking distance to the layer, in macOS's render server, which goes on while the app is busy. A change on the way starts from what is seen. More than three tabs at a time, restored windows, resizing and scrolling are not animated, and with Reduce Motion a new tab only fades in. Measured on a debug build: `newTab` takes 1.5 to 2 ms among 5 tabs and about 3 ms among 60, the layout after it 0.5 and 0.9 ms, the same with and without movement.
3. **Buffer keystrokes.** Since the omnibox is a real `NSTextField` that is already first responder, keystrokes land in it immediately. Verify there is no window where keys go to the previous tab's web view.
4. **Spare web view: yes, with a blank page already loaded.** [Measured](spike-results.md): it cuts the first response from about 100 ms to 20 ms for about 10 MB. A spare that has loaded nothing does not help. The background below was written before that. Creating a `WKWebView` can involve a WebContent process launch. Whether WebKit already prewarms processes for you is **unconfirmed**. Public reports put view creation at a few ms to 100+ ms, and one macOS 26.2 report says warm-up did not help a ~3 s delay. So: start with lazy creation when the user commits a URL, and keep a spare unattached view in `WebViewFactory` only if Spike 2 shows a worthwhile gain (see [11](11-research-findings.md)).
   - The new-tab page is native (an AppKit view, not a web page), so there is nothing to load before the user types.
   - If used, the spare must use the correct profile's `WKWebsiteDataStore`; keep one per active profile or create lazily on profile switch (verify cost), and release it before removing a data store (doc 04).
5. **Keep the shortcut configurable.** Chrome on macOS uses `Cmd+T`; the original request mentioned `Ctrl+T`. The default is `Cmd+T` (owner decision); the binding is a setting and `Ctrl+T` can be added as an alternative. Wire through the main menu key equivalents so system behaviour (menu flash, accessibility) is correct.

## The new tab page

`HomePage.swift`: the eight sites visited most, the first eight bookmarks and the last five closed tabs. It must never cost the key press anything:

- One view per window, shared by all its empty tabs. Its buttons are made once and only get other names.
- It comes up as it was. After the focus is set, a background task compares the version of the history with the one it knows, and only looks for the top sites if that has changed. No timers. The database is only waited for once, when the history is read at the start.
- The top sites come from the history in memory (`History::top_sites`): 2 to 5 ms for 30,000 pages, depending on what else the Mac does. Search results do not count. A site that was removed stays away until its last page is deleted from the history.

`--check-home` measures it. On the development Mac, in a Debug build, a new tab is ready for typing after 2 to 6 ms, with the page or without; the difference is smaller than that between two runs. 300 new tabs in a row take 0.8 to 1.7 s and make no further page, web view or web process.

## Acceptance criteria

- Press shortcut, then type immediately: **no dropped characters**, including when pressing keys within the first frame.
- Time from key-down to omnibox caret visible is under one display frame (~16 ms) on the dev machine. Measure with a signpost (`os_signpost`) from `keyDown` to `becomeFirstResponder`.
- If a spare is kept: it is ready for >99% of new-tab presses in normal use (log spare misses), and the measured gain justifies it.

## Edge cases

- Rapid repeated new tabs (spare pool depth of 1 may run out): either build 2 spares or fall back to normal creation, still without blocking focus.
- Opening a link in a new tab (middle click): can take the spare and start loading, not focus the omnibox.
- Memory: one idle spare per profile is small; make it dismissible under memory pressure.
