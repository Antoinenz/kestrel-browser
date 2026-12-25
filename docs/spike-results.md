# Spike results

Measured results for the spikes in [10-spike-plan.md](10-spike-plan.md). Newest section last. Unlike docs 00-12, everything here was run on a real Mac.

## Preflight (2026-12-25)

**Machine:** MacBook Air M1, 8 GB RAM, macOS 27.0.1 (26A434), Xcode 27.3, Swift 6.4.4, free-account Apple Development certificate, about 14 GB of free disk.

**Method:** a small command-line program built for macOS 15.4 that creates a `WKWebExtension` from each extension already installed for Safari and prints its manifest errors. Nothing was loaded into a controller, so no extension code ran.

| Extension | `init(appExtensionBundle:)` | `init(resourceBaseURL:)` on `Contents/Resources` | Manifest errors |
| --- | --- | --- | --- |
| Proton Pass 1.45.0 | parses | parses | none |
| uBlock Origin Lite 2026.1218.1630 (52 rulesets) | parses | parses | none |

What this settles:
- WebKit on macOS 27 accepts another vendor's installed `.appex` at the parsing step. Whether it runs is still open.
- Neither extension has to be built from source for Spike 1. The installed copies hold the built files, and uBOL also publishes a `safari.zip` with each release.
- uBOL declares Safari 18.6 as its minimum, which shipped alongside macOS 15.6. Whether `WKWebExtension` enforces that value is untested.

Limits of this machine:
- It only runs macOS 27, so the 15.4 floor cannot be tested here.
- 8 GB of RAM suits the memory-pressure tests, but says nothing about `.warning` on large-RAM Macs.
- Free disk is tight for a DuckDuckGo or Proton WebClients checkout and build.

Still open for Spike 1: everything at runtime (background start, Proton login, autofill, passkeys, native messages, uBOL blocking, rule compile time).

## Spike 1: extensions (2026-12-25): passes

**Method:** a small AppKit app in [`spikes/01-extensions`](../spikes/01-extensions/) with its own `WKWebExtensionController`. It loads the installed Safari copies (Proton Pass 1.45.0, uBlock Origin Lite 2026.1218.1630) and grants what their manifests ask for. Same Mac as the preflight, with the display off, so every page counted as hidden.

### uBlock Origin Lite: passes

Six ad and tracker scripts and one ordinary script were loaded into `example.com`.

| | Ran for real | Blocked | Replaced by a stand-in | Ordinary script |
| --- | --- | --- | --- | --- |
| Without uBOL | 6 | 0 | 0 | loaded |
| With uBOL | 0 | 3 | 3 | loaded |

| Start | Blocking begins after |
| --- | --- |
| First ever (2 runs) | 7.9 s and 7.8 s |
| Later, rules already compiled (3 runs) | 0.88 s, 0.78 s and 0.78 s |

- No errors on `example.com`, its popup works, and it reports "optimal" mode, so host access is in effect.
- Pages opened before blocking begins are not filtered. Kestrel should hold the first page load until the rules are ready, and show progress on the first install.
- Not tested: hiding page elements, "complete" mode, real sites.

### Proton Pass: passes

| Check | Result |
| --- | --- |
| Background script starts | yes, in 0.54 s, no errors |
| `account.proton.me` can message the extension (`externally_connectable`) | yes, it replied `success` |
| Passkey script wraps `navigator.credentials.create` on webauthn.io | yes |
| Popup | shows its sign-in screen |
| Native messages seen | `environment` only; an empty reply was accepted |
| By hand: sign-in, filling a login, registering and using a passkey on webauthn.io, copying from the popup | the owner went through the list and reported that everything worked, except that the popup closed by itself (fixed, see below) |
| Passkeys on sites that use another site's domain (related origins) | not tested |

- **The extension ID matters.** Proton's site only talks to `me.proton.pass.catalyst.safari-extension (2SB5Z68H26)`, so `WKWebExtensionContext.uniqueIdentifier` must be set to the bundle id and team id in that form.
- **`credentials` and `refreshCredentials` carry login tokens** to the host app. Never log or store them.
- `baseURL` and `uniqueIdentifier` should stay the same between launches, or the extension loses its storage. The app sets both; losing storage without them was not tried.

