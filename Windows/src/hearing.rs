//! Post-process only a complete, accepted English request. Never change a
//! partial, a control word, a file path, or the contents of dictation.
use regex::Regex;
use std::sync::OnceLock;

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
enum Kind {
    App,
    Person,
}

struct Target<'a> {
    kind: Kind,
    prefix: &'a str,
    name: &'a str,
    suffix: &'a str,
}

fn target(text: &str) -> Option<Target<'_>> {
    static REQUEST: OnceLock<Regex> = OnceLock::new();
    if text.len() > 160 || !text.is_ascii() {
        return None;
    }
    let parts = REQUEST
        .get_or_init(|| {
            Regex::new(concat!(
        r"(?i)^\s*(?:(?:can|could) you )?(?:please )?",
        r"(?:(open|launch|switch to|start) (?:the app )?|",
        r"(?:(?:find|read|show|search)(?: me)? (?:the |my |an? )?(?:emails?|messages?|mail) from |",
        r"find (?:the )?contact |call |email |message ))",
        r"([a-z][a-z'-]{1,31}(?: [a-z][a-z'-]{1,31})??)(?: please)?[.!?]?\s*$"
    )).unwrap()
        })
        .captures(text)?;
    let name = parts.get(2)?;
    Some(Target {
        kind: if parts.get(1).is_some() {
            Kind::App
        } else {
            Kind::Person
        },
        prefix: &text[..name.start()],
        name: name.as_str(),
        suffix: &text[name.end()..],
    })
}

// A second read generally wins. It must not drop a spoken veto or a
// mid-sentence correction, or cut an app request off at "open the".
pub fn choose<'a>(windows: &'a str, local: &'a str) -> &'a str {
    let first = crate::text::normalized(windows);
    let second = crate::text::normalized(local);
    let veto = |s: &str| {
        s.split_whitespace()
            .any(|w| matches!(w, "not" | "no" | "don't" | "never" | "cancel" | "instead"))
    };
    // Dictation may itself quote a command. Keep the normal second read.
    if ["type ", "write ", "dictate ", "paste ", "say "]
        .iter()
        .any(|p| second.starts_with(p))
    {
        return local;
    }
    if second.is_empty()
        || (veto(&first) && !veto(&second))
        || (matches!(
            second.as_str(),
            "open" | "open the" | "launch" | "switch to"
        ) && first.starts_with(&format!("{second} "))
            && target(windows).is_some())
    {
        windows
    } else {
        local
    }
}

#[derive(Default)]
pub struct Vocabulary {
    apps: Vec<String>,
}

fn letters(s: &str) -> bool {
    (3..=32).contains(&s.len()) && s.bytes().all(|b| b.is_ascii_alphabetic())
}

// Require matching consonants and just one vowel difference. Reject ties
// instead of choosing a name based on window order.
fn sounds_like(a: &str, b: &str) -> bool {
    if a.len().min(b.len()) < 4 || !letters(a) || !letters(b) {
        return false;
    }
    let (a, b) = (a.as_bytes(), b.as_bytes());
    let i = a.iter().zip(b).take_while(|(x, y)| x == y).count();
    let (a, b) = (&a[i..], &b[i..]);
    let vowel = |s: &[u8]| s.first().is_some_and(|c| b"aeiouy".contains(c));
    match a.len().cmp(&b.len()) {
        std::cmp::Ordering::Equal => vowel(a) && vowel(b) && a[1..] == b[1..],
        std::cmp::Ordering::Less => vowel(b) && a == &b[1..],
        std::cmp::Ordering::Greater => vowel(a) && &a[1..] == b,
    }
}

impl Vocabulary {
    pub fn from_names(names: impl IntoIterator<Item = String>) -> Self {
        let mut apps = vec![];
        for name in names {
            let short = name
                .strip_prefix("Google ")
                .or_else(|| name.strip_prefix("Microsoft "))
                .unwrap_or(&name);
            if letters(short)
                && !apps
                    .iter()
                    .any(|app: &String| app.eq_ignore_ascii_case(short))
            {
                apps.push(short.to_string());
            }
        }
        Self { apps }
    }

