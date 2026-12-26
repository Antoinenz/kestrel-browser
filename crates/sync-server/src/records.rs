//! Sealed records and reports. All the server checks is their size and their order.

use crate::{App, DAY, Done, NOTHING, accounts::Who, now};
use rusqlite::{OptionalExtension, params};
use std::{collections::BTreeSet, time::Duration};
use sync_core::{
    api::*,
    keys::{LARGEST, SMALLEST},
};

/// Bytes in one part of a pull, more or less.
const PART: usize = 2 << 20;

impl App {
    pub(crate) fn pull(&self, who: &Who, ask: &Pull) -> Done<Pulled> {
        if ask.epoch != who.epoch {
            return Err(Problem::Epoch.into());
        }
        // One look at everything, so that head and records belong together.
        let mut db = self.db();
        let look = db.transaction()?;
        let space = params![who.account.0, ask.epoch];
        let (version, head, start) =
            look.query_row("SELECT version, head, start FROM space WHERE account = ? AND epoch = ?", space, |r| {
                Ok((r.get(0)?, r.get::<_, Vec<u8>>(1)?, r.get::<_, u64>(2)?))
            })?;
        if ask.since > 0 && ask.since < start {
            return Err(Problem::Start.into());
        }
        let (after, id) = ask.after.map_or((ask.since, [0xff; 16]), |(version, id)| (version, id.0));
        let mut query = look.prepare_cached(
            "SELECT id, version, data FROM record WHERE account = ? AND epoch = ? AND (version, id) > (?, ?)
             ORDER BY version, id",
        )?;
        let mut rows = query.query(params![who.account.0, ask.epoch, i64::try_from(after).unwrap_or(i64::MAX), id])?;
        let (mut records, mut size, mut more) = (vec![], 0, false);
        while let Some(row) = rows.next()? {
            if size >= PART {
                more = true;
                break;
            }
            let data: Vec<u8> = row.get(2)?;
            size += data.len() + 64;
            records.push(Sealed { id: Id(row.get(0)?), version: row.get(1)?, data: data.into() });
        }
        Ok(Pulled { version, head: head.into(), records, more })
    }

    /// Takes all of it, and only if the device has seen everything before it.
    pub(crate) fn push(&self, who: &Who, push: &Push) -> Done<Empty> {
        // The next epoch is there while the account key is being replaced.
        if push.epoch != who.epoch && !(who.proven && push.epoch == who.epoch + 1) {
            return Err(Problem::Epoch.into());
        }
        let fits = |data: &Bytes| data.0.len().is_power_of_two() && (SMALLEST..=LARGEST).contains(&data.0.len());
        let ids: BTreeSet<_> = push.records.iter().map(|(id, _)| id).chain(&push.removed).collect();
        let count = push.records.len() + push.removed.len();
        if count > MAX_RECORDS || ids.len() != count || push.head.0.len() > 256 {
            return Err(Problem::Bad.into());
        }
        if !push.records.iter().all(|(_, data)| fits(data)) {
            return Err(Problem::Bad.into());
        }

        let mut db = self.db();
        let change = db.transaction()?;
        let space = "SELECT version, records, bytes FROM space WHERE account = ? AND epoch = ?";
        let space = change.query_row(space, params![who.account.0, push.epoch], |r| {
            Ok((r.get::<_, u64>(0)?, r.get::<_, u64>(1)?, r.get::<_, u64>(2)?))
        });
        let (version, mut records, mut bytes) = space.optional()?.ok_or(Problem::Epoch)?;
        if push.version != version + 1 {
            return Err(Problem::Behind.into());
        }
        let nothing = Bytes::default();
        let all = push.records.iter().map(|(id, data)| (id, data)).chain(push.removed.iter().map(|id| (id, &nothing)));
        {
            let mut old =
                change.prepare_cached("SELECT length(data) FROM record WHERE account = ? AND epoch = ? AND id = ?")?;
            let mut save = change.prepare_cached(
                "INSERT INTO record (account, epoch, id, version, data) VALUES (?1, ?2, ?3, ?4, ?5)
                 ON CONFLICT DO UPDATE SET version = ?4, data = ?5",
            )?;
            for (id, data) in all {
                let before =
                    old.query_row(params![who.account.0, push.epoch, id.0], |r| r.get::<_, u64>(0)).optional()?;
                records += u64::from(before.is_none());
                bytes = bytes - before.unwrap_or(0) + data.0.len() as u64;
                save.execute(params![who.account.0, push.epoch, id.0, push.version, data.0])?;
            }
        }
        // What was removed takes no room for long. Devices that were away meanwhile start again.
        if records > self.config.max_records / 4 * 3 {
            let empty = "DELETE FROM record WHERE account = ? AND epoch = ? AND version < ? AND length(data) = 0";
            let gone = change.execute(empty, params![who.account.0, push.epoch, push.version])?;
            if gone > 0 {
                records -= gone as u64;
                let start = "UPDATE space SET start = ? WHERE account = ? AND epoch = ?";
                change.execute(start, params![version, who.account.0, push.epoch])?;
            }
        }
        if records > self.config.max_records || bytes > self.config.max_bytes {
            return Err(Problem::Full.into());
        }
        change.execute(
            "UPDATE space SET version = ?, head = ?, records = ?, bytes = ? WHERE account = ? AND epoch = ?",
            params![push.version, push.head.0, records, bytes, who.account.0, push.epoch],
        )?;
        change.commit()?;
        Ok(NOTHING)
    }

    /// From anyone, with or without an account. It is not signed, so nobody can tell from whom.
    pub(crate) fn take_feedback(&self, report: &Feedback, from: &str) -> Done<Empty> {
        let size = report.sealed.0.len();
        if !size.is_power_of_two() || size > MAX_FEEDBACK {
            return Err(Problem::Bad.into());
        }
        self.limits.hit(format!("feedback {from}"), 5, Duration::from_hours(1))?;
        self.limits.hit("feedback".into(), 200, Duration::from_hours(24))?;
        let db = self.db();
        let kept: u64 = db.query_row("SELECT coalesce(sum(length(sealed)), 0) FROM feedback", [], |r| r.get(0))?;
        if kept + size as u64 > self.config.max_feedback {
            return Err(Problem::Full.into());
        }
        db.execute("INSERT INTO feedback (day, sealed) VALUES (?, ?)", params![now() / DAY, report.sealed.0])?;
        Ok(NOTHING)
    }
}
