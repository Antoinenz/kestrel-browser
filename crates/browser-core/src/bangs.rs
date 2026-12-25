//! Bangs, resolved on the device: `!w kestrel` goes straight to Wikipedia.

use unicode_normalization::UnicodeNormalization;

/// How triggers are spelled in the table: lowercase, each accented letter as one character.
pub fn trigger_form(text: &str) -> String {
    text.to_lowercase().nfc().collect()
}
