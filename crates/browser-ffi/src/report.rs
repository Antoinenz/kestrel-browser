//! Reports about problems, sealed so that only the maker of the browser can read them.

use data_encoding::BASE64;
use sync_core::{
    api::{Bytes, Feedback, MAX_FEEDBACK},
    feedback::{self, Report},
};

#[derive(Debug, uniffi::Error)]
pub enum ReportError {
    TooLarge,
    Key,
}

impl std::fmt::Display for ReportError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

/// How much fits into one, all pictures together. The text is small beside them.
#[uniffi::export]
pub fn report_room() -> u64 {
    MAX_FEEDBACK as u64 - (200 << 10)
}

/// The request for the server, ready to send. `key` is the public one of the maker, in base64.
#[uniffi::export]
pub fn seal_report(key: &str, text: String, pictures: Vec<Vec<u8>>) -> Result<Vec<u8>, ReportError> {
    let key = BASE64.decode(key.trim().as_bytes()).map_err(|_| ReportError::Key)?;
    let report = Report { text, pictures }.pack().map_err(|_| ReportError::TooLarge)?;
    let sealed = feedback::seal(&key, &report).map_err(|e| match e {
        sync_core::Error::TooLarge => ReportError::TooLarge,
        _ => ReportError::Key,
    })?;
    serde_json::to_vec(&Feedback { sealed: Bytes(sealed) }).map_err(|_| ReportError::TooLarge)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_maker_opens_a_report() {
        let (private, public) = feedback::key_pair();
        let key = BASE64.encode(&public);
        let body = seal_report(&key, "The tab bar sings".into(), vec![vec![7; 1000]]).unwrap();
        let sent: Feedback = serde_json::from_slice(&body).unwrap();
        let report = Report::unpack(&feedback::open(&private, &sent.sealed.0).unwrap()).unwrap();
        assert_eq!((&report.text[..], &report.pictures), ("The tab bar sings", &vec![vec![7; 1000]]));
        assert!(seal_report(&key, String::new(), vec![vec![0; report_room() as usize]]).is_ok());
        assert!(matches!(seal_report(&key, String::new(), vec![vec![0; MAX_FEEDBACK]]), Err(ReportError::TooLarge)));
        assert!(matches!(seal_report("no key", String::new(), vec![]), Err(ReportError::Key)));
    }
}
