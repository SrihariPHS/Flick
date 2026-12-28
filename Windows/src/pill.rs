//! The pill is all of Flick: ask, watch, talk, read, approve and follow up. Settings has its
//! own box. A port of the Mac's `Activity` view.
//!
//! The width never changes and neither does the row that says what Flick is doing. Only a
//! reply, an approval or the typing row adds height.

use windows::Win32::Graphics::Direct2D::Common::D2D_RECT_F;
use windows::Win32::Graphics::Direct2D::D2D1_ANTIALIAS_MODE_ALIASED;
use windows::Win32::Graphics::DirectWrite::*;

use crate::editor::Editor;
use crate::gfx::{rect, Align, Painter};
use crate::icons;
use crate::state::{glyph, State};
use crate::theme::{text_font, Rgba, Theme};
use crate::ui::{Act, Hit};

pub const G_MIC: char = '\u{E720}';
pub const G_CLOSE: char = '\u{E711}';
pub const G_UP_CHEVRON: char = '\u{E70E}';
pub const G_DOWN_CHEVRON: char = '\u{E70D}';
pub const G_ADD: char = '\u{E710}';

pub const WIDTH: f32 = 408.0;
pub const ROW: f32 = 48.0;
pub const RADIUS: f32 = 24.0;
/// A waiting Flick, and the button for a new one.
pub const CELL: f32 = 90.0;
pub const PLUS: f32 = 36.0;
/// Text the size you type in.
const TEXT: f32 = 15.0;
const LINE: f32 = 20.0;
const WHITE: Rgba = Rgba(1.0, 1.0, 1.0, 1.0);

pub struct Look<'a> {
    pub st: &'a State,
    pub th: &'a Theme,
    pub ed: &'a Editor,
    pub hover: Option<Act>,
    pub pressed: Option<Act>,
    pub focus: Option<Act>,
    /// The pill has the keyboard.
    pub writing: bool,
    pub caret_on: bool,
    pub scroll: f32,
    pub reply_scroll: f32,
    /// The tallest a reply may be, in pixels.
    pub reply_limit: f32,
    pub now: f64,
    /// How wide it is. In the window it is the bar along the bottom, where the reply is above it and nothing closes it.
    pub width: f32,
    /// How strongly Settings shows.
    pub gear: f32,
}

/// Where the text field sits, for hit testing and the IME, and how far things can scroll.
#[derive(Default, Clone)]
pub struct Field {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
    pub line: f32,
    pub layout: Option<IDWriteTextLayout>,
    pub caret: (f32, f32),
    pub content_h: f32,
    pub reply_h: f32,
    pub reply_content: f32,
    /// The centre of the three working dots, which the compositor draws and moves.
    pub dots: Option<(f32, f32)>,
}

fn clock(secs: f64) -> String {
    let s = secs.max(0.0) as u64;
    if s >= 3600 {
        format!("{}:{:02}:{:02}", s / 3600, (s / 60) % 60, s % 60)
    } else {
        format!("{}:{:02}", s / 60, s % 60)
    }
}

/// "Opened Notepad." fits where you type, so it needs no box of its own.
pub fn brief(p: &Painter, st: &State) -> bool {
    st.may_be_brief() && p.measure(st.words().trim(), text_font(), TEXT, DWRITE_FONT_WEIGHT_MEDIUM) <= (WIDTH - 152.0 - if st.undoes() { 66.0 } else { 0.0 } - if st.marked { 104.0 } else { 0.0 }) * p.s
}

fn placeholder(st: &State) -> &'static str {
    if st.card.is_some() {
        "Type it here, or Enter to skip"
    } else if st.background_next {
        "Name the app and task…"
    } else if st.working() {
        "Add to this task…"
    } else if st.call {
        "Type a message…"
    } else if st.words().is_empty() {
        "Ask Flick…"
    } else {
        "Ask a follow-up…"
    }
}

/// The theme in one Flick's own colour, to tell them apart at a glance. Orange and red stay for muted, needing you and
/// hanging up.
pub fn own(th: &Theme, hue: usize) -> Theme {
    let mut t = *th;
    if hue > 0 && !th.high_contrast {
        let c = [(0x75C4FF, 0x085CB3), (0xC4ADFF, 0x6B47C7), (0xFFA1CC, 0xB8266E), (0xDBE378, 0x666305)][(hue - 1).min(3)];
        t.signal = Rgba::hex(if th.dark { c.0 } else { c.1 }, 1.0);
    }
    t
}

