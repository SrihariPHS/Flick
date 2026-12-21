use windows::core::w;
use windows::Win32::Foundation::*;
use windows::Win32::UI::WindowsAndMessaging::*;
pub fn highlight() {
    unsafe {
        let mut pt = POINT::default();
        if GetCursorPos(&mut pt).is_err() {
            return;
        }
        use windows::Win32::Graphics::Gdi::*;
        if let Ok(h) = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT,
            w!("STATIC"),
            w!(""),
            WS_POPUP | WINDOW_STYLE(4),
            pt.x - 32,
            pt.y - 32,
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
            let _ = ShowWindow(h, SW_SHOWNOACTIVATE);
            unsafe extern "system" fn close(h: HWND, _: u32, id: usize, _: u32) {
                let _ = KillTimer(Some(h), id);
                let _ = DestroyWindow(h);
            }
            SetTimer(Some(h), 1, 1200, Some(close));
        }
    }
}
