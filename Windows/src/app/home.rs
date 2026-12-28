//! The window. Flick is an app like any other here: it opens from Start, stays on the taskbar, and closes with its ×.
//! What you asked and what came of it is in the middle, and the bar along the bottom is the pill itself, at the
//! window's width. The pill only comes out on its own while Flick works in another app, or for the shortcut.

use super::*;
use crate::gfx::{rect, Align};
use crate::theme::{text_font, Rgba};
use crate::ui::Hit;
use windows::Win32::Graphics::Direct2D::D2D1_ANTIALIAS_MODE_PER_PRIMITIVE;
use windows::Win32::Graphics::Dwm::*;
use windows::Win32::UI::HiDpi::{GetDpiForWindow, GetSystemMetricsForDpi};
use windows::Win32::Graphics::DirectWrite::*;

const TEXT: f32 = 15.0;
/// The column, and the room at its sides and below the bar.
const COLUMN: f32 = 700.0;
const SIDE: f32 = 24.0;
const FOOT: f32 = 20.0;
/// The top of the window, which moves it, with the buttons every window has at its right.
const HEAD: f32 = 44.0;
const KEY: f32 = 46.0;
const DOCK: f32 = 24.0;
/// The window's height with only the bar in it, and with a talk above the bar.
const SHORT: f32 = 220.0;
const TALL: f32 = 560.0;

/// The menu words, where each starts and how wide it is to the pointer. They stop short of the buttons on the right.
const BAR: [(&str, f32, f32); 5] = [("File", 74.0, 36.0), ("Edit", 116.0, 38.0), ("View", 160.0, 43.0), ("Window", 208.0, 62.0), ("Help", 276.0, 42.0)];
fn words_shown(width: f32) -> &'static [(&'static str, f32, f32)] {
    let room = width - (3.0 * KEY + 8.0 + 3.0 * 38.0);
    &BAR[..BAR.iter().take_while(|(_, x, w)| x + w <= room).count()]
}

/// Things to start with. Each one works on any PC, and none of them changes anything that matters.
pub(super) const EXAMPLES: [(char, &str); 3] = [
    ('\u{E8A5}', "Write a shopping list in Notepad"),
    ('\u{E767}', "Turn the sound down to 20"),
    ('\u{E8B7}', "What’s filling up my Downloads?"),
];

/// The window, and which of its own three buttons the pointer is on (low half) or holds (high half): 1 to 3 from the left.
static WINDOW: std::sync::atomic::AtomicIsize = std::sync::atomic::AtomicIsize::new(0);
static KEYS: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
use std::sync::atomic::Ordering::Relaxed;

/// The window has no bar of Windows' own. What Windows asks about the frame is answered here without the app, which may be
/// in the middle of something, so the window can always be moved, sized and closed.
pub(super) unsafe fn frame(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> Option<LRESULT> {
    if hwnd.0 as isize != WINDOW.load(Relaxed) { return None; }
    let which = |at: usize| match at as u32 { HTMINBUTTON => 1, HTMAXBUTTON => 2, HTCLOSE => 3, _ => 0u32 };
    let set = |v: u32| {
        if KEYS.swap(v, Relaxed) != v { with(|a| a.draw_home()); }
    };
    match msg {
        WM_NCCALCSIZE if wp.0 != 0 => {
            let r = &mut (*(lp.0 as *mut NCCALCSIZE_PARAMS)).rgrc[0];
            let top = r.top;
            let out = DefWindowProcW(hwnd, msg, wp, lp);
            r.top = top;
            if IsZoomed(hwnd).as_bool() {
                let dpi = GetDpiForWindow(hwnd);
                r.top += GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) + GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
            }
            Some(out)
        }
        WM_NCHITTEST => {
            let out = DefWindowProcW(hwnd, msg, wp, lp);
            if out.0 as u32 != HTCLIENT { return Some(out); }
            let (x, y) = xy(lp);
            let mut p = POINT { x: x as i32, y: y as i32 };
            let _ = ScreenToClient(hwnd, &mut p);
            let mut r = RECT::default();
            let _ = GetClientRect(hwnd, &mut r);
            let s = GetDpiForWindow(hwnd) as f32 / 96.0;
            let (x, y) = (p.x as f32 / s, p.y as f32 / s);
            let right = r.right as f32 / s - x;
            Some(LRESULT(if y >= HEAD { HTCLIENT }
                else if y < 5.0 && !IsZoomed(hwnd).as_bool() { HTTOP }
                else if right <= KEY && y < 34.0 { HTCLOSE }
                else if right <= 2.0 * KEY && y < 34.0 { HTMAXBUTTON }
                else if right <= 3.0 * KEY && y < 34.0 { HTMINBUTTON }
                else if y < 34.0 && words_shown(r.right as f32 / s).iter().any(|&(_, at, w)| x >= at && x < at + w) { HTCLIENT }
                else if right > 3.0 * KEY + 8.0 && right <= 3.0 * KEY + 8.0 + 3.0 * 38.0 { HTCLIENT }
                else { HTCAPTION } as isize))
        }
        WM_NCMOUSEMOVE => {
            let mut t = TRACKMOUSEEVENT { cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32, dwFlags: TME_LEAVE | TME_NONCLIENT, hwndTrack: hwnd, dwHoverTime: 0 };
            let _ = TrackMouseEvent(&mut t);
            set(which(wp.0) | KEYS.load(Relaxed) & 0xF0);
            (which(wp.0) > 0).then_some(LRESULT(0))
        }
        WM_NCMOUSELEAVE => { set(0); None }
        WM_NCLBUTTONDOWN | WM_NCLBUTTONDBLCLK if which(wp.0) > 0 => { set(which(wp.0) | which(wp.0) << 4); Some(LRESULT(0)) }
        WM_NCLBUTTONUP if which(wp.0) > 0 => {
            let held = KEYS.load(Relaxed) >> 4;
            set(which(wp.0));
            if held == which(wp.0) {
                let _ = match held {
                    1 => PostMessageW(Some(hwnd), WM_SYSCOMMAND, WPARAM(SC_MINIMIZE as usize), LPARAM(0)),
                    2 => PostMessageW(Some(hwnd), WM_SYSCOMMAND, WPARAM(if IsZoomed(hwnd).as_bool() { SC_RESTORE } else { SC_MAXIMIZE } as usize), LPARAM(0)),
                    _ => PostMessageW(Some(hwnd), WM_CLOSE, WPARAM(0), LPARAM(0)),
                };
            }
            Some(LRESULT(0))
        }
        _ => None,
    }
}

