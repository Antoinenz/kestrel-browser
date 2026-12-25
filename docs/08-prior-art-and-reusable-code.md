# 08 - Prior art and reusable code

> **Licensing caution.** Licences below were checked in the research (see [11](11-research-findings.md)), but re-read each repo's LICENSE before copying. Kestrel is GPL-3.0, so GPL-3.0, Apache-2.0, MPL-2.0, MIT and BSD code can all be included if their notices are kept. Ideas can be reimplemented freely. Not legal advice.

## Most relevant

| Project | Engine | Licence | Why it matters | Reuse notes |
| --- | --- | --- | --- | --- |
| **DuckDuckGo apple-browsers** (repo moved from `duckduckgo/macos-browser`) | WKWebView, AppKit | **Apache-2.0**; DuckDuckGo names, logos and the proprietary Duck Sans font are excluded and must be removed | Already ships a ~75-file WKWebExtension host, `TabSuspensionService`, snapshot renderer, `UnloadedTab` | **Primary reuse source**: vendor `SharedPackages/WebExtensions`, Navigation, Suggestions scoring, `TabLazyLoader`, `FindInPage`, `TabDragAndDropManager` after cutting pixel/config imports. Keep headers, mark modifications. Do not fork the whole app (doc 12) |
| **Orion (Kagi)** | WebKit, macOS | Closed | Closest existing product | Study behaviour, not code. Cautionary tale on UI polish |
| **Safari / WebKit** | WebKit | BSD/LGPL mix | Reference for `WKWebView` and `WKWebExtension` semantics | Read the sources (this research was read from `main`) |
| **Helium** | Blink | **GPL-3.0** (`helium-services` AGPL-3.0) | The model for the interface and features ([13](13-helium-features.md)) | Same licence, but the code is patches to Chromium's C++ interface: copy behaviour and sizes, not code. Do not use its name or logo |
| **Chromium** | Blink | BSD-3 | Tab strip, omnibox and shortcut conventions | Port ideas, not code |
| **Kagi bangs** | n/a | **MIT** | A maintained list of `!bangs` | Ship as data for the Rust core |
| **Ora** | WebKit, SwiftUI | **GPL-3.0** | Native macOS WebKit browser | Code can be borrowed: same licence as Kestrel |
| **MacPin** | WebKit | **GPL-3.0** | Site-specific browser container | Code can be borrowed: same licence as Kestrel |
| **Firefox iOS / Brave iOS** | WKWebView | **MPL-2.0** | `TabSessionStore` (interaction state persistence), content-blocking design | File-level copyleft: keep MPL files in a separate directory with headers |
| **Ladybird** | Own engine | BSD-2 | Omnibox notes only. **Removed its AppKit UI on 2026-09-29** (now Qt); old `UI/AppKit` survives only in git history and drives its own engine | Ideas only |
| **Min** | Electron | Apache-2.0 (not re-verified) | Omnibox/UX ideas | Ideas only |
| **GNOME Web** | WebKitGTK | GPL | Popup/download/permission handling | Reference only |

## Specific components worth borrowing or studying

| Need | Where to look | Approach |
| --- | --- | --- |
| Omnibox ranking (history frecency, URL vs. search detection) | Chromium omnibox, Firefox "frecency", Min | Reimplement the scoring ideas; start simple (prefix match + recency/frequency) |
| URL vs. search-query detection | Chromium `url_fixer`, Firefox URI fixup | Reimplement behaviour with `URLComponents` and a public-suffix check |
| Public suffix list (for domain display, cookie scoping) | publicsuffix.org data (MPL) through a Rust crate | In the core; check the crate's licence when adding it |
| Search suggestions | Search engine suggest endpoints (Google, DuckDuckGo, Kagi etc.) | Simple HTTP; check each provider's terms. DuckDuckGo's `duckduckgo.com/ac/?q=...&type=list` answered in about 0.3 s from Auckland on 2026-12-25 and also completes `!bangs`, so local results must not wait for it. On in normal windows, off in private ones, with a setting |
| Content-blocker rule conversion (fallback only; uBOL is primary) | AdGuard SafariConverterLib is **GPL-3.0**, compatible with Kestrel. Also: Brave adblock-rust (MPL-2.0), TrackerRadarKit (Apache-2.0 code; data CC BY-NC-SA) | Not needed unless uBOL fails |
| Favicon fetching | Standard `<link rel=icon>` / `/favicon.ico` logic | Implement via JS evaluation or scheme handler |
| Tab strip drag/reorder/tear-off | No maintained, suitably licensed AppKit Chrome-style tab library was found; DuckDuckGo's 3k-line `TabBarViewController` is too coupled to copy; NSWindow tabbing is not a fit | Re-implement with an `NSCollectionView` strip |
| SQLite layer | rusqlite (MIT) | In the Rust core, so history and bookmarks are portable |
| Sparkle (auto-update) | sparkle-project/Sparkle (MIT-style; ship its full multi-notice LICENSE) | Not used: our own updater is one file ([14](14-releases.md)). If that changes, use **>= 2.6.2** (earlier versions had a signature-check bypass) |

## What *not* to expect to borrow

- Chromium UI code: wrong language, wrong toolkit, huge dependency web.
- Another browser's full chrome: assumptions about process/profile models will not match `WKWebView`.

## Suggested process

1. Pick the one or two highest-effort components (tab strip, omnibox).
2. For each, find 2-3 candidate implementations; check licence first.
3. Prefer small, permissively-licensed libraries (MIT/BSD/Apache) that can be used as Rust crates or vendored as Swift packages.
4. Record every borrowed piece with source URL, commit, and licence in a `THIRD_PARTY.md` when code exists.
