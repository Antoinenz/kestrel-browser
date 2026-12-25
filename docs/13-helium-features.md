# 13 - Helium as the model

[Helium](https://helium.computer) is the main reference for how Kestrel looks and behaves (owner, 2026-12-25: "copy a LOT", "love almost all of the features", plus "a few of my own"). This lists what Helium has and what Kestrel does with it. Read from its site and the patches in [imputnet/helium](https://github.com/imputnet/helium) on 2026-12-25.

**What can be reused.** Helium is GPL-3.0, like Kestrel, so its code, sizes and wording may be borrowed with credit. In practice it is a set of patches to Chromium's C++ interface, so behaviour and measurements carry over and code mostly does not. Its name, logo and the assets in `helium-nonfree-assets` are not ours to use. `helium-services` is AGPL-3.0.

**When:** 1 = daily-driver shell, 2 = extensions and polish, 3 = later ([roadmap](06-scope-and-roadmap.md)).

## Layout and look

| Helium | Kestrel | When |
| --- | --- | --- |
| **Classic**: tab strip above the toolbar | The first layout | 1 |
| **Compact**: tabs inside the toolbar, one row in total | Same | 1, after Classic |
| **Dynamic**: like Classic, but the tab strip is gone while there is one tab | Same | 1, after Classic |
| **Vertical**: tabs at the side, left or right, can be collapsed, can open on hover | Same | 3 |
| **Frameless mode**: the interface hides and slides in at the edges; toolbar or sidebar can be pinned | Same. Must never delay focusing the address bar | 3 |
| Small, even spacing: 28 pt address bar, 3 pt base padding, with a "Spacious" option of 32 and 4 | Start from these sizes | 1 |
| Centred address bar, short address (site name only), load progress bar, each optional | Same | 2 |
| Choose which buttons the toolbar shows | Same | 2 |
| Empty new tab page | Already so: native and empty ([02](02-instant-new-tab.md)) | 1 |
| Colour themes | Follow the system first | 3 |

## Tabs

| Helium | Kestrel | When |
| --- | --- | --- |
| Ctrl+Tab in most-recently-used order, optional | Same | 1 |
| Open new tabs next to the current one, optional | Same | 1 |
| Hibernate a tab, or all others, from its menu | "Sleep Tab" and "Sleep Other Tabs", with our snapshots on return ([03](03-tab-sleep-and-snapshots.md)) | 1 |
| Restored tabs load only when opened | Same; they start as sleeping tabs | 1 |
| Copy URL from the tab menu and with a shortcut; close tabs to the left; mute | Same | 1 |
| Pinned tabs that are the same in every window, survive closing, and remember their home address; links to other sites open outside the pin | Same | 2 |
| Tab groups | Already an idea | 3 |
| Split view | Stays deferred, because tear-off covers it for the owner | not planned |

## Address bar and search

| Helium | Kestrel | When |
| --- | --- | --- |
| 13,000+ `!bangs` resolved on the device, so `!w kestrel` goes straight to Wikipedia | Same, in the Rust core. Use [Kagi's open list](https://github.com/kagisearch/bangs) (MIT). A bang we do not know goes to DuckDuckGo, which knows its own | 1 |
| Few, clean suggestions; history, bookmarks and search suggestions can each be turned off | Same | 1 |
| Search suggestions off in private windows | Same | 1 |

## Privacy

| Helium | Kestrel | When |
| --- | --- | --- |
| No requests at first launch, no telemetry, nothing without consent | Same, as a rule for every feature | 1 |
| uBlock Origin built in with its own filters | uBlock Origin Lite. The full version cannot run on WebKit ([05](05-extensions-and-blocking.md)). Whether it can be included or is offered at first launch is a licensing and packaging question | 2 |
| Third-party cookies blocked | WebKit already does this; check what `WKWebView` does by default | 1 |
| Global Privacy Control | Test whether it can be sent from `WKWebView` | 2 |
| Noise against fingerprinting | WebKit has its own protections. Adding noise from page scripts is weak and detectable, so not planned | not planned |
| Clear data on exit | Same, per profile | 2 |
| Containers: separate logins per tab | Profiles come first. A tab with its own data store is possible later | 3 |

## The rest

| Helium | Kestrel | When |
| --- | --- | --- |
| Custom keyboard shortcuts | Same. The new tab shortcut is a setting from the start | 2 |
| All Chrome extensions | Not possible on WebKit. Proton Pass and uBlock Origin Lite work ([Spike 1](spike-results.md)) | n/a |
| Import from other browsers, with a first-launch setup | Bookmarks and history from Safari, Chrome and Helium | 2 |
| No password manager | Same: Proton Pass | n/a |
| Automatic updates (Sparkle) | Needs a paid Apple account to be smooth ([12](12-implementation-plan.md), section 11) | 3 |
| Widevine on request | WebKit uses Apple's FairPlay instead; Spike 7 tests which services play | n/a |

## Kestrel's own

- WebKit: less memory and battery use, the reason for the project.
- A new tab that never loses a keystroke, even while the page is busy.
- Sleeping tabs that show their last picture at once.
- Pre-waking a tab on hover or Ctrl+Tab.
- Tabs sleep because memory is short, not because a timer ran out.
