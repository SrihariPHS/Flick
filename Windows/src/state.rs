//! What Flick is doing, in one place. The pill, Settings and Nook all draw from this.
//! The wording follows the Mac app's `Voice.swift`, so both platforms say the same thing.

use serde_json::{json, Value};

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
    /// What it is about, such as the files that would go. A few at most.
    pub lines: Vec<String>,
}

/// The private card. One detail at a time, in the row where you type.
#[derive(Clone, Debug, Default)]
pub struct Card {
    pub key: String,
    pub names: Vec<String>,
    pub values: std::collections::HashMap<String, String>,
    pub at: usize,
    /// What you were writing before it asked.
    pub draft: String,
}
impl Card {
    pub fn title(&self) -> String {
        let name = self.names.get(self.at).map(String::as_str).unwrap_or("detail");
        if self.names.len() > 1 { format!("Your {name} · {} of {}", self.at + 1, self.names.len()) } else { format!("Your {name}") }
    }
    /// Takes what was typed, or skips it when there is nothing. True while there is another to ask for.
    pub fn next(&mut self, typed: &str) -> bool {
        if let Some(n) = self.names.get(self.at).filter(|_| !typed.trim().is_empty()) { self.values.insert(n.clone(), typed.trim().into()); }
        self.at += 1;
        self.at < self.names.len()
    }
}


#[derive(Clone, Debug, Default)]
pub struct State {
    pub draft: String,
    /// A job just ended as it should, so the pill is only a tick for a moment.
    pub tick: bool,
    /// What it found for them to pick from.
    pub choices: Option<crate::choices::Choices>,
    pub question: String,
    pub answer: String,
    pub reply: String,
    pub status: String,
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
    pub background: bool,
    pub private: bool,

    /// A private detail it asks for, one after another. The words go from here to the store and never to a model.
    pub card: Option<Card>,
    /// What Undo would take back.
    pub undoable: String,
    /// Which change that was. Another Flick may have made one since.
    pub undo: String,
    /// It has numbered notes on the screen.
    pub marked: bool,
    /// Seeing how you do something.
    pub learning: bool,
    /// The step you are being shown, to bring back when this Flick does.
    pub guide: Option<Value>,

    pub access: Option<Access>,
    pub checkpoint: String,
    /// Work a spent allowance stopped. It outlives the attempts that fail after it.
    pub shelf: String,
    /// The other AI, when the chosen one can’t go on and this one can.
    pub offer: String,
    /// The chosen AI can’t be used at all, so waiting won’t help.
    pub unusable: bool,
    /// It was chosen for the paused work, which starts when that one is ready.
    pub carry_on: bool,
    /// The paused work was going on behind, and goes on there.
    pub stay_behind: bool,
    pub operation_count: u32,
    pub last_operation: String,
    pub trail: Vec<String>,
    pub queue: Vec<String>,
    pub level: f64,
    pub started: f64,
    pub call_started: f64,
    pub draft_number: i64,
    pub attachment: String,

