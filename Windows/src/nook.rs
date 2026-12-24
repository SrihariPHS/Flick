//! Shows Flick in Nook's island. The Windows side of `Notch.swift`: same messages, over a
//! named pipe only this user can open. See NOOK-LINK.md.

use std::io::Write;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::{json, Value};
use windows::core::PCWSTR;
use windows::Win32::Foundation::*;
use windows::Win32::Security::Authorization::*;
use windows::Win32::Security::*;
use windows::Win32::Storage::FileSystem::*;
use windows::Win32::System::Pipes::*;
use windows::Win32::System::Threading::*;
use windows::Win32::System::IO::*;

use crate::app::{post, AppEvent};
use crate::state::State;
use crate::util::{self, log, pcw, wide};

pub enum Event {
    Attached,
    Detached,
    Ask(String),
    Do(Value),
}

pub fn pipe_name() -> String {
    std::env::var("FLICK_NOOK_PIPE").unwrap_or_else(|_| format!("\\\\.\\pipe\\Flick.Nook.v1.{}", util::user_sid().unwrap_or_default()))
}

/// `--nook-test` with `FLICK_NOOK_PIPE`: any same-user client attaches, no prompt. For CI.
fn test_mode() -> bool {
    std::env::var("FLICK_NOOK_PIPE").is_ok() && std::env::args().any(|a| a == "--nook-test")
}

struct Shared {
    stop: HANDLE,
    out: Mutex<Option<Sender<Vec<u8>>>>,
    queued: AtomicU64,
    watching: AtomicBool,
    attached: AtomicBool,
    last: Mutex<String>,
    last_level: Mutex<f64>,
    decide: Mutex<Option<Sender<(String, bool)>>>,
    /// What the Nook at the other end understands. It says so after the hello.
    version: AtomicU64,
}
unsafe impl Send for Shared {}
unsafe impl Sync for Shared {}

#[derive(Default)]
pub struct Link {
    shared: Option<Arc<Shared>>,
}

impl Link {
    pub fn start(&mut self, approved: String) {
        if self.shared.is_some() {
            return;
        }
        let stop = unsafe { CreateEventW(None, true, false, PCWSTR::null()).unwrap_or_default() };
        let (dtx, drx) = channel();
        let shared = Arc::new(Shared { stop, out: Mutex::new(None), queued: AtomicU64::new(0), watching: AtomicBool::new(false), attached: AtomicBool::new(false),
            last: Mutex::new(String::new()), last_level: Mutex::new(-1.0), decide: Mutex::new(Some(dtx)), version: AtomicU64::new(1) });
        let s = shared.clone();
        util::spawn("nook", move || serve(s, approved, drx));
        self.shared = Some(shared);
    }

    pub fn stop(&mut self) {
        if let Some(s) = self.shared.take() {
            unsafe {
                let _ = SetEvent(s.stop);
            }
            *s.out.lock().unwrap() = None;
        }
    }

    pub fn decide(&self, path: String, yes: bool) {
        if let Some(s) = &self.shared {
            if let Some(tx) = s.decide.lock().unwrap().as_ref() {
                let _ = tx.send((path, yes));
            }
        }
    }

    /// Nook said which version it speaks. It gets everything again in that.
    pub fn speaks(&self, version: u64) {
        if let Some(s) = &self.shared {
            s.version.store(version.clamp(1, 2), Ordering::Relaxed);
            s.last.lock().unwrap().clear();
        }
    }

    pub fn watching(&self, on: bool) {
        if let Some(s) = &self.shared {
            s.watching.store(on, Ordering::Relaxed);
        }
    }

    fn line(&self, v: &Value) {
        let Some(s) = &self.shared else { return };
        if let Some(tx) = s.out.lock().unwrap().as_ref() {
            let mut body = serde_json::to_vec(v).unwrap_or_default();
            body.push(b'\n');
            let n = s.queued.fetch_add(body.len() as u64, Ordering::Relaxed);
            // A reader that has stopped reading must not hold Flick up.
            if n > 4_000_000 {
                log("nook stopped reading; dropping the link");
                unsafe {
                    let _ = SetEvent(s.stop);
                }
                return;
            }
            let _ = tx.send(body);
        }
    }

