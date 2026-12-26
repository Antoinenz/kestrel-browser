//! The sync server. It keeps accounts and sealed records, and cannot open any of them. See docs/15-sync.md.

mod accounts;
mod db;
mod limits;
pub mod mail;
mod passkeys;
mod records;
pub mod totp;

use axum::{
    Router,
    body::{Body, to_bytes},
    extract::{ConnectInfo, Request, State},
    http::{HeaderMap, StatusCode, header::CONTENT_TYPE},
    response::Response,
    routing::{get, post},
};
use data_encoding::BASE64;
use limits::Limits;
use mail::Mail;
use rusqlite::{Connection, OptionalExtension};
use serde::{Serialize, de::DeserializeOwned};
use std::{
    collections::HashMap,
    net::{IpAddr, SocketAddr},
    path::Path,
    sync::{Arc, Mutex, MutexGuard},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use sync_core::{
    api::{Empty, Failed, Id, Problem},
    keys::{Key, derive},
    opaque_ke::ServerSetup,
    password::Suite,
    random,
    request::Signed,
};
use tokio::net::TcpListener;
use webauthn_rs::{Webauthn, WebauthnBuilder, prelude::Url};

const DAY: u64 = 24 * 60 * 60;

pub enum SignUp {
    Closed,
    Open,
    Invitation(String),
}

pub struct Config {
    pub sign_up: SignUp,
    pub mail: Mail,
    /// Passkeys belong to it for good. Without one there are no passkeys.
    pub domain: Option<String>,
    /// Where the address of the caller is, behind a proxy.
    pub address_header: Option<String>,
    pub max_bytes: u64,
    pub max_records: u64,
    /// Of all reports together. Anyone can send some, so they must not fill the disk.
    pub max_feedback: u64,
}

pub struct App {
    config: Config,
    db: Mutex<Connection>,
    limits: Limits,
    pending: Mutex<HashMap<Id, (Instant, accounts::Pending)>>,
    /// OPAQUE's keys. Without them nobody can guess a password from the database.
    setup: ServerSetup<Suite>,
    /// Seals addresses and the secrets of codes.
    key: Key,
    /// Finds an address without reading any.
    hash_key: Key,
    webauthn: Option<Webauthn>,
}

/// What goes wrong inside is written to the log, without anything about the account, and told as `Broken`.
#[derive(Debug)]
struct Stop(Problem);

type Done<T> = Result<T, Stop>;

impl From<Problem> for Stop {
    fn from(problem: Problem) -> Self {
        Self(problem)
    }
}

impl From<rusqlite::Error> for Stop {
    fn from(error: rusqlite::Error) -> Self {
        // Two at once wanted the same address or key.
        if error.sqlite_error_code() == Some(rusqlite::ErrorCode::ConstraintViolation) {
            return Self(Problem::Bad);
        }
        eprintln!("database: {error}");
        Self(Problem::Broken)
    }
}

impl From<serde_json::Error> for Stop {
    fn from(_: serde_json::Error) -> Self {
        Self(Problem::Bad)
    }
}

/// For `SYNC_SECRET`.
pub fn new_secret() -> String {
    let setup = ServerSetup::<Suite>::new(&mut rand_core_old::OsRng);
    BASE64.encode(&[&random::<32>()[..], &setup.serialize()].concat())
}

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs())
}

impl App {
    pub fn new(secret: &str, db: &Path, config: Config) -> Result<Self, Box<dyn std::error::Error>> {
        let secret = BASE64.decode(secret.trim().as_bytes())?;
        let (key, setup) = secret.split_first_chunk::<32>().ok_or("the secret is too short")?;
        let webauthn = config.domain.as_ref().map(|domain| {
            let origin = Url::parse(&format!("https://{domain}"))?;
            Ok::<_, Box<dyn std::error::Error>>(WebauthnBuilder::new(domain, &origin)?.build()?)
        });
        Ok(Self {
            db: Mutex::new(db::open(db)?),
            limits: Limits::default(),
            pending: Mutex::default(),
            setup: ServerSetup::deserialize(setup).map_err(|_| "the secret is not one of ours")?,
            key: derive(key, "server seals"),
            hash_key: derive(key, "server hashes"),
            webauthn: webauthn.transpose()?,
            config,
        })
    }

