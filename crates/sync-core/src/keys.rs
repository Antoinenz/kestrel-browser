//! The account key, what is made from it, and everything it seals.

use crate::{Error, Result, api::Id, random};
use chacha20poly1305::{
    KeyInit, XChaCha20Poly1305,
    aead::{Aead, Payload},
};
use data_encoding::{Encoding, Specification};
use ed25519_dalek::SigningKey;
use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use sha2::{Digest, Sha256};
use std::sync::LazyLock;
use zeroize::Zeroizing;

pub type Key = Zeroizing<[u8; 32]>;

/// The first byte of everything sealed. Another one means another way of sealing.
const VERSION: u8 = 1;
const NONCE: usize = 24;
/// What sealing adds: version, nonce and tag.
pub const EXTRA: usize = 1 + NONCE + 16;
pub const SMALLEST: usize = 256;
pub const LARGEST: usize = 64 * 1024;

/// One key per purpose. `secret` has to be random already, not a password.
pub fn derive(secret: &[u8], purpose: &str) -> Key {
    let mut key = Key::default();
    let info = format!("browser sync 1 {purpose}");
    Hkdf::<Sha256>::new(None, secret).expand(info.as_bytes(), &mut *key).expect("32 bytes are not too many");
    key
}

pub fn mac(key: &Key, parts: &[&[u8]]) -> [u8; 32] {
    let mut mac = <Hmac<Sha256> as KeyInit>::new_from_slice(&key[..]).expect("any length is fine");
    for part in parts {
        // With the lengths, so that no two lists look the same.
        mac.update(&(part.len() as u64).to_be_bytes());
        mac.update(part);
    }
    mac.finalize().into_bytes().into()
}

/// `about` is not hidden and not sent along. Opening needs the same.
pub fn seal(key: &Key, about: &[u8], plain: &[u8]) -> Vec<u8> {
    let nonce: [u8; NONCE] = random();
    let cipher = XChaCha20Poly1305::new((&**key).into());
    let sealed = cipher.encrypt((&nonce).into(), Payload { msg: plain, aad: about }).expect("not gigabytes");
    [&[VERSION][..], &nonce, &sealed].concat()
}

pub fn open(key: &Key, about: &[u8], sealed: &[u8]) -> Result<Zeroizing<Vec<u8>>> {
    if sealed.len() < EXTRA {
        return Err(Error::Sealed);
    }
    if sealed[0] != VERSION {
        return Err(Error::Format);
    }
    let (nonce, sealed) = sealed[1..].split_at(NONCE);
    let nonce: &[u8; NONCE] = nonce.try_into().expect("split there");
    let cipher = XChaCha20Poly1305::new((&**key).into());
    let plain = cipher.decrypt(nonce.into(), Payload { msg: sealed, aad: about });
    plain.map(Zeroizing::new).map_err(|_| Error::Sealed)
}

/// Fills up to one of a few sizes, `extra` included: a one bit, then zeros (ISO 7816-4).
pub fn pad(plain: &mut Vec<u8>, extra: usize, largest: usize) -> Result<()> {
    let size = (plain.len() + 1 + extra).max(SMALLEST).next_power_of_two();
    if size > largest {
        return Err(Error::TooLarge);
    }
    plain.push(0x80);
    plain.resize(size - extra, 0);
    Ok(())
}

pub fn unpad(plain: &[u8]) -> Result<&[u8]> {
    let end = plain.iter().rposition(|b| *b != 0).ok_or(Error::Format)?;
    if plain[end] == 0x80 { Ok(&plain[..end]) } else { Err(Error::Format) }
}

/// What can open the account key. Each has its own key from its own secret.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Wrap {
    Password,
    Recovery,
    Passkey,
}

/// The account key of one epoch, with the keys for each purpose.
#[derive(Clone)]
pub struct Keys {
    pub account: Id,
    /// Counts up when the account key is replaced.
    pub epoch: u32,
    main: Key,
    record: Key,
    id: Key,
    head: Key,
    name: Key,
}

impl Keys {
    pub fn new(account: Id, epoch: u32) -> Self {
        Self::from(account, epoch, Zeroizing::new(random()))
    }

    /// With the account key that the device has kept.
    pub fn from(account: Id, epoch: u32, main: Key) -> Self {
        let key = |purpose| derive(&main[..], purpose);
        Self {
            account,
            epoch,
            record: key("records"),
            id: key("record ids"),
            head: key("heads"),
            name: key("names"),
            main,
        }
    }

    /// For the keychain.
    pub fn main(&self) -> &Key {
        &self.main
    }

