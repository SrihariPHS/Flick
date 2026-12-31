//! Esc twice stops Flick from any app, for those who turn it on in Settings. Windows is asked to report keys only
//! while a task runs and the switch is on. What Flick itself types carries its mark and never counts; everything
//! else is the person, the on-screen keyboard and a remote session included.

use crate::util::log;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU32, AtomicU64, Ordering::Relaxed};
use windows::Win32::Foundation::*;
use windows::Win32::System::SystemInformation::GetTickCount64;
use windows::Win32::System::Threading::GetCurrentThreadId;
use windows::Win32::UI::Input::KeyboardAndMouse::VK_ESCAPE;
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
