//! Bookmarks and history from other browsers. Their files are only read, and only when the user asks for it.

use crate::{history::Page, store::Bookmark};
use rusqlite::{Connection, OpenFlags};
use serde_json::Value;
use std::{
    fs, io,
    path::{Path, PathBuf},
    sync::atomic::{AtomicU32, Ordering},
};

/// More than this makes the address bar slower without making it any better. The newest are taken.
const MOST_PAGES: u32 = 30_000;
/// Longer addresses are data, or carry some.
const LONGEST: usize = 2_000;
/// Seconds from 1601, where Chromium starts counting, to 1970.
const SINCE_1601: i64 = 11_644_473_600;
/// Seconds from 1970 to 2001, where Apple starts counting.
pub(crate) const UNTIL_2001: i64 = 978_307_200;

#[derive(Debug)]
pub enum Error {
    /// The system does not let this app read the file.
    NotAllowed,
    /// Not there, damaged, or from a version that keeps things differently.
    Unreadable(String),
}

impl From<io::Error> for Error {
    fn from(e: io::Error) -> Self {
        if e.kind() == io::ErrorKind::PermissionDenied { Self::NotAllowed } else { Self::Unreadable(e.to_string()) }
    }
}
impl From<rusqlite::Error> for Error {
    fn from(e: rusqlite::Error) -> Self {
        Self::Unreadable(e.to_string())
    }
}

/// A profile of another browser.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Source {
    /// Empty if it has none.
    pub name: String,
    pub folder: PathBuf,
}

/// The profiles in a browser's folder that have something to read, the first one first.
pub fn sources(root: &Path) -> Vec<Source> {
    let names = fs::read(root.join("Local State"))
        .ok()
        .and_then(|text| serde_json::from_slice::<Value>(&text).ok())
        .map(|state| state["profile"]["info_cache"].clone())
        .unwrap_or_default();
    let mut found = Vec::new();
    if has_something(root) {
        found.push(Source { name: String::new(), folder: root.to_owned() });
    }
    for entry in fs::read_dir(root).into_iter().flatten().flatten() {
        let (folder, file) = (entry.path(), entry.file_name().to_string_lossy().into_owned());
        // Chromium's own, for guests and for its settings.
        if !has_something(&folder) || file == "System Profile" || file == "Guest Profile" {
            continue;
        }
        // Firefox puts random letters before the name.
        let name =
            names[&file]["name"].as_str().unwrap_or_else(|| file.split_once('.').map_or(&file, |(_, name)| name));
        found.push(Source { name: name.to_owned(), folder });
    }
    found.sort_by(|a, b| a.folder.cmp(&b.folder));
    found
}

fn has_something(folder: &Path) -> bool {
    ["History", "Bookmarks", "places.sqlite"].iter().any(|file| folder.join(file).is_file())
}

/// The bookmarks in the folder of a profile. Safari's are not among them, because only the Mac can read their file.
pub fn bookmarks(folder: &Path) -> Result<Vec<Bookmark>, Error> {
    if folder.join("places.sqlite").exists() {
        // Tags are kept as bookmarks without a title. The menu, the toolbar and the like have an identifier that ends in
        // underscores, and are no folders of the user.
        return Copy::of(&folder.join("places.sqlite"))?.read(
            "WITH RECURSIVE folder (id, path) AS (
                 SELECT id, '' FROM moz_bookmarks WHERE type = 2 AND guid LIKE '%\\_\\_' ESCAPE '\\'
                 UNION ALL
                 SELECT b.id, iif(path = '', '', path || char(10)) || b.title FROM moz_bookmarks b JOIN folder f ON b.parent = f.id
                 WHERE b.type = 2 AND b.guid NOT LIKE '%\\_\\_' ESCAPE '\\'
             )
             SELECT p.url, b.title, min(b.dateAdded) / 1000000, coalesce(f.path, '')
             FROM moz_bookmarks b JOIN moz_places p ON p.id = b.fk LEFT JOIN folder f ON f.id = b.parent
             WHERE b.type = 1 AND b.title IS NOT NULL GROUP BY p.url, 4 ORDER BY 3",
            |r| Ok(Bookmark { url: r.get(0)?, title: r.get(1)?, added: r.get(2)?, folder: r.get(3)? }),
        );
    }
    let text = match fs::read(folder.join("Bookmarks")) {
        // There is no file before the first bookmark.
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
        text => text?,
    };
    let file: Value = serde_json::from_slice(&text).map_err(|e| Error::Unreadable(e.to_string()))?;
    let mut found = Vec::new();
    // Nested by hand, not by calling itself, so that a strange file cannot use up the stack.
    let roots = file["roots"].as_object().into_iter().flat_map(|roots| roots.values());
    let mut open: Vec<(&Value, String)> =
        roots.filter_map(|r| r["children"].as_array()).flatten().map(|n| (n, String::new())).collect();
    while let Some((node, folder)) = open.pop() {
        if let Some(children) = node["children"].as_array() {
            let inside = join(&folder, node["name"].as_str().unwrap_or_default());
            open.extend(children.iter().map(|n| (n, inside.clone())));
        }
        if let Some(url) = node["url"].as_str() {
            let added = node["date_added"].as_str().and_then(|t| t.parse::<i64>().ok()).unwrap_or(0);
            let title = node["name"].as_str().unwrap_or_default().to_owned();
            found.push(Bookmark { url: url.to_owned(), title, added: (added / 1_000_000 - SINCE_1601).max(0), folder });
        }
    }
    found.sort_by_key(|b| b.added);
    Ok(found)
}

