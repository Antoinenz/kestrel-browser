//! DuckDuckGo, the default search. Bangs that are not in `bangs.rs` go there as typed, because it has its own.

use url::form_urlencoded::byte_serialize;

pub(crate) fn encode(query: &str) -> String {
    byte_serialize(query.as_bytes()).collect()
}

pub fn results_url(query: &str) -> String {
    format!("https://duckduckgo.com/?q={}", encode(query))
}

pub fn suggestions_url(query: &str) -> String {
    format!("https://duckduckgo.com/ac/?type=list&q={}", encode(query))
}

/// Reads a reply of the form `["query", ["first", "second"]]`. Anything unexpected gives no suggestions.
pub fn parse_suggestions(reply: &[u8]) -> Vec<String> {
    serde_json::from_slice::<(String, Vec<String>)>(reply).map(|(_, list)| list).unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn queries_are_encoded() {
        assert_eq!(results_url("c++ & rust"), "https://duckduckgo.com/?q=c%2B%2B+%26+rust");
        assert_eq!(suggestions_url("!w"), "https://duckduckgo.com/ac/?type=list&q=%21w");
    }

    #[test]
    fn replies_are_read() {
        assert_eq!(parse_suggestions(br#"["ke",["kettle","kestrel"]]"#), ["kettle", "kestrel"]);
        assert!(parse_suggestions(b"<html>").is_empty());
        assert!(parse_suggestions(b"").is_empty());
    }
}
