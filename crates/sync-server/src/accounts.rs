//! Accounts: signing up and in, devices, passwords, codes, and the end of it all.

use crate::{App, DAY, Done, NOTHING, SignUp, mail, now, totp};
use data_encoding::BASE32_NOPAD;
use rusqlite::{OptionalExtension, Row, params};
use std::time::{Duration, Instant};
use sync_core::{
    api::*,
    keys::{EXTRA, mac, open, seal},
    opaque_ke::{
        CredentialFinalization, CredentialRequest, Identifiers, RegistrationRequest, RegistrationUpload, ServerLogin,
        ServerLoginParameters, ServerRegistration,
    },
    password::{Suite, context},
    random,
    request::{Signed, verify, verify_recovery},
};
use webauthn_rs::prelude::{DiscoverableAuthentication, PasskeyAuthentication, PasskeyRegistration};

/// How long the next step may take.
const PATIENCE: Duration = Duration::from_mins(10);
/// Seconds after a sign-in in which the device may change what matters.
const PROVEN: u64 = 10 * 60;
const QUARTER: Duration = Duration::from_mins(15);
const HOUR: Duration = Duration::from_hours(1);
const TRIES: u32 = 5;
const MAX_DEVICES: u32 = 50;
/// Of a wrapped account key.
const WRAP: usize = EXTRA + 32;
const MAX_NAME: usize = 1024;

/// What has begun and waits for its next step. Only in memory: after a restart people start again.
pub enum Pending {
    /// Without a code if the address has an account already.
    SignUpCode {
        email: String,
        code: Option<String>,
        tries: u32,
    },
    SignUp {
        email: String,
        account: Id,
    },
    SignIn {
        account: Option<Id>,
        email: String,
        device: PublicKey,
        state: Box<ServerLogin<Suite>>,
    },
    Second {
        account: Id,
        email: String,
        device: PublicKey,
        tries: u32,
        passkey: Option<Box<PasskeyAuthentication>>,
    },
    Recover {
        account: Option<Id>,
        email: String,
        device: PublicKey,
    },
    Email {
        account: Id,
        email: String,
        code: Option<String>,
        tries: u32,
    },
    Totp {
        account: Id,
        secret: [u8; 20],
        tries: u32,
    },
    NewPasskey {
        account: Id,
        state: Box<PasskeyRegistration>,
    },
    Passkey {
        device: PublicKey,
        state: Box<DiscoverableAuthentication>,
    },
}

/// The device that signed a request.
pub struct Who {
    pub account: Id,
    pub device: PublicKey,
    pub epoch: u32,
    /// It signed in a moment ago.
    pub proven: bool,
}

pub fn id(row: &Row, column: usize) -> rusqlite::Result<Id> {
    row.get(column).map(Id)
}

fn eight_digits() -> String {
    format!("{:08}", u64::from_be_bytes(random()) % 100_000_000)
}

fn same_code(typed: &str, code: Option<&String>) -> bool {
    // Tries are limited, so it does not matter how long comparing takes.
    let typed: String = typed.chars().filter(|c| !c.is_whitespace()).collect();
    code == Some(&typed)
}

fn check_wrap(wrap: &Bytes) -> Done<()> {
    if wrap.0.len() == WRAP { Ok(()) } else { Err(Problem::Bad.into()) }
}

pub fn check_name(name: &Bytes) -> Done<()> {
    if name.0.len() <= MAX_NAME { Ok(()) } else { Err(Problem::Bad.into()) }
}

/// What the database keeps of a password.
fn password_file(upload: &Bytes) -> Done<Vec<u8>> {
    let upload = RegistrationUpload::<Suite>::deserialize(&upload.0).map_err(|_| Problem::Bad)?;
    Ok(ServerRegistration::finish(upload).serialize().to_vec())
}

