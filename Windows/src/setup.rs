//! The first thing anyone sees. It shows what Flick does, and there is only ever one thing to press.

use windows::Win32::Graphics::Direct2D::Common::{D2D_RECT_F, D2D1_FIGURE_BEGIN_FILLED, D2D1_FIGURE_END_CLOSED};
use windows::Win32::Graphics::DirectWrite::*;

use crate::gfx::{rect, Align, Painter};
use crate::icons;
use crate::mic::{self, Off};
use crate::pill::{G_CLOSE, G_MIC};
use crate::theme::{text_font, Rgba, Theme};
use crate::ui::{Act, Hit};

pub const SIZE: (f32, f32) = (500.0, 520.0);
pub const BAR: (f32, f32) = (452.0, 92.0);

#[derive(Debug, Clone, PartialEq)]
pub enum Stage {
    /// Fetching what Flick needs: how far, and how long is left.
    Getting(f32, String),
    /// Starting up, for a moment.
    Opening,
    Trouble(String),
    /// With a word about the last try, if there was one.
    SignIn(String),
    Waiting,
    /// Windows keeps the microphone from Flick, and which switch does it.
    Microphone(Off),
    /// The same, once Settings is open: only a bar beside it, saying what to turn on.
    Switch(Off),
    Ready,
}

/// What the three rows at the end do. The last one starts a call.
pub const TRY: [&str; 3] = ["Write a short shopping list in Notepad", "What’s on my screen?", "Talk to me instead"];

pub struct Look<'a> {
    pub stage: &'a Stage,
    pub th: &'a Theme,
    /// Seconds into the demonstration.
    pub at: f32,
    /// 0 as a stage comes in, 1 once it has.
    pub t: f32,
    pub shortcut: &'a str,
    pub alternative: Option<(Act, &'static str)>,
    pub hover: Option<Act>,
    pub pressed: Option<Act>,
    pub focus: Option<Act>,
}

pub const LOOP: f32 = 10.0;

fn smooth(t: f32) -> f32 {
    let t = t.clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}
/// As much of `words` as has been typed `since` seconds after it began.
fn typed(words: &str, since: f32, speed: f32) -> String {
    words.chars().take((since * speed).max(0.0) as usize).collect()
}

/// The Mac's backdrop for its drawings: system blue going to mint.
fn backdrop(p: &Painter, th: &Theme, area: D2D_RECT_F) {
    let s = p.s;
    if th.high_contrast { return p.stroke_round(area, 20.0 * s, th.stroke, s); }
    p.fill_round_fade(area, 20.0 * s, th.accent.alpha(0.34), Rgba::hex(0x00C7BE, if th.dark { 0.30 } else { 0.26 }));
    p.stroke_round(area, 20.0 * s, th.text.alpha(0.09), 0.7 * s);
}

