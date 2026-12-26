# Docs

Start with [spike-results.md](spike-results.md) for what is known to work, and [12-implementation-plan.md](12-implementation-plan.md) for the plan.

| Doc | Contents |
| --- | --- |
| [00-vision.md](00-vision.md) | Goals, non-goals, design principles |
| [01-architecture.md](01-architecture.md) | Stack, components, data model |
| [02-instant-new-tab.md](02-instant-new-tab.md) | How to make new tabs feel instant |
| [03-tab-sleep-and-snapshots.md](03-tab-sleep-and-snapshots.md) | Sleep policy, snapshot overlay, pre-wake |
| [04-profiles.md](04-profiles.md) | Profiles / data stores, optional tab groups |
| [05-extensions-and-blocking.md](05-extensions-and-blocking.md) | Proton Pass, uBlock Origin Lite, fallbacks |
| [06-scope-and-roadmap.md](06-scope-and-roadmap.md) | MVP, milestones, what is deferred (split view) |
| [07-risks-and-open-questions.md](07-risks-and-open-questions.md) | What could sink this, what to verify first |
| [08-prior-art-and-reusable-code.md](08-prior-art-and-reusable-code.md) | Projects to study or borrow from, licensing cautions |
| [09-naming.md](09-naming.md) | Name candidates |
| [10-spike-plan.md](10-spike-plan.md) | Spikes (extensions first) and the measurements that decide go/no-go |
| [11-research-findings.md](11-research-findings.md) | Resolved research answers, marked Confirmed / Likely / Unknown, and what only a Mac can answer |
| [12-implementation-plan.md](12-implementation-plan.md) | Build-vs-fork decision, package layout, tab lifecycle, milestones, owner decisions |
| [13-helium-features.md](13-helium-features.md) | What Helium has, and what Kestrel does with each feature |
| [14-releases.md](14-releases.md) | Version numbers, how a release is made, how the app updates itself |
| [15-sync.md](15-sync.md) | Sync between devices through a server that cannot read anything, and feedback |
| [spike-results.md](spike-results.md) | What was measured on a real Mac |

## Why this exists

| What Safari gets right | What Safari gets wrong | What Chrome-style browsers get right |
| --- | --- | --- |
| WebKit efficiency, battery, RAM | New-tab animation delays typing | Instant `new tab -> type` |
| Clean look | Background tabs sleep too soon and wake to a blank page | Predictable tab behaviour |
| Native media / system integration | Awkward menu bar, search bar placement, profiles | Familiar tab strip + omnibox, usable profiles |

Prior attempts that didn't work: **Orion** (WebKit; buggy, text off-centre, visual glitches) and **Helium** (loved the UX, but Chromium-based so not the efficiency target).

## Research material

[`reports/`](../reports) and [`research_notes/`](../research_notes) hold the raw research behind docs 11 and 12, with links to the sources.

## A note on certainty

Docs 00 to 10 were written without a Mac. The desk research in doc 11 read WebKit's `main` branch, not the macOS that ships, and ran nothing. Where [spike-results.md](spike-results.md) disagrees with an earlier doc, believe the spikes. Anything still marked "verify" or "Unknown" has not been tested.
