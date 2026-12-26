//! Several Flicks in a row, and the numbered notes. Each Flick has its own chat, task and call. One is open. The
//! others wait beside the pill as a status mark and one button, and their work carries on.
//!
//! The open one lives in `App` itself, so everything that works on a Flick works on the open one. To hand an event
//! to a waiting one, `visit` puts it in the open one's place for a moment with the windows left alone.

use super::*;
use crate::agent::Mark;
use crate::marks::{Kept, Press};
use crate::notes::{self, Area, Row, Say};
use crate::pill::{CELL, PLUS};

/// Each one is a connection of its own, and five still fit beside the pill on a laptop.
pub const MOST: usize = 5;
const GAP: f32 = 8.0;

/// A small glass window beside the pill.
pub struct Side {
    pub win: Win,
    drawn: String,
    at: (i32, i32),
    glide: Option<(f64, (i32, i32), (i32, i32))>,
    shown: bool,
}

/// What belongs to one Flick while another is open.
pub struct Kin {
    pub id: u32,
    pub hue: usize,
    pub st: State,
    ed: Editor,
    pub(super) agent: Option<AgentLink>,
    pub generation: u64,
    engine: String,
    history: String,
    front: HWND,
    context: String,
    sent: String,
    steering: Option<(String, bool, String)>,
    was_busy: bool,
    was_active: bool,
    pausing: bool,
    last_reply: String,
    scroll: f32,
    reply_scroll: f32,
    hushed: bool,
    wants_call: bool,
    kept: Kept,
    pub side: Side,
}

/// What is about Flick as a whole rather than one of them.
fn carry(from: &State, to: &mut State) {
    to.setup = from.setup;
    to.panel = from.panel;
    to.old_page = from.old_page;
    to.library_page = from.library_page;
    to.transition = from.transition;
    to.changed = from.changed;
    to.offered = from.offered.clone();
    to.room = from.room.clone();
    to.only_named = from.only_named;
    to.video_mode = from.video_mode;
    to.voice_unmute = from.voice_unmute;
}

impl App {
    pub(super) fn several(&self) -> bool {
        !self.kin.is_empty()
    }

    fn swap(&mut self, k: usize) {
        use std::mem::swap;
        let b = &mut self.kin[k];
        swap(&mut self.me, &mut b.id);
        swap(&mut self.hue, &mut b.hue);
        swap(&mut self.st, &mut b.st);
        swap(&mut self.ed, &mut b.ed);
        swap(&mut self.agent, &mut b.agent);
        swap(&mut self.generation, &mut b.generation);
        swap(&mut self.engine, &mut b.engine);
        swap(&mut self.history, &mut b.history);
        swap(&mut self.front, &mut b.front);
        swap(&mut self.context, &mut b.context);
        swap(&mut self.sent, &mut b.sent);
        swap(&mut self.steering, &mut b.steering);
        swap(&mut self.was_busy, &mut b.was_busy);
        swap(&mut self.was_active, &mut b.was_active);
        swap(&mut self.pausing, &mut b.pausing);
        swap(&mut self.last_reply, &mut b.last_reply);
        swap(&mut self.scroll, &mut b.scroll);
        swap(&mut self.reply_scroll, &mut b.reply_scroll);
        swap(&mut self.hushed, &mut b.hushed);
        swap(&mut self.wants_call, &mut b.wants_call);
        swap(&mut self.kept, &mut b.kept);
    }

    /// Works on a waiting Flick. Nothing on screen moves except its own mark, unless it needs you.
    pub(super) fn visit(&mut self, k: usize, f: impl FnOnce(&mut App)) {
        self.swap(k);
        self.visiting = true;
        f(self);
        self.track();
        self.visiting = false;
        self.swap(k);
        if std::mem::take(&mut self.called) {
            if self.first_run.signed_out && !self.prefs_shown && !self.nook_attached {
                self.st.setup = true;
                return self.show_prefs();
            }
            // One with news comes forward only when the open one has nothing going on and nothing to read.
            let idle = !self.st.underway() && !self.writing() && self.ed.text.is_empty() && self.st.words().is_empty() && !self.marks.shown() && !self.prefs_shown;
            if idle {
                self.turn_to(notes::order(k, self.place));
            } else {
                self.present_pill();
            }
        }
    }

