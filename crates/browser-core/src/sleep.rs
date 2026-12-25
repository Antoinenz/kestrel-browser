//! Chooses which tab gives its memory back when the computer runs short.

/// How short of memory the system says it is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Pressure {
    Normal,
    Warning,
    Critical,
}

#[derive(Debug, Clone, Copy)]
pub struct TabUse {
    pub id: u64,
    /// Seconds since the user last looked at it.
    pub idle: u64,
    pub megabytes: u32,
    /// Sleeping would lose something: sound, a call, typed text.
    pub protected: bool,
}

#[derive(Debug, Clone, Copy)]
pub struct Rules {
    /// Seconds a tab must have been left alone before it may sleep at a warning.
    pub warning: u64,
    /// The same when memory is critically short.
    pub critical: u64,
    /// At a warning, tabs may keep this part of the computer's memory between them, in percent. A Mac with 8 GB
    /// can report a warning all day because of other apps, and putting tabs to sleep would not change that.
    pub share: u64,
}

impl Default for Rules {
    fn default() -> Self {
        Self { warning: 10 * 60, critical: 30, share: 25 }
    }
}

/// The one tab to put to sleep next, if any. Ask again once that has freed its memory. `memory` is what the
/// computer has, in megabytes.
///
/// A large tab goes before a small one that was left a little earlier, so that fewer tabs have to sleep.
pub fn next(tabs: &[TabUse], pressure: Pressure, memory: u64, rules: Rules) -> Option<u64> {
    let patience = match pressure {
        Pressure::Normal => return None,
        Pressure::Warning => rules.warning,
        Pressure::Critical => rules.critical,
    };
    let used: u64 = tabs.iter().map(|t| u64::from(t.megabytes)).sum();
    if pressure == Pressure::Warning && used * 100 <= memory * rules.share {
        return None;
    }
    tabs.iter()
        .filter(|t| !t.protected && t.idle >= patience)
        .max_by_key(|t| t.idle.saturating_mul(u64::from(t.megabytes.max(1))))
        .map(|t| t.id)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tab(id: u64, idle: u64, megabytes: u32) -> TabUse {
        TabUse { id, idle, megabytes, protected: false }
    }

    fn pick(tabs: &[TabUse], pressure: Pressure) -> Option<u64> {
        next(tabs, pressure, 1000, Rules::default())
    }

    #[test]
    fn nothing_sleeps_while_there_is_memory() {
        assert_eq!(pick(&[tab(1, 100_000, 2000)], Pressure::Normal), None);
        assert_eq!(pick(&[], Pressure::Critical), None);
    }

    #[test]
    fn a_warning_leaves_recent_tabs_alone() {
        let tabs = [tab(1, 599, 900), tab(2, 700, 50)];
        assert_eq!(pick(&tabs, Pressure::Warning), Some(2));
        assert_eq!(pick(&tabs[..1], Pressure::Warning), None);
        assert_eq!(pick(&tabs, Pressure::Critical), Some(1));
        assert_eq!(pick(&[tab(1, 29, 900)], Pressure::Critical), None);
    }

    #[test]
    fn a_warning_is_ignored_while_the_tabs_are_small() {
        let tabs = [tab(1, 5000, 150), tab(2, 5000, 100)];
        assert_eq!(pick(&tabs, Pressure::Warning), None);
        assert_eq!(pick(&tabs, Pressure::Critical), Some(1));
        assert_eq!(pick(&[tabs[0], tab(2, 5000, 101)], Pressure::Warning), Some(1));
    }

    #[test]
    fn large_and_old_go_first() {
        assert_eq!(pick(&[tab(1, 1200, 60), tab(2, 900, 800)], Pressure::Warning), Some(2));
        assert_eq!(pick(&[tab(1, 1200, 200), tab(2, 900, 200)], Pressure::Warning), Some(1));
        // An unknown size still counts for something.
        assert_eq!(pick(&[tab(1, 1200, 0), tab(2, 900, 0)], Pressure::Critical), Some(1));
    }

    #[test]
    fn protected_tabs_never_sleep() {
        let playing = TabUse { protected: true, ..tab(1, 90_000, 4000) };
        assert_eq!(pick(&[playing], Pressure::Critical), None);
        assert_eq!(pick(&[playing, tab(2, 60, 40)], Pressure::Critical), Some(2));
    }
}
