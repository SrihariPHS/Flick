//! Replaces the installed program without ever leaving a broken one behind.
//!
//! The new copy is written beside the old one, checked, and only then moved into place. The
//! old program is kept as a backup until the new one has passed its check; if anything
//! fails, the backup goes back and the installer reports the failure. Kept free of Windows
//! so it can be tested anywhere.

use std::path::{Path, PathBuf};
use std::time::Duration;

#[derive(Debug, PartialEq)]
pub enum Failure {
    /// The new copy couldn't be written next to the old one.
    Copy,
    /// The old program couldn't be moved aside (usually because it's still running).
    Busy,
    /// The new program didn't pass its check, so the old one was put back.
    Check,
    /// Moving the new program into place failed, so the old one was put back.
    Place,
}

fn with_suffix(p: &Path, s: &str) -> PathBuf {
    let mut o = p.as_os_str().to_owned();
    o.push(s);
    PathBuf::from(o)
}

/// Keeps an .exe ending so the staged copy can be started for its check.
pub fn staged(dest: &Path) -> PathBuf {
    dest.with_extension("new.exe")
}

pub fn backup(dest: &Path) -> PathBuf {
    with_suffix(dest, ".old")
}

fn retry<T>(tries: u32, mut f: impl FnMut() -> std::io::Result<T>) -> std::io::Result<T> {
    let mut last = None;
    for i in 0..tries {
        match f() {
            Ok(v) => return Ok(v),
            Err(e) => last = Some(e),
        }
        if i + 1 < tries {
            std::thread::sleep(Duration::from_millis(250));
        }
    }
    Err(last.unwrap_or_else(|| std::io::Error::other("no tries")))
}

/// Puts `src` at `dest`. `check` runs against the staged copy, then against the program in
/// place, and must return true both times. On success the backup is removed when possible
/// (a leftover is cleaned on the next install), or kept as `last` so there is a way back to it.
pub fn replace(src: &Path, dest: &Path, last: Option<&Path>, tries: u32, check: impl Fn(&Path) -> bool) -> Result<(), Failure> {
    let new = staged(dest);
    let old = backup(dest);
    let _ = std::fs::remove_file(&new);
    let _ = std::fs::remove_file(&old);
    if retry(tries, || std::fs::copy(src, &new)).is_err() {
        let _ = std::fs::remove_file(&new);
        return Err(Failure::Copy);
    }
    if !check(&new) {
        let _ = std::fs::remove_file(&new);
        return Err(Failure::Check);
    }
    let had_old = dest.exists();
    if had_old && retry(tries, || std::fs::rename(dest, &old)).is_err() {
        let _ = std::fs::remove_file(&new);
        return Err(Failure::Busy);
    }
    let restore = || {
        let _ = std::fs::remove_file(dest);
        if had_old {
            let _ = retry(tries, || std::fs::rename(&old, dest));
        }
        let _ = std::fs::remove_file(&new);
    };
    if retry(tries, || std::fs::rename(&new, dest)).is_err() {
        restore();
        return Err(Failure::Place);
    }
    if !check(dest) {
        restore();
        return Err(Failure::Check);
    }
    // Installing the same one again says nothing about which came before it.
    let same = || matches!((std::fs::read(&old), std::fs::read(dest)), (Ok(a), Ok(b)) if a == b);
    if let Some(last) = last.filter(|_| had_old && !same()) {
        if let Some(d) = last.parent() { let _ = std::fs::create_dir_all(d); }
        // The two can be on different drives. The copy kept so far gives way only to a whole one.
        let next = last.with_extension("new");
        if std::fs::rename(&old, &next).is_ok() || std::fs::copy(&old, &next).is_ok_and(|n| std::fs::metadata(&old).is_ok_and(|m| m.len() == n)) { let _ = std::fs::rename(&next, last); }
        let _ = std::fs::remove_file(&next);
    }
    let _ = std::fs::remove_file(&old);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dir(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("flick-swap-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn fresh_install_and_update() {
        let d = dir("ok");
        let (src, dest) = (d.join("setup.exe"), d.join("Flick.exe"));
        std::fs::write(&src, "v2").unwrap();
        assert_eq!(replace(&src, &dest, None, 1, |_| true), Ok(()));
        assert_eq!(std::fs::read_to_string(&dest).unwrap(), "v2");
        std::fs::write(&src, "v3").unwrap();
        assert_eq!(replace(&src, &dest, None, 1, |_| true), Ok(()));
        assert_eq!(std::fs::read_to_string(&dest).unwrap(), "v3");
        assert!(!backup(&dest).exists() && !staged(&dest).exists());
        // The one before is kept where it was asked for, and installing the same again doesn't take its place.
        let last = d.join("kept").join("Flick.exe");
        std::fs::write(&src, "v4").unwrap();
        for _ in 0..2 { assert_eq!(replace(&src, &dest, Some(&last), 1, |_| true), Ok(())); }
        assert_eq!((std::fs::read_to_string(&dest).unwrap(), std::fs::read_to_string(&last).unwrap()), ("v4".to_string(), "v3".to_string()));
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn a_bad_new_copy_never_replaces_the_old_one() {
        let d = dir("bad");
        let (src, dest) = (d.join("setup.exe"), d.join("Flick.exe"));
        std::fs::write(&dest, "v1").unwrap();
        std::fs::write(&src, "broken").unwrap();
        assert_eq!(replace(&src, &dest, None, 1, |p| std::fs::read_to_string(p).unwrap() != "broken"), Err(Failure::Check));
        assert_eq!(std::fs::read_to_string(&dest).unwrap(), "v1");
        assert!(!backup(&dest).exists() && !staged(&dest).exists());
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn a_failure_after_the_move_puts_the_old_one_back() {
        let d = dir("late");
        let (src, dest) = (d.join("setup.exe"), d.join("Flick.exe"));
        std::fs::write(&dest, "v1").unwrap();
        std::fs::write(&src, "v2").unwrap();
        // Passes as a staged copy, fails once in place.
        let r = replace(&src, &dest, None, 1, |p| p.to_string_lossy().contains(".new."));
        assert_eq!(r, Err(Failure::Check));
        assert_eq!(std::fs::read_to_string(&dest).unwrap(), "v1");
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn a_failed_fresh_install_leaves_nothing() {
        let d = dir("fresh");
        let (src, dest) = (d.join("setup.exe"), d.join("Flick.exe"));
        std::fs::write(&src, "v2").unwrap();
        let r = replace(&src, &dest, None, 1, |p| p.to_string_lossy().contains(".new."));
        assert_eq!(r, Err(Failure::Check));
        assert!(!dest.exists() && !staged(&dest).exists());
        assert_eq!(replace(&d.join("missing.exe"), &dest, None, 1, |_| true), Err(Failure::Copy));
        let _ = std::fs::remove_dir_all(&d);
    }
}
