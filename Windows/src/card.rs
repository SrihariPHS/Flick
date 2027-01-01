//! Flick's own box for a question, a message or something to type, in place of Windows' grey ones. Underneath it is
//! still Windows' dialog with its real buttons and fields, so keys, pasting and screen readers work as everywhere, and
//! in high contrast Windows draws it. Only the look is Flick's.

use std::cell::Cell;
use windows::core::{w, Interface, PCWSTR};
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Direct2D::Common::*;
use windows::Win32::Graphics::Direct2D::*;
use windows::Win32::Graphics::DirectWrite::*;
use windows::Win32::Graphics::Dwm::*;
use windows::Win32::Graphics::Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::UI::Controls::*;
use windows::Win32::UI::HiDpi::{GetDpiForWindow, SetDialogDpiChangeBehavior, DDC_DISABLE_ALL};
use windows::Win32::UI::Input::KeyboardAndMouse::{EnableWindow, GetActiveWindow, GetFocus, SetFocus};
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::gfx::{rect, Align, Painter};
use crate::menu::colorref;
use crate::theme::{text_font, Rgba, Theme};
use crate::util::{pcw, wide};

/// The fields are this and the one after it.
pub const FIELD: i32 = 101;
pub const EXTRA: i32 = 103;
pub const NOTE: i32 = 104;
pub const TICK: i32 = 105;
const TITLE: i32 = 106;
const BODY: i32 = 107;
const LABEL: i32 = 111;
const HINT: i32 = 121;

#[derive(Default)]
pub struct Field<'a> {
    /// `&` comes before the letter that goes to it with Alt.
    pub label: &'a str,
    pub hint: &'a str,
    /// Shown faintly while it is empty.
    pub cue: &'a str,
    pub text: &'a str,
    pub secret: bool,
}

#[derive(Default)]
pub struct Card<'a> {
    /// What the window is called, for screen readers and the taskbar.
    pub name: &'a str,
    pub title: &'a str,
    pub body: &'a str,
    pub fields: &'a [Field<'a>],
    /// A line that can change while the box is open.
    pub note: Option<&'a str>,
    pub extra: Option<&'a str>,
    pub tick: Option<&'a str>,
    pub yes: &'a str,
    pub no: Option<&'a str>,
    /// What it does can't be taken back.
    pub danger: bool,
}

pub enum Event {
    Open,
    Press(i32),
    Edit(i32),
    Timer,
}

/// What to close with, or nothing to stay open.
pub type Answer<'a> = dyn FnMut(HWND, Event) -> Option<isize> + 'a;

struct State<'a> {
    card: &'a Card<'a>,
    on: &'a mut Answer<'a>,
    owner: Option<HWND>,
    th: Theme,
    back: Rgba,
    field: Rgba,
    brushes: [HBRUSH; 2],
    fonts: [HFONT; 4],
    draw: Option<(ID2D1DCRenderTarget, IDWriteFactory)>,
    s: f32,
}

thread_local! { static ASKED: Cell<bool> = const { Cell::new(false) }; }

const WIDTH: f32 = 420.;
const SIDE: f32 = 28.;
const TALL: f32 = 42.;

/// Waits for an answer: what `on` closed it with, 0 for Cancel, or nothing when Windows couldn't open it.
pub fn show(owner: Option<HWND>, card: &Card, on: &mut Answer) -> Option<isize> {
    let th = Theme::current();
    let back = Rgba(th.solid_fill.0, th.solid_fill.1, th.solid_fill.2, 1.);
    let field = if th.dark { back.mix(Rgba(1., 1., 1., 1.), 0.07) } else { Rgba(1., 1., 1., 1.) };
    unsafe {
        // The box of a Settings page belongs to it. Over the small pill it is a window of its own.
        let owner = owner.or_else(|| {
            let (h, mut r) = (GetActiveWindow(), RECT::default());
            (GetWindowRect(h, &mut r).is_ok() && r.bottom - r.top > 300 && r.right - r.left > 300).then_some(h)
        });
        let mut st = State { card, on, owner, th, back, field, draw: if th.high_contrast { None } else { tools() }, s: 1.,
            brushes: [CreateSolidBrush(colorref(back)), CreateSolidBrush(colorref(field))], fonts: Default::default() };
        // An empty dialog template. What goes in it is made when it opens, once its text has been measured.
        let style = WS_POPUP.0 | WS_CLIPCHILDREN.0 | DS_SETFOREGROUND as u32;
        let template = [style, 0, 0, 0, 0, 0, 0, 0];
        let here = GetModuleHandleW(None).ok()?;
        let r = DialogBoxIndirectParamW(Some(here.into()), template.as_ptr() as *const DLGTEMPLATE, owner, Some(proc), LPARAM(&mut st as *mut State as isize));
        for b in st.brushes { let _ = DeleteObject(b.into()); }
        for f in st.fonts { let _ = DeleteObject(f.into()); }
        (r != -1).then_some(r)
    }
}

