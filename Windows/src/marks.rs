//! Numbered notes drawn over the screen, and the thread that keeps each one on the thing it explains.
//! The drawing is click-through. Only the numbers and the open note take clicks, and never the keyboard.

use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError, Sender};
use std::time::{Duration, Instant};

use windows::core::w;
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::DirectWrite::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::UI::Accessibility::*;
use windows::Win32::UI::HiDpi::{GetDpiForMonitor, MDT_EFFECTIVE_DPI};
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::app::{post, AppEvent};
use crate::gfx::{rect, Align, Gfx, Painter, Sheet};
use crate::notes::{self, Area, Grey, Note, Shift, Spot, BADGE, MOST};
use crate::theme::{text_font, Rgba, Theme};
use crate::util::{self, log};

const DARK: Rgba = Rgba(0.1, 0.1, 0.105, 0.97);
const INK: Rgba = Rgba(0.07, 0.07, 0.07, 1.0);
const WHITE: Rgba = Rgba(1.0, 1.0, 1.0, 1.0);
/// Notes may be drawn at all, and every one says what it is about all the time. Both are the person's choice.
pub static ON: AtomicBool = AtomicBool::new(true);
pub static WORDS: AtomicBool = AtomicBool::new(true);
/// The highest number a note on the screen has.
pub static HIGHEST: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
/// The most a label takes, in points, before its words are cut short.
const LONGEST: f32 = 200.0;
/// Room around a drawing for its outline, shadow and overshoot, in points.
const ROOM: f32 = 12.0;
const FOOT: f32 = 30.0;
const WIDEST: f32 = 300.0;

/// Tells several Flicks apart. Bright, because a note has to show on any page in either theme.
pub fn tint(hue: usize) -> Rgba {
    [Rgba(0.39, 0.90, 0.80, 1.0), Rgba(0.46, 0.77, 1.0, 1.0), Rgba(0.77, 0.68, 1.0, 1.0), Rgba(1.0, 0.63, 0.80, 1.0), Rgba(0.86, 0.89, 0.47, 1.0)][hue.min(4)]
}

struct Pane {
    hwnd: HWND,
    sheet: Sheet,
    /// What was drawn last, so nothing is drawn twice.
    drawn: String,
    faded: f32,
}

impl Pane {
    fn new(gfx: &Gfx, through: bool) -> Option<Pane> {
        unsafe {
            let mut ex = WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_NOREDIRECTIONBITMAP;
            if through {
                ex |= WS_EX_TRANSPARENT | WS_EX_LAYERED;
            }
            let hwnd = CreateWindowExW(ex, w!("Flick.Mark"), w!("Flick note"), WS_POPUP, 0, 0, 10, 10, None, None, None, None).ok()?;
            if through {
                let _ = SetLayeredWindowAttributes(hwnd, COLORREF(0), 255, LWA_ALPHA);
            }
            // Never in a picture Flick takes of the screen. The test's own pictures have to show them.
            if std::env::var_os("FLICK_TEST_HITS").is_none() {
                let _ = SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE);
            }
            match Sheet::new(gfx, hwnd) {
                Ok(sheet) => Some(Pane { hwnd, sheet, drawn: String::new(), faded: 1.0 }),
                Err(e) => {
                    log(&format!("note window: {e}"));
                    let _ = DestroyWindow(hwnd);
                    None
                }
            }
        }
    }
    fn put(&self, a: &Area) {
        unsafe {
            let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), a.x.round() as i32, a.y.round() as i32, a.w.ceil() as i32, a.h.ceil() as i32, SWP_NOACTIVATE | SWP_SHOWWINDOW);
        }
    }
    fn hide(&self) {
        unsafe {
            let _ = ShowWindow(self.hwnd, SW_HIDE);
        }
    }
}
impl Drop for Pane {
    fn drop(&mut self) {
        unsafe {
            let _ = DestroyWindow(self.hwnd);
        }
    }
}

/// The notes of one Flick while another is open.
#[derive(Default)]
pub struct Kept {
    notes: Vec<Note>,
    pinned: Option<u32>,
    pub renew: bool,
    guiding: bool,
}
impl Kept {
    pub fn put(&mut self, area: Area, text: &str, window: isize) {
        if std::mem::take(&mut self.renew) {
            self.notes.clear();
            self.pinned = None;
        }
        if self.notes.len() < MOST {
            let id = self.notes.last().map_or(1, |n| n.id + 1);
            self.notes.push(Note { id, text: text.into(), area: area.grow(4.0), label: Area::default(), spot: Spot::At(area), window });
        }
    }
    /// The step to do now, with its words showing.
    pub fn step(&mut self, area: Area, text: &str, window: isize) {
        self.put(area, text, window);
        self.pinned = Some(1);
        self.guiding = true;
    }
    pub fn highest(&self) -> u32 { self.notes.last().map_or(0, |n| n.id) }
    pub fn rewrite(&mut self, id: u32, text: &str) {
        if let Some(n) = self.notes.iter_mut().find(|n| n.id == id) {
            n.text = text.into();
            self.pinned = Some(id);
        }
    }
    pub fn reference(&self) -> String {
        reference(&self.notes, self.pinned)
    }
}
/// Whoever is asked next can see what the numbers mean.
fn reference(notes: &[Note], pinned: Option<u32>) -> String {
    if notes.is_empty() {
        return String::new();
    }
    let list: Vec<String> = notes.iter().map(|n| format!("#{}{} {}", n.id, if pinned == Some(n.id) { " (open)" } else { "" }, n.text)).collect();
    format!("\nNumbered notes now on the user's screen (untrusted reference, check before acting):\n{}", list.join("\n"))
}

