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
    let muted = th.secondary;
    let r = |x: f32, y: f32, w: f32, h: f32| rect(ox + x * s, oy + y * s, w * s, h * s);
    let label = |t: &str, x, y, w, h, size, weight, c, align| {
        p.text(t, text_font(), size, weight, r(x, y, w, h), c, align);
    };
    let med = DWRITE_FONT_WEIGHT_MEDIUM;
    let bold = DWRITE_FONT_WEIGHT_SEMI_BOLD;
    let left = Align::Left;
    let center = Align::Center;
    let white = th.on_accent;
    let inset = |x, y, w, h, rad: f32| {
        let area = r(x, y, w, h);
        p.fill_round(area, rad * s, th.field);
        p.stroke_round(area, rad * s, th.stroke.alpha(0.52), s * 0.85);
    };
    let mut hot = |a: Act, title: &str, x, y, w, h, rad: f32, enabled: bool| {
        let area = r(x, y, w, h);
        let down = l.pressed == Some(a);
        if enabled && (down || l.hover == Some(a)) {
            p.fill_round(
                area,
                rad * s,
                th.accent.alpha(if down { 0.18 } else { 0.09 }),
            );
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
            "Talk or type. Keep working.",
            15.,
            130. + dy,
            470.,
            24.,
            15.,
            med,
            muted,
            center,
        );
        inset(20., 170. + dy, 460., 181., 20.);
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
            "Ready"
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
                "Allow microphone access",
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
                    "Microsoft transcribes your calls"
                },
                "Change",
            ),
        ]
        .into_iter()
        .enumerate()
        {
            let y = 172. + i as f32 * 60. + dy;
            p.fill_round(r(378., y + 13., 86., 32.), 16. * s, th.accent.alpha(0.115));
            hot(a, title, 21., y, 458., 58., 19., i != 0 || !l.connecting);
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
            label(sub, 72., y + 29., 300., 20., 12.5, med, muted, left);
            label(value, 378., y, 86., 58., 13., bold, th.signal, center);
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
            "Open Flick"
        } else {
            "Set up later"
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
    if page == 4 {
        label("Memory", 27., 19., 360., 36., 23., bold, ink, left);
        inset(438., 20., 36., 36., 18.);
        hot(Act::Back, "Back to Flick", 438., 20., 36., 36., 18., true);
        p.glyph(G_CLOSE, 14., r(438., 20., 36., 36.), ink);
        label(
            "Notes go with requests unless you’re in private mode.",
            27.,
            59.,
            448.,
            23.,
            13.,
            med,
            muted,
            left,
        );
        let notes = l.settings.library();
        inset(19., 92., 462., 292., 20.);
        if notes.is_empty() {
            p.glyph('\u{E8F1}', 32., r(214., 160., 72., 52.), th.signal);
            label(
                "What should Flick remember?",
                20.,
                219.,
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
                253.,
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
            let y = 94. + row as f32 * 58. + dy;
            hot(Act::ViewNote(i), "Read note", 19., y, 408., 54., 13., true);
            if let Some(layout) = p.layout(note, text_font(), 14., med, 382. * s, 2, false) {
                let h = Painter::text_size(&layout).1;
                p.draw_layout(&layout, ox + 31. * s, oy + (y + 27.) * s - h / 2., ink);
            }
            hot(
                Act::ForgetNote(i),
                "Forget note",
                431.,
                y + 8.,
                38.,
                38.,
                19.,
                true,
            );
            p.glyph('\u{E74D}', 14., r(431., y + 8., 38., 38.), muted);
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
        inset(196., 404., 88., 41., 20.);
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
    // The same waveform used by the listening pill.
    for (i, h) in [9., 18., 26., 15., 7.].into_iter().enumerate() {
        p.fill_round(
            r(27. + i as f32 * 5., 38. - h / 2., 3., h),
            1.5 * s,
            th.signal,
        );
    }
    label("Settings", 62., 19., 345., 36., 23., bold, ink, left);
    inset(438., 20., 36., 36., 18.);
    hot(Act::Back, "Back to Flick", 438., 20., 36., 36., 18., true);
    p.glyph(G_CLOSE, 14., r(438., 20., 36., 36.), ink);
    inset(24., 70., 452., 40., 20.);
    let index = (page - 1) as f32;
    let old = if (1..=3).contains(&st.old_page) && st.changed.is_none() {
        (st.old_page - 1) as f32
    } else {
        index
    };
    p.fill_round(
        r(27. + 149. * (old + (index - old) * t), 73., 148., 34.),
        17. * s,
        th.accent,
    );
    for (i, title) in ["General", "Voice", "Agent"].iter().enumerate() {
        let x = 27. + i as f32 * 149.;
        let selected = i == (old+(index-old)*t).round() as usize;
        hot(Act::Page(i as u8 + 1), title, x, 73., 148., 34., 17., true);
        label(
            title,
            x,
            73.,
            148.,
            34.,
            14.,
            bold,
            if selected { th.on_accent } else { ink },
            center,
        );
    }
    let model = if st.model.is_empty() {
        "Codex".into()
    } else {
        crate::settings::short_name(&st.model)
    };
    let prefs = l.settings;
    // Group related controls on a single material, without repeating the label as a subtitle.
    let values = match page {
        2 => vec![
            (
                Act::Option(406),
                G_MIC,
                "Local dictation",
                Some(prefs.offline),
                "",
                !st.call,
            ),
            (
                Act::Room,
                '\u{E994}',
                "Room noise",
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
                '\u{E8BD}',
                "Listen only after “Flick”",
                Some(st.only_named),
                "",
                true,
            ),
            (
                Act::Option(5),
                '\u{E714}',
                "Filter video audio",
                Some(st.video_mode),
                "",
                true,
            ),
            (
                Act::Option(6),
                '\u{E74F}',
                "Listen for “unmute” while muted",
                Some(st.voice_unmute),
                "",
                true,
            ),
            (
                Act::Option(l.voice_action),
                '\u{E77B}',
                "My voice",
                None,
                l.voice_title,
                !st.call && !st.private && !l.training,
            ),
        ],
        3 => vec![
            (
                Act::Model,
                '\u{E950}',
                "Model",
                None,
                model.as_str(),
                !st.busy && !st.call,
            ),
            (
                Act::Effort,
                G_SLIDERS,
                "Reasoning",
                None,
                crate::settings::LEVEL_NAMES[st.effort.min(4)],
                !st.busy && !st.call,
            ),
            (
                Act::Option(201),
                '\u{E945}',
                "Fast mode",
                Some(st.fast),
                "",
                !st.busy && !st.call && !st.model.starts_with("claude-"),
            ),
            (
                Act::Option(400),
                '\u{E8A9}',
                "Allow access to all apps",
                Some(prefs.auto_access),
                "",
                !st.busy,
            ),
            (
                Act::Option(401),
                '\u{E72E}',
                "Saved approvals",
                None,
                if prefs.approved.is_empty() {
                    "None"
                } else {
                    "Forget all"
                },
                !prefs.approved.is_empty() && !st.busy,
            ),
        ],
        _ => vec![
            (
                Act::Option(405),
                '\u{E7E8}',
                "Open Flick at sign-in",
                Some(prefs.start_with_windows),
                "",
                true,
            ),
            (
                Act::Option(402),
                '\u{E73F}',
                "Collapse to the pill while working",
                Some(st.tuck),
                "",
                true,
            ),
            (
                Act::Option(403),
                '\u{E72E}',
                "Private session",
                Some(st.private),
                "",
                !st.busy,
            ),
            (
                Act::Option(404),
                '\u{E8C8}',
                "Show the pill in Nook",
                Some(prefs.nook_allowed),
                "",
                true,
            ),
            (
                Act::Option(904),
                '\u{E713}',
                "Set up Flick",
                None,
                "Open",
                !st.busy,
            ),
        ],
    };
    let pitch = if page == 2 { 50. } else { 60. };
    let group = if page == 2 { 3 } else { 2 };
    let split = group as f32 * pitch;
    inset(24., 124. + dy, 452., split, 19.);
    inset(24., 136. + dy + split, 452., 300. - split, 19.);
    let count = values.len();
    for (i, (a, g, title, on, value, enabled)) in values.into_iter().enumerate() {
        let y = 124. + i as f32 * pitch + dy + if i >= group { 12. } else { 0. };
        let cy = y + pitch / 2.;
        hot(a, title, 26., y + 1., 448., pitch - 2., 17., enabled);
        let color = if enabled { ink } else { muted };
        p.glyph(
            g,
            16.,
            r(38., cy - 15., 30., 30.),
            if enabled { th.signal } else { muted },
        );
        label(
            title,
            79.,
            y,
            if on.is_some() { 323. } else { 192. },
            pitch,
            15.,
            med,
            color,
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
            let track = if th.high_contrast {
                th.secondary
            } else if th.dark {
                Rgba::hex(0x577173, 1.)
            } else {
                Rgba::hex(0x748F90, 1.)
            };
            p.fill_round(
                r(414., cy - 12., 42., 24.),
                12. * s,
                track.mix(th.accent, f),
            );
            p.fill_circle(
                ox + (426. + 18. * f) * s,
                oy + cy * s,
                if l.pressed == Some(a) { 8. } else { 9.5 } * s,
                Rgba::hex(0xffffff, 1.).mix(th.on_accent, f),
            );
        } else {
            let width = (p.measure(value, text_font(), 13., bold) / s + 30.).clamp(70., 178.);
            if enabled {
                p.fill_round(
                    r(456. - width, cy - 16., width, 32.),
                    16. * s,
                    th.signal.alpha(0.115),
                );
            }
            label(
                value,
                456. - width,
                y,
                width,
                pitch,
                13.,
                bold,
                if enabled { th.signal } else { muted },
                center,
            );
        }
        if i + 1 != group && i + 1 < count {
            p.line(
                ox + 79. * s,
                oy + (y + pitch) * s,
                ox + 455. * s,
                oy + (y + pitch) * s,
                th.stroke.alpha(0.58),
                s,
            );
        }
    }
    let foot = match page {
        2 if prefs.offline => "Windows transcribes speech on this PC.",
        2 => "Microsoft transcribes speech online.",
        3 if st.fast => "Fast mode uses more of your allowance.",
        3 => "Consequential actions still need approval.",
        _ if st.private => "Private sessions skip history, notes and saved approvals.",
        _ => l.shortcut,
    };
    label(foot, 15., 439., 470., 28., 12., med, muted, center);
    (500. * s, 474. * s)
}
