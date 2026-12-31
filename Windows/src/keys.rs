//! One generic Windows credential per origin. No fallback to settings or disk.
#[cfg(windows)]
pub use native::{forget, read, save};

pub fn valid(key: &str) -> bool {
    !key.is_empty() && key.len() <= 2560 && key.bytes().all(|b| b.is_ascii_graphic())
}

#[cfg(windows)]
mod native {
    use crate::{
        server::origin,
        util::{pcw, wide},
    };
    use windows::{
        core::PWSTR,
        Win32::{Foundation::ERROR_NOT_FOUND, Security::Credentials::*},
    };

    fn target(url: &str) -> Option<Vec<u16>> {
        Some(wide(&format!("Flick.Server.{}", origin(url)?)))
    }

    pub fn save(url: &str, key: &str) -> bool {
        let Some(mut name) = target(url) else {
            return false;
        };
        if !super::valid(key) {
            return false;
        }
        let mut user = wide("Flick");
        let c = CREDENTIALW {
            Type: CRED_TYPE_GENERIC,
            TargetName: PWSTR(name.as_mut_ptr()),
            UserName: PWSTR(user.as_mut_ptr()),
            CredentialBlob: key.as_ptr().cast_mut(),
            CredentialBlobSize: key.len() as u32,
            Persist: CRED_PERSIST_LOCAL_MACHINE,
            ..Default::default()
        };
        unsafe { CredWriteW(&c, 0).is_ok() }
    }

    pub fn read(url: &str) -> Option<String> {
        let name = target(url)?;
        let mut raw = std::ptr::null_mut();
        unsafe {
            CredReadW(pcw(&name), CRED_TYPE_GENERIC, None, &mut raw).ok()?;
            let c = raw.as_ref()?;
            let key = if c.CredentialBlob.is_null()
                || c.CredentialBlobSize > CRED_MAX_CREDENTIAL_BLOB_SIZE
            {
                None
            } else {
                let bytes =
                    std::slice::from_raw_parts(c.CredentialBlob, c.CredentialBlobSize as usize);
                std::str::from_utf8(bytes)
                    .ok()
                    .filter(|k| super::valid(k))
                    .map(str::to_owned)
            };
            CredFree(raw.cast());
            key
        }
    }

    pub fn forget(url: &str) -> bool {
        let Some(name) = target(url) else {
            return false;
        };
        unsafe { CredDeleteW(pcw(&name), CRED_TYPE_GENERIC, None) }
            .map_or_else(|e| e.code() == ERROR_NOT_FOUND.to_hresult(), |_| true)
    }
}

#[cfg(not(windows))]
pub fn read(_: &str) -> Option<String> {
    None
}

#[test]
fn rejects_header_injection_and_oversized_credentials() {
    for key in ["", "a\r\nX: data", "a\0b", &"z".repeat(2561)] {
        assert!(!valid(key));
    }
}

#[cfg(all(test, windows))]
#[test]
fn credential_round_trip_and_origin_isolation() {
    let url = format!("https://flick-test-{}.invalid", std::process::id());
    assert_eq!(read(&url), None);
    assert!(save(&url, "test-fixture"));
    let same = read(&format!("{url}:443/api/v1"));
    let other = read(&format!("{url}:444"));
    assert!(forget(&url));
    assert!(forget(&url));
    assert_eq!(read(&url), None);
    assert_eq!(same.as_deref(), Some("test-fixture"));
    assert_eq!(other, None);
}
