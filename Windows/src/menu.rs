//! Flick's menus: Windows' own menu, so keys, screen readers and menus inside menus work as everywhere, drawn in
//! Flick's look, light or dark, and opened under the control it belongs to.

use windows::core::{w, Interface, PCSTR};
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Direct2D::Common::*;
use windows::Win32::Graphics::Direct2D::*;
use windows::Win32::Graphics::DirectWrite::*;
use windows::Win32::Graphics::Dwm::*;
use windows::Win32::Graphics::Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::LibraryLoader::{GetModuleHandleW, GetProcAddress};
use windows::Win32::UI::Controls::*;
use windows::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::gfx::{rect, Align, Gfx, Painter};
use crate::theme::{icon_font, text_font, Rgba, Theme};
use crate::util::wide;

/// Number, words, ticked, can be chosen. "Group/Item" is an item in a menu inside the menu, "-" a line, and what
/// follows a tab is the shortcut.
pub type Item = (u32, String, bool, bool);

/// What a menu item points at. The first part is where screen readers look for its words.
#[repr(C)]
struct Row {
    sign: u32,
    len: u32,
    words: *const u16,
    wide: Vec<u16>,
    text: String,
    /// Under it, smaller: why it can't be chosen.
    note: String,
    key: String,
    ticked: bool,
    enabled: bool,
    opens: bool,
    line: bool,
}

/// The name, what is wrong with it, and the shortcut.
fn parts(label: &str, enabled: bool) -> (String, String, String) {
    let (text, key) = label.split_once('\t').unwrap_or((label, ""));
    let (text, note) = if enabled { (text, "") } else { text.split_once(": ").unwrap_or((text, "")) };
    (text.into(), note.into(), key.into())
}

impl Row {
    fn new(label: &str, ticked: bool, enabled: bool, opens: bool) -> Box<Row> {
        let (text, note, key) = parts(label, enabled);
        let wide = wide(label);
        Box::new(Row { sign: 0xAA0D_F00D, len: wide.len() as u32 - 1, words: wide.as_ptr(), wide, text, note, key, ticked, enabled, opens, line: label == "-" })
    }
}

struct Look<'a> {
    th: &'a Theme,
    dw: &'a IDWriteFactory,
    target: ID2D1DCRenderTarget,
    s: f32,
    back: Rgba,
    dressed: Vec<isize>,
}

const MED: DWRITE_FONT_WEIGHT = DWRITE_FONT_WEIGHT_MEDIUM;
const LEFT: f32 = 38.;
const WIDEST: f32 = 340.;