struct Said {
    /// Which request it is, by when it began.
    key: f64,
    you: String,
    flick: String,
    help: bool,
    /// When each of the two came, for how they come in.
    at: f64,
    answered: f64,
}

pub(super) struct Home {
    pub win: Win,
    said: Vec<Said>,
    /// Whether the window was made tall for the talk, and if so: the height and top it was given, and the top it had.
    tall: bool,
    grown: Option<(i32, i32, i32)>,
    /// How far the talk is scrolled, and where to.
    scroll: f32,
    goal: f32,
    most: f32,
    /// It stays with the newest words until you scroll away from them.
    stuck: bool,
    /// The height the bar has on its way to the one it needs.
    bar: f32,
    opened: f64,
    step: (String, f64),
    /// How often it is drawn again just now, in milliseconds; 0 is not at all.
    ticking: u32,
    stepped: f64,
    /// 0 with the bar in the middle, 1 with it at the foot.
    drop: f32,
    /// The burst: where it is on its way to, how strong, when it was last pressed, and the words' length then.
    sun: (f32, f32, f32, f32),
    beat: f64,
    typed: usize,
    looks: u8,
}

impl Home {
    pub fn lines(&self) -> usize { self.said.len() }
}

/// The colours of the window: the website's sky, and ink on it.
fn sky(th: &Theme, y: f32) -> Rgba {
    if th.high_contrast { return th.solid_fill; }
    let (a, b, c) = if th.dark { (0x10143A, 0x0D1B3F, 0x0A2647) } else { (0xD5DAFF, 0xCFE5FF, 0xBFE6FF) };
    let (a, b, c) = (Rgba::hex(a, 1.0), Rgba::hex(b, 1.0), Rgba::hex(c, 1.0));
    if y < 0.5 { a.mix(b, y * 2.0) } else { b.mix(c, y * 2.0 - 1.0) }
}
fn dressed(th: &Theme, hue: usize) -> Theme {
    let mut t = *th;
    if !t.high_contrast {
        t.accent = Rgba::hex(if t.dark { 0x3D74FF } else { 0x1F46E8 }, 1.0);
        t.signal = if t.dark { Rgba::hex(0x8FDCFF, 1.0) } else { t.accent };
        if !t.dark { t.text = Rgba::hex(0x06183A, 1.0); }
    }
    if hue > 0 { pill::own(&t, hue) } else { t }
}

/// From 0 to 1 in `long` seconds, quick at first and soft at the end.
fn ease(since: f64, long: f64) -> f32 {
    let t = ((now() - since) / long).clamp(0.0, 1.0) as f32;
    1.0 - (1.0 - t).powi(4)
}

/// The taskbar-open affordance stays easy to find, then settles into the quiet
/// header used by the Mac version. Hover, keyboard focus and reduced-motion
/// users always get the full-strength control.
fn settings_opacity(age: f64, hot: bool, reduced_motion: bool) -> f32 {
    const FLOOR: f32 = 0.18;
    if hot || reduced_motion || age <= 5.0 { return 1.0; }
    let t = ((age - 5.0) / 0.8).clamp(0.0, 1.0) as f32;
    let smooth = t * t * (3.0 - 2.0 * t);
    1.0 - (1.0 - FLOOR) * smooth
}

pub(super) fn create(gfx: &Gfx, class: &[u16]) -> Home {
    let hwnd = unsafe {
        CreateWindowExW(WS_EX_APPWINDOW | WS_EX_NOREDIRECTIONBITMAP, pcw(class), w!("Flick"), WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT, 10, 10, None, None, Some(hinstance()), None).unwrap_or_default()
    };
    let mut win = Win::new(hwnd, gfx);
    win.top = false;
    if let Some(l) = &win.layer { l.framed(hwnd); }
    WINDOW.store(hwnd.0 as isize, Relaxed);
    unsafe { let _ = SetWindowPos(hwnd, None, 0, 0, 0, 0, SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE); }
    Home { win, said: vec![], tall: false, grown: None, scroll: 0.0, goal: 0.0, most: 0.0, stuck: true, bar: 0.0, opened: 0.0, step: Default::default(), ticking: 0, stepped: 0.0, drop: 0.0, sun: (0.0, 0.0, 0.0, 0.0), beat: 0.0, typed: 0, looks: 0 }
}

impl App {
    pub(super) fn home_open(&self) -> bool {
        self.home.win.shown && unsafe { !IsIconic(self.home.win.hwnd).as_bool() }
    }
    /// The window is in front, so it is where Flick is.
    pub(super) fn homed(&self) -> bool {
        self.home_open() && unsafe { GetForegroundWindow() } == self.home.win.hwnd
    }
    /// The same, or it will be in a moment: something of Flick's own is in front of it.
    pub(super) fn home_near(&self) -> bool {
        self.home_open() && {
            let fg = unsafe { GetForegroundWindow() };
            fg != self.pill.hwnd && self.ours(fg)
        }
    }