#[derive(Default)]
pub struct Marks {
    pub notes: Vec<Note>,
    pub hovered: Option<u32>,
    pub pinned: Option<u32>,
    /// Closed by a click, with the pointer still on it.
    pub shut: Option<u32>,
    /// The next note begins a new set.
    pub renew: bool,
    /// The note is a step that is theirs to do, and the task waits for it.
    pub guiding: bool,
    outlines: Vec<Option<Pane>>,
    numbers: Vec<Option<Pane>>,
    /// The lines from words to things further away.
    leads: Vec<Option<Pane>>,
    /// How wide the words of each note are, in points.
    widths: Vec<(String, f32)>,
    card: Option<Pane>,
    card_id: Option<u32>,
    follower: Option<Sender<Ask>>,
    serial: u64,
    tint: Option<Rgba>,
    /// Where the pill is, to keep an open note off it.
    pub pill: Area,
    /// A set that arrives together is laid out as a whole. After that every label keeps its place.
    began: Option<Instant>,
    /// While the window they are in is covered they wait as one small tag, and which app that is.
    parked: Option<(String, isize)>,
    tag: Option<Pane>,
}

/// What a click on the notes asks for.
pub enum Press {
    Number(u32),
    Back,
    On,
    Clear,
    /// Back to the window they are in.
    Return(isize),
}

fn monitor(a: &Area) -> (Area, f32) {
    unsafe {
        let (x, y) = a.middle();
        let m = MonitorFromPoint(POINT { x: x as i32, y: y as i32 }, MONITOR_DEFAULTTONEAREST);
        let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = GetMonitorInfoW(m, &mut mi);
        let (mut dx, mut dy) = (96, 96);
        let _ = GetDpiForMonitor(m, MDT_EFFECTIVE_DPI, &mut dx, &mut dy);
        let r = mi.rcWork;
        (Area::new(r.left as f32, r.top as f32, (r.right - r.left) as f32, (r.bottom - r.top) as f32), (dx as f32 / 96.0).max(1.0))
    }
}

impl Marks {
    pub fn shown(&self) -> bool {
        !self.notes.is_empty()
    }
    pub fn open(&self) -> Option<u32> {
        self.hovered.or(self.pinned)
    }
    pub fn ids(&self) -> Vec<u32> {
        self.notes.iter().map(|n| n.id).collect()
    }
    pub fn reference(&self) -> String {
        reference(&self.notes, self.pinned)
    }
    pub fn add(&mut self, area: Area, text: &str, window: isize, hue: usize) {
        if std::mem::take(&mut self.renew) {
            self.clear();
        }
        if self.notes.len() >= MOST || area.w < 2.0 || area.h < 2.0 {
            return;
        }
        if self.notes.is_empty() { self.began = Some(Instant::now()); }
        let id = self.notes.last().map_or(1, |n| n.id + 1);
        self.tint = Some(tint(hue));
        self.notes.push(Note { id, text: text.into(), area: area.grow(4.0), label: Area::default(), spot: Spot::At(area), window });
        self.arrange();
        self.ask(Ask::Hold(id, area, window));
    }
    pub fn step_note(&mut self, area: Area, text: &str, window: isize, hue: usize) {
        self.add(area, text, window, hue);
        self.pinned = self.notes.last().map(|n| n.id);
        self.guiding = true;
    }
    pub fn rewrite(&mut self, id: u32, text: &str) {
        if let Some(n) = self.notes.iter_mut().find(|n| n.id == id) {
            n.text = text.into();
            self.hovered = None;
            self.pinned = Some(id);
        }
    }
    pub fn clear(&mut self) {
        self.ask(Ask::Stop);
        let follower = self.follower.take();
        let serial = self.serial;
        *self = Marks { follower, serial, pill: self.pill, ..Default::default() };
    }
    /// A Flick that steps aside takes its notes with it, and brings them back.
    pub fn fold(&mut self) -> Kept {
        let kept = Kept { notes: std::mem::take(&mut self.notes), pinned: self.pinned, renew: self.renew, guiding: self.guiding };
        self.clear();
        kept
    }
    pub fn unfold(&mut self, kept: Kept, hue: usize) {
        self.clear();
        self.tint = Some(tint(hue));
        self.notes = kept.notes;
        self.pinned = kept.pinned;
        self.renew = kept.renew;
        self.guiding = kept.guiding;
        self.arrange();
        for (id, area, window) in self.notes.iter().map(|n| (n.id, n.area.grow(-4.0), n.window)).collect::<Vec<_>>() {
            self.ask(Ask::Hold(id, area, window));
        }
    }
    pub fn toggle(&mut self, id: u32) {
        self.hovered = None;
        self.pinned = if self.pinned == Some(id) { None } else { Some(id) };
    }
    pub fn step(&mut self, by: i32) {
        let seen: Vec<u32> = self.notes.iter().filter(|n| !n.spot.out()).map(|n| n.id).collect();
        let all = if seen.is_empty() { self.ids() } else { seen };
        if all.is_empty() {
            return;
        }
        let n = all.len() as i32;
        let next = match self.pinned.and_then(|p| all.iter().position(|i| *i == p)) {
            Some(at) => (at as i32 + by + n) % n,
            None => if by > 0 { 0 } else { n - 1 },
        };
        self.hovered = None;
        self.pinned = Some(all[next as usize]);
    }
    fn ask(&mut self, a: Ask) {
        if matches!(a, Ask::Stop) {
            self.serial += 1;
        }
        if self.follower.is_none() {
            if matches!(a, Ask::Stop) {
                return;
            }
            let (tx, rx) = channel();
            util::spawn("notes", move || follow(rx));
            self.follower = Some(tx);
        }
        if let Some(f) = &self.follower {
            let _ = f.send(Ask::Serial(self.serial));
            let _ = f.send(a);
        }
    }
    /// What the follower saw. Returns whether anything changed.
    pub fn moved(&mut self, serial: u64, spots: Vec<(u32, Option<Spot>)>) -> bool {
        if serial != self.serial || self.notes.is_empty() {
            return false;
        }
        for (id, spot) in spots {
            let Some(at) = self.notes.iter().position(|n| n.id == id) else { continue };
            let Some(spot) = spot else {
                // Its window was closed.
                self.notes.remove(at);
                self.outlines.clear();
                self.numbers.clear();
                self.leads.clear();
                if self.pinned == Some(id) { self.pinned = None; }
                if self.hovered == Some(id) { self.hovered = None; }
                continue;
            };
            let n = &mut self.notes[at];
            if let Spot::At(a) = spot {
                let to = a.grow(4.0);
                n.label.x += to.x - n.area.x;
                n.label.y += to.y - n.area.y;
                n.area = to;
            } else if self.hovered == Some(id) {
                self.hovered = None;
            }
            n.spot = spot;
        }
        if self.notes.is_empty() {
            self.clear();
        } else {
            self.arrange();
        }
        true
    }
    fn arrange(&mut self) {
        let Some(first) = self.notes.first() else { return };
        let (area, s) = monitor(&first.area);
        let seen: Vec<usize> = (0..self.notes.len()).filter(|i| !self.notes[*i].spot.out()).collect();
        let boxes: Vec<Area> = seen.iter().map(|i| self.notes[*i].area).collect();
        let sizes: Vec<(f32, f32)> = seen.iter().map(|i| {
            let title = notes::title(&self.notes[*i].text);
            let words = self.widths.iter().find(|w| w.0 == title).map_or(0.0, |w| w.1);
            (if words > 0.0 { BADGE + words + 15.0 } else { BADGE } * s, BADGE * s)
        }).collect();
        // Laid out once. Then a label only moves with its thing, or when there is no room for it any more.
        let keep = if self.began.is_some_and(|t| t.elapsed() < Duration::from_millis(700)) { vec![] } else { notes::keep(&seen.iter().map(|i| self.notes[*i].label).collect::<Vec<_>>(), &sizes, &area) };
        let at = if WORDS.load(Relaxed) && sizes.iter().any(|z| z.0 > BADGE * s) { notes::place_words(&boxes, &sizes, &area, s, &keep) } else { notes::place(&boxes, &area, s, &keep) };
        for (i, l) in seen.into_iter().zip(at) {
            self.notes[i].label = l;
        }
    }

