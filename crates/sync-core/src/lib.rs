//! What the browser and the sync server share. The plan and the reasons are in docs/15-sync.md.

pub mod api;
pub mod client;
pub mod feedback;
pub mod keys;
pub mod password;
pub mod place;
pub mod record;
pub mod replica;
pub mod request;

pub use opaque_ke;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Error {
    /// Changed, cut, or sealed for something else.
    Sealed,
    /// Not in a form this version knows.
    Format,
    /// Does not fit into a record.
    TooLarge,
    /// The password or the recovery code is wrong.
    Password,
    /// Too short, see `password::MIN`.
    WeakPassword,
    /// What the server has is not what the devices sent it: something is missing, old or made up.
    Tampered,
    /// What the server said, see `api::Problem`.
    Server(api::Problem),
    /// Not reached.
    Offline,
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for Error {}

pub type Result<T> = std::result::Result<T, Error>;

/// From the system's random numbers. Without those nothing here is safe, so there is no going on.
pub fn random<const N: usize>() -> [u8; N] {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).expect("the system has random numbers");
    bytes
}
