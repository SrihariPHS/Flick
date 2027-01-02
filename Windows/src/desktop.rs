//! The PC controls Codex can call, run by Flick itself: UI Automation to read and press,
//! SendInput for keys, typing and pointer, GDI and WIC for pictures, and the Start menu's
//! app list to open things. The Windows counterpart of the Mac's `engine/main.swift`.
//!
//! Foreground steps check, before each one, that the target window is still in front.
//! If the person has switched to something else, the batch stops and says so.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU64, Ordering};
use std::sync::Arc;
use std::sync::mpsc::{channel, Receiver, Sender};
use std::time::{Duration, Instant};

use serde_json::{json, Value};
use windows::core::{Interface, BSTR, PCWSTR};
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Dwm::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::Graphics::Imaging::*;
use windows::Win32::Storage::FileSystem::*;
use windows::Win32::System::Com::StructuredStorage::*;
use windows::Win32::System::Com::*;
use windows::Win32::System::SystemInformation::{GetLocalTime, GetSystemTimeAsFileTime};
use windows::Win32::System::Threading::*;
use windows::Win32::UI::Accessibility::*;
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::agent::{Glance, Input, Tools};
use crate::turn;
use crate::util::{self, pcw, wide};

/// The last window the person was using before Flick came forward.
pub static FRONT: AtomicIsize = AtomicIsize::new(0);
/// The window the task works in now, for the glow on its screen.
pub static WORKING_WINDOW: AtomicIsize = AtomicIsize::new(0);

// ------------------------------------------------------------------------------- windows

#[derive(Clone, Debug)]
pub struct Window {
    pub hwnd: HWND,
    pub pid: u32,
    pub title: String,
    pub exe: String,
    pub app: String,
}

fn title(h: HWND) -> String {
    let mut buf = [0u16; 512];
    let n = unsafe { GetWindowTextW(h, &mut buf) };
    String::from_utf16_lossy(&buf[..n.max(0) as usize])
}

pub fn cloaked(h: HWND) -> bool {
    let mut c = 0u32;
    unsafe { DwmGetWindowAttribute(h, DWMWA_CLOAKED, &mut c as *mut u32 as _, 4).is_ok() && c != 0 }
}

fn pid_of(h: HWND) -> u32 {
    let mut pid = 0;
    unsafe {
        GetWindowThreadProcessId(h, Some(&mut pid));
    }
    pid
}

/// An exe's "File description", the name people know an app by.
fn description(path: &str) -> Option<String> {
    unsafe {
        let p = wide(path);
        let size = GetFileVersionInfoSizeW(pcw(&p), None);
        if size == 0 {
            return None;
        }
        let mut buf = vec![0u8; size as usize];
        GetFileVersionInfoW(pcw(&p), None, size, buf.as_mut_ptr() as _).ok()?;
        let mut ptr = std::ptr::null_mut();
        let mut len = 0u32;
        let q = wide("\\VarFileInfo\\Translation");
        if !VerQueryValueW(buf.as_ptr() as _, pcw(&q), &mut ptr, &mut len).as_bool() || len < 4 {
            return None;
        }
        let t = std::slice::from_raw_parts(ptr as *const u16, 2);
        let q = wide(&format!("\\StringFileInfo\\{:04x}{:04x}\\FileDescription", t[0], t[1]));
        if !VerQueryValueW(buf.as_ptr() as _, pcw(&q), &mut ptr, &mut len).as_bool() || len == 0 {
            return None;
        }
        let s = String::from_utf16_lossy(std::slice::from_raw_parts(ptr as *const u16, len as usize)).trim_end_matches('\0').trim().to_string();
        (!s.is_empty()).then_some(s)
    }
}

fn stem(path: &str) -> String {
    std::path::Path::new(path).file_stem().map(|s| s.to_string_lossy().to_string()).unwrap_or_default()
}

pub fn describe(h: HWND) -> Window {
    let pid = pid_of(h);
    let exe = util::pid_image(pid).unwrap_or_default();
    let t = title(h);
    let app = if stem(&exe).eq_ignore_ascii_case("ApplicationFrameHost") || exe.is_empty() {
        t.clone()
    } else {
        description(&exe).unwrap_or_else(|| stem(&exe))
    };
    Window { hwnd: h, pid, title: t, exe, app }
}

/// The name of the app that owns a window, for the composer's footer.
pub fn app_name(h: HWND) -> String {
    FRONT.store(h.0 as isize, Ordering::Relaxed);
    let w = describe(unsafe { GetAncestor(h, GA_ROOTOWNER) });
    let a = w.app;
    // "Windows Explorer" is the desktop and taskbar too.
    if a.is_empty() { "PC".into() } else { a }
}

pub fn windows() -> Vec<Window> {
    unsafe extern "system" fn each(h: HWND, l: LPARAM) -> windows::core::BOOL {
        let list = &mut *(l.0 as *mut Vec<HWND>);
        if IsWindowVisible(h).as_bool() && GetWindow(h, GW_OWNER).map(|o| o.is_invalid()).unwrap_or(true) {
            let ex = GetWindowLongW(h, GWL_EXSTYLE) as u32;
            if ex & WS_EX_TOOLWINDOW.0 == 0 {
                list.push(h);
            }
        }
        true.into()
    }
    let mut hs: Vec<HWND> = vec![];
    unsafe {
        let _ = EnumWindows(Some(each), LPARAM(&mut hs as *mut _ as isize));
    }
    let me = std::process::id();
    let mut out: Vec<Window> = hs
        .into_iter()
        .filter(|h| !cloaked(*h) && !title(*h).is_empty())
        .map(describe)
        .filter(|w| w.pid != me && w.title != "Program Manager")
        .collect();
    let fg = unsafe { GetForegroundWindow() };
    if let Some(i) = out.iter().position(|w| w.hwnd == fg) {
        let w = out.remove(i);
        out.insert(0, w);
    }
    out
}

fn score(w: &Window, want: &str) -> u32 {
    let want = want.trim().to_lowercase();
    let want = want.trim_end_matches(".exe");
    let app = w.app.to_lowercase();
    let exe = stem(&w.exe).to_lowercase();
    let t = w.title.to_lowercase();
    if app == want || exe == want {
        return 4;
    }
    if t.ends_with(&format!("- {want}")) || t.ends_with(&format!("– {want}")) || t == want {
        return 3;
    }
    if app.contains(want) || exe.contains(want) {
        return 2;
    }
    if t.contains(want) {
        return 1;
    }
    0
}

/// The window an `app` argument means. "front" or empty is the window in front, or the one
/// the person was using before Flick came forward.
pub fn find(app: &str) -> Option<Window> {
    let all = windows();
    let a = app.trim();
    if a.is_empty() || a.eq_ignore_ascii_case("front") {
        let fg = unsafe { GetForegroundWindow() };
        let fg = if pid_of(fg) == std::process::id() { HWND(FRONT.load(Ordering::Relaxed) as _) } else { fg };
        return all.into_iter().find(|w| w.hwnd == fg).or_else(|| windows().into_iter().next());
    }
    if let Ok(pid) = a.parse::<u32>() {
        return all.into_iter().find(|w| w.pid == pid);
    }
    let best = all.iter().map(|w| score(w, a)).max().unwrap_or(0);
    if best == 0 {
        return None;
    }
    all.into_iter().find(|w| score(w, a) == best)
}

/// The windows a task works in, by the name it calls them: which one, when it last was, and which others there were then.
#[derive(Default)]
struct Aim { task: (u64, u64), asked: (isize, u32), at: HashMap<String, (isize, u32, Vec<isize>)>, own: Vec<isize> }
thread_local! { static AIM: std::cell::RefCell<Aim> = std::cell::RefCell::default(); }

fn aim_key(app: &str) -> String { let a = app.trim().to_lowercase(); if a.is_empty() { "front".into() } else { a } }

/// From here on this name means this window, and so does "front".
fn aim(app: &str, w: &Window) {
    WORKING_WINDOW.store(w.hwnd.0 as isize, Ordering::Relaxed);
    let now = (w.hwnd.0 as isize, crate::hands::clock(), windows().iter().map(|w| w.hwnd.0 as isize).collect::<Vec<_>>());
    AIM.with(|a| { let at = &mut a.borrow_mut().at; at.insert("front".into(), now.clone()); at.insert(aim_key(app), now); });
}

/// The window a step is for. "Explorer" means the one this task has worked in, even if the person has gone to another
/// Explorer window since, and "front" is not wherever they have gone. A new window is followed if Flick's own step brought it,
/// or if it belongs to the one worked in. One that came while they used the PC can be theirs.
fn aimed(app: &str) -> Option<Window> {
    let best = find(app);
    let key = aim_key(app);
    let kept = AIM.with(|a| {
        let a = a.borrow();
        a.at.get(&key).cloned().or_else(|| {
            if key != "front" || a.asked.0 == 0 { return None; }
            let h = HWND(a.asked.0 as _);
            let h = if pid_of(h) == std::process::id() { HWND(FRONT.load(Ordering::Relaxed) as _) } else { root(h) };
            Some((h.0 as isize, a.asked.1, windows().iter().map(|w| w.hwnd.0 as isize).collect()))
        })
    });
    let Some((h, when, others)) = kept else { return best };
    let h = HWND(h as _);
    let ours = |b: HWND| !others.contains(&(b.0 as isize)) && (root(b) == root(h) || AIM.with(|a| a.borrow().own.contains(&(b.0 as isize))));
    if best.as_ref().is_none_or(|b| b.hwnd == h || ours(b.hwnd)) || !crate::hands::after(when) { return best; }
    if h.is_invalid() || !unsafe { IsWindowVisible(h) }.as_bool() || cloaked(h) { return best; }
    let w = describe(h);
    if key == "front" || score(&w, app.trim()) > 0 { Some(w) } else { best }
}

/// The window at the bottom of a window's boxes and menus.
fn root(h: HWND) -> HWND { unsafe { GetAncestor(h, GA_ROOTOWNER) } }

/// The windows of a program that can be seen.
fn shown_by(pid: u32) -> Vec<isize> {
    unsafe extern "system" fn look(h: HWND, list: LPARAM) -> windows::core::BOOL {
        let (pid, list) = unsafe { &mut *(list.0 as *mut (u32, Vec<isize>)) };
        if pid_of(h) == *pid && unsafe { IsWindowVisible(h) }.as_bool() { list.push(h.0 as isize); }
        true.into()
    }
    let mut list = (pid, vec![]);
    let _ = unsafe { EnumWindows(Some(look), LPARAM(&mut list as *mut (u32, Vec<isize>) as isize)) };
    list.1
}

/// Where a step belongs: a window, with its boxes and what its app opens from now on. Another window of the same app that
/// was already there is not part of it, as the person can be at work in that one. Nor is one that came up after they
/// touched the PC: they can have opened it themselves.
struct Place { window: HWND, root: HWND, pid: u32, old: Vec<isize>, new: std::cell::RefCell<Vec<isize>> }
impl Place {
    fn of(window: HWND, pid: u32) -> Place { Place { window, root: root(window), pid, old: shown_by(pid), new: Default::default() } }
    fn has(&self, h: HWND) -> bool {
        if h.is_invalid() { return false; }
        let r = root(h);
        if h == self.window || r == self.window || r == self.root { return true; }
        let (h, r, mut new) = (h.0 as isize, r.0 as isize, self.new.borrow_mut());
        if new.contains(&r) { return true; }
        let came = (pid_of(HWND(r as _)) == self.pid || pid_of(HWND(h as _)) == self.pid) && !self.old.contains(&h) && !self.old.contains(&r) && !crate::hands::since();
        if came { new.push(r); }
        came
    }
    fn in_front(&self) -> bool { self.has(unsafe { GetForegroundWindow() }) }
}

thread_local! {
    /// The task this thread works for: the count of ended ones, and what it was when this one began.
    static TASK: std::cell::RefCell<Option<(Arc<AtomicU64>, u64)>> = const { std::cell::RefCell::new(None) };
}
const STOPPED: &str = "Stopped by the user. Do nothing more.";
/// The person has stopped the task this thread works for.
fn stopped() -> bool {
    TASK.with(|t| t.borrow().as_ref().is_some_and(|(now, mine)| now.load(Ordering::Acquire) != *mine))
}
/// Waits, but not a moment longer once the task is stopped.
fn pause(ms: u64) -> Result<(), String> {
    let end = Instant::now() + Duration::from_millis(ms);
    loop {
        if stopped() { return Err(STOPPED.into()); }
        let left = end.saturating_duration_since(Instant::now());
        if left.is_zero() { return Ok(()); }
        std::thread::sleep(left.min(Duration::from_millis(30)));
    }
}

/// Brings a window forward. Windows only lets the foreground app do this, so Flick joins
/// the foreground thread's input queue for the moment it asks.
pub fn bring(h: HWND) -> bool {
    if stopped() { return false; }
    unsafe {
        if IsIconic(h).as_bool() {
            let _ = ShowWindow(h, SW_RESTORE);
        }
        let fg = GetForegroundWindow();
        if fg == h {
            return true;
        }
        let me = GetCurrentThreadId();
        let theirs = GetWindowThreadProcessId(fg, None);
        let joined = theirs != 0 && theirs != me && AttachThreadInput(me, theirs, true).as_bool();
        let _ = SetForegroundWindow(h);
        let _ = BringWindowToTop(h);
        if joined {
            let _ = AttachThreadInput(me, theirs, false);
        }
        let end = Instant::now() + Duration::from_millis(600);
        while Instant::now() < end {
            if GetAncestor(GetForegroundWindow(), GA_ROOTOWNER) == h || GetForegroundWindow() == h {
                return true;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        // A tap of Alt unlocks SetForegroundWindow for this process.
        tap(VK_MENU);
        let _ = SetForegroundWindow(h);
        std::thread::sleep(Duration::from_millis(80));
        GetAncestor(GetForegroundWindow(), GA_ROOTOWNER) == h
    }
}

// ------------------------------------------------------------------------------- input

/// Everything Flick presses and types goes through here, and nothing does once the task is stopped. Keys and buttons that
/// are down are still let go.
fn send(inputs: &[INPUT]) {
    let harmless = |i: &INPUT| unsafe {
        if i.r#type == INPUT_KEYBOARD { i.Anonymous.ki.dwFlags.contains(KEYEVENTF_KEYUP) } else { matches!(i.Anonymous.mi.dwFlags, f if f == MOUSEEVENTF_LEFTUP || f == MOUSE_EVENT_FLAGS(0)) }
    };
    if stopped() && !inputs.iter().all(harmless) { return; }
    unsafe {
        SendInput(inputs, std::mem::size_of::<INPUT>() as i32);
    }
    crate::hands::sent();
}

fn key(vk: VIRTUAL_KEY, up: bool) -> INPUT {
    let extended = matches!(vk, VK_LEFT | VK_RIGHT | VK_UP | VK_DOWN | VK_HOME | VK_END | VK_PRIOR | VK_NEXT | VK_INSERT | VK_DELETE | VK_RMENU | VK_RCONTROL | VK_LWIN | VK_RWIN);
    let mut flags = if up { KEYEVENTF_KEYUP } else { KEYBD_EVENT_FLAGS(0) };
    if extended {
        flags |= KEYEVENTF_EXTENDEDKEY;
    }
    INPUT { r#type: INPUT_KEYBOARD, Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: vk, wScan: 0, dwFlags: flags, time: 0, dwExtraInfo: crate::hands::OURS } } }
}

fn tap(vk: VIRTUAL_KEY) {
    send(&[key(vk, false), key(vk, true)]);
}

/// Returns once the app in front has taken the keys sent so far. A message is answered only when the app comes
/// back for its next one, so a few in a row mean the key before them has been dealt with.
pub fn taken() {
    unsafe {
        let mut info = GUITHREADINFO { cbSize: std::mem::size_of::<GUITHREADINFO>() as u32, ..Default::default() };
        let _ = GetGUIThreadInfo(0, &mut info);
        let to = if info.hwndFocus.is_invalid() { GetForegroundWindow() } else { info.hwndFocus };
        for _ in 0..4 {
            if to.is_invalid() || SendMessageTimeoutW(to, WM_NULL, WPARAM(0), LPARAM(0), SMTO_ABORTIFHUNG, 300, None).0 == 0 {
                break;
            }
        }
    }
    std::thread::sleep(Duration::from_millis(2));
}

/// Waits until the app in front has dealt with what Flick pressed just before, for 3 seconds at most. Text goes straight
/// to a box, so it would get there ahead of a key that is still on its way to open another one.
fn caught_up() {
    if !crate::hands::just_sent(3000) { return; }
    let end = Instant::now() + Duration::from_secs(3);
    let mut answers = 0;
    while answers < 4 && Instant::now() < end && !stopped() {
        let front = unsafe { GetForegroundWindow() };
        let answered = !front.is_invalid() && unsafe { SendMessageTimeoutW(front, WM_NULL, WPARAM(0), LPARAM(0), SMTO_ABORTIFHUNG, 100, None) }.0 != 0;
        if answered { answers += 1; } else { answers = 0; std::thread::sleep(Duration::from_millis(5)); }
    }
    std::thread::sleep(Duration::from_millis(2));
}

/// Waits until an app that has only just started has gone quiet, for 3 seconds at most. The new Notepad shows its
/// text box before it loads the document, and that load throws away what was typed or puts the caret elsewhere.
/// Most of that time has often gone by already while the model was thinking (`at_rest`).
fn started(pid: u32) {
    const TICKS: u64 = 10_000; // in a millisecond
    let read = |f: FILETIME| (f.dwHighDateTime as u64) << 32 | f.dwLowDateTime as u64;
    let seen = CALM.lock().unwrap_or_else(|e| e.into_inner()).filter(|c| c.0 == pid);
    unsafe {
        let Ok(process) = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) else { return };
        // When it started and how much it has worked since, both in FILETIME ticks.
        let times = || {
            let (mut born, mut gone, mut kernel, mut user) = Default::default();
            GetProcessTimes(process, &mut born, &mut gone, &mut kernel, &mut user).ok().map(|_| (read(born), read(kernel) + read(user)))
        };
        let end = Instant::now() + Duration::from_secs(3);
        let (mut calm, mut last) = (0, times());
        if let (Some((_, was, at)), Some((_, now))) = (seen, last) {
            if crate::outcome::at_rest(now.saturating_sub(was) / TICKS, at.elapsed()) { calm = 2; }
        }
        while let (Some((born, worked)), true) = (last, calm < 2 && Instant::now() < end) {
            if read(GetSystemTimeAsFileTime()).saturating_sub(born) > 10_000 * TICKS {
                break;
            }
            std::thread::sleep(Duration::from_millis(100));
            last = times();
            calm = if last.is_some_and(|(_, now)| now - worked < 10 * TICKS) { calm + 1 } else { 0 };
        }
        let _ = CloseHandle(process);
    }
}

/// An app Flick has just opened, how much it had worked by then in FILETIME ticks, and when that was.
static CALM: std::sync::Mutex<Option<(u32, u64, Instant)>> = std::sync::Mutex::new(None);

/// Remembers how much an app has worked so far, for `started`.
fn note_work(pid: u32) {
    let read = |f: FILETIME| (f.dwHighDateTime as u64) << 32 | f.dwLowDateTime as u64;
    let (mut born, mut gone, mut kernel, mut user) = Default::default();
    let done = unsafe {
        OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid).ok().and_then(|p| {
            let r = GetProcessTimes(p, &mut born, &mut gone, &mut kernel, &mut user);
            let _ = CloseHandle(p);
            r.ok()
        })
    };
    *CALM.lock().unwrap_or_else(|e| e.into_inner()) = done.map(|_| (pid, read(kernel) + read(user), Instant::now()));
}

fn class_of(h: HWND) -> String {
    let mut class = [0u16; 64];
    let n = unsafe { GetClassNameW(h, &mut class) };
    String::from_utf16_lossy(&class[..n.max(0) as usize]).to_lowercase()
}

/// The control with the keyboard, and its class.
fn focused() -> Option<(HWND, String)> {
    let mut info = GUITHREADINFO { cbSize: std::mem::size_of::<GUITHREADINFO>() as u32, ..Default::default() };
    unsafe { GetGUIThreadInfo(0, &mut info) }.ok()?;
    Some((info.hwndFocus, class_of(info.hwndFocus)))
}

/// What is selected in a standard text box; the same place twice when nothing is.
fn selection(h: HWND) -> Option<(u32, u32)> {
    let (mut a, mut b) = (0u32, 0u32);
    let asked = unsafe { SendMessageTimeoutW(h, windows::Win32::UI::Controls::EM_GETSEL, WPARAM(&mut a as *mut u32 as usize), LPARAM(&mut b as *mut u32 as isize), SMTO_ABORTIFHUNG, 300, None) };
    (asked.0 != 0 || b != 0).then_some((a, b))
}

/// Where the caret is in the text box with the keyboard, if it is one that says so.
pub fn caret() -> Option<(u32, u32)> {
    let (h, class) = focused()?;
    (class == "edit" || class.contains(".edit.") || class.contains("richedit")).then(|| selection(h)).flatten()
}

/// The document of this window, if it is of the kind the new Notepad uses.
fn page_of(window: HWND) -> Option<HWND> {
    unsafe extern "system" fn look(h: HWND, found: LPARAM) -> windows::core::BOOL {
        // Every tab has its own, and only the one in front shows.
        let yes = class_of(h).starts_with("richedit") && unsafe { IsWindowVisible(h) }.as_bool();
        if yes { unsafe { *(found.0 as *mut HWND) = h }; }
        (!yes).into()
    }
    let mut found = HWND::default();
    let _ = unsafe { EnumChildWindows(Some(window), Some(look), LPARAM(&mut found as *mut HWND as isize)) };
    (!found.is_invalid()).then_some(found)
}

/// Puts the keyboard on the page when something else of the app has it that takes no text, like the tip that the new
/// Notepad shows a new user. What was typed there went nowhere.
fn to_page(uia: &Uia) {
    let Some(page) = focused().filter(|f| f.1 == XAML).and_then(|_| page_of(unsafe { GetForegroundWindow() })) else { return };
    let box_has_it = || unsafe { uia.a.GetFocusedElement().and_then(|e| e.CurrentControlType()) }.is_ok_and(|t| t == UIA_EditControlTypeId || t == UIA_ComboBoxControlTypeId);
    let there = || focused().is_some_and(|f| f.0 == page);
    // A new tab gives it to the page by itself, a moment later.
    let end = Instant::now() + Duration::from_millis(400);
    while !there() && !box_has_it() && !stopped() {
        if Instant::now() > end {
            unsafe {
                let (me, them) = (GetCurrentThreadId(), GetWindowThreadProcessId(page, None));
                if AttachThreadInput(me, them, true).as_bool() {
                    let _ = SetFocus(Some(page));
                    let _ = AttachThreadInput(me, them, false);
                }
            }
            util::log("put the keyboard on the page");
            return;
        }
        std::thread::sleep(Duration::from_millis(15));
    }
}

/// What a XAML window's class is. It looks up which character a key event carries only when it gets to it.
const XAML: &str = "inputsitewindowclass";

/// The standard text box with the keyboard, if that is where the caret is, and the class of what has it.
fn text_box() -> (Option<HWND>, String) {
    // A new tab in Notepad has the keyboard on its frame first and on the page a moment later.
    let end = Instant::now() + Duration::from_millis(1500);
    let (h, class) = loop {
        let Some((h, class)) = focused() else { return (None, String::new()) };
        if class != XAML || Instant::now() > end || page_of(unsafe { GetForegroundWindow() }).is_none() { break (h, class) }
        std::thread::sleep(Duration::from_millis(30));
    };
    util::log(&format!("typing into {class}"));
    ((class == "edit" || class.contains(".edit.") || class.contains("richedit") || class == "scintilla").then_some(h), class)
}

/// Waits until this window has seen Ctrl, Alt and Shift let go. Windows hands an app its posted messages before real
/// keys, so a Return posted right after Ctrl+A was Ctrl+Return to it, and the line break was lost. Tells whether Caps Lock is on.
fn let_go(window: HWND) -> bool {
    unsafe {
        let (me, them) = (GetCurrentThreadId(), GetWindowThreadProcessId(window, None));
        let shared = them != 0 && them != me && AttachThreadInput(me, them, true).as_bool();
        let end = Instant::now() + Duration::from_millis(500);
        while shared && Instant::now() < end && [VK_CONTROL, VK_MENU, VK_SHIFT].iter().any(|k| GetKeyState(k.0 as i32) < 0) {
            std::thread::sleep(Duration::from_millis(4));
        }
        let caps = GetKeyState(VK_CAPITAL.0 as i32) & 1 != 0;
        if shared { let _ = AttachThreadInput(me, them, false); }
        caps
    }
}

/// Selects everything in what has the keyboard. A standard text box is told to: the new Notepad hears of Ctrl late while
/// it is busy, and typed an "a" over the page instead.
fn select_all() {
    caught_up();
    if let Some((h, _)) = focused().filter(|(_, class)| class == "edit" || class.contains(".edit.") || class.contains("richedit")) {
        let told = unsafe { SendMessageTimeoutW(h, windows::Win32::UI::Controls::EM_SETSEL, WPARAM(0), LPARAM(-1), SMTO_ABORTIFHUNG, 1000, None) }.0 != 0;
        if told { return; }
    }
    press(&[VK_CONTROL, VIRTUAL_KEY('A' as u16)]);
}

/// The real key for a character on this keyboard, and whether it needs Shift. None where there isn't a plain one.
fn plain_key(u: u16, caps: bool) -> Option<(VIRTUAL_KEY, bool)> {
    unsafe {
        let layout = GetKeyboardLayout(GetWindowThreadProcessId(GetForegroundWindow(), None));
        let r = VkKeyScanExW(u, layout);
        let (vk, with) = (VIRTUAL_KEY((r & 0xFF) as u16), (r >> 8) & 0xFF);
        // Chinese, Japanese, Korean and Vietnamese keyboards turn letters into something else, and an accent key waits
        // for the next letter.
        if u < 32 || r == -1 || with > 1 || matches!(layout.0 as usize & 0x3FF, 0x04 | 0x11 | 0x12 | 0x2A) || MapVirtualKeyExW(vk.0 as u32, MAPVK_VK_TO_CHAR, Some(layout)) & 0x8000_0000 != 0 { return None; }
        let flips = caps && char::from_u32(u as u32).is_some_and(|c| c.is_ascii_alphabetic());
        Some((vk, (with == 1) != flips))
    }
}

/// How many letters may be on their way into a text box at once, and after how many it is looked at again.
const AHEAD: usize = 24;
const LOOK: usize = 8;

/// Types text into the front window. Windows 11's Notepad looks up which character a key event carries only
/// when it gets to it, and can be seconds behind while it starts, so key events all came out as the last letter.
/// A text box therefore gets each character as a message of its own. Anything else gets paced key events.
/// Stops if the person moves to another window: the rest must not land there.
/// Types into whatever has the keyboard. True if the box itself has said that it took everything.
fn type_text(text: &str, place: &Place) -> Result<bool, String> {
    caught_up();
    let (page, class) = text_box();
    if !place.in_front() || page.is_some_and(|p| !place.has(unsafe { GetAncestor(p, GA_ROOT) })) {
        return Err("the person switched to another window, so nothing was typed".into());
    }
    if let Some(to) = page {
        // Boxes of Windows Forms hear of Enter as a key, as their window may press its own button on it.
        let forms = class.contains(".edit.");
        let rich = class.contains("richedit");
        let_go(to);
        let from = selection(to);
        let text = text.replace("\r\n", "\n");
        let mut sent = 0;
        for (i, u) in text.encode_utf16().enumerate() {
            if stopped() { return Err(STOPPED.into()); }
            if u == b'\n' as u16 && (rich || forms) {
                // The new Notepad takes no line break as a character, only as the key.
                for (what, l) in [(WM_KEYDOWN, 0x001C_0001isize), (WM_KEYUP, 0xC01C_0001u32 as i32 as isize)] {
                    unsafe { PostMessageW(Some(to), what, WPARAM(VK_RETURN.0 as usize), LPARAM(l)) }.map_err(|e| format!("the text box stopped taking text after {i} characters: {e}"))?;
                }
                sent += if forms { 2 } else { 1 };
                continue;
            }
            let c = if u == b'\n' as u16 { b'\r' as u16 } else { u };
            unsafe { PostMessageW(Some(to), WM_CHAR, WPARAM(c as usize), LPARAM(1)) }.map_err(|e| format!("the text box stopped taking text after {i} characters: {e}"))?;
            // Whatever waits in the window's queue is typed even after Stop, so it is never far ahead of what has landed.
            sent += 1;
            if i % LOOK == LOOK - 1 {
                let Some((from, _)) = from else { std::thread::sleep(Duration::from_millis(5)); continue };
                let (mut last, mut moved) = (None, Instant::now());
                loop {
                    let now = selection(to);
                    if now.is_some_and(|(_, at)| at + (AHEAD - LOOK) as u32 >= from + sent) { break; }
                    if stopped() { return Err(STOPPED.into()); }
                    if now != last { (last, moved) = (now, Instant::now()); }
                    // A box that changes what is typed, or doesn't say where it is, can't be counted on.
                    if moved.elapsed() > Duration::from_millis(300) { break; }
                    std::thread::sleep(Duration::from_millis(2));
                }
            }
        }
        // The new Notepad takes a word at a time, and is behind while it starts. The next step waits until it has them
        // all, or takes no more.
        if let (true, Some((from, _))) = (rich || forms, from) {
            // A line end counts as two there.
            let end = from + (text.encode_utf16().count() + if forms { text.matches('\n').count() } else { 0 }) as u32;
            let (mut last, mut moved) = (None, Instant::now());
            while moved.elapsed() < Duration::from_millis(300) {
                let now = selection(to);
                if now == Some((end, end)) { return Ok(true); }
                if now != last { (last, moved) = (now, Instant::now()); }
                std::thread::sleep(Duration::from_millis(4));
            }
        }
        return Ok(false);
    }
    let caps = let_go(focused().map_or(HWND::default(), |f| f.0));
    let mut done = 0;
    // Flick's own click before this is no sign of the person.
    unsafe { GetAsyncKeyState(VK_LBUTTON.0 as i32); }
    let still = |done: usize| {
        // Their click, or Alt+Tab, takes a moment to bring the other window up. A letter sent in that moment would land there.
        let hands = || unsafe { GetAsyncKeyState(VK_LBUTTON.0 as i32) != 0 || [VK_MENU, VK_LWIN, VK_RWIN, VK_CONTROL].iter().any(|k| GetAsyncKeyState(k.0 as i32) < 0) };
        let end = Instant::now() + Duration::from_secs(2);
        while hands() && !stopped() {
            if Instant::now() > end { return Err(format!("the person is holding a key or the mouse button, so typing stopped after {done} characters")); }
            std::thread::sleep(Duration::from_millis(40));
        }
        if stopped() { return Err(STOPPED.to_string()); }
        if !place.in_front() { return Err(format!("the person switched to another window after {done} characters, so typing stopped there")); }
        Ok(())
    };
    for (i, line) in text.split('\n').enumerate() {
        if i > 0 {
            still(done)?;
            tap(VK_RETURN);
            taken();
        }
        for u in line.encode_utf16() {
            still(done)?;
            done += 1;
            if let Some((vk, shift)) = (class == XAML).then(|| plain_key(u, caps)).flatten() {
                if shift { press(&[VK_SHIFT, vk]); } else { tap(vk); }
                taken();
                continue;
            }
            send(&[false, true].map(|up| INPUT {
                r#type: INPUT_KEYBOARD,
                Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: VIRTUAL_KEY(0), wScan: u, dwFlags: KEYEVENTF_UNICODE | if up { KEYEVENTF_KEYUP } else { KEYBD_EVENT_FLAGS(0) }, time: 0, dwExtraInfo: crate::hands::OURS } },
            }));
            taken();
        }
    }
    Ok(false)
}

