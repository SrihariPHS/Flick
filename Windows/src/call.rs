//! What a finished phrase from a call is allowed to do. Kept free of Windows so it can be
//! tested anywhere.
//!
//! Every speech event carries the call session it came from. A phrase from an earlier call
//! (one that arrives late, after hang-up or a redial) does nothing at all. While muted only
//! "unmute" gets through, and only when unmuting by voice is on. An approval said aloud only
//! counts for the prompt that was already on screen when the person started speaking.

use crate::text::normalized;

#[derive(Debug, Clone, PartialEq)]
pub enum Heard {
    Ignore,
    Mute,
    Unmute,
    EndCall,
    Stop,
    Pause,
    Resume,
    Repeat,
    Status,
    Allow,
    Deny,
    Request(String),
}

#[derive(Debug, Clone, Default)]
pub struct Gate {
    /// The live call. 0 when no call is on.
    pub session: u64,
    pub muted: bool,
    pub voice_unmute: bool,
    pub only_named: bool,
    pub busy: bool,
    pub paused: bool,
    /// The key of the approval prompt showing now, if any.
    pub access: Option<String>,
    /// That prompt asks to send, so "send it" answers it.
    pub sending: bool,
    /// A noisy room or video mode: a bare "yes" could be someone else, so it needs the name.
    pub strict: bool,
}

pub struct Phrase<'a> {
    pub session: u64,
    pub text: &'a str,
    /// The approval prompt that was showing when this phrase began.
    pub access_at_start: Option<&'a str>,
}

fn command(text: &str) -> String {
    let mut c = normalized(text);
    for lead in ["hey flick ", "ok flick ", "okay flick ", "flick ", "please "] {
        if let Some(rest) = c.strip_prefix(lead) {
            c = rest.to_string();
        }
    }
    c.trim_end_matches(" please").trim_end_matches(" now").to_string()
}

pub fn addressed(text: &str) -> bool {
    let n = normalized(text);
    ["flick", "hey flick", "ok flick", "okay flick"].iter().any(|w| n == *w || n.starts_with(&format!("{w} ")))
}

