//! Deciding what Flick may say happened. It never claims more than it saw.

use serde_json::Value;

#[derive(Debug, Clone, PartialEq)]
pub struct Turn {
    pub result: String,
    pub reply: String,
    pub quote: String,
    pub goal: String,
}

/// Reads the model's final JSON. Anything malformed is a partial result that is never replayed.
pub fn parse(raw: &str) -> Result<Turn, String> {
    let trimmed = raw.trim().trim_start_matches("```json").trim_start_matches("```").trim_end_matches("```").trim();
    let v: Value = serde_json::from_str(trimmed).map_err(|_| "The response was incomplete. No action will be repeated automatically.".to_string())?;
    let get = |k: &str| v.get(k).and_then(|x| x.as_str()).map(str::to_string);
    let result = get("result").unwrap_or_default();
    if !["done", "partial", "ask", "retry", "blocked", "ignore"].contains(&result.as_str()) {
        return Err("The response was incomplete. No action will be repeated automatically.".into());
    }
    let reply = get("reply").unwrap_or_default();
    if reply.chars().count() > 60000 {
        return Err("The response was too long.".into());
    }
    Ok(Turn { result, reply, quote: get("quote").unwrap_or_default(), goal: get("goal").unwrap_or_default() })
}

/// Lines in `after` that weren't in `before`.
pub fn new_lines<'a>(before: &str, after: &'a str) -> Vec<&'a str> {
    let old: std::collections::HashSet<&str> = before.lines().map(strip_id).collect();
    after.lines().filter(|l| !old.contains(strip_id(l))).collect()
}

/// What appeared and what went. A thing that only came into or went out of sight did neither: a list that shuffles up
/// after something is deleted must not read as though the things below it were deleted as well.
pub fn changes<'a>(before: &'a str, after: &'a str) -> (Vec<&'a str>, Vec<&'a str>, bool) {
    let (mut new, mut gone) = (new_lines(before, after), new_lines(after, before));
    let bare = |l: &str| strip_id(l).replace("(off-screen)", "").replace("off-screen, ", "").trim_end().to_string();
    let was = new.len();
    new.retain(|n| match gone.iter().position(|g| bare(g) == bare(n)) { Some(i) => { gone.remove(i); false } None => true });
    let moved = new.len() < was;
    (new, gone, moved)
}

/// Element ids change between reads, so lines are compared without them.
fn strip_id(line: &str) -> &str {
    let t = line.trim_start_matches(['+', '-', ' ']);
    if t.starts_with('e') {
        if let Some(sp) = t.find(' ') {
            if t[1..sp].chars().all(|c| c.is_ascii_digit()) {
                return &t[sp + 1..];
            }
        }
    }
    t
}

fn digits_only_change(line: &str, before: &str) -> bool {
    let shape = |s: &str| s.chars().filter(|c| !c.is_ascii_digit()).collect::<String>();
    let s = shape(strip_id(line));
    before.lines().any(|b| shape(strip_id(b)) == s)
}

/// An answer without what nobody will do: nothing here watches, waits or reminds once the answer is given.
pub fn kept_promises(reply: &str) -> String {
    let hollow = regex::Regex::new(r"(?i)\b(?:i|flick)(?:['’]ll| will) (?:\w+ )?(?:(?:let you know|tell you|remind you|notify you|alert you|ping you|message you|update you)\b[^.!?]*\b(?:when|whenever|once|as soon as|if|after|before|in \d+|at \d+|until)\b(?P<rest>[^.!?]*)|(?:keep (?:an eye|watch|check|monitor|look(?:ing)? out)|be watching|watch (?:for|out)|monitor|check back))").unwrap();
    let empty = |s: &str| hollow.captures(s).is_some_and(|c| !c.name("rest").is_some_and(|r| r.as_str().trim_start().to_lowercase().starts_with("you ")));
    if !empty(reply) { return reply.into(); }
    let mut kept = String::new();
    for part in regex::Regex::new(r"(?s).+?[.!?]+(?:\s+|$)|.+$").unwrap().find_iter(reply) { if !empty(part.as_str()) { kept.push_str(part.as_str()); } }
    let kept = kept.trim_end();
    format!("{kept}{}I can’t watch it for you, so please look again yourself.", if kept.is_empty() { "" } else { " " })
}

