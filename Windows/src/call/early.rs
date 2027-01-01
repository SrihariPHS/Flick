//! Reversible window requests in live speech. Only the desktop worker can
//! decide whether a name belongs to an installed app or an open window.

use std::sync::{Arc, OnceLock};

#[derive(Clone, Debug, PartialEq)]
struct Clause {
    app: String,
    side: Option<&'static str>,
}

/// Parse from the very start. A command quoted in dictation or a question
/// must never turn into a window action. No fuzzy matches or learned words.
fn clauses(text: &str, still: bool) -> Vec<Clause> {
    let mut out = vec![];
    if text.len() > 512 { return out; }
    let text = super::request_text(text).to_lowercase().replace('’', "'");
    if crate::shortcuts::background(&text) || crate::text::normalized(&text).split_whitespace().any(|w|
        matches!(w, "not" | "no" | "don't" | "dont" | "never" | "cancel" | "wait" | "stop" | "actually" | "instead" | "sorry" | "unless" | "if" | "except" | "mean" | "rather" | "undo" | "but" | "or")) {
        return out;
    }
    let line = text.trim_end_matches(['.', '!']).replace([',', ';'], " , ");
    let all: Vec<_> = line.split_whitespace().collect();
    let mut words = &all[..];
    if let ["can" | "could", "you", rest @ ..] = words { words = rest; }
    while !words.is_empty() && out.len() < 5 {
        let (launch, tail) = match words {
            ["open" | "launch" | "start", rest @ ..] | ["bring", "up", rest @ ..] => (true, rest),
            _ => (false, words),
        };
        let tail = tail.strip_prefix(&["the"]).unwrap_or(tail);
        let n = tail.iter().take_while(|w| !matches!(**w, "," | "and" | "then" | "please" | "on" | "to" | "full")).count();
        let name = &tail[..n];
        if n == 0 || n > 6 || name.iter().any(|w| !w.chars().all(|c| c.is_alphanumeric() || matches!(c, '-' | '+'))
            || matches!(*w, "file" | "folder" | "my" | "website" | "url" | "address" | "named" | "called" | "dot" | "type" | "say" | "write" | "dictate" | "paste")) { break; }
        let mut rest = &tail[n..];
        let more = !rest.is_empty();
        let mut side = None;
        if let ["on" | "to", after @ ..] = rest {
            let after = after.strip_prefix(&["the"]).unwrap_or(after);
            if let [where_, after @ ..] = after {
                side = ["left", "right", "top", "bottom"].into_iter().find(|s| s == where_);
                if side.is_some() { rest = after; }
            }
        } else if let ["full", "screen", after @ ..] = rest {
            side = Some("full");
            rest = after;
        }
        if (side.is_none() && !launch) || (!still && if side.is_some() { rest.is_empty() } else { !more }) { break; }
        out.push(Clause { app: name.join(" "), side });
        if !matches!(rest.first(), Some(&("," | "and" | "then"))) { break; }
        for separator in [",", "and", "then"] { rest = rest.strip_prefix(&[separator]).unwrap_or(rest); }
        words = rest;
    }
    out
}

#[derive(Default)]
struct Action {
    result: OnceLock<Option<String>>,
}

#[derive(Default)]
pub struct Openings {
    actions: Vec<(Clause, Arc<Action>)>,
    worker: Option<std::sync::mpsc::Sender<(Clause, std::sync::Weak<Action>)>>,
}

impl Openings {
    fn new_clauses(&mut self, text: &str, still: bool) -> Vec<(Clause, std::sync::Weak<Action>)> {
        let mut new = Vec::new();
        for clause in clauses(text, still) {
            if self.actions.len() >= 10 || self.actions.iter().any(|(c, _)| c.app == clause.app && (clause.side.is_none() || c.side == clause.side)) { continue; }
            let action = Arc::new(Action::default());
            new.push((clause.clone(), Arc::downgrade(&action)));
            self.actions.push((clause, action));
        }
        new
    }

