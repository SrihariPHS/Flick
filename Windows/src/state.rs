//! What Flick is doing, in one place. The pill, Settings and Nook all draw from this.
//! The wording follows the Mac app's `Voice.swift`, so both platforms say the same thing.

use serde_json::{json, Value};
use std::time::{Duration, Instant};

use crate::settings::{Model, LEVEL_NAMES};

#[derive(Clone, Debug, PartialEq)]
pub struct Access {
    /// Sent to Nook as `accessKey` and checked when it answers.
    pub key: String,
    pub message: String,
    /// A consequential step such as Send or Delete. These never get "Always allow".
    pub confirm: bool,
    /// `tool|app`, for "Always allow". None for consequential steps.
    pub scope: Option<String>,
    /// The person didn't ask for this step to go out.
    pub unasked: bool,
    /// An Allow on this consequential step is remembered for this kind of step in this app
    /// from now on, so the button reads "Always allow".
    pub lasting: bool,
}

#[derive(Clone, Debug, Default)]
pub struct State {
    pub draft: String,
    pub question: String,
    pub answer: String,
    pub reply: String,
    pub status: String,
    /// The step timer belongs to this Flick, even when another one comes forward.
    pub step_started: Option<Instant>,
    pub progress: String,
    pub focus: String,
    pub caption: String,
    pub setup: bool,
    pub panel: u8,
    pub library_page: usize,
    pub transition: f32,
    #[cfg(windows)]
    pub changed: Option<crate::ui::Act>,
    /// The typing row is open under a task, a call or a paused task. At rest the pill is the row.
    pub inline: bool,
    /// The reply is folded away under its header.
    pub folded: bool,
    /// A short confirmation beside the title, such as "Added · up next".
    pub added: String,
    /// Words typed or said while a task couldn't take them. They go in at the next safe point.
    pub backlog: Vec<(String, bool)>,
    pub background_next: bool,
    pub old_page: u8,
    pub hint: String,
    pub outcome: String,
    pub mic_warning: String,

    pub busy: bool,
    pub quick: bool,
    pub call: bool,
    pub listening: bool,
    pub hearing: bool,
    pub preparing: bool,
    pub muted: bool,
    pub paused: bool,
    pub failed: bool,
    pub ready: bool,
    pub pending: bool,
    pub unread: bool,
    pub steerable: bool,
    pub waiting_for_progress: bool,
    /// The answer was on show long enough to read.
    pub seen: bool,
    pub background: bool,
    pub private: bool,
    // Per Flick, never included in the Nook snapshot.
    pub recent_speech: Option<crate::hearing::Recent>,

    pub access: Option<Access>,
    pub checkpoint: String,
    /// What the button says that goes on with another AI, and whether it goes on by itself once that one is ready.
    pub carry: String,
    pub carrying: bool,
    /// Work a spent allowance stopped. It outlives the attempts that fail after it.
    pub shelf: String,
    pub operation_count: u32,
    pub last_operation: String,
    pub trail: Vec<String>,
    pub queue: Vec<String>,
    pub level: f64,
    pub started: f64,
    pub call_started: f64,
    pub draft_number: i64,
    pub attachment: String,
    /// The sign for it, and whether something is being held over the pill.
    pub attached: char,
    pub over: bool,

    pub effort: usize,
    /// Who answers: codex, claude, server, or a terminal agent's id. Empty is worked out from the model.
    pub provider: String,
    pub server_url: String,
    pub model: String,
    pub fast: bool,
    pub offered: Vec<Model>,
    pub room: String,
    pub only_named: bool,
    pub video_mode: bool,
    pub voice_unmute: bool,
    /// Downloading the speech model: 0..=1, or None.
    pub download: Option<f64>,
}

pub const PAUSED_NOTE: &str = "Paused. Resume will check the current state before continuing.";

