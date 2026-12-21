//! The floating pill: progress, approval, call controls and replies. A port of the Mac's
//! `Activity` view, point for point.

use windows::Win32::Graphics::Direct2D::Common::D2D_RECT_F;
use windows::Win32::Graphics::DirectWrite::*;

use crate::gfx::{rect, Align, Painter};
use crate::icons;
use crate::state::{glyph, State};
use crate::theme::{text_font, Rgba, Theme};
use crate::ui::{Act, Hit};

pub const G_KEYBOARD: char = '\u{E765}';
pub const G_MIC: char = '\u{E720}';
pub const G_EXPAND: char = '\u{E740}';
pub const G_CLOSE: char = '\u{E711}';
pub const G_PIN: char = '\u{E718}';
pub const G_PINNED: char = '\u{E840}';
pub const G_UP_CHEVRON: char = '\u{E70E}';
pub const G_SLIDERS: char = '\u{E9E9}';
pub const G_ATTACH: char = '\u{E723}';
pub const G_ADD: char = '\u{E710}';
pub const G_EDIT: char = '\u{E70F}';
pub const G_DOWNLOAD: char = '\u{E896}';

pub struct Look<'a> {
    pub st: &'a State,
    pub th: &'a Theme,
    pub hover: Option<Act>,
    pub pressed: Option<Act>,
    pub focus: Option<Act>,
    pub reply_pinned: bool,
    pub now: f64,
}

pub fn showing_progress(st: &State) -> bool {
    st.call && (st.muted || ((st.busy || st.quick) && !st.hearing))
}
/// Replies show under the call controls, as on the Mac. Typed answers open in the composer.
pub fn showing_reply(st: &State, held: bool) -> bool {
    st.call && !st.reply.is_empty() && st.access.is_none() && (held || (!st.busy && !st.quick))
}

fn clock(secs: f64) -> String {
    let s = secs.max(0.0) as u64;
    if s >= 3600 {
        format!("{}:{:02}:{:02}", s / 3600, (s / 60) % 60, s % 60)
    } else {
        format!("{}:{:02}", s / 60, s % 60)
    }
}

