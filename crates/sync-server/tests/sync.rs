//! A real server on this computer, with a file of its own, and clients that talk to it over HTTP.

use rusqlite::Connection;
use serde_json::{Value, json};
use std::{
    io::{Read, Write},
    net::{SocketAddr, TcpStream},
    path::PathBuf,
    sync::{
        Arc, Mutex, MutexGuard,
        atomic::{AtomicUsize, Ordering::Relaxed},
    },
    time::{SystemTime, UNIX_EPOCH},
};
use sync_core::{
    Error, Result,
    api::*,
    client::{Client, Outcome, Waiting},
    feedback,
    keys::{Keys, RecoveryCode, Wrap},
    random,
    replica::Replica,
    request::{DeviceKey, Signed},
};
use sync_server::{App, Config, SignUp, mail::Mail, new_secret, serve, totp};
use webauthn_authenticator_rs::{WebauthnAuthenticator, softpasskey::SoftPasskey};
use webauthn_rs::prelude::Url;

const MAUI: &str = "maui@example.org";
const PASSWORD: &str = "slow the sun down";

type Mails = Arc<Mutex<Vec<(String, String)>>>;

struct Server {
    address: SocketAddr,
    app: Arc<App>,
    folder: PathBuf,
    mails: Mails,
    /// Every password takes 256 MB, so only two tests run at once.
    _turn: MutexGuard<'static, ()>,
}

impl Server {
    fn start() -> Self {
        Self::with(SignUp::Open, 100 << 20, 200_000)
    }

    fn with(sign_up: SignUp, max_bytes: u64, max_records: u64) -> Self {
        static TURNS: [Mutex<()>; 2] = [Mutex::new(()), Mutex::new(())];
        static NEXT: AtomicUsize = AtomicUsize::new(0);
        let turn = TURNS[NEXT.fetch_add(1, Relaxed) % 2].lock().unwrap_or_else(|e| e.into_inner());
        let folder = std::env::temp_dir().join(format!("sync-server-{:032x}", u128::from_be_bytes(random())));
        std::fs::create_dir_all(&folder).unwrap();
        let mails = Mails::default();
        let config = Config {
            sign_up,
            mail: Mail::Keep(mails.clone()),
            domain: Some("sync.example.org".into()),
            address_header: Some("x-from".into()),
            max_bytes,
            max_records,
            max_feedback: 16 << 10,
        };
        let app = Arc::new(App::new(&new_secret(), &folder.join("sync.db"), config).unwrap());
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let address = listener.local_addr().unwrap();
        let service = app.clone();
        std::thread::spawn(move || {
            let runtime = tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build().unwrap();
            runtime.block_on(async { serve(service, tokio::net::TcpListener::from_std(listener).unwrap()).await })
        });
        Self { address, app, folder, mails, _turn: turn }
    }

    fn client(&self) -> Client<'static> {
        self.client_with(DeviceKey::new())
    }

    fn client_with(&self, key: DeviceKey) -> Client<'static> {
        let address = self.address;
        Client::new(key, Box::new(move |path, body, signed| post(address, path, body, signed, "192.0.2.1")))
    }

    /// The digits in the last email to this address.
    fn code(&self, email: &str) -> String {
        let mails = self.mails.lock().unwrap();
        let text = &mails.iter().rev().find(|(to, _)| to == email).expect("an email").1;
        let line = text.lines().next().unwrap();
        line.chars().filter(char::is_ascii_digit).collect()
    }

    fn sign_up(&self, email: &str) -> (Client<'static>, Keys, RecoveryCode) {
        let mut client = self.client();
        let ticket = client.send_code(email, "").unwrap();
        let code = RecoveryCode::new();
        let keys = client.sign_up(ticket, &self.code(email), PASSWORD, &code, "Māui's Mac").unwrap();
        (client, keys, code)
    }

    fn sign_in(&self) -> (Client<'static>, Keys) {
        let mut client = self.client();
        let keys = done(client.sign_in(MAUI, PASSWORD));
        (client, keys)
    }

    fn db(&self) -> Connection {
        Connection::open(self.folder.join("sync.db")).unwrap()
    }

    /// Everything that is on the disk.
    fn files(&self) -> Vec<u8> {
        std::fs::read_dir(&self.folder).unwrap().flat_map(|f| std::fs::read(f.unwrap().path()).unwrap()).collect()
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.folder);
    }
}

fn post(address: SocketAddr, path: &str, body: &[u8], signed: Option<&Signed>, from: &str) -> Result<(u16, Vec<u8>)> {
    let mut stream = TcpStream::connect(address).map_err(|_| Error::Offline)?;
    let mut head = format!("POST {path} HTTP/1.1\r\nHost: sync\r\nConnection: close\r\nX-From: {from}\r\n");
    head += &format!("Content-Length: {}\r\n", body.len());
    if let Some(Signed { digest, input, signature }) = signed {
        head += &format!("Content-Digest: {digest}\r\nSignature-Input: {input}\r\nSignature: {signature}\r\n");
    }
    stream.write_all(&[head.as_bytes(), b"\r\n", body].concat()).map_err(|_| Error::Offline)?;
    let mut answer = vec![];
    stream.read_to_end(&mut answer).map_err(|_| Error::Offline)?;
    let end = answer.windows(4).position(|w| w == b"\r\n\r\n").ok_or(Error::Offline)?;
    let head = String::from_utf8_lossy(&answer[..end]).to_lowercase();
    assert!(!head.contains("chunked"));
    let status = head.split(' ').nth(1).and_then(|s| s.parse().ok()).ok_or(Error::Offline)?;
    Ok((status, answer[end + 4..].to_vec()))
}