    /// Flick wants its typing box. With Nook attached, that's Nook's island.
    pub fn show(&self) {
        // It was asked for just now, by a key or a click that Flick got. Nook takes the keyboard in its place.
        unsafe {
            let _ = windows::Win32::UI::WindowsAndMessaging::AllowSetForegroundWindow(windows::Win32::UI::WindowsAndMessaging::ASFW_ANY);
        }
        self.line(&json!({"show": "show"}));
    }

    /// Sends what changed. Called on every redraw, so nothing has to ask.
    pub fn push(&self, st: &State, row: impl FnOnce() -> (Vec<Value>, bool)) {
        let Some(s) = &self.shared else { return };
        if !s.attached.load(Ordering::Relaxed) {
            return;
        }
        if st.call && s.watching.load(Ordering::Relaxed) {
            let mut last = s.last_level.lock().unwrap();
            if (st.level - *last).abs() > 0.04 {
                *last = st.level;
                drop(last);
                self.line(&json!({"level": (st.level * 100.0).round() / 100.0}));
            }
        }
        let body = json!({"state": if s.version.load(Ordering::Relaxed) > 1 { let (row, full) = row(); st.nook2(row, full) } else { st.nook() }}).to_string();
        let mut last = s.last.lock().unwrap();
        if *last == body {
            return;
        }
        *last = body.clone();
        drop(last);
        if let Ok(v) = serde_json::from_str(&body) {
            self.line(&v);
        }
    }
}

fn security(sid: &str) -> Option<SECURITY_ATTRIBUTES> {
    let sddl = wide(&format!("D:P(D;;GA;;;NU)(A;;GRGW;;;{sid})"));
    let mut sd = PSECURITY_DESCRIPTOR::default();
    unsafe {
        ConvertStringSecurityDescriptorToSecurityDescriptorW(pcw(&sddl), SDDL_REVISION_1, &mut sd, None).ok()?;
    }
    Some(SECURITY_ATTRIBUTES { nLength: std::mem::size_of::<SECURITY_ATTRIBUTES>() as u32, lpSecurityDescriptor: sd.0, bInheritHandle: false.into() })
}

/// Waits for an overlapped operation, the stop event or `ms`. Returns bytes, or None.
unsafe fn wait(pipe: HANDLE, ov: &mut OVERLAPPED, stop: HANDLE, ms: u32) -> Option<u32> {
    let r = WaitForMultipleObjects(&[ov.hEvent, stop], false, ms);
    if r != WAIT_OBJECT_0 {
        let _ = CancelIoEx(pipe, Some(ov));
        let mut n = 0;
        let _ = GetOverlappedResult(pipe, ov, &mut n, true);
        return None;
    }
    let mut n = 0;
    GetOverlappedResult(pipe, ov, &mut n, false).ok().map(|_| n)
}

