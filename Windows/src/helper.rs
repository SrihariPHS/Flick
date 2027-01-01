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

/// Codex is two programs: the one Flick talks to, and the one it runs its tool calls in. Without the second the AI can
/// talk but not touch the PC. It is looked for next to the first, under this name and no other.
struct Part {
    from: &'static str,
    sum: &'static str,
    size: u64,
    unpacked: u64,
    installed_sum: &'static str,
    to: &'static str,
}
#[cfg(target_arch = "aarch64")]
const PARTS: [Part; 2] = [
    Part { from: "codex-app-server-aarch64-pc-windows-msvc.exe.zst", sum: "0b6ba35a2f2b2b37212de1bfe011afeef9b91674b99989d0a68f97b6a13318d2", size: 71_333_536,
        unpacked: 260_933_936, installed_sum: "c1c479c9fe29ca4012ce49cfe90da6e1d0bb234de2d43d9758858f966b4ea358", to: "codex-app-server-0.179.0.exe" },
    Part { from: "codex-code-mode-host-aarch64-pc-windows-msvc.exe.zst", sum: "9188a8dc16199e89b8f717538e11181d213aef454ff2d4451223227b11cbe174", size: 19_409_709,
        unpacked: 63_572_272, installed_sum: "8b8ddb7e6cb568dfa9933e60a8bc58c9455ede40df0c6839f9cc46741b7e23c4", to: "codex-code-mode-host.exe" },
];
#[cfg(not(target_arch = "aarch64"))]
const PARTS: [Part; 2] = [
    Part { from: "codex-app-server-x86_64-pc-windows-msvc.exe.zst", sum: "899aee261bab474be554e654b8ba1d991aba5f618437d69c426a40ad9588a572", size: 77_254_827,
        unpacked: 309_374_768, installed_sum: "0b2fff4f7251cd133b451c667fe49f8e60d3d3f5f5b0b7493f128fa4869f68a1", to: "codex-app-server-0.179.0.exe" },
    Part { from: "codex-code-mode-host-x86_64-pc-windows-msvc.exe.zst", sum: "6a8fa15040cb4c8c1b407fcd8661608f59e89f43254057dfe38579155b476958", size: 20_537_553,
        unpacked: 67_982_128, installed_sum: "99dda69333934211bbe36af14bd281dfd9627f82926bb383dd48d40758217cfa", to: "codex-code-mode-host.exe" },
];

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
    dir().join(PARTS[0].to)
}
impl Part {
    fn present(&self) -> bool {
        dir().join(self.to).metadata().is_ok_and(|m| m.is_file() && m.len() == self.unpacked)
    }
}

/// Just metadata on the UI thread, even on a first launch.
pub fn ready() -> bool {
    PARTS.iter().all(Part::present)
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
    let mut missing: Vec<_> = PARTS.iter().filter(|p| !p.present()).collect();
    // Both files have their full length, but a launch or the tool host failed. Check them
    // off the UI thread and never redownload an intact program in a loop.
    if missing.is_empty() {
        missing.extend(PARTS.iter().filter(|p| !crate::install::checksum(&dir().join(p.to)).is_ok_and(|sum| sum == p.installed_sum)));
        if missing.is_empty() {
            return Err(("Windows may be blocking Codex. Check your antivirus, then try again.", "Codex failed with both files intact".into()));
        }
    }
    let all: u64 = missing.iter().map(|p| p.size).sum();
    let mut before = 0;
    for part in missing {
        fetch_part(part, before as f32 / all as f32, part.size as f32 / all as f32)?;
        before += part.size;
    }
    // Only the ones in use are kept.
    for f in std::fs::read_dir(dir()).into_iter().flatten().flatten().filter(|f| !PARTS.iter().any(|p| f.file_name().to_str() == Some(p.to))) {
        let _ = std::fs::remove_file(f.path());
    }
    Ok(())
}