fn done(outcome: Result<Outcome>) -> Keys {
    match outcome.unwrap() {
        Outcome::Done(keys) => keys,
        Outcome::Second(_) => panic!("asked for a second factor"),
    }
}

fn second(outcome: Result<Outcome>) -> Waiting {
    match outcome.unwrap() {
        Outcome::Done(_) => panic!("did not ask for a second factor"),
        Outcome::Second(waiting) => waiting,
    }
}

fn problem<T>(result: Result<T>) -> Problem {
    match result.err() {
        Some(Error::Server(problem)) => problem,
        other => panic!("{other:?}"),
    }
}

fn seconds() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs()
}

fn bookmark(replica: &mut Replica, keys: &Keys, url: &str, title: &str) -> Id {
    replica.put(keys, "bookmark", &["profile", "Birds", url], &[("title", json!(title))], seconds() * 1000).unwrap()
}

fn titles(replica: &Replica) -> Vec<String> {
    let mut all: Vec<_> =
        replica.iter().map(|(_, r)| format!("{} {}", r.name[2], r.get("title").unwrap().as_str().unwrap())).collect();
    all.sort();
    all
}

#[test]
fn two_devices_sync_and_the_file_says_nothing() {
    let server = Server::start();
    let (mut mac, keys, code) = server.sign_up(MAUI);
    let mut on_mac = Replica::new(&keys, 1);
    bookmark(&mut on_mac, &keys, "https://kereru.example/", "Kererū");
    bookmark(&mut on_mac, &keys, "https://takahe.example/", "Takahē");
    mac.sync(&keys, &mut on_mac).unwrap();

    let (mut laptop, same_keys) = server.sign_in();
    assert_eq!(same_keys.main(), keys.main());
    laptop.name_device(&keys, "Hina's laptop").unwrap();
    let mut on_laptop = Replica::new(&keys, 2);
    bookmark(&mut on_laptop, &keys, "https://kaka.example/", "Kākā");
    let id = bookmark(&mut on_laptop, &keys, "https://takahe.example/", "Takahē, not extinct");
    laptop.sync(&keys, &mut on_laptop).unwrap();
    on_mac.delete(
        keys.record_id("bookmark", &["profile", "Birds", "https://kereru.example/"].map(String::from)),
        u64::MAX >> 20,
    );
    let changed = mac.sync(&keys, &mut on_mac).unwrap();
    assert!(changed.len() == 2 && changed.contains(&id));
    laptop.sync(&keys, &mut on_laptop).unwrap();
    assert_eq!(titles(&on_mac), ["https://kaka.example/ Kākā", "https://takahe.example/ Takahē, not extinct"]);
    assert_eq!(titles(&on_mac), titles(&on_laptop));

    let info = mac.info().unwrap();
    let names = info.devices.iter().map(|d| keys.open_name(&d.device.0, &d.name.0).unwrap()).collect::<Vec<_>>();
    assert!(names.contains(&"Māui's Mac".into()) && names.contains(&"Hina's laptop".into()));
    assert_eq!((&info.email[..], info.records, info.bytes), (MAUI, 3, 3 * 256));

    let files = server.files();
    assert!(files.len() > 10_000 && files.windows(6).any(|w| w == b"SQLite"));
    let secrets: Vec<Vec<u8>> = vec![
        MAUI.into(),
        "maui".into(),
        PASSWORD.into(),
        "example".into(),
        "https".into(),
        "Takah".into(),
        "bookmark".into(),
        "title".into(),
        "profile".into(),
        "Birds".into(),
        "laptop".into(),
        "Mac".into(),
        code.secret().into(),
        code.text().as_bytes().into(),
        keys.main()[..].into(),
    ];
    for secret in secrets {
        assert!(!files.windows(secret.len()).any(|w| w == secret), "{}", String::from_utf8_lossy(&secret));
    }
}

#[test]
fn devices_that_push_at_once_all_get_through() {
    let server = Server::start();
    let (mac, keys, _) = server.sign_up(MAUI);
    let others = [server.sign_in().0, server.sign_in().0];
    let devices: Vec<_> = [mac].into_iter().chain(others).zip(1u32..).collect();
    let mut replicas: Vec<(Client, Replica)> = std::thread::scope(|scope| {
        let work = devices.into_iter().map(|(mut client, number)| {
            let keys = &keys;
            scope.spawn(move || {
                let mut replica = Replica::new(keys, number);
                for i in 0..10 {
                    bookmark(&mut replica, keys, &format!("https://{number}.example/{i}"), "Mine");
                    bookmark(&mut replica, keys, "https://shared.example/", &format!("{number} {i}"));
                    // Ten rounds can still be too few if the others are always faster.
                    while let Err(error) = client.sync(keys, &mut replica) {
                        assert_eq!(error, Error::Server(Problem::Behind));
                    }
                }
                (client, replica)
            })
        });
        work.collect::<Vec<_>>().into_iter().map(|w| w.join().unwrap()).collect()
    });
    for (client, replica) in &mut replicas {
        client.sync(&keys, replica).unwrap();
    }
    assert_eq!(titles(&replicas[0].1).len(), 31);
    assert!(replicas.iter().all(|(_, r)| titles(r) == titles(&replicas[0].1)));
}