/// "ctrl+shift+s", "enter", "alt+f4", "win+d". On Windows cmd means ctrl.
pub fn parse_keys(combo: &str) -> Result<Vec<VIRTUAL_KEY>, String> {
    let mut out = vec![];
    // "ctrl++" is Ctrl and the plus key.
    let combo = combo.trim().to_lowercase();
    let combo = match combo.strip_suffix('+') { Some(rest) if rest.is_empty() || rest.trim_end().ends_with('+') => format!("{rest}plus"), _ => combo };
    for part in combo.split('+').map(str::trim).filter(|p| !p.is_empty()) {
        let vk = match part {
            "ctrl" | "control" | "cmd" | "command" => VK_CONTROL,
            "alt" | "option" | "opt" => VK_MENU,
            "shift" => VK_SHIFT,
            "win" | "windows" | "super" | "meta" => VK_LWIN,
            "enter" | "return" => VK_RETURN,
            "escape" | "esc" => VK_ESCAPE,
            "tab" => VK_TAB,
            "space" | "spacebar" => VK_SPACE,
            "backspace" => VK_BACK,
            "delete" | "del" | "forwarddelete" => VK_DELETE,
            "insert" | "ins" => VK_INSERT,
            "up" | "uparrow" => VK_UP,
            "down" | "downarrow" => VK_DOWN,
            "left" | "leftarrow" => VK_LEFT,
            "right" | "rightarrow" => VK_RIGHT,
            "home" => VK_HOME,
            "end" => VK_END,
            "pageup" | "pgup" => VK_PRIOR,
            "pagedown" | "pgdn" => VK_NEXT,
            "plus" => VK_OEM_PLUS,
            "minus" => VK_OEM_MINUS,
            f if f.starts_with('f') && f.len() > 1 && f[1..].parse::<u16>().is_ok_and(|n| (1..=24).contains(&n)) => VIRTUAL_KEY(VK_F1.0 + f[1..].parse::<u16>().unwrap() - 1),
            c if c.chars().count() == 1 => {
                let ch = c.chars().next().unwrap();
                if ch.is_ascii_alphanumeric() {
                    VIRTUAL_KEY(ch.to_ascii_uppercase() as u16)
                } else {
                    let r = unsafe { VkKeyScanW(ch as u16) };
                    if r == -1 {
                        return Err(format!("unknown key {part}"));
                    }
                    VIRTUAL_KEY((r & 0xFF) as u16)
                }
            }
            _ => return Err(format!("unknown key {part}")),
        };
        out.push(vk);
    }
    if out.is_empty() {
        return Err("unknown key".into());
    }
    Ok(out)
}

pub fn press(keys: &[VIRTUAL_KEY]) {
    let mut v: Vec<INPUT> = keys.iter().map(|k| key(*k, false)).collect();
    v.extend(keys.iter().rev().map(|k| key(*k, true)));
    send(&v);
}

fn mouse_to(x: i32, y: i32) -> INPUT {
    unsafe {
        let (vx, vy) = (GetSystemMetrics(SM_XVIRTUALSCREEN), GetSystemMetrics(SM_YVIRTUALSCREEN));
        let (vw, vh) = (GetSystemMetrics(SM_CXVIRTUALSCREEN).max(1), GetSystemMetrics(SM_CYVIRTUALSCREEN).max(1));
        let nx = ((x - vx) as f64 * 65535.0 / (vw - 1).max(1) as f64).round() as i32;
        let ny = ((y - vy) as f64 * 65535.0 / (vh - 1).max(1) as f64).round() as i32;
        INPUT { r#type: INPUT_MOUSE, Anonymous: INPUT_0 { mi: MOUSEINPUT { dx: nx, dy: ny, mouseData: 0, dwFlags: MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK, time: 0, dwExtraInfo: crate::hands::OURS } } }
    }
}
fn button(flags: MOUSE_EVENT_FLAGS, data: i32) -> INPUT {
    INPUT { r#type: INPUT_MOUSE, Anonymous: INPUT_0 { mi: MOUSEINPUT { dx: 0, dy: 0, mouseData: data as u32, dwFlags: flags, time: 0, dwExtraInfo: crate::hands::OURS } } }
}
pub fn click_at(x: i32, y: i32) {
    send(&[mouse_to(x, y), button(MOUSEEVENTF_LEFTDOWN, 0), button(MOUSEEVENTF_LEFTUP, 0)]);
}
/// A double click opens what a single one only selects. A right click opens its menu.
fn click_more(x: i32, y: i32, right: bool) {
    if right {
        send(&[mouse_to(x, y), button(MOUSEEVENTF_RIGHTDOWN, 0), button(MOUSEEVENTF_RIGHTUP, 0)]);
        std::thread::sleep(Duration::from_millis(150)); // its menu opens
    } else {
        click_at(x, y);
        std::thread::sleep(Duration::from_millis(40));
        click_at(x, y);
    }
}
fn wheel_at(x: i32, y: i32, dy: i32) {
    send(&[mouse_to(x, y), button(MOUSEEVENTF_WHEEL, -dy * 120 / 40)]);
}
const BLANK: &str = "a drag drew nothing, so the steps after it did not run. If it was meant to draw, choose the drawing tool again: many boards go back to Selection after one shape unless the tool is locked. Then redraw only what is missing";

/// Whether an area of the screen looks different. A few stray pixels do not count.
fn marked(before: &[u8], after: &[u8]) -> bool {
    let gray = |p: &[u8]| (p[0] as i32 + p[1] as i32 + p[2] as i32) / 3;
    before.len() == after.len() && before.chunks(4).zip(after.chunks(4)).filter(|(a, b)| (gray(a) - gray(b)).abs() > 20).take(20).count() >= 20
}

/// Draws one stroke. What lands on a canvas never reaches UI Automation, so the answer is
/// measured from the pixels the stroke covered: true when they changed.
fn drag(target: HWND, points: &[(i32, i32)]) -> Result<bool, String> {
    let inside = |&(x, y): &(i32, i32)| unsafe {
        GetForegroundWindow() == target && GetAncestor(WindowFromPoint(POINT { x, y }), GA_ROOT) == target
    };
    if !(2..=256).contains(&points.len()) || !points.iter().all(inside) {
        return Err("Keep the stroke inside the visible target window, with 2 to 256 points.".into());
    }
    // Canvas apps follow the pointer, so long gaps are filled in.
    let mut path = vec![points[0]];
    for p in &points[1..] {
        let (sx, sy) = *path.last().unwrap();
        let n = (((p.0 - sx) as f64).hypot((p.1 - sy) as f64) / 8.0).ceil().max(1.0) as i32;
        path.extend((1..=n).map(|i| (sx + (p.0 - sx) * i / n, sy + (p.1 - sy) * i / n)));
    }
    if path.len() > 900 {
        return Err("Split this long path into smaller strokes.".into());
    }
    let mut frame = RECT::default();
    let _ = unsafe { GetWindowRect(target, &mut frame) };
    let area = RECT {
        left: (path.iter().map(|p| p.0).min().unwrap() - 10).max(frame.left),
        top: (path.iter().map(|p| p.1).min().unwrap() - 10).max(frame.top),
        right: (path.iter().map(|p| p.0).max().unwrap() + 10).min(frame.right),
        bottom: (path.iter().map(|p| p.1).max().unwrap() + 10).min(frame.bottom),
    };
    let before = capture(area);
    send(&[mouse_to(points[0].0, points[0].1), button(MOUSEEVENTF_LEFTDOWN, 0)]);
    std::thread::sleep(Duration::from_millis(30));
    for p in &path[1..] {
        std::thread::sleep(Duration::from_millis(6));
        if !inside(p) {
            send(&[button(MOUSEEVENTF_LEFTUP, 0)]);
            return Err("The drawing surface changed. Stopped mid-stroke.".into());
        }
        send(&[mouse_to(p.0, p.1)]);
    }
    send(&[button(MOUSEEVENTF_LEFTUP, 0)]);
    let Ok((before, ..)) = before else { return Ok(true) };
    // A busy app can take a moment to paint, so a stroke counts as blank only after a fair wait.
    for wait in [90, 120, 200, 300, 500] {
        std::thread::sleep(Duration::from_millis(wait));
        match capture(area) {
            Ok((after, ..)) if !marked(&before, &after) => {}
            _ => return Ok(true),
        }
    }
    Ok(false)
}

// ------------------------------------------------------------------------------- UI Automation

const ROLES: [&str; 41] = ["Button", "Calendar", "CheckBox", "ComboBox", "Edit", "Hyperlink", "Image", "ListItem", "List", "Menu", "MenuBar", "MenuItem", "ProgressBar",
    "RadioButton", "ScrollBar", "Slider", "Spinner", "StatusBar", "Tab", "TabItem", "Text", "ToolBar", "ToolTip", "Tree", "TreeItem", "Custom", "Group", "Thumb",
    "DataGrid", "DataItem", "Document", "SplitButton", "Window", "Pane", "Header", "HeaderItem", "Table", "TitleBar", "Separator", "SemanticZoom", "AppBar"];

fn role(id: UIA_CONTROLTYPE_ID) -> &'static str {
    ROLES.get((id.0 - 50000).max(0) as usize).copied().unwrap_or("Custom")
}

#[derive(Clone)]
pub struct Node {
    /// Stays with the control for as long as it exists, whatever comes and goes around it.
    pub id: u32,
    pub role: &'static str,
    pub name: String,
    pub value: Option<String>,
    pub flags: Vec<&'static str>,
    pub rect: RECT,
    pub el: IUIAutomationElement,
    pub focused: bool,
}

pub struct View {
    pub window: Window,
    pub nodes: Vec<Node>,
    pub text: String,
    /// When it was read, on Windows' own clock.
    pub at: u32,
    /// A filtered or partial read would make old text look new at the next watch.
    watchable: bool,
    /// Sent to the model with the request, before it asked to read anything.
    first: bool,
}

impl View {
    /// A list says it has the keyboard along with the item in it. The item comes later, and is the one that does.
    fn focus(&self) -> Option<&Node> { self.nodes.iter().rfind(|n| n.focused) }
}

fn clean(s: &str, n: usize) -> String {
    let s = s.replace(['\r', '\n', '\t'], " ").replace('"', "'");
    util::clip(s.trim(), n)
}

/// What a box holds, with its line ends as ⏎, as on the Mac. As spaces, a list that had lost its lines read the same as
/// one that hadn't, and passed as done.
fn body(s: &str) -> String {
    let s = s.trim().replace("\r\n", "\n").replace(['\r', '\n', '\u{b}'], "⏎").replace('\t', " ").replace('"', "'");
    util::clip(&s, 2000)
}
/// Models copy what they are shown.
fn lines(s: &str) -> String { s.replace('⏎', "\n") }

fn browser(exe: &str) -> bool {
    let exe = exe.to_lowercase();
    ["msedge", "chrome", "firefox", "brave", "opera", "vivaldi"].iter().any(|b| exe.contains(b))
}

/// A web page goes on filling after its window is up or a button on it is pressed. Two reads alike say it has finished.
/// That costs a moment here, and a whole turn of the model's otherwise.
/// `took` is how long the look at it took. On a slow PC that is longer than the page needs, and looking again would only repeat it.
fn loaded(uia: &Uia, w: &Window, find: &str, mut v: View, took: Duration) -> View {
    if took > Duration::from_millis(600) && v.nodes.len() >= 40 && find.is_empty() { return v; }
    let end = Instant::now() + Duration::from_millis(2600);
    while Instant::now() < end {
        std::thread::sleep(Duration::from_millis(150));
        let Ok(next) = uia.view(w, find, 450) else { break };
        let same = next.text == v.text;
        v = next;
        // What is looked for may be the last thing to come.
        if same && v.nodes.len() >= 12 && (find.is_empty() || v.text.lines().any(|l| l.starts_with('e'))) { break; }
    }
    v
}

/// How a control is written for the model.
fn said(nd: &Node) -> String {
    let mut line = format!("e{} {} \"{}\"", nd.id, nd.role, nd.name);
    // A value that only says the name again, or is empty where nobody could type, costs the model time to read.
    if let Some(v) = nd.value.as_ref().filter(|v| **v != nd.name && !v.is_empty() || ["Edit", "Document", "ComboBox", "Spinner", "DataItem"].contains(&nd.role)) {
        line.push_str(&format!(" = \"{v}\""));
    }
    if !nd.flags.is_empty() {
        line.push_str(&format!(" ({})", nd.flags.join(", ")));
    }
    line
}

/// The page that was asked for is there and not the one before it: the address the window shows now is its.
fn arrived(now: &str, url: &str) -> bool {
    let plain = |s: &str| s.split("://").last().unwrap_or("").trim_start_matches("www.").split('#').next().unwrap_or("").trim_end_matches('/').to_lowercase();
    let (want, now) = (plain(url), plain(now));
    !now.is_empty() && (now.starts_with(&want) || want.starts_with(&now) && now.contains('/'))
}

/// Closes every tab of the browser in front but the one that shows, and tells `done` how many went. None: that couldn't be
/// done. False if no browser is in front. A pinned tab has no cross and stays.
pub fn close_other_tabs(done: impl FnOnce(Option<usize>) + Send + 'static) -> bool {
    let w = describe(root(unsafe { GetForegroundWindow() }));
    if !browser(&w.exe) { return false; }
    let at = w.hwnd.0 as isize;
    std::thread::spawn(move || unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        let closed = (|| {
            let w = describe(HWND(at as _));
            let uia = Uia::new().ok()?;
            let all = uia.view(&w, "", 120).ok()?;
            let page = all.nodes.iter().find(|n| n.role == "Document").map(|n| n.rect);
            let tabs: Vec<&Node> = all.nodes.iter().filter(|n| n.role == "TabItem" && page.is_none_or(|p| n.rect.bottom <= p.top || n.rect.right <= p.left)).collect();
            if tabs.iter().filter(|t| t.flags.contains(&"selected")).count() != 1 { return None; }
            let button = uia.a.CreatePropertyCondition(UIA_ControlTypePropertyId, &windows::Win32::System::Variant::VARIANT::from(UIA_ButtonControlTypeId.0)).ok()?;
            let last = |t: &Node| { let all = t.el.FindAll(TreeScope_Descendants, &button).ok()?; all.GetElement(all.Length().ok()? - 1).ok() };
            // The tab that shows always has its cross. On a narrow one the last button can be for its sound.
            let cross = last(tabs.iter().find(|t| t.flags.contains(&"selected"))?)?.CurrentName().ok()?;
            let others: Vec<_> = tabs.iter().filter(|t| !t.flags.contains(&"selected")).filter_map(|t| {
                let b = last(t).filter(|b| b.CurrentName().is_ok_and(|n| n == cross))?;
                pattern::<IUIAutomationInvokePattern>(&b, UIA_InvokePatternId)
            }).collect();
            if others.is_empty() && tabs.len() > 1 { return None; }
            Some(others.iter().rev().filter(|p| p.Invoke().is_ok()).count())
        })();
        done(closed);
    });
    true
}

/// Nothing but the frame of a window: its title, its menu and the buttons in its corner.
fn bare(v: &View) -> bool {
    !v.nodes.iter().any(|n| match n.role {
        "Window" | "TitleBar" | "MenuBar" | "Pane" | "Group" => false,
        "MenuItem" => n.name != "System",
        "Text" => n.name != v.window.title && !n.name.is_empty(),
        "Button" => !["Minimize", "Maximize", "Restore", "Close"].iter().any(|b| n.name.starts_with(b)),
        _ => true,
    })
}

/// Reads a window once it has settled: when `ready` holds and two reads are alike, and after `most` at the latest. A window
/// that is ready but takes long to read is read only once, so it never takes longer than waiting all the time would.
fn settled(uia: &Uia, w: &Window, find: &str, most: Duration, ready: impl Fn(&View) -> bool, over: impl Fn() -> bool) -> windows::core::Result<View> {
    let end = Instant::now() + most;
    let mut last: Option<View> = None;
    loop {
        let left = end.saturating_duration_since(Instant::now());
        std::thread::sleep(left.min(Duration::from_millis(40)));
        let began = Instant::now();
        if began >= end { return uia.read(w, find, 450, over); }
        let Ok(v) = uia.view(w, find, 450) else { continue };
        // One that took all the time there was is not asked again.
        if ready(&v) && (Instant::now() >= end || last.as_ref().is_some_and(|l| l.text == v.text)) { return Ok(v); }
        let took = began.elapsed();
        last = Some(v);
        if Instant::now() + Duration::from_millis(40) + took >= end {
            std::thread::sleep(end.saturating_duration_since(Instant::now()));
            return uia.read(w, find, 450, over);
        }
    }
}

pub struct Uia {
    pub a: IUIAutomation,
    cache: IUIAutomationCacheRequest,
    ids: std::cell::RefCell<Ids>,
}