/// A question with two named answers. True for the first, and whether the box was ticked.
pub fn ask(title: &str, body: &str, yes: &str, no: &str, tick: Option<&str>, danger: bool) -> Option<(bool, bool)> {
    let card = Card { name: "Flick", title, body, yes, no: Some(no), tick, danger, ..Default::default() };
    let mut ticked = false;
    let r = show(None, &card, &mut |h, e| match e {
        Event::Press(id) if id == IDOK.0 => { ticked = unsafe { IsDlgButtonChecked(h, TICK) } == BST_CHECKED.0; Some(1) }
        _ => None,
    })?;
    Some((r == 1, ticked))
}

/// Something to know, with one button. False when it couldn't be shown.
pub fn tell(text: &str) -> bool {
    // The first sentence is what happened, and the rest is what to do about it.
    let (title, body) = match text.split_once(". ") { Some((a, b)) => (format!("{a}."), b), None => (text.to_owned(), "") };
    let title = title.trim_end_matches('.');
    show(None, &Card { name: "Flick", title, body, yes: "OK", ..Default::default() }, &mut |_, e| matches!(e, Event::Press(id) if id == IDOK.0).then_some(1)).is_some()
}

pub unsafe fn value(h: HWND, id: i32) -> String {
    let mut buf = [0u16; 4097];
    let n = GetDlgItemTextW(h, id, &mut buf) as usize;
    String::from_utf16_lossy(&buf[..n]).trim().to_owned()
}

pub unsafe fn say(h: HWND, id: i32, text: &str) {
    let _ = SetDlgItemTextW(h, id, pcw(&wide(text)));
}

pub unsafe fn enable(h: HWND, id: i32, on: bool) {
    if let Ok(c) = GetDlgItem(Some(h), id) {
        let _ = EnableWindow(c, on);
    }
}

unsafe fn tools() -> Option<(ID2D1DCRenderTarget, IDWriteFactory)> {
    let d2d: ID2D1Factory1 = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, Some(&D2D1_FACTORY_OPTIONS::default())).ok()?;
    let t = d2d.CreateDCRenderTarget(&D2D1_RENDER_TARGET_PROPERTIES {
        pixelFormat: D2D1_PIXEL_FORMAT { format: DXGI_FORMAT_B8G8R8A8_UNORM, alphaMode: D2D1_ALPHA_MODE_IGNORE }, dpiX: 96., dpiY: 96., ..Default::default() }).ok()?;
    t.cast::<ID2D1DeviceContext>().ok()?;
    Some((t, DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED).ok()?))
}

