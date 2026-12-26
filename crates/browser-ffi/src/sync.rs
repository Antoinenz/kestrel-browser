//! An account with the sync server, and the sync itself. All of it waits for the network, so not on the main thread.

use crate::storage::{Cores, Storage};
use browser_core::{disk::Disk, history::Page, store::Bookmark};
use browser_sync::{Changes, Engine, Parts, forget};
use data_encoding::BASE64;
use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeMap,
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use sync_core::{
    Error,
    api::{Code, Empty, Id, Problem, PublicKey, TotpSecret},
    client::{Client, Outcome, Waiting},
    keys::{Keys, RecoveryCode},
    request::{DeviceKey, Signed},
};

#[derive(uniffi::Record)]
pub struct Header {
    pub name: String,
    pub value: String,
}

#[derive(uniffi::Record)]
pub struct Answer {
    pub status: u16,
    pub body: Vec<u8>,
}

/// How the app reaches the server.
#[uniffi::export(with_foreign)]
pub trait Post: Send + Sync {
    /// Sends JSON to this path and waits. Nothing if no answer comes.
    fn send(&self, path: String, body: Vec<u8>, headers: Vec<Header>) -> Option<Answer>;
}

#[derive(Debug, uniffi::Error)]
pub enum SyncError {
    Offline,
    /// The password, the code or the recovery code is wrong.
    Wrong,
    /// The new password is too short.
    WeakPassword,
    /// The device is not signed in, or no longer.
    SignedOut,
    /// Asks for the password again first.
    Prove,
    /// Too many tries.
    Slow,
    /// The account has no more room.
    Full,
    /// No new accounts at the moment.
    Closed,
    /// What the server has is not what the devices sent it.
    Tampered,
    /// The server or the browser is at fault.
    Broken {
        reason: String,
    },
}

impl std::fmt::Display for SyncError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

type Result<T> = std::result::Result<T, SyncError>;

impl From<Error> for SyncError {
    fn from(error: Error) -> Self {
        match error {
            Error::Offline => Self::Offline,
            Error::Password | Error::Server(Problem::SignIn) => Self::Wrong,
            Error::WeakPassword => Self::WeakPassword,
            Error::Tampered | Error::Sealed => Self::Tampered,
            Error::Server(Problem::Epoch) => Self::SignedOut,
            Error::Server(Problem::Prove) => Self::Prove,
            Error::Server(Problem::Slow) => Self::Slow,
            Error::Server(Problem::Full) => Self::Full,
            Error::Server(Problem::Closed) => Self::Closed,
            other => Self::Broken { reason: other.to_string() },
        }
    }
}

/// For requests that are signed, where the only thing that can be wrong is the device.
fn signed_in(error: Error) -> SyncError {
    if error == Error::Server(Problem::SignIn) { SyncError::SignedOut } else { error.into() }
}

#[derive(uniffi::Record)]
pub struct SyncDevice {
    /// For `remove_device`.
    pub id: Vec<u8>,
    pub name: String,
    pub is_this: bool,
    /// Seconds since 1970, on this day.
    pub seen: i64,
}

#[derive(uniffi::Record)]
pub struct AccountInfo {
    pub email: String,
    /// The one that was used last comes first.
    pub devices: Vec<SyncDevice>,
    /// Whether signing in needs a code from an app.
    pub has_codes: bool,
    pub bytes: u64,
    pub max_bytes: u64,
}

/// What came from other devices. It is on disk and in every `Core` already.
#[derive(uniffi::Record)]
pub struct Synced {
    /// There is a new profile, or one has another name or color.
    pub profiles: bool,
    /// Something is different in the bookmarks of these profiles.
    pub bookmarks: Vec<i64>,
    pub history: Vec<i64>,
}

/// Three steps on the way in, each with what the next one needs.
enum Step {
    Out,
    /// A code was sent to this address.
    SigningUp {
        email: String,
        ticket: Id,
        client: Client<'static>,
        secret: DeviceSecret,
    },
    /// The password was right, and a code from an app is needed.
    Second {
        email: String,
        waiting: Waiting,
        client: Client<'static>,
        secret: DeviceSecret,
    },
    In {
        email: String,
        engine: Box<Engine>,
        /// While it is asked again who is there.
        proving: Option<Waiting>,
    },
}

