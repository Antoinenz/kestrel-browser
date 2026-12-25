# Spike 1: extensions

Throwaway test app: do Proton Pass and uBlock Origin Lite run in our own WebKit app? Results are in [spike-results.md](../../docs/spike-results.md).

It loads the copies installed for Safari from `/Applications` and changes nothing in them or in Safari. Needs Xcode's command-line tools.

```sh
./build.sh
open build/Spike1.app                                    # use it by hand
build/Spike1.app/Contents/MacOS/Spike1 --check-ubol      # blocking test, add --off for the baseline
build/Spike1.app/Contents/MacOS/Spike1 --check-proton    # start, page messaging, passkey script, popup
build/Spike1.app/Contents/MacOS/Spike1 --check-popup     # do the popups stay open?
build/Spike1.app/Contents/MacOS/Spike1 --check-visibility
```

`--fresh` keeps nothing between runs. A folder as the last argument saves pictures there. In zsh, pass each option as its own word: a quoted `"--check-ubol --off"` is one unknown option.

## By hand

1. Click the Proton Pass button, choose "Sign in with Proton" and sign in.
2. Open a site with a saved login and fill it in.
3. On `webauthn.io`, register a passkey, save it in Proton Pass, then authenticate with it.
4. Copy a password from the popup and paste it somewhere.

The app's own storage, including the Proton session, is in `~/Library/WebKit/com.antoinenz.kestrel.spike1`. Sign out and delete that folder when the spike is over. Native messages are logged by name only, because some carry login tokens.
