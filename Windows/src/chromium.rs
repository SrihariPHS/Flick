//! Edge, Chrome and apps built on them only describe their page once something asks for it. Asking while the window is still
//! coming up means that it is ready at the first look.
//!
//! Adapted from BUA Dive (crates/buadive-uia/src/chromium.rs), https://github.com/AliSharjeell/BUADive
//! MIT License, Copyright (c) 2026 Ali Sharjeel. The license's text is in LICENSE-BUADive.txt.
use std::collections::HashSet;
use std::sync::{LazyLock, Mutex};
use windows::core::BOOL;
use windows::Win32::Foundation::{HWND, LPARAM, WPARAM};
use windows::Win32::UI::WindowsAndMessaging::{EnumChildWindows, GetClassNameW, SendMessageTimeoutW, OBJID_CLIENT, SMTO_ABORTIFHUNG, WM_GETOBJECT};

/// Chromium takes a question for this object as a screen reader's and describes the whole page from then on.
const ASKING: isize = 1;

fn class(h: HWND) -> String {
    let mut buf = [0u16; 128];
    let n = unsafe { GetClassNameW(h, &mut buf) } as usize;
    String::from_utf16_lossy(&buf[..n])
}
fn ask(h: HWND) {
    for object in [ASKING, OBJID_CLIENT.0 as isize] {
        let mut out = 0usize;
        unsafe { let _ = SendMessageTimeoutW(h, WM_GETOBJECT, WPARAM(0), LPARAM(object), SMTO_ABORTIFHUNG, 40, Some(&mut out)); }
    }
}
unsafe extern "system" fn each(h: HWND, found: LPARAM) -> BOOL {
    if class(h).contains("Chrome_RenderWidgetHostHWND") {
        ask(h);
        *(found.0 as *mut bool) = true;
    }
    BOOL(1)
}
/// Once for every window that has a page in it.
pub fn wake(h: HWND) {
    static AWAKE: LazyLock<Mutex<HashSet<isize>>> = LazyLock::new(Default::default);
    if !class(h).starts_with("Chrome_WidgetWin") || AWAKE.lock().is_ok_and(|a| a.contains(&(h.0 as isize))) { return; }
    ask(h);
    let mut found = false;
    unsafe { let _ = EnumChildWindows(Some(h), Some(each), LPARAM(&mut found as *mut bool as isize)); }
    if found { if let Ok(mut a) = AWAKE.lock() { a.insert(h.0 as isize); } }
}
