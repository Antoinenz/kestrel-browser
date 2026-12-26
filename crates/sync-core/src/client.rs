//! The device's side of every conversation with the server. How a request gets there is the caller's business.
//! Everything with a password takes about half a second and 256 MB, so not on the main thread.

use crate::{
    Error, Result,
    api::*,
    keys::{Keys, RecoveryCode, Wrap},
    password::{Choose, SignIn},
    replica::Replica,
    request::{DeviceKey, Signed, sign_recovery},
};
use serde::{Serialize, de::DeserializeOwned};
use serde_json::Value;
use std::time::{SystemTime, UNIX_EPOCH};
use zeroize::Zeroizing;

/// Sends a POST with a path, a JSON body and, if there are any, the headers of a signature. Gives status and body, or
/// `Error::Offline`.
pub type Post<'a> = dyn FnMut(&str, &[u8], Option<&Signed>) -> Result<(u16, Vec<u8>)> + Send + 'a;

pub struct Client<'a> {
    post: Box<Post<'a>>,
    key: DeviceKey,
    /// Of the last request, see `DeviceKey::sign`.
    number: u64,
}

pub enum Outcome {
    Done(Keys),
    /// The password was right, and now a code or a passkey is needed.
    Second(Waiting),
}

pub struct Waiting {
    pub asked: Second,
    secret: Zeroizing<Vec<u8>>,
}

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| u64::try_from(d.as_millis()).unwrap_or(0))
}

fn opened(session: &Session, with: Wrap, secret: &[u8]) -> Result<Keys> {
    Keys::unwrap(session.account, session.epoch, with, secret, &session.wrap.0)
}

fn recovery(keys: &Keys, code: &RecoveryCode) -> Recovery {
    Recovery {
        wrap: keys.wrap(Wrap::Recovery, code.secret()).into(),
        key: PublicKey(code.signer().verifying_key().to_bytes()),
    }
}

impl<'a> Client<'a> {
    pub fn new(key: DeviceKey, post: Box<Post<'a>>) -> Self {
        Self { post, key, number: 0 }
    }

    pub fn device(&self) -> PublicKey {
        self.key.public()
    }

    fn call<T: DeserializeOwned>(&mut self, path: &str, body: &impl Serialize, signed: bool) -> Result<T> {
        let body = serde_json::to_vec(body).map_err(|_| Error::Format)?;
        let signed = signed.then(|| {
            self.number = now().max(self.number + 1);
            self.key.sign(path, &body, self.number)
        });
        let (status, answer) = (self.post)(path, &body, signed.as_ref())?;
        if status == 200 {
            return serde_json::from_slice(&answer).map_err(|_| Error::Format);
        }
        // Something in between may answer with a page of its own.
        Err(serde_json::from_slice::<Failed>(&answer).map_or(Error::Offline, |f| Error::Server(f.error)))
    }

    fn ask<T: DeserializeOwned>(&mut self, path: &str, body: &impl Serialize) -> Result<T> {
        self.call(path, body, false)
    }

    /// Signed by this device.
    pub fn tell<T: DeserializeOwned>(&mut self, path: &str, body: &impl Serialize) -> Result<T> {
        self.call(path, body, true)
    }

    // MARK: Signing up and in

    /// Sends a code to the address, or a note that there is an account already.
    pub fn send_code(&mut self, email: &str, invitation: &str) -> Result<Id> {
        let body = Email { email: email.into(), invitation: invitation.into() };
        Ok(self.ask::<Ticket>("/v1/signup/code", &body)?.ticket)
    }