#[test]
fn only_the_password_signs_in() {
    let server = Server::start();
    let (_, keys, _) = server.sign_up(MAUI);
    let mut client = server.client();
    assert_eq!(client.sign_in(MAUI, "slow the sun up!").err(), Some(Error::Password));
    assert_eq!(client.sign_in("hina@example.org", PASSWORD).err(), Some(Error::Password), "no such account");
    assert_eq!(done(client.sign_in(" Maui@Example.org", PASSWORD)).main(), keys.main());
    // Both kinds of address get an answer of the same form.
    let ask = |email: &str| {
        let (_, request) = sync_core::password::SignIn::start(PASSWORD).unwrap();
        let start = json!({ "email": email, "request": Bytes(request), "device": PublicKey([1; 32]) });
        let answer = post(server.address, "/v1/signin/start", start.to_string().as_bytes(), None, "192.0.2.7");
        let (status, answer) = answer.unwrap();
        (status, answer.len())
    };
    assert_eq!(ask(MAUI), ask("hina@example.org"));
    // Until there were too many. Then the right one does not help either, but only for that address.
    let last = (0..20).map(|_| ask(MAUI).0).collect::<Vec<_>>();
    assert_eq!((last[0], last[19]), (200, 429));
    assert_eq!(problem(server.client().sign_in(MAUI, PASSWORD)), Problem::Slow);
    // Who is signed in does not notice, also not when something needs a fresh sign-in.
    assert!(client.info().is_ok());
    done(client.sign_in(MAUI, PASSWORD));
}

#[test]
fn signing_up_needs_the_code_from_the_email() {
    let server = Server::start();
    server.sign_up(MAUI);
    let mut client = server.client();
    let ticket = client.send_code("hina@example.org", "").unwrap();
    let recovery = RecoveryCode::new();
    let mut try_code = |ticket, code: &str| client.sign_up(ticket, code, PASSWORD, &recovery, "Mac").map(|_| ());
    let right = server.code("hina@example.org");
    let wrong = if right == "00000000" { "00000001" } else { "00000000" };
    for _ in 0..4 {
        assert_eq!(problem(try_code(ticket, wrong)), Problem::SignIn);
    }
    assert_eq!(try_code(ticket, &format!("{} {}", &right[..4], &right[4..])), Ok(()));
    assert_eq!(problem(try_code(ticket, &right)), Problem::SignIn, "used");

    // An address with an account gets another email, and the caller sees no difference.
    let mut client = server.client();
    let ticket = client.send_code(MAUI, "").unwrap();
    assert!(server.mails.lock().unwrap().last().unwrap().1.contains("one already"));
    for _ in 0..5 {
        assert_eq!(problem(client.sign_up(ticket, wrong, PASSWORD, &recovery, "Mac")), Problem::SignIn);
    }
    assert_eq!(client.sign_up(ticket, wrong, "too short", &recovery, "Mac").err(), Some(Error::WeakPassword));
    // Five wrong ones are the end, also for the right one.
    let ticket = client.send_code("rona@example.org", "").unwrap();
    for _ in 0..5 {
        assert!(client.sign_up(ticket, "1", PASSWORD, &recovery, "Mac").is_err());
    }
    assert!(client.sign_up(ticket, &server.code("rona@example.org"), PASSWORD, &recovery, "Mac").is_err());
}

#[test]
fn an_invitation_can_be_needed() {
    let server = Server::with(SignUp::Invitation("moa".into()), 1 << 20, 200_000);
    let mut client = server.client();
    assert_eq!(problem(client.send_code(MAUI, "")), Problem::Closed);
    assert_eq!(problem(client.send_code("no address", "moa")), Problem::Bad);
    assert!(client.send_code(MAUI, "moa").is_ok());
    drop(server);
    let server = Server::with(SignUp::Closed, 1 << 20, 200_000);
    assert_eq!(problem(server.client().send_code(MAUI, "moa")), Problem::Closed);
    assert!(server.mails.lock().unwrap().is_empty());
}

#[test]
fn a_request_counts_once_and_for_its_device() {
    let server = Server::start();
    let key = DeviceKey::new();
    let mut client = server.client();
    let ticket = client.send_code(MAUI, "").unwrap();
    client.sign_up(ticket, &server.code(MAUI), PASSWORD, &RecoveryCode::new(), "Mac").unwrap();
    let secret = key.secret();
    let mut other = server.client_with(key);
    done(other.sign_in(MAUI, PASSWORD));

    let send = |signed: &Signed, path: &str, body: &[u8]| {
        post(server.address, path, body, Some(signed), "192.0.2.1").unwrap().0
    };
    let key = DeviceKey::from(&secret);
    let signed = key.sign("/v1/account", b"{}", seconds() * 1000 + 60_000);
    assert_eq!(send(&signed, "/v1/account/delete", b"{}"), 401, "for something else");
    assert_eq!(send(&signed, "/v1/account", b"{}"), 200);
    assert_eq!(send(&signed, "/v1/account", b"{}"), 401, "again");
    assert_eq!(send(&key.sign("/v1/account", b"{}", 5), "/v1/account", b"{}"), 401, "an old number");
    let stranger = DeviceKey::new().sign("/v1/account", b"{}", u64::MAX >> 1);
    assert_eq!(send(&stranger, "/v1/account", b"{}"), 401);
    assert_eq!(post(server.address, "/v1/account", b"{}", None, "192.0.2.1").unwrap().0, 401);

    client.remove_device(key.public()).unwrap();
    let signed = key.sign("/v1/account", b"{}", seconds() * 1000 + 120_000);
    assert_eq!(send(&signed, "/v1/account", b"{}"), 401, "removed");
    // Somebody else's account does not get hold of this device by naming its key.
    let (mut hina, _, _) = server.sign_up("hina@example.org");
    hina.remove_device(client.device()).unwrap();
    assert!(client.info().is_ok());
    let mut thief = server.client_with(DeviceKey::new());
    let (state, request) = sync_core::password::SignIn::start(PASSWORD).unwrap();
    let start = SignInStart { email: "hina@example.org".into(), request: request.into(), device: client.device() };
    let reply: SignInReply = thief.tell("/v1/signin/start", &start).unwrap();
    let finish = state.finish(&reply.response.0, &client.device().0).unwrap().upload.into();
    let taken = thief.tell::<SignedIn>("/v1/signin/finish", &SignInFinish { ticket: reply.ticket, finish });
    assert_eq!(problem(taken), Problem::Bad);
    assert_eq!(client.info().unwrap().email, MAUI);
}

