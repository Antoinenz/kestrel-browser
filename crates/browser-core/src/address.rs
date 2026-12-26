//! How the address field shows an address: short and readable, with the name of the site standing out.

use std::ops::Range;

/// In front of the address of a page whose source is shown.
const SOURCE: &str = "view-source:";

/// A text, and where in it the name of the site is. Empty if there is none, as in `about:blank`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Shown {
    pub text: String,
    pub host: Range<usize>,
}

/// The whole address. Opening this text leads to the same place.
pub fn whole(address: &str) -> Shown {
    let text = readable(address);
    Shown { host: host(&text), text }
}

/// Without what nearly every address has: the protocol, `www.`, and the slash behind a name alone. So this is the end of
/// the whole one, except for that slash.
pub fn short(address: &str) -> Shown {
    let Shown { mut text, host } = whole(address);
    if host.is_empty() || !["http://", "https://"].iter().any(|scheme| text.starts_with(scheme)) {
        return Shown { text, host };
    }
    let www = if text[host.clone()].strip_prefix("www.").is_some_and(|rest| rest.contains('.')) { 4 } else { 0 };
    let after = text[host.end..].find('/').map(|i| host.end + i);
    if after.is_some_and(|slash| slash + 1 == text.len()) {
        text.pop();
    }
    let start = host.start + www;
    Shown { text: text.split_off(start), host: 0..host.end - start }
}

/// Where the name of the site is in an address, also in one that is still being typed. Without the port.
pub fn host(text: &str) -> Range<usize> {
    if let Some(page) = text.strip_prefix(SOURCE) {
        let host = host(page);
        return SOURCE.len() + host.start..SOURCE.len() + host.end;
    }
    let mut start = match text.split_once("://") {
        Some((scheme, _)) if is_scheme(scheme) => scheme.len() + 3,
        None if text.split_once(':').is_some_and(|(scheme, _)| ["about", "data", "blob"].contains(&scheme)) => {
            return 0..0;
        }
        _ => 0,
    };
    let mut end = text[start..].find(['/', '?', '#']).map_or(text.len(), |i| start + i);
    if let Some(at) = text[start..end].rfind('@') {
        start += at + 1;
    }
    if let Some(colon) = text[start..end].rfind(':')
        && text[start + colon + 1..end].bytes().all(|b| b.is_ascii_digit())
    {
        end = start + colon;
    }
    start..end
}

fn is_scheme(text: &str) -> bool {
    !text.is_empty() && text.bytes().all(|b| b.is_ascii_alphanumeric() || b"+-.".contains(&b))
}

/// With the letters of other scripts instead of their codes, `/wiki/東京` rather than `/wiki/%E6%9D%B1%E4%BA%AC`.
/// Everything that has a meaning in an address, or that nobody could see, stays a code.
fn readable(address: &str) -> String {
    let bytes = address.as_bytes();
    let code = |i: usize| -> Option<u8> {
        let pair = bytes.get(i..i + 3).filter(|b| b[0] == b'%')?;
        u8::from_str_radix(std::str::from_utf8(&pair[1..]).ok()?, 16).ok()
    };
    let (mut text, mut i, mut from) = (String::with_capacity(address.len()), 0, 0);
    while i < bytes.len() {
        // The first byte says how many belong to the letter.
        let length = match code(i) {
            Some(0xc2..=0xdf) => 2,
            Some(0xe0..=0xef) => 3,
            Some(0xf0..=0xf4) => 4,
            _ => {
                i += 1;
                continue;
            }
        };
        let letter: Option<Vec<u8>> = (0..length).map(|n| code(i + n * 3)).collect();
        let letter = letter.and_then(|b| std::str::from_utf8(&b).ok()?.chars().next()).filter(|c| is_visible(*c));
        if let Some(letter) = letter {
            text.push_str(&address[from..i]);
            text.push(letter);
            i += length * 3;
            from = i;
        } else {
            i += 1;
        }
    }
    text.push_str(&address[from..]);
    text
}