/// Which number each control goes by. No two ever share one, in any app: what a number was read as is how a press on it
/// is judged, and a number that moved to another control would press the wrong thing.
#[derive(Default)]
struct Ids {
    known: HashMap<(u32, Vec<i32>, &'static str, usize), u32>,
    last: u32,
}

impl Ids {
    fn of(&mut self, key: (u32, Vec<i32>, &'static str, usize)) -> u32 {
        if self.known.len() > 40_000 { self.known.clear(); }
        if let Some(id) = self.known.get(&key) { return *id; }
        self.last += 1;
        self.known.insert(key, self.last);
        self.last
    }
}

/// Windows' own name for a control. Empty where the app gives none.
unsafe fn runtime_id(el: &IUIAutomationElement) -> Vec<i32> {
    // It came along with the rest of a reading. Asking each control again is a trip to the other program for every one of them.
    if let Ok(v) = el.GetCachedPropertyValue(UIA_RuntimeIdPropertyId) {
        let it = &v.Anonymous.Anonymous;
        if it.vt.0 == 0x2003 { // a list of numbers
            let got = numbers(it.Anonymous.parray);
            if !got.is_empty() { return got; }
        }
    }
    let Ok(list) = el.GetRuntimeId() else { return vec![] };
    if list.is_null() { return vec![]; }
    let out = numbers(list);
    let _ = windows::Win32::System::Ole::SafeArrayDestroy(list);
    out
}
unsafe fn numbers(list: *const windows::Win32::System::Com::SAFEARRAY) -> Vec<i32> {
    use windows::Win32::System::Ole::{SafeArrayAccessData, SafeArrayGetLBound, SafeArrayGetUBound, SafeArrayUnaccessData};
    let mut out = vec![];
    if list.is_null() { return out; }
    if let (Ok(from), Ok(to)) = (SafeArrayGetLBound(list, 1), SafeArrayGetUBound(list, 1)) {
        let mut data = std::ptr::null_mut();
        if to >= from && SafeArrayAccessData(list, &mut data).is_ok() {
            out = std::slice::from_raw_parts(data as *const i32, (to - from + 1) as usize).to_vec();
            let _ = SafeArrayUnaccessData(list);
        }
    }
    out
}

impl Uia {
    pub fn new() -> windows::core::Result<Uia> {
        unsafe {
            let a: IUIAutomation = CoCreateInstance(&CUIAutomation8, None, CLSCTX_INPROC_SERVER)?;
            let cache = a.CreateCacheRequest()?;
            for p in [UIA_RuntimeIdPropertyId, UIA_NamePropertyId, UIA_ControlTypePropertyId, UIA_BoundingRectanglePropertyId, UIA_IsOffscreenPropertyId, UIA_IsEnabledPropertyId,
                UIA_IsPasswordPropertyId, UIA_HasKeyboardFocusPropertyId, UIA_ValueValuePropertyId, UIA_ToggleToggleStatePropertyId,
                UIA_SelectionItemIsSelectedPropertyId, UIA_ExpandCollapseExpandCollapseStatePropertyId, UIA_IsValuePatternAvailablePropertyId, UIA_IsTogglePatternAvailablePropertyId] {
                cache.AddProperty(p)?;
            }
            cache.SetTreeScope(TreeScope_Element)?;
            Ok(Uia { a, cache, ids: Default::default() })
        }
    }

    fn node(&self, el: IUIAutomationElement) -> Option<Node> {
        unsafe {
            let ct = el.CachedControlType().ok()?;
            let role = role(ct);
            let name = clean(&el.CachedName().map(|b| b.to_string()).unwrap_or_default(), 120);
            let password = el.CachedIsPassword().map(|b| b.as_bool()).unwrap_or(false);
            let has_value = el.GetCachedPropertyValue(UIA_IsValuePatternAvailablePropertyId).ok().and_then(|v| bool::try_from(&v).ok()).unwrap_or(false);
            let value = if password {
                Some("••• (password, never read)".to_string())
            } else if has_value {
                el.GetCachedPropertyValue(UIA_ValueValuePropertyId).ok().and_then(|v| BSTR::try_from(&v).ok()).map(|b| body(&b.to_string()))
            } else if matches!(role, "Document" | "Edit") {
                // Rich editors expose their text through the text pattern instead.
                el.GetCurrentPatternAs::<IUIAutomationTextPattern>(UIA_TextPatternId).ok().and_then(|p| p.DocumentRange().ok()).and_then(|r| r.GetText(2000).ok()).map(|b| body(&b.to_string()))
            } else {
                None
            };
            let mut flags = vec![];
            if el.CachedIsOffscreen().map(|b| b.as_bool()).unwrap_or(false) {
                flags.push("off-screen");
            }
            if !el.CachedIsEnabled().map(|b| b.as_bool()).unwrap_or(true) {
                flags.push("disabled");
            }
            // A box that belongs to this window is read as part of it, so say where it is one to answer.
            if role == "Window" && el.GetCurrentPatternAs::<IUIAutomationWindowPattern>(UIA_WindowPatternId).is_ok_and(|p| p.CurrentIsModal().is_ok_and(|m| m.as_bool())) {
                flags.push("dialog");
            }
            let focused = el.CachedHasKeyboardFocus().map(|b| b.as_bool()).unwrap_or(false);
            // A control that is not a switch answers "mixed" here, so ask whether it is one first.
            let switch = el.GetCachedPropertyValue(UIA_IsTogglePatternAvailablePropertyId).ok().and_then(|v| bool::try_from(&v).ok()).unwrap_or(false);
            if let Some(v) = el.GetCachedPropertyValue(UIA_ToggleToggleStatePropertyId).ok().filter(|_| switch) {
                if let Ok(n) = i32::try_from(&v) {
                    if matches!(role, "CheckBox" | "Button" | "MenuItem" | "ListItem" | "TreeItem") {
                        flags.push(if n == 1 { "on" } else if n == 0 { "off" } else { "mixed" });
                    }
                }
            }
            if let Ok(v) = el.GetCachedPropertyValue(UIA_SelectionItemIsSelectedPropertyId) {
                if bool::try_from(&v).unwrap_or(false) {
                    flags.push("selected");
                }
            }
            if let Ok(v) = el.GetCachedPropertyValue(UIA_ExpandCollapseExpandCollapseStatePropertyId) {
                match i32::try_from(&v) {
                    Ok(1) => flags.push("expanded"),
                    Ok(0) if matches!(role, "ComboBox" | "MenuItem" | "TreeItem" | "SplitButton") => flags.push("collapsed"),
                    _ => {}
                }
            }
            let rect = el.CachedBoundingRectangle().unwrap_or_default();
            // Layout containers with nothing to say are noise.
            if name.is_empty() && value.is_none() && matches!(role, "Pane" | "Group" | "Custom" | "Separator" | "ScrollBar" | "Thumb" | "TitleBar" | "Image" | "Window" | "Text") && !focused {
                return None;
            }
            let mut node = Node { id: 0, role, name, value, flags, rect, el, focused };
            if role == "Slider" {
                if let Some(at) = classic(&node, "trackbar").and_then(|h| tell(h, WM_USER, 0, 0)) { node.value = Some(at.to_string()); }
            }
            Some(node)
        }
    }

    /// Reads a window that is there. One that is still opening may refuse for a moment, and looking again changes nothing in it.
    /// One that may not be read at all says so at once, and nobody waits for a task that is `over`.
    pub fn read(&self, w: &Window, find: &str, limit: usize, over: impl Fn() -> bool) -> windows::core::Result<View> {
        let since = Instant::now();
        crate::chromium::wake(w.hwnd);
        loop {
            match self.view(w, find, limit) {
                Err(e) if since.elapsed() < Duration::from_millis(2500) && !over() && !crate::outcome::for_good(e.code().0) && unsafe { IsWindow(Some(w.hwnd)).as_bool() } => {
                    util::log(&format!("read again: {} {:#x}", w.app, e.code().0));
                    std::thread::sleep(Duration::from_millis(150));
                }
                done => return done,
            }
        }
    }

    /// Reads a window. At most `limit` elements, in tree order. What is looked for is found past that, and a browser's own tabs
    /// and buttons are always there, however long the page in it is.
    pub fn view(&self, w: &Window, find: &str, limit: usize) -> windows::core::Result<View> {
        if crate::hidden::keeps_passwords(&w.exe) {
            let text = format!("# window \"{0}\" ({0})\nThis is their password manager. Flick opens and closes it, but never reads it or works in it. That part is theirs.\n", clean(&w.app, 60));
            return Ok(View { window: w.clone(), nodes: vec![], text, at: crate::hands::clock(), watchable: false, first: false });
        }
        unsafe {
            let (at, began) = (crate::hands::clock(), Instant::now());
            let root = self.a.ElementFromHandle(w.hwnd)?;
            let cache = self.a.CreateCacheRequest()?;
            for p in [UIA_RuntimeIdPropertyId, UIA_NamePropertyId, UIA_ControlTypePropertyId, UIA_BoundingRectanglePropertyId, UIA_IsOffscreenPropertyId, UIA_IsEnabledPropertyId,
                UIA_IsPasswordPropertyId, UIA_HasKeyboardFocusPropertyId, UIA_ValueValuePropertyId, UIA_ToggleToggleStatePropertyId,
                UIA_SelectionItemIsSelectedPropertyId, UIA_ExpandCollapseExpandCollapseStatePropertyId, UIA_IsValuePatternAvailablePropertyId, UIA_IsTogglePatternAvailablePropertyId] {
                cache.AddProperty(p)?;
            }
            let all = root.FindAllBuildCache(TreeScope_Descendants, &self.a.ControlViewCondition()?, &cache)?;
            let n = all.Length()?.max(0) as usize;
            let found = began.elapsed();
            let mut nodes: Vec<Node> = vec![];
            let mut ids = self.ids.borrow_mut();
            let mut same: HashMap<(Vec<i32>, &'static str), usize> = HashMap::new();
            let wanted: Vec<String> = find.to_lowercase().split('|').map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).collect();
            let fits = |line: &str| { let line = line.to_lowercase(); wanted.iter().any(|w| line.contains(w)) };
            let (shell, mut page, mut more) = (browser(&w.exe), None::<RECT>, 0);
            for i in 0..n.min(6000) {
                let full = nodes.len() - more >= limit;
                if full && (more >= limit || wanted.is_empty() && !(shell && page.is_some())) {
                    break;
                }
                if let Ok(el) = all.GetElement(i as i32) {
                    if full && wanted.is_empty() {
                        let (r, page) = (el.CachedBoundingRectangle().unwrap_or_default(), page.unwrap_or_default());
                        if r.right <= r.left || r.top >= page.top && r.bottom <= page.bottom && r.left >= page.left && r.right <= page.right { continue; }
                    }
                    if let Some(mut node) = self.node(el) {
                        if full && !wanted.is_empty() && !fits(&said(&node)) { continue; }
                        if full { more += 1; }
                        if node.role == "Document" && page.is_none() { page = Some(node.rect); }
                        // Apps that give no name, or the same one twice, are told apart by their order.
                        let key = (runtime_id(&node.el), node.role);
                        let nth = same.entry(key.clone()).or_insert(0);
                        node.id = ids.of((w.pid, key.0, key.1, *nth));
                        *nth += 1;
                        nodes.push(node);
                    }
                }
            }
            drop(ids);
            // Where a slow look spends its time, to be found in the log.
            if began.elapsed() > Duration::from_millis(400) { util::log(&format!("a slow look at {}: {n} controls in {} ms, sorting them {} ms", w.app, found.as_millis(), (began.elapsed() - found).as_millis())); }
            let dialog = (GetWindowLongW(w.hwnd, GWL_STYLE) as u32 & WS_POPUP.0) != 0 && (GetWindowLongW(w.hwnd, GWL_EXSTYLE) as u32 & WS_EX_DLGMODALFRAME.0) != 0;
            let mut r = RECT::default();
            let _ = GetWindowRect(w.hwnd, &mut r);
            let mut text = format!("# window \"{}\" ({}{}) at [{},{},{},{}]\n", clean(&w.title, 120), clean(&w.app, 60), if dialog { ", dialog" } else { "" }, r.left, r.top, r.right - r.left, r.bottom - r.top);
            let mut focus_line = None;
            for nd in &nodes {
                let line = said(nd);
                if nd.focused {
                    focus_line = Some(line.clone());
                }
                if wanted.is_empty() || fits(&line) {
                    text.push_str(&line);
                    text.push('\n');
                }
            }
            if let Some(f) = focus_line {
                text.push_str(&format!("# focus: {f}\n"));
            }
            if nodes.len() - more >= limit && wanted.is_empty() {
                text.push_str(&format!("# showing the first {limit} elements; use find for the rest\n"));
            }
            let others: Vec<String> = windows().into_iter().filter(|o| o.hwnd != w.hwnd).take(12).map(|o| format!("\"{}\" ({})", clean(&o.title, 60), clean(&o.app, 40))).collect();
            if !others.is_empty() {
                text.push_str(&format!("# other windows ALREADY OPEN (switch with open, do not open another copy): {}\n", others.join(", ")));
            }
            let watchable = wanted.is_empty() && nodes.len() - more < limit && n <= 6000;
            Ok(View { window: w.clone(), nodes, text, at, watchable, first: false })
        }
    }

    /// The address of the page a browser shows. Much less work for it than handing over the page.
    fn address(&self, w: &Window) -> Option<String> {
        unsafe {
            let page = self.a.CreatePropertyCondition(UIA_ControlTypePropertyId, &windows::Win32::System::Variant::VARIANT::from(UIA_DocumentControlTypeId.0)).ok()?;
            self.node(self.a.ElementFromHandle(w.hwnd).ok()?.FindFirstBuildCache(TreeScope_Descendants, &page, &self.cache).ok()?)?.value
        }
    }

    /// The same control as it is now. None once it has gone.
    fn again(&self, n: &Node) -> Option<Node> {
        // A hidden box still answers, and would still take a click nobody could see.
        let h = unsafe { n.el.CurrentNativeWindowHandle() }.ok()?;
        if !h.is_invalid() && !unsafe { IsWindowVisible(h) }.as_bool() { return None; }
        let now = unsafe { n.el.BuildUpdatedCache(&self.cache) }.ok().and_then(|e| self.node(e))?;
        Some(Node { id: n.id, ..now })
    }

    /// What has the keyboard now.
    fn focus(&self) -> Option<Node> { unsafe { self.a.GetFocusedElementBuildCache(&self.cache) }.ok().and_then(|e| self.node(e)) }

    /// Whether a place on the screen belongs to this control or something inside it.
    unsafe fn hits(&self, (x, y): (i32, i32), el: &IUIAutomationElement) -> bool {
        let Ok(up) = self.a.ControlViewWalker() else { return false };
        let mut at = self.a.ElementFromPoint(POINT { x, y }).ok();
        for _ in 0..12 {
            let Some(e) = at else { return false };
            if self.a.CompareElements(&e, el).is_ok_and(|b| b.as_bool()) { return true; }
            at = up.GetParentElement(&e).ok();
        }
        false
    }

    pub fn point(&self, x: i32, y: i32) -> Option<(String, String)> {
        unsafe {
            let el = self.a.ElementFromPointBuildCache(POINT { x, y }, &self.cache).ok()?;
            let n = self.node(el)?;
            Some((n.role.to_string(), n.name))
        }
    }
}

/// A quick look at a window, before anything runs, so later reads can be compared with it.
fn glance(u: &Uia, h: HWND) -> (Glance, Option<View>) {
    if h.is_invalid() || pid_of(h) == std::process::id() {
        return Default::default();
    }

    let own = unsafe { GetAncestor(h, GA_ROOTOWNER) };
    let w = describe(own);
    let Ok(mut v) = u.view(&w, "", 150) else { return Default::default() };
    // Acted on without another read, it has to be the whole of one plain window. Web pages draw late and change under the
    // model, so browsers and the apps made like them are read when asked.
    let fit = v.watchable && own == unsafe { GetAncestor(h, GA_ROOT) } && unsafe { IsWindowEnabled(own) }.as_bool() && !bare(&v)
        && v.text.len() < 6000 && !browser(&w.exe) && !class_of(own).starts_with("chrome_widgetwin");
    let glance = Glance { app: w.app.clone(), text: v.text.clone(), fit };
    v.watchable = false;
    v.first = true;
    (glance, fit.then_some(v))
}

// ------------------------------------------------------------------------------- tools

struct Job {
    desk: u64,
    epoch: Arc<AtomicU64>,
    mine: u64,
    moved: Arc<AtomicBool>,
    fronted: Arc<AtomicBool>,
    yielded: Arc<AtomicBool>,
    added: Arc<AtomicBool>,
    /// The window the person was in when they asked, and when that was.
    asked: (isize, u32),
    rpc: Value,
    native: String,
    args: Value,
    background: bool,
    done: Sender<Input>,
}

impl Job {
    /// The task it belongs to has ended.
    fn over(&self) -> bool { self.epoch.load(Ordering::Acquire) != self.mine }
    /// Nothing of this task has been in front yet.
    fn first(&self) -> bool { !self.fronted.load(Ordering::Acquire) }
    /// Since they asked, they have gone to another window themselves.
    fn went(&self) -> bool {
        let front = unsafe { GetForegroundWindow() };
        self.asked.0 != 0 && !front.is_invalid() && root(front) != root(HWND(self.asked.0 as _)) && pid_of(front) != std::process::id()
            && !matches!(class_of(front).as_str(), "progman" | "workerw" | "shell_traywnd") && crate::hands::after(self.asked.1)
    }
    /// They have asked, let go of the keys they asked with, and are typing or clicking now.
    fn at_work(&self) -> bool { crate::hands::after(self.asked.1.wrapping_add(400)) && crate::hands::busy() }
}

enum Work {
    /// A new task, and how often the screen had changed hands by then.
    Fresh(u64),
    Glance(isize, Sender<Glance>),
    Look(isize),
    Adopt,
    Run(Job),
    Point(i32, i32, Sender<Option<(String, String)>>),
}

pub struct Desk {
    pub id: u64,
    /// Goes up when a task ends, so nothing of it that is still waiting can run.
    pub epoch: Arc<AtomicU64>,
    seen: u64,
    moved: Arc<AtomicBool>,
    /// This task has had an app in front. If the person takes over after that, it goes on behind their windows.
    fronted: Arc<AtomicBool>,
    /// The person has taken over since, and got their window back. From then on it stays behind unless they come back to it.
    yielded: Arc<AtomicBool>,
    added: Arc<AtomicBool>,
    asked: (isize, u32),
    tx: Sender<Work>,
}

impl Desk {
    pub fn new() -> Desk {
        let (tx, rx) = channel::<Work>();
        util::spawn("desktop", move || worker(rx));
        static LAST: AtomicU64 = AtomicU64::new(0);
        Desk { id: LAST.fetch_add(1, Ordering::Relaxed) + 1, epoch: Arc::default(), seen: 0, tx, moved: Arc::default(), fronted: Arc::default(), yielded: Arc::default(), added: Arc::default(), asked: (0, 0) }
    }
}

impl Tools for Desk {
    fn prepare(&mut self, window: isize, asked: u32) -> Option<Receiver<Glance>> {
        self.moved = Arc::default();
        self.fronted = Arc::default();
        self.yielded = Arc::default();
        self.asked = (window, asked);
        // From here on, a click is one they made after asking.
        crate::hands::clicked();
        self.seen = turn::now(self.id);
        let _ = self.tx.send(Work::Fresh(self.seen));
        if window == 0 { return None; }
        let (tx, rx) = channel();
        self.tx.send(Work::Glance(window, tx)).ok()?;
        Some(rx)
    }
    fn look(&self, window: isize) { let _ = self.tx.send(Work::Look(window)); }
    fn adopt(&self) { let _ = self.tx.send(Work::Adopt); }
    fn background(&self) { self.moved.store(true, Ordering::Release); }
    fn ended(&self) {
        self.epoch.fetch_add(1, Ordering::AcqRel);
        turn::leave(self.id);
    }
    fn nudge(&self) { self.added.store(true, Ordering::Release); }
    fn run(&self, rpc: Value, native: String, args: Value, background: bool, done: Sender<Input>) {
        if native == "files" {
            // Needs no screen and no app, so it never waits for another Flick.
            let (epoch, mine) = (self.epoch.clone(), self.epoch.load(Ordering::Acquire));
            util::spawn("files", move || {
                if epoch.load(Ordering::Acquire) != mine {
                    let _ = done.send(Input::ToolDone { rpc, native, result: fail("Stopped by the user. Do nothing more."), labels: vec![] });
                    return;
                }
                let changes = !crate::filing::LOOKS.contains(&args["do"].as_str().unwrap_or(""));
                let seen = std::panic::catch_unwind(|| crate::filing::places().look(&args)).unwrap_or(None);
                if let Some(seen) = seen {
                    let result = match seen { Ok(items) => json!({"success": true, "contentItems": items}), Err(e) => fail(&e) };
                    let _ = done.send(Input::ToolDone { rpc, native, result, labels: vec![] });
                    return;
                }
                let said = std::panic::catch_unwind(|| crate::filing::places().run(&args)).unwrap_or_else(|_| Err("It failed unexpectedly. Check what is there before going on.".into()));
                let mut result = match said { Ok(t) => ok(t), Err(e) => fail(&e) };
                result["_changed"] = json!(changes && result["success"] == true);
                let _ = done.send(Input::ToolDone { rpc, native, result, labels: vec![] });
            });
            return;
        }
        self.added.store(false, Ordering::Release);
        let _ = self.tx.send(Work::Run(Job { added: self.added.clone(), asked: self.asked, desk: self.id, epoch: self.epoch.clone(), mine: self.epoch.load(Ordering::Acquire), moved: self.moved.clone(), fronted: self.fronted.clone(), yielded: self.yielded.clone(), rpc, native, args, background, done }));
    }
    fn point(&self, x: i64, y: i64) -> Option<(String, String)> {
        let (tx, rx) = channel();
        self.tx.send(Work::Point(x as i32, y as i32, tx)).ok()?;
        rx.recv_timeout(Duration::from_millis(1500)).ok().flatten()
    }
}

fn worker(rx: Receiver<Work>) {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
    }
    let uia = match Uia::new() {
        Ok(u) => u,
        Err(e) => {
            util::log(&format!("UI Automation unavailable: {e}"));
            for w in rx {
                if let Work::Run(j) = w {
                    let _ = j.done.send(Input::ToolDone { rpc: j.rpc, native: j.native, result: fail("UI Automation is unavailable on this PC."), labels: vec![] });
                }
            }
            return;
        }
    };
    let mut views: HashMap<isize, View> = HashMap::new();
    let mut watched = None;
    let mut seen = 0;
    let mut pending = None::<View>;
    let mut early = crate::beforehand::Beforehand::<(String, (Glance, Option<View>))>::default();
    loop {
        let w = if early.holds() {
            match rx.recv_timeout(Duration::from_secs(1)) {
                Ok(w) => w,
                Err(std::sync::mpsc::RecvTimeoutError::Timeout) => { early.forget(); continue; }
                Err(_) => break,
            }
        } else { let Ok(w) = rx.recv() else { break }; w };
        match w {
            Work::Fresh(n) => {
                seen = n;
                watched = None;
                pending = None;
                for v in views.values_mut() { v.watchable = false; }
            }
            Work::Glance(hwnd, tx) => {
                let h = HWND(hwnd as _);
                let (glance, view) = early.take(hwnd, Instant::now())
                    .filter(|(title, (_, v))| *title == describe(unsafe { GetAncestor(h, GA_ROOTOWNER) }).title
                        && v.as_ref().is_none_or(|v| unsafe { IsWindowEnabled(v.window.hwnd) }.as_bool()))
                    .map_or_else(|| glance(&uia, h), |(_, seen)| seen);
                pending = view;
                let _ = tx.send(glance);
            }
            Work::Look(hwnd) => {
                let began = Instant::now();
                if early.due(hwnd, began) {
                    let title = describe(unsafe { GetAncestor(HWND(hwnd as _), GA_ROOTOWNER) }).title;
                    let seen = glance(&uia, HWND(hwnd as _));
                    early.keep(hwnd, began, Instant::now(), (title, seen));
                }
            }
            Work::Adopt => {
                if let Some(v) = pending.take() { views.insert(v.window.hwnd.0 as isize, v); }
            }
            Work::Point(x, y, tx) => {
                let _ = tx.send(uia.point(x, y));
            }
            Work::Run(j) => {
                if j.native != "watch" { watched = None; }
                let mut labels = vec![];
                TASK.with(|t| *t.borrow_mut() = Some((j.epoch.clone(), j.mine)));
                let r = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| run(&uia, &mut views, &j, &mut seen, &mut labels, &mut watched)));
                let result = match r {
                    Ok(Ok(v)) => v,
                    Ok(Err(e)) => fail(&e),
                    Err(_) => fail("The control step failed unexpectedly. Check the current state before continuing."),
                };
                let _ = j.done.send(Input::ToolDone { rpc: j.rpc, native: j.native, result, labels });
            }
        }
    }
}

fn ok(text: String) -> Value {
    json!({"success": true, "contentItems": [{"type": "inputText", "text": text}]})
}
fn fail(text: &str) -> Value {
    json!({"success": false, "contentItems": [{"type": "inputText", "text": text}]})
}

/// Never publish a watch's unnumbered observations as targets for the next press.
type Watched = Option<(isize, u32, Vec<String>)>;

