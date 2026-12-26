//! The tabs of one window: their order, which one is selected, and what happens when one closes. The app
//! keeps the web views and finds them by tab id.

/// Tabs that can be opened again, per window.
const REMEMBERED: usize = 50;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Tab {
    pub id: u64,
    /// Empty for the new tab page.
    pub url: String,
    pub title: String,
    pub pinned: bool,
    /// The tab whose link opened this one, until the user goes somewhere else by hand.
    opener: Option<u64>,
}

/// Where a new tab goes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Place {
    /// After all others, for a tab the user asks for.
    End,
    /// Beside the tab whose link opened it, after others that came from there.
    From(u64),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Closed {
    pub tab: Tab,
    index: usize,
}

/// Pinned tabs always come first. One tab is selected as long as there is any.
#[derive(Debug, Default)]
pub struct Tabs {
    list: Vec<Tab>,
    selected: usize,
    closed: Vec<Closed>,
}

impl Tabs {
    /// The tabs of a window that was saved.
    pub fn restore(saved: impl IntoIterator<Item = (u64, String, String, bool)>, selected: Option<u64>) -> Self {
        let mut list: Vec<Tab> =
            saved.into_iter().map(|(id, url, title, pinned)| Tab { id, url, title, pinned, opener: None }).collect();
        list.sort_by_key(|t| !t.pinned);
        let index = selected.and_then(|id| list.iter().position(|t| t.id == id)).unwrap_or(0);
        Self { list, selected: index, closed: Vec::new() }
    }

    pub fn list(&self) -> &[Tab] {
        &self.list
    }

    pub fn selected(&self) -> Option<&Tab> {
        self.list.get(self.selected)
    }

    /// Adds a tab. `id` must be new.
    pub fn open(&mut self, id: u64, url: &str, place: Place, select: bool) {
        let opener = match place {
            Place::From(from) if self.index(from).is_some() => Some(from),
            _ => None,
        };
        let index = opener.map_or(self.list.len(), |from| self.after_children(from));
        self.insert(index, Tab { id, url: url.to_owned(), title: String::new(), pinned: false, opener }, select);
    }

    /// The user picks a tab. Closing a tab then no longer leads back to the one that opened it.
    pub fn select(&mut self, id: u64) {
        let Some(index) = self.index(id) else { return };
        if index != self.selected {
            self.forget_openers();
            self.selected = index;
        }
    }

    /// The next or previous tab, going round at the ends.
    pub fn step(&mut self, by: isize) {
        if let Some(count) = isize::try_from(self.list.len()).ok().filter(|n| *n > 0) {
            let index = (self.selected as isize + by).rem_euclid(count);
            self.select(self.list[index as usize].id);
        }
    }

    pub fn update(&mut self, id: u64, url: &str, title: &str) {
        if let Some(index) = self.index(id) {
            let tab = &mut self.list[index];
            url.clone_into(&mut tab.url);
            title.clone_into(&mut tab.title);
        }
    }

    /// Closes a tab. If it was selected, the next one is, in this order: another tab opened from the same
    /// place, the tab that opened it, the one to the right, the one to the left.
    pub fn close(&mut self, id: u64) {
        let Some(index) = self.index(id) else { return };
        let next = if index == self.selected { self.after_closing(index) } else { Some(self.list[self.selected].id) };
        let tab = self.list.remove(index);
        // Tabs it opened now belong to the one that opened it.
        for child in self.list.iter_mut().filter(|t| t.opener == Some(id)) {
            child.opener = tab.opener;
        }
        self.selected = next.and_then(|id| self.index(id)).unwrap_or(0);
        if !tab.url.is_empty() {
            self.closed.push(Closed { tab, index });
            if self.closed.len() > REMEMBERED {
                self.closed.remove(0);
            }
        }
    }

    /// Opens the tab that was closed last, where it was, and selects it. Returns its id, which is the old one.
    pub fn reopen(&mut self) -> Option<u64> {
        let last = self.closed.last()?.tab.id;
        self.reopen_one(last).then_some(last)
    }

    /// The same for any of those that are remembered. False if this one is not.
    pub fn reopen_one(&mut self, id: u64) -> bool {
        let Some(at) = self.closed.iter().position(|c| c.tab.id == id) else { return false };
        let Closed { mut tab, index } = self.closed.remove(at);
        tab.opener = None;
        self.insert(index, tab, true);
        true
    }