/// Lays out (and with a context, draws) the pill. Returns the shape's size in pixels.
pub fn pill(p: &Painter, l: &Look, ox: f32, oy: f32, hits: &mut Vec<Hit>) -> (f32, f32) {
    let s = p.s;
    let st = l.st;
    let th = l.th;
    let reply = showing_reply(st, l.reply_pinned);
    let progress = showing_progress(st);
    let row = 43.0 * s;
    let mut x = ox + 13.0 * s;
    let cy = oy + row / 2.0;
    let signal = th.signal;
    let attention = st.attention();

    // A button: hover fill, pressed dim and shrink, keyboard focus ring.
    let button = |hits: &mut Vec<Hit>, x: &mut f32, w: f32, h: f32, act: Act, tip: &str, enabled: bool, draw: &dyn Fn(D2D_RECT_F, Rgba)| {
        let r = rect(*x, cy - h * s / 2.0, w * s, h * s);
        let mut ink = if enabled { th.text } else { th.text.alpha(0.38) };
        if l.pressed == Some(act) && enabled {
            ink = ink.alpha(0.68);
        }
        if l.hover == Some(act) && enabled {
            p.fill_round(r, 8.0 * s, th.hover);
        }
        draw(r, ink);
        if l.focus == Some(act) {
            p.stroke_round(r, 8.0 * s, th.signal, 2.0 * s);
        }
        hits.push(Hit { act, r, tip: tip.into(), enabled });
        *x += w * s + 8.0 * s;
    };
    let icon = |g: char, size: f32| move |r: D2D_RECT_F, ink: Rgba| p.glyph(g, size, r, ink);

    if let Some(a) = &st.access {
        // `hand.raised` in the signal colour, then the question in a 210-point frame, centred.
        icons::hand(p, x + 8.0 * s, cy, signal);
        x += 16.0 * s + 8.0 * s;
        let msg_w = 210.0 * s;
        if let Some(t) = p.layout(&a.message, text_font(), 13.0, DWRITE_FONT_WEIGHT_MEDIUM, msg_w, 2, false) {
            let (tw, th_) = Painter::text_size(&t);
            let tw = tw.min(msg_w);
            p.draw_layout(&t, x + (msg_w - tw) / 2.0, cy - th_ / 2.0, th.text);
            hits.push(Hit { act: Act::Body, r: rect(x, oy, msg_w, row), tip: a.message.clone(), enabled: true });
            x += msg_w + 8.0 * s;
        }
        let deny_w = p.measure("Deny", text_font(), 13.0, DWRITE_FONT_WEIGHT_NORMAL) / s + 10.0;
        button(hits, &mut x, deny_w, 28.0, Act::Deny, "Don't let this step run", true, &|r, ink| {
            p.text("Deny", text_font(), 13.0, DWRITE_FONT_WEIGHT_NORMAL, r, ink, Align::Center);
        });
        let always = (a.scope.is_some() || a.lasting) && !st.private;
        let label = if always { "Always allow" } else { "Allow" };
        let aw = p.measure(label, text_font(), 13.0, DWRITE_FONT_WEIGHT_SEMI_BOLD) / s + 24.0;
        let r = rect(x, cy - 14.5 * s, aw * s, 29.0 * s);
        let fill = if l.hover == Some(Act::Allow) { th.blue.mix(Rgba(1.0, 1.0, 1.0, 1.0), 0.12) } else { th.blue };
        p.fill_round(r, 14.5 * s, if l.pressed == Some(Act::Allow) { fill.alpha(0.75) } else { fill });
        p.text(label, text_font(), 13.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, r, Rgba(1.0, 1.0, 1.0, 1.0), Align::Center);
        if l.focus == Some(Act::Allow) {
            p.stroke_round(r, 14.5 * s, th.text, 2.0 * s);
        }
        hits.push(Hit { act: Act::Allow, r, tip: if always { "Allow, and remember for this app".into() } else if a.confirm { "Allow this step".into() } else { "Allow".into() }, enabled: true });
        x += aw * s + 8.0 * s;
        if st.call {
            call_buttons_at(p, l, &mut x, cy, hits);
        }
        return (x - ox + 0.0 * s, row);
    }

    if let Some(d) = st.download {
        p.glyph(G_DOWNLOAD, 15.0, rect(x, cy - 11.0 * s, 22.0 * s, 22.0 * s), signal);
        x += 30.0 * s;
        let w = 150.0 * s;
        p.text(&st.phase(), text_font(), 13.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(x, cy - 16.0 * s, w, 16.0 * s), th.text, Align::Left);
        p.fill_round(rect(x, cy + 4.0 * s, w, 4.0 * s), 2.0 * s, th.text.alpha(0.12));
        p.fill_round(rect(x, cy + 4.0 * s, w * d as f32, 4.0 * s), 2.0 * s, signal);
        x += w + 12.0 * s;
        return (x - ox, row);
    }

    // The mark, or the five level bars while listening.
    let mark_r = rect(x, cy - 12.0 * s, 22.0 * s, 24.0 * s);
    if st.listening && !st.muted && st.call {
        let heights = [8.0, 15.0, 20.0, 13.0, 8.0];
        for (i, k) in heights.iter().enumerate() {
            let h = if th.reduced_motion { 13.0 } else { 4.0 + st.level as f32 * k };
            let bx = x + 1.0 * s + i as f32 * 4.5 * s;
            p.fill_round(rect(bx, cy - h * s / 2.0, 2.5 * s, h * s), 1.25 * s, signal);
        }
    } else {
        let ink = if attention || st.phase() == "Blocked" { th.warning } else { signal };
        if !icons::mark(p, st.mark(), x + 11.0 * s, cy, ink) {
            p.glyph(glyph(st.mark()), 15.0, mark_r, ink);
        }
    }
    hits.push(Hit { act: Act::Composer, r: rect(x, oy, 22.0 * s, row), tip: "Type here".into(), enabled: true });
    x += 22.0 * s + 9.0 * s;

    // The words.
    // SwiftUI's `.frame(maxWidth:)` takes the whole width it is offered, so these columns are
    // that wide whatever the words: 150 for progress, 116 beside a reply, 160 with a caption.
    let fixed = if progress { Some(if reply { 146.0 } else { 150.0 }) } else if reply { Some(116.0) } else if !st.caption.is_empty() && st.call { Some(160.0) } else { None };
    let col_max = fixed.unwrap_or(260.0) * s;
    let col_x = x;
    let mut col_w: f32 = 0.0;
    if progress {
        col_w = col_w.max(p.measure(&st.task_phase(), text_font(), 13.0, DWRITE_FONT_WEIGHT_SEMI_BOLD)).max(p.measure(&st.task_detail(), text_font(), 11.0, DWRITE_FONT_WEIGHT_MEDIUM));
        col_w = if fixed.is_some() { col_max } else { col_w.min(col_max) };
        let detail = st.task_detail();
        if detail.is_empty() {
            p.text(&st.task_phase(), text_font(), 13.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(x, cy - 10.0 * s, col_w, 20.0 * s), th.text, Align::Left);
        } else {
            p.text(&st.task_phase(), text_font(), 13.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(x, cy - 16.0 * s, col_w, 17.0 * s), th.text, Align::Left);
            p.text(&detail, text_font(), 11.0, DWRITE_FONT_WEIGHT_MEDIUM, rect(x, cy + 1.0 * s, col_w, 15.0 * s), th.text.alpha(0.78), Align::Left);
        }
    } else {
        let label = if reply {
            if ["partial", "blocked", "retry", "error"].contains(&st.outcome.as_str()) { "Needs attention".to_string() }
            else if st.hearing { "Hearing you…".into() } else if st.busy { "Working…".into() } else if st.call { "Listening".into() } else { st.phase() }
        } else {
            st.phase()
        };
        let caption = (!reply && st.call && !st.caption.is_empty()).then(|| st.caption.clone());
        let lw = p.measure(&label, text_font(), if reply { 14.0 } else { 13.0 }, if reply { DWRITE_FONT_WEIGHT_SEMI_BOLD } else { DWRITE_FONT_WEIGHT_MEDIUM });
        col_w = if fixed.is_some() { col_max } else { lw.min(col_max) };
        if let Some(c) = &caption {
            // What was heard, italic, losing its start when long; the phase under it.
            p.text_head(c, text_font(), 12.0, DWRITE_FONT_WEIGHT_MEDIUM, true, rect(x, cy - 16.0 * s, col_w, 16.0 * s), th.text);
            p.text_head(&label, text_font(), 13.0, DWRITE_FONT_WEIGHT_MEDIUM, false, rect(x, cy + 1.0 * s, col_w, 16.0 * s), th.text);
        } else if reply {
            p.text(&label, text_font(), 14.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(x, cy - 10.0 * s, col_w, 20.0 * s), th.text, Align::Left);
        } else {
            p.text_head(&label, text_font(), 13.0, DWRITE_FONT_WEIGHT_MEDIUM, false, rect(x, cy - 10.0 * s, col_w, 20.0 * s), th.text);
        }
    }
    hits.push(Hit { act: Act::Composer, r: rect(col_x, oy, col_w, row), tip: if progress { format!("{} · {}", st.task_phase(), st.task_detail()) } else { "Type here".into() }, enabled: true });
    x += col_w + 8.0 * s;
    if !reply && (st.busy || st.call) {
        let since = if st.call && !st.busy { st.call_started } else { st.started };
        let t = clock(l.now - since);
        // `.font(.caption)`, 10 points, `.monospacedDigit()`.
        let w = p.text_tabular(&t, text_font(), 10.0, DWRITE_FONT_WEIGHT_NORMAL, x, cy, th.secondary);
        x += w + 9.0 * s;
    }
    if reply {
        x += 2.0 * s;
        let pinned = l.reply_pinned;
        button(hits, &mut x, 24.0, 28.0, Act::Pin, if pinned { "Resume auto-dismiss" } else { "Keep reply visible" }, true, &icon(if pinned { G_PINNED } else { G_PIN }, 14.0));
        button(hits, &mut x, 24.0, 28.0, Act::Collapse, "Collapse reply", true, &icon(G_UP_CHEVRON, 12.0));
    }
    let mid = |r: D2D_RECT_F| ((r.left + r.right) / 2.0, (r.top + r.bottom) / 2.0);
    button(hits, &mut x, 23.0, 28.0, Act::Composer, "Type here", true, &icon(G_KEYBOARD, 16.0));
    if !st.call {
        button(hits, &mut x, 21.0, 28.0, Act::Talk, "Talk here", st.ready && st.draft.is_empty(), &|r, ink| {
            let (cx, cy) = mid(r);
            icons::mic(p, cx, cy, ink, None);
        });
    }
    // `arrow.up.left.and.arrow.down.right`: Fluent's full-screen arrows, turned to face the same way.
    button(hits, &mut x, 24.0, 28.0, Act::FullComposer, "Open full composer", true, &|r, ink| p.glyph_mirrored(G_EXPAND, 12.0, r, ink));
    p.line(x, cy - 7.0 * s, x, cy + 7.0 * s, th.text.alpha(if th.dark { 0.2 } else { 0.16 }), 1.0 * s);
    x += 9.0 * s;
    if st.paused {
        button(hits, &mut x, 24.0, 26.0, Act::Resume, "Resume task", st.ready && st.draft.is_empty(), &|r, ink| {
            let (cx, cy) = mid(r);
            icons::play(p, cx, cy, ink);
        });
    }
    if st.quick {
        button(hits, &mut x, 24.0, 26.0, Act::Stop, "Stop task", true, &|r, ink| {
            let (cx, cy) = mid(r);
            icons::stop(p, cx, cy, 10.0, ink);
        });
    }
    if st.busy {
        button(hits, &mut x, 22.0, 26.0, Act::Pause, "Pause task", true, &|r, ink| {
            let (cx, cy) = mid(r);
            icons::pause(p, cx, cy, ink);
        });
        let circle = th.text.alpha(0.09);
        button(hits, &mut x, 26.0, 26.0, Act::Stop, if st.call { "Stop task, stay on call" } else { "Stop task" }, true, &|r, ink| {
            let (cx, cy) = mid(r);
            p.fill_circle(cx, cy, 13.0 * s, circle);
            icons::stop(p, cx, cy, 8.0, ink);
        });
    }
    if st.call {
        call_buttons_at(p, l, &mut x, cy, hits);
    } else if !st.busy {
        button(hits, &mut x, 26.0, 26.0, Act::Dismiss, "Dismiss", true, &icon(G_CLOSE, 12.0));
    }
    let w = x - ox;
    let mut h = row;
    if reply {
        let width = 452.0 * s;
        let w = w.max(width);
        p.line(ox + 16.0 * s, oy + row, ox + w - 16.0 * s, oy + row, th.stroke, 1.0 * s);
        let body = body_height(p, &st.reply);
        if let Some(t) = p.layout(&st.reply, text_font(), 19.0, DWRITE_FONT_WEIGHT_MEDIUM, w - 36.0 * s, 0, false) {
            unsafe {
                let _ = t.SetLineSpacing(DWRITE_LINE_SPACING_METHOD_PROPORTIONAL, 1.12, 0.85);
            }
            p.draw_layout(&t, ox + 18.0 * s, oy + row + 11.0 * s, th.text);
        }
        hits.push(Hit { act: Act::Body, r: rect(ox, oy + row, w, body), tip: String::new(), enabled: true });
        h += body;
        return (w, h);
    }
    (w, h)
}

