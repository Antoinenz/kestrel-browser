//! Visited pages and how they rank against typed text. All in memory, filled from the store at start.

use crate::{search::Engine, text::fold};
use memchr::memmem::Finder;
use std::collections::{HashMap, HashSet};

#[derive(Debug, Clone, PartialEq)]
pub struct Page {
    pub url: String,
    pub title: String,
    pub visits: u32,
    /// Seconds since 1970.
    pub last_visit: i64,
}

/// Everything at one host, for the new tab page.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Site {
    /// Without `www.`, and with the port if it has one.
    pub host: String,
    /// Its front page.
    pub url: String,
}

struct Entry {
    page: Page,
    /// Folded address without scheme or `www.`, which is what people type.
    address: String,
    /// Folded title.
    title: String,
    /// How much the number of visits counts. Kept here because searching reads it for every match.
    weight: f64,
}

#[derive(Default)]
pub struct History {
    entries: Vec<Entry>,
    by_url: HashMap<String, usize>,
    /// Hosts that the new tab page leaves out.
    hidden: HashSet<String>,
    version: u64,
}

const DAY: f64 = 86_400.0;

impl History {
    pub fn record(&mut self, url: &str, title: &str, now: i64) {
        self.version += 1;
        if let Some(&i) = self.by_url.get(url) {
            let entry = &mut self.entries[i];
            entry.page.visits += 1;
            entry.weight = weight(entry.page.visits);
            entry.page.last_visit = now;
            if !title.is_empty() {
                entry.page.title = title.to_owned();
                entry.title = fold(title);
            }
            return;
        }
        self.add(Page { url: url.to_owned(), title: title.to_owned(), visits: 1, last_visit: now });
    }

    /// Adds what was stored to what has been visited since.
    pub fn add(&mut self, page: Page) {
        self.version += 1;
        if let Some(&i) = self.by_url.get(&page.url) {
            let entry = &mut self.entries[i];
            entry.page.visits += page.visits;
            entry.weight = weight(entry.page.visits);
            let newer = page.last_visit >= entry.page.last_visit;
            entry.page.last_visit = entry.page.last_visit.max(page.last_visit);
            if entry.page.title.is_empty() || (newer && !page.title.is_empty()) {
                entry.title = fold(&page.title);
                entry.page.title = page.title;
            }
            return;
        }
        self.by_url.insert(page.url.clone(), self.entries.len());
        self.entries.push(Entry {
            address: typed_form(&page.url),
            title: fold(&page.title),
            weight: weight(page.visits),
            page,
        });
    }

    /// Pages that contain every word of the text, the last visited first. All of them for blank text.
    pub fn recent(&self, text: &str, limit: usize) -> Vec<Page> {
        let text = typed_form(text.trim());
        let words: Vec<Finder> = text.split_whitespace().map(|w| Finder::new(w.as_bytes())).collect();
        let mut found: Vec<&Page> =
            self.entries.iter().filter(|e| match_quality(e, &words).is_some()).map(|e| &e.page).collect();
        let order = |a: &&Page, b: &&Page| b.last_visit.cmp(&a.last_visit).then_with(|| a.url.cmp(&b.url));
        if found.len() > limit && limit > 0 {
            found.select_nth_unstable_by(limit - 1, order);
        }
        found.truncate(limit);
        found.sort_unstable_by(order);
        found.into_iter().cloned().collect()
    }

    /// Adds a page from another browser. Doing it again changes nothing. True if the page was not known.
    pub fn import(&mut self, page: Page) -> bool {
        let Some(&i) = self.by_url.get(&page.url) else {
            self.add(page);
            return true;
        };
        self.version += 1;
        let entry = &mut self.entries[i];
        entry.page.visits = entry.page.visits.max(page.visits);
        entry.weight = weight(entry.page.visits);
        entry.page.last_visit = entry.page.last_visit.max(page.last_visit);
        if entry.page.title.is_empty() {
            entry.title = fold(&page.title);
            entry.page.title = page.title;
        }
        false
    }

    /// Takes over what other devices know about pages. Nothing stands for one that was deleted.
    pub fn take(&mut self, pages: Vec<(String, Option<Page>)>) {
        self.version += 1;
        let mut gone = HashSet::new();
        for (url, page) in pages {
            match (page, self.by_url.get(&url)) {
                (Some(page), Some(&i)) => {
                    let entry = &mut self.entries[i];
                    entry.page.visits = entry.page.visits.max(page.visits);
                    entry.weight = weight(entry.page.visits);
                    entry.page.last_visit = entry.page.last_visit.max(page.last_visit);
                    entry.title = fold(&page.title);
                    entry.page.title = page.title;
                }
                (Some(page), None) => self.add(page),
                (None, _) => {
                    gone.insert(url);
                }
            }
        }
        if !gone.is_empty() {
            self.forget(|p| gone.contains(&p.url));
        }
    }

