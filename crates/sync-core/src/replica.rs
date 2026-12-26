//! What one device has of an account, and the steps to make it the same as the server's. No network, no disk.

use crate::{
    Error, Result,
    api::{Hash, Id, MAX_PUSH, MAX_RECORDS, Pulled, Push},
    keys::{EXTRA, Keys, LARGEST},
    record::{Clock, Field, Record},
};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Replica {
    account: Id,
    epoch: u32,
    /// What it has seen. The server can never offer a lower one.
    version: u64,
    /// The same from before it started again.
    floor: u64,
    /// Any number that no other device has.
    device: u32,
    clock: Clock,
    records: BTreeMap<Id, Record>,
    /// The hash of every record that the server has, with its version.
    seen: BTreeMap<Id, Hash>,
    /// Changed here, and not on the server yet.
    waiting: BTreeSet<Id>,
    /// In a push that was not answered yet.
    sent: BTreeSet<Id>,
    /// To be taken off the server.
    removed: BTreeSet<Id>,
    /// Were on the server before the account key was replaced. If they are not there now, they were deleted.
    old: BTreeSet<Id>,
    /// Different from what `save` gave last.
    #[serde(skip)]
    touched: BTreeSet<Id>,
}

/// One record as it is kept in a table.
#[derive(Debug, Clone, PartialEq)]
pub struct Row {
    pub id: Id,
    /// JSON, or empty if there is only something to remember about it.
    pub record: String,
    pub seen: Option<Hash>,
    pub state: u8,
}

impl Row {
    const WAITING: u8 = 1;
    const REMOVED: u8 = 2;
    const OLD: u8 = 4;

    /// Then it does not belong in the table.
    pub fn is_empty(&self) -> bool {
        self.record.is_empty() && self.seen.is_none() && self.state == 0
    }
}

/// The rest of a replica.
#[derive(Serialize, Deserialize)]
struct Head {
    account: Id,
    epoch: u32,
    version: u64,
    floor: u64,
    device: u32,
    clock: Clock,
}

fn hash(version: u64, data: &[u8]) -> Hash {
    Hash(Sha256::new().chain_update(version.to_be_bytes()).chain_update(data).finalize().into())
}

fn digest(seen: &BTreeMap<Id, Hash>) -> [u8; 32] {
    let mut all = Sha256::new();
    for (id, hash) in seen {
        all.update(id.0);
        all.update(hash.0);
    }
    all.finalize().into()
}

impl Replica {
    pub fn new(keys: &Keys, device: u32) -> Self {
        Self {
            account: keys.account,
            epoch: keys.epoch,
            version: 0,
            floor: 0,
            device,
            clock: Clock::default(),
            records: BTreeMap::new(),
            seen: BTreeMap::new(),
            waiting: BTreeSet::new(),
            sent: BTreeSet::new(),
            removed: BTreeSet::new(),
            old: BTreeSet::new(),
            touched: BTreeSet::new(),
        }
    }

    /// For a table: a text, and the rows that are different since the last time.
    pub fn save(&mut self) -> (String, Vec<Row>) {
        let Self { account, epoch, version, floor, device, clock, .. } = *self;
        let head =
            serde_json::to_string(&Head { account, epoch, version, floor, device, clock }).expect("only numbers");
        let row = |id: Id| {
            let state = [
                (self.waiting.contains(&id) || self.sent.contains(&id), Row::WAITING),
                (self.removed.contains(&id), Row::REMOVED),
                (self.old.contains(&id), Row::OLD),
            ];
            let record = self.records.get(&id).map(|r| String::from_utf8(plain(r)).expect("JSON"));
            Row {
                id,
                record: record.unwrap_or_default(),
                seen: self.seen.get(&id).copied(),
                state: state.iter().filter(|(is, _)| *is).map(|(_, bit)| bit).sum(),
            }
        };
        let rows = self.touched.iter().map(|id| row(*id)).collect();
        self.touched.clear();
        (head, rows)
    }

