//! Getting from a new PC to a first request: fetch what Flick needs, sign in, try something. Each step starts itself
//! where it can, and the person never has to know what any of it is called.

use super::*;
use crate::helper::{self, Fetch};
use crate::setup::{Stage, DEMO_END};

#[derive(Default)]
pub struct FirstRun {
    fetch: Option<Fetch>,
    claude_fetch: Option<Fetch>,
    checked: f64,
    pub signed_out: bool,
    /// Asked for the sign-in page, and what it was.
    asked: bool,
    page: Option<String>,
    pub device_code: Option<String>,
    note: String,
    coded: bool,
    /// When the assistant was last started.
    pub opened: f64,
    demo: f64,
    /// Drawing one more frame of the demonstration, with nothing else changed.
    pub frame: bool,
    /// The demonstration has reached its final frame.
    still: bool,
}

impl App {
    pub(super) fn setup_choice(&self) -> String {
        settings::model_label_from(&self.st.provider, &self.st.model, &self.st.server_url, &self.ais)
    }

    pub(super) fn nook_available(&self) -> bool {
        !self.settings.nook_peer.is_empty() || !self.settings.nook_allowed
    }

    pub(super) fn reset_setup_connection(&mut self) {
        let f = &mut self.first_run;
        f.page = None;
        f.device_code = None;
        f.asked = false;
        f.signed_out = false;
        f.note.clear();
        // A helper download can finish while another assistant is active.
        if !matches!(f.fetch, Some(Fetch::Getting(..))) { f.fetch = None; }
        if !matches!(f.claude_fetch, Some(Fetch::Getting(..))) { f.claude_fetch = None; }
    }

    pub(super) fn stage(&self) -> Stage {
        let f = &self.first_run;
        if self.st.ready {
            return Stage::Ready;
        }
        if !matches!(self.st.who().as_str(), "codex" | "claude") {
            return if self.agent.is_some() && !f.signed_out { Stage::Opening } else {
                Stage::Trouble("Can’t connect to this AI. Sign in to it again, or pick another one above.".into())
            };
        }
        match if self.st.who() == "claude" { &f.claude_fetch } else { &f.fetch } {
            Some(Fetch::Getting(p, left)) => return Stage::Getting(*p, left.clone()),
            Some(Fetch::Failed(why)) => return Stage::Trouble(why.clone()),
            _ => {}
        }
        if f.signed_out {
            return if f.page.is_some() && now() - f.opened >= 300. { Stage::SignIn("That sign-in expired. Sign in again to continue.".into()) } else if f.page.is_some() { Stage::Waiting } else if f.asked { Stage::Opening } else { Stage::SignIn(f.note.clone()) };
        }
        if self.agent.as_ref().is_some_and(|a| a.process.runs().is_none()) && now() - f.opened > 2. { return Stage::Starting; }
        if self.agent.is_some() { Stage::Opening } else { Stage::Trouble("Something stopped Flick from starting. Trying again usually fixes it.".into()) }
    }

    /// The stage on screen has changed, so the next one comes in.
    fn staged(&mut self) {
        if self.st.setup && self.prefs_shown {
            self.animate_panel(None);
            self.demo_timer();
        }
        self.refresh();
    }

    fn get_helper(&mut self) {
        let claude = self.st.who() == "claude";
        let progress = if claude { &mut self.first_run.claude_fetch } else { &mut self.first_run.fetch };
        if matches!(progress, Some(Fetch::Getting(..))) { return; }
        *progress = Some(Fetch::Getting(0.0, "You only do this once.".into()));
        self.first_run.signed_out = false;
        log("fetching the helper");
        if claude { helper::fetch_claude(); } else { helper::fetch(); }
        self.staged();
    }
    /// Starts by itself the first time. After that it waits for “Try again”.
    pub(super) fn first_get(&mut self) {
        if (self.st.who() == "codex" && self.first_run.fetch.is_none() && !helper::ready())
            || (self.st.who() == "claude" && self.first_run.claude_fetch.is_none() && !helper::claude_ready()) {
            self.get_helper();
        }
    }

