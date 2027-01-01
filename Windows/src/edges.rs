//! Four thin, click-through strips. Paint once on entry, destroy when work stops.
use windows::core::w;
use windows::Win32::{Foundation::*, Graphics::Gdi::*, UI::WindowsAndMessaging::*};

#[derive(Default)]
pub struct Edges {
    strips: Vec<HWND>,
    area: Option<(RECT, i32)>,
}
impl Edges {
    pub fn show(&mut self, active: bool, area: RECT, scale: f32) {
        let n = (14. * scale).round() as i32;
        let next = active.then_some((area, n));
        if next == self.area { return; }
        self.area = next;
        unsafe {
            for hwnd in self.strips.drain(..) {
                let _ = DestroyWindow(hwnd);
            }
            if !active {
                return;
            }
            let (l, t, r, b) = (area.left, area.top, area.right, area.bottom);
            for (x, y, cx, cy) in [
                (l, t, r - l, n),
                (l, b - n, r - l, n),
                (l, t + n, n, b - t - 2 * n),
                (r - n, t + n, n, b - t - 2 * n),
            ] {
                if cx <= 0 || cy <= 0 {
                    continue;
                }
                let style = WS_EX_TOOLWINDOW
                    | WS_EX_LAYERED
                    | WS_EX_TRANSPARENT
                    | WS_EX_TOPMOST
                    | WS_EX_NOACTIVATE;
                let Ok(hwnd) = CreateWindowExW(
                    style,
                    w!("STATIC"),
                    None,
                    WS_POPUP,
                    x,
                    y,
                    cx,
                    cy,
                    None,
                    None,
                    None,
                    None,
                ) else {
                    continue;
                };
                let dc = CreateCompatibleDC(None);
                let mut info = BITMAPINFO::default();
                info.bmiHeader = BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: cx,
                    biHeight: -cy,
                    biPlanes: 1,
                    biBitCount: 32,
                    ..Default::default()
                };
                let mut data = std::ptr::null_mut();
                if let Ok(bmp) =
                    CreateDIBSection(Some(dc), &info, DIB_RGB_COLORS, &mut data, None, 0)
                {
                    let old = SelectObject(dc, bmp.into());
                    for (i, p) in
                        std::slice::from_raw_parts_mut(data.cast::<u32>(), (cx * cy) as usize)
                            .iter_mut()
                            .enumerate()
                    {
                        let (u, v) = (x + i as i32 % cx, y + i as i32 / cx);
                        let d = (u - l).min(r - u - 1).min(v - t).min(b - v - 1);
                        let a = (185. * (1. - d as f32 / n as f32).powi(3)) as u32;
                        *p = (a << 24) | ((a * 37 / 255) << 16) | ((a * 139 / 255) << 8) | a;
                    }
                    let blend = BLENDFUNCTION {
                        SourceConstantAlpha: 255,
                        AlphaFormat: AC_SRC_ALPHA as u8,
                        ..Default::default()
                    };
                    if UpdateLayeredWindow(
                        hwnd,
                        None,
                        Some(&POINT { x, y }),
                        Some(&SIZE { cx, cy }),
                        Some(dc),
                        Some(&POINT::default()),
                        COLORREF(0),
                        Some(&blend),
                        ULW_ALPHA,
                    )
                    .is_ok()
                    {
                        let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
                    }
                    SelectObject(dc, old);
                    let _ = DeleteObject(bmp.into());
                }
                let _ = DeleteDC(dc);
                self.strips.push(hwnd);
            }
        }
    }
}