type DeviceSecret = [u8; 32];

/// What the keychain keeps.
#[derive(Serialize, Deserialize)]
struct Kept {
    email: String,
    account: String,
    epoch: u32,
    main: String,
    device: String,
}

#[derive(uniffi::Object)]
pub struct Account {
    disk: Arc<Disk>,
    cores: Cores,
    post: Arc<dyn Post>,
    step: Mutex<Step>,
}

#[uniffi::export]
impl Storage {
    /// `kept` is what the account gave to be kept, or nothing. If that makes no sense, nobody is signed in.
    pub fn account(&self, post: Arc<dyn Post>, kept: Option<Vec<u8>>) -> Arc<Account> {
        let account = Account { disk: self.disk.clone(), cores: self.cores.clone(), post, step: Mutex::new(Step::Out) };
        if let Some((email, keys, secret)) = kept.as_deref().and_then(open) {
            account.enter(email, account.client(&secret), keys, secret);
        }
        Arc::new(account)
    }
}

/// To write down before signing up, and with every new password after it was used.
#[uniffi::export]
pub fn new_recovery_code() -> String {
    RecoveryCode::new().text().to_string()
}

/// The shortest password that is taken.
#[uniffi::export]
pub fn shortest_password() -> u32 {
    sync_core::password::MIN as u32
}

#[uniffi::export]
impl Account {
    /// The address, if someone is signed in.
    pub fn email(&self) -> Option<String> {
        match &*self.step() {
            Step::In { email, .. } => Some(email.clone()),
            _ => None,
        }
    }

    // MARK: Signing up and in

    /// Sends a code to the address.
    pub fn send_code(&self, email: &str) -> Result<()> {
        let secret = *DeviceKey::new().secret();
        let mut client = self.client(&secret);
        let ticket = client.send_code(email.trim(), "")?;
        *self.step() = Step::SigningUp { email: email.trim().into(), ticket, client, secret };
        Ok(())
    }

    /// `code` is the one from the email, `recovery` one that the user has kept. Returns what to keep in the keychain.
    pub fn sign_up(&self, code: &str, password: &str, recovery: &str, device: &str) -> Result<Vec<u8>> {
        let recovery = RecoveryCode::read(recovery)?;
        let mut step = self.step();
        let Step::SigningUp { email, ticket, client, secret } = &mut *step else { return Err(SyncError::SignedOut) };
        let keys = client.sign_up(*ticket, code.trim(), password, &recovery, device)?;
        let (email, secret) = (email.clone(), *secret);
        drop(step);
        Ok(self.enter(email, self.client(&secret), keys, secret))
    }

    /// Nothing if a code from an app is needed too: then `second`.
    pub fn sign_in(&self, email: &str, password: &str, device: &str) -> Result<Option<Vec<u8>>> {
        let secret = *DeviceKey::new().secret();
        let mut client = self.client(&secret);
        match client.sign_in(email.trim(), password)? {
            Outcome::Done(keys) => {
                client.name_device(&keys, device)?;
                Ok(Some(self.enter(email.trim().into(), client, keys, secret)))
            }
            // Passkeys need a paid Apple account, see docs/15-sync.md.
            Outcome::Second(waiting) if !waiting.asked.code => {
                Err(SyncError::Broken { reason: "needs a passkey".into() })
            }
            Outcome::Second(waiting) => {
                *self.step() = Step::Second { email: email.trim().into(), waiting, client, secret };
                Ok(None)
            }
        }
    }

    pub fn second(&self, code: &str, device: &str) -> Result<Vec<u8>> {
        let mut step = self.step();
        let Step::Second { email, waiting, client, secret } = &mut *step else { return Err(SyncError::SignedOut) };
        let keys = client.second(waiting, Some(code.trim()), None)?;
        client.name_device(&keys, device)?;
        let (email, secret) = (email.clone(), *secret);
        drop(step);
        Ok(self.enter(email, self.client(&secret), keys, secret))
    }

