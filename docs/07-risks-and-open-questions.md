# 07 - Risks and open questions

Ranked roughly by how badly they could derail the project.

## High

1. **Proton Pass (especially passkeys) may not work through `WKWebExtension`.** If it cannot, the browser is not daily-drivable for this user. Validate in the spike before investing in polish. Fallbacks in doc 05.
2. **Scope creep: "build a browser".** The long tail (popups, auth, downloads, edge-case media) is where hobby browsers die. Mitigation: strict v1 scope (doc 06), borrow aggressively (doc 08), dogfood early.
3. **UI quality bar.** The reference failure was Orion's visual glitches. Mitigation: AppKit + system text controls, screenshot tests, test across scales/appearances.

## Medium

4. **Safari-only integrations** third-party WebKit apps may lack or need entitlements for. Candidates to check against Apple docs: DRM streaming (e.g. FairPlay for Netflix-class sites), Apple Pay on the web, platform passkeys / iCloud Keychain, Safari-specific autofill, iCloud Tabs, and similar. Unknown; verify. For this user passwords/passkeys go through Proton Pass, so the platform-passkey question matters mostly as a fallback.
5. **Snapshot reliability.** `takeSnapshot` on off-screen or hidden views, and on heavy pages, may be blank or slow. The capture-on-switch-away design avoids the worst case; verify.
6. **What actually causes Safari's blank wake.** If the blank is caused by compositing/paint latency rather than a dead process, the snapshot overlay still helps, but the pre-wake budget changes. Characterise in spike.
7. **Site compatibility.** Inherits WebKit's behaviour; some Chrome-first sites will break. User-agent override can help in a few cases.
8. **uBlock Origin Lite compatibility** with `WKWebExtension`; fallback is native content rules with less power.

## Low

9. **Apple API churn.** `WKWebExtension` is relatively new; expect changes across macOS releases.
10. **Distribution.** Notarisation and a Developer ID certificate are needed to share outside the Mac App Store. Mac App Store sandboxing may constrain a browser; plan for direct distribution.
11. **Process-pool / process-model changes.** `WKProcessPool` is deprecated and no longer a lever for process control; do not design around it.

## Open questions to answer before or during the spike

- Exactly which Apple APIs/entitlements apply to default browsers on macOS (passkeys, DRM)?
- What does the user mean by "projects" and which parts are valuable? (doc 04)
- Preferred shortcut for new tab: `Cmd+T`, `Ctrl+T`, or both?
- Vertical or horizontal tab strip? (Request says Chromium-style tab bar, i.e. horizontal. Confirm.)
- Distribution intent: personal use only, or release to others? (Affects polish, update mechanism, signing.)
- Minimum macOS version to target.
