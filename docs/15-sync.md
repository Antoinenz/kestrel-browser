# 15 - Sync

Bookmarks and history on all of a person's devices, through a server that cannot read them. Written 2026-12-26. Three crates: `crates/sync-core` (keys, encryption, merging, messages), `crates/sync-server` (the service) and `crates/browser-sync` ([in the browser](#in-the-browser)). All are built and tested. The server runs since 2026-12-26 and takes [reports about problems](#feedback); nobody can sign up yet, because it cannot send emails. Nobody from outside has looked at the design.

## The promise, and where it ends

The server stores sealed records and cannot open them: not its owner, not Cloudflare in front of it, not a thief with the database.

- **A weak password weakens this for one party.** Whoever has the database *and* the server's own secret (its owner, or someone who took over the machine) can try passwords, at a cost of 256 MB and about half a second each. A good password holds against that, `kestrel2026` does not. So passwords have at least 12 characters, and the texts must not promise more than this.
- **Someone who has only the database can not even try.** Backups count as "only the database", because the secret is not in them.
- **The app itself must be honest.** It comes from GitHub, signed, and never from this server.

## Decisions

| | In or out | Why |
| --- | --- | --- |
| [OPAQUE](https://www.rfc-editor.org/rfc/rfc9807) (RFC 9807), ristretto255, 3DH, SHA-512 | In | The server never sees the password, nor anything to guess it from without its secret. It also gives the device a key the server never has |
| SRP (Proton, 1Password, Ente) | Out | Older, and its verifier can be guessed from offline by whoever steals the database |
| A hash of the password as sign-in (Bitwarden, Firefox) | Out | The same, and the server sees something to guess from at every sign-in |
| Argon2id, 256 MiB, 3 passes, 1 lane | In | Four times the memory of RFC 9106's second choice; the same as libsodium's MODERATE. Fixed in the app: the server cannot ask for less |
| XChaCha20-Poly1305 for all sealing | In | Random nonces are safe for any number of records, and it is fast without special hardware. Only an [expired draft](https://datatracker.ietf.org/doc/draft-irtf-cfrg-xchacha/), but in libsodium since 2018 and used everywhere |
| AES-256-GCM-SIV (RFC 8452) | Out | Good too, but it solves reused nonces, which 24 random bytes already do |
| HKDF-SHA-256 (RFC 5869), HMAC-SHA-256 | In | One key per purpose, all from the account key |
| Public keys in accounts, for sharing or adding devices | Out | One person's data needs none. A server that can swap public keys is how [password managers were broken in 2026](https://www.usenix.org/conference/usenixsecurity26/presentation/scarlata) |
| Post-quantum | Only for feedback | Records and wrapped keys are symmetric with 256 bit, which a quantum computer does not threaten. Feedback is the one thing encrypted to a public key, so it uses a hybrid |
| [HPKE](https://www.rfc-editor.org/rfc/rfc9180) (RFC 9180) with X-Wing (ML-KEM-768 and X25519) | In, for feedback | Safe if either half holds. X-Wing is still a [draft](https://datatracker.ietf.org/doc/draft-connolly-cfrg-xwing-kem/), so every report starts with a version |
| [WebAuthn level 3](https://www.w3.org/TR/webauthn-3/) with PRF | In on the server, waits in the app | See [passkeys](#second-factor-and-passkeys) |
| [HTTP message signatures](https://www.rfc-editor.org/rfc/rfc9421) (RFC 9421), Ed25519 | In | Instead of a token that everyone on the way could use |
| Limits by secure hardware (Signal's SVR) | Out | It would stop the owner's guessing too, but needs enclaves and trust in their maker |
| A second secret next to the password (1Password), or only a code (Brave) | Later, as a choice | The strongest answer to weak passwords. Costs every new device a long code, so not by default |

What others taught us: [Firefox](https://mozilla.github.io/ecosystem-platform/explanation/onepw-protocol) wraps a random key, so a new password does not mean a new upload, but stretches the password too little. [Brave](https://github.com/brave/brave-browser/wiki/Brave-Sync-v2) has no accounts and no weak passwords, but its server sees kinds of records, times and device names. [Ente](https://ente.com/architecture/) is nearest to this design. The study of [Bitwarden, LastPass and Dashlane](https://www.usenix.org/system/files/conference/usenixsecurity26/sec26_prepub_scarlata.pdf) lists what to avoid: settings for stretching that come from the server, items not bound to their place, old formats kept alive, unproven public keys.

### Crates

The newest stable version of each, looked up on 2026-12-26.

| Crate | Version, released | State |
| --- | --- | --- |
| `opaque-ke` (Meta, used by WhatsApp) | 4.0.1, 2025-11-03 | NCC Group looked at 0.5 in 2021, fixed in 1.2; nobody has since. Follows RFC 9807. 5.0 is a pre-release with the newer RustCrypto crates; until then those are there twice |
| `chacha20poly1305` | 0.11.0, 2026-06-28 | RustCrypto. NCC Group looked at it in 2020 |
| `argon2` | 0.6.0, 2026-08-27 | RustCrypto. No audit; tested against the RFC's vectors |
| `hkdf`, `hmac`, `sha2`, `sha1` (codes only) | 0.13.0, 0.13.0, 0.11.3, 0.11.0, all 2026 | RustCrypto |
| `ed25519-dalek` | 3.0.0, 2026-07-06 | dalek. Quarkslab looked at an earlier version in 2019 |
| `hpke` | 0.15.3, 2026-12-13 | No paid audit, and neither has its `x-wing`. A mistake there would affect feedback, not accounts |
| `webauthn-rs` | 0.6.3, 2026-12-10 | Reviewed by SUSE. No longer needs OpenSSL. Server only |
| `getrandom`, `zeroize`, `data-encoding`, `unicode-normalization`, `serde`, `serde_json` | newest | Small and used everywhere | |
| `axum`, `tokio`, `rusqlite` | 0.8.9, 1.55.0, 0.44.0, all 2026 | Server only. `rusqlite` is the one the browser has |

Both crates have `unsafe` forbidden.

## Keys

```
password ─ OPAQUE + Argon2id ─► export key ─ HKDF ─► wraps ┐
recovery code (160 bit) ────────────────── HKDF ─► wraps ├─► account key (random, 256 bit)
passkey ─ PRF ───────────────────────────── HKDF ─► wraps ┘        │ HKDF
                                                  ┌────────┬───────┼─────────┐
                                               records  record ids  heads  device names
```

- The **account key** is made on the first device and leaves a device only wrapped. The server stores the wrapped copies. Each is bound to the account, the epoch and the kind of wrap, so the server cannot swap them.
- **Changing the password** makes a new wrap. No record is touched. All other devices have to sign in again.
- The **recovery code** is 32 letters and digits, and 4 more that catch typing mistakes. It opens its wrap, and signs the sign-in with an Ed25519 key made from it. The server only has the public half. It is used once: the new password comes with a new code.
- **Forgetting the password without a code means the data is gone.** Sign-up shows the code before the account exists, and goes on only when it was saved, printed, or the user has ticked "If I lose my password and this code, nobody can bring my data back". Every device that is signed in still has everything, and can start a new account.
- On a Mac the account key and the device key are in a file that only the user can read, and stay out of backups.
- **Rotation**: "This device was stolen" asks for the password, makes a new account key, uploads everything again under it (the next *epoch*), and then switches in one step. The old records are deleted, all other devices are signed out, the recovery code is new, and passkeys no longer open the data until they are set up again. The old key then opens nothing the server has. If another device sends something while this goes on, the server refuses the last step and it starts over, so nothing is lost. It is the only thing that uploads everything again.

## Signing in

1. The address and OPAQUE's first message go up. The device makes an Ed25519 key and puts its public half into OPAQUE's context, so nobody in between can put in theirs.
2. OPAQUE's answer comes back. An address without an account gets one that looks the same.
3. OPAQUE's last message goes up. If there is a second factor, the server asks for it now.
4. The server remembers the device's key and sends the wrapped account key.

From then on every request is signed with the device's key, following RFC 9421: method, path, a digest of the body, and a number that only goes up. A copy of the database signs nobody in, and a signature cannot be used twice.

**Sensitive changes** (password, address, second factor, rotation, deleting the account) need a sign-in from the last 10 minutes on the same device.

**Sign-up** sends a code of 8 digits to the address first. An address that already has an account gets an email that says so, and the screen looks the same. **Guessing** is limited to 10 tries in 15 minutes per account and 30 per internet address. Devices that are signed in have tries of their own, so nobody can lock a person out of a browser they use. A stranger can make a sign-in on a **new** device wait.

### Second factor and passkeys

- Codes from an app (TOTP, RFC 6238) or a passkey. They protect the **account**: that nobody with the password alone can fetch, change or delete the sealed records. They do **not** protect the encryption: someone who has the database, the server's secret and the password needs no code.
- The recovery code replaces both password and second factor, and turns codes and passkeys off, or a lost phone would lock people out. It has to be kept like a key.
- A passkey with PRF can also open the data: it signs in alone, without the password. One without PRF is a second factor only.
- **The app cannot offer passkeys yet.** macOS gives them to an app only with entitlements that need a paid Apple account ([07](07-risks-and-open-questions.md)). The server part is there and tested with a software passkey. PRF needs macOS 15 or later.

## Records

One record per bookmark, folder order, visited page, and later per open tab, setting and extension. What is inside, before sealing, is JSON:

```json
{"k": "bookmark", "n": ["profile", "Birds", "https://a.nz/"], "f": {"title": ["Kites", 116345856000000001, 71], "added": [1767225600, 116345856000000001, 71]}}
```

A kind, a name that never changes, and fields, each with its value, when it was set, and on which device. Fields and kinds that an older app does not know are kept and passed on. A deleted record is only `{"g": 116345856000000002}`, the time.

- **Id**: 16 bytes of an HMAC over kind and name (for a bookmark its profile, folder and address, the key of the `bookmark` table), checked when a record is opened. Two devices that import the same bookmarks get one record, and to the server the ids are random.
- **Size**: filled up to 256, 512, 1024 … bytes, at most 64 KiB (ISO 7816-4 padding), so that a size says little about an address or title.
- **Sealing**: XChaCha20-Poly1305 with account, epoch, id and version as associated data. A record that is moved to another place, account or version does not open.

### Merging

- **The later change wins, per field.** Time is a hybrid logical clock: 48 bits of milliseconds and 16 bits that count on. It never goes back, even if the Mac's clock does, and a clock far ahead only makes the others count on from there. The same time on two devices is decided by the device, then by the value, so all devices end up with the same.
- **Deleting** wipes everything and leaves a time. Older changes do not bring it back; later ones do, such as adding it again.
- **Number of visits**: one field per device (`visits71`), added up when read, so that visits on two devices at the same time both count.
- **Order**: the `place` field holds a text that sorts between its neighbours (`place::between`), so moving one bookmark changes one record.
- Bookmarks are not a tree with ids yet but have the names of their folders, so renaming a folder deletes and adds its bookmarks, as in the browser's own table. When the store gets ids for folders, records get them too.

Last writer wins is enough here. A full CRDT library would add weight for texts that two people write at once, which bookmarks are not.

### What the server cannot do unnoticed

Each push is one step: version *n + 1* of the account, accepted only if the device has seen version *n*. Otherwise it pulls, merges and tries again. Every push carries a sealed **head**: a SHA-256 over all ids, versions and hashes of the records as they are after it, and the time.

| The server … | |
| --- | --- |
| changes a record, or moves it to another id, version or account | Does not open |
| leaves out a record, brings back an old one, or invents a deletion | Does not match the head |
| goes back to an older state | Noticed by every device that has seen a newer one |
| shows a **new** device an old but complete state | **Not noticed.** The device can show when the last change was |
| shows two devices different futures | **Not noticed** until one sees the other's versions, which then do not fit |
| answers nothing, or deletes everything | Noticed, of course, and cannot be prevented. Every device has all its data |

When something does not fit, the device stops syncing and says so. It never deletes anything because of it.

### Amounts

- History: the last 90 days, at most 50,000 pages. Older ones leave the server, not the device they are on. Their row stays with an id and no content, about 60 bytes. When three quarters of an account's records are used up, the server deletes these rows. A device that has not been there since then gets everything again and compares.
- A push has at most 1,000 records and 4 MiB; a pull comes in parts of about 2 MiB. Bookmarks go up 2 seconds after a change, history every 5 minutes. Nothing of this runs while a tab is opened or an address typed.
- 100 MiB and 200,000 records per account.
- Deleting the history sends the ids as removed, without a tombstone for each. A device that has a page changed since then keeps it.
- **A new device** gets everything, merges it with what it has, and sends the rest. Profiles are records too. The app matches them by name.
- **Removing a device** ends its access at once. What it already has stays on it. For a stolen one there is the rotation.
- **Deleting the account** deletes all its rows, overwritten in the file (`secure_delete`), and they leave the backups with those, after 30 days at most.
- **Export**: the browser has everything and writes the usual bookmark file. What the server knows about the person is in `account/info`.

## What the server learns

| It sees | How it is kept small |
| --- | --- |
| The email address | Needed to send codes. Encrypted in the database with the server's secret, found through an HMAC |
| How many records, their size in steps, when they change | One kind of record for everything, so not how many bookmarks or pages. Deleting looks like changing, except for removed history |
| How many devices, the day each was last seen | Names are sealed. Days, not times |
| Internet addresses | Only in memory, for the limits. No access log; errors are logged without address or account |

**Cloudflare** ends the TLS connection, so it sees the same: email address, internet address, sealed records, and the codes of the second factor as they pass. It does not see the password, not even at sign-up, and cannot act as a device, because it cannot sign. The two exceptions, for someone who controls Cloudflare *at that moment*: at sign-up it could stand between and get what the server's owner has, a chance to guess the password; at a sign-in with a passkey it could sign in its own device, and get sealed records. TLS keeps these things from everybody else.

## Feedback

Help > Report a Problem opens a window: what happened, up to four pictures, an optional email address for an answer, and what helps to find the cause. Each part can be left out, and all of the text can be read before it is sent.

| Part | At first | What is in it |
| --- | --- | --- |
| App and Mac | On | Versions, the Mac's model and memory, how many windows and tabs, dark or light |
| What was clicked last | On | The last 50 steps: names of commands from the code, errors as domain and number. `Trail.swift` only takes words that are in the code, so no title, name or address can get in. In memory only |
| The last crash | On, if there was one in 14 days | The kind of crash and the stack, from macOS's own report, without the numbers in it that stay the same for a Mac |
| Extensions | Off | Their names |
| Errors from the log | Off | Of the last 15 minutes, with addresses and the user's name taken out. Reading them takes some seconds |

Pictures are drawn anew, so nothing that was written into the file comes along, and made small enough to fit.

- No account needed, and it is sent without the device's signature, so the server cannot connect a report with an account.
- Sealed on the device for the owner's public key (HPKE, X-Wing, HKDF-SHA-256, ChaCha20-Poly1305), padded like records. The public key is built into the app (`ReportKey.txt`). The private key is **never on the server**, only in the owner's password manager.
- The request has no cookies, and does not say which system or languages the user has. The server counts internet addresses in memory for its limits and writes none down. Cloudflare sees them, as with every site behind it.
- 5 an hour per internet address, 200 a day in total, 4 MiB each with its pictures, 512 MiB kept in total.
- Reading them: `scripts/reports.sh` on the owner's Mac gets the new ones and puts each into a folder with its text and pictures. Behind it are `sync-server feedback export` on the server and `sync-server feedback open <folder>` on the Mac, with the private key in `FEEDBACK_KEY`. `sync-server feedback key` makes a pair.

## Running it

One program, one SQLite file in WAL mode, listening on the LAN side behind the Cloudflare tunnel. `crates/sync-server/deploy/push.sh` builds it on one machine and installs it on another, with a service and, the first time, settings with a new secret. Configuration comes from the environment:

| | |
| --- | --- |
| `SYNC_SECRET` | Required. From `sync-server secret`: OPAQUE's keys and the key for addresses and codes. **Losing it locks everybody out of their account**, so it goes into the password manager and never into the backups |
| `SYNC_DB` | The file, `sync.db` |
| `SYNC_LISTEN` | `127.0.0.1:7400` |
| `SYNC_DOMAIN` | For passkeys, such as `sync.example.org` |
| `SYNC_SIGNUP` | `closed` (the default), `open`, or `invite:` and a word |
| `SYNC_MAIL` | A program that takes an email on its input like `sendmail -t`, for example `msmtp`. Without one, nobody can sign up |
| `SYNC_FROM` | The sender's address |
| `SYNC_ADDRESS_HEADER` | `cf-connecting-ip` behind the tunnel. Without it the connection's own address counts |

- **Backups**: nightly like the other services (`VACUUM INTO`, then restic to R2), 30 days. Losing the server is not losing data, since every device has all of it.
- **Size**, measured on the development Mac with 30,000 made-up pages of history: 15.4 MB of records, a file of 19 MB, so about 630 bytes a page. Sending all of it takes 0.5 s and fetching it 0.3 s without a network in between, one more bookmark 4 ms, a sign-in 0.5 s, nearly all of it Argon2id on the device. The program is 4 MB and uses 4 MB of memory when idle.

| Users | On the disk, at 5,000 to 10,000 pages each | |
| --- | --- | --- |
| 1 | 3 to 6 MB | |
| 100 | 0.3 to 0.6 GB | Any LXC |
| 10,000 | 30 to 60 GB | Still one SQLite file, but a larger disk, and backups that copy only changes. One push at a time is written, a few ms each |

- **Abuse**: sign-up needs a code from an email; limits as above; bodies have a maximum. Proof of work or Turnstile only if someone makes it necessary. Turnstile would load Cloudflare's script, so proof of work first.
- **Law**: the owner is an agency under New Zealand's Privacy Act 2020: say what is collected and why, let people see and correct it, keep it safe, and tell the Privacy Commissioner and the people [as soon as practicable, ideally within 72 hours](https://www.privacy.org.nz/responsibilities/privacy-breaches/notify-us/), of a breach that may cause serious harm. If it is offered to people in the EU, the GDPR applies too: a legal basis (the contract), export and deletion, contracts with Cloudflare, 72 hours for a breach ([art. 33](https://gdpr-info.eu/art-33-gdpr/)), and strictly a representative in the EU unless the processing is occasional ([art. 27](https://gdpr-info.eu/art-27-gdpr/)). Encrypted data is still personal data, but a leak of it need not be told to every person ([art. 34](https://gdpr-info.eu/art-34-gdpr/)). A page with a privacy notice is needed before the first stranger signs up. This is not legal advice.

## In the browser

| | |
| --- | --- |
| `crates/browser-sync` | Finds out what has changed in the browser's file, and writes there what comes from other devices |
| `crates/browser-ffi/src/sync.rs` | `Account`: sign-up, sign-in and everything else the app can ask for |
| `Syncer.swift` | When to sync, and `URLSession` for the requests |
| `AccountForm.swift`, `SyncPage.swift` | The windows |

- **What sync knows is in the browser's own file** (`sync_record`, `note`), and is always written in one step with the bookmarks and pages it is about. So whatever is different between the two was changed on this device since, and no list of changes has to be kept.
- **A run**: write down what changed here, exchange with the server, write down what came. If the user changes something in between, their change stays and goes up next. When nothing has changed here, one small request asks for news.
- **The first run** fetches everything and offers what is here with the times it has, so old titles do not beat newer ones. The same happens for one kind when its switch is turned on again.
- **Profiles** find each other by name. An empty one, as every new browser has, takes the place of the first one in the account. Any other becomes a profile of its own: two that were joined by mistake could not be taken apart. Name and colour are synced, the photo is not.
- **Deleting a profile** deletes it on this device only. It stays in the account for the others, and there is no way yet to delete it from the account alone.
- **Deleting more than 200 pages at once** counts as clearing the history, and leaves nothing behind in the account.
- **When**: 10 seconds after the start, 2 seconds after a bookmark was changed, every 5 minutes, and when the app comes to the front or leaves it, at most once a minute.
- **The keys** are in a file that only the user can read (`Account.key`), left out of backups. The keychain would ask for the user's password after every update, because the app is not signed through Apple's paid program.
- After `Tampered` or `Sealed` it stops, says so and deletes nothing. The user can merge again from the start.
- **Measured** with 50,000 made-up pages on the development Mac, server beside it: 1.3 s to send all, 0.7 s on a second device, 0.17 s after one visit. None of it on the main thread.
- **Checks**: `cargo test -p browser-sync` lets three browsers do things at random while requests and answers get lost, and compares them. `--check-sync` does it with two real ones and needs `cargo build -p sync-server` first.
- **Not built**: a new account key for a stolen device, changing the address, passkeys, folders with ids, open tabs, emails in other languages, and deleting unused accounts.
- The page is in the settings of every build for trying out. In releases it is hidden (`SYNC_release` in `Name.xcconfig`) until the server takes new accounts.

## Decided by the owner (2026-12-26)

| | |
| --- | --- |
| Where | In an LXC that is there already, not one of its own |
| Domain | Under `rossi.nz` for now. If the browser gets another name, the old address leads to the new one. Passkeys are bound to the domain, so those would have to be added again |
| Who can sign up | Everyone, from the first day |
| Licence of the server | GPL-3.0, like the rest |

## Still to decide

| | Recommendation |
| --- | --- |
| Limits | 100 MiB, 200,000 records, 90 days of history |
| Password | At least 12 characters, and a meter. The optional second secret later |
| Accounts nobody uses | Delete after 2 years, with an email 30 days before. Not built |
| Email | The service that already sends for the other sites |
| Passkeys in the app | Wait until there is a paid Apple account for other reasons |