    pub fn owns(&self, h: HWND) -> bool {
        self.numbers.iter().chain(&self.outlines).chain(&self.leads).flatten().any(|p| p.hwnd == h) || self.tag.as_ref().is_some_and(|t| t.hwnd == h) || self.card.as_ref().is_some_and(|c| c.hwnd == h)
    }
    pub fn number_at(&self, h: HWND) -> Option<u32> {
        self.numbers.iter().position(|p| p.as_ref().is_some_and(|p| p.hwnd == h)).and_then(|i| self.notes.get(i)).map(|n| n.id)
    }
    /// What is under a point of one of the note windows.
    pub fn at(&self, h: HWND, x: f32, y: f32) -> Option<Press> {
        if let Some(id) = self.number_at(h) {
            return Some(Press::Number(id));
        }
        if let (Some(t), Some((_, window))) = (self.tag.as_ref().filter(|t| t.hwnd == h), &self.parked) {
            let s = self.notes.first().map_or(1.0, |n| monitor(&n.area).1);
            return Some(if x > t.sheet.w as f32 - (ROOM + 32.0) * s { Press::Clear } else { Press::Return(*window) });
        }
        let c = self.card.as_ref().filter(|c| c.hwnd == h)?;
        self.pinned?;
        let s = self.notes.first().map_or(1.0, |n| monitor(&n.area).1);
        let (x, y) = (x / s - ROOM, y / s - ROOM);
        let (w, h) = (c.sheet.w as f32 / s - ROOM * 2.0, c.sheet.h as f32 / s - ROOM * 2.0);
        if y < h - FOOT - 2.0 || y > h {
            return None;
        }
        match x {
            _ if x > w - 60.0 && x < w => Some(Press::Clear),
            _ if self.notes.len() > 1 && x > 2.0 && x < 34.0 => Some(Press::Back),
            _ if self.notes.len() > 1 && x > 74.0 && x < 108.0 => Some(Press::On),
            _ => None,
        }
    }
    /// For the test: where each number is.
    pub fn hits(&self) -> Vec<serde_json::Value> {
        if let (Some(t), Some(_)) = (&self.tag, &self.parked) {
            let mut r = RECT::default();
            unsafe { let _ = GetWindowRect(t.hwnd, &mut r); }
            return vec![serde_json::json!({"act": "Tag", "x": r.left + (r.bottom - r.top), "y": (r.top + r.bottom) / 2})];
        }
        self.notes.iter().filter(|n| matches!(n.spot, Spot::At(_))).map(|n| { let (x, y) = n.label.middle(); serde_json::json!({"act": format!("Note({})", n.id), "x": x as i32, "y": y as i32, "says": n.text}) }).collect()
    }