fn run(uia: &Uia, views: &mut HashMap<isize, View>, j: &Job, seen: &mut u64, labels: &mut Vec<(String, String)>, watched: &mut Watched) -> Result<Value, String> {
    if j.over() { return Err(STOPPED.into()); }
    // A window that was closed holds nothing to point at any more.
    views.retain(|h, _| unsafe { IsWindow(Some(HWND(*h as _))) }.as_bool());
    AIM.with(|a| {
        let mut a = a.borrow_mut();
        if a.task != (j.desk, j.mine) { *a = Aim { task: (j.desk, j.mine), asked: j.asked, at: HashMap::new(), own: vec![] }; }
    });
    let app = j.args["app"].as_str().unwrap_or("");
    let find_ = j.args["find"].as_str().unwrap_or("");
    let background = j.background || j.moved.load(Ordering::Acquire);
    if background && (app.trim().is_empty() || app.trim().eq_ignore_ascii_case("front")) && j.native != "apps" {
        return Err("Name the original app for background work.".into());
    }
    if background && matches!(j.native.as_str(), "open" | "screenshot") {
        return Err("Background work requires an already open window and UI Automation. Opening apps and screen capture need foreground permission.".into());
    }
    if !background && matches!(j.native.as_str(), "open" | "screenshot" | "act" | "mark") {
        let front = j.native != "open" && app.trim().eq_ignore_ascii_case("front") || j.native == "act" && app.trim().is_empty();
        turn::take(j.desk, seen, front, || j.over(), || { let _ = j.done.send(Input::Waiting); })?;
    }
    match j.native.as_str() {
        "mark" => {
            let front = if background { None } else { Some(borrow(j, app)?) };
            let r = mark(views, app, &j.args, background);
            if let Some(mut f) = front { let busy = f.busy; f.back(busy); }
            r
        }
        "guide" => guide(uia, views, app, j),
        "apps" => Ok(ok(apps_text())),
        "state" => {
            let w = aimed(app).ok_or_else(|| format!("No open window matches “{app}”. Use apps to list them, or open to start the app."))?;
            if j.args["page"] == true {
                let mut reply = ok(crate::page::read(&uia.a, &w, find_)?);
                reply["_page"] = json!(true);
                aim(app, &w);
                return Ok(reply);
            }
            let limit = if j.args["all"].as_bool() == Some(true) { 900 } else { 450 };
            let v = uia.read(&w, find_, limit, || j.over()).map_err(|e| format!("Couldn't read {}: {e}", w.app))?;
            aim(app, &w);
            let text = v.text.clone();
            views.insert(w.hwnd.0 as isize, v);
            Ok(ok(text))
        }
        "screenshot" => {
            let front = if app.trim().is_empty() { None } else { Some(borrow(j, app)?) };
            let r = screenshot(app);
            if let Some(mut f) = front { f.back(true); }
            r
        }
        "open" => {
            let mut front = borrow(j, app)?;
            let begun = Instant::now();
            let path = crate::filing::places().full(j.args["path"].as_str().unwrap_or(""));
            let also = || j.args["with"]["app"].as_str().map(str::trim).filter(|a| !a.is_empty()).map(|a| {
                let (name, side) = (a.to_string(), j.args["with"]["side"].as_str().filter(|s| !s.trim().is_empty()).map(str::to_string));
                let what = name.clone();
                (name, std::thread::spawn(move || unsafe {
                    if CoInitializeEx(None, COINIT_APARTMENTTHREADED).is_err() { return None; }
                    let said = open_early(&what, side.as_deref());
                    CoUninitialize();
                    said
                }))
            });
            // Two apps asked for in one breath start together. A file is known by the new window it brings, so that goes first.
            let other = if path.is_empty() { also() } else { None };
            let w = match open(app, &path) { Ok(w) => w, Err(e) => { front.back(false); return Err(e); } };
            j.fronted.store(true, Ordering::Release);
            let other = other.or_else(|| if path.is_empty() { None } else { also() }).map(|(name, o)| match o.join().ok().flatten() {
                Some(said) => { bring(w.hwnd); format!("# also open now: {said}\n") }
                None => format!("# \"{name}\" was not opened. Open it by itself.\n"),
            }).unwrap_or_default();
            let shown = begun.elapsed();
            let side = j.args["side"].as_str().unwrap_or("");
            let side = if side.is_empty() { String::new() } else { match arrange(w.hwnd, side) { Ok(s) => format!("# change: put on the screen: {s}\n"), Err(e) => format!("# not put there: {e}\n") } };
            // Who is typing gets their window back at once. The app goes on filling behind it, and may come forward again.
            let picked = front.picked();
            let behind = front.typing();
            if behind { front.back(false); }
            let _guard = behind.then(|| crate::hands::guard(root(w.hwnd), w.pid, j.yielded.clone()));
            let web = path.starts_with("http") && browser(&w.exe);
            let page = web || find_.is_empty() && browser(&w.exe);
            crate::chromium::wake(w.hwnd);
            // Ready is when the keyboard has a place in it.
            let v = if page {
                std::thread::sleep(Duration::from_millis(100));
                // Until its address has changed, that is still the page before. A long page is only read once it is the right one.
                let end = Instant::now() + Duration::from_millis(2500);
                while web && Instant::now() < end && !j.over() && !uia.address(&w).is_some_and(|a| arrived(&a, &path)) {
                    std::thread::sleep(Duration::from_millis(60));
                }
                let there = Instant::now();
                if web && there > end { util::log(&format!("the address never came: {}", if uia.address(&w).is_some_and(|a| !a.is_empty()) { "another one is there" } else { "none is there" })); }
                let v = uia.read(&w, find_, 450, || j.over());
                let took = there.elapsed();
                let v = v.map(|v| loaded(uia, &w, find_, v, took));
                util::log(&format!("the page: its address after {} ms, one look {} ms, the rest {} ms", (there - begun).as_millis().saturating_sub(shown.as_millis()), took.as_millis(), (there.elapsed() - took).as_millis()));
                v
            } else {
                let v = settled(uia, &w, find_, Duration::from_millis(250), |v| behind && !bare(v) || v.nodes.iter().any(|n| n.focused), || j.over());
                // An app can show its frame long before what is in it. A frame tells the model nothing, and would cost it a whole turn.
                // A store app's frame belongs to Windows and always gets its content. Others may draw it all themselves and never say.
                if find_.is_empty() && v.as_ref().is_ok_and(bare) {
                    let most = if class_of(w.hwnd) == "ApplicationFrameWindow" { 4000 } else { 1500 };
                    settled(uia, &w, find_, Duration::from_millis(most), |v| !bare(v), || j.over())
                } else { v }
            };
            util::log(&format!("opened {}: its window after {} ms, read after {} ms", w.app, shown.as_millis(), begun.elapsed().as_millis()));
            let v = match v { Ok(v) => v, Err(e) => { front.back(false); return Err(format!("Opened {}, but couldn't read it: {e}", w.app)); } };
            note_work(w.pid);
            aim(app, &w);
            front.back(picked);
            if !picked { CHOSEN.store(w.hwnd.0 as isize, Ordering::Relaxed); }
            let text = format!("{}{side}{other}", v.text);
            views.insert(w.hwnd.0 as isize, v);
            Ok(ok(text))
        }
        "act" => act(uia, views, app, &j.args, background, j, labels),
        "watch" => {
            let w = aimed(app).ok_or_else(|| format!("No open window matches “{app}”."))?;
            let h = w.hwnd.0 as isize;
            let look = || uia.view(&w, "", 900).map(|v| crate::watching::lines(&v.text));
            let now = look().map_err(|e| format!("{} cannot be read: {e}", w.app))?;
            let earlier = views.get_mut(&h).filter(|v| v.watchable && v.window.pid == w.pid).map(|v| {
                v.watchable = false;
                crate::watching::lines(&v.text)
            }).or_else(|| watched.take().filter(|(old, pid, _)| *old == h && *pid == w.pid).map(|(_, _, lines)| lines));
            let (mut watch, mut ready) = crate::watching::Watch::start(&w.app, &j.args, earlier, now)?;
            let (began, mut unread) = (Instant::now(), 0);
            loop {
                if j.over() { return Err(STOPPED.into()); }
                if j.added.swap(false, Ordering::AcqRel) { return Err("The user has added something. Read it before continuing.".into()); }
                if let Some(said) = ready {
                    *watched = Some((h, w.pid, watch.last));
                    return said.map(ok);
                }
                let ticks = if began.elapsed() < Duration::from_secs(4) { 3 } else { 15 };
                for _ in 0..ticks {
                    std::thread::sleep(Duration::from_millis(100));
                    if j.over() || j.added.load(Ordering::Acquire) { break; }
                }
                if j.over() || j.added.load(Ordering::Acquire) { continue; }
                if !unsafe { IsWindow(Some(w.hwnd)) }.as_bool() || pid_of(w.hwnd) != w.pid { return Err(format!("{} can no longer be read: it was closed.", w.app)); }
                match look() {
                    Ok(now) => { unread = 0; ready = watch.look(now, began.elapsed().as_secs_f64()); }
                    Err(e) => { unread += 1; if unread > 4 { return Err(format!("{} can no longer be read: {e}", w.app)); } }
                }
            }
        }
        "quit_app" => {
            if app.trim().is_empty() { return Err("Name the app to close.".into()); }
            let Some(w) = find(app) else { return Ok(ok(format!("{app} is not open."))) };
            if w.pid == std::process::id() { return Err("That is Flick itself.".into()); }
            // Its windows are asked to close, as their × would. An app with unsaved work asks first, and that stays the person's to answer.
            let all: Vec<HWND> = windows().into_iter().filter(|o| o.pid == w.pid && o.app == w.app).map(|o| o.hwnd).collect();
            for h in &all { unsafe { let _ = PostMessageW(Some(*h), WM_CLOSE, WPARAM(0), LPARAM(0)); } }
            let end = Instant::now() + Duration::from_secs(3);
            while Instant::now() < end {
                if all.iter().all(|h| unsafe { !IsWindow(Some(*h)).as_bool() || !IsWindowVisible(*h).as_bool() }) {
                    views.remove(&(w.hwnd.0 as isize));
                    let mut said = ok(format!("{} has closed.", w.app));
                    said["_changed"] = json!(true);
                    return Ok(said);
                }
                std::thread::sleep(Duration::from_millis(50));
            }
            Err(format!("{} is still open: it may be asking about unsaved work. Leave that to the user.", w.app))
        }
        other => Err(format!("unknown tool {other}")),
    }
}

fn apps_text() -> String {
    let now = unsafe { GetLocalTime() };
    const DAYS: [&str; 7] = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
    const MONTHS: [&str; 12] = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
    let mut s = format!("Today is {} {} {} {}, {:02}:{:02}.\nOpen windows (first is in front):\n", DAYS[now.wDayOfWeek as usize % 7], now.wDay, MONTHS[(now.wMonth as usize + 11) % 12], now.wYear, now.wHour, now.wMinute);
    for w in windows().iter().take(40) {
        s.push_str(&format!("{} — \"{}\"\n", clean(&w.app, 60), clean(&w.title, 100)));
    }
    s
}

// ------------------------------------------------------------------------------- act

fn center(r: RECT) -> (i32, i32) {
    ((r.left + r.right) / 2, (r.top + r.bottom) / 2)
}

/// Symbols on keys and buttons, and the names Windows gives them. Calculator also spells out the digits.
const SAME_NAME: &[&[&str]] = &[
    &["×", "✕", "*", "x", "multiply", "multiply by", "times"], &["÷", "/", "divide", "divide by"],
    &["−", "–", "-", "subtract", "minus"], &["+", "add", "plus"], &["=", "equals", "equal"],
    &["%", "per cent", "percent", "percentage"], &["±", "+/-", "change sign", "positive negative", "negate"],
    &["(", "open bracket", "open parenthesis", "left parenthesis"], &[")", "close bracket", "close parenthesis", "right parenthesis"],
    &[".", "decimal", "point", "decimal point", "decimal separator"], &["√", "square root"], &["c", "ac", "clear", "all clear"],
    &["×", "✕", "x", "close"], &["…", "⋯", "•••", "more", "more options"], &["←", "‹", "back"], &["→", "›", "forward"],
    &["0", "zero"], &["1", "one"], &["2", "two"], &["3", "three"], &["4", "four"], &["5", "five"], &["6", "six"], &["7", "seven"], &["8", "eight"], &["9", "nine"],
];

/// The one control here whose name means the same as `want`, such as "Multiply by" for "×".
fn same_name<'a>(names: impl Iterator<Item = &'a str> + Clone, want: &str) -> Option<usize> {
    SAME_NAME.iter().filter(|group| group.contains(&want)).find_map(|group| {
        let mut hits = names.clone().enumerate().filter(|(_, n)| group.contains(&n.to_lowercase().as_str()));
        match (hits.next(), hits.next()) { (Some((i, _)), None) => Some(i), _ => None }
    })
}

/// The control with this very name. A label beside a box often has the box's own name, so what can hold a value comes
/// first when something is to be set, and anything but plain text otherwise.
fn settable(role: &str) -> bool { matches!(role, "Edit" | "ComboBox" | "Document" | "CheckBox" | "RadioButton" | "Slider" | "Spinner" | "ListItem") }

fn named<'a>(nodes: &'a [Node], want: &str, setting: bool) -> Option<&'a Node> {
    let rank = |n: &Node| {
        let fits = if setting { settable(n.role) } else { n.role != "Text" };
        (!fits, n.flags.contains(&"disabled"))
    };
    nodes.iter().filter(|n| n.name.to_lowercase() == want).min_by_key(|n| rank(n)).or_else(|| {
        let pressable: Vec<&Node> = nodes.iter().filter(|n| matches!(n.role, "Button" | "SplitButton" | "MenuItem" | "Hyperlink")).collect();
        same_name(pressable.iter().map(|n| n.name.as_str()), want).map(|i| pressable[i])
    }).or_else(|| {
        // "plan.txt" is listed as "plan" where Explorer hides the endings it knows.
        let bare = want.rsplit_once('.').filter(|(a, b)| !a.is_empty() && (1..=5).contains(&b.len()))?.0;
        let mut hits = nodes.iter().filter(|n| n.role == "ListItem" && n.name.to_lowercase() == bare);
        hits.next().filter(|_| hits.next().is_none())
    })
}

fn element<'a>(view: &'a View, target: &Value, setting: bool) -> Option<&'a Node> {
    let s = target.as_str()?;
    if let Some(n) = s.strip_prefix('e').and_then(|n| n.parse::<u32>().ok()) {
        return view.nodes.iter().find(|x| x.id == n);
    }
    let want = s.trim().to_lowercase();
    named(&view.nodes, &want, setting)
        .or_else(|| view.nodes.iter().find(|n| n.name.to_lowercase().starts_with(&want) && matches!(n.role, "Button" | "MenuItem" | "Hyperlink" | "TabItem" | "ListItem" | "SplitButton")))
}

/// The app is busy, or has locked this window for a box that isn't there yet.
fn opening(window: HWND) -> bool {
    unsafe {
        if SendMessageTimeoutW(window, WM_NULL, WPARAM(0), LPARAM(0), SMTO_ABORTIFHUNG, 150, None).0 == 0 { return true; }
        !IsWindowEnabled(window).as_bool() && !GetWindow(window, GW_ENABLEDPOPUP).is_ok_and(|p| p != window && IsWindowVisible(p).as_bool())
    }
}

/// Where a step's target comes from: the read it was written for, and the screen as it is now.
struct Finder<'a> { uia: &'a Uia, window: &'a Window, ids: &'a View, start: &'a View, ran: usize, agreed: bool }

impl Finder<'_> {
    /// Finds what a step names. Once a step has run the screen is read again, for as long as something may be on its
    /// way: "Save" after Ctrl+S is the button in the box that is just opening. What turns up late has to have exactly
    /// that name, because only that name was judged.
    fn seek(&self, target: &Value, setting: bool) -> Result<Node, String> {
        if stopped() { return Err(STOPPED.into()); }
        let missing = || format!("nothing labelled {target} in {}", self.window.app);
        let name = target.as_str().ok_or_else(missing)?;
        let by_id = name.strip_prefix('e').is_some_and(|n| n.parse::<usize>().is_ok());
        // A setting must not follow a checkbox label onto a replacement field.
        let original = if setting { element(self.ids, target, true).or_else(|| element(self.start, target, true)) } else { None };
        let checkbox = original.filter(|n| n.role == "CheckBox");
        let changed = || format!("the checkbox {target} changed or is ambiguous. Read the window again before continuing");
        let check = |view: &View, n: &Node| {
            if let Some(old) = checkbox {
                // A tab or a button may share a box's name; only something that can be set could be mistaken for it.
                if unsafe { runtime_id(&n.el) != runtime_id(&old.el) } || n.name != old.name || n.role != old.role
                    || !by_id && view.nodes.iter().any(|other| other.id != n.id && settable(other.role) && other.name.to_lowercase() == n.name.to_lowercase()) {
                    return Err(changed());
                }
            }
            Ok(())
        };
        if let Some(old) = checkbox {
            // By id: ask that one control again. Reading the whole window for each box costs more than the press.
            if by_id {
                let just_read = element(self.start, target, true).filter(|_| self.ran == 0 && unsafe { !runtime_id(&old.el).is_empty() }).cloned();
                // A list that was sorted again can hand this box to another row.
                if self.ran == 0 { if let Some(n) = &just_read { same_row(self.ids, element(self.ids, target, true), self.start, n.id, name).map_err(|_| changed())?; } }
                let n = just_read.or_else(|| self.uia.again(old)).ok_or_else(changed)?;
                check(self.start, &n)?;
                // Gone since it was read. Being pushed below the fold by the step before is not that.
                if !sized(n.rect) && sized(old.rect) { return Err(changed()); }
                return Ok(n);
            }
            if let Some(n) = element(self.start, target, true).filter(|_| self.ran == 0) {
                check(self.start, n)?;
                same_row(self.ids, element(self.ids, target, true), self.start, n.id, name).map_err(|_| changed())?;
                return self.late(n, &self.start.text);
            }
        }
        if by_id {
            return element(self.ids, target, setting).or_else(|| element(self.start, target, setting)).cloned().ok_or_else(|| format!("{target} is not on screen any more. Read the window again"));
        }
        let want = name.trim().to_lowercase();
        if self.ran == 0 {
            if checkbox.is_none() { if let Some(n) = element(self.ids, target, setting) { return Ok(n.clone()); } }
            if let Some(n) = named(&self.start.nodes, &want, setting) { return self.late(n, &self.start.text); }
        }
        let end = Instant::now() + Duration::from_millis(if self.ran == 0 { 500 } else { 6000 });
        // The first look is the quick one. What isn't in it can be further down a long list.
        let mut far = 450;
        // A box that is still coming on a slow PC gets longer: the app doesn't answer, or has locked its window for it, or
        // the screen still changes. An app that stands ready with nothing new does not.
        let (began, last, mut before) = (Instant::now(), end + Duration::from_secs(9), None);
        loop {
            let mut still = false;
            if let Ok(v) = self.uia.view(self.window, "", std::mem::replace(&mut far, 900)) {
                if let Some(n) = named(&v.nodes, &want, setting) {
                    if !n.flags.contains(&"disabled") || Instant::now() > end {
                        if Instant::now() > end { util::log(&format!("a step waited {} ms for its control", began.elapsed().as_millis())); }
                        check(&v, n)?;
                        return self.late(n, &v.text);
                    }
                }
                still = before.as_ref() == Some(&v.text);
                before = Some(v.text);
            }
            if stopped() { return Err(STOPPED.into()); }
            let now = Instant::now();
            if now > end && (still && !opening(self.window.hwnd) || self.ran == 0 || now > last) {
                if self.ran > 0 { util::log(&format!("a step gave up after {} ms", began.elapsed().as_millis())); }
                break;
            }
            std::thread::sleep(Duration::from_millis(80));
        }
        if checkbox.is_some() { return Err(changed()); }
        element(self.ids, target, setting).cloned().ok_or_else(missing)
    }

    /// The only way a step gets its control, so none can skip what an Allow was given for.
    fn find(&self, target: &Value, setting: bool) -> Result<Node, String> {
        let n = self.seek(target, setting)?;
        if self.agreed { self.same_place(element(self.ids, target, setting), n.id, &target.to_string())?; }
        Ok(n)
    }

    /// A step that was allowed is for what was selected, written and in that place when the card came up.
    fn still_allowed(&self, step: &Value) -> Result<(), String> {
        if !self.agreed || self.ran > 0 { return Ok(()); }
        fn items(v: &View) -> Vec<(&str, bool)> { v.nodes.iter().filter(|n| matches!(n.role, "ListItem" | "TreeItem" | "DataItem")).map(|n| (n.name.as_str(), n.flags.contains(&"selected"))).collect() }
        fn boxes(v: &View) -> Vec<(&str, &str)> { v.nodes.iter().filter(|n| matches!(n.role, "Edit" | "ComboBox")).map(|n| (n.name.as_str(), n.value.as_deref().unwrap_or(""))).collect() }
        let changed = |now: &View| {
            if crate::outcome::reselected(&items(self.ids), &items(now)) { return Some("what is selected".to_string()); }
            crate::outcome::rewritten(&boxes(self.ids), &boxes(now), now.watchable).map(|name| format!("what \"{name}\" holds"))
        };
        let mut what = changed(self.start);
        if what.is_some() && !self.start.watchable { if let Some(v) = self.longer() { what = changed(&v); } }
        if let Some(what) = what {
            return Err(format!("{what} changed since this was allowed. Nothing was pressed. Read the window again"));
        }
        // Where a picture was clicked, or the keyboard is, only the control's own name was compared until here.
        let point = step.get("click").or_else(|| step.get("double_click")).and_then(Value::as_array).and_then(|p| Some((p.first()?.as_f64()? as i32, p.get(1)?.as_f64()? as i32)));
        let held = if let Some((x, y)) = point {
            self.start.nodes.iter().filter(|n| !n.name.is_empty() && x >= n.rect.left && x < n.rect.right && y >= n.rect.top && y < n.rect.bottom)
                .min_by_key(|n| (n.rect.right - n.rect.left) as i64 * (n.rect.bottom - n.rect.top) as i64)
        } else if step.get("key").is_some() { self.start.focus() } else { None };
        match held {
            Some(n) => self.same_place(self.ids.nodes.iter().find(|o| o.id == n.id), n.id, &format!("\"{}\"", n.name)),
            None => Ok(()),
        }
    }

    fn same_place(&self, asked: Option<&Node>, found: u32, what: &str) -> Result<(), String> {
        let longer = (!self.start.watchable && !self.start.nodes.iter().any(|n| n.id == found)).then(|| self.longer()).flatten();
        same_row(self.ids, asked, longer.as_ref().unwrap_or(self.start), found, what)
    }

    /// A read stops at some hundreds of controls, and what was allowed can be further down.
    fn longer(&self) -> Option<View> { self.uia.view(self.window, "", 6000).ok() }

    fn late(&self, n: &Node, view: &str) -> Result<Node, String> {
        match crate::safety::agreed(&n.name, view) {
            Some(question) if !self.agreed => Err(format!("a question came up first ({question}). Read the window, then answer it in a step of its own")),
            _ => Ok(n.clone()),
        }
    }
}

unsafe fn pattern<T: Interface>(el: &IUIAutomationElement, id: UIA_PATTERN_ID) -> Option<T> {
    el.GetCurrentPatternAs::<T>(id).ok()
}