impl App {
    pub(crate) fn wait(&self, pending: Pending) -> Done<Id> {
        let ticket = Id(random());
        self.wait_again(ticket, pending, Instant::now())?;
        Ok(ticket)
    }

    fn wait_again(&self, ticket: Id, pending: Pending, since: Instant) -> Done<()> {
        let mut all = self.pending.lock().unwrap_or_else(|e| e.into_inner());
        if all.len() >= 10_000 {
            all.retain(|_, (since, _)| since.elapsed() < PATIENCE);
            if all.len() >= 10_000 {
                return Err(Problem::Slow.into());
            }
        }
        all.insert(ticket, (since, pending));
        Ok(())
    }

    /// Everything goes on once only, unless it is put back.
    pub(crate) fn take(&self, ticket: Id) -> Done<(Instant, Pending)> {
        let found = self.pending.lock().unwrap_or_else(|e| e.into_inner()).remove(&ticket);
        Ok(found.filter(|(since, _)| since.elapsed() < PATIENCE).ok_or(Problem::SignIn)?)
    }

    fn email_hash(&self, email: &str) -> [u8; 32] {
        mac(&self.hash_key, &[b"email", email.as_bytes()])
    }

    fn find(&self, email: &str) -> Done<Option<Id>> {
        let db = self.db();
        let mut query = db.prepare_cached("SELECT id FROM account WHERE email_hash = ?")?;
        Ok(query.query_row([self.email_hash(email)], |r| id(r, 0)).optional()?)
    }

    pub(crate) fn email(&self, account: Id) -> Done<String> {
        let sealed: Vec<u8> =
            self.db().query_row("SELECT email FROM account WHERE id = ?", [account.0], |r| r.get(0))?;
        let email = open(&self.key, &[b"email", &account.0[..]].concat(), &sealed).map_err(|_| Problem::Broken)?;
        Ok(String::from_utf8_lossy(&email).into_owned())
    }

    fn seal_email(&self, account: Id, email: &str) -> Vec<u8> {
        seal(&self.key, &[b"email", &account.0[..]].concat(), email.as_bytes())
    }

    fn tell(&self, account: Id, what: &str) -> Done<()> {
        let text = format!(
            "{what}\n\nIf this was not you, sign in, change your password and look at the list of devices. \
             If you cannot sign in any more, use your recovery code."
        );
        self.config.mail.send(&self.email(account)?, "Your sync account", &text);
        Ok(())
    }

    /// Sends a code, or says that there is an account. The caller cannot tell which.
    fn send_code(&self, email: &str) -> Done<Option<String>> {
        if self.find(email)?.is_some() {
            let text = "Someone, probably you, wanted to use this address for a sync account. It has one already, \
                        so sign in instead. If you forgot the password, use your recovery code.\n\nIf it was not you, \
                        there is nothing to do.";
            self.config.mail.send(email, "You have a sync account already", text);
            return Ok(None);
        }
        let code = eight_digits();
        let text = format!(
            "Your code is {} {}.\n\nIt is good for 10 minutes. If you did not ask for it, there is nothing to do.",
            &code[..4],
            &code[4..]
        );
        self.config.mail.send(email, "Your code for sync", &text);
        Ok(Some(code))
    }

    // MARK: Signing up

    pub(crate) fn sign_up_code(&self, ask: &Email, from: &str) -> Done<Ticket> {
        self.limits.hit(format!("signup {from}"), 10, HOUR)?;
        match &self.config.sign_up {
            SignUp::Open => (),
            SignUp::Invitation(word) if *word == ask.invitation.trim() => (),
            _ => return Err(Problem::Closed.into()),
        }
        let email = mail::address(&ask.email).ok_or(Problem::Bad)?;
        self.limits.hit(format!("code {email}"), 3, HOUR)?;
        let code = self.send_code(&email)?;
        Ok(Ticket { ticket: self.wait(Pending::SignUpCode { email, code, tries: 1 })? })
    }