/// What they asked for is not there, and something else is offered for it. That is theirs to decide. The Mac's twin is STAND_IN in live.py.
pub fn stands_in(reply: &str) -> bool {
    regex::Regex::new(r"(?i)\b(?:nearest|closest|similar|instead)\b|\b(?:has|have|lists?|shows?|there(?:['’]s| is| are)) no (?P<what>\w+)|\b(?:not|isn['’]t|aren['’]t|no longer) (?:listed|available|offered|in stock|on (?:the|this)|in (?:the|this)|here)\b|\b(?:don['’]t|doesn['’]t|can['’]t|couldn['’]t) (?:see|find|offer|list|have)\b").unwrap()
        .captures_iter(reply).any(|c| !c.name("what").is_some_and(|w| ["going", "way", "need", "undo", "charge", "cost", "fee", "refund", "other"].contains(&w.as_str().to_lowercase().as_str())))
}

/// Whether a question only asks for the go-ahead, with everything else in place.
pub fn asks_to_go_on(reply: &str) -> bool {
    regex::Regex::new(r"(?i)\b(?:(?:please )?confirm\b|go ahead|(?:do you |if you )?want me to|shall i|should i|would you like me to|before (?:sending|submitting|booking|ordering|paying|deleting|pressing)|(?:okay|ok|happy|ready) (?:for me )?to (?:send|submit|book|order|press|delete))").unwrap().is_match(reply)
        // "...to the card, which is charged now" asks nothing: only a "which" of their own is a question.
        && !regex::Regex::new(r"(?i)(?:^|[^,\s]\s+|[^,\s])which\b|\bwhich (?:(?:one|of|should|do|did|would|shall)|\w+ (?:should|do|did|would|is it|shall|can|are you))\b|\bwhat (?:is|are|time|day|date|name|size)\b").unwrap().is_match(reply.trim())
        && !stands_in(reply)
}

static NEGATION: &[&str] = &["not ", "n't ", "failed", "error", "unable", "couldn", "cannot", "can't", "denied", "invalid"];

/// For comparing: a line end can be quoted as ⏎, as a line break or as a space.
fn flat(s: &str) -> String { s.replace('⏎', " ").split_whitespace().collect::<Vec<_>>().join(" ").to_lowercase() }

/// The Mac's rule: a result whose wording was already on screen counts only when it sits on
/// a line that is new since the request began. A failure message or a negation containing
/// the same words, a line where only numbers changed, and unrelated new lines never count.
pub fn quote_proves(quote: &str, before: &str, observations: &[String]) -> bool {
    let q = quote.trim();
    if q.chars().count() < 3 {
        return false;
    }
    let ql = flat(q);
    let negated_quote = NEGATION.iter().any(|n| ql.contains(n));
    // History can guide recovery, but the last read must still support the claim.
    // An act result is a diff: only added rows describe the resulting window.
    if let Some(obs) = observations.last() {
        for line in new_lines(before, obs) {
            if line.starts_with("- ") || line.starts_with("did:") || line.starts_with("# focus:")
                || (obs.starts_with("did:") && !line.starts_with("+ ")) { continue; }
            let l = flat(line);
            if !l.contains(&ql) {
                continue;
            }
            if !negated_quote && NEGATION.iter().any(|n| l.contains(n)) {
                continue;
            }
            if digits_only_change(line, before) {
                continue;
            }
            return true;
        }
    }
    false
}

