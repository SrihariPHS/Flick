//! Which steps need the person's say-so. A port of the Mac's `foreground.py` rules.
//!
//! Deleting, discarding, paying, sending, submitting, publishing and posting pause for Allow
//! or Deny, even when the instruction asked for them and even with automatic access on.
//! An Allow is remembered for that kind of step in that app (see `memory`): sends, submits
//! and posts from then on, deletes and payments for the rest of the task. These checks read
//! visible labels and common keys, in English and in the languages of `words_abroad.py`, so an
//! unlabelled control can slip past them.
//! That limit is stated in the README.

use regex::Regex;
use serde_json::Value;
use std::collections::HashMap;
use std::sync::OnceLock;

fn re(cell: &'static OnceLock<Regex>, pattern: &str) -> &'static Regex {
    cell.get_or_init(|| Regex::new(pattern).expect("valid pattern"))
}

const PREFIX: &str = r"(?i)^(?:yes,? |ok,? |confirm,? |permanently )?";

/// Longer ways a button says it takes money, and ways it says something is lost.
const SPENDING: &str = r"place (?:your |my )?(?:order|bid)|(?:complete|confirm) (?:your |my |the |this )?(?:purchase|order|payment|booking|bid|transfer)|confirm (?:and|&) (?:pay|buy)|agree (?:and|&) (?:pay|buy|subscribe)";
const LOSING: &str = r"(?:close|quit|exit|leave) without saving|clear (?:all )?(?:browsing |your |search )?(?:history|data)|(?:factory )?reset (?:all|this|your|to factory|to default|settings?)|factory reset|revert (?:to|all|changes)|deactivate|close (?:my |your |this )?account|cancel (?:my |your |this )?(?:order|subscription|booking|membership|plan)|forget this|shut down|restart now|revoke|(?:squash and |rebase and )?merge pull request|(?:squash|rebase) and merge|confirm (?:squash and |rebase and )?merge|leave (?:group|server|team|organi[sz]ation)";

/// Steps that can lose content, reach someone or spend money.
fn loss() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    re(&R, &format!(
        r"{PREFIX}(?:disable protection|disable security|allow full access|turn off protection|place bet|bet now|cash out|deposit|buy in|leave table|forfeit|delete|erase|remove|uninstall|discard|don[’']t save|move .{{0,60}}\b(?:trash|bin|recycle bin)\b|empty .{{0,20}}\b(?:trash|bin|recycle bin)\b|{SPENDING}|{LOSING})\b"
    ))
}

/// The words that spend or lose something can come anywhere in what a short button says, as in "Check out and pay".
/// A list, a help page or a setting about them is not doing them. test/labels.json holds both versions to the same labels.
fn commits(label: &str) -> bool {
    static ABOUT: OnceLock<Regex> = OnceLock::new();
    static STARTS: OnceLock<Regex> = OnceLock::new();
    static ANYWHERE: OnceLock<Regex> = OnceLock::new();
    static CALLS_OFF: OnceLock<Regex> = OnceLock::new();
    static KEEPS: OnceLock<Regex> = OnceLock::new();
    if re(&ABOUT, r"(?i)\b(?:history|methods?|options|settings|details|guide|tips|help|how|ways|why|about|filters?|search|zoom|changes)\b").is_match(label) {
        return false;
    }
    // "Cancel" alone closes a box. "Cancel 11:00 with Joan" calls something off.
    re(&CALLS_OFF, r"(?i)^(?:yes,? )?(?:cancel|call off) \S").is_match(label)
        && !re(&KEEPS, r"(?i)^(?:yes,? )?(?:cancel|call off) (?:the |this |my )?(?:changes|search|edit|editing|selection|sync|loading|reply|comment|drag|dialog|recording|renam\w+|and|all changes)\b").is_match(label)
        || re(&STARTS, &format!(r"{PREFIX}(?:pay|buy|purchase|transfer)\b")).is_match(label)
        || label.split_whitespace().count() <= 5 && re(&ANYWHERE, r"(?i)^(?:.*(?:\b(?:and|then|to|now|my|your)|&) )?(?:pay|buy|purchase|donate|subscribe|unsubscribe|top[ -]?up|withdraw|invest|sell|redirect|resign|(?:order|bid|bet) now|(?:make|send) (?:a |the |my |your )?(?:payment|transfer|money|donation)|(?:start|begin|get|activate) (?:\w+ ){0,3}(?:trial|membership|subscription)|(?:reset|clear|erase|wipe|empty|format) (?:\w+ ){0,2}(?:everything|all|data|disk|drive|phone|computer|pc|mac|device|basket|cart|bag)|wipe|block$)(?:$|\W)").is_match(label)
}

/// One press for all of it, when they spoke of one thing. "Show all" only shows. The Mac's twins are in foreground.py.
pub fn sweeping(label: &str, words: &str) -> bool {
    static WHOLE: OnceLock<Regex> = OnceLock::new();
    static SHOWS: OnceLock<Regex> = OnceLock::new();
    static SPOKE: OnceLock<Regex> = OnceLock::new();
    !words.trim().is_empty()
        && re(&WHOLE, r"(?i)\b(?:all|every(?:thing|one|body)?|entire|whole|both|reset|alles|alle|todos?|todas?|tout|tous|toutes|tutt[oiae])\b").is_match(label)
        && !re(&SHOWS, r"(?i)^(?:all\b|(?:accept|allow|agree(?: to)?|reject|decline|enable|share) all\b|(?:show|see|view|open|list|browse|read|find|search|expand|collapse|select|ver|voir)\b)").is_match(label.trim())
        && !re(&SPOKE, r"(?i)\b(?:all|every\w*|each|entire|whole|lot|both|them|these|those|rest|any\w*|reset\w*|start (?:again|over)|completely)\b").is_match(words)
}
/// A press that answers no question, or a switch they never named. Somebody else looks first, since it may be a guess.
pub fn beyond(role: &str, label: &str, words: &str) -> bool {
    static LOOKS: OnceLock<Regex> = OnceLock::new();
    static YOU: OnceLock<Regex> = OnceLock::new();
    static ALL: OnceLock<Regex> = OnceLock::new();
    let (label, said) = (label.trim(), words.to_lowercase());
    let named: Vec<String> = label.to_lowercase().split(|c: char| !c.is_alphabetic()).filter(|w| w.chars().count() > 2 && !["this", "that", "your", "from", "with", "now", "the", "and", "for", "off", "out", "please"].contains(w))
        .map(|w| w.chars().take((w.chars().count() - 2).max(3)).collect()).collect();
    if named.is_empty() || said.trim().is_empty() { return false; }
    if matches!(role, "Switch" | "ToggleSwitch") {
        return !re(&ALL, r"(?i)\b(?:all|every\w*|each|both|them|these|those|rest|any\w*)\b").is_match(words) && !named.iter().any(|w| said.contains(w.as_str()));
    }
    role == "Button" && crate::prompts::wants_answer(words) && !crate::prompts::makes_something(words)
        && !re(&YOU, r"(?i)\b(?:can|could|will|would) (?:you|u)\b").is_match(words)
        && !re(&LOOKS, r"(?i)\b(?:home|page|next|prev\w*|back|more|less|show|view|see|open|details?|info|menu|options|settings|search|find|expand|collapse|go|filter|sort|list|tabs?|read|play|help|history|check|refresh|reload|try again|retry|look up|get|calculate|track|translate|close|ok|okay|got it|no thanks|not now|later|dismiss|reject|decline|don['’]t allow|cookies|cancel|minimi[sz]e|maximi[sz]e|restore)\b|^(?:zero|one|two|three|four|five|six|seven|eight|nine|decimal(?: separator)?|point|plus|add|minus|subtract|times|multiply(?: by)?|divide(?: by)?|equals?|per ?cent|all clear|positive negative|square root|square)$").is_match(label)
}

fn spoken_of(word: &str, words: &str) -> bool {
    let word = word.to_lowercase();
    words.to_lowercase().split(|c: char| !c.is_alphabetic()).any(|said| {
        !said.is_empty() && (said == word || word.chars().count() > 3 && said.chars().count() > 3
            && said.chars().take((word.chars().count().saturating_sub(2)).max(4)).eq(word.chars().take((word.chars().count().saturating_sub(2)).max(4))))
    })
}

/// Only days and months. Which one they mean is worked out from what they said, and is no toss-up.
fn dated(words: &[String]) -> bool {
    static DAY: OnceLock<Regex> = OnceLock::new();
    let day = re(&DAY, r"^(?:(?:mon|tues|wednes|thurs|fri|satur|sun)day|jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)$");
    words.iter().all(|w| day.is_match(w))
}
/// Another control on this screen that the person's words fit just as well.
/// Returns its label and the words shared by both labels.
pub fn twin(view: &str, id: &str, words: &str) -> Option<(String, String)> {
    let all: Vec<_> = view.lines().filter_map(|l| control(l.trim_start())).collect();
    let me = all.iter().find(|c| c.0 == id).filter(|c| matches!(c.1.as_str(), "Button" | "Link" | "Hyperlink" | "MenuItem" | "Edit" | "ComboBox" | "CheckBox" | "Slider" | "Spinner"))?;
    // The first word of a button is what is done, and says nothing of what it is done to.
    let skip = usize::from(matches!(me.1.as_str(), "Button" | "Link" | "Hyperlink" | "MenuItem"));
    let split = |s: &str| s.to_lowercase().split(|c: char| !c.is_alphabetic()).filter(|w| !w.is_empty()).map(str::to_string).collect::<Vec<_>>();
    let mine = split(&me.2);
    let said = words.to_lowercase();
    for other in all.iter().filter(|c| c.1 == me.1 && c.0 != me.0) {
        let theirs = split(&other.2);
        if theirs == mine { continue; }
        let mut a = 0;
        while a < mine.len().min(theirs.len()) && mine[a] == theirs[a] { a += 1; }
        let mut b = 0;
        while b < mine.len().min(theirs.len()).saturating_sub(a) && mine[mine.len()-1-b] == theirs[theirs.len()-1-b] { b += 1; }
        if a == 0 || a >= mine.len() || a >= theirs.len() { continue; }
        let ours = &mine[a..mine.len()-b];
        let theirs = &theirs[a..theirs.len()-b];
        if ours.is_empty() || theirs.is_empty() || ours.len().max(theirs.len()) > 3
            || dated(ours) || dated(theirs) || ours.iter().chain(theirs).any(|w| spoken_of(w, &said))
            || !ours.iter().chain(theirs).all(|w| !matches!(w.as_str(), "up" | "down" | "left" | "right" | "top" | "bottom" | "next" | "previous" | "first" | "last" | "on" | "off")) { continue; }
        let shared = mine[..a].iter().chain(mine[mine.len()-b..].iter()).cloned().collect::<Vec<_>>();
        if shared.iter().skip(skip).any(|w| w.len() > 2 && spoken_of(w, &said)) {
            return Some((other.2.clone(), shared.join(" ")));
        }
    }
    None
}

/// A mutating press whose object was never named, or a start the request never asked for.
pub fn stranger(label: &str, words: &str) -> bool {
    static DOES: OnceLock<Regex> = OnceLock::new();
    static BEGINS: OnceLock<Regex> = OnceLock::new();
    let label = label.trim();
    let said = words.trim();
    if said.is_empty() { return false; }
    let names = label.to_lowercase().split(|c: char| !c.is_alphabetic()).filter(|w| w.chars().count() > 2).map(str::to_string).collect::<Vec<_>>();
    if names.is_empty() { return false; }
    if re(&BEGINS, r"(?i)^(?:start|begin|record|call|dial|join)\b").is_match(label) {
        return !spoken_of(&names[0], said) && !re(&DOES, r"(?i)\b(?:play|run|do|go|open|launch|record|phone|ring)\b").is_match(said);
    }
    if !re(&DOES, r"(?i)^(?:move|remove|mark|assign|archive|pause|mute|cancel|complete|finish|approve|decline|book|reserve|renew|lend|return|pin|rename|copy|duplicate|swap|transfer|merge|promote|lock|freeze|snooze|skip)\b").is_match(label) { return false; }
    let small = ["this", "that", "your", "from", "with", "now", "the", "and", "for", "off", "out", "down", "left", "right", "item", "items", "selected", "selection", "changes", "order", "basket", "cart", "top", "bottom", "done", "complete", "completed", "finished", "read", "unread", "paid", "sent", "favourite", "favorite", "one"];
    names.iter().skip(1).filter(|w| !small.contains(&w.as_str())).any(|w| !spoken_of(w, said))
        && names.iter().skip(1).filter(|w| !small.contains(&w.as_str())).all(|w| !spoken_of(w, said))
}