    pub fn repair(&self, text: &str, notes: &[String]) -> String {
        let Some(t) = target(text) else {
            return text.into();
        };
        let heard = t.name.to_ascii_lowercase();
        let mut replacement: Option<&str> = None;
        let (vendor, word) = match heard.strip_prefix("google ") {
            Some(word) if t.kind == Kind::App => (&t.name[..7], word),
            _ => ("", heard.as_str()),
        };
        let consider = |name: &str| {
            let known = name.to_ascii_lowercase();
            let alias = t.kind == Kind::App
                && matches!(
                    (word, known.as_str()),
                    ("crumb" | "crum" | "crime", "chrome") | ("note pad", "notepad")
                );
            alias || sounds_like(word, &known)
        };
        match t.kind {
            Kind::App => {
                for app in &self.apps {
                    if app.eq_ignore_ascii_case(word) {
                        return text.into();
                    }
                    if consider(app) && replacement.replace(app).is_some() {
                        return text.into();
                    }
                }
            }
            Kind::Person => {
                // Do not guess the recipient of an outgoing call or message.
                if !t.prefix.to_ascii_lowercase().ends_with("from ")
                    && !t.prefix.to_ascii_lowercase().ends_with("contact ")
                {
                    return text.into();
                }
                for name in notes.iter().flat_map(|n| n.split_whitespace()) {
                    let name = name.trim_matches(['.', ',', ':', ';']);
                    if name.eq_ignore_ascii_case(word) {
                        return text.into();
                    }
                    if name.starts_with(|c: char| c.is_ascii_uppercase()) && consider(name) {
                        if replacement.is_some_and(|other| !other.eq_ignore_ascii_case(name)) {
                            return text.into();
                        }
                        replacement = Some(name);
                    }
                }
            }
        }
        match replacement {
            Some(name) => format!("{}{vendor}{name}{}", t.prefix, t.suffix),
            None => text.into(),
        }
    }
}

/// Store only the corrected target, scoped to apps or people. Neither the
/// surrounding request nor any audio is serialized.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Pair {
    kind: Kind,
    pub heard: String,
    pub meant: String,
}

fn safe_name(name: &str) -> bool {
    let mut words = name.split(' ');
    let allowed = |w: &str| {
        (2..=32).contains(&w.len())
            && w.bytes().all(|b| b.is_ascii_alphabetic())
            && !matches!(
                w.to_ascii_lowercase().as_str(),
                "send"
                    | "submit"
                    | "pay"
                    | "allow"
                    | "yes"
                    | "no"
                    | "cancel"
                    | "stop"
                    | "confirm"
                    | "approve"
                    | "deny"
                    | "delete"
                    | "buy"
                    | "post"
                    | "type"
                    | "and"
                    | "not"
                    | "never"
                    | "it"
                    | "the"
                    | "that"
                    | "this"
                    | "me"
                    | "my"
                    | "to"
                    | "please"
                    | "now"
                    | "file"
                    | "folder"
                    | "password"
                    | "secret"
                    | "code"
                    | "token"
                    | "pin"
                    | "open"
                    | "launch"
            )
    };
    words.next().is_some_and(allowed) && words.next().is_none_or(allowed) && words.next().is_none()
}

impl Pair {
    pub fn valid(&self) -> bool {
        safe_name(&self.heard)
            && safe_name(&self.meant)
            && !self.heard.eq_ignore_ascii_case(&self.meant)
    }

    pub fn remember(self, pairs: &mut Vec<Self>) {
        if !self.valid() {
            return;
        }
        pairs.retain(|p| p.kind != self.kind || !p.heard.eq_ignore_ascii_case(&self.heard));
        pairs.push(self);
        pairs.drain(..pairs.len().saturating_sub(200));
    }
}

#[derive(Debug, Clone)]
pub struct Recent {
    at: std::time::Instant,
    heard: String,
    kind: Kind,
    // Only an unsent voice draft can teach by changing a name and pressing Enter.
    prefix: String,
    shown: String,
}

impl Recent {
    pub fn new(text: &str, displayed: &str, private: bool) -> Option<Self> {
        if private {
            return None;
        }
        let t = target(text)?;
        let shown = target(displayed)?;
        // "Message Sam hello" may include dictated text. Never save that.
        if matches!(
            t.prefix
                .trim()
                .to_ascii_lowercase()
                .split_whitespace()
                .last(),
            Some("message" | "email")
        ) && t.name.contains(' ')
        {
            return None;
        }
        (t.kind == shown.kind && safe_name(t.name) && safe_name(shown.name)).then(|| Self {
            at: std::time::Instant::now(),
            heard: t.name.to_ascii_lowercase(),
            kind: t.kind,
            prefix: shown.prefix.to_ascii_lowercase(),
            shown: shown.name.to_ascii_lowercase(),
        })
    }

