//! Profiles, windows and history on disk, and the tab list of a window.

use crate::Core;
use browser_core::{
    StoreError,
    disk::Disk,
    store::{self, Store},
    tabs::{Place, Tabs},
};
use std::{
    path::Path,
    sync::{Arc, Mutex, MutexGuard, PoisonError, Weak},
};

#[derive(Debug, uniffi::Error)]
#[uniffi(flat_error)]
pub enum StorageError {
    /// The file is damaged, from a newer version, or cannot be read.
    Failed(String),
}

impl std::fmt::Display for StorageError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let Self::Failed(reason) = self;
        f.write_str(reason)
    }
}

impl From<StoreError> for StorageError {
    fn from(e: StoreError) -> Self {
        Self::Failed(e.to_string())
    }
}

#[derive(uniffi::Record)]
pub struct Profile {
    pub id: i64,
    pub name: String,
    /// The identifier of its `WKWebsiteDataStore`.
    pub data: String,
    /// A name the app knows. Empty until one is chosen.
    pub color: String,
    /// Which photo stands for it, by a name the app knows. Empty for none.
    pub photo: String,
}

impl From<store::Profile> for Profile {
    fn from(p: store::Profile) -> Self {
        Self { id: p.id, name: p.name, data: p.data, color: p.color, photo: p.photo }
    }
}

#[derive(uniffi::Record)]
pub struct SavedWindow {
    pub id: i64,
    pub profile: i64,
    pub selected: Option<u64>,
    pub tabs: Vec<SavedTab>,
}

#[derive(uniffi::Record)]
pub struct SavedTab {
    pub id: u64,
    pub url: String,
    pub title: String,
    pub pinned: bool,
    /// Seconds since 1970.
    pub last_seen: i64,
}

/// Everything on disk. Reading answers at once; writing happens in the background, in order.
#[derive(uniffi::Object)]
pub struct Storage {
    reader: Mutex<Store>,
    pub(crate) disk: Arc<Disk>,
    /// Those in use, by profile, for what comes from other devices.
    pub(crate) cores: Cores,
}

pub(crate) type Cores = Arc<Mutex<Vec<(i64, Weak<Core>)>>>;

#[uniffi::export]
impl Storage {
    #[uniffi::constructor]
    pub fn open(path: &str) -> Result<Self, StorageError> {
        let path = Path::new(path);
        // The first one creates the file, so the second finds it complete.
        let disk = Disk::new(Store::open(path)?);
        Ok(Self { reader: Mutex::new(Store::open(path)?), disk: Arc::new(disk), cores: Cores::default() })
    }

    pub fn profiles(&self) -> Result<Vec<Profile>, StorageError> {
        Ok(self.reader().profiles()?.into_iter().map(Into::into).collect())
    }

    pub fn add_profile(&self, name: &str, data: &str, color: &str, photo: &str) -> Result<Profile, StorageError> {
        Ok(self.reader().add_profile(name, data, color, photo)?.into())
    }

    pub fn change_profile(&self, id: i64, name: String, color: String, photo: String) {
        self.disk.run(move |store| store.change_profile(id, &name, &color, &photo));
    }

    /// Deletes its history, bookmarks and windows. Once the web engine has deleted its site data, `forget_profile`
    /// does the rest. Until then it is one of `removed_profiles`.
    pub fn remove_profile(&self, id: i64) {
        self.disk.run(move |store| store.remove_profile(id));
    }

    pub fn forget_profile(&self, id: i64) {
        self.disk.run(move |store| store.forget_profile(id));
    }

    pub fn removed_profiles(&self) -> Result<Vec<Profile>, StorageError> {
        Ok(self.reader().removed_profiles()?.into_iter().map(Into::into).collect())
    }

    /// The address bar, history and bookmarks of a profile. Its stored history arrives a moment later.
    pub fn core(&self, profile: i64) -> Arc<Core> {
        let bookmarks = self.reader().bookmarks(profile).unwrap_or_default();
        let core = Arc::new(Core::stored(Arc::clone(&self.disk), profile, bookmarks));
        let mut cores = self.cores.lock().unwrap_or_else(PoisonError::into_inner);
        cores.retain(|(_, core)| core.strong_count() > 0);
        cores.push((profile, Arc::downgrade(&core)));
        core
    }

    pub fn windows(&self) -> Result<Vec<SavedWindow>, StorageError> {
        let windows = self.reader().windows()?;
        Ok(windows
            .into_iter()
            .map(|w| SavedWindow {
                id: w.id,
                profile: w.profile,
                selected: w.selected.map(i64::cast_unsigned),
                tabs: w
                    .tabs
                    .into_iter()
                    .map(|t| SavedTab {
                        id: t.id.cast_unsigned(),
                        url: t.url,
                        title: t.title,
                        pinned: t.pinned,
                        last_seen: t.last_seen,
                    })
                    .collect(),
            })
            .collect())
    }

    pub fn save_window(&self, window: SavedWindow) {
        let window = store::SavedWindow {
            id: window.id,
            profile: window.profile,
            selected: window.selected.map(u64::cast_signed),
            tabs: window
                .tabs
                .into_iter()
                .map(|t| store::SavedTab {
                    id: t.id.cast_signed(),
                    url: t.url,
                    title: t.title,
                    pinned: t.pinned,
                    last_seen: t.last_seen,
                })
                .collect(),
        };
        self.disk.run(move |store| store.save_window(&window));
    }

    pub fn forget_window(&self, id: i64) {
        self.disk.run(move |store| store.forget_window(id));
    }