/// A little desktop where Flick is asked for something and does it.
fn demo(p: &Painter, l: &Look, r: &dyn Fn(f32, f32, f32, f32) -> D2D_RECT_F) {
    let (s, th) = (p.s, l.th);
    let at = l.at;
    let ink = th.text;
    let show = smooth(at / 0.35) * smooth((LOOP - at) / 0.35);
    let regular = DWRITE_FONT_WEIGHT_NORMAL;
    let bold = DWRITE_FONT_WEIGHT_SEMI_BOLD;
    backdrop(p, th, r(24.0, 24.0, 452.0, 174.0));

    // Notepad comes up once Flick starts on it, and fills in by itself.
    let up = smooth((at - 2.7) / 0.4) * show;
    if up > 0.0 {
        let y = 92.0 + 12.0 * (1.0 - up);
        let paper = if th.dark { Rgba::hex(0x20262C, 1.0) } else { Rgba::hex(0xFFFFFF, 1.0) };
        p.fill_round(r(127.0, y + 2.0, 246.0, 98.0 - 12.0 * (1.0 - up)), 10.0 * s, Rgba(0.0, 0.0, 0.0, 0.10 * up));
        p.fill_round(r(128.0, y, 244.0, 98.0 - 12.0 * (1.0 - up)), 9.0 * s, paper.alpha(up));
        p.text("Notepad", text_font(), 10.5, DWRITE_FONT_WEIGHT_MEDIUM, r(140.0, y + 4.0, 120.0, 18.0), ink.alpha(0.62 * up), Align::Left);
        p.line(r(128.0, 0.0, 0.0, 0.0).left, r(0.0, y + 24.0, 0.0, 0.0).top, r(372.0, 0.0, 0.0, 0.0).left, r(0.0, y + 24.0, 0.0, 0.0).top, ink.alpha(0.10 * up), s);
        for (i, (words, from)) in [("Shopping list", 3.3), ("Milk", 4.1), ("Bread", 4.5), ("Eggs", 4.9)].iter().enumerate() {
            let line = typed(words, at - from, 18.0);
            p.text(&line, text_font(), 12.0, if i == 0 { bold } else { regular }, r(140.0, y + 27.0 + i as f32 * 16.5, 200.0, 17.0), ink.alpha(up), Align::Left);
        }
    }

    // The pill itself, as it looks at the top of the screen.
    let body = if th.dark { Rgba::hex(0x2B333B, 1.0) } else { Rgba::hex(0xFFFFFF, 1.0) };
    p.fill_round(r(109.0, 42.0, 282.0, 36.0), 18.0 * s, Rgba(0.0, 0.0, 0.0, 0.10));
    p.fill_round(r(110.0, 40.0, 280.0, 36.0), 18.0 * s, body);
    p.stroke_round(r(110.0, 40.0, 280.0, 36.0), 18.0 * s, th.stroke, 0.7 * s);
    let words = |t: &str, a: f32| { p.text(t, text_font(), 13.0, DWRITE_FONT_WEIGHT_MEDIUM, r(146.0, 40.0, 206.0, 36.0), ink.alpha(a), Align::Left); };
    let (cx, cy) = (r(129.0, 0.0, 0.0, 0.0).left, r(0.0, 58.0, 0.0, 0.0).top);
    if at < 2.5 {
        let ask = "Write my shopping list";
        let line = typed(ask, at - 0.5, 14.0);
        if line.is_empty() { words("Ask Flick…", 0.55 * show); } else { words(&line, 1.0); }
        p.glyph('\u{E710}', 12.0, r(113.0, 40.0, 32.0, 36.0), ink.alpha(0.8));
        let ready = line.len() == ask.len();
        let push = if at > 2.25 { 0.86 } else { 1.0 };
        let c = r(371.0, 58.0, 0.0, 0.0);
        p.fill_circle(c.left, c.top, 13.0 * s * push, th.accent.alpha(if ready { 1.0 } else { 0.35 }));
        icons::arrow_up(p, c.left, c.top, Rgba::hex(0xFFFFFF, 1.0));
    } else if at < 5.6 {
        for i in 0..3 {
            let beat = ((at * 4.6 - i as f32 * 0.8).sin() * 0.5 + 0.5) * 0.7 + 0.3;
            p.fill_circle(cx + (i as f32 - 1.0) * 7.0 * s, cy, 2.5 * s, th.blue.alpha(beat));
        }
        words("Working…", 1.0);
    } else {
        p.glyph(crate::state::glyph("checkmark.circle.fill"), 16.0, r(115.0, 40.0, 28.0, 36.0), th.blue.alpha(show));
        words("Done. Your list is ready.", show);
    }
}

/// What this step says, for a screen reader: a name that only changes with the step, and what is under it.
pub fn words(stage: &Stage) -> (String, String) {
    match stage {
        Stage::Getting(_, left) => ("Getting Flick ready".into(), left.clone()),
        Stage::Opening => ("Almost ready".into(), String::new()),
        Stage::Trouble(why) => (why.clone(), String::new()),
        Stage::SignIn(note) => ("Tell your PC what to do. To start, sign in with ChatGPT.".into(), note.clone()),
        Stage::Waiting => ("Sign in using your browser. Flick carries on by itself when you’re done.".into(), String::new()),
        Stage::Microphone(off) => (format!("Let Flick hear you. Windows has the microphone off. The switch to turn on is “{}”.", off.name()), String::new()),
        Stage::Switch(off) => (format!("Turn on “{}”. Flick carries on by itself.", off.name()), String::new()),
        Stage::Ready => ("You’re ready. Pick one and watch Flick do it.".into(), String::new()),
    }
}

