# Spike results

Measured results for the spikes in [10-spike-plan.md](10-spike-plan.md). Newest section last. Unlike docs 00-12, everything here was run on a real Mac.

## Preflight (2026-12-25)

**Machine:** MacBook Air M1, 8 GB RAM, macOS 27.0.1 (26A434), Xcode 27.3, Swift 6.4.4, free-account Apple Development certificate, about 14 GB of free disk.

**Method:** a small command-line program built for macOS 15.4 that creates a `WKWebExtension` from each extension already installed for Safari and prints its manifest errors. Nothing was loaded into a controller, so no extension code ran.

| Extension | `init(appExtensionBundle:)` | `init(resourceBaseURL:)` on `Contents/Resources` | Manifest errors |
| --- | --- | --- | --- |
| Proton Pass 1.45.0 | parses | parses | none |
| uBlock Origin Lite 2026.1218.1630 (52 rulesets) | parses | parses | none |

What this settles:
- WebKit on macOS 27 accepts another vendor's installed `.appex` at the parsing step. Whether it runs is still open.
- Neither extension has to be built from source for Spike 1. The installed copies hold the built files, and uBOL also publishes a `safari.zip` with each release.
- uBOL declares Safari 18.6 as its minimum, which shipped alongside macOS 15.6. Whether `WKWebExtension` enforces that value is untested.

Limits of this machine:
- It only runs macOS 27, so the 15.4 floor cannot be tested here.
- 8 GB of RAM suits the memory-pressure tests, but says nothing about `.warning` on large-RAM Macs.
- Free disk is tight for a DuckDuckGo or Proton WebClients checkout and build.

Still open for Spike 1: everything at runtime (background start, Proton login, autofill, passkeys, native messages, uBOL blocking, rule compile time).
