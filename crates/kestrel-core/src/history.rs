//! Visited pages and how they rank against typed text. In memory for now; storage comes later.

use std::collections::HashMap;

#[derive(Debug, Clone, PartialEq)]
pub struct Page {
    pub url: String,
    pub title: String,
    pub visits: u32,
    /// Seconds since 1970.
    pub last_visit: i64,
}

struct Entry {
    page: Page,
    /// Lowercase address without scheme or `www.`, which is what people type.
    address: String,
    title: String,
}

#[derive(Default)]
pub struct History {
    entries: Vec<Entry>,
    by_url: HashMap<String, usize>,
}

const DAY: f64 = 86_400.0;

impl History {
    pub fn record(&mut self, url: &str, title: &str, now: i64) {
        if let Some(&i) = self.by_url.get(url) {
            let entry = &mut self.entries[i];
            entry.page.visits += 1;
            entry.page.last_visit = now;
            if !title.is_empty() {
                entry.page.title = title.to_owned();
                entry.title = title.to_lowercase();
            }
            return;
        }
        self.by_url.insert(url.to_owned(), self.entries.len());
        self.entries.push(Entry {
            address: typed_form(url),
            title: title.to_lowercase(),
            page: Page { url: url.to_owned(), title: title.to_owned(), visits: 1, last_visit: now },
        });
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
        let words: Vec<&str> = text.split_whitespace().collect();
        if words.is_empty() || limit == 0 {
            return Vec::new();
        }
        let mut best: Vec<(f64, usize)> = self
            .entries
            .iter()
            .enumerate()
            .filter_map(|(i, e)| Some((match_quality(e, &words)? * frecency(&e.page, now), i)))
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

fn typed_form(url: &str) -> String {
    let lower = url.to_lowercase();
    let rest = lower.strip_prefix("https://").or_else(|| lower.strip_prefix("http://")).unwrap_or(&lower);
    rest.strip_prefix("www.").unwrap_or(rest).to_owned()
}

/// The start of the address counts most, then the start of a word, then anywhere.
fn match_quality(entry: &Entry, words: &[&str]) -> Option<f64> {
    let mut quality = 1.0;
    for word in words {
        quality *= if entry.address.starts_with(word) {
            20.0
        } else if starts_a_word(&entry.address, word) || starts_a_word(&entry.title, word) {
            5.0
        } else if entry.address.contains(word) || entry.title.contains(word) {
            1.0
        } else {
            return None;
        };
    }
    Some(quality)
}

fn starts_a_word(text: &str, word: &str) -> bool {
    text.match_indices(word).any(|(i, _)| text[..i].chars().next_back().is_none_or(|c| !c.is_alphanumeric()))
}

/// Often and recently visited pages first: a visit is worth half as much after 30 days.
fn frecency(page: &Page, now: i64) -> f64 {
    let days = (now - page.last_visit).max(0) as f64 / DAY;
    (1.0 + f64::from(page.visits)).ln() * 0.5_f64.powf(days / 30.0).max(0.01)
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: i64 = 1_800_000_000;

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
    fn letters_longer_than_a_byte_are_safe() {
        let h = history(&[("https://a.example/", "Māori café", 1, 0)]);
        assert_eq!(urls(&h, "ori").len(), 1);
        assert_eq!(urls(&h, "CAFÉ").len(), 1);
    }
}