    /// Signs in without password and codes, and sets a new password with a new recovery code. Signs out all others.
    pub fn recover(
        &self,
        email: &str,
        recovery: &str,
        password: &str,
        next_recovery: &str,
        device: &str,
    ) -> Result<Vec<u8>> {
        let (recovery, next) = (RecoveryCode::read(recovery)?, RecoveryCode::read(next_recovery)?);
        // Before the old code is used up.
        if password.chars().count() < sync_core::password::MIN {
            return Err(SyncError::WeakPassword);
        }
        let secret = *DeviceKey::new().secret();
        let mut client = self.client(&secret);
        let keys = client.recover(email.trim(), &recovery)?;
        client.change_password(&keys, password, Some(&next))?;
        client.name_device(&keys, device)?;
        Ok(self.enter(email.trim().into(), client, keys, secret))
    }

    // MARK: The account

    pub fn info(&self) -> Result<AccountInfo> {
        self.with(|client, keys| {
            let this = client.device();
            let info = client.info()?;
            let mut devices: Vec<_> = info
                .devices
                .into_iter()
                .map(|d| SyncDevice {
                    name: keys.open_name(&d.device.0, &d.name.0).unwrap_or_default(),
                    is_this: d.device == this,
                    seen: i64::from(d.seen) * 86_400,
                    id: d.device.0.to_vec(),
                })
                .collect();
            devices.sort_by_key(|d| (!d.is_this, -d.seen, d.name.clone()));
            let (email, has_codes) = (info.email, info.codes);
            Ok(AccountInfo { email, devices, has_codes, bytes: info.bytes, max_bytes: info.max_bytes })
        })
    }

    /// Signs out another device. What it has already stays on it.
    pub fn remove_device(&self, id: &[u8]) -> Result<()> {
        let device = PublicKey(id.try_into().map_err(|_| SyncError::Broken { reason: "no device".into() })?);
        self.with(|client, _| client.remove_device(device))
    }

    /// Before what needs it. True if a code from an app has to follow, with `prove_second`.
    pub fn prove(&self, password: &str) -> Result<bool> {
        let mut step = self.step();
        let Step::In { email, engine, proving } = &mut *step else { return Err(SyncError::SignedOut) };
        Ok(match engine.client().sign_in(email, password)? {
            Outcome::Done(_) => false,
            Outcome::Second(waiting) => {
                *proving = Some(waiting);
                true
            }
        })
    }

    pub fn prove_second(&self, code: &str) -> Result<()> {
        let mut step = self.step();
        let Step::In { engine, proving, .. } = &mut *step else { return Err(SyncError::SignedOut) };
        let waiting = proving.as_ref().ok_or(SyncError::Prove)?;
        engine.client().second(waiting, Some(code.trim()), None)?;
        *proving = None;
        Ok(())
    }

    /// Signs out all other devices.
    pub fn change_password(&self, password: &str) -> Result<()> {
        self.with(|client, keys| client.change_password(keys, password, None))
    }

    /// The secret for an app that shows codes, in base32. They are asked for once `start_codes` got the first one.
    pub fn new_codes(&self) -> Result<CodesSecret> {
        let new: TotpSecret = self.with(|client, _| client.tell("/v1/totp/start", &Empty {}))?;
        Ok(CodesSecret { ticket: new.ticket.0.to_vec(), secret: new.secret })
    }

    pub fn start_codes(&self, secret: &CodesSecret, code: &str) -> Result<()> {
        let ticket = Id(secret.ticket[..].try_into().map_err(|_| SyncError::Broken { reason: "no ticket".into() })?);
        let body = Code { ticket, code: code.trim().into() };
        // Here a wrong code is the likely reason, not the device.
        let mut step = self.step();
        let Step::In { engine, .. } = &mut *step else { return Err(SyncError::SignedOut) };
        Ok(engine.client().tell::<Empty>("/v1/totp/finish", &body).map(drop)?)
    }

    pub fn stop_codes(&self) -> Result<()> {
        self.with(|client, _| client.tell::<Empty>("/v1/totp/off", &Empty {}).map(drop))
    }

    /// Everything the server has. What is on the devices stays there.
    pub fn delete_account(&self) -> Result<()> {
        self.with(|client, _| client.tell::<Empty>("/v1/account/delete", &Empty {}).map(drop))?;
        self.leave();
        Ok(())
    }

