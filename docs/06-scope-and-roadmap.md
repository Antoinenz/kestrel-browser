# 06 - Scope and roadmap

Time figures are rough estimates for a solo developer comfortable with Rust and Swift/AppKit; they are not measured.

## Milestone 0 - Spike (a weekend or two)

See [10-spike-plan.md](10-spike-plan.md); detailed phases in [12-implementation-plan.md](12-implementation-plan.md). Output: a go/no-go on the three core tricks and the extension question.

The interface follows Helium; [13](13-helium-features.md) lists its features and the milestone for each.

## Milestone 1 - Daily-driver shell (approx. 1-3 months)

Must have:
- Window with Chromium-style tab strip and omnibox
- Instant new tab (doc 02); spare web view only if Spike 2 justifies it
- Tab switching with snapshot overlay and hover pre-wake (doc 03)
- Memory-pressure sleep policy (doc 03)
- Back/forward/reload/stop, URL entry with search-engine fallback
- Omnibox suggestions: history first, then DuckDuckGo suggestions and `!bangs` (default engine, configurable)
- Profiles with isolated data stores and a switcher (doc 04)
- Tab tear-off into new windows and tab move between windows (the split-view substitute)
- Downloads, find in page, printing, fullscreen, PiP
- Popup / permission / auth / certificate handling
- Content blocking baseline (doc 05)
- Pinned tabs, reopen closed tab, session restore
- Default-browser registration
- Sensible menu bar (and keyboard shortcuts matching Chromium conventions where possible)

## Milestone 2 - Extensions and sync-free polish

- `WKWebExtension` hosting: Proton Pass (incl. passkeys, pending validation), uBlock Origin Lite
- Bookmarks (bar + manager), import from Safari/Chrome
- History UI, settings UI
- Visual polish pass: eliminate misalignment/glitches; dark mode; accessibility (VoiceOver, keyboard navigation)

## Milestone 3 - Differentiators

- Vertical tabs as an alternative to the horizontal strip, and Helium's Frameless mode
- Tab groups (optional; doc 04), sleep as a unit
- Tunable sleep policy UI and a "memory/battery" panel
- Customisable shortcuts

## Later ideas (from the owner)

- **Optimising**, once the browser is in daily use: start time, memory per tab, battery.
- **More of the web on disk.** WebKit already caches files on disk for each profile (Spike 5 measures how well). On top of that, Kestrel could keep whole pages: pinned tabs and favourites that open without a connection, or a saved copy of a page as it was. Decide after measuring what WebKit's own cache leaves to gain.

## Deferred / explicitly not planned

| Feature | Reason | Revisit if |
| --- | --- | --- |
| Split view | Wanted, but other things matter more to the owner; tear-off + OS window snapping covers it meanwhile. Keep the layout model open to N panes | Milestone 3 is done, or it turns out to be easy |
| Built-in password manager | Proton Pass covers it | Extension route fails |
| Sync across devices | Large scope | Single-machine use proves limiting; CloudKit possible |
| Extensions from the Chrome Web Store | Possible for many, but a lot of work ([05](05-extensions-and-blocking.md#chrome-extensions-later)) | Profiles and vertical tabs are done |
| Mac App Store distribution | Sandbox limits native-messaging hosts and default-browser registration; private SPI is a review risk; GPL friction. Ship from GitHub first ([14](14-releases.md)) | Direct distribution proves limiting (DuckDuckGo ships an MAS build, so it is possible) |
| Web Push | Does not work in WKWebView apps (Apple DTS). Optional bridge: Notification API to `UNUserNotificationCenter` for open tabs only | Apple adds support |
| Apple Pay on the web | Reported unsupported in macOS WKWebView (open WebKit bug 282078) | Bug is fixed |
| Own DevTools | Safari Web Inspector works via `isInspectable` | n/a |
| Windows and Linux | Each needs its own engine layer (doc 01); the Rust core is kept portable for it | The Mac version is a solid daily driver |
| Mobile apps | Desktop only | n/a |

## Rough sizing of the "annoying browser things"

| Area | Effort | Notes |
| --- | --- | --- |
| Tab strip incl. drag/reorder/tear-off | Medium-high | Most UX-critical custom view |
| Omnibox + suggestions | Medium | Ranking logic is borrowable (doc 08) |
| Downloads | Medium | `WKDownload` |
| Permissions/auth/cert UI | Medium | Many small dialogs |
| Session restore | Low-medium | `interactionState` helps |
| History/bookmarks storage | Low-medium | SQLite |
| Extensions host | Medium-high, uncertain | DuckDuckGo's Apache-2.0 host is a port source (notes estimate 2-4 weeks); compatibility of Proton Pass and uBOL is the unknown |
