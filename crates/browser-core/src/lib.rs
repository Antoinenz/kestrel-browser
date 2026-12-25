//! Platform-independent browser logic. No Apple types and no networking: the app does the
//! fetching, this crate decides what to fetch and what the answer means.

pub mod bangs;
pub mod history;
pub mod omnibox;
pub mod search;
pub mod sleep;
pub mod tabs;
pub mod text;
