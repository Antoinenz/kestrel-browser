# Extensions and Content Blocking for Kestrel (WKWebView host): Proton Pass + uBlock Origin Lite

Research date: 2026-11-12. Source code was checked against WebKit `main` and ProtonMail/WebClients `main` (Proton Pass extension v1.44.0) as of that date. Two hosts could not be reached from the research sandbox: orionfeedback.org and bugs.webkit.org. Claims from those sites come only from search-result snippets and are marked as such.

## 1. WKWebExtension API: availability, what the host must implement, supported APIs

### Takeaway
WKWebExtension, WKWebExtensionContext, WKWebExtensionController and the controller delegate are public API on macOS 15.4+, iOS/iPadOS 18.4+ and visionOS 2.4+. WebKit implements the MV3 APIs that both target extensions need:
- declarativeNetRequest
- scripting, including `world: "MAIN"`
- MAIN-world manifest content scripts
- storage
- runtime.sendNativeMessage / connectNative, routed to the host app through a delegate
- alarms
- action popups
- webNavigation
- service-worker or non-persistent background

webRequest is observation-only: there is no blocking. The offscreen API sits behind a compile-time flag. Kestrel has to supply all tab, window and popup UI through protocols and the delegate.

### Cited Findings
- **Availability.** WKWebExtension and WKWebExtensionControllerDelegate are listed as "iOS 18.4, iPadOS 18.4, macCatalyst 18.4, macOS 15.4, visionOS 2.4" — [Apple: WKWebExtension](https://developer.apple.com/documentation/webkit/wkwebextension.md); [Apple: WKWebExtensionControllerDelegate](https://developer.apple.com/documentation/webkit/wkwebextensioncontrollerdelegate.md)
- **Initializers.** WKWebExtension has two:
  - `init(appExtensionBundle: Bundle) async throws`, which loads a Safari-style .appex.
  - `init(resourceBaseURL: URL) async throws`, which takes "either a directory or a ZIP archive".
  It also exposes `hasBackgroundContent`, `hasContentModificationRules`, `hasInjectedContent`, `requestedPermissions`, `optionalPermissions`, `errors` and more. — [Apple: WKWebExtension](https://developer.apple.com/documentation/webkit/wkwebextension.md)
- **Attaching to web views.** A controller manages a set of loaded extension contexts and is attached to web views through `WKWebViewConfiguration.webExtensionController` — [Apple: WKWebExtensionController](https://developer.apple.com/documentation/webkit/wkwebextensioncontroller.md)
- **WKWebExtensionControllerDelegate methods** — [Apple: WKWebExtensionControllerDelegate](https://developer.apple.com/documentation/webkit/wkwebextensioncontrollerdelegate.md)
  - `openWindowsFor` and `focusedWindowFor`: report the host's windows.
  - `openNewTabUsing:` and `openNewWindowUsing:`
  - `openOptionsPageFor:`
  - `presentActionPopup:`: the host presents the action popup, for example in an NSPopover.
  - `didUpdate action`: badge, icon and title changes.
  - Three permission prompts: `promptForPermissions`, `promptForPermissionToAccess` (URLs) and `promptForPermissionMatchPatterns`.
  - Native messaging: `sendMessage:toApplicationWithIdentifier:...replyHandler:` for one-shot messages, and `connectUsing: MessagePort` for persistent connections.
  - The doc page does not mark any method as required.
- **Tab and window protocols.** The host exposes its own tabs and windows through the `WKWebExtensionTab` and `WKWebExtensionWindow` protocols. The `WindowState` and `WindowType` enums are used by `WKWebExtensionWindow`. — [Apple: WKWebExtension](https://developer.apple.com/documentation/webkit/wkwebextension.md)
- **Implemented API namespaces (UI process).** The WebKit source has per-API implementation files for:
  - action, bookmarks, commands, cookies, declarativeNetRequest
  - devtools.inspectedWindow and devtools.panels
  - extension, menus, notifications, offscreen, permissions, port, runtime, scripting, sidebar, tabs, webNavigation, windows

  [WebKit source: UIProcess/Extensions/Cocoa/API](https://github.com/WebKit/WebKit/tree/main/Source/WebKit/UIProcess/Extensions/Cocoa/API)
- **Web-process IDL bindings.** These exist for:
  - Action, Alarms, Bookmarks, Commands, Cookies, DOM, DeclarativeNetRequest
  - DevTools (with network and panels), Extension, Localization (i18n), Menus, Notifications, Offscreen, Permissions, Port, Runtime
  - Scripting, SidePanel, SidebarAction, Storage and StorageArea, Tabs, Test, WebNavigation, WebPageRuntime, WebRequest, Windows

  [WebKit source: WebProcess/Extensions/Interfaces](https://github.com/WebKit/WebKit/tree/main/Source/WebKit/WebProcess/Extensions/Interfaces)
- **Supported manifest permissions.** `WebExtension::supportedPermissions()` lists:
  - activeTab, alarms, clipboardWrite, contextMenus, cookies
  - declarativeNetRequest, declarativeNetRequestFeedback, declarativeNetRequestWithHostAccess
  - menus, nativeMessaging, notifications, scripting, storage, tabs, unlimitedStorage, webNavigation, webRequest
  - Behind build flags: `sidePanel` (`ENABLE(WK_WEB_EXTENSIONS_SIDEBAR)`), `bookmarks` (`ENABLE(WK_WEB_EXTENSIONS_BOOKMARKS)`) and `offscreen` (`ENABLE(WK_WEB_EXTENSIONS_OFFSCREEN)`)
  - Apple-internal additions included via WebKitAdditions

  [WebKit source: UIProcess/Extensions/WebExtension.cpp (raw)](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/UIProcess/Extensions/WebExtension.cpp)
- **MAIN world in manifest content scripts.** The manifest parser accepts a `content_scripts[].world` key with value `"main"` and maps it to `WebExtensionContentWorldType::Main` — [WebExtension.cpp](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/UIProcess/Extensions/WebExtension.cpp)
- **MAIN world in the scripting API.** `executeScript` and `registerContentScripts` accept `world: "isolated" | "main"`. Any other value throws "it must specify either 'isolated' or 'main'". — [WebExtensionAPIScriptingCocoa.mm](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/WebProcess/Extensions/API/Cocoa/WebExtensionAPIScriptingCocoa.mm); [WebExtensionContextAPIScriptingCocoa.mm](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/UIProcess/Extensions/Cocoa/API/WebExtensionContextAPIScriptingCocoa.mm)
- **Background content.** Supported forms are `background.service_worker`, `background.scripts` and `background.page`, with `preferred_environment` handling. A `service_worker` must be non-persistent. WebKit generates `_generated_service_worker.js` when needed. — [WebExtension.cpp](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/UIProcess/Extensions/WebExtension.cpp)
- **Native messaging.** The runtime IDL declares `sendNativeMessage(applicationID, message, callback)` and `connectNative(applicationID)`. Both are `[MainWorldOnly]`, meaning extension pages and the background, not content scripts. — [WebExtensionAPIRuntime.idl](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/WebProcess/Extensions/Interfaces/WebExtensionAPIRuntime.idl). In a WKWebExtension host these calls reach the app through the delegate's `sendMessage:toApplicationWithIdentifier:` and `connectUsing:` — [Apple delegate docs](https://developer.apple.com/documentation/webkit/wkwebextensioncontrollerdelegate.md)
- **webRequest is observe-only.**
  - Events exist: onBeforeRequest, onBeforeSendHeaders, onSendHeaders, onHeadersReceived, onAuthRequired, onBeforeRedirect and others — [WebExtensionAPIWebRequest.idl](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/WebProcess/Extensions/Interfaces/WebExtensionAPIWebRequest.idl)
  - `addListener` drops every `extraInfoSpec` entry except `requestBody`, `requestHeaders` and `responseHeaders`, so `"blocking"` is silently removed — [WebExtensionAPIWebRequestEventCocoa.mm](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/WebProcess/Extensions/API/Cocoa/WebExtensionAPIWebRequestEventCocoa.mm)
- **Offscreen.** The IDL has `createDocument`, `closeDocument` and `hasDocument` — [WebExtensionAPIOffscreen.idl](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/WebProcess/Extensions/Interfaces/WebExtensionAPIOffscreen.idl). The permission is only honored when `ENABLE(WK_WEB_EXTENSIONS_OFFSCREEN)` is set — [WebExtension.cpp](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/UIProcess/Extensions/WebExtension.cpp)
- **Limits in WebKit's constants header.**
  - DNR: 100 static rulesets maximum, 50 enabled at once, 30,000 dynamic plus session rules.
  - Alarms: 500 maximum, with a 30 s minimum interval.
  - Messages: 64 MB maximum.
  - Storage: `storage.local` and `storage.session` quota 10 MB each, unlimited with `unlimitedStorage`; `storage.sync` 100 KB, 8 KB per item, 512 items.

  [WebExtensionConstants.h](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/Shared/Extensions/WebExtensionConstants.h)
- **DNR enabled-ruleset limit.** `updateEnabledRulesets` errors when more than the enabled-ruleset maximum would be active — [WebExtensionContextAPIDeclarativeNetRequestCocoa.mm](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/UIProcess/Extensions/Cocoa/API/WebExtensionContextAPIDeclarativeNetRequestCocoa.mm)
- **WWDC26.** The WebKit blog lists a browser-extensions session; per the session notes it covers popups, webNavigation, native messaging, a new Safari web extension packager that "no longer requires Xcode, or even a Mac", and a new Web Extensions Working Group — [WebKit blog: Web Technology Sessions at WWDC26](https://webkit.org/blog/17974/web-technology-sessions-at-wwdc26/); [WWDC26 session 8015](https://developer.apple.com/cn/videos/play/wwdc2026/8015/). I did not read the session transcript, so this summary comes from search snippets.

### Inferences
- **Minimum OS.** The minimum deployment target for extension support in Kestrel is macOS 15.4. Each WebKit release updates the actual API behavior, so newer macOS versions likely fix bugs; Safari 26 / macOS 26 is likely better.
- **Work Kestrel must build.**
  1. Adopt `WKWebExtensionTab` on its tab model and `WKWebExtensionWindow` on its window model.
  2. Notify the controller of tab and window open, close, activate and URL changes.
  3. Present the action popup's web view in a toolbar popover.
  4. Build permission prompt UI.
  5. Implement the native-messaging delegate.
  6. Persist the controller's data store and each extension's granted permissions across launches.
- **Unsupported APIs to note.** Extensions that rely on blocking webRequest (classic uBlock Origin MV2) cannot run; uBOL, being DNR-based, is the right choice. The source shows no `identity`, `privacy`, `proxy`, `debugger`, `downloads`, `history` or `tts` implementations, but that is inferred from file listings only.

### Gaps
- Apple publishes no official compatibility matrix of supported and unsupported APIs. The list above is derived from WebKit `main` source and may be ahead of what shipped in a given macOS release.
- I could not confirm whether `WK_WEB_EXTENSIONS_OFFSCREEN`, `SIDEBAR` or `BOOKMARKS` are enabled in shipping macOS builds.
- **Developer bug reports: no specific reports gathered.** bugs.webkit.org and orionfeedback.org could not be reached from the sandbox. The only third-party host found was the Nook browser, described by [DeepWiki: Nook browser extensions system](https://deepwiki.com/nook-browser/Nook/5.6-browser-extensions-system) as using WKWebExtension for content scripts, background workers and action popups. That is a secondary, AI-generated summary and needs verifying against the repo.
- **No other open-source WKWebExtension hosts confirmed.** WebKit's MiniBrowser was not checked.
- **Unverified.** Whether `init(appExtensionBundle:)` can load another vendor's installed Safari .appex (for example from /Applications/Proton Pass for Safari.app) is untested.

## 2. Proton Pass (passwords + passkeys)

### Takeaway
The extension is open source under GPLv3 in ProtonMail/WebClients and has a first-class Safari MV3 build. It implements passkeys itself: a MAIN-world `webauthn.js` content script wraps `navigator.credentials.create/get` and bridges to the extension, with no OS passkey APIs involved. Every API its Safari manifest requests is implemented by WKWebExtension.

The Safari build calls native messaging for:
- syncing session credentials to the host app
- clipboard
- an environment message
- fetching WebAuthn related origins

Kestrel would need to answer or stub those messages. Loading it in Kestrel looks feasible but has not been tested.

### Cited Findings
- **License and build.** The repo root LICENSE is GNU GPL v3; the code is in `applications/pass-extension`. That directory contains `manifest-chrome.json`, `manifest-firefox.json`, `manifest-safari.json` and a `safari/` folder holding an Xcode project ("Proton Pass.xcodeproj", "Safari Extension" target, `SafariWebExtensionHandler.swift`). Safari is built with `BUILD_TARGET=safari pnpm run build:extension` and then Xcode. — [GitHub: WebClients/applications/pass-extension](https://github.com/ProtonMail/WebClients/tree/main/applications/pass-extension) (sparse clone inspected 2026-11-12)
- **Safari manifest (v1.44.0)** — [manifest-safari.json](https://raw.githubusercontent.com/ProtonMail/WebClients/main/applications/pass-extension/manifest-safari.json)
  - MV3, with `background.service_worker: background.js`.
  - Permissions: activeTab, alarms, nativeMessaging, scripting, storage, unlimitedStorage, clipboardWrite, webNavigation. Host permissions cover `*://*/*`.
  - Content scripts: `orchestrator.js` in all frames at document_end; `webauthn.js` in the top frame at document_start with **`world: "MAIN"`**; `fork.js` on Proton domains.
  - `externally_connectable` for Proton domains, web-accessible resources including `*.wasm`, a popup and an options page, and Safari minimum version 16.0.
- **Chrome manifest.** It adds `offscreen` and `webRequest`, with optional `privacy`, `webRequestAuthProvider` and `clipboardRead`. The Safari build drops them. — [manifest-chrome.json](https://raw.githubusercontent.com/ProtonMail/WebClients/main/applications/pass-extension/manifest-chrome.json)
- **Native messaging in the Safari build.** `src/lib/utils/safari.ts` sends `browser.runtime.sendNativeMessage(SAFARI_MESSAGE_KEY, JSON.stringify(message))` with these message types:
  - `credentials` (UID, AccessToken, RefreshToken, UserID, or null on logout)
  - `refreshCredentials`
  - `readFromClipboard` and `writeToClipboard`
  - `fetchRelatedOrigins`
  - `environment`

  Failures are caught and logged ("[Safari::NM] message failure"). The Swift `SafariWebExtensionHandler` switches on the same cases. — [WebClients repo, src/lib/utils/safari.ts and safari/Safari Extension/SafariWebExtensionHandler.swift](https://github.com/ProtonMail/WebClients/tree/main/applications/pass-extension)
- **Passkey related-origins fetch.** On Safari it goes through the native host (`URLSession`). The code comment says "Safari classifies extension-initiated fetches as `Sec-Fetch-Site: cross-site`, which RPs running with Fetch-Metadata isolation policy reject (HTTP 400)". On failure it falls back to `{ origins: [] }`. — WebClients `applications/pass-extension/src/lib/utils/webauthn.ts` ([repo](https://github.com/ProtonMail/WebClients/tree/main/applications/pass-extension))
- **Passkey implementation.** `src/app/content/webauthn.ts`:
  1. Captures `navigator.credentials.create/get`.
  2. Creates a message bridge to the isolated-world content script.
  3. Intercepts `publicKey` requests and sends `PASSKEY_CREATE` / `PASSKEY_GET` to the worker.
  4. Falls back to the native `create/get` if the bridge is not connected.

  The bridge uses Firefox `exportFunction`/`cloneInto` when available, otherwise plain assignment. — [WebClients repo](https://github.com/ProtonMail/WebClients/tree/main/applications/pass-extension)
- **Safari passkey history.** CHANGELOG v1.32.7 says "Support passkeys in Safari extension". Later entries include "Improved passkey support for sites using cross-origin authentication" and "Fix passkey signing state being exposed to page scripts". Safari-specific fixes include "Workaround for safari not attaching cookies from service-worker during authentication" and "Fix unhandled safari native messaging errors". — [pass-extension CHANGELOG.md](https://github.com/ProtonMail/WebClients/blob/main/applications/pass-extension/CHANGELOG.md)
- **Older contradiction.** Earlier App Store developer replies said "passkeys are not supported for the Safari extension at the moment". These predate v1.32.7. — [App Store: Proton Pass for Safari](https://apps.apple.com/app/id6502835663)
- **Distribution.** The Safari extension ships as "Proton Pass for Safari" on the App Store and launched June 2024 — [Proton: Pass for Safari](https://proton.me/pass/download/safari); [App Store id6502835663](https://apps.apple.com/app/id6502835663)
- **Orion reports (search snippets only; the site was unreachable).**
  - Orion offered a patched Proton Pass in its "Popular Extensions".
  - Passkey reports are mixed: "Tested and all my passkeys just worked!" versus users unable to create passkeys on most sites.
  - One explanation given was that Proton Pass uses its own passkey implementation and that a WebKit sandboxed content-world `instanceof ArrayBuffer` check fails across worlds.

  Sources: [orionfeedback.org thread 5469 (p.65)](https://orionfeedback.org/d/5469-proton-pass-mozilla-firefox-extension/65), [p.78](https://orionfeedback.org/d/5469-proton-pass-mozilla-firefox-extension/78), [Orion passkeys thread 3025](https://orionfeedback.org/d/3025-support-passkeys?page=7). These reports are dated around 2023–2024 and concern Orion's own extension layer, not WKWebExtension.

### Inferences
- **Recommended build.** Load the Safari build, not the Chrome zip. It avoids `offscreen` and `webRequest` and already contains Safari/WebKit workarounds (cookies from the service worker, related-origins fetch).
- **Getting the build.** Kestrel can build it from source with `BUILD_TARGET=safari`, which is GPLv3 and fine for personal use, and load the output directory with `WKWebExtension(resourceBaseURL:)`.
- **Native messaging in Kestrel.** Kestrel's delegate `sendMessage:toApplicationWithIdentifier:` would receive Proton's JSON messages.
  - Implement `writeToClipboard` and `readFromClipboard` with NSPasteboard.
  - Implement `fetchRelatedOrigins` with URLSession; the response JSON is `{body,status,finalUrl}`.
  - Reply with nothing for `credentials`, `refreshCredentials` and `environment`; those exist only to feed Proton's own host app.
  - The extension tolerates failures, but without clipboard support copy actions may break.
- **Why passkeys should work.** WebKit's MAIN-world support is native, so passkeys should work through the extension's own WebAuthn emulation. Proton Pass also shipped Safari passkeys (v1.32.7+), which means it already works around WebKit's content-world behavior; the Orion `instanceof ArrayBuffer` issue was presumably fixed or worked around in Proton's code. This is plausible but unverified for a third-party WKWebExtension host.
- **System passkey UI.** Kestrel should also make WKWebView's native WebAuthn behave sensibly, because Proton falls back to native `create/get` when the bridge is down. Platform WebAuthn in third-party WKWebView apps needs the web browser entitlement (`com.apple.developer.web-browser.public-key-credential`). That comes from general knowledge; Apple's page was not fetched here.

### Gaps
- I found no first-hand report of Proton Pass running in a WKWebExtension-based third-party host.
- Login works through a session "fork" from account.proton.me with `externally_connectable`. Whether that works in a WKWebExtension host was not verified.
- Whether `externally_connectable` is supported by WKWebExtension was not confirmed; the WebPageRuntime IDL exists, which suggests yes.

## 3. uBlock Origin Lite

### Takeaway
uBOL is GPLv3 and fully declarative (DNR plus `scripting`). It has had an official Safari App Store build since August 2025. Its Safari manifest uses only permissions that WKWebExtension supports, so it is the best candidate to load directly in Kestrel, either from an unpacked build of the source or via an appex.

### Cited Findings
- **Repo and license.** uBOL-home is GPL-3.0 and lists stores for Chrome, Firefox, Edge and Safari. uBOL "operates entirely declaratively"; the service worker runs only while the popup or options are in use. Default rulesets are uBO filters, EasyList, EasyPrivacy and Peter Lowe's list. The source lives in the `gorhill/uBlock` submodule. — [GitHub: uBlockOrigin/uBOL-home](https://github.com/uBlockOrigin/uBOL-home)
- **Safari manifest** — [gorhill/uBlock platform/mv3/safari/manifest.json](https://raw.githubusercontent.com/gorhill/uBlock/master/platform/mv3/safari/manifest.json); [uBlock LICENSE (GPLv3)](https://raw.githubusercontent.com/gorhill/uBlock/master/LICENSE.txt)
  - MV3, permissions `activeTab, alarms, declarativeNetRequest, declarativeNetRequestWithHostAccess, scripting, storage, unlimitedStorage`, and `host_permissions <all_urls>`.
  - Background is `{scripts:["/js/background.js"], type:"module", persistent:false}`, not a service worker.
  - `browser_specific_settings.safari.strict_min_version: "18.6"`.
- **App Store launch.** It launched in August 2025 for iOS, iPadOS, macOS and visionOS, listed as requiring macOS 15.0+. — [App Store: uBlock Origin Lite](https://apps.apple.com/app/id6745342698); [alternativeto news, Aug 2025](https://alternativeto.net/news/2025/8/ublock-origin-lite-arrives-on-safari-with-built-in-filter-lists-and-youtube-ad-blocking); [heise](https://heise.de/-10511422). Note the conflict: the manifest's strict_min_version is Safari 18.6.
- **WebKit support for uBOL's needs.** WebKit implements DNR static and dynamic rulesets (100 static, 50 enabled, 30k dynamic/session) and `scripting.registerContentScripts`, including MAIN world, which uBOL uses for scriptlets — [WebExtensionConstants.h](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/Shared/Extensions/WebExtensionConstants.h); [WebExtensionAPIScriptingCocoa.mm](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebKit/WebProcess/Extensions/API/Cocoa/WebExtensionAPIScriptingCocoa.mm)
- **Orion.** I found no report testing uBOL in Orion. Orion advertises full uBlock Origin support and advises disabling Orion's built-in blocker to avoid conflicts. — [Kagi Orion](https://kagi.com/orion/); [Lifehacker AU](https://www.lifehacker.com.au/?p=1113895)

### Inferences
- uBOL should load in Kestrel via `WKWebExtension(resourceBaseURL:)` pointing at a Safari build of `platform/mv3`. WebKit compiles its DNR rules internally, presumably into content rule lists.
- Kestrel must not run its own WKContentRuleLists at the same time unless it accepts double-blocking side effects.
- The "Complete" filtering mode needs per-site host permissions, so Kestrel's permission-prompt delegate must grant them.

### Gaps
- No first-hand report of uBOL running in a third-party WKWebExtension host.
- DNR-to-content-rule-list compile time for uBOL's full rulesets inside WebKit was not measured.

## 4. WKContentRuleList (native fallback)

### Takeaway
The WebKit source currently caps a single content rule list at 150,000 rules; the historical limit was 50,000. The JSON format supports these actions:
- `block`
- `block-cookies`
- `css-display-none`
- `ignore-previous-rules` and `ignore-following-rules`
- `make-https`
- `notify`
- `redirect` and `modify-headers`, which back DNR

Scriptlets and procedural cosmetic filters need a separate injected-script layer.

### Cited Findings
- **Rule cap.** `ContentExtensionParser.cpp` contains `constexpr size_t maxRuleCount = 150000;` and returns `JSONTooManyRules` above it — [WebKit source: ContentExtensionParser.cpp](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebCore/contentextensions/ContentExtensionParser.cpp)
- **Supported action strings** (same parser): "block", "ignore-previous-rules", "ignore-following-rules", "block-cookies", "css-display-none", "make-https", "notify", "redirect", "modify-headers". Supported trigger keys include `if-top-url`, `if-frame-url`, `unless-frame-url`, `load-context` and `request-method`. Action structs (BlockLoad, BlockCookies, CSSDisplayNoneSelector, Notify, IgnorePreviousRules, IgnoreFollowingRules, MakeHTTPS, ModifyHeaders, Redirect, ReportIdentifier) are defined in [ContentExtensionActions.h](https://raw.githubusercontent.com/WebKit/WebKit/main/Source/WebCore/contentextensions/ContentExtensionActions.h)
- **Limit history.** Bug 205719, "Raise WKContentRuleList limit to 300k rules", records the old 50k limit; a developer noted "50k is simply not enough… developers simply add multiple lists" — [WebKit Bugzilla 205719](https://bugs.webkit.org/show_bug.cgi?id=205719) (search snippet only). An Apple forums answer gives 150,000 as the max — [Apple Developer Forums 734111](https://developer.apple.com/forums/thread/734111)
- **Documentation.** Apple's WKContentRuleList and WKContentRuleListStore docs do not state a numeric limit — [Apple: WKContentRuleList](https://developer.apple.com/documentation/webkit/wkcontentrulelist.md)

### Inferences
- **No per-view limit found.** WKUserContentController can hold multiple rule lists. I found no documented limit on the number of lists per web view; the per-extension caps belong to Safari's content blocker extensions, not WKWebView. Splitting EasyList, EasyPrivacy and other lists across several 150k lists is the standard workaround.
- **Compile cost.** Compiling into a DFA bytecode is expensive: seconds for ~100k rules. Results are cached by `WKContentRuleListStore` on disk, so compile once and look up by identifier. This comes from general knowledge; no fresh benchmark was found.
- **Gaps versus uBO.** WKContentRuleList cannot do:
  - scriptlets
  - `:has-text` or procedural cosmetics
  - response-body filtering
  - per-request dynamic logic

  `redirect` and `modify-headers` exist in the parser, but whether they are allowed in public `WKContentRuleListStore` JSON or only for DNR-generated lists is unverified.

### Gaps
- I could not confirm when the 150k limit shipped, which macOS version it applies to, or whether `redirect`/`modify-headers` are accepted from public API.
- No current compile-time benchmarks found.

## 5. Filter-list converters and alternatives

### Takeaway
AdGuard SafariConverterLib (Swift, GPLv3, actively maintained) converts AdGuard/uBO-syntax lists into WKContentRuleList JSON. It also splits out "advanced rules" (scriptlets, extended CSS), which a separate engine (FilterEngine, AdGuard Scriptlets) must apply through injected scripts. It is the most direct building block for a native fallback.

### Cited Findings
- **SafariConverterLib.** The README describes a Swift library and CLI.
  - `ContentBlockerConverter().convertArray(rules:, safariVersion:, advancedBlocking: true)` produces content-blocker JSON plus `advancedRulesText`, the rules "that have to be interpreted by a separate extension, either a WebExtension or a…" Safari app extension.
  - It ships a `FilterEngine` component (CocoaPods and SPM) and a `buildengine` CLI command, and versions the bundled Scriptlets and ExtendedCSS.

  The LICENSE file is GNU GPL v3. — [GitHub: AdguardTeam/SafariConverterLib README](https://github.com/AdguardTeam/SafariConverterLib); [LICENSE (raw)](https://raw.githubusercontent.com/AdguardTeam/SafariConverterLib/master/LICENSE). A Gitee mirror lists LGPL-3.0, which conflicts; the upstream LICENSE file shows GPLv3 and takes precedence. — [gitee mirror](https://gitee.com/ixuea/SafariConverterLib)
- **wBlock.** An open-source Safari blocker that uses SafariConverterLib with AdGuard Scriptlets for advanced blocking — [GitHub: 0xCUB3/wBlock](https://github.com/0xCUB3/wBlock)
- **AdGuard Mini for Mac.** AdGuard's own Safari product uses this stack — [AdGuard blog: AdGuard Mini for Mac](https://adguard.com/en/blog/adguard-mini-for-mac.html)

### Inferences
- **Native fallback pipeline:**
  1. Convert lists with SafariConverterLib, split across several 150k-rule lists.
  2. Compile them once via `WKContentRuleListStore`.
  3. Inject AdGuard Scriptlets and ExtendedCSS for advanced rules through a `WKUserScript` in a page content world, or `.page` for scriptlets that must patch page globals.
- **License.** GPLv3 applies if Kestrel is distributed.
- **Alternatives**, named from general knowledge and not re-verified this session:
  - DuckDuckGo TrackerRadarKit (Swift, Apache-2.0) builds WKContentRuleLists from Tracker Radar data. It is tracker blocking, not EasyList.
  - Brave's adblock-rust (MPL-2.0) has a content-blocking conversion module, but it targets Brave's network engine.

### Gaps
- TrackerRadarKit and adblock-rust repos and licenses were not fetched and need verifying.
- SafariConverterLib's release cadence and latest version date were not captured.

## 6. Orion / Kagi approach

### Takeaway
Orion predates WKWebExtension. Kagi ported the WebExtensions API to WebKit themselves, "hundreds of APIs, one by one", and still calls support experimental. Kestrel should use Apple's WKWebExtension instead of replicating that work.

### Cited Findings
- **Kagi's description.** Kagi says Orion ported the Web Extensions API to WebKit to run Chrome and Firefox extensions, porting hundreds of APIs one by one, and that support is still experimental — [Orion FAQ](https://browser.kagi.com/faq.html); [Kagi Orion](https://kagi.com/orion/)
- **Curated list.** Orion 1.1 coverage notes a directory of 20 curated extensions that Kagi guarantees will work — [runtimewire](https://runtimewire.com/article/kagi-orion-1-1-paid-browser-bet-expands) (secondary source)
- **Proton Pass in Orion.** Orion shipped a patched Proton Pass build, with mixed passkey results — orionfeedback.org thread 5469 (search snippets only; see section 2).

### Inferences
- Orion's results with Proton and uBO are not predictive for a WKWebExtension host, because the two are different implementations.
- A useful lesson from Orion is to keep a curated, tested allowlist. For Kestrel that is just these two extensions, pinned to known-good versions.

### Gaps
- No Kagi technical write-up on internals was found.
- Whether Orion has migrated to WKWebExtension is unknown.
