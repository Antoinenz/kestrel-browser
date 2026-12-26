//! Keeps profiles, bookmarks and history the same on all devices of an account. `sync-core` does the merging and
//! sealing. This finds out what has changed in the browser's file, and writes there what comes from other devices.
//!
//! What sync knows is kept in the same file, and always written together with the bookmarks and pages it is about. So
//! whatever is different between the two was changed on this device since.

use browser_core::{
    StoreError,
    disk::Disk,
    history::Page,
    store::{Bookmark, Store, SyncRow},
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet, HashSet},
    sync::Arc,
};
use sync_core::{
    api::{Hash, Id, Problem},
    client::Client,
    keys::Keys,
    random,
    record::Record,
    replica::{Replica, Row},
};

/// Pages that were last visited before this leave the account, and stay on the device.
pub const DAYS: i64 = 90;
/// The same for all but the last visited.
pub const MAX_PAGES: usize = 50_000;
/// More than this at once is a history that was cleared. That leaves nothing behind in the account, not even an id.
const MANY: usize = 200;
const DAY: i64 = 86_400;
const NOTE: &str = "sync";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Error {
    /// The browser's own file.
    Store(String),
    Sync(sync_core::Error),
}

impl From<StoreError> for Error {
    fn from(e: StoreError) -> Self {
        Self::Store(e.to_string())
    }
}

impl From<sync_core::Error> for Error {
    fn from(e: sync_core::Error) -> Self {
        Self::Sync(e)
    }
}

type Result<T> = std::result::Result<T, Error>;

/// What this device takes part in. Profiles always.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Parts {
    pub bookmarks: bool,
    pub history: bool,
}

/// What other devices have changed here, to update what is in memory. With the ids that profiles have on this device.
#[derive(Debug, Default, PartialEq)]
pub struct Changes {
    /// There is a new one, or one has another name or color.
    pub profiles: bool,
    /// Before and after.
    pub bookmarks: Vec<(i64, Option<Bookmark>, Option<Bookmark>)>,
    /// Nothing for a page that was deleted.
    pub pages: Vec<(i64, String, Option<Page>)>,
}

impl Changes {
    fn add(&mut self, more: Self) {
        self.profiles |= more.profiles;
        self.bookmarks.extend(more.bookmarks);
        self.pages.extend(more.pages);
    }

    pub fn is_empty(&self) -> bool {
        *self == Self::default()
    }
}

/// Which kinds have been merged with what the account had. From then on, what is missing here was deleted here.
#[derive(Debug, Default, Clone, Copy, PartialEq, Serialize, Deserialize)]
struct Joined {
    profiles: bool,
    bookmarks: bool,
    history: bool,
}

#[derive(Default, Serialize, Deserialize)]
struct State {
    /// Of the replica.
    head: String,
    /// Their names in the account, and what the web engine calls their data here, which is never used again. The ids
    /// in the browser's file are.
    profiles: BTreeMap<String, String>,
    /// Deleted on this device. They stay in the account for the others.
    left: BTreeSet<String>,
    joined: Joined,
}

/// A profile that is here and in the account.
struct Place {
    key: String,
    id: i64,
}

impl State {
    fn places(&self, store: &Store) -> Result<Vec<Place>> {
        let here = store.profiles()?;
        let place = |(key, data): (&String, &String)| {
            here.iter().find(|p| p.data == *data).map(|p| Place { key: key.clone(), id: p.id })
        };
        Ok(self.profiles.iter().filter_map(place).collect())
    }
}

/// After a run that left nothing to do.
struct Quiet {
    parts: Parts,
    mark: (u64, i64),
    version: u64,
    /// Pages get too old also when nothing else happens.
    day: i64,
}

pub struct Engine {
    disk: Arc<Disk>,
    client: Client<'static>,
    keys: Keys,
    quiet: Option<Quiet>,
}

