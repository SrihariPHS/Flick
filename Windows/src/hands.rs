//! The person's own keyboard and mouse while Flick works, for two choices in Settings: Esc twice stops from any
//! app, and Flick waits while the mouse is in use. Windows is asked to report input only while a task runs and one
//! of the two is on. What Flick itself types and clicks carries its mark and never counts; everything else is the
//! person, the on-screen keyboard and a remote session included.

use crate::util::log;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU32, AtomicU64, Ordering::Relaxed};
use std::sync::Mutex;
use std::time::Duration;
use windows::Win32::Foundation::*;
use windows::Win32::System::SystemInformation::GetTickCount64;
use windows::Win32::System::Threading::GetCurrentThreadId;
use windows::Win32::UI::Input::KeyboardAndMouse::VK_ESCAPE;
use windows::Win32::UI::WindowsAndMessaging::*;

/// The mark on Flick's own input.
pub const OURS: usize = 0x464C_494B;
/// Two presses of Esc within this long stop the work.
const TWICE: u64 = 800;
/// The mouse has to rest this long before Flick goes on.
const REST: u64 = 1200;
/// A nudge of the desk is not a hand. This many pixels within `NEAR` is.
const REACH: i32 = 40;
const NEAR: u64 = 500;

static HOST: AtomicIsize = AtomicIsize::new(0);
static ESC: AtomicBool = AtomicBool::new(false);
static MOUSE: AtomicBool = AtomicBool::new(false);
static ESC_AT: AtomicU64 = AtomicU64::new(0);
static ESC_DOWN: AtomicBool = AtomicBool::new(false);
static USED_AT: AtomicU64 = AtomicU64::new(0);
/// Where a movement began: x, y, when.
static FROM: Mutex<(i32, i32, u64)> = Mutex::new((0, 0, 0));
static THREAD: AtomicU32 = AtomicU32::new(0);
static WANTED: AtomicBool = AtomicBool::new(false);

fn now() -> u64 {
    unsafe { GetTickCount64() }
}

/// Called whenever work or the settings change; cheap when nothing does.
pub fn watch(host: HWND, working: bool, esc: bool, mouse: bool) {
    HOST.store(host.0 as isize, Relaxed);
    ESC.store(working && esc, Relaxed);
    MOUSE.store(working && mouse, Relaxed);
    let want = working && (esc || mouse);
    if WANTED.swap(want, Relaxed) == want {
        return;
    }
    if want {
        ESC_AT.store(0, Relaxed);
        USED_AT.store(0, Relaxed);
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

/// Windows calls the two below on this thread, so it does nothing else. A slow one would hold up the whole PC's input.
fn listen() {
    unsafe {
        let mut m = MSG::default();
        // Makes the thread's queue, so a WM_QUIT sent from now on arrives.
        let _ = PeekMessageW(&mut m, None, 0, 0, PM_NOREMOVE);
        THREAD.store(GetCurrentThreadId(), Relaxed);
        let keys = SetWindowsHookExW(WH_KEYBOARD_LL, Some(key), None, 0);
        let mouse = SetWindowsHookExW(WH_MOUSE_LL, Some(pointer), None, 0);
        if keys.is_err() || mouse.is_err() {
            log("Windows won't report the keyboard and mouse");
        }
        while WANTED.load(Relaxed) && GetMessageW(&mut m, None, 0, 0).as_bool() {}
        for h in [keys, mouse].into_iter().flatten() {
            let _ = UnhookWindowsHookEx(h);
        }
        let _ = THREAD.compare_exchange(GetCurrentThreadId(), 0, Relaxed, Relaxed);
    }
}

unsafe extern "system" fn key(code: i32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 && ESC.load(Relaxed) {
        let k = &*(lp.0 as *const KBDLLHOOKSTRUCT);
        if k.vkCode == VK_ESCAPE.0 as u32 && k.dwExtraInfo != OURS {
            let up = k.flags.0 & LLKHF_UP.0 != 0;
            // Held down, Esc repeats. That is one press.
            if up {
                ESC_DOWN.store(false, Relaxed);
            } else if !ESC_DOWN.swap(true, Relaxed) {
                let t = now();
                if t - ESC_AT.swap(t, Relaxed) < TWICE {
                    ESC_AT.store(0, Relaxed);
                    let _ = PostMessageW(Some(HWND(HOST.load(Relaxed) as _)), crate::app::WM_FLICK_STOP, WPARAM(0), LPARAM(0));
                }
            }
        }
    }
    CallNextHookEx(None, code, wp, lp)
}

unsafe extern "system" fn pointer(code: i32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 && MOUSE.load(Relaxed) {
        let m = &*(lp.0 as *const MSLLHOOKSTRUCT);
        if m.dwExtraInfo != OURS {
            let t = now();
            let used = if wp.0 as u32 == WM_MOUSEMOVE {
                match FROM.try_lock() {
                    Ok(mut f) => {
                        if t - f.2 > NEAR { *f = (m.pt.x, m.pt.y, t); }
                        (m.pt.x - f.0).abs().max((m.pt.y - f.1).abs()) >= REACH || t - USED_AT.load(Relaxed) < REST
                    }
                    Err(_) => false,
                }
            } else {
                true
            };
            if used { USED_AT.store(t, Relaxed); }
        }
    }
    CallNextHookEx(None, code, wp, lp)
}

/// Whether the person has the mouse now.
fn in_use() -> bool {
    MOUSE.load(Relaxed) && now() - USED_AT.load(Relaxed) < REST
}

/// Waits until the mouse is let go. True if it had to wait, when what is in front may be something else.
pub fn wait(over: impl Fn() -> bool, waiting: impl FnOnce()) -> bool {
    if !in_use() {
        return false;
    }
    log("waiting for the person's mouse");
    waiting();
    while in_use() && !over() {
        std::thread::sleep(Duration::from_millis(50));
    }
    true
}
