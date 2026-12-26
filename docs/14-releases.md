# 14 - Releases and updates

## Making a release

1. Set `MARKETING_VERSION` in `apps/mac/Config/Version.xcconfig`. That is the only place with the version.
2. Add a `## <version>` section to `CHANGELOG.md`. People read it under What's New in the app and on the release page.
3. Commit, push, and wait for CI.
4. `git tag v0.1.0 && git push origin v0.1.0`

GitHub does the rest ([release.yml](../.github/workflows/release.yml)). It stops if the tag, the version and the changelog don't agree. Run the workflow by hand to try everything without publishing.

**Numbers.** `0.x.0` for new features, `0.x.y` for fixes, `1.0.0` once it is good enough to recommend to anyone. The build number is the number of commits, so it goes up by itself.

## Two apps

| | Kestrel | Kestrel Dev |
| --- | --- | --- |
| Made by | `release.sh`, on GitHub | `build.sh`, on any Mac |
| Bundle identifier | `com.antoinenz.browser` | `com.antoinenz.browser.dev` |
| Updates itself | Yes | No |
| Tabs and history | Its own | Its own |

They run side by side, so trying something out never touches the browser that is in daily use.

## How the app updates itself

15 seconds after the start and then every six hours, it fetches `update.json` and `update.json.sig` from the newest release. If the version there is newer, it downloads the zip, checks it, and unpacks it next to the app, on the same drive. An Update button appears in the toolbar. The new version goes in place when the user quits, or at once with Relaunch Now.

Nothing about the user is sent. GitHub sees the address the request comes from, as with any download.

**What is checked, in this order:**

1. `update.json` is signed with our Ed25519 key. The public half is `UPDATE_KEY` in `Name.xcconfig`.
2. The version is newer than this one, and runs on this macOS.
3. The zip has the checksum that `update.json` gives.
4. The app inside has the same bundle identifier and the promised version, so an old version with known holes can't pose as a new one.
5. Its code signature is intact.

Only then is the quarantine mark removed, which would otherwise make macOS refuse it.

**Swapping** is one step (`renamex_np` with `RENAME_SWAP`): the old and the new app change places, so there is no moment without an app. Who may do that depends on whose app it is:

| | What happens |
| --- | --- |
| The app belongs to this account | It changes places with the new version, wherever that was unpacked |
| It belongs to another account, and this one may write to the folder, as every administrator may to Applications | An app of someone else can't be moved out of its folder, only within it. So the new version first goes next to it under a hidden name (`.<app>.<id>.old`), and they change places there. The old version stays under that name until the account it belongs to opens the browser, because only that one can delete it |
| This account may not write to the folder | An administrator's password is needed. The app only asks after Relaunch Now, never while quitting. The new version waits in `/private/tmp` for that, because macOS keeps even administrators out of the folder for temporary files of an account. Afterwards the app belongs to the system |

If a group may write to the folder, the new version is shared with that group. So the second case only comes up once, whoever makes the next update.

Up to 0.6.0 the second case asked for a password, and then failed. Those copies have to be replaced by hand once.

**Quitting waits for a task** that writes everything down and puts the new version in place. So nothing may quit the app, or ask a question, from inside a task on the main actor: that task would wait for itself. `outsideOfTasks` is for this. Relaunch Now in 0.5.0 and before got stuck that way, after Check for Updates.

The checks for all of this, including updates that must be refused and another copy of the app where Relaunch Now is clicked, run with `"build/Debug/Kestrel Dev.app/Contents/MacOS/Kestrel Dev" --check-update`.

**Why not Sparkle?** It is good, but it is a framework with helper apps and its own windows. This is one file and uses only what macOS has.

## Keys

| What | Used for | If it is lost |
| --- | --- | --- |
| Ed25519 key | Signs `update.json` | Installed copies can never update again, everyone has to download by hand |
| Certificate `com.antoinenz.browser self-signed` | Signs the app, so that macOS sees the same app after an update and keeps permissions such as camera access | macOS asks for permissions again |

Both are repository secrets (`BROWSER_SIGNING_KEY`, `BROWSER_MACOS_CERT`, `BROWSER_MACOS_CERT_PASSWORD`), with a copy outside the repository. To change the Ed25519 key, first release a version that has the new public key and is signed with the old one.

The certificate is our own because Apple's Developer ID needs a paid account, and the free Apple Development certificate has its owner's email address in it. `release.sh` never uses the certificate from `Local.xcconfig`.

## If a release is bad

Delete nothing. Fix it, raise the version and release again: installed copies only ever go up. To stop more people from getting it in the meantime, mark the release before it as the latest on GitHub.