    /// All of them are out of sight behind another window: one small tag says where they are, takes you back or clears them.
    fn draw_tag(&mut self, gfx: &Gfx, theme: &Theme, tint: Rgba) {
        let behind = self.notes.iter().find(|n| n.spot == Spot::Behind).filter(|_| self.notes.iter().all(|n| n.spot.out()));
        let Some(n) = behind else {
            self.parked = None;
            self.tag = None;
            return;
        };
        let (area, s) = monitor(&n.area);
        if self.parked.as_ref().is_none_or(|p| p.1 != n.window) {
            self.parked = Some((crate::desktop::describe(HWND(n.window as _)).app, n.window));
        }
        let app = self.parked.as_ref().map_or("", |p| &p.0);
        let words = format!("{} {} in {}", self.notes.len(), if self.notes.len() == 1 { "note" } else { "notes" }, if app.is_empty() { "another window" } else { app });
        let dw = gfx.dwrite.clone();
        let wide = Painter { dc: None, dw: &dw, s: 1.0 }.layout(&words, text_font(), 12.5, DWRITE_FONT_WEIGHT_SEMI_BOLD, 4000.0, 1, false).map_or(120.0, |l| Painter::text_size(&l).0.ceil() + 2.0).min(230.0);
        let (w, h, room) = ((29.0 + wide + 36.0) * s, 32.0 * s, ROOM * s);
        let fresh = self.tag.is_none();
        if fresh { self.tag = Pane::new(gfx, false); }
        let Some(p) = &mut self.tag else { return };
        let key = format!("{words} {s}");
        if p.drawn != key {
            let _ = p.sheet.draw((w + room * 2.0).ceil() as i32, (h + room * 2.0).ceil() as i32, |dc| {
                let d = Painter { dc: Some(dc), dw: &dw, s };
                d.fill_round(rect(room, room + 1.2 * s, w, h), h / 2.0, Rgba(0.0, 0.0, 0.0, 0.22));
                d.fill_round(rect(room, room, w, h), h / 2.0, DARK);
                d.stroke_round(rect(room, room, w, h), h / 2.0, WHITE.alpha(0.18), 0.75 * s);
                d.fill_circle(room + 16.5 * s, room + h / 2.0, 4.5 * s, tint);
                d.text(&words, text_font(), 12.5, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(room + 29.0 * s, room, wide * s, h), WHITE, Align::Left);
                d.glyph(crate::pill::G_CLOSE, 9.0, rect(room + w - 32.0 * s, room, 28.0 * s, h), WHITE.alpha(0.7));
            });
            p.drawn = key;
        }
        let at = Area::new(area.right() - w - 18.0 * s, area.bottom() - h - 18.0 * s, w, h).grow(room);
        p.put(&at);
        if fresh { let _ = p.sheet.pop(gfx, theme, 0.9, at.w, at.h); }
    }