    /// Steps aside. The call stays up, but the microphone goes to whichever Flick is open.
    fn park(&mut self) {
        self.st.inline = false;
        self.unfinished = None;
        self.press = None;
        self.pill_press = None;
        self.drag = None;
        self.kept = self.marks.fold();
        self.st.marked = false;
        self.guide.clear();
        if self.st.learning {
            // Nothing on the screen would say that it is still watching.
            self.st.learning = false;
            self.learn = None;
            self.lesson = None;
            self.st.answer.clear();
            self.st.hint = "Stopped watching when you switched. Nothing was kept.".into();
            crate::watch::given_up();
        }
        if self.st.call {
            self.hushed = !self.st.muted;
            self.quiet();
            self.st.muted = true;
            self.st.preparing = false;
            self.st.caption.clear();
        }
    }

    /// Comes back as you left it: talking if it was, muted if you had muted it.
    fn unpark(&mut self) {
        self.st.unread = false;
        let kept = std::mem::take(&mut self.kept);
        self.marks.unfold(kept, self.hue);
        if let Some(q) = self.st.guide.clone() { self.put_guide(q); }
        if self.st.call {
            if std::mem::take(&mut self.hushed) {
                self.st.muted = false;
                self.st.preparing = true;
                self.listen(true);
            } else if self.st.voice_unmute {
                self.listen(true);
            }
        }
    }

    /// Opens another Flick, by its place in the row from 0.
    pub(super) fn turn_to(&mut self, order: usize) {
        if order == self.place || order > self.kin.len() {
            return;
        }
        let typing = self.writing();
        let from = if order < self.place { -1.0 } else { 1.0 };
        let k = if order < self.place { order } else { order - 1 };
        self.park();
        carry(&self.st, &mut self.kin[k].st);
        // Nook numbers what is typed there across all of them.
        self.kin[k].st.draft_number = self.st.draft_number;
        self.used.retain(|i| *i != self.me);
        self.used.push(self.me);
        self.swap(k);
        // The one that steps aside comes out of the pill on its own side.
        let mut old = self.kin.remove(k);
        old.side.hide();
        let (place, back) = notes::turned(k, self.place);
        self.kin.insert(back, old);
        self.place = place;
        self.unpark();
        log(&format!("turned to Flick {}", place + 1));
        self.present_pill();
        self.connect();
        if typing {
            if self.st.typing() { self.take_keys() } else { self.give_keys_back() }
        }
        self.make_room();
        self.refresh();
        if let Some(l) = self.pill.layer.as_ref().filter(|_| self.pill_visible) {
            let _ = l.emerge(&self.gfx, &self.theme, from * 12.0 * self.pill.scale());
            unsafe { SetTimer(Some(self.host), T_SETTLE_PILL, 520, None); }
        }
        self.show_marks();
    }

    /// A new Flick comes out of the +. The one you were using mutes, folds up and makes way.
    pub(super) fn add_flick(&mut self) {
        if self.st.setup {
            return self.open();
        }
        if self.kin.len() + 1 >= MOST {
            return self.tell("Five Flicks is the most at once. Close one first.");
        }
        let calling = self.st.call;
        if !calling {
            self.capture_focus();
        }
        let Some(side) = self.side(CELL) else { return };
        self.ids += 1;
        let hue = (0..MOST).find(|h| *h != self.hue && self.kin.iter().all(|k| k.hue != *h)).unwrap_or(0);
        let st = State { effort: self.st.effort, model: self.st.model.clone(), fast: self.st.fast, private: self.st.private, focus: self.st.focus.clone(), ..Default::default() };
        self.kin.push(Kin { id: self.ids, hue, st, ed: Editor::new(20000), agent: None, generation: 0, engine: String::new(), history: String::new(), front: self.front, context: String::new(),
            sent: String::new(), steering: None, was_busy: false, was_active: false, pausing: false, last_reply: String::new(), scroll: 0.0, reply_scroll: 0.0, hushed: false, wants_call: calling,
            kept: Kept::default(), side });
        self.turn_to(self.kin.len());
        self.connect();
        log(&format!("new Flick, {} in the row", self.kin.len() + 1));
        // Already on a call? Then so is this one, and your hands stay free.
        if !calling {
            self.begin_typing();
        }
    }

