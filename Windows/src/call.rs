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
    MoveBehind,
    Resume,
    Repeat,
    Status,
    Allow,
    Deny,
    Request(String),
    /// The sentence stopped where more words must follow.
    Unfinished(String),
}

/// The sentence stops where more words must follow, so it waits instead of running half a
/// request. The Mac's `Agent.brokenOff`.
fn broken_off(cmd: &str) -> bool {
    let words: Vec<&str> = cmd.split_whitespace().collect();
    let Some(last) = words.last() else { return false };
    let before = if words.len() > 1 { words[words.len() - 2] } else { "" };
    if ["and", "but", "actually", "because", "um", "uh", "then", "or", "with"].contains(last) || cmd.ends_with("let me think") || cmd.ends_with("hang on") {
        return true;
    }
    if words.len() < 2 {
        return false;
    }
    match *last {
        "the" | "an" | "my" | "your" | "our" | "their" => true,
        "if" => !["what", "as"].contains(&before),
        "a" => !["letter", "option", "press", "key", "type", "grade", "section", "part", "column", "row", "answer", "choose", "select", "pick", "click", "plan",
            "team", "group", "vitamin", "shift", "control", "ctrl", "command", "alt"].contains(&before),
        _ => false,
    }
}

/// "Sorry, I was talking to someone else" needs no reply and no task. The Mac's `Agent.aside`.
fn aside(cmd: &str) -> bool {
    static ASIDE: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    ASIDE.get_or_init(|| regex::Regex::new(r"^(?:(?:no|sorry|oh|wait|hey|yeah) )*(?:(?:i'm|i (?:was|am|wasn't|was not)) (?:just |actually |not )?(?:talking|speaking) (?:in)?to (?:you|someone|somebody|him|her|them|my \w+)(?: else)?|(?:that (?:was|wasn't|was not) |not )(?:meant )?(?:for|to) (?:you|someone else))(?: sorry)?$").unwrap()).is_match(cmd)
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

/// Removes only voice-control filler while retaining the person's spelling and
/// capitalization in the actual request. File names and search terms can be
/// case-sensitive even though command matching is deliberately lowercase.
fn request_text(text: &str) -> String {
    let raw: Vec<&str> = text.split_whitespace().collect();
    let normalized_text = normalized(text);
    let words: Vec<&str> = normalized_text.split_whitespace().collect();
    let skip = [
        ["hey", "flick"].as_slice(),
        ["okay", "flick"].as_slice(),
        ["ok", "flick"].as_slice(),
        ["flick"].as_slice(),
        ["please"].as_slice(),
    ]
    .iter()
    .find_map(|lead| words.starts_with(lead).then_some(lead.len()))
    .unwrap_or(0);
    let mut kept: Vec<&str> = raw.into_iter().skip(skip).collect();
    if kept.last().is_some_and(|w| normalized(w) == "please") && !content_tail_context(&kept)
        || kept.last().is_some_and(|w| normalized(w) == "now") && !content_tail_context(&kept)
    {
        kept.pop();
    }
    kept.join(" ")
}

/// A final word can be the content itself. Keep it when the sentence says that
/// the word belongs to a file, label, quote, or other explicit target.
fn content_tail_context(words: &[&str]) -> bool {
    const CONTEXT: &[&str] = &[
        "about", "called", "containing", "document", "enter", "file", "folder", "for",
        "name", "named", "say", "saying", "text", "title", "type", "word", "words", "write",
    ];
    words[..words.len().saturating_sub(1)].iter().any(|w| CONTEXT.contains(&normalized(w).as_str()))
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
        _ if g.busy && crate::shortcuts::move_behind(&cmd) => return Heard::MoveBehind,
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
    // An aside is still an aside while a task is running. Starting a second
    // task from “I was talking to someone else” is surprising and unsafe.
    if aside(c) {
        return Heard::Ignore;
    }
    if broken_off(c) {
        // Pass the normalized command onward. This removes the wake word and
        // polite filler before the next phrase is joined.
        return Heard::Unfinished(request_text(p.text));
    }
    // The model only needs the request itself. Keeping the wake word and
    // standalone filler wastes context, while named targets must survive.
    let request = request_text(p.text);
    if request.is_empty() { Heard::Ignore } else { Heard::Request(request) }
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
    fn half_sentences_wait_and_asides_are_ignored() {
        for cut in ["I think there's a part there's a", "open the", "can you check my", "I was wondering if", "open notepad and"] {
            assert_eq!(decide(&live(), &said(7, cut)), Heard::Unfinished(cut.into()));
        }
        for whole in ["press a", "choose option a", "what is it about", "turn it on", "what if", "who is that for", "open notes", "the"] {
            assert_eq!(decide(&live(), &said(7, whole)), Heard::Request(whole.into()));
        }
        for other in ["No, I was talking to someone, sorry", "I'm talking to my brother", "Sorry, that wasn't for you", "I wasn't talking to you"] {
            assert_eq!(decide(&live(), &said(7, other)), Heard::Ignore, "{other}");
            assert_eq!(decide(&Gate { busy: true, ..live() }, &said(7, other)), Heard::Ignore, "busy: {other}");
        }
        for asked in ["I was talking to Sam about the report, open it", "Is that for you?", "Send that to someone"] {
            assert_eq!(decide(&live(), &said(7, asked)), Heard::Request(asked.into()));
        }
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
        assert_eq!(decide(&busy, &said(7, "Hey Flick, continue in the background please.")), Heard::MoveBehind);
        assert_eq!(decide(&busy, &said(7, "Type continue in the background")), Heard::Request("Type continue in the background".into()));
        let paused = Gate { paused: true, ..live() };
        assert_eq!(decide(&paused, &said(7, "resume")), Heard::Resume);
        assert_eq!(decide(&idle, &said(7, "Flick, mute.")), Heard::Mute);
        assert_eq!(decide(&idle, &said(7, "hang up please")), Heard::EndCall);
    }

    #[test]
    fn only_named_mode_needs_the_name() {
        let g = Gate { only_named: true, ..live() };
        assert_eq!(decide(&g, &said(7, "codex compaction will be good as is")), Heard::Ignore);
        assert_eq!(decide(&g, &said(7, "Flick, open notepad")), Heard::Request("open notepad".into()));
        assert_eq!(decide(&g, &said(7, "flick mute")), Heard::Mute);
    }

    #[test]
    fn wake_words_and_filler_do_not_reach_the_model() {
        let g = live();
        assert_eq!(decide(&g, &said(7, "Hey Flick, open Notes please")), Heard::Request("open Notes".into()));
        assert_eq!(decide(&g, &said(7, "Flick, open the")), Heard::Unfinished("open the".into()));
        assert_eq!(decide(&g, &said(7, "Please find README.md now")), Heard::Request("find README.md".into()));
        for filler in ["Flick", "Hey Flick", "Flick, please", "please"] {
            assert_eq!(decide(&g, &said(7, filler)), Heard::Ignore, "{filler}");
        }
    }

    #[test]
    fn named_trailing_words_are_preserved() {
        let g = live();
        assert_eq!(decide(&g, &said(7, "Flick, find a file named now")), Heard::Request("find a file named now".into()));
        assert_eq!(decide(&g, &said(7, "Flick, say please")), Heard::Request("say please".into()));
    }
}
