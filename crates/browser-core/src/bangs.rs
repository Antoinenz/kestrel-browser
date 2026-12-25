//! Bangs, resolved on the device: `!w kestrel` goes straight to Wikipedia.
//!
//! `bangs.tsv` has one trigger per line, sorted, so finding one is a binary search over the text
//! and nothing has to be read at start. After the trigger comes either
//! - the name of the site, its address, and what opens without words unless that is the front page
//! - or the trigger of the line that says all this
//!
//! In an address, `{+}` stands for the words with `+` for spaces, `{%}` for the words with `%20` for
//! spaces, and `{*}` for the words as typed. `scripts/refresh-bangs.sh` makes the table.

use crate::{search, text::fold};
use memchr::{memchr, memrchr};
use std::collections::HashSet;
use unicode_normalization::UnicodeNormalization;
use url::Url;

const TABLE: &str = include_str!("bangs.tsv");

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Bang {
    /// What is typed after the `!`.
    pub trigger: &'static str,
    /// The name of the site it leads to.
    pub site: &'static str,
    address: &'static str,
    home: &'static str,
}

impl Bang {
    /// Where the words lead, or the site itself without words. Nothing when they do not fit in an
    /// address, such as two words for `!wpblog`, which puts them in the host.
    pub fn url(&self, words: &str) -> Option<String> {
        let url = if !words.is_empty() {
            let encoded = search::encode(words);
            let address = self.address.replace("{+}", &encoded).replace("{%}", &encoded.replace('+', "%20"));
            // Last, because these words could contain one of the other marks.
            Url::parse(&address.replace("{*}", words))
        } else if self.home.is_empty() {
            Url::parse(self.address).and_then(|url| url.join("/"))
        } else {
            Url::parse(self.home)
        };
        url.ok().filter(|url| matches!(url.scheme(), "http" | "https")).map(Into::into)
    }
}

/// The first known bang in the text, and the other words.
pub fn find(text: &str) -> Option<(Bang, String)> {
    let mut words: Vec<&str> = text.split_whitespace().collect();
    let (at, bang) =
        words.iter().enumerate().find_map(|(i, word)| Some((i, lookup(&trigger_form(word.strip_prefix('!')?))?)))?;
    words.remove(at);
    Some((bang, words.join(" ")))
}

/// Bangs that fit the one being typed at the end of the text: first the exact one, then sites whose
/// name starts the same way, then short triggers before long ones.
pub fn matching(text: &str, limit: usize) -> Vec<Bang> {
    let word = text.rsplit(char::is_whitespace).next().unwrap_or_default();
    let typed = trigger_form(word.strip_prefix('!').unwrap_or_default());
    if typed.is_empty() {
        return Vec::new();
    }
    let name_start = fold(&typed);
    let mut found: Vec<Bang> =
        TABLE[start_of(&typed)..].lines().take_while(|line| line.starts_with(&typed)).filter_map(read).collect();
    found.sort_by_cached_key(|bang| {
        let same_name = fold(bang.site).starts_with(&name_start);
        (bang.trigger != typed, !same_name, bang.trigger.chars().count(), bang.trigger)
    });
    // A site with several triggers shows up once, with the best of them.
    let mut seen = HashSet::new();
    found.retain(|bang| seen.insert(bang.address));
    found.truncate(limit);
    found
}

/// How triggers are spelled in the table: lowercase, each accented letter as one character.
pub fn trigger_form(text: &str) -> String {
    text.to_lowercase().nfc().collect()
}

fn lookup(trigger: &str) -> Option<Bang> {
    let bang = read(TABLE[start_of(trigger)..].lines().next()?)?;
    (bang.trigger == trigger).then_some(bang)
}

fn read(line: &'static str) -> Option<Bang> {
    let mut columns = line.split('\t');
    let (trigger, site) = (columns.next()?, columns.next()?);
    match columns.next() {
        Some(address) => Some(Bang { trigger, site, address, home: columns.next().unwrap_or_default() }),
        None => Some(Bang { trigger, ..lookup(site)? }),
    }
}

/// Where the first line starts whose trigger is this one or comes after it.
fn start_of(trigger: &str) -> usize {
    let table = TABLE.as_bytes();
    let (mut low, mut high) = (0, table.len());
    while low < high {
        let middle = low + (high - low) / 2;
        let start = memrchr(b'\n', &table[..middle]).map_or(0, |i| i + 1);
        let rest = &table[start..];
        if &rest[..memchr(b'\t', rest).unwrap_or(rest.len())] < trigger.as_bytes() {
            low = memchr(b'\n', rest).map_or(table.len(), |i| start + i + 1);
        } else {
            high = start;
        }
    }
    low
}

#[cfg(test)]
mod tests {
    use super::*;

    #[track_caller]
    fn opens(text: &str, site: &str, url: &str) {
        let (bang, words) = find(text).unwrap_or_else(|| panic!("no bang in {text}"));
        assert_eq!((bang.site, bang.url(&words).as_deref()), (site, Some(url)), "{text}");
    }