fn serve(s: Arc<Shared>, mut approved: String, decisions: Receiver<(String, bool)>) {
    let Some(sid) = util::user_sid() else { return };
    let name = wide(&pipe_name());
    let mut refused: Vec<String> = vec![];
    let mut first = true;
    let mut spare: Option<HANDLE> = None;
    // Two instances, so Flick keeps the name between clients and nothing else can take it.
    let create = |first: bool| unsafe {
        let sa = security(&sid);
        CreateNamedPipeW(pcw(&name), PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED | if first { FILE_FLAG_FIRST_PIPE_INSTANCE } else { FILE_FLAGS_AND_ATTRIBUTES(0) },
            PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_REJECT_REMOTE_CLIENTS, 2, 65536, 65536, 0, sa.as_ref().map(|a| a as *const _))
    };
    loop {
        if unsafe { WaitForSingleObject(s.stop, 0) } == WAIT_OBJECT_0 {
            if let Some(h) = spare.take() {
                unsafe {
                    let _ = CloseHandle(h);
                }
            }
            return;
        }
        let pipe = spare.take().unwrap_or_else(|| create(first));
        if pipe.is_invalid() {
            log("nook pipe is taken by another process; the link is off");
            return;
        }
        first = false;
        let ev = unsafe { CreateEventW(None, true, false, PCWSTR::null()).unwrap_or_default() };
        let mut ov = OVERLAPPED { hEvent: ev, ..Default::default() };
        let connected = unsafe {
            match ConnectNamedPipe(pipe, Some(&mut ov)) {
                Ok(()) => true,
                Err(e) if e.code() == ERROR_PIPE_CONNECTED.to_hresult() => true,
                Err(e) if e.code() == ERROR_IO_PENDING.to_hresult() => wait(pipe, &mut ov, s.stop, INFINITE).is_some(),
                Err(_) => false,
            }
        };
        if connected {
            let next = create(false);
            if !next.is_invalid() {
                spare = Some(next);
            }
            if let Some(path) = check(pipe, &sid) {
                let name = std::path::Path::new(&path).file_name().map(|f| f.to_string_lossy().to_lowercase()).unwrap_or_default();
                let mut allow = test_mode() || (!approved.is_empty() && approved.eq_ignore_ascii_case(&path));
                // Only Nook may ask, and only once per path until Flick next starts.
                if !allow && name == "nook.exe" && !refused.contains(&path) {
                    post(AppEvent::Nook(Event::Ask(path.clone())));
                    loop {
                        match decisions.recv_timeout(Duration::from_secs(120)) {
                            Ok((p, yes)) if p == path => {
                                allow = yes;
                                if yes {
                                    approved = path.clone();
                                } else {
                                    refused.push(path.clone());
                                }
                                break;
                            }
                            Ok(_) => continue,
                            Err(RecvTimeoutError::Timeout) | Err(RecvTimeoutError::Disconnected) => break,
                        }
                    }
                }
                if allow {
                    attached(&s, pipe);
                }
            }
        }
        unsafe {
            let _ = DisconnectNamedPipe(pipe);
            let _ = CloseHandle(pipe);
            let _ = CloseHandle(ev);
        }
    }
}

/// The client must be this user, and an app named Nook.exe. Returns its full image path.
fn check(pipe: HANDLE, sid: &str) -> Option<String> {
    unsafe {
        let mut pid = 0;
        GetNamedPipeClientProcessId(pipe, &mut pid).ok()?;
        let h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid).ok()?;
        let theirs = util::token_sid(h);
        let image = util::process_image(h);
        let _ = CloseHandle(h);
        if theirs.as_deref() != Some(sid) {
            log("nook link refused a client from another user");
            return None;
        }
        image
    }
}