impl Engine {
    pub fn new(disk: Arc<Disk>, client: Client<'static>, keys: Keys) -> Self {
        Self { disk, client, keys, quiet: None }
    }

    pub fn client(&mut self) -> &mut Client<'static> {
        &mut self.client
    }

    /// After `forget`.
    pub fn start_over(&mut self) {
        self.quiet = None;
    }

    pub fn keys(&self) -> &Keys {
        &self.keys
    }

    /// Sends what is new here and fetches what is new elsewhere. Takes as long as the network does, so not on the main
    /// thread. What came in before an error is in `changes`. `now` is in seconds since 1970.
    pub fn run(&mut self, parts: Parts, now: i64, changes: &mut Changes) -> Result<()> {
        if let Some(quiet) = self.quiet.take_if(|q| q.parts == parts && q.day == now / DAY)
            && on_disk(&self.disk, |store| Ok(store.mark()?))? == quiet.mark
        {
            let has_news = self.client.has_news(&self.keys, quiet.version);
            if has_news != Ok(true) {
                self.quiet = Some(quiet);
                return Ok(has_news.map(drop)?);
            }
        }
        // When both had changed something, or it was merged for the first time, the next round sends what came of it.
        loop {
            let keys = self.keys.clone();
            let (mut state, mut replica, mark) = on_disk(&self.disk, move |store| {
                let (state, replica) = store.together(|store| start(store, &keys, parts, now))?;
                Ok((state, replica, store.mark()?))
            })?;
            let mut changed = vec![];
            let result = self.client.exchange(&self.keys, &mut replica, &mut changed);
            let (keys, is_done, version) = (self.keys.clone(), result.is_ok(), replica.version());
            let (more, has_more, mark) = on_disk(&self.disk, move |store| {
                let is_same = store.mark()? == mark;
                let (more, has_more) = store.together(|store| {
                    let changes = Changes::default();
                    let mut end = End { store, keys: &keys, replica: &mut replica, now, changes, is_ahead: false };
                    let has_joined = end.all(&mut state, parts, &changed, is_done)?;
                    let (more, is_ahead) = (end.changes, end.is_ahead);
                    save(store, &mut state, &mut replica)?;
                    Ok::<_, Error>((more, has_joined || is_ahead))
                })?;
                Ok((more, has_more, is_same.then(|| store.mark()).transpose()?))
            })?;
            changes.add(more);
            result?;
            if !has_more {
                self.quiet = mark.map(|mark| Quiet { parts, mark, version, day: now / DAY });
                return Ok(());
            }
        }
    }
}

/// For signing out, and to start over: what is here stays, and is merged with an account as on a new device.
pub fn forget(store: &mut Store) -> std::result::Result<(), StoreError> {
    store.together(|store| {
        store.drop_sync_rows()?;
        store.set_note(NOTE, None)
    })
}

fn on_disk<T: Send + 'static>(disk: &Disk, job: impl FnOnce(&mut Store) -> Result<T> + Send + 'static) -> Result<T> {
    disk.ask(job).unwrap_or_else(|| Err(Error::Store("closed".into())))
}

// MARK: What has changed here

fn start(store: &Store, keys: &Keys, parts: Parts, now: i64) -> Result<(State, Replica)> {
    let (mut state, mut replica) = match load(store, keys.account)? {
        Some(known) => known,
        None => {
            store.drop_sync_rows()?;
            (State::default(), Replica::new(keys, u32::from_be_bytes(random())))
        }
    };
    if keys.epoch < replica.epoch() {
        return Err(sync_core::Error::Server(Problem::Epoch).into());
    }
    if keys.epoch > replica.epoch() {
        replica.rotate(keys, false)?;
    }
    state.joined.bookmarks &= parts.bookmarks;
    state.joined.history &= parts.history;
    let mut own = Own { store, keys, replica: &mut replica, now };
    if state.joined.profiles {
        own.profiles(&mut state)?;
    }
    let places = state.places(store)?;
    if state.joined.bookmarks {
        own.bookmarks(&places)?;
    }
    if state.joined.history {
        own.pages(&places)?;
    }
    replica.tidy((now - 2 * DAYS * DAY).unsigned_abs() * 1000);
    save(store, &mut state, &mut replica)?;
    Ok((state, replica))
}

