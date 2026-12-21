//! The composer: the Mac's `Bar`, a wide glass box for typing to Flick.

use windows::Win32::Graphics::DirectWrite::*;

use crate::editor::Editor;
use crate::gfx::{rect, Align, Painter};
use crate::pill::*;
use crate::state::State;
use crate::theme::{text_font, Rgba, Theme};
use crate::ui::{Act, Hit};

pub const WIDTH: f32 = 500.0;
pub const RADIUS: f32 = 27.0;

pub struct Look<'a> {
    pub st: &'a State,
    pub th: &'a Theme,
    pub ed: &'a Editor,
    pub hover: Option<Act>,
    pub pressed: Option<Act>,
    pub focus: Option<Act>,
    pub caret_on: bool,
    pub active: bool,
    pub scroll: f32,
    pub answer_scroll: f32,
}

/// Where the text field sits, for hit testing and the IME.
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
    pub answer_h: f32,
    pub answer_content: f32,
}

fn placeholder(st: &State) -> &'static str {
    if st.busy {
        "Add context or redirect…"
    } else if st.listening {
        "Listening… pause to send"
    } else {
        "Ask or do something…"
    }
}

pub fn composer(p: &Painter, l: &Look, ox: f32, oy: f32, hits: &mut Vec<Hit>, field: &mut Field) -> (f32, f32) {
    let s = p.s;
    let st = l.st;
    let th = l.th;
    let w = WIDTH * s;
    let pad_x = 18.0 * s;
    let inner = w - pad_x * 2.0;
    let mut y = oy + 15.0 * s;

    let button = |hits: &mut Vec<Hit>, r: windows::Win32::Graphics::Direct2D::Common::D2D_RECT_F, act: Act, tip: &str, enabled: bool, g: char, size: f32| {
        if l.hover == Some(act) && enabled {
            p.fill_round(r, 8.0 * s, th.hover);
        }
        let ink = if !enabled { th.text.alpha(0.38) } else if l.pressed == Some(act) { th.text.alpha(0.68) } else { th.text };
        p.glyph(g, size, r, ink);
        if l.focus == Some(act) {
            p.stroke_round(r, 8.0 * s, th.signal, 2.0 * s);
        }
        hits.push(Hit { act, r, tip: tip.into(), enabled });
    };

    // The grip along the top edge moves the box. Double-click puts it back.
    let grip = rect(ox + w / 2.0 - 18.0 * s, oy + 5.0 * s, 36.0 * s, 4.0 * s);
    p.fill_round(grip, 2.0 * s, th.text.alpha(if l.hover == Some(Act::Grip) { 0.32 } else { 0.16 }));
    hits.push(Hit { act: Act::Grip, r: rect(ox + 40.0 * s, oy, w - 80.0 * s, 13.0 * s), tip: "Drag to move · Double-click to reset".into(), enabled: true });

    // The last request and its answer.
    if st.setup && !st.compact {
        let x = ox + pad_x;
        p.text("Welcome to Flick", text_font(), 23.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(x,y,inner,34.0*s), th.text, Align::Left);
        y += 40.0*s;
        for line in ["Ctrl+Alt+→ to type    ·    Ctrl+Alt+. to talk", "Calls use Microsoft online speech. You can start with text.", "Reopen setup any time from Flick in the notification area."] {
            p.text(line, text_font(), 13.0, DWRITE_FONT_WEIGHT_MEDIUM, rect(x,y,inner,21.0*s), th.text.alpha(0.84), Align::Left);
            y += 21.0*s;
        }
        y += 12.0*s;
        let mut left = x;
        for (act,title,width) in [(Act::SetupAgent, if st.ready { "Try a question" } else { "Set up Codex" }, 140.0), (Act::SetupMic,"Microphone",112.0), (Act::SetupSpeech,"Speech",92.0), (Act::SetupDone,"Done",80.0)] {
            let r = rect(left,y,width*s,34.0*s);
            let fill = if act == Act::SetupAgent { th.accent } else { th.text.alpha(0.09) };
            p.fill_round(r,17.0*s,if l.hover == Some(act) { fill.mix(th.text,0.12) } else { fill });
            if l.focus == Some(act) { p.stroke_round(r,17.0*s,th.signal,2.0*s); }
            p.text(title,text_font(),13.0,DWRITE_FONT_WEIGHT_MEDIUM,r,if act == Act::SetupAgent { Rgba(1.0,1.0,1.0,1.0) } else { th.text },Align::Center);
            hits.push(Hit { act, r, tip: title.into(), enabled:true });
            left += (width+10.0)*s;
        }
        y += 52.0*s;
    }
    if !st.compact && (!st.answer.is_empty() || st.busy) {
        let qx = ox + pad_x + 6.0 * s;
        let qw = inner - 12.0 * s - 30.0 * s;
        p.text(&st.question, text_font(), 13.0, DWRITE_FONT_WEIGHT_NORMAL, rect(qx, y, qw, 24.0 * s), th.secondary, Align::Left);
        button(hits, rect(ox + w - pad_x - 6.0 * s - 24.0 * s, y, 24.0 * s, 24.0 * s), Act::NewChat, "New chat · clear the conversation", !st.busy, G_EDIT, 13.0);
        y += 24.0 * s + 8.0 * s;
        if !st.answer.is_empty() {
            if let Some(t) = p.layout(&st.answer, text_font(), 15.0, DWRITE_FONT_WEIGHT_NORMAL, inner - 12.0 * s, 0, false) {
                let (_, th_) = Painter::text_size(&t);
                let h = (th_ * 1.0).clamp(26.0 * s, 157.0 * s);
                field.answer_h = h;
                field.answer_content = th_;
                if let Some(dc) = p.dc {
                    unsafe {
                        dc.PushAxisAlignedClip(&rect(qx, y, inner - 12.0 * s, h), windows::Win32::Graphics::Direct2D::D2D1_ANTIALIAS_MODE_ALIASED);
                    }
                    p.draw_layout(&t, qx, y - l.answer_scroll, th.text);
                    unsafe { dc.PopAxisAlignedClip() };
                }
                hits.push(Hit { act: Act::Body, r: rect(qx, y, inner - 12.0 * s, h), tip: String::new(), enabled: true });
                y += h;
            }
        }
        y += 12.0 * s;
        p.line(ox + pad_x, y, ox + w - pad_x, y, th.stroke, 1.0 * s);
        y += 12.0 * s;
    }

    // Paused, queued or a hint.
    if st.paused || !st.queue.is_empty() {
        let mut x = ox + pad_x;
        let small = |hits: &mut Vec<Hit>, x: &mut f32, label: &str, act: Act, enabled: bool| {
            let tw = p.measure(label, text_font(), 12.0, DWRITE_FONT_WEIGHT_MEDIUM) + 16.0 * s;
            let r = rect(*x, y, tw, 24.0 * s);
            p.fill_round(r, 6.0 * s, if l.hover == Some(act) { th.hover.mix(th.field, 0.5) } else { th.field });
            p.text(label, text_font(), 12.0, DWRITE_FONT_WEIGHT_MEDIUM, r, if enabled { th.signal } else { th.secondary }, Align::Center);
            hits.push(Hit { act, r, tip: String::new(), enabled });
            *x += tw + 8.0 * s;
        };
        if st.paused {
            small(hits, &mut x, "Resume", Act::Resume, st.ready && st.draft.is_empty());
            small(hits, &mut x, "Discard", Act::Discard, true);
        }
        if !st.queue.is_empty() && !st.busy {
            small(hits, &mut x, &format!("Next draft ({})", st.queue.len()), Act::Next, st.draft.is_empty());
        }
        y += 24.0 * s + 12.0 * s;
    }
    if !st.compact && !st.hint.is_empty() {
        if let Some(t) = p.layout(&st.hint, text_font(), 12.0, DWRITE_FONT_WEIGHT_MEDIUM, inner, 0, false) {
            let (_, h) = Painter::text_size(&t);
            p.draw_layout(&t, ox + pad_x, y, th.signal);
            y += h + 12.0 * s;
        }
    }

    // The main row: context, the field, task and call controls, send.
    let line = 19.0 * 1.33 * s;
    let mut right = ox + w - pad_x;
    let send_r = rect(right - 34.0 * s, 0.0, 34.0 * s, 34.0 * s);
    right -= 34.0 * s + 12.0 * s;
    let mic_w = if st.call { 29.0 + 6.0 + 26.0 + 6.0 + 36.0 } else { 26.0 };
    right -= mic_w * s + 12.0 * s;
    let mic_x = right + 12.0 * s;
    let busy_w = if st.busy { (20.0 + 12.0 + 24.0 + 12.0) * s } else { 0.0 };
    right -= busy_w;
    let fx = ox + pad_x + 25.0 * s + 12.0 * s;
    let fw = right - fx;
    let text = l.ed.string();
    let lay = p.layout(if text.is_empty() { " " } else { &text }, text_font(), 19.0, DWRITE_FONT_WEIGHT_NORMAL, fw, 0, false);
    let content_h = lay.as_ref().map(|t| Painter::text_size(t).1).unwrap_or(line).max(line);
    let fh = content_h.min(line * 4.0 + 1.0);
    let row_h = fh.max(34.0 * s);
    let fy = y + (row_h - fh) / 2.0;
    let cy = y + row_h / 2.0;
    field.x = fx;
    field.y = fy;
    field.w = fw;
    field.h = fh;
    field.line = line;
    field.content_h = content_h;

    let clip_r = rect(ox + pad_x, cy - 16.0 * s, 25.0 * s, 32.0 * s);
    if l.hover == Some(Act::Clip) {
        p.fill_round(clip_r, 8.0 * s, th.hover);
    }
    // The Mac's paperclip renders in the secondary ink inside its menu label.
    p.glyph(if st.busy { G_ADD } else { G_ATTACH }, 20.0, clip_r, th.text.alpha(if th.dark { 0.75 } else { 0.6 }));
    hits.push(Hit { act: Act::Clip, r: clip_r, tip: "Add context".into(), enabled: !st.pending });

    hits.push(Hit { act: Act::Field, r: rect(fx - 4.0 * s, y, fw + 8.0 * s, row_h), tip: String::new(), enabled: true });
    if let Some(dc) = p.dc {
        unsafe {
            dc.PushAxisAlignedClip(&rect(fx - 2.0 * s, fy, fw + 4.0 * s, fh), windows::Win32::Graphics::Direct2D::D2D1_ANTIALIAS_MODE_ALIASED);
        }
        let top = fy - l.scroll;
        if text.is_empty() {
            p.text(placeholder(st), text_font(), 19.0, DWRITE_FONT_WEIGHT_NORMAL, rect(fx, fy, fw, line), th.secondary.alpha(0.85), Align::Left);
        }
        if let Some(t) = &lay {
            let (a, b) = l.ed.selection();
            if a != b && l.active {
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
            let (mut cx, mut cy2, mut m) = (0.0f32, 0.0f32, DWRITE_HIT_TEST_METRICS::default());
            unsafe {
                let _ = t.HitTestTextPosition(l.ed.caret as u32, false, &mut cx, &mut cy2, &mut m);
            }
            field.caret = (fx + cx, top + cy2);
            if l.active && l.caret_on && !st.pending {
                p.fill_round(rect(fx + cx - 0.5 * s, top + cy2 + 2.0 * s, 1.6 * s, m.height.max(line) - 4.0 * s), 0.8 * s, th.text);
            }
        }
        unsafe { dc.PopAxisAlignedClip() };
    }
    field.layout = lay;

    let mut x = right + 12.0 * s;
    if st.busy {
        let r = rect(x, cy - 15.0 * s, 20.0 * s, 30.0 * s);
        button(hits, r, Act::Pause, "Pause task", true, ' ', 13.0);
        crate::icons::pause(p, x + 10.0 * s, cy, if l.pressed == Some(Act::Pause) { th.text.alpha(0.68) } else { th.text });
        x += 32.0 * s;
        button(hits, rect(x, cy - 15.0 * s, 24.0 * s, 30.0 * s), Act::Stop, "Stop task", true, ' ', 13.0);
        crate::icons::stop(p, x + 12.0 * s, cy, 10.0, if l.pressed == Some(Act::Stop) { th.text.alpha(0.68) } else { th.text });
    }
    let mut mx = mic_x;
    if st.call {
        let look = crate::pill::Look { st, th, hover: l.hover, pressed: l.pressed, focus: l.focus, reply_pinned: false, now: 0.0 };
        crate::pill::call_buttons_at(p, &look, &mut mx, cy, hits);
    } else {
        button(hits, rect(mx, cy - 17.0 * s, 26.0 * s, 34.0 * s), Act::Talk, "Talk hands-free · Ctrl+Alt+. · Pause to send", st.ready && !st.busy, G_MIC, 18.0);
    }
    let send_r = rect(send_r.left, cy - 17.0 * s, 34.0 * s, 34.0 * s);
    let can = st.can_submit();
    let fill = if l.hover == Some(Act::Send) && can { th.accent.mix(Rgba(1.0, 1.0, 1.0, 1.0), 0.12) } else { th.accent };
    p.fill_circle((send_r.left + send_r.right) / 2.0, cy, 17.0 * s, fill.alpha(if can { if l.pressed == Some(Act::Send) { 0.75 } else { 1.0 } } else { 0.42 }));
    // `arrow.up` at 17 points, semibold, white.
    let (ax, ay) = ((send_r.left + send_r.right) / 2.0, cy);
    p.path(None, Some((Rgba(1.0, 1.0, 1.0, if can { 1.0 } else { 0.8 }), 2.1 * s)), |g| unsafe {
        use windows_numerics::Vector2;
        g.BeginFigure(Vector2 { X: ax, Y: ay + 7.0 * s }, windows::Win32::Graphics::Direct2D::Common::D2D1_FIGURE_BEGIN_HOLLOW);
        g.AddLine(Vector2 { X: ax, Y: ay - 7.0 * s });
        g.EndFigure(windows::Win32::Graphics::Direct2D::Common::D2D1_FIGURE_END_OPEN);
        g.BeginFigure(Vector2 { X: ax - 6.2 * s, Y: ay - 0.8 * s }, windows::Win32::Graphics::Direct2D::Common::D2D1_FIGURE_BEGIN_HOLLOW);
        g.AddLine(Vector2 { X: ax, Y: ay - 7.0 * s });
        g.AddLine(Vector2 { X: ax + 6.2 * s, Y: ay - 0.8 * s });
        g.EndFigure(windows::Win32::Graphics::Direct2D::Common::D2D1_FIGURE_END_OPEN);
    });
    if l.focus == Some(Act::Send) {
        p.stroke_round(send_r, 17.0 * s, th.text, 2.0 * s);
    }
    hits.push(Hit { act: Act::Send, r: send_r, tip: if st.busy { "Add to current task".into() } else { "Send · Enter".into() }, enabled: can });
    y += row_h + 12.0 * s;

    if st.compact { return (w, y - oy + 3.0*s); }
    // The footer: what's in front, the status, and the engine.
    let fy2 = y;
    let mut x = ox + pad_x + 4.0 * s;
    button(hits, rect(x,fy2,24.0*s,22.0*s), Act::Library, "Memory library", !st.private && !st.busy, '\u{E8F1}', 14.0);
    x += 30.0*s;
    let focus = if st.private { "Private".to_string() } else { st.focus.clone() };
    let ink = th.text.alpha(0.78);
    if !focus.is_empty() {
        let fw = p.measure(&focus, text_font(), 12.0, DWRITE_FONT_WEIGHT_MEDIUM).min(150.0 * s);
        p.text(&focus, text_font(), 12.0, DWRITE_FONT_WEIGHT_MEDIUM, rect(x, fy2, fw, 21.0 * s), ink, Align::Left);
        x += fw + 7.0 * s;
    }
    let dot = if st.failed { th.warning } else if st.listening { Rgba::hex(0x16C60C, 1.0) } else if st.busy { th.accent } else { th.secondary };
    p.fill_circle(x + 3.0 * s, fy2 + 10.5 * s, 3.0 * s, dot);
    x += 13.0 * s;
    let engine = if !st.ready { "Connecting…".to_string() } else { st.engine_name() };
    let ew = p.measure(&engine, text_font(), 12.0, DWRITE_FONT_WEIGHT_MEDIUM) + 26.0 * s;
    let er = rect(ox + w - pad_x - 4.0 * s - ew, fy2, ew, 21.0 * s);
    let phase_w = (er.left - x - 8.0 * s).max(0.0);
    p.text(&st.phase(), text_font(), 12.0, DWRITE_FONT_WEIGHT_MEDIUM, rect(x, fy2, phase_w, 21.0 * s), ink, Align::Left);
    let enabled = !st.busy && !st.call;
    if l.hover == Some(Act::Engine) && enabled {
        p.fill_round(er, 6.0 * s, th.hover);
    }
    p.text(&engine, text_font(), 12.0, DWRITE_FONT_WEIGHT_MEDIUM, rect(er.left + 4.0 * s, fy2, ew - 26.0 * s, 21.0 * s), if enabled { ink } else { ink.alpha(0.6) }, Align::Left);
    p.glyph(G_SLIDERS, 11.0, rect(er.right - 20.0 * s, fy2, 18.0 * s, 21.0 * s), ink);
    if l.focus == Some(Act::Engine) {
        p.stroke_round(er, 6.0 * s, th.signal, 2.0 * s);
    }
    hits.push(Hit { act: Act::Engine, r: er, tip: "Model, thinking and controls".into(), enabled });
    y += 21.0 * s + 15.0 * s;
    (w, y - oy)
}