- **Never replace a toolbar button while its popup is open.** The test app rebuilt its buttons on every update, and Proton Pass updates its button each time the popup opens. The popup lost its anchor and closed after 0.6 s. Updating the buttons in place fixed it: both popups stayed open in 3 of 3 runs (`--check-popup`).

### Hidden pages (matters for docs 02 and 03)

- Timers are slowed, not stopped: 40 one-second timers took 70 s. `inactiveSchedulingPolicy = .none` made no difference over that time.
- No animation frames run, so CSS fade-ins never finish. Proton's popup was an empty background until its animations were ended by script. A tab woken before it is shown can look blank in the same way, and a `requestAnimationFrame` probe (Spike 6) cannot fire until the tab is visible.
- `takeSnapshot` of a popup's web view that was in no window gave an empty image. The same view gave a correct one once it was inside a window.

**Decision:** go. Both extensions work in our own app, so the from-scratch build continues with Spike 2.

## Spike 2: window and instant new tab (2026-12-25): passes

**Method:** an AppKit window with a tab strip, address bar and native new tab page in [`spikes/02-new-tab`](../spikes/02-new-tab/), using the Rust core through UniFFI. Pages come from a small server inside the app, so the internet plays no part.

### A spare web view is worth it, if it has already loaded a blank page

20 tries each, in random order, run twice. The window was covered, so painting could not be measured. The time is from the command to load until the page's first response is shown (`didCommit`).

| Web view | First response, median (run 1 / run 2) | Slowest | Cost |
| --- | --- | --- | --- |
| Made when needed | 100 / 102 ms | 289 / 568 ms | none |
| Spare, never loaded anything | 104 / 106 ms | 280 / 290 ms | none |
| **Spare, blank page loaded** | **20 / 22 ms** | 27 / 138 ms | about 10 MB |
| Made when needed, session restored | 101 / 102 ms | 158 / 536 ms | none |

- Making the view takes about 13 ms. The rest is WebKit starting a process, which it only does at the first load. That is why an unused spare does not help.
- **Decision:** keep one spare per active profile with a blank page loaded, make the next one when it is taken, and drop it when memory is short. Waking a sleeping tab should take the spare as well; restoring a session into it still has to be measured (Spike 3).

### The Rust core is fast enough to answer within the keystroke

| Call from Swift | Median |
| --- | --- |
| Empty call across the bridge | 0.5 µs |
| Address or search? | 2.3 µs |
| Best 4 of 50,000 pages for the typed text | 0.9 to 2.1 ms, slowest 5.8 ms |

A frame lasts 16.7 ms at 60 Hz. Copying the answer to Swift is not a concern.

### Typing straight after Cmd+T

A real key press through the app's queue, with the app in front. "At once" puts Cmd+T and seven letters in the queue together; 60 ms apart is fast typing.

| Page | Letters | macOS's own handling | Browser takes the shortcut first |
| --- | --- | --- | --- |
| Idle | at once | 0 of 20 complete, all went into the old page | **20 of 20** |
| Idle | 60 ms apart | 20 of 20, ready after 12 ms (slowest 40) | 20 of 20, ready after 9 ms (slowest 14) |
| Busy for 600 ms | at once | 0 of 10, all went into the old page, ready after 557 ms | **10 of 10**, ready after 13 ms |

- **Decision:** the browser handles its own shortcuts before the page sees them. Left alone, macOS asks the page first and waits for its answer, so a busy page holds up the new tab and gets what was typed.
- The new tab itself takes 6 ms and 11 ms with drawing, which is less than one frame. Most of it is giving the address field the focus.
- Not run: the busy page with letters 60 ms apart.

**Result:** passes.

## Spike 3: sleeping tabs with pictures (2026-12-25): passes on test pages

**Method:** [`spikes/03-sleeping-tabs`](../spikes/03-sleeping-tabs/), with Helium's Classic layout. A tab is put to sleep by saving `interactionState`, the scroll position and a picture, and dropping its web view. The app films its own window at 60 frames a second and compares every frame with the page. Test pages come from inside the app: an article, a heavy page (30,000 boxes), and an app that fetches its content late and scrolls inside a box.

### No blank frames, once the picture always goes first

8 switches for each page and case, 96 in total. First version: 2 blank frames, both from tabs that were **awake**. With the changes below: **0 blank and 0 wrong frames**.

