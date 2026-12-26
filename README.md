<div align="center">

<img src="design/icon/previews/stack.png" width="112" height="112" alt="Kestrel icon" />

# Kestrel

**A performance-oriented browser for power users and developers.**

Kestrel is new and changes quickly.

<!-- TODO: one in dark, too -->
<img src="docs/screenshots/light.png" width="800" alt="A window with four tabs, showing the Wikipedia article about the common kestrel" />

<sub>Photo in the article: Andreas Trepte, <a href="https://creativecommons.org/licenses/by-sa/2.5">CC BY-SA 2.5</a></sub>

</div>

## Is it for you?

Kestrel is designed to be lightweight and to give you full control.

It isn't built around security or reliability. If you want something that plays DRM content and has the best support for websites, get a Chromium-based browser like [Helium](https://helium.computer), which is absolutely great.

But if you want something that runs as efficiently as possible and makes the most of WebKit's optimisations, Kestrel might be for you.

## What it does

- New tabs open at once, and you can type straight away.
- Tabs you haven't used for a while sleep when memory is short. They show a picture of the page until it is back, at the place you left it.
- The address field knows your history and understands !bangs, on your Mac and without a detour. It searches DuckDuckGo, Google, Brave, Kagi and others, or an engine of your own.
- Windows and tabs come back after quitting. Private windows leave nothing behind.
- Tabs at the top or at the side.
- Pinned tabs, find in page, zoom, downloads.
- Extensions made for Safari, such as Proton Pass and uBlock Origin Lite.
- Bookmarks, and a history you can search and delete. Both can come from the browser you use now, and from Safari your open tabs and logins too.
- Profiles, such as one for work, each with its own windows, logins and extensions.
- It updates itself.

The interface follows Helium. The engine is WebKit, the one in Safari. The logic is written in Rust, with a thin layer of Swift and AppKit on top.

## Install

Needs a Mac with Apple silicon and macOS 15.4 or later.

1. Download the zip from [Releases](https://github.com/Antoinenz/kestrel-browser/releases/latest), open it, and move Kestrel to Applications.
2. Open Kestrel. macOS stops it the first time, because Apple hasn't checked it: that takes a paid developer account.
3. Go to System Settings > Privacy & Security, scroll down, and choose Open Anyway. This is needed once.

After that it looks for new versions by itself, checks that they are genuine, and puts them in place when you quit. Kestrel > Update Automatically turns that off.

## Build it yourself

Needs Xcode 27, [Rust](https://rustup.rs) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
cd apps/mac
./build.sh
open "build/Release/Kestrel Dev.app"
```

Your own build is called Kestrel Dev and keeps its own tabs and history, so it can run next to the released one.

[The docs](docs/README.md) explain how it works and why. [CHANGELOG.md](CHANGELOG.md) lists what changed.

## License

GPL-3.0, Copyright (C) 2026 Antoine Rossi. See [LICENSE](LICENSE), and [THIRD_PARTY.md](THIRD_PARTY.md) for what comes from others.
