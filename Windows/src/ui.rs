//! What the pill and Settings share: a glass window, its clickable areas, hover and press.

pub mod reader;

use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Direct2D::Common::D2D_RECT_F;
use windows::Win32::UI::Controls::*;
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::gfx::{Gfx, Layer};
use crate::util::{pcw, wide};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Act {
    // The pill.
    Allow, Always, Deny,
    Talk, Mute, EndCall,
    Pause, Resume, Discard, Stop,
    /// Goes on with another AI once the allowance of this one ran out.
    CarryOn,
    /// The words beside the mark: a click types, a drag moves the pill.
    Composer,
    Field, Send, Add, Detach, Background, MoveBehind, TypeMessage, Next, ClearHint, Setup,
    Fold, Menu,
    Close,
    // The row. Each number is a place in it, from 0.
    NewFlick, Turn(u8), HangUp(u8), StopFlick(u8), CloseFlick(u8),
    Grip,
    Body,
    // The Settings box.
    Back, Page(u8), Option(u32), Model, Effort, Room,
    NewRoutine, NewNote, ViewNote(usize), ForgetNote(usize),
    // Setting up: the main button, the examples at the end, and going straight to the pill.
    SetupAgent, SetupDone, Try(u8),
}

impl Act {
    pub fn header(self) -> bool {
        matches!(self, Act::Back | Act::Page(1..=4) | Act::Option(418))
    }

    /// The parts that move the pill when dragged. Controls never do, so a hand that moves
    /// while pressing one still presses it.
    pub fn moves(self, empty_field: bool) -> bool {
        matches!(self, Act::Grip | Act::Composer | Act::Body) || (self == Act::Field && empty_field)
    }
}

#[derive(Clone, Debug)]
pub struct Hit {
    pub act: Act,
    pub r: D2D_RECT_F,
    pub tip: String,
    pub enabled: bool,
}

fn pointer() -> POINT {
    let mut p = POINT::default();
    unsafe { let _ = GetCursorPos(&mut p); }
    p
}

impl Hit {
    // The accessible name also serves as the hint for icon-only controls.
    fn hint(&self) -> String {
        if matches!(self.act, Act::Body | Act::Field | Act::Option(_) | Act::Page(_) | Act::SetupDone | Act::SetupAgent | Act::Try(_) | Act::Effort | Act::Room | Act::NewRoutine | Act::NewNote) {
            String::new()
        } else { self.tip.clone() }
    }
}

pub struct Win {
    reader: std::sync::Arc<std::sync::RwLock<reader::View>>,
    pub question: Option<String>,
    pub body_clip: Option<(f32, f32)>,
    pub hwnd: HWND,
    pub layer: Option<Layer>,
    pub hits: Vec<Hit>,
    pub hover: Option<Act>,
    pub pressed: Option<Act>,
    pub focus: Option<usize>,
    pub keyboard: bool,
    /// Where the pointer was when a key moved the focus. Windows reports a still pointer as moved whenever a window comes
    /// up under it, and only one that really moved takes over from the keyboard.
    resting: POINT,
    pub shown: bool,
    pub tip: HWND,
    tip_text: Vec<u16>,
    tip_now: String,
    /// Tooltips are useful while pointing, but must leave the pill clear once it owns the keyboard.
    tip_enabled: bool,
    /// Above other windows. Settings is an ordinary window.
    pub top: bool,
    /// The still window the shape lives on, when it is larger than the shape, and where the shape is. On the screen.
    canvas: Option<RECT>,
    seat: RECT,
}

impl Win {
    pub fn new(hwnd: HWND, gfx: &Gfx) -> Win {
        let layer = Layer::new(gfx, hwnd).map_err(|e| crate::util::log(&format!("layer: {e}"))).ok();
        let tip = unsafe {
            CreateWindowExW(WS_EX_TOPMOST, TOOLTIPS_CLASSW, None, WINDOW_STYLE(TTS_NOPREFIX | TTS_ALWAYSTIP), CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, Some(hwnd), None, None, None)
                .unwrap_or_default()
        };
        let mut w = Win { reader: Default::default(), question: None, body_clip: None, hwnd, layer, hits: vec![], hover: None, pressed: None, focus: None, keyboard: false, resting: POINT::default(), shown: false, tip, tip_text: wide(""), tip_now: String::new(), tip_enabled: true, top: true, canvas: None, seat: RECT::default() };
        w.add_tool();
        w
    }

