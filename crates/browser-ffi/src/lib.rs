//! What the apps can call. Calls are coarse and carry plain data; all decisions stay in `browser-core`.

mod import;
mod report;
mod storage;
mod sync;

use browser_core::{
    StoreError, address, bangs,
    disk::Disk,
    history::{self, History},
    omnibox,
    search::{self, Engine},
    sleep,
    store::{Bookmark, Store},
};
use std::{
    sync::{Arc, Mutex, MutexGuard, PoisonError, RwLock},
    time::{SystemTime, UNIX_EPOCH},
};

uniffi::setup_scaffolding!();

/// The one the user has chosen, for the whole app. Nothing stands for the default.
static ENGINE: RwLock<Option<Engine>> = RwLock::new(None);

fn engine() -> Engine {
    ENGINE.read().unwrap_or_else(PoisonError::into_inner).clone().unwrap_or_default()
}

#[derive(uniffi::Record)]
pub struct SearchEngine {
    pub id: String,
    pub name: String,
}

/// The ones the browser knows, the default first.
#[uniffi::export]
pub fn search_engines() -> Vec<SearchEngine> {
    search::built_in().map(|e| SearchEngine { id: e.id, name: e.name }).collect()
}

/// Searches with this one from now on, and returns its name. One that is not known is described by its two addresses,
/// with `%s` for the words. If they cannot work, the default takes over.
#[uniffi::export]
pub fn choose_search_engine(id: &str, results: &str, suggestions: &str) -> String {
    let chosen =
        search::built_in().find(|e| e.id == id).or_else(|| Engine::custom(results, suggestions)).unwrap_or_default();
    let name = chosen.name.clone();
    *ENGINE.write().unwrap_or_else(PoisonError::into_inner) = Some(chosen);
    name
}

/// Whether an address can be searched with.
#[uniffi::export]
pub fn can_search_with(results: &str) -> bool {
    Engine::custom(results, "").is_some()
}

#[derive(uniffi::Record)]
pub struct Destination {
    pub url: String,
    /// Whether words are searched for, here or on the site of a bang.
    pub is_search: bool,
    /// The words, without the bang. Empty when an address or a site itself opens.
    pub words: String,
    /// The name of the site a bang leads to. Do not ask the search engine for suggestions then, or it
    /// sees the words after all.
    pub site: Option<String>,
}

/// An address as the address field shows it.
#[derive(uniffi::Record)]
pub struct ShownAddress {
    pub text: String,
    pub host: Span,
}

/// A part of a text, counted in UTF-16 as the systems do.
#[derive(uniffi::Record)]
pub struct Span {
    pub start: u32,
    pub length: u32,
}

impl Span {
    fn new(text: &str, part: std::ops::Range<usize>) -> Self {
        let count = |text: &str| text.encode_utf16().count() as u32;
        Self { start: count(&text[..part.start]), length: count(&text[part]) }
    }
}

/// Short is without the protocol and `www.`.
#[uniffi::export]
pub fn show_address(address: &str, is_short: bool) -> ShownAddress {
    let shown = if is_short { address::short(address) } else { address::whole(address) };
    ShownAddress { host: Span::new(&shown.text, shown.host), text: shown.text }
}

/// The name of the site in an address that is being typed.
#[uniffi::export]
pub fn site_in(typed: &str) -> Span {
    Span::new(typed, address::host(typed))
}

#[derive(uniffi::Record)]
pub struct Bang {
    /// What is typed after the `!`.
    pub trigger: String,
    /// The name of the site it leads to.
    pub site: String,
}

#[derive(uniffi::Record)]
pub struct Page {
    pub url: String,
    pub title: String,
    /// Seconds since 1970, or 0 if it is only among the bookmarks.
    pub last_visit: i64,
    pub is_bookmark: bool,
}

/// What the start of an address stands for.
#[derive(uniffi::Record)]
pub struct Completion {
    /// What was typed and what follows.
    pub text: String,
    pub url: String,
    /// Empty if the site was only seen from the inside.
    pub title: String,
}

/// A page in the history or among the bookmarks.
#[derive(uniffi::Record)]
pub struct KeptPage {
    pub url: String,
    pub title: String,
    /// When it was last visited, or bookmarked. Seconds since 1970.
    pub time: i64,
    /// The names of the folders a bookmark is in, one per line, the outermost first. Empty if it is in none.
    #[uniffi(default = "")]
    pub folder: String,
}

impl From<&Bookmark> for KeptPage {
    fn from(b: &Bookmark) -> Self {
        Self { url: b.url.clone(), title: b.title.clone(), time: b.added, folder: b.folder.clone() }
    }
}

