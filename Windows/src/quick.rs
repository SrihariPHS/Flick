//! Whether what the PC shows is proof enough that the step meant to be the last one worked, for steps that don't show it
//! by themselves: a shortcut, a scroll, a web page. Then nobody waits for the model to look again and say so.
//! When it can't tell, it says no, and the model goes on as it always did.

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

/// A web page is up, is the page and not an error or still on its way, and was all they asked for.
fn page_is_up(request: &str, address: &str, seen: &str) -> bool {
    let rows = seen.lines().filter(|l| l.trim_start().starts_with('e')).count();
    let title = seen.lines().find_map(|l| l.strip_prefix("# window \"")).and_then(|l| l.rsplit_once('"')).map(|l| l.0.to_lowercase()).unwrap_or_default();
    let site = |s: &str| s.split("://").last().unwrap_or("").trim_start_matches("www.").split(['/', '?', '#', ' ']).next().unwrap_or("").to_lowercase();
    // While a page loads, its tab is called by its address.
    let coming = title.is_empty() || ["new tab", "untitled", "about:blank", "loading"].iter().any(|t| title.starts_with(t)) || site(&title) == site(address);
    rows >= 12 && !coming && !more_to_do(request) && !bad_page(&title) && !(seen.len() < 4000 && bad_page(seen))
}

/// A step that only changes how much, or which part, of a page is seen.
fn moves_view(step: &Value) -> bool {
    static KEYS: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let keys = KEYS.get_or_init(|| regex::Regex::new(r"(?i)^(?:(?:ctrl\+(?:shift\+)?(?:\+|=|-|0|plus|minus))|page ?(?:up|down)|pgup|pgdn|home|end)$").unwrap());
    step.as_object().is_some_and(|o| o.len() == 1 || o.len() == 2 && o.contains_key("scroll"))
        && (step["scroll"].is_string() && step["dy"].is_number() || step["key"].as_str().is_some_and(|k| keys.is_match(k))
            || step["menu"].as_str().is_some_and(|m| m.to_lowercase().starts_with("view >") && m.to_lowercase().contains("zoom")))
}

/// Whether the call the model meant to be the last did what was asked, judged by what is there now.
pub fn shows(request: &str, native: &str, args: &Value, reply: &str, seen: &str) -> bool {
    match native {
        "open" => page_is_up(request, args["path"].as_str().unwrap_or(""), seen),
        // The app took the keys. Looking for proof of a scroll or a zoom in the words of a page finds none.
        "act" => reply.starts_with("did: ") && !reply.contains(" failed") && !reply.contains("steps ran, because") && !reply.contains("new window opened")
            && args["steps"].as_array().is_some_and(|s| !s.is_empty() && s.iter().all(moves_view)),
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn a_page_that_is_all_they_asked_for_is_the_end_and_one_with_work_on_it_is_not() {
        let page = |title: &str| format!("# window \"{title}\" (Edge)\n{}", (1..40).map(|i| format!("e{i} Button \"b{i}\"\n")).collect::<String>());
        let up = |request: &str, title: &str| shows(request, "open", &json!({"path": "https://www.example.com/map"}), "", &page(title));
        for request in ["take me to the opera house", "open the opera house website", "go to example.com", "bring up the map"] {
            assert!(up(request, "Sydney Opera House - Maps"), "{request}");
        }
        for request in ["play a video about ties", "find the cheapest flight and book it", "log in to my bank", "open the form and fill it in", "go there then print it"] {
            assert!(!up(request, "Sydney Opera House - Maps"), "{request}");
        }
        for title in ["404 Not Found", "Just a moment...", "New tab", "", "example.com", "example.com/map and 1 more page", "www.example.com", "Privacy error"] {
            assert!(!up("take me to the opera house", title), "{title}");
        }
        assert!(!shows("go to example.com", "open", &json!({"path": "https://example.com"}), "", "# window \"Example\" (Edge)\ne1 Button \"Back\""));
    }

    #[test]
    fn a_scroll_or_a_zoom_needs_no_second_look_and_other_keys_do() {
        let act = |steps: Value, reply: &str| shows("do it", "act", &json!({"steps": steps}), reply, "");
        for steps in [json!([{"key": "ctrl++"}]), json!([{"key": "PageDown"}]), json!([{"scroll": "e4", "dy": 600}]), json!([{"key": "end"}, {"key": "Page Up"}])] {
            assert!(act(steps.clone(), "did: pressed keys\nNo visible change"), "{steps}");
        }
        for steps in [json!([{"key": "ctrl+s"}]), json!([{"key": "enter"}]), json!([{"key": "end"}, {"type": "x"}]), json!([]), json!([{"scroll": "e4"}])] {
            assert!(!act(steps.clone(), "did: pressed keys\nNo visible change"), "{steps}");
        }
        assert!(!act(json!([{"key": "end"}]), "did: step 1 failed: no window"));
    }
}
