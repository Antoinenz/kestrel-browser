# 07 - Risks and open questions

Ranked roughly by how badly they could derail the project. Re-ranked after the research in [11](11-research-findings.md). WebKit behaviour cited is from WebKit `main`, not shipping macOS.

## High

1. **Proton Pass may not fully work under `WKWebExtension` in a third-party host.** Much smaller since Spike 1 ([results](spike-results.md)): uBOL blocks, and Proton Pass starts, answers its login page and shows its popup. Sign-in, filling and passkeys still need a hands-on test. Passkeys are less of a worry than before: Proton handles them itself via a MAIN-world script (no Apple entitlement), though cross-origin passkeys are a plausible failure. Fallbacks in doc 05.
2. **Scope creep: "build a browser".** Mitigation: strict v1 scope (doc 06), vendor DuckDuckGo's Apache-2.0 extension host and leaf packages (doc 08).
3. **UI quality bar.** The reference failure was Orion's visual glitches. Mitigation: AppKit + system text controls, screenshot tests, 1x/2x and light/dark.

## Medium

4. **Platform gaps in WKWebView apps (now known):**
   - **Web Push unsupported** (Apple DTS); open tabs only via a Notification API bridge.
   - **Apple Pay unsupported** on macOS WKWebView per an open bug (282078); nothing found for macOS 26.
   - **DRM unreliable** (Netflix errors, black screens reported in Orion; FairPlay missing under Catalyst); no public DRM entitlement found. Test per service per macOS release.
   - **System password AutoFill unreliable** in macOS WKWebView; rely on the extensions.
   - **System passkeys** need the restricted `public-key-credential` entitlement (Account Holder request, weeks of lead time). Fallback only, since Proton handles its own. Not obtainable on a free Apple Developer account, so deferred.
5. **Mac App Store is a poor fit.** Sandbox vs native messaging, default-browser registration (`setDefaultApplication` reported to fail with -54), and private SPI review risk. Plan direct distribution. The author has a free Apple Developer account: no Developer ID, notarisation or restricted entitlements, so releases are source builds or unsigned binaries (doc 12, section 11).
6. **Snapshot and wake reliability.** `takeSnapshot` omits WebGL/video; hidden-view behaviour on shipping macOS unknown; `interactionState` reloads the page and its fidelity after process death is unknown. Capture-before-hide design avoids the worst case.
7. **What actually causes Safari's blank wake.** Safari's discard policy is undocumented and the "~10 s decoded-image discard" claim is unconfirmed. The snapshot overlay helps in any case; the pre-wake budget needs measuring.
8. **WKWebExtension fragility.** DuckDuckGo needs page-stub scripts, background-page recovery and a private match-pattern initializer; expect similar work and API churn across macOS releases.
9. **uBOL's macOS floor** may exceed 15.4 (Safari manifest); and DNR compile time is unmeasured.

## Low

10. **Site compatibility.** Inherits WebKit's behaviour; user-agent override helps a little.
11. **Licensing.** Proton Pass/uBOL are GPL-3.0 (fine as separate data for personal use; bundling is a counsel question). SafariConverterLib is GPL-3.0, compatible with Kestrel's own GPL-3.0. See doc 08 and 12.
12. **Process-model changes.** `WKProcessPool` is deprecated. WebKit's process limit (400) is not the real constraint; memory is.
13. **Trademark** on the name is unchecked (doc 09).

## Open questions (owner decisions are in doc 12)

- Resolved by the owner: GPL-3.0; a horizontal tab strip first, vertical later; Orion "projects" was not a feature, new tab defaults to `Cmd+T` as a setting, personal use first with public release possible (unsigned or self-compiled), and a free Apple Developer account (doc 12, section 14).
- Questions only a Mac can answer: [doc 11, section 7](11-research-findings.md#7-questions-only-a-mac-can-answer).