    fn triggers(text: &str, limit: usize) -> Vec<&'static str> {
        matching(text, limit).into_iter().map(|bang| bang.trigger).collect()
    }

    #[test]
    fn a_bang_works_anywhere_in_the_text() {
        for text in ["!w red kite", "red kite !w", "red !w kite", "  !W\tred\u{3000}kite ", "!Wikipedia red kite"] {
            opens(text, "Wikipedia", "https://wikipedia.org/w/index.php?search=red+kite");
        }
    }

    #[test]
    fn a_bang_alone_opens_the_site() {
        opens("!w", "Wikipedia", "https://wikipedia.org/");
        // Its search is on another site.
        opens("!hn", "Hacker News", "https://news.ycombinator.com/");
        opens("!ahkd", "AutoHotkey v2 Docs", "https://www.autohotkey.com/docs/v2/search.htm?q=");
        opens("!wpblog", "WordPress.com", "https://wordpress.com/");
    }

    #[test]
    fn the_first_known_bang_counts() {
        opens("!w red !g kite", "Wikipedia", "https://wikipedia.org/w/index.php?search=red+%21g+kite");
        opens("!important !g", "Google", "https://www.google.com/search?q=%21important");
    }

    #[test]
    fn ordinary_text_has_no_bang() {
        for text in ["", "!", "hello!", "wow !!", "a != b", "w", "red kite", "!no-such-bang kite", "x!w", "!w!"] {
            assert_eq!(find(text), None, "{text}");
        }
    }

    #[test]
    fn words_are_written_as_the_site_wants_them() {
        opens("!g c++ & 100%", "Google", "https://www.google.com/search?q=c%2B%2B+%26+100%25");
        opens("!mc red kite/2", "Metacritic", "https://www.metacritic.com/search/red%20kite%2F2/");
        opens(
            "!archived https://example.com/a?b=1",
            "Wayback Machine",
            "https://web.archive.org/web/*/https://example.com/a?b=1",
        );
        opens("!archived {+} {%}", "Wayback Machine", "https://web.archive.org/web/*/%7B+%7D%20%7B%%7D");
    }

    #[test]
    fn other_scripts_are_encoded() {
        opens("!w 東京", "Wikipedia", "https://wikipedia.org/w/index.php?search=%E6%9D%B1%E4%BA%AC");
        opens("!mc Māori ый", "Metacritic", "https://www.metacritic.com/search/M%C4%81ori%20%D1%8B%D0%B9/");
        opens("!wpblog münchen", "WordPress.com", "https://xn--mnchen-3ya.wordpress.com/");
    }

    #[test]
    fn triggers_can_be_in_any_script() {
        let (bang, _) = find("!ЮТУБ кот").unwrap();
        assert_eq!(bang.site, "YouTube");
        // Without the accent, and with it as a character of its own.
        assert_eq!(find("!allocine").unwrap().0.site, "Allociné");
        assert_eq!(find("!ALLOCINE\u{301}").unwrap().0.site, "Allociné");
        assert_ne!(find("!ja").unwrap().0.site, find("!já").unwrap().0.site);
    }

    #[test]
    fn words_cannot_change_the_host() {
        let (bang, _) = find("!wpblog").unwrap();
        assert_eq!(bang.url("red kite"), None);
        assert_eq!(bang.url("example.com/"), None);
        assert_eq!(bang.url("me@example.com:80#"), None);
    }

    #[test]
    fn the_exact_bang_comes_first() {
        for text in ["!wi", "red kite !wi", "!WI"] {
            let found = matching(text, 5);
            assert_eq!((found[0].trigger, found[0].site), ("wi", "Wikipedia"), "{text}");
            assert_eq!(found.len(), 5);
        }
        assert_eq!(triggers("!y", 3), ["y", "y8", "ya"]);
    }

    #[test]
    fn sites_named_like_the_text_come_before_others() {
        // `twc` is shorter than `twitch`, but leads to Wirecutter.
        let found = triggers("!tw", 100);
        let place = |trigger| found.iter().position(|t| *t == trigger).unwrap();
        assert!(place("twitch") < place("twc"));
    }

    #[test]
    fn a_site_is_listed_once() {
        let found = matching("!wik", 1000);
        assert_eq!(found.iter().filter(|bang| bang.site == "Wikipedia").count(), 1);
        assert_eq!(found.iter().find(|bang| bang.site == "Wikipedia").unwrap().trigger, "wiki");
    }

    #[test]
    fn nothing_is_listed_unless_a_bang_is_being_typed() {
        for text in ["", "!", "wi", "!wi ", "!w kite", "hello!", "wow !!", "!no-such-bang"] {
            assert!(matching(text, 5).is_empty(), "{text}");
        }
        assert!(matching("!wi", 0).is_empty());
    }

    #[test]
    fn every_line_of_the_table_leads_to_a_web_address() {
        let mut last = "";
        for line in TABLE.lines() {
            let trigger = line.split('\t').next().unwrap();
            assert!(last < trigger, "{trigger} is not in order");
            last = trigger;
            assert_eq!(trigger, trigger_form(trigger));

            let (bang, words) = find(&format!("!{trigger} kestrel")).unwrap_or_else(|| panic!("{line}"));
            assert_eq!((bang.trigger, words.as_str()), (trigger, "kestrel"));
            assert!(!bang.site.is_empty() && !bang.site.contains(char::is_control), "{line}");
            for words in ["kestrel", ""] {
                let url = bang.url(words).unwrap_or_else(|| panic!("{line}"));
                assert!(url.starts_with("https://") || url.starts_with("http://"), "{line}");
                assert!(Url::parse(&url).unwrap().host_str().unwrap().contains('.'), "{line}");
                assert!(url.contains(words), "{line}");
            }
        }
        assert!(TABLE.lines().count() > 13_000);
    }
}