    /// The user must have kept `recovery` before this, see docs/15-sync.md.
    pub fn sign_up(
        &mut self,
        ticket: Id,
        code: &str,
        password: &str,
        recovery_code: &RecoveryCode,
        device: &str,
    ) -> Result<Keys> {
        let (choose, request) = Choose::start(password)?;
        let start = SignUpStart { ticket, code: code.into(), request: request.into() };
        let reply: SignUpReply = self.ask("/v1/signup/start", &start)?;
        let chosen = choose.finish(&reply.response.0)?;
        let keys = Keys::new(reply.account, 1);
        let device_key = self.device();
        let finish = SignUpFinish {
            ticket: reply.ticket,
            upload: chosen.upload.into(),
            wrap: keys.wrap(Wrap::Password, &chosen.secret).into(),
            recovery: recovery(&keys, recovery_code),
            device: device_key,
            name: keys.seal_name(&device_key.0, device).into(),
        };
        self.ask::<Empty>("/v1/signup/finish", &finish)?;
        Ok(keys)
    }

    /// Also to show again that it is the user, before a sensitive change.
    pub fn sign_in(&mut self, email: &str, password: &str) -> Result<Outcome> {
        let (state, request) = SignIn::start(password)?;
        let device = self.device();
        let start = SignInStart { email: email.into(), request: request.into(), device };
        let reply: SignInReply = self.ask("/v1/signin/start", &start)?;
        let done = state.finish(&reply.response.0, &device.0)?;
        let finish = SignInFinish { ticket: reply.ticket, finish: done.upload.into() };
        match self.ask("/v1/signin/finish", &finish)? {
            SignedIn::Done(session) => opened(&session, Wrap::Password, &done.secret).map(Outcome::Done),
            SignedIn::Second(asked) => Ok(Outcome::Second(Waiting { asked, secret: done.secret })),
        }
    }

    /// A code from an app, or a passkey's answer. After a wrong code the same can be tried again a few times.
    pub fn second(&mut self, waiting: &Waiting, code: Option<&str>, passkey: Option<Value>) -> Result<Keys> {
        let body = SecondFinish { ticket: waiting.asked.ticket, code: code.map(Into::into), passkey };
        opened(&self.ask("/v1/signin/second", &body)?, Wrap::Password, &waiting.secret)
    }

    /// Turns the second factor off. A new password and a new code have to follow.
    pub fn recover(&mut self, email: &str, code: &RecoveryCode) -> Result<Keys> {
        let device = self.device();
        let start: Ticket = self.ask("/v1/recover/start", &RecoverStart { email: email.into(), device })?;
        let signature = sign_recovery(&code.signer(), start.ticket, &device).into();
        let session = self.ask("/v1/recover/finish", &RecoverFinish { ticket: start.ticket, signature })?;
        opened(&session, Wrap::Recovery, code.secret())
    }

    /// The question for a passkey that signs in without a password.
    pub fn ask_passkey(&mut self) -> Result<Passkey> {
        let device = self.device();
        self.ask("/v1/passkey/ask", &Device { device })
    }

    /// `secret` is the output of its PRF.
    pub fn sign_in_with_passkey(&mut self, ticket: Id, passkey: Value, secret: &[u8]) -> Result<Keys> {
        opened(&self.ask("/v1/passkey/signin", &Passkey { ticket, passkey })?, Wrap::Passkey, secret)
    }

    // MARK: The account

    pub fn info(&mut self) -> Result<Info> {
        self.tell("/v1/account", &Empty {})
    }

    pub fn name_device(&mut self, keys: &Keys, name: &str) -> Result<()> {
        let name = keys.seal_name(&self.device().0, name).into();
        self.tell::<Empty>("/v1/device/name", &Name { name }).map(|_| ())
    }

    /// Another one, or this one to sign out.
    pub fn remove_device(&mut self, device: PublicKey) -> Result<()> {
        self.tell::<Empty>("/v1/device/remove", &Device { device }).map(|_| ())
    }

    /// Signs out all other devices. No record is touched.
    pub fn change_password(&mut self, keys: &Keys, password: &str, code: Option<&RecoveryCode>) -> Result<()> {
        self.new_password(keys, password, code, 0)
    }

