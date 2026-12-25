//! What the apps can call. Calls are coarse and carry plain data; all decisions stay in `browser-core`.

mod storage;

use browser_core::{bangs, disk::Disk, history::History, omnibox, search, sleep};
use std::{
    sync::{Arc, Mutex, MutexGuard, PoisonError},
    time::{SystemTime, UNIX_EPOCH},
};

uniffi::setup_scaffolding!();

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

/// The address bar and history of one profile.
#[derive(uniffi::Object, Default)]
pub struct Core {
    history: Arc<Mutex<History>>,
    /// Where visits are kept, and for which profile. Private windows have none.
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
        let url = to.url();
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

    /// Visited pages that match the typed text, best first.
    pub fn suggest(&self, text: &str, limit: u32) -> Vec<Page> {
        self.history()
            .suggest(text, limit as usize, now())
            .into_iter()
            .map(|p| Page { url: p.url, title: p.title })
            .collect()
    }

    pub fn record_visit(&self, url: &str, title: &str) {
        let now = now();
        self.history().record(url, title, now);
        if let Some((disk, profile)) = &self.kept {
            let (profile, url, title) = (*profile, url.to_owned(), title.to_owned());
            disk.run(move |store| store.visit(profile, &url, &title, now));
        }
    }

    pub fn search_suggestions_url(&self, text: &str) -> String {
        search::suggestions_url(text)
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
    fn stored(disk: Arc<Disk>, profile: i64) -> Self {
        let history = Arc::<Mutex<History>>::default();
        let filling = Arc::clone(&history);
        // Visits from now on are written after this has read the file, so none is counted twice.
        disk.run(move |store| {
            let mut stored = History::default();
            store.pages(profile)?.into_iter().for_each(|page| stored.add(page));
            let mut history = filling.lock().unwrap_or_else(PoisonError::into_inner);
            std::mem::take(&mut *history).into_pages().for_each(|page| stored.add(page));
            *history = stored;
            Ok(())
        });
        Self { history, kept: Some((disk, profile)) }
    }

    fn history(&self) -> MutexGuard<'_, History> {
        self.history.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64)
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
    fn bangs_are_listed_while_typing() {
        let bangs = Core::new().matching_bangs("red kite !wi", 3);
        assert_eq!((bangs.len(), bangs[0].trigger.as_str(), bangs[0].site.as_str()), (3, "wi", "Wikipedia"));
    }
}
