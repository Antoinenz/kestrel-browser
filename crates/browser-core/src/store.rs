//! What stays on disk: profiles, history and open windows. One SQLite file for all profiles.

use crate::history::Page;
use rusqlite::{Connection, OptionalExtension, Result, params};
use std::path::Path;

/// Each step takes the file from one version to the next. Never change one that has been released, only add.
const STEPS: &[&str] = &[
    "
    CREATE TABLE profile (
        id INTEGER PRIMARY KEY,
        name TEXT NOT NULL,
        data TEXT NOT NULL UNIQUE
    );
    CREATE TABLE page (
        profile INTEGER NOT NULL,
        url TEXT NOT NULL,
        title TEXT NOT NULL,
        visits INTEGER NOT NULL,
        last_visit INTEGER NOT NULL,
        PRIMARY KEY (profile, url)
    ) WITHOUT ROWID;
    CREATE TABLE window (
        id INTEGER PRIMARY KEY,
        profile INTEGER NOT NULL,
        selected INTEGER
    );
    CREATE TABLE tab (
        id INTEGER PRIMARY KEY,
        window INTEGER NOT NULL REFERENCES window ON DELETE CASCADE,
        position INTEGER NOT NULL,
        url TEXT NOT NULL,
        title TEXT NOT NULL,
        pinned INTEGER NOT NULL,
        last_seen INTEGER NOT NULL
    );
    CREATE INDEX tab_window ON tab (window);
    CREATE TABLE tab_state (
        tab INTEGER PRIMARY KEY REFERENCES tab ON DELETE CASCADE,
        data BLOB NOT NULL
    );
",
    "
    CREATE TABLE bookmark (
        profile INTEGER NOT NULL,
        url TEXT NOT NULL,
        title TEXT NOT NULL,
        added INTEGER NOT NULL,
        PRIMARY KEY (profile, url)
    ) WITHOUT ROWID;
",
    "
    ALTER TABLE profile ADD COLUMN color TEXT NOT NULL DEFAULT '';
    ALTER TABLE profile ADD COLUMN removed INTEGER NOT NULL DEFAULT 0;
",
    "
    ALTER TABLE bookmark RENAME TO flat_bookmark;
    CREATE TABLE bookmark (
        profile INTEGER NOT NULL,
        folder TEXT NOT NULL,
        url TEXT NOT NULL,
        title TEXT NOT NULL,
        added INTEGER NOT NULL,
        PRIMARY KEY (profile, folder, url)
    ) WITHOUT ROWID;
    INSERT INTO bookmark SELECT profile, '', url, title, added FROM flat_bookmark;
    DROP TABLE flat_bookmark;
",
    "
    CREATE TABLE hidden_site (
        profile INTEGER NOT NULL,
        host TEXT NOT NULL,
        PRIMARY KEY (profile, host)
    ) WITHOUT ROWID;
",
    "
    ALTER TABLE profile ADD COLUMN photo TEXT NOT NULL DEFAULT '';
    UPDATE profile SET photo = 'account' WHERE id = (SELECT min(id) FROM profile WHERE removed = 0);
",
    "
    CREATE TABLE sync_record (
        id BLOB PRIMARY KEY,
        record TEXT NOT NULL,
        seen BLOB,
        state INTEGER NOT NULL
    ) WITHOUT ROWID;
    CREATE TABLE note (name TEXT PRIMARY KEY, text TEXT NOT NULL) WITHOUT ROWID;
",
];

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Profile {
    pub id: i64,
    pub name: String,
    /// What the web engine calls this profile's cookies and site data. Never changes.
    pub data: String,
    /// A name the app knows. Empty until one is chosen.
    pub color: String,
    /// Which photo stands for it, by a name the app knows. Empty for none.
    pub photo: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Bookmark {
    pub url: String,
    pub title: String,
    /// Seconds since 1970.
    pub added: i64,
    /// The names of the folders it is in, one per line, the outermost first. Empty if it is in none.
    pub folder: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SavedWindow {
    pub id: i64,
    pub profile: i64,
    pub selected: Option<i64>,
    /// In the order they are shown.
    pub tabs: Vec<SavedTab>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SavedTab {
    /// Never used twice, also not in another window.
    pub id: i64,
    pub url: String,
    pub title: String,
    pub pinned: bool,
    /// Seconds since 1970.
    pub last_seen: i64,
}

/// What sync knows about one record. This table belongs to `browser-sync`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SyncRow {
    pub id: [u8; 16],
    pub record: String,
    pub seen: Option<[u8; 32]>,
    pub state: u8,
}

pub struct Store {
    db: Connection,
}

impl Store {
    pub fn open(path: &Path) -> Result<Self> {
        Self::prepare(Connection::open(path)?)
    }

    /// For private windows and tests: gone when closed.
    pub fn in_memory() -> Result<Self> {
        Self::prepare(Connection::open_in_memory()?)
    }

    fn prepare(mut db: Connection) -> Result<Self> {
        // A crash of the app loses nothing. A power cut can lose the last moments, but does not damage the file.
        db.pragma_update(None, "journal_mode", "wal")?;
        db.pragma_update(None, "synchronous", "normal")?;
        db.pragma_update(None, "foreign_keys", true)?;
        let version: u32 = db.pragma_query_value(None, "user_version", |r| r.get(0))?;
        // A file from a newer app would lose data if this one wrote to it.
        if version as usize > STEPS.len() {
            return Err(rusqlite::Error::InvalidQuery);
        }
        for (next, step) in (1u32..).zip(STEPS).skip(version as usize) {
            let change = db.transaction()?;
            change.execute_batch(step)?;
            change.pragma_update(None, "user_version", next)?;
            change.commit()?;
        }
        Ok(Self { db })
    }

    /// All that the job does happens, or nothing. Not for jobs with a transaction of their own.
    pub fn together<T, E: From<rusqlite::Error>>(
        &self,
        job: impl FnOnce(&Self) -> std::result::Result<T, E>,
    ) -> std::result::Result<T, E> {
        let change = self.db.unchecked_transaction()?;
        let done = job(self)?;
        change.commit()?;
        Ok(done)
    }

    /// The same as before if nothing in the file has changed since, by this connection or another.
    pub fn mark(&self) -> Result<(u64, i64)> {
        Ok((self.db.total_changes(), self.db.pragma_query_value(None, "data_version", |r| r.get(0))?))
    }

    // MARK: Profiles

    pub fn profiles(&self) -> Result<Vec<Profile>> {
        self.profiles_where(false)
    }

    /// Those that are gone for the user, but whose site data the web engine has not let go of yet.
    pub fn removed_profiles(&self) -> Result<Vec<Profile>> {
        self.profiles_where(true)
    }

    fn profiles_where(&self, removed: bool) -> Result<Vec<Profile>> {
        let mut query =
            self.db.prepare("SELECT id, name, data, color, photo FROM profile WHERE removed = ? ORDER BY id")?;
        let profiles = query.query_map([removed], |r| {
            Ok(Profile { id: r.get(0)?, name: r.get(1)?, data: r.get(2)?, color: r.get(3)?, photo: r.get(4)? })
        })?;
        profiles.collect()
    }

    pub fn add_profile(&self, name: &str, data: &str, color: &str, photo: &str) -> Result<Profile> {
        self.db.execute(
            "INSERT INTO profile (name, data, color, photo) VALUES (?, ?, ?, ?)",
            [name, data, color, photo],
        )?;
        let id = self.db.last_insert_rowid();
        Ok(Profile {
            id,
            name: name.to_owned(),
            data: data.to_owned(),
            color: color.to_owned(),
            photo: photo.to_owned(),
        })
    }

    pub fn change_profile(&self, id: i64, name: &str, color: &str, photo: &str) -> Result<()> {
        let change = "UPDATE profile SET name = ?, color = ?, photo = ? WHERE id = ?";
        self.db.execute(change, params![name, color, photo, id])?;
        Ok(())
    }

    /// Deletes its history, bookmarks and windows. The profile itself is only marked, so that the app can delete the
    /// site data later, also after a restart, and then calls `forget_profile`.
    pub fn remove_profile(&mut self, id: i64) -> Result<()> {
        let change = self.db.transaction()?;
        change.execute("UPDATE profile SET removed = 1 WHERE id = ?", [id])?;
        for table in ["page", "hidden_site", "bookmark", "window"] {
            change.execute(&format!("DELETE FROM {table} WHERE profile = ?"), [id])?;
        }
        change.commit()
    }

    /// Only for one that was removed.
    pub fn forget_profile(&mut self, id: i64) -> Result<()> {
        // Something may have been written since.
        self.remove_profile(id)?;
        self.db.execute("DELETE FROM profile WHERE id = ?", [id])?;
        Ok(())
    }

    // MARK: History

    pub fn pages(&self, profile: i64) -> Result<Vec<Page>> {
        let mut query = self.db.prepare("SELECT url, title, visits, last_visit FROM page WHERE profile = ?")?;
        query.query_map([profile], page)?.collect()
    }

    /// Counts one visit. An empty title leaves the old one.
    pub fn visit(&self, profile: i64, url: &str, title: &str, now: i64) -> Result<()> {
        self.db
            .prepare_cached(
                "INSERT INTO page (profile, url, title, visits, last_visit) VALUES (?1, ?2, ?3, 1, ?4)
                 ON CONFLICT DO UPDATE SET visits = visits + 1, last_visit = ?4, title = iif(?3 = '', title, ?3)",
            )?
            .execute(params![profile, url, title, now])?;
        Ok(())
    }

    /// Forgets pages that were last visited in this time, from `start` up to but not including `end`.
    pub fn forget_pages(&self, profile: i64, start: i64, end: i64) -> Result<usize> {
        let gone = self.db.execute(
            "DELETE FROM page WHERE profile = ? AND last_visit >= ? AND last_visit < ?",
            params![profile, start, end],
        )?;
        self.tidy_sites(profile)?;
        Ok(gone)
    }

    pub fn forget_page(&self, profile: i64, url: &str) -> Result<()> {
        self.db.execute("DELETE FROM page WHERE profile = ? AND url = ?", params![profile, url])?;
        self.tidy_sites(profile)
    }

    pub fn page(&self, profile: i64, url: &str) -> Result<Option<Page>> {
        let mut query =
            self.db.prepare_cached("SELECT url, title, visits, last_visit FROM page WHERE profile = ? AND url = ?")?;
        query.query_row(params![profile, url], page).optional()
    }

    /// The last visited ones, at most so many, that were visited at this time or later.
    pub fn pages_since(&self, profile: i64, start: i64, limit: u32) -> Result<Vec<Page>> {
        let mut query = self.db.prepare(
            "SELECT url, title, visits, last_visit FROM page WHERE profile = ? AND last_visit >= ?
             ORDER BY last_visit DESC, url LIMIT ?",
        )?;
        query.query_map(params![profile, start, limit], page)?.collect()
    }

    /// Exactly like this from now on.
    pub fn put_page(&self, profile: i64, page: &Page) -> Result<()> {
        self.db
            .prepare_cached(
                "INSERT OR REPLACE INTO page (profile, url, title, visits, last_visit) VALUES (?, ?, ?, ?, ?)",
            )?
            .execute(params![profile, page.url, page.title, page.visits, page.last_visit])?;
        Ok(())
    }

    /// One of many. Afterwards `tidy_sites`.
    pub fn drop_page(&self, profile: i64, url: &str) -> Result<()> {
        self.db.prepare_cached("DELETE FROM page WHERE profile = ? AND url = ?")?.execute(params![profile, url])?;
        Ok(())
    }

    /// Hosts that the new tab page leaves out.
    pub fn hidden_sites(&self, profile: i64) -> Result<Vec<String>> {
        let mut query = self.db.prepare("SELECT host FROM hidden_site WHERE profile = ?")?;
        query.query_map([profile], |r| r.get(0))?.collect()
    }

    pub fn hide_site(&self, profile: i64, host: &str) -> Result<()> {
        self.db.execute("INSERT OR IGNORE INTO hidden_site (profile, host) VALUES (?, ?)", params![profile, host])?;
        Ok(())
    }

    /// A hidden host says that someone was there, so it goes with its last page.
    pub fn tidy_sites(&self, profile: i64) -> Result<()> {
        self.db.execute(
            "DELETE FROM hidden_site WHERE profile = ?1 AND NOT EXISTS (SELECT 1 FROM page WHERE profile = ?1
             AND (instr(url, '://' || host || '/') OR instr(url, '://www.' || host || '/')))",
            [profile],
        )?;
        Ok(())
    }

    // MARK: Bookmarks

    /// The oldest first.
    pub fn bookmarks(&self, profile: i64) -> Result<Vec<Bookmark>> {
        let mut query = self
            .db
            .prepare("SELECT url, title, added, folder FROM bookmark WHERE profile = ? ORDER BY added, url, folder")?;
        let bookmarks = query.query_map([profile], |r| {
            Ok(Bookmark { url: r.get(0)?, title: r.get(1)?, added: r.get(2)?, folder: r.get(3)? })
        })?;
        bookmarks.collect()
    }

    /// Adds it, or gives the one in this folder this title.
    pub fn save_bookmark(&self, profile: i64, bookmark: &Bookmark) -> Result<()> {
        self.db.execute(
            "INSERT INTO bookmark (profile, url, title, added, folder) VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT DO UPDATE SET title = ?3",
            params![profile, bookmark.url, bookmark.title, bookmark.added, bookmark.folder],
        )?;
        Ok(())
    }

    pub fn bookmark(&self, profile: i64, folder: &str, url: &str) -> Result<Option<Bookmark>> {
        let mut query =
            self.db.prepare_cached("SELECT title, added FROM bookmark WHERE profile = ? AND folder = ? AND url = ?")?;
        let bookmark = query.query_row(params![profile, folder, url], |r| {
            Ok(Bookmark { url: url.to_owned(), title: r.get(0)?, added: r.get(1)?, folder: folder.to_owned() })
        });
        bookmark.optional()
    }

    /// Exactly like this from now on.
    pub fn put_bookmark(&self, profile: i64, bookmark: &Bookmark) -> Result<()> {
        self.db
            .prepare_cached(
                "INSERT OR REPLACE INTO bookmark (profile, url, title, added, folder) VALUES (?, ?, ?, ?, ?)",
            )?
            .execute(params![profile, bookmark.url, bookmark.title, bookmark.added, bookmark.folder])?;
        Ok(())
    }

    /// In one folder, or in all of them.
    pub fn forget_bookmark(&self, profile: i64, url: &str, folder: Option<&str>) -> Result<()> {
        self.db.execute(
            "DELETE FROM bookmark WHERE profile = ?1 AND url = ?2 AND folder = coalesce(?3, folder)",
            params![profile, url, folder],
        )?;
        Ok(())
    }

    /// Adds what another browser had. Doing it again changes nothing, and what is here already keeps its title.
    pub fn import(&mut self, profile: i64, pages: &[Page], bookmarks: &[Bookmark]) -> Result<()> {
        let change = self.db.transaction()?;
        {
            let mut add = change.prepare(
                "INSERT INTO page (profile, url, title, visits, last_visit) VALUES (?1, ?2, ?3, ?4, ?5)
                 ON CONFLICT DO UPDATE SET visits = max(visits, ?4), last_visit = max(last_visit, ?5), title = iif(title = '', ?3, title)",
            )?;
            for page in pages {
                add.execute(params![profile, page.url, page.title, page.visits, page.last_visit])?;
            }
            let mut add = change.prepare(
                "INSERT OR IGNORE INTO bookmark (profile, url, title, added, folder) VALUES (?, ?, ?, ?, ?)",
            )?;
            for mark in bookmarks {
                add.execute(params![profile, mark.url, mark.title, mark.added, mark.folder])?;
            }
        }
        change.commit()
    }

    // MARK: Windows

    pub fn windows(&self) -> Result<Vec<SavedWindow>> {
        let mut query = self.db.prepare("SELECT id, profile, selected FROM window ORDER BY id")?;
        let windows = query.query_map([], |r| {
            Ok(SavedWindow { id: r.get(0)?, profile: r.get(1)?, selected: r.get(2)?, tabs: Vec::new() })
        })?;
        let mut windows = windows.collect::<Result<Vec<_>>>()?;
        let mut query =
            self.db.prepare("SELECT id, url, title, pinned, last_seen FROM tab WHERE window = ? ORDER BY position")?;
        for window in &mut windows {
            let tabs = query.query_map([window.id], |r| {
                Ok(SavedTab {
                    id: r.get(0)?,
                    url: r.get(1)?,
                    title: r.get(2)?,
                    pinned: r.get(3)?,
                    last_seen: r.get(4)?,
                })
            })?;
            window.tabs = tabs.collect::<Result<_>>()?;
        }
        Ok(windows)
    }

    /// Saves the window as it is now. Tabs that are no longer in it are forgotten, with their state, unless
    /// another window has been saved with them since.
    pub fn save_window(&mut self, window: &SavedWindow) -> Result<()> {
        let change = self.db.transaction()?;
        change.execute(
            "INSERT INTO window (id, profile, selected) VALUES (?1, ?2, ?3)
             ON CONFLICT (id) DO UPDATE SET profile = ?2, selected = ?3",
            params![window.id, window.profile, window.selected],
        )?;
        // Every tab that stays gets its new place, so whatever keeps -1 has gone.
        change.execute("UPDATE tab SET position = -1 WHERE window = ?", [window.id])?;
        {
            let mut save = change.prepare_cached(
                "INSERT INTO tab (id, window, position, url, title, pinned, last_seen) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
                 ON CONFLICT (id) DO UPDATE SET window = ?2, position = ?3, url = ?4, title = ?5, pinned = ?6, last_seen = ?7",
            )?;
            for (position, tab) in window.tabs.iter().enumerate() {
                let position = i64::try_from(position).unwrap_or(i64::MAX);
                save.execute(params![tab.id, window.id, position, tab.url, tab.title, tab.pinned, tab.last_seen])?;
            }
        }
        change.execute("DELETE FROM tab WHERE window = ? AND position = -1", [window.id])?;
        change.commit()
    }

    pub fn forget_window(&self, id: i64) -> Result<()> {
        self.db.execute("DELETE FROM window WHERE id = ?", [id])?;
        Ok(())
    }

    /// What the web engine needs to bring a tab back: its history list, scroll position and form text. Kept
    /// apart from the tab, because it is larger and changes less often. Ignored if the tab is not saved.
    pub fn save_state(&self, tab: i64, data: &[u8]) -> Result<()> {
        self.db
            .prepare_cached("INSERT OR REPLACE INTO tab_state (tab, data) SELECT id, ?2 FROM tab WHERE id = ?1")?
            .execute(params![tab, data])?;
        Ok(())
    }

    pub fn state(&self, tab: i64) -> Result<Option<Vec<u8>>> {
        self.db.query_row("SELECT data FROM tab_state WHERE tab = ?", [tab], |r| r.get(0)).optional()
    }

    // MARK: Sync

    /// A text that is kept under a name.
    pub fn note(&self, name: &str) -> Result<Option<String>> {
        self.db.query_row("SELECT text FROM note WHERE name = ?", [name], |r| r.get(0)).optional()
    }

    pub fn set_note(&self, name: &str, text: Option<&str>) -> Result<()> {
        match text {
            Some(text) => self.db.execute("INSERT OR REPLACE INTO note (name, text) VALUES (?, ?)", [name, text])?,
            None => self.db.execute("DELETE FROM note WHERE name = ?", [name])?,
        };
        Ok(())
    }

    pub fn sync_rows(&self) -> Result<Vec<SyncRow>> {
        let mut query = self.db.prepare("SELECT id, record, seen, state FROM sync_record")?;
        let rows = query
            .query_map([], |r| Ok(SyncRow { id: r.get(0)?, record: r.get(1)?, seen: r.get(2)?, state: r.get(3)? }))?;
        rows.collect()
    }

    pub fn sync_record(&self, id: &[u8; 16]) -> Result<Option<String>> {
        let mut query = self.db.prepare_cached("SELECT record FROM sync_record WHERE id = ?")?;
        query.query_row([id], |r| r.get(0)).optional()
    }

    pub fn put_sync_row(&self, row: &SyncRow) -> Result<()> {
        self.db
            .prepare_cached("INSERT OR REPLACE INTO sync_record (id, record, seen, state) VALUES (?, ?, ?, ?)")?
            .execute(params![row.id, row.record, row.seen, row.state])?;
        Ok(())
    }

    pub fn drop_sync_row(&self, id: &[u8; 16]) -> Result<()> {
        self.db.prepare_cached("DELETE FROM sync_record WHERE id = ?")?.execute([id])?;
        Ok(())
    }

    pub fn drop_sync_rows(&self) -> Result<()> {
        self.db.execute("DELETE FROM sync_record", [])?;
        Ok(())
    }

    /// The first tab id that is free. Closed tabs can be opened again under their old id, so the app counts on
    /// from here and does not ask twice.
    pub fn next_tab(&self) -> Result<i64> {
        self.db.query_row("SELECT coalesce(max(id), 0) + 1 FROM tab", [], |r| r.get(0))
    }
}

fn page(r: &rusqlite::Row) -> Result<Page> {
    Ok(Page { url: r.get(0)?, title: r.get(1)?, visits: r.get(2)?, last_visit: r.get(3)? })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_job_happens_as_a_whole_or_not_at_all() {
        let store = Store::in_memory().unwrap();
        let page = |url: &str, last_visit| Page { url: url.into(), title: "A".into(), visits: 7, last_visit };
        let failed: Result<()> = store.together(|s| {
            s.put_page(1, &page("https://a.nz/", 5))?;
            s.set_note("sync", Some("x"))?;
            Err(rusqlite::Error::InvalidQuery)
        });
        assert!(failed.is_err() && store.pages(1).unwrap().is_empty() && store.note("sync").unwrap().is_none());
        let before = store.mark().unwrap();
        assert_eq!(store.mark().unwrap(), before, "reading changes nothing");
        let row = SyncRow { id: [3; 16], record: "{}".into(), seen: Some([4; 32]), state: 1 };
        let all: Result<_> = store.together(|s| {
            for (url, last) in [("https://a.nz/", 5), ("https://b.nz/", 9), ("https://c.nz/", 7)] {
                s.put_page(1, &page(url, last))?;
            }
            s.put_page(1, &page("https://a.nz/", 6))?;
            s.set_note("sync", Some("x"))?;
            s.put_sync_row(&row)?;
            s.pages_since(1, 6, 2)
        });
        assert_ne!(store.mark().unwrap(), before);
        assert_eq!(all.unwrap(), [page("https://b.nz/", 9), page("https://c.nz/", 7)]);
        assert_eq!(store.page(1, "https://a.nz/").unwrap(), Some(page("https://a.nz/", 6)));
        assert_eq!((store.note("sync").unwrap().as_deref(), store.sync_rows().unwrap()), (Some("x"), vec![row]));
        assert_eq!(store.sync_record(&[3; 16]).unwrap().as_deref(), Some("{}"));
        store.drop_sync_row(&[3; 16]).unwrap();
        store.set_note("sync", None).unwrap();
        assert!(store.sync_rows().unwrap().is_empty() && store.note("sync").unwrap().is_none());
    }

    fn tab(id: i64) -> SavedTab {
        SavedTab {
            id,
            url: format!("https://example.com/{id}"),
            title: format!("Tab {id}"),
            pinned: id == 1,
            last_seen: 5,
        }
    }

    fn window(id: i64, tabs: &[i64]) -> SavedWindow {
        SavedWindow { id, profile: 1, selected: tabs.first().copied(), tabs: tabs.iter().map(|id| tab(*id)).collect() }
    }

    #[test]
    fn pages_come_back_for_their_own_profile() {
        let store = Store::in_memory().unwrap();
        store.visit(1, "https://a.nz/", "Māori kite", 10).unwrap();
        store.visit(1, "https://a.nz/", "", 20).unwrap();
        store.visit(2, "https://a.nz/", "Other", 30).unwrap();
        let page = |title: &str, visits, last_visit| Page {
            url: "https://a.nz/".into(),
            title: title.into(),
            visits,
            last_visit,
        };
        assert_eq!(store.pages(1).unwrap(), [page("Māori kite", 2, 20)]);
        assert_eq!(store.pages(2).unwrap(), [page("Other", 1, 30)]);
        assert!(store.pages(3).unwrap().is_empty());
    }

    #[test]
    fn profiles_keep_their_data_apart() {
        let store = Store::in_memory().unwrap();
        let one = store.add_profile("Home", "a", "", "account").unwrap();
        let two = store.add_profile("Home", "b", "red", "").unwrap();
        assert_eq!(store.profiles().unwrap(), [one, two]);
        assert!(store.add_profile("Work", "a", "", "").is_err());
    }

    #[test]
    fn a_removed_profile_takes_its_things_with_it() {
        let mut store = Store::in_memory().unwrap();
        let home = store.add_profile("Home", "a", "", "").unwrap();
        let work = store.add_profile("Work", "b", "red", "").unwrap();
        store.change_profile(work.id, "Job", "blue", "file").unwrap();
        for id in [home.id, work.id] {
            store.visit(id, "https://a.nz/", "", 1).unwrap();
            store
                .save_bookmark(id, &Bookmark { url: "b".into(), title: String::new(), added: 1, folder: String::new() })
                .unwrap();
            store.hide_site(id, "a.nz").unwrap();
            store.save_window(&SavedWindow { profile: id, ..window(id, &[id]) }).unwrap();
        }
        store.remove_profile(work.id).unwrap();
        assert_eq!(store.profiles().unwrap(), [home]);
        let removed = store.removed_profiles().unwrap();
        let left = &removed[0];
        assert_eq!((left.name.as_str(), left.color.as_str(), left.photo.as_str()), ("Job", "blue", "file"));
        assert_eq!((store.pages(1).unwrap().len(), store.pages(2).unwrap().len()), (1, 0));
        assert_eq!((store.bookmarks(1).unwrap().len(), store.bookmarks(2).unwrap().len()), (1, 0));
        assert_eq!((store.hidden_sites(1).unwrap().len(), store.hidden_sites(2).unwrap().len()), (1, 0));
        assert_eq!(store.windows().unwrap().iter().map(|w| w.profile).collect::<Vec<_>>(), [1]);
        store.visit(2, "https://late.nz/", "", 1).unwrap();
        store.forget_profile(work.id).unwrap();
        assert!(store.removed_profiles().unwrap().is_empty() && store.pages(2).unwrap().is_empty());
    }

    #[test]
    fn importing_keeps_what_is_there() {
        let mut store = Store::in_memory().unwrap();
        store.visit(1, "a", "", 50).unwrap();
        store
            .save_bookmark(1, &Bookmark { url: "a".into(), title: "Mine".into(), added: 5, folder: String::new() })
            .unwrap();
        let page = |url: &str| Page { url: url.into(), title: "T".into(), visits: 3, last_visit: 40 };
        let mark =
            |url: &str| Bookmark { url: url.into(), title: "Theirs".into(), added: 1, folder: "Birds\nKites".into() };
        for _ in 0..2 {
            store.import(1, &[page("a"), page("b")], &[mark("a"), mark("b")]).unwrap();
        }
        assert_eq!(store.pages(1).unwrap(), [Page { last_visit: 50, ..page("a") }, page("b")]);
        assert_eq!(
            store.bookmarks(1).unwrap().iter().map(|b| &b.title[..]).collect::<Vec<_>>(),
            ["Theirs", "Theirs", "Mine"]
        );
        assert!(store.pages(2).unwrap().is_empty());
    }

    #[test]
    fn a_stretch_of_time_can_be_forgotten() {
        let store = Store::in_memory().unwrap();
        for (url, time) in [("a", 10), ("b", 20), ("c", 30)] {
            store.visit(1, url, "", time).unwrap();
        }
        store.visit(2, "a", "", 20).unwrap();
        assert_eq!(store.forget_pages(1, 20, 30).unwrap(), 1);
        assert_eq!(store.pages(1).unwrap().len(), 2);
        assert_eq!(store.pages(2).unwrap().len(), 1);
    }

    #[test]
    fn a_hidden_site_goes_with_its_last_page() {
        let store = Store::in_memory().unwrap();
        for (url, time) in [("https://a.nz/1", 10), ("https://www.a.nz/2", 20), ("http://b.nz:80/", 20)] {
            store.visit(1, url, "", time).unwrap();
        }
        for host in ["a.nz", "a.nz", "b.nz:80"] {
            store.hide_site(1, host).unwrap();
        }
        store.hide_site(2, "other.nz").unwrap();
        store.forget_page(1, "https://a.nz/1").unwrap();
        assert_eq!(store.hidden_sites(1).unwrap(), ["a.nz", "b.nz:80"]);
        store.forget_page(1, "https://www.a.nz/2").unwrap();
        assert_eq!(store.hidden_sites(1).unwrap(), ["b.nz:80"]);
        store.forget_pages(1, 0, i64::MAX).unwrap();
        assert!(store.hidden_sites(1).unwrap().is_empty());
        assert_eq!(store.hidden_sites(2).unwrap().len(), 1, "another profile's stay");
    }

    #[test]
    fn bookmarks_keep_their_order_when_renamed() {
        let store = Store::in_memory().unwrap();
        let bookmark = |url: &str, title: &str, added| Bookmark {
            url: url.to_owned(),
            title: title.to_owned(),
            added,
            folder: String::new(),
        };
        for (profile, one) in [
            (1, bookmark("b", "B", 1)),
            (1, bookmark("a", "A", 2)),
            (2, bookmark("a", "Other", 3)),
            (1, bookmark("b", "New", 9)),
        ] {
            store.save_bookmark(profile, &one).unwrap();
        }
        assert_eq!(store.bookmarks(1).unwrap(), [bookmark("b", "New", 1), bookmark("a", "A", 2)]);
        store.forget_bookmark(1, "a", None).unwrap();
        assert_eq!((store.bookmarks(1).unwrap().len(), store.bookmarks(2).unwrap().len()), (1, 1));
        // The same page can be in several folders.
        store.save_bookmark(1, &Bookmark { folder: "Birds".into(), ..bookmark("b", "B", 5) }).unwrap();
        store.forget_bookmark(1, "b", Some("")).unwrap();
        assert_eq!(store.bookmarks(1).unwrap()[0].folder, "Birds");
    }

    #[test]
    fn windows_come_back_as_they_were() {
        let mut store = Store::in_memory().unwrap();
        let (a, b) = (window(1, &[3, 1, 2]), window(2, &[]));
        store.save_window(&a).unwrap();
        store.save_window(&b).unwrap();
        assert_eq!(store.windows().unwrap(), [a, b.clone()]);
        assert_eq!(store.next_tab().unwrap(), 4);
        store.forget_window(1).unwrap();
        assert_eq!(store.windows().unwrap(), [b]);
        assert_eq!(store.next_tab().unwrap(), 1);
    }

    #[test]
    fn the_state_stays_with_its_tab() {
        let mut store = Store::in_memory().unwrap();
        store.save_window(&window(1, &[1, 2, 3])).unwrap();
        for id in 1..=4 {
            store.save_state(id, &[id as u8; 3]).unwrap();
        }
        assert_eq!(store.state(4).unwrap(), None, "no such tab");
        // Reordered and one closed.
        store.save_window(&window(1, &[3, 1])).unwrap();
        assert_eq!(store.state(1).unwrap(), Some(vec![1; 3]));
        assert_eq!(store.state(2).unwrap(), None);
        store.forget_window(1).unwrap();
        assert_eq!(store.state(3).unwrap(), None);
    }

    #[test]
    fn a_tab_can_move_to_another_window() {
        let mut store = Store::in_memory().unwrap();
        store.save_window(&window(1, &[1, 2])).unwrap();
        store.save_state(2, b"state").unwrap();
        // The new window first, or the tab would be gone in between.
        store.save_window(&window(2, &[2])).unwrap();
        store.save_window(&window(1, &[1])).unwrap();
        assert_eq!(store.windows().unwrap(), [window(1, &[1]), window(2, &[2])]);
        assert_eq!(store.state(2).unwrap().as_deref(), Some(&b"state"[..]));
    }

    #[test]
    fn a_file_from_any_older_version_keeps_its_data() {
        for version in 1..STEPS.len() {
            let db = Connection::open_in_memory().unwrap();
            db.execute_batch(&STEPS[..version].concat()).unwrap();
            db.pragma_update(None, "user_version", version as u32).unwrap();
            db.execute_batch("INSERT INTO profile (name, data) VALUES ('Personal', 'x'); INSERT INTO page VALUES (1, 'a', 'A', 1, 1);").unwrap();
            let store = Store::prepare(db).unwrap();
            // The sixth step gave the first profile the photo of the account.
            let photo = if version < 6 { "account" } else { "" }.into();
            let (name, data) = ("Personal".into(), "x".into());
            let personal = Profile { id: 1, name, data, color: String::new(), photo };
            assert_eq!(store.profiles().unwrap(), [personal], "from version {version}");
            assert_eq!(store.pages(1).unwrap().len(), 1);
            assert_eq!(store.bookmarks(1).unwrap(), []);
            assert!(store.hidden_sites(1).unwrap().is_empty());
        }
    }

    #[test]
    fn a_file_is_kept_and_a_newer_one_refused() {
        let folder = std::env::temp_dir().join(format!("browser-store-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let file = folder.join("browser.db");
        Store::open(&file).unwrap().visit(1, "a", "", 1).unwrap();
        let store = Store::open(&file).unwrap();
        assert_eq!(store.pages(1).unwrap().len(), 1);
        store.db.pragma_update(None, "user_version", 99).unwrap();
        drop(store);
        assert!(Store::open(&file).is_err());
        std::fs::remove_dir_all(&folder).unwrap();
    }
}