    pub(super) fn helper_event(&mut self, provider: &str, f: Fetch) {
        let step = matches!(f, Fetch::Getting(..));
        let done = f == Fetch::Done;
        let active = self.st.who() == provider;
        let progress = if provider == "claude" { &mut self.first_run.claude_fetch } else { &mut self.first_run.fetch };
        *progress = Some(f);
        if !active || self.st.ready {
            if !step { *progress = None; }
            return;
        }
        if step {
            if self.prefs_shown && self.st.setup { self.draw_prefs(); }
            return;
        }
        if done {
            *progress = None;
            self.drop_agent();
            self.connect();
        }
        self.staged();
    }

    /// This Codex can talk but not act: it came without the program it runs its tools in. Flick's own copy has both.
    pub(super) fn handless(&mut self) {
        if self.st.who() != "codex" { return; }
        log("this Codex can't run its tools; checking Flick's own");
        if self.st.busy {
            let words = self.st.question.clone();
            self.send(Command::Stop);
            self.agent_event(agent::Event::Failed("Flick is downloading one last thing it needs. Then it does this by itself.".into()));
            self.unsent = Some((words.clone(), now() + 300.0, false, self.ahead()));
            self.keep_draft(words, false);
        }
        self.drop_agent();
        self.get_helper();
    }

    fn drop_agent(&mut self) {
        if let Some(a) = self.agent.take() {
            let _ = a.tx.send(agent::Input::Ui(Command::Quit));
            a.process.kill();
        }
        self.st.ready = false;
        // An already queued reply from this process no longer belongs to us.
        self.generation = 0;
    }

    /// The assistant stopped, or never started.
    pub(super) fn lost(&mut self, why: String) {
        let worked = self.st.ready || (self.first_run.signed_out && !why.starts_with("This version"));
        self.agent = None;
        self.generation = 0; // AgentGone can follow Unavailable for the same process.
        self.st.ready = false;
        self.early = None;
        log(&format!("assistant gone: {why}"));
        // It went while the words were on their way to it.
        if self.st.busy { self.agent_event(agent::Event::Failed(why.clone())); }
        self.reset_setup_connection();
        if !worked && self.st.who() == "codex" && crate::codex::again() {
            return self.connect();
        }
        // A request waits for it. An AI that was too slow the first time is usually quick the second.
        if !worked && self.unsent.as_mut().is_some_and(|u| !std::mem::replace(&mut u.2, true)) {
            return self.connect();
        }
        if worked {
            self.st.hint = why;
        } else if (self.st.who() == "claude" || (self.st.who() == "codex" && std::env::var_os("FLICK_CODEX").is_none())) && std::env::var_os("FLICK_FAKE_AGENT").is_none() {
            // A damaged program may still have the right size.
            self.get_helper();
        }
        if self.st.setup { self.staged(); }
    }

