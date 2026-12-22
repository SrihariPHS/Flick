//! What Flick is doing, in one place. The pill, the composer and Nook all draw from this.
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
}

#[derive(Clone, Debug, Default)]
pub struct State {
    pub draft: String,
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
    pub compact: bool,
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

    pub access: Option<Access>,
    pub checkpoint: String,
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

    pub effort: usize,
    pub model: String,
    pub fast: bool,
    pub offered: Vec<Model>,
    pub room: String,
    pub only_named: bool,
    pub video_mode: bool,
    pub voice_unmute: bool,
    pub tuck: bool,
    /// Downloading the speech model: 0..=1, or None.
    pub download: Option<f64>,
}

impl State {
    pub fn engine_name(&self) -> String {
        let model = if self.model.is_empty() { "Codex".to_string() } else { crate::settings::short_name(&self.model) };
        format!("{}{}{}", model, if self.fast { " · Fast · " } else { " · " }, LEVEL_NAMES[self.effort.min(4)])
    }

    pub fn can_submit(&self) -> bool {
        !self.quick && self.ready && !self.pending && (!self.busy || self.steerable) && !self.draft.trim().is_empty()
    }

    /// Paused by the provider, not by the person.
    fn spent(&self) -> bool {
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
            return if !self.draft.is_empty() { "Paused · draft ready" } else if self.spent() { "Paused · usage limit" } else { "Paused" }.into();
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

    pub fn attention(&self) -> bool {
        self.failed || self.waiting_for_progress || matches!(self.outcome.as_str(), "blocked" | "retry") || self.phase() == "Blocked"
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
            "tuck": self.tuck, "control": true,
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
    fn phases_follow_the_mac() {
        let mut s = ready();
        assert_eq!(s.phase(), "Ready");
        s.busy = true;
        s.status = "Opening app".into();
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
    fn private_focus_is_hidden() {
        let s = State { private: true, focus: "Outlook".into(), ..ready() };
        assert_eq!(s.nook()["focus"], "Private");
    }
}