/// All pages at one host.
#[derive(uniffi::Record)]
pub struct Site {
    /// Without `www.`, and with the port if it has one.
    pub host: String,
    /// Its front page.
    pub url: String,
}

/// How short of memory the system says it is.
#[derive(uniffi::Enum)]
pub enum Pressure {
    Normal,
    Warning,
    Critical,
}

#[derive(uniffi::Record)]
pub struct TabUse {
    pub id: u64,
    pub idle_seconds: u64,
    pub megabytes: u32,
    pub protected: bool,
}

/// The address bar, history and bookmarks of one profile.
#[derive(uniffi::Object, Default)]
pub struct Core {
    history: Arc<Mutex<History>>,
    /// The oldest first.
    bookmarks: Mutex<Vec<Bookmark>>,
    /// Where they are kept, and for which profile. Private windows have none.
    kept: Option<(Arc<Disk>, i64)>,
}

#[uniffi::export]
impl Core {
    /// Keeps nothing on disk. For private windows and tests.
    #[uniffi::constructor]
    pub fn new() -> Self {
        Self::default()
    }

    /// Where the typed text leads, or nothing for blank text.
    pub fn resolve(&self, text: &str) -> Option<Destination> {
        let to = omnibox::resolve(text)?;
        let url = to.url(&engine());
        let (words, site) = match to {
            omnibox::Destination::Address(_) => (String::new(), None),
            omnibox::Destination::Search(words) => (words, None),
            omnibox::Destination::Site { name, words, .. } => (words, Some(name.to_owned())),
        };
        Some(Destination { url, is_search: !words.is_empty(), words, site })
    }

    /// Bangs that fit the one being typed at the end of the text, best first. Pass the text up to the
    /// insertion point.
    pub fn matching_bangs(&self, text: &str, limit: u32) -> Vec<Bang> {
        bangs::matching(text, limit as usize)
            .into_iter()
            .map(|b| Bang { trigger: b.trigger.to_owned(), site: b.site.to_owned() })
            .collect()
    }

    /// Visited pages that match the typed text, best first. Then bookmarks that are not among them.
    pub fn suggest(&self, text: &str, limit: u32) -> Vec<Page> {
        let (limit, now) = (limit as usize, now());
        let mut pages = self.history().suggest(text, limit, now);
        let visited = pages.len();
        if visited < limit {
            let mut marks = History::default();
            for b in self.marks().iter().filter(|b| !pages.iter().any(|p| p.url == b.url)) {
                marks.record(&b.url, &b.title, b.added);
            }
            pages.extend(marks.suggest(text, limit - visited, now));
        }
        let marks = self.marks();
        let page = |(i, p): (usize, history::Page)| Page {
            is_bookmark: marks.iter().any(|b| b.url == p.url),
            last_visit: if i < visited { p.last_visit } else { 0 },
            url: p.url,
            title: p.title,
        };
        pages.into_iter().enumerate().map(page).collect()
    }

    /// The site or page whose address begins with the typed text, from the history and then the bookmarks.
    pub fn complete(&self, text: &str) -> Option<Completion> {
        let now = now();
        let visited = self.history().complete(text, now);
        let (text, page) = visited.or_else(|| {
            let mut marks = History::default();
            for b in self.marks().iter() {
                // A bookmark says as much as a second visit.
                let page = history::Page { url: b.url.clone(), title: b.title.clone(), visits: 2, last_visit: b.added };
                marks.add(page);
            }
            marks.complete(text, now)
        })?;
        Some(Completion { text, url: page.url, title: page.title })
    }

    pub fn record_visit(&self, url: &str, title: &str) {
        let now = now();
        self.history().record(url, title, now);
        let (url, title) = (url.to_owned(), title.to_owned());
        self.write(move |store, profile| store.visit(profile, &url, &title, now));
    }

    /// Visited pages that contain every word of the text, the last one first. All of them for blank text.
    pub fn recent_pages(&self, text: &str, limit: u32) -> Vec<KeptPage> {
        self.history()
            .recent(text, limit as usize)
            .into_iter()
            .map(|p| KeptPage { url: p.url, title: p.title, time: p.last_visit, folder: String::new() })
            .collect()
    }

    pub fn forget_page(&self, url: &str) {
        self.history().forget(|p| p.url == url);
        let url = url.to_owned();
        self.write(move |store, profile| store.forget_page(profile, &url));
    }

