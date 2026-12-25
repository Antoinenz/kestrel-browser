# 00 - Vision

## One-sentence pitch

Safari's engine and efficiency, with the interface and responsiveness of a Chromium browser.

## Goals

1. **Instant new tab.** Shortcut -> new tab appears -> typing goes into the omnibox on the same frame. No animation gating input.
2. **Seamless tab switching.** Switching to a sleeping tab shows its last-seen content immediately; the live page swaps in as soon as it is ready.
3. **Sleep policy that respects the user.** Tabs are discarded because the system needs memory, not because a timer fired five minutes after opening them.
4. **Familiar, well-placed UI.** Tab strip and omnibox where Chromium users expect them. Sensible menu bar.
5. **Profiles that behave.** Isolated cookies/storage per profile, simple to create and switch.
6. **Stay efficient.** Keep WebKit's RAM and battery advantage. Do not add background work that erodes it.
7. **DuckDuckGo search done well.** It is the default engine, with live suggestions and `!bangs`. Local history shows at once and never waits for the network. Suggestions are off in private windows, and there is a setting to turn them off everywhere.
8. **Polish over breadth.** Pixel-correct, no glitches, text correctly centred. A smaller feature set done cleanly beats a long list done badly (see Orion feedback below).

## Non-goals (v1)

- **Split view.** Rarely used by the target user. Workflow substitute: tear a tab out into its own window and use macOS window snapping, which also allows independent tab switching on each side. The architecture should not make split view impossible later (see 01-architecture), but it is not built.
- Heavy theming / hyper-customisation.
- Chromium extension compatibility in general. Only what the target user depends on (see 05).
- Built-in password manager. Proton Pass handles passwords and its own passkeys.
- Other platforms. v1 is macOS only, but the logic lives in a portable Rust core so Windows and Linux stay possible later (see 01-architecture).
- Vertical tabs. The tab strip is horizontal first; vertical support comes later, so the tab model must not assume a layout.
- Own DevTools UI. Use Safari's Web Inspector (see 01).

## Lessons from browsers already tried

- **Orion (WebKit):** the project as a whole was liked (the author clarified they meant the app/project, not a specific feature; Orion has no feature named "projects"). Execution was buggy: text not vertically centred, visual glitching. Takeaway: rendering quality is a feature. Use system text controls, avoid hand-rolled text layout, test across display scales and appearances.
- **Helium (Chromium):** loved. Takeaway: this is the UX benchmark. It is Chromium-based, so it is not the performance-oriented target, but its look and feel is the reference for the tab strip and omnibox behaviour.
- **Safari:** efficient but slow to feel responsive; menu bar and search bar placement are poor; profiles are awkward.

## Design principles

1. **Native first.** AppKit views and system text rendering. Custom drawing only where there is a clear reason.
2. **Never block input on animation.** Animations are cosmetic and must not delay focus or typing.
3. **Show something, always.** If the real content is not ready, show the last known content (snapshot) rather than a blank page.
4. **Policy is ours.** Anything WebKit lets us control (when to discard, what to pre-warm) is decided by explicit, tunable policy.
5. **Measure.** Speed, memory and idle CPU have limits that builds are checked against, next to Safari and Chrome on the same Mac. Every performance claim in these docs is a hypothesis until measured in the spike (doc 10).