/// The Mac's reply height: the text plus padding, from 58 to 216 points.
pub fn body_height(p: &Painter, text: &str) -> f32 {
    let s = p.s;
    let h = p.layout(text, text_font(), 19.0, DWRITE_FONT_WEIGHT_MEDIUM, 416.0 * s, 0, false).map(|t| {
        unsafe {
            let _ = t.SetLineSpacing(DWRITE_LINE_SPACING_METHOD_PROPORTIONAL, 1.12, 0.85);
        }
        Painter::text_size(&t).1
    }).unwrap_or(0.0);
    (h + 32.0 * s).clamp(58.0 * s, 216.0 * s)
}

pub fn call_buttons_at(p: &Painter, l: &Look, x: &mut f32, cy: f32, hits: &mut Vec<Hit>) {
    let s = p.s;
    let th = l.th;
    let st = l.st;
    // Mute: a filled circle, orange when muted.
    let r = rect(*x, cy - 14.5 * s, 29.0 * s, 29.0 * s);
    let fill = if st.muted { th.warning } else { th.text.alpha(if l.hover == Some(Act::Mute) { 0.17 } else { 0.11 }) };
    p.fill_circle(*x + 14.5 * s, cy, 14.5 * s, fill);
    let ink = if st.muted { Rgba(0.0, 0.0, 0.0, 1.0) } else { th.text };
    icons::mic(p, *x + 14.5 * s, cy, ink, st.muted.then_some(fill));
    if l.focus == Some(Act::Mute) {
        p.stroke_round(r, 14.5 * s, th.signal, 2.0 * s);
    }
    hits.push(Hit { act: Act::Mute, r, tip: if st.muted { if st.voice_unmute { "Unmute, or say “unmute”".into() } else { "Unmute".into() } } else { "Mute, or say “mute”".into() }, enabled: true });
    *x += 29.0 * s + 6.0 * s;
    let r = rect(*x, cy - 14.0 * s, 26.0 * s, 28.0 * s);
    if l.hover == Some(Act::CallMenu) {
        p.fill_round(r, 8.0 * s, th.hover);
    }
    p.glyph(G_SLIDERS, 15.0, r, th.text);
    hits.push(Hit { act: Act::CallMenu, r, tip: "Call settings".into(), enabled: true });
    *x += 26.0 * s + 6.0 * s;
    // End call: a red capsule.
    let r = rect(*x, cy - 14.5 * s, 36.0 * s, 29.0 * s);
    let red = if l.hover == Some(Act::EndCall) { th.danger.mix(Rgba(1.0, 1.0, 1.0, 1.0), 0.1) } else { th.danger };
    p.fill_round(r, 14.5 * s, if l.pressed == Some(Act::EndCall) { red.alpha(0.75) } else { red });
    icons::phone_down(p, *x + 18.0 * s, cy, th.on_danger);
    if l.focus == Some(Act::EndCall) {
        p.stroke_round(r, 14.5 * s, th.text, 2.0 * s);
    }
    hits.push(Hit { act: Act::EndCall, r, tip: "End call · Task continues".into(), enabled: true });
    *x += 36.0 * s + 8.0 * s;
}