impl State<'_> {
    /// Everything in the box, from the top down and in the order Tab takes.
    unsafe fn build(&mut self, h: HWND) {
        let c = self.card;
        let make = |class: PCWSTR, id: i32, text: &str, style: u32| {
            let _ = CreateWindowExW(WINDOW_EX_STYLE(0), class, pcw(&wide(text)), WINDOW_STYLE(style) | WS_CHILD | WS_VISIBLE, 0, 0, 0, 0, Some(h), Some(HMENU(id as usize as _)), None, None);
        };
        // SS_NOPREFIX, and SS_EDITCONTROL to break a path or an address that is wider than the box.
        let words = 0x80 | 0x2000;
        let (stop, button) = (WS_TABSTOP.0, w!("BUTTON"));
        make(w!("STATIC"), TITLE, c.title, words);
        if !c.body.is_empty() { make(w!("STATIC"), BODY, c.body, words); }
        for (i, f) in c.fields.iter().enumerate() {
            let i = i as i32;
            if !f.label.is_empty() { make(w!("STATIC"), LABEL + i, f.label, 0); }
            make(w!("EDIT"), FIELD + i, f.text, stop | ES_AUTOHSCROLL as u32 | if f.secret { ES_PASSWORD as u32 } else { 0 });
            SendDlgItemMessageW(h, FIELD + i, EM_SETLIMITTEXT, WPARAM(4096), LPARAM(0));
            SendDlgItemMessageW(h, FIELD + i, EM_SETCUEBANNER, WPARAM(1), LPARAM(wide(f.cue).as_ptr() as isize));
            if !f.hint.is_empty() { make(w!("STATIC"), HINT + i, f.hint, words); }
        }
        if let Some(t) = c.note { make(w!("STATIC"), NOTE, t, words); }
        if let Some(t) = c.extra { make(button, EXTRA, t, stop | BS_PUSHBUTTON as u32); }
        if let Some(t) = c.tick { make(button, TICK, t, stop | BS_AUTOCHECKBOX as u32); }
        make(button, IDOK.0, c.yes, stop | BS_DEFPUSHBUTTON as u32);
        if let Some(t) = c.no { make(button, IDCANCEL.0, t, stop | BS_PUSHBUTTON as u32); }
    }

    /// Measures the words and puts everything in its place. Again on a screen with another scale.
    unsafe fn arrange(&mut self, h: HWND, middle: POINT) {
        let s = self.s;
        let px = |v: f32| (v * s).round() as i32;
        let face = wide(text_font());
        for f in self.fonts { let _ = DeleteObject(f.into()); }
        self.fonts = [(21., 600), (14.5, 400), (13., 600), (12.5, 400)].map(|(size, weight)| {
            CreateFontW(-px(size), 0, 0, 0, weight, 0, 0, 0, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, 0, pcw(&face))
        });
        let (left, inner) = (px(SIDE), px(WIDTH - SIDE * 2.));
        let dc = GetDC(Some(h));
        let tall = |text: &str, font: HFONT| {
            let old = SelectObject(dc, font.into());
            let (mut t, mut r) = (wide(text), RECT { right: inner, ..Default::default() });
            t.pop();
            DrawTextW(dc, &mut t, &mut r, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX | DT_EDITCONTROL);
            SelectObject(dc, old);
            r.bottom.min(px(260.))
        };
        let put = |id: i32, font: HFONT, x: i32, y: i32, w: i32, t: i32| {
            if let Ok(c) = GetDlgItem(Some(h), id) {
                SendMessageW(c, WM_SETFONT, Some(WPARAM(font.0 as usize)), Some(LPARAM(0)));
                let _ = SetWindowPos(c, None, x, y, w, t, SWP_NOZORDER | SWP_NOACTIVATE);
            }
        };
        let (c, f) = (self.card, self.fonts);
        let mut y = px(26.);
        let t = tall(c.title, f[0]);
        put(TITLE, f[0], left, y, inner, t);
        y += t;
        if !c.body.is_empty() {
            y += px(8.);
            let t = tall(c.body, f[1]);
            put(BODY, f[1], left, y, inner, t);
            y += t;
        }
        for (i, field) in c.fields.iter().enumerate() {
            let i = i as i32;
            y += px(18.);
            if !field.label.is_empty() {
                let t = tall(field.label, f[2]);
                put(LABEL + i, f[2], left, y, inner, t);
                y += t + px(7.);
            }
            // The field itself has no frame. Flick's goes around it.
            let t = tall("Ag", f[1]);
            put(FIELD + i, f[1], left + px(14.), y + (px(TALL) - t) / 2, inner - px(28.), t);
            y += px(TALL);
            if !field.hint.is_empty() {
                y += px(7.);
                let t = tall(field.hint, f[3]);
                put(HINT + i, f[3], left, y, inner, t);
                y += t;
            }
        }
        if c.note.is_some() {
            y += px(16.);
            // Room for two lines, so the box keeps its size when the words change.
            let t = tall("A\nA", f[3]);
            put(NOTE, f[3], left, y, inner, t);
            y += t;
        }
        if c.extra.is_some() {
            y += px(8.);
            put(EXTRA, f[2], left - px(12.), y, px(190.), px(32.));
            y += px(32.);
        }
        if c.tick.is_some() {
            y += px(16.);
            put(TICK, f[1], left, y, inner, px(28.));
            y += px(28.);
        }
        y += px(24.);
        let gap = px(10.);
        let half = if c.no.is_some() { (inner - gap) / 2 } else { inner };
        put(IDCANCEL.0, f[2], left, y, half, px(TALL));
        put(IDOK.0, f[2], left + inner - half, y, half, px(TALL));
        y += px(TALL) + px(26.);
        ReleaseDC(Some(h), dc);
        // In the middle of what it belongs to, and all of it on the screen.
        let mut m = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = GetMonitorInfoW(MonitorFromPoint(middle, MONITOR_DEFAULTTONEAREST), &mut m);
        let (wide, a) = (px(WIDTH), m.rcWork);
        let x = (middle.x - wide / 2).min(a.right - wide).max(a.left);
        let top = (middle.y - y / 2).min(a.bottom - y).max(a.top);
        let _ = SetWindowPos(h, None, x, top, wide, y, SWP_NOZORDER | SWP_NOACTIVATE);
        let _ = InvalidateRect(Some(h), None, true);
    }

    unsafe fn paint(&self, dc: HDC, r: &RECT, f: impl FnOnce(&Painter, f32, f32)) -> bool {
        let Some((target, dw)) = &self.draw else { return false };
        let Ok(d) = target.cast::<ID2D1DeviceContext>() else { return false };
        if target.BindDC(dc, r).is_err() { return false; }
        d.BeginDraw();
        d.Clear(Some(&crate::gfx::d2c(self.back)));
        f(&Painter { dc: Some(&d), dw, s: self.s }, (r.right - r.left) as f32, (r.bottom - r.top) as f32);
        d.EndDraw(None, None).is_ok()
    }

    /// The surface, with the frames of the fields. The one being typed in is in Flick's colour.
    unsafe fn surface(&self, h: HWND, dc: HDC) -> bool {
        let mut all = RECT::default();
        let _ = GetClientRect(h, &mut all);
        self.paint(dc, &all, |p, _, _| {
            let s = self.s;
            for i in 0..self.card.fields.len() as i32 {
                let Ok(c) = GetDlgItem(Some(h), FIELD + i) else { continue };
                let mut r = RECT::default();
                let _ = GetWindowRect(c, &mut r);
                let mut at = [POINT { x: r.left, y: r.top }, POINT { x: r.right, y: r.bottom }];
                MapWindowPoints(None, Some(h), &mut at);
                let y = (at[0].y + at[1].y) as f32 / 2. - TALL * s / 2.;
                let area = rect(SIDE * s + 0.5, y + 0.5, (WIDTH - SIDE * 2.) * s - 1., TALL * s - 1.);
                p.fill_round(area, 12. * s, self.field);
                let on = GetFocus() == c;
                p.stroke_round(area, 12. * s, if on { self.th.accent } else { self.th.stroke.alpha(1.3) }, if on { 1.8 * s } else { s });
            }
        })
    }

    unsafe fn button(&self, d: &NMCUSTOMDRAW) -> bool {
        let (id, c) = (d.hdr.idFrom as i32, d.hdr.hwndFrom);
        let has = |f: NMCUSTOMDRAW_DRAW_STATE_FLAGS| d.uItemState.0 & f.0 != 0;
        let (over, down, off) = (has(CDIS_HOT), has(CDIS_SELECTED), has(CDIS_DISABLED));
        // The ring is for the keyboard: Windows says when one is being used.
        let ring = GetFocus() == c && SendMessageW(c, WM_QUERYUISTATE, None, None).0 as u32 & UISF_HIDEFOCUS == 0;
        let mut text = [0u16; 128];
        let n = GetWindowTextW(c, &mut text) as usize;
        let label = String::from_utf16_lossy(&text[..n]).replace('&', "");
        let (th, s) = (&self.th, self.s);
        let bold = DWRITE_FONT_WEIGHT_SEMI_BOLD;
        self.paint(d.hdc, &d.rc, |p, w, h| {
            let fade = if off { 0.4 } else { 1. };
            let area = rect(1.5 * s, 1.5 * s, w - 3. * s, h - 3. * s);
            let round = (h - 3. * s) / 2.;
            match id {
                TICK => {
                    let on = IsDlgButtonChecked(GetParent(c).unwrap_or_default(), TICK) == BST_CHECKED.0;
                    let mark = rect(s, h / 2. - 10. * s, 20. * s, 20. * s);
                    p.fill_round(mark, 6. * s, if on { th.accent } else { self.field.mix(th.text, if over { 0.08 } else { 0. }) });
                    if on { p.glyph('\u{E73E}', 12., mark, th.on_accent); } else { p.stroke_round(mark, 6. * s, th.text.alpha(0.35), s); }
                    p.text(&label, text_font(), 14.5, DWRITE_FONT_WEIGHT_NORMAL, rect(31. * s, 0., w - 31. * s, h), th.text, Align::Left);
                    if ring { p.stroke_round(rect(s, s, w - 2. * s, h - 2. * s), 8. * s, th.accent, 1.8 * s); }
                }
                _ => {
                    let main = id == IDOK.0;
                    let (fill, ink) = if main { if self.card.danger { (th.danger, th.on_danger) } else { (th.accent, th.on_accent) } }
                        else if id == EXTRA { (th.text.alpha(0.), th.signal) } else { (th.text.alpha(0.07), th.text) };
                    let fill = if main { fill.mix(if down { Rgba(0., 0., 0., 1.) } else { Rgba(1., 1., 1., 1.) }, if down || over { 0.12 } else { 0. }) }
                        else { th.text.alpha(fill.3 + if down { 0.10 } else if over { 0.05 } else { 0. }) };
                    p.fill_round(area, round, fill.alpha(fade));
                    if ring { p.stroke_round(area, round, if main { th.text } else { th.accent }, 2. * s); }
                    p.text(&label, text_font(), if id == EXTRA { 13.5 } else { 15. }, bold, rect(0., 0., w, h), ink.alpha(fade), Align::Center);
                }
            }
        })
    }

    unsafe fn tell(&mut self, h: HWND, e: Event) {
        // What an answer changes in the box comes back here as news of its own.
        if ASKED.replace(true) { return; }
        let r = (self.on)(h, e);
        ASKED.set(false);
        if let Some(r) = r { let _ = EndDialog(h, r); }
    }
}

