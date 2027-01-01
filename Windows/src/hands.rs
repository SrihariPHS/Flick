//! The person's own keyboard and mouse while Flick works. Windows keeps the time of the last input and Flick keeps the
//! time of its own, so before a step it is known at no cost whether the person has taken over.
//!
//! Esc twice stops Flick from any app, for those who turn it on in Settings. Windows is asked to report keys only
//! while a task runs and the switch is on. What Flick itself types carries its mark and never counts; everything
//! else is the person, the on-screen keyboard and a remote session included.

use crate::util::log;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU32, AtomicU64, Ordering::Relaxed};
use windows::Win32::Foundation::*;
use windows::Win32::System::SystemInformation::{GetTickCount, GetTickCount64};
use windows::Win32::System::Threading::GetCurrentThreadId;
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::WindowsAndMessaging::*;

/// The mark on Flick's own input.
pub const OURS: usize = 0x464C_494B;
/// Two presses of Esc within this long stop the work.
const TWICE: u64 = 800;

static HOST: AtomicIsize = AtomicIsize::new(0);
static WANTED: AtomicBool = AtomicBool::new(false);
static THREAD: AtomicU32 = AtomicU32::new(0);
static LAST: AtomicU64 = AtomicU64::new(0);
static DOWN: AtomicBool = AtomicBool::new(false);

/// When Flick last typed or clicked.
static SENT: AtomicU32 = AtomicU32::new(0);
/// Hands that have been off this long have finished what they were doing.
const REST: u32 = 700;
/// Windows' clock moves in steps, so input this soon after Flick's own may be Flick's own.
const SLACK: u32 = 40;

/// Flick has just typed or clicked.
pub fn sent() {
    SENT.store(unsafe { GetTickCount() }, Relaxed);
}

/// Flick has typed or clicked within this many milliseconds.
pub fn just_sent(ms: u32) -> bool {
    let sent = SENT.load(Relaxed);
    sent != 0 && clock().wrapping_sub(sent) < ms
}

/// How long ago the person last touched the PC, if that was after Flick did. Both times wrap after 49 days.
fn idle() -> Option<u32> {
    let mut last = LASTINPUTINFO { cbSize: std::mem::size_of::<LASTINPUTINFO>() as u32, dwTime: 0 };
    let now = unsafe {
        if !GetLastInputInfo(&mut last).as_bool() { return None; }
        GetTickCount()
    };
    theirs(last.dwTime, SENT.load(Relaxed)).then(|| now.wrapping_sub(last.dwTime))
}

fn theirs(last: u32, sent: u32) -> bool {
    sent == 0 || last.wrapping_sub(sent.wrapping_add(SLACK)) < u32::MAX / 2
}

/// The person has touched the PC since Flick last did.
pub fn since() -> bool {
    idle().is_some()
}

/// The person is typing or moving the mouse now.
pub fn busy() -> bool {
    idle().is_some_and(|ms| ms < REST)
}

/// Now, on Windows' own clock.
pub fn clock() -> u32 { unsafe { GetTickCount() } }

/// The person has touched the PC later than this.
pub fn after(tick: u32) -> bool {
    let mut last = LASTINPUTINFO { cbSize: std::mem::size_of::<LASTINPUTINFO>() as u32, dwTime: 0 };
    unsafe { GetLastInputInfo(&mut last) }.as_bool() && theirs(last.dwTime, SENT.load(Relaxed)) && last.dwTime.wrapping_sub(tick.wrapping_add(1)) < u32::MAX / 2
}

/// They have pressed this since it was last asked about. Flick's own presses count too.
fn pressed(k: VIRTUAL_KEY) -> bool { unsafe { GetAsyncKeyState(k.0 as i32) & 1 != 0 } }
/// A click since the last time this was asked.
pub fn clicked() -> bool { pressed(VK_LBUTTON) }
/// Anything that could open a window, since the last time this was asked.
pub fn acted() -> bool { [VK_LBUTTON, VK_RETURN, VK_CONTROL, VK_LWIN, VK_RWIN].into_iter().fold(false, |any, k| pressed(k) | any) }