/// What the pill shows. What Flick is doing (busy, on a call, paused), what is on show (the
/// typing row, a reply, an approval) and whether the pill is on screen are separate: progress
/// never changes the pill's shape, and only the person dismisses it.
impl State {
    pub fn working(&self) -> bool {
        self.busy || self.quick
    }
    /// Something is going on, so typing opens a row beneath it instead of being the pill itself.
    pub fn underway(&self) -> bool {
        self.working() || self.call || self.paused || self.access.is_some()
    }
    pub fn call_strip(&self) -> bool {
        self.call && !self.working() && !self.paused && self.access.is_none() && !self.inline
            && self.reply.is_empty() && self.mic_warning.is_empty() && !self.preparing && self.added.is_empty()
    }

    pub fn typing(&self) -> bool {
        self.access.is_none() && (!self.underway() || self.inline)
    }
    /// The words worth showing. While a task runs, its steps stay out of the way.
    pub fn words(&self) -> &str {
        if self.call {
            &self.reply
        } else if self.working() || self.answer == PAUSED_NOTE {
            ""
        } else {
            &self.answer
        }
    }
    /// It worked and there is nothing to read.
    pub fn simply_done(&self) -> bool {
        !self.needs_help() && self.outcome != "ask" && !self.underway() && self.words().trim() == "Done."
    }
    /// Nothing to read, answer or finish typing, so the pill can be a drop until you go to it. Quiet work counts.
    pub fn at_rest(&self) -> bool {
        !self.setup && !self.call && self.mic_warning.is_empty() && !self.paused && !self.over && self.access.is_none() && !self.inline && !self.background_next && !self.needs_help() && self.outcome != "ask"
            && self.draft.trim().is_empty() && self.attachment.is_empty() && self.added.is_empty() && (self.working() || self.words().is_empty() || self.seen || self.simply_done())
    }
    /// An answer nobody has gone to yet: only its words, in a bubble that fits them. Pointing at it opens the whole pill.
    pub fn glance(&self) -> bool {
        !self.at_rest() && self.mic_warning.is_empty() && !self.over && !self.setup && !self.underway() && !self.inline && !self.background_next && !self.needs_help() && !self.words().trim().is_empty()
            && ["answer", "observed", "verified", "reported"].contains(&self.outcome.as_str())
            && self.draft.trim().is_empty() && self.attachment.is_empty() && self.added.is_empty() && self.hint.is_empty()
    }
    /// Seconds: long enough to read it, then the pill is a drop again and keeps the answer.
    pub fn reading_time(&self) -> f64 {
        if self.simply_done() { 1.8 } else { (5.0 + self.words().chars().count() as f64 / 13.0).clamp(8.0, 60.0) }
    }
    pub fn needs_help(&self) -> bool {
        self.failed || ["blocked", "retry", "error", "partial"].contains(&self.outcome.as_str())
    }
    /// A one-line result such as "Opened Notepad." can sit where you type, if it fits there.
    pub fn may_be_brief(&self) -> bool {
        !self.underway() && !self.needs_help() && self.outcome != "ask" && !self.words().is_empty() && !self.words().trim().contains('\n')
    }
    pub fn start_step(&mut self, status: String, at: Instant) {
        self.status = status;
        self.step_started = Some(at);
        self.progress.clear();
    }

    /// Delay only the label, never the action. A short step stays under “Thinking”.
    /// Returns the next time the display can change without another agent event.
    pub fn update_progress(&mut self, at: Instant) -> Option<Duration> {
        if !self.working() || self.paused || self.access.is_some() { return None; }
        let elapsed = at.saturating_duration_since(self.step_started?);
        let show = Duration::from_millis(300);
        let long = Duration::from_secs(8);
        if elapsed < show && self.status != "Thinking" { return Some(show - elapsed); }
        if elapsed < long {
            if self.progress.is_empty() { self.progress.clone_from(&self.status); }
            return Some(long - elapsed);
        }
        if !self.status.is_empty() && self.status != "Your turn" && !self.progress.starts_with("Still ") {
            let mut words = self.status.clone();
            if let Some(first) = words.get_mut(..1) { first.make_ascii_lowercase(); }
            self.progress = format!("Still {words}…");
        }
        None
    }

