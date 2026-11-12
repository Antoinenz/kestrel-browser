# Apple platform capabilities, entitlements and distribution for a third-party macOS WKWebView browser (Kestrel)

Research date: 2026-11-12. Network note: webkit.org, bugs.webkit.org and passkeys.dev could not be fetched from this session (DNS blocked). Findings that cite those hosts come from search-result snippets, not full page reads. developer.apple.com, its forums and raw.githubusercontent.com were fetched directly.

## 1. Profiles / data stores: WKWebsiteDataStore(forIdentifier:)

### Takeaway
Multiple persistent, isolated profiles are officially supported from macOS 14 / iOS 17 via `WKWebsiteDataStore(forIdentifier: UUID)`, with `fetchAllDataStoreIdentifiers` and `remove(forIdentifier:)`. Apple's docs name this as the way to build "profile browsing". `proxyConfigurations` shipped in the same release. The main caveats: you must keep the UUIDs yourself, release every web view before removing a store, and proxy changes on a live store do not affect connections that are already open.

### Cited Findings
- Apple's class docs: "To implement profile browsing, create a persistent data store using the init(forIdentifier:) method, passing an identifier that you use to identify the data store." Private browsing should use `nonPersistent()` instead. The default store "saves website data persistently to disk." — [Apple: WKWebsiteDataStore](https://developer.apple.com/documentation/webkit/wkwebsitedatastore.md)
- API surface listed by Apple: `init(forIdentifier: UUID)` returns "the persistent data store with the unique identifier you provide"; `class func fetchAllDataStoreIdentifiers(([UUID]) -> Void)`; `var identifier: UUID?`; `var isPersistent`; `class func remove(forIdentifier: UUID, completionHandler:)`; `var proxyConfigurations: [ProxyConfiguration]`; also `fetchData(of:)` / `restoreData(_:)` — [Apple: WKWebsiteDataStore](https://developer.apple.com/documentation/webkit/wkwebsitedatastore.md)
- Docs describe the class as managing "cookies, disk and memory caches, and other types of data for a web view." A per-store `httpCookieStore` exists — [Apple: WKWebsiteDataStore](https://developer.apple.com/documentation/webkit/wkwebsitedatastore.md)
- `remove(forIdentifier:)` is available on macOS 14.0+, iOS 17.0+ and visionOS 1.0+. Docs: "Release any WKWebView instances using the data store before you call this method. If the system cannot complete removal of the data store, this throws an error." — [Apple: remove(forIdentifier:)](https://developer.apple.com/tutorials/data/documentation/webkit/wkwebsitedatastore/remove(foridentifier:completionhandler:).md)
- WebKit blog "Building Profiles with new WebKit API" (search snippet): before macOS 14 / iOS 17, clients could have several non-persistent stores but only one persistent store, the default one. The app must persist the identifier to reopen the profile after relaunch. Non-persistent stores and the default store have no identifier. To check whether a profile exists, use `allDataStoreIdentifiers` (Swift name; ObjC/completion-handler form is `fetchAllDataStoreIdentifiers`). To delete a profile, use `remove(forIdentifier:)` — [WebKit blog](https://webkit.org/blog/14423/building-profiles-with-new-webkit-api/)
- Tauri exposes the same feature as `dataStoreIdentifier`, which it documents as "macOS >= 14 and iOS >= 17" only — [Tauri API docs (Kotlin wrapper mirror)](https://jetbrains.github.io/kotlin-wrappers/kotlin-tauri-apps-api/tauri.apps.api.webview/-webview-options/data-store-identifier.html)
- `proxyConfigurations` shipped in iOS 17 / macOS 14 (WebKit commit message). Its type is an array of `nw_proxy_config_t` (Network framework: HTTP CONNECT / SOCKSv5 relays), which caused build issues for code compiled without ObjC-backed OS objects — [webkit-changes list, Sep 2024](https://lists.webkit.org/pipermail/webkit-changes/2024-September/307588.html); [Bug 258417 (add declaration)](https://lists.webkit.org/pipermail/webkit-unassigned/2023-June/1109856.html)
- Known proxy bug: WebKit bug 316948 (June 2026) reports that assigning `proxyConfigurations` to a store already in use does not affect hosts with open connections. Workaround: create a fresh store with the proxy set before creating the web view — [WebKit Bug 316948](https://bugs.webkit.org/show_bug.cgi?id=316948) (snippet only); [Apple Forums thread 830125](https://developer.apple.com/forums/thread/830125)

### Inferences
- Kestrel's profile model should be one UUID per profile, stored in Kestrel's own profile database, plus one `nonPersistent()` store per private window. On macOS 13 or earlier there is no supported multi-profile path, so the minimum OS should be macOS 14 or later.
- Per-profile proxy/VPN-like routing is possible natively with `proxyConfigurations`. Set it before any web view loads.
- Isolation of localStorage, IndexedDB, service workers, cache and cookies per store is implied by the "website data store" design and the WebKit blog's description of profiles. I did not read an explicit per-type list in a fetched primary source, so verify by testing.
- Safari's own profiles (Safari 17 / macOS Sonoma) are widely understood to be built on this mechanism. That is inferred from the WebKit blog's framing, not confirmed by a fetched source.

### Gaps
- Could not read the full WebKit blog post (webkit.org blocked), so I found no stated limit on the number of stores and no exact on-disk location.
- No confirmed bug reports found for `remove(forIdentifier:)` failing with an "in use" error. Apple's docs only say to release web views first.
- Whether service-worker registrations and the HTTP cache are fully partitioned per identifier store was not confirmed from a primary source.

## 2. Passkeys / WebAuthn in a macOS WKWebView browser

### Takeaway
In a plain WKWebView, WebAuthn calls for arbitrary sites fail: they are scoped to the app's own associated domains. A browser needs the restricted entitlement `com.apple.developer.web-browser.public-key-credential` ("macOS Web Browser Public Key Credential"). It is requested with a dedicated form that only the team's Account Holder can submit, and approval is slow and sometimes muddled. DuckDuckGo ships it in both its Developer ID and Mac App Store builds. Once granted, it gives access to iCloud Keychain passkeys and security keys through AuthenticationServices. Support for third-party passkey providers through this path is not confirmed.

### Cited Findings
- DuckDuckGo's macOS entitlements include `com.apple.developer.web-browser.public-key-credential = true` in both `DuckDuckGo.entitlements` (direct/Developer ID) and `DuckDuckGoAppStore.entitlements` (sandboxed MAS) — [DDG DuckDuckGo.entitlements](https://raw.githubusercontent.com/duckduckgo/apple-browsers/main/macOS/DuckDuckGo/DuckDuckGo.entitlements); [DDG DuckDuckGoAppStore.entitlements](https://raw.githubusercontent.com/duckduckgo/apple-browsers/main/macOS/DuckDuckGo/DuckDuckGoAppStore.entitlements)
- Apple DTS (June 2026): the entitlement is documented at developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.web-browser.public-key-credential, which links to a **dedicated request form**, not the generic or system-extension form. **Only the Account Holder role** can submit it; other roles get "Your account can't access this page." The thread concerned a non-App Store (Developer ID) macOS WKWebView app — [Apple Forums 829169](https://developer.apple.com/forums/thread/829169)
- Apple DTS (Oct 2026), on a Developer ID Chromium-based macOS browser: the team had the **Default Web Browser** capability but **not** the "macOS Web Browser Public Key Credential" capability. The request (made 2026-09-23) was still pending weeks later despite a support email saying it had been issued. The developer's goal was using passkeys saved in iCloud Keychain — [Apple Forums 852550](https://developer.apple.com/forums/thread/852550)
- Without the entitlement, a macOS WKWebView browser fails on webauthn.io with `ASAuthorizationController` error 1004 / "Told not to present authorization sheet." Another developer reported that WebAuthn demo pages worked after Apple approved the entitlement (March 2025; platform not stated). No Apple staff reply in that thread — [Apple Forums 774904](https://developer.apple.com/forums/thread/774904)
- Embedded web views run in the context of the calling app, so only passkeys for the app's linked web domain (RP ID) can be used. The alternative for auth flows is `ASWebAuthenticationSession` (search snippet of passkeys.dev macOS reference) — [passkeys.dev macOS reference](https://passkeys.dev/docs/reference/macos/)
- Mozilla describes the entitlement as restricted and granting full access to the system AuthenticationServices WebAuthn stack, covering both security keys and iCloud Keychain passkeys (search snippet) — [Mozilla Bugzilla 1856067](https://bugzilla.mozilla.org/show_bug.cgi?id=1856067)
- A report that the entitlement worked for a couple of days and then stopped; Apple pointed to open feedback FB21575784 (search snippet) — [Apple Forums 829169 / related search results](https://developer.apple.com/forums/thread/829169)
- On iOS, an Apple engineer said only `com.apple.developer.web-browser` (the default-browser managed entitlement) is needed (search snippet) — [Apple Forums 837755](https://developer.apple.com/forums/thread/837755)
- Proton Pass on macOS: a Proton community request states the Mac app does **not** provide an `ASCredentialProviderExtension`, so macOS does not offer it under System Settings > General > AutoFill & Passwords, and native passkeys don't work. In June 2024 Proton staff said the desktop app and Safari extension did not support passkeys. Users report that the iOS/iPad build running on Apple-silicon Macs can be chosen as the system passkey provider (anecdotal) — [Proton UserVoice](https://protonmail.uservoice.com/forums/953584-proton-pass-authenticator/suggestions/50464776-passkey-support-on-macos); [r/ProtonPass mirror, Nov 2024](https://redlib.hbubli.cc/r/ProtonPass/comments/1gw9ej5/why_is_protonpass_not_an_autofill_option_in_macos); [MacRumors, Jun 2024](https://www.macrumors.com/2024/06/06/proton-pass-password-manager/)
- The "Proton Pass for Safari" App Store listing (macOS 13+) has release notes mentioning passkey fixes ("Fix passkeys on Telegram"). This means passkeys work inside Safari through the extension, not as a system provider — [App Store: Proton Pass for Safari](https://apps.apple.com/app/id6502835663)

### Inferences
- Default-browser capability is not shown to be a hard prerequisite on macOS. The two capabilities are listed separately, and on macOS "default browser" requires no Apple capability at all (see §4). On iOS, the managed `web-browser` entitlement is the gate.
- Once granted, the WebAuthn sheet is the system AuthenticationServices UI. It should offer iCloud Keychain / Apple Passwords passkeys, phone (hybrid/QR) and security keys, plus any third-party provider registered with the system (ASCredentialProviderExtension, macOS 14+). This is inferred from how Safari behaves, not confirmed for WKWebView browsers.
- Proton Pass is therefore unlikely to supply passkeys to Kestrel through the system path unless Proton ships a Mac credential-provider extension. Kestrel could integrate it only through a browser extension (Kestrel would have to support WebExtensions) or a custom bridge.
- Start the entitlement request early, from the Account Holder account, and budget weeks.

### Gaps
- Exact OS availability of the entitlement on macOS (likely macOS 13.3+/14+) is unconfirmed: the docs page rendered without content.
- No primary confirmation that third-party providers (1Password, Bitwarden, etc.) appear in the WebAuthn sheet inside an entitled WKWebView browser.
- Whether Mac App Store versus Developer ID affects eligibility is unanswered in the forums.

## 3. Password AutoFill (Apple Passwords / third-party providers) in WKWebView forms on macOS

### Takeaway
Historically, macOS WKWebView did not show Safari-style system password AutoFill. One forum report says macOS 26 now autofills in web views, but saving prompts are lacking. Third-party WebKit browsers like Orion rely mainly on the "iCloud Passwords" browser extension (Chrome-style extension, available since macOS Sonoma) or their own built-in password managers.

### Cited Findings
- Developer reports that WKWebView in a macOS app did not trigger password AutoFill. A reply says macOS 26 now autofills in web views. Another developer found that autofill works for credentials but no save prompt appears, unlike Safari (search snippets) — [Apple Forums 654338](https://developer.apple.com/forums/thread/654338); [Apple Forums 130570](https://developer.apple.com/forums/thread/130570)
- macOS Sonoma brought the iCloud Passwords extension to third-party browsers. It fills usernames, passwords and one-time codes — [MacRumors, Jul 2023](https://www.macrumors.com/2023/07/12/macos-sonoma-apple-passwords-third-party-browsers/); [Apple Support: Passwords in other browsers](https://support.apple.com/guide/passwords/mchlf7ac261e/mac)
- Orion: the iCloud Passwords extension broke after macOS 15.4. Workaround: Orion's own setting to use macOS Passwords as a third-party provider with an AutoFill offer. Reported working again on the Tahoe beta — [Orion feedback 10025](https://orionfeedback.org/d/10025-icloud-passwords-extension-not-working-on-macos-sequoia-154-beta/18)
- Third-party managers (e.g. 1Password) are reported not to appear in the macOS system AutoFill popup in general (Nov 2025 thread) — [Apple Discussions 256189691](https://discussions.apple.com/thread/256189691)

### Inferences
- Kestrel should plan its own credential UI. Options: read and write Keychain items it owns, use `ASAuthorizationPasswordProvider` / AuthenticationServices where possible, or support the iCloud Passwords extension if Kestrel supports WebExtensions. Do not rely on automatic system AutoFill in WKWebView.

### Gaps
- No Apple documentation found that defines WKWebView AutoFill behavior on macOS 26. Requires hands-on testing.

## 4. DRM (EME / FairPlay) in third-party WKWebView apps on macOS

### Takeaway
Results are mixed and unreliable. FairPlay EME in a native macOS WKWebView sometimes works. Orion users repeatedly report Netflix errors (e.g. S7361-1253) that Safari does not have, sometimes fixed and then regressed. FairPlay EME in WKWebView is confirmed broken under Mac Catalyst. I found no public entitlement for DRM and no Apple statement.

### Cited Findings
- Orion Netflix thread (#2785, long-running): many users report Netflix stream errors in Orion on macOS while Safari works, including Orion 0.99.136 on Sequoia with error S7361-1253. Some titles work and others fail. A fix in 0.99.123.1 was reported. A secondhand claim says Netflix support told a user that Orion is unsupported — [orionfeedback 2785](https://orionfeedback.org/d/2785-netflix-stream-error?page=7); [orionfeedback 2785 p2](https://orionfeedback.org/d/2785-netflix-stream-error?page=2)
- Orion users also report HBO Max showing a black screen in Orion while it works in Brave — [orionfeedback 12048](https://orionfeedback.org/d/12048-orion-doesnt-work-with-some-video-playback-netflix)
- WebKit bug 284841 (Dec 2024): Mac Catalyst WKWebView has no EME/FairPlay support, while the same code works in iOS WKWebView and Safari macOS supports FairPlay (search snippet) — [WebKit Bug 284841](https://bugs.webkit.org/show_bug.cgi?id=284841)
- Safari on macOS has had a FairPlay multi-key regression, which Apple said it was investigating — [Apple Forums 834250](https://developer.apple.com/forums/thread/834250)

### Inferences
- Widevine is not available in WebKit, so services that require Widevine (Spotify web historically, some Disney+/HBO tiers) will depend on whether they also accept FairPlay for Safari-like user agents. A Safari-identical UA may help with sniffing, but it is not a guarantee.
- Expect DRM to be a support burden. Test Netflix, Disney+, Max, Spotify and tv.apple.com on each macOS release.

### Gaps
- No primary source confirms which streaming services work in a vanilla macOS AppKit WKWebView in late 2026, or whether Apple gates FairPlay HDCP/4K for non-Safari clients.
- No evidence of a required DRM entitlement either way.

## 5. Apple Pay on the web in WKWebView (macOS)

### Takeaway
Apple Pay in WKWebView came to iOS in iOS 13. It was originally disabled if any `WKUserScript` or `evaluateJavaScript` was used, and that restriction was lifted in iOS 16 (Safari 16). On macOS, a WebKit bug filed in October 2024 reports that WKWebView does not support Apple Pay at all, even when meeting iOS's criteria. It was still open (NEW) as of the last snippet.

### Cited Findings
- iOS 13: WKWebView supports Apple Pay only if no `WKUserScript` is attached and no `evaluateJavaScript` has run. Injecting a user script deliberately disables Apple Pay (search snippet) — [WebKit Bug 211826](https://bugs.webkit.org/show_bug.cgi?id=211826); [Apple Forums 696572 ("Unable to run user agent scripts because this document has previously accessed Apple Pay")](https://developer.apple.com/forums/thread/696572)
- iOS 16 lifted the script-injection restriction (Safari 16 release notes, as cited secondarily). Developers confirm `evaluateJavaScript` coexists with Apple Pay since iOS 16 — [Stack Overflow mirror](https://kiwix.lema.org/stackoverflow.com_en_all_2023-11/questions/44190343/applepay-on-wkwebview)
- Third-party iOS browsers gained Apple Pay in the iOS 16 betas — [MacRumors, Aug 2022](https://www.macrumors.com/2022/08/01/third-party-browsers-to-support-apple-pay/)
- macOS: "macOS WKWebView does not support Apple Pay" (tested on macOS 14 and 15) even when meeting the iOS criteria. Status NEW — [WebKit Bug 282078](https://bugs.webkit.org/show_bug.cgi?id=282078); [list mirror](https://lists.webkit.org/pipermail/webkit-unassigned/2024-October/1191953.html)

### Inferences
- Treat Apple Pay as unavailable in Kestrel on macOS unless testing on macOS 26 shows otherwise. Sites will fall back to card or "Pay with iPhone" flows only where the site offers them.

### Gaps
- No confirmation of any macOS 26 change; could not open the bug page itself.

## 6. Default browser on macOS

### Takeaway
No Apple capability is needed on macOS. Declare `CFBundleURLTypes` with http/https and `CFBundleDocumentTypes` (HTML etc.). Then call `NSWorkspace.setDefaultApplication(at:toOpenURLsWithScheme:)` (macOS 12+) or the deprecated `LSSetDefaultHandlerForURLScheme`. The system shows its own consent prompt asynchronously. Apple DTS says both APIs fail with `permErr` (-54) from sandboxed apps (that statement was about the `tel` scheme). DuckDuckGo's code calls `LSSetDefaultHandlerForURLScheme("http")` and falls back to opening System Settings.

### Cited Findings
- `setDefaultApplication(at:toOpenURLsWithScheme:completion:)` is available on macOS 12.0+. "If a change requires user consent, the system asks for consent asynchronously before invoking the completion handler." — [Apple docs](https://developer.apple.com/documentation/appkit/nsworkspace/setdefaultapplication(at:toopenurlswithscheme:completion:).md)
- Apple DTS: `LSSetDefaultHandlerForURLScheme` is "not compatible with the App Sandbox". Calling the NSWorkspace API from a sandboxed app "fails with a generic error but ... it's -54 (permErr)" — [Apple Forums 800777](https://developer.apple.com/forums/thread/800777)
- DuckDuckGo's Info.plist declares `CFBundleURLTypes` with schemes `http` and `https`. It also declares document types: HTML Document (LSHandlerRank Default), Web archive (Default), PDF/PNG/JPEG/GIF/SVG/Text (Alternate), and Incomplete download (Owner) — [DDG Info.plist](https://raw.githubusercontent.com/duckduckgo/apple-browsers/main/macOS/DuckDuckGo/Info.plist)
- DDG `presentDefaultBrowserPrompt()` calls `LSSetDefaultHandlerForURLScheme("http" as CFString, bundleIdentifier)` and throws on a non-zero result. `openSystemPreferences()` opens the Appearance/Desktop & Dock pane as a fallback — [DDG DefaultBrowserPreferences.swift](https://raw.githubusercontent.com/duckduckgo/apple-browsers/main/macOS/DuckDuckGo/Preferences/Model/DefaultBrowserPreferences.swift)
- Chromium uses `setDefaultApplication` for "http" and "https" on macOS 12+ — [Chromium shell_integration_mac.mm](https://chromium.googlesource.com/chromium/src/+/main/chrome/browser/shell_integration_mac.mm)

### Inferences
- Setting http alone triggers the system "use X as default browser?" dialog, which also covers https. This is inferred from DDG passing only "http". For a MAS (sandboxed) Kestrel build, the API may fail. Provide a deep link to System Settings > Desktop & Dock > Default web browser as a fallback, as DDG does.

### Gaps
- Not verified whether the http/https consent dialog works from a sandboxed app (DTS's statement was about `tel`). DDG's MAS build uses the same code with a fallback, which suggests it is at least unreliable.

## 7. Distribution: Mac App Store vs Developer ID; sandbox; notarization; Sparkle; how others ship

### Takeaway
Developer ID plus notarization plus Sparkle 2 is the path of least resistance and is what DuckDuckGo's direct build uses. A MAS build is possible (DDG ships one). It needs App Sandbox with downloads, user-selected-file, camera, mic, location and print entitlements, plus temporary exceptions (e.g. reading other browsers' profiles for import). Sandboxing complicates setting the default browser, native messaging and helper processes. Orion ships direct from kagi.com.

### Cited Findings
- DDG direct build entitlements: no app-sandbox. Includes public-key-credential, `system-extension.install` (VPN), time-sensitive notifications, app groups, camera, audio-input, network.client, location, and keychain-access-groups — [DDG DuckDuckGo.entitlements](https://raw.githubusercontent.com/duckduckgo/apple-browsers/main/macOS/DuckDuckGo/DuckDuckGo.entitlements)
- DDG MAS build entitlements: `app-sandbox`, `files.downloads.read-write`, `files.user-selected.read-write`, `print`, camera, audio-input, location, network.client, `networking.networkextension` (packet-tunnel/app-proxy), and `temporary-exception.files.home-relative-path.read-only` for Chrome/Brave/Firefox/Edge/Vivaldi/Opera/Arc/etc. profile folders (for import) and `com.apple.dock.plist`. Also `temporary-exception.mach-lookup.global-name` for its background agents — [DDG DuckDuckGoAppStore.entitlements](https://raw.githubusercontent.com/duckduckgo/apple-browsers/main/macOS/DuckDuckGo/DuckDuckGoAppStore.entitlements)
- DDG's direct build uses Sparkle: Info.plist has `SUFeedURL`, `SUPublicEDKey`, `SUEnableAutomaticChecks=true` and `SUScheduledCheckInterval=10800` (3 h) — [DDG Info.plist](https://raw.githubusercontent.com/duckduckgo/apple-browsers/main/macOS/DuckDuckGo/Info.plist)
- Sparkle license: MIT-style permissive license (copyright Andy Matuschak, Elgato, Kornel Lesiński, Mayur Pawashe and others; "Permission is hereby granted, free of charge...") — [Sparkle LICENSE](https://raw.githubusercontent.com/sparkle-project/Sparkle/2.x/LICENSE)
- Sparkle 2 supports sandboxed apps through XPC services (needed only for sandboxed apps). Updates are signed with EdDSA (ed25519) using `./bin/sign_update`. Apps should be Developer ID-signed. Hardened Runtime library validation is required for notarization — [Sparkle docs: Basic Setup](https://sparkle-project.org/documentation/); [Sparkle: Publishing](https://sparkle-project.org/documentation/publishing/); [Sparkle: Upgrading](https://sparkle-project.org/documentation/upgrading/)
- Passing the private key with `sign_update -s` is deprecated as insecure (2.2.2). Sparkle 2.6.2 fixed a vulnerability that allowed bypassing (Ed)DSA checks, so use 2.6.2 or later — [Sparkle: Security & reliability](https://sparkle-project.org/documentation/security-and-reliability/); [Sparkle discussion #2551](https://github.com/sparkle-project/Sparkle/discussions/2551)
- Orion for macOS: download an installer from Kagi. iOS is on the App Store. Orion 1.0 for Mac launched Nov 2025. A third-party tracker lists Sparkle as Orion's updater (unverified) — [Kagi Help: Quick Start](https://help.kagi.com/orion/getting-started/quick-start.html); [Kagi blog: Orion 1.0](https://blog.kagi.com/orion); [MacRumors, Nov 2025](https://www.macrumors.com/2025/11/27/kagi-orion-webkit-based-privacy-browser-mac/)
- A Developer ID Chromium-based browser (Akari) holds the "Default Web Browser" capability and uses Developer ID plus notarization — [Apple Forums 852550](https://developer.apple.com/forums/thread/852550)

### Inferences
- Recommended for Kestrel: Developer ID + Hardened Runtime + notarization + Sparkle 2 (EdDSA, appcast over HTTPS) as the primary channel, with an optional MAS SKU later. Entitlement requests (public-key-credential) work for Developer ID, as DDG and the Akari thread show.
- Sandbox pain points for a MAS browser: (a) default-browser API may fail; (b) file access outside Downloads needs a user-selected NSOpenPanel; (c) native-messaging hosts for extensions (e.g. password managers) cannot be freely spawned or looked up without temporary exceptions; (d) importing other browsers' data needs temporary exceptions that App Review must accept (DDG got these).
- Chrome and Firefox distribute DMGs directly with their own updaters, and Arc is direct-download. This is general knowledge, not verified this session.

### Gaps
- Not verified: Chrome's Keystone / Firefox updater details, Arc's updater (believed to be Sparkle), whether Orion is also on the Mac App Store (one French article claims it is; not confirmed).
- No Apple statement found on App Review policy for third-party browser apps on macOS (e.g. extension loading).

## 8. Web Inspector and other notable WKWebView APIs; Web Push

### Takeaway
`isInspectable` (macOS 13.3 / iOS 16.4) is false by default for apps built with newer SDKs. When set, the web view appears in Safari's Develop menu. A third-party browser cannot embed Safari's Web Inspector in-app through public API; users inspect through Safari. Web Push does not work in WKWebView-based apps (Apple DTS), which is a significant feature gap compared with Safari.

### Cited Findings
- `isInspectable` is available on macOS 13.3 / iOS 16.4 / tvOS 16.4. It defaults to false. Inspection happens from Safari's Develop menu. Setting it to false during an active session closes the inspector. Apps built with older SDKs keep the old behavior (inspectable when debug-built from Xcode). The KVO `developerExtrasEnabled` approach is no longer needed — [Apple: Enabling inspecting content in your apps](https://developer.apple.com/documentation/safari-developer-tools/enabling-inspecting-content-in-your-apps.md); [Apple: isInspectable](https://developer.apple.com/documentation/webkit/wkwebview/isinspectable.md); [WebKit blog 13936](https://webkit.org/blog/13936)
- Apple DTS: "Web Push Notifications will not work in apps with a WKWebView. You can use native push notifications with an app that also happens to have a WKWebView, but not Web Push." Service workers themselves do run in WKWebView (search snippet) — [Apple Forums 760767](https://developer.apple.com/forums/thread/760767)
- Declarative Web Push test pages appear to fail in WKWebView too (2025 report) — [W3C public-webapps-github, Jul 2025](https://lists.w3.org/Archives/Public/public-webapps-github/2025Jul/0553.html)
- DDG requests `com.apple.developer.usernotifications.time-sensitive`, which points to native notifications rather than web push — [DDG DuckDuckGo.entitlements](https://raw.githubusercontent.com/duckduckgo/apple-browsers/main/macOS/DuckDuckGo/DuckDuckGo.entitlements)

### Inferences
- Kestrel can support the in-page Notification API by bridging to `UNUserNotificationCenter` (via script message handler) while a tab is open. True background Web Push (service worker push while closed) is not achievable with public API.
- An in-app "Inspect Element" can only redirect users to Safari > Develop. Private SPI (`_WKInspector`) exists but is not appropriate for MAS. (Inference; not verified.)

### Gaps
I could not verify the following APIs in this session (no fetches). They are listed from prior knowledge as leads to confirm on developer.apple.com, not as cited facts:
- `WKWebView.find(_:configuration:completionHandler:)` / `WKFindConfiguration` (believed macOS 11+), plus the `NSTextFinder`-based find bar (`findInteraction` is iOS 16+ only).
- `WKWebView.printOperation(with:)` (believed macOS 11+).
- `WKPreferences.isElementFullscreenEnabled` (believed macOS 12.3+ / iOS 15.4+).
- `WKDownload` and `WKNavigationDelegate` download callbacks (believed macOS 11.3+), including `resumeDownload(fromResumeData:)`.
- `WKUIDelegate.webView(_:requestMediaCapturePermissionFor:initiatedByFrame:type:decisionHandler:)` (believed macOS 12+); the app still needs camera/mic usage strings and entitlements (DDG has `device.camera` / `device.audio-input`).
- `WKUIDelegate.webView(_:runOpenPanelWith:initiatedByFrame:completionHandler:)` (macOS 10.12+) for `<input type=file>`.
- Picture-in-Picture: `WKPreferences.isElementFullscreenEnabled` and the PiP behavior of `<video>` in a macOS WKWebView. Whether third-party WKWebView apps get Safari's PiP button is unverified.
- WebExtensions in WKWebView: `WKWebExtension` / `WKWebExtensionController` (announced for iOS 18.4 / macOS 15.4) is not covered here; likely another researcher's scope.