    /// Moves a tab to a place in the list. Pinned and other tabs do not mix.
    pub fn move_to(&mut self, id: u64, to: usize) {
        let Some(from) = self.index(id) else { return };
        let selected = self.list[self.selected].id;
        let tab = self.list.remove(from);
        let to = self.allowed(&tab, to);
        self.list.insert(to, tab);
        self.selected = self.index(selected).unwrap_or(0);
    }

    /// A tab that is pinned goes after the other pinned ones, and one that no longer is goes in front of the rest.
    pub fn pin(&mut self, id: u64, pinned: bool) {
        let Some(index) = self.index(id) else { return };
        if self.list[index].pinned != pinned {
            self.list[index].pinned = pinned;
            let border = self.list.iter().filter(|t| t.pinned && t.id != id).count();
            self.move_to(id, border);
        }
    }

    fn index(&self, id: u64) -> Option<usize> {
        self.list.iter().position(|t| t.id == id)
    }

    fn insert(&mut self, index: usize, tab: Tab, select: bool) {
        let (id, by_hand) = (tab.id, tab.opener.is_none());
        let selected = self.selected().map(|t| t.id);
        let index = self.allowed(&tab, index);
        self.list.insert(index, tab);
        if select && by_hand {
            self.forget_openers();
        }
        self.selected = if select { Some(id) } else { selected }.and_then(|id| self.index(id)).unwrap_or(0);
    }

    /// The nearest place where this tab may be, given that it is not in the list now.
    fn allowed(&self, tab: &Tab, index: usize) -> usize {
        let border = self.list.iter().filter(|t| t.pinned).count();
        if tab.pinned { index.min(border) } else { index.clamp(border, self.list.len()) }
    }

    /// Behind the tab and those directly after it that it opened.
    fn after_children(&self, id: u64) -> usize {
        let start = self.index(id).map_or(self.list.len(), |i| i + 1);
        start + self.list[start..].iter().take_while(|t| t.opener == Some(id)).count()
    }

    fn after_closing(&self, index: usize) -> Option<u64> {
        let right = self.list.get(index + 1);
        let left = index.checked_sub(1).map(|i| &self.list[i]);
        if let Some(opener) = self.list[index].opener {
            let sibling = [right, left].into_iter().flatten().find(|t| t.opener == Some(opener));
            return Some(sibling.map_or(opener, |t| t.id));
        }
        right.or(left).map(|t| t.id)
    }