    /// Opening may take seconds. Do it in order, off both the UI and speech
    /// threads. Queued work expires with its phrase on mute or hang-up.
    #[cfg(windows)]
    pub fn hear(&mut self, text: &str, still: bool) {
        use windows::Win32::System::Com::*;
        for request in self.new_clauses(text, still) {
            let tx = self.worker.get_or_insert_with(|| {
                let (tx, rx) = std::sync::mpsc::channel::<(Clause, std::sync::Weak<Action>)>();
                crate::util::spawn("voice-open", move || unsafe {
                    if CoInitializeEx(None, COINIT_APARTMENTTHREADED).is_err() { return; }
                    for (c, weak) in rx {
                        let Some(action) = weak.upgrade() else { continue };
                        let _ = action.result.set(crate::desktop::open_early(&c.app, c.side));
                    }
                    CoUninitialize();
                });
                tx
            });
            let _ = tx.send(request);
        }
    }

    pub fn context(&self) -> String {
        let mut context = String::new();
        for (clause, action) in &self.actions {
            match action.result.get() {
                Some(Some(name)) => context.push_str(&format!("\nAlready done while the user was speaking: opened {name}. Continue from there.")),
                None => context.push_str(&format!("\nChecking whether {} can open while the user speaks. Check its window before repeating.", clause.app)),
                _ => {}
            }
        }
        context
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn names(text: &str, still: bool) -> Vec<String> {
        clauses(text, still).iter().map(|c| format!("{}:{}", c.app, c.side.unwrap_or(""))).collect()
    }

    #[test]
    fn waits_for_a_complete_name_or_side() {
        assert!(names("Open Microsoft", false).is_empty());
        assert_eq!(names("Open Microsoft Edge", true), ["microsoft edge:"]);
        assert_eq!(names("Hey Flick, bring up the Calculator and", false), ["calculator:"]);
        assert_eq!(names("Launch Notepad and type hello", false), ["notepad:"]);
        assert_eq!(names("start Notepad on the", false), ["notepad:"]);
        assert_eq!(names("terminal to the right, calculator on the left", false), ["terminal:right"]);
        assert_eq!(names("terminal to the right, calculator on the left.", true), ["terminal:right", "calculator:left"]);
        assert_eq!(names("open Notepad and then open Paint on the left and type", false), ["notepad:", "paint:left"]);
        assert_eq!(names("Notepad on top and Paint on the bottom", true), ["notepad:top", "paint:bottom"]);
    }
    #[test]
    fn repeats_revisions_and_cancelled_workers_cannot_claim_a_result() {
        let mut active = Openings::default();
        let first = active.new_clauses("Open Notepad", true);
        assert!(active.new_clauses("Open Notepad and", false).is_empty());
        assert!(!active.context().contains("Already done"));
        first[0].1.upgrade().unwrap().result.set(Some("Notepad".into())).unwrap();
        assert!(active.context().contains("Already done while the user was speaking: opened Notepad"));
        let second = active.new_clauses("Open Notepad on the left and open Missing", true);
        second[0].1.upgrade().unwrap().result.set(Some("Notepad (left)".into())).unwrap();
        second[1].1.upgrade().unwrap().result.set(None).unwrap();
        assert!(active.context().contains("Notepad (left)"));
        assert!(!active.context().contains("Missing"));
        assert!(active.new_clauses("open notepad on the left", true).is_empty());
        drop(active);
        assert!(second[0].1.upgrade().is_none());
    }

    #[test]
    fn no_files_urls_quotes_vetoes_or_second_thoughts() {
        for text in ["don't open Notepad", "do not start Paint", "no, the calculator instead", "Open Paint, actually open Notepad", "open Paint no", "open Edge — wait", "Open Calculator instead",
            "open C:\\Temp\\notepad.exe", "open notepad.exe", "Open notepad.com", "Open https://notepad.example",
            "type open notepad", "say calculator on the right", "Type hello, and open Paint", "open the file named Notepad", "open my files", "could we open Notepad?", "open Notepad if it is installed", "open Notepad in the background"] {
            assert!(names(text, true).is_empty(), "{text}");
        }
    }
}