/// The path of a folder inside another.
fn join(folder: &str, name: &str) -> String {
    let name = name.replace('\n', " ");
    match (folder.is_empty(), name.is_empty()) {
        (true, _) => name,
        (_, true) => folder.to_owned(),
        _ => format!("{folder}\n{name}"),
    }
}

/// The visited pages in the folder of a profile, or in Safari's.
pub fn pages(folder: &Path) -> Result<Vec<Page>, Error> {
    let (file, query) = if folder.join("places.sqlite").exists() {
        (
            "places.sqlite",
            "SELECT url, coalesce(title, ''), visit_count, last_visit_date / 1000000 FROM moz_places
             WHERE visit_count > 0 AND hidden = 0 AND last_visit_date IS NOT NULL"
                .to_owned(),
        )
    } else if folder.join("History").exists() {
        (
            "History",
            format!(
                "SELECT url, title, visit_count, last_visit_time / 1000000 - {SINCE_1601} FROM urls
                 WHERE visit_count > 0 AND hidden = 0"
            ),
        )
    } else {
        // SQLite takes the title from the row with the last visit.
        (
            "History.db",
            format!(
                "SELECT i.url, coalesce(v.title, ''), i.visit_count, CAST(max(v.visit_time) AS INTEGER) + {UNTIL_2001}
                 FROM history_items i JOIN history_visits v ON v.history_item = i.id WHERE i.visit_count > 0 GROUP BY i.id"
            ),
        )
    };
    Copy::of(&folder.join(file))?.read(&format!("{query} ORDER BY 4 DESC LIMIT {MOST_PAGES}"), |r| {
        Ok(Page { url: r.get(0)?, title: r.get(1)?, visits: r.get(2)?, last_visit: r.get(3)? })
    })
}

/// The file every browser can save its bookmarks to. Those without a date get one shortly before `now`, in their order.
pub fn bookmarks_in_html(text: &str, now: i64) -> Vec<Bookmark> {
    let mut found: Vec<Bookmark> = Vec::new();
    // The folders that are open here. The outermost list is none.
    let (mut inside, mut next): (Vec<String>, Option<String>) = (Vec::new(), None);
    // Splitting at the tag is enough, because a `<` in a title is written as `&lt;`.
    for part in text.split('<') {
        let Some((tag, title)) = part.split_once('>') else { continue };
        let name = tag.split_whitespace().next().unwrap_or_default().to_ascii_lowercase();
        match name.as_str() {
            "h3" => next = Some(unescape(title.trim())),
            "dl" => inside.push(next.take().unwrap_or_default()),
            "/dl" => drop(inside.pop()),
            _ => {}
        }
        if name != "a" {
            continue;
        }
        if let Some(url) = attribute(tag, "href") {
            let added = attribute(tag, "add_date").and_then(|t| t.parse().ok()).unwrap_or(0);
            let folder = inside.iter().fold(String::new(), |path, name| join(&path, name));
            found.push(Bookmark { url: unescape(url), title: unescape(title.trim()), added, folder });
        }
    }
    let count = i64::try_from(found.len()).unwrap_or(0);
    for (i, mark) in (0..).zip(&mut found) {
        if mark.added <= 0 {
            mark.added = now - count + i;
        }
    }
    found
}

fn attribute<'a>(tag: &'a str, name: &str) -> Option<&'a str> {
    let mut rest = tag;
    loop {
        let (before, after) = rest.split_once("=\"")?;
        let (value, next) = after.split_once('"')?;
        if before.rsplit(char::is_whitespace).next()?.eq_ignore_ascii_case(name) {
            return Some(value);
        }
        rest = next;
    }
}

