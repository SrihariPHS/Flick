//! Getting from a new PC to a first request: fetch what Flick needs, sign in, try something. Each step starts itself
//! where it can, and the person never has to know what any of it is called.

use super::*;
use crate::helper::{self, Fetch};
use crate::mic;
use crate::setup::{Stage, LOOP};

#[derive(Default)]
pub struct FirstRun {
    fetch: Option<Fetch>,
    pub signed_out: bool,
    /// Asked for the sign-in page, and what it was.
    asked: bool,
    page: Option<String>,
    note: String,
    /// When the assistant was last started.
    pub opened: f64,
    demo: f64,
    /// Drawing one more frame of the demonstration, with nothing else changed.
    pub frame: bool,
    pub claude: bool,
    pub guide: Guide,
}

/// Turning the microphone on in Windows' own Settings, with a bar beside it.
#[derive(Default)]
pub struct Guide {
    /// Pressing Talk brought it here, so a call starts once it is on.
    call: bool,
    /// The switch that was off when this was last looked at, and when that was.
    off: Option<mic::Off>,
    looked: f64,
    /// Asked for Settings. It closes again afterwards if it wasn't open before.
    asked: f64,
    ours: bool,
    pane: Option<HWND>,
    /// Where the bar sets off from, where it is going, and since when.
    from: (i32, i32),
    to: (i32, i32),
    since: f64,
    /// It has got in front of Settings, so it can be seen and pressed.
    pub seen: bool,
}

impl App {
    pub(super) fn stage(&self) -> Stage {
        let f = &self.first_run;
        if self.st.ready {
            return match self.first_run.guide.off.filter(|_| f.guide.call || !self.settings.typing_only) {
                Some(off) if f.guide.pane.is_some() => Stage::Switch(off),
                Some(off) => Stage::Microphone(off),
                None => Stage::Ready,
            };
        }
        if self.st.model.starts_with("claude-") {
            return if self.agent.is_some() { Stage::Opening }
                else if f.claude { Stage::Trouble("Claude Code couldn’t start. Check that you’re signed in, then try again.".into()) }
                else { Stage::Trouble("Flick can’t find Claude Code on this PC. Install it, then try again.".into()) };
        }
        match &f.fetch {
            Some(Fetch::Getting(p, left)) => return Stage::Getting(*p, left.clone()),
            Some(Fetch::Failed(why)) => return Stage::Trouble(why.clone()),
            _ => {}
        }
        if f.signed_out {
            return if f.page.is_some() { Stage::Waiting } else if f.asked { Stage::Opening } else { Stage::SignIn(f.note.clone()) };
        }
        if self.agent.is_some() { Stage::Opening } else { Stage::Trouble("Something stopped Flick from starting. Trying again usually fixes it.".into()) }
    }

    /// The stage on screen has changed, so the next one comes in.
    fn staged(&mut self) {
        if self.st.setup && self.prefs_shown {
            self.animate_panel(None);
        }
        self.refresh();
    }

    fn get_helper(&mut self) {
        if matches!(self.first_run.fetch, Some(Fetch::Getting(..))) {
            return;
        }
        self.first_run.fetch = Some(Fetch::Getting(0.0, "You only do this once.".into()));
        self.first_run.signed_out = false;
        log("fetching the helper");
        helper::fetch();
        self.staged();
    }
    /// Starts by itself the first time. After that it waits for “Try again”.
    pub(super) fn first_get(&mut self) {
        if self.first_run.fetch.is_none() {
            self.get_helper();
        }
    }

    pub(super) fn helper_event(&mut self, f: Fetch) {
        let step = matches!(f, Fetch::Getting(..));
        let done = f == Fetch::Done;
        self.first_run.fetch = Some(f);
        if step {
            return;
        }
        if done {
            self.first_run.fetch = None;
            self.drop_agent();
            self.connect();
        }
        self.staged();
    }