    /// The site whose address begins with the typed text, or the page once there is something after the slash. With it
    /// comes the whole text, which starts with what was typed. A site visited only once does not get in the way of a search.
    pub fn complete(&self, text: &str, now: i64) -> Option<(String, Page)> {
        let typed = typed_form(text);
        if typed.is_empty() || !typed.is_ascii() || typed.contains(char::is_whitespace) {
            return None;
        }
        let whole = |rest: &str| format!("{text}{rest}");
        let found = self.entries.iter().filter(|e| e.address.starts_with(&typed));
        let score = |e: &Entry| e.weight * recency(&e.page, now);
        if let Some((_, path)) = typed.split_once('/') {
            if path.is_empty() {
                return None;
            }
            let best = found.max_by(|a, b| score(a).total_cmp(&score(b)))?;
            // From the address itself, because upper and lower case matter after the host.
            let rest = best.page.url.get(best.page.url.len().checked_sub(best.address.len())? + typed.len()..)?;
            return Some((whole(rest), best.page.clone()));
        }
        let mut hosts: HashMap<&str, (f64, u32, &Entry)> = HashMap::new();
        for e in found {
            let host = &e.address[..e.address.find(['/', '?', '#']).unwrap_or(e.address.len())];
            let (sum, visits, best) = hosts.entry(host).or_insert((0.0, 0, e));
            (*sum, *visits) = (*sum + score(e), *visits + e.page.visits);
            // The start page says best what the site is called.
            let is_start = |e: &Entry| e.address.trim_end_matches('/') == host;
            if (is_start(e), e.page.last_visit) > (is_start(best), best.page.last_visit) {
                *best = e;
            }
        }
        let (host, (_, visits, best)) =
            hosts.into_iter().filter(|h| h.1.1 > 1).max_by(|a, b| a.1.0.total_cmp(&b.1.0).then(b.0.cmp(a.0)))?;
        let is_start = best.address.trim_end_matches('/') == host;
        let start = best.page.url.len().checked_sub(best.address.len())? + host.len();
        let page = Page {
            url: format!("{}/", best.page.url.get(..start)?),
            title: if is_start { best.page.title.clone() } else { String::new() },
            visits,
            last_visit: best.page.last_visit,
        };
        Some((whole(&host[typed.len()..]), page))
    }

    pub fn forget(&mut self, is_gone: impl Fn(&Page) -> bool) {
        self.version += 1;
        self.entries.retain(|e| !is_gone(&e.page));
        self.by_url = self.entries.iter().enumerate().map(|(i, e)| (e.page.url.clone(), i)).collect();
        // A hidden host says that someone was there, so it goes with its last page.
        if !self.hidden.is_empty() {
            let left = self.entries.iter().filter_map(|e| front(&e.page.url).map(|(_, host)| host));
            self.hidden = left.filter(|h| self.hidden.contains(*h)).map(str::to_owned).collect();
        }
    }

    /// Changes whenever anything here does.
    pub fn version(&self) -> u64 {
        self.version
    }

    pub fn hide(&mut self, host: String) {
        self.version += 1;
        self.hidden.insert(host);
    }

    pub fn hidden(&self) -> impl Iterator<Item = &String> {
        self.hidden.iter()
    }