/// Waits for the hands to rest. False if the task ended or they never did.
pub fn rest(over: impl Fn() -> bool) -> bool {
    let end = std::time::Instant::now() + std::time::Duration::from_secs(8);
    while busy() {
        if over() || std::time::Instant::now() > end { return false; }
        std::thread::sleep(std::time::Duration::from_millis(30));
    }
    !over()
}

/// Called whenever work or the settings change; does nothing when the answer is the same.
pub fn watch(host: HWND, want: bool) {
    HOST.store(host.0 as isize, Relaxed);
    if WANTED.swap(want, Relaxed) == want {
        return;
    }
    if want {
        LAST.store(0, Relaxed);
        DOWN.store(false, Relaxed);
        std::thread::spawn(listen);
    } else {
        let t = THREAD.load(Relaxed);
        if t != 0 {
            unsafe {
                let _ = PostThreadMessageW(t, WM_QUIT, WPARAM(0), LPARAM(0));
            }
        }
    }
}

/// Windows calls `key` on this thread, so it does nothing else. A slow one would hold up the whole PC's typing.
fn listen() {
    unsafe {
        let mut m = MSG::default();
        // Makes the thread's queue, so a WM_QUIT sent from now on arrives.
        let _ = PeekMessageW(&mut m, None, 0, 0, PM_NOREMOVE);
        let me = GetCurrentThreadId();
        THREAD.store(me, Relaxed);
        match SetWindowsHookExW(WH_KEYBOARD_LL, Some(key), None, 0) {
            Ok(h) => {
                while WANTED.load(Relaxed) && GetMessageW(&mut m, None, 0, 0).as_bool() {}
                let _ = UnhookWindowsHookEx(h);
            }
            Err(e) => log(&format!("Windows won't report Esc: {e}")),
        }
        let _ = THREAD.compare_exchange(me, 0, Relaxed, Relaxed);
    }
}

/// The mark on the person's own keys when Flick passes them on.
const PASSED: usize = OURS + 1;
/// A step in front can wait some seconds for its control. A keyboard is never held for longer than this: then the person
/// gets their window back, with all they typed.
const LONGEST: std::time::Duration = std::time::Duration::from_secs(5);
/// What waits for the person's windows and for which of them, since when, the window they were in, and whether they have
/// typed at all. A key goes to the window they had clicked by then, 0 being the one they were in.
struct Kept { keys: std::collections::VecDeque<(INPUT, isize)>, since: Option<std::time::Instant>, home: HWND, typed: bool }
// Windows' own handles may go between threads.
unsafe impl Send for Kept {}
static KEPT: std::sync::Mutex<Option<Kept>> = std::sync::Mutex::new(None);
/// What waited is being given back now, so what comes meanwhile goes behind it even when nothing is left in the line.
static GIVING: AtomicBool = AtomicBool::new(false);
/// The window they clicked since `keep`.
static CLICKED: AtomicIsize = AtomicIsize::new(0);

/// While Flick has the front for a moment, the person may just start typing again. Those keys wait here, and go to
/// their own window when this is dropped, in the order they were typed. As long as their window is still the one in
/// front, their keys go straight to it: an app can take seconds to open.
pub struct Keep(u32);