/// Nothing if this device is new to the account, or if what is there makes no sense.
fn load(store: &Store, account: Id) -> Result<Option<(State, Replica)>> {
    let Some(state) = store.note(NOTE)?.and_then(|n| serde_json::from_str::<State>(&n).ok()) else {
        return Ok(None);
    };
    let row = |r: SyncRow| Row { id: Id(r.id), record: r.record, seen: r.seen.map(Hash), state: r.state };
    let replica = Replica::load(&state.head, store.sync_rows()?.into_iter().map(row));
    Ok(replica.ok().filter(|r| r.account() == account).map(|replica| (state, replica)))
}

fn save(store: &Store, state: &mut State, replica: &mut Replica) -> Result<()> {
    let (head, rows) = replica.save();
    state.head = head;
    for row in rows {
        if row.is_empty() {
            store.drop_sync_row(&row.id.0)?;
        } else {
            let seen = row.seen.map(|s| s.0);
            store.put_sync_row(&SyncRow { id: row.id.0, record: row.record, seen, state: row.state })?;
        }
    }
    Ok(store.set_note(NOTE, Some(&serde_json::to_string(state).expect("only texts")))?)
}

struct Own<'a> {
    store: &'a Store,
    keys: &'a Keys,
    replica: &'a mut Replica,
    now: i64,
}

impl Own<'_> {
    fn profiles(&mut self, state: &mut State) -> Result<()> {
        let here = self.store.profiles()?;
        state.profiles.retain(|key, data| {
            let is_here = here.iter().any(|p| p.data == *data);
            if !is_here {
                state.left.insert(key.clone());
            }
            is_here
        });
        for (nth, profile) in (0..).zip(&here) {
            let key = state.profiles.iter().find(|(_, data)| **data == profile.data).map(|(key, _)| key.clone());
            let key = key.unwrap_or_else(|| {
                let key = uuid();
                state.profiles.insert(key.clone(), profile.data.clone());
                key
            });
            let mut fields = vec![("name", json!(profile.name)), ("color", json!(profile.color))];
            if self.replica.get(self.id("profile", &[&key])).is_none() {
                fields.push(("added", json!(self.now * 1000 + nth)));
            }
            self.put("profile", &[&key], &fields)?;
        }
        Ok(())
    }

    fn bookmarks(&mut self, places: &[Place]) -> Result<()> {
        let mut here = HashSet::new();
        for Place { key, id } in places {
            for mark in self.store.bookmarks(*id)? {
                let name = [&key[..], &mark.folder, &mark.url];
                here.insert(self.id("bookmark", &name));
                self.put("bookmark", &name, &[("title", json!(mark.title)), ("added", json!(mark.added))])?;
            }
        }
        for (id, ..) in self.missing("bookmark", places, &here) {
            self.replica.delete(id, self.ms());
        }
        Ok(())
    }

    fn pages(&mut self, places: &[Place]) -> Result<()> {
        let mut here = HashSet::new();
        let count = format!("visits{}", self.replica.device());
        for (Place { key, .. }, page) in fresh_pages(self.store, places, self.now)? {
            let name = [&key[..], &page.url];
            let id = self.id("page", &name);
            here.insert(id);
            let known = self.replica.get(id).map(visits);
            if known.is_some_and(|known| known > page.visits) {
                // Deleted and visited again since.
                self.replica.delete(id, self.ms());
            }
            let known = self.replica.get(id);
            let mut fields = vec![];
            if !page.title.is_empty() || known.is_none() {
                fields.push(("title", json!(page.title)));
            }
            // The latest visit, not the latest change.
            if known.is_none_or(|r| number(r, "last") < page.last_visit) {
                fields.push(("last", json!(page.last_visit)));
            }
            let more = page.visits - known.map_or(0, visits);
            if more > 0 {
                let own = known.and_then(|r| r.get(&count)).and_then(Value::as_u64).unwrap_or(0);
                fields.push((&count, json!(own + u64::from(more))));
            }
            self.put("page", &name, &fields)?;
        }
        let mut deleted = vec![];
        for (id, profile, url, last) in self.missing("page", places, &here) {
            // Too old for the account, or one too many.
            if last < oldest(self.now) || self.store.page(profile, &url)?.is_some() {
                self.replica.remove(id);
            } else {
                deleted.push(id);
            }
        }
        let is_cleared = deleted.len() > MANY;
        for id in deleted {
            if is_cleared { self.replica.remove(id) } else { self.replica.delete(id, self.ms()) }
        }
        Ok(())
    }

    /// Records of profiles on this device that are not among these, with profile, address and last visit.
    fn missing(&self, kind: &str, places: &[Place], here: &HashSet<Id>) -> Vec<(Id, i64, String, i64)> {
        let all = self.replica.iter().filter(|(id, r)| r.kind == kind && !here.contains(id));
        let place = |r: &Record| Some((place(places, r)?, r.name.last()?.clone(), number(r, "last")));
        all.filter_map(|(id, r)| place(r).map(|(profile, url, last)| (id, profile, url, last))).collect()
    }

    /// One that is too large for a record stays on this device.
    fn put(&mut self, kind: &str, name: &[&str], fields: &[(&str, Value)]) -> Result<()> {
        match self.replica.put(self.keys, kind, name, fields, self.ms()) {
            Ok(_) | Err(sync_core::Error::TooLarge) => Ok(()),
            Err(error) => Err(error.into()),
        }
    }

    fn id(&self, kind: &str, name: &[&str]) -> Id {
        self.keys.record_id(kind, &name.iter().map(|n| n.to_string()).collect::<Vec<_>>())
    }

    fn ms(&self) -> u64 {
        self.now.unsigned_abs() * 1000
    }
}