    /// Forgets every page that was last visited at this time or later. Seconds since 1970.
    pub fn forget_pages_since(&self, start: i64) {
        self.history().forget(|p| p.last_visit >= start);
        self.write(move |store, profile| store.forget_pages(profile, start, i64::MAX).map(drop));
    }

    /// The sites that are visited the most, for the new tab page.
    pub fn top_sites(&self, limit: u32) -> Vec<Site> {
        let sites = self.history().top_sites(limit as usize, now(), &engine());
        sites.into_iter().map(|s| Site { host: s.host, url: s.url }).collect()
    }

    /// Leaves it out of the top sites until its history is deleted.
    pub fn hide_site(&self, host: &str) {
        self.history().hide(host.to_owned());
        let host = host.to_owned();
        self.write(move |store, profile| store.hide_site(profile, &host));
    }

    /// Changes with the history and the hidden sites.
    pub fn history_version(&self) -> u64 {
        self.history().version()
    }

    /// Until the stored history is there. Not for the main thread.
    pub fn wait_for_history(&self) {
        if let Some((disk, _)) = &self.kept {
            disk.flush();
        }
    }

    /// The oldest first. A page can be in several folders.
    pub fn bookmarks(&self) -> Vec<KeptPage> {
        self.marks().iter().map(Into::into).collect()
    }

    pub fn is_bookmarked(&self, url: &str) -> bool {
        self.marks().iter().any(|b| b.url == url)
    }

    /// Adds a bookmark that is in no folder.
    pub fn save_bookmark(&self, url: &str, title: &str) {
        // Several can come in the same second, and stay in their order.
        let added = self.marks().last().map_or(0, |b| b.added + 1).max(now());
        self.keep(Bookmark { url: url.to_owned(), title: title.to_owned(), added, folder: String::new() });
    }

    /// Gives the bookmark in this folder another title, or puts it in another folder.
    pub fn change_bookmark(&self, page: KeptPage, title: &str, folder: &str) {
        if folder != page.folder {
            self.forget_bookmark(&page.url, Some(page.folder));
        }
        self.keep(Bookmark { url: page.url, title: title.to_owned(), added: page.time, folder: folder.to_owned() });
    }

    /// Only the one in this folder, or every one of this page.
    pub fn forget_bookmark(&self, url: &str, folder: Option<String>) {
        self.marks().retain(|b| b.url != url || folder.as_ref().is_some_and(|f| *f != b.folder));
        let url = url.to_owned();
        self.write(move |store, profile| store.forget_bookmark(profile, &url, folder.as_deref()));
    }

    /// Where these words are searched for, even if they look like an address or have a bang.
    pub fn search_url(&self, text: &str) -> String {
        engine().results_url(text)
    }

    /// Nothing if the search engine has no suggestions.
    pub fn search_suggestions_url(&self, text: &str) -> Option<String> {
        engine().suggestions_url(text)
    }

    pub fn parse_search_suggestions(&self, reply: &[u8]) -> Vec<String> {
        search::parse_suggestions(reply)
    }

    /// The one tab to put to sleep next, if any. `memory` is what the computer has, in megabytes.
    pub fn tab_to_sleep(&self, tabs: Vec<TabUse>, pressure: Pressure, memory: u64) -> Option<u64> {
        let tabs: Vec<_> = tabs
            .into_iter()
            .map(|t| sleep::TabUse { id: t.id, idle: t.idle_seconds, megabytes: t.megabytes, protected: t.protected })
            .collect();
        let pressure = match pressure {
            Pressure::Normal => sleep::Pressure::Normal,
            Pressure::Warning => sleep::Pressure::Warning,
            Pressure::Critical => sleep::Pressure::Critical,
        };
        sleep::next(&tabs, pressure, memory, sleep::Rules::default())
    }
}

impl Core {
    fn stored(disk: Arc<Disk>, profile: i64, bookmarks: Vec<Bookmark>) -> Self {
        let history = Arc::<Mutex<History>>::default();
        let filling = Arc::clone(&history);
        // Visits from now on are written after this has read the file, so none is counted twice.
        disk.run(move |store| {
            let mut stored = History::default();
            store.pages(profile)?.into_iter().for_each(|page| stored.add(page));
            store.hidden_sites(profile)?.into_iter().for_each(|host| stored.hide(host));
            let mut history = filling.lock().unwrap_or_else(PoisonError::into_inner);
            history.hidden().for_each(|host| stored.hide(host.clone()));
            std::mem::take(&mut *history).into_pages().for_each(|page| stored.add(page));
            *history = stored;
            Ok(())
        });
        Self { history, bookmarks: Mutex::new(bookmarks), kept: Some((disk, profile)) }
    }