    /// The hosts that are visited the most, where a visit counts for less the longer ago it was. Pages with search
    /// results count for nothing, or the search engine would always be the first.
    pub fn top_sites(&self, limit: usize, now: i64, engine: &Engine) -> Vec<Site> {
        struct Sum<'a> {
            total: f64,
            /// Of the page that counts the most. Its address is one that works, with or without `www.`.
            most: f64,
            url: &'a str,
        }
        let results = engine.results_pages();
        let mut sums: HashMap<&str, Sum> = HashMap::new();
        for Entry { page, .. } in &self.entries {
            let Some((url, host)) = front(&page.url).filter(|_| !results.contain(&page.url)) else { continue };
            let worth = f64::from(page.visits) * recency(page, now);
            let sum = sums.entry(host).or_insert(Sum { total: 0.0, most: 0.0, url });
            sum.total += worth;
            if worth > sum.most {
                (sum.most, sum.url) = (worth, url);
            }
        }
        let mut best: Vec<_> = sums.into_iter().filter(|(host, _)| !self.hidden.contains(*host)).collect();
        best.sort_unstable_by(|a, b| b.1.total.total_cmp(&a.1.total).then(a.0.cmp(b.0)));
        best.truncate(limit);
        best.into_iter().map(|(host, sum)| Site { host: host.to_owned(), url: format!("{}/", sum.url) }).collect()
    }

    pub fn into_pages(self) -> impl Iterator<Item = Page> {
        self.entries.into_iter().map(|e| e.page)
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    /// The best pages for the typed text. Every word has to match somewhere.
    pub fn suggest(&self, text: &str, limit: usize, now: i64) -> Vec<Page> {
        let text = typed_form(text.trim());
        let words: Vec<Finder> = text.split_whitespace().map(|w| Finder::new(w.as_bytes())).collect();
        if words.is_empty() || limit == 0 {
            return Vec::new();
        }
        let mut best: Vec<(f64, usize)> = self
            .entries
            .iter()
            .enumerate()
            .filter_map(|(i, e)| Some((match_quality(e, &words)? * e.weight * recency(&e.page, now), i)))
            .collect();
        let order = |a: &(f64, usize), b: &(f64, usize)| b.0.total_cmp(&a.0).then(a.1.cmp(&b.1));
        if best.len() > limit {
            best.select_nth_unstable_by(limit - 1, order);
            best.truncate(limit);
        }
        best.sort_unstable_by(order);
        best.into_iter().map(|(_, i)| self.entries[i].page.clone()).collect()
    }
}

/// The address of a web page up to its path, and the host in it without `www.`.
fn front(url: &str) -> Option<(&str, &str)> {
    let rest = url.strip_prefix("https://").or_else(|| url.strip_prefix("http://"))?;
    let host = &rest[..rest.find(['/', '?', '#']).unwrap_or(rest.len())];
    // Never one with a password in it.
    if host.is_empty() || host.contains('@') {
        return None;
    }
    let end = url.len() - rest.len() + host.len();
    Some((&url[..end], host.strip_prefix("www.").unwrap_or(host)))
}

fn typed_form(url: &str) -> String {
    let lower = fold(url);
    let rest = lower.strip_prefix("https://").or_else(|| lower.strip_prefix("http://")).unwrap_or(&lower);
    rest.strip_prefix("www.").unwrap_or(rest).to_owned()
}

/// The start of the address counts most, then the start of a word, then anywhere.
fn match_quality(entry: &Entry, words: &[Finder]) -> Option<f64> {
    let mut quality = 1.0;
    for word in words {
        quality *= if entry.address.as_bytes().starts_with(word.needle()) {
            20.0
        } else {
            match (best_match(&entry.address, word), best_match(&entry.title, word)) {
                (None, None) => return None,
                (Some(true), _) | (_, Some(true)) => 5.0,
                _ => 1.0,
            }
        };
    }
    Some(quality)
}

/// Whether the word is in the text, and if so whether it ever starts a word there.
fn best_match(text: &str, word: &Finder) -> Option<bool> {
    let mut found = None;
    for i in word.find_iter(text.as_bytes()) {
        // Both sides are valid UTF-8, so a match always begins at a character.
        if text[..i].chars().next_back().is_none_or(|c| !c.is_alphanumeric()) {
            return Some(true);
        }
        found = Some(false);
    }
    found
}

fn weight(visits: u32) -> f64 {
    (1.0 + f64::from(visits)).ln()
}

