//! Passkeys: as the second factor, and with PRF also instead of the password.

use crate::{
    App, Done, NOTHING,
    accounts::{Pending, Who, check_name, id},
};
use rusqlite::{OptionalExtension, params};
use serde_json::Value;
use std::time::Duration;
use sync_core::{api::*, keys::EXTRA};
use webauthn_rs::prelude::{
    AuthenticationResult, DiscoverableKey, Passkey as Credential, PasskeyAuthentication, PublicKeyCredential,
    RegisterPublicKeyCredential, Uuid,
};

const MAX_PASSKEYS: usize = 20;

impl App {
    fn passkeys(&self, account: Id) -> Done<Vec<Credential>> {
        let db = self.db();
        let mut query = db.prepare("SELECT data FROM passkey WHERE account = ?")?;
        let all = query.query_map([account.0], |r| r.get::<_, String>(0))?.collect::<Result<Vec<_>, _>>()?;
        Ok(all.iter().map(|data| serde_json::from_str(data)).collect::<Result<_, _>>().map_err(|_| Problem::Broken)?)
    }

    pub(crate) fn passkey_start(&self, who: &Who) -> Done<Passkey> {
        let webauthn = self.webauthn.as_ref().ok_or(Problem::Closed)?;
        let there = self.passkeys(who.account)?;
        if there.len() >= MAX_PASSKEYS {
            return Err(Problem::Full.into());
        }
        let email = self.email(who.account)?;
        let known = Some(there.iter().map(|p| p.cred_id().clone()).collect());
        let (question, state) = webauthn
            .start_passkey_registration(Uuid::from_bytes(who.account.0), &email, &email, known)
            .map_err(|_| Problem::Broken)?;
        let ticket = self.wait(Pending::NewPasskey { account: who.account, state: Box::new(state) })?;
        Ok(Passkey { ticket, passkey: serde_json::to_value(question)? })
    }

    pub(crate) fn passkey_finish(&self, who: &Who, new: &NewPasskey) -> Done<Empty> {
        let webauthn = self.webauthn.as_ref().ok_or(Problem::Closed)?;
        let (_, Pending::NewPasskey { account, state }) = self.take(new.ticket)? else {
            return Err(Problem::Bad.into());
        };
        check_name(&new.name)?;
        let wrap = new.wrap.as_ref().map(|w| &w.0);
        if account != who.account || wrap.is_some_and(|w| w.len() != EXTRA + 32) {
            return Err(Problem::Bad.into());
        }
        let answer: RegisterPublicKeyCredential = serde_json::from_value(new.passkey.clone())?;
        let passkey = webauthn.finish_passkey_registration(&answer, &state).map_err(|_| Problem::SignIn)?;
        // One that is known already, also from another account, is left as it is.
        let added = self.db().execute(
            "INSERT OR IGNORE INTO passkey (id, account, name, data, wrap) VALUES (?, ?, ?, ?, ?)",
            params![passkey.cred_id().as_slice(), account.0, new.name.0, serde_json::to_string(&passkey)?, wrap],
        )?;
        if added == 1 { Ok(NOTHING) } else { Err(Problem::Bad.into()) }
    }

    pub(crate) fn passkey_remove(&self, who: &Who, which: &PasskeyId) -> Done<Empty> {
        let remove = "DELETE FROM passkey WHERE account = ? AND id = ?";
        self.db().execute(remove, params![who.account.0, which.id.0])?;
        Ok(NOTHING)
    }

    /// The question for one of the account's passkeys, if it has any.
    pub(crate) fn ask_second(&self, account: Id) -> Done<Option<(Value, PasskeyAuthentication)>> {
        let Some(webauthn) = &self.webauthn else { return Ok(None) };
        let all = self.passkeys(account)?;
        if all.is_empty() {
            return Ok(None);
        }
        let (question, state) = webauthn.start_passkey_authentication(&all).map_err(|_| Problem::Broken)?;
        Ok(Some((serde_json::to_value(question)?, state)))
    }

    pub(crate) fn check_second(&self, account: Id, answer: &Value, state: &PasskeyAuthentication) -> Done<bool> {
        let webauthn = self.webauthn.as_ref().ok_or(Problem::Closed)?;
        let answer: PublicKeyCredential = serde_json::from_value(answer.clone())?;
        let Ok(result) = webauthn.finish_passkey_authentication(&answer, state) else { return Ok(false) };
        self.count(account, &result)?;
        Ok(true)
    }

    /// Keeps the passkey's own counter, which shows if it was copied.
    fn count(&self, account: Id, result: &AuthenticationResult) -> Done<()> {
        for mut passkey in self.passkeys(account)? {
            if passkey.update_credential(result) == Some(true) {
                let save = "UPDATE passkey SET data = ? WHERE id = ?";
                self.db().execute(save, params![serde_json::to_string(&passkey)?, passkey.cred_id().as_slice()])?;
            }
        }
        Ok(())
    }

    // MARK: Without a password

    pub(crate) fn passkey_ask(&self, ask: &Device, from: &str) -> Done<Passkey> {
        self.limits.hit(format!("signin {from}"), 30, Duration::from_mins(15))?;
        let webauthn = self.webauthn.as_ref().ok_or(Problem::Closed)?;
        let (question, state) = webauthn.start_discoverable_authentication().map_err(|_| Problem::Broken)?;
        let ticket = self.wait(Pending::Passkey { device: ask.device, state: Box::new(state) })?;
        Ok(Passkey { ticket, passkey: serde_json::to_value(question)? })
    }

    pub(crate) fn passkey_sign_in(&self, finish: &Passkey) -> Done<Session> {
        let webauthn = self.webauthn.as_ref().ok_or(Problem::Closed)?;
        let (_, Pending::Passkey { device, state }) = self.take(finish.ticket)? else {
            return Err(Problem::Bad.into());
        };
        let answer: PublicKeyCredential = serde_json::from_value(finish.passkey.clone())?;
        // One that cannot open the account key would sign in to nothing.
        let query = "SELECT account, data, wrap FROM passkey WHERE id = ? AND wrap IS NOT NULL";
        let found = self.db().query_row(query, [answer.get_credential_id()], |r| {
            Ok((id(r, 0)?, r.get::<_, String>(1)?, r.get::<_, Vec<u8>>(2)?))
        });
        let (account, data, wrap) = found.optional()?.ok_or(Problem::SignIn)?;
        let passkey: Credential = serde_json::from_str(&data).map_err(|_| Problem::Broken)?;
        let result = webauthn
            .finish_discoverable_authentication_v2(&answer, *state, DiscoverableKey::from(&passkey))
            .map_err(|_| Problem::SignIn)?;
        self.count(account, &result)?;
        let session = self.session(account, &self.email(account)?, device, "wrap")?;
        Ok(Session { wrap: wrap.into(), ..session })
    }
}
