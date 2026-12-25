//! Turns Kagi's list of bangs into `src/bangs.tsv`. Run by `scripts/refresh-bangs.sh`.

use browser_core::{bangs::trigger_form, text::fold};
use serde_json::Value;
use std::{collections::BTreeMap, env, error::Error, fs};
use url::Url;

/// Where Kagi's addresses take the words.
const WORDS: &str = "{{{s}}}";

fn main() -> Result<(), Box<dyn Error>> {
    let args: Vec<String> = env::args().skip(1).collect();
    let [list, table] = args.as_slice() else {
        return Err("usage: bang-table <bangs.json> <bangs.tsv>".into());
    };
    let (lines, dropped) = convert(&serde_json::from_slice::<Vec<Value>>(&fs::read(list)?)?);
    fs::write(table, &lines)?;
    eprintln!("{} triggers; dropped: {}", lines.lines().count(), dropped.join(" "));
    Ok(())
}

/// The table, and the triggers that are not in it.
fn convert(list: &[Value]) -> (String, Vec<String>) {
    let mut rows = BTreeMap::new();
    let mut dropped = Vec::new();
    for entry in list {
        let main = entry["t"].as_str().unwrap_or_default();
        let others = entry["ts"].as_array().into_iter().flatten().filter_map(Value::as_str);
        let mut triggers = [main].into_iter().chain(others).map(trigger_form);
        let Some(site) = site(entry) else {
            dropped.extend(triggers);
            continue;
        };
        let main = triggers.next().unwrap_or_default();
        for trigger in triggers {
            add(&mut rows, trigger, main.clone());
        }
        add(&mut rows, main, site);
    }

    // `!allocine` works for `!allociné`, unless a bang of its own is spelled that way.
    let plain: Vec<_> = rows
        .iter()
        .map(|(trigger, rest)| {
            let main = if rest.contains('\t') { trigger } else { rest };
            (trigger_form(&fold(trigger)), main.clone())
        })
        .collect();
    for (trigger, main) in plain {
        rows.entry(trigger).or_insert(main);
    }
    (rows.into_iter().map(|(trigger, rest)| format!("{trigger}\t{rest}\n")).collect(), dropped)
}

fn add(rows: &mut BTreeMap<String, String>, trigger: String, rest: String) {
    assert!(!trigger.is_empty() && !trigger.contains(char::is_whitespace), "bad trigger {trigger:?}");
    assert!(!rows.contains_key(&trigger), "{trigger} is in the list twice");
    rows.insert(trigger, rest);
}

/// The columns after the trigger, or nothing for an entry that cannot be used.
fn site(entry: &Value) -> Option<String> {
    let text = |key: &str| entry[key].as_str().unwrap_or_default();
    // Without flags, all of them are on.
    let flag = |name: &str| entry["fmt"].as_array().is_none_or(|flags| flags.iter().any(|f| f == name));

    // Empty for searches of the whole web, and once a country's domain such as `ie`.
    let own_site = Some(text("ad")).filter(|site| site.contains('.')).unwrap_or_default();
    let mut address = text("u").to_owned();
    // A search on Kagi limited to one site. DuckDuckGo understands the same words.
    if let Some(query) = address.strip_prefix("/search?")
        && !own_site.is_empty()
    {
        address = format!("https://duckduckgo.com/?{query}");
    }
    if !address.contains(WORDS) || ["{+}", "{%}", "{*}"].iter().any(|mark| address.contains(mark)) {
        return None;
    }

    let in_host = address.split('/').nth(2)?.contains(WORDS);
    let home = if flag("open_snap_domain") && !own_site.is_empty() {
        format!("https://{own_site}")
    } else if !flag("open_base_path") {
        address.replace(WORDS, "")
    } else if in_host {
        address.replace(&format!("{WORDS}."), "")
    } else {
        String::new()
    };
    let mark = match (flag("url_encode_placeholder"), flag("url_encode_space_to_plus")) {
        // A space cannot be part of a host, and `%20` there makes the address invalid, as it should be.
        _ if in_host => "{%}",
        (_, true) => "{+}",
        (true, false) => "{%}",
        (false, false) => "{*}",
    };
    if !is_web(&address.replace(WORDS, "kestrel")) || !(home.is_empty() || is_web(&home)) {
        return None;
    }

    let name = name(text("s"));
    let address = address.replace(WORDS, mark);
    match (name.as_str(), home.as_str()) {
        ("", _) => None,
        (_, "") => Some(format!("{name}\t{address}")),
        _ => Some(format!("{name}\t{address}\t{home}")),
    }
}

fn is_web(address: &str) -> bool {
    !address.contains(char::is_control)
        && Url::parse(address).is_ok_and(|url| matches!(url.scheme(), "http" | "https") && url.has_host())
}

