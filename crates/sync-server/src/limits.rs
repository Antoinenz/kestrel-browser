//! How often something may be tried. Only in memory, so no address is ever written down.

use std::{
    collections::HashMap,
    net::IpAddr,
    sync::Mutex,
    time::{Duration, Instant},
};
use sync_core::api::Problem;

#[derive(Default)]
pub struct Limits(Mutex<HashMap<String, (Instant, u32)>>);

impl Limits {
    /// Counts one more. `most` in `time`, which begins with the first.
    pub fn hit(&self, what: String, most: u32, time: Duration) -> Result<(), Problem> {
        let mut all = self.0.lock().expect("no one panics with it");
        if all.len() >= 100_000 {
            // Nothing is counted for longer than a day.
            all.retain(|_, (start, _)| start.elapsed() < Duration::from_hours(24));
            if all.len() >= 100_000 {
                return Err(Problem::Slow);
            }
        }
        let (start, count) = all.entry(what).or_insert((Instant::now(), 0));
        if start.elapsed() >= time {
            (*start, *count) = (Instant::now(), 0);
        }
        *count += 1;
        if *count > most { Err(Problem::Slow) } else { Ok(()) }
    }

    pub fn forget(&self, what: &str) {
        self.0.lock().expect("no one panics with it").remove(what);
    }
}

/// One home has a whole /64 of IPv6 addresses.
pub fn neighbours(address: IpAddr) -> String {
    match address.to_canonical() {
        IpAddr::V4(address) => address.to_string(),
        IpAddr::V6(address) => format!("{:x?}", &address.segments()[..4]),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn too_many_have_to_wait() {
        let limits = Limits::default();
        let hit = |what: &str, time| limits.hit(what.into(), 2, time);
        let hour = Duration::from_hours(1);
        assert_eq!([hit("a", hour), hit("a", hour), hit("a", hour)], [Ok(()), Ok(()), Err(Problem::Slow)]);
        assert_eq!(hit("b", hour), Ok(()));
        assert_eq!(hit("a", Duration::ZERO), Ok(()), "the time is over");
        limits.forget("a");
        assert_eq!(hit("a", hour), Ok(()));
    }

    #[test]
    fn addresses_of_one_home_count_together() {
        let of = |text: &str| neighbours(text.parse().unwrap());
        assert_eq!(of("2001:db8:1:2:3::1"), of("2001:db8:1:2:ffff::9"));
        assert_ne!(of("2001:db8:1:2::1"), of("2001:db8:1:3::1"));
        assert_eq!(of("::ffff:192.0.2.1"), of("192.0.2.1"));
        assert_ne!(of("192.0.2.1"), of("192.0.2.2"));
    }
}