#[test]
fn a_new_password_touches_no_record() {
    let server = Server::start();
    let (mut mac, keys, _) = server.sign_up(MAUI);
    let mut replica = Replica::new(&keys, 1);
    bookmark(&mut replica, &keys, "https://kea.example/", "Kea");
    mac.sync(&keys, &mut replica).unwrap();
    let (mut laptop, _) = server.sign_in();
    let records = || {
        let db = server.db();
        let mut query = db.prepare("SELECT version, data FROM record").unwrap();
        let all = query.query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, Vec<u8>>(1)?))).unwrap();
        all.map(|r| r.unwrap()).collect::<Vec<_>>()
    };
    let before = records();
    mac.change_password(&keys, "a longer rope of flax", None).unwrap();
    assert_eq!(records(), before);
    assert_eq!(problem(laptop.info()), Problem::SignIn, "the others are signed out");
    assert!(mac.info().is_ok());
    assert_eq!(laptop.sign_in(MAUI, PASSWORD).err(), Some(Error::Password));
    assert_eq!(done(laptop.sign_in(MAUI, "a longer rope of flax")).main(), keys.main());
    assert!(server.mails.lock().unwrap().last().unwrap().1.contains("password was changed"));

    // Later it takes a fresh sign-in, on the same device.
    server.db().execute("UPDATE device SET proven = proven - 601", []).unwrap();
    for path in ["/v1/account/delete", "/v1/rotate", "/v1/totp/start", "/v1/totp/off", "/v1/passkey/start"] {
        assert_eq!(problem(laptop.tell::<Value>(path, &Empty {})), Problem::Prove, "{path}");
    }
    assert_eq!(problem(laptop.change_password(&keys, "yet another password", None)), Problem::Prove);
    assert!(laptop.info().is_ok());
    done(laptop.sign_in(MAUI, "a longer rope of flax"));
    laptop.change_password(&keys, "yet another password", None).unwrap();
}

#[test]
fn codes_from_an_app_are_asked_for() {
    let server = Server::start();
    let (mut mac, keys, _) = server.sign_up(MAUI);
    let start: TotpSecret = mac.tell("/v1/totp/start", &Empty {}).unwrap();
    let secret = data_encoding::BASE32_NOPAD.decode(start.secret.as_bytes()).unwrap();
    let step = seconds() / 30;
    let code = |step| format!("{:06}", totp::code(&secret, step));
    let wrong = |right: &str| if right == "123456" { "654321".to_owned() } else { "123456".into() };
    let mut finish = |code: String| mac.tell::<Empty>("/v1/totp/finish", &Code { ticket: start.ticket, code });
    assert_eq!(problem(finish(wrong(&code(step)))), Problem::SignIn);
    assert!(finish(code(step)).is_ok());
    assert!(mac.info().unwrap().codes);

    let mut laptop = server.client();
    let waiting = second(laptop.sign_in(MAUI, PASSWORD));
    assert!(waiting.asked.code && waiting.asked.passkey.is_none());
    assert_eq!(problem(laptop.info()), Problem::SignIn, "not yet");
    assert_eq!(problem(laptop.second(&waiting, Some(&wrong(&code(step + 1))), None)), Problem::SignIn);
    assert_eq!(problem(laptop.second(&waiting, Some(&code(step)), None)), Problem::SignIn, "used already");
    assert_eq!(laptop.second(&waiting, Some(&code(step + 1)), None).unwrap().main(), keys.main());
    assert!(laptop.info().is_ok());
    // After five wrong ones the password is needed again, and that is limited.
    let waiting = second(laptop.sign_in(MAUI, PASSWORD));
    for _ in 0..5 {
        assert_eq!(problem(laptop.second(&waiting, Some("nonsense"), None)), Problem::SignIn);
    }
    server.db().execute("UPDATE account SET totp_last = 0", []).unwrap();
    assert_eq!(problem(laptop.second(&waiting, Some(&code(step + 1)), None)), Problem::SignIn);
    // The secret is not in the file.
    let files = server.files();
    assert!(!files.windows(secret.len()).any(|w| w == secret));
    mac.tell::<Empty>("/v1/totp/off", &Empty {}).unwrap();
    done(laptop.sign_in(MAUI, PASSWORD));
}

