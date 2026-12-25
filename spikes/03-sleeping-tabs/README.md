# Spike 3: sleeping tabs

Throwaway test app: can a sleeping tab show its last picture at once and come back without a blank frame? Results are in [spike-results.md](../../docs/spike-results.md).

It is also the first window with Helium's measured sizes and colours (Classic layout, light and dark).

```sh
./build.sh
open build/Spike3.app                                    # use it by hand
build/Spike3.app/Contents/MacOS/Spike3 --check-state     # what a page keeps, what a picture costs
build/Spike3.app/Contents/MacOS/Spike3 --check-wake      # films the window and looks for blank frames
build/Spike3.app/Contents/MacOS/Spike3 --check-sites     # sleep and wake six real sites
build/Spike3.app/Contents/MacOS/Spike3 --check-newtab    # where the time of a new tab goes
```

The checks stay behind other windows. Only `--check-keys` needs the keyboard. `--check-wake` needs the display on; add `article`, `heavy` or `app` for one page. A folder after `--check-look` or `--check-state` saves pictures there.

## By hand

1. Open a few pages and scroll down in each.
2. Right-click a tab and choose "Sleep Other Tabs" (or Option-Shift-Command-S). Sleeping tabs turn pale.
3. Click a sleeping tab. Its last picture is there at once and turns into the live page.
4. Rest the pointer on a sleeping tab for a moment, then click. It should already be live.
