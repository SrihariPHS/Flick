//! The Settings box: welcome, preferences and memory. Everything else happens in the pill.
use crate::{
    gfx::{rect, Align, Painter},
    pill::{G_CLOSE, G_MIC},
    state::State,
    theme::{text_font, Rgba, Theme},
    ui::{Act, Hit},
};
use windows::Win32::Graphics::DirectWrite::*;

pub const RADIUS: f32 = 27.0;

pub struct Look<'a> {
    pub st: &'a State,
    pub settings: &'a crate::settings::Settings,
    pub missing: bool,
    pub connecting: bool,
    pub training: bool,
    pub voice_title: &'a str,
    pub voice_action: u32,
    pub shortcut: &'a str,
    pub th: &'a Theme,
    pub hover: Option<Act>,
    pub pressed: Option<Act>,
    pub focus: Option<Act>,
}

pub fn draw(p: &Painter, l: &Look, ox: f32, oy: f32, hits: &mut Vec<Hit>) -> (f32, f32) {
    let s = p.s;
    let st = l.st;
    let th = l.th;
    let ink = th.text;
    let muted = if th.dark { ink.alpha(0.70) } else { th.secondary };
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
            tip: if matches!(a, Act::Back | Act::ForgetNote(_)) {
                title.into()
            } else {
                String::new()
            },
            enabled,
        });
    };
    let page = st.panel;
    let t = st.transition;
    let dy = if st.changed.is_none() {
        6. * (1. - t)
    } else {
        0.
    };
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
        let claude = st.model.starts_with("claude-");
        let detail = if l.connecting {
            if missing {
                "Installing with Windows Package Manager…"
            } else {
                "Finish signing in through your browser"
            }
        } else if claude && !connected {
            "Claude unavailable. Switch to Codex."
        } else if connected {
            "Ready to try a question"
        } else if missing {
            "Install with Windows Package Manager"
        } else {
            "Finish signing in with your account"
        };
        for (i, (a, g, title, sub, value)) in [
            (
                Act::SetupAgent,
                '\u{E77B}',
                if claude { "Claude" } else { "Codex" },
                detail,
                if l.connecting {
                    "Working…"
                } else if claude && !connected {
                    "Switch"
                } else if connected {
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
                if l.settings.offline {
                    "Local speech"
                } else {
                    "Online speech"
                },
                if l.settings.offline {
                    "Use a speech language installed on this PC"
                } else {
                    "Calls send audio to Microsoft for transcription"
                },
                "Change",
            ),
        ]
        .into_iter()
        .enumerate()
        {
            let y = 172. + i as f32 * 60. + dy;
            hot(a, title, 19., y, 462., 58., 14., i != 0 || !l.connecting);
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
        let note = if !l.connecting
            && !st.hint.is_empty()
            && !st.hint.starts_with("Install")
            && !connected
        {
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
    hot(Act::Back, "Close settings", 438., 20., 36., 36., 18., true);
    p.glyph(G_CLOSE, 14., r(438., 20., 36., 36.), ink);
    p.fill_round(r(24., 70., 452., 40.), 20. * s, ink.alpha(0.06));
    let index = (page - 1) as f32;
    let old = if (1..=4).contains(&st.old_page) && st.changed.is_none() {
        (st.old_page - 1) as f32
    } else {
        index
    };
    // A single sliding indicator, as in EasyUI Animated Tabs. Stretch in transit.
    let stretch = 7. * (index - old).abs() * (4. * t * (1. - t));
    p.fill_round(
        r(27. + 111.5 * (old + (index - old) * t) - stretch, 73., 111.5 + 2. * stretch, 34.),
        17. * s,
        if th.dark {
            ink.alpha(0.13)
        } else {
            white.alpha(0.92)
        },
    );
    for (i, title) in ["General", "Voice", "Agent", "Memory"].iter().enumerate() {
        let x = 27. + i as f32 * 111.5;
        let selected = page == i as u8 + 1;
        hot(Act::Page(i as u8 + 1), title, x, 73., 111.5, 34., 17., true);
        label(
            title,
            x,
            73.,
            111.5,
            34.,
            14.,
            bold,
            if selected { ink } else { muted },
            center,
        );
    }
    if page == 4 {
        label(
            "Notes go with your requests, except in private sessions.",
            31.,
            117. + dy,
            440.,
            20.,
            12.5,
            med,
            muted,
            left,
        );
        let notes = l.settings.library();
        if notes.is_empty() {
            p.glyph('\u{E8F1}', 32., r(214., 180., 72., 52.), th.signal);
            label(
                "What should Flick remember?",
                20.,
                239.,
                460.,
                31.,
                18.,
                bold,
                ink,
                center,
            );
            label(
                "Try “Remember that I prefer short replies.”",
                20.,
                273.,
                460.,
                25.,
                14.,
                med,
                muted,
                center,
            );
        }
        for (row, (i, note)) in notes
            .iter()
            .enumerate()
            .skip(st.library_page * 5)
            .take(5)
            .enumerate()
        {
            let y = 141. + row as f32 * 51. + dy;
            hot(Act::ViewNote(i), "Read note", 19., y, 408., 49., 13., true);
            if let Some(layout) = p.layout(note, text_font(), 14., med, 382. * s, 2, false) {
                let h = Painter::text_size(&layout).1;
                p.draw_layout(&layout, ox + 31. * s, oy + (y + 24.5) * s - h / 2., ink);
            }
            hot(
                Act::ForgetNote(i),
                "Forget note",
                431.,
                y + 5.5,
                38.,
                38.,
                19.,
                true,
            );
            p.glyph('\u{E74D}', 14., r(431., y + 5.5, 38., 38.), muted);
        }
        if notes.len() > 5 {
            for (a, x, title, enabled) in [
                (Act::Page(10), 23., "Previous", st.library_page > 0),
                (
                    Act::Page(11),
                    113.,
                    "Next",
                    (st.library_page + 1) * 5 < notes.len(),
                ),
            ] {
                hot(a, title, x, 404., 84., 41., 20., enabled);
                label(
                    title,
                    x,
                    404.,
                    84.,
                    41.,
                    14.,
                    med,
                    ink.alpha(if enabled { 1. } else { 0.38 }),
                    center,
                );
            }
        }
        let add = st.draft.is_empty() && l.settings.routines.len() < 20;
        hot(Act::NewRoutine, "Shortcut", 200., 404., 88., 41., 20., add);
        label(
            "Shortcut",
            200.,
            404.,
            88.,
            41.,
            14.,
            med,
            if add { th.signal } else { muted },
            center,
        );
        let can = st.draft.is_empty() && l.settings.memories.len() < 20;
        let title = if !st.draft.is_empty() {
            "Finish your draft first"
        } else if !can {
            "Library full"
        } else {
            "Add a note"
        };
        p.fill_round(
            r(288., 404., 181., 41.),
            20.5 * s,
            th.accent.alpha(if can { 1. } else { 0.45 }),
        );
        hot(Act::NewNote, title, 288., 404., 181., 41., 20., can);
        label(title, 288., 404., 181., 41., 14., bold, white, center);
        return (500. * s, 474. * s);
    }
    let model = if st.model.is_empty() {
        "Codex".into()
    } else {
        crate::settings::short_name(&st.model)
    };
    let prefs = l.settings;
    let values = match page {
        2 => vec![
            (
                Act::Option(406),
                "Local dictation",
                if prefs.offline {
                    "Use Windows speech on this PC"
                } else {
                    "Call audio goes to Microsoft"
                },
                Some(prefs.offline),
                "",
                !st.call,
            ),
            (
                Act::Room,
                "Room",
                "Adjust how closely Flick listens",
                None,
                match st.room.as_str() {
                    "quiet" => "Quiet",
                    "noisy" => "Noisy",
                    _ => "Normal",
                },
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
                model.as_str(),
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
                Act::Option(912),
                "Pill position",
                "Drag the pill anywhere, or put it back",
                None,
                "Reset",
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
    let pitch = if page == 2 { 52. } else { 62. };
    for (i, (a, title, sub, on, value, enabled)) in values.into_iter().enumerate() {
        let y = 124. + i as f32 * pitch + dy;
        hot(a, title, 17., y, 466., pitch - 1., 14., enabled);
        let alpha = if enabled { 1. } else { 0.46 };
        label(
            title,
            31.,
            y + (pitch - 62.) / 2. + 7.,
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
            y + (pitch - 62.) / 2. + 31.,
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
                r(425., y + pitch / 2. - 12., 42., 24.),
                12. * s,
                ink.alpha(0.21).mix(th.accent, f).alpha(alpha),
            );
            let extra = if l.pressed == Some(a) { 4. } else { 3. * (4. * f * (1. - f)) };
            p.fill_round(
                r(427.5 + f * (18. - extra), y + pitch / 2. - 9.5, 19. + extra, 19.),
                9.5 * s,
                white.alpha(alpha),
            );
        } else {
            label(
                value,
                368.,
                y,
                99.,
                pitch,
                13.,
                bold,
                th.signal.alpha(alpha),
                Align::Right,
            );
        }
        if i < if page == 2 { 5 } else { 4 } {
            p.line(
                ox + 31. * s,
                oy + (y + pitch) * s,
                ox + 467. * s,
                oy + (y + pitch) * s,
                ink.alpha(0.085),
                s,
            );
        }
    }
    let foot = if st.hint.is_empty() { l.shortcut } else { &st.hint };
    label(foot, 15., 437., 470., 25., 12., med, if st.hint.is_empty() { muted } else { th.signal }, center);
    (500. * s, 474. * s)
}
