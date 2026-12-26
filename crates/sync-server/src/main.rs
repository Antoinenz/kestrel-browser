use data_encoding::BASE64;
use serde_json::{Value, json};
use std::{env, error::Error, fs, io::stdin, path::Path, sync::Arc};
use sync_core::feedback::{self, Report};
use sync_server::{App, Config, SignUp, mail::Mail, new_secret, serve};
use tokio::net::TcpListener;

const HELP: &str = "\
sync-server                      runs the server, see docs/15-sync.md for the settings
sync-server secret               makes a value for SYNC_SECRET
sync-server feedback export <n>  prints the sealed reports after number n, or all
sync-server feedback forget <n>  deletes the reports up to number n
sync-server feedback key         makes a pair of keys, on the owner's own computer
sync-server feedback open <to>   puts what was exported, from its input, into a folder, with FEEDBACK_KEY";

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
        ["feedback", "export", ref after @ ..] => {
            let (app, mut last) = (app()?, after.first().map_or(Ok(0), |n| n.parse())?);
            while let Some((id, day, sealed)) = app.feedback(last)? {
                println!("{}", json!({ "id": id, "day": day, "sealed": BASE64.encode(&sealed) }));
                last = id;
            }
            Ok(())
        }
        ["feedback", "forget", last] => {
            println!("{} deleted", app()?.forget_feedback(last.parse()?)?);
            Ok(())
        }
        ["feedback", "open", folder] => {
            let key = BASE64.decode(env::var("FEEDBACK_KEY")?.trim().as_bytes())?;
            fs::create_dir_all(folder)?;
            for line in stdin().lines() {
                let line: Value = serde_json::from_str(&line?)?;
                let sealed = BASE64.decode(line["sealed"].as_str().ok_or("not a report")?.as_bytes())?;
                let (id, day) = (line["id"].as_i64().ok_or("no number")?, line["day"].as_i64().ok_or("no day")?);
                let to = Path::new(folder).join(format!("{id:05} {}", date(day)));
                // Anyone can send anything, so one that does not open is no reason to stop.
                match feedback::open(&key, &sealed).and_then(|r| Report::unpack(&r)) {
                    Ok(report) => write(&report, &to)?,
                    Err(_) => println!("{id} does not open"),
                }
            }
            Ok(())
        }
        _ => {
            println!("{HELP}");
            Ok(())
        }
    }
}

/// Into a folder of its own. Nothing in the report decides what a file is called, and only pictures become pictures.
fn write(report: &Report, to: &Path) -> std::io::Result<()> {
    fs::create_dir_all(to)?;
    // A terminal would obey some of the others.
    let text: String = report.text.chars().filter(|c| !c.is_control() || matches!(c, '\n' | '\t')).collect();
    fs::write(to.join("report.txt"), text)?;
    for (n, picture) in report.pictures.iter().enumerate() {
        let is_picture = picture.starts_with(&[0xff, 0xd8, 0xff]);
        fs::write(to.join(format!("{}.{}", n + 1, if is_picture { "jpg" } else { "unknown" })), picture)?;
    }
    println!("{}", to.display());
    Ok(())
}

/// Of a day since 1970. From Howard Hinnant's `civil_from_days`.
fn date(day: i64) -> String {
    let day = day + 719_468;
    let era = day.div_euclid(146_097);
    let of_era = day.rem_euclid(146_097);
    let year = (of_era - of_era / 1460 + of_era / 36_524 - of_era / 146_096) / 365;
    let of_year = of_era - (365 * year + year / 4 - year / 100);
    let shifted = (5 * of_year + 2) / 153;
    let month = if shifted < 10 { shifted + 3 } else { shifted - 9 };
    let year = year + era * 400 + i64::from(month <= 2);
    format!("{year:04}-{month:02}-{:02}", of_year - (153 * shifted + 2) / 5 + 1)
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
        max_feedback: 512 << 20,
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn days_have_dates() {
        assert_eq!([0, 59, 11_016, 20_813].map(date), ["1970-01-01", "1970-03-01", "2000-02-29", "2026-12-26"]);
    }

    #[test]
    fn a_report_becomes_files() {
        let folder = env::temp_dir().join(format!("report-{}", std::process::id()));
        let picture = vec![0xff, 0xd8, 0xff, 0xe0];
        write(&Report { text: "Tūī\n\u{1b}[2J".into(), pictures: vec![picture, b"#!/bin/sh".to_vec()] }, &folder)
            .unwrap();
        let mut names: Vec<_> =
            fs::read_dir(&folder).unwrap().map(|f| f.unwrap().file_name().into_string().unwrap()).collect();
        names.sort();
        assert_eq!(names, ["1.jpg", "2.unknown", "report.txt"]);
        assert_eq!(fs::read_to_string(folder.join("report.txt")).unwrap(), "Tūī\n[2J");
        fs::remove_dir_all(folder).unwrap();
    }
}