fn unescape(text: &str) -> String {
    // The ampersand comes last, or `&amp;lt;` would turn into `<`.
    [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")]
        .iter()
        .fold(text.to_owned(), |text, (from, to)| text.replace(from, to))
}

/// Whether it is a page of the web, and not one of the other browser's own or a script.
pub fn is_worth_keeping(url: &str) -> bool {
    url.len() <= LONGEST && (url.starts_with("https://") || url.starts_with("http://"))
}

/// A database can be locked by the browser it belongs to, so a copy is read. It is gone when this is dropped.
pub(crate) struct Copy {
    folder: PathBuf,
    file: PathBuf,
}

impl Copy {
    pub(crate) fn of(file: &Path) -> Result<Self, Error> {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let name = format!("browser-import-{}-{}", std::process::id(), NEXT.fetch_add(1, Ordering::Relaxed));
        let copy =
            Self { folder: std::env::temp_dir().join(&name), file: std::env::temp_dir().join(name).join("copy") };
        fs::create_dir(&copy.folder)?;
        fs::copy(file, &copy.file)?;
        // The latest changes can still be in a file beside it.
        for end in ["-wal", "-journal"] {
            let beside = |path: &Path| PathBuf::from(format!("{}{end}", path.display()));
            match fs::copy(beside(file), beside(&copy.file)) {
                Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e.into()),
                _ => {}
            }
        }
        Ok(copy)
    }

    pub(crate) fn read<T>(
        &self,
        query: &str,
        row: impl FnMut(&rusqlite::Row<'_>) -> rusqlite::Result<T>,
    ) -> Result<Vec<T>, Error> {
        let db = Connection::open_with_flags(&self.file, OpenFlags::SQLITE_OPEN_READ_WRITE)?;
        let mut query = db.prepare(query)?;
        // One odd row is no reason to give up on the others.
        let found = query.query_map([], row)?.filter_map(Result::ok).collect();
        Ok(found)
    }
}

impl Drop for Copy {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.folder);
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    pub(crate) struct Folder(pub(crate) PathBuf);
    impl Folder {
        pub(crate) fn new(name: &str) -> Self {
            let path = std::env::temp_dir().join(format!("browser-other-{name}-{}", std::process::id()));
            let _ = fs::remove_dir_all(&path);
            fs::create_dir_all(&path).unwrap();
            Self(path)
        }
        pub(crate) fn write(&self, file: &str, text: impl AsRef<[u8]>) {
            let path = self.0.join(file);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, text).unwrap();
        }
        pub(crate) fn database(&self, file: &str, sql: &str) -> Connection {
            let db = Connection::open(self.0.join(file)).unwrap();
            db.execute_batch(sql).unwrap();
            db
        }
    }
    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn mark(url: &str, title: &str, added: i64, folder: &str) -> Bookmark {
        Bookmark { url: url.into(), title: title.into(), added, folder: folder.into() }
    }
    fn page(url: &str, title: &str, visits: u32, last_visit: i64) -> Page {
        Page { url: url.into(), title: title.into(), visits, last_visit }
    }

    #[test]
    fn profiles_of_chromium_have_their_names() {
        let root = Folder::new("names");
        root.write(
            "Local State",
            r#"{"profile":{"info_cache":{"Default":{"name":"Me"},"Profile 1":{"name":"Work"}}}}"#,
        );
        for file in ["Profile 1/History", "Default/Bookmarks", "System Profile/History", "Crashpad/x"] {
            root.write(file, "");
        }
        let found: Vec<_> = sources(&root.0).into_iter().map(|s| s.name).collect();
        assert_eq!(found, ["Me", "Work"]);
        assert!(sources(Path::new("/nowhere")).is_empty());
    }

    #[test]
    fn chromium_is_read_even_while_it_is_locked() {
        let root = Folder::new("chromium");
        root.write(
            "Bookmarks",
            r#"{"roots":{"other":{"children":[{"name":"New","url":"https://b.nz/","date_added":"13400000002000000"}]},
                "bookmark_bar":{"name":"Bar","children":[{"name":"Folder","children":[{"name":"In\nside","children":[{"name":"Old","url":"https://a.nz/","date_added":"13400000001000000"}]}]}]}}}"#,
        );
        assert_eq!(
            bookmarks(&root.0).unwrap(),
            [
                mark("https://a.nz/", "Old", 1_755_526_401, "Folder\nIn side"),
                mark("https://b.nz/", "New", 1_755_526_402, "")
            ]
        );
        let db = root.database(
            "History",
            "CREATE TABLE urls (url TEXT, title TEXT, visit_count INTEGER, last_visit_time INTEGER, hidden INTEGER);
             INSERT INTO urls VALUES ('https://a.nz/', 'A', 3, 13400000001000000, 0), ('https://b.nz/', 'B', 1, 13400000002000000, 0),
                ('https://frame.nz/', '', 1, 13400000002000000, 1), ('https://typed.nz/', '', 0, 0, 0);",
        );
        db.execute_batch("PRAGMA locking_mode = exclusive; BEGIN EXCLUSIVE;").unwrap();
        assert_eq!(
            pages(&root.0).unwrap(),
            [page("https://b.nz/", "B", 1, 1_755_526_402), page("https://a.nz/", "A", 3, 1_755_526_401)]
        );
    }

    #[test]
    fn safari_keeps_titles_with_the_visits() {
        let root = Folder::new("safari");
        // Left open, so that everything is still in the file beside it.
        let _db = root.database(
            "History.db",
            "PRAGMA journal_mode = wal;
             CREATE TABLE history_items (id INTEGER PRIMARY KEY, url TEXT, visit_count INTEGER);
             CREATE TABLE history_visits (history_item INTEGER, visit_time REAL, title TEXT);
             INSERT INTO history_items VALUES (1, 'https://a.nz/', 2);
             INSERT INTO history_visits VALUES (1, 200.5, 'Now'), (1, 100.5, 'Before');",
        );
        assert_eq!(pages(&root.0).unwrap(), [page("https://a.nz/", "Now", 2, 978_307_400)]);
    }

    #[test]
    fn firefox_keeps_both_in_one_file() {
        let root = Folder::new("firefox");
        let _db = root.database(
            "places.sqlite",
            "CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, hidden INTEGER, last_visit_date INTEGER);
             CREATE TABLE moz_bookmarks (id INTEGER PRIMARY KEY, type INTEGER, fk INTEGER, parent INTEGER, title TEXT, dateAdded INTEGER, guid TEXT);
             INSERT INTO moz_places VALUES (1, 'https://a.nz/', 'A', 2, 0, 5000000), (2, 'https://b.nz/', NULL, 0, 0, NULL);
             INSERT INTO moz_bookmarks VALUES (1, 2, NULL, 0, '', 1, 'root________'), (2, 2, NULL, 1, 'toolbar', 1, 'toolbar_____'),
                (3, 2, NULL, 2, 'Birds', 1, 'a'), (4, 2, NULL, 3, 'Kites', 1, 'b'), (5, 1, 2, 4, 'B', 7000000, 'c'), (6, 1, 2, 3, NULL, 6000000, 'd');",
        );
        assert_eq!(pages(&root.0).unwrap(), [page("https://a.nz/", "A", 2, 5)]);
        assert_eq!(bookmarks(&root.0).unwrap(), [mark("https://b.nz/", "B", 7, "Birds\nKites")]);
    }

    #[test]
    fn a_bookmarks_file_is_read_with_and_without_dates() {
        let text = r#"<!DOCTYPE NETSCAPE-Bookmark-file-1><DL><p>
            <DT><H3 ADD_DATE="1">Birds</H3><DL><p>
            <DT><A HREF="https://a.nz/?a=1&amp;b=2" ADD_DATE="50" ICON="data:x">Kites &amp; &lt;hawks&gt;</A>
            <dt><a href="https://b.nz/">B</a></DL><p><DT><A HREF="https://c.nz/">C</A><ABBR>x</ABBR>"#;
        assert_eq!(
            bookmarks_in_html(text, 100),
            [
                mark("https://a.nz/?a=1&b=2", "Kites & <hawks>", 50, "Birds"),
                mark("https://b.nz/", "B", 98, "Birds"),
                mark("https://c.nz/", "C", 99, "")
            ]
        );
        assert!(bookmarks_in_html("<a", 1).is_empty() && bookmarks_in_html("<é href>", 1).is_empty());
    }

    #[test]
    fn what_is_missing_or_damaged_is_an_error() {
        let root = Folder::new("damaged");
        assert!(bookmarks(&root.0).unwrap().is_empty());
        assert!(matches!(pages(&root.0), Err(Error::Unreadable(_))));
        root.write("History", "not a database");
        root.write("Bookmarks", "{");
        assert!(pages(&root.0).is_err() && bookmarks(&root.0).is_err());
        assert!(
            is_worth_keeping("https://a.nz/")
                && !is_worth_keeping("chrome://settings")
                && !is_worth_keeping("javascript:x")
        );
    }

    #[cfg(unix)]
    #[test]
    fn a_file_that_may_not_be_read_says_so() {
        use std::os::unix::fs::PermissionsExt;
        let root = Folder::new("closed");
        root.write("History", "");
        fs::set_permissions(root.0.join("History"), fs::Permissions::from_mode(0o0)).unwrap();
        assert!(matches!(pages(&root.0), Err(Error::NotAllowed)));
    }
}