pub fn keep() -> Keep {
    let (tx, ready) = std::sync::mpsc::channel();
    CLICKED.store(0, Relaxed);
    let home = front();
    let home = home.0 as isize;
    std::thread::spawn(move || unsafe {
        let mut m = MSG::default();
        let _ = PeekMessageW(&mut m, None, 0, 0, PM_NOREMOVE);
        let hook = SetWindowsHookExW(WH_KEYBOARD_LL, Some(hold), None, 0);
        if hook.is_ok() { *KEPT.lock().unwrap_or_else(|e| e.into_inner()) = Some(Kept { keys: Default::default(), since: None, home: HWND(home as _), typed: false }); }
        let clicks = SetWindowsHookExW(WH_MOUSE_LL, Some(press), None, 0);
        SetTimer(None, 0, 200, None);
        let _ = tx.send(GetCurrentThreadId());
        while GetMessageW(&mut m, None, 0, 0).as_bool() {
            let late = m.message == WM_TIMER && KEPT.lock().unwrap_or_else(|e| e.into_inner()).as_mut().is_some_and(|k| {
                let late = k.since.is_some_and(|t| t.elapsed() > LONGEST);
                if late { k.since = None; }
                late
            });
            // This thread hears of every key, so it may not wait for a window itself.
            if late { std::thread::spawn(|| { log("the person's keys waited too long, so their window goes back in front"); deliver(true); }); }
        }
        for h in [hook, clicks].into_iter().flatten() { let _ = UnhookWindowsHookEx(h); }
    });
    Keep(ready.recv().unwrap_or(0))
}

impl Keep {
    /// They have typed since.
    pub fn any(&self) -> bool {
        KEPT.lock().unwrap_or_else(|e| e.into_inner()).as_ref().is_some_and(|k| k.typed)
    }
    /// The window they have clicked since. That is where they want to be.
    pub fn clicked(&self) -> Option<HWND> {
        Some(HWND(CLICKED.load(Relaxed) as _)).filter(|h| !h.is_invalid())
    }
}

impl Drop for Keep {
    fn drop(&mut self) {
        deliver(false);
        unsafe { let _ = PostThreadMessageW(self.0, WM_QUIT, WPARAM(0), LPARAM(0)); }
    }
}

/// Gives every key that waits to the window it was typed for, in order. What comes meanwhile waits behind them. `back`: their
/// window goes in front even if nothing waits, and keys are held again only once it isn't there any more.
fn deliver(back: bool) {
    static ONE: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let (mut passed, mut first) = (0, back);
    let home = {
        let kept = KEPT.lock().unwrap_or_else(|e| e.into_inner());
        GIVING.store(true, Relaxed);
        kept.as_ref().map(|k| k.home)
    };
    loop {
        let mut kept = KEPT.lock().unwrap_or_else(|e| e.into_inner());
        let Some((key, to)) = kept.as_mut().and_then(|k| k.keys.pop_front()) else {
            GIVING.store(false, Relaxed);
            if back { if let Some(k) = kept.as_mut() { k.since = None; } } else { *kept = None; }
            break;
        };
        drop(kept);
        let to = if to != 0 { Some(HWND(to as _)) } else { home };
        if let Some(to) = to.filter(|to| unsafe { IsWindow(Some(*to)).as_bool() && !crate::desktop::shell_window(*to) && GetAncestor(*to, GA_ROOTOWNER) != front() }) { crate::desktop::surely(to); }
        first = false;
        passed += 1;
        pass(key);
    }
    if let (true, Some(home)) = (first, home) { crate::desktop::surely(home); }
    if passed > 0 { log(&format!("passed on {passed} key moves to the person's window")); }
}

/// The window in front, with all that belongs to it.
fn front() -> HWND { unsafe { GetAncestor(GetForegroundWindow(), GA_ROOTOWNER) } }

