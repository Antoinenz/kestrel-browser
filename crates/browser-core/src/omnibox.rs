//! Decides whether typed text is an address, a search, or a bang that leads to a site.

use crate::{bangs, search::Engine};
use std::net::Ipv4Addr;
use url::Url;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Destination {
    Address(String),
    Search(String),
    /// A site reached with a bang. Without words it opens the site itself.
    Site {
        name: &'static str,
        words: String,
        url: String,
    },
}

impl Destination {
    /// The URL to load, whichever kind it is.
    pub fn url(&self, engine: &Engine) -> String {
        match self {
            Destination::Address(url) => url.clone(),
            Destination::Search(query) => engine.results_url(query),
            Destination::Site { url, .. } => url.clone(),
        }
    }
}

/// Schemes that open as typed. Anything else with a colon could be a search such as `note: buy milk`.
const SCHEMES: [&str; 5] = ["http", "https", "file", "about", "webkit-extension"];

/// Returns `None` for blank text.
pub fn resolve(input: &str) -> Option<Destination> {
    let text = input.trim();
    if text.is_empty() {
        return None;
    }
    if let Some((bang, words)) = bangs::find(text)
        && let Some(url) = bang.url(&words)
    {
        return Some(Destination::Site { name: bang.site, words, url });
    }
    Some(match address(text) {
        Some(url) => Destination::Address(url),
        None => Destination::Search(text.to_owned()),
    })
}

fn address(text: &str) -> Option<String> {
    if let Some((scheme, _)) = text.split_once(':')
        && SCHEMES.contains(&scheme.to_ascii_lowercase().as_str())
        && let Ok(url) = Url::parse(text)
    {
        return Some(url.into());
    }
    if text.contains(char::is_whitespace) {
        return None;
    }

    let end = text.find(['/', '?', '#']).unwrap_or(text.len());
    let (authority, rest) = text.split_at(end);
    // `user@example.com` is an email address and `!example.com` a bang, so search for them.
    if authority.is_empty() || authority.contains(['@', '!']) {
        return None;
    }
    let (host, port) = split_port(authority)?;

    let local = host.eq_ignore_ascii_case("localhost")
        || host.starts_with('[')
        || host.parse::<Ipv4Addr>().is_ok()
        || is_lan_name(host);
    // A bare word is a search, but `nas/` and `nas:8080` are machines on the local network.
    let named_machine = !host.contains('.') && is_host_name(host) && (port.is_some() || rest.starts_with('/'));

    let scheme = if local || named_machine {
        "http"
    } else if is_public_domain(host) {
        "https"
    } else {
        return None;
    };
    Url::parse(&format!("{scheme}://{text}")).ok().map(Into::into)
}

/// Splits `host:port`. Returns `None` when what follows the colon is not a port.
fn split_port(authority: &str) -> Option<(&str, Option<u16>)> {
    if authority.starts_with('[') {
        let end = authority.find(']')?;
        let (host, rest) = authority.split_at(end + 1);
        return match rest.strip_prefix(':') {
            Some(port) => Some((host, Some(port.parse().ok()?))),
            None if rest.is_empty() => Some((host, None)),
            None => None,
        };
    }
    match authority.split_once(':') {
        Some((host, port)) => Some((host, Some(port.parse().ok()?))),
        None => Some((authority, None)),
    }
}

fn is_host_name(host: &str) -> bool {
    host.chars().any(char::is_alphabetic) && host.chars().all(|c| c.is_alphanumeric() || c == '-')
}

fn is_lan_name(host: &str) -> bool {
    [".local", ".lan", ".localhost", ".internal", ".home.arpa"]
        .iter()
        .any(|suffix| host.len() > suffix.len() && host.to_ascii_lowercase().ends_with(suffix))
}

/// True when the host ends in a suffix from the public list and has a name in front of it,
/// so `rossi.nz` is an address but `node.js` and `co.nz` are searches.
fn is_public_domain(host: &str) -> bool {
    let host = host.strip_suffix('.').unwrap_or(host).to_lowercase();
    if host.split('.').any(str::is_empty) {
        return false;
    }
    let Ok(ascii) = url::Host::parse(&host).map(|h| h.to_string()) else {
        return false;
    };
    psl::domain(ascii.as_bytes()).is_some_and(|d| d.suffix().is_known())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[track_caller]
    fn opens(input: &str, url: &str) {
        assert_eq!(resolve(input), Some(Destination::Address(url.into())), "{input}");
    }

    #[track_caller]
    fn searches(input: &str) {
        assert_eq!(resolve(input), Some(Destination::Search(input.trim().into())), "{input}");
    }

    #[test]
    fn blank_text_goes_nowhere() {
        assert_eq!(resolve("  "), None);
    }

    #[test]
    fn full_urls_open_as_typed() {
        opens("https://example.com/a?b=c#d", "https://example.com/a?b=c#d");
        opens("HTTP://Example.com", "http://example.com/");
        opens("about:blank", "about:blank");
    }

    #[test]
    fn domains_open_over_https() {
        opens("rossi.nz", "https://rossi.nz/");
        opens("  example.com ", "https://example.com/");
        opens("news.bbc.co.uk/sport", "https://news.bbc.co.uk/sport");
        opens("example.com:8443/x", "https://example.com:8443/x");
        opens("example.com?q=1", "https://example.com/?q=1");
        opens("münchen.de", "https://xn--mnchen-3ya.de/");
    }

    #[test]
    fn local_machines_open_over_http() {
        opens("localhost:5173", "http://localhost:5173/");
        opens("192.168.1.20:8080", "http://192.168.1.20:8080/");
        opens("[::1]:80/x", "http://[::1]/x");
        opens("ste-1.lan", "http://ste-1.lan/");
        opens("nas/", "http://nas/");
        opens("nas:8080", "http://nas:8080/");
    }

    #[test]
    fn everything_else_is_a_search() {
        for text in [
            "kestrel",
            "what is example.com",
            "node.js",
            "co.nz",
            "3.14",
            "note: buy milk",
            "std::vector",
            "me@example.com",
            "a..com",
            "1/2",
            "/etc/hosts",
        ] {
            searches(text);
        }
    }

    #[test]
    fn a_search_loads_the_results_page() {
        assert_eq!(resolve("red kite").unwrap().url(&Engine::default()), "https://duckduckgo.com/?q=red+kite");
    }

    #[test]
    fn a_known_bang_leads_to_its_site() {
        let wikipedia =
            |words: &str, url: &str| Destination::Site { name: "Wikipedia", words: words.into(), url: url.into() };
        let found = resolve(" red kite !w ").unwrap();
        assert_eq!(found, wikipedia("red kite", "https://wikipedia.org/w/index.php?search=red+kite"));
        assert_eq!(found.url(&Engine::default()), "https://wikipedia.org/w/index.php?search=red+kite");
        assert_eq!(resolve("!w"), Some(wikipedia("", "https://wikipedia.org/")));
        // An address can be what is searched for.
        assert_eq!(
            resolve("https://example.com/ !archived").unwrap().url(&Engine::default()),
            "https://web.archive.org/web/*/https://example.com/"
        );
    }

    #[test]
    fn other_bangs_go_to_the_search_engine_unchanged() {
        for text in ["!no-such-bang red kite", "!example.com", "!example.com red kite", "!nas.lan", "!nas:80"] {
            searches(text);
        }
        // Two words cannot be the name of a blog.
        searches("!wpblog red kite");
        for text in ["hello!", "wow !!", "a != b", "!"] {
            searches(text);
        }
    }
}
