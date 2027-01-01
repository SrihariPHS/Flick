//! Flick's own button on the taskbar. Windows gives one only to an ordinary window, and the pill is not one, so a
//! window that is always minimized holds the button. Windows asks a minimized window to open when its button is
//! clicked. This one never does: it passes the click on, and the pill opens ready to type.
use crate::util::log;
use std::sync::atomic::{AtomicIsize, AtomicU32, AtomicU8, Ordering};
use windows::core::w;
use windows::Win32::Foundation::*;
use windows::Win32::System::Com::{CoCreateInstance, CLSCTX_INPROC_SERVER};
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::Graphics::Dwm::*;
use windows::Win32::UI::Shell::{ITaskbarList, ITaskbarList3, TaskbarList};
use windows::Win32::UI::WindowsAndMessaging::*;

/// What a second copy of Flick, or the taskbar, asks of the running one. Goes along as WM_SHOW_FLICK's wParam.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Ask {
    /// The button was clicked. Rise from its place on the taskbar.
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

/// The dot on the button, for when the pill is out of sight.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Sign {
    None = 0,
    Working = 1,
    /// A question is waiting for the person.
    Asks = 2,
    Listening = 3,
}

static SIGN: AtomicU8 = AtomicU8::new(0);
/// Sent by the taskbar when it has made the button, again after Explorer restarts. The dot is lost then.
static MADE: AtomicU32 = AtomicU32::new(0);
static HOST: AtomicIsize = AtomicIsize::new(0);

pub struct Button {
    pub hwnd: HWND,
}

impl Button {
    pub fn new(host: HWND) -> Button {
        HOST.store(host.0 as isize, Ordering::Relaxed);
        MADE.store(unsafe { RegisterWindowMessageW(w!("TaskbarButtonCreated")) }, Ordering::Relaxed);
        let class = crate::ui::class("Flick.Taskbar", Some(proc_), false);
        let hwnd = unsafe {
            CreateWindowExW(WS_EX_APPWINDOW, crate::util::pcw(&class), w!("Flick"), WS_POPUP | WS_SYSMENU | WS_MINIMIZEBOX | WS_MINIMIZE, -32000, -32000, 0, 0, None, None, Some(crate::app::hinstance()), None)
        }
        .unwrap_or_default();
        if hwnd.is_invalid() {
            log("no taskbar button");
        } else {
            unsafe {
                // There is no document behind this button. Keep Explorer from making
                // a large generic preview that covers Stop when the mouse passes over it.
                let yes = windows::core::BOOL(1);
                for attr in [DWMWA_FORCE_ICONIC_REPRESENTATION, DWMWA_HAS_ICONIC_BITMAP, DWMWA_DISALLOW_PEEK] {
                    let _ = DwmSetWindowAttribute(hwnd, attr, &yes as *const _ as _, 4);
                }
                let _ = ShowWindow(hwnd, SW_SHOWMINNOACTIVE);
            }
        }
        Button { hwnd }
    }

    pub fn sign(&self, sign: Sign) {
        if SIGN.swap(sign as u8, Ordering::Relaxed) != sign as u8 {
            show(self.hwnd, sign as u8);
        }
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

fn show(hwnd: HWND, sign: u8) {
    let (color, words) = match sign {
        1 => (0x2F8CFF, w!("Working")),
        2 => (0xFF9F0A, w!("Waiting for you")),
        3 => (0x30D158, w!("Listening")),
        _ => (0, w!("")),
    };
    unsafe {
        let Ok(list) = CoCreateInstance::<_, ITaskbarList3>(&TaskbarList, None, CLSCTX_INPROC_SERVER) else { return };
        let icon = if sign == 0 { None } else { dot(GetSystemMetrics(SM_CXSMICON).max(16), color) };
        if list.HrInit().and_then(|_| list.SetOverlayIcon(hwnd, icon.unwrap_or_default(), words)).is_err() {
            log("no sign on the taskbar button");
        }
        // The taskbar keeps a copy.
        if let Some(i) = icon { let _ = DestroyIcon(i); }
    }
}

/// How much of a pixel this far from the middle is dot, and how much is its white rim.
fn cover(size: i32, x: i32, y: i32) -> (f32, f32) {
    let half = size as f32 / 2.0;
    let far = ((x as f32 + 0.5 - half).powi(2) + (y as f32 + 0.5 - half).powi(2)).sqrt();
    let all = (half * 0.82 - far + 0.5).clamp(0.0, 1.0);
    let fill = (half * 0.62 - far + 0.5).clamp(0.0, 1.0);
    (all, fill)
}

fn dot(size: i32, color: u32) -> Option<HICON> {
    unsafe {
        let info = BITMAPINFO { bmiHeader: BITMAPINFOHEADER { biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32, biWidth: size, biHeight: -size, biPlanes: 1, biBitCount: 32, ..Default::default() }, ..Default::default() };
        let mut bits = std::ptr::null_mut();
        let picture = CreateDIBSection(None, &info, DIB_RGB_COLORS, &mut bits, None, 0).ok()?;
        let px = std::slice::from_raw_parts_mut(bits as *mut u32, (size * size) as usize);
        for y in 0..size {
            for x in 0..size {
                let (all, fill) = cover(size, x, y);
                let part = |shift: u32| { let c = (color >> shift & 0xFF) as f32; (c * fill + 255.0 * (1.0 - fill)).round() as u32 };
                px[(y * size + x) as usize] = ((all * 255.0).round() as u32) << 24 | part(16) << 16 | part(8) << 8 | part(0);
            }
        }
        let mask = CreateBitmap(size, size, 1, 1, None);
        let icon = CreateIconIndirect(&ICONINFO { fIcon: true.into(), xHotspot: 0, yHotspot: 0, hbmMask: mask, hbmColor: picture }).ok();
        let _ = DeleteObject(picture.into());
        let _ = DeleteObject(mask.into());
        icon
    }
}

unsafe extern "system" fn proc_(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    let host = HWND(HOST.load(Ordering::Relaxed) as _);
    match msg {
        WM_DWMSENDICONICTHUMBNAIL => {
            // DWM takes a copy. A single transparent pixel leaves only the title.
            let clear = 0u32;
            let image = CreateBitmap(1, 1, 1, 32, Some(&clear as *const _ as _));
            if !image.is_invalid() {
                let _ = DwmSetIconicThumbnail(hwnd, image, 0);
                let _ = DeleteObject(image.into());
            }
            LRESULT(0)
        }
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
        // Some shell paths restore the window directly, without SC_RESTORE.
        WM_QUERYOPEN => {
            let _ = PostMessageW(Some(host), crate::app::WM_SHOW_FLICK, WPARAM(Ask::Click as usize), LPARAM(0));
            LRESULT(0)
        }
        WM_CLOSE => {
            let _ = PostMessageW(Some(host), WM_CLOSE, WPARAM(0), LPARAM(0));
            LRESULT(0)
        }
        _ => {
            if msg == MADE.load(Ordering::Relaxed) && msg != 0 {
                show(hwnd, SIGN.load(Ordering::Relaxed));
            }
            DefWindowProcW(hwnd, msg, wp, lp)
        }
    }
}