    /// Ends whatever one is doing and takes it out of the row.
    pub(super) fn close_flick(&mut self, order: usize) {
        if !self.several() {
            return self.hide_pill();
        }
        let mut k = if order < self.place { order } else { order.saturating_sub(1) };
        if order == self.place {
            // Back to whichever you used before this one.
            let was = self.me;
            let next = self.used.iter().rev().find_map(|u| self.kin.iter().position(|n| n.id == *u)).unwrap_or(if self.place > 0 { self.place - 1 } else { 0 });
            self.turn_to(notes::order(next, self.place));
            let Some(at) = self.kin.iter().position(|n| n.id == was) else { return };
            k = at;
        }
        if k >= self.kin.len() {
            return;
        }
        let mut gone = self.kin.remove(k);
        if k < self.place {
            self.place -= 1;
        }
        self.used.retain(|i| *i != gone.id);
        if let Some(mut a) = gone.agent.take() {
            let _ = a.tx.send(agent::Input::Ui(Command::Quit));
            if let Some(p) = a._process.as_mut() {
                let _ = p.kill();
            }
        }
        log(&format!("closed a Flick, {} in the row", self.kin.len() + 1));
        unsafe {
            let _ = DestroyWindow(gone.side.win.hwnd);
        }
        self.make_room();
        self.refresh();
    }

    pub(super) fn row_act(&mut self, a: Act) {
        match a {
            Act::NewFlick => self.add_flick(),
            Act::Turn(n) => self.turn_to(n as usize),
            Act::CloseFlick(n) => self.close_flick(n as usize),
            Act::HangUp(n) | Act::StopFlick(n) => {
                let order = n as usize;
                let k = if order < self.place { order } else { order.saturating_sub(1) };
                if k >= self.kin.len() || order == self.place {
                    return;
                }
                let hang = matches!(a, Act::HangUp(_));
                self.visit(k, |a| if hang { a.end_call() } else { a.stop() });
                let st = &self.kin[k].st;
                // If the call was all it was for, it goes.
                if matches!(a, Act::HangUp(_)) && !st.underway() && st.words().is_empty() && st.answer.is_empty() && self.kin[k].ed.text.is_empty() {
                    self.close_flick(order);
                }
                self.refresh();
            }
            _ => {}
        }
    }

    /// Where in the row the one Nook named is now.
    pub(super) fn placed(&self, id: &str) -> Option<usize> {
        let id = id.parse::<u32>().ok()?;
        if id == self.me {
            return Some(self.place);
        }
        self.kin.iter().position(|k| k.id == id).map(|k| notes::order(k, self.place))
    }

    /// Nook draws the row, so it hears about all of them.
    pub(super) fn push_nook(&self) {
        self.nook.push(&self.st, || {
            let mut row: Vec<_> = self.kin.iter().enumerate().map(|(k, n)| (notes::order(k, self.place), n.st.nook_place(n.id, n.hue, false, &pill::parked_title(&n.st, notes::order(k, self.place) + 1)))).collect();
            row.push((self.place, self.st.nook_place(self.me, self.hue, true, &pill::parked_title(&self.st, self.place + 1))));
            row.sort_by_key(|r| r.0);
            (row.into_iter().map(|r| r.1).collect(), self.kin.len() + 1 >= MOST)
        });
    }

    /// A few words back, where they can be seen now.
    fn tell(&mut self, words: &str) {
        if self.st.call {
            self.st.reply = words.into();
            self.st.folded = false;
        } else if self.st.typing() {
            self.st.hint = words.into();
        } else {
            self.confirm(words);
        }
        self.present_pill();
        self.refresh();
    }

    /// Words for the row or the notes, which act at once and reach no model. Returns whether that was all they were.
    pub(super) fn quick_words(&mut self, text: &str) -> bool {
        if self.visiting {
            return false;
        }
        if let Some(row) = notes::row(text) {
            let all = self.kin.len() + 1;
            match row {
                Row::Add => self.add_flick(),
                Row::Close if self.several() => self.close_flick(self.place),
                Row::Close => self.tell("This is the only Flick. Press × to put it away."),
                Row::Next if self.several() => self.turn_to((self.place + 1) % all),
                Row::Next => self.tell("There is only one Flick. Say “new Flick” to add another."),
                Row::Turn(n) if n <= all => self.turn_to(n - 1),
                Row::Turn(n) => self.tell(&format!("There is no Flick {n}. There {}.", if all == 1 { "is one".into() } else { format!("are {all}") })),
            }
            return true;
        }
        let said = notes::say(text, &self.marks.ids(), self.marks.pinned.is_some());
        match said {
            Some(Say::Next) => self.marks.step(1),
            Some(Say::Back) => self.marks.step(-1),
            Some(Say::Open(n, _)) => {
                self.marks.hovered = None;
                self.marks.pinned = Some(n);
            }
            Some(Say::Clear) => self.marks.clear(),
            None => return false,
        }
        self.show_marks();
        !matches!(said, Some(Say::Open(_, true)))
    }

