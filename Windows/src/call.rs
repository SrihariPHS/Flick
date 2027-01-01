//! What a finished phrase from a call is allowed to do. Kept free of Windows so it can be
//! tested anywhere.
//!
//! Every speech event carries the call session it came from. A phrase from an earlier call
//! (one that arrives late, after hang-up or a redial) does nothing at all. While muted only
//! "unmute" gets through, and only when unmuting by voice is on. An approval said aloud only
//! counts for the prompt that was already on screen when the person started speaking.

use std::time::{Duration, Instant};

use crate::text::normalized;
pub mod early;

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
    let words: Vec<String> = normalized(text).split_whitespace().map(str::to_owned).collect();
    let skip = leading_filler_words(&words);
    let c = words.into_iter().skip(skip).collect::<Vec<_>>().join(" ");
    c.trim_end_matches(" please").trim_end_matches(" now").to_string()
}

/// Number of normalized words at the front that are voice-control filler. The loop is
/// intentional: speech commonly repeats a wake word or politeness marker while starting a
/// request, and punctuation has already become whitespace in the normalized form.
fn leading_filler_words(words: &[String]) -> usize {
    let mut skip = 0;
    loop {
        let Some(first) = words.get(skip).map(String::as_str) else { break };
        let amount = match first {
            "hey" | "okay" | "ok" if words.get(skip + 1).map(String::as_str) == Some("flick") => 2,
            "flick" | "please" => 1,
            _ => break,
        };
        skip += amount;
    }
    skip
}

fn word_char(c: char) -> bool {
    c.is_alphanumeric() || c == '\'' || c == '’'
}

/// Removes only voice-control filler while retaining the person's spelling and
/// capitalization in the actual request. File names and search terms can be
/// case-sensitive even though command matching is deliberately lowercase.
fn request_text(text: &str) -> String {
    #[derive(Clone)]
    struct Word {
        start: usize,
        token_start: usize,
        in_token: usize,
        normalized: String,
    }

    let mut tokens = Vec::new();
    let mut token_start = None;
    for (i, c) in text.char_indices() {
        if c.is_whitespace() {
            if let Some(start) = token_start.take() {
                tokens.push((start, i));
            }
        } else if token_start.is_none() {
            token_start = Some(i);
        }
    }
    if let Some(start) = token_start {
        tokens.push((start, text.len()));
    }

    let mut words = Vec::new();
    for &(start, end) in &tokens {
        let mut word_start = None;
        let mut in_token = 0;
        for (offset, c) in text[start..end].char_indices() {
            let i = start + offset;
            if word_char(c) {
                if word_start.is_none() {
                    word_start = Some(i);
                }
            } else if let Some(word) = word_start.take() {
                words.push(Word { start: word, token_start: start, in_token, normalized: normalized(&text[word..i]) });
                in_token += 1;
            }
        }
        if let Some(word) = word_start {
            words.push(Word { start: word, token_start: start, in_token, normalized: normalized(&text[word..end]) });
        }
    }

    let normalized_words: Vec<String> = words.iter().map(|word| word.normalized.clone()).collect();
    let skip = leading_filler_words(&normalized_words);
    let Some(first) = words.get(skip) else { return String::new() };
    let start = if first.in_token == 0 { first.token_start } else { first.start };
    text[start..].trim().to_string()
}

pub fn addressed(text: &str) -> bool {
    let words: Vec<String> = normalized(text).split_whitespace().map(str::to_owned).collect();
    let skip = leading_filler_words(&words);
    words[..skip].iter().any(|word| word == "flick")
}