/// A failed step that did nothing at all, so what is on screen is still known. The Mac's `foreground.UNRESOLVED`.
pub fn never_began(text: &str) -> bool {
    static R: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let why = text.split_once(" failed: ").map_or(text, |(_, why)| why);
    R.get_or_init(|| regex::Regex::new(r"(?i)switched to background|is disabled|nothing labelled|is not on screen|no menu item|has no option|takes (?:true or false|a number)|goes from .+ to|unknown (?:key|step|id)|no installed app|doesn't exist|would run, not open|be scrolled into view|a question came up first|needs? the window in front|no steps given|malformed stroke|drew nothing").unwrap())
        .is_match(why.lines().next().unwrap_or(""))
}

#[test]
fn a_step_that_never_began_is_told_from_one_that_may_have() {
    for t in ["did: step 1 failed: Button \"Export\" is disabled. The steps after it did not run.\nNo visible change", "did: pressed Button \"A\"; step 2 failed: no menu item “Export”. The steps after it did not run.", "No installed app is called “Foo”."] {
        assert!(never_began(t), "{t}");
    }
    for t in ["did: step 1 failed: pressed \"Wi-Fi\", but it did not change. The steps after it did not run.", "The person switched to another app after 4 characters, so typing stopped there",
        "did: pressed Button \"Pay is disabled\"; step 2 failed: Edit \"Name\" now says \"Sa\". The steps after it did not run."] {
        assert!(!never_began(t), "{t}");
    }
}

/// Same stall rule as the Mac Recovery loop. Keep bounded fingerprints, never screen text.
#[derive(Default)]
pub struct Recovery {
    recent: std::collections::VecDeque<(u64, String)>,
    stalls: usize,
    pub inspecting: bool,
    pub blocked: bool,
}
impl Recovery {
    pub fn advance(&mut self, view: &str, remaining: &str, acted: bool) -> bool {
        use std::hash::{Hash, Hasher};
        if self.blocked || self.inspecting || view.trim().is_empty() || remaining.trim().is_empty() { return false; }
        let mut hash = std::collections::hash_map::DefaultHasher::new();
        for line in view.lines() { strip_id(line).hash(&mut hash); }
        let key = (hash.finish(), remaining.split_whitespace().collect::<Vec<_>>().join(" ").to_lowercase());
        self.stalls = if self.recent.iter().any(|x| x.0 == key.0) { self.stalls+1 } else { 0 };
        if self.recent.contains(&key) || self.stalls >= 2 {
            self.inspecting = acted;
            return acted;
        }
        if self.recent.len()==32 { self.recent.pop_front(); }
        self.recent.push_back(key);
        true
    }
}

#[test]
fn recovery_follows_progress_then_reads_once() {
    let mut r=Recovery::default();
    for i in 0..101 {
        assert!(r.advance(&format!("e1 Row {i}"), "check next", true));
        assert!(!r.inspecting);
    }
    assert!(r.advance("e99 Row 100","check next",true));
    assert!(r.inspecting);
    assert!(!r.advance("another","more",true));
    let cases: Vec<Vec<(String,String,bool)>> = serde_json::from_str(include_str!("../ci/recovery.json")).unwrap();
    for case in cases {
        let mut cycle=Recovery::default();
        for (view,method,expected) in case {
            assert_eq!(cycle.advance(&view,&method,false),expected);
        }
    }
}

/// The outcome Flick reports, from what the model said and what Flick saw.
/// `mutated` means an act or open step really ran.
pub fn settle(turn: &Turn, mutated: bool, used_tools: bool, before: &str, observations: &[String]) -> &'static str {
    match turn.result.as_str() {
        "partial" => "partial",
        "ask" => "ask",
        "retry" => "retry",
        "blocked" => "blocked",
        _ => {
            let proved = quote_proves(&turn.quote, before, observations);
            if mutated {
                if proved { "verified" } else { "reported" }
            } else if used_tools {
                if proved || observations.last().is_some_and(|o| !turn.quote.trim().is_empty() && flat(o).contains(&flat(&turn.quote))) { "observed" } else { "answer" }
            } else {
                "answer"
            }
        }
    }
}