unsafe extern "system" fn proc(h: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> isize {
    if msg == WM_INITDIALOG {
        let st = &mut *(lp.0 as *mut State);
        let _ = SetDialogDpiChangeBehavior(h, DDC_DISABLE_ALL, DDC_DISABLE_ALL);
        let _ = SetWindowTextW(h, pcw(&wide(st.card.name)));
        let (round, dark) = (DWMWCP_ROUND, st.th.dark as i32);
        let edge = colorref(st.back.mix(Rgba(st.th.stroke.0, st.th.stroke.1, st.th.stroke.2, 1.), st.th.stroke.3 * 1.4));
        let _ = DwmSetWindowAttribute(h, DWMWA_WINDOW_CORNER_PREFERENCE, &round as *const _ as _, 4);
        let _ = DwmSetWindowAttribute(h, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark as *const _ as _, 4);
        if !st.th.high_contrast { let _ = DwmSetWindowAttribute(h, DWMWA_BORDER_COLOR, &edge as *const _ as _, 4); }
        let mut r = RECT::default();
        let mut middle = POINT::default();
        match st.owner {
            Some(o) if GetWindowRect(o, &mut r).is_ok() => middle = POINT { x: (r.left + r.right) / 2, y: (r.top + r.bottom) / 2 },
            _ => {
                let _ = GetCursorPos(&mut middle);
                let mut m = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
                if GetMonitorInfoW(MonitorFromPoint(middle, MONITOR_DEFAULTTONEAREST), &mut m).as_bool() {
                    middle = POINT { x: (m.rcWork.left + m.rcWork.right) / 2, y: (m.rcWork.top + m.rcWork.bottom) / 2 };
                }
            }
        }
        // There first, so its scale is that screen's.
        let _ = SetWindowPos(h, None, middle.x, middle.y, 0, 0, SWP_NOZORDER | SWP_NOSIZE | SWP_NOACTIVATE);
        st.s = GetDpiForWindow(h).max(96) as f32 / 96.;
        st.build(h);
        st.arrange(h, middle);
        st.tell(h, Event::Open);
        SetWindowLongPtrW(h, GWLP_USERDATA, lp.0);
        let first = if st.card.fields.is_empty() { IDOK.0 } else { FIELD };
        if let Ok(c) = GetDlgItem(Some(h), first) { let _ = SetFocus(Some(c)); }
        return 0;
    }
    let st = GetWindowLongPtrW(h, GWLP_USERDATA) as *mut State;
    if st.is_null() {
        return 0;
    }
    let st = &mut *st;
    let own = st.draw.is_some();
    let answer = |v: isize| { SetWindowLongPtrW(h, WINDOW_LONG_PTR_INDEX(0), v); 1 };
    match msg {
        WM_COMMAND => {
            let (id, what) = ((wp.0 & 0xffff) as i32, (wp.0 >> 16) as u32);
            if (FIELD..FIELD + st.card.fields.len() as i32).contains(&id) {
                match what {
                    EN_CHANGE => st.tell(h, Event::Edit(id)),
                    EN_SETFOCUS | EN_KILLFOCUS => { let _ = InvalidateRect(Some(h), None, true); }
                    _ => return 0,
                }
            } else if id == IDCANCEL.0 {
                let _ = EndDialog(h, 0);
            } else if (id == IDOK.0 || id == EXTRA) && what == BN_CLICKED {
                st.tell(h, Event::Press(id));
            } else {
                return 0;
            }
            1
        }
        WM_TIMER => { st.tell(h, Event::Timer); 1 }
        WM_NCHITTEST => answer(HTCAPTION as isize),
        WM_DPICHANGED => {
            st.s = (wp.0 & 0xffff) as f32 / 96.;
            let r = &*(lp.0 as *const RECT);
            st.arrange(h, POINT { x: (r.left + r.right) / 2, y: (r.top + r.bottom) / 2 });
            1
        }
        WM_ERASEBKGND if own => st.surface(h, HDC(wp.0 as _)) as isize,
        WM_CTLCOLORDLG if own => st.brushes[0].0 as isize,
        WM_CTLCOLORSTATIC | WM_CTLCOLOREDIT | WM_CTLCOLORBTN if own => {
            let dc = HDC(wp.0 as _);
            let id = GetDlgCtrlID(HWND(lp.0 as _));
            // A field that is switched off asks as if it were a label.
            let field = (FIELD..FIELD + st.card.fields.len() as i32).contains(&id);
            let quiet = matches!(id, BODY | NOTE) || id >= HINT || (field && msg == WM_CTLCOLORSTATIC);
            let back = if field { st.field } else { st.back };
            SetBkColor(dc, colorref(back));
            SetTextColor(dc, colorref(if quiet { back.mix(Rgba(st.th.text.0, st.th.text.1, st.th.text.2, 1.), 0.72) } else { st.th.text }));
            st.brushes[field as usize].0 as isize
        }
        WM_NOTIFY if own => {
            let n = &*(lp.0 as *const NMHDR);
            if n.code != NM_CUSTOMDRAW { return 0; }
            let d = &*(lp.0 as *const NMCUSTOMDRAW);
            if d.dwDrawStage != CDDS_PREPAINT { return 0; }
            if st.button(d) { answer(CDRF_SKIPDEFAULT as isize) } else { 0 }
        }
        _ => 0,
    }
}
