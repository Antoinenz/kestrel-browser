//! What goes over the wire: JSON, always with POST, and bytes in it as base64.

use data_encoding::BASE64;
use serde::{Deserialize, Deserializer, Serialize, Serializer, de::Error as _};
use serde_json::Value;

/// In one push.
pub const MAX_RECORDS: usize = 1000;
/// Of records in one push, before base64.
pub const MAX_PUSH: usize = 4 << 20;
/// One report with its pictures, sealed.
pub const MAX_FEEDBACK: usize = 4 << 20;

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Bytes(pub Vec<u8>);

impl From<Vec<u8>> for Bytes {
    fn from(bytes: Vec<u8>) -> Self {
        Self(bytes)
    }
}

impl Serialize for Bytes {
    fn serialize<S: Serializer>(&self, to: S) -> Result<S::Ok, S::Error> {
        to.serialize_str(&BASE64.encode(&self.0))
    }
}

impl<'de> Deserialize<'de> for Bytes {
    fn deserialize<D: Deserializer<'de>>(from: D) -> Result<Self, D::Error> {
        let text = <std::borrow::Cow<str>>::deserialize(from)?;
        BASE64.decode(text.as_bytes()).map(Self).map_err(D::Error::custom)
    }
}

/// Of an account, a record or a sign-in that has begun. Random, or as good as that.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Id(pub [u8; 16]);

/// An Ed25519 public key. It is also what a device is known by.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct PublicKey(pub [u8; 32]);

/// SHA-256
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Hash(pub [u8; 32]);

macro_rules! as_base64 {
    ($($name:ident)*) => { $(
        impl Serialize for $name {
            fn serialize<S: Serializer>(&self, to: S) -> Result<S::Ok, S::Error> {
                to.serialize_str(&BASE64.encode(&self.0))
            }
        }

        impl<'de> Deserialize<'de> for $name {
            fn deserialize<D: Deserializer<'de>>(from: D) -> Result<Self, D::Error> {
                let bytes = Bytes::deserialize(from)?;
                bytes.0.try_into().map(Self).map_err(|_| D::Error::custom("wrong length"))
            }
        }
    )* };
}
as_base64!(Id PublicKey Hash);

/// Why the server did not do it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Problem {
    /// The request makes no sense.
    Bad,
    /// Wrong password, code or signature, or this device is signed out.
    SignIn,
    /// Needs a sign-in from the last minutes.
    Prove,
    /// There is something newer. Pull first.
    Behind,
    /// The server has forgotten what was removed since. Pull again from 0.
    Start,
    /// The account key was replaced. Sign in again.
    Epoch,
    /// No more room.
    Full,
    /// Too many tries.
    Slow,
    /// No new accounts, or not without an invitation.
    Closed,
    /// The server's own fault, or it is too old for this.
    #[serde(other)]
    Broken,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Failed {
    pub error: Problem,
}

#[derive(Debug, Default, Serialize, Deserialize)]
pub struct Empty {}

/// What a step gives for the next one.
#[derive(Debug, Serialize, Deserialize)]
pub struct Ticket {
    pub ticket: Id,
}

// MARK: Signing up and in