| Switching to | Picture on screen | Live: article | Live: heavy | Live: app |
| --- | --- | --- | --- | --- |
| A sleeping tab, no spare web view | about 25 ms | 170 ms | 321 ms | 478 ms |
| A sleeping tab, with the spare | about 25 ms | **79 ms** | 251 ms | 410 ms |
| A sleeping tab after 300 ms of pointer rest | about 25 ms | **already live** | **already live** | 85 ms |
| An awake tab | about 25 to 33 ms | already live | already live | already live |

What it took:
- **Show the picture before anything else**, and send it to the screen before making or attaching a web view. Making a view keeps the app busy for about 60 ms (10 ms with the spare), and WebKit holds back the window's drawing while a page returns to it.
- **Awake tabs need the picture too**, for a frame or two, until the page has painted.
- **Convert the picture when it is taken**, not when it is shown. That cut sending it from about 25 ms to 5 ms.
- **A page put behind the current one still paints.** WebKit counts it as visible, so a tab can wake completely before it is shown.
- **Remove the picture when the page looks like it**: painted, at the old place, and similar in a 32 by 20 comparison, or loaded and no longer changing. A click or scroll removes it at once.

### What a page keeps

| | Kept? |
| --- | --- |
| History list, page scroll, text typed into forms | Yes, WebKit does this |
| Scroll position inside a box, as most web apps use | Yes, with our own script |
| Anything only in the page's scripts (an unsent chat message in some apps, a game) | **No.** The page starts again. Such tabs must be protected from sleep |

The saved state is 1 to 35 KB. The spare's blank page does not end up in the history list.

### Pictures

| | Normal page | Heavy page |
| --- | --- | --- |
| Taking it (2468 x 1504) | 4 to 7 ms | 115 ms, without blocking the app |
| Packed as JPEG | 290 to 510 KB, 8 to 14 ms to pack, 9 to 23 ms to unpack | 913 KB |
| Packed as HEIC | 110 to 220 KB, 42 to 133 ms to pack, 20 to 110 ms to unpack | 415 KB |

- They work while the page is hidden behind another, just after it leaves the window, and three seconds later (slower).
- **WebGL and playing video are included.** The docs said otherwise.
- Unpacked, a picture takes 14 MB. **Decision:** keep the last few unpacked, the rest as JPEG, and unpack on hover.

### Six real sites, over the internet, twice

| Site | Live after | Back at the same place |
| --- | --- | --- |
| Wikipedia | 0.5 s | yes |
| MDN | 0.3 to 1.0 s | yes |
| GitHub | 0.5 s | yes |
| BBC News | 0.7 to 1.3 s | yes |
| DuckDuckGo results | 1.2 s | yes |
| YouTube | 1.9 to 2.0 s | yes |

At first GitHub and YouTube came back at the top, because they scroll there themselves once their scripts start. The old place is now held until three seconds after loading or until the reader does something.

### Still open

- Holding the old place was added after that filming. Filmed again since: 64 switches, 0 blank and 0 wrong frames.
- Sites that need a login, and pages with something half typed that WebKit does not restore.

## Spike 4: short memory and crashed pages (2026-12-25): passes

**Method:** [`spikes/04-memory`](../spikes/04-memory/), the app from Spike 3 with a `Sleeper` that follows macOS's memory warnings. The core chooses the tab. The shortage was simulated; the real state of the Mac was only logged.

### When a page's process dies

| | WebKit alone | Kestrel |
| --- | --- | --- |
| Hidden tab | Stays dead until shown, then loads again | Asleep with its picture after 6 ms; live 60 to 70 ms after the click, with scroll and form text |
| Current tab | Loads again, **typed text is lost** | Live again after 82 to 259 ms, with scroll and form text |
| Current tab, twice within 30 s | Not tried | A page that says so, and a button to load it again |

**A bug this found, also outside crashes:** a spare web view that was handed out while its own blank page was still loading could end up on that blank page. Right after a spare was made, up to 3 of 10 tabs woke blank, and 2 of 50 typed addresses failed. Now a spare is used only when it has finished: 100 of 100 right.

### Which tabs may sleep

| Page | Protected? |
| --- | --- |
| Text typed in a field, an editable box or a frame | Yes, until the form is sent |
| Text that the page filled in itself | No |
| Playing sound | Yes |
| Paused sound, silent video, sound that was not allowed to start | No |
| PDF, page still loading | Yes |

