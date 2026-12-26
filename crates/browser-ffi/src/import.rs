//! Bringing over what another browser has. These calls take a moment, so not from the main thread.

use crate::{Core, KeptPage, in_order, now};
use browser_core::{
    history::Page,
    import::{self, Error},
    safari,
    store::Bookmark,
};
use std::{collections::HashSet, path::Path};

/// A profile of another browser.
#[derive(uniffi::Record)]
pub struct OtherProfile {
    /// Empty if it has none.
    pub name: String,
    pub folder: String,
}

/// How many were new.
#[derive(uniffi::Record, Debug, PartialEq, Eq)]
pub struct Imported {
    pub bookmarks: u32,
    pub pages: u32,
}

#[derive(Debug, uniffi::Error)]
#[uniffi(flat_error)]
pub enum ImportError {
    /// The system does not let this app read the file.
    NotAllowed,
    Unreadable(String),
}

impl std::fmt::Display for ImportError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::NotAllowed => f.write_str("not allowed"),
            Self::Unreadable(reason) => f.write_str(reason),
        }
    }
}

impl From<Error> for ImportError {
    fn from(e: Error) -> Self {
        match e {
            Error::NotAllowed => Self::NotAllowed,
            Error::Unreadable(reason) => Self::Unreadable(reason),
        }
    }
}

/// The tabs of a window, or a tab group if it has a name.
#[derive(uniffi::Record)]
pub struct TabGroup {
    pub name: String,
    pub tabs: Vec<OtherTab>,
}

#[derive(uniffi::Record)]
pub struct OtherTab {
    pub url: String,
    pub title: String,
    pub pinned: bool,
}

/// The open windows of Safari, then its tab groups. Nothing of private windows.
#[uniffi::export]
pub fn safari_tabs(library: &str) -> Result<Vec<TabGroup>, ImportError> {
    let tab = |t: safari::Tab| OtherTab { url: t.url, title: t.title, pinned: t.pinned };
    let group = |g: safari::Group| {
        let tabs = g.tabs.into_iter().filter(|t| import::is_worth_keeping(&t.url)).map(tab).collect();
        TabGroup { name: g.name, tabs }
    };
    Ok(safari::tabs(Path::new(library))?.into_iter().map(group).collect())
}

/// The icon of a site. Its file has the MD5 of `id` as its name.
#[derive(uniffi::Record)]
pub struct SiteIcon {
    pub host: String,
    pub id: String,
}

#[uniffi::export]
pub fn safari_icons(library: &str) -> Result<Vec<SiteIcon>, ImportError> {
    Ok(safari::icons(Path::new(library))?.into_iter().map(|(host, id)| SiteIcon { host, id }).collect())
}

/// Where the files of the icons are.
#[uniffi::export]
pub fn safari_icon_folder(library: &str) -> String {
    safari::icon_folder(Path::new(library)).join("favicons").to_string_lossy().into_owned()
}

#[derive(uniffi::Record)]
pub struct SiteCookie {
    pub domain: String,
    pub name: String,
    pub path: String,
    pub value: String,
    /// Seconds since 1970.
    pub expires: i64,
    pub secure: bool,
    pub http_only: bool,
    /// Lax or strict. Nothing if the site asked for neither.
    pub same_site: Option<String>,
}

/// What keeps the user signed in to sites. Only for the web engine's own store: never log it or write it down.
#[uniffi::export]
pub fn safari_cookies(library: &str) -> Result<Vec<SiteCookie>, ImportError> {
    let cookie = |c: safari::Cookie| SiteCookie {
        domain: c.domain,
        name: c.name,
        path: c.path,
        value: c.value,
        expires: c.expires,
        secure: c.secure,
        http_only: c.http_only,
        same_site: match c.same_site {
            safari::SameSite::Lax => Some("lax".into()),
            safari::SameSite::Strict => Some("strict".into()),
            safari::SameSite::None | safari::SameSite::Open => None,
        },
    };
    Ok(safari::cookies(Path::new(library), now())?.into_iter().map(cookie).collect())
}

/// The profiles in the folder of a browser that is like Chrome or Firefox.
#[uniffi::export]
pub fn other_profiles(root: &str) -> Vec<OtherProfile> {
    import::sources(Path::new(root))
        .into_iter()
        .map(|s| OtherProfile { name: s.name, folder: s.folder.to_string_lossy().into_owned() })
        .collect()
}

#[uniffi::export]
impl Core {
    /// From the folder of another browser's profile. Of Safari only the history.
    pub fn import_profile(&self, folder: &str, bookmarks: bool, pages: bool) -> Result<Imported, ImportError> {
        let folder = Path::new(folder);
        // Both are read before anything is added.
        let bookmarks = if bookmarks { import::bookmarks(folder)? } else { Vec::new() };
        let pages = if pages { import::pages(folder)? } else { Vec::new() };
        Ok(self.import(pages, bookmarks))
    }

    /// From the file that every browser can save its bookmarks to.
    pub fn import_bookmarks_file(&self, path: &str) -> Result<Imported, ImportError> {
        let text = std::fs::read(path).map_err(Error::from)?;
        Ok(self.import(Vec::new(), import::bookmarks_in_html(&String::from_utf8_lossy(&text), now())))
    }