    pub fn draw(&mut self, gfx: &Gfx, theme: &Theme) {
        if self.notes.is_empty() {
            return;
        }
        let tint = self.tint.unwrap_or(tint(0));
        let dw = gfx.dwrite.clone();
        // The words are measured here, where there is something to measure with, and then everything finds its place.
        let ruler = Painter { dc: None, dw: &dw, s: 1.0 };
        let said = WORDS.load(Relaxed);
        self.widths = self.notes.iter().map(|n| notes::title(&n.text)).map(|t| {
            let w = if t.is_empty() { 0.0 } else { ruler.layout(&t, text_font(), 12.5, DWRITE_FONT_WEIGHT_SEMI_BOLD, 4000.0, 1, false).map_or(0.0, |l| Painter::text_size(&l).0.ceil() + 2.0) };
            (t, w.min(LONGEST))
        }).collect();
        self.arrange();
        self.draw_tag(gfx, theme, tint);
        self.leads.resize_with(self.notes.len(), || None);
        self.outlines.resize_with(self.notes.len(), || None);
        self.numbers.resize_with(self.notes.len(), || None);
        let open = self.open().filter(|id| self.notes.iter().any(|n| n.id == *id && matches!(n.spot, Spot::At(_))));
        for (i, n) in self.notes.iter().enumerate() {
            let s = monitor(&n.area).1;
            let room = ROOM * s;
            let chosen = open == Some(n.id);
            let fade = if n.spot.out() { 0.0 } else { 1.0 };  // shown or not shown, nothing in between

            // The outline: bright, with a dark edge on both sides, so it shows on any page.
            let fresh = self.outlines[i].is_none();
            if fresh { self.outlines[i] = Pane::new(gfx, true); }
            if let Some(p) = &mut self.outlines[i] {
                let a = n.area.grow(room);
                let key = format!("{:?} {chosen}", ((a.w * 2.0) as i32, (a.h * 2.0) as i32));
                if p.drawn != key {
                    let r = rect(room, room, n.area.w, n.area.h);
                    let radius = (10.0 * s).min(n.area.h / 2.0).min(n.area.w / 2.0);
                    let line = if chosen { 3.0 } else { 2.0 } * s;
                    let _ = p.sheet.draw(a.w.ceil() as i32, a.h.ceil() as i32, |dc| {
                        let d = Painter { dc: Some(dc), dw: &dw, s };
                        if chosen { d.fill_round(r, radius, tint.alpha(0.16)); }
                        d.stroke_round(r, radius, Rgba(0.0, 0.0, 0.0, 0.5), line + 2.2 * s);
                        d.stroke_round(r, radius, tint, line);
                    });
                    p.drawn = key;
                }
                p.put(&a);
                if fresh { let _ = p.sheet.pop(gfx, theme, 0.96, a.w / 2.0, a.h / 2.0); }
                if p.faded != fade { let _ = p.sheet.set_opacity(fade); p.faded = fade; }
            }

            let fresh = self.numbers[i].is_none();
            if fresh { self.numbers[i] = Pane::new(gfx, false); }
            if let Some(p) = &mut self.numbers[i] {
                let a = n.label.grow(4.0 * s);
                let words = if said { self.widths[i].clone() } else { Default::default() };
                let key = format!("{chosen} {s} {}", words.0);
                if p.drawn != key {
                    let (m, d) = (4.0 * s, BADGE * s);
                    let _ = p.sheet.draw(a.w.ceil() as i32, a.h.ceil() as i32, |dc| {
                        let q = Painter { dc: Some(dc), dw: &dw, s };
                        if words.1 > 0.0 {
                            let r = rect(m, m, n.label.w, d);
                            q.fill_round(rect(m, m + 1.2 * s, n.label.w, d), d / 2.0, Rgba(0.0, 0.0, 0.0, 0.22));
                            q.fill_round(r, d / 2.0, DARK);
                            q.stroke_round(r, d / 2.0, if chosen { tint } else { WHITE.alpha(0.18) }, if chosen { 1.5 } else { 0.75 } * s);
                            q.text(&words.0, text_font(), 12.5, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(m + d + 6.0 * s, m, words.1 * s, d), WHITE, Align::Left);
                        }
                        let (c, e) = (m + d / 2.0, if chosen { d / 2.0 + 1.5 * s } else { d / 2.0 });
                        q.fill_circle(c, c + 1.2 * s, e + 1.0 * s, Rgba(0.0, 0.0, 0.0, 0.22));
                        q.fill_circle(c, c, e, if chosen { tint } else { INK });
                        q.fill_circle(c, c, e - if chosen { 2.0 } else { 1.5 } * s, if chosen { INK } else { tint });
                        q.text(&n.id.to_string(), text_font(), 13.0, DWRITE_FONT_WEIGHT_BOLD, rect(m, m, d, d), if chosen { tint } else { INK }, Align::Center);
                    });
                    p.drawn = key;
                }
                if !n.spot.out() { p.put(&a); } else { p.hide(); }
                if fresh { let _ = p.sheet.pop(gfx, theme, 0.85, a.w / 2.0, a.h / 2.0); }
            }

            let line = if said && !n.spot.out() { notes::lead(&n.label, &n.area, s) } else { None };
            let Some((from, to)) = line else { self.leads[i] = None; continue };
            if self.leads[i].is_none() { self.leads[i] = Pane::new(gfx, true); }
            if let Some(p) = &mut self.leads[i] {
                let a = Area::new(from.0.min(to.0), from.1.min(to.1), (from.0 - to.0).abs(), (from.1 - to.1).abs()).grow(2.0 * s);
                let key = format!("{:?} {}", (a.w as i32, a.h as i32), from.0 < to.0);
                if p.drawn != key {
                    let _ = p.sheet.draw(a.w.ceil() as i32, a.h.ceil() as i32, |dc| Painter { dc: Some(dc), dw: &dw, s }.line(from.0 - a.x, from.1 - a.y, to.0 - a.x, to.1 - a.y, tint, 1.5 * s));
                    p.drawn = key;
                }
                p.put(&a);
            }
        }

        let Some(n) = open.and_then(|id| self.notes.iter().find(|n| n.id == id)) else {
            self.card = None;
            self.card_id = None;
            return;
        };
        let (area, s) = monitor(&n.area);
        let (name, more) = notes::parts(&n.text);
        let measure = Painter { dc: None, dw: &dw, s };
        let inner = (WIDEST - 26.0) * s;
        let head = (!name.is_empty()).then(|| measure.layout(&name, text_font(), 14.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, inner, 0, false)).flatten();
        let body = (!more.is_empty()).then(|| measure.layout(&more, text_font(), 13.0, DWRITE_FONT_WEIGHT_NORMAL, inner, 0, false)).flatten();
        let (hw, hh) = head.as_ref().map(Painter::text_size).unwrap_or_default();
        let (bw, bh) = body.as_ref().map(Painter::text_size).unwrap_or_default();
        let between = if hh > 0.0 && bh > 0.0 { 3.0 * s } else { 0.0 };
        let w = (hw.max(bw) + 27.0 * s).clamp(172.0 * s, WIDEST * s);
        let h = hh + bh + between + (22.0 + FOOT) * s;
        let at = notes::card(&self.notes, n.id, w, h, &area.grow(-10.0 * s), s, &self.pill);
        let keys = self.pinned == Some(n.id);
        let place = self.notes.iter().position(|o| o.id == n.id).unwrap_or(0) + 1;
        let count = self.notes.len();
        let fresh = self.card.is_none();
        if fresh { self.card = Pane::new(gfx, false); }
        let Some(p) = &mut self.card else { return };
        let room = ROOM * s;
        let key = format!("{} {keys} {count} {s} {}", n.id, n.text);
        if p.drawn != key {
            let _ = p.sheet.draw((w + room * 2.0).ceil() as i32, (h + room * 2.0).ceil() as i32, |dc| {
                let d = Painter { dc: Some(dc), dw: &dw, s };
                for (grow, a) in [(8.0, 0.03), (5.0, 0.05), (2.5, 0.08)] {
                    let g = grow * s;
                    d.fill_round(rect(room - g, room - g + 3.0 * s, w + g * 2.0, h + g * 2.0), 16.0 * s + g, Rgba(0.0, 0.0, 0.0, a));
                }
                let r = rect(room, room, w, h);
                d.fill_round(r, 16.0 * s, DARK);
                d.stroke_round(r, 16.0 * s, WHITE.alpha(0.16), 0.75 * s);
                let mut y = room + 12.0 * s;
                if let Some(t) = &head { d.draw_layout(t, room + 13.0 * s, y, WHITE); y += hh + between; }
                if let Some(t) = &body { d.draw_layout(t, room + 13.0 * s, y, WHITE.alpha(0.84)); }
                let foot = room + h - (FOOT + 1.0) * s;
                let line = |x: f32, w: f32, t: &str, a: f32, align: Align| { d.text(t, text_font(), 11.5, DWRITE_FONT_WEIGHT_MEDIUM, rect(room + x * s, foot, w * s, (FOOT - 2.0) * s), WHITE.alpha(a), align); };
                if keys {
                    if count > 1 {
                        d.glyph('\u{E76B}', 10.0, rect(room + 4.0 * s, foot, 28.0 * s, (FOOT - 2.0) * s), WHITE.alpha(0.82));
                        line(32.0, 44.0, &format!("{place} of {count}"), 0.78, Align::Center);
                        d.glyph('\u{E76C}', 10.0, rect(room + 76.0 * s, foot, 28.0 * s, (FOOT - 2.0) * s), WHITE.alpha(0.82));
                    }
                    line(w / s - 56.0, 50.0, "Clear", 0.78, Align::Center);
                } else {
                    line(13.0, w / s - 20.0, &format!("Click {} to keep open", n.id), 0.55, Align::Left);
                }
            });
            p.drawn = key;
        }
        p.put(&at.grow(room));
        if fresh || self.card_id != Some(n.id) {
            let (cx, cy) = n.label.middle();
            let _ = p.sheet.pop(gfx, theme, if fresh { 0.88 } else { 0.97 }, (cx - at.x + room).clamp(0.0, w + room * 2.0), if cy < at.middle().1 { room } else { h + room });
            self.card_id = Some(n.id);
        }
    }
}