    // ---------------------------------------------------------------- notes

    pub(super) fn put_marks(&mut self, list: Vec<Mark>) {
        for m in list {
            match m {
                Mark::Put([x, y, w, h], text, window) => {
                    let area = Area::new(x as f32, y as f32, w as f32, h as f32);
                    if self.visiting { self.kept.put(area, &text, window) } else { self.marks.add(area, &text, window, self.hue) }
                }
                Mark::Say(n, text) => if self.visiting { self.kept.rewrite(n, &text) } else { self.marks.rewrite(n, &text) },
            }
        }
        self.show_marks();
    }

    pub(super) fn show_marks(&mut self) {
        if !self.visiting {
            let r = if self.pill_visible { self.pill.rect() } else { RECT::default() };
            self.marks.pill = Area::new(r.left as f32, r.top as f32, (r.right - r.left) as f32, (r.bottom - r.top) as f32);
            self.marks.draw(&self.gfx, &self.theme);
            self.st.marked = self.marks.shown();
            self.dump_hits();
        }
    }

    pub(super) fn mark_window(&mut self, hwnd: HWND, msg: u32, lp: LPARAM) -> Option<LRESULT> {
        match msg {
            WM_MOUSEACTIVATE => return Some(LRESULT(MA_NOACTIVATE as isize)),
            WM_SETCURSOR => {
                let mut p = POINT::default();
                unsafe {
                    let _ = GetCursorPos(&mut p);
                    let _ = ScreenToClient(hwnd, &mut p);
                    let hand = self.marks.at(hwnd, p.x as f32, p.y as f32).is_some();
                    SetCursor(LoadCursorW(None, if hand { IDC_HAND } else { IDC_ARROW }).ok());
                }
                return Some(LRESULT(1));
            }
            WM_MOUSEMOVE => {
                let Some(id) = self.marks.number_at(hwnd) else { return Some(LRESULT(0)) };
                unsafe {
                    let mut tme = TRACKMOUSEEVENT { cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32, dwFlags: TME_LEAVE, hwndTrack: hwnd, dwHoverTime: 0 };
                    let _ = TrackMouseEvent(&mut tme);
                    let _ = KillTimer(Some(self.host), T_CARD);
                }
                // One you have just closed stays closed until the pointer comes back to it.
                if self.marks.hovered == Some(id) || self.marks.shut == Some(id) {
                    return Some(LRESULT(0));
                }
                self.marks.shut = None;
                self.marks.hovered = Some(id);
            }
            WM_MOUSELEAVE => {
                self.marks.shut = None;
                // Long enough to go from one number to the next without the note closing in between.
                unsafe { SetTimer(Some(self.host), T_CARD, 140, None); }
                return Some(LRESULT(0));
            }
            WM_LBUTTONUP => {
                let (x, y) = xy(lp);
                match self.marks.at(hwnd, x, y) {
                    Some(Press::Number(id)) => {
                        self.marks.toggle(id);
                        self.marks.shut = (self.marks.pinned != Some(id)).then_some(id);
                    }
                    Some(Press::Back) => self.marks.step(-1),
                    Some(Press::On) => self.marks.step(1),
                    Some(Press::Clear) => { self.marks.clear(); self.show_marks(); self.refresh(); return Some(LRESULT(0)); }
                    None => return Some(LRESULT(0)),
                }
            }
            _ => return None,
        }
        self.show_marks();
        Some(LRESULT(0))
    }

    // ---------------------------------------------------------------- a step at a time