    pub(crate) fn sign_up_start(&self, start: &SignUpStart) -> Done<SignUpReply> {
        let (since, Pending::SignUpCode { email, code, tries }) = self.take(start.ticket)? else {
            return Err(Problem::Bad.into());
        };
        if !same_code(&start.code, code.as_ref()) {
            if tries < TRIES {
                self.wait_again(start.ticket, Pending::SignUpCode { email, code, tries: tries + 1 }, since)?;
            }
            return Err(Problem::SignIn.into());
        }
        let account = Id(random());
        let response = self.register(account, &start.request)?;
        Ok(SignUpReply { ticket: self.wait(Pending::SignUp { email, account })?, account, response })
    }

    fn register(&self, account: Id, request: &Bytes) -> Done<Bytes> {
        let request = RegistrationRequest::deserialize(&request.0).map_err(|_| Problem::Bad)?;
        let start = ServerRegistration::<Suite>::start(&self.setup, request, &account.0).map_err(|_| Problem::Bad)?;
        Ok(start.message.serialize().to_vec().into())
    }

    pub(crate) fn sign_up_finish(&self, new: &SignUpFinish) -> Done<Empty> {
        let (_, Pending::SignUp { email, account }) = self.take(new.ticket)? else {
            return Err(Problem::Bad.into());
        };
        let password = password_file(&new.upload)?;
        check_wrap(&new.wrap)?;
        check_wrap(&new.recovery.wrap)?;
        check_name(&new.name)?;
        if self.find(&email)?.is_some() {
            return Err(Problem::Bad.into());
        }
        let mut db = self.db();
        let change = db.transaction()?;
        change.execute(
            "INSERT INTO account (id, email_hash, email, password, wrap, recovery_key, recovery_wrap, epoch)
             VALUES (?, ?, ?, ?, ?, ?, ?, 1)",
            params![
                account.0,
                self.email_hash(&email),
                self.seal_email(account, &email),
                password,
                new.wrap.0,
                new.recovery.key.0,
                new.recovery.wrap.0
            ],
        )?;
        change
            .execute("INSERT INTO space (account, epoch, added) VALUES (?, 1, ?)", params![account.0, now() / DAY])?;
        change.execute(
            "INSERT INTO device (key, account, name, added, seen, proven, number) VALUES (?1, ?2, ?3, ?4, ?4, ?5, 0)",
            params![new.device.0, account.0, new.name.0, now() / DAY, now()],
        )?;
        change.commit()?;
        Ok(NOTHING)
    }

    // MARK: Signing in

    /// Finds the account, unless there were too many tries. A device that is signed in already has tries of its own, so
    /// that nobody can use up those of someone else.
    fn try_account(&self, email: &str, device: &PublicKey, from: &str) -> Done<Option<Id>> {
        self.limits.hit(format!("signin {from}"), 30, QUARTER)?;
        let account = self.find(email)?;
        let known = "SELECT EXISTS (SELECT 1 FROM device WHERE key = ? AND account = ?)";
        let known = match account {
            Some(account) => self.db().query_row(known, [&device.0[..], &account.0], |r| r.get(0))?,
            None => false,
        };
        let who = if known { format!("{:x?}", device.0) } else { email.to_owned() };
        self.limits.hit(format!("signin {who}"), 10, QUARTER)?;
        Ok(account)
    }

