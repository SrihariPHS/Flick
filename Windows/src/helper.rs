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
            download("github.com", &format!("/openai/codex/releases/download/rust-v{VERSION}/{}", FILE.0), FILE.2, &packed, first, |done| {
                if told.elapsed() > Duration::from_millis(120) {
                    told = Instant::now();
                    post(AppEvent::Helper(Fetch::Getting(done as f32 / FILE.2 as f32 * 0.8, crate::unpack::left(done.saturating_sub(first), FILE.2 - first, start.elapsed().as_secs_f64()))));
                }
            })
        };
        if let Err(e) = r {
            log(&format!("helper download, try {}: {e}", attempt + 1));
            why = e;
            continue;
        }
        // Unpacking takes a slow PC a minute or more: the bar keeps moving.
        post(AppEvent::Helper(Fetch::Getting(0.8, "Checking the download.".into())));
        match crate::unpack::unpack(&packed, FILE.1, &exe(), |part| {
            if told.elapsed() > Duration::from_millis(120) {
                told = Instant::now();
                post(AppEvent::Helper(Fetch::Getting(0.8 + part * 0.19, "Nearly there.".into())));
            }
        }) {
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
pub fn download(host: &str, resource: &str, total: u64, to: &std::path::Path, from: u64, mut progress: impl FnMut(u64)) -> Result<(), String> {
    unsafe {
        let session = open(WinHttpOpen(w!("Flick"), WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, PCWSTR::null(), PCWSTR::null(), 0), "open")?;
        let _ = WinHttpSetTimeouts(session.0, 15_000, 20_000, 30_000, 30_000);
        let host = wide(host);
        let site = open(WinHttpConnect(session.0, pcw(&host), INTERNET_DEFAULT_HTTPS_PORT, 0), "connect")?;
        let path = wide(resource);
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
        if done == total { Ok(()) } else { Err(format!("ended at {done} of {total}")) }
    }
}