#[test]
fn passkeys_are_a_second_factor_or_replace_the_password() {
    let server = Server::start();
    let (mut mac, keys, _) = server.sign_up(MAUI);
    let mut soft = SoftPasskey::new(true);
    let origin = Url::parse("https://sync.example.org").unwrap();
    // What the passkey's PRF would give. The server never hears of it.
    let secret: [u8; 32] = random();
    let add = |mac: &mut Client, soft: &mut SoftPasskey, wrap: Option<Bytes>| {
        let ask: Passkey = mac.tell("/v1/passkey/start", &Empty {}).unwrap();
        let made = soft.do_registration(origin.clone(), serde_json::from_value(ask.passkey).unwrap()).unwrap();
        let id = made.raw_id.to_vec();
        let name = keys.seal_name(&id, "Phone").into();
        let new = NewPasskey { ticket: ask.ticket, passkey: serde_json::to_value(made).unwrap(), name, wrap };
        mac.tell::<Empty>("/v1/passkey/finish", &new).unwrap();
        id
    };
    let answer = |soft: &mut SoftPasskey, question: &Value, at: &str| {
        let question = serde_json::from_value(question.clone()).unwrap();
        serde_json::to_value(soft.do_authentication(Url::parse(at).unwrap(), question).unwrap()).unwrap()
    };
    let id = add(&mut mac, &mut soft, None);

    let mut laptop = server.client();
    let waiting = second(laptop.sign_in(MAUI, PASSWORD));
    assert!(!waiting.asked.code);
    let question = waiting.asked.passkey.as_ref().unwrap();
    let mut elsewhere = question.clone();
    elsewhere["publicKey"]["rpId"] = json!("sync.example.com");
    let phished = answer(&mut soft, &elsewhere, "https://sync.example.com");
    assert_eq!(problem(laptop.second(&waiting, None, Some(phished))), Problem::SignIn);
    let right = answer(&mut soft, question, "https://sync.example.org");
    assert_eq!(laptop.second(&waiting, None, Some(right.clone())).unwrap().main(), keys.main());
    let waiting = second(laptop.sign_in(MAUI, PASSWORD));
    assert_eq!(problem(laptop.second(&waiting, None, Some(right))), Problem::SignIn, "an old answer");

    // Alone it signs in only if it can open the account key.
    let alone = |soft: &mut SoftPasskey, id: &[u8], secret: &[u8]| {
        let mut phone = server.client();
        let ask = phone.ask_passkey().unwrap();
        // The software passkey has to be told which one, a real one finds it by itself.
        let mut question = ask.passkey;
        question["publicKey"]["allowCredentials"] =
            json!([{ "type": "public-key", "id": data_encoding::BASE64URL_NOPAD.encode(id) }]);
        phone.sign_in_with_passkey(ask.ticket, answer(soft, &question, "https://sync.example.org"), secret)
    };
    assert_eq!(problem(alone(&mut soft, &id, &secret)), Problem::SignIn);
    let mut other = SoftPasskey::new(true);
    let id = add(&mut mac, &mut other, Some(keys.wrap(Wrap::Passkey, &secret).into()));
    assert_eq!(alone(&mut other, &id, &secret).unwrap().main(), keys.main());
    assert_eq!(alone(&mut other, &id, &[0; 32]).err(), Some(Error::Sealed), "another passkey's secret");
    let info = mac.info().unwrap();
    assert_eq!(info.passkeys.iter().filter(|p| p.opens).count(), 1);
    assert_eq!(keys.open_name(&info.passkeys[0].id.0, &info.passkeys[0].name.0).unwrap(), "Phone");
    for passkey in info.passkeys {
        mac.tell::<Empty>("/v1/passkey/remove", &PasskeyId { id: passkey.id }).unwrap();
    }
    done(laptop.sign_in(MAUI, PASSWORD));
}

#[test]
fn the_recovery_code_brings_everything_back_once() {
    let server = Server::start();
    let (mut mac, keys, code) = server.sign_up(MAUI);
    let mut replica = Replica::new(&keys, 1);
    bookmark(&mut replica, &keys, "https://weka.example/", "Weka");
    mac.sync(&keys, &mut replica).unwrap();
    let start: TotpSecret = mac.tell("/v1/totp/start", &Empty {}).unwrap();
    let secret = data_encoding::BASE32_NOPAD.decode(start.secret.as_bytes()).unwrap();
    let digits = format!("{:06}", totp::code(&secret, seconds() / 30));
    mac.tell::<Empty>("/v1/totp/finish", &Code { ticket: start.ticket, code: digits }).unwrap();

    let mut new = server.client();
    assert_eq!(problem(new.recover(MAUI, &RecoveryCode::new())), Problem::SignIn);
    assert_eq!(problem(new.recover("hina@example.org", &code)), Problem::SignIn);
    let typed = RecoveryCode::read(&code.text().to_lowercase()).unwrap();
    let found = new.recover(MAUI, &typed).unwrap();
    assert_eq!(found.main(), keys.main());
    let next = RecoveryCode::new();
    new.change_password(&found, "remembered this time", Some(&next)).unwrap();
    let mut on_new = Replica::new(&found, 2);
    new.sync(&found, &mut on_new).unwrap();
    assert_eq!(titles(&on_new), ["https://weka.example/ Weka"]);
    assert_eq!(problem(mac.info()), Problem::SignIn);
    assert_eq!(problem(new.recover(MAUI, &code)), Problem::SignIn, "used");
    done(new.sign_in(MAUI, "remembered this time"));
    assert!(new.recover(MAUI, &next).is_ok());
}