/// Gives the front to a window without a key, so what the person types next lands there. False if Windows wouldn't.
pub fn hand_over(h: HWND) -> bool {
    unsafe {
        for again in 0..3 {
            // Windows lets the program that sent the last input choose the front. This input does nothing else.
            if again > 0 { send(&[INPUT { r#type: INPUT_MOUSE, ..Default::default() }]); }
            let me = GetCurrentThreadId();
            let now = GetWindowThreadProcessId(GetForegroundWindow(), None);
            let joined = now != 0 && now != me && AttachThreadInput(me, now, true).as_bool();
            let _ = SetForegroundWindow(h);
            if joined { let _ = AttachThreadInput(me, now, false); }
            if GetForegroundWindow() == h { return true; }
        }
        false
    }
}
/// The taskbar or the desktop itself.
pub fn shell_window(h: HWND) -> bool { matches!(class_of(h).as_str(), "progman" | "workerw" | "shell_traywnd" | "shell_secondarytraywnd") }

/// The same, for a moment longer if it has to be: letters that wait for this window must not land in another.
pub fn surely(to: HWND) {
    let end = Instant::now() + Duration::from_secs(1);
    while !hand_over(to) {
        if Instant::now() > end { util::log("the front could not be given back"); return; }
        std::thread::sleep(Duration::from_millis(20));
    }
}
/// The person's window, where their pointer was, what they typed since, and whether it goes back even if they typed nothing.
type Owed = std::cell::Cell<Option<(HWND, POINT, crate::hands::Keep, bool)>>;

/// Waits for a moment in which the person's hands rest, and holds what they type from then on. None if there was none.
fn rested(j: &Job) -> Option<crate::hands::Keep> {
    loop {
        if !crate::hands::rest(|| j.over()) { return None; }
        let typed = crate::hands::keep();
        // They may have begun again just before that.
        if !crate::hands::busy() { return Some(typed); }
    }
}

/// The window Flick last had in front itself. Any other one there is the person's choice.
static CHOSEN: std::sync::atomic::AtomicIsize = std::sync::atomic::AtomicIsize::new(0);

/// The front, taken from a person who is at work in another window, for a tool that has to have it.
struct Borrowed<'a> { from: Option<(HWND, crate::hands::Keep)>, j: &'a Job, first: bool, went: bool, busy: bool }
fn borrow<'a>(j: &'a Job, app: &str) -> Result<Borrowed<'a>, String> {
    let front = unsafe { GetForegroundWindow() };
    let (first, went) = (j.first(), j.first() && j.went());
    let theirs = !front.is_invalid() && (if first { went || j.at_work() } else { j.yielded.load(Ordering::Acquire) || crate::hands::busy() || crate::hands::since() })
        && !aimed(app).is_some_and(|w| root(front) == root(w.hwnd));
    let busy = first && went && j.at_work();
    if !theirs { return Ok(Borrowed { from: None, j, first, went, busy }); }
    // Hands that never rest are not waited for any longer: what they type meanwhile is held just the same. Nor is
    // anybody waited for who has just asked for this.
    let typed = match if first { None } else { rested(j) } { Some(t) => t, None if j.over() => return Err(STOPPED.into()), None => crate::hands::keep() };
    Ok(Borrowed { from: Some((unsafe { GetForegroundWindow() }, typed)), j, first, went, busy })
}
impl Borrowed<'_> {
    /// They have gone on typing since.
    fn typing(&self) -> bool { self.from.as_ref().is_some_and(|(_, typed)| typed.any()) }
    /// They went to that window themselves, so it is where they are at work. What they have just asked to see comes to the front.
    fn picked(&self) -> bool {
        !self.first && self.from.as_ref().is_some_and(|(h, _)| pid_of(*h) != pid_of(HWND(CHOSEN.load(Ordering::Relaxed) as _)))
    }
    /// Gives it back: always, or only if they went on typing.
    fn back(&mut self, always: bool) {
        let Some((theirs, typed)) = self.from.take() else { return };
        let to = wanted(theirs, &typed, |_| false);
        if (always && (!self.first || self.went) || typed.any()) && unsafe { IsWindow(Some(to)) }.as_bool() {
            self.j.yielded.store(true, Ordering::Release);
            surely(to);
        }
        drop(typed);
    }
}

/// The window the person is to have back: the one they were in, or the one they have clicked since.
fn wanted(theirs: HWND, typed: &crate::hands::Keep, ours: impl Fn(HWND) -> bool) -> HWND {
    let Some(h) = typed.clicked().filter(|h| pid_of(*h) != std::process::id()) else { return theirs };
    if !shell_window(h) { return h; }
    // The taskbar brings up another one.
    let front = unsafe { GetForegroundWindow() };
    if front.is_invalid() || ours(front) { theirs } else { front }
}

fn repay(owed: &Owed, give_back: &impl Fn(HWND), place: &Place) {
    if let Some((h, p, typed, always)) = owed.take() {
        // A click is dealt with when the app gets to it, and must not find another window there by then.
        self::taken();
        let to = wanted(h, &typed, |f| place.has(f));
        if always || typed.any() {
            // What they clicked in Flick's own window stays in front.
            if !place.has(to) || !place.in_front() { give_back(to); }
            if to == h { unsafe { let _ = SetCursorPos(p.x, p.y); } }
        }
        drop(typed);
    }
}

/// How a step that can't be done behind other windows says so. It has done nothing by then.
const IN_FRONT: &str = "the window in front";

/// Steps that name a control and don't use the pointer or the keys.
fn fits_behind(step: &Value) -> bool {
    step.as_object().is_some_and(|o| o.keys().all(|k| matches!(k.as_str(), "click" | "set" | "value" | "select" | "toggle" | "expand" | "scroll" | "wait"))) && !step["click"].is_array()
}

/// Points of a control worth trying, the middle first and then the middle of the part inside `seen`.
fn points(r: RECT, seen: RECT) -> Vec<(i32, i32)> {
    let part = RECT { left: r.left.max(seen.left), top: r.top.max(seen.top), right: r.right.min(seen.right), bottom: r.bottom.min(seen.bottom) };
    let mut out = vec![center(r)];
    if part.right - part.left > 3 && part.bottom - part.top > 3 {
        let (x, y) = center(part);
        out.extend([(x, y), (x, part.top + ((part.bottom - part.top) / 4).clamp(2, 14)), (part.left + ((part.right - part.left) / 4).clamp(2, 24), y)]);
    }
    out
}

/// Where to click a control: a point that is showing and belongs to the app in front. The middle of a text box that runs on
/// below its window is on the taskbar, and a click there would do something else entirely.
unsafe fn spot(uia: &Uia, n: &Node) -> Result<(i32, i32), String> {
    let front = GetForegroundWindow();
    let owner = n.el.CurrentProcessId().unwrap_or(0) as u32;
    let tray = |h: HWND| { let mut c = [0u16; 24]; let k = GetClassNameW(h, &mut c); String::from_utf16_lossy(&c[..k.max(0) as usize]).ends_with("TrayWnd") };
    // Its own window, or a menu or list that belongs to it. Another window of the same app can lie over it, so there the
    // control itself has to be what is hit.
    let hits = |(x, y): (i32, i32)| {
        let h = GetAncestor(WindowFromPoint(POINT { x, y }), GA_ROOT);
        h == front || !h.is_invalid() && (root(h) == root(front) || tray(h) && tray(front) || !tray(h) && (pid_of(h) == pid_of(front) || pid_of(h) == owner) && uia.hits((x, y), &n.el))
    };
    let look = || {
        let r = n.el.CurrentBoundingRectangle().unwrap_or(n.rect);
        let mut w = RECT::default();
        let _ = GetWindowRect(front, &mut w);
        if r.right <= r.left { None } else { points(r, w).into_iter().find(|p| hits(*p)) }
    };
    if let Some(p) = look() { return Ok(p); }
    if let Some(p) = pattern::<IUIAutomationScrollItemPattern>(&n.el, UIA_ScrollItemPatternId) {
        let _ = p.ScrollIntoView();
        std::thread::sleep(Duration::from_millis(180));
        if let Some(p) = look() { return Ok(p); }
    }
    Err(format!("{} \"{}\" is not on screen or is covered by something. Nothing was clicked. Scroll it into view first.", n.role, n.name))
}
#[test]
fn a_box_that_runs_off_its_window_is_clicked_where_it_shows() {
    let window = RECT { left: 0, top: 0, right: 800, bottom: 550 };
    let p = points(RECT { left: 40, top: 400, right: 640, bottom: 760 }, window);
    assert_eq!(p[0], (340, 580));
    assert!(p[1..].iter().all(|&(x, y)| x < 640 && (400..550).contains(&y)));
    assert_eq!(points(RECT { left: 40, top: 900, right: 640, bottom: 990 }, window).len(), 1);
}

/// A press that was allowed goes only to a button with the same things beside it as when it was asked about.
fn same_row(asked: &View, old: Option<&Node>, now: &View, found: u32, what: &str) -> Result<(), String> {
    let line = |v: &View, node: Option<&Node>| node.map(|n| {
        let said: Vec<(u32, RECT, String)> = v.nodes.iter().map(|o| (o.id, o.rect, format!("{} {}", o.name, o.value.as_deref().unwrap_or("")).trim().to_string())).collect();
        let at = |r: RECT| (r.left, r.top, r.bottom);
        crate::outcome::beside(said.iter().map(|(id, r, s)| (*id, at(*r), s.as_str())), n.id, at(n.rect))
    });
    match (line(asked, old), line(now, now.nodes.iter().find(|n| n.id == found))) {
        (Some(a), Some(b)) if a == b => Ok(()),
        _ => Err(format!("what is beside {what} changed since it was allowed. Nothing was pressed. Read the window again")),
    }
}

fn sized(r: RECT) -> bool { r.right > r.left && r.bottom > r.top }

/// The model planned on a read it was sent with the request. Everything it names there has to be as it was, or nothing runs.
fn unchanged(sent: &View, now: &View, steps: &[Value]) -> Result<(), String> {
    for step in steps {
        for (kind, setting) in [("click", false), ("double_click", false), ("right_click", false), ("set", true), ("select", false), ("toggle", false), ("expand", false), ("scroll", false)] {
            let Some(target) = step.get(kind).filter(|t| t.is_string()) else { continue };
            let by_id = target.as_str().and_then(|s| s.strip_prefix('e')).is_some_and(|n| n.parse::<u32>().is_ok());
            let Some(old) = element(sent, target, setting) else {
                if by_id { return Err(format!("{target} is not on screen any more. Read the window again")); }
                continue;
            };
            let same = element(now, target, setting).is_some_and(|new| same_row(sent, Some(old), now, new.id, "it").is_ok() && new.name == old.name && new.role == old.role && new.value == old.value && new.flags.contains(&"disabled") == old.flags.contains(&"disabled")
                && unsafe { runtime_id(&new.el) == runtime_id(&old.el) });
            if !same { return Err(format!("{target} is not on screen any more. Read the window again")); }
        }
    }
    Ok(())
}

/// A control can change what it says between the read and the press: Report becomes Send. What was judged, and maybe
/// allowed, was the old name, so nothing else is pressed. A count that goes up is still the same control.
fn same_still(n: &Node) -> Result<(), String> {
    if stopped() { return Err(STOPPED.into()); }
    let Ok(now) = (unsafe { n.el.CurrentName() }) else { return Ok(()) };
    let (was, now) = (unsafe { n.el.CachedName() }.map(|b| clean(&b.to_string(), 120)).unwrap_or_default(), clean(&now.to_string(), 120));
    let plain = |s: &str| s.chars().filter(|c| !c.is_ascii_digit()).collect::<String>();
    if was == now || !crate::safety::risky(&now) && plain(&was) == plain(&now) { return Ok(()); }
    Err(format!("{} \"{was}\" says \"{now}\" by now. Nothing was pressed. Read the window again", n.role))
}

/// Presses a control the way it wants to be pressed, falling back to the pointer.
fn press_node(uia: &Uia, n: &Node, background: bool) -> Result<String, String> {
    same_still(n)?;
    unsafe {
        if n.flags.contains(&"disabled") {
            return Err(format!("{} \"{}\" is disabled", n.role, n.name));
        }
        if told(n) { return Ok(format!("pressed {} \"{}\"", n.role, n.name)); }
        if let Some(p) = pattern::<IUIAutomationInvokePattern>(&n.el, UIA_InvokePatternId) {
            if p.Invoke().is_ok() {
                return Ok(format!("pressed {} \"{}\"", n.role, n.name));
            }
        }
        if let Some(p) = pattern::<IUIAutomationTogglePattern>(&n.el, UIA_TogglePatternId) {
            if p.Toggle().is_ok() {
                return Ok(format!("toggled {} \"{}\"", n.role, n.name));
            }
        }
        if let Some(p) = pattern::<IUIAutomationSelectionItemPattern>(&n.el, UIA_SelectionItemPatternId) {
            if p.Select().is_ok() {
                return Ok(format!("selected {} \"{}\"", n.role, n.name));
            }
        }
        if let Some(p) = pattern::<IUIAutomationExpandCollapsePattern>(&n.el, UIA_ExpandCollapsePatternId) {
            if p.Expand().is_ok() {
                return Ok(format!("opened {} \"{}\"", n.role, n.name));
            }
        }
        if background {
            return Err(format!("{} \"{}\" can only be clicked with the pointer, which needs the window in front", n.role, n.name));
        }
        let (x, y) = spot(uia, n)?;
        click_at(x, y);
        Ok(format!("clicked {} \"{}\"", n.role, n.name))
    }
}

fn as_text(v: &Value) -> String {
    v.as_str().map(str::to_string).unwrap_or_else(|| if v.is_null() { String::new() } else { v.to_string() })
}

/// Windows hands line breaks back in its own way.
fn same_text(a: &str, b: &str) -> bool {
    let plain = |t: &str| t.replace("\r\n", "\n").replace('\r', "\n").trim().to_string();
    plain(a) == plain(b)
}
#[test]
fn a_box_holds_the_same_text_whatever_its_line_breaks() {
    assert!(same_text("one\r\ntwo\r", "one\ntwo") && same_text(" 7 ", "7"));
    assert!(!same_text("0", "7") && !same_text("one two", "one\ntwo"));
}

/// On, off, or neither.
fn as_switch(v: &Value) -> Option<bool> {
    match as_text(v).trim().to_lowercase().as_str() {
        "true" | "on" | "yes" | "1" | "checked" => Some(true),
        "false" | "off" | "no" | "0" | "unchecked" => Some(false),
        _ => None,
    }
}

/// The older Windows control behind an element, when it is of this kind. Those are asked and told directly: through
/// UI Automation a drop-down only shows the new option without its app hearing of it, and a slider counts in percent.
unsafe fn classic(n: &Node, kind: &str) -> Option<HWND> {
    let h = n.el.CurrentNativeWindowHandle().ok().filter(|h| !h.is_invalid())?;
    let mut name = [0u16; 128];
    let len = GetClassNameW(h, &mut name).max(0) as usize;
    String::from_utf16_lossy(&name[..len]).to_lowercase().contains(kind).then_some(h)
}
unsafe fn tell(h: HWND, message: u32, w: usize, l: isize) -> Option<isize> {
    let mut out = 0usize;
    (SendMessageTimeoutW(h, message, WPARAM(w), LPARAM(l), SMTO_ABORTIFHUNG, 800, Some(&mut out)).0 != 0).then_some(out as isize)
}

/// Asks a control for a number. An app that is busy with the step before gets some seconds to answer.
unsafe fn asked(h: HWND, message: u32) -> Option<isize> {
    let end = Instant::now() + Duration::from_secs(6);
    loop {
        match tell(h, message, 0, 0) {
            None if Instant::now() < end && !stopped() && IsWindow(Some(h)).as_bool() => std::thread::sleep(Duration::from_millis(20)),
            answer => return answer,
        }
    }
}

/// Buttons and boxes of a Windows Forms app press themselves when they are told to, and stay where they are. Asked through
/// UI Automation, they bring their app to the front first, and what the person types at that moment is lost.
unsafe fn told(n: &Node) -> bool {
    const CLICK: u32 = 0xF5;
    if !matches!(n.role, "Button" | "CheckBox" | "RadioButton") { return false; }
    // Not waited for: a press can open a box that has to be answered first.
    classic(n, "windowsforms").filter(|_| classic(n, ".button.").is_some()).is_some_and(|h| PostMessageW(Some(h), CLICK, WPARAM(0), LPARAM(0)).is_ok())
}

/// Switches an older check box as if it had been clicked, by the message its window would have got.
unsafe fn tick(n: &Node, on: bool) -> bool {
    const SET_CHECK: u32 = 0xF1;
    if n.role != "CheckBox" { return false; }
    let Some(h) = classic(n, "button") else { return false };
    let Ok(parent) = GetParent(h) else { return false };
    // The kinds that change their own mark, which a click does before the window hears of it.
    if matches!(GetWindowLongW(h, GWL_STYLE) & 0xF, 3 | 6) { tell(h, SET_CHECK, on as usize, 0); }
    tell(parent, WM_COMMAND, GetDlgCtrlID(h) as usize & 0xffff, h.0 as isize).is_some()
}

/// This text box belongs to a box with a list.
unsafe fn in_combo(e: &IUIAutomationElement) -> bool {
    let Ok(h) = e.CurrentNativeWindowHandle() else { return false };
    if h.is_invalid() { return false; }
    let mut name = [0u16; 64];
    GetParent(h).is_ok_and(|p| { let n = GetClassNameW(p, &mut name).max(0) as usize; String::from_utf16_lossy(&name[..n]).to_lowercase().contains("combobox") })
}

/// Puts text in a standard box in place of what is there, as typing or pasting would: its window hears of the change.
unsafe fn enter_text(e: &IUIAutomationElement, text: &str) -> bool {
    const SELECT: u32 = 0xB1;
    const REPLACE: u32 = 0xC2;
    let Ok(h) = e.CurrentNativeWindowHandle() else { return false };
    if h.is_invalid() || GetWindowLongW(h, GWL_STYLE) & 0x800 != 0 { return false; }
    let t = wide(text);
    tell(h, SELECT, 0, -1).is_some() && tell(h, REPLACE, 1, t.as_ptr() as isize).is_some()
}

/// Gives a control its value the way that kind of control takes one. None: it is a plain text field.
unsafe fn set_value(uia: &Uia, w: &Window, n: &Node, value: &Value, confirmed_box: &mut Option<bool>) -> Option<Result<String, String>> {
    let said = |v: &str| Ok(format!("set {} \"{}\" to {}", n.role, n.name, clean(v, 60)));
    if matches!(n.role, "CheckBox" | "RadioButton" | "Button") {
        if let Some(p) = pattern::<IUIAutomationTogglePattern>(&n.el, UIA_TogglePatternId) {
            let Some(on) = as_switch(value) else { return Some(Err(format!("{} \"{}\" takes true or false", n.role, n.name))) };
            for _ in 0..3 {
                if stopped() { return Some(Err(STOPPED.into())); }
                if p.CurrentToggleState().is_ok_and(|s| (s == ToggleState_On) == on && s != ToggleState_Indeterminate) {
                    *confirmed_box = (n.role == "CheckBox").then_some(on);
                    return Some(said(if on { "on" } else { "off" }));
                }
                // Told to its window, even a greyed-out box would change.
                if n.flags.contains(&"disabled") { return Some(Err(format!("{} \"{}\" is disabled", n.role, n.name))); }
                // The usual way brings some older apps to the front. Telling its window directly doesn't.
                let was = p.CurrentToggleState().ok();
                if told(n) {
                    let end = Instant::now() + Duration::from_millis(2000);
                    while Instant::now() < end && !stopped() && p.CurrentToggleState().ok() == was { std::thread::sleep(Duration::from_millis(5)); }
                    // Pressed again only when the press did something, as one with a state in the middle needs two.
                    if p.CurrentToggleState().ok() == was { break; }
                    continue;
                }
                if tick(n, on) && p.CurrentToggleState().is_ok_and(|s| (s == ToggleState_On) == on) { continue; }
                if let Err(e) = p.Toggle() { return Some(Err(format!("couldn't switch \"{}\": {e}", n.name))); }
                let end = Instant::now() + Duration::from_millis(300);
                while Instant::now() < end && !stopped() && p.CurrentToggleState().ok() == was { std::thread::sleep(Duration::from_millis(5)); }
                if p.CurrentToggleState().ok() == was { break; }
            }
            if stopped() { return Some(Err(STOPPED.into())); }
            return Some(Err(format!("pressed \"{}\", but it did not change", n.name)));
        }
        if let Some(p) = pattern::<IUIAutomationSelectionItemPattern>(&n.el, UIA_SelectionItemPatternId) {
            return Some(match as_switch(value) {
                Some(true) => p.Select().map_err(|e| format!("couldn't choose \"{}\": {e}", n.name)).and_then(|_| said("on")),
                _ => Err("An option like this is turned off by choosing another one".into()),
            });
        }
    }
    if let Some(h) = classic(n, "trackbar") {
        const POSITION: u32 = WM_USER;
        let Ok(want) = as_text(value).trim().trim_end_matches('%').trim().parse::<f64>() else { return Some(Err(format!("{} \"{}\" takes a number", n.role, n.name))) };
        let busy = || Some(Err(format!("{} \"{}\" does not answer, because its app is busy. Read the window again before going on", n.role, n.name)));
        let (Some(lo), Some(hi)) = (asked(h, POSITION + 1), asked(h, POSITION + 2)) else { return busy() };
        let (lo, hi) = (lo as f64, hi as f64);
        if !want.is_finite() || want < lo || want > hi { return Some(Err(format!("\"{}\" goes from {lo} to {hi}", n.name))); }
        let at = want.round() as i32 as usize;
        tell(h, POSITION + 5, 1, at as isize);
        // Its window hears of it as if the knob had been let go there.
        let across = if GetWindowLongW(h, GWL_STYLE) & 2 != 0 { WM_VSCROLL } else { WM_HSCROLL };
        if let Ok(parent) = GetParent(h) { tell(parent, across, 4 | (at & 0xffff) << 16, h.0 as isize); tell(parent, across, 8, h.0 as isize); }
        // What it was told waits for it while it is busy.
        return match asked(h, POSITION) {
            Some(now) if now == at as isize => Some(said(&now.to_string())),
            Some(now) => Some(Err(format!("requested {want} for \"{}\", but it shows {now}. Read the window again", n.name))),
            None => busy(),
        };
    }
    if matches!(n.role, "Slider" | "Spinner") {
        // A number box without limits on a web page says it goes from 0 to 0. It is a box to write in, not a slider.
        if let Some(p) = pattern::<IUIAutomationRangeValuePattern>(&n.el, UIA_RangeValuePatternId).filter(|p| p.CurrentMaximum().unwrap_or(f64::MAX) > p.CurrentMinimum().unwrap_or(f64::MIN)) {
            let Ok(want) = as_text(value).trim().trim_end_matches('%').trim().parse::<f64>() else { return Some(Err(format!("{} \"{}\" takes a number", n.role, n.name))) };
            let (lo, hi) = (p.CurrentMinimum().unwrap_or(f64::MIN), p.CurrentMaximum().unwrap_or(f64::MAX));
            if !want.is_finite() || want < lo || want > hi { return Some(Err(format!("\"{}\" goes from {lo} to {hi}", n.name))); }
            if stopped() { return Some(Err(STOPPED.into())); }
            if let Err(e) = p.SetValue(want) { return Some(Err(format!("couldn't set \"{}\": {e}", n.name))); }
            // A successful write can snap back. Never substitute the requested number for a missing observation.
            let end = Instant::now() + Duration::from_millis(300);
            while p.CurrentValue().is_ok_and(|now| now != want) && Instant::now() < end && !stopped() { std::thread::sleep(Duration::from_millis(10)); }
            return Some(match p.CurrentValue() {
                Ok(now) if now == want => said(&now.to_string()),
                Ok(now) => Err(format!("requested {want} for \"{}\", but it shows {now}. Read the window again", n.name)),
                Err(_) => Err(format!("couldn't confirm {want} for \"{}\". Read the window again", n.name)),
            });
        }
    }
    if n.role == "ComboBox" {
        return choose(uia, w, n, &as_text(value));
    }
    None
}

/// Choose from a drop-down list by the option's name. A missing one is an error that lists what there is.
unsafe fn choose(uia: &Uia, w: &Window, n: &Node, title: &str) -> Option<Result<String, String>> {
    let want = title.trim().to_lowercase();
    if let Some(h) = classic(n, "combobox") {
        let count = asked(h, CB_GETCOUNT).unwrap_or(0).clamp(0, 5000) as usize;
        let options: Vec<String> = (0..count).map(|i| {
            let mut b = vec![0u16; tell(h, CB_GETLBTEXTLEN, i, 0).unwrap_or(0).max(0) as usize + 2];
            tell(h, CB_GETLBTEXT, i, b.as_mut_ptr() as isize);
            String::from_utf16_lossy(&b).trim_end_matches('\0').to_string()
        }).collect();
        // CBS_DROPDOWNLIST: one that cannot be typed into. In the others only the very same words mean an option.
        let fixed = GetWindowLongW(h, GWL_STYLE) & 3 == 3;
        let at = options.iter().position(|o| o.to_lowercase() == want).or_else(|| options.iter().position(|o| fixed && !want.is_empty() && o.to_lowercase().starts_with(&want)));
        if let Some(i) = at {
            tell(h, CB_SETCURSEL, i, 0);
            if let Ok(parent) = GetParent(h) {
                let id = GetDlgCtrlID(h) as usize & 0xffff;
                for heard in [CBN_SELENDOK, CBN_SELCHANGE] { tell(parent, WM_COMMAND, id | (heard as usize) << 16, h.0 as isize); }
            }
            // Its app can have put it back at once.
            return Some(match asked(h, CB_GETCURSEL) {
                Some(now) if now == i as isize => Ok(format!("set ComboBox \"{}\" to {}", n.name, clean(&options[i], 60))),
                Some(now) => Err(format!("chose {} in \"{}\", but it now shows {}", clean(&options[i], 60), n.name, options.get(now as usize).map_or("nothing".into(), |o| clean(o, 60)))),
                None => Err(format!("\"{}\" does not answer, because its app is busy. Read the window again before going on", n.name)),
            });
        }
        if fixed && !options.is_empty() {
            return Some(Err(format!("\"{}\" has no option \"{}\"; options: {}", n.name, clean(title, 60), options.iter().take(40).map(|o| clean(o, 40)).collect::<Vec<_>>().join(", "))));
        }
        return None;
    }
    let list = pattern::<IUIAutomationExpandCollapsePattern>(&n.el, UIA_ExpandCollapsePatternId)?;
    let _ = list.Expand();
    let items = uia.a.CreatePropertyCondition(UIA_ControlTypePropertyId, &windows::Win32::System::Variant::VARIANT::from(UIA_ListItemControlTypeId.0)).ok()?;
    let mut names: Vec<String> = vec![];
    let end = Instant::now() + Duration::from_millis(1200);
    loop {
        // The options hang under the box itself, or in a popup of its window.
        let places = [Some(n.el.clone()), uia.a.ElementFromHandle(w.hwnd).ok()];
        for place in places.into_iter().flatten() {
            let Ok(found) = place.FindAll(TreeScope_Descendants, &items) else { continue };
            let all: Vec<(String, IUIAutomationElement)> = (0..found.Length().unwrap_or(0)).filter_map(|i| found.GetElement(i).ok())
                .map(|e| (e.CurrentName().map(|b| b.to_string()).unwrap_or_default(), e)).filter(|(s, _)| !s.is_empty()).collect();
            let hit = all.iter().find(|(s, _)| s.to_lowercase() == want).or_else(|| all.iter().find(|(s, _)| !want.is_empty() && s.to_lowercase().starts_with(&want)));
            if let Some((name, e)) = hit {
                // A web page hears of a press on an option. Of one that is only selected it doesn't.
                let ok = pattern::<IUIAutomationInvokePattern>(e, UIA_InvokePatternId).is_some_and(|p| p.Invoke().is_ok())
                    || pattern::<IUIAutomationSelectionItemPattern>(e, UIA_SelectionItemPatternId).is_some_and(|p| p.Select().is_ok());
                let _ = list.Collapse();
                return Some(if ok { Ok(format!("set ComboBox \"{}\" to {}", n.name, clean(name, 60))) } else { Err(format!("couldn't choose \"{}\"", clean(name, 60))) });
            }
            if names.is_empty() { names = all.into_iter().map(|(s, _)| clean(&s, 40)).collect(); }
            if !names.is_empty() { break; }
        }
        if !names.is_empty() || Instant::now() > end || stopped() { break; }
        std::thread::sleep(Duration::from_millis(80));
    }
    let _ = list.Collapse();
    // A box you can also type into takes other text.
    if pattern::<IUIAutomationValuePattern>(&n.el, UIA_ValuePatternId).is_some_and(|p| p.CurrentIsReadOnly().is_ok_and(|r| !r.as_bool())) { return None; }
    names.truncate(40);
    Some(Err(if names.is_empty() { format!("\"{}\" shows no options to read", n.name) } else { format!("\"{}\" has no option \"{}\"; options: {}", n.name, clean(title, 60), names.join(", ")) }))
}