    fn drop_agent(&mut self) {
        if let Some(mut a) = self.agent.take() {
            let _ = a.tx.send(agent::Input::Ui(Command::Quit));
            if let Some(p) = a._process.as_mut() {
                let _ = p.kill();
            }
        }
        self.st.ready = false;
    }

    /// The assistant stopped, or never started.
    pub(super) fn lost(&mut self, why: String) {
        let worked = self.st.ready || self.first_run.signed_out;
        self.agent = None;
        self.st.ready = false;
        self.st.carry_on = false;
        log(&format!("assistant gone: {why}"));
        if !worked && crate::codex::again() {
            return self.connect();
        }
        if worked {
            self.st.hint = why;
        } else if !self.st.model.starts_with("claude-") && !helper::exe().is_file() {
            // The Codex that was on this PC doesn't work here. Flick's own copy does.
            self.first_get();
        }
    }

    pub(super) fn signed_out(&mut self) {
        let f = &mut self.first_run;
        f.signed_out = true;
        f.asked = false;
        f.page = None;
        log("not signed in");
        if self.visiting {
            self.called = true;
            return;
        }
        self.st.setup = true;
        if self.nook_attached {
            return;
        }
        self.show_prefs();
    }

    pub(super) fn sign_in_page(&mut self, url: String) {
        log("opening the sign-in page");
        if std::env::var_os("FLICK_FAKE_AGENT").is_none() {
            util::shell_open(&url);
        }
        self.first_run.page = Some(url);
        self.first_run.note.clear();
        self.staged();
    }

    pub(super) fn sign_in_failed(&mut self, why: &str) {
        log(&format!("sign-in didn't finish: {why}"));
        let waiting = self.first_run.page.is_some();
        self.first_run.asked = false;
        self.first_run.page = None;
        self.first_run.note = "That didn’t finish. Press the button to try again.".into();
        if !waiting && !helper::exe().is_file() && std::env::var_os("FLICK_FAKE_AGENT").is_none() {
            // A Codex from before there was a page to open.
            self.get_helper();
        }
        self.staged();
    }

    pub(super) fn signed_in(&mut self) {
        if std::env::var_os("FLICK_FAKE_AGENT").is_none() { crate::helper::ahead(); }
        let fresh = std::mem::take(&mut self.first_run.signed_out);
        self.first_run.asked = false;
        self.first_run.page = None;
        self.first_run.note.clear();
        self.first_run.fetch = None;
        if self.visiting || !fresh {
            return self.staged();
        }
        log("signed in");
        // The others start again with the new sign-in when they are opened.
        for k in 0..self.kin.len() {
            if !self.kin[k].st.ready {
                self.visit(k, |a| a.drop_agent());
            }
        }
        if self.prefs_shown && self.st.setup {
            // The browser is in front, and what comes next is here.
            crate::desktop::bring(self.prefs.hwnd);
        }
        self.staged();
    }

    /// The one button there is to press.
    pub(super) fn setup_next(&mut self) {
        match self.stage() {
            Stage::Ready => self.finish_setup(false),
            Stage::Microphone(_) | Stage::Switch(_) => {
                log("opening the microphone settings");
                if self.first_run.guide.pane.is_none() { self.first_run.guide.ours = mic::settings().is_none(); }
                self.first_run.guide.asked = now();
                // While it was just pressed and is in front, so that it stays there when Settings opens.
                self.pin();
                util::shell_open(mic::PAGE);
            }
            Stage::Trouble(_) => {
                self.first_run.fetch = None;
                if self.st.model.starts_with("claude-") || crate::codex::find().is_some() {
                    self.drop_agent();
                    self.connect();
                    self.staged();
                } else { self.get_helper(); }
            }
            Stage::SignIn(_) => {
                self.first_run.asked = true;
                self.first_run.opened = now();
                self.send(Command::SignIn);
                self.staged();
            }
            Stage::Waiting => {
                if let Some(url) = self.first_run.page.clone().filter(|_| std::env::var_os("FLICK_FAKE_AGENT").is_none()) {
                    util::shell_open(&url);
                }
            }
            Stage::Getting(..) | Stage::Opening => {}
        }
    }