    pub(super) fn signed_out(&mut self) {
        let f = &mut self.first_run;
        if f.asked { f.note = "Sign-in didn’t finish. Please try again.".into(); }
        f.signed_out = true;
        f.asked = false;
        f.page = None;
        f.device_code = None;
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

    pub(super) fn sign_in_page(&mut self, url: String, opened: bool, code: Option<String>) {
        if !self.first_run.asked || self.first_run.page.is_some() { return; }
        log("opening the sign-in page");
        self.first_run.opened = now();
        self.first_run.checked = now();
        if !opened && std::env::var_os("FLICK_FAKE_AGENT").is_none() {
            util::shell_open(&url);
        }
        self.first_run.page = Some(url);
        self.first_run.device_code = code;
        self.first_run.note.clear();
        self.first_run.coded = false;
        self.staged();
    }

    pub(super) fn sign_in_failed(&mut self, _why: &str) {
        if !self.first_run.asked { return; }
        log("sign-in did not finish");
        self.first_run.asked = false;
        self.first_run.page = None;
        self.first_run.device_code = None;
        let coded = std::mem::take(&mut self.first_run.coded);
        self.first_run.note = if coded { "That code didn’t work. Sign in again to get a new one." } else { "Sign-in didn’t finish. Check your connection and try again." }.into();
        self.staged();
    }

    pub(super) fn enter_login_code(&mut self) {
        if self.st.who() != "claude" || self.stage() != Stage::Waiting { return; }
        let generation = self.generation;
        if let Some(code) = crate::provider_ui::login_code(self.prefs.hwnd) {
            if generation == self.generation && self.stage() == Stage::Waiting {
                self.first_run.coded = true;
                self.send(Command::LoginCode(code));
            }
        }
    }

    pub(super) fn cancel_login(&mut self) {
        if self.first_run.asked {
            self.drop_agent();
            self.reset_setup_connection();
        }
    }

    /// Abandon the old browser challenge, including its local callback listener.
    pub(super) fn setup_retry_login(&mut self) {
        self.drop_agent();
        self.reset_setup_connection();
        self.connect();
        self.staged();
    }

    pub(super) fn signed_in(&mut self) {
        let fresh = std::mem::take(&mut self.first_run.signed_out);
        self.first_run.asked = false;
        self.first_run.page = None;
        self.first_run.device_code = None;
        self.first_run.note.clear();
        if self.st.who() == "codex" { self.first_run.fetch = None; }
        if self.st.who() == "claude" { self.first_run.claude_fetch = None; }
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
                self.drop_agent();
                self.reset_setup_connection();
                self.connect();
                self.staged();
            }
            Stage::SignIn(_) => {
                if self.first_run.page.is_some() { return self.setup_retry_login(); }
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
            Stage::Getting(..) | Stage::Opening | Stage::Starting => {}
        }
    }

    // ---------------------------------------------------------------- the demonstration

    pub(super) fn demo_at(&self) -> f32 {
        if self.theme.reduced_motion { DEMO_END } else { ((now() - self.first_run.demo) as f32).min(DEMO_END) }
    }

    pub(super) fn run_demo(&mut self) {
        if self.st.setup {
            self.first_run.demo = now();
            self.first_run.still = self.theme.reduced_motion;
            self.demo_timer();
        }
    }

    // Only startup and browser sign-in need a watchdog. Progress has its own events.
    fn demo_timer(&self) {
        unsafe {
            let _ = KillTimer(Some(self.host), T_DEMO);
            if !self.prefs_shown || !self.st.setup || self.st.ready { return; }
            if !self.first_run.still {
                SetTimer(Some(self.host), T_DEMO, 33, None);
            } else if matches!(self.stage(), Stage::Opening | Stage::Starting | Stage::Waiting) {
                SetTimer(Some(self.host), T_DEMO, 1000, None);
            }
        }
    }

    pub(super) fn step_demo(&mut self) {
        if !self.prefs_shown || !self.st.setup || self.st.ready { return self.demo_timer(); }
        let elapsed = now() - self.first_run.opened;
        if self.first_run.page.is_some() && elapsed >= 300. {
            self.setup_retry_login();
            self.first_run.note = "That sign-in expired. Sign in again to continue.".into();
            return;
        }
        if self.first_run.page.is_some() && now() - self.first_run.checked >= 4. {
            self.first_run.checked = now();
            self.send(Command::CheckAccount);
        }
        if (self.stage() == Stage::Starting && elapsed > 240.) ||
            (self.stage() == Stage::Opening && elapsed > 30. && self.agent.as_ref().and_then(|a| a.process.runs()).is_none_or(|s| s > 30.)) {
            log("the assistant didn't answer");
            self.drop_agent();
            self.reset_setup_connection();
            if std::env::var_os("FLICK_FAKE_AGENT").is_none() && std::env::var_os("FLICK_CODEX").is_none() {
                self.first_get();
            }
            return self.staged();
        }
        if !self.first_run.still {
            self.first_run.still = self.demo_at() >= DEMO_END;
            self.first_run.frame = true;
            self.draw_prefs();
            self.first_run.frame = false;
            if self.first_run.still { self.demo_timer(); }
        } else if matches!(self.stage(), Stage::Opening | Stage::Starting) {
            self.draw_prefs();
        }
    }
}