/// A switch as Windows draws it, from off (0) to on (1).
fn switch(p: &Painter, l: &Look, x: f32, y: f32, on: f32, a: f32) {
    let (s, th) = (p.s, l.th);
    let area = rect(x, y, 40.0 * s, 20.0 * s);
    p.fill_round(area, 10.0 * s, th.accent.alpha(on * a));
    p.stroke_round(area, 10.0 * s, th.text.alpha(0.55 * (1.0 - on) * a), 1.2 * s);
    let knob = if on > 0.5 { Rgba::hex(0xFFFFFF, 1.0) } else { th.text.alpha(0.7) };
    p.fill_circle(x + (10.0 + 20.0 * on) * s, y + 10.0 * s, (6.0 + on) * s, knob.alpha(a));
}
/// The pointer going to a switch, pressing it, and the switch turning on. Gives how far on it is.
fn press_it(at: f32) -> (f32, f32, f32) {
    let t = at.rem_euclid(LOOP / 3.0);
    (smooth((t - 1.1) / 0.18), smooth((t - 0.2) / 0.7), smooth(t / 0.3) * smooth((LOOP / 3.0 - t) / 0.3))
}
fn pointer(p: &Painter, x: f32, y: f32, a: f32) {
    let s = p.s;
    let at = |dx: f32, dy: f32| windows_numerics::Vector2 { X: x + dx * s, Y: y + dy * s };
    p.path(Some(Rgba::hex(0xFFFFFF, a)), Some((Rgba::hex(0x000000, 0.8 * a), 1.0 * s)), |k| unsafe {
        k.BeginFigure(at(0.0, 0.0), D2D1_FIGURE_BEGIN_FILLED);
        for (dx, dy) in [(0.0, 16.0), (3.8, 12.4), (6.6, 18.4), (9.0, 17.2), (6.3, 11.4), (11.4, 11.0)] {
            k.AddLine(at(dx, dy));
        }
        k.EndFigure(D2D1_FIGURE_END_CLOSED);
    });
}

/// Windows' own list of microphone switches, as this PC has them now, with the one to turn on turning on.
fn switches(p: &Painter, l: &Look, off: Off, r: &dyn Fn(f32, f32, f32, f32) -> D2D_RECT_F) {
    let (s, th) = (p.s, l.th);
    backdrop(p, th, r(24.0, 24.0, 452.0, 174.0));
    let paper = if th.dark { Rgba::hex(0x20262C, 1.0) } else { Rgba::hex(0xFFFFFF, 1.0) };
    let (on, near, show) = press_it(l.at);
    for (i, each) in mic::ALL.into_iter().enumerate() {
        let y = 43.0 + i as f32 * 46.0;
        let this = each == off;
        p.fill_round(r(63.0, y + 1.0, 374.0, 40.0), 8.0 * s, Rgba(0.0, 0.0, 0.0, 0.08));
        p.fill_round(r(64.0, y, 372.0, 40.0), 8.0 * s, paper);
        if this { p.stroke_round(r(64.0, y, 372.0, 40.0), 8.0 * s, th.blue, 1.6 * s); }
        p.text(each.name(), text_font(), 12.5, if this { DWRITE_FONT_WEIGHT_SEMI_BOLD } else { DWRITE_FONT_WEIGHT_NORMAL }, r(78.0, y, 292.0, 40.0), th.text.alpha(if this { 1.0 } else { 0.62 }), Align::Left);
        let k = r(380.0, y + 10.0, 0.0, 0.0);
        let state = if this { on } else if (each as u8) < off as u8 { 1.0 } else { 0.0 };
        switch(p, l, k.left, k.top, state, if this { 1.0 } else { 0.55 });
        if this { pointer(p, k.left + (24.0 + 40.0 * (1.0 - near)) * s, k.top + (12.0 + 34.0 * (1.0 - near)) * s, show); }
    }
}

/// The bar beside Settings: one switch at a time, and it knows when each is on.
fn bar(p: &Painter, l: &Look, off: Off, ox: f32, oy: f32, hits: &mut Vec<Hit>) -> (f32, f32) {
    let (s, th) = (p.s, l.th);
    let r = |x: f32, y: f32, w: f32, h: f32| rect(ox + x * s, oy + y * s, w * s, h * s);
    let ink = th.text;
    let muted = if th.dark { ink.alpha(0.72) } else { th.secondary };
    let c = r(44.0, 46.0, 0.0, 0.0);
    p.fill_circle(c.left, c.top, 24.0 * s, th.blue.alpha(0.16));
    p.glyph(G_MIC, 20.0, r(20.0, 22.0, 48.0, 48.0), th.blue);
    let dy = 6.0 * (1.0 - l.t);
    p.text(if off == Off::Desktop { "Further down, turn on" } else { "Turn on" }, text_font(), 12.5, DWRITE_FONT_WEIGHT_MEDIUM, r(82.0, 17.0 + dy, 270.0, 18.0), muted, Align::Left);
    p.text(off.name(), text_font(), 15.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, r(82.0, 35.0 + dy, 300.0, 22.0), ink, Align::Left);
    p.text("Flick carries on by itself.", text_font(), 12.5, DWRITE_FONT_WEIGHT_MEDIUM, r(82.0, 58.0 + dy, 270.0, 18.0), muted, Align::Left);
    let (on, _, _) = press_it(l.at);
    let k = r(388.0, 52.0, 0.0, 0.0);
    switch(p, l, k.left, k.top, on, 1.0);
    let area = r(414.0, 8.0, 30.0, 30.0);
    let (over, down) = (l.hover == Some(Act::SetupSkip), l.pressed == Some(Act::SetupSkip));
    if over || down { p.fill_round(area, 15.0 * s, ink.alpha(if down { 0.14 } else { 0.07 })); }
    if l.focus == Some(Act::SetupSkip) { p.stroke_round(area, 15.0 * s, th.blue, 2.0 * s); }
    p.glyph(G_CLOSE, 10.0, area, muted);
    hits.push(Hit { act: Act::SetupSkip, r: area, name: "Not now".into(), tip: "Not now".into(), enabled: true });
    (BAR.0 * s, BAR.1 * s)
}

