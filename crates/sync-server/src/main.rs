use data_encoding::BASE64;
use serde_json::{Value, json};
use std::{env, error::Error, io::stdin, path::Path, sync::Arc};
use sync_core::feedback;
use sync_server::{App, Config, SignUp, mail::Mail, new_secret, serve};
use tokio::net::TcpListener;

const HELP: &str = "\
sync-server                      runs the server, see docs/15-sync.md for the settings
sync-server secret               makes a value for SYNC_SECRET
sync-server feedback export      prints the sealed reports
sync-server feedback forget <n>  deletes the reports up to number n
sync-server feedback key         makes a pair of keys, on the owner's own computer
sync-server feedback open        reads exported reports from its input, with FEEDBACK_KEY";

fn main() -> Result<(), Box<dyn Error>> {
    let words: Vec<String> = env::args().skip(1).collect();
    let words: Vec<&str> = words.iter().map(String::as_str).collect();
    match words[..] {
        [] => run(),
        ["secret"] => {
            println!("{}", new_secret());
            Ok(())
        }
        ["feedback", "key"] => {
            let (private, public) = feedback::key_pair();
            println!("private, for FEEDBACK_KEY and the password manager: {}", BASE64.encode(&private));
            println!("public, for the app: {}", BASE64.encode(&public));
            Ok(())
        }
        ["feedback", "export"] => {
            for (id, day, sealed) in app()?.feedback()? {
                println!("{}", json!({ "id": id, "day": day, "sealed": BASE64.encode(&sealed) }));
            }
            Ok(())
        }
        ["feedback", "forget", last] => {
            println!("{} deleted", app()?.forget_feedback(last.parse()?)?);
            Ok(())
        }
        ["feedback", "open"] => {
            let key = BASE64.decode(env::var("FEEDBACK_KEY")?.trim().as_bytes())?;
            for line in stdin().lines() {
                let report: Value = serde_json::from_str(&line?)?;
                let sealed = BASE64.decode(report["sealed"].as_str().ok_or("not a report")?.as_bytes())?;
                // Anyone can send anything, so one that does not open is no reason to stop.
                let text = feedback::open(&key, &sealed).map(|t| String::from_utf8_lossy(&t).into_owned());
                println!("{}", json!({ "id": report["id"], "day": report["day"], "report": plain(text) }));
            }
            Ok(())
        }
        _ => {
            println!("{HELP}");
            Ok(())
        }
    }
}

fn plain(report: sync_core::Result<String>) -> String {
    report.unwrap_or_else(|_| "(does not open)".into())
}

fn setting(name: &str) -> Option<String> {
    env::var(name).ok().filter(|v| !v.is_empty())
}

fn app() -> Result<App, Box<dyn Error>> {
    let sign_up = match setting("SYNC_SIGNUP").as_deref() {
        None | Some("closed") => SignUp::Closed,
        Some("open") => SignUp::Open,
        Some(other) => SignUp::Invitation(other.strip_prefix("invite:").ok_or("SYNC_SIGNUP is wrong")?.into()),
    };
    let command = setting("SYNC_MAIL").unwrap_or_default();
    if command.is_empty() && !matches!(sign_up, SignUp::Closed) {
        return Err("signing up needs SYNC_MAIL".into());
    }
    let config = Config {
        sign_up,
        mail: Mail::Program { command, from: setting("SYNC_FROM").unwrap_or_default() },
        domain: setting("SYNC_DOMAIN"),
        address_header: setting("SYNC_ADDRESS_HEADER"),
        max_bytes: 100 << 20,
        max_records: 200_000,
    };
    let secret = setting("SYNC_SECRET").ok_or("SYNC_SECRET is missing, make one with `sync-server secret`")?;
    App::new(&secret, Path::new(&setting("SYNC_DB").unwrap_or("sync.db".into())), config)
}

fn run() -> Result<(), Box<dyn Error>> {
    let app = Arc::new(app()?);
    let address = setting("SYNC_LISTEN").unwrap_or("127.0.0.1:7400".into());
    tokio::runtime::Builder::new_multi_thread().enable_all().build()?.block_on(async {
        let listener = TcpListener::bind(&address).await?;
        eprintln!("listening on {}", listener.local_addr()?);
        Ok(serve(app, listener).await?)
    })
}