    pub(crate) fn sign_in_start(&self, start: &SignInStart, from: &str) -> Done<SignInReply> {
        let email = mail::address(&start.email).ok_or(Problem::Bad)?;
        let account = self.try_account(&email, &start.device, from)?;
        let file = account.map(|account| {
            let file = "SELECT password FROM account WHERE id = ?";
            self.db().query_row(file, [account.0], |r| r.get::<_, Vec<u8>>(0))
        });
        let file = file.transpose()?.map(|f| ServerRegistration::deserialize(&f)).transpose();
        let request = CredentialRequest::deserialize(&start.request.0).map_err(|_| Problem::Bad)?;
        // For an address without an account OPAQUE makes up an answer, always the same one for the same address.
        let fake = || Id(mac(&self.hash_key, &[b"no account", email.as_bytes()])[..16].try_into().expect("16 of 32"));
        let reply = ServerLogin::start(
            &mut rand_core_old::OsRng,
            &self.setup,
            file.map_err(|_| Problem::Broken)?,
            request,
            &account.unwrap_or_else(fake).0,
            ServerLoginParameters { context: Some(&context(&start.device.0)), identifiers: Identifiers::default() },
        )
        .map_err(|_| Problem::Bad)?;
        let state = Box::new(reply.state);
        let ticket = self.wait(Pending::SignIn { account, email, device: start.device, state })?;
        Ok(SignInReply { ticket, response: reply.message.serialize().to_vec().into() })
    }

    pub(crate) fn sign_in_finish(&self, finish: &SignInFinish) -> Done<SignedIn> {
        let (_, Pending::SignIn { account, email, device, state }) = self.take(finish.ticket)? else {
            return Err(Problem::Bad.into());
        };
        let last = CredentialFinalization::deserialize(&finish.finish.0).map_err(|_| Problem::Bad)?;
        let context = context(&device.0);
        let params = ServerLoginParameters { context: Some(&context), identifiers: Identifiers::default() };
        state.finish(last, params).map_err(|_| Problem::SignIn)?;
        let account = account.ok_or(Problem::SignIn)?;

        let code: bool =
            self.db().query_row("SELECT totp IS NOT NULL FROM account WHERE id = ?", [account.0], |r| r.get(0))?;
        let (question, passkey) = self.ask_second(account)?.unzip();
        if !code && passkey.is_none() {
            return Ok(SignedIn::Done(self.session(account, &email, device, "wrap")?));
        }
        let passkey = passkey.map(Box::new);
        let ticket = self.wait(Pending::Second { account, email, device, tries: 1, passkey })?;
        Ok(SignedIn::Second(Second { ticket, code, passkey: question }))
    }

    pub(crate) fn sign_in_second(&self, finish: &SecondFinish) -> Done<Session> {
        let (since, Pending::Second { account, email, device, tries, passkey }) = self.take(finish.ticket)? else {
            return Err(Problem::Bad.into());
        };
        let right = match (&finish.code, &finish.passkey, &passkey) {
            (Some(code), None, _) => self.check_code(account, code)?,
            (None, Some(answer), Some(state)) => self.check_second(account, answer, state)?,
            _ => false,
        };
        if !right {
            if tries < TRIES {
                let again = Pending::Second { account, email, device, tries: tries + 1, passkey };
                self.wait_again(finish.ticket, again, since)?;
            }
            return Err(Problem::SignIn.into());
        }
        self.session(account, &email, device, "wrap")
    }

    fn check_code(&self, account: Id, code: &str) -> Done<bool> {
        let db = self.db();
        let query = "SELECT totp, totp_last FROM account WHERE id = ?";
        let (sealed, last): (Option<Vec<u8>>, u64) =
            db.query_row(query, [account.0], |r| Ok((r.get(0)?, r.get(1)?)))?;
        let Some(sealed) = sealed else { return Ok(false) };
        let secret = open(&self.key, &[b"totp", &account.0[..]].concat(), &sealed).map_err(|_| Problem::Broken)?;
        let Some(step) = totp::check(&secret, code, now(), last) else { return Ok(false) };
        db.execute("UPDATE account SET totp_last = ? WHERE id = ?", params![step, account.0])?;
        Ok(true)
    }