    fn db(&self) -> MutexGuard<'_, Connection> {
        // A panic rolls its transaction back, so the connection is still good.
        self.db.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Once a day: devices that were not seen for a year, and new account keys that were never finished.
    pub fn tidy(&self) {
        let today = now() / DAY;
        let db = self.db();
        let done = db.execute("DELETE FROM device WHERE seen + 365 < ?", [today]).and_then(|_| {
            db.execute(
                "DELETE FROM space WHERE added + 1 < ? AND epoch > (SELECT epoch FROM account WHERE id = account)",
                [today],
            )
        });
        if let Err(error) = done {
            eprintln!("tidying: {error}");
        }
    }

    /// The first sealed report after a number, with its own number and its day.
    pub fn feedback(&self, after: i64) -> rusqlite::Result<Option<(i64, i64, Vec<u8>)>> {
        let next = "SELECT id, day, sealed FROM feedback WHERE id > ? ORDER BY id LIMIT 1";
        self.db().query_row(next, [after], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).optional()
    }

    /// Up to and with this one.
    pub fn forget_feedback(&self, last: i64) -> rusqlite::Result<usize> {
        self.db().execute("DELETE FROM feedback WHERE id <= ?", [last])
    }

    fn call(&self, path: &str, body: &[u8], signed: &Signed, from: IpAddr) -> Done<Vec<u8>> {
        fn read<T: DeserializeOwned>(body: &[u8]) -> Done<T> {
            Ok(serde_json::from_slice(body)?)
        }
        fn say(answer: impl Serialize) -> Done<Vec<u8>> {
            Ok(serde_json::to_vec(&answer)?)
        }
        let from = limits::neighbours(from);
        self.limits.hit(format!("all {from}"), 600, Duration::from_mins(1))?;
        let who = || self.who(path, body, signed);
        // For what would hurt most if someone else sat down at the Mac.
        let proven = || who().and_then(|w| if w.proven { Ok(w) } else { Err(Problem::Prove.into()) });
        match path {
            "/v1/signup/code" => say(self.sign_up_code(&read(body)?, &from)?),
            "/v1/signup/start" => say(self.sign_up_start(&read(body)?)?),
            "/v1/signup/finish" => say(self.sign_up_finish(&read(body)?)?),
            "/v1/signin/start" => say(self.sign_in_start(&read(body)?, &from)?),
            "/v1/signin/finish" => say(self.sign_in_finish(&read(body)?)?),
            "/v1/signin/second" => say(self.sign_in_second(&read(body)?)?),
            "/v1/recover/start" => say(self.recover_start(&read(body)?, &from)?),
            "/v1/recover/finish" => say(self.recover_finish(&read(body)?)?),
            "/v1/passkey/ask" => say(self.passkey_ask(&read(body)?, &from)?),
            "/v1/passkey/signin" => say(self.passkey_sign_in(&read(body)?)?),
            "/v1/feedback" => say(self.take_feedback(&read(body)?, &from)?),
            "/v1/account" => say(self.info(&who()?)?),
            "/v1/account/delete" => say(self.delete_account(&proven()?)?),
            "/v1/device/name" => say(self.name_device(&who()?, &read(body)?)?),
            "/v1/device/remove" => say(self.remove_device(&who()?, &read(body)?)?),
            "/v1/password/start" => say(self.password_start(&proven()?, &read(body)?)?),
            "/v1/password/finish" => say(self.password_finish(&proven()?, &read(body)?)?),
            "/v1/rotate" => say(self.rotate(&proven()?)?),
            "/v1/email/start" => say(self.email_start(&proven()?, &read(body)?)?),
            "/v1/email/finish" => say(self.email_finish(&proven()?, &read(body)?)?),
            "/v1/totp/start" => say(self.totp_start(&proven()?)?),
            "/v1/totp/finish" => say(self.totp_finish(&proven()?, &read(body)?)?),
            "/v1/totp/off" => say(self.totp_off(&proven()?)?),
            "/v1/passkey/start" => say(self.passkey_start(&proven()?)?),
            "/v1/passkey/finish" => say(self.passkey_finish(&proven()?, &read(body)?)?),
            "/v1/passkey/remove" => say(self.passkey_remove(&proven()?, &read(body)?)?),
            "/v1/pull" => say(self.pull(&who()?, &read(body)?)?),
            "/v1/push" => say(self.push(&who()?, &read(body)?)?),
            _ => Err(Problem::Bad.into()),
        }
    }
}

