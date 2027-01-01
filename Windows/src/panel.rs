//! The Settings box: preferences and memory. Everything else happens in the pill.
use crate::{
    gfx::{rect, Align, Painter},
    pill::G_CLOSE,
    state::State,
    theme::{text_font, Rgba, Theme},
    ui::{Act, Hit},
};
use windows::Win32::Graphics::DirectWrite::*;

pub const RADIUS: f32 = 27.0;
pub const HEIGHT: f32 = 526.;
pub const HEADER: f32 = 114.;

// Keep the chosen text scale. Only very narrow screens and the fixed setup card need a smaller size.
pub fn fit(dpi: f32, width: i32, height: i32, setup: bool) -> f32 {
    let scale = if std::env::var_os("FLICK_TEST_HITS").is_some() {
        std::env::var("FLICK_TEST_PANEL_DPI").ok().and_then(|x| x.parse::<u32>().ok())
            .map_or(dpi, |x| x.clamp(96, 192) as f32 / 96.)
    } else { dpi };
    scale.min(width.max(1) as f32 / 564.).min(height.max(1) as f32 / if setup { HEIGHT + 64. } else { 304. })
}

pub struct Look<'a> {
    pub height: f32,
    pub scroll: f32,
    pub st: &'a State,
    pub settings: &'a crate::settings::Settings,
    pub ais: &'a [crate::providers::Found],
    pub nook_available: bool,
    pub training: bool,
    pub can_restart: bool,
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
    let size = (500. * s, l.height * s);
    if p.dc.is_none() { return size; }
    let th = l.th;
    let ink = th.text;
    let muted = if th.dark && !th.high_contrast { ink.alpha(0.75) } else { th.secondary };
    let r = |x: f32, y: f32, w: f32, h: f32| {
        let top = if y >= HEADER { y - l.scroll } else { y };
        rect(ox + x * s, oy + top * s, w * s, h * s)
    };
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
            p.stroke_round(area, rad * s, ink, 2. * s);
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
    let dy = if st.changed.is_none() {
        6. * (1. - t)
    } else {
        0.
    };
    label("Settings", 27., 19., 365., 36., 23., bold, ink, left);
    if crate::install::update_ready() {
        hot(Act::Option(418), "Restart to update", 257., 20., 174., 36., 16., l.can_restart);
        let title = if l.can_restart { "Restart to update" } else { "Update after this task" };
        label(title, 257., 20., 174., 36., 13., bold, if th.high_contrast { ink } else { th.signal }, center);
    }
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
        if th.high_contrast { th.accent } else if th.dark {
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
            if selected && th.high_contrast { th.on_accent } else if selected { ink } else { muted },
            center,
        );
    }
    // The tabs stay put while the list scrolls. The same offset applies to each hit.
    let clip = rect(ox, oy + HEADER * s, size.0, (l.height - HEADER - 4.) * s);
    let dc = p.dc.unwrap();
    unsafe { dc.PushAxisAlignedClip(&clip, windows::Win32::Graphics::Direct2D::D2D1_ANTIALIAS_MODE_ALIASED); }
    let oy = oy - l.scroll * s;
    let finish = || {
        unsafe { dc.PopAxisAlignedClip(); }
        if l.height < HEIGHT {
            let room = l.height - HEADER - 16.;
            let thumb = room * room / (HEIGHT - HEADER - 16.);
            let offset = (room - thumb) * l.scroll / (HEIGHT - l.height);
            p.fill_round(rect(ox + 489.*s, clip.top + (offset+4.)*s, 3.*s, thumb*s), 1.5*s, muted.alpha(0.44));
        }
        size
    };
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
        let learn = if l.settings.learn_words { "Learn corrections  ·  On" } else { "Learn corrections  ·  Off" };
        hot(Act::Option(421), learn, 19., 406., 215., 38., 18., true);
        label(learn, 31., 406., 203., 38., 14., med, ink, left);
        let saved = !l.settings.learned_words.is_empty();
        let forget = "Forget learned words";
        hot(Act::Option(422), forget, 271., 406., 198., 38., 18., saved);
        label(forget, 271., 406., 198., 38., 14., med, if saved { th.signal } else { muted.alpha(0.6) }, center);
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
            let y = 141. + row as f32 * 52. + dy;
            hot(Act::ViewNote(i), note, 19., y, 408., 49., 13., true);
            label(&note.replace(['\r', '\n'], " "), 31., y, 382., 49., 14., med, ink, left);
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
                hot(a, title, x, 454., 84., 41., 20., enabled);
                label(
                    title,
                    x,
                    454.,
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
        hot(Act::NewRoutine, "Shortcut", 200., 454., 88., 41., 20., add);
        label(
            "Shortcut",
            200.,
            454.,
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
            r(288., 454., 181., 41.),
            20.5 * s,
            th.accent.alpha(if can { 1. } else { 0.45 }),
        );
        hot(Act::NewNote, title, 288., 454., 181., 41., 20., can);
        label(title, 288., 454., 181., 41., 14., bold, th.on_accent, center);
        return finish();
    }
    let prefs = l.settings;
    let model = crate::settings::model_label_from(&st.provider, &st.model, &st.server_url, l.ais);
    let mut values = match page {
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
                Act::Option(407),
                "Sharper dictation",
                if !crate::cohere::supported() {
                    "Needs a newer x64 processor"
                } else if crate::cohere::fetching() {
                    "Downloading"
                } else if crate::cohere::downloaded() {
                    "Read each phrase again on this PC"
                } else {
                    "Read again on this PC, 500 MB once"
                },
                Some(prefs.sharp),
                "",
                crate::cohere::supported(),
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
                Act::Option(7),
                "Show what I say",
                "Show live words above the mic",
                Some(prefs.show_words),
                "",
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
                "Provider and model",
                model.as_str(),
                None,
                "",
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
                Some(st.fast && st.who() == "codex"),
                "",
                !st.busy && !st.call && st.who() == "codex",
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
                "Keep Flick ready when Windows starts",
                Some(prefs.start_with_windows),
                "",
                true,
            ),
            (
                Act::Option(408),
                "Pin to taskbar",
                "Windows asks you to confirm",
                None,
                "Pin",
                true,
            ),
            (
                Act::Option(912),
                "Pill position",
                "Choose where Flick opens",
                None,
                if prefs.pill_top { "Top" } else { "Bottom" },
                true,
            ),
            (
                Act::Option(416),
                "Stop with two presses of Esc",
                "Works even while you’re in another app",
                Some(prefs.esc_stops),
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
                Act::Option(417),
                "Automatic updates",
                "Download now and install on next launch",
                Some(prefs.automatic_updates),
                "",
                true,
            ),
            (
                Act::Option(904),
                "Set up Flick",
                "Choose an AI or try a first request",
                None,
                "Open",
                !st.busy,
            ),
        ],
    };
    if !l.nook_available {
        values.retain(|(a, _, _, _, _, _)| *a != Act::Option(404));
    }
    let rows = values.len();
    let pitch = (360. / rows as f32).min(68.);
    let compact = pitch < 50.;
    for (i, (a, title, sub, on, value, enabled)) in values.into_iter().enumerate() {
        let y = 119. + i as f32 * pitch + dy;
        let name = if let Some(on) = on { format!("{title}, {}", if on { "on" } else { "off" }) }
            else if a == Act::Model { format!("{title}, {sub}") }
            else if !value.is_empty() { format!("{title}, {value}") } else { title.to_owned() };
        hot(a, &name, 17., y, 466., pitch - 1., 14., enabled);
        let alpha = if enabled { 1. } else { 0.46 };
        let title_y = y + pitch / 2. - if compact { 19. } else { 23. };
        let sub_y = y + pitch / 2.;
        label(
            title,
            31.,
            title_y,
            308.,
            if compact { 20. } else { 24. },
            if compact { 14. } else { 15. },
            bold,
            ink.alpha(alpha),
            left,
        );
        label(
            sub,
            31.,
            sub_y,
            if a == Act::Model { 398. } else if on.is_some() { 380. } else { 330. },
            if compact { 18. } else { 21. },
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
            if th.high_contrast {
                p.stroke_round(r(425., y + pitch / 2. - 12., 42., 24.), 12. * s, ink, s);
            }
            let extra = if l.pressed == Some(a) { 4. } else { 3. * (4. * f * (1. - f)) };
            p.fill_round(
                r(427.5 + f * (18. - extra), y + pitch / 2. - 9.5, 19. + extra, 19.),
                9.5 * s,
                if th.high_contrast && !on { ink } else { th.on_accent.alpha(alpha) },
            );
        } else if a == Act::Model {
            p.glyph('\u{E70D}', 12., r(450., y, 24., pitch), if th.high_contrast { ink.alpha(alpha) } else { muted.alpha(alpha) });
        } else {
            label(
                value,
                368.,
                y,
                99.,
                pitch,
                13.,
                bold,
                if th.high_contrast { ink.alpha(alpha) } else { th.signal.alpha(alpha) },
                Align::Right,
            );
        }
        if i + 1 < rows {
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
    if let Some(layout) = p.layout(foot, text_font(), 12.5, med, 452. * s, 2, false) {
        unsafe {
            let _ = layout.SetMaxHeight(36. * s);
            let _ = layout.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
            let _ = layout.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
        }
        p.draw_layout(&layout, ox + 24. * s, oy + 484. * s, if st.hint.is_empty() || th.high_contrast { muted } else { th.signal });
    }
    finish()
}