    fn step_title(&self) -> String {
        if self.progress.is_empty() { "Thinking".into() } else { self.progress.clone() }
    }

    pub fn pill_title(&self) -> String {
        if self.access.is_some() {
            return "Needs approval".into();
        }
        if self.paused {
            return if self.spent() { "Paused · usage limit" } else { "Paused" }.into();
        }
        if self.call {
            if !self.mic_warning.is_empty() {
                return self.mic_warning.clone();
            }
            if self.muted && !self.working() { return "Muted".into(); }
            if let Some(p) = self.download {
                return format!("Getting speech · {}%", (p * 100.0).round() as i64);
            }
            if self.preparing {
                return "Starting mic…".into();
            }
            if self.working() {
                return self.step_title();
            }
            if self.hearing { return "Hearing you…".into(); }
            if !self.reply.is_empty() && self.outcome == "ask" {
                return "Your turn".into();
            }
            if !self.reply.is_empty() && self.needs_help() {
                return "Needs attention".into();
            }
            return "Listening".into();
        }
        if self.working() {
            return self.step_title();
        }
        if !self.mic_warning.is_empty() { return "Call ended".into(); }
        if self.failed || ["blocked", "retry", "error"].contains(&self.outcome.as_str()) {
            return "Needs attention".into();
        }
        match self.outcome.as_str() {
            "ask" => "Your turn",
            "partial" | "reported" => "Check the result",
            "stopped" => "Stopped",
            "" if self.answer.is_empty() => "Ready",
            "" => "Last reply",
            _ => "Done",
        }
        .into()
    }
    /// A second, quieter line. The row keeps its height with or without it.
    pub fn pill_note(&self) -> String {
        if !self.added.is_empty() {
            return self.added.clone();
        }
        if let Some(a) = &self.access {
            return if a.unasked { "You didn’t ask for this step".into() } else { String::new() };
        }
        if self.call && !self.muted && !self.caption.is_empty() {
            return self.caption.clone();
        }
        if self.working() {
            return match (self.background, self.call && self.muted) {
                (true, true) => "Background · muted",
                (true, false) => "In the background",
                (false, true) => "Muted",
                _ => "",
            }.into();
        }
        if self.paused { return String::new(); }
        if self.call {
            if self.muted {
                return if self.voice_unmute && self.listening { "Say “unmute” or tap the mic" } else { "Mic off" }.into();
            }
            if self.preparing { return String::new(); }
            return if self.only_named { "Say “Flick” first" } else { "" }.into();
        }
        self.asked().to_string()
    }
    /// Your words. A resumed task is sent with instructions around them that aren't yours.
    pub fn asked(&self) -> &str {
        match self.question.strip_prefix("Resume this interrupted task").and_then(|q| q.split_once("Goal: ")) {
            Some((_, goal)) => goal.lines().next().unwrap_or(""),
            None => &self.question,
        }
    }
    pub fn pill_mark(&self) -> &'static str {
        if self.paused {
            return "pause.circle.fill";
        }
        if self.needs_help() {
            return "exclamationmark.triangle.fill";
        }
        match self.outcome.as_str() {
            "ask" => "text.bubble",
            "stopped" => "stop",
            _ => "checkmark.circle.fill",
        }
    }
    /// Takes the held words once Flick can use them, with whether they were all spoken and
    /// whether to send them: nothing is sent on its own after a stop, a pause or a failure.
    pub fn take_backlog(&mut self) -> Option<(String, bool, bool)> {
        if self.backlog.is_empty() || !self.draft.trim().is_empty() || self.quick || self.pending || !self.ready || self.access.is_some() || (self.busy && !self.steerable) {
            return None;
        }
        let voice = self.backlog.iter().all(|(_, v)| *v);
        let text = std::mem::take(&mut self.backlog).into_iter().map(|(t, _)| t).collect::<Vec<_>>().join("\n");
        let send = self.busy || !(self.paused || self.failed || self.outcome == "stopped");
        Some((text, voice, send))
    }

    /// The provider in use, whether it was chosen or comes from an older settings file.
    pub fn who(&self) -> String {
        crate::providers::infer_id(&self.provider, &self.model).to_string()
    }
    pub fn engine_name(&self) -> String {
        let model = if self.model.is_empty() { "Codex".to_string() } else { crate::settings::short_name(&self.model) };
        format!("{}{}{}", model, if self.fast { " · Fast · " } else { " · " }, LEVEL_NAMES[self.effort.min(4)])
    }

    /// Paused by the provider, not by the person.
    pub fn spent(&self) -> bool {
        self.paused && !self.shelf.is_empty()
    }

    pub fn task_phase(&self) -> String {
        if self.access.is_some() {
            return "Needs approval".into();
        }
        if self.paused {
            return "Task paused".into();
        }
        if self.busy || self.quick {
            return self.step_title();
        }
        if self.failed || ["blocked", "retry"].contains(&self.outcome.as_str()) {
            return "Needs attention".into();
        }
        if !self.mic_warning.is_empty() {
            return self.mic_warning.clone();
        }
        if self.preparing {
            return "Connecting mic".into();
        }
        if !self.draft.is_empty() {
            return "Draft ready".into();
        }
        if !self.ready {
            return "Connecting".into();
        }
        match self.outcome.as_str() {
            "verified" | "observed" => "Done",
            "partial" | "reported" => "Check result",
            "ask" => "Your turn",
            _ if !self.reply.is_empty() || self.outcome == "answer" => "Reply ready",
            _ => "Ready",
        }
        .into()
    }

    pub fn task_detail(&self) -> String {
        if let Some(a) = &self.access {
            return if a.unasked { "You didn't ask for this step".into() } else { "Review the request".into() };
        }
        if self.paused {
            return if self.spent() { "Usage limit reached" } else { "Resume when ready" }.into();
        }
        if self.busy || self.quick {
            if self.waiting_for_progress {
                return if self.status.is_empty() { "No update for 10s+".into() } else { self.status.clone() };
            }
            if !self.mic_warning.is_empty() {
                return self.mic_warning.clone();
            }
            if self.operation_count > 0 && !self.quick && !self.last_operation.is_empty() {
                return format!("Step {} · {}", self.operation_count, self.last_operation);
            }
            if self.background {
                return "In the background".into();
            }
            if !self.focus.is_empty() && !self.private && !self.task_phase().to_lowercase().contains(&self.focus.to_lowercase()) {
                return self.focus.clone();
            }
            if let Some(prev) = self.trail.iter().rev().find(|s| **s != self.status && *s != "Working" && !s.is_empty()) {
                return format!("After {}", prev.to_lowercase());
            }
            return "Task running".into();
        }
        if self.failed || ["blocked", "retry", "partial", "reported"].contains(&self.outcome.as_str()) {
            return "Open Flick for details".into();
        }
        if !self.draft.is_empty() {
            return "Review before sending".into();
        }
        if self.preparing || !self.ready {
            return "No task running".into();
        }
        if !self.reply.is_empty() {
            return "Reply in text".into();
        }
        if self.voice_unmute && self.listening {
            return "Say “unmute” or type".into();
        }
        "Type or tap the mic".into()
    }

    pub fn phase(&self) -> String {
        if self.access.is_some() || self.working() || self.call || !self.mic_warning.is_empty() {
            return self.pill_title();
        }
        if self.hearing {
            return "Hearing you…".into();
        }
        if self.paused {
            return if !self.draft.is_empty() { "Paused · draft ready" } else if self.spent() { "Paused · usage limit" } else { "Paused" }.into();
        }
        if self.preparing {
            return "Starting mic".into();
        }
        if self.failed {
            return "Needs attention".into();
        }
        if self.unread || !self.call {
            let named = match self.outcome.as_str() {
                "verified" | "observed" => Some("Done"),
                "reported" => Some("Check result"),
                "partial" => Some("Partial"),
                "stopped" => Some("Stopped"),
                "reply" | "answer" => Some("Reply ready"),
                "ask" => Some("Your turn"),
                "retry" | "blocked" => Some("Blocked"),
                "paused" => Some("Paused"),
                _ => None,
            };
            if let Some(n) = named {
                return n.into();
            }
        }
        if self.muted {
            return "Muted".into();
        }
        if self.listening {
            return "Listening".into();
        }
        if !self.ready {
            return "Connecting".into();
        }
        if !self.answer.is_empty() {
            return if self.answer.trim_end().ends_with('?') { "Your turn".into() } else { "Reply ready".into() };
        }
        "Ready".into()
    }

    /// The Mac's SF Symbol name. The pill maps it to a Segoe Fluent glyph, and Nook gets
    /// the name itself (see NOOK-LINK.md).
    pub fn mark(&self) -> &'static str {
        if self.muted {
            if self.paused {
                return "pause.circle";
            }
            if self.failed || self.waiting_for_progress {
                return "clock.badge.exclamationmark";
            }
            if self.busy || self.quick {
                return "gearshape.2.fill";
            }
            if ["verified", "observed"].contains(&self.outcome.as_str()) {
                return "checkmark.circle.fill";
            }
            return "text.bubble";
        }
        if self.listening || self.preparing {
            return "waveform";
        }
        if self.busy {
            return if self.status == "Using your PC" || self.operation_count > 0 { "cursorarrow.motionlines" } else { "ellipsis.circle" };
        }
        if self.failed {
            return "exclamationmark.circle";
        }
        if self.paused {
            return "pause.circle.fill";
        }
        match self.outcome.as_str() {
            "verified" | "observed" => "checkmark.seal.fill",
            "done" => "checkmark.circle.fill",
            "blocked" | "retry" => "exclamationmark.triangle.fill",
            _ if !self.answer.is_empty() => "text.bubble",
            _ => "cursorarrow.rays",
        }
    }

    /// The `state` object for Nook. Keys sort themselves (serde_json's map is a BTreeMap).
    pub fn nook(&self) -> Value {
        let caption = if self.muted || ((self.busy || self.quick) && !self.hearing) { self.task_detail() } else { self.caption.clone() };
        let focus = if self.private { "Private".to_string() } else { self.focus.clone() };
        json!({
            "phase": self.phase(), "mark": self.mark(), "busy": self.busy, "quick": self.quick, "call": self.call,
            "paused": self.paused, "failed": self.failed, "muted": self.muted, "hearing": self.hearing,
            "listening": self.listening, "preparing": self.preparing, "ready": self.ready, "pending": self.pending,
            "canSubmit": self.ready && !self.pending && !self.quick && (!self.busy || self.steerable),
            "question": crate::text::clip(&self.question, 1000), "answer": crate::text::clip(&self.answer, 20000),
            "reply": self.reply, "caption": caption, "hint": self.hint, "attachment": self.attachment,
            "pinned": false, "focus": focus, "private": self.private, "draft": self.draft, "draftNumber": self.draft_number,
            "outcome": self.outcome, "unread": self.unread, "queue": self.queue.len(), "started": self.started,
            "callStarted": self.call_started,
            "access": self.access.as_ref().map(|a| a.message.clone()).unwrap_or_default(),
            "accessKey": self.access.as_ref().map(|a| a.key.clone()).unwrap_or_default(),
            "engine": self.engine_name(), "claude": false, "model": self.model, "fast": self.fast, "effort": self.effort,
            "models": self.offered.iter().map(|m| json!({"id": m.id, "name": m.name})).collect::<Vec<_>>(),
            "room": self.room, "onlyNamed": self.only_named, "videoMode": self.video_mode, "voiceUnmute": self.voice_unmute,
            "tuck": true, "control": true,
        })
    }
}

