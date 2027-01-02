//! One capsule. Only a draft, an answer, or something that needs attention adds lines.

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

pub const WIDTH: f32 = 212.0;
pub const WIDE: f32 = 344.0;
pub const ROW: f32 = 32.0;
pub const RADIUS: f32 = ROW / 2.0;

/// A waiting Flick, and the button for a new one.
pub const CELL: f32 = 90.0;
pub const PLUS: f32 = 28.0;
/// Text the size you type in.
const TEXT: f32 = 14.0;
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
    pub controls: bool,
    /// The top edge stays put when the correction field opens.
    pub editor_below: bool,
    pub show_words: bool,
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

fn placeholder(st: &State) -> &'static str {
    if st.over {
        "Drop it here"
    } else if st.background_next {
        "Say which app, and what to do…"
    } else if st.working() {
        "Add to task"
    } else {
        "Talk or type"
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
fn status(p: &Painter, st: &State, th: &Theme, ix: f32, cy: f32, quiet: Rgba) -> Option<Live> {
    let s = p.s;
    if st.access.is_some() {
        icons::hand(p, ix, cy, th.warning);
    } else if st.working() || (st.call && st.preparing && !st.muted) {
        return Some(Live::Dots(ix, cy));
    } else if st.call && !st.paused && !st.unread {
        return Some(Live::Bars(ix, cy, if st.muted { quiet } else { th.signal }));
    } else if st.words().is_empty() && !st.paused && !st.needs_help() {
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

/// A check for a moment after success, then the resting dot.
pub fn drop(p: &Painter, l: &Look, x: f32, y: f32, hits: &mut Vec<Hit>) -> (f32, f32) {
    let d = ROW * p.s;
    let r = rect(x,y,d,d);
    if l.st.simply_done() && !l.st.seen {
        p.glyph(glyph("checkmark.circle.fill"), 17., r, l.th.signal);
    } else {
        p.fill_circle(x + d/2., y + d/2., 3.5 * p.s, l.th.signal);
    }
    hits.push(Hit { act: Act::Composer, r, tip: "Talk or type".into(), enabled: true });
    (d, d)
}

/// How a waiting Flick is described when you point at it.
pub fn parked_title(st: &State, n: usize) -> String {
    let state = if st.call && !st.working() && st.access.is_none() && !st.paused { "Muted".into() } else { st.pill_title() };
    let about = if st.private || st.working() || st.call { String::new() } else { crate::text::clip(st.asked(), 60) };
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
    let live = status(p, st, th, ox + 26.0 * s, cy, quiet);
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
    let speaking = l.show_words && st.call && st.hearing && !st.muted && !st.caption.is_empty() && st.access.is_none();
    let reads = st.reading();
    let w = if reads && st.access.is_none() && !speaking && !st.spent() && !st.asks_more() {
        // A short answer needs no more room than its words.
        let words = st.words().trim();
        let least = if st.call { 168. } else { WIDTH };
        if words.contains('\n') || words.len() > 160 { WIDE * s }
        else { (p.measure(words, text_font(), TEXT, DWRITE_FONT_WEIGHT_NORMAL) + 30. * s).ceil().clamp(least * s, WIDE * s) }
    } else if st.working() && st.access.is_none() {
        // A correction wraps in its own row. Typing never moves Stop sideways.
        (if st.call { WIDE } else { WIDTH }) * s
    } else if st.access.is_some() || reads || speaking || st.asks_more() {
        WIDE * s
    } else if st.typing() && !st.draft.is_empty() {
        if st.draft.contains('\n') || st.draft.len() > 160 { WIDE * s }
        else { (p.measure(&st.draft, text_font(), TEXT, DWRITE_FONT_WEIGHT_NORMAL) + 106. * s).ceil().clamp(WIDTH*s, WIDE*s) }
    } else if st.call && !st.mic_warning.is_empty() {
        (p.measure(&st.mic_warning, text_font(), 13., DWRITE_FONT_WEIGHT_MEDIUM) + 84. * s).ceil().clamp(WIDTH * s, WIDE * s)
    } else if st.call && !st.working() && !st.inline && !st.paused && !st.preparing { 112. * s }
    else { WIDTH * s };
    let quiet = if th.high_contrast { th.text } else { th.text.alpha(if th.dark { 0.76 } else { 0.70 }) };
    let mut y = oy;

    // Every control is at least a 24-point target, lit where it can be pressed.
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

    let button = |index: usize, y: f32| rect(ox + w - (28.0 + 26.0 * index as f32) * s, y + 4.0 * s, 24.0 * s, 24.0 * s);
    let ink = th.text;
    let round = if th.high_contrast { th.accent } else { th.text };
    let inverse = if th.high_contrast { th.on_accent } else { th.solid_fill };
    let control = |hits: &mut Vec<Hit>, a: Act, i, y| {
        let r = button(i, y);
        let dim = ink.alpha(0.11);
        match a {
            Act::EndCall | Act::Stop => {
                let tip = if a == Act::Stop { "Stop" } else if st.working() { "End call · the task continues" } else { "End call" };
                key(hits, r, a, tip, true, Some(round), inverse, &|x,y,c| icons::stop(p,x,y,9.,c));
            }
            Act::Mute => key(hits, r, a, if st.muted { "Unmute" } else { "Mute" }, true, Some(dim), ink,
                &|x,y,c| icons::mic(p,x,y,c,st.muted.then_some(th.solid_fill))),
            Act::Talk => key(hits, r, a, "Start call · Ctrl+Alt+.", !st.pending, Some(dim), ink, &|x,y,c| icons::mic(p,x,y,c,None)),
            Act::Send => key(hits, r, a, if st.working() { "Add to task · Enter" } else { "Send · Enter" }, !st.pending, Some(round), inverse, &|x,y,c| icons::arrow_up(p,x,y,c)),
            Act::Resume => key(hits, r, a, "Resume", st.ready, Some(round), inverse, &|x,y,c| icons::play(p,x,y,c)),
            Act::Discard => key(hits, r, a, "Discard task", true, None, ink, &icon(G_CLOSE, 11.)),
            Act::Pause => key(hits, r, a, "Pause", true, None, ink, &|x,y,c| icons::pause(p,x,y,c)),
            Act::MoveBehind => key(hits, r, a, "Move to background", !st.background, None, ink, &icon('\u{E8C8}', 13.)),
            Act::TypeMessage => key(hits, r, a, "Type to Flick", true, None, ink, &icon('\u{E765}', 14.)),
            Act::Menu => key(hits, r, a, "More options", true, None, ink, &icon('\u{E712}', 14.)),
            Act::Add => key(hits, r, a, "Add to request", !st.pending, None, ink, &icon(G_ADD, 12.)),
            Act::Close => key(hits, r, a, if st.underway() { "Close typing" } else { "Hide Flick" }, true, None, ink, &icon(G_CLOSE, 11.)),
            Act::Fold => key(hits, r, a, if reads { "Hide reply" } else { "Show reply" }, true, None, ink, &icon(if reads { G_DOWN_CHEVRON } else { G_UP_CHEVRON }, 11.)),
            _ => unreachable!(),
        }
    };

    // Only words the person needs to read can add height. Long replies and questions scroll.
    let extras_on = l.controls;
    let inner = w - 28. * s;
    let question = st.access.as_ref().map(|a| if a.unasked { format!("You didn’t ask for this step.\n{}", a.message) } else { a.message.clone() });
    let words = question.as_deref().unwrap_or_else(|| if reads { st.words().trim() } else { "" });
    if !words.is_empty() {
        y += 10. * s;
        if let Some(t) = p.layout(words, text_font(), TEXT, DWRITE_FONT_WEIGHT_NORMAL, inner, 0, false) {
            let content = Painter::text_size(&t).1;
            let h = content.min(l.reply_limit);
            field.reply_h = h;
            field.reply_content = content;
            let at = l.reply_scroll.clamp(0., content - h);
            let area = rect(ox, y, w, h);
            clipped(p, area, || p.draw_layout(&t, ox + 14. * s, y - at, ink));
            hits.push(Hit { act: Act::Body, r: area, tip: words.to_owned(), enabled: true });
            if content > h + 1. {
                let thumb = (h * h / content).max(24. * s);
                p.fill_round(rect(ox + w - 7. * s, y + (h - thumb) * at / (content - h), 3. * s, thumb), 1.5 * s, ink.alpha(0.35));
            }
            y += h + 7. * s;
        }
        if st.spent() && !st.carry.is_empty() {
            let r = rect(ox + 14. * s, y, inner, 28. * s);
            key(hits, r, Act::CarryOn, &st.carry, true, Some(th.accent), th.on_accent, &|_,_,c| {
                p.text(&st.carry, text_font(), 14., DWRITE_FONT_WEIGHT_SEMI_BOLD, r, c, Align::Center);
            });
            y += 32. * s;
        }
    }
    if let Some(a) = &st.access {
        let always = (a.scope.is_some() || a.lasting) && !st.private;
        let mut x = ox + w - 10. * s;
        // Tab lands on the safe choice first. Enter alone cannot answer a new prompt.
        for (act, label) in [(Act::Deny, "Don’t"), (Act::Allow, "Allow")] {
            let bw = (p.measure(label, text_font(), 13., DWRITE_FONT_WEIGHT_SEMI_BOLD) + 26. * s).max(66. * s);
            let r = rect(x - bw, y, bw, 28. * s);
            let yes = act == Act::Allow;
            key(hits, r, act, label, true, Some(if yes { th.accent } else { ink.alpha(0.1) }), if yes { th.on_accent } else { ink }, &|_,_,c| {
                p.text(label, text_font(), 13., DWRITE_FONT_WEIGHT_SEMI_BOLD, r, c, Align::Center);
            });
            x -= bw + 6. * s;
        }
        if always && extras_on {
            let r = rect(ox + if st.call { 40. } else { 10. } * s, y, 124. * s, 28. * s);
            key(hits, r, Act::Always, "Always allow in this app", true, None, th.signal, &|_,_,c| {
                p.text("Always allow", text_font(), 12.5, DWRITE_FONT_WEIGHT_MEDIUM, r, c, Align::Center);
            });
        }
        if st.call && extras_on {
            let r = rect(ox + 10. * s, y + 2. * s, 24. * s, 24. * s);
            key(hits, r, Act::EndCall, "End call", true, Some(round), inverse, &|x,y,c| icons::stop(p,x,y,9.,c));
        }
        return (w, y - oy + 38. * s);
    }
    if !st.mic_warning.is_empty() && !st.call {
        if let Some(t) = p.layout(&st.mic_warning, text_font(), 13., DWRITE_FONT_WEIGHT_MEDIUM, inner - 28. * s, 0, false) {
            p.draw_layout(&t, ox + 14. * s, y + 10. * s, ink);
            key(hits, button(0, y + 3. * s), Act::ClearHint, "Close this message", true, None, quiet, &icon(G_CLOSE, 11.));
            y += Painter::text_size(&t).1 + 14. * s;
        }
    }
    if speaking {
        p.text_head(&st.caption, text_font(), 15., DWRITE_FONT_WEIGHT_MEDIUM, false, rect(ox + 14. * s, y + 5. * s, inner, 24. * s), ink);
        y += 29. * s;
    }
    if y > oy { p.line(ox + 14. * s, y, ox + w - 14. * s, y, th.stroke, s); }

    // On a compact row the title takes priority over the moving dots. A working
    // call reserves the wider row from the outset for Mute and End call.
    let title = |field: &mut Field, y: f32, free: f32| {
        let dots = if st.working() { free >= (33. + 54.) * s } else { st.preparing };
        if dots { field.live = Some(Live::Dots(ox + 18. * s, y + ROW * s / 2.)); }
        let left = if dots { 33. } else { 13. } * s;
        if free - left >= 54. * s {
            let title = if !st.added.is_empty() { st.added.clone() } else { st.pill_title() };
            let width = free - left - 4. * s;
            if st.working() && width < 100. * s {
                // Two short lines fit beside all five controls, even for “Still
                // thinking…”. Keep the usual ellipsis if both lines fill up.
                if let Some(t) = p.layout(&title, text_font(), 12., DWRITE_FONT_WEIGHT_MEDIUM, width, 1, false) {
                    unsafe {
                        let _ = t.SetWordWrapping(DWRITE_WORD_WRAPPING_WRAP);
                        let _ = t.SetLineSpacing(DWRITE_LINE_SPACING_METHOD_UNIFORM, 15. * s, 12. * s);
                        let _ = t.SetMaxHeight(ROW * s);
                        let _ = t.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
                    }
                    p.draw_layout(&t, ox + left, y, ink);
                    return;
                }
            }
            p.text(&title, text_font(), 13., DWRITE_FONT_WEIGHT_MEDIUM, rect(ox + left, y, width, ROW * s), ink, Align::Left);
        }
    };

    if st.typing() {
        // Keep the busy row on the anchored edge. The editor gets a separate
        // line so even an attachment-only correction has room for both buttons.
        let above = st.working() && l.editor_below;
        let top = y;
        if above { y += ROW * s; }
        y = extras(p, l, ox, y, hits, quiet, &key, w);
        y = typing(p, l, ox, y, hits, field, quiet, w);
        let at = if above { top } else if st.working() { y } else { y - ROW * s };
        let send = !st.draft.trim().is_empty() || !st.attachment.is_empty();
        let main = if st.working() { Act::Stop } else if send { Act::Send } else if st.call { Act::EndCall } else if st.paused { Act::Resume } else { Act::Talk };
        let mut keys = Vec::with_capacity(5);
        keys.push(main);
        if st.working() && send { keys.push(Act::Send); }
        if extras_on {
            keys.extend([Act::Close, Act::Add]);
            if st.draft.is_empty() {
                keys.push(if !st.words().is_empty() && !st.simply_done() { Act::Fold } else { Act::Menu });
            }
        }
        if st.working() {
            let line = if above { top + ROW * s } else { y };
            p.line(ox + 14. * s, line, ox + w - 14. * s, line, th.stroke, s);
            title(field, at, button(keys.len()-1, at).left - ox);
            if !above { y += ROW * s; }
        }
        for (i, a) in keys.into_iter().enumerate() { control(hits, a, i, at); }
    } else {
        if st.asks_more() { y = extras(p, l, ox, y, hits, quiet, &key, w); }
        let cy = y + ROW * s / 2.;
        let call = st.call && !st.working() && !st.paused && !st.preparing && st.mic_warning.is_empty();
        // Stop is always in the same place. Showing more controls never moves it under the pointer.
        let main = if st.working() { Act::Stop } else if st.paused { Act::Resume } else if call && st.muted { Act::Mute } else { Act::EndCall };
        let mut keys = vec![main];
        if extras_on {
            if st.call {
                if main != Act::Mute { keys.push(Act::Mute); }
                if main != Act::EndCall { keys.push(Act::EndCall); }
            }
            if st.paused { keys.push(Act::Discard); }
            if st.busy { keys.extend([Act::Pause, Act::MoveBehind]); }
            keys.push(Act::TypeMessage);
            if !call || w > 112. * s || l.focus.is_some() {
                keys.push(if !st.words().is_empty() && !st.simply_done() && !st.working() { Act::Fold } else { Act::Menu });
            }
        }
        let free = button(keys.len()-1, y).left - ox;
        hits.push(Hit { act: Act::Composer, r: rect(ox, y, free.min(64. * s), ROW*s), tip: String::new(), enabled: true });
        if call {
            if free >= 54. * s {
                let color = if st.muted { quiet } else { th.signal };
                field.live = Some(Live::Wave(ox + free / 2., cy, color));
            } else if free >= 32. * s {
                field.live = Some(Live::Bars(ox + free / 2., cy, if st.muted { quiet } else { th.signal }));
            }
        } else {
            title(field, y, free);
        }
        for (i, a) in keys.into_iter().enumerate() { control(hits, a, i, y); }
        y += ROW * s;
    }
    // No painted handle. A narrow part of the left rim is also draggable over a filled field.
    hits.push(Hit { act: Act::Grip, r: rect(ox + 3.*s, y-ROW*s, 9.*s, ROW*s), tip: String::new(), enabled: true });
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
fn extras(p: &Painter, l: &Look, ox: f32, y: f32, hits: &mut Vec<Hit>, quiet: Rgba, key: &Key, w: f32) -> f32 {
    let s = p.s;
    let st = l.st;
    let th = l.th;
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
            let tw = p.measure(text, text_font(), 12.0, med).min(150.0 * s).min(w - 82. * s);
            if x + tw + 70.0 * s > ox + w { x = ox + 12.0 * s; y += 32.0 * s; }
            let r = rect(x, y, tw + 58.0 * s, 28.0 * s);
            p.fill_round(r, 9.0 * s, th.text.alpha(0.08));
            p.glyph(g, 12.0, rect(x + 7.0 * s, y, 18.0 * s, 28.0 * s), quiet);
            p.text(text, text_font(), 12.0, med, rect(x + 30.0 * s, y, tw, 28.0 * s), th.text, Align::Left);
            key(hits, rect(r.right - 26.0 * s, y + 2.0 * s, 24.0 * s, 24.0 * s), act, tip, true, None, quiet, &close);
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
        let close_r = rect(right, top, 24.0 * s, 24.0 * s);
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
fn typing(p: &Painter, l: &Look, ox: f32, y: f32, hits: &mut Vec<Hit>, field: &mut Field, quiet: Rgba, w: f32) -> f32 {
    let s = p.s;
    let st = l.st;
    let th = l.th;
    let text = l.ed.string();
    let line = LINE * s;
    let fx = ox + 14. * s;
    // Leave room for the hover buttons from the start so lines never rewrap on hover.
    let fw = w - if st.working() { 28. } else { 100. } * s;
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
    hits.push(Hit { act: Act::Composer, r: rect(ox, y, w - 32.*s, row_h), tip: String::new(), enabled: true });
    hits.push(Hit { act: Act::Field, r: rect(fx - 2.*s, y, fw + 6.*s, row_h), tip: placeholder(st).into(), enabled: true });
    if text.is_empty() {
        let free = w - if st.working() { 28. } else if l.controls { 126. } else { 48. } * s;
        p.text(placeholder(st), text_font(), TEXT, DWRITE_FONT_WEIGHT_MEDIUM, rect(fx, fy, free, line), quiet, Align::Left);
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

    y + row_h
}