    pub(super) fn show_home(&mut self, forward: bool) {
        let h = self.home.win.hwnd;
        let fresh = !self.home.win.shown;
        let reopening = fresh || unsafe { IsIconic(h).as_bool() || !IsWindowVisible(h).as_bool() };
        unsafe {
            if forward {
                let fg = GetForegroundWindow();
                if !self.ours(fg) { self.came_from(fg); }
            }
            self.home_frame();
            if fresh {
                let s = self.home.win.scale();
                let wa = self.work_area();
                // Opening Flick from the taskbar should feel like the Mac pill
                // becoming an app window, rather than a second full-screen
                // welcome page. Keep the normal app frame and taskbar entry,
                // but give the compact composer the room it actually needs.
                let (w, hh) = (((620.0 * s) as i32).min(wa.right - wa.left - 40), ((SHORT * s) as i32).min(wa.bottom - wa.top - 40));
                let _ = SetWindowPos(h, None, (wa.left + wa.right - w) / 2, (wa.top + wa.bottom - hh) / 2, w, hh, SWP_NOZORDER | SWP_NOACTIVATE);
            }
            if reopening {
                self.home.opened = now();
            }
            self.home.win.shown = true;
            if !forward {
                let _ = ShowWindow(h, SW_SHOWMINNOACTIVE);
                return;
            }
            // The first picture is there before the window is.
            self.draw_home();
            let _ = ShowWindow(h, if IsIconic(h).as_bool() { SW_RESTORE } else { SW_SHOW });
            let _ = SetForegroundWindow(h);
            if GetForegroundWindow() != h { crate::desktop::bring(h); }
            let _ = SetFocus(Some(h));
            // The window's own messages can't be answered while this runs, so it is looked at again right after.
            SetTimer(Some(self.host), T_FACE, 40, None);
        }
        self.draw_home();
    }

    /// The frame Windows draws takes the theme's colour, so the window is one surface.
    pub(super) fn home_frame(&self) {
        unsafe {
            let h = self.home.win.hwnd;
            let dark = windows::core::BOOL(self.theme.dark as i32);
            let _ = DwmSetWindowAttribute(h, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark as *const _ as _, 4);
            let g = sky(&self.theme, 0.0);
            let colour = (g.0 * 255.0).round() as u32 | ((g.1 * 255.0).round() as u32) << 8 | ((g.2 * 255.0).round() as u32) << 16;
            let _ = DwmSetWindowAttribute(h, DWMWA_CAPTION_COLOR, &colour as *const _ as _, 4);
        }
    }

    /// The app you were in is the one a request is about.
    fn came_from(&mut self, h: HWND) {
        let named = unsafe { IsWindow(Some(h)).as_bool() && IsWindowVisible(h).as_bool() && GetWindowTextLengthW(h) > 0 };
        if named && !self.ours(h) && !self.st.busy {
            self.front = h;
            self.st.focus = crate::desktop::app_name(h);
        }
    }

    /// Puts Flick in one place: the window while it is in front, and otherwise the pill, while there is something to see.
    pub(super) fn face(&mut self) {
        // On a busy PC another window can take a while to get out of the way, so it looks a few times.
        self.home.looks = self.home.looks.saturating_sub(1);
        unsafe { if self.home.looks == 0 { let _ = KillTimer(Some(self.host), T_FACE); } else { SetTimer(Some(self.host), T_FACE, 220, None); } }
        if self.homed() {
            if self.pill_visible {
                self.pill_visible = false;
                self.pill_over = false;
                self.near = false;
                self.sync_escape();
                // It leaves the way it always does.
                if let Some(l) = &self.pill.layer { let _ = l.appear(&self.gfx, &self.theme, false, self.pill.scale()); }
                unsafe { SetTimer(Some(self.host), T_HIDE_PILL, if self.theme.reduced_motion { 1 } else { self.pill.layer.as_ref().map_or(1, |l| l.hide_ms()) }, None); }
                self.place_row(false);
            }
            self.st.unread = false;
            unsafe { let _ = CreateCaret(self.home.win.hwnd, None, 1, (20.0 * self.home.win.scale()) as i32); }
            self.blink();
        } else if self.home.win.shown && !self.home_near() && self.st.underway() && !self.pill_visible {
            self.present_pill();
        }
        self.refresh();
    }

    /// Follows the request: what was asked, and what came of it.
    fn note_talk(&mut self) {
        let st = &self.st;
        // A request gets its time again when the work on it really begins.
        if let Some(l) = self.home.said.last_mut().filter(|l| l.key != st.started && l.flick.is_empty() && l.you == st.question) { l.key = st.started; }
        if !st.question.is_empty() && self.home.said.last().is_none_or(|l| l.key != st.started) {
            self.home.said.push(Said { key: st.started, you: st.question.clone(), flick: String::new(), help: false, at: now(), answered: 0.0 });
            self.home.beat = now();
            if self.home.said.len() > 60 { self.home.said.remove(0); }
            self.home.stuck = true;
        }
        let words = if st.working() || st.question.is_empty() { "" } else { st.answer.trim() };
        let help = st.needs_help();
        if let Some(l) = self.home.said.last_mut().filter(|l| l.key == st.started && !words.is_empty() && l.flick != words) {
            (l.flick, l.help, l.answered) = (words.into(), help, now());
            self.home.stuck = true;
        }
        if self.home.step.0 != st.status { self.home.step = (st.status.clone(), now()); }
    }
    pub(super) fn clear_talk(&mut self) {
        self.home.said.clear();
        self.home.opened = now();
        self.home.sun.3 = 0.0;
        self.home.stuck = true;
    }

