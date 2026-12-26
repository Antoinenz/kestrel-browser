//! Platform-independent browser logic. No Apple types and no networking: the app does the
//! fetching, this crate decides what to fetch and what the answer means.

pub mod address;
pub mod bangs;
pub mod disk;
pub mod history;
pub mod import;
pub mod omnibox;
pub mod safari;
pub mod search;
pub mod sleep;
pub mod store;
pub mod tabs;
pub mod text;

pub use rusqlite::Error as StoreError;