fn menu_path(uia: &Uia, w: &Window, path: &str, labels: &mut Vec<(String, String)>, still: &impl Fn() -> Result<(), String>) -> Result<String, String> {
    let parts: Vec<String> = path.split('>').map(|p| p.trim().to_lowercase()).filter(|p| !p.is_empty()).collect();
    if parts.is_empty() {
        return Err("empty menu path".into());
    }
    for (i, part) in parts.iter().enumerate() {
        let mut found = None;
        let end = Instant::now() + Duration::from_millis(1500);
        while found.is_none() && Instant::now() < end {
            // The menu bar lives in the window. Open menus are their own popups.
            let mut places = vec![w.clone()];
            places.extend(windows().into_iter().filter(|o| o.pid == w.pid && o.hwnd != w.hwnd));
            unsafe {
                let mut h = FindWindowExW(None, None, windows::core::w!("#32768"), PCWSTR::null()).unwrap_or_default();
                while !h.is_invalid() {
                    // Another app's open menu is the person's.
                    if pid_of(h) == pid_of(w.hwnd) || pid_of(h) == w.pid { places.push(describe(h)); }
                    h = FindWindowExW(None, Some(h), windows::core::w!("#32768"), PCWSTR::null()).unwrap_or_default();
                }
            }
            for p in places {
                if let Ok(v) = uia.view(&p, "", 600) {
                    if let Some(idx) = v.nodes.iter().position(|n| n.role == "MenuItem" && n.name.to_lowercase().replace('&', "") == *part) {
                        found = Some((v, idx));
                        break;
                    }
                }
            }
            still()?;
            if found.is_none() { pause(120)?; }
        }
        let Some((v, idx)) = found else {
            return Err(format!("no menu item “{}”", part));
        };
        let n = &v.nodes[idx];
        unsafe {
            let last = i + 1 == parts.len();
            if !last {
                if let Some(p) = pattern::<IUIAutomationExpandCollapsePattern>(&n.el, UIA_ExpandCollapsePatternId) {
                    if p.Expand().is_ok() {
                        continue;
                    }
                }
            }
            labels.push(("MenuItem".into(), n.name.clone()));
            press_node(uia, n, false)?;
        }
    }
    Ok(format!("chose {path}"))
}

/// All the text of a document or a box of several lines. None for any other control.
unsafe fn page(e: &IUIAutomationElement) -> Option<String> {
    let many = e.CurrentControlType().is_ok_and(|t| t == UIA_DocumentControlTypeId)
        || e.CurrentNativeWindowHandle().is_ok_and(|h| !h.is_invalid() && GetWindowLongW(h, GWL_STYLE) & 4 != 0 && { let mut c = [0u16; 64]; let n = GetClassNameW(h, &mut c); let c = String::from_utf16_lossy(&c[..n.max(0) as usize]).to_lowercase(); c == "edit" || c.contains(".edit.") });
    if !many || e.CurrentIsKeyboardFocusable().is_ok_and(|b| !b.as_bool()) { return None; }
    pattern::<IUIAutomationTextPattern>(e, UIA_TextPatternId).and_then(|p| p.DocumentRange().ok()).and_then(|r| r.GetText(4000).ok()).map(|b| b.to_string())
        .or_else(|| pattern::<IUIAutomationValuePattern>(e, UIA_ValuePatternId).and_then(|p| p.CurrentValue().ok()).map(|b| b.to_string()))
}

/// Presses the keys for a new document or tab and waits until it is there. Notepad can take a second over it, and what
/// was typed meanwhile went into the note that was already open.
unsafe fn begin_new(uia: &Uia, keys: &[VIRTUAL_KEY], k: &str) -> Result<String, String> {
    let place = || { let w = GetForegroundWindow(); (w.0 as isize, focused().map_or(0, |f| f.0.0 as isize), describe(w).title) };
    // A box that UI Automation is too slow to tell of is asked itself.
    let plain = || focused().filter(|(h, c)| c.contains("edit") && GetWindowLongW(*h, GWL_STYLE) & 4 != 0).and_then(|(h, _)| tell(h, WM_GETTEXTLENGTH, 0, 0)).map(|n| n > 0);
    let here = || uia.a.GetFocusedElement().ok().and_then(|e| page(&e)).map(|t| !t.trim().is_empty()).or_else(plain);
    let (was, full) = (place(), here());
    press(keys);
    let begun = Instant::now();
    loop {
        pause(40)?;
        let (now, holds) = (place(), here());
        let moved = now != was;
        match holds {
            Some(false) if moved || full == Some(true) => break,
            None if moved => break,
            _ => {}
        }
        if begun.elapsed() > Duration::from_millis(if full == Some(true) { 4000 } else { 1000 }) {
            if holds == Some(true) && now.0 == was.0 && now.1 == was.1 {
                return Err(format!("{k} opened nothing new, and the document in front already has words in it. Nothing was typed. Look before going on."));
            }
            break;
        }
    }
    Ok(format!("pressed {k}"))
}

fn window_list(pid: u32) -> Vec<(isize, String)> {
    windows().into_iter().filter(|w| w.pid == pid).map(|w| (w.hwnd.0 as isize, w.title)).collect()
}

/// Waits a moment until a control, or something inside it, has the keyboard.
unsafe fn has_keys(uia: &Uia, n: &Node) -> bool {
    let end = Instant::now() + Duration::from_millis(300);
    loop {
        if n.el.CurrentHasKeyboardFocus().is_ok_and(|b| b.as_bool()) { return true; }
        let at = uia.a.GetFocusedElement().ok().and_then(|e| e.CurrentBoundingRectangle().ok());
        let r = n.el.CurrentBoundingRectangle().unwrap_or(n.rect);
        if at.is_some_and(|a| a.right > a.left && a.left >= r.left && a.top >= r.top && a.right <= r.right && a.bottom <= r.bottom) { return true; }
        if stopped() || Instant::now() > end { return false; }
        std::thread::sleep(Duration::from_millis(15));
    }
}

/// Nobody types or presses where the person has put the keyboard since it was last looked at.
fn unmoved(uia: &Uia, kept: &Option<(Vec<i32>, u32)>) -> Result<(), String> {
    let Some((was, _)) = kept.as_ref().filter(|k| !k.0.is_empty() && crate::hands::after(k.1)) else { return Ok(()) };
    match uia.focus() {
        // A surface without a name is nowhere to write, and some apps make a new one all the time: Paint for every shape.
        // An editor on a page can be nameless too, but it says that it holds text.
        Some(n) if n.name.is_empty() && matches!(n.role, "Pane" | "Group" | "Window" | "Custom") && unsafe { n.el.GetCurrentPattern(UIA_TextPatternId) }.is_err() => Ok(()),
        Some(n) if unsafe { runtime_id(&n.el) } != *was => Err(format!("the person has put the keyboard on {} \"{}\" meanwhile. Nothing was typed or pressed. Look again before going on", n.role, n.name)),
        _ => Ok(()),
    }
}

/// Keys that bring up something to type into.
fn opens(keys: &[VIRTUAL_KEY]) -> bool {
    let Some((last, with)) = keys.split_last() else { return false };
    let key = |c: char| *last == VIRTUAL_KEY(c as u16);
    match with {
        [] => matches!(*last, VK_F3 | VK_F4 | VK_F6),
        [VK_CONTROL] => "FGHKLEOSP".chars().any(key),
        [VK_CONTROL, VK_SHIFT] => "FOPS".chars().any(key),
        [VK_MENU] => key('D'),
        [VK_LWIN] => "RSQ".chars().any(key),
        _ => false,
    }
}

/// Whether a box holds one line only, so that a line break is Enter to it. None where it doesn't say.
unsafe fn one_line(e: &IUIAutomationElement) -> Option<bool> {
    if let Ok(h) = e.CurrentNativeWindowHandle() {
        let class = class_of(h);
        if !h.is_invalid() && (class == "edit" || class.contains(".edit.")) { return Some(GetWindowLongW(h, GWL_STYLE) & 4 == 0); }
    }
    // Chrome and what is made with it says so of a box on a page.
    if e.CurrentControlType().ok()? != UIA_EditControlTypeId || e.CurrentFrameworkId().ok()?.to_string() != "Chrome" { return None; }
    let says = e.CurrentAriaProperties().ok()?.to_string();
    (!says.is_empty()).then(|| !says.contains("multiline=true"))
}

/// The text of the last typing step, if nothing after it could have changed what was typed.
fn typed_last(steps: &[Value]) -> Option<String> {
    let at = steps.iter().rposition(|s| s.get("type").is_some())?;
    let calm = |s: &Value| ["click", "wait", "scroll"].iter().any(|k| s.get(*k).is_some());
    steps[at + 1..].iter().all(calm).then(|| body(&lines(steps[at]["type"].as_str().unwrap_or(""))))
}

/// Whether what was typed can be seen now. Where a text is too long to be read whole, or is a password, nobody can tell.
fn landed(all: &str, before: &View, after: &View) -> bool {
    let said = |v: &View| v.nodes.iter().map(|n| format!("{}\n{}", n.name, n.value.as_deref().unwrap_or(""))).collect::<Vec<_>>();
    // Only the box that was typed into counts, where it is known.
    let known = after.nodes.iter().any(|n| n.focused && n.value.is_some());
    after.nodes.iter().any(|n| (n.focused || !known) && n.value.as_deref().is_some_and(|v| v.chars().count() >= 1990 || v.contains("never read")))
        || crate::outcome::appeared(all, &said(before), &said(after))
}

/// What a box holds when it took only the start of what was typed.
fn took_part(all: &str, before: &View, after: &View) -> Option<String> {
    let changed: Vec<(&str, &str, bool)> = after.nodes.iter().filter(|n| matches!(n.role, "Edit" | "Document" | "ComboBox")).filter_map(|n| {
        let was = before.nodes.iter().find(|b| b.id == n.id).and_then(|b| b.value.as_deref()).unwrap_or("");
        n.value.as_deref().filter(|now| *now != was).map(|now| (was, now, n.focused))
    }).collect();
    crate::outcome::part_taken(all, &changed)
}

