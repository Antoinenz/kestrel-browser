//! One thing that is synced, and how two versions of it become one.

use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::BTreeMap;

/// The value, when it was set, and on which device.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Field(pub Value, pub u64, pub u32);

impl Field {
    /// The later one wins, then the higher device. The value decides only if a device used a time twice, as one that
    /// was restored from a backup can.
    fn beats(&self, other: &Field) -> bool {
        (self.1, self.2).cmp(&(other.1, other.2)).then_with(|| self.0.to_string().cmp(&other.0.to_string())).is_gt()
    }
}

/// A record that is deleted has no fields, name or kind.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Record {
    #[serde(rename = "k", default, skip_serializing_if = "String::is_empty")]
    pub kind: String,
    /// What makes it this one, such as profile, folder and address. Never changes.
    #[serde(rename = "n", default, skip_serializing_if = "Vec::is_empty")]
    pub name: Vec<String>,
    /// Also those that a newer app has added.
    #[serde(rename = "f", default, skip_serializing_if = "BTreeMap::is_empty")]
    pub fields: BTreeMap<String, Field>,
    /// When it was last deleted. Fields that were set later bring it back.
    #[serde(rename = "g", default, skip_serializing_if = "is_zero")]
    pub gone: u64,
}

fn is_zero(time: &u64) -> bool {
    *time == 0
}

impl Record {
    pub fn is_gone(&self) -> bool {
        self.fields.is_empty()
    }

    pub fn get(&self, field: &str) -> Option<&Value> {
        self.fields.get(field).map(|f| &f.0)
    }

    /// The sum of a number that every device counts for itself, in fields such as `visits71`.
    pub fn count(&self, field: &str) -> u64 {
        let mine = |name: &str| name.strip_prefix(field).is_some_and(|d| d.parse::<u32>().is_ok());
        let counts = self.fields.iter().filter(|(name, _)| mine(name)).filter_map(|(_, f)| f.0.as_u64());
        counts.fold(0, u64::saturating_add)
    }

    /// The latest time in it.
    pub fn time(&self) -> u64 {
        self.fields.values().map(|f| f.1).chain([self.gone]).max().unwrap_or(0)
    }

    pub fn delete(&mut self, time: u64) {
        self.gone = self.gone.max(time);
        self.settle();
    }

    /// In any order and any number of times, this ends with the same on every device.
    pub fn merge(&mut self, other: Record) {
        self.gone = self.gone.max(other.gone);
        // The names of the same record are the same, unless one is deleted. `max` only keeps devices equal if not.
        self.kind = std::mem::take(&mut self.kind).max(other.kind);
        self.name = std::mem::take(&mut self.name).max(other.name);
        for (name, field) in other.fields {
            if self.fields.get(&name).is_none_or(|mine| field.beats(mine)) {
                self.fields.insert(name, field);
            }
        }
        self.settle();
    }

    fn settle(&mut self) {
        let gone = self.gone;
        self.fields.retain(|_, f| f.1 > gone);
        if self.is_gone() {
            *self = Record { gone, ..Record::default() };
        }
    }
}

/// A hybrid logical clock: milliseconds since 1970 times 65,536, but always later than anything seen before, also when
/// the Mac's clock goes back.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Clock(u64);

impl Clock {
    pub fn next(&mut self, ms: u64) -> u64 {
        self.0 = self.0.saturating_add(1).max(ms.saturating_mul(1 << 16));
        self.0
    }