impl Look<'_> {
    fn size(&self, r: &Row) -> (u32, u32) {
        if r.line { return (1, (9. * self.s).round() as u32); }
        let p = Painter { dc: None, dw: self.dw, s: self.s };
        let key = if r.key.is_empty() { 0. } else { p.measure(&r.key, text_font(), 12.5, MED) + 28. * self.s };
        let text = p.measure(&r.text, text_font(), 14., MED).min(WIDEST * self.s) + key;
        let note = if r.note.is_empty() { 0. } else { p.measure(&r.note, text_font(), 12., MED).min(WIDEST * self.s) };
        let w = (LEFT + if r.opens { 40. } else { 20. }) * self.s + text.max(note);
        // Windows adds the width of its own tick.
        let tick = unsafe { GetSystemMetrics(SM_CXMENUCHECK) } as f32;
        ((w.max(184. * self.s) - tick).ceil().max(1.) as u32, (if r.note.is_empty() { 34. } else { 52. } * self.s).round() as u32)
    }

    unsafe fn draw(&self, d: &DRAWITEMSTRUCT, r: &Row) -> windows::core::Result<()> {
        self.target.BindDC(d.hDC, &d.rcItem)?;
        let dc: ID2D1DeviceContext = self.target.cast()?;
        let p = Painter { dc: Some(&dc), dw: self.dw, s: self.s };
        let s = self.s;
        let (w, h) = ((d.rcItem.right - d.rcItem.left) as f32, (d.rcItem.bottom - d.rcItem.top) as f32);
        dc.BeginDraw();
        dc.Clear(Some(&crate::gfx::d2c(self.back)));
        if r.line {
            p.line(12. * s, (h / 2.).floor() + 0.5, w - 12. * s, (h / 2.).floor() + 0.5, self.th.stroke, s.max(1.));
        } else {
            let on = d.itemState.0 & ODS_SELECTED.0 != 0;
            if on && r.enabled { p.fill_round(rect(4. * s, s, w - 8. * s, h - 2. * s), 7. * s, self.th.hover); }
            let ink = if r.enabled { self.th.text } else { self.th.text.alpha(0.5) };
            let soft = self.th.secondary.alpha(if r.enabled { self.th.secondary.3 } else { self.th.secondary.3 * 0.75 });
            if r.ticked { p.text("\u{E73E}", icon_font(), 13., DWRITE_FONT_WEIGHT_NORMAL, rect(8. * s, 0., 26. * s, h), self.th.signal, Align::Center); }
            let right = w - if r.opens { 36. } else { 16. } * s;
            if r.note.is_empty() {
                p.text(&r.text, text_font(), 14., MED, rect(LEFT * s, 0., right - LEFT * s, h), ink, Align::Left);
            } else {
                p.text(&r.text, text_font(), 14., MED, rect(LEFT * s, 6. * s, right - LEFT * s, 21. * s), ink, Align::Left);
                p.text(&r.note, text_font(), 12., MED, rect(LEFT * s, 27. * s, right - LEFT * s, 18. * s), soft, Align::Left);
            }
            if !r.key.is_empty() { p.text(&r.key, text_font(), 12.5, MED, rect(LEFT * s, 0., right - LEFT * s, h), soft, Align::Right); }
            if r.opens { p.glyph('\u{E76C}', 10., rect(w - 34. * s, 0., 22. * s, h), soft); }
        }
        dc.EndDraw(None, None)
    }

    /// Rounded like the rest, with an edge of its own colour.
    unsafe fn dress(&mut self, w: HWND) {
        if w.is_invalid() || self.dressed.contains(&(w.0 as isize)) { return; }
        self.dressed.push(w.0 as isize);
        let round = DWMWCP_ROUND;
        let _ = DwmSetWindowAttribute(w, DWMWA_WINDOW_CORNER_PREFERENCE, &round as *const _ as _, 4);
        let edge = colorref(self.back.mix(Rgba(self.th.stroke.0, self.th.stroke.1, self.th.stroke.2, 1.), self.th.stroke.3 * 1.4));
        let _ = DwmSetWindowAttribute(w, DWMWA_BORDER_COLOR, &edge as *const _ as _, 4);
    }
}

pub fn colorref(c: Rgba) -> COLORREF {
    let b = |v: f32| (v.clamp(0., 1.) * 255.).round() as u32;
    COLORREF(b(c.0) | b(c.1) << 8 | b(c.2) << 16)
}

/// Which item a typed letter goes to, and whether it is the only one.
fn letter<'a>(c: char, rows: impl Iterator<Item = &'a str>) -> Option<(usize, bool)> {
    let c: String = c.to_lowercase().collect();
    let mut hits = rows.enumerate().filter(|(_, t)| t.to_lowercase().starts_with(&c)).map(|(i, _)| i);
    let first = hits.next()?;
    Some((first, hits.next().is_none()))
}

unsafe fn row<'a>(menu: HMENU, at: i32) -> Option<&'a Row> {
    let mut i = MENUITEMINFOW { cbSize: std::mem::size_of::<MENUITEMINFOW>() as u32, fMask: MIIM_DATA, ..Default::default() };
    GetMenuItemInfoW(menu, at as u32, true, &mut i).ok()?;
    (i.dwItemData as *const Row).as_ref()
}