    fn forget_openers(&mut self) {
        for tab in &mut self.list {
            tab.opener = None;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Tabs 1 to `count`, with the last one selected.
    fn tabs(count: u64) -> Tabs {
        let mut tabs = Tabs::default();
        for id in 1..=count {
            tabs.open(id, &format!("https://example.com/{id}"), Place::End, true);
        }
        tabs
    }

    #[track_caller]
    fn check(tabs: &Tabs, order: &[u64], selected: u64) {
        let ids: Vec<u64> = tabs.list().iter().map(|t| t.id).collect();
        assert_eq!((ids.as_slice(), tabs.selected().map(|t| t.id)), (order, Some(selected)));
    }

    #[test]
    fn new_tabs_go_to_the_end() {
        let mut t = tabs(3);
        check(&t, &[1, 2, 3], 3);
        t.select(1);
        t.open(4, "", Place::End, true);
        check(&t, &[1, 2, 3, 4], 4);
    }

    #[test]
    fn links_open_beside_their_page_in_order() {
        let mut t = tabs(3);
        t.select(1);
        t.open(4, "a", Place::From(1), false);
        t.open(5, "b", Place::From(1), false);
        check(&t, &[1, 4, 5, 2, 3], 1);
        t.open(6, "c", Place::From(99), false);
        check(&t, &[1, 4, 5, 2, 3, 6], 1);
    }

    #[test]
    fn closing_goes_through_opened_links_and_then_back() {
        let mut t = tabs(3);
        t.select(1);
        t.open(4, "a", Place::From(1), true);
        t.open(5, "b", Place::From(1), false);
        check(&t, &[1, 4, 5, 2, 3], 4);
        t.close(4);
        check(&t, &[1, 5, 2, 3], 5);
        t.close(5);
        check(&t, &[1, 2, 3], 1);
    }

    #[test]
    fn closing_after_picking_a_tab_goes_right_then_left() {
        let mut t = tabs(3);
        t.open(4, "a", Place::From(1), false);
        t.select(4);
        t.close(4);
        check(&t, &[1, 2, 3], 2);
        t.select(3);
        t.close(3);
        check(&t, &[1, 2], 2);
    }

    #[test]
    fn closing_another_tab_keeps_the_selection() {
        let mut t = tabs(4);
        t.select(3);
        t.close(1);
        check(&t, &[2, 3, 4], 3);
        t.close(4);
        check(&t, &[2, 3], 3);
        t.close(99);
        check(&t, &[2, 3], 3);
    }

    #[test]
    fn the_last_tab_can_close() {
        let mut t = tabs(1);
        t.close(1);
        assert!(t.selected().is_none() && t.list().is_empty());
        t.step(1);
        assert_eq!(t.reopen(), Some(1));
        check(&t, &[1], 1);
    }

    #[test]
    fn links_of_a_closed_tab_lead_back_to_its_opener() {
        let mut t = tabs(2);
        t.select(1);
        t.open(3, "a", Place::From(1), true);
        t.open(4, "b", Place::From(3), true);
        check(&t, &[1, 3, 4, 2], 4);
        t.close(3);
        t.close(4);
        check(&t, &[1, 2], 1);
    }

    #[test]
    fn closed_tabs_come_back_where_they_were() {
        let mut t = tabs(4);
        t.close(2);
        t.close(3);
        assert_eq!(t.reopen(), Some(3));
        check(&t, &[1, 3, 4], 3);
        assert_eq!(t.reopen(), Some(2));
        check(&t, &[1, 2, 3, 4], 2);
        assert_eq!(t.reopen(), None);
    }

    #[test]
    fn any_closed_tab_can_come_back() {
        let mut t = tabs(4);
        t.close(2);
        t.close(3);
        assert!(t.reopen_one(2) && !t.reopen_one(2) && !t.reopen_one(4));
        check(&t, &[1, 2, 4], 2);
        assert_eq!((t.reopen(), t.reopen()), (Some(3), None));
    }

    #[test]
    fn empty_tabs_are_not_worth_reopening() {
        let mut t = tabs(1);
        t.open(2, "", Place::End, true);
        t.close(2);
        assert_eq!(t.reopen(), None);
        for id in 10..100 {
            t.open(id, "a", Place::End, true);
            t.close(id);
        }
        assert_eq!((0..100).filter_map(|_| t.reopen()).count(), REMEMBERED);
    }

    #[test]
    fn a_saved_window_comes_back() {
        let saved = [(4, false), (2, true), (9, false)].map(|(id, pinned)| (id, "a".into(), "b".into(), pinned));
        check(&Tabs::restore(saved.clone(), Some(9)), &[2, 4, 9], 9);
        check(&Tabs::restore(saved, Some(5)), &[2, 4, 9], 2);
        assert!(Tabs::restore([], Some(1)).selected().is_none());
    }

    #[test]
    fn stepping_goes_round() {
        let mut t = tabs(3);
        t.step(1);
        check(&t, &[1, 2, 3], 1);
        t.step(-1);
        check(&t, &[1, 2, 3], 3);
        t.step(-2);
        check(&t, &[1, 2, 3], 1);
    }

    #[test]
    fn pinned_tabs_stay_in_front() {
        let mut t = tabs(4);
        t.pin(3, true);
        check(&t, &[3, 1, 2, 4], 4);
        t.pin(4, true);
        check(&t, &[3, 4, 1, 2], 4);
        t.move_to(4, 3);
        check(&t, &[3, 4, 1, 2], 4);
        t.move_to(2, 0);
        check(&t, &[3, 4, 2, 1], 4);
        t.open(5, "a", Place::From(3), false);
        check(&t, &[3, 4, 5, 2, 1], 4);
        t.pin(3, false);
        check(&t, &[4, 3, 5, 2, 1], 4);
        t.close(4);
        assert_eq!(t.reopen(), Some(4));
        check(&t, &[4, 3, 5, 2, 1], 4);
    }

    #[test]
    fn moving_keeps_the_selection() {
        let mut t = tabs(4);
        t.select(2);
        t.move_to(2, 3);
        check(&t, &[1, 3, 4, 2], 2);
        t.move_to(1, 99);
        check(&t, &[3, 4, 2, 1], 2);
    }
}
