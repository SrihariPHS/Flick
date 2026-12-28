//! Flick's place on the taskbar. Flick itself is the pill, as on the Mac: this window only gives it a button there, and is
//! never seen. Pressing the button, or opening Flick again, brings the pill.

use super::*;

/// How long Settings stands out in the pill after Flick is opened, and how long it takes to step back.
const SHOWN: f64 = 5.0;
const FADING: f64 = 0.8;
/// How faint it stays, so it can still be found.
const FLOOR: f32 = 0.18;

pub(super) struct Home {
    pub hwnd: HWND,
    /// When Flick was last opened from the taskbar or Start.
    pub opened: f64,
}

/// Full for a few seconds after opening, then quiet. Pointed at, or with less motion asked for, it stays full.
pub(super) fn settings_opacity(age: f64, hot: bool, reduced_motion: bool) -> f32 {
    if hot || reduced_motion || age <= SHOWN { return 1.0; }
    let t = ((age - SHOWN) / FADING).clamp(0.0, 1.0) as f32;
    1.0 - (1.0 - FLOOR) * t * t * (3.0 - 2.0 * t)
}

pub(super) fn create(class: &[u16]) -> Home {
    let hwnd = unsafe {
        CreateWindowExW(WS_EX_APPWINDOW, pcw(class), w!("Flick"), WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT, 10, 10, None, None, Some(hinstance()), None).unwrap_or_default()
    };
    Home { hwnd, opened: 0.0 }
}

impl App {
    /// Puts Flick on the taskbar, without showing a window.
    pub(super) fn show_home(&mut self) {
        unsafe {
            if !IsWindowVisible(self.home.hwnd).as_bool() {
                let _ = ShowWindow(self.home.hwnd, SW_SHOWMINNOACTIVE);
            }
        }
    }

    /// Somebody opened Flick: the app they were in is remembered, and the pill comes ready to type into.
    pub(super) fn summon(&mut self) {
        self.st.tick = false;
        self.show_home();
        self.home.opened = now();
        if !self.theme.reduced_motion {
            unsafe { SetTimer(Some(self.host), T_GEAR, (SHOWN * 1000.0) as u32, None); }
        }
        let fg = unsafe { GetForegroundWindow() };
        self.came_from(fg);
        self.begin_typing();
        // Started by something else, Flick can be refused the keyboard. Somebody opened it, so it asks again.
        if self.pill_visible && !self.writing() && crate::desktop::bring(self.pill.hwnd) {
            self.blink();
            self.refresh();
        }
    }

    /// Draws Settings stepping back, a frame at a time.
    pub(super) fn gear_step(&mut self) {
        let fading = now() - self.home.opened < SHOWN + FADING;
        unsafe {
            if fading { SetTimer(Some(self.host), T_GEAR, 40, None); } else { let _ = KillTimer(Some(self.host), T_GEAR); }
        }
        if self.pill_visible { self.draw_pill(); }
    }

    /// The app you were in is the one a request is about.
    fn came_from(&mut self, h: HWND) {
        let named = unsafe { IsWindow(Some(h)).as_bool() && IsWindowVisible(h).as_bool() && GetWindowTextLengthW(h) > 0 };
        if named && !self.ours(h) && !self.st.busy {
            self.front = h;
            self.st.focus = crate::desktop::app_name(h);
        }
    }

    /// The taskbar button's own messages.
    pub(super) fn home_window(&mut self, msg: u32, wp: WPARAM) -> Option<LRESULT> {
        match msg {
            // Pressed on the taskbar or picked with Alt+Tab: the window stays down and the pill comes.
            WM_SYSCOMMAND if matches!(wp.0 as u32 & 0xFFF0, SC_RESTORE | SC_MAXIMIZE) => {
                self.summon();
                Some(LRESULT(0))
            }
            // "Close window" on the taskbar quits. Nothing it is in the middle of ends by surprise.
            WM_CLOSE => {
                if !(self.st.working() || self.st.call || self.kin.iter().any(|k| k.st.working() || k.st.call) || self.nook_attached) {
                    self.keep_draft();
                    unsafe { PostQuitMessage(0); }
                }
                Some(LRESULT(0))
            }
            _ => None,
        }
    }

    /// Work ended while you were in another app and the pill is put away: the taskbar button says so, as any app's does.
    pub(super) fn call_over(&self) {
        if !self.pill_visible {
            let f = FLASHWINFO { cbSize: std::mem::size_of::<FLASHWINFO>() as u32, hwnd: self.home.hwnd, dwFlags: FLASHW_TRAY, uCount: 2, dwTimeout: 0 };
            unsafe { let _ = FlashWindowEx(&f); }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::settings_opacity;

    #[test]
    fn settings_stays_visible_for_the_first_five_seconds() {
        assert_eq!(settings_opacity(0.0, false, false), 1.0);
        assert_eq!(settings_opacity(5.0, false, false), 1.0);
    }

    #[test]
    fn settings_fades_to_a_discoverable_floor() {
        let halfway = settings_opacity(5.4, false, false);
        assert!(halfway < 1.0 && halfway > 0.18);
        assert!((settings_opacity(7.0, false, false) - 0.18).abs() < f32::EPSILON);
    }

    #[test]
    fn settings_returns_when_needed() {
        assert_eq!(settings_opacity(60.0, true, false), 1.0);
        assert_eq!(settings_opacity(60.0, false, true), 1.0);
    }
}
