//! The PC controls Codex can call, run by Flick itself: UI Automation to read and press,
//! SendInput for keys, typing and pointer, GDI and WIC for pictures, and the Start menu's
//! app list to open things. The Windows counterpart of the Mac's `engine/main.swift`.
//!
//! Foreground steps check, before each one, that the target window is still in front.
//! If the person has switched to something else, the batch stops and says so.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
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

use crate::agent::{Input, Tools};
use crate::turn;
use crate::util::{self, pcw, wide};

/// UI Automation trees can be much larger than a browser page. Keep enough of a
/// read for long lists while retaining a finite bound for a broken provider.
const VIEW_LIMIT: usize = 900;
/// What a read sends the model unprompted. All of a long page would cost seconds on every turn after it.
// A normal read must include the tail of a 600-row list. 450 made item 540
// unreachable unless the model already knew to ask for a filtered read.
const SHOWN_LIMIT: usize = 700;
fn read_limit(find: &str) -> usize { if find.is_empty() { SHOWN_LIMIT } else { VIEW_LIMIT } }

/// The last window the person was using before Flick came forward.
pub static FRONT: AtomicIsize = AtomicIsize::new(0);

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

fn same_app(a: HWND, target: &Window) -> bool {
    let root = unsafe { GetAncestor(a, GA_ROOTOWNER) };
    root == target.hwnd || pid_of(root) == target.pid || pid_of(a) == target.pid
}

