//! What only Safari has: open tabs and tab groups, cookies and icons. Its files are only read, and only when the user
//! asks for it. `library` is the user's Library folder.

use crate::import::{Copy, Error, UNTIL_2001};
use std::{
    collections::HashSet,
    fs, io,
    path::{Path, PathBuf},
};

/// The tabs of a window, or a tab group if it has a name.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Group {
    pub name: String,
    pub tabs: Vec<Tab>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Tab {
    pub url: String,
    pub title: String,
    pub pinned: bool,
}

/// Safari's own folder is inside its container in newer systems.
fn file(library: &Path, name: &str) -> PathBuf {
    let new = library.join("Containers/com.apple.Safari/Data/Library").join(name);
    // One that may not be looked at counts as there, so that the user hears why.
    match fs::metadata(&new) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => library.join(name),
        _ => new,
    }
}

/// The windows that are open, then the tab groups. Nothing of private windows.
pub fn tabs(library: &Path) -> Result<Vec<Group>, Error> {
    let copy = Copy::of(&file(library, "Safari/SafariTabs.db"))?;
    // These came with newer versions.
    let has: Vec<String> = copy.read("SELECT name FROM pragma_table_info('bookmarks')", |r| r.get(0))?;
    let or_0 = |name: &'static str| if has.iter().any(|n| n == name) { name } else { "0" };
    let (hidden, deleted, special) = (or_0("hidden"), or_0("deleted"), or_0("special_id"));
    // A window names its group by number or by one of its identifiers.
    let group = |column: &str, which: &str| {
        copy.read(
            &format!(
                "SELECT b.id FROM windows w JOIN bookmarks b
                 ON CAST(w.{column} AS TEXT) IN (CAST(b.id AS TEXT), b.external_uuid, b.server_id)
                 WHERE {which} GROUP BY b.id ORDER BY min(w.id)"
            ),
            |r| r.get::<_, i64>(0),
        )
    };
    let private: HashSet<i64> = group("private_tab_group_id", "1")?.into_iter().collect();
    // Windows that were open when Safari quit are closed, but of the last session.
    let mut windows = group("local_tab_group_id", "w.date_closed IS NULL OR w.is_last_session = 1")?;
    windows.retain(|id| !private.contains(id));
    let mut unnamed = private;
    unnamed.extend(group("local_tab_group_id", "1")?);
    // Those of a profile are in its folder (2), the others at the root or in a list (3).
    let named: Vec<(i64, String)> = copy.read(
        &format!(
            "SELECT id, title FROM bookmarks WHERE type = 1 AND subtype = 0 AND {special} = 0 AND {hidden} = 0 AND {deleted} = 0
             AND title NOT IN ('', 'Local', 'Private', 'pinned', 'privatePinned', 'recentlyClosed', 'TopScopedBookmarkList')
             AND (parent = 0 OR parent IN (SELECT id FROM bookmarks WHERE type = 1 AND subtype IN (2, 3)))
             ORDER BY parent, order_index, id"
        ),
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    let inside = |parent: &str, pinned: bool| {
        copy.read(
            &format!(
                "SELECT url, coalesce(title, '') FROM bookmarks WHERE parent IN ({parent}) AND type = 0
                 AND {deleted} = 0 AND url LIKE 'http%' ORDER BY parent, order_index, id"
            ),
            |r| Ok(Tab { url: r.get(0)?, title: r.get(1)?, pinned }),
        )
    };
    let mut found = Vec::new();
    for id in windows {
        found.push(Group { name: String::new(), tabs: inside(&id.to_string(), false)? });
    }
    // Every window of Safari shows the pinned ones. Here they belong to one.
    let mut pinned = inside("SELECT id FROM bookmarks WHERE type = 1 AND title = 'pinned'", true)?;
    if found.is_empty() {
        found.push(Group { name: String::new(), tabs: Vec::new() });
    }
    pinned.append(&mut found[0].tabs);
    found[0].tabs = pinned;
    for (id, name) in named.into_iter().filter(|(id, _)| !unnamed.contains(id)) {
        found.push(Group { name, tabs: inside(&id.to_string(), false)? });
    }
    found.retain(|group| !group.tabs.is_empty());
    Ok(found)
}

/// For each site the name of the file with its icon, before hashing. The largest comes first.
pub fn icons(library: &Path) -> Result<Vec<(String, String)>, Error> {
    let rows: Vec<(String, String)> = Copy::of(&icon_folder(library).join("favicons.db"))?.read(
        "SELECT p.url, i.uuid FROM page_url p JOIN icon_info i ON i.uuid = p.uuid ORDER BY min(i.width, 64) DESC, i.timestamp DESC",
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    let mut seen = HashSet::new();
    let host = |url: &str| url::Url::parse(url).ok()?.host_str().map(str::to_owned);
    Ok(rows
        .into_iter()
        .filter_map(|(url, id)| Some((host(&url)?, id)))
        .filter(|(host, _)| seen.insert(host.clone()))
        .collect())
}

pub fn icon_folder(library: &Path) -> PathBuf {
    let old = library.join("Safari/Favicon Cache");
    if old.join("favicons.db").exists() { old } else { file(library, "Safari/Favicon Cache") }
}

#[derive(Clone, PartialEq, Eq)]
pub struct Cookie {
    pub domain: String,
    pub name: String,
    pub path: String,
    pub value: String,
    /// Seconds since 1970.
    pub expires: i64,
    pub secure: bool,
    pub http_only: bool,
    pub same_site: SameSite,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SameSite {
    /// The site did not say.
    Open,
    None,
    Lax,
    Strict,
}

/// Those that have not expired at `now`.
pub fn cookies(library: &Path, now: i64) -> Result<Vec<Cookie>, Error> {
    let bytes = fs::read(file(library, "Cookies/Cookies.binarycookies"))?;
    let all = read_cookies(&bytes).ok_or_else(|| Error::Unreadable("Cookies.binarycookies".into()))?;
    Ok(all.into_iter().filter(|c| c.expires > now).collect())
}

/// The file has pages, and each page has cookies. Sizes of pages are written big end first, everything else little end
/// first. Damaged cookies are left out.
fn read_cookies(bytes: &[u8]) -> Option<Vec<Cookie>> {
    let big = |at: usize| Some(u32::from_be_bytes(bytes.get(at..at + 4)?.try_into().ok()?) as usize);
    if bytes.get(..4)? != b"cook" {
        return None;
    }
    let count = big(4)?;
    let mut start = 8 + count.checked_mul(4)?;
    let mut found = Vec::new();
    for i in 0..count {
        let end = start.checked_add(big(8 + i * 4)?)?;
        let page = bytes.get(start..end)?;
        let cookies = little(page, 4)?;
        found.extend((0..cookies).map_while(|n| little(page, 8 + n * 4)).filter_map(|at| read_cookie(page.get(at..)?)));
        start = end;
    }
    Some(found)
}

fn little(bytes: &[u8], at: usize) -> Option<usize> {
    Some(u32::from_le_bytes(bytes.get(at..at.checked_add(4)?)?.try_into().ok()?) as usize)
}

fn read_cookie(bytes: &[u8]) -> Option<Cookie> {
    let bytes = bytes.get(..little(bytes, 0)?)?;
    let flags = little(bytes, 8)?;
    let text = |place: usize| {
        let rest = bytes.get(little(bytes, place)?..)?;
        let end = rest.iter().position(|b| *b == 0)?;
        std::str::from_utf8(&rest[..end]).ok().map(str::to_owned)
    };
    let expires = f64::from_le_bytes(bytes.get(40..48)?.try_into().ok()?);
    Some(Cookie {
        domain: text(16)?,
        name: text(20)?,
        path: text(24)?,
        value: text(28)?,
        expires: expires as i64 + UNTIL_2001,
        secure: flags & 1 != 0,
        http_only: flags & 4 != 0,
        same_site: match flags & 0x38 {
            0x38 => SameSite::Strict,
            0x28 => SameSite::Lax,
            0x20 => SameSite::None,
            _ => SameSite::Open,
        },
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::import::tests::Folder;

    const TABS: &str = "
        CREATE TABLE bookmarks (id INTEGER PRIMARY KEY, special_id INTEGER DEFAULT 0, parent INTEGER, type INTEGER, subtype INTEGER DEFAULT 0,
            title TEXT, url TEXT, order_index INTEGER, external_uuid TEXT, server_id TEXT, hidden INTEGER DEFAULT 0, deleted INTEGER DEFAULT 0);
        CREATE TABLE windows (id INTEGER PRIMARY KEY, local_tab_group_id, private_tab_group_id, date_closed REAL, is_last_session INTEGER DEFAULT 0);
        INSERT INTO bookmarks (id, parent, type, subtype, title, external_uuid) VALUES
            (1, 0, 1, 0, 'Local', 'u1'), (2, 0, 1, 0, 'Private', 'u2'), (3, 0, 1, 0, 'Local', 'u3'), (4, 0, 1, 0, 'Secret', 'u4'),
            (5, 0, 1, 0, 'Trip', 'u5'), (6, 0, 1, 2, 'Work', 'u6'), (7, 6, 1, 0, 'Reports', 'u7'), (8, 0, 1, 0, 'pinned', 'pinned'),
            (9, 0, 1, 0, 'privatePinned', 'privatePinned'), (10, 0, 1, 0, 'Local', 'u10'), (11, 5, 1, 0, 'TopScopedBookmarkList', 'u11');
        INSERT INTO windows VALUES (1, 1, 2, NULL, 0), (2, 3, 4, 700000000, 1), (3, 10, NULL, 600000000, 0);
        INSERT INTO bookmarks (parent, type, title, url, order_index) VALUES
            (1, 0, 'Second', 'https://a.nz/2', 1), (1, 0, 'First', 'https://a.nz/1', 0), (1, 0, 'Start', 'favorites://', 2),
            (2, 0, 'Hidden', 'https://private.nz/1', 0), (4, 0, 'Hidden', 'https://private.nz/2', 0), (9, 0, 'Hidden', 'https://private.nz/3', 0),
            (3, 0, 'Third', 'https://a.nz/3', 0), (5, 0, 'Ferry', 'https://b.nz/ferry', 0), (7, 0, 'June', 'https://c.nz/june', 0),
            (8, 0, 'Mail', 'https://mail.nz/', 0), (10, 0, 'Closed', 'https://a.nz/closed', 0);";

    fn seen(library: &Path) -> Vec<(String, Vec<String>)> {
        let line = |t: &Tab| format!("{}{}", if t.pinned { "*" } else { "" }, t.title);
        tabs(library).unwrap().iter().map(|g| (g.name.clone(), g.tabs.iter().map(line).collect())).collect()
    }

    #[test]
    fn open_windows_and_groups_are_found_but_nothing_private() {
        let library = Folder::new("safari-tabs");
        library.write("Safari/x", "");
        let db = library.database("Safari/SafariTabs.db", TABS);
        let expected = [
            ("", vec!["*Mail", "First", "Second"]),
            ("", vec!["Third"]),
            ("Trip", vec!["Ferry"]),
            ("Reports", vec!["June"]),
        ];
        let expected = expected.map(|(name, tabs)| (name.to_owned(), tabs.iter().map(|&t| t.to_owned()).collect()));
        assert_eq!(seen(&library.0), expected);
        // Other versions name the group of a window by its identifier.
        db.execute_batch("UPDATE windows SET local_tab_group_id = 'u1', private_tab_group_id = 'u2' WHERE id = 1; UPDATE windows SET private_tab_group_id = 'u4' WHERE id = 2;").unwrap();
        assert_eq!(seen(&library.0), expected);
        db.execute_batch("ALTER TABLE bookmarks DROP COLUMN hidden; ALTER TABLE bookmarks DROP COLUMN deleted;")
            .unwrap();
        assert_eq!(seen(&library.0), expected);
        assert!(tabs(Path::new("/nowhere")).is_err());
    }

    #[test]
    fn each_site_has_its_largest_icon() {
        let library = Folder::new("safari-icons");
        library.write("Safari/Favicon Cache/x", "");
        library.database(
            "Safari/Favicon Cache/favicons.db",
            "CREATE TABLE page_url (url TEXT, uuid TEXT); CREATE TABLE icon_info (uuid TEXT, url TEXT, timestamp REAL, width INTEGER, height INTEGER);
             INSERT INTO page_url VALUES ('https://a.nz/x', 'SMALL'), ('https://a.nz/y', 'LARGE'), ('https://b.nz:80', 'B'), ('odd', 'B'), ('https://c.nz', 'GONE');
             INSERT INTO icon_info VALUES ('SMALL', '', 9, 16, 16), ('LARGE', '', 1, 32, 32), ('B', '', 5, 16, 16);",
        );
        let pair = |host: &str, id: &str| (host.to_owned(), id.to_owned());
        assert_eq!(icons(&library.0).unwrap(), [pair("a.nz", "LARGE"), pair("b.nz", "B")]);
    }

    /// One in the way Safari writes them.
    fn cookie(flags: u32, texts: [&str; 4], expires: f64) -> Vec<u8> {
        let (mut head, mut end) = (Vec::new(), Vec::new());
        let places = texts.map(|text| {
            let at = 56 + u32::try_from(end.len()).unwrap();
            end.extend(text.bytes().chain([0]));
            at
        });
        for number in [56 + u32::try_from(end.len()).unwrap(), 0, flags, 0].into_iter().chain(places).chain([0, 0]) {
            head.extend(number.to_le_bytes());
        }
        head.extend([expires, 1.0].iter().flat_map(|time| time.to_le_bytes()));
        [head, end].concat()
    }

    #[test]
    fn cookies_are_read_until_they_expire() {
        let cookies_in = [
            cookie(5 | 0x28, [".a.nz", "id", "/", "42"], 900_000_000.5),
            cookie(0, ["a.nz", "old", "/x", ""], 1.0),
            cookie(0, ["b.nz", "plain", "/x", "ü"], 900_000_000.0),
        ];
        let page = |cookies: &[Vec<u8>]| {
            let mut page = vec![0, 0, 1, 0];
            page.extend(u32::try_from(cookies.len()).unwrap().to_le_bytes());
            let mut at = 12 + cookies.len() * 4;
            for one in cookies {
                page.extend(u32::try_from(at).unwrap().to_le_bytes());
                at += one.len();
            }
            page.extend([0; 4]);
            page.extend(cookies.concat());
            page
        };
        let pages = [page(&cookies_in[..2]), page(&cookies_in[2..])];
        let mut bytes = b"cook\0\0\0\x02".to_vec();
        bytes.extend(pages.iter().flat_map(|p| u32::try_from(p.len()).unwrap().to_be_bytes()));
        bytes.extend(pages.concat());
        bytes.extend(*b"checksum");
        let library = Folder::new("safari-cookies");
        library.write("Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies", &bytes);
        let found = cookies(&library.0, 1_700_000_000).unwrap();
        let brief: Vec<_> = found.iter().map(|c| (&c.domain[..], &c.name[..], &c.path[..], &c.value[..])).collect();
        assert_eq!(brief, [(".a.nz", "id", "/", "42"), ("b.nz", "plain", "/x", "ü")]);
        assert_eq!((found[0].secure, found[0].http_only, found[0].same_site), (true, true, SameSite::Lax));
        assert_eq!((found[1].secure, found[1].http_only, found[1].same_site), (false, false, SameSite::Open));
        assert_eq!(found[0].expires, 1_878_307_200);
        // Cut off or changed anywhere, it is an error or fewer cookies, never a crash.
        for end in 0..bytes.len() {
            let _ = read_cookies(&bytes[..end]);
            let mut odd = bytes.clone();
            odd[end] = 0xFF;
            let _ = read_cookies(&odd);
        }
    }
}