- WebKit's public `requestMediaPlaybackState` says "playing" for paused sound and for silent video. The private `_isPlayingAudio` is right in every case.
- A recording paused at 12 s came back at 12.0 s, still paused.
- Not tested: camera and microphone, full screen, picture in picture. They need a person.

### Which tab first, and when

With four tabs at "critical": the large one (43 MB, left 20 minutes ago), then the small old one (12 MB, 25 minutes), then the recent one (68 MB, 1 minute), 11 ms in all. The tab with typed text stayed awake, although it was the oldest. At "normal" and at "warning" nothing slept, because the tabs used little memory.

**"Warning" means little on an 8 GB Mac.** In 60 minutes of ordinary use with builds running, macOS reported "warning" 85% of the time and "critical" never. **Decision:** at "warning" only tabs older than 10 minutes sleep, and only when all tabs together use more than a quarter of the memory. At "critical" every unprotected tab older than 30 s does.

### Real sites left alone for 30 minutes

Wikipedia, GitHub, BBC News, YouTube and The Guardian, with no tab put to sleep by us and macOS at "warning" for most of the time.

| | Left just now | After 5 minutes | After 30 minutes |
| --- | --- | --- | --- |
| Memory of the five together | 1,313 MB | 929 MB | 908 MB |
| Processor use | not measured | not measured, but memory stopped changing after 4 minutes | **none** in 20 seconds: WebKit has suspended them |
| Process still the same, scripts still running | yes | yes | **yes, all five** |

- **On return** the picture is there at once and the page answers after 0.3 to 0.8 s, probably because macOS has to fetch its memory back from swap first. Filmed after 7 minutes, with all five suspended: something to see after 42 to 138 ms, **0 of 159 frames blank**. (After the 30 minutes the filming was not exact enough to count.)
- **So WebKit does not throw pages away by itself here.** Sleeping is our decision, and worth it only for the memory: 61, 119, 172, 282 and 83 MB came back, against 0.3 to 0.7 MB for a packed picture and a few KB of state.
- YouTube's process took 11 to 20 s to end after its tab was closed; the others took less than 5 s.
- Not done: the same in Safari, and more than five sites.

### The keychain dialog

When a page stores an encryption key (at least one of the five sites above does), WebKit protects it with a key of the app, which it keeps in the keychain. An ad-hoc signed app counts as a different app after every build, so macOS asks for the user's password and the page hangs until then. In the spikes the app now supplies that key itself (`_webCryptoMasterKeyForWebView`, private).

**Decision for the real app:** keep the key in the keychain, and sign every build with one stable certificate, as Fidget and Stems do.

## Spike 6: when has a page painted? (2026-12-25): answered by Spike 3

**Decision:** two `requestAnimationFrame` calls once the page is back at its place, then a comparison with the picture, at the latest when the loaded page has stopped changing for half a second. No blank or wrong frames in 160 filmed switches. WebKit's private paint signals are not needed.

## Spike 7: platform checks (2026-12-25): the automatic part

**Method:** [`spikes/07-platform`](../spikes/07-platform/) asks a page on `example.com` what the WebKit in our own app offers. macOS 27.0.1, MacBook Air M1, free account.

| | In our app |
| --- | --- |
| Protected video (FairPlay) | **Available.** The docs feared it was not. Real services are still to be tried |
| Widevine | No, as in Safari |
| Apple Pay | No |
| Passkeys through macOS | No, needs the paid account. Proton Pass brings its own |
| Notifications / push | The page can ask, but the app has to show them itself / push does not exist |
| Full screen, picture in picture, camera, microphone, screen sharing, WebRTC | Offered. Full screen has to be switched on by the app |
| WebGPU, WebGL 2, WebCodecs, service workers, view transitions | Yes |
| File pickers (`showOpenFilePicker`) | No, ordinary file fields only |
| H.264, HEVC, VP9 | In hardware |
| AV1 | No, the M1 has no decoder |
| Opus, Dolby Atmos (E-AC-3) | In software |

**Still open, needs a person and accounts:** Netflix, Disney+, Max, Spotify and Apple Music; signing in with a passkey through Proton Pass; password AutoFill.