/// What a Flick is doing, as one mark. Returns where the working dots go.
fn status(p: &Painter, st: &State, th: &Theme, ix: f32, cy: f32, quiet: Rgba, open: bool) -> Option<(f32, f32)> {
    let s = p.s;
    if st.card.is_some() {
        p.glyph('\u{E72E}', 17.0, rect(ix - 14.0 * s, cy - 14.0 * s, 28.0 * s, 28.0 * s), th.signal);
    } else if st.learning && !st.working() {
        p.glyph('\u{E7B3}', 17.0, rect(ix - 14.0 * s, cy - 14.0 * s, 28.0 * s, 28.0 * s), th.signal);
    } else if st.access.is_some() {
        icons::hand(p, ix, cy, if open { th.signal } else { th.warning });
    } else if st.working() {
        return Some((ix, cy));
    } else if st.call && !st.paused && (open || !st.unread) {
        for (i, k) in [8.0, 14.0, 18.0, 13.0, 8.0].iter().enumerate() {
            let h = if st.muted { 3.0 } else if th.reduced_motion { 12.0 } else { 4.0 + (st.level as f32).min(1.0) * k };
            let ink = if !st.muted { th.signal } else if open { quiet } else { th.signal.alpha(0.75) };
            p.fill_round(rect(ix + (i as f32 * 5.0 - 11.25) * s, cy - h * s / 2.0, 2.5 * s, h * s), 1.25 * s, ink);
        }
    } else if !open && st.words().is_empty() && !st.paused && !st.needs_help() {
        p.fill_circle(ix, cy, 4.0 * s, th.signal);
    } else {
        let name = st.pill_mark();
        let ink = if st.needs_help() || st.spent() { th.warning } else { th.signal };
        if name == "stop" {
            icons::stop(p, ix, cy, 11.0, quiet);
        } else if !icons::mark(p, name, ix, cy, ink) {
            p.glyph(glyph(name), 17.0, rect(ix - 14.0 * s, cy - 14.0 * s, 28.0 * s, 28.0 * s), ink);
        }
    }
    None
}

/// How a waiting Flick is described when you point at it.
pub fn parked_title(st: &State, n: usize) -> String {
    let state = if st.call && !st.working() && st.access.is_none() && !st.paused { "Muted".into() } else { st.pill_title() };
    let about = if st.private { String::new() } else { crate::text::clip(st.asked(), 60) };
    format!("Flick {n} · {state}{}", if about.is_empty() { String::new() } else { format!(" · “{about}”") })
}

/// A Flick that waits. A click on it opens it again, and its one button ends what it is doing.
#[allow(clippy::too_many_arguments)]
pub fn waiting(p: &Painter, st: &State, th: &Theme, ox: f32, oy: f32, n: u8, tip: &str, hover: Option<Act>, pressed: Option<Act>, hits: &mut Vec<Hit>) -> Option<(f32, f32)> {
    let s = p.s;
    let (w, h) = (CELL * s, ROW * s);
    let cy = oy + h / 2.0;
    let quiet = if th.high_contrast { th.text } else { th.text.alpha(if th.dark { 0.70 } else { 0.66 }) };
    let all = rect(ox, oy, w, h);
    if hover == Some(Act::Turn(n)) {
        p.fill_round(all, h / 2.0, th.text.alpha(if pressed.is_some() { 0.13 } else { 0.07 }));
    }
    hits.push(Hit { act: Act::Turn(n), r: all, name: String::new(), tip: tip.into(), enabled: true });
    let dots = status(p, st, th, ox + 26.0 * s, cy, quiet, false);
    let r = rect(ox + w - 40.0 * s, cy - 16.0 * s, 32.0 * s, 32.0 * s);
    let (act, tip) = if st.call { (Act::HangUp(n), if st.working() { "End call · the task continues" } else { "End call" }) }
        else if st.working() { (Act::StopFlick(n), "Stop") } else { (Act::CloseFlick(n), "Close this Flick") };
    let (over, down) = (hover == Some(act), pressed == Some(act));
    let (cx, radius) = ((r.left + r.right) / 2.0, 16.0 * s);
    if st.call {
        p.fill_round(r, radius, if down { th.danger.alpha(0.76) } else if over { th.danger.mix(WHITE, 0.12) } else { th.danger });
        icons::phone_down(p, cx, cy, th.on_danger);
    } else {
        if over { p.fill_round(r, radius, th.text.alpha(if down { 0.2 } else { 0.12 })); }
        if st.working() { icons::stop(p, cx, cy, 10.0, th.text) } else { p.glyph(G_CLOSE, 11.0, r, th.text) }
    }
    hits.push(Hit { act, r, name: String::new(), tip: tip.into(), enabled: true });
    dots
}

/// The button a new Flick comes out of.
pub fn plus(p: &Painter, th: &Theme, ox: f32, oy: f32, hover: Option<Act>, pressed: Option<Act>, hits: &mut Vec<Hit>) {
    let r = rect(ox, oy, PLUS * p.s, PLUS * p.s);
    if hover.is_some() {
        p.fill_round(r, PLUS * p.s / 2.0, th.text.alpha(if pressed.is_some() { 0.16 } else { 0.1 }));
    }
    p.glyph(G_ADD, 14.0, r, th.text);
    hits.push(Hit { act: Act::NewFlick, r, name: String::new(), tip: "New Flick · Ctrl+T".into(), enabled: true });
}