    pub(super) fn put_guide(&mut self, q: serde_json::Value) {
        if q["hint"].is_null() { self.st.guide = Some(q.clone()); }
        if self.visiting { self.called = true; return; }
        self.marks.clear();
        self.st.marked = false;
        self.guide.show(&q, crate::marks::tint(self.hue));
        self.draw_guide();
    }
    pub(super) fn end_guide(&mut self) {
        self.st.guide = None;
        if !self.visiting && self.guide.on { self.guide.clear(); self.dump_hits(); }
    }
    pub(super) fn draw_guide(&mut self) {
        if self.visiting { return; }
        let r = if self.pill_visible { self.pill.rect() } else { RECT::default() };
        self.guide.pill = Area::new(r.left as f32, r.top as f32, (r.right - r.left) as f32, (r.bottom - r.top) as f32);
        self.guide.draw(&self.gfx, &self.theme);
        self.dump_hits();
    }
    pub(super) fn guide_window(&mut self, hwnd: HWND, msg: u32, lp: LPARAM) -> Option<LRESULT> {
        match msg {
            WM_MOUSEACTIVATE => return Some(LRESULT(MA_NOACTIVATE as isize)),
            WM_SETCURSOR => unsafe {
                let mut p = POINT::default();
                let _ = GetCursorPos(&mut p);
                let _ = ScreenToClient(hwnd, &mut p);
                let hand = self.guide.at(hwnd, p.x as f32, p.y as f32).is_some();
                SetCursor(LoadCursorW(None, if hand { IDC_HAND } else { IDC_ARROW }).ok());
                return Some(LRESULT(1));
            },
            WM_LBUTTONUP => {
                let (x, y) = xy(lp);
                match self.guide.at(hwnd, x, y) {
                    Some(crate::guide::Press::DoIt) => { self.end_guide(); self.dispatch("Do the rest for me".into(), false); }
                    Some(crate::guide::Press::Stop) => { self.end_guide(); self.stop(); self.refresh(); }
                    None => {}
                }
                return Some(LRESULT(0));
            }
            _ => None,
        }
    }

    // ---------------------------------------------------------------- private details, and Undo

    /// Enter, or the arrow: this one is saved or skipped, and the next one asked for.
    pub(super) fn card_next(&mut self) {
        let typed = self.ed.string();
        self.ed.set("");
        let Some(c) = &mut self.st.card else { return };
        if !c.next(&typed) { let v = std::mem::take(&mut c.values); return self.card_done(Some(v)); }
        self.refresh();
    }
    /// What was typed goes from here to the locked store. Nothing keeps it on the way.
    pub(super) fn card_done(&mut self, values: Option<std::collections::HashMap<String, String>>) {
        let Some(key) = self.st.card.as_ref().map(|c| c.key.clone()) else { return };
        self.send(Command::Card { key, values: values.filter(|v| !v.is_empty()) });
        self.card_gone();
    }
    pub(super) fn card_gone(&mut self) {
        let Some(c) = self.st.card.take() else { return };
        self.ed.set(&c.draft);
        self.st.inline = false;
        self.give_keys_back();
        if self.nook_attached && !self.visiting { self.hide_pill(); }
        self.refresh();
    }
    pub(super) fn take_back(&mut self) {
        if self.st.undoable.is_empty() || self.st.working() { return; }
        self.st.undoable.clear();
        let undo = std::mem::take(&mut self.st.undo);
        self.st.question = "Undo".into();
        self.st.answer.clear();
        self.st.outcome.clear();
        self.st.quick = true;
        self.st.status = "Putting it back".into();
        let id = self.generation;
        crate::util::spawn("undo", move || {
            let r = crate::kit::shared(&|_| {}).map(|k| k.call(serde_json::json!({"do": "desk", "args": ["undo", undo]}), |_| {}, std::sync::Arc::new(|_| serde_json::json!({"ok": false}))).1.recv().unwrap_or_default());
            let (ok, said) = match r { Ok(v) => (v["ok"] == true, v["said"].as_str().or(v["text"].as_str()).unwrap_or("").to_string()), Err(e) => (false, e) };
            crate::app::post(crate::app::AppEvent::Undone(id, ok, if said.is_empty() { if ok { "It’s all back where it was." } else { "That couldn’t be put back." }.into() } else { said }));
        });
        self.present_pill();
        self.refresh();
    }

    // ---------------------------------------------------------------- the windows beside the pill