    /// Always works on this side. False if the server did not hear about it and still lists the device.
    pub fn sign_out(&self) -> bool {
        let told = self.with(|client, _| client.remove_device(client.device()));
        self.leave();
        matches!(told, Ok(()) | Err(SyncError::SignedOut))
    }

    // MARK: Syncing

    pub fn sync(&self, bookmarks: bool, history: bool) -> Result<Synced> {
        let mut step = self.step();
        let Step::In { engine, .. } = &mut *step else { return Err(SyncError::SignedOut) };
        let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or(Duration::ZERO).as_secs().cast_signed();
        let mut changes = Changes::default();
        let result = engine.run(Parts { bookmarks, history }, now, &mut changes);
        drop(step);
        let synced = self.spread(changes);
        match result {
            Ok(()) => Ok(synced),
            Err(browser_sync::Error::Store(reason)) => Err(SyncError::Broken { reason }),
            Err(browser_sync::Error::Sync(error)) => Err(signed_in(error)),
        }
    }

    /// After `Tampered`, if the user wants it: merges with what the server has as a new device would.
    pub fn start_over(&self) {
        self.disk.ask(forget);
        if let Step::In { engine, .. } = &mut *self.step() {
            engine.start_over();
        }
    }
}

#[derive(uniffi::Record)]
pub struct CodesSecret {
    pub ticket: Vec<u8>,
    pub secret: String,
}

impl Account {
    fn step(&self) -> MutexGuard<'_, Step> {
        self.step.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn client(&self, secret: &DeviceSecret) -> Client<'static> {
        let post = self.post.clone();
        let send = move |path: &str, body: &[u8], signed: Option<&Signed>| {
            let header = |name: &str, value: &str| Header { name: name.into(), value: value.into() };
            let headers = signed.map_or_else(Vec::new, |s| {
                vec![
                    header("Content-Digest", &s.digest),
                    header("Signature-Input", &s.input),
                    header("Signature", &s.signature),
                ]
            });
            let answer = post.send(path.to_owned(), body.to_vec(), headers).ok_or(Error::Offline)?;
            Ok((answer.status, answer.body))
        };
        Client::new(DeviceKey::from(secret), Box::new(send))
    }

    /// Returns what to keep.
    fn enter(&self, email: String, client: Client<'static>, keys: Keys, secret: DeviceSecret) -> Vec<u8> {
        let kept = Kept {
            email: email.clone(),
            account: BASE64.encode(&keys.account.0),
            epoch: keys.epoch,
            main: BASE64.encode(&keys.main()[..]),
            device: BASE64.encode(&secret),
        };
        let engine = Box::new(Engine::new(self.disk.clone(), client, keys));
        *self.step() = Step::In { email, engine, proving: None };
        serde_json::to_vec(&kept).expect("only texts")
    }

    fn leave(&self) {
        *self.step() = Step::Out;
        self.disk.ask(forget);
    }

    fn with<T>(&self, ask: impl FnOnce(&mut Client<'static>, &Keys) -> sync_core::Result<T>) -> Result<T> {
        let mut step = self.step();
        let Step::In { engine, .. } = &mut *step else { return Err(SyncError::SignedOut) };
        let keys = engine.keys().clone();
        ask(engine.client(), &keys).map_err(signed_in)
    }

    /// To what is in memory.
    fn spread(&self, changes: Changes) -> Synced {
        type Of = (Vec<(Option<Bookmark>, Option<Bookmark>)>, Vec<(String, Option<Page>)>);
        let mut by_profile = BTreeMap::<i64, Of>::new();
        for (profile, before, after) in changes.bookmarks {
            by_profile.entry(profile).or_default().0.push((before, after));
        }
        for (profile, url, page) in changes.pages {
            by_profile.entry(profile).or_default().1.push((url, page));
        }
        let cores: Vec<_> = {
            let cores = self.cores.lock().unwrap_or_else(PoisonError::into_inner);
            cores.iter().filter_map(|(id, core)| Some((*id, core.upgrade()?))).collect()
        };
        for (id, core) in cores {
            if let Some((marks, pages)) = by_profile.get(&id) {
                core.take(marks, pages);
            }
        }
        let some = |is: fn(&Of) -> bool| by_profile.iter().filter(|(_, of)| is(of)).map(|(id, _)| *id).collect();
        Synced {
            profiles: changes.profiles,
            bookmarks: some(|of| !of.0.is_empty()),
            history: some(|of| !of.1.is_empty()),
        }
    }
}

