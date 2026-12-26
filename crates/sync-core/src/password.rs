//! OPAQUE (RFC 9807): signing in with a password that the server never sees.

use crate::{Error, Result};
use argon2::{Algorithm, Argon2, Params, Version};
use opaque_ke::{
    CipherSuite, ClientLogin, ClientLoginFinishParameters, ClientRegistration, ClientRegistrationFinishParameters,
    CredentialResponse, Identifiers, RegistrationResponse, Ristretto255, TripleDh,
    errors::InternalError,
    generic_array::{ArrayLength, GenericArray},
    ksf::Ksf,
};
use rand_core_old::OsRng;
use unicode_normalization::UnicodeNormalization;
use zeroize::Zeroizing;

/// Characters. With the server's own secret and enough time, shorter ones could be guessed.
pub const MIN: usize = 12;

pub struct Suite;

impl CipherSuite for Suite {
    type OprfCs = Ristretto255;
    type KeyExchange = TripleDh<Ristretto255, sha2_old::Sha512>;
    type Ksf = Stretch;
}

/// Argon2id with 256 MiB. Fixed here, so that no server can ask for less.
#[derive(Default)]
pub struct Stretch;

impl Ksf for Stretch {
    fn hash<L: ArrayLength<u8>>(
        &self,
        input: GenericArray<u8, L>,
    ) -> std::result::Result<GenericArray<u8, L>, InternalError> {
        let mut out = GenericArray::default();
        let params = Params::new(256 * 1024, 3, 1, None).map_err(|_| InternalError::KsfError)?;
        // No salt, as in the RFC: the input is already different for every account.
        Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
            .hash_password_into(&input, &[0; 16], &mut out)
            .map_err(|_| InternalError::KsfError)?;
        Ok(out)
    }
}

/// The same password typed on another keyboard gives the same bytes (RFC 8265, OpaqueString).
fn prepare(password: &str) -> Zeroizing<String> {
    Zeroizing::new(password.nfc().map(|c| if c.is_whitespace() { ' ' } else { c }).collect())
}

/// What both sides mix into a sign-in: which device it is for.
pub fn context(device: &[u8; 32]) -> Vec<u8> {
    [b"browser sync 1 sign-in", &device[..]].concat()
}

/// Choosing a password, at sign-up or later.
pub struct Choose {
    password: Zeroizing<String>,
    state: ClientRegistration<Suite>,
}

pub struct Chosen {
    /// For the server.
    pub upload: Vec<u8>,
    /// For `Keys::wrap`. The server cannot know it.
    pub secret: Zeroizing<Vec<u8>>,
}

impl Choose {
    /// Gives the first message as well.
    pub fn start(password: &str) -> Result<(Self, Vec<u8>)> {
        let password = prepare(password);
        if password.chars().count() < MIN {
            return Err(Error::WeakPassword);
        }
        let start = ClientRegistration::start(&mut OsRng, password.as_bytes()).map_err(|_| Error::Password)?;
        Ok((Self { password, state: start.state }, start.message.serialize().to_vec()))
    }

    /// Takes about half a second and 256 MB.
    pub fn finish(self, response: &[u8]) -> Result<Chosen> {
        let response = RegistrationResponse::deserialize(response).map_err(|_| Error::Format)?;
        let params = ClientRegistrationFinishParameters::default();
        let done = self.state.finish(&mut OsRng, self.password.as_bytes(), response, params);
        let done = done.map_err(|_| Error::Format)?;
        Ok(Chosen { upload: done.message.serialize().to_vec(), secret: Zeroizing::new(done.export_key.to_vec()) })
    }
}

pub struct SignIn {
    password: Zeroizing<String>,
    state: ClientLogin<Suite>,
}

impl SignIn {
    pub fn start(password: &str) -> Result<(Self, Vec<u8>)> {
        let password = prepare(password);
        let start = ClientLogin::start(&mut OsRng, password.as_bytes()).map_err(|_| Error::Password)?;
        Ok((Self { password, state: start.state }, start.message.serialize().to_vec()))
    }