    /// Draws again in `ms`, for as long as something moves.
    fn tick_home(&mut self, ms: u32) {
        if self.home.ticking != ms {
            self.home.ticking = ms;
            unsafe { if ms == 0 { let _ = KillTimer(Some(self.host), T_HOME); } else { SetTimer(Some(self.host), T_HOME, ms, None); } }
        }
    }
    /// One step of what moves. Anything else that draws the window leaves the movement where it is.
    pub(super) fn home_step(&mut self) {
        if self.visiting || !self.home_open() { return self.tick_home(0); }
        self.paint_home(true);
    }
    pub(super) fn draw_home(&mut self) {
        if !self.visiting && self.home_open() {
            self.note_talk();
            self.fit_home();
            self.paint_home(false);
        }
    }

    /// Short while there is only the bar, and tall enough to read once something has been said.
    /// A height the person chose themselves is left alone.
    fn fit_home(&mut self) {
        let talking = !self.home.said.is_empty();
        if talking == self.home.tall { return; }
        let h = self.home.win.hwnd;
        unsafe {
            if IsZoomed(h).as_bool() || IsIconic(h).as_bool() { return; }
            let mut r = RECT::default();
            if GetWindowRect(h, &mut r).is_err() { return; }
            self.home.tall = talking;
            let (s, wa, now) = (self.home.win.scale(), self.work_area(), r.bottom - r.top);
            let (want, y) = if talking {
                let want = ((TALL * s) as i32).min(wa.bottom - wa.top - 40);
                if now >= want { return; }
                let y = r.top.min(wa.bottom - want - 20).max(wa.top);
                self.home.grown = Some((want, y, r.top));
                (want, y)
            } else {
                let Some((height, top, was)) = self.home.grown.take() else { return };
                if height != now { return; }
                (((SHORT * s) as i32).min(wa.bottom - wa.top - 40), if r.top == top { was } else { r.top })
            };
            let _ = SetWindowPos(h, None, r.left, y, r.right - r.left, want, SWP_NOZORDER | SWP_NOACTIVATE);
        }
    }