unsafe extern "system" fn part(h: HWND, m: u32, wp: WPARAM, lp: LPARAM, _: usize, look: usize) -> LRESULT {
    let look = &mut *(look as *mut Look);
    match m {
        WM_MEASUREITEM => {
            let i = &mut *(lp.0 as *mut MEASUREITEMSTRUCT);
            if i.CtlType == ODT_MENU {
                if let Some(r) = (i.itemData as *const Row).as_ref() { (i.itemWidth, i.itemHeight) = look.size(r); return LRESULT(1); }
            }
        }
        WM_DRAWITEM => {
            let d = &*(lp.0 as *const DRAWITEMSTRUCT);
            if d.CtlType == ODT_MENU {
                if let Some(r) = (d.itemData as *const Row).as_ref() {
                    look.dress(WindowFromDC(d.hDC));
                    let _ = look.draw(d, r);
                    // Windows would put its own arrow over ours.
                    let _ = ExcludeClipRect(d.hDC, d.rcItem.left, d.rcItem.top, d.rcItem.right, d.rcItem.bottom);
                    return LRESULT(1);
                }
            }
        }
        WM_ENTERIDLE => if wp.0 as u32 == MSGF_MENU { look.dress(HWND(lp.0 as _)) },
        WM_MENUCHAR => {
            let menu = HMENU(lp.0 as _);
            let words: Vec<&str> = (0..GetMenuItemCount(Some(menu))).map(|i| row(menu, i).map_or("", |r| if r.enabled { &r.text } else { "" })).collect();
            if let Some((at, only)) = char::from_u32(wp.0 as u32 & 0xFFFF).and_then(|c| letter(c, words.into_iter())) {
                return LRESULT((at as isize & 0xFFFF) | (if only { MNC_EXECUTE } else { MNC_SELECT } as isize) << 16);
            }
        }
        _ => {}
    }
    DefSubclassProc(h, m, wp, lp)
}

/// The edge Windows draws round a menu follows Flick's look and not only Windows' own.
unsafe fn shade(dark: bool) {
    let Ok(lib) = GetModuleHandleW(w!("uxtheme.dll")) else { return };
    type Mode = unsafe extern "system" fn(i32) -> i32;
    type Flush = unsafe extern "system" fn();
    // Without names, and there since Windows 10 version 1903.
    if crate::theme::build() < 18362 { return; }
    if let (Some(mode), Some(flush)) = (GetProcAddress(lib, PCSTR(135 as *const u8)), GetProcAddress(lib, PCSTR(136 as *const u8))) {
        std::mem::transmute::<_, Mode>(mode)(if dark { 2 } else { 3 });
        std::mem::transmute::<_, Flush>(flush)();
    }
}

