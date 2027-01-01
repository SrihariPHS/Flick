//! The pill is all of Flick: ask, watch, talk, read, approve and follow up. Settings has its
//! own box. A port of the Mac's `Activity` view.
//!
//! An idle call leaves just the mic, wave and hang-up. Live words and answers
//! have the full width of the pill.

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

pub const WIDTH: f32 = 344.0;
pub const WIDE: f32 = 408.0;
pub const ROW: f32 = 42.0;
pub const RADIUS: f32 = ROW / 2.0;

fn width(st: &State) -> f32 {
    // The clock, six call controls and the step must fit at once.
    if st.call && (st.working() || st.paused) || st.access.is_some() { WIDE } else { WIDTH }
}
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
    /// The mark that moves by itself, drawn by the compositor.
    pub live: Option<Live>,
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
    st.may_be_brief() && p.measure(st.words().trim(), text_font(), TEXT, DWRITE_FONT_WEIGHT_MEDIUM) <= (WIDTH - 152.0) * p.s
}

fn placeholder(st: &State) -> &'static str {
    if st.over {
        "Drop it here"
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

/// A mark the compositor draws and moves, by its centre.
#[derive(Clone, Copy)]
pub enum Live {
    Dots(f32, f32),
    Bars(f32, f32, Rgba),
    Wave(f32, f32, Rgba),
}

/// What a Flick is doing, as one mark. One that moves is returned and not drawn.
fn status(p: &Painter, st: &State, th: &Theme, ix: f32, cy: f32, quiet: Rgba, open: bool) -> Option<Live> {
    let s = p.s;
    if st.access.is_some() {
        icons::hand(p, ix, cy, if open { th.signal } else { th.warning });
    } else if st.call && st.hearing && !st.muted && open {
        return Some(Live::Bars(ix, cy, th.signal));
    } else if st.working() || (st.call && st.preparing && !st.muted) {
        return Some(Live::Dots(ix, cy));
    } else if st.call && !st.paused && (open || !st.unread) {
        return Some(Live::Bars(ix, cy, if !st.muted { th.signal } else if open { quiet } else { th.signal.alpha(0.75) }));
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

/// A circle at rest. During work leave a fixed amount of room for the
/// current step so the pill never jumps as the words change.
pub fn drop(p: &Painter, l: &Look, x: f32, y: f32, hits: &mut Vec<Hit>, field: &mut Field) -> (f32, f32) {
    let d = ROW * p.s;
    let (cx, cy) = (x + d / 2.0, y + d / 2.0);
    if p.dc.is_some() {
        if l.st.seen && !l.st.working() { p.fill_circle(cx, cy, 4.0 * p.s, l.th.signal); } else { field.live = status(p, l.st, l.th, cx, cy, l.th.text, false); }
    }
    let w = if l.st.working() { 244.0 * p.s } else { d };
    let title = l.st.pill_title();
    if l.st.working() && p.dc.is_some() {
        p.text(&title, text_font(), 14.0, DWRITE_FONT_WEIGHT_SEMI_BOLD,
            rect(x + d, y, w - d - 14.0 * p.s, d), l.th.text, Align::Left);
    }
    hits.push(Hit { act: Act::Composer, r: rect(x, y, w, d), tip: title, enabled: true });
    (w, d)
}

/// The words of an answer and nothing else, beside the mark. At most four lines: the whole pill has the rest.
pub fn glance(p: &Painter, l: &Look, x: f32, y: f32, hits: &mut Vec<Hit>, field: &mut Field) -> (f32, f32) {
    let s = p.s;
    let (left, right, most) = (50.0 * s, 20.0 * s, WIDTH * s);
    let words = l.st.words().trim();
    let layout = p.layout(words, text_font(), TEXT, DWRITE_FONT_WEIGHT_NORMAL, most - left - right, 4, false);
    let (tw, th) = layout.as_ref().map(Painter::text_size).unwrap_or_default();
    let (w, h) = ((left + tw.ceil() + right + 1.0).min(most), (th + 26.0 * s).max(ROW * s).ceil());
    if p.dc.is_some() {
        field.live = status(p, l.st, l.th, x + ROW * s / 2.0, y + ROW * s / 2.0, l.th.text, true);
        if let Some(t) = &layout { p.draw_layout(t, x + left, y + (h - th) / 2.0, l.th.text); }
    }
    hits.push(Hit { act: Act::Composer, r: rect(x, y, w, h), tip: words.into(), enabled: true });
    (w, h)
}

/// How a waiting Flick is described when you point at it.
pub fn parked_title(st: &State, n: usize) -> String {
    let state = if st.call && !st.working() && st.access.is_none() && !st.paused { "Muted".into() } else { st.pill_title() };
    let about = if st.private { String::new() } else { crate::text::clip(st.asked(), 60) };
    format!("Flick {n} · {state}{}", if about.is_empty() { String::new() } else { format!(" · “{about}”") })
}

/// A Flick that waits. A click on it opens it again, and its one button ends what it is doing.
#[allow(clippy::too_many_arguments)]
pub fn waiting(p: &Painter, st: &State, th: &Theme, ox: f32, oy: f32, n: u8, tip: &str, hover: Option<Act>, pressed: Option<Act>, hits: &mut Vec<Hit>) -> Option<Live> {
    let s = p.s;
    let (w, h) = (CELL * s, ROW * s);
    let cy = oy + h / 2.0;
    let quiet = if th.high_contrast { th.text } else { th.text.alpha(if th.dark { 0.70 } else { 0.66 }) };
    let all = rect(ox, oy, w, h);
    if hover == Some(Act::Turn(n)) {
        p.fill_round(all, h / 2.0, th.text.alpha(if pressed.is_some() { 0.13 } else { 0.07 }));
    }
    hits.push(Hit { act: Act::Turn(n), r: all, tip: tip.into(), enabled: true });
    let live = status(p, st, th, ox + 26.0 * s, cy, quiet, false);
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
    hits.push(Hit { act, r, tip: tip.into(), enabled: true });
    live
}

/// The button a new Flick comes out of.
pub fn plus(p: &Painter, th: &Theme, ox: f32, oy: f32, hover: Option<Act>, pressed: Option<Act>, hits: &mut Vec<Hit>) {
    let r = rect(ox, oy, PLUS * p.s, PLUS * p.s);
    if hover.is_some() {
        p.fill_round(r, PLUS * p.s / 2.0, th.text.alpha(if pressed.is_some() { 0.16 } else { 0.1 }));
    }
    p.glyph(G_ADD, 14.0, r, th.text);
    hits.push(Hit { act: Act::NewFlick, r, tip: "New Flick · Ctrl+T".into(), enabled: true });
}

/// Lays out (and with a context, draws) the pill. Returns the shape's size in pixels.
pub fn pill(p: &Painter, l: &Look, ox: f32, oy: f32, hits: &mut Vec<Hit>, field: &mut Field) -> (f32, f32) {
    let s = p.s;
    let st = l.st;
    let th = l.th;
    let strip = st.call_strip();
    let speaking = st.call && st.hearing && !st.muted && !st.caption.is_empty() && st.access.is_none();
    let w = if strip && !speaking { 220.0 * s } else { width(st) * s };
    let quiet = if th.high_contrast { th.text } else { th.text.alpha(if th.dark { 0.70 } else { 0.66 }) };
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
        hits.push(Hit { act, r, tip: tip.into(), enabled });
    };
    let icon = |g: char, size: f32| move |cx: f32, cy: f32, ink: Rgba| p.glyph(g, size, rect(cx - 16.0 * s, cy - 16.0 * s, 32.0 * s, 32.0 * s), ink);

    // ---------------------------------------------------------------- what Flick is doing
    // Keep the newest two lines. Speech stays in this window, so it follows
    // the mic, never covers another app on its own and takes no extra focus.
    if speaking {
        let words = st.caption.replace(['\r', '\n'], " ");
        if let Some(t) = p.layout(&words, text_font(), 19.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, w - 36.0 * s, 0, false) {
            let (tw, full) = Painter::text_size(&t);
            let h = full.min(50.0 * s);
            let r = rect(ox + 18.0 * s, y + 11.0 * s, w - 36.0 * s, h);
            clipped(p, r, || p.draw_layout(&t, ox + (w - tw).max(36.0 * s) / 2.0, r.top + h - full, th.text));
            y += h + 11.0 * s;
        }
    }
    let header = st.underway() || reads;
    if strip {
        let cy = y + ROW * s / 2.0;
        let cx = ox + w / 2.0;
        let over = l.hover.is_some() || l.focus.is_some();
        let button = |x: f32, width: f32| rect(cx + x * s, cy - 16.0 * s, width * s, 32.0 * s);
        hits.push(Hit { act: Act::Composer, r: rect(ox, y, w, ROW * s), tip: "Type to Flick".into(), enabled: true });
        let fill = if st.muted { th.warning } else { th.text.alpha(0.10) };
        key(hits, button(-101., 32.), Act::Mute, if st.muted { "Unmute" } else { "Mute, or say “mute”" }, true, Some(fill),
            if st.muted { Rgba(0., 0., 0., 1.) } else { th.text }, &|x, y, ink| icons::mic(p, x, y, ink, st.muted.then_some(fill)));
        key(hits, button(62., 40.), Act::EndCall, "End call", true, Some(th.danger), th.on_danger, &|x, y, ink| icons::phone_down(p, x, y, ink));
        if over {
            key(hits, button(26., 32.), Act::TypeMessage, "Type to Flick", true, None, th.text, &icon('\u{E765}', 16.));
            p.text(&clock(l.now - st.call_started), text_font(), 12., DWRITE_FONT_WEIGHT_MEDIUM, button(-66., 48.), quiet, Align::Center);
            field.live = Some(Live::Bars(cx + 5. * s, cy, if st.muted { quiet } else { th.signal }));
        } else if st.muted || st.only_named && !speaking {
            let (title, note) = if st.muted { ("Muted", if st.voice_unmute && st.listening { "Say “unmute”" } else { "Mic off" }) } else { ("Listening", "Say “Flick” first") };
            p.text(title, text_font(), 14., DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(cx - 62. * s, cy - 18. * s, 120. * s, 20. * s), th.text, Align::Center);
            p.text(note, text_font(), 12., DWRITE_FONT_WEIGHT_NORMAL, rect(cx - 62. * s, cy + s, 120. * s, 17. * s), quiet, Align::Center);
        } else {
            field.live = Some(Live::Wave(cx - if speaking { 3. } else { 41. } * s, cy, th.signal));
            if !speaking { p.text("Listening", text_font(), 14., DWRITE_FONT_WEIGHT_SEMI_BOLD, button(-18., 77.), th.text, Align::Center); }
        }
        y += ROW * s;
    } else if header {
        let row = ROW * s;
        let cy = y + row / 2.0;
        hits.push(Hit { act: if st.access.is_some() { Act::Body } else { Act::Composer }, r: rect(ox, y, w, row), tip: String::new(), enabled: true });

        let ix = ox + 26.0 * s;
        field.live = status(p, st, th, ix, cy, quiet, true);

        // The controls keep to the right edge, so the words never move them.
        let mut keys: Vec<(Act, f32)> = vec![];
        if st.underway() && st.access.is_none() {
            keys.push((Act::TypeMessage, 32.0));
        }
        if reads {
            keys.push((Act::Fold, 32.0));
        }
        if st.paused {
            keys.extend([(Act::Resume, 32.0), (Act::Discard, 32.0)]);
        }
        if st.busy {
            keys.push((Act::MoveBehind, 32.0));
            keys.push((Act::Pause, 32.0));
        }
        if st.working() {
            keys.push((Act::Stop, 32.0));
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
                Act::Resume => key(hits, r, act, "Resume", st.ready, None, th.text, &|cx, cy, c| icons::play(p, cx, cy, c)),
                Act::Discard => key(hits, r, act, "Discard this task", true, None, th.text, &|cx, cy, c| icons::stop(p, cx, cy, 10.0, c)),
                Act::TypeMessage => key(hits, r, act, "Type to Flick", true, None, if st.inline { th.signal } else { th.text }, &icon('\u{E765}', 16.0)),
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
        // While several controls share the row put the clock on the
        // quieter line. The current step can use the full first line.
        let mut note_right = right;
        if st.call {
            let t = clock(l.now - st.call_started);
            let measure = Painter { dc: None, dw: p.dw, s };
            let tw = measure.text_tabular(&t, text_font(), 12.0, DWRITE_FONT_WEIGHT_MEDIUM, 0.0, 0.0, quiet);
            let stacked = st.working() || st.paused;
            p.text_tabular(&t, text_font(), 12.0, DWRITE_FONT_WEIGHT_MEDIUM, right - tw, if stacked { cy + 9.0 * s } else { cy }, quiet);
            note_right = right - tw - 8.0 * s;
            if !stacked { right = note_right; }
        }

        let tx = ox + 48.0 * s;
        let tw = (right - tx).max(1.0);
        let note = if speaking { String::new() } else { st.pill_note() };
        let title = st.pill_title();
        if note.is_empty() && !(st.call && (st.working() || st.paused)) {
            p.text(&title, text_font(), 14.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(tx, cy - 11.0 * s, tw, 22.0 * s), th.text, Align::Left);
        } else {
            let size = if st.call && st.working() { 13.0 } else { 14.0 };
            p.text(&title, text_font(), size, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(tx, cy - 18.0 * s, tw, 20.0 * s), th.text, Align::Left);
            let r = rect(tx, cy + 1.0 * s, (note_right - tx).max(1.0), 17.0 * s);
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
            hits.push(Hit { act: Act::Body, r: rect(ox, y, w, h + 2.0 * s), tip: if h < Painter::text_size(&t).1 { a.message.clone() } else { String::new() }, enabled: true });
            y += h + 14.0 * s;
        }
        let always = (a.scope.is_some() || a.lasting) && !st.private;
        let question = a.message.to_ascii_lowercase();
        let send = question.contains("send") || question.contains("submit") || question.contains("post");
        let delete = question.contains("delete") || question.contains("remove") || question.contains("erase");
        let allow = if send { "Send" } else if delete { "Delete" } else { "Allow" };
        let deny = if send { "Don’t send" } else if delete { "Don’t delete" } else { "Don’t allow" };
        let bold = DWRITE_FONT_WEIGHT_SEMI_BOLD;
        let mut x = ox + w - 16.0 * s;
        for (act, label, tip) in [(Act::Allow, allow, if always { "Allow, and remember for this app" } else { "Allow this step" }), (Act::Deny, deny, "Keep this step from running")] {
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
            hits.push(Hit { act: Act::Body, r: area, tip: String::new(), enabled: true });
            if content > h + 1.0 {
                let track = h - 12.0 * s;
                let thumb = (track * h / content).max(24.0 * s);
                p.fill_round(rect(ox + w - 7.0 * s, y + 4.0 * s + (track - thumb) * at / (content - h), 3.0 * s, thumb), 1.5 * s, th.text.alpha(if l.hover == Some(Act::Body) { 0.4 } else { 0.22 }));
            }
            y += h;
        }
        if st.spent() && !st.carry.is_empty() {
            let bold = DWRITE_FONT_WEIGHT_SEMI_BOLD;
            let bw = (p.measure(&st.carry, text_font(), 14.0, bold) + 32.0 * s).min(inner);
            let r = rect(ox + w - 16.0 * s - bw, y, bw, 32.0 * s);
            key(hits, r, Act::CarryOn, "", true, Some(th.accent), th.on_accent, &|_, _, c| {
                p.text(&st.carry, text_font(), 14.0, bold, r, c, Align::Center);
            });
            y += 46.0 * s;
        }
    }

    // Keep a failed call separate from the task's answer and approvals.
    if !st.call && !st.mic_warning.is_empty() && st.access.is_none() {
        let h = if let Some(t) = p.layout(&st.mic_warning, text_font(), 13.0, DWRITE_FONT_WEIGHT_MEDIUM, inner - 32.0 * s, 4, false) {
            let h = Painter::text_size(&t).1;
            p.draw_layout(&t, ox + 18.0 * s, y + 12.0 * s, th.text);
            h + 24.0 * s
        } else { ROW * s };
        key(hits, rect(ox + w - 40.0 * s, y + 6.0 * s, 32.0 * s, 32.0 * s), Act::ClearHint, "Dismiss mic message", true, None, quiet, &icon(G_CLOSE, 12.0));
        y += h;
    }
    // ---------------------------------------------------------------- where you type
    if st.typing() {
        if header {
            p.line(ox + 14.0 * s, y, ox + w - 14.0 * s, y, th.stroke, s);
        }
        y = extras(p, l, ox, y, hits, quiet, &key);
        y = typing(p, l, ox, y, hits, field, quiet, brief, &key);
    }

    // The grip along the top edge moves the pill. Double-click puts it back.
    p.fill_round(rect(ox + w / 2.0 - 14.0 * s, oy + 3.0 * s, 28.0 * s, 3.0 * s), 1.5 * s, th.text.alpha(if l.hover.is_some() { 0.34 } else { 0.16 }));
    // The strip is deliberately quiet. Its tooltip would be positioned over the first line
    // of a multi-line request, where it hides the text the person is trying to read.
    hits.push(Hit { act: Act::Grip, r: rect(ox + w / 2.0 - 60.0 * s, oy, 120.0 * s, 8.0 * s), tip: String::new(), enabled: true });
    (w, y - oy)
}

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
    let w = width(st) * s;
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
            (!st.attachment.is_empty(), st.attached, st.attachment.as_str(), Act::Detach, "Remove attachment"),
            (st.background_next, '\u{E8C8}', "In the background", Act::Background, "Run normally"),
        ] {
            if !on {
                continue;
            }
            let tw = p.measure(text, text_font(), 12.0, med).min(150.0 * s);
            if x + tw + 70.0 * s > ox + w { x = ox + 12.0 * s; y += 32.0 * s; }
            let r = rect(x, y, tw + 58.0 * s, 28.0 * s);
            p.fill_round(r, 9.0 * s, th.text.alpha(0.08));
            p.glyph(g, 12.0, rect(x + 7.0 * s, y, 18.0 * s, 28.0 * s), quiet);
            p.text(text, text_font(), 12.0, med, rect(x + 30.0 * s, y, tw, 28.0 * s), th.text, Align::Left);
            key(hits, rect(r.right - 25.0 * s, y + 3.0 * s, 22.0 * s, 22.0 * s), act, tip, true, None, quiet, &close);
            x = r.right + 6.0 * s;
        }
        if next {
            let label = if st.queue.len() == 1 { "Next draft".to_string() } else { format!("Next draft ({})", st.queue.len()) };
            let tw = p.measure(&label, text_font(), 12.0, DWRITE_FONT_WEIGHT_SEMI_BOLD) + 24.0 * s;
            if x + tw + 12.0 * s > ox + w { x = ox + 12.0 * s; y += 32.0 * s; }
            let r = rect(x, y, tw, 28.0 * s);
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
fn typing(p: &Painter, l: &Look, ox: f32, y: f32, hits: &mut Vec<Hit>, field: &mut Field, quiet: Rgba, brief: bool, key: &Key) -> f32 {
    let s = p.s;
    let st = l.st;
    let th = l.th;
    let w = width(st) * s;
    let text = l.ed.string();
    // The confirmation gives way to the field as soon as you go to use it.
    let confirming = brief && text.is_empty() && !l.writing;
    let line = LINE * s;
    let fx = ox + 48.0 * s;
    let close_x = ox + w - 40.0 * s;
    let send_x = close_x - 36.0 * s;
    let fw = send_x - 8.0 * s - fx;
    let lay = p.layout(if text.is_empty() { " " } else { &text }, text_font(), TEXT, DWRITE_FONT_WEIGHT_NORMAL, fw, 0, false);
    let content_h = lay.as_ref().map_or(line, |t| Painter::text_size(t).1).max(line);
    let fh = content_h.min(line * 6.0);
    let row_h = (fh + (ROW - LINE) * s).max(ROW * s);
    let fy = y + (row_h - fh) / 2.0;
    field.x = fx;
    field.y = fy;
    field.w = fw;
    field.h = fh;
    field.line = line;
    field.content_h = content_h;
    let ky = y + row_h - (ROW / 2.0 + 16.0) * s;
    let at = |x: f32| rect(x, ky, 32.0 * s, 32.0 * s);

    hits.push(Hit { act: Act::Composer, r: rect(ox, y, w, row_h), tip: String::new(), enabled: true });
    hits.push(Hit { act: Act::Field, r: rect(fx - 6.0 * s, y, fw + 12.0 * s, row_h), tip: String::new(), enabled: true });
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

    let sendable = !text.trim().is_empty() || !st.attachment.is_empty();
    if sendable || st.underway() {
        key(hits, at(send_x), Act::Send, if st.working() { "Add to this task · Enter" } else { "Send · Enter" }, sendable && !st.pending, Some(th.accent), th.on_accent, &|cx, cy, c| icons::arrow_up(p, cx, cy, c));
    } else {
        key(hits, at(send_x), Act::Talk, if st.mic_warning.is_empty() { "Talk hands-free · Ctrl+Alt+." } else { "Try the call again · Ctrl+Alt+." }, st.ready, None, th.text, &|cx, cy, c| icons::mic(p, cx, cy, c, None));
    }
    key(hits, at(close_x), Act::Close, if st.underway() { "Close typing · your draft is kept" } else { "Close · your draft is kept" }, true, None, th.text, &|cx, cy, c| {
        p.glyph(G_CLOSE, 12.0, rect(cx - 16.0 * s, cy - 16.0 * s, 32.0 * s, 32.0 * s), c)
    });
    y + row_h
}