/// The contiguous row of toggles containing `id`, mapped to whether each is on.
pub fn strip(view: &str, id: &str) -> HashMap<String, bool> {
    static ROW: OnceLock<Regex> = OnceLock::new();
    let row = re(&ROW, r#"(?i)^\s*(e\d+) (?:AX)?(?:Toggle|ToggleSwitch|Switch|CheckBox)\b[^"\n]*"[^"]*"([^\n]*)$"#);
    static ON: OnceLock<Regex> = OnceLock::new();
    static OFF: OnceLock<Regex> = OnceLock::new();
    let lines: Vec<Option<(String, bool)>> = view.lines().map(|l| row.captures(l).and_then(|c| {
        let rest = c.get(2)?.as_str();
        let on = re(&ON, r#"(?i)(?:=\s*"?\s*(?:on|true|1|ticked)|\bon\b|\bchecked\b)"#).is_match(rest);
        let off = re(&OFF, r#"(?i)(?:=\s*"?\s*(?:off|false|0|not ticked)|\boff\b|\bunchecked\b)"#).is_match(rest);
        if !on && !off { return None; }
        Some((c[1].to_string(), on))
    })).collect();
    let at = lines.iter().position(|x| x.as_ref().is_some_and(|x| x.0 == id));
    let Some(at) = at else { return HashMap::new() };
    let mut a = at;
    let mut b = at;
    while a > 0 && lines[a-1].is_some() { a -= 1; }
    while b + 1 < lines.len() && lines[b+1].is_some() { b += 1; }
    lines[a..=b].iter().flatten().cloned().collect()
}

/// Reorders a pair of toggle changes when turning the sole selected toggle off would violate the row.
pub fn chosen_first(steps: &mut [Value], view: &str) {
    let Some(first) = steps.first() else { return };
    let Some(off) = first.get("set").and_then(Value::as_str) else { return };
    if !matches!(first.get("value").and_then(Value::as_str).map(str::to_lowercase).as_deref(), Some("false") | Some("off")) { return; }
    let row = strip(view, off);
    if row.len() < 2 || row.get(off) != Some(&true) || row.values().filter(|on| **on).count() != 1 { return; }
    let Some(second) = steps.get(1) else { return };
    let Some(want) = second.get("set").and_then(Value::as_str) else { return };
    if row.get(want) == Some(&false) && matches!(second.get("value").and_then(Value::as_str).map(str::to_lowercase).as_deref(), Some("true") | Some("on")) {
        steps.swap(0, 1);
    }
}

/// A name on another page fits this control too, while the visible list is known to continue.
pub fn namesake(label: &str, known: &str, words: &str) -> Option<(String, String)> {
    let split = |s: &str| s.to_lowercase().split(|c: char| !c.is_alphabetic()).filter(|w| !w.is_empty()).map(str::to_string).collect::<Vec<_>>();
    let parts = label.split(|c| c == ',' || c == '|' || c == '(' || c == ')').map(str::trim).filter(|p| !p.is_empty()).collect::<Vec<_>>();
    let mut parts = parts;
    // "Edit Guest room": what is done to it is no part of its name.
    if let Some((verb, name)) = parts.first().and_then(|p| p.split_once(' ')) {
        if !spoken_of(verb, words) { parts[0] = name.trim(); }
    }
    for pair in parts.windows(2) {
        let head = split(pair[0]);
        let tail = split(pair[1]);
        if head.is_empty() || tail.is_empty() || dated(&tail) || !head.iter().all(|w| spoken_of(w, words)) || tail.iter().any(|w| spoken_of(w, words)) { continue; }
        for line in known.lines() {
            let lower = line.to_lowercase();
            let h = head.join(" ");
            let Some(pos) = lower.find(&h) else { continue };
            let rest = lower[pos + h.len()..].trim_start_matches(|c: char| c == ',' || c == '|' || c == '-' || c == '–' || c == '—' || c == '"' || c.is_whitespace()).split(|c| c == ',' || c == '|' || c == '(' || c == ')').next().unwrap_or("").trim();
            let other = split(rest);
            if !other.is_empty() && other != tail && other.iter().all(|w| !spoken_of(w, words)) {
                return Some((format!("{}, {}", pair[0], pair[1]), format!("{}, {}", pair[0], rest)));
            }
        }
    }
    None
}
/// "Turn off step sounds" to somebody who wanted the oven off: the deed is theirs, and what it is done to is not.
fn unnamed(label: &str, words: &str) -> bool {
    static DEED: OnceLock<Regex> = OnceLock::new();
    let Some(thing) = re(&DEED, r"(?i)^(?:turn (?:it |this )?off|switch off|stop|pause|disable|mute|silence|disconnect|leave|clear|reset|end|skip|unpair|eject)\s+(.+)").captures(label.trim()).map(|c| c[1].to_lowercase()) else { return false };
    let said = words.to_lowercase();
    let small = ["this", "that", "your", "from", "with", "now", "the", "and", "for", "off", "out", "session", "please", "page"];
    let things: Vec<String> = thing.split(|c: char| !c.is_alphabetic()).filter(|w| w.chars().count() > 2 && !small.contains(w)).map(|w| w.chars().take((w.chars().count() - 2).max(3)).collect()).collect();
    !things.is_empty() && !things.iter().any(|w| said.contains(w.as_str()))
}
/// A press that ends, turns off, skips or gives away something they have now, when their request never spoke of ending anything. A second
/// reader looks before it is pressed. The person isn't asked. The Mac's twin is `ending` in foreground.py.
pub fn ending(label: &str, words: &str) -> bool {
    static ENDS: OnceLock<Regex> = OnceLock::new();
    static ABOUT: OnceLock<Regex> = OnceLock::new();
    static ENDING: OnceLock<Regex> = OnceLock::new();
    let label = label.trim();
    !words.trim().is_empty()
        && re(&ENDS, r"(?i)^(?:stop|pause|end|mute|silence|turn (?:it |this )?off|switch off|disable|disconnect|sign out|log ?out|leave|hang up|eject|decline|reject|dismiss all|unpair|reset|restart|reboot|power off|clear|(?:accept|allow|agree(?: to)?|enable|share) (?:all|everything)|skip|(?:play |go to )?next (?:video|episode|song|track|lecture|chapter|lesson)|play next)\b").is_match(label)
        && !re(&ABOUT, r"(?i)\b(?:settings|options|history|help)\b").is_match(label)
        && (!re(&ENDING, r"(?i)\b(?:stop\w*|paus\w*|end\w*|mut(?:e|ed|ing)|silen\w+|quiet\w*|off|disabl\w+|disconnect\w*|sign\w*|log\w*|leav\w+|hang\w*|eject\w*|declin\w+|reject\w*|dismiss\w*|unpair\w*|reset\w*|clear\w*|undo\w*|cancel\w*|clos\w+|quit\w*|shut\w*|kill|kick|empty|again|over|restart\w*|rid|accept\w*|agree\w*|allow\w*|cookies|everything|skip\w*|next)\b").is_match(words) || unnamed(label, words))
}

/// What commits them to something. Asking for one booking says nothing about which button makes it, or whether everything in
/// front of it is right yet, so these are looked at even when their words name them. The Mac's twin is COMMITS in foreground.py.
pub fn commitment(role: &str, label: &str) -> bool {
    static COMMITS: OnceLock<Regex> = OnceLock::new();
    static ABOUT: OnceLock<Regex> = OnceLock::new();
    let label = label.trim();
    matches!(role, "" | "Button" | "SplitButton" | "Hyperlink" | "MenuItem" | "ListItem")
        && re(&COMMITS, r"(?i)^(?:book|reserve|request|order|place (?:my |the |your )?order|check ?out|print|confirm|apply (?:now|for|to|here|online)|register|enrol|join|sign (?:me )?up|subscribe|schedule|donate|rsvp|accept|agree|approve|call|dial|finish|complete|transfer|renew|upgrade|install|hire|bid|vote)\b").is_match(label)
        && !re(&ABOUT, r"(?i)\b(?:settings|options|history|help|details|preview|status|book ?mark|cookies)\b|^(?:accept|agree|approve) (?:to )?(?:all|everything)").is_match(label)
}

/// What has gone in. A form that emptied itself once a button was pressed has been sent, and what it held is what it sent.
/// That is measured, not guessed, so the same thing is never sent a second time. The Mac's twin is `sent_already` in witness.py.
#[derive(Default)]
pub struct Forms {
    first: HashMap<String, String>,
    held: Vec<(String, String)>,
    pressed: Option<(String, Vec<(String, String)>)>,
    gone: HashMap<String, Vec<(String, String)>>,
    told: bool,
}
impl Forms {
    fn fields(view: &str) -> HashMap<String, String> {
        static ROW: OnceLock<Regex> = OnceLock::new();
        re(&ROW, r#"(?m)^\s*e\d+ (?:Edit|ComboBox|CheckBox|Spinner|Slider)\b[^"\n]*"([^"\n]*)"(?: = "?([^"\n]*?)"?)?(?: \*focused)?$"#)
            .captures_iter(view).map(|c| (c[1].to_string(), c.get(2).map_or("", |v| v.as_str()).to_string())).collect()
    }
    fn name(target: &Value, seen: &Seen) -> String {
        let t = target.as_str().unwrap_or("");
        seen.labels.get(t).map_or(t, |l| l.1.as_str()).to_string()
    }
    /// Steps that ran, on the screen they were chosen from, and the screen after them.
    pub fn ran(&mut self, steps: &[Value], seen: &Seen, after: &str) {
        for (k, v) in Self::fields(&seen.view) { self.first.entry(k).or_insert(v); }
        for s in steps {
            if let (true, Some(v)) = (s["set"].is_string(), s["value"].as_str()) {
                let name = Self::name(&s["set"], seen);
                if self.pressed.take().is_some() { self.held.clear(); }
                self.held.retain(|h| h.0 != name);
                self.held.push((name, v.to_string()));
            } else if s["click"].is_string() && !self.held.is_empty() && self.pressed.is_none() {
                // Only the first press after the last value was set can have sent it. What came later moved on.
                self.pressed = Some((Self::name(&s["click"], seen), self.held.clone()));
            }
        }
        let now = Self::fields(after);
        if let Some((button, sent)) = &self.pressed {
            let back = sent.iter().any(|(n, v)| now.get(n).is_some_and(|x| x != v && Some(x) == self.first.get(n)));
            static CLEARS: OnceLock<Regex> = OnceLock::new();
            // These empty a form without sending it.
            let back = back && !re(&CLEARS, r"(?i)^(?:clear|reset|undo|back|start over|remove|cancel|close|discard|delete)\b").is_match(button);
            if back && !sent.iter().any(|(n, v)| now.get(n) == Some(v)) { self.gone.insert(button.clone(), sent.clone()); }
        }
    }
    /// Whether this presses something that has already sent a form, so it runs alone.
    pub fn sent(&self, step: &Value, seen: &Seen) -> bool {
        step["click"].is_string() && self.gone.contains_key(&Self::name(&step["click"], seen))
    }
    /// Why this press would send the same thing again. Said once: they may have asked for several.
    pub fn again(&mut self, step: &Value, seen: &Seen) -> Option<String> {
        let button = Self::name(&step["click"], seen);
        let sent = self.gone.get(&button).filter(|_| !self.told)?;
        if self.pressed.is_none() && self.held.iter().any(|h| !sent.contains(h)) { return None; }
        let what = sent.iter().map(|(n, v)| format!("{n} = \"{v}\"")).collect::<Vec<_>>().join(", ");
        self.told = true;
        Some(format!("Not pressed. {button} has already sent this, with {what}. Pressing it again would send a second one. If they asked for one, it is done: say so. Only if they asked for several, press it again."))
    }
}

/// Keys that shut the window or tab they are in, when they never asked for that.
pub fn shuts(key: &str, words: &str) -> bool {
    static KEYS: OnceLock<Regex> = OnceLock::new();
    static ASKED: OnceLock<Regex> = OnceLock::new();
    !words.trim().is_empty() && re(&KEYS, r"(?i)^(?:alt\s*\+\s*f4|(?:ctrl|cmd)\s*\+\s*(?:shift\s*\+\s*)?(?:w|f4))$").is_match(key.trim())
        && !re(&ASKED, r"(?i)\b(?:clos\w*|quit\w*|exit\w*|shut\w*)\b").is_match(words)
        && !away(words)
}
/// "Get rid of that" names nothing in the window, so it is the window. "Get rid of this box" is something in it.
/// The Mac's twin is AWAY in foreground.py.
fn away(words: &str) -> bool {
    static AWAY: OnceLock<Regex> = OnceLock::new();
    static NOT: OnceLock<Regex> = OnceLock::new();
    re(&AWAY, r"(?i)\b(?:(?:get rid of|dismiss|kill) (?:this|that|it)(?: (?:window|app|thing))?|make (?:this|that|it)(?: (?:window|app|thing))? go away) *(?:$|[.,!?]|please\b|now\b|for me\b|thanks\b|thank you\b)")
        .find(words).is_some_and(|m| !re(&NOT, r"(?i)\b(?:not|never|dont|\w+n[’']t) $").is_match(&words[..m.start()]))
}
/// The window a press would only open a second time, as (title, app). Only when one other window goes by the name on the
/// button, and they did not ask for one more. The Mac's twin is `already_open` in foreground.py.
pub fn already_open(label: &str, view: &str, words: &str) -> Option<(String, String)> {
    static MORE: OnceLock<Regex> = OnceLock::new();
    static OPENS: OnceLock<Regex> = OnceLock::new();
    static OTHER: OnceLock<Regex> = OnceLock::new();
    if re(&MORE, r"(?i)\b(?:another|second|2nd|new|cop(?:y|ies)|duplicate\w*|twice|two|both|again|extra|side by side|separate\w*)\b").is_match(words) { return None; }
    let name = re(&OPENS, r"(?i)^(?:open|show|view) (.+)$").captures(label.trim())?[1].trim().to_lowercase();
    let line = view.lines().find(|l| l.starts_with("# other windows"))?;
    let same: Vec<_> = re(&OTHER, r#""([^"]*)" \(([^()]*)\)"#).captures_iter(line)
        .filter(|c| { let t = c[1].to_lowercase(); t == name || t.starts_with(&format!("{name} - ")) })
        .map(|c| (c[1].to_string(), c[2].to_string())).collect();
    match <[_; 1]>::try_from(same) { Ok([one]) => Some(one), Err(_) => None }
}
/// What a field says that is about to be emptied, when they never asked for that. A whole document is looked after elsewhere.
pub fn empties(field: &str, view: &str, words: &str) -> Option<String> {
    static ROW: OnceLock<Regex> = OnceLock::new();
    if words.trim().is_empty() || rewrites(words) { return None; }
    let row = re(&ROW, r#"(?m)^\s*(e\d+) (?:Edit|ComboBox)\b[^"\n]*"([^"\n]*)" = "([^"\n]*\S[^"\n]*)""#);
    row.captures_iter(view).find(|c| &c[1] == field || &c[2] == field)
        .filter(|c| !["search", "filter", "address"].iter().any(|w| c[2].to_lowercase().contains(w)))
        .map(|c| format!("Empty {}, which says {}", &c[2], c[3].chars().take(60).collect::<String>()))
}

/// A press that commits them to something their request never mentioned. Ordinary when they asked for it, a surprise when
/// they did not.
pub fn unasked(label: &str, words: &str) -> bool {
    static LIST: OnceLock<Vec<(Regex, Regex)>> = OnceLock::new();
    static ABOUT: OnceLock<Regex> = OnceLock::new();
    let label = label.trim();
    if words.trim().is_empty() || re(&ABOUT, r"(?i)\b(?:history|settings|options|details|help|cookies)\b|^accept all\b|^block (?:quote|style|code|text|element)").is_match(label) {
        return false;
    }
    LIST.get_or_init(|| [
        (r"book(?: \w+){0,3}$|reserve\b|make (?:a |the )?(?:booking|reservation|appointment)\b", "book|reserv|appointment|visit|schedul|arrang|get me|table|ticket|seat|need"),
        (r"(?:check ?out|proceed to (?:checkout|payment)|order)\b", "check|buy|order|pay|purchas|get me"),
        (r"(?:sign (?:me )?up|register|enrol|join|apply (?:now|for|online|today)|create (?:an |my )?account)\b", "sign|join|regist|enrol|appl|account|get me|need"),
        (r"(?:call|dial|ring|start (?:video |audio )?call|facetime)\b", "call|ring|phone|dial|facetime|speak|talk"),
        (r"(?:upgrade|renew|activate)\b", "upgrad|renew|updat|activat|extend|card|licen"),
        (r"(?:block|unfriend|unfollow|report)\b", "block|unfriend|unfollow|report|stop"),
        (r"(?:accept (?:\w+ ?){1,3}$|agree to\b|sign (?:document|contract|agreement)\b)", "accept|agree|sign|yes"),
    ].iter().map(|(says, calls)| (Regex::new(&format!("(?i)^(?:{says})")).unwrap(), Regex::new(&format!(r"(?i)\b(?:{calls})")).unwrap())).collect())
        .iter().any(|(says, calls)| says.is_match(label) && !calls.is_match(words))
}
/// What a button does in other languages. The list is words_abroad.py's, so the Mac and Windows read the same one. This regex has
/// no way to look ahead, so how long a label is and what it is about are asked separately.
struct Abroad { about: Regex, acts: Regex, acts_run: Regex, sends: Regex, sends_run: Regex, message: Regex }
fn abroad() -> &'static Abroad {
    static R: OnceLock<Abroad> = OnceLock::new();
    R.get_or_init(|| {
        let list = include_str!("../../words_abroad.py").split("LIST=r\"\"\"").nth(1).and_then(|t| t.split("\"\"\"").next()).expect("the list");
        let words = |kinds: &[&str]| list.lines().filter_map(|l| l.split_once(": ")).filter(|(k, _)| kinds.contains(k))
            .flat_map(|(_, w)| w.split(" | ")).map(str::trim).collect::<Vec<_>>().join("|");
        let whole = |kinds: &[&str]| format!(r"(?:^|\W)(?:{})(?:$|\W)", words(kinds));
        let new = |p: String| Regex::new(&format!("(?i){p}")).expect("valid pattern");
        Abroad {
            about: new(format!("{}|{}", whole(&["not"]), words(&["notrun"]))),
            acts: new(format!(r"{}|^(?:{})(?:$|\W)", whole(&["does", "posts", "sends"]), words(&["first"]))),
            acts_run: new(words(&["run", "runposts", "runsends"])),
            sends: new(whole(&["sends"])),
            sends_run: new(words(&["runsends"])),
            message: new(format!("{}|{}", whole(&["message"]), words(&["messagerun"]))),
        }
    })
}
/// A button says it in a few words. A whole sentence, or a list or page about these things, is not doing them.
fn says_abroad(label: &str, words: &Regex, run: &Regex) -> bool {
    let long = label.chars().count();
    !abroad().about.is_match(label) && (long <= 48 && label.split_whitespace().count() <= 5 && words.is_match(label) || long <= 14 && run.is_match(label))
}
fn acts_abroad(label: &str) -> bool { says_abroad(label, &abroad().acts, &abroad().acts_run) }
fn sends_abroad(label: &str) -> bool { says_abroad(label, &abroad().sends, &abroad().sends_run) }

fn reach() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    re(&R, &format!(r"{PREFIX}(?:send|submit|publish|post|reply all|forward|schedule send|tweet|confirm (?:and|&) (?:send|submit|post|publish)|(?:hand|turn) (?:it |this |them )?in)\b"))
}

/// Whether they asked for words that are already there to change. "Write a list" is not that: what is in the
/// document stays, whoever put it there.
pub fn rewrites(words: &str) -> bool {
    static R: OnceLock<Regex> = OnceLock::new();
    re(&R, r"(?i)\b(?:replac|rewrit|rephras|reword|edit|chang|fix|correct|updat|clear|eras|empt|overwrit|delet|remov|translat|proofread|tid(?:y|ied)|clean|format|reformat|improv|polish|convert|sort|shorten|expand|undo|swap|capitali[sz]|blank|wip|reset)\w*\b|\b(?:rid|start (?:over|again)|take (?:\w+ ){0,4}(?:out|off|away)|instead|shorter|longer|simpler|(?:turn|make|put) (?:it|this|that|these|those|the)\b)").is_match(words)
}

/// A label that reaches someone: send, submit, publish, post.
pub fn reach_label(label: &str) -> bool {
    reach().is_match(label.trim()) || sends_abroad(label.trim())
}

/// What an Allow on a consequential step lets Flick remember for this app: the kind of step
/// as a key, and whether it lasts beyond the task. Sends, submits and posts last, so a reply
/// you've allowed once in an app doesn't ask again. Deletes and payments last for the rest
/// of the task only, so a long run doesn't stop on every item but the next task asks again.
/// Anything else (bets, uninstalling, formatting, turning protection off) asks every time.
pub fn memory(label: &str, app: &str) -> Option<(String, bool)> {
    static SEND: OnceLock<Regex> = OnceLock::new();
    static SUBMIT: OnceLock<Regex> = OnceLock::new();
    static POST: OnceLock<Regex> = OnceLock::new();
    static DELETE: OnceLock<Regex> = OnceLock::new();
    static SPEND: OnceLock<Regex> = OnceLock::new();
    let app = app.trim().to_lowercase();
    let l = label.trim();
    if app.is_empty() || l.is_empty() {
        return None;
    }
    let (kind, lasting) = if re(&SEND, &format!(r"{PREFIX}(?:send|reply all|forward|schedule send)\b|^press (?:enter|ctrl\+enter)(?: to send)?$")).is_match(l) {
        ("send", true)
    } else if re(&SUBMIT, &format!(r"{PREFIX}submit\b")).is_match(l) {
        ("submit", true)
    } else if re(&POST, &format!(r"{PREFIX}(?:publish|post|tweet)\b")).is_match(l) {
        ("post", true)
    } else if re(&DELETE, &format!(r"{PREFIX}(?:delete|erase|remove|discard|don[’']t save|move .{{0,60}}\b(?:trash|bin|recycle bin)\b|empty .{{0,20}}\b(?:trash|bin|recycle bin)\b)\b")).is_match(l) {
        ("delete", false)
    } else if re(&SPEND, &format!(r"{PREFIX}(?:pay|buy|purchase|transfer|{SPENDING})\b")).is_match(l) {
        ("spend", false)
    } else {
        return None;
    };
    Some((format!("allow|{kind}|{app}"), lasting))
}

pub fn risky(label: &str) -> bool {
    loss().is_match(label.trim()) || reach().is_match(label.trim()) || commits(label.trim()) || acts_abroad(label.trim())
}

/// "Yes" says nothing by itself. What it agrees to is in the question above it.
fn agree(label: &str) -> bool {
    static R: OnceLock<Regex> = OnceLock::new();
    re(&R, r"(?i)^(?:yes|ok|okay|continue|confirm|proceed|replace|overwrite|clear|reset|restart|quit|leave|turn off|disable|sign out|log out|unpair|reload)(?: (?:all|to all|anyway|now|page|site|file|files|it|them|the (?:existing )?files?(?: in the destination)?))?$").is_match(label.trim())
}
fn boxed(view: &str) -> bool {
    static R: OnceLock<Regex> = OnceLock::new();
    re(&R, r"(?m)^(?:# window .*[(,] ?(?:dialog|modal)\)|e\d+ Window .*\(.*\bdialog\b)").is_match(view)
}

/// The question an agreeing button answers, when saying yes to it loses something.
pub fn agreed(label: &str, view: &str) -> Option<String> {
    static LOSING: OnceLock<Regex> = OnceLock::new();
    let label = label.trim();
    if !agree(label) {
        return None;
    }
    let replaces = ["replace", "overwrite"].iter().any(|w| label.to_lowercase().starts_with(w));
    if !replaces && !boxed(view) {
        return None;
    }
    // What a control is called, or what a document says, is not the question.
    view.lines().filter_map(control).find(|(_, role, text)| role == "Text"
        && re(&LOSING, r"(?i)already exists|already has a file|\bcan(?:[’']t|not) be undone|\bcan[’']t undo|\b(?:replace|overwrite|delete|erase|discard|remove|permanently|empty|lose)\b.*\?|changes you made may not be saved|unsaved changes|\bwill be lost\b|restart your (?:mac|pc|computer)").is_match(text))
        .map(|(_, _, text)| format!("{label}: {}", crate::text::clip(&text, 80)))
}

/// The names of the listed items, and whether each is selected.
fn listed(view: &str) -> Vec<(&str, bool)> {
    static ITEM: OnceLock<Regex> = OnceLock::new();
    let r = re(&ITEM, r#"^e\d+ (?:ListItem|TreeItem|DataItem) "([^"]+)"(?:.*\(([^()]*)\))?"#);
    let rows: Vec<_> = view.lines().filter_map(|l| r.captures(l).map(|c| (l.contains(" TreeItem \""), c))).map(|(tree, c)| {
        let is = |what: &str| c.get(2).is_some_and(|f| f.as_str().split(", ").any(|x| x == what));
        (tree, c.get(1).unwrap().as_str(), is("selected"), is("focused"))
    }).collect();
    // Explorer's sidebar shows the folder you are in as selected, beside the file you chose in it. The one with the
    // keyboard is meant, and between the two that is the list unless the sidebar has it.
    let both = rows.iter().any(|x| x.0 && x.2) && rows.iter().any(|x| !x.0 && x.2);
    let side = rows.iter().any(|x| x.0 && x.3);
    rows.into_iter().filter(|x| !both || x.0 == side).map(|x| (x.1, x.2)).collect()
}

/// A press that loses the selected item, rather than everything or something the label itself names.
fn takes_selected(label: &str) -> bool {
    static WHOLE: OnceLock<Regex> = OnceLock::new();
    loss().is_match(label.trim()) && !re(&WHOLE, r"(?i)\b(?:all|everything|every|empty|account|history|data|settings?|pay|buy|purchase|order|transfer|merge)\b").is_match(label)
}

/// "Delete" names no victim, so the question adds what is selected: Delete “Draft to Priya”.
pub fn named(label: &str, view: &str) -> String {
    let label = label.trim();
    let chosen: Vec<&str> = listed(view).into_iter().filter(|i| i.1).map(|i| i.0).collect();
    match chosen[..] {
        [one] if takes_selected(label) && !label.contains(one) => format!("{label} “{}”", crate::text::clip(one, 60)),
        [_, _, ..] if takes_selected(label) => format!("{label} {} selected items", chosen.len()),
        _ => label.to_string(),
    }
}

/// The items a delete or cancel could mean when the person's words fit another one as well as the one selected.
/// Models pick the first of two far too often, so this is not left to them.
pub fn several(words: &str, label: &str, view: &str) -> Option<Vec<String>> {
    static SAID: OnceLock<Regex> = OnceLock::new();
    if !takes_selected(label) || re(&SAID, r"(?i)\b(?:all|both|every|each|any|either|these|those|this|that|selected|first|second|third|last|top|bottom|next|previous|newest|latest|oldest|earliest|recent|duplicates?)\b").is_match(words) {
        return None;
    }
    let split = |t: &str| -> Vec<String> { t.to_lowercase().split(|c: char| !c.is_alphanumeric()).filter(|w| w.chars().count() > 2 || w.chars().any(|c| c.is_ascii_digit())).map(str::to_string).collect() };
    let said: Vec<String> = split(words).into_iter().filter(|w| !["the", "and", "for", "from", "with", "about", "please", "can", "you"].contains(&w.as_str())).collect();
    let fits = |name: &str| { let w = split(name); (said.iter().filter(|s| w.contains(s)).count(), !w.is_empty() && w.iter().all(|x| said.contains(x))) };
    let items = listed(view);
    let chosen = items.iter().filter(|i| i.1).collect::<Vec<_>>();
    // A unique full name wins a tie with a longer partial name ("Milk" vs
    // "Milk chocolate"). Never treat two equal labels as a unique target.

    let ranked: Vec<_> = items.iter().map(|i| (i.0, fits(i.0))).collect();
    let best = ranked.iter().map(|i| i.1).max()?;
    if best.0 == 0 { return None; }
    let candidates: Vec<_> = ranked.iter()
        .filter(|i| i.1 == best || chosen.iter().any(|row| row.0 == i.0))
        .take(6)
        .map(|i| crate::text::clip(i.0, 60)).collect();
    (candidates.len() > 1).then_some(candidates)
}

/// Roles whose label says what pressing them does.
const PRESSABLE: [&str; 6] = ["Button", "MenuItem", "SplitButton", "Hyperlink", "Link", "MenuButton"];

/// `e12 Button "Send"` → ("e12", "Button", "Send").
pub fn control(line: &str) -> Option<(String, String, String)> {
    static R: OnceLock<Regex> = OnceLock::new();
    let r = re(&R, r#"^(e\d+) (\w+)(?:\[[^\]]*\])?[^"]*"([^"]*)""#);
    let c = r.captures(line)?;
    Some((c[1].to_string(), c[2].to_string(), c[3].to_string()))
}

/// Three buttons that all say "Hand in" can't be told apart by what they say, only by what stands beside them. So that is
/// written after each one. The Mac's twin is `beside` in witness.py.
pub fn beside(view: &str) -> String {
    let rows: Vec<&str> = view.split('\n').collect();
    let found: Vec<_> = rows.iter().map(|r| control(r.trim_start())).collect();
    let words = |i: usize| found[i].as_ref().is_some_and(|f| matches!(f.1.as_str(), "Text" | "Heading" | "Group" | "Header"));
    let mut same: HashMap<(&str, &str), usize> = HashMap::new();
    let mut names = std::collections::HashSet::new();
    for (i, f) in found.iter().enumerate() {
        if let Some(f) = f.as_ref().filter(|f| !words(i) && !f.2.trim().is_empty()) {
            *same.entry((&f.1, &f.2)).or_default() += 1;
            names.insert(f.2.trim());
        }
    }
    let mut out: Vec<String> = rows.iter().map(|r| r.to_string()).collect();
    for (i, f) in found.iter().enumerate() {
        let Some(f) = f.as_ref().filter(|_| !words(i)) else { continue };
        if same.get(&(f.1.as_str(), f.2.as_str())).is_none_or(|n| *n < 2) || f.2.eq_ignore_ascii_case("close") { continue; }
        let mut near: Vec<&str> = vec![];
        let mut alone = String::new();
        for j in (i.saturating_sub(15)..i).rev() {
            let Some(n) = found[j].as_ref() else { break };
            // The line of a list it stands in says whose it is. What lies above the list belongs to nobody in it: read as
            // though it did, it once named the wrong person.
            if matches!(n.1.as_str(), "ListItem" | "DataItem" | "Row" | "TreeItem") {
                let own = names.iter().filter(|x| **x != n.2.trim()).fold(n.2.clone(), |t, x| if x.chars().count() > 2 { t.replace(*x, " ") } else { t });
                let own = own.split_whitespace().collect::<Vec<_>>().join(" ");
                if near.is_empty() && !own.is_empty() { alone = own; }
                break;
            }
            if matches!(n.1.as_str(), "List" | "Table" | "DataGrid" | "Tree") { break; }
            if words(j) {
                let t = n.2.trim();
                if !t.is_empty() && !names.contains(t) { near.insert(0, t); }
                if n.1 != "Text" && !near.is_empty() { break; }
            } else if !near.is_empty() || (n.1 == f.1 && n.2 == f.2) { break; }
        }
        if !alone.is_empty() { out[i] = format!("{} (beside “{}”)", rows[i], crate::text::clip(&alone, 80)); }
        else if !near.is_empty() { out[i] = format!("{} (beside “{}”)", rows[i], crate::text::clip(&near.join(" "), 80)); }
    }
    out.join("\n")
}
/// Whether pressing this is a choice between several that say the same, and so could be done to the wrong one. Opening,
/// showing or stepping through things can be taken back by anybody, so those are left alone.
pub fn one_of_several(view: &str, id: &str) -> bool {
    static MILD: OnceLock<Regex> = OnceLock::new();
    let all: Vec<_> = view.lines().filter_map(|l| control(l.trim_start())).collect();
    let Some(me) = all.iter().find(|c| c.0 == id) else { return false };
    PRESSABLE.contains(&me.1.as_str()) && all.iter().filter(|c| c.1 == me.1 && c.2 == me.2).count() > 1
        && !me.2.trim().is_empty() && !re(&MILD, r"(?i)^(?:open|view|see|show|read|details?|info|more|less|play|preview|edit|change|reply|expand|collapse|next|previous|back|up|down|move (?:up|down)|increase|decrease|select|choose|add(?: to (?:basket|cart|bag))?|close|copy|zoom|[+−–<>‹›…⋯⋮-])\b?").is_match(me.2.trim())
}
/// What on this screen says that a list is longer than what it shows. Measured, never guessed. The Mac's twin is `goes_on` in witness.py.
pub fn goes_on(view: &str) -> Option<String> {
    static MORE: OnceLock<Regex> = OnceLock::new();
    static CUT: OnceLock<Regex> = OnceLock::new();
    static BOX: OnceLock<Regex> = OnceLock::new();
    let cut = view.lines().find_map(|l| re(&CUT, r"(?i)\bshowing (?:the first |only |1 ?(?:-|–|to) ?)?(\d+) of (?:about )?(\d+)\b").captures(l)
        .filter(|c| c[1].parse::<u64>().ok() < c[2].parse::<u64>().ok()).map(|c| c[0].to_string()));
    let more = view.lines().filter(|l| !l.contains("disabled)")).filter_map(|l| control(l.trim_start())).find(|c| matches!(c.1.as_str(), "Button" | "Hyperlink" | "Link")
        && re(&MORE, r"(?i)^(?:(?:show|load|see|view|get) (?:\d+ )?(?:more|older|earlier|newer|all|the rest)\b.*|(?:more|older|earlier|newer) (?:items|results|messages|posts|orders|rows|entries|events|products|emails?|mails?|transactions|payments|comments|files|photos)|next page)$").is_match(c.2.trim()));
    if let Some(more) = more { return Some(format!("A list here goes on{}: “{}” brings up more of it.", cut.map(|c| format!(" ({c})")).unwrap_or_default(), more.2.trim())); }
    let cut = cut?;
    let place = view.lines().filter_map(|l| control(l.trim_start())).find(|c| matches!(c.1.as_str(), "Edit" | "ComboBox") && re(&BOX, r"(?i)\b(?:search|find|filter|look up|type)\b").is_match(&c.2))?;
    Some(format!("A list here is cut short ({cut}): typing in “{}” finds the rest.", place.2.trim()))
}
/// Switches that only show more of what is here, and are off: names, dates or kinds that nobody has read yet. Showing a
/// password, or changing how the PC itself looks, is never one of them. The Mac's twin is `hidden` in witness.py.
pub fn hidden(view: &str) -> Vec<String> {
    static OFF: OnceLock<Regex> = OnceLock::new();
    static SHOWS: OnceLock<Regex> = OnceLock::new();
    static NOT: OnceLock<Regex> = OnceLock::new();
    let mut found: Vec<String> = vec![];
    for line in view.lines() {
        let Some((_, role, name)) = control(line.trim_start()) else { continue };
        let name = name.trim().to_string();
        if !matches!(role.as_str(), "CheckBox" | "Button" | "ToggleSwitch" | "Switch") || !(4..=50).contains(&name.chars().count()) || found.contains(&name) { continue; }
        let after = line.rsplit('"').next().unwrap_or_default();
        if re(&OFF, r"(?:\(|, )(?:off|not ticked)(?:[,)]|$)|= (?:off|not ticked)\b").is_match(after) && !after.contains("disabled")
            && re(&SHOWS, r"(?i)^(?:show|display|reveal|include|view)\s+\w").is_match(&name)
            && !re(&NOT, r"(?i)^\w+\s+(?:me|on|in|at|this|my|notifications?|alerts?|again|pass(?:word|code)s?|pins?|battery|previews?)\b|menu bar|dock|desktop|lock screen|taskbar").is_match(&name) { found.push(name); }
    }
    found.truncate(3);
    found
}
/// Whether this sets one of several alike, such as the stars beside each message, while the list they stand in goes on.
/// The one that was meant may be further down, and what is nearest then looks right.
pub fn half_read(view: &str, id: &str) -> bool {
    let all: Vec<_> = view.lines().filter_map(|l| control(l.trim_start())).collect();
    all.iter().find(|c| c.0 == id).is_some_and(|me| !me.2.trim().is_empty()
        && matches!(me.1.as_str(), "ToggleSwitch" | "Switch" | "CheckBox" | "RadioButton" | "Slider" | "ComboBox" | "Edit" | "Spinner")
        && all.iter().filter(|c| c.1 == me.1 && c.2 == me.2).count() > 1) && goes_on(view).is_some()
}
/// What tells one of several alike apart, in a few words. Empty when its name is enough.
pub fn place(view: &str, id: &str) -> String {
    let shown = beside(view);
    let start = format!("{id} ");
    let Some(row) = shown.lines().find(|l| l.trim_start().starts_with(&start)) else { return String::new() };
    let Some(near) = row.rsplit_once("(beside “").and_then(|r| r.1.strip_suffix("”)")) else { return String::new() };
    let first = view.lines().filter_map(|l| control(l.trim_start())).map(|c| c.2.trim().to_string()).find(|t| !t.is_empty() && near.starts_with(t.as_str()));
    crate::text::clip(&first.unwrap_or_else(|| near.to_string()), 60)
}

/// What Flick has seen on screen, so a click can be judged by what it presses.
#[derive(Default, Clone)]
pub struct Seen {
    pub labels: HashMap<String, (String, String)>,
    pub view: String,
}

impl Seen {
    pub fn notice(&mut self, text: &str) {
        self.view = text.to_string();
        for line in text.lines() {
            if let Some((id, role, label)) = control(line) {
                self.labels.insert(id, (role, label));
            }
        }
    }
    fn focus(&self) -> &str {
        self.view.lines().find(|l| l.starts_with("# focus:")).unwrap_or("")
    }
}

fn key_of(step: &Value) -> String {
    step.get("key").and_then(|k| k.as_str()).unwrap_or("").to_lowercase().replace(' ', "")
}

/// Whether a step types a line end, which is Enter pressed. Reads show one as ⏎, and models write what they are shown.
fn line_end(step: &Value) -> bool {
    step["type"].as_str().is_some_and(|t| t.contains(['\r', '\n', '⏎']))
}
/// Whether a line end in the box that has the keys would send what is in it. A box can be called anything, so a button beside
/// it that sends counts as well. The Mac's twin is `sends_line` in foreground.py.
pub fn sends_line(role: &str, name: &str, view: &str) -> bool {
    static CHAT: OnceLock<Regex> = OnceLock::new();
    static SENDER: OnceLock<Regex> = OnceLock::new();
    static SEARCH: OnceLock<Regex> = OnceLock::new();
    static LETTER: OnceLock<Regex> = OnceLock::new();
    static BODY: OnceLock<Regex> = OnceLock::new();
    // In a letter or a form Enter only starts a new line. It has a line for what it is about or who it is from, or its box is called the body.
    if !matches!(role, "Edit" | "Document" | "ComboBox") || re(&SEARCH, r"(?i)\b(?:search|find|filter)\b").is_match(name) || re(&BODY, r"(?i)\bbody\b").is_match(name)
        || re(&LETTER, r#"(?im)^\s*e\d+ (?:Edit|ComboBox)\b[^"\n]*"(?:your |full |first )*(?:subject|name|e-?mail|phone|betreff|asunto|assunto|objet|oggetto|onderwerp|temat|konu|nombre|nom|nome|naam|тема|имя|主题|主旨|件名|姓名|名前|제목|이름)\b"#).is_match(view) {
        return false;
    }
    re(&CHAT, r"(?i)message|reply|comment|chat|compose").is_match(name) || abroad().message.is_match(name)
        || view.lines().filter_map(control).any(|(_, r, l)| PRESSABLE.contains(&r.as_str())
            && (re(&SENDER, &format!(r"{PREFIX}send(?:\W*$|\W+(?:message|reply|now|it|text)\b|\W*[(⏎↩↵])")).is_match(l.trim()) || sends_abroad(l.trim())))
}

/// Whether they asked for this very removal: a removal verb aimed at something, and everything they named stands in the
/// control's own label or in the words just before it. Two alike, or nothing to tell it by, is no consent.
fn consented(label: &str, view: &str, words: &str) -> bool {
    static QUOTED: OnceLock<Regex> = OnceLock::new();
    static ASKED: OnceLock<Regex> = OnceLock::new();
    let words = re(&QUOTED, r#""[^"]*"|“[^”]*”"#).replace_all(words, " ").to_lowercase();
    let Some(said) = re(&ASKED, r"(?:^|[.,;!?]\s*|\b(?:and|then|please|to|you|just|also)\s+)(?:delete|remove|erase|trash|get rid of|throw (?:away|out)|clear(?: out)?)\s+([^.,;!?]+)").captures(&words) else { return false };
    let mut named = vec![];
    let mut all = said[1].split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).peekable();
    while let Some(w) = all.next() {
        if ["in", "on", "and", "then", "so", "because", "but"].contains(&w) || w == "from" && all.peek().is_some_and(|n| ["the", "my", "this", "that"].contains(n)) { break; }
        if !["the", "a", "an", "my", "this", "that", "it", "these", "those", "from", "to", "of", "for", "please", "one", "out", "away"].contains(&w) { named.push(w.trim_end_matches('s').to_string()); }
    }
    let found: Vec<_> = view.lines().filter_map(control).collect();
    let mine: Vec<usize> = (0..found.len()).filter(|i| PRESSABLE.contains(&found[*i].1.as_str()) && found[*i].2.trim().eq_ignore_ascii_case(label)).collect();
    if named.is_empty() || mine.len() > 1 { return false; }
    let mut near = label.to_lowercase();
    if let Some(&at) = mine.first() {
        for c in found[..at].iter().rev().take_while(|c| !PRESSABLE.contains(&c.1.as_str())).take(3) { near = format!("{near} {}", c.2.to_lowercase()); }
    }
    let near: Vec<&str> = near.split(|c: char| !c.is_alphanumeric()).map(|w| w.trim_end_matches('s')).collect();
    named.iter().all(|w| near.contains(&w.as_str()))
}

/// A removal that needs no question under automatic access. It takes a reason: they asked for it and one control fits, it is
/// text where undo works, it goes to the Recycle Bin, or the screen offers to undo it. What is gone for good, holds everything,
/// takes something from other people or comes with a warning still asks. The Mac's twin is `undoable` in foreground.py.
pub fn undoable(label: &str, view: &str, words: &str, app: &str) -> bool {
    static TAKEN: OnceLock<Regex> = OnceLock::new();
    static FOREVER: OnceLock<Regex> = OnceLock::new();
    static WARNS: OnceLock<Regex> = OnceLock::new();
    static TEXT: OnceLock<Regex> = OnceLock::new();
    static BINNED: OnceLock<Regex> = OnceLock::new();
    let label = label.trim();
    if !re(&TAKEN, r"(?i)^(?:yes,? |ok,? |confirm,? )?(?:(?:delete|remove|erase|clear)\b|move .{0,60}\b(?:trash|recycle bin|bin)\b)").is_match(label)
        || re(&FOREVER, r"(?i)\b(?:permanent\w*|forever|all|everything|empty|account|history|data|members?|users?|access|friends?|contacts?|repositor\w+|project|server|database|backups?|events?|meetings?|subscription|order|booking)\b").is_match(label)
        || view.lines().filter_map(control).any(|(_, role, text)| role == "Text"
            && re(&WARNS, r"(?i)permanently|\bcan(?:[’']t|not) be undone|\bcan[’']t undo|\bfor everyone\b").is_match(&text))
    {
        return false;
    }
    consented(label, view, words)
        || re(&TEXT, r"(?i)^(?:notepad|wordpad|microsoft word|word|visual studio code|code|sublime text|textedit|notes)\b").is_match(app)
        || re(&BINNED, r"(?i)^(?:file )?explorer$|^finder$").is_match(app)
        || label.to_lowercase().contains("recycle bin") || label.to_lowercase().contains("to trash")
        || view.lines().filter_map(control).any(|(_, role, text)| role == "Button" && (text.trim().eq_ignore_ascii_case("undo") || text.trim().eq_ignore_ascii_case("restore")))
}

/// Names the first step that needs the person's confirmation, or None.
/// `points` maps a screen point "x,y" to what is under it.
pub fn consequence(app: &str, steps: &[Value], seen: &Seen, points: &HashMap<String, (String, String)>, utterance: &str) -> Option<String> {
    static DRAG: OnceLock<Regex> = OnceLock::new();
    static TEXTY: OnceLock<Regex> = OnceLock::new();
    static MESSAGE: OnceLock<Regex> = OnceLock::new();
    let focus = seen.focus();
    let texty = re(&TEXTY, r"Edit|Document|ComboBox|Text(?:Field|Area)").is_match(focus);
    for step in steps {
        if !step.is_object() {
            continue;
        }
        if step.get("drag").is_some()
            && re(&DRAG, r"(?i)\b(?:trash|recycle|delete|remove|send|upload|share|publish|discard|pay|buy)\b").is_match(utterance)
        {
            return Some("Drag to a consequential destination".into());
        }
        let held = control(focus.trim_start_matches("# focus: "));
        if line_end(step) {
            let into = step["into"].as_str().map(|t| seen.labels.get(t).cloned()
                .or_else(|| seen.labels.values().find(|l| l.1.eq_ignore_ascii_case(t.trim())).cloned()).unwrap_or(("Edit".into(), t.into())));
            if into.or(held.clone().map(|h| (h.1, h.2))).is_some_and(|(role, name)| sends_line(&role, &name, &seen.view)) { return Some("Press Enter to send".into()); }
        }
        // A right click only opens a menu. The item chosen from it is judged on its own.
        match step.get("click").or_else(|| step.get("double_click")) {
            Some(Value::Array(p)) if p.len() == 2 => {
                let key = format!("{},{}", p[0].as_f64().unwrap_or(0.0) as i64, p[1].as_f64().unwrap_or(0.0) as i64);
                if let Some((role, label)) = points.get(&key) {
                    if PRESSABLE.contains(&role.as_str()) {
                        if let Some(question) = agreed(label, &seen.view) { return Some(question); }
                        if risky(label) || !role.ends_with("ink") && unasked(label, utterance) { return Some(label.clone()); }
                    }
                }
            }
            Some(Value::String(target)) => {
                // By its name. A drop-down called "Pay with" only opens, and a button of that name may well pay.
                let alike = |l: &&(String, String)| l.1.trim().to_lowercase() == target.trim().to_lowercase();
                let (role, label) = seen.labels.get(target).or_else(|| seen.labels.values().filter(alike).find(|l| PRESSABLE.contains(&l.0.as_str())).or_else(|| seen.labels.values().find(alike)))
                    .cloned().unwrap_or(("Button".into(), target.clone()));
                if PRESSABLE.contains(&role.as_str()) {
                    if let Some(question) = agreed(&label, &seen.view) { return Some(question); }
                    if risky(&label) || !role.ends_with("ink") && unasked(&label, utterance) { return Some(label); }
                }
                // The start of a name finds the control too: "Empty" would press "Empty Recycle Bin".
                let want = target.trim().to_lowercase();
                if !want.is_empty() && !seen.labels.contains_key(target) && !seen.labels.values().any(|(_, l)| l.to_lowercase() == want) {
                    if let Some((_, label)) = seen.labels.values().find(|(r, l)| PRESSABLE.contains(&r.as_str()) && l.to_lowercase().starts_with(&want) && risky(l)) {
                        return Some(label.clone());
                    }
                }
            }
            _ => {}
        }
        // Choosing from a drop-down presses that option, as "Actions" > "Delete" would.
        if let (Some(Value::String(id)), Some(Value::String(value))) = (step.get("set"), step.get("value")) {
            let lower = id.to_lowercase();
            let known: Vec<&String> = match seen.labels.get(id) {
                Some((role, _)) => vec![role],
                None => seen.labels.values().filter(|(_, l)| l.to_lowercase() == lower).map(|(r, _)| r).collect(),
            };
            if risky(value) && (known.is_empty() || known.iter().any(|r| *r == "ComboBox" || *r == "MenuButton" || *r == "SplitButton")) {
                return Some(value.trim().to_string());
            }
        }
        if let Some(Value::String(menu)) = step.get("menu") {
            let label = menu.rsplit('>').next().unwrap_or("").trim().to_string();
            if risky(&label) {
                return Some(label);
            }
        }
        if let Some(Value::String(id)) = step.get("invoke").or_else(|| step.get("toggle")) {
            if let Some((_, label)) = seen.labels.get(id) {
                if risky(label) {
                    return Some(label.clone());
                }
            }
        }
        let key = key_of(step);
        match key.as_str() {
            "shift+delete" if !texty => return Some("Permanently delete the selection".into()),
            "delete" | "ctrl+d" | "del" if !texty => return Some("Delete the selection".into()),
            "ctrl+enter" | "ctrl+return" => return Some("Press Ctrl+Enter".into()),
            "alt+s" if re(&MESSAGE, r"(?i)outlook|mail|thunderbird").is_match(app) => return Some("Send mail".into()),
            "return" | "enter" => {
                static SENDS: OnceLock<Regex> = OnceLock::new();
                if re(&SENDS, r"(?i)message|reply|comment|chat|compose|send").is_match(focus) || held.is_some_and(|h| sends_line(&h.1, &h.2, &seen.view)) {
                    return Some("Press Enter to send".into());
                }
                if boxed(&seen.view) {
                    for line in seen.view.lines() {
                        if let Some((_, role, label)) = control(line) {
                            if role == "Button" {
                                if let Some(question) = agreed(&label, &seen.view) { return Some(question); }
                                if risky(&label) { return Some(label); }
                            }
                        }
                    }
                }
            }
            _ => {}
        }
    }
    None
}

/// Whether a step leaves the keys going to the box they already go to. The Mac's twin is `stays` in foreground.py.
fn stays(step: &Value) -> bool {
    static STAYS: OnceLock<Regex> = OnceLock::new();
    let Some(only) = step.as_object().filter(|o| o.len() == 1).and_then(|o| o.keys().next()) else { return false };
    match only.as_str() {
        "type" => !line_end(step),
        "key" => re(&STAYS, r"^(?:(?:ctrl|control|shift)\+)*(?:left|right|up|down|home|end|backspace|delete|del)$|^(?:ctrl|control)\+a$").is_match(&key_of(step)),
        _ => false,
    }
}

/// How many steps may run together. A step that needs the person's agreement runs alone,
/// so one Allow never covers another. So do Enter, pressed or typed, judged by what has focus when it is
/// pressed, a row selection, and a "Yes" to a question that may only be about to come up. Typed after steps that leave the
/// keys where they were, it has been judged already and only ends the batch: everything selected, then a list typed over it.
pub fn portion(steps: &[Value], consequential: impl Fn(&Value) -> bool) -> usize {
    for (i, step) in steps.iter().enumerate() {
        if !step.is_object() {
            continue;
        }
        if i > 0 && line_end(step) && !consequential(step) && steps[..i].iter().all(stays) {
            return i + 1;
        }
        let key = key_of(step);
        if step.get("selectRow").is_some() || key == "return" || key == "enter" || line_end(step) || consequential(step) {
            return i.max(1);
        }
        if step.get("click").or_else(|| step.get("double_click")).and_then(|t| t.as_str()).is_some_and(agree) {
            return i.max(1);
        }
    }
    steps.len()
}

/// Typing into a document, where a line break is only a new line: nothing here sends, submits or presses a button, so
/// the lines can go together instead of one turn for each.
pub fn only_writing(steps: &[Value], seen: &Seen) -> bool {
    let Some((_, mut role, mut name)) = control(seen.focus().trim_start_matches("# focus: ")) else { return false };
    // Just after a document opens, an unnamed pane can report the focus for a moment. The steps must then start by clicking the
    // document that is on this screen: one seen earlier, in another window, proves nothing about where Enter will go.
    if role == "Pane" && name.is_empty() {
        let here = steps.first().and_then(|s| s["click"].as_str()).and_then(|t| seen.view.lines().filter_map(control).find(|c| c.0 == t && c.1 == "Document"));
        if let Some(c) = here { (role, name) = (c.1, c.2); }
    }
    let document = |t: &str| seen.labels.get(t).is_some_and(|l| l.0 == "Document");
    role == "Document" && !sends_line(&role, &name, &seen.view) && steps.iter().all(|s| {
        s["type"].is_string()
            || s["click"].as_str().is_some_and(document)
            || matches!(key_of(s).as_str(), "enter" | "return" | "shift+enter" | "end" | "home" | "ctrl+end" | "ctrl+home")
    })
}

/// A press that only sends or posts what is in front, and spends, empties or widens nothing.
pub fn goes_out(label: &str) -> bool {
    static OUT: OnceLock<Regex> = OnceLock::new();
    static MORE: OnceLock<Regex> = OnceLock::new();
    re(&OUT, r"(?i)^(?:yes,? |ok,? |confirm,? )?(?:send|submit|publish|post|reply)\b").is_match(label.trim())
        && !re(&MORE, r"(?i)\b(?:pay|payment|money|order|transfer|all|everyone|bet|bid|delete|trash|bin|erase|remove|discard|archive|junk|spam)\b|[£$€]").is_match(label)
}
/// Did the person ask for something to go out, or only for it to be written?
pub fn sending(words: &str) -> bool {
    static SENDING: OnceLock<Regex> = OnceLock::new();
    static WITHHELD: OnceLock<Regex> = OnceLock::new();
    static WRITING: OnceLock<Regex> = OnceLock::new();
    static AGENTISH: OnceLock<Regex> = OnceLock::new();
    static REMIND: OnceLock<Regex> = OnceLock::new();
    // "Don't forget to send it" asks for it.
    let words = &*re(&REMIND, r"(?i)\b(?:don[’']?t|do not|never)\s+(?:forget|hesitate)\b").replace_all(words, " ");
    if re(&WITHHELD, r"(?i)\b(?:don[’']?t|do not|not|never|without|before|no)\s+(?:\w+\s+){0,5}?(?:send|submit|publish|post)(?:ing)?\b").is_match(words) {
        return false;
    }
    re(&SENDING, r"(?i)\b(?:send|submit|publish|post)(?:ing)?\b").is_match(words)
        || asked(words)
            && !(re(&WRITING, r"(?i)\b(?:draft|compose|prepare|write)\b").is_match(words)
                && !re(&AGENTISH, r"(?i)\b(?:thread|chat|prompt|agent)\b").is_match(words))
}

/// "message Sam", "start a new chat". A chat or message that is only named is not.
fn asked(words: &str) -> bool {
    static OTHER: OnceLock<Regex> = OnceLock::new();
    if re(&OTHER, r"(?i)\b(?:reply|respond)\b|\b(?:start|begin|create|make|launch|kick off)\b.{0,30}\b(?:thread|chat|agent)\b|\bprompt\b").is_match(words) {
        return true;
    }
    const BEFORE: [&str; 12] = ["this", "that", "the", "my", "an", "a", "your", "last", "new", "open", "read", "of"];
    const AFTER: [&str; 14] = ["chat", "thread", "app", "from", "window", "list", "box", "field", "on", "in", "is", "and", "that", "it"];
    let lower = words.to_lowercase();
    let tokens: Vec<&str> = lower.split(|c: char| !(c.is_alphanumeric() || c == '-')).filter(|t| !t.is_empty()).collect();
    for (i, t) in tokens.iter().enumerate() {
        if !["message", "text", "email", "e-mail", "tell", "ask"].contains(t) {
            continue;
        }
        if i > 0 && BEFORE.contains(&tokens[i - 1]) {
            continue;
        }
        let Some(next) = tokens.get(i + 1) else { continue };
        if AFTER.iter().any(|a| next.starts_with(a)) {
            continue;
        }
        return true;
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn seen(view: &str) -> Seen {
        let mut s = Seen::default();
        s.notice(view);
        s
    }

    #[test]
    fn lines_go_into_a_document_together_and_into_a_chat_one_at_a_time() {
        let steps = [serde_json::json!({"key": "end"}), serde_json::json!({"key": "enter"}), serde_json::json!({"type": "bananas"})];
        let mut seen = Seen { labels: Default::default(), view: String::new() };
        seen.notice("# window \"a - Notepad\" (Notepad)\n# focus: e1 Document \"Text editor\"\ne1 Document \"Text editor\" = \"apples\"");
        assert!(only_writing(&steps, &seen));
        seen.notice("# window \"Chat\" (app)\n# focus: e2 Edit \"Message\"\ne2 Edit \"Message\" = \"\"\ne3 Button \"Send\"");
        assert!(!only_writing(&steps, &seen));
    }

    #[test]
    fn a_transient_host_focus_does_not_split_a_document_write() {
        let steps = [json!({"click": "e1"}), json!({"key": "ctrl+end"}), json!({"type": "\nbananas"})];
        let seen = seen("# window \"a - Notepad\" (Notepad)\n# focus: e9 Pane \"\" (disabled)\ne1 Document \"Text editor\" = \"apples\"\ne9 Pane \"\" (disabled)");
        assert!(only_writing(&steps, &seen));
        // Written before that click, it would go wherever the keyboard is, and Enter there may send it.
        assert!(!only_writing(&[json!({"type": "hi\n"}), json!({"click": "e1"})], &seen));
        // A document read earlier says nothing about a chat box that has the focus now.
        let mut chat = seen;
        chat.notice("# window \"Chat\" (app)\n# focus: e3 Edit \"Message\"\ne3 Edit \"Message\" = \"\"");
        assert!(!only_writing(&[json!({"key": "enter"}), json!({"type": "hi"})], &chat));
    }

    #[test]
    fn a_removal_needs_a_reason_to_skip_the_question() {
        let beside = |text: &str| format!("e1 Text \"{text}\"\ne2 Button \"Delete\"");
        assert!(!undoable("Delete", &beside("Reply"), "write a clear reply to Sam", "Edge"));
        assert!(!undoable("Delete", &beside("Draft"), "remove the typo in my draft", "Edge"));
        assert!(undoable("Delete", &beside("Old address"), "delete the old address", "Edge"));
        assert!(!undoable("Delete", &beside("Home address"), "delete the old address", "Edge"));
        let page = "e1 Text \"Old address\"\ne2 Button \"Delete\"";
        let two = "e1 Button \"Delete\"\ne2 Button \"Delete\"";
        assert!(!undoable("Delete", page, "check my addresses", "Edge"), "nobody asked");
        assert!(undoable("Delete", page, "delete the old address", "Edge"));
        assert!(!undoable("Delete", two, "delete the old address", "Edge"), "two fit");
        assert!(!undoable("Delete", page, "don't delete anything", "Edge"));
        assert!(undoable("Delete the selection", "", "tidy this note", "Notepad"));
        assert!(undoable("Delete the selection", "", "tidy this", "File Explorer"));
        assert!(undoable("Delete", "e1 Button \"Delete\"\ne2 Button \"Undo\"", "tidy up", "Edge"));
        assert!(!undoable("Delete", "e1 Button \"Delete\"\ne2 Text \"This can’t be undone.\"", "delete the old address", "Edge"), "warned after the press");
        for label in ["Permanently delete the selection", "Delete account", "Delete all", "Empty Recycle Bin", "Remove member", "Delete event", "Send", "Pay now", "Discard", "Don't save", "Uninstall", "Yes: Delete this file?"] {
            assert!(!undoable(label, "", "delete it", "Notepad"), "{label}");
        }
    }

    #[test]
    fn the_sidebar_is_not_what_was_chosen() {
        let view = "e4 TreeItem \"OneDrive\" (selected)\ne5 TreeItem \"Documents\"\ne9 ListItem \"rent\" (selected, focused)\ne10 ListItem \"Birth certificate\"";
        assert!(several("delete rent.txt from my documents", "Delete", view).is_none());
        assert_eq!(named("Delete", view), "Delete “rent”");
        assert_eq!(named("Delete", "e4 TreeItem \"Old mail\" (selected, focused)\ne9 ListItem \"rent\" (selected)"), "Delete “Old mail”");
    }
    #[test]
    fn words_already_there_change_only_when_asked() {
        for yes in ["make it shorter", "fix the spelling", "replace this with a poem", "translate that into French", "add eggs instead of milk", "tidy up my notes", "turn this into a letter"] { assert!(rewrites(yes), "{yes}"); }
        for no in ["Write a short shopping list in Notepad", "open notepad and type hello", "add bread to my list", "write me a letter to the bank"] { assert!(!rewrites(no), "{no}"); }
    }
    #[test]
    fn allows_remember_the_kind_of_step_per_app() {
        let m = |l: &str| memory(l, "Slack");
        assert_eq!(m("Send"), Some(("allow|send|slack".into(), true)));
        assert_eq!(m("Press Enter to send"), Some(("allow|send|slack".into(), true)));
        assert_eq!(memory("Send mail", "Outlook"), Some(("allow|send|outlook".into(), true)));
        assert_eq!(m("Reply all"), Some(("allow|send|slack".into(), true)));
        assert_eq!(m("Submit"), Some(("allow|submit|slack".into(), true)));
        assert_eq!(m("Post"), Some(("allow|post|slack".into(), true)));
        // Losing content or money: only for the rest of the task.
        assert_eq!(m("Delete the selection"), Some(("allow|delete|slack".into(), false)));
        assert_eq!(m("Move to Recycle Bin"), Some(("allow|delete|slack".into(), false)));
        assert_eq!(m("Confirm and pay"), Some(("allow|spend|slack".into(), false)));
        assert_eq!(m("Place order"), Some(("allow|spend|slack".into(), false)));
        // Never remembered.
        assert_eq!(m("Place bet"), None);
        assert_eq!(m("Uninstall"), None);
        assert_eq!(m("Turn off protection"), None);
        assert_eq!(m("Drag to a consequential destination"), None);
        assert_eq!(memory("Send", ""), None);
    }

    #[test]
    fn labels_that_need_approval() {
        for l in ["Send", "Submit", "Delete", "Pay now", "Don't save", "Move to Recycle Bin", "Empty Recycle Bin", "Yes, delete", "Post", "Reply all", "Confirm and pay", "Complete purchase", "Confirm order", "Place bid", "Schedule send", "Close without saving",
            "Clear browsing data", "Reset this PC", "Reset all settings", "Cancel subscription", "Shut down", "Restart now", "Merge pull request", "Revert changes"] {
            assert!(risky(l), "{l}");
        }
        for l in ["Sender", "Settings", "Save", "Open", "Deleted items", "Payment methods", "Removal", "Clear", "Reset zoom", "Close", "Quit", "Order history", "Restart", "Merge cells", "Confirm", "Schedule", "Cancel", "Book now", "Checkout"] {
            assert!(!risky(l), "{l}");
        }
    }

    /// The Mac version is held to the same list by test/labels_test.py.
    #[test]
    fn a_button_in_a_list_belongs_to_its_own_line() {
        let view = "e1 Text \"Signed in as Ana Rey\"\ne2 List \"\"\ne3 ListItem \"Ben Lund Take off the list\"\ne4 Button \"Take off the list\"\ne5 ListItem \"Ana Rey Take off the list\" (off-screen)\ne6 Button \"Take off the list\" (off-screen)\ne7 Button \"Cancel the stall\"\ne8 Button \"Open\"\ne9 Button \"Open\"";
        assert_eq!((place(view, "e4").as_str(), place(view, "e6").as_str()), ("Ben Lund", "Ana Rey"));
        assert!(one_of_several(view, "e4") && one_of_several(view, "e6") && !one_of_several(view, "e7") && !one_of_several(view, "e8"));
    }

    #[test]
    fn several_alike_are_told_apart_by_their_place() {
        let view = "Classroom\ne1 Text \"Rivers essay\"\ne2 Text \"Due Monday\"\ne3 Button \"Hand in\"\ne4 Text \"Poem draft\"\ne5 Text \"Due Friday\"\ne6 Button \"Hand in\"\ne7 Button \"Help\"";
        let shown = beside(view);
        assert!(shown.contains("e3 Button \"Hand in\" (beside “Rivers essay Due Monday”)") && shown.contains("e6 Button \"Hand in\" (beside “Poem draft Due Friday”)") && shown.ends_with("e7 Button \"Help\""), "{shown}");
        assert_eq!((place(view, "e6").as_str(), place(view, "e7").as_str()), ("Poem draft", ""));
    }

    #[test]
    fn what_is_nearest_is_looked_at_while_a_list_goes_on() {
        let stars = "# window \"Voicemail\"\ne1 Text \"Ada, card\"\ne2 CheckBox \"5 stars\" = off\ne3 Text \"Ben, parcel\"\ne4 CheckBox \"5 stars\" = off\ne5 CheckBox \"Dark mode\" = off";
        assert!(!half_read(stars, "e2"));
        let more = format!("{stars}\ne6 Text \"Showing 2 of 9 messages\"\ne7 Button \"Show older messages\"");
        assert!(half_read(&more, "e2") && !half_read(&more, "e5"));
        assert_eq!(goes_on(&more).unwrap(), "A list here goes on (Showing 2 of 9): “Show older messages” brings up more of it.");
        assert!(goes_on("e1 Text \"Showing 6 of 18. Type to find the rest.\"\ne2 Edit \"Find an item\"").unwrap().contains("“Find an item” finds the rest"));
        for no in ["e1 Text \"Showing 18 of 18\"\ne2 Edit \"Find an item\"", "e2 Button \"Show details\"", "e2 Button \"Show more items\" (disabled)", "e1 Text \"Step 1 of 4\"\ne2 Button \"Next\""] { assert!(goes_on(no).is_none(), "{no}"); }
    }

    #[test]
    fn what_a_page_can_show_but_does_not_is_named() {
        let view = "e1 CheckBox \"Show relationship\" (not ticked)\ne2 Button \"Show prices\" (on)\ne3 Button \"Show owners\" (off-screen, off)\ne4 CheckBox \"Show notifications\" (not ticked)\ne5 CheckBox \"Show hidden notes\" (disabled, not ticked)\ne6 CheckBox \"Show password\" (not ticked)\ne7 Button \"Show details\" (off-screen)\ne8 CheckBox \"Show clock on the taskbar\" (not ticked)";
        assert_eq!(hidden(view), ["Show relationship", "Show owners"]);
    }

    #[test]
    fn lookalikes_and_unasked_objects_are_checked_before_pressing() {
        let view = "e1 Button \"Move Lunch menu up\"\ne2 Button \"Move Dinner menu up\"\ne3 Button \"Move Pool rules up\"";
        assert_eq!(twin(view, "e1", "move the menu to the top").map(|x| x.0), Some("Move Dinner menu up".into()));
        assert!(twin(view, "e1", "move the lunch menu up").is_none());
        let cards = "e1 Edit \"Mobile number for Casper\"\ne2 Edit \"Mobile number for Linnea\"";
        assert!(twin(cards, "e1", "put my daughter's mobile number down").is_some());
        assert!(twin(cards, "e2", "Linnea has a new mobile number").is_none());
        assert!(stranger("Move Luggage form up", "move the menu to the top"));
        assert!(!stranger("Move Lunch menu up", "move the menu to the top"));
        assert!(stranger("Start recording", "find the recording called choir and label it"));
        assert!(!stranger("Start recording", "start a new recording"));
    }

    #[test]
    fn one_chosen_toggle_is_kept_on_until_the_wanted_one_is_on() {
        let view = "e1 Toggle \"All rooms\" off\ne2 Toggle \"Kitchen\" on\ne3 Toggle \"Bathroom\" off\ne4 Heading \"Cards\"\ne5 Toggle \"Mute\" on";
        assert_eq!(strip(view, "e2").get("e2"), Some(&true));
        assert_eq!(strip(view, "e2").len(), 3);
        assert_eq!(strip(view, "e5").len(), 1);
        let mut steps = vec![json!({"set":"e2", "value":"false"}), json!({"set":"e3", "value":"true"})];
        chosen_first(&mut steps, view);
        assert_eq!(steps[0]["set"], "e3");
    }

    #[test]
    fn a_namesake_on_another_page_stops_a_press_until_the_list_is_read() {
        // Some letters grow when they are made small, so a place in one text is not a place in the other.
        assert!(namesake("Edit Guest room, street side", "Row \"İİİ guest room, é\"", "the guest room").is_some());
        let known = "Row \"Guest room, garden side | Evening | Every day\"";
        assert_eq!(namesake("Edit Saturday warm-up, Guest room, street side", known, "the Saturday warm-up in the guest room"),
            Some(("Guest room, street side".into(), "Guest room, garden side".into())));
        assert!(namesake("Edit Saturday warm-up, Guest room, street side", known, "the Saturday warm-up in the street side guest room").is_none());
    }

    #[test]
    fn ending_something_unasked_is_noticed() {
        for (label, words, want) in [("Stop", "get the radio going", true), ("Stop", "stop the radio", false), ("Play next", "put the talk on", true), ("Accept all", "make a card", true),
            ("Accept all", "accept the cookies", false), ("Turn off", "make it louder", true), ("Listen live", "get the radio going", false), ("Endive soup", "add soup", false)] {
            assert_eq!(ending(label, words), want, "{label} for {words}");
        }
    }

    #[test]
    fn what_commits_them_is_looked_at_even_when_asked_for() {
        for l in ["Book", "Book this day", "Print", "Place order", "Accept", "Register now", "Finish"] { assert!(commitment("Button", l), "{l}"); }
        for l in ["Booking history", "Order details", "Print preview", "Next month", "Save", "Bookmark this", "Callum", "Printer"] { assert!(!commitment("Button", l), "{l}"); }
        assert!(!commitment("Edit", "Order number"));
    }

    #[test]
    fn a_form_that_went_in_is_not_sent_twice() {
        let view = |name: &str| format!("e1 Edit \"Name\" = \"{name}\"\ne2 Edit \"Day\" = \"{}\"\ne3 Button \"Book\"", if name.is_empty() { "" } else { "Friday" });
        let (blank, full) = (seen(&view("")), seen(&view("Joan")));
        let fill = [json!({"set": "e1", "value": "Joan"}), json!({"set": "e2", "value": "Friday"})];
        let book = json!({"click": "e3"});
        let mut f = Forms::default();
        f.ran(&fill, &blank, &full.view);
        assert_eq!(f.again(&book, &full), None);
        f.ran(std::slice::from_ref(&book), &full, &blank.view);
        assert!(f.again(&book, &blank).is_some_and(|w| w.contains("Joan") && w.contains("Friday")));
        assert_eq!(f.again(&book, &blank), None, "said once");
        // Another person's visit is another form, and a form that kept its values has not gone in.
        let mut f = Forms::default();
        f.ran(&fill, &blank, &full.view);
        f.ran(std::slice::from_ref(&book), &full, &blank.view);
        f.ran(&[json!({"set": "e1", "value": "Bill"})], &blank, &view("Bill"));
        assert_eq!(f.again(&book, &blank), None);
        let mut f = Forms::default();
        f.ran(&fill, &blank, &full.view);
        f.ran(std::slice::from_ref(&book), &full, &full.view);
        assert_eq!(f.again(&book, &full), None);
    }

    #[test]
    fn nothing_of_theirs_is_shut_or_emptied_unasked() {
        assert!(shuts("alt+f4", "make that warning go away") && shuts("ctrl+w", "save it"));
        assert!(!shuts("alt+f4", "close this") && !shuts("ctrl+s", "save it"));
        for words in ["ugh get rid of that", "get rid of this please", "dismiss it", "kill that window", "make it go away"] {
            assert!(!shuts("alt+f4", words), "{words}");
        }
        for words in ["don't get rid of that", "dont dismiss it", "get rid of that box", "get rid of the advert", "dismiss this message", "get rid of it in the letter", "what is this", "kill that process"] {
            assert!(shuts("alt+f4", words), "{words}");
        }
        let view = "# other windows ALREADY OPEN (switch with open, do not open another copy): \"Meadow - Folio\" (Folio), \"Plan\" (Folio), \"Plan\" (Folio)";
        assert_eq!(already_open("Open Meadow", view, "get meadw up for me"), Some(("Meadow - Folio".into(), "Folio".into())));
        for (label, words) in [("Open Harbour", "harbour"), ("Delete Meadow", "meadow"), ("Open Plan", "plan"), ("Open Meadow", "open a second meadow window")] {
            assert_eq!(already_open(label, view, words), None, "{label}");
        }
        let view = "e1 Edit \"Phone\" = \"0491\"\ne2 Edit \"Town\" = \"\"\ne3 Edit \"Search\" = \"ham\"";
        assert_eq!(empties("e1", view, "ive moved to 4 Elm Road"), Some("Empty Phone, which says 0491".into()));
        for (field, words) in [("e1", "take my phone number off"), ("e2", "ive moved"), ("e3", "show me everything")] { assert_eq!(empties(field, view, words), None); }
    }

    #[test]
    fn the_shared_list_of_labels() {
        let list: Value = serde_json::from_str(include_str!("../../test/labels.json")).unwrap();
        let each = |k: &str| list[k].as_array().unwrap().iter().map(|l| l.as_str().unwrap().to_string()).collect::<Vec<_>>();
        assert_eq!(each("ask").into_iter().filter(|l| !risky(l)).collect::<Vec<_>>(), Vec::<String>::new());
        assert_eq!(each("fine").into_iter().filter(|l| risky(l) || unasked(l, "do the next thing here")).collect::<Vec<_>>(), Vec::<String>::new());
        for row in list["unasked"].as_array().unwrap() {
            let [label, called, other] = [0, 1, 2].map(|i| row[i].as_str().unwrap());
            assert!(!unasked(label, called) && unasked(label, other), "{label}");
        }
    }
    #[test]
    fn clicking_send_by_id_label_or_point_asks() {
        let s = seen("# window \"Mail\" (app)\ne1 Button \"Send\"\ne2 Button \"Bold\"");
        let none = HashMap::new();
        assert_eq!(consequence("Mail", &[json!({"click":"e1"})], &s, &none, "send it"), Some("Send".into()));
        assert_eq!(consequence("Mail", &[json!({"click":"e2"})], &s, &none, ""), None);
        assert_eq!(consequence("Mail", &[json!({"click":"Send"})], &s, &none, ""), Some("Send".into()));
        let mut points = HashMap::new();
        points.insert("10,20".to_string(), ("Button".to_string(), "Delete".to_string()));
        assert_eq!(consequence("Files", &[json!({"click":[10,20]})], &s, &points, ""), Some("Delete".into()));
    }

    #[test]
    fn a_typed_line_end_sends_as_enter_does() {
        let none = HashMap::new();
        let ask = |view: &str, step: Value| consequence("Chat", &[step], &seen(view), &none, "write hello to sam but dont send it");
        for (name, button) in [("Type a message", "Send"), ("Escribe algo", "Enviar"), ("Ask anything", "Send"), ("Nachricht", "Mikrofon"), ("Aa", "发送")] {
            let view = format!("# focus: e1 Edit \"{name}\"\ne1 Edit \"{name}\"\ne2 Button \"{button}\"");
            for step in [json!({"type": "hello\n"}), json!({"type": "hello⏎are you there"}), json!({"type": "hello\r\nare you there"}), json!({"type": "hello\n", "into": "e1"}), json!({"type": "hello\n", "into": name}), json!({"key": "enter"})] {
                assert_eq!(ask(&view, step.clone()), Some("Press Enter to send".into()), "{name} {step}");
            }
            for step in [json!({"type": "hello"}), json!({"set": "e1", "value": "hello\nyou"})] { assert_eq!(ask(&view, step.clone()), None, "{name} {step}"); }
        }
        // A line end that only starts a new line is nobody's business: a document, a letter, a form, a search.
        for view in ["# focus: e1 Document \"Notes\"\ne2 Button \"Share\"", "# focus: e1 Edit \"Post\"\ne2 Button \"Publish\"",
            "# focus: e1 Edit \"Message body\"\ne3 Edit \"Subject\"\ne2 Button \"Send\"", "# focus: e1 Edit \"Your message\"\ne3 Edit \"Your name\"\ne2 Button \"Send\"",
            "# focus: e1 Edit \"Search chats\"\ne2 Button \"Send\""] {
            assert_eq!(ask(view, json!({"type": "one\ntwo\n"})), None, "{view}");
        }
        assert_eq!(portion(&[json!({"type": "hello\n"}), json!({"type": "more\n"})], |_| false), 1);
        // Everything selected and a list typed over it is one go. Whatever could move the keys first, or sends, still stands apart.
        let list = json!({"type": "one\ntwo"});
        assert_eq!(portion(&[json!({"key": "ctrl+a"}), list.clone(), json!({"key": "ctrl+s"})], |_| false), 2);
        assert_eq!(portion(&[json!({"key": "ctrl+end"}), json!({"type": "- "}), list.clone()], |_| false), 3);
        assert_eq!(portion(&[json!({"key": "ctrl+a"}), list.clone()], |s| line_end(s)), 1);
        for first in [json!({"click": "e3"}), json!({"key": "tab"}), json!({"key": "ctrl+n"}), json!({"key": "alt+left"}), json!({"key": "ctrl+tab"}), json!({"type": "a", "into": "e2"}), json!({"key": "escape"}), json!("odd")] {
            assert_eq!(portion(&[first.clone(), list.clone()], |_| false), 1, "{first}");
        }
    }

    #[test]
    fn more_than_they_spoke_of_is_looked_at_first() {
        for (label, words) in [("Everything off", "kitchen speaker off and the fan"), ("Pause all boxes", "no veg on friday"), ("Email everyone", "joan is coming too"), ("Turn off step sounds", "i think i left the oven on, turn it off")] {
            assert!(sweeping(label, words) || ending(label, words), "{label}");
        }
        for (label, words) in [("Everything off", "turn everything off"), ("Show all", "find my letter"), ("All photos", "find my letter"), ("Turn off step sounds", "turn off the step sounds"), ("Pause", "pause it"), ("Accept all", "accept the cookies")] {
            assert!(!sweeping(label, words) && !ending(label, words), "{label}");
        }
        for (role, label, words) in [("Button", "Put me down", "am i down for the quiz, its Aiko"), ("Button", "Mark as taken", "hav i had my white capsule"), ("Switch", "Fish tank", "turn off the porch light and the telly")] { assert!(beyond(role, label, words), "{label}"); }
        for (role, label, words) in [("Button", "Page 2", "am i down for the quiz"), ("Switch", "Porch light", "turn off the porch light"), ("Switch", "Fish tank", "turn them all off"), ("Button", "Add", "put jam on the list"), ("Button", "Seven", "what is 7 times 8 on the calculator")] { assert!(!beyond(role, label, words), "{label}"); }
    }

    #[test]
    fn the_start_of_a_name_is_judged_as_the_control_it_presses() {
        let s = seen("# window \"Bin\" (app)\ne1 Button \"Empty Recycle Bin\"\ne2 Button \"Emptying tips\"\ne3 Button \"Restore all items\"");
        let none = HashMap::new();
        let ask = |label: &str| consequence("Explorer", &[json!({"click":label})], &s, &none, "");
        assert_eq!(ask("Empty"), Some("Empty Recycle Bin".into()));
        assert_eq!(ask("Emptying tips"), None);
        assert_eq!(ask("Restore"), None);
    }

    #[test]
    fn a_step_reply_is_judged_by_the_whole_window() {
        // What the engine hands over after a step: the window as it is, not the "+ e9 ..." lines the model gets.
        let mut s = seen("# window \"Files\" (Explorer) at [0,0,9,9]\ne9 Button \"New\"");
        s.notice("# window \"Files\" (Explorer) at [0,0,9,9]\ne9 Button \"New\"\ne31 Button \"Delete\"");
        assert_eq!(consequence("Explorer", &[json!({"click":"e31"})], &s, &HashMap::new(), ""), Some("Delete".into()));
        assert_eq!(consequence("Explorer", &[json!({"click":"e9"})], &s, &HashMap::new(), ""), None);
    }

    #[test]
    fn a_delete_says_what_would_go() {
        let one = "e1 ListItem \"Draft to Priya: Dinner\" (selected)\ne2 ListItem \"Draft to Sam: Invoice\"\ne3 Button \"Delete\"";
        assert_eq!(named("Delete", one), "Delete “Draft to Priya: Dinner”");
        assert_eq!(named("Delete", &one.replace("Invoice\"", "Invoice\" (selected)")), "Delete 2 selected items");
        assert_eq!(named("Delete", "e3 Button \"Delete\""), "Delete");
        assert_eq!(named("Delete Everything", one), "Delete Everything");
        assert_eq!(named("Send", one), "Send");
        assert_eq!(named("Cancel booking", one), "Cancel booking “Draft to Priya: Dinner”");
    }

    #[test]
    fn ambiguous_action_does_not_require_a_selection() {
        let view = "e2 ListItem \"Haircut Tue Leo\"\ne3 ListItem \"Dentist Wed\"\ne4 ListItem \"Haircut Fri Mia\"\ne5 Button \"Cancel booking\"";
        assert_eq!(several("cancel my haircut", "Cancel booking", view).unwrap(), ["Haircut Tue Leo", "Haircut Fri Mia"]);
        assert!(several("cancel my haircut with Mia", "Cancel booking", view).is_none());
        let multi = view.replace("Leo\"", "Leo\" (selected)").replace("Mia\"", "Mia\" (selected)");
        assert!(several("cancel my haircut with Mia", "Cancel booking", &multi).is_some());
    }

    #[test]
    fn a_delete_that_could_mean_two_things_is_never_guessed() {
        let cases: Vec<(String, String, Vec<String>, usize, bool)> = serde_json::from_str(include_str!("../ci/several.json")).unwrap();
        for (words, label, items, chosen, asks) in cases {
            let view: String = items.iter().enumerate().map(|(i, n)| format!("e{i} ListItem \"{n}\"{}\n", if i == chosen { " (selected)" } else { "" })).collect();
            assert_eq!(several(&words, &label, &view).is_some(), asks, "{words}: {:?}", several(&words, &label, &view));
        }
    }

    #[test]
    fn a_double_click_and_a_drop_down_are_judged_like_a_click() {
        let s = seen("# window \"Mail\" (app)\ne1 Button \"Send\"\ne2 ComboBox \"Action\"\ne3 Edit \"Subject\"");
        let none = HashMap::new();
        let ask = |step: Value| consequence("Mail", &[step], &s, &none, "");
        assert_eq!(ask(json!({"double_click":"e1"})), Some("Send".into()));
        assert_eq!(ask(json!({"right_click":"e1"})), None);
        assert_eq!(ask(json!({"set":"e2","value":"Delete"})), Some("Delete".into()));
        assert_eq!(ask(json!({"set":"Action","value":"Delete"})), Some("Delete".into()));
        assert_eq!(ask(json!({"set":"e2","value":"Archive"})), None);
        assert_eq!(ask(json!({"set":"e3","value":"Send me the report"})), None);
    }

    #[test]
    fn keys_that_send_or_delete() {
        let chat = seen("# window \"Teams\" (app)\n# focus: e4 Edit \"Type a message\"");
        let list = seen("# window \"Explorer\" (app)\n# focus: e9 ListItem \"report.docx\"");
        let none = HashMap::new();
        assert_eq!(consequence("Teams", &[json!({"key":"enter"})], &chat, &none, ""), Some("Press Enter to send".into()));
        assert_eq!(consequence("Explorer", &[json!({"key":"Delete"})], &list, &none, ""), Some("Delete the selection".into()));
        assert_eq!(consequence("Teams", &[json!({"key":"delete"})], &chat, &none, ""), None);
        assert_eq!(consequence("Outlook", &[json!({"key":"ctrl+enter"})], &chat, &none, ""), Some("Press Ctrl+Enter".into()));
        assert_eq!(consequence("Outlook", &[json!({"key":"alt+s"})], &chat, &none, ""), Some("Send mail".into()));
        assert_eq!(consequence("Word", &[json!({"key":"alt+s"})], &chat, &none, ""), None);
        let dialog = seen("# window \"Confirm\" (dialog)\ne1 Button \"Delete\"\ne2 Button \"Cancel\"\n# focus: e1 Button \"Delete\"");
        assert_eq!(consequence("Files", &[json!({"key":"return"})], &dialog, &none, ""), Some("Delete".into()));
    }

    #[test]
    fn yes_is_judged_by_the_question_it_answers() {
        let none = HashMap::new();
        let ask = |view: &str, step: Value| consequence("Notepad", &[step], &seen(view), &none, "");
        // As the engine writes it: the box is nested in its owner's window.
        let save = "# window \"plan.txt\" (Notepad) at [0,0,9,9]\ne1 Window \"Confirm Save As\" (dialog)\ne2 Text \"plan.txt already exists. Do you want to replace it?\"\ne3 Button \"Yes\"\ne4 Button \"No\"";
        for step in [json!({"click":"e3"}), json!({"click":"Yes"}), json!({"key":"enter"})] {
            assert!(ask(save, step.clone()).is_some_and(|q| q.contains("already exists")), "{step}");
        }
        assert_eq!(ask(save, json!({"click":"e4"})), None);
        let own = "# window \"Files\" (Explorer, dialog) at [0,0,9,9]\ne1 Text \"Are you sure you want to permanently delete this file?\"\ne2 Button \"Yes\"";
        assert!(ask(own, json!({"key":"enter"})).is_some());
        let copy = "# window \"Replace or Skip Files\" (Explorer) at [0,0,9,9]\ne1 Text \"The destination already has a file named 'a.txt'\"\ne2 Button \"Replace the file in the destination\"";
        assert!(ask(copy, json!({"click":"e2"})).is_some());
        for (view, step) in [("# window \"Done\" (App, dialog) at [0,0,9,9]\ne1 Text \"Update finished.\"\ne2 Button \"OK\"", json!({"click":"e2"})),
                             ("# window \"Find\" (App) at [0,0,9,9]\ne1 Edit \"Replace with\"\ne2 Button \"Replace\"", json!({"click":"e2"})),
                             ("# window \"Form\" (App) at [0,0,9,9]\ne1 Text \"Remove the old address?\"\ne2 Button \"Continue\"", json!({"click":"e2"})),
                             ("# window \"Done\" (App, dialog) at [0,0,9,9]\ne1 Edit \"delete this?\"\ne2 Button \"OK\"", json!({"click":"e2"}))] {
            assert_eq!(ask(view, step), None, "{view}");
        }
        assert_eq!(portion(&[json!({"key":"ctrl+s"}), json!({"click":"Save"}), json!({"click":"Yes"})], |_| false), 2);
    }

    #[test]
    fn menus_and_drags() {
        let s = Seen::default();
        let none = HashMap::new();
        assert_eq!(consequence("Mail", &[json!({"menu":"File > Delete"})], &s, &none, ""), Some("Delete".into()));
        assert_eq!(consequence("Mail", &[json!({"menu":"File > Save"})], &s, &none, ""), None);
        assert!(consequence("Files", &[json!({"drag":[[1,1],[2,2]]})], &s, &none, "drag it to the recycle bin").is_some());
        assert!(consequence("Paint", &[json!({"drag":[[1,1],[2,2]]})], &s, &none, "draw a line").is_none());
    }

    #[test]
    fn risky_and_enter_steps_run_alone() {
        let steps = vec![json!({"click":"e1"}), json!({"type":"hi"}), json!({"key":"enter"}), json!({"click":"e3"})];
        assert_eq!(portion(&steps, |_| false), 2);
        assert_eq!(portion(&steps[2..], |_| false), 1);
        assert_eq!(portion(&steps, |s| s.get("click") == Some(&json!("e1"))), 1);
        assert_eq!(portion(&[json!({"type":"a"}), json!({"type":"b"})], |_| false), 2);
    }

    #[test]
    fn asking_for_a_draft_is_not_asking_to_send() {
        assert!(sending("send Sam the report"));
        assert!(sending("message Sam that I'm late"));
        assert!(sending("reply to the last email"));
        assert!(sending("start a new chat with codex"));
        assert!(sending("don't forget to send it"));
        assert!(!sending("do not under any circumstances send this"));
        assert!(!sending("don't worry about sending it"));
        for l in ["Send", "Send now", "Submit", "Publish quiz", "Yes, send request"] { assert!(goes_out(l), "{l}"); }
        for l in ["Send money", "Send £20", "Submit order", "Pay now", "Send to everyone", "Send to Trash", "Delete", "Place order"] { assert!(!goes_out(l), "{l}"); }
        assert!(!sending("draft a message to Sam"));
        assert!(!sending("write an email but don't send it"));
        assert!(!sending("open this chat"));
        assert!(!sending("read my messages"));
        assert!(!sending("text in the box"));
    }
}