    /// Takes about half a second and 256 MB. A wrong password, a wrong address and a wrong server all look the same.
    pub fn finish(self, response: &[u8], device: &[u8; 32]) -> Result<Chosen> {
        let response = CredentialResponse::deserialize(response).map_err(|_| Error::Format)?;
        let context = context(device);
        let params = ClientLoginFinishParameters::new(Some(&context), Identifiers::default(), None);
        let done = self.state.finish(&mut OsRng, self.password.as_bytes(), response, params);
        let done = done.map_err(|_| Error::Password)?;
        Ok(Chosen { upload: done.message.serialize().to_vec(), secret: Zeroizing::new(done.export_key.to_vec()) })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use argon2::ParamsBuilder;
    use opaque_ke::{
        CredentialFinalization, CredentialRequest, RegistrationRequest, RegistrationUpload, ServerLogin,
        ServerLoginParameters, ServerRegistration, ServerSetup,
    };

    #[test]
    fn argon2id_follows_rfc_9106() {
        let mut params = ParamsBuilder::new();
        params.m_cost(32).t_cost(3).p_cost(4).data(argon2::AssociatedData::new(&[4; 12]).unwrap());
        let argon = Argon2::new_with_secret(&[3; 8], Algorithm::Argon2id, Version::V0x13, params.build().unwrap());
        let mut out = [0; 32];
        argon.unwrap().hash_password_into(&[1; 32], &[2; 16], &mut out).unwrap();
        let expected = b"0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659";
        assert_eq!(out[..], data_encoding::HEXLOWER.decode(expected).unwrap());
    }

    /// Everything a server does with passwords.
    fn sign_in(
        setup: &ServerSetup<Suite>,
        file: Option<&[u8]>,
        id: &[u8],
        password: &str,
        device: [u8; 32],
    ) -> Result<Chosen> {
        let (client, message) = SignIn::start(password)?;
        let context = context(&device);
        let params = || ServerLoginParameters { context: Some(&context), identifiers: Identifiers::default() };
        let file = file.map(|f| ServerRegistration::<Suite>::deserialize(f).unwrap());
        let request = CredentialRequest::deserialize(&message).unwrap();
        let server = ServerLogin::start(&mut OsRng, setup, file, request, id, params()).unwrap();
        let done = client.finish(&server.message.serialize(), &[1; 32])?;
        let last = CredentialFinalization::deserialize(&done.upload).unwrap();
        server.state.finish(last, params()).map_err(|_| Error::Server(crate::api::Problem::SignIn))?;
        Ok(done)
    }

    #[test]
    fn only_the_right_password_signs_in() {
        assert_eq!(Choose::start("elf letters").err(), Some(Error::WeakPassword));
        let setup = ServerSetup::<Suite>::new(&mut OsRng);
        let (client, message) = Choose::start("ko\u{304}whai and kererū").unwrap();
        let request = RegistrationRequest::deserialize(&message).unwrap();
        let answer = ServerRegistration::<Suite>::start(&setup, request, b"id").unwrap();
        let chosen = client.finish(&answer.message.serialize()).unwrap();
        let file = ServerRegistration::<Suite>::finish(RegistrationUpload::deserialize(&chosen.upload).unwrap());
        let file = file.serialize();

        // Typed with another composition and another space.
        let done = sign_in(&setup, Some(&file), b"id", "kōwhai\u{a0}and kererū", [1; 32]).unwrap();
        assert_eq!(done.secret, chosen.secret);
        assert_eq!(sign_in(&setup, Some(&file), b"id", "kowhai and kererū", [1; 32]).err(), Some(Error::Password));
        // The device sent key 1, and someone in between gave the server another one.
        assert_eq!(sign_in(&setup, Some(&file), b"id", "kōwhai and kererū", [2; 32]).err(), Some(Error::Password));
        assert_eq!(
            sign_in(&setup, None, b"id", "kōwhai and kererū", [1; 32]).err(),
            Some(Error::Password),
            "no account"
        );
        let other = ServerSetup::<Suite>::new(&mut OsRng);
        assert_eq!(sign_in(&other, Some(&file), b"id", "kōwhai and kererū", [1; 32]).err(), Some(Error::Password));
    }
}
