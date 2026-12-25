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
