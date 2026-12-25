# Spike 4: short memory and crashed pages

Throwaway test app: which tab sleeps when memory is short, which tabs must never sleep, and what happens when a page's process dies. Results are in [spike-results.md](../../docs/spike-results.md).

It is the app from [Spike 3](../03-sleeping-tabs/) with other checks. The choice of tab is in the Rust core (`crates/browser-core/src/sleep.rs`).

```sh
./build.sh
open build/Spike4.app                                          # use it by hand
build/Spike4.app/Contents/MacOS/Spike4 --check-crash           # ends page processes, hidden and visible
build/Spike4.app/Contents/MacOS/Spike4 --check-protect         # which pages count as in use; add --details
build/Spike4.app/Contents/MacOS/Spike4 --check-policy          # the order in which tabs go to sleep
build/Spike4.app/Contents/MacOS/Spike4 --check-spare           # a spare web view that is needed again at once
build/Spike4.app/Contents/MacOS/Spike4 --check-background 30   # leaves five real sites alone for 30 minutes
```

The checks stay behind other windows. None of them fills the memory: the shortage is only simulated. `--check-background` needs the display on when the time is up, or it cannot count blank frames.