/// One of them: `from` is how far the bar already is, `share` how much of it this one takes.
fn fetch_part(part: &Part, from: f32, share: f32) -> Result<(), (&'static str, String)> {
    let (packed, to) = (dir().join(part.from), dir().join(part.to));
    let start = Instant::now();
    let mut told = Instant::now() - Duration::from_secs(1);
    let mut tell = |far: f32, words: String, always: bool| {
        if always || told.elapsed() > Duration::from_millis(120) {
            told = Instant::now();
            post(AppEvent::Helper(Fetch::Getting(from + far * share * 0.99, words)));
        }
    };
    let mut why = String::new();
    for attempt in 0..5 {
        if attempt > 0 { std::thread::sleep(Duration::from_millis(500 << attempt)); }
        let first = std::fs::metadata(&packed).map_or(0, |m| m.len());
        let r = if first == part.size { Ok(()) } else {
            download("github.com", &format!("/openai/codex/releases/download/rust-v{VERSION}/{}", part.from), part.size, &packed, first, |done| {
                tell(done as f32 / part.size as f32 * 0.8, crate::unpack::left(done.saturating_sub(first), part.size - first, start.elapsed().as_secs_f64()), false);
            })
        };
        if let Err(e) = r {
            log(&format!("helper download, try {}: {e}", attempt + 1));
            why = e;
            continue;
        }
        // Unpacking takes a slow PC a minute or more: the bar keeps moving.
        tell(0.8, "Checking the download.".into(), true);
        match crate::unpack::unpack(&packed, part.sum, &to, |far| tell(0.8 + far * 0.2, "Nearly there.".into(), false)) {
            Ok(()) => {
                let _ = std::fs::remove_file(&packed);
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

// The official native Claude Code release. Size and SHA-256 come from its manifest.json.
// Keep it in Flick's own directory. Never replace the person's installation or settings.
const CLAUDE_VERSION: &str = "2.1.358";
#[cfg(target_arch = "aarch64")]
const CLAUDE: (&str, u64, &str) = ("win32-arm64", 348_887_200, "bc9602da2682680a21fdd6452c4abf99551d1cb2b119401a739c87b6fb370c1e");
#[cfg(not(target_arch = "aarch64"))]
const CLAUDE: (&str, u64, &str) = ("win32-x64", 328_540_832, "3aa9da6362ba934b2fd096415918aab8281aa8c9d0fd03341477de9fbfaf5454");

pub fn claude_exe() -> PathBuf {
    util::local_dir().join("claude").join(CLAUDE_VERSION).join("claude.exe")
}
pub fn claude_ready() -> bool {
    claude_exe().metadata().is_ok_and(|m| m.is_file() && m.len() == CLAUDE.1)
}

pub fn fetch_claude() {
    util::spawn("claude-helper", || {
        let result = match get_claude() {
            Ok(()) => Fetch::Done,
            Err(why) => Fetch::Failed(why.into()),
        };
        post(AppEvent::ClaudeHelper(result));
    });
}

fn get_claude() -> Result<(), &'static str> {
    let (arch, size, sum) = CLAUDE;
    let to = claude_exe();
    let part = to.with_extension("part");
    let save = "Flick couldn’t save Claude. Make some room, then try again.";
    std::fs::create_dir_all(to.parent().unwrap()).map_err(|_| save)?;
    if claude_ready() && crate::install::checksum(&to).is_ok_and(|s| s == sum) {
        return Err("Claude couldn’t start. Try again or choose another AI above.");
    }
    let path = format!("/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases/{CLAUDE_VERSION}/{arch}/claude.exe");
    let mut last = OFFLINE;
    for attempt in 0..3 {
        if attempt > 0 { std::thread::sleep(Duration::from_secs(attempt)); }
        let start = Instant::now();
        let mut told = None;
        let first = part.metadata().map_or(0, |m| m.len()).min(size);
        if first < size && download("storage.googleapis.com", &path, size, &part, first, |done| {
            if told.is_none_or(|t: Instant| t.elapsed() > Duration::from_millis(120)) {
                told = Some(Instant::now());
                let left = crate::unpack::left(done.saturating_sub(first), size - first, start.elapsed().as_secs_f64());
                post(AppEvent::ClaudeHelper(Fetch::Getting(done as f32 / size as f32, left)));
            }
        }).is_err() { last = OFFLINE; continue; }
        if crate::install::checksum(&part).is_ok_and(|s| s == sum) {
            return std::fs::rename(&part, &to).map_err(|_| save);
        }
        std::fs::remove_file(&part).map_err(|_| save)?;
        last = "The download was damaged. Try again or use another network.";
    }
    Err(last)
}
