//! One beat for each frame the screen shows, and none while nothing moves. Windows' own timers tick every 15.6 ms at
//! best and never in step with the screen, which is what made moving things stutter.
use std::sync::atomic::{AtomicBool, AtomicIsize, Ordering::*};
use std::sync::{Condvar, Mutex, OnceLock};
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Dwm::DwmFlush;
use windows::Win32::UI::WindowsAndMessaging::PostMessageW;

static HOST: AtomicIsize = AtomicIsize::new(0);
static SENT: AtomicBool = AtomicBool::new(false);
static WANT: OnceLock<(Mutex<bool>, Condvar)> = OnceLock::new();

/// Beats from now on, until `rest`.
pub fn want(host: HWND) {
    HOST.store(host.0 as isize, Relaxed);
    let (on, bell) = WANT.get_or_init(|| {
        crate::util::spawn("frames", run);
        Default::default()
    });
    if let Ok(mut on) = on.lock() {
        *on = true;
        bell.notify_one();
    }
}

pub fn rest() {
    if let Some(mut on) = WANT.get().and_then(|w| w.0.lock().ok()) {
        *on = false;
    }
}

/// The app has the beat and may get the next one. A slow frame never makes a queue.
pub fn took() {
    SENT.store(false, Release);
}

fn run() {
    loop {
        let Some((on, bell)) = WANT.get() else {
            std::thread::sleep(std::time::Duration::from_millis(1));
            continue;
        };
        let Ok(mut on) = on.lock() else { return };
        while !*on {
            let Ok(o) = bell.wait(on) else { return };
            on = o;
        }
        drop(on);
        // Waits for the next frame. With no screen to wait for it returns at once.
        let began = std::time::Instant::now();
        let ok = unsafe { DwmFlush() }.is_ok();
        if !ok || began.elapsed().as_micros() < 500 {
            std::thread::sleep(std::time::Duration::from_millis(8));
        }
        if !SENT.swap(true, AcqRel) {
            unsafe {
                let _ = PostMessageW(Some(HWND(HOST.load(Relaxed) as _)), crate::app::WM_FRAME, WPARAM(0), LPARAM(0));
            }
        }
    }
}
