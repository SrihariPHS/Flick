//! Opening Flick on a PC that has Nook. The Windows side of `Handoff` in `Notch.swift`.
//! With Nook there and showing Flick, opening Flick brings it out of Nook's island, and Nook is started if it's closed.
//! Without it, or if it doesn't answer, Flick opens as it always has.

use std::path::PathBuf;

/// How long Nook has to come and show Flick before Flick shows itself.
pub const PATIENCE: f64 = 8.0;
/// Signing in to Windows starts everything at once.
pub const AT_SIGN_IN: f64 = 25.0;

/// The program in what Windows runs for a `nook://` link: `"C:\…\Nook.exe" --link "%1"`.
pub fn program(command: &str) -> Option<PathBuf> {
    let c = command.trim();
    let path = match c.strip_prefix('"') {
        Some(rest) => rest.split('"').next()?,
        None => c.split(" --").next()?.trim(),
    };
    let name = path.rsplit(['\\', '/']).next()?;
    name.eq_ignore_ascii_case("Nook.exe").then(|| PathBuf::from(path))
}

/// Whether Nook's own settings say it shows Flick. It keeps them in one file.
pub fn shows(settings: &[u8]) -> bool {
    let s = settings.strip_prefix(b"\xef\xbb\xbf").unwrap_or(settings);
    serde_json::from_slice::<serde_json::Value>(s).is_ok_and(|v| v["flick.show"] == true)
}

#[cfg(windows)]
mod here {
    use super::*;
    use crate::util::{self, log, pcw, wide};
    use windows::core::{w, PCWSTR};
    use windows::Win32::System::Registry::*;
    use windows::Win32::UI::WindowsAndMessaging::*;

    /// Tests move Nook's things, and that Nook is then one apart from yours.
    fn apart() -> Option<String> {
        std::env::var("NOOK_DATA").ok().filter(|d| !d.is_empty())
    }

    fn command() -> Option<String> {
        let mut b = vec![0u16; 2048];
        let mut n = b.len() as u32 * 2;
        let ok = unsafe { RegGetValueW(HKEY_CURRENT_USER, w!("Software\\Classes\\nook\\shell\\open\\command"), PCWSTR::null(), RRF_RT_REG_SZ, None, Some(b.as_mut_ptr().cast()), Some(&mut n)) };
        ok.is_ok().then(|| util::from_wide(&b))
    }

    /// The Nook that shows Flick, if there is one.
    pub fn nook() -> Option<PathBuf> {
        let folder = apart().map(PathBuf::from).unwrap_or_else(|| util::local_app_data().join("Nook"));
        if !shows(&std::fs::read(folder.join("settings.json")).ok()?) {
            return None;
        }
        // Set by tests, whose Nook doesn't take over the PC's own links.
        let exe = std::env::var_os("FLICK_NOOK").map(PathBuf::from).or_else(|| program(&command()?))?;
        exe.is_file().then_some(exe)
    }

    pub fn running() -> bool {
        let name = apart().map(|d| format!("Nook {}", d.replace(['\\', '/'], "|"))).unwrap_or("Nook".into());
        unsafe { FindWindowW(w!("NookDesk"), pcw(&wide(&name))).is_ok_and(|h| !h.is_invalid()) }
    }

    /// Hands Nook a link, starting it if it's closed. Straight to Nook, never through whatever else might have taken `nook://`.
    pub fn tell(exe: &std::path::Path, link: &str) -> bool {
        // You opened Flick, so Nook may come forward in its place.
        unsafe {
            let _ = AllowSetForegroundWindow(ASFW_ANY);
        }
        let mut c = std::process::Command::new(exe);
        c.args(["--link", link]).stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null());
        if let Some(d) = exe.parent() {
            c.current_dir(d);
        }
        match c.spawn() {
            Ok(_) => true,
            Err(e) => {
                log(&format!("nook didn't start: {e}"));
                false
            }
        }
    }
}
#[cfg(windows)]
pub use here::*;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_nook_in_its_link() {
        let nook = PathBuf::from(r"C:\Users\A B\AppData\Local\Programs\Nook\Nook.exe");
        assert_eq!(program(r#""C:\Users\A B\AppData\Local\Programs\Nook\Nook.exe" --link "%1""#), Some(nook));
        assert_eq!(program(r#"C:\Nook\nook.exe --link "%1""#), Some(PathBuf::from(r"C:\Nook\nook.exe")));
        for other in ["", "\"", r#""C:\x\Other.exe" "%1""#, r#""C:\x\NotNook.exe" --link "%1""#, r#"cmd /c "C:\x\Nook.exe""#] {
            assert_eq!(program(other), None, "{other}");
        }
    }

    #[test]
    fn only_when_nook_shows_flick() {
        assert!(shows(br#"{"flick.show": true, "x": 1}"#));
        assert!(shows(b"\xef\xbb\xbf{\"flick.show\": true}"));
        for no in [&b""[..], b"{}", b"nonsense", br#"{"flick.show": false}"#, br#"{"flick.show": "true"}"#] {
            assert!(!shows(no));
        }
    }
}
