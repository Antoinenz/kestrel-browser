//! What the apps can call. Calls are coarse and carry plain data; all decisions stay in `browser-core`.

use browser_core::{history::History, omnibox, search, sleep};
use std::{
    sync::{Mutex, MutexGuard, PoisonError},
    time::{SystemTime, UNIX_EPOCH},
};

uniffi::setup_scaffolding!();

#[derive(uniffi::Record)]
pub struct Destination {
    pub url: String,
    pub is_search: bool,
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

#[derive(uniffi::Object, Default)]
pub struct Core {
    history: Mutex<History>,
}

#[uniffi::export]
impl Core {
    #[uniffi::constructor]
    pub fn new() -> Self {
        Self::default()
    }

    /// Where the typed text leads, or nothing for blank text.
    pub fn resolve(&self, text: &str) -> Option<Destination> {
        let to = omnibox::resolve(text)?;
        Some(Destination { url: to.url(), is_search: matches!(to, omnibox::Destination::Search(_)) })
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
        self.history().record(url, title, now());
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
    fn history(&self) -> MutexGuard<'_, History> {
        self.history.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64)
}
