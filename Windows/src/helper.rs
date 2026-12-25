//! Fetches the Codex helper that Flick works through, so setting up is one button and nobody has to install a
//! developer tool. It is OpenAI's own release, at the version Flick was tested with, checked before it is used.

use std::io::Write;
use std::path::PathBuf;
use std::time::{Duration, Instant};

use windows::core::{w, PCWSTR};
use windows::Win32::Networking::WinHttp::*;

use crate::app::{post, AppEvent};
use crate::util::{self, log, pcw, wide};

const VERSION: &str = "0.179.0";
#[cfg(target_arch = "aarch64")]
const FILE: (&str, &str, u64) = ("codex-app-server-aarch64-pc-windows-msvc.exe.zst", "0b6ba35a2f2b2b37212de1bfe011afeef9b91674b99989d0a68f97b6a13318d2", 71_333_536);
#[cfg(not(target_arch = "aarch64"))]
const FILE: (&str, &str, u64) = ("codex-app-server-x86_64-pc-windows-msvc.exe.zst", "899aee261bab474be554e654b8ba1d991aba5f618437d69c426a40ad9588a572", 77_254_827);

/// One download: where it is, and exactly what it has to be.
struct File<'a> { host: &'a str, path: &'a str, sum: &'a str, size: u64 }

#[derive(Debug, Clone, PartialEq)]
pub enum Fetch {
    /// How far, from 0 to 1, and a few words on how long.
    Getting(f32, String),
    Done,
    Failed(String),
}

pub fn dir() -> PathBuf {
    util::local_dir().join("codex")
}
pub fn exe() -> PathBuf {
    dir().join(format!("codex-app-server-{VERSION}.exe"))
}

/// Starts fetching it in the background and reports as it goes.
pub fn fetch() {
    util::spawn("helper", || {
        let r = get();
        log(&match &r { Ok(()) => "helper ready".to_string(), Err((_, why)) => format!("helper: {why}") });
        post(AppEvent::Helper(match r { Ok(()) => Fetch::Done, Err((say, _)) => Fetch::Failed(say.into()) }));
    });
}

const OFFLINE: &str = "Flick couldn’t get online. Check your internet connection, then try again.";

fn get() -> Result<(), (&'static str, String)> {
    let _ = std::fs::create_dir_all(dir());
    if room().is_some_and(|free| free < 700_000_000) {
        return Err(("Flick needs 700 MB of free space on this PC. Make some room, then try again.", "disk space".into()));
    }
    if std::env::var_os("FLICK_TEST_OFFLINE").is_some_and(|_| !dir().join("tried").exists()) {
        let _ = std::fs::write(dir().join("tried"), "");
        std::thread::sleep(Duration::from_millis(600));
        return Err((OFFLINE, "offline on purpose".into()));
    }
    let packed = dir().join(FILE.0);
    let start = Instant::now();
    let mut told = Instant::now() - Duration::from_secs(1);
    let mut why = String::new();
    for attempt in 0..5 {
        if attempt > 0 { std::thread::sleep(Duration::from_millis(500 << attempt)); }
        let first = std::fs::metadata(&packed).map_or(0, |m| m.len());
        let r = if first == FILE.2 { Ok(()) } else {
            download(&File { host: "github.com", path: &format!("/openai/codex/releases/download/rust-v{VERSION}/{}", FILE.0), sum: FILE.1, size: FILE.2 }, &packed, first, |done| {
                if told.elapsed() > Duration::from_millis(120) {
                    told = Instant::now();
                    post(AppEvent::Helper(Fetch::Getting(done as f32 / FILE.2 as f32 * 0.97, crate::unpack::left(done.saturating_sub(first), FILE.2 - first, start.elapsed().as_secs_f64()))));
                }
            })
        };
        if let Err(e) = r {
            log(&format!("helper download, try {}: {e}", attempt + 1));
            why = e;
            continue;
        }
        post(AppEvent::Helper(Fetch::Getting(0.98, "Nearly there.".into())));
        match crate::unpack::unpack(&packed, FILE.1, &exe()) {
            Ok(()) => {
                // Only the one in use is kept.
                for f in std::fs::read_dir(dir()).into_iter().flatten().flatten().filter(|f| f.path() != exe()) {
                    let _ = std::fs::remove_file(f.path());
                }
                return Ok(());
            }
            Err(e) => {
                let _ = std::fs::remove_file(&packed);
                if !e.starts_with("checksum") { return Err(("Flick couldn’t save a file it needs. Make some room on this PC, then try again.", e)); }
                why = e;
            }
        }
    }
    Err(if why.starts_with("checksum") { ("The download came through damaged. Try again, or try another network.", why) } else { (OFFLINE, why) })
}

