//! Text comparison that works across languages.

use unicode_normalization::UnicodeNormalization;

/// The form used for matching: lowercase and without accents, so `maori` finds `Māori`.
///
/// Only the general accents are dropped. Marks that belong to a script, such as the ones that turn
/// Japanese `か` into `が`, make a different letter and stay.
pub fn fold(text: &str) -> String {
    if text.is_ascii() {
        return text.to_ascii_lowercase();
    }
    text.nfd().filter(|c| !matches!(c, '\u{300}'..='\u{36f}')).flat_map(char::to_lowercase).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn case_and_accents_are_dropped() {
        assert_eq!(fold("GitHub"), "github");
        assert_eq!(fold("Māori CAFÉ"), "maori cafe");
        assert_eq!(fold("ΆΛΦΑ"), "αλφα");
        // The same letter can be stored as one character or as two.
        assert_eq!(fold("e\u{301}"), fold("\u{e9}"));
    }

    #[test]
    fn letters_of_other_scripts_stay_different() {
        assert_ne!(fold("が"), fold("か"));
        assert_eq!(fold("東京"), "東京");
    }
}