    fn about(&self, what: &str, id: &[u8], version: u64) -> Vec<u8> {
        // Only `id` differs in length, and never for the same `what`.
        [what.as_bytes(), &[0], &self.account.0, &self.epoch.to_be_bytes(), &version.to_be_bytes(), id].concat()
    }

    /// `secret` is OPAQUE's export key, a recovery code or the output of a passkey's PRF.
    pub fn wrap(&self, with: Wrap, secret: &[u8]) -> Vec<u8> {
        let what = format!("wrap {with:?}");
        seal(&derive(secret, &what), &self.about(&what, &[], 0), &self.main[..])
    }

    pub fn unwrap(account: Id, epoch: u32, with: Wrap, secret: &[u8], wrapped: &[u8]) -> Result<Self> {
        let what = format!("wrap {with:?}");
        // Only for `about`, which does not depend on the key.
        let empty = Self::from(account, epoch, Key::default());
        let main = open(&derive(secret, &what), &empty.about(&what, &[], 0), wrapped)?;
        Ok(Self::from(account, epoch, Zeroizing::new(main[..].try_into().map_err(|_| Error::Format)?)))
    }

    /// The same on every device, and random to the server.
    pub fn record_id(&self, kind: &str, name: &[String]) -> Id {
        let parts: Vec<&[u8]> = [kind].into_iter().chain(name.iter().map(String::as_str)).map(str::as_bytes).collect();
        Id(mac(&self.id, &parts)[..16].try_into().expect("16 of 32"))
    }

    pub fn seal_record(&self, id: Id, version: u64, mut plain: Vec<u8>) -> Result<Vec<u8>> {
        pad(&mut plain, EXTRA, LARGEST)?;
        Ok(seal(&self.record, &self.about("record", &id.0, version), &plain))
    }

    pub fn open_record(&self, id: Id, version: u64, sealed: &[u8]) -> Result<Zeroizing<Vec<u8>>> {
        let mut plain = open(&self.record, &self.about("record", &id.0, version), sealed)?;
        let length = unpad(&plain)?.len();
        plain.truncate(length);
        Ok(plain)
    }

    /// What all records together look like after a change, and when that was (seconds since 1970).
    pub fn seal_head(&self, version: u64, digest: [u8; 32], time: u64) -> Vec<u8> {
        seal(&self.head, &self.about("head", &[], version), &[&digest[..], &time.to_be_bytes()].concat())
    }

    pub fn open_head(&self, version: u64, sealed: &[u8]) -> Result<([u8; 32], u64)> {
        let plain = open(&self.head, &self.about("head", &[], version), sealed)?;
        let (digest, time) = plain.split_first_chunk().ok_or(Error::Format)?;
        Ok((*digest, u64::from_be_bytes(time.try_into().map_err(|_| Error::Format)?)))
    }

    /// The name of a device or passkey, bound to its public key or id.
    pub fn seal_name(&self, of: &[u8], name: &str) -> Vec<u8> {
        let mut plain: Vec<u8> = name.chars().take(100).collect::<String>().into();
        pad(&mut plain, EXTRA, LARGEST).expect("100 characters fit");
        seal(&self.name, &self.about("name", of, 0), &plain)
    }

    pub fn open_name(&self, of: &[u8], sealed: &[u8]) -> Result<String> {
        let plain = open(&self.name, &self.about("name", of, 0), sealed)?;
        String::from_utf8(unpad(&plain)?.to_vec()).map_err(|_| Error::Format)
    }
}

/// Printed or saved by the user. Opens the account without password and second factor.
pub struct RecoveryCode(Zeroizing<[u8; 20]>);

/// Crockford's: no letters that look like a digit, or like each other.
static BASE32: LazyLock<Encoding> = LazyLock::new(|| {
    let mut spec = Specification::new();
    spec.symbols.push_str("0123456789ABCDEFGHJKMNPQRSTVWXYZ");
    spec.encoding().expect("32 different symbols")
});

impl RecoveryCode {
    pub fn new() -> Self {
        Self(Zeroizing::new(random()))
    }

    /// Nine groups of four. The last one catches typing mistakes.
    pub fn text(&self) -> Zeroizing<String> {
        let all = self.symbols();
        Zeroizing::new(
            all.as_bytes().chunks(4).map(|c| str::from_utf8(c).expect("ASCII")).collect::<Vec<_>>().join("-"),
        )
    }

    fn symbols(&self) -> Zeroizing<String> {
        let check = Sha256::digest(&self.0[..]);
        Zeroizing::new(BASE32.encode(&self.0[..]) + &BASE32.encode(&check[..5])[..4])
    }