const NOTHING: Empty = Empty {};

fn answer(status: u16, body: Vec<u8>) -> Response {
    let status = StatusCode::from_u16(status).expect("one of ours");
    let answer = Response::builder().status(status).header(CONTENT_TYPE, "application/json");
    answer.header("Cache-Control", "no-store").body(Body::from(body)).expect("nothing odd in it")
}

fn failed(problem: Problem) -> Response {
    let status = match problem {
        Problem::Bad => 400,
        Problem::SignIn => 401,
        Problem::Prove | Problem::Closed => 403,
        Problem::Behind | Problem::Start | Problem::Epoch => 409,
        Problem::Full => 413,
        Problem::Slow => 429,
        Problem::Broken => 500,
    };
    answer(status, serde_json::to_vec(&Failed { error: problem }).expect("one word"))
}

fn signed(headers: &HeaderMap) -> Signed {
    let get = |name| headers.get(name).and_then(|v| v.to_str().ok()).unwrap_or_default().to_owned();
    Signed { digest: get("content-digest"), input: get("signature-input"), signature: get("signature") }
}

async fn handle(State(app): State<Arc<App>>, ConnectInfo(peer): ConnectInfo<SocketAddr>, request: Request) -> Response {
    let (parts, body) = request.into_parts();
    let path = parts.uri.path().to_owned();
    // Base64 needs a third more than the bytes.
    let largest = match &path[..] {
        "/v1/push" | "/v1/feedback" => 6 << 20,
        _ => 64 << 10,
    };
    let Ok(body) = to_bytes(body, largest).await else {
        return failed(Problem::Full);
    };
    let from = match &app.config.address_header {
        // Without it something is set up wrong, and everybody would share one limit.
        Some(name) => match parts.headers.get(name).and_then(|v| v.to_str().ok()?.trim().parse().ok()) {
            Some(address) => address,
            None => return failed(Problem::Bad),
        },
        None => peer.ip(),
    };
    let signed = signed(&parts.headers);
    match tokio::task::spawn_blocking(move || app.call(&path, &body, &signed, from)).await {
        Ok(Ok(body)) => answer(200, body),
        Ok(Err(Stop(problem))) => failed(problem),
        Err(_) => failed(Problem::Broken),
    }
}

/// Until the process is told to stop.
pub async fn serve(app: Arc<App>, listener: TcpListener) -> std::io::Result<()> {
    let tidy = app.clone();
    std::thread::spawn(move || {
        loop {
            tidy.tidy();
            std::thread::sleep(Duration::from_secs(DAY));
        }
    });
    let routes = Router::new().route("/v1/{*path}", post(handle)).route("/health", get(|| async { "ok" }));
    let service = routes.with_state(app).into_make_service_with_connect_info::<SocketAddr>();
    let mut stop = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())?;
    axum::serve(listener, service)
        .with_graceful_shutdown(async move {
            stop.recv().await;
        })
        .await
}
