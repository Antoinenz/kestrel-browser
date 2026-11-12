# 08 - Prior art and reusable code

> **Licensing caution.** Licence notes below are from memory and have **not** been checked against the repositories. Before copying any code, read the repo's actual LICENSE file and confirm compatibility with how this project will be distributed. GPL/AGPL code cannot be mixed into a differently-licensed closed or permissive project. Ideas and algorithms can be reimplemented freely; code cannot be copied without a compatible licence.

## Most relevant

| Project | Engine | Why it matters | Reuse notes |
| --- | --- | --- | --- |
| **Orion (Kagi)** | WebKit, macOS | Closest existing product; WebKit + extension support + projects/workspaces | Closed source; study behaviour, not code. Also the cautionary tale on UI polish |
| **Safari / WebKit** | WebKit | Reference for `WKWebView` behaviour and extension API semantics | WebKit source is open (BSD/LGPL mix). Read `WKWebExtension` sources for semantics. Safari itself is closed |
| **Chromium / Helium** | Blink | UX benchmark: tab strip behaviour, omnibox ranking, keyboard shortcuts | Chromium is BSD-3 but deeply tied to its own C++ infrastructure; port *ideas* (e.g. omnibox scoring, tab drag rules), not code |
| **GNOME Web (Epiphany)** | WebKitGTK | Another WebKit-based browser; useful to see how a WebKit app handles popups, downloads, permissions | GPL; different platform and toolkit. Reference only |
| **Min** | Chromium (Electron) | Small, clean browser code; good for omnibox/UX ideas | Apache-2.0 (verify); JS/Electron so ideas only |
| **Ladybird** | Own engine | Clean-room browser shell and chrome design | BSD-2 (verify); C++/Qt/AppKit mix, ideas only |
| **Brave / Firefox** | Blink / Gecko | Reference for content blocking rule design, privacy features | MPL-2.0 (verify). Filter-list tooling is the useful part |

## Specific components worth borrowing or studying

| Need | Where to look | Approach |
| --- | --- | --- |
| Omnibox ranking (history frecency, URL vs. search detection) | Chromium omnibox, Firefox "frecency", Min | Reimplement the scoring ideas; start simple (prefix match + recency/frequency) |
| URL vs. search-query detection | Chromium `url_fixer`, Firefox URI fixup | Reimplement behaviour with `URLComponents` and a public-suffix check |
| Public suffix list (for domain display, cookie scoping) | publicsuffix.org (MPL) | Data file usable under its licence; verify |
| Search suggestions | Search engine suggest endpoints (Google, DuckDuckGo, Kagi etc.) | Simple HTTP; check each provider's terms; make opt-in for privacy |
| Content-blocker rule conversion | AdGuard SafariConverterLib | Verify licence and maintenance status |
| Favicon fetching | Standard `<link rel=icon>` / `/favicon.ico` logic | Implement via JS evaluation or scheme handler |
| Tab strip drag/reorder/tear-off | Open-source AppKit tab-bar controls (search GitHub for AppKit tab-bar libraries); NSWindow tabbing is *not* a fit for a custom strip | Use as reference; likely custom |
| SQLite layer | GRDB.swift (MIT, verify) | Good fit for history/bookmarks |
| Sparkle (auto-update) | sparkle-project/Sparkle (MIT-like, verify) | Standard for non-App-Store Mac apps |

## What *not* to expect to borrow

- Chromium UI code: wrong language, wrong toolkit, huge dependency web.
- Another browser's full chrome: assumptions about process/profile models will not match `WKWebView`.

## Suggested process

1. Pick the one or two highest-effort components (tab strip, omnibox).
2. For each, find 2-3 candidate implementations; check licence first.
3. Prefer small, permissively-licensed libraries (MIT/BSD/Apache) that can be vendored as Swift packages.
4. Record every borrowed piece with source URL, commit, and licence in a `THIRD_PARTY.md` when code exists.