    fn tool(&mut self) -> TTTOOLINFOW {
        let mut r = RECT::default();
        unsafe {
            let _ = GetClientRect(self.hwnd, &mut r);
        }
        TTTOOLINFOW {
            cbSize: std::mem::size_of::<TTTOOLINFOW>() as u32,
            uFlags: TTF_SUBCLASS,
            hwnd: self.hwnd,
            uId: 1,
            rect: r,
            lpszText: windows::core::PWSTR(self.tip_text.as_mut_ptr()),
            ..Default::default()
        }
    }
    fn add_tool(&mut self) {
        let t = self.tool();
        unsafe {
            SendMessageW(self.tip, TTM_ADDTOOLW, None, Some(LPARAM(&t as *const _ as isize)));
            SendMessageW(self.tip, TTM_SETMAXTIPWIDTH, None, Some(LPARAM(360)));
            for delay in [TTDT_INITIAL, TTDT_RESHOW] {
                SendMessageW(self.tip, TTM_SETDELAYTIME, Some(WPARAM(delay as usize)), Some(LPARAM(1500)));
            }
        }
    }

    pub fn scale(&self) -> f32 {
        unsafe { GetDpiForWindow(self.hwnd) as f32 / 96.0 }.max(1.0)
    }

    pub fn at(&self, x: f32, y: f32) -> Option<&Hit> {
        self.hits.iter().rev().find(|h| x >= h.r.left && x < h.r.right && y >= h.r.top && y < h.r.bottom
            && (h.act.header() || self.body_clip.is_none_or(|(top, bottom)| y >= top && y < bottom)))
    }

    /// Updates hover. Returns true when it changed.
    pub fn track(&mut self, x: f32, y: f32) -> bool {
        let now = self.at(x, y).filter(|h| h.enabled).map(|h| (h.act, h.hint()));
        let act = now.as_ref().map(|n| n.0);
        let text = now.map(|n| n.1).unwrap_or_default();
        if act == self.hover && text == self.tip_now {
            return false;
        }
        self.hover = act;
        if pointer() != self.resting { self.keyboard = false; }
        self.set_tip(text);
        true
    }

    /// Takes a new layout. Buttons can change under a pointer that isn't moving, so the hint
    /// follows the button it belongs to and goes away with it.
    pub fn set_hits(&mut self, hits: Vec<Hit>) {
        // Redrawing a page must not make the user's focus jump to a different
        // control. Keep the selected action when it is still present.
        let old_focus = self.focused();
        self.hits = hits;
        self.focus = old_focus.and_then(|act| self.focusable().position(|candidate| candidate == act));
        self.describe(false);
        let Some(act) = self.hover else { return };
        let tip = self.hits.iter().find(|h| h.enabled && h.act == act).map(|h| h.hint());
        if tip.is_none() {
            self.hover = None;
        }
        let tip = tip.unwrap_or_default();
        if tip != self.tip_now {
            self.set_tip(tip);
        }
    }

    fn set_tip(&mut self, text: String) {
        self.tip_text = wide(&text);
        let mut t = self.tool();
        unsafe {
            SendMessageW(self.tip, TTM_ACTIVATE, Some(WPARAM(0)), None);
            SendMessageW(self.tip, TTM_NEWTOOLRECTW, None, Some(LPARAM(&t as *const _ as isize)));
            t.lpszText = windows::core::PWSTR(self.tip_text.as_mut_ptr());
            SendMessageW(self.tip, TTM_UPDATETIPTEXTW, None, Some(LPARAM(&t as *const _ as isize)));
            if self.tip_enabled && !text.is_empty() {
                SendMessageW(self.tip, TTM_ACTIVATE, Some(WPARAM(1)), None);
            }
        }
        self.tip_now = text;
    }