    /// Signs the device in. `wrap` is the column with the account key as this way of signing in can open it.
    pub(crate) fn session(&self, account: Id, email: &str, device: PublicKey, wrap: &str) -> Done<Session> {
        let mut db = self.db();
        let change = db.transaction()?;
        let count: u32 = change.query_row(
            "SELECT count(*) FROM device WHERE account = ? AND key != ?",
            [&account.0[..], &device.0],
            |r| r.get(0),
        )?;
        if count >= MAX_DEVICES {
            return Err(Problem::Full.into());
        }
        // Nobody can take a device over into another account by naming its key.
        let signed_in = change.execute(
            "INSERT INTO device (key, account, name, added, seen, proven, number) VALUES (?1, ?2, x'', ?3, ?3, ?4, 0)
             ON CONFLICT (key) DO UPDATE SET seen = ?3, proven = ?4 WHERE account = ?2",
            params![device.0, account.0, now() / DAY, now()],
        )?;
        if signed_in == 0 {
            return Err(Problem::Bad.into());
        }
        let query = format!("SELECT epoch, {wrap} FROM account WHERE id = ?");
        let (epoch, wrap) = change.query_row(&query, [account.0], |r| Ok((r.get(0)?, r.get::<_, Vec<u8>>(1)?)))?;
        change.commit()?;
        // Only now, or someone with the password could try codes without end.
        self.limits.forget(&format!("signin {email}"));
        self.limits.forget(&format!("signin {:x?}", device.0));
        Ok(Session { account, epoch, wrap: wrap.into() })
    }

    pub(crate) fn recover_start(&self, start: &RecoverStart, from: &str) -> Done<Ticket> {
        let email = mail::address(&start.email).ok_or(Problem::Bad)?;
        let account = self.try_account(&email, &start.device, from)?;
        Ok(Ticket { ticket: self.wait(Pending::Recover { account, email, device: start.device })? })
    }

    pub(crate) fn recover_finish(&self, finish: &RecoverFinish) -> Done<Session> {
        let (_, Pending::Recover { account, email, device }) = self.take(finish.ticket)? else {
            return Err(Problem::Bad.into());
        };
        let account = account.ok_or(Problem::SignIn)?;
        let key = "SELECT recovery_key FROM account WHERE id = ?";
        let key = PublicKey(self.db().query_row(key, [account.0], |r| r.get(0))?);
        verify_recovery(&key, finish.ticket, &device, &finish.signature.0).map_err(|_| Problem::SignIn)?;
        let session = self.session(account, &email, device, "recovery_wrap")?;
        {
            // Whoever needs the code may have lost the phone too.
            let db = self.db();
            db.execute("UPDATE account SET totp = NULL WHERE id = ?", [account.0])?;
            db.execute("DELETE FROM passkey WHERE account = ?", [account.0])?;
        }
        self.tell(account, "Your recovery code was used to sign in. Codes and passkeys are turned off.")?;
        Ok(session)
    }

    // MARK: Signed in

    pub(crate) fn who(&self, path: &str, body: &[u8], signed: &Signed) -> Done<Who> {
        let (device, number) = verify(path, body, signed).ok_or(Problem::SignIn)?;
        let db = self.db();
        // Each number is good once, so a request cannot be sent again by someone else.
        let mut query = db.prepare_cached(
            "UPDATE device SET number = ?2, seen = ?3 WHERE key = ?1 AND number < ?2
             RETURNING account, proven, (SELECT epoch FROM account WHERE id = device.account)",
        )?;
        let number = i64::try_from(number).map_err(|_| Problem::Bad)?;
        let found = query.query_row(params![device.0, number, now() / DAY], |r| {
            Ok(Who { account: id(r, 0)?, device, epoch: r.get(2)?, proven: r.get::<_, u64>(1)? + PROVEN > now() })
        });
        Ok(found.optional()?.ok_or(Problem::SignIn)?)
    }