/// A click that waited behind keys. The pointer goes back to where the hand has it by now.
fn pass_click(m: MOUSEINPUT) {
    let up = m.dwFlags == MOUSEEVENTF_LEFTUP || m.dwFlags == MOUSEEVENTF_RIGHTUP || m.dwFlags == MOUSEEVENTF_MIDDLEUP;
    let mut now = POINT::default();
    unsafe {
        let _ = GetCursorPos(&mut now);
        let _ = SetCursorPos(m.dx, m.dy);
        SendInput(&[INPUT { r#type: INPUT_MOUSE, Anonymous: INPUT_0 { mi: MOUSEINPUT { dx: 0, dy: 0, ..m } } }], std::mem::size_of::<INPUT>() as i32);
    }
    crate::desktop::taken();
    if up { unsafe { let _ = SetCursorPos(now.x, now.y); } }
}

/// One of the person's keys, at the pace of a hand. The new Notepad loses letters that come faster than it takes them,
/// and most of those that come all at once.
fn pass(key: INPUT) {
    if key.r#type == INPUT_MOUSE { return pass_click(unsafe { key.Anonymous.mi }); }
    let ki = unsafe { key.Anonymous.ki };
    let letter = ki.dwFlags & KEYEVENTF_KEYUP == KEYBD_EVENT_FLAGS(0) && (ki.wVk.0 == 0 || unsafe { MapVirtualKeyW(ki.wVk.0 as u32, MAPVK_VK_TO_CHAR) } & 0xFFFF >= 32);
    let was = letter.then(crate::desktop::caret).flatten();
    unsafe { SendInput(&[key], std::mem::size_of::<INPUT>() as i32); }
    crate::desktop::taken();
    // A box that says where its caret is says when it has the letter, too.
    let end = std::time::Instant::now() + std::time::Duration::from_millis(if was.is_some() { 80 } else { 3 });
    while std::time::Instant::now() < end && (was.is_none() || crate::desktop::caret() == was) { std::thread::sleep(std::time::Duration::from_millis(2)); }
}

/// Watches over the person's window while Flick works in an app behind it. Some apps come to the front by themselves
/// when one of their controls is used, at once or seconds later. Then the person's window goes back in front, and what
/// they typed in between goes with it. An app they went to themselves is left where it is.
pub struct Guard(u32);
struct Watched { app: HWND, pid: u32, home: HWND, keys: std::collections::VecDeque<INPUT>, since: Option<std::time::Instant>, went: Option<(std::time::Instant, HWND)>, again: std::sync::mpsc::Sender<()> }
// Windows' own handles may go between threads.
unsafe impl Send for Watched {}
static WATCHED: std::sync::Mutex<Option<Watched>> = std::sync::Mutex::new(None);
/// How soon after a click, Alt or the Windows key a change of window is their own doing. After a click only if it is the
/// window they clicked: another one that comes up then was not asked for.
const CHOICE: std::time::Duration = std::time::Duration::from_millis(1500);

fn watched<T>(f: impl FnOnce(&mut Watched) -> T) -> Option<T> {
    WATCHED.lock().unwrap_or_else(|e| e.into_inner()).as_mut().map(f)
}
impl Watched {
    /// They went to this window themselves just now.
    fn chose(&self, root: HWND) -> bool { self.went.is_some_and(|(t, to)| t.elapsed() < CHOICE && (to.is_invalid() || to == root)) }
    /// The app is in front without them having gone there.
    fn intrudes(&self) -> bool {
        unsafe {
            let front = GetForegroundWindow();
            let root = GetAncestor(front, GA_ROOTOWNER);
            let mut pid = 0;
            GetWindowThreadProcessId(front, Some(&mut pid));
            !front.is_invalid() && root != self.home && (root == self.app || pid == self.pid) && !self.chose(root)
        }
    }
}

/// `app` is the window Flick works in, `given` is told each time the front was given back.
pub fn guard(app: HWND, pid: u32, given: std::sync::Arc<AtomicBool>) -> Option<Guard> {
    let front = unsafe { GetForegroundWindow() };
    if front.is_invalid() { return None; }
    let (again, asked) = std::sync::mpsc::channel::<()>();
    let home = unsafe { GetAncestor(front, GA_ROOTOWNER) };
    *WATCHED.lock().unwrap_or_else(|e| e.into_inner()) = Some(Watched { app, pid, home, keys: Default::default(), since: None, went: None, again });
    // Giving the front to a window can take a moment, and the thread that Windows tells of keys may not wait.
    std::thread::spawn(move || {
        for () in asked {
            for _ in 0..10 {
                let Some((home, intrudes)) = watched(|w| (w.home, w.intrudes())) else { return };
                if !intrudes || !unsafe { IsWindow(Some(home)) }.as_bool() { break; }
                given.store(true, Relaxed);
                if crate::desktop::hand_over(home) { break; }
                std::thread::sleep(std::time::Duration::from_millis(15));
            }
            flush();
        }
    });
    let (tx, ready) = std::sync::mpsc::channel();
    std::thread::spawn(move || unsafe {
        let mut m = MSG::default();
        let _ = PeekMessageW(&mut m, None, 0, 0, PM_NOREMOVE);
        let hooks = [SetWindowsHookExW(WH_KEYBOARD_LL, Some(behind), None, 0), SetWindowsHookExW(WH_MOUSE_LL, Some(chose), None, 0)];
        let fronts = windows::Win32::UI::Accessibility::SetWinEventHook(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND, None, Some(came), 0, 0, WINEVENT_OUTOFCONTEXT);
        let _ = tx.send(GetCurrentThreadId());
        while GetMessageW(&mut m, None, 0, 0).as_bool() { DispatchMessageW(&m); }
        for h in hooks.into_iter().flatten() { let _ = UnhookWindowsHookEx(h); }
        let _ = windows::Win32::UI::Accessibility::UnhookWinEvent(fronts);
    });
    Some(Guard(ready.recv().unwrap_or(0)))
}

/// Passes on what was held, in order. What comes meanwhile waits behind it. If the app is in front again by then, the
/// rest waits for the next time.
fn flush() {
    let mut passed = 0;
    while let Some(key) = watched(|w| {
        if w.keys.is_empty() { w.since = None; return None; }
        if w.intrudes() && w.since.is_some_and(|t| t.elapsed() < LONGEST) { let _ = w.again.send(()); return None; }
        w.keys.pop_front()
    }).flatten() {
        passed += 1;
        pass(key);
    }
    if passed > 0 { log(&format!("kept {passed} key moves while an app came to the front by itself")); }
}

impl Guard {
    /// Whether the person went to another window themselves just now.
    pub fn went(&self) -> bool { watched(|w| w.chose(w.app)).unwrap_or(false) }
}
impl Drop for Guard {
    fn drop(&mut self) {
        // One that came forward just now is dealt with first.
        for _ in 0..40 {
            if let Some((home, true)) = watched(|w| (w.home, w.intrudes())) { crate::desktop::hand_over(home); }
            flush();
            if watched(|w| w.keys.is_empty()) != Some(false) { break; }
            std::thread::sleep(std::time::Duration::from_millis(15));
        }
        *WATCHED.lock().unwrap_or_else(|e| e.into_inner()) = None;
        unsafe { let _ = PostThreadMessageW(self.0, WM_QUIT, WPARAM(0), LPARAM(0)); }
    }
}

unsafe extern "system" fn came(_: windows::Win32::UI::Accessibility::HWINEVENTHOOK, _: u32, h: HWND, _: i32, _: i32, _: u32, _: u32) {
    watched(|w| {
        if w.intrudes() { let _ = w.again.send(()); return; }
        let root = GetAncestor(h, GA_ROOTOWNER);
        let mut pid = 0;
        GetWindowThreadProcessId(h, Some(&mut pid));
        // Another window of theirs. Flick's own pill is one as well while they write in it.
        if !root.is_invalid() && GetForegroundWindow() == h { w.home = root; }
    });
}

unsafe extern "system" fn chose(code: i32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 && matches!(wp.0 as u32, WM_LBUTTONDOWN | WM_RBUTTONDOWN | WM_MBUTTONDOWN) && (*(lp.0 as *const MSLLHOOKSTRUCT)).dwExtraInfo != OURS {
        // A click in the window they are in anyway takes them nowhere.
        let to = GetAncestor(WindowFromPoint((*(lp.0 as *const MSLLHOOKSTRUCT)).pt), GA_ROOTOWNER);
        // The taskbar brings up another one.
        let goes = if crate::desktop::shell_window(to) { HWND::default() } else { to };
        watched(|w| if to != w.home { w.went = Some((std::time::Instant::now(), goes)); });
    }
    CallNextHookEx(None, code, wp, lp)
}

unsafe extern "system" fn behind(code: i32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 {
        let k = &*(lp.0 as *const KBDLLHOOKSTRUCT);
        let vk = VIRTUAL_KEY(k.vkCode as u16);
        if k.dwExtraInfo != OURS && k.dwExtraInfo != PASSED && vk != VK_ESCAPE {
            let held = watched(|w| {
                if matches!(vk, VK_LWIN | VK_RWIN | VK_LMENU | VK_RMENU | VK_MENU) { w.went = Some((std::time::Instant::now(), HWND::default())); return false; }
                if w.since.is_none() && !w.intrudes() || w.since.is_some_and(|t| t.elapsed() > LONGEST) { return false; }
                w.since.get_or_insert_with(std::time::Instant::now);
                w.keys.push_back(again(k));
                let _ = w.again.send(());
                true
            });
            if held == Some(true) { return LRESULT(1); }
        }
    }
    CallNextHookEx(None, code, wp, lp)
}

/// The same key once more. Some come as a letter and not as a key, from the on-screen keyboard for one.
fn again(k: &KBDLLHOOKSTRUCT) -> INPUT {
    let mut flags = KEYBD_EVENT_FLAGS(0);
    if k.flags.0 & LLKHF_UP.0 != 0 { flags |= KEYEVENTF_KEYUP; }
    if k.flags.0 & LLKHF_EXTENDED.0 != 0 { flags |= KEYEVENTF_EXTENDEDKEY; }
    let letter = k.vkCode == VK_PACKET.0 as u32;
    if letter { flags |= KEYEVENTF_UNICODE; }
    let vk = VIRTUAL_KEY(if letter { 0 } else { k.vkCode as u16 });
    INPUT { r#type: INPUT_KEYBOARD, Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: vk, wScan: k.scanCode as u16, dwFlags: flags, time: 0, dwExtraInfo: PASSED } } }
}

unsafe extern "system" fn hold(code: i32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 {
        let k = &*(lp.0 as *const KBDLLHOOKSTRUCT);
        // Esc always gets through, as it stops Flick.
        if k.dwExtraInfo != OURS && k.dwExtraInfo != PASSED && k.vkCode != VK_ESCAPE.0 as u32 {
            if let Some(kept) = KEPT.lock().unwrap_or_else(|e| e.into_inner()).as_mut() {
                kept.typed |= k.flags.0 & LLKHF_UP.0 == 0;
                // Their own window is in front again, and nothing waits that has to come first.
                // The taskbar brings up a window by itself.
                let clicked = CLICKED.load(Relaxed);
                let theirs = if clicked == 0 { front() == kept.home } else { let c = HWND(clicked as _); crate::desktop::shell_window(c) || front() == GetAncestor(c, GA_ROOTOWNER) };
                if kept.since.is_some() || !kept.keys.is_empty() || !theirs {
                    kept.since.get_or_insert_with(std::time::Instant::now);
                    kept.keys.push_back((again(k), clicked));
                    return LRESULT(1);
                }
            }
        }
    }
    CallNextHookEx(None, code, wp, lp)
}

/// The person's clicks go through as they are, and the window they were on is kept. While keys of theirs wait, a click waits
/// behind them: those keys were for the box they had before it.
unsafe extern "system" fn press(code: i32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    static BEHIND: AtomicBool = AtomicBool::new(false);
    let flags = match wp.0 as u32 {
        WM_LBUTTONDOWN => MOUSEEVENTF_LEFTDOWN, WM_RBUTTONDOWN => MOUSEEVENTF_RIGHTDOWN, WM_MBUTTONDOWN => MOUSEEVENTF_MIDDLEDOWN,
        WM_LBUTTONUP => MOUSEEVENTF_LEFTUP, WM_RBUTTONUP => MOUSEEVENTF_RIGHTUP, WM_MBUTTONUP => MOUSEEVENTF_MIDDLEUP,
        _ => return CallNextHookEx(None, code, wp, lp),
    };
    let m = &*(lp.0 as *const MSLLHOOKSTRUCT);
    if code == HC_ACTION as i32 && m.dwExtraInfo != OURS && m.dwExtraInfo != PASSED {
        let down = matches!(wp.0 as u32, WM_LBUTTONDOWN | WM_RBUTTONDOWN | WM_MBUTTONDOWN);
        let on = GetAncestor(WindowFromPoint(m.pt), GA_ROOT);
        let mut pid = 0;
        GetWindowThreadProcessId(on, Some(&mut pid));
        if down { CLICKED.store(on.0 as isize, Relaxed); }
        // Stop on Flick's own pill never waits.
        let waits = if down { pid != std::process::id() && !crate::desktop::shell_window(on) } else { BEHIND.load(Relaxed) };
        if let Some(kept) = KEPT.lock().unwrap_or_else(|e| e.into_inner()).as_mut().filter(|k| waits && (!k.keys.is_empty() || GIVING.load(Relaxed))) {
            BEHIND.store(down, Relaxed);
            let click = MOUSEINPUT { dx: m.pt.x, dy: m.pt.y, mouseData: 0, dwFlags: flags, time: 0, dwExtraInfo: PASSED };
            kept.keys.push_back((INPUT { r#type: INPUT_MOUSE, Anonymous: INPUT_0 { mi: click } }, CLICKED.load(Relaxed)));
            return LRESULT(1);
        }
        BEHIND.store(false, Relaxed);
    }
    CallNextHookEx(None, code, wp, lp)
}

unsafe extern "system" fn key(code: i32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 {
        let k = &*(lp.0 as *const KBDLLHOOKSTRUCT);
        if k.vkCode == VK_ESCAPE.0 as u32 && k.dwExtraInfo != OURS {
            // Held down, Esc repeats. That is one press.
            if k.flags.0 & LLKHF_UP.0 != 0 {
                DOWN.store(false, Relaxed);
            } else if !DOWN.swap(true, Relaxed) {
                let t = GetTickCount64();
                if t - LAST.swap(t, Relaxed) < TWICE {
                    LAST.store(0, Relaxed);
                    let _ = PostMessageW(Some(HWND(HOST.load(Relaxed) as _)), crate::app::WM_FLICK_STOP, WPARAM(0), LPARAM(0));
                }
            }
        }
    }
    CallNextHookEx(None, code, wp, lp)
}

#[test]
fn input_after_flicks_own_is_the_persons() {
    assert!(theirs(5_000, 0), "Flick has sent nothing yet");
    assert!(theirs(5_100, 5_000));
    assert!(!theirs(5_000, 5_000) && !theirs(4_000, 5_000), "its own, or before it");
    assert!(!theirs(5_016, 5_000), "one step of the clock later may still be its own");
    // The clock starts again from nothing after 49 days.
    assert!(theirs(200, u32::MAX - 100) && !theirs(u32::MAX - 100, 200));
}

#[test]
fn a_key_that_waited_is_passed_on_as_it_was() {
    let as_sent = |vk: u32, scan: u32, flags: u32| unsafe { again(&KBDLLHOOKSTRUCT { vkCode: vk, scanCode: scan, flags: KBDLLHOOKSTRUCT_FLAGS(flags), ..Default::default() }).Anonymous.ki };
    let a = as_sent(0x41, 0x1E, 0);
    assert!(a.wVk.0 == 0x41 && a.wScan == 0x1E && a.dwFlags.0 == 0 && a.dwExtraInfo != OURS);
    assert_eq!(as_sent(0x25, 0x4B, LLKHF_UP.0 | LLKHF_EXTENDED.0).dwFlags, KEYEVENTF_KEYUP | KEYEVENTF_EXTENDEDKEY);
    let letter = as_sent(VK_PACKET.0 as u32, 0xE9, 0);
    assert!(letter.wVk.0 == 0 && letter.wScan == 0xE9 && letter.dwFlags == KEYEVENTF_UNICODE);
}
