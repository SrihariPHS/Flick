//! Small helpers shared by every part of Flick.

use std::path::PathBuf;

use windows::core::{HSTRING, PCWSTR, PWSTR};
use windows::Win32::Foundation::*;
use windows::Win32::Security::*;
use windows::Win32::System::Threading::*;
use windows::Win32::UI::Shell::*;

/// A NUL-terminated UTF-16 copy of `s`.
pub fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

pub fn pcw(v: &[u16]) -> PCWSTR {
    PCWSTR(v.as_ptr())
}

pub fn from_wide(v: &[u16]) -> String {
    let end = v.iter().position(|&c| c == 0).unwrap_or(v.len());
    String::from_utf16_lossy(&v[..end])
}

pub use crate::text::{base64, clip, now, unbase64};

pub fn known(id: &windows::core::GUID) -> PathBuf {
    unsafe {
        match SHGetKnownFolderPath(id, KNOWN_FOLDER_FLAG(0), None) {
            Ok(p) => {
                let s = p.to_string().unwrap_or_default();
                windows::Win32::System::Com::CoTaskMemFree(Some(p.0 as _));
                PathBuf::from(s)
            }
            Err(_) => PathBuf::from(std::env::var("USERPROFILE").unwrap_or_else(|_| "C:\\".into())),
        }
    }
}

/// `%APPDATA%\Flick`: settings and memory. Roams with the profile.
pub fn data_dir() -> PathBuf {
    if let Ok(dir) = std::env::var("FLICK_DATA") {
        return PathBuf::from(dir);
    }
    let dir = known(&FOLDERID_RoamingAppData).join("Flick");
    let _ = std::fs::create_dir_all(&dir);
    dir
}

/// `%LOCALAPPDATA%\Flick`: the speech runtime and model. Large, so it never roams.
pub fn local_dir() -> PathBuf {
    if let Ok(dir) = std::env::var("FLICK_LOCAL") {
        return PathBuf::from(dir);
    }
    let dir = known(&FOLDERID_LocalAppData).join("Flick");
    let _ = std::fs::create_dir_all(&dir);
    dir
}

pub fn local_app_data() -> PathBuf {
    known(&FOLDERID_LocalAppData)
}

/// A path that starts at one of the folders people name, such as Documents\Trip, wherever that folder really is: OneDrive
/// often has it, and the assistant doesn't know the account's name. Any other path stays as it is.
#[cfg(windows)]
pub fn from_home(path: &str) -> String {
    let rest = ["~\\", "~/", "%USERPROFILE%\\"].iter().find_map(|p| path.get(..p.len()).filter(|s| s.eq_ignore_ascii_case(p)).map(|_| &path[p.len()..])).unwrap_or(path);
    let (first, more) = rest.split_once(['\\', '/']).unwrap_or((rest, ""));
    let folder = match first.trim().to_lowercase().as_str() {
        "documents" => known(&FOLDERID_Documents),
        "downloads" => known(&FOLDERID_Downloads),
        "desktop" => known(&FOLDERID_Desktop),
        "pictures" => known(&FOLDERID_Pictures),
        "music" => known(&FOLDERID_Music),
        "videos" => known(&FOLDERID_Videos),
        _ => return path.to_string(),
    };
    if more.is_empty() { folder } else { folder.join(more) }.to_string_lossy().into_owned()
}
pub fn roaming_app_data() -> PathBuf {
    known(&FOLDERID_RoamingAppData)
}
pub fn programs_menu() -> PathBuf {
    known(&FOLDERID_Programs)
}

pub fn desktop() -> PathBuf {
    known(&FOLDERID_Desktop)
}
pub fn exe_path() -> PathBuf {
    std::env::current_exe().unwrap_or_else(|_| PathBuf::from("Flick.exe"))
}

/// Appends one line to `%LOCALAPPDATA%\Flick\flick.log`. Never logs request text.
pub fn log(line: &str) {
    use std::io::Write;
    let path = local_dir().join("flick.log");
    if let Ok(meta) = std::fs::metadata(&path) {
        if meta.len() > 512 * 1024 {
            let _ = std::fs::rename(&path, local_dir().join("flick.old.log"));
        }
    }
    // One write per line, so lines from different threads never interleave, and a few
    // tries, so a scanner or reader holding the file a moment doesn't lose a line.
    let text = format!("{:.3} {}\n", now(), line);
    for i in 0..5 {
        if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(&path) {
            if f.write_all(text.as_bytes()).is_ok() {
                break;
            }
        }
        std::thread::sleep(std::time::Duration::from_millis(5 << i));
    }
    if std::env::var("FLICK_STDERR_LOG").is_ok() {
        eprintln!("{line}");
    }
}

/// Ends Flick at once. The usual way stops every other thread and then takes down windows and drawing that may be waiting
/// for one of them, so now and then it never finishes. Everything worth keeping is saved by now.
pub fn leave(code: i32) -> ! {
    unsafe {
        let _ = TerminateProcess(GetCurrentProcess(), code as u32);
    }
    std::process::exit(code)
}

/// The SID of the user Flick runs as, for example `S-1-5-21-…-1001`.
pub fn user_sid() -> Option<String> {
    unsafe { token_sid(GetCurrentProcess()) }
}

/// The user SID of another process, or None if it can't be read.
pub unsafe fn token_sid(process: HANDLE) -> Option<String> {
    let mut token = HANDLE::default();
    OpenProcessToken(process, TOKEN_QUERY, &mut token).ok()?;
    let mut size = 0u32;
    let _ = GetTokenInformation(token, TokenUser, None, 0, &mut size);
    let mut buf = vec![0u8; size as usize];
    let ok = GetTokenInformation(token, TokenUser, Some(buf.as_mut_ptr() as _), size, &mut size);
    let _ = CloseHandle(token);
    ok.ok()?;
    let user = &*(buf.as_ptr() as *const TOKEN_USER);
    let mut text = PWSTR::null();
    windows::Win32::Security::Authorization::ConvertSidToStringSidW(user.User.Sid, &mut text).ok()?;
    let s = text.to_string().ok();
    let _ = LocalFree(Some(HLOCAL(text.0 as _)));
    s
}

/// Full image path of a process.
pub unsafe fn process_image(process: HANDLE) -> Option<String> {
    let mut buf = vec![0u16; 1024];
    let mut len = buf.len() as u32;
    QueryFullProcessImageNameW(process, PROCESS_NAME_WIN32, PWSTR(buf.as_mut_ptr()), &mut len).ok()?;
    Some(String::from_utf16_lossy(&buf[..len as usize]))
}

pub fn pid_image(pid: u32) -> Option<String> {
    unsafe {
        let h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid).ok()?;
        let r = process_image(h);
        let _ = CloseHandle(h);
        r
    }
}

pub fn hstring(s: &str) -> HSTRING {
    HSTRING::from(s)
}

/// Opens a URL or a settings page with the shell.
pub fn shell_open(target: &str) {
    let t = wide(target);
    let verb = wide("open");
    unsafe {
        ShellExecuteW(None, pcw(&verb), pcw(&t), PCWSTR::null(), PCWSTR::null(), windows::Win32::UI::WindowsAndMessaging::SW_SHOWNORMAL);
    }
}

/// Spawns a thread whose panic is logged instead of taking Flick down.
pub fn spawn<F: FnOnce() + Send + 'static>(name: &str, f: F) {
    let label = name.to_string();
    let _ = std::thread::Builder::new().name(label.clone()).spawn(move || {
        if std::panic::catch_unwind(std::panic::AssertUnwindSafe(f)).is_err() {
            log(&format!("thread {label} panicked"));
        }
    });
}