    fn paint_home(&mut self, step: bool) {
        self.note_talk();
        let mut r = RECT::default();
        unsafe { let _ = GetClientRect(self.home.win.hwnd, &mut r); }
        let (w, h) = (r.right, r.bottom);
        if w < 1 || h < 1 { return; }
        let s = self.home.win.scale();
        let (fw, fh) = (w as f32, h as f32);
        let theme = dressed(&self.theme, self.hue);
        let hc = theme.high_contrast;
        let still = theme.reduced_motion;
        let quiet = if hc { theme.text } else { theme.text.alpha(if theme.dark { 0.74 } else { 0.72 }) };
        let front = self.homed();
        let t0 = now();
        let dw = self.gfx.dwrite.clone();
        let measure = Painter { dc: None, dw: &dw, s };
        let empty_state = self.home.said.is_empty() && !self.st.underway();
        let col = ((if empty_state { 460.0 } else { COLUMN }) * s).min(fw - 2.0 * SIDE * s).max(200.0 * s);
        let left = ((fw - col) / 2.0).round();
        let reg = DWRITE_FONT_WEIGHT_NORMAL;
        let med = DWRITE_FONT_WEIGHT_MEDIUM;
        let head = HEAD * s;
        // How far something eases towards its place in one step, whatever the time between two.
        let pace = if step { ((t0 - std::mem::replace(&mut self.home.stepped, t0)) / 0.015).clamp(0.5, 5.0) as f32 } else { 0.0 };
        let toward = |k: f32| if still { 1.0 } else { 1.0 - (1.0 - k).powf(pace) };
        let near = |a: f32, b: f32, by: f32| if still || (a - b).abs() < by { b } else { a };

        // The bar: the pill at this width.
        let mut look = pill::Look { st: &self.st, th: &theme, ed: &self.ed, hover: self.home.win.hover, pressed: self.home.win.pressed, focus: self.home.win.focused(),
            writing: front, caret_on: self.caret_on, scroll: self.scroll, reply_scroll: 0.0, reply_limit: 0.0, now: t0, width: col / s, home: true };
        let mut field = Field::default();
        let (_, bar) = pill::pill(&measure, &look, 0.0, 0.0, &mut vec![], &mut field);
        let caret_top = field.caret.1 - field.y;
        if caret_top + field.line > field.h + 0.5 { look.scroll += caret_top + field.line - field.h; } else if caret_top < 0.0 { look.scroll += caret_top; }
        look.scroll = look.scroll.clamp(0.0, (field.content_h - field.h).max(0.0));
        let home = &mut self.home;
        let first = home.bar == 0.0;
        home.bar = if first { bar } else { near(home.bar + (bar - home.bar) * toward(0.26), bar, 0.5) };
        let empty = empty_state;
        let goal = if empty { 0.0 } else { 1.0 };
        home.drop = if first { goal } else { near(home.drop + (goal - home.drop) * toward(0.15), goal, 0.002) };

        let title = if col < 420.0 * s { 25.0 } else { 32.0 };
        let below = 18.0 * s;
        let rest = title * 1.4 * s + 22.0 * s + home.bar + below;
        let room = fh - head - FOOT * s;
        let sun = ((room - rest - 26.0 * s) / 2.0).min(124.0 * s);
        let sun = if sun < 46.0 * s { 0.0 } else { sun };
        let tall = rest + if sun > 0.0 { 2.0 * sun + 14.0 * s } else { 0.0 };
        let top = head + ((room - tall) / 2.0).max(0.0);
        let title_y = top + tall - rest;
        let mid = title_y + title * 1.4 * s + 22.0 * s;
        let foot = fh - FOOT * s - home.bar;
        let dock_y = if empty {
            // The empty state is the Mac-style pill, centred in the app window.
            // The shortcuts remain below it so the app is useful on first open
            // without turning into a large hero screen.
            ((head + foot - home.bar) * 0.5).round()
        } else {
            (mid + (foot - mid) * home.drop).round()
        };
        let dock = rect(left, dock_y, col, home.bar);

        // The talk.
        let view = rect(0.0, head, fw, (foot - 14.0 * s - head).max(1.0));
        let body = |t: &str, max: f32| {
            let l = measure.layout(t, text_font(), TEXT, reg, max, 0, false);
            if let Some(l) = &l { unsafe { let _ = l.SetLineSpacing(DWRITE_LINE_SPACING_METHOD_PROPORTIONAL, 1.16, 0.86); } }
            l
        };
        let mut y = 16.0 * s;
        let mut rows = vec![];
        let last = home.said.len().saturating_sub(1);
        let mut moving = home.drop != goal || home.bar != bar || !still && t0 - home.opened < 1.3;
        let working = look.st.working() && look.st.access.is_none();
        // While it works, the burst stands beside the last few things it did.
        let mut busy_at = None;
        for (i, t) in home.said.iter().enumerate() {
            let you = body(&t.you, col * 0.78 - 32.0 * s);
            let yh = you.as_ref().map_or(0.0, |l| Painter::text_size(l).1) + 21.0 * s;
            let y0 = y;
            y += yh + 18.0 * s;
            let said = if t.flick.is_empty() { None } else { body(&t.flick, col - if t.help { 30.0 * s } else { 6.0 * s }) };
            let y1 = y;
            if let Some(l) = &said { y += Painter::text_size(l).1 + 28.0 * s; }
            let mut steps: Vec<String> = if i == last && look.st.working() { look.st.trail.iter().rev().take(4).rev().cloned().collect() } else { vec![] };
            if steps.is_empty() && i == last && working { steps.push("On it…".into()); }
            if i == last && look.st.working() {
                let tall = (steps.len().max(1) as f32 * 26.0).max(56.0) * s;
                busy_at = Some(y1 + 28.0 * s);
                y += tall + 8.0 * s;
            }
            moving |= !still && (t0 - t.at < 0.45 || t.answered > 0.0 && t0 - t.answered < 0.45);
            rows.push((you, y0, yh, said, y1, steps));
        }
        moving |= !still && t0 - home.step.1 < 0.35;
        home.most = (y - (view.bottom - view.top)).max(0.0);
        if home.stuck { home.goal = home.most; }
        home.goal = home.goal.clamp(0.0, home.most);
        home.scroll = near(home.scroll + (home.goal - home.scroll) * toward(0.24), home.goal, 0.6);
        moving |= home.scroll != home.goal;
        let scroll = home.scroll.round();

        // The burst goes from the middle to the task it is working on, and away when that is done.
        let place = match busy_at {
            Some(y) if working => (left + 26.0 * s, view.top + y - scroll, 25.0 * s, 1.0),
            _ if empty => (fw / 2.0, title_y - 14.0 * s - sun, sun, 1.0),
            _ => (home.sun.0, home.sun.1, 0.0, 0.0),
        };
        if home.sun.3 < 0.02 || empty && home.drop < 0.01 { (home.sun.0, home.sun.1, home.sun.2) = (place.0, place.1, if place.3 > 0.0 { place.2 } else { 0.0 }); if empty { home.sun.3 = 1.0; } }
        let k = toward(0.17);
        for (now, to, by) in [(&mut home.sun.0, place.0, 0.4), (&mut home.sun.1, place.1, 0.4), (&mut home.sun.2, place.2, 0.3), (&mut home.sun.3, place.3, 0.01)] {
            *now = near(*now + (to - *now) * k, to, by);
            moving |= *now != to;
        }
        // It feels every letter.
        let typed = look.ed.string().len();
        if typed != home.typed { home.typed = typed; if empty && t0 - home.beat > 0.09 { home.beat = t0; } }
        let since = (t0 - home.beat) as f32;
        moving |= !still && since < 0.9 && home.sun.3 > 0.0;
        let press = if still || since > 0.9 { 0.0 } else { (since / 0.07).min(1.0) * (-5.5 * since).exp() };
        let turns = working && busy_at.is_some() && !still;
        let throb = if turns { 0.5 - 0.5 * ((t0 * 4.6).cos() as f32) } else { 0.0 };
        let burst = crate::burst::Burst { x: home.sun.0, y: home.sun.1, r: home.sun.2, grown: if still || !empty { 1.0 } else { ((t0 - home.opened) / 1.1).clamp(0.0, 1.0) as f32 },
            beat: press.max(throb * 0.55), turn: if turns { (t0 % 1000.0) as f32 * 0.9 } else { 0.0 }, alpha: home.sun.3 };
        let (opened, step_at) = (home.opened, home.step.1);
        let keys = KEYS.load(Relaxed);
        let zoomed = unsafe { IsZoomed(home.win.hwnd).as_bool() };

        let Some(layer) = home.win.layer.as_mut() else { return };
        let _ = layer.shape(&self.gfx, &self.theme, w, h, 0.0, 0, false);
        let (hover, pressed, focus) = (look.hover, look.pressed, look.focus);
        let mut hits: Vec<Hit> = vec![];
        let mut field = Field::default();
        let drawn = layer.draw(|dc| {
            let p = Painter { dc: Some(dc), dw: &dw, s };
            p.fill_down(rect(0.0, 0.0, fw, fh / 2.0 + 1.0), sky(&theme, 0.0), sky(&theme, 0.5));
            p.fill_down(rect(0.0, fh / 2.0, fw, fh / 2.0 + 1.0), sky(&theme, 0.5), sky(&theme, 1.0));

            unsafe { dc.PushAxisAlignedClip(&view, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE) };
            for (t, (you, y0, yh, said, y1, steps)) in home.said.iter().zip(&rows) {
                let top = view.top - scroll;
                if let Some(l) = you {
                    let k = if still { 1.0 } else { ease(t.at, 0.42) };
                    let bw = Painter::text_size(l).0 + 32.0 * s;
                    let r = rect(left + col - bw, top + y0 + (1.0 - k) * 34.0 * s, bw, *yh);
                    if hc { p.fill_round(r, 20.0 * s, theme.field); p.stroke_round(r, 20.0 * s, theme.text, s); }
                    else { p.fill_round_fade(r, 20.0 * s, Rgba::hex(0x1F46E8, k), Rgba::hex(0x2456FF, k)); }
                    p.draw_layout(l, r.left + 16.0 * s, r.top + 11.5 * s, if hc { theme.text } else { Rgba::hex(0xFFFFFF, k) });
                }
                if let Some(l) = said {
                    let k = if still { 1.0 } else { ease(t.answered, 0.45) };
                    let at = top + y1 + (1.0 - k) * 14.0 * s;
                    let mut x = left + 4.0 * s;
                    if t.help {
                        p.glyph('\u{E7BA}', 15.0, rect(x - 2.0 * s, at - 1.0 * s, 22.0 * s, 22.0 * s), theme.warning.alpha(k));
                        x += 26.0 * s;
                    }
                    p.draw_layout(l, x, at, theme.text.alpha(k));
                }
                let tall = steps.len() as f32 * 26.0 * s;
                let from = top + y1 + ((56.0 * s - tall) / 2.0).max(0.0);
                for (n, words) in steps.iter().enumerate() {
                    let newest = n + 1 == steps.len();
                    let k = if still || !newest { 1.0 } else { ease(step_at, 0.3) };
                    let r = rect(left + 66.0 * s + (1.0 - k) * 10.0 * s, from + n as f32 * 26.0 * s, col - 70.0 * s, 26.0 * s);
                    p.text(words, text_font(), 14.0, if newest { med } else { reg }, r, if newest { theme.text.alpha(k) } else { quiet }, Align::Left);
                }
            }
            if !empty && !hc { burst.draw(&p, Rgba::hex(0x06183A, 1.0)); }
            unsafe { dc.PopAxisAlignedClip() };
            // Words pass softly under both edges.
            let at = |y: f32| sky(&theme, y / fh);
            if !home.said.is_empty() {
                p.fill_down(rect(0.0, view.top, fw, 20.0 * s), at(view.top), at(view.top).alpha(0.0));
                p.fill_down(rect(0.0, view.bottom - 20.0 * s, fw, 20.0 * s), at(view.bottom).alpha(0.0), at(view.bottom));
            }

            // Empty Flick is intentionally just the pill. The Mac build has
            // no large welcome artwork or shortcut grid in this state.

            // The bar.
            let card = if hc { theme.solid_fill } else if theme.dark { Rgba::hex(0x1C2C55, 1.0) } else { Rgba::hex(0xFFFFFF, 1.0) };
            if !hc {
                for (grow, a) in [(14.0, 0.012), (10.0, 0.016), (6.0, 0.022), (3.0, 0.03)] {
                    p.fill_round(rect(dock.left - grow * s, dock.top - (grow - 5.0) * s, col + 2.0 * grow * s, dock.bottom - dock.top + (2.0 * grow - 2.0) * s), (DOCK + grow) * s, Rgba::hex(0x06183A, if theme.dark { a * 2.4 } else { a * 1.3 }));
                }
            }
            p.fill_round(dock, DOCK * s, card);
            if hc || theme.dark { p.stroke_round(dock, DOCK * s, if hc { theme.text } else { theme.stroke }, s); }
            unsafe { dc.PushAxisAlignedClip(&dock, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE) };
            pill::pill(&p, &look, left, dock.bottom - bar, &mut hits, &mut field);
            unsafe { dc.PopAxisAlignedClip() };

            // The top: what every window has, and what this one offers besides.
            for (n, g) in [(3u32, '\u{E8BB}'), (2, if zoomed { '\u{E923}' } else { '\u{E922}' }), (1, '\u{E921}')] {
                let r = rect(fw - (4 - n) as f32 * KEY * s, 0.0, KEY * s, 34.0 * s);
                let (over, down) = (keys & 15 == n, keys >> 4 == n && keys & 15 == n);
                let red = n == 3 && (over || down) && !hc;
                if red { p.fill_round(r, 0.0, Rgba::hex(if down { 0xD5473B } else { 0xC42B1C }, 1.0)); }
                else if over { p.fill_round(r, 0.0, theme.text.alpha(if down { 0.14 } else { 0.08 })); }
                p.glyph(g, 10.0, r, if red { Rgba::hex(0xFFFFFF, 1.0) } else { theme.text.alpha(if front { 1.0 } else { 0.6 }) });
            }
            p.text("Flick", text_font(), 13.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(18.0 * s, 0.0, 54.0 * s, 36.0 * s), theme.text.alpha(if front { 0.9 } else { 0.55 }), Align::Left);
            // The words along the top, as a Mac has them. Each opens its menu.
            for (n, &(label, at, wide)) in words_shown(fw / s).iter().enumerate() {
                let act = Act::Bar(n as u8);
                let r = rect(at * s, 4.0 * s, wide * s, 28.0 * s);
                let (over, down) = (hover == Some(act), pressed == Some(act));
                if over || down { p.fill_round(r, 6.0 * s, theme.text.alpha(if down { 0.16 } else { 0.09 })); }
                if focus == Some(act) { p.stroke_round(r, 6.0 * s, theme.signal, 2.0 * s); }
                p.text(label, text_font(), 12.0, DWRITE_FONT_WEIGHT_NORMAL, r, theme.text.alpha(if front { 0.72 } else { 0.45 }), Align::Center);
                hits.push(Hit { act, r, name: label.into(), tip: String::new(), enabled: true });
            }
            let mut x = fw - (3.0 * KEY + 8.0) * s;
            let fresh = !rows.is_empty() && !self.st.busy;
            for (act, g, tip, on) in [(Act::Menu, '\u{E712}', "More", true), (Act::OpenSettings, '\u{E713}', "Settings · Ctrl+,", true), (Act::NewChat, '\u{E70F}', "New chat · Ctrl+N", fresh)] {
                x -= 38.0 * s;
                if !on { continue; }
                let r = rect(x, 3.0 * s, 34.0 * s, 32.0 * s);
                let (over, down) = (hover == Some(act), pressed == Some(act));
                if over || down { p.fill_round(r, 16.0 * s, theme.text.alpha(if down { 0.16 } else { 0.09 })); }
                if focus == Some(act) { p.stroke_round(r, 16.0 * s, theme.signal, 2.0 * s); }
                let alpha = if act == Act::OpenSettings {
                    settings_opacity(t0 - opened, over || down || focus == Some(act), still)
                } else { 1.0 };
                p.glyph(g, 15.0, r, theme.text.alpha(alpha));
                hits.push(Hit { act, r, name: String::new(), tip: tip.into(), enabled: true });
            }
        });
        if let Err(e) = drawn { log(&format!("draw window: {e}")); }
        let settled = home.bar == bar && home.drop == goal;
        let _ = layer.beat(&self.gfx, field.dots.filter(|_| settled), s, theme.signal, still);
        self.scroll = look.scroll;
        if front { self.field = field; }
        for h in hits.iter_mut().filter(|h| h.name.is_empty()) { h.name = h.tip.split(" · ").next().unwrap_or_default().into(); }
        self.home.win.set_hits(hits);
        if front && !moving {
            let words = self.home.said.last().map(|l| l.flick.clone()).unwrap_or_default();
            crate::reader::show(self.home.win.hwnd, ("Flick".into(), words), &self.home.win.hits, self.home.win.focused());
            self.place_ime();
        }
        // Turning beside a task needs fewer pictures than moving does, and none while you are elsewhere.
        // A slow PC gets fewer, so that drawing never takes the turn of everything else.
        let took = ((now() - t0) * 1600.0) as u32;
        self.tick_home(if still { 0 } else if moving { took.clamp(15, 60) / 5 * 5 } else if turns && front { took.clamp(40, 120) / 10 * 10 } else { 0 });
        if front && self.pill_visible { unsafe { SetTimer(Some(self.host), T_FACE, 60, None); } }
        if !moving { self.dump_hits(); }
    }