/// A visit is worth half as much after 30 days.
fn recency(page: &Page, now: i64) -> f64 {
    let days = (now - page.last_visit).max(0) as f64 / DAY;
    (-days / 30.0).exp2().max(0.01)
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: i64 = 1_800_000_000;

    #[test]
    fn stored_pages_join_those_visited_since() {
        let page = |url: &str, title: &str, visits, last_visit| Page {
            url: url.into(),
            title: title.into(),
            visits,
            last_visit,
        };
        let mut h = History::default();
        h.record("https://a.nz/", "", 50);
        h.add(page("https://a.nz/", "Kite", 3, 40));
        h.add(page("https://b.nz/", "Hawk", 1, 10));
        h.add(page("https://b.nz/", "Harrier", 1, 20));
        h.add(page("https://b.nz/", "Old", 1, 5));
        assert_eq!(h.suggest("b.nz", 5, 60), [page("https://b.nz/", "Harrier", 3, 20)]);
        assert_eq!(h.suggest("kite", 5, 60), [page("https://a.nz/", "Kite", 4, 50)]);
        assert_eq!(h.into_pages().count(), 2);
    }

    #[test]
    fn importing_twice_changes_nothing() {
        let page = |title: &str, visits, last_visit| Page {
            url: "https://a.nz/".into(),
            title: title.into(),
            visits,
            last_visit,
        };
        let mut h = History::default();
        h.record("https://a.nz/", "", 50);
        assert!(!h.import(page("Kite", 3, 40)) && !h.import(page("Kite", 3, 40)));
        assert_eq!(h.recent("", 5), [page("Kite", 3, 50)]);
        assert!(h.import(Page { url: "https://b.nz/".into(), ..page("Hawk", 1, 10) }));
        assert_eq!(h.recent("hawk", 5).len(), 1);
    }

    fn history(pages: &[(&str, &str, u32, i64)]) -> History {
        let mut h = History::default();
        for &(url, title, visits, days_ago) in pages {
            for _ in 0..visits {
                h.record(url, title, NOW - days_ago * DAY as i64);
            }
        }
        h
    }

    fn urls(h: &History, text: &str) -> Vec<String> {
        h.suggest(text, 5, NOW).into_iter().map(|p| p.url).collect()
    }

    #[test]
    fn the_start_of_the_address_wins() {
        let h = history(&[
            ("https://example.com/github", "About GitHub", 3, 0),
            ("https://www.github.com/", "GitHub", 1, 0),
        ]);
        assert_eq!(urls(&h, "git")[0], "https://www.github.com/");
        assert_eq!(urls(&h, "https://git")[0], "https://www.github.com/");
    }

    #[test]
    fn frequent_and_recent_pages_come_first() {
        let h = history(&[
            ("https://news.example/old", "News", 10, 300),
            ("https://news.example/rare", "News", 1, 1),
            ("https://news.example/daily", "News", 10, 1),
        ]);
        assert_eq!(
            urls(&h, "news"),
            ["https://news.example/daily", "https://news.example/rare", "https://news.example/old"]
        );
    }

    #[test]
    fn the_start_of_a_site_is_completed() {
        let h = history(&[
            ("https://www.youtube.com/", "YouTube", 2, 1),
            ("https://www.youtube.com/watch?v=aB", "Fog", 5, 0),
            ("https://yours.example/once", "Once", 1, 0),
            ("http://127.0.0.1:8080/a", "Here", 2, 0),
        ]);
        let complete = |text| h.complete(text, NOW).map(|(whole, page)| (whole, page.url, page.title));
        let site = |whole: &str, url: &str, title: &str| Some((whole.into(), url.into(), title.into()));
        assert_eq!(complete("you"), site("youtube.com", "https://www.youtube.com/", "YouTube"));
        assert_eq!(complete("You"), site("Youtube.com", "https://www.youtube.com/", "YouTube"));
        assert_eq!(complete("www.y"), site("www.youtube.com", "https://www.youtube.com/", "YouTube"));
        assert_eq!(complete("youtube.com"), site("youtube.com", "https://www.youtube.com/", "YouTube"));
        assert_eq!(
            complete("youtube.com/w"),
            site("youtube.com/watch?v=aB", "https://www.youtube.com/watch?v=aB", "Fog")
        );
        assert_eq!(complete("127"), site("127.0.0.1:8080", "http://127.0.0.1:8080/", ""));
        for text in ["", "yours", "youtube.com/", "you tube", "tube", "é"] {
            assert_eq!(complete(text), None, "{text}");
        }
    }

    #[test]
    fn every_word_has_to_match() {
        let h = history(&[("https://a.example/", "Red kite", 1, 0), ("https://b.example/", "Red fox", 1, 0)]);
        assert_eq!(urls(&h, "KITE red"), ["https://a.example/"]);
        assert!(urls(&h, "blue").is_empty());
        assert!(urls(&h, " ").is_empty());
    }

    #[test]
    fn a_second_visit_updates_the_page() {
        let mut h = history(&[("https://a.example/", "Old", 1, 5)]);
        h.record("https://a.example/", "New", NOW);
        assert_eq!(h.len(), 1);
        assert_eq!(
            h.suggest("new", 5, NOW),
            [Page { url: "https://a.example/".into(), title: "New".into(), visits: 2, last_visit: NOW }]
        );
    }

    #[test]
    fn the_last_visited_come_first_in_the_list() {
        let h = history(&[
            ("https://a.nz/", "Red", 9, 3),
            ("https://b.nz/", "Red kite", 1, 1),
            ("https://c.nz/", "Blue", 1, 2),
        ]);
        let list = |text, limit| h.recent(text, limit).into_iter().map(|p| p.title).collect::<Vec<_>>();
        assert_eq!(list("", 10), ["Red kite", "Blue", "Red"]);
        assert_eq!(list("", 2), ["Red kite", "Blue"]);
        assert_eq!(list("red", 10), ["Red kite", "Red"]);
        assert!(list("", 0).is_empty());
    }

    #[test]
    fn forgotten_pages_are_gone_and_can_come_back() {
        let mut h = history(&[("https://a.nz/", "A", 9, 3), ("https://b.nz/", "B", 1, 1)]);
        h.forget(|p| p.url == "https://a.nz/");
        assert_eq!((h.len(), urls(&h, "a.nz").len(), urls(&h, "b.nz").len()), (1, 0, 1));
        h.record("https://b.nz/", "", NOW);
        h.record("https://a.nz/", "A", NOW);
        assert_eq!((h.len(), h.recent("a.nz", 1)[0].visits), (2, 1));
    }

    fn sites(h: &History) -> Vec<String> {
        h.top_sites(3, NOW, &Engine::default()).into_iter().map(|s| format!("{} {}", s.host, s.url)).collect()
    }

    #[test]
    fn sites_are_ranked_by_all_their_pages() {
        let h = history(&[
            ("https://www.a.nz/one", "", 3, 0),
            ("http://a.nz/two?x=https://b.nz/", "", 2, 0),
            ("https://b.nz/", "", 4, 0),
            ("https://old.nz/", "", 9, 90),
            ("http://localhost:5173/x", "", 1, 0),
            ("https://duckduckgo.com/?q=kite&ia=web", "", 50, 0),
            ("https://me:secret@c.nz/", "", 50, 0),
            ("file:///Users/me/a.html", "", 50, 0),
        ]);
        assert_eq!(sites(&h), ["a.nz https://www.a.nz/", "b.nz https://b.nz/", "old.nz https://old.nz/"]);
        assert_eq!(h.top_sites(9, NOW, &Engine::default()).len(), 4);
        assert_eq!(
            h.top_sites(9, NOW, &Engine::default())[3],
            Site { host: "localhost:5173".into(), url: "http://localhost:5173/".into() }
        );
        assert!(
            h.top_sites(0, NOW, &Engine::default()).is_empty()
                && History::default().top_sites(9, NOW, &Engine::default()).is_empty()
        );
    }

    #[test]
    fn a_hidden_site_stays_away_until_its_history_is_deleted() {
        let mut h =
            history(&[("https://a.nz/1", "", 3, 5), ("https://www.a.nz/2", "", 1, 0), ("https://b.nz/", "", 1, 0)]);
        h.hide("a.nz".into());
        h.record("https://a.nz/1", "", NOW);
        assert_eq!(sites(&h), ["b.nz https://b.nz/"]);
        h.forget(|p| p.url == "https://a.nz/1");
        assert_eq!((sites(&h).len(), h.hidden().count()), (1, 1));
        h.forget(|p| p.url == "https://www.a.nz/2");
        assert_eq!(h.hidden().count(), 0);
        h.record("https://a.nz/1", "", NOW);
        assert_eq!(sites(&h).len(), 2);
    }

    #[test]
    fn every_change_can_be_noticed() {
        let mut h = History::default();
        let page = Page { url: "https://a.nz/".into(), title: String::new(), visits: 1, last_visit: 1 };
        let mut seen = vec![h.version()];
        h.record("https://a.nz/", "", 1);
        seen.push(h.version());
        h.import(page.clone());
        seen.push(h.version());
        h.import(Page { url: "https://b.nz/".into(), ..page });
        seen.push(h.version());
        h.hide("a.nz".into());
        seen.push(h.version());
        h.forget(|_| true);
        seen.push(h.version());
        assert!(seen.is_sorted_by(|a, b| a < b), "{seen:?}");
    }

    #[test]
    fn letters_longer_than_a_byte_are_safe() {
        let h = history(&[("https://a.example/", "Māori café", 1, 0)]);
        assert_eq!(urls(&h, "ori").len(), 1);
        assert_eq!(urls(&h, "CAFÉ").len(), 1);
        assert_eq!(urls(&h, "maori cafe").len(), 1);
    }
}