    pub fn tips(&mut self, enabled: bool) {
        if self.tip_enabled == enabled { return; }
        self.tip_enabled = enabled;
        unsafe {
            if !enabled { SendMessageW(self.tip, TTM_POP, None, None); }
            SendMessageW(self.tip, TTM_ACTIVATE, Some(WPARAM((enabled && !self.tip_now.is_empty()) as usize)), None);
        }
    }

    pub fn focused(&self) -> Option<Act> {
        if !self.keyboard {
            return None;
        }
        self.focus.and_then(|i| self.focusable().nth(i))
    }
    fn by_key(&mut self) {
        self.keyboard = true;
        self.resting = pointer();
    }
    fn focusable(&self) -> impl Iterator<Item = Act> + '_ {
        self.hits.iter().filter(|h| h.enabled && !matches!(h.act, Act::Grip | Act::Body | Act::Composer | Act::Field)).map(|h| h.act)
    }
    pub fn focus_action(&mut self, act: Act) {
        let index = self.focusable().position(|a| a == act);
        self.by_key();
        self.focus = index;
    }

    /// Tab and Shift+Tab move a visible focus ring across the buttons.
    pub fn tab(&mut self, back: bool) {
        let n = self.focusable().count();
        if n == 0 {
            return;
        }
        self.by_key();
        self.focus = Some(match (self.focus, back) {
            (None, false) => 0,
            (None, true) => n - 1,
            (Some(i), false) => (i + 1) % n,
            (Some(i), true) => (i + n - 1) % n,
        });
    }

    /// Moves keyboard focus among the visible controls. Settings uses this for
    /// arrow keys while Tab keeps its usual cross-platform behavior.
    pub fn focus_step(&mut self, delta: isize) {
        let n = self.focusable().count();
        if n == 0 {
            self.focus = None;
            return;
        }
        self.by_key();
        self.focus = Some(match self.focus {
            None if delta < 0 => n - 1,
            None => 0,
            Some(i) => (i as isize + delta).clamp(0, n as isize - 1) as usize,
        });
    }

    /// Places keyboard focus at the first or last visible control.
    pub fn focus_edge(&mut self, end: bool) {
        let n = self.focusable().count();
        if n == 0 {
            self.focus = None;
            return;
        }
        self.by_key();
        self.focus = Some(if end { n - 1 } else { 0 });
    }

    /// Gives the shape a place on a still canvas. The window itself moves only if the place isn't on it, or `roam`, the
    /// room it may need later, isn't. Returns the place on the canvas, the canvas's size and whether it moved.
    pub fn sit(&mut self, to: RECT, roam: RECT) -> ((i32, i32), (i32, i32), bool) {
        let s = self.scale();
        // A spring goes a little past its end, and an entrance starts a little away from it.
        let (px, py) = ((26.0 * s) as i32, (64.0 * s) as i32);
        let need = RECT { left: to.left.min(roam.left) - px, top: to.top.min(roam.top) - py, right: to.right.max(roam.right) + px, bottom: to.bottom.max(roam.bottom) + py };
        let fits = |c: &RECT| c.left <= need.left && c.top <= need.top && c.right >= need.right && c.bottom >= need.bottom;
        let moved = !self.canvas.as_ref().is_some_and(fits);
        let c = if moved { need } else { self.canvas.unwrap_or(need) };
        self.canvas = Some(c);
        self.seat = to;
        if moved {
            unsafe {
                // Right after a frame, so the window and what is on it change in the same one.
                if self.shown { let _ = windows::Win32::Graphics::Dwm::DwmFlush(); }
                let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), c.left, c.top, c.right - c.left, c.bottom - c.top, SWP_NOACTIVATE);
            }
        }
        ((to.left - c.left, to.top - c.top), (c.right - c.left, c.bottom - c.top), moved)
    }

    pub fn show(&self) {
        unsafe {
            let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
        }
    }

    /// Only this part of the canvas is there for the pointer and for other windows.
    pub fn cut(&self, parts: &[RECT]) {
        let Some(c) = self.canvas else { return };
        let mut all: Option<RECT> = None;
        for p in parts {
            all = Some(all.map_or(*p, |a| RECT { left: a.left.min(p.left), top: a.top.min(p.top), right: a.right.max(p.right), bottom: a.bottom.max(p.bottom) }));
        }
        let Some(a) = all else { return };
        unsafe {
            let rgn = windows::Win32::Graphics::Gdi::CreateRectRgn(a.left - c.left, a.top - c.top, a.right - c.left, a.bottom - c.top);
            // Asked to redraw, or the desktop can go on showing the old part and leave the shape out.
            let _ = windows::Win32::Graphics::Gdi::SetWindowRgn(self.hwnd, Some(rgn), true);
        }
    }

    /// The whole canvas may be drawn on, while something comes or goes.
    pub fn uncut(&self) {
        if let Some(c) = self.canvas { self.cut(&[c]); }
    }

    /// No part of the window is cut away while it is moved: Windows would leave the cut where it was, and the shape out of it.
    pub fn whole(&self) {
        unsafe { let _ = windows::Win32::Graphics::Gdi::SetWindowRgn(self.hwnd, None, true); }
    }

    /// A point on the screen, seen from the shape's own corner.
    pub fn from_screen(&self, x: i32, y: i32) -> POINT {
        let r = self.rect();
        POINT { x: x - r.left, y: y - r.top }
    }
    /// How far the shape's corner is from the window's.
    pub fn inset(&self) -> (i32, i32) {
        self.canvas.map_or((0, 0), |c| (self.seat.left - c.left, self.seat.top - c.top))
    }

    /// Moves and sizes the window in pixels without activating it.
    pub fn place(&mut self, x: i32, y: i32, w: i32, h: i32, show: bool) {
        if let Some(c) = self.canvas.as_mut() {
            // Only `sit` changes its size. Here the canvas goes along with it.
            let (dx, dy) = (x - self.seat.left, y - self.seat.top);
            *c = RECT { left: c.left + dx, top: c.top + dy, right: c.right + dx, bottom: c.bottom + dy };
            self.seat = RECT { left: x, top: y, right: x + w, bottom: y + h };
            unsafe {
                let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), c.left, c.top, 0, 0, SWP_NOACTIVATE | SWP_NOSIZE | if show { SWP_SHOWWINDOW } else { SET_WINDOW_POS_FLAGS(0) });
            }
            return;
        }
        unsafe {
            let flags = SWP_NOACTIVATE | if show { SWP_SHOWWINDOW } else { SET_WINDOW_POS_FLAGS(0) };
            let _ = SetWindowPos(self.hwnd, self.top.then_some(HWND_TOPMOST), x, y, w, h, if self.top { flags } else { flags | SWP_NOZORDER });
        }
    }

    pub fn rect(&self) -> RECT {
        if self.canvas.is_some() { return self.seat; }
        let mut r = RECT::default();
        unsafe {
            let _ = GetWindowRect(self.hwnd, &mut r);
        }
        r
    }
}

pub fn class(name: &str, proc_: WNDPROC, dbl: bool) -> Vec<u16> {
    let n = wide(name);
    unsafe {
        let hinst = windows::Win32::System::LibraryLoader::GetModuleHandleW(None).unwrap_or_default();
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            style: if dbl { CS_DBLCLKS } else { WNDCLASS_STYLES(0) },
            lpfnWndProc: proc_,
            hInstance: hinst.into(),
            hCursor: LoadCursorW(None, IDC_ARROW).unwrap_or_default(),
            hIcon: LoadIconW(Some(hinst.into()), windows::core::PCWSTR(1 as _)).unwrap_or_default(),
            lpszClassName: pcw(&n),
            ..Default::default()
        };
        RegisterClassExW(&wc);
    }
    n
}