/// Opens it under `at`, or at the pointer, and waits. 0 when nothing was chosen.
pub fn show(owner: HWND, at: Option<RECT>, items: &[Item], th: &Theme, gfx: &Gfx, s: f32) -> u32 {
    unsafe {
        // In high contrast Windows' own drawing is the one the person set up.
        let target = if th.high_contrast { None } else {
            gfx.d2d.CreateDCRenderTarget(&D2D1_RENDER_TARGET_PROPERTIES {
                pixelFormat: D2D1_PIXEL_FORMAT { format: DXGI_FORMAT_B8G8R8A8_UNORM, alphaMode: D2D1_ALPHA_MODE_IGNORE }, dpiX: 96., dpiY: 96., ..Default::default() }).ok().filter(|t| t.cast::<ID2D1DeviceContext>().is_ok())
        };
        let own = target.is_some();
        let back = Rgba(th.solid_fill.0, th.solid_fill.1, th.solid_fill.2, 1.);
        let brush = CreateSolidBrush(colorref(back));
        let mut rows: Vec<Box<Row>> = vec![];
        let new = || {
            let h = CreatePopupMenu().unwrap_or_default();
            if own { let _ = SetMenuInfo(h, &MENUINFO { cbSize: std::mem::size_of::<MENUINFO>() as u32, fMask: MIM_BACKGROUND, hbrBack: brush, ..Default::default() }); }
            h
        };
        let mut add = |menu: HMENU, id: u32, label: &str, ticked: bool, enabled: bool, sub: Option<HMENU>| {
            let r = Row::new(label, ticked, enabled, sub.is_some());
            let mut kind = if r.line { MFT_SEPARATOR } else { MFT_STRING };
            if own { kind |= MFT_OWNERDRAW; }
            let mut state = MFS_ENABLED;
            if ticked { state |= MFS_CHECKED; }
            if !enabled { state |= MFS_GRAYED; }
            let mut mask = MIIM_FTYPE | MIIM_ID | MIIM_STATE | MIIM_DATA | MIIM_STRING;
            if sub.is_some() { mask |= MIIM_SUBMENU; }
            let i = MENUITEMINFOW { cbSize: std::mem::size_of::<MENUITEMINFOW>() as u32, fMask: mask, fType: kind, fState: state, wID: id, hSubMenu: sub.unwrap_or_default(),
                dwItemData: &*r as *const Row as usize, dwTypeData: windows::core::PWSTR(r.wide.as_ptr() as *mut u16), cch: r.len, ..Default::default() };
            let _ = InsertMenuItemW(menu, GetMenuItemCount(Some(menu)) as u32, true, &i);
            rows.push(r);
        };
        let menu = new();
        let mut subs: Vec<(String, HMENU)> = vec![];
        for (id, label, ticked, enabled) in items {
            let (mut path, mut target) = (String::new(), menu);
            let mut parts = label.split('/').peekable();
            while let Some(name) = parts.next() {
                if parts.peek().is_none() { add(target, *id, name, *ticked, *enabled, None); break; }
                path = format!("{path}/{name}");
                target = match subs.iter().find(|(g, _)| *g == path) {
                    Some((_, h)) => *h,
                    None => {
                        let h = new();
                        // Where one is picked out of many, its group is ticked too, so it can be found again.
                        let inside = format!("{}/", &path[1..]);
                        add(target, 0, name, at.is_some() && own && items.iter().any(|i| i.2 && i.1.starts_with(&inside)), true, Some(h));
                        subs.push((path.clone(), h));
                        h
                    }
                };
            }
        }
        let mut look = target.map(|target| Look { th, dw: &gfx.dwrite, target, s, back, dressed: vec![] });
        if let Some(l) = look.as_mut() {
            shade(th.dark);
            let _ = SetWindowSubclass(owner, Some(part), 77, l as *mut Look as usize);
        }
        let mut p = POINT::default();
        let _ = GetCursorPos(&mut p);
        let mut flags = TPM_RETURNCMD | TPM_RIGHTBUTTON;
        let mut keep = TPMPARAMS { cbSize: std::mem::size_of::<TPMPARAMS>() as u32, ..Default::default() };
        if let Some(r) = at {
            let gap = (4. * s).round() as i32;
            p = POINT { x: r.right, y: r.bottom + gap };
            flags |= TPM_RIGHTALIGN | TPM_VERTICAL;
            keep.rcExclude = RECT { top: r.top - gap, bottom: r.bottom + gap, ..r };
        }
        let r = TrackPopupMenuEx(menu, flags.0, p.x, p.y, owner, at.is_some().then_some(&keep as *const _));
        if look.is_some() { let _ = RemoveWindowSubclass(owner, Some(part), 77); }
        let _ = DestroyMenu(menu);
        let _ = DeleteObject(brush.into());
        r.0 as u32
    }
}

#[test]
fn a_label_is_taken_apart_and_letters_find_their_item() {
    assert_eq!(parts("New chat\tCtrl+N", true), ("New chat".into(), "".into(), "Ctrl+N".into()));
    assert_eq!(parts("Claude: Sign in first.", false), ("Claude".into(), "Sign in first.".into(), "".into()));
    assert_eq!(parts("Scale: large", true).0, "Scale: large");
    let rows = ["Automatic", "", "Model server…", "Medium"];
    assert_eq!(letter('A', rows.into_iter()), Some((0, true)));
    assert_eq!(letter('m', rows.into_iter()), Some((2, false)));
    assert_eq!(letter('z', rows.into_iter()), None);
}
