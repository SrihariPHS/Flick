//! Getting from a new PC to a first request: fetch what Flick needs, sign in, try something. Each step starts itself
//! where it can, and the person never has to know what any of it is called.

use super::*;
use crate::helper::{self, Fetch};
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
}

impl App {
    pub(super) fn stage(&self) -> Stage {
        let f = &self.first_run;
        if self.st.ready {
            return Stage::Ready;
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
            Stage::Ready => self.finish_setup(),
            Stage::Trouble(_) => {
                self.first_run.fetch = None;
                if crate::codex::find().is_some() { self.drop_agent(); self.connect(); self.staged(); } else { self.get_helper(); }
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

    // ---------------------------------------------------------------- the demonstration

    pub(super) fn demo_at(&self) -> f32 {
        // Standing still, it shows the finished list.
        if self.theme.reduced_motion { 7.0 } else { ((now() - self.first_run.demo) as f32).rem_euclid(LOOP) }
    }

    pub(super) fn run_demo(&mut self) {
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