// MARK: What has changed elsewhere

struct End<'a> {
    store: &'a Store,
    keys: &'a Keys,
    replica: &'a mut Replica,
    now: i64,
    changes: Changes,
    /// Something here is not as in the account, because both had changed.
    is_ahead: bool,
}

impl End<'_> {
    /// Whether anything was merged for the first time.
    fn all(&mut self, state: &mut State, parts: Parts, changed: &[Id], is_done: bool) -> Result<bool> {
        let before = state.joined;
        if is_done {
            state.joined = Joined { profiles: true, bookmarks: parts.bookmarks, history: parts.history };
        }
        let new = self.profiles(state, before.profiles, changed)?;
        let places = state.places(self.store)?;
        if before.bookmarks || before.history {
            let kept = self.kept();
            let changed: BTreeSet<Id> = changed.iter().copied().collect();
            for id in changed {
                let old = self.store.sync_record(&id.0)?.and_then(|r| serde_json::from_str::<Record>(&r).ok());
                let old = old.filter(|r| !r.is_gone());
                let record = self.replica.get(id).cloned();
                let Some(named) = record.as_ref().or(old.as_ref()) else { continue };
                let Some(profile) = place(&places, named) else { continue };
                // All of a new one comes below.
                if new.contains(&named.name[0]) {
                    continue;
                }
                match &named.kind[..] {
                    "bookmark" if before.bookmarks => self.bookmark(profile, old.as_ref(), record.as_ref(), named)?,
                    "page" if before.history => {
                        let is_kept = number(named, "last") <= kept && !self.replica.is_deleted(id);
                        self.page(profile, old.as_ref(), record.as_ref(), named, is_kept)?
                    }
                    _ => {}
                }
            }
        }
        // What was merged for the first time, or belongs to a profile that was not here.
        let has_joined = state.joined != before;
        if state.joined.bookmarks && !before.bookmarks {
            self.offer_bookmarks(&places)?;
        }
        if state.joined.history && !before.history {
            self.offer_pages(&places)?;
        }
        if has_joined || !new.is_empty() {
            let is_new = |kind: &str, key: &str| match kind {
                "bookmark" => state.joined.bookmarks && (!before.bookmarks || new.contains(key)),
                "page" => state.joined.history && (!before.history || new.contains(key)),
                _ => false,
            };
            let all: Vec<Record> = self
                .replica
                .iter()
                .filter(|(_, r)| r.name.first().is_some_and(|key| is_new(&r.kind, key)))
                .map(|(_, r)| r.clone())
                .collect();
            for record in &all {
                let Some(profile) = place(&places, record) else { continue };
                if record.kind == "page" {
                    self.page(profile, None, Some(record), record, false)?;
                } else {
                    self.bookmark(profile, None, Some(record), record)?;
                }
            }
        }
        if self.changes.pages.iter().any(|(.., page)| page.is_none()) {
            for place in &places {
                self.store.tidy_sites(place.id)?;
            }
        }
        Ok(has_joined)
    }

    /// Names, colors, and those that are not here yet, which it gives back.
    fn profiles(&mut self, state: &mut State, has_joined: bool, changed: &[Id]) -> Result<BTreeSet<String>> {
        let mut new = BTreeSet::new();
        if !state.joined.profiles {
            return Ok(new);
        }
        let mut all: Vec<Record> = self.replica.iter().filter(|(_, r)| is_profile(r)).map(|(_, r)| r.clone()).collect();
        all.sort_by_key(|r| (number(r, "added"), r.name[0].clone()));
        let is_known = |state: &State, key: &str| state.profiles.contains_key(key) || state.left.contains(key);
        if !has_joined {
            let mut here = self.store.profiles()?;
            let mut there: Vec<&Record> = all.iter().filter(|r| !is_known(state, &r.name[0])).collect();
            let mut pairs = vec![];
            here.retain(|p| {
                let same = there.iter().position(|r| text(r, "name").trim() == p.name.trim());
                same.map(|i| pairs.push((there.remove(i).name[0].clone(), p.data.clone()))).is_none()
            });
            // The one that came with the browser stands for the first in the account.
            for profile in here {
                let is_empty = self.store.bookmarks(profile.id)?.is_empty()
                    && self.store.pages_since(profile.id, 0, 1)?.is_empty();
                if is_empty && !there.is_empty() {
                    pairs.push((there.remove(0).name[0].clone(), profile.data));
                }
            }
            state.profiles.extend(pairs);
        }
        for record in &all {
            let key = &record.name[0];
            let (name, color) = (text(record, "name"), text(record, "color"));
            if !is_known(state, key) {
                let data = uuid();
                self.store.add_profile(name, &data, color, "")?;
                state.profiles.insert(key.clone(), data);
                new.insert(key.clone());
                self.changes.profiles = true;
                continue;
            }
            let id = self.keys.record_id("profile", &record.name);
            if has_joined && !changed.contains(&id) {
                continue;
            }
            let here = self.store.profiles()?.into_iter().find(|p| Some(&p.data) == state.profiles.get(key));
            let Some(here) = here else { continue };
            let old = self.store.sync_record(&id.0)?.and_then(|r| serde_json::from_str::<Record>(&r).ok());
            let newer = |field: &str, mine: &str, theirs: &str| {
                let is_mine = old.as_ref().is_some_and(|r| text(r, field) != mine);
                if is_mine { mine } else { theirs }.to_owned()
            };
            let (name, color) = (newer("name", &here.name, name), newer("color", &here.color, color));
            if (&name, &color) != (&here.name, &here.color) {
                self.store.change_profile(here.id, &name, &color, &here.photo)?;
                self.changes.profiles = true;
            }
        }
        if !has_joined {
            // The rest is new to the account.
            Own { store: self.store, keys: self.keys, replica: self.replica, now: self.now }.profiles(state)?;
        }
        Ok(new)
    }

    fn bookmark(&mut self, profile: i64, old: Option<&Record>, new: Option<&Record>, named: &Record) -> Result<()> {
        let [_, folder, url] = &named.name[..] else { return Ok(()) };
        let here = self.store.bookmark(profile, folder, url)?;
        let after = match (new, &here) {
            // Deleted here in this moment.
            (Some(_), None) if old.is_some() => return Ok(()),
            (Some(new), here) => {
                let mine = here.as_ref().filter(|h| old.is_some_and(|r| text(r, "title") != h.title));
                Some(Bookmark {
                    url: url.clone(),
                    title: mine.map_or_else(|| text(new, "title").to_owned(), |h| h.title.clone()),
                    added: number(new, "added"),
                    folder: folder.clone(),
                })
            }
            (None, Some(here)) if old.is_some_and(|r| text(r, "title") == here.title) => None,
            (None, _) => return Ok(()),
        };
        self.is_ahead |= after.as_ref().zip(new).is_some_and(|(b, r)| b.title != text(r, "title"));
        if after != here {
            match &after {
                Some(after) => self.store.put_bookmark(profile, after)?,
                None => self.store.forget_bookmark(profile, url, Some(folder))?,
            }
            self.changes.bookmarks.push((profile, here, after));
        }
        Ok(())
    }

    fn page(
        &mut self,
        profile: i64,
        old: Option<&Record>,
        new: Option<&Record>,
        named: &Record,
        is_kept: bool,
    ) -> Result<()> {
        let [_, url] = &named.name[..] else { return Ok(()) };
        let here = self.store.page(profile, url)?;
        let after = match (new, &here) {
            // Deleted here in this moment.
            (Some(_), None) if old.is_some() => return Ok(()),
            (Some(new), here) => {
                let (visits, last_visit) = (visits(new).max(1), number(new, "last"));
                let mut page = Page { url: url.clone(), title: text(new, "title").to_owned(), visits, last_visit };
                if let Some(here) = here {
                    // Visits of this moment come on top.
                    page.visits = match old {
                        Some(old) => visits.saturating_add(here.visits.saturating_sub(self::visits(old))),
                        None => visits.max(here.visits),
                    };
                    page.last_visit = last_visit.max(here.last_visit);
                    let is_mine = old.is_some_and(|r| text(r, "title") != here.title) && !here.title.is_empty();
                    if is_mine || page.title.is_empty() {
                        page.title.clone_from(&here.title);
                    }
                }
                Some(page)
            }
            (None, Some(here)) if !is_kept && old.is_some_and(|r| number(r, "last") >= here.last_visit) => None,
            (None, _) => return Ok(()),
        };
        self.is_ahead |= after.as_ref().zip(new).is_some_and(|(p, r)| {
            (p.visits, p.last_visit, &p.title[..]) != (self::visits(r), number(r, "last"), text(r, "title"))
        });
        if after != here {
            match &after {
                Some(after) => self.store.put_page(profile, after)?,
                None => self.store.drop_page(profile, url)?,
            }
            self.changes.pages.push((profile, url.clone(), after));
        }
        Ok(())
    }

    /// A page that left the account without being deleted, and was last visited before this, was only too old for it,
    /// or one too many. So it stays here.
    fn kept(&self) -> i64 {
        let left = || self.replica.iter().filter(|(_, r)| r.kind == "page").map(|(_, r)| number(r, "last"));
        let first = if left().count() > MAX_PAGES / 2 { left().min() } else { None };
        // A day, for clocks that differ.
        first.unwrap_or(0).max(oldest(self.now) + DAY)
    }

    /// With the times they had, so that whatever the account knows from later stays.
    fn offer_bookmarks(&mut self, places: &[Place]) -> Result<()> {
        for Place { key, id } in places {
            for mark in self.store.bookmarks(*id)? {
                let name = [&key[..], &mark.folder, &mark.url];
                let fields = [("title", json!(mark.title)), ("added", json!(mark.added))];
                if self.offer("bookmark", &name, &fields, mark.added)? {
                    self.store.forget_bookmark(*id, &mark.url, Some(&mark.folder))?;
                    self.changes.bookmarks.push((*id, Some(mark), None));
                }
            }
        }
        Ok(())
    }

    fn offer_pages(&mut self, places: &[Place]) -> Result<()> {
        let count = format!("visits{}", self.replica.device());
        for (Place { key, id }, page) in fresh_pages(self.store, places, self.now)? {
            let name = [&key[..], &page.url];
            let known = self.replica.get(self.keys.record_id("page", &name.map(String::from)));
            let own = known.and_then(|r| r.get(&count)).and_then(Value::as_u64).unwrap_or(0);
            // What the account has may well be these same visits, from when this device was signed in before.
            let more = page.visits.saturating_sub(known.map_or(0, visits));
            let fields = [
                ("title", json!(page.title)),
                ("last", json!(page.last_visit)),
                (&count[..], json!(own + u64::from(more))),
            ];
            let fields = if page.title.is_empty() { &fields[1..] } else { &fields };
            if self.offer("page", &name, fields, page.last_visit)? {
                self.store.drop_page(*id, &page.url)?;
                self.changes.pages.push((*id, page.url, None));
            }
        }
        Ok(())
    }

    /// Whether it was deleted later than this.
    fn offer(&mut self, kind: &str, name: &[&str], fields: &[(&str, Value)], time: i64) -> Result<bool> {
        match self.replica.offer(self.keys, kind, name, fields, u64::try_from(time).unwrap_or(0) * 1000) {
            Ok(id) => Ok(self.replica.is_deleted(id)),
            Err(sync_core::Error::TooLarge) => Ok(false),
            Err(error) => Err(error.into()),
        }
    }
}