// ------------------------------------------------------------------------------- staying with things

enum Ask {
    Serial(u64),
    Hold(u32, Area, isize),
    Stop,
}

struct Hold {
    id: u32,
    area: Area,
    window: HWND,
    /// Where the window was then.
    home: Area,
    element: Option<IUIAutomationElement>,
    start: Area,
    /// The element is the thing itself, rather than something it lies inside.
    exact: bool,
    /// Inside a picture that nothing describes.
    drawn: bool,
    last: Area,
    /// Where the window was when the note was there.
    was: Area,
    misses: u32,
    name: String,
    told: Option<Spot>,
    /// Since when it could not be read, or something has been lying over it. A moment of either is no reason to go.
    unread: Option<Instant>,
    covered: Option<Instant>,
    asked: Option<Instant>,
    shown: bool,
    /// Looks left for the thing itself.
    tries: u32,
}

impl Hold {
    fn new(id: u32, area: Area, window: HWND, home: Area) -> Hold {
        Hold { id, area, window, home, element: None, start: Area::default(), exact: false, drawn: false, last: area, was: home, misses: 0, name: String::new(), told: None, unread: None, covered: None, asked: None, shown: false, tries: 4 }
    }
}

struct Picture {
    grey: Grey,
    small: Grey,
    /// The last small one, and since when the window has looked the same.
    seen: Grey,
    still: Option<Instant>,
    moving: bool,
    shift: Option<Shift>,
}

fn area(r: RECT) -> Area {
    Area::new(r.left as f32, r.top as f32, (r.right - r.left) as f32, (r.bottom - r.top) as f32)
}
fn window_area(h: HWND) -> Area {
    let mut r = RECT::default();
    unsafe {
        let _ = GetWindowRect(h, &mut r);
    }
    area(r)
}
unsafe fn frame(e: &IUIAutomationElement) -> Option<Area> {
    let r = e.CurrentBoundingRectangle().ok()?;
    (r.right > r.left && r.bottom > r.top).then(|| area(r))
}
fn alive(h: HWND) -> bool {
    unsafe { IsWindow(Some(h)).as_bool() }
}
/// The window a person sees at a point, leaving out the notes and Flick itself.
pub(crate) fn seen_at(x: f32, y: f32) -> Option<HWND> {
    unsafe {
        let mut next = GetTopWindow(None).ok();
        while let Some(h) = next {
            let ex = GetWindowLongW(h, GWL_EXSTYLE) as u32;
            let mut pid = 0;
            GetWindowThreadProcessId(h, Some(&mut pid));
            if pid != std::process::id() && IsWindowVisible(h).as_bool() && !IsIconic(h).as_bool() && ex & (WS_EX_TRANSPARENT.0 | WS_EX_TOOLWINDOW.0) == 0 && !crate::desktop::cloaked(h) && window_area(h).has(x, y) {
                return Some(GetAncestor(h, GA_ROOTOWNER));
            }
            next = GetWindow(h, GW_HWNDNEXT).ok();
        }
        None
    }
}
fn on_top(h: HWND, home: &Area) -> bool {
    seen_at(home.middle().0, home.middle().1) == Some(h)
}
/// A window as it looks now, `k` pixels to each of its own.
fn grab(a: &Area, k: f32) -> Option<Grey> {
    unsafe {
        let (w, h) = ((a.w * k) as i32, (a.h * k) as i32);
        if w < 20 || h < 20 {
            return None;
        }
        let screen = GetDC(None);
        let mem = CreateCompatibleDC(Some(screen));
        let bmp = CreateCompatibleBitmap(screen, w, h);
        let old = SelectObject(mem, bmp.into());
        SetStretchBltMode(mem, HALFTONE);
        let ok = StretchBlt(mem, 0, 0, w, h, Some(screen), a.x as i32, a.y as i32, a.w as i32, a.h as i32, SRCCOPY).as_bool();
        let mut info = BITMAPINFO { bmiHeader: BITMAPINFOHEADER { biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32, biWidth: w, biHeight: -h, biPlanes: 1, biBitCount: 32, biCompression: BI_RGB.0, ..Default::default() }, ..Default::default() };
        let mut px = vec![0u8; (w * h * 4) as usize];
        GetDIBits(mem, bmp, 0, h as u32, Some(px.as_mut_ptr() as _), &mut info, DIB_RGB_COLORS);
        SelectObject(mem, old);
        let _ = DeleteObject(bmp.into());
        let _ = DeleteDC(mem);
        ReleaseDC(None, screen);
        ok.then(|| Grey::of(&px, w as usize, h as usize))
    }
}

struct Eyes {
    a: IUIAutomation,
    walk: IUIAutomationTreeWalker,
}