fn attached(s: &Arc<Shared>, pipe: HANDLE) {
    let (tx, rx) = channel::<Vec<u8>>();
    *s.out.lock().unwrap() = Some(tx);
    s.queued.store(0, Ordering::Relaxed);
    s.version.store(1, Ordering::Relaxed);
    *s.last.lock().unwrap() = String::new();
    s.attached.store(true, Ordering::Relaxed);
    let raw = pipe.0 as isize;
    let w = s.clone();
    let writer = std::thread::spawn(move || {
        let pipe = HANDLE(raw as _);
        let ev = unsafe { CreateEventW(None, true, false, PCWSTR::null()).unwrap_or_default() };
        for body in rx {
            let mut ov = OVERLAPPED { hEvent: ev, ..Default::default() };
            let ok = unsafe {
                match WriteFile(pipe, Some(&body), None, Some(&mut ov)) {
                    Ok(()) => true,
                    Err(e) if e.code() == ERROR_IO_PENDING.to_hresult() => wait(pipe, &mut ov, w.stop, 2000).is_some(),
                    Err(_) => false,
                }
            };
            w.queued.fetch_sub(body.len() as u64, Ordering::Relaxed);
            if !ok {
                unsafe {
                    let _ = CancelIoEx(pipe, None);
                }
                break;
            }
        }
        unsafe {
            let _ = CloseHandle(ev);
        }
    });
    let link = Link { shared: Some(s.clone()) };
    link.line(&json!({"hello": "flick", "version": 2}));
    log("nook attached");
    post(AppEvent::Nook(Event::Attached));
    // Reads lines until Nook goes away or Flick stops.
    let ev = unsafe { CreateEventW(None, true, false, PCWSTR::null()).unwrap_or_default() };
    let mut buf = vec![0u8; 65536];
    let mut pending: Vec<u8> = vec![];
    loop {
        let mut ov = OVERLAPPED { hEvent: ev, ..Default::default() };
        let n = unsafe {
            match ReadFile(pipe, Some(&mut buf), None, Some(&mut ov)) {
                Ok(()) => {
                    let mut n = 0;
                    let _ = GetOverlappedResult(pipe, &ov, &mut n, false);
                    Some(n)
                }
                Err(e) if e.code() == ERROR_IO_PENDING.to_hresult() => wait(pipe, &mut ov, s.stop, INFINITE),
                Err(_) => None,
            }
        };
        let Some(n) = n.filter(|n| *n > 0) else { break };
        pending.extend_from_slice(&buf[..n as usize]);
        if pending.len() > 1_000_000 {
            break;
        }
        while let Some(end) = pending.iter().position(|&b| b == b'\n') {
            let line: Vec<u8> = pending.drain(..=end).collect();
            if let Ok(v) = serde_json::from_slice::<Value>(&line[..line.len() - 1]) {
                if v.get("do").is_some() {
                    post(AppEvent::Nook(Event::Do(v)));
                }
            }
        }
    }
    s.attached.store(false, Ordering::Relaxed);
    s.watching.store(false, Ordering::Relaxed);
    *s.out.lock().unwrap() = None;
    let _ = writer.join();
    unsafe {
        let _ = CloseHandle(ev);
    }
    post(AppEvent::Nook(Event::Detached));
}

/// `Flick.exe --nook-probe`: connects as Nook would, prints the hello and the first state.
pub fn probe() -> i32 {
    let name = wide(&pipe_name());
    unsafe {
        let mut h = HANDLE::default();
        for _ in 0..50 {
            match CreateFileW(pcw(&name), (GENERIC_READ | GENERIC_WRITE).0, FILE_SHARE_NONE, None, OPEN_EXISTING, FILE_FLAGS_AND_ATTRIBUTES(0), None) {
                Ok(x) => {
                    h = x;
                    break;
                }
                Err(_) => std::thread::sleep(Duration::from_millis(200)),
            }
        }
        if h.is_invalid() {
            eprintln!("no pipe");
            return 2;
        }
        let mut got = String::new();
        let mut buf = [0u8; 65536];
        let mut lines = 0;
        while lines < 2 {
            let mut n = 0;
            if ReadFile(h, Some(&mut buf), Some(&mut n), None).is_err() || n == 0 {
                break;
            }
            got.push_str(&String::from_utf8_lossy(&buf[..n as usize]));
            lines = got.matches('\n').count();
        }
        // As Nook does: the version it speaks, and then another Flick beside the first.
        let msg = b"{\"do\":\"watch\",\"on\":true}\n{\"do\":\"hello\",\"version\":2}\n{\"do\":\"add\"}\n";
        let mut n = 0;
        let _ = WriteFile(h, Some(msg), Some(&mut n), None);
        while !got.contains("\"title\":\"Flick 2") {
            let mut n = 0;
            if ReadFile(h, Some(&mut buf), Some(&mut n), None).is_err() || n == 0 {
                break;
            }
            got.push_str(&String::from_utf8_lossy(&buf[..n as usize]));
        }
        let mut out = std::io::stdout();
        let _ = out.write_all(got.as_bytes());
        let _ = out.flush();
        let _ = CloseHandle(h);
        if got.contains("\"hello\":\"flick\"") && got.contains("\"state\"") { 0 } else { 1 }
    }
}
