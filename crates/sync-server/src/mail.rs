//! Emails go to a program that works like `sendmail -t`, so nothing here speaks SMTP or holds a password for it.

use std::{
    io::Write,
    process::{Command, Stdio},
    sync::{Arc, Mutex},
};

#[derive(Clone)]
pub enum Mail {
    Program {
        command: String,
        from: String,
    },
    /// For the tests: address and text.
    Keep(Arc<Mutex<Vec<(String, String)>>>),
}

/// Only plain addresses, so that nothing in one can become a header or a second recipient. In lower case.
pub fn address(typed: &str) -> Option<String> {
    let email = typed.trim().to_lowercase();
    let (name, host) = email.split_once('@')?;
    let fine = |c: char| c.is_ascii_alphanumeric() || ".!#$%&'*+/=?^_`{|}~-".contains(c);
    let whole = email.len() <= 254 && !name.is_empty() && name.chars().all(fine);
    let host = host.contains('.')
        && host.split('.').all(|part| !part.is_empty() && !part.starts_with('-'))
        && host.chars().all(|c| c.is_ascii_alphanumeric() || ".-".contains(c));
    (whole && host).then_some(email)
}

impl Mail {
    /// Does not wait, so that nobody can tell from the time what was sent.
    pub fn send(&self, to: &str, subject: &str, text: &str) {
        match self {
            Self::Keep(kept) => kept.lock().expect("no one panics with it").push((to.into(), text.into())),
            Self::Program { command, from } => {
                let message = format!(
                    "From: {from}\r\nTo: {to}\r\nSubject: {subject}\r\nAuto-Submitted: auto-generated\r\n\
                     Content-Type: text/plain; charset=utf-8\r\n\r\n{text}\r\n"
                );
                let command = command.clone();
                std::thread::spawn(move || {
                    if let Err(error) = run(&command, &message) {
                        eprintln!("an email was not sent: {error}");
                    }
                });
            }
        }
    }
}

fn run(command: &str, message: &str) -> std::io::Result<()> {
    let mut words = command.split_whitespace();
    let program = words.next().ok_or_else(|| std::io::Error::other("no program for it"))?;
    let mut child = Command::new(program).args(words).stdin(Stdio::piped()).stdout(Stdio::null()).spawn()?;
    child.stdin.take().expect("it is piped").write_all(message.as_bytes())?;
    let status = child.wait()?;
    if status.success() { Ok(()) } else { Err(std::io::Error::other(status.to_string())) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_plain_addresses_pass() {
        assert_eq!(address(" Maui+Kites@Example.org ").as_deref(), Some("maui+kites@example.org"));
        for wrong in [
            "",
            "maui",
            "@example.org",
            "maui@",
            "maui@localhost",
            "maui@example..org",
            "a@b.org, c@d.org",
            "a@b.org\r\nBcc: c@d.org",
            "a b@c.org",
            "a@b@c.org",
            "<a@b.org>",
            "a@-b.org",
        ] {
            assert_eq!(address(wrong), None, "{wrong}");
        }
    }
}
