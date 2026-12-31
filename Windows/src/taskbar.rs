//! Flick's own button on the taskbar. Windows gives one only to an ordinary window, and the pill is not one, so a
//! window that is always minimized holds the button. Windows asks a minimized window to open when its button is
//! clicked. This one never does: it passes the click on, and the pill opens or goes away.
use crate::util::log;
use std::sync::atomic::{AtomicIsize, Ordering};
use windows::core::w;
use windows::Win32::Foundation::*;
use windows::Win32::System::Com::{CoCreateInstance, CLSCTX_INPROC_SERVER};
use windows::Win32::UI::Shell::{ITaskbarList, TaskbarList};
use windows::Win32::UI::WindowsAndMessaging::*;

/// What a second copy of Flick, or the taskbar, asks of the running one. Goes along as WM_SHOW_FLICK's wParam.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Ask {
    /// The button was clicked: open, or put away what is open.
    Click = 0,
    Settings = 1,
    New = 2,
    Talk = 3,
    /// Started from the Start menu or the desktop: open, never put away.
    Open = 4,
}

impl Ask {
    pub fn from_wparam(n: usize) -> Ask {
        match n {
            1 => Ask::Settings,
            2 => Ask::New,
            3 => Ask::Talk,
            4 => Ask::Open,
            _ => Ask::Click,
        }
    }
    pub fn from_args(args: impl Iterator<Item = String>) -> Ask {
        args.filter_map(|a| match a.as_str() {
            "--settings" => Some(Ask::Settings),
            "--new" => Some(Ask::New),
            "--talk" => Some(Ask::Talk),
            _ => None,
        })
        .next()
        .unwrap_or(Ask::Open)
    }
}

static HOST: AtomicIsize = AtomicIsize::new(0);

pub struct Button {
    pub hwnd: HWND,
}

impl Button {
    pub fn new(host: HWND) -> Button {
        HOST.store(host.0 as isize, Ordering::Relaxed);
        let class = crate::ui::class("Flick.Taskbar", Some(proc_), false);
        let hwnd = unsafe {
            CreateWindowExW(WS_EX_APPWINDOW, crate::util::pcw(&class), w!("Flick"), WS_POPUP | WS_SYSMENU | WS_MINIMIZEBOX | WS_MINIMIZE, -32000, -32000, 0, 0, None, None, Some(crate::app::hinstance()), None)
        }
        .unwrap_or_default();
        if hwnd.is_invalid() {
            log("no taskbar button");
        } else {
            unsafe {
                let _ = ShowWindow(hwnd, SW_SHOWMINNOACTIVE);
            }
        }
        Button { hwnd }
    }

    /// One button for Flick. Settings keeps its place in Alt+Tab, but a second button would turn a click into a choice.
    pub fn alone(&self, other: HWND) {
        unsafe {
            if let Ok(list) = CoCreateInstance::<_, ITaskbarList>(&TaskbarList, None, CLSCTX_INPROC_SERVER) {
                if list.HrInit().is_ok() {
                    let _ = list.DeleteTab(other);
                }
            }
        }
    }
}

unsafe extern "system" fn proc_(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    let host = HWND(HOST.load(Ordering::Relaxed) as _);
    match msg {
        WM_SYSCOMMAND => match (wp.0 & 0xFFF0) as u32 {
            SC_RESTORE | SC_MAXIMIZE => {
                let _ = PostMessageW(Some(host), crate::app::WM_SHOW_FLICK, WPARAM(Ask::Click as usize), LPARAM(0));
                LRESULT(0)
            }
            SC_CLOSE => {
                let _ = PostMessageW(Some(host), WM_CLOSE, WPARAM(0), LPARAM(0));
                LRESULT(0)
            }
            _ => LRESULT(0),
        },
        // Whatever else asks it to open: no.
        WM_QUERYOPEN => LRESULT(0),
        WM_CLOSE => {
            let _ = PostMessageW(Some(host), WM_CLOSE, WPARAM(0), LPARAM(0));
            LRESULT(0)
        }
        _ => DefWindowProcW(hwnd, msg, wp, lp),
    }
}