fn room() -> Option<u64> {
    let mut free = 0u64;
    let d = wide(&dir().display().to_string());
    unsafe { windows::Win32::Storage::FileSystem::GetDiskFreeSpaceExW(pcw(&d), Some(&mut free), None, None) }.ok().map(|_| free)
}

struct Handle(*mut core::ffi::c_void);
impl Drop for Handle {
    fn drop(&mut self) {
        unsafe { let _ = WinHttpCloseHandle(self.0); }
    }
}
fn open(h: *mut core::ffi::c_void, what: &str) -> Result<Handle, String> {
    if h.is_null() { Err(format!("{what}: {}", windows::core::Error::from_win32())) } else { Ok(Handle(h)) }
}

/// Carries on from `from` when part of it came before.
fn download(what: &File, to: &std::path::Path, from: u64, mut progress: impl FnMut(u64)) -> Result<(), String> {
    unsafe {
        let session = open(WinHttpOpen(w!("Flick"), WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, PCWSTR::null(), PCWSTR::null(), 0), "open")?;
        let _ = WinHttpSetTimeouts(session.0, 15_000, 20_000, 30_000, 30_000);
        let site = open(WinHttpConnect(session.0, pcw(&wide(what.host)), INTERNET_DEFAULT_HTTPS_PORT, 0), "connect")?;
        let path = wide(what.path);
        let request = open(WinHttpOpenRequest(site.0, w!("GET"), pcw(&path), PCWSTR::null(), PCWSTR::null(), std::ptr::null(), WINHTTP_FLAG_SECURE), "request")?;
        let range: Vec<u16> = format!("Range: bytes={from}-").encode_utf16().collect();
        WinHttpSendRequest(request.0, (from > 0).then_some(&range[..]), None, 0, 0, 0).map_err(|e| format!("send: {e}"))?;
        WinHttpReceiveResponse(request.0, std::ptr::null_mut()).map_err(|e| format!("receive: {e}"))?;
        let (mut status, mut size) = (0u32, 4u32);
        WinHttpQueryHeaders(request.0, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, PCWSTR::null(), Some(&mut status as *mut u32 as _), &mut size, std::ptr::null_mut()).map_err(|e| format!("status: {e}"))?;
        let more = status == 206;
        if status != 200 && !more {
            if status == 416 { let _ = std::fs::remove_file(to); }
            return Err(format!("status {status}"));
        }
        let mut file = std::fs::OpenOptions::new().create(true).write(true).append(more).truncate(!more).open(to).map_err(|e| format!("file: {e}"))?;
        let mut done = if more { from } else { 0 };
        let mut buf = vec![0u8; 1 << 17];
        loop {
            let mut n = 0;
            WinHttpReadData(request.0, buf.as_mut_ptr() as _, buf.len() as u32, &mut n).map_err(|e| format!("read: {e}"))?;
            if n == 0 { break; }
            file.write_all(&buf[..n as usize]).map_err(|e| format!("write: {e}"))?;
            done += n as u64;
            progress(done);
        }
        if done == what.size { Ok(()) } else { Err(format!("ended at {done} of {}", what.size)) }
    }
}

// ------------------------------------------------------------------------------- Flick's own abilities

/// Python, from python.org, and PDFium, the PDF engine inside Chrome, from the Python package index. Both come as they were
/// published, at the versions Flick was tested with, and are checked before anything in them runs.
#[cfg(target_arch = "aarch64")]
const PARTS: [File; 2] = [
    File { host: "www.python.org", path: "/ftp/python/3.13.11/python-3.13.11-embed-arm64.zip", sum: "82e03e56e45fa76d1a6c4700434adb46a041f8291e1dfa23fdd9e9a43655c7bf", size: 10_332_155 },
    File { host: "files.pythonhosted.org", path: "/packages/f7/fa/36bb3ac5865351cf82b9be0d89f686fd126bdac721d4d28a05c9d49e1586/pypdfium2-5.16.0-py3-none-win_arm64.whl", sum: "b16e74ee74b5390c96d446d8cb56ebb4f7056c4755ec4ea6a16e637515a21e59", size: 3_990_969 },
];
#[cfg(not(target_arch = "aarch64"))]
const PARTS: [File; 2] = [
    File { host: "www.python.org", path: "/ftp/python/3.13.11/python-3.13.11-embed-amd64.zip", sum: "1ec066fb61ba5e8c73e29e048cd07c26850f74585e3a116005135b31b8004890", size: 10_927_990 },
    File { host: "files.pythonhosted.org", path: "/packages/9d/52/65bdecbc4f7114ec841e10d919226f2e159aee0437ca8f0453d3292389ab/pypdfium2-5.16.0-py3-none-win_amd64.whl", sum: "20b6c37a2e88c2f8a446f4c64fa782fb55851202026bff743583be7ea7be47dc", size: 4_293_701 },
];
const PLACES: [(&str, &str); 2] = [("python-3.13.11", "python.exe"), ("pdfium-5.16.0", "pypdfium2")];