    pub fn load(head: &str, rows: impl IntoIterator<Item = Row>) -> Result<Self> {
        let head: Head = serde_json::from_str(head).map_err(|_| Error::Format)?;
        let mut all = Self {
            account: head.account,
            epoch: head.epoch,
            version: head.version,
            floor: head.floor,
            device: head.device,
            clock: head.clock,
            records: BTreeMap::new(),
            seen: BTreeMap::new(),
            waiting: BTreeSet::new(),
            sent: BTreeSet::new(),
            removed: BTreeSet::new(),
            old: BTreeSet::new(),
            touched: BTreeSet::new(),
        };
        for row in rows {
            if !row.record.is_empty() {
                all.records.insert(row.id, serde_json::from_str(&row.record).map_err(|_| Error::Format)?);
            }
            if let Some(seen) = row.seen {
                all.seen.insert(row.id, seen);
            }
            for (bit, set) in
                [(Row::WAITING, &mut all.waiting), (Row::REMOVED, &mut all.removed), (Row::OLD, &mut all.old)]
            {
                if row.state & bit != 0 {
                    set.insert(row.id);
                }
            }
        }
        Ok(all)
    }

    pub fn version(&self) -> u64 {
        self.version
    }

    pub fn device(&self) -> u32 {
        self.device
    }

    pub fn account(&self) -> Id {
        self.account
    }

    /// None if it is deleted or was never there.
    pub fn get(&self, id: Id) -> Option<&Record> {
        self.records.get(&id).filter(|r| !r.is_gone())
    }

    /// It was there, and someone deleted it, one by one.
    pub fn is_deleted(&self, id: Id) -> bool {
        self.records.get(&id).is_some_and(Record::is_gone)
    }

    pub fn iter(&self) -> impl Iterator<Item = (Id, &Record)> {
        self.records.iter().filter(|(_, r)| !r.is_gone()).map(|(id, r)| (*id, r))
    }

    /// Sets these fields of a record and leaves the others. `ms` is the time of the change since 1970. What was there
    /// before the first sync goes in with the times it had, the oldest first, so that it does not beat newer changes.
    pub fn put(&mut self, keys: &Keys, kind: &str, name: &[&str], fields: &[(&str, Value)], ms: u64) -> Result<Id> {
        let name: Vec<String> = name.iter().map(|n| n.to_string()).collect();
        let id = keys.record_id(kind, &name);
        let old = self.records.get(&id);
        let new: Vec<_> = fields.iter().filter(|(n, v)| old.and_then(|r| r.get(n)) != Some(v)).collect();
        if new.is_empty() {
            return Ok(id);
        }
        let mut record = Record { kind: kind.to_owned(), name, ..old.cloned().unwrap_or_default() };
        let time = self.clock.next(ms);
        for (name, value) in new {
            record.fields.insert(name.to_string(), Field(value.clone(), time, self.device));
        }
        if plain(&record).len() + 1 + EXTRA > LARGEST {
            return Err(Error::TooLarge);
        }
        self.records.insert(id, record);
        self.waiting.insert(id);
        self.removed.remove(&id);
        self.touched.insert(id);
        Ok(id)
    }

    /// What was there before the first sync, with the times it had: like something that comes from another device, so
    /// whatever was changed or deleted later stays as it is.
    pub fn offer(&mut self, keys: &Keys, kind: &str, name: &[&str], fields: &[(&str, Value)], ms: u64) -> Result<Id> {
        let name: Vec<String> = name.iter().map(|n| n.to_string()).collect();
        let id = keys.record_id(kind, &name);
        let time = ms.saturating_mul(1 << 16);
        let fields = fields.iter().map(|(name, value)| (name.to_string(), Field(value.clone(), time, self.device)));
        let new = Record { kind: kind.to_owned(), name, fields: fields.collect(), gone: 0 };
        if plain(&new).len() + 1 + EXTRA > LARGEST {
            return Err(Error::TooLarge);
        }
        self.clock.see(time);
        let old = self.records.get(&id).cloned().unwrap_or_default();
        let mut both = old.clone();
        both.merge(new);
        if both != old {
            self.records.insert(id, both);
            self.waiting.insert(id);
            self.removed.remove(&id);
            self.touched.insert(id);
        }
        Ok(id)
    }

    /// For one or a few. The others see it as a change like any other.
    pub fn delete(&mut self, id: Id, ms: u64) {
        let time = self.clock.next(ms);
        if let Some(record) = self.records.get_mut(&id).filter(|r| !r.is_gone()) {
            record.delete(time);
            self.waiting.insert(id);
            self.touched.insert(id);
        }
    }