/// Not a space, nothing that turns the direction of the text around, and nothing without a shape of its own.
fn is_visible(c: char) -> bool {
    !c.is_whitespace()
        && !c.is_control()
        && !matches!(c, '\u{ad}' | '\u{34f}' | '\u{61c}' | '\u{115f}' | '\u{1160}' | '\u{17b4}' | '\u{17b5}' | '\u{180b}'..='\u{180f}'
            | '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{206f}' | '\u{2800}' | '\u{3164}' | '\u{e000}'..='\u{f8ff}'
            | '\u{fe00}'..='\u{fe0f}' | '\u{feff}' | '\u{ffa0}' | '\u{fff0}'..='\u{ffff}' | '\u{e0000}'..='\u{10ffff}')
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::omnibox::{Destination, resolve};

    #[track_caller]
    fn shows(address: &str, text: &str, site: &str) {
        let shown = short(address);
        assert_eq!((shown.text.as_str(), &shown.text[shown.host.clone()]), (text, site));
        let full = whole(address);
        let end = if address.ends_with('/') && !text.ends_with('/') { "/" } else { "" };
        assert!(full.text.ends_with(&format!("{text}{end}")), "{} is not the end of {}", text, full.text);
        assert!(full.text[full.host].ends_with(site));
    }

    #[test]
    fn what_every_address_has_is_left_out() {
        shows("https://www.youtube.com/shorts/", "youtube.com/shorts/", "youtube.com");
        shows("https://www.youtube.com/", "youtube.com", "youtube.com");
        shows("https://duckduckgo.com/?q=red+kite&ia=web", "duckduckgo.com/?q=red+kite&ia=web", "duckduckgo.com");
        shows("http://a.nz/#top", "a.nz/#top", "a.nz");
        shows("http://localhost:3000/", "localhost:3000", "localhost");
        shows("http://[::1]:80/a", "[::1]:80/a", "[::1]");
        shows("https://me:secret@a.nz/b", "a.nz/b", "a.nz");
        // This one is really called that.
        shows("https://www.com/a", "www.com/a", "www.com");
    }

    #[test]
    fn addresses_without_a_site_stay_whole() {
        for address in ["about:blank", "file:///Users/maui/a.html", "data:text/html,a", "view-source:https://a.nz/"] {
            assert_eq!(short(address).text, address);
        }
        assert!(short("file:///Users/maui/a.html").host.is_empty() && short("about:blank").host.is_empty());
    }

    #[test]
    fn the_site_is_found_while_typing() {
        for (text, site) in [
            ("youtube.com/sho", "youtube.com"),
            ("https://a.nz", "a.nz"),
            ("nas:80", "nas"),
            ("view-source:https://a.nz/b", "a.nz"),
            ("a.nz?b://c", "a.nz"),
            ("https://", ""),
        ] {
            assert_eq!(&text[host(text)], site, "in {text}");
        }
    }

    #[test]
    fn letters_can_be_read_and_lead_to_the_same_place() {
        let address = "https://ja.wikipedia.org/wiki/%E6%9D%B1%E4%BA%AC?a=%C3%BC#%F0%9F%A6%85";
        let shown = whole(address);
        assert_eq!(shown.text, "https://ja.wikipedia.org/wiki/東京?a=ü#🦅");
        assert_eq!(resolve(&shown.text), Some(Destination::Address(address.into())));
    }

    #[test]
    fn what_could_mislead_stays_a_code() {
        // A slash, a space, a percent sign, half a letter, one that turns the text around, a wide space, one without a shape.
        for path in ["%2F", "%20", "%25", "%E6%9D", "%E2%80%AE", "%E3%80%80", "%E3%85%A4", "%", "%e", "%zz", "%C0%AF"] {
            let address = format!("https://a.nz/{path}");
            assert_eq!(whole(&address).text, address);
        }
    }
}