    fn side(&self, width: f32) -> Option<Side> {
        let title = if width == PLUS { w!("New Flick") } else { w!("Waiting Flick") };
        let hwnd = unsafe {
            CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_NOREDIRECTIONBITMAP, w!("Flick.Pill"), title, WS_POPUP, 0, 0, 10, 10, None, None, Some(hinstance()), None)
        }.map_err(|e| log(&format!("row window: {e}"))).ok()?;
        Some(Side { win: Win::new(hwnd, &self.gfx), drawn: String::new(), at: (0, 0), glide: None, shown: false })
    }

    /// Room the row needs to the left and right of the pill, in pixels.
    pub(super) fn beside(&self) -> (i32, i32) {
        let unit = (CELL + GAP) * self.pill.scale();
        ((self.place as f32 * unit) as i32, ((self.kin.len() - self.place) as f32 * unit) as i32)
    }

    /// Slides the pill along when the row would run off the screen.
    fn make_room(&mut self) {
        if !self.pill.shown || self.drag.is_some() {
            return;
        }
        let r = self.pill.rect();
        let (x, y) = self.pill_origin(r.right - r.left, r.bottom - r.top, self.pill_area());
        if (x, y) == (r.left, r.top) {
            return;
        }
        if !self.theme.reduced_motion && unsafe { SetTimer(Some(self.host), T_DOCK, 15, None) } != 0 {
            self.dock = Some((now(), r, x, y));
        } else {
            self.pill.place(x, y, r.right - r.left, r.bottom - r.top, false);
        }
    }

    fn offered(&self) -> bool {
        self.kin.len() + 1 < MOST && !self.st.setup && (self.several() || self.near || self.st.underway() || self.writing())
    }

    /// Draws the waiting ones and the +, and puts them beside the pill.
    pub(super) fn draw_row(&mut self) {
        if self.visiting || !self.pill_visible || self.nook_attached {
            return;
        }
        if self.plus.is_none() && self.offered() {
            self.plus = self.side(PLUS);
        }
        let s = self.pill.scale();
        let margin = self.pill.layer.as_ref().map_or(0, |l| l.margin);
        let place = self.place;
        let (gfx, theme) = (&self.gfx, self.theme);
        for (k, n) in self.kin.iter_mut().enumerate() {
            let th = pill::own(&theme, n.hue);
            let order = notes::order(k, place);
            let tip = pill::parked_title(&n.st, order + 1);
            let (hover, pressed) = (n.side.win.hover, n.side.win.pressed);
            let st = &n.st;
            let key = format!("{order} {s} {} {} {} {hover:?} {pressed:?} {tip} {} {} {} {} {} {}", theme.dark, theme.solid, theme.high_contrast, st.working(), st.call, st.paused, st.unread, st.pill_mark(), st.words().is_empty());
            if n.side.drawn != key {
                n.side.paint(gfx, &th, CELL, crate::pill::ROW, s, margin, |p, x, y, hits| pill::waiting(p, st, &th, x, y, order as u8, &tip, hover, pressed, hits));
                n.side.drawn = key;
            }
        }
        if let Some(plus) = &mut self.plus {
            let (hover, pressed) = (plus.win.hover, plus.win.pressed);
            let key = format!("{s} {} {} {} {hover:?} {pressed:?}", theme.dark, theme.solid, theme.high_contrast);
            if plus.drawn != key {
                plus.paint(gfx, &theme, PLUS, PLUS, s, margin, |p, x, y, hits| { pill::plus(p, &theme, x, y, hover, pressed, hits); None });
                plus.drawn = key;
            }
        }
        self.place_row(true);
    }

    pub(super) fn place_row(&mut self, glide: bool) {
        let on = self.pill_visible && self.pill.shown && !self.nook_attached;
        let offered = self.offered();
        let s = self.pill.scale();
        let r = self.pill.rect();
        let m = self.pill.layer.as_ref().map_or(0, |l| l.margin);
        let unit = ((CELL + GAP) * s) as i32;
        let gap = (GAP * s) as i32;
        let (left, right) = (r.left + m, r.right - m);
        let (before, after) = (self.place as i32, (self.kin.len() - self.place) as i32);
        let wa = self.pill_area();
        let (gfx, theme, host) = (&self.gfx, self.theme, self.host);
        let mut moving = false;
        let mut leaving = false;
        for (k, n) in self.kin.iter_mut().enumerate() {
            let k = k as i32;
            let (x, from) = if k < before { (left - (before - k) * unit, 1.0) } else { (right + gap + (k - before) * unit, -1.0) };
            if on { moving |= n.side.put(gfx, &theme, (x - m, r.top), from * 12.0 * s, glide); } else { leaving |= n.side.leave(gfx, &theme, s); }
        }
        if let Some(plus) = &mut self.plus {
            let size = (PLUS * s) as i32;
            let end = right + after * unit + gap;
            // At the right edge of the screen it goes to the other end of the row.
            let (x, from) = if end + size > wa.right { (left - before * unit - gap - size, 1.0) } else { (end, -1.0) };
            let y = r.top + ((crate::pill::ROW - PLUS) / 2.0 * s) as i32;
            if on && offered { moving |= plus.put(gfx, &theme, (x - m, y), from * 10.0 * s, glide); } else { leaving |= plus.leave(gfx, &theme, s); }
        }
        unsafe {
            if moving { SetTimer(Some(host), T_ROW, 15, None); }
            if leaving { SetTimer(Some(host), T_ROW_GONE, if theme.reduced_motion { 1 } else { 120 }, None); }
        }
    }

    /// One frame of the row moving over: a soft spring, a little past its place and back.
    pub(super) fn step_row(&mut self) {
        let mut moving = false;
        for side in self.kin.iter_mut().map(|n| &mut n.side).chain(self.plus.as_mut()) {
            let Some((start, a, b)) = side.glide else { continue };
            let t = (now() - start).max(0.0);
            let k = if t > 0.56 { 1.0 } else { 1.0 - (-9.5 * t).exp() * ((13.0 * t).cos() + 9.5 / 13.0 * (13.0 * t).sin()) };
            let mix = |a: i32, b: i32| a + ((b - a) as f64 * k).round() as i32;
            side.at = (mix(a.0, b.0), mix(a.1, b.1));
            if t > 0.56 { side.glide = None } else { moving = true }
            side.show();
        }
        if !moving {
            unsafe { let _ = KillTimer(Some(self.host), T_ROW); }
            self.dump_hits();
        }
    }

    pub(super) fn hide_gone(&mut self) {
        for side in self.kin.iter_mut().map(|n| &mut n.side).chain(self.plus.as_mut()).filter(|s| !s.shown) {
            unsafe { let _ = ShowWindow(side.win.hwnd, SW_HIDE); }
        }
    }

    pub(super) fn beside_pill(&mut self, hwnd: HWND) -> Option<&mut Side> {
        self.kin.iter_mut().map(|n| &mut n.side).chain(self.plus.as_mut()).find(|s| s.win.hwnd == hwnd)
    }

    /// The pointer is on the row, or was a moment ago: long enough to cross the gap to the +.
    pub(super) fn point_at_row(&mut self, on: bool) {
        unsafe {
            if on { let _ = KillTimer(Some(self.host), T_NEAR); } else { SetTimer(Some(self.host), T_NEAR, 700, None); }
        }
        if on && !self.near {
            self.near = true;
            self.draw_row();
            self.dump_hits();
        }
    }

    pub(super) fn side_window(&mut self, hwnd: HWND, msg: u32, lp: LPARAM) -> Option<LRESULT> {
        let side = self.beside_pill(hwnd)?;
        match msg {
            WM_MOUSEACTIVATE => return Some(LRESULT(MA_NOACTIVATE as isize)),
            WM_NCHITTEST => {
                let (x, y) = xy(lp);
                let r = side.win.rect();
                let m = side.win.layer.as_ref().map_or(0, |l| l.margin);
                let inside = x as i32 >= r.left + m && (x as i32) < r.right - m && y as i32 >= r.top + m && (y as i32) < r.bottom - m;
                return Some(LRESULT(if inside { HTCLIENT as isize } else { HTTRANSPARENT as isize }));
            }
            WM_SETCURSOR => {
                unsafe { SetCursor(LoadCursorW(None, IDC_HAND).ok()); }
                return Some(LRESULT(1));
            }
            WM_MOUSEMOVE => {
                let (x, y) = xy(lp);
                unsafe {
                    let mut tme = TRACKMOUSEEVENT { cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32, dwFlags: TME_LEAVE, hwndTrack: hwnd, dwHoverTime: 0 };
                    let _ = TrackMouseEvent(&mut tme);
                }
                let changed = side.win.track(x, y);
                self.point_at_row(true);
                if !changed { return Some(LRESULT(0)); }
            }
            WM_MOUSELEAVE => {
                side.win.hover = None;
                side.win.pressed = None;
                self.point_at_row(false);
            }
            WM_LBUTTONDOWN | WM_LBUTTONDBLCLK => {
                let (x, y) = xy(lp);
                side.win.pressed = side.win.at(x, y).map(|h| h.act);
            }
            WM_LBUTTONUP => {
                let (x, y) = xy(lp);
                let pressed = side.win.pressed.take();
                let act = side.win.at(x, y).map(|h| h.act).filter(|a| Some(*a) == pressed);
                if let Some(a) = act {
                    self.act(a);
                    return Some(LRESULT(0));
                }
            }
            WM_CLOSE => return Some(LRESULT(0)),
            _ => return None,
        }
        self.draw_row();
        Some(LRESULT(0))
    }

    pub(super) fn row_hits(&self) -> Vec<serde_json::Value> {
        self.kin.iter().map(|n| &n.side).chain(self.plus.as_ref()).filter(|s| s.shown && s.glide.is_none()).flat_map(|s| {
            let r = s.win.rect();
            s.win.hits.iter().map(move |h| serde_json::json!({"act": format!("{:?}", h.act), "x": r.left + ((h.r.left + h.r.right) / 2.0) as i32, "y": r.top + ((h.r.top + h.r.bottom) / 2.0) as i32})).collect::<Vec<_>>()
        }).collect()
    }
}