    /// What the web engine needs to bring the tab back. The tab has to be in a saved window.
    pub fn save_state(&self, tab: u64, data: Vec<u8>) {
        self.disk.run(move |store| store.save_state(tab.cast_signed(), &data));
    }

    pub fn state(&self, tab: u64) -> Option<Vec<u8>> {
        self.reader().state(tab.cast_signed()).ok().flatten()
    }

    /// The first free tab id. Ask once at the start and count on from there.
    pub fn next_tab(&self) -> Result<u64, StorageError> {
        Ok(self.reader().next_tab()?.cast_unsigned())
    }

    /// Waits until everything is written. For quitting.
    pub fn flush(&self) {
        self.disk.flush();
    }

    /// What went wrong last while writing, once.
    pub fn take_error(&self) -> Option<String> {
        self.disk.take_error()
    }
}

impl Storage {
    fn reader(&self) -> MutexGuard<'_, Store> {
        self.reader.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

#[derive(uniffi::Record)]
pub struct TabPlace {
    pub id: u64,
    pub pinned: bool,
}

/// Order and selection of the tabs in one window. The app keeps the web views, by id.
#[derive(uniffi::Object, Default)]
pub struct TabList {
    tabs: Mutex<Tabs>,
}

#[uniffi::export]
impl TabList {
    #[uniffi::constructor]
    pub fn new() -> Self {
        Self::default()
    }

    #[uniffi::constructor]
    pub fn restore(window: &SavedWindow) -> Self {
        let tabs = window.tabs.iter().map(|t| (t.id, t.url.clone(), t.title.clone(), t.pinned));
        Self { tabs: Mutex::new(Tabs::restore(tabs, window.selected)) }
    }

    /// In the order they are shown.
    pub fn order(&self) -> Vec<TabPlace> {
        self.tabs().list().iter().map(|t| TabPlace { id: t.id, pinned: t.pinned }).collect()
    }

    pub fn selected(&self) -> Option<u64> {
        self.tabs().selected().map(|t| t.id)
    }

    /// Adds a tab at the end, or beside the tab whose link opened it.
    pub fn open(&self, id: u64, from: Option<u64>, select: bool) {
        self.tabs().open(id, "", from.map_or(Place::End, Place::From), select);
    }

    pub fn select(&self, id: u64) {
        self.tabs().select(id);
    }

    pub fn step(&self, by: i32) {
        self.tabs().step(by as isize);
    }

    /// Tell it about every page, so that a closed tab is only remembered when it had one.
    pub fn update(&self, id: u64, url: &str, title: &str) {
        self.tabs().update(id, url, title);
    }

    pub fn close(&self, id: u64) {
        self.tabs().close(id);
    }

    /// Brings back the tab that was closed last, under its old id.
    pub fn reopen(&self) -> Option<u64> {
        self.tabs().reopen()
    }

    /// Brings back this one. False if it is not remembered.
    pub fn reopen_one(&self, id: u64) -> bool {
        self.tabs().reopen_one(id)
    }

    pub fn move_to(&self, id: u64, to: u32) {
        self.tabs().move_to(id, to as usize);
    }

    pub fn pin(&self, id: u64, pinned: bool) {
        self.tabs().pin(id, pinned);
    }
}

impl TabList {
    fn tabs(&self) -> MutexGuard<'_, Tabs> {
        self.tabs.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_window_and_history_outlast_the_app() {
        let folder = std::env::temp_dir().join(format!("browser-ffi-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let path = folder.join("browser.db");
        let path = path.to_str().unwrap();

        let storage = Storage::open(path).unwrap();
        let profile = storage.add_profile("Home", "store", "", "").unwrap();
        let core = storage.core(profile.id);
        core.record_visit("https://a.nz/", "Kite");
        core.record_visit("https://b.nz/1", "Hawk");
        core.hide_site("b.nz");
        let tab = SavedTab { id: 3, url: "https://a.nz/".into(), title: "Kite".into(), pinned: true, last_seen: 5 };
        storage.save_window(SavedWindow { id: 1, profile: profile.id, selected: Some(3), tabs: vec![tab] });
        storage.save_state(3, vec![1, 2, 3]);
        storage.flush();
        assert_eq!(storage.take_error(), None);
        drop((core, storage));

        let storage = Storage::open(path).unwrap();
        assert_eq!(storage.profiles().unwrap()[0].data, "store");
        let windows = storage.windows().unwrap();
        assert_eq!((windows[0].selected, windows[0].tabs[0].pinned), (Some(3), true));
        assert_eq!(storage.state(3), Some(vec![1, 2, 3]));
        assert_eq!(storage.next_tab().unwrap(), 4);
        assert_eq!(TabList::restore(&windows[0]).selected(), Some(3));
        let core = storage.core(1);
        core.record_visit("https://a.nz/", "");
        core.wait_for_history();
        assert_eq!(core.suggest("kit", 5)[0].title, "Kite");
        assert_eq!(
            core.top_sites(5).iter().map(|s| &s.host[..]).collect::<Vec<_>>(),
            ["a.nz"],
            "the other is still hidden"
        );
        let version = core.history_version();
        core.forget_page("https://b.nz/1");
        core.record_visit("https://b.nz/1", "Hawk");
        assert!(core.top_sites(5).len() == 2 && core.history_version() > version);
        drop((core, storage));
        std::fs::remove_dir_all(&folder).unwrap();
    }

    #[test]
    fn a_file_that_cannot_be_opened_is_an_error() {
        assert!(Storage::open("/nowhere/browser.db").is_err());
    }
}