/// Lays out (and with a context, draws) the pill. Returns the shape's size in pixels.
pub fn pill(p: &Painter, l: &Look, ox: f32, oy: f32, hits: &mut Vec<Hit>, field: &mut Field) -> (f32, f32) {
    let s = p.s;
    let st = l.st;
    let th = l.th;
    let w = l.width * s;
    let quiet = if th.high_contrast { th.text } else { th.text.alpha(if th.dark { 0.70 } else { 0.66 }) };
    // Done as asked: what changed on the screen is the answer, so this is all there is to see.
    if st.tick && !st.working() && st.access.is_none() {
        let side = ROW * s;
        hits.push(Hit { act: Act::Composer, r: rect(ox, oy, side, side), name: "Done".into(), tip: String::new(), enabled: true });
        p.glyph(glyph("checkmark.circle.fill"), 24.0, rect(ox, oy, side, side), th.signal);
        return (side, side);
    }
    let brief = brief(p, st);
    let reads = !st.words().is_empty() && !brief && st.access.is_none();
    let mut y = oy;

    // Every control is the same 32-point target, lit where it can be pressed.
    let key = |hits: &mut Vec<Hit>, r: D2D_RECT_F, act: Act, tip: &str, enabled: bool, fill: Option<Rgba>, ink: Rgba, draw: &dyn Fn(f32, f32, Rgba)| {
        let down = l.pressed == Some(act) && enabled;
        let over = l.hover == Some(act) && enabled;
        let radius = (r.bottom - r.top) / 2.0;
        match fill {
            Some(c) => p.fill_round(r, radius, if down { c.alpha(0.76) } else if over { c.mix(Rgba(WHITE.0, WHITE.1, WHITE.2, c.3), 0.12) } else if enabled { c } else { c.alpha(0.4) }),
            None if down => p.fill_round(r, radius, th.text.alpha(0.2)),
            None if over => p.fill_round(r, radius, th.text.alpha(0.12)),
            None => {}
        }
        draw((r.left + r.right) / 2.0, (r.top + r.bottom) / 2.0, if enabled { ink } else { ink.alpha(0.38) });
        if l.focus == Some(act) {
            p.stroke_round(r, radius, if fill.is_some() { th.text } else { th.signal }, 2.0 * s);
        }
        hits.push(Hit { act, r, name: String::new(), tip: tip.into(), enabled });
    };
    let word = |hits: &mut Vec<Hit>, r: D2D_RECT_F, act: Act| {
        let (label, tip) = match act { Act::Shown => ("Done", "That’s how it’s done"), Act::UndoIt => ("Undo", st.undoable.as_str()), Act::UseOther => (if st.offer == "Claude" { "Use Claude" } else { "Use ChatGPT" }, "Carry on with it now"), _ => ("Clear notes", "Take the numbered notes off the screen") };
        let main = act == Act::Shown;
        key(hits, r, act, tip, true, Some(if main { th.accent } else { th.text.alpha(0.11) }), if main { th.on_accent } else { th.text }, &|_, _, c| {
            p.text(label, text_font(), 13.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, r, c, Align::Center);
        });
    };
    let icon = |g: char, size: f32| move |cx: f32, cy: f32, ink: Rgba| p.glyph(g, size, rect(cx - 16.0 * s, cy - 16.0 * s, 32.0 * s, 32.0 * s), ink);

    // ---------------------------------------------------------------- what Flick is doing
    let header = st.underway() || reads || st.learning;
    if header {
        let row = ROW * s;
        let cy = y + row / 2.0;
        hits.push(Hit { act: if st.access.is_some() { Act::Body } else { Act::Composer }, r: rect(ox, y, w, row), name: String::new(), tip: String::new(), enabled: true });

        let ix = ox + 26.0 * s;
        field.dots = status(p, st, th, ix, cy, quiet, true);

        // The controls keep to the right edge, so the words never move them.
        let mut keys: Vec<(Act, f32)> = vec![];
        // While work is visible, keep the row to the three plain controls people need.
        // Opening the typing row restores the composer controls below it.
        if st.underway() && st.access.is_none() && st.card.is_none() && !st.inline && !st.call {
            keys.push((Act::Add, 32.0));
        } else if st.underway() && st.access.is_none() && st.card.is_none() && !st.call {
            keys.push((Act::TypeMessage, 32.0));
        }
        if reads {
            keys.push((Act::Fold, 32.0));
        }
        if st.learning && !st.working() {
            keys.push((Act::Shown, 58.0));
        }
        if st.undoes() {
            keys.push((Act::UndoIt, 62.0));
        }
        if st.marked && !st.working() && st.access.is_none() {
            keys.push((Act::ClearNotes, 100.0));
        }
        if st.paused && !st.offer.is_empty() {
            keys.push((Act::UseOther, 108.0));
        }
        if st.paused {
            keys.extend([(Act::Resume, 32.0), (Act::Discard, 32.0)]);
        }
        if st.busy && st.card.is_none() && !st.working() {
            keys.push((Act::MoveBehind, 32.0));
            keys.push((Act::Pause, 32.0));
        }
        if st.working() && !st.call {
            // Keep the legacy hit target for existing keyboard and accessibility users.
            // The ellipsis menu exposes the same action in the compact layout.
            keys.push((Act::Pause, 32.0));
            keys.push((Act::Stop, 32.0));
        }
        if !st.call && !st.inline && st.underway() {
            keys.push((Act::Close, 32.0));
        }
        if st.call {
            keys.extend([(Act::Mute, 32.0), (Act::EndCall, 40.0)]);
        }
        let taken = keys.iter().map(|k| k.1).sum::<f32>() + keys.len().saturating_sub(1) as f32 * 4.0;
        let mut x = ox + w - (8.0 + taken) * s;
        let mut right = x - if keys.is_empty() { 8.0 } else { 10.0 } * s;
        for (act, kw) in keys {
            let r = rect(x, cy - 16.0 * s, kw * s, 32.0 * s);
            match act {
                Act::Fold => key(hits, r, act, if st.folded { "Show reply" } else { "Hide reply" }, true, None, th.text, &icon(if st.folded { G_DOWN_CHEVRON } else { G_UP_CHEVRON }, 12.0)),
                Act::Shown | Act::UndoIt | Act::ClearNotes | Act::UseOther => word(hits, r, act),
                Act::Resume => key(hits, r, act, "Resume", st.ready, None, th.text, &|cx, cy, c| icons::play(p, cx, cy, c)),
                Act::Discard => key(hits, r, act, "Discard this task", true, None, th.text, &|cx, cy, c| icons::stop(p, cx, cy, 10.0, c)),
                Act::Add => key(hits, r, act, "Add something…", true, None, th.text, &|cx, cy, c| { p.text("…", text_font(), 20.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(cx - 16.0 * s, cy - 16.0 * s, 32.0 * s, 32.0 * s), c, Align::Center); }),
                Act::TypeMessage => key(hits, r, act, "Type to Flick", true, None, if st.inline { th.signal } else { th.text }, &icon('\u{E765}', 16.0)),
                Act::Close => key(hits, r, act, if st.working() || st.card.is_some() { "Hide · Flick carries on" } else { "Hide Flick" }, true, None, th.text, &icon(G_CLOSE, 11.0)),
                Act::MoveBehind => key(hits, r, act, if st.background { "Working in the background" } else { "Move task to background" }, !st.background, None, if st.background { th.warning } else { th.text }, &icon('\u{E8C8}', 15.0)),
                Act::Pause => key(hits, r, act, "Pause", true, None, th.text, &|cx, cy, c| icons::pause(p, cx, cy, c)),
                Act::Stop => key(hits, r, act, if st.call { "Stop the task and stay on the call" } else { "Stop" }, true, None, th.text, &|cx, cy, c| icons::stop(p, cx, cy, 10.0, c)),
                Act::Mute => {
                    let fill = if st.muted { th.warning } else { th.text.alpha(0.1) };
                    let tip = match (st.muted, st.voice_unmute) {
                        (true, true) => "Unmute, or say “unmute”",
                        (true, false) => "Unmute",
                        _ => "Mute, or say “mute”",
                    };
                    key(hits, r, act, tip, true, Some(fill), if st.muted { Rgba(0.0, 0.0, 0.0, 1.0) } else { th.text }, &|cx, cy, c| icons::mic(p, cx, cy, c, st.muted.then_some(fill)));
                }
                _ => key(hits, r, act, if st.working() { "End call · the task continues" } else { "End call" }, true, Some(th.danger), th.on_danger, &|cx, cy, c| icons::phone_down(p, cx, cy, c)),
            }
            x += (kw + 4.0) * s;
        }
        if st.call {
            let t = clock(l.now - st.call_started);
            let measure = Painter { dc: None, dw: p.dw, s };
            let tw = measure.text_tabular(&t, text_font(), 12.0, DWRITE_FONT_WEIGHT_MEDIUM, 0.0, 0.0, quiet);
            p.text_tabular(&t, text_font(), 12.0, DWRITE_FONT_WEIGHT_MEDIUM, right - tw, cy, quiet);
            right -= tw + 8.0 * s;
        }

        let tx = ox + 48.0 * s;
        let tw = (right - tx).max(1.0);
        let note = st.pill_note();
        let title = match st.download {
            Some(d) if st.call => format!("Getting speech · {}%", (d * 100.0).round() as i64),
            _ => st.pill_title(),
        };
        if note.is_empty() {
            p.text(&title, text_font(), 14.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(tx, cy - 11.0 * s, tw, 22.0 * s), th.text, Align::Left);
        } else {
            p.text(&title, text_font(), 14.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(tx, cy - 18.0 * s, tw, 20.0 * s), th.text, Align::Left);
            let r = rect(tx, cy + 1.0 * s, tw, 17.0 * s);
            let note = note.replace(['\r', '\n'], " ");
            if st.call && st.added.is_empty() {
                // What was heard loses its start, so the newest words stay in view.
                p.text_head(&note, text_font(), 12.0, DWRITE_FONT_WEIGHT_NORMAL, false, r, quiet);
            } else {
                p.text(&note, text_font(), 12.0, DWRITE_FONT_WEIGHT_NORMAL, r, quiet, Align::Left);
            }
        }
        y += row;
    }

    // ---------------------------------------------------------------- what needs reading
    let inner = w - 32.0 * s;
    if let Some(a) = &st.access {
        if let Some(t) = p.layout(&a.message, text_font(), TEXT, DWRITE_FONT_WEIGHT_MEDIUM, inner, 0, false) {
            let h = Painter::text_size(&t).1.min(LINE * 6.0 * s);
            clipped(p, rect(ox + 16.0 * s, y + 2.0 * s, inner, h), || p.draw_layout(&t, ox + 16.0 * s, y + 2.0 * s, th.text));
            hits.push(Hit { act: Act::Body, r: rect(ox, y, w, h + 2.0 * s), name: String::new(), tip: if h < Painter::text_size(&t).1 { a.message.clone() } else { String::new() }, enabled: true });
            y += h + 14.0 * s;
        }
        // The files it is about, by name.
        for line in a.lines.iter().take(6) {
            let r = rect(ox + 16.0 * s, y - 6.0 * s, inner, 18.0 * s);
            p.text(line, text_font(), 13.0, DWRITE_FONT_WEIGHT_NORMAL, r, quiet, Align::Left);
            y += 19.0 * s;
        }
        let always = (a.scope.is_some() || a.lasting) && !st.private;
        let allow = if always { "Always allow" } else { "Allow" };
        let bold = DWRITE_FONT_WEIGHT_SEMI_BOLD;
        let mut x = ox + w - 16.0 * s;
        for (act, label, tip) in [(Act::Allow, allow, if always { "Allow, and remember for this app" } else { "Allow this step" }), (Act::Deny, "Deny", "Don’t let this step run")] {
            let bw = (p.measure(label, text_font(), 14.0, bold) + 32.0 * s).max(64.0 * s);
            let r = rect(x - bw, y, bw, 32.0 * s);
            let main = act == Act::Allow;
            key(hits, r, act, tip, true, Some(if main { th.accent } else { th.text.alpha(0.11) }), if main { th.on_accent } else { th.text }, &|_, _, c| {
                p.text(label, text_font(), 14.0, bold, r, c, Align::Center);
            });
            x -= bw + 8.0 * s;
        }
        y += 46.0 * s;
    } else if reads && !st.folded {
        if let Some(t) = p.layout(st.words().trim(), text_font(), if st.call { 17.0 } else { TEXT }, DWRITE_FONT_WEIGHT_NORMAL, inner, 0, false) {
            unsafe {
                let _ = t.SetLineSpacing(DWRITE_LINE_SPACING_METHOD_PROPORTIONAL, 1.12, 0.85);
            }
            let content = Painter::text_size(&t).1 + 15.0 * s;
            let h = content.min(l.reply_limit);
            field.reply_h = h;
            field.reply_content = content;
            let at = l.reply_scroll.clamp(0.0, content - h);
            let area = rect(ox, y, w, h);
            clipped(p, area, || p.draw_layout(&t, ox + 16.0 * s, y + 2.0 * s - at, th.text));
            hits.push(Hit { act: Act::Body, r: area, name: String::new(), tip: String::new(), enabled: true });
            if content > h + 1.0 {
                let track = h - 12.0 * s;
                let thumb = (track * h / content).max(24.0 * s);
                p.fill_round(rect(ox + w - 7.0 * s, y + 4.0 * s + (track - thumb) * at / (content - h), 3.0 * s, thumb), 1.5 * s, th.text.alpha(if l.hover == Some(Act::Body) { 0.4 } else { 0.22 }));
            }
            y += h;
        }
        if let Some(c) = st.choices.as_ref().filter(|_| !st.working()) {
            y = cards(p, l, c, ox, y, hits, quiet, &key);
        }
    }

    // ---------------------------------------------------------------- where you type
    if st.typing() {
        if header {
            p.line(ox + 14.0 * s, y, ox + w - 14.0 * s, y, th.stroke, s);
        }
        y = extras(p, l, ox, y, hits, quiet, &key);
        y = typing(p, l, ox, y, hits, field, quiet, brief, !header, &key, &word);
    }

    // The grip along the top edge moves the pill. Double-click puts it back.
    p.fill_round(rect(ox + w / 2.0 - 14.0 * s, oy + 3.0 * s, 28.0 * s, 3.0 * s), 1.5 * s, th.text.alpha(if l.hover.is_some() { 0.34 } else { 0.16 }));
    hits.push(Hit { act: Act::Grip, r: rect(ox + w / 2.0 - 60.0 * s, oy, 120.0 * s, 8.0 * s), name: String::new(), tip: "Drag to move · Double-click to reset".into(), enabled: true });
    (w, y - oy)
}