    /// As typed: in any case, with or without dashes and spaces.
    pub fn read(text: &str) -> Result<Self> {
        let typed = text.chars().filter(|c| !c.is_whitespace() && *c != '-').map(|c| match c.to_ascii_uppercase() {
            'O' => '0',
            'I' | 'L' => '1',
            c => c,
        });
        let typed = Zeroizing::new(typed.collect::<String>());
        let bytes = typed.get(..32).and_then(|t| BASE32.decode(t.as_bytes()).ok()).map(Zeroizing::new);
        let code = Self(Zeroizing::new(bytes.and_then(|b| b[..].try_into().ok()).ok_or(Error::Password)?));
        if *code.symbols() == *typed { Ok(code) } else { Err(Error::Password) }
    }

    /// For `Keys::wrap`.
    pub fn secret(&self) -> &[u8] {
        &self.0[..]
    }

    /// Signs the sign-in. The server knows the public half.
    pub fn signer(&self) -> SigningKey {
        SigningKey::from_bytes(&derive(&self.0[..], "recovery sign-in"))
    }
}

impl Default for RecoveryCode {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use data_encoding::HEXLOWER_PERMISSIVE as HEX;

    fn hex(text: &str) -> Vec<u8> {
        HEX.decode(text.replace([' ', '\n'], "").as_bytes()).unwrap()
    }