/// Brings a window forward. Windows only lets the foreground app do this, so Flick joins
/// the foreground thread's input queue for the moment it asks.
pub fn bring(h: HWND) -> bool {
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

/// The text box last typed in, where its caret should be, and when that was.
static TYPED: Mutex<Option<(isize, u32, Instant)>> = Mutex::new(None);

/// What is selected in a standard text box; the same place twice when nothing is.
fn selection(h: HWND) -> Option<(u32, u32)> {
    let (mut a, mut b) = (0u32, 0u32);
    let asked = unsafe { SendMessageTimeoutW(h, windows::Win32::UI::Controls::EM_GETSEL, WPARAM(&mut a as *mut u32 as usize), LPARAM(&mut b as *mut u32 as isize), SMTO_ABORTIFHUNG, 300, None) };
    (asked.0 != 0 || b != 0).then_some((a, b))
}

/// An app that is still starting can put the caret back where it was a moment ago, and the next words went into the middle
/// of the last ones. What follows straight after typing starts where the typing ended.
fn steady() {
    let Some((h, end, at)) = TYPED.lock().unwrap_or_else(|e| e.into_inner()).take() else { return };
    let h = HWND(h as _);
    if at.elapsed() < Duration::from_millis(1000) && selection(h).is_some_and(|now| now != (end, end)) {
        util::log("the caret had moved, so it goes back to the end of what was typed");
        unsafe { SendMessageTimeoutW(h, windows::Win32::UI::Controls::EM_SETSEL, WPARAM(end as usize), LPARAM(end as isize), SMTO_ABORTIFHUNG, 300, None) };
    }
}

fn send(inputs: &[INPUT]) {
    steady();
    unsafe {
        SendInput(inputs, std::mem::size_of::<INPUT>() as i32);
    }
}

fn key(vk: VIRTUAL_KEY, up: bool) -> INPUT {
    let extended = matches!(vk, VK_LEFT | VK_RIGHT | VK_UP | VK_DOWN | VK_HOME | VK_END | VK_PRIOR | VK_NEXT | VK_INSERT | VK_DELETE | VK_RMENU | VK_RCONTROL | VK_LWIN | VK_RWIN);
    let mut flags = if up { KEYEVENTF_KEYUP } else { KEYBD_EVENT_FLAGS(0) };
    if extended {
        flags |= KEYEVENTF_EXTENDEDKEY;
    }
    INPUT { r#type: INPUT_KEYBOARD, Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: vk, wScan: 0, dwFlags: flags, time: 0, dwExtraInfo: 0 } } }
}

fn tap(vk: VIRTUAL_KEY) {
    send(&[key(vk, false), key(vk, true)]);
}

/// Returns once the app in front has taken the keys sent so far. A message is answered only when the app comes
/// back for its next one, so a few in a row mean the key before them has been dealt with.
fn taken() {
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

/// Waits until an app that has only just started has gone quiet, for 3 seconds at most. The new Notepad shows its
/// text box before it loads the document, and that load throws away what was typed or puts the caret elsewhere.
fn started(pid: u32) {
    const TICKS: u64 = 10_000; // in a millisecond
    let read = |f: FILETIME| (f.dwHighDateTime as u64) << 32 | f.dwLowDateTime as u64;
    unsafe {
        let Ok(process) = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) else { return };
        // When it started and how much it has worked since, both in FILETIME ticks.
        let times = || {
            let (mut born, mut gone, mut kernel, mut user) = Default::default();
            GetProcessTimes(process, &mut born, &mut gone, &mut kernel, &mut user).ok().map(|_| (read(born), read(kernel) + read(user)))
        };
        let end = Instant::now() + Duration::from_secs(3);
        let (mut calm, mut last) = (0, times());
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

/// Whether this window has a document of the kind the new Notepad uses.
fn has_page(window: HWND) -> bool {
    unsafe extern "system" fn look(h: HWND, found: LPARAM) -> windows::core::BOOL {
        let yes = class_of(h).starts_with("richedit");
        if yes { unsafe { *(found.0 as *mut bool) = true }; }
        (!yes).into()
    }
    let mut found = false;
    let _ = unsafe { EnumChildWindows(Some(window), Some(look), LPARAM(&mut found as *mut bool as isize)) };
    found
}

/// What a XAML window's class is. It looks up which character a key event carries only when it gets to it.
const XAML: &str = "inputsitewindowclass";

/// The standard text box with the keyboard, if that is where the caret is, and the class of what has it.
fn text_box() -> (Option<HWND>, String) {
    // A new tab in Notepad has the keyboard on its frame first and on the page a moment later.
    let end = Instant::now() + Duration::from_millis(1500);
    let (h, class) = loop {
        let Some((h, class)) = focused() else { return (None, String::new()) };
        if class != XAML || Instant::now() > end || !has_page(unsafe { GetForegroundWindow() }) { break (h, class) }
        std::thread::sleep(Duration::from_millis(30));
    };
    util::log(&format!("typing into {class}"));
    ((class == "edit" || class.starts_with("richedit") || class == "scintilla").then_some(h), class)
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

/// Types text into the front window. Windows 11's Notepad looks up which character a key event carries only
/// when it gets to it, and can be seconds behind while it starts, so key events all came out as the last letter.
/// A text box therefore gets each character as a message of its own. Anything else gets paced key events.
/// Stops if the person moves to another app: the rest must not land there.
pub fn type_text(text: &str) -> Result<(), String> {
    let (page, class) = text_box();
    if let Some(to) = page {
        let rich = class.starts_with("richedit");
        let_go(to);
        steady();
        let from = selection(to);
        let text = text.replace("\r\n", "\n");
        for (i, u) in text.encode_utf16().enumerate() {
            if u == b'\n' as u16 && rich {
                // The new Notepad takes no line break as a character, only as the key.
                for (what, l) in [(WM_KEYDOWN, 0x001C_0001isize), (WM_KEYUP, 0xC01C_0001u32 as i32 as isize)] {
                    unsafe { PostMessageW(Some(to), what, WPARAM(VK_RETURN.0 as usize), LPARAM(l)) }.map_err(|e| format!("the text box stopped taking text after {i} characters: {e}"))?;
                }
                continue;
            }
            let c = if u == b'\n' as u16 { b'\r' as u16 } else { u };
            unsafe { PostMessageW(Some(to), WM_CHAR, WPARAM(c as usize), LPARAM(1)) }.map_err(|e| format!("the text box stopped taking text after {i} characters: {e}"))?;
            // A window's queue holds 10,000 messages.
            if i % 500 == 499 {
                std::thread::sleep(Duration::from_millis(60));
            }
        }
        // The new Notepad takes a word at a time, and is behind while it starts. The next step waits until it has them all,
        // or takes no more.
        if let (true, Some((from, _))) = (rich, from) {
            let end = from + text.encode_utf16().count() as u32;
            let (mut last, mut moved) = (None, Instant::now());
            while moved.elapsed() < Duration::from_millis(300) {
                let now = selection(to);
                if now == Some((end, end)) {
                    *TYPED.lock().unwrap_or_else(|e| e.into_inner()) = Some((to.0 as isize, end, Instant::now()));
                    break;
                }
                if now != last { (last, moved) = (now, Instant::now()); }
                std::thread::sleep(Duration::from_millis(4));
            }
        }
        return Ok(());
    }
    let app = pid_of(unsafe { GetForegroundWindow() });
    let caps = let_go(focused().map_or(HWND::default(), |f| f.0));
    let mut done = 0;
    for (i, line) in text.split('\n').enumerate() {
        if i > 0 {
            tap(VK_RETURN);
            taken();
        }
        for u in line.encode_utf16() {
            if pid_of(unsafe { GetForegroundWindow() }) != app {
                return Err(format!("the person switched to another app after {done} characters, so typing stopped there"));
            }
            done += 1;
            if let Some((vk, shift)) = (class == XAML).then(|| plain_key(u, caps)).flatten() {
                if shift { press(&[VK_SHIFT, vk]); } else { tap(vk); }
                taken();
                continue;
            }
            send(&[false, true].map(|up| INPUT {
                r#type: INPUT_KEYBOARD,
                Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: VIRTUAL_KEY(0), wScan: u, dwFlags: KEYEVENTF_UNICODE | if up { KEYEVENTF_KEYUP } else { KEYBD_EVENT_FLAGS(0) }, time: 0, dwExtraInfo: 0 } },
            }));
            taken();
        }
    }
    Ok(())
}

/// "ctrl+shift+s", "enter", "alt+f4", "win+d". On Windows cmd means ctrl.
pub fn parse_keys(combo: &str) -> Result<Vec<VIRTUAL_KEY>, String> {
    let mut out = vec![];
    // "ctrl++" zooms in: the last plus is the key, not another join. Split on plus alone it was only Ctrl.
    let mut combo = combo.trim().to_lowercase();
    if combo == "+" { combo = "plus".into(); } else if let Some(held) = combo.strip_suffix("++") { combo = format!("{held}+plus"); }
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
    // A shortcut is given time to be taken. Typing begins by attaching to the app's keyboard, which forgets what is held,
    // so an A still on its way from Ctrl+A arrived as the letter, and the new words went after the old ones.
    if keys.len() > 1 { std::thread::sleep(Duration::from_millis(80)); }
}

fn mouse_to(x: i32, y: i32) -> INPUT {
    unsafe {
        let (vx, vy) = (GetSystemMetrics(SM_XVIRTUALSCREEN), GetSystemMetrics(SM_YVIRTUALSCREEN));
        let (vw, vh) = (GetSystemMetrics(SM_CXVIRTUALSCREEN).max(1), GetSystemMetrics(SM_CYVIRTUALSCREEN).max(1));
        let nx = ((x - vx) as f64 * 65535.0 / (vw - 1).max(1) as f64).round() as i32;
        let ny = ((y - vy) as f64 * 65535.0 / (vh - 1).max(1) as f64).round() as i32;
        INPUT { r#type: INPUT_MOUSE, Anonymous: INPUT_0 { mi: MOUSEINPUT { dx: nx, dy: ny, mouseData: 0, dwFlags: MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK, time: 0, dwExtraInfo: 0 } } }
    }
}
fn button(flags: MOUSE_EVENT_FLAGS, data: i32) -> INPUT {
    INPUT { r#type: INPUT_MOUSE, Anonymous: INPUT_0 { mi: MOUSEINPUT { dx: 0, dy: 0, mouseData: data as u32, dwFlags: flags, time: 0, dwExtraInfo: 0 } } }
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
}

/// A web page goes on filling after its window is up or a button on it is pressed. Two reads alike say it has finished,
/// which costs a moment here and would cost a whole turn of the model's to find out by looking again.
fn loaded(uia: &Uia, w: &Window, mut v: View, limit: usize) -> View {
    let exe = w.exe.to_lowercase();
    if !["msedge", "chrome", "firefox", "brave", "opera", "vivaldi"].iter().any(|b| exe.contains(b)) { return v; }
    let end = Instant::now() + Duration::from_millis(2600);
    while Instant::now() < end {
        std::thread::sleep(Duration::from_millis(150));
        let Ok(next) = uia.view(w, "", limit) else { break };
        let same = next.text == v.text;
        // Browser chrome alone is stable before the document has arrived. Do
        // not hand that read to a background task as if it were the page.
        let pageish = next.nodes.iter().any(|n| matches!(n.role, "Document" | "CheckBox" | "ComboBox" | "RadioButton"));
        v = next;
        if same && pageish && v.nodes.len() >= 12 { break; }
    }
    v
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
const IN_LINES: &str = "Enter sends in this box, so it can't take several lines this way. Write it as one line.";
fn lines(s: &str) -> String { s.replace('⏎', "\n") }

pub struct Uia {
    pub a: IUIAutomation,
    pub cache: IUIAutomationCacheRequest,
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
    use windows::Win32::System::Ole::{SafeArrayAccessData, SafeArrayDestroy, SafeArrayGetLBound, SafeArrayGetUBound, SafeArrayUnaccessData};
    let Ok(list) = el.GetRuntimeId() else { return vec![] };
    if list.is_null() { return vec![]; }
    let mut out = vec![];
    if let (Ok(from), Ok(to)) = (SafeArrayGetLBound(list, 1), SafeArrayGetUBound(list, 1)) {
        let mut data = std::ptr::null_mut();
        if to >= from && SafeArrayAccessData(list, &mut data).is_ok() {
            out = std::slice::from_raw_parts(data as *const i32, (to - from + 1) as usize).to_vec();
            let _ = SafeArrayUnaccessData(list);
        }
    }
    let _ = SafeArrayDestroy(list);
    out
}

impl Uia {
    pub fn new() -> windows::core::Result<Uia> {
        unsafe {
            let a: IUIAutomation = CoCreateInstance(&CUIAutomation8, None, CLSCTX_INPROC_SERVER)?;
            let cache = a.CreateCacheRequest()?;
            for p in [UIA_NamePropertyId, UIA_ControlTypePropertyId, UIA_BoundingRectanglePropertyId, UIA_IsOffscreenPropertyId, UIA_IsEnabledPropertyId,
                UIA_IsPasswordPropertyId, UIA_HasKeyboardFocusPropertyId, UIA_ValueValuePropertyId, UIA_ToggleToggleStatePropertyId,
                UIA_SelectionItemIsSelectedPropertyId, UIA_ExpandCollapseExpandCollapseStatePropertyId, UIA_IsValuePatternAvailablePropertyId, UIA_IsTogglePatternAvailablePropertyId] {
                cache.AddProperty(p)?;
            }
            cache.SetTreeScope(TreeScope_Element)?;
            Ok(Uia { a, cache, ids: Default::default() })
        }
    }

    pub fn node(&self, el: IUIAutomationElement) -> Option<Node> {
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
                        // “On” says little about a box on a to-do list. A box is ticked or it isn't.
                        let says = if role == "CheckBox" { ["not ticked", "ticked", "partly ticked"] } else { ["off", "on", "partly on"] };
                        flags.push(says[n.clamp(0, 2) as usize]);
                    }
                }
            }
            if let Ok(v) = el.GetCachedPropertyValue(UIA_SelectionItemIsSelectedPropertyId) {
                if bool::try_from(&v).unwrap_or(false) {
                    flags.push("selected");
                } else if role == "RadioButton" {
                    flags.push("not selected");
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

    /// Reads a window. At most `limit` elements, in tree order.
    pub fn view(&self, w: &Window, find: &str, limit: usize) -> windows::core::Result<View> {
        unsafe {
            let root = self.a.ElementFromHandle(w.hwnd)?;
            let cache = self.a.CreateCacheRequest()?;
            for p in [UIA_NamePropertyId, UIA_ControlTypePropertyId, UIA_BoundingRectanglePropertyId, UIA_IsOffscreenPropertyId, UIA_IsEnabledPropertyId,
                UIA_IsPasswordPropertyId, UIA_HasKeyboardFocusPropertyId, UIA_ValueValuePropertyId, UIA_ToggleToggleStatePropertyId,
                UIA_SelectionItemIsSelectedPropertyId, UIA_ExpandCollapseExpandCollapseStatePropertyId, UIA_IsValuePatternAvailablePropertyId, UIA_IsTogglePatternAvailablePropertyId] {
                cache.AddProperty(p)?;
            }
            let all = root.FindAllBuildCache(TreeScope_Descendants, &self.a.ControlViewCondition()?, &cache)?;
            let n = all.Length()?.max(0) as usize;
            let mut nodes: Vec<Node> = vec![];
            let mut ids = self.ids.borrow_mut();
            let mut same: HashMap<(Vec<i32>, &'static str), usize> = HashMap::new();
            for i in 0..n {
                if nodes.len() >= limit {
                    break;
                }
                if let Ok(el) = all.GetElement(i as i32) {
                    if let Some(mut node) = self.node(el) {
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
            let dialog = (GetWindowLongW(w.hwnd, GWL_STYLE) as u32 & WS_POPUP.0) != 0 && (GetWindowLongW(w.hwnd, GWL_EXSTYLE) as u32 & WS_EX_DLGMODALFRAME.0) != 0;
            let mut r = RECT::default();
            let _ = GetWindowRect(w.hwnd, &mut r);
            let mut text = format!("# window \"{}\" ({}{}) at [{},{},{},{}]\n", clean(&w.title, 120), clean(&w.app, 60), if dialog { ", dialog" } else { "" }, r.left, r.top, r.right - r.left, r.bottom - r.top);
            let wanted: Vec<String> = find.to_lowercase().split('|').map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).collect();
            let mut focus_line = None;
            for nd in &nodes {
                let mut line = format!("e{} {} \"{}\"", nd.id, nd.role, nd.name);
                if let Some(v) = &nd.value {
                    line.push_str(&format!(" = \"{v}\""));
                }
                if !nd.flags.is_empty() {
                    line.push_str(&format!(" ({})", nd.flags.join(", ")));
                }
                if nd.focused {
                    focus_line = Some(line.clone());
                }
                if wanted.is_empty() || wanted.iter().any(|w| line.to_lowercase().contains(w)) {
                    text.push_str(&line);
                    text.push('\n');
                }
            }
            if let Some(f) = focus_line {
                text.push_str(&format!("# focus: {f}\n"));
            }
            if nodes.len() >= limit {
                text.push_str(&format!("# showing the first {limit} elements; use find to narrow\n"));
            }
            let others: Vec<String> = windows().into_iter().filter(|o| o.hwnd != w.hwnd).take(12).map(|o| format!("\"{}\" ({})", clean(&o.title, 60), clean(&o.app, 40))).collect();
            if !others.is_empty() {
                text.push_str(&format!("# other windows ALREADY OPEN (switch with open, do not open another copy): {}\n", others.join(", ")));
            }
            Ok(View { window: w.clone(), nodes, text })
        }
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
fn glance(u: &Uia, h: HWND) -> String {
    if h.is_invalid() || pid_of(h) == std::process::id() {
        return String::new();
    }

    let w = describe(unsafe { GetAncestor(h, GA_ROOTOWNER) });
    u.view(&w, "", 150).map(|v| v.text).unwrap_or_default()
}

// ------------------------------------------------------------------------------- tools

struct Job {
    desk: u64,
    epoch: Arc<AtomicU64>,
    mine: u64,
    moved: Arc<AtomicBool>,
    rpc: Value,
    native: String,
    args: Value,
    background: bool,
    done: Sender<Input>,
}

impl Job {
    /// The task it belongs to has ended.
    fn over(&self) -> bool { self.epoch.load(Ordering::Acquire) != self.mine }
}

enum Work {
    /// A new task, and how often the screen had changed hands by then.
    Fresh(u64),
    Glance(isize, Sender<String>),
    Run(Job),
    Point(i32, i32, Sender<Option<(String, String)>>),
}

pub struct Desk {
    pub id: u64,
    /// Goes up when a task ends, so nothing of it that is still waiting can run.
    pub epoch: Arc<AtomicU64>,
    seen: u64,
    moved: Arc<AtomicBool>,
    tx: Sender<Work>,
}

impl Desk {
    pub fn new() -> Desk {
        let (tx, rx) = channel::<Work>();
        util::spawn("desktop", move || worker(rx));
        static LAST: AtomicU64 = AtomicU64::new(0);
        Desk { id: LAST.fetch_add(1, Ordering::Relaxed) + 1, epoch: Arc::default(), seen: 0, tx, moved: Arc::default() }
    }
}

impl Tools for Desk {
    fn prepare(&mut self, window: isize) -> Option<Receiver<String>> {
        self.moved = Arc::default();
        self.seen = turn::now(self.id);
        let _ = self.tx.send(Work::Fresh(self.seen));
        if window == 0 { return None; }
        let (tx, rx) = channel();
        self.tx.send(Work::Glance(window, tx)).ok()?;
        Some(rx)
    }
    fn background(&self) { self.moved.store(true, Ordering::Release); }
    fn run(&self, rpc: Value, native: String, args: Value, background: bool, done: Sender<Input>) {
        if native == "check" {
            // Off to the side: it needs no window, and takes seconds that reading the screen shouldn't wait for.
            let (epoch, mine) = (self.epoch.clone(), self.epoch.load(Ordering::Acquire));
            std::thread::spawn(move || {
                let result = std::panic::catch_unwind(|| crate::mend::check(&args, || epoch.load(Ordering::Acquire) != mine)).unwrap_or_else(|_| fail("The check failed unexpectedly."));
                let _ = done.send(Input::ToolDone { rpc, native, result, labels: vec![] });
            });
            return;
        }
        let _ = self.tx.send(Work::Run(Job { desk: self.id, epoch: self.epoch.clone(), mine: self.epoch.load(Ordering::Acquire), moved: self.moved.clone(), rpc, native, args, background, done }));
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
    let mut seen = 0;
    for w in rx {
        match w {
            Work::Fresh(n) => seen = n,
            Work::Glance(hwnd, tx) => {
                let _ = tx.send(glance(&uia, HWND(hwnd as _)));
            }
            Work::Point(x, y, tx) => {
                let _ = tx.send(uia.point(x, y));
            }
            Work::Run(j) => {
                let mut labels = vec![];
                let r = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| run(&uia, &mut views, &j, &mut seen, &mut labels)));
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

fn run(uia: &Uia, views: &mut HashMap<isize, View>, j: &Job, seen: &mut u64, labels: &mut Vec<(String, String)>) -> Result<Value, String> {
    if j.over() { return Err("Stopped by the user. Do nothing more.".into()); }
    let app = j.args["app"].as_str().unwrap_or("");
    let find_ = j.args["find"].as_str().unwrap_or("");
    let background = j.background || j.moved.load(Ordering::Acquire);
    // Windows gives whatever is set or pressed the focus, which can pull its window in front of what they are doing.
    if let Ok(two) = uia.a.cast::<IUIAutomation2>() { let _ = unsafe { two.SetAutoSetFocus(!background) }; }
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
        // For a guide, which waits while they do the step themselves. It looks and never brings anything forward.
        "for_guide_read" => {
            let w = find(app).ok_or("closed")?;
            let v = uia.view(&w, "", VIEW_LIMIT).map_err(|e| e.to_string())?;
            let text = v.text.clone();
            views.insert(w.hwnd.0 as isize, v);
            Ok(ok(text))
        }
        "for_guide_where" => {
            let e = views.values().find_map(|v| element(v, &j.args["on"], false)).ok_or("gone")?;
            let r = unsafe { e.el.CurrentBoundingRectangle() }.map_err(|e| e.to_string())?;
            if r.right - r.left < 2 || r.bottom - r.top < 2 || unsafe { e.el.CurrentIsOffscreen() }.is_ok_and(|o| o.as_bool()) { return Err("out of sight".into()); }
            Ok(json!({"success": true, "box": [r.left, r.top, r.right - r.left, r.bottom - r.top], "contentItems": []}))
        }
        "mark" => mark(views, app, &j.args, background),
        "apps" => Ok(ok(apps_text())),
        "state" => {
            let w = find(app).ok_or_else(|| format!("No open window matches “{app}”. Use apps to list them, or open to start the app."))?;
            let limit = if j.args["all"].as_bool() == Some(true) { VIEW_LIMIT } else { read_limit(find_) };
            let mut v = uia.view(&w, find_, limit).map_err(|e| format!("Couldn't read {}: {e}", w.app))?;
            if find_.is_empty() { v = loaded(uia, &w, v, limit); }
            let text = v.text.clone();
            views.insert(w.hwnd.0 as isize, v);
            Ok(ok(text))
        }
        "screenshot" => screenshot(app),
        "open" => {
            let w = open(app, j.args["path"].as_str().unwrap_or(""))?;
            std::thread::sleep(Duration::from_millis(250));
            let mut v = uia.view(&w, find_, read_limit(find_)).map_err(|e| format!("Opened {}, but couldn't read it: {e}", w.app))?;
            if find_.is_empty() { v = loaded(uia, &w, v, SHOWN_LIMIT); }
            let text = v.text.clone();
            views.insert(w.hwnd.0 as isize, v);
            Ok(ok(text))
        }
        "act" => act(uia, views, app, &j.args, background, j, labels),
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
fn named<'a>(nodes: &'a [Node], want: &str, setting: bool) -> Option<&'a Node> {
    let rank = |n: &Node| {
        // A page called Print has a button called Print on it, and it is the button that is meant.
        let tier = match n.role {
            r if setting => u8::from(!matches!(r, "Edit" | "ComboBox" | "Document" | "CheckBox" | "RadioButton" | "Slider" | "Spinner" | "ListItem")),
            "Button" | "SplitButton" | "MenuItem" | "Hyperlink" | "TabItem" | "CheckBox" | "RadioButton" | "ListItem" | "TreeItem" => 0,
            "Text" => 3,
            "Document" | "Group" | "Pane" | "Window" | "Heading" | "Header" | "Image" | "TitleBar" => 2,
            _ => 1,
        };
        (tier, n.flags.contains(&"disabled"))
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

/// Where a step's target comes from: the read it was written for, and the screen as it is now.
struct Finder<'a> { uia: &'a Uia, window: &'a Window, ids: &'a View, start: &'a View, ran: usize, agreed: bool }

impl Finder<'_> {
    /// Finds what a step names. Once a step has run the screen is read again, for as long as something may be on its
    /// way: "Save" after Ctrl+S is the button in the box that is just opening. What turns up late has to have exactly
    /// that name, because only that name was judged.
    fn find(&self, target: &Value, setting: bool) -> Result<Node, String> {
        let missing = || format!("nothing labelled {target} in {}", self.window.app);
        let name = target.as_str().ok_or_else(missing)?;
        if name.strip_prefix('e').is_some_and(|n| n.parse::<usize>().is_ok()) {
            return element(self.ids, target, setting).or_else(|| element(self.start, target, setting)).cloned().ok_or_else(|| format!("{target} is not on screen any more. Read the window again"));
        }
        let want = name.trim().to_lowercase();
        if self.ran == 0 {
            if let Some(n) = element(self.ids, target, setting) { return Ok(n.clone()); }
            if let Some(n) = named(&self.start.nodes, &want, setting) { return self.late(n, &self.start.text); }
        }
        // A previous step may already have put a native modal in front. Check
        // that window before waiting on the original window's tree.
        if self.ran > 0 {
            if let Some(result) = self.foreground(&want, setting) { return result; }
        }
        // The first Save box after a restart can take a slow PC longer than that. While things keep turning up it is
        // still opening, so it gets more time, up to a limit.
        let mut end = Instant::now() + Duration::from_millis(if self.ran == 0 { 500 } else { 8000 });
        let limit = Instant::now() + Duration::from_secs(15);
        let mut shown = usize::MAX;
        loop {
            // The box that opens is often a window of its own. It is looked at as soon as it is there, and waited for while it fills.
            if self.ran > 0 {
                if let Some(result) = self.foreground(&want, setting) { return result; }
                let front = unsafe { GetForegroundWindow() };
                if front != self.window.hwnd && pid_of(front) == self.window.pid { end = end.max(limit.min(Instant::now() + Duration::from_secs(4))); }
            }
            if let Ok(v) = self.uia.view(self.window, "", VIEW_LIMIT) {
                if self.ran > 0 && shown != usize::MAX && shown != v.nodes.len() {
                    end = end.max(limit.min(Instant::now() + Duration::from_secs(4)));
                }
                shown = v.nodes.len();
                if let Some(n) = named(&v.nodes, &want, setting) {
                    if !n.flags.contains(&"disabled") || Instant::now() > end { return self.late(n, &v.text); }
                }
            }
            if Instant::now() > end { break; }
            std::thread::sleep(Duration::from_millis(80));
        }
        // A key such as Ctrl+S can open a native modal window in the same
        // process. UI Automation exposes that dialog as a separate top-level
        // window, while the original window still owns the app name the model
        // supplied. Search only the foreground window in that same process so
        // a late Save/Yes (or another dialog control) cannot be missed, and do
        // not broaden this to unrelated applications.
        if let Some(result) = self.foreground(&want, setting) { return result; }
        element(self.ids, target, setting).cloned().ok_or_else(missing)
    }

    fn foreground(&self, want: &str, setting: bool) -> Option<Result<Node, String>> {
        let foreground = unsafe { GetForegroundWindow() };
        let foreground_pid = pid_of(foreground);
        if foreground_pid != self.window.pid || foreground == self.window.hwnd { return None; }
        let dialog = windows().into_iter().find(|candidate| candidate.pid == self.window.pid && candidate.hwnd == foreground)?;
        let view = self.uia.view(&dialog, "", VIEW_LIMIT).ok()?;
        named(&view.nodes, want, setting).map(|n| self.late(n, &view.text))
    }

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
unsafe fn spot(n: &Node) -> Result<(i32, i32), String> {
    let front = GetForegroundWindow();
    let owner = n.el.CurrentProcessId().unwrap_or(0) as u32;
    let tray = |h: HWND| { let mut c = [0u16; 24]; let k = GetClassNameW(h, &mut c); String::from_utf16_lossy(&c[..k.max(0) as usize]).ends_with("TrayWnd") };
    let hits = |(x, y): (i32, i32)| {
        let root = GetAncestor(WindowFromPoint(POINT { x, y }), GA_ROOT);
        root == front || !tray(root) && !root.is_invalid() && (pid_of(root) == pid_of(front) || pid_of(root) == owner) || tray(root) && tray(front)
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

/// Presses a control the way it wants to be pressed, falling back to the pointer.
fn press_node(n: &Node, background: bool) -> Result<String, String> {
    unsafe {
        if n.flags.contains(&"disabled") {
            return Err(format!("{} \"{}\" is disabled", n.role, n.name));
        }
        // A menu item can open a native dialog. UI Automation may invoke it
        // without the caller noticing that it took the person's window.
        if background && !background_press_allowed(n.role) {
            return Err(format!("{} \"{}\" can open a dialog, so it needs the window in front", n.role, n.name));
        }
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
        let (x, y) = spot(n)?;
        click_at(x, y);
        Ok(format!("clicked {} \"{}\"", n.role, n.name))
    }
}

fn background_press_allowed(role: &str) -> bool {
    role != "MenuItem"
}

fn as_text(v: &Value) -> String {
    v.as_str().map(str::to_string).unwrap_or_else(|| if v.is_null() { String::new() } else { v.to_string() })
}

/// On, off, or neither.
fn as_switch(v: &Value) -> Option<bool> {
    match as_text(v).trim().to_lowercase().as_str() {
        "true" | "on" | "yes" | "1" | "checked" | "ticked" => Some(true),
        "false" | "off" | "no" | "0" | "unchecked" | "not ticked" => Some(false),
        _ => None,
    }
}

fn value_took(expected: &str, got: &str) -> bool {
    // A box hands its line breaks back as Windows writes them.
    let lines = |t: &str| t.replace("\r\n", "\n").replace('\r', "\n").trim().to_string();
    lines(got) == lines(expected)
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
unsafe fn set_value(uia: &Uia, w: &Window, n: &Node, value: &Value, checked: &mut Vec<(String, bool)>) -> Option<Result<String, String>> {
    let said = |v: &str| Ok(format!("set {} \"{}\" to {}", n.role, n.name, clean(v, 60)));
    if matches!(n.role, "CheckBox" | "RadioButton" | "Button") {
        if let Some(p) = pattern::<IUIAutomationTogglePattern>(&n.el, UIA_TogglePatternId) {
            let Some(on) = as_switch(value) else { return Some(Err(format!("{} \"{}\" takes true or false", n.role, n.name))) };
            let right = |s: ToggleState| (s == ToggleState_On) == on && s != ToggleState_Indeterminate;
            let mut confirmed = || {
                checked.push((clean(&n.name, 100), on));
                Some(said(if on { "on" } else { "off" }))
            };
            // A page can take a moment to say it changed. Pressing again meanwhile would only turn it back, so press again
            // once it has gone somewhere else, as a box with three states does.
            let mut was = p.CurrentToggleState().ok();
            for _ in 0..3 {
                if was.is_some_and(right) { return confirmed(); }
                if let Err(e) = p.Toggle() { return Some(Err(format!("couldn't switch \"{}\": {e}", n.name))); }
                let end = Instant::now() + Duration::from_millis(1500);
                let mut now = was;
                while now == was && Instant::now() < end {
                    std::thread::sleep(Duration::from_millis(40));
                    now = p.CurrentToggleState().ok();
                }
                // A page that built the box anew can't answer for the old one. What it shows now is in the read that follows.
                if now.is_none() { return Some(Ok(format!("pressed {} \"{}\"", n.role, n.name))); }
                if now == was { break; }
                was = now;
            }
            if was.is_some_and(right) { return confirmed(); }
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
        let (lo, hi) = (tell(h, POSITION + 1, 0, 0)? as f64, tell(h, POSITION + 2, 0, 0)? as f64);
        if want < lo || want > hi { return Some(Err(format!("\"{}\" goes from {lo} to {hi}", n.name))); }
        let at = want.round() as i32 as usize;
        tell(h, POSITION + 5, 1, at as isize)?;
        // Its window hears of it as if the knob had been let go there.
        let across = if GetWindowLongW(h, GWL_STYLE) & 2 != 0 { WM_VSCROLL } else { WM_HSCROLL };
        if let Ok(parent) = GetParent(h) { tell(parent, across, 4 | (at & 0xffff) << 16, h.0 as isize); tell(parent, across, 8, h.0 as isize); }
        return Some(said(&tell(h, POSITION, 0, 0)?.to_string()));
    }
    if matches!(n.role, "Slider" | "Spinner") {
        // A web number box with no limits reports a range from 0 to 0. It is a box to put text in, not a slider.
        if let Some(p) = pattern::<IUIAutomationRangeValuePattern>(&n.el, UIA_RangeValuePatternId).filter(|p| p.CurrentMaximum().unwrap_or(f64::MAX) > p.CurrentMinimum().unwrap_or(f64::MIN)) {
            let Ok(want) = as_text(value).trim().trim_end_matches('%').trim().parse::<f64>() else { return Some(Err(format!("{} \"{}\" takes a number", n.role, n.name))) };
            let (lo, hi) = (p.CurrentMinimum().unwrap_or(f64::MIN), p.CurrentMaximum().unwrap_or(f64::MAX));
            if want < lo || want > hi { return Some(Err(format!("\"{}\" goes from {lo} to {hi}", n.name))); }
            return Some(p.SetValue(want).map_err(|e| format!("couldn't set \"{}\": {e}", n.name)).and_then(|_| said(&p.CurrentValue().unwrap_or(want).to_string())));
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
        let count = tell(h, CB_GETCOUNT, 0, 0).unwrap_or(0).clamp(0, 5000) as usize;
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
            return Some(Ok(format!("set ComboBox \"{}\" to {}", n.name, clean(&options[i], 60))));
        }
        if fixed && !options.is_empty() {
            return Some(Err(format!("\"{}\" has no option \"{}\"; options: {}", n.name, clean(title, 60), options.iter().take(40).map(|o| clean(o, 40)).collect::<Vec<_>>().join(", "))));
        }
        return None;
    }
    // Chromium may omit ExpandCollapsePattern while the window is behind
    // another app. Its ValuePattern still dispatches the select's change event
    // and gives us a read-back check, so use that path instead of rejecting a
    // safe named drop-down update outright.
    let Some(list) = pattern::<IUIAutomationExpandCollapsePattern>(&n.el, UIA_ExpandCollapsePatternId) else {
        if let Some(p) = pattern::<IUIAutomationValuePattern>(&n.el, UIA_ValuePatternId) {
            let _ = p.SetValue(&windows::core::BSTR::from(title));
            for _ in 0..8 {
                if p.CurrentValue().is_ok_and(|v| v.to_string().trim().eq_ignore_ascii_case(title.trim())) {
                    return Some(Ok(format!("set ComboBox \"{}\" to {}", n.name, clean(title, 60))));
                }
                std::thread::sleep(Duration::from_millis(60));
            }
        }
        return Some(Err(format!("ComboBox \"{}\" could not be changed", n.name)));
    };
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
                // Browser list items need the invoke action to dispatch the DOM
                // change event. Selection alone can update UI Automation while
                // leaving the page's value unchanged.
                let ok = pattern::<IUIAutomationInvokePattern>(e, UIA_InvokePatternId).is_some_and(|p| p.Invoke().is_ok())
                    || pattern::<IUIAutomationSelectionItemPattern>(e, UIA_SelectionItemPatternId).is_some_and(|p| p.Select().is_ok());
                // A list that is still sliding open doesn't hear the first time, and one left open loses its choice to the next click.
                for _ in 0..8 {
                    let _ = list.Collapse();
                    std::thread::sleep(Duration::from_millis(70));
                    if list.CurrentExpandCollapseState().is_ok_and(|s| s == ExpandCollapseState_Collapsed) { break; }
                }
                let holds = pattern::<IUIAutomationValuePattern>(&n.el, UIA_ValuePatternId).and_then(|p| p.CurrentValue().ok()).map(|v| v.to_string());
                if let Some(now) = holds.filter(|v| ok && v.trim().to_lowercase() != name.trim().to_lowercase()) {
                    return Some(Err(format!("chose \"{}\", but \"{}\" shows \"{}\"", clean(name, 60), n.name, clean(&now, 60))));
                }
                return Some(if ok { Ok(format!("set ComboBox \"{}\" to {}", n.name, clean(name, 60))) } else { Err(format!("couldn't choose \"{}\"", clean(name, 60))) });
            }
            if names.is_empty() { names = all.into_iter().map(|(s, _)| clean(&s, 40)).collect(); }
            if !names.is_empty() { break; }
        }
        if !names.is_empty() || Instant::now() > end { break; }
        std::thread::sleep(Duration::from_millis(80));
    }
    let _ = list.Collapse();
    // A box you can also type into takes other text.
    if let Some(p) = pattern::<IUIAutomationValuePattern>(&n.el, UIA_ValuePatternId).filter(|p| p.CurrentIsReadOnly().is_ok_and(|r| !r.as_bool())) {
        if names.is_empty() { return None; }
        // A browser says this of every list. Only one that keeps the words can really be typed into.
        let _ = p.SetValue(&windows::core::BSTR::from(title));
        for _ in 0..6 {
            if p.CurrentValue().is_ok_and(|v| v.to_string().trim().to_lowercase() == want) { return Some(Ok(format!("set ComboBox \"{}\" to {}", n.name, clean(title, 60)))); }
            std::thread::sleep(Duration::from_millis(60));
        }
    }
    names.truncate(40);
    Some(Err(if names.is_empty() { format!("\"{}\" shows no options to read", n.name) } else { format!("\"{}\" has no option \"{}\"; options: {}", n.name, clean(title, 60), names.join(", ")) }))
}

fn menu_path(uia: &Uia, w: &Window, path: &str, labels: &mut Vec<(String, String)>) -> Result<String, String> {
    let parts: Vec<String> = path.split('>').map(|p| p.trim().to_lowercase()).filter(|p| !p.is_empty()).collect();
    if parts.is_empty() {
        return Err("empty menu path".into());
    }
    for (i, part) in parts.iter().enumerate() {
        let mut found = None;
        // A menu can take a couple of seconds to be readable on a slow PC.
        let end = Instant::now() + Duration::from_millis(4000);
        while found.is_none() && Instant::now() < end {
            // The menu bar lives in the window. Open menus are their own popups.
            let mut places = vec![w.clone()];
            places.extend(windows().into_iter().filter(|o| o.pid == w.pid && o.hwnd != w.hwnd));
            unsafe {
                let mut h = FindWindowExW(None, None, windows::core::w!("#32768"), PCWSTR::null()).unwrap_or_default();
                while !h.is_invalid() {
                    places.push(describe(h));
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
            if found.is_none() {
                std::thread::sleep(Duration::from_millis(120));
            }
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
            press_node(n, false)?;
        }
    }
    Ok(format!("chose {path}"))
}

fn window_list(pid: u32) -> Vec<(isize, String)> {
    windows().into_iter().filter(|w| w.pid == pid).map(|w| (w.hwnd.0 as isize, w.title)).collect()
}

/// What Flick itself wrote last, which it may write over.
static WROTE: Mutex<Vec<String>> = Mutex::new(vec![]);
/// Everything in a document is selected, so whatever comes next replaces it.
static CHOSEN: AtomicBool = AtomicBool::new(false);
fn letters(s: &str) -> String { s.chars().filter(|c| !c.is_whitespace()).collect() }
fn wrote(text: &str) {
    if let Ok(mut w) = WROTE.lock() { w.push(letters(text)); let extra = w.len().saturating_sub(12); w.drain(..extra); }
}

/// Waits until "select all" has really selected all. On a slow PC Notepad gets to it a second or more later, in the middle of
/// whatever is typed next, and half of that is then typed over.
unsafe fn until_chosen(uia: &Uia) {
    let Some(e) = uia.a.GetFocusedElement().ok() else { return };
    if page(&e).is_none_or(|t| t.trim().is_empty()) { return; }
    let Some(p) = pattern::<IUIAutomationTextPattern>(&e, UIA_TextPatternId) else { return };
    let end = Instant::now() + Duration::from_millis(3000);
    while Instant::now() < end {
        let all = p.DocumentRange().ok().and_then(|r| r.GetText(-1).ok()).map(|b| letters(&b.to_string()));
        let picked = p.GetSelection().ok().and_then(|s| s.GetElement(0).ok()).and_then(|r| r.GetText(-1).ok()).map(|b| letters(&b.to_string()));
        if all.is_none() || all == picked { return; }
        std::thread::sleep(Duration::from_millis(30));
    }
}

/// All the text of a document or a box of several lines. None for any other control.
unsafe fn page(e: &IUIAutomationElement) -> Option<String> {
    let many = e.CurrentControlType().is_ok_and(|t| t == UIA_DocumentControlTypeId)
        || e.CurrentNativeWindowHandle().is_ok_and(|h| !h.is_invalid() && GetWindowLongW(h, GWL_STYLE) & 4 != 0 && { let mut c = [0u16; 16]; let n = GetClassNameW(h, &mut c); String::from_utf16_lossy(&c[..n.max(0) as usize]).eq_ignore_ascii_case("edit") });
    if !many || e.CurrentIsKeyboardFocusable().is_ok_and(|b| !b.as_bool()) { return None; }
    pattern::<IUIAutomationTextPattern>(e, UIA_TextPatternId).and_then(|p| p.DocumentRange().ok()).and_then(|r| r.GetText(4000).ok()).map(|b| b.to_string())
        .or_else(|| pattern::<IUIAutomationValuePattern>(e, UIA_ValuePatternId).and_then(|p| p.CurrentValue().ok()).map(|b| b.to_string()))
}

/// Presses the keys for a new document or tab and waits until it is there. Notepad can take a second over it, and what
/// was typed meanwhile went into the note that was already open.
unsafe fn begin_new(uia: &Uia, keys: &[VIRTUAL_KEY], k: &str) -> Result<String, String> {
    let place = || { let w = GetForegroundWindow(); (w.0 as isize, focused().map_or(0, |f| f.0.0 as isize), describe(w).title) };
    let here = || uia.a.GetFocusedElement().ok().and_then(|e| page(&e)).map(|t| !t.trim().is_empty());
    let (was, full) = (place(), here());
    press(keys);
    let begun = Instant::now();
    loop {
        std::thread::sleep(Duration::from_millis(40));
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

/// The words in a document that Flick didn't put there. An app can bring back an old note when it opens.
unsafe fn theirs(e: &IUIAutomationElement) -> Option<String> {
    let text = page(e)?;
    let mut left = letters(&text);
    for w in WROTE.lock().ok()?.iter().rev().filter(|w| !w.is_empty()) { left = left.replace(w.as_str(), ""); }
    (!left.is_empty()).then(|| clean(text.trim(), 60))
}
fn keep(words: &str) -> String {
    format!("This document already has words the person didn't ask to change (\"{words}\"), so nothing was typed over them. For something new press ctrl+n and write there. To add to this one press ctrl+end first.")
}

fn act(uia: &Uia, views: &mut HashMap<isize, View>, app: &str, args: &Value, background: bool, j: &Job, labels: &mut Vec<(String, String)>) -> Result<Value, String> {
    if std::env::var_os("FLICK_TEST_HITS").is_some() { util::log(&crate::kit::kept().mask(&format!("steps {}", args["steps"]))); }
    let w = find(app).ok_or_else(|| format!("No open window matches “{app}”. Use open first."))?;
    let steps = args["steps"].as_array().cloned().unwrap_or_default();
    if steps.is_empty() {
        return Err("No steps given.".into());
    }
    let moved = &j.moved;
    let background = background || moved.load(Ordering::Acquire);
    if background && (app.trim().is_empty() || app.trim().eq_ignore_ascii_case("front")) {
        return Err("Name the original app for background work.".into());
    }
    let needs_front = !background;
    if background && steps.iter().any(|step| {
        step.as_object().is_none_or(|o| o.keys().any(|k| !matches!(k.as_str(),
            "click" | "set" | "value" | "select" | "toggle" | "expand" | "scroll" | "wait")))
            || step["click"].is_array()
    }) {
        return Err("Use named controls or control IDs in the background. No foreground input was sent.".into());
    }
    if needs_front && !bring(w.hwnd) {
        return Err(format!("Couldn't bring {} to the front. Ask the person to click it, then try again.", w.app));
    }
    started(w.pid);
    let before_view = uia.view(&w, "", VIEW_LIMIT).map_err(|e| format!("Couldn't read {}: {e}", w.app))?;
    let before = before_view.text.clone();
    // Ids refer to the last read the model saw, when there was one.
    let last = views.remove(&(w.hwnd.0 as isize));
    let ids = last.as_ref().unwrap_or(&before_view);
    let before_windows = window_list(w.pid);
    let mut did = vec![];
    let mut checked = vec![];
    let rewrites = args["_rewrites"].as_bool() != Some(false);
    for (i, step) in steps.iter().enumerate() {
        if j.over() {
            did.push(format!("Stopped by the user before step {}.", i + 1));
            break;
        }
        if !background && moved.load(Ordering::Acquire) {
            did.push(format!("step {} failed: switched to background. Keep completed steps and continue with named controls in the original app.", i+1));
            break;
        }
        if needs_front && !background {
            let fg = unsafe { GetForegroundWindow() };
            if !same_app(fg, &w) && pid_of(fg) != std::process::id() {
                let note = format!("Stopped before step {}. {} is no longer in front, so the person may be using the PC. Inspect the visible window before continuing. Do not repeat completed steps.", i + 1, w.app);
                did.push(note);
                break;
            }
        }
        let at = Finder { uia, window: &w, ids, start: &before_view, ran: i, agreed: args["_agreed"].as_bool() == Some(true) };
        let chosen = CHOSEN.swap(false, Ordering::AcqRel) && !rewrites;
        let r: Result<String, String> = (|| unsafe {
            if let Some(t) = step.get("click") {
                if let Value::Array(p) = t {
                    let (x, y) = (p.first().and_then(|v| v.as_f64()).unwrap_or(0.0) as i32, p.get(1).and_then(|v| v.as_f64()).unwrap_or(0.0) as i32);
                    if let Some((role, name)) = uia.point(x, y) {
                        labels.push((role, name));
                    }
                    click_at(x, y);
                    return Ok(format!("clicked at {x},{y}"));
                }
                let n = &at.find(t, false)?;
                labels.push((n.role.to_string(), n.name.clone()));
                // Pressing what an open drop-down is already set to takes the choice away again.
                if n.role == "ListItem" && n.flags.contains(&"selected") && at.ids.nodes.iter().any(|c| c.role == "ComboBox" && c.flags.contains(&"expanded")) {
                    return Ok(format!("left {} \"{}\" as it is: it was chosen already", n.role, n.name));
                }
                return press_node(n, background);
            }
            if let Some((t, right)) = step.get("double_click").map(|t| (t, false)).or_else(|| step.get("right_click").map(|t| (t, true))) {
                let how = if right { "right-clicked" } else { "double-clicked" };
                let (x, y, what) = if let Value::Array(p) = t {
                    let (x, y) = (p.first().and_then(|v| v.as_f64()).unwrap_or(0.0) as i32, p.get(1).and_then(|v| v.as_f64()).unwrap_or(0.0) as i32);
                    if let (false, Some(found)) = (right, uia.point(x, y)) { labels.push(found); }
                    (x, y, format!("at {x},{y}"))
                } else {
                    let n = &at.find(t, false)?;
                    if let Some(p) = pattern::<IUIAutomationScrollItemPattern>(&n.el, UIA_ScrollItemPatternId) { let _ = p.ScrollIntoView(); }
                    if !right { labels.push((n.role.to_string(), n.name.clone())); }
                    let (x, y) = spot(n)?;
                    (x, y, format!("{} \"{}\"", n.role, n.name))
                };
                click_more(x, y, right);
                return Ok(format!("{how} {what}"));
            }
            if let Some(t) = step.get("set") {
                let n = &at.find(t, true)?;
                if let Some(words) = if rewrites { None } else { theirs(&n.el) } { return Err(keep(&words)); }
                if n.role == "Document" { wrote(&as_text(&step["value"])); }
                if n.role == "ListItem" && stem(&w.exe).eq_ignore_ascii_case("explorer") {
                    // Its box would take the name but put the hidden ending after it.
                    let new = crate::files::rename(w.hwnd, &w.title, &n.name, &as_text(&step["value"]))?;
                    return Ok(format!("renamed \"{}\" to \"{new}\"", n.name));
                }
                if let Some(done) = set_value(uia, &w, n, &step["value"], &mut checked) {
                    labels.push((n.role.to_string(), n.name.clone()));
                    return done;
                }
                let value = lines(&as_text(&step["value"]));
                let value = value.as_str();
                // Typed there, each line end would send what is before it, and nobody was asked about that.
                let sends = value.contains('\n') && crate::safety::sends_line(n.role, &n.name, &at.start.text);
                // A box with a list that also takes other text is typed into, as a person would. The File name box of a
                // Save dialog shows a text put there any other way, and saves under the old name in the old folder.
                let inner = (n.role == "ComboBox").then(|| uia.a.CreatePropertyCondition(UIA_ControlTypePropertyId, &windows::Win32::System::Variant::VARIANT::from(UIA_EditControlTypeId.0)).ok()
                    .and_then(|edits| n.el.FindFirst(TreeScope_Descendants, &edits).ok())).flatten()
                    .or_else(|| (n.role == "Edit" && in_combo(&n.el)).then(|| n.el.clone()));
                if let Some(e) = inner.filter(|e| !background || in_combo(e)) {
                    let holds = || pattern::<IUIAutomationValuePattern>(&e, UIA_ValuePatternId).and_then(|p| p.CurrentValue().ok()).map(|b| b.to_string());
                    if !background { e.SetFocus().map_err(|x| format!("couldn't reach {} \"{}\": {x}", n.role, n.name))?; std::thread::sleep(Duration::from_millis(40)); }
                    // All of it at once. Key by key, the list of suggestions took the first letters and then the press on Save.
                    if in_combo(&e) && enter_text(&e, value) {
                        let end = Instant::now() + Duration::from_millis(400);
                        while Instant::now() < end { if holds().as_deref() == Some(value) { return Ok(format!("typed into {} \"{}\"", n.role, n.name)); } std::thread::sleep(Duration::from_millis(20)); }
                    }
                    if background {
                        return Err(format!("{} \"{}\" has to be typed into, which needs the window in front", n.role, n.name));
                    }
                    if sends { return Err(IN_LINES.into()); }
                    press(&[VK_CONTROL, VIRTUAL_KEY('A' as u16)]);
                    if value.is_empty() { press(&[VK_DELETE]); } else { type_text(value)?; }
                    let end = Instant::now() + Duration::from_millis(800);
                    while holds().is_some_and(|now| now != value) {
                        if Instant::now() > end { return Err(format!("{} \"{}\" now says \"{}\"", n.role, n.name, clean(&holds().unwrap_or_default(), 80))); }
                        std::thread::sleep(Duration::from_millis(30));
                    }
                    return Ok(format!("typed into {} \"{}\"", n.role, n.name));
                }
                // Notepad drops the line breaks of a text put there whole, so what has several lines is typed.
                let lines = !background && n.role == "Document" && value.contains('\n');
                if let Some(p) = pattern::<IUIAutomationValuePattern>(&n.el, UIA_ValuePatternId).filter(|_| !lines) {
                    p.SetValue(&BSTR::from(value)).map_err(|e| format!("couldn't set {} \"{}\": {e}", n.role, n.name))?;
                    // Chromium exposes number and date inputs as ValuePattern
                    // controls, but accepting SetValue does not mean the page saw
                    // an input event. Read it back before claiming success. Text
                    // edits fall through to the normal typing path when the value
                    // did not take, which is what these controls require.
                    let expected = value.trim();
                    let end = Instant::now() + Duration::from_millis(800);
                    let mut got = p.CurrentValue().ok().map(|v| v.to_string()).unwrap_or_default();
                    while got.trim() != expected && Instant::now() < end {
                        std::thread::sleep(Duration::from_millis(40));
                        got = p.CurrentValue().ok().map(|v| v.to_string()).unwrap_or_default();
                    }
                    if value_took(expected, &got) {
                        return Ok(format!("set {} \"{}\"", n.role, n.name));
                    }
                    if !matches!(n.role, "Edit" | "ComboBox") {
                        return Err(format!("set {} \"{}\", but it still says \"{}\"", n.role, n.name, clean(&got, 80)));
                    }
                }
                if background {
                    if n.role == "ComboBox" {
                        if let Some(p) = pattern::<IUIAutomationValuePattern>(&n.el, UIA_ValuePatternId) {
                            p.SetValue(&BSTR::from(value)).map_err(|e| format!("couldn't set ComboBox \"{}\": {e}", n.name))?;
                            let end = Instant::now() + Duration::from_millis(800);
                            while Instant::now() < end {
                                if p.CurrentValue().is_ok_and(|v| v.to_string().trim().eq_ignore_ascii_case(value.trim())) {
                                    return Ok(format!("set ComboBox \"{}\" to {}", n.name, clean(value, 60)));
                                }
                                std::thread::sleep(Duration::from_millis(40));
                            }
                        }
                    }
                    return Err(format!("{} \"{}\" can't be set in the background", n.role, n.name));
                }
                if sends { return Err(IN_LINES.into()); }
                let _ = n.el.SetFocus();
                press(&[VK_CONTROL, VIRTUAL_KEY('A' as u16)]);
                type_text(value)?;
                if let Some(p) = pattern::<IUIAutomationValuePattern>(&n.el, UIA_ValuePatternId) {
                    let end = Instant::now() + Duration::from_millis(800);
                    let mut got = p.CurrentValue().ok().map(|v| v.to_string()).unwrap_or_default();
                    while !value_took(value, &got) && Instant::now() < end {
                        std::thread::sleep(Duration::from_millis(40));
                        got = p.CurrentValue().ok().map(|v| v.to_string()).unwrap_or_default();
                    }
                    if !value_took(value, &got) {
                        return Err(format!("set {} \"{}\", but it still says \"{}\"", n.role, n.name, clean(&got, 80)));
                    }
                }
                return Ok(format!("replaced the text of {} \"{}\"", n.role, n.name));
            }
            if let Some(t) = step.get("type").and_then(|v| v.as_str()).map(lines) {
                let t = t.as_str();
                if background {
                    return Err("Use set with a control ID in the background".into());
                }
                if chosen {
                    if let Some(words) = uia.a.GetFocusedElement().ok().and_then(|e| theirs(&e)) { press(&[VK_END]); return Err(keep(&words)); }
                }
                wrote(t);
                type_text(t)?;
                return Ok(format!("typed {} characters", t.chars().count()));
            }
            if let Some(k) = step.get("key").and_then(|v| v.as_str()) {
                if background {
                    return Err("keys need the window in front".into());
                }
                let keys = parse_keys(k)?;
                if chosen && (keys == [VK_DELETE] || keys == [VK_BACK] || keys == [VK_CONTROL, VIRTUAL_KEY('X' as u16)] || keys == [VK_CONTROL, VIRTUAL_KEY('V' as u16)]) {
                    if let Some(words) = uia.a.GetFocusedElement().ok().and_then(|e| theirs(&e)) { return Err(keep(&words)); }
                }
                if keys == [VK_CONTROL, VIRTUAL_KEY('N' as u16)] || keys == [VK_CONTROL, VIRTUAL_KEY('T' as u16)] { return begin_new(uia, &keys, k); }
                CHOSEN.store(keys == [VK_CONTROL, VIRTUAL_KEY('A' as u16)], Ordering::Release);
                press(&keys);
                if CHOSEN.load(Ordering::Acquire) { until_chosen(uia); }
                return Ok(format!("pressed {k}"));
            }
            for (name, pid, verb) in [("select", UIA_SelectionItemPatternId, "selected"), ("toggle", UIA_TogglePatternId, "toggled"), ("expand", UIA_ExpandCollapsePatternId, "opened")] {
                if let Some(t) = step.get(name) {
                    let n = &at.find(t, false)?;
                    let ok = match name {
                        "select" => pattern::<IUIAutomationSelectionItemPattern>(&n.el, pid).map(|p| p.Select().is_ok()),
                        "toggle" => pattern::<IUIAutomationTogglePattern>(&n.el, pid).map(|p| p.Toggle().is_ok()),
                        _ => pattern::<IUIAutomationExpandCollapsePattern>(&n.el, pid).map(|p| p.Expand().is_ok()),
                    };
                    if ok == Some(true) {
                        labels.push((n.role.to_string(), n.name.clone()));
                        return Ok(format!("{verb} {} \"{}\"", n.role, n.name));
                    }
                    return press_node(n, background);
                }
            }
            if let Some(t) = step.get("scroll") {
                let n = &at.find(t, false)?;
                if let Some(dy) = step.get("dy").and_then(|v| v.as_f64()) {
                    if background {
                        return Err("scrolling by distance needs the window in front".into());
                    }
                    let (x, y) = center(n.el.CurrentBoundingRectangle().unwrap_or(n.rect));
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
                return menu_path(uia, &w, m, labels);
            }
            if let Some(ms) = step.get("wait").and_then(|v| v.as_f64()) {
                std::thread::sleep(Duration::from_millis(ms.clamp(0.0, 5000.0) as u64));
                return Ok(format!("waited {} ms", ms as u64));
            }
            if let Some(Value::Array(p)) = step.get("move") {
                let (x, y) = (p.first().and_then(|v| v.as_f64()).unwrap_or(0.0) as i32, p.get(1).and_then(|v| v.as_f64()).unwrap_or(0.0) as i32);
                let _ = SetWindowPos(w.hwnd, None, x, y, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
                return Ok(format!("moved the window to {x},{y}"));
            }
            if let Some(Value::Array(p)) = step.get("size") {
                let (x, y) = (p.first().and_then(|v| v.as_f64()).unwrap_or(0.0) as i32, p.get(1).and_then(|v| v.as_f64()).unwrap_or(0.0) as i32);
                let _ = ShowWindow(w.hwnd, SW_RESTORE);
                let _ = SetWindowPos(w.hwnd, None, 0, 0, x, y, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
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
        })();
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
        std::thread::sleep(Duration::from_millis(40));
    }
    std::thread::sleep(Duration::from_millis(320));
    let failed = did.last().is_some_and(|d| d.contains("failed") || d.starts_with("Stopped"));
    // What changed, measured here rather than claimed by anyone.
    let mut out = format!("did: {}\n", did.join("; "));
    if let Some(n) = args.get("_note").and_then(|v| v.as_str()) {
        out.push_str(n);
        out.push('\n');
    }
    let after_windows = window_list(w.pid);
    for (h, t) in &after_windows {
        if !before_windows.iter().any(|(b, _)| b == h) {
            out.push_str(&format!("# change: a new window opened: \"{}\"\n", clean(t, 80)));
        }
    }
    for (h, t) in &before_windows {
        if !after_windows.iter().any(|(a, _)| a == h) {
            out.push_str(&format!("# change: window \"{}\" closed\n", clean(t, 80)));
        }
    }
    let pressed = args["steps"].as_array().is_some_and(|steps| steps.iter().any(|s| s.get("click").or_else(|| s.get("double_click")).or_else(|| s.get("menu")).is_some() || matches!(s["key"].as_str().map(str::to_lowercase).as_deref(), Some("enter" | "return"))));
    let target = find(&format!("{}", w.pid)).unwrap_or(w.clone());
    let mut whole = String::new();
    // After a press, what it led to may still be on its way.
    match uia.view(&target, "", VIEW_LIMIT).map(|v| if pressed { loaded(uia, &target, v, VIEW_LIMIT) } else { v }) {
        Ok(v) => {
            whole = v.text.clone();
            let (diff, gone, moved) = crate::outcome::changes(&before, &v.text);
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
                out.push_str(if moved { "Nothing changed except which part of the window is showing.\n" } else { "No visible change in the window.\n" });
            }
            if let Some(f) = v.text.lines().find(|l| l.starts_with("# focus:")) {
                out.push_str(f);
                out.push('\n');
            }
            views.insert(target.hwnd.0 as isize, v);
        }
        Err(_) => out.push_str("# change: the window can no longer be read\n"),
    }
    // The whole window goes to the safety check and no further: the reply only has what changed.
    if std::env::var_os("FLICK_TEST_HITS").is_some() { util::log(&crate::kit::kept().mask(&format!("steps gave {}", out.chars().take(400).collect::<String>().replace('\n', " | ")))); }
    Ok(json!({"success": !failed, "contentItems": [{"type": "inputText", "text": out}], "_view": whole, "_checked": checked}))
}

/// Finds what each note is about. The drawing is the app's own work.
fn mark(views: &HashMap<isize, View>, app: &str, args: &Value, background: bool) -> Result<Value, String> {
    let mut out = vec![];
    let (mut drew, mut missed) = (0, vec![]);
    for n in args["notes"].as_array().into_iter().flatten() {
        let text = n["text"].clone();
        if n["note"].is_u64() {
            out.push(json!({"note": n["note"], "text": text}));
            continue;
        }
        let (at, window) = if n["on"].is_string() {
            // No two controls share an id, so any window that was read can hold it.
            let found = views.values().find_map(|v| element(v, &n["on"], false).map(|e| (v.window.hwnd, e)));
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
    let more = out.len() - drew;
    if out.is_empty() { return Err(format!("Nothing was drawn: {}.", missed.join("; "))); }
    let mut said = vec![];
    if drew > 0 { said.push(format!("Drew {drew} numbered note{} in the order given.", if drew == 1 { "" } else { "s" })); }
    if more > 0 { said.push(format!("Added detail to {more}.")); }
    if !missed.is_empty() { said.push(format!("Left out: {}.", missed.join("; "))); }
    Ok(json!({"success": true, "_marks": out, "contentItems": [{"type": "inputText", "text": said.join(" ")}]}))
}

// ------------------------------------------------------------------------------- open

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

/// A web address given where an app's name goes is opened as the address it is. Taken for a program it had ".exe" put
/// after it, which changed the last thing it asked the site for.
fn address<'a>(app: &'a str, path: &'a str) -> (&'a str, &'a str) {
    let named = app.trim();
    if path.is_empty() && ["https://", "http://", "www."].iter().any(|p| named.to_lowercase().starts_with(p)) { ("", named) } else { (app, path) }
}

fn open(app: &str, path: &str) -> Result<Window, String> {
    let (app, path) = address(app, path);
    let full = if path.to_lowercase().starts_with("www.") { format!("https://{path}") } else { path.to_string() };
    let path = util::from_home(&full);
    let path = path.as_str();
    let want = alias(app);
    let before: Vec<isize> = windows().iter().map(|w| w.hwnd.0 as isize).collect();
    if path.is_empty() {
        if let Some(w) = find(&want).filter(|w| score(w, &want) >= 2) {
            // Already open: switch to it rather than starting a second copy.
            bring(w.hwnd);
            return Ok(w);
        }
    }
    let launched = if !path.is_empty() && (path.starts_with("https://") || path.starts_with("http://") || crate::mend::is_page(path)) {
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
        let apps = start_menu();
        let lower = want.to_lowercase();
        let pick = apps.iter().filter(|a| a.name.to_lowercase() == lower).min_by_key(|a| a.name.len())
            .or_else(|| apps.iter().filter(|a| a.name.to_lowercase().starts_with(&lower)).min_by_key(|a| a.name.len()))
            .or_else(|| apps.iter().filter(|a| a.name.to_lowercase().contains(&lower)).min_by_key(|a| a.name.len()));
        match pick {
            Some(a) => shell(&format!("shell:AppsFolder\\{}", a.id), ""),
            None => shell(&format!("{}.exe", app.trim().trim_end_matches(".exe")), ""),
        }
    };
    if !launched {
        return Err(format!("No installed app is called “{app}”."));
    }
    // A document gives its window its name. One that opens as a tab brings no new window.
    let named = std::path::Path::new(path).file_stem().filter(|_| !path.is_empty() && !path.starts_with("http") && !crate::mend::is_page(path)).map(|s| s.to_string_lossy().to_lowercase());
    let begun = Instant::now();
    let end = begun + Duration::from_secs(10);
    while Instant::now() < end {
        std::thread::sleep(Duration::from_millis(150));
        let all = windows();
        if let (Some(name), true) = (&named, begun.elapsed() < Duration::from_secs(4)) {
            match all.iter().find(|w| w.title.to_lowercase().contains(name.as_str())) {
                Some(w) => { let w = w.clone(); bring(w.hwnd); return Ok(w); }
                None => continue,
            }
        }
        let fresh = all.iter().find(|w| !before.contains(&(w.hwnd.0 as isize)) && (path.is_empty() && score(w, &want) > 0 || !path.is_empty()));
        // With no browser named, it is whichever came to the front.
        let front = all.first().filter(|_| want.is_empty() && begun.elapsed() > Duration::from_secs(2));
        if let Some(w) = fresh.or_else(|| all.iter().find(|w| !want.is_empty() && score(w, &want) >= 2)).or(front) {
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

fn screenshot(app: &str) -> Result<Value, String> {
    let r = if app.trim().is_empty() {
        unsafe { RECT { left: GetSystemMetrics(SM_XVIRTUALSCREEN), top: GetSystemMetrics(SM_YVIRTUALSCREEN), right: GetSystemMetrics(SM_XVIRTUALSCREEN) + GetSystemMetrics(SM_CXVIRTUALSCREEN), bottom: GetSystemMetrics(SM_YVIRTUALSCREEN) + GetSystemMetrics(SM_CYVIRTUALSCREEN) } }
    } else {
        let w = find(app).ok_or_else(|| format!("No open window matches “{app}”."))?;
        bring(w.hwnd);
        std::thread::sleep(Duration::from_millis(150));
        let mut r = RECT::default();
        unsafe {
            if DwmGetWindowAttribute(w.hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, &mut r as *mut RECT as _, std::mem::size_of::<RECT>() as u32).is_err() {
                let _ = GetWindowRect(w.hwnd, &mut r);
            }
        }
        r
    };
    let (px, w, h) = capture(r)?;
    let (px, nw, nh, f) = shrink(&px, w, h, 1600);
    let data = png(&px, nw, nh)?;
    let text = format!("Screen area at origin ({},{}), {}×{} pixels. The image is {}×{}; screen pixel = origin + image pixel × {:.3}.", r.left, r.top, w, h, nw, nh, f);
    Ok(json!({"success": true, "_picture": [r.left, r.top, nw, nh, f], "contentItems": [{"type": "inputText", "text": text}, {"type": "inputImage", "imageUrl": format!("data:image/png;base64,{}", util::base64(&data))}]}))
}

#[cfg(test)]
mod tests {
    use super::*;
    /// Needs a desktop and a Notepad in front: `--ignored replaces_all`.
    #[test]
    fn zooming_in_presses_the_plus_key_and_not_only_control() {
        assert_eq!(parse_keys("ctrl++").unwrap(), [VK_CONTROL, VK_OEM_PLUS]);
        assert_eq!(parse_keys("ctrl+shift++").unwrap().len(), 3);
    }

    #[test]
    fn a_web_address_is_never_taken_for_a_program() {
        assert_eq!(address("http://10.0.2.2/?day=2027-01-16", ""), ("", "http://10.0.2.2/?day=2027-01-16"));
        assert_eq!(address("Microsoft Edge", "http://a.example"), ("Microsoft Edge", "http://a.example"));
        assert_eq!(address("notepad", ""), ("notepad", ""));
    }

    #[test]
    #[ignore = "needs a desktop and Notepad"]
    fn types_into_each_new_tab() {
        std::process::Command::new("notepad.exe").spawn().unwrap();
        std::thread::sleep(Duration::from_millis(2500));
        let note = unsafe { FindWindowW(windows::core::w!("Notepad"), None) }.unwrap();
        let mut wrong = vec![];
        for i in 0..15 {
            assert!(bring(note), "Notepad came forward");
            press(&[VK_CONTROL, VIRTUAL_KEY('N' as u16)]);
            std::thread::sleep(Duration::from_millis(500));
            let want = format!("Passport {i}\nCharger\nSocks");
            type_text(&want).unwrap();
            std::thread::sleep(Duration::from_millis(500));
            let (page, class) = text_box();
            let got = page.map(|h| unsafe {
                let mut b = [0u16; 200];
                let n = SendMessageW(h, WM_GETTEXT, Some(WPARAM(200)), Some(LPARAM(b.as_mut_ptr() as isize))).0 as usize;
                String::from_utf16_lossy(&b[..n])
            });
            if got.as_deref().map(|g| g.replace("\r\n", "\n").replace('\r', "\n")) != Some(want) { wrong.push((i, class, got)); }
        }
        assert!(wrong.is_empty(), "{} of 15 wrong: {wrong:?}", wrong.len());
    }

    #[test]
    #[ignore]
    fn replaces_all_of_a_note_every_time() {
        let mut app = std::process::Command::new("notepad.exe").spawn().unwrap();
        std::thread::sleep(Duration::from_millis(2500));
        let note = unsafe { FindWindowW(windows::core::w!("Notepad"), None) }.expect("Notepad's window");
        assert!(bring(note), "Notepad would not come forward");
        std::thread::sleep(Duration::from_millis(500));
        press(&[VK_CONTROL, VIRTUAL_KEY('N' as u16)]);
        std::thread::sleep(Duration::from_millis(800));
        type_text("first words").unwrap();
        let mut wrong = vec![];
        for i in 0..30 {
            let want = format!("Passport {i}");
            std::thread::sleep(Duration::from_millis(150));
            press(&[VK_CONTROL, VIRTUAL_KEY('A' as u16)]);
            type_text(&want).unwrap();
            std::thread::sleep(Duration::from_millis(150));
            let (Some(h), _) = text_box() else { panic!("no text box") };
            let mut buf = [0u16; 400];
            unsafe { SendMessageTimeoutW(h, WM_GETTEXT, WPARAM(buf.len()), LPARAM(buf.as_mut_ptr() as isize), SMTO_ABORTIFHUNG, 1000, None) };
            let now = String::from_utf16_lossy(&buf).trim_end_matches('\0').to_string();
            if now != want { wrong.push((i, now)); }
        }
        let _ = app.kill();
        assert!(wrong.is_empty(), "{} of 30 wrong: {:?}", wrong.len(), &wrong[..wrong.len().min(4)]);
    }

    #[test]
    fn keys_parse() {
        assert_eq!(parse_keys("ctrl+s").unwrap(), vec![VK_CONTROL, VIRTUAL_KEY('S' as u16)]);
        assert_eq!(parse_keys("cmd+Shift+T").unwrap(), vec![VK_CONTROL, VK_SHIFT, VIRTUAL_KEY('T' as u16)]);
        assert_eq!(parse_keys("enter").unwrap(), vec![VK_RETURN]);
        assert_eq!(parse_keys("alt+f4").unwrap(), vec![VK_MENU, VK_F4]);
        assert!(parse_keys("hyper+q").is_err());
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

    #[test]
    fn background_refuses_menu_items_that_can_open_dialogs() {
        assert!(!background_press_allowed("MenuItem"));
        assert!(background_press_allowed("Button"));
        assert!(background_press_allowed("ComboBox"));
    }

    #[test]
    fn long_lists_keep_item_540_in_the_read() {
        assert!(SHOWN_LIMIT > 540);
    }

    #[test]
    fn a_set_is_only_confirmed_by_the_value_read_back() {
        assert!(value_took("2027-03-14", " 2027-03-14 "));
        assert!(!value_took("7", "0"));
        assert!(value_took("one\ntwo", "one\r\ntwo\r"));
        assert!(!value_took("Brazil", "Australia"));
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