/// The things to pick from: number, name, what sets it apart, price and its page. Then the day and the number, if a
/// booking still needs them.
#[allow(clippy::too_many_arguments)]
fn cards(p: &Painter, l: &Look, c: &crate::choices::Choices, ox: f32, mut y: f32, hits: &mut Vec<Hit>, quiet: Rgba, key: &Key) -> f32 {
    let (s, th, w) = (p.s, l.th, l.width * p.s);
    let words = w - 100.0 * s;
    for (i, item) in c.items.iter().enumerate() {
        let n = i as u8;
        let price = if item.price.is_empty() { "Price on their page" } else { &item.price };
        let parts: Vec<_> = [(item.name.as_str(), 14.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, th.text), (item.note.as_str(), 12.0, DWRITE_FONT_WEIGHT_NORMAL, quiet), (price, 13.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, if item.price.is_empty() { quiet } else { th.text })]
            .into_iter().filter(|x| !x.0.is_empty()).filter_map(|(text, size, weight, ink)| p.layout(text, text_font(), size, weight, words, 2, false).map(|t| (t, ink))).collect();
        let h = parts.iter().map(|x| Painter::text_size(&x.0).1 + 2.0 * s).sum::<f32>() + 14.0 * s;
        let row = rect(ox + 8.0 * s, y, w - 16.0 * s, h);
        let chosen = c.chosen == Some(n);
        if chosen || l.hover == Some(Act::Pick(n)) { p.fill_round(row, 12.0 * s, th.text.alpha(if chosen { 0.12 } else { 0.08 })); }
        hits.push(Hit { act: Act::Pick(n), r: rect(row.left, y, w - 56.0 * s, h), name: format!("Option {}. {}. {price}. {}", i + 1, item.name, item.note), tip: String::new(), enabled: true });
        let (cx, cy) = (ox + 28.0 * s, y + 17.0 * s);
        p.fill_circle(cx, cy, 10.0 * s, if chosen { th.accent } else { th.text.alpha(0.1) });
        let mark = if chosen { "✓".to_string() } else { (i + 1).to_string() };
        p.text(&mark, text_font(), 12.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(cx - 10.0 * s, cy - 9.0 * s, 20.0 * s, 18.0 * s), if chosen { th.on_accent } else { quiet }, Align::Center);
        let mut at = y + 7.0 * s;
        for (t, ink) in &parts {
            p.draw_layout(t, ox + 48.0 * s, at, *ink);
            at += Painter::text_size(t).1 + 2.0 * s;
        }
        key(hits, rect(ox + w - 48.0 * s, y + 4.0 * s, 32.0 * s, 32.0 * s), Act::OpenPage(n), "Open the page", true, None, th.text, &|cx, cy, ink| {
            p.text("↗", text_font(), 15.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(cx - 12.0 * s, cy - 11.0 * s, 24.0 * s, 22.0 * s), ink, Align::Center);
        });
        y += h + 4.0 * s;
    }
    if c.asks() {
        let cy = y + 4.0 * s;
        let mut x = ox + 14.0 * s;
        let step = |hits: &mut Vec<Hit>, x: f32, act: Act, mark: &str, tip: &str, on: bool| key(hits, rect(x, cy, 28.0 * s, 32.0 * s), act, tip, on, None, th.text, &|cx, cy, ink| {
            p.text(mark, text_font(), 16.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(cx - 12.0 * s, cy - 12.0 * s, 24.0 * s, 22.0 * s), ink, Align::Center);
        });
        let shown = |x: f32, width: f32, text: &str| { p.text(text, text_font(), 13.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(x, cy + 6.0 * s, width, 20.0 * s), th.text, Align::Center); };
        if c.day {
            step(hits, x, Act::DayBack, "‹", "The day before", c.when > c.today);
            shown(x + 28.0 * s, 80.0 * s, &c.day_short());
            step(hits, x + 108.0 * s, Act::DayOn, "›", "The day after", true);
            x += 148.0 * s;
        }
        if c.people {
            step(hits, x, Act::Fewer, "−", "Fewer people", c.count > 1);
            shown(x + 28.0 * s, 58.0 * s, &format!("{} {}", c.count, if c.count == 1 { "person" } else { "people" }));
            step(hits, x + 86.0 * s, Act::More, "+", "More people", c.count < 20);
        }
        let go = rect(ox + w - 104.0 * s, cy, 90.0 * s, 32.0 * s);
        key(hits, go, Act::Continue, if c.chosen.is_some() { "Flick fills in the booking. You do the paying." } else { "Pick one first" }, c.chosen.is_some(), Some(th.accent), th.on_accent, &|_, _, ink| {
            p.text("Continue", text_font(), 13.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, go, ink, Align::Center);
        });
        y = cy + 40.0 * s;
    }
    y + 4.0 * s
}

