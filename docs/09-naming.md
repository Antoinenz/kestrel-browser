# 09 - Naming

Brief: a fast, light, native-feeling browser built on WebKit. Name should be short, easy to type in an omnibox, not already a well-known browser.

> None of these have been checked for trademark, App Store, domain, or GitHub conflicts. Do a search before committing. Existing browser names to avoid: Orion, Arc, Helium, Zen, Brave, Opera, Vivaldi, Safari, Edge, Chrome, Firefox, Min, Sigma, Dia, Ladybird.

**Status: Kestrel is the chosen working name, pending a trademark check** (GitHub, App Store, domains and trademark databases; see the checklist below). The rest of this doc is the original candidate list.

## Changing the name later

The name is not final (owner, 2026-12-25), so a rename has to stay a small job:

- **Code never uses the name.** Crates are `browser-core` and `browser-ffi`; types, files, settings keys and log categories are neutral too. Only docs may say Kestrel.
- **The app's name lives in one file**, `apps/mac/Config/Name.xcconfig` (name, website, copyright line). Interface text gets it through a placeholder, so translations never contain it.
- **The bundle identifier does not contain it either:** `com.antoinenz.browser`. macOS ties site data, extension data, permissions and the default-browser choice to that identifier, so it has to survive a rename. The data folder is named after the identifier, not the app.
- **The icon** is one `.icon` bundle called `AppIcon`.

A rename is then: edit that file, swap the icon, rename the repo, replace the word in the docs. Do it before the first public release if possible; people's habits and links are harder to change than the code. The apps in `spikes/` ignore these rules because they are thrown away.

## Candidates

| Name | Rationale |
| --- | --- |
| **Weft** | In weaving, the weft threads cross the warp to make the web. A quiet nod to WebKit. Short, distinctive |
| **Kestrel** | Small falcon that hovers in place, fast and light. Suggests speed and efficiency |
| **Petrel** | Light seabird that skims the surface. Speed and lightness |
| **Tern** | Short, easy to type, agile bird known for long efficient flights (efficiency) |
| **Brisk** | Says "fast" directly; may be too generic to protect |
| **Hush** | Quiet, low resource use, low battery/noise. Possible conflicts with existing products |
| **Wick** | Short; hints at WebKit and "quick". Candle metaphor is a bit off-theme |
| **Plume** | Light and feather-like; clean aesthetic |
| **Cairn** | Stacked stones marking a trail, i.e. tabs and a path; calm and solid |
| **Gust** | Quick movement, light. Possibly too close to existing products |

## Shortlist (opinion)

1. **Weft** - best story (WebKit/weaving), short, ownable.
2. **Kestrel** - strongest "fast and efficient" brand, memorable.
3. **Tern** - shortest and easiest to type.

## Checklist before choosing

- [ ] Search GitHub, App Store, and the web for existing apps of the same name
- [ ] Check domains (`.com`, `.app`, `.dev`) and social handles
- [ ] Check trademark databases for software/browser classes
- [ ] Say it aloud and type it into an address bar: `weft` / `kestrel`
- [ ] Rename as described above
