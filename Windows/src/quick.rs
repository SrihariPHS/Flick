//! Ending a job as soon as the last step is seen to have worked. The model says with that step what the person is to
//! read; this decides whether what the PC shows is proof enough, so that no further turn has to be waited for.
//! When it can't tell, it says no, and the job goes on as it always did.

use serde_json::Value;

/// Words that mean there is still something to do or find out on a page once it is up.
fn more_to_do(request: &str) -> bool {
    static ON: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    ON.get_or_init(|| regex::Regex::new(r"(?i)\b(?:book(?:\s+(?:me|us|a|an|the|it|that|this))?\b|buy|order|reserve|purchase|sign (?:up|in)|log ?in|fill|apply|pay|play|watch|listen|download|compare|cheap\w*|post|send|reply|tell me|let me know|read (?:me|out)|summari[sz]e|check (?:if|whether)|find out|how (?:much|many|long|far|old)|and then|then)\b").unwrap()).is_match(request)
}

fn bad_page(text: &str) -> bool {
    static BAD: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    BAD.get_or_init(|| regex::Regex::new(r"(?i)\b(?:404|403|50[0-4])\b|not found|access denied|can['’]?t (?:be reached|reach|open|find|connect)|cannot (?:be reached|open|find)|no internet|(?:are|not) (?:you )?(?:a )?(?:human|robot)|unusual traffic|just a moment|privacy error|failed to open|problem (?:loading|repeatedly)|took too long").unwrap()).is_match(text)
}

/// Whether the words may be said at all on the strength of one step: it was no question, and nothing asks them anything.
pub fn may(request: &str, words: &str) -> bool {
    !words.trim().is_empty() && !words.trim_end().ends_with('?') && !crate::prompts::wants_answer(request)
}

/// An app, file, folder or page was opened. `seen` is what Windows reports of it now.
pub fn opened(request: &str, path: &str, seen: &str) -> bool {
    let rows = seen.lines().filter(|l| l.trim_start().starts_with('e')).count();
    if ["http://", "https://", "www."].iter().any(|p| path.to_lowercase().starts_with(p)) {
        let title = seen.lines().find(|l| l.starts_with("# window ")).unwrap_or("");
        return rows >= 12 && !more_to_do(request) && !bad_page(title) && !(seen.len() < 4000 && bad_page(seen));
    }
    // Settings is where a change is made, seldom what was asked for.
    !path.starts_with("ms-settings:") && rows >= 1 && !more_to_do(request)
}

/// A step that only changes how much, or which part, of a page is seen.
pub fn moves_view(step: &Value) -> bool {
    static KEYS: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let keys = KEYS.get_or_init(|| regex::Regex::new(r"(?i)^(?:(?:ctrl\+(?:shift\+)?(?:\+|=|-|0|plus|minus))|page ?(?:up|down)|pgup|pgdn|home|end)$").unwrap());
    step.as_object().is_some_and(|o| o.len() == 1 || o.len() == 2 && o.contains_key("scroll"))
        && (step["scroll"].is_string() && step["dy"].is_number() || step["key"].as_str().is_some_and(|k| keys.is_match(k))
            || step["menu"].as_str().is_some_and(|m| m.to_lowercase().starts_with("view >") && m.to_lowercase().contains("zoom")))
}