type Word<'k> = dyn Fn(&mut Vec<Hit>, D2D_RECT_F, Act) + 'k;
type Key<'k> = dyn Fn(&mut Vec<Hit>, D2D_RECT_F, Act, &str, bool, Option<Rgba>, Rgba, &dyn Fn(f32, f32, Rgba)) + 'k;

fn clipped(p: &Painter, r: D2D_RECT_F, draw: impl FnOnce()) {
    let Some(dc) = p.dc else { return };
    unsafe { dc.PushAxisAlignedClip(&r, D2D1_ANTIALIAS_MODE_ALIASED) };
    draw();
    unsafe { dc.PopAxisAlignedClip() };
}

/// What goes with the next request, and anything Flick needs to say about it.
fn extras(p: &Painter, l: &Look, ox: f32, y: f32, hits: &mut Vec<Hit>, quiet: Rgba, key: &Key) -> f32 {
    let s = p.s;
    let st = l.st;
    let th = l.th;
    let w = l.width * s;
    let med = DWRITE_FONT_WEIGHT_MEDIUM;
    let next = !st.queue.is_empty() && !st.busy && st.draft.is_empty();
    if st.attachment.is_empty() && !st.background_next && !next && st.hint.is_empty() {
        return y;
    }
    let mut y = y + 10.0 * s;
    let close = |cx: f32, cy: f32, c: Rgba| p.glyph(G_CLOSE, 9.0, rect(cx - 11.0 * s, cy - 11.0 * s, 22.0 * s, 22.0 * s), c);
    if !st.attachment.is_empty() || st.background_next || next {
        let mut x = ox + 12.0 * s;
        for (on, g, text, act, tip) in [
            (!st.attachment.is_empty(), '\u{E8A5}', st.attachment.as_str(), Act::Detach, "Remove attachment"),
            (st.background_next, '\u{E8C8}', "In the background", Act::Background, "Run normally"),
        ] {
            if !on {
                continue;
            }
            let tw = p.measure(text, text_font(), 12.0, med).min(150.0 * s);
            let r = rect(x, y, tw + 58.0 * s, 28.0 * s);
            p.fill_round(r, 9.0 * s, th.text.alpha(0.08));
            p.glyph(g, 12.0, rect(x + 7.0 * s, y, 18.0 * s, 28.0 * s), quiet);
            p.text(text, text_font(), 12.0, med, rect(x + 30.0 * s, y, tw, 28.0 * s), th.text, Align::Left);
            key(hits, rect(r.right - 25.0 * s, y + 3.0 * s, 22.0 * s, 22.0 * s), act, tip, true, None, quiet, &close);
            x = r.right + 6.0 * s;
        }
        if next {
            let label = if st.queue.len() == 1 { "Next draft".to_string() } else { format!("Next draft ({})", st.queue.len()) };
            let r = rect(x, y, p.measure(&label, text_font(), 12.0, DWRITE_FONT_WEIGHT_SEMI_BOLD) + 24.0 * s, 28.0 * s);
            key(hits, r, Act::Next, "Bring back the draft you set aside", true, Some(th.text.alpha(0.08)), th.signal, &|_, _, c| {
                p.text(&label, text_font(), 12.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, r, c, Align::Center);
            });
        }
        y += 28.0 * s + if st.hint.is_empty() { 0.0 } else { 6.0 * s };
    }
    if !st.hint.is_empty() {
        let mut right = ox + w - 12.0 * s - 22.0 * s;
        let top = y;
        let close_r = rect(right, top, 22.0 * s, 22.0 * s);
        if st.setup {
            let r = rect(right - 64.0 * s, top - 2.0 * s, 58.0 * s, 26.0 * s);
            key(hits, r, Act::Setup, "Open setup", true, None, th.signal, &|_, _, c| {
                p.text("Set up", text_font(), 12.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, r, c, Align::Center);
            });
            right = r.left;
        }
        let tw = right - ox - 24.0 * s;
        let mut h = 22.0 * s;
        if let Some(t) = p.layout(&st.hint, text_font(), 12.0, med, tw, 0, false) {
            let th_ = Painter::text_size(&t).1.min(66.0 * s);
            h = h.max(th_);
            clipped(p, rect(ox + 18.0 * s, top, tw, h), || p.draw_layout(&t, ox + 18.0 * s, top + (h - th_) / 2.0, quiet));
        }
        key(hits, close_r, Act::ClearHint, "Clear message", true, None, quiet, &close);
        y += h;
    }
    y
}