    /// For many, such as the whole history, and for old ones: leaves nothing behind, also no time. A device that has a
    /// change of its own waiting brings the record back.
    pub fn remove(&mut self, id: Id) {
        self.touched.insert(id);
        self.records.remove(&id);
        self.waiting.remove(&id);
        if self.seen.contains_key(&id) {
            self.removed.insert(id);
        }
    }

    /// The next changes for the server, or None if there are none left. Then `pushed` if it took them. If not, or if
    /// nobody knows, pull.
    pub fn push(&mut self, keys: &Keys, seconds: u64) -> Result<Option<Push>> {
        self.check(keys)?;
        self.waiting.append(&mut self.sent);
        // Made and deleted before anyone else saw it.
        let (records, seen, touched) = (&mut self.records, &self.seen, &mut self.touched);
        self.waiting.retain(|id| {
            let needed = records.get(id).is_some_and(|r| !r.is_gone() || seen.contains_key(id));
            if !needed {
                records.remove(id);
                touched.insert(*id);
            }
            needed
        });
        if self.waiting.is_empty() && self.removed.is_empty() {
            return Ok(None);
        }
        let version = self.version + 1;
        let mut push = Push { epoch: self.epoch, version, records: vec![], removed: vec![], head: vec![].into() };
        let mut size = 0;
        for id in &self.waiting {
            let data = keys.seal_record(*id, version, plain(&self.records[id]))?;
            size += data.len();
            if size > MAX_PUSH || push.records.len() == MAX_RECORDS {
                break;
            }
            push.records.push((*id, data.into()));
        }
        push.removed = self.removed.iter().take(MAX_RECORDS - push.records.len()).copied().collect();
        let mut seen = self.seen.clone();
        apply(&mut seen, &push);
        push.head = keys.seal_head(version, digest(&seen), seconds).into();
        // Whatever changes while it is on its way waits for the next one.
        for (id, _) in &push.records {
            self.waiting.remove(id);
            self.sent.insert(*id);
        }
        Ok(Some(push))
    }

    pub fn pushed(&mut self, push: &Push) {
        apply(&mut self.seen, push);
        self.touched.extend(push.records.iter().map(|(id, _)| *id).chain(push.removed.iter().copied()));
        self.version = push.version;
        self.sent.clear();
        for id in &push.removed {
            self.removed.remove(id);
        }
    }

    /// Takes in all parts of a pull and tells which records are different now. Changes nothing if anything is wrong.
    pub fn pulled(&mut self, keys: &Keys, parts: &[Pulled]) -> Result<Vec<Id>> {
        self.check(keys)?;
        let last = parts.last().ok_or(Error::Format)?;
        if last.version < self.version.max(self.floor) {
            return Err(Error::Tampered);
        }
        let mut seen = self.seen.clone();
        let mut news = BTreeMap::new();
        for sealed in parts.iter().flat_map(|p| &p.records) {
            if sealed.version <= self.version || sealed.version > last.version {
                return Err(Error::Tampered);
            }
            if sealed.data.0.is_empty() {
                seen.remove(&sealed.id);
                news.insert(sealed.id, None);
                continue;
            }
            let plain = keys.open_record(sealed.id, sealed.version, &sealed.data.0)?;
            let record: Record = serde_json::from_slice(&plain).map_err(|_| Error::Format)?;
            if !record.is_gone() && keys.record_id(&record.kind, &record.name) != sealed.id {
                return Err(Error::Format);
            }
            seen.insert(sealed.id, hash(sealed.version, &sealed.data.0));
            // After a new start, it is still to be removed.
            if self.version == 0 && self.removed.contains(&sealed.id) {
                continue;
            }
            news.insert(sealed.id, Some(record));
        }
        // An account without any change has no head.
        if last.version > 0 && keys.open_head(last.version, &last.head.0)?.0 != digest(&seen) {
            return Err(Error::Tampered);
        }

        self.seen = seen;
        self.version = last.version;
        self.waiting.append(&mut self.sent);
        let mut changed = vec![];
        self.touched.extend(news.keys().chain(&self.old));
        for (id, record) in news {
            self.old.remove(&id);
            match record {
                Some(record) => {
                    self.clock.see(record.time());
                    self.removed.remove(&id);
                    let mine = self.records.entry(id).or_default();
                    let before = mine.clone();
                    mine.merge(record.clone());
                    if *mine != before {
                        changed.push(id);
                    }
                    // The server has it all, or this device still knows more.
                    if *mine == record {
                        self.waiting.remove(&id)
                    } else {
                        self.waiting.insert(id)
                    };
                }
                None => {
                    self.removed.remove(&id);
                    if !self.waiting.contains(&id) && self.records.remove(&id).is_some() {
                        changed.push(id);
                    }
                }
            }
        }
        for id in std::mem::take(&mut self.old) {
            if !self.waiting.contains(&id) && self.records.remove(&id).is_some() {
                changed.push(id);
            }
        }
        Ok(changed)
    }