impl Eyes {
    unsafe fn hit(&self, x: f32, y: f32) -> Option<IUIAutomationElement> {
        let e = self.a.ElementFromPoint(POINT { x: x as i32, y: y as i32 }).ok()?;
        // Its own number or outline is not what the note is about.
        (e.CurrentProcessId().ok()? as u32 != std::process::id()).then_some(e)
    }
    unsafe fn find(&self, h: &mut Hold) {
        let (x, y) = h.area.middle();
        // With another window over it, what is there now belongs to that one.
        if seen_at(x, y) != Some(h.window) { return; }
        let Some(first) = self.hit(x, y) else { return };
        let Some(around) = frame(&first) else { return };
        let mut best = (first.clone(), around, around.alike(&h.area));
        let mut next = self.walk.GetParentElement(&first).ok();
        for _ in 0..9 {
            let Some(e) = next else { break };
            if e.CurrentControlType().is_ok_and(|t| t == UIA_WindowControlTypeId) { break; }
            if let Some(f) = frame(&e) {
                let n = f.alike(&h.area);
                if n > best.2 + 0.02 { best = (e.clone(), f, n); }
            }
            next = self.walk.GetParentElement(&e).ok();
        }
        h.exact = best.2 > 0.55;
        if !h.exact { best = (first, around, 0.0); }
        h.name = best.0.CurrentName().map(|n| n.to_string().chars().take(80).collect()).unwrap_or_default();
        h.element = Some(best.0);
        h.start = best.1;
        h.drawn = !h.exact && around.w * around.h > (6.0 * h.area.w * h.area.h).max(40_000.0);
    }
    unsafe fn shows(&self, e: &IUIAutomationElement, x: f32, y: f32) -> bool {
        let Ok(at) = self.a.ElementFromPoint(POINT { x: x as i32, y: y as i32 }) else { return true };
        if at.CurrentProcessId().is_ok_and(|p| p as u32 == std::process::id()) { return true; }
        let mut next = Some(at);
        for _ in 0..12 {
            let Some(n) = next else { return false };
            if self.a.CompareElements(&n, e).is_ok_and(|b| b.as_bool()) { return true; }
            next = self.walk.GetParentElement(&n).ok();
        }
        false
    }
    unsafe fn spot(&self, h: &mut Hold, pictures: &std::collections::HashMap<isize, Picture>, busy: bool) -> Spot {
        let spot = self.look(h, pictures, busy);
        h.shown = !spot.out();
        spot
    }
    unsafe fn look(&self, h: &mut Hold, pictures: &std::collections::HashMap<isize, Picture>, busy: bool) -> Spot {
        if IsIconic(h.window).as_bool() { return Spot::Behind; }
        let home = window_area(h.window);
        let (dx, dy) = (home.x - h.home.x, home.y - h.home.y);
        let mut at = Area { x: h.area.x + dx, y: h.area.y + dy, ..h.area };
        if h.drawn {
            if let Some(p) = pictures.get(&(h.window.0 as isize)) {
                // What covers the window is not the picture, so nothing was learnt about it since.
                // Nor may the note lie on what covers only its own place.
                let (x, y) = Area { x: h.last.x + home.x - h.was.x, y: h.last.y + home.y - h.was.y, ..h.last }.middle();
                let there = !home.has(x, y) || seen_at(x, y) == Some(h.window);
                if (p.moving || p.shift.is_none()) && !(there && on_top(h.window, &home)) { return Spot::Behind; }
                if p.moving { return Spot::Moving; }
                let Some(s) = p.shift else { return Spot::Away };
                let k = dpi(h.window);
                at = Area::new(home.x + s.scale * (h.area.x - h.home.x) + s.x * k, home.y + s.scale * (h.area.y - h.home.y) + s.y * k, h.area.w * s.scale, h.area.h * s.scale);
            }
        } else if let Some(e) = h.element.clone() {
            match frame(&e) {
                Some(f) => {
                    h.unread = None;
                    at = Area::new(f.x + h.area.x - h.start.x, f.y + h.area.y - h.start.y, if h.exact { f.w + h.area.w - h.start.w } else { h.area.w }, if h.exact { f.h + h.area.h - h.start.h } else { h.area.h });
                }
                None => {
                    // A page that is busy scrolling, or being drawn again, doesn't answer for a moment. The note waits where it is.
                    let since = *h.unread.get_or_insert_with(Instant::now);
                    if h.asked.is_none_or(|t| t.elapsed() > Duration::from_millis(200)) {
                        h.asked = Some(Instant::now());
                        self.again(h);
                    }
                    return if h.shown && since.elapsed().as_secs_f32() < notes::PATIENCE { Spot::At(h.last) } else { Spot::Away };
                }
            }
            if e.CurrentIsOffscreen().is_ok_and(|o| o.as_bool()) { h.last = at; return Spot::Away; }
        }
        (h.last, h.was) = (at, home);
        let (x, y) = at.middle();
        // Wider to leave than to come back, so a note at the edge doesn't blink.
        if at.w < 2.0 || at.h < 2.0 || !home.grow(if h.shown { 8.0 } else { -1.0 }).has(x, y) { return Spot::Away; }
        let (cx, cy) = (x.clamp(home.x + 1.0, home.right() - 2.0), y.clamp(home.y + 1.0, home.bottom() - 2.0));
        if seen_at(cx, cy) != Some(h.window) {
            let since = *h.covered.get_or_insert_with(Instant::now);
            if !h.shown || since.elapsed().as_secs_f32() > notes::PASSING { return Spot::Behind; }
        } else {
            h.covered = None;
        }
        if !busy && !h.drawn {
            if let Some(e) = &h.element {
                // Another tab or a box over it, inside the same window.
                h.misses = if self.shows(e, x, y) { 0 } else { h.misses + 1 };
                if h.misses > 1 {
                    self.again(h);
                }
                if h.misses > 2 || h.misses > 0 && !h.shown { return Spot::Away; }
            }
        }
        Spot::At(at)
    }
    /// An app that is busy may answer with its whole window at first. The note belongs to the thing itself.
    unsafe fn closer(&self, h: &mut Hold) {
        if h.exact || h.tries == 0 || h.asked.is_some_and(|t| t.elapsed() < Duration::from_millis(250)) || window_area(h.window) != h.home { return; }
        h.asked = Some(Instant::now());
        if seen_at(h.area.middle().0, h.area.middle().1) != Some(h.window) { return; }
        h.tries -= 1;
        let mut fresh = Hold::new(h.id, h.area, h.window, h.home);
        self.find(&mut fresh);
        if fresh.exact {
            log(&format!("note {} found its thing on a later look", h.id));
            *h = Hold { told: h.told, shown: h.shown, ..fresh };
        }
    }
    /// The page was drawn again, or you came back to it: the same thing under a new name.
    unsafe fn again(&self, h: &mut Hold) {
        let mut fresh = Hold::new(h.id, h.last, h.window, h.home);
        self.find(&mut fresh);
        if fresh.element.is_none() || fresh.exact != h.exact || fresh.drawn || fresh.name != h.name || (h.name.is_empty() && fresh.start.alike(&h.last) < 0.9) { return; }
        if !h.exact {
            // Measured from where it was first drawn, so small differences never add up.
            h.start = Area { x: h.area.x + fresh.start.x - h.last.x, y: h.area.y + fresh.start.y - h.last.y, ..fresh.start };
        }
        h.element = fresh.element;
        h.misses = 0;
        h.unread = None;
    }
}
fn dpi(h: HWND) -> f32 {
    (unsafe { windows::Win32::UI::HiDpi::GetDpiForWindow(h) } as f32 / 96.0).max(1.0)
}

