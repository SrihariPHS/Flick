//! Local commands are matched only against the user's complete request.
pub fn navigation(s: &str) -> Option<&'static str> {
    Some(
        match spoken(s).as_str() {
            "go back" | "previous page" => "alt+left",
            "go forward" | "next page" => "alt+right",
            "refresh this page" | "reload this page" => "ctrl+r",
            "reopen last tab" | "reopen the last tab" => "ctrl+shift+t",
            "scroll down" | "page down" | "go down" | "scroll down a bit" | "go down a bit" | "scroll down more" | "scroll" => "pagedown",
            "scroll up" | "page up" | "go up" | "scroll up a bit" | "go up a bit" | "scroll up more" => "pageup",
            "go to the top" | "scroll to the top" => "ctrl+home",
            "go to the bottom" | "scroll to the bottom" => "ctrl+end",
            "go to the next desktop" | "go to next desktop" | "next desktop" | "go to the next space" | "go to next space" | "next space" => "ctrl+win+right",
            "go to the previous desktop" | "previous desktop" | "go to the previous space" | "previous space" => "ctrl+win+left",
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

/// The request without the small words around it: “No, I mean go up”, “okay, go down please”.
fn spoken(s: &str) -> String {
    let lower = s.to_lowercase();
    let mut words: Vec<&str> = lower.split(|c: char| !c.is_alphanumeric() && c != '\'').filter(|w| !w.is_empty() && !matches!(*w, "um" | "umm" | "uh" | "like")).collect();
    loop {
        if words.starts_with(&["i", "mean"]) || words.starts_with(&["can", "you"]) || words.starts_with(&["could", "you"]) { words.drain(..2); }
        else if words.len() > 1 && matches!(words[0], "no" | "nice" | "great" | "perfect" | "actually" | "now" | "please" | "okay" | "ok" | "so" | "yeah" | "yo" | "hey") { words.remove(0); }
        else if words.ends_with(&["i", "mean"]) || words.ends_with(&["for", "me"]) { words.truncate(words.len() - 2); }
        else if words.len() > 1 && matches!(words[words.len() - 1], "please" | "now" | "thanks") { words.pop(); }
        else { return words.join(" "); }
    }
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

pub fn move_behind(s: &str) -> bool {
    let words = s.trim().trim_end_matches(['.', '!', '?']).to_ascii_lowercase();
    let words = words.strip_prefix("can you ").or_else(|| words.strip_prefix("could you ")).unwrap_or(&words);
    matches!(words.trim_start_matches("please "), "continue in the background" | "keep working in the background"
        | "work in the background" | "do it in the background" | "move this to the background"
        | "move to the background" | "go to the background" | "run in the background")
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
        for (said, keys) in [("Go down", "pagedown"), ("Okay, go down.", "pagedown"), ("No, I mean go up. I mean", "pageup"), ("Can you scroll down please?", "pagedown"), ("Go to like the next space", "ctrl+win+right")] {
            assert_eq!(navigation(said), Some(keys), "{said}");
            #[cfg(windows)]
            assert!(crate::desktop::parse_keys(keys).is_ok(), "{keys}");
        }
        for said in ["go down to the shops", "no", "please", "", "I mean", "scroll down and press buy"] { assert_eq!(navigation(said), None, "{said}"); }
        assert_eq!(
            dictation("type Hey comma Jo full stop new line Thanks"),
            "type Hey, Jo.\nThanks"
        );
        assert_eq!(dictation("explain a comma"), "explain a comma");
        assert!(move_behind("Can you continue in the background?"));
        assert!(!move_behind("Do not work in the background"));
        assert!(!move_behind("type work in the background"));
        assert!(background("In the background, read Notes"));
        assert!(!background("change the background colour"));
    }
}

#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct Routine {
    pub name: String,
    pub apps: Vec<String>,
}
impl Routine {
    pub fn parse(s: &str) -> Option<Self> {
        let lower = s.to_ascii_lowercase();
        let body = lower
            .trim_end_matches(['.', '!'])
            .strip_prefix("save shortcut called ")?;
        let (name, steps) = body.split_once(" to ")?;
        let valid = |v: &str| {
            !v.is_empty()
                && v.len() <= 64
                && v.chars().all(|c| c.is_alphanumeric() || " -+".contains(c))
        };
        if !valid(name.trim()) {
            return None;
        }
        let apps = steps
            .split(" and ")
            .map(|part| {
                let app = part.trim().strip_prefix("open ")?.trim();
                valid(app).then(|| app.to_string())
            })
            .collect::<Option<Vec<_>>>()?;
        (apps.len() <= 6).then(|| Self {
            name: name.trim().into(),
            apps,
        })
    }
    pub fn command(&self) -> String {
        format!(
            "Save shortcut called {} to open {}",
            self.name,
            self.apps.join(" and open ")
        )
    }
}
#[test]
fn launch_only() {
    let r =
        Routine::parse("Save shortcut called Morning to open Notepad and open YouTube.").unwrap();
    assert_eq!(r.apps, ["notepad", "youtube"]);
    assert_eq!(Routine::parse(&r.command()).unwrap(), r);
    for bad in [
        "open C:\\app",
        "open x; echo",
        "open Notes and send",
        "open a and open b and open c and open d and open e and open f and open g",
    ] {
        assert!(Routine::parse(&format!("Save shortcut called test to {bad}")).is_none());
    }
}