fn open(kept: &[u8]) -> Option<(String, Keys, DeviceSecret)> {
    let kept: Kept = serde_json::from_slice(kept).ok()?;
    let read = |text: &str| BASE64.decode(text.as_bytes()).ok();
    let main: [u8; 32] = read(&kept.main)?.try_into().ok()?;
    let keys = Keys::from(Id(read(&kept.account)?.try_into().ok()?), kept.epoch, main.into());
    Some((kept.email, keys, read(&kept.device)?.try_into().ok()?))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Core;
    use data_encoding::BASE32_NOPAD;
    use std::{
        io::{Read, Write},
        net::{SocketAddr, TcpStream},
        path::{Path, PathBuf},
    };
    use sync_server::{App, Config, SignUp, mail::Mail, new_secret, serve, totp};

    const EMAIL: &str = "maui@example.org";
    const PASSWORD: &str = "slow the sun down";

    struct Http(SocketAddr);

    impl Post for Http {
        fn send(&self, path: String, body: Vec<u8>, headers: Vec<Header>) -> Option<Answer> {
            let mut stream = TcpStream::connect(self.0).ok()?;
            let mut head = format!("POST {path} HTTP/1.1\r\nHost: sync\r\nConnection: close\r\n");
            head += &format!("Content-Length: {}\r\n", body.len());
            headers.iter().for_each(|h| head += &format!("{}: {}\r\n", h.name, h.value));
            stream.write_all(&[head.as_bytes(), b"\r\n", &body].concat()).ok()?;
            let mut answer = vec![];
            stream.read_to_end(&mut answer).ok()?;
            let end = answer.windows(4).position(|w| w == b"\r\n\r\n")?;
            let status = String::from_utf8_lossy(&answer[..end]).split(' ').nth(1)?.parse().ok()?;
            Some(Answer { status, body: answer[end + 4..].to_vec() })
        }
    }

    type Mails = Arc<Mutex<Vec<(String, String)>>>;

    fn server(folder: &Path) -> (Arc<dyn Post>, Mails) {
        let mails = Mails::default();
        let config = Config {
            sign_up: SignUp::Open,
            mail: Mail::Keep(mails.clone()),
            domain: None,
            address_header: None,
            max_bytes: 1 << 20,
            max_records: 1000,
            max_feedback: 0,
        };
        let app = Arc::new(App::new(&new_secret(), &folder.join("sync.db"), config).unwrap());
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let address = listener.local_addr().unwrap();
        std::thread::spawn(move || {
            let runtime = tokio::runtime::Builder::new_multi_thread().worker_threads(1).enable_all().build().unwrap();
            runtime.block_on(async { serve(app, tokio::net::TcpListener::from_std(listener).unwrap()).await })
        });
        (Arc::new(Http(address)), mails)
    }

    struct Folder(PathBuf);

    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn browser(folder: &Path, name: &str) -> (Storage, Arc<Core>) {
        let storage = Storage::open(folder.join(name).to_str().unwrap()).unwrap();
        storage.add_profile("Home", name, "", "").unwrap();
        let core = storage.core(1);
        (storage, core)
    }

    fn marks(core: &Core) -> Vec<String> {
        core.bookmarks().into_iter().map(|b| b.title).collect()
    }

    #[test]
    fn an_account_from_beginning_to_end() {
        let folder = Folder(std::env::temp_dir().join(format!("browser-account-{}", std::process::id())));
        std::fs::create_dir_all(&folder.0).unwrap();
        let (post, mails) = server(&folder.0);
        let (mac, on_mac) = browser(&folder.0, "mac");
        on_mac.save_bookmark("https://kea.nz/", "Kea");
        on_mac.record_visit("https://kea.nz/", "Kea");

        let account = mac.account(post.clone(), None);
        assert!(account.email().is_none() && matches!(account.sync(true, true), Err(SyncError::SignedOut)));
        account.send_code(EMAIL).unwrap();
        let text = mails.lock().unwrap()[0].1.clone();
        let code: String = text.lines().next().unwrap().chars().filter(char::is_ascii_digit).collect();
        let recovery = new_recovery_code();
        assert!(matches!(account.sign_up(&code, "short", &recovery, "Mac"), Err(SyncError::WeakPassword)));
        let kept = account.sign_up(&code, PASSWORD, &recovery, "Māui's Mac").unwrap();
        assert!(account.sync(true, true).unwrap().bookmarks.is_empty());
        // Opened again with what the keychain has kept.
        assert!(mac.account(post.clone(), Some(b"nonsense".to_vec())).email().is_none());
        let account = mac.account(post.clone(), Some(kept));
        assert_eq!(account.email().as_deref(), Some(EMAIL));

        let (laptop, on_laptop) = browser(&folder.0, "laptop");
        on_laptop.save_bookmark("https://weka.nz/", "Weka");
        let other = laptop.account(post.clone(), None);
        assert!(matches!(other.sign_in(EMAIL, "not the password", "Laptop"), Err(SyncError::Wrong)));
        assert!(other.sign_in(EMAIL, PASSWORD, "Laptop").unwrap().is_some());
        let synced = other.sync(true, true).unwrap();
        assert_eq!((synced.profiles, synced.bookmarks, synced.history), (false, vec![1], vec![1]));
        assert_eq!(on_laptop.recent_pages("", 9)[0].title, "Kea");
        let before = on_mac.history_version();
        account.sync(true, true).unwrap();
        assert_eq!((marks(&on_mac), marks(&on_laptop)), (marks(&on_laptop), vec!["Kea".into(), "Weka".into()]));
        assert_eq!(on_mac.history_version(), before);
        // Deleted here, and gone from memory there.
        on_mac.forget_bookmark("https://kea.nz/", None);
        on_mac.forget_page("https://kea.nz/");
        account.sync(true, true).unwrap();
        other.sync(true, true).unwrap();
        assert!(marks(&on_laptop) == ["Weka"] && on_laptop.recent_pages("", 9).is_empty());

        // Codes from an app, and what needs a proof.
        let new = account.new_codes().unwrap();
        let secret = BASE32_NOPAD.decode(new.secret.as_bytes()).unwrap();
        let step = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs() / 30;
        let code = |step| format!("{:06}", totp::code(&secret, step));
        assert!(matches!(account.start_codes(&new, "12345"), Err(SyncError::Wrong)));
        account.start_codes(&new, &code(step)).unwrap();
        let info = account.info().unwrap();
        assert!(info.has_codes && info.email == EMAIL && info.bytes > 0);
        let names: Vec<_> = info.devices.iter().map(|d| (&d.name[..], d.is_this)).collect();
        assert_eq!(names, [("Māui's Mac", true), ("Laptop", false)]);
        assert!(matches!(account.prove("wrong"), Err(SyncError::Wrong)));
        assert!(account.prove(PASSWORD).unwrap());
        account.prove_second(&code(step + 1)).unwrap();
        account.change_password("another long password").unwrap();
        assert!(matches!(other.sync(true, true), Err(SyncError::SignedOut)), "all others are out");
        account.stop_codes().unwrap();

        // A lost password.
        let next = new_recovery_code();
        assert!(matches!(other.recover(EMAIL, &next, PASSWORD, &next, "Laptop"), Err(SyncError::Wrong)));
        other.recover(EMAIL, &recovery, PASSWORD, &next, "Laptop").unwrap();
        other.sync(true, true).unwrap();
        assert!(matches!(account.info(), Err(SyncError::SignedOut)));
        assert!(account.sign_in(EMAIL, PASSWORD, "Mac").unwrap().is_some());
        other.start_over();
        assert!(other.sync(true, true).unwrap().bookmarks.is_empty());
        assert!(other.sign_out() && other.email().is_none());
        assert_eq!(marks(&on_laptop), ["Weka"], "what is here stays");
        account.delete_account().unwrap();
        assert!(account.email().is_none());
        assert!(matches!(account.sign_in(EMAIL, PASSWORD, "Mac"), Err(SyncError::Wrong)));
    }
}