    /// For a new account key. The device that made it sends everything again (`mine`). The others compare what they had
    /// with what is there. Records that are deleted stay behind, so a deletion that was still waiting is lost.
    pub fn rotate(&mut self, keys: &Keys, mine: bool) -> Result<()> {
        if keys.account != self.account || keys.epoch <= self.epoch {
            return Err(Error::Tampered);
        }
        self.waiting.append(&mut self.sent);
        self.touched.extend(self.records.keys().chain(self.seen.keys()).chain(&self.removed).chain(&self.old));
        let waiting = std::mem::take(&mut self.waiting);
        self.old.clear();
        for (id, record) in std::mem::take(&mut self.records) {
            if !record.is_gone() {
                let new = keys.record_id(&record.kind, &record.name);
                self.records.insert(new, record);
                if mine || waiting.contains(&id) { &mut self.waiting } else { &mut self.old }.insert(new);
                self.touched.insert(new);
            }
        }
        self.removed.clear();
        self.seen.clear();
        (self.version, self.floor) = (0, 0);
        self.epoch = keys.epoch;
        Ok(())
    }

    /// The server does not say any more what was removed since this device was there last. So it gets everything again
    /// and compares, as after a new account key.
    pub fn restart(&mut self) {
        self.waiting.append(&mut self.sent);
        self.touched.extend(self.records.keys().chain(self.seen.keys()).chain(&self.old));
        self.old = self.records.keys().filter(|id| !self.waiting.contains(id)).copied().collect();
        self.seen.clear();
        self.floor = self.floor.max(self.version);
        self.version = 0;
    }

    /// Leaves nothing behind of what was deleted before this. Only a device that was away since then could still have
    /// an older change to it.
    pub fn tidy(&mut self, ms: u64) {
        let is_old =
            |id: &Id, r: &Record| r.is_gone() && r.gone < ms.saturating_mul(1 << 16) && !self.waiting.contains(id);
        let old: Vec<Id> = self.records.iter().filter(|(id, r)| is_old(id, r)).map(|(id, _)| *id).collect();
        old.into_iter().for_each(|id| self.remove(id));
    }

    fn check(&self, keys: &Keys) -> Result<()> {
        if (keys.account, keys.epoch) == (self.account, self.epoch) { Ok(()) } else { Err(Error::Tampered) }
    }

    pub fn epoch(&self) -> u32 {
        self.epoch
    }
}

fn plain(record: &Record) -> Vec<u8> {
    serde_json::to_vec(record).expect("it is only text and numbers")
}