    pub effort: usize,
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
        self.working() || self.call || self.paused || self.access.is_some() || self.card.is_some()
    }
    pub fn typing(&self) -> bool {
        self.access.is_none() && (!self.underway() || self.inline || self.card.is_some())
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
    /// What it just did can be taken back.
    pub fn undoes(&self) -> bool {
        !self.undoable.is_empty() && !self.working() && !self.paused && self.access.is_none()
    }
    /// Whether this ending needs no words: a job, confirmed. A question, a doubt, a failure, something to take back or
    /// words half typed keep the card.
    pub fn says_nothing(&self) -> bool {
        matches!(self.outcome.as_str(), "verified" | "observed") && !self.call && self.draft.is_empty() && !self.undoes()
            && !crate::prompts::wants_answer(&self.question) && !self.answer.trim_end().ends_with('?')
            && !left_to_them(&self.answer)
    }
    pub fn needs_help(&self) -> bool {
        self.failed || ["blocked", "retry", "error", "partial"].contains(&self.outcome.as_str())
    }
    /// A one-line result such as "Opened Notepad." can sit where you type, if it fits there.
    pub fn may_be_brief(&self) -> bool {
        !self.underway() && self.choices.is_none() && !self.learning && !self.needs_help() && self.outcome != "ask" && !self.words().is_empty() && !self.words().trim().contains('\n')
    }
    pub fn pill_title(&self) -> String {
        if self.access.is_some() {
            return "Needs approval".into();
        }
        if let Some(c) = &self.card {
            return c.title();
        }
        if self.learning && !self.working() {
            return "Watching you".into();
        }
        if self.paused {
            return self.pause_title().into();
        }
        if self.busy && self.background && self.mic_warning.is_empty() {
            return if self.call && self.muted { "Background · muted" } else { "Background" }.into();
        }
        if self.call {
            if !self.mic_warning.is_empty() {
                return self.mic_warning.clone();
            }
            if self.preparing {
                return "Connecting…".into();
            }
            if self.working() {
                return if self.muted { "Working · muted" } else { "Working…" }.into();
            }
            if self.muted {
                return "Muted".into();
            }
            if !self.reply.is_empty() && self.outcome == "ask" {
                return "Your turn".into();
            }
            if !self.reply.is_empty() && self.needs_help() {
                return "Needs attention".into();
            }
            return "Listening".into();
        }
        if self.working() {
            return "Working…".into();
        }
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
        if self.card.is_some() {
            return "Encrypted on this PC. The AI never sees it.".into();
        }
        if self.learning && !self.working() {
            return "Do it once, then press Done".into();
        }
        if self.paused || self.working() {
            return String::new();
        }
        if self.call {
            return if self.muted { String::new() } else { self.caption.clone() };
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

    pub fn engine_name(&self) -> String {
        let model = if self.model.is_empty() { "Codex".to_string() } else { crate::settings::short_name(&self.model) };
        format!("{}{}{}", model, if self.fast { " · Fast · " } else { " · " }, LEVEL_NAMES[self.effort.min(4)])
    }

    /// Paused by the provider, not by the person.
    pub fn spent(&self) -> bool {
        self.paused && !self.shelf.is_empty()
    }

    fn pause_title(&self) -> &'static str {
        if !self.spent() { "Paused" } else if self.unusable { "Paused · AI not available" } else { "Paused · usage limit" }
    }

    pub fn task_phase(&self) -> String {
        if self.access.is_some() {
            return "Needs approval".into();
        }
        if self.paused {
            return "Task paused".into();
        }
        if self.busy || self.quick {
            if self.waiting_for_progress {
                return "Waiting for update".into();
            }
            if !self.status.is_empty() && self.status != "Working" {
                return self.status.clone();
            }
            return if self.background { "Background task" } else { "Working" }.into();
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
            return if self.spent() && self.unusable { "This AI can’t be used" } else if self.spent() { "Usage limit reached" } else { "Resume when ready" }.into();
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
        if self.call && (self.muted || ((self.busy || self.quick) && !self.hearing)) {
            return self.task_phase();
        }
        if self.background && self.busy {
            return "Background".into();
        }
        if self.call && !self.mic_warning.is_empty() {
            return self.mic_warning.clone();
        }
        if let Some(p) = self.download {
            return format!("Getting speech · {}%", (p * 100.0).round() as i64);
        }
        if self.hearing {
            return "Hearing you…".into();
        }
        if self.paused {
            return if !self.draft.is_empty() { "Paused · draft ready" } else { self.pause_title() }.into();
        }
        if self.call && !self.draft.is_empty() && !self.busy {
            return "Review draft".into();
        }
        if self.preparing {
            return "Starting mic".into();
        }
        if self.busy || self.quick {
            return if self.status.is_empty() { "Working".into() } else { self.status.clone() };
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

    /// The pill's mark by the names Nook has a picture for on Windows.
    fn sign(&self) -> &'static str {
        if self.access.is_some() {
            return "hand.raised.fill";
        }
        if self.paused {
            return "pause.fill";
        }
        if self.needs_help() {
            return "exclamationmark.circle.fill";
        }
        match self.outcome.as_str() {
            "ask" => "text.bubble.fill",
            "stopped" => "stop.fill",
            _ => "checkmark.circle.fill",
        }
    }

    /// Version 2: the pill in Flick's own words, so Nook says exactly what Flick would. `row` is every Flick, in order.
    pub fn nook2(&self, row: Vec<Value>, full: bool) -> Value {
        let mut v = self.nook();
        let more = json!({
            "title": self.pill_title(), "note": self.pill_note(), "sign": self.sign(), "attention": self.needs_help() || self.spent(),
            "words": crate::text::clip(self.words(), 20000), "lasting": self.access.as_ref().is_some_and(|a| a.lasting),
            "behind": self.background, "behindNext": self.background_next, "row": row, "full": full,
            // What a Mac can do and this can't, so Nook doesn't offer it.
            "lacks": ["capture", "steps", "watchFile", "pin", "selection"],
        });
        if let (Some(v), Value::Object(more)) = (v.as_object_mut(), more) {
            v.extend(more);
        }
        v
    }
    /// One place in the row.
    pub fn nook_place(&self, id: u32, hue: usize, open: bool, title: &str) -> Value {
        json!({"id": id.to_string(), "title": crate::text::clip(title, 60), "hue": hue, "open": open, "working": self.working() && !self.paused, "call": self.call,
            "alert": self.access.is_some(), "sign": self.sign(), "attention": self.needs_help() || self.spent(), "unread": self.unread,
            "quiet": self.words().is_empty() && !self.paused && !self.needs_help(), "stopped": self.outcome == "stopped"})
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
            "engine": self.engine_name(), "claude": self.model.starts_with("claude-"), "model": self.model, "fast": self.fast, "effort": self.effort,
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

/// Something is still theirs to do or to know about, such as the paying. A tick would drop it.
fn left_to_them(answer: &str) -> bool {
    let said = answer.to_lowercase();
    said.contains('$') || ["pay", "card number", "sign in", "log in", "password", "you’ll need", "you'll need", "is left", "not saved", "already", "nothing was changed"].iter().any(|w| said.contains(w))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ready() -> State {
        State { ready: true, effort: 1, ..Default::default() }
    }

    #[test]
    fn only_a_confirmed_job_ends_without_words() {
        let ends = |question: &str, outcome: &str, answer: &str| State { question: question.into(), outcome: outcome.into(), answer: answer.into(), ..Default::default() }.says_nothing();
        assert!(ends("open notepad", "verified", "Opened Notepad."));
        assert!(!ends("book option 2", "observed", "Filled in, total $758. Only paying is left."), "something is left for them");
        assert!(!ends("make a folder called trip", "verified", "There is already a folder called “trip” in Documents."), "it was there before");
        assert!(!ends("save it", "verified", "It was saved last time, so nothing was changed."));
        assert!(!ends("what time is it", "verified", "3 pm"), "a question is answered");
        assert!(!ends("open notepad and tell me the time", "verified", "3 pm"), "a question inside a job");
        for outcome in ["partial", "blocked", "ask", "error", "stopped", "answer"] {
            assert!(!ends("open notepad", outcome, "I couldn’t."), "{outcome}");
        }
    }

    #[test]
    fn phases_follow_the_mac() {
        let mut s = ready();
        assert_eq!(s.phase(), "Ready");
        s.busy = true;
        s.status = "Opening app".into();
        assert_eq!(s.phase(), "Opening app");
        s.access = Some(Access { key: "1".into(), message: "Send in Mail?".into(), confirm: true, scope: None, unasked: false, lasting: false, lines: vec![] });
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
        s.unusable = true;
        assert_eq!(s.phase(), "Paused · AI not available");
        assert_eq!(s.pill_title(), s.phase());
        assert_eq!(s.task_detail(), "This AI can’t be used");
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
        assert_eq!(s.phase(), "Working");
        assert_eq!(s.task_detail(), "Step 2 · Typing");
        s.hearing = true;
        assert_eq!(s.phase(), "Hearing you…");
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
    fn nook_hears_what_the_pill_says() {
        let mut s = ready();
        s.question = "Open Notepad".into();
        s.answer = "Opened it.".into();
        s.outcome = "verified".into();
        let v = s.nook2(vec![s.nook_place(1, 0, true, "Open Notepad")], false);
        assert_eq!((v["title"].as_str(), v["note"].as_str(), v["words"].as_str(), v["sign"].as_str()), (Some("Done"), Some("Open Notepad"), Some("Opened it."), Some("checkmark.circle.fill")));
        assert_eq!((v["row"][0]["id"].as_str(), v["row"][0]["open"].as_bool(), v["row"][0]["quiet"].as_bool()), (Some("1"), Some(true), Some(false)));
        assert!(v.get("accessKey").is_some(), "everything from version 1 is still there");
        s.outcome = "stopped".into();
        assert_eq!(s.nook2(vec![], false)["sign"], "stop.fill");
        s.access = Some(Access { key: "1".into(), message: "Send in Mail?".into(), confirm: true, scope: None, unasked: false, lasting: true, lines: vec![] });
        let v = s.nook2(vec![], true);
        assert_eq!((v["title"].as_str(), v["sign"].as_str(), v["lasting"].as_bool(), v["full"].as_bool()), (Some("Needs approval"), Some("hand.raised.fill"), Some(true), Some(true)));
    }

    /// Steps, retries and status changes must not move the pill or put planning on screen.
    #[test]
    fn progress_never_changes_the_pill() {
        let mut s = ready();
        s.question = "Open Notepad".into();
        s.busy = true;
        let look = |s: &State| (s.pill_title(), s.pill_note(), s.typing(), s.words().to_string());
        let first = look(&s);
        assert_eq!(first, ("Working…".into(), String::new(), false, String::new()));
        for (status, steps, last) in [("Opening app", 1, "Opening app"), ("Using your PC", 4, "Typing"), ("Checking the result", 9, "Reading the window (failed)")] {
            s.status = status.into();
            s.operation_count = steps;
            s.last_operation = last.into();
            s.waiting_for_progress = steps == 9;
            s.trail.push(status.into());
            assert_eq!(look(&s), first);
        }
        // Opening the typing row is the person's doing, and progress leaves it open.
        s.inline = true;
        s.status = "Thinking".into();
        assert!(s.typing());
        assert_eq!(s.pill_title(), "Working…");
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
        assert_eq!(s.pill_title(), "Connecting…");
        s.preparing = false;
        s.listening = true;
        s.caption = "what is on".into();
        assert_eq!((s.pill_title().as_str(), s.pill_note().as_str()), ("Listening", "what is on"));
        s.answer = "From before the call.".into();
        assert_eq!(s.words(), "");
        s.busy = true;
        assert_eq!((s.pill_title().as_str(), s.pill_note().as_str()), ("Working…", ""));
        s.muted = true;
        assert_eq!(s.pill_title(), "Working · muted");
        s.busy = false;
        assert_eq!(s.pill_title(), "Muted");
        s.access = Some(Access { key: "1".into(), message: "Send in Mail?".into(), confirm: true, scope: None, unasked: false, lasting: false, lines: vec![] });
        s.inline = true;
        assert_eq!(s.pill_title(), "Needs approval");
        assert!(!s.typing(), "an approval takes the place of typing");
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