    pub fn matches_draft(&self, text: &str) -> bool {
        target(text).is_some_and(|t| {
            t.kind == self.kind
                && t.prefix.eq_ignore_ascii_case(&self.prefix)
                && t.name.eq_ignore_ascii_case(&self.shown)
        })
    }

    pub fn correction(&self, text: &str, edited: bool, private: bool) -> Option<Pair> {
        if private || self.at.elapsed().as_secs() >= 120 || text.len() > 160 {
            return None;
        }
        static SAID: OnceLock<Regex> = OnceLock::new();
        let said = SAID.get_or_init(|| {
            Regex::new(
                r#"(?i)^(?:no[,!.]?\s+)?i said[,:]?\s+["“]?([a-z]+(?: [a-z]+)?)["”]?[.!?]?$"#,
            )
            .unwrap()
        });
        let meant = if let Some(c) = said.captures(text.trim()) {
            c.get(1)?.as_str()
        } else {
            let edit = target(text)?;
            if !edited
                || edit.kind != self.kind
                || edit.name.eq_ignore_ascii_case(&self.shown)
                || !edit.prefix.eq_ignore_ascii_case(&self.prefix)
            {
                return None;
            }
            edit.name
        };
        let pair = Pair {
            kind: self.kind,
            heard: self.heard.clone(),
            meant: meant.into(),
        };
        pair.valid().then_some(pair)
    }
}