#[test]
fn a_stolen_device_knows_nothing_after_a_rotation() {
    let server = Server::start();
    let (mut mac, keys, code) = server.sign_up(MAUI);
    let (mut stolen, _) = server.sign_in();
    let (mut laptop, _) = server.sign_in();
    let mut on_mac = Replica::new(&keys, 1);
    // More than one push.
    for i in 0..1500 {
        bookmark(&mut on_mac, &keys, &format!("https://example.org/{i:04}"), "Moa");
    }
    mac.sync(&keys, &mut on_mac).unwrap();
    let mut on_laptop = Replica::new(&keys, 2);
    laptop.sync(&keys, &mut on_laptop).unwrap();
    bookmark(&mut on_laptop, &keys, "https://example.org/offline", "Huia");

    let next = RecoveryCode::new();
    let new = mac.rotate(&keys, &mut on_mac, PASSWORD, &next, "Mac").unwrap();
    assert_eq!((new.epoch, on_mac.iter().count()), (2, 1500));
    assert_ne!(new.main(), keys.main());
    assert_eq!(problem(stolen.info()), Problem::SignIn);
    // Whatever the stolen device can still get at, by whatever way, its key opens nothing of it.
    let db = server.db();
    let mut query = db.prepare("SELECT epoch, id, version, data FROM record").unwrap();
    let rows =
        query.query_map([], |r| Ok((r.get::<_, u32>(0)?, Id(r.get(1)?), r.get::<_, i64>(2)?, r.get::<_, Vec<u8>>(3)?)));
    let rows: Vec<_> = rows.unwrap().map(|r| r.unwrap()).collect();
    assert_eq!(rows.len(), 1500);
    for (epoch, id, version, data) in rows {
        assert_eq!(epoch, 2);
        let old = Keys::from(keys.account, 2, keys.main().clone());
        assert!(keys.open_record(id, version as u64, &data).is_err());
        assert!(old.open_record(id, version as u64, &data).is_err());
        assert!(new.open_record(id, version as u64, &data).is_ok());
    }
    assert_eq!(problem(stolen.recover(MAUI, &code)), Problem::SignIn, "the old code");

    let same = done(laptop.sign_in(MAUI, PASSWORD));
    laptop.sync(&same, &mut on_laptop).unwrap();
    mac.sync(&new, &mut on_mac).unwrap();
    assert_eq!((titles(&on_mac).len(), titles(&on_mac)), (1501, titles(&on_laptop)));
    // One that was begun and never finished changes nothing.
    mac.tell::<Epoch>("/v1/rotate", &Empty {}).unwrap();
    bookmark(&mut on_mac, &new, "https://example.org/after", "Kiwi");
    let seen = on_mac.version();
    mac.sync(&new, &mut on_mac).unwrap();
    laptop.sync(&same, &mut on_laptop).unwrap();
    // Nor does one that has not seen what another device sent meanwhile, because that would be lost.
    let (choose, request) = sync_core::password::Choose::start(PASSWORD).unwrap();
    let reply: Message = mac.tell("/v1/password/start", &Message { message: request.into() }).unwrap();
    let chosen = choose.finish(&reply.message.0).unwrap();
    let wrap = || Bytes(new.wrap(Wrap::Password, &chosen.secret));
    let recovery = Some(Recovery { wrap: wrap(), key: mac.device() });
    let finish = NewPassword { upload: chosen.upload.clone().into(), wrap: wrap(), recovery, epoch: 3, version: seen };
    assert_eq!(problem(mac.tell::<Empty>("/v1/password/finish", &finish)), Problem::Behind);
    assert!(laptop.info().is_ok());
    assert_eq!(titles(&on_laptop).len(), 1502);
}

#[test]
fn a_deleted_account_is_gone_from_the_file() {
    let server = Server::start();
    let (mut mac, keys, _) = server.sign_up(MAUI);
    let mut replica = Replica::new(&keys, 1);
    let id = bookmark(&mut replica, &keys, "https://tui.example/", "Tūī");
    mac.sync(&keys, &mut replica).unwrap();
    assert!(server.files().windows(16).any(|w| w == id.0));
    mac.tell::<Empty>("/v1/account/delete", &Empty {}).unwrap();
    for table in ["account", "device", "space", "record", "passkey"] {
        let count = server.db().query_row(&format!("SELECT count(*) FROM {table}"), [], |r| r.get::<_, i64>(0));
        assert_eq!(count, Ok(0), "{table}");
    }
    let files = server.files();
    assert!(!files.windows(16).any(|w| w == id.0) && !files.windows(16).any(|w| w == keys.account.0));
    assert_eq!(problem(mac.info()), Problem::SignIn);
    assert!(mac.sign_in(MAUI, PASSWORD).is_err());
    server.sign_up(MAUI);
}

#[test]
fn the_address_can_change() {
    let server = Server::start();
    let (mut mac, _, _) = server.sign_up(MAUI);
    server.sign_up("hina@example.org");
    let mut change = |email: &str, code: &dyn Fn() -> String| {
        let ask = Email { email: email.into(), invitation: String::new() };
        let ticket = mac.tell::<Ticket>("/v1/email/start", &ask)?.ticket;
        mac.tell::<Empty>("/v1/email/finish", &Code { ticket, code: code() })
    };
    assert_eq!(problem(change("hina@example.org", &|| server.code("hina@example.org"))), Problem::SignIn, "taken");
    assert_eq!(problem(change("maui@example.com", &|| "1".into())), Problem::SignIn);
    change("maui@example.com", &|| server.code("maui@example.com")).unwrap();
    assert!(server.mails.lock().unwrap().iter().any(|(to, text)| to == MAUI && text.contains("was changed")));
    let mut client = server.client();
    assert!(client.sign_in(MAUI, PASSWORD).is_err());
    done(client.sign_in("maui@example.com", PASSWORD));
    assert_eq!(client.info().unwrap().email, "maui@example.com");
}

