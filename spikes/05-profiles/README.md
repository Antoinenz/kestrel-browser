# Spike 5: profiles

Throwaway test app: is a `WKWebsiteDataStore` for each profile good enough, and how does WebKit's disk cache behave? Results are in [spike-results.md](../../docs/spike-results.md).

There is nothing to look at. Each check prints what it finds. The test pages come from inside the app on port 47655, which must be free. Windows stay behind all others and never take the keyboard.

```sh
./build.sh
s=build/Spike5.app/Contents/MacOS/Spike5
$s --check-isolation     # what two profiles, private stores and the default store share
$s --check-relaunch      # what is left after quitting, also when the app is killed (5 min)
$s --check-private       # does a private store write to disk?
$s --check-extensions    # storage and cookies of an extension in two profiles, with a small test extension
$s --check-ubol          # start time and memory of uBlock Origin Lite in two profiles (8 min, heavy)
$s --check-proton        # does Proton Pass start in two profiles? Not signed in
$s --check-teardown      # removing a profile, and when that is possible
$s --check-leftovers     # temporary copies that outlive a removed profile
$s --check-first-call    # crashes on purpose, see the results
$s --check-cost          # time and memory of one more profile (3 min)
$s --check-keys          # master keys for WebCrypto
$s --check-typed         # when a saved session has the text typed into a form
$s --check-cache         # what is asked again, with different caching headers (5 min)
$s --check-cache-limit   # writes about 1 GB to find the size limit (6 min)
$s --check-archive       # web archives against the disk cache, also with five real sites
```

`NOTES=1` prints every step. `PICTURES=/some/folder` with `--check-archive` saves pictures of the pages. The checks start the app again as `--step ...` to test what a restart keeps, and need uBlock Origin Lite and Proton Pass in `/Applications`.

Afterwards, remove everything the app stored:

```sh
$s --clean
id=com.antoinenz.kestrel.spike5
rm -rf ~/Library/{WebKit,Caches,HTTPStorages}/$id ~/Library/HTTPStorages/$id.binarycookies
rm -rf "$(getconf DARWIN_USER_TEMP_DIR)"*$id* "$(getconf DARWIN_USER_CACHE_DIR)"*$id*
```

macOS refuses to delete three empty `com.apple.WebKit.*` folders in the temporary folder. That is fine.
