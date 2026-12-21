//! Local commands are matched only against the user's complete request.
pub fn navigation(s: &str) -> Option<&'static str> {
    Some(
        match s
            .trim_end_matches(['.', '!', '?'])
            .to_ascii_lowercase()
            .as_str()
        {
            "go back" | "previous page" => "alt+left",
            "go forward" | "next page" => "alt+right",
            "refresh this page" | "reload this page" => "ctrl+r",
            "reopen last tab" | "reopen the last tab" => "ctrl+shift+t",
            "scroll down" | "page down" => "pagedown",
            "scroll up" | "page up" => "pageup",
            "go to the top" | "scroll to the top" => "ctrl+home",
            "go to the bottom" | "scroll to the bottom" => "ctrl+end",
            "zoom in" => "ctrl+plus",
            "zoom out" => "ctrl+minus",
            "actual size" | "reset zoom" => "ctrl+0",
            "go to the next tab" | "next tab" => "ctrl+tab",
            "previous tab" => "ctrl+shift+tab",
            "find on this page" | "find on page" => "ctrl+f",
            _ => return None,
        },
    )
}

pub fn dictation(s: &str) -> String {
    let Some((verb, body)) = s.split_once(' ') else {
        return s.into();
    };
    if !matches!(
        verb.to_ascii_lowercase().as_str(),
        "type" | "dictate" | "write"
    ) {
        return s.into();
    }
    let mut out = String::from(verb);
    let mut words = body.split_whitespace().peekable();
    while let Some(word) = words.next() {
        let next = words
            .peek()
            .map(|v| v.to_ascii_lowercase())
            .unwrap_or_default();
        let mark = match (word.to_ascii_lowercase().as_str(), next.as_str()) {
            ("comma", _) => Some((",", false)),
            ("full", "stop") => Some((".", true)),
            ("question", "mark") => Some(("?", true)),
            ("exclamation", "mark") => Some(("!", true)),
            ("new", "line") => Some(("\n", true)),
            ("new", "paragraph") => Some(("\n\n", true)),
            _ => None,
        };
        if let Some((m, pair)) = mark {
            if pair {
                words.next();
            }
            out.push_str(m);
        } else {
            if !out.ends_with('\n') {
                out.push(' ');
            }
            out.push_str(word);
        }
    }
    out
}

pub fn background(s: &str) -> bool {
    let s = s.to_ascii_lowercase();
    s.starts_with("in the background, ")
        || s.starts_with("in the background ")
        || s.starts_with("background: ")
        || s.trim_end_matches('.').ends_with(" in the background")
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn explicit_only() {
        assert_eq!(navigation("Next tab."), Some("ctrl+tab"));
        assert_eq!(navigation("type next tab"), None);
        assert_eq!(
            dictation("type Hey comma Jo full stop new line Thanks"),
            "type Hey, Jo.\nThanks"
        );
        assert_eq!(dictation("explain a comma"), "explain a comma");
        assert!(background("In the background, read Notes"));
        assert!(!background("change the background colour"));
    }
}
