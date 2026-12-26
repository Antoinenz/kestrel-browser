//! Reports that only the owner can read: HPKE (RFC 9180) to a public key that is built into the app. The key exchange
//! is X-Wing, so that a report recorded today is still closed to a quantum computer.

use crate::{Error, Result, api::MAX_FEEDBACK, keys};
use hpke::{
    Deserializable, Kem as _, OpModeR, OpModeS, Serializable, aead::ChaCha20Poly1305, kdf::HkdfSha256, kem::XWing,
    single_shot_open, single_shot_seal,
};
use zeroize::Zeroizing;

const VERSION: u8 = 1;
const INFO: &[u8] = b"browser feedback 1";
/// Of what X-Wing sends along.
const EXCHANGE: usize = 1120;
const EXTRA: usize = 1 + EXCHANGE + 16;

/// What the user has written and agreed to send, word for word, and the pictures they have added.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Report {
    pub text: String,
    pub pictures: Vec<Vec<u8>>,
}

impl Report {
    /// The text and then the pictures, each after its length.
    pub fn pack(&self) -> Result<Vec<u8>> {
        let mut all = Vec::new();
        for part in [self.text.as_bytes()].into_iter().chain(self.pictures.iter().map(Vec::as_slice)) {
            all.extend(u32::try_from(part.len()).map_err(|_| Error::TooLarge)?.to_le_bytes());
            all.extend(part);
        }
        Ok(all)
    }

    pub fn unpack(mut all: &[u8]) -> Result<Self> {
        let mut parts = Vec::new();
        while let Some((length, rest)) = all.split_first_chunk::<4>() {
            let (part, rest) = rest.split_at_checked(u32::from_le_bytes(*length) as usize).ok_or(Error::Format)?;
            parts.push(part.to_vec());
            all = rest;
        }
        if parts.is_empty() || !all.is_empty() {
            return Err(Error::Format);
        }
        let text = String::from_utf8(parts.remove(0)).map_err(|_| Error::Format)?;
        Ok(Self { text, pictures: parts })
    }
}

/// The private key, for the owner's password manager, and the public one, for the app.
pub fn key_pair() -> (Zeroizing<Vec<u8>>, Vec<u8>) {
    let (private, public) = XWing::gen_keypair();
    (Zeroizing::new(private.to_bytes().to_vec()), public.to_bytes().to_vec())
}

pub fn seal(public: &[u8], report: &[u8]) -> Result<Vec<u8>> {
    let public = <XWing as hpke::Kem>::PublicKey::from_bytes(public).map_err(|_| Error::Format)?;
    let mut plain = report.to_vec();
    keys::pad(&mut plain, EXTRA, MAX_FEEDBACK)?;
    let (exchange, sealed) =
        single_shot_seal::<ChaCha20Poly1305, HkdfSha256, XWing>(&OpModeS::Base, &public, INFO, &plain, &[VERSION])
            .map_err(|_| Error::Format)?;
    Ok([&[VERSION][..], &exchange.to_bytes(), &sealed].concat())
}

pub fn open(private: &[u8], sealed: &[u8]) -> Result<Vec<u8>> {
    if sealed.len() < EXTRA {
        return Err(Error::Sealed);
    }
    if sealed[0] != VERSION {
        return Err(Error::Format);
    }
    let private = <XWing as hpke::Kem>::PrivateKey::from_bytes(private).map_err(|_| Error::Format)?;
    let (exchange, text) = sealed[1..].split_at(EXCHANGE);
    let exchange = <XWing as hpke::Kem>::EncappedKey::from_bytes(exchange).map_err(|_| Error::Sealed)?;
    let mode = OpModeR::Base;
    let plain =
        single_shot_open::<ChaCha20Poly1305, HkdfSha256, XWing>(&mode, &private, &exchange, INFO, text, &[VERSION])
            .map_err(|_| Error::Sealed)?;
    Ok(keys::unpad(&plain)?.to_vec())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_report_keeps_its_pictures() {
        let report = |pictures: &[&[u8]]| Report {
            text: "Tūī".into(),
            pictures: pictures.iter().map(|p| p.to_vec()).collect(),
        };
        for report in [report(&[]), report(&[b"one"]), report(&[b"one", b"", b"three"]), Report::default()] {
            let packed = report.pack().unwrap();
            assert_eq!(Report::unpack(&packed).unwrap(), report);
            for end in 1..packed.len() {
                // Cut between two pictures it is a report with fewer of them.
                assert_ne!(Report::unpack(&packed[..end]), Ok(report.clone()));
            }
        }
        assert_eq!(Report::unpack(b""), Err(Error::Format));
        assert_eq!(Report::unpack(&[255, 255, 255, 255, 1]), Err(Error::Format));
        assert_eq!(Report::unpack(&[1, 0, 0, 0, 0xff]), Err(Error::Format), "no text");
    }

    #[test]
    fn only_the_owner_reads_a_report() {
        let (private, public) = key_pair();
        let sealed = seal(&public, "The tūī tab is stuck".as_bytes()).unwrap();
        assert_eq!(sealed.len(), 2048, "in steps");
        assert_eq!(open(&private, &sealed).unwrap(), "The tūī tab is stuck".as_bytes());
        assert_eq!(open(&key_pair().0, &sealed), Err(Error::Sealed));
        for at in 0..sealed.len() {
            let mut changed = sealed.clone();
            changed[at] ^= 1;
            assert!(open(&private, &changed).is_err(), "byte {at}");
        }
        assert!(open(&private, &sealed[..EXTRA - 1]).is_err());
        assert_eq!(seal(&public, &vec![0; MAX_FEEDBACK]), Err(Error::TooLarge));
        assert_eq!(seal(b"no key", b""), Err(Error::Format));
    }
}