impl Kin {
    pub(super) fn words(&mut self) -> &mut Editor {
        &mut self.ed
    }
}

impl Side {
    #[allow(clippy::too_many_arguments)]
    fn paint(&mut self, gfx: &Gfx, th: &Theme, w: f32, h: f32, s: f32, margin: i32, f: impl FnOnce(&Painter, f32, f32, &mut Vec<ui::Hit>) -> Option<(f32, f32)>) {
        let Some(layer) = self.win.layer.as_mut() else { return };
        let (w, h) = ((w * s).ceil(), (h * s).ceil());
        let _ = layer.shape(gfx, th, w as i32, h as i32, h / 2.0, margin, false);
        let dw = gfx.dwrite.clone();
        let (mut hits, mut dots) = (vec![], None);
        let r = layer.draw(|dc| {
            let p = Painter { dc: Some(dc), dw: &dw, s };
            surface(&p, th, margin as f32, w, h, h / 2.0);
            dots = f(&p, margin as f32, margin as f32, &mut hits);
        });
        if let Err(e) = r {
            log(&format!("draw row: {e}"));
        }
        let _ = layer.beat(gfx, dots, s, th.signal, th.reduced_motion);
        self.win.set_hits(hits);
    }

    fn show(&self) {
        let (w, h) = self.win.layer.as_ref().map_or((0, 0), |l| (l.w, l.h));
        self.win.place(self.at.0, self.at.1, w, h, true);
    }

