//! Signed requests, after RFC 9421 (HTTP message signatures) with Ed25519 and always the same parts.

use crate::{
    Result,
    api::{Id, PublicKey},
    random,
};
use data_encoding::BASE64;
use ed25519_dalek::{Signature, Signer, SigningKey, VerifyingKey};
use sha2::{Digest, Sha256};
use zeroize::Zeroizing;

/// Made on the device and never leaves it.
pub struct DeviceKey(SigningKey);

/// The headers of one request.
#[derive(Debug, Clone, Default)]
pub struct Signed {
    /// `Content-Digest`
    pub digest: String,
    /// `Signature-Input`
    pub input: String,
    /// `Signature`
    pub signature: String,
}

impl DeviceKey {
    pub fn new() -> Self {
        Self::from(&Zeroizing::new(random()))
    }

    pub fn from(secret: &[u8; 32]) -> Self {
        Self(SigningKey::from_bytes(secret))
    }

    /// For the keychain.
    pub fn secret(&self) -> Zeroizing<[u8; 32]> {
        Zeroizing::new(self.0.to_bytes())
    }

    pub fn public(&self) -> PublicKey {
        PublicKey(self.0.verifying_key().to_bytes())
    }

    /// `number` has to be higher than in the request before. The time in milliseconds will do.
    pub fn sign(&self, path: &str, body: &[u8], number: u64) -> Signed {
        let digest = digest(body);
        let params = params(&self.public(), number);
        let signature = self.0.sign(base(path, &digest, &params).as_bytes());
        let signature = format!("sig=:{}:", BASE64.encode(&signature.to_bytes()));
        Signed { digest, input: format!("sig={params}"), signature }
    }
}

impl Default for DeviceKey {
    fn default() -> Self {
        Self::new()
    }
}

fn digest(body: &[u8]) -> String {
    format!("sha-256=:{}:", BASE64.encode(&Sha256::digest(body)))
}

fn params(key: &PublicKey, number: u64) -> String {
    let key = BASE64.encode(&key.0);
    format!(r#"("@method" "@path" "content-digest");alg="ed25519";keyid="{key}";nonce="{number}""#)
}

fn base(path: &str, digest: &str, params: &str) -> String {
    format!("\"@method\": POST\n\"@path\": {path}\n\"content-digest\": {digest}\n\"@signature-params\": {params}")
}

/// Who signed it, and the number. Whether that device may do it, and has not used the number, is for the caller.
pub fn verify(path: &str, body: &[u8], signed: &Signed) -> Option<(PublicKey, u64)> {
    let key = signed.input.split("keyid=\"").nth(1)?.split('"').next()?;
    let key = PublicKey(BASE64.decode(key.as_bytes()).ok()?.try_into().ok()?);
    let number = signed.input.split("nonce=\"").nth(1)?.split('"').next()?.parse().ok()?;
    let params = params(&key, number);
    // Compared as a whole, so nothing else can be in there.
    if signed.input.strip_prefix("sig=")? != params || signed.digest != digest(body) {
        return None;
    }
    let signature = signed.signature.strip_prefix("sig=:")?.strip_suffix(':')?;
    let signature = Signature::from_slice(&BASE64.decode(signature.as_bytes()).ok()?).ok()?;
    let base = base(path, &signed.digest, &params);
    VerifyingKey::from_bytes(&key.0).ok()?.verify_strict(base.as_bytes(), &signature).ok()?;
    Some((key, number))
}

fn recovery(ticket: Id, device: &PublicKey) -> Vec<u8> {
    [b"browser sync 1 recovery", &ticket.0[..], &device.0].concat()
}

/// Shows that someone has the recovery code, for this device and this time only.
pub fn sign_recovery(signer: &SigningKey, ticket: Id, device: &PublicKey) -> Vec<u8> {
    signer.sign(&recovery(ticket, device)).to_bytes().to_vec()
}

pub fn verify_recovery(key: &PublicKey, ticket: Id, device: &PublicKey, signature: &[u8]) -> Result<()> {
    let wrong = |_| crate::Error::Password;
    let signature = Signature::from_slice(signature).map_err(wrong)?;
    let key = VerifyingKey::from_bytes(&key.0).map_err(wrong)?;
    key.verify_strict(&recovery(ticket, device), &signature).map_err(wrong)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ed25519_signs_as_in_rfc_9421() {
        // B.2.6. The key is in B.1.4, there in PEM.
        let secret = data_encoding::BASE64.decode(b"n4Ni+HpISpVObnQMW0wOhCKROaIKqKtW/2ZYb2p9KcU=").unwrap();
        let base = "\"date\": Tue, 20 Apr 2021 02:07:55 GMT\n\"@method\": POST\n\"@path\": /foo\n\
                    \"@authority\": example.com\n\"content-type\": application/json\n\"content-length\": 18\n\
                    \"@signature-params\": (\"date\" \"@method\" \"@path\" \"@authority\" \"content-type\" \
                    \"content-length\");created=1618884473;keyid=\"test-key-ed25519\"";
        let signature = SigningKey::from_bytes(&secret.try_into().unwrap()).sign(base.as_bytes());
        let expected = "wqcAqbmYJ2ji2glfAMaRy4gruYYnx2nEFN2HN6jrnDnQCK1u02Gb04v9EDgwUPiu4A0w6vuQv5lIp5WPpBKRCw==";
        assert_eq!(BASE64.encode(&signature.to_bytes()), expected);
    }

    #[test]
    fn only_what_was_signed_passes() {
        let key = DeviceKey::new();
        let signed = key.sign("/v1/pull", b"{}", 7);
        assert_eq!(verify("/v1/pull", b"{}", &signed), Some((key.public(), 7)));
        assert_eq!(verify("/v1/push", b"{}", &signed), None, "another path");
        assert_eq!(verify("/v1/pull", b"{ }", &signed), None, "another body");
        let change = |change: &dyn Fn(&mut Signed)| {
            let mut other = signed.clone();
            change(&mut other);
            verify("/v1/pull", b"{}", &other)
        };
        assert_eq!(change(&|s| s.input = s.input.replace("\"7\"", "\"8\"")), None, "another number");
        assert_eq!(change(&|s| s.input = s.input.replace("\"7\"", "\"07\"")), None);
        assert_eq!(change(&|s| s.input = s.input.replace(" \"@path\"", "")), None, "a part left out");
        let other = BASE64.encode(&DeviceKey::new().public().0);
        assert_eq!(change(&|s| s.input = s.input.replace(&BASE64.encode(&key.public().0), &other)), None);
        assert_eq!(verify("/v1/pull", b"{}", &Signed::default()), None);
        for at in 0..signed.signature.len() {
            assert_eq!(change(&|s| s.signature.replace_range(at..=at, "!")), None);
        }
    }

    #[test]
    fn a_recovery_is_for_one_device() {
        let signer = DeviceKey::new();
        let (device, other) = (DeviceKey::new().public(), DeviceKey::new().public());
        let signature = sign_recovery(&signer.0, Id([1; 16]), &device);
        assert!(verify_recovery(&signer.public(), Id([1; 16]), &device, &signature).is_ok());
        assert!(verify_recovery(&signer.public(), Id([1; 16]), &other, &signature).is_err());
        assert!(verify_recovery(&signer.public(), Id([2; 16]), &device, &signature).is_err());
        assert!(verify_recovery(&other, Id([1; 16]), &device, &signature).is_err());
        assert!(verify_recovery(&signer.public(), Id([1; 16]), &device, &[]).is_err());
    }
}