fn apply(seen: &mut BTreeMap<Id, Hash>, push: &Push) {
    for (id, data) in &push.records {
        seen.insert(*id, hash(push.version, &data.0));
    }
    for id in &push.removed {
        seen.remove(id);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{api::Sealed, random};
    use serde_json::json;

    /// An honest server, as small as possible.
    #[derive(Default, Clone)]
    struct Server {
        version: u64,
        head: Vec<u8>,
        records: BTreeMap<Id, Sealed>,
    }

    impl Server {
        fn take(&mut self, push: &Push) -> bool {
            if push.version != self.version + 1 {
                return false;
            }
            let removed = push.removed.iter().map(|id| (*id, vec![].into()));
            for (id, data) in push.records.iter().cloned().chain(removed) {
                self.records.insert(id, Sealed { id, version: push.version, data });
            }
            (self.version, self.head) = (push.version, push.head.0.clone());
            true
        }

        fn give(&self, since: u64) -> Pulled {
            let records = self.records.values().filter(|r| r.version > since).cloned().collect();
            Pulled { version: self.version, head: self.head.clone().into(), records, more: false }
        }

        fn sync(&mut self, keys: &Keys, device: &mut Replica) {
            device.pulled(keys, &[self.give(device.version)]).unwrap();
            while let Some(push) = device.push(keys, 1).unwrap() {
                assert!(self.take(&push));
                device.pushed(&push);
            }
        }
    }

    /// Through a table that only ever gets the rows that changed.
    fn reopen(device: &mut Replica, table: &mut BTreeMap<Id, Row>) {
        let (head, rows) = device.save();
        for row in rows {
            if row.is_empty() {
                table.remove(&row.id);
            } else {
                table.insert(row.id, row);
            }
        }
        let before = device.clone();
        *device = Replica::load(&head, table.values().cloned()).unwrap();
        let all = |r: &Replica| {
            let waiting: BTreeSet<Id> = r.waiting.union(&r.sent).copied().collect();
            (r.records.clone(), r.seen.clone(), waiting, r.removed.clone(), r.old.clone(), r.version, r.floor, r.clock)
        };
        assert_eq!(all(device), all(&before));
    }

    fn start() -> (Keys, Server, Replica, Replica) {
        let keys = Keys::new(Id(random()), 1);
        let (a, b) = (Replica::new(&keys, 1), Replica::new(&keys, 2));
        (keys, Server::default(), a, b)
    }

    fn titles(device: &Replica) -> Vec<String> {
        device.iter().map(|(_, r)| format!("{} {}", r.name[0], r.get("title").unwrap())).collect()
    }

    #[test]
    fn two_devices_end_up_the_same() {
        let (keys, mut server, mut a, mut b) = start();
        let mut seed = 5u32;
        let mut roll = |sides: u32| {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (seed >> 10) % sides
        };
        let mut tables = [BTreeMap::new(), BTreeMap::new()];
        for step in 0..3000u64 {
            let one = roll(2) as usize;
            let (device, table) = (if one == 0 { &mut a } else { &mut b }, &mut tables[one]);
            let name = roll(12).to_string();
            let id = keys.record_id("page", std::slice::from_ref(&name));
            // The clocks differ, and one of them jumps around.
            let ms = if device.device == 1 { 1000 + step } else { u64::from(roll(5000)) };
            match roll(12) {
                0 => {
                    device.offer(&keys, "page", &[&name], &[("title", json!(roll(50)))], ms).unwrap();
                }
                1..6 => {
                    device.put(&keys, "page", &[&name], &[("title", json!(roll(50)))], ms).unwrap();
                }
                6 => device.delete(id, ms),
                7 => device.remove(id),
                8 => server.sync(&keys, device),
                // The answer gets lost, or the push does.
                9 => {
                    device.pulled(&keys, &[server.give(device.version)]).unwrap();
                    if let Some(push) = device.push(&keys, 1).unwrap()
                        && roll(2) == 0
                    {
                        server.take(&push);
                    }
                }
                10 => device.restart(),
                // Saved and read again.
                _ => reopen(device, table),
            }
            if step % 50 == 0 {
                for _ in 0..2 {
                    server.sync(&keys, &mut a);
                    server.sync(&keys, &mut b);
                }
                assert_eq!(titles(&a), titles(&b), "step {step}");
                assert_eq!((&a.seen, a.version), (&b.seen, b.version));
                let mut new = Replica::new(&keys, 3);
                server.sync(&keys, &mut new);
                assert_eq!(titles(&new), titles(&a), "a new device");
            }
        }
    }

    #[test]
    fn a_dishonest_server_is_noticed() {
        let (keys, mut server, mut a, mut b) = start();
        for name in ["a", "b", "c"] {
            a.put(&keys, "page", &[name], &[("title", json!(name))], 1).unwrap();
        }
        server.sync(&keys, &mut a);
        let old = server.clone();
        let id = |name: &str| keys.record_id("page", &[name.to_owned()]);
        a.put(&keys, "page", &["a"], &[("title", json!("new"))], 2).unwrap();
        a.remove(id("b"));
        server.sync(&keys, &mut a);
        let untouched = b.clone();
        let mut check = |what: &str, change: &dyn Fn(&mut Pulled)| {
            let mut answer = server.give(0);
            change(&mut answer);
            assert!(b.pulled(&keys, &[answer]).is_err(), "{what}");
            assert_eq!(serde_json::to_string(&b).unwrap(), serde_json::to_string(&untouched).unwrap(), "{what}");
        };
        let at = |answer: &Pulled, name| answer.records.iter().position(|r| r.id == id(name)).unwrap();
        check("one left out", &|p| {
            p.records.remove(at(p, "c"));
        });
        check("an old one in a new place", &|p| {
            let place = at(p, "a");
            p.records[place].data = old.records[&id("a")].data.clone();
        });
        check("an old one with its old version", &|p| {
            let place = at(p, "a");
            p.records[place] = old.records[&id("a")].clone();
        });
        check("a deletion made up", &|p| {
            let place = at(p, "c");
            p.records[place].data = vec![].into();
        });
        check("a removed one brought back", &|p| p.records.push(old.records[&id("b")].clone()));
        check("two swapped", &|p| {
            let (one, two) = (at(p, "a"), at(p, "c"));
            let data = p.records[one].data.clone();
            p.records[one].data = std::mem::replace(&mut p.records[two].data, data);
        });
        check("an old head", &|p| p.head = old.head.clone().into());
        check("no head", &|p| p.head = vec![].into());
        check("a version from the future", &|p| p.version += 1);
        assert_eq!(a.pulled(&keys, &[old.give(0)]), Err(Error::Tampered), "back to an older state");
        assert_eq!(a.pulled(&keys, &[Server::default().give(0)]), Err(Error::Tampered), "emptied");
        let mut again = a.clone();
        again.restart();
        assert_eq!(again.pulled(&keys, &[old.give(0)]), Err(Error::Tampered), "also after a new start");
        assert!(again.pulled(&keys, &[server.give(0)]).is_ok());
        // What cannot be noticed: a new device gets an old state that is complete.
        assert!(b.pulled(&keys, &[old.give(0)]).is_ok());
        assert!(b.pulled(&Keys::new(keys.account, 1), &[server.give(0)]).is_err(), "another key");
    }

    #[test]
    fn a_change_on_the_way_is_not_lost() {
        let (keys, mut server, mut a, mut b) = start();
        a.put(&keys, "page", &["a"], &[("title", json!("one"))], 1).unwrap();
        let push = a.push(&keys, 1).unwrap().unwrap();
        a.put(&keys, "page", &["a"], &[("title", json!("two"))], 2).unwrap();
        assert!(server.take(&push));
        a.pushed(&push);
        server.sync(&keys, &mut a);
        server.sync(&keys, &mut b);
        assert_eq!(titles(&b), ["a \"two\""]);
        // Nothing new, so nothing is sent.
        a.put(&keys, "page", &["a"], &[("title", json!("two"))], 3).unwrap();
        assert!(a.push(&keys, 1).unwrap().is_none());
        // Never seen by the server, so it does not hear about it.
        let id = a.put(&keys, "page", &["b"], &[("title", json!("short"))], 4).unwrap();
        a.delete(id, 5);
        assert!(a.push(&keys, 1).unwrap().is_none());
        let long = "a".repeat(LARGEST);
        assert_eq!(a.put(&keys, "page", &["a"], &[("title", json!(long))], 6), Err(Error::TooLarge));
        assert_eq!(titles(&a), ["a \"two\""]);
    }

    #[test]
    fn what_was_there_before_does_not_beat_what_came_later() {
        let (keys, mut server, mut a, mut b) = start();
        a.put(&keys, "bookmark", &["renamed"], &[("title", json!("old"))], 10).unwrap();
        a.put(&keys, "bookmark", &["renamed"], &[("title", json!("new"))], 50).unwrap();
        a.put(&keys, "bookmark", &["deleted"], &[("title", json!("x"))], 10).unwrap();
        server.sync(&keys, &mut a);
        a.delete(keys.record_id("bookmark", &["deleted".into()]), 60);
        server.sync(&keys, &mut a);
        // A new device has the same bookmarks from an import, and one of its own.
        server.sync(&keys, &mut b);
        for name in ["renamed", "deleted", "mine"] {
            b.offer(&keys, "bookmark", &[name], &[("title", json!("old"))], 20).unwrap();
        }
        server.sync(&keys, &mut b);
        server.sync(&keys, &mut a);
        let mut all = titles(&a);
        all.sort();
        assert_eq!(all, ["mine \"old\"", "renamed \"new\""]);
        assert_eq!(titles(&a), titles(&b));
        // Added again since it was deleted, so it is back.
        b.offer(&keys, "bookmark", &["deleted"], &[("title", json!("again"))], 70).unwrap();
        server.sync(&keys, &mut b);
        server.sync(&keys, &mut a);
        assert_eq!(titles(&a).len(), 3);
    }

    #[test]
    fn a_new_start_keeps_what_was_done_meanwhile() {
        let (keys, mut server, mut a, mut b) = start();
        for name in ["kept", "removed", "deleted", "changed", "cleared"] {
            a.put(&keys, "page", &[name], &[("title", json!("old"))], 1).unwrap();
        }
        server.sync(&keys, &mut a);
        server.sync(&keys, &mut b);
        let id = |name: &str| keys.record_id("page", &[name.to_owned()]);
        b.put(&keys, "page", &["changed"], &[("title", json!("new"))], 5).unwrap();
        b.remove(id("cleared"));
        a.remove(id("removed"));
        a.delete(id("deleted"), 6);
        server.sync(&keys, &mut a);
        // The server forgets that there was one.
        server.records.retain(|_, r| !r.data.0.is_empty());
        assert_eq!(b.clone().pulled(&keys, &[server.give(b.version)]), Err(Error::Tampered));
        b.restart();
        reopen(&mut b, &mut BTreeMap::new());
        server.sync(&keys, &mut b);
        server.sync(&keys, &mut a);
        let mut all = titles(&b);
        all.sort();
        assert_eq!(all, ["changed \"new\"", "kept \"old\""]);
        assert_eq!(titles(&a), titles(&b));
        // The time of the deletion goes later, and everywhere.
        assert!(a.is_deleted(id("deleted")) && b.is_deleted(id("deleted")));
        b.tidy(6);
        assert!(b.is_deleted(id("deleted")));
        b.tidy(7);
        server.sync(&keys, &mut b);
        server.sync(&keys, &mut a);
        assert!(!a.is_deleted(id("deleted")) && a.seen.len() == 2 && titles(&a) == titles(&b));
    }

    #[test]
    fn many_go_in_several_pushes() {
        let (keys, mut server, mut a, mut b) = start();
        for i in 0..2500 {
            a.put(&keys, "page", &[&i.to_string()], &[("title", json!("x"))], i).unwrap();
        }
        for i in 0..20 {
            let long = "x".repeat(60_000);
            a.put(&keys, "tab", &[&i.to_string()], &[("title", json!(long))], i).unwrap();
        }
        server.sync(&keys, &mut a);
        server.sync(&keys, &mut b);
        assert_eq!((a.version, b.iter().count()), (3, 2520));
        for (id, _) in b.clone().iter() {
            b.remove(id);
        }
        server.sync(&keys, &mut b);
        server.sync(&keys, &mut a);
        assert_eq!((a.iter().count(), a.version, a.seen.len()), (0, 6, 0));
    }

    #[test]
    fn a_new_account_key_brings_everybody_back_together() {
        let (keys, mut server, mut a, mut b) = start();
        for name in ["kept", "deleted", "changed"] {
            a.put(&keys, "page", &[name], &[("title", json!("old"))], 1).unwrap();
        }
        server.sync(&keys, &mut a);
        server.sync(&keys, &mut b);
        // Offline while a replaces the key.
        b.put(&keys, "page", &["changed"], &[("title", json!("new"))], 5).unwrap();
        b.put(&keys, "page", &["added"], &[("title", json!("new"))], 5).unwrap();
        a.delete(keys.record_id("page", &["deleted".into()]), 6);
        server.sync(&keys, &mut a);
        let mut tables = [BTreeMap::new(), BTreeMap::new()];
        reopen(&mut a, &mut tables[0]);
        reopen(&mut b, &mut tables[1]);

        let new = Keys::new(keys.account, 2);
        a.rotate(&new, true).unwrap();
        reopen(&mut a, &mut tables[0]);
        let mut server = Server::default();
        server.sync(&new, &mut a);
        assert_eq!(server.records.len(), 2, "nothing is left of the deleted one");
        assert!(b.pulled(&new, &[server.give(0)]).is_err(), "not without saying so");
        b.rotate(&new, false).unwrap();
        reopen(&mut b, &mut tables[1]);
        server.sync(&new, &mut b);
        reopen(&mut b, &mut tables[1]);
        server.sync(&new, &mut a);
        let mut all = titles(&b);
        all.sort();
        assert_eq!(all, ["added \"new\"", "changed \"new\"", "kept \"old\""]);
        assert_eq!(titles(&a), titles(&b));
        assert_eq!(b.rotate(&keys, false), Err(Error::Tampered), "back to an older key");
    }
}
