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

static NEGATION: &[&str] = &["not ", "n't ", "failed", "error", "unable", "couldn", "cannot", "can't", "denied", "invalid"];

/// The Mac's rule: a result whose wording was already on screen counts only when it sits on
/// a line that is new since the request began. A failure message or a negation containing
/// the same words, a line where only numbers changed, and unrelated new lines never count.
pub fn quote_proves(quote: &str, before: &str, observations: &[String]) -> bool {
    let q = quote.trim();
    if q.chars().count() < 3 {
        return false;
    }
    let ql = q.to_lowercase();
    let negated_quote = NEGATION.iter().any(|n| ql.contains(n));
    for obs in observations.iter().rev() {
        for line in new_lines(before, obs) {
            let l = line.to_lowercase();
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
                if proved || observations.iter().any(|o| !turn.quote.is_empty() && o.contains(turn.quote.trim())) { "observed" } else { "answer" }
            } else {
                "answer"
            }
        }
    }
}

/// The agent's own words, then what a check left open, as in the Mac's `agent.settle`.
pub fn noted(reply: &str, verdict: &str, gap: &str) -> String {
    let (reply, gap) = (reply.trim(), gap.trim());
    if gap.is_empty() || reply == gap {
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
        assert_eq!(noted("Wrote the plan.", "uncertain", "The train times."), "Wrote the plan.\n\nNot confirmed: The train times.");
        assert_eq!(noted("Wrote the plan.", "uncertain", " "), "Wrote the plan.");
    }

    #[test]
    fn only_new_lines_prove_a_result() {
        let before = "e1 Edit \"Text editor\" = \"\"\ne2 Text \"Status: Not complete\"";
        let after = vec!["e7 Edit \"Text editor\" = \"Hello from Flick\"\ne8 Text \"Status: Not complete\"".to_string()];
        assert!(quote_proves("Hello from Flick", before, &after));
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
    fn spots_unbacked_claims() {
        assert!(claims_action("I opened Notepad and typed it."));
        assert!(!claims_action("Paris is the capital of France."));
    }
}