    fn new_password(&mut self, keys: &Keys, password: &str, code: Option<&RecoveryCode>, version: u64) -> Result<()> {
        let (choose, request) = Choose::start(password)?;
        let reply: Message = self.tell("/v1/password/start", &Message { message: request.into() })?;
        let chosen = choose.finish(&reply.message.0)?;
        let new = NewPassword {
            upload: chosen.upload.into(),
            wrap: keys.wrap(Wrap::Password, &chosen.secret).into(),
            recovery: code.map(|c| recovery(keys, c)),
            epoch: keys.epoch,
            version,
        };
        self.tell::<Empty>("/v1/password/finish", &new).map(|_| ())
    }

    /// Replaces the account key, for when a device was stolen. Until the last step everything stays as it was.
    /// `Problem::Behind` means that another device sent something meanwhile: then once more from the start.
    pub fn rotate(
        &mut self,
        keys: &Keys,
        replica: &mut Replica,
        password: &str,
        code: &RecoveryCode,
        device: &str,
    ) -> Result<Keys> {
        self.sync(keys, replica)?;
        let epoch = self.tell::<Epoch>("/v1/rotate", &Empty {})?.epoch;
        let new = Keys::new(keys.account, epoch);
        let mut copy = replica.clone();
        copy.rotate(&new, true)?;
        while let Some(push) = copy.push(&new, now() / 1000)? {
            self.tell::<Empty>("/v1/push", &push)?;
            copy.pushed(&push);
        }
        self.new_password(&new, password, Some(code), replica.version())?;
        *replica = copy;
        // The old name was sealed with the old key.
        self.name_device(&new, device)?;
        Ok(new)
    }

    // MARK: Records

    /// Whether the server has anything newer. Only a hint: nothing is checked.
    pub fn has_news(&mut self, keys: &Keys, version: u64) -> Result<bool> {
        let ask = Pull { epoch: keys.epoch, since: version, after: None };
        match self.tell::<Pulled>("/v1/pull", &ask) {
            Err(Error::Server(Problem::Start)) => Ok(true),
            answer => Ok(answer?.version != version),
        }
    }

    /// Fetches, merges and sends, until there is nothing left to do. Gives the records that are different now.
    pub fn sync(&mut self, keys: &Keys, replica: &mut Replica) -> Result<Vec<Id>> {
        let mut changed = vec![];
        self.exchange(keys, replica, &mut changed).map(|()| changed)
    }

    /// Like `sync`. After an error, the replica is good to go on with, and `changed` has what came in before it.
    pub fn exchange(&mut self, keys: &Keys, replica: &mut Replica, changed: &mut Vec<Id>) -> Result<()> {
        if keys.epoch > replica.epoch() {
            replica.rotate(keys, false)?;
        }
        for _ in 0..10 {
            changed.extend(self.pull(keys, replica)?);
            loop {
                let Some(push) = replica.push(keys, now() / 1000)? else {
                    return Ok(());
                };
                match self.tell::<Empty>("/v1/push", &push) {
                    Ok(_) => replica.pushed(&push),
                    // Another device was faster.
                    Err(Error::Server(Problem::Behind)) => break,
                    Err(error) => return Err(error),
                }
            }
        }
        Err(Error::Server(Problem::Behind))
    }

    fn pull(&mut self, keys: &Keys, replica: &mut Replica) -> Result<Vec<Id>> {
        let mut ask = Pull { epoch: keys.epoch, since: replica.version(), after: None };
        let mut parts: Vec<Pulled> = vec![];
        loop {
            let part: Pulled = match self.tell("/v1/pull", &ask) {
                Err(Error::Server(Problem::Start)) if ask.since > 0 => {
                    replica.restart();
                    ask = Pull { since: 0, after: None, ..ask };
                    parts.clear();
                    continue;
                }
                answer => answer?,
            };
            let next = part.records.last().map(|r| (r.version, r.id));
            let more = part.more;
            parts.push(part);
            if !more {
                return replica.pulled(keys, &parts);
            }
            // Always further, or a bad server could keep this going forever.
            if next.is_none() || next <= ask.after {
                return Err(Error::Tampered);
            }
            ask.after = next;
        }
    }
}
