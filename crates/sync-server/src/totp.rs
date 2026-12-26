//! Codes from an app: RFC 6238 with SHA-1, 6 digits and 30 seconds, which is what all the apps can do.

use hmac::{Hmac, KeyInit, Mac};
use sha1::Sha1;

pub fn code(secret: &[u8], step: u64) -> u32 {
    let mut mac = <Hmac<Sha1> as KeyInit>::new_from_slice(secret).expect("any length is fine");
    mac.update(&step.to_be_bytes());
    let mac = mac.finalize().into_bytes();
    let at = usize::from(mac[19] & 15);
    let number = u32::from_be_bytes(mac[at..at + 4].try_into().expect("4 of 20"));
    (number & 0x7fff_ffff) % 1_000_000
}

/// The step that the code belongs to, if it is a newer one than `last`, so that no code works twice. Clocks may differ
/// by one step.
pub fn check(secret: &[u8], typed: &str, now: u64, last: u64) -> Option<u64> {
    let typed: String = typed.chars().filter(|c| !c.is_whitespace()).collect();
    let step = now / 30;
    // Tries are limited, so it does not matter how long comparing takes.
    (step.saturating_sub(1)..=step + 1).find(|s| *s > last && format!("{:06}", code(secret, *s)) == typed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn codes_follow_rfc_6238() {
        // Appendix B, the last 6 of its 8 digits.
        let secret = b"12345678901234567890";
        for (time, expected) in [
            (59, 287_082),
            (1_111_111_109, 81_804),
            (1_111_111_111, 50_471),
            (1_234_567_890, 5_924),
            (2_000_000_000, 279_037),
            (20_000_000_000, 353_130),
        ] {
            assert_eq!(code(secret, time / 30), expected);
        }
    }

    #[test]
    fn a_code_works_once_and_not_for_long() {
        let secret = b"12345678901234567890";
        assert_eq!(check(secret, "287 082", 59, 0), Some(1));
        assert_eq!(check(secret, "287082", 59, 1), None, "used");
        assert_eq!(check(secret, "287082", 89, 0), Some(1), "a clock that is behind");
        assert_eq!(check(secret, "287082", 90, 0), None);
        assert_eq!(check(secret, "", 59, 0), None);
        assert_eq!(check(secret, "081804", 1_111_111_109, 0), Some(1_111_111_109 / 30), "zeros at the start count");
        assert_eq!(check(secret, "81804", 1_111_111_109, 0), None);
    }
}