/// The payment page is the end of a booking: the card is theirs to enter, so there is nothing left to do or to check.
pub fn at_till(seen: &str) -> bool {
    static CARD: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    CARD.get_or_init(|| regex::Regex::new(r#"(?im)^\s*e\d+ (?:Edit|ComboBox) "[^"]*\b(?:card number|credit card|debit card)\b"#).unwrap()).is_match(seen)
}

/// A link was pressed and the window is now called what the link was: it led where it said.
pub fn arrived(steps: &[Value], labels: &std::collections::HashMap<String, (String, String)>, seen: &str) -> bool {
    let Some(aim) = steps.last().and_then(|s| s["click"].as_str()) else { return false };
    let link = labels.get(aim).map(|l| (l.0.as_str(), l.1.as_str())).or_else(|| labels.values().find(|l| l.1 == aim).map(|l| (l.0.as_str(), l.1.as_str())));
    let Some(("Hyperlink", label)) = link else { return false };
    let flat = |t: &str| t.to_lowercase().split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).collect::<Vec<_>>().join(" ");
    let words = flat(label).split(' ').take(5).collect::<Vec<_>>().join(" ");
    let title = seen.lines().find(|l| l.starts_with("# window ")).unwrap_or("");
    words.len() > 7 && flat(title).contains(&words) && !bad_page(title)
}

/// Steps ran in a window. Only what can be read back counts: everything typed or put in a field is on the screen.
pub fn done_steps(steps: &[Value], said: &str, seen: &str) -> bool {
    if said.contains("NOT DONE YET") { return false; }
    // The app took the keys. Looking for proof of a scroll or a zoom in the words of a page takes a minute and finds none.
    if !steps.is_empty() && steps.iter().all(moves_view) { return true; }
    // A line break is shown as ⏎ inside a value, and a typed tab may have moved on to the next field.
    let flat = |t: &str| t.to_lowercase().split(|c: char| c.is_whitespace() || c == '⏎').filter(|w| !w.is_empty()).collect::<Vec<_>>().join(" ");
    let shown = flat(seen);
    let put: Vec<String> = steps.iter().filter_map(|s| s["type"].as_str().or_else(|| s["value"].as_str())).flat_map(|t| t.split(['\n', '\t'])).map(flat).filter(|t| !t.is_empty()).collect();
    !put.is_empty() && put.iter().all(|t| shown.contains(t.as_str()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn a_page_that_is_all_they_asked_for_ends_the_job_and_one_with_work_on_it_does_not() {
        let page = format!("# window \"Sydney Opera House - Maps\" (Edge)\n{}", (1..40).map(|i| format!("e{i} Button \"b{i}\"\n")).collect::<String>());
        assert!(may("take me to the opera house", "Here’s the way."));
        assert!(opened("take me to the opera house", "https://maps.example/x", &page));
        assert!(!opened("play a video about ties", "https://a.example", &page), "results are not the video playing");
        assert!(!opened("find the cheapest flight and book it", "https://a.example", &page));
        assert!(!opened("take me to the opera house", "https://a.example", &page.replace("Sydney Opera House - Maps", "404 Not Found")));
        assert!(!may("what is on at the opera house", "Here.") && !may("open maps", "Which one?"));
    }

    #[test]
    fn a_link_that_opened_its_page_and_a_payment_page_are_both_the_end() {
        let labels = std::collections::HashMap::from([("e4".to_string(), ("Hyperlink".to_string(), "How to tie a tie 3 minutes".to_string()))]);
        assert!(arrived(&[json!({"click": "e4"})], &labels, "# window \"How to tie a tie - YouTube\" (Edge)"));
        assert!(!arrived(&[json!({"click": "e4"})], &labels, "# window \"how to tie a bow - YouTube\" (Edge)"));
        assert!(at_till("e9 Edit \"Card number\" = \"\""));
        assert!(!at_till("e9 Text \"We accept credit card payments\""));
    }

    #[test]
    fn typing_is_proved_by_what_the_window_holds() {
        let steps = [json!({"key": "ctrl+n"}), json!({"type": "apples\nbananas"})];
        assert!(done_steps(&steps, "did: typed", "e1 Document \"Text editor\" = \"apples⏎bananas\""));
        assert!(!done_steps(&steps, "did: typed", "e1 Document \"Text editor\" = \"apples\""));
        assert!(!done_steps(&[json!({"click": "e1"})], "did: clicked", "anything"));
        assert!(done_steps(&[json!({"key": "ctrl++"}), json!({"scroll": "e4", "dy": 600})], "did: pressed", ""));
        assert!(!done_steps(&steps, "NOT DONE YET: 1 of 2", "apples bananas"));
    }
}
