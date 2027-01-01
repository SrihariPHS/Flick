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

/// "Close all tabs but this", in the ways people say it.
pub fn close_other_tabs(s: &str) -> bool {
    static R: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    R.get_or_init(|| regex::Regex::new(r"^(?:close|shut|get rid of) (?:(?:all|every|everything)(?: of)?(?: (?:the|my))?|the|my)? ?(?:(?:other|remaining) tabs?(?: (?:but|except|apart from|besides)(?: for)? (?:this|the current)(?: one| tab)?)?|tabs? (?:but|except|apart from|besides)(?: for)? (?:this|the current)(?: one| tab)?)$").unwrap()).is_match(&spoken(s))
}
#[test]
fn closing_the_other_tabs_is_told_from_closing_something_else() {
    for s in ["close all tabs but this", "Close all tabs but this one.", "close all the other tabs please", "can you close the other tabs", "close every tab except this one", "close all tabs except for the current tab", "close other tabs", "close my other tabs"] { assert!(close_other_tabs(s), "{s}"); }
    for s in ["close all tabs", "close this tab", "close all tabs but the youtube one", "close the other window", "close all tabs but this and open gmail", "close everything"] { assert!(!close_other_tabs(s), "{s}"); }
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

/// Something the person saved under a name: apps to open, which needs no model, or any other request in their words.
#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct Routine {
    pub name: String,
    #[serde(default)]
    pub apps: Vec<String>,
    #[serde(default)]
    pub task: String,
}

fn re(cell: &'static std::sync::OnceLock<regex::Regex>, pattern: &str) -> &'static regex::Regex {
    cell.get_or_init(|| regex::Regex::new(pattern).unwrap())
}
fn named(s: &str) -> Option<String> {
    let name = s.trim().to_lowercase();
    (!name.is_empty() && name.len() <= 64 && name.chars().all(|c| c.is_alphanumeric() || " -+'".contains(c))).then_some(name)
}

impl Routine {
    pub fn parse(s: &str) -> Option<Self> {
        static R: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
        let c = re(&R, r"(?is)^\s*save (?:a )?shortcut (?:called|named) (.+?) to (.+?)[.!]*\s*$").captures(s)?;
        Self::new(&c[1], &c[2])
    }
    pub fn new(name: &str, what: &str) -> Option<Self> {
        let (name, what) = (named(name)?, what.trim());
        if what.is_empty() || what.chars().count() > 2000 { return None; }
        let apps = what.split(" and ").map(|part| part.trim().to_lowercase().strip_prefix("open ").and_then(named)).collect::<Option<Vec<_>>>().filter(|a| a.len() <= 6).unwrap_or_default();
        let task = if apps.is_empty() { what.to_string() } else { String::new() };
        Some(Self { name, apps, task })
    }
    pub fn command(&self) -> String {
        format!("Save shortcut called {} to {}", self.name, if self.task.is_empty() { format!("open {}", self.apps.join(" and open ")) } else { self.task.clone() })
    }
    /// What it does, for the list in Settings.
    pub fn about(&self) -> String {
        if self.task.is_empty() { self.apps.join(" → ") } else { crate::text::clip(&self.task.split_whitespace().collect::<Vec<_>>().join(" "), 80) }
    }
}

/// "Save that as a shortcut called Morning": the name for what was just done.
pub fn saved_as(text: &str) -> Option<String> {
    static R: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let c = re(&R, r"(?i)^\s*(?:please )?(?:save|make|keep) (?:that|this|it)(?: as)?(?: a)? shortcut(?:,? (?:and )?(?:called?|named?|call it|name it))? (.+?)[.!]*\s*$").captures(text)?;
    named(&c[1])
}

/// The one that is asked for by name. A name of one word needs "run" before it, since "Morning" may only be a greeting.
pub fn meant<'a>(text: &str, all: &'a [Routine]) -> Option<&'a Routine> {
    let said = crate::text::normalized(text);
    let bare = ["run ", "do ", "start "].iter().find_map(|v| said.strip_prefix(v)).map(|n| n.trim_start_matches("my ").trim_start_matches("the ").trim_end_matches(" shortcut"));
    all.iter().find(|r| { let name = crate::text::normalized(&r.name); bare == Some(name.as_str()) || name.contains(' ') && said == name })
}

#[test]
fn a_shortcut_opens_apps_or_does_what_was_asked() {
    let r = Routine::parse("Save shortcut called Morning to open Notepad and open YouTube.").unwrap();
    assert_eq!((r.name.as_str(), r.apps.join(","), r.task.as_str()), ("morning", "notepad,youtube".into(), ""));
    for said in ["Save shortcut called Weekly report to open Excel, copy last week's sheet and rename it to this week", "save a shortcut named tidy up to move everything in Downloads into a folder by type.", "Save shortcut called x to open a and open b and open c and open d and open e and open f and open g"] {
        let r = Routine::parse(said).unwrap();
        assert!(r.apps.is_empty() && !r.task.is_empty(), "{said}");
        assert_eq!(Routine::parse(&r.command()).unwrap(), r, "{said}");
    }
    assert_eq!(Routine::parse("Save shortcut called Weekly Report to Copy Sheet One").unwrap().task, "Copy Sheet One");
    for bad in ["Save shortcut called  to open Notepad", "Save shortcut called a/b to open Notepad", "Save shortcut called test", "save the file"] { assert!(Routine::parse(bad).is_none(), "{bad}"); }
    assert_eq!(serde_json::from_str::<Routine>(r#"{"name":"old","apps":["notepad"]}"#).unwrap().apps, ["notepad"], "those saved before still work");
}

#[test]
fn a_shortcut_is_saved_and_asked_for_in_plain_words() {
    for (said, name) in [("Save that as a shortcut called Morning mail.", "morning mail"), ("make this a shortcut called tidy up", "tidy up"), ("save it as shortcut standup", "standup"), ("Save that as a shortcut and call it Friday wrap", "friday wrap")] {
        assert_eq!(saved_as(said).as_deref(), Some(name), "{said}");
    }
    for no in ["save that as budget.xlsx", "save this as a PDF", "save that", "remember that I like tea"] { assert_eq!(saved_as(no), None, "{no}"); }
    let all = [Routine::new("morning", "open Notepad").unwrap(), Routine::new("weekly report", "copy it").unwrap()];
    for (said, name) in [("run morning", Some("morning")), ("Run my morning shortcut.", Some("morning")), ("weekly report", Some("weekly report")), ("Do the weekly report!", Some("weekly report")), ("morning", None), ("run the tests", None), ("write a weekly report", None)] {
        assert_eq!(meant(said, &all).map(|r| r.name.as_str()), name, "{said}");
    }
}