    /// Those that only the app itself can read.
    pub fn import_bookmarks(&self, bookmarks: Vec<KeptPage>) -> Imported {
        let bookmarks = bookmarks
            .into_iter()
            .map(|b| Bookmark { url: b.url, title: b.title, added: b.time, folder: b.folder })
            .collect();
        self.import(Vec::new(), bookmarks)
    }
}

impl Core {
    fn import(&self, mut pages: Vec<Page>, mut bookmarks: Vec<Bookmark>) -> Imported {
        pages.retain(|p| import::is_worth_keeping(&p.url));
        bookmarks.retain(|b| import::is_worth_keeping(&b.url));
        // The stored history has to be there first, or its visits would be added to these.
        if let Some((disk, _)) = &self.kept {
            disk.flush();
        }
        let mut new = Imported { bookmarks: 0, pages: 0 };
        let mut history = self.history();
        for page in &pages {
            new.pages += u32::from(history.import(page.clone()));
        }
        drop(history);
        let mut marks = self.marks();
        // Older versions left the folders out. Those go into theirs now, instead of being there twice.
        let on_top: HashSet<_> = bookmarks.iter().filter(|b| b.folder.is_empty()).map(|b| &b.url).collect();
        let in_folder: HashSet<_> =
            bookmarks.iter().filter(|b| !b.folder.is_empty()).map(|b| (&b.url, &b.title)).collect();
        let moved =
            |b: &Bookmark| b.folder.is_empty() && !on_top.contains(&b.url) && in_folder.contains(&(&b.url, &b.title));
        let gone: Vec<String> = marks.iter().filter(|b| moved(b)).map(|b| b.url.clone()).collect();
        marks.retain(|b| !moved(b));
        let mut known: HashSet<_> = marks.iter().map(|b| (b.url.clone(), b.folder.clone())).collect();
        for mark in &bookmarks {
            if known.insert((mark.url.clone(), mark.folder.clone())) {
                marks.push(mark.clone());
                new.bookmarks += 1;
            }
        }
        new.bookmarks = new.bookmarks.saturating_sub(u32::try_from(gone.len()).unwrap_or(0));
        in_order(&mut marks);
        drop(marks);
        self.write(move |store, profile| {
            gone.iter().try_for_each(|url| store.forget_bookmark(profile, url, Some("")))?;
            store.import(profile, &pages, &bookmarks)
        });
        new
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::storage::Storage;
    use std::sync::Arc;

    #[test]
    fn what_is_imported_is_there_at_once_and_after_a_restart() {
        let folder = std::env::temp_dir().join(format!("browser-ffi-import-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let (file, html) = (folder.join("browser.db"), folder.join("Bookmarks.html"));
        std::fs::write(&html, r#"<dl><a href="https://a.nz/" add_date="9">Kite</a><a href="javascript:x">No</a><h3>Birds</h3><dl><a href="https://b.nz/" add_date="8">Hawk</a></dl></dl>"#).unwrap();
        let storage = Storage::open(file.to_str().unwrap()).unwrap();
        let core = storage.core(1);
        // As from a version that left the folders out.
        core.save_bookmark("https://b.nz/", "Hawk");
        let new = core.import_bookmarks_file(html.to_str().unwrap()).unwrap();
        assert_eq!(new, Imported { bookmarks: 1, pages: 0 });
        let page = |url: &str, title: &str, folder: &str| KeptPage {
            url: url.into(),
            title: title.into(),
            time: 1,
            folder: folder.into(),
        };
        let again = vec![page("https://a.nz/", "Other", ""), page("https://b.nz/", "Hawk", "Birds")];
        assert_eq!(core.import_bookmarks(again).bookmarks, 0);
        assert_eq!(core.suggest("kite", 5).len(), 1);
        storage.flush();
        assert_eq!(storage.take_error(), None);
        let marks = Storage::open(file.to_str().unwrap()).unwrap().core(1).bookmarks();
        let brief: Vec<_> = marks.iter().map(|b| (&b.title[..], b.time, &b.folder[..])).collect();
        assert_eq!(brief, [("Hawk", 8, "Birds"), ("Kite", 9, "")]);
        let hawk = core.bookmarks().remove(0);
        core.change_bookmark(hawk, "Falcon", "Birds\nLarge");
        core.save_bookmark("https://b.nz/", "Top");
        storage.flush();
        for core in [Arc::clone(&core), Storage::open(file.to_str().unwrap()).unwrap().core(1)] {
            let brief: Vec<_> = core.bookmarks().iter().map(|b| (b.title.clone(), b.folder.clone())).collect();
            let expected = [("Falcon", "Birds\nLarge"), ("Kite", ""), ("Top", "")];
            assert_eq!(brief, expected.map(|(title, folder)| (title.to_owned(), folder.to_owned())));
        }
        core.forget_bookmark("https://b.nz/", None);
        assert!(!core.is_bookmarked("https://b.nz/"));
        assert!(core.import_profile("/nowhere", true, true).is_err());
        drop((core, storage));
        std::fs::remove_dir_all(&folder).unwrap();
    }
}