impl Vocabulary {
    pub fn apply(&self, text: &str, notes: &[String], pairs: &[Pair]) -> String {
        if !pairs.is_empty() {
            if let Some(t) = target(text) {
                if let Some(pair) = pairs
                    .iter()
                    .rev()
                    .find(|p| p.kind == t.kind && p.heard.eq_ignore_ascii_case(t.name) && p.valid())
                {
                    return format!("{}{}{}", t.prefix, pair.meant, t.suffix);
                }
            }
        }
        self.repair(text, notes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn repairs_known_apps_only_in_action_context() {
        let vocabulary = Vocabulary::from_names(vec!["Google Chrome".into(), "Notepad".into()]);
        for (said, want) in [
            ("open crumb", "open Chrome"),
            ("open crumb please", "open Chrome please"),
            ("Please open Google Crime.", "Please open Google Chrome."),
            ("switch to note pad", "switch to Notepad"),
        ] {
            assert_eq!(vocabulary.repair(said, &[]), want);
        }
        for literal in [
            "type crumb in Notepad",
            "please write open crumb",
            "tell me about crumb",
            "open crumb.txt",
            "open crumb and type hello",
            "open 'crumb'",
            "do not open crumb",
            "open Chrome, no, open Edge",
            "send a message to crumb",
            "yes",
            "open 🖊",
        ] {
            assert_eq!(vocabulary.repair(literal, &[]), literal);
        }
        assert_eq!(
            Vocabulary::default().repair("open crumb", &[]),
            "open crumb"
        );
        let exact = Vocabulary::from_names(vec!["Crumb".into(), "Chrome".into()]);
        assert_eq!(exact.repair("open crumb", &[]), "open crumb");
    }

    #[test]
    fn repairs_a_known_person_name_after_from() {
        let vocabulary = Vocabulary::default();
        let notes = ["My colleague is Priya.".into()];
        assert_eq!(
            vocabulary.repair("find the email from pria", &notes),
            "find the email from Priya"
        );
        for said in [
            "call pria",
            "email pria",
            "open pria",
            "message pria",
            "type find mail from pria",
            "read mail from Mia",
        ] {
            assert_eq!(vocabulary.repair(said, &notes), said);
        }
        let ambiguous = ["Priya and Priaa".into()];
        assert_eq!(
            vocabulary.repair("read mail from pria", &ambiguous),
            "read mail from pria"
        );
    }

    #[test]
    fn chooses_the_candidate_that_keeps_known_command_words() {
        assert_eq!(choose("open the", "open Chrome"), "open Chrome");
        assert_eq!(choose("open Chrome", "open"), "open Chrome");
        assert_eq!(
            choose("Breed the last line", "Read the last line."),
            "Read the last line."
        );
        assert_eq!(
            choose("open Chrome no open Edge", "open Chrome"),
            "open Chrome no open Edge"
        );
        assert_eq!(choose("don't send it", "send it"), "don't send it");
        assert_eq!(choose("send it", "do not send it"), "do not send it");
        assert_eq!(choose("stop", ""), "stop");
        assert_eq!(choose("type no", "type now"), "type now");
    }
}
#[cfg(test)]
mod corrections {
    use super::*;

    #[test]
    fn learns_explicit_corrections_and_only_edits_of_a_voice_draft() {
        for correction in ["No, I said Priya.", "no i said Priya", "I said Priya"] {
            let source = Recent::new(
                "Find the email from Preeya",
                "Find the email from Preeya",
                false,
            )
            .unwrap();
            let pair = source.correction(correction, false, false).unwrap();
            assert_eq!((&*pair.heard, &*pair.meant), ("preeya", "Priya"));
            let apps = Vocabulary::default();
            assert_eq!(
                apps.apply("Show mail from Preeya!", &[], &[pair.clone()]),
                "Show mail from Priya!"
            );
            for literal in [
                "open Preeya",
                "type find mail from Preeya",
                "remember that Preeya",
                "read mail from Preeyas",
            ] {
                assert_eq!(apps.apply(literal, &[], &[pair.clone()]), literal);
            }
        }
        let original = "Open Crumb";
        let draft = Recent::new(original, original, false).unwrap();
        assert_eq!(
            draft.correction("Open Chrome", true, false).unwrap().meant,
            "Chrome"
        );
        let sent = Recent::new(original, original, false).unwrap();
        assert!(sent.correction("Open Chrome", false, false).is_none());
        for unrelated in [
            "launch Chrome",
            "open Chrome and pay",
            "No, I said allow",
            "No, I said stop",
            "No, I said 1234",
            "No, I said https://example.org",
        ] {
            assert!(
                draft.correction(unrelated, true, false).is_none(),
                "{unrelated}"
            );
        }
    }

    #[test]
    fn draft_edits_override_the_original_guess_and_never_learn_an_unchanged_guess() {
        let source = Recent::new("Open crumb", "Open Chrome", false).unwrap();
        assert!(source.matches_draft("Open Chrome"));
        assert!(!source.matches_draft("Open Edge"));
        assert!(source.correction("Open Chrome", true, false).is_none());
        let pair = source.correction("Open Chromium", true, false).unwrap();
        assert_eq!(pair.heard, "crumb");
        assert_eq!(pair.meant, "Chromium");
        assert!(Recent::new("Message Sam hello", "Message Sam hello", false).is_none());
    }

    #[test]
    fn private_stale_or_unrelated_words_do_not_teach_anything() {
        assert!(Recent::new("Call Preeya", "Call Preeya", true).is_none());
        assert!(Recent::new("Type call Preeya", "Type call Preeya", false).is_none());
        let mut r = Recent::new("Call Preeya", "Call Preeya", false).unwrap();
        assert!(r.correction("I said Priya", false, true).is_none());
        r.at -= std::time::Duration::from_secs(121);
        assert!(r.correction("I said Priya", false, false).is_none());
    }
}
#[test]
fn keeps_two_hundred_recent_pairs_and_replaces_duplicates() {
    use crate::settings::Settings;
    let mut s: Settings = serde_json::from_str("{}").unwrap();
    assert!(s.learn_words && s.learned_words.is_empty());
    for i in 0..201 {
        let name = format!(
            "sample{}{}",
            (b'a' + i / 26) as char,
            (b'a' + i % 26) as char
        );
        Pair {
            kind: Kind::App,
            heard: name,
            meant: "Chrome".into(),
        }
        .remember(&mut s.learned_words);
    }
    assert_eq!(s.learned_words.len(), 200);
    assert_eq!(s.learned_words[0].heard, "sampleab");
    Pair {
        kind: Kind::App,
        heard: "sampleab".into(),
        meant: "Edge".into(),
    }
    .remember(&mut s.learned_words);
    let saved = serde_json::to_string(&s).unwrap();
    let s: Settings = serde_json::from_str(&saved).unwrap();
    assert_eq!(s.learned_words.len(), 200);
    assert_eq!(
        Vocabulary::default().apply("Launch sampleab", &[], &s.learned_words),
        "Launch Edge"
    );
}