    pub fn see(&mut self, time: u64) {
        self.0 = self.0.max(time);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    pub struct Dice(pub u32);

    impl Dice {
        fn roll(&mut self, sides: u32) -> u32 {
            self.0 = self.0.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (self.0 >> 10) % sides
        }

        /// With few times and values, so that they collide often.
        fn record(&mut self) -> Record {
            let mut record = Record { kind: "bookmark".into(), name: vec!["a".into()], ..Record::default() };
            for name in ["title", "added", "place"] {
                if self.roll(3) > 0 {
                    let field = Field(json!(self.roll(3)), u64::from(self.roll(5) + 1), self.roll(2));
                    record.fields.insert(name.into(), field);
                }
            }
            record.delete(u64::from(self.roll(6).saturating_sub(2)));
            record
        }
    }

    fn merged(records: &[&Record]) -> Record {
        records.iter().fold(Record::default(), |mut all, one| {
            all.merge((*one).clone());
            all
        })
    }

    #[test]
    fn the_order_of_merging_does_not_matter() {
        let mut dice = Dice(1);
        for _ in 0..20_000 {
            let (a, b, c) = (dice.record(), dice.record(), dice.record());
            let all = merged(&[&a, &b, &c]);
            for other in [[&a, &c, &b], [&b, &a, &c], [&b, &c, &a], [&c, &a, &b], [&c, &b, &a]] {
                assert_eq!(merged(&other), all, "{a:?} {b:?} {c:?}");
            }
            assert_eq!(merged(&[&a, &merged(&[&b, &c])]), all);
            assert_eq!(merged(&[&all, &a, &all]), all, "twice");
        }
    }

    #[test]
    fn fields_change_on_their_own() {
        let field = |value: &str, time, device| Field(json!(value), time, device);
        let record = |fields: &[(&str, Field)]| Record {
            fields: fields.iter().map(|(n, f)| (n.to_string(), f.clone())).collect(),
            ..Record::default()
        };
        let mut a = record(&[("title", field("Birds", 5, 1)), ("place", field("V", 1, 1))]);
        a.merge(record(&[("title", field("Kites", 4, 2)), ("place", field("W", 2, 2)), ("new", field("x", 1, 2))]));
        assert_eq!((a.get("title"), a.get("place")), (Some(&json!("Birds")), Some(&json!("W"))));
        assert_eq!(a.get("new"), Some(&json!("x")), "from a newer app");
    }

    #[test]
    fn deleting_leaves_nothing_but_the_time() {
        let mut dice = Dice(3);
        let old = dice.record();
        let mut record = old.clone();
        record.delete(9);
        assert_eq!(serde_json::to_string(&record).unwrap(), r#"{"g":9}"#);
        record.merge(old);
        assert!(record.is_gone(), "an older change does not bring it back");
        let title = Field(json!("Again"), 10, 1);
        let name = vec!["a".to_owned()];
        record.merge(Record { name, fields: [("title".to_owned(), title)].into(), ..Record::default() });
        assert!(!record.is_gone() && record.name.len() == 1);
    }

    #[test]
    fn visits_on_two_devices_add_up() {
        let visits = |device: u32, count: u64| Record {
            fields: [(format!("visits{device}"), Field(json!(count), count, device))].into(),
            ..Record::default()
        };
        let mut record = visits(7, 3);
        record.merge(visits(8, 2));
        record.merge(visits(7, 4));
        record.merge(Record { fields: [("visitsofar".into(), Field(json!(50), 9, 1))].into(), ..Record::default() });
        assert_eq!(record.count("visits"), 6);
    }

    #[test]
    fn the_clock_never_goes_back() {
        let mut clock = Clock::default();
        let first = clock.next(1_000_000);
        assert_eq!(first, 1_000_000 << 16);
        assert!(clock.next(1_000_000) > first && clock.next(5) > first && clock.next(0) > first);
        clock.see(2_000_000 << 16);
        assert!(clock.next(1_000_001) > 2_000_000 << 16, "another device was ahead");
        // More changes in one millisecond than the low bits can count.
        let mut last = clock.next(3_000_000);
        for _ in 0..70_000 {
            let next = clock.next(3_000_000);
            assert!(next > last);
            last = next;
        }
        clock.see(u64::MAX);
        assert_eq!(clock.next(1), u64::MAX, "no overflow");
    }
}