    #[test]
    fn xchacha_follows_the_draft() {
        // draft-irtf-cfrg-xchacha-03, A.3.1.
        let key = hex("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f");
        let nonce = hex("404142434445464748494a4b4c4d4e4f5051525354555657");
        let about = hex("50515253c0c1c2c3c4c5c6c7");
        let sealed =
            hex("bd6d179d3e83d43b9576579493c0e939572a1700252bfaccbed2902c21396cbb731c7f1b0b4aa6440bf3a82f4eda7e39
             ae64c6708c54c216cb96b72e1213b4522f8c9ba40db5d945b11b69b982c1bb9e3f3fac2bc369488f76b2383565d3fff9
             21f9664c97637da9768812f615c68b13b52ec0875924c1c7987947deafd8780acf49");
        let key = Zeroizing::new(key.try_into().unwrap());
        let plain = open(&key, &about, &[&[1][..], &nonce, &sealed].concat()).unwrap();
        assert!(plain.starts_with(b"Ladies and Gentlemen of the class of '99: If I could offer you only one tip"));
    }

    #[test]
    fn hkdf_follows_rfc_5869() {
        let mut out = [0; 42];
        let info = hex("f0f1f2f3f4f5f6f7f8f9");
        Hkdf::<Sha256>::new(Some(&hex("000102030405060708090a0b0c")), &[0x0b; 22]).expand(&info, &mut out).unwrap();
        let expected = "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865";
        assert_eq!(out[..], hex(expected));
    }

    #[test]
    fn a_change_to_any_byte_is_noticed() {
        let keys = Keys::new(Id(random()), 1);
        let id = keys.record_id("page", &["https://a.nz/".into()]);
        let sealed = keys.seal_record(id, 7, b"Birds".to_vec()).unwrap();
        assert_eq!(keys.open_record(id, 7, &sealed).unwrap()[..], b"Birds"[..]);
        for at in 0..sealed.len() {
            for bit in [1, 0x80] {
                let mut changed = sealed.clone();
                changed[at] ^= bit;
                assert!(keys.open_record(id, 7, &changed).is_err(), "byte {at}");
            }
            assert!(keys.open_record(id, 7, &sealed[..at]).is_err());
        }
        assert!(keys.open_record(id, 7, &[&sealed[..], &[0]].concat()).is_err());
    }

    #[test]
    fn a_record_opens_only_in_its_place() {
        let keys = Keys::new(Id([1; 16]), 1);
        let id = Id([5; 16]);
        let sealed = keys.seal_record(id, 7, b"Birds".to_vec()).unwrap();
        let other = |account, epoch| Keys::from(Id([account; 16]), epoch, keys.main().clone());
        assert!(other(1, 1).open_record(id, 7, &sealed).is_ok());
        assert_eq!(other(2, 1).open_record(id, 7, &sealed), Err(Error::Sealed), "another account");
        assert_eq!(other(1, 2).open_record(id, 7, &sealed), Err(Error::Sealed), "another epoch");
        assert_eq!(keys.open_record(Id([6; 16]), 7, &sealed), Err(Error::Sealed), "another record");
        assert_eq!(keys.open_record(id, 8, &sealed), Err(Error::Sealed), "another version");
        assert!(keys.open_head(7, &sealed).is_err() && keys.open_name(&id.0, &sealed).is_err());
        assert!(Keys::new(Id([1; 16]), 1).open_record(id, 7, &sealed).is_err(), "another key");
        assert_eq!(keys.open_record(id, 7, &[&[2], &sealed[1..]].concat()), Err(Error::Format), "a newer way");
    }

    #[test]
    fn sizes_come_in_steps() {
        let keys = Keys::new(Id([1; 16]), 1);
        let size = |length| keys.seal_record(Id([1; 16]), 1, vec![0; length]).map(|s| s.len());
        assert_eq!((size(0), size(214)), (Ok(256), Ok(256)));
        assert_eq!((size(215), size(470)), (Ok(512), Ok(512)));
        assert_eq!((size(LARGEST - EXTRA - 1), size(LARGEST - EXTRA)), (Ok(LARGEST), Err(Error::TooLarge)));
        // Zeros and marks at the end are the text's own.
        for plain in [&b""[..], &[0, 0], &[0x80], &[0x80, 0]] {
            let sealed = keys.seal_record(Id([1; 16]), 1, plain.to_vec()).unwrap();
            assert_eq!(keys.open_record(Id([1; 16]), 1, &sealed).unwrap()[..], *plain);
        }
        assert!(unpad(&[0, 0]).is_err() && unpad(&[]).is_err() && unpad(&[1, 0]).is_err());
    }

    #[test]
    fn a_wrap_opens_with_its_own_secret_for_its_own_account() {
        let (account, secret) = (Id([1; 16]), [7; 64]);
        let keys = Keys::new(account, 3);
        let wrapped = keys.wrap(Wrap::Password, &secret);
        let unwrap = |account, epoch, with, secret: &[u8]| {
            Keys::unwrap(account, epoch, with, secret, &wrapped).map(|k| k.main().clone()).ok()
        };
        assert_eq!(unwrap(account, 3, Wrap::Password, &secret).as_ref(), Some(keys.main()));
        assert_eq!(unwrap(Id([2; 16]), 3, Wrap::Password, &secret), None);
        assert_eq!(unwrap(account, 2, Wrap::Password, &secret), None);
        assert_eq!(unwrap(account, 3, Wrap::Recovery, &secret), None);
        assert_eq!(unwrap(account, 3, Wrap::Password, &[8; 64]), None);
    }

    #[test]
    fn names_of_records_do_not_run_into_each_other() {
        let keys = Keys::new(Id([1; 16]), 1);
        let id =
            |kind: &str, name: &[&str]| keys.record_id(kind, &name.iter().map(|n| n.to_string()).collect::<Vec<_>>());
        assert_eq!(id("page", &["a", "b"]), id("page", &["a", "b"]));
        let all = [id("page", &["a", "b"]), id("page", &["ab"]), id("page", &["ab", ""]), id("pagea", &["b"])];
        assert!((1..all.len()).all(|i| !all[..i].contains(&all[i])));
        assert_ne!(Keys::new(Id([1; 16]), 1).record_id("page", &["ab".into()]), all[1], "another account key");
    }

    #[test]
    fn recovery_codes_survive_being_typed() {
        let code = RecoveryCode::new();
        let text = code.text();
        assert_eq!((text.len(), text.matches('-').count()), (44, 8));
        for typed in [text.to_lowercase(), text.replace('-', " "), text.replace('0', "o").replace('1', "l")] {
            assert_eq!(RecoveryCode::read(&typed).unwrap().secret(), code.secret());
        }
        // Another letter anywhere, two swapped, or one missing.
        for at in (0..text.len()).filter(|at| at % 5 != 4) {
            let mut wrong = text.to_string();
            let other = if &text[at..=at] == "7" { "8" } else { "7" };
            wrong.replace_range(at..=at, other);
            assert!(RecoveryCode::read(&wrong).is_err(), "{wrong} for {}", *text);
            wrong.replace_range(at..=at, "");
            assert!(RecoveryCode::read(&wrong).is_err());
        }
        assert!(RecoveryCode::read("").is_err() && RecoveryCode::read("ééééééééééééééééééé").is_err());
    }

    #[test]
    fn heads_and_names_come_back() {
        let keys = Keys::new(Id([1; 16]), 1);
        assert_eq!(keys.open_head(4, &keys.seal_head(4, [9; 32], 1_700_000_000)).unwrap(), ([9; 32], 1_700_000_000));
        assert!(keys.open_head(5, &keys.seal_head(4, [9; 32], 1)).is_err());
        let name = keys.seal_name(&[1; 32], "Māui's Mac 🪁");
        assert_eq!(keys.open_name(&[1; 32], &name).unwrap(), "Māui's Mac 🪁");
        assert!(keys.open_name(&[2; 32], &name).is_err());
        assert_eq!(keys.seal_name(&[], &"🪁".repeat(500)).len(), 512);
    }
}
