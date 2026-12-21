//! The welcome and preferences views share the composer's glass, input and focus handling.
use crate::{
    composer::Look,
    gfx::{rect, Align, Painter},
    pill::*,
    theme::{text_font, Rgba},
    ui::{Act, Hit},
};
use windows::Win32::Graphics::DirectWrite::*;

pub fn draw(p: &Painter, l: &Look, ox: f32, oy: f32, hits: &mut Vec<Hit>) -> (f32, f32) {
    let s = p.s;
    let st = l.st;
    let th = l.th;
    let ink = th.text;
    let muted = ink.alpha(0.70);
    let r = |x: f32, y: f32, w: f32, h: f32| rect(ox + x * s, oy + y * s, w * s, h * s);
    let label = |t: &str, x, y, w, h, size, weight, c, align| {
        p.text(t, text_font(), size, weight, r(x, y, w, h), c, align);
    };
    let med = DWRITE_FONT_WEIGHT_MEDIUM;
    let bold = DWRITE_FONT_WEIGHT_SEMI_BOLD;
    let left = Align::Left;
    let center = Align::Center;
    let white = Rgba::hex(0xffffff, 1.);
    let mut hot = |a: Act, title: &str, x, y, w, h, rad: f32, enabled: bool| {
        let area = r(x, y, w, h);
        let down = l.pressed == Some(a);
        if enabled && (down || l.hover == Some(a)) {
            p.fill_round(area, rad * s, ink.alpha(if down { 0.14 } else { 0.065 }));
        }
        if l.focus == Some(a) {
            p.stroke_round(area, rad * s, th.signal, 1.6 * s);
        }
        hits.push(Hit {
            act: a,
            r: area,
            tip: title.into(),
            enabled,
        });
    };
    let page = st.panel;
    let t = st.transition;
    let dy = if st.changed.is_none() {6. * (1. - t)} else {0.};
    if st.setup {
        // Flick's voice bars, held in the same small capsule that appears during a call.
        let cy = 53. + dy;
        p.fill_round(
            r(197., cy - 21., 106., 42.),
            21. * s,
            if th.dark {
                ink.alpha(0.08)
            } else {
                Rgba::hex(0x15272c, 1.)
            },
        );
        for (i, height) in [5., 10., 18., 11., 26., 16., 8., 14., 5.]
            .iter()
            .enumerate()
        {
            let h = height * (0.4 + 0.6 * t);
            p.fill_round(
                r(220. + i as f32 * 7., cy - h / 2., 4., h),
                2. * s,
                Rgba::hex(0x75f7df, 1.),
            );
        }
        label(
            "Welcome to Flick",
            15.,
            88. + dy,
            470.,
            40.,
            27.,
            bold,
            ink,
            center,
        );
        label(
            "Type a request or talk while you work.",
            15.,
            130. + dy,
            470.,
            24.,
            15.,
            med,
            muted,
            center,
        );
        let connected = st.ready;
        let missing = l.missing;
        let detail = if connected {
            "Ready to try a question"
        } else if missing {
            "Install the Codex CLI, then return here"
        } else {
            "Finish signing in with your account"
        };
        for (i, (a, g, title, sub, value)) in [
            (
                Act::SetupAgent,
                '\u{E77B}',
                "Codex",
                detail,
                if connected {
                    "Try it"
                } else if missing {
                    "Get Codex"
                } else {
                    "Sign in"
                },
            ),
            (
                Act::SetupMic,
                G_MIC,
                "Microphone",
                "Allow desktop apps to use your mic",
                "Settings",
            ),
            (
                Act::SetupSpeech,
                '\u{E720}',
                "Online speech",
                "Calls send audio to Microsoft for transcription",
                "Settings",
            ),
        ]
        .into_iter()
        .enumerate()
        {
            let y = 172. + i as f32 * 60. + dy;
            hot(a, title, 19., y, 462., 58., 14., true);
            if i == 2 {
                for j in 0..5 {
                    let h = [6., 14., 22., 12., 6.][j];
                    p.fill_round(r(34. + j as f32 * 4., y + 29. - h / 2., 2.4, h), s, muted);
                }
            } else {
                p.glyph(
                    g,
                    18.,
                    r(26., y, 36., 58.),
                    if i == 0 && connected {
                        th.signal
                    } else {
                        muted
                    },
                );
            }
            label(title, 72., y + 6., 280., 24., 15., bold, ink, left);
            label(sub, 72., y + 29., 314., 20., 12.5, med, muted, left);
            label(value, 382., y, 79., 58., 13., bold, th.signal, Align::Right);
            if i < 2 {
                p.line(
                    ox + 72. * s,
                    oy + (y + 59.) * s,
                    ox + 461. * s,
                    oy + (y + 59.) * s,
                    ink.alpha(0.09),
                    s,
                );
            }
        }
        let note = if !st.hint.is_empty() && !st.hint.starts_with("Install") && !connected {
            st.hint.as_str()
        } else {
            l.shortcut
        };
        label(note, 20., 364., 460., 26., 12.5, med, muted, center);
        let title = if connected {
            "Start using Flick"
        } else {
            "Continue to Flick"
        };
        let d = if l.pressed == Some(Act::SetupDone) {
            2.
        } else {
            0.
        };
        p.fill_round(
            r(30. + d, 404. + d, 440. - 2. * d, 44. - 2. * d),
            22. * s,
            th.accent,
        );
        hot(Act::SetupDone, title, 30., 404., 440., 44., 22., true);
        label(title, 30., 404., 440., 44., 15., bold, white, center);
        return (500. * s, 474. * s);
    }
    label("Settings", 27., 19., 365., 36., 23., bold, ink, left);
    hot(Act::Back, "Back to Flick", 438., 20., 36., 36., 18., true);
    p.glyph(G_CLOSE, 14., r(438., 20., 36., 36.), ink);
    p.fill_round(r(24., 70., 452., 40.), 20. * s, ink.alpha(0.06));
    for (i, title) in ["General", "Voice", "Agent"].iter().enumerate() {
        let x = 27. + i as f32 * 149.;
        let selected = page == i as u8 + 1;
        if selected {
            p.fill_round(
                r(x, 73., 148., 34.),
                17. * s,
                if th.dark {
                    ink.alpha(0.13)
                } else {
                    white.alpha(0.92)
                },
            );
        }
        hot(Act::Page(i as u8 + 1), title, x, 73., 148., 34., 17., true);
        label(
            title,
            x,
            73.,
            148.,
            34.,
            14.,
            bold,
            if selected { ink } else { muted },
            center,
        );
    }
    let prefs = l.settings;
    let values = match page {
        2 => vec![
            (
                Act::Room,
                "Room",
                "Adjust how closely Flick listens",
                None,
                st.room.as_str(),
                true,
            ),
            (
                Act::Option(4),
                "Require “Flick”",
                "Ignore requests without the wake word",
                Some(st.only_named),
                "",
                true,
            ),
            (
                Act::Option(5),
                "Video mode",
                "Filter background voices more strictly",
                Some(st.video_mode),
                "",
                true,
            ),
            (
                Act::Option(6),
                "Unmute by voice",
                "Keep listening for “unmute” while muted",
                Some(st.voice_unmute),
                "",
                true,
            ),
            (
                Act::Option(l.voice_action),
                "Voice filter",
                "Optional speaker matching on this PC",
                None,
                l.voice_title,
                !st.call && !st.private && !l.training,
            ),
        ],
        3 => vec![
            (
                Act::Model,
                "Model",
                "Choose a provider and model",
                None,
                "Choose",
                !st.busy && !st.call,
            ),
            (
                Act::Effort,
                "Thinking",
                "Change the reasoning effort",
                None,
                crate::settings::LEVEL_NAMES[st.effort.min(4)],
                !st.busy && !st.call,
            ),
            (
                Act::Option(201),
                "Fast mode",
                "Uses more of your allowance",
                Some(st.fast),
                "",
                !st.busy && !st.call && !st.model.starts_with("claude-"),
            ),
            (
                Act::Option(400),
                "Allow access to all apps",
                "Action approvals still apply",
                Some(prefs.auto_access),
                "",
                !st.busy,
            ),
            (
                Act::Option(401),
                "Forget approvals",
                "Ask again before using apps and sending",
                None,
                if prefs.approved.is_empty() {
                    "None saved"
                } else {
                    "Forget"
                },
                !prefs.approved.is_empty() && !st.busy,
            ),
        ],
        _ => vec![
            (
                Act::Option(405),
                "Start at sign-in",
                "Keep Flick in the notification area",
                Some(prefs.start_with_windows),
                "",
                true,
            ),
            (
                Act::Option(402),
                "Move aside while working",
                "Collapse the composer into the pill",
                Some(st.tuck),
                "",
                true,
            ),
            (
                Act::Option(403),
                "Private session",
                "Skip history, saved notes and approvals",
                Some(st.private),
                "",
                !st.busy,
            ),
            (
                Act::Option(404),
                "Use Nook",
                "Move the pill to Nook when connected",
                Some(prefs.nook_allowed),
                "",
                true,
            ),
            (
                Act::Option(904),
                "Set up Flick",
                "Shortcuts, account and microphone",
                None,
                "Open",
                !st.busy,
            ),
        ],
    };
    for (i, (a, title, sub, on, value, enabled)) in values.into_iter().enumerate() {
        let y = 124. + i as f32 * 62. + dy;
        hot(a, title, 17., y, 466., 61., 14., enabled);
        let alpha = if enabled { 1. } else { 0.46 };
        label(
            title,
            31.,
            y + 7.,
            308.,
            24.,
            15.,
            bold,
            ink.alpha(alpha),
            left,
        );
        label(
            sub,
            31.,
            y + 31.,
            345.,
            21.,
            12.5,
            med,
            muted.alpha(alpha),
            left,
        );
        if let Some(on) = on {
            let f = if st.changed == Some(a) {
                if on {
                    t
                } else {
                    1. - t
                }
            } else if on {
                1.
            } else {
                0.
            };
            p.fill_round(
                r(425., y + 19., 42., 24.),
                12. * s,
                ink.alpha(0.21).mix(th.accent, f).alpha(alpha),
            );
            p.fill_circle(
                ox + (437. + f * 18.) * s,
                oy + (y + 31.) * s,
                if l.pressed == Some(a) {
                    8. * s
                } else {
                    9.5 * s
                },
                white.alpha(alpha),
            );
        } else {
            label(
                value,
                368.,
                y,
                99.,
                62.,
                13.,
                bold,
                th.signal.alpha(alpha),
                Align::Right,
            );
        }
        if i < 4 {
            p.line(
                ox + 31. * s,
                oy + (y + 62.) * s,
                ox + 467. * s,
                oy + (y + 62.) * s,
                ink.alpha(0.085),
                s,
            );
        }
    }
    label(l.shortcut, 15., 437., 470., 25., 12., med, muted, center);
    (500. * s, 474. * s)
}