#[allow(clippy::too_many_arguments)]
fn typing(p: &Painter, l: &Look, ox: f32, y: f32, hits: &mut Vec<Hit>, field: &mut Field, quiet: Rgba, brief: bool, alone: bool, key: &Key, word: &Word) -> f32 {
    let s = p.s;
    let st = l.st;
    let th = l.th;
    let w = l.width * s;
    let text = l.ed.string();
    // The confirmation gives way to the field as soon as you go to use it.
    let confirming = brief && text.is_empty() && !l.writing;
    let line = LINE * s;
    let fx = ox + 48.0 * s;
    let close_x = ox + w - 40.0 * s;
    let send_x = close_x - 36.0 * s;
    // Settings sits beside the microphone, except while the pill is asking something.
    let gear_x = send_x - 36.0 * s;
    let mut fw = if st.card.is_none() { gear_x } else { send_x } - 8.0 * s - fx;
    // “Sorted 12 files.” has its Undo beside it.
    let beside: Vec<(Act, f32)> = [(confirming && alone && st.undoes(), Act::UndoIt, 62.0), (alone && st.marked && text.is_empty(), Act::ClearNotes, 100.0)].into_iter().filter(|b| b.0).map(|b| (b.1, b.2)).collect();
    for b in &beside { fw -= (b.1 + 4.0) * s; }
    let lay = p.layout(if text.is_empty() { " " } else { &text }, text_font(), TEXT, DWRITE_FONT_WEIGHT_NORMAL, fw, 0, false);
    let content_h = lay.as_ref().map_or(line, |t| Painter::text_size(t).1).max(line);
    let fh = content_h.min(line * 6.0);
    let row_h = (fh + 28.0 * s).max(ROW * s);
    let fy = y + (row_h - fh) / 2.0;
    field.x = fx;
    field.y = fy;
    field.w = fw;
    field.h = fh;
    field.line = line;
    field.content_h = content_h;
    let ky = y + row_h - 40.0 * s;
    let at = |x: f32| rect(x, ky, 32.0 * s, 32.0 * s);

    hits.push(Hit { act: Act::Composer, r: rect(ox, y, w, row_h), name: String::new(), tip: String::new(), enabled: true });
    hits.push(Hit { act: Act::Field, r: rect(fx - 6.0 * s, y, fw + 12.0 * s, row_h), name: String::new(), tip: String::new(), enabled: true });
    key(hits, at(ox + 8.0 * s), Act::Add, "Add text to this request", !st.pending, None, if confirming { th.signal } else { th.text }, &|cx, cy, c| {
        let r = rect(cx - 16.0 * s, cy - 16.0 * s, 32.0 * s, 32.0 * s);
        if !confirming {
            p.glyph(G_ADD, 15.0, r, c);
        } else if st.pill_mark() == "stop" {
            icons::stop(p, cx, cy, 11.0, quiet);
        } else {
            p.glyph(glyph(st.pill_mark()), 17.0, r, c);
        }
    });

    if confirming {
        p.text(st.words().trim(), text_font(), TEXT, DWRITE_FONT_WEIGHT_MEDIUM, rect(fx, fy, fw, line), th.text, Align::Left);
    } else if text.is_empty() {
        p.text(placeholder(st), text_font(), TEXT, DWRITE_FONT_WEIGHT_NORMAL, rect(fx, fy, fw, line), quiet, Align::Left);
    }
    if let Some(t) = &lay {
        let top = fy - l.scroll;
        let (mut cx, mut cy, mut m) = (0.0f32, 0.0f32, DWRITE_HIT_TEST_METRICS::default());
        unsafe {
            let _ = t.HitTestTextPosition(l.ed.caret as u32, false, &mut cx, &mut cy, &mut m);
        }
        field.caret = (fx + cx, top + cy);
        clipped(p, rect(fx - 2.0 * s, fy, fw + 4.0 * s, fh), || {
            let (a, b) = l.ed.selection();
            if a != b && l.writing {
                unsafe {
                    let mut count = 0u32;
                    let _ = t.HitTestTextRange(a as u32, (b - a) as u32, 0.0, 0.0, None, &mut count);
                    let mut runs = vec![DWRITE_HIT_TEST_METRICS::default(); count as usize];
                    if t.HitTestTextRange(a as u32, (b - a) as u32, 0.0, 0.0, Some(&mut runs), &mut count).is_ok() {
                        for m in &runs {
                            p.fill_round(rect(fx + m.left, top + m.top, m.width.max(3.0 * s), m.height), 2.0 * s, th.accent.alpha(0.34));
                        }
                    }
                }
            }
            if !text.is_empty() {
                p.draw_layout(t, fx, top, th.text);
            }
            if l.writing && l.caret_on && !st.pending {
                p.fill_round(rect(fx + cx - 0.5 * s, top + cy + 1.5 * s, 1.6 * s, m.height.max(line) - 3.0 * s), 0.8 * s, th.text);
            }
        });
    }
    field.layout = lay;

    let mut bx = fx + fw + 8.0 * s;
    for (act, bw) in beside {
        word(hits, rect(bx, ky, bw * s, 32.0 * s), act);
        bx += (bw + 4.0) * s;
    }
    if st.card.is_some() {
        let some = !text.trim().is_empty();
        key(hits, at(send_x), Act::Send, if some { "Save · Enter" } else { "Skip · Enter" }, true, Some(if some { th.accent } else { th.text.alpha(0.11) }), if some { th.on_accent } else { th.text }, &|cx, cy, c| if some { icons::arrow_up(p, cx, cy, c) } else { p.glyph('\u{E76C}', 12.0, at(send_x), c); let _ = (cx, cy); });
        key(hits, at(close_x), Act::Close, "Don’t give any", true, None, th.text, &|_, _, c| { p.glyph(G_CLOSE, 12.0, at(close_x), c); });
        return y + row_h;
    }
    let sendable = !text.trim().is_empty() || !st.attachment.is_empty();
    if sendable || st.underway() {
        key(hits, at(send_x), Act::Send, if st.working() { "Add to this task · Enter" } else { "Send · Enter" }, sendable && !st.pending, Some(th.accent), th.on_accent, &|cx, cy, c| icons::arrow_up(p, cx, cy, c));
    } else {
        key(hits, at(send_x), Act::Talk, "Talk hands-free · Ctrl+Alt+.", st.ready, None, th.text, &|cx, cy, c| icons::mic(p, cx, cy, c, None));
    }
    key(hits, at(gear_x), Act::OpenSettings, "Settings · Ctrl+,", true, None, th.text.alpha(l.gear), &|cx, cy, c| {
        p.glyph('\u{E713}', 15.0, rect(cx - 16.0 * s, cy - 16.0 * s, 32.0 * s, 32.0 * s), c)
    });
    key(hits, at(close_x), Act::Close, if st.underway() { "Close typing · your draft is kept" } else { "Close · your draft is kept" }, true, None, th.text, &|cx, cy, c| {
        p.glyph(G_CLOSE, 12.0, rect(cx - 16.0 * s, cy - 16.0 * s, 32.0 * s, 32.0 * s), c)
    });
    y + row_h
}
