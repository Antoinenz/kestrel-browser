# Kestrel

A macOS browser that pairs an interface modelled on **[Helium](https://helium.computer)** (calm, compact, quick) with the **WebKit engine** (low RAM, low battery use, native media decode), plus a handful of tricks that make it feel instant.

> Status: the spikes are done and a first version of the app runs. The core is in `crates/`, the Mac app in `apps/mac` (`./build.sh` there builds it; needs Xcode, Rust and XcodeGen). The apps in `spikes/` were throwaway tests. Start with [`docs/spike-results.md`](docs/spike-results.md) and [`docs/12-implementation-plan.md`](docs/12-implementation-plan.md).

## Why this exists

| What Safari gets right | What Safari gets wrong | What Chrome-style browsers get right |
| --- | --- | --- |
| WebKit efficiency, battery, RAM | New-tab animation delays typing | Instant `new tab -> type` |
| Clean look | Background tabs sleep too soon and wake to a blank page | Predictable tab behaviour |
| Native media / system integration | Awkward menu bar, search bar placement, profiles | Familiar tab strip + omnibox, usable profiles |

Prior attempts that didn't work: **Orion** (WebKit; buggy, text off-centre, visual glitches) and **Helium** (loved the UX, but Chromium-based so not the efficiency target).

## Docs

| Doc | Contents |
| --- | --- |
| [00-vision.md](docs/00-vision.md) | Goals, non-goals, design principles |
| [01-architecture.md](docs/01-architecture.md) | Stack, components, data model |
| [02-instant-new-tab.md](docs/02-instant-new-tab.md) | How to make new tabs feel instant |
| [03-tab-sleep-and-snapshots.md](docs/03-tab-sleep-and-snapshots.md) | Sleep policy, snapshot overlay, pre-wake |
| [04-profiles.md](docs/04-profiles.md) | Profiles / data stores, optional tab groups |
| [05-extensions-and-blocking.md](docs/05-extensions-and-blocking.md) | Proton Pass, uBlock Origin Lite, fallbacks |
| [06-scope-and-roadmap.md](docs/06-scope-and-roadmap.md) | MVP, milestones, what is deferred (split view) |
| [07-risks-and-open-questions.md](docs/07-risks-and-open-questions.md) | What could sink this, what to verify first |
| [08-prior-art-and-reusable-code.md](docs/08-prior-art-and-reusable-code.md) | Projects to study or borrow from, licensing cautions |
| [09-naming.md](docs/09-naming.md) | Name candidates |
| [10-spike-plan.md](docs/10-spike-plan.md) | Spikes (extensions first) and the measurements that decide go/no-go |
| [11-research-findings.md](docs/11-research-findings.md) | Resolved research answers, marked Confirmed / Likely / Unknown, and what only a Mac can answer |
| [12-implementation-plan.md](docs/12-implementation-plan.md) | Build-vs-fork decision, package layout, tab lifecycle, milestones, owner decisions |
| [13-helium-features.md](docs/13-helium-features.md) | What Helium has, and what Kestrel does with each feature |
| [spike-results.md](docs/spike-results.md) | What was measured on a real Mac |

## Research material

`reports/` and `research_notes/` hold the raw research behind docs 11 and 12 (the full report and the supporting notes, with source links). Docs 11 and 12 summarise them.

## License

GPL-3.0, Copyright (C) 2026 Antoine Rossi. See [LICENSE](LICENSE).

## A note on certainty

Docs 00-10 were written without a Mac or Xcode. A later desk-research pass ([11](docs/11-research-findings.md)) resolved many "verify" items, but it read WebKit `main`, not shipping macOS, and nothing was run. Anything marked "verify" or "Unknown" still needs testing on a Mac.