    /// What other devices have changed, and is on disk already. What was changed here in this moment stays.
    fn take(&self, marks: &[(Option<Bookmark>, Option<Bookmark>)], pages: &[(String, Option<history::Page>)]) {
        // A little at a time, so that nobody waits who is typing an address.
        let (gone, here): (Vec<_>, Vec<_>) = pages.iter().cloned().partition(|(_, page)| page.is_none());
        for part in here.chunks(1000) {
            self.history().take(part.to_vec());
        }
        if !gone.is_empty() {
            self.history().take(gone);
        }
        let mut all = self.marks();
        for (before, after) in marks {
            let Some(name) = before.as_ref().or(after.as_ref()) else { continue };
            let place = all.iter().position(|b| (&b.url, &b.folder) == (&name.url, &name.folder));
            if place.map(|i| &all[i]) != before.as_ref() {
                continue;
            }
            place.map(|i| all.remove(i));
            all.extend(after.clone());
        }
        in_order(&mut all);
    }

    /// Does it on disk, for this profile, in the background.
    fn write(&self, job: impl FnOnce(&mut Store, i64) -> Result<(), StoreError> + Send + 'static) {
        if let Some((disk, profile)) = &self.kept {
            let profile = *profile;
            disk.run(move |store| job(store, profile));
        }
    }

    /// Puts it among the bookmarks, or gives the one in the same folder its title.
    fn keep(&self, mut new: Bookmark) {
        let mut marks = self.marks();
        if let Some(old) = marks.iter_mut().find(|b| b.url == new.url && b.folder == new.folder) {
            new.added = old.added;
            *old = new.clone();
        } else {
            marks.push(new.clone());
            in_order(&mut marks);
        }
        drop(marks);
        self.write(move |store, profile| store.save_bookmark(profile, &new));
    }

    fn marks(&self) -> MutexGuard<'_, Vec<Bookmark>> {
        self.bookmarks.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn history(&self) -> MutexGuard<'_, History> {
        self.history.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64)
}

/// The same order as after a restart.
fn in_order(marks: &mut [Bookmark]) {
    marks.sort_by(|a, b| (a.added, &a.url, &a.folder).cmp(&(b.added, &b.url, &b.folder)));
}

#[cfg(test)]
mod tests {
    use super::*;

    #[track_caller]
    fn leads(text: &str, url: &str, is_search: bool, words: &str, site: Option<&str>) {
        let to = Core::new().resolve(text).unwrap();
        assert_eq!(
            (to.url.as_str(), to.is_search, to.words.as_str(), to.site.as_deref()),
            (url, is_search, words, site)
        );
    }

    #[test]
    fn each_kind_of_destination_is_told_apart() {
        leads("rossi.nz", "https://rossi.nz/", false, "", None);
        leads(" red kite ", "https://duckduckgo.com/?q=red+kite", true, "red kite", None);
        leads("!w kite", "https://wikipedia.org/w/index.php?search=kite", true, "kite", Some("Wikipedia"));
        leads("!w", "https://wikipedia.org/", false, "", Some("Wikipedia"));
        assert!(Core::new().resolve(" ").is_none());
    }

    #[test]
    fn bookmarks_are_suggested_after_visited_pages() {
        let core = Core::new();
        core.save_bookmark("https://a.nz/kite", "Kites");
        core.save_bookmark("https://b.nz/kite", "More kites");
        core.record_visit("https://b.nz/kite", "More kites");
        let found: Vec<_> = core.suggest("kite", 5).into_iter().map(|p| p.url).collect();
        assert_eq!(found, ["https://b.nz/kite", "https://a.nz/kite"]);
        assert_eq!(core.complete("a.n").map(|c| (c.text, c.url)), Some(("a.nz".into(), "https://a.nz/".into())));
        core.save_bookmark("https://a.nz/kite", "Renamed");
        core.forget_bookmark("https://b.nz/kite", None);
        assert_eq!((core.bookmarks().len(), core.bookmarks()[0].title.as_str()), (1, "Renamed"));
        core.forget_pages_since(0);
        assert!(core.recent_pages("", 5).is_empty() && core.is_bookmarked("https://a.nz/kite"));
    }

    #[test]
    fn bangs_are_listed_while_typing() {
        let bangs = Core::new().matching_bangs("red kite !wi", 3);
        assert_eq!((bangs.len(), bangs[0].trigger.as_str(), bangs[0].site.as_str()), (3, "wi", "Wikipedia"));
    }
}
