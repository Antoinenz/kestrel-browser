//! Search engines. Bangs that are not in `bangs.rs` go there as typed, because some have their own.

use url::{Url, form_urlencoded::byte_serialize};

/// Where searches go. In both addresses `%s` stands for the words.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Engine {
    /// Kept in the settings, so it never changes.
    pub id: String,
    pub name: String,
    pub results: String,
    /// Empty if it has none.
    pub suggestions: String,
}

/// The default comes first. All answer with suggestions as browsers expect them, see `parse_suggestions`.
const BUILT_IN: [[&str; 4]; 8] = [
    ["duckduckgo", "DuckDuckGo", "https://duckduckgo.com/?q=%s", "https://duckduckgo.com/ac/?type=list&q=%s"],
    [
        "google",
        "Google",
        "https://www.google.com/search?q=%s",
        "https://www.google.com/complete/search?client=firefox&q=%s",
    ],
    ["bing", "Bing", "https://www.bing.com/search?q=%s", "https://www.bing.com/osjson.aspx?query=%s"],
    ["brave", "Brave Search", "https://search.brave.com/search?q=%s", "https://search.brave.com/api/suggest?q=%s"],
    ["ecosia", "Ecosia", "https://www.ecosia.org/search?q=%s", "https://ac.ecosia.org/autocomplete?type=list&q=%s"],
    ["kagi", "Kagi", "https://kagi.com/search?q=%s", "https://kagi.com/api/autosuggest?q=%s"],
    ["qwant", "Qwant", "https://www.qwant.com/?q=%s", "https://api.qwant.com/v3/suggest/?client=opensearch&q=%s"],
    [
        "startpage",
        "Startpage",
        "https://www.startpage.com/sp/search?query=%s",
        "https://www.startpage.com/osuggestions?q=%s",
    ],
];

pub fn built_in() -> impl Iterator<Item = Engine> {
    BUILT_IN.iter().map(|[id, name, results, suggestions]| Engine {
        id: (*id).into(),
        name: (*name).into(),
        results: (*results).into(),
        suggestions: (*suggestions).into(),
    })
}

impl Default for Engine {
    fn default() -> Self {
        built_in().next().expect("there is at least one")
    }
}

impl Engine {
    /// One the user has described, named after its site. Nothing if searching there cannot work.
    pub fn custom(results: &str, suggestions: &str) -> Option<Self> {
        let usable = |template: &str| {
            let url = Url::parse(&template.trim().replace("%s", "a")).ok()?;
            let host = url.host_str()?;
            (template.contains("%s") && matches!(url.scheme(), "http" | "https"))
                .then(|| host.strip_prefix("www.").unwrap_or(host).to_owned())
        };
        Some(Self {
            id: "custom".into(),
            name: usable(results)?,
            results: results.trim().into(),
            suggestions: usable(suggestions).map(|_| suggestions.trim().into()).unwrap_or_default(),
        })
    }

    pub fn results_url(&self, query: &str) -> String {
        self.results.replace("%s", &encode(query))
    }

    pub fn suggestions_url(&self, query: &str) -> Option<String> {
        (!self.suggestions.is_empty()).then(|| self.suggestions.replace("%s", &encode(query)))
    }

    /// The pages with results, here and at the engines everyone knows.
    pub fn results_pages(&self) -> ResultsPages<'_> {
        let known = BUILT_IN.iter().map(|[_, _, results, _]| *results);
        ResultsPages(known.chain([self.results.as_str()]).filter_map(|results| results.split("%s").next()).collect())
    }
}

/// Made once for many pages.
pub struct ResultsPages<'a>(Vec<&'a str>);

impl ResultsPages<'_> {
    pub fn contain(&self, url: &str) -> bool {
        self.0.iter().any(|start| url.starts_with(start))
    }
}

pub(crate) fn encode(query: &str) -> String {
    byte_serialize(query.as_bytes()).collect()
}

/// Reads a reply of the form `["query", ["first", "second"]]`, whatever comes after that. Anything unexpected gives no
/// suggestions.
pub fn parse_suggestions(reply: &[u8]) -> Vec<String> {
    let Ok(serde_json::Value::Array(parts)) = serde_json::from_slice(reply) else { return Vec::new() };
    let list = parts.get(1).and_then(|list| list.as_array());
    list.into_iter().flatten().filter_map(|word| word.as_str().map(Into::into)).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn queries_are_encoded() {
        let duck = Engine::default();
        assert_eq!(duck.results_url("c++ & rust"), "https://duckduckgo.com/?q=c%2B%2B+%26+rust");
        assert_eq!(duck.suggestions_url("!w").unwrap(), "https://duckduckgo.com/ac/?type=list&q=%21w");
        assert_eq!(duck.results_url("100%s"), "https://duckduckgo.com/?q=100%25s");
    }

    #[test]
    fn every_engine_works() {
        for engine in built_in() {
            for url in [engine.results_url("red kite"), engine.suggestions_url("red kite").unwrap()] {
                let url = Url::parse(&url).unwrap();
                assert!(url.scheme() == "https" && url.query().unwrap().contains("=red+kite"), "{url}");
            }
            assert!(Engine::default().results_pages().contain(&engine.results_url("red kite")), "{}", engine.name);
        }
        assert_eq!(built_in().map(|e| e.id).collect::<std::collections::HashSet<_>>().len(), BUILT_IN.len());
    }

    #[test]
    fn the_user_can_describe_one() {
        let own = Engine::custom(" https://www.search.example/find?q=%s&x=1 ", "http://nas:8080/suggest?q=%s").unwrap();
        assert_eq!(own.name, "search.example");
        assert_eq!(own.results_url("a b"), "https://www.search.example/find?q=a+b&x=1");
        assert_eq!(own.suggestions_url("a").unwrap(), "http://nas:8080/suggest?q=a");
        assert!(own.results_pages().contain("https://www.search.example/find?q=kite&x=1"));
        assert!(!own.results_pages().contain("https://www.search.example/about"));
        assert_eq!(Engine::custom("https://a.example/%s", "nothing").unwrap().suggestions_url("a"), None);
        for wrong in ["", "https://a.example/", "a.example/%s", "javascript:%s", "file:///%s"] {
            assert_eq!(Engine::custom(wrong, ""), None, "{wrong}");
        }
    }

    #[test]
    fn replies_are_read() {
        assert_eq!(parse_suggestions(br#"["ke",["kettle","kestrel"]]"#), ["kettle", "kestrel"]);
        assert_eq!(parse_suggestions(br#"["ke",["kettle",7,"kestrel"],[],{"google:x":[1]}]"#), ["kettle", "kestrel"]);
        for wrong in [&b"<html>"[..], b"", b"[]", br#"["ke"]"#, br#"{"a":1}"#, br#"["ke","kettle"]"#] {
            assert!(parse_suggestions(wrong).is_empty());
        }
    }
}
