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

- Holding the old place was added after that filming. Filming again was cut short when the display went to sleep: no blank frames in the part that ran, but the article page moved by about 40 points during it, cause not known yet.
- A tab that has been in the background for many minutes (Spike 4).
- Sites that need a login, and pages with something half typed that WebKit does not restore.

## Spike 5: profiles (2026-12-25): passes

**Method:** a small app without an interface in [`spikes/05-profiles`](../spikes/05-profiles/), with a site inside the app that numbers its answers and writes down every request. Each check starts the app again where a restart matters. Same Mac as before, busy with other work, so times are on the high side.

### Profiles share nothing

Marks were left in one web view and looked for in six others. The second tab of the same profile is the control: it has to see them. 3 runs, all the same.

| Left in profile A | A, second tab | Profile B | Default store | Private |
| --- | --- | --- | --- | --- |
| Cookies (from script and `HttpOnly`) | seen | no | no | no |
| localStorage, IndexedDB, Cache Storage, files (OPFS) | seen | no | no | no |
| Service worker | answers | no | no | no |
| HTTP cache | used | no | no | no |
| `BroadcastChannel` message | heard | no | no | no |

- Private windows share with each other if they use the same `nonPersistent()` store, and not if each has its own.
- A proxy set on one store applies to that profile only.
- **WebCrypto keys:** WebKit asks the app for a master key for each web view (not a public call), so each profile can have its own. With another key the stored ones cannot be read, and with the right one they can again.

### What is left after quitting

Quitting at once, after 1 s and after 5 s, by `exit`, normally and with `kill -9`, 3 times each: **everything lasting was there every time**.

| Not kept | What to do |
| --- | --- |
| Session cookies, which many logins use | Save `httpCookieStore.allCookies()` and set them again before the first page. Works, `HttpOnly` stays |
| `sessionStorage`, also when the tab's `interactionState` is restored | Nothing found |
| Text typed into the tab in front | WebKit only adds it to `interactionState` when the page leaves the window. Take the view out first: 3 of 3 kept, otherwise 0 of 3 |

### Private stores

Nothing was found on disk, neither while the page was open nor after quitting, and no file of the app or its WebKit processes had changed (3 runs). Files (OPFS) do not work in them, and neither does the HTTP disk cache.

### Extensions

A controller per profile with `Configuration(identifier:)` works. An extension can be on in one profile and off in another, and its storage is separate.

**Set `defaultWebsiteDataStore` to the profile's store.** Without it:
- the extension's cookies API reads the default store instead of the profile,
- the background scripts of two profiles get in each other's way, and only one of them answers.

Proton Pass (not signed in) started in two profiles at once without errors. Both answered `account.proton.me` and sent the native message `environment`.

uBlock Origin Lite with one page open in each of two profiles:

| In | Memory after 50 s | Highest for the app itself | Blocking begins, first time | Later starts |
| --- | --- | --- | --- | --- |
| no profile | 88 MB | 24 MB | | |
| one | 136 MB | **521 MB** | 9 to 13 s | 3.7 s or 12 s |
| both at once | 164 MB | **898 MB** | 9 to 12 s and 16 to 17 s | 5 to 19 s |

Memory: medians of 3. Times: 2 to 11 starts each. Runs while the Mac was overloaded are left out, there it took up to 28 s.

- **Every start compiles the rules again**, in the app's own process. It is done 12 to 45 s after the start. uBOL changes its set of rules while running, and WebKit then finds that the saved ones do not fit. About every second start has to wait for this. It also happens with a single controller without profiles. Spike 1 measured 0.8 s, probably because it always quit before the change.
- Each profile has its own compiled copy, 96 to 130 MB. Quitting while it compiles left a file of up to 108 MB behind, and later starts did not remove it.

### Removing a profile

`remove(forIdentifier:)` deletes the whole folder. The error while something still uses the store is `WKWebSiteDataStore` 1, "Data store is in use", and nothing is lost then.

| Closed before | Can be removed after |
| --- | --- |
| Pages, or a spare | 20 to 100 ms |
| **Pages with a service worker** | **10.3 s**, also if the store is emptied first |
| Extensions, unloaded and their controller released | 60 to 80 ms |

- **Extension data stays.** It is in another folder, and the controller can empty it but not delete it or the compiled rules.
- **Files that pages write (OPFS) leave a copy behind**, in the temporary folder of WebKit's network process. 3 of 3 outlived removing the profile, and emptying the store does not delete them either.
- `removeData` of all types works while pages are open. A page then found none of the marks.
- `fetchAllDataStoreIdentifiers` lists the folders on disk, a moment late for a new store. Private stores and the default one are not in it.
- **Both calls crash the app if they are the first use of WebKit** (every time). Making any store first avoids it.

