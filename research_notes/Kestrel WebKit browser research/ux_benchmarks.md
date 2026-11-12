# UX Benchmarks and User Sentiment: UX Target for Kestrel (WebKit engine + Chromium-style UI on macOS)

Research note, 2026-11-12. **Network limitation:** in this session WebFetch could only reach github.com. The following hosts did not resolve, so their pages could not be read in full: helium.computer, techlore.tech, itsfoss.com, orionfeedback.org, blog.kagi.com, support.google.com. Except for the GitHub README, every finding below comes from search-result snippets and summaries, not from reading the pages. Those claims are reliable enough to work from, but anything load-bearing should be checked against the original page. Unless marked as broadly reported, treat each item as an **anecdote**: one forum post or one reviewer.

## 1. Helium browser (imputnet/helium): what it is, license, UX defaults, praise

### Takeaway
Helium is a GPL-3.0 Chromium browser from the imput team. It began as a fork of ungoogled-chromium and is still in beta. Its pitch is "Chrome without the bloat": uBlock Origin built in, !bangs resolved locally, no Google services or telemetry, a compact UI, split view and vertical tabs. Praise centres on how minimal and quiet it is. The main criticism is that the minimalism leaves out features some reviewers expect.

### Cited Findings
- The README describes Helium as a "Private, fast, and honest web browser… built around privacy, consent, and comfort" and says it "originally branched off ungoogled-chromium" — [GitHub imputnet/helium](https://github.com/imputnet/helium)
- License: Helium's own code is GPL-3.0. Imported code keeps its original license, for example BSD-3-Clause for code from ungoogled-chromium — [GitHub imputnet/helium](https://github.com/imputnet/helium)
- Helium ships "a Helium-specific fork of uBlock Origin that includes our filters, defaults, and CNAME uncloaking". Helium's own web services handle !bangs, the extension proxy and filter lists. A first-run setup screen appears at `helium://setup` — [GitHub imputnet/helium](https://github.com/imputnet/helium)
- Helium runs on macOS, Linux and Windows, with automatic updates on macOS and Windows. The README warns "Helium is in beta, so unexpected issues may occur" — [GitHub imputnet/helium](https://github.com/imputnet/helium)
- Compared with ungoogled-chromium, Helium adds preinstalled uBlock Origin, "a polished interface with vertical tabs and split view", the extension proxy and anti-fingerprinting noise. The article frames it this way: "Ungoogled-chromium is the clean base, Helium is the ready-to-use product" — [pasqualepillitteri.it](https://pasqualepillitteri.it/en/news/14572/helium-browser-chromium-without-google)
- Listed features include native !bangs, split view and a built-in ad blocker — [Gigazine](https://gigazine.net/gsc_news/en/20250927-helium-ad-blocking). Another write-up lists "opinionated privacy presets, uBlock Origin, a compact UI, split-view browsing and native 'bangs' that resolve locally" — [news.lavx.hu](https://news.lavx.hu/article/helium-browser-enters-beta-privacy-first-chromium-fork-challenges-big-tech-with-ublock-origin-and-zero-telemetry)
- Helium claims to make no web requests on first launch, and reviewers confirmed this — [Unsubbed](https://unsubbed.pages.dev/tools/helium/)
- Reviewer sentiment, one reviewer (anecdote): Techlore calls Helium "a truly minimal privacy-focused Chromium browser" for people who want "maximum web content and minimal interface". The reviewer says that is not them and finds some features missing — [Techlore](https://techlore.tech/helium-browser-review-a-truly-minimal-privacy-focused-chromium-browser/)
- Framing that recurs in the press: Helium is "the browser Brave was meant to be" and "a Chrome browser with no bloat" — [It's FOSS](https://itsfoss.com/helium-browser/); [Neowin](https://www.neowin.net/amp/helium-a-chrome-browser-with-no-bloat/)
- PrivacyTools listed release 0.14.2 at the time it was captured — [privacytools.io](https://privacytools.io/app/helium)

### Inferences
- What the user probably loves about Helium is that it feels exactly like Chrome (same shortcuts, tab strip and omnibox), minus the nagging: no sign-in prompts, no Google promotions, no cookie or ad clutter. Kestrel should therefore copy Chrome's UI faithfully and strip out prompts, rather than invent new UI.
- For Kestrel, the defaults to match are: content blocking on from first run, !bangs in the address bar, no account or sign-in prompt anywhere, no network calls on first launch, compact chrome, and split view as an optional extra.

### Gaps
- I could not reach the "no sign-in prompts" wording on helium.computer. I also found no substantive Reddit or HN user threads about desktop Helium; the only HN hit was a Show HN for Helium on Android. Praise from real users is therefore under-sourced, and the only evidence is press reviews.
- I could not confirm Helium's exact current version or whether it is still in beta as of November 2026.

## 2. Orion (Kagi): bug categories, "Projects"/profiles, praise

### Takeaway
Orion became 1.0 on macOS in November 2025. Its headline organising feature is **Profiles as Apps**: isolated profiles, each running as a separate Dock app. Complaints about stability and UI glitches are long-running and widely reported. They include URL-bar text sitting off-centre, doubled text in the location bar, blurry tab text, glitches when switching tabs, freezes and broken web apps. Kagi keeps shipping fixes.

### Cited Findings
- **Profiles as Apps** shipped with Orion 1.0 for macOS in late November 2025. Each profile has its own settings, passwords, extensions, bookmarks, history and session data, and appears as a separate app in the Dock. If one profile crashes, the others keep running. Profiles are managed from the File menu — [Kagi Help: Profiles](https://help.kagi.com:443/orion/features/profiles.html); [Kagi blog, Orion 1.0](https://blog.kagi.com/orion)
- Coverage of the 1.0 launch: [9to5Mac](https://9to5mac.com/2025/11/26/new-mac-browser-orion-is-inspired-by-apple-with-speed-privacy-and-webkit/); [MacRumors](https://www.macrumors.com/2025/11/27/kagi-orion-webkit-based-privacy-browser-mac/); [AlternativeTo](https://alternativeto.net/news/2025/11/orion-1-0-launches-for-macos-with-privacy-first-design-and-webkit-engine)
- An August 2026 Orion update mentions "containers" along with macOS improvements and fixes for WebKit site crashes — [PiunikaWeb](https://piunikaweb.com/2026/08/20/orion-update-macos-improvements-containers/)
- **UI glitch reports.** These are bug reports on Kagi's own tracker, each one a specific instance:
  - "URL bar text misaligned": the text sits too high or too low, and it reproduces 100% of the time when Orion opens (macOS Tahoe 26.1 beta, Orion 0.99.136.3-rc) — [orionfeedback #12135](https://orionfeedback.org/d/12135-url-bar-text-misaligned)
  - Duplicate text in the URL bar on a fresh launch — [orionfeedback #343](https://orionfeedback.org/d/343-duplicate-text-in-url-bar-on-fresh-launch-of-orion/20)
  - "Tab text is blurry/fuzzy consistently on all but the original tab" — [orionfeedback #385](https://orionfeedback.org/d/385-tab-text-is-blurryfuzzy-consistently-on-all-but-the-original-tab)
  - "Orion UI font rendering is thin and hard to read on macOS" — [orionfeedback #11855](https://orionfeedback.org/d/11855-orion-ui-font-rendering-is-thin-and-hard-to-read-on-macos)
  - Requests for smoother tab-view animation, and start-page animation problems — [orionfeedback #2216](https://orionfeedback.org/d/2216-make-tab-view-animation-smoother/5); [orionfeedback #2228](https://orionfeedback.org/d/2228-start-page-causing-issues-relating-to-animations)
  - Freezes when closing a tab, and kagi.com failing to open when Privacy Pass is enabled — [orionfeedback.org](https://orionfeedback.org/t/bugs?page=11); general "Bugs and stability" thread at [orionfeedback #12247](https://orionfeedback.org/d/12247-bugs-and-stability)
  - Extension bugs, for example the Tabliss extension (CRX/XPI) rendering ASCII art incorrectly — [orionfeedback extensions tag](https://orionfeedback.org/t/extensions?page=5)
- The Orion 1.0.7 release notes (May 18, 2026) list fixes for "location bar double text glitch", "visual glitch with liquid-glass ui when switching tabs" and broken web apps from recent releases. This is the vendor admitting to the same class of bug the user described — [Orion release notes](https://orionbrowser.com/updates/orion-release-notes)
- Sentiment that recurs (broadly reported across forums, but posters are self-selected):
  - A MacRumors user: "public beta for well over one and a half years… with all the bugs and imperfections" — [MacRumors](https://forums.macrumors.com/threads/will-orion-browser-stay-beta-forever.2415156)
  - A Privacy Guides commenter called Orion "unrecommendable with the constant onslaught of bugs that go unfixed" — [Privacy Guides](https://discuss.privacyguides.net/t/orion-browser-for-macos-and-ios/14468?page=2)
  - An r/browsers thread: "Orion is almost perfect but needs some stability". A Kagi staff member replied that the team is working on stability — [r/browsers mirror](https://redlib.hyperreal.coffee/r/browsers/comments/1k16xqa/orion_is_almost_perfect_but_needs_some_stability)
- Counterpoints:
  - An App Store reviewer says Orion "had several bugs and crashed fairly frequently, today it's so much smoother" — [App Store](https://apps.apple.com/us/app/kagi/id1484498200)
  - A Tildes user: "usually fine… for the few websites that don't work right, I just fire up another browser" — [Tildes](https://tildes.net/~tech/1way)
- One search summary reported that Kagi is ending Orion development for Linux and Windows and open-sourcing those versions, to focus on macOS and iOS. I **could not verify this**, and it conflicts with another summary saying a Windows version was planned for late 2026 — [search summary; unverified]

### Inferences
- The user's complaint about off-centre text matches a documented, recurring Orion bug class: misaligned or doubled location-bar text, and blurry or thin UI text. Kestrel's acceptance criteria should include pixel-exact vertical centring of the omnibox and tab-title text, at every window state and on first launch. Retina text must stay crisp after tab switches. No duplicate or ghost text may appear on launch.
- The user's "Projects" concept in Orion most likely refers to **Profiles as Apps**, or the newer "containers". I found no Orion feature officially named "Projects", so the user should confirm what they meant. Kestrel could offer a lighter Chromium-style version: switchable profiles or workspaces with isolated storage, without forcing separate Dock apps.
- A lesson from Orion's reputation: years in beta with visible UI glitches erodes trust more than missing features do. Kestrel should put chrome polish ahead of feature count.

### Gaps
- orionfeedback.org could not be fetched, so there are no vote counts or category tallies showing which bug types dominate. Bug-frequency ranking is not available.
- I could not verify whether Orion has a separate "Projects" or "workspaces" feature, or the claim about Linux and Windows being discontinued.

## 3. Safari on macOS: what frustrates users

### Takeaway
The most widely reported Safari frustrations are tabs going blank or force-reloading when you switch back to them, a recurring problem through 2025–26; sluggish and buggy compact-tab and address-bar behaviour (especially in Safari 15 and Safari 26); and profiles that are half-baked, with lost tabs and broken password managers. I found no source that addresses the new-tab animation delay directly; the closest are complaints about keystroke loss and lag right after Cmd+T.

### Cited Findings
- **Blank or reloading tabs** (broadly reported: many Apple Community and MacRumors threads, 2018–2026):
  - "Safari tabs going blank, can't refresh" — [Apple Community 255950607](https://discussions.apple.com/thread/255950607)
  - Invisible tabs and forced reloads in Safari 18.4 / macOS 15.4 — [Apple Community 256031535](https://discussions-jp-prz.apple.com/en/thread/256031535?page=2)
  - A sleeping-tab bug on macOS 15.7.3: tabs come back fully blank after going to sleep, with "WebGL: context lost". Turning off GPU features helped — [Mac Power Users](https://talk.macpowerusers.com/t/safari-tab-sleep-bug-macos-15-7-3/44205)
  - Older reports of the same behaviour — [MacRumors 2018](https://forums.macrumors.com/threads/safari-tab-switching-causing-blank-windows.2139392/); [Apple Community 2020](https://discussions.apple.com/thread/251951554)
  - Tabs restore as blank pages after a relaunch — [Apple Community 256078786](https://discussions-jp-prz.apple.com/thread/256078786)
  - The workaround users report most is switching the tab layout from Separate to Compact, but it does not last across updates. No official Apple fix appears in these threads — [Apple Community 255950607](https://discussions.apple.com/thread/255950607)
- **Compact tab bar and address bar:**
  - Safari 15's merged tab/address design drew wide criticism — [opus.ing, "Safari 15's Tabs Really Do Suck"](https://opus.ing/posts/its-true-safari-15-tabs-really-do-suck)
  - In Safari 15 compact mode, the new tab "eats the first character" typed after Cmd+T — [MacRumors](https://forums.macrumors.com/threads/safari-new-tab-eating-the-first-character.2325362)
  - Safari 26 on Sequoia: compact tabs "totally broken. Can't click into the address bar, can't close tabs", and "typing into the address bar feels laggy, suggestions pop up with a little delay" — [MacRumors](https://forums.macrumors.com/threads/safari-26-compact-view-problems-in-sequoia.2465952); see also [MacRumors "Safari feel more fragile"](https://forums.macrumors.com/threads/does-safari-feel-more-fragile-for-lack-of-a-better-word-to-anyone-else.2466211)
  - Apple restored the compact tab bar option after user complaints (reported February 2026) — [Technobezz](https://www.technobezz.com/news/apple-restores-compact-tab-bar-in-safari-after-user-complaints)
  - A split second of blurry text when switching tabs — [MacRumors](https://forums.macrumors.com/threads/split-second-of-blurry-text-when-tab-switching-in-safari.2426631)
- **Profiles (Safari 17+):**
  - Only the default profile's tabs survived closing the window; tabs in other profiles were lost. This user moved to Arc (anecdote) — [MacRumors "Safari profiles completely broken"](https://spy.macrumors.com/threads/safari-profiles-completely-broken.2403627)
  - Long-running 1Password breakage in secondary Safari profiles. 1Password staff acknowledged "a few different known issues", and one user cancelled their subscription over it — [1Password Community](https://1password.community/discussion/142660/issues-with-1password-with-profiles-in-safari)
  - Extensions must be enabled per profile; this was reported as a pain point in the same thread — [1Password Community](https://www.1password.community/1password-at-home-31/issues-with-1password-with-profiles-in-safari-6598)

### Inferences
- **Requirement:** never discard a background tab's rendered content just because it is backgrounded. If memory pressure forces a discard, show the last snapshot until the reload finishes, never a white page. Restore the session reliably for every profile.
- **Requirement:** Cmd+T must open a focused, empty omnibox with no transition animation, and must capture the very first keystroke. Typing must never be lost or lag while the new tab appears.
- **Requirement:** use Chromium's layout: a separate tab strip above a full-width toolbar with the omnibox on the left, not Safari's compact merged bar. Profiles should work like Chrome's: a per-window profile with a visible avatar, independent sessions, and extensions and password managers that work in every profile.
- The user's dislike of Safari's menu bar is not specifically documented in the sources above. Chrome's macOS menu structure (File/Edit/View/History/Bookmarks/Profiles/Tab/Window/Help) is the reference to copy.

### Gaps
- I found no cited discussion specifically about the delay of Safari's new-tab or tab-overview animation on macOS, or about complaints over Safari's menu bar.
- Apple has not published an explanation of when Safari discards tabs.

## 4. Other alternative browsers: Arc, SigmaOS, Zen, DuckDuckGo

### Takeaway
Arc's lesson is the "novelty tax": radical UI won devoted power users but did not reach the mainstream, and then the company abandoned it. That supports Kestrel's approach of familiar Chromium UI on a better engine. SigmaOS, a WebKit browser with workspaces, looks stalled. Zen is the Firefox-based home for Arc refugees. DuckDuckGo competes on privacy defaults.

### Cited Findings
- Browser Company CEO Josh Miller said they should have stopped Arc "a year earlier", citing a "novelty tax". Reported usage figures: only 5.52% of daily users regularly used multiple Spaces and 4.17% used Live Folders. These numbers are second-hand. The company said "for many average users, there are too many new features to learn" — [Gigazine summary of the letter to Arc members](https://gigazine.net/gsc_news/en/20250608-letter-to-arc-members); [TidBITS](https://tidbits.com/2025/06/20/dia-browser-debuts-with-contextual-ai-chat-but-arc-users-feel-left-behind/)
- Arc moved to maintenance-only. An October 2026 report says Atlassian (Arc's owner) is pushing Arc users toward Dia with the line "Everything you love about Arc is now in Dia", which the outlet disputes — [PiunikaWeb](https://piunikaweb.com/2026/10/13/arc-might-soon-be-abandoned-as-atlassian-pushes-users-towards-dia/)
- Power users felt betrayed by the pivot to Dia — [DEV Community review](https://dev.to/sidtalesara/arc-browser-is-dead-and-dia-isnt-the-answer-a-deeply-frustrated-honest-review-21e8); [BetaNews](https://betanews.com/article/arc-browser-dead)
- SigmaOS is Mac-only, uses WebKit, and has vertical, workspace-style tabs that some people treat as a to-do list — [TechCrunch](https://techcrunch.com/?p=3026701). AlternativeTo shows a "Discontinued" alert and a user calls it "abandonware", but I could not confirm its status — [AlternativeTo](https://alternativeto.net/software/sigmaos/about)
- Zen is Firefox-based and praised for fast iteration and a stable beta. It draws former Arc users. In one Speedometer 3.0 run it scored 31.6, versus Safari 37.6 and Chrome 37.7 — [Jitbit benchmark](https://www.jitbit.com/alexblog/zen-review-benchmark/); [Product Hunt](https://www.producthunt.com/products/zen-browser/reviews)
- DuckDuckGo's Mac browser is praised for privacy that works out of the box, with tracker and ad blocking. I found no substantive complaints — [Yahoo Tech roundup](https://tech.yahoo.com/computing/articles/browser-wars-heat-hottest-alternatives-183852323.html)

### Inferences
- Arc's numbers (about 5% using Spaces) suggest workspace and project features matter to a minority. They should be optional and stay out of the way, not the default UI.
- Several WebKit alternatives (SigmaOS, Orion) are known for stalled development or long betas. Credibility for Kestrel depends on finish and stability more than on novelty.

### Gaps
- No reliable data on user counts or retention for Zen, SigmaOS or DuckDuckGo. I could not verify SigmaOS's status as of November 2026.

## 5. Chromium UX conventions to replicate on macOS

### Takeaway
Users of Chromium-style browsers expect a specific muscle-memory contract: Chrome's keyboard map, a tab strip whose tabs shrink to fit, a deliberately delayed resize when closing tabs, pinned tabs, and drag and tear-off; plus an omnibox with inline autocomplete, tab-to-search, Shift+Delete removal and switch-to-tab. Kestrel should match these exactly.

### Cited Findings
- **Delayed tab resize on close.** Chrome keeps tab widths fixed after a close so that the next close button lands under the cursor. Tabs re-layout only once the mouse leaves the tab strip. Mozilla developers described this as a Chrome feature and adopted it because "if tabs grew while closing several with the X, the position of the X also would move away from the cursor" — [Mozilla Bug 649654](https://bugzilla.mozilla.org/show_bug.cgi?id=649654); [Mozilla Bug 465086](https://bugzilla.mozilla.org/show_bug.cgi?id=465086). In Opera (Chromium-based) the resize "is supposed to be delayed until you mouse out of the tab bar" — [Opera forums](https://forums.opera.com/post/270723)
- An early Chromium code review covered closing the right-most tab: the other tabs grow so that another close button lands under the cursor — [Chromium code review 196137](https://codereview.chromium.org/196137)
- **Tab to search.** Typing a known site's domain and pressing Tab turns the omnibox into that site's search box. Chrome briefly changed keyword activation from Space to Tab in February 2021 and rolled it back after complaints — [Chromium: Tab to Search](https://www.chromium.org/tab-to-search/); [PiunikaWeb](https://piunikaweb.com/2021/02/18/google-chrome-rolls-back-change-to-tab-to-search-following-feedback/); site-search design — [Chromium site_search_explainer](https://chromium.googlesource.com/chromium/src.git/+show/fafff21/docs/site_search_explainer.md)
- **Omnibox design principles** (inline autocomplete, the suggestion model) — [Chromium UX: Omnibox](https://chromium.org/user-experience/omnibox)
- **Shift+Delete** (Shift+Fn+Delete on Mac laptops) removes a highlighted history suggestion. It cannot remove search-provider or bookmark suggestions — [MakeTechEasier](https://maketecheasier.com/delete-url-from-chrome-omnibox/); [gHacks](https://www.ghacks.net/?p=162132)
- **Searching open tabs.** The `@tabs` keyword searches open tabs and offers "Switch to this tab". Chrome also shows inline switch-to-tab suggestions — [chrome-tips](https://chrome-tips.pages.dev/articles/chrome-address-bar-shortcuts-you-should-know)
- The canonical shortcut list is Google's help page — [Chrome keyboard shortcuts](https://support.google.com/chrome/answer/157179?hl=en&co=GENIE.Platform%3DDesktop). It could not be fetched in this session, so see the verification list below.

### Inferences
**Mac shortcuts to verify against Google's help page.** These are Chrome's standard Mac shortcuts from background knowledge, not fetched this session.
- **Tabs and windows:**
  - Cmd+T new tab; Cmd+N new window; Cmd+Shift+N incognito window; Cmd+W close tab; Cmd+Shift+W close window
  - Cmd+Shift+T reopen the last closed tab or window (a stack)
  - Cmd+1…8 jump to that tab; Cmd+9 jump to the last tab
  - Cmd+Opt+Right/Left and Ctrl+Tab / Ctrl+Shift+Tab next and previous tab; Cmd+Shift+] and Cmd+Shift+[ also next and previous tab
  - Cmd+M minimise; Cmd+H hide; Cmd+Q quit (Chrome optionally warns before quitting)
- **Navigation:**
  - Cmd+[ / Cmd+] or Cmd+Left/Right back and forward
  - Cmd+R reload; Cmd+Shift+R hard reload
  - Cmd+L focus the address bar; Cmd+Opt+F search from the address bar
  - Cmd+Shift+H home page
  - Cmd+Y history; Cmd+Shift+J downloads
  - Cmd+Opt+B bookmark manager; Cmd+D bookmark the page; Cmd+Shift+B show or hide the bookmarks bar
  - Cmd+, settings
- **Page:**
  - Cmd+F find; Cmd+G / Cmd+Shift+G next and previous match
  - Cmd+= / Cmd+- / Cmd+0 zoom in, out and reset
  - Cmd+P print; Cmd+S save; Cmd+Opt+U view source; Cmd+Opt+I developer tools
  - Cmd+Ctrl+F full screen
- **Address bar:**
  - Type text then Cmd+Enter: open the result in a new background tab
  - Opt+Enter: open the result in a new foreground tab
  - Ctrl+Enter: add www. and .com
  - Down arrow then Shift+Fn+Delete: remove a suggestion
- **Mouse:**
  - Cmd+click a link: open in a background tab; Cmd+Shift+click: open in a foreground tab; Shift+click: open in a new window
  - Middle-click a tab to close it
  - Drag a tab out of the strip to tear it off into a new window
- **Tab-strip behaviours to replicate** (Chrome behaviour, background knowledge):
  - Tabs shrink evenly to a minimum width, then the strip scrolls or overflows.
  - Close buttons hide on very narrow inactive tabs.
  - The delayed resize on close, cited above.
  - Pinned tabs show only a favicon, sit at the far left and survive restart.
  - A tab opened from a link goes immediately to the right of its opener, after earlier tabs from the same opener. Closing that child returns focus to the opener.
  - Tear-off and re-dock with live preview.
  - Tab groups with colour and name, collapsible.
  - A tab hover card shows the title, domain and memory use.
  - Audio indicator and mute on the tab.
  - Double-clicking the empty tab strip zooms the window, following macOS convention.
- **Omnibox behaviours to replicate:**
  - Inline autocomplete of the top history or typed-URL match, with the completion selected so the next keystroke replaces it.
  - The first suggestion is the default action on Enter.
  - Keyword and site search triggered by Tab or Space.
  - !bangs, as in Helium.
  - Switch-to-tab suggestions.
  - Shift+Delete removal.
  - Escape restores the URL, and Escape again clears focus.
  - URL elision, showing just the domain while the field is unfocused, as an option.
  - Paste-and-go in the context menu.
  - The suggestion dropdown must appear within one frame of each keystroke. This is the opposite of the Safari 26 lag reports.

### Gaps
- I could not fetch the authoritative Chrome shortcuts page or chromium.org's tab-strip design docs. The shortcut list and the placement rules for new tabs need checking against those pages before they become a spec.

## 6. Performance perception: latency thresholds

### Takeaway
Under the RAIL model (Paul Irish and Paul Lewis, Google, 2015), a response to input should come within 100 ms, each animation frame within about 16 ms (60 fps), idle work should run in chunks of 50 ms or less, and a page should be interactive within 5 s. That gives Kestrel concrete budgets. Browser chrome should beat the 100 ms ceiling: aim for well under 50 ms, and render the next frame for things like Cmd+T and typing in the omnibox.

### Cited Findings
- Response: complete user-initiated actions within 100 ms, or show acknowledgement such as a progress indicator within 100 ms — [MDN: RAIL](https://developer.mozilla.org/en-US/docs/Glossary/RAIL); [web.dev RAIL](https://web.dev/rail?hl=pl)
- Animation: produce each frame within about 16 ms (60 fps), from JavaScript through to paint — [DEV Community: RAIL](https://dev.to/marcradziwill/web-performance-rail-model-1f25)
- Idle: run work in chunks of 50 ms or less. Load: interactive content within 5 s — [MDN: RAIL](https://developer.mozilla.org/en-US/docs/Glossary/RAIL)
- RAIL (Irish and Lewis, 2015) builds on Nielsen's response-time limits and adds a 0–16 ms band for animation — [the-next-web-research-lab](https://the-next-web-research-lab.github.io/en/fe-dev/optimization/rail.html)
- One secondary source gives a 10 ms animation target, which conflicts with the standard 16 ms. I treat it as an outlier — [search summary]

### Inferences
- Suggested UX targets for Kestrel. These are derived from RAIL and are not measured benchmarks:
  - Cmd+T: blank tab with omnibox focused, painted in 1 frame (under 16 ms) and well under 100 ms. No animation, or a fade of 100 ms or less that never blocks input.
  - Tab switch: the cached page appears in the next frame, never blank.
  - Omnibox: keystroke to suggestion update within 1–2 frames.
  - Window open and cold launch: under 1 s on Apple silicon.
  - Animations: 120 Hz on ProMotion displays. Respect "Reduce Motion".
- Display refresh is 120 Hz on ProMotion Macs, so the effective frame budget there is about 8 ms. This is not stated in the sources above; it follows from the display rate.

### Gaps
- I did not find primary research on how users perceive browser-chrome latency specifically, as opposed to web content, or on new-tab latency for Safari compared with Chrome. Nielsen's original 0.1 s / 1 s / 10 s limits were not fetched directly.