    pub(crate) fn info(&self, who: &Who) -> Done<Info> {
        let email = self.email(who.account)?;
        let db = self.db();
        let account = [who.account.0];
        let mut query =
            db.prepare("SELECT key, name, added, seen FROM device WHERE account = ? ORDER BY added, key")?;
        let devices = query.query_map(account, |r| {
            let name = r.get::<_, Vec<u8>>(1)?.into();
            Ok(DeviceInfo { device: PublicKey(r.get(0)?), name, added: r.get(2)?, seen: r.get(3)? })
        })?;
        let mut query = db.prepare("SELECT id, name, wrap IS NOT NULL FROM passkey WHERE account = ?")?;
        let passkeys = query.query_map(account, |r| {
            let (id, name): (Vec<u8>, Vec<u8>) = (r.get(0)?, r.get(1)?);
            Ok(PasskeyInfo { id: id.into(), name: name.into(), opens: r.get(2)? })
        })?;
        let (devices, passkeys) = (devices.collect::<Result<_, _>>()?, passkeys.collect::<Result<_, _>>()?);
        let info = "SELECT version, records, bytes, totp IS NOT NULL FROM account JOIN space ON account = id
                    WHERE id = ? AND space.epoch = account.epoch";
        Ok(db.query_row(info, account, |r| {
            Ok(Info {
                email,
                epoch: who.epoch,
                version: r.get(0)?,
                records: r.get(1)?,
                bytes: r.get(2)?,
                max_bytes: self.config.max_bytes,
                codes: r.get(3)?,
                devices,
                passkeys,
            })
        })?)
    }

    pub(crate) fn name_device(&self, who: &Who, name: &Name) -> Done<Empty> {
        check_name(&name.name)?;
        self.db().execute("UPDATE device SET name = ? WHERE key = ?", params![name.name.0, who.device.0])?;
        Ok(NOTHING)
    }

    pub(crate) fn remove_device(&self, who: &Who, device: &Device) -> Done<Empty> {
        let remove = "DELETE FROM device WHERE account = ? AND key = ?";
        self.db().execute(remove, [&who.account.0[..], &device.device.0])?;
        Ok(NOTHING)
    }