### Where it all is

| | In `~/Library/WebKit/<bundle id>/` | In Time Machine backups |
| --- | --- | --- |
| Cookies, storage, service workers | `WebsiteDataStore/<uuid>/` | yes |
| HTTP cache | `WebsiteDataStore/<uuid>/NetworkCache/` | no, WebKit excludes it |
| Extensions | `WebExtensions/<uuid>/` | yes, with the compiled rules |

### What a profile costs

| | Same profile | Existing profile, not used yet | New profile | Private |
| --- | --- | --- | --- | --- |
| First page after starting the app | | 253 ms | 264 ms | 285 ms |
| One more page | 86 ms | 90 ms | 89 ms | 86 ms |
| The same with a spare | 15 ms | not measured | 20 ms | 14 ms |

Medians of 8 (first row) and 12. A spare takes 11 MB, no matter if it belongs to the same profile or another. **All profiles share one network process** (7 to 9 MB) and one graphics process.

### The disk cache

What WebKit asks again, for the page and its style, script and picture. 2 runs, all the same.

| The site sends | Opened again | Woken from `interactionState`, also after a restart | The same with the site down |
| --- | --- | --- | --- |
| `max-age=3600`, or only `Last-Modified` from weeks ago | nothing | nothing | complete |
| `max-age=1`, `no-cache` or only `ETag` | asks, gets "not changed" | **nothing** | **complete** |
| Nothing about caching | all again | only the parts | parts missing |
| `no-store` | all again | all again | does not load |

- Going back works like waking. Only the last 2 pages stay alive in memory.
- `returnCacheDataElseLoad` and `returnCacheDataDontLoad` are public and gave the same result as waking.
- **The limit is about 75 MB per profile**, on a disk with 103 GB free. There is no public way to read or set it, and `URLCache.shared` has no effect. The size can be found by adding up the folder. A private call (`WKContextSetCacheModel`) lifted the limit past 209 MB.
- Of 20 pages, all were still there after loading 40 MB of other things, 16 after 80 MB, 4 after 160 MB and none after 320 MB.
- `fetch()` in a page with a service worker skipped the HTTP cache, even when the worker did nothing.

### Web archives compared with the cache

Two runs. "Without the site" means a proxy that does not exist.

| Site | Archive | Making it | Archive without the site | Cache without the site |
| --- | --- | --- | --- | --- |
| Wikipedia | 2 MB | 9 to 12 ms | good | does not load |
| MDN | 3 MB | 315 to 336 ms | good, loose adverts at the top | good, same place |
| GitHub | 8 MB | 29 ms | good | some parts missing |
| BBC News | 11 to 19 MB | 25 to 47 ms | good, but bare text with scripts off | good, same place |
| YouTube | 30 MB | 50 to 55 ms | good at the top, most pictures missing | does not load |

- Loading an archive took 0.2 to 2.3 s. Compressed, they are a third to a fifth of the size.
- **An archive always loses** the place in the page, typed text and drawings (canvas).
- **Scripts run again**, as the site itself, so they can read and change its storage. A page that builds itself from an answer of its server ends up empty. With scripts off it stays, but the BBC loses its styles.

**Recommendation:** leave WebKit's cache as it is and use it for waking tabs, where it already helps without any work. Do not promise offline pages from it: it is small, throws pages away at any time, and `no-store` sites are missing. If saved pages are wanted later, make web archives when the user asks, open them in a private store, and keep the picture for sites that do not survive it.

### Decisions

- **Go: one `WKWebsiteDataStore` per profile.**
- **One `WKWebExtensionController` per open profile**, tied to its store. Load a profile's extensions when its first window opens, one profile after the other, because of the memory for compiling.
- **One spare, for the active profile only.** Without one, the first page of another profile takes about 0.1 s.
- **Save session cookies ourselves**, encrypted, because they are logins.
- **Give each profile its own WebCrypto master key.**
- **Deleting a profile:** hide it, close its pages, unload its extensions, empty the store, then try to remove it until that works. Delete the extension folder ourselves. At every start, before the first web view, finish what is left and delete old copies of page files (`FileSystemWritableStream*`).

### Not tested

- Two real accounts on one site, and Proton Pass signed in to two profiles.
- A power cut, a nearly full disk, a Mac without any network, and macOS older than 27.
- How uBOL's repeated compiling can be avoided. This should be looked at before extensions are built in.