/// The agent's own words, then what a check left open, as in the Mac's `agent.settle`.
pub fn noted(reply: &str, verdict: &str, gap: &str) -> String {
    let (reply, gap) = (reply.trim(), gap.trim());
    static ADMITS: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    static TASK: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    // The reply already says it didn't work, and why. What a checker makes of that adds nothing.
    let admits = ADMITS.get_or_init(|| regex::Regex::new(r"(?i)\b(?:can.?t|cannot|could ?n.?t|could not|did ?n.?t|did not|won.?t|would ?n.?t|not (?:be )?(?:able|available|possible|finished)|unable|failed|fails|still (?:says|shows|reports|fails)|has ended|no longer|(?:is|are) (?:closed|unavailable|down|offline)|tried to)\b").unwrap());
    // A note written to the assistant is not for the person to read.
    let task = TASK.get_or_init(|| regex::Regex::new(r"(?i)^(?:please )?(?:confirm|verify|check|run|re-?run|re-?read|inspect|look|open|read|take|use|call|make sure|ensure|ask|try|retry|re-?load|wait|continue|resume|press|click|select|find|get|obtain|determine|identify|navigate|scroll|locate|observe|report)\b|\b(?:the (?:user|assistant|agent)|observations?|fresh (?:read|state)|ask (?:if|the|for|whether))\b").unwrap());
    if gap.is_empty() || reply == gap || !reply.is_empty() && (admits.is_match(reply) || task.is_match(gap)) {
        return reply.to_string();
    }
    let label = if verdict == "incomplete" { "Not finished: " } else { "Not confirmed: " };
    if reply.is_empty() { gap.to_string() } else { format!("{reply}\n\n{label}{gap}") }
}