    pub(crate) fn delete_account(&self, who: &Who) -> Done<Empty> {
        self.tell(who.account, "Your account and everything in it was deleted from the server.")?;
        let db = self.db();
        // The rest hangs on it.
        db.execute("DELETE FROM account WHERE id = ?", [who.account.0])?;
        db.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))?;
        Ok(NOTHING)
    }

    pub(crate) fn password_start(&self, who: &Who, ask: &Message) -> Done<Message> {
        Ok(Message { message: self.register(who.account, &ask.message)? })
    }

    /// Begins to replace the account key: an empty place for the records under the next one.
    pub(crate) fn rotate(&self, who: &Who) -> Done<Epoch> {
        let next = who.epoch + 1;
        let mut db = self.db();
        let change = db.transaction()?;
        change.execute("DELETE FROM space WHERE account = ? AND epoch = ?", params![who.account.0, next])?;
        change.execute(
            "INSERT INTO space (account, epoch, added) VALUES (?, ?, ?)",
            params![who.account.0, next, now() / DAY],
        )?;
        change.commit()?;
        Ok(Epoch { epoch: next })
    }

    /// With the next epoch this is also the moment in which the new account key counts and the old records go.
    pub(crate) fn password_finish(&self, who: &Who, new: &NewPassword) -> Done<Empty> {
        let password = password_file(&new.upload)?;
        check_wrap(&new.wrap)?;
        let rotates = new.epoch == who.epoch + 1;
        if !rotates && new.epoch != who.epoch {
            return Err(Problem::Epoch.into());
        }
        if rotates && new.recovery.is_none() {
            return Err(Problem::Bad.into());
        }
        let account = who.account.0;
        {
            let mut db = self.db();
            let change = db.transaction()?;
            if rotates {
                let version = "SELECT version FROM space WHERE account = ? AND epoch = ?";
                let version =
                    |epoch| change.query_row(version, params![account, epoch], |r| r.get::<_, u64>(0)).optional();
                version(new.epoch)?.ok_or(Problem::Bad)?;
                if version(who.epoch)? != Some(new.version) {
                    return Err(Problem::Behind.into());
                }
                change.execute("DELETE FROM space WHERE account = ? AND epoch != ?", params![account, new.epoch])?;
                change.execute("UPDATE passkey SET wrap = NULL WHERE account = ?", [account])?;
            }
            change.execute(
                "UPDATE account SET password = ?, wrap = ?, epoch = ? WHERE id = ?",
                params![password, new.wrap.0, new.epoch, account],
            )?;
            if let Some(recovery) = &new.recovery {
                check_wrap(&recovery.wrap)?;
                change.execute(
                    "UPDATE account SET recovery_key = ?, recovery_wrap = ? WHERE id = ?",
                    params![recovery.key.0, recovery.wrap.0, account],
                )?;
            }
            change.execute("DELETE FROM device WHERE account = ? AND key != ?", params![account, who.device.0])?;
            change.commit()?;
        }
        self.tell(who.account, "Your password was changed, and all other devices were signed out.")?;
        Ok(NOTHING)
    }

    pub(crate) fn email_start(&self, who: &Who, ask: &Email) -> Done<Ticket> {
        let email = mail::address(&ask.email).ok_or(Problem::Bad)?;
        self.limits.hit(format!("code {email}"), 3, HOUR)?;
        let code = self.send_code(&email)?;
        Ok(Ticket { ticket: self.wait(Pending::Email { account: who.account, email, code, tries: 1 })? })
    }

    pub(crate) fn email_finish(&self, who: &Who, finish: &Code) -> Done<Empty> {
        let (since, Pending::Email { account, email, code, tries }) = self.take(finish.ticket)? else {
            return Err(Problem::Bad.into());
        };
        if account != who.account || !same_code(&finish.code, code.as_ref()) {
            if tries < TRIES {
                let again = Pending::Email { account, email, code, tries: tries + 1 };
                self.wait_again(finish.ticket, again, since)?;
            }
            return Err(Problem::SignIn.into());
        }
        // To the old address.
        self.tell(account, "The address of your account was changed.")?;
        self.db().execute(
            "UPDATE account SET email_hash = ?, email = ? WHERE id = ?",
            params![self.email_hash(&email), self.seal_email(account, &email), account.0],
        )?;
        Ok(NOTHING)
    }

    pub(crate) fn totp_start(&self, who: &Who) -> Done<TotpSecret> {
        let secret = random();
        let ticket = self.wait(Pending::Totp { account: who.account, secret, tries: 1 })?;
        Ok(TotpSecret { ticket, secret: BASE32_NOPAD.encode(&secret) })
    }

    /// Only after a right code, so that nobody locks themselves out with an app that did not take the secret.
    pub(crate) fn totp_finish(&self, who: &Who, finish: &Code) -> Done<Empty> {
        let (since, Pending::Totp { account, secret, tries }) = self.take(finish.ticket)? else {
            return Err(Problem::Bad.into());
        };
        let step = if account == who.account { totp::check(&secret, &finish.code, now(), 0) } else { None };
        let Some(step) = step else {
            if tries < TRIES {
                self.wait_again(finish.ticket, Pending::Totp { account, secret, tries: tries + 1 }, since)?;
            }
            return Err(Problem::SignIn.into());
        };
        let sealed = seal(&self.key, &[b"totp", &account.0[..]].concat(), &secret);
        let save = "UPDATE account SET totp = ?, totp_last = ? WHERE id = ?";
        self.db().execute(save, params![sealed, step, account.0])?;
        Ok(NOTHING)
    }

    pub(crate) fn totp_off(&self, who: &Who) -> Done<Empty> {
        self.db().execute("UPDATE account SET totp = NULL WHERE id = ?", [who.account.0])?;
        self.tell(who.account, "Codes from an app are turned off for your account.")?;
        Ok(NOTHING)
    }
}