fn act(uia: &Uia, views: &mut HashMap<isize, View>, app: &str, args: &Value, background: bool, j: &Job, labels: &mut Vec<(String, String)>) -> Result<Value, String> {
    let w = aimed(app).ok_or_else(|| format!("No open window matches “{app}”. Use open first."))?;
    let steps = args["steps"].as_array().cloned().unwrap_or_default();
    if steps.is_empty() {
        return Err("No steps given.".into());
    }
    let moved = &j.moved;
    let background = background || moved.load(Ordering::Acquire);
    if background && (app.trim().is_empty() || app.trim().eq_ignore_ascii_case("front")) {
        return Err("Name the original app for background work.".into());
    }
    if background && !steps.iter().all(fits_behind) {
        return Err("Use named controls or control IDs in the background. No foreground input was sent.".into());
    }
    // The person took over after this task had an app in front: named steps go on behind their windows, at once.
    // Flick's own pill has the front only while they type in it, so that is their window too.
    let place = Place::of(w.hwnd, w.pid);
    let here = || place.in_front();
    let taken = || {
        if j.first() {
            if here() || !j.went() { return false; }
            // From here on this is a task that goes on behind their windows.
            j.fronted.store(true, Ordering::Release);
            j.yielded.store(true, Ordering::Release);
        }
        if here() { return crate::hands::busy(); }
        j.yielded.load(Ordering::Acquire) || crate::hands::busy() || crate::hands::since()
    };
    // Their window and pointer, taken for a moment by a step that only works in front.
    let owed = Owed::default();
    let give_back = |to: HWND| {
        j.yielded.store(true, Ordering::Release);
        surely(to);
    };
    // For what only works in front: between two of the person's own moves, not in the middle of one.
    let forward = || {
        if !here() && (taken() || j.first() && j.at_work()) {
            // Taken before, and they went somewhere else since: that is their window now.
            drop(owed.take());
            // Who has just asked for this is not waited for, and sees what they asked for unless they go on typing.
            let always = !j.first();
            let Some(typed) = (if !always { Some(crate::hands::keep()) } else { rested(j) }) else { return false };
            let mut p = POINT::default();
            unsafe { let _ = GetCursorPos(&mut p); owed.set(Some((GetForegroundWindow(), p, typed, always))); }
        }
        let there = bring(w.hwnd);
        if there { j.fronted.store(true, Ordering::Release); CHOSEN.store(w.hwnd.0 as isize, Ordering::Relaxed); }
        there
    };
    // A read the model was sent unasked is no look at the window since a click.
    let unread = !background && here() && views.get(&(w.hwnd.0 as isize)).is_none_or(|v| v.first);
    let mut stayed = !background && fits_behind(&steps[0]) && taken();
    if !background && !stayed && !forward() {
        return Err(format!("Couldn't bring {} to the front. Ask the person to click it, then try again.", w.app));
    }
    started(w.pid);
    let before_view = uia.read(&w, "", 450, || j.over()).map_err(|e| format!("Couldn't read {}: {e}", w.app))?;
    let before = before_view.text.clone();
    // They clicked in this window after they had asked, and nobody had looked by then. The keyboard may be where they write.
    let clicked = unread && j.asked.1 != 0 && crate::hands::after(j.asked.1) && crate::hands::clicked();
    crate::hands::acted();
    // Ids refer to the last read the model saw, when there was one.
    let last = views.remove(&(w.hwnd.0 as isize));
    let ids = last.as_ref().unwrap_or(&before_view);
    if ids.first { unchanged(ids, &before_view, &steps)?; }
    let before_windows = window_list(w.pid);
    aim(app, &w);
    let mut did = vec![];
    let mut boxes = HashMap::new();
    let mut only_boxes = true;
    // The box has said that it took the last thing typed.
    let sure = std::cell::Cell::new(false);
    // Text put by hand into something that can't say what it holds.
    let unproved = std::cell::RefCell::new(None::<String>);
    // What had the keyboard when it was last looked at, and when that was. Null: nobody knows.
    let keyboard = std::cell::RefCell::new(ids.focus().map(|n| (unsafe { runtime_id(&n.el) }, ids.at)));
    // What had it before a key that opens something to type into.
    let opener = std::cell::RefCell::new(None::<(String, Vec<i32>)>);
    // Lives while steps go on behind the person's window, and never while Flick itself takes the front.
    let guard = std::cell::RefCell::new(None);
    let forward = || { drop(guard.take()); forward() };
    for (i, step) in steps.iter().enumerate() {
        if j.over() {
            did.push(format!("Stopped by the user before step {}.", i + 1));
            break;
        }
        if !background && moved.load(Ordering::Acquire) {
            did.push(format!("step {} failed: switched to background. Keep completed steps and continue with named controls in the original app.", i+1));
            break;
        }
        let mut behind = background || fits_behind(step) && taken();
        if !behind && !here() && !(taken() && forward()) {
            did.push(format!("Stopped before step {}. {} is no longer in front, so the person may be using the PC. Inspect the visible window before continuing. Do not repeat completed steps.", i + 1, w.app));
            break;
        }
        if behind && !here() { guard.borrow_mut().get_or_insert_with(|| crate::hands::guard(place.root, w.pid, j.yielded.clone())); }
        let at = Finder { uia, window: &w, ids, start: &before_view, ran: i, agreed: args["_agreed"].as_bool() == Some(true) };
        let mut confirmed_box = None;
        let mut run = |background: bool| -> Result<String, String> { unsafe {
            // They can have gone to another window while a control was looked for, or its app was busy.
            let still = || if stopped() { Err(STOPPED.to_string()) } else if background || here() { Ok(()) } else { Err(format!("nothing more was done, as this needs {IN_FRONT}")) };
            // What is at a point was judged when the model chose it. It can be something else by the time of the click.
            let by_now = |found: &Option<(String, String)>| match found {
                _ if args["_agreed"].as_bool() == Some(true) && (found.is_none() || args["_point"] != json!(found)) =>
                    Err("The control at that point changed since approval. Nothing was pressed. Look again.".to_string()),
                Some((role, name)) if args["_agreed"].as_bool() != Some(true) && crate::safety::presses(role, name) => Err(format!("{role} \"{name}\" is there by now, and that needs the person's say-so. Nothing was pressed. Read the window, then press it as a step of its own")),
                _ => Ok(()),
            };
            // The places were counted from a picture, which is right only while the window is where it was.
            if ["click", "double_click", "right_click", "drag"].iter().any(|k| step.get(*k).is_some_and(Value::is_array)) {
                if let Some([h, l, t, r, b]) = args["_shot"].as_array().and_then(|s| <[i64; 5]>::try_from(s.iter().filter_map(Value::as_i64).collect::<Vec<_>>()).ok()) {
                    let now = frame_of(HWND(h as _));
                    if [now.left, now.top, now.right, now.bottom].map(i64::from) != [l, t, r, b] { return Err("the window has moved or changed size since that picture, so nothing was pressed. Take a new screenshot".into()); }
                }
            }
            at.still_allowed(step)?;
            let find = |t: &Value, setting: bool| { let n = at.find(t, setting)?; still()?; Ok::<Node, String>(n) };
            if let Some(t) = step.get("click") {
                if let Value::Array(p) = t {
                    let (x, y) = (p.first().and_then(|v| v.as_f64()).unwrap_or(0.0) as i32, p.get(1).and_then(|v| v.as_f64()).unwrap_or(0.0) as i32);
                    let found = uia.point(x, y);
                    still()?;
                    by_now(&found)?;
                    labels.extend(found);
                    click_at(x, y);
                    return Ok("clicked that place".into());
                }
                let n = &find(t, false)?;
                labels.push((n.role.to_string(), n.name.clone()));
                return press_node(uia, n, background);
            }
            if let Some((t, right)) = step.get("double_click").map(|t| (t, false)).or_else(|| step.get("right_click").map(|t| (t, true))) {
                let how = if right { "right-clicked" } else { "double-clicked" };
                let (x, y, what) = if let Value::Array(p) = t {
                    let (x, y) = (p.first().and_then(|v| v.as_f64()).unwrap_or(0.0) as i32, p.get(1).and_then(|v| v.as_f64()).unwrap_or(0.0) as i32);
                    let found = if right { None } else { uia.point(x, y) };
                    still()?;
                    by_now(&found)?;
                    labels.extend(found);
                    (x, y, format!("at {x},{y}"))
                } else {
                    let n = &find(t, false)?;
                    if let Some(p) = pattern::<IUIAutomationScrollItemPattern>(&n.el, UIA_ScrollItemPatternId) { let _ = p.ScrollIntoView(); }
                    if !right { labels.push((n.role.to_string(), n.name.clone())); }
                    let (x, y) = spot(uia, n)?;
                    same_still(n)?;
                    still()?;
                    (x, y, format!("{} \"{}\"", n.role, n.name))
                };
                click_more(x, y, right);
                return Ok(format!("{how} {what}"));
            }
            if let Some(t) = step.get("set") {
                let n = &find(t, true)?;
                if n.role == "ListItem" && stem(&w.exe).eq_ignore_ascii_case("explorer") {
                    // Its box would take the name but put the hidden ending after it.
                    let new = crate::files::rename(w.hwnd, &w.title, &n.name, &as_text(&step["value"]))?;
                    return Ok(format!("renamed \"{}\" to \"{new}\"", n.name));
                }
                if let Some(done) = set_value(uia, &w, n, &step["value"], &mut confirmed_box) {
                    if let Some(on) = confirmed_box {
                        boxes.insert(n.id, (n.clone(), if on { "on" } else { "off" }));
                    }
                    labels.push((n.role.to_string(), n.name.clone()));
                    return done;
                }
                let value = lines(&as_text(&step["value"]));
                let value = value.as_str();
                // A box with a list that also takes other text is typed into, as a person would. The File name box of a
                // Save dialog shows a text put there any other way, and saves under the old name in the old folder.
                let inner = (n.role == "ComboBox").then(|| uia.a.CreatePropertyCondition(UIA_ControlTypePropertyId, &windows::Win32::System::Variant::VARIANT::from(UIA_EditControlTypeId.0)).ok()
                    .and_then(|edits| n.el.FindFirst(TreeScope_Descendants, &edits).ok())).flatten()
                    .or_else(|| (n.role == "Edit" && in_combo(&n.el)).then(|| n.el.clone()));
                if let Some(e) = inner.filter(|e| !background || in_combo(e)) {
                    let holds = || pattern::<IUIAutomationValuePattern>(&e, UIA_ValuePatternId).and_then(|p| p.CurrentValue().ok()).map(|b| b.to_string());
                    if !background { still()?; e.SetFocus().map_err(|x| format!("couldn't reach {} \"{}\": {x}", n.role, n.name))?; std::thread::sleep(Duration::from_millis(40)); }
                    // All of it at once. Key by key, the list of suggestions took the first letters and then the press on Save.
                    if in_combo(&e) && enter_text(&e, value) {
                        let end = Instant::now() + Duration::from_millis(400);
                        while Instant::now() < end { if holds().as_deref() == Some(value) { return Ok(format!("typed into {} \"{}\"", n.role, n.name)); } std::thread::sleep(Duration::from_millis(20)); }
                    }
                    if background {
                        return Err(format!("{} \"{}\" has to be typed into, which needs the window in front", n.role, n.name));
                    }
                    still()?;
                    press(&[VK_CONTROL, VIRTUAL_KEY('A' as u16)]);
                    if value.is_empty() { press(&[VK_DELETE]); } else { type_text(value, &place)?; }
                    let end = Instant::now() + Duration::from_millis(800);
                    while holds().is_some_and(|now| now != value) {
                        if Instant::now() > end { return Err(format!("{} \"{}\" now says \"{}\"", n.role, n.name, clean(&holds().unwrap_or_default(), 80))); }
                        std::thread::sleep(Duration::from_millis(30));
                    }
                    return Ok(format!("typed into {} \"{}\"", n.role, n.name));
                }
                // Behind another window a web page's drop-down can show the words while the page hears nothing.
                if background && n.role == "ComboBox" && browser(&w.exe) { return Err(format!("{} \"{}\" can't be set without {IN_FRONT}", n.role, n.name)); }
                // A document loses its line breaks when it is given a text whole, so several lines are typed.
                let by_hand = !background && n.role == "Document" && value.contains('\n');
                if let Some(p) = pattern::<IUIAutomationValuePattern>(&n.el, UIA_ValuePatternId).filter(|_| !by_hand) {
                    p.SetValue(&BSTR::from(value)).map_err(|e| format!("couldn't set {} \"{}\": {e}", n.role, n.name))?;
                    // Some boxes on web pages say yes and stay as they were. Those are typed into.
                    let end = Instant::now() + Duration::from_millis(400);
                    let mut holds = p.CurrentValue().unwrap_or_default().to_string();
                    while !same_text(&holds, value) && Instant::now() < end {
                        std::thread::sleep(Duration::from_millis(20));
                        holds = p.CurrentValue().unwrap_or_default().to_string();
                    }
                    if same_text(&holds, value) { return Ok(format!("set {} \"{}\"", n.role, n.name)); }
                    if !matches!(n.role, "Edit" | "Document" | "Spinner") { return Err(format!("{} \"{}\" still says \"{}\"", n.role, n.name, clean(&holds, 80))); }
                }
                if background {
                    return Err(format!("{} \"{}\" can't be set without the window in front", n.role, n.name));
                }
                if matches!(n.role, "Text" | "Button" | "Image" | "Hyperlink" | "CheckBox" | "RadioButton" | "MenuItem" | "TabItem" | "StatusBar" | "ProgressBar") {
                    return Err(format!("{} \"{}\" is no text box. Nothing was typed", n.role, n.name));
                }
                still()?;
                let _ = n.el.SetFocus();
                if !has_keys(uia, n) { return Err(format!("{} \"{}\" did not take the keyboard. Nothing was typed", n.role, n.name)); }
                still()?;
                to_page(uia);
                select_all();
                if value.is_empty() { press(&[VK_DELETE]); } else if !type_text(value, &place)? { *unproved.borrow_mut() = Some(body(value)); }
                if let Some(p) = pattern::<IUIAutomationValuePattern>(&n.el, UIA_ValuePatternId) {
                    // What it says once it has stopped changing. It may write a number or a date in its own way, but not leave some out.
                    let says = || body(&p.CurrentValue().unwrap_or_default().to_string());
                    let (all, end) = (body(value), Instant::now() + Duration::from_millis(400));
                    while says() != all && Instant::now() < end { pause(20)?; }
                    let now = says();
                    if crate::outcome::cut_short(&all, "", &now) { return Err(format!("{} \"{}\" now says \"{}\"", n.role, n.name, clean(&now, 80))); }
                }
                return Ok(format!("replaced the text of {} \"{}\"", n.role, n.name));
            }
            if let Some(t) = step.get("type").and_then(|v| v.as_str()).map(lines) {
                let t = t.as_str();
                if background {
                    return Err("Use set with a control ID in the background".into());
                }
                // In a question box a letter presses the button it belongs to.
                if class_of(GetForegroundWindow()) == "#32770" && focused().is_some_and(|f| f.1 == "button") {
                    return Err(format!("a question came up first (\"{}\"). Nothing was typed. Read it before going on", describe(GetForegroundWindow()).title));
                }
                still()?;
                if let Some((k, was)) = opener.take() {
                    // It can take a moment to open. Until then the words would go into what is open now.
                    let end = Instant::now() + Duration::from_millis(1500);
                    while uia.focus().is_some_and(|n| runtime_id(&n.el) == was && !matches!(n.role, "ComboBox") && (n.role != "Edit" || one_line(&n.el) != Some(true))) {
                        if Instant::now() > end { return Err(format!("pressed {k}, but the keyboard is still where it was. Nothing was typed. Look before going on")); }
                        pause(15)?;
                    }
                } else {
                    unmoved(uia, &keyboard.borrow())?;
                    if clicked && !steps[..i].iter().any(|s| ["click", "double_click", "set", "select", "key"].iter().any(|k| s.get(*k).is_some())) {
                        return Err("the person clicked in this window after they asked, so the keyboard may be where they write themselves. Nothing was typed. Look at the window, then click or set the right box first".into());
                    }
                }
                to_page(uia);
                if t.contains('\n') && uia.a.GetFocusedElement().is_ok_and(|e| one_line(&e) == Some(true)) {
                    return Err("this box takes one line, and a line break would send what is in it. Nothing was typed. Type one line, and press enter as a step of its own".into());
                }
                sure.set(type_text(t, &place)?);
                return Ok(format!("typed {} characters", t.chars().count()));
            }
            if let Some(k) = step.get("key").and_then(|v| v.as_str()) {
                if background {
                    return Err("keys need the window in front".into());
                }
                let keys = parse_keys(k)?;
                still()?;
                unmoved(uia, &keyboard.borrow())?;
                // Enter was judged by what had the keyboard when the model looked. Something else can have it by now.
                let listed = keys.last() == Some(&VK_DELETE) && uia.focus().is_some_and(|n| matches!(n.role, "ListItem" | "TreeItem" | "DataItem"));
                if (listed || keys.last().is_some_and(|k| *k == VK_RETURN || *k == VK_SPACE)) && args["_agreed"].as_bool() != Some(true) {
                    let mut now = before.lines().filter(|l| !l.starts_with("# focus:")).collect::<Vec<_>>().join("\n");
                    let on = uia.focus();
                    if let Some(n) = &on { now.push_str(&format!("\n# focus: e0 {} \"{}\"", n.role, n.name)); }
                    let mut seen = crate::safety::Seen::default();
                    seen.notice(&now);
                    if let Some(what) = crate::safety::consequence(app, std::slice::from_ref(step), &seen, &HashMap::new(), "") {
                        return Err(format!("the keyboard is on {} by now, and {k} there needs the person's say-so ({what}). Nothing was pressed. Read the window, then press it as a step of its own", on.map_or("something else".into(), |n| format!("{} \"{}\"", n.role, n.name))));
                    }
                }
                if opens(&keys) { *opener.borrow_mut() = uia.focus().map(|n| (k.to_string(), runtime_id(&n.el))); }
                if keys == [VK_CONTROL, VIRTUAL_KEY('N' as u16)] || keys == [VK_CONTROL, VIRTUAL_KEY('T' as u16)] { return begin_new(uia, &keys, k); }
                if keys == [VK_CONTROL, VIRTUAL_KEY('A' as u16)] { select_all(); } else { press(&keys); }
                return Ok(format!("pressed {k}"));
            }
            for (name, pid, verb) in [("select", UIA_SelectionItemPatternId, "selected"), ("toggle", UIA_TogglePatternId, "toggled"), ("expand", UIA_ExpandCollapsePatternId, "opened")] {
                if let Some(t) = step.get(name) {
                    let n = &find(t, false)?;
                    same_still(n)?;
                    let ok = match name {
                        "select" => pattern::<IUIAutomationSelectionItemPattern>(&n.el, pid).map(|p| p.Select().is_ok()),
                        "toggle" => pattern::<IUIAutomationTogglePattern>(&n.el, pid).map(|p| p.Toggle().is_ok()),
                        _ => pattern::<IUIAutomationExpandCollapsePattern>(&n.el, pid).map(|p| p.Expand().is_ok()),
                    };
                    if ok == Some(true) {
                        labels.push((n.role.to_string(), n.name.clone()));
                        return Ok(format!("{verb} {} \"{}\"", n.role, n.name));
                    }
                    return press_node(uia, n, background);
                }
            }
            if let Some(t) = step.get("scroll") {
                let n = &find(t, false)?;
                if let Some(dy) = step.get("dy").and_then(|v| v.as_f64()) {
                    if background {
                        return Err("scrolling by distance needs the window in front".into());
                    }
                    let (x, y) = center(n.el.CurrentBoundingRectangle().unwrap_or(n.rect));
                    still()?;
                    wheel_at(x, y, dy as i32);
                    return Ok(format!("scrolled {} by {dy}", n.role));
                }
                if let Some(p) = pattern::<IUIAutomationScrollItemPattern>(&n.el, UIA_ScrollItemPatternId) {
                    let _ = p.ScrollIntoView();
                    return Ok(format!("scrolled \"{}\" into view", n.name));
                }
                return Err(format!("{} \"{}\" can't be scrolled into view", n.role, n.name));
            }
            if let Some(m) = step.get("menu").and_then(|v| v.as_str()) {
                return menu_path(uia, &w, m, labels, &still);
            }
            if let Some(ms) = step.get("wait").and_then(|v| v.as_f64()) {
                pause(ms.clamp(0.0, 5000.0) as u64)?;
                return Ok(format!("waited {} ms", ms as u64));
            }
            // A window that one of these steps has just brought is the one meant.
            let newest = || { let f = root(GetForegroundWindow()); if f != place.root && pid_of(f) == w.pid && !place.old.contains(&(f.0 as isize)) && i > 0 { f } else { w.hwnd } };
            if let Some(side) = step.get("place").and_then(|v| v.as_str()) {
                return arrange(newest(), side).map(|s| format!("put the window on the screen: {s}"));
            }
            if let Some(Value::Array(p)) = step.get("move") {
                let (x, y) = (p.first().and_then(|v| v.as_f64()).unwrap_or(0.0) as i32, p.get(1).and_then(|v| v.as_f64()).unwrap_or(0.0) as i32);
                let _ = SetWindowPos(newest(), None, x, y, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
                return Ok(format!("moved the window to {x},{y}"));
            }
            if let Some(Value::Array(p)) = step.get("size") {
                let (x, y) = (p.first().and_then(|v| v.as_f64()).unwrap_or(0.0) as i32, p.get(1).and_then(|v| v.as_f64()).unwrap_or(0.0) as i32);
                let to = newest();
                let _ = ShowWindow(to, SW_RESTORE);
                let _ = SetWindowPos(to, None, 0, 0, x, y, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
                return Ok(format!("resized the window to {x}×{y}"));
            }
            if let Some(Value::Array(pts)) = step.get("drag") {
                let points: Vec<(i32, i32)> = pts.iter().filter_map(|p| Some((p.get(0)?.as_f64()? as i32, p.get(1)?.as_f64()? as i32))).collect();
                if points.len() != pts.len() { return Err("Malformed stroke".into()); }
                return Ok(if drag(w.hwnd, &points)? { format!("dragged through {} points and the picture changed there", points.len()) } else { BLANK.into() });
            }
            if step.get("focus").is_some() {
                return if bring(w.hwnd) { Ok(format!("brought {} to the front", w.app)) } else { Err("couldn't bring it to the front".into()) };
            }
            if step.get("quit").is_some() {
                let _ = PostMessageW(Some(w.hwnd), WM_CLOSE, WPARAM(0), LPARAM(0));
                return Ok(format!("asked {} to close", w.app));
            }
            Err(format!("unknown step {step}"))
        } };
        let theirs = unsafe { GetForegroundWindow() };
        if !step.as_object().is_some_and(|o| o.contains_key("wait") || o.contains_key("type")) { opener.take(); }
        let stepped = Instant::now();
        let mut r = run(behind);
        // They left the app in the middle of this step: it goes on behind their window, as one that starts now would.
        if !behind && !background && fits_behind(step) && r.as_ref().is_err_and(|e| e.ends_with(IN_FRONT)) && taken() {
            behind = true;
            r = run(true);
        }
        if behind && theirs != unsafe { GetForegroundWindow() } {
            crate::util::log(&format!("the front changed during a step behind: {}", step.as_object().and_then(|o| o.keys().find(|k| *k != "value")).map_or("", |k| k)));
        }
        // What a wait brings is not Flick's doing.
        if !behind && step.get("wait").is_none() { *keyboard.borrow_mut() = uia.focus().map(|n| (unsafe { runtime_id(&n.el) }, crate::hands::clock())); }
        // Nothing was done yet when a step says it needs the front.
        if !background && r.as_ref().is_err_and(|e| e.ends_with(IN_FRONT)) && forward() {
            behind = false;
            r = run(false);
        }
        stayed |= behind && !background;
        if stepped.elapsed() > Duration::from_millis(300) { util::log(&format!("a slow step: {} {} ms", step.as_object().and_then(|o| o.keys().find(|k| *k != "value")).map_or("", |k| k), stepped.elapsed().as_millis())); }
        match r {
            Ok(s) => {
                let blank = s == BLANK;
                did.push(s);
                if blank {
                    break;
                }
            }
            Err(e) => {
                did.push(format!("step {} failed: {e}. The steps after it did not run.", i + 1));
                break;
            }
        }
        only_boxes &= confirmed_box.is_some();
        if confirmed_box.is_some() && !behind && !background && !browser(&w.exe) && place.has(theirs) && here()
            && steps.get(i + 1).is_some_and(|s| s.get("set").is_some() && s["value"].is_boolean()) {
            repay(&owed, &give_back, &place);
            continue;
        }
        // Some apps come to the front by themselves when one of their controls is used. Yours goes straight back there.
        let end = Instant::now() + Duration::from_millis(40);
        loop {
            if behind && !theirs.is_invalid() && theirs != unsafe { GetForegroundWindow() } && !place.has(theirs) && here()
                && !guard.borrow().as_ref().and_then(|g: &Option<crate::hands::Guard>| g.as_ref()).is_some_and(|g| g.went()) { give_back(theirs); }
            if Instant::now() > end { break; }
            std::thread::sleep(Duration::from_millis(5));
        }
        // Steps in front that belong together stay together, so a menu isn't closed between opening it and choosing from it.
        if steps.get(i + 1).is_none_or(fits_behind) { repay(&owed, &give_back, &place); }
    }
    repay(&owed, &give_back, &place);
    let page = browser(&w.exe) && steps.iter().any(|s| s.get("click").is_some() || s.get("key").is_some());
    // What was typed on a page of text is there at once. Anything else can still bring up a list, an error or a window.
    let typed = !page && steps.iter().all(|s| s.get("type").is_some()) && before_view.nodes.iter().any(|n| n.focused && n.role == "Document");
    let early = if typed { settled(uia, &w, "", Duration::from_millis(320), |v| v.text != before, || j.over()).ok() } else {
        std::thread::sleep(Duration::from_millis(if page { 120 } else { 320 }));
        None
    };
    let mut failed = did.last().is_some_and(|d| d.contains("failed") || d.starts_with("Stopped"));
    let target = find(&format!("{}", w.pid)).unwrap_or(w.clone());
    let look = |v: Option<View>| {
        let began = Instant::now();
        let v = v.map_or_else(|| uia.read(&target, "", 450, || j.over()), Ok);
        let took = began.elapsed();
        v.map(|v| if page { loaded(uia, &target, "", v, took) } else { v })
    };
    let mut after = look(early.filter(|v| v.window.hwnd == target.hwnd));
    let mut lost = false;
    // A box can take only the start of what is typed into it. One that is only slow has it a moment later.
    if let Some(all) = Some(&steps).filter(|_| !failed && !j.over()).and_then(|s| typed_last(s)).or_else(|| unproved.take().filter(|_| !failed)) {
        if after.as_ref().is_ok_and(|v| took_part(&all, &before_view, v).is_some()) {
            std::thread::sleep(Duration::from_millis(400));
            after = look(None);
            if let Some(holds) = after.as_ref().ok().and_then(|v| took_part(&all, &before_view, v)) {
                failed = true;
                did.push(format!("the typing failed in part: the box took only \"{}\"", clean(&holds, 80)));
            }
        }
        lost = !failed && !sure.get() && after.as_ref().is_ok_and(|v| !landed(&all, &before_view, v));
    }
    // A later setting or the app itself can undo an earlier one. Reuse the settled view.
    if !failed && only_boxes && !boxes.is_empty() {
        let form = after.as_ref().ok().filter(|v| v.window.hwnd == w.hwnd);
        for (id, (set, state)) in boxes {
            let holds = |n: &Node| n.role == "CheckBox" && n.name == set.name && n.flags.contains(&state);
            // A long form is read only so far. A box past that point is asked itself.
            let confirmed = form.is_some_and(|v| match v.nodes.iter().find(|n| n.id == id) {
                Some(n) => holds(n),
                None => !v.watchable && uia.again(&set).as_ref().is_some_and(|n| sized(n.rect) && holds(n)),
            });
            let name = &set.name;
            if !confirmed {
                failed = true;
                did.push(format!("final check failed: couldn't confirm CheckBox \"{name}\" is {state}. Read the form before continuing. Do not repeat completed steps."));
                break;
            }
        }
    }
    // What changed, measured here rather than claimed by anyone.
    let mut out = format!("did: {}\n", did.join("; "));
    if stayed {
        out.push_str("The person is using the PC, so this was done behind their windows. Go on with named controls in this app.\n");
    }
    if let Some(n) = args.get("_note").and_then(|v| v.as_str()) {
        out.push_str(n);
        out.push('\n');
    }
    if lost { out.push_str("# change: the typed text cannot be seen in the window. Look again before you go on. It is not done until the text is there.\n"); }
    let after_windows = window_list(w.pid);
    let quiet = !crate::hands::since() || !crate::hands::acted();
    for (h, t) in &after_windows {
        if !before_windows.iter().any(|(b, _)| b == h) {
            // Only a click or a key of theirs could have opened it, not a hand that moves the mouse.
            if quiet || place.has(HWND(*h as _)) { AIM.with(|a| a.borrow_mut().own.push(*h)); }
            out.push_str(&format!("# change: a new window opened: \"{}\"\n", clean(t, 80)));
        }
    }
    for (h, t) in &before_windows {
        if !after_windows.iter().any(|(a, _)| a == h) {
            out.push_str(&format!("# change: window \"{}\" closed\n", clean(t, 80)));
        }
    }
    let mut whole = String::new();
    match after {
        Ok(v) => {
            whole = v.text.clone();
            let diff = crate::outcome::new_lines(&before, &v.text);
            let gone = crate::outcome::new_lines(&v.text, &before);
            let mut shown = 0;
            for l in diff.iter().filter(|l| !l.starts_with("# other windows")) {
                if shown < 60 {
                    out.push_str(&format!("+ {l}\n"));
                }
                shown += 1;
            }
            for l in gone.iter().filter(|l| !l.starts_with("# other windows")) {
                if shown < 90 {
                    out.push_str(&format!("- {l}\n"));
                }
                shown += 1;
            }
            if shown == 0 {
                out.push_str("No visible change in the window.\n");
            }
            if let Some(f) = v.text.lines().find(|l| l.starts_with("# focus:")) {
                out.push_str(f);
                out.push('\n');
            }
            views.insert(target.hwnd.0 as isize, v);
        }
        // One that has closed was named above.
        Err(_) if !after_windows.iter().any(|(h, _)| *h == target.hwnd.0 as isize) && !before_windows.is_empty() => {}
        Err(_) => out.push_str("# change: the window can no longer be read\n"),
    }
    // The whole window goes to the safety check and no further: the reply only has what changed.
    Ok(json!({"success": !failed, "contentItems": [{"type": "inputText", "text": out}], "_view": whole}))
}

/// The control a note is about, and its window. No two share an id. A name is looked for in the app that was named first.
fn noted<'a>(views: &'a HashMap<isize, View>, app: &str, on: &Value) -> Option<(HWND, &'a Node)> {
    let own = find(app).and_then(|w| views.get(&(w.hwnd.0 as isize)));
    own.into_iter().chain(views.values()).find_map(|v| element(v, on, false).map(|e| (v.window.hwnd, e)))
}

/// Finds what each note is about. The drawing is the app's own work.
fn mark(views: &HashMap<isize, View>, app: &str, args: &Value, background: bool) -> Result<Value, String> {
    if !crate::marks::ON.load(std::sync::atomic::Ordering::Relaxed) { return Err("The user has notes on the screen switched off. Say it in words.".into()); }
    let mut out = vec![];
    let (mut drew, mut missed) = (0u32, vec![]);
    for n in args["notes"].as_array().into_iter().flatten() {
        let text = n["text"].clone();
        // With a place it is a new note, whatever number came along.
        if n["note"].is_u64() && !n["on"].is_string() && !n["box"].is_array() {
            if n["note"].as_u64() > Some(crate::marks::HIGHEST.load(Ordering::Relaxed) as u64) { missed.push(format!("there is no note {} on the screen", n["note"])); continue; }
            out.push(json!({"note": n["note"], "text": text}));
            continue;
        }
        let (at, window) = if n["on"].is_string() {
            let found = noted(views, app, &n["on"]);
            let Some((h, e)) = found else { missed.push(format!("{} was not in the last read of {app}", n["on"])); continue };
            if !background && unsafe { GetAncestor(GetForegroundWindow(), GA_ROOTOWNER) } != h { bring(h); }
            let r = unsafe { e.el.CurrentBoundingRectangle() }.unwrap_or(e.rect);
            let mut w = RECT::default();
            let _ = unsafe { GetWindowRect(h, &mut w) };
            // Only the part that shows.
            let (l, t, r, b) = (r.left.max(w.left), r.top.max(w.top), r.right.min(w.right), r.bottom.min(w.bottom));
            if r - l < 3 || b - t < 3 { missed.push(format!("{} \"{}\" is not on screen, so scroll it into view first", e.role, e.name)); continue }
            ([l, t, r - l, b - t], h.0 as isize)
        } else {
            let Ok(at) = serde_json::from_value::<[i32; 4]>(n["box"].clone()) else { continue };
            (at, 0)
        };
        drew += 1;
        out.push(json!({"at": at, "text": text, "window": window}));
    }
    crate::marks::HIGHEST.fetch_max(drew, Ordering::Relaxed);
    let more = out.len() - drew as usize;
    if out.is_empty() { return Err(format!("Nothing was drawn: {}.", missed.join("; "))); }
    let mut said = vec![];
    if drew > 0 { said.push(format!("Drew {drew} numbered note{} in the order given.", if drew == 1 { "" } else { "s" })); }
    if more > 0 { said.push(format!("Added detail to {more}.")); }
    if !missed.is_empty() { said.push(format!("Left out: {}.", missed.join("; "))); }
    Ok(json!({"success": true, "_marks": out, "contentItems": [{"type": "inputText", "text": said.join(" ")}]}))
}

/// Shows the one step that is theirs to do, waits until they have done it, and tells what is there now.
/// Done is: they clicked it, or changed what the field holds and let go of the keys, or it is gone because they got there another way.
fn guide(uia: &Uia, views: &mut HashMap<isize, View>, app: &str, j: &Job) -> Result<Value, String> {
    // For someone at work elsewhere the note waits behind their window, until they go there.
    let behind = j.background || j.moved.load(Ordering::Acquire);
    let front = if behind { None } else { Some(borrow(j, app)?) };
    let shown = mark(views, app, &j.args, behind);
    if let Some(mut f) = front { let busy = f.busy; f.back(busy); }
    let shown = shown?;
    let step = &shown["_marks"][0];
    let Ok(at) = serde_json::from_value::<[i32; 4]>(step["at"].clone()) else { return Err("Nothing was drawn.".into()) };
    let window = HWND(step["window"].as_i64().unwrap_or(0) as isize as _);
    let target = j.args["on"].as_str().and_then(|_| noted(views, app, &j.args["on"])).map(|(_, n)| (n.el.clone(), matches!(n.role, "Edit" | "Document" | "ComboBox" | "Spinner")));
    let holds = |el: &IUIAutomationElement| unsafe { pattern::<IUIAutomationValuePattern>(el, UIA_ValuePatternId).and_then(|p| p.CurrentValue().ok()).map(|b| b.to_string()) };
    let (field, before) = match &target { Some((el, true)) => (true, holds(el)), _ => (false, None) };
    let _ = j.done.send(Input::Mark(crate::agent::Mark::Step(at, step["text"].as_str().unwrap_or("").into(), window.0 as isize)));
    let clear = || { let _ = j.done.send(Input::Mark(crate::agent::Mark::Clear)); };
    let mut area = RECT { left: at[0], top: at[1], right: at[0] + at[2], bottom: at[1] + at[3] };
    let end = Instant::now() + Duration::from_secs(15 * 60);
    // Held now, or pressed and let go since the last look, as a tap on a touchpad is.
    let button = || { let b = unsafe { GetAsyncKeyState(VK_LBUTTON.0 as i32) }; (b < 0, b & 1 != 0) };
    let (mut down, _) = button();
    // The click has to land in the window the step is in, not in one that lies over it. What was there just before it
    // counts, as the click itself may open or close something.
    let home = if window.is_invalid() { crate::marks::seen_at(((area.left + area.right) / 2) as f32, ((area.top + area.bottom) / 2) as f32) } else { Some(unsafe { GetAncestor(window, GA_ROOTOWNER) }) };
    let mut open = false;
    let ticked = |el: &IUIAutomationElement| unsafe { pattern::<IUIAutomationTogglePattern>(el, UIA_TogglePatternId).and_then(|p| p.CurrentToggleState().ok()) };
    let was = target.as_ref().and_then(|(el, _)| ticked(el));
    let (mut gone, mut tick) = (0, 0u32);
    let how = loop {
        std::thread::sleep(Duration::from_millis(20));
        tick += 1;
        if j.over() { clear(); return Err("Stopped by the user. Do nothing more.".into()); }
        if j.added.swap(false, Ordering::AcqRel) { clear(); return Ok(ok("They have not clicked it, but said something. Read it: “next” or “done” means go on from what is there now, anything else may change the plan.".into())); }
        if Instant::now() > end { clear(); return Err("They have not done it in fifteen minutes. Stop here and say they can ask again.".into()); }
        let (now, tapped) = button();
        if !field {
            let mut p = POINT::default();
            unsafe { let _ = GetCursorPos(&mut p); }
            let room = 6;
            let inside = p.x >= area.left - room && p.x < area.right + room && p.y >= area.top - room && p.y < area.bottom + room;
            let shows = inside && !down && crate::marks::seen_at(p.x as f32, p.y as f32) == home;
            if (tapped || now) && !down && inside && (open || shows) { break "They clicked it."; }
            open = shows;
        }
        down = now;
        if tick % 20 != 0 { continue; }
        if let Some((el, _)) = &target {
            match unsafe { el.CurrentBoundingRectangle() } {
                Ok(r) if r.right > r.left => { area = r; gone = 0; }
                // A window being drawn anew can lose its controls for a moment.
                _ => { gone += 1; if gone > 3 { break "What it pointed at is gone, so they got there another way."; } }
            }
            // By the keyboard, or on its label.
            if was.is_some() && ticked(el).is_some_and(|now| Some(now) != was) { break "They switched it."; }
            if field && !crate::hands::busy() && holds(el).is_some_and(|v| !v.is_empty() && Some(&v) != before.as_ref()) { break "They filled it in."; }
        }
        if !window.is_invalid() && !unsafe { IsWindow(Some(window)) }.as_bool() { break "Its window was closed."; }
    };
    clear();
    // The app needs a moment to show what comes of it.
    std::thread::sleep(Duration::from_millis(450));
    let front = unsafe { GetAncestor(GetForegroundWindow(), GA_ROOTOWNER) };
    let w = if front.is_invalid() || pid_of(front) == std::process::id() { aimed(app) } else { Some(describe(front)) };
    let Some(w) = w else { return Ok(ok(how.into())) };
    let v = uia.read(&w, "", 450, || j.over()).map_err(|e| format!("{how} But {} can't be read now: {e}", w.app))?;
    let said = format!("{how} This is there now:\n{}", v.text);
    views.insert(w.hwnd.0 as isize, v);
    Ok(ok(said))
}

// ------------------------------------------------------------------------------- open

#[derive(Clone)]
struct Launchable {
    name: String,
    id: String,
}

fn start_menu() -> Vec<Launchable> {
    let mut out = vec![];
    unsafe {
        let Ok(folder) = SHGetKnownFolderItem::<IShellItem>(&FOLDERID_AppsFolder, KF_FLAG_DEFAULT, None) else { return out };
        let Ok(items) = folder.BindToHandler::<_, IEnumShellItems>(None, &BHID_EnumItems) else { return out };
        loop {
            let mut got = [None];
            let mut n = 0;
            if items.Next(&mut got, Some(&mut n)).is_err() || n == 0 {
                break;
            }
            let Some(item) = got[0].take() else { break };
            let name = item.GetDisplayName(SIGDN_NORMALDISPLAY).ok().and_then(|p| {
                let s = p.to_string().ok();
                CoTaskMemFree(Some(p.0 as _));
                s
            });
            let id = item.GetDisplayName(SIGDN_PARENTRELATIVEPARSING).ok().and_then(|p| {
                let s = p.to_string().ok();
                CoTaskMemFree(Some(p.0 as _));
                s
            });
            if let (Some(name), Some(id)) = (name, id) {
                out.push(Launchable { name, id });
            }
        }
    }
    out
}

/// The installed app this name means best. The list is kept for a while, as making it takes longer than opening most apps.
/// A name that isn't on it is looked for once more: the app can be new.
fn installed(want: &str) -> Option<Launchable> {
    static KNOWN: std::sync::Mutex<Option<(Instant, Vec<Launchable>)>> = std::sync::Mutex::new(None);
    let lower = want.to_lowercase();
    let pick = |apps: &[Launchable]| {
        let best = |fits: &dyn Fn(&str) -> bool| apps.iter().filter(|a| fits(&a.name.to_lowercase())).min_by_key(|a| a.name.len()).cloned();
        best(&|n| n == lower).or_else(|| best(&|n| n.starts_with(&lower))).or_else(|| best(&|n| n.contains(&lower)))
    };
    let mut known = KNOWN.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(a) = known.as_ref().filter(|k| k.0.elapsed() < Duration::from_secs(300)).and_then(|k| pick(&k.1)) { return Some(a); }
    let all = start_menu();
    let found = pick(&all);
    *known = Some((Instant::now(), all));
    found
}

/// Use the application name, never words from a browser tab or document title.
pub fn speech_apps() -> Vec<String> {
    let mut names: Vec<_> = windows().into_iter().filter(|w| w.app != w.title && !w.exe.is_empty()).map(|w| w.app).collect();
    unsafe {
        if CoInitializeEx(None, COINIT_APARTMENTTHREADED).is_ok() {
            names.extend(start_menu().into_iter().map(|a| a.name));
            CoUninitialize();
        }
    }
    names
}

fn alias(app: &str) -> String {
    match app.trim().to_lowercase().trim_end_matches(".exe") {
        "edge" | "browser" | "msedge" => "Microsoft Edge".into(),
        "explorer" | "files" | "file manager" => "File Explorer".into(),
        "terminal" | "cmd" | "command prompt" => "Terminal".into(),
        "calc" => "Calculator".into(),
        "word" => "Word".into(),
        "excel" => "Excel".into(),
        "outlook" => "Outlook".into(),
        other => other.to_string(),
    }
}

/// ShellExecute wants a single-threaded apartment, so it gets one of its own.
fn shell(target: &str, args: &str) -> bool {
    let (t, a) = (target.to_string(), args.to_string());
    std::thread::spawn(move || unsafe {
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
        let (t, a) = (wide(&t), wide(&a));
        let r = ShellExecuteW(None, windows::core::w!("open"), pcw(&t), if a.len() <= 1 { PCWSTR::null() } else { pcw(&a) }, PCWSTR::null(), SW_SHOWNORMAL);
        CoUninitialize();
        r.0 as isize > 32
    })
    .join()
    .unwrap_or(false)
}

/// Where a window goes on a screen with this much room: a half, a quarter ("top left"), or all of it.
fn part(room: RECT, side: &str) -> Option<RECT> {
    let said = side.to_lowercase();
    let has = |w: &str| said.split(|c: char| !c.is_alphabetic()).any(|x| x == w);
    let (mid_x, mid_y) = ((room.left + room.right) / 2, (room.top + room.bottom) / 2);
    let mut r = room;
    if has("left") { r.right = mid_x; } else if has("right") { r.left = mid_x; }
    if has("top") { r.bottom = mid_y; } else if has("bottom") { r.top = mid_y; }
    (r != room || has("full")).then_some(r)
}
#[test]
fn a_side_is_half_of_the_room_and_a_corner_a_quarter() {
    let room = RECT { left: 0, top: 10, right: 1000, bottom: 810 };
    let at = |s: &str| part(room, s).map(|r| (r.left, r.top, r.right, r.bottom));
    assert_eq!((at("left"), at("right")), (Some((0, 10, 500, 810)), Some((500, 10, 1000, 810))));
    assert_eq!((at("top left"), at("bottom-right")), (Some((0, 10, 500, 410)), Some((500, 410, 1000, 810))));
    assert_eq!((at("full"), at("there"), at("")), (Some((0, 10, 1000, 810)), None, None));
}

/// Puts a window on one side of its screen, or over all of it.
fn arrange(h: HWND, side: &str) -> Result<String, String> {
    if stopped() { return Err(STOPPED.into()); }
    unsafe {
        let mut about = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        if !GetMonitorInfoW(MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST), &mut about).as_bool() { return Err("its screen could not be measured".into()); }
        let to = part(about.rcWork, side).ok_or_else(|| format!("\"{}\" is no place on the screen: use left, right, top, bottom, a corner like \"top left\", or full", clean(side, 40)))?;
        if to == about.rcWork { let _ = ShowWindow(h, SW_MAXIMIZE); return Ok("full".into()); }
        if IsZoomed(h).as_bool() || IsIconic(h).as_bool() { let _ = ShowWindow(h, SW_RESTORE); }
        // Windows counts an edge that cannot be seen. Without this two halves would show a gap.
        let (mut all, mut seen) = (RECT::default(), RECT::default());
        let _ = GetWindowRect(h, &mut all);
        if DwmGetWindowAttribute(h, DWMWA_EXTENDED_FRAME_BOUNDS, &mut seen as *mut RECT as _, std::mem::size_of::<RECT>() as u32).is_err() { seen = all; }
        let (l, t, r, b) = (to.left - (seen.left - all.left), to.top - (seen.top - all.top), to.right + (all.right - seen.right), to.bottom + (all.bottom - seen.bottom));
        SetWindowPos(h, None, l, t, r - l, b - t, SWP_NOZORDER | SWP_NOACTIVATE | SWP_ASYNCWINDOWPOS).map_err(|e| format!("it could not be moved: {}", e.message()))?;
        // An app can keep its own size, but its corner has to be where it was sent.
        let end = Instant::now() + Duration::from_millis(600);
        while !GetWindowRect(h, &mut all).is_ok_and(|_| (all.left - l).abs() <= 2 && (all.top - t).abs() <= 2 || (all.right - r).abs() <= 2 && (all.bottom - b).abs() <= 2) {
            if Instant::now() > end { return Err("it stayed where it was".into()); }
            std::thread::sleep(Duration::from_millis(10));
        }
        Ok(side.trim().to_lowercase())
    }
}