#[test]
fn pushes_that_do_not_fit_are_refused_as_a_whole() {
    let server = Server::with(SignUp::Open, 1024, 200_000);
    let (mut mac, keys, _) = server.sign_up(MAUI);
    let (mut hina, others, _) = server.sign_up("hina@example.org");
    let record = |id: u8, size: usize| (Id([id; 16]), Bytes(vec![1; size]));
    let push = |version, records| Push { epoch: 1, version, records, removed: vec![], head: Bytes(vec![1; 81]) };
    let mut try_push = |push: Push| mac.tell::<Empty>("/v1/push", &push).map(|_| ());
    assert_eq!(problem(try_push(push(1, vec![record(1, 255)]))), Problem::Bad, "says its size");
    assert_eq!(problem(try_push(push(1, vec![record(1, 256), record(1, 256)]))), Problem::Bad, "twice the same");
    assert_eq!(problem(try_push(push(2, vec![record(1, 256)]))), Problem::Behind);
    assert_eq!(problem(try_push(Push { epoch: 2, ..push(1, vec![]) })), Problem::Epoch);
    assert_eq!(try_push(push(1, vec![record(1, 512), record(2, 256)])), Ok(()));
    assert_eq!(problem(try_push(push(1, vec![record(3, 256)]))), Problem::Behind, "the same version again");
    assert_eq!(problem(try_push(push(2, vec![record(3, 512)]))), Problem::Full);
    // Smaller than before, or gone, makes room.
    assert_eq!(try_push(push(2, vec![record(1, 256), record(3, 256)])), Ok(()));
    assert_eq!(try_push(Push { removed: vec![Id([1; 16])], ..push(3, vec![record(3, 512)]) }), Ok(()));
    let info = mac.info().unwrap();
    assert_eq!((info.version, info.records, info.bytes), (3, 3, 768));
    assert_eq!(server.db().query_row("SELECT sum(length(data)) FROM record", [], |r| r.get(0)), Ok(768));

    // None of it is Hina's, and a device stops when it cannot open what it gets.
    let mut replica = Replica::new(&others, 1);
    assert!(hina.sync(&others, &mut replica).unwrap().is_empty() && replica.iter().count() == 0);
    assert_eq!(mac.sync(&keys, &mut Replica::new(&keys, 1)), Err(Error::Sealed));
}

#[test]
fn what_was_removed_makes_room() {
    let server = Server::with(SignUp::Open, 100 << 20, 100);
    let (mut mac, keys, _) = server.sign_up(MAUI);
    let mut on_mac = Replica::new(&keys, 1);
    let ids: Vec<Id> = (0..60).map(|i| bookmark(&mut on_mac, &keys, &format!("https://{i}.nz/"), "A")).collect();
    mac.sync(&keys, &mut on_mac).unwrap();
    let (mut laptop, _) = server.sign_in();
    let mut on_laptop = Replica::new(&keys, 2);
    laptop.sync(&keys, &mut on_laptop).unwrap();
    // Away for a while, with something of its own.
    bookmark(&mut on_laptop, &keys, "https://laptop.nz/", "Laptop");
    bookmark(&mut on_laptop, &keys, "https://50.nz/", "Fifty");
    for round in 0..10 {
        ids.iter().take(40).for_each(|id| on_mac.remove(*id));
        mac.sync(&keys, &mut on_mac).unwrap();
        for i in 0..40 {
            bookmark(&mut on_mac, &keys, &format!("https://{i}.nz/{round}"), "B");
        }
        let changed = mac.sync(&keys, &mut on_mac).unwrap();
        assert!(changed.is_empty());
        on_mac
            .iter()
            .map(|(id, _)| id)
            .filter(|id| !ids.contains(id))
            .collect::<Vec<_>>()
            .into_iter()
            .for_each(|id| on_mac.remove(id));
        assert!(mac.info().unwrap().records <= 100);
    }
    let version = on_laptop.version();
    assert!(laptop.has_news(&keys, version).unwrap());
    laptop.sync(&keys, &mut on_laptop).unwrap();
    mac.sync(&keys, &mut on_mac).unwrap();
    laptop.sync(&keys, &mut on_laptop).unwrap();
    assert_eq!(titles(&on_mac), titles(&on_laptop));
    assert!(titles(&on_mac).len() == 21 && titles(&on_mac).contains(&"https://50.nz/ Fifty".into()));
}

