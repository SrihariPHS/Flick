//! The first thing anyone sees. It shows what Flick does, with one next step and a choice of assistant.

use windows::Win32::Graphics::Direct2D::Common::D2D_RECT_F;
use windows::Win32::Graphics::DirectWrite::*;

use crate::gfx::{rect, Align, Painter};
use crate::icons;
use crate::pill::{G_CLOSE, G_MIC};
use crate::theme::{text_font, Rgba, Theme};
use crate::ui::{Act, Hit};

pub const SIZE: (f32, f32) = (500.0, 520.0);

#[derive(Debug, Clone, PartialEq)]
pub enum Stage {
    /// Fetching what Flick needs: how far, and how long is left.
    Getting(f32, String),
    /// Starting up, for a moment.
    Opening,
    /// Windows is still looking the new program over.
    Starting,
    Trouble(String),
    /// With a word about the last try, if there was one.
    SignIn(String),
    Waiting,
    Ready,
}

/// What the three rows at the end do. The last one starts a call.
pub const TRY: [&str; 3] = ["Write a short shopping list in Notepad", "What’s on my screen?", "Start a voice call"];

pub struct Look<'a> {
    pub stage: &'a Stage,
    pub th: &'a Theme,
    /// Seconds into the demonstration.
    pub at: f32,
    /// 0 as a stage comes in, 1 once it has.
    pub t: f32,
    pub shortcut: &'a str,
    pub choice: String,
    pub claude: bool,
    pub device_code: Option<&'a str>,
    pub hover: Option<Act>,
    pub pressed: Option<Act>,
    pub focus: Option<Act>,
}

pub const DEMO_END: f32 = 6.0;

fn smooth(t: f32) -> f32 {
    let t = t.clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}
/// As much of `words` as has been typed `since` seconds after it began.
fn typed(words: &str, since: f32, speed: f32) -> String {
    words.chars().take((since * speed).max(0.0) as usize).collect()
}