/// The name without Kagi's own remark and without characters nobody can see.
fn name(text: &str) -> String {
    let visible: String = text
        .chars()
        .filter(|c| !matches!(c, '\u{ad}' | '\u{200b}' | '\u{200e}' | '\u{200f}' | '\u{feff}'))
        .filter(|c| !matches!(c, '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{2069}'))
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect();
    let words: Vec<&str> = visible.trim().trim_end_matches("(Kagi Search)").split_whitespace().collect();
    words.join(" ")
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[track_caller]
    fn gives(entry: Value, line: &str) {
        assert_eq!(convert(&[entry]).0, format!("{line}\n"));
    }

    #[track_caller]
    fn drops(entry: Value) {
        assert_eq!(convert(&[entry]), (String::new(), vec!["a".into()]));
    }

    #[test]
    fn other_triggers_point_to_the_main_one() {
        gives(
            json!({"s": "Allociné", "t": "Allociné", "ts": ["al"], "u": "https://a.example/?q={{{s}}}"}),
            "al\tallociné\nallocine\tallociné\nallociné\tAllociné\thttps://a.example/?q={+}",
        );
    }

    #[test]
    fn a_bang_spelled_without_accents_keeps_its_place() {
        let list = [
            json!({"s": "Já.is", "t": "já", "u": "https://a.example/{{{s}}}"}),
            json!({"s": "J! Archive", "t": "ja", "u": "https://b.example/{{{s}}}"}),
        ];
        assert_eq!(convert(&list).0, "ja\tJ! Archive\thttps://b.example/{+}\njá\tJá.is\thttps://a.example/{+}\n");
    }

    #[test]
    fn flags_say_how_words_are_written() {
        let entry = |flags: Value| json!({"s": "A", "t": "a", "u": "https://a.example/{{{s}}}", "fmt": flags});
        let base = "open_base_path";
        gives(entry(json!([base, "url_encode_placeholder"])), "a\tA\thttps://a.example/{%}");
        gives(entry(json!([base, "url_encode_space_to_plus"])), "a\tA\thttps://a.example/{+}");
        gives(entry(json!([base])), "a\tA\thttps://a.example/{*}");
    }

    #[test]
    fn what_opens_without_words() {
        let mut entry = json!({"s": "A", "t": "a", "ad": "b.example/x", "u": "https://a.example/s?q={{{s}}}"});
        gives(entry.clone(), "a\tA\thttps://a.example/s?q={+}\thttps://b.example/x");
        entry["fmt"] = json!(["open_base_path"]);
        gives(entry.clone(), "a\tA\thttps://a.example/s?q={*}");
        entry["fmt"] = json!([]);
        gives(entry, "a\tA\thttps://a.example/s?q={*}\thttps://a.example/s?q=");
        gives(
            json!({"s": "A", "t": "a", "u": "https://{{{s}}}.a.example/"}),
            "a\tA\thttps://{%}.a.example/\thttps://a.example/",
        );
    }

    #[test]
    fn searches_on_kagi_move_to_duckduckgo() {
        gives(
            json!({"s": "4chan (Kagi Search)", "t": "a", "ad": "4chan.org", "u": "/search?q={{{s}}}+site:4chan.org"}),
            "a\t4chan\thttps://duckduckgo.com/?q={+}+site:4chan.org\thttps://4chan.org",
        );
        drops(json!({"s": "Kagi Search (ppt)", "t": "a", "ad": "", "u": "/search?q={{{s}}}+filetype:ppt"}));
        drops(json!({"s": "IE Search", "t": "a", "ad": "ie", "u": "/search?q={{{s}}}+site:ie"}));
        drops(json!({"s": "Kagi", "t": "a", "ad": "a.example", "u": "/html/search?q={{{s}}}"}));
    }

    #[test]
    fn unusable_entries_are_dropped() {
        drops(json!({"s": "No words", "t": "a", "u": "https://a.example/"}));
        drops(json!({"s": "Pattern", "t": "a", "x": "(.*)", "u": "https://a.example/$1"}));
        drops(json!({"s": "Script", "t": "a", "u": "javascript:alert('{{{s}}}')"}));
        drops(json!({"s": "File", "t": "a", "u": "file:///{{{s}}}"}));
        drops(json!({"s": "Extra column", "t": "a", "u": "https://a.example/\t{{{s}}}"}));
        drops(json!({"s": "Bad home", "t": "a", "ad": "a b.example", "u": "https://a.example/{{{s}}}"}));
        drops(json!({"s": "\u{202e}", "t": "a", "u": "https://a.example/{{{s}}}"}));
    }

    #[test]
    fn names_are_cleaned() {
        assert_eq!(name("Ver\u{ad}bund  \u{202e}Nord\n(Kagi Search)"), "Verbund Nord");
    }
}