    // ---------------------------------------------------------------- the microphone

    /// Before a call: whether Windows has the microphone off, in which case the way to turn it on is shown first.
    pub(super) fn needs_microphone(&mut self) -> bool {
        self.first_run.guide.off = if std::env::var_os("FLICK_TEST_TRANSCRIPT").is_some() { None } else { mic::off() };
        if self.first_run.guide.off.is_none() {
            return false;
        }
        log("the microphone is off in Windows");
        self.first_run.guide.call = true;
        self.st.setup = true;
        true
    }

    pub(super) fn skip_microphone(&mut self) {
        log("the microphone can wait");
        self.close_settings();
        self.unpin();
        if std::mem::take(&mut self.first_run.guide.call) {
            return self.hide_prefs();
        }
        self.settings.typing_only = true;
        self.settings.save();
        self.staged();
        self.to_middle();
    }

    /// Follows the switches and the Settings window while this step is on screen.
    fn guide(&mut self) {
        if !matches!(self.stage(), Stage::Microphone(_) | Stage::Switch(_)) {
            return;
        }
        if now() - self.first_run.guide.looked > 0.3 {
            self.first_run.guide.looked = now();
            let off = mic::off();
            if off != self.first_run.guide.off {
                self.first_run.guide.off = off;
                if off.is_none() {
                    return self.microphone_on();
                }
                self.staged();
            }
            let g = &self.first_run.guide;
            let pane = if g.asked > 0.0 { mic::settings() } else { None };
            if g.asked > 0.0 && pane.is_none() && g.pane.is_none() && now() - g.asked > 15.0 {
                log("settings didn't open");
                return self.unpin();
            }
            if pane.is_some() != g.pane.is_some() {
                let r = self.prefs.rect();
                self.first_run.guide.pane = pane;
                if pane.is_some() {
                    log("showing which switch to turn on");
                    self.staged();
                    let bar = self.prefs.rect();
                    let from = ((r.left + r.right - bar.right + bar.left) / 2, (r.top + r.bottom - bar.bottom + bar.top) / 2);
                    let g = &mut self.first_run.guide;
                    (g.from, g.to, g.since, g.seen) = (from, (i32::MIN, 0), now(), false);
                } else {
                    // Settings was closed halfway. The button is here to open it again.
                    log("settings was closed");
                    self.unpin();
                    self.staged();
                    self.to_middle();
                }
            } else if pane != g.pane {
                // Closed and opened again in between.
                (self.first_run.guide.pane, self.first_run.guide.seen) = (pane, false);
            }
        }
        let Some(window) = self.first_run.guide.pane else { return };
        if !self.first_run.guide.seen {
            // It sets off once it can be seen setting off.
            self.first_run.guide.seen = mic::in_front(self.prefs.hwnd, window);
            self.first_run.guide.since = now();
            if !self.first_run.guide.seen { return self.pin(); }
            log("the bar is in front");
        }
        let Some(pane) = mic::seen(window) else { return };
        let (r, s) = (self.prefs.rect(), self.prefs.scale());
        // The window is larger than what is drawn, by the room its shadow takes.
        let edge = self.prefs.layer.as_ref().map_or(0, |l| l.margin);
        let (w, h) = (r.right - r.left - edge * 2, r.bottom - r.top - edge * 2);
        let mut info = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        unsafe {
            let _ = GetMonitorInfoW(MonitorFromRect(&pane, MONITOR_DEFAULTTONEAREST), &mut info);
        }
        let (x, y) = mic::beside(pane, info.rcWork, w, h, (12.0 * s) as i32);
        let to = (x - edge, y - edge);
        let moving = self.first_run.guide.to.0 != i32::MIN;
        let g = &mut self.first_run.guide;
        if to != g.to {
            // The first time it comes over from the middle. After that it stays with the window.
            if moving { g.since = 0.0; }
            g.to = to;
        } else if g.since == 0.0 {
            return;
        }
        let u = if g.since == 0.0 || self.theme.reduced_motion { 99.0 } else { (now() - g.since) * 13.0 };
        let k = 1.0 - (1.0 + u) * (-u).exp();
        if u > 9.0 { g.since = 0.0; }
        let mid = |a: i32, b: i32| a + ((b - a) as f64 * k).round() as i32;
        let (x, y) = (mid(g.from.0, to.0), mid(g.from.1, to.1));
        self.prefs.place(x, y, r.right - r.left, r.bottom - r.top, true);
        if self.first_run.guide.since == 0.0 { self.dump_hits(); }
    }