/// "Open Notepad on the left … actually, stop." The last thing they said takes back the rest. Not where the words may be
/// meant for somebody else: "write to Sam: I'm late, never mind".
fn taken_back(text: &str) -> bool {
    let low = text.to_lowercase();
    if low.split(|c: char| !c.is_alphabetic()).any(|w| matches!(w, "type" | "write" | "say" | "tell" | "text" | "message" | "send" | "reply" | "email" | "note" | "remember" | "search" | "play")) { return false; }
    static STEPS: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    // "Put on Nevermind", and "start it, wait ten seconds, stop", are the request itself.
    if STEPS.get_or_init(|| regex::Regex::new(r"\b(?:put on|listen to|called|named|song|album|playlist)\b|\b(?:wait|after|for) (?:\S+ ){1,3}(?:second|minute|hour)s?\b").unwrap()).is_match(&low) { return false; }
    // Without a pause before it, only what can't be part of the request itself.
    static END: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    if END.get_or_init(|| regex::Regex::new(r"\w.*\b(?:(?:actually|no wait|oh wait|wait no|wait|sorry),? (?:no,? )?(?:stop(?: it| that)?|cancel(?: it| that)?|don['’]t(?: do (?:it|that))?|never ?mind|forget (?:it|that))|never ?mind|forget (?:it|that))[.!]*$").unwrap()).is_match(&low) { return true; }
    let mut parts = low.split(['.', '!', '?', ',', ';', '…', '—']).map(crate::text::normalized).filter(|p| !p.is_empty()).collect::<Vec<_>>();
    let Some(mut last) = parts.pop().filter(|_| !parts.is_empty()) else { return false };
    while let Some(rest) = ["actually ", "no ", "wait ", "oh ", "sorry ", "okay ", "ok "].iter().find_map(|w| last.strip_prefix(w)) { last = rest.to_string(); }
    matches!(last.as_str(), "stop" | "stop it" | "stop that" | "cancel" | "cancel that" | "never mind" | "nevermind" | "forget it" | "forget that" | "don't" | "don't do that" | "do not do that")
}
#[test]
fn what_they_take_back_at_the_end_is_not_begun() {
    for s in ["open notepad on the left … … actually stop", "Open Notepad on the right. Never mind.", "open notepad on the left and … … stop", "Delete the old file, no wait, cancel that", "open notepad on the left actually stop", "open the calculator never mind"] { assert!(taken_back(s), "{s}"); }
    for s in ["stop", "open notepad", "Open the file called stop", "open notepad and stop the music", "Text Sam I'm late, never mind", "play music, then stop", "Write: wait, stop.", "Put on Nevermind.", "Find my Netflix subscription and cancel that.", "Find the dentist appointment, and cancel that.", "Start the recording, wait ten seconds, stop.", "Show me how to cancel that."] { assert!(!taken_back(s), "{s}"); }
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
    if taken_back(p.text) { return Heard::Stop; }
    match cmd.as_str() {
        "mute" | "mute yourself" => return Heard::Mute,
        "hang up" | "end call" | "end the call" | "goodbye" => return Heard::EndCall,
        // A final transcript can arrive just after the task finished. Never
        // start a new task or append this to a half-finished sentence.
        "stop" | "stop it" | "stop that" | "stop the task" | "no stop" | "cancel" | "cancel that" | "never mind" => return Heard::Stop,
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
    // Remove only the wake word. Trailing words may be part of a filename,
    // title, quote, or other target, so the user's content stays intact.
    let request = request_text(p.text);
    if request.is_empty() || matches!(normalized(&request).as_str(), "please" | "now") {
        Heard::Ignore
    } else {
        Heard::Request(request)
    }
}

/// Only the latest words belong in a live caption. Like the Mac, don't put
/// private details on screen. This never changes the words sent to the agent.
pub fn caption(text: &str, private: bool) -> String {
    static SENSITIVE: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    if text.is_empty() { return String::new(); }
    let sensitive = SENSITIVE.get_or_init(|| regex::Regex::new(
        r"(?i)https?://|@|[a-z]:\\|\b(password|passcode|secret|api.?key|token|pin|credential|otp|bank|card number|address|social security|private key|recovery code)\b|[0-9]{6}|\b(?:type|enter|paste|code) (?:is )?[0-9]{4}|[a-z0-9_-]{32,}"
    ).unwrap());
    let subject = text.to_lowercase().replace("address bar", "").replace("token count", "").replace("pin this app", "");
    if private || sensitive.is_match(&subject) { return "Speech detected".into(); }
    let start = text.char_indices().rev().nth(79).map_or(0, |(i, _)| i);
    text[start..].into()
}

/// Whether the final words ask for the same thing as the early ones: only capitals, the marks of a sentence and
/// sounds of thinking differ. Words that are to be written down have to be the same to the letter.
pub fn same_request(early: &str, last: &str) -> bool {
    static WRITES: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let writes = WRITES.get_or_init(|| regex::Regex::new(r"(?i)\b(?:types?|write|say|saying|says|dictate|enter|reply|respond|answer|message|text|e-?mail|tell|post|tweet|comment|caption|name|named|rename|call|called|title|titled|note|remind|add|paste|fill|put|insert|append|replace|spell|exactly|literally)\b").unwrap());
    if writes.is_match(early) || writes.is_match(last) {
        let end = |s: &str| s.trim().trim_end_matches('.').to_string();
        return !end(early).is_empty() && end(early) == end(last);
    }
    // A mark inside a word, or one that no sentence needs, is part of what was said: C#, 1.5, -5, me@x.com.
    let words = |s: &str| -> Vec<String> {
        s.replace('’', "'").split_whitespace()
            .map(|w| w.trim_matches(|c: char| ".,;:?!…\"'“”‘()–—".contains(c)))
            .filter(|w| !w.is_empty() && !matches!(w.to_lowercase().as_str(), "um" | "uh" | "erm" | "hmm" | "-"))
            .map(str::to_lowercase).collect()
    };
    let e = words(early);
    !e.is_empty() && e == words(last)
}

/// What was said while Flick was muted stays unheard, also when it is unmuted before the words are made out.
#[derive(Default)]
pub struct Unheard {
    /// When a phrase that began while muted was last heard going on.
    phrase: Option<Instant>,
    unmuted: Option<Instant>,
}
impl Unheard {
    /// No words of someone who starts to speak come sooner than this after they unmute.
    const SOONEST: Duration = Duration::from_millis(250);
    /// Words that come after a gap like this are another phrase.
    const GAP: Duration = Duration::from_secs(2);
    /// How long the words of a phrase can take once it is over.
    const LATEST: Duration = Duration::from_secs(3);

    pub fn unmuted(&mut self, now: Instant) {
        self.unmuted = Some(now);
    }
    /// Words of a phrase that goes on. `fresh` is whether they are the first of it. Returns whether to leave them out.
    pub fn hearing(&mut self, muted: bool, fresh: bool, now: Instant) -> bool {
        let goes_on = self.phrase.is_some_and(|t| now - t < Self::GAP);
        let too_soon = fresh && self.unmuted.is_some_and(|t| now - t < Self::SOONEST);
        self.phrase = (muted || goes_on || too_soon).then_some(now);
        self.phrase.is_some()
    }
    /// The phrase is over. `fresh` is whether none of its words came before. Returns whether to leave it out.
    pub fn over(&mut self, muted: bool, fresh: bool, now: Instant) -> bool {
        let began = self.phrase.take().is_some();
        // While muted, `decide` lets nothing but “unmute” through.
        !muted && (began || fresh && self.unmuted.is_some_and(|t| now - t < Self::LATEST))
    }
    pub fn going(&self) -> bool {
        self.phrase.is_some()
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn early_and_final_words_are_the_same_request() {
        use super::same_request as same;
        for (a, b) in [("open notepad", "Open Notepad."), ("what's the time", "What’s the time?"), ("open notepad and close paint", "Open Notepad and, um, close Paint."), ("type Hello", "type Hello."), ("read “the plan”", "read the plan"), ("open me@x.com", "Open me@x.com.")] { assert!(same(a, b), "{a} / {b}"); }
        for (a, b) in [("open notepad", "open notepad plus plus"), ("set it to 5", "set it to 50"), ("set it to 1.5", "set it to 15"), ("set it to 5", "set it to -5"), ("delete it", "don't delete it"), ("open the first", "open the last"), ("", ""), ("um", "um"), ("send it to ben", "send it to jen"),
            ("search for C", "Search for C#"), ("search for C", "search for C++"), ("find the nearest pediatric", "Find the nearest pediatric ER"), ("Type exactly Help", "Type exactly Help please"), ("type dear sam how are you", "Type Dear Sam, how are you?"), ("rename it to plan", "rename it to Plan"), ("open report", "open report & notes"), ("open the file", "open the *file")] { assert!(!same(a, b), "{a} / {b}"); }
    }

    use super::*;

    #[test]
    fn what_was_said_while_muted_stays_unheard() {
        let t = Instant::now();
        let ms = |n| t + Duration::from_millis(n);
        // Unmuted by hand before the phrase is made out.
        let mut u = Unheard::default();
        assert!(u.hearing(true, true, ms(0)));
        u.unmuted(ms(300));
        assert!(u.hearing(false, true, ms(500)) && u.going());
        assert!(u.over(false, true, ms(900)));
        // The next one counts, however soon it follows.
        assert!(!u.hearing(false, true, ms(1000)) && !u.over(false, false, ms(1500)));
        // Its words were not there yet when they unmuted.
        let mut u = Unheard::default();
        u.unmuted(ms(0));
        assert!(u.hearing(false, true, ms(100)) && u.over(false, true, ms(700)));
        let mut u = Unheard::default();
        u.unmuted(ms(0));
        assert!(u.over(false, true, ms(700)), "only the finished phrase came");
        // Someone who unmutes and then speaks is heard.
        let mut u = Unheard::default();
        u.unmuted(ms(0));
        assert!(!u.hearing(false, true, ms(400)) && !u.hearing(false, false, ms(600)) && !u.over(false, false, ms(1200)));
        // A noise while muted that never became a phrase doesn't cost the next one.
        let mut u = Unheard::default();
        u.hearing(true, true, ms(0));
        u.unmuted(ms(100));
        assert!(!u.hearing(false, true, ms(2600)) && !u.over(false, false, ms(3000)));
        // Muted all along: “unmute” still has to get through.
        let mut u = Unheard::default();
        assert!(u.hearing(true, true, ms(0)) && !u.over(true, true, ms(400)));
    }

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
    fn captions_keep_the_newest_words_and_hide_sensitive_speech() {
        assert_eq!(caption("hello", true), "Speech detected");
        for normal in ["click the address bar", "pin this app", "open the 2026 report", "token count"] {
            assert_eq!(caption(normal, false), normal);
        }
        for words in ["the passcode is", "open https://example.org", "type 1945", "enter 1234", "my PIN is 42", "home address", "a@b", r"open C:\Notes"] {
            assert_eq!(caption(words, false), "Speech detected");
        }
        let tail = caption(&format!("{} done", "é".repeat(100)), false);
        assert!(tail.ends_with(" done") && tail.chars().count() == 80);
    }

    #[test]
    fn controls_follow_the_task() {
        let idle = live();
        // A task can finish while the recognizer is settling. A late stop must never become a new request.
        assert_eq!(decide(&idle, &said(7, "stop")), Heard::Stop);
        for words in ["Flick, stop it.", "No, stop.", "cancel that", "please stop now"] {
            assert_eq!(decide(&Gate { busy: true, ..live() }, &said(7, words)), Heard::Stop);
        }
        assert_eq!(decide(&idle, &said(7, "type stop now")), Heard::Request("type stop now".into()));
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
        assert_eq!(decide(&g, &said(7, "Please, Flick, open notepad")), Heard::Request("open notepad".into()));
        assert_eq!(decide(&g, &said(7, "Please open notepad")), Heard::Ignore);
        assert_eq!(decide(&g, &said(7, "flick mute")), Heard::Mute);
    }

    #[test]
    fn wake_words_and_filler_do_not_reach_the_model() {
        let g = live();
        assert_eq!(decide(&g, &said(7, "Hey Flick, open Notes please")), Heard::Request("open Notes please".into()));
        assert_eq!(decide(&g, &said(7, "Flick, open the")), Heard::Unfinished("open the".into()));
        assert_eq!(decide(&g, &said(7, "Please find README.md now")), Heard::Request("find README.md now".into()));
        for spoken in ["Flick, please open Notes", "Please, Flick, open Notes", "Hey Flick, okay Flick, open Notes", "Flick,please open Notes", "Flick,please,open Notes"] {
            assert_eq!(decide(&g, &said(7, spoken)), Heard::Request("open Notes".into()), "{spoken}");
        }
        assert_eq!(decide(&g, &said(7, "Please, Flick, mute")), Heard::Mute);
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
