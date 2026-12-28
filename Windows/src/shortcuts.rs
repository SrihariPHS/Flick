//! Local commands are matched only against the user's complete request.
/// Replies that need no model. `typed` enables the deliberately small noise and praise set.
pub fn hello(s: &str, typed: bool) -> Option<&'static str> {
    let said = s.trim().trim_end_matches(['.', '!', '?', '…']).trim();
    if said.is_empty() || said.chars().count() > 60 {
        return None;
    }
    let mut lower = said.to_ascii_lowercase();
    for prefix in ["please ", "can you "] {
        if let Some(rest) = lower.strip_prefix(prefix) {
            lower = rest.to_string();
            break;
        }
    }
    let words = lower.split_whitespace().collect::<Vec<_>>();
    let only = |set: &[&str]| words.iter().all(|w| set.contains(w));
    let praise = [
        "lol",
        "haha",
        "hehe",
        "wow",
        "omg",
        "nice",
        "cool",
        "great",
        "awesome",
        "amazing",
        "perfect",
        "sweet",
        "legend",
        "excellent",
    ];
    let praise_tail = [
        "one", "work", "job", "done", "it", "you", "this", "a", "legend",
    ];
    let is_praise = !words.is_empty()
        && praise.contains(&words[0])
        && words.len() <= 3
        && words[1..].iter().all(|w| praise_tail.contains(w));
    if typed && (only(&["h", "hm", "hmm", "um", "uh", "er", "erm", "eh", "ah", "oh"]) || is_praise)
    {
        return Some(if is_praise {
            "Glad to help! What’s next?"
        } else {
            "I didn’t catch that. What do you need?"
        });
    }
    let greeting = lower
        .strip_suffix(" there")
        .or_else(|| lower.strip_suffix(" again"))
        .unwrap_or(&lower);
    let compact = greeting.replace([',', ' '], "");
    if [
        "yo", "hi", "hey", "hiya", "hello", "howdy", "gday", "sup", "wassup",
    ]
    .contains(&compact.as_str())
        || lower == "good morning"
        || lower == "good afternoon"
        || lower == "good evening"
    {
        return Some("Hey! What do you need?");
    }
    if [
        "are you there",
        "are you here",
        "are you awake",
        "are you listening",
        "are you working",
        "is this on",
        "is this working",
        "testing",
        "test",
    ]
    .contains(&lower.as_str())
    {
        return Some("I’m here. What do you need?");
    }
    if lower == "how are you"
        || lower == "how's it going"
        || lower == "hows it going"
        || lower == "how are you today"
    {
        return Some("Good, thanks! What do you need?");
    }
    if [
        "thanks",
        "thank you",
        "thankyou",
        "thx",
        "ty",
        "cheers",
        "ta",
        "ok thanks",
        "okay thanks",
    ]
    .contains(&lower.as_str())
    {
        return Some("Anytime!");
    }
    if [
        "good night",
        "goodnight",
        "bye",
        "bye bye",
        "see you",
        "see ya",
        "cya",
        "later",
    ]
    .contains(&lower.as_str())
    {
        return Some("See you!");
    }
    None
}
pub fn navigation(s: &str) -> Option<&'static str> {
    let mut text = s
        .trim()
        .trim_end_matches(['.', '!', '?'])
        .to_ascii_lowercase();
    for prefix in ["please ", "can you ", "could you ", "would you ", "just "] {
        if let Some(rest) = text.strip_prefix(prefix) {
            text = rest.to_string();
            break;
        }
    }
    Some(match text.as_str() {
        "go back" | "previous page" => "alt+left",
        "go forward" | "next page" => "alt+right",
        "refresh this page" | "refresh the page" | "reload this page" | "reload the page"
        | "reload" => "ctrl+r",
        "close this tab" | "close the tab" | "close current tab" => "ctrl+w",
        "reopen last tab" | "reopen the last tab" => "ctrl+shift+t",
        "scroll down" | "scroll down a bit" | "scroll down a little" | "page down" => "pagedown",
        "scroll up" | "scroll up a bit" | "scroll up a little" | "page up" => "pageup",
        "go to the top" | "scroll to the top" => "ctrl+home",
        "go to the bottom" | "scroll to the bottom" => "ctrl+end",
        "zoom in" => "ctrl+plus",
        "zoom out" => "ctrl+minus",
        "actual size" | "reset zoom" => "ctrl+0",
        "go to the next tab" | "next tab" => "ctrl+tab",
        "previous tab" => "ctrl+shift+tab",
        "new tab" | "open a new tab" => "ctrl+t",
        "again" => "repeat",
        "find on this page" | "find on page" => "ctrl+f",
        _ => return None,
    })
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
    let words = s
        .trim()
        .trim_end_matches(['.', '!', '?'])
        .to_ascii_lowercase();
    let words = words
        .strip_prefix("can you ")
        .or_else(|| words.strip_prefix("could you "))
        .unwrap_or(&words);
    matches!(
        words.trim_start_matches("please "),
        "continue in the background"
            | "keep working in the background"
            | "work in the background"
            | "do it in the background"
            | "move this to the background"
            | "move to the background"
            | "go to the background"
            | "run in the background"
    )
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
    fn hello_is_short_and_exact() {
        assert_eq!(
            hello("please hello there!", false),
            Some("Hey! What do you need?")
        );
        assert_eq!(
            hello("are you there", false),
            Some("I’m here. What do you need?")
        );
        assert_eq!(hello("thanks", false), Some("Anytime!"));
        assert_eq!(hello("nice restaurant near me", true), None);
        assert_eq!(hello("wow", true), Some("Glad to help! What’s next?"));
    }
    #[test]
    fn explicit_only() {
        assert_eq!(navigation("Next tab."), Some("ctrl+tab"));
        assert_eq!(navigation("Can you scroll down a bit?"), Some("pagedown"));
        assert_eq!(navigation("please reload the page"), Some("ctrl+r"));
        assert_eq!(navigation("new tab"), Some("ctrl+t"));
        assert_eq!(navigation("type next tab"), None);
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
