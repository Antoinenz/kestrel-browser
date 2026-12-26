//! The file. Whoever has only this can neither read a record nor guess a password.

use rusqlite::{Connection, Result};
use std::path::Path;

/// Each step takes the file from one version to the next. Never change one that has been in use, only add.
const STEPS: &[&str] = &[
    "
    CREATE TABLE account (
        id BLOB PRIMARY KEY,
        email_hash BLOB NOT NULL UNIQUE,
        email BLOB NOT NULL,
        password BLOB NOT NULL,
        wrap BLOB NOT NULL,
        recovery_key BLOB NOT NULL,
        recovery_wrap BLOB NOT NULL,
        epoch INTEGER NOT NULL,
        totp BLOB,
        totp_last INTEGER NOT NULL DEFAULT 0
    );
    CREATE TABLE device (
        key BLOB PRIMARY KEY,
        account BLOB NOT NULL REFERENCES account ON DELETE CASCADE,
        name BLOB NOT NULL,
        added INTEGER NOT NULL,
        seen INTEGER NOT NULL,
        proven INTEGER NOT NULL,
        number INTEGER NOT NULL
    );
    CREATE INDEX device_account ON device (account);
    CREATE TABLE passkey (
        id BLOB PRIMARY KEY,
        account BLOB NOT NULL REFERENCES account ON DELETE CASCADE,
        name BLOB NOT NULL,
        data TEXT NOT NULL,
        wrap BLOB
    );
    CREATE INDEX passkey_account ON passkey (account);
    -- The records under one account key. There is a second one while the key is being replaced.
    CREATE TABLE space (
        account BLOB NOT NULL REFERENCES account ON DELETE CASCADE,
        epoch INTEGER NOT NULL,
        version INTEGER NOT NULL DEFAULT 0,
        head BLOB NOT NULL DEFAULT x'',
        records INTEGER NOT NULL DEFAULT 0,
        bytes INTEGER NOT NULL DEFAULT 0,
        added INTEGER NOT NULL,
        PRIMARY KEY (account, epoch)
    ) WITHOUT ROWID;
    -- Without data if it was removed.
    CREATE TABLE record (
        account BLOB NOT NULL,
        epoch INTEGER NOT NULL,
        id BLOB NOT NULL,
        version INTEGER NOT NULL,
        data BLOB NOT NULL,
        PRIMARY KEY (account, epoch, id),
        FOREIGN KEY (account, epoch) REFERENCES space ON DELETE CASCADE
    ) WITHOUT ROWID;
    CREATE UNIQUE INDEX record_version ON record (account, epoch, version, id);
    CREATE TABLE feedback (
        id INTEGER PRIMARY KEY,
        day INTEGER NOT NULL,
        sealed BLOB NOT NULL
    );
",
    "
    -- Of what was removed up to this version, not even the ids are left.
    ALTER TABLE space ADD COLUMN start INTEGER NOT NULL DEFAULT 0;
",
];

pub fn open(path: &Path) -> Result<Connection> {
    let mut db = Connection::open(path)?;
    db.pragma_update(None, "journal_mode", "wal")?;
    db.pragma_update(None, "synchronous", "normal")?;
    db.pragma_update(None, "foreign_keys", true)?;
    // What is deleted is also gone from the file.
    db.pragma_update(None, "secure_delete", true)?;
    let version: u32 = db.pragma_query_value(None, "user_version", |r| r.get(0))?;
    if version as usize > STEPS.len() {
        return Err(rusqlite::Error::InvalidQuery);
    }
    for (next, step) in (1u32..).zip(STEPS).skip(version as usize) {
        let change = db.transaction()?;
        change.execute_batch(step)?;
        change.pragma_update(None, "user_version", next)?;
        change.commit()?;
    }
    Ok(db)
}
