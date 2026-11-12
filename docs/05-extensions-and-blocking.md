# 05 - Extensions and content blocking

## Requirements (from the user)

Only two extensions are depended on:

1. **Proton Pass** - password *and passkey* manager.
2. **uBlock Origin Lite** - ad/tracker blocking.

Everything else is optional. This keeps the extension surface small and testable.

## Mechanism: `WKWebExtension`

WebKit added a public web extension API (`WKWebExtension`, `WKWebExtensionContext`, `WKWebExtensionController`) in macOS 15.4 (verify exact version). It lets a host app load WebExtensions into its web views. It is the Safari Web Extension runtime, exposed to third-party apps.

Integration work for the host app:
- Create a `WKWebExtensionController`, set it on the web view configuration.
- Load extension bundles, grant permissions, and implement the delegate callbacks for tabs/windows/action popups so the extension can query and manipulate our tab model.
- Surface the extension toolbar buttons and popups in our UI.
- Implement the tab/window delegate protocols faithfully: extensions expect to enumerate windows/tabs and receive events.

## Proton Pass

Proton Pass publishes a browser extension (its code is open source, verify) and a Safari app. Risks to **validate first**, because the product depends on them:

1. Can a third-party host app load the Proton Pass web extension via `WKWebExtension`? How is it distributed to us (unpacked folder from their open-source build, vs. Safari app extension bundle)?
2. **Passkeys:** password managers typically intercept WebAuthn from the page context. Does `WKWebExtension` support what is needed (e.g. injecting scripts into the page's main world, and extension messaging)? This is the single highest-risk extension question.
3. Autofill UI: popup/inline-menu rendering inside pages should work as content-script UI; popup/action windows depend on our host UI.
4. Native messaging (if used for biometric unlock / desktop app integration) may not be available to a third-party host. Verify.

Fallbacks if Proton Pass does not work:
- Use Proton Pass's web vault in a pinned tab with manual copy/paste (poor).
- Use Apple Passwords / system AutoFill for passwords/passkeys (platform passkey support in third-party WKWebView apps may require entitlements - see 07).
- Build native integration later if Proton offers an API (unlikely to be quick).

## uBlock Origin Lite

uBO Lite is a Manifest V3 extension built on `declarativeNetRequest` (DNR), which suits a WebKit host well because blocking is rule-based and does not require per-request JS.

Options, in order of preference:
1. **Load uBO Lite via `WKWebExtension`** if DNR support and its other APIs are sufficient (verify; check whether it needs APIs that are unsupported).
2. **Native content blocking** with `WKContentRuleList` (`WKContentRuleListStore`): compile Safari-format JSON rules. Blocking runs in WebKit's network layer and is efficient. Constraints: rule count limits per list (verify current limits; use multiple lists), and no scriptlet injection / cosmetic power equal to uBO. Filter-list conversion: AdGuard's SafariConverterLib (open source, verify license) can convert filter lists to Safari content-blocker JSON.
3. A hybrid: native rule lists for baseline blocking plus extension for the rest.

Recommendation: ship v1 with option 2 as the guaranteed baseline (independent of extension API risk), then add option 1 once validated.

## Extension architecture notes

- Extensions are **per profile** (each profile has its own controller and storage) or global; decide in the spike. Per-profile is cleaner.
- Keep `ExtensionHost` isolated behind a protocol so the browser works with no extensions loaded.
- Extension loading must not slow down startup or new-tab latency (doc 02). Load asynchronously after first window shows.