#[test]
fn feedback_is_for_the_owner_only() {
    let server = Server::start();
    let (private, public) = feedback::key_pair();
    let send = |text: &str, from: &str| {
        let body = json!({ "sealed": Bytes(feedback::seal(&public, text.as_bytes()).unwrap()) }).to_string();
        post(server.address, "/v1/feedback", body.as_bytes(), None, from).unwrap().0
    };
    for i in 0..5 {
        assert_eq!(send(&format!("The tab bar sings, {i}"), "192.0.2.1"), 200);
    }
    assert_eq!(send("Too much", "192.0.2.1"), 429);
    assert_eq!(send("From next door", "2001:db8::1"), 200);
    assert_eq!(post(server.address, "/v1/feedback", br#"{"sealed":"AAAA"}"#, None, "192.0.2.9").unwrap().0, 400);
    let reports = || {
        let next = |last: &(i64, i64, Vec<u8>)| server.app.feedback(last.0).unwrap();
        std::iter::successors(server.app.feedback(0).unwrap(), next).collect::<Vec<_>>()
    };
    let all = reports();
    let texts: Vec<_> = all.iter().map(|(_, _, s)| feedback::open(&private, s).unwrap()).collect();
    assert_eq!((texts.len(), &texts[0][..]), (6, &b"The tab bar sings, 0"[..]));
    let files = server.files();
    assert!(!files.windows(7).any(|w| w == b"tab bar") && !files.windows(9).any(|w| w == b"192.0.2.1"));
    assert_eq!(server.app.forget_feedback(all[4].0).unwrap(), 5);
    assert_eq!(reports().len(), 1);
    // Two thousand bytes each, and no more than sixteen thousand of all of them.
    let codes: Vec<_> = (2..10).map(|i| send("More", &format!("192.0.2.{i}"))).collect();
    assert_eq!(codes, [200, 200, 200, 200, 200, 200, 200, 413]);
}

#[test]
fn nonsense_is_refused_and_breaks_nothing() {
    let server = Server::start();
    let (mut mac, _, _) = server.sign_up(MAUI);
    let paths = [
        "signup/code",
        "signup/start",
        "signup/finish",
        "signin/start",
        "signin/finish",
        "signin/second",
        "recover/start",
        "recover/finish",
        "passkey/ask",
        "passkey/signin",
        "feedback",
        "password/start",
        "password/finish",
        "email/start",
        "email/finish",
        "totp/finish",
        "passkey/finish",
        "passkey/remove",
        "device/name",
        "device/remove",
        "pull",
        "push",
        "nowhere",
    ];
    let id = Id([0; 16]);
    let bodies = [
        json!({}),
        json!([]),
        json!({ "ticket": id, "code": "1", "request": "", "finish": "", "signature": "", "email": "a@b.nz" }),
        json!({ "device": "AAAA", "email": MAUI, "request": "AAAA", "message": "AAAA", "passkey": {}, "id": 5 }),
        json!({ "epoch": -1, "since": u64::MAX, "version": u64::MAX, "records": [], "removed": [], "head": "" }),
        json!({ "epoch": 1, "since": u64::MAX, "version": u64::MAX, "records": [], "removed": [], "head": "" }),
    ];
    for (number, path) in paths.iter().enumerate() {
        let path = format!("/v1/{path}");
        // Each from another address, or the limits would answer.
        let from = format!("198.51.100.{number}");
        let mut statuses: Vec<u16> = bodies
            .iter()
            .map(|b| post(server.address, &path, b.to_string().as_bytes(), None, &from).unwrap().0)
            .collect();
        statuses.push(post(server.address, &path, &[0xff; 100], None, &from).unwrap().0);
        assert!(statuses.iter().all(|s| *s < 500), "{path} {statuses:?}");
        for body in &bodies {
            // Also from a device that is signed in.
            let answer = mac.tell::<Value>(&path, body);
            assert!(!matches!(answer, Err(Error::Server(Problem::Broken))), "{path} {body}");
        }
    }
    let large = vec![b' '; 100 << 10];
    let answer = post(server.address, "/v1/signin/start", &large, None, "192.0.2.3");
    assert!(answer.is_err() || answer.unwrap().0 == 413);
    // Behind a proxy that forgot the address, nobody gets in at all.
    assert_eq!(post(server.address, "/v1/feedback", b"{}", None, "").unwrap().0, 400);
    assert!(mac.info().is_ok());
}

/// Run it with `cargo test --release -p sync-server -- --ignored --nocapture`.
#[test]
#[ignore = "measures"]
fn a_whole_history() {
    let server = Server::start();
    let (mut mac, keys, _) = server.sign_up(MAUI);
    let mut replica = Replica::new(&keys, 1);
    let time = std::time::Instant::now();
    for i in 0..30_000u64 {
        // About as long as addresses and titles are.
        let url = format!(
            "https://www.example{}.org/articles/{:016x}/{}",
            i % 300,
            i * 7919,
            "a-few-words-".repeat(i as usize % 6)
        );
        let title = format!("Something about number {i}, {}", "and more ".repeat(i as usize % 5));
        let fields = [("title", json!(title)), ("last", json!(1_767_000_000 + i)), ("visits1", json!(i % 9 + 1))];
        replica.put(&keys, "page", &["1b4e28ba-2fa1-11d2-883f-0016d3cca427", &url], &fields, i).unwrap();
    }
    println!("putting in 30,000 pages: {:?}", time.elapsed());
    let time = std::time::Instant::now();
    mac.sync(&keys, &mut replica).unwrap();
    println!("sending them: {:?}", time.elapsed());
    let info = mac.info().unwrap();
    server.db().query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(())).unwrap();
    let file = std::fs::metadata(server.folder.join("sync.db")).unwrap().len();
    println!("{} records, {} bytes, a file of {file} bytes", info.records, info.bytes);
    let (mut laptop, _) = server.sign_in();
    let mut other = Replica::new(&keys, 2);
    let time = std::time::Instant::now();
    laptop.sync(&keys, &mut other).unwrap();
    println!("a new device: {:?}", time.elapsed());
    assert_eq!(other.iter().count(), 30_000);
    let time = std::time::Instant::now();
    bookmark(&mut replica, &keys, "https://example.org/", "One more");
    mac.sync(&keys, &mut replica).unwrap();
    println!("one more bookmark: {:?}", time.elapsed());
    let time = std::time::Instant::now();
    mac.sync(&keys, &mut replica).unwrap();
    println!("nothing new: {:?}", time.elapsed());
    let time = std::time::Instant::now();
    done(laptop.sign_in(MAUI, PASSWORD));
    println!("signing in: {:?}", time.elapsed());
}
