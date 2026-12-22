use windows::core::w;
use windows::Win32::Foundation::*;
use windows::Win32::UI::WindowsAndMessaging::*;
pub fn highlight() {
    unsafe {
        let mut pt = POINT::default();
        if GetCursorPos(&mut pt).is_err() {
            return;
        }
        ring(pt.x, pt.y, 1200);
    }
}

/// Hollow, nonactivating hint. It never moves the pointer or sends input.
pub fn ring(x: i32, y: i32, duration: u32) {
    unsafe {
        use windows::Win32::Graphics::Gdi::*;
        if let Ok(h) = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT | WS_EX_LAYERED,
            w!("STATIC"),
            w!(""),
            WS_POPUP | WINDOW_STYLE(4),
            x.saturating_sub(32),
            y.saturating_sub(32),
            64,
            64,
            None,
            None,
            None,
            None,
        ) {
            let outer = CreateEllipticRgn(0, 0, 64, 64);
            let inner = CreateEllipticRgn(4, 4, 60, 60);
            CombineRgn(Some(outer), Some(outer), Some(inner), RGN_DIFF);
            let _ = DeleteObject(inner.into());
            SetWindowRgn(h, Some(outer), false);
            if SetLayeredWindowAttributes(h, COLORREF(0), 235, LWA_ALPHA).is_err() {
                let _ = DestroyWindow(h);
                return;
            }
            let _ = ShowWindow(h, SW_SHOWNOACTIVATE);
            unsafe extern "system" fn close(h: HWND, _: u32, id: usize, _: u32) {
                let _ = KillTimer(Some(h), id);
                let _ = DestroyWindow(h);
            }
            if SetTimer(Some(h), 1, duration, Some(close)) == 0 { let _ = DestroyWindow(h); }
        }
    }
}
