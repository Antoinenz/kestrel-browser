//! Texts that sort where they should, for things the user puts in an order. Moving one changes only its own.

const DIGITS: &[u8; 62] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";

/// A place after `low` and before `high`. Empty means the start or the end. None if there is nothing between, which
/// happens when two devices gave out the same place: then the neighbour needs a new one too.
pub fn between(low: &str, high: &str) -> Option<String> {
    let digits = |text: &str| -> Option<Vec<usize>> {
        text.bytes().map(|b| DIGITS.iter().position(|d| *d == b)).collect::<Option<Vec<_>>>()
    };
    // Nothing fits before a zero at the end, so there never is one.
    let usable = |place: &[usize]| place.last() != Some(&0);
    let (low, high) = (digits(low)?, digits(high)?);
    if !usable(&low) || !usable(&high) || (!high.is_empty() && low >= high) {
        return None;
    }
    Some(middle(&low, &high).into_iter().map(|d| char::from(DIGITS[d])).collect())
}

fn middle(low: &[usize], high: &[usize]) -> Vec<usize> {
    let first = low.first().copied().unwrap_or(0);
    let Some(&end) = high.first() else {
        return match first {
            _ if low.is_empty() => vec![DIGITS.len() / 2],
            // Adding at the end is the most common, so take small steps there and stay short.
            _ if first + 1 < DIGITS.len() => vec![first + 1],
            _ => [vec![first], middle(&low[1..], &[])].concat(),
        };
    };
    if first == end {
        return [vec![first], middle(low.get(1..).unwrap_or_default(), &high[1..])].concat();
    }
    match end - first {
        1 if high.len() > 1 => vec![end],
        1 => [vec![first], middle(low.get(1..).unwrap_or_default(), &[])].concat(),
        _ if low.is_empty() => vec![end - 1],
        space => vec![first + space / 2],
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn there_is_always_a_place_between() {
        let mut places = vec![between("", "").unwrap()];
        let mut seed = 7u32;
        for _ in 0..5000 {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            let at = (seed >> 8) as usize % (places.len() + 1);
            let low = at.checked_sub(1).map_or("", |i| &places[i]);
            let high = places.get(at).map_or("", |p| p);
            let new = between(low, high).unwrap();
            assert!(*low < *new && (high.is_empty() || *new < *high), "{low} < {new} < {high}");
            places.insert(at, new);
        }
        assert!(places.iter().all(|p| p.len() < 12));
    }

    #[test]
    fn adding_at_either_end_stays_short() {
        let (mut last, mut first) = (String::new(), String::new());
        for _ in 0..1000 {
            let (after, before) = (between(&last, "").unwrap(), between("", &first).unwrap());
            assert!(after > last && (first.is_empty() || before < first));
            (last, first) = (after, before);
        }
        assert!(last.len() < 40 && first.len() < 40, "{} {}", last.len(), first.len());
    }

    #[test]
    fn nonsense_has_no_place() {
        for (low, high) in [("V", "V"), ("W", "V"), ("é", ""), ("", "0"), ("V0", ""), ("V", "V0")] {
            assert_eq!(between(low, high), None, "{low} {high}");
        }
        assert_eq!(between("V", "V1").as_deref(), Some("V0V"));
    }
}