/// A reply that says it did something on the PC when no tool ran.
pub fn claims_action(reply: &str) -> bool {
    let r = reply.to_lowercase();
    ["i opened", "i've opened", "opened ", "i clicked", "clicked ", "i typed", "typed ", "i closed", "closed ", "i sent", "done.", "i've ", "i have "]
        .iter()
        .any(|w| r.starts_with(w) || r.contains(&format!(" {w}")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_strict_json() {
        let t = parse(r#"{"result":"done","reply":"Typed it.","quote":"Hello","goal":"type hello"}"#).unwrap();
        assert_eq!(t.result, "done");
        assert!(parse("Sure! I did it.").is_err());
        assert!(parse(r#"{"result":"great","reply":""}"#).is_err());
    }

    #[test]
    fn the_agents_own_words_survive_the_check() {
        assert_eq!(noted("Wrote the plan.", "incomplete", "No dates."), "Wrote the plan.\n\nNot finished: No dates.");
        let said = "The video didn’t play: the site says it could not be played.";
        assert_eq!(noted(said, "incomplete", "The video is not shown playing."), said);
        assert_eq!(noted("Reloaded the page.", "incomplete", "Check the account and try the available Reload control; ask if the intended account is uncertain."), "Reloaded the page.");
        assert_eq!(noted("Wrote the plan.", "uncertain", "The train times."), "Wrote the plan.\n\nNot confirmed: The train times.");
        assert_eq!(noted("Wrote the plan.", "uncertain", " "), "Wrote the plan.");
    }

    #[test]
    fn only_new_lines_prove_a_result() {
        let before = "e1 Edit \"Text editor\" = \"\"\ne2 Text \"Status: Not complete\"";
        let after = vec!["e7 Edit \"Text editor\" = \"Hello from Flick\"\ne8 Text \"Status: Not complete\"".to_string()];
        assert!(quote_proves("Hello from Flick", before, &after));
        let list = vec!["e7 Edit \"Text editor\" = \"To buy⏎- Milk⏎- Eggs\"".to_string()];
        for q in ["To buy⏎- Milk", "To buy\n- Milk\n- Eggs", "- Milk - Eggs"] { assert!(quote_proves(q, before, &list), "{q}"); }
        // Already on screen before the request: proves nothing.
        assert!(!quote_proves("Not complete", before, &after));
    }

    #[test]
    fn negations_and_number_changes_never_count() {
        let before = "e1 Text \"Items: 3\"";
        let after = vec!["e1 Text \"Items: 4\"\ne2 Text \"Message not sent\"".to_string()];
        assert!(!quote_proves("Items", before, &after));
        assert!(!quote_proves("Message", before, &after));
        assert!(!quote_proves("sent", before, &after));
    }

    #[test]
    fn withdrawn_results_and_action_receipts_are_not_evidence() {
        for last in ["e5 Text Pending", "did: clicked Saved", "did: clicked Save\n- e7 Text Saved\n+ e8 Text Pending",
                     "did: typed Saved\n# focus: Saved", ""] {
            assert!(!quote_proves("Saved", "", &["e1 Text Saved".into(), last.into()]), "{last}");
        }
        assert!(quote_proves("Saved", "", &["did: clicked Save\n+ e9 Text Saved".into()]));
    }

    #[test]
    fn a_list_that_shuffles_up_has_lost_only_what_was_deleted() {
        let before = "e1 Text \"Parcel Fee\"\ne2 Button \"Delete\"\ne3 Text \"Priya\" (off-screen)\ne4 Text \"1 deleted\" (off-screen)";
        let after = "e9 Text \"Priya\"\ne8 Button \"Delete\"\ne7 Text \"2 deleted\" (off-screen)";
        assert_eq!(changes(before, after), (vec!["e7 Text \"2 deleted\" (off-screen)"], vec!["e1 Text \"Parcel Fee\"", "e4 Text \"1 deleted\" (off-screen)"], true));
        assert_eq!(changes("e1 Text \"A\" (off-screen, disabled)", "e1 Text \"A\" (disabled)"), (vec![], vec![], true));
        assert_eq!(changes("e1 CheckBox \"Milk\" (not ticked)", "e1 CheckBox \"Milk\" (ticked)").0.len(), 1);
    }

    #[test]
    fn unverified_changes_are_reported_not_done() {
        let t = Turn { result: "done".into(), reply: "Sent.".into(), quote: "".into(), goal: "".into() };
        assert_eq!(settle(&t, true, true, "", &[]), "reported");
        assert_eq!(settle(&t, false, false, "", &[]), "answer");
        let t2 = Turn { quote: "Saved".into(), ..t.clone() };
        assert_eq!(settle(&t2, true, true, "", &["e1 Text \"Saved\"".into()]), "verified");
        let t3 = Turn { result: "blocked".into(), ..t };
        assert_eq!(settle(&t3, true, true, "", &[]), "blocked");
    }

    #[test]
    fn asking_for_the_go_ahead_is_told_from_asking_which() {
        assert_eq!(kept_promises("You’re on the list. I’ll let you know if a place opens up."), "You’re on the list. I can’t watch it for you, so please look again yourself.");
        assert_eq!(kept_promises("I’ll keep watching for a place."), "I can’t watch it for you, so please look again yourself.");
        for r in ["Saved. $4.50 is left.", "Sign in, and I’ll tell you your balance once you have.", "They will let you know if a place opens up.", "Tell me the number and I’ll finish it."] { assert_eq!(kept_promises(r), r); }
        for r in ["The return request is ready. I stopped before sending it; please confirm if you want me to send it.", "Shall I send it?", "Should I move it from the card ending 4417, which is charged now, to the room bill, and then place the order?"] { assert!(asks_to_go_on(r), "{r}"); }
        for r in ["Please confirm, which account should I use, Alice or Brian?", "Which Joan should I remove, Joan Rao or Joan Lund?", "What time should I book?", "The list has no fitted sheet. The nearest is a flat sheet. Shall I add that and send the order?", "The page needs the code from your phone."] { assert!(!asks_to_go_on(r), "{r}"); }
    }

    #[test]
    fn spots_unbacked_claims() {
        assert!(claims_action("I opened Notepad and typed it."));
        assert!(!claims_action("Paris is the capital of France."));
    }
}