pub fn draw(p: &Painter, l: &Look, ox: f32, oy: f32, hits: &mut Vec<Hit>) -> (f32, f32) {
    let (s, th) = (p.s, l.th);
    if let Stage::Switch(off) = l.stage { return bar(p, l, *off, ox, oy, hits); }
    let r = |x: f32, y: f32, w: f32, h: f32| rect(ox + x * s, oy + y * s, w * s, h * s);
    let ink = th.text;
    let muted = if th.dark { ink.alpha(0.72) } else { th.secondary };
    let (med, bold) = (DWRITE_FONT_WEIGHT_MEDIUM, DWRITE_FONT_WEIGHT_SEMI_BOLD);
    let center = |t: &str, y: f32, h: f32, size: f32, weight, c: Rgba| { p.text(t, text_font(), size, weight, r(20.0, y, 460.0, h), c, Align::Center); };
    let hot = |hits: &mut Vec<Hit>, a: Act, area: D2D_RECT_F, radius: f32, name: &str| {
        let (over, down) = (l.hover == Some(a), l.pressed == Some(a));
        if over || down { p.fill_round(area, radius * s, ink.alpha(if down { 0.14 } else { 0.07 })); }
        if l.focus == Some(a) { p.stroke_round(area, radius * s, th.blue, 2.0 * s); }
        hits.push(Hit { act: a, r: area, name: name.into(), tip: if a == Act::Back { name.into() } else { String::new() }, enabled: true });
    };
    // The one thing to press. It gives a little under the pointer.
    let main = |hits: &mut Vec<Hit>, a: Act, label: &str, y: f32| {
        let d = if l.pressed == Some(a) { 2.0 } else { 0.0 };
        let area = r(30.0 + d, y + d, 440.0 - d * 2.0, 54.0 - d * 2.0);
        p.fill_round(area, 27.0 * s, if l.hover == Some(a) { th.accent.mix(Rgba(1.0, 1.0, 1.0, th.accent.3), 0.10) } else { th.accent });
        if l.focus == Some(a) { p.stroke_round(area, 27.0 * s, ink, 2.0 * s); }
        p.text(label, text_font(), 17.0, bold, area, th.on_accent, Align::Center);
        hits.push(Hit { act: a, r: r(30.0, y, 440.0, 54.0), name: label.into(), tip: String::new(), enabled: true });
    };

    if let Stage::Microphone(off) = l.stage { switches(p, l, *off, &r); } else { demo(p, l, &r); }
    hot(hits, Act::Back, r(436.0, 30.0, 34.0, 34.0), 17.0, "Close");
    p.glyph(G_CLOSE, 12.0, r(436.0, 30.0, 34.0, 34.0), muted);

    let ready = *l.stage == Stage::Ready;
    let (title, under) = match l.stage {
        Stage::Ready => ("You’re ready. Try one.", "Pick one and watch Flick do it."),
        Stage::Microphone(_) => ("Let Flick hear you", "Windows has the microphone off. This is the switch to turn on."),
        _ => ("Tell your PC what to do", "Type it or say it. Flick does the clicking and typing."),
    };
    center(title, 214.0, 38.0, 27.0, bold, ink);
    center(under, 253.0, 24.0, 15.0, med, muted);
    // A quiet progress cue keeps the short setup easy to place in memory.
    for i in 0..3 {
        let c = if (ready && i == 2) || (!ready && i == 0) { th.blue } else { ink.alpha(0.18) };
        p.fill_circle(236.0 * s + i as f32 * 14.0 * s, 282.0 * s, 3.0 * s, c);
    }

    // Each stage comes up into its place.
    let dy = 8.0 * (1.0 - l.t);
    match l.stage {
        Stage::Getting(f, left) => {
            p.text("Getting Flick ready", text_font(), 16.0, bold, r(32.0, 312.0 + dy, 300.0, 26.0), ink, Align::Left);
            p.text(&format!("{}%", (f * 100.0).round()), text_font(), 16.0, bold, r(368.0, 312.0 + dy, 100.0, 26.0), th.blue, Align::Right);
            p.fill_round(r(30.0, 346.0 + dy, 440.0, 12.0), 6.0 * s, ink.alpha(0.11));
            p.fill_round(r(30.0, 346.0 + dy, (440.0 * f).max(12.0), 12.0), 6.0 * s, th.blue);
            center(left, 370.0 + dy, 24.0, 14.0, med, muted);
        }
        Stage::Opening => {
            p.fill_round(r(30.0, 318.0 + dy, 440.0, 54.0), 27.0 * s, ink.alpha(0.08));
            center("Almost ready…", 318.0 + dy, 54.0, 17.0, bold, muted);
        }
        Stage::Trouble(why) => {
            if let Some(t) = p.layout(why, text_font(), 15.0, med, 420.0 * s, 2, false) {
                unsafe { let _ = t.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER); }
                let h = Painter::text_size(&t).1;
                p.draw_layout(&t, ox + 40.0 * s, oy + (312.0 + dy) * s - h / 2.0, ink);
            }
            main(hits, Act::SetupAgent, "Try again", 348.0 + dy);
        }
        Stage::SignIn(note) => {
            main(hits, Act::SetupAgent, "Sign in with ChatGPT", 312.0 + dy);
            center(if note.is_empty() { "Opens your browser. No account yet? You can make one there." } else { note }, 378.0 + dy, 24.0, 14.0, med, if note.is_empty() { muted } else { ink });
        }
        Stage::Waiting => {
            center("Sign in using your browser", 300.0 + dy, 28.0, 17.0, bold, ink);
            center("Flick carries on by itself when you’re done.", 328.0 + dy, 24.0, 14.0, med, muted);
            let area = r(130.0, 368.0 + dy, 240.0, 46.0);
            p.fill_round(area, 23.0 * s, ink.alpha(0.08));
            hot(hits, Act::SetupAgent, area, 23.0, "Open the page again");
            p.text("Open the page again", text_font(), 15.0, bold, area, ink, Align::Center);
        }
        Stage::Microphone(_) => {
            main(hits, Act::SetupAgent, "Open microphone settings", 312.0 + dy);
            center("Flick shows you where it is, and carries on by itself.", 378.0 + dy, 24.0, 14.0, med, muted);
        }
        Stage::Switch(_) => {}
        Stage::Ready => {
            center("Try it yourself", 278.0 + dy, 20.0, 13.5, med, muted);
            for (i, words) in TRY.iter().enumerate() {
                let y = 290.0 + i as f32 * 56.0 + dy;
                let area = r(30.0, y, 440.0, 50.0);
                p.fill_round(area, 16.0 * s, ink.alpha(0.055));
                hot(hits, Act::Try(i as u8), area, 16.0, words);
                p.glyph(['\u{E70F}', '\u{E7F4}', G_MIC][i], 17.0, r(38.0, y, 40.0, 50.0), th.blue);
                p.text(words, text_font(), 15.5, bold, r(84.0, y, 340.0, 50.0), ink, Align::Left);
                p.glyph('\u{E76C}', 11.0, r(432.0, y, 28.0, 50.0), muted);
            }
        }
    }
    if ready {
        let area = r(170.0, 458.0, 160.0, 30.0);
        hot(hits, Act::SetupDone, area, 15.0, "Just open Flick");
        p.text("Just open Flick", text_font(), 13.5, bold, area, th.blue, Align::Center);
        center(l.shortcut, 488.0, 20.0, 12.5, med, muted);
        center("Press × to close Flick", 506.0, 18.0, 12.0, med, muted);
    } else if matches!(l.stage, Stage::Microphone(_)) {
        let area = r(150.0, 446.0, 200.0, 32.0);
        hot(hits, Act::SetupSkip, area, 16.0, "Not now, I’ll type");
        p.text("Not now, I’ll type", text_font(), 13.5, bold, area, th.blue, Align::Center);
    } else if let Some((act, label)) = l.alternative.filter(|_| !matches!(l.stage, Stage::Waiting)) {
        let area = r(150.0, 446.0, 200.0, 32.0);
        hot(hits, act, area, 16.0, label);
        p.text(label, text_font(), 13.5, bold, area, th.blue, Align::Center);
    } else {
        center("Flick asks only before what can’t be undone.", 462.0, 22.0, 13.0, med, muted);
    }
    (SIZE.0 * s, SIZE.1 * s)
}