/// Opens an app while the person is still speaking, or finds it if it is open, and puts it on that side. Only for a name that
/// is exactly an app's own. The keyboard stays with someone who is typing. Tells what is there now: "Calculator", or
/// "Calculator (left)" once it really is on the left.
pub fn open_early(app: &str, side: Option<&str>) -> Option<String> {
    let want = alias(app).to_lowercase();
    let open = || windows().into_iter().find(|w| w.app.to_lowercase() == want);
    let there = open();
    let app = if there.is_some() { None } else { Some(installed(&want).filter(|a| a.name.to_lowercase() == want)?) };
    let typing = crate::hands::busy().then(|| (unsafe { GetForegroundWindow() }, crate::hands::keep()));
    let begun = Instant::now();
    if let Some(a) = &app { shell(&format!("shell:AppsFolder\\{}", a.id), ""); }
    let w = there.or_else(|| loop {
        if let Some(w) = open() { break Some(w); }
        if begun.elapsed() > Duration::from_secs(10) { break None; }
        std::thread::sleep(Duration::from_millis(30));
    });
    let said = w.map(|w| {
        bring(w.hwnd);
        match side.map(|s| arrange(w.hwnd, s)) {
            Some(Ok(s)) => format!("{} ({s})", w.app),
            Some(Err(e)) => { util::log(&format!("not put on that side: {e}")); w.app }
            None => w.app,
        }
    });
    if let Some((theirs, _typed)) = typing { surely(theirs); }
    util::log(&format!("opened while they spoke, after {} ms: {}", begun.elapsed().as_millis(), said.is_some()));
    said
}

fn name_of(named: &Option<String>) -> &str { named.as_deref().unwrap_or("") }

fn open(app: &str, path: &str) -> Result<Window, String> {
    let want = alias(app);
    let before: HashMap<isize, String> = windows().into_iter().map(|w| (w.hwnd.0 as isize, w.title)).collect();
    if path.is_empty() {
        if let Some(w) = find(&want).filter(|w| score(w, &want) >= 2) {
            // Already open: switch to it rather than starting a second copy.
            bring(w.hwnd);
            return Ok(w);
        }
    }
    let launched = if !path.is_empty() && (path.starts_with("https://") || path.starts_with("http://")) {
        shell(path, "")
    } else if !path.is_empty() {
        if crate::files::runs(path) {
            return Err(format!("{path} would run, not open, so it was left alone. The person can start it themselves."));
        }
        let file = std::path::Path::new(path);
        if !file.exists() {
            return Err(format!("{path} doesn't exist"));
        }
        if file.is_file() && want == "File Explorer" {
            shell("explorer.exe", &format!("/select,\"{path}\""))
        } else {
            // In the app they named, where Windows offers it for this kind of file, else in the usual one.
            file.is_file() && (crate::files::open_with(path, app) || crate::files::open_with(path, &want)) || shell(path, "")
        }
    } else {
        match installed(&want) {
            Some(a) => shell(&format!("shell:AppsFolder\\{}", a.id), ""),
            None => shell(&format!("{}.exe", app.trim().trim_end_matches(".exe")), ""),
        }
    };
    if !launched {
        return Err(format!("No installed app is called “{app}”."));
    }
    // A document gives its window its name, and a file shown in its folder has the folder's. One that opens as a tab brings no
    // new window.
    let file = std::path::Path::new(path);
    let in_folder = want == "File Explorer" && file.is_file();
    let named = if in_folder { file.parent().and_then(|p| p.file_name()) } else { file.file_stem() }.filter(|_| !path.is_empty() && !path.starts_with("http")).map(|s| s.to_string_lossy().to_lowercase());
    let begun = Instant::now();
    let end = begun + Duration::from_secs(10);
    while Instant::now() < end {
        if stopped() { return Err(STOPPED.into()); }
        std::thread::sleep(Duration::from_millis(30));
        let all = windows();
        // Another app's window can have that word in its name, too. This one is new, has changed its name, or is the app's.
        let fits = |w: &Window| before.get(&(w.hwnd.0 as isize)).is_none_or(|was| *was != w.title) || score(w, &want) >= 2;
        let new = |w: &Window| !before.contains_key(&(w.hwnd.0 as isize));
        // File Explorer shows the file in a new window, or in one that had that folder open and comes forward for it.
        let shows = |w: &Window| if in_folder { score(w, &want) >= 2 && (new(w) || w.title.to_lowercase().contains(name_of(&named)) && (w.hwnd == unsafe { GetForegroundWindow() } || begun.elapsed() > Duration::from_millis(1500))) } else { w.title.to_lowercase().contains(name_of(&named)) && fits(w) };
        if named.is_some() && begun.elapsed() < Duration::from_secs(4) {
            match all.iter().find(|w| shows(w)) {
                Some(w) => { let w = w.clone(); bring(w.hwnd); return Ok(w); }
                None => continue,
            }
        }
        let fresh = all.iter().find(|w| new(w) && (path.is_empty() && score(w, &want) > 0 || !path.is_empty()));
        if let Some(w) = fresh.or_else(|| all.iter().find(|w| score(w, &want) >= 2)) {
            let w = w.clone();
            bring(w.hwnd);
            return Ok(w);
        }
    }
    Err(format!("{app} started, but no window appeared within 10 seconds."))
}

// ------------------------------------------------------------------------------- screenshot

pub fn capture(r: RECT) -> Result<(Vec<u8>, i32, i32), String> {
    unsafe {
        let (w, h) = (r.right - r.left, r.bottom - r.top);
        if w <= 0 || h <= 0 {
            return Err("nothing to capture".into());
        }
        let screen = GetDC(None);
        let mem = CreateCompatibleDC(Some(screen));
        let bmp = CreateCompatibleBitmap(screen, w, h);
        let old = SelectObject(mem, bmp.into());
        let _ = BitBlt(mem, 0, 0, w, h, Some(screen), r.left, r.top, SRCCOPY | CAPTUREBLT);
        let mut info = BITMAPINFO { bmiHeader: BITMAPINFOHEADER { biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32, biWidth: w, biHeight: -h, biPlanes: 1, biBitCount: 32, biCompression: BI_RGB.0, ..Default::default() }, ..Default::default() };
        let mut px = vec![0u8; (w * h * 4) as usize];
        GetDIBits(mem, bmp, 0, h as u32, Some(px.as_mut_ptr() as _), &mut info, DIB_RGB_COLORS);
        SelectObject(mem, old);
        let _ = DeleteObject(bmp.into());
        let _ = DeleteDC(mem);
        ReleaseDC(None, screen);
        for p in px.chunks_mut(4) {
            p[3] = 255;
        }
        Ok((px, w, h))
    }
}

fn shrink(px: &[u8], w: i32, h: i32, max: i32) -> (Vec<u8>, i32, i32, f32) {
    let f = (w.max(h) as f32 / max as f32).max(1.0);
    if f <= 1.0 {
        return (px.to_vec(), w, h, 1.0);
    }
    let (nw, nh) = ((w as f32 / f) as i32, (h as f32 / f) as i32);
    let mut out = vec![0u8; (nw * nh * 4) as usize];
    for y in 0..nh {
        for x in 0..nw {
            let (x0, y0) = ((x as f32 * f) as i32, (y as f32 * f) as i32);
            let x1 = (((x + 1) as f32 * f) as i32).min(w);
            let y1 = (((y + 1) as f32 * f) as i32).min(h).max(y0 + 1);
            let x1 = x1.max(x0 + 1);
            let mut acc = [0u32; 4];
            let mut n = 0;
            for yy in y0..y1 {
                for xx in x0..x1 {
                    let i = ((yy * w + xx) * 4) as usize;
                    for c in 0..4 {
                        acc[c] += px[i + c] as u32;
                    }
                    n += 1;
                }
            }
            let o = ((y * nw + x) * 4) as usize;
            for c in 0..4 {
                out[o + c] = (acc[c] / n.max(1)) as u8;
            }
        }
    }
    (out, nw, nh, f)
}

pub fn png(px: &[u8], w: i32, h: i32) -> Result<Vec<u8>, String> {
    unsafe {
        let f: IWICImagingFactory = CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER).map_err(|e| e.to_string())?;
        let bmp = f.CreateBitmapFromMemory(w as u32, h as u32, &GUID_WICPixelFormat32bppBGRA, (w * 4) as u32, px).map_err(|e| e.to_string())?;
        let stream = CreateStreamOnHGlobal(HGLOBAL::default(), true).map_err(|e| e.to_string())?;
        let enc = f.CreateEncoder(&GUID_ContainerFormatPng, std::ptr::null()).map_err(|e| e.to_string())?;
        enc.Initialize(&stream, WICBitmapEncoderNoCache).map_err(|e| e.to_string())?;
        let mut frame = None;
        enc.CreateNewFrame(&mut frame, std::ptr::null_mut()).map_err(|e| e.to_string())?;
        let frame = frame.ok_or("no frame")?;
        frame.Initialize(None).map_err(|e| e.to_string())?;
        frame.SetSize(w as u32, h as u32).map_err(|e| e.to_string())?;
        let mut fmt = GUID_WICPixelFormat32bppBGRA;
        frame.SetPixelFormat(&mut fmt).map_err(|e| e.to_string())?;
        frame.WriteSource(&bmp, std::ptr::null()).map_err(|e| e.to_string())?;
        frame.Commit().map_err(|e| e.to_string())?;
        enc.Commit().map_err(|e| e.to_string())?;
        let mut stat = STATSTG::default();
        stream.Stat(&mut stat, STATFLAG_NONAME).map_err(|e| e.to_string())?;
        let size = stat.cbSize as usize;
        stream.Seek(0, STREAM_SEEK_SET, None).map_err(|e| e.to_string())?;
        let mut out = vec![0u8; size];
        let mut read = 0u32;
        let _ = stream.Read(out.as_mut_ptr() as _, size as u32, Some(&mut read));
        out.truncate(read as usize);
        Ok(out)
    }
}

/// Greys out any password manager in a picture of the screen, but nothing that lies over it.
fn cover_passwords(px: &mut [u8], area: RECT) {
    let inside = |r: &RECT, x: i32, y: i32| x >= r.left && x < r.right && y >= r.top && y < r.bottom;
    let width = area.right - area.left;
    let mut above: Vec<RECT> = vec![];
    // In the order they lie on the screen, the top one first.
    let mut next = unsafe { GetTopWindow(None) }.ok();
    while let Some(h) = next {
        next = unsafe { GetWindow(h, GW_HWNDNEXT) }.ok();
        let mut r = RECT::default();
        let seen = unsafe { IsWindowVisible(h).as_bool() && !IsIconic(h).as_bool() && GetWindowRect(h, &mut r).is_ok() } && !cloaked(h);
        if !seen || pid_of(h) == std::process::id() { continue; }
        if crate::hidden::keeps_passwords(&util::pid_image(pid_of(h)).unwrap_or_default()) {
            for y in r.top.max(area.top)..r.bottom.min(area.bottom) {
                for x in r.left.max(area.left)..r.right.min(area.right) {
                    if above.iter().any(|a| inside(a, x, y)) { continue; }
                    let at = (((y - area.top) * width + x - area.left) * 4) as usize;
                    px[at..at + 3].fill(128);
                }
            }
        }
        above.push(r);
    }
}

/// Where a window is drawn, without the unseen edge Windows keeps around it.
unsafe fn frame_of(h: HWND) -> RECT {
    let mut r = RECT::default();
    if DwmGetWindowAttribute(h, DWMWA_EXTENDED_FRAME_BOUNDS, &mut r as *mut RECT as _, std::mem::size_of::<RECT>() as u32).is_err() {
        let _ = GetWindowRect(h, &mut r);
    }
    r
}

fn screenshot(app: &str) -> Result<Value, String> {
    let mut window = Value::Null;
    let r = if app.trim().is_empty() {
        unsafe { RECT { left: GetSystemMetrics(SM_XVIRTUALSCREEN), top: GetSystemMetrics(SM_YVIRTUALSCREEN), right: GetSystemMetrics(SM_XVIRTUALSCREEN) + GetSystemMetrics(SM_CXVIRTUALSCREEN), bottom: GetSystemMetrics(SM_YVIRTUALSCREEN) + GetSystemMetrics(SM_CYVIRTUALSCREEN) } }
    } else {
        let w = aimed(app).ok_or_else(|| format!("No open window matches “{app}”."))?;
        aim(app, &w);
        bring(w.hwnd);
        std::thread::sleep(Duration::from_millis(150));
        let r = unsafe { frame_of(w.hwnd) };
        window = json!([w.hwnd.0 as isize, r.left, r.top, r.right, r.bottom]);
        r
    };
    let (mut px, w, h) = capture(r)?;
    cover_passwords(&mut px, r);
    let (px, nw, nh, f) = shrink(&px, w, h, 1600);
    let data = png(&px, nw, nh)?;
    let text = format!("The image is {nw}×{nh}. Every [x,y] you give from now on is a pixel of this image, counted from its top left. Don't convert it.");
    Ok(json!({"success": true, "_picture": [r.left, r.top, nw, nh, f], "_window": window, "contentItems": [{"type": "inputText", "text": text}, {"type": "inputImage", "imageUrl": format!("data:image/png;base64,{}", util::base64(&data))}]}))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn keys_parse() {
        assert_eq!(parse_keys("ctrl+s").unwrap(), vec![VK_CONTROL, VIRTUAL_KEY('S' as u16)]);
        assert_eq!(parse_keys("cmd+Shift+T").unwrap(), vec![VK_CONTROL, VK_SHIFT, VIRTUAL_KEY('T' as u16)]);
        assert_eq!(parse_keys("enter").unwrap(), vec![VK_RETURN]);
        assert_eq!(parse_keys("alt+f4").unwrap(), vec![VK_MENU, VK_F4]);
        assert!(parse_keys("hyper+q").is_err());
        for plus in ["ctrl++", "ctrl + +", "Ctrl+Plus"] { assert_eq!(parse_keys(plus).unwrap(), vec![VK_CONTROL, VK_OEM_PLUS], "{plus}"); }
        assert_eq!(parse_keys("+").unwrap(), vec![VK_OEM_PLUS]);
        assert_eq!(parse_keys("ctrl+shift++").unwrap(), vec![VK_CONTROL, VK_SHIFT, VK_OEM_PLUS]);
    }
    #[test]
    fn a_stroke_counts_and_stray_pixels_do_not() {
        let blank = vec![255u8; 4 * 400];
        let mut inked = blank.clone();
        inked[..4 * 60].fill(0);
        let mut speck = blank.clone();
        speck[..4 * 5].fill(0);
        assert!(marked(&blank, &inked) && !marked(&blank, &speck) && !marked(&blank, &blank));
    }
}

/// Only an exact, unique Start menu entry or the built-in YouTube destination.
/// Never pass user text as a path, shell command or argument.
pub fn launch_routine(apps: &[String]) -> String {
    let menu = start_menu();
    let mut targets = Vec::new();
    for app in apps {
        if app == "youtube" {
            targets.push("https://www.youtube.com/".to_owned());
            continue;
        }
        let name = alias(app);
        let mut found = menu.iter().filter(|entry| entry.name.eq_ignore_ascii_case(&name));
        let Some(entry) = found.next() else {return format!("Couldn’t find {app} in Start. Nothing launched.")};
        if found.next().is_some() {return format!("Multiple apps match {app}. Nothing launched.")}
        targets.push(format!("shell:AppsFolder\\{}",entry.id));
    }
    for (i,target) in targets.iter().enumerate() {
        if !shell(target,"") {return format!("Windows accepted {i} launches, then stopped at {}.",apps[i])}
    }
    format!("Sent launch requests for {}.",apps.join(", "))
}