pub fn decide(g: &Gate, p: &Phrase) -> Heard {
    if g.session == 0 || p.session != g.session {
        return Heard::Ignore;
    }
    let cmd = command(p.text);
    if cmd.is_empty() {
        return Heard::Ignore;
    }
    if g.muted {
        return if g.voice_unmute && matches!(cmd.as_str(), "unmute" | "un mute" | "unmute yourself") { Heard::Unmute } else { Heard::Ignore };
    }
    if g.only_named && !addressed(p.text) {
        return Heard::Ignore;
    }
    match cmd.as_str() {
        "mute" | "mute yourself" => return Heard::Mute,
        "hang up" | "end call" | "end the call" | "goodbye" => return Heard::EndCall,
        "stop" | "stop that" | "cancel" | "never mind" if g.busy => return Heard::Stop,
        "pause" | "pause that" if g.busy => return Heard::Pause,
        "resume" | "continue" | "carry on" if g.paused && !g.busy => return Heard::Resume,
        "are you still working" | "are you still working on it" | "did you stop or are you continuing"
        | "what happened" | "what are you doing" | "status update" | "keep going" | "continue"
        | "continue do not stop" | "how is it going" | "are you done" if g.busy => return Heard::Status,
        "repeat that" | "say that again" => return Heard::Repeat,
        _ => {}
    }
    // The Mac's spoken answers (`Agent.spokenAnswer`), and "send it" for a send prompt.
    let c = cmd.as_str();
    let approving = matches!(c, "allow" | "allow it" | "allow that" | "yes allow" | "yes allow it" | "ok allow" | "okay allow" | "approve"
        | "click allow" | "press allow" | "hit allow" | "click it" | "accept" | "accept it" | "click accept")
        || ((!g.strict || addressed(p.text)) && matches!(c, "yes" | "confirm" | "yes confirm"))
        || (g.sending && matches!(c, "send" | "send it" | "send that" | "send this" | "send the message" | "send the email" | "yes send" | "yes send it"
            | "send it and allow" | "send and allow" | "send it and click allow"));
    let denying = matches!(c, "deny" | "deny it" | "deny that" | "no deny" | "don't" | "don't allow" | "do not allow" | "no" | "nope" | "nah"
        | "no don't" | "don't do that" | "don't send" | "don't send it");
    if approving || denying {
        // Only the prompt that was on screen when the person began to speak.
        return match (&g.access, p.access_at_start) {
            (Some(now), Some(then)) if now == then => if approving { Heard::Allow } else { Heard::Deny },
            _ => Heard::Ignore,
        };
    }
    Heard::Request(p.text.trim().to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn live() -> Gate {
        Gate { session: 7, voice_unmute: true, ..Default::default() }
    }
    fn said<'a>(session: u64, text: &'a str) -> Phrase<'a> {
        Phrase { session, text, access_at_start: None }
    }

    #[test]
    fn late_phrases_from_an_ended_call_do_nothing() {
        let g = live();
        assert_eq!(decide(&g, &said(6, "open notepad")), Heard::Ignore);
        let mut g2 = live();
        g2.access = Some("a1".into());
        assert_eq!(decide(&g2, &Phrase { session: 6, text: "allow", access_at_start: Some("a1") }), Heard::Ignore);
        let ended = Gate { session: 0, ..live() };
        assert_eq!(decide(&ended, &said(7, "hang up")), Heard::Ignore);
        assert_eq!(decide(&g, &said(7, "open notepad")), Heard::Request("open notepad".into()));
    }

    #[test]
    fn muted_calls_only_hear_unmute() {
        let g = Gate { muted: true, ..live() };
        assert_eq!(decide(&g, &said(7, "open notepad")), Heard::Ignore);
        assert_eq!(decide(&g, &said(7, "hang up")), Heard::Ignore);
        assert_eq!(decide(&g, &said(7, "allow")), Heard::Ignore);
        assert_eq!(decide(&g, &said(7, "Unmute.")), Heard::Unmute);
        let no_voice = Gate { voice_unmute: false, ..g };
        assert_eq!(decide(&no_voice, &said(7, "unmute")), Heard::Ignore);
    }

    #[test]
    fn spoken_approval_needs_the_same_prompt() {
        let g = Gate { access: Some("a2".into()), ..live() };
        assert_eq!(decide(&g, &Phrase { session: 7, text: "allow", access_at_start: Some("a2") }), Heard::Allow);
        assert_eq!(decide(&g, &Phrase { session: 7, text: "deny", access_at_start: Some("a2") }), Heard::Deny);
        // Started speaking before this prompt appeared.
        assert_eq!(decide(&g, &Phrase { session: 7, text: "allow", access_at_start: Some("a1") }), Heard::Ignore);
        assert_eq!(decide(&g, &Phrase { session: 7, text: "allow", access_at_start: None }), Heard::Ignore);
        // No prompt: "allow" is not a request either.
        assert_eq!(decide(&live(), &Phrase { session: 7, text: "allow", access_at_start: Some("a2") }), Heard::Ignore);
    }

    #[test]
    fn saying_send_answers_only_a_send_prompt() {
        let send = Gate { access: Some("a3".into()), sending: true, ..live() };
        let at = |t: &'static str| Phrase { session: 7, text: t, access_at_start: Some("a3") };
        assert_eq!(decide(&send, &at("Send it.")), Heard::Allow);
        assert_eq!(decide(&send, &at("send it and allow")), Heard::Allow);
        assert_eq!(decide(&send, &at("Don't send it")), Heard::Deny);
        let open = Gate { sending: false, ..send.clone() };
        assert_eq!(decide(&open, &at("send it")), Heard::Request("send it".into()));
        assert_eq!(decide(&open, &at("click allow")), Heard::Allow);
        // A bare "yes" counts in a quiet room, and needs the name in a noisy one.
        assert_eq!(decide(&open, &at("yes")), Heard::Allow);
        let noisy = Gate { strict: true, ..open.clone() };
        assert_eq!(decide(&noisy, &at("yes")), Heard::Request("yes".into()));
        assert_eq!(decide(&noisy, &at("Flick, yes")), Heard::Allow);
    }

    #[test]
    fn controls_follow_the_task() {
        let idle = live();
        assert_eq!(decide(&idle, &said(7, "stop")), Heard::Request("stop".into()));
        let busy = Gate { busy: true, ..live() };
        assert_eq!(decide(&busy, &said(7, "Stop.")), Heard::Stop);
        assert_eq!(decide(&busy,&said(7,"Are you still working?")),Heard::Status);
        assert_eq!(decide(&busy,&said(7,"Continue with the new file")),Heard::Request("Continue with the new file".into()));
        assert_eq!(decide(&busy, &said(7, "pause")), Heard::Pause);
        let paused = Gate { paused: true, ..live() };
        assert_eq!(decide(&paused, &said(7, "resume")), Heard::Resume);
        assert_eq!(decide(&idle, &said(7, "Flick, mute.")), Heard::Mute);
        assert_eq!(decide(&idle, &said(7, "hang up please")), Heard::EndCall);
    }

    #[test]
    fn only_named_mode_needs_the_name() {
        let g = Gate { only_named: true, ..live() };
        assert_eq!(decide(&g, &said(7, "codex compaction will be good as is")), Heard::Ignore);
        assert_eq!(decide(&g, &said(7, "Flick, open notepad")), Heard::Request("Flick, open notepad".into()));
        assert_eq!(decide(&g, &said(7, "flick mute")), Heard::Mute);
    }
}