// MARK: Records

fn is_profile(record: &Record) -> bool {
    record.kind == "profile" && record.name.len() == 1
}

/// The id of its profile, if that is on this device.
fn place(places: &[Place], record: &Record) -> Option<i64> {
    let key = record.name.first()?;
    places.iter().find(|p| p.key == *key).map(|p| p.id)
}

fn text<'a>(record: &'a Record, field: &str) -> &'a str {
    record.get(field).and_then(Value::as_str).unwrap_or_default()
}

fn number(record: &Record, field: &str) -> i64 {
    record.get(field).and_then(Value::as_i64).unwrap_or_default()
}

fn visits(record: &Record) -> u32 {
    u32::try_from(record.count("visits")).unwrap_or(u32::MAX)
}

fn oldest(now: i64) -> i64 {
    now - DAYS * DAY
}

/// Those that belong into the account, the last visited first.
fn fresh_pages<'a>(store: &Store, places: &'a [Place], now: i64) -> Result<Vec<(&'a Place, Page)>> {
    let mut all = vec![];
    for place in places {
        let pages = store.pages_since(place.id, oldest(now), MAX_PAGES as u32)?;
        all.extend(pages.into_iter().map(|page| (place, page)));
    }
    all.sort_by_key(|(_, page)| std::cmp::Reverse(page.last_visit));
    all.truncate(MAX_PAGES);
    Ok(all)
}

/// A random one, as the web engine wants it.
fn uuid() -> String {
    let mut bytes = random::<16>();
    bytes[6] = bytes[6] & 0x0f | 0x40;
    bytes[8] = bytes[8] & 0x3f | 0x80;
    let hex: String = bytes.iter().map(|b| format!("{b:02X}")).collect();
    [&hex[..8], &hex[8..12], &hex[12..16], &hex[16..20], &hex[20..]].join("-")
}