/// A little desktop where Flick is asked for something and does it.
fn demo(p: &Painter, l: &Look, r: &dyn Fn(f32, f32, f32, f32) -> D2D_RECT_F) {
    let (s, th) = (p.s, l.th);
    let at = l.at;
    let ink = th.text;
    let show = smooth(at / 0.35);
    let regular = DWRITE_FONT_WEIGHT_NORMAL;
    let bold = DWRITE_FONT_WEIGHT_SEMI_BOLD;
    p.fill_round(r(24.0, 24.0, 452.0, 174.0), 20.0 * s, th.signal.alpha(if th.dark { 0.13 } else { 0.12 }));

    // This is an example, even when reduced motion shows only its last frame.
    p.text("Example", text_font(), 12.0, bold, r(40.0, 40.0, 65.0, 36.0), th.signal, Align::Left);

    // Notepad comes up once Flick starts on it, and fills in by itself.
    let up = smooth((at - 2.7) / 0.4) * show;
    if up > 0.0 {
        let y = 92.0 + 12.0 * (1.0 - up);
        let paper = if th.high_contrast { th.solid_fill } else if th.dark { Rgba::hex(0x20262C, 1.0) } else { Rgba::hex(0xFFFFFF, 1.0) };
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
    let body = if th.high_contrast { th.solid_fill } else if th.dark { Rgba::hex(0x2B333B, 1.0) } else { Rgba::hex(0xFFFFFF, 1.0) };
    p.fill_round(r(109.0, 42.0, 282.0, 36.0), 18.0 * s, Rgba(0.0, 0.0, 0.0, 0.10));
    p.fill_round(r(110.0, 40.0, 280.0, 36.0), 18.0 * s, body);
    p.stroke_round(r(110.0, 40.0, 280.0, 36.0), 18.0 * s, th.stroke, 0.7 * s);
    let words = |t: &str, a: f32| { p.text(t, text_font(), 13.0, DWRITE_FONT_WEIGHT_MEDIUM, r(146.0, 40.0, 206.0, 36.0), ink.alpha(a), Align::Left); };
    let (cx, cy) = (r(129.0, 0.0, 0.0, 0.0).left, r(0.0, 58.0, 0.0, 0.0).top);
    if at < 2.5 {
        let ask = "Write my shopping list";
        let line = typed(ask, at - 0.5, 14.0);
        if line.is_empty() { words("Talk or type", 0.55 * show); } else { words(&line, 1.0); }
        p.glyph('\u{E710}', 12.0, r(113.0, 40.0, 32.0, 36.0), ink.alpha(0.8));
        let ready = line.len() == ask.len();
        let push = if at > 2.25 { 0.86 } else { 1.0 };
        let c = r(371.0, 58.0, 0.0, 0.0);
        p.fill_circle(c.left, c.top, 13.0 * s * push, th.accent.alpha(if ready { 1.0 } else { 0.35 }));
        icons::arrow_up(p, c.left, c.top, th.on_accent);
    } else if at < 5.6 {
        for i in 0..3 {
            let beat = ((at * 4.6 - i as f32 * 0.8).sin() * 0.5 + 0.5) * 0.7 + 0.3;
            p.fill_circle(cx + (i as f32 - 1.0) * 7.0 * s, cy, 2.5 * s, th.signal.alpha(beat));
        }
        words(if at < 3.3 { "Opening Notepad" } else { "Typing in Notepad" }, 1.0);
    } else {
        p.glyph(crate::state::glyph("checkmark.circle.fill"), 16.0, r(115.0, 40.0, 28.0, 36.0), th.signal.alpha(show));
        words("Done. Your list is ready.", show);
    }
}

pub fn draw(p: &Painter, l: &Look, ox: f32, oy: f32, hits: &mut Vec<Hit>) -> (f32, f32) {
    let (s, th) = (p.s, l.th);
    if p.dc.is_none() { return (SIZE.0 * s, SIZE.1 * s); }
    let r = |x: f32, y: f32, w: f32, h: f32| rect(ox + x * s, oy + y * s, w * s, h * s);
    let ink = th.text;
    let muted = if th.dark && !th.high_contrast { ink.alpha(0.75) } else { th.secondary };
    let (med, bold) = (DWRITE_FONT_WEIGHT_MEDIUM, DWRITE_FONT_WEIGHT_SEMI_BOLD);
    let center = |t: &str, y: f32, h: f32, size: f32, weight, c: Rgba| { p.text(t, text_font(), size, weight, r(20.0, y, 460.0, h), c, Align::Center); };
    let hot = |hits: &mut Vec<Hit>, a: Act, area: D2D_RECT_F, radius: f32, tip: &str| {
        let (over, down) = (l.hover == Some(a), l.pressed == Some(a));
        if over || down { p.fill_round(area, radius * s, ink.alpha(if down { 0.14 } else { 0.07 })); }
        if th.high_contrast || l.focus == Some(a) {
            p.stroke_round(area, radius * s, if l.focus == Some(a) { ink } else { th.stroke }, if l.focus == Some(a) { 3.0 * s } else { s });
        }
        hits.push(Hit { act: a, r: area, tip: tip.into(), enabled: true });
    };
    // The one thing to press. It gives a little under the pointer.
    let main = |hits: &mut Vec<Hit>, a: Act, label: &str, y: f32| {
        let d = if l.pressed == Some(a) && !th.reduced_motion { 2.0 } else { 0.0 };
        let area = r(30.0 + d, y + d, 440.0 - d * 2.0, 54.0 - d * 2.0);
        p.fill_round(area, 27.0 * s, if l.hover == Some(a) && !th.high_contrast { th.accent.mix(Rgba(1.0, 1.0, 1.0, th.accent.3), 0.10) } else { th.accent });
        if l.focus == Some(a) { p.stroke_round(area, 27.0 * s, ink, 2.0 * s); }
        p.text(label, text_font(), 17.0, bold, area, th.on_accent, Align::Center);
        hits.push(Hit { act: a, r: r(30.0, y, 440.0, 54.0), tip: label.into(), enabled: true });
    };

    let ready = *l.stage == Stage::Ready;
    if !ready {
        demo(p, l, &r);
        center("Tell your PC what to do", 206., 38., 25., bold, ink);
        center("Type or speak. Flick asks before sending or deleting.", 245., 24., 14., med, muted);
    }
    let dy = 6. * (1. - l.t);
    match l.stage {
        Stage::Getting(f, left) => {
            let f = f.clamp(0., 1.);
            p.text(if l.claude { "Getting Claude ready" } else { "Getting Codex ready" }, text_font(), 16., bold, r(32., 350. + dy, 300., 26.), ink, Align::Left);
            p.text(&format!("{}%", (f * 100.).round()), text_font(), 16., bold, r(368., 350. + dy, 100., 26.), ink, Align::Right);
            p.fill_round(r(30., 387. + dy, 440., 8.), 4. * s, ink.alpha(0.15));
            if f > 0. {
                p.fill_round(r(30., 387. + dy, (440. * f).max(8.), 8.), 4. * s, th.signal);
            }
            center(left, 409. + dy, 24., 14., med, muted);
        }
        Stage::Opening => center("Connecting…", 364. + dy, 54., 17., bold, muted),
        Stage::Starting => {
            center(if l.claude { "Starting Claude…" } else { "Starting Codex…" }, 356. + dy, 30., 17., bold, ink);
            center("Windows checks it the first time. This can take a minute or two.", 390. + dy, 24., 14., med, muted);
        }
        Stage::Trouble(why) => {
            if let Some(t) = p.layout(why, text_font(), 15., med, 420. * s, 3, false) {
                unsafe {
                    let _ = t.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
                    let _ = t.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
                    let _ = t.SetMaxHeight(66. * s);
                }
                p.draw_layout(&t, ox + 40. * s, oy + (340. + dy) * s, ink);
            }
            main(hits, Act::SetupAgent, "Try again", 420. + dy);
        }
        Stage::SignIn(note) => {
            main(hits, Act::SetupAgent, if l.claude { "Sign in with Claude" } else { "Sign in with ChatGPT" }, 368. + dy);
            center(if note.is_empty() { "Your browser will open. Come back here when you’re done." } else { note }, 438. + dy, 24., 14., med, muted);
        }
        Stage::Waiting => {
            if let Some(code) = l.device_code {
                center("Enter this code on the ChatGPT page", 344. + dy, 26., 15., med, muted);
                center(code, 370. + dy, 32., 21., bold, ink);
            } else {
                center("Sign in using your browser", 346. + dy, 28., 17., bold, ink);
                center("Flick will come back when you’re done.", 374. + dy, 24., 14., med, muted);
            }
            main(hits, Act::SetupAgent, "Open browser again", 410. + dy);
            if l.claude {
                let code = r(75., 472. + dy, 175., 30.);
                hot(hits, Act::Option(423), code, 15., "Enter a code from Claude");
                p.text("Enter a code", text_font(), 14., bold, code, th.signal, Align::Center);
            }
            let area = r(if l.claude { 270. } else { 175. }, 472. + dy, 150., 30.);
            hot(hits, Act::Option(419), area, 15., "Start over");
            p.text("Start over", text_font(), 14., bold, area, th.signal, Align::Center);
        }
        Stage::Ready => {
            // Enter and the first Tab target both open an empty composer.
            // Only choosing an example can start a request or turn on the mic.
            center("Flick is ready", 35., 40., 26., bold, ink);
            center("Click Flick on the taskbar any time to type or talk.", 78., 24., 14., med, muted);
            main(hits, Act::SetupDone, "Open Flick", 120. + dy);
            center(l.shortcut, 183. + dy, 22., 13., med, muted);
            p.text("Or try it now", text_font(), 15., bold, r(32., 229., 430., 26.), ink, Align::Left);
            for (i, words) in TRY.iter().enumerate() {
                let y = 264. + i as f32 * 51. + dy;
                let area = r(30., y, 440., 44.);
                p.fill_round(area, 12. * s, ink.alpha(0.055));
                hot(hits, Act::Try(i as u8), area, 12., words);
                p.glyph(['\u{E70F}', '\u{E7F4}', G_MIC][i], 17., r(38., y, 40., 44.), th.signal);
                p.text(words, text_font(), 15., bold, r(84., y, 340., 44.), ink, Align::Left);
                p.glyph('\u{E76C}', 11., r(432., y, 28., 44.), muted);
            }
        }
    }
    // Put the main action first in the tab order. Use the same picker as Settings.
    let y = if ready { 444. } else { 285. };
    let area = r(30., y, 440., 44.);
    p.stroke_round(area, 12. * s, th.stroke, s);
    hot(hits, Act::Model, area, 12., &l.choice);
    p.text("AI and model", text_font(), 14., bold, r(46., y, 100., 44.), muted, Align::Left);
    p.text(&l.choice, text_font(), 14., med, r(150., y, 270., 44.), ink, Align::Right);
    p.glyph('\u{E70D}', 12., r(430., y, 30., 44.), muted);
    hot(hits, Act::Back, r(432., 30., 38., 38.), 19., "Close");
    p.glyph(G_CLOSE, 12., r(432., 30., 38., 38.), ink);
    (SIZE.0 * s, SIZE.1 * s)
}