pub fn kit_dir() -> PathBuf { util::local_dir().join("tools") }

/// Fetches what isn't there yet. Two at once would only undo each other's work.
fn parts() -> Result<(), String> {
    static ONE: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let _one = ONE.lock();
    let dir = kit_dir();
    for (part, (place, sign)) in PARTS.iter().zip(PLACES) {
        let to = dir.join(place);
        if to.join(sign).exists() { continue; }
        std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
        let packed = dir.join(format!("{place}.zip"));
        let mut why = String::new();
        for attempt in 0..4 {
            if attempt > 0 { std::thread::sleep(Duration::from_millis(400 << attempt)); }
            let first = std::fs::metadata(&packed).map_or(0, |m| m.len());
            if first != part.size {
                if let Err(e) = download(part, &packed, first, |_| {}) { why = e; continue; }
            }
            if let Err(e) = crate::unpack::check(&packed, part.sum) { why = e; let _ = std::fs::remove_file(&packed); continue; }
            why.clear();
            break;
        }
        if !why.is_empty() { return Err(format!("{place}: {why}")); }
        // Windows' own unzipper. It appears under its name only once it is whole.
        let half = dir.join(format!("{place}.part"));
        let _ = std::fs::remove_dir_all(&half);
        std::fs::create_dir_all(&half).map_err(|e| e.to_string())?;
        let tar = PathBuf::from(std::env::var_os("SystemRoot").unwrap_or("C:\\Windows".into())).join("System32").join("tar.exe");
        let done = quiet(std::process::Command::new(tar).arg("-xf").arg(&packed).arg("-C").arg(&half)).status().map_err(|e| format!("unpack: {e}"))?;
        if !done.success() || !half.join(sign).exists() { return Err(format!("unpack {place}: {done}")); }
        std::fs::rename(&half, &to).map_err(|e| format!("unpack: {e}"))?;
        let _ = std::fs::remove_file(&packed);
    }
    // Only the ones in use are kept.
    for f in std::fs::read_dir(&dir).into_iter().flatten().flatten().filter(|f| f.file_name() != "flick" && !PLACES.iter().any(|p| f.file_name() == p.0)) {
        let _ = std::fs::remove_dir_all(f.path()).or_else(|_| std::fs::remove_file(f.path()));
    }
    Ok(())
}
fn quiet(c: &mut std::process::Command) -> &mut std::process::Command {
    use std::os::windows::process::CommandExt;
    c.creation_flags(windows::Win32::System::Threading::CREATE_NO_WINDOW.0)
}

/// Fetches them ahead of time, once everything else is ready, so the first request for one doesn't wait.
pub fn ahead() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| util::spawn("tools", || match parts() { Ok(()) => log("tools ready"), Err(e) => log(&format!("tools: {e}")) }));
}

/// Flick's own abilities, started when they are first needed and shared by every Flick in the row.
pub fn kit(tell: &dyn Fn(String)) -> Result<std::sync::Arc<crate::kit::Kit>, String> {
    static KIT: std::sync::Mutex<Option<std::sync::Arc<crate::kit::Kit>>> = std::sync::Mutex::new(None);
    let mut held = KIT.lock().map_err(|_| "Part of Flick stopped. Close Flick and open it again.")?;
    if let Some(k) = held.as_ref().filter(|k| k.alive()) { return Ok(k.clone()); }
    if !kit_dir().join(PLACES[1].0).join(PLACES[1].1).exists() { tell("Getting that ready, just this once".into()); }
    parts().map_err(|e| { log(&format!("tools: {e}")); if e.starts_with("unpack") { "Flick couldn’t save a file it needs. Make some room on this PC, then try again." } else { "Flick needs the internet once to get ready for that. Check your connection, then try again." } })?;
    let dir = kit_dir();
    let failed = |e: std::io::Error| { log(&format!("tools: {e}")); "Part of Flick couldn’t start. Close Flick and open it again.".to_string() };
    crate::kit::unpack(&dir.join("flick")).map_err(failed)?;
    let mut c = std::process::Command::new(dir.join(PLACES[0].0).join(PLACES[0].1));
    c.args(["-X", "utf8", "-c", crate::kit::START]).arg(dir.join("flick")).arg(dir.join(PLACES[1].0)).current_dir(&dir)
        .env("FLICK_EXE", util::exe_path()).env("FLICK_DATA", crate::paths::kept_dir()).env("PYTHONDONTWRITEBYTECODE", "1");
    quiet(&mut c);
    let k = crate::kit::Kit::start(c).map_err(failed)?;
    if let Some(child) = k.child() { crate::codex::bind(child); }
    let k = std::sync::Arc::new(k);
    *held = Some(k.clone());
    Ok(k)
}
