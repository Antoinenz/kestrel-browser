//! Bringing over what another browser has. These calls take a moment, so not from the main thread.

use crate::{Core, KeptPage, now};
use browser_core::{
    history::Page,
    import::{self, Error},
    store::Bookmark,
};
use std::path::Path;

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
        let bookmarks = bookmarks.into_iter().map(|b| Bookmark { url: b.url, title: b.title, added: b.time }).collect();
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
        let mut known: std::collections::HashSet<_> = marks.iter().map(|b| b.url.clone()).collect();
        for mark in &bookmarks {
            if known.insert(mark.url.clone()) {
                marks.push(mark.clone());
                new.bookmarks += 1;
            }
        }
        // The same order as after a restart.
        marks.sort_by(|a, b| (a.added, &a.url).cmp(&(b.added, &b.url)));
        drop(marks);
        self.write(move |store, profile| store.import(profile, &pages, &bookmarks));
        new
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::storage::Storage;

    #[test]
    fn what_is_imported_is_there_at_once_and_after_a_restart() {
        let folder = std::env::temp_dir().join(format!("browser-ffi-import-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let (file, html) = (folder.join("browser.db"), folder.join("Bookmarks.html"));
        std::fs::write(&html, r#"<a href="https://a.nz/" add_date="9">Kite</a><a href="javascript:x">No</a>"#).unwrap();
        let storage = Storage::open(file.to_str().unwrap()).unwrap();
        let core = storage.core(1);
        let new = core.import_bookmarks_file(html.to_str().unwrap()).unwrap();
        assert_eq!(new, Imported { bookmarks: 1, pages: 0 });
        let again = vec![KeptPage { url: "https://a.nz/".into(), title: "Other".into(), time: 1 }];
        assert_eq!(core.import_bookmarks(again).bookmarks, 0);
        assert_eq!(core.suggest("kite", 5).len(), 1);
        storage.flush();
        assert_eq!(storage.take_error(), None);
        let marks = Storage::open(file.to_str().unwrap()).unwrap().core(1).bookmarks();
        assert_eq!((marks.len(), marks[0].title.as_str(), marks[0].time), (1, "Kite", 9));
        assert!(core.import_profile("/nowhere", true, true).is_err());
        drop((core, storage));
        std::fs::remove_dir_all(&folder).unwrap();
    }
}