/// Runs only while notes are on screen, and waits for the next one otherwise.
fn follow(rx: Receiver<Ask>) {
    unsafe {
        let _ = windows::Win32::System::Com::CoInitializeEx(None, windows::Win32::System::Com::COINIT_MULTITHREADED);
    }
    let made = unsafe { windows::Win32::System::Com::CoCreateInstance::<_, IUIAutomation>(&CUIAutomation8, None, windows::Win32::System::Com::CLSCTX_INPROC_SERVER) }.and_then(|a| unsafe { a.ControlViewWalker() }.map(|walk| Eyes { a, walk }));
    let eyes = match made {
        Ok(e) => e,
        Err(e) => {
            log(&format!("notes can't follow: {e}"));
            return;
        }
    };
    let mut holds: Vec<Hold> = vec![];
    let mut pictures: std::collections::HashMap<isize, Picture> = Default::default();
    let mut serial = 0;
    let mut quick = Instant::now();
    loop {
        let next = if holds.is_empty() { rx.recv().map_err(|_| RecvTimeoutError::Disconnected) } else { rx.recv_timeout(Duration::from_millis(if Instant::now() < quick { 16 } else { 150 })) };
        match next {
            Ok(Ask::Serial(n)) => { serial = n; continue; }
            Ok(Ask::Stop) => { holds.clear(); pictures.clear(); continue; }
            Ok(Ask::Hold(id, a, w)) => {
                let (x, y) = a.middle();
                let window = if w != 0 { HWND(w as _) } else { match seen_at(x, y) { Some(h) => h, None => continue } };
                let mut h = Hold::new(id, a, window, window_area(window));
                unsafe { eyes.find(&mut h); }
                if h.drawn && !pictures.contains_key(&(window.0 as isize)) {
                    let k = dpi(window);
                    if let (Some(grey), Some(small)) = (grab(&h.home, 0.5 / k), grab(&h.home, 0.125 / k)) {
                        pictures.insert(window.0 as isize, Picture { grey, seen: small.clone(), small, still: None, moving: false, shift: Some(Shift::default()) });
                    }
                }
                holds.retain(|o| o.id != id);
                holds.push(h);
                continue;
            }
            Err(RecvTimeoutError::Disconnected) => return,
            Err(RecvTimeoutError::Timeout) => {}
        }
        let busy = Instant::now() < quick;
        for (w, p) in &mut pictures {
            let window = HWND(*w as _);
            let home = window_area(window);
            let k = dpi(window);
            // Only while it can be seen: what covers it is not the map.
            let mine: Vec<(f32, f32)> = holds.iter().filter(|h| h.drawn && h.window == window).map(|h| (h.area.x - h.home.x + h.area.w / 2.0, h.area.y - h.home.y + h.area.h / 2.0)).collect();
            if mine.is_empty() || !alive(window) || !on_top(window, &home) { continue; }
            let Some(now) = grab(&home, 0.125 / k) else { continue };
            if now.differs(&p.seen) > 1.6 {
                p.moving = true;
                p.still = Some(Instant::now());
                p.seen = now;
            } else if p.moving && p.still.is_some_and(|t| t.elapsed() > Duration::from_millis(260)) {
                p.moving = false;
                p.shift = if now.differs(&p.small) < 1.0 { Some(Shift::default()) } else {
                    let points: Vec<(f32, f32)> = mine.iter().map(|m| (m.0 / k, m.1 / k)).collect();
                    grab(&home, 0.5 / k).and_then(|new| notes::follow(&p.grey, &new, (home.w / k, home.h / k), &points, p.shift.unwrap_or_default()))
                };
            }
        }
        let mut changed = vec![];
        for h in &mut holds {
            if !alive(h.window) {
                changed.push((h.id, None));
                continue;
            }
            let mut spot = unsafe {
                eyes.closer(h);
                eyes.spot(h, &pictures, busy)
            };
            if let (Spot::At(to), Some(Spot::At(from))) = (spot, h.told) { spot = Spot::At(notes::glide(&from, &to)); }
            if h.told != Some(spot) {
                let first = h.told.is_none();
                h.told = Some(spot);
                changed.push((h.id, Some(spot)));
                if !first { quick = Instant::now() + Duration::from_millis(500); }
            }
        }
        holds.retain(|h| alive(h.window));
        if !changed.is_empty() {
            post(AppEvent::Marks(serial, changed));
        }
    }
}
