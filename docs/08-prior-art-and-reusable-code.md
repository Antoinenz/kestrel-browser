# 08 - Prior art and reusable code

> **Licensing caution.** Licences below were checked in the research (see [11](11-research-findings.md)), but re-read each repo's LICENSE before copying. GPL code cannot be mixed into a permissive or closed project. Ideas can be reimplemented freely. Licence choice for Kestrel itself is an open decision (doc 12). Not legal advice.

## Most relevant

| Project | Engine | Licence | Why it matters | Reuse notes |
| --- | --- | --- | --- | --- |
| **DuckDuckGo apple-browsers** (repo moved from `duckduckgo/macos-browser`) | WKWebView, AppKit | **Apache-2.0**; DuckDuckGo names, logos and the proprietary Duck Sans font are excluded and must be removed | Already ships a ~75-file WKWebExtension host, `TabSuspensionService`, snapshot renderer, `UnloadedTab` | **Primary reuse source**: vendor `SharedPackages/WebExtensions`, Navigation, Suggestions scoring, `TabLazyLoader`, `FindInPage`, `TabDragAndDropManager` after cutting pixel/config imports. Keep headers, mark modifications. Do not fork the whole app (doc 12) |
| **Orion (Kagi)** | WebKit, macOS | Closed | Closest existing product | Study behaviour, not code. Cautionary tale on UI polish |
| **Safari / WebKit** | WebKit | BSD/LGPL mix | Reference for `WKWebView` and `WKWebExtension` semantics | Read the sources (this research was read from `main`) |
| **Chromium / Helium** | Blink | BSD-3 (Chromium); Helium GPL-3.0 | UX benchmark: tab strip, omnibox, shortcuts | Port ideas, not code |
| **Ora** | WebKit, SwiftUI | **GPL-3.0** | Native macOS WebKit browser | Read-only reference unless Kestrel is GPL-3.0 |
| **MacPin** | WebKit | **GPL-3.0** | Site-specific browser container | Read-only reference |
| **Firefox iOS / Brave iOS** | WKWebView | **MPL-2.0** | `TabSessionStore` (interaction state persistence), content-blocking design | File-level copyleft: keep MPL files in a separate directory with headers |
| **Ladybird** | Own engine | BSD-2 | Omnibox notes only. **Removed its AppKit UI on 2026-09-29** (now Qt); old `UI/AppKit` survives only in git history and drives its own engine | Ideas only |
| **Min** | Electron | Apache-2.0 (not re-verified) | Omnibox/UX ideas | Ideas only |
| **GNOME Web** | WebKitGTK | GPL | Popup/download/permission handling | Reference only |

## Specific components worth borrowing or studying

| Need | Where to look | Approach |
| --- | --- | --- |
| Omnibox ranking (history frecency, URL vs. search detection) | Chromium omnibox, Firefox "frecency", Min | Reimplement the scoring ideas; start simple (prefix match + recency/frequency) |
| URL vs. search-query detection | Chromium `url_fixer`, Firefox URI fixup | Reimplement behaviour with `URLComponents` and a public-suffix check |
| Public suffix list (for domain display, cookie scoping) | swift-psl (MIT); publicsuffix.org data (MPL) | Use the package |
| Search suggestions | Search engine suggest endpoints (Google, DuckDuckGo, Kagi etc.) | Simple HTTP; check each provider's terms; make opt-in for privacy |
| Content-blocker rule conversion (fallback only; uBOL is primary) | AdGuard SafariConverterLib is **GPL-3.0**: keep out of the binary until the licence is decided. Permissive: Brave adblock-rust (MPL-2.0), TrackerRadarKit (Apache-2.0 code; data CC BY-NC-SA) | Not needed unless uBOL fails |
| Favicon fetching | Standard `<link rel=icon>` / `/favicon.ico` logic | Implement via JS evaluation or scheme handler |
| Tab strip drag/reorder/tear-off | No maintained, suitably licensed AppKit Chrome-style tab library was found; DuckDuckGo's 3k-line `TabBarViewController` is too coupled to copy; NSWindow tabbing is not a fit | Re-implement with an `NSCollectionView` strip |
| SQLite layer | GRDB.swift (MIT) | Good fit for history/bookmarks |
| Sparkle (auto-update) | sparkle-project/Sparkle (MIT-style; ship its full multi-notice LICENSE) | Use **>= 2.6.2** (earlier versions had a signature-check bypass) |

## What *not* to expect to borrow

- Chromium UI code: wrong language, wrong toolkit, huge dependency web.
- Another browser's full chrome: assumptions about process/profile models will not match `WKWebView`.

## Suggested process

1. Pick the one or two highest-effort components (tab strip, omnibox).
2. For each, find 2-3 candidate implementations; check licence first.
3. Prefer small, permissively-licensed libraries (MIT/BSD/Apache) that can be vendored as Swift packages.
4. Record every borrowed piece with source URL, commit, and licence in a `THIRD_PARTY.md` when code exists.