/// Segoe Fluent Icons code points for the Mac's mark names.
pub fn glyph(mark: &str) -> char {
    match mark {
        "waveform" => '\u{E720}',
        "ellipsis.circle" => '\u{E712}',
        "cursorarrow.motionlines" => '\u{E7C9}',
        "exclamationmark.circle" => '\u{E783}',
        "text.bubble" => '\u{E8BD}',
        "clock.badge.exclamationmark" => '\u{E823}',
        "checkmark.circle.fill" => '\u{EC61}',
        "checkmark.seal.fill" => '\u{E930}',
        "exclamationmark.triangle.fill" => '\u{E7BA}',
        "pause.circle" | "pause.circle.fill" => '\u{E769}',
        "gearshape.2.fill" => '\u{E713}',
        _ => '\u{E8B0}',
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ready() -> State {
        State { ready: true, effort: 1, ..Default::default() }
    }

    #[test]
    fn the_pill_is_a_drop_unless_you_are_needed() {
        assert!(ready().at_rest(), "nothing going on");
        assert!(State { busy: true, ..ready() }.at_rest(), "quiet work goes on in the drop");
        assert!(State { answer: "Done.".into(), outcome: "verified".into(), ..ready() }.at_rest(), "Done stays a drop");
        let told = State { answer: "Reykjavik.".into(), outcome: "answer".into(), ..ready() };
        assert!(told.glance() && !State { seen: true, ..told.clone() }.glance() && !State { outcome: "ask".into(), ..told.clone() }.glance() && !State { busy: true, ..told.clone() }.glance(), "an unread answer is a bubble, a question opens the pill");
        assert!(!told.at_rest() && State { seen: true, ..told.clone() }.at_rest(), "an answer opens, and rests once read");
        for s in [State { call: true, ..ready() }, State { paused: true, ..ready() }, State { failed: true, answer: "Done.".into(), ..ready() }, State { draft: "hi".into(), ..ready() },
            State { answer: "Which one?".into(), outcome: "ask".into(), seen: true, ..ready() }, State { answer: "I could not.".into(), outcome: "blocked".into(), seen: true, ..ready() }, State { setup: true, ..ready() }] {
            assert!(!s.at_rest(), "{:?} {:?}", s.outcome, s.answer);
        }
    }

    #[test]
    fn there_is_time_to_read_an_answer() {
        assert_eq!(State { answer: "Done.".into(), outcome: "verified".into(), ..ready() }.reading_time(), 1.8);
        assert_eq!(State { answer: "Yes.".into(), ..ready() }.reading_time(), 8.0);
        assert_eq!(State { answer: "x".repeat(4000), ..ready() }.reading_time(), 60.0);
    }

    #[test]
    fn an_idle_call_is_small_but_a_reply_or_question_has_room() {
        let mut st = State { call: true, listening: true, ..ready() };
        assert!(st.call_strip());
        st.hearing = true;
        st.caption = "Open calculator".into();
        assert!(st.call_strip());
        st.reply = "Please check the result.".into();
        assert!(!st.call_strip());
        st.reply.clear();
        st.busy = true;
        assert!(!st.call_strip());
        st.busy = false;
        st.inline = true;
        assert!(!st.call_strip());
    }

    #[test]
    fn phases_follow_the_mac() {
        let mut s = ready();
        assert_eq!(s.phase(), "Ready");
        s.busy = true;
        let start = Instant::now();
        s.start_step("Opening app".into(), start);
        s.update_progress(start + Duration::from_millis(300));
        assert_eq!(s.phase(), "Opening app");
        s.access = Some(Access { key: "1".into(), message: "Send in Mail?".into(), confirm: true, scope: None, unasked: false, lasting: false });
        assert_eq!(s.task_phase(), "Needs approval");
        s.access = None;
        s.busy = false;
        s.outcome = "verified".into();
        assert_eq!(s.phase(), "Done");
        assert_eq!(s.mark(), "checkmark.seal.fill");
        s.outcome = "reported".into();
        assert_eq!(s.phase(), "Check result");
        assert_eq!(s.task_detail(), "Open Flick for details");
        s.paused = true;
        assert_eq!(s.phase(), "Paused");
        s.shelf = "Plan the trip".into();
        assert_eq!(s.phase(), "Paused · usage limit");
        assert_eq!(s.task_detail(), "Usage limit reached");
    }

    #[test]
    fn calls_show_task_progress_while_working() {
        let mut s = ready();
        s.call = true;
        s.listening = true;
        assert_eq!(s.phase(), "Listening");
        assert_eq!(s.mark(), "waveform");
        s.busy = true;
        s.operation_count = 2;
        s.last_operation = "Typing".into();
        assert_eq!(s.phase(), "Thinking");
        assert_eq!(s.task_detail(), "Step 2 · Typing");
        s.hearing = true;
        assert_eq!(s.phase(), s.pill_title());
    }

    #[test]
    fn nook_state_has_every_field() {
        let s = ready();
        let v = s.nook();
        for key in ["phase", "mark", "busy", "quick", "call", "paused", "failed", "muted", "hearing", "listening", "preparing", "ready",
            "pending", "canSubmit", "question", "answer", "reply", "caption", "hint", "attachment", "pinned", "focus", "private",
            "draft", "draftNumber", "outcome", "unread", "queue", "started", "callStarted", "access", "accessKey", "engine",
            "claude", "model", "fast", "effort", "models", "room", "onlyNamed", "videoMode", "voiceUnmute", "tuck", "control"] {
            assert!(v.get(key).is_some(), "missing {key}");
        }
        assert_eq!(v.as_object().unwrap().len(), 44);
        assert_eq!(v["engine"], "Codex · Medium");
    }

    #[test]
    fn steps_have_time_to_settle_and_never_move_the_pill() {
        let mut s = State { busy: true, ..ready() };
        let start = Instant::now();
        let at = |ms| start + Duration::from_millis(ms);
        s.start_step("Opening Calculator".into(), start);
        assert_eq!(s.update_progress(at(299)), Some(Duration::from_millis(1)));
        assert_eq!(s.pill_title(), "Thinking");
        s.start_step("Typing in Notepad".into(), at(299));
        s.update_progress(at(310));
        assert_eq!(s.pill_title(), "Thinking", "the short step never appeared");
        s.update_progress(at(599));
        assert_eq!(s.pill_title(), "Typing in Notepad");
        s.call = true;
        s.inline = true;
        assert_eq!(s.phase(), s.pill_title());
        assert_eq!(s.update_progress(at(8299)), None);
        assert_eq!(s.pill_title(), "Still typing in Notepad…");
        s.start_step("Thinking".into(), at(8300));
        s.update_progress(at(8500));
        assert_eq!(s.pill_title(), "Thinking");
        s.update_progress(at(16300));
        assert_eq!(s.phase(), "Still thinking…");
        assert!(s.typing() && s.words().is_empty());
        s.busy = false;
        assert_eq!(s.update_progress(at(17000)), None);
        assert_eq!(s.pill_title(), "Listening");
    }

    #[test]
    fn finished_work_stays_readable() {
        let mut s = ready();
        assert!(s.typing(), "at rest the pill is the typing row");
        s.question = "Open Notepad".into();
        s.answer = "Opened Notepad.".into();
        s.outcome = "verified".into();
        assert_eq!((s.pill_title().as_str(), s.pill_note().as_str(), s.words()), ("Done", "Open Notepad", "Opened Notepad."));
        assert!(s.typing() && s.may_be_brief());
        s.answer = "One.\nTwo.".into();
        assert!(!s.may_be_brief());
        s.outcome = "blocked".into();
        assert_eq!(s.pill_title(), "Needs attention");
        s.outcome = "paused".into();
        s.paused = true;
        s.answer = PAUSED_NOTE.into();
        assert_eq!((s.pill_title().as_str(), s.words()), ("Paused", ""));
        assert!(!s.typing());
        s.shelf = "Plan".into();
        s.answer = "Your allowance is spent.".into();
        assert_eq!((s.pill_title().as_str(), s.words()), ("Paused · usage limit", "Your allowance is spent."));
        s.question = "Resume this interrupted task in Notepad. Check first. Goal: Plan the trip".into();
        assert_eq!(s.asked(), "Plan the trip");
    }

    #[test]
    fn a_call_keeps_one_row_until_there_is_a_reply() {
        let mut s = ready();
        s.call = true;
        s.preparing = true;
        assert_eq!(s.pill_title(), "Starting mic…");
        s.preparing = false;
        s.listening = true;
        s.caption = "what is on".into();
        assert_eq!((s.pill_title().as_str(), s.pill_note().as_str()), ("Listening", "what is on"));
        s.answer = "From before the call.".into();
        assert_eq!(s.words(), "");
        s.busy = true;
        assert_eq!((s.pill_title().as_str(), s.pill_note().as_str()), ("Thinking", "what is on"));
        s.muted = true;
        assert_eq!((s.pill_title().as_str(), s.pill_note().as_str()), ("Thinking", "Muted"));
        s.busy = false;
        assert_eq!(s.pill_title(), "Muted");
        s.access = Some(Access { key: "1".into(), message: "Send in Mail?".into(), confirm: true, scope: None, unasked: false, lasting: false });
        s.inline = true;
        assert_eq!(s.pill_title(), "Needs approval");
        assert!(!s.typing(), "an approval takes the place of typing");
    }

    #[test]
    fn a_call_shows_when_speech_is_getting_through() {
        let mut s = State { call: true, listening: true, hearing: true, caption: "wait a moment".into(), ..ready() };
        assert_eq!((s.pill_title().as_str(), s.pill_note().as_str()), ("Hearing you…", "wait a moment"));
        s.busy = true;
        s.progress = "Typing in Notepad".into();
        assert_eq!((s.phase().as_str(), s.pill_note().as_str()), ("Typing in Notepad", "wait a moment"));
        s.busy = false;
        s.muted = true;
        s.hearing = false;
        s.voice_unmute = true;
        assert_eq!((s.pill_title().as_str(), s.pill_note().as_str()), ("Muted", "Say “unmute” or tap the mic"));
        s.voice_unmute = false;
        s.listening = false;
        s.preparing = true;
        assert_eq!((s.pill_title().as_str(), s.pill_note().as_str()), ("Muted", "Mic off"));
        s.call = false;
        s.mic_warning = "Check microphone access.".into();
        assert!(!s.at_rest(), "a call failure stays readable");
    }

    #[test]
    fn held_words_wait_for_a_safe_point() {
        let mut s = ready();
        s.busy = true;
        s.backlog = vec![("and save it".into(), false), ("as notes".into(), false)];
        assert_eq!(s.take_backlog(), None, "the task can't take them yet");
        s.steerable = true;
        assert_eq!(s.take_backlog(), Some(("and save it\nas notes".into(), false, true)));
        assert_eq!(s.take_backlog(), None, "they go in once");
        s.busy = false;
        s.outcome = "stopped".into();
        s.backlog = vec![("next".into(), true)];
        assert_eq!(s.take_backlog(), Some(("next".into(), true, false)), "after a stop the person sends them");
        s.outcome = "verified".into();
        s.backlog = vec![("next".into(), false)];
        s.draft = "half a thought".into();
        assert_eq!(s.take_backlog(), None, "a draft is never overwritten");
    }

    #[test]
    fn private_focus_is_hidden() {
        let s = State { private: true, focus: "Outlook".into(), ..ready() };
        assert_eq!(s.nook()["focus"], "Private");
    }
}