    /// Returns whether it has to be moved over the next frames.
    fn put(&mut self, gfx: &Gfx, th: &Theme, to: (i32, i32), from: f32, glide: bool) -> bool {
        if !std::mem::replace(&mut self.shown, true) {
            self.at = to;
            self.glide = None;
            self.show();
            if let Some(l) = &self.win.layer {
                let _ = l.emerge(gfx, th, from);
            }
            return false;
        }
        let going = self.glide.map_or(self.at, |g| g.2);
        if going == to {
            return self.glide.is_some();
        }
        if glide && !th.reduced_motion {
            self.glide = Some((now(), self.at, to));
            return true;
        }
        self.glide = None;
        self.at = to;
        self.show();
        false
    }

    fn leave(&mut self, gfx: &Gfx, th: &Theme, s: f32) -> bool {
        let was = std::mem::replace(&mut self.shown, false);
        self.glide = None;
        if was {
            if let Some(l) = &self.win.layer {
                let _ = l.appear(gfx, th, false, s);
            }
        }
        was
    }

    fn hide(&mut self) {
        self.shown = false;
        self.glide = None;
        self.drawn.clear();
        self.win.hover = None;
        self.win.pressed = None;
        unsafe { let _ = ShowWindow(self.win.hwnd, SW_HIDE); }
    }
}