    fn microphone_on(&mut self) {
        log("the microphone is on");
        self.close_settings();
        self.unpin();
        self.settings.typing_only = false;
        self.settings.save();
        if std::mem::take(&mut self.first_run.guide.call) {
            self.st.setup = false;
            self.hide_prefs();
            return self.talk();
        }
        self.staged();
        self.to_middle();
        crate::desktop::bring(self.prefs.hwnd);
    }

    /// Settings was opened for this, so it is put away after it.
    fn close_settings(&self) {
        let g = &self.first_run.guide;
        if let Some(pane) = g.pane.filter(|_| g.ours) {
            unsafe {
                let _ = PostMessageW(Some(pane), WM_CLOSE, WPARAM(0), LPARAM(0));
            }
        }
    }

    /// Keeps the window in front of the others. Asked for without letting go first, Windows can leave it where it was.
    fn pin(&mut self) {
        self.prefs.top = true;
        for place in [HWND_NOTOPMOST, HWND_TOPMOST] {
            unsafe {
                let _ = SetWindowPos(self.prefs.hwnd, Some(place), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            }
        }
    }

    /// The bar is an ordinary window again.
    fn unpin(&mut self) {
        let g = &mut self.first_run.guide;
        (g.pane, g.asked, g.seen) = (None, 0.0, false);
        if std::mem::take(&mut self.prefs.top) {
            unsafe {
                let _ = SetWindowPos(self.prefs.hwnd, Some(HWND_NOTOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            }
        }
    }

    /// The window is closing, whatever this step had got to.
    pub(super) fn leave_guide(&mut self) {
        self.unpin();
        self.first_run.guide.call = false;
    }

    fn to_middle(&self) {
        let (r, wa) = (self.prefs.rect(), self.work_area());
        let (w, h) = (r.right - r.left, r.bottom - r.top);
        self.prefs.place((wa.left + wa.right - w) / 2, (wa.top + wa.bottom - h) / 2, w, h, false);
    }

    // ---------------------------------------------------------------- the demonstration

    pub(super) fn demo_at(&self) -> f32 {
        // Standing still, it shows the finished list.
        if self.theme.reduced_motion { if matches!(self.stage(), Stage::Microphone(_) | Stage::Switch(_)) { 2.0 } else { 7.0 } } else { ((now() - self.first_run.demo) as f32).rem_euclid(LOOP) }
    }

    pub(super) fn run_demo(&mut self) {
        self.first_run.guide.off = mic::off();
        if self.st.setup {
            self.first_run.demo = now();
            unsafe { SetTimer(Some(self.host), T_DEMO, if self.theme.reduced_motion { 250 } else { 33 }, None); }
        }
    }

    pub(super) fn step_demo(&mut self) {
        if !self.prefs_shown || !self.st.setup {
            unsafe { let _ = KillTimer(Some(self.host), T_DEMO); }
            return;
        }
        self.guide();
        if !self.prefs_shown { return; }
        // An assistant that hasn't answered by now isn't going to.
        if self.stage() == Stage::Opening && now() - self.first_run.opened > 30.0 {
            log("the assistant didn't answer");
            self.drop_agent();
            self.first_run.signed_out = false;
            self.first_run.asked = false;
            if helper::exe().is_file() || self.st.model.starts_with("claude-") { self.staged(); } else { self.get_helper(); }
            return;
        }
        self.first_run.frame = true;
        self.draw_prefs();
        self.first_run.frame = false;
    }
}