    /// The window's own messages. Keys go on to where the pill's do.
    pub(super) fn home_window(&mut self, msg: u32, wp: WPARAM, lp: LPARAM) -> Option<LRESULT> {
        let hwnd = self.home.win.hwnd;
        let done = Some(LRESULT(0));
        match msg {
            WM_ERASEBKGND => Some(LRESULT(1)),
            WM_GETMINMAXINFO => {
                let s = self.home.win.scale();
                unsafe { (*(lp.0 as *mut MINMAXINFO)).ptMinTrackSize = POINT { x: (440.0 * s) as i32, y: (SHORT * s) as i32 }; }
                done
            }
            WM_SIZE => {
                if wp.0 as u32 != SIZE_MINIMIZED {
                    self.draw_home();
                }
                unsafe { SetTimer(Some(self.host), T_FACE, 40, None); }
                None
            }
            WM_DPICHANGED => {
                let r = unsafe { *(lp.0 as *const RECT) };
                unsafe { SetTimer(Some(self.host), T_FACE, 40, None); }
                self.home.win.place(r.left, r.top, r.right - r.left, r.bottom - r.top, false);
                self.draw_home();
                done
            }
            WM_ACTIVATE => {
                if (wp.0 & 0xFFFF) as u32 != WA_INACTIVE {
                    self.came_from(HWND(lp.0 as _));
                } else {
                    self.home.win.keyboard = false;
                    self.home.win.track(-1.0, -1.0);
                    unsafe {
                        let _ = KillTimer(Some(self.host), T_CARET);
                        let _ = DestroyCaret();
                    }
                }
                // Which window is in front is only sure a moment later.
                self.home.looks = 4;
                unsafe { SetTimer(Some(self.host), T_FACE, 90, None); }
                None
            }
            WM_SETCURSOR if (lp.0 & 0xFFFF) as u32 == HTCLIENT => {
                let mut p = POINT::default();
                unsafe {
                    let _ = GetCursorPos(&mut p);
                    let _ = ScreenToClient(hwnd, &mut p);
                    let c = match self.home.win.at(p.x as f32, p.y as f32).filter(|h| h.enabled).map(|h| h.act) { Some(Act::Field) => IDC_IBEAM, Some(Act::Body | Act::Composer) | None => IDC_ARROW, _ => IDC_HAND };
                    SetCursor(LoadCursorW(None, c).ok());
                }
                Some(LRESULT(1))
            }
            WM_MOUSEMOVE => {
                let (x, y) = xy(lp);
                unsafe {
                    let mut t = TRACKMOUSEEVENT { cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32, dwFlags: TME_LEAVE, hwndTrack: hwnd, dwHoverTime: 0 };
                    let _ = TrackMouseEvent(&mut t);
                }
                if self.selecting {
                    if let Some(i) = self.field_index(x, y) { self.ed.move_to(i, true); self.draw_home(); }
                } else if self.home.win.track(x, y) { self.draw_home(); }
                done
            }
            WM_MOUSELEAVE => { if self.home.win.track(-1.0, -1.0) { self.draw_home(); } done }
            WM_CAPTURECHANGED => { self.selecting = false; None }
            WM_LBUTTONDOWN | WM_LBUTTONDBLCLK => {
                let (x, y) = xy(lp);
                let hit = self.home.win.at(x, y).filter(|h| h.enabled).map(|h| (h.act, h.r));
                self.home.win.pressed = hit.map(|h| h.0);
                self.home.win.keyboard = false;
                self.press = hit.map(|(a, r)| (a, r, self.st.access.as_ref().map(|a| a.key.clone())));
                unsafe { SetCapture(hwnd); }
                if hit.is_some_and(|h| h.0 == Act::Field) {
                    self.blink();
                    if let Some(i) = self.field_index(x, y) {
                        if msg == WM_LBUTTONDBLCLK {
                            let (a, b) = self.ed.word_at(i);
                            self.ed.move_to(a, false);
                            self.ed.move_to(b, true);
                        } else {
                            self.ed.move_to(i, key_down(VK_SHIFT));
                            self.selecting = true;
                        }
                    }
                }
                self.draw_home();
                done
            }
            WM_LBUTTONUP => {
                let (x, y) = xy(lp);
                self.selecting = false;
                let press = self.press.take();
                self.home.win.pressed = None;
                unsafe { let _ = ReleaseCapture(); }
                let slack = 10.0 * self.home.win.scale();
                let fire = press.filter(|(a, r, key)| x >= r.left - slack && x < r.right + slack && y >= r.top - slack && y < r.bottom + slack
                    && self.home.win.hits.iter().any(|h| h.enabled && h.act == *a)
                    && (!matches!(a, Act::Allow | Act::Deny) || *key == self.st.access.as_ref().map(|a| a.key.clone())));
                match fire { Some((a, ..)) if !matches!(a, Act::Field | Act::Composer | Act::Body) => self.act(a), _ => self.draw_home() }
                done
            }
            WM_RBUTTONUP => { self.more_menu(); done }
            WM_MOUSEWHEEL => {
                let d = ((wp.0 >> 16) & 0xFFFF) as i16 as f32 / 120.0 * 72.0 * self.home.win.scale();
                let mut p = POINT { x: (lp.0 & 0xFFFF) as i16 as i32, y: ((lp.0 >> 16) & 0xFFFF) as i16 as i32 };
                unsafe { let _ = ScreenToClient(hwnd, &mut p); }
                let writes = self.home.win.at(p.x as f32, p.y as f32).is_some_and(|h| h.act == Act::Field) && self.field.content_h > self.field.h + 1.0;
                if writes {
                    self.scroll = (self.scroll - d).clamp(0.0, self.field.content_h - self.field.h);
                } else {
                    let h = &mut self.home;
                    h.goal = (h.goal - d).clamp(0.0, h.most);
                    h.stuck = h.goal >= h.most - 1.0;
                    if self.theme.reduced_motion { h.scroll = h.goal; }
                }
                self.draw_home();
                done
            }
            WM_CLOSE => {
                // Nothing it is in the middle of ends by surprise: then the window only goes down to the taskbar.
                if self.st.working() || self.st.call || self.kin.iter().any(|k| k.st.working() || k.st.call) || self.nook_attached {
                    unsafe { let _ = ShowWindow(hwnd, SW_MINIMIZE); SetTimer(Some(self.host), T_FACE, 60, None); }
                } else {
                    self.keep_draft();
                    unsafe { let _ = ShowWindow(hwnd, SW_HIDE); PostQuitMessage(0); }
                }
                done
            }
            WM_KEYDOWN if matches!(VIRTUAL_KEY(wp.0 as u16), VK_PRIOR | VK_NEXT) => {
                let page = self.home.win.rect();
                let d = (page.bottom - page.top) as f32 * if wp.0 as u16 == VK_PRIOR.0 { -0.6 } else { 0.6 };
                let h = &mut self.home;
                h.goal = (h.goal + d).clamp(0.0, h.most);
                h.stuck = h.goal >= h.most - 1.0;
                self.draw_home();
                done
            }
            // Several Flicks in a row belong to the pill.
            WM_KEYDOWN if key_down(VK_CONTROL) && matches!(wp.0 as u8, b'T' | b'1'..=b'5') => done,
            WM_KEYDOWN if key_down(VK_CONTROL) && wp.0 as u8 == b'W' => self.home_window(WM_CLOSE, wp, lp),
            _ => None,
        }
    }

    pub(super) fn example(&mut self, i: u8) {
        self.ed.set(EXAMPLES[(i as usize).min(EXAMPLES.len() - 1)].1);
        self.submit();
    }

    /// Work ended while you were in another app: the taskbar button says so, as any app's does.
    pub(super) fn call_over(&self) {
        if self.home.win.shown && !self.homed() {
            let f = FLASHWINFO { cbSize: std::mem::size_of::<FLASHWINFO>() as u32, hwnd: self.home.win.hwnd, dwFlags: FLASHW_TRAY, uCount: 2, dwTimeout: 0 };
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
        assert_eq!(settings_opacity(4.9, false, false), 1.0);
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
        assert_eq!(settings_opacity(30.0, true, false), 1.0);
        assert_eq!(settings_opacity(30.0, false, true), 1.0);
    }
}
