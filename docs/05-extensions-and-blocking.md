# 05 - Extensions and content blocking

## Requirements (from the user)

Only two extensions are depended on:

1. **Proton Pass** - password *and passkey* manager.
2. **uBlock Origin Lite** - ad/tracker blocking.

Everything else is optional. This keeps the extension surface small and testable.

## Mechanism: `WKWebExtension`

`WKWebExtension`, `WKWebExtensionContext`, `WKWebExtensionController` and its delegate are public API from **macOS 15.4** (confirmed in Apple docs). They are the Safari Web Extension runtime exposed to third-party apps. WebKit `main` implements declarativeNetRequest, scripting (including `world: "MAIN"`), storage, alarms, webNavigation, action popups, nativeMessaging and non-persistent backgrounds. `webRequest` is observation-only (`"blocking"` is dropped). Limits: 100 static rulesets, 50 enabled, 30,000 dynamic + session rules. (All from WebKit `main`, not shipping macOS; see [11](11-research-findings.md).)

**DuckDuckGo's macOS app already ships an extension host** (~75 Swift files, Apache-2.0, `SharedPackages/WebExtensions`), gated by a remote allow-list that does not include Proton Pass or uBOL. Kestrel vendors/ports that code rather than writing a host from zero (see [12](12-implementation-plan.md)).

Integration work for the host app:
- Create a `WKWebExtensionController`, set it on the web view configuration; load extensions from a directory or ZIP.
- Implement `WKWebExtensionTab` / `WKWebExtensionWindow` for our tab/window model.
- Delegate methods: open tabs/windows, action popup (`NSPopover`), badge updates, three permission prompts, native messaging.
- Surface extension toolbar buttons and popups in our UI.

## Proton Pass

Proton Pass is GPL-3.0 with a first-class MV3 Safari build (v1.44.0 reviewed). Its Safari manifest requests only permissions WebKit supports. **It handles passkeys itself**: a MAIN-world `webauthn.js` at document start wraps `navigator.credentials.create/get` and bridges to the extension. **No Apple passkey entitlement is needed for Proton Pass.**

Native messages in the Safari build: Kestrel must answer `readFromClipboard` and `writeToClipboard` (`NSPasteboard`) and `fetchRelatedOrigins` (`URLSession`, reply `{body,status,finalUrl}`); it can reply empty to `credentials`, `refreshCredentials` and `environment`.

Spike 1 showed that it runs in our own app from the installed `.appex` and that its login page can reach it, if `uniqueIdentifier` is set to `me.proton.pass.catalyst.safari-extension (2SB5Z68H26)` ([results](spike-results.md)). Signing in, filling and passkeys worked in the owner's hands-on test. Still **unknown until tested**: passkeys on cross-origin sites (extension fetches are tagged `Sec-Fetch-Site: cross-site`). Build the Safari target from source (`BUILD_TARGET=safari pnpm run build:extension`); the Chrome zip is the wrong build.

Fallbacks if it does not work: web vault in a pinned tab (poor); Apple Passwords / system AutoFill (system passkeys need the restricted public-key-credential entitlement; system AutoFill in macOS WKWebView is unreliable); native integration later.

## Content blocking: uBlock Origin Lite first

**uBlock Origin Lite is the primary blocker.** It is GPL-3.0, entirely declarative (DNR), and has had an official Safari build since August 2025. Its Safari manifest asks only for supported permissions. Kestrel's permission delegate must grant host access for "Complete" mode. Its Safari manifest may require a macOS floor above 15.4 (to be tested). Do not run Kestrel's own rule lists alongside it unless double-blocking is acceptable.

**Fallback only if uBOL fails Spike 1: `WKContentRuleList`.** WebKit `main` caps a list at 150,000 rules (historically 50,000; shipping limit unconfirmed), so use multiple lists. No scriptlets, procedural cosmetics or response filtering. The main converter, AdGuard SafariConverterLib, is GPL-3.0, which is fine now that Kestrel is GPL-3.0 too. Alternatives: Brave adblock-rust (MPL-2.0), TrackerRadarKit code (Apache-2.0; its data is CC BY-NC-SA).

## Extension architecture notes

- Extensions are **per profile** (each profile has its own controller and storage) or global (DuckDuckGo is app-wide); decide in Spike 5. Per-profile is cleaner but untested.
- Keep `ExtensionHost` isolated behind a protocol so the browser works with no extensions loaded.
- Extension loading must not slow down startup or new-tab latency (doc 02). Load asynchronously after first window shows.