#[derive(Debug, Serialize, Deserialize)]
pub struct Email {
    pub email: String,
    /// If the server wants one.
    #[serde(default)]
    pub invitation: String,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct SignUpStart {
    pub ticket: Id,
    /// From the email.
    pub code: String,
    pub request: Bytes,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct SignUpReply {
    pub ticket: Id,
    pub account: Id,
    pub response: Bytes,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Recovery {
    /// The account key, wrapped with the recovery code.
    pub wrap: Bytes,
    pub key: PublicKey,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct SignUpFinish {
    pub ticket: Id,
    pub upload: Bytes,
    /// The account key, wrapped with the password.
    pub wrap: Bytes,
    pub recovery: Recovery,
    pub device: PublicKey,
    /// Sealed.
    pub name: Bytes,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct SignInStart {
    pub email: String,
    pub request: Bytes,
    pub device: PublicKey,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct SignInReply {
    pub ticket: Id,
    pub response: Bytes,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct SignInFinish {
    pub ticket: Id,
    pub finish: Bytes,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SignedIn {
    Done(Session),
    Second(Second),
}

/// The account key, wrapped with what was used to sign in.
#[derive(Debug, Serialize, Deserialize)]
pub struct Session {
    pub account: Id,
    pub epoch: u32,
    pub wrap: Bytes,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Second {
    pub ticket: Id,
    /// Whether a code from an app will do.
    pub code: bool,
    /// For `navigator.credentials.get` or macOS, if there are passkeys.
    pub passkey: Option<Value>,
}

/// One of the two.
#[derive(Debug, Serialize, Deserialize)]
pub struct SecondFinish {
    pub ticket: Id,
    pub code: Option<String>,
    pub passkey: Option<Value>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct RecoverStart {
    pub email: String,
    pub device: PublicKey,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct RecoverFinish {
    pub ticket: Id,
    /// By the recovery code's key, over `request::recovery`.
    pub signature: Bytes,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Device {
    pub device: PublicKey,
}

/// A question for a passkey, or its answer.
#[derive(Debug, Serialize, Deserialize)]
pub struct Passkey {
    pub ticket: Id,
    pub passkey: Value,
}

// MARK: The account

#[derive(Debug, Serialize, Deserialize)]
pub struct Message {
    pub message: Bytes,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct NewPassword {
    pub upload: Bytes,
    pub wrap: Bytes,
    /// Needed after using the old code, and with a new account key.
    pub recovery: Option<Recovery>,
    /// The next one finishes the change of the account key.
    pub epoch: u32,
    /// For a new account key: what the device had seen under the old one. If there is more by now, it would be lost.
    pub version: u64,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Epoch {
    pub epoch: u32,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Code {
    pub ticket: Id,
    pub code: String,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct TotpSecret {
    pub ticket: Id,
    /// In base32, as the apps want it.
    pub secret: String,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct NewPasskey {
    pub ticket: Id,
    pub passkey: Value,
    /// Sealed.
    pub name: Bytes,
    /// The account key, wrapped with the passkey's PRF. Without it, it is a second factor only.
    pub wrap: Option<Bytes>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct PasskeyId {
    pub id: Bytes,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Name {
    /// Sealed.
    pub name: Bytes,
}

/// Everything the server knows, apart from the records.
#[derive(Debug, Serialize, Deserialize)]
pub struct Info {
    pub email: String,
    pub epoch: u32,
    pub version: u64,
    pub records: u64,
    pub bytes: u64,
    pub max_bytes: u64,
    pub codes: bool,
    pub devices: Vec<DeviceInfo>,
    pub passkeys: Vec<PasskeyInfo>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct DeviceInfo {
    pub device: PublicKey,
    pub name: Bytes,
    /// Days since 1970.
    pub added: u32,
    pub seen: u32,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct PasskeyInfo {
    pub id: Bytes,
    pub name: Bytes,
    pub opens: bool,
}

// MARK: Records

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Sealed {
    pub id: Id,
    pub version: u64,
    /// Empty if it was removed.
    pub data: Bytes,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Pull {
    pub epoch: u32,
    /// What the device has already.
    pub since: u64,
    /// The last record of the part before.
    pub after: Option<(u64, Id)>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Pulled {
    pub version: u64,
    pub head: Bytes,
    pub records: Vec<Sealed>,
    pub more: bool,
}

/// All of it happens, or nothing.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Push {
    pub epoch: u32,
    /// One more than what the server has.
    pub version: u64,
    pub records: Vec<(Id, Bytes)>,
    pub removed: Vec<Id>,
    pub head: Bytes,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Feedback {
    pub sealed: Bytes,
}
